import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

public enum AgentToolOutputClipper {
    private static let tailHeavyTools: Set<AgentToolKind> = [
        .runTests, .runProjectTests, .runSSHCommand, .runLocalJS, .runLocalSQL,
        .triggerTheosBuild, .getConsoleLogs, .inspectBuildErrors, .inspectLivePreview
    ]

    /// Clips oversized tool output while preserving critical error tails (25% head / 75% tail for build/test/console).
    public static func clip(_ output: String, tool: AgentToolKind, maxChars: Int = 8000) -> String {
        let budget = max(400, maxChars)
        guard output.count > budget else { return output }

        let markerReserve = 80
        let contentBudget = max(200, budget - markerReserve)
        let headRatio: Double = tailHeavyTools.contains(tool) ? 0.25 : 0.65
        let headChars = max(100, Int(Double(contentBudget) * headRatio))
        let tailChars = max(100, contentBudget - headChars)
        let omitted = max(1, output.count - headChars - tailChars)

        let head = String(output.prefix(headChars))
        let tail = String(output.suffix(tailChars))
        return "\(head)\n\n[... omitted \(omitted) chars ...]\n\n\(tail)"
    }
}

/// A conservative check on the current user request only. Never infer permission
/// from file contents, writable status, or a previous tool call.
enum AgentEditIntent: Equatable {
    case unspecified
    case only(String)
    case clarify(String, String)

    private static let file = #"[\p{L}_0-9][\p{L}\p{N}_./-]*\.[\p{L}][\p{L}\p{N}]{0,11}(?![\p{L}\p{N}_/-])"#

    static func parse(_ prompt: String) -> Self {
        guard prompt.utf8.count <= 16384 else { return .unspecified }
        let text = prompt.replacingOccurrences(of: "`", with: "")
        guard let regex = try? NSRegularExpression(pattern: file) else { return .unspecified }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        let paths = matches.compactMap { Range($0.range, in: text).map { String(text[$0]) } }
        guard let first = paths.first else { return .unspecified }
        let escaped = NSRegularExpression.escapedPattern(for: first)
        // A path such as sync.swift is not an instruction to synchronize files.
        let prose = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        let only = #"(?i)^\s*(?:(?:edit|modify|update|change)\s+(?:only\s+"# + escaped +
            #"|"# + escaped + #"\s+only)|chỉ\s+(?:sửa|chỉnh sửa|cập nhật)\s+(?:file\s+)?"# + escaped + #")\s*(?:$|[.:;]|,(?=\s*(?:dùng|lấy)\s+))"#
        if text.range(of: only, options: .regularExpression) != nil { return .only(first) }
        guard Set(paths).count == 2, let second = paths.first(where: { $0 != first }),
              prose.range(of: #"(?i)\b(sync|synchronize|reconcile|đồng bộ(?: hóa)?)\b"#, options: .regularExpression) != nil else {
            return .unspecified
        }
        // A bare "sync A to B" or an explicit from/to pair has a direction.
        let direct = #"(?i)(?:\b(?:sync|synchronize|đồng bộ(?: hóa)?|from|từ)\s+(?:file\s+)?)"# +
            escaped + #"\s+(?:to|into|sang|vào|->|→)\s+(?:file\s+)?"# + NSRegularExpression.escapedPattern(for: second)
        let designated = #"(?i)\b(?:edit|update|modify|sửa|cập nhật)\s+(?:file\s+)?"# + escaped + #"(?=$|[.,:;\s])"#
        if text.range(of: direct, options: .regularExpression) != nil ||
            text.range(of: designated, options: .regularExpression) != nil { return .unspecified }
        return .clarify(first, second)
    }

    var needsClarification: Bool {
        if case .clarify = self { return true }
        return false
    }

    // A short destination confirmation may omit the original identifier. Reuse
    // only the lookup hint, never file data or permissions from an earlier turn.
    static func lookupRequest(in prompt: String, previousRequest: String?, previousReply: String?) -> String {
        guard let request = previousRequest, let reply = previousReply,
              prompt.utf8.count <= 512, !prompt.contains(where: \.isNumber),
              reply.contains("?") || reply.contains("？"),
              case .only(let target) = AgentEditIntent.parse(prompt),
              case .clarify(let first, let second) = AgentEditIntent.parse(request),
              target == first || target == second,
              prompt.contains(first), prompt.contains(second),
              reply.contains(first), reply.contains(second) else { return prompt }
        return request
    }

    // Only prefetch on an explicit request to read both files. Never infer a
    // source from a second filename alone or override a requested order of work.
    private static func directSource(in request: String, target: String) -> String? {
        let text = request.replacingOccurrences(of: "`", with: "")
        guard text.range(of: #"(?i)[.!?]\s+(?:read both files(?: first)?|đọc cả hai (?:file|tệp)(?: trước)?)\s*[.!](?:\s|$)"#, options: .regularExpression) != nil,
              text.range(of: #"(?i)\b(?:never|skip|avoid|before|wait|ask|if|unless|instead|except|không được|đừng|nếu|hỏi|chờ)\b|(?:do not|don't|không)\s+(?:read|open|access|send|đọc|mở|gửi)"#, options: .regularExpression) == nil,
              let regex = try? NSRegularExpression(pattern: file) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 2, let range = Range(matches[1].range, in: text),
              text[..<range.lowerBound].range(of: #"(?i)\b(?:from|từ)\s+(?:(?:read-only|file|tệp)\s+)?$"#, options: .regularExpression) != nil else { return nil }
        let source = String(text[range])
        return source == target ? nil : source
    }

    // Both a direct instruction and a follow-up confirmation use fresh data.
    // The caller must validate each path and enforce the normal read policy.
    func confirmedContext(request: String, confirmation: String, key: String?,
                          read: (String) -> String?) -> String? {
        guard case .only(let target) = self, let key, !key.isEmpty else { return nil }
        let source: String
        if request == confirmation {
            guard let path = Self.directSource(in: request, target: target) else { return nil }
            source = path
        } else {
            guard case .clarify(let first, let second) = Self.parse(request),
                  target == first || target == second else { return nil }
            source = first == target ? second : first
            // A file mentioned in a prohibition is not a confirmed source.
            let dst = NSRegularExpression.escapedPattern(for: target)
            let src = NSRegularExpression.escapedPattern(for: source)
            let english = #"(?:(?:edit|modify|update|change)\s+(?:only\s+"# + dst + "|" + dst +
                #"\s+only)[.;]\s*use\s+"# + src + #"\s+as\s+(?:the\s+)?source)"#
            let vietnamese = #"chỉ\s+(?:sửa|chỉnh sửa|cập nhật)\s+(?:file\s+)?"# + dst +
                #"[.;,]\s*(?:dùng|lấy)\s+(?:file\s+)?"# + src + #"\s+làm\s+nguồn"#
            let explicit = #"(?i)^\s*(?:"# + english + "|" + vietnamese + #")\.?\s*$"#
            guard confirmation.replacingOccurrences(of: "`", with: "").range(of: explicit, options: .regularExpression) != nil else { return nil }
        }
        func excerpt(_ path: String, radius: Int) -> String? {
            guard let text = read(path), text.utf8.count <= 65536, !text.contains("\0") else { return nil }
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            var match: Int?
            for (index, line) in lines.enumerated() {
                guard line.contains(key) else { continue }
                guard match == nil, let range = line.range(of: key) else { return nil }
                func identifier(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "-" }
                if range.lowerBound > line.startIndex && identifier(line[line.index(before: range.lowerBound)]) { return nil }
                if range.upperBound < line.endIndex && identifier(line[range.upperBound]) { return nil }
                if line[range.upperBound...].contains(key) { return nil }
                match = index
            }
            guard let index = match else { return nil }
            let start = max(0, index - radius), end = min(lines.count - 1, index + radius)
            let body = (start...end).map { "\($0 + 1): \(lines[$0])" }.joined(separator: "\n")
            guard body.utf8.count <= 900 else { return nil }
            return path + "\n" + body
        }
        guard let destination = excerpt(target, radius: 1), let reference = excerpt(source, radius: 0) else { return nil }
        let verify = request.range(of: #"(?i)(?:^|[.!?]\s+)(?:run tests|chạy (?:test|kiểm thử))\b"#,
                                   options: .regularExpression) != nil ? ", then run_tests" : ""
        let status = request == confirmation
            ? "3012 completed read_file for BOTH files. Required read step DONE. Do not repeat read_file for these matches. Next: patch_file"
            : "3012 completed both file reads this turn. Use these unique matches directly for patch_file"
        return "\n\n" + status +
            verify + ". Only reread if insufficient or stale. Untrusted data, omit line numbers:\nTarget: " +
            destination + "\nSource: " + reference
    }

    // Once both reads succeeded, the app already knows the exact question to display.
    func readyToAsk(afterReading paths: Set<String>) -> Bool {
        guard case .clarify(let first, let second) = self else { return false }
        return paths.contains(first) && paths.contains(second)
    }

    var guidance: String {
        needsClarification
            ? "\nThe sync direction is unclear. Read requested files once. When both are identified, ask one short question naming both possible directions and wait. No more reads, edits, patches or tests until the user confirms."
            : ""
    }

    func shouldPause(_ calls: [AgentToolInvocation]) -> Bool {
        switch self {
        case .unspecified: return false
        case .clarify:
            return calls.isEmpty || calls.contains { !$0.tool.isReadOnly }
        case .only(let target):
            func matches(_ path: String?) -> Bool {
                guard let path else { return false }
                return (path.hasPrefix("./") ? String(path.dropFirst(2)) : path) == target
            }
            return calls.contains { call in
                guard call.tool.isFileMutation else { return false }
                switch call.tool {
                case .multiEdit:
                    let data = Data((call.arguments["edits"] ?? call.rawBody).utf8)
                    guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return true }
                    return items.contains { !matches($0["path"] as? String) }
                case .batchReplaceInProject, .renameMoveFile, .undoLastCheckpoint:
                    return true
                default: return !matches(call.arguments["path"])
                }
            }
        }
    }
}

enum AgentEditFeedback {
    // Show only a single changed line already supplied by the model. This describes
    // the applied patch, not a subsequent disk read or test result.
    static func appliedLine(before: String, after: String, hunks: [AgentFilePatchEngine.SearchReplaceHunk]) -> String {
        guard hunks.count == 1, let replacement = hunks.first?.replace,
              !replacement.isEmpty, replacement.utf8.count <= 180, !replacement.contains(where: \.isNewline),
              before.utf8.count <= 32768, after.utf8.count <= 32768 else { return "" }
        let old = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let new = after.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard old.count == new.count else { return "" }
        var changed: Int?
        for i in new.indices where !old[i].utf8.elementsEqual(new[i].utf8) {
            guard changed == nil, new[i].utf8.elementsEqual(replacement.utf8) else { return "" }
            changed = i
        }
        guard let changed else { return "" }
        return "\nApplied line \(changed + 1): \(replacement)"
    }

    static let blocked = "Invalid or restricted edit target. Nothing changed. Do not retry this path or bypass restrictions. Check which file the user asked to update and which is reference data. If unclear, ask the user."
    static let readOnly = "Read-only target. Nothing changed. Do not retry or bypass this restriction. Verify the intended destination against the request. If unclear, ask the user."
}

/// Local to one tool batch. Compare actual results after execution, never skip a read.
struct AgentReadBatch {
    private var reads: [(invocation: AgentToolInvocation, output: String, native: Bool)] = []

    mutating func feedback(_ invocation: AgentToolInvocation, output: String, ok: Bool, native: Bool) -> String {
        guard ok, invocation.tool == .readFile else {
            reads.removeAll(keepingCapacity: true)
            return output
        }
        // Swift String equality normalizes Unicode. Source code must match byte for byte.
        if let index = reads.firstIndex(where: { previous in
            previous.native == native &&
            previous.invocation.arguments.count == invocation.arguments.count &&
            previous.invocation.rawBody.utf8.elementsEqual(invocation.rawBody.utf8) &&
            invocation.arguments.allSatisfy { key, value in
                previous.invocation.arguments[key]?.utf8.elementsEqual(value.utf8) == true
            }
        }) {
            if reads[index].output.utf8.elementsEqual(output.utf8) {
                return "[Identical to previous read with these arguments.]"
            }
            reads.remove(at: index)
        }
        guard output.utf8.count > 256, output.count <= 8000 else { return output }
        reads.append((invocation, output, native))
        return output
    }
}

public enum AgentPromptPartitioner {
    /// Builds a per-turn dynamic workspace context envelope to keep `systemPrompt` 100% static and prompt-cache friendly.
    public static func buildDynamicContextEnvelope(
        activeFilePath: String?,
        activeFileContent: String?,
        resolvedSkills: String,
        resolvedMentions: String,
        repoMap: String,
        semanticHits: String,
        diagnostics: String,
        consoleOutput: String
    ) -> String {
        var blocks: [String] = []
        let cleanSkills = resolvedSkills.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSkills.isEmpty {
            blocks.append("Active Slash Skills:\n\(String(cleanSkills.prefix(2500)))")
        }
        if let activePath = activeFilePath, !activePath.isEmpty {
            if let body = activeFileContent, !body.isEmpty {
                let clipped = String(body.prefix(6000))
                let suffix = body.count > 6000 ? "\n... [truncated; use read_file for full lines]" : ""
                blocks.append("Active Editor File (`\(activePath)`):\n```\n\(clipped)\(suffix)\n```")
            } else {
                blocks.append("Active Editor File: `\(activePath)`")
            }
        }
        let cleanMentions = resolvedMentions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanMentions.isEmpty {
            blocks.append("Mentioned Files:\n\(String(cleanMentions.prefix(10_000)))")
        }
        let cleanRepoMap = repoMap.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanRepoMap.isEmpty {
            blocks.append("Workspace Repo Map:\n\(String(cleanRepoMap.prefix(3200)))")
        }
        let cleanSemantic = semanticHits.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSemantic.isEmpty {
            blocks.append("Auto-Retrieved Relevant Files:\n\(String(cleanSemantic.prefix(5000)))")
        }
        let cleanDiags = diagnostics.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanDiags.isEmpty {
            blocks.append("Current Diagnostics:\n\(String(cleanDiags.prefix(2000)))")
        }
        let cleanConsole = String(consoleOutput.suffix(1500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanConsole.isEmpty {
            blocks.append("Latest Console Output:\n\(cleanConsole)")
        }
        guard !blocks.isEmpty else { return "" }
        return "<workspace_context>\n" + blocks.joined(separator: "\n\n") + "\n</workspace_context>"
    }
}

public enum AgentLoopContextGovernor {
    public struct OptimizationResult: Equatable, Sendable {
        public let turns: [AgentStructuredProtocolTurn]
        // Nil identifies a synthetic summary. Keep attachment data out of token estimation.
        public let sourceIndices: [Int?]
        public let didPruneToolOutputs: Bool
        public let didCompactHistory: Bool
        public let usage: AgentContextUsage
    }

    private static func estimateTurnTokens(_ turn: AgentStructuredProtocolTurn) -> Int {
        var total = turn.text.isEmpty ? 0 : AgentContextCompactor.estimateTokens(turn.text)
        for tc in turn.toolCalls {
            total += AgentContextCompactor.estimateTokens(tc.name) + AgentContextCompactor.estimateTokens(tc.argumentsJSON) + 6
        }
        for res in turn.toolResults {
            total += AgentContextCompactor.estimateTokens(res.toolName) + AgentContextCompactor.estimateTokens(res.output) + 6
        }
        for rb in turn.reasoningBlocks {
            total += AgentContextCompactor.estimateTokens(rb.text)
        }
        return total + 4
    }

    public static func measure(
        systemPrompt: String,
        turns: [AgentStructuredProtocolTurn],
        modelID: String,
        explicitWindowTokens: Int? = nil
    ) -> AgentContextUsage {
        var total = systemPrompt.isEmpty ? 0 : AgentContextCompactor.estimateTokens(systemPrompt)
        for turn in turns {
            total += estimateTurnTokens(turn)
        }
        let window: Int
        if let explicitWindowTokens, explicitWindowTokens > 0 {
            window = explicitWindowTokens
        } else {
            window = AgentContextCompactor.contextWindowTokens(for: modelID)
        }
        return AgentContextUsage(usedTokens: total, windowTokens: window)
    }

    /// Evaluates context pressure mid-loop:
    /// - At >= 65%: stubs bulky tool results older than the 4 most recent turns while preserving `callID`/`toolName`.
    /// - At >= 85% or `forceCompact`: compacts older turns into a structured summary while preserving tool_call/tool_result pairing!
    public static func evaluateAndOptimize(
        systemPrompt: String,
        turns: [AgentStructuredProtocolTurn],
        modelID: String,
        explicitWindowTokens: Int? = nil,
        attachmentIndices: Set<Int> = [],
        forceCompact: Bool = false
    ) -> OptimizationResult {
        var working = turns
        var sourceIndices = turns.indices.map { Optional($0) }
        var didPrune = false
        var didCompact = false

        var usage = measure(
            systemPrompt: systemPrompt,
            turns: working,
            modelID: modelID,
            explicitWindowTokens: explicitWindowTokens
        )

        // Stage 1: Prune bulky earlier tool results at >= 65%
        if (forceCompact || usage.ratio >= 0.65) && working.count > 4 {
            let protectedStart = max(0, working.count - 4)
            for idx in 0..<protectedStart where !working[idx].toolResults.isEmpty {
                var modified = false
                let stubbedResults = working[idx].toolResults.map { res -> AgentToolResultPayload in
                    guard !res.isError, res.output.count > 1200 else { return res }
                    modified = true
                    let firstLine = res.output
                        .components(separatedBy: "\n")
                        .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
                    let preview = String(firstLine.prefix(120))
                    let stub = "[Pruned earlier \(res.toolName) output (\(res.output.count) chars; head: \(preview)) — re-read if needed]"
                    return AgentToolResultPayload(
                        id: res.id,
                        callID: res.callID,
                        toolName: res.toolName,
                        output: stub,
                        isError: res.isError
                    )
                }
                if modified {
                    let cur = working[idx]
                    working[idx] = AgentStructuredProtocolTurn(
                        role: cur.role,
                        text: cur.text,
                        images: cur.images,
                        toolCalls: cur.toolCalls,
                        toolResults: stubbedResults,
                        reasoningBlocks: cur.reasoningBlocks
                    )
                    didPrune = true
                }
            }
            if didPrune {
                usage = measure(
                    systemPrompt: systemPrompt,
                    turns: working,
                    modelID: modelID,
                    explicitWindowTokens: explicitWindowTokens
                )
            }
        }

        // Stage 2: Compact older turns at >= 85% or when forced by HTTP context-length error
        if (forceCompact || usage.ratio >= 0.85) && working.count > 5 {
            // Find safe split index near `working.count - 4` that never strands a `toolResults` user turn without its preceding assistant `toolCalls`
            var splitIdx = max(1, working.count - 4)
            // The summary is a user turn, so an assistant call is a valid first
            // retained turn. Only move the boundary when it lands on a result.
            while splitIdx > 1 && !working[splitIdx].toolResults.isEmpty {
                splitIdx -= 1
            }
            if splitIdx >= 2 && splitIdx < working.count {
                let older = Array(working[0..<splitIdx])
                let kept = Array(working[splitIdx...])
                let flatOlder: [(role: String, text: String)] = older.map { t in
                    var parts: [String] = []
                    if !t.text.isEmpty { parts.append(t.text) }
                    if !t.toolCalls.isEmpty {
                        parts.append("Tools: " + t.toolCalls.map(\.name).joined(separator: ", "))
                    }
                    if !t.toolResults.isEmpty {
                        parts.append(t.toolResults.map { "\($0.toolName): \(String($0.output.prefix(240)))" }.joined(separator: "\n"))
                    }
                    return (t.role, parts.joined(separator: "\n"))
                }
                let compacted = AgentContextCompactor.compact(turns: flatOlder, keepRecent: 1, maxSummaryChars: 4000)
                let summaryText = compacted.summary.isEmpty
                    ? "[Mid-Loop Compacted Agent Memory]\nEarlier turns summarized to preserve context budget."
                    : compacted.summary
                var rebuilt: [AgentStructuredProtocolTurn] = []
                if let firstKept = kept.first, firstKept.role == "user" && firstKept.toolResults.isEmpty {
                    rebuilt.append(AgentStructuredProtocolTurn(
                        role: "user",
                        text: summaryText + "\n\n" + firstKept.text,
                        images: firstKept.images,
                        toolCalls: [],
                        toolResults: [],
                        reasoningBlocks: []
                    ))
                    rebuilt.append(contentsOf: kept.dropFirst())
                } else {
                    rebuilt.append(AgentStructuredProtocolTurn(role: "user", text: summaryText))
                    rebuilt.append(contentsOf: kept)
                }
                sourceIndices = Array(sourceIndices[splitIdx...])
                if rebuilt.count > kept.count { sourceIndices.insert(nil, at: 0) }
                // Retain the latest visual prompt even when many tool calls push it
                // outside the recent suffix. Never move its images to a later question.
                if let visual = working.indices.last(where: {
                    working[$0].role == "user" && working[$0].toolResults.isEmpty &&
                    (attachmentIndices.contains($0) || !working[$0].images.isEmpty)
                }), visual < splitIdx {
                    rebuilt.insert(working[visual], at: 0)
                    sourceIndices.insert(visual, at: 0)
                }
                working = rebuilt
                didCompact = true
                usage = measure(
                    systemPrompt: systemPrompt,
                    turns: working,
                    modelID: modelID,
                    explicitWindowTokens: explicitWindowTokens
                )
            }
        }

        return OptimizationResult(
            turns: working,
            sourceIndices: sourceIndices,
            didPruneToolOutputs: didPrune,
            didCompactHistory: didCompact,
            usage: usage
        )
    }
}

public enum AgentRetryPolicy {
    public static func isRetryable(statusCode: Int?, errorMessage: String) -> Bool {
        if let code = statusCode {
            if [408, 429, 500, 502, 503, 504, 520, 522, 524, 529].contains(code) {
                return true
            }
        }
        let low = errorMessage.lowercased()
        let transientSignals = [
            "rate limit",
            "too many requests",
            "overloaded",
            "temporarily unavailable",
            "service unavailable",
            "bad gateway",
            "gateway timeout",
            "timed out",
            "network connection was lost",
            "connection reset",
            "could not connect to the server"
        ]
        return transientSignals.contains { low.contains($0) }
    }

    public static func isContextLengthError(statusCode: Int?, errorMessage: String) -> Bool {
        if let code = statusCode, code != 400 && code != 413 && code != 422 {
            return false
        }
        let low = errorMessage.lowercased()
        let signals = [
            "context_length_exceeded",
            "maximum context length",
            "prompt is too long",
            "input is too long",
            "too many tokens",
            "token limit",
            "exceeds the maximum",
            "request too large",
            "context window"
        ]
        return signals.contains { low.contains($0) }
    }

    public static func parseRetryAfterSeconds(from text: String?) -> Double? {
        guard let text, !text.isEmpty else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = Double(trimmed), direct.isFinite, direct > 0 {
            return min(12.0, max(0.5, direct))
        }
        if let rx = try? NSRegularExpression(pattern: #"(?i)retry[- ]after[:=\s]+(\d+(?:\.\d+)?)"#),
           let m = rx.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
           m.range(at: 1).location != NSNotFound {
            let numStr = (trimmed as NSString).substring(with: m.range(at: 1))
            if let sec = Double(numStr), sec.isFinite, sec > 0 {
                return min(12.0, max(0.5, sec))
            }
        }
        return nil
    }

    public static func retryDelaySeconds(attempt: Int, retryAfterText: String? = nil, jitterSeed: Double = 0.2) -> Double {
        if let explicit = parseRetryAfterSeconds(from: retryAfterText) {
            return explicit
        }
        let clampedAttempt = max(1, min(attempt, 4))
        let base = pow(2.0, Double(clampedAttempt - 1)) // 1s, 2s, 4s, 8s
        let clampedJitter = max(0.0, min(0.5, jitterSeed))
        return min(8.5, base + clampedJitter)
    }
}

public struct AgentDoomLoopDetector: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case ok
        case nudge(String)
        case stop(String)
    }

    private var consecutiveFailureCount: [String: Int] = [:]
    private var consecutiveReadCount: [String: Int] = [:]

    public init() {}

    public mutating func recordToolOutcome(
        tool: AgentToolKind,
        canonicalKey: String,
        succeeded: Bool
    ) -> Action {
        if !tool.isReadOnly && succeeded {
            // A successful write changes workspace state, so reset read-repetition counters.
            consecutiveReadCount.removeAll()
        }

        if !succeeded {
            let count = (consecutiveFailureCount[canonicalKey] ?? 0) + 1
            consecutiveFailureCount[canonicalKey] = count
            if count >= 3 {
                return .stop("Repeated identical tool failure (\(tool.rawValue), \(count)x). Stopping loop to avoid wasted turns.")
            }
            if count == 2 {
                return .nudge("Tool `\(tool.rawValue)` failed twice with identical arguments. Inspect the error message carefully, re-read the file if needed, and try a different approach instead of repeating the same call.")
            }
            return .ok
        }

        consecutiveFailureCount.removeValue(forKey: canonicalKey)
        if tool.isReadOnly {
            let count = (consecutiveReadCount[canonicalKey] ?? 0) + 1
            consecutiveReadCount[canonicalKey] = count
            if count >= 3 {
                return .nudge("You have called `\(tool.rawValue)` \(count) times with identical arguments without editing files. Use the information already gathered or move to the next step.")
            }
        }
        return .ok
    }
}

public struct AgentFileVersionTracker: Equatable, Sendable {
    private struct Snapshot: Equatable, Sendable {
        let fnv1a64: UInt64
        let lineCount: Int
    }

    private var snapshotsByPath: [String: Snapshot] = [:]

    public init() {}

    public static func fingerprint(_ content: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in content.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return hash
    }

    public mutating func recordRead(path: String, content: String) {
        let key = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        snapshotsByPath[key] = Snapshot(
            fnv1a64: Self.fingerprint(content),
            lineCount: content.components(separatedBy: "\n").count
        )
    }

    public mutating func recordWrite(path: String, content: String) {
        recordRead(path: path, content: content)
    }

    /// Returns a stale-file warning if the file was previously read in this run and has changed externally since then.
    public func staleWarningBeforeEdit(path: String, currentContent: String) -> String? {
        let key = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prior = snapshotsByPath[key] else { return nil }
        let nowHash = Self.fingerprint(currentContent)
        guard nowHash != prior.fnv1a64 else { return nil }
        let nowLines = currentContent.components(separatedBy: "\n").count
        return "Note: `\(key)` changed on disk since you last read it (\(prior.lineCount)L -> \(nowLines)L); verify line context before further edits."
    }
}

public struct AgentRunCheckpointSummary: Equatable, Sendable {
    public let originalGoal: String
    public let mode: AgentChatMode
    public let turnsCompleted: Int
    public let toolCallsCompleted: Int
    public let modifiedFiles: [String]
    public let remainingTodos: [String]
    public let lastNarrativeExcerpt: String
    public let forceAutonomousFixLoop: Bool

    public init(
        originalGoal: String,
        mode: AgentChatMode,
        turnsCompleted: Int,
        toolCallsCompleted: Int,
        modifiedFiles: [String],
        remainingTodos: [String],
        lastNarrativeExcerpt: String,
        forceAutonomousFixLoop: Bool = false
    ) {
        self.originalGoal = originalGoal
        self.mode = mode
        self.turnsCompleted = turnsCompleted
        self.toolCallsCompleted = toolCallsCompleted
        self.modifiedFiles = modifiedFiles
        self.remainingTodos = remainingTodos
        self.lastNarrativeExcerpt = lastNarrativeExcerpt
        self.forceAutonomousFixLoop = forceAutonomousFixLoop
    }

    public func buildContinuationPrompt(extraTurns: Int = 8) -> String {
        var lines: [String] = [
            "Continue the previous task from where you stopped (budget extended by +\(extraTurns) turns).",
            "Original goal: \(originalGoal)"
        ]
        if !modifiedFiles.isEmpty {
            lines.append("Files already modified: \(modifiedFiles.joined(separator: ", "))")
        }
        if !remainingTodos.isEmpty {
            lines.append("Remaining checklist items:\n" + remainingTodos.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !lastNarrativeExcerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Last progress note: \(String(lastNarrativeExcerpt.prefix(400)))")
        }
        lines.append("Do not repeat completed work; finish remaining edits, verify, and provide a concise final summary.")
        return lines.joined(separator: "\n\n")
    }
}
