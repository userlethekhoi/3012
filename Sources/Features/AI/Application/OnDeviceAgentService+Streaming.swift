import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

extension OnDeviceAgentService {
    func abortForWorkspaceSwitch(
        assistantMessageID: UUID,
        in aiService: AIAgentService,
        visibleNarrative: String,
        notice: String
    ) {
        let cancelDetail = L10n.tr("Dự án đã đổi — đã hủy thao tác.", "Workspace changed — action cancelled.")
        for idx in steps.indices where steps[idx].status == .running || steps[idx].status == .awaitingApproval {
            steps[idx].status = .denied
            steps[idx].detail = cancelDetail
        }
        syncInlineToolSteps(to: assistantMessageID, in: aiService)
        statusBanner = notice
        aiService.mutateMessage(assistantMessageID) {
            $0.text = visibleNarrative.isEmpty ? notice : visibleNarrative + "\n\n_\(notice)_"
            $0.isStreaming = false
        }
        if aiService.streamState.activeMessageID == assistantMessageID {
            aiService.streamState.finish()
        }
        aiService.bumpStreamRevision()
        if aiService.messages.contains(where: { $0.id == assistantMessageID }) {
            aiService.flushHistoryToDisk()
        }
        activeAssistantMessageID = nil
        activeAIService = nil
    }

    func commitStoppedMessage(
        assistantMessageID: UUID,
        in aiService: AIAgentService,
        visibleNarrative: String,
        thinkingNarrative: String,
        thinkingDurationSec: Double,
        resolvedMetadata: (modelLabel: String, providerLabel: String, providerBrandID: String?)?
    ) {
        if aiService.streamState.activeMessageID == assistantMessageID {
            aiService.streamState.flushNow()
        }
        let activeStreamID = aiService.streamState.activeMessageID
        let liveText = (activeStreamID == assistantMessageID) ? aiService.streamState.streamingText : ""
        let liveReasoning = (activeStreamID == assistantMessageID) ? aiService.streamState.streamingReasoning : ""
        let currentCitations = turnWebCitations
        aiService.mutateMessage(assistantMessageID) {
            if let meta = resolvedMetadata {
                $0.modelLabel = meta.modelLabel
                $0.providerLabel = meta.providerLabel
                $0.providerBrandID = meta.providerBrandID
            }
            let bestText = [$0.text, visibleNarrative, liveText]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .max(by: { $0.count < $1.count }) ?? ""
            let bestThinking = [$0.thinkingText ?? "", thinkingNarrative, liveReasoning]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .max(by: { $0.count < $1.count }) ?? ""

            let trimmedBest = bestText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedBest.isEmpty {
                $0.text = "_(Đã dừng)_"
            } else if trimmedBest.hasSuffix("_(Đã dừng)_") {
                $0.text = bestText
            } else {
                $0.text = bestText + "\n\n_(Đã dừng)_"
            }
            $0.thinkingText = bestThinking.isEmpty ? nil : bestThinking
            if thinkingDurationSec > 0 {
                $0.thinkingDurationSec = thinkingDurationSec
            }
            if !currentCitations.isEmpty {
                $0.webCitations = currentCitations
            }
            $0.isStreaming = false
        }
        if aiService.streamState.activeMessageID == assistantMessageID {
            aiService.streamState.finish()
        }
        aiService.bumpStreamRevision()
    }

    func isParallelReadOnlyEligible(
        _ planned: PlannedToolCall,
        effectivePermission: AgentPermissionLevel,
        activeLiveServerPort: Int?
    ) -> Bool {
        if planned.invocation.tool == .mcpTool {
            return planned.mcpDescriptor?.readOnlyHint == true
        }
        if planned.invocation.tool == .webSearch {
            let decision = OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: planned.invocation,
                level: effectivePermission,
                sessionAllowedTools: sessionAllowedTools,
                allowedLiveServerPort: activeLiveServerPort
            )
            return decision == .allow
        }
        return Self.parallelSafeLocalReadTools.contains(planned.invocation.tool)
    }

    // MARK: - Single Turn Streaming with Rate-Limit Auto-Fallback

    struct StreamTurnOutput {
        let text: String
        let thinkingText: String
        let thinkingDurationSec: Double
        let reasoningBlocks: [AgentReasoningBlock]
        let toolCalls: [AgentNativeToolCall]
        let inputTokens: Int?
        let outputTokens: Int?
        let modelLabel: String
        let profileID: UUID
        let profileName: String
        let providerBrandID: String?
        let usedFallback: Bool

        var displayProviderLabel: String {
            usedFallback ? "\(profileName) (Fallback)" : profileName
        }
    }

    struct StreamTurnFailure: Error {
        let displayError: AIProviderError
        let primaryError: AIProviderError
        let failedBackupIDs: Set<UUID>
        let isCancelled: Bool
    }

    func streamSingleTurnWithFallback(
        runID: UUID,
        primaryProfileID: UUID,
        systemPrompt: String,
        history: [AIChatTurn],
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor],
        reasoningEffort: AIReasoningEffort,
        aiService: AIAgentService,
        assistantMessageID: UUID,
        priorNarrative: String,
        priorThinking: String
    ) async -> Result<StreamTurnOutput, StreamTurnFailure> {
        let primaryProfile = aiService.profile(id: primaryProfileID)
        let isPrimaryBusiness = primaryProfile.map { aiService.isProfileBusinessIsolated($0) } ?? false

        var candidateIDs: [UUID] = [primaryProfileID]
        if budgetSummary.isEmpty && aiService.enableAutoFallback && !isPrimaryBusiness {
            let backups = AIFallbackPolicy.fallbackCandidates(
                excluding: primaryProfileID,
                available: aiService.profiles.map { p in
                    (id: p.id, isEligible: aiService.isProfileReadyForRequest(p) && !aiService.isProfileBusinessIsolated(p))
                }
            )
            candidateIDs.append(contentsOf: backups.prefix(2))
        }

        var primaryError: Error? = nil
        var lastError: Error = AIProviderError.emptyResponse
        var failedBackupIDs: Set<UUID> = []

        func makeAIError(_ err: Error) -> AIProviderError {
            (err as? AIProviderError) ?? .unavailable(err.localizedDescription)
        }

        for (idx, candidateID) in candidateIDs.enumerated() {
            if Task.isCancelled || self.activeRunID != runID {
                return .failure(StreamTurnFailure(
                    displayError: .unavailable("Cancelled"),
                    primaryError: .unavailable("Cancelled"),
                    failedBackupIDs: failedBackupIDs,
                    isCancelled: true
                ))
            }
            let credsRes = await aiService.resolveOutboundCredentials(for: candidateID)
            guard self.activeRunID == runID else {
                return .failure(StreamTurnFailure(
                    displayError: .unavailable("Cancelled"),
                    primaryError: .unavailable("Cancelled"),
                    failedBackupIDs: failedBackupIDs,
                    isCancelled: true
                ))
            }

            switch credsRes {
            case .failure(let err):
                if idx == 0 {
                    primaryError = err
                } else {
                    failedBackupIDs.insert(candidateID)
                }
                lastError = err
                if idx == 0 && (!aiService.enableAutoFallback || isPrimaryBusiness) {
                    return .failure(StreamTurnFailure(
                        displayError: err,
                        primaryError: err,
                        failedBackupIDs: failedBackupIDs,
                        isCancelled: false
                    ))
                }
                continue

            case .success(let creds):
                if idx > 0 && aiService.isProfileBusinessIsolated(creds.profile) {
                    failedBackupIDs.insert(candidateID)
                    continue
                }

                let maxTransientRetries = budgetSummary.isEmpty ? ((idx == 0) ? 2 : 1) : 0
                var transientAttempt = 0
                while true {
                    if Task.isCancelled || self.activeRunID != runID {
                        return .failure(StreamTurnFailure(
                            displayError: .unavailable("Cancelled"),
                            primaryError: .unavailable("Cancelled"),
                            failedBackupIDs: failedBackupIDs,
                            isCancelled: true
                        ))
                    }
                    if aiService.streamState.activeMessageID != assistantMessageID {
                        aiService.streamState.begin(messageID: assistantMessageID)
                    }
                    aiService.streamState.setBuffered(text: priorNarrative, reasoning: priorThinking)

                    let stream = AIProviderClient.streamAgentEvents(
                        profile: creds.profile,
                        apiKey: creds.apiKey,
                        systemPrompt: systemPrompt,
                        history: history,
                        tools: tools,
                        mcpTools: mcpTools,
                        extraHeaders: creds.extraHeaders,
                        reasoningEffort: reasoningEffort
                    )

                    var turnText = ""
                    var turnThinking = ""
                    var turnReasoningSignature = ""
                    var thinkingStart: Date? = nil
                    var thinkingDur: Double = 0
                    var nativeCalls: [AgentNativeToolCall] = []
                    var inTok: Int? = nil
                    var outTok: Int? = nil
                    var lastCheckpointAt = CFAbsoluteTimeGetCurrent()
                    var committedLiveMetadata = (idx == 0)
                    var announcedThinkingStatus = false
                    var announcedStreamingTextStatus = false

                    do {
                        for try await chunk in stream {
                            if Task.isCancelled || self.activeRunID != runID {
                                return .failure(StreamTurnFailure(
                                    displayError: .unavailable("Cancelled"),
                                    primaryError: .unavailable("Cancelled"),
                                    failedBackupIDs: failedBackupIDs,
                                    isCancelled: true
                                ))
                            }
                            var streamChanged = false
                            switch chunk {
                            case .thinking(let t):
                                if thinkingStart == nil { thinkingStart = Date() }
                                turnThinking += t
                                streamChanged = true
                                if !announcedThinkingStatus && turnText.isEmpty {
                                    announcedThinkingStatus = true
                                    let label = L10n.tr("Đang suy luận…", "Thinking…")
                                    liveActivityLabel = label
                                    aiService.streamState.setStatus(label)
                                }
                            case .reasoningSignature(let sig):
                                turnReasoningSignature += sig
                            case .text(let s):
                                if let start = thinkingStart, thinkingDur == 0 {
                                    thinkingDur = max(0.1, Date().timeIntervalSince(start))
                                }
                                turnText += s
                                streamChanged = true
                                if !announcedStreamingTextStatus {
                                    announcedStreamingTextStatus = true
                                    liveActivityLabel = L10n.tr("Đang trả lời…", "Responding…")
                                    aiService.streamState.setStatus(nil)
                                }
                            case .toolCall(let tc):
                                nativeCalls.append(tc)
                            case .usage(let i, let o):
                                if i > 0 { inTok = i }
                                if o > 0 { outTok = o }
                            }

                            if streamChanged {
                                let displayStreaming = stripIncompleteAgentToolForDisplay(turnText)
                                let combinedText = priorNarrative.isEmpty
                                    ? displayStreaming
                                    : (displayStreaming.isEmpty ? priorNarrative : priorNarrative + "\n\n" + displayStreaming)
                                let combinedThinking = priorThinking.isEmpty
                                    ? turnThinking
                                    : (turnThinking.isEmpty ? priorThinking : priorThinking + "\n\n" + turnThinking)
                                aiService.streamState.setBuffered(text: combinedText, reasoning: combinedThinking)

                                let now = CFAbsoluteTimeGetCurrent()
                                if !committedLiveMetadata || now - lastCheckpointAt >= 2.5 {
                                    let liveDur = thinkingDur > 0 ? thinkingDur : (thinkingStart.map { max(0.1, Date().timeIntervalSince($0)) } ?? 0)
                                    aiService.mutateMessage(assistantMessageID) {
                                        $0.text = combinedText
                                        $0.thinkingText = combinedThinking.isEmpty ? nil : combinedThinking
                                        $0.thinkingDurationSec = liveDur > 0 ? liveDur : nil
                                        $0.modelLabel = creds.model
                                        $0.providerLabel = idx > 0 ? "\(creds.profile.name) (Fallback)" : creds.profile.name
                                        $0.providerBrandID = creds.profile.chatBrand?.rawValue
                                    }
                                    committedLiveMetadata = true
                                    lastCheckpointAt = now
                                }
                            }
                        }

                        if let start = thinkingStart, thinkingDur == 0 {
                            thinkingDur = max(0.1, Date().timeIntervalSince(start))
                        }
                        let cleanSig = turnReasoningSignature.trimmingCharacters(in: .whitespacesAndNewlines)
                        let blocks: [AgentReasoningBlock]
                        if !turnThinking.isEmpty && !cleanSig.isEmpty {
                            blocks = [AgentReasoningBlock(
                                text: turnThinking,
                                signature: cleanSig,
                                providerTag: creds.profile.format.rawValue
                            )]
                        } else {
                            blocks = []
                        }
                        return .success(StreamTurnOutput(
                            text: turnText,
                            thinkingText: turnThinking,
                            thinkingDurationSec: thinkingDur,
                            reasoningBlocks: blocks,
                            toolCalls: nativeCalls,
                            inputTokens: inTok,
                            outputTokens: outTok,
                            modelLabel: creds.model,
                            profileID: creds.profile.id,
                            profileName: creds.profile.name,
                            providerBrandID: creds.profile.chatBrand?.rawValue,
                            usedFallback: idx > 0
                        ))
                    } catch {
                        if Task.isCancelled || self.activeRunID != runID || error is CancellationError || (error as? URLError)?.code == .cancelled {
                            return .failure(StreamTurnFailure(
                                displayError: .unavailable("Cancelled"),
                                primaryError: .unavailable("Cancelled"),
                                failedBackupIDs: failedBackupIDs,
                                isCancelled: true
                            ))
                        }
                        let nothingEmitted = turnText.isEmpty && turnThinking.isEmpty && nativeCalls.isEmpty
                        let code = (error as? AIProviderError)?.statusCode
                        let errDesc = error.localizedDescription

                        // Transient retry with Retry-After / exponential backoff before failing over
                        if nothingEmitted
                            && transientAttempt < maxTransientRetries
                            && AgentRetryPolicy.isRetryable(statusCode: code, errorMessage: errDesc) {
                            transientAttempt += 1
                            let delaySec = AgentRetryPolicy.retryDelaySeconds(
                                attempt: transientAttempt,
                                retryAfterText: errDesc,
                                jitterSeed: Double.random(in: 0.05...0.35)
                            )
                            let retryLabel = L10n.tr(
                                "Tạm quá tải — thử lại lần \(transientAttempt) sau \(String(format: "%.1f", delaySec))s…",
                                "Temporary limit — retrying (#{0}) in {1}s…", values: ["\(transientAttempt)", "\(String(format: "%.1f", delaySec))"])
                            statusBanner = retryLabel
                            liveActivityLabel = retryLabel
                            aiService.streamState.setStatus(retryLabel)
                            try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                            continue
                        }

                        if idx == 0 {
                            primaryError = error
                        } else {
                            failedBackupIDs.insert(candidateID)
                        }
                        lastError = error
                        let canContinue = (idx > 0) || AIFallbackPolicy.shouldFallback(
                            statusCode: code,
                            errorMessage: errDesc
                        )
                        if nothingEmitted
                            && aiService.enableAutoFallback
                            && !isPrimaryBusiness
                            && canContinue
                            && idx + 1 < candidateIDs.count {
                            break
                        }
                        let primaryAI = makeAIError(primaryError ?? error)
                        let displayAI = nothingEmitted ? primaryAI : makeAIError(error)
                        return .failure(StreamTurnFailure(
                            displayError: displayAI,
                            primaryError: primaryAI,
                            failedBackupIDs: failedBackupIDs,
                            isCancelled: false
                        ))
                    }
                }
            }
        }

        let finalPrimary = makeAIError(primaryError ?? lastError)
        return .failure(StreamTurnFailure(
            displayError: finalPrimary,
            primaryError: finalPrimary,
            failedBackupIDs: failedBackupIDs,
            isCancelled: false
        ))
    }

    private func stripIncompleteAgentToolForDisplay(_ raw: String) -> String {
        if let openRange = raw.range(of: "<agent_tool", options: [.caseInsensitive]) {
            return String(raw[..<openRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw
    }
}
