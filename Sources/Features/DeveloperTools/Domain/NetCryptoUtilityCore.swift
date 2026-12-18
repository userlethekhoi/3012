import Foundation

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
