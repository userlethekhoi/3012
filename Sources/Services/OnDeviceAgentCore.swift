import Foundation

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
        case .fullAutoGuardrailed: return "bolt.shield.fill"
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
    case listFiles = "list_files"
    case readFile = "read_file"
    case searchCode = "search_code"
    case patchFile = "patch_file"
    case writeFile = "write_file"
    case deleteFile = "delete_file"
    case runLocalJS = "run_local_js"
    case runSSHCommand = "run_ssh_command"
    case gitStatus = "git_status"
    case gitDiff = "git_diff"

    public var id: String { rawValue }

    public var isReadOnly: Bool {
        switch self {
        case .listFiles, .readFile, .searchCode, .gitStatus, .gitDiff:
            return true
        case .patchFile, .writeFile, .deleteFile, .runLocalJS, .runSSHCommand:
            return false
        }
    }

    public var isFileMutation: Bool {
        switch self {
        case .patchFile, .writeFile, .deleteFile:
            return true
        default:
            return false
        }
    }

    public var isCommandExecution: Bool {
        self == .runLocalJS || self == .runSSHCommand
    }

    public var symbol: String {
        switch self {
        case .listFiles: return "folder"
        case .readFile: return "doc.text"
        case .searchCode: return "magnifyingglass"
        case .patchFile: return "wand.and.stars"
        case .writeFile: return "square.and.pencil"
        case .deleteFile: return "trash"
        case .runLocalJS: return "play.circle"
        case .runSSHCommand: return "terminal"
        case .gitStatus: return "arrow.triangle.branch"
        case .gitDiff: return "plus.forwardslash.minus"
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
        if let path = arguments["path"], !path.isEmpty {
            return path
        }
        if let query = arguments["query"], !query.isEmpty {
            return "\"\(query)\""
        }
        if let cmd = arguments["command"], !cmd.isEmpty {
            return String(cmd.prefix(80))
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

    public static func evaluate(
        invocation: AgentToolInvocation,
        level: AgentPermissionLevel,
        sessionAllowedTools: Set<AgentToolKind> = []
    ) -> AgentPermissionDecision {
        // Hard safety invariants that apply at EVERY permission level
        if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !AgentFilePatchEngine.isSafeRelativePath(trimmed) {
                return .deny(reason: "Path outside workspace rejected: \(trimmed)")
            }
            if AgentContextSecretGuard.isSensitivePath(trimmed) {
                return .deny(reason: "Sensitive credential/key file blocked by SecretGuard: \(trimmed)")
            }
        }

        if let rawDir = invocation.arguments["directory"], !rawDir.isEmpty {
            let trimmed = rawDir.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != "." && trimmed != "/" && !AgentFilePatchEngine.isSafeRelativePath(trimmed) {
                return .deny(reason: "Directory outside workspace rejected: \(trimmed)")
            }
        }

        if invocation.tool == .runSSHCommand {
            let cmd = invocation.arguments["command"] ?? invocation.rawBody
            if isDangerousShellCommand(cmd) {
                if level == .readOnly {
                    return .deny(reason: "Read-Only mode blocks command execution.")
                }
                return .requireApproval(reason: "High-risk shell command detected — explicit approval required.")
            }
        }

        // Read-only tools are always allowed across all 4 levels
        if invocation.tool.isReadOnly {
            return .allow
        }

        // Evaluate mutation / command tools against the 4-level matrix
        switch level {
        case .readOnly:
            return .deny(reason: "Permission Level 0 (Read-Only) blocks '\(invocation.tool.rawValue)'.")

        case .askEveryAction:
            if sessionAllowedTools.contains(invocation.tool) && invocation.tool != .deleteFile {
                return .allow
            }
            return .requireApproval(reason: "Level 1 requires confirmation for '\(invocation.tool.rawValue)'.")

        case .workspaceSafeAuto:
            switch invocation.tool {
            case .patchFile, .writeFile:
                return .allow
            case .deleteFile:
                return .requireApproval(reason: "Deleting files always requires approval at Level 2.")
            case .runLocalJS, .runSSHCommand:
                if sessionAllowedTools.contains(invocation.tool) {
                    return .allow
                }
                return .requireApproval(reason: "Running code/commands requires approval at Level 2.")
            default:
                return .allow
            }

        case .fullAutoGuardrailed:
            if invocation.tool == .deleteFile && !sessionAllowedTools.contains(.deleteFile) {
                return .requireApproval(reason: "File deletion requires confirmation even at Level 3.")
            }
            return .allow
        }
    }
}

/// Parses `<agent_tool name="...">...</agent_tool>` blocks emitted by the Autonomous Agent.
public enum OnDeviceAgentToolParser {
    public struct ParseResult: Equatable, Sendable {
        public let cleanedText: String
        public let invocations: [AgentToolInvocation]
    }

    public static func extract(from rawResponse: String) -> ParseResult {
        let pattern = #"<agent_tool\b([^>]*)>([\s\S]*?)</agent_tool>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return ParseResult(cleanedText: rawResponse, invocations: [])
        }
        let ns = rawResponse as NSString
        let matches = regex.matches(in: rawResponse, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return ParseResult(cleanedText: rawResponse, invocations: [])
        }

        var invocations: [AgentToolInvocation] = []
        var removalRanges: [NSRange] = []

        for match in matches {
            let attrString = ns.substring(with: match.range(at: 1))
            let bodyRaw = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            let attrs = parseTagAttributes(attrString)
            let rawToolName = (attrs["name"] ?? attrs["tool"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            var mergedArgs = attrs
            mergedArgs.removeValue(forKey: "name")
            mergedArgs.removeValue(forKey: "tool")

            // If body is JSON object, extract stringified fields cleanly
            let unwrappedBody = stripCodeFence(bodyRaw)
            if let data = unwrappedBody.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (k, v) in obj {
                    if let s = v as? String {
                        mergedArgs[k] = s
                    } else if let n = v as? NSNumber {
                        mergedArgs[k] = n.stringValue
                    }
                }
            }

            let resolvedName = (rawToolName.isEmpty ? (mergedArgs["tool"] ?? mergedArgs["name"] ?? "") : rawToolName).lowercased()
            guard let toolKind = AgentToolKind(rawValue: resolvedName) else {
                continue
            }

            // Support raw content/patch/command directly in tag body when not JSON
            if toolKind == .writeFile && mergedArgs["content"] == nil && !bodyRaw.isEmpty {
                mergedArgs["content"] = bodyRaw
            } else if toolKind == .patchFile && mergedArgs["patch"] == nil && !bodyRaw.isEmpty {
                mergedArgs["patch"] = bodyRaw
            } else if toolKind == .runLocalJS && mergedArgs["code"] == nil && mergedArgs["path"] == nil && !bodyRaw.isEmpty {
                mergedArgs["code"] = bodyRaw
            } else if toolKind == .runSSHCommand && mergedArgs["command"] == nil && !bodyRaw.isEmpty {
                mergedArgs["command"] = bodyRaw
            }

            invocations.append(AgentToolInvocation(tool: toolKind, arguments: mergedArgs, rawBody: bodyRaw))
            removalRanges.append(match.range)
        }

        var cleaned = rawResponse as NSString
        for range in removalRanges.reversed() {
            cleaned = cleaned.replacingCharacters(in: range, with: "") as NSString
        }
        let finalText = (cleaned as String)
            .replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ParseResult(cleanedText: finalText, invocations: invocations)
    }

    private static func parseTagAttributes(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        let pattern = #"([A-Za-z0-9_\-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return result }
        let ns = raw as NSString
        for m in regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1)).lowercased()
            let val: String
            if m.range(at: 2).location != NSNotFound {
                val = ns.substring(with: m.range(at: 2))
            } else if m.range(at: 3).location != NSNotFound {
                val = ns.substring(with: m.range(at: 3))
            } else {
                val = ""
            }
            result[key] = val
        }
        return result
    }

    private static func stripCodeFence(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: "\n")
        if !lines.isEmpty { lines.removeFirst() }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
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
