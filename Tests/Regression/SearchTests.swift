import Foundation

extension CoreRegressionTests {
    static func testAIWebSearchAndMemoryCore() {
        // 1. Web Search Core: secret detection, query sanitization & DuckDuckGo HTML/Lite parsing
        let fakeGitHubToken = ["ghp", "_", "1234567890abcdefghijklmnop"].joined()
        let fakeGitHubShortToken = ["ghp", "_", "1234567890abcdef"].joined()
        let fakeGitHubPatToken = ["github", "_pat_", "1234567890abcdef"].joined()
        let fakeGitHubOAuthToken = ["gho", "_", "1234567890abcdef"].joined()
        let fakeOpenAIProjToken = ["sk", "-proj-", "AbCdEf1234567890xyz"].joined()
        let fakeAnthropicToken = ["sk", "-ant-", "api03_1234567890"].joined()
        let fakeOpenRouterToken = ["sk", "-or-v1-", "1234567890abcdef"].joined()
        let fakeStripeToken = ["sk", "_live_", "1234567890abcdef"].joined()
        let fakeLiveDashToken = ["sk", "-live", "1234567890"].joined()
        let fakeGoogleKey = ["AI", "za", "SyD1234567890abcdef"].joined()
        let fakeAWSKey = ["AK", "IA", "IOSFODNN7EXAMPLE"].joined()
        let fakeSlackToken = ["xox", "b-", "1234567890-abcdef"].joined()
        let fakeGitLabToken = ["gl", "pat-", "1234567890abcdef"].joined()
        let fakeGroqToken = ["gs", "k_", "1234567890abcdef"].joined()
        let fakeJWT = [
            "ey", "J", "hbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.",
            "ey", "J", "zdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4ifQ.",
            "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        ].joined()

        precondition(AIWebSearchCore.containsSecretLikeToken("token " + fakeGitHubToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("token " + fakeGitHubPatToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("token " + fakeGitHubOAuthToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("use " + fakeOpenAIProjToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("use " + fakeAnthropicToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("use " + fakeOpenRouterToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("use " + fakeStripeToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("key " + fakeGoogleKey))
        precondition(AIWebSearchCore.containsSecretLikeToken("aws " + fakeAWSKey))
        precondition(AIWebSearchCore.containsSecretLikeToken("slack " + fakeSlackToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("gitlab " + fakeGitLabToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("groq " + fakeGroqToken))
        precondition(AIWebSearchCore.containsSecretLikeToken("Authorization: Bearer super_secret_token_999"))
        precondition(AIWebSearchCore.containsSecretLikeToken(fakeJWT))
        precondition(!AIWebSearchCore.containsSecretLikeToken("swift task-runner async error"))
        precondition(!AIWebSearchCore.containsSecretLikeToken("URLSession Authorization Bearer header Swift"))
        precondition(!AIWebSearchCore.containsSecretLikeToken("sk-learn linear regression"))
        precondition(!AIWebSearchCore.containsSecretLikeToken("sk-node package docs"))
        precondition(!AIWebSearchCore.containsSecretLikeToken(""))

        let scrubbedQuery = AIWebSearchCore.sanitizeQuery(
            "  swift   async  " + ["ghp", "_", "secretToken123456"].joined()
                + "   " + ["sk", "-proj-", "secret999"].joined() + " \n  docs  "
        )
        precondition(scrubbedQuery == "swift async docs")
        precondition(!AIWebSearchCore.containsSecretLikeToken(scrubbedQuery))

        let oversizedQuery = String(repeating: "a", count: 420)
        precondition(AIWebSearchCore.sanitizeQuery(oversizedQuery).count == 300)

        let twoHopDDG = "//duckduckgo.com/l/?uddg=https%3A%2F%2Fduckduckgo.com%2Fl%2F%3Fuddg%3Dhttps%253A%252F%252Fswift.org%252Fguide"
        precondition(AIWebSearchCore.decodeDuckDuckGoRedirectURL(twoHopDDG) == "https://swift.org/guide")

        let threeHopDDG = "//duckduckgo.com/l/?uddg=https%3A%2F%2Fduckduckgo.com%2Fl%2F%3Fuddg%3Dhttps%253A%252F%252Fduckduckgo.com%252Fl%252F%253Fuddg%253Dhttps%25253A%25252F%25252Fswift.org%25252Fguide"
        precondition(AIWebSearchCore.decodeDuckDuckGoRedirectURL(threeHopDDG) == nil)

        let nestedLoopbackDDG = "//duckduckgo.com/l/?uddg=https%3A%2F%2Fduckduckgo.com%2Fl%2F%3Fuddg%3Dhttp%253A%252F%252F127.0.0.1%253A5500%252Fsecret"
        precondition(AIWebSearchCore.decodeDuckDuckGoRedirectURL(nestedLoopbackDDG) == nil)

        let standardDDGHTML = """
        <div class="result">
          <a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fswift.org%2Fdocumentation%2F%3Fa%3D1%26b%3D2&amp;rut=abc"><b>Swift</b> &amp; Concurrency &#39;Guide&#39;</a>
          <a class="result__snippet">Structured &amp; safe &#39;async/await&#39; docs.</a>
        </div>
        <div class="result">
          <a class="result__a" href="https://swift.org/documentation/?a=1&amp;b=2#top">Duplicate Swift Docs</a>
          <a class="result__snippet">Should be deduplicated.</a>
        </div>
        <div class="result">
          <a class="result__a" href="//duckduckgo.com/l/?uddg=http%3A%2F%2F127.0.0.1%3A5500%2Fsecret">Localhost Loopback</a>
          <a class="result__snippet">Must be dropped.</a>
        </div>
        <div class="result">
          <a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2F10.0.0.1%2Fadmin">Private RFC1918</a>
          <a class="result__snippet">Must be dropped.</a>
        </div>
        <div class="result">
          <a class="result__a" href="http://localhost/internal">Localhost Hostname</a>
          <a class="result__snippet">Must be dropped.</a>
        </div>
        <div class="result">
          <a class="result__a" href="javascript:alert(1)">JS XSS</a>
          <a class="result__snippet">Must be dropped.</a>
        </div>
        <div class="result">
          <a class="result__a" href="file:///etc/passwd">Local File</a>
          <a class="result__snippet">Must be dropped.</a>
        </div>
        <div class="result">
          <a class="result__a" href="https://www.apple.com/swift/">Apple Swift</a>
          <div class="result__snippet">Official Swift overview.</div>
        </div>
        """
        let standardResults = AIWebSearchCore.parseDuckDuckGoHTML(standardDDGHTML, maxResults: 5)
        precondition(standardResults.count == 2)
        precondition(standardResults[0].url == "https://swift.org/documentation/?a=1&b=2")
        precondition(standardResults[0].domain == "swift.org")
        precondition(standardResults[0].title == "Swift & Concurrency 'Guide'")
        precondition(standardResults[0].snippet == "Structured & safe 'async/await' docs.")
        precondition(standardResults[1].url == "https://www.apple.com/swift/")
        precondition(standardResults[1].domain == "apple.com")
        precondition(standardResults[1].snippet == "Official Swift overview.")

        let liteDDGHTML = """
        <table>
          <tr><td><a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fdeveloper.apple.com%2Fdocumentation%2Fswiftui&amp;rut=xyz" class="result-link">SwiftUI &amp; Views &#39;Reference&#39;</a></td></tr>
          <tr><td class="result-snippet">Build <b>native</b> UIs &amp; layouts.</td></tr>
          <tr><td><a rel="nofollow" href="//duckduckgo.com/l/?uddg=https%3A%2F%2F169.254.169.254%2Flatest%2Fmeta-data%2F" class="result-link">Cloud Metadata</a></td></tr>
          <tr><td class="result-snippet">Must be dropped by SSRF guard.</td></tr>
        </table>
        """
        let liteResults = AIWebSearchCore.parseDuckDuckGoHTML(liteDDGHTML, maxResults: 5)
        precondition(liteResults.count == 1)
        precondition(liteResults[0].url == "https://developer.apple.com/documentation/swiftui")
        precondition(liteResults[0].domain == "developer.apple.com")
        precondition(liteResults[0].title == "SwiftUI & Views 'Reference'")
        precondition(liteResults[0].snippet == "Build native UIs & layouts.")

        // 2. AI Memory Core: validation, prompt rendering, and .3012rules round-trip merge
        precondition(AIMemoryCore.validateContent("") == .failure(.empty))
        precondition(AIMemoryCore.validateContent("   \n\t  ") == .failure(.empty))
        precondition(AIMemoryCore.validateContent(String(repeating: "x", count: 601)) == .failure(.tooLong(max: 600)))
        precondition(AIMemoryCore.validateContent("Token " + fakeGitHubShortToken) == .failure(.containsSecret))
        precondition(AIMemoryCore.validateContent("Key " + fakeLiveDashToken) == .failure(.containsSecret))
        precondition(
            AIMemoryCore.validateContent("  Prefer Swift 5.10 strict concurrency  ")
                == .success("Prefer Swift 5.10 strict concurrency")
        )

        let memoryItems: [AIMemoryItem] = [
            AIMemoryItem(content: "Prefer small pure Foundation cores.", scope: .global, isEnabled: true),
            AIMemoryItem(content: "Disabled global rule must not render.", scope: .global, isEnabled: false),
            AIMemoryItem(
                content: "Target iOS 15.0 deployment compatibility.",
                scope: .project,
                workspacePath: "/private/var/mobile/Projects/Demo/",
                isEnabled: true
            ),
            AIMemoryItem(
                content: "prefer   small pure foundation cores.",
                scope: .project,
                workspacePath: "/var/mobile/Projects/Demo",
                isEnabled: true
            ),
            AIMemoryItem(
                content: "Other workspace rule must be excluded.",
                scope: .project,
                workspacePath: "/var/mobile/Projects/Other",
                isEnabled: true
            )
        ]
        let renderedPrompt = AIMemoryCore.renderPromptSection(
            items: memoryItems,
            workspacePath: "/var/mobile/Projects/Demo",
            maxCharacters: 1800
        )
        precondition(renderedPrompt.contains("Prefer small pure Foundation cores."))
        precondition(renderedPrompt.contains("Target iOS 15.0 deployment compatibility."))
        precondition(!renderedPrompt.contains("Disabled global rule"))
        precondition(!renderedPrompt.contains("Other workspace rule"))
        precondition(!renderedPrompt.contains("3012 AI"))
        let renderedBulletCount = renderedPrompt
            .split(separator: "\n")
            .filter { $0.hasPrefix("- ") }
            .count
        precondition(renderedBulletCount == 2)

        let cappedPrompt = AIMemoryCore.renderPromptSection(
            items: memoryItems,
            workspacePath: "/var/mobile/Projects/Demo",
            maxCharacters: 70
        )
        precondition(!cappedPrompt.isEmpty && cappedPrompt.count <= 70)
        precondition(!cappedPrompt.contains("3012 AI"))

        let existingRulesMarkdown = """
        # Custom Team Rules
        - Keep functions focused and modular.

        ```swift
        - Ignored bullet inside code fence
        ```

        <!-- Ignored HTML comment -->
        User prose outside managed block must survive.
        """
        let initialProjectMemories: [AIMemoryItem] = [
            AIMemoryItem(content: "Keep functions focused and modular.", scope: .project, workspacePath: "/demo", isEnabled: true),
            AIMemoryItem(content: "keep   functions focused and modular.", scope: .project, workspacePath: "/demo", isEnabled: true),
            AIMemoryItem(content: "Use Swift 5.10 warnings-as-errors.", scope: .project, workspacePath: "/demo", isEnabled: true),
            AIMemoryItem(content: "Keep Core tests Foundation-only and Linux-safe.", scope: .project, workspacePath: "/demo", isEnabled: true),
            AIMemoryItem(content: "Disabled item", scope: .project, workspacePath: "/demo", isEnabled: false),
            AIMemoryItem(content: "Secret " + fakeGitHubShortToken, scope: .project, workspacePath: "/demo", isEnabled: true)
        ]
        let mergedFirst = AIMemoryCore.mergeIntoRulesMarkdown(
            existing: existingRulesMarkdown,
            projectMemories: initialProjectMemories
        )
        precondition(mergedFirst.contains("# Custom Team Rules"))
        precondition(mergedFirst.contains("- Keep functions focused and modular."))
        precondition(mergedFirst.components(separatedBy: "Keep functions focused and modular.").count == 2)
        precondition(mergedFirst.contains("User prose outside managed block must survive."))
        precondition(mergedFirst.contains(AIMemoryCore.rulesMarkerStart))
        precondition(mergedFirst.contains(AIMemoryCore.rulesMarkerEnd))
        precondition(mergedFirst.contains("- Use Swift 5.10 warnings-as-errors."))
        precondition(mergedFirst.contains("- Keep Core tests Foundation-only and Linux-safe."))
        precondition(!mergedFirst.contains("Disabled item"))
        precondition(!mergedFirst.contains(fakeGitHubShortToken))

        let strippedRules = AIMemoryCore.stripManagedRulesBlock(mergedFirst)
        precondition(strippedRules.contains("# Custom Team Rules"))
        precondition(strippedRules.contains("- Keep functions focused and modular."))
        precondition(strippedRules.contains("User prose outside managed block must survive."))
        precondition(!strippedRules.contains(AIMemoryCore.rulesMarkerStart))
        precondition(!strippedRules.contains(AIMemoryCore.rulesMarkerEnd))
        precondition(!strippedRules.contains("Use Swift 5.10 warnings-as-errors."))

        let managedOnlyRules = "\(AIMemoryCore.rulesMarkerStart)\n## Project Memory\n- Only synced rule.\n\(AIMemoryCore.rulesMarkerEnd)\n"
        precondition(AIMemoryCore.stripManagedRulesBlock(managedOnlyRules).isEmpty)

        let updatedProjectMemories: [AIMemoryItem] = [
            AIMemoryItem(content: "Use Swift 5.10 warnings-as-errors.", scope: .project, workspacePath: "/demo", isEnabled: true),
            AIMemoryItem(content: "Keep Core files Foundation-only.", scope: .project, workspacePath: "/demo", isEnabled: true)
        ]
        let mergedSecond = AIMemoryCore.mergeIntoRulesMarkdown(
            existing: mergedFirst,
            projectMemories: updatedProjectMemories
        )
        precondition(mergedSecond.components(separatedBy: AIMemoryCore.rulesMarkerStart).count == 2)
        precondition(mergedSecond.components(separatedBy: AIMemoryCore.rulesMarkerEnd).count == 2)
        precondition(mergedSecond.contains("User prose outside managed block must survive."))
        precondition(mergedSecond.contains("- Keep Core files Foundation-only."))
        precondition(!mergedSecond.contains("Keep Core tests Foundation-only and Linux-safe."))

        let parsedRules = AIMemoryCore.parseRulesMarkdown(mergedSecond)
        precondition(parsedRules.contains("Keep functions focused and modular."))
        precondition(parsedRules.contains("Use Swift 5.10 warnings-as-errors."))
        precondition(parsedRules.contains("Keep Core files Foundation-only."))
        precondition(!parsedRules.contains("Ignored bullet inside code fence"))

        // 3. Deep Chat Search & Markdown Export Core
        let vietnameseLongText =
            String(repeating: "khoi dau ", count: 8)
            + "Đồng bộ dữ liệu địa chỉ máy chủ thành công "
            + String(repeating: "ket thuc ", count: 8)
        let viExcerpt = AIChatHistorySearchCore.makeExcerpt(
            text: vietnameseLongText,
            query: "dong bo du lieu dia chi",
            maxLength: 64
        )
        precondition(viExcerpt != nil)
        if let excerpt = viExcerpt {
            precondition(excerpt.hasPrefix("…") && excerpt.hasSuffix("…"))
            precondition(excerpt.count <= 64)
            precondition(excerpt.contains("Đồng bộ"))
        }
        let upperDExcerpt = AIChatHistorySearchCore.makeExcerpt(
            text: "Kiểm tra đường dẫn địa chỉ",
            query: "ĐỊA CHỈ",
            maxLength: 64
        )
        precondition(upperDExcerpt == "Kiểm tra đường dẫn địa chỉ")
        precondition(AIChatHistorySearchCore.makeExcerpt(text: "Hello Swift", query: "not-present") == nil)

        let exportTime = Date(timeIntervalSince1970: 1_760_000_000)
        let exportedMarkdown = AIChatHistorySearchCore.exportSessionMarkdown(
            title: "Swift Task Guide",
            modelName: "gpt-5.2",
            messages: [
                AIChatExportMessage(
                    role: "user",
                    text: "How do I cancel a Swift Task?",
                    timestamp: exportTime
                ),
                AIChatExportMessage(
                    role: "assistant",
                    text: "Use `task.cancel()`:\n```swift\nlet task = Task { try await work() }\ntask.cancel()\n```",
                    timestamp: exportTime.addingTimeInterval(12),
                    modelLabel: "gpt-5.2",
                    citations: [
                        AIWebSearchResult(
                            title: "Swift Concurrency Docs",
                            url: "https://swift.org/concurrency",
                            snippet: "Structured concurrency and cancellation."
                        )
                    ]
                )
            ]
        )
        precondition(exportedMarkdown.contains("# Swift Task Guide"))
        precondition(exportedMarkdown.contains("- Model: `gpt-5.2`"))
        precondition(exportedMarkdown.contains("### Assistant (`gpt-5.2`)"))
        precondition(exportedMarkdown.contains("```swift"))
        precondition(exportedMarkdown.contains("[Swift Concurrency Docs](https://swift.org/concurrency) — swift.org"))

        let safeTraversalFilename = AIChatHistorySearchCore.safeExportFilename(title: "../../evil/../../etc/passwd")
        precondition(!safeTraversalFilename.contains(".."))
        precondition(!safeTraversalFilename.contains("/"))
        precondition(!safeTraversalFilename.contains("\\"))
        precondition(safeTraversalFilename.hasSuffix(".md"))
        precondition(safeTraversalFilename == "evil-etc-passwd.md")
        precondition(AIChatHistorySearchCore.safeExportFilename(title: "Đánh giá hiệu năng 3012!") == "danh-gia-hieu-nang-3012.md")
        precondition(AIChatHistorySearchCore.safeExportFilename(title: "../../../") == "chat-export.md")

        // 4. Quota-Aware Smart Fallback Core
        precondition(AIQuotaFallbackCore.isQuotaOrRateLimitError("HTTP 429 Too Many Requests"))
        precondition(AIQuotaFallbackCore.isQuotaOrRateLimitError("Error: insufficient_quota exceeded"))
        precondition(AIQuotaFallbackCore.isQuotaOrRateLimitError("Rate limit reached, retry-after 30s"))
        precondition(AIQuotaFallbackCore.isQuotaOrRateLimitError("Hết hạn mức phiên"))
        precondition(!AIQuotaFallbackCore.isQuotaOrRateLimitError("HTTP 500 Internal Server Error"))
        precondition(!AIQuotaFallbackCore.isQuotaOrRateLimitError("Error code 4290 failed"))

        let activeBizID = UUID()
        let backupBizID = UUID()
        let backupPersonalID = UUID()
        let saturatedBizID = UUID()
        let unreadyBizID = UUID()

        let mixedCandidates: [AIQuotaFallbackCandidate] = [
            AIQuotaFallbackCandidate(
                profileID: activeBizID,
                displayName: "Active Biz",
                modelID: "gpt-5.2",
                isBusiness: true,
                isFreeTier: false,
                usedFraction: 0.98,
                isReady: true
            ),
            AIQuotaFallbackCandidate(
                profileID: backupPersonalID,
                displayName: "Personal Free",
                modelID: "kilo-auto/free",
                isBusiness: false,
                isFreeTier: true,
                usedFraction: 0.05,
                isReady: true
            ),
            AIQuotaFallbackCandidate(
                profileID: backupBizID,
                displayName: "Backup Biz",
                modelID: "claude-sonnet-4",
                isBusiness: true,
                isFreeTier: false,
                usedFraction: 0.40,
                isReady: true
            ),
            AIQuotaFallbackCandidate(
                profileID: saturatedBizID,
                displayName: "Saturated Biz",
                modelID: "gpt-5.1",
                isBusiness: true,
                isFreeTier: false,
                usedFraction: 0.90,
                isReady: true
            ),
            AIQuotaFallbackCandidate(
                profileID: unreadyBizID,
                displayName: "Unready Biz",
                modelID: "gpt-5.1",
                isBusiness: true,
                isFreeTier: false,
                usedFraction: 0.01,
                isReady: false
            )
        ]

        precondition(
            AIQuotaFallbackCore.recommendFallback(
                activeProfileID: activeBizID,
                activeIsBusiness: true,
                activeUsedFraction: 0.50,
                errorText: nil,
                candidates: mixedCandidates,
                isVietnamese: false
            ) == nil
        )

        let sameBoundaryRec = AIQuotaFallbackCore.recommendFallback(
            activeProfileID: activeBizID,
            activeIsBusiness: true,
            activeUsedFraction: 0.95,
            errorText: nil,
            candidates: mixedCandidates,
            isVietnamese: false
        )
        precondition(sameBoundaryRec != nil)
        precondition(sameBoundaryRec?.targetProfileID == backupBizID)
        precondition(sameBoundaryRec?.crossesBusinessBoundary == false)

        let personalOnlyCandidates = mixedCandidates.filter { $0.profileID != backupBizID }
        let crossBoundaryRec = AIQuotaFallbackCore.recommendFallback(
            activeProfileID: activeBizID,
            activeIsBusiness: true,
            activeUsedFraction: 0.20,
            errorText: "HTTP 429 Too Many Requests",
            candidates: personalOnlyCandidates,
            isVietnamese: true
        )
        precondition(crossBoundaryRec != nil)
        precondition(crossBoundaryRec?.targetProfileID == backupPersonalID)
        precondition(crossBoundaryRec?.crossesBusinessBoundary == true)

        // Personal -> Business must also flag crossesBusinessBoundary == true
        let personalToBizRec = AIQuotaFallbackCore.recommendFallback(
            activeProfileID: backupPersonalID,
            activeIsBusiness: false,
            activeUsedFraction: 0.96,
            errorText: nil,
            candidates: [
                AIQuotaFallbackCandidate(
                    profileID: backupPersonalID,
                    displayName: "Personal Active",
                    modelID: "kilo-auto/free",
                    isBusiness: false,
                    isFreeTier: true,
                    usedFraction: 0.96,
                    isReady: true
                ),
                AIQuotaFallbackCandidate(
                    profileID: backupBizID,
                    displayName: "Org Alpha Biz",
                    modelID: "claude-sonnet-4",
                    isBusiness: true,
                    isFreeTier: false,
                    usedFraction: 0.25,
                    isReady: true,
                    isolationBoundaryID: "org-alpha"
                )
            ],
            isVietnamese: false
        )
        precondition(personalToBizRec != nil)
        precondition(personalToBizRec?.targetProfileID == backupBizID)
        precondition(personalToBizRec?.crossesBusinessBoundary == true)

        // Distinct Business Org A -> Business Org B must flag crossesBusinessBoundary == true,
        // and same Business Org A must be preferred over lower-utilization Org B.
        let orgABackupID = UUID()
        let orgBBackupID = UUID()
        let orgAlphaCandidates: [AIQuotaFallbackCandidate] = [
            AIQuotaFallbackCandidate(
                profileID: activeBizID,
                displayName: "Org Alpha Primary",
                modelID: "gpt-5.2",
                isBusiness: true,
                isFreeTier: false,
                usedFraction: 0.98,
                isReady: true,
                isolationBoundaryID: "org-alpha"
            ),
            AIQuotaFallbackCandidate(
                profileID: orgBBackupID,
                displayName: "Org Beta Backup",
                modelID: "gpt-5.2",
                isBusiness: true,
                isFreeTier: false,
                usedFraction: 0.05,
                isReady: true,
                isolationBoundaryID: "org-beta"
            ),
            AIQuotaFallbackCandidate(
                profileID: orgABackupID,
                displayName: "Org Alpha Backup",
                modelID: "claude-sonnet-4",
                isBusiness: true,
                isFreeTier: false,
                usedFraction: 0.45,
                isReady: true,
                isolationBoundaryID: "org-alpha"
            )
        ]
        let sameOrgRec = AIQuotaFallbackCore.recommendFallback(
            activeProfileID: activeBizID,
            activeIsBusiness: true,
            activeUsedFraction: 0.98,
            errorText: nil,
            candidates: orgAlphaCandidates,
            isVietnamese: false,
            activeIsolationBoundaryID: "org-alpha"
        )
        precondition(sameOrgRec != nil)
        precondition(sameOrgRec?.targetProfileID == orgABackupID)
        precondition(sameOrgRec?.crossesBusinessBoundary == false)

        let crossOrgRec = AIQuotaFallbackCore.recommendFallback(
            activeProfileID: activeBizID,
            activeIsBusiness: true,
            activeUsedFraction: 0.30,
            errorText: "HTTP 429 rate limit",
            candidates: orgAlphaCandidates.filter { $0.profileID != orgABackupID },
            isVietnamese: false,
            activeIsolationBoundaryID: "org-alpha"
        )
        precondition(crossOrgRec != nil)
        precondition(crossOrgRec?.targetProfileID == orgBBackupID)
        precondition(crossOrgRec?.crossesBusinessBoundary == true)

        // 5. .webSearch Policy Matrix (OnDeviceAgentPolicyEvaluator) & Dynamic Tool Selection
        let secretWebSearch = AgentToolInvocation(
            tool: .webSearch,
            arguments: ["query": "rotate " + fakeGitHubToken + " token"]
        )
        let emptyWebSearch = AgentToolInvocation(
            tool: .webSearch,
            arguments: ["query": "   "]
        )
        for level in AgentPermissionLevel.allCases {
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: secretWebSearch,
                level: level,
                sessionAllowedTools: [.webSearch]
            ) {} else {
                fatalError("Expected secret-containing .webSearch to be denied at level \(level)")
            }
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: emptyWebSearch,
                level: level,
                sessionAllowedTools: [.webSearch]
            ) {} else {
                fatalError("Expected empty .webSearch to be denied at level \(level)")
            }
        }

        let safeWebSearch = AgentToolInvocation(
            tool: .webSearch,
            arguments: ["query": "swift 5.10 async task cancellation"]
        )
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeWebSearch, level: .readOnly) {} else {
            fatalError("Expected .webSearch to be denied at L0")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeWebSearch, level: .askEveryAction) {} else {
            fatalError("Expected .webSearch to require approval at L1")
        }
        precondition(
            OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: safeWebSearch,
                level: .askEveryAction,
                sessionAllowedTools: [.webSearch]
            ) == .allow
        )
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeWebSearch, level: .workspaceSafeAuto) {} else {
            fatalError("Expected .webSearch to require approval at L2 unless session-allowed")
        }
        precondition(
            OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: safeWebSearch,
                level: .workspaceSafeAuto,
                sessionAllowedTools: [.webSearch]
            ) == .allow
        )
        precondition(
            OnDeviceAgentPolicyEvaluator.evaluate(invocation: safeWebSearch, level: .fullAutoGuardrailed) == .allow
        )

        let parsedWebSearch = OnDeviceAgentToolParser.extract(
            from: #"<agent_tool name="web_search" query="swift 5.10 docs" />"#
        )
        precondition(parsedWebSearch.invocations.count == 1)
        precondition(parsedWebSearch.invocations[0].tool == .webSearch)
        precondition(parsedWebSearch.invocations[0].arguments["query"] == "swift 5.10 docs")

        let allToolNamesForWebSearchCheck = AgentToolKind.allCases.filter { $0 != .mcpTool }.map(\.rawValue)
        let planToolSelection = AgentToolkitV3Core.selectDynamicToolNames(
            modeRaw: "plan",
            allToolNames: allToolNamesForWebSearchCheck,
            sshConnected: true,
            isTheosProject: false,
            hasSQLFiles: false,
            liveServerRunning: true,
            hasMergeConflicts: false
        )
        precondition(!planToolSelection.contains("web_search"))

        let agentToolSelection = AgentToolkitV3Core.selectDynamicToolNames(
            modeRaw: "agent",
            allToolNames: allToolNamesForWebSearchCheck,
            sshConnected: false,
            isTheosProject: false,
            hasSQLFiles: false,
            liveServerRunning: false,
            hasMergeConflicts: false
        )
        precondition(agentToolSelection.contains("web_search"))
    }
}
