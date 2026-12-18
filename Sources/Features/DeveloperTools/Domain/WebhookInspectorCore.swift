import Foundation

public struct CapturedWebhookRequest: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let method: String
    public let path: String
    public let query: String
    public let remoteHost: String
    public let headers: [String: String]
    public let bodyPreview: String
    public let bodyByteCount: Int
    public let timestamp: Date

    public init(
        id: String = String(UUID().uuidString.prefix(8)).lowercased(),
        method: String,
        path: String,
        query: String,
        remoteHost: String,
        headers: [String: String],
        bodyPreview: String,
        bodyByteCount: Int,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.method = method
        self.path = path
        self.query = query
        self.remoteHost = remoteHost
        self.headers = headers
        self.bodyPreview = bodyPreview
        self.bodyByteCount = bodyByteCount
        self.timestamp = timestamp
    }
}

/// Pure-Swift HTTP request parser & thread-safe bounded store for the Built-in Webhook Inspector (`/__webhook/*`).
public enum WebhookInspectorParser {
    public static func isWebhookPath(_ pathOnly: String) -> Bool {
        pathOnly == "/__webhook" || pathOnly.hasPrefix("/__webhook/")
    }

    public static let maxContentLengthBytes: Int = 64 * 1024 * 1024

    public static func extractContentLength(from headerText: String) -> Int {
        for line in headerText.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "content-length" {
                let raw = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard !raw.isEmpty,
                      raw.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else {
                    return 0
                }
                let trimmedDigits = raw.drop(while: { $0 == "0" })
                if trimmedDigits.isEmpty {
                    return 0
                }
                guard trimmedDigits.count <= 9, let parsed = Int(trimmedDigits) else {
                    return maxContentLengthBytes
                }
                return min(parsed, maxContentLengthBytes)
            }
        }
        return 0
    }

    public static func parse(rawData: Data, remoteHost: String, maxBodyPreviewBytes: Int = 16_384) -> CapturedWebhookRequest? {
        let separator = Data("\r\n\r\n".utf8)
        let headerData: Data
        let bodyData: Data
        if let range = rawData.range(of: separator) {
            headerData = rawData[..<range.lowerBound]
            bodyData = rawData[range.upperBound...]
        } else {
            headerData = rawData
            bodyData = Data()
        }

        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        let tokens = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 2 else { return nil }

        let rawMethod = String(tokens[0]).uppercased()
        let isValidMethod = !rawMethod.isEmpty
            && rawMethod.count <= 16
            && rawMethod.unicodeScalars.allSatisfy { scalar in
                let v = scalar.value
                return (v >= 65 && v <= 90)
                    || (v >= 48 && v <= 57)
                    || v == 95
                    || v == 45
            }
        let method = isValidMethod ? rawMethod : "UNKNOWN"
        let rawTarget = String(tokens[1])
        let comps = rawTarget.components(separatedBy: "?")
        let path = comps.first ?? "/"
        let query = comps.count > 1 ? comps.dropFirst().joined(separator: "?") : ""

        var headers: [String: String] = [:]
        for line in lines.dropFirst().prefix(40) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = line[..<colon].trimmingCharacters(in: .whitespaces)
            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !k.isEmpty {
                headers[k] = String(v.prefix(512))
            }
        }

        let previewSlice = bodyData.prefix(maxBodyPreviewBytes)
        let rawPreview: String
        if previewSlice.isEmpty {
            rawPreview = ""
        } else if let utf8 = String(data: previewSlice, encoding: .utf8) {
            // Pretty-print JSON payloads cleanly for mobile inspection
            if let obj = try? JSONSerialization.jsonObject(with: previewSlice),
               JSONSerialization.isValidJSONObject(obj),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let prettyStr = String(data: pretty, encoding: .utf8) {
                rawPreview = prettyStr
            } else {
                rawPreview = utf8
            }
        } else {
            rawPreview = "<Binary \(bodyData.count) bytes>"
        }

        return CapturedWebhookRequest(
            method: method,
            path: path,
            query: query,
            remoteHost: remoteHost.isEmpty ? "127.0.0.1" : remoteHost,
            headers: headers,
            bodyPreview: rawPreview,
            bodyByteCount: bodyData.count
        )
    }
}

public final class WebhookInspectorStore: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [CapturedWebhookRequest] = []
    private let maxItems: Int

    public init(maxItems: Int = 50) {
        self.maxItems = max(1, maxItems)
    }

    public func append(_ request: CapturedWebhookRequest) -> [CapturedWebhookRequest] {
        lock.lock()
        defer { lock.unlock() }
        items.insert(request, at: 0)
        if items.count > maxItems {
            items.removeLast(items.count - maxItems)
        }
        return items
    }

    public func all() -> [CapturedWebhookRequest] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        items.removeAll()
    }
}
