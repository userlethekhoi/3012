import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    /// Re-attaches to an interrupted Codex VPS operation (`recoverOnly: true`) after app suspension or transient SSH loss.
    public func resumeCodexStream(
        messageID: UUID,
        existingFileReader: @escaping (String) -> String?
    ) async {
        guard !isThinking,
              let msg = messages.first(where: { $0.id == messageID }),
              let operationID = msg.pendingCodexOperationID else { return }
        guard let boundProfileID = msg.pendingCodexProfileID,
              let profile = self.profile(id: boundProfileID),
              profile.format == .codexAccount else {
            updateMessage(messageID) {
                $0.text += "\n\n_(Không thể khôi phục phiên Codex vì thiếu hoặc đã xoá hồ sơ Codex gốc gắn với yêu cầu này / Cannot resume Codex stream: original bound Codex profile is missing.)_"
                $0.isErrorReply = true
                $0.isStreaming = false
                $0.pendingCodexOperationID = nil
                $0.pendingCodexProfileID = nil
            }
            return
        }

        let workspaceRootPath = msg.workspacePath ?? currentProjectPath
        isThinking = true
        let generationID = UUID()
        activeGenerationID = generationID
        AgentBackgroundCoordinator.shared.beginJob(id: generationID, label: "Resume Codex")
        defer {
            AgentBackgroundCoordinator.shared.endJob(id: generationID)
        }
        updateMessage(messageID) {
            $0.isStreaming = true
        }
        streamState.begin(messageID: messageID)

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.activeGenerationID == generationID && self.streamState.activeMessageID == messageID {
                    self.streamState.finish()
                }
            }
            let stream = self.codexAccount.stream(
                profile: profile,
                system: "",
                history: [],
                operation: operationID,
                recoverOnly: true
            )
            var accumulated = ""
            var lastCheckpointAt = CFAbsoluteTimeGetCurrent()
            do {
                for try await chunk in stream {
                    guard self.activeGenerationID == generationID else { return }
                    accumulated += chunk
                    self.streamState.appendBuffered(text: chunk, reasoning: "")
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastCheckpointAt >= 2.5 {
                        self.updateMessage(messageID) { $0.text = accumulated }
                        lastCheckpointAt = now
                    }
                }
                guard self.activeGenerationID == generationID else { return }
                let (cleaned, parsedEdits) = Self.extractFileEdits(from: accumulated, existingFileReader: existingFileReader)
                let edits = parsedEdits.map { parsed -> AgentProposedEdit in
                    var edit = parsed
                    edit.workspacePath = workspaceRootPath
                    return edit
                }
                let testProposal = AgentTestProposal.extract(from: cleaned)
                self.updateMessage(messageID) {
                    $0.text = testProposal.text.isEmpty ? "(Xem đề xuất bên dưới / Review proposals below.)" : testProposal.text
                    $0.proposedTestCommand = testProposal.command
                    $0.proposedEdits = edits
                    $0.isStreaming = false
                    $0.pendingCodexOperationID = nil
                    $0.pendingCodexProfileID = nil
                }
                self.streamState.finish()
            } catch {
                guard self.activeGenerationID == generationID else { return }
                if Task.isCancelled || error is CancellationError {
                    self.finishStopped(messageID, accumulated: accumulated)
                } else {
                    let errMsg = error.localizedDescription
                    self.updateMessage(messageID) {
                        if !accumulated.isEmpty { $0.text = accumulated }
                        $0.text += "\n\n_(Khôi phục Codex thất bại: \(errMsg))_"
                        $0.isErrorReply = true
                        $0.isStreaming = false
                    }
                    self.evaluateQuotaFallback(
                        errorText: self.quotaErrorContext(for: error, fallbackText: errMsg),
                        for: profile
                    )
                    self.streamState.finish()
                }
            }
            if self.activeGenerationID == generationID {
                self.streamState.finish()
                self.streamRevision &+= 1
            }
        }
        generationTask = task
        await task.value
        if activeGenerationID == generationID {
            generationTask = nil
            isThinking = false
        }
    }

    func finishStopped(_ id: UUID, accumulated: String, reasoning: String = "") {
        updateMessage(id) {
            $0.text = (accumulated.isEmpty ? "" : accumulated + "\n\n") + "_(Đã dừng)_"
            if !reasoning.isEmpty {
                $0.thinkingText = reasoning
            }
            $0.isStreaming = false
            $0.pendingCodexOperationID = nil
            $0.pendingCodexProfileID = nil
        }
        streamState.finish()
    }

    func updateMessage(_ id: UUID, _ mutate: (inout AIChatMessage) -> Void) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        mutate(&messages[idx])
    }

    func friendlyErrorText(_ error: Error, profile: AIProviderProfile, model: String) -> String {
        let raw = error.localizedDescription
        switch (error as? AIProviderError)?.statusCode {
        case 401, 403:
            return L10n.tr("Lỗi xác thực với \(profile.name): API Key không hợp lệ hoặc không có quyền dùng model `\(model)`.\n\n\(raw)", "Authentication failed for {0}. The API key is invalid or does not grant access to model {1}. {2}", values: ["\(profile.name)", "\(model)", "\(raw)"])
        case 404:
            return L10n.tr("Model `\(model)` không tồn tại hoặc không hỗ trợ endpoint này. Hãy làm mới danh sách model hoặc chọn model khác.\n\n\(raw)", "Model {0} is unavailable or unsupported by this endpoint. Refresh the model list or choose another model. {1}", values: ["\(model)", "\(raw)"])
        case 429:
            return L10n.tr("\(profile.name) báo vượt hạn mức (rate limit / hết credit). Thử lại sau hoặc chuyển sang cấu hình khác.\n\n\(raw)", "{0} reached the rate or credit limit. Try again later or switch profiles. {1}", values: ["\(profile.name)", "\(raw)"])
        default:
            if let urlError = error as? URLError {
                switch urlError.code {
                case .notConnectedToInternet, .networkConnectionLost:
                    return L10n.tr("Không có kết nối mạng. Bạn có thể chuyển sang Apple On-Device hoặc Ollama/LM Studio trong mạng LAN để dùng offline.", "No network connection. You can use Apple on this device or Ollama and LM Studio on your local network.")
                case .cannotConnectToHost, .cannotFindHost, .timedOut:
                    return L10n.tr("Không kết nối được tới \(profile.baseURL). Kiểm tra Base URL.", "Cannot connect to {0}. Check the base URL.", values: ["\(profile.baseURL)"]) + (profile.isLocal ? " " + L10n.tr("Kiểm tra máy chủ cục bộ đang chạy và iPhone cùng mạng Wi-Fi.", "Check that the local server is running and your iPhone is on the same Wi-Fi network.") : "")
                default:
                    break
                }
            }
            return L10n.tr("Lỗi khi gọi \(profile.name): \(raw)", "Error calling {0}: {1}", values: ["\(profile.name)", "\(raw)"])
        }
    }

    func buildHistory(maxTurns: Int = 12) -> [AIChatTurn] {
        let nonStreaming = messages.filter { !$0.isStreaming }
        var compactionPrefix: String? = nil
        var conversational: [AIChatMessage] = []
        for msg in nonStreaming {
            if msg.role == .system {
                if msg.text.hasPrefix("[Compacted Conversation Memory") {
                    compactionPrefix = msg.text
                }
                continue
            }
            conversational.append(msg)
        }

        var turns: [AIChatTurn] = []
        for (idx, msg) in conversational.enumerated() {
            var text = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if idx < conversational.count - 1 {
                text = Self.compactFileEditBlocks(in: text)
            }
            if msg.role == .assistant && !msg.toolSteps.isEmpty {
                let toolAudit = msg.toolSteps.prefix(6).map { step -> String in
                    let cleanSummary = step.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    return cleanSummary.isEmpty ? step.toolName : "\(step.toolName)(\(String(cleanSummary.prefix(40))))"
                }.joined(separator: ", ")
                let extra = msg.toolSteps.count > 6 ? " +\(msg.toolSteps.count - 6)" : ""
                let auditLine = "[Tools used: \(toolAudit)\(extra)]"
                if !text.contains("[Tools used:") {
                    text = text.isEmpty ? auditLine : text + "\n" + auditLine
                }
            }
            guard !text.isEmpty || !msg.attachedImages.isEmpty else { continue }
            let role: AIChatTurn.Role = msg.role == .user ? .user : .assistant
            if let last = turns.last, last.role == role {
                turns[turns.count - 1] = AIChatTurn(
                    role: role,
                    text: last.text + (text.isEmpty ? "" : "\n\n" + text),
                    attachments: last.attachments + msg.attachedImages
                )
            } else {
                turns.append(AIChatTurn(role: role, text: text, attachments: msg.attachedImages))
            }
        }
        var recent = Array(turns.suffix(max(2, maxTurns)))
        while let first = recent.first, first.role == .assistant {
            recent.removeFirst()
        }
        // Only attach heavy image payloads on the last 2 turns so older images are never re-uploaded repeatedly.
        let keepImagesFrom = max(0, recent.count - 2)
        for i in 0..<keepImagesFrom where !recent[i].attachments.isEmpty {
            let count = recent[i].attachments.count
            let note = recent[i].text.isEmpty ? "[Attached \(count) image(s)]" : recent[i].text
            recent[i] = AIChatTurn(role: recent[i].role, text: note, attachments: [])
        }
        if let summary = compactionPrefix, !summary.isEmpty {
            if let firstUserIdx = recent.firstIndex(where: { $0.role == .user }) {
                let original = recent[firstUserIdx]
                recent[firstUserIdx] = AIChatTurn(
                    role: .user,
                    text: summary + "\n\n" + original.text,
                    attachments: original.attachments
                )
            }
        }
        return recent
    }

    private static func compactFileEditBlocks(in text: String) -> String {
        var output = text
        for tag in ["file_edit", "file_patch"] {
            guard output.contains("<\(tag)"),
                  let regex = try? NSRegularExpression(pattern: "<\(tag)\\b[^>]*path\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>[\\s\\S]*?</\(tag)>", options: []) else {
                continue
            }
            let ns = output as NSString
            let matches = regex.matches(in: output, options: [], range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let path = ns.substring(with: match.range(at: 1))
                if let swiftRange = Range(match.range, in: output) {
                    output.replaceSubrange(swiftRange, with: "[\(tag): \(path)]")
                }
            }
        }
        return output
    }

    func buildSystemPrompt(_ ctx: PromptContext) -> String {
        let userInstructions = customUserInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedMemory = ctx.savedMemoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if ctx.isPlainChatMode {
            var plainParts: [String] = []
            if !userInstructions.isEmpty { plainParts.append(userInstructions) }
            if !savedMemory.isEmpty { plainParts.append(savedMemory) }
            return plainParts.joined(separator: "\n\n")
        }

        var sections: [String] = []
        if !userInstructions.isEmpty {
            sections.append(userInstructions)
        }
        if !savedMemory.isEmpty {
            sections.append(savedMemory)
        }
        sections.append("Workspace context attached below. \(AppLanguage.current.assistantInstruction) Keep explanations concise.")

        if ctx.allowCodeEdits {
            sections.append("""
            When proposing edits to an existing file, prefer surgical SEARCH/REPLACE patches:
            <file_patch path="relative/path/to/file.ext">
            <<<<<<< SEARCH
            exact existing lines with enough surrounding context to match uniquely
            =======
            replacement lines
            >>>>>>> REPLACE
            </file_patch>
            To create a new file or replace a short file completely, output the complete file content inside:
            <file_edit path="relative/path/to/file.ext">
            ...full file content...
            </file_edit>
            Do NOT wrap <file_patch> or <file_edit> inside markdown code fences. You may output multiple blocks in one reply.
            To propose an SSH test command for user approval, emit one <test_command>shell command</test_command> outside file edits. Never claim tests passed without actual exit-code/log evidence.
            """)
        }

        let effectiveWorkspaceRules = savedMemory.isEmpty
            ? ctx.workspaceRulesBlock
            : AIMemoryCore.stripManagedRulesBlock(ctx.workspaceRulesBlock)
        if !effectiveWorkspaceRules.isEmpty { sections.append(effectiveWorkspaceRules) }
        sections.append(activeChatMode.systemInstruction)
        if !ctx.projectMemoryContext.isEmpty { sections.append(ctx.projectMemoryContext) }
        if !ctx.activeSkillInstructions.isEmpty {
            sections.append("Active Slash Skills:\n\(ctx.activeSkillInstructions)")
        }
        if !ctx.workspaceTree.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("Workspace files:\n\(ctx.workspaceTree)")
        }
        if let activePath = ctx.activeFilePath, !activePath.isEmpty {
            sections.append("Active file: \(activePath)")
        }
        if let snippet = ctx.selectedSnippet, !snippet.isEmpty {
            sections.append("Selected snippet:\n\(snippet)")
        }
        if let activeContent = ctx.activeFileContent, !activeContent.isEmpty {
            sections.append("Active file content:\n\(activeContent)")
        }
        if !ctx.mentionedFilesBlock.isEmpty {
            sections.append("Referenced @files:\n\(ctx.mentionedFilesBlock)")
        }
        if !ctx.diagnosticsSummary.isEmpty {
            sections.append("Current @problems diagnostics:\n\(ctx.diagnosticsSummary)")
        }
        if !ctx.gitDiffSummary.isEmpty {
            sections.append("Current @git status/diff:\n\(ctx.gitDiffSummary)")
        }
        let consoleTail = String(ctx.lastConsoleOutput.suffix(1800)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !consoleTail.isEmpty {
            sections.append("Latest @terminal / console output:\n\(consoleTail)")
        }

        return sections.joined(separator: "\n\n")
    }

    /// The on-device model has a small context window, so the context is trimmed aggressively.
    func buildCompactSystemPrompt(_ ctx: PromptContext) -> String {
        let userInstructions = customUserInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedMemory = ctx.savedMemoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if ctx.isPlainChatMode {
            var plainParts: [String] = []
            if !userInstructions.isEmpty { plainParts.append(String(userInstructions.prefix(1500))) }
            if !savedMemory.isEmpty { plainParts.append(String(savedMemory.prefix(1200))) }
            return plainParts.joined(separator: "\n\n")
        }

        var parts: [String] = []
        if !userInstructions.isEmpty {
            parts.append(String(userInstructions.prefix(1000)))
        }
        if !savedMemory.isEmpty {
            parts.append(String(savedMemory.prefix(1200)))
        }
        parts.append("Workspace context attached below. \(AppLanguage.current.assistantInstruction) Be concise.")
        if ctx.allowCodeEdits {
            parts.append("""
            To edit a file, output the complete file inside <file_edit path="relative/path">...</file_edit>.
            To propose an SSH test for approval: <test_command>shell command</test_command>. Never claim it ran without evidence.
            """)
        }
        let effectiveWorkspaceRules = savedMemory.isEmpty
            ? ctx.workspaceRulesBlock
            : AIMemoryCore.stripManagedRulesBlock(ctx.workspaceRulesBlock)
        if !effectiveWorkspaceRules.isEmpty {
            parts.append("Rules:\n\(String(effectiveWorkspaceRules.prefix(1200)))")
        }
        if let activePath = ctx.activeFilePath, !activePath.isEmpty {
            parts.append("Active file: \(activePath)")
        }
        if let snippet = ctx.selectedSnippet, !snippet.isEmpty {
            parts.append("Selection:\n\(String(snippet.prefix(1200)))")
        }
        if let file = ctx.activeFileContent, !file.isEmpty {
            parts.append("File content:\n\(String(file.prefix(4000)))")
        }
        if !ctx.projectMemoryContext.isEmpty {
            parts.append("Project memory: \(String(ctx.projectMemoryContext.prefix(2000)))")
        }
        let consoleTail = String(ctx.lastConsoleOutput.suffix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !consoleTail.isEmpty {
            parts.append("Console: \(consoleTail)")
        }
        return parts.joined(separator: "\n\n")
    }
}
