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
    private static func detectImageMIMEType(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "image/png"
        }
        if bytes.count >= 4, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return "image/gif"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "image/webp"
        }
        return "image/jpeg"
    }

    static func historyContainsUserImages(_ history: [AIChatTurn]) -> Bool {
        history.contains { turn in
            turn.role == .user && turn.attachments.contains(where: { !$0.jpegData.isEmpty })
        }
    }

    private static func mcpToolParametersObject(from schemaJSON: String) -> [String: Any] {
        let trimmed = schemaJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           let data = trimmed.data(using: .utf8),
           var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if obj["type"] == nil {
                obj["type"] = "object"
            }
            if obj["properties"] == nil && (obj["type"] as? String) == "object" {
                obj["properties"] = [String: Any]()
            }
            return obj
        }
        return ["type": "object", "properties": [String: Any]()]
    }

    private static func sanitizeGeminiSchema(_ schema: [String: Any]) -> [String: Any] {
        let unsupportedKeys: Set<String> = [
            "$schema", "$id", "$defs", "definitions", "$ref", "additionalProperties",
            "title", "default", "examples", "const", "oneOf", "anyOf", "allOf"
        ]
        var cleaned: [String: Any] = [:]
        for (key, value) in schema {
            if unsupportedKeys.contains(key) { continue }
            if key == "properties", let props = value as? [String: Any] {
                var sanitizedProps: [String: Any] = [:]
                for (propName, propVal) in props {
                    if let propDict = propVal as? [String: Any] {
                        sanitizedProps[propName] = sanitizeGeminiSchema(propDict)
                    }
                }
                cleaned[key] = sanitizedProps
            } else if key == "items", let itemDict = value as? [String: Any] {
                cleaned[key] = sanitizeGeminiSchema(itemDict)
            } else {
                cleaned[key] = value
            }
        }
        if cleaned["type"] == nil {
            cleaned["type"] = "object"
        }
        if cleaned["properties"] == nil && (cleaned["type"] as? String) == "object" {
            cleaned["properties"] = [String: Any]()
        }
        return cleaned
    }

    static func openAIChatMCPTools(for descriptors: [MCPToolDescriptor]) -> [[String: Any]] {
        descriptors.map { tool in
            let desc = tool.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                "type": "function",
                "function": [
                    "name": tool.qualifiedName,
                    "description": desc.isEmpty ? "MCP tool \(tool.name) from \(tool.serverName)" : desc,
                    "parameters": mcpToolParametersObject(from: tool.inputSchemaJSON)
                ]
            ]
        }
    }

    static func openAIResponsesMCPTools(for descriptors: [MCPToolDescriptor]) -> [[String: Any]] {
        descriptors.map { tool in
            let desc = tool.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                "type": "function",
                "name": tool.qualifiedName,
                "description": desc.isEmpty ? "MCP tool \(tool.name) from \(tool.serverName)" : desc,
                "parameters": mcpToolParametersObject(from: tool.inputSchemaJSON)
            ]
        }
    }

    static func anthropicMCPTools(for descriptors: [MCPToolDescriptor]) -> [[String: Any]] {
        descriptors.map { tool in
            let desc = tool.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                "name": tool.qualifiedName,
                "description": desc.isEmpty ? "MCP tool \(tool.name) from \(tool.serverName)" : desc,
                "input_schema": mcpToolParametersObject(from: tool.inputSchemaJSON)
            ]
        }
    }

    static func geminiMCPDeclarations(for descriptors: [MCPToolDescriptor]) -> [[String: Any]] {
        descriptors.map { tool in
            let desc = tool.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                "name": tool.qualifiedName,
                "description": desc.isEmpty ? "MCP tool \(tool.name) from \(tool.serverName)" : desc,
                "parameters": sanitizeGeminiSchema(mcpToolParametersObject(from: tool.inputSchemaJSON))
            ]
        }
    }

    private static func toStructuredProtocolTurns(_ history: [AIChatTurn]) -> [AgentStructuredProtocolTurn] {
        history.map { turn in
            let validImages: [AgentStructuredImagePayload] = turn.role == .user
                ? turn.attachments.filter { !$0.jpegData.isEmpty }.map { img in
                    AgentStructuredImagePayload(
                        mimeType: detectImageMIMEType(img.jpegData),
                        base64Data: img.base64JPEG
                    )
                }
                : []
            return AgentStructuredProtocolTurn(
                role: turn.role.rawValue,
                text: turn.text,
                images: validImages,
                toolCalls: turn.toolCalls,
                toolResults: turn.toolResults,
                reasoningBlocks: turn.reasoningBlocks
            )
        }
    }

    static func buildOpenAIMessages(system: String, history: [AIChatTurn], includeSystem: Bool) -> [[String: Any]] {
        AgentStructuredMessageSerializer.buildOpenAIChatMessages(
            system: system,
            turns: toStructuredProtocolTurns(history),
            includeSystem: includeSystem
        )
    }

    static func buildResponsesInput(history: [AIChatTurn]) -> [[String: Any]] {
        AgentStructuredMessageSerializer.buildOpenAIResponsesInput(
            turns: toStructuredProtocolTurns(history)
        )
    }

    static func buildAnthropicMessages(history: [AIChatTurn], enablePromptCaching: Bool = false) -> [[String: Any]] {
        AgentStructuredMessageSerializer.buildAnthropicMessages(
            turns: toStructuredProtocolTurns(history),
            enablePromptCaching: enablePromptCaching
        )
    }

    static func buildGeminiContents(history: [AIChatTurn]) -> [[String: Any]] {
        AgentStructuredMessageSerializer.buildGeminiContents(
            turns: toStructuredProtocolTurns(history)
        )
    }

    static func isReasoningModel(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let segments = lower.split(separator: "/").map(String.init)
        let lastSeg = segments.last ?? lower
        let vendorPrefix = segments.count > 1 ? segments.first : nil

        let isOpenAIReasoningPrefix = lastSeg.hasPrefix("o1") || lastSeg.hasPrefix("o3")
            || lastSeg.hasPrefix("o4") || lastSeg.hasPrefix("gpt-5") || lastSeg.hasPrefix("gpt-6")
        if isOpenAIReasoningPrefix && (vendorPrefix == nil || vendorPrefix == "openai") {
            return true
        }
        let isOpenAIModelPrefix = (vendorPrefix == "openai")
            || (vendorPrefix == nil && (lastSeg.hasPrefix("gpt-") || lastSeg.hasPrefix("o1") || lastSeg.hasPrefix("o3") || lastSeg.hasPrefix("o4")))
        if isOpenAIModelPrefix && (lastSeg.hasSuffix("-pro") || lastSeg.contains("-pro-")) {
            return true
        }
        return false
    }

    static func looksLikeReasoningCapableModel(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lastSeg = lower.split(separator: "/").last.map(String.init) ?? lower
        if lastSeg.hasPrefix("o1-mini") || lastSeg.hasPrefix("o1-preview") {
            return false
        }
        return lastSeg.hasPrefix("o1")
            || lastSeg.hasPrefix("o3")
            || lastSeg.hasPrefix("o4")
            || lastSeg.hasPrefix("gpt-5")
            || lastSeg.hasPrefix("gpt-6")
            || lastSeg.contains("deepseek-r1")
            || lastSeg.contains("deepseek-reasoner")
            || lastSeg.contains("reasoning")
    }

    static func shouldAttachOpenAIReasoningEffort(
        base: String,
        model: String,
        effort: AIReasoningEffort
    ) -> Bool {
        let isOpenAIHost = hostMatches(base, domain: "api.openai.com") || hostMatches(base, domain: "chatgpt.com")
        let isOpenRouterHost = hostMatches(base, domain: "openrouter.ai")
        let isCopilotHost = hostMatches(base, domain: "api.githubcopilot.com")
        guard isOpenAIHost || isOpenRouterHost || isCopilotHost else {
            return false
        }
        if isOpenRouterHost {
            return looksLikeReasoningCapableModel(model) || effort != .balanced
        }
        return looksLikeReasoningCapableModel(model)
    }

    private static func supportsAnthropicExtendedThinking(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("claude-3-7")
            || lower.contains("claude-3.7")
            || lower.contains("claude-4")
            || lower.contains("sonnet-4")
            || lower.contains("opus-4")
    }

    @discardableResult
    static func applyAnthropicReasoning(
        to payload: inout [String: Any],
        model: String,
        effectiveMaxTokens: Int,
        temperature: Double?,
        reasoningEffort: AIReasoningEffort,
        allowThinking: Bool
    ) -> Bool {
        let baseMax = max(1024, effectiveMaxTokens)
        let budget = reasoningEffort.anthropicBudgetTokens
        if allowThinking,
           reasoningEffort != .fast,
           supportsAnthropicExtendedThinking(model),
           budget >= 1024 {
            payload["max_tokens"] = max(baseMax, budget + 2048)
            payload["thinking"] = [
                "type": "enabled",
                "budget_tokens": budget
            ]
            // Anthropic forbids non-1.0 temperature when extended thinking is enabled.
            return true
        }
        payload["max_tokens"] = baseMax
        if let temperature {
            payload["temperature"] = min(1.0, temperature)
        }
        return false
    }

    private static func supportsGeminiThinkingConfig(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("image") || lower.contains("tts") || lower.contains("embedding") {
            return false
        }
        return lower.contains("gemini-2.5")
            || lower.contains("gemini-2-5")
            || lower.contains("gemini-3")
    }

    @discardableResult
    static func applyGeminiReasoning(
        to genConfig: inout [String: Any],
        model: String,
        reasoningEffort: AIReasoningEffort
    ) -> Bool {
        guard supportsGeminiThinkingConfig(model) else {
            return false
        }
        let rawBudget = reasoningEffort.geminiThinkingBudget
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Gemini 2.5 Pro requires thinking enabled (minimum budget 128); 0 is valid for Flash.
        let effectiveBudget = (rawBudget == 0 && lower.contains("2.5-pro")) ? 128 : rawBudget
        genConfig["thinkingConfig"] = ["thinkingBudget": effectiveBudget]
        return true
    }

    static func streamChatGPTLocalOAuth(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        extraHeaders: [String: String],
        allowReasoning: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        let endpointString = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "https://chatgpt.com/backend-api/codex/responses"
            : base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = AIURLBuilder.validatedHTTPURL(endpointString) else {
            throw AIProviderError.invalidURL(endpointString)
        }
        let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: Any] = [
            "model": model,
            "instructions": trimmedSystem.isEmpty ? "You are a helpful assistant." : trimmedSystem,
            "input": buildResponsesInput(history: history),
            "store": false,
            "stream": true
        ]
        if allowReasoning {
            payload["reasoning"] = [
                "effort": reasoningEffort.openAIValue,
                "summary": "auto"
            ]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        applyStandardHeaders(to: &req)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        var completedFallbackText = ""

        func extractResponsesOutputText(from dict: [String: Any]) -> String? {
            if let t = dict["output_text"] as? String, !t.isEmpty { return t }
            let target = (dict["response"] as? [String: Any]) ?? dict
            if let t = target["output_text"] as? String, !t.isEmpty { return t }
            if let output = target["output"] as? [[String: Any]] {
                var joined = ""
                for item in output {
                    if let contents = item["content"] as? [[String: Any]] {
                        for part in contents {
                            if let txt = part["text"] as? String { joined += txt }
                        }
                    }
                }
                if !joined.isEmpty { return joined }
            }
            return nil
        }

        do {
            let leftover = try await consumeSSE(req) { event in
                let eventType = (event["type"] as? String) ?? ""
                if eventType == "response.failed" || eventType == "error" {
                    let errObj = nonNullError(from: event)
                        ?? (event["response"] as? [String: Any]).flatMap { nonNullError(from: $0) }
                    let statusCode = errObj.flatMap { extractHTTPStatusCode(from: $0) }
                        ?? extractHTTPStatusCode(from: event)
                        ?? 0
                    throw AIProviderError.http(statusCode, errObj.map { messageText(from: $0) } ?? "ChatGPT Codex endpoint error")
                }
                if eventType == "response.output_text.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    produced = true
                    emit(delta)
                    return
                }
                if let choices = event["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any],
                   let content = delta["content"] as? String, !content.isEmpty {
                    produced = true
                    emit(content)
                    return
                }
                if (eventType == "response.completed" || eventType == "response.done" || eventType == "response.incomplete") && completedFallbackText.isEmpty {
                    completedFallbackText = extractResponsesOutputText(from: event) ?? ""
                }
            }

            if !produced {
                if !completedFallbackText.isEmpty {
                    produced = true
                    emit(completedFallbackText)
                } else if let obj = jsonObject(leftover), let extracted = extractResponsesOutputText(from: obj) {
                    produced = true
                    emit(extracted)
                }
            }
            if !produced {
                throw AIProviderError.emptyResponse
            }
        } catch let err as AIProviderError {
            if !produced, allowReasoning, case .http(let code, let detail) = err,
               (code == 400 || code == 422),
               detail.lowercased().contains("reasoning") {
                try await streamChatGPTLocalOAuth(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    extraHeaders: extraHeaders,
                    allowReasoning: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit
                )
                return
            }
            if case .http(let code, let detail) = err, code == 401 || code == 403 {
                throw AIProviderError.http(
                    code,
                    "\(detail) — Nếu tài khoản Business/Org yêu cầu SSO hoặc hạn chế endpoint trực tiếp, hãy bấm 'SSO / Đăng nhập lại' trong Cấu hình AI hoặc thử model khác."
                )
            }
            throw err
        }
    }
}
