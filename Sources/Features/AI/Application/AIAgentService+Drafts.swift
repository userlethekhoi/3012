import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    // MARK: - Per-Session Composer Draft Preservation

    public func draftText(for sessionID: UUID) -> String {
        sessionDraftTexts[sessionID] ?? ""
    }

    public func draftImages(for sessionID: UUID) -> [AIAttachmentImage] {
        sessionDraftImages[sessionID] ?? []
    }

    public func saveDraft(text: String, images: [AIAttachmentImage], for sessionID: UUID) {
        guard sessions.contains(where: { $0.id == sessionID }) || activeSessionID == sessionID else {
            return
        }
        if text.isEmpty {
            sessionDraftTexts.removeValue(forKey: sessionID)
        } else {
            sessionDraftTexts[sessionID] = text
        }
        if images.isEmpty {
            sessionDraftImages.removeValue(forKey: sessionID)
        } else {
            sessionDraftImages[sessionID] = images
        }
    }

    public func clearDraft(for sessionID: UUID) {
        sessionDraftTexts.removeValue(forKey: sessionID)
        sessionDraftImages.removeValue(forKey: sessionID)
    }

    public func togglePinSession(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].isPinned.toggle()
        persistSessions()
    }

    public func renameSession(id: UUID, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].title = String(clean.prefix(80))
        sessions[idx].updatedAt = Date()
        persistSessions()
    }

    public func filteredSessions(projectPath: String?, query: String) -> [AIChatSession] {
        let scoped: [AIChatSession]
        if let projectPath, !projectPath.isEmpty {
            let canonicalTarget = Self.canonicalizeProjectPath(projectPath)
            scoped = sessions.filter { session in
                let matchesProject = session.workspacePath.map {
                    Self.canonicalizeProjectPath($0) == canonicalTarget
                } ?? true
                return matchesProject
                    && isSessionCompatibleWithActiveBoundary(session)
                    && isSessionHistoryEligible(session)
            }
        } else {
            scoped = sessions.filter {
                isSessionCompatibleWithActiveBoundary($0) && isSessionHistoryEligible($0)
            }
        }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched: [AIChatSession]
        if trimmedQuery.isEmpty {
            matched = scoped
        } else {
            matched = scoped.filter { session in
                if session.title.localizedCaseInsensitiveContains(trimmedQuery)
                    || AIChatHistorySearchCore.makeExcerpt(text: session.title, query: trimmedQuery) != nil {
                    return true
                }
                let sessionMessages = liveMessages(for: session)
                return sessionMessages.contains { msg in
                    msg.role != .system && (
                        msg.text.localizedCaseInsensitiveContains(trimmedQuery)
                            || AIChatHistorySearchCore.makeExcerpt(text: msg.text, query: trimmedQuery) != nil
                    )
                }
            }
        }
        return matched.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    public func searchExcerpt(for session: AIChatSession, query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let sourceMessages = liveMessages(for: session)
        for msg in sourceMessages.reversed() where msg.role != .system {
            if let excerpt = AIChatHistorySearchCore.makeExcerpt(text: msg.text, query: trimmed) {
                return excerpt
            }
        }
        return nil
    }

    public func exportSessionMarkdown(sessionID: UUID) -> (filename: String, markdown: String)? {
        guard let session = sessions.first(where: { $0.id == sessionID }),
              isSessionHistoryEligible(session) else { return nil }
        let sourceMessages = liveMessages(for: session)
        let exportMessages: [AIChatExportMessage] = sourceMessages
            .filter { $0.role != .system }
            .map { msg in
                AIChatExportMessage(
                    role: msg.role.rawValue,
                    text: msg.text,
                    timestamp: msg.timestamp,
                    modelLabel: msg.modelLabel,
                    citations: msg.webCitations
                )
            }
        let resolvedModel = sourceMessages.reversed().compactMap(\.modelLabel).first ?? activeProfile?.resolvedModelID
        let markdown = AIChatHistorySearchCore.exportSessionMarkdown(
            title: session.title,
            modelName: resolvedModel,
            messages: exportMessages
        )
        let filename = AIChatHistorySearchCore.safeExportFilename(title: session.title)
        return (filename, markdown)
    }

    public func prepareEditAndResend(messageID: UUID) -> String? {
        stopGenerating()
        guard let idx = messages.firstIndex(where: { $0.id == messageID }),
              messages[idx].role == .user else {
            return nil
        }
        let originalText = messages[idx].text
        let kept = Array(messages.prefix(idx))
        if ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: kept.map(\.role.rawValue)) {
            setMessagesWithoutSync(kept)
            syncMessagesToActiveSession()
        } else {
            if let activeID = activeSessionID {
                clearDraft(for: activeID)
                sessions.removeAll { $0.id == activeID }
            }
            enterDraftState()
            persistSessions()
        }
        streamRevision &+= 1
        return originalText
    }

    /// Lightweight, non-persisted inline ghost-text completion for the code editor.
    /// Respects Business workspace isolation, task cancellation, and a strict 4-second timeout;
    /// never mutates `messages`, `sessions`, `isThinking`, or `streamState`.
    public func requestInlineGhostCompletion(
        fullText: String,
        cursorUTF16Offset: Int,
        fileName: String,
        language: String
    ) async -> String? {
        guard !Task.isCancelled else { return nil }
        guard let context = AIGhostTextCore.extractContext(
            fullText: fullText,
            cursorUTF16Offset: cursorUTF16Offset,
            fileName: fileName,
            language: language,
            maxPrefixChars: 2400,
            maxSuffixChars: 800
        ) else {
            return nil
        }

        guard let active = activeProfile else { return nil }
        let targetProfile: AIProviderProfile
        if isProfileBusinessIsolated(active) {
            targetProfile = active
        } else if enableSmartRouting,
                  let routed = resolvedProfileForIntent(.fastLookupOrCompact),
                  !isProfileBusinessIsolated(routed) {
            targetProfile = routed
        } else {
            targetProfile = active
        }

        // Skip SSH Codex bridge and unready profiles for lightweight inline ghost completions.
        guard targetProfile.format != .codexAccount,
              isProfileReadyForRequest(targetProfile) else {
            return nil
        }

        let credsResult = await resolveOutboundCredentials(for: targetProfile.id)
        guard !Task.isCancelled, case .success(let creds) = credsResult else {
            return nil
        }

        let prompt = AIGhostTextCore.buildCompletionPrompt(context: context)
        let stream = AIProviderClient.streamChat(
            format: creds.profile.format,
            baseURL: creds.profile.baseURL,
            apiKey: creds.apiKey,
            model: creds.model,
            systemPrompt: "",
            history: [AIChatTurn(role: .user, text: prompt)],
            temperature: 0.1,
            maxOutputTokens: 160,
            customConfig: creds.profile.customPostConfig,
            extraHeaders: creds.extraHeaders,
            enablePromptCaching: false,
            reasoningEffort: .fast,
            quotaAccountKey: AIQuotaTrackerService.shared.accountKey(for: creds.profile)
        )

        let rawOutput: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var acc = ""
                do {
                    for try await chunk in stream {
                        if Task.isCancelled { return nil }
                        acc += chunk
                        if acc.count >= 600 { break }
                    }
                } catch {
                    return acc.isEmpty ? nil : acc
                }
                return acc
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        guard !Task.isCancelled, let raw = rawOutput, !raw.isEmpty else {
            return nil
        }
        return AIGhostTextCore.sanitizeSuggestion(
            raw,
            prefix: context.prefix,
            suffix: context.suffix,
            maxLines: 8
        )
    }

    public func switchSession(to id: UUID) {
        guard activeSessionID != id else { return }
        guard let preIndex = sessions.firstIndex(where: { $0.id == id }),
              sessionMatchesCurrentProject(sessions[preIndex]),
              isSessionCompatibleWithActiveBoundary(sessions[preIndex]),
              isSessionHistoryEligible(sessions[preIndex]) else { return }
        stopGenerating()
        flushHistoryToDisk()
        let didPrune = pruneEmptySessionsInMemory()
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessionMatchesCurrentProject(sessions[index]),
              isSessionCompatibleWithActiveBoundary(sessions[index]),
              isSessionHistoryEligible(sessions[index]) else {
            if didPrune { persistSessions() }
            return
        }
        var boundPathChanged = false
        if let currentProjectPath, !currentProjectPath.isEmpty {
            let canonical = Self.canonicalizeProjectPath(currentProjectPath)
            if sessions[index].workspacePath != canonical {
                sessions[index].workspacePath = canonical
                boundPathChanged = true
            }
        }
        let target = sessions[index]
        activeSessionID = id
        setMessagesWithoutSync(target.messages)
        if boundPathChanged || didPrune {
            persistSessions()
        }
    }

    public func deleteSession(id: UUID) {
        let deletingActive = (activeSessionID == id)
        if deletingActive {
            stopGenerating()
        }
        clearDraft(for: id)
        sessions.removeAll { $0.id == id }
        if deletingActive {
            if let target = sessions
                .filter({
                    sessionMatchesCurrentProject($0)
                        && isSessionCompatibleWithActiveBoundary($0)
                        && ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: $0.messages.map(\.role.rawValue))
                })
                .sorted(by: { lhs, rhs in
                    if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                    return lhs.updatedAt > rhs.updatedAt
                })
                .first {
                activeSessionID = target.id
                setMessagesWithoutSync(target.messages)
            } else {
                enterDraftState()
            }
        }
        persistSessions()
    }
}
