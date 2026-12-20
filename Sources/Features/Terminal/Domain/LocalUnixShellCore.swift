import Foundation

public enum LocalUnixCommandRoute: Equatable, Sendable {
    case builtin(String)
    case unixDirect(String)
    case unixShellScript(String)
}

public struct LocalMountedFolderRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let alias: String
    public let displayName: String
    public let lastKnownPath: String
    public let bookmarkData: Data
    public let mountedAt: Date

    public init(
        id: String = UUID().uuidString,
        alias: String,
        displayName: String,
        lastKnownPath: String,
        bookmarkData: Data,
        mountedAt: Date = Date()
    ) {
        self.id = id
        self.alias = alias
        self.displayName = displayName
        self.lastKnownPath = lastKnownPath
        self.bookmarkData = bookmarkData
        self.mountedAt = mountedAt
    }
}

public enum LocalUnixShellCore {
    /// Exact 61 commands bundled in `Sources/Resources/Terminal/commandDictionary.plist`
    /// (`SELF`, `awk`, `curl_ios`, `files`, `shell`, `tar`, `text`).
    public static let bundledUnixCommands: Set<String> = [
        "alias", "awk", "cat", "cd", "chflags", "chmod", "cksum", "compress",
        "cp", "curl", "date", "diff", "du", "echo", "ed", "egrep", "env",
        "export", "fgrep", "find", "grep", "gunzip", "gzip", "head", "link",
        "ln", "ls", "md5", "mkdir", "mv", "open", "openurl", "pbcopy",
        "pbpaste", "printenv", "pwd", "readlink", "rm", "rmdir", "say", "sed",
        "setenv", "sh", "sort", "stat", "sum", "tail", "tar", "tee", "touch",
        "tr", "unalias", "uname", "uncompress", "uniq", "unlink", "unsetenv",
        "uptime", "wc", "whoami", "xargs"
    ]

    /// Commands that must be handled by 3012 IDE coordinator directly because they
    /// interact with SwiftUI editor tabs, AI agents, Keychain, QuickJS, Git, SSH,
    /// Security-Scoped mounts, or Windows aliases.
    public static let ideBuiltinCommands: Set<String> = [
        "claude", "opencode", "ai", "agent",
        "code", "open", "edit", "notepad", "nano", "vim",
        "files", "realpath",
        "mount", "mounts", "unmount", "umount",
        "unix", "which", "help", "/?", "man",
        "clear", "cls", "tree",
        "cd", "chdir", "pwd",
        "set", "env", "export", "unset",
        "xtool", "make", "ssh", "git", "gh",
        "gcc", "g++", "clang", "cc", "c++", "python", "python3", "py", "node", "swift", "run", "npm",
        "zip", "unzip",
        "bot", "bg", "ps", "tasklist", "logs", "kill", "taskkill", "keepalive",
        "ping", "wget", "ipconfig", "ifconfig", "systeminfo", "ver", "hostname",
        "dir", "type", "copy", "xcopy", "move", "ren", "rename", "del", "erase",
        "md", "rd", "findstr", "where", "new-item", "remove-item"
    ]

    /// Unix commands that directly execute through `ios_system` when invoked at top level
    /// (excludes `cd`, `pwd`, `env`, `export`, `open` which stay synchronized via 3012 builtins).
    public static let directUnixCommands: Set<String> = bundledUnixCommands.subtracting([
        "cd", "pwd", "env", "export", "open"
    ])

    public static let readOnlyUnixCommands: Set<String> = [
        "cat", "cksum", "date", "diff", "du", "echo", "egrep", "fgrep",
        "grep", "head", "ls", "md5", "pbcopy", "pbpaste", "printenv", "pwd",
        "readlink", "sort", "stat", "sum", "tail", "tr", "uname", "uniq",
        "uptime", "wc", "whoami"
    ]

    public static let shellControlKeywords: Set<String> = [
        "for", "while", "until", "if", "case", "select", "function", "{", "("
    ]

    public static let completionCommands: [String] = Array(
        ideBuiltinCommands.union(bundledUnixCommands).union(["builtin"])
    ).sorted()

    public static func route(line rawLine: String) -> LocalUnixCommandRoute {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .builtin("") }

        // Explicit escape hatches
        if let stripped = stripLeadingKeyword("builtin", from: trimmed) {
            return .builtin(stripped)
        }
        if let stripped = stripLeadingKeyword("unix", from: trimmed) {
            if stripped.isEmpty {
                return .builtin("unix")
            }
            return requiresPOSIXShellScript(stripped)
                ? .unixShellScript(stripped)
                : .unixDirect(stripped)
        }

        let leading = extractLeadingCommand(trimmed)?.lowercased()

        // Explicit `sh` invocation runs directly in ios_system
        if leading == "sh" {
            return .unixDirect(trimmed)
        }

        // Control-flow statements (`for ...; do ...; done`, `if ...; then ...; fi`, etc.)
        if let leading, shellControlKeywords.contains(leading) {
            return .unixShellScript(trimmed)
        }

        // Leading inline environment assignment (`FOO=bar grep ...`)
        if hasLeadingEnvAssignmentWithCommand(trimmed) {
            return .unixShellScript(trimmed)
        }

        let hasShellOps = requiresPOSIXShellScript(trimmed)
        let hasPipeOrRedir = containsUnquotedPipeOrRedirect(trimmed)

        if let leading {
            // 3012 IDE-only commands without Unix pipes stay in the IDE coordinator
            // (so `claude "a | b"`, `code a.swift`, `git status && git log`, `mount`, `ssh`, etc. work unchanged).
            if ideBuiltinCommands.contains(leading) && !bundledUnixCommands.contains(leading) {
                return .builtin(trimmed)
            }

            // Commands that exist in BOTH sets (`cd`, `pwd`, `env`, `export`, `open`):
            // - Keep as 3012 builtin when used standalone (no unquoted pipe/shell script),
            //   so `cd` updates `localCWD` + `ios_system`, `export` updates `sessionEnv` + `ios_setenv`,
            //   and `open file.swift` opens in the 3012 editor.
            // - If piped/chained with Unix shell syntax (`env | grep PATH`, `pwd && ls -la`),
            //   except `open` and standalone `cd`, route into POSIX shell.
            if ideBuiltinCommands.contains(leading) && bundledUnixCommands.contains(leading) {
                if leading == "open" {
                    return .builtin(trimmed)
                }
                if leading == "cd" && !hasPipeOrRedir && !hasShellOps {
                    return .builtin(trimmed)
                }
                if hasPipeOrRedir || hasShellOps {
                    if leading == "cd" {
                        // Keep `cd dir && ...` synced via coordinator chaining unless it uses pipes/subshells
                        if !containsUnquotedPipe(trimmed) && !containsShellExpansionOrControl(trimmed) {
                            return .builtin(trimmed)
                        }
                    }
                    return .unixShellScript(trimmed)
                }
                return .builtin(trimmed)
            }

            // Pure bundled Unix command (`ls`, `grep`, `find`, `awk`, `sed`, `tar`, `curl`, `cat`, `rm`, `cp`, `mv`, ...)
            if directUnixCommands.contains(leading) {
                if hasShellOps {
                    return .unixShellScript(trimmed)
                }
                return .unixDirect(trimmed)
            }
        }

        // Unknown command with Unix pipe/shell syntax -> let POSIX shell handle it (e.g. aliases / scripts)
        if hasPipeOrRedir || hasShellOps {
            return .unixShellScript(trimmed)
        }

        return .builtin(trimmed)
    }

    public static func shellSingleQuote(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    public static func wrapForPOSIXShell(_ script: String) -> String {
        "sh -c \(shellSingleQuote(script))"
    }

    public static func extractLeadingCommand(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Handle leading `{` or `(` immediately
        if trimmed.hasPrefix("{") { return "{" }
        if trimmed.hasPrefix("(") { return "(" }

        var idx = trimmed.startIndex
        while idx < trimmed.endIndex {
            // Skip whitespace
            while idx < trimmed.endIndex && trimmed[idx].isWhitespace {
                idx = trimmed.index(after: idx)
            }
            guard idx < trimmed.endIndex else { return nil }

            let token = readShellToken(in: trimmed, from: &idx)
            guard !token.isEmpty else { return nil }
            if isEnvAssignmentToken(token) {
                continue
            }
            return token
        }
        return nil
    }

    public static func hasLeadingEnvAssignmentWithCommand(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        var idx = trimmed.startIndex
        var sawEnv = false
        while idx < trimmed.endIndex {
            while idx < trimmed.endIndex && trimmed[idx].isWhitespace {
                idx = trimmed.index(after: idx)
            }
            guard idx < trimmed.endIndex else { break }
            let token = readShellToken(in: trimmed, from: &idx)
            if token.isEmpty { break }
            if isEnvAssignmentToken(token) {
                sawEnv = true
                continue
            }
            return sawEnv
        }
        return false
    }

    public static func requiresPOSIXShellScript(_ line: String) -> Bool {
        if containsShellExpansionOrControl(line) {
            return true
        }
        if containsUnquotedPipe(line) {
            return true
        }
        if containsUnquotedLogicalOrChaining(line) {
            return true
        }
        if containsUnquotedStderrOrInputRedirect(line) {
            return true
        }
        if let leading = extractLeadingCommand(line)?.lowercased(),
           shellControlKeywords.contains(leading) {
            return true
        }
        return false
    }

    public static func containsUnquotedPipeOrRedirect(_ line: String) -> Bool {
        var inSingle = false
        var inDouble = false
        var escaped = false
        for ch in line {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            if !inSingle && !inDouble {
                if ch == "|" || ch == ">" || ch == "<" {
                    return true
                }
            }
        }
        return false
    }

    public static func containsUnquotedPipe(_ line: String) -> Bool {
        var inSingle = false
        var inDouble = false
        var escaped = false
        for ch in line {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            if !inSingle && !inDouble && ch == "|" {
                return true
            }
        }
        return false
    }

    public static func containsUnquotedLogicalOrChaining(_ line: String) -> Bool {
        var inSingle = false
        var inDouble = false
        var escaped = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if escaped {
                escaped = false
                i += 1
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                i += 1
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                i += 1
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                i += 1
                continue
            }
            if !inSingle && !inDouble {
                if ch == ";" {
                    return true
                }
                if ch == "&" && i + 1 < chars.count && chars[i + 1] == "&" {
                    return true
                }
                if ch == "|" && i + 1 < chars.count && chars[i + 1] == "|" {
                    return true
                }
            }
            i += 1
        }
        return false
    }

    public static func containsUnquotedStderrOrInputRedirect(_ line: String) -> Bool {
        var inSingle = false
        var inDouble = false
        var escaped = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if escaped {
                escaped = false
                i += 1
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                i += 1
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                i += 1
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                i += 1
                continue
            }
            if !inSingle && !inDouble {
                if ch == "<" {
                    return true
                }
                if ch == "2" && i + 1 < chars.count && chars[i + 1] == ">" {
                    let prevBoundary = (i == 0 || chars[i - 1].isWhitespace || chars[i - 1] == ";")
                    if prevBoundary {
                        return true
                    }
                }
                if ch == "&" && i + 1 < chars.count && chars[i + 1] == ">" {
                    return true
                }
            }
            i += 1
        }
        return false
    }

    public static func containsShellExpansionOrControl(_ line: String) -> Bool {
        var inSingle = false
        var inDouble = false
        var escaped = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if escaped {
                escaped = false
                i += 1
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                i += 1
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                i += 1
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                i += 1
                continue
            }
            if !inSingle {
                // Command substitution or variable expansion (valid both unquoted and in double quotes)
                if ch == "`" {
                    return true
                }
                if ch == "$" && i + 1 < chars.count {
                    let next = chars[i + 1]
                    if next == "(" || next == "{" || next.isLetter || next == "_" || next == "?" || next == "#" || next == "*" || next == "@" {
                        return true
                    }
                }
            }
            if !inSingle && !inDouble {
                if ch == "*" || ch == "?" {
                    return true
                }
                if ch == "<" && i + 1 < chars.count && chars[i + 1] == "<" {
                    return true
                }
            }
            i += 1
        }
        return false
    }

    public static func mayMutateFilesystem(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if containsUnquotedOutputRedirect(trimmed) {
            return true
        }
        if requiresPOSIXShellScript(trimmed) {
            return true
        }
        guard let leading = extractLeadingCommand(trimmed)?.lowercased() else {
            return true
        }
        if readOnlyUnixCommands.contains(leading) {
            return false
        }
        return true
    }

    public static func containsUnquotedOutputRedirect(_ line: String) -> Bool {
        var inSingle = false
        var inDouble = false
        var escaped = false
        for ch in line {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            if !inSingle && !inDouble && ch == ">" {
                return true
            }
        }
        return false
    }

    public static func sanitizeMountAlias(_ rawName: String, existingAliases: Set<String>) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        var cleaned = ""
        for scalar in trimmed.unicodeScalars {
            if allowed.contains(scalar) {
                cleaned.unicodeScalars.append(scalar)
            } else if !cleaned.hasSuffix("-") && !cleaned.isEmpty {
                cleaned.append("-")
            }
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        if cleaned.isEmpty {
            cleaned = "Folder"
        }
        if cleaned.count > 32 {
            cleaned = String(cleaned.prefix(32))
        }

        let loweredExisting = Set(existingAliases.map { $0.lowercased() })
        if !loweredExisting.contains(cleaned.lowercased()) {
            return cleaned
        }
        var suffix = 2
        while loweredExisting.contains("\(cleaned)-\(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(cleaned)-\(suffix)"
    }

    public static func resolveMountedAlias(
        _ rawToken: String,
        mounts: [LocalMountedFolderRecord],
        resolvedPaths: [String: URL] = [:]
    ) -> URL? {
        let cleaned = rawToken
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard cleaned.hasPrefix("@") else { return nil }
        let remainder = String(cleaned.dropFirst())
        guard !remainder.isEmpty else { return nil }

        let parts = remainder.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let aliasPart = String(parts[0])
        guard let record = mounts.first(where: { $0.alias.caseInsensitiveCompare(aliasPart) == .orderedSame }) else {
            return nil
        }

        let baseURL = resolvedPaths[record.id] ?? URL(fileURLWithPath: record.lastKnownPath)
        if parts.count == 2 && !parts[1].isEmpty {
            return baseURL.appendingPathComponent(String(parts[1])).standardizedFileURL
        }
        return baseURL.standardizedFileURL
    }

    /// Expands `@<alias>` and `@<alias>/subpath` tokens that match an active mounted folder
    /// into shell-safe paths, while leaving email/SSH tokens like `user@host` untouched.
    public static func expandMountedAliases(
        in command: String,
        mounts: [LocalMountedFolderRecord],
        resolvedPaths: [String: URL] = [:]
    ) -> String {
        guard !mounts.isEmpty, command.contains("@") else { return command }
        let chars = Array(command)
        var out = ""
        var i = 0
        var inSingle = false
        var inDouble = false
        var escaped = false

        while i < chars.count {
            let ch = chars[i]
            if escaped {
                out.append(ch)
                escaped = false
                i += 1
                continue
            }
            if ch == "\\" && !inSingle {
                out.append(ch)
                escaped = true
                i += 1
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                out.append(ch)
                i += 1
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                out.append(ch)
                i += 1
                continue
            }

            if ch == "@" && !inSingle {
                let prevIsBoundary: Bool = {
                    if i == 0 { return true }
                    let prev = chars[i - 1]
                    return prev.isWhitespace || prev == ";" || prev == "|" || prev == "&"
                        || prev == "=" || prev == "(" || prev == "<" || prev == ">" || prev == "\""
                }()
                if prevIsBoundary {
                    var j = i + 1
                    while j < chars.count {
                        let c = chars[j]
                        if c.isWhitespace || c == ";" || c == "|" || c == "&"
                            || c == ")" || c == "<" || c == ">" || c == "\"" || c == "'" {
                            break
                        }
                        j += 1
                    }
                    let token = String(chars[i..<j])
                    if let resolved = resolveMountedAlias(token, mounts: mounts, resolvedPaths: resolvedPaths) {
                        if inDouble {
                            let escapedDouble = resolved.path
                                .replacingOccurrences(of: "\\", with: "\\\\")
                                .replacingOccurrences(of: "\"", with: "\\\"")
                                .replacingOccurrences(of: "$", with: "\\$")
                                .replacingOccurrences(of: "`", with: "\\`")
                            out.append(escapedDouble)
                        } else {
                            out.append(shellSingleQuote(resolved.path))
                        }
                        i = j
                        continue
                    }
                }
            }

            out.append(ch)
            i += 1
        }
        return out
    }

    public static func isPath(_ candidate: String, insideRoot root: String, allowRoot: Bool) -> Bool {
        let normRoot = normalizeLexical(root)
        let normCand = normalizeLexical(candidate)
        if normCand == normRoot {
            return allowRoot
        }
        let prefix = normRoot.hasSuffix("/") ? normRoot : (normRoot + "/")
        return normCand.hasPrefix(prefix)
    }

    public static func normalizeLexical(_ path: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if standardized.count > 1 && standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    private static func stripLeadingKeyword(_ keyword: String, from line: String) -> String? {
        let lower = line.lowercased()
        if lower == keyword {
            return ""
        }
        let prefix = keyword + " "
        if lower.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func isEnvAssignmentToken(_ token: String) -> Bool {
        guard let eqIdx = token.firstIndex(of: "="), eqIdx > token.startIndex else { return false }
        let name = token[..<eqIdx]
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func readShellToken(in text: String, from idx: inout String.Index) -> String {
        var out = ""
        var inSingle = false
        var inDouble = false
        var escaped = false

        while idx < text.endIndex {
            let ch = text[idx]
            if escaped {
                out.append(ch)
                escaped = false
                idx = text.index(after: idx)
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                idx = text.index(after: idx)
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                idx = text.index(after: idx)
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                idx = text.index(after: idx)
                continue
            }
            if !inSingle && !inDouble {
                if ch.isWhitespace || ch == "|" || ch == ";" || ch == "&" || ch == ">" || ch == "<" {
                    break
                }
            }
            out.append(ch)
            idx = text.index(after: idx)
        }
        return out
    }
}
