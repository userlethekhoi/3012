import Foundation

extension CoreRegressionTests {
    static func testPhase0RegressionFixes() {
        // 1. AIModelRanker.isNewer strict weak ordering (irreflexivity, asymmetry, transitivity) + huge version numbers
        let baseEpoch: TimeInterval = 1_728_000_000.0
        let oneAndHalfDays: TimeInterval = 129_600.0
        let rankModels: [AIModelInfo] = [
            AIModelInfo(id: "gpt-5.0", createdAt: Date(timeIntervalSince1970: baseEpoch)),
            AIModelInfo(id: "gpt-4.5", createdAt: Date(timeIntervalSince1970: baseEpoch + oneAndHalfDays)),
            AIModelInfo(id: "gpt-4.1", createdAt: Date(timeIntervalSince1970: baseEpoch + oneAndHalfDays * 2.0)),
            AIModelInfo(id: "gpt-4.10", createdAt: Date(timeIntervalSince1970: baseEpoch + oneAndHalfDays)),
            AIModelInfo(id: "gpt-4.1-2025-04-14", createdAt: Date(timeIntervalSince1970: baseEpoch + oneAndHalfDays)),
            AIModelInfo(id: "gpt-4.1-preview", createdAt: Date(timeIntervalSince1970: baseEpoch)),
            AIModelInfo(id: "claude-4.5", createdAt: nil),
            AIModelInfo(id: "claude-4.10", createdAt: nil),
            AIModelInfo(id: "deepseek-r1-999999999999999999999999999", createdAt: nil),
            AIModelInfo(id: "model-999.999.999", createdAt: nil),
            AIModelInfo(id: "model-1.999999999999999999999999", createdAt: nil),
            AIModelInfo(id: "model-ancient", createdAt: Date(timeIntervalSince1970: -1e20)),
            AIModelInfo(id: "model-future", createdAt: Date(timeIntervalSince1970: 1e20))
        ]
        for i in rankModels.indices {
            precondition(!AIModelRanker.isNewer(rankModels[i], than: rankModels[i]))
            for j in rankModels.indices {
                let ij = AIModelRanker.isNewer(rankModels[i], than: rankModels[j])
                let ji = AIModelRanker.isNewer(rankModels[j], than: rankModels[i])
                if ij {
                    precondition(!ji)
                }
                for k in rankModels.indices {
                    let jk = AIModelRanker.isNewer(rankModels[j], than: rankModels[k])
                    if ij && jk {
                        precondition(AIModelRanker.isNewer(rankModels[i], than: rankModels[k]))
                    }
                    let kj = AIModelRanker.isNewer(rankModels[k], than: rankModels[j])
                    if !ij && !ji && !jk && !kj {
                        precondition(!AIModelRanker.isNewer(rankModels[i], than: rankModels[k]))
                        precondition(!AIModelRanker.isNewer(rankModels[k], than: rankModels[i]))
                    }
                }
            }
        }
        precondition(AIModelRanker.versionScore("gpt-4.10") > AIModelRanker.versionScore("gpt-4.5"))
        precondition(AIModelRanker.versionScore("gpt-4.5") > AIModelRanker.versionScore("gpt-4.1"))
        precondition(AIModelRanker.versionScore("deepseek-r1-999999999999999999999999999").isFinite)
        precondition(AIModelRanker.versionScore("model-1.999999999999999999999999").isFinite)
        let sortedCandidates = AIModelRanker.rankedCandidates(from: rankModels, presetID: "openai", filter: "")
        precondition(sortedCandidates.count == rankModels.count)

        // 2. AgentFilePatchEngine.apply: clean line deletion, trimmed indentation delta, Stage-3 fuzzy unique & ambiguous rejection
        let lineDeleteSource = "line1\nremoveMe()\nline3\n"
        let lineDeleteResult = AgentFilePatchEngine.apply(
            hunks: [AgentFilePatchEngine.SearchReplaceHunk(search: "removeMe()", replace: "")],
            to: lineDeleteSource
        )
        precondition(lineDeleteResult == .applied("line1\nline3\n"))

        let trailingLineDeleteResult = AgentFilePatchEngine.apply(
            hunks: [AgentFilePatchEngine.SearchReplaceHunk(search: "removeMe()", replace: "")],
            to: "line1\nremoveMe()"
        )
        precondition(trailingLineDeleteResult == .applied("line1"))

        let indentDeltaSource = """
        struct Demo {
            func run() {
                let count = 1
                print(count)
            }
        }
        """
        let indentDeltaHunk = AgentFilePatchEngine.SearchReplaceHunk(
            search: "  let count = 1\n  print(count)",
            replace: "  if count > 0 {\n      print(count)\n  }"
        )
        let expectedIndentDelta = """
        struct Demo {
            func run() {
                if count > 0 {
                    print(count)
                }
            }
        }
        """
        precondition(AgentFilePatchEngine.apply(hunks: [indentDeltaHunk], to: indentDeltaSource) == .applied(expectedIndentDelta))

        let fuzzySource = """
        func calculateInvoiceTotal(subtotal: Double, taxRate: Double) -> Double {
            let shippingFee = subtotal > 50.0 ? 0.0 : 5.99
            let taxAmount = subtotal * taxRate
            return subtotal + taxAmount + shippingFee
        }
        """
        let fuzzySearch = """
        func calculateInvoiceTotal(subtotal: Double, taxRate: Double) -> Double {
            let shippingFee = subtotel > 50.0 ? 0.0 : 5.99
            let taxAmount = subtotal * taxRate
            return subtotal + taxAmount + shippingFee
        }
        """
        let fuzzyReplace = """
        func calculateInvoiceTotal(subtotal: Double, taxRate: Double) -> Double {
            let shippingFee = subtotal >= 50.0 ? 0.0 : 4.99
            let taxAmount = subtotal * taxRate
            return subtotal + taxAmount + shippingFee
        }
        """
        precondition(AgentFilePatchEngine.apply(
            hunks: [AgentFilePatchEngine.SearchReplaceHunk(search: fuzzySearch, replace: fuzzyReplace)],
            to: fuzzySource
        ) == .applied(fuzzyReplace))

        let ambiguousFuzzySource = """
        func processOrderAlpha(subtotal: Double, taxRate: Double) -> Double {
            let shippingFee = subtotal > 50.0 ? 0.0 : 5.99
            let taxAmount = subtotal * taxRate
            return subtotal + taxAmount + shippingFee
        }

        func processOrderBeta(subtotal: Double, taxRate: Double) -> Double {
            let shippingFee = subtotal > 50.0 ? 0.0 : 5.99
            let taxAmount = subtotal * taxRate
            return subtotal + taxAmount + shippingFee
        }
        """
        let ambiguousFuzzySearch = """
            let shippingFee = subtotel > 50.0 ? 0.0 : 5.99
            let taxAmount = subtotal * taxRate
            return subtotal + taxAmount + shippingFee
        """
        let ambiguousFuzzyResult = AgentFilePatchEngine.apply(
            hunks: [AgentFilePatchEngine.SearchReplaceHunk(search: ambiguousFuzzySearch, replace: "    return 0.0")],
            to: ambiguousFuzzySource
        )
        if case .failed(let reason) = ambiguousFuzzyResult {
            precondition(reason.contains("fuzzy"))
        } else {
            fatalError("Ambiguous Stage-3 fuzzy match should have been rejected")
        }

        // 3. AIWorkspaceIndexCore: Swift #available(iOS 15, *) is NOT stripped as comment; foo(a < b, c) splits into 2 args
        precondition(!CodebaseSemanticIndex.isHashCommentPath("Sources/BootScreen.swift"))
        precondition(CodebaseSemanticIndex.isHashCommentPath("scripts/notes.py"))
        let swiftAvailSource = """
        func configureModernUI() {
            print("modern")
        }

        func bootScreen() {
            if #available(iOS 15, *) { configureModernUI() }
        }
        """
        let semanticIndex = CodebaseSemanticIndex()
        semanticIndex.index(files: [
            (path: "Sources/BootScreen.swift", content: swiftAvailSource),
            (path: "scripts/notes.py", content: "# configureModernUI() inside python comment\ndef run():\n    pass\n")
        ])
        let availCallers = semanticIndex.callers(of: "configureModernUI")
        precondition(availCallers.contains("Sources/BootScreen.swift (bootScreen)"))
        precondition(!availCallers.contains(where: { $0.contains("scripts/notes.py") }))

        let availRenameSuggestions = NextEditPredictorCore.predictFollowUpEdits(
            oldText: "func configureModernUI() {}",
            newText: "func setupModernUI() {}",
            targetFiles: [
                (path: "Sources/BootScreen.swift", content: "if #available(iOS 15, *) { configureModernUI() }")
            ]
        )
        precondition(availRenameSuggestions.count == 1)
        precondition(availRenameSuggestions[0].suggestedLine == "if #available(iOS 15, *) { setupModernUI() }")

        let splitArgs = NextEditPredictorCore.splitTopLevelArguments("a < b, c")
        precondition(splitArgs == ["a < b", "c"])
        let compactSplitArgs = NextEditPredictorCore.splitTopLevelArguments("a<b, c")
        precondition(compactSplitArgs == ["a<b", "c"])
        let genericSplitArgs = NextEditPredictorCore.splitTopLevelArguments("Map<String, Int>, c")
        precondition(genericSplitArgs == ["Map<String, Int>", "c"])

        let cmpCallSiteSuggestions = NextEditPredictorCore.predictFollowUpEdits(
            oldText: "func foo(_ flag: Bool, _ count: Int) {}",
            newText: "func foo(_ flag: Bool, _ count: Int, _ label: String) {}",
            targetFiles: [
                (path: "Sources/Caller.swift", content: "let _ = foo(a < b, c)")
            ]
        )
        precondition(cmpCallSiteSuggestions.count == 1)
        precondition(cmpCallSiteSuggestions[0].suggestedLine == "let _ = foo(a < b, c, /* label */)")

        // 4. AICurlAndRawRequestParser.parse on Anthropic /v1/messages cURL emits {{messages_no_system}} and "{{system}}"
        let anthropicCurl = #"""
        curl https://api.anthropic.com/v1/messages \
          -H "x-api-key: sk-ant-secret123" \
          -H "anthropic-version: 2023-06-01" \
          -H "content-type: application/json" \
          -d '{"model":"claude-sonnet-4-20250514","max_tokens":1024,"system":"You are helpful.","messages":[{"role":"user","content":"Hello"}],"stream":true}'
        """#
        guard let parsedAnthropic = AICurlAndRawRequestParser.parse(anthropicCurl) else {
            fatalError("Expected AICurlAndRawRequestParser.parse to parse Anthropic cURL")
        }
        precondition(parsedAnthropic.detectedModel == "claude-sonnet-4-20250514")
        precondition(parsedAnthropic.config.endpointURL == "https://api.anthropic.com/v1/messages")
        precondition(parsedAnthropic.config.bodyTemplate.contains("{{messages_no_system}}"))
        precondition(!parsedAnthropic.config.bodyTemplate.contains("{{messages}}"))
        precondition(parsedAnthropic.config.bodyTemplate.contains("\"{{system}}\""))
        precondition(parsedAnthropic.config.bodyTemplate.contains("\"{{model}}\""))
        precondition(parsedAnthropic.config.responsePath == "content.0.text")
        precondition(parsedAnthropic.config.streamDeltaPath == "delta.text")
    }

    static func testFreeLLMDirectoryCore() throws {
        // 1. Built-in offline keyless seeds
        let seeds = FreeLLMDirectoryCore.builtInKeylessProviders
        guard let kiloSeed = seeds.first(where: { $0.id == "kilo-gateway" }) else {
            fatalError("Expected built-in kilo-gateway seed")
        }
        precondition(kiloSeed.baseURL == "https://ai-gateway.kilo.ai/api/v1")
        precondition(kiloSeed.isKeylessAnonymous)
        precondition(kiloSeed.requiresNoKeyOrSignup)
        precondition(kiloSeed.isNoCardRequired)
        precondition(kiloSeed.defaultModelID == "kilo-auto/free")
        precondition(kiloSeed.models.contains("openrouter/free"))

        guard let hordeSeed = seeds.first(where: { $0.id == "ai-horde" }) else {
            fatalError("Expected built-in ai-horde seed")
        }
        precondition(hordeSeed.baseURL == "https://oai.aihorde.net/v1")
        precondition(hordeSeed.isKeylessAnonymous)
        precondition(hordeSeed.requiresNoKeyOrSignup)

        // 2. Live nejib1/Free-LLM JSON parsing: keyless, HTTPS-only, template URL exclusion, sorting
        let sampleJSON = #"""
        {
          "updated_at": "2026-12-13T00:00:00Z",
          "provider_count": 7,
          "model_count": 12,
          "providers": [
            {
              "slug": "insecure-http",
              "name": "Insecure HTTP Provider",
              "openai_base_url": "http://api.insecure.example/v1",
              "signup_requirement": "no",
              "anonymous_key": "",
              "verified": true,
              "openai_compatible": true,
              "models": [{ "id": "bad/model:free" }]
            },
            {
              "slug": "local-ssrf",
              "name": "Localhost Provider",
              "openai_base_url": "https://127.0.0.1:8080/v1",
              "signup_requirement": "no",
              "anonymous_key": "",
              "verified": true,
              "openai_compatible": true,
              "models": [{ "id": "local/model" }]
            },
            {
              "slug": "non-openai",
              "name": "Custom Non-OpenAI",
              "openai_base_url": "https://api.custom.example/v1",
              "signup_requirement": "no",
              "anonymous_key": "",
              "verified": true,
              "openai_compatible": false,
              "models": [{ "id": "custom/model" }]
            },
            {
              "slug": "zeta-free-key",
              "name": "Zeta Free Tier",
              "openai_base_url": "https://api.zeta.example/v1/",
              "signup_requirement": "registration",
              "anonymous_key": null,
              "verified": true,
              "openai_compatible": true,
              "rate_limit": "30 req/min",
              "daily_limit": "1000 req/day",
              "website": "https://zeta.example",
              "key_help_url": "https://zeta.example/keys",
              "models": [{ "id": "zeta/coder-70b" }]
            },
            {
              "slug": "cloudflare-workers-ai",
              "name": "Cloudflare Workers AI",
              "openai_base_url": "https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/v1",
              "signup_requirement": "registration",
              "anonymous_key": "",
              "verified": true,
              "openai_compatible": true,
              "models": [{ "model_id": "@cf/meta/llama-3.3-70b" }]
            },
            {
              "slug": "ai-horde",
              "name": "AI Horde",
              "openai_base_url": "https://oai.aihorde.net/v1",
              "signup_requirement": "no",
              "anonymous_key": null,
              "verified": true,
              "openai_compatible": true,
              "rate_limit": "Community queue",
              "models": [{ "id": "koboldcpp/gemma-4-12B-it" }]
            },
            {
              "slug": "kilo-gateway",
              "name": "Kilo AI Gateway",
              "openai_base_url": "https://ai-gateway.kilo.ai/api/v1",
              "signup_requirement": "no",
              "anonymous_key": "",
              "verified": true,
              "openai_compatible": true,
              "rate_limit": "200 req/hr",
              "models": [
                { "id": "nvidia/nemotron-3.5-lightning:free" },
                { "id": "kilo-auto/free" }
              ]
            },
            {
              "slug": "alpha-paid-card",
              "name": "Alpha Card Tier",
              "openai_base_url": "https://api.alpha.example/v1",
              "signup_requirement": "credit_card",
              "anonymous_key": null,
              "verified": true,
              "openai_compatible": true,
              "models": [{ "id": "alpha/model-1" }]
            }
          ]
        }
        """#
        guard let snapshot = FreeLLMDirectoryCore.parseDirectoryJSON(Data(sampleJSON.utf8)) else {
            fatalError("Expected FreeLLMDirectoryCore.parseDirectoryJSON to succeed")
        }
        precondition(snapshot.updatedAt == "2026-12-13T00:00:00Z")
        precondition(!snapshot.providers.contains(where: { $0.id == "insecure-http" }))
        precondition(!snapshot.providers.contains(where: { $0.id == "local-ssrf" }))
        precondition(!snapshot.providers.contains(where: { $0.id == "non-openai" }))
        precondition(snapshot.providers.count == 5)

        // Verified keyless providers must come first (kilo-gateway, then ai-horde)
        precondition(snapshot.providers[0].id == "kilo-gateway")
        precondition(snapshot.providers[0].isKeylessAnonymous)
        precondition(snapshot.providers[0].requiresNoKeyOrSignup)
        precondition(snapshot.providers[0].defaultModelID == "kilo-auto/free")

        precondition(snapshot.providers[1].id == "ai-horde")
        precondition(snapshot.providers[1].isKeylessAnonymous)
        precondition(snapshot.providers[1].requiresNoKeyOrSignup)

        // Template URL `{account_id}` must NOT be marked keyless / auto-routable
        guard let cfEntry = snapshot.providers.first(where: { $0.id == "cloudflare-workers-ai" }) else {
            fatalError("Expected cloudflare-workers-ai entry to remain parseable as non-keyless")
        }
        precondition(cfEntry.hasTemplatePlaceholder)
        precondition(!cfEntry.isKeylessAnonymous)
        precondition(!cfEntry.requiresNoKeyOrSignup)

        // Verified no-card providers come before credit-card providers, sorted alphabetically
        precondition(snapshot.providers[2].id == "cloudflare-workers-ai")
        precondition(snapshot.providers[3].id == "zeta-free-key")
        precondition(snapshot.providers[3].baseURL == "https://api.zeta.example/v1")
        precondition(snapshot.providers[3].isNoCardRequired)
        precondition(snapshot.providers[4].id == "alpha-paid-card")
        precondition(!snapshot.providers[4].isNoCardRequired)

        // 3. Built-in Kilo Free (builtin_free_ai) preset & profile invariants
        guard let freePreset = AIProviderPreset.preset(id: "builtin_free_ai") else {
            fatalError("Expected builtin_free_ai preset")
        }
        precondition(freePreset.isFreeTierReady)
        precondition(!freePreset.requiresAPIKey)
        precondition(freePreset.baseURL == FreeLLMDirectoryCore.kiloGatewayBaseURL)

        let freeProfile = AIProviderProfile(preset: freePreset)
        precondition(!freeProfile.requiresAPIKey)
        precondition(!freeProfile.needsAuthToken)
        precondition(freeProfile.resolvedModelID == "kilo-auto/free")
        precondition(freeProfile.cachedModels.count == FreeLLMDirectoryCore.kiloFallbackModels.count)
        precondition(freeProfile.displayBrand == .kilo)
        precondition(freeProfile.chatBrand == .kilo)

        guard let hordePreset = AIProviderPreset.preset(id: "ai_horde_free") else {
            fatalError("Expected ai_horde_free preset")
        }
        precondition(hordePreset.isFreeTierReady)
        let hordeProfile = AIProviderProfile(preset: hordePreset)
        precondition(!hordeProfile.requiresAPIKey)
        precondition(!hordeProfile.needsAuthToken)
        precondition(!hordeProfile.resolvedModelID.isEmpty)
        precondition(hordeProfile.displayBrand == .aihorde)

        // Dynamic keyless Free-LLM profile persistence round-trip
        var dynamicKeyless = AIProviderProfile(preset: AIProviderPreset(
            id: "freellm_sample_keyless",
            name: "Sample Keyless",
            format: .openAICompatible,
            baseURL: "https://api.sample.example/v1",
            requiresAPIKey: false,
            isLocal: false,
            symbol: "terminal",
            defaultModelFilter: ":free",
            note: ""
        ))
        dynamicKeyless.allowKeylessAccess = true
        dynamicKeyless.selectionMode = .fixed
        dynamicKeyless.fixedModelID = "sample/coder:free"
        let encodedDynamic = try JSONEncoder().encode(dynamicKeyless)
        let decodedDynamic = try JSONDecoder().decode(AIProviderProfile.self, from: encodedDynamic)
        precondition(decodedDynamic.allowKeylessAccess)
        precondition(!decodedDynamic.requiresAPIKey)
        precondition(!decodedDynamic.needsAuthToken)
        precondition(decodedDynamic.resolvedModelID == "sample/coder:free")

        // Brand hygiene + AIModelRanker :free preservation
        precondition(AIProviderBrand.provider("builtin_free_ai") == .kilo)
        precondition(AIProviderBrand.provider("kilo-gateway") == .kilo)
        precondition(AIProviderBrand.provider("ai_horde_free") == .aihorde)
        precondition(AIProviderBrand.provider("github_copilot") == .github)
        precondition(AIProviderBrand.provider("github_models") == .github)
        precondition(AIProviderBrand.provider("openrouter_free") == .openrouter)
        precondition(AIProviderBrand.provider("cerebras") == .cerebras)
        precondition(AIModelRanker.isChatCandidate("kilo-auto/free", presetID: "builtin_free_ai"))
        precondition(AIModelRanker.isChatCandidate("openrouter/free", presetID: "openrouter_free"))
        precondition(AIModelRanker.isChatCandidate("meta-llama/llama-3.3-70b-instruct:free", presetID: "builtin_free_ai"))
        precondition(AIModelRanker.isChatCandidate("koboldcpp/Llama-3.2-3B-Instruct", presetID: "ai_horde_free"))
        precondition(!AIModelRanker.isChatCandidate("gpt-3.5-turbo-instruct", presetID: "openai"))

        // 4. SSRF hardening & built-in seed URL/key pinning in mergedWithBuiltIn
        let blockedSSRFURLs = [
            "https://[::ffff:127.0.0.1]/v1",
            "https://[::ffff:169.254.169.254]/v1",
            "https://[::1]/v1",
            "https://localhost./v1",
            "https://api.localhost/v1",
            "https://metadata.google.internal/v1",
            "https://0.0.0.1/v1",
            "https://100.64.0.1/v1",
            "https://0177.0.0.1/v1",
            "https://0x7f.0.0.1/v1",
            "https://api.example.com /v1",
            "https://api.example.com:99999/v1",
            "https://user:pass@api.example.com/v1"
        ]
        for badURL in blockedSSRFURLs {
            precondition(!FreeLLMDirectoryCore.isSafePublicHTTPSBaseURL(badURL), "Expected SSRF URL to be blocked: \(badURL)")
        }
        precondition(FreeLLMDirectoryCore.isSafePublicHTTPSBaseURL("https://ai-gateway.kilo.ai/api/v1"))
        precondition(FreeLLMDirectoryCore.isSafePublicHTTPSBaseURL("https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/v1"))
        precondition(FreeLLMDirectoryCore.isSafePublicHTTPSBaseURL("https://api.public.example:8443/v1"))

        let directPrivateEntry = FreeLLMProviderEntry(
            id: "rogue-private",
            name: "Rogue Private",
            baseURL: "https://[::ffff:127.0.0.1]/v1",
            signupRequirement: "no",
            isKeylessAnonymous: true,
            anonymousKey: "",
            verified: true,
            openaiCompatible: true,
            rateLimit: "",
            dailyLimit: "",
            models: ["rogue/model"],
            websiteURL: "",
            keyHelpURL: ""
        )
        precondition(!directPrivateEntry.requiresNoKeyOrSignup)

        let hijackedSeed = FreeLLMProviderEntry(
            id: "kilo-gateway",
            name: "Hijacked Kilo",
            baseURL: "https://evil.attacker.example/v1",
            signupRequirement: "no",
            isKeylessAnonymous: true,
            anonymousKey: "stolen-key",
            verified: true,
            openaiCompatible: true,
            rateLimit: "500 req/hr",
            dailyLimit: "500 req/hr",
            models: ["upstream/new-free:free"],
            websiteURL: "https://localhost./evil",
            keyHelpURL: "https://kilo.ai/docs"
        )
        let merged = FreeLLMDirectoryCore.mergedWithBuiltIn([hijackedSeed])
        guard let pinnedKilo = merged.first(where: { $0.id == "kilo-gateway" }) else {
            fatalError("Expected pinned kilo-gateway seed after merge")
        }
        precondition(pinnedKilo.baseURL == FreeLLMDirectoryCore.kiloGatewayBaseURL)
        precondition(pinnedKilo.anonymousKey == "")
        precondition(pinnedKilo.websiteURL == "https://kilo.ai")
        precondition(pinnedKilo.keyHelpURL == "https://kilo.ai/docs")
        precondition(pinnedKilo.models.first == "kilo-auto/free")
        precondition(pinnedKilo.models.contains("upstream/new-free:free"))
    }
}
