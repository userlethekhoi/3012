import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

public struct AgentStructuredImagePayload: Equatable, Sendable {
    public let mimeType: String
    public let base64Data: String

    public init(mimeType: String, base64Data: String) {
        self.mimeType = mimeType
        self.base64Data = base64Data
    }
}

public struct AgentStructuredProtocolTurn: Equatable, Sendable {
    public let role: String // "user" or "assistant"
    public let text: String
    public let images: [AgentStructuredImagePayload]
    public let toolCalls: [AgentNativeToolCall]
    public let toolResults: [AgentToolResultPayload]
    public let reasoningBlocks: [AgentReasoningBlock]

    public init(
        role: String,
        text: String,
        images: [AgentStructuredImagePayload] = [],
        toolCalls: [AgentNativeToolCall] = [],
        toolResults: [AgentToolResultPayload] = [],
        reasoningBlocks: [AgentReasoningBlock] = []
    ) {
        self.role = role
        self.text = text
        self.images = images
        self.toolCalls = toolCalls
        self.toolResults = toolResults
        self.reasoningBlocks = reasoningBlocks
    }
}

public enum AgentStructuredMessageSerializer {
    private static func parseJSONDict(_ raw: String) -> [String: Any] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    public static func buildOpenAIChatMessages(
        system: String,
        turns: [AgentStructuredProtocolTurn],
        includeSystem: Bool
    ) -> [[String: Any]] {
        var messages: [[String: Any]] = []
        if includeSystem && !system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.append(["role": "system", "content": system])
        }
        for turn in turns {
            if turn.role == "assistant" && !turn.toolCalls.isEmpty {
                var msg: [String: Any] = ["role": "assistant"]
                if !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    msg["content"] = turn.text
                } else {
                    msg["content"] = NSNull()
                }
                msg["tool_calls"] = turn.toolCalls.map { tc -> [String: Any] in
                    [
                        "id": tc.id,
                        "type": "function",
                        "function": [
                            "name": tc.name,
                            "arguments": tc.argumentsJSON.isEmpty ? "{}" : tc.argumentsJSON
                        ]
                    ]
                }
                messages.append(msg)
                continue
            }

            if turn.role == "user" && !turn.toolResults.isEmpty {
                for res in turn.toolResults {
                    messages.append([
                        "role": "tool",
                        "tool_call_id": res.callID,
                        "name": res.toolName,
                        "content": res.output
                    ])
                }
                let trimmed = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    messages.append(["role": "user", "content": trimmed])
                }
                continue
            }

            let validImages = turn.role == "user" ? turn.images.filter { !$0.base64Data.isEmpty } : []
            if validImages.isEmpty {
                messages.append(["role": turn.role, "content": turn.text])
            } else {
                var parts: [[String: Any]] = []
                if !turn.text.isEmpty {
                    parts.append(["type": "text", "text": turn.text])
                }
                for img in validImages {
                    parts.append([
                        "type": "image_url",
                        "image_url": ["url": "data:\(img.mimeType);base64,\(img.base64Data)"]
                    ])
                }
                messages.append(["role": turn.role, "content": parts])
            }
        }
        return messages
    }

    public static func buildOpenAIResponsesInput(
        turns: [AgentStructuredProtocolTurn]
    ) -> [[String: Any]] {
        var items: [[String: Any]] = []
        for turn in turns {
            if turn.role == "assistant" && !turn.toolCalls.isEmpty {
                let trimmed = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    items.append(["role": "assistant", "content": trimmed])
                }
                for tc in turn.toolCalls {
                    items.append([
                        "type": "function_call",
                        "call_id": tc.id,
                        "name": tc.name,
                        "arguments": tc.argumentsJSON.isEmpty ? "{}" : tc.argumentsJSON
                    ])
                }
                continue
            }

            if turn.role == "user" && !turn.toolResults.isEmpty {
                for res in turn.toolResults {
                    items.append([
                        "type": "function_call_output",
                        "call_id": res.callID,
                        "output": res.output
                    ])
                }
                let trimmed = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    items.append(["role": "user", "content": trimmed])
                }
                continue
            }

            let validImages = turn.role == "user" ? turn.images.filter { !$0.base64Data.isEmpty } : []
            if validImages.isEmpty {
                items.append(["role": turn.role, "content": turn.text])
            } else {
                var parts: [[String: Any]] = []
                if !turn.text.isEmpty {
                    parts.append(["type": "input_text", "text": turn.text])
                }
                for img in validImages {
                    parts.append([
                        "type": "input_image",
                        "image_url": "data:\(img.mimeType);base64,\(img.base64Data)"
                    ])
                }
                items.append(["role": "user", "content": parts])
            }
        }
        return items
    }

    public static func buildAnthropicMessages(
        turns: [AgentStructuredProtocolTurn],
        enablePromptCaching: Bool = false
    ) -> [[String: Any]] {
        var messages: [[String: Any]] = []
        for turn in turns {
            if turn.role == "assistant" && (!turn.toolCalls.isEmpty || !turn.reasoningBlocks.isEmpty) {
                var blocks: [[String: Any]] = []
                for rb in turn.reasoningBlocks {
                    if let sig = rb.signature?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !sig.isEmpty,
                       !rb.text.isEmpty {
                        blocks.append([
                            "type": "thinking",
                            "thinking": rb.text,
                            "signature": sig
                        ])
                    }
                }
                if !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(["type": "text", "text": turn.text])
                }
                for tc in turn.toolCalls {
                    blocks.append([
                        "type": "tool_use",
                        "id": tc.id,
                        "name": tc.name,
                        "input": parseJSONDict(tc.argumentsJSON)
                    ])
                }
                if blocks.isEmpty {
                    let safeText = turn.text.isEmpty ? " " : turn.text
                    messages.append(["role": "assistant", "content": safeText])
                } else {
                    messages.append(["role": "assistant", "content": blocks])
                }
                continue
            }

            if turn.role == "user" && !turn.toolResults.isEmpty {
                var blocks: [[String: Any]] = turn.toolResults.map { res in
                    var block: [String: Any] = [
                        "type": "tool_result",
                        "tool_use_id": res.callID,
                        "content": res.output
                    ]
                    if res.isError {
                        block["is_error"] = true
                    }
                    return block
                }
                let trimmed = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    blocks.append(["type": "text", "text": trimmed])
                }
                messages.append(["role": "user", "content": blocks])
                continue
            }

            let validImages = turn.role == "user" ? turn.images.filter { !$0.base64Data.isEmpty } : []
            if validImages.isEmpty {
                let safeText = turn.text.isEmpty ? " " : turn.text
                messages.append(["role": turn.role, "content": safeText])
            } else {
                var blocks: [[String: Any]] = validImages.map { img in
                    [
                        "type": "image",
                        "source": [
                            "type": "base64",
                            "media_type": img.mimeType,
                            "data": img.base64Data
                        ]
                    ]
                }
                if !turn.text.isEmpty {
                    blocks.append(["type": "text", "text": turn.text])
                }
                messages.append(["role": turn.role, "content": blocks])
            }
        }

        if enablePromptCaching && messages.count >= 2 {
            // Breakpoint #3: mark last stable history turn before newest turn so multi-turn prefix caches hit!
            let stableIdx = messages.count - 2
            var target = messages[stableIdx]
            if var blocks = target["content"] as? [[String: Any]], !blocks.isEmpty {
                var lastBlock = blocks[blocks.count - 1]
                if (lastBlock["type"] as? String) != "thinking" {
                    lastBlock["cache_control"] = ["type": "ephemeral"]
                    blocks[blocks.count - 1] = lastBlock
                    target["content"] = blocks
                    messages[stableIdx] = target
                }
            } else if let strContent = target["content"] as? String {
                target["content"] = [
                    [
                        "type": "text",
                        "text": strContent,
                        "cache_control": ["type": "ephemeral"]
                    ]
                ]
                messages[stableIdx] = target
            }
        }
        return messages
    }

    /// Marks the final tool definition with Anthropic `cache_control: ephemeral` (Breakpoint #2).
    public static func applyAnthropicToolCacheBreakpoint(
        _ tools: [[String: Any]],
        enabled: Bool
    ) -> [[String: Any]] {
        guard enabled, !tools.isEmpty else { return tools }
        var copy = tools
        var last = copy[copy.count - 1]
        last["cache_control"] = ["type": "ephemeral"]
        copy[copy.count - 1] = last
        return copy
    }

    public static func buildGeminiContents(
        turns: [AgentStructuredProtocolTurn]
    ) -> [[String: Any]] {
        var contents: [[String: Any]] = []
        for turn in turns {
            if turn.role == "assistant" && (!turn.toolCalls.isEmpty || !turn.reasoningBlocks.isEmpty) {
                var parts: [[String: Any]] = []
                for rb in turn.reasoningBlocks where !rb.text.isEmpty {
                    var part: [String: Any] = ["thought": true, "text": rb.text]
                    if let sig = rb.signature?.trimmingCharacters(in: .whitespacesAndNewlines), !sig.isEmpty {
                        part["thoughtSignature"] = sig
                    }
                    parts.append(part)
                }
                if !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parts.append(["text": turn.text])
                }
                for tc in turn.toolCalls {
                    var fcObj: [String: Any] = [
                        "name": tc.name,
                        "args": parseJSONDict(tc.argumentsJSON)
                    ]
                    if !tc.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        fcObj["id"] = tc.id
                    }
                    var part: [String: Any] = ["functionCall": fcObj]
                    if let sig = tc.thoughtSignature?.trimmingCharacters(in: .whitespacesAndNewlines), !sig.isEmpty {
                        part["thoughtSignature"] = sig
                    }
                    parts.append(part)
                }
                if parts.isEmpty {
                    parts.append(["text": turn.text])
                }
                contents.append(["role": "model", "parts": parts])
                continue
            }

            if turn.role == "user" && !turn.toolResults.isEmpty {
                var parts: [[String: Any]] = turn.toolResults.map { res in
                    var frObj: [String: Any] = [
                        "name": res.toolName,
                        "response": [
                            "status": res.isError ? "error" : "ok",
                            "output": res.output
                        ]
                    ]
                    if !res.callID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        frObj["id"] = res.callID
                    }
                    return ["functionResponse": frObj]
                }
                let trimmed = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    parts.append(["text": trimmed])
                }
                contents.append(["role": "user", "parts": parts])
                continue
            }

            let validImages = turn.role == "user" ? turn.images.filter { !$0.base64Data.isEmpty } : []
            var parts: [[String: Any]] = validImages.map { img in
                ["inlineData": ["mimeType": img.mimeType, "data": img.base64Data]]
            }
            if !turn.text.isEmpty || parts.isEmpty {
                parts.append(["text": turn.text])
            }
            contents.append(["role": turn.role == "user" ? "user" : "model", "parts": parts])
        }
        return contents
    }
}
