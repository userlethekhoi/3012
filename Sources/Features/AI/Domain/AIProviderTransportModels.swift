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

// MARK: - Errors

public enum AIProviderError: LocalizedError {
    case invalidURL(String)
    case http(Int, String)
    case unavailable(String)
    case emptyResponse
    case invalidResponse

    public var statusCode: Int? {
        if case .http(let code, _) = self { return code }
        return nil
    }

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return localizedAIProviderTransportModels("Base URL không hợp lệ: \(raw)", "Invalid base URL: {0}", values: ["\(raw)"])
        case .http(let code, let message): return code > 0 ? "HTTP \(code): \(message)" : message
        case .unavailable(let reason): return reason
        case .emptyResponse: return localizedAIProviderTransportModels("Model không trả về nội dung.", "The model returned no content.")
        case .invalidResponse: return localizedAIProviderTransportModels("Phản hồi từ máy chủ AI không hợp lệ hoặc vượt giới hạn dung lượng.", "The AI server response is invalid or too large.")
        }
    }
}

public struct AIAttachmentImage: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let jpegData: Data
    public let width: Int
    public let height: Int

    public init(id: UUID = UUID(), jpegData: Data, width: Int, height: Int) {
        self.id = id
        self.jpegData = jpegData
        self.width = width
        self.height = height
    }

    public var base64JPEG: String {
        jpegData.base64EncodedString()
    }
}

public struct AIChatTurn: Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public let role: Role
    public let text: String
    public let attachments: [AIAttachmentImage]
    public let toolCalls: [AgentNativeToolCall]
    public let toolResults: [AgentToolResultPayload]
    public let reasoningBlocks: [AgentReasoningBlock]

    public init(
        role: Role,
        text: String,
        attachments: [AIAttachmentImage] = [],
        toolCalls: [AgentNativeToolCall] = [],
        toolResults: [AgentToolResultPayload] = [],
        reasoningBlocks: [AgentReasoningBlock] = []
    ) {
        self.role = role
        self.text = text
        self.attachments = attachments
        self.toolCalls = toolCalls
        self.toolResults = toolResults
        self.reasoningBlocks = reasoningBlocks
    }
}

// MARK: - URL Normalization (prevents duplicate /v1/v1 or endpoint suffix duplication)

public enum AIURLBuilder {
    static func isAllowedHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return false
        }
        return true
    }

    static func validatedHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              isAllowedHTTPURL(url) else {
            return nil
        }
        return url
    }

    static func normalize(_ raw: String) -> (url: String, isExactEndpoint: Bool) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isExact: Bool
        if s.hasSuffix("#") {
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            isExact = true
        } else {
            isExact = false
        }
        while s.hasSuffix("/") { s.removeLast() }
        let candidate = isExact ? s : collapseDuplicateV1(in: s)
        guard validatedHTTPURL(candidate) != nil else {
            return ("", isExact)
        }
        return (candidate, isExact)
    }

    static func collapseDuplicateV1(in raw: String) -> String {
        var result = raw
        while result.contains("/v1/v1") {
            result = result.replacingOccurrences(of: "/v1/v1", with: "/v1")
        }
        return result
    }

    public static func modelsURL(base raw: String) -> URL? {
        let (clean, _) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        let stripped: String
        if clean.hasSuffix("/chat/completions") {
            stripped = String(clean.dropLast("/chat/completions".count))
        } else if clean.hasSuffix("/responses") {
            stripped = String(clean.dropLast("/responses".count))
        } else if clean.hasSuffix("/messages") {
            stripped = String(clean.dropLast("/messages".count))
        } else if clean.hasSuffix("/models") {
            return validatedHTTPURL(clean)
        } else {
            stripped = clean
        }
        return validatedHTTPURL(collapseDuplicateV1(in: stripped + "/models"))
    }

    public static func chatCompletionsURL(base raw: String) -> URL? {
        let (clean, isExact) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        if isExact || clean.hasSuffix("/chat/completions") {
            return validatedHTTPURL(clean)
        }
        if clean.hasSuffix("/v1/chat") {
            return validatedHTTPURL(clean + "/completions")
        }
        return validatedHTTPURL(collapseDuplicateV1(in: clean + "/chat/completions"))
    }

    public static func responsesURL(base raw: String) -> URL? {
        let (clean, isExact) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        if isExact || clean.hasSuffix("/responses") {
            return validatedHTTPURL(clean)
        }
        if clean.hasSuffix("/chat/completions") {
            let root = String(clean.dropLast("/chat/completions".count))
            return validatedHTTPURL(collapseDuplicateV1(in: root + "/responses"))
        }
        return validatedHTTPURL(collapseDuplicateV1(in: clean + "/responses"))
    }

    public static func anthropicMessagesURL(base raw: String) -> URL? {
        let (clean, isExact) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        if isExact || clean.hasSuffix("/messages") {
            return validatedHTTPURL(clean)
        }
        return validatedHTTPURL(collapseDuplicateV1(in: clean + "/messages"))
    }

    public static func geminiStreamURL(base raw: String, model: String) -> URL? {
        let (clean, isExact) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        if isExact || clean.contains(":streamGenerateContent") {
            return validatedHTTPURL(clean)
        }
        let modelPath = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        let encodedModelPath = modelPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? modelPath
        return validatedHTTPURL("\(clean)/models/\(encodedModelPath):streamGenerateContent?alt=sse")
    }
}

// MARK: - Live Custom POST Inspection Result

public struct AICustomPostInspectionResult: Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let endpointURL: String
    public let httpMethod: String
    public let statusCode: Int?
    public let durationSeconds: Double
    public let responseByteCount: Int
    public let renderedRequestText: String
    public let rawResponseText: String
    public let extractedAssistantText: String
    public let errorMessage: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        endpointURL: String,
        httpMethod: String = "POST",
        statusCode: Int?,
        durationSeconds: Double,
        responseByteCount: Int,
        renderedRequestText: String,
        rawResponseText: String,
        extractedAssistantText: String,
        errorMessage: String?
    ) {
        self.id = id
        self.timestamp = timestamp
        self.endpointURL = endpointURL
        self.httpMethod = httpMethod
        self.statusCode = statusCode
        self.durationSeconds = durationSeconds
        self.responseByteCount = responseByteCount
        self.renderedRequestText = renderedRequestText
        self.rawResponseText = rawResponseText
        self.extractedAssistantText = extractedAssistantText
        self.errorMessage = errorMessage
    }

    public var formattedDuration: String {
        String(format: "%.2fs", durationSeconds)
    }

    public var formattedBytes: String {
        if responseByteCount < 1024 {
            return "\(responseByteCount) B"
        }
        return String(format: "%.1fkb", Double(responseByteCount) / 1024.0)
    }
}

// MARK: - Hardened Redirect Guard Delegate

// The standalone core test target compiles this file without the app's UI catalog.
private func localizedAIProviderTransportModels(_ vi: String, _ en: String, values: [String] = []) -> String {
    #if os(iOS)
    return L10n.tr(vi, en, values: values)
    #else
    return vi
    #endif
}
