import Foundation

extension AgentToolkitV3Core {
    // MARK: Strict SSRF URL Guard

    public static func isAllowedAgentHTTPURL(_ raw: String, allowedLiveServerPort: Int?) -> Bool {
        guard !raw.isEmpty else { return false }

        // Reject any whitespace, control characters, or backslashes anywhere in the URL
        for scalar in raw.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F {
                return false
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return false
            }
            if scalar == "\\" {
                return false
            }
        }

        // Must have explicit `scheme://authority` structure
        guard let (rawScheme, rawAuthority) = extractSchemeAndAuthority(from: raw),
              !rawAuthority.isEmpty else {
            return false
        }

        // Reject credentials (`@`) in authority and all IPv6 literal brackets (`[`, `]`)
        if rawAuthority.contains("@") || rawAuthority.contains("[") || rawAuthority.contains("]") {
            return false
        }

        guard let components = URLComponents(string: raw),
              let compScheme = components.scheme?.lowercased(),
              compScheme == rawScheme.lowercased(),
              components.user == nil,
              components.password == nil,
              let rawHost = components.host,
              !rawHost.isEmpty else {
            return false
        }

        // Reject all IPv6 literals
        if rawHost.contains(":") || rawHost.contains("[") || rawHost.contains("]") {
            return false
        }

        // Strictly parse optional explicit port from authority (reject empty port, multiple colons, out-of-range)
        let authorityParts = rawAuthority.split(separator: ":", omittingEmptySubsequences: false)
        guard authorityParts.count == 1 || authorityParts.count == 2 else {
            return false
        }

        let explicitPort: Int?
        if authorityParts.count == 2 {
            let portStr = String(authorityParts[1])
            guard !portStr.isEmpty,
                  !(portStr.count > 1 && portStr.hasPrefix("0")),
                  portStr.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let parsedPort = Int(portStr),
                  (1...65535).contains(parsedPort),
                  components.port == parsedPort else {
                return false
            }
            explicitPort = parsedPort
        } else {
            guard components.port == nil else { return false }
            explicitPort = nil
        }

        let lowerHost = rawHost.lowercased()
        guard String(authorityParts[0]).lowercased() == lowerHost else {
            return false
        }

        // Branch 1: Explicit localhost / 127.0.0.1 Live Server HTTP allowlist
        if compScheme == "http" {
            guard let livePort = allowedLiveServerPort,
                  (1024...65535).contains(livePort),
                  let urlPort = explicitPort,
                  urlPort == livePort,
                  (lowerHost == "127.0.0.1" || lowerHost == "localhost") else {
                return false
            }
            return true
        }

        // Branch 2: All other URLs require strict HTTPS + public host
        guard compScheme == "https" else {
            return false
        }

        var host = lowerHost
        if host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty,
              host.count <= 253,
              !host.hasPrefix("."),
              !host.hasSuffix("."),
              !host.contains("..") else {
            return false
        }

        let blockedExactHosts: Set<String> = [
            "localhost",
            "localhost.localdomain",
            "ip6-localhost",
            "ip6-loopback",
            "metadata",
            "metadata.google.internal",
            "metadata.goog",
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
            ".corp",
            ".localnet"
        ]
        if blockedSuffixes.contains(where: { host.hasSuffix($0) }) {
            return false
        }

        // Numeric / obfuscated IPv4 check (reject octal, hex, decimal-integer, shorthand, and private/reserved IPv4)
        if looksLikeNumericOrObfuscatedIPv4(host) {
            guard let octets = parseStrictDecimalIPv4(host) else {
                return false
            }
            return !isPrivateOrReservedIPv4(octets)
        }

        // Valid public DNS hostname: >= 2 labels, valid ASCII LDH labels, non-numeric TLD
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2 else { return false }

        for label in labels {
            guard !label.isEmpty,
                  label.count <= 63,
                  !label.hasPrefix("-"),
                  !label.hasSuffix("-") else {
                return false
            }
            for scalar in label.unicodeScalars {
                let isLowerAlpha = (scalar.value >= 97 && scalar.value <= 122)
                let isDigit = (scalar.value >= 48 && scalar.value <= 57)
                if !(isLowerAlpha || isDigit || scalar == "-") {
                    return false
                }
            }
        }

        // TLD must be a valid alphabetic TLD (>= 2 ASCII letters) or punycode TLD (`xn--...`)
        guard let tld = labels.last else {
            return false
        }
        let isAlphaTLD = tld.count >= 2 && tld.unicodeScalars.allSatisfy { $0.value >= 97 && $0.value <= 122 }
        let isPunycodeTLD = tld.hasPrefix("xn--") && tld.count >= 6
        guard isAlphaTLD || isPunycodeTLD else {
            return false
        }

        return true
    }

    private static func extractSchemeAndAuthority(from raw: String) -> (scheme: String, authority: String)? {
        let chars = Array(raw)
        var sepIndex: Int? = nil
        if chars.count >= 3 {
            for i in 0...(chars.count - 3) {
                if chars[i] == ":" && chars[i + 1] == "/" && chars[i + 2] == "/" {
                    sepIndex = i
                    break
                }
            }
        }
        guard let schemeEnd = sepIndex, schemeEnd > 0 else { return nil }
        let scheme = String(chars[0..<schemeEnd])
        let authStart = schemeEnd + 3
        guard authStart < chars.count else { return nil }

        var authEnd = chars.count
        for i in authStart..<chars.count {
            let c = chars[i]
            if c == "/" || c == "?" || c == "#" {
                authEnd = i
                break
            }
        }
        let authority = String(chars[authStart..<authEnd])
        return (scheme, authority)
    }

    private static func looksLikeNumericOrObfuscatedIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return false }

        for part in parts {
            guard !part.isEmpty else { return true }
            if part.hasPrefix("0x") {
                let hexPart = String(part.dropFirst(2))
                if hexPart.isEmpty || !isAllASCIIHex(hexPart) {
                    return false
                }
            } else if !isAllASCIIDigits(part) {
                return false
            }
        }
        return true
    }

    private static func parseStrictDecimalIPv4(_ host: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4 else { return nil }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, isAllASCIIDigits(part) else { return nil }
            // Reject leading zeros (octal ambiguity like 0177.0.0.1)
            if part.count > 1 && part.hasPrefix("0") { return nil }
            guard let val = UInt8(part) else { return nil }
            octets.append(val)
        }
        return (octets[0], octets[1], octets[2], octets[3])
    }

    private static func isPrivateOrReservedIPv4(_ ip: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
        let (a, b, c, _) = ip
        if a == 0 { return true }                            // 0.0.0.0/8 ("this" network)
        if a == 10 { return true }                           // 10.0.0.0/8 RFC 1918
        if a == 100 && (64...127).contains(b) { return true } // 100.64.0.0/10 CGNAT
        if a == 127 { return true }                          // 127.0.0.0/8 loopback
        if a == 169 && b == 254 { return true }              // 169.254.0.0/16 link-local / cloud metadata IMDS
        if a == 172 && (16...31).contains(b) { return true } // 172.16.0.0/12 RFC 1918
        if a == 192 && b == 0 && (c == 0 || c == 2) { return true } // 192.0.0.0/24 & TEST-NET-1
        if a == 192 && b == 88 && c == 99 { return true }    // 192.88.99.0/24 6to4 relay
        if a == 192 && b == 168 { return true }              // 192.168.0.0/16 RFC 1918
        if a == 198 && (b == 18 || b == 19) { return true }  // 198.18.0.0/15 benchmarking
        if a == 198 && b == 51 && c == 100 { return true }   // 198.51.100.0/24 TEST-NET-2
        if a == 203 && b == 0 && c == 113 { return true }    // 203.0.113.0/24 TEST-NET-3
        if a >= 224 { return true }                          // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved + broadcast
        return false
    }

    private static func isAllASCIIDigits(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    private static func isAllASCIIHex(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 97 && scalar.value <= 102)
                || (scalar.value >= 65 && scalar.value <= 70)
        }
    }
}
