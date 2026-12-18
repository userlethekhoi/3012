import Foundation

// MARK: - Hoisted Compiled Regular Expressions

enum DevOpsCoreRegex {
    static let ansi = try? NSRegularExpression(pattern: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#, options: [])
    static let ssProcess = try? NSRegularExpression(pattern: #"users:\(\("([^"]+)""#, options: [])
    static let netstatProcess = try? NSRegularExpression(pattern: #"^\d+/(.+)$"#, options: [])
    static let loadAverage = try? NSRegularExpression(
        pattern: #"load averages?:\s*(.+)$"#,
        options: [.caseInsensitive]
    )
    static let openSSLDate = try? NSRegularExpression(
        pattern: #"^([A-Za-z]{3})\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})\s+(\d{4})(?:\s+([A-Za-z0-9_+\-]+))?$"#,
        options: []
    )
    static let isoDate = try? NSRegularExpression(
        pattern: #"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?$"#,
        options: []
    )
    static let lsLongISO = try? NSRegularExpression(
        pattern: #"^([\-dlcbps][rwxstST\-]{9}[+@.]?)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})\s+(.+)$"#,
        options: []
    )
    static let lsLongBSD = try? NSRegularExpression(
        pattern: #"^([\-dlcbps][rwxstST\-]{9}[+@.]?)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+([A-Z][a-z]{2}\s+\d{1,2}\s+(?:\d{2}:\d{2}|\d{4}))\s+(.+)$"#,
        options: []
    )
}

// MARK: - Shared Private Helpers

func devOpsShellSingleQuote(_ raw: String) -> String {
    "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func devOpsContainsControlOrNewline(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v < 0x20 || v == 0x7F || v == 0x85 || v == 0x2028 || v == 0x2029 {
            return true
        }
    }
    return false
}

func devOpsContainsWhitespaceOrControl(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v <= 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 || scalar.properties.isWhitespace {
            return true
        }
    }
    return false
}

func devOpsStripANSI(_ text: String) -> String {
    guard text.contains("\u{1B}"), let regex = DevOpsCoreRegex.ansi else { return text }
    let ns = text as NSString
    return regex.stringByReplacingMatches(
        in: text,
        options: [],
        range: NSRange(location: 0, length: ns.length),
        withTemplate: ""
    )
}

func devOpsWrapWithTimeout(_ command: String, envPrefix: String = "", seconds: Int) -> String {
    let clamped = max(1, min(seconds, 600))
    let prefix = envPrefix.isEmpty ? "" : "\(envPrefix) "
    return "if command -v timeout >/dev/null 2>&1; then \(prefix)timeout \(clamped)s \(command); else \(prefix)\(command); fi"
}

func devOpsPipeCappedPreservingExit(_ producer: String, bytes: Int = 524288) -> String {
    "{ { ( ( \(producer) ) 2>&1; printf '%s\\n' \"$?\" >&3; ) | head -c \(bytes) >&4; } 3>&1 | { read _rc; [ \"${_rc:-1}\" -eq 141 ] && exit 0; exit \"${_rc:-1}\"; }; } 4>&1"
}

func devOpsIsASCIIAlphaNum(_ value: UInt32) -> Bool {
    (value >= 48 && value <= 57) || (value >= 65 && value <= 90) || (value >= 97 && value <= 122)
}

func devOpsJSONNumberToDouble(_ value: Any?) -> Double? {
    guard let value else { return nil }
    #if os(Linux)
    if value is Bool { return nil }
    #else
    if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
        return nil
    }
    #endif
    if let d = value as? Double { return d.isFinite ? d : nil }
    if let i = value as? Int { return Double(i) }
    if let i64 = value as? Int64 { return Double(i64) }
    if let u64 = value as? UInt64 { return Double(u64) }
    if let n = value as? NSNumber {
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }
    return nil
}

func devOpsFormatUTCISO8601(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone.current
    let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let y = comps.year ?? 1970
    let mo = comps.month ?? 1
    let d = comps.day ?? 1
    let h = comps.hour ?? 0
    let mi = comps.minute ?? 0
    let s = comps.second ?? 0
    return String(format: "%04d-%02d-%02dT%02d:%02d:%02dZ", y, mo, d, h, mi, s)
}

func devOpsParseOpenSSLDate(_ rawText: String) -> Date? {
    let collapsed = rawText
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .split(whereSeparator: { $0 == " " || $0 == "\t" })
        .joined(separator: " ")
    guard !collapsed.isEmpty else { return nil }

    let monthMap: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4,
        "may": 5, "jun": 6, "jul": 7, "aug": 8,
        "sep": 9, "oct": 10, "nov": 11, "dec": 12
    ]

    var calendar = Calendar(identifier: .gregorian)
    let utc = TimeZone(secondsFromGMT: 0) ?? TimeZone.current
    calendar.timeZone = utc

    let ns = collapsed as NSString
    let fullRange = NSRange(location: 0, length: ns.length)

    if let regex = DevOpsCoreRegex.openSSLDate,
       let match = regex.firstMatch(in: collapsed, options: [], range: fullRange) {
        let monthStr = ns.substring(with: match.range(at: 1)).lowercased()
        guard let month = monthMap[monthStr],
              let day = Int(ns.substring(with: match.range(at: 2))),
              let hour = Int(ns.substring(with: match.range(at: 3))),
              let minute = Int(ns.substring(with: match.range(at: 4))),
              let second = Int(ns.substring(with: match.range(at: 5))),
              let year = Int(ns.substring(with: match.range(at: 6))) else {
            return nil
        }
        return devOpsValidatedUTCDate(
            calendar: calendar,
            utc: utc,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
    }

    if let isoRegex = DevOpsCoreRegex.isoDate,
       let match = isoRegex.firstMatch(in: collapsed, options: [], range: fullRange) {
        guard let year = Int(ns.substring(with: match.range(at: 1))),
              let month = Int(ns.substring(with: match.range(at: 2))),
              let day = Int(ns.substring(with: match.range(at: 3))),
              let hour = Int(ns.substring(with: match.range(at: 4))),
              let minute = Int(ns.substring(with: match.range(at: 5))),
              let second = Int(ns.substring(with: match.range(at: 6))) else {
            return nil
        }
        return devOpsValidatedUTCDate(
            calendar: calendar,
            utc: utc,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
    }

    return nil
}

private func devOpsValidatedUTCDate(
    calendar: Calendar,
    utc: TimeZone,
    year: Int,
    month: Int,
    day: Int,
    hour: Int,
    minute: Int,
    second: Int
) -> Date? {
    guard (1970...9999).contains(year),
          (1...12).contains(month),
          (1...31).contains(day),
          (0...23).contains(hour),
          (0...59).contains(minute),
          (0...59).contains(second) else {
        return nil
    }
    var comps = DateComponents()
    comps.timeZone = utc
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = second
    guard let date = calendar.date(from: comps) else { return nil }
    let check = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    guard check.year == year,
          check.month == month,
          check.day == day,
          check.hour == hour,
          check.minute == minute,
          check.second == second else {
        return nil
    }
    return date
}

// MARK: - #25 Docker & Compose
