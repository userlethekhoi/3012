import Foundation

extension CoreRegressionTests {
    static func testOnDeviceAgentCore() {
        // 1. Parse XML+JSON and XML+raw body tool invocations
        let raw = """
        Checking files first.
        <agent_tool name="read_file">{"path":"Sources/App.swift","start_line":"1","end_line":"40"}</agent_tool>
        <agent_tool name="patch_file" path="Sources/App.swift">
        <<<<<<< SEARCH
        let x = 1
        =======
        let x = 2
        >>>>>>> REPLACE
        </agent_tool>
        """
        let parsed = OnDeviceAgentToolParser.extract(from: raw)
        precondition(parsed.invocations.count == 2)
        precondition(parsed.invocations[0].tool == .readFile && parsed.invocations[0].arguments["path"] == "Sources/App.swift")
        precondition(parsed.invocations[1].tool == .patchFile && (parsed.invocations[1].arguments["patch"] ?? "").contains("<<<<<<< SEARCH"))
        precondition(!parsed.cleanedText.contains("<agent_tool"))

        // 2. 4-level permission matrix invariants
        let readCall = AgentToolInvocation(tool: .readFile, arguments: ["path": "src/main.swift"])
        let writeCall = AgentToolInvocation(tool: .writeFile, arguments: ["path": "src/main.swift", "content": "hi"])
        let deleteCall = AgentToolInvocation(tool: .deleteFile, arguments: ["path": "src/old.swift"])
        let jsCall = AgentToolInvocation(tool: .runLocalJS, arguments: ["code": "console.log(1)"])

        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: readCall, level: .readOnly) == .allow)
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: writeCall, level: .readOnly) {} else {
            fatalError("ReadOnly must deny writeFile")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: writeCall, level: .askEveryAction) {} else {
            fatalError("AskEveryAction must require approval for writeFile")
        }
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: writeCall, level: .workspaceSafeAuto) == .allow)
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: deleteCall, level: .workspaceSafeAuto) {} else {
            fatalError("WorkspaceSafeAuto must require approval for deleteFile")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: jsCall, level: .workspaceSafeAuto) {} else {
            fatalError("WorkspaceSafeAuto must require approval for runLocalJS")
        }
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: jsCall, level: .fullAutoGuardrailed) == .allow)
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: deleteCall, level: .fullAutoGuardrailed) {} else {
            fatalError("FullAuto must still gate deleteFile unless granted in session")
        }

        // 3. Hard security blocks at EVERY level (traversal + SecretGuard + dangerous shell)
        let escapeCall = AgentToolInvocation(tool: .readFile, arguments: ["path": "../etc/passwd"])
        let secretCall = AgentToolInvocation(tool: .readFile, arguments: ["path": ".env.production"])
        let dangerSSH = AgentToolInvocation(tool: .runSSHCommand, arguments: ["command": "rm -rf /tmp/x && rm -rf /"])
        for level in AgentPermissionLevel.allCases {
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: escapeCall, level: level) {} else {
                fatalError("Path traversal must be denied at every level")
            }
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: secretCall, level: level) {} else {
                fatalError("Secret file must be denied at every level")
            }
        }
        precondition(OnDeviceAgentPolicyEvaluator.isDangerousShellCommand("rm -rf /"))
        precondition(OnDeviceAgentPolicyEvaluator.isDangerousShellCommand("git push origin main --force"))
        precondition(!OnDeviceAgentPolicyEvaluator.isDangerousShellCommand("pytest -q"))
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: dangerSSH, level: .fullAutoGuardrailed) {} else {
            fatalError("Dangerous SSH command must require approval even at Level 3")
        }

        // 4. Smart Rate-Limit Auto-Fallback policy
        precondition(AIFallbackPolicy.shouldFallback(statusCode: 429, errorMessage: ""))
        precondition(AIFallbackPolicy.shouldFallback(statusCode: 503, errorMessage: ""))
        precondition(AIFallbackPolicy.shouldFallback(statusCode: nil, errorMessage: "RESOURCE_EXHAUSTED quota exceeded"))
        precondition(!AIFallbackPolicy.shouldFallback(statusCode: 400, errorMessage: "Invalid JSON payload"))
        let a = UUID(), b = UUID(), c = UUID()
        let ordered = AIFallbackPolicy.fallbackCandidates(excluding: a, available: [(a, true), (b, false), (c, true)])
        precondition(ordered == [c])
    }

    static func testGitHubPRCore() {
        let parsed = GitHubPRCore.parseOwnerAndRepo(from: "https://github.com/userlethekhoi/3012.git")
        precondition(parsed?.owner == "userlethekhoi" && parsed?.repo == "3012")

        let prJSON = Data(#"[{"id":1,"number":42,"title":"Add SnapCode","body":"desc","state":"open","draft":false,"user":{"login":"dev"},"head":{"ref":"feat/snap"},"base":{"ref":"main"},"html_url":"https://github.com/o/r/pull/42","updated_at":"2026-12-13T10:00:00Z"}]"#.utf8)
        let prs = GitHubPRCore.parsePullRequests(from: prJSON, owner: "o", repo: "r")
        precondition(prs.count == 1 && prs[0].number == 42 && prs[0].headRef == "feat/snap")

        let filesJSON = Data(#"[{"filename":"Sources/A.swift","status":"modified","additions":12,"deletions":3,"patch":"@@ -1,2 +1,2 @@\n-old\n+new"}]"#.utf8)
        let files = GitHubPRCore.parsePRFiles(from: filesJSON)
        precondition(files.count == 1 && files[0].additions == 12 && files[0].patch.contains("+new"))

        let issuesJSON = Data(#"[{"id":10,"number":7,"title":"Bug","state":"open","user":{"login":"u"},"labels":[{"name":"bug"}],"comments":2},{"id":11,"number":8,"title":"Actually a PR","state":"open","pull_request":{"url":"x"}}]"#.utf8)
        let issues = GitHubPRCore.parseIssues(from: issuesJSON, owner: "o", repo: "r")
        precondition(issues.count == 1 && issues[0].number == 7 && issues[0].labels == ["bug"])
    }

    static func testSQLiteRunnerCore() {
        let table = SQLiteRunnerCore.formatTable(columns: ["id", "name"], rows: [["1", "3012"], ["2", "IDE"]])
        precondition(table.contains("| id | name |") && table.contains("(2 rows)"))

        #if canImport(SQLite3)
        let ok = SQLiteRunnerCore.execute(sql: """
        CREATE TABLE items (id INTEGER PRIMARY KEY, title TEXT);
        INSERT INTO items (title) VALUES ('Alpha'), ('Beta');
        SELECT id, title FROM items ORDER BY id;
        """)
        precondition(!ok.failed && ok.statementsExecuted == 3 && ok.rowsReturned == 2)
        precondition(ok.output.contains("Alpha") && ok.output.contains("Beta"))

        let bad = SQLiteRunnerCore.execute(sql: "SELECT * FROM nonexistent_table_xyz;")
        precondition(bad.failed && bad.output.contains("[SQLite Error]"))
        #endif
    }

    static func testWebhookInspectorCore() {
        precondition(WebhookInspectorParser.isWebhookPath("/__webhook"))
        precondition(WebhookInspectorParser.isWebhookPath("/__webhook/stripe"))
        precondition(!WebhookInspectorParser.isWebhookPath("/index.html"))

        let rawHTTP = "POST /__webhook/test?source=ci HTTP/1.1\r\nHost: 127.0.0.1:5500\r\nContent-Type: application/json\r\nContent-Length: 19\r\n\r\n{\"ok\":true,\"v\":600}"
        precondition(WebhookInspectorParser.extractContentLength(from: rawHTTP) == 19)
        let parsed = WebhookInspectorParser.parse(rawData: Data(rawHTTP.utf8), remoteHost: "192.168.1.5")
        precondition(parsed != nil && parsed?.method == "POST" && parsed?.path == "/__webhook/test" && parsed?.query == "source=ci")
        precondition(parsed?.bodyPreview.contains("\"v\" : 600") == true || parsed?.bodyPreview.contains("\"v\": 600") == true)

        let store = WebhookInspectorStore(maxItems: 2)
        _ = store.append(parsed!)
        _ = store.append(parsed!)
        let capped = store.append(parsed!)
        precondition(capped.count == 2)
        store.clear()
        precondition(store.all().isEmpty)
    }

    static func testSkillHubCore() {
        precondition(CuratedSkillPack.catalog.count >= 8)
        let sample = CuratedSkillPack.catalog[0]
        let md = SkillHubCore.renderWorkspaceSkillMarkdown(skill: sample)
        let reparsed = SkillHubCore.parseWorkspaceSkillMarkdown(fileName: "swiftui.md", content: md)
        precondition(reparsed != nil && reparsed?.slashCommand == sample.slashCommand && reparsed?.title == sample.title)
        precondition(reparsed?.sourceLabel == ".3012/skills/swiftui.md")
    }

    static func testAIWorkspaceIndexCore() throws {
        let references = CodebaseSemanticIndex()
        references.index(files: [
            ("B.swift", "foo()\nfoo()\nfoo()\nfoo()"),
            ("A.swift", "func foo() {}\n// foo()\nfoo1()\nfoo()\n\"foo\"\n/*\nfoo()\n*/\n_xfoo()\nfoo_bar()"),
            (".env", "foo()")
        ])
        precondition(references.referenceLocations(for: "foo") == ["A.swift:4", "B.swift:1", "B.swift:2", "B.swift:3"])
        precondition(references.referenceLocations(for: "foo", limit: 1) == ["A.swift:4"])
        precondition(references.referenceLocations(for: ".*").isEmpty)
        references.removeDocument(path: "B.swift")
        precondition(references.referenceLocations(for: "foo") == ["A.swift:4"])

        // 1. Semantic BM25 index + Call Graph + SecretGuard exclusion
        let idx = CodebaseSemanticIndex()
        idx.index(files: [
            (
                path: "Sources/AuthService.swift",
                content: """
                public final class AuthService {
                    public func verifySessionToken(raw: String) -> Bool {
                        return raw.hasPrefix("tok_")
                    }
                }
                """
            ),
            (
                path: "Sources/LoginFlow.swift",
                content: """
                func performLogin(token: String) -> Bool {
                    let svc = AuthService()
                    return svc.verifySessionToken(raw: token)
                }
                """
            ),
            (
                path: "Sources/MathUtils.swift",
                content: """
                func computeSum(a: Int, b: Int) -> Int {
                    return a + b
                }
                """
            ),
            (
                path: ".env",
                content: "SECRET_TOKEN=verifySessionToken_super_secret"
            ),
            (
                path: "secrets.json",
                content: "{\"token\": \"verifySessionToken\"}"
            )
        ])

        precondition(idx.indexedFileCount == 3)
        let hits = idx.query("verifySessionToken")
        precondition(!hits.isEmpty && hits[0].filePath == "Sources/AuthService.swift")
        precondition(!hits.contains(where: { $0.filePath == ".env" || $0.filePath == "secrets.json" }))
        precondition(idx.query("super_secret").isEmpty)
        precondition(!idx.query("SECRET_TOKEN").contains(where: { $0.filePath == ".env" || $0.filePath == "secrets.json" }))

        let callers = idx.callers(of: "verifySessionToken")
        precondition(callers.contains("Sources/LoginFlow.swift (performLogin)"))
        precondition(!callers.contains(where: { $0.hasPrefix("Sources/AuthService.swift") }))
        precondition(idx.callGraph["verifySessionToken"]?.contains("Sources/LoginFlow.swift (performLogin)") == true)

        // 2. Next-Edit Predictor (identifier rename + parameter count change + SecretGuard)
        let oldRename = """
        func fetchProfile(id: String) -> String {
            return id
        }
        """
        let newRename = """
        func loadUserProfile(id: String) -> String {
            return id
        }
        """
        let renameSuggestions = NextEditPredictorCore.predictFollowUpEdits(
            oldText: oldRename,
            newText: newRename,
            targetFiles: [
                (path: "Sources/ProfileView.swift", content: "let p = fetchProfile(id: \"42\")\nprint(p)"),
                (path: ".env", content: "fetchProfile=secret_value")
            ]
        )
        precondition(renameSuggestions.count == 1)
        precondition(renameSuggestions[0].filePath == "Sources/ProfileView.swift")
        precondition(renameSuggestions[0].lineNumber == 1)
        precondition(renameSuggestions[0].suggestedLine == "let p = loadUserProfile(id: \"42\")")

        let sigSuggestions = NextEditPredictorCore.predictFollowUpEdits(
            oldText: "func sendPing(host: String) {}",
            newText: "func sendPing(host: String, timeout: Int) {}",
            targetFiles: [
                (path: "Sources/Net.swift", content: "sendPing(host: \"1.1.1.1\")")
            ]
        )
        precondition(sigSuggestions.count == 1 && sigSuggestions[0].suggestedLine.contains("timeout"))

        // 3. WorkspaceRulesLoader priority order + escaping symlink rejection
        let root = try fixture()
        let outside = try fixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let fm = FileManager.default
        try "Always enforce iOS 15 compatibility.".write(
            to: root.appendingPathComponent(".3012rules"),
            atomically: true,
            encoding: .utf8
        )
        try "Never commit secrets.".write(
            to: root.appendingPathComponent("AGENTS.md"),
            atomically: true,
            encoding: .utf8
        )
        let outsideSecretFile = outside.appendingPathComponent("escaped_rules.txt")
        try "ESCAPED_OUTSIDE_SECRET".write(to: outsideSecretFile, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent(".cursorrules"),
            withDestinationURL: outsideSecretFile
        )
        let outsideGitHubDir = outside.appendingPathComponent("gh_escape", isDirectory: true)
        try fm.createDirectory(at: outsideGitHubDir, withIntermediateDirectories: true)
        try "ESCAPED_DIR_SECRET".write(
            to: outsideGitHubDir.appendingPathComponent("copilot-instructions.md"),
            atomically: true,
            encoding: .utf8
        )
        try fm.createSymbolicLink(
            at: root.appendingPathComponent(".github"),
            withDestinationURL: outsideGitHubDir
        )
        let inWorkspaceEnv = root.appendingPathComponent(".env")
        try "IN_WORKSPACE_ENV_SECRET=super_secret_key".write(to: inWorkspaceEnv, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent("CLAUDE.md"),
            withDestinationURL: inWorkspaceEnv
        )

        let ruleDocs = WorkspaceRulesLoader.load(from: root, maxTotalChars: 6000)
        precondition(ruleDocs.map(\.fileName) == [".3012rules", "AGENTS.md"])
        let mergedRules = WorkspaceRulesLoader.mergedPromptBlock(from: ruleDocs)
        precondition(mergedRules.contains("Always enforce iOS 15 compatibility."))
        precondition(mergedRules.contains("Never commit secrets."))
        precondition(!mergedRules.contains("ESCAPED_OUTSIDE_SECRET"))
        precondition(!mergedRules.contains("ESCAPED_DIR_SECRET"))
        precondition(!mergedRules.contains("IN_WORKSPACE_ENV_SECRET"))

        // 4. AITokenUsageStore estimation, pricing tiers, daily budget alert & JSON round-trip
        precondition(AITokenUsageStore.estimateTokens(for: "") == 1)
        precondition(AITokenUsageStore.estimateTokens(for: "12345678") == 3)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "deepseek/deepseek-r1:free", inputTokens: 10_000, outputTokens: 5_000) == 0.0)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "gpt-4o", inputTokens: 10_000, outputTokens: 5_000, providerName: "GitHub Models (Free)") == 0.0)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "apple-on-device", inputTokens: 10_000, outputTokens: 5_000) == 0.0)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "qwen2.5", inputTokens: 10_000, outputTokens: 5_000, providerName: "Ollama (LAN)") == 0.0)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "llama-3", inputTokens: 10_000, outputTokens: 5_000, providerName: "LM Studio (LAN)") == 0.0)

        let miniCost = AITokenUsageStore.estimateCostUSD(modelID: "gpt-4o-mini", inputTokens: 100_000, outputTokens: 50_000)
        let flagshipCost = AITokenUsageStore.estimateCostUSD(modelID: "claude-sonnet-4-5", inputTokens: 100_000, outputTokens: 50_000)
        precondition(miniCost > 0.0 && flagshipCost > miniCost)

        let now = Date()
        let yesterday = now.addingTimeInterval(-86_400 * 2)
        let usageStore = AITokenUsageStore(maxRecords: 500)
        usageStore.record(projectName: "Demo", providerName: "OpenAI", modelID: "gpt-4o", inputTokens: 200_000, outputTokens: 100_000, timestamp: now)
        usageStore.record(projectName: "Demo", providerName: "OpenRouter", modelID: "qwen:free", inputTokens: 50_000, outputTokens: 10_000, timestamp: now)
        usageStore.record(projectName: "Demo", providerName: "OpenAI", modelID: "gpt-4o-mini", inputTokens: 100_000, outputTokens: 50_000, timestamp: yesterday)

        let summary = usageStore.summarize(now: now)
        precondition(summary.todayTokens == 360_000)
        precondition(summary.totalTokens == 510_000)
        precondition(summary.todayUSD > 1.0 && summary.totalUSD > summary.todayUSD)
        precondition(summary.exceedsDailyBudget(limitUSD: 1.0))
        precondition(!summary.exceedsDailyBudget(limitUSD: 10.0))
        precondition(summary.byModel.count == 3)

        guard let encodedUsage = usageStore.encodeJSON() else {
            fatalError("Expected usageStore JSON encoding to succeed")
        }
        let restoredUsage = AITokenUsageStore(maxRecords: 500)
        precondition(restoredUsage.decodeJSON(encodedUsage))
        precondition(restoredUsage.allRecords().count == 3)
        precondition(restoredUsage.summarize(now: now).totalTokens == 510_000)

        // 5. AgentTaskQueueEngine transitions
        var queue: [AgentQueuedTask] = []
        precondition(AgentTaskQueueEngine.enqueue("   ", into: &queue) == nil)
        precondition(AgentTaskQueueEngine.enqueue("Add tests", into: &queue) != nil)
        precondition(AgentTaskQueueEngine.enqueue("Audit auth", into: &queue) != nil)
        precondition(AgentTaskQueueEngine.enqueue("Refactor UI", into: &queue) != nil)
        precondition(AgentTaskQueueEngine.nextPendingIndex(in: queue) == 0)

        AgentTaskQueueEngine.markRunning(at: 0, in: &queue, modelLabel: "gpt-4o")
        precondition(queue[0].status == .running && queue[0].modelLabel == "gpt-4o")
        precondition(AgentTaskQueueEngine.nextPendingIndex(in: queue) == nil)

        AgentTaskQueueEngine.markFinished(at: 0, in: &queue, succeeded: true, report: "All tests green")
        precondition(queue[0].status == .succeeded && queue[0].completedAt != nil)
        precondition(AgentTaskQueueEngine.nextPendingIndex(in: queue) == 1)

        AgentTaskQueueEngine.markRunning(at: 1, in: &queue, modelLabel: "gpt-4o")
        AgentTaskQueueEngine.cancelPending(in: &queue)
        precondition(queue[0].status == .succeeded)
        precondition(queue[1].status == .cancelled && queue[2].status == .cancelled)

        AgentTaskQueueEngine.clearCompleted(in: &queue)
        precondition(queue.isEmpty)
    }
}
