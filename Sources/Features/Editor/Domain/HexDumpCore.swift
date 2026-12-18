import Foundation

public struct HexDumpRow: Identifiable, Equatable, Sendable {
    public let id: Int
    public let offsetHex: String
    public let hexBytes: String
    public let asciiPreview: String

    public init(id: Int, offsetHex: String, hexBytes: String, asciiPreview: String) {
        self.id = id
        self.offsetHex = offsetHex
        self.hexBytes = hexBytes
        self.asciiPreview = asciiPreview
    }

    public var formattedLine: String {
        "\(offsetHex)  \(hexBytes)  |\(asciiPreview)|"
    }
}

public enum HexDumpCore {
    private static let hexChars: [Character] = Array("0123456789abcdef")

    public static func format(
        data: Data,
        maxBytes: Int = 16384
    ) -> (rows: [HexDumpRow], totalBytes: Int, truncated: Bool) {
        let totalBytes = data.count
        let safeCap = max(0, maxBytes)
        let truncated = totalBytes > safeCap
        let limit = min(totalBytes, safeCap)
        guard limit > 0 else {
            return ([], totalBytes, truncated)
        }

        let bytes = [UInt8](data.prefix(limit))
        var rows: [HexDumpRow] = []
        rows.reserveCapacity((limit + 15) / 16)

        var offset = 0
        while offset < limit {
            let rowEnd = min(offset + 16, limit)
            let offsetHex = formatOffsetHex(offset)

            var hexParts: [String] = []
            hexParts.reserveCapacity(17)
            var ascii = ""
            ascii.reserveCapacity(rowEnd - offset)

            for col in 0..<16 {
                if col == 8 {
                    hexParts.append("")
                }
                let byteIdx = offset + col
                if byteIdx < rowEnd {
                    let b = bytes[byteIdx]
                    let hi = hexChars[Int(b >> 4)]
                    let lo = hexChars[Int(b & 0x0F)]
                    hexParts.append(String([hi, lo]))
                    if b >= 0x20 && b <= 0x7E {
                        ascii.append(Character(UnicodeScalar(b)))
                    } else {
                        ascii.append(".")
                    }
                } else {
                    hexParts.append("  ")
                }
            }

            let hexBytes = hexParts.joined(separator: " ")
            rows.append(HexDumpRow(
                id: offset,
                offsetHex: offsetHex,
                hexBytes: hexBytes,
                asciiPreview: ascii
            ))
            offset += 16
        }

        return (rows, totalBytes, truncated)
    }

    private static func formatOffsetHex(_ offset: Int) -> String {
        var value = UInt32(truncatingIfNeeded: offset)
        var chars = Array(repeating: Character("0"), count: 8)
        for i in stride(from: 7, through: 0, by: -1) {
            chars[i] = hexChars[Int(value & 0x0F)]
            value >>= 4
        }
        return String(chars)
    }
}

// MARK: - #15 Vim Modal Motion & Edit Engine
