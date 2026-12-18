import Foundation

extension CoreRegressionTests {
    static func testV960HardeningRegressions() async throws {
        let fm = FileManager.default

        // 1. SQLiteRunnerCore Sandbox Hardening: block ATTACH & PRAGMA writable_schema while allowing normal SQL + PRAGMA table_info
        #if canImport(SQLite3)
        let attachResult = SQLiteRunnerCore.execute(sql: "ATTACH DATABASE ':memory:' AS ext;")
        precondition(attachResult.failed)
        precondition(attachResult.output.contains("[SQLite Error]"))

        let writableSchemaResult = SQLiteRunnerCore.execute(sql: "PRAGMA writable_schema = ON;")
        precondition(writableSchemaResult.failed)
        precondition(writableSchemaResult.output.contains("[SQLite Error]"))

        let normalSQLResult = SQLiteRunnerCore.execute(sql: """
        CREATE TABLE hardening_items (id INTEGER PRIMARY KEY, label TEXT NOT NULL);
        INSERT INTO hardening_items (label) VALUES ('safe-row');
        SELECT id, label FROM hardening_items;
        PRAGMA table_info(hardening_items);
        """)
        precondition(!normalSQLResult.failed)
        precondition(normalSQLResult.statementsExecuted == 4)
        precondition(normalSQLResult.rowsReturned == 3)
        precondition(normalSQLResult.output.contains("safe-row"))
        precondition(normalSQLResult.output.contains("label"))
        #endif

        // 2. CommonJSModuleResolver SecretGuard & Symlink Hardening
        let cjsRoot = try fixture()
        defer { try? fm.removeItem(at: cjsRoot) }
        try #"{"client_secret":"blocked"}"#.write(to: cjsRoot.appendingPathComponent("credentials.json"), atomically: true, encoding: .utf8)
        try "APP_SECRET=blocked\n".write(to: cjsRoot.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try #"{"api_key":"blocked"}"#.write(to: cjsRoot.appendingPathComponent("secrets.json"), atomically: true, encoding: .utf8)
        try "module.exports = { answer: 42 };".write(to: cjsRoot.appendingPathComponent("helper.js"), atomically: true, encoding: .utf8)
        try #"{"ok":true,"version":"9.6.0"}"#.write(to: cjsRoot.appendingPathComponent("data.json"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            at: cjsRoot.appendingPathComponent("linked.json"),
            withDestinationURL: cjsRoot.appendingPathComponent("data.json")
        )

        let cjsResolver = CommonJSModuleResolver(root: cjsRoot)
        expectFailure { _ = try cjsResolver.resolve("./credentials.json", from: "index.js") }
        expectFailure { _ = try cjsResolver.resolve("./.env", from: "index.js") }
        expectFailure { _ = try cjsResolver.resolve("./secrets.json", from: "index.js") }
        expectFailure { _ = try cjsResolver.resolve("./linked.json", from: "index.js") }

        let helperModule = try cjsResolver.resolve("./helper.js", from: "index.js")
        precondition(helperModule.path == "helper.js" && !helperModule.json && helperModule.source.contains("42"))
        let dataModule = try cjsResolver.resolve("./data.json", from: "index.js")
        precondition(dataModule.path == "data.json" && dataModule.json && dataModule.source.contains("9.6.0"))

        // 3. AIWebSearchCore.formatSearchResultsForAgent Pure-Secret Redaction
        let pureSecretQuery = ["ghp", "_", "1234567890abcdefghijklmnop"].joined()
        let emptyRedacted = AIWebSearchCore.formatSearchResultsForAgent(query: pureSecretQuery, results: [])
        precondition(emptyRedacted.contains("\"[redacted]\""))
        precondition(!emptyRedacted.contains(pureSecretQuery))

        let populatedRedacted = AIWebSearchCore.formatSearchResultsForAgent(
            query: pureSecretQuery,
            results: [
                AIWebSearchResult(
                    title: "Swift Documentation",
                    url: "https://swift.org/documentation/",
                    snippet: "Official language docs."
                )
            ]
        )
        precondition(populatedRedacted.hasPrefix("Web search results for \"[redacted]\":"))
        precondition(!populatedRedacted.contains(pureSecretQuery))

        // 4. HTTPCollectionCore Cyclic Variable Isolation
        let cyclicHTTP = """
        @a = {{b}}
        @b = {{a}}

        GET https://example.com/{{a}}/{{b}}
        """
        let cyclicDoc = HTTPCollectionCore.parse(cyclicHTTP)
        precondition(cyclicDoc.variables["a"] == "{{b}}")
        precondition(cyclicDoc.variables["b"] == "{{a}}")
        precondition(cyclicDoc.requests.count == 1)

        let cyclicSecretA = ["leak", "_", "secretA_987654321"].joined()
        let cyclicSecretB = ["leak", "_", "secretB_987654321"].joined()
        var queriedSecretKeys: [String] = []
        let cyclicResolved = HTTPCollectionCore.interpolate(
            "https://example.com/{{a}}/{{b}}",
            fileVariables: cyclicDoc.variables,
            secretResolver: { key in
                queriedSecretKeys.append(key)
                if key == "a" { return cyclicSecretA }
                if key == "b" { return cyclicSecretB }
                return nil
            }
        )
        precondition(cyclicResolved.resolved == "https://example.com/{{a}}/{{b}}")
        precondition(cyclicResolved.missingKeys.isEmpty)
        precondition(!cyclicResolved.resolved.contains(cyclicSecretA))
        precondition(!cyclicResolved.resolved.contains(cyclicSecretB))
        precondition(queriedSecretKeys.isEmpty)

        // 5. ProjectAgentRepository.checkpoints() Corrupt JSON Tolerance
        let cpBase = try fixture()
        defer { try? fm.removeItem(at: cpBase) }
        let cpRoot = cpBase.appendingPathComponent("workspace")
        let cpStoreDir = cpBase.appendingPathComponent("store")
        try fm.createDirectory(at: cpRoot, withIntermediateDirectories: true)
        let repo = ProjectAgentRepository(root: cpRoot, directory: cpStoreDir)

        let validCheckpoint = try await repo.apply(
            changes: [ProjectFileChange(path: "hello.swift", before: nil, after: "let v = 960\n")],
            label: "Valid v9.6.0 checkpoint",
            messageID: nil,
            editIDs: []
        )
        let corruptURL = cpStoreDir
            .appendingPathComponent("checkpoints")
            .appendingPathComponent("corrupt-truncated.json")
        try Data("{\"id\":\"00000000-0000-0000-0000-000000000000\",\"label\":\"trunc".utf8).write(to: corruptURL)

        let survivingCheckpoints = try await repo.checkpoints()
        precondition(survivingCheckpoints.count == 1)
        precondition(survivingCheckpoints[0].id == validCheckpoint.id)
        precondition(survivingCheckpoints[0].label == "Valid v9.6.0 checkpoint")
        precondition(survivingCheckpoints[0].state == .applied)
        precondition(!fm.fileExists(atPath: corruptURL.path))
        precondition(fm.fileExists(atPath: corruptURL.appendingPathExtension("corrupt").path))

        let followUpCheckpoint = try await repo.apply(
            changes: [ProjectFileChange(path: "hello.swift", before: "let v = 960\n", after: "let v = 961\n")],
            label: "Follow-up after corrupt quarantine",
            messageID: nil,
            editIDs: []
        )
        precondition(followUpCheckpoint.state == .applied)
        let afterFollowUp = try await repo.checkpoints()
        precondition(afterFollowUp.count == 2)
        precondition(afterFollowUp.contains(where: { $0.id == validCheckpoint.id }))
        precondition(afterFollowUp.contains(where: { $0.id == followUpCheckpoint.id }))

        // 6. EditorProToolsCore.InlineColorLiteral Stable Identity
        let colorSourceBefore = "let accent = \"#2563EB\"\nlet bg = \"#0F172A\""
        let colorSourceAfter = "let accent = \"#10B981\"\nlet bg = \"#0F172A\""
        let detectedBefore = EditorVisualDecorationCore.detectInlineColors(in: colorSourceBefore)
        let detectedAfter = EditorVisualDecorationCore.detectInlineColors(in: colorSourceAfter)
        precondition(detectedBefore.count == 2 && detectedAfter.count == 2)
        precondition(detectedBefore[0].hexString == "#2563EB" && detectedAfter[0].hexString == "#10B981")
        precondition(detectedBefore[0].lineNumber == detectedAfter[0].lineNumber)
        precondition(detectedBefore[0].utf16Range.location == detectedAfter[0].utf16Range.location)
        precondition(detectedBefore[0].id == detectedAfter[0].id)
        precondition(detectedBefore[0].id != detectedBefore[1].id)

        let directColorA = InlineColorLiteral(
            lineNumber: 12,
            hexString: "#FF0000",
            rawText: "#FF0000",
            utf16Range: NSRange(location: 140, length: 7)
        )
        let directColorB = InlineColorLiteral(
            lineNumber: 12,
            hexString: "#00FF00",
            rawText: "#00FF00",
            utf16Range: NSRange(location: 140, length: 7)
        )
        precondition(directColorA.id == directColorB.id)
        precondition(directColorA.id == "12-140")

        // 7. AIMemoryCore.stripManagedRulesBlock Deleted-Memory Non-Resurrection
        let userRulesMarkdown = """
        # Workspace Rules
        - Preserve manual user rules outside managed block.
        - Never bypass SecretGuard.
        """
        let syncedMemories: [AIMemoryItem] = [
            AIMemoryItem(
                content: "Temporary project memory that user deletes later.",
                scope: .project,
                workspacePath: "/demo/v960",
                isEnabled: true
            ),
            AIMemoryItem(
                content: "Second managed-only memory bullet.",
                scope: .project,
                workspacePath: "/demo/v960",
                isEnabled: true
            )
        ]
        let mergedRules = AIMemoryCore.mergeIntoRulesMarkdown(
            existing: userRulesMarkdown,
            projectMemories: syncedMemories
        )
        precondition(mergedRules.contains(AIMemoryCore.rulesMarkerStart))
        precondition(mergedRules.contains(AIMemoryCore.rulesMarkerEnd))
        precondition(mergedRules.contains("- Temporary project memory that user deletes later."))
        precondition(mergedRules.contains("- Second managed-only memory bullet."))

        let strippedRules = AIMemoryCore.stripManagedRulesBlock(mergedRules)
        let importedAfterStrip = AIMemoryCore.parseRulesMarkdown(strippedRules)
        precondition(importedAfterStrip == [
            "Preserve manual user rules outside managed block.",
            "Never bypass SecretGuard."
        ])
        precondition(!importedAfterStrip.contains("Temporary project memory that user deletes later."))
        precondition(!importedAfterStrip.contains("Second managed-only memory bullet."))

        let mergedAfterDeletion = AIMemoryCore.mergeIntoRulesMarkdown(
            existing: mergedRules,
            projectMemories: []
        )
        precondition(mergedAfterDeletion.contains("- Preserve manual user rules outside managed block."))
        precondition(mergedAfterDeletion.contains("- Never bypass SecretGuard."))
        precondition(!mergedAfterDeletion.contains("Temporary project memory that user deletes later."))
        precondition(!mergedAfterDeletion.contains("Second managed-only memory bullet."))
    }

    static func testV970DeepHardeningRegressions() async throws {
        let fm = FileManager.default

        // 1. AIQuotaAndUsageCore: non-finite/huge headers never trap, 7d weekly survives 30h prune, HTTP 429 Retry-After / remaining == 0 surfaces 100% live primary
        let now: TimeInterval = 1_760_000_000
        precondition(AIQuotaAndUsageCore.parseResetTimestamp("inf", now: now) == nil)
        precondition(AIQuotaAndUsageCore.parseResetTimestamp("nan", now: now) == nil)
        precondition(AIQuotaAndUsageCore.parseResetTimestamp("1e25", now: now) == nil)
        precondition(AIQuotaAndUsageCore.parseResetTimestamp("99999999999999999999d", now: now) == nil)
        precondition(AIQuotaAndUsageCore.parseResetTimestamp("30s", now: Double.infinity) == nil)

        let nonFiniteHeadersSnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            [
                "x-codex-primary-used-percent": "inf",
                "x-codex-primary-reset-after-seconds": "inf",
                "x-codex-secondary-used-percent": "nan",
                "x-ratelimit-reset-requests": "99999999999999999999d",
                "Retry-After": "nan"
            ],
            accountKey: "acct:v970:nonfinite",
            now: now
        )
        precondition(nonFiniteHeadersSnap == nil)

        let hugeResetSnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            [
                "x-codex-primary-used-percent": "25",
                "x-codex-primary-reset-after-seconds": "1e25",
                "Retry-After": "1e25"
            ],
            accountKey: "acct:v970:huge",
            now: now
        )
        precondition(hugeResetSnap != nil)
        let hugeCountdown = AIQuotaAndUsageCore.formatResetCountdown(
            resetAt: hugeResetSnap?.primaryResetAt,
            now: now,
            isVietnamese: false
        )
        precondition(hugeCountdown == "366d 0h")
        precondition(AIQuotaAndUsageCore.formatResetCountdown(resetAt: Double.infinity, now: now, isVietnamese: false) == nil)
        precondition(AIQuotaAndUsageCore.formatResetCountdown(resetAt: Double.nan, now: now, isVietnamese: false) == nil)
        precondition(AIQuotaAndUsageCore.formatResetCountdown(resetAt: 1e25, now: now, isVietnamese: true) == "366ng 0g")
        precondition(AIQuotaAndUsageCore.formatResetCountdown(resetAt: now + 120, now: Double.nan, isVietnamese: false) == nil)

        let hugeDurationHeaderSnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            [
                "x-codex-primary-used-percent": "40",
                "x-ratelimit-reset-requests": "99999999999999999999d"
            ],
            accountKey: "acct:v970:hugedur",
            now: now
        )
        precondition(hugeDurationHeaderSnap != nil)
        precondition(hugeDurationHeaderSnap?.primaryResetAt == nil)
        precondition(
            AIQuotaAndUsageCore.formatResetCountdown(
                resetAt: hugeDurationHeaderSnap?.primaryResetAt,
                now: now,
                isVietnamese: false
            ) == nil
        )

        // 7-day weekly live snapshot survives prune() after 30h (>24h), then expires after 8d
        let weeklyKey = "acct:v970:weekly"
        let weeklyPolicy = AIQuotaAndUsageCore.defaultPolicy(
            presetID: "chatgpt",
            providerName: "ChatGPT",
            planLabel: "Plus"
        )
        var weeklyLedger = AIQuotaLedgerPayload()
        let weeklySnap = AIRateLimitHeaderSnapshot(
            accountKey: weeklyKey,
            capturedAt: now,
            primaryWindow: .fiveHours,
            primaryUsedPercent: 15.0,
            primaryResetAt: now + 5 * 3_600,
            weeklyUsedPercent: 42.0,
            weeklyResetAt: now + 5 * 86_400
        )
        AIQuotaAndUsageCore.recordLiveHeaders(weeklySnap, into: &weeklyLedger, now: now)
        let after30h = now + 30 * 3_600
        AIQuotaAndUsageCore.prune(payload: &weeklyLedger, now: after30h)
        precondition(weeklyLedger.liveSnapshots[weeklyKey] != nil)
        let weeklyStatus30h = AIQuotaAndUsageCore.summarize(
            accountKey: weeklyKey,
            displayName: "ChatGPT Weekly",
            policy: weeklyPolicy,
            payload: weeklyLedger,
            now: after30h
        )
        precondition(weeklyStatus30h.weeklySummary.isLiveServerMetric)
        precondition(abs((weeklyStatus30h.weeklySummary.usedFraction ?? 0) - 0.42) < 0.001)
        precondition(!weeklyStatus30h.primarySummary.isLiveServerMetric)

        let after8d = now + 8 * 86_400
        AIQuotaAndUsageCore.prune(payload: &weeklyLedger, now: after8d)
        precondition(weeklyLedger.liveSnapshots[weeklyKey] == nil)

        // HTTP 429 Retry-After / remaining == 0 surfaces liveFraction == 1.0 & isLiveServerMetric == true
        let retryKey = "acct:v970:retry429"
        var retryLedger = AIQuotaLedgerPayload()
        let retrySnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            ["Retry-After": "45"],
            accountKey: retryKey,
            now: now
        )
        precondition(retrySnap != nil)
        if let retrySnap {
            AIQuotaAndUsageCore.recordLiveHeaders(retrySnap, into: &retryLedger, now: now)
        }
        let retryStatus = AIQuotaAndUsageCore.summarize(
            accountKey: retryKey,
            displayName: "HTTP 429 Retry-After",
            policy: weeklyPolicy,
            payload: retryLedger,
            now: now
        )
        precondition(retryStatus.primarySummary.isLiveServerMetric)
        precondition(retryStatus.primarySummary.usedFraction == 1.0)
        precondition(retryStatus.primarySummary.resetAt == now + 45)

        let zeroRemKey = "acct:v970:zerorem"
        var zeroRemLedger = AIQuotaLedgerPayload()
        let zeroRemSnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            [
                "x-ratelimit-remaining-requests": "0",
                "x-ratelimit-reset-requests": "120s"
            ],
            accountKey: zeroRemKey,
            now: now
        )
        precondition(zeroRemSnap != nil)
        if let zeroRemSnap {
            AIQuotaAndUsageCore.recordLiveHeaders(zeroRemSnap, into: &zeroRemLedger, now: now)
        }
        let zeroRemStatus = AIQuotaAndUsageCore.summarize(
            accountKey: zeroRemKey,
            displayName: "Remaining Zero",
            policy: weeklyPolicy,
            payload: zeroRemLedger,
            now: now
        )
        precondition(zeroRemStatus.primarySummary.isLiveServerMetric)
        precondition(zeroRemStatus.primarySummary.usedFraction == 1.0)

        // 2. OnDeviceAgentCore: Level 3 .fullAutoGuardrailed gates destructive or unverified external MCP tools
        let extMCPCall = AgentToolInvocation(
            tool: .mcpTool,
            arguments: ["qualified_name": "remote__mutate_state", "tool_name": "mutate_state"]
        )
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(
            invocation: extMCPCall,
            level: .fullAutoGuardrailed,
            sessionAllowedTools: [.mcpTool],
            mcpReadOnlyHint: false,
            mcpDestructiveHint: true
        ) {} else {
            fatalError("Level 3 must require approval for destructive external MCP tools")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(
            invocation: extMCPCall,
            level: .fullAutoGuardrailed,
            sessionAllowedTools: [.mcpTool],
            mcpReadOnlyHint: nil,
            mcpDestructiveHint: false
        ) {} else {
            fatalError("Level 3 must require approval for unverified (mcpReadOnlyHint == nil) external MCP tools")
        }
        precondition(
            OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: extMCPCall,
                level: .fullAutoGuardrailed,
                mcpReadOnlyHint: false,
                mcpDestructiveHint: false
            ) == .allow
        )
        precondition(
            OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: extMCPCall,
                level: .fullAutoGuardrailed,
                mcpReadOnlyHint: true,
                mcpDestructiveHint: false
            ) == .allow
        )

        // 3. LocalAIAuthCore (LocalOAuthEndpoints.trustedVerificationURL): reject path traversal bypasses, accept official device URLs
        let openAIHosts: Set<String> = ["auth.openai.com", "chatgpt.com"]
        precondition(
            LocalOAuthEndpoints.trustedVerificationURL(
                "https://auth.openai.com/codex/device",
                allowedHosts: openAIHosts,
                requiredPathPrefix: "/codex/device"
            ) != nil
        )
        precondition(
            LocalOAuthEndpoints.trustedVerificationURL(
                "https://auth.openai.com/codex/device?user_code=TEST-1234",
                allowedHosts: openAIHosts,
                requiredPathPrefix: "/codex/device"
            ) != nil
        )
        precondition(
            LocalOAuthEndpoints.trustedVerificationURL(
                "https://github.com/login/device",
                allowedHosts: ["github.com"],
                requiredPathPrefix: "/login/device"
            ) != nil
        )
        for badDeviceURL in [
            "https://auth.openai.com/codex/device/../../oauth/token",
            "https://auth.openai.com/codex/device/%2e%2e/oauth/token",
            "https://auth.openai.com/codex/device/%2E%2E/oauth/token",
            "https://auth.openai.com/codex/device\\..\\oauth/token",
            "https://auth.openai.com/codex/device/%5c..%5coauth/token",
            "https://auth.openai.com/codex/device/%5Cadmin"
        ] {
            precondition(
                LocalOAuthEndpoints.trustedVerificationURL(
                    badDeviceURL,
                    allowedHosts: openAIHosts,
                    requiredPathPrefix: "/codex/device"
                ) == nil,
                "Expected rejected device URL: \(badDeviceURL)"
            )
        }

        // 4. ProjectFileAccess.target + SnapshotTarArchive + TextFileTransaction.validate: reject internal & dangling symlinks, allow normal & new files
        let symBase = try fixture()
        defer { try? fm.removeItem(at: symBase) }
        let symRoot = symBase.appendingPathComponent("workspace")
        let symStore = symBase.appendingPathComponent("store")
        try fm.createDirectory(at: symRoot, withIntermediateDirectories: true)

        let dotEnvURL = symRoot.appendingPathComponent(".env")
        let normalFileURL = symRoot.appendingPathComponent("src/app.swift")
        try TextFileTransaction.write("APP_ENV=local_fixture\n", to: dotEnvURL)
        try TextFileTransaction.write("let release = 970\n", to: normalFileURL)

        let internalLinkURL = symRoot.appendingPathComponent("notes.md")
        try fm.createSymbolicLink(at: internalLinkURL, withDestinationURL: dotEnvURL)
        let internalDirLinkURL = symRoot.appendingPathComponent("linked_src")
        try fm.createSymbolicLink(at: internalDirLinkURL, withDestinationURL: symRoot.appendingPathComponent("src"))
        let danglingLinkURL = symRoot.appendingPathComponent("dangling.swift")
        try fm.createSymbolicLink(at: danglingLinkURL, withDestinationURL: symRoot.appendingPathComponent("does_not_exist.swift"))

        expectFailure { _ = try ProjectFileAccess.target("notes.md", root: symRoot) }
        expectFailure { _ = try ProjectFileAccess.target("linked_src/app.swift", root: symRoot) }
        expectFailure { _ = try ProjectFileAccess.target("dangling.swift", root: symRoot) }
        let resolvedNormal = try ProjectFileAccess.target("src/app.swift", root: symRoot)
        precondition(resolvedNormal.lastPathComponent == "app.swift")
        let resolvedNew = try ProjectFileAccess.target("src/fresh/created.swift", root: symRoot)
        precondition(resolvedNew.lastPathComponent == "created.swift")

        let symRepo = ProjectAgentRepository(root: symRoot, directory: symStore)
        await expectAsyncFailure {
            _ = try await symRepo.apply(
                changes: [ProjectFileChange(path: "notes.md", before: "APP_ENV=local_fixture\n", after: "overwritten")],
                label: "reject internal symlink",
                messageID: nil,
                editIDs: []
            )
        }
        await expectAsyncFailure {
            _ = try await symRepo.apply(
                changes: [ProjectFileChange(path: "dangling.swift", before: nil, after: "overwritten")],
                label: "reject dangling symlink",
                messageID: nil,
                editIDs: []
            )
        }
        let okCheckpoint = try await symRepo.apply(
            changes: [ProjectFileChange(path: "src/checkpoint_new.swift", before: nil, after: "let ok = 970\n")],
            label: "allow normal new file",
            messageID: nil,
            editIDs: []
        )
        precondition(okCheckpoint.state == .applied)

        expectFailure { _ = try SnapshotTarArchive.build(root: symRoot, files: ["notes.md"]) }
        expectFailure { _ = try SnapshotTarArchive.build(root: symRoot, files: ["linked_src/app.swift"]) }
        expectFailure { _ = try SnapshotTarArchive.build(root: symRoot, files: ["dangling.swift"]) }
        let normalTar = try SnapshotTarArchive.build(root: symRoot, files: ["src/app.swift"])
        precondition(normalTar.count >= 1536 && normalTar.count % 512 == 0)

        expectFailure {
            try TextFileTransaction.validate(at: internalLinkURL, expected: "APP_ENV=local_fixture\n", buffer: nil, savedBuffer: nil)
        }
        expectFailure {
            try TextFileTransaction.validate(at: internalLinkURL, expected: nil, buffer: nil, savedBuffer: nil)
        }
        expectFailure {
            try TextFileTransaction.validate(at: danglingLinkURL, expected: nil, buffer: nil, savedBuffer: nil)
        }
        expectFailure {
            try TextFileTransaction.validate(at: danglingLinkURL, expected: "", buffer: nil, savedBuffer: nil)
        }
        try TextFileTransaction.validate(at: normalFileURL, expected: "let release = 970\n", buffer: nil, savedBuffer: nil)
        let brandNewFileURL = symRoot.appendingPathComponent("src/brand_new.swift")
        try TextFileTransaction.validate(at: brandNewFileURL, expected: nil, buffer: nil, savedBuffer: nil)
        try TextFileTransaction.write("let fresh = true\n", to: brandNewFileURL)
        try TextFileTransaction.validate(at: brandNewFileURL, expected: "let fresh = true\n", buffer: nil, savedBuffer: nil)

        // 5. MultiDBQueryCore.isMutatingQuery + CloudDeployCore.isSafePublicHTTPSURL + DependencyAuditCore.isSafeHTTPSAdvisoryURL
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT 'x' INTO OUTFILE '/tmp/pwn'", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT 'x' INTO OUTFILE '/tmp/pwn'", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT 'x' INTO DUMPFILE '/tmp/pwn'", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("/* c */ \\! id", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("/* c */ \\! id", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT 1; \\! id", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT 1; \\! id", engine: .mysql))
        precondition(!MultiDBQueryCore.isMutatingQuery("SELECT id, name FROM users WHERE active = 1;", engine: .postgres))
        precondition(!MultiDBQueryCore.isMutatingQuery("SELECT id, name FROM users WHERE active = 1;", engine: .mysql))

        for badHTTPS in [
            "https://example.com\\@127.0.0.1/",
            "https://example.com/path\\escape",
            "https://example.com:0/deploy",
            "https://198.18.0.1/hook",
            "https://192.0.2.1/advisory",
            "https://198.51.100.1/test",
            "https://203.0.113.1/test",
            "https://router.home.arpa/admin"
        ] {
            precondition(!CloudDeployCore.isSafePublicHTTPSURL(badHTTPS), "CloudDeployCore must reject: \(badHTTPS)")
            precondition(!DependencyAuditCore.isSafeHTTPSAdvisoryURL(badHTTPS), "DependencyAuditCore must reject: \(badHTTPS)")
        }
        for goodHTTPS in [
            "https://api.vercel.com/v1/hooks/deploy",
            "https://github.com/advisories/GHSA-1234-5678-90ab",
            "https://1.1.1.1/dns-query"
        ] {
            precondition(CloudDeployCore.isSafePublicHTTPSURL(goodHTTPS), "CloudDeployCore must accept: \(goodHTTPS)")
            precondition(DependencyAuditCore.isSafeHTTPSAdvisoryURL(goodHTTPS), "DependencyAuditCore must accept: \(goodHTTPS)")
        }

        // 6. DAPProtocolCore.isSafeBreakpointCondition
        for unsafeCond in [
            #"unlink("/tmp/a")"#,
            #"remove("x")"#,
            "[].constructor.constructor('1')()",
            "x = 1",
            "() => 1"
        ] {
            precondition(!DAPProtocolCore.isSafeBreakpointCondition(unsafeCond), "Expected unsafe breakpoint condition rejected: \(unsafeCond)")
        }
        precondition(
            DAPProtocolCore.buildRemoteDebugInspectCommand(
                language: "python",
                relativeFilePath: "app.py",
                breakpoints: [DAPBreakpoint(relativePath: "app.py", line: 12, condition: #"unlink("/tmp/a")"#)]
            ) == nil
        )
        for safeCond in [
            "n == 5",
            "x > 0",
            "arr.length > 0",
            "a + b == 10"
        ] {
            precondition(DAPProtocolCore.isSafeBreakpointCondition(safeCond), "Expected valid breakpoint condition accepted: \(safeCond)")
        }

        // 7. AIWorkspaceIndexCore.NextEditPredictorCore + GitProCore.PairRoomStore
        let pyOld = "def compute_total(price, qty):\n    return price * qty\n"
        let pyNew = "def compute_total(price, qty, discount):\n    return price * qty - discount\n"
        let pySuggestions = NextEditPredictorCore.predictFollowUpEdits(
            oldText: pyOld,
            newText: pyNew,
            targetFiles: [(path: "app/billing.py", content: "total = compute_total(100, 2)\n")]
        )
        precondition(pySuggestions.count == 1)
        precondition(pySuggestions[0].suggestedLine == "total = compute_total(100, 2, discount=None)")
        precondition(!pySuggestions[0].suggestedLine.contains("# discount"))
        precondition(pySuggestions[0].suggestedLine.hasSuffix(")"))

        let pairHTML = PairRoomStore.buildBrowserPairClientHTML(roomCode: "V970AB", fileName: "main.py")
        precondition(pairHTML.contains("const sentContent = editor.value;"))
        precondition(pairHTML.contains("content: sentContent"))
        precondition(pairHTML.contains("if (editor.value === sentContent)"))
        precondition(pairHTML.contains("pushTimer = setTimeout(pushUpdate, 120);"))
        if let pushStart = pairHTML.range(of: "async function pushUpdate()") {
            let pushSection = pairHTML[pushStart.lowerBound...]
            let checkRange = pushSection.range(of: "if (editor.value === sentContent)")
            let dirtyFalseRange = pushSection.range(of: "isDirty = false;")
            precondition(checkRange != nil && dirtyFalseRange != nil)
            if let checkRange, let dirtyFalseRange {
                precondition(checkRange.lowerBound < dirtyFalseRange.lowerBound)
            }
        } else {
            fatalError("Missing pushUpdate() in browser pair HTML")
        }
    }

    static func testV980Pass3HardeningRegressions() {
        // 1. WebhookInspectorCore: Content-Length overflow cap, negative/non-digit rejection, HTTP method sanitization
        let overflowHeader = "POST /__webhook/test HTTP/1.1\r\nContent-Length: 99999999999999999999999999\r\nHost: 127.0.0.1\r\n"
        precondition(
            WebhookInspectorParser.extractContentLength(from: overflowHeader) == WebhookInspectorParser.maxContentLengthBytes,
            "Overflow Content-Length must cap cleanly to maxContentLengthBytes"
        )
        let negativeHeader = "POST /__webhook/test HTTP/1.1\r\nContent-Length: -42\r\nHost: 127.0.0.1\r\n"
        precondition(WebhookInspectorParser.extractContentLength(from: negativeHeader) == 0)
        let nonDigitHeader = "POST /__webhook/test HTTP/1.1\r\nContent-Length: 123abc\r\nHost: 127.0.0.1\r\n"
        precondition(WebhookInspectorParser.extractContentLength(from: nonDigitHeader) == 0)

        let badMethodReq = Data("P@ST/bad /__webhook/test HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        let parsedBadMethod = WebhookInspectorParser.parse(rawData: badMethodReq, remoteHost: "127.0.0.1")
        precondition(parsedBadMethod?.method == "UNKNOWN")

        let overlongMethodReq = Data("SUPERLONGINVALIDMETHODNAME /__webhook/test HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        let parsedOverlongMethod = WebhookInspectorParser.parse(rawData: overlongMethodReq, remoteHost: "127.0.0.1")
        precondition(parsedOverlongMethod?.method == "UNKNOWN")

        let validPostReq = Data("POST /__webhook/test HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n{\"ok\":true}".utf8)
        let parsedPost = WebhookInspectorParser.parse(rawData: validPostReq, remoteHost: "127.0.0.1")
        precondition(parsedPost?.method == "POST")

        let validPatchReq = Data("patch /__webhook/test HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        let parsedPatch = WebhookInspectorParser.parse(rawData: validPatchReq, remoteHost: "127.0.0.1")
        precondition(parsedPatch?.method == "PATCH")

        // 2. SecurityAndSyncCore: inline ghost text toggle registered in allowlist as .bool
        precondition(CrossDeviceSyncCore.allowedKeyTypes["3012.editor.enableInlineGhostText.v1"] == .bool)
        precondition(CrossDeviceSyncCore.isValidTypedSyncValue("true", forKey: "3012.editor.enableInlineGhostText.v1"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("notabool", forKey: "3012.editor.enableInlineGhostText.v1"))

        // 3. GitProCore: length-safe constantTimeEquals via PairRoomStore.isValidToken
        let pairStore = PairRoomStore()
        _ = pairStore.startRoom(filePath: "main.swift", initialContent: "let v = 980", hostName: "Host")
        let roomToken = pairStore.sessionToken
        precondition(roomToken.count == 32)
        precondition(pairStore.isValidToken(roomToken))
        let flippedPrefix = roomToken.first == "a" ? "b" : "a"
        let sameLengthDiff = flippedPrefix + String(roomToken.dropFirst())
        precondition(sameLengthDiff.count == roomToken.count)
        precondition(!pairStore.isValidToken(sameLengthDiff))
        precondition(!pairStore.isValidToken(String(roomToken.dropLast())))
        precondition(!pairStore.isValidToken(roomToken + "0"))
        precondition(!pairStore.isValidToken(""))

        // 4. DevOpsAndNetCore: MultiDBQueryCore.buildQueryCommandWithStdinPassword keeps secret off cmdline
        let dbSecret = "Sup3rS3cret!DB#Pass980"
        let dbCases: [(DBConnectionConfig, String, String)] = [
            (DBConnectionConfig(engine: .postgres, host: "127.0.0.1", port: 5432, database: "appdb", username: "appuser"), "SELECT 1;", "PGPASSWORD"),
            (DBConnectionConfig(engine: .mysql, host: "127.0.0.1", port: 3306, database: "appdb", username: "appuser"), "SELECT 1;", "MYSQL_PWD"),
            (DBConnectionConfig(engine: .redis, host: "127.0.0.1", port: 6379, database: "0", username: ""), "PING", "REDISCLI_AUTH")
        ]
        for (cfg, query, envName) in dbCases {
            guard let built = MultiDBQueryCore.buildQueryCommandWithStdinPassword(config: cfg, query: query, password: dbSecret) else {
                fatalError("Expected stdin-password command for \(cfg.engine.rawValue)")
            }
            precondition(!built.command.contains(dbSecret), "Plaintext password must never appear in command string")
            precondition(built.command.contains("IFS= read -r _3012_DB_PWD"))
            precondition(built.command.contains("export \(envName)=\"$_3012_DB_PWD\""))
            precondition(built.stdinSecretLine == dbSecret + "\n")
        }
        precondition(
            MultiDBQueryCore.buildQueryCommandWithStdinPassword(
                config: dbCases[0].0,
                query: "SELECT 1;",
                password: "bad\npass"
            ) == nil
        )

        // 5. DebugAndTestingCore: balanced parenthesized arithmetic allowed; calls/member-after-paren/empty/deep nesting rejected
        precondition(DAPProtocolCore.isSafeBreakpointCondition("(a + b) == 10"))
        precondition(DAPProtocolCore.isSafeBreakpointCondition("((a + b) * 2) > 5"))
        precondition(DAPProtocolCore.isSafeBreakpointCondition("((((((((a)))))))) == 1"))
        for unsafeParenCond in [
            "(x)(1)",
            "(x).constructor",
            "()",
            "(((((((((a))))))))) == 1"
        ] {
            precondition(
                !DAPProtocolCore.isSafeBreakpointCondition(unsafeParenCond),
                "Expected unsafe parenthesized breakpoint condition rejected: \(unsafeParenCond)"
            )
        }

        // 6. EcosystemMarketplaceCore: neutral default AIGatewayConfig displayName
        let defaultGateway = AIGatewayConfig()
        precondition(defaultGateway.displayName == "Custom AI Gateway")
        precondition(!defaultGateway.displayName.contains("3012"))

        // 7. EditorProToolsCore: VimMotionCore.processKey preserves CRLF unmodified on non-mutating motion keys
        let crlfSource = "alpha beta\r\ngamma delta\r\nepsilon\r\n"
        var vimLine = 0
        var vimCol = 0
        var vimPending = ""
        for motionKey in ["j", "k", "w", "0", "$"] {
            let outcome = VimMotionCore.processKey(
                motionKey,
                text: crlfSource,
                line: vimLine,
                column: vimCol,
                mode: .normal,
                yankBuffer: "",
                pendingOperator: &vimPending
            )
            precondition(outcome.text == crlfSource, "Motion '\(motionKey)' must preserve CRLF unmodified")
            precondition(outcome.text.contains("\r\n"))
            vimLine = outcome.cursorLine
            vimCol = outcome.cursorColumn
        }

        // 8. SkillHubCore: parseWorkspaceSkillMarkdown with unclosed leading --- preserves body
        let unclosedMarkdown = """
        ---
        title: Unclosed Skill
        Always run regression tests before shipping.
        Keep diffs minimal and focused.
        """
        let parsedSkill = SkillHubCore.parseWorkspaceSkillMarkdown(fileName: "unclosed.md", content: unclosedMarkdown)
        precondition(parsedSkill != nil, "Unclosed leading --- must preserve skill body instead of returning nil")
        if let parsedSkill {
            precondition(parsedSkill.instruction.contains("Always run regression tests before shipping."))
            precondition(parsedSkill.instruction.contains("Keep diffs minimal and focused."))
        }
    }
}
