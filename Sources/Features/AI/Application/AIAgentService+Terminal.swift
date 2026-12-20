import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    // MARK: - Terminal Coding Agent CLI (claude / opencode / ai)
    public func runTerminalAgentCLI(
        cliName: String,
        rawArgs: String,
        cwd: URL,
        workspace: WorkspaceManager,
        lastConsoleOutput: String,
        onPrint: @escaping @MainActor (String) -> Void
    ) async {
        let generationRoot = workspace.rootURL
        let trimmed = rawArgs.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let firstCmd = tokens.first.map { String($0).lowercased() } ?? ""
        let restArg = tokens.count > 1 ? String(tokens[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

        if firstCmd == "help" || firstCmd == "--help" || firstCmd == "-h" {
            onPrint("""
            \(cliName) — 3012 On-Device AI Coding CLI (Full Workspace Sandbox Access)
            Usage:
              \(cliName) "<prompt>"        Run AI task reading/writing files directly in current folder
              \(cliName)                   Enter interactive \(cliName) REPL mode
              \(cliName) auth <API_KEY>    Save API key to iOS Keychain (auto-detects Claude/OpenAI/Gemini/OpenRouter/DeepSeek)
              \(cliName) models            List configured AI provider profiles & active model
              \(cliName) model <model_id>  Pin specific model ID (or switch profile by name)
              \(cliName) clear             Reset conversation context
            \n
            """)
            return
        }

        if firstCmd == "clear" || firstCmd == "/clear" {
            clearConversation()
            onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Cleared conversation history.\n")
            return
        }

        if firstCmd == "models" || firstCmd == "/models" {
            if profiles.isEmpty {
                onPrint("No AI profiles configured yet. Run: \(cliName) auth <YOUR_API_KEY>\n")
                return
            }
            onPrint("Configured AI Profiles (active: *):\n")
            for p in profiles {
                let mark = (p.id == activeProfile?.id) ? "*" : " "
                let mod = p.resolvedModelID.isEmpty ? "(auto-latest)" : p.resolvedModelID
                let hasCreds = !p.needsAuthToken
                    || !apiKey(for: p).isEmpty
                    || (p.localAccountID != nil && localAuth.hasCredentials(for: p))
                onPrint("  \(mark) \(p.name) | model: \(mod) | key: \(hasCreds ? "OK" : "MISSING")\n")
            }
            return
        }

        if firstCmd == "model" || firstCmd == "/model" {
            if restArg.isEmpty {
                onPrint("Active: \(activeProfile?.name ?? "None") -> \(modelName)\n")
                return
            }
            if let matchedProfile = profiles.first(where: { $0.name.localizedCaseInsensitiveContains(restArg) || $0.presetID.localizedCaseInsensitiveContains(restArg) }) {
                setActiveProfile(matchedProfile.id)
                onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Switched profile to \(matchedProfile.name) (\(modelName)).\n")
            } else if let current = activeProfile {
                selectFixedModel(restArg, for: current.id)
                onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Pinned model to \(restArg) on \(current.name).\n")
            } else {
                onPrint("No active profile. Run: \(cliName) auth <YOUR_API_KEY>\n")
            }
            return
        }

        if firstCmd == "auth" || firstCmd == "/key" || firstCmd == "login" {
            guard !restArg.isEmpty else {
                onPrint("Usage: \(cliName) auth <YOUR_API_KEY>\n")
                return
            }
            var targetID = activeProfile?.id
            if targetID == nil {
                let detectedPresetID: String = {
                    if restArg.hasPrefix("sk-ant-") { return "anthropic" }
                    if restArg.hasPrefix("AIza") { return "gemini" }
                    if restArg.hasPrefix("sk-or-") { return "openrouter" }
                    if restArg.hasPrefix("gsk_") { return "groq" }
                    if cliName == "claude" { return "anthropic" }
                    return "openai"
                }()
                if let preset = AIProviderPreset.preset(id: detectedPresetID) {
                    targetID = addProfile(preset: preset)
                }
            }
            if let id = targetID, let p = profile(id: id) {
                setAPIKey(restArg, for: id)
                onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Saved API key securely in iOS Keychain for \(p.name).\n")
                let ok = await refreshModels(for: id, announceChanges: false)
                if ok {
                    onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Active model ready: \(modelName)\n")
                }
            }
            return
        }

        let promptText = stripSurroundingQuotes(trimmed)
        guard !promptText.isEmpty else { return }
        guard !isThinking else {
            onPrint("\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Agent is already generating a response. Stop it first before starting another CLI request.\n")
            return
        }
        if activeProfile?.format == .codexAccount {
            onPrint("ChatGPT/Codex account: mở AI Chat để gửi yêu cầu và duyệt diff. Terminal Agent dùng cấu hình API riêng.\n")
            return
        }

        let relCWD = workspace.relativePath(for: cwd)
        let displayDir = (WorkspaceManager.canonicalPath(cwd) == WorkspaceManager.canonicalPath(workspace.rootURL)) ? "." : relCWD
        onPrint("\u{001B}[36m[SCAN]\u{001B}[0m Reading files in \(displayDir) (Full Sandbox Access)...\n")

        let (scannedTree, scannedSnapshot) = collectDirectoryContext(cwd: cwd, workspace: workspace)

        guard var active = activeProfile, isProfileReadyForRequest(active) else {
            await offlineSynthesizeCLIResponse(cliName: cliName, prompt: promptText, cwd: cwd, workspace: workspace, scannedTree: scannedTree, onPrint: onPrint)
            return
        }

        var hydratedActive = hydratedProfile(active)
        let cliAuth: (apiKey: String, extraHeaders: [String: String])
        do {
            cliAuth = try await resolveOutboundAuth(for: hydratedActive)
        } catch {
            onPrint("\u{001B}[31m[\(cliName.uppercased()) AUTH]\u{001B}[0m \(error.localizedDescription)\n")
            return
        }
        var model = hydratedActive.resolvedModelID
        if model.isEmpty && hydratedActive.format != .customPost {
            _ = await refreshModels(for: hydratedActive.id, announceChanges: false)
            if let refreshed = profile(id: hydratedActive.id) {
                active = hydratedProfile(refreshed)
                hydratedActive = active
                model = active.resolvedModelID
            }
        }
        let allowsEmptyModel = (hydratedActive.format == .customPost) && (hydratedActive.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            onPrint("\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Could not resolve model ID. Switching to built-in offline scaffolder...\n")
            await offlineSynthesizeCLIResponse(cliName: cliName, prompt: promptText, cwd: cwd, workspace: workspace, scannedTree: scannedTree, onPrint: onPrint)
            return
        }
        guard !isThinking else {
            onPrint("\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Another agent request started while preparing models. Please try again.\n")
            return
        }

        let displayModel = model.isEmpty ? "custom-post" : model
        onPrint("\u{001B}[1;35m[\(cliName.uppercased()) • \(displayModel)]\u{001B}[0m Thinking & editing files...\n")
        activateProject(WorkspaceManager.canonicalPath(workspace.rootURL))
        ensureActiveSessionMatchesBoundary(for: hydratedActive)
        let cliUserText = "[\(cliName) CLI @ \(displayDir)] \(promptText)"
        _ = ensureActiveSessionForUserMessage(for: hydratedActive, firstUserText: cliUserText)
        messages.append(AIChatMessage(role: .user, text: cliUserText))

        let cliSavedMemoryBlock = AIMemoryService.shared.memoryPromptContext(workspaceRoot: workspace.rootURL)
        let cliRawRuleDocs = WorkspaceRulesLoader.load(from: workspace.rootURL, maxTotalChars: 3000)
        let cliRuleDocs: [WorkspaceRuleDocument] = cliSavedMemoryBlock.isEmpty ? cliRawRuleDocs : cliRawRuleDocs.compactMap { doc in
            let stripped = AIMemoryCore.stripManagedRulesBlock(doc.content)
            return stripped.isEmpty ? nil : WorkspaceRuleDocument(fileName: doc.fileName, content: stripped)
        }
        let cliRulesBlock = WorkspaceRulesLoader.mergedPromptBlock(from: cliRuleDocs)
        let activeTabInfo: (relPath: String?, contentAppend: String) = {
            guard let tab = workspace.activeTab else { return (nil, "") }
            let rel = workspace.relativePath(for: tab.fileURL)
            let logicalRel = Self.logicalRelativePath(of: tab.fileURL, under: workspace.rootURL)
            let tabCanon = WorkspaceManager.canonicalPath(tab.fileURL)
            if AgentContextSecretGuard.isSensitivePath(rel)
                || (logicalRel.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false)
                || AgentContextSecretGuard.isSensitivePath(tabCanon)
                || (logicalRel.map { WorkspaceManager.hasSymlinkInRelativeChain($0, under: workspace.rootURL) } ?? false)
                || tab.isReadOnlyLargeFile {
                return (rel, "")
            }
            return (rel, "\n--- ACTIVE TAB ---\n\(String(tab.content.prefix(12_000)))")
        }()
        let cliContext = PromptContext(
            workspaceTree: scannedTree,
            activeFilePath: activeTabInfo.relPath,
            activeFileContent: scannedSnapshot + activeTabInfo.contentAppend,
            selectedSnippet: nil,
            lastConsoleOutput: lastConsoleOutput,
            diagnosticsSummary: "",
            gitDiffSummary: "",
            mentionedFilesBlock: "",
            activeSkillInstructions: resolveActiveSkills(in: promptText),
            workspaceRulesBlock: cliRulesBlock,
            savedMemoryContext: cliSavedMemoryBlock
        )
        let systemPrompt = hydratedActive.format == .appleOnDevice
            ? buildCompactSystemPrompt(cliContext)
            : buildSystemPrompt(cliContext)

        let finalProfile = hydratedActive
        let finalModel = model
        let generationID = UUID()
        activeGenerationID = generationID
        isThinking = true
        AgentBackgroundCoordinator.shared.beginJob(id: generationID, label: "Terminal CLI Agent")
        defer {
            AgentBackgroundCoordinator.shared.endJob(id: generationID)
        }

        let cliTask = Task { [weak self] () -> Void in
            guard let self else { return }
            let stream = AIProviderClient.streamChat(
                format: finalProfile.format,
                baseURL: finalProfile.baseURL,
                apiKey: cliAuth.apiKey,
                model: finalModel,
                systemPrompt: systemPrompt,
                history: [AIChatTurn(role: .user, text: promptText)],
                temperature: finalProfile.useCustomTemperature ? finalProfile.temperature : nil,
                maxOutputTokens: finalProfile.maxOutputTokens,
                customConfig: finalProfile.customPostConfig,
                extraHeaders: cliAuth.extraHeaders,
                enablePromptCaching: finalProfile.enablePromptCaching,
                reasoningEffort: self.reasoningEffort,
                quotaAccountKey: AIQuotaTrackerService.shared.accountKey(for: finalProfile)
            )

            var accumulated = ""
            do {
                for try await chunk in stream {
                    guard self.activeGenerationID == generationID else { return }
                    accumulated += chunk
                    onPrint(chunk)
                }
                guard self.activeGenerationID == generationID else { return }
                guard workspace.rootURL == generationRoot else {
                    onPrint("\n[3012] Workspace changed; skipped applying the response.\n")
                    return
                }
                let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
                let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
                let (cleaned, rawEdits) = Self.extractFileEdits(from: accumulated) { rel in
                    let resolvedRel = self.resolveWorkspaceRelativePath(rel, cwd: cwd, workspace: workspace)
                    guard WorkspaceManager.isSafeRelativeSyncPath(resolvedRel),
                          !WorkspaceManager.hasSymlinkInRelativeChain(resolvedRel, under: workspace.rootURL),
                          !AgentContextSecretGuard.isSensitivePath(resolvedRel) else { return nil }
                    let targetURL = workspace.rootURL.appendingPathComponent(resolvedRel)
                    let targetCanon = WorkspaceManager.canonicalPath(targetURL)
                    guard targetCanon.hasPrefix(rootPrefix) else { return nil }
                    let canonicalRel = String(targetCanon.dropFirst(rootPrefix.count))
                    guard !AgentContextSecretGuard.isSensitivePath(canonicalRel),
                          !AgentContextSecretGuard.isSensitivePath(targetCanon) else { return nil }
                    return TextFileTransaction.readSnapshot(at: targetURL, maxBytes: 256 * 1024)
                }

                var finalEdits = rawEdits
                if !finalEdits.isEmpty {
                    onPrint("\n")
                    for idx in finalEdits.indices {
                        let finalRel = self.resolveWorkspaceRelativePath(finalEdits[idx].relativePath, cwd: cwd, workspace: workspace)
                        let safeTargetURL = try? ProjectFileAccess.target(finalRel, root: workspace.rootURL)
                        let targetCanon = safeTargetURL.map { WorkspaceManager.canonicalPath($0) }
                        let canonicalRel = targetCanon.flatMap { $0.hasPrefix(rootPrefix) ? String($0.dropFirst(rootPrefix.count)) : nil }
                        guard WorkspaceManager.isSafeRelativeSyncPath(finalRel),
                              !WorkspaceManager.hasSymlinkInRelativeChain(finalRel, under: workspace.rootURL),
                              !AgentContextSecretGuard.isSensitivePath(finalRel),
                              let targetCanon,
                              let canonicalRel,
                              !AgentContextSecretGuard.isSensitivePath(canonicalRel),
                              !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
                            finalEdits[idx].state = .rejected
                            onPrint("\u{001B}[31m[SKIP]\u{001B}[0m Unsafe or sensitive path rejected: \(finalEdits[idx].relativePath)\n")
                            continue
                        }
                        var resolvedEdit = AgentProposedEdit(
                            relativePath: finalRel,
                            oldContent: finalEdits[idx].previousContent,
                            newContent: finalEdits[idx].newContent
                        )
                        resolvedEdit.workspacePath = rootCanon
                        resolvedEdit.state = .pending
                        finalEdits[idx] = resolvedEdit
                        if workspace.isApplyingAgentCheckpoint {
                            onPrint("\u{001B}[33m[PENDING]\u{001B}[0m Checkpoint busy; kept \(finalRel) pending.\n")
                            continue
                        }
                        guard workspace.applyProposedAgentEdit(resolvedEdit) else {
                            onPrint("[3012] Could not save \(finalRel); kept the proposal pending.\n")
                            continue
                        }
                        resolvedEdit.state = .applied
                        finalEdits[idx] = resolvedEdit
                        let lines = finalEdits[idx].newContent.components(separatedBy: "\n").count
                        onPrint("\u{001B}[1;32m[WRITE]\u{001B}[0m \(finalRel) (\(lines) lines) -> opened in Editor.\n")
                    }
                } else {
                    onPrint("\n")
                }
                guard self.currentProjectPath == rootCanon else { return }
                self.ensureActiveSessionMatchesBoundary(for: finalProfile)
                self.messages.append(AIChatMessage(role: .assistant, text: cleaned.isEmpty ? accumulated : cleaned, proposedEdits: finalEdits, modelLabel: finalModel))
                self.recordTokenTelemetry(
                    projectPath: workspace.rootURL.path,
                    providerName: finalProfile.name,
                    modelID: displayModel,
                    promptText: systemPrompt + "\n" + promptText,
                    outputText: accumulated,
                    profileID: finalProfile.id
                )
                self.persistSessions()
            } catch {
                if Task.isCancelled || error is CancellationError {
                    onPrint("\n\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Stopped.\n")
                } else {
                    onPrint("\n\u{001B}[31m[\(cliName.uppercased()) ERROR]\u{001B}[0m \(error.localizedDescription)\n")
                }
            }
        }
        generationTask = cliTask
        await cliTask.value
        if activeGenerationID == generationID {
            generationTask = nil
            isThinking = false
        }
    }

    private static func logicalRelativePath(of url: URL, under root: URL) -> String? {
        func normalizePrivatePrefix(_ raw: String) -> String {
            var p = raw
            if p.hasPrefix("/private/var/") || p.hasPrefix("/private/tmp/") {
                p = String(p.dropFirst("/private".count))
            }
            while p.count > 1 && p.hasSuffix("/") {
                p.removeLast()
            }
            return p
        }
        let rootPath = normalizePrivatePrefix(root.standardizedFileURL.path)
        let targetPath = normalizePrivatePrefix(url.standardizedFileURL.path)
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard targetPath.hasPrefix(prefix) else { return nil }
        let rel = String(targetPath.dropFirst(prefix.count))
        return rel.isEmpty ? nil : rel
    }

    private func collectDirectoryContext(cwd: URL, workspace: WorkspaceManager) -> (tree: String, contents: String) {
        let tree = workspace.workspaceSummaryTree()
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        var urls: [URL] = []
        if let items = try? FileManager.default.contentsOfDirectory(
            at: cwd,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for u in items {
                let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if vals?.isSymbolicLink == true { continue }
                if vals?.isDirectory != true { urls.append(u) }
                if urls.count == 12 { break }
            }
        }
        if urls.count < 8 {
            for u in workspace.flattenFiles(in: workspace.fileTree) where !urls.contains(u) {
                urls.append(u)
                if urls.count == 12 { break }
            }
        }
        var budget = 22_000
        var blocks: [String] = []
        for url in urls.prefix(12) {
            guard let logicalRel = Self.logicalRelativePath(of: url, under: workspace.rootURL),
                  !WorkspaceManager.hasSymlinkInRelativeChain(logicalRel, under: workspace.rootURL) else {
                continue
            }
            let targetCanon = WorkspaceManager.canonicalPath(url)
            guard targetCanon.hasPrefix(rootPrefix) else { continue }
            let canonicalRel = String(targetCanon.dropFirst(rootPrefix.count))
            if AgentContextSecretGuard.isSensitivePath(logicalRel)
                || AgentContextSecretGuard.isSensitivePath(canonicalRel)
                || AgentContextSecretGuard.isSensitivePath(targetCanon) {
                continue
            }
            guard budget > 0,
                  let text = TextFileTransaction.readSnapshot(at: url, maxBytes: 64 * 1024),
                  !text.isEmpty else { continue }
            let clipped = String(text.prefix(min(budget, 4_000)))
            budget -= clipped.count
            blocks.append("=== FILE: \(canonicalRel) ===\n\(clipped)")
        }
        return (tree, blocks.joined(separator: "\n\n"))
    }

    private func resolveWorkspaceRelativePath(_ rawPath: String, cwd: URL, workspace: WorkspaceManager) -> String {
        let cleaned = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if WorkspaceManager.canonicalPath(cwd) == WorkspaceManager.canonicalPath(workspace.rootURL) {
            return cleaned
        }
        let relCWD = workspace.relativePath(for: cwd)
        let rootCandidate = workspace.rootURL.appendingPathComponent(cleaned)
        if cleaned.hasPrefix(relCWD + "/") || FileManager.default.fileExists(atPath: rootCandidate.path) {
            return cleaned
        }
        return "\(relCWD)/\(cleaned)"
    }

    private func stripSurroundingQuotes(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2, ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    private func offlineSynthesizeCLIResponse(
        cliName: String,
        prompt: String,
        cwd: URL,
        workspace: WorkspaceManager,
        scannedTree: String,
        onPrint: @escaping @MainActor (String) -> Void
    ) async {
        let lower = prompt.lowercased()
        let explicitFile = extractFilename(from: prompt)
        onPrint("\u{001B}[1;33m[\(cliName.uppercased()) LOCAL]\u{001B}[0m Running offline workspace assistant (no API key required)...\n")

        if let fileName = explicitFile {
            let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
            let codeBody: String = {
                switch ext {
                case "html", "htm":
                    return "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n  <meta charset=\"UTF-8\" />\n  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\" />\n  <title>\(fileName)</title>\n</head>\n<body>\n  <h1>Generated by 3012 \(cliName) CLI</h1>\n  <p>Prompt: \(prompt)</p>\n</body>\n</html>\n"
                case "js", "mjs":
                    if lower.contains("bot") || lower.contains("telegram") {
                        return "const token = process.env.TELEGRAM_BOT_TOKEN || '';\nconst bot = new TelegramBot(token);\nbot.onCommand('start', async (msg) => {\n  await bot.sendMessage(msg.chat.id, 'Hello from 3012 \(cliName) CLI!');\n});\nbot.startPolling(1200);\n"
                    }
                    return "// Generated by 3012 \(cliName) CLI\nconsole.log('Running \(fileName) on 3012!');\n"
                case "py":
                    return "# Generated by 3012 \(cliName) CLI\ndef main():\n    print(\"Hello from \(fileName)!\")\n\nif __name__ == \"__main__\":\n    main()\n"
                case "cpp", "cc":
                    return "#include <iostream>\nusing namespace std;\nint main() {\n    cout << \"Hello from \(fileName)!\" << endl;\n    return 0;\n}\n"
                case "c":
                    return "#include <stdio.h>\nint main(void) {\n    printf(\"Hello from \(fileName)!\\n\");\n    return 0;\n}\n"
                default:
                    return "// \(fileName) — generated by 3012 \(cliName) CLI\n// Task: \(prompt)\n"
                }
            }()
            let finalRel = resolveWorkspaceRelativePath(fileName, cwd: cwd, workspace: workspace)
            let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
            let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
            let targetURL = workspace.rootURL.appendingPathComponent(finalRel)
            let targetCanon = WorkspaceManager.canonicalPath(targetURL)
            let canonicalRel = targetCanon.hasPrefix(rootPrefix) ? String(targetCanon.dropFirst(rootPrefix.count)) : nil
            guard WorkspaceManager.isSafeRelativeSyncPath(finalRel),
                  !WorkspaceManager.hasSymlinkInRelativeChain(finalRel, under: workspace.rootURL),
                  !AgentContextSecretGuard.isSensitivePath(finalRel),
                  let canonicalRel,
                  !AgentContextSecretGuard.isSensitivePath(canonicalRel),
                  !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
                onPrint("\u{001B}[31m[SKIP]\u{001B}[0m Unsafe or sensitive path rejected: \(finalRel)\n")
                onPrint("\u{001B}[36m[TIP]\u{001B}[0m Run '\(cliName) auth <YOUR_API_KEY>' or configure Agent Settings to enable full LLM coding streaming.\n")
                return
            }
            guard !FileManager.default.fileExists(atPath: targetURL.path) else {
                onPrint("\u{001B}[33m[\(cliName.uppercased()) LOCAL]\u{001B}[0m Refused to overwrite existing file '\(finalRel)' in offline mode. Configure an AI provider to edit existing files safely.\n")
                onPrint("\u{001B}[36m[TIP]\u{001B}[0m Run '\(cliName) auth <YOUR_API_KEY>' or configure Agent Settings to enable full LLM coding streaming.\n")
                return
            }
            guard workspace.applyAgentFileEdit(relativePath: finalRel, newContent: codeBody) else {
                onPrint("[3012] Could not save \(finalRel).\n")
                return
            }
            onPrint("\u{001B}[1;32m[WRITE]\u{001B}[0m Created \(finalRel) and opened it in 3012 Editor.\n")
        } else {
            onPrint("Workspace files scanned:\n\(scannedTree)\n")
        }
        onPrint("\u{001B}[36m[TIP]\u{001B}[0m Run '\(cliName) auth <YOUR_API_KEY>' or configure Agent Settings to enable full LLM coding streaming.\n")
    }

    private func extractFilename(from text: String) -> String? {
        let pattern = #"\b([A-Za-z0-9_\-./]+\.(?:html|htm|css|js|ts|py|c|cpp|h|hpp|swift|json|md|txt|sh|xm|x|lua|go|rs))\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}
