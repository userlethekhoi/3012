import Foundation

/// Protocol category for a parsed `.http` / `.rest` collection request.
public enum HTTPRequestKind: String, Codable, Equatable, Sendable {
    case rest
    case graphql
    case websocket
}

/// Ordered HTTP header key-value pair (`Codable`, `Equatable`, `Sendable`).
public struct HTTPHeaderPair: Codable, Equatable, Sendable {
    public let key: String
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// A single executable request parsed from an `.http` / `.rest` collection document.
public struct HTTPCollectionRequest: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let method: String
    public let rawURL: String
    public let headers: [HTTPHeaderPair]
    public let body: String
    public let lineNumber: Int
    public let kind: HTTPRequestKind

    public init(
        id: String,
        name: String,
        method: String,
        rawURL: String,
        headers: [HTTPHeaderPair],
        body: String,
        lineNumber: Int,
        kind: HTTPRequestKind
    ) {
        self.id = id
        self.name = name
        self.method = method
        self.rawURL = rawURL
        self.headers = headers
        self.body = body
        self.lineNumber = lineNumber
        self.kind = kind
    }
}

/// Parsed `.http` / `.rest` document containing file-level `@var = value` variables and requests.
public struct HTTPCollectionDocument: Equatable, Sendable {
    public let variables: [String: String]
    public let requests: [HTTPCollectionRequest]

    public init(
        variables: [String: String],
        requests: [HTTPCollectionRequest]
    ) {
        self.variables = variables
        self.requests = requests
    }
}

/// Pure Foundation parser, variable/secret interpolator, and code exporter for `.http` / `.rest` collections.
public enum HTTPCollectionCore {
    private static let supportedMethods: Set<String> = [
        "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "WS", "GRAPHQL", "TRACE", "CONNECT"
    ]

    private enum ParseState {
        case beforeRequest
        case inHeaders
        case inBody
    }

    private struct DraftRequest {
        let name: String
        let method: String
        var rawURL: String
        var headers: [HTTPHeaderPair]
        var bodyLines: [String]
        let lineNumber: Int
    }

    /// Parses an `.http` / `.rest` file containing `@var = value` directives, `### Name` separators,
    /// `#` and `//` comments, `METHOD URL [HTTP/1.1]`, headers, and request bodies.
    public static func parse(_ source: String) -> HTTPCollectionDocument {
        guard !source.isEmpty else {
            return HTTPCollectionDocument(variables: [:], requests: [])
        }

        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var variables: [String: String] = [:]
        var requests: [HTTPCollectionRequest] = []

        var state: ParseState = .beforeRequest
        var pendingName: String = ""
        var draft: DraftRequest?

        func flushDraft() {
            guard var active = draft else { return }
            draft = nil
            state = .beforeRequest

            while let last = active.bodyLines.last,
                  last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                active.bodyLines.removeLast()
            }

            let body = active.bodyLines.joined(separator: "\n")
            let displayName = active.name.isEmpty ? "\(active.method) \(active.rawURL)" : active.name
            let kind = detectKind(
                method: active.method,
                rawURL: active.rawURL,
                headers: active.headers,
                variables: variables
            )

            let request = HTTPCollectionRequest(
                id: "req-\(requests.count)-\(active.lineNumber)",
                name: displayName,
                method: active.method,
                rawURL: active.rawURL,
                headers: active.headers,
                body: body,
                lineNumber: active.lineNumber,
                kind: kind
            )
            requests.append(request)
        }

        for (zeroIndex, rawLine) in lines.enumerated() {
            let lineNumber = zeroIndex + 1
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if isSeparatorLine(trimmed) {
                flushDraft()
                pendingName = extractSeparatorName(trimmed)
                continue
            }

            switch state {
            case .beforeRequest:
                if trimmed.isEmpty {
                    continue
                }
                if trimmed.hasPrefix("#") || trimmed.hasPrefix("//") {
                    if pendingName.isEmpty, let commentName = extractDirectiveName(trimmed) {
                        pendingName = commentName
                    }
                    continue
                }
                if let variable = parseVariableDeclaration(trimmed) {
                    variables[variable.name] = variable.value
                    continue
                }
                if let requestLine = parseRequestLine(trimmed) {
                    draft = DraftRequest(
                        name: pendingName,
                        method: requestLine.method,
                        rawURL: requestLine.rawURL,
                        headers: [],
                        bodyLines: [],
                        lineNumber: lineNumber
                    )
                    pendingName = ""
                    state = .inHeaders
                }

            case .inHeaders:
                if trimmed.isEmpty {
                    state = .inBody
                    continue
                }
                if trimmed.hasPrefix("#") || trimmed.hasPrefix("//") {
                    continue
                }
                if var active = draft, active.headers.isEmpty, (trimmed.hasPrefix("?") || trimmed.hasPrefix("&")) {
                    active.rawURL += trimmed
                    draft = active
                    continue
                }
                if let header = parseHeaderLine(rawLine) {
                    draft?.headers.append(header)
                } else {
                    // Treat non-header line without preceding blank line as body fallback.
                    draft?.bodyLines.append(rawLine)
                    state = .inBody
                }

            case .inBody:
                draft?.bodyLines.append(rawLine)
            }
        }

        flushDraft()
        return HTTPCollectionDocument(variables: variables, requests: requests)
    }

    /// Interpolates `{{secret:KEY}}` via `secretResolver(KEY)` and `{{VAR}}` via `fileVariables[VAR]`
    /// then `secretResolver(VAR)`, recording unresolved keys without mutating the source template.
    public static func interpolate(
        _ template: String,
        fileVariables: [String: String],
        secretResolver: (String) -> String?
    ) -> (resolved: String, missingKeys: [String]) {
        var missingKeys: [String] = []
        var seenMissing: Set<String> = []
        var visitedVars: Set<String> = []

        let resolved = interpolateRecursive(
            template,
            fileVariables: fileVariables,
            secretResolver: secretResolver,
            visitedVars: &visitedVars,
            depth: 0,
            missingKeys: &missingKeys,
            seenMissing: &seenMissing
        )
        return (resolved: resolved, missingKeys: missingKeys)
    }

    /// Returns deduplicated `KEY` names from all `{{secret:KEY}}` placeholders in `source`, preserving order.
    public static func referencedSecretKeys(in source: String) -> [String] {
        var keys: [String] = []
        var seen: Set<String> = []

        var index = source.startIndex
        while index < source.endIndex {
            guard let openRange = source.range(of: "{{", range: index..<source.endIndex) else {
                break
            }
            let tokenStart = openRange.upperBound
            guard let closeRange = source.range(of: "}}", range: tokenStart..<source.endIndex) else {
                break
            }
            let rawToken = String(source[tokenStart..<closeRange.lowerBound])
            if rawToken.contains("\n") || rawToken.contains("{{") {
                index = tokenStart
                continue
            }
            let trimmedToken = rawToken.trimmingCharacters(in: .whitespaces)
            if let secretKey = extractSecretKey(from: trimmedToken), !secretKey.isEmpty {
                if seen.insert(secretKey).inserted {
                    keys.append(secretKey)
                }
            }
            index = closeRange.upperBound
        }

        return keys
    }

    /// Exports a request as a POSIX single-quote-escaped `curl` command.
    public static func exportCurl(
        request: HTTPCollectionRequest,
        resolvedURL: String,
        resolvedHeaders: [HTTPHeaderPair],
        resolvedBody: String,
        redactSecrets: Bool = true,
        secretValues: [String] = []
    ) -> String {
        let effectiveMethod: String
        if request.kind == .graphql && request.method.uppercased() == "GRAPHQL" {
            effectiveMethod = "POST"
        } else if request.kind == .websocket && request.method.uppercased() == "WS" {
            effectiveMethod = "GET"
        } else {
            effectiveMethod = request.method.uppercased()
        }

        let sortedSecrets = redactSecrets ? normalizedSecretLiterals(secretValues) : []
        let safeURL = redactSecrets
            ? scrubSecretLiterals(in: redactSensitiveQueryParams(in: resolvedURL), sortedSecrets: sortedSecrets)
            : resolvedURL
        let safeBody = redactSecrets
            ? scrubSecretLiterals(in: resolvedBody, sortedSecrets: sortedSecrets)
            : resolvedBody

        var parts: [String] = ["curl -X \(effectiveMethod) \(posixSingleQuote(safeURL))"]
        for header in resolvedHeaders {
            let value = redactSecrets
                ? scrubSecretLiterals(in: redactedHeaderValue(key: header.key, value: header.value), sortedSecrets: sortedSecrets)
                : header.value
            parts.append("  -H \(posixSingleQuote("\(header.key): \(value)"))")
        }
        if !safeBody.isEmpty {
            parts.append("  --data-raw \(posixSingleQuote(safeBody))")
        }
        return parts.joined(separator: " \\\n")
    }

    /// Exports a request as a JavaScript `fetch(...)` (or `WebSocket`) snippet.
    public static func exportFetchJS(
        request: HTTPCollectionRequest,
        resolvedURL: String,
        resolvedHeaders: [HTTPHeaderPair],
        resolvedBody: String,
        redactSecrets: Bool = true,
        secretValues: [String] = []
    ) -> String {
        let sortedSecrets = redactSecrets ? normalizedSecretLiterals(secretValues) : []
        let safeURL = redactSecrets
            ? scrubSecretLiterals(in: redactSensitiveQueryParams(in: resolvedURL), sortedSecrets: sortedSecrets)
            : resolvedURL
        let safeBody = redactSecrets
            ? scrubSecretLiterals(in: resolvedBody, sortedSecrets: sortedSecrets)
            : resolvedBody

        if request.kind == .websocket {
            var lines: [String] = [
                "const socket = new WebSocket(\"\(escapeDoubleQuotedLiteral(safeURL))\");",
                "socket.addEventListener(\"open\", () => {"
            ]
            if !safeBody.isEmpty {
                lines.append("  socket.send(\"\(escapeDoubleQuotedLiteral(safeBody))\");")
            }
            lines.append("});")
            lines.append("socket.addEventListener(\"message\", (event) => console.log(event.data));")
            return lines.joined(separator: "\n")
        }

        let effectiveMethod = (request.kind == .graphql && request.method.uppercased() == "GRAPHQL")
            ? "POST"
            : request.method.uppercased()

        var optionLines: [String] = [
            "  method: \"\(escapeDoubleQuotedLiteral(effectiveMethod))\""
        ]

        if !resolvedHeaders.isEmpty {
            var headerLines: [String] = ["  headers: {"]
            for (idx, header) in resolvedHeaders.enumerated() {
                let value = redactSecrets
                    ? scrubSecretLiterals(in: redactedHeaderValue(key: header.key, value: header.value), sortedSecrets: sortedSecrets)
                    : header.value
                let comma = idx + 1 < resolvedHeaders.count ? "," : ""
                headerLines.append("    \"\(escapeDoubleQuotedLiteral(header.key))\": \"\(escapeDoubleQuotedLiteral(value))\"\(comma)")
            }
            headerLines.append("  }")
            optionLines.append(headerLines.joined(separator: "\n"))
        }

        if !safeBody.isEmpty {
            optionLines.append("  body: \"\(escapeDoubleQuotedLiteral(safeBody))\"")
        }

        let lines: [String] = [
            "const response = await fetch(\"\(escapeDoubleQuotedLiteral(safeURL))\", {",
            optionLines.joined(separator: ",\n"),
            "});",
            "const text = await response.text();",
            "console.log(response.status, text);"
        ]
        return lines.joined(separator: "\n")
    }

    /// Exports a request as a Swift `URLSession` async/await snippet.
    public static func exportSwiftURLSession(
        request: HTTPCollectionRequest,
        resolvedURL: String,
        resolvedHeaders: [HTTPHeaderPair],
        resolvedBody: String,
        redactSecrets: Bool = true,
        secretValues: [String] = []
    ) -> String {
        let sortedSecrets = redactSecrets ? normalizedSecretLiterals(secretValues) : []
        let safeURL = redactSecrets
            ? scrubSecretLiterals(in: redactSensitiveQueryParams(in: resolvedURL), sortedSecrets: sortedSecrets)
            : resolvedURL
        let safeBody = redactSecrets
            ? scrubSecretLiterals(in: resolvedBody, sortedSecrets: sortedSecrets)
            : resolvedBody

        var lines: [String] = [
            "import Foundation",
            "",
            "guard let url = URL(string: \"\(escapeDoubleQuotedLiteral(safeURL))\") else { fatalError(\"Invalid URL\") }",
            "var request = URLRequest(url: url)"
        ]

        if request.kind == .websocket {
            for header in resolvedHeaders {
                let value = redactSecrets
                    ? scrubSecretLiterals(in: redactedHeaderValue(key: header.key, value: header.value), sortedSecrets: sortedSecrets)
                    : header.value
                lines.append("request.setValue(\"\(escapeDoubleQuotedLiteral(value))\", forHTTPHeaderField: \"\(escapeDoubleQuotedLiteral(header.key))\")")
            }
            lines.append("let task = URLSession.shared.webSocketTask(with: request)")
            lines.append("task.resume()")
            if !safeBody.isEmpty {
                lines.append("try await task.send(.string(\"\(escapeDoubleQuotedLiteral(safeBody))\"))")
            }
            lines.append("let message = try await task.receive()")
            lines.append("print(message)")
            return lines.joined(separator: "\n")
        }

        let effectiveMethod = (request.kind == .graphql && request.method.uppercased() == "GRAPHQL")
            ? "POST"
            : request.method.uppercased()

        lines.append("request.httpMethod = \"\(escapeDoubleQuotedLiteral(effectiveMethod))\"")
        for header in resolvedHeaders {
            let value = redactSecrets
                ? scrubSecretLiterals(in: redactedHeaderValue(key: header.key, value: header.value), sortedSecrets: sortedSecrets)
                : header.value
            lines.append("request.setValue(\"\(escapeDoubleQuotedLiteral(value))\", forHTTPHeaderField: \"\(escapeDoubleQuotedLiteral(header.key))\")")
        }
        if !safeBody.isEmpty {
            lines.append("request.httpBody = Data(\"\(escapeDoubleQuotedLiteral(safeBody))\".utf8)")
        }
        lines.append("let (data, response) = try await URLSession.shared.data(for: request)")
        lines.append("print((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))")
        return lines.joined(separator: "\n")
    }

    // MARK: - Private Helpers

    private static func isSeparatorLine(_ trimmed: String) -> Bool {
        guard trimmed.hasPrefix("###") else { return false }
        let rest = trimmed.dropFirst(3)
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }

    private static func extractSeparatorName(_ trimmed: String) -> String {
        String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
    }

    private static func extractDirectiveName(_ trimmedComment: String) -> String? {
        let stripped: Substring
        if trimmedComment.hasPrefix("//") {
            stripped = trimmedComment.dropFirst(2)
        } else if trimmedComment.hasPrefix("#") {
            stripped = trimmedComment.dropFirst(1)
        } else {
            return nil
        }
        let body = stripped.trimmingCharacters(in: .whitespaces)
        guard body.lowercased().hasPrefix("@name") else { return nil }
        let afterKeyword = body.dropFirst(5)
        guard let first = afterKeyword.first, first == " " || first == "\t" || first == "=" else {
            return nil
        }
        let candidate = afterKeyword
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
            .trimmingCharacters(in: .whitespaces)
        return candidate.isEmpty ? nil : candidate
    }

    private static func parseVariableDeclaration(_ trimmed: String) -> (name: String, value: String)? {
        guard trimmed.hasPrefix("@") else { return nil }
        let withoutAt = trimmed.dropFirst()
        guard let equalsIndex = withoutAt.firstIndex(of: "=") else { return nil }
        let name = String(withoutAt[..<equalsIndex]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains(" "), !name.contains("\t") else { return nil }
        let value = String(withoutAt[withoutAt.index(after: equalsIndex)...]).trimmingCharacters(in: .whitespaces)
        return (name: name, value: value)
    }

    private static func parseRequestLine(_ trimmed: String) -> (method: String, rawURL: String)? {
        let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard !tokens.isEmpty else { return nil }

        let firstUpper = tokens[0].uppercased()
        if supportedMethods.contains(firstUpper), tokens.count >= 2 {
            let urlParts: [String]
            if tokens.count >= 3, isHTTPVersionToken(tokens[tokens.count - 1]) {
                urlParts = Array(tokens[1..<(tokens.count - 1)])
            } else {
                urlParts = Array(tokens[1...])
            }
            let rawURL = urlParts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !rawURL.isEmpty else { return nil }
            return (method: firstUpper, rawURL: rawURL)
        }

        let firstLower = tokens[0].lowercased()
        if firstLower.hasPrefix("ws://") || firstLower.hasPrefix("wss://") {
            return (method: "WS", rawURL: tokens[0])
        }
        if firstLower.hasPrefix("http://") || firstLower.hasPrefix("https://") {
            return (method: "GET", rawURL: tokens[0])
        }

        return nil
    }

    private static func isHTTPVersionToken(_ token: String) -> Bool {
        let upper = token.uppercased()
        guard upper.hasPrefix("HTTP/") else { return false }
        let version = upper.dropFirst(5)
        return !version.isEmpty && version.unicodeScalars.allSatisfy { ($0.value >= 48 && $0.value <= 57) || $0.value == 46 }
    }

    private static func parseHeaderLine(_ rawLine: String) -> HTTPHeaderPair? {
        guard let colonIndex = rawLine.firstIndex(of: ":") else { return nil }
        let key = String(rawLine[..<colonIndex]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !key.contains(" "), !key.contains("\t") else { return nil }
        let value = String(rawLine[rawLine.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
        return HTTPHeaderPair(key: key, value: value)
    }

    private static func detectKind(
        method: String,
        rawURL: String,
        headers: [HTTPHeaderPair],
        variables: [String: String]
    ) -> HTTPRequestKind {
        let lowerRaw = rawURL.lowercased()
        if method == "WS" || lowerRaw.hasPrefix("ws://") || lowerRaw.hasPrefix("wss://") {
            return .websocket
        }
        let previewURL = interpolate(rawURL, fileVariables: variables, secretResolver: { _ in nil }).resolved.lowercased()
        if previewURL.hasPrefix("ws://") || previewURL.hasPrefix("wss://") {
            return .websocket
        }
        if method == "GRAPHQL" {
            return .graphql
        }
        if headers.contains(where: {
            $0.key.lowercased() == "x-request-type" && $0.value.lowercased() == "graphql"
        }) {
            return .graphql
        }
        return .rest
    }

    private static func interpolateRecursive(
        _ template: String,
        fileVariables: [String: String],
        secretResolver: (String) -> String?,
        visitedVars: inout Set<String>,
        depth: Int,
        missingKeys: inout [String],
        seenMissing: inout Set<String>
    ) -> String {
        guard depth < 8, template.contains("{{") else {
            return template
        }

        var output = ""
        output.reserveCapacity(template.count)
        var cursor = template.startIndex

        while cursor < template.endIndex {
            guard let openRange = template.range(of: "{{", range: cursor..<template.endIndex) else {
                output += template[cursor...]
                break
            }

            output += template[cursor..<openRange.lowerBound]
            let tokenStart = openRange.upperBound

            guard let closeRange = template.range(of: "}}", range: tokenStart..<template.endIndex) else {
                output += template[openRange.lowerBound...]
                break
            }

            let rawToken = String(template[tokenStart..<closeRange.lowerBound])
            if rawToken.contains("\n") || rawToken.contains("{{") {
                output += "{{"
                cursor = tokenStart
                continue
            }

            let trimmedToken = rawToken.trimmingCharacters(in: .whitespaces)
            let originalPlaceholder = String(template[openRange.lowerBound..<closeRange.upperBound])

            if let secretKey = extractSecretKey(from: trimmedToken) {
                if !secretKey.isEmpty, let secretValue = secretResolver(secretKey) {
                    output += secretValue
                } else {
                    output += originalPlaceholder
                    if !secretKey.isEmpty, seenMissing.insert(secretKey).inserted {
                        missingKeys.append(secretKey)
                    }
                }
            } else if !trimmedToken.isEmpty {
                if let fileValue = fileVariables[trimmedToken] {
                    if visitedVars.contains(trimmedToken) {
                        output += originalPlaceholder
                    } else {
                        visitedVars.insert(trimmedToken)
                        let resolvedVar = interpolateRecursive(
                            fileValue,
                            fileVariables: fileVariables,
                            secretResolver: secretResolver,
                            visitedVars: &visitedVars,
                            depth: depth + 1,
                            missingKeys: &missingKeys,
                            seenMissing: &seenMissing
                        )
                        visitedVars.remove(trimmedToken)
                        output += resolvedVar
                    }
                } else if let secretFallback = secretResolver(trimmedToken) {
                    output += secretFallback
                } else {
                    output += originalPlaceholder
                    if seenMissing.insert(trimmedToken).inserted {
                        missingKeys.append(trimmedToken)
                    }
                }
            } else {
                output += originalPlaceholder
            }

            cursor = closeRange.upperBound
        }

        return output
    }

    private static func extractSecretKey(from trimmedToken: String) -> String? {
        let lower = trimmedToken.lowercased()
        guard lower.hasPrefix("secret:") else { return nil }
        let keyPart = trimmedToken.dropFirst(7).trimmingCharacters(in: .whitespaces)
        return keyPart
    }

    private static let sensitiveQueryParamNames: Set<String> = [
        "api_key",
        "apikey",
        "token",
        "access_token",
        "secret",
        "key",
        "password",
        "passwd",
        "auth",
        "sig",
        "signature",
        "session",
        "session_id"
    ]

    private static func isSensitiveHeader(_ headerName: String) -> Bool {
        let lower = headerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "authorization"
            || lower == "proxy-authorization"
            || lower == "cookie"
            || lower == "set-cookie" {
            return true
        }
        return lower.contains("authorization")
            || lower.contains("api-key")
            || lower.contains("apikey")
            || lower.contains("api_key")
            || lower.contains("token")
            || lower.contains("secret")
            || lower.contains("x-auth")
            || lower.contains("password")
            || lower.contains("passwd")
            || lower.contains("session")
    }

    private static func isSensitiveQueryParam(_ rawName: String) -> Bool {
        let decoded = rawName.removingPercentEncoding ?? rawName
        let lower = decoded.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if sensitiveQueryParamNames.contains(lower) {
            return true
        }
        let underscored = lower.replacingOccurrences(of: "-", with: "_")
        return sensitiveQueryParamNames.contains(underscored)
    }

    private static func redactSensitiveQueryParams(in rawURL: String) -> String {
        guard let qIndex = rawURL.firstIndex(of: "?") else {
            return rawURL
        }
        let beforeQuery = rawURL[..<qIndex]
        let afterQStart = rawURL.index(after: qIndex)
        let querySlice: Substring
        let fragmentSuffix: Substring
        if let hashIndex = rawURL[afterQStart...].firstIndex(of: "#") {
            querySlice = rawURL[afterQStart..<hashIndex]
            fragmentSuffix = rawURL[hashIndex...]
        } else {
            querySlice = rawURL[afterQStart...]
            fragmentSuffix = ""
        }
        guard !querySlice.isEmpty else {
            return rawURL
        }

        let pairs = querySlice.split(separator: "&", omittingEmptySubsequences: false)
        var rewritten: [String] = []
        rewritten.reserveCapacity(pairs.count)

        for pair in pairs {
            if let eqIndex = pair.firstIndex(of: "=") {
                let keyPart = String(pair[..<eqIndex])
                if isSensitiveQueryParam(keyPart) {
                    rewritten.append("\(keyPart)=<REDACTED>")
                } else {
                    rewritten.append(String(pair))
                }
            } else {
                rewritten.append(String(pair))
            }
        }

        return "\(beforeQuery)?\(rewritten.joined(separator: "&"))\(fragmentSuffix)"
    }

    private static func normalizedSecretLiterals(_ secretValues: [String]) -> [String] {
        var unique: Set<String> = []
        var result: [String] = []
        for value in secretValues {
            guard value.count >= 4, value != "<REDACTED>" else { continue }
            if unique.insert(value).inserted {
                result.append(value)
            }
        }
        return result.sorted { $0.count > $1.count }
    }

    private static func scrubSecretLiterals(in text: String, sortedSecrets: [String]) -> String {
        guard !text.isEmpty, !sortedSecrets.isEmpty else { return text }
        var output = text
        for secret in sortedSecrets {
            if output.contains(secret) {
                output = output.replacingOccurrences(of: secret, with: "<REDACTED>")
            }
        }
        return output
    }

    private static func redactedHeaderValue(key: String, value: String) -> String {
        guard isSensitiveHeader(key) else { return value }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("bearer ") {
            return "Bearer <REDACTED>"
        }
        if lower.hasPrefix("basic ") {
            return "Basic <REDACTED>"
        }
        return "<REDACTED>"
    }

    private static func posixSingleQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func escapeDoubleQuotedLiteral(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}
