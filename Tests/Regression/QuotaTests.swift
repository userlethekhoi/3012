import Foundation

extension CoreRegressionTests {
    static func testAIQuotaAndUsageCore() {
        // 1. accountKey isolates Personal vs Business workspaces on the same localAccountID
        let profileID = UUID()
        let sharedAccountID = UUID()
        let personalKey = AIQuotaAndUsageCore.accountKey(
            profileID: profileID,
            presetID: "chatgpt_oauth",
            localAccountID: sharedAccountID,
            localWorkspaceID: "personal"
        )
        let businessKey = AIQuotaAndUsageCore.accountKey(
            profileID: profileID,
            presetID: "chatgpt_oauth",
            localAccountID: sharedAccountID,
            localWorkspaceID: "ws-business-org"
        )
        let profileOnlyKey = AIQuotaAndUsageCore.accountKey(
            profileID: profileID,
            presetID: "chatgpt_oauth",
            localAccountID: nil,
            localWorkspaceID: nil
        )
        precondition(personalKey != businessKey)
        precondition(personalKey != profileOnlyKey)

        // 2. defaultPolicy checks across all major providers & plans
        let kiloPolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "builtin_free_ai", providerName: "Kilo Free")
        precondition(kiloPolicy.primaryWindow == .oneHour && kiloPolicy.primaryRequestLimit == 200 && !kiloPolicy.isUnlimitedLocal)

        let plusPolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "chatgpt_oauth", providerName: "ChatGPT", planLabel: "Plus")
        precondition(plusPolicy.primaryWindow == .fiveHours && plusPolicy.primaryRequestLimit == 80 && plusPolicy.weeklyRequestLimit == 800)

        let bizPolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "chatgpt_oauth", providerName: "ChatGPT", planLabel: "Business")
        precondition(bizPolicy.primaryWindow == .fiveHours && bizPolicy.primaryRequestLimit == 160 && bizPolicy.weeklyRequestLimit == 1_600)

        let bizProlitePolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "chatgpt_oauth", providerName: "ChatGPT", planLabel: "self_serve_business_prolite")
        precondition(bizProlitePolicy.planTitle == "ChatGPT Business" && bizProlitePolicy.primaryRequestLimit == 160 && bizProlitePolicy.weeklyRequestLimit == 1_600)

        let proPolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "chatgpt_oauth", providerName: "ChatGPT", planLabel: "Pro")
        precondition(proPolicy.primaryWindow == .fiveHours && proPolicy.primaryRequestLimit == 500)

        let claudePolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "anthropic", providerName: "Claude")
        precondition(claudePolicy.primaryWindow == .fiveHours)

        let geminiPolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "gemini", providerName: "Google Gemini")
        precondition(geminiPolicy.primaryWindow == .oneDay)

        let copilotPolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "github_copilot", providerName: "GitHub Copilot")
        precondition(copilotPolicy.primaryWindow == .oneHour)

        let openRouterFreePolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "openrouter_free", providerName: "OpenRouter")
        precondition(openRouterFreePolicy.primaryWindow == .oneDay && openRouterFreePolicy.primaryRequestLimit == 50)

        let ollamaPolicy = AIQuotaAndUsageCore.defaultPolicy(presetID: "ollama", providerName: "Ollama")
        precondition(ollamaPolicy.isUnlimitedLocal)

        // 3. parseRateLimitHeaders: ChatGPT/Codex, OpenAI, and Anthropic
        let now: TimeInterval = 1_800_000_000

        let codexSnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            [
                "x-codex-primary-used-percent": "42",
                "x-codex-secondary-used-percent": "18",
                "x-codex-primary-reset-after-seconds": "3600"
            ],
            accountKey: personalKey,
            now: now
        )
        precondition(codexSnap != nil)
        precondition(codexSnap?.primaryWindow == .fiveHours)
        precondition(codexSnap?.primaryUsedPercent == 42)
        precondition(codexSnap?.weeklyUsedPercent == 18)
        precondition(codexSnap?.primaryResetAt == now + 3_600)

        let openAISnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            [
                "x-ratelimit-limit-requests": "200",
                "x-ratelimit-remaining-requests": "150",
                "x-ratelimit-reset-requests": "12m30s"
            ],
            accountKey: "acct-openai",
            now: now
        )
        precondition(openAISnap != nil)
        precondition(openAISnap?.primaryLimitRequests == 200)
        precondition(openAISnap?.primaryRemainingRequests == 150)
        precondition(abs((openAISnap?.primaryResetAt ?? 0) - (now + 750)) < 0.01)

        let anthropicSnap = AIQuotaAndUsageCore.parseRateLimitHeaders(
            [
                "anthropic-ratelimit-tokens-limit": "100000",
                "anthropic-ratelimit-tokens-remaining": "75000",
                "anthropic-ratelimit-requests-reset": "2026-12-14T16:30:00Z"
            ],
            accountKey: "acct-claude",
            now: now
        )
        precondition(anthropicSnap != nil)
        precondition(anthropicSnap?.primaryLimitTokens == 100_000)
        precondition(anthropicSnap?.primaryRemainingTokens == 75_000)
        precondition(anthropicSnap?.primaryResetAt != nil)

        // 4. record, prune (>7 days dropped), and summarize (local rolling 1h/5h/7d + live server header overlay)
        var ledger = AIQuotaLedgerPayload()
        // Stale event older than 7 days -> must be pruned
        AIQuotaAndUsageCore.record(
            event: AIQuotaUsageEvent(
                timestamp: now - (8 * 86_400),
                accountKey: personalKey,
                providerName: "ChatGPT",
                modelID: "gpt-5",
                inputTokens: 9_000,
                outputTokens: 1_000
            ),
            into: &ledger,
            now: now
        )
        // 3 days ago -> 7d only
        AIQuotaAndUsageCore.record(
            event: AIQuotaUsageEvent(
                timestamp: now - (3 * 86_400),
                accountKey: personalKey,
                providerName: "ChatGPT",
                modelID: "gpt-5",
                inputTokens: 1_000,
                outputTokens: 500
            ),
            into: &ledger,
            now: now
        )
        // 2 hours ago -> 5h + 7d (not 1h)
        AIQuotaAndUsageCore.record(
            event: AIQuotaUsageEvent(
                timestamp: now - 7_200,
                accountKey: personalKey,
                providerName: "ChatGPT",
                modelID: "gpt-5",
                inputTokens: 2_000,
                outputTokens: 1_000
            ),
            into: &ledger,
            now: now
        )
        // 15 minutes ago -> 1h + 5h + 7d
        AIQuotaAndUsageCore.record(
            event: AIQuotaUsageEvent(
                timestamp: now - 900,
                accountKey: personalKey,
                providerName: "ChatGPT",
                modelID: "gpt-5",
                inputTokens: 4_000,
                outputTokens: 1_500,
                cachedInputTokens: 500
            ),
            into: &ledger,
            now: now
        )
        // Separate Business workspace event -> must remain isolated
        AIQuotaAndUsageCore.record(
            event: AIQuotaUsageEvent(
                timestamp: now - 300,
                accountKey: businessKey,
                providerName: "ChatGPT",
                modelID: "gpt-5",
                inputTokens: 600,
                outputTokens: 400
            ),
            into: &ledger,
            now: now
        )
        precondition(ledger.events.count == 4, "Event older than 7 days should have been pruned")

        let localSummary = AIQuotaAndUsageCore.summarize(
            accountKey: personalKey,
            displayName: "Personal",
            policy: plusPolicy,
            payload: ledger,
            now: now
        )
        precondition(localSummary.hourlySummary.requestsUsed == 1)
        precondition(localSummary.hourlySummary.totalTokens == 5_500 && localSummary.hourlySummary.cachedInputTokens == 500)
        precondition(!localSummary.hourlySummary.isLiveServerMetric)
        precondition(localSummary.primarySummary.window == .fiveHours && localSummary.primarySummary.requestsUsed == 2)
        precondition(localSummary.primarySummary.totalTokens == 8_500 && !localSummary.primarySummary.isLiveServerMetric)
        precondition(localSummary.weeklySummary.requestsUsed == 3 && localSummary.weeklySummary.totalTokens == 10_000)
        precondition(!localSummary.weeklySummary.isLiveServerMetric)

        if let codexSnap {
            AIQuotaAndUsageCore.recordLiveHeaders(codexSnap, into: &ledger, now: now)
        }
        let overlaidSummary = AIQuotaAndUsageCore.summarize(
            accountKey: personalKey,
            displayName: "Personal",
            policy: plusPolicy,
            payload: ledger,
            now: now
        )
        precondition(overlaidSummary.primarySummary.isLiveServerMetric)
        precondition(abs((overlaidSummary.primarySummary.usedFraction ?? 0) - 0.42) < 0.001)
        precondition(overlaidSummary.primarySummary.totalTokens == 8_500)
        precondition(overlaidSummary.weeklySummary.isLiveServerMetric)
        precondition(abs((overlaidSummary.weeklySummary.usedFraction ?? 0) - 0.18) < 0.001)
        precondition(overlaidSummary.weeklySummary.totalTokens == 10_000)

        let bizSummary = AIQuotaAndUsageCore.summarize(
            accountKey: businessKey,
            displayName: "Business",
            policy: bizPolicy,
            payload: ledger,
            now: now
        )
        precondition(!bizSummary.primarySummary.isLiveServerMetric)
        precondition(bizSummary.primarySummary.requestsUsed == 1 && bizSummary.primarySummary.totalTokens == 1_000)

        // 5. Decoupled primary vs weekly live-header freshness: after 5h primary reset elapses,
        // primary falls back to local accounting while weekly live header remains fresh until 7d expiry.
        let afterPrimaryReset = now + 18_600 // 5h 10m later (past primaryResetAt = now + 3600 and 5h window)
        let decoupledSummary = AIQuotaAndUsageCore.summarize(
            accountKey: personalKey,
            displayName: "Personal",
            policy: plusPolicy,
            payload: ledger,
            now: afterPrimaryReset
        )
        precondition(!decoupledSummary.primarySummary.isLiveServerMetric, "Primary live metric must expire after primaryResetAt")
        precondition(decoupledSummary.weeklySummary.isLiveServerMetric, "Weekly live metric must remain fresh independently after primary reset")
        precondition(abs((decoupledSummary.weeklySummary.usedFraction ?? 0) - 0.18) < 0.001)

        let afterWeeklyExpiry = now + (8 * 86_400)
        let fullyExpiredSummary = AIQuotaAndUsageCore.summarize(
            accountKey: personalKey,
            displayName: "Personal",
            policy: plusPolicy,
            payload: ledger,
            now: afterWeeklyExpiry
        )
        precondition(!fullyExpiredSummary.primarySummary.isLiveServerMetric)
        precondition(!fullyExpiredSummary.weeklySummary.isLiveServerMetric)
        precondition(fullyExpiredSummary.liveHeaderSnapshot == nil)
    }

    static func testOnDeviceAgentV3ToolsPolicy() {
        // 1. Read-only V3 tools (.grepRegex, .getFileOutline, .updateAgentTodo) auto-allow at L1+
        let grepInv = AgentToolInvocation(tool: .grepRegex, arguments: ["pattern": "func\\s+main", "glob": "*.swift"])
        let outlineInv = AgentToolInvocation(tool: .getFileOutline, arguments: ["path": "Sources/App.swift"])
        let todoInv = AgentToolInvocation(tool: .updateAgentTodo, arguments: ["todos": #"[{"id":"1","title":"Check","status":"done"}]"#])
        for level in [AgentPermissionLevel.askEveryAction, .workspaceSafeAuto, .fullAutoGuardrailed] {
            precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: grepInv, level: level) == .allow)
            precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: outlineInv, level: level) == .allow)
            precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: todoInv, level: level) == .allow)
        }

        // 2. .readMultipleFiles blocks sensitive .env inside JSON array at EVERY level
        let secretReadMulti = AgentToolInvocation(
            tool: .readMultipleFiles,
            arguments: ["paths": #"["main.swift", ".env"]"#]
        )
        for level in AgentPermissionLevel.allCases {
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: secretReadMulti, level: level) {
                // Expected
            } else {
                fatalError("Expected .readMultipleFiles containing .env to be denied at every level")
            }
        }
        let safeReadMulti = AgentToolInvocation(
            tool: .readMultipleFiles,
            arguments: ["paths": #"["Sources/A.swift", "Sources/B.swift:1-40"]"#]
        )
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeReadMulti, level: .askEveryAction) == .allow)

        // 3. .applyUnifiedDiff blocks .env at every level, gates safe path at L1, allows at L2
        let secretDiff = AgentToolInvocation(
            tool: .applyUnifiedDiff,
            arguments: ["path": ".env", "diff": "@@ -1,1 +1,1 @@\n-KEY=1\n+KEY=2"]
        )
        for level in AgentPermissionLevel.allCases {
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: secretDiff, level: level) {
                // Expected
            } else {
                fatalError("Expected .applyUnifiedDiff targeting .env to be denied at every level")
            }
        }
        let safeDiff = AgentToolInvocation(
            tool: .applyUnifiedDiff,
            arguments: ["path": "Sources/Demo.swift", "diff": "@@ -1,1 +1,1 @@\n-let a = 1\n+let a = 2"]
        )
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeDiff, level: .askEveryAction) {} else {
            fatalError("Expected .applyUnifiedDiff to require approval at L1")
        }
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeDiff, level: .workspaceSafeAuto) == .allow)

        // 4. .batchReplaceInProject: dry_run == "true" allows at L1; mutating requires approval at L1 and allows at L2
        let dryRunBatch = AgentToolInvocation(
            tool: .batchReplaceInProject,
            arguments: ["search": "oldSymbol", "replacement": "newSymbol", "dry_run": "true"]
        )
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: dryRunBatch, level: .askEveryAction) == .allow)

        let mutatingBatch = AgentToolInvocation(
            tool: .batchReplaceInProject,
            arguments: ["search": "oldSymbol", "replacement": "newSymbol", "dry_run": "false"]
        )
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: mutatingBatch, level: .readOnly) {} else {
            fatalError("Expected mutating .batchReplaceInProject to be denied at L0")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: mutatingBatch, level: .askEveryAction) {} else {
            fatalError("Expected mutating .batchReplaceInProject to require approval at L1")
        }
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: mutatingBatch, level: .workspaceSafeAuto) == .allow)

        // 5. .runHTTPRequest: rejects disallowed port / private IP, allows GET on 127.0.0.1:5500 with policy approval
        let wrongPortHTTP = AgentToolInvocation(
            tool: .runHTTPRequest,
            arguments: ["method": "GET", "url": "http://127.0.0.1:8080/api"]
        )
        let privateIPHTTP = AgentToolInvocation(
            tool: .runHTTPRequest,
            arguments: ["method": "GET", "url": "https://10.0.0.1/internal"]
        )
        for level in AgentPermissionLevel.allCases {
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: wrongPortHTTP,
                level: level,
                allowedLiveServerPort: 5500
            ) {} else {
                fatalError("Expected .runHTTPRequest to disallowed localhost port to be denied")
            }
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: privateIPHTTP,
                level: level,
                allowedLiveServerPort: 5500
            ) {} else {
                fatalError("Expected .runHTTPRequest to private RFC1918 IP to be denied")
            }
        }

        let liveServerGET = AgentToolInvocation(
            tool: .runHTTPRequest,
            arguments: ["method": "GET", "url": "http://127.0.0.1:5500/api"]
        )
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(
            invocation: liveServerGET,
            level: .askEveryAction,
            allowedLiveServerPort: nil
        ) {} else {
            fatalError("Expected .runHTTPRequest to 127.0.0.1:5500 to be denied when allowedLiveServerPort is nil")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(
            invocation: liveServerGET,
            level: .askEveryAction,
            allowedLiveServerPort: 5500
        ) {} else {
            fatalError("Expected .runHTTPRequest GET on Live Server port to require policy approval at L1")
        }
        precondition(
            OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: liveServerGET,
                level: .askEveryAction,
                sessionAllowedTools: [.runHTTPRequest],
                allowedLiveServerPort: 5500
            ) == .allow
        )
        precondition(
            OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: liveServerGET,
                level: .fullAutoGuardrailed,
                allowedLiveServerPort: 5500
            ) == .allow
        )

        // 6. .resolveMergeConflict: mode == "inspect" is read-only; choice == "keep_incoming" requires L1 approval / L2 allow
        let inspectConflict = AgentToolInvocation(
            tool: .resolveMergeConflict,
            arguments: ["path": "Sources/Conflict.swift", "mode": "inspect"]
        )
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: inspectConflict, level: .readOnly) == .allow)
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: inspectConflict, level: .askEveryAction) == .allow)

        let resolveConflict = AgentToolInvocation(
            tool: .resolveMergeConflict,
            arguments: ["path": "Sources/Conflict.swift", "choice": "keep_incoming"]
        )
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: resolveConflict, level: .readOnly) {} else {
            fatalError("Expected mutating .resolveMergeConflict to be denied at L0")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: resolveConflict, level: .askEveryAction) {} else {
            fatalError("Expected mutating .resolveMergeConflict to require approval at L1")
        }
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: resolveConflict, level: .workspaceSafeAuto) == .allow)

        // 7. .runProjectTests policy: .deny at L0, .requireApproval at L1 & L2 (unless session-allowed),
        // .allow at L3, and dangerous commands still .requireApproval at L3.
        let safeProjectTests = AgentToolInvocation(
            tool: .runProjectTests,
            arguments: ["command": "swift test"]
        )
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeProjectTests, level: .readOnly) {} else {
            fatalError("Expected .runProjectTests to be denied at L0")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeProjectTests, level: .askEveryAction) {} else {
            fatalError("Expected .runProjectTests to require approval at L1")
        }
        precondition(
            OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: safeProjectTests,
                level: .askEveryAction,
                sessionAllowedTools: [.runProjectTests]
            ) == .allow
        )
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeProjectTests, level: .workspaceSafeAuto) {} else {
            fatalError("Expected .runProjectTests to require approval at L2 unless session-allowed")
        }
        precondition(
            OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: safeProjectTests,
                level: .workspaceSafeAuto,
                sessionAllowedTools: [.runProjectTests]
            ) == .allow
        )
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeProjectTests, level: .fullAutoGuardrailed) == .allow)

        let dangerousProjectTests = AgentToolInvocation(
            tool: .runProjectTests,
            arguments: ["command": "rm -rf /tmp/something && swift test"]
        )
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: dangerousProjectTests, level: .readOnly) {} else {
            fatalError("Expected dangerous .runProjectTests to be denied at L0")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(
            invocation: dangerousProjectTests,
            level: .fullAutoGuardrailed,
            sessionAllowedTools: [.runProjectTests]
        ) {} else {
            fatalError("Expected dangerous .runProjectTests to require approval even at L3")
        }

        // 8. Comma-separated glob SecretGuard & traversal bypass rejected at EVERY permission level
        let validCommaGrep = AgentToolInvocation(
            tool: .grepRegex,
            arguments: ["pattern": "func", "glob": "*.swift, *.ts"]
        )
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: validCommaGrep, level: .askEveryAction) == .allow)

        let bypassGlobs = ["*.swift, .env", "*.swift, ../*.txt"]
        for badGlob in bypassGlobs {
            let badGrep = AgentToolInvocation(
                tool: .grepRegex,
                arguments: ["pattern": "SECRET", "glob": badGlob]
            )
            let badBatch = AgentToolInvocation(
                tool: .batchReplaceInProject,
                arguments: ["search": "old", "replacement": "new", "glob": badGlob, "dry_run": "true"]
            )
            for level in AgentPermissionLevel.allCases {
                if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: badGrep, level: level) {} else {
                    fatalError("Expected grep_regex with glob '\(badGlob)' to be denied at level \(level)")
                }
                if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: badBatch, level: level) {} else {
                    fatalError("Expected batch_replace_in_project with glob '\(badGlob)' to be denied at level \(level)")
                }
            }
        }

        // 9. Reserved RFC IPv4 ranges (192.88.99.0/24, 198.51.100.0/24, 203.0.113.0/24) blocked by SSRF guard
        for reservedIP in ["192.88.99.1", "198.51.100.1", "203.0.113.1"] {
            precondition(!OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(reservedIP)/docs"))
        }

        // 10. .resolveMergeConflict preserves JSON file body when path attribute is provided
        let mergeJSONRaw = """
        <agent_tool name="resolve_merge_conflict" path="package.json">
        {"name": "demo", "path": "hijacked.json"}
        </agent_tool>
        """
        let mergeParsed = OnDeviceAgentToolParser.extract(from: mergeJSONRaw)
        precondition(mergeParsed.invocations.count == 1)
        precondition(mergeParsed.invocations[0].tool == .resolveMergeConflict)
        precondition(mergeParsed.invocations[0].arguments["path"] == "package.json")
        precondition(mergeParsed.invocations[0].rawBody.contains("\"name\": \"demo\""))
    }
}
