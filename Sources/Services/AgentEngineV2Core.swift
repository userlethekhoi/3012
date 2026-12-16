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

public struct AgentNativeToolCall: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let argumentsJSON: String

    public init(id: String = UUID().uuidString, name: String, argumentsJSON: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }

    public func toInvocation() -> AgentToolInvocation? {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let kind = AgentToolKind(rawValue: normalizedName) else {
            return nil
        }

        var args: [String: String] = [:]
        let trimmedJSON = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedJSON.isEmpty,
           let data = trimmedJSON.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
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
            "custom_content", "body", "code", "sql", "command"
        ]
        let rawBody = bodyKeys.lazy.compactMap { args[$0] }.first ?? ""

        return AgentToolInvocation(tool: kind, arguments: args, rawBody: rawBody)
    }
}

public enum AgentStreamChunk: Equatable, Sendable {
    case text(String)
    case thinking(String)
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
                "Search for an exact or case-insensitive text substring across workspace files.",
                schema(
                    properties: [
                        "query": strProp("Text query to search for."),
                        "directory": strProp("Optional subdirectory prefix to scope search.")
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
                "Show recent local Git commit history.",
                schema(properties: ["limit": intProp("Maximum commits to return (default 15).")])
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
                "Run workspace automated tests (auto-detects test command if omitted).",
                schema(properties: ["command": strProp("Optional test command override (e.g. 'pytest -q', 'npm test').")])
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
        modelID: String
    ) -> AgentContextUsage {
        var total = systemPrompt.isEmpty ? 0 : estimateTokens(systemPrompt)
        for turn in turns {
            total += estimateTokens(turn.text) + 4
        }
        return AgentContextUsage(usedTokens: total, windowTokens: contextWindowTokens(for: modelID))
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
