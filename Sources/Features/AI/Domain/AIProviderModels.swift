import Foundation

// MARK: - API Wire Formats

/// Wire protocol spoken by an AI provider. Almost every vendor today exposes an
/// OpenAI-compatible Chat Completions endpoint, so most presets map to `.openAICompatible`.
public enum AIAPIFormat: String, Codable, CaseIterable, Identifiable {
    case openAICompatible
    case openAIResponses
    case anthropic
    case gemini
    case customPost
    case appleOnDevice
    case codexAccount
    case chatgptLocalOAuth
    case githubCopilot

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAICompatible: return "OpenAI-compatible"
        case .openAIResponses: return "OpenAI Responses (/responses)"
        case .anthropic: return "Anthropic Messages"
        case .gemini: return "Google Gemini"
        case .customPost: return "Custom POST API"
        case .appleOnDevice: return "Apple On-Device"
        case .codexAccount: return "ChatGPT/Codex account (SSH)"
        case .chatgptLocalOAuth: return "ChatGPT Account (Local iPhone)"
        case .githubCopilot: return "GitHub Copilot (Local iPhone)"
        }
    }
}

/// Custom HTTP header item for Custom POST API configs.
/// Secret values (`isSecret == true`) are never written in plaintext by `Codable` —
/// `AIAgentService` persists them separately inside iOS Keychain.
public struct AICustomHeaderItem: Codable, Identifiable, Hashable {
    public var id: UUID
    public var key: String
    public var value: String
    public var isSecret: Bool
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        isSecret: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.isSecret = isSecret
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, key, value, isSecret, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        isSecret = try c.decodeIfPresent(Bool.self, forKey: .isSecret) ?? false
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(key, forKey: .key)
        // Scrub secret header values whenever encoded to UserDefaults or JSON exports.
        try c.encode(isSecret ? "" : value, forKey: .value)
        try c.encode(isSecret, forKey: .isSecret)
        try c.encode(isEnabled, forKey: .isEnabled)
    }

    public static func looksSensitive(headerName: String, value: String) -> Bool {
        let lowKey = headerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowVal = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowVal.contains("{{api_key}}") || lowVal.isEmpty { return false }
        let sensitiveNames = ["authorization", "x-api-key", "api-key", "x-auth-token", "cookie", "set-cookie", "proxy-authorization"]
        if sensitiveNames.contains(lowKey)
            || lowKey.contains("secret")
            || lowKey.contains("token")
            || lowKey.contains("api-key")
            || lowKey.contains("api_key")
            || lowKey.contains("apikey") {
            return true
        }
        return lowVal.hasPrefix("bearer ") || lowVal.contains("sk-")
    }
}

/// User-defined HTTP POST API template configuration (no third-party client spoofing).
public struct AICustomPostConfig: Codable, Hashable {
    public var endpointURL: String
    public var headers: [AICustomHeaderItem]
    public var bodyTemplate: String
    public var responsePath: String
    public var streamDeltaPath: String
    public var streamEventTextFallback: String
    public var defaultModel: String
    public var useSSEResponse: Bool
    public var allowEmptyModel: Bool

    public static let defaultBodyTemplate = """
{
  "model": "{{model}}",
  "messages": {{messages}},
  "stream": {{stream}}
}
"""

    public init(
        endpointURL: String = "https://api.example.com/v1/chat/completions",
        headers: [AICustomHeaderItem] = [
            AICustomHeaderItem(key: "Content-Type", value: "application/json", isSecret: false, isEnabled: true),
            AICustomHeaderItem(key: "Authorization", value: "Bearer {{api_key}}", isSecret: false, isEnabled: true)
        ],
        bodyTemplate: String = AICustomPostConfig.defaultBodyTemplate,
        responsePath: String = "choices.0.message.content",
        streamDeltaPath: String = "choices.0.delta.content",
        streamEventTextFallback: String = "delta",
        defaultModel: String = "gpt-4o",
        useSSEResponse: Bool = true,
        allowEmptyModel: Bool = true
    ) {
        self.endpointURL = endpointURL
        self.headers = headers
        self.bodyTemplate = bodyTemplate
        self.responsePath = responsePath
        self.streamDeltaPath = streamDeltaPath
        self.streamEventTextFallback = streamEventTextFallback
        self.defaultModel = defaultModel
        self.useSSEResponse = useSSEResponse
        self.allowEmptyModel = allowEmptyModel
    }

    private enum CodingKeys: String, CodingKey {
        case endpointURL, headers, bodyTemplate, responsePath
        case streamDeltaPath, streamEventTextFallback, defaultModel
        case useSSEResponse, allowEmptyModel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        endpointURL = try c.decodeIfPresent(String.self, forKey: .endpointURL) ?? "https://api.example.com/v1/chat/completions"
        headers = try c.decodeIfPresent([AICustomHeaderItem].self, forKey: .headers) ?? []
        bodyTemplate = try c.decodeIfPresent(String.self, forKey: .bodyTemplate) ?? AICustomPostConfig.defaultBodyTemplate
        responsePath = try c.decodeIfPresent(String.self, forKey: .responsePath) ?? "choices.0.message.content"
        streamDeltaPath = try c.decodeIfPresent(String.self, forKey: .streamDeltaPath) ?? "choices.0.delta.content"
        streamEventTextFallback = try c.decodeIfPresent(String.self, forKey: .streamEventTextFallback) ?? "delta"
        defaultModel = try c.decodeIfPresent(String.self, forKey: .defaultModel) ?? ""
        useSSEResponse = try c.decodeIfPresent(Bool.self, forKey: .useSSEResponse) ?? true
        allowEmptyModel = try c.decodeIfPresent(Bool.self, forKey: .allowEmptyModel) ?? true
    }

    public func scrubbingSecrets() -> AICustomPostConfig {
        var copy = self
        copy.headers = headers.map { item in
            var cleaned = item
            if cleaned.isSecret { cleaned.value = "" }
            return cleaned
        }
        return copy
    }
}

/// Parses captured `curl` commands or raw HTTP POST requests into `AICustomPostConfig`.
public enum AICurlAndRawRequestParser {
    public struct ParsedResult {
        public let config: AICustomPostConfig
        public let detectedModel: String
    }

    public static func parse(_ rawInput: String, injectPlaceholders: Bool = true) -> ParsedResult? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let normalized = trimmed.replacingOccurrences(of: "\r\n", with: "\n")
        if looksLikeRawHTTP(normalized) {
            return parseRawHTTP(normalized, injectPlaceholders: injectPlaceholders)
        }
        return parseCurl(normalized, injectPlaceholders: injectPlaceholders)
    }

    private static func looksLikeRawHTTP(_ text: String) -> Bool {
        let firstLine = text.components(separatedBy: "\n").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased() ?? ""
        let prefixes = ["POST ", "PUT ", "PATCH ", "GET "]
        return prefixes.contains(where: { firstLine.hasPrefix($0) }) && firstLine.contains("HTTP/")
    }

    private static func parseRawHTTP(_ text: String, injectPlaceholders: Bool) -> ParsedResult? {
        let splitParts = text.components(separatedBy: "\n\n")
        let headSection = splitParts.first ?? ""
        let rawBody = splitParts.count > 1 ? splitParts.dropFirst().joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines) : ""

        let lines = headSection.components(separatedBy: "\n")
        guard let requestLine = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let reqTokens = requestLine.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard reqTokens.count >= 2 else { return nil }
        let targetPath = reqTokens[1]

        var host = ""
        var scheme = "https"
        var authorityPath = ""
        var headers: [AICustomHeaderItem] = []

        for line in lines.dropFirst() {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty, let colonIdx = trimmedLine.firstIndex(of: ":") else { continue }
            let k: String
            let v: String
            if trimmedLine.hasPrefix(":") {
                // HTTP/2 pseudo-header like `:authority: api.example.com`
                let afterLeading = trimmedLine.index(after: trimmedLine.startIndex)
                if let secondColon = trimmedLine[afterLeading...].firstIndex(of: ":") {
                    k = String(trimmedLine[..<secondColon]).lowercased()
                    v = String(trimmedLine[trimmedLine.index(after: secondColon)...]).trimmingCharacters(in: .whitespaces)
                    if k == ":authority" { host = v }
                    if k == ":scheme" { scheme = v }
                    if k == ":path" { authorityPath = v }
                }
                continue
            } else {
                k = String(trimmedLine[..<colonIdx]).trimmingCharacters(in: .whitespaces)
                v = String(trimmedLine[trimmedLine.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
            }
            let lowerK = k.lowercased()
            if lowerK == "host" { host = v; continue }
            if lowerK == "content-length" || lowerK == "accept-encoding" || lowerK == "connection" { continue }
            headers.append(AICustomHeaderItem(
                key: k,
                value: v,
                isSecret: AICustomHeaderItem.looksSensitive(headerName: k, value: v),
                isEnabled: true
            ))
        }

        let effectivePath = authorityPath.isEmpty ? targetPath : authorityPath
        let endpoint: String
        if effectivePath.lowercased().hasPrefix("http://") || effectivePath.lowercased().hasPrefix("https://") {
            endpoint = effectivePath
        } else if !host.isEmpty {
            let cleanHost = host.hasPrefix("localhost") || host.hasPrefix("127.") ? "http://\(host)" : "\(scheme)://\(host)"
            let pathWithSlash = effectivePath.hasPrefix("/") ? effectivePath : "/\(effectivePath)"
            endpoint = cleanHost + pathWithSlash
        } else {
            endpoint = effectivePath
        }

        return buildParsedResult(
            endpointURL: endpoint,
            headers: headers,
            rawBody: rawBody,
            injectPlaceholders: injectPlaceholders
        )
    }

    private static func parseCurl(_ text: String, injectPlaceholders: Bool) -> ParsedResult? {
        let joined = text
            .replacingOccurrences(of: "\\\n", with: " ")
            .replacingOccurrences(of: "^\n", with: " ")
        let tokens = tokenizeShellWords(joined)
        guard !tokens.isEmpty else { return nil }

        var urlCandidate = ""
        var headers: [AICustomHeaderItem] = []
        var bodyParts: [String] = []
        var hasExplicitContentType = false
        var i = 0
        if tokens[0].lowercased() == "curl" || tokens[0].lowercased() == "curl.exe" {
            i = 1
        }

        func appendHeader(_ rawHeader: String) {
            guard let colon = rawHeader.firstIndex(of: ":") else { return }
            let k = String(rawHeader[..<colon]).trimmingCharacters(in: .whitespaces)
            let v = String(rawHeader[rawHeader.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            let lowerK = k.lowercased()
            if lowerK == "content-type" { hasExplicitContentType = true }
            if lowerK != "content-length" && lowerK != "accept-encoding" {
                headers.append(AICustomHeaderItem(
                    key: k,
                    value: v,
                    isSecret: AICustomHeaderItem.looksSensitive(headerName: k, value: v),
                    isEnabled: true
                ))
            }
        }

        while i < tokens.count {
            let tok = tokens[i]
            switch tok {
            case "-H", "--header":
                if i + 1 < tokens.count {
                    appendHeader(tokens[i + 1])
                    i += 2
                    continue
                }
            case "-d", "--data", "--data-raw", "--data-binary", "--data-ascii":
                if i + 1 < tokens.count {
                    bodyParts.append(tokens[i + 1])
                    i += 2
                    continue
                }
            case "--json":
                if i + 1 < tokens.count {
                    bodyParts.append(tokens[i + 1])
                    if !hasExplicitContentType {
                        headers.append(AICustomHeaderItem(key: "Content-Type", value: "application/json", isSecret: false, isEnabled: true))
                        hasExplicitContentType = true
                    }
                    i += 2
                    continue
                }
            case "--url":
                if i + 1 < tokens.count {
                    urlCandidate = tokens[i + 1]
                    i += 2
                    continue
                }
            case "-A", "--user-agent":
                if i + 1 < tokens.count {
                    headers.append(AICustomHeaderItem(key: "User-Agent", value: tokens[i + 1], isSecret: false, isEnabled: true))
                    i += 2
                    continue
                }
            case "-X", "--request", "-o", "--output", "--connect-timeout", "-m", "--max-time", "-u", "--user":
                i += 2
                continue
            default:
                if !tok.hasPrefix("-") {
                    if tok.lowercased().hasPrefix("http://") || tok.lowercased().hasPrefix("https://") {
                        urlCandidate = tok
                    }
                } else if tok.hasPrefix("--url=") {
                    urlCandidate = String(tok.dropFirst("--url=".count))
                } else if tok.hasPrefix("--header=") {
                    appendHeader(String(tok.dropFirst("--header=".count)))
                }
            }
            i += 1
        }

        guard !urlCandidate.isEmpty || !bodyParts.isEmpty else { return nil }
        let rawBody = bodyParts.joined(separator: "&")
        return buildParsedResult(
            endpointURL: urlCandidate.isEmpty ? "https://api.example.com/v1/chat/completions" : urlCandidate,
            headers: headers,
            rawBody: rawBody,
            injectPlaceholders: injectPlaceholders
        )
    }

    private static func buildParsedResult(
        endpointURL: String,
        headers: [AICustomHeaderItem],
        rawBody: String,
        injectPlaceholders: Bool
    ) -> ParsedResult {
        var finalHeaders = headers
        if !finalHeaders.contains(where: { $0.key.lowercased() == "content-type" }) {
            finalHeaders.insert(AICustomHeaderItem(key: "Content-Type", value: "application/json", isSecret: false, isEnabled: true), at: 0)
        }

        let lowerURL = endpointURL.lowercased()
        let isAnthropicStyle = lowerURL.contains("/messages") && !lowerURL.contains("chat/completions")

        let trimmedBody = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        var detectedModel = ""
        var finalBody = trimmedBody
        if injectPlaceholders && !trimmedBody.isEmpty {
            finalBody = injectTemplatePlaceholders(
                in: trimmedBody,
                detectedModel: &detectedModel,
                isAnthropicStyle: isAnthropicStyle
            )
        } else {
            detectedModel = extractModelString(fromJSONText: trimmedBody)
        }

        let isResponsesStyle = lowerURL.contains("/responses") || finalBody.contains("\"responses_input\"") || finalBody.contains("{{responses_input}}")
        let isGeminiStyle = finalBody.contains("{{gemini_contents}}") || lowerURL.contains("generatecontent")

        let sseFlag = !trimmedBody.contains("\"stream\":false") && !trimmedBody.contains("\"stream\": false")
        let responsePath: String
        let streamDeltaPath: String
        let fallbackPath: String

        if isResponsesStyle {
            responsePath = "output_text"
            streamDeltaPath = "delta"
            fallbackPath = "output.0.content.0.text"
        } else if isGeminiStyle {
            responsePath = "candidates.0.content.parts.0.text"
            streamDeltaPath = "candidates.0.content.parts.0.text"
            fallbackPath = "delta"
        } else if isAnthropicStyle {
            responsePath = "content.0.text"
            streamDeltaPath = "delta.text"
            fallbackPath = "delta"
        } else {
            responsePath = "choices.0.message.content"
            streamDeltaPath = "choices.0.delta.content"
            fallbackPath = "delta"
        }

        let cfg = AICustomPostConfig(
            endpointURL: endpointURL,
            headers: finalHeaders,
            bodyTemplate: finalBody.isEmpty ? AICustomPostConfig.defaultBodyTemplate : finalBody,
            responsePath: responsePath,
            streamDeltaPath: streamDeltaPath,
            streamEventTextFallback: fallbackPath,
            defaultModel: detectedModel,
            useSSEResponse: sseFlag,
            allowEmptyModel: true
        )
        return ParsedResult(config: cfg, detectedModel: detectedModel)
    }

    private static func extractModelString(fromJSONText text: String) -> String {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let m = obj["model"] as? String else {
            return ""
        }
        return m.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Replaces literal top-level JSON fields (`model`, `messages`, `system`, `input`, `contents`, `prompt`, `stream`)
    /// with 3012 placeholders so imported requests immediately work dynamically in AI Agent chats.
    public static func injectTemplatePlaceholders(
        in body: String,
        detectedModel: inout String,
        isAnthropicStyle: Bool = false
    ) -> String {
        var result = body
        if let extracted = extractJSONStringFieldValue(named: "model", in: result) {
            if !extracted.contains("{{") {
                detectedModel = extracted
                result = replaceTopLevelJSONFieldValue(named: "model", in: result, withRawLiteral: "\"{{model}}\"")
            }
        }
        if isAnthropicStyle {
            result = replaceTopLevelJSONFieldValue(named: "messages", in: result, withRawLiteral: "{{messages_no_system}}")
            result = replaceTopLevelJSONFieldValue(named: "system", in: result, withRawLiteral: "\"{{system}}\"")
        } else {
            result = replaceTopLevelJSONFieldValue(named: "messages", in: result, withRawLiteral: "{{messages}}")
        }
        result = replaceTopLevelJSONFieldValue(named: "input", in: result, withRawLiteral: "{{responses_input}}")
        result = replaceTopLevelJSONFieldValue(named: "contents", in: result, withRawLiteral: "{{gemini_contents}}")
        result = replaceTopLevelJSONFieldValue(named: "prompt", in: result, withRawLiteral: "\"{{prompt}}\"")
        result = replaceTopLevelJSONFieldValue(named: "stream", in: result, withRawLiteral: "{{stream}}")
        return result
    }

    private static func extractJSONStringFieldValue(named key: String, in json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj[key] as? String
    }

    /// Replaces the raw JSON value token of a top-level key at brace depth 1 while preserving JSON formatting.
    private static func replaceTopLevelJSONFieldValue(named targetKey: String, in text: String, withRawLiteral replacement: String) -> String {
        let chars = Array(text)
        let n = chars.count
        var i = 0
        var depth = 0
        var inString = false
        var escaped = false

        while i < n {
            let c = chars[i]
            if inString {
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if c == "\"" {
                // Only inspect top-level object keys (`depth == 1`).
                if depth == 1 {
                    let keyStart = i + 1
                    var j = keyStart
                    var esc = false
                    while j < n {
                        let kc = chars[j]
                        if esc { esc = false }
                        else if kc == "\\" { esc = true }
                        else if kc == "\"" { break }
                        j += 1
                    }
                    if j < n {
                        let keyName = String(chars[keyStart..<j])
                        var k = j + 1
                        while k < n && (chars[k] == " " || chars[k] == "\t" || chars[k] == "\n" || chars[k] == "\r") { k += 1 }
                        if k < n && chars[k] == ":" && keyName == targetKey {
                            var valStart = k + 1
                            while valStart < n && (chars[valStart] == " " || chars[valStart] == "\t" || chars[valStart] == "\n" || chars[valStart] == "\r") {
                                valStart += 1
                            }
                            if let valEnd = scanJSONValueEnd(chars: chars, from: valStart) {
                                let prefix = String(chars[0..<valStart])
                                let suffix = String(chars[valEnd..<n])
                                return prefix + replacement + suffix
                            }
                        }
                        i = j + 1
                        continue
                    }
                }
                inString = true
            } else if c == "{" || c == "[" {
                depth += 1
            } else if c == "}" || c == "]" {
                depth = max(0, depth - 1)
            }
            i += 1
        }
        return text
    }

    private static func scanJSONValueEnd(chars: [Character], from start: Int) -> Int? {
        let n = chars.count
        guard start < n else { return nil }
        let first = chars[start]
        if first == "\"" {
            var i = start + 1
            var esc = false
            while i < n {
                if esc { esc = false }
                else if chars[i] == "\\" { esc = true }
                else if chars[i] == "\"" { return i + 1 }
                i += 1
            }
            return nil
        }
        if first == "{" || first == "[" {
            var depth = 0
            var inStr = false
            var esc = false
            var i = start
            while i < n {
                let c = chars[i]
                if inStr {
                    if esc { esc = false }
                    else if c == "\\" { esc = true }
                    else if c == "\"" { inStr = false }
                } else {
                    if c == "\"" { inStr = true }
                    else if c == "{" || c == "[" { depth += 1 }
                    else if c == "}" || c == "]" {
                        depth -= 1
                        if depth == 0 { return i + 1 }
                    }
                }
                i += 1
            }
            return nil
        }
        var i = start
        while i < n && ![",", "}", "]", "\n", "\r", " ", "\t"].contains(chars[i]) {
            i += 1
        }
        return i > start ? i : nil
    }

    private static func tokenizeShellWords(_ command: String) -> [String] {
        var words: [String] = []
        var current = ""
        var hasCurrent = false
        var quote: Character? = nil
        var escaped = false
        var ansiDollar = false

        let chars = Array(command)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if escaped {
                if quote != nil && ansiDollar {
                    switch c {
                    case "n": current.append("\n")
                    case "r": current.append("\r")
                    case "t": current.append("\t")
                    default: current.append(c)
                    }
                } else {
                    current.append(c)
                }
                escaped = false
                hasCurrent = true
                i += 1
                continue
            }

            if let q = quote {
                if c == q {
                    quote = nil
                    ansiDollar = false
                    hasCurrent = true
                } else if c == "\\" && (q == "\"" || ansiDollar) {
                    escaped = true
                } else {
                    current.append(c)
                }
                i += 1
                continue
            }

            if c == "$" && i + 1 < chars.count && chars[i + 1] == "'" {
                quote = "'"
                ansiDollar = true
                hasCurrent = true
                i += 2
                continue
            }
            if c == "'" || c == "\"" {
                quote = c
                hasCurrent = true
                i += 1
                continue
            }
            if c == "\\" {
                escaped = true
                hasCurrent = true
                i += 1
                continue
            }
            if c.isWhitespace {
                if hasCurrent {
                    words.append(current)
                    current = ""
                    hasCurrent = false
                }
                i += 1
                continue
            }
            current.append(c)
            hasCurrent = true
            i += 1
        }
        if hasCurrent {
            words.append(current)
        }
        return words
    }
}

// MARK: - Model Selection Strategy

public enum AIModelSelectionMode: String, Codable, CaseIterable, Identifiable {
    /// Always use the newest flagship model published by the provider (auto-updated).
    case latestFlagship
    /// Always use the newest fast / low-cost model (mini, flash, haiku, nano...).
    case latestFast
    /// Pin an explicit model ID chosen by the user.
    case fixed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .latestFlagship: return localizedAIProviderModels("Mới nhất", "Latest")
        case .latestFast: return localizedAIProviderModels("Mới nhất (nhanh)", "Latest (fast)")
        case .fixed: return localizedAIProviderModels("Cố định", "Fixed")
        }
    }
}

// MARK: - Model Metadata (fetched live from the provider)

public struct AIModelInfo: Codable, Identifiable, Hashable {
    public var id: String
    public var displayName: String
    public var createdAt: Date?
    public var contextWindow: Int?

    public init(id: String, displayName: String? = nil, createdAt: Date? = nil, contextWindow: Int? = nil) {
        self.id = id
        self.displayName = (displayName?.isEmpty == false) ? displayName! : id
        self.createdAt = createdAt
        self.contextWindow = contextWindow
    }
}

// MARK: - Provider Presets (templates only — no hard-coded model names)

public struct AIProviderPreset: Identifiable, Hashable {
    public let id: String
    public let name: String
    public let format: AIAPIFormat
    public let baseURL: String
    public let requiresAPIKey: Bool
    public let isLocal: Bool
    public let symbol: String
    public let defaultModelFilter: String
    public let note: String

    public static let all: [AIProviderPreset] = [
        AIProviderPreset(id: CloudAccountCore.cloudPresetID, name: "3012 Cloud AI", format: .openAICompatible,
                         baseURL: CloudAccountCore.aiGatewayBaseURL(baseURL: nil), requiresAPIKey: false, isLocal: false,
                         symbol: "icloud.fill", defaultModelFilter: "",
                         note: "Dùng chung tài khoản, gói quota và AI Gateway của 3012 Cloud (không cần tự nhập API Key)"),
        AIProviderPreset(id: "builtin_free_ai", name: "Kilo AI Gateway (Free • 0 Key)", format: .openAICompatible,
                         baseURL: FreeLLMDirectoryCore.kiloGatewayBaseURL, requiresAPIKey: false, isLocal: false,
                         symbol: "terminal", defaultModelFilter: ":free, kilo-auto/free, openrouter/free",
                         note: "Sẵn dùng ngay không cần API Key hay đăng ký (Kilo AI Gateway • 200 lượt/giờ)"),
        AIProviderPreset(id: "ai_horde_free", name: "AI Horde Free (Dự phòng • 0 Key)", format: .openAICompatible,
                         baseURL: FreeLLMDirectoryCore.aiHordeBaseURL, requiresAPIKey: false, isLocal: false,
                         symbol: "server.rack", defaultModelFilter: "",
                         note: "Cụm cộng đồng miễn phí không cần API Key (dự phòng tự động)"),
        AIProviderPreset(id: "chatgpt_local", name: "ChatGPT Account (Local)", format: .chatgptLocalOAuth,
                         baseURL: "https://chatgpt.com/backend-api/codex/responses", requiresAPIKey: false, isLocal: false,
                         symbol: "person.crop.circle.badge.checkmark", defaultModelFilter: "",
                         note: "Đăng nhập ChatGPT Plus/Pro/Business trực tiếp trên iPhone — không cần VPS"),
        AIProviderPreset(id: "github_copilot", name: "GitHub Copilot", format: .githubCopilot,
                         baseURL: "https://api.githubcopilot.com", requiresAPIKey: false, isLocal: false,
                         symbol: "chevron.left.forwardslash.chevron.right", defaultModelFilter: "",
                         note: "Đăng nhập GitHub Copilot trực tiếp trên iPhone (GPT / Claude / Gemini)"),
        AIProviderPreset(id: "codex", name: "ChatGPT / Codex", format: .codexAccount,
                         baseURL: "", requiresAPIKey: false, isLocal: false,
                         symbol: "person.crop.circle.badge.checkmark", defaultModelFilter: "",
                         note: "Đăng nhập ChatGPT qua Codex chính thức trên VPS; không cần API key"),
        AIProviderPreset(id: "openai", name: "OpenAI", format: .openAICompatible,
                         baseURL: "https://api.openai.com/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "", note: "GPT / o-series"),
        AIProviderPreset(id: "openai_responses", name: "OpenAI Responses (/responses)", format: .openAIResponses,
                         baseURL: "https://api.openai.com/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "arrow.left.arrow.right.circle", defaultModelFilter: "",
                         note: "Hỗ trợ o1-pro / o3-pro / GPT Responses API"),
        AIProviderPreset(id: "anthropic", name: "Anthropic Claude", format: .anthropic,
                         baseURL: "https://api.anthropic.com/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "", note: "Claude Opus / Sonnet / Haiku"),
        AIProviderPreset(id: "gemini", name: "Google Gemini (Free Tier)", format: .gemini,
                         baseURL: "https://generativelanguage.googleapis.com/v1beta", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "gemini", note: "Có gói miễn phí lớn (AI Studio) — Gemini Pro / Flash"),
        AIProviderPreset(id: "github_models", name: "GitHub Models (Free)", format: .openAICompatible,
                         baseURL: "https://models.inference.ai.azure.com", requiresAPIKey: false, isLocal: false,
                         symbol: "square.stack.3d.up", defaultModelFilter: "",
                         note: "Miễn phí bằng GitHub Token đã đăng nhập trong 3012 (GPT-4o / DeepSeek / Llama)"),
        AIProviderPreset(id: "openrouter_free", name: "OpenRouter Free (:free)", format: .openAICompatible,
                         baseURL: "https://openrouter.ai/api/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "arrow.triangle.branch", defaultModelFilter: ":free",
                         note: "Tự lọc model miễn phí (:free) — DeepSeek / Qwen / Llama / Gemini"),
        AIProviderPreset(id: "deepseek", name: "DeepSeek", format: .openAICompatible,
                         baseURL: "https://api.deepseek.com/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "", note: "DeepSeek Chat / Reasoner"),
        AIProviderPreset(id: "openrouter", name: "OpenRouter", format: .openAICompatible,
                         baseURL: "https://openrouter.ai/api/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "arrow.triangle.branch", defaultModelFilter: "openai/, anthropic/, google/",
                         note: "Hàng trăm model qua 1 API key"),
        AIProviderPreset(id: "xai", name: "xAI Grok", format: .openAICompatible,
                         baseURL: "https://api.x.ai/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "", note: "Grok"),
        AIProviderPreset(id: "mistral", name: "Mistral AI (Free Tier)", format: .openAICompatible,
                         baseURL: "https://api.mistral.ai/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "", note: "Có gói miễn phí — Mistral / Codestral"),
        AIProviderPreset(id: "groq", name: "Groq (Free Ultra-Fast)", format: .openAICompatible,
                         baseURL: "https://api.groq.com/openai/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "speedometer", defaultModelFilter: "", note: "Gói miễn phí siêu tốc (Llama 3.3 / Qwen / DeepSeek)"),
        AIProviderPreset(id: "cerebras", name: "Cerebras (Free Ultra-Fast)", format: .openAICompatible,
                         baseURL: "https://api.cerebras.ai/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cube", defaultModelFilter: "", note: "Gói miễn phí tốc độ cực nhanh (~2000 tok/s)"),
        AIProviderPreset(id: "together", name: "Together AI", format: .openAICompatible,
                         baseURL: "https://api.together.xyz/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "", note: "Model mã nguồn mở"),
        AIProviderPreset(id: "fireworks", name: "Fireworks AI", format: .openAICompatible,
                         baseURL: "https://api.fireworks.ai/inference/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "", note: "Model mã nguồn mở"),
        AIProviderPreset(id: "moonshot", name: "Moonshot Kimi", format: .openAICompatible,
                         baseURL: "https://api.moonshot.ai/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "", note: "Kimi"),
        AIProviderPreset(id: "qwen", name: "Alibaba Qwen", format: .openAICompatible,
                         baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "qwen", note: "Qwen (DashScope)"),
        AIProviderPreset(id: "zai", name: "Z.ai GLM", format: .openAICompatible,
                         baseURL: "https://api.z.ai/api/paas/v4", requiresAPIKey: true, isLocal: false,
                         symbol: "cloud", defaultModelFilter: "", note: "GLM"),
        AIProviderPreset(id: "custom", name: "Tuỳ chỉnh (OpenAI-compatible)", format: .openAICompatible,
                         baseURL: "https://", requiresAPIKey: false, isLocal: false,
                         symbol: "server.rack", defaultModelFilter: "", note: "Proxy riêng, VPS, vLLM, LiteLLM..."),
        AIProviderPreset(id: "custom_post", name: "Custom POST API (Tự cấu hình)", format: .customPost,
                         baseURL: "https://api.example.com/v1/chat/completions", requiresAPIKey: false, isLocal: false,
                         symbol: "paperplane.fill", defaultModelFilter: "",
                         note: "Tự cấu hình URL, Header, Body JSON, Import cURL / Raw HTTP & Live Inspector"),

        // Offline / Local
        AIProviderPreset(id: "apple", name: "Apple On-Device", format: .appleOnDevice,
                         baseURL: "", requiresAPIKey: false, isLocal: true,
                         symbol: "iphone", defaultModelFilter: "", note: "Offline 100% trên iPhone (iOS 26+)"),
        AIProviderPreset(id: "ollama", name: "Ollama (LAN)", format: .openAICompatible,
                         baseURL: "http://192.168.1.10:11434/v1", requiresAPIKey: false, isLocal: true,
                         symbol: "desktopcomputer", defaultModelFilter: "", note: "Máy tính / server trong mạng Wi-Fi"),
        AIProviderPreset(id: "lmstudio", name: "LM Studio (LAN)", format: .openAICompatible,
                         baseURL: "http://192.168.1.10:1234/v1", requiresAPIKey: false, isLocal: true,
                         symbol: "desktopcomputer", defaultModelFilter: "", note: "Máy tính trong mạng Wi-Fi")
    ]

    public var isFreeTierReady: Bool {
        ["builtin_free_ai", "ai_horde_free", "github_models", "openrouter_free", "gemini", "groq", "cerebras", "mistral", "apple", "ollama", "lmstudio"].contains(id)
    }

    public static func preset(id: String) -> AIProviderPreset? {
        all.first { $0.id == id }
    }
}

// MARK: - User Provider Profile (persisted; API key lives in the Keychain)

public struct AIProviderProfile: Codable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var presetID: String
    public var brandID: String? = nil
    public var codexHostKey: String? = nil
    public var codexWorkspaceID: String? = nil
    public var localAccountID: UUID? = nil
    public var localWorkspaceID: String? = nil
    public var localWorkspaceName: String? = nil
    public var localWorkspaceKind: String? = nil
    public var enablePromptCaching: Bool = true
    public var allowKeylessAccess: Bool = false
    public var format: AIAPIFormat
    public var baseURL: String
    public var selectionMode: AIModelSelectionMode
    public var fixedModelID: String
    public var modelFilter: String
    public var cachedModels: [AIModelInfo]
    public var lastModelRefresh: Date?
    public var useCustomTemperature: Bool
    public var temperature: Double
    public var maxOutputTokens: Int
    public var customPostConfig: AICustomPostConfig?

    public init(preset: AIProviderPreset) {
        self.id = UUID()
        self.name = preset.name
        self.presetID = preset.id
        self.format = preset.format
        self.baseURL = preset.baseURL
        if preset.id == "builtin_free_ai" {
            self.selectionMode = .fixed
            self.fixedModelID = FreeLLMDirectoryCore.kiloDefaultModel
            self.customPostConfig = nil
            self.cachedModels = FreeLLMDirectoryCore.kiloFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
            self.allowKeylessAccess = true
        } else if preset.id == "ai_horde_free" {
            self.selectionMode = .latestFlagship
            self.fixedModelID = FreeLLMDirectoryCore.aiHordeFallbackModels.first ?? ""
            self.customPostConfig = nil
            self.cachedModels = FreeLLMDirectoryCore.aiHordeFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
            self.allowKeylessAccess = true
        } else if preset.format == .customPost {
            self.selectionMode = .fixed
            self.fixedModelID = "gpt-4o"
            self.customPostConfig = AICustomPostConfig(endpointURL: preset.baseURL)
            self.cachedModels = []
            self.allowKeylessAccess = false
        } else {
            self.selectionMode = .latestFlagship
            self.fixedModelID = ""
            self.customPostConfig = nil
            self.cachedModels = []
            self.allowKeylessAccess = false
        }
        self.modelFilter = preset.defaultModelFilter
        self.lastModelRefresh = nil
        self.useCustomTemperature = false
        self.temperature = 0.2
        self.maxOutputTokens = 8192
        self.localAccountID = nil
        self.localWorkspaceID = nil
        self.localWorkspaceName = nil
        self.localWorkspaceKind = nil
        self.enablePromptCaching = true
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, presetID, format, baseURL, selectionMode, fixedModelID, modelFilter
        case cachedModels, lastModelRefresh, useCustomTemperature, temperature, maxOutputTokens
        case customPostConfig
        case brandID
        case codexHostKey
        case codexWorkspaceID
        case localAccountID
        case localWorkspaceID
        case localWorkspaceName
        case localWorkspaceKind
        case enablePromptCaching
        case allowKeylessAccess
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "AI"
        presetID = try c.decodeIfPresent(String.self, forKey: .presetID) ?? "custom"
        brandID = try c.decodeIfPresent(String.self, forKey: .brandID)
        codexHostKey = try c.decodeIfPresent(String.self, forKey: .codexHostKey)
        codexWorkspaceID = try c.decodeIfPresent(String.self, forKey: .codexWorkspaceID)
        localAccountID = try c.decodeIfPresent(UUID.self, forKey: .localAccountID)
        localWorkspaceID = try c.decodeIfPresent(String.self, forKey: .localWorkspaceID)
        localWorkspaceName = try c.decodeIfPresent(String.self, forKey: .localWorkspaceName)
        localWorkspaceKind = try c.decodeIfPresent(String.self, forKey: .localWorkspaceKind)
        enablePromptCaching = try c.decodeIfPresent(Bool.self, forKey: .enablePromptCaching) ?? true
        allowKeylessAccess = try c.decodeIfPresent(Bool.self, forKey: .allowKeylessAccess) ?? false
        format = try c.decodeIfPresent(AIAPIFormat.self, forKey: .format) ?? .openAICompatible
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        selectionMode = try c.decodeIfPresent(AIModelSelectionMode.self, forKey: .selectionMode) ?? .latestFlagship
        fixedModelID = try c.decodeIfPresent(String.self, forKey: .fixedModelID) ?? ""
        modelFilter = try c.decodeIfPresent(String.self, forKey: .modelFilter) ?? ""
        cachedModels = try c.decodeIfPresent([AIModelInfo].self, forKey: .cachedModels) ?? []
        lastModelRefresh = try c.decodeIfPresent(Date.self, forKey: .lastModelRefresh)
        useCustomTemperature = try c.decodeIfPresent(Bool.self, forKey: .useCustomTemperature) ?? false
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.2
        maxOutputTokens = try c.decodeIfPresent(Int.self, forKey: .maxOutputTokens) ?? 8192
        customPostConfig = try c.decodeIfPresent(AICustomPostConfig.self, forKey: .customPostConfig)
    }

    public var keychainAccount: String { "ai.apikey.\(id.uuidString)" }
    var displayBrand: AIProviderBrand? { brandID.flatMap(AIProviderBrand.init(rawValue:)) ?? AIProviderBrand.provider(presetID) }
    var chatBrand: AIProviderBrand? { brandID.flatMap(AIProviderBrand.init(rawValue:)) ?? AIProviderBrand.model(resolvedModelID) ?? displayBrand }
    public var customHeadersKeychainAccount: String { "ai.customheaders.\(id.uuidString)" }
    public var preset: AIProviderPreset? { AIProviderPreset.preset(id: presetID) }
    public var requiresAPIKey: Bool {
        if format == .codexAccount || format == .chatgptLocalOAuth || format == .githubCopilot { return false }
        if format == .customPost {
            let cfg = customPostConfig ?? AICustomPostConfig(endpointURL: baseURL)
            if cfg.bodyTemplate.contains("{{api_key}}") || cfg.endpointURL.contains("{{api_key}}") {
                return true
            }
            return cfg.headers.contains { $0.isEnabled && $0.value.contains("{{api_key}}") }
        }
        if allowKeylessAccess { return false }
        return preset?.requiresAPIKey ?? (format != .appleOnDevice)
    }
    public var needsAuthToken: Bool {
        if format == .codexAccount || format == .chatgptLocalOAuth || format == .githubCopilot { return false }
        if presetID == "github_models" { return true }
        return requiresAPIKey
    }
    public var isLocal: Bool { preset?.isLocal ?? false }

    /// The model actually used for the next request.
    public var resolvedModelID: String {
        if format == .appleOnDevice { return "apple-on-device" }
        let fixed = fixedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if format == .customPost {
            if !fixed.isEmpty { return fixed }
            let cfgDefault = customPostConfig?.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !cfgDefault.isEmpty { return cfgDefault }
            if !cachedModels.isEmpty, selectionMode != .fixed {
                return AIModelRanker.pickLatest(
                    from: cachedModels,
                    mode: selectionMode,
                    presetID: presetID,
                    filter: modelFilter,
                    format: format
                )?.id ?? ""
            }
            return ""
        }
        if selectionMode == .fixed { return fixed }
        return AIModelRanker.pickLatest(
            from: cachedModels,
            mode: selectionMode,
            presetID: presetID,
            filter: modelFilter,
            format: format
        )?.id ?? fixed
    }
}

// MARK: - Latest-Model Ranking (vendor-agnostic heuristics)

public enum AIModelRanker {
    /// Non-chat endpoints that would fail on a chat request.
    private static let excludedSubstrings: [String] = [
        "embed", "whisper", "tts", "transcribe", "dall-e", "moderation", "image", "imagen",
        "veo", "sora", "audio", "realtime", "davinci", "babbage", "rerank", "aqa",
        "deep-research", "computer-use", "native-audio", "lyria"
    ]
    private static let excludedTokens: Set<String> = ["live", "search", "guard", "ocr", "speech", "vl-embedding"]
    private static let fastTokens: Set<String> = [
        "mini", "nano", "flash", "haiku", "lite", "small", "fast", "instant", "tiny", "1b", "3b", "7b", "8b"
    ]

    static func tokens(_ id: String) -> [String] {
        id.lowercased()
            .split(whereSeparator: { "-_/:. ".contains($0) })
            .map(String.init)
    }

    public static func isChatCandidate(_ id: String, presetID: String, format: AIAPIFormat = .openAICompatible) -> Bool {
        let lower = id.lowercased()
        if lower == FreeLLMDirectoryCore.kiloDefaultModel || lower == "openrouter/free" {
            return true
        }
        if excludedSubstrings.contains(where: { lower.contains($0) }) { return false }
        let toks = tokens(id)
        if toks.contains(where: { excludedTokens.contains($0) }) { return false }
        // Preserve `:free` and keyless community instruct chat models while filtering legacy OpenAI completion `-instruct` endpoints.
        let isFreeOrCommunityChat = lower.hasSuffix(":free")
            || presetID == "builtin_free_ai"
            || presetID == "ai_horde_free"
            || presetID == "openrouter_free"
        if !isFreeOrCommunityChat && (lower.contains("-instruct") || toks.contains("instruct")) {
            return false
        }
        // Only filter Responses-API `-pro` models when using Chat Completions endpoints.
        if format != .openAIResponses && format != .customPost && format != .chatgptLocalOAuth {
            if lower == "o1-pro" || lower.hasSuffix("/o1-pro") {
                return false
            }
            if (presetID == "openai" || lower.hasPrefix("openai/")) && toks.last == "pro" {
                return false
            }
        }
        if presetID == "openai" || lower.hasPrefix("openai/") {
            if lower.hasPrefix("text-") || lower.hasPrefix("ada") || lower.hasPrefix("curie") { return false }
        }
        return true
    }

    public static func isFast(_ id: String) -> Bool {
        tokens(id).contains(where: { fastTokens.contains($0) })
    }

    public static func isSnapshotOrPreview(_ id: String) -> Bool {
        let lower = id.lowercased()
        if lower.contains("preview") || lower.contains("-exp") || lower.contains("experimental") { return true }
        if lower.range(of: #"\d{4}-?\d{2}-?\d{2}"#, options: .regularExpression) != nil { return true }
        return lower.range(of: #"-\d{3,4}$"#, options: .regularExpression) != nil
    }

    /// Extracts the weighted model generation score: `4.10` (41000) > `4.5` (40500) > `4.1` (40100).
    public static func versionScore(_ id: String) -> Double {
        let lower = id.lowercased()
        guard let regex = try? NSRegularExpression(pattern: #"(\d+)(?:\.(\d+)(?:\.(\d+))?)?"#) else { return 0 }
        let ns = lower as NSString
        let matches = regex.matches(in: lower, range: NSRange(location: 0, length: ns.length))
        var idx = 0
        while idx < matches.count {
            let m = matches[idx]
            let major = ns.substring(with: m.range(at: 1))
            let end = m.range.location + m.range.length
            if major.count >= 4 { idx += 1; continue } // dates / build numbers
            if end < ns.length {
                let next = ns.substring(with: NSRange(location: end, length: 1))
                if next == "b" || next == "k" || next == "x" || next == "m" { idx += 1; continue } // param sizes
            }
            let majorVal = Double(Int(major) ?? 0)
            var minorVal = 0.0
            var patchVal = 0.0
            if m.range(at: 2).location != NSNotFound {
                let minorStr = ns.substring(with: m.range(at: 2))
                if minorStr.count < 4 {
                    minorVal = Double(Int(minorStr) ?? 0)
                    if m.range(at: 3).location != NSNotFound {
                        let patchStr = ns.substring(with: m.range(at: 3))
                        if patchStr.count < 4 {
                            patchVal = Double(Int(patchStr) ?? 0)
                        }
                    }
                }
            } else if idx + 1 < matches.count, end < ns.length {
                let n = matches[idx + 1]
                let minorStr = ns.substring(with: n.range(at: 1))
                let separator = ns.substring(with: NSRange(location: end, length: 1))
                let nEnd = n.range.location + n.range.length
                let followedBySize = nEnd < ns.length && ["b", "k", "x", "m"].contains(ns.substring(with: NSRange(location: nEnd, length: 1)))
                if separator == "-", n.range.location == end + 1, minorStr.count <= 2,
                   n.range(at: 2).location == NSNotFound, !followedBySize {
                    minorVal = Double(Int(minorStr) ?? 0)
                }
            }
            return majorVal * 10_000.0 + minorVal * 100.0 + patchVal
        }
        return 0
    }

    private struct RankKey {
        let hasValidEpoch: Int
        let epochBucket: Int64
        let versionScore: Double
        let isStable: Int
        let exactTime: Double
        let idLength: Int
        let id: String
    }

    private static func rankKey(for model: AIModelInfo) -> RankKey {
        let validTime: Double? = model.createdAt.flatMap { date in
            let t = date.timeIntervalSince1970
            return t.isFinite ? t : nil
        }
        let hasValidEpoch = validTime != nil ? 1 : 0
        let epochBucket: Int64
        if let t = validTime {
            let rawBucket = (t / 172_800.0).rounded(.down)
            let clamped = min(max(rawBucket, Double(Int64.min / 2)), Double(Int64.max / 2))
            epochBucket = Int64(clamped)
        } else {
            epochBucket = 0
        }
        let score = versionScore(model.id)
        let safeScore = score.isFinite ? score : 0.0
        return RankKey(
            hasValidEpoch: hasValidEpoch,
            epochBucket: epochBucket,
            versionScore: safeScore,
            isStable: isSnapshotOrPreview(model.id) ? 0 : 1,
            exactTime: validTime ?? 0.0,
            idLength: model.id.count,
            id: model.id
        )
    }

    static func isNewer(_ a: AIModelInfo, than b: AIModelInfo) -> Bool {
        let ka = rankKey(for: a)
        let kb = rankKey(for: b)
        if ka.hasValidEpoch != kb.hasValidEpoch { return ka.hasValidEpoch > kb.hasValidEpoch }
        if ka.epochBucket != kb.epochBucket { return ka.epochBucket > kb.epochBucket }
        if ka.versionScore != kb.versionScore { return ka.versionScore > kb.versionScore }
        if ka.isStable != kb.isStable { return ka.isStable > kb.isStable }
        if ka.exactTime != kb.exactTime { return ka.exactTime > kb.exactTime }
        if ka.idLength != kb.idLength { return ka.idLength < kb.idLength }
        return ka.id < kb.id
    }

    public static func rankedCandidates(
        from models: [AIModelInfo],
        presetID: String,
        filter: String,
        format: AIAPIFormat = .openAICompatible
    ) -> [AIModelInfo] {
        let filterTokens = filter
            .lowercased()
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var candidates = models.filter { isChatCandidate($0.id, presetID: presetID, format: format) }
        if !filterTokens.isEmpty {
            candidates = candidates.filter { model in
                let hay = (model.id + " " + model.displayName).lowercased()
                return filterTokens.contains { hay.contains($0) }
            }
        }
        return candidates.sorted { isNewer($0, than: $1) }
    }

    public static func pickLatest(
        from models: [AIModelInfo],
        mode: AIModelSelectionMode,
        presetID: String,
        filter: String,
        format: AIAPIFormat = .openAICompatible
    ) -> AIModelInfo? {
        let ranked = rankedCandidates(from: models, presetID: presetID, filter: filter, format: format)
        guard !ranked.isEmpty else { return nil }
        switch mode {
        case .latestFast:
            return ranked.first(where: { isFast($0.id) }) ?? ranked.first
        case .latestFlagship, .fixed:
            return ranked.first(where: { !isFast($0.id) }) ?? ranked.first
        }
    }
}

// The standalone core test target compiles this file without the app's UI catalog.
private func localizedAIProviderModels(_ vi: String, _ en: String, values: [String] = []) -> String {
    #if os(iOS)
    return L10n.tr(vi, en, values: values)
    #else
    return vi
    #endif
}
