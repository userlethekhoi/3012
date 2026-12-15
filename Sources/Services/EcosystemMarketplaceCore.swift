import Foundation

// MARK: - Shared Pure-Swift Ecosystem Validators & JSON Helpers

func ecosystemContainsControlOrNewline(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v < 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 {
            return true
        }
    }
    return false
}

private func ecosystemContainsWhitespaceOrControl(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v <= 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 || scalar.properties.isWhitespace {
            return true
        }
    }
    return false
}

private func ecosystemIsASCIIAlphaNum(_ v: UInt32) -> Bool {
    (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
}

private func ecosystemIsASCIIHexDigit(_ v: UInt32) -> Bool {
    (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102)
}

private func ecosystemIsJSONBool(_ value: Any) -> Bool {
    #if os(Linux)
    return value is Bool
    #else
    if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
        return true
    }
    return false
    #endif
}

private func ecosystemJSONNumberToDouble(_ value: Any?) -> Double? {
    guard let value, !(value is NSNull), !ecosystemIsJSONBool(value) else { return nil }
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

private func ecosystemJSONNumberToInt(_ value: Any?) -> Int? {
    guard let value, !(value is NSNull), !ecosystemIsJSONBool(value) else { return nil }
    if let i = value as? Int { return i }
    if let i64 = value as? Int64 { return Int(exactly: i64) }
    if let u64 = value as? UInt64 { return Int(exactly: u64) }
    if let d = ecosystemJSONNumberToDouble(value) {
        guard d >= Double(Int.min), d < Double(Int.max), d.rounded(.towardZero) == d else {
            return nil
        }
        return Int(d)
    }
    return nil
}

private func ecosystemLookupFirstNonNull(_ dict: [String: Any], keys: [String]) -> (present: Bool, value: Any?) {
    for key in keys {
        if let val = dict[key], !(val is NSNull) {
            return (true, val)
        }
    }
    return (false, nil)
}

private func ecosystemIsStrictPublicHost(_ rawHost: String, requireLowercase: Bool) -> Bool {
    guard !rawHost.isEmpty,
          rawHost.count <= 253,
          !ecosystemContainsWhitespaceOrControl(rawHost),
          !rawHost.contains(":"),
          !rawHost.contains("["),
          !rawHost.contains("]") else {
        return false
    }

    let host = requireLowercase ? rawHost : rawHost.lowercased()
    guard !host.isEmpty,
          !host.hasPrefix("."),
          !host.hasSuffix("."),
          !host.hasPrefix("-"),
          !host.hasSuffix("-"),
          !host.contains("..") else {
        return false
    }

    if host == "localhost"
        || host.hasSuffix(".localhost")
        || host.hasSuffix(".local")
        || host.hasSuffix(".internal")
        || host.hasSuffix(".home.arpa")
        || host.hasSuffix(".localdomain") {
        return false
    }

    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2 else { return false }

    // Strict 4-octet decimal IPv4 check (blocks leading-zero octal + all RFC 6890 non-public blocks)
    if labels.count == 4 && labels.allSatisfy({ part in
        !part.isEmpty && part.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 })
    }) {
        if labels.contains(where: { $0.count > 1 && $0.hasPrefix("0") }) {
            return false
        }
        guard let o0 = Int(labels[0]), let o1 = Int(labels[1]),
              let o2 = Int(labels[2]), let o3 = Int(labels[3]),
              (0...255).contains(o0), (0...255).contains(o1),
              (0...255).contains(o2), (0...255).contains(o3) else {
            return false
        }
        if o0 == 0 || o0 == 10 || o0 == 127 { return false }
        if o0 == 100 && (64...127).contains(o1) { return false }
        if o0 == 169 && o1 == 254 { return false }
        if o0 == 172 && (16...31).contains(o1) { return false }
        if o0 == 192 && o1 == 0 && o2 == 0 { return false } // 192.0.0.0/24
        if o0 == 192 && o1 == 0 && o2 == 2 { return false } // 192.0.2.0/24 TEST-NET-1
        if o0 == 192 && o1 == 168 { return false }
        if o0 == 198 && (18...19).contains(o1) { return false } // 198.18.0.0/15
        if o0 == 198 && o1 == 51 && o2 == 100 { return false } // 198.51.100.0/24 TEST-NET-2
        if o0 == 203 && o1 == 0 && o2 == 113 { return false } // 203.0.113.0/24 TEST-NET-3
        if o0 >= 224 { return false }
        return true
    }

    // Strict DNS labels + alphabetic or punycode (`xn--`) TLD
    for label in labels {
        guard !label.isEmpty,
              label.count <= 63,
              !label.hasPrefix("-"),
              !label.hasSuffix("-") else {
            return false
        }
        for scalar in label.unicodeScalars {
            let v = scalar.value
            let isLowerAlpha = (v >= 97 && v <= 122)
            let isDigit = (v >= 48 && v <= 57)
            if isLowerAlpha || isDigit || v == 45 {
                continue
            }
            return false
        }
    }

    guard let tld = labels.last, tld.count >= 2 else { return false }
    let isAllAlphaTLD = tld.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 })
    let isPunycodeTLD = tld.hasPrefix("xn--") && tld.count >= 6
    return isAllAlphaTLD || isPunycodeTLD
}

/// Strict public HTTPS URL validator shared across AI Gateway, Cloud Linux Sandbox,
/// and Community Marketplace connectors to prevent SSRF, userinfo credential smuggling,
/// IPv6/octal/hex/shorthand IP bypasses, and local/private/RFC-6890 non-public network probing.
public func ecosystemIsSafePublicHTTPSURL(_ raw: String) -> Bool {
    guard !raw.isEmpty,
          raw.count <= 2048,
          !ecosystemContainsWhitespaceOrControl(raw),
          !raw.contains("\\") else {
        return false
    }

    guard let schemeRange = raw.range(of: "://") else { return false }
    let schemePart = String(raw[..<schemeRange.lowerBound]).lowercased()
    guard schemePart == "https" else { return false }

    let afterScheme = raw[schemeRange.upperBound...]
    let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
    let authority = String(afterScheme[..<authorityEnd])
    guard !authority.isEmpty,
          !authority.contains("@"),
          !authority.contains("["),
          !authority.contains("]") else {
        return false
    }

    let authorityHost: String
    if let colonIdx = authority.firstIndex(of: ":") {
        let afterColon = authority[authority.index(after: colonIdx)...]
        guard !afterColon.isEmpty,
              !afterColon.contains(":"),
              afterColon.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
              let parsedPort = Int(afterColon),
              (1...65535).contains(parsedPort) else {
            return false
        }
        authorityHost = String(authority[..<colonIdx])
    } else {
        authorityHost = authority
    }

    guard let comps = URLComponents(string: raw),
          comps.scheme?.lowercased() == "https",
          comps.user == nil,
          comps.password == nil,
          let parsedHost = comps.host,
          !parsedHost.isEmpty else {
        return false
    }

    if let port = comps.port, !(1...65535).contains(port) {
        return false
    }

    // Validate ASCII authorityHost directly so macOS 15 / iOS 18 IDNA-decoded `comps.host`
    // does not falsely reject valid ASCII Punycode domains (`xn--...`).
    guard ecosystemIsStrictPublicHost(authorityHost, requireLowercase: false) else {
        return false
    }

    return URL(string: raw) != nil
}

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

public enum SandboxTemplateKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case ubuntuFull = "ubuntu-full"
    case pythonAI = "python-ai"
    case nodeTS = "node-ts"
    case cppRust = "cpp-rust"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ubuntuFull: return "Ubuntu Dev"
        case .pythonAI: return "Python AI"
        case .nodeTS: return "Node 22 TS"
        case .cppRust: return "C++/Rust/Go"
        }
    }

    public var toolchainSummary: String {
        switch self {
        case .ubuntuFull: return "Ubuntu 24.04 • git, curl, tmux, build-essential, docker-cli"
        case .pythonAI: return "Python 3.12 • uv, pip, pytest, fastapi, numpy"
        case .nodeTS: return "Node 22 LTS • npm, pnpm, tsx, vitest, vite"
        case .cppRust: return "GCC 14, Clang, CMake, Cargo/Rust 1.80, Go 1.23"
        }
    }
}

public struct CloudSandboxSession: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let template: SandboxTemplateKind
    public let status: String
    public let region: String
    public let sshHost: String
    public let sshPort: Int
    public let sshUser: String
    public let previewURL: String?
    public let expiresAtISO8601: String?
    public let cpuCores: Int
    public let memoryMB: Int

    public init(
        id: String,
        template: SandboxTemplateKind,
        status: String,
        region: String,
        sshHost: String,
        sshPort: Int,
        sshUser: String,
        previewURL: String?,
        expiresAtISO8601: String?,
        cpuCores: Int,
        memoryMB: Int
    ) {
        self.id = id
        self.template = template
        self.status = status
        self.region = region
        self.sshHost = sshHost
        self.sshPort = sshPort
        self.sshUser = sshUser
        self.previewURL = previewURL
        self.expiresAtISO8601 = expiresAtISO8601
        self.cpuCores = cpuCores
        self.memoryMB = memoryMB
    }
}

public struct CloudSandboxExecResult: Codable, Equatable, Sendable {
    public let exitCode: Int
    public let stdout: String
    public let stderr: String
    public let durationMs: Int

    public init(exitCode: Int, stdout: String, stderr: String, durationMs: Int) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.durationMs = durationMs
    }
}

public enum CloudSandboxConnectorCore {
    public static let maxExecCommandBytes: Int = 8 * 1024
    public static let maxExecOutputChars: Int = 256 * 1024

    public static func isValidSandboxID(_ id: String) -> Bool {
        guard !id.isEmpty,
              id.count <= 96,
              !id.hasPrefix("-"),
              !id.contains("..") else {
            return false
        }
        for scalar in id.unicodeScalars {
            let v = scalar.value
            if ecosystemIsASCIIAlphaNum(v) || v == 95 || v == 45 {
                continue
            }
            return false
        }
        return true
    }

    public static func isValidRegion(_ region: String) -> Bool {
        guard region.count >= 2,
              region.count <= 32,
              !region.hasPrefix("-"),
              !region.hasSuffix("-") else {
            return false
        }
        for scalar in region.unicodeScalars {
            let v = scalar.value
            let isLowerAlpha = (v >= 97 && v <= 122)
            let isDigit = (v >= 48 && v <= 57)
            if isLowerAlpha || isDigit || v == 45 {
                continue
            }
            return false
        }
        return true
    }

    public static func isValidSSHUsername(_ user: String) -> Bool {
        guard !user.isEmpty, user.count <= 64 else { return false }
        var isFirst = true
        for scalar in user.unicodeScalars {
            let v = scalar.value
            if isFirst {
                isFirst = false
                if ecosystemIsASCIIAlphaNum(v) || v == 95 { // A-Za-z0-9_
                    continue
                }
                return false
            }
            if ecosystemIsASCIIAlphaNum(v) || v == 46 || v == 95 || v == 45 { // . _ -
                continue
            }
            return false
        }
        return true
    }

    public static func isValidSSHHost(_ host: String) -> Bool {
        ecosystemIsStrictPublicHost(host, requireLowercase: true)
    }

    public static func safeSSHCommand(for session: CloudSandboxSession) -> String? {
        guard isValidSSHUsername(session.sshUser),
              isValidSSHHost(session.sshHost),
              (1...65535).contains(session.sshPort) else {
            return nil
        }
        return "ssh -p \(session.sshPort) -- \(session.sshUser)@\(session.sshHost)"
    }

    public static func buildEndpointURL(baseURL: String, pathSuffix: String) -> String? {
        guard !ecosystemContainsControlOrNewline(baseURL),
              !ecosystemContainsWhitespaceOrControl(pathSuffix),
              !pathSuffix.contains("\\"),
              !pathSuffix.contains("@"),
              !pathSuffix.contains("?"),
              !pathSuffix.contains("#") else {
            return nil
        }

        var cleanBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        while cleanBase.hasSuffix("/") {
            cleanBase.removeLast()
        }
        guard let baseComps = URLComponents(string: cleanBase),
              baseComps.query == nil,
              baseComps.fragment == nil,
              ecosystemIsSafePublicHTTPSURL(cleanBase) else {
            return nil
        }

        let normalizedSuffix: String
        if pathSuffix.isEmpty || pathSuffix == "/" {
            normalizedSuffix = ""
        } else {
            let rawPath = pathSuffix.hasPrefix("/") ? pathSuffix : ("/" + pathSuffix)
            if rawPath.contains("//") { return nil }
            let segments = rawPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            for seg in segments {
                if seg.isEmpty || seg == "." || seg == ".." {
                    return nil
                }
            }
            normalizedSuffix = rawPath
        }

        let full = cleanBase + normalizedSuffix
        return ecosystemIsSafePublicHTTPSURL(full) ? full : nil
    }

    public static func buildProvisionPayload(
        template: SandboxTemplateKind,
        region: String,
        ttlMinutes: Int
    ) -> Data? {
        let cleanRegion = region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidRegion(cleanRegion) else { return nil }
        let clampedTTL = min(240, max(15, ttlMinutes))
        let payload: [String: Any] = [
            "template": template.rawValue,
            "region": cleanRegion,
            "ttl_minutes": clampedTTL
        ]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    public static func buildExecPayload(command: String, timeoutSeconds: Int) -> Data? {
        guard !command.contains("\0"),
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              command.utf8.count <= maxExecCommandBytes else {
            return nil
        }
        let clampedTimeout = min(120, max(5, timeoutSeconds))
        let payload: [String: Any] = [
            "command": command,
            "timeout_seconds": clampedTimeout
        ]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    public static func parseSandboxSession(_ data: Data) -> CloudSandboxSession? {
        guard !data.isEmpty,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let dict = (root["sandbox"] as? [String: Any])
            ?? (root["data"] as? [String: Any])
            ?? root
        return parseSandboxDictionary(dict)
    }

    public static func parseSandboxListStrict(_ data: Data) -> [CloudSandboxSession]? {
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        let rawItems: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            rawItems = arr
        } else if let dict = json as? [String: Any] {
            if let sandboxes = dict["sandboxes"] as? [[String: Any]] {
                rawItems = sandboxes
            } else if let dataArr = dict["data"] as? [[String: Any]] {
                rawItems = dataArr
            } else if let items = dict["items"] as? [[String: Any]] {
                rawItems = items
            } else {
                return nil
            }
        } else {
            return nil
        }

        var sessions: [CloudSandboxSession] = []
        var seenIDs: Set<String> = []
        for item in rawItems {
            if sessions.count >= 100 { break }
            if let session = parseSandboxDictionary(item),
               seenIDs.insert(session.id).inserted {
                sessions.append(session)
            }
        }
        return sessions
    }

    public static func parseSandboxList(_ data: Data) -> [CloudSandboxSession] {
        parseSandboxListStrict(data) ?? []
    }

    public static func parseExecResult(_ data: Data) -> CloudSandboxExecResult? {
        guard !data.isEmpty,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let obj = (root["result"] as? [String: Any])
            ?? (root["data"] as? [String: Any])
            ?? root

        let exitLookup = ecosystemLookupFirstNonNull(obj, keys: ["exit_code", "exitCode"])
        guard exitLookup.present,
              let exitCode = ecosystemJSONNumberToInt(exitLookup.value) else {
            return nil
        }

        let durationLookup = ecosystemLookupFirstNonNull(obj, keys: ["duration_ms", "durationMs"])
        var durationMs = 0
        if durationLookup.present {
            guard let parsed = ecosystemJSONNumberToInt(durationLookup.value), parsed >= 0 else {
                return nil
            }
            durationMs = parsed
        }

        let rawStdout = (obj["stdout"] as? String) ?? ""
        let rawStderr = (obj["stderr"] as? String) ?? ""
        return CloudSandboxExecResult(
            exitCode: exitCode,
            stdout: String(rawStdout.prefix(maxExecOutputChars)),
            stderr: String(rawStderr.prefix(maxExecOutputChars)),
            durationMs: durationMs
        )
    }

    private static func parseSandboxDictionary(_ dict: [String: Any]) -> CloudSandboxSession? {
        guard let rawID = (dict["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              isValidSandboxID(rawID) else {
            return nil
        }

        let rawTemplate = ((dict["template"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let template: SandboxTemplateKind
        if let exact = SandboxTemplateKind(rawValue: rawTemplate) {
            template = exact
        } else if rawTemplate.contains("python") {
            template = .pythonAI
        } else if rawTemplate.contains("node") || rawTemplate.contains("ts") {
            template = .nodeTS
        } else if rawTemplate.contains("cpp") || rawTemplate.contains("rust") || rawTemplate.contains("go") {
            template = .cppRust
        } else {
            template = .ubuntuFull
        }

        let rawStatus = ((dict["status"] as? String) ?? "running").trimmingCharacters(in: .whitespacesAndNewlines)
        let status = (!rawStatus.isEmpty && !ecosystemContainsControlOrNewline(rawStatus)) ? rawStatus : "unknown"

        let rawRegion = ((dict["region"] as? String) ?? "us-east").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let region = isValidRegion(rawRegion) ? rawRegion : "us-east"

        let hostLookup = ecosystemLookupFirstNonNull(dict, keys: ["ssh_host", "sshHost"])
        let sshHost: String
        if hostLookup.present {
            guard let hostStr = hostLookup.value as? String else { return nil }
            let trimmedHost = hostStr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedHost.isEmpty {
                sshHost = ""
            } else {
                guard isValidSSHHost(trimmedHost) else {
                    return nil
                }
                sshHost = trimmedHost
            }
        } else {
            sshHost = ""
        }

        let portLookup = ecosystemLookupFirstNonNull(dict, keys: ["ssh_port", "sshPort"])
        let sshPort: Int
        if portLookup.present {
            guard let parsedPort = ecosystemJSONNumberToInt(portLookup.value),
                  (1...65535).contains(parsedPort) else {
                return nil
            }
            sshPort = parsedPort
        } else {
            sshPort = 22
        }

        let userLookup = ecosystemLookupFirstNonNull(dict, keys: ["ssh_user", "sshUser"])
        let sshUser: String
        if userLookup.present {
            guard let userStr = userLookup.value as? String else { return nil }
            let trimmedUser = userStr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidSSHUsername(trimmedUser) else {
                return nil
            }
            sshUser = trimmedUser
        } else {
            sshUser = "developer"
        }

        let rawPreview = ((dict["preview_url"] as? String) ?? (dict["previewURL"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let previewURL: String?
        if let candidate = rawPreview, !candidate.isEmpty, ecosystemIsSafePublicHTTPSURL(candidate) {
            previewURL = candidate
        } else {
            previewURL = nil
        }

        let rawExpires = ((dict["expires_at"] as? String) ?? (dict["expiresAt"] as? String) ?? (dict["expires_at_iso8601"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let expiresAt: String?
        if let candidate = rawExpires,
           !candidate.isEmpty,
           !ecosystemContainsControlOrNewline(candidate) {
            expiresAt = candidate
        } else {
            expiresAt = nil
        }

        let cpuLookup = ecosystemLookupFirstNonNull(dict, keys: ["cpu_cores", "cpuCores"])
        let cpuCores: Int
        if cpuLookup.present {
            guard let parsedCPU = ecosystemJSONNumberToInt(cpuLookup.value) else { return nil }
            cpuCores = min(64, max(1, parsedCPU))
        } else {
            cpuCores = 2
        }

        let memLookup = ecosystemLookupFirstNonNull(dict, keys: ["memory_mb", "memoryMB"])
        let memoryMB: Int
        if memLookup.present {
            guard let parsedMem = ecosystemJSONNumberToInt(memLookup.value) else { return nil }
            memoryMB = min(262_144, max(256, parsedMem))
        } else {
            memoryMB = 2048
        }

        return CloudSandboxSession(
            id: rawID,
            template: template,
            status: status,
            region: region,
            sshHost: sshHost,
            sshPort: sshPort,
            sshUser: sshUser,
            previewURL: previewURL,
            expiresAtISO8601: expiresAt,
            cpuCores: cpuCores,
            memoryMB: memoryMB
        )
    }
}

// MARK: - #41 Community Themes, Skills & Templates Marketplace

public enum MarketplaceItemKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case theme
    case skill
    case template

    public var id: String { rawValue }
}

public struct MarketplaceTemplateFile: Codable, Equatable, Sendable {
    public let relativePath: String
    public let content: String

    public init(relativePath: String, content: String) {
        self.relativePath = relativePath
        self.content = content
    }
}

public struct MarketplaceCatalogItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let kind: MarketplaceItemKind
    public let name: String
    public let author: String
    public let version: String
    public let summary: String
    public let tags: [String]
    public let accentHex: String?
    public let skillMarkdown: String?
    public let templateFiles: [MarketplaceTemplateFile]
    public let homepageURL: String?

    public init(
        id: String,
        kind: MarketplaceItemKind,
        name: String,
        author: String,
        version: String,
        summary: String,
        tags: [String] = [],
        accentHex: String? = nil,
        skillMarkdown: String? = nil,
        templateFiles: [MarketplaceTemplateFile] = [],
        homepageURL: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.author = author
        self.version = version
        self.summary = summary
        self.tags = tags
        self.accentHex = accentHex
        self.skillMarkdown = skillMarkdown
        self.templateFiles = templateFiles
        self.homepageURL = homepageURL
    }
}

public enum CommunityMarketplaceCore {
    public static let maxCatalogJSONBytes: Int = 1024 * 1024
    public static let maxFilesPerTemplate: Int = 20
    public static let maxTemplateFileBytes: Int = 256 * 1024
    public static let maxSkillMarkdownBytes: Int = 64 * 1024

    public static let blockedInstallComponents: Set<String> = [
        ".git", ".ssh", ".aws", ".3012", ".3012meta", ".externalmirror"
    ]

    public static let builtInCatalog: [MarketplaceCatalogItem] = [
        // 4 Community Themes
        MarketplaceCatalogItem(
            id: "theme-cyber-mint",
            kind: .theme,
            name: "Cyber Mint Accent",
            author: "3012 Community",
            version: "1.0.0",
            summary: "High-contrast emerald-mint IDE accent built for OLED dark mode clarity.",
            tags: ["theme", "dark", "mint", "oled"],
            accentHex: "#10B981",
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "theme-solar-amber",
            kind: .theme,
            name: "Solar Amber Accent",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Warm amber syntax focus accent inspired by retro CRT terminals and Gruvbox.",
            tags: ["theme", "amber", "warm", "terminal"],
            accentHex: "#F59E0B",
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "theme-electric-violet",
            kind: .theme,
            name: "Electric Violet Accent",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Vibrant violet IDE chrome accent tuned for Dracula and Tokyo Night palettes.",
            tags: ["theme", "violet", "purple", "dracula"],
            accentHex: "#8B5CF6",
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "theme-ocean-cyan",
            kind: .theme,
            name: "Ocean Cyan Accent",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Crisp electric cyan highlight designed for long late-night Swift & Python sessions.",
            tags: ["theme", "cyan", "ocean", "minimal"],
            accentHex: "#06B6D4",
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),

        // 4 Community AI Skills
        MarketplaceCatalogItem(
            id: "skill-swift-concurrency",
            kind: .skill,
            name: "Swift Concurrency Reviewer",
            author: "3012 Community",
            version: "1.1.0",
            summary: "Audits MainActor isolation, Task cancellation, Sendable safety, and race conditions.",
            tags: ["swift", "concurrency", "ios", "audit"],
            skillMarkdown: """
            # Swift Concurrency Reviewer

            Review Swift async/await code with strict Swift 5.10 & iOS 15.0+ discipline:
            - Verify `@MainActor` isolation on UI state mutations and `ObservableObject` updates.
            - Ensure every spawned `Task` handle is cancelled on view disappear or workspace switch.
            - Check monotonic run IDs so stale async results never overwrite newer UI state.
            - Confirm `Sendable` conformance on cross-actor envelopes and avoid blocking the main thread with disk/network I/O.
            - Suggest minimal, atomic diffs with clear explanations.
            """,
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "skill-api-hardening",
            kind: .skill,
            name: "REST API Security Auditor",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Checks SSRF defenses, auth boundaries, payload caps, injection vectors, and secret hygiene.",
            tags: ["security", "api", "ssrf", "backend"],
            skillMarkdown: """
            # REST API Security Auditor

            Inspect HTTP clients, endpoints, and webhooks for real-world vulnerabilities:
            - Enforce strict HTTPS, reject private/loopback/link-local hosts, and sanitize redirects (strip Authorization/Cookie across hosts).
            - Bound request and response bodies to prevent OOM DoS.
            - Verify parameterized SQL queries, path traversal guards, and strict input length/character validation.
            - Flag any hardcoded keys, tokens, or secrets logged in plaintext.
            """,
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "skill-sql-tuning",
            kind: .skill,
            name: "SQL Query & Index Optimizer",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Analyzes SQLite/PostgreSQL/MySQL queries, eliminates N+1 scans, and recommends composite indexes.",
            tags: ["sql", "postgres", "sqlite", "performance"],
            skillMarkdown: """
            # SQL Query & Index Optimizer

            Optimize database schemas and queries without changing business semantics:
            - Identify full table scans, unindexed foreign keys, and non-sargable `WHERE` predicates.
            - Recommend minimal composite indexes ordered by equality columns before range columns.
            - Rewrite correlated subqueries or N+1 loops into set-based joins or CTEs.
            - Always include `EXPLAIN QUERY PLAN` / `EXPLAIN ANALYZE` verification commands.
            """,
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "skill-release-notes",
            kind: .skill,
            name: "Release Notes & SemVer Drafter",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Turns git commits and diffs into structured Keep-a-Changelog release notes and migration steps.",
            tags: ["git", "changelog", "semver", "docs"],
            skillMarkdown: """
            # Release Notes & SemVer Drafter

            Synthesize commit history and diffs into clean public release notes:
            - Group items under Added, Changed, Fixed, and Security headings.
            - Recommend the next SemVer bump (MAJOR / MINOR / PATCH) with concrete rationale.
            - Call out breaking changes, schema migrations, and upgrade instructions clearly.
            - Keep descriptions concise, user-focused, and free of internal secrets.
            """,
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),

        // 4 Starter Templates
        MarketplaceCatalogItem(
            id: "template-fastapi-service",
            kind: .template,
            name: "FastAPI Microservice",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Production-structured Python FastAPI API with health checks, Pydantic validation, and pytest test.",
            tags: ["python", "fastapi", "api", "backend"],
            templateFiles: [
                MarketplaceTemplateFile(
                    relativePath: "main.py",
                    content: """
                    from fastapi import FastAPI
                    from pydantic import BaseModel, Field

                    app = FastAPI(title="3012 FastAPI Starter", version="1.0.0")


                    class ItemCreate(BaseModel):
                        name: str = Field(..., min_length=1, max_length=120)
                        completed: bool = False


                    ITEMS: list[dict] = []


                    @app.get("/health")
                    def health() -> dict:
                        return {"status": "ok", "count": len(ITEMS)}


                    @app.get("/items")
                    def list_items() -> dict:
                        return {"items": ITEMS}


                    @app.post("/items", status_code=201)
                    def create_item(item: ItemCreate) -> dict:
                        entry = {"id": len(ITEMS) + 1, "name": item.name, "completed": item.completed}
                        ITEMS.append(entry)
                        return entry
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "requirements.txt",
                    content: """
                    fastapi==0.115.6
                    uvicorn[standard]==0.32.1
                    pydantic==2.10.3
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "README.md",
                    content: """
                    # FastAPI Microservice Starter

                    Generated from 3012 Community Marketplace.

                    ## Run Locally or in Cloud Linux Sandbox
                    ```bash
                    pip install -r requirements.txt
                    uvicorn main:app --reload --port 8000
                    ```
                    """
                )
            ],
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "template-vite-vanilla-web",
            kind: .template,
            name: "Vite / Vanilla Web Starter",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Zero-build responsive HTML/CSS/ES6 starter ready for 3012 Built-in Live Server hot reload.",
            tags: ["web", "html", "css", "javascript", "vite"],
            templateFiles: [
                MarketplaceTemplateFile(
                    relativePath: "index.html",
                    content: """
                    <!DOCTYPE html>
                    <html lang="en">
                    <head>
                      <meta charset="UTF-8" />
                      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
                      <title>3012 Web Starter</title>
                      <link rel="stylesheet" href="styles.css" />
                    </head>
                    <body>
                      <main class="card">
                        <span class="badge">3012 Live Server Ready</span>
                        <h1>Build Fast on iOS</h1>
                        <p>Edit <code>app.js</code> or <code>styles.css</code> to preview instant hot reloads.</p>
                        <button id="counter-btn" type="button">Clicks: 0</button>
                      </main>
                      <script type="module" src="app.js"></script>
                    </body>
                    </html>
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "styles.css",
                    content: """
                    :root {
                      color-scheme: dark;
                      --bg: #0b1020;
                      --surface: #141c33;
                      --accent: #38bdf8;
                      --text: #e2e8f0;
                    }
                    * { box-sizing: border-box; }
                    body {
                      margin: 0;
                      min-height: 100vh;
                      display: grid;
                      place-items: center;
                      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
                      background: radial-gradient(circle at top, #172554, var(--bg));
                      color: var(--text);
                      padding: 24px;
                    }
                    .card {
                      width: min(460px, 100%);
                      background: var(--surface);
                      border: 1px solid rgba(255, 255, 255, 0.12);
                      border-radius: 16px;
                      padding: 28px;
                    }
                    .badge {
                      display: inline-block;
                      font-size: 12px;
                      font-weight: 700;
                      color: var(--accent);
                      background: rgba(56, 189, 248, 0.14);
                      padding: 4px 10px;
                      border-radius: 999px;
                    }
                    button {
                      margin-top: 12px;
                      background: var(--accent);
                      color: #082f49;
                      border: none;
                      border-radius: 10px;
                      padding: 10px 18px;
                      font-weight: 700;
                      cursor: pointer;
                    }
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "app.js",
                    content: """
                    let clicks = 0;
                    const button = document.getElementById("counter-btn");
                    if (button) {
                      button.addEventListener("click", () => {
                        clicks += 1;
                        button.textContent = `Clicks: ${clicks}`;
                      });
                    }
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "README.md",
                    content: """
                    # Vite / Vanilla Web Starter

                    Open `index.html` in 3012 IDE and start Live Server (`localhost:5500`) for instant preview.
                    """
                )
            ],
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "template-cpp20-cp",
            kind: .template,
            name: "C++20 CP Starter",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Fast I/O C++20 competitive programming template with Makefile and sample test input.",
            tags: ["cpp", "c++20", "algorithms", "competitive"],
            templateFiles: [
                MarketplaceTemplateFile(
                    relativePath: "main.cpp",
                    content: """
                    #include <algorithm>
                    #include <iostream>
                    #include <vector>

                    int main() {
                        std::ios::sync_with_stdio(false);
                        std::cin.tie(nullptr);

                        int n = 0;
                        if (!(std::cin >> n) || n < 0) {
                            return 0;
                        }
                        std::vector<long long> values(static_cast<size_t>(n));
                        long long sum = 0;
                        for (int i = 0; i < n; ++i) {
                            std::cin >> values[static_cast<size_t>(i)];
                            sum += values[static_cast<size_t>(i)];
                        }
                        std::sort(values.begin(), values.end());
                        std::cout << "count=" << n << " sum=" << sum << "\\n";
                        return 0;
                    }
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "Makefile",
                    content: """
                    CXX ?= g++
                    CXXFLAGS ?= -std=c++20 -O2 -Wall -Wextra

                    all: main

                    main: main.cpp
                    \t$(CXX) $(CXXFLAGS) main.cpp -o main

                    run: main
                    \t./main < input.txt

                    clean:
                    \trm -f main
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "input.txt",
                    content: """
                    5
                    10 3 7 2 8
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "README.md",
                    content: """
                    # C++20 Competitive Programming Starter

                    Compile and test via `make run` on your VPS or Cloud Linux Sandbox.
                    """
                )
            ],
            homepageURL: "https://github.com/userlethekhoi/3012"
        ),
        MarketplaceCatalogItem(
            id: "template-node-rest-api",
            kind: .template,
            name: "Node REST API Starter",
            author: "3012 Community",
            version: "1.0.0",
            summary: "Zero-dependency Node.js 22 HTTP JSON REST API with health endpoint and structured routing.",
            tags: ["nodejs", "javascript", "rest", "api"],
            templateFiles: [
                MarketplaceTemplateFile(
                    relativePath: "server.js",
                    content: """
                    import http from "node:http";

                    const PORT = Number(process.env.PORT || 3000);
                    const tasks = [{ id: 1, title: "Ship from 3012 IDE", done: false }];

                    function sendJSON(res, status, payload) {
                      const body = JSON.stringify(payload);
                      res.writeHead(status, {
                        "Content-Type": "application/json; charset=utf-8",
                        "Content-Length": Buffer.byteLength(body),
                      });
                      res.end(body);
                    }

                    const server = http.createServer((req, res) => {
                      const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
                      if (req.method === "GET" && url.pathname === "/health") {
                        return sendJSON(res, 200, { status: "ok", uptimeSeconds: Math.floor(process.uptime()) });
                      }
                      if (req.method === "GET" && url.pathname === "/tasks") {
                        return sendJSON(res, 200, { tasks });
                      }
                      return sendJSON(res, 404, { error: "Not found" });
                    });

                    server.listen(PORT, "127.0.0.1", () => {
                      console.log(`Node REST API listening on http://127.0.0.1:${PORT}`);
                    });
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "package.json",
                    content: """
                    {
                      "name": "3012-node-rest-starter",
                      "version": "1.0.0",
                      "type": "module",
                      "scripts": {
                        "start": "node server.js"
                      }
                    }
                    """
                ),
                MarketplaceTemplateFile(
                    relativePath: "README.md",
                    content: """
                    # Node REST API Starter

                    Zero-dependency ESM REST server for Node.js 22+.

                    ```bash
                    npm start
                    ```
                    """
                )
            ],
            homepageURL: "https://github.com/userlethekhoi/3012"
        )
    ]

    public static func isValidHexColor(_ raw: String) -> Bool {
        guard raw.count == 7, raw.hasPrefix("#") else { return false }
        for scalar in raw.dropFirst().unicodeScalars {
            if !ecosystemIsASCIIHexDigit(scalar.value) {
                return false
            }
        }
        return true
    }

    public static func isAllowedInstallRelativePath(_ rawPath: String) -> Bool {
        guard !rawPath.isEmpty,
              !ecosystemContainsControlOrNewline(rawPath),
              rawPath.trimmingCharacters(in: .whitespacesAndNewlines) == rawPath,
              AgentFilePatchEngine.isSafeRelativePath(rawPath),
              !AgentContextSecretGuard.isSensitivePath(rawPath) else {
            return false
        }
        let cleaned = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
        let components = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for part in components {
            let lower = part.lowercased()
            if part.isEmpty || part == "." || part == ".." {
                return false
            }
            if blockedInstallComponents.contains(lower) || lower.hasPrefix(".env") {
                return false
            }
        }
        return true
    }

    public static func isValidTemplateFolderName(_ rawName: String) -> Bool {
        guard !rawName.isEmpty,
              rawName.count <= 64,
              !rawName.hasPrefix("."),
              !rawName.hasPrefix("-"),
              !rawName.contains("..") else {
            return false
        }
        for scalar in rawName.unicodeScalars {
            let v = scalar.value
            if ecosystemIsASCIIAlphaNum(v) || v == 46 || v == 95 || v == 45 { // . _ -
                continue
            }
            return false
        }
        let lower = rawName.lowercased()
        guard !blockedInstallComponents.contains(lower),
              !lower.hasPrefix(".env"),
              !AgentContextSecretGuard.isSensitivePath(rawName) else {
            return false
        }
        return true
    }

    public static func parseRemoteCatalogJSON(_ data: Data) -> [MarketplaceCatalogItem]? {
        guard !data.isEmpty,
              data.count <= maxCatalogJSONBytes,
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }

        let rawEntries: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            rawEntries = arr
        } else if let dict = json as? [String: Any] {
            if let items = dict["items"] as? [[String: Any]] {
                rawEntries = items
            } else if let catalog = dict["catalog"] as? [[String: Any]] {
                rawEntries = catalog
            } else {
                return nil
            }
        } else {
            return nil
        }

        var parsed: [MarketplaceCatalogItem] = []
        var usedIDsLower: Set<String> = []

        for entry in rawEntries {
            if parsed.count >= 200 { break }
            guard let rawID = (entry["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawID.isEmpty,
                  rawID.count <= 96,
                  !ecosystemContainsControlOrNewline(rawID),
                  let rawKind = (entry["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let kind = MarketplaceItemKind(rawValue: rawKind),
                  let rawName = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawName.isEmpty,
                  rawName.count <= 120,
                  !ecosystemContainsControlOrNewline(rawName),
                  let rawSummary = (entry["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawSummary.isEmpty,
                  rawSummary.count <= 400,
                  !ecosystemContainsControlOrNewline(rawSummary) else {
                continue
            }

            let rawAuthor = ((entry["author"] as? String) ?? "Community").trimmingCharacters(in: .whitespacesAndNewlines)
            let author = (!rawAuthor.isEmpty && rawAuthor.count <= 80 && !ecosystemContainsControlOrNewline(rawAuthor)) ? rawAuthor : "Community"

            let rawVersion = ((entry["version"] as? String) ?? "1.0.0").trimmingCharacters(in: .whitespacesAndNewlines)
            let version = (!rawVersion.isEmpty && rawVersion.count <= 32 && !ecosystemContainsControlOrNewline(rawVersion)) ? rawVersion : "1.0.0"

            var tags: [String] = []
            var seenTags: Set<String> = []
            if let rawTags = entry["tags"] as? [String] {
                for t in rawTags {
                    if tags.count >= 12 { break }
                    let cleanTag = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanTag.isEmpty && cleanTag.count <= 32 && !ecosystemContainsControlOrNewline(cleanTag) {
                        if seenTags.insert(cleanTag.lowercased()).inserted {
                            tags.append(cleanTag)
                        }
                    }
                }
            }

            let rawHex = ((entry["accentHex"] as? String) ?? (entry["accent_hex"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let validAccentHex: String?
            if let candidateHex = rawHex, isValidHexColor(candidateHex) {
                validAccentHex = candidateHex.uppercased()
            } else {
                validAccentHex = nil
            }

            let rawSkill = (entry["skillMarkdown"] as? String) ?? (entry["skill_markdown"] as? String)
            let validSkillMarkdown: String?
            if let skillText = rawSkill,
               !skillText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               skillText.utf8.count <= maxSkillMarkdownBytes,
               !skillText.contains("\0") {
                validSkillMarkdown = skillText
            } else {
                validSkillMarkdown = nil
            }

            var validFiles: [MarketplaceTemplateFile] = []
            var seenFilePathsLower: Set<String> = []
            var acceptedNormalizedPaths: [String] = []
            let rawFileDicts = (entry["templateFiles"] as? [[String: Any]])
                ?? (entry["template_files"] as? [[String: Any]])
                ?? []
            for fileDict in rawFileDicts {
                if validFiles.count >= maxFilesPerTemplate { break }
                guard let rawPath = (fileDict["relativePath"] as? String)
                        ?? (fileDict["relative_path"] as? String)
                        ?? (fileDict["path"] as? String),
                      let content = fileDict["content"] as? String,
                      isAllowedInstallRelativePath(rawPath),
                      content.utf8.count <= maxTemplateFileBytes,
                      !content.contains("\0") else {
                    continue
                }
                let cleanedPath = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
                let lowerPath = cleanedPath.lowercased()
                guard !seenFilePathsLower.contains(lowerPath) else { continue }
                let candidatePaths = acceptedNormalizedPaths + [cleanedPath]
                guard !hasFileVsDirectoryCollision(normalizedPaths: candidatePaths) else { continue }
                seenFilePathsLower.insert(lowerPath)
                acceptedNormalizedPaths.append(cleanedPath)
                validFiles.append(MarketplaceTemplateFile(relativePath: cleanedPath, content: content))
            }

            let rawHomepage = ((entry["homepageURL"] as? String) ?? (entry["homepage_url"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let validHomepage: String?
            if let candidateURL = rawHomepage, ecosystemIsSafePublicHTTPSURL(candidateURL) {
                validHomepage = candidateURL
            } else {
                validHomepage = nil
            }

            // Enforce kind-specific payload integrity BEFORE consuming a unique ID slot
            switch kind {
            case .theme:
                guard validAccentHex != nil else { continue }
            case .skill:
                guard validSkillMarkdown != nil, !slugifySkillID(rawID).isEmpty else { continue }
            case .template:
                guard !validFiles.isEmpty else { continue }
            }

            // Disambiguate duplicate IDs deterministically
            var uniqueID = rawID
            if !usedIDsLower.insert(uniqueID.lowercased()).inserted {
                var suffix = 2
                while true {
                    let candidate = "\(rawID)-\(suffix)"
                    if usedIDsLower.insert(candidate.lowercased()).inserted {
                        uniqueID = candidate
                        break
                    }
                    suffix += 1
                }
            }

            let item = MarketplaceCatalogItem(
                id: uniqueID,
                kind: kind,
                name: rawName,
                author: author,
                version: version,
                summary: rawSummary,
                tags: tags,
                accentHex: validAccentHex,
                skillMarkdown: validSkillMarkdown,
                templateFiles: validFiles,
                homepageURL: validHomepage
            )
            if kind == .skill, safeSkillRelativePath(for: item) == nil {
                continue
            }
            parsed.append(item)
        }

        return parsed
    }

    public static func filterCatalog(
        _ items: [MarketplaceCatalogItem],
        kind: MarketplaceItemKind?,
        query: String
    ) -> [MarketplaceCatalogItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            if let kind, item.kind != kind {
                return false
            }
            if trimmed.isEmpty {
                return true
            }
            if item.name.lowercased().contains(trimmed)
                || item.summary.lowercased().contains(trimmed)
                || item.author.lowercased().contains(trimmed)
                || item.id.lowercased().contains(trimmed) {
                return true
            }
            return item.tags.contains { $0.lowercased().contains(trimmed) }
        }
    }

    public static func safeSkillRelativePath(for item: MarketplaceCatalogItem) -> String? {
        guard item.kind == .skill else { return nil }
        let slug = slugifySkillID(item.id)
        guard !slug.isEmpty else { return nil }
        let path = ".3012/skills/\(slug).md"
        guard AgentFilePatchEngine.isSafeRelativePath(path),
              !AgentContextSecretGuard.isSensitivePath(path) else {
            return nil
        }
        return path
    }

    public static func safeTemplateInstallFiles(
        for item: MarketplaceCatalogItem,
        folderName: String
    ) -> [(relativePath: String, content: String)]? {
        guard item.kind == .template,
              !item.templateFiles.isEmpty,
              item.templateFiles.count <= maxFilesPerTemplate else {
            return nil
        }
        let cleanFolder = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidTemplateFolderName(cleanFolder) else {
            return nil
        }

        var result: [(relativePath: String, content: String)] = []
        var seenTargetsLower: Set<String> = []

        for file in item.templateFiles {
            guard isAllowedInstallRelativePath(file.relativePath),
                  file.content.utf8.count <= maxTemplateFileBytes,
                  !file.content.contains("\0") else {
                return nil
            }
            let cleanedRel = file.relativePath.hasPrefix("./")
                ? String(file.relativePath.dropFirst(2))
                : file.relativePath
            let targetPath = "\(cleanFolder)/\(cleanedRel)"
            guard isAllowedInstallRelativePath(targetPath) else {
                return nil
            }
            guard seenTargetsLower.insert(targetPath.lowercased()).inserted else {
                return nil
            }
            result.append((relativePath: targetPath, content: file.content))
        }

        guard !result.isEmpty,
              !hasFileVsDirectoryCollision(normalizedPaths: result.map(\.relativePath)) else {
            return nil
        }
        return result
    }

    private static func hasFileVsDirectoryCollision(normalizedPaths: [String]) -> Bool {
        var filePathsLower: Set<String> = []
        var ancestorDirPrefixesLower: Set<String> = []
        for path in normalizedPaths {
            let lower = path.lowercased()
            filePathsLower.insert(lower)
            let parts = lower.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count > 1 {
                var prefix = ""
                for idx in 0..<(parts.count - 1) {
                    prefix = prefix.isEmpty ? String(parts[idx]) : "\(prefix)/\(parts[idx])"
                    ancestorDirPrefixesLower.insert(prefix)
                }
            }
        }
        for filePath in filePathsLower where ancestorDirPrefixesLower.contains(filePath) {
            return true
        }
        return false
    }

    private static func slugifySkillID(_ raw: String) -> String {
        var out = ""
        var prevDash = false
        for scalar in raw.lowercased().unicodeScalars {
            let v = scalar.value
            if (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                out.unicodeScalars.append(scalar)
                prevDash = false
            } else if v == 45 || v == 95 || v == 46 || v == 32 {
                if !out.isEmpty && !prevDash {
                    out.append("-")
                    prevDash = true
                }
            }
            if out.count >= 64 { break }
        }
        while out.hasSuffix("-") {
            out.removeLast()
        }
        return out
    }
}

// MARK: - #42 Project Showcase Card & Changelog Generator

public struct ShowcaseLanguageStat: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let language: String
    public let fileCount: Int
    public let lineCount: Int
    public let percentage: Double

    public init(
        id: String,
        language: String,
        fileCount: Int,
        lineCount: Int,
        percentage: Double
    ) {
        self.id = id
        self.language = language
        self.fileCount = fileCount
        self.lineCount = lineCount
        self.percentage = percentage
    }
}

public struct ProjectShowcaseStats: Codable, Equatable, Sendable {
    public let projectName: String
    public let totalFiles: Int
    public let totalLines: Int
    public let languages: [ShowcaseLanguageStat]
    public let topLevelEntries: [String]
    public let highlights: [String]

    public init(
        projectName: String,
        totalFiles: Int,
        totalLines: Int,
        languages: [ShowcaseLanguageStat],
        topLevelEntries: [String],
        highlights: [String]
    ) {
        self.projectName = projectName
        self.totalFiles = totalFiles
        self.totalLines = totalLines
        self.languages = languages
        self.topLevelEntries = topLevelEntries
        self.highlights = highlights
    }
}

public enum ShowcasePostStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case githubReadme
    case linkedIn
    case xThread
    case releaseChangelog

    public var id: String { rawValue }
}

public enum ShowcaseCardCore {
    public static let ignoredShowcaseComponents: Set<String> = [
        ".git", ".ssh", ".aws", ".3012", ".3012meta", ".externalmirror",
        "node_modules", ".build", "deriveddata", "pods", "target", ".venv", "venv"
    ]

    public static func isAllowedShowcaseRelativePath(_ rawPath: String) -> Bool {
        guard !rawPath.isEmpty,
              !ecosystemContainsControlOrNewline(rawPath),
              rawPath.trimmingCharacters(in: .whitespacesAndNewlines) == rawPath,
              AgentFilePatchEngine.isSafeRelativePath(rawPath),
              !AgentContextSecretGuard.isSensitivePath(rawPath) else {
            return false
        }
        let cleaned = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        for part in parts {
            let lower = part.lowercased()
            if part.isEmpty || part == "." || part == ".." {
                return false
            }
            if ignoredShowcaseComponents.contains(lower) || lower.hasPrefix(".env") {
                return false
            }
        }
        return true
    }

    public static func analyzeWorkspaceFiles(
        _ files: [(relativePath: String, lineCount: Int)],
        projectName: String
    ) -> ProjectShowcaseStats {
        let trimmedProject = projectName
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeProjectName = trimmedProject.isEmpty ? "Untitled Project" : String(trimmedProject.prefix(80))

        var totalFiles = 0
        var totalLines = 0
        var langBuckets: [String: (displayName: String, fileCount: Int, lineCount: Int)] = [:]
        var topLevelMap: [String: String] = [:]
        var hasTests = false
        var hasDocker = false
        var hasWorkflows = false
        var hasManifest = false

        for entry in files {
            guard isAllowedShowcaseRelativePath(entry.relativePath) else { continue }
            let cleanedPath = entry.relativePath.hasPrefix("./")
                ? String(entry.relativePath.dropFirst(2))
                : entry.relativePath
            let safeLines = max(0, entry.lineCount)

            totalFiles = saturatingAdd(totalFiles, 1)
            totalLines = saturatingAdd(totalLines, safeLines)

            let displayLang = detectLanguageName(forRelativePath: cleanedPath)
            let langKey = displayLang.lowercased()
            if var existing = langBuckets[langKey] {
                existing.fileCount = saturatingAdd(existing.fileCount, 1)
                existing.lineCount = saturatingAdd(existing.lineCount, safeLines)
                langBuckets[langKey] = existing
            } else {
                langBuckets[langKey] = (displayName: displayLang, fileCount: 1, lineCount: safeLines)
            }

            let parts = cleanedPath.split(separator: "/", omittingEmptySubsequences: true)
            if let first = parts.first {
                let firstStr = String(first)
                let firstLower = firstStr.lowercased()
                if topLevelMap[firstLower] == nil {
                    topLevelMap[firstLower] = firstStr
                }
                if firstLower == "tests" || firstLower == "test" || firstLower == "__tests__" {
                    hasTests = true
                }
                if firstLower == ".github" {
                    hasWorkflows = true
                }
            }
            if let fileName = parts.last?.lowercased() {
                if fileName == "dockerfile" || fileName.hasPrefix("docker-compose") {
                    hasDocker = true
                }
                if fileName == "package.json" || fileName == "package.swift" || fileName == "cargo.toml"
                    || fileName == "pyproject.toml" || fileName == "requirements.txt" || fileName == "project.yml"
                    || fileName == "go.mod" {
                    hasManifest = true
                }
                if fileName.contains("test.") || fileName.hasSuffix("tests.swift") || fileName.hasPrefix("test_") {
                    hasTests = true
                }
            }
        }

        let sortedLanguages: [ShowcaseLanguageStat] = langBuckets.map { key, bucket in
            let pct: Double
            if totalLines > 0 {
                pct = min(100.0, max(0.0, (Double(bucket.lineCount) / Double(totalLines)) * 100.0))
            } else if totalFiles > 0 {
                pct = min(100.0, max(0.0, (Double(bucket.fileCount) / Double(totalFiles)) * 100.0))
            } else {
                pct = 0.0
            }
            return ShowcaseLanguageStat(
                id: key,
                language: bucket.displayName,
                fileCount: bucket.fileCount,
                lineCount: bucket.lineCount,
                percentage: pct
            )
        }.sorted { lhs, rhs in
            if lhs.lineCount != rhs.lineCount { return lhs.lineCount > rhs.lineCount }
            if lhs.fileCount != rhs.fileCount { return lhs.fileCount > rhs.fileCount }
            return lhs.id < rhs.id
        }

        let topLevelEntries = Array(
            topLevelMap.values
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                .prefix(24)
        )

        var highlights: [String] = []
        highlights.append("\(totalFiles) source file\(totalFiles == 1 ? "" : "s") • \(formatCompactInt(totalLines)) lines of code")
        if !sortedLanguages.isEmpty {
            let stackSummary = sortedLanguages.prefix(3).map { stat in
                "\(stat.language) (\(String(format: "%.0f", stat.percentage))%)"
            }.joined(separator: ", ")
            highlights.append("Primary stack: \(stackSummary)")
        }
        if hasTests {
            highlights.append("Includes automated test suite")
        }
        if hasWorkflows {
            highlights.append("CI/CD workflows configured")
        }
        if hasDocker {
            highlights.append("Containerized with Docker")
        }
        if hasManifest {
            highlights.append("Reproducible dependency manifest included")
        }

        return ProjectShowcaseStats(
            projectName: safeProjectName,
            totalFiles: totalFiles,
            totalLines: totalLines,
            languages: sortedLanguages,
            topLevelEntries: topLevelEntries,
            highlights: highlights
        )
    }

    public static func generateMermaidArchitecture(
        projectName: String,
        relativePaths: [String],
        maxNodes: Int = 24
    ) -> String {
        let cappedMaxNodes = min(48, max(1, maxNodes))
        let rootLabel = sanitizeMermaidLabel(projectName)
        var lines: [String] = [
            "flowchart LR",
            "    root[\"\(rootLabel)\"]"
        ]

        var allowedPaths: [String] = []
        var seenLower: Set<String> = []
        for raw in relativePaths {
            guard isAllowedShowcaseRelativePath(raw) else { continue }
            let clean = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            if seenLower.insert(clean.lowercased()).inserted {
                allowedPaths.append(clean)
            }
        }
        allowedPaths.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        guard !allowedPaths.isEmpty else {
            lines.append("    empty[\"Workspace Ready\"]")
            lines.append("    root --> empty")
            return lines.joined(separator: "\n")
        }

        var dirOrder: [String] = []
        var dirChildren: [String: [String]] = [:]
        var rootFiles: [String] = []

        for path in allowedPaths {
            let parts = path.split(separator: "/", omittingEmptySubsequences: true)
            guard let first = parts.first else { continue }
            if parts.count == 1 {
                rootFiles.append(String(first))
            } else {
                let dir = String(first)
                if dirChildren[dir] == nil {
                    dirOrder.append(dir)
                    dirChildren[dir] = []
                }
                let leaf = parts.dropFirst().joined(separator: "/")
                dirChildren[dir]?.append(leaf)
            }
        }

        var nodeBudget = cappedMaxNodes - 1 // root uses 1 node
        var nodeCounter = 0

        for dir in dirOrder {
            if nodeBudget <= 0 { break }
            let dirID = "n\(nodeCounter)"
            nodeCounter += 1
            nodeBudget -= 1
            let dirLabel = sanitizeMermaidLabel(dir)
            lines.append("    \(dirID)[\"\(dirLabel)\"]")
            lines.append("    root --> \(dirID)")

            let children = dirChildren[dir] ?? []
            for child in children.prefix(3) {
                if nodeBudget <= 0 { break }
                let fileID = "n\(nodeCounter)"
                nodeCounter += 1
                nodeBudget -= 1
                let childLabel = sanitizeMermaidLabel(child)
                lines.append("    \(fileID)[\"\(childLabel)\"]")
                lines.append("    \(dirID) --> \(fileID)")
            }
        }

        for file in rootFiles {
            if nodeBudget <= 0 { break }
            let fileID = "n\(nodeCounter)"
            nodeCounter += 1
            nodeBudget -= 1
            let fileLabel = sanitizeMermaidLabel(file)
            lines.append("    \(fileID)[\"\(fileLabel)\"]")
            lines.append("    root --> \(fileID)")
        }

        return lines.joined(separator: "\n")
    }

    public static func generateMarkdown(
        stats: ProjectShowcaseStats,
        style: ShowcasePostStyle,
        versionTag: String,
        tagline: String,
        mermaidDiagram: String
    ) -> String {
        let cleanVersion = versionTag
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let version = cleanVersion.isEmpty ? "v1.0.0" : cleanVersion

        let cleanTagline = tagline
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTagline = cleanTagline.isEmpty
            ? "Built and shipped directly from 3012 Mobile IDE."
            : cleanTagline

        let topLangsInline = stats.languages.prefix(4).map {
            "\($0.language) \(String(format: "%.0f", $0.percentage))%"
        }.joined(separator: " • ")

        switch style {
        case .githubReadme:
            var out: [String] = []
            out.append("# \(stats.projectName) `\(version)`")
            out.append("")
            out.append("> \(resolvedTagline)")
            out.append("")
            out.append("## Snapshot")
            out.append("- **Files:** \(stats.totalFiles)")
            out.append("- **Lines of Code:** \(formatCompactInt(stats.totalLines))")
            if !topLangsInline.isEmpty {
                out.append("- **Stack:** \(topLangsInline)")
            }
            out.append("")
            if !stats.languages.isEmpty {
                out.append("## Language Breakdown")
                out.append("| Language | Files | Lines | Share |")
                out.append("| --- | ---: | ---: | ---: |")
                for stat in stats.languages.prefix(8) {
                    out.append("| \(stat.language) | \(stat.fileCount) | \(stat.lineCount) | \(String(format: "%.1f", stat.percentage))% |")
                }
                out.append("")
            }
            if !stats.highlights.isEmpty {
                out.append("## Highlights")
                for h in stats.highlights {
                    out.append("- \(h)")
                }
                out.append("")
            }
            if !mermaidDiagram.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append("## Architecture")
                out.append("```mermaid")
                out.append(mermaidDiagram)
                out.append("```")
                out.append("")
            }
            out.append("_Generated with 3012 Mobile IDE._")
            return out.joined(separator: "\n")

        case .linkedIn:
            var out: [String] = []
            out.append("Shipping \(stats.projectName) \(version) today.")
            out.append("")
            out.append(resolvedTagline)
            out.append("")
            out.append("Engineering snapshot:")
            for h in stats.highlights {
                out.append("- \(h)")
            }
            if !stats.topLevelEntries.isEmpty {
                out.append("- Core modules: \(stats.topLevelEntries.prefix(6).joined(separator: ", "))")
            }
            out.append("")
            out.append("Built on mobile with 3012 IDE.")
            out.append("#OpenSource #SoftwareEngineering #MobileIDE #BuildInPublic")
            return out.joined(separator: "\n")

        case .xThread:
            var tweets: [String] = []
            tweets.append("1/ Just shipped \(stats.projectName) \(version) — \(resolvedTagline)")
            let stackPart = topLangsInline.isEmpty ? "Clean modular codebase" : topLangsInline
            tweets.append("2/ By the numbers: \(stats.totalFiles) files, \(formatCompactInt(stats.totalLines)) LOC. Stack: \(stackPart).")
            if !stats.highlights.isEmpty {
                let bullets = stats.highlights.prefix(3).map { "• \($0)" }.joined(separator: "\n")
                tweets.append("3/ What is inside:\n\(bullets)")
            }
            let modulesLine = stats.topLevelEntries.isEmpty
                ? "Ready to clone and run."
                : "Top modules: \(stats.topLevelEntries.prefix(5).joined(separator: ", "))."
            tweets.append("4/ \(modulesLine) Built on iOS with 3012 Mobile IDE.")
            return tweets.joined(separator: "\n\n")

        case .releaseChangelog:
            var out: [String] = []
            out.append("## [\(version)] - \(stats.projectName)")
            out.append("")
            out.append("### Summary")
            out.append(resolvedTagline)
            out.append("")
            out.append("### Highlights")
            for h in stats.highlights {
                out.append("- \(h)")
            }
            if !stats.topLevelEntries.isEmpty {
                out.append("")
                out.append("### Modules Included")
                for mod in stats.topLevelEntries.prefix(12) {
                    out.append("- `\(mod)`")
                }
            }
            if !mermaidDiagram.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append("")
                out.append("### Architecture Map")
                out.append("```mermaid")
                out.append(mermaidDiagram)
                out.append("```")
            }
            return out.joined(separator: "\n")
        }
    }

    private static func saturatingAdd(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        if overflow {
            return b >= 0 ? Int.max : Int.min
        }
        return sum
    }

    private static func detectLanguageName(forRelativePath path: String) -> String {
        let fileName = (path as NSString).lastPathComponent.lowercased()
        if fileName == "dockerfile" || fileName.hasPrefix("dockerfile.") {
            return "Docker"
        }
        if fileName == "makefile" {
            return "Makefile"
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": return "Swift"
        case "ts", "tsx", "mts", "cts": return "TypeScript"
        case "js", "jsx", "mjs", "cjs": return "JavaScript"
        case "py", "pyw": return "Python"
        case "cpp", "cc", "cxx", "hpp", "hh": return "C++"
        case "c", "h": return "C"
        case "rs": return "Rust"
        case "go": return "Go"
        case "html", "htm": return "HTML"
        case "css", "scss", "sass", "less": return "CSS"
        case "json": return "JSON"
        case "md", "markdown": return "Markdown"
        case "yml", "yaml": return "YAML"
        case "sh", "bash", "zsh", "fish": return "Shell"
        case "sql": return "SQL"
        case "kt", "kts": return "Kotlin"
        case "java": return "Java"
        case "rb": return "Ruby"
        case "php": return "PHP"
        case "toml": return "TOML"
        case "xml", "plist": return "XML"
        default: return "Other"
        }
    }

    public static func sanitizeMermaidLabel(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "-->", with: " ")
            .replacingOccurrences(of: "--", with: "-")
        let forbidden = CharacterSet(charactersIn: "\"'`[](){}<>#;|\\\r\n\t")
        cleaned = cleaned.unicodeScalars.map { scalar -> String in
            let v = scalar.value
            if forbidden.contains(scalar) || v < 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 {
                return " "
            }
            return String(scalar)
        }.joined()
        let collapsed = cleaned
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
        let bounded = String(collapsed.prefix(48))
        return bounded.isEmpty ? "item" : bounded
    }

    private static func formatCompactInt(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if value >= 1_000 {
            return String(format: "%.1fK", Double(value) / 1_000.0)
        }
        return "\(value)"
    }
}
