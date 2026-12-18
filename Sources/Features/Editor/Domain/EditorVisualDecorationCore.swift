import Foundation

public struct BracketPairSpan: Equatable, Sendable {
    public let openOffset: Int
    public let closeOffset: Int
    public let depth: Int
    public let symbol: Character

    public init(openOffset: Int, closeOffset: Int, depth: Int, symbol: Character) {
        self.openOffset = openOffset
        self.closeOffset = closeOffset
        self.depth = depth
        self.symbol = symbol
    }
}

public struct InlineColorLiteral: Identifiable, Equatable, Sendable {
    public let id: String
    public let lineNumber: Int
    public let hexString: String
    public let rawText: String
    public let utf16Range: NSRange

    public init(
        id: String? = nil,
        lineNumber: Int,
        hexString: String,
        rawText: String,
        utf16Range: NSRange
    ) {
        self.id = id ?? "\(lineNumber)-\(utf16Range.location)"
        self.lineNumber = lineNumber
        self.hexString = hexString
        self.rawText = rawText
        self.utf16Range = utf16Range
    }
}

public struct InlineImageReference: Identifiable, Equatable, Sendable {
    public let id: String
    public let lineNumber: Int
    public let relativePath: String

    public init(id: String? = nil, lineNumber: Int, relativePath: String) {
        self.id = id ?? "\(lineNumber):\(relativePath)"
        self.lineNumber = lineNumber
        self.relativePath = relativePath
    }
}

public enum EditorVisualDecorationCore {
    private static let hexColorRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_&])#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{3})(?![0-9A-Fa-fA-Za-z_])"#,
        options: []
    )

    private static let rgbColorRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])rgb\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*\)"#,
        options: [.caseInsensitive]
    )

    private static let quotedImageRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(["'])([^"'\r\n]+?\.(?:png|jpg|jpeg|webp|gif|svg))(?:\?[^"'\r\n]*)?(?:#[^"'\r\n]*)?\1"#,
        options: [.caseInsensitive]
    )

    private static let slashScalar: UnicodeScalar = "/"
    private static let starScalar: UnicodeScalar = "*"
    private static let quoteScalar: UnicodeScalar = "\""

    public static func matchRainbowBrackets(in code: String) -> [BracketPairSpan] {
        guard !code.isEmpty else { return [] }
        let scalars = Array(code.unicodeScalars)
        var utf16Offsets: [Int] = []
        utf16Offsets.reserveCapacity(scalars.count)
        var runningOffset = 0
        for scalar in scalars {
            utf16Offsets.append(runningOffset)
            runningOffset += scalar.utf16.count
        }

        var stack: [(openOffset: Int, symbol: Character, closeScalar: UnicodeScalar, depth: Int)] = []
        var spans: [BracketPairSpan] = []

        var i = 0
        let count = scalars.count
        var inLineComment = false
        var inBlockComment = false
        var inDoubleQuote = false
        var inSingleQuote = false
        var inBacktick = false
        var inTripleQuote = false

        while i < count {
            let s = scalars[i]
            let next: UnicodeScalar? = (i + 1 < count) ? scalars[i + 1] : nil
            let third: UnicodeScalar? = (i + 2 < count) ? scalars[i + 2] : nil

            if inLineComment {
                if s == "\n" {
                    inLineComment = false
                }
                i += 1
                continue
            }

            if inBlockComment {
                if s == Self.starScalar && next == Self.slashScalar {
                    inBlockComment = false
                    i += 2
                } else {
                    i += 1
                }
                continue
            }

            if inTripleQuote {
                if s == Self.quoteScalar && next == Self.quoteScalar && third == Self.quoteScalar {
                    inTripleQuote = false
                    i += 3
                } else {
                    i += 1
                }
                continue
            }

            if inDoubleQuote {
                if s == "\\" && next != nil {
                    i += 2
                    continue
                }
                if s == "\"" || s == "\n" {
                    inDoubleQuote = false
                }
                i += 1
                continue
            }

            if inSingleQuote {
                if s == "\\" && next != nil {
                    i += 2
                    continue
                }
                if s == "'" || s == "\n" {
                    inSingleQuote = false
                }
                i += 1
                continue
            }

            if inBacktick {
                if s == "\\" && next != nil {
                    i += 2
                    continue
                }
                if s == "`" {
                    inBacktick = false
                }
                i += 1
                continue
            }

            if s == Self.slashScalar && next == Self.slashScalar {
                inLineComment = true
                i += 2
                continue
            }
            if s == Self.slashScalar && next == Self.starScalar {
                inBlockComment = true
                i += 2
                continue
            }
            if s == Self.quoteScalar && next == Self.quoteScalar && third == Self.quoteScalar {
                inTripleQuote = true
                i += 3
                continue
            }
            if s == "\"" {
                inDoubleQuote = true
                i += 1
                continue
            }
            if s == "'" {
                if hasClosingSingleQuoteBeforeNewline(scalars: scalars, from: i + 1) {
                    inSingleQuote = true
                }
                i += 1
                continue
            }
            if s == "`" {
                inBacktick = true
                i += 1
                continue
            }

            let offset = utf16Offsets[i]
            if s == "(" {
                stack.append((openOffset: offset, symbol: "(", closeScalar: ")", depth: stack.count))
            } else if s == "[" {
                stack.append((openOffset: offset, symbol: "[", closeScalar: "]", depth: stack.count))
            } else if s == "{" {
                stack.append((openOffset: offset, symbol: "{", closeScalar: "}", depth: stack.count))
            } else if s == ")" || s == "]" || s == "}" {
                if let matchIdx = stack.lastIndex(where: { $0.closeScalar == s }) {
                    let open = stack[matchIdx]
                    stack.removeSubrange(matchIdx..<stack.count)
                    spans.append(BracketPairSpan(
                        openOffset: open.openOffset,
                        closeOffset: offset,
                        depth: open.depth,
                        symbol: open.symbol
                    ))
                }
            }
            i += 1
        }

        return spans.sorted { $0.openOffset < $1.openOffset }
    }

    public static func detectInlineColors(in code: String) -> [InlineColorLiteral] {
        guard !code.isEmpty else { return [] }
        let ns = code as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let lineStarts = buildLineStartUTF16Offsets(in: code)
        var results: [InlineColorLiteral] = []

        if let hexRegex = hexColorRegex {
            for match in hexRegex.matches(in: code, options: [], range: fullRange) {
                let raw = ns.substring(with: match.range)
                let hexDigits = ns.substring(with: match.range(at: 1)).uppercased()
                let normalizedHex: String
                if hexDigits.count == 3 {
                    let chars = Array(hexDigits)
                    normalizedHex = "#\(chars[0])\(chars[0])\(chars[1])\(chars[1])\(chars[2])\(chars[2])"
                } else {
                    normalizedHex = "#\(hexDigits)"
                }
                let lineNo = lineNumber(forUTF16Offset: match.range.location, lineStarts: lineStarts)
                results.append(InlineColorLiteral(
                    lineNumber: lineNo,
                    hexString: normalizedHex,
                    rawText: raw,
                    utf16Range: match.range
                ))
            }
        }

        if let rgbRegex = rgbColorRegex {
            for match in rgbRegex.matches(in: code, options: [], range: fullRange) {
                guard let r = Int(ns.substring(with: match.range(at: 1))),
                      let g = Int(ns.substring(with: match.range(at: 2))),
                      let b = Int(ns.substring(with: match.range(at: 3))),
                      (0...255).contains(r),
                      (0...255).contains(g),
                      (0...255).contains(b) else {
                    continue
                }
                let raw = ns.substring(with: match.range)
                let normalizedHex = String(format: "#%02X%02X%02X", r, g, b)
                let lineNo = lineNumber(forUTF16Offset: match.range.location, lineStarts: lineStarts)
                results.append(InlineColorLiteral(
                    lineNumber: lineNo,
                    hexString: normalizedHex,
                    rawText: raw,
                    utf16Range: match.range
                ))
            }
        }

        return results.sorted { $0.utf16Range.location < $1.utf16Range.location }
    }

    public static func detectInlineImageReferences(in code: String) -> [InlineImageReference] {
        guard !code.isEmpty, let regex = quotedImageRegex else { return [] }
        let ns = code as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let lineStarts = buildLineStartUTF16Offsets(in: code)

        var results: [InlineImageReference] = []
        var seen: Set<String> = []

        for match in regex.matches(in: code, options: [], range: fullRange) {
            let rawCandidate = ns.substring(with: match.range(at: 2))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawCandidate.isEmpty else { continue }

            let lower = rawCandidate.lowercased()
            if lower.hasPrefix("http://")
                || lower.hasPrefix("https://")
                || lower.hasPrefix("data:")
                || lower.hasPrefix("file://")
                || lower.hasPrefix("ftp://")
                || lower.hasPrefix("//")
                || rawCandidate.hasPrefix("/")
                || rawCandidate.contains("\\")
                || rawCandidate.contains("..") {
                continue
            }

            let cleaned = rawCandidate.hasPrefix("./")
                ? String(rawCandidate.dropFirst(2))
                : rawCandidate
            guard AgentFilePatchEngine.isSafeRelativePath(cleaned),
                  !AgentContextSecretGuard.isSensitivePath(cleaned) else {
                continue
            }

            let lineNo = lineNumber(forUTF16Offset: match.range.location, lineStarts: lineStarts)
            let key = "\(lineNo):\(cleaned)"
            if seen.insert(key).inserted {
                results.append(InlineImageReference(
                    id: key,
                    lineNumber: lineNo,
                    relativePath: cleaned
                ))
            }
        }
        return results
    }

    private static func hasClosingSingleQuoteBeforeNewline(scalars: [UnicodeScalar], from start: Int) -> Bool {
        var idx = start
        while idx < scalars.count {
            let s = scalars[idx]
            if s == "\n" || s == "\r" {
                return false
            }
            if s == "\\" && idx + 1 < scalars.count {
                idx += 2
                continue
            }
            if s == "'" {
                return true
            }
            idx += 1
        }
        return false
    }

    private static func buildLineStartUTF16Offsets(in text: String) -> [Int] {
        var starts: [Int] = [0]
        var offset = 0
        for codeUnit in text.utf16 {
            offset += 1
            if codeUnit == 0x0A {
                starts.append(offset)
            }
        }
        return starts
    }

    private static func lineNumber(forUTF16Offset offset: Int, lineStarts: [Int]) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low + 1
    }
}

// MARK: - #10 Project-Wide Search & Replace with Regex + Glob
