import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

extension AIProviderClient {
    // MARK: Networking Helpers

    static func validateRequestHostPreflight(_ request: URLRequest) async throws {
        guard let host = request.url?.host, !host.isEmpty else { return }
        let isMetadata = await Task.detached(priority: .userInitiated) {
            AIProviderRedirectGuardDelegate.isCloudMetadataHost(host)
        }.value
        try Task.checkCancellation()
        if isMetadata {
            throw AIProviderError.unavailable("Blocked connection to disallowed cloud metadata host.")
        }
        if !AIProviderRedirectGuardDelegate.isNonPublicOrLocalHostLiteral(host) {
            let safe = await Task.detached(priority: .userInitiated) {
                AIProviderRedirectGuardDelegate.isSafePublicHost(host)
            }.value
            try Task.checkCancellation()
            guard safe else {
                throw AIProviderError.unavailable("Blocked connection to disallowed or non-public host.")
            }
        }
    }

    /// Reads a Server-Sent-Events stream line by line in realtime using strict LF splitting
    /// (preserving multi-byte UTF-8 sequences that contain 0x85). Returns any non-SSE body text.
    static func consumeSSE(
        _ request: URLRequest,
        onEvent: ([String: Any]) throws -> Void
    ) async throws -> String {
        try await validateRequestHostPreflight(request)
        let (bytes, response) = try await streamingSession.bytes(for: request)
        let task = bytes.task
        redirectGuardDelegate.registerTask(task)
        defer { redirectGuardDelegate.clearTaskState(for: task) }

        if let http = response as? HTTPURLResponse {
            if !(200..<300).contains(http.statusCode) {
                var body = Data()
                for try await byte in bytes {
                    try Task.checkCancellation()
                    body.append(byte)
                    if body.count > 32_000 {
                        task.cancel()
                        break
                    }
                }
                try Task.checkCancellation()
                let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
                try Task.checkCancellation()
                if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
                    throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
                }
                if let qKey = Self.currentQuotaAccountKey {
                    AIQuotaTrackerService.ingestHTTPResponseHeaders(http.allHeaderFields, accountKey: qKey)
                }
                ingestCloudGatewayResponseIfNeeded(http: http, request: request, checkUnauthorized: true)
                throw AIProviderError.http(http.statusCode, extractErrorMessage(body))
            }
            if let qKey = Self.currentQuotaAccountKey {
                AIQuotaTrackerService.ingestHTTPResponseHeaders(http.allHeaderFields, accountKey: qKey)
            }
            ingestCloudGatewayResponseIfNeeded(http: http, request: request, checkUnauthorized: false)
        }

        let maxSSELineBytes = 4 * 1024 * 1024
        let maxSSEEventBytes = 4 * 1024 * 1024
        let maxSSELeftoverBytes = 1 * 1024 * 1024
        var lineBytes: [UInt8] = []
        var eventDataLines: [String] = []
        var eventDataBytes = 0
        var leftoverBytes: [UInt8] = []
        var firstNDJSONLineBytes: [UInt8] = []
        var ndjsonLineCount = 0

        func emitParsedSSEEvent(_ event: [String: Any]) throws {
            if let err = nonNullError(from: event) {
                throw AIProviderError.http(
                    extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: event) ?? 0,
                    messageText(from: err)
                )
            }
            try onEvent(event)
        }

        func flushSSEEvent() throws -> Bool {
            guard !eventDataLines.isEmpty else { return false }
            let payload = eventDataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            eventDataLines.removeAll(keepingCapacity: true)
            eventDataBytes = 0
            if payload.isEmpty { return false }
            if payload == "[DONE]" { return true }
            guard let event = jsonObject(payload) else { return false }
            try emitParsedSSEEvent(event)
            return false
        }

        func processLineBytes(_ rawLineBytes: [UInt8]) throws -> Bool {
            var slice = rawLineBytes
            if slice.last == 0x0D {
                slice.removeLast()
            }
            let rawLine = String(decoding: slice, as: UTF8.self)
            if rawLine.isEmpty {
                return try flushSSEEvent()
            }
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(":") {
                return false
            }
            if trimmed.hasPrefix("data:") {
                var value = String(trimmed.dropFirst(5))
                if value.hasPrefix(" ") { value.removeFirst() }
                if value.trimmingCharacters(in: .whitespaces) == "[DONE]" {
                    _ = try flushSSEEvent()
                    return true
                }
                if !eventDataLines.isEmpty,
                   eventDataLines.count <= 8,
                   eventDataBytes <= 256 * 1024,
                   let firstLine = eventDataLines.first?.trimmingCharacters(in: .whitespaces),
                   let lastLine = eventDataLines.last?.trimmingCharacters(in: .whitespaces),
                   firstLine.hasPrefix("{"),
                   lastLine.hasSuffix("}"),
                   let parsedEvent = jsonObject(eventDataLines.joined(separator: "\n")) {
                    eventDataLines.removeAll(keepingCapacity: true)
                    eventDataBytes = 0
                    try emitParsedSSEEvent(parsedEvent)
                }
                let additionBytes = value.utf8.count + (eventDataLines.isEmpty ? 0 : 1)
                if eventDataBytes + additionBytes > maxSSEEventBytes {
                    throw AIProviderError.invalidResponse
                }
                eventDataLines.append(value)
                eventDataBytes += additionBytes
            } else if trimmed.hasPrefix("event:") || trimmed.hasPrefix("id:") || trimmed.hasPrefix("retry:") {
                // SSE control fields
            } else if eventDataLines.isEmpty && leftoverBytes.isEmpty,
                      trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
                      let obj = jsonObject(trimmed) {
                if let err = nonNullError(from: obj) {
                    throw AIProviderError.http(
                        extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: obj) ?? 0,
                        messageText(from: err)
                    )
                }
                ndjsonLineCount += 1
                if ndjsonLineCount == 1 {
                    firstNDJSONLineBytes = slice
                } else if ndjsonLineCount == 2 {
                    firstNDJSONLineBytes.removeAll(keepingCapacity: false)
                }
                try onEvent(obj)
            } else {
                if leftoverBytes.count + slice.count + 1 > maxSSELeftoverBytes {
                    throw AIProviderError.invalidResponse
                }
                leftoverBytes.append(contentsOf: slice)
                leftoverBytes.append(0x0A)
            }
            return false
        }

        var pendingCR = false
        for try await byte in bytes {
            try Task.checkCancellation()
            if pendingCR {
                pendingCR = false
                if byte == 0x0A { continue }
            }
            if byte == 0x0A || byte == 0x0D {
                if byte == 0x0D { pendingCR = true }
                if try processLineBytes(lineBytes) {
                    lineBytes.removeAll(keepingCapacity: true)
                    task.cancel()
                    break
                }
                lineBytes.removeAll(keepingCapacity: true)
            } else {
                if lineBytes.count >= maxSSELineBytes {
                    task.cancel()
                    throw AIProviderError.invalidResponse
                }
                lineBytes.append(byte)
            }
        }
        try Task.checkCancellation()
        let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
        try Task.checkCancellation()
        if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
            throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
        }
        if !lineBytes.isEmpty {
            _ = try processLineBytes(lineBytes)
        }
        _ = try flushSSEEvent()

        let effectiveLeftoverBytes = (leftoverBytes.isEmpty && ndjsonLineCount == 1)
            ? firstNDJSONLineBytes
            : leftoverBytes
        let leftover = String(decoding: effectiveLeftoverBytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let obj = jsonObject(leftover), let err = nonNullError(from: obj) {
            throw AIProviderError.http(
                extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: obj) ?? 0,
                messageText(from: err)
            )
        }
        return leftover
    }

    private static func ingestCloudGatewayResponseIfNeeded(
        http: HTTPURLResponse,
        request: URLRequest,
        checkUnauthorized: Bool
    ) {
        CloudAccountService.ingestHTTPResponseHeaders(http.allHeaderFields, requestURL: request.url)
        guard checkUnauthorized,
              http.statusCode == 401,
              let reqURL = request.url,
              let authHeader = request.value(forHTTPHeaderField: "Authorization"),
              authHeader.hasPrefix("Bearer 3012_sess_") else {
            return
        }
        let configured = UserDefaults.standard.string(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
        guard CloudAccountCore.isMatchingCloudGatewayURL(reqURL, configuredBaseURL: configured) else {
            return
        }
        let failedToken = String(authHeader.dropFirst("Bearer ".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            CloudAccountService.shared.markSessionUnauthorized(ifMatchingToken: failedToken)
        }
    }

    static func readBoundedResponseData(
        from targetSession: URLSession,
        for request: URLRequest,
        maxBytes: Int
    ) async throws -> (Data, URLResponse) {
        try await validateRequestHostPreflight(request)
        let (bytes, response) = try await targetSession.bytes(for: request)
        let task = bytes.task
        redirectGuardDelegate.registerTask(task)
        defer { redirectGuardDelegate.clearTaskState(for: task) }

        var data = Data()
        if let http = response as? HTTPURLResponse {
            if !(200..<300).contains(http.statusCode) {
                for try await byte in bytes {
                    try Task.checkCancellation()
                    data.append(byte)
                    if data.count >= 32_000 {
                        task.cancel()
                        break
                    }
                }
                try Task.checkCancellation()
                let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
                try Task.checkCancellation()
                if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
                    throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
                }
                if let qKey = Self.currentQuotaAccountKey {
                    AIQuotaTrackerService.ingestHTTPResponseHeaders(http.allHeaderFields, accountKey: qKey)
                }
                ingestCloudGatewayResponseIfNeeded(http: http, request: request, checkUnauthorized: true)
                throw AIProviderError.http(http.statusCode, extractErrorMessage(data))
            }
            if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
                task.cancel()
                throw AIProviderError.invalidResponse
            }
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count >= maxBytes {
                task.cancel()
                throw AIProviderError.invalidResponse
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
        try Task.checkCancellation()
        if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
            throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
        }
        if let http = response as? HTTPURLResponse {
            if let qKey = Self.currentQuotaAccountKey {
                AIQuotaTrackerService.ingestHTTPResponseHeaders(http.allHeaderFields, accountKey: qKey)
            }
            ingestCloudGatewayResponseIfNeeded(http: http, request: request, checkUnauthorized: false)
        }
        return (data, response)
    }

    static func fetchJSON(_ request: URLRequest) async throws -> Any {
        let (data, _) = try await readBoundedResponseData(
            from: session,
            for: request,
            maxBytes: 4 * 1024 * 1024
        )
        return try JSONSerialization.jsonObject(with: data)
    }

    static func jsonObject(_ text: String) -> [String: Any]? {
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func jsonSerializedString(_ object: Any, fallback: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            return fallback
        }
        return str
    }

    static func jsonQuotedString(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes]),
           let arrStr = String(data: data, encoding: .utf8),
           arrStr.count >= 2 {
            return String(arrStr.dropFirst().dropLast())
        }
        return "\"\""
    }

    static func jsonEscapedInnerString(_ value: String) -> String {
        let quoted = jsonQuotedString(value)
        if quoted.count >= 2 && quoted.hasPrefix("\"") && quoted.hasSuffix("\"") {
            return String(quoted.dropFirst().dropLast())
        }
        return value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
    }

    static func maskSecretPreview(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.lowercased().hasPrefix("bearer ") {
            let token = String(trimmed.dropFirst(7))
            let tail = token.count > 4 ? String(token.suffix(4)) : ""
            return "Bearer ••••••••\(tail)"
        }
        let tail = trimmed.count > 4 ? String(trimmed.suffix(4)) : ""
        return "••••••••\(tail)"
    }

    static func trimIncompleteTrailingUTF8(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        let tail = Array(data.suffix(4))
        var idx = tail.count - 1
        if tail[idx] < 0x80 { return data }
        var contCount = 0
        while idx > 0 && (tail[idx] & 0xC0) == 0x80 && contCount < 3 {
            contCount += 1
            idx -= 1
        }
        let lead = tail[idx]
        let expectedLength: Int
        if (lead & 0xE0) == 0xC0 {
            expectedLength = 2
        } else if (lead & 0xF0) == 0xE0 {
            expectedLength = 3
        } else if (lead & 0xF8) == 0xF0 {
            expectedLength = 4
        } else {
            return data
        }
        let actualLength = tail.count - idx
        if actualLength < expectedLength {
            return data.dropLast(actualLength)
        }
        return data
    }

    static func nonNullError(from dict: [String: Any]) -> Any? {
        guard let raw = dict["error"] else { return nil }
        if raw is NSNull { return nil }
        if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            if !num.boolValue { return nil }
        }
        if let str = raw as? String, str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        return raw
    }

    static func extractHTTPStatusCode(from error: Any) -> Int? {
        func validStatus(_ value: Int?) -> Int? {
            guard let value, (100...599).contains(value) else { return nil }
            return value
        }
        func parseCode(_ raw: Any?) -> Int? {
            if let n = intValue(raw) {
                return validStatus(n)
            }
            if let s = raw as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if let n = Int(trimmed) {
                    return validStatus(n)
                }
                switch trimmed.lowercased() {
                case "rate_limit_exceeded", "rate_limit_error", "resource_exhausted", "too_many_requests":
                    return 429
                case "overloaded_error", "service_unavailable":
                    return 503
                case "invalid_api_key", "authentication_error", "unauthorized":
                    return 401
                case "permission_error", "forbidden":
                    return 403
                case "not_found_error", "model_not_found":
                    return 404
                default:
                    return nil
                }
            }
            return nil
        }
        guard let dict = error as? [String: Any] else { return nil }
        if let code = parseCode(dict["status_code"])
            ?? parseCode(dict["statusCode"])
            ?? parseCode(dict["http_status"])
            ?? parseCode(dict["code"])
            ?? parseCode(dict["status"]) {
            return code
        }
        if let nested = dict["error"] {
            return extractHTTPStatusCode(from: nested)
        }
        return nil
    }

    static func messageText(from error: Any) -> String {
        if let dict = error as? [String: Any] {
            if let msg = dict["message"] as? String { return msg }
            if let type = dict["type"] as? String { return type }
        }
        if let str = error as? String { return str }
        return String(describing: error)
    }

    static func extractErrorMessage(_ data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) {
            if let dict = json as? [String: Any] {
                if let err = nonNullError(from: dict) { return messageText(from: err) }
                if let msg = dict["message"] as? String { return msg }
                if let detail = dict["detail"] as? String { return detail }
            }
            if let arr = json as? [[String: Any]], let first = arr.first, let err = nonNullError(from: first) {
                return messageText(from: err)
            }
        }
        let safePrefix = trimIncompleteTrailingUTF8(data.prefix(400))
        let raw = String(decoding: safePrefix, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Máy chủ không trả về nội dung." : raw
    }

    static func intValue(_ any: Any?) -> Int? {
        guard let num = any as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        return num.intValue
    }

    static func unixDate(_ any: Any?) -> Date? {
        guard let num = any as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let value = num.doubleValue
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }

    static func isoDate(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        isoLock.lock()
        defer { isoLock.unlock() }
        if let d = isoFractionalFormatter.date(from: string) { return d }
        return isoStandardFormatter.date(from: string)
    }
}
