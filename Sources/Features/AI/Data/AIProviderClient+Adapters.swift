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
    static func streamGitHubCopilot(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        extraHeaders: [String: String],
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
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
        try await streamOpenAICompatible(
            base: effectiveBase,
            key: key,
            model: model,
            system: system,
            history: history,
            temperature: temperature,
            maxTokens: maxTokens,
            extraHeaders: mergedHeaders,
            reasoningEffort: reasoningEffort,
            emit: emit
        )
    }

    static func streamOpenAICompatible(
        base: String, key: String, model: String, system: String,
        history: [AIChatTurn], temperature: Double?, maxTokens: Int,
        extraHeaders: [String: String] = [:],
        allowReasoningEffort: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.chatCompletionsURL(base: base) else { throw AIProviderError.invalidURL(base) }
        let messages = buildOpenAIMessages(system: system, history: history, includeSystem: true)
        let reasoning = isReasoningModel(model)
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
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                if let choices = event["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any],
                   let content = delta["content"] as? String, !content.isEmpty {
                    produced = true
                    emit(content)
                }
            }
        } catch let err as AIProviderError {
            if !produced, attachReasoningEffort, case .http(let code, let detail) = err,
               (code == 400 || code == 422) {
                let low = detail.lowercased()
                if low.contains("reasoning_effort") || low.contains("reasoning")
                    || low.contains("extra_forbidden") || low.contains("unrecognized")
                    || low.contains("unknown field") || low.contains("unknown parameter") {
                    try await streamOpenAICompatible(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        extraHeaders: extraHeaders,
                        allowReasoningEffort: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit
                    )
                    return
                }
            }
            throw err
        }
        // Some self-hosted servers ignore `stream: true` and return a single JSON body.
        if !produced, let obj = jsonObject(leftover),
           let choices = obj["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String, !content.isEmpty {
            produced = true
            emit(content)
        }
        if !produced {
            throw AIProviderError.emptyResponse
        }
    }

    static func streamOpenAIResponses(
        base: String, key: String, model: String, system: String,
        history: [AIChatTurn], temperature: Double?, maxTokens: Int,
        extraHeaders: [String: String] = [:],
        allowReasoning: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.responsesURL(base: base) else { throw AIProviderError.invalidURL(base) }
        var payload: [String: Any] = [
            "model": model,
            "input": buildResponsesInput(history: history),
            "stream": true
        ]
        if !system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["instructions"] = system
        }
        if let temperature, !isReasoningModel(model) {
            payload["temperature"] = temperature
        }
        if maxTokens > 0 {
            payload["max_output_tokens"] = maxTokens
        }
        let attachedReasoning = allowReasoning && looksLikeReasoningCapableModel(model)
        if attachedReasoning {
            payload["reasoning"] = [
                "effort": reasoningEffort.openAIValue,
                "summary": "auto"
            ]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyStandardHeaders(to: &req)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if hostMatches(base, domain: "openrouter.ai") {
            req.setValue("https://github.com/userlethekhoi/3012", forHTTPHeaderField: "HTTP-Referer")
            req.setValue("3012 Mobile IDE", forHTTPHeaderField: "X-Title")
        }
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
                            if let txt = part["text"] as? String {
                                joined += txt
                            }
                        }
                    }
                }
                if !joined.isEmpty { return joined }
            }
            return nil
        }

        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                let eventType = (event["type"] as? String) ?? ""
                if eventType == "response.failed" || eventType == "error" {
                    let errObj = nonNullError(from: event)
                        ?? (event["response"] as? [String: Any]).flatMap { nonNullError(from: $0) }
                    let statusCode = errObj.flatMap { extractHTTPStatusCode(from: $0) }
                        ?? extractHTTPStatusCode(from: event)
                        ?? 0
                    throw AIProviderError.http(statusCode, errObj.map { messageText(from: $0) } ?? "Responses API error")
                }
                if eventType == "response.output_text.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    produced = true
                    emit(delta)
                    return
                }
                // Compatibility if proxy relays OpenAI Chat Completions deltas on /responses.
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
        } catch let err as AIProviderError {
            if !produced, attachedReasoning, case .http(let code, let detail) = err,
               (code == 400 || code == 422),
               detail.lowercased().contains("reasoning") {
                try await streamOpenAIResponses(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    extraHeaders: extraHeaders,
                    allowReasoning: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit
                )
                return
            }
            throw err
        }

        if !produced {
            if !completedFallbackText.isEmpty {
                produced = true
                emit(completedFallbackText)
            } else if let obj = jsonObject(leftover), let extracted = extractResponsesOutputText(from: obj) {
                produced = true
                emit(extracted)
            } else if let obj = jsonObject(leftover),
                      let choices = obj["choices"] as? [[String: Any]],
                      let message = choices.first?["message"] as? [String: Any],
                      let content = message["content"] as? String, !content.isEmpty {
                produced = true
                emit(content)
            }
        }
        if !produced {
            throw AIProviderError.emptyResponse
        }
    }

    static func streamAnthropic(
        base: String, key: String, model: String, system: String,
        history: [AIChatTurn], temperature: Double?, maxTokens: Int,
        extraHeaders: [String: String] = [:],
        enablePromptCaching: Bool = true,
        allowThinking: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.anthropicMessagesURL(base: base) else { throw AIProviderError.invalidURL(base) }
        let formattedMessages = buildAnthropicMessages(history: history)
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
        if !trimmedSystem.isEmpty {
            if enablePromptCaching {
                payload["system"] = [
                    [
                        "type": "text",
                        "text": system,
                        "cache_control": ["type": "ephemeral"]
                    ]
                ]
                betaFlags.append("prompt-caching-2024-07-31")
            } else {
                payload["system"] = system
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
        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                guard (event["type"] as? String) == "content_block_delta",
                      let delta = event["delta"] as? [String: Any],
                      (delta["type"] as? String) == "text_delta",
                      let text = delta["text"] as? String else { return }
                produced = true
                emit(text)
            }
        } catch let err as AIProviderError {
            if !produced, thinkingAttached, case .http(let code, let detail) = err,
               (code == 400 || code == 422) {
                let low = detail.lowercased()
                if low.contains("thinking") || low.contains("budget_tokens") {
                    try await streamAnthropic(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        extraHeaders: extraHeaders,
                        enablePromptCaching: enablePromptCaching,
                        allowThinking: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit
                    )
                    return
                }
            }
            throw err
        }
        if !produced, let obj = jsonObject(leftover),
           let contentBlocks = obj["content"] as? [[String: Any]] {
            let text = contentBlocks.compactMap { ($0["type"] as? String) == "text" ? ($0["text"] as? String) : nil }.joined()
            if !text.isEmpty {
                produced = true
                emit(text)
            }
        }
        if !produced {
            throw AIProviderError.emptyResponse
        }
    }

    static func streamGemini(
        base: String, key: String, model: String, system: String,
        history: [AIChatTurn], temperature: Double?, maxTokens: Int,
        extraHeaders: [String: String] = [:],
        allowThinkingConfig: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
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
        let blockedFinishReasons: Set<String> = [
            "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY", "LANGUAGE"
        ]

        func emitGeminiEvent(_ event: [String: Any]) throws -> Bool {
            if let feedback = event["promptFeedback"] as? [String: Any],
               let reason = feedback["blockReason"] as? String, !reason.isEmpty {
                throw AIProviderError.unavailable("Gemini đã chặn yêu cầu: \(reason)")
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
            for part in parts where (part["thought"] as? Bool) != true {
                if let text = part["text"] as? String, !text.isEmpty {
                    emit(text)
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
                try await streamGemini(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    extraHeaders: extraHeaders,
                    allowThinkingConfig: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit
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
        if !produced {
            if let reason = blockedFinishReason {
                throw AIProviderError.unavailable("Gemini đã chặn phản hồi (\(reason)).")
            }
            throw AIProviderError.emptyResponse
        }
    }
}
