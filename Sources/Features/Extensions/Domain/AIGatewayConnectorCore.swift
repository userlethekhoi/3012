import Foundation

// MARK: - #39 Custom AI Gateway Connector (Open-Core Self-Hostable)

/// Non-secret gateway configuration persisted locally. API keys MUST live strictly in `KeychainVault`.
public struct AIGatewayConfig: Codable, Equatable, Sendable {
    public var displayName: String
    public var baseURLString: String
    public var defaultModel: String
    public var organizationID: String?

    public init(
        displayName: String = "Custom AI Gateway",
        baseURLString: String = "",
        defaultModel: String = "",
        organizationID: String? = nil
    ) {
        self.displayName = displayName
        self.baseURLString = baseURLString
        self.defaultModel = defaultModel
        self.organizationID = organizationID
    }
}

public struct AIGatewayQuotaSnapshot: Codable, Equatable, Sendable {
    public let planName: String
    public let usedCredits: Double
    public let totalCredits: Double
    public let remainingCredits: Double
    public let usedTokensToday: Int
    public let resetAtISO8601: String?
    public let availableModels: [String]
    public let usagePercent: Double

    public init(
        planName: String,
        usedCredits: Double,
        totalCredits: Double,
        remainingCredits: Double,
        usedTokensToday: Int,
        resetAtISO8601: String?,
        availableModels: [String],
        usagePercent: Double
    ) {
        self.planName = planName
        self.usedCredits = usedCredits
        self.totalCredits = totalCredits
        self.remainingCredits = remainingCredits
        self.usedTokensToday = usedTokensToday
        self.resetAtISO8601 = resetAtISO8601
        self.availableModels = availableModels
        self.usagePercent = usagePercent
    }
}

public enum AIGatewayConnectorCore {
    public static func isSafePublicHTTPSURL(_ raw: String) -> Bool {
        ecosystemIsSafePublicHTTPSURL(raw)
    }

    public static func normalizeBaseURL(_ raw: String) -> String? {
        guard !ecosystemContainsControlOrNewline(raw) else { return nil }
        var cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !cleaned.isEmpty else { return nil }

        while cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }

        let lower = cleaned.lowercased()
        if lower.hasSuffix("/v1/chat/completions") {
            cleaned = String(cleaned.dropLast("/v1/chat/completions".count))
        } else if lower.hasSuffix("/chat/completions") {
            cleaned = String(cleaned.dropLast("/chat/completions".count))
        }

        while cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }

        guard let comps = URLComponents(string: cleaned),
              comps.query == nil,
              comps.fragment == nil,
              isSafePublicHTTPSURL(cleaned) else {
            return nil
        }
        return cleaned
    }

    public static func chatCompletionsURL(fromBaseURL baseURL: String) -> String? {
        guard let normalized = normalizeBaseURL(baseURL) else { return nil }
        let suffix = normalized.lowercased().hasSuffix("/v1")
            ? "/chat/completions"
            : "/v1/chat/completions"
        let full = normalized + suffix
        return isSafePublicHTTPSURL(full) ? full : nil
    }

    public static func openAICompatibleBaseURL(fromBaseURL baseURL: String) -> String? {
        guard let normalized = normalizeBaseURL(baseURL) else { return nil }
        let full = normalized.lowercased().hasSuffix("/v1") ? normalized : (normalized + "/v1")
        return isSafePublicHTTPSURL(full) ? full : nil
    }

    private static func isValidBearerToken(_ token: String) -> Bool {
        guard !token.isEmpty,
              token.count <= 4096,
              !ecosystemContainsControlOrNewline(token),
              token.trimmingCharacters(in: .whitespacesAndNewlines) == token else {
            return false
        }
        return true
    }

    public static func buildQuotaRequest(
        baseURL: String,
        bearerToken: String
    ) -> (urlString: String, headers: [String: String])? {
        guard let normalized = normalizeBaseURL(baseURL),
              isValidBearerToken(bearerToken) else {
            return nil
        }
        let pathSuffix = normalized.lowercased().hasSuffix("/v1") ? "/quota" : "/v1/quota"
        let urlString = normalized + pathSuffix
        guard isSafePublicHTTPSURL(urlString) else { return nil }
        return (
            urlString: urlString,
            headers: [
                "Authorization": "Bearer \(bearerToken)",
                "Accept": "application/json"
            ]
        )
    }

    public static func buildModelsRequest(
        baseURL: String,
        bearerToken: String
    ) -> (urlString: String, headers: [String: String])? {
        guard let normalized = normalizeBaseURL(baseURL),
              isValidBearerToken(bearerToken) else {
            return nil
        }
        let pathSuffix = normalized.lowercased().hasSuffix("/v1") ? "/models" : "/v1/models"
        let urlString = normalized + pathSuffix
        guard isSafePublicHTTPSURL(urlString) else { return nil }
        return (
            urlString: urlString,
            headers: [
                "Authorization": "Bearer \(bearerToken)",
                "Accept": "application/json"
            ]
        )
    }

    public static func parseQuotaSnapshot(_ data: Data) -> AIGatewayQuotaSnapshot? {
        guard !data.isEmpty,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let obj = (root["quota"] as? [String: Any])
            ?? (root["data"] as? [String: Any])
            ?? root

        let usedLookup = ecosystemLookupFirstNonNull(obj, keys: ["used_credits", "usedCredits", "used"])
        let totalLookup = ecosystemLookupFirstNonNull(obj, keys: ["total_credits", "totalCredits", "limit", "total"])
        let remainingLookup = ecosystemLookupFirstNonNull(obj, keys: ["remaining_credits", "remainingCredits", "remaining"])
        let tokensLookup = ecosystemLookupFirstNonNull(obj, keys: ["used_tokens_today", "usedTokensToday", "tokens_today"])
        let percentLookup = ecosystemLookupFirstNonNull(obj, keys: ["usage_percent", "usagePercent"])

        var usedVal: Double? = nil
        if usedLookup.present {
            guard let parsed = ecosystemJSONNumberToDouble(usedLookup.value), parsed >= 0 else { return nil }
            usedVal = parsed
        }

        var totalVal: Double? = nil
        if totalLookup.present {
            guard let parsed = ecosystemJSONNumberToDouble(totalLookup.value), parsed >= 0 else { return nil }
            totalVal = parsed
        }

        var remainingVal: Double? = nil
        if remainingLookup.present {
            guard let parsed = ecosystemJSONNumberToDouble(remainingLookup.value), parsed >= 0 else { return nil }
            remainingVal = parsed
        }

        var tokensToday = 0
        if tokensLookup.present {
            guard let parsed = ecosystemJSONNumberToInt(tokensLookup.value), parsed >= 0 else { return nil }
            tokensToday = parsed
        }

        var explicitPercent: Double? = nil
        if percentLookup.present {
            guard let parsed = ecosystemJSONNumberToDouble(percentLookup.value) else { return nil }
            explicitPercent = parsed
        }

        guard usedVal != nil || totalVal != nil || remainingVal != nil || tokensLookup.present else {
            return nil
        }

        let totalCredits: Double
        if let t = totalVal {
            totalCredits = t
        } else if let u = usedVal, let r = remainingVal {
            let sum = u + r
            guard sum.isFinite else { return nil }
            totalCredits = sum
        } else if let r = remainingVal {
            totalCredits = r
        } else {
            totalCredits = usedVal ?? 0
        }

        let usedCredits: Double
        if let u = usedVal {
            usedCredits = u
        } else if let r = remainingVal {
            usedCredits = max(0, totalCredits - r)
        } else {
            usedCredits = 0
        }

        let remainingCredits: Double
        if let r = remainingVal {
            remainingCredits = r
        } else {
            remainingCredits = max(0, totalCredits - usedCredits)
        }

        guard totalCredits.isFinite, usedCredits.isFinite, remainingCredits.isFinite else {
            return nil
        }

        let rawPercent: Double
        if let explicitPercent {
            rawPercent = explicitPercent
        } else if totalCredits > 0 {
            rawPercent = (usedCredits / totalCredits) * 100.0
        } else {
            rawPercent = 0.0
        }
        let clampedPercent = rawPercent.isFinite ? min(100.0, max(0.0, rawPercent)) : 0.0

        let rawPlan = (obj["plan_name"] as? String)
            ?? (obj["planName"] as? String)
            ?? (obj["plan"] as? String)
            ?? (obj["tier"] as? String)
            ?? "Standard"
        let cleanPlan = rawPlan.trimmingCharacters(in: .whitespacesAndNewlines)
        let planName = (!cleanPlan.isEmpty && !ecosystemContainsControlOrNewline(cleanPlan)) ? cleanPlan : "Standard"

        let rawReset = (obj["reset_at"] as? String)
            ?? (obj["resetAt"] as? String)
            ?? (obj["reset_at_iso8601"] as? String)
            ?? (obj["resetAtISO8601"] as? String)
        let resetAtISO8601: String?
        if let candidate = rawReset?.trimmingCharacters(in: .whitespacesAndNewlines),
           !candidate.isEmpty,
           !ecosystemContainsControlOrNewline(candidate) {
            resetAtISO8601 = candidate
        } else {
            resetAtISO8601 = nil
        }

        let availableModels = extractModelIDs(
            from: obj["available_models"] ?? obj["availableModels"] ?? obj["models"]
        )

        return AIGatewayQuotaSnapshot(
            planName: planName,
            usedCredits: usedCredits,
            totalCredits: totalCredits,
            remainingCredits: remainingCredits,
            usedTokensToday: tokensToday,
            resetAtISO8601: resetAtISO8601,
            availableModels: availableModels,
            usagePercent: clampedPercent
        )
    }

    public static func parseModelsList(_ data: Data) -> [String] {
        guard !data.isEmpty,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return []
        }
        if let dataField = root["data"] {
            return extractModelIDs(from: dataField)
        }
        if let modelsField = root["models"] {
            return extractModelIDs(from: modelsField)
        }
        return []
    }

    private static func extractModelIDs(from raw: Any?) -> [String] {
        guard let list = raw as? [Any] else { return [] }
        var result: [String] = []
        var seen: Set<String> = []
        for item in list {
            if result.count >= 500 { break }
            let rawID: String?
            if let str = item as? String {
                rawID = str
            } else if let dict = item as? [String: Any] {
                rawID = (dict["id"] as? String) ?? (dict["name"] as? String)
            } else {
                rawID = nil
            }
            guard let candidate = rawID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !candidate.isEmpty,
                  candidate.count <= 160,
                  !ecosystemContainsControlOrNewline(candidate),
                  seen.insert(candidate).inserted else {
                continue
            }
            result.append(candidate)
        }
        return result
    }
}

// MARK: - #40 Instant Cloud Linux Sandbox Connector (Open-Core Broker)
