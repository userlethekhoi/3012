import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

/// 4-level user-controlled permission matrix for the On-Device Autonomous AI Agent.
/// The agent never silently acts beyond the level explicitly chosen by the user.
public enum AgentPermissionLevel: Int, Codable, CaseIterable, Identifiable, Sendable {
    /// Level 0: Inspect-only. Agent can list/read/search files & git status/diff; all writes & commands are denied.
    case readOnly = 0
    /// Level 1 (Default): Agent can read/search workspace, but MUST request explicit user approval before every write, delete, or command.
    case askEveryAction = 1
    /// Level 2: Agent can read/search & safely patch/write workspace files (with automatic Checkpoint), but asks before delete or running commands.
    case workspaceSafeAuto = 2
    /// Level 3: Autonomous loop (read -> edit -> local JS / safe SSH test) within workspace guardrails. Destructive shell commands & sensitive paths still require approval or are blocked.
    case fullAutoGuardrailed = 3

    public var id: Int { rawValue }

    public var shortBadge: String {
        switch self {
        case .readOnly: return "L0 Read"
        case .askEveryAction: return "L1 Ask"
        case .workspaceSafeAuto: return "L2 Safe"
        case .fullAutoGuardrailed: return "L3 Auto"
        }
    }

    public var symbol: String {
        switch self {
        case .readOnly: return "eye.fill"
        case .askEveryAction: return "hand.raised.fill"
        case .workspaceSafeAuto: return "checkmark.shield.fill"
        case .fullAutoGuardrailed: return "checkmark.shield.fill"
        }
    }

    public func title(isVietnamese: Bool) -> String {
        switch self {
        case .readOnly:
            return isVietnamese ? "Mức 0: Chỉ đọc (Plan)" : "Level 0: Read-Only (Plan)"
        case .askEveryAction:
            return isVietnamese ? "Mức 1: Hỏi mỗi thao tác (Mặc định)" : "Level 1: Ask Every Action (Default)"
        case .workspaceSafeAuto:
            return isVietnamese ? "Mức 2: Tự sửa an toàn (Có Checkpoint)" : "Level 2: Workspace Safe Auto (Checkpointed)"
        case .fullAutoGuardrailed:
            return isVietnamese ? "Mức 3: Tự động đầy đủ + Hàng rào" : "Level 3: Full Auto + Guardrails"
        }
    }

    public func detail(isVietnamese: Bool) -> String {
        switch self {
        case .readOnly:
            return isVietnamese
                ? "Chỉ cho AI đọc file, tìm code, xem Git diff. Chặn mọi ghi/xóa/chạy lệnh."
                : "Allows reading, searching, and Git inspection only. Blocks all edits and commands."
        case .askEveryAction:
            return isVietnamese
                ? "AI được đọc/tìm file, nhưng luôn dừng lại xin bạn duyệt trước khi sửa, xóa hoặc chạy lệnh."
                : "Reads workspace freely, pauses for explicit user approval before every edit, delete, or command."
        case .workspaceSafeAuto:
            return isVietnamese
                ? "Tự động sửa/tạo file trong workspace kèm Checkpoint 1 chạm hoàn tác; vẫn hỏi khi xóa file hoặc chạy lệnh."
                : "Auto-writes/patches workspace files with automatic Checkpoint rollback; still asks before delete or commands."
        case .fullAutoGuardrailed:
            return isVietnamese
                ? "Tự lặp Đọc → Sửa → Chạy JS/Test an toàn tối đa N bước; luôn chặn file bí mật (.env/key) và lệnh phá hủy."
                : "Runs bounded Read → Edit → JS/Safe Test loop; blocks secrets (.env/keys) and gates destructive commands."
        }
    }
}

/// Structured on-device tools available to the Autonomous Agent inside the active workspace.
public enum AgentToolKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    // Read / Inspect
    case listFiles = "list_files"
    case readFile = "read_file"
    case readMultipleFiles = "read_multiple_files"
    case searchCode = "search_code"
    case grepRegex = "grep_regex"
    case semanticSearch = "semantic_search"
    case findSymbol = "find_symbol"
    case getFileOutline = "get_file_outline"
    case getDiagnostics = "get_diagnostics"
    case getConsoleLogs = "get_console_logs"
    case inspectLivePreview = "inspect_live_preview"
    case inspectBuildErrors = "inspect_build_errors"
    case gitStatus = "git_status"
    case gitDiff = "git_diff"
    case gitLog = "git_log"
    case gitLogAndBranch = "git_log_and_branch"
    case updateAgentTodo = "update_agent_todo"
    case delegateExplore = "delegate_explore"

    // Write / Mutate
    case patchFile = "patch_file"
    case applyUnifiedDiff = "apply_unified_diff"
    case multiEdit = "multi_edit"
    case batchReplaceInProject = "batch_replace_in_project"
    case writeFile = "write_file"
    case renameMoveFile = "rename_move_file"
    case deleteFile = "delete_file"
    case undoLastCheckpoint = "undo_last_checkpoint"
    case resolveMergeConflict = "resolve_merge_conflict"
    case saveProjectMemory = "save_project_memory"

    // Run / Verify / Web
    case runLocalJS = "run_local_js"
    case runLocalSQL = "run_local_sql"
    case runSSHCommand = "run_ssh_command"
    case runTests = "run_tests"
    case runProjectTests = "run_project_tests"
    case triggerTheosBuild = "trigger_theos_build"
    case gitCommit = "git_commit"
    case webFetchDocs = "web_fetch_docs"
    case webSearch = "web_search"
    case runHTTPRequest = "run_http_request"
    case mcpTool = "mcp_tool"

    public var id: String { rawValue }

    public var isReadOnly: Bool {
        switch self {
        case .listFiles, .readFile, .readMultipleFiles, .searchCode, .grepRegex,
             .semanticSearch, .findSymbol, .getFileOutline,
             .getDiagnostics, .getConsoleLogs, .inspectLivePreview, .inspectBuildErrors,
             .gitStatus, .gitDiff, .gitLog, .gitLogAndBranch, .updateAgentTodo, .delegateExplore:
            return true
        case .patchFile, .applyUnifiedDiff, .multiEdit, .batchReplaceInProject,
             .writeFile, .renameMoveFile, .deleteFile, .undoLastCheckpoint, .resolveMergeConflict,
             .saveProjectMemory,
             .runLocalJS, .runLocalSQL, .runSSHCommand, .runTests, .runProjectTests,
             .triggerTheosBuild, .gitCommit, .webFetchDocs, .webSearch, .runHTTPRequest, .mcpTool:
            return false
        }
    }

    public var isFileMutation: Bool {
        switch self {
        case .patchFile, .applyUnifiedDiff, .multiEdit, .batchReplaceInProject,
             .writeFile, .renameMoveFile, .deleteFile, .undoLastCheckpoint, .resolveMergeConflict:
            return true
        default:
            return false
        }
    }

    public var isDestructive: Bool {
        switch self {
        case .deleteFile, .renameMoveFile, .gitCommit, .runSSHCommand:
            return true
        default:
            return false
        }
    }

    public var isCommandExecution: Bool {
        switch self {
        case .runLocalJS, .runLocalSQL, .runSSHCommand, .runTests, .runProjectTests, .triggerTheosBuild:
            return true
        default:
            return false
        }
    }

    public var symbol: String {
        switch self {
        case .listFiles: return "folder"
        case .readFile: return "doc.text"
        case .readMultipleFiles: return "doc.on.doc"
        case .searchCode: return "magnifyingglass"
        case .grepRegex: return "text.magnifyingglass"
        case .semanticSearch: return "text.magnifyingglass"
        case .findSymbol: return "function"
        case .getFileOutline: return "list.bullet.indent"
        case .getDiagnostics: return "exclamationmark.triangle"
        case .getConsoleLogs: return "text.alignleft"
        case .inspectLivePreview: return "safari"
        case .inspectBuildErrors: return "exclamationmark.triangle"
        case .gitStatus: return "arrow.triangle.branch"
        case .gitDiff: return "plus.forwardslash.minus"
        case .gitLog: return "clock.arrow.circlepath"
        case .gitLogAndBranch: return "arrow.triangle.branch"
        case .updateAgentTodo: return "checklist"
        case .delegateExplore: return "sparkles.rectangle.stack"
        case .patchFile: return "square.and.pencil"
        case .applyUnifiedDiff: return "doc.badge.plus"
        case .multiEdit: return "doc.on.doc"
        case .batchReplaceInProject: return "arrow.2.squarepath"
        case .writeFile: return "square.and.pencil"
        case .renameMoveFile: return "arrow.left.arrow.right"
        case .deleteFile: return "trash"
        case .undoLastCheckpoint: return "arrow.uturn.backward"
        case .resolveMergeConflict: return "arrow.triangle.merge"
        case .saveProjectMemory: return "brain.head.profile"
        case .runLocalJS: return "play.circle"
        case .runLocalSQL: return "cylinder.split.1x2"
        case .runSSHCommand: return "terminal"
        case .runTests: return "checkmark.circle"
        case .runProjectTests: return "checkmark.circle"
        case .triggerTheosBuild: return "hammer"
        case .gitCommit: return "checkmark.seal"
        case .webFetchDocs: return "globe"
        case .webSearch: return "globe"
        case .runHTTPRequest: return "network"
        case .mcpTool: return "puzzlepiece.extension"
        }
    }

    public var displayName: String {
        localizedName(isVietnamese: false)
    }

    public func localizedName(isVietnamese: Bool) -> String {
        switch self {
        case .listFiles: return isVietnamese ? "Liệt kê file" : "List Files"
        case .readFile: return isVietnamese ? "Đọc file" : "Read File"
        case .readMultipleFiles: return isVietnamese ? "Đọc nhiều file" : "Read Multiple Files"
        case .searchCode: return isVietnamese ? "Tìm trong code" : "Search Code"
        case .grepRegex: return isVietnamese ? "Tìm kiếm Regex" : "Regex Grep"
        case .semanticSearch: return isVietnamese ? "Tìm ngữ nghĩa" : "Semantic Search"
        case .findSymbol: return isVietnamese ? "Tìm symbol & caller" : "Find Symbol"
        case .getFileOutline: return isVietnamese ? "Cấu trúc file (Outline)" : "Get File Outline"
        case .getDiagnostics: return isVietnamese ? "Kiểm tra lỗi syntax" : "Get Diagnostics"
        case .getConsoleLogs: return isVietnamese ? "Xem log Console" : "Get Console Logs"
        case .inspectLivePreview: return isVietnamese ? "Kiểm tra Live Preview" : "Inspect Live Preview"
        case .inspectBuildErrors: return isVietnamese ? "Kiểm tra lỗi Build" : "Inspect Build Errors"
        case .gitStatus: return isVietnamese ? "Trạng thái Git" : "Git Status"
        case .gitDiff: return isVietnamese ? "Xem Git Diff" : "Git Diff"
        case .gitLog: return isVietnamese ? "Lịch sử Git" : "Git Log"
        case .gitLogAndBranch: return isVietnamese ? "Nhánh & lịch sử Git" : "Git Log & Branch"
        case .updateAgentTodo: return isVietnamese ? "Cập nhật checklist" : "Update Agent Todo"
        case .delegateExplore: return isVietnamese ? "Phân tích nhanh (Sub-Agent)" : "Delegate Explore"
        case .patchFile: return isVietnamese ? "Vá file (Patch)" : "Patch File"
        case .applyUnifiedDiff: return isVietnamese ? "Áp dụng Unified Diff" : "Apply Unified Diff"
        case .multiEdit: return isVietnamese ? "Sửa nhiều file" : "Multi-File Edit"
        case .batchReplaceInProject: return isVietnamese ? "Thay thế hàng loạt" : "Batch Replace in Project"
        case .writeFile: return isVietnamese ? "Ghi file" : "Write File"
        case .renameMoveFile: return isVietnamese ? "Đổi tên / Di chuyển file" : "Rename / Move File"
        case .deleteFile: return isVietnamese ? "Xóa file" : "Delete File"
        case .undoLastCheckpoint: return isVietnamese ? "Hoàn tác Checkpoint" : "Undo Last Checkpoint"
        case .resolveMergeConflict: return isVietnamese ? "Giải quyết Merge Conflict" : "Resolve Merge Conflict"
        case .saveProjectMemory: return isVietnamese ? "Lưu trí nhớ dự án" : "Save Project Memory"
        case .runLocalJS: return isVietnamese ? "Chạy JS cục bộ" : "Run Local JS"
        case .runLocalSQL: return isVietnamese ? "Chạy SQLite cục bộ" : "Run Local SQL"
        case .runSSHCommand: return isVietnamese ? "Chạy lệnh SSH VPS" : "Run SSH Command"
        case .runTests: return isVietnamese ? "Chạy Test" : "Run Tests"
        case .runProjectTests: return isVietnamese ? "Chạy kiểm thử dự án" : "Run Project Tests"
        case .triggerTheosBuild: return isVietnamese ? "Build Theos (.deb/.dylib)" : "Trigger Theos Build"
        case .gitCommit: return isVietnamese ? "Commit Git" : "Git Commit"
        case .webFetchDocs: return isVietnamese ? "Tải tài liệu HTTPS" : "Fetch HTTPS Docs"
        case .webSearch: return isVietnamese ? "Tìm kiếm Web" : "Web Search"
        case .runHTTPRequest: return isVietnamese ? "Gửi yêu cầu HTTP" : "Run HTTP Request"
        case .mcpTool: return "MCP Tool"
        }
    }

    public var riskSummary: String {
        switch self {
        case .webSearch:
            return "Search public web documentation & references"
        case .webFetchDocs:
            return "Fetch a public HTTPS documentation page"
        case .runHTTPRequest:
            return "Send an HTTP/HTTPS request to public APIs or Live Server"
        case .mcpTool:
            return "Invoke an external tool on an enabled MCP server"
        case .deleteFile:
            return "Delete a workspace file (checkpointed)"
        case .renameMoveFile:
            return "Rename or move a workspace file (checkpointed)"
        case .gitCommit:
            return "Create a Git commit in the workspace"
        case .runSSHCommand, .runTests, .runProjectTests, .triggerTheosBuild:
            return "Execute build or test commands"
        case .runLocalJS, .runLocalSQL:
            return "Execute code locally inside the sandboxed VM"
        case .patchFile, .applyUnifiedDiff, .multiEdit, .batchReplaceInProject,
             .writeFile, .undoLastCheckpoint, .resolveMergeConflict:
            return "Modify workspace files with automatic checkpoint"
        case .listFiles, .readFile, .readMultipleFiles, .searchCode, .grepRegex,
             .semanticSearch, .findSymbol, .getFileOutline,
             .getDiagnostics, .getConsoleLogs, .inspectLivePreview, .inspectBuildErrors,
             .gitStatus, .gitDiff, .gitLog, .gitLogAndBranch, .updateAgentTodo, .delegateExplore:
            return "Read-only workspace inspection"
        case .saveProjectMemory:
            return "Save a non-secret workspace convention or finding to project memory"
        }
    }
}

public struct AgentToolInvocation: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let tool: AgentToolKind
    public let arguments: [String: String]
    public let rawBody: String

    public init(
        id: UUID = UUID(),
        tool: AgentToolKind,
        arguments: [String: String],
        rawBody: String = ""
    ) {
        self.id = id
        self.tool = tool
        self.arguments = arguments
        self.rawBody = rawBody
    }

    public var targetSummary: String {
        if tool == .mcpTool {
            if let qualified = arguments["qualified_name"], !qualified.isEmpty {
                return qualified
            }
            if let toolName = arguments["tool_name"], !toolName.isEmpty {
                return toolName
            }
        }
        if tool == .renameMoveFile {
            let src = arguments["from"] ?? arguments["source"] ?? arguments["path"] ?? ""
            let dst = arguments["to"] ?? arguments["destination"] ?? arguments["new_path"] ?? ""
            if !src.isEmpty || !dst.isEmpty {
                return "\(src) → \(dst)"
            }
        }
        if tool == .runHTTPRequest {
            let method = (arguments["method"] ?? "GET").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let url = (arguments["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !url.isEmpty {
                return "\(method.isEmpty ? "GET" : method) \(String(url.prefix(70)))"
            }
        }
        if tool == .grepRegex, let pattern = arguments["pattern"], !pattern.isEmpty {
            if let glob = arguments["glob"], !glob.isEmpty {
                return "/\(String(pattern.prefix(48)))/ (\(String(glob.prefix(24))))"
            }
            return "/\(String(pattern.prefix(64)))/"
        }
        if tool == .readMultipleFiles, let rawPaths = arguments["paths"], !rawPaths.isEmpty {
            let parsed = OnDeviceAgentPolicyEvaluator.parsePathList(from: rawPaths)
            if !parsed.isEmpty {
                let head = parsed.prefix(2).joined(separator: ", ")
                return parsed.count > 2 ? "\(parsed.count) files: \(head)…" : head
            }
        }
        if tool == .batchReplaceInProject, let search = arguments["search"], !search.isEmpty {
            let rep = arguments["replacement"] ?? ""
            let dry = (arguments["dry_run"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
            return "\"\(String(search.prefix(26)))\" → \"\(String(rep.prefix(26)))\"\(dry ? " [dry-run]" : "")"
        }
        if tool == .resolveMergeConflict, let path = arguments["path"], !path.isEmpty {
            let mode = (arguments["mode"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let choice = (arguments["choice"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let tag = !choice.isEmpty ? choice : (mode.isEmpty ? "inspect" : mode)
            return "\(path) (\(tag))"
        }
        if tool == .undoLastCheckpoint {
            return "Rollback latest checkpoint"
        }
        if tool == .inspectLivePreview {
            return "Live Preview F12"
        }
        if tool == .inspectBuildErrors {
            return "Build Diagnostics"
        }
        if tool == .delegateExplore {
            let q = (arguments["question"] ?? arguments["query"] ?? rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return q.isEmpty ? "Explore codebase" : String(q.prefix(70))
        }
        if tool == .saveProjectMemory {
            let note = (arguments["note"] ?? arguments["content"] ?? rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return note.isEmpty ? "Save project memory" : String(note.prefix(70))
        }
        if tool == .gitLogAndBranch {
            return "git branch & log"
        }
        if tool == .updateAgentTodo {
            return "Agent Checklist"
        }
        if tool == .webSearch, let query = arguments["query"], !query.isEmpty {
            return "\"\(String(query.prefix(70)))\""
        }
        if let path = arguments["path"], !path.isEmpty {
            return path
        }
        if let url = arguments["url"], !url.isEmpty {
            return String(url.prefix(80))
        }
        if let symbol = arguments["symbol"], !symbol.isEmpty {
            return symbol
        }
        if let query = arguments["query"], !query.isEmpty {
            return "\"\(query)\""
        }
        if let cmd = arguments["command"], !cmd.isEmpty {
            return String(cmd.prefix(80))
        }
        if let msg = arguments["message"], !msg.isEmpty {
            return String(msg.prefix(70))
        }
        if let sql = arguments["sql"], !sql.isEmpty {
            let single = sql.replacingOccurrences(of: "\n", with: " ")
            return String(single.prefix(70))
        }
        if let dir = arguments["directory"], !dir.isEmpty {
            return dir
        }
        return tool.rawValue
    }
}

public enum AgentPermissionDecision: Equatable, Sendable {
    case allow
    case requireApproval(reason: String)
    case deny(reason: String)
}

/// Deterministic security & permission evaluator for every on-device agent tool call.
public enum OnDeviceAgentPolicyEvaluator {
    private static let dangerousCommandPatterns: [String] = [
        #"(^|\s|;|&|\|)rm\s+-[a-zA-Z]*[rf][a-zA-Z]*\s+(/|~|\$HOME|\*|\.\.)"#,
        #"(^|\s|;|&|\|)rm\s+--no-preserve-root"#,
        #"(^|\s|;|&|\|)mkfs(\.[a-z0-9]+)?\b"#,
        #"(^|\s|;|&|\|)dd\s+if="#,
        #":\(\)\s*\{\s*:\|:\s*&\s*\}\s*;:"#,
        #"(^|\s|;|&|\|)(shutdown|reboot|poweroff|halt)\b"#,
        #"git\s+push\s+[^\n]*(--force|-f\b)"#,
        #"git\s+reset\s+--hard\b"#,
        #"chmod\s+-R\s+777\s+/"#,
        #"(curl|wget)\s+[^\n]*\|\s*(ba)?sh\b"#,
        #">\s*/dev/(sd|nvme|disk)"#
    ]

    public static func isDangerousShellCommand(_ rawCommand: String) -> Bool {
        let normalized = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }
        for pattern in dangerousCommandPatterns {
            if normalized.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        }
        return false
    }

    /// SSRF defense for `web_fetch_docs`: strictly requires public HTTPS URLs and blocks loopback,
    /// RFC 1918 private networks, link-local / cloud metadata, ULA IPv6, and local/internal hostnames.
    public static func isSafePublicHTTPSURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(" "),
              !trimmed.contains("\\"),
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              let rawHost = components.host,
              !rawHost.isEmpty else {
            return false
        }
        if let port = components.port, port != 443 {
            return false
        }

        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }

        // Block known local/internal hostnames
        let blockedExactHosts: Set<String> = [
            "localhost",
            "localhost.localdomain",
            "ip6-localhost",
            "ip6-loopback",
            "metadata",
            "metadata.goog",
            "metadata.google.internal",
            "instance-data",
            "kubernetes",
            "kubernetes.default",
            "kubernetes.default.svc"
        ]
        if blockedExactHosts.contains(host) {
            return false
        }
        let blockedSuffixes = [
            ".localhost",
            ".local",
            ".internal",
            ".localdomain",
            ".home.arpa",
            ".lan",
            ".intranet",
            ".kubernetes",
            ".corp",
            ".localnet"
        ]
        if blockedSuffixes.contains(where: { host.hasSuffix($0) }) {
            return false
        }

        // Check IPv6 literal
        if host.contains(":") {
            guard let groups = parseIPv6(host) else { return false }
            return !isPrivateOrReservedIPv6(groups)
        }

        // Check obscured / standard IPv4 literals
        if looksLikeNumericHost(host) {
            guard let octets = parseStrictIPv4(host) else {
                // Reject octal, hex, decimal-integer, or shorthand IPv4 encodings (e.g. 0x7f000001, 2130706433, 127.1)
                return false
            }
            return !isPrivateOrReservedIPv4(octets)
        }

        // Public DNS hostname must contain at least one dot, valid labels, and an alphabetic TLD
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return false }
            if label.hasPrefix("-") || label.hasSuffix("-") { return false }
            for scalar in label.unicodeScalars {
                let ok = (scalar.value >= 97 && scalar.value <= 122)
                    || (scalar.value >= 48 && scalar.value <= 57)
                    || scalar == "-"
                if !ok { return false }
            }
        }
        guard tld.unicodeScalars.contains(where: { $0.value >= 97 && $0.value <= 122 }) else {
            return false
        }
        return true
    }

    private static func looksLikeNumericHost(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        for part in parts {
            guard !part.isEmpty else { return true }
            let s = String(part)
            if s.hasPrefix("0x") {
                let hexDigits = s.dropFirst(2)
                if hexDigits.isEmpty || !hexDigits.allSatisfy({ $0.isHexDigit }) {
                    return false
                }
            } else if !s.allSatisfy({ $0.isNumber }) {
                return false
            }
        }
        return true
    }

    private static func parseStrictIPv4(_ host: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var vals: [UInt8] = []
        vals.reserveCapacity(4)
        for part in parts {
            let s = String(part)
            // Reject octal-like leading zeros (e.g. "0177")
            if s.count > 1 && s.hasPrefix("0") { return nil }
            guard let v = UInt8(s) else { return nil }
            vals.append(v)
        }
        return (vals[0], vals[1], vals[2], vals[3])
    }

    private static func isPrivateOrReservedIPv4(_ ip: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
        let (a, b, c, _) = ip
        if a == 0 { return true }                            // 0.0.0.0/8
        if a == 10 { return true }                           // 10.0.0.0/8
        if a == 100 && (64...127).contains(b) { return true } // 100.64.0.0/10 CGNAT
        if a == 127 { return true }                          // 127.0.0.0/8 loopback
        if a == 169 && b == 254 { return true }              // 169.254.0.0/16 link-local / IMDS
        if a == 172 && (16...31).contains(b) { return true } // 172.16.0.0/12
        if a == 192 && b == 0 && (c == 0 || c == 2) { return true }
        if a == 192 && b == 88 && c == 99 { return true }    // 192.88.99.0/24 6to4 relay
        if a == 192 && b == 168 { return true }              // 192.168.0.0/16
        if a == 198 && (b == 18 || b == 19) { return true }  // 198.18.0.0/15 benchmark
        if a == 198 && b == 51 && c == 100 { return true }   // 198.51.100.0/24 TEST-NET-2
        if a == 203 && b == 0 && c == 113 { return true }    // 203.0.113.0/24 TEST-NET-3
        if a >= 224 { return true }                          // multicast + reserved + broadcast
        return false
    }

    private static func parseIPv6(_ raw: String) -> [UInt16]? {
        // Strip zone index if present (e.g. fe80::1%en0)
        let host = raw.split(separator: "%", maxSplits: 1).first.map(String.init) ?? raw
        let halves = host.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }

        func parsePart(_ part: String) -> [UInt16]? {
            guard !part.isEmpty else { return [] }
            let tokens = part.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            var out: [UInt16] = []
            for (idx, tok) in tokens.enumerated() {
                if tok.contains(".") {
                    guard idx == tokens.count - 1, let v4 = parseStrictIPv4(tok) else { return nil }
                    out.append((UInt16(v4.0) << 8) | UInt16(v4.1))
                    out.append((UInt16(v4.2) << 8) | UInt16(v4.3))
                } else {
                    guard !tok.isEmpty, tok.count <= 4, let val = UInt16(tok, radix: 16) else { return nil }
                    out.append(val)
                }
            }
            return out
        }

        if halves.count == 1 {
            guard let full = parsePart(halves[0]), full.count == 8 else { return nil }
            return full
        }
        guard let left = parsePart(halves[0]), let right = parsePart(halves[1]) else { return nil }
        let missing = 8 - (left.count + right.count)
        guard missing >= 1 else { return nil }
        return left + Array(repeating: UInt16(0), count: missing) + right
    }

    private static func isPrivateOrReservedIPv6(_ g: [UInt16]) -> Bool {
        guard g.count == 8 else { return true }
        // :: (unspecified) and ::1 (loopback)
        if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0 && g[6] == 0 && (g[7] == 0 || g[7] == 1) {
            return true
        }
        // IPv4-mapped ::ffff:a.b.c.d
        if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0xffff {
            let v4 = (UInt8(g[6] >> 8), UInt8(g[6] & 0xff), UInt8(g[7] >> 8), UInt8(g[7] & 0xff))
            return isPrivateOrReservedIPv4(v4)
        }
        // IPv4-translated ::ffff:0:a.b.c.d (RFC 2765)
        if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0xffff && g[5] == 0 {
            return true
        }
        // IPv4-compatible ::a.b.c.d
        if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0 {
            let v4 = (UInt8(g[6] >> 8), UInt8(g[6] & 0xff), UInt8(g[7] >> 8), UInt8(g[7] & 0xff))
            return isPrivateOrReservedIPv4(v4)
        }
        // NAT64 64:ff9b::/96 (RFC 6052 Well-Known Prefix — inspect embedded IPv4 so IPv6-only iOS cellular carriers work!)
        // and 64:ff9b:1::/48 (RFC 8215 Local-Use NAT64 — always blocked)
        if g[0] == 0x0064 && g[1] == 0xff9b {
            if g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0 {
                let v4 = (UInt8(g[6] >> 8), UInt8(g[6] & 0xff), UInt8(g[7] >> 8), UInt8(g[7] & 0xff))
                return isPrivateOrReservedIPv4(v4)
            }
            if g[2] == 0x0001 { return true }
        }
        // Teredo 2001:0000::/32
        if g[0] == 0x2001 && g[1] == 0x0000 { return true }
        // 6to4 2002::/16
        if g[0] == 0x2002 { return true }
        // fc00::/7 Unique Local Address (fc00..fdff)
        if (g[0] & 0xfe00) == 0xfc00 { return true }
        // fe80::/10 Link-Local (fe80..febf)
        if (g[0] & 0xffc0) == 0xfe80 { return true }
        // fec0::/10 deprecated site-local
        if (g[0] & 0xffc0) == 0xfec0 { return true }
        // ff00::/8 Multicast
        if (g[0] & 0xff00) == 0xff00 { return true }
        // 100::/64 Discard-Only
        if g[0] == 0x0100 && g[1] == 0 && g[2] == 0 && g[3] == 0 { return true }
        // 2001:db8::/32 Documentation
        if g[0] == 0x2001 && g[1] == 0x0db8 { return true }
        return false
    }

    /// Parses a JSON string array (e.g. `["a.swift","b.swift:1-40"]`) or comma/newline-separated path list.
    public static func parsePathList(from raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            var out: [String] = []
            for item in arr {
                if let s = item as? String {
                    let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { out.append(clean) }
                } else if let obj = item as? [String: Any], let p = obj["path"] as? String {
                    let clean = p.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { out.append(clean) }
                }
            }
            return out
        }
        return trimmed
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Splits an optional `:start-end` or `:line` suffix from a path spec like `Sources/App.swift:10-60`.
    public static func splitPathAndLineRange(_ spec: String) -> (path: String, startLine: Int?, endLine: Int?) {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colonIdx = trimmed.lastIndex(of: ":") else {
            return (trimmed, nil, nil)
        }
        let suffix = String(trimmed[trimmed.index(after: colonIdx)...])
        let basePath = String(trimmed[..<colonIdx])
        guard !basePath.isEmpty, !suffix.isEmpty else {
            return (trimmed, nil, nil)
        }
        if let dashIdx = suffix.firstIndex(of: "-") {
            let sPart = String(suffix[..<dashIdx])
            let ePart = String(suffix[suffix.index(after: dashIdx)...])
            if let s = Int(sPart), let e = Int(ePart), s >= 1, e >= s {
                return (basePath, s, e)
            }
            if let s = Int(sPart), ePart.isEmpty, s >= 1 {
                return (basePath, s, nil)
            }
        } else if let line = Int(suffix), line >= 1 {
            return (basePath, line, line)
        }
        return (trimmed, nil, nil)
    }

    private static func validateWorkspacePath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !AgentFilePatchEngine.isSafeRelativePath(trimmed) {
            return "Path outside workspace rejected: \(trimmed)"
        }
        if AgentContextSecretGuard.isSensitivePath(trimmed) {
            return "Sensitive credential/key file blocked by SecretGuard: \(trimmed)"
        }
        return nil
    }

    private static func validateGlobPattern(_ rawGlob: String) -> String? {
        let trimmed = rawGlob.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("\0") {
            return "Unsafe glob pattern rejected: \(trimmed)"
        }
        let rawSubPatterns = trimmed.split(separator: ",", omittingEmptySubsequences: false)
        for rawSub in rawSubPatterns {
            let sub = String(rawSub).trimmingCharacters(in: .whitespacesAndNewlines)
            if sub.isEmpty {
                return "Empty glob sub-pattern rejected: \(trimmed)"
            }
            if sub.hasPrefix("/") || sub.contains("\\") || sub.contains("\0") {
                return "Unsafe glob pattern rejected: \(trimmed)"
            }
            let segments = sub.split(separator: "/").map(String.init)
            for seg in segments {
                if seg == ".." {
                    return "Path traversal glob rejected: \(trimmed)"
                }
                let low = seg.lowercased()
                if low == ".env" || low.hasPrefix(".env.") || low == ".ssh" || low == ".aws"
                    || low.hasSuffix(".pem") || low.hasSuffix(".key") || low.hasSuffix(".p12") || low.hasSuffix(".p8")
                    || low == "credentials.json" || low == "secrets.json" {
                    return "Sensitive glob pattern blocked by SecretGuard: \(trimmed)"
                }
            }
            if AgentContextSecretGuard.isSensitivePath(sub) {
                return "Sensitive glob pattern blocked by SecretGuard: \(trimmed)"
            }
        }
        return nil
    }

    public static func decision(
        for invocation: AgentToolInvocation,
        level: AgentPermissionLevel,
        sessionAllowedTools: Set<AgentToolKind> = [],
        mcpReadOnlyHint: Bool? = nil,
        mcpDestructiveHint: Bool = false,
        allowedLiveServerPort: Int? = nil
    ) -> AgentPermissionDecision {
        evaluate(
            invocation: invocation,
            level: level,
            sessionAllowedTools: sessionAllowedTools,
            mcpReadOnlyHint: mcpReadOnlyHint,
            mcpDestructiveHint: mcpDestructiveHint,
            allowedLiveServerPort: allowedLiveServerPort
        )
    }

    public static func evaluate(
        invocation: AgentToolInvocation,
        level: AgentPermissionLevel,
        sessionAllowedTools: Set<AgentToolKind> = [],
        mcpReadOnlyHint: Bool? = nil,
        mcpDestructiveHint: Bool = false,
        allowedLiveServerPort: Int? = nil
    ) -> AgentPermissionDecision {
        // Remote MCP tool policy (never subject to local workspace path validation; fail-closed unless authoritative readOnlyHint is provided)
        if invocation.tool == .mcpTool {
            let effectiveReadOnly = mcpReadOnlyHint ?? false
            let effectiveDestructive = !effectiveReadOnly && (mcpReadOnlyHint == nil ? true : mcpDestructiveHint)
            let label = invocation.arguments["qualified_name"] ?? invocation.arguments["tool_name"] ?? invocation.tool.rawValue
            switch level {
            case .readOnly:
                return .deny(reason: "Permission Level 0 (Read-Only) blocks external MCP tool '\(label)'.")
            case .askEveryAction:
                if effectiveReadOnly {
                    return .allow
                }
                if !effectiveDestructive && sessionAllowedTools.contains(.mcpTool) {
                    return .allow
                }
                return .requireApproval(reason: "Level 1 requires confirmation for MCP tool '\(label)'.")
            case .workspaceSafeAuto:
                if effectiveReadOnly {
                    return .allow
                }
                if !effectiveDestructive && sessionAllowedTools.contains(.mcpTool) {
                    return .allow
                }
                return .requireApproval(reason: "Mutating MCP tool '\(label)' requires approval at Level 2.")
            case .fullAutoGuardrailed:
                if effectiveDestructive {
                    return .requireApproval(reason: "Destructive or unverified external MCP tool '\(label)' requires explicit confirmation even at Level 3.")
                }
                return .allow
            }
        }

        // Hard safety invariants that apply at EVERY permission level
        let pathKeys = ["path", "from", "to", "source", "destination", "new_path"]
        for key in pathKeys {
            if let rawVal = invocation.arguments[key], !rawVal.isEmpty,
               let error = validateWorkspacePath(rawVal) {
                return .deny(reason: error)
            }
        }

        if invocation.tool == .readMultipleFiles || invocation.tool == .gitCommit {
            let rawPaths = invocation.arguments["paths"] ?? (invocation.tool == .readMultipleFiles ? invocation.rawBody : "")
            if !rawPaths.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let specs = parsePathList(from: rawPaths)
                for spec in specs {
                    let parsed = (invocation.tool == .readMultipleFiles)
                        ? splitPathAndLineRange(spec).path
                        : spec
                    if let error = validateWorkspacePath(parsed) {
                        return .deny(reason: error)
                    }
                }
            }
        }

        if let rawGlob = invocation.arguments["glob"], !rawGlob.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let error = validateGlobPattern(rawGlob) {
            return .deny(reason: error)
        }

        if let rawDB = invocation.arguments["database"], !rawDB.isEmpty {
            let trimmedDB = rawDB.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedDB != ":memory:" {
                if let error = validateWorkspacePath(trimmedDB) {
                    return .deny(reason: error)
                }
            }
        }

        if invocation.tool == .multiEdit {
            let rawEdits = invocation.arguments["edits"] ?? invocation.rawBody
            if let data = rawEdits.data(using: .utf8),
               let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for item in items {
                    if let p = item["path"] as? String, !p.isEmpty,
                       let error = validateWorkspacePath(p) {
                        return .deny(reason: error)
                    }
                }
            }
        }

        if let rawDir = invocation.arguments["directory"], !rawDir.isEmpty {
            let trimmed = rawDir.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != "." && trimmed != "/" {
                if !AgentFilePatchEngine.isSafeRelativePath(trimmed) {
                    return .deny(reason: "Directory outside workspace rejected: \(trimmed)")
                }
                if AgentContextSecretGuard.isSensitivePath(trimmed) {
                    return .deny(reason: "Sensitive directory blocked by SecretGuard: \(trimmed)")
                }
            }
        }

        if invocation.tool == .webFetchDocs {
            let rawURL = invocation.arguments["url"] ?? ""
            if !isSafePublicHTTPSURL(rawURL) {
                return .deny(reason: "Blocked unsafe or non-public HTTPS URL (SSRF guard): \(rawURL)")
            }
        }

        if invocation.tool == .webSearch {
            let rawQuery = (invocation.arguments["query"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if rawQuery.isEmpty {
                return .deny(reason: "web_search requires a non-empty 'query' argument.")
            }
            if AIWebSearchCore.containsSecretLikeToken(rawQuery) {
                return .deny(reason: "Web search query appears to contain a secret or credential.")
            }
            switch level {
            case .readOnly:
                return .deny(reason: "Web search is disabled at Level 0 (Read-Only).")
            case .askEveryAction:
                if sessionAllowedTools.contains(.webSearch) {
                    return .allow
                }
                return .requireApproval(reason: "Level 1 requires confirmation for web search '\(invocation.targetSummary)'.")
            case .workspaceSafeAuto:
                if sessionAllowedTools.contains(.webSearch) {
                    return .allow
                }
                return .requireApproval(reason: "Web search '\(invocation.targetSummary)' requires approval at Level 2.")
            case .fullAutoGuardrailed:
                return .allow
            }
        }

        if invocation.tool == .runHTTPRequest {
            let rawURL = invocation.arguments["url"] ?? ""
            if !AgentToolkitV3Core.isAllowedAgentHTTPURL(rawURL, allowedLiveServerPort: allowedLiveServerPort) {
                return .deny(reason: "Blocked unsafe HTTP URL (SSRF guard): \(rawURL)")
            }
            let rawMethod = (invocation.arguments["method"] ?? "GET")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            let method = rawMethod.isEmpty ? "GET" : rawMethod
            let allowedMethods: Set<String> = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"]
            if !allowedMethods.contains(method) {
                return .deny(reason: "Unsupported HTTP method: \(method)")
            }
        }

        if invocation.tool == .delegateExplore {
            let question = (invocation.arguments["question"] ?? invocation.arguments["query"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if question.isEmpty {
                return .deny(reason: "delegate_explore requires a non-empty 'question' argument.")
            }
            if let rawFocus = invocation.arguments["focus_files"], !rawFocus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for spec in parsePathList(from: rawFocus) {
                    let parsedPath = splitPathAndLineRange(spec).path
                    if let error = validateWorkspacePath(parsedPath) {
                        return .deny(reason: error)
                    }
                }
            }
        }

        if invocation.tool == .saveProjectMemory {
            let note = (invocation.arguments["note"] ?? invocation.arguments["content"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if note.isEmpty {
                return .deny(reason: "save_project_memory requires a non-empty 'note' argument.")
            }
            if AIWebSearchCore.containsSecretLikeToken(note) {
                return .deny(reason: "Project memory note appears to contain a secret or credential and was blocked.")
            }
        }

        if invocation.tool == .batchReplaceInProject {
            let search = (invocation.arguments["search"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if search.isEmpty {
                return .deny(reason: "batch_replace_in_project requires a non-empty 'search' pattern.")
            }
        }

        if invocation.tool == .runSSHCommand || invocation.tool == .runTests || invocation.tool == .runProjectTests {
            let cmd = invocation.arguments["command"] ?? invocation.rawBody
            if isDangerousShellCommand(cmd) {
                if level == .readOnly {
                    return .deny(reason: "Read-Only mode blocks command execution.")
                }
                return .requireApproval(reason: "High-risk shell command detected — explicit approval required.")
            }
        }

        // Read-only tools (and read-only modes of batch_replace / resolve_merge_conflict) are allowed across all 4 levels
        if invocation.tool.isReadOnly {
            return .allow
        }
        if invocation.tool == .delegateExplore {
            let question = (invocation.arguments["question"] ?? invocation.arguments["query"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if question.isEmpty {
                return .deny(reason: "delegate_explore requires a non-empty 'question' argument.")
            }
            if let rawFocus = invocation.arguments["focus_files"], !rawFocus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for spec in parsePathList(from: rawFocus) {
                    let parsedPath = splitPathAndLineRange(spec).path
                    if let error = validateWorkspacePath(parsedPath) {
                        return .deny(reason: error)
                    }
                }
            }
        }

        if invocation.tool == .saveProjectMemory {
            let note = (invocation.arguments["note"] ?? invocation.arguments["content"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if note.isEmpty {
                return .deny(reason: "save_project_memory requires a non-empty 'note' argument.")
            }
            if AIWebSearchCore.containsSecretLikeToken(note) {
                return .deny(reason: "Project memory note appears to contain a secret or credential and was blocked.")
            }
        }

        if invocation.tool == .batchReplaceInProject {
            let dryRun = (invocation.arguments["dry_run"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if dryRun == "true" || dryRun == "1" {
                return .allow
            }
        }
        if invocation.tool == .resolveMergeConflict {
            let mode = (invocation.arguments["mode"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let choice = (invocation.arguments["choice"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if mode == "inspect" || (mode.isEmpty && choice.isEmpty) {
                return .allow
            }
        }

        let httpMethodIsReadOnly: Bool
        if invocation.tool == .runHTTPRequest {
            let rawMethod = (invocation.arguments["method"] ?? "GET").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            httpMethodIsReadOnly = rawMethod.isEmpty || rawMethod == "GET" || rawMethod == "HEAD"
        } else {
            httpMethodIsReadOnly = false
        }

        // Evaluate mutation / command / web tools against the 4-level matrix
        switch level {
        case .readOnly:
            return .deny(reason: "Permission Level 0 (Read-Only) blocks '\(invocation.tool.rawValue)'.")

        case .askEveryAction:
            if invocation.tool == .runHTTPRequest {
                if httpMethodIsReadOnly && sessionAllowedTools.contains(.runHTTPRequest) {
                    return .allow
                }
                return .requireApproval(reason: "Level 1 requires confirmation for HTTP request '\(invocation.targetSummary)'.")
            }
            if sessionAllowedTools.contains(invocation.tool)
                && invocation.tool != .deleteFile
                && invocation.tool != .gitCommit {
                return .allow
            }
            return .requireApproval(reason: "Level 1 requires confirmation for '\(invocation.tool.rawValue)'.")

        case .workspaceSafeAuto:
            switch invocation.tool {
            case .patchFile, .applyUnifiedDiff, .multiEdit, .batchReplaceInProject,
                 .writeFile, .undoLastCheckpoint, .resolveMergeConflict, .saveProjectMemory:
                return .allow
            case .deleteFile:
                return .requireApproval(reason: "Deleting files always requires approval at Level 2.")
            case .renameMoveFile:
                return .requireApproval(reason: "Renaming/moving files requires approval at Level 2.")
            case .gitCommit:
                return .requireApproval(reason: "Git commit requires approval at Level 2.")
            case .runHTTPRequest:
                if httpMethodIsReadOnly && sessionAllowedTools.contains(.runHTTPRequest) {
                    return .allow
                }
                return .requireApproval(reason: "Executing HTTP request '\(invocation.targetSummary)' requires approval at Level 2.")
            case .runLocalJS, .runLocalSQL, .runSSHCommand, .runTests, .runProjectTests, .triggerTheosBuild, .webFetchDocs:
                if sessionAllowedTools.contains(invocation.tool) {
                    return .allow
                }
                return .requireApproval(reason: "Executing '\(invocation.tool.rawValue)' requires approval at Level 2.")
            default:
                return .allow
            }

        case .fullAutoGuardrailed:
            if invocation.tool == .deleteFile && !sessionAllowedTools.contains(.deleteFile) {
                return .requireApproval(reason: "File deletion requires confirmation even at Level 3.")
            }
            if invocation.tool == .gitCommit && !sessionAllowedTools.contains(.gitCommit) {
                return .requireApproval(reason: "Git commit requires confirmation even at Level 3.")
            }
            return .allow
        }
    }
}

/// Parses `<agent_tool name="...">...</agent_tool>` blocks emitted by the Autonomous Agent.
/// Uses a quote-aware opening tag scanner so `>` inside quoted attribute values never breaks parsing.
public enum OnDeviceAgentToolParser {
    public struct ParseResult: Equatable, Sendable {
        public let cleanedText: String
        public let invocations: [AgentToolInvocation]
    }

    private struct RawTagMatch {
        let fullRange: Range<String.Index>
        let attrString: String
        let rawInnerBody: String
    }

    public static func extract(from rawResponse: String) -> ParseResult {
        let tagMatches = scanAgentToolTags(in: rawResponse)
        guard !tagMatches.isEmpty else {
            return ParseResult(cleanedText: rawResponse, invocations: [])
        }

        var invocations: [AgentToolInvocation] = []
        var removalRanges: [Range<String.Index>] = []

        for match in tagMatches {
            let attrs = parseTagAttributes(match.attrString)
            let rawToolName = (attrs["name"] ?? attrs["tool"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()

            var mergedArgs = attrs
            mergedArgs.removeValue(forKey: "name")
            mergedArgs.removeValue(forKey: "tool")

            let unwrappedBody = unwrapOuterNewlinesAndFence(match.rawInnerBody)
            let resolvedFromAttr = AgentToolKind(rawValue: rawToolName)

            // NEVER JSON-decode raw file/code/command body when path or command attribute is already provided.
            // This prevents JSON files like `package.json` from hijacking `path` / `content`.
            let skipJSONBodyDecode: Bool
            if let attrKind = resolvedFromAttr {
                switch attrKind {
                case .writeFile, .patchFile, .applyUnifiedDiff, .resolveMergeConflict, .runLocalJS, .runLocalSQL, .runSSHCommand, .runTests, .runProjectTests:
                    let hasPath = !(mergedArgs["path"]?.isEmpty ?? true)
                    let hasCommand = !(mergedArgs["command"]?.isEmpty ?? true)
                    skipJSONBodyDecode = hasPath || hasCommand
                default:
                    skipJSONBodyDecode = false
                }
            } else {
                skipJSONBodyDecode = false
            }

            if !skipJSONBodyDecode {
                let jsonCandidate = unwrappedBody.trimmingCharacters(in: .whitespacesAndNewlines)
                if jsonCandidate.hasPrefix("{"),
                   let data = jsonCandidate.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    for (k, v) in obj {
                        if let s = v as? String {
                            mergedArgs[k] = s
                        } else {
                            #if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
                            if let n = v as? NSNumber {
                                if CFGetTypeID(n) == CFBooleanGetTypeID() {
                                    mergedArgs[k] = n.boolValue ? "true" : "false"
                                } else {
                                    mergedArgs[k] = n.stringValue
                                }
                            } else if JSONSerialization.isValidJSONObject(v),
                                      let nestedData = try? JSONSerialization.data(withJSONObject: v, options: []),
                                      let nestedStr = String(data: nestedData, encoding: .utf8) {
                                mergedArgs[k] = nestedStr
                            }
                            #else
                            if let b = v as? Bool {
                                mergedArgs[k] = b ? "true" : "false"
                            } else if let n = v as? NSNumber {
                                mergedArgs[k] = n.stringValue
                            } else if let i = v as? Int {
                                mergedArgs[k] = String(i)
                            } else if let d = v as? Double {
                                mergedArgs[k] = String(d)
                            } else if JSONSerialization.isValidJSONObject(v),
                                      let nestedData = try? JSONSerialization.data(withJSONObject: v, options: []),
                                      let nestedStr = String(data: nestedData, encoding: .utf8) {
                                mergedArgs[k] = nestedStr
                            }
                            #endif
                        }
                    }
                }
            }

            let resolvedName = (rawToolName.isEmpty ? (mergedArgs["tool"] ?? mergedArgs["name"] ?? "") : rawToolName).lowercased()
            let isPrefixedMCP = resolvedName.hasPrefix("mcp__")
            let resolvedToolKind = isPrefixedMCP ? AgentToolKind.mcpTool : AgentToolKind(rawValue: resolvedName)
            guard let toolKind = resolvedToolKind else {
                continue
            }
            if isPrefixedMCP || toolKind == .mcpTool {
                // Strip any model-supplied hint overrides; caller must supply authoritative hints from MCPToolDescriptor.
                for key in Array(mergedArgs.keys) {
                    let lowerKey = key.lowercased()
                    if lowerKey == "read_only_hint" || lowerKey == "destructive_hint" {
                        mergedArgs.removeValue(forKey: key)
                    }
                }
                if isPrefixedMCP {
                    let originalQualified = (attrs["name"] ?? attrs["tool"] ?? resolvedName)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    mergedArgs["qualified_name"] = originalQualified
                }
                let jsonBody = unwrappedBody.trimmingCharacters(in: .whitespacesAndNewlines)
                if mergedArgs["arguments_json"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                    mergedArgs["arguments_json"] = jsonBody.hasPrefix("{") ? jsonBody : "{}"
                }
                invocations.append(AgentToolInvocation(tool: .mcpTool, arguments: mergedArgs, rawBody: unwrappedBody))
                removalRanges.append(match.fullRange)
                continue
            }

            // Support raw content/patch/diff/command/sql/edits/todos/paths directly in tag body preserving indentation
            if toolKind == .writeFile && mergedArgs["content"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["content"] = unwrappedBody
            } else if toolKind == .patchFile && mergedArgs["patch"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["patch"] = unwrappedBody
            } else if toolKind == .applyUnifiedDiff && mergedArgs["diff"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["diff"] = unwrappedBody
            } else if toolKind == .multiEdit && mergedArgs["edits"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["edits"] = unwrappedBody
            } else if toolKind == .updateAgentTodo && mergedArgs["todos"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["todos"] = unwrappedBody
            } else if toolKind == .readMultipleFiles && mergedArgs["paths"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["paths"] = unwrappedBody
            } else if toolKind == .runLocalJS && mergedArgs["code"] == nil && mergedArgs["path"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["code"] = unwrappedBody
            } else if toolKind == .runLocalSQL && mergedArgs["sql"] == nil && mergedArgs["path"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["sql"] = unwrappedBody
            } else if toolKind == .runSSHCommand && mergedArgs["command"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["command"] = unwrappedBody
            } else if (toolKind == .runTests || toolKind == .runProjectTests) && mergedArgs["command"] == nil && mergedArgs["path"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["command"] = unwrappedBody
            } else if toolKind == .webSearch && mergedArgs["query"] == nil && !unwrappedBody.isEmpty {
                mergedArgs["query"] = unwrappedBody
            }

            invocations.append(AgentToolInvocation(tool: toolKind, arguments: mergedArgs, rawBody: unwrappedBody))
            removalRanges.append(match.fullRange)
        }

        var cleaned = rawResponse
        for range in removalRanges.reversed() {
            cleaned.replaceSubrange(range, with: "")
        }
        let finalText = cleaned
            .replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ParseResult(cleanedText: finalText, invocations: invocations)
    }

    private static func scanAgentToolTags(in text: String) -> [RawTagMatch] {
        var results: [RawTagMatch] = []
        var cursor = text.startIndex

        while cursor < text.endIndex {
            guard let openRange = text.range(of: "<agent_tool", options: [.caseInsensitive], range: cursor..<text.endIndex) else {
                break
            }
            let afterTagName = openRange.upperBound
            if afterTagName < text.endIndex {
                let boundary = text[afterTagName]
                let isValidBoundary = boundary == ">" || boundary == " " || boundary == "\t" || boundary == "\n" || boundary == "\r" || boundary == "\r\n" || boundary == "/"
                if !isValidBoundary {
                    cursor = afterTagName
                    continue
                }
            }

            // Quote-aware scan for the closing '>' of the opening tag
            var scanIdx = afterTagName
            var activeQuote: Character? = nil
            var escaped = false
            var openCloseIdx: String.Index? = nil

            while scanIdx < text.endIndex {
                let ch = text[scanIdx]
                if let q = activeQuote {
                    if escaped {
                        escaped = false
                    } else if ch == "\\" {
                        escaped = true
                    } else if ch == q {
                        activeQuote = nil
                    }
                } else {
                    if ch == "\"" || ch == "'" {
                        activeQuote = ch
                    } else if ch == ">" {
                        openCloseIdx = scanIdx
                        break
                    }
                }
                scanIdx = text.index(after: scanIdx)
            }

            guard let gtIdx = openCloseIdx else {
                break
            }

            let attrString = String(text[afterTagName..<gtIdx])
            let bodyStart = text.index(after: gtIdx)

            // Support self-closing `<agent_tool name="git_status" />`
            if attrString.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/") {
                let trimmedAttr = String(attrString.trimmingCharacters(in: .whitespacesAndNewlines).dropLast())
                results.append(RawTagMatch(
                    fullRange: openRange.lowerBound..<bodyStart,
                    attrString: trimmedAttr,
                    rawInnerBody: ""
                ))
                cursor = bodyStart
                continue
            }

            guard let closeTagRange = text.range(of: "</agent_tool>", options: [.caseInsensitive], range: bodyStart..<text.endIndex) else {
                cursor = bodyStart
                continue
            }

            let rawInner = String(text[bodyStart..<closeTagRange.lowerBound])
            results.append(RawTagMatch(
                fullRange: openRange.lowerBound..<closeTagRange.upperBound,
                attrString: attrString,
                rawInnerBody: rawInner
            ))
            cursor = closeTagRange.upperBound
        }

        return results
    }

    private static func parseTagAttributes(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var idx = raw.startIndex

        while idx < raw.endIndex {
            while idx < raw.endIndex && raw[idx].isWhitespace {
                idx = raw.index(after: idx)
            }
            guard idx < raw.endIndex else { break }

            let keyStart = idx
            while idx < raw.endIndex && (raw[idx].isLetter || raw[idx].isNumber || raw[idx] == "_" || raw[idx] == "-") {
                idx = raw.index(after: idx)
            }
            let key = String(raw[keyStart..<idx]).lowercased()
            guard !key.isEmpty else {
                idx = raw.index(after: idx)
                continue
            }

            while idx < raw.endIndex && raw[idx].isWhitespace {
                idx = raw.index(after: idx)
            }
            guard idx < raw.endIndex, raw[idx] == "=" else { continue }
            idx = raw.index(after: idx)
            while idx < raw.endIndex && raw[idx].isWhitespace {
                idx = raw.index(after: idx)
            }
            guard idx < raw.endIndex else { break }

            let firstChar = raw[idx]
            if firstChar == "\"" || firstChar == "'" {
                let quote = firstChar
                idx = raw.index(after: idx)
                var val = ""
                var escaped = false
                while idx < raw.endIndex {
                    let ch = raw[idx]
                    if escaped {
                        val.append(ch)
                        escaped = false
                    } else if ch == "\\" {
                        escaped = true
                    } else if ch == quote {
                        idx = raw.index(after: idx)
                        break
                    } else {
                        val.append(ch)
                    }
                    idx = raw.index(after: idx)
                }
                result[key] = val
            } else {
                let valStart = idx
                while idx < raw.endIndex && !raw[idx].isWhitespace {
                    idx = raw.index(after: idx)
                }
                result[key] = String(raw[valStart..<idx])
            }
        }
        return result
    }

    /// Strips ONLY a single outer leading/trailing `\r?\n` (preserving line-1 indentation!)
    /// and unwraps accidental outer markdown code fences without stripping code indentation.
    private static func unwrapOuterNewlinesAndFence(_ raw: String) -> String {
        var body = raw

        // Strip a single outer leading line break (with optional trailing spaces on the opening tag line)
        if body.hasPrefix("\r\n") || body.hasPrefix("\n") {
            body.removeFirst()
        } else if let firstNL = body.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
            let beforeNL = body[..<firstNL]
            if beforeNL.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
                body = String(body[body.index(after: firstNL)...])
            }
        }

        // Strip a single outer trailing line break (and horizontal spaces on the closing tag line if blank)
        if body.hasSuffix("\r\n") || body.hasSuffix("\n") {
            body.removeLast()
        } else if let lastNL = body.lastIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
            let afterNL = body[body.index(after: lastNL)...]
            if afterNL.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
                var prefix = String(body[..<lastNL])
                if prefix.hasSuffix("\r") { prefix.removeLast() }
                body = prefix
            }
        }

        // Unwrap accidental outer markdown code fence (```lang ... ```) while preserving internal line indentation
        let normalizedNL = body.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalizedNL.components(separatedBy: "\n")
        if lines.count >= 2 {
            let firstTrimmed = lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
            let lastTrimmed = lines.last?.trimmingCharacters(in: .whitespaces) ?? ""
            if firstTrimmed.hasPrefix("```") && lastTrimmed == "```" {
                let innerLines = Array(lines.dropFirst().dropLast())
                return innerLines.joined(separator: "\n")
            }
        }

        return body
    }
}

/// Pure-Swift retry/fallback classifier for Free AI tiers & multi-provider failover.
public enum AIFallbackPolicy {
    public static func shouldFallback(statusCode: Int?, errorMessage: String) -> Bool {
        if let code = statusCode {
            if code == 429 || code == 502 || code == 503 || code == 529 {
                return true
            }
        }
        let low = errorMessage.lowercased()
        let markers = [
            "rate limit", "rate_limit", "too many requests", "quota",
            "resource_exhausted", "overloaded", "capacity", "credit", "429"
        ]
        return markers.contains(where: { low.contains($0) })
    }

    /// Returns ordered candidate profile IDs to try after `primaryID`, excluding `primaryID` and Codex SSH profiles.
    public static func fallbackCandidates(
        excluding primaryID: UUID,
        available: [(id: UUID, isEligible: Bool)]
    ) -> [UUID] {
        available.filter { $0.id != primaryID && $0.isEligible }.map(\.id)
    }
}
