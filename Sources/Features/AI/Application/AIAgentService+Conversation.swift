import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    // MARK: - Conversation

    public func clearConversation() {
        stopGenerating()
        if let activeID = activeSessionID {
            clearDraft(for: activeID)
            sessions.removeAll { $0.id == activeID }
        }
        enterDraftState()
        persistSessions()
    }

    public func stopGenerating() {
        let previousID = activeGenerationID
        activeGenerationID = UUID()
        AgentBackgroundCoordinator.shared.endJob(id: previousID)
        generationTask?.cancel()
        generationTask = nil
        isThinking = false
        streamState.flushNow()
        let activeStreamID = streamState.activeMessageID
        let liveText = streamState.streamingText
        let liveReasoning = streamState.streamingReasoning
        for idx in messages.indices where messages[idx].isStreaming {
            let existing: String
            if messages[idx].id == activeStreamID && liveText.count >= messages[idx].text.count {
                existing = liveText
            } else {
                existing = messages[idx].text
            }
            if messages[idx].id == activeStreamID && !liveReasoning.isEmpty {
                messages[idx].thinkingText = liveReasoning
            }
            messages[idx].text = (existing.isEmpty ? "" : existing + "\n\n") + "_(Đã dừng)_"
            messages[idx].isStreaming = false
            messages[idx].pendingCodexOperationID = nil
            messages[idx].pendingCodexProfileID = nil
        }
        streamState.finish()
        streamRevision &+= 1
    }

    public func markEditState(messageID: UUID, editID: UUID, newState: AgentProposedEdit.DecisionState) {
        var didMutateMessages = false
        if let mIdx = messages.firstIndex(where: { $0.id == messageID }),
           let eIdx = messages[mIdx].proposedEdits.firstIndex(where: { $0.id == editID }) {
            messages[mIdx].proposedEdits[eIdx].state = newState
            didMutateMessages = true
        }
        var didMutateSessions = false
        for sIdx in sessions.indices {
            if let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageID }),
               let eIdx = sessions[sIdx].messages[mIdx].proposedEdits.firstIndex(where: { $0.id == editID }) {
                sessions[sIdx].messages[mIdx].proposedEdits[eIdx].state = newState
                didMutateSessions = true
            }
        }
        if didMutateSessions && !didMutateMessages {
            persistSessions()
        }
    }

    public func acceptAllEdits(in messageID: UUID, applyHandler: (AgentProposedEdit) -> Bool) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        var editsCopy = messages[mIdx].proposedEdits
        var changed = false
        for eIdx in editsCopy.indices where editsCopy[eIdx].state == .pending {
            let edit = editsCopy[eIdx]
            guard applyHandler(edit) else { continue }
            editsCopy[eIdx].state = .applied
            changed = true
        }
        if changed {
            messages[mIdx].proposedEdits = editsCopy
        }
    }

    public func rejectAllEdits(in messageID: UUID) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        var editsCopy = messages[mIdx].proposedEdits
        var changed = false
        for eIdx in editsCopy.indices where editsCopy[eIdx].state == .pending {
            editsCopy[eIdx].state = .rejected
            changed = true
        }
        if changed {
            messages[mIdx].proposedEdits = editsCopy
        }
    }

    public func revertAppliedEdit(messageID: UUID, editID: UUID,
                                  restoreHandler: (AgentProposedEdit) -> Bool) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let eIdx = messages[mIdx].proposedEdits.firstIndex(where: { $0.id == editID }),
              messages[mIdx].proposedEdits[eIdx].state == .applied else { return }
        guard restoreHandler(messages[mIdx].proposedEdits[eIdx]) else { return }
        messages[mIdx].proposedEdits[eIdx].state = .pending
    }

    public func sendPrompt(
        userPrompt: String,
        workspaceTree: String,
        activeFilePath: String?,
        activeFileContent: String?,
        selectedSnippet: String?,
        lastConsoleOutput: String,
        attachedImages: [AIAttachmentImage] = [],
        diagnosticsSummary: String = "",
        gitDiffSummary: String = "",
        workspaceRootPath: String? = nil,
        projectMemoryContext: String = "",
        includeWorkspaceContext: Bool? = nil,
        existingFileReader: @escaping (String) -> String?
    ) async {
        let cleanPrompt = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!cleanPrompt.isEmpty || !attachedImages.isEmpty), !isThinking else { return }

        if let workspaceRootPath { activateProject(workspaceRootPath) }
        let routeIntent: SmartModelRouter.RouteIntent = (activeChatMode == .ask) ? .fastLookupOrCompact : .deepCoding
        let selectedProfile = resolvedProfileForIntent(routeIntent) ?? activeProfile
        ensureActiveSessionMatchesBoundary(for: selectedProfile)
        let userText = cleanPrompt.isEmpty ? "Hãy phân tích hình ảnh đính kèm và đề xuất chỉnh sửa." : cleanPrompt
        _ = ensureActiveSessionForUserMessage(for: selectedProfile, firstUserText: userText)
        messages.append(AIChatMessage(role: .user, text: userText, attachedImages: attachedImages, modeRaw: activeChatMode.rawValue))

        guard let profile = selectedProfile else {
            messages.append(AIChatMessage(
                role: .assistant,
                text: L10n.tr("Chưa có nhà cung cấp AI. Chạm tên mô hình ở đầu khung trợ lý rồi mở cài đặt AI để thêm nhà cung cấp hoặc điểm cuối riêng.", "No AI provider configured. Tap the model name in the Agent header and open AI settings to add a provider or custom endpoint."),
                isErrorReply: true
            ))
            return
        }
        if currentContextUsage(systemPromptChars: 6000).shouldAutoCompact {
            _ = compactActiveConversation(keepRecent: 6)
        }
        let key = apiKey(for: profile)
        if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot {
            if !localAuth.hasCredentials(for: profile) {
                messages.append(AIChatMessage(
                    role: .assistant,
                    text: L10n.tr("Tài khoản \(profile.name) chưa đăng nhập trên iPhone này. Mở cài đặt AI để đăng nhập trực tiếp mà không cần VPS.", "Account {0} is not signed in on this iPhone. Open AI settings to sign in directly without a VPS.", values: ["\(profile.name)"]),
                    isErrorReply: true
                ))
                return
            }
        } else if (profile.requiresAPIKey || profile.presetID == "github_models") && key.isEmpty && !(profile.localAccountID != nil && localAuth.hasCredentials(for: profile)) {
            let msg = profile.presetID == "github_models"
                ? "Cấu hình **GitHub Models (Free)** cần bạn đăng nhập GitHub trong 3012 (menu GitHub) hoặc nhập GitHub PAT vào **Cấu hình AI**."
                : "Cấu hình **\(profile.name)** chưa có API Key. Mở **Cấu hình AI** để nhập key (được lưu an toàn trong iOS Keychain)."
            messages.append(AIChatMessage(role: .assistant, text: msg, isErrorReply: true))
            return
        }

        // Resolve @mentions & /skills cleanly before invoking provider
        var fileSnapshots: [String: String] = [:]
        var missingFiles = Set<String>()
        if let activeFilePath, let activeFileContent { fileSnapshots[activeFilePath] = activeFileContent }
        let snapshotReader: (String) -> String? = { path in
            if let captured = fileSnapshots[path] { return captured }
            if missingFiles.contains(path) { return nil }
            if let content = existingFileReader(path) {
                fileSnapshots[path] = content
                return content
            }
            missingFiles.insert(path)
            return nil
        }
        let activeSkillInstructions = resolveActiveSkills(in: userText)
        let mentionedFilesBlock = resolveMentionedFiles(in: userText, activeFilePath: activeFilePath, existingFileReader: snapshotReader)
        let hasExplicitWorkspaceMention = hasExplicitContextMention(in: userText)
            || !mentionedFilesBlock.isEmpty
            || !activeSkillInstructions.isEmpty

        let isPlainChatMode: Bool
        if activeChatMode == .ask {
            if includeWorkspaceContext == true {
                isPlainChatMode = false
            } else {
                isPlainChatMode = !hasExplicitWorkspaceMention
            }
        } else {
            isPlainChatMode = false
        }

        let allowCodeEdits = (activeChatMode == .agent) || !activeSkillInstructions.isEmpty
        let memoryRootURL = workspaceRootPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let savedMemoryBlock = AIMemoryService.shared.memoryPromptContext(workspaceRoot: isPlainChatMode ? nil : memoryRootURL)
        let workspaceRulesBlock: String = {
            guard !isPlainChatMode, let workspaceRootPath, !workspaceRootPath.isEmpty else { return "" }
            let rootURL = URL(fileURLWithPath: workspaceRootPath, isDirectory: true)
            let rawDocs = WorkspaceRulesLoader.load(from: rootURL, maxTotalChars: 4000)
            let ruleDocs: [WorkspaceRuleDocument] = savedMemoryBlock.isEmpty ? rawDocs : rawDocs.compactMap { doc in
                let stripped = AIMemoryCore.stripManagedRulesBlock(doc.content)
                return stripped.isEmpty ? nil : WorkspaceRuleDocument(fileName: doc.fileName, content: stripped)
            }
            return WorkspaceRulesLoader.mergedPromptBlock(from: ruleDocs)
        }()

        isThinking = true
        let generationID = UUID()
        activeGenerationID = generationID
        let context = PromptContext(
            workspaceTree: workspaceTree,
            activeFilePath: activeFilePath,
            activeFileContent: activeFileContent,
            selectedSnippet: selectedSnippet,
            lastConsoleOutput: lastConsoleOutput,
            diagnosticsSummary: diagnosticsSummary,
            gitDiffSummary: gitDiffSummary,
            mentionedFilesBlock: mentionedFilesBlock,
            activeSkillInstructions: activeSkillInstructions,
            projectMemoryContext: projectMemoryContext,
            workspaceRulesBlock: workspaceRulesBlock,
            savedMemoryContext: savedMemoryBlock,
            isPlainChatMode: isPlainChatMode,
            allowCodeEdits: allowCodeEdits
        )
        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            await self.runGeneration(
                generationID: generationID,
                profileID: profile.id,
                apiKey: key,
                context: context,
                workspaceRootPath: workspaceRootPath,
                existingFileReader: snapshotReader
            )
        }
        generationTask = task
        await task.value
        if activeGenerationID == generationID {
            generationTask = nil
            isThinking = false
        }
    }

    private func hasExplicitContextMention(in prompt: String) -> Bool {
        let lower = prompt.lowercased()
        let ns = lower as NSString
        let tokens = ["@active", "@selection", "@problems", "@terminal", "@git"]
        for tok in tokens {
            let escaped = NSRegularExpression.escapedPattern(for: tok)
            let pattern = "(?:^|\\s)\(escaped)(?=$|[\\s.,!?;:)])"
            if let rx = try? NSRegularExpression(pattern: pattern, options: []),
               rx.firstMatch(in: lower, range: NSRange(location: 0, length: ns.length)) != nil {
                return true
            }
        }
        return false
    }

    public func resolveActiveSkills(in prompt: String) -> String {
        let lower = prompt.lowercased()
        let ns = lower as NSString
        let matched = allSkills.filter { skill in
            let escaped = NSRegularExpression.escapedPattern(for: skill.slashCommand.lowercased())
            let pattern = "(?:^|\\s)\(escaped)(?=$|[\\s.,!?;:)])"
            guard let rx = try? NSRegularExpression(pattern: pattern, options: []) else { return false }
            return rx.firstMatch(in: lower, range: NSRange(location: 0, length: ns.length)) != nil
        }
        guard !matched.isEmpty else { return "" }
        return matched.map { "Skill \($0.slashCommand) (\($0.title)): \($0.instruction)" }.joined(separator: "\n")
    }

    public func resolveMentionedFiles(
        in prompt: String,
        activeFilePath: String?,
        existingFileReader: (String) -> String?
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"@([A-Za-z0-9_\-./]+)"#) else { return "" }
        let ns = prompt as NSString
        let matches = regex.matches(in: prompt, range: NSRange(location: 0, length: ns.length))
        var seen: Set<String> = []
        var sections: [String] = []
        let reserved: Set<String> = ["active", "selection", "problems", "terminal", "git"]

        for m in matches where sections.count < 5 {
            let rawToken = ns.substring(with: m.range(at: 1))
            var token = rawToken.hasPrefix("./") ? String(rawToken.dropFirst(2)) : rawToken
            while let last = token.last, [".", ",", ";", ":", ")", "]", "!", "?"].contains(last) {
                token.removeLast()
            }
            guard !token.isEmpty else { continue }
            let low = token.lowercased()
            if reserved.contains(low) || seen.contains(token) { continue }
            guard !rawToken.hasPrefix("/"), WorkspaceManager.isSafeRelativeSyncPath(token) else { continue }
            if AgentContextSecretGuard.isSensitivePath(token) {
                seen.insert(token)
                sections.append("=== @\(token) ===\n[Skipped automatically by Secret Guard — do not send secret/key/env files to AI models]")
                continue
            }
            if token == activeFilePath { continue }
            seen.insert(token)
            if let body = existingFileReader(token) {
                let clipped = String(body.prefix(4500))
                sections.append("=== @\(token) ===\n\(clipped)")
            }
        }
        return sections.joined(separator: "\n\n")
    }
}
