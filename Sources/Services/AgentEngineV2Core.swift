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

public enum AgentToolSchemaBuilder {
    public static func openAIChatTools(for tools: [AgentToolKind]) -> [[String: Any]] {
        tools.map { tool in
            let desc = toolDescriptor(for: tool)
            return [
                "type": "function",
                "function": [
                    "name": tool.rawValue,
                    "description": desc.description,
                    "parameters": desc.parameters
                ]
            ]
        }
    }

    public static func openAIResponsesTools(for tools: [AgentToolKind]) -> [[String: Any]] {
        tools.map { tool in
            let desc = toolDescriptor(for: tool)
            return [
                "type": "function",
                "name": tool.rawValue,
                "description": desc.description,
                "parameters": desc.parameters
            ]
        }
    }

    public static func anthropicTools(for tools: [AgentToolKind]) -> [[String: Any]] {
        tools.map { tool in
            let desc = toolDescriptor(for: tool)
            return [
                "name": tool.rawValue,
                "description": desc.description,
                "input_schema": desc.parameters
            ]
        }
    }

    public static func geminiTools(for tools: [AgentToolKind]) -> [[String: Any]] {
        guard !tools.isEmpty else { return [] }
        let declarations: [[String: Any]] = tools.map { tool in
            let desc = toolDescriptor(for: tool)
            return [
                "name": tool.rawValue,
                "description": desc.description,
                "parameters": desc.parameters
            ]
        }
        return [["functionDeclarations": declarations]]
    }

    public static func toolDescriptor(for tool: AgentToolKind) -> (description: String, parameters: [String: Any]) {
        func schema(properties: [String: [String: Any]], required: [String] = []) -> [String: Any] {
            var obj: [String: Any] = [
                "type": "object",
                "properties": properties
            ]
            if !required.isEmpty {
                obj["required"] = required
            }
            return obj
        }

        func strProp(_ description: String) -> [String: Any] {
            ["type": "string", "description": description]
        }

        func intProp(_ description: String) -> [String: Any] {
            ["type": "integer", "description": description]
        }

        func boolProp(_ description: String) -> [String: Any] {
            ["type": "boolean", "description": description]
        }

        switch tool {
        case .listFiles:
            return (
                "List relative workspace file paths (excluding secret files).",
                schema(properties: ["directory": strProp("Optional relative subdirectory to filter (empty for workspace root).")])
            )
        case .readFile:
            return (
                "Read numbered lines from a UTF-8 text file in the workspace (includes unsaved live editor buffers).",
                schema(
                    properties: [
                        "path": strProp("Workspace-relative file path."),
                        "start_line": intProp("1-based start line number (default 1)."),
                        "end_line": intProp("1-based end line number (max 250 lines per read).")
                    ],
                    required: ["path"]
                )
            )
        case .readMultipleFiles:
            return (
                "Read up to 5 workspace files in one call (supports 'path:start-end' line ranges).",
                schema(
                    properties: [
                        "paths": [
                            "type": "array",
                            "description": "Up to 5 workspace-relative paths (optional ':start-end' suffix).",
                            "items": ["type": "string"]
                        ],
                        "max_lines_per_file": intProp("Max lines per file when range omitted (default 120).")
                    ],
                    required: ["paths"]
                )
            )
        case .searchCode:
            return (
                "Search text or regex across workspace files with optional directory/glob filter and surrounding context lines.",
                schema(
                    properties: [
                        "query": strProp("Substring or regex pattern to search for."),
                        "regex": boolProp("Set true to evaluate 'query' as a regular expression (default false)."),
                        "directory": strProp("Optional subdirectory prefix to scope search."),
                        "glob": strProp("Optional glob filter (e.g. '*.swift', 'Sources/**/*.ts')."),
                        "case_sensitive": boolProp("Case-sensitive match (default false)."),
                        "context_lines": intProp("Context lines around each match (0-3, default 0)."),
                        "max_matches": intProp("Max matches to return (default 60).")
                    ],
                    required: ["query"]
                )
            )
        case .grepRegex:
            return (
                "Regex search across workspace files with optional glob filter and context lines.",
                schema(
                    properties: [
                        "pattern": strProp("Regular expression pattern."),
                        "glob": strProp("Optional glob filter (e.g. '*.swift', 'Sources/**/*.ts')."),
                        "case_sensitive": boolProp("Case-sensitive match (default false)."),
                        "context_lines": intProp("Context lines around each match (0-3, default 1)."),
                        "max_matches": intProp("Max matches to return (default 40).")
                    ],
                    required: ["pattern"]
                )
            )
        case .semanticSearch:
            return (
                "Run BM25 semantic code search across the indexed workspace to find relevant files and symbols.",
                schema(
                    properties: [
                        "query": strProp("Natural language or symbol query."),
                        "top_k": intProp("Maximum number of ranked hits to return (default 6).")
                    ],
                    required: ["query"]
                )
            )
        case .findSymbol:
            return (
                "Find symbol declarations and cross-file callers in the workspace call graph.",
                schema(
                    properties: [
                        "symbol": strProp("Function, class, struct, or identifier name to locate.")
                    ],
                    required: ["symbol"]
                )
            )
        case .getFileOutline:
            return (
                "Extract functions, classes, structs, enums, and line ranges from a file.",
                schema(
                    properties: [
                        "path": strProp("Workspace-relative file path.")
                    ],
                    required: ["path"]
                )
            )
        case .getDiagnostics:
            return (
                "Run offline syntax and lint diagnostics for a specific file or currently active/edited files.",
                schema(properties: ["path": strProp("Optional workspace-relative file path to analyze.")])
            )
        case .getConsoleLogs:
            return (
                "Read the most recent code runner / build console output.",
                schema(properties: [:])
            )
        case .inspectLivePreview:
            return (
                "Inspect Live Server URL/status and recent Web F12 JS console & failed network errors.",
                schema(properties: [:])
            )
        case .inspectBuildErrors:
            return (
                "Inspect latest compiler/Theos build errors, console tail, and syntax diagnostics.",
                schema(properties: [:])
            )
        case .gitStatus:
            return (
                "Inspect the current Git branch and list of modified/added/deleted workspace files.",
                schema(properties: [:])
            )
        case .gitDiff:
            return (
                "Inspect unified Git diff for a specific file or changed workspace files.",
                schema(properties: ["path": strProp("Optional workspace-relative file path.")])
            )
        case .gitLog:
            return (
                "Show active Git branch, recent commits, and optional merge conflict scan.",
                schema(properties: [
                    "limit": intProp("Maximum commits to return (default 15)."),
                    "include_conflicts": boolProp("Include workspace merge-conflict check (default true).")
                ])
            )
        case .gitLogAndBranch:
            return (
                "Show active Git branch, recent commits, and scan workspace files for merge conflicts.",
                schema(properties: ["limit": intProp("Max commits to return (default 10).")])
            )
        case .updateAgentTodo:
            return (
                "Update the live Agent task checklist shown in the UI.",
                schema(
                    properties: [
                        "todos": [
                            "type": "array",
                            "description": "Checklist items with title and status ('pending'|'in_progress'|'done').",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "id": strProp("Optional stable item ID."),
                                    "title": strProp("Short task title."),
                                    "status": strProp("pending, in_progress, or done.")
                                ],
                                "required": ["title", "status"]
                            ]
                        ]
                    ],
                    required: ["todos"]
                )
            )
        case .delegateExplore:
            return (
                "Delegate a focused read-only codebase research question to a fast sub-agent (up to 4 read-only turns) and return a concise cited answer.",
                schema(
                    properties: [
                        "question": strProp("Specific question to investigate in the codebase."),
                        "directory": strProp("Optional workspace-relative subdirectory to prioritize."),
                        "focus_files": [
                            "type": "array",
                            "description": "Optional list of up to 5 workspace-relative files to inspect first.",
                            "items": ["type": "string"]
                        ]
                    ],
                    required: ["question"]
                )
            )
        case .patchFile:
            return (
                "Apply surgical SEARCH/REPLACE patch blocks (<<<<<<< SEARCH / ======= / >>>>>>> REPLACE) to an existing file with automatic Checkpoint.",
                schema(
                    properties: [
                        "path": strProp("Workspace-relative path of the existing file."),
                        "patch": strProp("One or more <<<<<<< SEARCH / ======= / >>>>>>> REPLACE blocks.")
                    ],
                    required: ["path", "patch"]
                )
            )
        case .applyUnifiedDiff:
            return (
                "Apply a unified diff (@@ -a,b +c,d @@) to an existing file with automatic Checkpoint.",
                schema(
                    properties: [
                        "path": strProp("Workspace-relative file path."),
                        "diff": strProp("Unified diff text containing @@ hunks.")
                    ],
                    required: ["path", "diff"]
                )
            )
        case .multiEdit:
            return (
                "Apply multiple file edits atomically in a single Checkpoint rollback unit.",
                schema(
                    properties: [
                        "edits": [
                            "type": "array",
                            "description": "Array of edit objects, each containing 'path' and either 'patch' (SEARCH/REPLACE) or 'content' (full file).",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "path": strProp("Workspace-relative file path."),
                                    "patch": strProp("Optional SEARCH/REPLACE patch for existing file."),
                                    "content": strProp("Optional full file content to write.")
                                ],
                                "required": ["path"]
                            ]
                        ]
                    ],
                    required: ["edits"]
                )
            )
        case .batchReplaceInProject:
            return (
                "Find and replace text/regex across workspace files in one atomic Checkpoint (supports dry_run).",
                schema(
                    properties: [
                        "search": strProp("Exact text or regex pattern to find."),
                        "replacement": strProp("Replacement string."),
                        "is_regex": boolProp("Treat search as regex (default false)."),
                        "glob": strProp("Optional file glob filter (e.g. 'Sources/**/*.swift')."),
                        "case_sensitive": boolProp("Case-sensitive match (default true)."),
                        "dry_run": boolProp("Preview matches without modifying files (default false)."),
                        "max_files": intProp("Max files to modify (default 25).")
                    ],
                    required: ["search", "replacement"]
                )
            )
        case .writeFile:
            return (
                "Create a new workspace file or replace a file completely with automatic Checkpoint.",
                schema(
                    properties: [
                        "path": strProp("Workspace-relative file path."),
                        "content": strProp("Complete UTF-8 text content of the file.")
                    ],
                    required: ["path", "content"]
                )
            )
        case .renameMoveFile:
            return (
                "Safely rename or move a file inside the workspace with Checkpoint protection.",
                schema(
                    properties: [
                        "from": strProp("Current workspace-relative path."),
                        "to": strProp("New workspace-relative destination path.")
                    ],
                    required: ["from", "to"]
                )
            )
        case .deleteFile:
            return (
                "Delete a file inside the workspace (checkpointed for 1-tap restore; requires approval).",
                schema(
                    properties: ["path": strProp("Workspace-relative path to delete.")],
                    required: ["path"]
                )
            )
        case .undoLastCheckpoint:
            return (
                "Restore the most recent workspace Checkpoint to undo the last agent file edit.",
                schema(properties: [:])
            )
        case .resolveMergeConflict:
            return (
                "Inspect or resolve Git merge conflict markers in a workspace file with automatic Checkpoint.",
                schema(
                    properties: [
                        "path": strProp("Workspace-relative file path."),
                        "mode": strProp("'inspect' to list conflicts, or 'resolve' to apply a choice."),
                        "choice": strProp("keep_current, keep_incoming, keep_both, or custom."),
                        "conflict_index": intProp("Optional 0-based conflict index (resolves all if omitted)."),
                        "custom_content": strProp("Replacement text when choice is 'custom'.")
                    ],
                    required: ["path"]
                )
            )
        case .saveProjectMemory:
            return (
                "Save a durable, non-secret architecture note, coding convention, or verified fix into persistent project memory for future sessions.",
                schema(
                    properties: [
                        "note": strProp("Concise fact or convention to remember (no secrets/keys/tokens)."),
                        "category": strProp("Optional tag: architecture, convention, bugfix, or preference.")
                    ],
                    required: ["note"]
                )
            )
        case .runLocalJS:
            return (
                "Execute JavaScript offline in the embedded interruptible QuickJS VM.",
                schema(properties: [
                    "path": strProp("Optional workspace-relative .js file path to run."),
                    "code": strProp("Optional inline JavaScript code snippet to execute.")
                ])
            )
        case .runLocalSQL:
            return (
                "Execute SQL statements offline in native SQLite3 (:memory: or a workspace .sqlite/.db file).",
                schema(properties: [
                    "sql": strProp("SQL script to run."),
                    "path": strProp("Optional workspace-relative .sql file to execute."),
                    "database": strProp("Optional workspace-relative SQLite file path (defaults to ':memory:').")
                ])
            )
        case .runSSHCommand:
            return (
                "Run a shell command on an uploaded temporary snapshot via connected SSH VPS.",
                schema(
                    properties: ["command": strProp("Shell command to execute on the VPS test snapshot.")],
                    required: ["command"]
                )
            )
        case .runTests:
            return (
                "Run workspace automated tests via local QuickJS/SQLite file or connected SSH VPS (auto-detects test command if omitted).",
                schema(properties: [
                    "command": strProp("Optional test command override (e.g. 'pytest -q', 'npm test', 'swift test')."),
                    "path": strProp("Optional workspace-relative local .js or .sql test file path.")
                ])
            )
        case .runProjectTests:
            return (
                "Run local QuickJS/SQLite test file or SSH VPS test suite (pytest, npm test, swift test, cargo test, go test).",
                schema(properties: [
                    "command": strProp("Optional test command override (auto-detects if omitted)."),
                    "path": strProp("Optional local .js or .sql test file path.")
                ])
            )
        case .triggerTheosBuild:
            return (
                "Trigger a Theos iOS tweak (.dylib/.deb) build and return build status and compiler diagnostics.",
                schema(properties: ["clean": strProp("Optional 'true' to request a clean server build.")])
            )
        case .gitCommit:
            return (
                "Commit workspace changes locally (or on bound VPS) with SecretGuard verification.",
                schema(
                    properties: [
                        "message": strProp("Commit message."),
                        "paths": strProp("Optional comma-separated relative paths to commit (all changed files if omitted).")
                    ],
                    required: ["message"]
                )
            )
        case .webFetchDocs:
            return (
                "Fetch public HTTPS documentation page (SSRF-guarded, 12s timeout, plain text stripped).",
                schema(
                    properties: ["url": strProp("Public https:// URL to fetch.")],
                    required: ["url"]
                )
            )
        case .webSearch:
            return (
                "Search public web documentation, SDK references, or error messages (never include secrets).",
                schema(
                    properties: [
                        "query": strProp("Search query for docs, SDKs, or error messages (never include secrets)"),
                        "max_results": intProp("Max results (1-5, default 5)")
                    ],
                    required: ["query"]
                )
            )
        case .runHTTPRequest:
            return (
                "Send an HTTP/HTTPS request to public HTTPS APIs or the local Live Server (SSRF-guarded, 12s timeout).",
                schema(
                    properties: [
                        "url": strProp("Public https:// URL or active local Live Server URL."),
                        "method": strProp("GET, POST, PUT, PATCH, DELETE, or HEAD (default GET)."),
                        "headers": strProp("Optional JSON object of request headers."),
                        "body": strProp("Optional request body string.")
                    ],
                    required: ["url"]
                )
            )
        case .mcpTool:
            return (
                "Invoke an external tool provided by an enabled HTTPS MCP server.",
                schema(properties: [:])
            )
        }
    }
}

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

public struct AgentPlanStep: Identifiable, Codable, Equatable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case pending
        case inProgress
        case done
        case failed
    }

    public let id: UUID
    public var title: String
    public var detail: String
    public var status: Status

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String = "",
        status: Status = .pending
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.status = status
    }
}

public struct AgentExecutionPlan: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var targetFiles: [String]
    public var steps: [AgentPlanStep]
    public var isApproved: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        targetFiles: [String] = [],
        steps: [AgentPlanStep],
        isApproved: Bool = false
    ) {
        self.id = id
        self.title = title
        self.targetFiles = targetFiles
        self.steps = steps
        self.isApproved = isApproved
    }

    public var completedCount: Int {
        steps.filter { $0.status == .done }.count
    }

    public var progressRatio: Double {
        guard !steps.isEmpty else { return 0 }
        return Double(completedCount) / Double(steps.count)
    }
}

public enum AgentPlanParser {
    public static func extract(from text: String) -> AgentExecutionPlan? {
        // 1. Explicit <execution_plan>...</execution_plan> block (JSON or markdown)
        if let rx = try? NSRegularExpression(pattern: #"<execution_plan\b[^>]*>([\s\S]*?)</execution_plan>"#, options: [.caseInsensitive]) {
            let ns = text as NSString
            if let m = rx.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let inner = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let jsonPlan = parseJSONPlan(inner) {
                    return jsonPlan
                }
                if let mdPlan = parseMarkdownPlan(inner, allowSingleStep: true) {
                    return mdPlan
                }
            }
        }

        // 2. Numbered task list / checklist fallback in Plan mode prose
        return parseMarkdownPlan(text, allowSingleStep: false)
    }

    public static func stripPlanTags(from text: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: #"<execution_plan\b[^>]*>[\s\S]*?</execution_plan>"#, options: [.caseInsensitive]) else {
            return text
        }
        let ns = text as NSString
        return rx.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
            .replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseJSONPlan(_ raw: String) -> AgentExecutionPlan? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            var lines = cleaned.components(separatedBy: "\n")
            if !lines.isEmpty { lines.removeFirst() }
            if let last = lines.last, last.trimmingCharacters(in: .whitespacesAndNewlines) == "```" {
                lines.removeLast()
            }
            cleaned = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = cleaned.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let title = ((dict["title"] as? String) ?? "Execution Plan").trimmingCharacters(in: .whitespacesAndNewlines)
        let files = (dict["targetFiles"] as? [String]) ?? (dict["target_files"] as? [String]) ?? []

        var parsedSteps: [AgentPlanStep] = []
        if let stepObjs = dict["steps"] as? [[String: Any]] {
            for obj in stepObjs {
                let stTitle = ((obj["title"] as? String) ?? (obj["step"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let stDetail = ((obj["detail"] as? String) ?? (obj["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !stTitle.isEmpty else { continue }
                let statusRaw = (obj["status"] as? String)?.lowercased() ?? "pending"
                let status = AgentPlanStep.Status(rawValue: statusRaw) ?? .pending
                parsedSteps.append(AgentPlanStep(title: stTitle, detail: stDetail, status: status))
            }
        } else if let stepStrings = dict["steps"] as? [String] {
            for s in stepStrings {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                parsedSteps.append(AgentPlanStep(title: trimmed))
            }
        }

        guard !parsedSteps.isEmpty else { return nil }
        return AgentExecutionPlan(
            title: title.isEmpty ? "Execution Plan" : title,
            targetFiles: files.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            steps: parsedSteps,
            isApproved: false
        )
    }

    private static func parseMarkdownPlan(_ raw: String, allowSingleStep: Bool) -> AgentExecutionPlan? {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var headingTitle: String? = nil
        var steps: [AgentPlanStep] = []

        let checklistRx = try? NSRegularExpression(pattern: #"^\s*[-*]\s*\[([ xX])\]\s+(.+)$"#)
        let numberedRx = try? NSRegularExpression(pattern: #"^\s*(\d+)[.)]\s+(.+)$"#)

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") && steps.isEmpty {
                let candidate = trimmed.drop(while: { $0 == "#" || $0 == " " }).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty { headingTitle = candidate }
                continue
            }
            let ns = line as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            if let rx = checklistRx, let m = rx.firstMatch(in: line, range: fullRange) {
                let check = ns.substring(with: m.range(at: 1)).lowercased()
                let content = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty {
                    let (t, d) = splitTitleDetail(content)
                    steps.append(AgentPlanStep(title: t, detail: d, status: check == "x" ? .done : .pending))
                }
            } else if let rx = numberedRx, let m = rx.firstMatch(in: line, range: fullRange) {
                let content = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty {
                    let (t, d) = splitTitleDetail(content)
                    steps.append(AgentPlanStep(title: t, detail: d, status: .pending))
                }
            }
        }

        let minSteps = allowSingleStep ? 1 : 2
        guard steps.count >= minSteps else { return nil }

        // Extract backticked file paths mentioned in the plan
        var files: [String] = []
        var seen: Set<String> = []
        if let fileRx = try? NSRegularExpression(pattern: #"`([A-Za-z0-9_\-./]+\.[A-Za-z0-9]{1,8})`"#) {
            let ns = raw as NSString
            for m in fileRx.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
                let p = ns.substring(with: m.range(at: 1))
                if AgentFilePatchEngine.isSafeRelativePath(p), seen.insert(p).inserted {
                    files.append(p)
                }
            }
        }

        return AgentExecutionPlan(
            title: headingTitle ?? "Execution Plan",
            targetFiles: files,
            steps: Array(steps.prefix(20)),
            isApproved: false
        )
    }

    private static func splitTitleDetail(_ raw: String) -> (String, String) {
        let stripped = raw.replacingOccurrences(of: "**", with: "")
        if let colonRange = stripped.range(of: ": ") {
            let left = String(stripped[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(stripped[colonRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty && left.count <= 80 && !right.isEmpty {
                return (left, right)
            }
        }
        return (stripped, "")
    }
}

// MARK: - 7. Lightweight Inline Tool Step for Persisted Chat Messages

public struct AgentInlineToolStep: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var toolName: String
    public var summary: String
    public var statusRaw: String
    public var detail: String
    public var durationMs: Int?

    public init(
        id: UUID = UUID(),
        toolName: String,
        summary: String,
        statusRaw: String,
        detail: String = "",
        durationMs: Int? = nil
    ) {
        self.id = id
        self.toolName = toolName
        self.summary = summary
        self.statusRaw = statusRaw
        self.detail = detail
        self.durationMs = durationMs
    }
}

// MARK: - 8. Hunk-Level Interactive Diff Engine

public struct DiffHunk: Identifiable, Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Equatable, Sendable {
        case pending
        case accepted
        case rejected
    }

    public let id: UUID
    public let index: Int
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    public let lines: [String]
    public var decision: Decision

    public init(
        id: UUID = UUID(),
        index: Int,
        oldStart: Int,
        oldCount: Int,
        newStart: Int,
        newCount: Int,
        lines: [String],
        decision: Decision = .pending
    ) {
        self.id = id
        self.index = index
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.lines = lines
        self.decision = decision
    }

    public var header: String {
        "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"
    }

    public var addedCount: Int {
        lines.filter { $0.hasPrefix("+") }.count
    }

    public var removedCount: Int {
        lines.filter { $0.hasPrefix("-") }.count
    }
}

public enum HunkDiffEngine {
    private enum EditOp {
        case equal(oldIdx: Int, newIdx: Int, line: String)
        case delete(oldIdx: Int, line: String)
        case insert(newIdx: Int, line: String)
    }

    private static func splitLogicalLines(_ text: String) -> (lines: [String], hadTrailingNewline: Bool, usesCRLF: Bool) {
        guard !text.isEmpty else { return ([], false, false) }
        let usesCRLF = text.contains("\r\n") && !text.replacingOccurrences(of: "\r\n", with: "").contains("\n")
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let hadTrailingNL = normalized.hasSuffix("\n")
        if hadTrailingNL {
            normalized.removeLast()
        }
        if normalized.isEmpty {
            return (hadTrailingNL ? [""] : [], hadTrailingNL, usesCRLF)
        }
        return (normalized.components(separatedBy: "\n"), hadTrailingNL, usesCRLF)
    }

    public static func computeHunks(oldText: String, newText: String, contextLines: Int = 3) -> [DiffHunk] {
        guard oldText != newText else { return [] }
        let ctx = max(0, contextLines)
        let oldSplit = splitLogicalLines(oldText)
        let newSplit = splitLogicalLines(newText)
        let oldLines = oldSplit.lines
        let newLines = newSplit.lines
        if oldLines == newLines {
            guard oldSplit.hadTrailingNewline != newSplit.hadTrailingNewline, !oldLines.isEmpty else {
                return []
            }
            let lastIdx = oldLines.count - 1
            let startIdx = max(0, lastIdx - ctx)
            var hunkLines: [String] = []
            if startIdx < lastIdx {
                for i in startIdx..<lastIdx {
                    hunkLines.append(" " + oldLines[i])
                }
            }
            hunkLines.append("-" + oldLines[lastIdx])
            hunkLines.append("+" + newLines[lastIdx])
            let count = oldLines.count - startIdx
            return [DiffHunk(
                index: 0,
                oldStart: startIdx + 1,
                oldCount: count,
                newStart: startIdx + 1,
                newCount: count,
                lines: hunkLines,
                decision: .pending
            )]
        }

        let ops = computeEditOps(oldLines: oldLines, newLines: newLines)

        // Identify indices of all non-equal operations
        var changeIndices: [Int] = []
        for (idx, op) in ops.enumerated() {
            if case .equal = op { continue }
            changeIndices.append(idx)
        }
        guard !changeIndices.isEmpty else { return [] }

        // Partition changes into non-overlapping hunk windows separated by > 2 * ctx equal ops
        var ranges: [(start: Int, end: Int)] = []
        var curStart = max(0, changeIndices[0] - ctx)
        var curEnd = min(ops.count - 1, changeIndices[0] + ctx)

        for ci in changeIndices.dropFirst() {
            let nextStart = max(0, ci - ctx)
            let nextEnd = min(ops.count - 1, ci + ctx)
            if nextStart <= curEnd + 1 {
                curEnd = max(curEnd, nextEnd)
            } else {
                ranges.append((curStart, curEnd))
                curStart = nextStart
                curEnd = nextEnd
            }
        }
        ranges.append((curStart, curEnd))

        var hunks: [DiffHunk] = []
        for (hunkIndex, range) in ranges.enumerated() {
            var hunkLines: [String] = []
            var oldCount = 0
            var newCount = 0
            var firstOldIdx: Int? = nil
            var firstNewIdx: Int? = nil

            for opIdx in range.start...range.end {
                switch ops[opIdx] {
                case .equal(let oIdx, let nIdx, let line):
                    if firstOldIdx == nil { firstOldIdx = oIdx }
                    if firstNewIdx == nil { firstNewIdx = nIdx }
                    oldCount += 1
                    newCount += 1
                    hunkLines.append(" " + line)
                case .delete(let oIdx, let line):
                    if firstOldIdx == nil { firstOldIdx = oIdx }
                    oldCount += 1
                    hunkLines.append("-" + line)
                case .insert(let nIdx, let line):
                    if firstNewIdx == nil { firstNewIdx = nIdx }
                    newCount += 1
                    hunkLines.append("+" + line)
                }
            }

            // Compute exact 1-based anchor positions even for pure-insert or pure-delete hunks with 0 context
            let resolvedOldStart: Int
            if let o = firstOldIdx {
                resolvedOldStart = o + 1
            } else {
                resolvedOldStart = countOldLinesBefore(opIndex: range.start, in: ops) + 1
            }

            let resolvedNewStart: Int
            if let n = firstNewIdx {
                resolvedNewStart = n + 1
            } else {
                resolvedNewStart = countNewLinesBefore(opIndex: range.start, in: ops) + 1
            }

            hunks.append(DiffHunk(
                index: hunkIndex,
                oldStart: resolvedOldStart,
                oldCount: oldCount,
                newStart: resolvedNewStart,
                newCount: newCount,
                lines: hunkLines,
                decision: .pending
            ))
        }

        return hunks
    }

    public static func apply(
        hunks: [DiffHunk],
        to oldText: String,
        targetHadTrailingNewline: Bool? = nil
    ) -> String {
        let accepted = hunks
            .filter { $0.decision == .accepted }
            .sorted { lhs, rhs in
                if lhs.oldStart != rhs.oldStart { return lhs.oldStart < rhs.oldStart }
                return lhs.index < rhs.index
            }
        guard !accepted.isEmpty else {
            return oldText
        }

        let oldSplit = splitLogicalLines(oldText)
        let oldLines = oldSplit.lines
        var resultLines: [String] = []
        resultLines.reserveCapacity(oldLines.count + 16)

        var cursor = 0
        for hunk in accepted {
            let targetStart = max(0, min(oldLines.count, hunk.oldStart - 1))
            guard targetStart >= cursor else {
                continue
            }
            if targetStart > cursor {
                resultLines.append(contentsOf: oldLines[cursor..<targetStart])
            }
            for diffLine in hunk.lines {
                guard let prefix = diffLine.first else { continue }
                let body = String(diffLine.dropFirst())
                if prefix == " " || prefix == "+" {
                    resultLines.append(body)
                }
            }
            cursor = min(oldLines.count, targetStart + max(0, hunk.oldCount))
        }

        if cursor < oldLines.count {
            resultLines.append(contentsOf: oldLines[cursor..<oldLines.count])
        }

        if resultLines.isEmpty {
            return ""
        }
        let newline = oldSplit.usesCRLF ? "\r\n" : "\n"
        var joined = resultLines.joined(separator: newline)
        let shouldAppendTrailingNewline: Bool
        if oldText.isEmpty, let targetHadTrailingNewline {
            shouldAppendTrailingNewline = targetHadTrailingNewline
        } else if let targetHadTrailingNewline, accepted.count == hunks.count {
            shouldAppendTrailingNewline = targetHadTrailingNewline
        } else {
            shouldAppendTrailingNewline = oldSplit.hadTrailingNewline
        }
        if shouldAppendTrailingNewline {
            joined.append(newline)
        }
        return joined
    }

    private static func countOldLinesBefore(opIndex: Int, in ops: [EditOp]) -> Int {
        var count = 0
        for i in 0..<min(opIndex, ops.count) {
            switch ops[i] {
            case .equal, .delete: count += 1
            case .insert: break
            }
        }
        return count
    }

    private static func countNewLinesBefore(opIndex: Int, in ops: [EditOp]) -> Int {
        var count = 0
        for i in 0..<min(opIndex, ops.count) {
            switch ops[i] {
            case .equal, .insert: count += 1
            case .delete: break
            }
        }
        return count
    }

    private static func computeEditOps(oldLines: [String], newLines: [String]) -> [EditOp] {
        var ops: [EditOp] = []
        var head = 0
        let minCount = min(oldLines.count, newLines.count)
        while head < minCount && oldLines[head] == newLines[head] {
            ops.append(.equal(oldIdx: head, newIdx: head, line: oldLines[head]))
            head += 1
        }

        var tail = 0
        while tail < (minCount - head)
            && oldLines[oldLines.count - 1 - tail] == newLines[newLines.count - 1 - tail] {
            tail += 1
        }

        let oldMidCount = oldLines.count - head - tail
        let newMidCount = newLines.count - head - tail

        if oldMidCount == 0 {
            for j in 0..<newMidCount {
                ops.append(.insert(newIdx: head + j, line: newLines[head + j]))
            }
        } else if newMidCount == 0 {
            for i in 0..<oldMidCount {
                ops.append(.delete(oldIdx: head + i, line: oldLines[head + i]))
            }
        } else if oldMidCount <= 1_200_000 / max(1, newMidCount) {
            let m = oldMidCount
            let n = newMidCount
            var directions = [UInt8](repeating: 0, count: m * n)
            var below = [Int](repeating: 0, count: n + 1)
            var row = below

            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if oldLines[head + i] == newLines[head + j] {
                        row[j] = below[j + 1] + 1
                        directions[i * n + j] = 0
                    } else if below[j] >= row[j + 1] {
                        row[j] = below[j]
                        directions[i * n + j] = 1
                    } else {
                        row[j] = row[j + 1]
                        directions[i * n + j] = 2
                    }
                }
                swap(&row, &below)
            }

            var i = 0
            var j = 0
            while i < m || j < n {
                if i < m && j < n && directions[i * n + j] == 0 {
                    ops.append(.equal(oldIdx: head + i, newIdx: head + j, line: oldLines[head + i]))
                    i += 1
                    j += 1
                } else if i < m && (j == n || directions[i * n + j] == 1) {
                    ops.append(.delete(oldIdx: head + i, line: oldLines[head + i]))
                    i += 1
                } else {
                    ops.append(.insert(newIdx: head + j, line: newLines[head + j]))
                    j += 1
                }
            }
        } else {
            // Bounded fallback for very large diverging files
            for i in 0..<oldMidCount {
                ops.append(.delete(oldIdx: head + i, line: oldLines[head + i]))
            }
            for j in 0..<newMidCount {
                ops.append(.insert(newIdx: head + j, line: newLines[head + j]))
            }
        }

        if tail > 0 {
            let oldTailStart = oldLines.count - tail
            let newTailStart = newLines.count - tail
            for k in 0..<tail {
                ops.append(.equal(oldIdx: oldTailStart + k, newIdx: newTailStart + k, line: oldLines[oldTailStart + k]))
            }
        }

        return ops
    }
}

// MARK: - 9. Smart Multi-Model Router (Business-Isolated Guard)

public enum SmartModelRouter {
    public enum RouteIntent: String, Codable, Equatable, Sendable {
        case fastLookupOrCompact
        case deepCoding
        case crossModelReview
    }

    public struct ProfileCandidate: Equatable, Sendable {
        public let id: UUID
        public let presetID: String
        public let modelID: String
        public let isBusinessIsolated: Bool
        public let isReady: Bool
        public let isFast: Bool

        public init(
            id: UUID,
            presetID: String,
            modelID: String,
            isBusinessIsolated: Bool,
            isReady: Bool,
            isFast: Bool
        ) {
            self.id = id
            self.presetID = presetID
            self.modelID = modelID
            self.isBusinessIsolated = isBusinessIsolated
            self.isReady = isReady
            self.isFast = isFast
        }
    }

    public static func selectProfile(
        intent: RouteIntent,
        active: ProfileCandidate,
        all: [ProfileCandidate],
        preferredFastID: UUID? = nil,
        preferredStrongID: UUID? = nil
    ) -> UUID {
        // Hard privacy invariant: NEVER route data away from a Business-isolated workspace!
        if active.isBusinessIsolated {
            return active.id
        }

        let eligible = all.filter { $0.isReady && !$0.isBusinessIsolated }

        switch intent {
        case .fastLookupOrCompact:
            if let preferredFastID, eligible.contains(where: { $0.id == preferredFastID }) {
                return preferredFastID
            }
            if active.isFast && active.isReady {
                return active.id
            }
            if let fast = eligible.first(where: { $0.isFast }) {
                return fast.id
            }
            return active.id

        case .deepCoding:
            if let preferredStrongID, eligible.contains(where: { $0.id == preferredStrongID }) {
                return preferredStrongID
            }
            if !active.isFast && active.isReady {
                return active.id
            }
            if let strong = eligible.first(where: { !$0.isFast }) {
                return strong.id
            }
            return active.id

        case .crossModelReview:
            let others = eligible.filter { $0.id != active.id }
            // Prefer strong model from a different provider/preset first
            if let diffProviderStrong = others.first(where: { $0.presetID != active.presetID && !$0.isFast }) {
                return diffProviderStrong.id
            }
            if let diffProviderAny = others.first(where: { $0.presetID != active.presetID }) {
                return diffProviderAny.id
            }
            if let diffModelStrong = others.first(where: { $0.modelID.lowercased() != active.modelID.lowercased() && !$0.isFast }) {
                return diffModelStrong.id
            }
            if let diffModelAny = others.first(where: { $0.modelID.lowercased() != active.modelID.lowercased() }) {
                return diffModelAny.id
            }
            return active.id
        }
    }
}

// MARK: - 10. Queued Prompt Model

public struct QueuedAgentPrompt: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let mode: AgentChatMode
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        text: String,
        mode: AgentChatMode = .agent,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.mode = mode
        self.createdAt = createdAt
    }
}

// MARK: - 11. Chat Session History Policy & Hygiene (Pure Foundation)

public struct ChatSessionHistoryEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let workspacePath: String?
    public let isPinned: Bool
    public let updatedAt: Date
    public let messageRoles: [String]

    public init(
        id: UUID,
        workspacePath: String?,
        isPinned: Bool = false,
        updatedAt: Date = Date(),
        messageRoles: [String]
    ) {
        self.id = id
        self.workspacePath = workspacePath
        self.isPinned = isPinned
        self.updatedAt = updatedAt
        self.messageRoles = messageRoles
    }
}

public struct ChatMessageFingerprint: Equatable, Sendable {
    public let id: UUID
    public let roleRaw: String
    public let text: String

    public init(id: UUID, roleRaw: String, text: String) {
        self.id = id
        self.roleRaw = roleRaw
        self.text = text
    }
}

public enum ChatSessionHistoryCore {
    /// Strict >= 1 user message rule: a session only qualifies for History, persistence,
    /// or Markdown export when it contains at least one `.user` role message.
    /// Empty drafts and `.system`-only announcements (e.g. model refresh notices) are excluded.
    public static func hasAtLeastOneUserMessage(roles: [String]) -> Bool {
        roles.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "user" }
    }

    /// Evaluates history eligibility using live `activeRoles` when `entry.id == activeSessionID`.
    public static func isHistoryEligible(
        entry: ChatSessionHistoryEntry,
        activeSessionID: UUID?,
        activeRoles: [String]
    ) -> Bool {
        let liveRoles = (entry.id == activeSessionID) ? activeRoles : entry.messageRoles
        return hasAtLeastOneUserMessage(roles: liveRoles)
    }

    /// Returns only history-eligible (>= 1 user message) sessions sorted pinned-first, then newest `updatedAt`.
    public static func filterHistoryEligible(
        _ entries: [ChatSessionHistoryEntry],
        activeSessionID: UUID?,
        activeRoles: [String]
    ) -> [ChatSessionHistoryEntry] {
        entries
            .filter { isHistoryEligible(entry: $0, activeSessionID: activeSessionID, activeRoles: activeRoles) }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    /// Prunes all 0-user-message drafts/ghosts (including legacy `workspacePath == nil` ghosts)
    /// and enforces per-project & global history caps without evicting real chats due to empty drafts.
    public static func pruneForPersistence(
        _ entries: [ChatSessionHistoryEntry],
        activeSessionID: UUID?,
        activeRoles: [String],
        maxPerProject: Int = 15,
        maxTotal: Int = 60,
        canonicalizePath: (String) -> String = { $0 }
    ) -> [UUID] {
        let eligible = filterHistoryEligible(
            entries,
            activeSessionID: activeSessionID,
            activeRoles: activeRoles
        )
        var perProjectCounts: [String: Int] = [:]
        var keptIDs: [UUID] = []
        let safePerProject = max(1, maxPerProject)
        let safeTotal = max(1, maxTotal)
        for entry in eligible {
            let bucket: String
            if let ws = entry.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines), !ws.isEmpty {
                bucket = canonicalizePath(ws)
            } else {
                bucket = "__global__"
            }
            let count = perProjectCounts[bucket, default: 0]
            let isActive = (entry.id == activeSessionID)
            if isActive || entry.isPinned || (count < safePerProject && keptIDs.count < safeTotal) {
                keptIDs.append(entry.id)
                perProjectCounts[bucket] = count + 1
            }
        }
        return keptIDs
    }

    /// Returns `true` only when conversation messages materially changed (count, IDs, roles, or text),
    /// ensuring viewing/switching sessions or app backgrounding never scrambles `updatedAt`.
    public static func didMessagesChange(
        previous: [ChatMessageFingerprint],
        current: [ChatMessageFingerprint]
    ) -> Bool {
        previous != current
    }

    /// Derives a concise title from the first non-empty user message text.
    public static func defaultTitle(
        fromUserTexts texts: [String],
        fallback: String = "Phiên mới"
    ) -> String {
        for raw in texts {
            let collapsed = raw
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !collapsed.isEmpty {
                return String(collapsed.prefix(34))
            }
        }
        return fallback
    }
}

// MARK: - 10. Structured Multi-Turn Protocol, Context Governor & Autonomous Resilience (v9.17)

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
        forceCompact: Bool = false
    ) -> OptimizationResult {
        var working = turns
        var didPrune = false
        var didCompact = false

        var usage = measure(
            systemPrompt: systemPrompt,
            turns: working,
            modelID: modelID,
            explicitWindowTokens: explicitWindowTokens
        )

        // Stage 1: Prune bulky earlier tool results at >= 65%
        if (forceCompact || usage.usageRatio >= 0.65) && working.count > 4 {
            let protectedStart = max(0, working.count - 4)
            for idx in 0..<protectedStart where !working[idx].toolResults.isEmpty {
                var modified = false
                let stubbedResults = working[idx].toolResults.map { res -> AgentToolResultPayload in
                    guard res.output.count > 1200 else { return res }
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
        if (forceCompact || usage.usageRatio >= 0.85) && working.count > 5 {
            // Find safe split index near `working.count - 4` that never strands a `toolResults` user turn without its preceding assistant `toolCalls`
            var splitIdx = max(1, working.count - 4)
            while splitIdx > 1 && working[splitIdx].role == "user" && !working[splitIdx].toolResults.isEmpty {
                splitIdx -= 1
            }
            while splitIdx > 1 && working[splitIdx].role == "assistant" {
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
