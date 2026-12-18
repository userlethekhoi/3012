import Foundation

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
