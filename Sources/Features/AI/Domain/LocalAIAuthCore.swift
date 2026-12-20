import Foundation

// MARK: - Pure-Swift RFC 6234 SHA-256 (Foundation-only for Linux & iOS)

public enum LocalAuthSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    @inline(__always)
    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 &- n))
    }

    public static func hashBytes(_ input: [UInt8]) -> [UInt8] {
        var bytes = input
        let bitLen = UInt64(input.count) &* 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 {
            bytes.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8(truncatingIfNeeded: bitLen >> UInt64(shift)))
        }

        var h0: UInt32 = 0x6a09e667
        var h1: UInt32 = 0xbb67ae85
        var h2: UInt32 = 0x3c6ef372
        var h3: UInt32 = 0xa54ff53a
        var h4: UInt32 = 0x510e527f
        var h5: UInt32 = 0x9b05688c
        var h6: UInt32 = 0x1f83d9ab
        var h7: UInt32 = 0x5be0cd19

        var w = [UInt32](repeating: 0, count: 64)
        var offset = 0
        while offset < bytes.count {
            for i in 0..<16 {
                let base = offset + i * 4
                w[i] = (UInt32(bytes[base]) << 24)
                    | (UInt32(bytes[base + 1]) << 16)
                    | (UInt32(bytes[base + 2]) << 8)
                    | UInt32(bytes[base + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h0
            var b = h1
            var c = h2
            var d = h3
            var e = h4
            var f = h5
            var g = h6
            var h = h7

            for i in 0..<64 {
                let S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = h &+ S1 &+ ch &+ k[i] &+ w[i]
                let S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = S0 &+ maj

                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
            h5 = h5 &+ f
            h6 = h6 &+ g
            h7 = h7 &+ h

            offset += 64
        }

        let words = [h0, h1, h2, h3, h4, h5, h6, h7]
        var digest = [UInt8]()
        digest.reserveCapacity(32)
        for word in words {
            digest.append(UInt8(truncatingIfNeeded: word >> 24))
            digest.append(UInt8(truncatingIfNeeded: word >> 16))
            digest.append(UInt8(truncatingIfNeeded: word >> 8))
            digest.append(UInt8(truncatingIfNeeded: word))
        }
        return digest
    }

    public static func hash(_ data: Data) -> Data {
        Data(hashBytes(Array(data)))
    }

    public static func hexDigest(_ data: Data) -> String {
        hashBytes(Array(data)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Base64URL & Constant-Time Comparison

public enum LocalAuthBase64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ string: String) -> Data? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var base64 = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let maxCount = max(a.count, b.count)
        var diff: UInt8 = a.count == b.count ? 0 : 1
        for idx in 0..<maxCount {
            let av: UInt8 = idx < a.count ? a[idx] : 0
            let bv: UInt8 = idx < b.count ? b[idx] : 0
            diff |= (av ^ bv)
        }
        return diff == 0
    }
}

// MARK: - RFC 7636 PKCE Pair

public struct PKCEPair: Equatable, Sendable {
    public let verifier: String
    public let challenge: String
    public let state: String

    public init(verifier: String, challenge: String, state: String) {
        self.verifier = verifier
        self.challenge = challenge
        self.state = state
    }

    public static func challenge(forVerifier verifier: String) -> String {
        LocalAuthBase64URL.encode(LocalAuthSHA256.hash(Data(verifier.utf8)))
    }

    public static func generate() -> PKCEPair {
        var rng = SystemRandomNumberGenerator()
        var verifierBytes = [UInt8](repeating: 0, count: 32)
        for i in verifierBytes.indices {
            verifierBytes[i] = UInt8.random(in: UInt8.min...UInt8.max, using: &rng)
        }
        var stateBytes = [UInt8](repeating: 0, count: 24)
        for i in stateBytes.indices {
            stateBytes[i] = UInt8.random(in: UInt8.min...UInt8.max, using: &rng)
        }
        let verifier = LocalAuthBase64URL.encode(Data(verifierBytes))
        let challenge = Self.challenge(forVerifier: verifier)
        let state = LocalAuthBase64URL.encode(Data(stateBytes))
        return PKCEPair(verifier: verifier, challenge: challenge, state: state)
    }
}

// MARK: - OAuth Endpoints & Callback Validation

public struct OAuthCallbackResult: Equatable, Sendable {
    public let code: String
    public let state: String?

    public init(code: String, state: String?) {
        self.code = code
        self.state = state
    }
}

public enum LocalOAuthError: LocalizedError, Equatable, Sendable {
    case invalidCallbackURL
    case unexpectedScheme(expected: String, actual: String)
    case unexpectedHostOrPath(String)
    case providerError(code: String, description: String?)
    case stateMismatch
    case missingAuthorizationCode
    case invalidJWT
    case tokenExchangeFailed(String)
    case refreshFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidCallbackURL:
            return localizedLocalAIAuthCore("Callback URL không hợp lệ", "Invalid OAuth callback URL.")
        case .unexpectedScheme(let expected, let actual):
            return localizedLocalAIAuthCore("Scheme callback không khớp (cần \(expected), nhận \(actual)).", "Unexpected callback scheme. Expected {0}, received {1}.", values: ["\(expected)", "\(actual)"])
        case .unexpectedHostOrPath(let detail):
            return localizedLocalAIAuthCore("Callback host/path không hợp lệ: \(detail)", "Invalid callback host or path: {0}", values: ["\(detail)"])
        case .providerError(let code, let desc):
            if let desc, !desc.isEmpty {
                return localizedLocalAIAuthCore("Nhà cung cấp từ chối đăng nhập (\(code)): \(desc)", "Sign-in denied by provider ({0}): {1}", values: ["\(code)", "\(desc)"])
            }
            return localizedLocalAIAuthCore("Nhà cung cấp từ chối đăng nhập: \(code)", "Sign-in denied by provider: {0}", values: ["\(code)"])
        case .stateMismatch:
            return localizedLocalAIAuthCore("OAuth state không khớp (chặn CSRF). Vui lòng thử đăng nhập lại.", "OAuth state mismatch. The request was blocked to prevent CSRF. Please sign in again.")
        case .missingAuthorizationCode:
            return localizedLocalAIAuthCore("Không nhận được mã xác thực (authorization code) từ nhà cung cấp.", "The provider did not return an authorization code.")
        case .invalidJWT:
            return localizedLocalAIAuthCore("Token JWT không hợp lệ.", "Invalid JWT.")
        case .tokenExchangeFailed(let detail):
            return localizedLocalAIAuthCore("Đổi OAuth token thất bại: \(detail)", "OAuth token exchange failed: {0}", values: ["\(detail)"])
        case .refreshFailed(let detail):
            return localizedLocalAIAuthCore("Làm mới phiên đăng nhập thất bại: \(detail)", "Failed to refresh session: {0}", values: ["\(detail)"])
        case .cancelled:
            return localizedLocalAIAuthCore("Đã huỷ đăng nhập.", "Sign-in cancelled.")
        }
    }
}

public enum LocalOAuthEndpoints {
    public static let openAICodexClientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    public static let openAICodexDefaultPort: UInt16 = 1455
    public static let openAICodexCallbackPath = "/auth/callback"
    public static let openAIDeviceRedirectURI = "https://auth.openai.com/deviceauth/callback"

    public static let customURLScheme = "app3012auth"
    public static let openRouterCallbackHost = "openrouter-callback"
    public static let openRouterDefaultCallbackURL = "app3012auth://openrouter-callback"
    public static let loopbackDoneRedirectURL = "app3012auth://loopback-done"

    public static let githubCopilotClientID = "Iv1.b507a08c87ecfe98"
    public static let anthropicOAuthClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    public static func openRouterAuthorizeURL(callbackURL: String, codeChallenge: String) -> URL? {
        let trimmedCallback = callbackURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedChallenge = codeChallenge.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCallback.isEmpty, !trimmedChallenge.isEmpty else { return nil }
        var comps = URLComponents(string: "https://openrouter.ai/auth")
        comps?.queryItems = [
            URLQueryItem(name: "callback_url", value: trimmedCallback),
            URLQueryItem(name: "code_challenge", value: trimmedChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        return comps?.url
    }

    public static func chatGPTAuthorizeURL(
        redirectURI: String,
        codeChallenge: String,
        state: String,
        workspaceHint: String? = nil,
        forceLogin: Bool = false
    ) -> URL? {
        let trimmedRedirect = redirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedChallenge = codeChallenge.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedState = state.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRedirect.isEmpty, !trimmedChallenge.isEmpty, !trimmedState.isEmpty else { return nil }

        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: openAICodexClientID),
            URLQueryItem(name: "redirect_uri", value: trimmedRedirect),
            URLQueryItem(name: "scope", value: "openid profile email offline_access"),
            URLQueryItem(name: "code_challenge", value: trimmedChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: trimmedState),
            URLQueryItem(name: "id_token_add_organizations", value: "true"),
            URLQueryItem(name: "codex_cli_simplified_flow", value: "true")
        ]

        let cleanHint = workspaceHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        if forceLogin || (cleanHint?.isEmpty == false) {
            queryItems.append(URLQueryItem(name: "prompt", value: "login"))
        }
        if let cleanHint, !cleanHint.isEmpty {
            queryItems.append(URLQueryItem(name: "allowed_workspace_id", value: cleanHint))
        }

        var comps = URLComponents(string: "https://auth.openai.com/oauth/authorize")
        comps?.queryItems = queryItems
        return comps?.url
    }

    public static func googleAuthorizeURL(
        clientID: String,
        redirectURI: String,
        codeChallenge: String,
        state: String
    ) -> URL? {
        let cleanClient = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRedirect = redirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanChallenge = codeChallenge.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanState = state.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanClient.isEmpty, !cleanRedirect.isEmpty, !cleanChallenge.isEmpty, !cleanState.isEmpty else { return nil }

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        comps?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: cleanClient),
            URLQueryItem(name: "redirect_uri", value: cleanRedirect),
            URLQueryItem(name: "scope", value: "openid email profile https://www.googleapis.com/auth/generative-language.retriever"),
            URLQueryItem(name: "code_challenge", value: cleanChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: cleanState),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]
        return comps?.url
    }

    public static func anthropicAuthorizeURL(
        redirectURI: String,
        codeChallenge: String,
        state: String
    ) -> URL? {
        let cleanRedirect = redirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanChallenge = codeChallenge.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanState = state.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRedirect.isEmpty, !cleanChallenge.isEmpty, !cleanState.isEmpty else { return nil }

        var comps = URLComponents(string: "https://claude.ai/oauth/authorize")
        comps?.queryItems = [
            URLQueryItem(name: "code", value: "true"),
            URLQueryItem(name: "client_id", value: anthropicOAuthClientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: cleanRedirect),
            URLQueryItem(name: "scope", value: "org:create_api_key user:profile user:inference"),
            URLQueryItem(name: "code_challenge", value: cleanChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: cleanState)
        ]
        return comps?.url
    }

    public static func parseOAuthCallback(
        url: URL,
        expectedScheme: String,
        expectedState: String?,
        expectedHost: String? = nil,
        expectedPath: String? = nil
    ) throws -> OAuthCallbackResult {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw LocalOAuthError.invalidCallbackURL
        }
        let actualScheme = (comps.scheme ?? "").lowercased()
        let normalizedExpectedScheme = expectedScheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !actualScheme.isEmpty, actualScheme == normalizedExpectedScheme else {
            throw LocalOAuthError.unexpectedScheme(expected: normalizedExpectedScheme, actual: actualScheme)
        }

        if let expectedHost, !expectedHost.isEmpty {
            let actualHost = (comps.host ?? "").lowercased()
            let targetHost = expectedHost.lowercased()
            let loopbackHosts: Set<String> = ["127.0.0.1", "localhost"]
            let hostsMatch = (actualHost == targetHost)
                || (loopbackHosts.contains(actualHost) && loopbackHosts.contains(targetHost))
            guard hostsMatch else {
                throw LocalOAuthError.unexpectedHostOrPath("expected host '\(targetHost)', got '\(actualHost)'")
            }
        }

        if let expectedPath, !expectedPath.isEmpty {
            let normalizedActual = comps.path.hasSuffix("/") && comps.path.count > 1
                ? String(comps.path.dropLast())
                : comps.path
            let normalizedTarget = expectedPath.hasSuffix("/") && expectedPath.count > 1
                ? String(expectedPath.dropLast())
                : expectedPath
            guard normalizedActual == normalizedTarget else {
                throw LocalOAuthError.unexpectedHostOrPath("expected path '\(normalizedTarget)', got '\(normalizedActual)'")
            }
        }

        let items = comps.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }

        if let errCode = queryValue("error")?.trimmingCharacters(in: .whitespacesAndNewlines), !errCode.isEmpty {
            let errDesc = queryValue("error_description")?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw LocalOAuthError.providerError(code: errCode, description: errDesc)
        }

        let receivedState = queryValue("state")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let expectedState, !expectedState.isEmpty {
            guard let receivedState,
                  !receivedState.isEmpty,
                  LocalAuthBase64URL.constantTimeEqual(receivedState, expectedState) else {
                throw LocalOAuthError.stateMismatch
            }
        }

        guard let rawCode = queryValue("code")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCode.isEmpty,
              rawCode.count <= 4096 else {
            throw LocalOAuthError.missingAuthorizationCode
        }

        return OAuthCallbackResult(code: rawCode, state: receivedState)
    }

    public static func trustedVerificationURL(_ raw: String, allowedHosts: Set<String>, requiredPathPrefix: String = "/") -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\\"),
              let url = URL(string: trimmed),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host),
              url.user == nil,
              url.password == nil,
              url.fragment == nil,
              url.port == nil || url.port == 443 else {
            return nil
        }
        let encodedPath = components.percentEncodedPath
        let lowerEncodedPath = encodedPath.lowercased()
        guard !encodedPath.contains(".."),
              !lowerEncodedPath.contains("%2e"),
              !encodedPath.contains("\\"),
              !lowerEncodedPath.contains("%5c"),
              url.standardized.path.hasPrefix(requiredPathPrefix) else {
            return nil
        }
        return url
    }
}

// MARK: - Personal <-> Business Workspace Isolation Models

public enum WorkspaceClassification: String, Codable, Equatable, Hashable, Sendable {
    case personal
    case business
    case edu

    public var badgeLabel: String {
        switch self {
        case .personal: return "Personal"
        case .business: return "Business"
        case .edu: return "Edu"
        }
    }

    public var badgeColorName: String {
        switch self {
        case .personal: return "green"
        case .business: return "blue"
        case .edu: return "purple"
        }
    }

    public static func classify(
        planType: String?,
        isPersonalFlag: Bool? = nil,
        structure: String? = nil
    ) -> WorkspaceClassification {
        let lowPlan = (planType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowStruct = (structure ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if lowPlan.hasPrefix("edu") || lowPlan.contains("education") || lowStruct.contains("edu") {
            return .edu
        }
        let businessTokens = ["team", "business", "enterprise", "ent26", "self_serve_business", "workspace", "org"]
        if businessTokens.contains(where: { lowPlan.contains($0) }) || lowStruct == "workspace" || lowStruct == "organization" || lowStruct == "team" {
            return .business
        }
        if isPersonalFlag == false {
            return .business
        }
        return .personal
    }
}

public struct LocalChatGPTWorkspace: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var planType: String
    public var classification: WorkspaceClassification
    public var isDeactivated: Bool

    public init(
        id: String,
        name: String,
        planType: String,
        classification: WorkspaceClassification,
        isDeactivated: Bool = false
    ) {
        self.id = id
        self.name = name
        self.planType = planType
        self.classification = classification
        self.isDeactivated = isDeactivated
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, planType, classification, isDeactivated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPlanType = try c.decodeIfPresent(String.self, forKey: .planType) ?? ""
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        planType = decodedPlanType
        classification = try c.decodeIfPresent(WorkspaceClassification.self, forKey: .classification)
            ?? WorkspaceClassification.classify(planType: decodedPlanType)
        isDeactivated = try c.decodeIfPresent(Bool.self, forKey: .isDeactivated) ?? false
    }

    public var shortID: String {
        let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.count <= 10 { return clean }
        let suffix = String(clean.suffix(4))
        if clean.hasPrefix("acct_") {
            return "acct_…\(suffix)"
        }
        if clean.hasPrefix("org-") {
            return "org-…\(suffix)"
        }
        return "\(String(clean.prefix(4)))…\(suffix)"
    }

    public var planDisplayName: String {
        let low = planType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch low {
        case "plus": return "Plus"
        case "pro", "prolite", "promax": return "Pro"
        case "free": return "Free"
        case "team": return "Team"
        case "business", "self_serve_business_prolite", "self_serve_business_usage_based": return "Business"
        case "enterprise", "ent26", "enterprise_cbp_automation", "enterprise_cbp_usage_based": return "Enterprise"
        case "edu", "edu_plus", "edu_pro": return "Edu"
        case "": return classification == .personal ? "Personal" : classification.badgeLabel
        default: return planType
        }
    }

    public var displayTitle: String {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch classification {
        case .personal:
            let plan = planDisplayName
            if !cleanName.isEmpty && cleanName.caseInsensitiveCompare("Personal") != .orderedSame && cleanName.caseInsensitiveCompare(plan) != .orderedSame {
                return "Personal • \(cleanName) (\(plan))"
            }
            return "Personal • \(plan)"
        case .business:
            let label = cleanName.isEmpty ? "Workspace" : cleanName
            return "Business • \(label) (\(shortID))"
        case .edu:
            let label = cleanName.isEmpty ? "Workspace" : cleanName
            return "Edu • \(label) (\(shortID))"
        }
    }
}

public enum LocalAIAccountKind: String, Codable, Equatable, Hashable, CaseIterable, Identifiable, Sendable {
    case chatgptLocal
    case githubCopilot
    case openRouterOAuth
    case googleGemini
    case anthropicClaude

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chatgptLocal: return "ChatGPT (Local iPhone)"
        case .githubCopilot: return "GitHub Copilot"
        case .openRouterOAuth: return "OpenRouter"
        case .googleGemini: return "Google Gemini"
        case .anthropicClaude: return "Anthropic Claude"
        }
    }

    public var brandID: String? {
        switch self {
        case .chatgptLocal: return "openai"
        case .githubCopilot: return nil
        case .openRouterOAuth: return "openrouter"
        case .googleGemini: return "gemini"
        case .anthropicClaude: return "claude"
        }
    }
}

/// Non-secret account metadata persisted in UserDefaults.
/// ALL OAuth access tokens, refresh tokens, Copilot session tokens, and API keys live strictly in KeychainVault.
public struct LocalAIAccountRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var kind: LocalAIAccountKind
    public var email: String
    public var displayName: String
    public var planLabel: String
    public var workspaces: [LocalChatGPTWorkspace]
    public var selectedWorkspaceID: String?
    public var tokenExpiresAt: Date?
    public var lastRefreshedAt: Date?
    public var customOAuthClientID: String?

    public init(
        id: UUID = UUID(),
        kind: LocalAIAccountKind,
        email: String = "",
        displayName: String = "",
        planLabel: String = "",
        workspaces: [LocalChatGPTWorkspace] = [],
        selectedWorkspaceID: String? = nil,
        tokenExpiresAt: Date? = nil,
        lastRefreshedAt: Date? = nil,
        customOAuthClientID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.email = email
        self.displayName = displayName
        self.planLabel = planLabel
        self.workspaces = workspaces
        self.selectedWorkspaceID = selectedWorkspaceID
        self.tokenExpiresAt = tokenExpiresAt
        self.lastRefreshedAt = lastRefreshedAt
        self.customOAuthClientID = customOAuthClientID
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, email, displayName, planLabel, workspaces
        case selectedWorkspaceID, tokenExpiresAt, lastRefreshedAt, customOAuthClientID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(LocalAIAccountKind.self, forKey: .kind) ?? .chatgptLocal
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        planLabel = try c.decodeIfPresent(String.self, forKey: .planLabel) ?? ""
        workspaces = try c.decodeIfPresent([LocalChatGPTWorkspace].self, forKey: .workspaces) ?? []
        selectedWorkspaceID = try c.decodeIfPresent(String.self, forKey: .selectedWorkspaceID)
        tokenExpiresAt = try c.decodeIfPresent(Date.self, forKey: .tokenExpiresAt)
        lastRefreshedAt = try c.decodeIfPresent(Date.self, forKey: .lastRefreshedAt)
        customOAuthClientID = try c.decodeIfPresent(String.self, forKey: .customOAuthClientID)
    }

    public var activeWorkspace: LocalChatGPTWorkspace? {
        guard let selectedWorkspaceID else { return workspaces.first }
        return workspaces.first(where: { $0.id == selectedWorkspaceID })
    }

    public func isTokenExpiringSoon(now: Date = Date(), leewaySeconds: TimeInterval = 120) -> Bool {
        guard let expiresAt = tokenExpiresAt else { return false }
        return now.addingTimeInterval(leewaySeconds) >= expiresAt
    }
}

// MARK: - Strict JSON Helpers (Darwin & Linux Safe)

private enum LocalAuthStrictJSON {
    static func isJSONBool(_ value: Any) -> Bool {
        #if os(Linux)
        return value is Bool
        #else
        if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
            return true
        }
        return false
        #endif
    }

    static func strictJSONBool(_ value: Any?) -> Bool? {
        guard let value, !(value is NSNull), isJSONBool(value) else { return nil }
        return value as? Bool
    }

    static func strictJSONInt(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull), !isJSONBool(value) else { return nil }
        if let i = value as? Int { return i }
        if let i64 = value as? Int64 { return Int(exactly: i64) }
        if let u64 = value as? UInt64 { return Int(exactly: u64) }
        return nil
    }

    static func strictJSONDouble(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull), !isJSONBool(value) else { return nil }
        if let d = value as? Double { return d.isFinite ? d : nil }
        if let i = value as? Int { return Double(i) }
        if let i64 = value as? Int64 { return Double(i64) }
        if let u64 = value as? UInt64 { return Double(u64) }
        if let n = value as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        return nil
    }
}

// MARK: - JWT Payload Decoder

public struct LocalJWTClaims: Equatable, Sendable {
    public let email: String?
    public let name: String?
    public let subject: String?
    public let expiresAt: Date?
    public let chatGPTPlanType: String?
    public let chatGPTAccountID: String?
    public let chatGPTUserID: String?
    public let organizations: [LocalChatGPTWorkspace]

    public init(
        email: String?,
        name: String?,
        subject: String?,
        expiresAt: Date?,
        chatGPTPlanType: String?,
        chatGPTAccountID: String?,
        chatGPTUserID: String?,
        organizations: [LocalChatGPTWorkspace]
    ) {
        self.email = email
        self.name = name
        self.subject = subject
        self.expiresAt = expiresAt
        self.chatGPTPlanType = chatGPTPlanType
        self.chatGPTAccountID = chatGPTAccountID
        self.chatGPTUserID = chatGPTUserID
        self.organizations = organizations
    }

    public static func decodeJWT(_ token: String) -> LocalJWTClaims? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        guard let payloadData = LocalAuthBase64URL.decode(String(parts[1])),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return nil
        }

        let profileNS = json["https://api.openai.com/profile"] as? [String: Any]
        let authNS = json["https://api.openai.com/auth"] as? [String: Any]

        let email = nonEmptyString(json["email"]) ?? nonEmptyString(profileNS?["email"])
        let name = nonEmptyString(json["name"]) ?? nonEmptyString(profileNS?["name"])
        let subject = nonEmptyString(json["sub"])

        let expiresAt: Date? = {
            if let expInt = LocalAuthStrictJSON.strictJSONInt(json["exp"]), expInt > 0 {
                return Date(timeIntervalSince1970: Double(expInt))
            }
            if let expNum = LocalAuthStrictJSON.strictJSONDouble(json["exp"]), expNum > 0 {
                return Date(timeIntervalSince1970: expNum)
            }
            return nil
        }()

        let planType = nonEmptyString(authNS?["chatgpt_plan_type"]) ?? nonEmptyString(json["chatgpt_plan_type"])
        let accountID = nonEmptyString(authNS?["chatgpt_account_id"]) ?? nonEmptyString(json["chatgpt_account_id"])
        let userID = nonEmptyString(authNS?["chatgpt_user_id"]) ?? nonEmptyString(json["chatgpt_user_id"])

        var workspaces: [LocalChatGPTWorkspace] = []
        var seenIDs = Set<String>()

        if let rawOrgs = authNS?["organizations"] as? [[String: Any]] {
            for org in rawOrgs {
                guard let orgID = nonEmptyString(org["id"]), !seenIDs.contains(orgID) else { continue }
                seenIDs.insert(orgID)
                let title = nonEmptyString(org["title"]) ?? nonEmptyString(org["name"]) ?? ""
                let isPersonal = LocalAuthStrictJSON.strictJSONBool(org["is_personal"])
                let orgPlan = nonEmptyString(org["plan_type"]) ?? ((isPersonal == true) ? (planType ?? "plus") : "business")
                let structure = nonEmptyString(org["structure"])
                let deactivated = LocalAuthStrictJSON.strictJSONBool(org["is_deactivated"]) ?? false
                let classification = WorkspaceClassification.classify(
                    planType: orgPlan,
                    isPersonalFlag: isPersonal,
                    structure: structure
                )
                workspaces.append(LocalChatGPTWorkspace(
                    id: orgID,
                    name: title,
                    planType: orgPlan,
                    classification: classification,
                    isDeactivated: deactivated
                ))
            }
        }

        if let accountID, !seenIDs.contains(accountID) {
            let classification = WorkspaceClassification.classify(planType: planType)
            let fallbackName = classification == .personal ? "Personal" : "Workspace"
            workspaces.insert(LocalChatGPTWorkspace(
                id: accountID,
                name: fallbackName,
                planType: planType ?? "",
                classification: classification,
                isDeactivated: false
            ), at: 0)
        }

        return LocalJWTClaims(
            email: email,
            name: name,
            subject: subject,
            expiresAt: expiresAt,
            chatGPTPlanType: planType,
            chatGPTAccountID: accountID,
            chatGPTUserID: userID,
            organizations: workspaces
        )
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - ChatGPT accounts/check Response Parser

public enum LocalChatGPTAccountsCheckParser {
    public static func parse(_ data: Data) -> [LocalChatGPTWorkspace] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accountsMap = root["accounts"] as? [String: Any] else {
            return []
        }

        let ordering = (root["account_ordering"] as? [String]) ?? Array(accountsMap.keys).sorted()
        var orderedKeys: [String] = []
        var seen = Set<String>()
        for key in ordering where accountsMap[key] != nil {
            if seen.insert(key).inserted {
                orderedKeys.append(key)
            }
        }
        for key in accountsMap.keys.sorted() where seen.insert(key).inserted {
            orderedKeys.append(key)
        }

        var workspaces: [LocalChatGPTWorkspace] = []
        for key in orderedKeys {
            guard key.lowercased() != "default",
                  let entry = accountsMap[key] as? [String: Any] else { continue }
            let accountObj = (entry["account"] as? [String: Any]) ?? entry
            let entitlementObj = entry["entitlement"] as? [String: Any]

            let wsID = nonEmpty(accountObj["account_id"]) ?? nonEmpty(accountObj["id"]) ?? key
            let rawName = nonEmpty(accountObj["name"]) ?? nonEmpty(accountObj["organization_title"]) ?? ""
            let structure = nonEmpty(accountObj["structure"])
            let planType = nonEmpty(accountObj["plan_type"])
                ?? nonEmpty(entitlementObj?["subscription_plan"])
                ?? ""
            let isDeactivated = LocalAuthStrictJSON.strictJSONBool(accountObj["is_deactivated"]) ?? false
            let isPersonalFlag: Bool? = structure.map { $0.lowercased() == "personal" }
            let classification = WorkspaceClassification.classify(
                planType: planType,
                isPersonalFlag: isPersonalFlag,
                structure: structure
            )
            let resolvedName = rawName.isEmpty
                ? (classification == .personal ? "Personal" : "Workspace")
                : rawName

            workspaces.append(LocalChatGPTWorkspace(
                id: wsID,
                name: resolvedName,
                planType: planType,
                classification: classification,
                isDeactivated: isDeactivated
            ))
        }
        return workspaces
    }

    public static func merge(primary: [LocalChatGPTWorkspace], fallback: [LocalChatGPTWorkspace]) -> [LocalChatGPTWorkspace] {
        var result: [LocalChatGPTWorkspace] = []
        var seen = Set<String>()
        for item in primary where !item.id.isEmpty {
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        for item in fallback where !item.id.isEmpty {
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Workspace Isolation Guard

public enum WorkspaceIsolationError: LocalizedError, Equatable, Sendable {
    case workspaceSelectionRequired(availableCount: Int)
    case mismatch(expected: String, actual: String)
    case deactivatedWorkspace(String)
    case missingBoundAccount

    public var errorDescription: String? {
        switch self {
        case .workspaceSelectionRequired(let count):
            return localizedLocalAIAuthCore("Tài khoản có \(count) workspace (Personal/Business). Hãy chọn đúng workspace trong Cài đặt AI trước khi gửi yêu cầu để tránh rò rỉ dữ liệu.", "This account has {0} workspaces. Choose the correct one in AI settings before sending a request to avoid sharing data across workspaces.", values: ["\(count)"])
        case .mismatch(let expected, let actual):
            return localizedLocalAIAuthCore("Chặn gửi yêu cầu để bảo vệ cách ly Workspace: cấu hình đang gắn với '\(expected)' nhưng workspace hiện hoạt là '\(actual)'. Hãy chọn đúng hồ sơ hoặc chuyển workspace.", "Request blocked for workspace isolation. This profile requires {0} but {1} is active. Switch profiles or workspaces.", values: ["\(expected)", "\(actual)"])
        case .deactivatedWorkspace(let name):
            return localizedLocalAIAuthCore("Workspace '\(name)' đã bị vô hiệu hoá. Hãy chuyển sang workspace khác.", "Workspace {0} was disabled. Choose another workspace.", values: ["\(name)"])
        case .missingBoundAccount:
            return localizedLocalAIAuthCore("Không tìm thấy tài khoản AI nội bộ gắn với cấu hình này. Hãy đăng nhập lại trong Cấu hình AI.", "No AI account linked to this profile. Please sign in again.")
        }
    }
}

public enum WorkspaceIsolationGuard {
    private static func sanitizeSegment(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(cleaned)
    }

    public static func keychainAccessTokenKey(accountID: UUID, workspaceID: String? = nil) -> String {
        if let ws = sanitizeSegment(workspaceID) {
            return "localai.access.\(accountID.uuidString).ws.\(ws)"
        }
        return "localai.access.\(accountID.uuidString)"
    }

    public static func keychainRefreshTokenKey(accountID: UUID, workspaceID: String? = nil) -> String {
        if let ws = sanitizeSegment(workspaceID) {
            return "localai.refresh.\(accountID.uuidString).ws.\(ws)"
        }
        return "localai.refresh.\(accountID.uuidString)"
    }

    public static func keychainAPIKey(accountID: UUID) -> String {
        "localai.apikey.\(accountID.uuidString)"
    }

    /// Strictly validates outbound ChatGPT Local OAuth requests so Personal and Business
    /// workspaces can NEVER cross-leak across each other.
    public static func validateChatGPTOutbound(
        boundWorkspaceID: String?,
        activeWorkspaceID: String?,
        knownWorkspaces: [LocalChatGPTWorkspace]
    ) throws -> String? {
        let cleanBound = boundWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBound = (cleanBound?.isEmpty == false) ? cleanBound : nil
        let cleanActive = activeWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveActive = (cleanActive?.isEmpty == false) ? cleanActive : nil

        // Always block an explicit bound workspace mismatch.
        if let bound = effectiveBound, bound != effectiveActive {
            throw WorkspaceIsolationError.mismatch(expected: bound, actual: effectiveActive ?? "(none)")
        }

        let requiresExplicitIsolation = knownWorkspaces.count > 1
            || knownWorkspaces.contains(where: { $0.classification == .business || $0.classification == .edu })

        if requiresExplicitIsolation {
            guard let bound = effectiveBound else {
                throw WorkspaceIsolationError.workspaceSelectionRequired(availableCount: max(1, knownWorkspaces.count))
            }
            guard let active = effectiveActive, bound == active else {
                throw WorkspaceIsolationError.mismatch(expected: bound, actual: effectiveActive ?? "(none)")
            }
            if let ws = knownWorkspaces.first(where: { $0.id == bound }), ws.isDeactivated {
                throw WorkspaceIsolationError.deactivatedWorkspace(ws.displayTitle)
            }
            return bound
        }

        if let bound = effectiveBound {
            if let ws = knownWorkspaces.first(where: { $0.id == bound }), ws.isDeactivated {
                throw WorkspaceIsolationError.deactivatedWorkspace(ws.displayTitle)
            }
            return bound
        }
        if let active = effectiveActive,
           let ws = knownWorkspaces.first(where: { $0.id == active }),
           ws.isDeactivated {
            throw WorkspaceIsolationError.deactivatedWorkspace(ws.displayTitle)
        }
        return effectiveActive
    }

    /// Returns `true` whenever switching workspaces or crossing a Personal <-> Business/Edu boundary
    /// requires starting a fresh isolated chat thread.
    public static func requiresFreshChatThread(
        previousWorkspaceID: String?,
        nextWorkspaceID: String?,
        workspaces: [LocalChatGPTWorkspace]
    ) -> Bool {
        _ = workspaces
        let prev = previousWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = nextWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPrev = (prev?.isEmpty == false) ? prev : nil
        let normalizedNext = (next?.isEmpty == false) ? next : nil

        return normalizedPrev != normalizedNext
    }

    public static func describeWorkspaceTransition(
        from previousID: String?,
        to nextID: String?,
        workspaces: [LocalChatGPTWorkspace]
    ) -> (source: String, target: String, crossesBoundary: Bool) {
        let prevWS = previousID.flatMap { id in workspaces.first(where: { $0.id == id }) }
        let nextWS = nextID.flatMap { id in workspaces.first(where: { $0.id == id }) }
        let sourceLabel = prevWS?.displayTitle ?? (previousID ?? "Personal")
        let targetLabel = nextWS?.displayTitle ?? (nextID ?? "Workspace")
        let crosses = (prevWS?.classification != nextWS?.classification)
            || (prevWS?.classification == .business)
            || (nextWS?.classification == .business)
        return (sourceLabel, targetLabel, crosses)
    }
}

// The standalone core test target compiles this file without the app's UI catalog.
private func localizedLocalAIAuthCore(_ vi: String, _ en: String, values: [String] = []) -> String {
    #if os(iOS)
    return L10n.tr(vi, en, values: values)
    #else
    return vi
    #endif
}
