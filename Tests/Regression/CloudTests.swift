import Foundation

extension CoreRegressionTests {
    static func testV915CloudBootstrapRegressions() {
        // 1. Base URL normalization & SSRF rejection
        precondition(CloudBootstrapCore.normalizedBaseURL(nil) == CloudBootstrapCore.defaultBaseURL)
        precondition(CloudBootstrapCore.normalizedBaseURL("   ") == CloudBootstrapCore.defaultBaseURL)
        precondition(CloudBootstrapCore.normalizedBaseURL("http://api.3012.kaydus.xyz") == CloudBootstrapCore.defaultBaseURL)
        precondition(CloudBootstrapCore.normalizedBaseURL("https://127.0.0.1:8788") == CloudBootstrapCore.defaultBaseURL)
        precondition(CloudBootstrapCore.normalizedBaseURL("https://10.0.0.5/api") == CloudBootstrapCore.defaultBaseURL)
        precondition(CloudBootstrapCore.normalizedBaseURL("https://api.3012.dev///") == "https://api.3012.dev")
        precondition(!CloudBootstrapCore.isValidCustomBaseURL("https://api.3012.dev?x=1"))
        precondition(CloudBootstrapCore.isValidCustomBaseURL("https://api.3012.dev"))

        guard let bootURL = CloudBootstrapCore.bootstrapURL(
            baseURL: "https://api.3012.dev/",
            currentVersion: "9.15.0",
            currentBuild: 57,
            distribution: "sideload"
        ) else {
            fatalError("Expected valid bootstrapURL")
        }
        precondition(bootURL.absoluteString.hasPrefix("https://api.3012.dev/v1/bootstrap?"))
        precondition(bootURL.absoluteString.contains("v=9.15.0"))
        precondition(bootURL.absoluteString.contains("build=57"))
        precondition(bootURL.absoluteString.contains("dist=sideload"))

        // 2. Full 3012 Cloud bootstrap payload parsing (strict Darwin/Linux JSON types + SSRF filter)
        let validJSON = #"""
        {
          "schema_version": 1,
          "source": "3012-cloud",
          "updated_at": "2026-12-16T00:00:00Z",
          "providers": [
            {
              "id": "kilo-gateway",
              "name": "Kilo AI Gateway (Free)",
              "base_url": "https://ai-gateway.kilo.ai/api/v1",
              "signup": "no",
              "signup_requirement": "no",
              "keyless_anonymous": true,
              "anonymous_key": "",
              "verified": true,
              "openai_compatible": true,
              "rate_limit": "200 req/hr",
              "daily_limit": "200 req/hr",
              "models": ["kilo-auto/free", "nvidia/nemotron-3.5-lightning:free"],
              "website": "https://kilo.ai",
              "key_url": "https://kilo.ai"
            },
            {
              "id": "byok-explicit-false",
              "name": "BYOK Explicit False",
              "base_url": "https://api.byok.example/v1",
              "signup": "registration",
              "keyless_anonymous": false,
              "anonymous_key": "",
              "verified": true,
              "openai_compatible": true,
              "models": ["byok/model-1"],
              "website": "https://byok.example",
              "key_url": "https://byok.example/keys"
            },
            {
              "id": "ssrf-bad",
              "name": "Internal Loopback",
              "base_url": "https://127.0.0.1/v1",
              "keyless_anonymous": true,
              "verified": true,
              "openai_compatible": true,
              "models": ["evil/model"]
            }
          ],
          "app_update": {
            "version": "9.16.0",
            "build_number": 58,
            "min_supported_build": 55,
            "force_update": false,
            "update_available": true,
            "changelog_vi": "Cập nhật mới tiếng Việt",
            "changelog_en": "New English release",
            "download_url": "https://github.com/userlethekhoi/3012/releases/latest/download/3012-Unsigned.ipa",
            "release_page_url": "https://github.com/userlethekhoi/3012/releases/latest",
            "sha256": "abc123",
            "published_at": "2026-12-16T00:00:00Z"
          },
          "announcement": {
            "id": "notice-1",
            "title": "Bảo trì ngắn",
            "body": "Hệ thống nâng cấp 5 phút",
            "level": "info",
            "action_label": "Chi tiết",
            "action_url": "https://3012.kaydus.xyz/models"
          },
          "feature_flags": {
            "show_pricing_in_app": false,
            "free_tier_rpm": 20
          }
        }
        """#
        guard let snap = CloudBootstrapCore.parseBootstrapJSON(Data(validJSON.utf8)) else {
            fatalError("Expected CloudBootstrapCore.parseBootstrapJSON to succeed")
        }
        precondition(snap.source == "3012-cloud")
        precondition(snap.providers.count == 2, "SSRF provider must be dropped")
        precondition(snap.providers[0].id == "kilo-gateway" && snap.providers[0].requiresNoKeyOrSignup)
        precondition(snap.providers[1].id == "byok-explicit-false" && !snap.providers[1].isKeylessAnonymous)
        precondition(snap.featureFlags["show_pricing_in_app"] == "false")
        precondition(snap.featureFlags["free_tier_rpm"] == "20")
        precondition(snap.announcement?.id == "notice-1")
        precondition(snap.announcement?.primaryActionURL?.absoluteString == "https://3012.kaydus.xyz/models")

        // 3. Soft update, dismissed build, mandatory min_supported_build, and already-updated checks
        let softDecision = CloudBootstrapCore.evaluateUpdate(
            snapshot: snap,
            currentVersion: "9.15.0",
            currentBuild: 57,
            dismissedBuild: nil
        )
        if case .optional(let info) = softDecision {
            precondition(info.version == "9.16.0" && info.buildNumber == 58)
            precondition(info.localizedChangelog(isVietnamese: true) == "Cập nhật mới tiếng Việt")
            precondition(info.localizedChangelog(isVietnamese: false) == "New English release")
        } else {
            fatalError("Expected optional update for build 57 -> 58")
        }

        let dismissedDecision = CloudBootstrapCore.evaluateUpdate(
            snapshot: snap,
            currentVersion: "9.15.0",
            currentBuild: 57,
            dismissedBuild: 58
        )
        precondition(dismissedDecision == .upToDate, "Dismissed optional build must stay quiet")

        let belowMinDecision = CloudBootstrapCore.evaluateUpdate(
            snapshot: snap,
            currentVersion: "9.12.0",
            currentBuild: 54,
            dismissedBuild: 58
        )
        if case .required(let reqInfo) = belowMinDecision {
            precondition(reqInfo.buildNumber == 58)
        } else {
            fatalError("Expected required update when currentBuild < minSupportedBuild even if dismissed")
        }

        let upToDateDecision = CloudBootstrapCore.evaluateUpdate(
            snapshot: snap,
            currentVersion: "9.16.0",
            currentBuild: 58,
            dismissedBuild: nil
        )
        precondition(upToDateDecision == .upToDate)

        // 4. Darwin NSNumber/CFBoolean strictness + unsafe download URL rejection
        let coercedBadJSON = #"""
        {
          "schema_version": 1,
          "source": "3012-cloud",
          "providers": [],
          "app_update": {
            "version": "9.17.0",
            "build_number": true,
            "min_supported_build": 0,
            "force_update": 1,
            "update_available": 1,
            "download_url": "https://github.com/userlethekhoi/3012/releases/latest",
            "release_page_url": "https://github.com/userlethekhoi/3012/releases/latest"
          }
        }
        """#
        guard let coercedSnap = CloudBootstrapCore.parseBootstrapJSON(Data(coercedBadJSON.utf8)) else {
            fatalError("Expected bootstrap container to parse with rejected app_update")
        }
        precondition(coercedSnap.appUpdate == nil, "build_number: true must NOT coerce to 1 on Darwin")

        let ssrfUpdateJSON = #"""
        {
          "schema_version": 1,
          "source": "3012-cloud",
          "providers": [],
          "app_update": {
            "version": "9.17.0",
            "build_number": 59,
            "min_supported_build": 0,
            "force_update": false,
            "update_available": true,
            "download_url": "http://127.0.0.1/evil.ipa",
            "release_page_url": "javascript:alert(1)"
          }
        }
        """#
        guard let ssrfSnap = CloudBootstrapCore.parseBootstrapJSON(Data(ssrfUpdateJSON.utf8)) else {
            fatalError("Expected bootstrap container to parse with rejected unsafe URL app_update")
        }
        precondition(ssrfSnap.appUpdate == nil, "Update with only unsafe/non-HTTPS URLs must be dropped")

        // 5. Additional hardening: stale forceUpdate / minSupportedBuild > buildNumber / NSNumber bools / template & metadata URLs / invalid schema_version
        let staleForceUpdate = CloudAppUpdateInfo(
            version: "9.15.0",
            buildNumber: 57,
            minSupportedBuild: 60,
            forceUpdate: true,
            updateAvailable: true,
            changelogVI: "Đã cài",
            changelogEN: "Already installed",
            downloadURL: "https://github.com/userlethekhoi/3012/releases/latest",
            releasePageURL: "https://github.com/userlethekhoi/3012/releases/latest",
            sha256: "",
            publishedAt: ""
        )
        let staleForceSnap = CloudBootstrapSnapshot(
            schemaVersion: 1,
            source: "3012-cloud",
            updatedAt: "",
            providers: [],
            appUpdate: staleForceUpdate,
            announcement: nil,
            featureFlags: [:]
        )
        precondition(
            CloudBootstrapCore.evaluateUpdate(
                snapshot: staleForceSnap,
                currentVersion: "9.15.0",
                currentBuild: 57,
                dismissedBuild: nil
            ) == .upToDate,
            "Force update or misconfigured minSupportedBuild > buildNumber must never lock out a user already on buildNumber"
        )

        let coercedFlagsJSON = #"""
        {
          "schema_version": 1,
          "source": "3012-cloud",
          "providers": [],
          "app_update": {
            "version": "9.16.0",
            "build_number": 58,
            "min_supported_build": 0,
            "force_update": 1,
            "update_available": 1,
            "download_url": "https://github.com/userlethekhoi/3012/releases/latest",
            "release_page_url": "https://github.com/userlethekhoi/3012/releases/latest"
          },
          "announcement": {
            "id": "ann-update",
            "title": "Bản mới",
            "body": "Chi tiết",
            "level": "update",
            "action_label": "Mở",
            "action_url": "https://metadata.goog/computeMetadata/v1/"
          }
        }
        """#
        guard let coercedFlagsSnap = CloudBootstrapCore.parseBootstrapJSON(Data(coercedFlagsJSON.utf8)),
              let coercedUpdate = coercedFlagsSnap.appUpdate else {
            fatalError("Expected valid integer build_number update to parse")
        }
        precondition(coercedUpdate.forceUpdate == false, "force_update: 1 must not coerce to true")
        precondition(coercedUpdate.updateAvailable == false, "update_available: 1 must not coerce to true")
        precondition(coercedFlagsSnap.announcement?.level == "update")
        precondition(coercedFlagsSnap.announcement?.actionURL.isEmpty == true, "metadata.goog SSRF URL must be stripped")

        let templateURLUpdateJSON = #"""
        {
          "schema_version": 1,
          "source": "3012-cloud",
          "providers": [],
          "app_update": {
            "version": "9.17.0",
            "build_number": 59,
            "min_supported_build": 0,
            "force_update": true,
            "update_available": true,
            "download_url": "https://example.com/{placeholder}/app.ipa",
            "release_page_url": "https://metadata.goog/releases"
          }
        }
        """#
        guard let templateURLSnap = CloudBootstrapCore.parseBootstrapJSON(Data(templateURLUpdateJSON.utf8)) else {
            fatalError("Expected bootstrap container to parse with rejected template URL update")
        }
        precondition(templateURLSnap.appUpdate == nil, "Template brace URL & metadata.goog URL must be rejected")

        let invalidSchemaVersionJSON = #"{"schema_version": true, "source": "3012-cloud", "providers": []}"#
        precondition(
            CloudBootstrapCore.parseBootstrapJSON(Data(invalidSchemaVersionJSON.utf8)) == nil,
            "Boolean schema_version must be rejected"
        )
    }

    static func testV916CloudAccountAndQuotaRegressions() {
        let clock = Date()
        let attempt = CloudBrowserAttempt(verifier: "v", state: "match", created: clock)
        let grant = String(repeating: "a", count: 48)
        let callbackText = "app3012auth://cloud/callback?code=" + grant + "&state=match"
        precondition(attempt.code(from: URL(string: callbackText)!, now: clock) == grant)
        for invalid in [callbackText + "&state=match", callbackText + "x",
                        callbackText.replacingOccurrences(of: "cloud", with: "other"),
                        callbackText + "#fragment"] {
            precondition(attempt.code(from: URL(string: invalid)!, now: clock) == nil)
        }
        precondition(attempt.code(from: URL(string: callbackText)!, now: clock.addingTimeInterval(360)) == nil)
        let lease = WorkspaceLease(userID: "a", fingerprint: "t", checkedAt: clock)
        precondition(lease.allows(user: "a", tokenID: "t", now: clock))
        precondition(!lease.allows(user: "b", tokenID: "t", now: clock))
        precondition(!lease.allows(user: "a", tokenID: "t", now: clock.addingTimeInterval(604800)))
        precondition(!lease.allows(user: "a", tokenID: "t", now: clock.addingTimeInterval(-1)))

        // 1. Preset & Brand wiring
        precondition(AIProviderPreset.preset(id: CloudAccountCore.cloudPresetID) != nil)
        precondition(AIProviderBrand.provider(CloudAccountCore.cloudPresetID) == .cloud3012)
        precondition(CloudAccountCore.aiGatewayBaseURL(baseURL: nil) == "https://api.3012.kaydus.xyz/v1/ai")
        precondition(CloudAccountCore.aiGatewayBaseURL(baseURL: "http://127.0.0.1:8788") == "https://api.3012.kaydus.xyz/v1/ai")

        // 2. PKCE & OAuth start URL validation
        let pkce = PKCEPair.generate()
        precondition(CloudAccountCore.isValidPKCEChallenge(pkce.challenge))
        precondition(!CloudAccountCore.isValidPKCEChallenge("too-short"))
        precondition(!CloudAccountCore.isValidPKCEChallenge(String(repeating: "a", count: 44) + "!"))
        let ghStart = CloudAccountCore.oauthStartURL(baseURL: nil, provider: .github, codeChallenge: pkce.challenge)
        precondition(ghStart?.absoluteString.hasPrefix("https://api.3012.kaydus.xyz/v1/auth/oauth/github/start?") == true)
        precondition(ghStart?.absoluteString.contains("client=ios") == true)
        precondition(ghStart?.absoluteString.contains("code_challenge=\(pkce.challenge)") == true)
        precondition(CloudAccountCore.oauthStartURL(baseURL: nil, provider: .google, codeChallenge: "bad") == nil)

        // 3. Gateway & Pro Build host guards
        let validGateway = URL(string: "https://api.3012.kaydus.xyz/v1/ai/chat/completions")!
        let wrongPathGateway = URL(string: "https://api.3012.kaydus.xyz/v1/auth/me")!
        let foreignGateway = URL(string: "https://api.openai.com/v1/ai/chat/completions")!
        precondition(CloudAccountCore.isMatchingCloudGatewayURL(validGateway, configuredBaseURL: nil))
        precondition(!CloudAccountCore.isMatchingCloudGatewayURL(wrongPathGateway, configuredBaseURL: nil))
        precondition(!CloudAccountCore.isMatchingCloudGatewayURL(foreignGateway, configuredBaseURL: nil))
        precondition(CloudAccountCore.isOfficialProBuildHost(URL(string: "https://build.kaydus.xyz/v1/builds/cas")!))
        precondition(!CloudAccountCore.isOfficialProBuildHost(URL(string: "https://build.kaydus.xyz:9090/v1/builds")!))
        precondition(!CloudAccountCore.isOfficialProBuildHost(URL(string: "http://build.kaydus.xyz/v1/builds/cas")!))
        precondition(!CloudAccountCore.isOfficialProBuildHost(URL(string: "https://evil.example.com/v1/builds/cas")!))

        // 4. OAuth callback parsing (strict scheme/host/path/code)
        let okCallback = URL(string: "app3012auth://cloud/callback?code=AbCdEfGhIjKlMnOpQrStUvWxYz012345")!
        switch CloudAccountCore.parseOAuthCallbackCode(from: okCallback) {
        case .success(let code):
            precondition(code == "AbCdEfGhIjKlMnOpQrStUvWxYz012345")
        case .failure(let err):
            fatalError("Expected valid callback code, got \(err)")
        }
        let errCallback = URL(string: "app3012auth://cloud/callback?error=access_denied")!
        if case .success = CloudAccountCore.parseOAuthCallbackCode(from: errCallback) {
            fatalError("Expected error callback to fail")
        }
        let badSchemeCallback = URL(string: "https://cloud/callback?code=AbCdEfGhIjKlMnOpQrStUvWxYz012345")!
        if case .success = CloudAccountCore.parseOAuthCallbackCode(from: badSchemeCallback) {
            fatalError("Expected wrong scheme callback to fail")
        }
        let badHostCallback = URL(string: "app3012auth://other/callback?code=AbCdEfGhIjKlMnOpQrStUvWxYz012345")!
        if case .success = CloudAccountCore.parseOAuthCallbackCode(from: badHostCallback) {
            fatalError("Expected wrong host callback to fail")
        }

        // 5. Strict JSON parsing (auth providers, session, quota, models, build token)
        let validProvidersJSON = #"{"email_otp":true,"github_oauth":true,"google_oauth":false,"local_dev_mode":false}"#
        guard let prov = CloudAccountCore.parseAuthProvidersJSON(Data(validProvidersJSON.utf8)) else {
            fatalError("Expected valid auth providers JSON")
        }
        precondition(prov.emailOTP && prov.githubOAuth && !prov.googleOAuth && !prov.localDevMode)
        let coercedProvidersJSON = #"{"email_otp":1,"github_oauth":1}"#
        precondition(CloudAccountCore.parseAuthProvidersJSON(Data(coercedProvidersJSON.utf8)) == nil)

        let sessionJSON = #"""
        {
          "token": "3012_sess_abcdefghijklmnopqrstuvwxyz123456",
          "expires_at": "2027-01-15T00:00:00Z",
          "user": {
            "id": "usr_123",
            "username": "thanhdora",
            "display_name": "ThanhDora",
            "email": "dev@example.com",
            "avatar_url": "http://127.0.0.1/evil.png",
            "role": "admin",
            "credit_microusd": 5250000,
            "plan_id": "plan_pro",
            "plan_slug": "pro",
            "plan_name": "Pro",
            "plan_expires_at": null,
            "priority_build": true
          }
        }
        """#
        guard let sess = CloudAccountCore.parseSessionResponseJSON(Data(sessionJSON.utf8)) else {
            fatalError("Expected valid session payload")
        }
        precondition(sess.user.username == "thanhdora")
        precondition(sess.user.avatarURL.isEmpty, "Non-HTTPS loopback avatar_url must be stripped")
        precondition(sess.user.priorityBuild)
        precondition(sess.user.formattedCreditUSD == "$5.25")
        let badTokenSession = sessionJSON.replacingOccurrences(of: "3012_sess_", with: "invalid_tok_")
        precondition(CloudAccountCore.parseSessionResponseJSON(Data(badTokenSession.utf8)) == nil)

        let quotaJSON = #"""
        {
          "plan": {"id":"plan_starter","slug":"starter","name":"Starter","priority_build":false,"expires_at":"2027-02-01T00:00:00Z"},
          "credit_microusd": 1500000,
          "limits": {
            "rpm": 30, "rph": 400,
            "daily_requests": 300, "monthly_requests": 6000,
            "daily_tokens": 1000000, "weekly_tokens": 5000000, "monthly_tokens": 18000000,
            "max_api_keys": 5, "allowed_tiers": ["free","standard"], "allowed_models": []
          },
          "usage": {
            "day_requests": 42, "month_requests": 500,
            "day_tokens": 120000, "week_tokens": 450000, "month_tokens": 1200000,
            "active_api_keys": 2
          }
        }
        """#
        guard let quota = CloudAccountCore.parseQuotaJSON(Data(quotaJSON.utf8)) else {
            fatalError("Expected valid quota snapshot")
        }
        precondition(quota.dayRequestsRemaining == 258)
        precondition(quota.monthRequestsRemaining == 5500)
        precondition(quota.dayTokensRemaining == 880000)

        // 6. Live telemetry header ingestion
        let rawHeaders: [AnyHashable: Any] = [
            "X-3012-Balance-MicroUSD": "1480000",
            "X-3012-Cost-MicroUSD": "20000",
            "X-3012-Billing-Source": "plan_quota",
            "X-3012-Day-Requests-Remaining": "257",
            "X-3012-Day-Tokens-Remaining": "875000",
            "X-3012-Plan": "starter"
        ]
        let telemetry = CloudAccountCore.parseGatewayTelemetryHeaders(rawHeaders)
        precondition(!telemetry.isEmpty)
        precondition(telemetry.billingSource == "plan_quota")
        let updatedQuota = quota.applyingLiveTelemetry(telemetry)
        precondition(updatedQuota.creditMicroUSD == 1_480_000)
        precondition(updatedQuota.dayRequestsUsed == 43)
        precondition(updatedQuota.dayTokensUsed == 125_000)

        // 7. Gateway models & build token parsing
        let modelsJSON = #"""
        {
          "object": "list",
          "data": [
            {"id":"3012-coding-pro","display_name":"3012 Coding Pro","owned_by":"9router","provider_kind":"ninerouter","tier":"pro","billing_mode":"hybrid","quota_weight_bps":20000,"badge":"2x","context_window":200000,"supports_tools":true,"supports_vision":true},
            {"id":"3012-coding-pro","display_name":"Duplicate","owned_by":"9router"}
          ]
        }
        """#
        let parsedModels = CloudAccountCore.parseGatewayModelsJSON(Data(modelsJSON.utf8))
        precondition(parsedModels.count == 1)
        precondition(parsedModels[0].providerKind == "ninerouter" && parsedModels[0].billingMode == "hybrid" && parsedModels[0].quotaWeightBps == 20000)

        let buildTokJSON = #"{"token":"eyJhbGciOiJIUzI1NiJ9.payload.signature12345","expires_in_sec":900,"header":"X-3012-Pro-Token"}"#
        guard let buildTok = CloudAccountCore.parseBuildTokenJSON(Data(buildTokJSON.utf8)) else {
            fatalError("Expected valid build token payload")
        }
        precondition(buildTok.header == "X-3012-Pro-Token" && buildTok.expiresInSec == 900)
        precondition(CloudAccountCore.formatCompactCount(1_250_000) == "1.2M" || CloudAccountCore.formatCompactCount(1_250_000) == "1.3M")
        precondition(CloudAccountCore.formatCompactCount(42_500) == "42.5K")
    }

    static func testV917ChatHistoryAndCloudHardeningRegressions() {
        // 1. ChatSessionHistoryCore: strict >= 1 user message rule
        precondition(!ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: []))
        precondition(!ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: ["system"]))
        precondition(!ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: ["system", "system"]))
        precondition(!ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: ["assistant"]))
        precondition(ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: ["user"]))
        precondition(ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: [" User "]))
        precondition(ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: ["system", "user", "assistant"]))

        // 2. Live eligibility & history filtering (active session uses live roles, never leaks empty drafts)
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let idEmptyDraft = UUID()
        let idSystemOnly = UUID()
        let idRealOldPinned = UUID()
        let idRealNewest = UUID()
        let idActiveCleared = UUID()
        let idActiveJustSent = UUID()

        let entries: [ChatSessionHistoryEntry] = [
            ChatSessionHistoryEntry(id: idEmptyDraft, workspacePath: "/proj/a", isPinned: false, updatedAt: now.addingTimeInterval(50), messageRoles: []),
            ChatSessionHistoryEntry(id: idSystemOnly, workspacePath: "/proj/a", isPinned: false, updatedAt: now.addingTimeInterval(40), messageRoles: ["system"]),
            ChatSessionHistoryEntry(id: idRealOldPinned, workspacePath: "/proj/a", isPinned: true, updatedAt: now.addingTimeInterval(-3600), messageRoles: ["user", "assistant"]),
            ChatSessionHistoryEntry(id: idRealNewest, workspacePath: "/proj/a", isPinned: false, updatedAt: now.addingTimeInterval(10), messageRoles: ["user"]),
            ChatSessionHistoryEntry(id: idActiveCleared, workspacePath: "/proj/a", isPinned: false, updatedAt: now.addingTimeInterval(20), messageRoles: ["user", "assistant"])
        ]

        // When active session was cleared live (activeRoles == []), it must be excluded from history immediately.
        let filteredWhenCleared = ChatSessionHistoryCore.filterHistoryEligible(
            entries,
            activeSessionID: idActiveCleared,
            activeRoles: []
        )
        precondition(filteredWhenCleared.map(\.id) == [idRealOldPinned, idRealNewest])

        // When an active session stored with [] receives its first live user message, it becomes eligible immediately.
        let liveDraftEntry = ChatSessionHistoryEntry(id: idActiveJustSent, workspacePath: "/proj/a", isPinned: false, updatedAt: now.addingTimeInterval(60), messageRoles: [])
        precondition(ChatSessionHistoryCore.isHistoryEligible(entry: liveDraftEntry, activeSessionID: idActiveJustSent, activeRoles: ["user"]))
        precondition(!ChatSessionHistoryCore.isHistoryEligible(entry: liveDraftEntry, activeSessionID: idActiveJustSent, activeRoles: ["system"]))

        // 3. Persistence pruning: purges abandoned empty drafts & workspacePath == nil ghosts without evicting real history
        var mixedEntries: [ChatSessionHistoryEntry] = []
        var realProjectAIDs: [UUID] = []
        for i in 0..<12 {
            let sid = UUID()
            realProjectAIDs.append(sid)
            mixedEntries.append(ChatSessionHistoryEntry(
                id: sid,
                workspacePath: "/proj/a",
                isPinned: false,
                updatedAt: now.addingTimeInterval(TimeInterval(i * 10)),
                messageRoles: ["user", "assistant"]
            ))
        }
        // Add 10 empty drafts in /proj/a and 5 workspacePath == nil ghosts (including system-only and welcome-only)
        let activeEmptyGhostID = UUID()
        mixedEntries.append(ChatSessionHistoryEntry(id: activeEmptyGhostID, workspacePath: nil, isPinned: false, updatedAt: now.addingTimeInterval(5000), messageRoles: []))
        for i in 0..<10 {
            mixedEntries.append(ChatSessionHistoryEntry(
                id: UUID(),
                workspacePath: "/proj/a",
                isPinned: false,
                updatedAt: now.addingTimeInterval(TimeInterval(1000 + i)),
                messageRoles: i % 2 == 0 ? [] : ["system"]
            ))
        }
        for i in 0..<5 {
            mixedEntries.append(ChatSessionHistoryEntry(
                id: UUID(),
                workspacePath: nil,
                isPinned: false,
                updatedAt: now.addingTimeInterval(TimeInterval(2000 + i)),
                messageRoles: i == 0 ? ["assistant"] : []
            ))
        }
        let realGlobalID = UUID()
        mixedEntries.append(ChatSessionHistoryEntry(
            id: realGlobalID,
            workspacePath: nil,
            isPinned: false,
            updatedAt: now.addingTimeInterval(-100),
            messageRoles: ["user"]
        ))

        let prunedIDs = ChatSessionHistoryCore.pruneForPersistence(
            mixedEntries,
            activeSessionID: activeEmptyGhostID,
            activeRoles: [],
            maxPerProject: 15,
            maxTotal: 60
        )
        precondition(prunedIDs.count == 13, "All 12 real /proj/a sessions + 1 real legacy global session must survive; all 16 empty ghosts must be pruned")
        precondition(!prunedIDs.contains(activeEmptyGhostID), "Even active 0-user-message draft must never be persisted")
        precondition(prunedIDs.contains(realGlobalID))
        for realID in realProjectAIDs {
            precondition(prunedIDs.contains(realID), "Empty drafts must never evict real history")
        }

        // Verify per-project cap enforcement on 20 real sessions (2 pinned + 18 unpinned -> 15 kept)
        var capEntries: [ChatSessionHistoryEntry] = []
        let pinned1 = UUID()
        let pinned2 = UUID()
        capEntries.append(ChatSessionHistoryEntry(id: pinned1, workspacePath: "/proj/cap", isPinned: true, updatedAt: now.addingTimeInterval(-1000), messageRoles: ["user"]))
        capEntries.append(ChatSessionHistoryEntry(id: pinned2, workspacePath: "/proj/cap", isPinned: true, updatedAt: now.addingTimeInterval(-2000), messageRoles: ["user"]))
        for i in 0..<18 {
            capEntries.append(ChatSessionHistoryEntry(
                id: UUID(),
                workspacePath: "/proj/cap",
                isPinned: false,
                updatedAt: now.addingTimeInterval(TimeInterval(i)),
                messageRoles: ["user"]
            ))
        }
        let cappedIDs = ChatSessionHistoryCore.pruneForPersistence(
            capEntries,
            activeSessionID: nil,
            activeRoles: [],
            maxPerProject: 15,
            maxTotal: 60
        )
        precondition(cappedIDs.count == 15)
        precondition(cappedIDs[0] == pinned1 && cappedIDs[1] == pinned2)

        // 4. Timestamp stability (didMessagesChange) & title derivation
        let msgA = UUID()
        let msgB = UUID()
        let fp1 = [ChatMessageFingerprint(id: msgA, roleRaw: "user", text: "Hello")]
        let fp1Copy = [ChatMessageFingerprint(id: msgA, roleRaw: "user", text: "Hello")]
        let fp2 = [
            ChatMessageFingerprint(id: msgA, roleRaw: "user", text: "Hello"),
            ChatMessageFingerprint(id: msgB, roleRaw: "assistant", text: "Hi there")
        ]
        let fp1Edited = [ChatMessageFingerprint(id: msgA, roleRaw: "user", text: "Hello world")]
        precondition(!ChatSessionHistoryCore.didMessagesChange(previous: fp1, current: fp1Copy))
        precondition(!ChatSessionHistoryCore.didMessagesChange(previous: [], current: []))
        precondition(ChatSessionHistoryCore.didMessagesChange(previous: fp1, current: fp2))
        precondition(ChatSessionHistoryCore.didMessagesChange(previous: fp1, current: fp1Edited))
        precondition(ChatSessionHistoryCore.defaultTitle(fromUserTexts: ["   \n  ", "Fix   chat\nsession bug in 3012"]) == "Fix chat session bug in 3012")
        precondition(ChatSessionHistoryCore.defaultTitle(fromUserTexts: ["   "]) == "Phiên mới")

        // 5. CloudAccountCore origin-binding, gateway boundary & GitHub Models host validation
        precondition(!CloudAccountCore.sessionOriginKeychainKey.isEmpty)
        precondition(CloudAccountCore.sessionOriginKeychainKey != CloudAccountCore.sessionTokenKeychainKey)
        precondition(CloudAccountCore.isSameCloudOrigin(nil, "https://api.3012.kaydus.xyz"))
        precondition(CloudAccountCore.isSameCloudOrigin("   ", "https://api.3012.kaydus.xyz"))
        precondition(CloudAccountCore.isSameCloudOrigin("https://API.3012.KAYDUS.XYZ:443/", "https://api.3012.kaydus.xyz"))
        precondition(!CloudAccountCore.isSameCloudOrigin("https://api.3012.kaydus.xyz", "https://custom.cloud.example.com"))
        precondition(!CloudAccountCore.isSameCloudOrigin("https://custom.cloud.example.com", "https://custom.cloud.example.com/sub"))
        precondition(!CloudAccountCore.isSameCloudOrigin("https://custom.cloud.example.com:8443", "https://custom.cloud.example.com"))
        precondition(!CloudAccountCore.isSameCloudOrigin("http://127.0.0.1:8788", "https://custom.cloud.example.com"))
        precondition(!CloudAccountCore.isSameCloudOrigin("http://127.0.0.1:8788", "https://api.3012.kaydus.xyz"))
        precondition(!CloudAccountCore.isSameCloudOrigin("http://evil.example.com", nil))
        precondition(!CloudAccountCore.isSameCloudOrigin("http://127.0.0.1:8788", "http://127.0.0.1:8788"))
        precondition(!CloudAccountCore.isSameCloudOrigin("/", nil))
        precondition(!CloudAccountCore.isSameCloudOrigin("///", "https://api.3012.kaydus.xyz"))

        precondition(CloudAccountCore.isMatchingCloudGatewayBaseURL("https://api.3012.kaydus.xyz/v1/ai", configuredBaseURL: nil))
        precondition(CloudAccountCore.isMatchingCloudGatewayBaseURL("https://api.3012.kaydus.xyz/v1/ai/chat/completions", configuredBaseURL: nil))
        precondition(!CloudAccountCore.isMatchingCloudGatewayBaseURL("https://api.3012.kaydus.xyz/v1/ai-evil/chat", configuredBaseURL: nil))
        precondition(!CloudAccountCore.isMatchingCloudGatewayURL(URL(string: "https://api.3012.kaydus.xyz/v1/ai/../auth/me")!, configuredBaseURL: nil))
        precondition(!CloudAccountCore.isMatchingCloudGatewayURL(URL(string: "https://api.3012.kaydus.xyz/v1/ai/%2e%2e/auth/me")!, configuredBaseURL: nil))
        precondition(!CloudAccountCore.isMatchingCloudGatewayBaseURL("https://api.3012.kaydus.xyz/v1/ai/../auth/me", configuredBaseURL: nil))
        precondition(!CloudAccountCore.isMatchingCloudGatewayBaseURL("https://user:pass@api.3012.kaydus.xyz/v1/ai/chat/completions", configuredBaseURL: nil))
        precondition(CloudAccountCore.isMatchingCloudGatewayBaseURL("https://cloud.myteam.dev/v1/ai", configuredBaseURL: "https://cloud.myteam.dev"))
        precondition(!CloudAccountCore.isMatchingCloudGatewayBaseURL("https://api.3012.kaydus.xyz/v1/ai", configuredBaseURL: "https://cloud.myteam.dev"))
        precondition(!CloudAccountCore.isMatchingCloudGatewayBaseURL("https://evil.example.com/v1/ai", configuredBaseURL: "https://cloud.myteam.dev"))

        precondition(CloudAccountCore.isAllowedGitHubModelsBaseURL("https://models.inference.ai.azure.com"))
        precondition(CloudAccountCore.isAllowedGitHubModelsBaseURL("https://models.inference.ai.azure.com/chat/completions"))
        precondition(CloudAccountCore.isAllowedGitHubModelsBaseURL("https://models.github.ai/inference"))
        precondition(CloudAccountCore.isAllowedGitHubModelsBaseURL("https://MODELS.GITHUB.AI:443/inference"))
        precondition(!CloudAccountCore.isAllowedGitHubModelsBaseURL("http://models.github.ai/inference"))
        precondition(!CloudAccountCore.isAllowedGitHubModelsBaseURL("https://models.github.ai:8443/inference"))
        precondition(!CloudAccountCore.isAllowedGitHubModelsBaseURL("https://models.github.ai.evil.com/v1"))
        precondition(!CloudAccountCore.isAllowedGitHubModelsBaseURL("https://user@models.github.ai/v1"))
        precondition(!CloudAccountCore.isAllowedGitHubModelsBaseURL("https://evil.example.com/v1"))
        precondition(!CloudAccountCore.isAllowedGitHubModelsBaseURL(""))

        // 6. CloudQuotaSnapshot monthly fraction helpers
        let monthlyQuota = CloudQuotaSnapshot(
            planID: "plan_pro",
            planSlug: "pro",
            planName: "Pro",
            planExpiresAt: nil,
            priorityBuild: true,
            creditMicroUSD: 2_500_000,
            rpmLimit: 60,
            rphLimit: 600,
            dailyRequestsLimit: 500,
            monthlyRequestsLimit: 10_000,
            dailyTokensLimit: 2_000_000,
            weeklyTokensLimit: 10_000_000,
            monthlyTokensLimit: 40_000_000,
            dayRequestsUsed: 250,
            monthRequestsUsed: 2_500,
            dayTokensUsed: 500_000,
            weekTokensUsed: 2_000_000,
            monthTokensUsed: 10_000_000,
            activeAPIKeys: 1,
            maxAPIKeys: 5,
            allowedTiers: ["free", "pro"],
            allowedModels: []
        )
        precondition(abs(monthlyQuota.monthRequestUsedFraction - 0.25) < 0.0001)
        precondition(abs(monthlyQuota.monthTokenUsedFraction - 0.25) < 0.0001)
        precondition(abs(max(monthlyQuota.dayRequestUsedFraction, monthlyQuota.dayTokenUsedFraction) - 0.5) < 0.0001)
    }
}
