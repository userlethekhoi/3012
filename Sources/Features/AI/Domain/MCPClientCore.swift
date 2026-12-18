import Foundation

/// Persisted configuration for a remote MCP (Model Context Protocol) HTTPS server.
public struct MCPServerConfig: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var endpointURL: String
    public var isEnabled: Bool
    public var authHeaderName: String
    public var authHeaderPrefix: String

    public init(
        id: UUID = UUID(),
        name: String,
        endpointURL: String,
        isEnabled: Bool = true,
        authHeaderName: String = "Authorization",
        authHeaderPrefix: String = "Bearer "
    ) {
        self.id = id
        self.name = name
        self.endpointURL = endpointURL
        self.isEnabled = isEnabled
        self.authHeaderName = authHeaderName
        self.authHeaderPrefix = authHeaderPrefix
    }

    /// Keychain account identifier used to store this server's authentication secret.
    public var keychainAccountKey: String {
        "mcp_server_token_\(id.uuidString)"
    }

    /// Sanitized lowercase `[a-z0-9_]` slug (up to 24 chars, never containing `__`).
    public var slug: String {
        MCPClientCore.sanitizeSlug(name, maxLength: 24)
    }
}

/// Descriptor for a single tool advertised by a remote MCP server via `tools/list`.
public struct MCPToolDescriptor: Identifiable, Codable, Equatable, Sendable {
    public static let defaultInputSchemaJSON = #"{"type":"object","properties":{}}"#

    public var id: String { qualifiedName }
    public let serverID: UUID
    public let serverSlug: String
    public let serverName: String
    public let name: String
    public let description: String
    public let inputSchemaJSON: String
    public let readOnlyHint: Bool
    public let destructiveHint: Bool

    public init(
        serverID: UUID,
        serverSlug: String,
        serverName: String,
        name: String,
        description: String = "",
        inputSchemaJSON: String = MCPToolDescriptor.defaultInputSchemaJSON,
        readOnlyHint: Bool = false,
        destructiveHint: Bool = true
    ) {
        self.serverID = serverID
        self.serverSlug = MCPClientCore.sanitizeSlug(serverSlug, maxLength: 24)
        self.serverName = serverName
        self.name = name
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON.isEmpty ? MCPToolDescriptor.defaultInputSchemaJSON : inputSchemaJSON
        self.readOnlyHint = readOnlyHint
        self.destructiveHint = destructiveHint
    }

    /// Provider-compatible qualified tool name (`mcp__<serverSlug>__<sanitizedToolName>`),
    /// strictly `[a-zA-Z0-9_-]` and at most 64 characters for OpenAI/Anthropic/Gemini compatibility.
    public var qualifiedName: String {
        let safeServerSlug = MCPClientCore.sanitizeSlug(serverSlug, maxLength: 24)
        let prefix = "mcp__\(safeServerSlug)__"
        let maxToolLength = max(1, 64 - prefix.count)
        let safeTool = MCPClientCore.sanitizeToolName(name, maxLength: maxToolLength)
        return prefix + safeTool
    }
}

/// Normalized result returned from an MCP `tools/call` invocation.
public struct MCPToolCallResult: Equatable, Sendable {
    public let isError: Bool
    public let contentText: String

    public init(isError: Bool, contentText: String) {
        self.isError = isError
        self.contentText = contentText
    }
}

/// Typed parsing/protocol errors for MCP JSON-RPC 2.0 responses.
public enum MCPClientError: Error, LocalizedError, Equatable, Sendable {
    case invalidPayload
    case invalidJSONRPCResponse
    case missingResult
    case rpcError(code: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidPayload:
            return "Invalid or unreadable MCP response payload."
        case .invalidJSONRPCResponse:
            return "Malformed MCP JSON-RPC 2.0 response."
        case .missingResult:
            return "MCP response did not contain a result object."
        case .rpcError(let code, let message):
            return "MCP error (\(code)): \(message)"
        }
    }
}

/// Pure Foundation MCP (Model Context Protocol) JSON-RPC 2.0 client core with strict SSRF protection.
public enum MCPClientCore {
    private static let blockedExactHosts: Set<String> = [
        "localhost",
        "localhost.localdomain",
        "ip6-localhost",
        "ip6-loopback",
        "metadata",
        "metadata.google.internal",
        "metadata.goog",
        "instance-data"
    ]

    private static let blockedHostSuffixes: [String] = [
        ".localhost",
        ".local",
        ".internal",
        ".localdomain",
        ".home.arpa",
        ".lan",
        ".intranet"
    ]

    /// Strict SSRF guard for remote MCP server endpoints.
    /// Allows ONLY public HTTPS URLs; rejects whitespace/control chars, credentials, backslashes,
    /// all IPv6 literals, local/internal/metadata hosts, octal/hex/shorthand/private/CGNAT/loopback/
    /// link-local/multicast/RFC-6890 IPv4 addresses, invalid ports, and numeric TLDs.
    public static func isSafePublicHTTPSURL(_ raw: String) -> Bool {
        guard !raw.isEmpty,
              raw.count <= 2048,
              !containsWhitespaceOrControl(raw),
              !raw.contains("\\") else {
            return false
        }

        let lower = raw.lowercased()
        guard lower.hasPrefix("https://"), raw.count > "https://".count else {
            return false
        }

        let afterScheme = lower.dropFirst("https://".count)
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        let authority = String(afterScheme[..<authorityEnd])

        guard !authority.isEmpty,
              !authority.contains("@"),
              !authority.contains("["),
              !authority.contains("]") else {
            return false
        }

        let rawHost: String
        if let colonIndex = authority.firstIndex(of: ":") {
            rawHost = String(authority[..<colonIndex])
            let portPart = authority[authority.index(after: colonIndex)...]
            guard !portPart.isEmpty,
                  !portPart.contains(":"),
                  portPart.unicodeScalars.allSatisfy(isASCIIDigit),
                  !(portPart.count > 1 && portPart.hasPrefix("0")),
                  let port = Int(portPart),
                  (1...65535).contains(port) else {
                return false
            }
        } else {
            rawHost = authority
        }

        var host = rawHost
        if host.hasSuffix(".") {
            host.removeLast()
        }

        guard !host.isEmpty,
              host.count <= 253,
              !host.contains(":"),
              !host.hasPrefix("."),
              !host.hasSuffix("."),
              !host.contains("..") else {
            return false
        }

        if blockedExactHosts.contains(host) {
            return false
        }
        if blockedHostSuffixes.contains(where: { host.hasSuffix($0) }) {
            return false
        }

        if looksLikeNumericHost(host) {
            guard let octets = parseStrictIPv4(host) else {
                return false
            }
            return !isPrivateOrReservedIPv4(octets)
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }

        for label in labels {
            guard !label.isEmpty,
                  label.count <= 63,
                  !label.hasPrefix("-"),
                  !label.hasSuffix("-") else {
                return false
            }
            for scalar in label.unicodeScalars {
                if isASCIILowerAlpha(scalar) || isASCIIDigit(scalar) || scalar.value == 45 {
                    continue
                }
                return false
            }
        }

        guard let tld = labels.last, tld.count >= 2 else { return false }
        let isAllAlphaTLD = tld.unicodeScalars.allSatisfy(isASCIILowerAlpha)
        let isPunycodeTLD = tld.hasPrefix("xn--") && tld.count >= 6
        guard isAllAlphaTLD || isPunycodeTLD else {
            return false
        }

        return URL(string: raw) != nil
    }

    /// Sanitizes an arbitrary server name into a lowercase `[a-z0-9_]` slug of at most `maxLength` chars.
    /// Consecutive underscores are collapsed to a single underscore so slugs never contain `__`.
    public static func sanitizeSlug(_ raw: String, maxLength: Int = 24) -> String {
        let limit = max(1, maxLength)
        var result = ""
        result.reserveCapacity(min(raw.count, limit))
        var previousWasUnderscore = false

        for scalar in raw.lowercased().unicodeScalars {
            if isASCIILowerAlpha(scalar) || isASCIIDigit(scalar) {
                result.unicodeScalars.append(scalar)
                previousWasUnderscore = false
            } else if !result.isEmpty && !previousWasUnderscore {
                result.append("_")
                previousWasUnderscore = true
            }
            if result.count >= limit {
                break
            }
        }

        while result.hasSuffix("_") {
            result.removeLast()
        }
        while result.hasPrefix("_") {
            result.removeFirst()
        }

        if result.isEmpty {
            return String("server".prefix(limit))
        }
        return result
    }

    /// Builds a JSON-RPC 2.0 `initialize` request for MCP protocol `2024-11-05`.
    public static func buildInitializeRequest(id: Int = 1) -> Data? {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": "initialize",
            "params": [
                "protocolVersion": "2024-11-05",
                "capabilities": [String: Any](),
                "clientInfo": [
                    "name": "3012-mcp-client",
                    "version": "1.0"
                ]
            ]
        ]
        return serializeJSON(payload)
    }

    /// Builds a JSON-RPC 2.0 `tools/list` request.
    public static func buildListToolsRequest(id: Int = 2) -> Data? {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": "tools/list",
            "params": [String: Any]()
        ]
        return serializeJSON(payload)
    }

    /// Builds a JSON-RPC 2.0 `tools/call` request.
    public static func buildCallToolRequest(
        id: Int = 3,
        toolName: String,
        arguments: [String: Any]
    ) -> Data? {
        let trimmedName = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, JSONSerialization.isValidJSONObject(arguments) else {
            return nil
        }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": "tools/call",
            "params": [
                "name": trimmedName,
                "arguments": arguments
            ]
        ]
        return serializeJSON(payload)
    }

    /// Extracts the JSON-RPC payload from either an `application/json` body or a `text/event-stream` SSE envelope.
    public static func extractJSONRPCPayload(from rawData: Data, contentType: String? = nil) -> Data? {
        guard !rawData.isEmpty else { return nil }

        let isDeclaredSSE = contentType?.lowercased().contains("text/event-stream") ?? false
        guard let rawText = String(data: rawData, encoding: .utf8) else {
            return nil
        }

        let cleanedText = stripUTF8BOM(rawText)
        let trimmed = cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if !isDeclaredSSE && (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")) {
            guard let jsonData = trimmed.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: jsonData)) != nil else {
                return nil
            }
            return jsonData
        }

        let looksLikeSSE = isDeclaredSSE
            || trimmed.hasPrefix("data:")
            || trimmed.hasPrefix("event:")
            || trimmed.hasPrefix("id:")
            || trimmed.hasPrefix(":")
            || cleanedText.contains("\ndata:")
            || cleanedText.contains("\r\ndata:")

        guard looksLikeSSE else {
            return nil
        }

        return extractJSONRPCFromSSE(cleanedText)
    }

    /// Parses an MCP `tools/list` JSON-RPC response (JSON or SSE) into normalized `MCPToolDescriptor` values.
    public static func parseToolsListResponse(
        _ data: Data,
        server: MCPServerConfig,
        contentType: String? = nil
    ) throws -> [MCPToolDescriptor] {
        guard let payloadData = extractJSONRPCPayload(from: data, contentType: contentType) else {
            throw MCPClientError.invalidPayload
        }
        guard let root = (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any] else {
            throw MCPClientError.invalidJSONRPCResponse
        }

        if let errorObj = root["error"] as? [String: Any] {
            let code = strictInt(errorObj["code"]) ?? -1
            let message = (errorObj["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MCPClientError.rpcError(
                code: code,
                message: (message?.isEmpty == false ? message : nil) ?? "Unknown MCP error"
            )
        }

        guard let result = root["result"] as? [String: Any] else {
            throw MCPClientError.missingResult
        }
        guard let rawTools = result["tools"] as? [[String: Any]] else {
            throw MCPClientError.invalidJSONRPCResponse
        }

        let serverSlug = server.slug
        var descriptors: [MCPToolDescriptor] = []
        var seenQualified: Set<String> = []
        descriptors.reserveCapacity(rawTools.count)

        for rawTool in rawTools {
            guard let rawName = rawTool["name"] as? String else { continue }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }

            let description = (rawTool["description"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            let schemaObject = (rawTool["inputSchema"] as? [String: Any])
                ?? (rawTool["input_schema"] as? [String: Any])
            let inputSchemaJSON: String
            if let schemaObject,
               let schemaData = serializeJSON(schemaObject),
               let schemaString = String(data: schemaData, encoding: .utf8),
               !schemaString.isEmpty {
                inputSchemaJSON = schemaString
            } else {
                inputSchemaJSON = MCPToolDescriptor.defaultInputSchemaJSON
            }

            let annotations = rawTool["annotations"] as? [String: Any]
            let readOnlyHint = (strictBool(annotations?["readOnlyHint"]) == true)
            let destructiveHint = (strictBool(annotations?["destructiveHint"]) != false)

            let descriptor = MCPToolDescriptor(
                serverID: server.id,
                serverSlug: serverSlug,
                serverName: server.name,
                name: name,
                description: description,
                inputSchemaJSON: inputSchemaJSON,
                readOnlyHint: readOnlyHint,
                destructiveHint: destructiveHint
            )

            if seenQualified.insert(descriptor.qualifiedName).inserted {
                descriptors.append(descriptor)
            }
        }

        return descriptors
    }

    /// Parses an MCP `tools/call` JSON-RPC response (JSON or SSE), extracting `result.content[]` text items
    /// and `result.isError`, or surfacing JSON-RPC `error.message` as an error result.
    public static func parseToolCallResponse(
        _ data: Data,
        contentType: String? = nil
    ) throws -> MCPToolCallResult {
        guard let payloadData = extractJSONRPCPayload(from: data, contentType: contentType) else {
            throw MCPClientError.invalidPayload
        }
        guard let root = (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any] else {
            throw MCPClientError.invalidJSONRPCResponse
        }

        if let errorObj = root["error"] as? [String: Any] {
            let message = (errorObj["message"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallback = message.isEmpty ? "Unknown MCP error" : message
            return MCPToolCallResult(isError: true, contentText: fallback)
        }

        guard let result = root["result"] as? [String: Any] else {
            throw MCPClientError.missingResult
        }

        let isError = strictBool(result["isError"]) ?? false
        var parts: [String] = []

        if let contentItems = result["content"] as? [[String: Any]] {
            for item in contentItems {
                let itemType = (item["type"] as? String)?.lowercased() ?? "text"
                if let text = item["text"] as? String {
                    parts.append(text)
                } else if itemType == "resource", let resource = item["resource"] as? [String: Any] {
                    if let resourceText = resource["text"] as? String {
                        parts.append(resourceText)
                    } else if let uri = resource["uri"] as? String, !uri.isEmpty {
                        parts.append(uri)
                    }
                } else if itemType == "image" {
                    let mime = (item["mimeType"] as? String) ?? "image"
                    parts.append("[\(mime)]")
                }
            }
        } else if let directText = result["text"] as? String {
            parts.append(directText)
        } else if let structured = result["structuredContent"] as? [String: Any],
                  let structuredData = serializeJSON(structured),
                  let structuredText = String(data: structuredData, encoding: .utf8) {
            parts.append(structuredText)
        }

        return MCPToolCallResult(
            isError: isError,
            contentText: parts.joined(separator: "\n")
        )
    }

    /// Parses a qualified MCP tool name (`mcp__<serverSlug>__<toolName>`) back into `(serverSlug, toolName)`.
    public static func parseQualifiedToolName(_ qualified: String) -> (serverSlug: String, toolName: String)? {
        let prefix = "mcp__"
        guard qualified.hasPrefix(prefix) else { return nil }

        let remainder = String(qualified.dropFirst(prefix.count))
        guard let separatorRange = remainder.range(of: "__") else {
            return nil
        }

        let serverSlug = String(remainder[..<separatorRange.lowerBound])
        let toolName = String(remainder[separatorRange.upperBound...])

        guard !serverSlug.isEmpty,
              !toolName.isEmpty,
              serverSlug.unicodeScalars.allSatisfy({ isASCIILowerAlpha($0) || isASCIIDigit($0) || $0.value == 95 }),
              toolName.unicodeScalars.allSatisfy(isToolNameScalar) else {
            return nil
        }

        return (serverSlug: serverSlug, toolName: toolName)
    }

    // MARK: - Internal / Private Helpers

    static func sanitizeToolName(_ raw: String, maxLength: Int) -> String {
        let limit = max(1, maxLength)
        var result = ""
        result.reserveCapacity(min(raw.count, limit))

        for scalar in raw.unicodeScalars {
            if isToolNameScalar(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                result.append("_")
            }
            if result.count >= limit {
                break
            }
        }

        if result.isEmpty || result.unicodeScalars.allSatisfy({ $0.value == 95 }) {
            return String("tool".prefix(limit))
        }
        return result
    }

    private static func extractJSONRPCFromSSE(_ text: String) -> Data? {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        var currentDataLines: [String] = []
        var preferredResponseData: Data?
        var fallbackJSONData: Data?

        func finalizeEvent() {
            guard !currentDataLines.isEmpty else { return }
            let joined = currentDataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            currentDataLines.removeAll(keepingCapacity: true)

            guard !joined.isEmpty,
                  joined != "[DONE]",
                  let candidateData = joined.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: candidateData) else {
                return
            }

            if let dict = parsed as? [String: Any] {
                if dict["result"] != nil || dict["error"] != nil {
                    preferredResponseData = candidateData
                } else {
                    fallbackJSONData = candidateData
                }
            } else if fallbackJSONData == nil {
                fallbackJSONData = candidateData
            }
        }

        for rawLine in lines {
            if rawLine.isEmpty {
                finalizeEvent()
                continue
            }
            if rawLine.hasPrefix("data:") {
                var value = rawLine.dropFirst(5)
                if value.first == " " {
                    value = value.dropFirst()
                }
                currentDataLines.append(String(value))
            }
        }
        finalizeEvent()

        return preferredResponseData ?? fallbackJSONData
    }

    private static func stripUTF8BOM(_ text: String) -> String {
        if text.unicodeScalars.first?.value == 0xFEFF {
            let afterBOM = text.unicodeScalars.index(after: text.unicodeScalars.startIndex)
            return String(text[afterBOM...])
        }
        return text
    }

    private static func serializeJSON(_ object: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func strictBool(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        #if os(Linux)
        return value as? Bool
        #else
        guard let num = value as? NSNumber,
              type(of: num) == type(of: NSNumber(value: true)) else {
            return nil
        }
        return num.boolValue
        #endif
    }

    private static func strictInt(_ value: Any?) -> Int? {
        guard let value, strictBool(value) == nil else { return nil }
        if let intVal = value as? Int { return intVal }
        if let int64Val = value as? Int64 { return Int(exactly: int64Val) }
        if let num = value as? NSNumber {
            let doubleVal = num.doubleValue
            guard doubleVal.isFinite,
                  doubleVal >= Double(Int.min),
                  doubleVal < Double(Int.max),
                  doubleVal.rounded(.towardZero) == doubleVal else {
                return nil
            }
            return Int(doubleVal)
        }
        return nil
    }

    private static func containsWhitespaceOrControl(_ raw: String) -> Bool {
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v <= 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 || scalar.properties.isWhitespace {
                return true
            }
        }
        return false
    }

    private static func isASCIIDigit(_ scalar: UnicodeScalar) -> Bool {
        scalar.value >= 48 && scalar.value <= 57
    }

    private static func isASCIILowerAlpha(_ scalar: UnicodeScalar) -> Bool {
        scalar.value >= 97 && scalar.value <= 122
    }

    private static func isASCIIUpperAlpha(_ scalar: UnicodeScalar) -> Bool {
        scalar.value >= 65 && scalar.value <= 90
    }

    private static func isASCIIHexDigit(_ scalar: UnicodeScalar) -> Bool {
        isASCIIDigit(scalar)
            || (scalar.value >= 65 && scalar.value <= 70)
            || (scalar.value >= 97 && scalar.value <= 102)
    }

    private static func isToolNameScalar(_ scalar: UnicodeScalar) -> Bool {
        isASCIILowerAlpha(scalar)
            || isASCIIUpperAlpha(scalar)
            || isASCIIDigit(scalar)
            || scalar.value == 95 // '_'
            || scalar.value == 45 // '-'
    }

    private static func looksLikeNumericHost(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        for part in parts {
            guard !part.isEmpty else { return true }
            let token = String(part)
            if token.hasPrefix("0x") {
                let hexDigits = token.dropFirst(2)
                if hexDigits.isEmpty || !hexDigits.unicodeScalars.allSatisfy(isASCIIHexDigit) {
                    return false
                }
            } else if !token.unicodeScalars.allSatisfy(isASCIIDigit) {
                return false
            }
        }
        return true
    }

    private static func parseStrictIPv4(_ host: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            let token = String(part)
            guard !token.isEmpty,
                  token.unicodeScalars.allSatisfy(isASCIIDigit),
                  !(token.count > 1 && token.hasPrefix("0")),
                  let value = UInt8(token) else {
                return nil
            }
            octets.append(value)
        }
        return (octets[0], octets[1], octets[2], octets[3])
    }

    private static func isPrivateOrReservedIPv4(_ ip: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
        let (a, b, c, _) = ip
        if a == 0 { return true }                            // 0.0.0.0/8
        if a == 10 { return true }                           // 10.0.0.0/8
        if a == 100 && (64...127).contains(b) { return true } // 100.64.0.0/10 CGNAT
        if a == 127 { return true }                          // 127.0.0.0/8 loopback
        if a == 169 && b == 254 { return true }              // 169.254.0.0/16 link-local / IMDS
        if a == 172 && (16...31).contains(b) { return true } // 172.16.0.0/12
        if a == 192 && b == 0 && (c == 0 || c == 2) { return true } // 192.0.0.0/24 & TEST-NET-1
        if a == 192 && b == 168 { return true }              // 192.168.0.0/16
        if a == 198 && (b == 18 || b == 19) { return true }  // 198.18.0.0/15
        if a == 198 && b == 51 && c == 100 { return true }   // 198.51.100.0/24 TEST-NET-2
        if a == 203 && b == 0 && c == 113 { return true }    // 203.0.113.0/24 TEST-NET-3
        if a >= 224 { return true }                          // multicast + reserved + broadcast
        return false
    }
}
