import Foundation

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
