import Foundation

// MARK: - Shared Pure-Swift Ecosystem Validators & JSON Helpers

func ecosystemContainsControlOrNewline(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v < 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 {
            return true
        }
    }
    return false
}

func ecosystemContainsWhitespaceOrControl(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v <= 0x20 || (v >= 0x7F && v <= 0x9F) || v == 0x2028 || v == 0x2029 || scalar.properties.isWhitespace {
            return true
        }
    }
    return false
}

func ecosystemIsASCIIAlphaNum(_ v: UInt32) -> Bool {
    (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
}

func ecosystemIsASCIIHexDigit(_ v: UInt32) -> Bool {
    (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102)
}

private func ecosystemIsJSONBool(_ value: Any) -> Bool {
    #if os(Linux)
    return value is Bool
    #else
    if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
        return true
    }
    return false
    #endif
}

func ecosystemJSONNumberToDouble(_ value: Any?) -> Double? {
    guard let value, !(value is NSNull), !ecosystemIsJSONBool(value) else { return nil }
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

func ecosystemJSONNumberToInt(_ value: Any?) -> Int? {
    guard let value, !(value is NSNull), !ecosystemIsJSONBool(value) else { return nil }
    if let i = value as? Int { return i }
    if let i64 = value as? Int64 { return Int(exactly: i64) }
    if let u64 = value as? UInt64 { return Int(exactly: u64) }
    if let d = ecosystemJSONNumberToDouble(value) {
        guard d >= Double(Int.min), d < Double(Int.max), d.rounded(.towardZero) == d else {
            return nil
        }
        return Int(d)
    }
    return nil
}

func ecosystemLookupFirstNonNull(_ dict: [String: Any], keys: [String]) -> (present: Bool, value: Any?) {
    for key in keys {
        if let val = dict[key], !(val is NSNull) {
            return (true, val)
        }
    }
    return (false, nil)
}

func ecosystemIsStrictPublicHost(_ rawHost: String, requireLowercase: Bool) -> Bool {
    guard !rawHost.isEmpty,
          rawHost.count <= 253,
          !ecosystemContainsWhitespaceOrControl(rawHost),
          !rawHost.contains(":"),
          !rawHost.contains("["),
          !rawHost.contains("]") else {
        return false
    }

    let host = requireLowercase ? rawHost : rawHost.lowercased()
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
        return true
    }

    // Strict DNS labels + alphabetic or punycode (`xn--`) TLD
    for label in labels {
        guard !label.isEmpty,
              label.count <= 63,
              !label.hasPrefix("-"),
              !label.hasSuffix("-") else {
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
    return isAllAlphaTLD || isPunycodeTLD
}

/// Strict public HTTPS URL validator shared across AI Gateway, Cloud Linux Sandbox,
/// and Community Marketplace connectors to prevent SSRF, userinfo credential smuggling,
/// IPv6/octal/hex/shorthand IP bypasses, and local/private/RFC-6890 non-public network probing.
public func ecosystemIsSafePublicHTTPSURL(_ raw: String) -> Bool {
    guard !raw.isEmpty,
          raw.count <= 2048,
          !ecosystemContainsWhitespaceOrControl(raw),
          !raw.contains("\\") else {
        return false
    }

    guard let schemeRange = raw.range(of: "://") else { return false }
    let schemePart = String(raw[..<schemeRange.lowerBound]).lowercased()
    guard schemePart == "https" else { return false }

    let afterScheme = raw[schemeRange.upperBound...]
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

    guard let comps = URLComponents(string: raw),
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
    guard ecosystemIsStrictPublicHost(authorityHost, requireLowercase: false) else {
        return false
    }

    return URL(string: raw) != nil
}
