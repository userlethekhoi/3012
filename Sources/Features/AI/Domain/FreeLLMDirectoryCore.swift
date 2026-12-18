import Foundation

/// A single provider entry from the curated built-in seed or the live `nejib1/Free-LLM` daily directory.
public struct FreeLLMProviderEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let baseURL: String
    public let signupRequirement: String
    public let isKeylessAnonymous: Bool
    public let anonymousKey: String?
    public let verified: Bool
    public let openaiCompatible: Bool
    public let rateLimit: String
    public let dailyLimit: String
    public let models: [String]
    public let websiteURL: String
    public let keyHelpURL: String

    public init(
        id: String,
        name: String,
        baseURL: String,
        signupRequirement: String,
        isKeylessAnonymous: Bool,
        anonymousKey: String?,
        verified: Bool,
        openaiCompatible: Bool,
        rateLimit: String,
        dailyLimit: String,
        models: [String],
        websiteURL: String,
        keyHelpURL: String
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.signupRequirement = signupRequirement
        self.isKeylessAnonymous = isKeylessAnonymous
        self.anonymousKey = anonymousKey
        self.verified = verified
        self.openaiCompatible = openaiCompatible
        self.rateLimit = rateLimit
        self.dailyLimit = dailyLimit
        self.models = models
        self.websiteURL = websiteURL
        self.keyHelpURL = keyHelpURL
    }

    public var isNoCardRequired: Bool {
        signupRequirement.lowercased() != "credit_card"
    }

    public var hasTemplatePlaceholder: Bool {
        baseURL.contains("{") || baseURL.contains("}")
    }

    public var requiresNoKeyOrSignup: Bool {
        isKeylessAnonymous
            && openaiCompatible
            && !hasTemplatePlaceholder
            && FreeLLMDirectoryCore.isSafePublicHTTPSBaseURL(baseURL)
    }

    public var defaultModelID: String {
        if let kiloAuto = models.first(where: { $0.lowercased() == FreeLLMDirectoryCore.kiloDefaultModel }) {
            return kiloAuto
        }
        if let freeModel = models.first(where: {
            let lower = $0.lowercased()
            return lower.contains(":free") || lower == "openrouter/free"
        }) {
            return freeModel
        }
        return models.first ?? ""
    }
}

/// Parsed snapshot of the `nejib1/Free-LLM` catalog.
public struct FreeLLMDirectorySnapshot: Codable, Equatable, Sendable {
    public let updatedAt: String
    public let providerCount: Int
    public let modelCount: Int
    public let providers: [FreeLLMProviderEntry]

    public init(
        updatedAt: String,
        providerCount: Int,
        modelCount: Int,
        providers: [FreeLLMProviderEntry]
    ) {
        self.updatedAt = updatedAt
        self.providerCount = providerCount
        self.modelCount = modelCount
        self.providers = providers
    }
}

/// Pure Foundation core for built-in zero-key free AI providers and live `nejib1/Free-LLM` parsing.
public enum FreeLLMDirectoryCore {
    public static let feedURLString = "https://raw.githubusercontent.com/nejib1/Free-LLM/main/data/providers.json"
    public static let kiloGatewayBaseURL = "https://ai-gateway.kilo.ai/api/v1"
    public static let kiloDefaultModel = "kilo-auto/free"
    public static let kiloFallbackModels: [String] = [
        "kilo-auto/free",
        "nvidia/nemotron-3.5-lightning:free",
        "nvidia/nemotron-3-ultra-550b-a55b:free",
        "nvidia/nemotron-3.5-super-vl:free",
        "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free",
        "scaledown/toolcall:free",
        "openrouter/free"
    ]
    public static let aiHordeBaseURL = "https://oai.aihorde.net/v1"
    public static let aiHordeFallbackModels: [String] = [
        "koboldcpp/gemma-4-12B-it",
        "koboldcpp/Llama-3.2-3B-Instruct"
    ]

    /// Curated offline zero-key seed guaranteed available on first launch and offline.
    public static let builtInKeylessProviders: [FreeLLMProviderEntry] = [
        FreeLLMProviderEntry(
            id: "kilo-gateway",
            name: "Kilo AI Gateway (Free)",
            baseURL: kiloGatewayBaseURL,
            signupRequirement: "no",
            isKeylessAnonymous: true,
            anonymousKey: "",
            verified: true,
            openaiCompatible: true,
            rateLimit: "200 req/hr per IP (0 API Key)",
            dailyLimit: "200 req/hr",
            models: kiloFallbackModels,
            websiteURL: "https://kilo.ai",
            keyHelpURL: "https://kilo.ai"
        ),
        FreeLLMProviderEntry(
            id: "ai-horde",
            name: "AI Horde Community (Backup 0-Key)",
            baseURL: aiHordeBaseURL,
            signupRequirement: "no",
            isKeylessAnonymous: true,
            anonymousKey: "",
            verified: true,
            openaiCompatible: true,
            rateLimit: "Community volunteer queue (0 API Key)",
            dailyLimit: "Community queue",
            models: aiHordeFallbackModels,
            websiteURL: "https://aihorde.net",
            keyHelpURL: "https://aihorde.net/register"
        )
    ]

    /// Safely parses `nejib1/Free-LLM/data/providers.json`, keeping ONLY HTTPS OpenAI-compatible
    /// public endpoints and sorting verified keyless providers first.
    public static func parseDirectoryJSON(_ data: Data) -> FreeLLMDirectorySnapshot? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }

        let updatedAt: String
        let reportedModelCount: Int
        let rawProviders: [[String: Any]]

        if let root = json as? [String: Any] {
            guard let list = root["providers"] as? [[String: Any]] else {
                return nil
            }
            updatedAt = stringValue(root["updated_at"] ?? root["updatedAt"])
            reportedModelCount = intValue(root["model_count"] ?? root["modelCount"]) ?? 0
            rawProviders = list
        } else if let list = json as? [[String: Any]] {
            updatedAt = ""
            reportedModelCount = 0
            rawProviders = list
        } else {
            return nil
        }

        var entries: [FreeLLMProviderEntry] = []
        var seenSlugs: Set<String> = []

        for raw in rawProviders {
            let rawSlug = stringValue(raw["slug"] ?? raw["id"]).lowercased()
            guard !rawSlug.isEmpty, seenSlugs.insert(rawSlug).inserted else { continue }

            let openaiCompatible = boolValue(raw["openai_compatible"] ?? raw["openaiCompatible"]) ?? false
            guard openaiCompatible else { continue }

            let primaryURL = stringValue(raw["openai_base_url"])
            let fallbackURL = firstNonEmpty([stringValue(raw["base_url"]), stringValue(raw["baseURL"])])
            let rawBaseURL = primaryURL.isEmpty ? fallbackURL : primaryURL
            let normalizedBaseURL = trimTrailingSlashes(rawBaseURL)
            guard isSafePublicHTTPSBaseURL(normalizedBaseURL) else { continue }

            let rawName = stringValue(raw["name"])
            let displayName = rawName.isEmpty ? rawSlug : rawName

            let rawSignup = firstNonEmpty([
                stringValue(raw["signup_requirement"]),
                stringValue(raw["signupRequirement"])
            ]).lowercased()
            let signupRequirement = rawSignup.isEmpty ? "registration" : rawSignup

            let rawAnon = raw["anonymous_key"] ?? raw["anonymousKey"]
            let hasAnonymousKeyField: Bool
            let anonymousKey: String?
            if let str = rawAnon as? String {
                hasAnonymousKeyField = true
                anonymousKey = str
            } else if let unwrappedAnon = rawAnon, isJSONBool(unwrappedAnon), let flag = unwrappedAnon as? Bool {
                hasAnonymousKeyField = flag
                anonymousKey = flag ? "" : nil
            } else if let nonNull = rawAnon, !(nonNull is NSNull) {
                hasAnonymousKeyField = true
                anonymousKey = String(describing: nonNull)
            } else {
                hasAnonymousKeyField = false
                anonymousKey = nil
            }

            let hasTemplateURL = normalizedBaseURL.contains("{") || normalizedBaseURL.contains("}")
            let isKeylessAnonymous = !hasTemplateURL
                && (hasAnonymousKeyField || (rawSlug == "ai-horde" && signupRequirement == "no"))

            let verified = boolValue(raw["verified"]) ?? false
            let rateLimit = firstNonEmpty([stringValue(raw["rate_limit"]), stringValue(raw["rateLimit"])])
            let dailyLimit = firstNonEmpty([stringValue(raw["daily_limit"]), stringValue(raw["dailyLimit"])])
            let websiteURL = safeHTTPSLink(firstNonEmpty([
                stringValue(raw["website"]),
                stringValue(raw["website_url"]),
                stringValue(raw["websiteURL"])
            ]))
            let keyHelpURL = safeHTTPSLink(firstNonEmpty([
                stringValue(raw["key_help_url"]),
                stringValue(raw["keyHelpURL"]),
                stringValue(raw["docs_url"])
            ]))
            let models = parseModelIDs(raw["models"])

            entries.append(FreeLLMProviderEntry(
                id: rawSlug,
                name: displayName,
                baseURL: normalizedBaseURL,
                signupRequirement: signupRequirement,
                isKeylessAnonymous: isKeylessAnonymous,
                anonymousKey: isKeylessAnonymous ? anonymousKey : nil,
                verified: verified,
                openaiCompatible: openaiCompatible,
                rateLimit: rateLimit,
                dailyLimit: dailyLimit,
                models: models,
                websiteURL: websiteURL,
                keyHelpURL: keyHelpURL
            ))
        }

        let sorted = sortEntries(entries)
        let countedModels = sorted.reduce(0) { $0 + $1.models.count }
        return FreeLLMDirectorySnapshot(
            updatedAt: updatedAt,
            providerCount: sorted.count,
            modelCount: countedModels > 0 ? countedModels : reportedModelCount,
            providers: sorted
        )
    }

    /// Merges remote directory entries with built-in offline keyless seeds so `kilo-gateway`
    /// and `ai-horde` remain available even if omitted or temporarily trimmed upstream.
    public static func mergedWithBuiltIn(_ remote: [FreeLLMProviderEntry]) -> [FreeLLMProviderEntry] {
        var bySlug: [String: FreeLLMProviderEntry] = [:]
        for entry in remote {
            bySlug[entry.id] = entry
        }
        for seed in builtInKeylessProviders {
            if let existing = bySlug[seed.id] {
                var mergedModels = existing.models
                for model in seed.models where !mergedModels.contains(model) {
                    mergedModels.append(model)
                }
                if seed.id == "kilo-gateway",
                   let idx = mergedModels.firstIndex(of: kiloDefaultModel), idx != 0 {
                    mergedModels.remove(at: idx)
                    mergedModels.insert(kiloDefaultModel, at: 0)
                }
                let safeWebsite = isSafePublicHTTPSBaseURL(existing.websiteURL) ? existing.websiteURL : seed.websiteURL
                let safeKeyHelp = isSafePublicHTTPSBaseURL(existing.keyHelpURL) ? existing.keyHelpURL : seed.keyHelpURL
                bySlug[seed.id] = FreeLLMProviderEntry(
                    id: seed.id,
                    name: seed.name,
                    baseURL: seed.baseURL,
                    signupRequirement: "no",
                    isKeylessAnonymous: true,
                    anonymousKey: seed.anonymousKey,
                    verified: true,
                    openaiCompatible: true,
                    rateLimit: existing.rateLimit.isEmpty ? seed.rateLimit : existing.rateLimit,
                    dailyLimit: existing.dailyLimit.isEmpty ? seed.dailyLimit : existing.dailyLimit,
                    models: mergedModels,
                    websiteURL: safeWebsite,
                    keyHelpURL: safeKeyHelp
                )
            } else {
                bySlug[seed.id] = seed
            }
        }
        return sortEntries(Array(bySlug.values))
    }

    // MARK: - Helpers

    private static func sortEntries(_ entries: [FreeLLMProviderEntry]) -> [FreeLLMProviderEntry] {
        entries.sorted { a, b in
            let ra = sortRank(a)
            let rb = sortRank(b)
            if ra != rb { return ra < rb }
            let na = a.name.lowercased()
            let nb = b.name.lowercased()
            if na != nb { return na < nb }
            return a.id.lowercased() < b.id.lowercased()
        }
    }

    private static func sortRank(_ entry: FreeLLMProviderEntry) -> Int {
        if entry.requiresNoKeyOrSignup && entry.verified {
            if entry.id == "kilo-gateway" { return 0 }
            if entry.id == "ai-horde" { return 1 }
            return 2
        }
        if entry.requiresNoKeyOrSignup { return 3 }
        if entry.verified && entry.isNoCardRequired { return 4 }
        if entry.isNoCardRequired { return 5 }
        if entry.verified { return 6 }
        return 7
    }

    /// Strict SSRF guard for Free-LLM directory URLs.
    /// Allows `{placeholder}` tokens only in the path (e.g. Cloudflare Workers AI) while strictly
    /// validating HTTPS scheme, authority, optional port, and public DNS/IPv4 hostnames.
    public static func isSafePublicHTTPSBaseURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // Reject any embedded whitespace or ASCII control characters
        for scalar in trimmed.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F {
                return false
            }
        }
        let lower = trimmed.lowercased()
        guard lower.hasPrefix("https://"), trimmed.count > "https://".count else {
            return false
        }
        let afterScheme = lower.dropFirst("https://".count)
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        let authority = String(afterScheme[..<authorityEnd])
        guard !authority.isEmpty,
              !authority.contains("@"),
              !authority.contains("\\"),
              !authority.hasPrefix("["),
              !authority.contains("]") else {
            return false
        }

        let rawHost: String
        if let colonIdx = authority.firstIndex(of: ":") {
            rawHost = String(authority[..<colonIdx])
            let portText = String(authority[authority.index(after: colonIdx)...])
            // Reject IPv6 literals (multiple colons), empty ports, non-digits, or out-of-range ports
            guard !portText.isEmpty,
                  portText.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let port = Int(portText),
                  (1...65535).contains(port) else {
                return false
            }
        } else {
            rawHost = authority
        }

        var host = rawHost
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty, !host.contains(":") else { return false }

        let blockedExactHosts: Set<String> = [
            "localhost",
            "localhost.localdomain",
            "ip6-localhost",
            "ip6-loopback",
            "metadata",
            "metadata.google.internal",
            "instance-data"
        ]
        if blockedExactHosts.contains(host) {
            return false
        }
        let blockedSuffixes = [
            ".localhost",
            ".local",
            ".internal",
            ".localdomain",
            ".home.arpa",
            ".lan",
            ".intranet"
        ]
        if blockedSuffixes.contains(where: { host.hasSuffix($0) }) {
            return false
        }

        if looksLikeNumericHost(host) {
            guard let octets = parseStrictIPv4(host) else {
                // Reject octal (0177.0.0.1), hex (0x7f.0.0.1), integer, or shorthand IPv4
                return false
            }
            return !isPrivateOrReservedIPv4(octets)
        }

        // Public DNS hostname must contain >= 2 valid LDH labels and a non-numeric TLD
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return false }
            if label.hasPrefix("-") || label.hasSuffix("-") { return false }
            for scalar in label.unicodeScalars {
                let ok = (scalar.value >= 97 && scalar.value <= 122)
                    || (scalar.value >= 48 && scalar.value <= 57)
                    || scalar == "-"
                if !ok { return false }
            }
        }
        if let tld = labels.last, tld.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return false
        }
        return true
    }

    private static func looksLikeNumericHost(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        for part in parts {
            guard !part.isEmpty else { return true }
            let s = String(part)
            if s.hasPrefix("0x") {
                let hexDigits = s.dropFirst(2)
                if hexDigits.isEmpty || !hexDigits.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
                    return false
                }
            } else if !s.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return false
            }
        }
        return true
    }

    private static func parseStrictIPv4(_ host: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var vals: [UInt8] = []
        vals.reserveCapacity(4)
        for part in parts {
            let s = String(part)
            if s.count > 1 && s.hasPrefix("0") { return nil }
            guard let v = UInt8(s) else { return nil }
            vals.append(v)
        }
        return (vals[0], vals[1], vals[2], vals[3])
    }

    private static func isPrivateOrReservedIPv4(_ ip: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
        let (a, b, c, _) = ip
        if a == 0 { return true }                            // 0.0.0.0/8
        if a == 10 { return true }                           // 10.0.0.0/8
        if a == 100 && (64...127).contains(b) { return true } // 100.64.0.0/10 CGNAT
        if a == 127 { return true }                          // 127.0.0.0/8 loopback
        if a == 169 && b == 254 { return true }              // 169.254.0.0/16 link-local / IMDS
        if a == 172 && (16...31).contains(b) { return true } // 172.16.0.0/12
        if a == 192 && b == 0 && (c == 0 || c == 2) { return true }
        if a == 192 && b == 168 { return true }              // 192.168.0.0/16
        if a == 198 && (b == 18 || b == 19) { return true }  // 198.18.0.0/15
        if a >= 224 { return true }                          // multicast + reserved + broadcast
        return false
    }

    private static func safeHTTPSLink(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isSafePublicHTTPSBaseURL(trimmed) ? trimmed : ""
    }

    private static func trimTrailingSlashes(_ raw: String) -> String {
        var result = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func parseModelIDs(_ value: Any?) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        if let objects = value as? [[String: Any]] {
            for obj in objects {
                let candidate = firstNonEmpty([
                    stringValue(obj["id"]),
                    stringValue(obj["model_id"]),
                    stringValue(obj["modelId"]),
                    stringValue(obj["name"])
                ])
                if !candidate.isEmpty, seen.insert(candidate).inserted {
                    result.append(candidate)
                }
            }
        } else if let strings = value as? [String] {
            for raw in strings {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty, seen.insert(clean).inserted {
                    result.append(clean)
                }
            }
        }
        return result
    }

    private static func firstNonEmpty(_ candidates: [String]) -> String {
        candidates.first(where: { !$0.isEmpty }) ?? ""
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

    private static func stringValue(_ value: Any?) -> String {
        guard let unwrapped = value else { return "" }
        if let str = unwrapped as? String {
            return str.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if isJSONBool(unwrapped) {
            return ""
        }
        if let intVal = unwrapped as? Int {
            return String(intVal)
        }
        if let doubleVal = unwrapped as? Double, doubleVal.isFinite {
            return String(doubleVal)
        }
        return ""
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        guard let unwrapped = value else { return nil }
        if isJSONBool(unwrapped), let b = unwrapped as? Bool { return b }
        if let s = unwrapped as? String {
            let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if low == "true" || low == "1" { return true }
            if low == "false" || low == "0" { return false }
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        guard let unwrapped = value else { return nil }
        if isJSONBool(unwrapped) { return nil }
        if let i = unwrapped as? Int { return i }
        if let d = unwrapped as? Double, d.isFinite, abs(d) <= 1e15 { return Int(d) }
        if let s = unwrapped as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}
