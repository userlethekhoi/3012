import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

// MARK: - 4. Streaming Reasoning Tag Parser (<think> / <thinking>)

/// Zero-loss streaming state machine separating `<think>...</think>` and `<thinking>...</thinking>`
/// blocks from visible text even when tags are split across arbitrary SSE chunk boundaries.
public struct AgentReasoningParser: Equatable, Sendable {
    private var inThinking: Bool = false
    private var pendingBuffer: String = ""

    private static let openTags = ["<thinking>", "<think>"]
    private static let closeTags = ["</thinking>", "</think>"]

    public init() {}

    public mutating func ingest(_ delta: String) -> (visibleText: String, thinkingText: String) {
        guard !delta.isEmpty else { return ("", "") }
        pendingBuffer.append(delta)

        var visible = ""
        var thinking = ""

        while !pendingBuffer.isEmpty {
            guard let ltIdx = pendingBuffer.firstIndex(of: "<") else {
                if inThinking {
                    thinking.append(pendingBuffer)
                } else {
                    visible.append(pendingBuffer)
                }
                pendingBuffer.removeAll(keepingCapacity: true)
                break
            }

            if ltIdx > pendingBuffer.startIndex {
                let prefix = pendingBuffer[..<ltIdx]
                if inThinking {
                    thinking.append(contentsOf: prefix)
                } else {
                    visible.append(contentsOf: prefix)
                }
                pendingBuffer.removeSubrange(..<ltIdx)
            }

            // pendingBuffer now starts with '<'
            let lower = pendingBuffer.lowercased()
            let activeTargets = inThinking ? Self.closeTags : Self.openTags

            var matchedFullTagLength: Int? = nil
            for tag in activeTargets {
                if lower.hasPrefix(tag) {
                    matchedFullTagLength = tag.count
                    break
                }
            }

            if let len = matchedFullTagLength {
                pendingBuffer.removeFirst(len)
                inThinking.toggle()
                continue
            }

            let couldBePartialTag = activeTargets.contains { tag in
                lower.count < tag.count && tag.hasPrefix(lower)
            }
            if couldBePartialTag {
                // Wait for more characters from next SSE chunk
                break
            }

            // Not a reasoning tag — emit the single '<' and keep scanning the remainder
            let ch = pendingBuffer.removeFirst()
            if inThinking {
                thinking.append(ch)
            } else {
                visible.append(ch)
            }
        }

        return (visible, thinking)
    }

    public mutating func flush() -> (visibleText: String, thinkingText: String) {
        guard !pendingBuffer.isEmpty else { return ("", "") }
        let tail = pendingBuffer
        pendingBuffer.removeAll(keepingCapacity: false)
        if inThinking {
            return ("", tail)
        }
        return (tail, "")
    }
}

// MARK: - 5. Context Window Meter & Deterministic Auto-Compaction

public struct AgentContextUsage: Equatable, Sendable {
    public let usedTokens: Int
    public let windowTokens: Int
    public let ratio: Double
    public let shouldAutoCompact: Bool

    public init(usedTokens: Int, windowTokens: Int) {
        let safeUsed = max(0, usedTokens)
        let safeWindow = max(1, windowTokens)
        let r = Double(safeUsed) / Double(safeWindow)
        self.usedTokens = safeUsed
        self.windowTokens = safeWindow
        self.ratio = r
        self.shouldAutoCompact = r >= 0.75
    }

    public var clampedRatio: Double {
        min(1.0, max(0.0, ratio))
    }

    public var percentUsed: Int {
        Int((clampedRatio * 100.0).rounded())
    }
}

public enum AgentContextCompactor {
    public static func contextWindowTokens(for modelID: String) -> Int {
        let low = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if low.contains("gemini") {
            return 1_000_000
        }
        if low.contains("claude")
            || low.contains("gpt-5")
            || low.contains("gpt-4.1")
            || low.contains("o3")
            || low.contains("o4")
            || low.contains("o1") {
            return 200_000
        }
        if low.contains("gpt-4o")
            || low.contains("deepseek")
            || low.contains("qwen")
            || low.contains("llama-3.3")
            || low.contains("llama-3.1")
            || low.contains("llama3")
            || low.contains("grok")
            || low.contains("mistral")
            || low.contains("codestral")
            || low.contains("kimi") {
            return 128_000
        }
        return 64_000
    }

    public static func estimateTokens(_ text: String) -> Int {
        max(1, Int(ceil(Double(text.utf8.count) / 3.8)))
    }

    public static func measure(
        systemPrompt: String,
        turns: [(role: String, text: String)],
        modelID: String,
        explicitWindowTokens: Int? = nil
    ) -> AgentContextUsage {
        var total = systemPrompt.isEmpty ? 0 : estimateTokens(systemPrompt)
        for turn in turns {
            total += estimateTokens(turn.text) + 4
        }
        let resolvedWindow: Int
        if let explicitWindowTokens, explicitWindowTokens > 0 {
            resolvedWindow = explicitWindowTokens
        } else {
            resolvedWindow = contextWindowTokens(for: modelID)
        }
        return AgentContextUsage(usedTokens: total, windowTokens: resolvedWindow)
    }

    public static func compact(
        turns: [(role: String, text: String)],
        keepRecent: Int = 6,
        maxSummaryChars: Int = 6000
    ) -> (summary: String, keptTurns: [(role: String, text: String)]) {
        let safeKeep = max(1, keepRecent)
        guard turns.count > safeKeep else {
            return ("", turns)
        }

        let older = Array(turns[0..<(turns.count - safeKeep)])
        let kept = Array(turns.suffix(safeKeep))

        var mentionedFiles: [String] = []
        var seenFiles: Set<String> = []
        var notedErrors: [String] = []
        var seenErrors: Set<String> = []
        var milestones: [String] = []

        let pathRegex = try? NSRegularExpression(
            pattern: #"(?:path\s*=\s*["']|`)([A-Za-z0-9_\-./]+\.[A-Za-z0-9]{1,8})(?:["']|`)|\b((?:Sources|Tests|src|app|lib|components|pages|api|server|client|scripts)/[A-Za-z0-9_\-./]+\.[A-Za-z0-9]{1,8})\b"#,
            options: []
        )
        let errorMarkers = ["error:", "failed", "crash", "exception", "rejected", "denied", "fatal error", "exit code:"]

        for (idx, turn) in older.enumerated() {
            let text = turn.text
            let ns = text as NSString

            if let rx = pathRegex {
                let matches = rx.matches(in: text, range: NSRange(location: 0, length: ns.length))
                for m in matches {
                    var candidate = ""
                    if m.range(at: 1).location != NSNotFound {
                        candidate = ns.substring(with: m.range(at: 1))
                    } else if m.range(at: 2).location != NSNotFound {
                        candidate = ns.substring(with: m.range(at: 2))
                    }
                    let clean = candidate.hasPrefix("./") ? String(candidate.dropFirst(2)) : candidate
                    if !clean.isEmpty,
                       !AgentContextSecretGuard.isSensitivePath(clean),
                       seenFiles.insert(clean).inserted {
                        mentionedFiles.append(clean)
                    }
                }
            }

            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            for rawLine in lines where notedErrors.count < 12 {
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.count <= 220 else { continue }
                let low = trimmed.lowercased()
                if errorMarkers.contains(where: { low.contains($0) }) {
                    let key = String(low.prefix(80))
                    if seenErrors.insert(key).inserted {
                        notedErrors.append(String(trimmed.prefix(160)))
                    }
                }
            }

            let condensed = condenseTurnForSummary(text)
            if !condensed.isEmpty {
                let roleTag = turn.role.lowercased() == "user" ? "User" : "Assistant"
                milestones.append("[\(idx + 1) • \(roleTag)] \(condensed)")
            }
        }

        var parts: [String] = [
            "[Compacted Conversation Memory — \(older.count) earlier turn(s)]"
        ]
        if !mentionedFiles.isEmpty {
            parts.append("Files touched/referenced:\n" + mentionedFiles.prefix(25).map { "- \($0)" }.joined(separator: "\n"))
        }
        if !notedErrors.isEmpty {
            parts.append("Errors / diagnostics noted:\n" + notedErrors.prefix(10).map { "- \($0)" }.joined(separator: "\n"))
        }
        if !milestones.isEmpty {
            parts.append("Decisions & milestones:\n" + milestones.suffix(18).joined(separator: "\n"))
        }

        let joined = parts.joined(separator: "\n\n")
        let boundedSummary: String
        if joined.count > max(200, maxSummaryChars) {
            boundedSummary = String(joined.prefix(max(200, maxSummaryChars) - 24)) + "\n... [compacted]"
        } else {
            boundedSummary = joined
        }
        return (boundedSummary, kept)
    }

    private static func condenseTurnForSummary(_ text: String) -> String {
        var cleaned = text
        let stripPatterns = [
            #"<tool_result[\s\S]*?</tool_result>"#,
            #"<file_edit[\s\S]*?</file_edit>"#,
            #"<file_patch[\s\S]*?</file_patch>"#,
            #"```[\s\S]*?```"#
        ]
        for pattern in stripPatterns {
            if let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(location: 0, length: (cleaned as NSString).length)
                cleaned = rx.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " [code/tool omitted] ")
            }
        }
        let collapsed = cleaned
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "" }
        return String(collapsed.prefix(220))
    }
}

// MARK: - 6. Execution Plan Models & Parser
