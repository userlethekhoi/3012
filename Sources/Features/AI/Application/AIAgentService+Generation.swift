import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    // MARK: - Generation Pipeline

    struct PromptContext {
        let workspaceTree: String
        let activeFilePath: String?
        let activeFileContent: String?
        let selectedSnippet: String?
        let lastConsoleOutput: String
        let diagnosticsSummary: String
        let gitDiffSummary: String
        let mentionedFilesBlock: String
        let activeSkillInstructions: String
        var projectMemoryContext: String = ""
        var workspaceRulesBlock: String = ""
        var savedMemoryContext: String = ""
        var isPlainChatMode: Bool = false
        var allowCodeEdits: Bool = true
    }

    func runGeneration(
        generationID: UUID,
        profileID: UUID,
        apiKey: String,
        context: PromptContext,
        workspaceRootPath: String?,
        existingFileReader: @escaping (String) -> String?
    ) async {
        guard let rawProfile = self.profile(id: profileID), self.activeGenerationID == generationID else { return }
        AgentBackgroundCoordinator.shared.beginJob(id: generationID, label: "AI Chat")
        defer {
            AgentBackgroundCoordinator.shared.endJob(id: generationID)
        }

        var profile = hydratedProfile(rawProfile)
        let initialModel = profile.resolvedModelID
        let initialDisplayModel = initialModel.isEmpty
            ? (profile.format == .customPost ? "custom-post" : profile.name)
            : initialModel
        let currentMode = activeChatMode

        var placeholder = AIChatMessage(
            role: .assistant,
            text: "",
            isStreaming: true,
            modelLabel: initialDisplayModel,
            modeRaw: currentMode.rawValue
        )
        placeholder.providerBrandID = profile.chatBrand?.rawValue
        placeholder.providerLabel = profile.name
        placeholder.workspacePath = workspaceRootPath
        if profile.format == .codexAccount {
            placeholder.pendingCodexOperationID = placeholder.id
            placeholder.pendingCodexProfileID = profile.id
        }
        messages.append(placeholder)
        let messageID = placeholder.id
        streamState.begin(messageID: messageID)
        streamState.setStatus(L10n.tr("Đang kết nối…", "Connecting…"))
        streamRevision &+= 1
        defer {
            if self.activeGenerationID == generationID && self.streamState.activeMessageID == messageID {
                self.streamState.finish()
            }
        }

        var model = initialModel
        if model.isEmpty && profile.format != .customPost {
            streamState.setStatus(L10n.tr("Đang tải danh sách model…", "Loading models…"))
            await refreshModels(for: profileID, announceChanges: false)
            guard self.activeGenerationID == generationID else { return }
            if let refreshed = self.profile(id: profileID) {
                profile = hydratedProfile(refreshed)
                model = profile.resolvedModelID
            }
            streamState.setStatus(L10n.tr("Đang kết nối…", "Connecting…"))
        }
        guard self.activeGenerationID == generationID else { return }
        let allowsEmptyModel = (profile.format == .customPost) && (profile.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            let detail = lastRefreshMessage[profileID].map { "\n\n\($0)" } ?? ""
            updateMessage(messageID) {
                $0.text = "Chưa xác định được model cho **\(profile.name)**. Mở **Cấu hình AI** để làm mới danh sách model hoặc nhập tay model ID.\(detail)"
                $0.isErrorReply = true
                $0.isStreaming = false
                $0.pendingCodexOperationID = nil
                $0.pendingCodexProfileID = nil
            }
            streamState.finish()
            streamRevision &+= 1
            return
        }

        let displayModel = model.isEmpty ? "custom-post" : model
        if displayModel != initialDisplayModel {
            updateMessage(messageID) {
                $0.modelLabel = displayModel
            }
        }

        let systemPrompt = profile.format == .appleOnDevice
            ? buildCompactSystemPrompt(context)
            : buildSystemPrompt(context)
        let history = buildHistory()

        var accumulated = ""
        var accumulatedThinking = ""
        var thinkingStartDate: Date? = nil
        var thinkingDurationSec: Double? = nil
        var reportedInputTokens: Int? = nil
        var reportedOutputTokens: Int? = nil
        var lastCheckpointAt = CFAbsoluteTimeGetCurrent()

        do {
            if profile.format == .codexAccount {
                let codexStream = codexAccount.stream(profile: profile, system: systemPrompt, history: history, operation: messageID)
                var reasoningParser = AgentReasoningParser()
                for try await chunk in codexStream {
                    guard self.activeGenerationID == generationID else { return }
                    let parsed = reasoningParser.ingest(chunk)
                    if !parsed.thinkingText.isEmpty {
                        if thinkingStartDate == nil {
                            thinkingStartDate = Date()
                            if accumulated.isEmpty {
                                streamState.setStatus(L10n.tr("Đang suy luận…", "Thinking…"))
                            }
                        }
                        accumulatedThinking += parsed.thinkingText
                    }
                    if !parsed.visibleText.isEmpty {
                        if let start = thinkingStartDate, thinkingDurationSec == nil {
                            thinkingDurationSec = max(0.1, Date().timeIntervalSince(start))
                        }
                        accumulated += parsed.visibleText
                    }
                    if !parsed.visibleText.isEmpty || !parsed.thinkingText.isEmpty {
                        streamState.appendBuffered(text: parsed.visibleText, reasoning: parsed.thinkingText)
                    }
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastCheckpointAt >= 2.5 {
                        let liveThinking = accumulatedThinking.isEmpty ? nil : accumulatedThinking
                        let liveDur = thinkingDurationSec ?? thinkingStartDate.map { max(0.1, Date().timeIntervalSince($0)) }
                        updateMessage(messageID) {
                            $0.text = accumulated
                            $0.thinkingText = liveThinking
                            $0.thinkingDurationSec = liveDur
                        }
                        lastCheckpointAt = now
                    }
                }
                let tail = reasoningParser.flush()
                accumulatedThinking += tail.thinkingText
                accumulated += tail.visibleText
                if !tail.visibleText.isEmpty || !tail.thinkingText.isEmpty {
                    streamState.appendBuffered(text: tail.visibleText, reasoning: tail.thinkingText)
                }
            } else {
                let outboundAuth: (apiKey: String, extraHeaders: [String: String])
                if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot || profile.presetID == CloudAccountCore.cloudPresetID || (profile.localAccountID != nil && apiKey.isEmpty) {
                    do {
                        outboundAuth = try await resolveOutboundAuth(for: profile)
                    } catch {
                        guard self.activeGenerationID == generationID else { return }
                        updateMessage(messageID) {
                            $0.text = error.localizedDescription
                            $0.isErrorReply = true
                            $0.isStreaming = false
                        }
                        evaluateQuotaFallback(
                            errorText: quotaErrorContext(for: error, fallbackText: error.localizedDescription),
                            for: profile
                        )
                        streamState.finish()
                        streamRevision &+= 1
                        return
                    }
                } else {
                    outboundAuth = (apiKey, [:])
                }
                guard self.activeGenerationID == generationID, !Task.isCancelled else { return }
                let eventStream = AIProviderClient.streamAgentEvents(
                    profile: profile,
                    apiKey: outboundAuth.apiKey,
                    systemPrompt: systemPrompt,
                    history: history,
                    tools: [],
                    extraHeaders: outboundAuth.extraHeaders,
                    reasoningEffort: self.reasoningEffort
                )
                for try await event in eventStream {
                    guard self.activeGenerationID == generationID else { return }
                    switch event {
                    case .thinking(let t):
                        if thinkingStartDate == nil {
                            thinkingStartDate = Date()
                            if accumulated.isEmpty {
                                streamState.setStatus(L10n.tr("Đang suy luận…", "Thinking…"))
                            }
                        }
                        accumulatedThinking += t
                        streamState.appendBuffered(text: "", reasoning: t)
                    case .text(let s):
                        if let start = thinkingStartDate, thinkingDurationSec == nil {
                            thinkingDurationSec = max(0.1, Date().timeIntervalSince(start))
                        }
                        accumulated += s
                        streamState.appendBuffered(text: s, reasoning: "")
                    case .usage(let inTok, let outTok):
                        if inTok > 0 { reportedInputTokens = inTok }
                        if outTok > 0 { reportedOutputTokens = outTok }
                    case .toolCall, .reasoningSignature:
                        break
                    }
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastCheckpointAt >= 2.5 {
                        let liveThinking = accumulatedThinking.isEmpty ? nil : accumulatedThinking
                        let liveDur = thinkingDurationSec ?? thinkingStartDate.map { max(0.1, Date().timeIntervalSince($0)) }
                        updateMessage(messageID) {
                            $0.text = accumulated
                            $0.thinkingText = liveThinking
                            $0.thinkingDurationSec = liveDur
                        }
                        lastCheckpointAt = now
                    }
                }
            }
            guard self.activeGenerationID == generationID else { return }
            if Task.isCancelled {
                finishStopped(messageID, accumulated: accumulated, reasoning: accumulatedThinking)
            } else {
                let (cleaned, parsedEdits) = Self.extractFileEdits(from: accumulated, existingFileReader: existingFileReader)
                let edits = parsedEdits.map { parsed -> AgentProposedEdit in
                    var edit = parsed
                    edit.workspacePath = workspaceRootPath
                    return edit
                }
                let extractedPlan = (currentMode == .plan || cleaned.contains("<execution_plan"))
                    ? AgentPlanParser.extract(from: cleaned)
                    : nil
                let withoutPlanTag = extractedPlan != nil ? AgentPlanParser.stripPlanTags(from: cleaned) : cleaned
                let testProposal = AgentTestProposal.extract(from: withoutPlanTag)
                let finalThinking = accumulatedThinking.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalDur = thinkingDurationSec ?? thinkingStartDate.map { max(0.1, Date().timeIntervalSince($0)) }
                updateMessage(messageID) {
                    $0.text = testProposal.text.isEmpty
                        ? (extractedPlan != nil ? L10n.tr("Đã lập kế hoạch bên dưới — bấm duyệt để chạy.", "Execution plan ready below — approve to run.") : "(Xem đề xuất bên dưới / Review proposals below.)")
                        : testProposal.text
                    $0.proposedTestCommand = testProposal.command
                    $0.proposedEdits = edits
                    $0.thinkingText = finalThinking.isEmpty ? nil : finalThinking
                    $0.thinkingDurationSec = finalThinking.isEmpty ? nil : finalDur
                    $0.executionPlan = extractedPlan
                    $0.isStreaming = false
                    $0.pendingCodexOperationID = nil
                    $0.pendingCodexProfileID = nil
                }
                streamState.finish()
                let historyPromptText = history.map(\.text).joined(separator: "\n")
                recordTokenTelemetry(
                    projectPath: workspaceRootPath,
                    providerName: profile.name,
                    modelID: displayModel,
                    promptText: systemPrompt + "\n" + historyPromptText,
                    outputText: accumulated.isEmpty ? finalThinking : accumulated,
                    exactInputTokens: reportedInputTokens,
                    exactOutputTokens: reportedOutputTokens,
                    profileID: profile.id
                )
                let completedPreview = testProposal.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let notifyBody = completedPreview.isEmpty
                    ? L10n.tr("Phản hồi đã hoàn tất.", "Response is ready.")
                    : String(completedPreview.prefix(120))
                AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                    title: displayModel,
                    body: notifyBody
                )
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
            }
        } catch {
            guard self.activeGenerationID == generationID else { return }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                finishStopped(messageID, accumulated: accumulated, reasoning: accumulatedThinking)
            } else if enableAutoFallback && accumulated.isEmpty && profile.format != .codexAccount
                        && !isProfileBusinessIsolated(profile) &&
                        AIFallbackPolicy.shouldFallback(
                            statusCode: (error as? AIProviderError)?.statusCode,
                            errorMessage: error.localizedDescription
                        ) {
                let primaryError = error
                let primaryErrorText = friendlyErrorText(primaryError, profile: profile, model: model)
                let backups = AIFallbackPolicy.fallbackCandidates(
                    excluding: profile.id,
                    available: profiles.map { (id: $0.id, isEligible: isProfileReadyForRequest($0) && !isProfileBusinessIsolated($0)) }
                )
                let fallbackCandidates = Array(backups.prefix(3))
                var failedFallbackIDs: Set<UUID> = []
                var fallbackSucceeded = false
                var handledTerminalFallbackFailure = false

                for (backupIdx, backupID) in fallbackCandidates.enumerated() {
                    guard self.activeGenerationID == generationID else { return }
                    if Task.isCancelled {
                        finishStopped(messageID, accumulated: accumulated, reasoning: accumulatedThinking)
                        return
                    }
                    let credsResult = await resolveOutboundCredentials(for: backupID)
                    guard self.activeGenerationID == generationID else { return }
                    if Task.isCancelled {
                        finishStopped(messageID, accumulated: accumulated, reasoning: accumulatedThinking)
                        return
                    }
                    guard case .success(let backupCreds) = credsResult,
                          backupCreds.profile.format != .codexAccount,
                          !isProfileBusinessIsolated(backupCreds.profile) else {
                        failedFallbackIDs.insert(backupID)
                        continue
                    }

                    let backupProfile = backupCreds.profile
                    let backupModel = backupCreds.model
                    let liveBanner = "_[Auto-Fallback] → **\(backupProfile.name)** (`\(backupModel)`)_\n\n"
                    updateMessage(messageID) {
                        $0.modelLabel = backupModel
                        $0.providerLabel = "\(backupProfile.name) (Fallback)"
                        $0.providerBrandID = backupProfile.chatBrand?.rawValue
                        $0.text = "_[Auto-Fallback] \(profile.name) chạm giới hạn — tự chuyển sang **\(backupProfile.name)** (`\(backupModel)`)..._\n\n"
                    }
                    streamState.begin(messageID: messageID)
                    streamState.appendBuffered(text: liveBanner, reasoning: "")

                    var fallbackAccumulated = ""
                    var fallbackThinking = ""
                    var fbThinkingStart: Date? = nil
                    var fbThinkingDuration: Double? = nil
                    var fbInputTokens: Int? = nil
                    var fbOutputTokens: Int? = nil
                    var fbCheckpointAt = CFAbsoluteTimeGetCurrent()

                    do {
                        let fallbackEvents = AIProviderClient.streamAgentEvents(
                            profile: backupProfile,
                            apiKey: backupCreds.apiKey,
                            systemPrompt: systemPrompt,
                            history: history,
                            tools: [],
                            extraHeaders: backupCreds.extraHeaders,
                            reasoningEffort: self.reasoningEffort
                        )
                        for try await event in fallbackEvents {
                            guard self.activeGenerationID == generationID else { return }
                            if Task.isCancelled {
                                finishStopped(messageID, accumulated: fallbackAccumulated, reasoning: fallbackThinking)
                                return
                            }
                            switch event {
                            case .thinking(let t):
                                if fbThinkingStart == nil {
                                    fbThinkingStart = Date()
                                    if fallbackAccumulated.isEmpty {
                                        streamState.setStatus(L10n.tr("Đang suy luận…", "Thinking…"))
                                    }
                                }
                                fallbackThinking += t
                                streamState.appendBuffered(text: "", reasoning: t)
                            case .text(let s):
                                if let start = fbThinkingStart, fbThinkingDuration == nil {
                                    fbThinkingDuration = max(0.1, Date().timeIntervalSince(start))
                                }
                                fallbackAccumulated += s
                                streamState.appendBuffered(text: s, reasoning: "")
                            case .usage(let inTok, let outTok):
                                if inTok > 0 { fbInputTokens = inTok }
                                if outTok > 0 { fbOutputTokens = outTok }
                            case .toolCall, .reasoningSignature:
                                break
                            }
                            let now = CFAbsoluteTimeGetCurrent()
                            if now - fbCheckpointAt >= 2.5 {
                                let liveThinking = fallbackThinking.isEmpty ? nil : fallbackThinking
                                let liveDur = fbThinkingDuration ?? fbThinkingStart.map { max(0.1, Date().timeIntervalSince($0)) }
                                updateMessage(messageID) {
                                    $0.text = liveBanner + fallbackAccumulated
                                    $0.thinkingText = liveThinking
                                    $0.thinkingDurationSec = liveDur
                                }
                                fbCheckpointAt = now
                            }
                        }
                        guard self.activeGenerationID == generationID else { return }
                        if Task.isCancelled {
                            finishStopped(messageID, accumulated: fallbackAccumulated, reasoning: fallbackThinking)
                            return
                        }
                        let (cleaned, parsedEdits) = Self.extractFileEdits(from: fallbackAccumulated, existingFileReader: existingFileReader)
                        let edits = parsedEdits.map { parsed -> AgentProposedEdit in
                            var edit = parsed
                            edit.workspacePath = workspaceRootPath
                            return edit
                        }
                        let extractedPlan = (currentMode == .plan || cleaned.contains("<execution_plan"))
                            ? AgentPlanParser.extract(from: cleaned)
                            : nil
                        let withoutPlanTag = extractedPlan != nil ? AgentPlanParser.stripPlanTags(from: cleaned) : cleaned
                        let testProposal = AgentTestProposal.extract(from: withoutPlanTag)
                        let finalThinking = fallbackThinking.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalDur = fbThinkingDuration ?? fbThinkingStart.map { max(0.1, Date().timeIntervalSince($0)) }
                        let banner = "_[Auto-Fallback] \(profile.name) → **\(backupProfile.name)** (`\(backupModel)`)_\n\n"
                        let bodyText = testProposal.text.isEmpty
                            ? (extractedPlan != nil
                                ? L10n.tr("Đã lập kế hoạch bên dưới — bấm duyệt để chạy.", "Execution plan ready below — approve to run.")
                                : "(Xem đề xuất bên dưới / Review proposals below.)")
                            : testProposal.text
                        updateMessage(messageID) {
                            $0.text = banner + bodyText
                            $0.proposedTestCommand = testProposal.command
                            $0.proposedEdits = edits
                            $0.thinkingText = finalThinking.isEmpty ? nil : finalThinking
                            $0.thinkingDurationSec = finalThinking.isEmpty ? nil : finalDur
                            $0.executionPlan = extractedPlan
                            $0.isStreaming = false
                        }
                        streamState.finish()
                        let historyPromptText = history.map(\.text).joined(separator: "\n")
                        recordTokenTelemetry(
                            projectPath: workspaceRootPath,
                            providerName: backupProfile.name,
                            modelID: backupModel,
                            promptText: systemPrompt + "\n" + historyPromptText,
                            outputText: fallbackAccumulated.isEmpty ? finalThinking : fallbackAccumulated,
                            exactInputTokens: fbInputTokens,
                            exactOutputTokens: fbOutputTokens,
                            profileID: backupProfile.id
                        )
                        let fallbackPreview = testProposal.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let fallbackBody = fallbackPreview.isEmpty
                            ? L10n.tr("Phản hồi đã hoàn tất.", "Response is ready.")
                            : String(fallbackPreview.prefix(120))
                        AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                            title: backupModel,
                            body: fallbackBody
                        )
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        fallbackSucceeded = true
                        break
                    } catch let fbError {
                        guard self.activeGenerationID == generationID else { return }
                        if Task.isCancelled || fbError is CancellationError || (fbError as? URLError)?.code == .cancelled {
                            finishStopped(messageID, accumulated: fallbackAccumulated, reasoning: fallbackThinking)
                            return
                        }
                        failedFallbackIDs.insert(backupID)
                        let nothingEmitted = fallbackAccumulated.isEmpty && fallbackThinking.isEmpty
                        let hasMoreBackups = (backupIdx + 1) < fallbackCandidates.count
                        if nothingEmitted && hasMoreBackups {
                            continue
                        }
                        if nothingEmitted {
                            break
                        }
                        let errorText = friendlyErrorText(fbError, profile: backupProfile, model: backupModel)
                        let finalThinking = fallbackThinking.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalDur = fbThinkingDuration ?? fbThinkingStart.map { max(0.1, Date().timeIntervalSince($0)) }
                        updateMessage(messageID) {
                            $0.text = fallbackAccumulated.isEmpty ? errorText : fallbackAccumulated + "\n\n" + errorText
                            if !finalThinking.isEmpty {
                                $0.thinkingText = finalThinking
                                $0.thinkingDurationSec = finalDur
                            }
                            $0.isErrorReply = true
                            $0.isStreaming = false
                        }
                        evaluateQuotaFallback(
                            errorText: quotaErrorContext(for: primaryError, fallbackText: primaryErrorText),
                            for: profile,
                            excluding: failedFallbackIDs
                        )
                        streamState.finish()
                        handledTerminalFallbackFailure = true
                        break
                    }
                }

                if !fallbackSucceeded && !handledTerminalFallbackFailure {
                    guard self.activeGenerationID == generationID else { return }
                    updateMessage(messageID) {
                        $0.modelLabel = displayModel
                        $0.providerLabel = profile.name
                        $0.providerBrandID = profile.chatBrand?.rawValue
                        $0.text = primaryErrorText
                        $0.isErrorReply = true
                        $0.isStreaming = false
                    }
                    evaluateQuotaFallback(
                        errorText: quotaErrorContext(for: primaryError, fallbackText: primaryErrorText),
                        for: profile,
                        excluding: failedFallbackIDs
                    )
                    streamState.finish()
                }
            } else {
                let errorText = friendlyErrorText(error, profile: profile, model: model)
                updateMessage(messageID) {
                    $0.text = accumulated.isEmpty ? errorText : accumulated + "\n\n" + errorText
                    $0.isErrorReply = true
                    $0.isStreaming = false
                }
                evaluateQuotaFallback(
                    errorText: quotaErrorContext(for: error, fallbackText: errorText),
                    for: profile
                )
                streamState.finish()
            }
        }
        if self.activeGenerationID == generationID {
            streamState.finish()
            streamRevision &+= 1
        }
    }
}
