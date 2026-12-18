import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

// MARK: - 1. Unified Chat Modes (Ask / Plan / Agent)

public enum AgentChatMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case ask
    case plan
    case agent

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .ask: return "Ask"
        case .plan: return "Plan"
        case .agent: return "Agent"
        }
    }

    public var symbol: String {
        switch self {
        case .ask: return "bubble.left.and.bubble.right"
        case .plan: return "list.bullet.rectangle"
        case .agent: return "terminal"
        }
    }

    public func title(isVietnamese: Bool) -> String {
        switch self {
        case .ask:
            return isVietnamese ? "Ask • Hỏi đáp" : "Ask"
        case .plan:
            return isVietnamese ? "Plan • Lập kế hoạch" : "Plan"
        case .agent:
            return isVietnamese ? "Agent • Tự động" : "Agent"
        }
    }

    public func detail(isVietnamese: Bool) -> String {
        switch self {
        case .ask:
            return isVietnamese
                ? "Hỏi đáp, giải thích code và tra cứu nhanh (chỉ đọc, không sửa file)."
                : "Fast Q&A, code walkthroughs, and read-only workspace inspection."
        case .plan:
            return isVietnamese
                ? "Phân tích mã nguồn và xuất kế hoạch từng bước để bạn duyệt trước khi sửa."
                : "Inspects codebase and produces an executable step-by-step plan for approval before editing."
        case .agent:
            return isVietnamese
                ? "Tự động đọc, sửa nhiều file (có Checkpoint), kiểm tra lỗi và tự sửa tới khi sạch."
                : "Autonomous coding loop: read, checkpointed multi-file edits, verify diagnostics/tests, and self-heal."
        }
    }

    public var systemInstruction: String {
        switch self {
        case .ask:
            return """
            MODE: ASK (Direct Read-Only Q&A).
            Answer the user's question concisely and accurately using the provided conversation and workspace context. \
            Do NOT invoke workspace tools, do NOT emit file-edit blocks, and DO NOT modify, create, rename, or delete files.
            """
        case .plan:
            return """
            MODE: PLAN (Architect & Spec First — Read-Only).
            Inspect the relevant files first using read-only tools. Do NOT write, patch, or delete any files yet.
            When ready, present a clear, actionable implementation plan inside an <execution_plan> JSON block:
            <execution_plan>
            {"title":"Short plan title","targetFiles":["relative/path/file.ext"],"steps":[{"title":"Step 1","detail":"Exact change to make"}]}
            </execution_plan>
            Follow the tag with a brief summary so the user can approve and execute it in Agent mode.
            """
        case .agent:
            return """
            MODE: AGENT (Autonomous Multi-Step Execution).
            Read relevant files before editing. Prefer surgical `patch_file` / `multi_edit` over full rewrites. \
            After editing files, verify your changes with `get_diagnostics`, `run_local_js`, `run_local_sql`, or `run_tests` when appropriate, \
            and fix any issues found before giving your final concise summary.
            """
        }
    }
}

// MARK: - 2. Native Tool Calls & Unified Streaming Chunks

public enum AgentToolParseResult: Equatable, Sendable {
    case valid(AgentToolInvocation)
    case unknownTool(name: String, suggestions: [String])
    case invalidJSON(name: String, detail: String)
}

public struct AgentToolResultPayload: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let callID: String
    public let toolName: String
    public let output: String
    public let isError: Bool

    public init(
        id: String = UUID().uuidString,
        callID: String,
        toolName: String,
        output: String,
        isError: Bool = false
    ) {
        self.id = id
        self.callID = callID
        self.toolName = toolName
        self.output = output
        self.isError = isError
    }
}

public struct AgentReasoningBlock: Codable, Equatable, Sendable {
    public let text: String
    public let signature: String?
    public let providerTag: String?

    public init(text: String, signature: String? = nil, providerTag: String? = nil) {
        self.text = text
        self.signature = signature
        self.providerTag = providerTag
    }
}

public struct AgentNativeToolCall: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let argumentsJSON: String
    public let thoughtSignature: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        argumentsJSON: String,
        thoughtSignature: String? = nil
    ) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.thoughtSignature = thoughtSignature
    }

    private static let safeToolAliases: [String: AgentToolKind] = [
        "read": .readFile,
        "view_file": .readFile,
        "cat": .readFile,
        "ls": .listFiles,
        "list_dir": .listFiles,
        "find_files": .listFiles,
        "grep": .searchCode,
        "search": .searchCode,
        "edit_file": .patchFile,
        "replace_in_file": .patchFile,
        "create_file": .writeFile,
        "move_file": .renameMoveFile,
        "remove_file": .deleteFile,
        "rm": .deleteFile,
        "explore": .delegateExplore,
        "save_memory": .saveProjectMemory
    ]

    public static func closestToolNames(for rawName: String, from candidates: [String], limit: Int = 3) -> [String] {
        let target = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return Array(candidates.prefix(limit)) }
        let targetTokens = Set(target.split(separator: "_").map(String.init))

        func editDistance(_ a: [Character], _ b: [Character]) -> Int {
            let m = a.count
            let n = b.count
            if m == 0 { return n }
            if n == 0 { return m }
            var prev = Array(0...n)
            var curr = Array(repeating: 0, count: n + 1)
            for i in 1...m {
                curr[0] = i
                for j in 1...n {
                    let cost = (a[i - 1] == b[j - 1]) ? 0 : 1
                    curr[j] = min(prev[j] + 1, min(curr[j - 1] + 1, prev[j - 1] + cost))
                }
                swap(&prev, &curr)
            }
            return prev[n]
        }

        let targetChars = Array(target)
        let scored: [(name: String, score: Double)] = candidates.map { cand in
            let low = cand.lowercased()
            let dist = editDistance(targetChars, Array(low))
            let maxLen = max(1, max(targetChars.count, low.count))
            let levSim = 1.0 - (Double(dist) / Double(maxLen))
            let candTokens = Set(low.split(separator: "_").map(String.init))
            let overlap = Double(targetTokens.intersection(candTokens).count) / Double(max(1, targetTokens.union(candTokens).count))
            let substringBoost = (low.contains(target) || target.contains(low)) ? 0.25 : 0.0
            return (cand, levSim * 0.55 + overlap * 0.35 + substringBoost)
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.name < rhs.name
            }
            .prefix(max(1, limit))
            .map(\.name)
    }

    public func toParsedInvocation(allowedToolNames: [String]? = nil) -> AgentToolParseResult {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let resolvedKind = AgentToolKind(rawValue: normalizedName) ?? Self.safeToolAliases[normalizedName]
        guard let kind = resolvedKind else {
            let pool = allowedToolNames ?? AgentToolKind.allCases.filter { $0 != .mcpTool }.map(\.rawValue)
            let suggestions = Self.closestToolNames(for: normalizedName, from: pool, limit: 3)
            return .unknownTool(name: name, suggestions: suggestions)
        }

        var args: [String: String] = [:]
        let trimmedJSON = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedJSON.isEmpty {
            guard let data = trimmedJSON.data(using: .utf8) else {
                return .invalidJSON(name: kind.rawValue, detail: "Arguments string could not be UTF-8 encoded.")
            }
            do {
                let rawObj = try JSONSerialization.jsonObject(with: data, options: [])
                guard let obj = rawObj as? [String: Any] else {
                    return .invalidJSON(name: kind.rawValue, detail: "Tool arguments must be a JSON object.")
                }
                for (k, v) in obj {
                    if let s = v as? String {
                        args[k] = s
                    } else {
                        #if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
                        if let n = v as? NSNumber {
                            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                                args[k] = n.boolValue ? "true" : "false"
                            } else {
                                args[k] = n.stringValue
                            }
                        } else if JSONSerialization.isValidJSONObject(v),
                                  let nested = try? JSONSerialization.data(withJSONObject: v, options: []),
                                  let nestedStr = String(data: nested, encoding: .utf8) {
                            args[k] = nestedStr
                        }
                        #else
                        if let b = v as? Bool {
                            args[k] = b ? "true" : "false"
                        } else if let n = v as? NSNumber {
                            args[k] = n.stringValue
                        } else if let i = v as? Int {
                            args[k] = String(i)
                        } else if let d = v as? Double {
                            args[k] = String(d)
                        } else if JSONSerialization.isValidJSONObject(v),
                                  let nested = try? JSONSerialization.data(withJSONObject: v, options: []),
                                  let nestedStr = String(data: nested, encoding: .utf8) {
                            args[k] = nestedStr
                        }
                        #endif
                    }
                }
            } catch {
                return .invalidJSON(name: kind.rawValue, detail: "Invalid JSON arguments: \(error.localizedDescription)")
            }
        }

        if kind == .mcpTool {
            // Strip any model-supplied hint overrides; caller must supply authoritative hints from MCPToolDescriptor.
            for key in Array(args.keys) {
                let lowerKey = key.lowercased()
                if lowerKey == "read_only_hint" || lowerKey == "destructive_hint" {
                    args.removeValue(forKey: key)
                }
            }
            if args["arguments_json"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                args["arguments_json"] = trimmedJSON.hasPrefix("{") ? trimmedJSON : "{}"
            }
        }

        let bodyKeys = [
            "content", "patch", "diff", "edits", "todos",
            "custom_content", "body", "code", "sql", "command", "note", "question"
        ]
        let rawBody = bodyKeys.lazy.compactMap { args[$0] }.first ?? ""

        return .valid(AgentToolInvocation(tool: kind, arguments: args, rawBody: rawBody))
    }

    public func toInvocation() -> AgentToolInvocation? {
        if case .valid(let inv) = toParsedInvocation() {
            return inv
        }
        // Preserve backward compatibility for lenient callers when tool name is valid but argumentsJSON was malformed
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let kind = AgentToolKind(rawValue: normalizedName) else {
            return nil
        }
        return AgentToolInvocation(tool: kind, arguments: [:], rawBody: "")
    }
}

public enum AgentStreamChunk: Equatable, Sendable {
    case text(String)
    case thinking(String)
    case reasoningSignature(String)
    case toolCall(AgentNativeToolCall)
    case usage(inputTokens: Int, outputTokens: Int)
}

// MARK: - 3. Multi-Provider Native Tool Schema Builder
