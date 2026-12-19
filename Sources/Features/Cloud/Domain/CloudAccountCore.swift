import Foundation

// MARK: - 3012 Cloud Account & Quota Models (Pure Foundation, Linux/iOS Safe)

public enum CloudOAuthCallbackError: LocalizedError, Equatable, Sendable {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

public enum CloudOAuthProvider: String, CaseIterable, Codable, Sendable {
    case github
    case google

    public var displayName: String {
        switch self {
        case .github: return "GitHub"
        case .google: return "Google"
        }
    }
}

public struct CloudAuthProvidersInfo: Codable, Equatable, Sendable {
    public let emailOTP: Bool
    public let githubOAuth: Bool
    public let googleOAuth: Bool
    public let localDevMode: Bool

    public init(
        emailOTP: Bool = true,
        githubOAuth: Bool = false,
        googleOAuth: Bool = false,
        localDevMode: Bool = false
    ) {
        self.emailOTP = emailOTP
        self.githubOAuth = githubOAuth
        self.googleOAuth = googleOAuth
        self.localDevMode = localDevMode
    }
}

public struct CloudUserProfile: Codable, Equatable, Sendable {
    public let id: String
    public let username: String
    public let displayName: String
    public let email: String
    public let avatarURL: String
    public let role: String
    public let creditMicroUSD: Int64
    public let planID: String
    public let planSlug: String
    public let planName: String
    public let planExpiresAt: String?
    public let priorityBuild: Bool

    public init(
        id: String,
        username: String,
        displayName: String,
        email: String,
        avatarURL: String,
        role: String,
        creditMicroUSD: Int64,
        planID: String,
        planSlug: String,
        planName: String,
        planExpiresAt: String?,
        priorityBuild: Bool
    ) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.email = email
        self.avatarURL = avatarURL
        self.role = role
        self.creditMicroUSD = creditMicroUSD
        self.planID = planID
        self.planSlug = planSlug
        self.planName = planName
        self.planExpiresAt = planExpiresAt
        self.priorityBuild = priorityBuild
    }

    public var formattedCreditUSD: String {
        CloudAccountCore.formatMicroUSD(creditMicroUSD)
    }

    public func withUpdatedCredit(_ newBalanceMicroUSD: Int64) -> CloudUserProfile {
        CloudUserProfile(
            id: id,
            username: username,
            displayName: displayName,
            email: email,
            avatarURL: avatarURL,
            role: role,
            creditMicroUSD: max(0, newBalanceMicroUSD),
            planID: planID,
            planSlug: planSlug,
            planName: planName,
            planExpiresAt: planExpiresAt,
            priorityBuild: priorityBuild
        )
    }
}

public struct CloudSessionPayload: Codable, Equatable, Sendable {
    public let token: String
    public let expiresAt: String
    public let user: CloudUserProfile

    public init(token: String, expiresAt: String, user: CloudUserProfile) {
        self.token = token
        self.expiresAt = expiresAt
        self.user = user
    }
}

public struct CloudQuotaSnapshot: Codable, Equatable, Sendable {
    public let planID: String
    public let planSlug: String
    public let planName: String
    public let planExpiresAt: String?
    public let priorityBuild: Bool
    public let creditMicroUSD: Int64
    public let rpmLimit: Int
    public let rphLimit: Int
    public let dailyRequestsLimit: Int
    public let monthlyRequestsLimit: Int
    public let dailyTokensLimit: Int
    public let weeklyTokensLimit: Int
    public let monthlyTokensLimit: Int
    public let dayRequestsUsed: Int
    public let monthRequestsUsed: Int
    public let dayTokensUsed: Int
    public let weekTokensUsed: Int
    public let monthTokensUsed: Int
    public let activeAPIKeys: Int
    public let maxAPIKeys: Int
    public let allowedTiers: [String]
    public let allowedModels: [String]

    public init(
        planID: String,
        planSlug: String,
        planName: String,
        planExpiresAt: String?,
        priorityBuild: Bool,
        creditMicroUSD: Int64,
        rpmLimit: Int,
        rphLimit: Int,
        dailyRequestsLimit: Int,
        monthlyRequestsLimit: Int,
        dailyTokensLimit: Int,
        weeklyTokensLimit: Int,
        monthlyTokensLimit: Int,
        dayRequestsUsed: Int,
        monthRequestsUsed: Int,
        dayTokensUsed: Int,
        weekTokensUsed: Int,
        monthTokensUsed: Int,
        activeAPIKeys: Int,
        maxAPIKeys: Int,
        allowedTiers: [String],
        allowedModels: [String]
    ) {
        self.planID = planID
        self.planSlug = planSlug
        self.planName = planName
        self.planExpiresAt = planExpiresAt
        self.priorityBuild = priorityBuild
        self.creditMicroUSD = creditMicroUSD
        self.rpmLimit = rpmLimit
        self.rphLimit = rphLimit
        self.dailyRequestsLimit = dailyRequestsLimit
        self.monthlyRequestsLimit = monthlyRequestsLimit
        self.dailyTokensLimit = dailyTokensLimit
        self.weeklyTokensLimit = weeklyTokensLimit
        self.monthlyTokensLimit = monthlyTokensLimit
        self.dayRequestsUsed = dayRequestsUsed
        self.monthRequestsUsed = monthRequestsUsed
        self.dayTokensUsed = dayTokensUsed
        self.weekTokensUsed = weekTokensUsed
        self.monthTokensUsed = monthTokensUsed
        self.activeAPIKeys = activeAPIKeys
        self.maxAPIKeys = maxAPIKeys
        self.allowedTiers = allowedTiers
        self.allowedModels = allowedModels
    }

    public var dayRequestsRemaining: Int {
        guard dailyRequestsLimit > 0 else { return 0 }
        return max(0, dailyRequestsLimit - dayRequestsUsed)
    }

    public var monthRequestsRemaining: Int {
        guard monthlyRequestsLimit > 0 else { return 0 }
        return max(0, monthlyRequestsLimit - monthRequestsUsed)
    }

    public var dayTokensRemaining: Int {
        guard dailyTokensLimit > 0 else { return 0 }
        return max(0, dailyTokensLimit - dayTokensUsed)
    }

    public var dayRequestUsedFraction: Double {
        guard dailyRequestsLimit > 0 else { return 0 }
        return min(1.0, max(0.0, Double(dayRequestsUsed) / Double(dailyRequestsLimit)))
    }

    public var dayTokenUsedFraction: Double {
        guard dailyTokensLimit > 0 else { return 0 }
        return min(1.0, max(0.0, Double(dayTokensUsed) / Double(dailyTokensLimit)))
    }

    public var monthRequestUsedFraction: Double {
        guard monthlyRequestsLimit > 0 else { return 0 }
        return min(1.0, max(0.0, Double(monthRequestsUsed) / Double(monthlyRequestsLimit)))
    }

    public var monthTokenUsedFraction: Double {
        guard monthlyTokensLimit > 0 else { return 0 }
        return min(1.0, max(0.0, Double(monthTokensUsed) / Double(monthlyTokensLimit)))
    }

    public var formattedCreditUSD: String {
        CloudAccountCore.formatMicroUSD(creditMicroUSD)
    }

    public func applyingLiveTelemetry(_ headers: CloudGatewayTelemetryHeaders) -> CloudQuotaSnapshot {
        let nextCredit = headers.balanceMicroUSD.map { max(0, $0) } ?? creditMicroUSD
        let nextDayReqUsed: Int
        if let remReq = headers.dayRequestsRemaining, dailyRequestsLimit > 0 {
            nextDayReqUsed = max(0, dailyRequestsLimit - max(0, remReq))
        } else {
            nextDayReqUsed = dayRequestsUsed
        }
        let nextDayTokUsed: Int
        if let remTok = headers.dayTokensRemaining, dailyTokensLimit > 0 {
            nextDayTokUsed = max(0, dailyTokensLimit - max(0, remTok))
        } else {
            nextDayTokUsed = dayTokensUsed
        }
        let nextSlug = (headers.planSlug?.isEmpty == false) ? headers.planSlug! : planSlug
        return CloudQuotaSnapshot(
            planID: planID,
            planSlug: nextSlug,
            planName: planName,
            planExpiresAt: planExpiresAt,
            priorityBuild: priorityBuild,
            creditMicroUSD: nextCredit,
            rpmLimit: rpmLimit,
            rphLimit: rphLimit,
            dailyRequestsLimit: dailyRequestsLimit,
            monthlyRequestsLimit: monthlyRequestsLimit,
            dailyTokensLimit: dailyTokensLimit,
            weeklyTokensLimit: weeklyTokensLimit,
            monthlyTokensLimit: monthlyTokensLimit,
            dayRequestsUsed: nextDayReqUsed,
            monthRequestsUsed: monthRequestsUsed,
            dayTokensUsed: nextDayTokUsed,
            weekTokensUsed: weekTokensUsed,
            monthTokensUsed: monthTokensUsed,
            activeAPIKeys: activeAPIKeys,
            maxAPIKeys: maxAPIKeys,
            allowedTiers: allowedTiers,
            allowedModels: allowedModels
        )
    }
}

public struct CloudGatewayModel: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let ownedBy: String
    public let providerKind: String
    public let tier: String
    public let billingMode: String
    public let quotaWeightBps: Int
    public let badge: String
    public let contextWindow: Int
    public let supportsTools: Bool
    public let supportsVision: Bool

    public init(
        id: String,
        displayName: String,
        ownedBy: String,
        providerKind: String,
        tier: String,
        billingMode: String,
        quotaWeightBps: Int,
        badge: String,
        contextWindow: Int,
        supportsTools: Bool,
        supportsVision: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.ownedBy = ownedBy
        self.providerKind = providerKind
        self.tier = tier
        self.billingMode = billingMode
        self.quotaWeightBps = quotaWeightBps
        self.badge = badge
        self.contextWindow = contextWindow
        self.supportsTools = supportsTools
        self.supportsVision = supportsVision
    }
}

public struct CloudBuildTokenPayload: Codable, Equatable, Sendable {
    public let token: String
    public let expiresInSec: Int
    public let header: String

    public init(token: String, expiresInSec: Int, header: String) {
        self.token = token
        self.expiresInSec = expiresInSec
        self.header = header
    }
}

public struct CloudGatewayTelemetryHeaders: Equatable, Sendable {
    public let balanceMicroUSD: Int64?
    public let costMicroUSD: Int64?
    public let billingSource: String?
    public let dayRequestsRemaining: Int?
    public let dayTokensRemaining: Int?
    public let planSlug: String?

    public init(
        balanceMicroUSD: Int64? = nil,
        costMicroUSD: Int64? = nil,
        billingSource: String? = nil,
        dayRequestsRemaining: Int? = nil,
        dayTokensRemaining: Int? = nil,
        planSlug: String? = nil
    ) {
        self.balanceMicroUSD = balanceMicroUSD
        self.costMicroUSD = costMicroUSD
        self.billingSource = billingSource
        self.dayRequestsRemaining = dayRequestsRemaining
        self.dayTokensRemaining = dayTokensRemaining
        self.planSlug = planSlug
    }

    public var isEmpty: Bool {
        balanceMicroUSD == nil
            && costMicroUSD == nil
            && billingSource == nil
            && dayRequestsRemaining == nil
            && dayTokensRemaining == nil
            && planSlug == nil
    }
}

// MARK: - Pure Foundation Core Logic & Parsers

public enum CloudAccountCore {
    public static let callbackScheme = "app3012auth"
    public static let callbackHost = "cloud"
    public static let callbackPath = "/callback"
    public static let cloudPresetID = "cloud_3012"
    public static let defaultWebPortalURL = "https://3012.kaydus.xyz"

    public static let sessionTokenKeychainKey = "app3012.cloud.sessionToken.v1"
    public static let sessionOriginKeychainKey = "app3012.cloud.sessionOrigin.v1"
    public static let deviceIDKeychainKey = "app3012.cloud.deviceID.v1"
    public static let cachedUserDefaultsKey = "app3012.cloud.cachedUser.v1"
    public static let cachedQuotaDefaultsKey = "app3012.cloud.cachedQuota.v1"

    // MARK: - URL Builders

    public static func aiGatewayBaseURL(baseURL: String?) -> String {
        let origin = CloudBootstrapCore.normalizedBaseURL(baseURL)
        return origin + "/v1/ai"
    }

    public static func endpointURL(
        baseURL: String?,
        path: String,
        queryItems: [URLQueryItem] = []
    ) -> URL? {
        let origin = CloudBootstrapCore.normalizedBaseURL(baseURL)
        guard var components = URLComponents(string: origin) else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        let cleanPath = path.hasPrefix("/") ? path : "/" + path
        components.path = basePath + cleanPath
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url,
              CloudBootstrapCore.isStrictPublicHTTPSURL(url.absoluteString) else {
            return nil
        }
        return url
    }

    public static func oauthStartURL(
        baseURL: String?,
        provider: CloudOAuthProvider,
        codeChallenge: String
    ) -> URL? {
        let cleanChallenge = codeChallenge.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidPKCEChallenge(cleanChallenge) else { return nil }
        return endpointURL(
            baseURL: baseURL,
            path: "/v1/auth/oauth/\(provider.rawValue)/start",
            queryItems: [
                URLQueryItem(name: "client", value: "ios"),
                URLQueryItem(name: "code_challenge", value: cleanChallenge)
            ]
        )
    }

    public static func webPortalURL(path: String = "/dashboard") -> URL? {
        let cleanPath = path.hasPrefix("/") ? path : "/" + path
        let raw = defaultWebPortalURL + cleanPath
        guard CloudBootstrapCore.isStrictPublicHTTPSURL(raw) else { return nil }
        return URL(string: raw)
    }

    public static func isValidPKCEChallenge(_ challenge: String) -> Bool {
        guard challenge.count >= 43 && challenge.count <= 128 else { return false }
        for scalar in challenge.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
            let isAllowedPunct = (v == 0x2D || v == 0x5F) // '-' or '_'
            if !isAlphaNum && !isAllowedPunct {
                return false
            }
        }
        return true
    }

    /// Checks whether an outgoing request URL targets the configured 3012 Cloud AI Gateway origin.
    public static func isMatchingCloudGatewayURL(_ requestURL: URL, configuredBaseURL: String?) -> Bool {
        let origin = CloudBootstrapCore.normalizedBaseURL(configuredBaseURL)
        guard let base = URL(string: origin),
              requestURL.scheme?.lowercased() == "https",
              base.scheme?.lowercased() == "https",
              requestURL.user == nil,
              requestURL.password == nil,
              let reqHost = requestURL.host?.lowercased(),
              let baseHost = base.host?.lowercased(),
              reqHost == baseHost else {
            return false
        }
        let reqPort = requestURL.port ?? 443
        let basePort = base.port ?? 443
        guard reqPort == basePort else { return false }
        guard !requestURL.pathComponents.contains(".."),
              !requestURL.path.split(separator: "/").contains("..") else {
            return false
        }
        guard let rawEncodedPath = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              let decodedPath = rawEncodedPath.removingPercentEncoding else {
            return false
        }
        let loweredEncoded = rawEncodedPath.lowercased()
        let decodedLower = decodedPath.lowercased()
        if decodedLower.split(separator: "/").contains("..")
            || loweredEncoded.contains("%2f")
            || loweredEncoded.contains("%5c")
            || decodedLower.contains("\\") {
            return false
        }
        let basePath = base.path.hasSuffix("/") ? String(base.path.dropLast()) : base.path
        let gatewayPrefix = basePath + "/v1/ai"
        let rawPath = requestURL.path
        let stdPath = requestURL.standardized.path
        let rawMatches = (rawPath == gatewayPrefix || rawPath.hasPrefix(gatewayPrefix + "/"))
        let stdMatches = (stdPath == gatewayPrefix || stdPath.hasPrefix(gatewayPrefix + "/"))
        return rawMatches && stdMatches
    }

    /// Checks whether a raw profile Base URL string targets the configured 3012 Cloud AI Gateway.
    public static func isMatchingCloudGatewayBaseURL(_ rawBaseURL: String, configuredBaseURL: String?) -> Bool {
        let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return false }
        return isMatchingCloudGatewayURL(url, configuredBaseURL: configuredBaseURL)
    }

    private static func strictOriginURL(from rawBaseURL: String?) -> URL? {
        let resolved: String
        if let rawBaseURL {
            var trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                resolved = CloudBootstrapCore.defaultBaseURL
            } else {
                while trimmed.hasSuffix("/") {
                    trimmed.removeLast()
                }
                guard !trimmed.isEmpty, CloudBootstrapCore.isValidCustomBaseURL(trimmed) else {
                    return nil
                }
                resolved = trimmed
            }
        } else {
            resolved = CloudBootstrapCore.defaultBaseURL
        }
        guard let url = URL(string: resolved),
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Compares two 3012 Cloud API base URLs by normalized HTTPS origin (scheme, host, port, base path).
    /// Fails closed (`false`) if either non-empty input fails strict public HTTPS validation.
    public static func isSameCloudOrigin(_ lhsBaseURL: String?, _ rhsBaseURL: String?) -> Bool {
        guard let left = strictOriginURL(from: lhsBaseURL),
              let right = strictOriginURL(from: rhsBaseURL),
              let leftHost = left.host?.lowercased(),
              let rightHost = right.host?.lowercased(),
              leftHost == rightHost else {
            return false
        }
        let leftPort = left.port ?? 443
        let rightPort = right.port ?? 443
        guard leftPort == rightPort else { return false }
        let leftPath = left.path.hasSuffix("/") ? String(left.path.dropLast()) : left.path
        let rightPath = right.path.hasSuffix("/") ? String(right.path.dropLast()) : right.path
        return leftPath == rightPath
    }

    /// Checks whether a `github_models` Base URL targets an official GitHub Models HTTPS host
    /// (`models.inference.ai.azure.com` or `models.github.ai`).
    public static func isAllowedGitHubModelsBaseURL(_ rawBaseURL: String) -> Bool {
        let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              (url.port == nil || url.port == 443) else {
            return false
        }
        return host == "models.inference.ai.azure.com" || host == "models.github.ai"
    }

    /// Checks whether a BuildServer URL targets the official Pro-enabled host (`build.kaydus.xyz`).
    public static func isOfficialProBuildHost(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "build.kaydus.xyz" && (url.port ?? 443) == 443 && url.user == nil && url.password == nil
    }

    // MARK: - OAuth Callback Validation

    public static func parseOAuthCallbackCode(from url: URL) -> Result<String, CloudOAuthCallbackError> {
        guard let scheme = url.scheme?.lowercased(), scheme == callbackScheme else {
            return .failure(.message("Scheme callback không hợp lệ."))
        }
        guard let host = url.host?.lowercased(), host == callbackHost else {
            return .failure(.message("Host callback không hợp lệ."))
        }
        let normalizedPath = url.path.hasSuffix("/") && url.path.count > 1
            ? String(url.path.dropLast())
            : url.path
        guard normalizedPath == callbackPath else {
            return .failure(.message("Đường dẫn callback không hợp lệ."))
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.message("Không thể phân tích callback URL."))
        }
        let items = components.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
           !err.isEmpty {
            return .failure(.message(err))
        }
        guard let rawCode = items.first(where: { $0.name == "code" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              rawCode.count >= 16,
              rawCode.count <= 256,
              rawCode.unicodeScalars.allSatisfy({ v in
                  let u = v.value
                  return (u >= 0x30 && u <= 0x39)
                      || (u >= 0x41 && u <= 0x5A)
                      || (u >= 0x61 && u <= 0x7A)
                      || u == 0x2D || u == 0x5F
              }) else {
            return .failure(.message("Thiếu mã xác thực PKCE từ 3012 Cloud."))
        }
        return .success(rawCode)
    }

    // MARK: - Telemetry Header Parsing

    public static func parseGatewayTelemetryHeaders(_ allHeaderFields: [AnyHashable: Any]) -> CloudGatewayTelemetryHeaders {
        var lowerMap: [String: String] = [:]
        for (rawKey, rawVal) in allHeaderFields {
            let key = String(describing: rawKey).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = String(describing: rawVal).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !val.isEmpty {
                lowerMap[key] = val
            }
        }
        let balance = lowerMap["x-3012-balance-microusd"].flatMap { Int64($0) }
        let cost = lowerMap["x-3012-cost-microusd"].flatMap { Int64($0) }
        let rawSource = lowerMap["x-3012-billing-source"]?.lowercased()
        let allowedSources: Set<String> = ["free", "plan_quota", "credit_wallet"]
        let source = rawSource.flatMap { allowedSources.contains($0) ? $0 : nil }
        let dayReqRem = lowerMap["x-3012-day-requests-remaining"].flatMap { Int($0) }
        let dayTokRem = lowerMap["x-3012-day-tokens-remaining"].flatMap { Int($0) }
        let planSlug = lowerMap["x-3012-plan"]
        return CloudGatewayTelemetryHeaders(
            balanceMicroUSD: balance,
            costMicroUSD: cost,
            billingSource: source,
            dayRequestsRemaining: dayReqRem,
            dayTokensRemaining: dayTokRem,
            planSlug: planSlug
        )
    }

    // MARK: - Strict Darwin/Linux JSON Parsers

    public static func parseAuthProvidersJSON(_ data: Data) -> CloudAuthProvidersInfo? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        guard let emailOTP = strictBool(root["email_otp"]) else { return nil }
        let githubOAuth = strictBool(root["github_oauth"]) ?? false
        let googleOAuth = strictBool(root["google_oauth"]) ?? false
        let localDevMode = strictBool(root["local_dev_mode"]) ?? false
        return CloudAuthProvidersInfo(
            emailOTP: emailOTP,
            githubOAuth: githubOAuth,
            googleOAuth: googleOAuth,
            localDevMode: localDevMode
        )
    }

    public static func parseSessionResponseJSON(_ data: Data) -> CloudSessionPayload? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let token = strictString(root["token"])
        guard token.hasPrefix("3012_sess_"), token.count >= 24 else { return nil }
        let expiresAt = strictString(root["expires_at"])
        guard let rawUser = root["user"] as? [String: Any],
              let user = parseUserDict(rawUser) else {
            return nil
        }
        return CloudSessionPayload(token: token, expiresAt: expiresAt, user: user)
    }

    public static func parseUserMeJSON(_ data: Data) -> CloudUserProfile? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawUser = root["user"] as? [String: Any] else {
            return nil
        }
        return parseUserDict(rawUser)
    }

    public static func parseQuotaJSON(_ data: Data) -> CloudQuotaSnapshot? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let planObj = root["plan"] as? [String: Any],
              let limitsObj = root["limits"] as? [String: Any],
              let usageObj = root["usage"] as? [String: Any] else {
            return nil
        }
        let planID = strictString(planObj["id"])
        let planSlug = strictString(planObj["slug"])
        let planName = strictString(planObj["name"])
        guard !planSlug.isEmpty || !planName.isEmpty else { return nil }
        let rawExp = strictString(planObj["expires_at"])
        let planExpiresAt = rawExp.isEmpty ? nil : rawExp
        let priorityBuild = strictBool(planObj["priority_build"]) ?? false
        let creditMicroUSD = max(0, strictInt64(root["credit_microusd"]) ?? 0)

        let rpmLimit = max(0, strictInt(limitsObj["rpm"]) ?? 0)
        let rphLimit = max(0, strictInt(limitsObj["rph"]) ?? 0)
        let dailyRequestsLimit = max(0, strictInt(limitsObj["daily_requests"]) ?? 0)
        let monthlyRequestsLimit = max(0, strictInt(limitsObj["monthly_requests"]) ?? 0)
        let dailyTokensLimit = max(0, strictInt(limitsObj["daily_tokens"]) ?? 0)
        let weeklyTokensLimit = max(0, strictInt(limitsObj["weekly_tokens"]) ?? 0)
        let monthlyTokensLimit = max(0, strictInt(limitsObj["monthly_tokens"]) ?? 0)
        let maxAPIKeys = max(0, strictInt(limitsObj["max_api_keys"]) ?? 0)
        let allowedTiers = strictStringArray(limitsObj["allowed_tiers"])
        let allowedModels = strictStringArray(limitsObj["allowed_models"])

        let dayRequestsUsed = max(0, strictInt(usageObj["day_requests"]) ?? 0)
        let monthRequestsUsed = max(0, strictInt(usageObj["month_requests"]) ?? 0)
        let dayTokensUsed = max(0, strictInt(usageObj["day_tokens"]) ?? 0)
        let weekTokensUsed = max(0, strictInt(usageObj["week_tokens"]) ?? 0)
        let monthTokensUsed = max(0, strictInt(usageObj["month_tokens"]) ?? 0)
        let activeAPIKeys = max(0, strictInt(usageObj["active_api_keys"]) ?? 0)

        return CloudQuotaSnapshot(
            planID: planID.isEmpty ? "plan_\(planSlug)" : planID,
            planSlug: planSlug.isEmpty ? "free" : planSlug,
            planName: planName.isEmpty ? planSlug.capitalized : planName,
            planExpiresAt: planExpiresAt,
            priorityBuild: priorityBuild,
            creditMicroUSD: creditMicroUSD,
            rpmLimit: rpmLimit,
            rphLimit: rphLimit,
            dailyRequestsLimit: dailyRequestsLimit,
            monthlyRequestsLimit: monthlyRequestsLimit,
            dailyTokensLimit: dailyTokensLimit,
            weeklyTokensLimit: weeklyTokensLimit,
            monthlyTokensLimit: monthlyTokensLimit,
            dayRequestsUsed: dayRequestsUsed,
            monthRequestsUsed: monthRequestsUsed,
            dayTokensUsed: dayTokensUsed,
            weekTokensUsed: weekTokensUsed,
            monthTokensUsed: monthTokensUsed,
            activeAPIKeys: activeAPIKeys,
            maxAPIKeys: maxAPIKeys,
            allowedTiers: allowedTiers,
            allowedModels: allowedModels
        )
    }

    public static func parseGatewayModelsJSON(_ data: Data) -> [CloudGatewayModel] {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else {
            return []
        }
        var models: [CloudGatewayModel] = []
        var seen: Set<String> = []
        for item in list {
            let id = strictString(item["id"])
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            let rawDisplay = strictString(item["display_name"])
            let ownedBy = strictString(item["owned_by"])
            let providerKind = strictString(item["provider_kind"])
            let tier = strictString(item["tier"])
            let billingMode = strictString(item["billing_mode"])
            let weightBps = max(1000, strictInt(item["quota_weight_bps"]) ?? 10000)
            let badge = strictString(item["badge"])
            let ctx = max(0, strictInt(item["context_window"]) ?? 0)
            let supportsTools = strictBool(item["supports_tools"]) ?? true
            let supportsVision = strictBool(item["supports_vision"]) ?? false
            models.append(CloudGatewayModel(
                id: id,
                displayName: rawDisplay.isEmpty ? id : rawDisplay,
                ownedBy: ownedBy.isEmpty ? "3012-cloud" : ownedBy,
                providerKind: providerKind.isEmpty ? "standard" : providerKind,
                tier: tier.isEmpty ? "standard" : tier,
                billingMode: billingMode.isEmpty ? "credit_only" : billingMode,
                quotaWeightBps: weightBps,
                badge: badge,
                contextWindow: ctx,
                supportsTools: supportsTools,
                supportsVision: supportsVision
            ))
        }
        return models
    }

    public static func parseBuildTokenJSON(_ data: Data) -> CloudBuildTokenPayload? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let token = strictString(root["token"])
        guard token.count >= 24 else { return nil }
        let expiresIn = max(60, strictInt(root["expires_in_sec"]) ?? 900)
        let rawHeader = strictString(root["header"])
        let header = rawHeader.isEmpty ? "X-3012-Pro-Token" : rawHeader
        return CloudBuildTokenPayload(token: token, expiresInSec: expiresIn, header: header)
    }

    public static func parseErrorMessage(_ data: Data) -> String? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let direct = strictString(root["error"])
        if !direct.isEmpty { return direct }
        if let errObj = root["error"] as? [String: Any] {
            let nested = strictString(errObj["message"])
            if !nested.isEmpty { return nested }
        }
        let msg = strictString(root["message"])
        return msg.isEmpty ? nil : msg
    }

    // MARK: - Formatting Helpers

    public static func formatMicroUSD(_ microUSD: Int64) -> String {
        let clamped = max(0, microUSD)
        let usd = Double(clamped) / 1_000_000.0
        if usd >= 1.0 {
            return String(format: "$%.2f", usd)
        }
        if usd >= 0.01 {
            return String(format: "$%.3f", usd)
        }
        return String(format: "$%.4f", usd)
    }

    public static func formatCompactCount(_ value: Int) -> String {
        let clamped = max(0, value)
        if clamped >= 1_000_000 {
            return String(format: "%.1fM", Double(clamped) / 1_000_000.0)
        }
        if clamped >= 1_000 {
            return String(format: "%.1fK", Double(clamped) / 1_000.0)
        }
        return String(clamped)
    }

    // MARK: - Private Helpers

    private static func parseUserDict(_ raw: [String: Any]) -> CloudUserProfile? {
        let id = strictString(raw["id"])
        let username = strictString(raw["username"])
        guard !id.isEmpty, !username.isEmpty else { return nil }
        let rawDisplay = strictString(raw["display_name"])
        let email = strictString(raw["email"])
        let rawAvatar = strictString(raw["avatar_url"])
        let avatarURL = CloudBootstrapCore.isStrictPublicHTTPSURL(rawAvatar) ? rawAvatar : ""
        let role = strictString(raw["role"])
        let creditMicroUSD = max(0, strictInt64(raw["credit_microusd"]) ?? 0)
        let planID = strictString(raw["plan_id"])
        let planSlug = strictString(raw["plan_slug"])
        let planName = strictString(raw["plan_name"])
        let rawExp = strictString(raw["plan_expires_at"])
        let planExpiresAt = rawExp.isEmpty ? nil : rawExp
        let priorityBuild = strictBool(raw["priority_build"]) ?? false

        return CloudUserProfile(
            id: id,
            username: username,
            displayName: rawDisplay.isEmpty ? username : rawDisplay,
            email: email,
            avatarURL: avatarURL,
            role: role.isEmpty ? "user" : role,
            creditMicroUSD: creditMicroUSD,
            planID: planID.isEmpty ? "plan_free" : planID,
            planSlug: planSlug.isEmpty ? "free" : planSlug,
            planName: planName.isEmpty ? "Free" : planName,
            planExpiresAt: planExpiresAt,
            priorityBuild: priorityBuild
        )
    }

    private static func isJSONBool(_ value: Any) -> Bool {
        #if os(Linux)
        return value is Bool
        #else
        if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
            return true
        }
        return false
        #endif
    }

    private static func strictBool(_ value: Any?) -> Bool? {
        guard let unwrapped = value, isJSONBool(unwrapped), let b = unwrapped as? Bool else {
            return nil
        }
        return b
    }

    private static func strictInt(_ value: Any?) -> Int? {
        guard let unwrapped = value, !isJSONBool(unwrapped) else { return nil }
        if let i = unwrapped as? Int { return i }
        if let i64 = unwrapped as? Int64 { return Int(exactly: i64) }
        if let d = unwrapped as? Double, d.isFinite, d.rounded(.towardZero) == d, abs(d) <= 1e15 {
            return Int(d)
        }
        return nil
    }

    private static func strictInt64(_ value: Any?) -> Int64? {
        guard let unwrapped = value, !isJSONBool(unwrapped) else { return nil }
        if let i64 = unwrapped as? Int64 { return i64 }
        if let i = unwrapped as? Int { return Int64(i) }
        if let d = unwrapped as? Double, d.isFinite, d.rounded(.towardZero) == d, abs(d) <= 9e15 {
            return Int64(d)
        }
        return nil
    }

    private static func strictString(_ value: Any?) -> String {
        guard let str = value as? String else { return "" }
        return str.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func strictStringArray(_ value: Any?) -> [String] {
        guard let arr = value as? [Any] else { return [] }
        var out: [String] = []
        for item in arr {
            let s = strictString(item)
            if !s.isEmpty { out.append(s) }
        }
        return out
    }
}

struct CloudHubLink: Equatable, Sendable {
    let owner: String
    let slug: String
    var path: String { "\(owner)/\(slug)" }

    init?(owner: String, slug: String) {
        guard owner.range(of: #"^[a-zA-Z0-9_-]{1,64}\z"#, options: .regularExpression) != nil,
              slug.range(of: #"^[a-z0-9][a-z0-9-]{1,48}\z"#, options: .regularExpression) != nil else { return nil }
        self.owner = owner
        self.slug = slug
    }

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "app3012", parts.host == "hub",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil else { return nil }
        let path = parts.percentEncodedPath.components(separatedBy: "/")
        guard path.count == 4, path[0].isEmpty, path[1] == "project" else { return nil }
        self.init(owner: path[2], slug: path[3])
    }
}

struct CloudHubFile: Codable, Sendable {
    let path: String
    let content: String

    static func safe(_ path: String) -> Bool {
        let segments = path.components(separatedBy: "/")
        let appMetadata = AgentContextSecretGuard.isAllowedUserDot3012Path(
            rawSegments: path.split(separator: "/", omittingEmptySubsequences: false)
        )
        let permittedHidden = [".gitignore", ".editorconfig", ".3012rules"].contains(path) || appMetadata
        guard !AgentContextSecretGuard.isSensitivePath(path) else { return false }
        return path.utf16.count <= 240 && segments.count <= 10 &&
            path.rangeOfCharacter(from: .controlCharacters) == nil &&
            !path.contains("\\") && !path.contains(":") &&
            segments.allSatisfy {
                !$0.isEmpty && (!$0.hasPrefix(".") || permittedHidden) && !$0.hasSuffix(".") &&
                $0 == $0.trimmingCharacters(in: .whitespaces) &&
                !["node_modules", "build", "deriveddata", "vendor"].contains($0.lowercased())
            }
    }

    var affectsAgent: Bool {
        path == ".3012rules" || path.hasPrefix(".3012/skills/") ||
            ["agents.md", "claude.md", "gemini.md"].contains((path as NSString).lastPathComponent.lowercased())
    }

    static func validate(_ files: [Self]) throws {
        var paths = Set<String>()
        var total = 0
        guard (1...60).contains(files.count) else { throw CocoaError(.fileReadTooLarge) }
        for file in files {
            total += file.content.utf8.count
            guard safe(file.path), paths.insert(file.path.lowercased()).inserted,
                  file.content.utf16.count <= 600000, !file.content.contains("\0"),
                  total <= 700 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        }
    }
}

/// Only the in-flight app transaction may unlock the workspace.
struct CloudBrowserAttempt: Codable {
    let verifier: String
    let state: String
    let created: Date

    func code(from url: URL, now: Date) -> String? {
        guard (0..<360).contains(now.timeIntervalSince(created)),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.path == CloudAccountCore.callbackPath,
              let items = parts.queryItems, items.count == 2,
              items.filter({ $0.name == "state" }).map({ $0.value }) == [state],
              case let .success(code) = CloudAccountCore.parseOAuthCallbackCode(from: url),
              code.count == 48, code.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
        else { return nil }
        return code
    }
}

struct WorkspaceLease: Codable {
    let userID: String
    let fingerprint: String
    let checkedAt: Date

    func allows(user: String, tokenID: String, now: Date) -> Bool {
        !user.isEmpty && user == userID && tokenID == fingerprint &&
            (0..<604800).contains(now.timeIntervalSince(checkedAt))
    }
}
