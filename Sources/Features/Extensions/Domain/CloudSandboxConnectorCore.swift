import Foundation

public enum SandboxTemplateKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case ubuntuFull = "ubuntu-full"
    case pythonAI = "python-ai"
    case nodeTS = "node-ts"
    case cppRust = "cpp-rust"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ubuntuFull: return "Ubuntu Dev"
        case .pythonAI: return "Python AI"
        case .nodeTS: return "Node 22 TS"
        case .cppRust: return "C++/Rust/Go"
        }
    }

    public var toolchainSummary: String {
        switch self {
        case .ubuntuFull: return "Ubuntu 24.04 • git, curl, tmux, build-essential, docker-cli"
        case .pythonAI: return "Python 3.12 • uv, pip, pytest, fastapi, numpy"
        case .nodeTS: return "Node 22 LTS • npm, pnpm, tsx, vitest, vite"
        case .cppRust: return "GCC 14, Clang, CMake, Cargo/Rust 1.80, Go 1.23"
        }
    }
}

public struct CloudSandboxSession: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let template: SandboxTemplateKind
    public let status: String
    public let region: String
    public let sshHost: String
    public let sshPort: Int
    public let sshUser: String
    public let previewURL: String?
    public let expiresAtISO8601: String?
    public let cpuCores: Int
    public let memoryMB: Int

    public init(
        id: String,
        template: SandboxTemplateKind,
        status: String,
        region: String,
        sshHost: String,
        sshPort: Int,
        sshUser: String,
        previewURL: String?,
        expiresAtISO8601: String?,
        cpuCores: Int,
        memoryMB: Int
    ) {
        self.id = id
        self.template = template
        self.status = status
        self.region = region
        self.sshHost = sshHost
        self.sshPort = sshPort
        self.sshUser = sshUser
        self.previewURL = previewURL
        self.expiresAtISO8601 = expiresAtISO8601
        self.cpuCores = cpuCores
        self.memoryMB = memoryMB
    }
}

public struct CloudSandboxExecResult: Codable, Equatable, Sendable {
    public let exitCode: Int
    public let stdout: String
    public let stderr: String
    public let durationMs: Int

    public init(exitCode: Int, stdout: String, stderr: String, durationMs: Int) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.durationMs = durationMs
    }
}

public enum CloudSandboxConnectorCore {
    public static let maxExecCommandBytes: Int = 8 * 1024
    public static let maxExecOutputChars: Int = 256 * 1024

    public static func isValidSandboxID(_ id: String) -> Bool {
        guard !id.isEmpty,
              id.count <= 96,
              !id.hasPrefix("-"),
              !id.contains("..") else {
            return false
        }
        for scalar in id.unicodeScalars {
            let v = scalar.value
            if ecosystemIsASCIIAlphaNum(v) || v == 95 || v == 45 {
                continue
            }
            return false
        }
        return true
    }

    public static func isValidRegion(_ region: String) -> Bool {
        guard region.count >= 2,
              region.count <= 32,
              !region.hasPrefix("-"),
              !region.hasSuffix("-") else {
            return false
        }
        for scalar in region.unicodeScalars {
            let v = scalar.value
            let isLowerAlpha = (v >= 97 && v <= 122)
            let isDigit = (v >= 48 && v <= 57)
            if isLowerAlpha || isDigit || v == 45 {
                continue
            }
            return false
        }
        return true
    }

    public static func isValidSSHUsername(_ user: String) -> Bool {
        guard !user.isEmpty, user.count <= 64 else { return false }
        var isFirst = true
        for scalar in user.unicodeScalars {
            let v = scalar.value
            if isFirst {
                isFirst = false
                if ecosystemIsASCIIAlphaNum(v) || v == 95 { // A-Za-z0-9_
                    continue
                }
                return false
            }
            if ecosystemIsASCIIAlphaNum(v) || v == 46 || v == 95 || v == 45 { // . _ -
                continue
            }
            return false
        }
        return true
    }

    public static func isValidSSHHost(_ host: String) -> Bool {
        ecosystemIsStrictPublicHost(host, requireLowercase: true)
    }

    public static func safeSSHCommand(for session: CloudSandboxSession) -> String? {
        guard isValidSSHUsername(session.sshUser),
              isValidSSHHost(session.sshHost),
              (1...65535).contains(session.sshPort) else {
            return nil
        }
        return "ssh -p \(session.sshPort) -- \(session.sshUser)@\(session.sshHost)"
    }

    public static func buildEndpointURL(baseURL: String, pathSuffix: String) -> String? {
        guard !ecosystemContainsControlOrNewline(baseURL),
              !ecosystemContainsWhitespaceOrControl(pathSuffix),
              !pathSuffix.contains("\\"),
              !pathSuffix.contains("@"),
              !pathSuffix.contains("?"),
              !pathSuffix.contains("#") else {
            return nil
        }

        var cleanBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        while cleanBase.hasSuffix("/") {
            cleanBase.removeLast()
        }
        guard let baseComps = URLComponents(string: cleanBase),
              baseComps.query == nil,
              baseComps.fragment == nil,
              ecosystemIsSafePublicHTTPSURL(cleanBase) else {
            return nil
        }

        let normalizedSuffix: String
        if pathSuffix.isEmpty || pathSuffix == "/" {
            normalizedSuffix = ""
        } else {
            let rawPath = pathSuffix.hasPrefix("/") ? pathSuffix : ("/" + pathSuffix)
            if rawPath.contains("//") { return nil }
            let segments = rawPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            for seg in segments {
                if seg.isEmpty || seg == "." || seg == ".." {
                    return nil
                }
            }
            normalizedSuffix = rawPath
        }

        let full = cleanBase + normalizedSuffix
        return ecosystemIsSafePublicHTTPSURL(full) ? full : nil
    }

    public static func buildProvisionPayload(
        template: SandboxTemplateKind,
        region: String,
        ttlMinutes: Int
    ) -> Data? {
        let cleanRegion = region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidRegion(cleanRegion) else { return nil }
        let clampedTTL = min(240, max(15, ttlMinutes))
        let payload: [String: Any] = [
            "template": template.rawValue,
            "region": cleanRegion,
            "ttl_minutes": clampedTTL
        ]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    public static func buildExecPayload(command: String, timeoutSeconds: Int) -> Data? {
        guard !command.contains("\0"),
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              command.utf8.count <= maxExecCommandBytes else {
            return nil
        }
        let clampedTimeout = min(120, max(5, timeoutSeconds))
        let payload: [String: Any] = [
            "command": command,
            "timeout_seconds": clampedTimeout
        ]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    public static func parseSandboxSession(_ data: Data) -> CloudSandboxSession? {
        guard !data.isEmpty,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let dict = (root["sandbox"] as? [String: Any])
            ?? (root["data"] as? [String: Any])
            ?? root
        return parseSandboxDictionary(dict)
    }

    public static func parseSandboxListStrict(_ data: Data) -> [CloudSandboxSession]? {
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        let rawItems: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            rawItems = arr
        } else if let dict = json as? [String: Any] {
            if let sandboxes = dict["sandboxes"] as? [[String: Any]] {
                rawItems = sandboxes
            } else if let dataArr = dict["data"] as? [[String: Any]] {
                rawItems = dataArr
            } else if let items = dict["items"] as? [[String: Any]] {
                rawItems = items
            } else {
                return nil
            }
        } else {
            return nil
        }

        var sessions: [CloudSandboxSession] = []
        var seenIDs: Set<String> = []
        for item in rawItems {
            if sessions.count >= 100 { break }
            if let session = parseSandboxDictionary(item),
               seenIDs.insert(session.id).inserted {
                sessions.append(session)
            }
        }
        return sessions
    }

    public static func parseSandboxList(_ data: Data) -> [CloudSandboxSession] {
        parseSandboxListStrict(data) ?? []
    }

    public static func parseExecResult(_ data: Data) -> CloudSandboxExecResult? {
        guard !data.isEmpty,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let obj = (root["result"] as? [String: Any])
            ?? (root["data"] as? [String: Any])
            ?? root

        let exitLookup = ecosystemLookupFirstNonNull(obj, keys: ["exit_code", "exitCode"])
        guard exitLookup.present,
              let exitCode = ecosystemJSONNumberToInt(exitLookup.value) else {
            return nil
        }

        let durationLookup = ecosystemLookupFirstNonNull(obj, keys: ["duration_ms", "durationMs"])
        var durationMs = 0
        if durationLookup.present {
            guard let parsed = ecosystemJSONNumberToInt(durationLookup.value), parsed >= 0 else {
                return nil
            }
            durationMs = parsed
        }

        let rawStdout = (obj["stdout"] as? String) ?? ""
        let rawStderr = (obj["stderr"] as? String) ?? ""
        return CloudSandboxExecResult(
            exitCode: exitCode,
            stdout: String(rawStdout.prefix(maxExecOutputChars)),
            stderr: String(rawStderr.prefix(maxExecOutputChars)),
            durationMs: durationMs
        )
    }

    private static func parseSandboxDictionary(_ dict: [String: Any]) -> CloudSandboxSession? {
        guard let rawID = (dict["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              isValidSandboxID(rawID) else {
            return nil
        }

        let rawTemplate = ((dict["template"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let template: SandboxTemplateKind
        if let exact = SandboxTemplateKind(rawValue: rawTemplate) {
            template = exact
        } else if rawTemplate.contains("python") {
            template = .pythonAI
        } else if rawTemplate.contains("node") || rawTemplate.contains("ts") {
            template = .nodeTS
        } else if rawTemplate.contains("cpp") || rawTemplate.contains("rust") || rawTemplate.contains("go") {
            template = .cppRust
        } else {
            template = .ubuntuFull
        }

        let rawStatus = ((dict["status"] as? String) ?? "running").trimmingCharacters(in: .whitespacesAndNewlines)
        let status = (!rawStatus.isEmpty && !ecosystemContainsControlOrNewline(rawStatus)) ? rawStatus : "unknown"

        let rawRegion = ((dict["region"] as? String) ?? "us-east").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let region = isValidRegion(rawRegion) ? rawRegion : "us-east"

        let hostLookup = ecosystemLookupFirstNonNull(dict, keys: ["ssh_host", "sshHost"])
        let sshHost: String
        if hostLookup.present {
            guard let hostStr = hostLookup.value as? String else { return nil }
            let trimmedHost = hostStr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedHost.isEmpty {
                sshHost = ""
            } else {
                guard isValidSSHHost(trimmedHost) else {
                    return nil
                }
                sshHost = trimmedHost
            }
        } else {
            sshHost = ""
        }

        let portLookup = ecosystemLookupFirstNonNull(dict, keys: ["ssh_port", "sshPort"])
        let sshPort: Int
        if portLookup.present {
            guard let parsedPort = ecosystemJSONNumberToInt(portLookup.value),
                  (1...65535).contains(parsedPort) else {
                return nil
            }
            sshPort = parsedPort
        } else {
            sshPort = 22
        }

        let userLookup = ecosystemLookupFirstNonNull(dict, keys: ["ssh_user", "sshUser"])
        let sshUser: String
        if userLookup.present {
            guard let userStr = userLookup.value as? String else { return nil }
            let trimmedUser = userStr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidSSHUsername(trimmedUser) else {
                return nil
            }
            sshUser = trimmedUser
        } else {
            sshUser = "developer"
        }

        let rawPreview = ((dict["preview_url"] as? String) ?? (dict["previewURL"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let previewURL: String?
        if let candidate = rawPreview, !candidate.isEmpty, ecosystemIsSafePublicHTTPSURL(candidate) {
            previewURL = candidate
        } else {
            previewURL = nil
        }

        let rawExpires = ((dict["expires_at"] as? String) ?? (dict["expiresAt"] as? String) ?? (dict["expires_at_iso8601"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let expiresAt: String?
        if let candidate = rawExpires,
           !candidate.isEmpty,
           !ecosystemContainsControlOrNewline(candidate) {
            expiresAt = candidate
        } else {
            expiresAt = nil
        }

        let cpuLookup = ecosystemLookupFirstNonNull(dict, keys: ["cpu_cores", "cpuCores"])
        let cpuCores: Int
        if cpuLookup.present {
            guard let parsedCPU = ecosystemJSONNumberToInt(cpuLookup.value) else { return nil }
            cpuCores = min(64, max(1, parsedCPU))
        } else {
            cpuCores = 2
        }

        let memLookup = ecosystemLookupFirstNonNull(dict, keys: ["memory_mb", "memoryMB"])
        let memoryMB: Int
        if memLookup.present {
            guard let parsedMem = ecosystemJSONNumberToInt(memLookup.value) else { return nil }
            memoryMB = min(262_144, max(256, parsedMem))
        } else {
            memoryMB = 2048
        }

        return CloudSandboxSession(
            id: rawID,
            template: template,
            status: status,
            region: region,
            sshHost: sshHost,
            sshPort: sshPort,
            sshUser: sshUser,
            previewURL: previewURL,
            expiresAtISO8601: expiresAt,
            cpuCores: cpuCores,
            memoryMB: memoryMB
        )
    }
}

// MARK: - #41 Community Themes, Skills & Templates Marketplace
