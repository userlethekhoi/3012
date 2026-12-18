import Foundation

extension CoreRegressionTests {
    static func testV990Pass4HardeningRegressions() throws {
        let fm = FileManager.default

        // 1. Protected/sensitive path blocking across AgentContextSecretGuard, AgentFilePatchEngine, ProjectFileAccess & CommonJSModuleResolver
        let blockedPaths = [
            ".git/config",
            ".GIT/hooks/pre-commit",
            ".git./config",
            ".3012meta/agent/memory.json",
            ".3012/sync-backups/x",
            ".3012./skills/foo.md",
            ".3012/skills/.env.md",
            ".3012/skills/sub/foo.md",
            ".3012vault/k"
        ]
        let allowedPaths = [
            "Sources/App.swift",
            "README.md",
            ".3012/skills/swiftui-helper.md",
            ".3012/walkthrough.json"
        ]
        for path in blockedPaths {
            precondition(AgentContextSecretGuard.isSensitivePath(path), "AgentContextSecretGuard must block: \(path)")
            precondition(!AgentFilePatchEngine.isSafeRelativePath(path), "AgentFilePatchEngine must reject: \(path)")
            precondition(ProjectFileAccess.isSensitivePath(path), "ProjectFileAccess must block: \(path)")
        }
        for path in allowedPaths {
            precondition(!AgentContextSecretGuard.isSensitivePath(path), "AgentContextSecretGuard must allow: \(path)")
            precondition(AgentFilePatchEngine.isSafeRelativePath(path), "AgentFilePatchEngine must allow: \(path)")
            precondition(!ProjectFileAccess.isSensitivePath(path), "ProjectFileAccess must allow: \(path)")
        }
        precondition(ProjectFileAccess.hasProtectedSegment(".3012/skills/swiftui-helper.md"), "Strict hasProtectedSegment must still block .3012/ for untrusted VPS/JS bridges")
        precondition(ProjectFileAccess.hasProtectedSegment(".3012/walkthrough.json"), "Strict hasProtectedSegment must still block .3012/ for untrusted VPS/JS bridges")

        let cjsRoot = try fixture()
        defer { try? fm.removeItem(at: cjsRoot) }
        let blockedCJSModules = [
            ".git/config.json",
            ".GIT/hooks/pre-commit.json",
            ".git./config.json",
            ".3012meta/agent/memory.json",
            ".3012/sync-backups/x.json",
            ".3012vault/k.json"
        ]
        for rel in blockedCJSModules {
            let fileURL = cjsRoot.appendingPathComponent(rel)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #"{"secret":true}"#.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        let allowedAppJS = cjsRoot.appendingPathComponent("Sources/App.js")
        try fm.createDirectory(at: allowedAppJS.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "module.exports = 'ok';".write(to: allowedAppJS, atomically: true, encoding: .utf8)
        let allowedReadmeJSON = cjsRoot.appendingPathComponent("README.json")
        try #"{"doc":"ok"}"#.write(to: allowedReadmeJSON, atomically: true, encoding: .utf8)

        let cjsResolver = CommonJSModuleResolver(root: cjsRoot)
        for rel in blockedCJSModules {
            do {
                _ = try cjsResolver.resolve("./" + rel, from: "main.js")
                fatalError("CommonJSModuleResolver must block sensitive module path: \(rel)")
            } catch ProjectAgentFailure.invalidPath(_) {
                // Expected security rejection
            }
        }
        let resolvedApp = try cjsResolver.resolve("./Sources/App.js", from: "main.js")
        precondition(resolvedApp.path == "Sources/App.js" && resolvedApp.source.contains("ok"))
        let resolvedReadme = try cjsResolver.resolve("./README.json", from: "main.js")
        precondition(resolvedReadme.path == "README.json" && resolvedReadme.json)

        // 2. SQLiteRunnerCore: 1 MiB SQLITE_LIMIT_LENGTH cap, SQLITE_BLOB rendering, and safe maxCellWidth: 0
        let zeroWidthTable = SQLiteRunnerCore.formatTable(
            columns: ["id", "name"],
            rows: [["1", "alpha"], ["2", "beta"]],
            maxCellWidth: 0
        )
        precondition(!zeroWidthTable.isEmpty && zeroWidthTable.contains("(2 rows)"))
        let negativeWidthTable = SQLiteRunnerCore.formatTable(
            columns: ["col"],
            rows: [["abcdef"]],
            maxCellWidth: -5
        )
        precondition(!negativeWidthTable.isEmpty && negativeWidthTable.contains("…"))

        #if canImport(SQLite3)
        let overLimitBlob = SQLiteRunnerCore.execute(sql: "SELECT zeroblob(5000000);")
        precondition(overLimitBlob.failed, "5 MB zeroblob must fail cleanly instead of OOM")
        precondition(overLimitBlob.output.contains("[SQLite Error]"))

        let hexBlob = SQLiteRunnerCore.execute(sql: "SELECT X'DEADBEEF' AS b;")
        precondition(!hexBlob.failed && hexBlob.rowsReturned == 1)
        precondition(hexBlob.output.contains("<BLOB 4B>"), "Expected <BLOB 4B> for 4-byte hex blob")
        #endif

        // 3. FreeLLMDirectoryCore: huge numeric fields (1e30) do not trap when converting to Int
        let hugeMetricsJSON = #"""
        {
          "updated_at": "2026-12-15T00:00:00Z",
          "model_count": 1e30,
          "providers": [
            {
              "slug": "huge-metrics-provider",
              "name": "Huge Metrics Provider",
              "openai_base_url": "https://api.example.com/v1",
              "signup_requirement": "registration",
              "verified": true,
              "openai_compatible": true,
              "rpm": 1e30,
              "rate_limit": 1e30,
              "models": []
            }
          ]
        }
        """#
        guard let hugeMetricsSnapshot = FreeLLMDirectoryCore.parseDirectoryJSON(Data(hugeMetricsJSON.utf8)) else {
            fatalError("FreeLLMDirectoryCore.parseDirectoryJSON must handle 1e30 metrics without trapping")
        }
        precondition(hugeMetricsSnapshot.providers.count == 1)
        precondition(hugeMetricsSnapshot.modelCount == 0)

        // 4. AgentToolkitV3Core.applyUnifiedDiff: extreme line numbers fail cleanly without integer overflow trap
        let baseDiffInput = "alpha\nbeta\n"
        let overflowLineDiff = """
        @@ -9223372036854775807,1 +1,1 @@
        -alpha
        +ALPHA
        """
        let overflowLineRes = AgentToolkitV3Core.applyUnifiedDiff(original: baseDiffInput, diffText: overflowLineDiff)
        precondition(overflowLineRes.appliedHunks == 0)
        precondition(overflowLineRes.failedHunks > 0)
        precondition(overflowLineRes.errorSummary != nil)
        precondition(overflowLineRes.updatedContent == baseDiffInput)

        let overflowCountDiff = """
        @@ -1,9223372036854775807 +1,1 @@
        -alpha
        +ALPHA
        """
        let overflowCountRes = AgentToolkitV3Core.applyUnifiedDiff(original: baseDiffInput, diffText: overflowCountDiff)
        precondition(overflowCountRes.appliedHunks == 0 && overflowCountRes.failedHunks > 0 && overflowCountRes.updatedContent == baseDiffInput)

        // 5. SSRF URL guards: OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL & AgentToolkitV3Core.isAllowedAgentHTTPURL
        for blockedURL in [
            "https://metadata.goog/computeMetadata/v1/",
            "https://kubernetes/",
            "https://svc.kubernetes/",
            "https://foo.corp/",
            "https://foo.localnet/",
            "https://a.123/",
            "https://api.openai.com/v1\\evil",
            "https://api.openai.com/v1\u{07}",
            "https://api.openai.com/v1\nfoo"
        ] {
            precondition(
                !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(blockedURL),
                "OnDeviceAgentPolicyEvaluator must block: \(blockedURL)"
            )
        }
        precondition(OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://api.openai.com/v1/models"))

        for blockedAgentURL in [
            "https://metadata.goog/computeMetadata/v1/",
            "https://kubernetes.default/",
            "https://kubernetes.default.svc/",
            "https://foo.corp/",
            "https://a.123/",
            "https://api.openai.com/v1\\evil",
            "https://api.openai.com/v1\u{07}"
        ] {
            precondition(
                !AgentToolkitV3Core.isAllowedAgentHTTPURL(blockedAgentURL, allowedLiveServerPort: nil),
                "AgentToolkitV3Core must block: \(blockedAgentURL)"
            )
        }
        precondition(AgentToolkitV3Core.isAllowedAgentHTTPURL("https://api.openai.com/v1/models", allowedLiveServerPort: nil))

        // 6. AIQuotaAndUsageCore: absurd Retry-After and Codex reset deltas capped to <= 366 * 86_400 seconds
        let quotaNow: TimeInterval = 1_765_000_000
        let maxResetDelta: TimeInterval = 366 * 86_400
        precondition(AIQuotaAndUsageCore.maxResetDeltaSeconds == maxResetDelta)

        guard let cappedRetrySnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            ["Retry-After": "99999999999"],
            accountKey: "acct-v990-retry",
            now: quotaNow
        ) else {
            fatalError("Expected non-nil rate-limit snapshot for Retry-After header")
        }
        precondition(cappedRetrySnap.retryAfterSeconds != nil)
        if let retrySec = cappedRetrySnap.retryAfterSeconds {
            precondition(retrySec <= maxResetDelta && retrySec == maxResetDelta)
        }
        if let resetAt = cappedRetrySnap.primaryResetAt {
            precondition(resetAt - quotaNow <= maxResetDelta)
        }

        guard let cappedCodexSnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            [
                "x-codex-primary-used-percent": "80",
                "x-codex-primary-reset-after-seconds": "99999999999",
                "x-codex-secondary-used-percent": "50",
                "x-codex-secondary-reset-after-seconds": "99999999999"
            ],
            accountKey: "acct-v990-codex",
            now: quotaNow
        ) else {
            fatalError("Expected non-nil rate-limit snapshot for Codex reset headers")
        }
        precondition(cappedCodexSnap.primaryResetAt != nil && cappedCodexSnap.weeklyResetAt != nil)
        if let pReset = cappedCodexSnap.primaryResetAt {
            precondition(pReset - quotaNow <= maxResetDelta && pReset - quotaNow == maxResetDelta)
        }
        if let wReset = cappedCodexSnap.weeklyResetAt {
            precondition(wReset - quotaNow <= maxResetDelta && wReset - quotaNow == maxResetDelta)
        }

        // 7. DevOpsAndNetCore: VPSSSLCertStatus parsing with extreme now: Date values never traps
        let sslCertOutput = """
        notBefore=Jan  1 00:00:00 2026 GMT
        notAfter=Dec 31 23:59:59 2027 GMT
        subject=CN = example.com
        """
        if let certFarFuture = VPSOpsParser.parseSSLCertOutput(sslCertOutput, host: "example.com", now: Date(timeIntervalSince1970: 1e20)) {
            precondition(certFarFuture.daysRemaining == -365_000 && certFarFuture.isExpired && certFarFuture.isExpiringSoon)
        } else {
            fatalError("Expected bounded VPSSSLCertStatus for extreme future date")
        }
        if let certFarPast = VPSOpsParser.parseSSLCertOutput(sslCertOutput, host: "example.com", now: Date(timeIntervalSince1970: -1e20)) {
            precondition(certFarPast.daysRemaining == 365_000 && !certFarPast.isExpired && !certFarPast.isExpiringSoon)
        } else {
            fatalError("Expected bounded VPSSSLCertStatus for extreme past date")
        }
        precondition(VPSOpsParser.parseSSLCertOutput(sslCertOutput, host: "example.com", now: Date.distantFuture)?.isExpired == true)
        precondition(VPSOpsParser.parseSSLCertOutput(sslCertOutput, host: "example.com", now: Date.distantPast)?.isExpired == false)
        precondition(VPSOpsParser.parseSSLCertOutput(sslCertOutput, host: "example.com", now: Date(timeIntervalSince1970: .infinity)) == nil)

        // 8. ProjectTestPresets: ignore symlinked package.json & Makefile pointing outside workspace
        let presetBase = try fixture()
        defer { try? fm.removeItem(at: presetBase) }
        let presetWorkspace = presetBase.appendingPathComponent("ws")
        try fm.createDirectory(at: presetWorkspace, withIntermediateDirectories: true)
        let outsidePkg = presetBase.appendingPathComponent("outside_package.json")
        try #"{"scripts":{"test":"echo blocked"}}"#.write(to: outsidePkg, atomically: true, encoding: .utf8)
        let outsideMake = presetBase.appendingPathComponent("outside_Makefile")
        try "test:\n\techo blocked\n".write(to: outsideMake, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: presetWorkspace.appendingPathComponent("package.json"), withDestinationURL: outsidePkg)
        try fm.createSymbolicLink(at: presetWorkspace.appendingPathComponent("Makefile"), withDestinationURL: outsideMake)
        let symlinkPresets = ProjectTestPresets.detect(in: presetWorkspace)
        precondition(symlinkPresets.isEmpty, "ProjectTestPresets.detect must ignore symlinked manifests")
    }

    static func testV910Pass5HardeningRegressions() {
        // 1. Nested .3012 and malformed skill filename bypasses must be blocked across all guards,
        // while exact root .3012 user configs and absolute workspace skill paths remain allowed.
        let blockedDot3012BypassPaths = [
            "sub/.3012/walkthrough.json",
            "a/b/.3012/skills/foo.md",
            ".3012/skills/ .env.md",
            ".3012/skills/ .md",
            ".3012/skills/foo\nbar.md",
            ".3012/skills/foo:bar.md"
        ]
        for path in blockedDot3012BypassPaths {
            precondition(
                AgentContextSecretGuard.isSensitivePath(path),
                "AgentContextSecretGuard must block nested/malformed .3012 path: \(path)"
            )
            precondition(
                !AgentFilePatchEngine.isSafeRelativePath(path),
                "AgentFilePatchEngine must reject nested/malformed .3012 path: \(path)"
            )
            precondition(
                ProjectFileAccess.isSensitivePath(path),
                "ProjectFileAccess must block nested/malformed .3012 path: \(path)"
            )
        }

        let allowedRootDot3012Paths = [
            ".3012/walkthrough.json",
            ".3012/skills/swiftui-helper.md"
        ]
        for path in allowedRootDot3012Paths {
            precondition(
                !AgentContextSecretGuard.isSensitivePath(path),
                "AgentContextSecretGuard must allow root user config path: \(path)"
            )
            precondition(
                AgentFilePatchEngine.isSafeRelativePath(path),
                "AgentFilePatchEngine must allow root user config path: \(path)"
            )
            precondition(
                !ProjectFileAccess.isSensitivePath(path),
                "ProjectFileAccess must allow root user config path: \(path)"
            )
        }

        let allowedAbsoluteSkillPath = "/private/var/mobile/App/Proj/.3012/skills/swiftui-helper.md"
        precondition(
            !AgentContextSecretGuard.isSensitivePath(allowedAbsoluteSkillPath),
            "AgentContextSecretGuard must allow absolute workspace .3012 skill path"
        )
        precondition(
            !ProjectFileAccess.isSensitivePath(allowedAbsoluteSkillPath),
            "ProjectFileAccess must allow absolute workspace .3012 skill path"
        )
        precondition(
            !AgentFilePatchEngine.isSafeRelativePath(allowedAbsoluteSkillPath),
            "AgentFilePatchEngine.isSafeRelativePath must still reject absolute paths"
        )
    }

    static func testV911Pass6HardeningRegressions() throws {
        // 1. TestExplorerCore & StructuredLogParserCore: absurd numeric durations / JSON levels must never trap or overflow
        let hugeJestOut = """
        PASS src/huge.test.ts
          ✓ handles huge ms (99999999999999999999 ms)
          ✓ handles huge seconds (99999999999999999999.0s)
        """
        let hugeJest = TestExplorerCore.parseTestOutput(hugeJestOut, framework: .jest)
        precondition(hugeJest.passedCount == 2 && hugeJest.cases.count == 2)
        precondition(hugeJest.cases[0].durationMs == 86_400_000)
        precondition(hugeJest.cases[1].durationMs == 86_400_000)
        precondition(hugeJest.totalDurationMs == 172_800_000)

        let hugeGoOut = """
        === RUN   TestHugeA
        --- PASS: TestHugeA (99999999999999999999.0s)
        === RUN   TestHugeB
        --- PASS: TestHugeB (99999999999999999999.0s)
        """
        let hugeGo = TestExplorerCore.parseTestOutput(hugeGoOut, framework: .goTest)
        precondition(hugeGo.passedCount == 2 && hugeGo.cases.count == 2)
        precondition(hugeGo.cases[0].durationMs == 86_400_000 && hugeGo.cases[1].durationMs == 86_400_000)
        precondition(hugeGo.totalDurationMs == 172_800_000)

        let hugeSwiftOut = """
        Test Case '-[AppTests.HugeTests testHugeXC]' passed (99999999999999999999.0 seconds).
        ✔ Test "testHugeSwiftTesting" passed after 99999999999999999999.0 seconds
        """
        let hugeSwift = TestExplorerCore.parseTestOutput(hugeSwiftOut, framework: .swiftTest)
        precondition(hugeSwift.passedCount == 2 && hugeSwift.cases.count == 2)
        precondition(hugeSwift.cases[0].durationMs == 86_400_000 && hugeSwift.cases[1].durationMs == 86_400_000)

        let hugeLevelEntry = StructuredLogParserCore.parseLine(#"{"level": 1e30, "msg": "hi"}"#, lineIndex: 0)
        precondition(hugeLevelEntry.isJSON)
        precondition(hugeLevelEntry.level == .fatal)
        precondition(hugeLevelEntry.message == "hi")

        let negHugeLevelEntry = StructuredLogParserCore.parseLine(#"{"level": -1e30, "msg": "low"}"#, lineIndex: 1)
        precondition(negHugeLevelEntry.isJSON)
        precondition(negHugeLevelEntry.level == .trace)
        precondition(negHugeLevelEntry.message == "low")

        // 2. CommonJSModuleResolver rejects internal 3012 metadata JSON files
        let fm = FileManager.default
        let cjsRoot = try fixture()
        defer { try? fm.removeItem(at: cjsRoot) }
        let cjsResolver = CommonJSModuleResolver(root: cjsRoot)
        for internalMeta in [".3012baseline.json", ".3012deleted.json", ".3012git.json"] {
            let fileURL = cjsRoot.appendingPathComponent(internalMeta)
            try #"{"internal":true}"#.write(to: fileURL, atomically: true, encoding: .utf8)
            do {
                _ = try cjsResolver.resolve("./" + internalMeta, from: "main.js")
                fatalError("CommonJSModuleResolver must reject \(internalMeta)")
            } catch ProjectAgentFailure.invalidPath(_) {
                // Expected security rejection
            }
        }

        // 3. ProjectFileAccess.hasProtectedSegment enforces inbound sync parity
        for protectedPath in [
            ".git/config",
            ".3012meta/x",
            ".3012/skills/x.md",
            ".3012baseline.json",
            ".3012deleted.json"
        ] {
            precondition(
                ProjectFileAccess.hasProtectedSegment(protectedPath),
                "ProjectFileAccess.hasProtectedSegment must reject \(protectedPath)"
            )
        }
        precondition(!ProjectFileAccess.hasProtectedSegment("Sources/App.swift"))

        // 4. PCSyncCompanionScript wraps fs.watch in try { ... } and uses detached / process-group timeout cleanup
        let repoRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let companionScriptURL = repoRootURL.appendingPathComponent("Sources/Features/Sync/Data/PCSyncCompanionScript.swift")
        if fm.fileExists(atPath: companionScriptURL.path) {
            let companionSource = try String(contentsOf: companionScriptURL, encoding: .utf8)
                .replacingOccurrences(of: "\r\n", with: "\n")
            if let watchRange = companionSource.range(of: "fs.watch(ROOT") {
                let prefixStart = companionSource.index(
                    watchRange.lowerBound,
                    offsetBy: -120,
                    limitedBy: companionSource.startIndex
                ) ?? companionSource.startIndex
                let prefixWindow = String(companionSource[prefixStart..<watchRange.lowerBound])
                precondition(
                    prefixWindow.contains("try {"),
                    "PCSyncCompanionScript must wrap fs.watch(ROOT, ...) in try { ... }"
                )
            } else {
                fatalError("PCSyncCompanionScript missing fs.watch(ROOT, ...)")
            }
            precondition(
                companionSource.contains("detached: isPosix"),
                "PCSyncCompanionScript exec_cmd must spawn with detached: isPosix"
            )
            precondition(
                companionSource.contains("process.kill(-pid, \"SIGTERM\")")
                    && companionSource.contains("process.kill(-pid, \"SIGKILL\")")
                    && companionSource.contains("taskkill")
                    && companionSource.contains("finish(124,"),
                "PCSyncCompanionScript exec_cmd must use process-group timeout cleanup and exit 124"
            )
        }
    }
}
