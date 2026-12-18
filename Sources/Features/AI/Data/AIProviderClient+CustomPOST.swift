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
    // MARK: - Custom POST API Engine & Live Request/Response Inspector

    public static func renderCustomPostBody(
        template: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        apiKey: String,
        temperature: Double?,
        maxTokens: Int,
        stream: Bool
    ) -> String {
        let messagesJSON = jsonSerializedString(buildOpenAIMessages(system: system, history: history, includeSystem: true), fallback: "[]")
        let messagesNoSysJSON = jsonSerializedString(buildOpenAIMessages(system: system, history: history, includeSystem: false), fallback: "[]")
        let responsesInputJSON = jsonSerializedString(buildResponsesInput(history: history), fallback: "[]")
        let geminiContentsJSON = jsonSerializedString(buildGeminiContents(history: history), fallback: "[]")
        let lastUserPrompt = history.last(where: { $0.role == .user })?.text ?? history.last?.text ?? ""

        let tempNum = temperature.map { String(format: "%.2f", $0) } ?? "0.2"
        let maxTokStr = String(max(256, maxTokens))
        let streamStr = stream ? "true" : "false"

        let replacements: [String: String] = [
            "{{messages_no_system}}": messagesNoSysJSON,
            "{{messages}}": messagesJSON,
            "{{responses_input}}": responsesInputJSON,
            "{{gemini_contents}}": geminiContentsJSON,
            "{{prompt_json}}": jsonQuotedString(lastUserPrompt),
            "{{system_json}}": jsonQuotedString(system),
            "{{model}}": jsonEscapedInnerString(model),
            "{{system}}": jsonEscapedInnerString(system),
            "{{prompt}}": jsonEscapedInnerString(lastUserPrompt),
            "{{api_key}}": jsonEscapedInnerString(apiKey),
            "{{temperature}}": tempNum,
            "{{max_tokens}}": maxTokStr,
            "{{stream}}": streamStr
        ]
        return substitutePlaceholders(in: template, values: replacements)
    }

    public static func buildCustomPostURLRequest(
        config: AICustomPostConfig,
        apiKey: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int
    ) throws -> (request: URLRequest, renderedPreview: String) {
        let built = try buildCustomPostURLRequestInternal(
            config: config,
            apiKey: apiKey,
            model: model,
            system: system,
            history: history,
            temperature: temperature,
            maxTokens: maxTokens
        )
        return (built.request, built.renderedPreview)
    }

    private static func buildCustomPostURLRequestInternal(
        config: AICustomPostConfig,
        apiKey: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int
    ) throws -> (request: URLRequest, renderedPreview: String, maskedEndpointURL: String) {
        let effectiveModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? config.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        let trimmedEndpoint = config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let encodedModel = effectiveModel.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? effectiveModel
        let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? apiKey
        let maskedKeyToken = apiKey.isEmpty ? "" : maskSecretPreview(apiKey)

        let rawURL = substitutePlaceholders(
            in: trimmedEndpoint,
            values: [
                "{{model}}": encodedModel,
                "{{api_key}}": encodedKey
            ]
        )
        guard let url = AIURLBuilder.validatedHTTPURL(rawURL) else {
            throw AIProviderError.invalidURL(config.endpointURL)
        }

        let sentinel = "__3012_MASKED_API_KEY__"
        let sentinelURLString = substitutePlaceholders(
            in: trimmedEndpoint,
            values: [
                "{{model}}": encodedModel,
                "{{api_key}}": apiKey.isEmpty ? "" : sentinel
            ]
        )
        let maskedEndpointURL = sentinelURLString.replacingOccurrences(of: sentinel, with: maskedKeyToken)
        let previewPathWithQuery: String
        if let pURL = URL(string: sentinelURLString) {
            let rawPathWithQuery = (pURL.path.isEmpty ? "/" : pURL.path) + (pURL.query.map { "?\($0)" } ?? "")
            previewPathWithQuery = rawPathWithQuery.replacingOccurrences(of: sentinel, with: maskedKeyToken)
        } else {
            let rawPathWithQuery = (url.path.isEmpty ? "/" : url.path) + (url.query.map { "?\($0)" } ?? "")
            previewPathWithQuery = encodedKey.isEmpty ? rawPathWithQuery : rawPathWithQuery.replacingOccurrences(of: encodedKey, with: maskedKeyToken)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"

        var hasContentType = false
        var hasAccept = false
        var previewHeaders: [(String, String)] = []

        for item in config.headers where item.isEnabled {
            let headerKey = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !headerKey.isEmpty else { continue }
            let resolvedVal = substitutePlaceholders(
                in: item.value,
                values: [
                    "{{api_key}}": apiKey,
                    "{{model}}": effectiveModel
                ]
            )

            if headerKey.caseInsensitiveCompare("Content-Type") == .orderedSame { hasContentType = true }
            if headerKey.caseInsensitiveCompare("Accept") == .orderedSame { hasAccept = true }
            req.setValue(resolvedVal, forHTTPHeaderField: headerKey)

            let maskedVal: String
            if item.isSecret || (!apiKey.isEmpty && item.value.contains("{{api_key}}")) {
                maskedVal = maskSecretPreview(resolvedVal)
            } else {
                maskedVal = resolvedVal
            }
            previewHeaders.append((headerKey, maskedVal))
        }

        if !hasContentType {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            previewHeaders.append(("Content-Type", "application/json"))
        }
        if !hasAccept && config.useSSEResponse {
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            previewHeaders.append(("Accept", "text/event-stream"))
        }

        applyStandardHeaders(to: &req)
        if !previewHeaders.contains(where: { $0.0.caseInsensitiveCompare("User-Agent") == .orderedSame }),
           let ua = req.value(forHTTPHeaderField: "User-Agent") {
            previewHeaders.append(("User-Agent", ua))
        }

        let bodyText = renderCustomPostBody(
            template: config.bodyTemplate,
            model: effectiveModel,
            system: system,
            history: history,
            apiKey: apiKey,
            temperature: temperature,
            maxTokens: maxTokens,
            stream: config.useSSEResponse
        )
        let previewBodyText = renderCustomPostBody(
            template: config.bodyTemplate,
            model: effectiveModel,
            system: system,
            history: history,
            apiKey: maskedKeyToken,
            temperature: temperature,
            maxTokens: maxTokens,
            stream: config.useSSEResponse
        )
        req.httpBody = bodyText.data(using: .utf8)

        var lines: [String] = ["POST \(previewPathWithQuery) HTTP/1.1"]
        if let host = url.host {
            let portSuffix = url.port.map { ":\($0)" } ?? ""
            lines.append("Host: \(host)\(portSuffix)")
        }
        for (hk, hv) in previewHeaders {
            lines.append("\(hk): \(hv)")
        }
        lines.append("")
        lines.append(previewBodyText)

        return (req, lines.joined(separator: "\n"), maskedEndpointURL)
    }

    public static func extractValue(atDotPath path: String, from root: Any) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed
            .replacingOccurrences(of: "[", with: ".")
            .replacingOccurrences(of: "]", with: "")
        let segments = normalized.split(separator: ".").map(String.init)
        guard !segments.isEmpty else { return nil }

        var current: Any = root
        for seg in segments {
            if let dict = current as? [String: Any] {
                guard let next = dict[seg] else { return nil }
                current = next
            } else if let arr = current as? [Any], let idx = Int(seg), arr.indices.contains(idx) {
                current = arr[idx]
            } else {
                return nil
            }
        }
        if let str = current as? String {
            return str
        }
        if let parts = current as? [[String: Any]] {
            let texts = parts.compactMap { $0["text"] as? String }
            return texts.isEmpty ? nil : texts.joined()
        }
        return nil
    }

    public static func extractDeltaOrFullText(
        from event: [String: Any],
        primaryPath: String,
        fallbackPath: String,
        isFinalPass: Bool = false
    ) -> String? {
        let eventType = (event["type"] as? String) ?? ""
        let isTerminalDoneEvent = [
            "response.output_text.done",
            "response.content_part.done",
            "response.output_item.done",
            "response.completed",
            "response.done",
            "response.incomplete",
            "content_block_stop"
        ].contains(eventType)

        if !isFinalPass && isTerminalDoneEvent {
            return nil
        }

        let allowsBareDelta: Bool
        if isFinalPass || eventType.isEmpty {
            allowsBareDelta = true
        } else if eventType.hasPrefix("response.") {
            allowsBareDelta = (eventType == "response.output_text.delta")
        } else {
            allowsBareDelta = eventType.contains("delta")
        }

        let trimmedPrimary = primaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFallback = fallbackPath.trimmingCharacters(in: .whitespacesAndNewlines)

        if (trimmedPrimary != "delta" || allowsBareDelta),
           let s = extractValue(atDotPath: trimmedPrimary, from: event), !s.isEmpty {
            return s
        }
        if (trimmedFallback != "delta" || allowsBareDelta),
           let s = extractValue(atDotPath: trimmedFallback, from: event), !s.isEmpty {
            return s
        }

        let candidates = isFinalPass
            ? [
                "choices.0.message.content",
                "output_text",
                "response.output_text",
                "output.0.content.0.text",
                "response.output.0.content.0.text",
                "candidates.0.content.parts.0.text",
                "content.0.text",
                "choices.0.delta.content",
                "delta.text",
                "delta",
                "text",
                "content"
            ]
            : [
                "choices.0.delta.content",
                "delta.text",
                "candidates.0.content.parts.0.text",
                "output_text",
                "choices.0.message.content"
            ]
        for candidate in candidates {
            if candidate == "delta" && !allowsBareDelta {
                continue
            }
            if let s = extractValue(atDotPath: candidate, from: event), !s.isEmpty {
                return s
            }
        }
        if eventType == "response.output_text.delta", let d = event["delta"] as? String, !d.isEmpty {
            return d
        }
        return nil
    }

    static func streamCustomPost(
        config: AICustomPostConfig,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        emit: (String) -> Void
    ) async throws {
        let built = try buildCustomPostURLRequest(
            config: config,
            apiKey: key,
            model: model,
            system: system,
            history: history,
            temperature: temperature,
            maxTokens: maxTokens
        )

        var produced = false
        var finalEvents: [[String: Any]] = []

        if config.useSSEResponse {
            let leftover = try await consumeSSE(built.request) { event in
                if finalEvents.count < 8 { finalEvents.append(event) }
                else { finalEvents[finalEvents.count - 1] = event }
                if let chunk = extractDeltaOrFullText(
                    from: event,
                    primaryPath: config.streamDeltaPath,
                    fallbackPath: config.streamEventTextFallback,
                    isFinalPass: false
                ), !chunk.isEmpty {
                    produced = true
                    emit(chunk)
                }
            }
            if !produced {
                if let obj = jsonObject(leftover),
                   let text = extractDeltaOrFullText(
                       from: obj,
                       primaryPath: config.responsePath,
                       fallbackPath: config.streamDeltaPath,
                       isFinalPass: true
                   ), !text.isEmpty {
                    produced = true
                    emit(text)
                } else {
                    for ev in finalEvents.reversed() {
                        if let text = extractDeltaOrFullText(
                            from: ev,
                            primaryPath: config.responsePath,
                            fallbackPath: config.streamEventTextFallback,
                            isFinalPass: true
                        ), !text.isEmpty {
                            produced = true
                            emit(text)
                            break
                        }
                    }
                }
            }
            if !produced {
                throw AIProviderError.emptyResponse
            }
        } else {
            let (data, _) = try await readBoundedResponseData(
                from: streamingSession,
                for: built.request,
                maxBytes: 8 * 1024 * 1024
            )
            if let json = try? JSONSerialization.jsonObject(with: data) {
                if let dict = json as? [String: Any] {
                    if let err = nonNullError(from: dict) {
                        throw AIProviderError.http(
                            extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: dict) ?? 0,
                            messageText(from: err)
                        )
                    }
                    if let text = extractDeltaOrFullText(
                        from: dict,
                        primaryPath: config.responsePath,
                        fallbackPath: config.streamDeltaPath,
                        isFinalPass: true
                    ), !text.isEmpty {
                        emit(text)
                        return
                    }
                } else if let text = extractValue(atDotPath: config.responsePath, from: json), !text.isEmpty {
                    emit(text)
                    return
                }
            }
            let raw = String(decoding: trimIncompleteTrailingUTF8(data), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                emit(raw)
            } else {
                throw AIProviderError.emptyResponse
            }
        }
    }

    /// Executes a live Custom POST request and streams raw bytes + metrics for `AICustomPostInspectorSheet`.
    public static func inspectCustomPost(
        config: AICustomPostConfig,
        apiKey: String,
        model: String,
        prompt: String,
        systemPrompt: String = "You are a helpful coding assistant.",
        temperature: Double? = nil,
        maxOutputTokens: Int = 2048,
        onLiveUpdate: (@MainActor @Sendable (AICustomPostInspectionResult) -> Void)? = nil
    ) async -> AICustomPostInspectionResult {
        let start = CFAbsoluteTimeGetCurrent()
        let history = [AIChatTurn(role: .user, text: prompt.isEmpty ? "Hey" : prompt)]

        let built: (request: URLRequest, renderedPreview: String, maskedEndpointURL: String)
        do {
            built = try buildCustomPostURLRequestInternal(
                config: config,
                apiKey: apiKey,
                model: model,
                system: systemPrompt,
                history: history,
                temperature: temperature,
                maxTokens: maxOutputTokens
            )
        } catch {
            return AICustomPostInspectionResult(
                endpointURL: config.endpointURL,
                statusCode: nil,
                durationSeconds: 0,
                responseByteCount: 0,
                renderedRequestText: config.bodyTemplate,
                rawResponseText: "",
                extractedAssistantText: "",
                errorMessage: error.localizedDescription
            )
        }

        var capturedStatus: Int? = nil
        var rawData = Data()
        var extracted = ""
        var lineBuffer: [UInt8] = []
        var eventDataLines: [String] = []
        var eventDataBytes = 0
        let maxInspectorEventBytes = 4 * 1024 * 1024
        var lastPublishAt = CFAbsoluteTimeGetCurrent()

        func makeSnapshot(error: String? = nil) -> AICustomPostInspectionResult {
            let elapsed = max(0, CFAbsoluteTimeGetCurrent() - start)
            let safeData = trimIncompleteTrailingUTF8(rawData)
            let rawText = String(decoding: safeData, as: UTF8.self)
            return AICustomPostInspectionResult(
                endpointURL: built.maskedEndpointURL,
                statusCode: capturedStatus,
                durationSeconds: elapsed,
                responseByteCount: rawData.count,
                renderedRequestText: built.renderedPreview,
                rawResponseText: rawText,
                extractedAssistantText: extracted,
                errorMessage: error
            )
        }

        func consumeInspectorSSELine(_ bytesLine: [UInt8]) throws {
            var slice = bytesLine
            if slice.last == 0x0D { slice.removeLast() }
            let line = String(decoding: slice, as: UTF8.self)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                let payload = eventDataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                eventDataLines.removeAll(keepingCapacity: true)
                eventDataBytes = 0
                if !payload.isEmpty && payload != "[DONE]", let obj = jsonObject(payload) {
                    if let chunk = extractDeltaOrFullText(
                        from: obj,
                        primaryPath: config.streamDeltaPath,
                        fallbackPath: config.streamEventTextFallback,
                        isFinalPass: false
                    ) {
                        extracted += chunk
                    }
                }
            } else if trimmed.hasPrefix("data:") {
                var val = String(trimmed.dropFirst(5))
                if val.hasPrefix(" ") { val.removeFirst() }
                if val.trimmingCharacters(in: .whitespaces) != "[DONE]" {
                    if !eventDataLines.isEmpty,
                       eventDataLines.count <= 8,
                       eventDataBytes <= 256 * 1024,
                       let firstLine = eventDataLines.first?.trimmingCharacters(in: .whitespaces),
                       let lastLine = eventDataLines.last?.trimmingCharacters(in: .whitespaces),
                       firstLine.hasPrefix("{"),
                       lastLine.hasSuffix("}"),
                       let obj = jsonObject(eventDataLines.joined(separator: "\n")) {
                        eventDataLines.removeAll(keepingCapacity: true)
                        eventDataBytes = 0
                        if let chunk = extractDeltaOrFullText(
                            from: obj,
                            primaryPath: config.streamDeltaPath,
                            fallbackPath: config.streamEventTextFallback,
                            isFinalPass: false
                        ) {
                            extracted += chunk
                        }
                    }
                    let additionBytes = val.utf8.count + (eventDataLines.isEmpty ? 0 : 1)
                    if eventDataBytes + additionBytes > maxInspectorEventBytes {
                        throw AIProviderError.invalidResponse
                    }
                    eventDataLines.append(val)
                    eventDataBytes += additionBytes
                }
            } else if config.useSSEResponse && eventDataLines.isEmpty,
                      trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
                      let obj = jsonObject(trimmed),
                      let chunk = extractDeltaOrFullText(
                          from: obj,
                          primaryPath: config.streamDeltaPath,
                          fallbackPath: config.streamEventTextFallback,
                          isFinalPass: false
                      ) {
                extracted += chunk
            }
        }

        do {
            try await validateRequestHostPreflight(built.request)
            let (bytes, response) = try await streamingSession.bytes(for: built.request)
            let task = bytes.task
            redirectGuardDelegate.registerTask(task)
            defer { redirectGuardDelegate.clearTaskState(for: task) }
            if let http = response as? HTTPURLResponse {
                capturedStatus = http.statusCode
            }
            if let onLiveUpdate {
                await onLiveUpdate(makeSnapshot())
            }

            var pendingCR = false
            for try await byte in bytes {
                try Task.checkCancellation()
                rawData.append(byte)
                if pendingCR {
                    pendingCR = false
                    if byte == 0x0A {
                        let now = CFAbsoluteTimeGetCurrent()
                        if now - lastPublishAt >= 0.08, let onLiveUpdate {
                            lastPublishAt = now
                            await onLiveUpdate(makeSnapshot())
                        }
                        if rawData.count > 2_000_000 {
                            task.cancel()
                            break
                        }
                        continue
                    }
                }
                if byte == 0x0A || byte == 0x0D {
                    if byte == 0x0D { pendingCR = true }
                    try consumeInspectorSSELine(lineBuffer)
                    lineBuffer.removeAll(keepingCapacity: true)
                } else {
                    lineBuffer.append(byte)
                }
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastPublishAt >= 0.08, let onLiveUpdate {
                    lastPublishAt = now
                    await onLiveUpdate(makeSnapshot())
                }
                if rawData.count > 2_000_000 {
                    task.cancel()
                    break
                }
            }
            try Task.checkCancellation()
            let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
            try Task.checkCancellation()
            if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
                rawData.removeAll(keepingCapacity: false)
                extracted = ""
                throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
            }
            if !lineBuffer.isEmpty {
                try consumeInspectorSSELine(lineBuffer)
            }
            try consumeInspectorSSELine([])

            if extracted.isEmpty {
                let rawText = String(decoding: trimIncompleteTrailingUTF8(rawData), as: UTF8.self)
                if let obj = jsonObject(rawText),
                   let full = extractDeltaOrFullText(
                       from: obj,
                       primaryPath: config.responsePath,
                       fallbackPath: config.streamDeltaPath,
                       isFinalPass: true
                   ) {
                    extracted = full
                }
            }

            let httpErr: String? = (capturedStatus.map { !(200..<300).contains($0) } ?? false)
                ? "HTTP \(capturedStatus ?? 0): \(extractErrorMessage(rawData))"
                : nil
            return makeSnapshot(error: httpErr)
        } catch {
            return makeSnapshot(error: error.localizedDescription)
        }
    }
}
