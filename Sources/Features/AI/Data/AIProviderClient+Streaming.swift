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
    // MARK: Realtime Streaming Chat

    public static func streamChat(
        format: AIAPIFormat,
        baseURL: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxOutputTokens: Int,
        customConfig: AICustomPostConfig? = nil,
        extraHeaders: [String: String] = [:],
        enablePromptCaching: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        quotaAccountKey: String? = nil
    ) -> AsyncThrowingStream<String, Error> {
        let rawBase = baseURL
        let base = normalizedBase(baseURL)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return AsyncThrowingStream { continuation in
            let task = Task {
                await Self.$currentQuotaAccountKey.withValue(quotaAccountKey) {
                    do {
                        let emit: (String) -> Void = { continuation.yield($0) }
                        switch format {
                        case .codexAccount:
                            throw AIProviderError.unavailable("Use the Codex account bridge through the native AI Chat.")
                        case .chatgptLocalOAuth:
                            try await streamChatGPTLocalOAuth(base: rawBase, key: key, model: model, system: systemPrompt,
                                                              history: history, extraHeaders: extraHeaders,
                                                              reasoningEffort: reasoningEffort, emit: emit)
                        case .githubCopilot:
                            try await streamGitHubCopilot(base: rawBase, key: key, model: model, system: systemPrompt,
                                                          history: history, temperature: temperature,
                                                          maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                          reasoningEffort: reasoningEffort, emit: emit)
                        case .openAICompatible:
                            try await streamOpenAICompatible(base: rawBase, key: key, model: model, system: systemPrompt,
                                                             history: history, temperature: temperature,
                                                             maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                             reasoningEffort: reasoningEffort, emit: emit)
                        case .openAIResponses:
                            try await streamOpenAIResponses(base: rawBase, key: key, model: model, system: systemPrompt,
                                                            history: history, temperature: temperature,
                                                            maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                            reasoningEffort: reasoningEffort, emit: emit)
                        case .anthropic:
                            try await streamAnthropic(base: rawBase, key: key, model: model, system: systemPrompt,
                                                      history: history, temperature: temperature,
                                                      maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                      enablePromptCaching: enablePromptCaching,
                                                      reasoningEffort: reasoningEffort, emit: emit)
                        case .gemini:
                            try await streamGemini(base: rawBase, key: key, model: model, system: systemPrompt,
                                                   history: history, temperature: temperature,
                                                   maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                   reasoningEffort: reasoningEffort, emit: emit)
                        case .customPost:
                            let cfg = customConfig ?? AICustomPostConfig(endpointURL: base.isEmpty ? rawBase : base)
                            try await streamCustomPost(config: cfg, key: key, model: model, system: systemPrompt,
                                                       history: history, temperature: temperature,
                                                       maxTokens: maxOutputTokens, emit: emit)
                        case .appleOnDevice:
                            try await runAppleOnDevice(system: systemPrompt, history: history, emit: emit)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    // MARK: Unified Agent Event Streaming (Text + Thinking + Native Tool Calls + Usage)

    @TaskLocal static var currentQuotaAccountKey: String? = nil

    public static func streamAgentEvents(
        profile: AIProviderProfile,
        apiKey: String,
        systemPrompt: String,
        history: [AIChatTurn],
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String] = [:],
        reasoningEffort: AIReasoningEffort = .balanced
    ) -> AsyncThrowingStream<AgentStreamChunk, Error> {
        let format = profile.format
        let rawBase = profile.baseURL
        let base = normalizedBase(profile.baseURL)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = profile.resolvedModelID
        let temperature: Double? = profile.useCustomTemperature ? profile.temperature : nil
        let maxOutputTokens = profile.maxOutputTokens
        let customConfig = profile.customPostConfig
        let enablePromptCaching = profile.enablePromptCaching
        let builtInTools = tools.filter { $0 != .mcpTool }
        let quotaAccountKey = AIQuotaAndUsageCore.accountKey(
            profileID: profile.id,
            presetID: profile.presetID,
            localAccountID: profile.localAccountID,
            localWorkspaceID: profile.localWorkspaceID
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                await Self.$currentQuotaAccountKey.withValue(quotaAccountKey) {
                var reasoningParser = AgentReasoningParser()
                do {
                    let emitRaw: (AgentStreamChunk) -> Void = { chunk in
                        continuation.yield(chunk)
                    }
                    let emitVisibleText: (String) -> Void = { delta in
                        let parsed = reasoningParser.ingest(delta)
                        if !parsed.thinkingText.isEmpty {
                            continuation.yield(.thinking(parsed.thinkingText))
                        }
                        if !parsed.visibleText.isEmpty {
                            continuation.yield(.text(parsed.visibleText))
                        }
                    }

                    switch format {
                    case .codexAccount:
                        throw AIProviderError.unavailable("Use the Codex account bridge through the native AI Chat.")
                    case .chatgptLocalOAuth:
                        try await streamResponsesEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: nil,
                            maxTokens: 0,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            isChatGPTLocal: true,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .githubCopilot:
                        try await streamGitHubCopilotEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .openAICompatible:
                        try await streamOpenAICompatibleEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .openAIResponses:
                        try await streamResponsesEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            isChatGPTLocal: false,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .anthropic:
                        try await streamAnthropicEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            enablePromptCaching: enablePromptCaching,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .gemini:
                        try await streamGeminiEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .customPost:
                        let cfg = customConfig ?? AICustomPostConfig(endpointURL: base.isEmpty ? rawBase : base)
                        try await streamCustomPost(
                            config: cfg,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            emit: emitVisibleText
                        )
                    case .appleOnDevice:
                        try await runAppleOnDevice(
                            system: systemPrompt,
                            history: history,
                            emit: emitVisibleText
                        )
                    }

                    let flushed = reasoningParser.flush()
                    if !flushed.thinkingText.isEmpty {
                        continuation.yield(.thinking(flushed.thinkingText))
                    }
                    if !flushed.visibleText.isEmpty {
                        continuation.yield(.text(flushed.visibleText))
                    }
                    continuation.finish()
                } catch {
                    let flushed = reasoningParser.flush()
                    if !flushed.thinkingText.isEmpty {
                        continuation.yield(.thinking(flushed.thinkingText))
                    }
                    if !flushed.visibleText.isEmpty {
                        continuation.yield(.text(flushed.visibleText))
                    }
                    continuation.finish(throwing: error)
                }
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    private static func supportsOpenAIStreamOptionsUsage(base: String) -> Bool {
        let hosts = [
            "api.openai.com",
            "openrouter.ai",
            "api.deepseek.com",
            "api.groq.com",
            "api.x.ai",
            "api.cerebras.ai",
            "api.3012.kaydus.xyz"
        ]
        if hosts.contains(where: { hostMatches(base, domain: $0) }) {
            return true
        }
        if let baseURL = URL(string: base) {
            let configured = UserDefaults.standard.string(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
            return CloudAccountCore.isMatchingCloudGatewayURL(baseURL, configuredBaseURL: configured)
        }
        return false
    }

    private static func streamGitHubCopilotEvents(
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
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        let effectiveBase = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "https://api.githubcopilot.com"
            : base
        var mergedHeaders = extraHeaders
        mergedHeaders["Copilot-Integration-Id"] = "vscode-chat"
        mergedHeaders["Editor-Version"] = "3012/8.0"
        mergedHeaders["Editor-Plugin-Version"] = "3012-copilot/1.0"
        mergedHeaders["Openai-Intent"] = "conversation-panel"
        if historyContainsUserImages(history) {
            mergedHeaders["Copilot-Vision-Request"] = "true"
        }
        try await streamOpenAICompatibleEvents(
            base: effectiveBase,
            key: key,
            model: model,
            system: system,
            history: history,
            temperature: temperature,
            maxTokens: maxTokens,
            tools: tools,
            mcpTools: mcpTools,
            extraHeaders: mergedHeaders,
            reasoningEffort: reasoningEffort,
            emit: emit,
            emitText: emitText
        )
    }

    private static func streamOpenAICompatibleEvents(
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
        allowToolFallbackRetry: Bool = true,
        allowStreamOptions: Bool = true,
        allowReasoningEffort: Bool = true,
        allowParallelToolCalls: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.chatCompletionsURL(base: base) else { throw AIProviderError.invalidURL(base) }
        let messages = buildOpenAIMessages(system: system, history: history, includeSystem: true)
        let reasoning = isReasoningModel(model)
        let lowerModel = model.lowercased()
        let attachTools = (!tools.isEmpty || !mcpTools.isEmpty)
            && !lowerModel.contains("o1-mini")
            && !lowerModel.contains("o1-preview")
        let attachReasoningEffort = allowReasoningEffort
            && shouldAttachOpenAIReasoningEffort(base: base, model: model, effort: reasoningEffort)

        var payload: [String: Any] = ["model": model, "messages": messages, "stream": true]
        if let temperature, !reasoning { payload["temperature"] = temperature }
        if maxTokens > 0 {
            payload[reasoning ? "max_completion_tokens" : "max_tokens"] = maxTokens
        }
        if attachReasoningEffort {
            payload["reasoning_effort"] = reasoningEffort.openAIValue
        }
        var attachedParallelToolCalls = false
        if attachTools {
            var allTools = AgentToolSchemaBuilder.openAIChatTools(for: tools)
            allTools.append(contentsOf: openAIChatMCPTools(for: mcpTools))
            if !allTools.isEmpty {
                payload["tools"] = allTools
                payload["tool_choice"] = "auto"
                if allowParallelToolCalls {
                    payload["parallel_tool_calls"] = true
                    attachedParallelToolCalls = true
                }
            }
        }
        let includeStreamOptions = allowStreamOptions && supportsOpenAIStreamOptionsUsage(base: base)
        if includeStreamOptions {
            payload["stream_options"] = ["include_usage": true]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyStandardHeaders(to: &req)
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty { req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization") }
        if hostMatches(base, domain: "openrouter.ai") {
            req.setValue("https://github.com/userlethekhoi/3012", forHTTPHeaderField: "HTTP-Referer")
            req.setValue("3012 Mobile IDE", forHTTPHeaderField: "X-Title")
        }
        applyExtraHeaders(extraHeaders, to: &req)
        // Keep tool schemas byte-stable across turns without reordering messages or tools.
        req.httpBody = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)

        var produced = false
        var toolBuilders: [Int: (id: String, name: String, args: String)] = [:]

        func flushToolBuilders() {
            guard !toolBuilders.isEmpty else { return }
            let sorted = toolBuilders.sorted { $0.key < $1.key }
            toolBuilders.removeAll(keepingCapacity: false)
            for (_, entry) in sorted {
                let cleanName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanName.isEmpty else { continue }
                let call = AgentNativeToolCall(
                    id: entry.id.isEmpty ? UUID().uuidString : entry.id,
                    name: cleanName,
                    argumentsJSON: entry.args.isEmpty ? "{}" : entry.args
                )
                produced = true
                emit(.toolCall(call))
            }
        }

        do {
            let leftover = try await consumeSSE(req) { event in
                if let usage = event["usage"] as? [String: Any] {
                    let inTok = intValue(usage["prompt_tokens"]) ?? intValue(usage["input_tokens"]) ?? 0
                    let outTok = intValue(usage["completion_tokens"]) ?? intValue(usage["output_tokens"]) ?? 0
                    if inTok > 0 || outTok > 0 {
                        emit(.usage(inputTokens: inTok, outputTokens: outTok))
                    }
                }
                guard let choices = event["choices"] as? [[String: Any]],
                      let firstChoice = choices.first else { return }
                if let delta = firstChoice["delta"] as? [String: Any] {
                    if let reasoningDelta = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String),
                       !reasoningDelta.isEmpty {
                        produced = true
                        emit(.thinking(reasoningDelta))
                    }
                    if let content = delta["content"] as? String, !content.isEmpty {
                        produced = true
                        emitText(content)
                    }
                    if let tcs = delta["tool_calls"] as? [[String: Any]] {
                        for tc in tcs {
                            let fn = tc["function"] as? [String: Any]
                            let tid = (tc["id"] as? String) ?? ""
                            let fnName = (fn?["name"] as? String) ?? ""
                            let idx: Int
                            if let explicitIdx = intValue(tc["index"]) {
                                idx = explicitIdx
                            } else if !tid.isEmpty,
                                      let existingIdx = toolBuilders.first(where: { $0.value.id == tid })?.key {
                                idx = existingIdx
                            } else if tid.isEmpty && fnName.isEmpty {
                                idx = toolBuilders.keys.max() ?? 0
                            } else {
                                idx = toolBuilders.keys.max().map { $0 + 1 } ?? 0
                            }
                            var entry = toolBuilders[idx] ?? (id: "", name: "", args: "")
                            if !tid.isEmpty {
                                entry.id = tid
                            }
                            if let fn {
                                if !fnName.isEmpty {
                                    if entry.name.isEmpty {
                                        entry.name = fnName
                                    } else if fnName != entry.name {
                                        entry.name += fnName
                                    }
                                }
                                if let a = fn["arguments"] as? String, !a.isEmpty {
                                    entry.args += a
                                }
                            }
                            toolBuilders[idx] = entry
                            produced = true
                        }
                    }
                }
                if let finishReason = firstChoice["finish_reason"] as? String, finishReason == "tool_calls" {
                    flushToolBuilders()
                }
            }

            flushToolBuilders()

            // Non-streaming JSON fallback
            if !produced, let obj = jsonObject(leftover) {
                if let usage = obj["usage"] as? [String: Any] {
                    let inTok = intValue(usage["prompt_tokens"]) ?? intValue(usage["input_tokens"]) ?? 0
                    let outTok = intValue(usage["completion_tokens"]) ?? intValue(usage["output_tokens"]) ?? 0
                    if inTok > 0 || outTok > 0 {
                        emit(.usage(inputTokens: inTok, outputTokens: outTok))
                    }
                }
                if let choices = obj["choices"] as? [[String: Any]],
                   let message = choices.first?["message"] as? [String: Any] {
                    if let reasoningText = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String),
                       !reasoningText.isEmpty {
                        produced = true
                        emit(.thinking(reasoningText))
                    }
                    if let content = message["content"] as? String, !content.isEmpty {
                        produced = true
                        emitText(content)
                    }
                    if let tcs = message["tool_calls"] as? [[String: Any]] {
                        for tc in tcs {
                            guard let fn = tc["function"] as? [String: Any],
                                  let name = fn["name"] as? String, !name.isEmpty else { continue }
                            let tid = (tc["id"] as? String) ?? UUID().uuidString
                            let argsStr: String
                            if let s = fn["arguments"] as? String {
                                argsStr = s
                            } else if let dict = fn["arguments"] as? [String: Any] {
                                argsStr = jsonSerializedString(dict, fallback: "{}")
                            } else {
                                argsStr = "{}"
                            }
                            produced = true
                            emit(.toolCall(AgentNativeToolCall(id: tid, name: name, argumentsJSON: argsStr)))
                        }
                    }
                }
            }

            if !produced {
                throw AIProviderError.emptyResponse
            }
        } catch let err as AIProviderError {
            if !produced, case .http(let code, let detail) = err {
                let low = detail.lowercased()
                let isParallelToolCallsError = attachedParallelToolCalls
                    && (code == 400 || code == 422)
                    && (low.contains("parallel_tool_calls")
                        || low.contains("extra_forbidden")
                        || low.contains("unrecognized")
                        || low.contains("unknown field")
                        || low.contains("unknown parameter"))
                if isParallelToolCallsError {
                    try await streamOpenAICompatibleEvents(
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
                        allowToolFallbackRetry: allowToolFallbackRetry,
                        allowStreamOptions: allowStreamOptions,
                        allowReasoningEffort: allowReasoningEffort,
                        allowParallelToolCalls: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
                let isReasoningEffortError = attachReasoningEffort
                    && (code == 400 || code == 422)
                    && (low.contains("reasoning_effort")
                        || low.contains("reasoning")
                        || low.contains("extra_forbidden")
                        || low.contains("unrecognized")
                        || low.contains("unknown field")
                        || low.contains("unknown parameter"))
                if isReasoningEffortError {
                    try await streamOpenAICompatibleEvents(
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
                        allowToolFallbackRetry: allowToolFallbackRetry,
                        allowStreamOptions: allowStreamOptions,
                        allowReasoningEffort: false,
                        allowParallelToolCalls: allowParallelToolCalls,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
                let isStreamOptionsError = includeStreamOptions
                    && (code == 400 || code == 422)
                    && (low.contains("stream_options")
                        || low.contains("include_usage")
                        || low.contains("extra_forbidden")
                        || low.contains("unrecognized")
                        || low.contains("unknown field")
                        || low.contains("unknown parameter")
                        || (!attachTools && low.contains("unsupported")))
                if isStreamOptionsError {
                    try await streamOpenAICompatibleEvents(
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
                        allowToolFallbackRetry: allowToolFallbackRetry,
                        allowStreamOptions: false,
                        allowReasoningEffort: allowReasoningEffort,
                        allowParallelToolCalls: allowParallelToolCalls,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
                // Gracefully fall back to XML tool protocol if a provider/model rejects native `tools` parameter
                if allowToolFallbackRetry && attachTools && (code == 400 || code == 404 || code == 422),
                   (low.contains("tool") || low.contains("function") || low.contains("unsupported")) {
                    try await streamOpenAICompatibleEvents(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        tools: [],
                        mcpTools: [],
                        extraHeaders: extraHeaders,
                        allowToolFallbackRetry: false,
                        allowStreamOptions: false,
                        allowReasoningEffort: allowReasoningEffort,
                        allowParallelToolCalls: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
            }
            throw err
        }
    }
}
