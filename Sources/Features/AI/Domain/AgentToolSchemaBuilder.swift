import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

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
                schema(properties: [
                    "directory": strProp("Optional relative subdirectory (empty for workspace root)."),
                    "offset": intProp("Zero-based offset in sorted accessible files. Follow next_offset for further pages."),
                    "limit": intProp("Files per page, 1 to 200 (default 200).")
                ])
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
                "Find declarations, callers and sample file:line references. Use exact spelling for references.",
                schema(
                    properties: [
                        "symbol": strProp("Function, class, struct, or identifier name to locate."),
                        "include_references": boolProp("Include lexical references (default true)."),
                        "max_references": intProp("Sample size 1–24, default 12, up to three per file.")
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
