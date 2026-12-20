import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    // MARK: - Prompt Queue, Time-Travel, Compaction & Smart Routing (Wave 2A)

    public func enqueuePrompt(_ text: String, mode: AgentChatMode? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        queuedPrompts.append(QueuedAgentPrompt(text: trimmed, mode: mode ?? activeChatMode))
    }

    @discardableResult
    public func dequeueNextPrompt() -> QueuedAgentPrompt? {
        guard !queuedPrompts.isEmpty else { return nil }
        return queuedPrompts.removeFirst()
    }

    public func removeQueuedPrompt(id: UUID) {
        queuedPrompts.removeAll { $0.id == id }
    }

    public func clearPromptQueue() {
        queuedPrompts.removeAll()
    }

    /// Truncates a specific chat session up to and including `messageID` (Time-Travel restore),
    /// without mutating a different active (e.g. forked) session.
    public func truncateMessages(toIncluding messageID: UUID, inSession sessionID: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        if activeSessionID == sessionID {
            stopGenerating()
            sessionCheckpointTask?.cancel()
            sessionCheckpointTask = nil
            guard let msgIdx = messages.firstIndex(where: { $0.id == messageID }) else { return }
            let kept = Array(messages.prefix(msgIdx + 1))
            if ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: kept.map(\.role.rawValue)) {
                setMessagesWithoutSync(kept)
                if let currentIdx = sessions.firstIndex(where: { $0.id == sessionID }) {
                    sessions[currentIdx].messages = kept
                    sessions[currentIdx].updatedAt = Date()
                }
            } else {
                clearDraft(for: sessionID)
                sessions.removeAll { $0.id == sessionID }
                enterDraftState()
            }
            persistSessions()
            streamRevision &+= 1
        } else {
            guard let msgIdx = sessions[idx].messages.firstIndex(where: { $0.id == messageID }) else { return }
            let kept = Array(sessions[idx].messages.prefix(msgIdx + 1))
            if ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: kept.map(\.role.rawValue)) {
                sessions[idx].messages = kept
                sessions[idx].updatedAt = Date()
            } else {
                clearDraft(for: sessionID)
                sessions.remove(at: idx)
            }
            persistSessions()
        }
    }

    /// Truncates the active chat thread up to and including `messageID` (Time-Travel restore).
    public func truncateMessages(toIncluding messageID: UUID) {
        if let activeSessionID {
            truncateMessages(toIncluding: messageID, inSession: activeSessionID)
            return
        }
        stopGenerating()
        guard let idx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        let kept = Array(messages.prefix(idx + 1))
        setMessagesWithoutSync(kept)
        syncMessagesToActiveSession()
        streamRevision &+= 1
    }

    /// Creates a new branched session copying messages up to and including `messageID`.
    @discardableResult
    public func forkSession(fromMessageID messageID: UUID) -> UUID? {
        stopGenerating()
        flushHistoryToDisk()
        guard let idx = messages.firstIndex(where: { $0.id == messageID }) else { return nil }
        let branchedMessages = Array(messages.prefix(idx + 1))
        guard ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: branchedMessages.map(\.role.rawValue)) else {
            return nil
        }
        let sourceSession = sessions.first(where: { $0.id == activeSessionID })
        let baseTitle = sourceSession?.title ?? "Phiên mới"
        let forkTitle = baseTitle.hasPrefix("Branch:") ? baseTitle : "Branch: \(String(baseTitle.prefix(26)))"
        let inheritedIsolation: (isBusiness: Bool, boundaryID: String?) = {
            if let sourceSession {
                let isBiz = sourceSession.isBusinessIsolated || sourceSession.isolationBoundaryID != nil
                return (isBiz, isBiz ? sourceSession.isolationBoundaryID : nil)
            }
            return activeIsolationState
        }()
        var forked = AIChatSession(
            title: forkTitle,
            messages: branchedMessages,
            isolationBoundaryID: inheritedIsolation.boundaryID,
            isBusinessIsolated: inheritedIsolation.isBusiness,
            hasExplicitIsolation: sourceSession?.hasExplicitIsolation ?? true
        )
        forked.workspacePath = currentProjectPath.flatMap {
            let c = Self.canonicalizeProjectPath($0)
            return c.isEmpty ? nil : c
        }
        sessions.insert(forked, at: 0)
        sessions = Self.pruneSessions(sessions, keepingActiveID: forked.id, activeMessages: forked.messages)
        activeSessionID = forked.id
        setMessagesWithoutSync(forked.messages)
        persistSessions()
        streamRevision &+= 1
        return forked.id
    }

    public func resolvedContextWindow(for profile: AIProviderProfile? = nil) -> Int {
        let target = profile ?? activeProfile
        let resolvedModel = target?.resolvedModelID ?? modelName
        if let target,
           let matched = target.cachedModels.first(where: { $0.id.caseInsensitiveCompare(resolvedModel) == .orderedSame }),
           let ctx = matched.contextWindow,
           ctx > 0 {
            return ctx
        }
        return AgentContextCompactor.contextWindowTokens(for: resolvedModel)
    }

    public func currentContextUsage(systemPromptChars: Int = 4000) -> AgentContextUsage {
        let turns: [(role: String, text: String)] = messages
            .filter { $0.role != .system && !$0.isStreaming }
            .map { ($0.role.rawValue, $0.text) }
        let sysSample = systemPromptChars > 0 ? String(repeating: "a", count: min(systemPromptChars, 40_000)) : ""
        return AgentContextCompactor.measure(
            systemPrompt: sysSample,
            turns: turns,
            modelID: activeProfile?.resolvedModelID ?? modelName,
            explicitWindowTokens: resolvedContextWindow()
        )
    }

    @discardableResult
    public func compactActiveConversation(keepRecent: Int = 6) -> String? {
        let nonStreaming = messages.filter { !$0.isStreaming }
        let conversationalIndices = nonStreaming.indices.filter { nonStreaming[$0].role != .system }
        let safeKeep = max(1, keepRecent)
        guard conversationalIndices.count > safeKeep else { return nil }

        let keepStartConvIdx = conversationalIndices[conversationalIndices.count - safeKeep]
        let priorCompactedMemory = nonStreaming[..<keepStartConvIdx]
            .filter { $0.role == .system && $0.text.hasPrefix("[Compacted Conversation Memory") }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        let turns: [(role: String, text: String)] = conversationalIndices.map { idx in
            (nonStreaming[idx].role.rawValue, nonStreaming[idx].text)
        }
        let maxSummaryChars = 6000
        let result = AgentContextCompactor.compact(turns: turns, keepRecent: safeKeep, maxSummaryChars: maxSummaryChars)
        guard !result.summary.isEmpty else { return nil }

        let finalSummary: String
        if priorCompactedMemory.isEmpty {
            finalSummary = result.summary
        } else {
            let priorBody: String
            if let newlineIdx = priorCompactedMemory.firstIndex(of: "\n") {
                priorBody = String(priorCompactedMemory[priorCompactedMemory.index(after: newlineIdx)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                priorBody = priorCompactedMemory
            }
            let priorBudget = max(400, maxSummaryChars / 3)
            let clippedPrior: String
            if priorBody.count > priorBudget {
                clippedPrior = String(priorBody.prefix(priorBudget - 18)) + "\n... [earlier]"
            } else {
                clippedPrior = priorBody
            }

            let newHeader: String
            let newBody: String
            if let newlineIdx = result.summary.firstIndex(of: "\n") {
                newHeader = String(result.summary[..<newlineIdx])
                newBody = String(result.summary[result.summary.index(after: newlineIdx)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                newHeader = "[Compacted Conversation Memory]"
                newBody = result.summary
            }

            let combined = """
            \(newHeader)

            Earlier compacted memory:
            \(clippedPrior)

            \(newBody)
            """.trimmingCharacters(in: .whitespacesAndNewlines)

            if combined.count > maxSummaryChars {
                finalSummary = String(combined.prefix(maxSummaryChars - 24)) + "\n... [compacted]"
            } else {
                finalSummary = combined
            }
        }

        let activeStreaming = messages.filter { $0.isStreaming }
        var compactedMessages: [AIChatMessage] = []
        compactedMessages.append(AIChatMessage(
            role: .system,
            text: finalSummary
        ))
        compactedMessages.append(contentsOf: nonStreaming[keepStartConvIdx...])
        compactedMessages.append(contentsOf: activeStreaming)

        lastCompactionSummary = finalSummary
        setMessagesWithoutSync(compactedMessages)
        syncMessagesToActiveSession()
        streamRevision &+= 1
        return finalSummary
    }

    func classifyCodexWorkspace(workspace: CodexWorkspace?, planType: String?) -> WorkspaceClassification {
        if let kind = workspace?.kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !kind.isEmpty {
            if kind == "personal" { return .personal }
            if kind.contains("edu") { return .edu }
            return .business
        }
        return WorkspaceClassification.classify(planType: planType)
    }

    public func isProfileBusinessIsolated(_ profile: AIProviderProfile) -> Bool {
        if let stampedKind = profile.localWorkspaceKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !stampedKind.isEmpty {
            if stampedKind == WorkspaceClassification.business.rawValue
                || stampedKind == WorkspaceClassification.edu.rawValue {
                return true
            }
        }

        if profile.format == .chatgptLocalOAuth {
            let trimmedBound = profile.localWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveBoundID = (trimmedBound?.isEmpty == false) ? trimmedBound : nil

            if let accountID = profile.localAccountID,
               let record = localAuth.account(id: accountID) {
                if effectiveBoundID == nil && record.workspaces.count > 1 {
                    return true
                }
                let targetWSID = effectiveBoundID ?? record.selectedWorkspaceID
                if let targetWSID,
                   let ws = record.workspaces.first(where: { $0.id == targetWSID }) {
                    return ws.classification == .business || ws.classification == .edu
                }
                // Fail-closed: multi-workspace account, any business/edu workspace, or unknown bound workspace
                if record.workspaces.count > 1
                    || record.workspaces.contains(where: { $0.classification == .business || $0.classification == .edu })
                    || effectiveBoundID != nil {
                    return true
                }
                let planClass = WorkspaceClassification.classify(planType: record.planLabel)
                return planClass == .business || planClass == .edu
            }

            if let stampedKind = profile.localWorkspaceKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !stampedKind.isEmpty {
                return stampedKind != WorkspaceClassification.personal.rawValue
            }
            return effectiveBoundID != nil
        }

        if profile.format == .codexAccount {
            let trimmedBound = profile.codexWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveBoundID = (trimmedBound?.isEmpty == false) ? trimmedBound : nil

            let sameOrUnboundHost = (codexAccount.currentHostKey == nil
                || profile.codexHostKey == nil
                || profile.codexHostKey == codexAccount.currentHostKey)
            if sameOrUnboundHost {
                let targetWSID = effectiveBoundID ?? codexAccount.workspaceCatalog?.selectedWorkspaceId
                if let catalog = codexAccount.workspaceCatalog {
                    if let targetWSID,
                       let ws = catalog.workspaces.first(where: { $0.id == targetWSID }) {
                        let cls = classifyCodexWorkspace(
                            workspace: ws,
                            planType: codexAccount.status?.account?.planType
                        )
                        if cls == .business || cls == .edu {
                            return true
                        }
                        if let kind = ws.kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                           !kind.isEmpty,
                           kind != "personal" {
                            return true
                        }
                        return false
                    }
                    if catalog.workspaces.count > 1 || effectiveBoundID != nil {
                        return true
                    }
                }
                if let planType = codexAccount.status?.account?.planType {
                    let planClass = WorkspaceClassification.classify(planType: planType)
                    if planClass == .business || planClass == .edu {
                        return true
                    }
                }
            }
            if let stampedKind = profile.localWorkspaceKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !stampedKind.isEmpty {
                return stampedKind != WorkspaceClassification.personal.rawValue
            }
            return effectiveBoundID != nil
        }

        return false
    }

    public func resolvedProfileForIntent(_ intent: SmartModelRouter.RouteIntent) -> AIProviderProfile? {
        guard let active = activeProfile else { return nil }
        if !enableSmartRouting && intent != .crossModelReview {
            return active
        }
        func toCandidate(_ p: AIProviderProfile) -> SmartModelRouter.ProfileCandidate {
            let modelID = p.resolvedModelID
            let fast = AIModelRanker.isFast(modelID)
                || p.selectionMode == .latestFast
                || p.presetID == "groq"
                || p.presetID == "cerebras"
            return SmartModelRouter.ProfileCandidate(
                id: p.id,
                presetID: p.presetID,
                modelID: modelID,
                isBusinessIsolated: isProfileBusinessIsolated(p),
                isReady: isProfileReadyForRequest(p),
                isFast: fast
            )
        }
        let selectedID = SmartModelRouter.selectProfile(
            intent: intent,
            active: toCandidate(active),
            all: profiles.map(toCandidate),
            preferredFastID: fastRouteProfileID,
            preferredStrongID: strongRouteProfileID
        )
        return self.profile(id: selectedID) ?? active
    }

    public func reviewChangesWithAlternateModel(
        diffSummary: String,
        workspaceTree: String
    ) async -> Result<(reviewText: String, modelLabel: String, usedAlternateModel: Bool), AIProviderError> {
        guard let active = activeProfile else {
            return .failure(.unavailable(L10n.tr("Chưa cấu hình AI nào.", "No AI provider configured.")))
        }
        if isProfileBusinessIsolated(active) {
            let wsLabel = active.localWorkspaceName ?? active.name
            return .failure(.unavailable(L10n.tr(
                "Đã chặn kiểm duyệt chéo model để bảo vệ cách ly Workspace Business/Edu (\(wsLabel)).",
                "Cross-model review is blocked by Business/Edu Workspace Isolation ({0}).", values: ["\(wsLabel)"])))
        }
        let target = resolvedProfileForIntent(.crossModelReview) ?? active
        let usedAlternate = (target.id != active.id)
        let system = """
        You are an independent Code & Security Reviewer.
        Audit the provided diff strictly for logic bugs, race conditions, nil/bounds crashes, security flaws, and missing edge cases.
        \(AppLanguage.current.assistantInstruction) Be concise and use severity tags ([CRITICAL], [WARN], [OK]).
        """
        let user = """
        Workspace Tree:
        \(String(workspaceTree.prefix(3000)))

        Changes to review:
        \(String(diffSummary.prefix(16_000)))
        """
        let prepared = await streamDirectTurn(
            profileID: target.id,
            systemPrompt: system,
            history: [AIChatTurn(role: .user, text: user)]
        )
        switch prepared {
        case .failure(let err):
            return .failure(err)
        case .success(let req):
            do {
                var acc = ""
                for try await chunk in req.stream {
                    if Task.isCancelled { return .failure(.unavailable("Cancelled")) }
                    acc += chunk
                }
                let trimmed = acc.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    return .failure(.emptyResponse)
                }
                recordTokenTelemetry(
                    projectPath: currentProjectPath,
                    providerName: req.profileName,
                    modelID: req.modelLabel,
                    promptText: system + "\n" + user,
                    outputText: trimmed,
                    profileID: target.id
                )
                return .success((trimmed, "\(req.profileName) • \(req.modelLabel)", usedAlternate))
            } catch {
                return .failure(.unavailable(error.localizedDescription))
            }
        }
    }

    public func appendMessage(_ message: AIChatMessage) {
        if message.role == .user {
            _ = ensureActiveSessionForUserMessage(firstUserText: message.text)
        }
        messages.append(message)
        streamRevision &+= 1
    }

    public func mutateMessage(_ id: UUID, _ mutate: (inout AIChatMessage) -> Void) {
        updateMessage(id, mutate)
    }

    public func bumpStreamRevision() {
        streamRevision &+= 1
    }

    public func conversationHistoryTurns(maxTurns: Int = 14) -> [AIChatTurn] {
        buildHistory(maxTurns: maxTurns)
    }

    public func resolveOutboundCredentials(
        for profileID: UUID
    ) async -> Result<(profile: AIProviderProfile, apiKey: String, extraHeaders: [String: String], model: String), AIProviderError> {
        guard let raw = self.profile(id: profileID) else {
            return .failure(.unavailable(L10n.tr("Không tìm thấy cấu hình AI.", "AI profile not found.")))
        }
        var hydrated = hydratedProfile(raw)
        let resolvedAuth: (apiKey: String, extraHeaders: [String: String])
        if hydrated.format == .chatgptLocalOAuth || hydrated.format == .githubCopilot || hydrated.presetID == CloudAccountCore.cloudPresetID || (hydrated.localAccountID != nil && apiKey(for: hydrated).isEmpty) {
            do {
                resolvedAuth = try await resolveOutboundAuth(for: hydrated)
            } catch {
                return .failure(.unavailable(error.localizedDescription))
            }
        } else {
            let key = apiKey(for: hydrated)
            if hydrated.requiresAPIKey && key.isEmpty {
                return .failure(.unavailable(L10n.tr("Cấu hình \(hydrated.name) chưa có API Key.", "Profile {0} is missing an API key.", values: ["\(hydrated.name)"])))
            }
            if hydrated.presetID == "github_models" && key.isEmpty {
                return .failure(.unavailable(L10n.tr("Hãy đăng nhập GitHub trong 3012 hoặc nhập GitHub Token cho GitHub Models.", "Sign in to GitHub in 3012 or enter a GitHub Token for GitHub Models.")))
            }
            resolvedAuth = (key, [:])
        }
        var model = hydrated.resolvedModelID
        if model.isEmpty && hydrated.format != .customPost {
            _ = await refreshModels(for: profileID, announceChanges: false)
            if let refreshed = self.profile(id: profileID) {
                hydrated = hydratedProfile(refreshed)
                model = hydrated.resolvedModelID
            }
        }
        let allowsEmptyModel = (hydrated.format == .customPost) && (hydrated.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            return .failure(.unavailable(L10n.tr("Chưa xác định được model cho \(hydrated.name).", "Could not resolve model ID for {0}.", values: ["\(hydrated.name)"])))
        }
        return .success((hydrated, resolvedAuth.apiKey, resolvedAuth.extraHeaders, model.isEmpty ? "custom-post" : model))
    }
}
