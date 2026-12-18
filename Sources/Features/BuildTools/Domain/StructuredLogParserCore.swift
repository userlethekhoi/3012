import Foundation

public enum StructuredLogLevel: Int, CaseIterable, Comparable, Codable, Identifiable, Sendable {
    case unknown = 0
    case trace = 1
    case debug = 2
    case info = 3
    case warn = 4
    case error = 5
    case fatal = 6

    public var id: Int { rawValue }

    public static func < (lhs: StructuredLogLevel, rhs: StructuredLogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .unknown: return "LOG"
        case .trace: return "TRACE"
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .warn: return "WARN"
        case .error: return "ERROR"
        case .fatal: return "FATAL"
        }
    }
}

public enum LogTailSourceKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case docker
    case journalctl
    case pm2
    case workspaceFile

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .docker: return "Docker"
        case .journalctl: return "Journald"
        case .pm2: return "PM2"
        case .workspaceFile: return "Workspace File"
        }
    }
}

public struct StructuredLogEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let timestamp: String?
    public let level: StructuredLogLevel
    public let service: String?
    public let message: String
    public let fields: [String: String]
    public let isJSON: Bool
    public let rawLine: String

    public init(
        id: Int,
        timestamp: String?,
        level: StructuredLogLevel,
        service: String?,
        message: String,
        fields: [String: String] = [:],
        isJSON: Bool = false,
        rawLine: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.service = service
        self.message = message
        self.fields = fields
        self.isJSON = isJSON
        self.rawLine = rawLine
    }
}

public enum StructuredLogParserCore {
    public static func parseLine(_ rawLine: String, lineIndex: Int) -> StructuredLogEntry {
        let stripped = debugCoreStripANSI(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
        let trimmed = stripped.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
           let jsonEntry = parseJSONLine(trimmed, rawLine: stripped, lineIndex: lineIndex) {
            return jsonEntry
        }

        if let logfmtEntry = parseLogfmtLine(trimmed, rawLine: stripped, lineIndex: lineIndex) {
            return logfmtEntry
        }

        return parsePlainOrSyslogLine(trimmed, rawLine: stripped, lineIndex: lineIndex)
    }

    public static func parseLines(_ text: String, maxEntries: Int = 2000) -> [StructuredLogEntry] {
        let limit = max(1, maxEntries)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let allNonEmpty = normalized
            .components(separatedBy: "\n")
            .enumerated()
            .filter { !$0.element.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        let slice = allNonEmpty.count > limit
            ? Array(allNonEmpty.suffix(limit))
            : allNonEmpty

        return slice.map { pair in
            parseLine(pair.element, lineIndex: pair.offset)
        }
    }

    public static func filter(
        _ entries: [StructuredLogEntry],
        minLevel: StructuredLogLevel?,
        searchQuery: String,
        onlyJSON: Bool
    ) -> [StructuredLogEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.filter { entry in
            if onlyJSON && !entry.isJSON {
                return false
            }
            if let minLevel, entry.level < minLevel {
                return false
            }
            if q.isEmpty {
                return true
            }
            if entry.message.lowercased().contains(q)
                || entry.rawLine.lowercased().contains(q)
                || (entry.service?.lowercased().contains(q) == true) {
                return true
            }
            for (k, v) in entry.fields {
                if k.lowercased().contains(q) || v.lowercased().contains(q) {
                    return true
                }
            }
            return false
        }
    }

    public static func isValidServiceOrContainerName(_ name: String) -> Bool {
        guard !name.isEmpty,
              name.count <= 128,
              !name.hasPrefix("-"),
              !name.contains("..") else {
            return false
        }
        for scalar in name.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isAllowedPunct = (v == 95 || v == 46 || v == 58 || v == 64 || v == 45) // _ . : @ -
            if !isAlphaNum && !isAllowedPunct {
                return false
            }
        }
        return true
    }

    public static func buildRemoteLogTailCommand(
        source: LogTailSourceKind,
        targetName: String,
        lines: Int
    ) -> String? {
        guard !debugCoreContainsControlOrNewline(targetName) else { return nil }
        let trimmed = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let clampedLines = max(10, min(lines, 1000))

        switch source {
        case .docker:
            guard isValidServiceOrContainerName(trimmed) else { return nil }
            return "docker logs --tail \(clampedLines) --timestamps -- \(debugCoreShellSingleQuote(trimmed)) 2>&1 | tail -c 524288"
        case .journalctl:
            guard isValidServiceOrContainerName(trimmed) else { return nil }
            return "journalctl -u \(debugCoreShellSingleQuote(trimmed)) -n \(clampedLines) --no-pager -o short-iso 2>&1 | tail -c 524288"
        case .pm2:
            guard isValidServiceOrContainerName(trimmed) else { return nil }
            return "pm2 logs \(debugCoreShellSingleQuote(trimmed)) --nostream --lines \(clampedLines) 2>&1 | tail -c 524288"
        case .workspaceFile:
            guard let safeRel = debugCoreValidatedRelativePath(trimmed) else { return nil }
            let qTarget = debugCoreShellSingleQuote(safeRel)
            return "W=$(pwd -P) && P=\(qTarget) && [ -f \"$P\" ] && [ ! -L \"$P\" ] && D=$(cd \"$(dirname -- \"$P\")\" 2>/dev/null && pwd -P) && case \"$D/$(basename -- \"$P\")\" in \"$W\"/*) tail -n \(clampedLines) -- \"$P\" 2>&1 | tail -c 524288 ;; *) echo 'Refused symlink escape' >&2; exit 1 ;; esac"
        }
    }

    // MARK: - Private Log Parsers

    private static func parseJSONLine(_ trimmed: String, rawLine: String, lineIndex: Int) -> StructuredLogEntry? {
        guard let data = trimmed.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return nil
        }

        let levelKeys = ["level", "severity", "lvl", "log.level"]
        let timeKeys = ["timestamp", "time", "ts", "@timestamp", "date"]
        let serviceKeys = ["service", "logger", "component", "app", "module", "name"]
        let msgKeys = ["msg", "message", "event", "err", "error"]

        var consumedKeys: Set<String> = []

        var detectedLevel: StructuredLogLevel = .unknown
        for key in levelKeys {
            if let val = dict[key] {
                let parsed = mapLevelValue(val)
                if parsed != .unknown {
                    detectedLevel = parsed
                    consumedKeys.insert(key)
                    break
                }
            }
        }

        var detectedTime: String? = nil
        for key in timeKeys {
            if let val = dict[key], let str = scalarToString(val) {
                detectedTime = str
                consumedKeys.insert(key)
                break
            }
        }

        var detectedService: String? = nil
        for key in serviceKeys {
            if let val = dict[key], let str = scalarToString(val) {
                detectedService = str
                consumedKeys.insert(key)
                break
            }
        }

        var detectedMsg: String? = nil
        for key in msgKeys {
            if let str = dict[key] as? String {
                detectedMsg = str
                consumedKeys.insert(key)
                break
            }
        }

        var fields: [String: String] = [:]
        for (key, value) in dict where !consumedKeys.contains(key) {
            if let scalar = scalarToString(value) {
                fields[key] = scalar
            }
        }

        return StructuredLogEntry(
            id: lineIndex,
            timestamp: detectedTime,
            level: detectedLevel,
            service: detectedService,
            message: detectedMsg ?? trimmed,
            fields: fields,
            isJSON: true,
            rawLine: rawLine
        )
    }

    private static func isJSONBoolean(_ value: Any) -> Bool {
        #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS)
        if let num = value as? NSNumber {
            return CFGetTypeID(num) == CFBooleanGetTypeID()
        }
        return false
        #else
        return value is Bool
        #endif
    }

    private static func scalarToString(_ value: Any) -> String? {
        if let str = value as? String {
            return str
        }
        if isJSONBoolean(value), let flag = value as? Bool {
            return flag ? "true" : "false"
        }
        if let num = value as? NSNumber {
            return num.stringValue
        }
        if let intVal = value as? Int {
            return String(intVal)
        }
        if let dblVal = value as? Double {
            return String(dblVal)
        }
        return nil
    }

    private static func mapNumericLevel(_ numeric: Int) -> StructuredLogLevel {
        if numeric <= 10 { return .trace }
        if numeric <= 20 { return .debug }
        if numeric <= 30 { return .info }
        if numeric <= 40 { return .warn }
        if numeric <= 50 { return .error }
        return .fatal
    }

    private static func mapLevelValue(_ value: Any) -> StructuredLogLevel {
        if let str = value as? String {
            return mapLevelString(str)
        }
        if isJSONBoolean(value) {
            return .unknown
        }
        if let num = value as? NSNumber {
            let dbl = num.doubleValue
            guard dbl.isFinite else { return .unknown }
            let clamped = min(max(dbl, 0.0), 100.0)
            return mapNumericLevel(Int(clamped))
        }
        if let intVal = value as? Int {
            return mapNumericLevel(intVal)
        }
        if let dblVal = value as? Double {
            guard dblVal.isFinite else { return .unknown }
            let clamped = min(max(dblVal, 0.0), 100.0)
            return mapNumericLevel(Int(clamped))
        }
        return .unknown
    }

    private static func mapLevelString(_ raw: String) -> StructuredLogLevel {
        let lower = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]:"))).lowercased()
        switch lower {
        case "trace", "trc", "verbose":
            return .trace
        case "debug", "dbg":
            return .debug
        case "info", "inf", "information", "notice":
            return .info
        case "warn", "warning", "wrn":
            return .warn
        case "error", "err", "fail", "failure":
            return .error
        case "fatal", "crit", "critical", "emerg", "emergency", "alert", "panic":
            return .fatal
        default:
            return .unknown
        }
    }

    private static func parseLogfmtLine(_ trimmed: String, rawLine: String, lineIndex: Int) -> StructuredLogEntry? {
        let chars = Array(trimmed)
        let count = chars.count
        var i = 0
        var pairs: [(String, String)] = []

        while i < count {
            while i < count && chars[i].isWhitespace { i += 1 }
            if i >= count { break }

            let keyStart = i
            while i < count && !chars[i].isWhitespace && chars[i] != "=" {
                i += 1
            }
            if i >= count || chars[i] != "=" || i == keyStart {
                return nil
            }
            let key = String(chars[keyStart..<i])
            guard key.unicodeScalars.allSatisfy({ s in
                let v = s.value
                return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95 || v == 45 || v == 46
            }) else {
                return nil
            }
            i += 1 // skip '='

            var val = ""
            if i < count && chars[i] == "\"" {
                i += 1
                while i < count && chars[i] != "\"" {
                    if chars[i] == "\\" && i + 1 < count {
                        i += 1
                    }
                    val.append(chars[i])
                    i += 1
                }
                if i < count && chars[i] == "\"" {
                    i += 1
                }
            } else {
                let valStart = i
                while i < count && !chars[i].isWhitespace {
                    i += 1
                }
                val = String(chars[valStart..<i])
            }
            pairs.append((key, val))
        }

        guard pairs.count >= 2 else { return nil }

        var level: StructuredLogLevel = .unknown
        var timestamp: String? = nil
        var service: String? = nil
        var message: String? = nil
        var fields: [String: String] = [:]

        for (k, v) in pairs {
            switch k.lowercased() {
            case "level", "lvl", "severity":
                let mapped = mapLevelString(v)
                if mapped != .unknown {
                    level = mapped
                } else if let num = Int(v) {
                    level = mapNumericLevel(num)
                } else {
                    fields[k] = v
                }
            case "ts", "time", "timestamp":
                timestamp = v
            case "service", "component", "logger", "app":
                service = v
            case "msg", "message":
                message = v
            default:
                fields[k] = v
            }
        }

        return StructuredLogEntry(
            id: lineIndex,
            timestamp: timestamp,
            level: level,
            service: service,
            message: message ?? trimmed,
            fields: fields,
            isJSON: false,
            rawLine: rawLine
        )
    }

    private static func parsePlainOrSyslogLine(_ trimmed: String, rawLine: String, lineIndex: Int) -> StructuredLogEntry {
        var working = trimmed
        var timestamp: String? = nil
        var service: String? = nil
        var level: StructuredLogLevel = .unknown

        let nsWork = working as NSString
        if let regex = DebugCoreRegex.isoTimestamp,
           let match = regex.firstMatch(in: working, options: [], range: NSRange(location: 0, length: nsWork.length)) {
            timestamp = nsWork.substring(with: match.range(at: 1))
            working = nsWork.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            let nsAfterISO = working as NSString
            if let uRegex = DebugCoreRegex.isoUnit,
               let uMatch = uRegex.firstMatch(in: working, options: [], range: NSRange(location: 0, length: nsAfterISO.length)) {
                let candidateSvc = nsAfterISO.substring(with: uMatch.range(at: 1))
                if !candidateSvc.hasPrefix("[") && mapLevelString(candidateSvc) == .unknown {
                    service = candidateSvc
                    working = nsAfterISO.substring(with: uMatch.range(at: 2)).trimmingCharacters(in: .whitespaces)
                }
            }
        } else if let regex = DebugCoreRegex.syslog,
                  let match = regex.firstMatch(in: working, options: [], range: NSRange(location: 0, length: nsWork.length)) {
            timestamp = nsWork.substring(with: match.range(at: 1))
            service = nsWork.substring(with: match.range(at: 3))
            working = nsWork.substring(with: match.range(at: 4)).trimmingCharacters(in: .whitespaces)
        }

        let nsWorking = working as NSString
        if let regex = DebugCoreRegex.levelPrefix,
           let match = regex.firstMatch(in: working, options: [], range: NSRange(location: 0, length: nsWorking.length)) {
            let tokenRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            if tokenRange.location != NSNotFound {
                level = mapLevelString(nsWorking.substring(with: tokenRange))
            }
            if match.range(at: 3).location != NSNotFound {
                let rest = nsWorking.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    working = rest
                }
            }
        } else {
            let upper = working.uppercased()
            if upper.contains("FATAL") || upper.contains("PANIC") || upper.contains("CRITICAL") {
                level = .fatal
            } else if upper.contains("ERROR") || upper.contains("EXCEPTION") {
                level = .error
            } else if upper.contains("WARN") {
                level = .warn
            } else if upper.contains("DEBUG") {
                level = .debug
            } else if upper.contains("INFO") {
                level = .info
            }
        }

        return StructuredLogEntry(
            id: lineIndex,
            timestamp: timestamp,
            level: level,
            service: service,
            message: working.isEmpty ? trimmed : working,
            fields: [:],
            isJSON: false,
            rawLine: rawLine
        )
    }
}

// MARK: - #24 CP Auto Stress-Tester
