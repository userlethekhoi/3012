import Foundation

extension CoreRegressionTests {
    static func testCodeSnapV8Core() {
        // 1. Mixed tabs & spaces dedent must NOT over-consume a leading tab when remaining < 4
        let mixedDedented = CodeSnapCore.dedent([
            "  func a() {",
            "\treturn 1",
            " \treturn 2",
            "",
            "  }"
        ])
        precondition(mixedDedented == [
            "func a() {",
            "  return 1",
            "   return 2",
            "",
            "}"
        ])
        let multiTabDedented = CodeSnapCore.dedent([
            "      let x = 1",
            "\t\tlet y = 2"
        ])
        precondition(multiTabDedented == ["let x = 1", "  let y = 2"])

        // 2. Mid-line multi-line selection recovers line-0 leading indentation for accurate alignment
        let midLineSource = """
        struct Box {
            func compute() -> Int {
                let a = 1
                return a + 1
            }
        }
        """
        let midNeedle = "func compute() -> Int {\n        let a = 1\n        return a + 1\n    }"
        let midRange = (midLineSource as NSString).range(of: midNeedle)
        precondition(midRange.location != NSNotFound)
        let midDedented = CodeSnapCore.extractExcerpt(from: midLineSource, selectedRange: midRange, autoDedent: true)
        precondition(midDedented.fromSelection)
        precondition(midDedented.startLineNumber == 2 && midDedented.endLineNumber == 5)
        precondition(midDedented.lines == [
            "func compute() -> Int {",
            "    let a = 1",
            "    return a + 1",
            "}"
        ])
        let midPreserved = CodeSnapCore.extractExcerpt(from: midLineSource, selectedRange: midRange, autoDedent: false)
        precondition(midPreserved.lines == [
            "    func compute() -> Int {",
            "        let a = 1",
            "        return a + 1",
            "    }"
        ])

        // 3. Highlight line range parser handles reversed ranges, commas, semicolons, L-prefix, and bounds
        let parsedHighlights = CodeSnapCore.parseHighlightLines("5-7, 10, 14-12", validRange: 1...15)
        precondition(parsedHighlights == Set([5, 6, 7, 10, 12, 13, 14]))
        let clampedHighlights = CodeSnapCore.parseHighlightLines("L2..3; 20-25; 0; -4; invalid", validRange: 1...10)
        precondition(clampedHighlights == Set([2, 3]))

        // 4. Diff line kind detection avoids false positives on headers and operators
        precondition(CodeSnapCore.detectDiffLineKind("+ added") == .added)
        precondition(CodeSnapCore.detectDiffLineKind("- removed") == .removed)
        precondition(CodeSnapCore.detectDiffLineKind("+++ header") == .none)
        precondition(CodeSnapCore.detectDiffLineKind("--- header") == .none)
        precondition(CodeSnapCore.detectDiffLineKind("x++") == .none)
        precondition(CodeSnapCore.detectDiffLineKind("a -> b") == .none)
        precondition(CodeSnapCore.detectDiffLineKind("++count") == .none)
        precondition(CodeSnapCore.detectDiffLineKind("--count") == .none)
        precondition(CodeSnapCore.detectDiffLineKind("-> Void") == .none)
        precondition(CodeSnapCore.detectDiffLineKind("") == .none)

        // 5. Enclosing function block extraction for Swift (brace-delimited + attribute) and Python (indent-delimited + decorator)
        let swiftFuncSource = """
        import Foundation

        struct Calculator {
            @inline(__always)
            public func add(_ a: Int, _ b: Int) -> Int {
                let sum = a + b
                return sum
            }

            func multiply(_ a: Int, _ b: Int) -> Int {
                return a * b
            }
        }
        """
        let swiftBlock = CodeSnapCore.extractFunctionBlock(from: swiftFuncSource, aroundLine: 6)
        precondition(swiftBlock == 4...8)

        let pythonFuncSource = """
        import math

        @staticmethod
        def compute_area(radius):
            # area formula
            value = math.pi * radius * radius
            return value

        def next_fn():
            return 0
        """
        let pythonBlock = CodeSnapCore.extractFunctionBlock(from: pythonFuncSource, aroundLine: 6)
        precondition(pythonBlock == 3...7)

        // 6. Canvas metrics preserve exact 16:9 and 1:1 aspect ratios even when scaled to max bounds, and keep watermark below card
        let landscapeMetrics = CodeSnapCore.computeCanvasMetrics(
            cardWidth: 900.0,
            cardHeight: 1800.0,
            padding: 60.0,
            watermarkHeight: 24.0,
            watermarkGap: 10.0,
            aspectRatio: .landscape16x9,
            maxCanvasWidth: 1600.0,
            maxCanvasHeight: 1000.0
        )
        precondition(landscapeMetrics.canvasWidth <= 1600.0 && landscapeMetrics.canvasHeight <= 1000.0)
        precondition(landscapeMetrics.scaleFactor > 0.0 && landscapeMetrics.scaleFactor < 1.0)
        precondition(abs((landscapeMetrics.canvasWidth / landscapeMetrics.canvasHeight) - (16.0 / 9.0)) < 0.001)
        precondition(landscapeMetrics.watermarkY > landscapeMetrics.cardOriginY + 1800.0)
        precondition(landscapeMetrics.watermarkY + 24.0 <= landscapeMetrics.logicalCanvasHeight)

        let squareMetrics = CodeSnapCore.computeCanvasMetrics(
            cardWidth: 1200.0,
            cardHeight: 2400.0,
            padding: 80.0,
            watermarkHeight: 20.0,
            watermarkGap: 8.0,
            aspectRatio: .square1x1,
            maxCanvasWidth: 1600.0,
            maxCanvasHeight: 1200.0
        )
        precondition(squareMetrics.canvasWidth <= 1600.0 && squareMetrics.canvasHeight <= 1200.0)
        precondition(squareMetrics.scaleFactor > 0.0 && squareMetrics.scaleFactor < 1.0)
        precondition(abs((squareMetrics.canvasWidth / squareMetrics.canvasHeight) - 1.0) < 0.001)
        precondition(squareMetrics.watermarkY > squareMetrics.cardOriginY + 2400.0)
        precondition(squareMetrics.watermarkY + 20.0 <= squareMetrics.logicalCanvasHeight)
    }

    static func testLocalAIAuthCore() throws {
        // 1. Official RFC 7636 Appendix B PKCE S256 test vector + NIST SHA-256 vector
        let pkceVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let expectedChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        let digest = LocalAuthSHA256.hash(Data(pkceVerifier.utf8))
        precondition(digest.count == 32)
        precondition(LocalAuthBase64URL.encode(digest) == expectedChallenge)
        precondition(PKCEPair.challenge(forVerifier: pkceVerifier) == expectedChallenge)
        precondition(LocalAuthBase64URL.decode(expectedChallenge) == digest)
        precondition(LocalAuthSHA256.hexDigest(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        precondition(LocalAuthBase64URL.constantTimeEqual("secret_state_1", "secret_state_1"))
        precondition(!LocalAuthBase64URL.constantTimeEqual("secret_state_1", "secret_state_2"))
        precondition(!LocalAuthBase64URL.constantTimeEqual("secret_state_1", "secret_state_12"))
        let generatedPKCE = PKCEPair.generate()
        precondition(!generatedPKCE.verifier.isEmpty && !generatedPKCE.state.isEmpty)
        precondition(PKCEPair.challenge(forVerifier: generatedPKCE.verifier) == generatedPKCE.challenge)

        // 2. OAuth callback parsing: valid match, state mismatch, provider error=access_denied, scheme mismatch
        let okCallbackURL = URL(string: "http://127.0.0.1:1455/auth/callback?code=auth_code_123&state=state_xyz")!
        let parsedCallback = try LocalOAuthEndpoints.parseOAuthCallback(
            url: okCallbackURL,
            expectedScheme: "http",
            expectedState: "state_xyz",
            expectedHost: "localhost",
            expectedPath: "/auth/callback"
        )
        precondition(parsedCallback.code == "auth_code_123" && parsedCallback.state == "state_xyz")

        let customSchemeURL = URL(string: "app3012auth://openrouter-callback?code=or_code_99&state=or_state")!
        let customCallback = try LocalOAuthEndpoints.parseOAuthCallback(
            url: customSchemeURL,
            expectedScheme: LocalOAuthEndpoints.customURLScheme,
            expectedState: "or_state",
            expectedHost: LocalOAuthEndpoints.openRouterCallbackHost
        )
        precondition(customCallback.code == "or_code_99" && customCallback.state == "or_state")

        let mismatchedStateURL = URL(string: "http://127.0.0.1:1455/auth/callback?code=auth_code_123&state=tampered_state")!
        do {
            _ = try LocalOAuthEndpoints.parseOAuthCallback(
                url: mismatchedStateURL,
                expectedScheme: "http",
                expectedState: "state_xyz",
                expectedHost: "localhost",
                expectedPath: "/auth/callback"
            )
            fatalError("Expected stateMismatch error")
        } catch let err as LocalOAuthError {
            precondition(err == .stateMismatch)
        }

        let deniedURL = URL(string: "http://127.0.0.1:1455/auth/callback?error=access_denied&error_description=User%20cancelled&state=state_xyz")!
        do {
            _ = try LocalOAuthEndpoints.parseOAuthCallback(
                url: deniedURL,
                expectedScheme: "http",
                expectedState: "state_xyz"
            )
            fatalError("Expected providerError for access_denied")
        } catch let err as LocalOAuthError {
            precondition(err == .providerError(code: "access_denied", description: "User cancelled"))
        }

        let wrongSchemeURL = URL(string: "https://127.0.0.1:1455/auth/callback?code=auth_code_123&state=state_xyz")!
        expectFailure {
            _ = try LocalOAuthEndpoints.parseOAuthCallback(
                url: wrongSchemeURL,
                expectedScheme: "http",
                expectedState: "state_xyz"
            )
        }

        // 3. JWT claims decoding with Personal + Business organizations
        let jwtHeaderData = Data(#"{"alg":"none","typ":"JWT"}"#.utf8)
        let personalOrg: [String: Any] = [
            "id": "acct_personal_001",
            "title": "Personal",
            "is_personal": true,
            "plan_type": "plus",
            "structure": "personal"
        ]
        let businessOrg: [String: Any] = [
            "id": "acct_business_001",
            "title": "Acme Corp",
            "is_personal": false,
            "plan_type": "team",
            "structure": "workspace"
        ]
        let authClaim: [String: Any] = [
            "chatgpt_plan_type": "team",
            "chatgpt_account_id": "acct_business_001",
            "chatgpt_user_id": "user-42",
            "organizations": [personalOrg, businessOrg]
        ]
        let jwtPayloadObject: [String: Any] = [
            "sub": "user-42",
            "email": "dev@example.com",
            "name": "Dev User",
            "exp": 1_900_000_000,
            "https://api.openai.com/auth": authClaim
        ]
        let jwtPayloadData = try JSONSerialization.data(withJSONObject: jwtPayloadObject)
        let syntheticJWT = "\(LocalAuthBase64URL.encode(jwtHeaderData)).\(LocalAuthBase64URL.encode(jwtPayloadData))."
        guard let claims = LocalJWTClaims.decodeJWT(syntheticJWT) else {
            fatalError("Failed to decode valid synthetic JWT")
        }
        precondition(claims.email == "dev@example.com")
        precondition(claims.chatGPTPlanType == "team")
        precondition(claims.chatGPTAccountID == "acct_business_001")
        precondition(claims.organizations.count == 2)
        precondition(claims.organizations.first(where: { $0.id == "acct_personal_001" })?.classification == .personal)
        precondition(claims.organizations.first(where: { $0.id == "acct_business_001" })?.classification == .business)
        precondition(LocalJWTClaims.decodeJWT("not-a-valid-jwt") == nil)

        // 4. WorkspaceIsolationGuard.validateChatGPTOutbound strict Personal <-> Business isolation
        let personalWS = LocalChatGPTWorkspace(
            id: "acct_personal_001",
            name: "Personal",
            planType: "plus",
            classification: .personal
        )
        let businessWS = LocalChatGPTWorkspace(
            id: "acct_business_001",
            name: "Acme Corp",
            planType: "business",
            classification: .business
        )
        let deactivatedWS = LocalChatGPTWorkspace(
            id: "acct_deactivated_999",
            name: "Archived Team",
            planType: "team",
            classification: .business,
            isDeactivated: true
        )
        let knownWorkspaces = [personalWS, businessWS, deactivatedWS]

        let validatedBusinessID = try WorkspaceIsolationGuard.validateChatGPTOutbound(
            boundWorkspaceID: businessWS.id,
            activeWorkspaceID: businessWS.id,
            knownWorkspaces: knownWorkspaces
        )
        precondition(validatedBusinessID == businessWS.id)

        do {
            _ = try WorkspaceIsolationGuard.validateChatGPTOutbound(
                boundWorkspaceID: businessWS.id,
                activeWorkspaceID: personalWS.id,
                knownWorkspaces: knownWorkspaces
            )
            fatalError("Expected WorkspaceIsolationError.mismatch for Personal vs Business")
        } catch let err as WorkspaceIsolationError {
            precondition(err == .mismatch(expected: businessWS.id, actual: personalWS.id))
        }

        do {
            _ = try WorkspaceIsolationGuard.validateChatGPTOutbound(
                boundWorkspaceID: nil,
                activeWorkspaceID: personalWS.id,
                knownWorkspaces: knownWorkspaces
            )
            fatalError("Expected WorkspaceIsolationError.workspaceSelectionRequired when boundWorkspaceID is nil")
        } catch let err as WorkspaceIsolationError {
            precondition(err == .workspaceSelectionRequired(availableCount: knownWorkspaces.count))
        }

        do {
            _ = try WorkspaceIsolationGuard.validateChatGPTOutbound(
                boundWorkspaceID: deactivatedWS.id,
                activeWorkspaceID: deactivatedWS.id,
                knownWorkspaces: knownWorkspaces
            )
            fatalError("Expected WorkspaceIsolationError.deactivatedWorkspace")
        } catch let err as WorkspaceIsolationError {
            if case .deactivatedWorkspace = err {} else {
                fatalError("Unexpected WorkspaceIsolationError: \(err)")
            }
        }

        // 5. WorkspaceIsolationGuard.requiresFreshChatThread across Personal <-> Business transitions
        precondition(WorkspaceIsolationGuard.requiresFreshChatThread(
            previousWorkspaceID: personalWS.id,
            nextWorkspaceID: businessWS.id,
            workspaces: knownWorkspaces
        ))
        precondition(WorkspaceIsolationGuard.requiresFreshChatThread(
            previousWorkspaceID: businessWS.id,
            nextWorkspaceID: personalWS.id,
            workspaces: knownWorkspaces
        ))
        precondition(!WorkspaceIsolationGuard.requiresFreshChatThread(
            previousWorkspaceID: businessWS.id,
            nextWorkspaceID: businessWS.id,
            workspaces: knownWorkspaces
        ))
        precondition(!WorkspaceIsolationGuard.requiresFreshChatThread(
            previousWorkspaceID: personalWS.id,
            nextWorkspaceID: personalWS.id,
            workspaces: knownWorkspaces
        ))
    }

    static func testAgentEngineV2Core() {
        // 1. AgentReasoningParser with <think> split across arbitrary SSE chunk boundaries
        var reasoningParser = AgentReasoningParser()
        var visibleText = ""
        var thinkingText = ""
        for chunk in ["<thi", "nk>deep ", "reason</th", "ink>visible"] {
            let step = reasoningParser.ingest(chunk)
            visibleText.append(step.visibleText)
            thinkingText.append(step.thinkingText)
        }
        let tail = reasoningParser.flush()
        visibleText.append(tail.visibleText)
        thinkingText.append(tail.thinkingText)
        precondition(thinkingText == "deep reason")
        precondition(visibleText == "visible")

        var altParser = AgentReasoningParser()
        var altVisible = ""
        var altThinking = ""
        for chunk in ["Intro: a < b ", "<thin", "king>step 1 < 2</thin", "king> Done!"] {
            let step = altParser.ingest(chunk)
            altVisible.append(step.visibleText)
            altThinking.append(step.thinkingText)
        }
        let altTail = altParser.flush()
        altVisible.append(altTail.visibleText)
        altThinking.append(altTail.thinkingText)
        precondition(altThinking == "step 1 < 2")
        precondition(altVisible == "Intro: a < b  Done!")

        // 2. AgentContextCompactor.measure & compact on a 20-turn conversation
        let fillerBlock = String(repeating: "a", count: 10_000)
        var longTurns: [(role: String, text: String)] = []
        for idx in 0..<20 {
            let role = idx % 2 == 0 ? "user" : "assistant"
            if idx == 0 {
                longTurns.append((
                    role: role,
                    text: "Inspect `Sources/Services/AuthService.swift` and preserve KeychainVault isolation.\n" + fillerBlock
                ))
            } else if idx == 1 {
                longTurns.append((
                    role: role,
                    text: "Reviewed Sources/Models/UserProfile.swift.\nError: missing workspace binding detected.\n" + fillerBlock
                ))
            } else {
                longTurns.append((
                    role: role,
                    text: "Turn \(idx) checkpoint decision logged.\n" + fillerBlock
                ))
            }
        }
        let usage = AgentContextCompactor.measure(
            systemPrompt: "You are 3012 AI Agent.",
            turns: longTurns,
            modelID: "custom-64k-model"
        )
        precondition(usage.windowTokens == 64_000)
        precondition(usage.shouldAutoCompact)

        let smallUsage = AgentContextCompactor.measure(
            systemPrompt: "Short system",
            turns: [(role: "user", text: "Hi")],
            modelID: "custom-64k-model"
        )
        precondition(!smallUsage.shouldAutoCompact)

        let compacted = AgentContextCompactor.compact(turns: longTurns, keepRecent: 6)
        precondition(compacted.keptTurns.count == 6)
        precondition(compacted.keptTurns.first?.text.hasPrefix("Turn 14") == true)
        precondition(compacted.keptTurns.last?.text.hasPrefix("Turn 19") == true)
        precondition(compacted.summary.contains("Sources/Services/AuthService.swift"))
        precondition(compacted.summary.contains("Sources/Models/UserProfile.swift"))
        precondition(compacted.summary.contains("KeychainVault isolation"))
        precondition(compacted.summary.contains("Error: missing workspace binding detected."))

        // 3. AgentPlanParser.extract on structured <execution_plan> JSON block
        let structuredPlanReply = """
        Proposed implementation steps:
        <execution_plan>
        {
          "title": "Add PKCE Local Auth",
          "targetFiles": ["Sources/Services/LocalAIAuthCore.swift", "Tests/CoreRegressionTests.swift"],
          "steps": [
            {"title": "Implement SHA-256", "detail": "Add RFC 6234 pure Swift digest"},
            {"title": "Wire PKCE callback", "detail": "Validate OAuth state and extract code"}
          ]
        }
        </execution_plan>
        Tap Approve to execute.
        """
        guard let parsedPlan = AgentPlanParser.extract(from: structuredPlanReply) else {
            fatalError("Expected AgentPlanParser.extract to parse structured plan")
        }
        precondition(parsedPlan.title == "Add PKCE Local Auth")
        precondition(parsedPlan.targetFiles == ["Sources/Services/LocalAIAuthCore.swift", "Tests/CoreRegressionTests.swift"])
        precondition(parsedPlan.steps.count == 2)
        precondition(parsedPlan.steps[0].title == "Implement SHA-256")
        precondition(parsedPlan.steps[0].detail == "Add RFC 6234 pure Swift digest")
        precondition(parsedPlan.steps[1].title == "Wire PKCE callback")
        let strippedPlanText = AgentPlanParser.stripPlanTags(from: structuredPlanReply)
        precondition(!strippedPlanText.contains("<execution_plan>"))
        precondition(strippedPlanText.contains("Tap Approve to execute."))

        // 4. HunkDiffEngine.computeHunks + partial apply (Hunk 0 accepted, Hunk 1 rejected, trailing newline preserved)
        let originalLines = (1...14).map { "line \($0)" }
        let oldMultiHunkText = originalLines.joined(separator: "\n") + "\n"
        var updatedLines = originalLines
        updatedLines[1] = "line 2 ACCEPTED"
        updatedLines[12] = "line 13 REJECTED"
        let newMultiHunkText = updatedLines.joined(separator: "\n") + "\n"

        var hunks = HunkDiffEngine.computeHunks(oldText: oldMultiHunkText, newText: newMultiHunkText, contextLines: 3)
        precondition(hunks.count == 2)
        hunks[0].decision = .accepted
        hunks[1].decision = .rejected
        let partialApplied = HunkDiffEngine.apply(hunks: hunks, to: oldMultiHunkText)

        var expectedPartialLines = originalLines
        expectedPartialLines[1] = "line 2 ACCEPTED"
        let expectedPartialText = expectedPartialLines.joined(separator: "\n") + "\n"
        precondition(partialApplied == expectedPartialText)
        precondition(partialApplied.hasSuffix("\n"))
        precondition(partialApplied.contains("line 2 ACCEPTED"))
        precondition(partialApplied.contains("line 13\n") && !partialApplied.contains("line 13 REJECTED"))

        // 5. SmartModelRouter.selectProfile: regular fast/deep routing + strict Business isolation guard
        let fastProfileID = UUID()
        let deepProfileID = UUID()
        let claudeProfileID = UUID()
        let businessProfileID = UUID()

        let fastCandidate = SmartModelRouter.ProfileCandidate(
            id: fastProfileID,
            presetID: "openai",
            modelID: "gpt-4o-mini",
            isBusinessIsolated: false,
            isReady: true,
            isFast: true
        )
        let deepCandidate = SmartModelRouter.ProfileCandidate(
            id: deepProfileID,
            presetID: "openai",
            modelID: "gpt-5",
            isBusinessIsolated: false,
            isReady: true,
            isFast: false
        )
        let claudeCandidate = SmartModelRouter.ProfileCandidate(
            id: claudeProfileID,
            presetID: "anthropic",
            modelID: "claude-sonnet-4",
            isBusinessIsolated: false,
            isReady: true,
            isFast: false
        )
        let businessCandidate = SmartModelRouter.ProfileCandidate(
            id: businessProfileID,
            presetID: "chatgpt_local",
            modelID: "gpt-5",
            isBusinessIsolated: true,
            isReady: true,
            isFast: false
        )
        let candidates = [fastCandidate, deepCandidate, claudeCandidate, businessCandidate]

        precondition(SmartModelRouter.selectProfile(intent: .fastLookupOrCompact, active: deepCandidate, all: candidates) == fastProfileID)
        precondition(SmartModelRouter.selectProfile(intent: .deepCoding, active: fastCandidate, all: candidates) == deepProfileID)
        precondition(SmartModelRouter.selectProfile(intent: .crossModelReview, active: deepCandidate, all: candidates) == claudeProfileID)

        // Business-isolated active profile must NEVER route away under any intent or preferred override
        precondition(SmartModelRouter.selectProfile(
            intent: .fastLookupOrCompact,
            active: businessCandidate,
            all: candidates,
            preferredFastID: fastProfileID,
            preferredStrongID: claudeProfileID
        ) == businessProfileID)
        precondition(SmartModelRouter.selectProfile(
            intent: .deepCoding,
            active: businessCandidate,
            all: candidates,
            preferredFastID: fastProfileID,
            preferredStrongID: claudeProfileID
        ) == businessProfileID)
        precondition(SmartModelRouter.selectProfile(
            intent: .crossModelReview,
            active: businessCandidate,
            all: candidates,
            preferredFastID: fastProfileID,
            preferredStrongID: claudeProfileID
        ) == businessProfileID)
        // Regular profile also never routes into a business-isolated profile
        precondition(SmartModelRouter.selectProfile(
            intent: .deepCoding,
            active: fastCandidate,
            all: [fastCandidate, businessCandidate]
        ) == fastProfileID)

        // 6. OnDeviceAgentToolParser.extract: quote-aware '>' in attributes & non-hijacking write_file JSON body
        let sshRedirTag = #"<agent_tool name="run_ssh_command" command="echo hi > out.txt"></agent_tool>"#
        let sshRedirParsed = OnDeviceAgentToolParser.extract(from: sshRedirTag)
        precondition(sshRedirParsed.invocations.count == 1)
        precondition(sshRedirParsed.invocations[0].tool == .runSSHCommand)
        precondition(sshRedirParsed.invocations[0].arguments["command"] == "echo hi > out.txt")

        let hijackJSON = #"{"path": "/hijack", "content": "wrong", "name": "pkg"}"#
        let writeJSONTag = """
        <agent_tool name="write_file" path="package.json">
        \(hijackJSON)
        </agent_tool>
        """
        let writeJSONParsed = OnDeviceAgentToolParser.extract(from: writeJSONTag)
        precondition(writeJSONParsed.invocations.count == 1)
        precondition(writeJSONParsed.invocations[0].tool == .writeFile)
        precondition(writeJSONParsed.invocations[0].arguments["path"] == "package.json")
        precondition(writeJSONParsed.invocations[0].arguments["content"] == hijackJSON)

        // 7. OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL SSRF guard
        precondition(OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://docs.swift.org/guide"))
        let blockedURLs = [
            "http://example.com",
            "https://127.0.0.1/a",
            "https://169.254.169.254/latest",
            "https://10.0.0.1/",
            "https://[::1]/",
            "https://user:pass@example.com/",
            "https://printer.local/"
        ]
        for blocked in blockedURLs {
            precondition(!OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(blocked), "Expected SSRF block for \(blocked)")
            let fetchCall = AgentToolInvocation(tool: .webFetchDocs, arguments: ["url": blocked])
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: fetchCall, level: .fullAutoGuardrailed) {} else {
                fatalError("Expected webFetchDocs policy deny for \(blocked)")
            }
        }
    }
}
