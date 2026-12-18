import Foundation

public enum DBEngineKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case postgres
    case mysql
    case redis

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .postgres: return "PostgreSQL"
        case .mysql: return "MySQL"
        case .redis: return "Redis"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .postgres: return 5432
        case .mysql: return 3306
        case .redis: return 6379
        }
    }
}

public struct DBConnectionConfig: Codable, Equatable, Sendable {
    public let engine: DBEngineKind
    public let host: String
    public let port: Int
    public let database: String
    public let username: String

    public init(
        engine: DBEngineKind,
        host: String = "127.0.0.1",
        port: Int? = nil,
        database: String = "",
        username: String = ""
    ) {
        self.engine = engine
        self.host = host
        self.port = port ?? engine.defaultPort
        self.database = database
        self.username = username
    }
}

public struct DBQueryResult: Equatable, Sendable {
    public let columns: [String]
    public let rows: [[String]]
    public let rawOutput: String

    public var rowCount: Int { rows.count }

    public init(columns: [String], rows: [[String]], rawOutput: String) {
        self.columns = columns
        self.rows = rows
        self.rawOutput = rawOutput
    }

    public func toTSV() -> String {
        var lines: [String] = []
        if !columns.isEmpty {
            lines.append(columns.joined(separator: "\t"))
        }
        for row in rows {
            lines.append(row.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }
}

public enum MultiDBQueryCore {
    public static let maxQueryBytes: Int = 16 * 1024

    private static let sqlMutatingKeywords: Set<String> = [
        "DROP", "DELETE", "TRUNCATE", "UPDATE", "ALTER", "INSERT", "CREATE",
        "GRANT", "REVOKE", "MERGE", "REPLACE", "COPY", "CALL", "DO", "VACUUM",
        "RENAME", "LOAD", "SET", "PURGE", "RESET", "EXECUTE", "REINDEX",
        "CLUSTER", "LOCK", "OUTFILE", "DUMPFILE", "SOURCE", "FLUSH", "KILL",
        "SHUTDOWN", "IMPORT"
    ]

    private static let redisReadOnlyCommands: Set<String> = [
        "PING", "ECHO", "GET", "MGET", "EXISTS", "TYPE", "TTL", "PTTL",
        "STRLEN", "GETRANGE", "GETBIT", "BITCOUNT", "HGET", "HMGET",
        "HGETALL", "HKEYS", "HVALS", "HLEN", "HEXISTS", "HSCAN", "LLEN",
        "LRANGE", "LINDEX", "SCARD", "SMEMBERS", "SISMEMBER", "SMISMEMBER",
        "SRANDMEMBER", "SSCAN", "ZCARD", "ZRANGE", "ZREVRANGE",
        "ZRANGEBYSCORE", "ZSCORE", "ZRANK", "ZCOUNT", "ZSCAN", "SCAN",
        "KEYS", "DBSIZE", "INFO", "TIME", "ROLE", "MEMORY", "XLEN",
        "XRANGE", "XREVRANGE", "XINFO", "SELECT", "HELLO"
    ]

    public static func isMutatingQuery(_ query: String, engine: DBEngineKind) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        switch engine {
        case .postgres, .mysql:
            // psql/mysql client meta-commands (e.g. \!, \copy, \o, \gexec) can execute OS commands or write files.
            if trimmed.hasPrefix("\\") {
                return true
            }
            for line in trimmed.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
                if line.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).hasPrefix("\\") {
                    return true
                }
            }
            let scan = scanSQLForMutation(trimmed, engine: engine)
            if scan.hasUnquotedBackslash {
                return true
            }
            return scan.tokens.contains(where: { sqlMutatingKeywords.contains($0) })

        case .redis:
            guard let tokens = tokenizeRedisCommand(trimmed), let first = tokens.first else {
                // Fail-safe: unparseable or control-bearing Redis commands are treated as mutating.
                return true
            }
            let cmd = first.uppercased()
            guard redisReadOnlyCommands.contains(cmd) else {
                return true
            }
            if cmd == "MEMORY", tokens.count >= 2, tokens[1].uppercased() == "PURGE" {
                return true
            }
            return false
        }
    }

    public static func buildListTablesCommand(
        config: DBConnectionConfig,
        password: String? = nil
    ) -> String? {
        switch config.engine {
        case .postgres:
            let sql = "SELECT table_schema, table_name, table_type FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog', 'information_schema') ORDER BY table_schema, table_name LIMIT 200;"
            return buildQueryCommand(config: config, query: sql, password: password)
        case .mysql:
            let sql = config.database.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "SHOW DATABASES;"
                : "SHOW FULL TABLES;"
            return buildQueryCommand(config: config, query: sql, password: password)
        case .redis:
            return buildQueryCommand(config: config, query: "SCAN 0 COUNT 100", password: password)
        }
    }

    public static func buildQueryCommand(
        config: DBConnectionConfig,
        query: String,
        password: String? = nil
    ) -> String? {
        guard isValidHost(config.host),
              (1...65535).contains(config.port),
              isValidField(config.username, allowEmpty: config.engine == .redis),
              isValidField(config.database, allowEmpty: config.engine != .postgres) else {
            return nil
        }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty,
              trimmedQuery.utf8.count <= maxQueryBytes,
              !trimmedQuery.unicodeScalars.contains(where: { $0.value == 0 }) else {
            return nil
        }

        if let pwd = password, !pwd.isEmpty {
            if pwd.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 10 || $0.value == 13 }) {
                return nil
            }
        }

        let qHost = devOpsShellSingleQuote(config.host)
        let qUser = devOpsShellSingleQuote(config.username)
        let qDb = devOpsShellSingleQuote(config.database)
        let hasPassword = (password?.isEmpty == false)

        let envPrefix: String
        let innerCommand: String

        switch config.engine {
        case .postgres:
            envPrefix = hasPassword ? "PGPASSWORD=\(devOpsShellSingleQuote(password ?? ""))" : ""
            let qQuery = devOpsShellSingleQuote(trimmedQuery)
            innerCommand = "psql -v ON_ERROR_STOP=1 -h \(qHost) -p \(config.port) -U \(qUser) -d \(qDb) -A -F \"$(printf '\\t')\" --pset=footer=off -c \(qQuery)"

        case .mysql:
            envPrefix = hasPassword ? "MYSQL_PWD=\(devOpsShellSingleQuote(password ?? ""))" : ""
            let qQuery = devOpsShellSingleQuote(trimmedQuery)
            if config.database.isEmpty {
                innerCommand = "mysql --batch -h \(qHost) -P \(config.port) -u \(qUser) -e \(qQuery)"
            } else {
                innerCommand = "mysql --batch -h \(qHost) -P \(config.port) -u \(qUser) \(qDb) -e \(qQuery)"
            }

        case .redis:
            guard let tokens = tokenizeRedisCommand(trimmedQuery),
                  let commandName = tokens.first,
                  isValidRedisCommandName(commandName) else {
                return nil
            }
            if !config.database.isEmpty {
                guard config.database.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                      let dbIndex = Int(config.database),
                      (0...255).contains(dbIndex) else {
                    return nil
                }
            }
            envPrefix = hasPassword ? "REDISCLI_AUTH=\(devOpsShellSingleQuote(password ?? ""))" : ""
            var parts: [String] = [
                "redis-cli",
                "--no-auth-warning",
                "-h", qHost,
                "-p", "\(config.port)"
            ]
            if !config.database.isEmpty {
                parts.append(contentsOf: ["-n", config.database])
            }
            if !config.username.isEmpty {
                parts.append(contentsOf: ["--user", qUser])
            }
            for token in tokens {
                parts.append(devOpsShellSingleQuote(token))
            }
            innerCommand = parts.joined(separator: " ")
        }

        let timed = devOpsWrapWithTimeout(innerCommand, envPrefix: envPrefix, seconds: 15)
        return devOpsPipeCappedPreservingExit(timed, bytes: 524288)
    }

    /// Builds a shell command that reads any non-empty database password from stdin (`_3012_DB_PWD`)
    /// so plaintext credentials are NEVER embedded into the remote shell command string or `/proc/*/cmdline`.
    /// When a password is supplied, the caller must write `stdinSecretLine` to the remote process stdin.
    public static func buildQueryCommandWithStdinPassword(
        config: DBConnectionConfig,
        query: String,
        password: String? = nil
    ) -> (command: String, stdinSecretLine: String?)? {
        guard isValidHost(config.host),
              (1...65535).contains(config.port),
              isValidField(config.username, allowEmpty: config.engine == .redis),
              isValidField(config.database, allowEmpty: config.engine != .postgres) else {
            return nil
        }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty,
              trimmedQuery.utf8.count <= maxQueryBytes,
              !trimmedQuery.unicodeScalars.contains(where: { $0.value == 0 }) else {
            return nil
        }

        let effectivePassword = password ?? ""
        if !effectivePassword.isEmpty {
            if effectivePassword.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 10 || $0.value == 13 }) {
                return nil
            }
        }

        let qHost = devOpsShellSingleQuote(config.host)
        let qUser = devOpsShellSingleQuote(config.username)
        let qDb = devOpsShellSingleQuote(config.database)
        let hasPassword = !effectivePassword.isEmpty

        let envVarName: String
        let innerCommand: String

        switch config.engine {
        case .postgres:
            envVarName = "PGPASSWORD"
            let qQuery = devOpsShellSingleQuote(trimmedQuery)
            innerCommand = "psql -v ON_ERROR_STOP=1 -h \(qHost) -p \(config.port) -U \(qUser) -d \(qDb) -A -F \"$(printf '\\t')\" --pset=footer=off -c \(qQuery) < /dev/null"

        case .mysql:
            envVarName = "MYSQL_PWD"
            let qQuery = devOpsShellSingleQuote(trimmedQuery)
            if config.database.isEmpty {
                innerCommand = "mysql --batch -h \(qHost) -P \(config.port) -u \(qUser) -e \(qQuery) < /dev/null"
            } else {
                innerCommand = "mysql --batch -h \(qHost) -P \(config.port) -u \(qUser) \(qDb) -e \(qQuery) < /dev/null"
            }

        case .redis:
            guard let tokens = tokenizeRedisCommand(trimmedQuery),
                  let commandName = tokens.first,
                  isValidRedisCommandName(commandName) else {
                return nil
            }
            if !config.database.isEmpty {
                guard config.database.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                      let dbIndex = Int(config.database),
                      (0...255).contains(dbIndex) else {
                    return nil
                }
            }
            envVarName = "REDISCLI_AUTH"
            var parts: [String] = [
                "redis-cli",
                "--no-auth-warning",
                "-h", qHost,
                "-p", "\(config.port)"
            ]
            if !config.database.isEmpty {
                parts.append(contentsOf: ["-n", config.database])
            }
            if !config.username.isEmpty {
                parts.append(contentsOf: ["--user", qUser])
            }
            for token in tokens {
                parts.append(devOpsShellSingleQuote(token))
            }
            innerCommand = parts.joined(separator: " ") + " < /dev/null"
        }

        let timed = devOpsWrapWithTimeout(innerCommand, envPrefix: "", seconds: 15)
        let capped = devOpsPipeCappedPreservingExit(timed, bytes: 524288)
        if hasPassword {
            let fullCommand = "IFS= read -r _3012_DB_PWD || exit 1; export \(envVarName)=\"$_3012_DB_PWD\"; unset _3012_DB_PWD; \(capped)"
            return (command: fullCommand, stdinSecretLine: effectivePassword + "\n")
        }
        return (command: capped, stdinSecretLine: nil)
    }

    public static func parseTabularOutput(_ output: String, engine: DBEngineKind) -> DBQueryResult {
        let normalized = devOpsStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        var rawLines = normalized.components(separatedBy: "\n")
        while let last = rawLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            rawLines.removeLast()
        }
        guard !rawLines.isEmpty else {
            return DBQueryResult(columns: [], rows: [], rawOutput: output)
        }

        switch engine {
        case .postgres, .mysql:
            let headerCols = rawLines[0].split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            var parsedRows: [[String]] = []
            for line in rawLines.dropFirst() {
                if line.hasPrefix("[Process exited with code ") { continue }
                var cells = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                if cells.count < headerCols.count {
                    cells.append(contentsOf: Array(repeating: "", count: headerCols.count - cells.count))
                }
                parsedRows.append(cells)
            }
            return DBQueryResult(columns: headerCols, rows: parsedRows, rawOutput: output)

        case .redis:
            let cleanLines = rawLines.filter { !$0.hasPrefix("[Process exited with code ") }
            let rows = cleanLines.enumerated().map { idx, line in
                [String(idx + 1), line]
            }
            return DBQueryResult(columns: ["#", "Result"], rows: rows, rawOutput: output)
        }
    }

    public static func tokenizeRedisCommand(_ query: String) -> [String]? {
        guard !devOpsContainsControlOrNewline(query) else { return nil }
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var quoteChar: Character?
        var escaping = false

        for ch in query {
            if escaping {
                switch ch {
                case "t": current.append("\t")
                case "\\", "\"", "'": current.append(ch)
                default:
                    current.append("\\")
                    current.append(ch)
                }
                escaping = false
                inToken = true
                continue
            }

            if let activeQuote = quoteChar {
                if activeQuote == "\"" && ch == "\\" {
                    escaping = true
                } else if ch == activeQuote {
                    quoteChar = nil
                } else {
                    current.append(ch)
                }
                continue
            }

            if ch == "\"" || ch == "'" {
                quoteChar = ch
                inToken = true
            } else if ch == " " || ch == "\t" {
                if inToken {
                    tokens.append(current)
                    current = ""
                    inToken = false
                }
            } else {
                current.append(ch)
                inToken = true
            }
        }

        if escaping || quoteChar != nil {
            return nil
        }
        if inToken {
            tokens.append(current)
        }
        return tokens.isEmpty ? nil : tokens
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, !host.hasPrefix("-") else {
            return false
        }
        for scalar in host.unicodeScalars {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 46 || v == 58 || v == 95 || v == 45 { // . : _ -
                continue
            }
            return false
        }
        return true
    }

    private static func isValidField(_ value: String, allowEmpty: Bool) -> Bool {
        if value.isEmpty { return allowEmpty }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.count <= 128,
              !value.hasPrefix("-"),
              !devOpsContainsControlOrNewline(value) else {
            return false
        }
        return true
    }

    private static func isValidRedisCommandName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64, !name.hasPrefix("-") else {
            return false
        }
        let scalars = Array(name.unicodeScalars)
        guard let first = scalars.first,
              (first.value >= 65 && first.value <= 90) || (first.value >= 97 && first.value <= 122) else {
            return false
        }
        for scalar in scalars.dropFirst() {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 46 || v == 95 || v == 45 { // . _ -
                continue
            }
            return false
        }
        return true
    }

    private static func isSQLIdentChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    private static func isASCIIIdentStart(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        return (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122) || ascii == 95
    }

    private static func isASCIIIdentContinue(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        return (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122)
            || (ascii >= 48 && ascii <= 57) || ascii == 95
    }

    private static func scanSQLForMutation(_ sql: String, engine: DBEngineKind) -> (tokens: [String], hasUnquotedBackslash: Bool) {
        let chars = Array(sql)
        var tokens: [String] = []
        var hasUnquotedBackslash = false
        var idx = 0

        while idx < chars.count {
            let ch = chars[idx]

            // Skip single-line -- comments (PostgreSQL & MySQL)
            if ch == "-", idx + 1 < chars.count, chars[idx + 1] == "-" {
                idx += 2
                while idx < chars.count && chars[idx] != "\n" {
                    idx += 1
                }
                continue
            }

            // Skip single-line # comments ONLY in MySQL (in PostgreSQL, `#` is an operator)
            if engine == .mysql && ch == "#" {
                idx += 1
                while idx < chars.count && chars[idx] != "\n" {
                    idx += 1
                }
                continue
            }

            // Block comments:
            // - MySQL: unwrap executable comments /*! ... */ (do not skip inner SQL); regular /* ... */ are non-nested.
            // - PostgreSQL: /* ... */ block comments nest and require matching depth tracking.
            if ch == "/", idx + 1 < chars.count, chars[idx + 1] == "*" {
                if engine == .mysql && idx + 2 < chars.count && chars[idx + 2] == "!" {
                    idx += 3
                    // Skip optional MySQL version digits e.g. /*!50000 DROP ... */
                    while idx < chars.count && chars[idx].isNumber {
                        idx += 1
                    }
                    continue
                }
                if engine == .postgres {
                    var depth = 1
                    idx += 2
                    while idx + 1 < chars.count && depth > 0 {
                        if chars[idx] == "/" && chars[idx + 1] == "*" {
                            depth += 1
                            idx += 2
                        } else if chars[idx] == "*" && chars[idx + 1] == "/" {
                            depth -= 1
                            idx += 2
                        } else {
                            idx += 1
                        }
                    }
                    if depth > 0 {
                        idx = chars.count
                    }
                    continue
                }
                idx += 2
                while idx + 1 < chars.count && !(chars[idx] == "*" && chars[idx + 1] == "/") {
                    idx += 1
                }
                idx = min(chars.count, idx + 2)
                continue
            }

            // Skip PostgreSQL dollar-quoted string literals ONLY in PostgreSQL:
            // $$...$$ (empty tag) or $tag$...$tag$ where tag starts with ASCII letter or `_`.
            if engine == .postgres && ch == "$" {
                var tagEnd = idx + 1
                let validTag: Bool
                if tagEnd < chars.count && chars[tagEnd] == "$" {
                    validTag = true
                } else if tagEnd < chars.count && isASCIIIdentStart(chars[tagEnd]) {
                    tagEnd += 1
                    while tagEnd < chars.count && isASCIIIdentContinue(chars[tagEnd]) {
                        tagEnd += 1
                    }
                    validTag = (tagEnd < chars.count && chars[tagEnd] == "$")
                } else {
                    validTag = false
                }

                if validTag {
                    let delim = Array(chars[idx...tagEnd])
                    idx = tagEnd + 1
                    var matchedClose = false
                    while idx + delim.count <= chars.count {
                        var eq = true
                        for offset in 0..<delim.count {
                            if chars[idx + offset] != delim[offset] {
                                eq = false
                                break
                            }
                        }
                        if eq {
                            idx += delim.count
                            matchedClose = true
                            break
                        }
                        idx += 1
                    }
                    if !matchedClose {
                        idx = chars.count
                    }
                    continue
                }
            }

            // Skip string literals / quoted identifiers ('...' or "...") using dialect-accurate escaping:
            // - MySQL: `\` escapes next char before doubled quotes (`''` / `""`).
            // - PostgreSQL: `\` escapes ONLY inside E'...' / e'...' escape strings; plain `'...'` and `"..."` use doubled quotes ONLY.
            if ch == "'" || ch == "\"" {
                let quote = ch
                let isPGExtendedString: Bool
                if engine == .postgres && quote == "'" && idx > 0
                    && (chars[idx - 1] == "E" || chars[idx - 1] == "e") {
                    isPGExtendedString = (idx < 2) || !isSQLIdentChar(chars[idx - 2])
                } else {
                    isPGExtendedString = false
                }
                let allowBackslashEscape = (engine == .mysql) || isPGExtendedString

                idx += 1
                while idx < chars.count {
                    if allowBackslashEscape && chars[idx] == "\\" {
                        idx = min(chars.count, idx + 2)
                        continue
                    }
                    if chars[idx] == quote {
                        if idx + 1 < chars.count && chars[idx + 1] == quote {
                            idx += 2
                            continue
                        }
                        idx += 1
                        break
                    }
                    idx += 1
                }
                continue
            }

            if ch == "\\" {
                hasUnquotedBackslash = true
                idx += 1
                continue
            }

            if ch.isLetter || ch == "_" {
                let start = idx
                idx += 1
                while idx < chars.count && isSQLIdentChar(chars[idx]) {
                    idx += 1
                }
                tokens.append(String(chars[start..<idx]).uppercased())
                continue
            }

            idx += 1
        }
        return (tokens, hasUnquotedBackslash)
    }
}

// MARK: - #28 Cloud Deploy Connectors
