import Foundation

// MARK: - Hoisted Compiled Regular Expressions

private enum DevOpsCoreRegex {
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

private func devOpsShellSingleQuote(_ raw: String) -> String {
    "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func devOpsContainsControlOrNewline(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v < 0x20 || v == 0x7F || v == 0x85 || v == 0x2028 || v == 0x2029 {
            return true
        }
    }
    return false
}

private func devOpsContainsWhitespaceOrControl(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v <= 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 || scalar.properties.isWhitespace {
            return true
        }
    }
    return false
}

private func devOpsStripANSI(_ text: String) -> String {
    guard text.contains("\u{1B}"), let regex = DevOpsCoreRegex.ansi else { return text }
    let ns = text as NSString
    return regex.stringByReplacingMatches(
        in: text,
        options: [],
        range: NSRange(location: 0, length: ns.length),
        withTemplate: ""
    )
}

private func devOpsWrapWithTimeout(_ command: String, envPrefix: String = "", seconds: Int) -> String {
    let clamped = max(1, min(seconds, 600))
    let prefix = envPrefix.isEmpty ? "" : "\(envPrefix) "
    return "if command -v timeout >/dev/null 2>&1; then \(prefix)timeout \(clamped)s \(command); else \(prefix)\(command); fi"
}

private func devOpsPipeCappedPreservingExit(_ producer: String, bytes: Int = 524288) -> String {
    "{ { ( ( \(producer) ) 2>&1; printf '%s\\n' \"$?\" >&3; ) | head -c \(bytes) >&4; } 3>&1 | { read _rc; [ \"${_rc:-1}\" -eq 141 ] && exit 0; exit \"${_rc:-1}\"; }; } 4>&1"
}

private func devOpsIsASCIIAlphaNum(_ value: UInt32) -> Bool {
    (value >= 48 && value <= 57) || (value >= 65 && value <= 90) || (value >= 97 && value <= 122)
}

private func devOpsJSONNumberToDouble(_ value: Any?) -> Double? {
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

private func devOpsFormatUTCISO8601(_ date: Date) -> String {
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

private func devOpsParseOpenSSLDate(_ rawText: String) -> Date? {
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

public struct DockerContainerInfo: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let image: String
    public let status: String
    public let state: String
    public let ports: String

    public var isRunning: Bool {
        state.lowercased() == "running"
    }

    public init(
        id: String,
        name: String,
        image: String,
        status: String,
        state: String,
        ports: String
    ) {
        self.id = id
        self.name = name
        self.image = image
        self.status = status
        self.state = state
        self.ports = ports
    }
}

public enum DockerAction: Equatable, Sendable {
    case start
    case stop
    case restart
    case logs(tail: Int)
    case composePs
    case composeUp
    case composeDown
}

public enum DockerOutputParser {
    public static let listContainersCommand: String =
        "docker ps -a --format '{{.ID}}\\t{{.Names}}\\t{{.Image}}\\t{{.Status}}\\t{{.State}}\\t{{.Ports}}'"

    public static func buildListContainersCommand() -> String {
        devOpsWrapWithTimeout(listContainersCommand, seconds: 30)
    }

    public static func isValidContainerIDOrName(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        let scalars = Array(value.unicodeScalars)
        guard let first = scalars.first, devOpsIsASCIIAlphaNum(first.value) else {
            return false
        }
        for scalar in scalars.dropFirst() {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 95 || v == 46 || v == 45 { // _ . -
                continue
            }
            return false
        }
        return true
    }

    public static func parseContainers(_ output: String) -> [DockerContainerInfo] {
        let cleaned = devOpsStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")
        var result: [DockerContainerInfo] = []
        var seenIDs: Set<String> = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("[Process exited")
                || line.hasPrefix("[SSH Error]")
                || line.hasPrefix("Chưa kết nối")
                || line.hasPrefix("Cannot connect")
                || line.hasPrefix("CONTAINER ID") {
                continue
            }
            let parts = rawLine.split(separator: "\t", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard parts.count >= 5 else { continue }
            let id = parts[0]
            let name = parts[1]
            let image = parts[2]
            let status = parts[3]
            let state = parts[4]
            let ports = parts.count >= 6 ? parts[5...].joined(separator: ", ") : ""
            guard !id.isEmpty, !name.isEmpty, isValidContainerIDOrName(id) else { continue }
            guard seenIDs.insert(id).inserted else { continue }
            result.append(DockerContainerInfo(
                id: id,
                name: name,
                image: image,
                status: status,
                state: state,
                ports: ports
            ))
        }
        return result
    }

    public static func buildContainerActionCommand(action: DockerAction, container: String?) -> String? {
        switch action {
        case .start:
            guard let target = container, isValidContainerIDOrName(target) else { return nil }
            return devOpsWrapWithTimeout("docker start \(devOpsShellSingleQuote(target))", seconds: 30)
        case .stop:
            guard let target = container, isValidContainerIDOrName(target) else { return nil }
            return devOpsWrapWithTimeout("docker stop \(devOpsShellSingleQuote(target))", seconds: 30)
        case .restart:
            guard let target = container, isValidContainerIDOrName(target) else { return nil }
            return devOpsWrapWithTimeout("docker restart \(devOpsShellSingleQuote(target))", seconds: 30)
        case .logs(let tail):
            guard let target = container, isValidContainerIDOrName(target) else { return nil }
            let clampedTail = max(10, min(tail, 500))
            let timed = devOpsWrapWithTimeout(
                "docker logs --tail \(clampedTail) \(devOpsShellSingleQuote(target)) 2>&1",
                seconds: 30
            )
            return "(\(timed)) | tail -c 524288"
        case .composePs:
            return composeCommand("ps")
        case .composeUp:
            return composeCommand("up -d")
        case .composeDown:
            return composeCommand("down")
        }
    }

    private static func composeCommand(_ subcommand: String) -> String {
        let v2 = devOpsWrapWithTimeout("docker compose \(subcommand)", seconds: 30)
        let v1 = devOpsWrapWithTimeout("docker-compose \(subcommand)", seconds: 30)
        return "if docker compose version >/dev/null 2>&1; then \(v2); else \(v1); fi"
    }
}

// MARK: - #26 VPS Ops Dashboard

public struct VPSDiskUsage: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(filesystem)|\(mountPoint)" }
    public let filesystem: String
    public let totalKilobytes: UInt64
    public let usedKilobytes: UInt64
    public let availableKilobytes: UInt64
    public let usedPercent: Int
    public let mountPoint: String

    public init(
        filesystem: String,
        totalKilobytes: UInt64,
        usedKilobytes: UInt64,
        availableKilobytes: UInt64,
        usedPercent: Int,
        mountPoint: String
    ) {
        self.filesystem = filesystem
        self.totalKilobytes = totalKilobytes
        self.usedKilobytes = usedKilobytes
        self.availableKilobytes = availableKilobytes
        self.usedPercent = max(0, min(100, usedPercent))
        self.mountPoint = mountPoint
    }
}

public struct VPSMemoryUsage: Codable, Equatable, Sendable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let availableBytes: UInt64

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0.0 }
        return min(100.0, max(0.0, (Double(usedBytes) / Double(totalBytes)) * 100.0))
    }

    public init(totalBytes: UInt64, usedBytes: UInt64, availableBytes: UInt64) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
    }
}

public struct VPSListeningPort: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(proto)|\(localAddress)|\(port)|\(processName)" }
    public let proto: String
    public let localAddress: String
    public let port: Int
    public let processName: String

    public init(proto: String, localAddress: String, port: Int, processName: String) {
        self.proto = proto
        self.localAddress = localAddress
        self.port = port
        self.processName = processName
    }
}

public enum VPSServiceManagerKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case systemd
    case pm2

    public var id: String { rawValue }
}

public enum VPSServiceAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case start
    case stop
    case restart
    case status

    public var id: String { rawValue }
}

public struct VPSServiceStatus: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(manager.rawValue)|\(name)" }
    public let manager: VPSServiceManagerKind
    public let name: String
    public let state: String
    public let subState: String
    public let description: String

    public var isHealthy: Bool {
        let lower = state.lowercased()
        return lower == "active" || lower == "online"
    }

    public init(
        manager: VPSServiceManagerKind,
        name: String,
        state: String,
        subState: String,
        description: String
    ) {
        self.manager = manager
        self.name = name
        self.state = state
        self.subState = subState
        self.description = description
    }
}

public struct VPSSSLCertStatus: Identifiable, Codable, Equatable, Sendable {
    public var id: String { host }
    public let host: String
    public let subject: String
    public let notBeforeText: String?
    public let notAfterText: String
    public let expiresAt: Date
    public let daysRemaining: Int
    public let isExpiringSoon: Bool
    public let isExpired: Bool

    public init(
        host: String,
        subject: String,
        notBeforeText: String?,
        notAfterText: String,
        expiresAt: Date,
        daysRemaining: Int,
        isExpiringSoon: Bool,
        isExpired: Bool
    ) {
        self.host = host
        self.subject = subject
        self.notBeforeText = notBeforeText
        self.notAfterText = notAfterText
        self.expiresAt = expiresAt
        self.daysRemaining = daysRemaining
        self.isExpiringSoon = isExpiringSoon
        self.isExpired = isExpired
    }
}

public struct VPSOpsSnapshot: Equatable, Sendable {
    public let loadAverage: String
    public let uptimeSummary: String
    public let disks: [VPSDiskUsage]
    public let memory: VPSMemoryUsage?
    public let listeningPorts: [VPSListeningPort]
    public let services: [VPSServiceStatus]

    public init(
        loadAverage: String,
        uptimeSummary: String,
        disks: [VPSDiskUsage],
        memory: VPSMemoryUsage?,
        listeningPorts: [VPSListeningPort],
        services: [VPSServiceStatus]
    ) {
        self.loadAverage = loadAverage
        self.uptimeSummary = uptimeSummary
        self.disks = disks
        self.memory = memory
        self.listeningPorts = listeningPorts
        self.services = services
    }
}

public enum VPSOpsParser {
    public static let snapshotCommand: String = """
    _r10() { if command -v timeout >/dev/null 2>&1; then timeout 10s "$@"; else "$@"; fi; }
    printf '===3012_OPS_UPTIME===\\n'
    uptime 2>/dev/null || true
    printf '===3012_OPS_DF===\\n'
    _r10 df -P -k 2>/dev/null || true
    printf '===3012_OPS_FREE===\\n'
    free -b 2>/dev/null || true
    printf '===3012_OPS_PORTS===\\n'
    (_r10 ss -tulpn 2>/dev/null || _r10 netstat -tulpn 2>/dev/null || true) | head -n 120
    printf '===3012_OPS_SYSTEMD===\\n'
    if command -v systemctl >/dev/null 2>&1; then _r10 systemctl list-units --type=service --all --no-pager --no-legend 2>/dev/null | head -n 120; fi
    printf '===3012_OPS_PM2===\\n'
    if command -v pm2 >/dev/null 2>&1; then _r10 pm2 jlist 2>/dev/null | head -c 262144; fi
    printf '\\n===3012_OPS_END===\\n'
    """

    public static func isValidServiceName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128, !name.hasPrefix("-") else {
            return false
        }
        for scalar in name.unicodeScalars {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v)
                || v == 95 || v == 46 || v == 58 || v == 64 || v == 45 { // _ . : @ -
                continue
            }
            return false
        }
        return true
    }

    public static func isValidSSLHostname(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253,
              !host.hasPrefix("-"),
              !host.hasPrefix("."),
              !host.hasSuffix("."),
              !host.contains("..") else {
            return false
        }
        for scalar in host.unicodeScalars {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 46 || v == 45 { // . -
                continue
            }
            return false
        }
        return true
    }

    public static func buildServiceActionCommand(
        manager: VPSServiceManagerKind,
        serviceName: String,
        action: VPSServiceAction
    ) -> String? {
        guard isValidServiceName(serviceName) else { return nil }
        let quoted = devOpsShellSingleQuote(serviceName)
        switch manager {
        case .systemd:
            switch action {
            case .status:
                return devOpsWrapWithTimeout("systemctl status --no-pager \(quoted)", seconds: 20)
            case .start, .stop, .restart:
                let rootCmd = devOpsWrapWithTimeout("systemctl \(action.rawValue) \(quoted)", seconds: 30)
                let sudoCmd = devOpsWrapWithTimeout("sudo -n systemctl \(action.rawValue) \(quoted)", seconds: 30)
                return "if [ \"$(id -u)\" -eq 0 ] || ! command -v sudo >/dev/null 2>&1; then \(rootCmd); else \(sudoCmd); fi"
            }
        case .pm2:
            switch action {
            case .start:
                return devOpsWrapWithTimeout("pm2 start \(quoted)", seconds: 30)
            case .stop:
                return devOpsWrapWithTimeout("pm2 stop \(quoted)", seconds: 30)
            case .restart:
                return devOpsWrapWithTimeout("pm2 restart \(quoted)", seconds: 30)
            case .status:
                return devOpsWrapWithTimeout("pm2 describe \(quoted)", seconds: 20)
            }
        }
    }

    public static func buildSSLCheckCommand(host: String, port: Int = 443) -> String? {
        guard isValidSSLHostname(host), (1...65535).contains(port) else {
            return nil
        }
        let quotedHost = devOpsShellSingleQuote(host)
        let quotedConnect = devOpsShellSingleQuote("\(host):\(port)")
        let sClient = "openssl s_client -servername \(quotedHost) -connect \(quotedConnect) </dev/null 2>/dev/null"
        let timed = devOpsWrapWithTimeout(sClient, seconds: 10)
        return "(\(timed)) | openssl x509 -noout -dates -subject"
    }

    public static func parseSSLCertOutput(
        _ output: String,
        host: String,
        now: Date = Date()
    ) -> VPSSSLCertStatus? {
        let cleaned = devOpsStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")

        var notBeforeText: String?
        var notAfterText: String?
        var subject: String = host

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("notBefore=") {
                notBeforeText = String(line.dropFirst("notBefore=".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("notAfter=") {
                notAfterText = String(line.dropFirst("notAfter=".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("subject=") {
                let rawSubj = String(line.dropFirst("subject=".count)).trimmingCharacters(in: .whitespaces)
                if !rawSubj.isEmpty {
                    subject = rawSubj
                }
            }
        }

        guard let rawNotAfter = notAfterText,
              let expiresAt = devOpsParseOpenSSLDate(rawNotAfter) else {
            return nil
        }

        let diffSeconds = expiresAt.timeIntervalSince(now)
        guard diffSeconds.isFinite else { return nil }
        let rawDays = floor(diffSeconds / 86_400.0)
        guard rawDays.isFinite else { return nil }
        let clampedDays = min(max(rawDays, -365_000.0), 365_000.0)
        let daysRemaining = Int(clampedDays)
        let isExpired = expiresAt < now
        let isExpiringSoon = daysRemaining <= 21

        return VPSSSLCertStatus(
            host: host,
            subject: subject,
            notBeforeText: notBeforeText,
            notAfterText: rawNotAfter,
            expiresAt: expiresAt,
            daysRemaining: daysRemaining,
            isExpiringSoon: isExpiringSoon,
            isExpired: isExpired
        )
    }

    public static func parseSnapshot(_ output: String) -> VPSOpsSnapshot {
        let cleaned = devOpsStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")

        enum Section {
            case none
            case uptime
            case df
            case free
            case ports
            case systemd
            case pm2
        }

        var current: Section = .none
        var uptimeLines: [String] = []
        var dfLines: [String] = []
        var freeLines: [String] = []
        var portLines: [String] = []
        var systemdLines: [String] = []
        var pm2Lines: [String] = []

        lineLoop: for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            switch trimmed {
            case "===3012_OPS_UPTIME===":
                current = .uptime
                continue
            case "===3012_OPS_DF===":
                current = .df
                continue
            case "===3012_OPS_FREE===":
                current = .free
                continue
            case "===3012_OPS_PORTS===":
                current = .ports
                continue
            case "===3012_OPS_SYSTEMD===":
                current = .systemd
                continue
            case "===3012_OPS_PM2===":
                current = .pm2
                continue
            case "===3012_OPS_END===":
                break lineLoop
            default:
                break
            }

            switch current {
            case .none: break
            case .uptime: uptimeLines.append(rawLine)
            case .df: dfLines.append(rawLine)
            case .free: freeLines.append(rawLine)
            case .ports: portLines.append(rawLine)
            case .systemd: systemdLines.append(rawLine)
            case .pm2: pm2Lines.append(rawLine)
            }
        }

        let (uptimeSummary, loadAverage) = parseUptime(uptimeLines)
        let disks = parseDisks(dfLines)
        let memory = parseMemory(freeLines)
        let listeningPorts = parseListeningPorts(portLines)
        let services = parseSystemdServices(systemdLines) + parsePM2Services(pm2Lines)

        return VPSOpsSnapshot(
            loadAverage: loadAverage,
            uptimeSummary: uptimeSummary,
            disks: disks,
            memory: memory,
            listeningPorts: listeningPorts,
            services: services
        )
    }

    private static func parseUptime(_ lines: [String]) -> (summary: String, load: String) {
        let nonEmpty = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = nonEmpty.first else {
            return ("", "")
        }
        var load = ""
        if let regex = DevOpsCoreRegex.loadAverage {
            let ns = first as NSString
            if let match = regex.firstMatch(in: first, options: [], range: NSRange(location: 0, length: ns.length)) {
                load = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (first, load)
    }

    private static func parseDisks(_ lines: [String]) -> [VPSDiskUsage] {
        var result: [VPSDiskUsage] = []
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("Filesystem") else { continue }
            let fields = splitLeadingColumns(trimmed, count: 5)
            guard fields.count == 6 else { continue }
            guard let total = UInt64(fields[1]),
                  let used = UInt64(fields[2]),
                  let avail = UInt64(fields[3]) else {
                continue
            }
            let pctDigits = fields[4].replacingOccurrences(of: "%", with: "")
            let fallbackPct: Int
            if total > 0 {
                let ratio = (Double(used) / Double(total)) * 100.0
                fallbackPct = ratio.isFinite ? Int(min(100.0, max(0.0, ratio))) : 0
            } else {
                fallbackPct = 0
            }
            let pct = Int(pctDigits) ?? fallbackPct
            result.append(VPSDiskUsage(
                filesystem: fields[0],
                totalKilobytes: total,
                usedKilobytes: used,
                availableKilobytes: avail,
                usedPercent: pct,
                mountPoint: fields[5]
            ))
        }
        return result
    }

    private static func parseMemory(_ lines: [String]) -> VPSMemoryUsage? {
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("mem:") else { continue }
            let cols = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard cols.count >= 4,
                  let total = UInt64(cols[1]),
                  let used = UInt64(cols[2]),
                  let freeCol = UInt64(cols[3]) else {
                continue
            }
            let avail: UInt64
            if cols.count >= 7, let parsedAvail = UInt64(cols[6]) {
                avail = parsedAvail
            } else {
                avail = freeCol
            }
            return VPSMemoryUsage(totalBytes: total, usedBytes: used, availableBytes: avail)
        }
        return nil
    }

    private static func parseListeningPorts(_ lines: [String]) -> [VPSListeningPort] {
        var result: [VPSListeningPort] = []
        var seen: Set<String> = []

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let cols = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard cols.count >= 5 else { continue }

            let proto = cols[0].lowercased()
            guard proto == "tcp" || proto == "tcp6" || proto == "udp" || proto == "udp6" else {
                continue
            }

            let localEndpoint: String
            var processName = ""

            if Int(cols[1]) != nil {
                // netstat -tulpn: Proto Recv-Q Send-Q LocalAddress ForeignAddress [State] [PID/Prog]
                localEndpoint = cols[3]
                if let procToken = cols.dropFirst(4).first(where: { $0.contains("/") }) {
                    let ns = procToken as NSString
                    if let regex = DevOpsCoreRegex.netstatProcess,
                       let match = regex.firstMatch(in: procToken, options: [], range: NSRange(location: 0, length: ns.length)) {
                        processName = ns.substring(with: match.range(at: 1))
                            .trimmingCharacters(in: CharacterSet(charactersIn: " :"))
                    }
                }
            } else {
                // ss -tulpn: Netid State Recv-Q Send-Q LocalAddress:Port PeerAddress:Port [Process]
                localEndpoint = cols[4]
                if cols.count >= 7 {
                    let procChunk = cols[6...].joined(separator: " ")
                    let ns = procChunk as NSString
                    if let regex = DevOpsCoreRegex.ssProcess,
                       let match = regex.firstMatch(in: procChunk, options: [], range: NSRange(location: 0, length: ns.length)) {
                        processName = ns.substring(with: match.range(at: 1))
                    }
                }
            }

            guard let colonIdx = localEndpoint.lastIndex(of: ":") else { continue }
            let portStr = String(localEndpoint[localEndpoint.index(after: colonIdx)...])
            guard let portNum = Int(portStr), (1...65535).contains(portNum) else { continue }
            var addr = String(localEndpoint[..<colonIdx])
            if addr.hasPrefix("[") && addr.hasSuffix("]") {
                addr = String(addr.dropFirst().dropLast())
            }

            let item = VPSListeningPort(
                proto: proto,
                localAddress: addr.isEmpty ? "*" : addr,
                port: portNum,
                processName: processName
            )
            if seen.insert(item.id).inserted {
                result.append(item)
            }
        }

        return result.sorted { lhs, rhs in
            if lhs.port != rhs.port { return lhs.port < rhs.port }
            return lhs.proto < rhs.proto
        }
    }

    private static func parseSystemdServices(_ lines: [String]) -> [VPSServiceStatus] {
        var result: [VPSServiceStatus] = []
        var seen: Set<String> = []

        for rawLine in lines {
            var trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("●") || trimmed.hasPrefix("*") {
                trimmed = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            let fields = splitLeadingColumns(trimmed, count: 4)
            guard fields.count >= 4 else { continue }
            let unit = fields[0]
            let activeState = fields[2]
            let subState = fields[3]
            let desc = fields.count >= 5 ? fields[4] : ""
            guard unit.hasSuffix(".service"), isValidServiceName(unit) else { continue }
            let status = VPSServiceStatus(
                manager: .systemd,
                name: unit,
                state: activeState,
                subState: subState,
                description: desc
            )
            if seen.insert(status.id).inserted {
                result.append(status)
            }
        }
        return result
    }

    private static func parsePM2Services(_ lines: [String]) -> [VPSServiceStatus] {
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return [] }

        // Skip leading PM2 daemon banners like "[PM2] Spawning PM2 daemon..." by locating the JSON array payload.
        let jsonSlice: String?
        if let lineStartIdx = lines.firstIndex(where: { line in
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            return t == "[]" || t.hasPrefix("[{") || t == "["
        }) {
            let tail = lines[lineStartIdx...].joined(separator: "\n")
            if let openIdx = tail.firstIndex(of: "["),
               let closeIdx = tail.lastIndex(of: "]"),
               openIdx <= closeIdx {
                jsonSlice = String(tail[openIdx...closeIdx])
            } else {
                jsonSlice = nil
            }
        } else if let arrayRange = joined.range(of: "[{"),
                  let closeIdx = joined.lastIndex(of: "]"),
                  arrayRange.lowerBound <= closeIdx {
            jsonSlice = String(joined[arrayRange.lowerBound...closeIdx])
        } else if joined.contains("[]") {
            jsonSlice = "[]"
        } else {
            jsonSlice = nil
        }

        guard let slice = jsonSlice,
              let data = slice.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data, options: []) as? [[String: Any]] else {
            return []
        }

        var result: [VPSServiceStatus] = []
        var seen: Set<String> = []
        for entry in array {
            guard let name = entry["name"] as? String, isValidServiceName(name) else { continue }
            let pm2Env = entry["pm2_env"] as? [String: Any]
            let state = (pm2Env?["status"] as? String) ?? "unknown"
            let pid = (entry["pid"] as? Int) ?? 0
            let restarts = (pm2Env?["restart_time"] as? Int) ?? 0
            let status = VPSServiceStatus(
                manager: .pm2,
                name: name,
                state: state,
                subState: pid > 0 ? "pid:\(pid)" : "stopped",
                description: "restarts: \(restarts)"
            )
            if seen.insert(status.id).inserted {
                result.append(status)
            }
        }
        return result
    }

    private static func splitLeadingColumns(_ line: String, count: Int) -> [String] {
        var result: [String] = []
        var idx = line.startIndex
        let end = line.endIndex

        while result.count < count && idx < end {
            while idx < end && (line[idx] == " " || line[idx] == "\t") {
                idx = line.index(after: idx)
            }
            guard idx < end else { break }
            let tokenStart = idx
            while idx < end && line[idx] != " " && line[idx] != "\t" {
                idx = line.index(after: idx)
            }
            result.append(String(line[tokenStart..<idx]))
        }

        while idx < end && (line[idx] == " " || line[idx] == "\t") {
            idx = line.index(after: idx)
        }
        if idx < end {
            result.append(String(line[idx..<end]))
        }
        return result
    }
}

// MARK: - #27 Multi-DB Studio over SSH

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

public enum CloudDeployProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case cloudflarePages
    case vercel
    case railway
    case render

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cloudflarePages: return "Cloudflare Pages"
        case .vercel: return "Vercel"
        case .railway: return "Railway"
        case .render: return "Render"
        }
    }

    public var allowedAPIHost: String {
        switch self {
        case .cloudflarePages: return "api.cloudflare.com"
        case .vercel: return "api.vercel.com"
        case .railway: return "backboard.railway.com"
        case .render: return "api.render.com"
        }
    }

    public var requiresAccountID: Bool {
        self == .cloudflarePages
    }
}

public struct CloudAPIRequestSpec: Equatable, Sendable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data?

    public init(
        url: URL,
        method: String,
        headers: [String: String],
        body: Data? = nil
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }
}

public struct CloudDeploymentRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let provider: CloudDeployProvider
    public let status: String
    public let environment: String
    public let previewURL: String?
    public let commitMessage: String?
    public let createdAtText: String

    public init(
        id: String,
        provider: CloudDeployProvider,
        status: String,
        environment: String,
        previewURL: String?,
        commitMessage: String?,
        createdAtText: String
    ) {
        self.id = id
        self.provider = provider
        self.status = status
        self.environment = environment
        self.previewURL = previewURL
        self.commitMessage = commitMessage
        self.createdAtText = createdAtText
    }
}

public enum CloudDeployCore {
    public static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        for scalar in value.unicodeScalars {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 95 || v == 45 { // _ -
                continue
            }
            return false
        }
        return true
    }

    public static func isValidBearerToken(_ token: String) -> Bool {
        guard !token.isEmpty,
              token.count <= 4096,
              !devOpsContainsControlOrNewline(token),
              token.trimmingCharacters(in: .whitespacesAndNewlines) == token else {
            return false
        }
        return true
    }

    public static func isSafePublicHTTPSURL(_ rawURL: String) -> Bool {
        guard !rawURL.isEmpty,
              rawURL.count <= 2048,
              !devOpsContainsWhitespaceOrControl(rawURL),
              !rawURL.contains("\\") else {
            return false
        }

        guard let schemeRange = rawURL.range(of: "://") else { return false }
        let schemePart = String(rawURL[..<schemeRange.lowerBound]).lowercased()
        guard schemePart == "https" else { return false }

        let afterScheme = rawURL[schemeRange.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        let authority = String(afterScheme[..<authorityEnd])
        guard !authority.isEmpty,
              !authority.contains("@"),
              !authority.contains("["),
              !authority.contains("]") else {
            return false
        }

        let authorityHost: String
        if let colonIdx = authority.firstIndex(of: ":") {
            let afterColon = authority[authority.index(after: colonIdx)...]
            guard !afterColon.isEmpty,
                  !afterColon.contains(":"),
                  afterColon.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let parsedPort = Int(afterColon),
                  (1...65535).contains(parsedPort) else {
                return false
            }
            authorityHost = String(authority[..<colonIdx])
        } else {
            authorityHost = authority
        }

        guard let comps = URLComponents(string: rawURL),
              comps.scheme?.lowercased() == "https",
              comps.user == nil,
              comps.password == nil,
              let parsedHost = comps.host,
              !parsedHost.isEmpty else {
            return false
        }

        if let port = comps.port, !(1...65535).contains(port) {
            return false
        }

        // Validate ASCII authorityHost directly so macOS 15 / iOS 18 IDNA-decoded `comps.host`
        // does not falsely reject valid ASCII Punycode domains (`xn--...`).
        guard !authorityHost.isEmpty,
              authorityHost.count <= 253,
              !devOpsContainsWhitespaceOrControl(authorityHost),
              !authorityHost.contains(":"),
              !authorityHost.contains("["),
              !authorityHost.contains("]") else {
            return false
        }

        let host = authorityHost.lowercased()
        guard !host.isEmpty,
              !host.hasPrefix("."),
              !host.hasSuffix("."),
              !host.hasPrefix("-"),
              !host.hasSuffix("-"),
              !host.contains("..") else {
            return false
        }

        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host.hasSuffix(".home.arpa")
            || host.hasSuffix(".localdomain") {
            return false
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }

        // Strict 4-octet decimal IPv4 check (blocks leading-zero octal + all RFC 6890 non-public blocks)
        if labels.count == 4 && labels.allSatisfy({ part in
            !part.isEmpty && part.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 })
        }) {
            if labels.contains(where: { $0.count > 1 && $0.hasPrefix("0") }) {
                return false
            }
            guard let o0 = Int(labels[0]), let o1 = Int(labels[1]),
                  let o2 = Int(labels[2]), let o3 = Int(labels[3]),
                  (0...255).contains(o0), (0...255).contains(o1),
                  (0...255).contains(o2), (0...255).contains(o3) else {
                return false
            }
            if o0 == 0 || o0 == 10 || o0 == 127 { return false }
            if o0 == 100 && (64...127).contains(o1) { return false }
            if o0 == 169 && o1 == 254 { return false }
            if o0 == 172 && (16...31).contains(o1) { return false }
            if o0 == 192 && o1 == 0 && o2 == 0 { return false } // 192.0.0.0/24
            if o0 == 192 && o1 == 0 && o2 == 2 { return false } // 192.0.2.0/24 TEST-NET-1
            if o0 == 192 && o1 == 168 { return false }
            if o0 == 198 && (18...19).contains(o1) { return false } // 198.18.0.0/15
            if o0 == 198 && o1 == 51 && o2 == 100 { return false } // 198.51.100.0/24 TEST-NET-2
            if o0 == 203 && o1 == 0 && o2 == 113 { return false } // 203.0.113.0/24 TEST-NET-3
            if o0 >= 224 { return false }
            return URL(string: rawURL) != nil
        }

        // Strict DNS labels + alphabetic or punycode (`xn--`) TLD
        for label in labels {
            guard !label.isEmpty, label.count <= 63,
                  !label.hasPrefix("-"), !label.hasSuffix("-") else {
                return false
            }
            for scalar in label.unicodeScalars {
                let v = scalar.value
                let isLowerAlpha = (v >= 97 && v <= 122)
                let isDigit = (v >= 48 && v <= 57)
                if isLowerAlpha || isDigit || v == 45 {
                    continue
                }
                return false
            }
        }

        guard let tld = labels.last, tld.count >= 2 else { return false }
        let isAllAlphaTLD = tld.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 })
        let isPunycodeTLD = tld.hasPrefix("xn--") && tld.count >= 6
        guard isAllAlphaTLD || isPunycodeTLD else {
            return false
        }

        return URL(string: rawURL) != nil
    }

    public static func buildListDeploymentsRequest(
        provider: CloudDeployProvider,
        token: String,
        projectID: String,
        accountID: String? = nil
    ) -> CloudAPIRequestSpec? {
        guard isValidBearerToken(token), isValidIdentifier(projectID) else {
            return nil
        }

        var headers: [String: String] = [
            "Authorization": "Bearer \(token)",
            "Accept": "application/json"
        ]

        switch provider {
        case .cloudflarePages:
            guard let acc = accountID, isValidIdentifier(acc) else { return nil }
            let urlStr = "https://\(provider.allowedAPIHost)/client/v4/accounts/\(acc)/pages/projects/\(projectID)/deployments?per_page=20"
            guard let url = URL(string: urlStr) else { return nil }
            return CloudAPIRequestSpec(url: url, method: "GET", headers: headers, body: nil)

        case .vercel:
            var urlStr = "https://\(provider.allowedAPIHost)/v6/deployments?projectId=\(projectID)&limit=20"
            if let acc = accountID, !acc.isEmpty {
                guard isValidIdentifier(acc) else { return nil }
                urlStr += "&teamId=\(acc)"
            }
            guard let url = URL(string: urlStr) else { return nil }
            return CloudAPIRequestSpec(url: url, method: "GET", headers: headers, body: nil)

        case .railway:
            headers["Content-Type"] = "application/json"
            guard let url = URL(string: "https://\(provider.allowedAPIHost)/graphql/v2") else {
                return nil
            }
            let payload: [String: Any] = [
                "query": "query($projectId: String!) { deployments(first: 20, input: { projectId: $projectId }) { edges { node { id status createdAt staticUrl url meta } } } }",
                "variables": ["projectId": projectID]
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
                return nil
            }
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: body)

        case .render:
            let urlStr = "https://\(provider.allowedAPIHost)/v1/services/\(projectID)/deploys?limit=20"
            guard let url = URL(string: urlStr) else { return nil }
            return CloudAPIRequestSpec(url: url, method: "GET", headers: headers, body: nil)
        }
    }

    public static func buildTriggerDeployRequest(
        provider: CloudDeployProvider,
        token: String,
        projectID: String,
        accountID: String? = nil,
        deployHookURL: String? = nil
    ) -> CloudAPIRequestSpec? {
        if let rawHook = deployHookURL, !rawHook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard isSafePublicHTTPSURL(rawHook), let hookURL = URL(string: rawHook) else {
                return nil
            }
            // Never forward provider API Bearer token to a self-authenticated deploy hook URL.
            return CloudAPIRequestSpec(
                url: hookURL,
                method: "POST",
                headers: ["Accept": "application/json"],
                body: nil
            )
        }

        guard isValidBearerToken(token), isValidIdentifier(projectID) else {
            return nil
        }

        let headers: [String: String] = [
            "Authorization": "Bearer \(token)",
            "Accept": "application/json",
            "Content-Type": "application/json"
        ]

        switch provider {
        case .cloudflarePages:
            guard let acc = accountID, isValidIdentifier(acc) else { return nil }
            let urlStr = "https://\(provider.allowedAPIHost)/client/v4/accounts/\(acc)/pages/projects/\(projectID)/deployments"
            guard let url = URL(string: urlStr) else { return nil }
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: Data("{}".utf8))

        case .vercel:
            var urlStr = "https://\(provider.allowedAPIHost)/v13/deployments"
            if let acc = accountID, !acc.isEmpty {
                guard isValidIdentifier(acc) else { return nil }
                urlStr += "?teamId=\(acc)"
            }
            guard let url = URL(string: urlStr) else { return nil }
            let payload: [String: Any] = [
                "name": projectID,
                "project": projectID,
                "target": "production"
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
                return nil
            }
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: body)

        case .railway:
            guard let url = URL(string: "https://\(provider.allowedAPIHost)/graphql/v2") else {
                return nil
            }
            let payload: [String: Any] = [
                "query": "mutation($serviceId: String!) { serviceInstanceRedeploy(serviceId: $serviceId) }",
                "variables": ["serviceId": projectID]
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
                return nil
            }
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: body)

        case .render:
            let urlStr = "https://\(provider.allowedAPIHost)/v1/services/\(projectID)/deploys"
            guard let url = URL(string: urlStr) else { return nil }
            let body = Data("{\"clearCache\":\"do_not_clear\"}".utf8)
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: body)
        }
    }

    public static func parseDeployments(
        _ data: Data,
        provider: CloudDeployProvider
    ) -> [CloudDeploymentRecord] {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return []
        }

        switch provider {
        case .cloudflarePages:
            guard let root = json as? [String: Any],
                  let items = root["result"] as? [[String: Any]] else {
                return []
            }
            return items.compactMap { item in
                guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                let latestStage = item["latest_stage"] as? [String: Any]
                let stage = item["stage"] as? [String: Any]
                let status = (latestStage?["status"] as? String)
                    ?? (stage?["status"] as? String)
                    ?? "unknown"
                let env = (item["environment"] as? String) ?? "production"
                let url = normalizePreviewURL(item["url"] as? String)
                let trigger = item["deployment_trigger"] as? [String: Any]
                let meta = trigger?["metadata"] as? [String: Any]
                let commitMsg = meta?["commit_message"] as? String
                let created = (item["created_on"] as? String) ?? ""
                return CloudDeploymentRecord(
                    id: id,
                    provider: .cloudflarePages,
                    status: status,
                    environment: env,
                    previewURL: url,
                    commitMessage: commitMsg,
                    createdAtText: created
                )
            }

        case .vercel:
            guard let root = json as? [String: Any],
                  let items = root["deployments"] as? [[String: Any]] else {
                return []
            }
            return items.compactMap { item in
                guard let id = (item["uid"] as? String) ?? (item["id"] as? String), !id.isEmpty else {
                    return nil
                }
                let status = (item["readyState"] as? String)
                    ?? (item["state"] as? String)
                    ?? "UNKNOWN"
                let env = (item["target"] as? String) ?? "preview"
                let url = normalizePreviewURL(item["url"] as? String)
                let meta = item["meta"] as? [String: Any]
                let commitMsg = (meta?["githubCommitMessage"] as? String)
                    ?? (meta?["gitCommitMessage"] as? String)
                let createdText: String
                if let ms = devOpsJSONNumberToDouble(item["created"]) {
                    createdText = devOpsFormatUTCISO8601(Date(timeIntervalSince1970: ms / 1000.0))
                } else if let ms = devOpsJSONNumberToDouble(item["createdAt"]) {
                    createdText = devOpsFormatUTCISO8601(Date(timeIntervalSince1970: ms / 1000.0))
                } else if let str = item["createdAt"] as? String {
                    createdText = str
                } else {
                    createdText = ""
                }
                return CloudDeploymentRecord(
                    id: id,
                    provider: .vercel,
                    status: status,
                    environment: env,
                    previewURL: url,
                    commitMessage: commitMsg,
                    createdAtText: createdText
                )
            }

        case .railway:
            guard let root = json as? [String: Any],
                  let dataObj = root["data"] as? [String: Any],
                  let deploymentsObj = dataObj["deployments"] as? [String: Any],
                  let edges = deploymentsObj["edges"] as? [[String: Any]] else {
                return []
            }
            return edges.compactMap { edge in
                guard let node = edge["node"] as? [String: Any],
                      let id = node["id"] as? String, !id.isEmpty else {
                    return nil
                }
                let status = (node["status"] as? String) ?? "UNKNOWN"
                let envObj = node["environment"] as? [String: Any]
                let env = (envObj?["name"] as? String) ?? "production"
                let rawURL = (node["staticUrl"] as? String) ?? (node["url"] as? String)
                let url = normalizePreviewURL(rawURL)
                let meta = node["meta"] as? [String: Any]
                let commitMsg = (meta?["commitMessage"] as? String)
                    ?? (meta?["message"] as? String)
                let created = (node["createdAt"] as? String) ?? ""
                return CloudDeploymentRecord(
                    id: id,
                    provider: .railway,
                    status: status,
                    environment: env,
                    previewURL: url,
                    commitMessage: commitMsg,
                    createdAtText: created
                )
            }

        case .render:
            guard let items = json as? [[String: Any]] else {
                return []
            }
            return items.compactMap { rawItem in
                let deploy = (rawItem["deploy"] as? [String: Any]) ?? rawItem
                guard let id = deploy["id"] as? String, !id.isEmpty else { return nil }
                let status = (deploy["status"] as? String) ?? "unknown"
                let env = (deploy["trigger"] as? String) ?? "production"
                let url = normalizePreviewURL(deploy["url"] as? String)
                let commitObj = deploy["commit"] as? [String: Any]
                let commitMsg = commitObj?["message"] as? String
                let created = (deploy["createdAt"] as? String) ?? ""
                return CloudDeploymentRecord(
                    id: id,
                    provider: .render,
                    status: status,
                    environment: env,
                    previewURL: url,
                    commitMessage: commitMsg,
                    createdAtText: created
                )
            }
        }
    }

    private static func normalizePreviewURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") {
            return trimmed
        }
        return "https://\(trimmed)"
    }
}

// MARK: - #29 SFTP Dual-Pane & SSH ProxyJump

public struct SSHProxyJumpConfig: Codable, Equatable, Sendable {
    public let alias: String
    public let host: String
    public let port: Int
    public let user: String
    public let jumpHost: String
    public let jumpPort: Int
    public let jumpUser: String
    public let identityFile: String?

    public init(
        alias: String,
        host: String,
        port: Int = 22,
        user: String,
        jumpHost: String,
        jumpPort: Int = 22,
        jumpUser: String,
        identityFile: String? = nil
    ) {
        self.alias = alias
        self.host = host
        self.port = port
        self.user = user
        self.jumpHost = jumpHost
        self.jumpPort = jumpPort
        self.jumpUser = jumpUser
        self.identityFile = identityFile
    }

    public func renderSSHConfigBlock() -> String? {
        guard Self.isSafeSSHToken(alias),
              Self.isSafeSSHHost(host),
              Self.isSafeSSHToken(user),
              Self.isSafeSSHHost(jumpHost),
              Self.isSafeSSHToken(jumpUser),
              (1...65535).contains(port),
              (1...65535).contains(jumpPort) else {
            return nil
        }

        let formattedJumpHost = jumpHost.contains(":") ? "[\(jumpHost)]" : jumpHost
        var lines: [String] = [
            "Host \(alias)",
            "    HostName \(host)",
            "    Port \(port)",
            "    User \(user)",
            "    ProxyJump \(jumpUser)@\(formattedJumpHost):\(jumpPort)"
        ]

        if let rawIdentity = identityFile, !rawIdentity.isEmpty {
            guard Self.isSafeIdentityFilePath(rawIdentity) else { return nil }
            lines.append("    IdentityFile \(rawIdentity)")
        }

        lines.append("    ServerAliveInterval 30")
        lines.append("    ServerAliveCountMax 3")
        return lines.joined(separator: "\n")
    }

    private static func isSafeSSHToken(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128, !value.hasPrefix("-") else {
            return false
        }
        for scalar in value.unicodeScalars {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 46 || v == 95 || v == 45 { // . _ -
                continue
            }
            return false
        }
        return true
    }

    private static func isSafeSSHHost(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.count <= 253,
              !value.hasPrefix("-"),
              !value.contains("..") else {
            return false
        }
        var hasAlphaNum = false
        for scalar in value.unicodeScalars {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) {
                hasAlphaNum = true
                continue
            }
            if v == 46 || v == 95 || v == 58 || v == 45 { // . _ : -
                continue
            }
            return false
        }
        return hasAlphaNum
    }

    private static func isSafeIdentityFilePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              path.count <= 256,
              !path.hasPrefix("-"),
              !devOpsContainsControlOrNewline(path) else {
            return false
        }
        for scalar in path.unicodeScalars {
            if scalar.properties.isWhitespace { return false }
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 47 || v == 46 || v == 95 || v == 45 || v == 126 { // / . _ - ~
                continue
            }
            return false
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        return !segments.contains("..")
    }
}

public struct SFTPEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let permissions: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let sizeBytes: UInt64
    public let modifiedText: String
    public let name: String
    public let linkTarget: String?

    public init(
        id: String? = nil,
        permissions: String,
        isDirectory: Bool,
        isSymlink: Bool,
        sizeBytes: UInt64,
        modifiedText: String,
        name: String,
        linkTarget: String? = nil
    ) {
        self.id = id ?? name
        self.permissions = permissions
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.sizeBytes = sizeBytes
        self.modifiedText = modifiedText
        self.name = name
        self.linkTarget = linkTarget
    }
}

public struct ChmodPermissions: Codable, Equatable, Sendable {
    public var ownerR: Bool
    public var ownerW: Bool
    public var ownerX: Bool
    public var groupR: Bool
    public var groupW: Bool
    public var groupX: Bool
    public var otherR: Bool
    public var otherW: Bool
    public var otherX: Bool

    public init(
        ownerR: Bool = true,
        ownerW: Bool = true,
        ownerX: Bool = false,
        groupR: Bool = true,
        groupW: Bool = false,
        groupX: Bool = false,
        otherR: Bool = true,
        otherW: Bool = false,
        otherX: Bool = false
    ) {
        self.ownerR = ownerR
        self.ownerW = ownerW
        self.ownerX = ownerX
        self.groupR = groupR
        self.groupW = groupW
        self.groupX = groupX
        self.otherR = otherR
        self.otherW = otherW
        self.otherX = otherX
    }

    public init?(octal: String) {
        let trimmed = octal.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(trimmed)
        let digits: [Int]
        if chars.count == 3 {
            guard let d0 = ChmodPermissions.octalDigit(chars[0]),
                  let d1 = ChmodPermissions.octalDigit(chars[1]),
                  let d2 = ChmodPermissions.octalDigit(chars[2]) else {
                return nil
            }
            digits = [d0, d1, d2]
        } else if chars.count == 4 {
            guard chars[0] == "0",
                  let d1 = ChmodPermissions.octalDigit(chars[1]),
                  let d2 = ChmodPermissions.octalDigit(chars[2]),
                  let d3 = ChmodPermissions.octalDigit(chars[3]) else {
                return nil
            }
            digits = [d1, d2, d3]
        } else {
            return nil
        }

        self.ownerR = (digits[0] & 4) != 0
        self.ownerW = (digits[0] & 2) != 0
        self.ownerX = (digits[0] & 1) != 0
        self.groupR = (digits[1] & 4) != 0
        self.groupW = (digits[1] & 2) != 0
        self.groupX = (digits[1] & 1) != 0
        self.otherR = (digits[2] & 4) != 0
        self.otherW = (digits[2] & 2) != 0
        self.otherX = (digits[2] & 1) != 0
    }

    public static func fromPermissionString(_ raw: String) -> ChmodPermissions? {
        let chars = Array(raw)
        guard chars.count >= 10 else { return nil }
        return ChmodPermissions(
            ownerR: chars[1] == "r",
            ownerW: chars[2] == "w",
            ownerX: chars[3] == "x" || chars[3] == "s",
            groupR: chars[4] == "r",
            groupW: chars[5] == "w",
            groupX: chars[6] == "x" || chars[6] == "s",
            otherR: chars[7] == "r",
            otherW: chars[8] == "w",
            otherX: chars[9] == "x" || chars[9] == "t"
        )
    }

    public var octalString: String {
        let o = (ownerR ? 4 : 0) + (ownerW ? 2 : 0) + (ownerX ? 1 : 0)
        let g = (groupR ? 4 : 0) + (groupW ? 2 : 0) + (groupX ? 1 : 0)
        let t = (otherR ? 4 : 0) + (otherW ? 2 : 0) + (otherX ? 1 : 0)
        return "0\(o)\(g)\(t)"
    }

    public var symbolicString: String {
        let chars: [Character] = [
            ownerR ? "r" : "-", ownerW ? "w" : "-", ownerX ? "x" : "-",
            groupR ? "r" : "-", groupW ? "w" : "-", groupX ? "x" : "-",
            otherR ? "r" : "-", otherW ? "w" : "-", otherX ? "x" : "-"
        ]
        return String(chars)
    }

    private static func octalDigit(_ ch: Character) -> Int? {
        guard let ascii = ch.asciiValue, ascii >= 48 && ascii <= 55 else {
            return nil
        }
        return Int(ascii - 48)
    }
}

public enum SFTPDualPaneCore {
    public static func isValidRemotePath(_ remotePath: String) -> Bool {
        guard !remotePath.isEmpty,
              remotePath.count <= 1024,
              remotePath.hasPrefix("/"),
              !remotePath.contains("\\"),
              !devOpsContainsControlOrNewline(remotePath) else {
            return false
        }
        let segments = remotePath.split(separator: "/", omittingEmptySubsequences: true)
        for seg in segments {
            if seg == "." || seg == ".." {
                return false
            }
        }
        return true
    }

    public static func buildListDirectoryCommand(remotePath: String) -> String? {
        guard isValidRemotePath(remotePath) else { return nil }
        let quoted = devOpsShellSingleQuote(remotePath)
        let isoCmd = devOpsWrapWithTimeout("ls -la --time-style=long-iso -- \(quoted)", envPrefix: "LC_ALL=C", seconds: 15)
        let bsdCmd = devOpsWrapWithTimeout("ls -la -- \(quoted)", envPrefix: "LC_ALL=C", seconds: 15)
        let producer = "(\(isoCmd)) 2>/dev/null || (\(bsdCmd))"
        return devOpsPipeCappedPreservingExit(producer, bytes: 524288)
    }

    public static func parseLsLongOutput(_ output: String) -> [SFTPEntry] {
        let cleaned = devOpsStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")
        var entries: [SFTPEntry] = []
        var seenNames: Set<String> = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard !line.isEmpty,
                  !line.hasPrefix("total "),
                  !line.hasPrefix("[Process exited") else {
                continue
            }

            let ns = line as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            let match: NSTextCheckingResult?
            if let isoRegex = DevOpsCoreRegex.lsLongISO,
               let m = isoRegex.firstMatch(in: line, options: [], range: fullRange) {
                match = m
            } else if let bsdRegex = DevOpsCoreRegex.lsLongBSD,
                      let m = bsdRegex.firstMatch(in: line, options: [], range: fullRange) {
                match = m
            } else {
                match = nil
            }

            guard let match else { continue }
            let perms = ns.substring(with: match.range(at: 1))
            let sizeBytes = UInt64(ns.substring(with: match.range(at: 2))) ?? 0
            let modified = ns.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
            let rawName = ns.substring(with: match.range(at: 4))

            let isDir = perms.hasPrefix("d")
            let isSym = perms.hasPrefix("l")

            let name: String
            let linkTarget: String?
            if isSym, let arrowRange = rawName.range(of: " -> ") {
                name = String(rawName[..<arrowRange.lowerBound])
                linkTarget = String(rawName[arrowRange.upperBound...])
            } else {
                name = rawName
                linkTarget = nil
            }

            guard !name.isEmpty, name != ".", name != ".." else { continue }
            guard seenNames.insert(name).inserted else { continue }

            entries.append(SFTPEntry(
                id: name,
                permissions: perms,
                isDirectory: isDir,
                isSymlink: isSym,
                sizeBytes: sizeBytes,
                modifiedText: modified,
                name: name,
                linkTarget: linkTarget
            ))
        }

        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func buildChmodCommand(remotePath: String, octal: String) -> String? {
        let normalizedPath = normalizeRemotePath(remotePath)
        guard isValidRemotePath(normalizedPath),
              normalizedPath != "/",
              let perms = ChmodPermissions(octal: octal) else {
            return nil
        }
        let quoted = devOpsShellSingleQuote(normalizedPath)
        return devOpsWrapWithTimeout("chmod \(perms.octalString) -- \(quoted)", seconds: 15)
    }

    public static func normalizeRemotePath(_ rawPath: String) -> String {
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }
}

// MARK: - #30 Net, JWT, Cron & Crypto Utility Belt

public struct JWTDecodedParts: Equatable, Sendable {
    public let headerJSON: String
    public let payloadJSON: String
    public let signature: String
    public let alg: String?
    public let iss: String?
    public let sub: String?
    public let exp: Date?
    public let iat: Date?
    public let nbf: Date?
    public let isExpired: Bool
    public let remainingSeconds: Int?

    public init(
        headerJSON: String,
        payloadJSON: String,
        signature: String,
        alg: String?,
        iss: String?,
        sub: String?,
        exp: Date?,
        iat: Date?,
        nbf: Date?,
        isExpired: Bool,
        remainingSeconds: Int?
    ) {
        self.headerJSON = headerJSON
        self.payloadJSON = payloadJSON
        self.signature = signature
        self.alg = alg
        self.iss = iss
        self.sub = sub
        self.exp = exp
        self.iat = iat
        self.nbf = nbf
        self.isExpired = isExpired
        self.remainingSeconds = remainingSeconds
    }
}

public enum NetCryptoUtilityCore {
    // RFC 6234 SHA-256 round constants (first 32 bits of fractional parts of cube roots of first 64 primes)
    private static let sha256K: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
        0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
        0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
        0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
        0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    private static let rfc3986Unreserved: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    private static let monthAliases: [String: Int] = [
        "JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "MAY": 5, "JUN": 6,
        "JUL": 7, "AUG": 8, "SEP": 9, "OCT": 10, "NOV": 11, "DEC": 12
    ]

    private static let monthNames: [Int: String] = [
        1: "January", 2: "February", 3: "March", 4: "April",
        5: "May", 6: "June", 7: "July", 8: "August",
        9: "September", 10: "October", 11: "November", 12: "December"
    ]

    private static let weekdayAliases: [String: Int] = [
        "SUN": 0, "MON": 1, "TUE": 2, "WED": 3, "THU": 4, "FRI": 5, "SAT": 6
    ]

    private static let weekdayNames: [Int: String] = [
        0: "Sunday", 1: "Monday", 2: "Tuesday", 3: "Wednesday",
        4: "Thursday", 5: "Friday", 6: "Saturday", 7: "Sunday"
    ]

    // MARK: JWT Inspector

    public static func decodeJWT(_ token: String, now: Date = Date()) -> JWTDecodedParts? {
        var cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("bearer ") {
            cleaned = String(cleaned.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let segments = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return nil }

        let headerB64 = String(segments[0])
        let payloadB64 = String(segments[1])
        let signature = String(segments[2])
        guard !headerB64.isEmpty, !payloadB64.isEmpty else { return nil }

        guard let headerData = base64URLDecodeData(headerB64),
              let payloadData = base64URLDecodeData(payloadB64),
              let headerObj = try? JSONSerialization.jsonObject(with: headerData, options: []) as? [String: Any],
              let payloadObj = try? JSONSerialization.jsonObject(with: payloadData, options: []) as? [String: Any],
              let prettyHeaderData = try? JSONSerialization.data(withJSONObject: headerObj, options: [.prettyPrinted, .sortedKeys]),
              let prettyPayloadData = try? JSONSerialization.data(withJSONObject: payloadObj, options: [.prettyPrinted, .sortedKeys]),
              let headerJSON = String(data: prettyHeaderData, encoding: .utf8),
              let payloadJSON = String(data: prettyPayloadData, encoding: .utf8) else {
            return nil
        }

        let alg = headerObj["alg"] as? String
        let iss = payloadObj["iss"] as? String
        let sub: String?
        if let subStr = payloadObj["sub"] as? String {
            sub = subStr
        } else if let subNum = devOpsJSONNumberToDouble(payloadObj["sub"]), subNum.isFinite {
            let minInt64 = Double(Int64.min)
            let maxInt64 = Double(Int64.max).nextDown
            if floor(subNum) == subNum && subNum >= minInt64 && subNum <= maxInt64 {
                sub = String(Int64(subNum))
            } else {
                sub = String(subNum)
            }
        } else {
            sub = nil
        }

        let expDate = devOpsJSONNumberToDouble(payloadObj["exp"]).map { Date(timeIntervalSince1970: $0) }
        let iatDate = devOpsJSONNumberToDouble(payloadObj["iat"]).map { Date(timeIntervalSince1970: $0) }
        let nbfDate = devOpsJSONNumberToDouble(payloadObj["nbf"]).map { Date(timeIntervalSince1970: $0) }

        let remainingSeconds: Int?
        if let expDate {
            let diff = floor(expDate.timeIntervalSince(now))
            let minSafe = Double(Int.min)
            let maxSafe = Double(Int.max).nextDown
            if diff.isFinite && diff >= minSafe && diff <= maxSafe {
                remainingSeconds = Int(diff)
            } else {
                remainingSeconds = nil
            }
        } else {
            remainingSeconds = nil
        }
        let isExpired = expDate.map { $0 <= now } ?? false

        return JWTDecodedParts(
            headerJSON: headerJSON,
            payloadJSON: payloadJSON,
            signature: signature,
            alg: alg,
            iss: iss,
            sub: sub,
            exp: expDate,
            iat: iatDate,
            nbf: nbfDate,
            isExpired: isExpired,
            remainingSeconds: remainingSeconds
        )
    }

    // MARK: Cron Expression Humanizer (Standard 5-Field)

    public static func explainCron(_ expression: String) -> String? {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !devOpsContainsControlOrNewline(trimmed) else { return nil }
        let fields = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count == 5 else { return nil }

        let minRaw = fields[0]
        let hourRaw = fields[1]
        let domRaw = fields[2]
        let monthRaw = fields[3]
        let dowRaw = fields[4]

        guard validateCronField(minRaw, minVal: 0, maxVal: 59, aliases: nil),
              validateCronField(hourRaw, minVal: 0, maxVal: 23, aliases: nil),
              validateCronField(domRaw, minVal: 1, maxVal: 31, aliases: nil),
              validateCronField(monthRaw, minVal: 1, maxVal: 12, aliases: monthAliases),
              validateCronField(dowRaw, minVal: 0, maxVal: 7, aliases: weekdayAliases) else {
            return nil
        }

        // Time phrase
        let timePhrase: String
        if minRaw == "*" && hourRaw == "*" {
            timePhrase = "Every minute"
        } else if minRaw.hasPrefix("*/"), let step = Int(minRaw.dropFirst(2)), hourRaw == "*" {
            timePhrase = step == 1 ? "Every minute" : "Every \(step) minutes"
        } else if let m = Int(minRaw), hourRaw == "*" {
            timePhrase = "At minute \(m) past every hour"
        } else if minRaw == "0" && hourRaw.hasPrefix("*/"), let step = Int(hourRaw.dropFirst(2)) {
            timePhrase = step == 1 ? "Every hour" : "Every \(step) hours"
        } else if let m = Int(minRaw), let h = Int(hourRaw) {
            timePhrase = String(format: "At %02d:%02d", h, m)
        } else {
            let minDesc = describeCronField(minRaw, unit: "minute", names: nil, aliases: nil)
            let hourDesc = describeCronField(hourRaw, unit: "hour", names: nil, aliases: nil)
            if hourRaw == "*" {
                timePhrase = "At \(minDesc) past every hour"
            } else {
                timePhrase = "At \(minDesc) past \(hourDesc)"
            }
        }

        var qualifiers: [String] = []
        if domRaw != "*" {
            qualifiers.append("on day \(describeCronField(domRaw, unit: "day", names: nil, aliases: nil)) of the month")
        }
        if monthRaw != "*" {
            qualifiers.append("in \(describeCronField(monthRaw, unit: "month", names: monthNames, aliases: monthAliases))")
        }
        if dowRaw != "*" {
            qualifiers.append("on \(describeCronField(dowRaw, unit: "weekday", names: weekdayNames, aliases: weekdayAliases))")
        }

        if qualifiers.isEmpty {
            if minRaw != "*" && hourRaw != "*" && !minRaw.hasPrefix("*/") && !hourRaw.hasPrefix("*/") {
                return "\(timePhrase) every day"
            }
            return timePhrase
        }
        return "\(timePhrase), \(qualifiers.joined(separator: ", "))"
    }

    private static func validateCronField(
        _ field: String,
        minVal: Int,
        maxVal: Int,
        aliases: [String: Int]?
    ) -> Bool {
        guard !field.isEmpty else { return false }
        let items = field.split(separator: ",", omittingEmptySubsequences: false)
        guard !items.isEmpty else { return false }
        let span = maxVal - minVal + 1

        for rawItem in items {
            let item = String(rawItem)
            guard !item.isEmpty else { return false }

            let slashParts = item.split(separator: "/", omittingEmptySubsequences: false)
            guard slashParts.count == 1 || slashParts.count == 2 else { return false }

            let basePart = String(slashParts[0])
            if slashParts.count == 2 {
                let stepStr = String(slashParts[1])
                guard !stepStr.isEmpty,
                      stepStr.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                      let step = Int(stepStr),
                      step >= 1,
                      step <= span else {
                    return false
                }
            }

            if basePart == "*" {
                continue
            }

            if basePart.contains("-") {
                let rangeParts = basePart.split(separator: "-", omittingEmptySubsequences: false)
                guard rangeParts.count == 2,
                      let start = parseCronAtom(String(rangeParts[0]), minVal: minVal, maxVal: maxVal, aliases: aliases),
                      let end = parseCronAtom(String(rangeParts[1]), minVal: minVal, maxVal: maxVal, aliases: aliases),
                      start <= end else {
                    return false
                }
            } else {
                // Step on a single non-wildcard value like "5/15" is only valid if base is valid atom
                guard parseCronAtom(basePart, minVal: minVal, maxVal: maxVal, aliases: aliases) != nil else {
                    return false
                }
            }
        }
        return true
    }

    private static func parseCronAtom(
        _ raw: String,
        minVal: Int,
        maxVal: Int,
        aliases: [String: Int]?
    ) -> Int? {
        guard !raw.isEmpty else { return nil }
        if raw.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
           let num = Int(raw) {
            return (minVal...maxVal).contains(num) ? num : nil
        }
        if let aliases, let mapped = aliases[raw.uppercased()] {
            return (minVal...maxVal).contains(mapped) ? mapped : nil
        }
        return nil
    }

    private static func describeCronField(
        _ field: String,
        unit: String,
        names: [Int: String]?,
        aliases: [String: Int]?
    ) -> String {
        let items = field.split(separator: ",").map(String.init)
        let described = items.map { item -> String in
            if item == "*" {
                return "every \(unit)"
            }
            let slashParts = item.split(separator: "/").map(String.init)
            let base = slashParts[0]
            let step = slashParts.count == 2 ? slashParts[1] : nil

            let baseText: String
            if base == "*" {
                baseText = ""
            } else if base.contains("-") {
                let bounds = base.split(separator: "-").map(String.init)
                let lhs = formatCronAtom(bounds[0], names: names, aliases: aliases)
                let rhs = formatCronAtom(bounds[1], names: names, aliases: aliases)
                baseText = "\(lhs) through \(rhs)"
            } else {
                baseText = formatCronAtom(base, names: names, aliases: aliases)
            }

            if let step {
                if baseText.isEmpty {
                    return "every \(step) \(unit)s"
                }
                return "every \(step) \(unit)s from \(baseText)"
            }
            return baseText
        }
        return described.joined(separator: ", ")
    }

    private static func formatCronAtom(
        _ raw: String,
        names: [Int: String]?,
        aliases: [String: Int]?
    ) -> String {
        if let num = Int(raw), let named = names?[num] {
            return named
        }
        if let aliases, let mapped = aliases[raw.uppercased()], let named = names?[mapped] {
            return named
        }
        return raw
    }

    // MARK: Base64, Base64URL, URL Percent, Hex

    public static func base64Encode(_ input: String) -> String {
        Data(input.utf8).base64EncodedString()
    }

    public static func base64Decode(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        var compact = ""
        compact.reserveCapacity(trimmed.count)
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if v == 10 || v == 13 || v == 32 || v == 9 {
                continue
            }
            if devOpsIsASCIIAlphaNum(v) || v == 43 || v == 47 || v == 61 { // + / =
                compact.unicodeScalars.append(scalar)
                continue
            }
            return nil
        }
        guard let data = Data(base64Encoded: compact, options: []) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public static func base64URLEncode(_ input: String) -> String {
        Data(input.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func base64URLDecodeData(_ input: String) -> Data? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Data() }
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 45 || v == 95 || v == 61 { // - _ =
                continue
            }
            return nil
        }
        var standard = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 {
            return nil
        } else if remainder > 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: standard)
    }

    public static func base64URLDecode(_ input: String) -> String? {
        guard let data = base64URLDecodeData(input) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func urlPercentEncode(_ input: String) -> String {
        input.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? input
    }

    public static func urlPercentDecode(_ input: String) -> String? {
        input.removingPercentEncoding
    }

    public static func hexEncode(_ input: String) -> String {
        hexEncode(data: Data(input.utf8))
    }

    public static func hexEncode(data: Data) -> String {
        let digits: [UInt8] = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func hexDecodeData(_ hex: String) -> Data? {
        let stripped = hex.filter { $0 != " " && $0 != "\t" && $0 != "\n" && $0 != "\r" }
        guard stripped.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(stripped.count / 2)
        var iter = stripped.unicodeScalars.makeIterator()
        while let hiScalar = iter.next(), let loScalar = iter.next() {
            guard let hi = hexNibble(hiScalar.value), let lo = hexNibble(loScalar.value) else {
                return nil
            }
            bytes.append((hi << 4) | lo)
        }
        return Data(bytes)
    }

    public static func hexDecode(_ hex: String) -> String? {
        guard let data = hexDecodeData(hex) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func hexNibble(_ v: UInt32) -> UInt8? {
        switch v {
        case 48...57: return UInt8(v - 48)
        case 65...70: return UInt8(v - 55)
        case 97...102: return UInt8(v - 87)
        default: return nil
        }
    }

    // MARK: Pure-Swift RFC 6234 SHA-256

    public static func sha256Hex(_ input: String) -> String {
        sha256Hex(data: Data(input.utf8))
    }

    public static func sha256Hex(data: Data) -> String {
        var bytes = [UInt8](data)
        let bitLen = UInt64(bytes.count) &* 8

        bytes.append(0x80)
        while bytes.count % 64 != 56 {
            bytes.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLen >> UInt64(shift)) & 0xFF))
        }

        var h0: UInt32 = 0x6a09e667
        var h1: UInt32 = 0xbb67ae85
        var h2: UInt32 = 0x3c6ef372
        var h3: UInt32 = 0xa54ff53a
        var h4: UInt32 = 0x510e527f
        var h5: UInt32 = 0x9b05688c
        var h6: UInt32 = 0x1f83d9ab
        var h7: UInt32 = 0x5be0cd19

        var w = [UInt32](repeating: 0, count: 64)
        let k = sha256K

        var offset = 0
        while offset < bytes.count {
            for i in 0..<16 {
                let j = offset + i * 4
                w[i] = (UInt32(bytes[j]) << 24)
                    | (UInt32(bytes[j + 1]) << 16)
                    | (UInt32(bytes[j + 2]) << 8)
                    | UInt32(bytes[j + 3])
            }
            for i in 16..<64 {
                let w15 = w[i - 15]
                let w2 = w[i - 2]
                let s0 = rotr32(w15, 7) ^ rotr32(w15, 18) ^ (w15 >> 3)
                let s1 = rotr32(w2, 17) ^ rotr32(w2, 19) ^ (w2 >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h0
            var b = h1
            var c = h2
            var d = h3
            var e = h4
            var f = h5
            var g = h6
            var h = h7

            for i in 0..<64 {
                let bigS1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = h &+ bigS1 &+ ch &+ k[i] &+ w[i]
                let bigS0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = bigS0 &+ maj

                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
            h5 = h5 &+ f
            h6 = h6 &+ g
            h7 = h7 &+ h

            offset += 64
        }

        let words = [h0, h1, h2, h3, h4, h5, h6, h7]
        var digestData = Data(capacity: 32)
        for word in words {
            digestData.append(UInt8((word >> 24) & 0xFF))
            digestData.append(UInt8((word >> 16) & 0xFF))
            digestData.append(UInt8((word >> 8) & 0xFF))
            digestData.append(UInt8(word & 0xFF))
        }
        return hexEncode(data: digestData)
    }

    private static func rotr32(_ value: UInt32, _ shift: UInt32) -> UInt32 {
        (value >> shift) | (value << (32 - shift))
    }

    // MARK: UUID & TCP Probe Validators

    public static func generateUUIDv4() -> String {
        UUID().uuidString.lowercased()
    }

    public static func isValidTCPProbeHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 253,
              !trimmed.hasPrefix("-"),
              !trimmed.contains(".."),
              !devOpsContainsControlOrNewline(trimmed) else {
            return false
        }
        var hasAlphaNum = false
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) {
                hasAlphaNum = true
                continue
            }
            if v == 46 || v == 58 || v == 45 { // . : -
                continue
            }
            return false
        }
        return hasAlphaNum
    }

    public static func isValidPort(_ port: Int) -> Bool {
        (1...65535).contains(port)
    }
}
