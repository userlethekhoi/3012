import Foundation
import Combine

public enum OnDeviceAgentStepStatus: String, Equatable, Sendable {
    case awaitingApproval
    case running
    case succeeded
    case denied
    case failed
}

public struct OnDeviceAgentStep: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let stepIndex: Int
    public let tool: AgentToolKind
    public let summary: String
    public var status: OnDeviceAgentStepStatus
    public var detail: String
    public var durationMs: Int?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        stepIndex: Int,
        tool: AgentToolKind,
        summary: String,
        status: OnDeviceAgentStepStatus,
        detail: String = "",
        durationMs: Int? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.stepIndex = stepIndex
        self.tool = tool
        self.summary = summary
        self.status = status
        self.detail = detail
        self.durationMs = durationMs
        self.timestamp = timestamp
    }
}

public struct OnDeviceAgentPendingApproval: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let invocation: AgentToolInvocation
    public let reason: String
    public let previewText: String
}

public enum OnDeviceAgentApprovalChoice: Sendable {
    case approveOnce
    case allowToolForSession
    case deny
    case stopRun
}

/// Real On-Device Autonomous AI Agent execution engine with 4-level user permission controls,
/// automatic Checkpoint protection before mutations, SecretGuard protection, and bounded multi-turn loop.
@MainActor
public final class OnDeviceAgentService: ObservableObject {
    private static let permissionLevelKey = "3012.onDeviceAgent.permissionLevel"
    private static let maxStepsKey = "3012.onDeviceAgent.maxSteps"

    @Published public var permissionLevel: AgentPermissionLevel {
        didSet { UserDefaults.standard.set(permissionLevel.rawValue, forKey: Self.permissionLevelKey) }
    }
    @Published public var maxSteps: Int {
        didSet {
            let clamped = max(2, min(maxSteps, 16))
            if clamped != maxSteps { maxSteps = clamped; return }
            UserDefaults.standard.set(clamped, forKey: Self.maxStepsKey)
        }
    }
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var currentTurn: Int = 0
    @Published public private(set) var steps: [OnDeviceAgentStep] = []
    @Published public private(set) var sessionAllowedTools: Set<AgentToolKind> = []
    @Published public private(set) var pendingApproval: OnDeviceAgentPendingApproval? = nil
    @Published public private(set) var assistantNarrative: String = ""
    @Published public private(set) var statusBanner: String? = nil
    @Published public private(set) var lastUsedModelLabel: String = ""

    private var runTask: Task<Void, Never>?
    private var approvalContinuation: CheckedContinuation<OnDeviceAgentApprovalChoice, Never>?

    public init() {
        let rawLevel = UserDefaults.standard.object(forKey: Self.permissionLevelKey) as? Int
        self.permissionLevel = rawLevel.flatMap(AgentPermissionLevel.init(rawValue:)) ?? .askEveryAction
        let savedSteps = UserDefaults.standard.integer(forKey: Self.maxStepsKey)
        self.maxSteps = savedSteps >= 2 ? min(savedSteps, 16) : 8
    }

    public func resolvePendingApproval(_ choice: OnDeviceAgentApprovalChoice) {
        let cont = approvalContinuation
        approvalContinuation = nil
        pendingApproval = nil
        cont?.resume(returning: choice)
    }

    public func resetSessionPermissions() {
        sessionAllowedTools.removeAll()
    }

    public func clearLog() {
        guard !isRunning else { return }
        steps.removeAll()
        assistantNarrative = ""
        statusBanner = nil
        currentTurn = 0
    }

    public func stop() {
        if approvalContinuation != nil {
            resolvePendingApproval(.stopRun)
        }
        runTask?.cancel()
        runTask = nil
        isRunning = false
        statusBanner = L10n.tr("Đã dừng On-Device Agent.", "On-Device Agent stopped.")
    }

    public func startGoal(
        goal rawGoal: String,
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?
    ) {
        let goal = rawGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty, !isRunning else { return }

        steps.removeAll()
        assistantNarrative = ""
        statusBanner = L10n.tr("Đang khởi động On-Device Agent...", "Starting On-Device Agent...")
        currentTurn = 0
        isRunning = true

        let boundRoot = workspace.rootURL
        runTask = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.approvalContinuation != nil {
                    self.resolvePendingApproval(.stopRun)
                }
                self.isRunning = false
                self.pendingApproval = nil
                self.runTask = nil
            }
            await self.executeAutonomousLoop(
                goal: goal,
                boundRoot: boundRoot,
                aiService: aiService,
                workspace: workspace,
                runner: runner,
                projectAgent: projectAgent,
                sshService: sshService,
                gitService: gitService
            )
        }
    }

    private func executeAutonomousLoop(
        goal: String,
        boundRoot: URL,
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?
    ) async {
        let systemPrompt = buildToolAgentSystemPrompt(
            workspaceTree: workspace.workspaceSummaryTree(),
            activeFile: workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) },
            permissionLevel: permissionLevel,
            sshConnected: sshService.isConnected,
            memoryContext: projectAgent.memory.context(maxCharacters: 3000)
        )

        var turns: [AIChatTurn] = [
            AIChatTurn(role: .user, text: "Goal: \(goal)")
        ]
        var executedTools = 0
        var shouldStopLoop = false

        for turn in 1...maxSteps {
            if Task.isCancelled || shouldStopLoop { break }
            guard workspace.rootURL == boundRoot else {
                statusBanner = L10n.tr("Dự án đã đổi — đã dừng Agent để bảo vệ dữ liệu.", "Workspace changed — Agent stopped safely.")
                break
            }

            currentTurn = turn
            statusBanner = L10n.tr("Lượt \(turn)/\(maxSteps): Đang suy luận...", "Turn \(turn)/\(maxSteps): Reasoning...")

            let responseResult = await aiService.collectSingleCompletionWithFallback(
                systemPrompt: systemPrompt,
                history: turns
            )

            if Task.isCancelled { break }
            switch responseResult {
            case .failure(let err):
                let errText = err.localizedDescription
                statusBanner = errText
                if assistantNarrative.isEmpty {
                    assistantNarrative = errText
                } else {
                    assistantNarrative += "\n\n**Error:** \(errText)"
                }
                return

            case .success(let output):
                lastUsedModelLabel = output.modelLabel
                let parsed = OnDeviceAgentToolParser.extract(from: output.text)
                if !parsed.cleanedText.isEmpty {
                    if !assistantNarrative.isEmpty { assistantNarrative += "\n\n" }
                    assistantNarrative += parsed.cleanedText
                }
                turns.append(AIChatTurn(role: .assistant, text: output.text))

                if parsed.invocations.isEmpty {
                    statusBanner = L10n.tr(
                        "Hoàn tất sau \(turn) lượt (\(executedTools) công cụ) • \(output.modelLabel)",
                        "Completed in \(turn) turn(s) (\(executedTools) tool calls) • \(output.modelLabel)"
                    )
                    await projectAgent.record("On-Device Agent", "Goal: \(String(goal.prefix(80))) — \(executedTools) tools", project: boundRoot)
                    return
                }

                var toolFeedbackBlocks: [String] = []
                for invocation in parsed.invocations.prefix(4) {
                    if Task.isCancelled || shouldStopLoop { break }
                    guard workspace.rootURL == boundRoot else {
                        shouldStopLoop = true
                        break
                    }

                    let decision = OnDeviceAgentPolicyEvaluator.evaluate(
                        invocation: invocation,
                        level: permissionLevel,
                        sessionAllowedTools: sessionAllowedTools
                    )
                    let stepNumber = steps.count + 1
                    let stepID = UUID()

                    switch decision {
                    case .deny(let reason):
                        steps.append(OnDeviceAgentStep(
                            id: stepID,
                            stepIndex: stepNumber,
                            tool: invocation.tool,
                            summary: invocation.targetSummary,
                            status: .denied,
                            detail: reason
                        ))
                        toolFeedbackBlocks.append("<tool_result tool=\"\(invocation.tool.rawValue)\" status=\"denied\">\(reason)</tool_result>")
                        continue

                    case .requireApproval(let reason):
                        steps.append(OnDeviceAgentStep(
                            id: stepID,
                            stepIndex: stepNumber,
                            tool: invocation.tool,
                            summary: invocation.targetSummary,
                            status: .awaitingApproval,
                            detail: reason
                        ))
                        statusBanner = L10n.tr(
                            "Chờ bạn duyệt: \(invocation.tool.rawValue) (\(invocation.targetSummary))",
                            "Awaiting approval: \(invocation.tool.rawValue) (\(invocation.targetSummary))"
                        )
                        let choice = await requestApproval(invocation: invocation, reason: reason)
                        switch choice {
                        case .approveOnce:
                            break
                        case .allowToolForSession:
                            sessionAllowedTools.insert(invocation.tool)
                        case .deny:
                            updateStep(stepID) {
                                $0.status = .denied
                                $0.detail = L10n.tr("Người dùng đã từ chối thao tác này.", "User denied this action.")
                            }
                            toolFeedbackBlocks.append("<tool_result tool=\"\(invocation.tool.rawValue)\" status=\"denied\">User denied execution.</tool_result>")
                            continue
                        case .stopRun:
                            updateStep(stepID) {
                                $0.status = .denied
                                $0.detail = L10n.tr("Đã dừng bởi người dùng.", "Stopped by user.")
                            }
                            shouldStopLoop = true
                            break
                        }

                    case .allow:
                        steps.append(OnDeviceAgentStep(
                            id: stepID,
                            stepIndex: stepNumber,
                            tool: invocation.tool,
                            summary: invocation.targetSummary,
                            status: .running,
                            detail: ""
                        ))
                    }

                    if shouldStopLoop || Task.isCancelled { break }
                    updateStep(stepID) { $0.status = .running }
                    statusBanner = L10n.tr(
                        "Đang chạy \(invocation.tool.rawValue): \(invocation.targetSummary)",
                        "Running \(invocation.tool.rawValue): \(invocation.targetSummary)"
                    )

                    let t0 = Date()
                    let exec = await runTool(
                        invocation,
                        workspace: workspace,
                        runner: runner,
                        projectAgent: projectAgent,
                        sshService: sshService,
                        gitService: gitService
                    )
                    let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)
                    executedTools += 1

                    updateStep(stepID) {
                        $0.status = exec.ok ? .succeeded : .failed
                        $0.detail = String(exec.output.prefix(2000))
                        $0.durationMs = elapsedMs
                    }
                    let clippedForModel = String(exec.output.prefix(8000))
                    toolFeedbackBlocks.append("<tool_result tool=\"\(invocation.tool.rawValue)\" status=\"\(exec.ok ? "ok" : "error")\">\n\(clippedForModel)\n</tool_result>")
                }

                if shouldStopLoop || Task.isCancelled { break }
                turns.append(AIChatTurn(
                    role: .user,
                    text: toolFeedbackBlocks.joined(separator: "\n\n") + "\n\nContinue toward the goal. Emit more <agent_tool> calls if needed, or provide a concise final summary with no tool tags when finished."
                ))
            }
        }

        if !Task.isCancelled && !shouldStopLoop {
            statusBanner = L10n.tr(
                "Đạt giới hạn \(maxSteps) lượt (\(executedTools) công cụ). Bạn có thể tăng số lượt hoặc chạy tiếp.",
                "Reached \(maxSteps)-turn budget (\(executedTools) tool calls). You can continue or increase max turns."
            )
        }
    }

    private func requestApproval(invocation: AgentToolInvocation, reason: String) async -> OnDeviceAgentApprovalChoice {
        let preview = buildApprovalPreview(for: invocation)
        pendingApproval = OnDeviceAgentPendingApproval(
            id: invocation.id,
            invocation: invocation,
            reason: reason,
            previewText: preview
        )
        return await withCheckedContinuation { continuation in
            self.approvalContinuation = continuation
        }
    }

    private func buildApprovalPreview(for invocation: AgentToolInvocation) -> String {
        switch invocation.tool {
        case .patchFile:
            let p = invocation.arguments["path"] ?? ""
            let body = invocation.arguments["patch"] ?? invocation.rawBody
            return "File: \(p)\n" + String(body.prefix(600))
        case .writeFile:
            let p = invocation.arguments["path"] ?? ""
            let content = invocation.arguments["content"] ?? invocation.rawBody
            let lines = content.components(separatedBy: "\n").count
            return "Write \(p) (\(lines) lines)\n" + String(content.prefix(500))
        case .deleteFile:
            return "Delete workspace file: \(invocation.arguments["path"] ?? "")"
        case .runLocalJS:
            if let path = invocation.arguments["path"], !path.isEmpty {
                return "QuickJS Execute File: \(path)"
            }
            return "QuickJS Snippet:\n" + String((invocation.arguments["code"] ?? invocation.rawBody).prefix(400))
        case .runSSHCommand:
            return "$ " + (invocation.arguments["command"] ?? invocation.rawBody)
        default:
            return invocation.targetSummary
        }
    }

    private func updateStep(_ id: UUID, mutate: (inout OnDeviceAgentStep) -> Void) {
        guard let idx = steps.firstIndex(where: { $0.id == id }) else { return }
        mutate(&steps[idx])
    }

    // MARK: - Real On-Device Tool Execution

    private func runTool(
        _ invocation: AgentToolInvocation,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?
    ) async -> (ok: Bool, output: String) {
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        func resolveSafeFile(_ raw: String) -> (rel: String, url: URL)? {
            let clean = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            guard AgentFilePatchEngine.isSafeRelativePath(clean),
                  !AgentContextSecretGuard.isSensitivePath(clean) else { return nil }
            let url = workspace.rootURL.appendingPathComponent(clean)
            guard WorkspaceManager.canonicalPath(url).hasPrefix(rootPrefix) else { return nil }
            return (clean, url)
        }

        switch invocation.tool {
        case .listFiles:
            let subDir = (invocation.arguments["directory"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let all = workspace.flattenFiles(in: workspace.fileTree).map { workspace.relativePath(for: $0) }
            let filtered = all.filter { rel in
                !AgentContextSecretGuard.isSensitivePath(rel) && (subDir.isEmpty || subDir == "." || rel.hasPrefix(subDir + "/") || rel == subDir)
            }
            let capped = Array(filtered.prefix(200))
            let suffix = filtered.count > 200 ? "\n... (\(filtered.count - 200) more files)" : ""
            return (true, capped.isEmpty ? "(no files found)" : capped.joined(separator: "\n") + suffix)

        case .readFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath) else {
                return (false, "Invalid or restricted file path.")
            }
            guard let text = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 512 * 1024) else {
                return (false, "Could not read UTF-8 text file (missing, binary, or >512 KiB): \(target.rel)")
            }
            let allLines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            let total = allLines.count
            let start = max(1, Int(invocation.arguments["start_line"] ?? "1") ?? 1)
            let requestedEnd = Int(invocation.arguments["end_line"] ?? "") ?? min(total, start + 199)
            let end = max(start, min(total, min(requestedEnd, start + 249)))
            let slice = (start...end).map { ln in "\(ln): \(allLines[ln - 1])" }.joined(separator: "\n")
            return (true, "File: \(target.rel) (lines \(start)-\(end) of \(total))\n\(slice)")

        case .searchCode:
            let query = (invocation.arguments["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return (false, "Missing 'query' argument.") }
            let lowQuery = query.lowercased()
            let files = workspace.flattenFiles(in: workspace.fileTree)
            var hits: [String] = []
            for fileURL in files {
                let rel = workspace.relativePath(for: fileURL)
                if AgentContextSecretGuard.isSensitivePath(rel) { continue }
                guard let content = TextFileTransaction.readSnapshot(at: fileURL, maxBytes: 256 * 1024) else { continue }
                let lines = content.components(separatedBy: "\n")
                for (idx, line) in lines.enumerated() {
                    if line.lowercased().contains(lowQuery) {
                        hits.append("\(rel):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces).prefix(140))")
                        if hits.count >= 60 { break }
                    }
                }
                if hits.count >= 60 { break }
            }
            return (true, hits.isEmpty ? "No matches for '\(query)'." : hits.joined(separator: "\n"))

        case .patchFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath) else {
                return (false, "Invalid or restricted file path.")
            }
            guard let original = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024) else {
                return (false, "Target file not found or unreadable: \(target.rel)")
            }
            let patchBody = invocation.arguments["patch"] ?? invocation.rawBody
            let hunks = AgentFilePatchEngine.parseHunks(from: patchBody)
            guard !hunks.isEmpty else {
                return (false, "No valid <<<<<<< SEARCH / ======= / >>>>>>> REPLACE blocks found.")
            }
            switch AgentFilePatchEngine.apply(hunks: hunks, to: original) {
            case .failed(let reason):
                return (false, "Patch rejected: \(reason)")
            case .applied(let updated):
                let change = ProjectFileChange(path: target.rel, before: original, after: updated)
                do {
                    try await projectAgent.applyVPSChanges([change], label: "Agent Patch \(target.rel)", workspace: workspace)
                    let (_, added, removed) = BoundedLineDiff.preview(oldText: original, newText: updated)
                    return (true, "Patched \(target.rel) (+\(added)/-\(removed) lines, checkpoint saved).")
                } catch {
                    return (false, "Checkpoint write failed: \(error.localizedDescription)")
                }
            }

        case .writeFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath) else {
                return (false, "Invalid or restricted file path.")
            }
            let newContent = invocation.arguments["content"] ?? invocation.rawBody
            let existing = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024)
            let change = ProjectFileChange(path: target.rel, before: existing, after: newContent)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Agent Write \(target.rel)", workspace: workspace)
                let lineCount = newContent.components(separatedBy: "\n").count
                return (true, "Saved \(target.rel) (\(lineCount) lines, checkpoint recorded).")
            } catch {
                return (false, "Checkpoint write failed: \(error.localizedDescription)")
            }

        case .deleteFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath) else {
                return (false, "Invalid or restricted file path.")
            }
            guard FileManager.default.fileExists(atPath: target.url.path) else {
                return (false, "File does not exist: \(target.rel)")
            }
            let existing = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024)
            let change = ProjectFileChange(path: target.rel, before: existing, after: nil)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Agent Delete \(target.rel)", workspace: workspace)
                return (true, "Deleted \(target.rel) (checkpoint recorded for 1-tap restore).")
            } catch {
                return (false, "Delete failed: \(error.localizedDescription)")
            }

        case .runLocalJS:
            let codeToRun: String
            let entryLabel: String
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                guard let target = resolveSafeFile(rawPath),
                      let source = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 512 * 1024) else {
                    return (false, "Could not read JS file: \(rawPath)")
                }
                codeToRun = source
                entryLabel = target.rel
            } else {
                codeToRun = invocation.arguments["code"] ?? invocation.rawBody
                entryLabel = "agent_inline.js"
            }
            guard !codeToRun.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Empty JavaScript code.")
            }
            let res = await runner.executeCodeSnapshot(
                code: codeToRun,
                language: .javascript,
                fileName: entryLabel,
                stdin: "",
                sshService: nil,
                projectRoot: workspace.rootURL,
                entryPath: entryLabel,
                bypassCache: true
            )
            return (!res.failed, "[\(res.backend) • \(res.durationMs)ms]\n\(res.output)")

        case .runSSHCommand:
            let cmd = (invocation.arguments["command"] ?? invocation.rawBody).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { return (false, "Empty SSH command.") }
            guard sshService.isConnected else {
                return (false, "No VPS SSH connection active. Connect a VPS in Connections Hub first.")
            }
            if let result = await projectAgent.runTest(command: cmd, workspace: workspace, ssh: sshService) {
                return (result.exitCode == 0, "Exit \(result.exitCode)\n\(result.evidence)")
            }
            return (false, projectAgent.errorMessage ?? "SSH command did not run.")

        case .gitStatus:
            guard let gitService else { return (false, "Git service unavailable.") }
            await gitService.refreshStatus(workspaceRoot: workspace.rootURL, sshService: sshService)
            let changed = gitService.changedFiles.map { "[\($0.statusBadge)] \($0.relativePath)" }
            let header = "Branch: \(gitService.currentBranch) • Changed: \(changed.count)"
            return (true, changed.isEmpty ? "\(header)\nWorking tree clean." : "\(header)\n" + changed.prefix(80).joined(separator: "\n"))

        case .gitDiff:
            guard let gitService else { return (false, "Git service unavailable.") }
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                let preview = gitService.diffPreview(for: rawPath, workspaceRoot: workspace.rootURL)
                return (true, preview.isEmpty ? "No diff for \(rawPath)." : preview)
            }
            let summaries = gitService.changedFiles.prefix(8).map { item -> String in
                let d = gitService.diffPreview(for: item.relativePath, workspaceRoot: workspace.rootURL)
                return "--- \(item.relativePath) ---\n\(String(d.prefix(1200)))"
            }
            return (true, summaries.isEmpty ? "Working tree clean." : summaries.joined(separator: "\n\n"))
        }
    }

    private func buildToolAgentSystemPrompt(
        workspaceTree: String,
        activeFile: String?,
        permissionLevel: AgentPermissionLevel,
        sshConnected: Bool,
        memoryContext: String
    ) -> String {
        """
        You are **3012 On-Device Autonomous Coding Agent** running inside 3012 Mobile IDE on iOS.
        Current user permission level: \(permissionLevel.shortBadge).
        SSH VPS connected: \(sshConnected ? "YES" : "NO").
        Active editor file: \(activeFile ?? "(none)").

        To inspect or modify the workspace, emit 1 to 3 structured tool calls using exact XML tags:
        <agent_tool name="TOOL_NAME">{"arg":"value"}</agent_tool>

        Available tools:
        1. `list_files`: `{"directory":""}` — list workspace relative paths.
        2. `read_file`: `{"path":"src/app.js","start_line":"1","end_line":"120"}` — read numbered lines.
        3. `search_code`: `{"query":"symbolOrText"}` — search across workspace text files.
        4. `patch_file`: `<agent_tool name="patch_file" path="src/app.js">\n<<<<<<< SEARCH\nold lines\n=======\nnew lines\n>>>>>>> REPLACE\n</agent_tool>` — surgical edit (preferred over full rewrite; auto-checkpointed).
        5. `write_file`: `<agent_tool name="write_file" path="src/new.js">\nfull content\n</agent_tool>` — create or overwrite file (auto-checkpointed).
        6. `delete_file`: `{"path":"obsolete.js"}` — delete file (requires user approval).
        7. `run_local_js`: `{"path":"test.js"}` or `{"code":"console.log(1+1)"}` — run JavaScript offline in local QuickJS VM.
        8. `run_ssh_command`: `{"command":"pytest -q"}` — run command on connected VPS snapshot.
        9. `git_status`: `{}` — check current Git branch and modified files.
        10. `git_diff`: `{"path":""}` — inspect unified diff.

        Rules:
        - Always read/search relevant files before editing. Never invent file contents.
        - Prefer `patch_file` over `write_file` for existing files.
        - Never attempt to access `.env`, private keys, or paths outside the workspace.
        - If a tool is denied by the user's permission level, respect it and explain what the user can do next.
        - When the task is complete, respond cleanly with a short summary of what changed and verified (with NO `<agent_tool>` tags).

        Workspace Tree:
        \(String(workspaceTree.prefix(3500)))
        \(memoryContext.isEmpty ? "" : "\nProject Memory:\n\(memoryContext)")
        """
    }
}
