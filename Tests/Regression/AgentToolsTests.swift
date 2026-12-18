import Foundation

extension CoreRegressionTests {
    static func testV917AIAgentSuperchargeRegressions() {
        // 1. Structured Multi-Turn Protocol Serialization across all 4 provider families
        let sampleCall = AgentNativeToolCall(
            id: "call_abc123",
            name: "read_file",
            argumentsJSON: #"{"path":"Sources/App.swift","start_line":1}"#,
            thoughtSignature: "gem_sig_xyz"
        )
        let sampleResult = AgentToolResultPayload(
            callID: "call_abc123",
            toolName: "read_file",
            output: "1: struct App {}",
            isError: false
        )
        let sampleErrorResult = AgentToolResultPayload(
            callID: "call_err1",
            toolName: "patch_file",
            output: "Patch rejected",
            isError: true
        )
        let sampleReasoning = AgentReasoningBlock(
            text: "Inspect App.swift before editing.",
            signature: "anth_sig_999",
            providerTag: "anthropic"
        )
        let structuredTurns: [AgentStructuredProtocolTurn] = [
            AgentStructuredProtocolTurn(role: "user", text: "Fix the bug in App.swift"),
            AgentStructuredProtocolTurn(
                role: "assistant",
                text: "Checking App.swift",
                toolCalls: [sampleCall],
                reasoningBlocks: [sampleReasoning]
            ),
            AgentStructuredProtocolTurn(
                role: "user",
                text: "",
                toolResults: [sampleResult, sampleErrorResult]
            )
        ]

        // 1a. OpenAI Chat Completions
        let openAIMsgs = AgentStructuredMessageSerializer.buildOpenAIChatMessages(
            system: "Static sys prompt",
            turns: structuredTurns,
            includeSystem: true
        )
        precondition(openAIMsgs.count == 5) // system, user, assistant(tool_calls), tool1, tool2
        precondition((openAIMsgs[0]["role"] as? String) == "system")
        precondition((openAIMsgs[2]["role"] as? String) == "assistant")
        let oaiToolCalls = openAIMsgs[2]["tool_calls"] as? [[String: Any]]
        precondition(oaiToolCalls?.count == 1 && (oaiToolCalls?[0]["id"] as? String) == "call_abc123")
        precondition((openAIMsgs[3]["role"] as? String) == "tool" && (openAIMsgs[3]["tool_call_id"] as? String) == "call_abc123")
        precondition((openAIMsgs[4]["role"] as? String) == "tool" && (openAIMsgs[4]["tool_call_id"] as? String) == "call_err1")

        // 1b. OpenAI Responses API
        let responsesInput = AgentStructuredMessageSerializer.buildOpenAIResponsesInput(turns: structuredTurns)
        precondition(responsesInput.contains { ($0["type"] as? String) == "function_call" && ($0["call_id"] as? String) == "call_abc123" })
        precondition(responsesInput.contains { ($0["type"] as? String) == "function_call_output" && ($0["call_id"] as? String) == "call_abc123" })

        // 1c. Anthropic Messages + Thinking Signature + 3-Breakpoint Prompt Caching
        let anthropicTools = AgentStructuredMessageSerializer.applyAnthropicToolCacheBreakpoint(
            AgentToolSchemaBuilder.anthropicTools(for: [.listFiles, .readFile]),
            enabled: true
        )
        let lastToolCache = anthropicTools.last?["cache_control"] as? [String: String]
        precondition(lastToolCache?["type"] == "ephemeral", "Anthropic Breakpoint #2 must mark last tool")

        let anthropicMsgs = AgentStructuredMessageSerializer.buildAnthropicMessages(
            turns: structuredTurns,
            enablePromptCaching: true
        )
        precondition(anthropicMsgs.count == 3)
        let assistantBlocks = anthropicMsgs[1]["content"] as? [[String: Any]]
        precondition(assistantBlocks?.count == 3) // thinking, text, tool_use
        precondition((assistantBlocks?[0]["type"] as? String) == "thinking" && (assistantBlocks?[0]["signature"] as? String) == "anth_sig_999")
        precondition((assistantBlocks?[2]["type"] as? String) == "tool_use" && (assistantBlocks?[2]["id"] as? String) == "call_abc123")
        let bp3Cache = assistantBlocks?[2]["cache_control"] as? [String: String]
        precondition(bp3Cache?["type"] == "ephemeral", "Anthropic Breakpoint #3 must mark last stable turn before newest turn")
        let userToolResultBlocks = anthropicMsgs[2]["content"] as? [[String: Any]]
        precondition(userToolResultBlocks?.count == 2)
        precondition((userToolResultBlocks?[0]["tool_use_id"] as? String) == "call_abc123")
        precondition((userToolResultBlocks?[1]["is_error"] as? Bool) == true)

        // 1d. Gemini thoughtSignature + functionCall.id + functionResponse.id round-trip
        let geminiContents = AgentStructuredMessageSerializer.buildGeminiContents(turns: structuredTurns)
        precondition(geminiContents.count == 3)
        let modelParts = geminiContents[1]["parts"] as? [[String: Any]]
        precondition((modelParts?[0]["thought"] as? Bool) == true && (modelParts?[0]["thoughtSignature"] as? String) == "anth_sig_999")
        let fcPart = modelParts?.first { $0["functionCall"] != nil }
        precondition((fcPart?["thoughtSignature"] as? String) == "gem_sig_xyz")
        let fcInner = fcPart?["functionCall"] as? [String: Any]
        precondition((fcInner?["id"] as? String) == "call_abc123")
        let frParts = geminiContents[2]["parts"] as? [[String: Any]]
        let frInner = frParts?.first?["functionResponse"] as? [String: Any]
        precondition((frInner?["id"] as? String) == "call_abc123")

        // 2. Typed Tool Call Parsing: valid, safe alias, unknown with fuzzy suggestions, invalid JSON
        let aliasCall = AgentNativeToolCall(id: "c1", name: "read", argumentsJSON: #"{"path":"README.md"}"#)
        if case .valid(let inv) = aliasCall.toParsedInvocation() {
            precondition(inv.tool == .readFile && inv.arguments["path"] == "README.md")
        } else {
            fatalError("Expected 'read' alias to resolve to .readFile")
        }
        let typoCall = AgentNativeToolCall(id: "c2", name: "read_flie", argumentsJSON: #"{"path":"a.swift"}"#)
        if case .unknownTool(let rawName, let suggestions) = typoCall.toParsedInvocation(allowedToolNames: ["read_file", "write_file", "list_files"]) {
            precondition(rawName == "read_flie" && suggestions.first == "read_file")
        } else {
            fatalError("Expected unknownTool with 'read_file' suggestion")
        }
        let brokenJSONCall = AgentNativeToolCall(id: "c3", name: "patch_file", argumentsJSON: #"{"path":"a.swift", broken}"#)
        if case .invalidJSON(let name, _) = brokenJSONCall.toParsedInvocation() {
            precondition(name == "patch_file")
        } else {
            fatalError("Expected invalidJSON error for malformed JSON args")
        }

        // 3. AgentToolOutputClipper: tail-preserving 25/75 for tests/builds vs head-biased 65/35 for code reads
        let noisyPrefix = String(repeating: "compiling module...\n", count: 400)
        let fatalTail = "Sources/Main.swift:88:12: error: cannot find 'missingVar' in scope\nBUILD FAILED"
        let testOut = noisyPrefix + fatalTail
        let clippedTest = AgentToolOutputClipper.clip(testOut, tool: .runTests, maxChars: 1200)
        precondition(clippedTest.contains("cannot find 'missingVar' in scope"))
        precondition(clippedTest.contains("BUILD FAILED"))
        precondition(clippedTest.contains("[... omitted"))

        let codeHead = "HEADER_ANCHOR_LINE_1\n" + String(repeating: "let x = 1\n", count: 500) + "FOOTER_TAIL"
        let clippedRead = AgentToolOutputClipper.clip(codeHead, tool: .readFile, maxChars: 1200)
        precondition(clippedRead.contains("HEADER_ANCHOR_LINE_1"))
        precondition(clippedRead.contains("FOOTER_TAIL"))

        // 4. Dynamic Turn Context Envelope
        let env = AgentPromptPartitioner.buildDynamicContextEnvelope(
            activeFilePath: "Sources/Main.swift",
            activeFileContent: "print(123)",
            resolvedSkills: "Skill /review: audit carefully",
            resolvedMentions: "=== @README.md ===\nDocs",
            repoMap: "Sources/Main.swift: func main",
            semanticHits: "### Sources/Main.swift\nprint(123)",
            diagnostics: "Main.swift:1:1 warning",
            consoleOutput: "OK"
        )
        precondition(env.contains("<workspace_context>") && env.contains("Active Slash Skills:") && env.contains("Workspace Repo Map:"))

        // 5. Mid-Loop Context Governor (65% old tool-output pruning & 85% paired compaction)
        let bulkyOutput = "Line 1 header\n" + String(repeating: "x", count: 4000)
        var longTurns: [AgentStructuredProtocolTurn] = [
            AgentStructuredProtocolTurn(role: "user", text: "Refactor engine")
        ]
        for i in 1...5 {
            let cid = "call_\(i)"
            longTurns.append(AgentStructuredProtocolTurn(
                role: "assistant",
                text: "Reading file \(i)",
                toolCalls: [AgentNativeToolCall(id: cid, name: "read_file", argumentsJSON: #"{"path":"f\#(i).swift"}"#)]
            ))
            longTurns.append(AgentStructuredProtocolTurn(
                role: "user",
                text: "",
                toolResults: [AgentToolResultPayload(callID: cid, toolName: "read_file", output: bulkyOutput, isError: false)]
            ))
        }
        let stage1 = AgentLoopContextGovernor.evaluateAndOptimize(
            systemPrompt: "sys",
            turns: longTurns,
            modelID: "custom",
            explicitWindowTokens: 7000,
            forceCompact: false
        )
        precondition(stage1.didPruneToolOutputs, "Stage 1 should stub bulky earlier tool outputs")
        precondition(stage1.turns[2].toolResults.first?.callID == "call_1", "Pruning must keep callID intact")
        precondition(stage1.turns[2].toolResults.first?.output.contains("[Pruned earlier read_file output") == true)
        precondition(stage1.turns.last?.toolResults.first?.output == bulkyOutput, "Recent tool output must remain unpruned")

        let stage2 = AgentLoopContextGovernor.evaluateAndOptimize(
            systemPrompt: "sys",
            turns: longTurns,
            modelID: "custom",
            explicitWindowTokens: 2000,
            forceCompact: true
        )
        precondition(stage2.didCompactHistory, "Stage 2 forced compaction must compact older turns")
        // Verify invariant: no turn in compacted history starts with an orphan tool_result!
        precondition(stage2.turns.first?.toolResults.isEmpty == true, "Compacted history must never begin with orphan tool_result")
        for idx in stage2.turns.indices where !stage2.turns[idx].toolResults.isEmpty {
            precondition(idx > 0 && stage2.turns[idx - 1].role == "assistant" && !stage2.turns[idx - 1].toolCalls.isEmpty,
                         "Every tool_result turn must immediately follow an assistant tool_calls turn")
        }

        let shifted = AgentLoopContextGovernor.evaluateAndOptimize(
            systemPrompt: "sys", turns: longTurns + [AgentStructuredProtocolTurn(role: "user", text: "continue")],
            modelID: "custom", explicitWindowTokens: 2000, forceCompact: true
        )
        precondition(shifted.didCompactHistory)
        for idx in shifted.turns.indices where !shifted.turns[idx].toolResults.isEmpty {
            precondition(idx > 0 && shifted.turns[idx-1].toolCalls.map(\.id) == shifted.turns[idx].toolResults.map(\.callID))
        }

        // 6. Retry Policy, Doom-Loop Detector, File Version Tracker, Run Checkpoint
        precondition(AgentRetryPolicy.isRetryable(statusCode: 429, errorMessage: "rate limit"))
        precondition(AgentRetryPolicy.isRetryable(statusCode: 529, errorMessage: "overloaded"))
        precondition(!AgentRetryPolicy.isRetryable(statusCode: 401, errorMessage: "invalid api key"))
        precondition(AgentRetryPolicy.isContextLengthError(statusCode: 400, errorMessage: "This model's maximum context length is 128000 tokens"))
        precondition(!AgentRetryPolicy.isContextLengthError(statusCode: 500, errorMessage: "context length"))
        precondition(AgentRetryPolicy.parseRetryAfterSeconds(from: "HTTP 429 retry-after: 3.5") == 3.5)
        precondition(AgentRetryPolicy.retryDelaySeconds(attempt: 2, retryAfterText: nil, jitterSeed: 0.25) == 2.25)

        var doom = AgentDoomLoopDetector()
        precondition(doom.recordToolOutcome(tool: .patchFile, canonicalKey: "patch#1", succeeded: false) == .ok)
        if case .nudge = doom.recordToolOutcome(tool: .patchFile, canonicalKey: "patch#1", succeeded: false) {} else {
            fatalError("Expected nudge on 2nd identical failing call")
        }
        if case .stop = doom.recordToolOutcome(tool: .patchFile, canonicalKey: "patch#1", succeeded: false) {} else {
            fatalError("Expected stop on 3rd identical failing call")
        }
        precondition(doom.recordToolOutcome(tool: .readFile, canonicalKey: "read#a", succeeded: true) == .ok)
        precondition(doom.recordToolOutcome(tool: .readFile, canonicalKey: "read#a", succeeded: true) == .ok)
        if case .nudge = doom.recordToolOutcome(tool: .readFile, canonicalKey: "read#a", succeeded: true) {} else {
            fatalError("Expected nudge on 3rd identical read without edit")
        }
        precondition(doom.recordToolOutcome(tool: .writeFile, canonicalKey: "write#a", succeeded: true) == .ok)
        precondition(doom.recordToolOutcome(tool: .readFile, canonicalKey: "read#a", succeeded: true) == .ok)

        var tracker = AgentFileVersionTracker()
        tracker.recordRead(path: "Sources/A.swift", content: "let a = 1\n")
        precondition(tracker.staleWarningBeforeEdit(path: "Sources/A.swift", currentContent: "let a = 1\n") == nil)
        precondition(tracker.staleWarningBeforeEdit(path: "Sources/A.swift", currentContent: "let a = 2\nlet b = 3\n")?.contains("changed on disk") == true)

        let cp = AgentRunCheckpointSummary(
            originalGoal: "Implement OAuth refresh",
            mode: .agent,
            turnsCompleted: 12,
            toolCallsCompleted: 18,
            modifiedFiles: ["Sources/Auth.swift"],
            remainingTodos: ["Add unit tests"],
            lastNarrativeExcerpt: "Updated Auth.swift"
        )
        let contPrompt = cp.buildContinuationPrompt(extraTurns: 8)
        precondition(contPrompt.contains("+8 turns") && contPrompt.contains("Sources/Auth.swift") && contPrompt.contains("Add unit tests"))

        // 7. Patch Engine Nearest-Match Diagnostics & Wide Unified Diff Alignment & Deduplicated Schema Selection
        let patchSource = """
        func greet(name: String) -> String {
            let clean = name.trimmingCharacters(in: .whitespaces)
            return "Hello, \\(clean)!"
        }
        """
        let badHunk = AgentFilePatchEngine.SearchReplaceHunk(
            search: "func greet(name: String) -> String {\n    let clean = name.lowercased()\n    return \"Bye, \\(clean)!\"\n}",
            replace: "func greet(name: String) -> String { return name }"
        )
        if case .failed(let reason) = AgentFilePatchEngine.apply(hunks: [badHunk], to: patchSource) {
            precondition(reason.contains("Closest match at lines"), "Failed SEARCH/REPLACE should report closest match snippet: \(reason)")
        } else {
            fatalError("Expected badHunk to fail with nearest-match diagnostic")
        }

        // Unified diff drifted by 95 lines (beyond old ±25 radius!)
        var bigFileLines: [String] = []
        for i in 1...120 {
            bigFileLines.append("let filler_\(i) = \(i)")
        }
        bigFileLines.append("func targetAnchor() -> Int {")
        bigFileLines.append("    return 41")
        bigFileLines.append("}")
        let driftedDiff = """
        @@ -25,3 +25,3 @@
         func targetAnchor() -> Int {
        -    return 41
        +    return 42
         }
        """
        let wideApply = AgentToolkitV3Core.applyUnifiedDiff(original: bigFileLines.joined(separator: "\n") + "\n", diffText: driftedDiff)
        precondition(wideApply.failedHunks == 0 && wideApply.appliedHunks == 1 && wideApply.updatedContent.contains("return 42"))

        let allBuiltIns = AgentToolKind.allCases.filter { $0 != .mcpTool }.map(\.rawValue)
        let dedupAgentTools = AgentToolkitV3Core.selectDynamicToolNames(
            modeRaw: "agent",
            allToolNames: allBuiltIns,
            sshConnected: true,
            isTheosProject: false,
            hasSQLFiles: false,
            liveServerRunning: false,
            hasMergeConflicts: false,
            compactDeduplicated: true
        )
        precondition(dedupAgentTools.contains("search_code") && !dedupAgentTools.contains("grep_regex"))
        precondition(dedupAgentTools.contains("git_log") && !dedupAgentTools.contains("git_log_and_branch"))
        precondition(dedupAgentTools.contains("run_tests") && !dedupAgentTools.contains("run_project_tests"))
        precondition(dedupAgentTools.contains("delegate_explore") && dedupAgentTools.contains("save_project_memory"))

        // 8. Semantic Index Incremental Upsert/Remove, Brace-Depth Call-Graph Fix & Repo Map
        let semIndex = CodebaseSemanticIndex()
        let scopeTestFile = """
        func helperCalc() -> Int {
            return 1
        }
        func firstCaller() {
            _ = helperCalc()
        }
        let topLevelResult = helperCalc()
        """
        semIndex.index(files: [("Sources/Scope.swift", scopeTestFile)])
        let callersBefore = semIndex.callers(of: "helperCalc")
        precondition(callersBefore.contains("Sources/Scope.swift (firstCaller)"))
        precondition(callersBefore.contains("Sources/Scope.swift"), "Top-level call after closing '}' must NOT be attributed to firstCaller")

        semIndex.upsertDocument(path: "Sources/Added.swift", content: "func secondCaller() { _ = helperCalc() }\n")
        precondition(semIndex.indexedFileCount == 2)
        precondition(semIndex.callers(of: "helperCalc").contains("Sources/Added.swift (secondCaller)"))
        let repoMap = semIndex.generateRepoMap(maxChars: 1000, focusPaths: ["Sources/Scope.swift"])
        precondition(repoMap.contains("Sources/Scope.swift:") && repoMap.contains("helperCalc"))
        semIndex.removeDocument(path: "Sources/Added.swift")
        precondition(semIndex.indexedFileCount == 1)
        precondition(!semIndex.callers(of: "helperCalc").contains("Sources/Added.swift (secondCaller)"))

        // 9. New Tool Policies (`delegate_explore`, `save_project_memory`) & 32-turn Sync Range
        let validExplore = AgentToolInvocation(tool: .delegateExplore, arguments: ["question": "Where is auth handled?"])
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: validExplore, level: .readOnly) == .allow)
        let secretExplore = AgentToolInvocation(tool: .delegateExplore, arguments: ["question": "Check env", "focus_files": ".env"])
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: secretExplore, level: .fullAutoGuardrailed) {} else {
            fatalError("delegate_explore must block sensitive focus_files")
        }

        let validMemory = AgentToolInvocation(tool: .saveProjectMemory, arguments: ["note": "Use Runestone for syntax editing"])
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: validMemory, level: .readOnly) {} else {
            fatalError("save_project_memory must be denied at L0")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: validMemory, level: .askEveryAction) {} else {
            fatalError("save_project_memory must require approval at L1")
        }
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: validMemory, level: .workspaceSafeAuto) == .allow)
        let secretMemory = AgentToolInvocation(tool: .saveProjectMemory, arguments: ["note": "api_key = sk-ant-api03-1234567890abcdef1234567890abcdef"])
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: secretMemory, level: .fullAutoGuardrailed) {} else {
            fatalError("save_project_memory must block secrets at every level")
        }

        precondition(CrossDeviceSyncCore.isValidTypedSyncValue("32", forKey: "3012.onDeviceAgent.maxSteps"))
        precondition(!CrossDeviceSyncCore.isValidTypedSyncValue("33", forKey: "3012.onDeviceAgent.maxSteps"))
    }
}
