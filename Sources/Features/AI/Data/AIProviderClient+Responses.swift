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
    static func streamResponsesEvents(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String],
        isChatGPTLocal: Bool,
        allowReasoning: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        let url: URL
        if isChatGPTLocal {
            let endpointString = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "https://chatgpt.com/backend-api/codex/responses"
                : base.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = AIURLBuilder.validatedHTTPURL(endpointString) else {
                throw AIProviderError.invalidURL(endpointString)
            }
            url = parsed
        } else {
            guard let parsed = AIURLBuilder.responsesURL(base: base) else {
                throw AIProviderError.invalidURL(base)
            }
            url = parsed
        }

        let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: Any] = [
            "model": model,
            "input": buildResponsesInput(history: history),
            "stream": true
        ]
        var attachedReasoning = false
        if isChatGPTLocal {
            payload["instructions"] = trimmedSystem.isEmpty ? "You are a helpful assistant." : trimmedSystem
            payload["store"] = false
            if allowReasoning {
                payload["reasoning"] = [
                    "effort": reasoningEffort.openAIValue,
                    "summary": "auto"
                ]
                attachedReasoning = true
            }
        } else {
            if !trimmedSystem.isEmpty { payload["instructions"] = system }
            if let temperature, !isReasoningModel(model) { payload["temperature"] = temperature }
            if maxTokens > 0 { payload["max_output_tokens"] = maxTokens }
            if allowReasoning && looksLikeReasoningCapableModel(model) {
                payload["reasoning"] = [
                    "effort": reasoningEffort.openAIValue,
                    "summary": "auto"
                ]
                attachedReasoning = true
            }
        }
        if !tools.isEmpty || !mcpTools.isEmpty {
            var allTools = AgentToolSchemaBuilder.openAIResponsesTools(for: tools)
            allTools.append(contentsOf: openAIResponsesMCPTools(for: mcpTools))
            if !allTools.isEmpty {
                payload["tools"] = allTools
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if isChatGPTLocal {
            req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        }
        applyStandardHeaders(to: &req)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if !isChatGPTLocal && hostMatches(base, domain: "openrouter.ai") {
            req.setValue("https://github.com/userlethekhoi/3012", forHTTPHeaderField: "HTTP-Referer")
            req.setValue("3012 Mobile IDE", forHTTPHeaderField: "X-Title")
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        var completedFallbackText = ""
        var callsByItemID: [String: (callID: String, name: String, args: String)] = [:]
        var callOrder: [String] = []
        var itemIDByOutputIndex: [Int: String] = [:]
        var emittedItemIDs: Set<String> = []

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

        func emitCompletedFunctionCalls(from dict: [String: Any]) {
            let target = (dict["response"] as? [String: Any]) ?? dict
            guard let output = target["output"] as? [[String: Any]] else { return }
            for item in output where (item["type"] as? String) == "function_call" {
                let rawItemID = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let rawCallID = (item["call_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let itemID = rawItemID ?? rawCallID ?? UUID().uuidString
                let callID = rawCallID ?? itemID
                guard !emittedItemIDs.contains(itemID) && !emittedItemIDs.contains(callID) else { continue }
                guard let name = item["name"] as? String, !name.isEmpty else { continue }
                emittedItemIDs.insert(itemID)
                emittedItemIDs.insert(callID)
                let args = (item["arguments"] as? String) ?? "{}"
                produced = true
                emit(.toolCall(AgentNativeToolCall(id: callID, name: name, argumentsJSON: args.isEmpty ? "{}" : args)))
            }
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
                    throw AIProviderError.http(statusCode, errObj.map { messageText(from: $0) } ?? "Responses API error")
                }

                if eventType == "response.reasoning_summary_text.delta"
                    || eventType == "response.reasoning.delta"
                    || eventType == "response.reasoning_text.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    produced = true
                    emit(.thinking(delta))
                    return
                }

                if eventType == "response.output_text.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    produced = true
                    emitText(delta)
                    return
                }

                if eventType == "response.output_item.added",
                   let item = event["item"] as? [String: Any],
                   (item["type"] as? String) == "function_call" {
                    let outIdx = intValue(event["output_index"])
                    let itemID = (item["id"] as? String) ?? outIdx.map { "out_\($0)" } ?? UUID().uuidString
                    let callID = (item["call_id"] as? String) ?? itemID
                    let name = (item["name"] as? String) ?? ""
                    let args = (item["arguments"] as? String) ?? ""
                    if callsByItemID[itemID] == nil {
                        callOrder.append(itemID)
                    }
                    callsByItemID[itemID] = (callID: callID, name: name, args: args)
                    if let outIdx { itemIDByOutputIndex[outIdx] = itemID }
                    produced = true
                    return
                }

                if eventType == "response.function_call_arguments.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    let itemID = (event["item_id"] as? String)
                        ?? intValue(event["output_index"]).flatMap { itemIDByOutputIndex[$0] }
                        ?? callOrder.last
                    if let itemID, var existing = callsByItemID[itemID] {
                        existing.args += delta
                        callsByItemID[itemID] = existing
                    }
                    produced = true
                    return
                }

                if eventType == "response.function_call_arguments.done" {
                    let itemID = (event["item_id"] as? String)
                        ?? intValue(event["output_index"]).flatMap { itemIDByOutputIndex[$0] }
                        ?? callOrder.last
                    if let itemID, var existing = callsByItemID[itemID],
                       let fullArgs = event["arguments"] as? String, !fullArgs.isEmpty, existing.args.isEmpty {
                        existing.args = fullArgs
                        callsByItemID[itemID] = existing
                    }
                    return
                }

                if eventType == "response.output_item.done",
                   let item = event["item"] as? [String: Any],
                   (item["type"] as? String) == "function_call" {
                    let outIdx = intValue(event["output_index"])
                    let rawItemID = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let rawCallID = (item["call_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let itemID = rawItemID
                        ?? outIdx.flatMap { itemIDByOutputIndex[$0] }
                        ?? rawCallID
                        ?? UUID().uuidString
                    let accumulated = callsByItemID.removeValue(forKey: itemID)
                    let name = ((item["name"] as? String)?.isEmpty == false ? (item["name"] as? String) : nil) ?? accumulated?.name ?? ""
                    let callID = rawCallID ?? accumulated?.callID ?? itemID
                    let itemArgs = (item["arguments"] as? String) ?? ""
                    let finalArgs = !itemArgs.isEmpty ? itemArgs : (accumulated?.args ?? "{}")
                    if !name.isEmpty, !emittedItemIDs.contains(itemID) && !emittedItemIDs.contains(callID) {
                        emittedItemIDs.insert(itemID)
                        emittedItemIDs.insert(callID)
                        produced = true
                        emit(.toolCall(AgentNativeToolCall(id: callID, name: name, argumentsJSON: finalArgs.isEmpty ? "{}" : finalArgs)))
                    }
                    return
                }

                // Proxy compatibility for OpenAI Chat Completions deltas on /responses
                if let choices = event["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any] {
                    if let r = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !r.isEmpty {
                        produced = true
                        emit(.thinking(r))
                    }
                    if let content = delta["content"] as? String, !content.isEmpty {
                        produced = true
                        emitText(content)
                        return
                    }
                }

                if eventType == "response.completed" || eventType == "response.done" || eventType == "response.incomplete" {
                    let respObj = (event["response"] as? [String: Any]) ?? event
                    if let usage = respObj["usage"] as? [String: Any] {
                        let inTok = intValue(usage["input_tokens"]) ?? intValue(usage["prompt_tokens"]) ?? 0
                        let outTok = intValue(usage["output_tokens"]) ?? intValue(usage["completion_tokens"]) ?? 0
                        if inTok > 0 || outTok > 0 {
                            emit(.usage(inputTokens: inTok, outputTokens: outTok))
                        }
                    }
                    if completedFallbackText.isEmpty {
                        completedFallbackText = extractResponsesOutputText(from: event) ?? ""
                    }
                    emitCompletedFunctionCalls(from: event)
                }
            }

            // Flush any unfinished function_call builders
            for itemID in callOrder {
                guard let pending = callsByItemID.removeValue(forKey: itemID),
                      !pending.name.isEmpty else { continue }
                let callID = pending.callID.isEmpty ? itemID : pending.callID
                guard !emittedItemIDs.contains(itemID) && !emittedItemIDs.contains(callID) else { continue }
                emittedItemIDs.insert(itemID)
                emittedItemIDs.insert(callID)
                produced = true
                emit(.toolCall(AgentNativeToolCall(
                    id: callID,
                    name: pending.name,
                    argumentsJSON: pending.args.isEmpty ? "{}" : pending.args
                )))
            }

            if !produced {
                if !completedFallbackText.isEmpty {
                    produced = true
                    emitText(completedFallbackText)
                } else if let obj = jsonObject(leftover) {
                    let respObj = (obj["response"] as? [String: Any]) ?? obj
                    if let usage = respObj["usage"] as? [String: Any] {
                        let inTok = intValue(usage["input_tokens"]) ?? intValue(usage["prompt_tokens"]) ?? 0
                        let outTok = intValue(usage["output_tokens"]) ?? intValue(usage["completion_tokens"]) ?? 0
                        if inTok > 0 || outTok > 0 {
                            emit(.usage(inputTokens: inTok, outputTokens: outTok))
                        }
                    }
                    emitCompletedFunctionCalls(from: obj)
                    if let extracted = extractResponsesOutputText(from: obj) {
                        produced = true
                        emitText(extracted)
                    } else if let choices = obj["choices"] as? [[String: Any]],
                              let message = choices.first?["message"] as? [String: Any],
                              let content = message["content"] as? String, !content.isEmpty {
                        produced = true
                        emitText(content)
                    }
                }
            }

            if !produced {
                throw AIProviderError.emptyResponse
            }
        } catch let err as AIProviderError {
            if !produced, attachedReasoning, case .http(let code, let detail) = err,
               (code == 400 || code == 422),
               detail.lowercased().contains("reasoning") {
                try await streamResponsesEvents(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    tools: tools,
                    mcpTools: mcpTools,
                    extraHeaders: extraHeaders,
                    isChatGPTLocal: isChatGPTLocal,
                    allowReasoning: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit,
                    emitText: emitText
                )
                return
            }
            if isChatGPTLocal, case .http(let code, let detail) = err, code == 401 || code == 403 {
                throw AIProviderError.http(
                    code,
                    "\(detail) — Nếu tài khoản Business/Org yêu cầu SSO hoặc hạn chế endpoint trực tiếp, hãy bấm 'SSO / Đăng nhập lại' trong Cấu hình AI hoặc thử model khác."
                )
            }
            throw err
        }
    }

    static func streamAnthropicEvents(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String] = [:],
        enablePromptCaching: Bool = true,
        allowThinking: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.anthropicMessagesURL(base: base) else { throw AIProviderError.invalidURL(base) }
        let formattedMessages = buildAnthropicMessages(history: history, enablePromptCaching: enablePromptCaching)
        let lowerModel = model.lowercased()
        let isLegacyClaude3 = lowerModel.contains("claude-3-")
            && !lowerModel.contains("3-5")
            && !lowerModel.contains("3.5")
            && !lowerModel.contains("3-7")
            && !lowerModel.contains("3.7")
        let effectiveMax = isLegacyClaude3 ? min(maxTokens, 4096) : maxTokens
        let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)

        var payload: [String: Any] = [
            "model": model,
            "max_tokens": max(1024, effectiveMax),
            "messages": formattedMessages,
            "stream": true
        ]
        var betaFlags: [String] = []
        if enablePromptCaching {
            betaFlags.append("prompt-caching-2024-07-31")
        }
        if !trimmedSystem.isEmpty {
            if enablePromptCaching {
                payload["system"] = [
                    [
                        "type": "text",
                        "text": system,
                        "cache_control": ["type": "ephemeral"]
                    ]
                ]
            } else {
                payload["system"] = system
            }
        }
        if !tools.isEmpty || !mcpTools.isEmpty {
            var allTools = AgentToolSchemaBuilder.anthropicTools(for: tools)
            allTools.append(contentsOf: anthropicMCPTools(for: mcpTools))
            if !allTools.isEmpty {
                payload["tools"] = AgentStructuredMessageSerializer.applyAnthropicToolCacheBreakpoint(
                    allTools,
                    enabled: enablePromptCaching
                )
            }
        }
        let thinkingAttached = applyAnthropicReasoning(
            to: &payload,
            model: model,
            effectiveMaxTokens: effectiveMax,
            temperature: temperature,
            reasoningEffort: reasoningEffort,
            allowThinking: allowThinking
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyStandardHeaders(to: &req)
        if extraHeaders["X-Anthropic-Auth-Mode"] == "oauth" {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            betaFlags.append("oauth-2025-04-20")
        } else {
            req.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if !betaFlags.isEmpty {
            let deduped = mergeCommaSeparatedTokens(existing: "", incoming: betaFlags.joined(separator: ","))
            if !deduped.isEmpty {
                req.setValue(deduped, forHTTPHeaderField: "anthropic-beta")
            }
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        var inputTokens = 0
        var outputTokens = 0
        var toolBlocks: [Int: (id: String, name: String, args: String, hasInitialInputOnly: Bool)] = [:]

        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                let eventType = (event["type"] as? String) ?? ""
                switch eventType {
                case "message_start":
                    if let msg = event["message"] as? [String: Any],
                       let usage = msg["usage"] as? [String: Any] {
                        inputTokens = (intValue(usage["input_tokens"]) ?? 0)
                            + (intValue(usage["cache_read_input_tokens"]) ?? 0)
                            + (intValue(usage["cache_creation_input_tokens"]) ?? 0)
                    }
                case "message_delta":
                    if let usage = event["usage"] as? [String: Any],
                       let outTok = intValue(usage["output_tokens"]) {
                        outputTokens = outTok
                    }
                case "content_block_start":
                    let idx = intValue(event["index"]) ?? toolBlocks.count
                    if let block = event["content_block"] as? [String: Any],
                       (block["type"] as? String) == "tool_use" {
                        let tid = (block["id"] as? String) ?? UUID().uuidString
                        let name = (block["name"] as? String) ?? ""
                        var initialArgs = ""
                        var hasInitialInputOnly = false
                        if let inputDict = block["input"] as? [String: Any], !inputDict.isEmpty {
                            initialArgs = jsonSerializedString(inputDict, fallback: "")
                            hasInitialInputOnly = !initialArgs.isEmpty
                        }
                        toolBlocks[idx] = (id: tid, name: name, args: initialArgs, hasInitialInputOnly: hasInitialInputOnly)
                        produced = true
                    }
                case "content_block_delta":
                    let idx = intValue(event["index"]) ?? 0
                    guard let delta = event["delta"] as? [String: Any],
                          let deltaType = delta["type"] as? String else { return }
                    if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                        produced = true
                        emitText(text)
                    } else if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                        produced = true
                        emit(.thinking(thinking))
                    } else if deltaType == "signature_delta", let sig = delta["signature"] as? String, !sig.isEmpty {
                        produced = true
                        emit(.reasoningSignature(sig))
                    } else if deltaType == "input_json_delta", let partial = delta["partial_json"] as? String {
                        if var entry = toolBlocks[idx], !partial.isEmpty {
                            if entry.hasInitialInputOnly {
                                entry.args = partial
                                entry.hasInitialInputOnly = false
                            } else {
                                entry.args += partial
                            }
                            toolBlocks[idx] = entry
                        }
                    }
                case "content_block_stop":
                    let idx = intValue(event["index"]) ?? 0
                    if let entry = toolBlocks.removeValue(forKey: idx), !entry.name.isEmpty {
                        produced = true
                        emit(.toolCall(AgentNativeToolCall(
                            id: entry.id,
                            name: entry.name,
                            argumentsJSON: entry.args.isEmpty ? "{}" : entry.args
                        )))
                    }
                default:
                    break
                }
            }
        } catch let err as AIProviderError {
            if !produced, thinkingAttached, case .http(let code, let detail) = err,
               (code == 400 || code == 422) {
                let low = detail.lowercased()
                if low.contains("thinking") || low.contains("budget_tokens") {
                    try await streamAnthropicEvents(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        tools: tools,
                        mcpTools: mcpTools,
                        extraHeaders: extraHeaders,
                        enablePromptCaching: enablePromptCaching,
                        allowThinking: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
            }
            throw err
        }

        // Flush any unclosed tool blocks
        for (_, entry) in toolBlocks.sorted(by: { $0.key < $1.key }) where !entry.name.isEmpty {
            produced = true
            emit(.toolCall(AgentNativeToolCall(
                id: entry.id,
                name: entry.name,
                argumentsJSON: entry.args.isEmpty ? "{}" : entry.args
            )))
        }

        // Non-streaming JSON fallback
        if !produced, let obj = jsonObject(leftover) {
            if let usage = obj["usage"] as? [String: Any] {
                let baseIn = intValue(usage["input_tokens"])
                let cacheRead = intValue(usage["cache_read_input_tokens"])
                let cacheCreate = intValue(usage["cache_creation_input_tokens"])
                if baseIn != nil || cacheRead != nil || cacheCreate != nil {
                    inputTokens = (baseIn ?? 0) + (cacheRead ?? 0) + (cacheCreate ?? 0)
                }
                outputTokens = intValue(usage["output_tokens"]) ?? outputTokens
            }
            if let contentBlocks = obj["content"] as? [[String: Any]] {
                for block in contentBlocks {
                    let bType = (block["type"] as? String) ?? ""
                    if bType == "thinking", let th = block["thinking"] as? String, !th.isEmpty {
                        produced = true
                        emit(.thinking(th))
                    } else if bType == "text", let txt = block["text"] as? String, !txt.isEmpty {
                        produced = true
                        emitText(txt)
                    } else if bType == "tool_use", let name = block["name"] as? String, !name.isEmpty {
                        let tid = (block["id"] as? String) ?? UUID().uuidString
                        let argsJSON = (block["input"] as? [String: Any]).map { jsonSerializedString($0, fallback: "{}") } ?? "{}"
                        produced = true
                        emit(.toolCall(AgentNativeToolCall(id: tid, name: name, argumentsJSON: argsJSON)))
                    }
                }
            }
        }

        if inputTokens > 0 || outputTokens > 0 {
            emit(.usage(inputTokens: inputTokens, outputTokens: outputTokens))
        }
        if !produced {
            throw AIProviderError.emptyResponse
        }
    }

    static func streamGeminiEvents(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String] = [:],
        allowThinkingConfig: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.geminiStreamURL(base: base, model: model) else {
            throw AIProviderError.invalidURL(base)
        }
        var payload: [String: Any] = [
            "contents": buildGeminiContents(history: history)
        ]
        if !system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["systemInstruction"] = ["parts": [["text": system]]]
        }
        var genConfig: [String: Any] = [:]
        if let temperature { genConfig["temperature"] = temperature }
        if maxTokens > 0 { genConfig["maxOutputTokens"] = maxTokens }
        let attachedThinkingConfig = allowThinkingConfig && applyGeminiReasoning(
            to: &genConfig,
            model: model,
            reasoningEffort: reasoningEffort
        )
        if !genConfig.isEmpty { payload["generationConfig"] = genConfig }
        if !tools.isEmpty || !mcpTools.isEmpty {
            var declarations: [[String: Any]] = (AgentToolSchemaBuilder.geminiTools(for: tools).first?["functionDeclarations"] as? [[String: Any]]) ?? []
            declarations.append(contentsOf: geminiMCPDeclarations(for: mcpTools))
            if !declarations.isEmpty {
                payload["tools"] = [["functionDeclarations": declarations]]
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyStandardHeaders(to: &req)
        if extraHeaders["X-Google-Auth-Mode"] == "oauth" {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        } else {
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var blockedFinishReason: String? = nil
        var lastInputTokens = 0
        var lastCandidateTokens = 0
        var lastThoughtsTokens = 0
        var lastOutputTokens = 0
        let blockedFinishReasons: Set<String> = [
            "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY", "LANGUAGE"
        ]

        func emitGeminiEvent(_ event: [String: Any]) throws -> Bool {
            if let feedback = event["promptFeedback"] as? [String: Any],
               let reason = feedback["blockReason"] as? String, !reason.isEmpty {
                throw AIProviderError.unavailable("Gemini đã chặn yêu cầu: \(reason)")
            }
            if let usage = event["usageMetadata"] as? [String: Any] {
                if let inTok = intValue(usage["promptTokenCount"]) { lastInputTokens = inTok }
                if let candTok = intValue(usage["candidatesTokenCount"]) { lastCandidateTokens = candTok }
                if let thoughtsTok = intValue(usage["thoughtsTokenCount"]) { lastThoughtsTokens = thoughtsTok }
                lastOutputTokens = lastCandidateTokens + lastThoughtsTokens
            }
            guard let candidates = event["candidates"] as? [[String: Any]],
                  let firstCandidate = candidates.first else { return false }
            if let finishReason = firstCandidate["finishReason"] as? String,
               blockedFinishReasons.contains(finishReason.uppercased()) {
                blockedFinishReason = finishReason
            }
            guard let content = firstCandidate["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else { return false }
            var emitted = false
            for part in parts {
                let thoughtSig = (part["thoughtSignature"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if (part["thought"] as? Bool) == true {
                    if let thoughtText = part["text"] as? String, !thoughtText.isEmpty {
                        emit(.thinking(thoughtText))
                        emitted = true
                    }
                    if let thoughtSig, !thoughtSig.isEmpty {
                        emit(.reasoningSignature(thoughtSig))
                        emitted = true
                    }
                    continue
                }
                if let text = part["text"] as? String, !text.isEmpty {
                    emitText(text)
                    emitted = true
                }
                if let fc = part["functionCall"] as? [String: Any],
                   let name = fc["name"] as? String, !name.isEmpty {
                    let argsJSON = fc["args"].map { jsonSerializedString($0, fallback: "{}") } ?? "{}"
                    let nativeID = (fc["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedID = (nativeID?.isEmpty == false) ? nativeID! : UUID().uuidString
                    emit(.toolCall(AgentNativeToolCall(
                        id: resolvedID,
                        name: name,
                        argumentsJSON: argsJSON,
                        thoughtSignature: (thoughtSig?.isEmpty == false) ? thoughtSig : nil
                    )))
                    emitted = true
                }
            }
            return emitted
        }

        var produced = false
        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                if try emitGeminiEvent(event) {
                    produced = true
                }
            }
        } catch let err as AIProviderError {
            if !produced, attachedThinkingConfig, case .http(let code, let detail) = err,
               (code == 400 || code == 422),
               detail.lowercased().contains("thinking") {
                try await streamGeminiEvents(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    tools: tools,
                    mcpTools: mcpTools,
                    extraHeaders: extraHeaders,
                    allowThinkingConfig: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit,
                    emitText: emitText
                )
                return
            }
            throw err
        }
        if !produced, !leftover.isEmpty {
            if let obj = jsonObject(leftover) {
                if try emitGeminiEvent(obj) {
                    produced = true
                }
            } else if let data = leftover.data(using: .utf8),
                      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for item in arr {
                    if let err = nonNullError(from: item) {
                        throw AIProviderError.http(
                            extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: item) ?? 0,
                            messageText(from: err)
                        )
                    }
                    if try emitGeminiEvent(item) {
                        produced = true
                    }
                }
            }
        }
        if lastInputTokens > 0 || lastOutputTokens > 0 {
            emit(.usage(inputTokens: lastInputTokens, outputTokens: lastOutputTokens))
        }
        if !produced {
            if let reason = blockedFinishReason {
                throw AIProviderError.unavailable("Gemini đã chặn phản hồi (\(reason)).")
            }
            throw AIProviderError.emptyResponse
        }
    }
}
