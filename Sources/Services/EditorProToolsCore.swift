import Foundation

// MARK: - #8 Code Folding & Sticky Scroll

public struct CodeFoldRegion: Identifiable, Equatable, Sendable {
    public let id: String
    public let startLine: Int
    public let endLine: Int
    public let headerPreview: String
    public let depth: Int

    public init(
        id: String? = nil,
        startLine: Int,
        endLine: Int,
        headerPreview: String,
        depth: Int
    ) {
        self.id = id ?? "\(startLine)-\(endLine)-\(depth)"
        self.startLine = startLine
        self.endLine = endLine
        self.headerPreview = headerPreview
        self.depth = depth
    }
}

public enum CodeFoldingAndStickyCore {
    private static let indentBasedLanguages: Set<String> = [
        "python", "py", "yaml", "yml", "nim", "coffeescript"
    ]

    private static let controlFlowKeywords: Set<String> = [
        "if", "else", "elif", "for", "while", "switch", "case", "default",
        "try", "catch", "except", "finally", "do", "guard", "repeat",
        "with", "return", "throw", "defer", "break", "continue"
    ]

    private static let stickyScopeKeywords: Set<String> = [
        "class", "struct", "enum", "protocol", "actor", "extension",
        "func", "def", "function", "interface", "trait", "impl",
        "namespace", "module", "mod", "fn", "type", "object",
        "record", "package", "init", "deinit", "subscript", "section"
    ]

    public static func detectFoldRegions(in code: String, languageHint: String) -> [CodeFoldRegion] {
        guard !code.isEmpty else { return [] }
        let normalized = code
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard lines.count >= 2 else { return [] }

        let hint = languageHint
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if indentBasedLanguages.contains(hint) || hint.contains("python") || hint.contains("yaml") {
            return detectIndentFoldRegions(lines: lines, isYAML: hint == "yaml" || hint == "yml" || hint.contains("yaml"))
        }
        return detectBraceFoldRegions(lines: lines)
    }

    public static func stickyHeaderChain(
        in code: String,
        atLine: Int,
        languageHint: String
    ) -> [CodeFoldRegion] {
        guard atLine >= 1 else { return [] }
        let regions = detectFoldRegions(in: code, languageHint: languageHint)
        guard !regions.isEmpty else { return [] }

        let hint = languageHint
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let isYAML = hint == "yaml" || hint == "yml" || hint.contains("yaml")

        let enclosing = regions.filter { region in
            region.startLine <= atLine
                && atLine <= region.endLine
                && isStickyScopeHeader(region.headerPreview, isYAML: isYAML)
        }

        let sorted = enclosing.sorted { lhs, rhs in
            if lhs.depth != rhs.depth {
                return lhs.depth < rhs.depth
            }
            return lhs.startLine < rhs.startLine
        }

        var deduped: [CodeFoldRegion] = []
        var seenStartLines: Set<Int> = []
        for region in sorted {
            if seenStartLines.insert(region.startLine).inserted {
                deduped.append(region)
                if deduped.count == 3 {
                    break
                }
            }
        }
        return deduped
    }

    public static func collapsedPreview(
        of code: String,
        foldedStartLines: Set<Int>,
        regions: [CodeFoldRegion]
    ) -> String {
        guard !code.isEmpty else { return "" }
        let normalized = code
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard !foldedStartLines.isEmpty, !regions.isEmpty else {
            return normalized
        }

        var regionByStart: [Int: CodeFoldRegion] = [:]
        for region in regions where foldedStartLines.contains(region.startLine) {
            if let existing = regionByStart[region.startLine] {
                if region.endLine > existing.endLine {
                    regionByStart[region.startLine] = region
                }
            } else {
                regionByStart[region.startLine] = region
            }
        }

        var output: [String] = []
        output.reserveCapacity(lines.count)
        var lineNumber = 1
        while lineNumber <= lines.count {
            if let fold = regionByStart[lineNumber],
               fold.endLine > lineNumber,
               fold.endLine <= lines.count {
                let hiddenLines = fold.endLine - lineNumber
                let unit = hiddenLines == 1 ? "line" : "lines"
                output.append("\(lines[lineNumber - 1]) … // \(hiddenLines) \(unit) folded")
                lineNumber = fold.endLine + 1
            } else {
                output.append(lines[lineNumber - 1])
                lineNumber += 1
            }
        }
        return output.joined(separator: "\n")
    }

    private static func detectBraceFoldRegions(lines: [String]) -> [CodeFoldRegion] {
        var stack: [(startLine: Int, depth: Int, header: String)] = []
        var regions: [CodeFoldRegion] = []
        var inBlockComment = false
        var inTripleQuote = false

        for (index, rawLine) in lines.enumerated() {
            let lineNumber = index + 1
            let chars = Array(rawLine)
            let count = chars.count
            var i = 0
            var inDoubleQuote = false
            var inSingleQuote = false
            var inBacktick = false

            while i < count {
                let ch = chars[i]
                let next: Character? = (i + 1 < count) ? chars[i + 1] : nil
                let third: Character? = (i + 2 < count) ? chars[i + 2] : nil

                if inBlockComment {
                    if ch == "*" && next == "/" {
                        inBlockComment = false
                        i += 2
                    } else {
                        i += 1
                    }
                    continue
                }

                if inTripleQuote {
                    if ch == "\"" && next == "\"" && third == "\"" {
                        inTripleQuote = false
                        i += 3
                    } else {
                        i += 1
                    }
                    continue
                }

                if inDoubleQuote {
                    if ch == "\\" && next != nil {
                        i += 2
                        continue
                    }
                    if ch == "\"" {
                        inDoubleQuote = false
                    }
                    i += 1
                    continue
                }

                if inSingleQuote {
                    if ch == "\\" && next != nil {
                        i += 2
                        continue
                    }
                    if ch == "'" {
                        inSingleQuote = false
                    }
                    i += 1
                    continue
                }

                if inBacktick {
                    if ch == "\\" && next != nil {
                        i += 2
                        continue
                    }
                    if ch == "`" {
                        inBacktick = false
                    }
                    i += 1
                    continue
                }

                if ch == "/" && next == "/" {
                    break
                }
                if ch == "/" && next == "*" {
                    inBlockComment = true
                    i += 2
                    continue
                }
                if ch == "\"" && next == "\"" && third == "\"" {
                    inTripleQuote = true
                    i += 3
                    continue
                }
                if ch == "\"" {
                    inDoubleQuote = true
                    i += 1
                    continue
                }
                if ch == "'" {
                    if hasClosingSingleQuoteOnLine(chars: chars, from: i + 1) {
                        inSingleQuote = true
                    }
                    i += 1
                    continue
                }
                if ch == "`" {
                    inBacktick = true
                    i += 1
                    continue
                }

                if ch == "{" {
                    let preview = String(rawLine.trimmingCharacters(in: .whitespaces).prefix(120))
                    stack.append((startLine: lineNumber, depth: stack.count, header: preview))
                } else if ch == "}" {
                    if let open = stack.popLast(), lineNumber > open.startLine {
                        regions.append(CodeFoldRegion(
                            startLine: open.startLine,
                            endLine: lineNumber,
                            headerPreview: open.header,
                            depth: open.depth
                        ))
                    }
                }
                i += 1
            }
        }

        return regions.sorted { lhs, rhs in
            if lhs.startLine != rhs.startLine {
                return lhs.startLine < rhs.startLine
            }
            if lhs.depth != rhs.depth {
                return lhs.depth < rhs.depth
            }
            return lhs.endLine > rhs.endLine
        }
    }

    private static func hasClosingSingleQuoteOnLine(chars: [Character], from start: Int) -> Bool {
        var idx = start
        while idx < chars.count {
            if chars[idx] == "\\" && idx + 1 < chars.count {
                idx += 2
                continue
            }
            if chars[idx] == "'" {
                return true
            }
            idx += 1
        }
        return false
    }

    private static func detectIndentFoldRegions(lines: [String], isYAML: Bool) -> [CodeFoldRegion] {
        struct LineMeta {
            let indent: Int
            let trimmed: String
            let isBlank: Bool
            let isComment: Bool
            let insideMultilineString: Bool
        }

        var metas: [LineMeta] = []
        metas.reserveCapacity(lines.count)
        var tripleDelimiter: String? = nil

        for line in lines {
            let indent = leadingIndentWidth(of: line)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isBlank = trimmed.isEmpty
            let startedInMultiline = (tripleDelimiter != nil)
            let isComment = !startedInMultiline && trimmed.hasPrefix("#")

            if !isYAML && !isComment {
                if let activeDelim = tripleDelimiter {
                    let occurrences = countNonOverlapping(activeDelim, in: line)
                    if occurrences % 2 == 1 {
                        tripleDelimiter = nil
                    }
                } else {
                    let dq = countNonOverlapping("\"\"\"", in: line)
                    let sq = countNonOverlapping("'''", in: line)
                    if dq % 2 == 1 {
                        tripleDelimiter = "\"\"\""
                    } else if sq % 2 == 1 {
                        tripleDelimiter = "'''"
                    }
                }
            }

            metas.append(LineMeta(
                indent: indent,
                trimmed: trimmed,
                isBlank: isBlank,
                isComment: isComment,
                insideMultilineString: startedInMultiline
            ))
        }

        var regions: [CodeFoldRegion] = []
        for idx in 0..<metas.count {
            let current = metas[idx]
            if current.isBlank || current.isComment || current.insideMultilineString {
                continue
            }

            var nextIdx = idx + 1
            while nextIdx < metas.count && (metas[nextIdx].isBlank || metas[nextIdx].isComment) {
                nextIdx += 1
            }
            guard nextIdx < metas.count else { continue }
            guard metas[nextIdx].indent > current.indent else { continue }

            var scan = nextIdx
            var lastContentIdx = nextIdx
            while scan < metas.count {
                let candidate = metas[scan]
                if candidate.isBlank {
                    scan += 1
                    continue
                }
                if candidate.insideMultilineString {
                    lastContentIdx = scan
                    scan += 1
                    continue
                }
                if candidate.indent <= current.indent {
                    break
                }
                lastContentIdx = scan
                scan += 1
            }

            if lastContentIdx > idx {
                let startLine = idx + 1
                let endLine = lastContentIdx + 1
                let depth = regions.filter { $0.startLine < startLine && $0.endLine >= endLine }.count
                regions.append(CodeFoldRegion(
                    startLine: startLine,
                    endLine: endLine,
                    headerPreview: String(current.trimmed.prefix(120)),
                    depth: depth
                ))
            }
        }

        return regions
    }

    private static func leadingIndentWidth(of line: String) -> Int {
        var width = 0
        for ch in line {
            if ch == " " {
                width += 1
            } else if ch == "\t" {
                width += 4
            } else {
                break
            }
        }
        return width
    }

    private static func countNonOverlapping(_ token: String, in text: String) -> Int {
        guard !token.isEmpty else { return 0 }
        var count = 0
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: token, range: searchStart..<text.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    private static func isStickyScopeHeader(_ header: String, isYAML: Bool) -> Bool {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if isYAML {
            return trimmed.hasSuffix(":") && !trimmed.hasPrefix("-") && !trimmed.hasPrefix("#")
        }

        let words = extractLeadingWords(from: trimmed)
        guard let firstWord = words.first else { return false }
        if controlFlowKeywords.contains(firstWord) {
            return false
        }

        for word in words {
            if stickyScopeKeywords.contains(word) {
                return true
            }
        }

        // JS/TS arrow function or class method declarations like `const render = () => {` or `handleClick(e) {`
        if trimmed.contains("=>") && trimmed.contains("{") {
            return true
        }
        if trimmed.contains("(") && trimmed.contains(")") && trimmed.hasSuffix("{") {
            return true
        }
        return false
    }

    private static func extractLeadingWords(from line: String) -> [String] {
        var words: [String] = []
        var current = ""
        for scalar in line.unicodeScalars {
            let isWordChar = CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
            if isWordChar {
                current.unicodeScalars.append(scalar)
            } else {
                if !current.isEmpty {
                    words.append(current.lowercased())
                    current = ""
                    if words.count >= 6 { break }
                }
                if scalar == "(" || scalar == "{" || scalar == ":" || scalar == "=" {
                    break
                }
            }
        }
        if !current.isEmpty && words.count < 6 {
            words.append(current.lowercased())
        }
        return words
    }
}

// MARK: - #9 Rainbow Brackets, Inline Colors & Inline Image References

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
        self.id = id ?? "\(lineNumber)-\(utf16Range.location)-\(hexString)"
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

public struct ProjectSearchMatch: Identifiable, Equatable, Sendable {
    public let id: String
    public let filePath: String
    public let lineNumber: Int
    public let lineText: String
    public let matchCount: Int

    public init(
        id: String? = nil,
        filePath: String,
        lineNumber: Int,
        lineText: String,
        matchCount: Int
    ) {
        self.id = id ?? "\(filePath):\(lineNumber)"
        self.filePath = filePath
        self.lineNumber = lineNumber
        self.lineText = lineText
        self.matchCount = matchCount
    }
}

public struct ProjectReplacePreview: Identifiable, Equatable, Sendable {
    public let id: String
    public let filePath: String
    public let matchCount: Int
    public let originalContent: String
    public let updatedContent: String

    public init(
        id: String? = nil,
        filePath: String,
        matchCount: Int,
        originalContent: String,
        updatedContent: String
    ) {
        self.id = id ?? filePath
        self.filePath = filePath
        self.matchCount = matchCount
        self.originalContent = originalContent
        self.updatedContent = updatedContent
    }
}

public enum ProjectSearchReplaceCore {
    public static func matchesGlob(_ path: String, pattern rawPattern: String) -> Bool {
        let tokens = rawPattern
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return true }

        let normalizedPath = normalizeRelativePath(path)
        let fileName = normalizedPath.split(separator: "/").last.map(String.init) ?? normalizedPath

        var positives: [String] = []
        var negatives: [String] = []
        for token in tokens {
            if token.hasPrefix("!") {
                let body = String(token.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    negatives.append(body)
                }
            } else {
                positives.append(token)
            }
        }

        if !positives.isEmpty {
            let matchedPositive = positives.contains { singleGlobMatches(path: normalizedPath, fileName: fileName, glob: $0) }
            if !matchedPositive {
                return false
            }
        }

        for neg in negatives {
            if singleGlobMatches(path: normalizedPath, fileName: fileName, glob: neg) {
                return false
            }
        }
        return true
    }

    public static func search(
        files: [(path: String, content: String)],
        query: String,
        isRegex: Bool,
        caseSensitive: Bool,
        globPattern: String,
        maxMatches: Int = 400
    ) -> [ProjectSearchMatch] {
        guard !query.isEmpty, maxMatches > 0 else { return [] }
        guard let regex = compileQueryRegex(query: query, isRegex: isRegex, caseSensitive: caseSensitive) else {
            return []
        }

        var results: [ProjectSearchMatch] = []
        for entry in files {
            let cleanPath = normalizeRelativePath(entry.path)
            guard !cleanPath.isEmpty,
                  !AgentContextSecretGuard.isSensitivePath(cleanPath),
                  matchesGlob(cleanPath, pattern: globPattern) else {
                continue
            }

            let normalizedContent = entry.content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let lines = normalizedContent.components(separatedBy: "\n")

            for (idx, line) in lines.enumerated() {
                let nsLine = line as NSString
                let count = regex.numberOfMatches(
                    in: line,
                    options: [],
                    range: NSRange(location: 0, length: nsLine.length)
                )
                if count > 0 {
                    let lineNo = idx + 1
                    results.append(ProjectSearchMatch(
                        id: "\(cleanPath):\(lineNo)",
                        filePath: cleanPath,
                        lineNumber: lineNo,
                        lineText: String(line.prefix(240)),
                        matchCount: count
                    ))
                    if results.count >= maxMatches {
                        return results
                    }
                }
            }
        }
        return results
    }

    public static func previewReplace(
        files: [(path: String, content: String)],
        query: String,
        replacement: String,
        isRegex: Bool,
        caseSensitive: Bool,
        globPattern: String
    ) -> [ProjectReplacePreview] {
        guard !query.isEmpty else { return [] }
        guard let regex = compileQueryRegex(query: query, isRegex: isRegex, caseSensitive: caseSensitive) else {
            return []
        }
        let template = isRegex
            ? replacement
            : NSRegularExpression.escapedTemplate(for: replacement)

        var previews: [ProjectReplacePreview] = []
        for entry in files {
            let cleanPath = normalizeRelativePath(entry.path)
            guard !cleanPath.isEmpty,
                  !AgentContextSecretGuard.isSensitivePath(cleanPath),
                  matchesGlob(cleanPath, pattern: globPattern) else {
                continue
            }

            let nsContent = entry.content as NSString
            let fullRange = NSRange(location: 0, length: nsContent.length)
            let count = regex.numberOfMatches(in: entry.content, options: [], range: fullRange)
            guard count > 0 else { continue }

            let updated = regex.stringByReplacingMatches(
                in: entry.content,
                options: [],
                range: fullRange,
                withTemplate: template
            )
            if updated != entry.content {
                previews.append(ProjectReplacePreview(
                    id: cleanPath,
                    filePath: cleanPath,
                    matchCount: count,
                    originalContent: entry.content,
                    updatedContent: updated
                ))
            }
        }
        return previews
    }

    private static func compileQueryRegex(
        query: String,
        isRegex: Bool,
        caseSensitive: Bool
    ) -> NSRegularExpression? {
        let pattern = isRegex ? query : NSRegularExpression.escapedPattern(for: query)
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        return try? NSRegularExpression(pattern: pattern, options: options)
    }

    private static func normalizeRelativePath(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("./") {
            cleaned = String(cleaned.dropFirst(2))
        }
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        return cleaned
    }

    private static func singleGlobMatches(path: String, fileName: String, glob rawGlob: String) -> Bool {
        let glob = normalizeRelativePath(rawGlob)
        guard !glob.isEmpty else { return false }

        let hasSlash = glob.contains("/")
        let regexBody = globToRegexBody(glob, matchAcrossSlashes: hasSlash)
        let fullPattern = hasSlash ? "(?:^|/)\(regexBody)$" : "^\(regexBody)$"
        guard let regex = try? NSRegularExpression(pattern: fullPattern, options: [.caseInsensitive]) else {
            return false
        }
        let target = hasSlash ? path : fileName
        let nsTarget = target as NSString
        return regex.firstMatch(in: target, options: [], range: NSRange(location: 0, length: nsTarget.length)) != nil
    }

    private static func globToRegexBody(_ glob: String, matchAcrossSlashes: Bool) -> String {
        let chars = Array(glob)
        var out = ""
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "*" {
                if i + 1 < chars.count && chars[i + 1] == "*" {
                    out += ".*"
                    i += 2
                } else {
                    out += matchAcrossSlashes ? ".*" : "[^/]*"
                    i += 1
                }
            } else if ch == "?" {
                out += "[^/]"
                i += 1
            } else {
                out += NSRegularExpression.escapedPattern(for: String(ch))
                i += 1
            }
        }
        return out
    }
}

// MARK: - #11 Bookmarks & TODO/FIXME Explorer

public struct CodeBookmark: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let filePath: String
    public let lineNumber: Int
    public var label: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        filePath: String,
        lineNumber: Int,
        label: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.filePath = filePath
        self.lineNumber = max(1, lineNumber)
        self.label = label
        self.createdAt = createdAt
    }
}

public struct TodoAnnotationItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let tag: String
    public let filePath: String
    public let lineNumber: Int
    public let message: String

    public init(
        id: String? = nil,
        tag: String,
        filePath: String,
        lineNumber: Int,
        message: String
    ) {
        self.id = id ?? "\(filePath):\(lineNumber):\(tag)"
        self.tag = tag
        self.filePath = filePath
        self.lineNumber = lineNumber
        self.message = message
    }
}

public enum BookmarkAndTodoCore {
    private static let todoRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?://|#|/\*|\*|--|<!--|;)\s*\b(TODO|FIXME|HACK|NOTE|BUG)\b(?:\([^)]*\))?\s*:?\s*(.*)$"#,
        options: [.caseInsensitive]
    )

    public static func scanTodos(
        in files: [(path: String, content: String)],
        maxItems: Int = 300
    ) -> [TodoAnnotationItem] {
        guard maxItems > 0, let regex = todoRegex else { return [] }
        var items: [TodoAnnotationItem] = []

        for entry in files {
            let cleanPath = entry.path
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanPath.isEmpty,
                  !AgentContextSecretGuard.isSensitivePath(cleanPath) else {
                continue
            }

            let normalized = entry.content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let lines = normalized.components(separatedBy: "\n")

            for (idx, line) in lines.enumerated() {
                let nsLine = line as NSString
                guard let match = regex.firstMatch(
                    in: line,
                    options: [],
                    range: NSRange(location: 0, length: nsLine.length)
                ) else {
                    continue
                }
                let tag = nsLine.substring(with: match.range(at: 1)).uppercased()
                var msg = nsLine.substring(with: match.range(at: 2))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if msg.hasSuffix("*/") {
                    msg = String(msg.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if msg.hasSuffix("-->") {
                    msg = String(msg.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let lineNo = idx + 1
                items.append(TodoAnnotationItem(
                    id: "\(cleanPath):\(lineNo):\(tag)",
                    tag: tag,
                    filePath: cleanPath,
                    lineNumber: lineNo,
                    message: msg
                ))
                if items.count >= maxItems {
                    return items
                }
            }
        }
        return items
    }
}

// MARK: - #13 Jupyter Notebook (.ipynb) Parser & Serializer

public enum NotebookCellKind: String, Codable, Equatable, CaseIterable, Sendable {
    case markdown
    case code
    case raw
}

public struct NotebookCell: Identifiable, Equatable, Sendable {
    public let id: String
    public var kind: NotebookCellKind
    public var source: String
    public var outputs: [String]
    public var executionCount: Int?

    public init(
        id: String = UUID().uuidString,
        kind: NotebookCellKind,
        source: String,
        outputs: [String] = [],
        executionCount: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.source = source
        self.outputs = outputs
        self.executionCount = executionCount
    }
}

public struct JupyterNotebookDocument: Equatable, Sendable {
    public var languageName: String
    public var cells: [NotebookCell]

    public init(languageName: String = "python", cells: [NotebookCell] = []) {
        self.languageName = languageName
        self.cells = cells
    }
}

public enum JupyterNotebookError: Error, LocalizedError, Equatable, Sendable {
    case invalidJSON
    case invalidStructure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "Invalid Jupyter Notebook JSON."
        case .invalidStructure(let detail):
            return "Invalid Jupyter Notebook structure: \(detail)"
        }
    }
}

public enum JupyterNotebookCore {
    public static func parse(data: Data) throws -> JupyterNotebookDocument {
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw JupyterNotebookError.invalidJSON
        }
        guard let root = rawObj as? [String: Any] else {
            throw JupyterNotebookError.invalidStructure("Root JSON must be an object.")
        }
        guard let rawCells = root["cells"] as? [[String: Any]] else {
            throw JupyterNotebookError.invalidStructure("Missing 'cells' array.")
        }

        let metadata = root["metadata"] as? [String: Any]
        let kernelspec = metadata?["kernelspec"] as? [String: Any]
        let langInfo = metadata?["language_info"] as? [String: Any]
        let languageName = (kernelspec?["language"] as? String)
            ?? (langInfo?["name"] as? String)
            ?? "python"

        var parsedCells: [NotebookCell] = []
        parsedCells.reserveCapacity(rawCells.count)

        for (idx, cellDict) in rawCells.enumerated() {
            let rawType = (cellDict["cell_type"] as? String)?.lowercased() ?? "raw"
            let kind = NotebookCellKind(rawValue: rawType) ?? .raw
            let cellID = (cellDict["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "cell-\(idx + 1)"
            let source = flattenTextField(cellDict["source"])

            let execCount: Int?
            if let rawExec = cellDict["execution_count"], !(rawExec is Bool), let intVal = rawExec as? Int {
                execCount = intVal
            } else {
                execCount = nil
            }

            var outputs: [String] = []
            if let rawOutputs = cellDict["outputs"] as? [[String: Any]] {
                for outObj in rawOutputs {
                    let outType = (outObj["output_type"] as? String)?.lowercased() ?? ""
                    if outType == "stream" {
                        let txt = flattenTextField(outObj["text"])
                        if !txt.isEmpty {
                            outputs.append(txt)
                        }
                    } else if outType == "execute_result" || outType == "display_data" {
                        if let dataDict = outObj["data"] as? [String: Any] {
                            let plain = flattenTextField(dataDict["text/plain"])
                            if !plain.isEmpty {
                                outputs.append(plain)
                            }
                        }
                    } else if outType == "error" {
                        let ename = (outObj["ename"] as? String) ?? "Error"
                        let evalue = (outObj["evalue"] as? String) ?? ""
                        let summary = evalue.isEmpty ? ename : "\(ename): \(evalue)"
                        outputs.append(summary)
                    }
                }
            }

            parsedCells.append(NotebookCell(
                id: cellID,
                kind: kind,
                source: source,
                outputs: outputs,
                executionCount: execCount
            ))
        }

        return JupyterNotebookDocument(
            languageName: languageName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "python" : languageName,
            cells: parsedCells
        )
    }

    public static func serialize(_ doc: JupyterNotebookDocument) throws -> Data {
        let lang = doc.languageName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "python"
            : doc.languageName
        let displayName = lang.lowercased() == "python" ? "Python 3" : lang.capitalized
        let kernelName = lang.lowercased() == "python" ? "python3" : lang.lowercased()

        let cellsJSON: [[String: Any]] = doc.cells.map { cell in
            var dict: [String: Any] = [
                "id": cell.id,
                "cell_type": cell.kind.rawValue,
                "metadata": [String: Any](),
                "source": splitNotebookLines(cell.source)
            ]
            if cell.kind == .code {
                if let execCount = cell.executionCount {
                    dict["execution_count"] = execCount
                } else {
                    dict["execution_count"] = NSNull()
                }
                let serializedOutputs: [[String: Any]] = cell.outputs.map { text in
                    [
                        "output_type": "stream",
                        "name": "stdout",
                        "text": splitNotebookLines(text)
                    ]
                }
                dict["outputs"] = serializedOutputs
            }
            return dict
        }

        let payload: [String: Any] = [
            "cells": cellsJSON,
            "metadata": [
                "kernelspec": [
                    "display_name": displayName,
                    "language": lang,
                    "name": kernelName
                ],
                "language_info": [
                    "name": lang
                ]
            ],
            "nbformat": 4,
            "nbformat_minor": 5
        ]

        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }

    private static func flattenTextField(_ raw: Any?) -> String {
        if let str = raw as? String {
            return str
        }
        if let lines = raw as? [String] {
            return lines.joined()
        }
        return ""
    }

    private static func splitNotebookLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var result: [String] = []
        var lineStart = normalized.startIndex
        var idx = normalized.startIndex
        while idx < normalized.endIndex {
            if normalized[idx] == "\n" {
                let nextIdx = normalized.index(after: idx)
                result.append(String(normalized[lineStart..<nextIdx]))
                lineStart = nextIdx
            }
            idx = normalized.index(after: idx)
        }
        if lineStart < normalized.endIndex {
            result.append(String(normalized[lineStart..<normalized.endIndex]))
        }
        return result
    }
}

// MARK: - #14 Hex Dump Binary Formatter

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

public enum VimMode: String, Codable, Equatable, CaseIterable, Sendable {
    case normal
    case insert
    case visual
    case command
}

public struct VimEditOutcome: Equatable, Sendable {
    public let text: String
    public let cursorLine: Int
    public let cursorColumn: Int
    public let mode: VimMode
    public let yankBuffer: String
    public let statusMessage: String
    public let requestedSave: Bool

    public init(
        text: String,
        cursorLine: Int,
        cursorColumn: Int,
        mode: VimMode,
        yankBuffer: String,
        statusMessage: String,
        requestedSave: Bool = false
    ) {
        self.text = text
        self.cursorLine = cursorLine
        self.cursorColumn = cursorColumn
        self.mode = mode
        self.yankBuffer = yankBuffer
        self.statusMessage = statusMessage
        self.requestedSave = requestedSave
    }
}

public enum VimMotionCore {
    /// Processes a Vim keystroke or compound command (`gg`, `dd`, `yy`, `:w`, etc.).
    /// `line` and `column` are 0-based coordinates (`0..<lineCount`, `0...lineLength`).
    public static func processKey(
        _ key: String,
        text: String,
        line: Int,
        column: Int,
        mode: VimMode,
        yankBuffer: String,
        pendingOperator: inout String
    ) -> VimEditOutcome {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        if lines.isEmpty { lines = [""] }

        var curLine = max(0, min(line, lines.count - 1))
        var curCol = max(0, min(column, lines[curLine].count))
        var curMode = mode
        var curYank = yankBuffer

        func clampNormalCol(lineIdx: Int, col: Int) -> Int {
            let len = lines[lineIdx].count
            guard len > 0 else { return 0 }
            return max(0, min(col, len - 1))
        }

        // Escape always returns cleanly to Normal mode
        if key == "Escape" || key == "Esc" || key == "\u{1B}" {
            pendingOperator = ""
            curMode = .normal
            curCol = clampNormalCol(lineIdx: curLine, col: curCol)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "-- NORMAL --",
                requestedSave: false
            )
        }

        // Direct save command `:w` / `:wq`
        if key == ":w" || key == ":wq" || key == ":write" {
            pendingOperator = ""
            curMode = .normal
            curCol = clampNormalCol(lineIdx: curLine, col: curCol)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Written (\(key))",
                requestedSave: true
            )
        }

        // Insert mode editing
        if curMode == .insert {
            pendingOperator = ""
            if key == "Backspace" || key == "\u{08}" || key == "\u{7F}" {
                if curCol > 0 {
                    var chars = Array(lines[curLine])
                    chars.remove(at: curCol - 1)
                    lines[curLine] = String(chars)
                    curCol -= 1
                } else if curLine > 0 {
                    let prevLen = lines[curLine - 1].count
                    lines[curLine - 1] += lines[curLine]
                    lines.remove(at: curLine)
                    curLine -= 1
                    curCol = prevLen
                }
                return VimEditOutcome(
                    text: lines.joined(separator: "\n"),
                    cursorLine: curLine,
                    cursorColumn: curCol,
                    mode: .insert,
                    yankBuffer: curYank,
                    statusMessage: "-- INSERT --",
                    requestedSave: false
                )
            }
            if key == "Return" || key == "\n" {
                let chars = Array(lines[curLine])
                let left = String(chars[0..<curCol])
                let right = String(chars[curCol..<chars.count])
                lines[curLine] = left
                lines.insert(right, at: curLine + 1)
                curLine += 1
                curCol = 0
                return VimEditOutcome(
                    text: lines.joined(separator: "\n"),
                    cursorLine: curLine,
                    cursorColumn: curCol,
                    mode: .insert,
                    yankBuffer: curYank,
                    statusMessage: "-- INSERT --",
                    requestedSave: false
                )
            }
            var chars = Array(lines[curLine])
            let inserted = Array(key)
            chars.insert(contentsOf: inserted, at: curCol)
            lines[curLine] = String(chars)
            curCol += inserted.count
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: .insert,
                yankBuffer: curYank,
                statusMessage: "-- INSERT --",
                requestedSave: false
            )
        }

        // Command mode
        if curMode == .command {
            pendingOperator = ""
            let trimmedCmd = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedCmd == "w" || trimmedCmd == "wq" || trimmedCmd == "write" {
                return VimEditOutcome(
                    text: lines.joined(separator: "\n"),
                    cursorLine: curLine,
                    cursorColumn: clampNormalCol(lineIdx: curLine, col: curCol),
                    mode: .normal,
                    yankBuffer: curYank,
                    statusMessage: "Written (:\(trimmedCmd))",
                    requestedSave: true
                )
            }
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: clampNormalCol(lineIdx: curLine, col: curCol),
                mode: .normal,
                yankBuffer: curYank,
                statusMessage: "Command: :\(trimmedCmd)",
                requestedSave: false
            )
        }

        // Normal & Visual modes
        curCol = clampNormalCol(lineIdx: curLine, col: curCol)

        let effectiveCommand: String
        if !pendingOperator.isEmpty {
            let combined = pendingOperator + key
            pendingOperator = ""
            if combined == "gg" || combined == "dd" || combined == "yy" {
                effectiveCommand = combined
            } else {
                effectiveCommand = key
            }
        } else if key == "g" || key == "d" || key == "y" {
            pendingOperator = key
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "\(key)…",
                requestedSave: false
            )
        } else {
            effectiveCommand = key
        }

        switch effectiveCommand {
        case ":":
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: .command,
                yankBuffer: curYank,
                statusMessage: ":",
                requestedSave: false
            )

        case "h":
            curCol = max(0, curCol - 1)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Move left (h)"
            )

        case "l":
            curCol = clampNormalCol(lineIdx: curLine, col: curCol + 1)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Move right (l)"
            )

        case "j":
            curLine = min(lines.count - 1, curLine + 1)
            curCol = clampNormalCol(lineIdx: curLine, col: curCol)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Move down (j)"
            )

        case "k":
            curLine = max(0, curLine - 1)
            curCol = clampNormalCol(lineIdx: curLine, col: curCol)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Move up (k)"
            )

        case "0":
            curCol = 0
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Line start (0)"
            )

        case "$":
            curCol = max(0, lines[curLine].count - 1)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Line end ($)"
            )

        case "w":
            let nextPos = moveWordForward(lines: lines, line: curLine, col: curCol)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: nextPos.line,
                cursorColumn: nextPos.col,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Next word (w)"
            )

        case "b":
            let prevPos = moveWordBackward(lines: lines, line: curLine, col: curCol)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: prevPos.line,
                cursorColumn: prevPos.col,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Previous word (b)"
            )

        case "gg":
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: 0,
                cursorColumn: 0,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Top of file (gg)"
            )

        case "G":
            let lastLine = max(0, lines.count - 1)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: lastLine,
                cursorColumn: 0,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Bottom of file (G)"
            )

        case "i":
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: .insert,
                yankBuffer: curYank,
                statusMessage: "-- INSERT --"
            )

        case "a":
            let insertCol = min(lines[curLine].count, curCol + (lines[curLine].isEmpty ? 0 : 1))
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: insertCol,
                mode: .insert,
                yankBuffer: curYank,
                statusMessage: "-- INSERT (append) --"
            )

        case "o":
            lines.insert("", at: curLine + 1)
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine + 1,
                cursorColumn: 0,
                mode: .insert,
                yankBuffer: curYank,
                statusMessage: "-- INSERT (new line) --"
            )

        case "v":
            let toggledMode: VimMode = (curMode == .visual) ? .normal : .visual
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: toggledMode,
                yankBuffer: curYank,
                statusMessage: toggledMode == .visual ? "-- VISUAL --" : "-- NORMAL --"
            )

        case "x":
            if !lines[curLine].isEmpty && curCol < lines[curLine].count {
                var chars = Array(lines[curLine])
                curYank = String(chars.remove(at: curCol))
                lines[curLine] = String(chars)
                curCol = clampNormalCol(lineIdx: curLine, col: curCol)
            }
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: .normal,
                yankBuffer: curYank,
                statusMessage: "Deleted char (x)"
            )

        case "dd":
            curYank = lines[curLine]
            if lines.count == 1 {
                lines[0] = ""
                curLine = 0
            } else {
                lines.remove(at: curLine)
                curLine = min(curLine, lines.count - 1)
            }
            curCol = 0
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: .normal,
                yankBuffer: curYank,
                statusMessage: "Deleted line (dd)"
            )

        case "yy":
            curYank = lines[curLine]
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: .normal,
                yankBuffer: curYank,
                statusMessage: "Yanked line (yy)"
            )

        case "p":
            guard !curYank.isEmpty else {
                return VimEditOutcome(
                    text: lines.joined(separator: "\n"),
                    cursorLine: curLine,
                    cursorColumn: curCol,
                    mode: .normal,
                    yankBuffer: curYank,
                    statusMessage: "Yank buffer is empty"
                )
            }
            let pastedLines = curYank.components(separatedBy: "\n")
            lines.insert(contentsOf: pastedLines, at: curLine + 1)
            curLine += 1
            curCol = 0
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: .normal,
                yankBuffer: curYank,
                statusMessage: "Pasted below (p)"
            )

        default:
            return VimEditOutcome(
                text: lines.joined(separator: "\n"),
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Unmapped key: \(effectiveCommand)"
            )
        }
    }

    public static func utf16Offset(forLine line: Int, column: Int, in text: String) -> Int {
        let safeLine = max(0, line)
        let safeCol = max(0, column)
        let utf16 = text.utf16
        var currentLine = 0
        var offset = 0
        var lineStartIndex = text.startIndex

        var idx = text.startIndex
        while currentLine < safeLine && idx < text.endIndex {
            let nextIdx = text.index(after: idx)
            let ch = text[idx]
            offset += String(ch).utf16.count
            if ch == "\n" || ch == "\r\n" {
                currentLine += 1
                lineStartIndex = nextIdx
            }
            idx = nextIdx
        }

        if currentLine < safeLine {
            return utf16.count
        }

        var colCount = 0
        var colIdx = lineStartIndex
        while colCount < safeCol && colIdx < text.endIndex {
            let ch = text[colIdx]
            if ch == "\n" || ch == "\r\n" || ch == "\r" {
                break
            }
            offset += String(ch).utf16.count
            colCount += 1
            colIdx = text.index(after: colIdx)
        }
        return min(offset, utf16.count)
    }

    public static func lineAndColumn(forUTF16Offset offset: Int, in text: String) -> (line: Int, column: Int) {
        let ns = text as NSString
        let clamped = max(0, min(offset, ns.length))
        let prefix = ns.substring(to: clamped).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = prefix.components(separatedBy: "\n")
        let lineIdx = max(0, lines.count - 1)
        let colIdx = lines.last?.count ?? 0
        return (lineIdx, colIdx)
    }

    private enum CharClass: Equatable {
        case whitespace
        case word
        case symbol
    }

    private static func classify(_ ch: Character) -> CharClass {
        if ch.isWhitespace {
            return .whitespace
        }
        if ch.isLetter || ch.isNumber || ch == "_" {
            return .word
        }
        return .symbol
    }

    private static func moveWordForward(lines: [String], line: Int, col: Int) -> (line: Int, col: Int) {
        var curLine = line
        var curCol = col
        let chars = Array(lines[curLine])

        if curCol < chars.count {
            let startClass = classify(chars[curCol])
            if startClass != .whitespace {
                while curCol < chars.count && classify(chars[curCol]) == startClass {
                    curCol += 1
                }
            }
            while curCol < chars.count && classify(chars[curCol]) == .whitespace {
                curCol += 1
            }
            if curCol < chars.count {
                return (curLine, curCol)
            }
        }

        if curLine + 1 < lines.count {
            curLine += 1
            let nextChars = Array(lines[curLine])
            var nextCol = 0
            while nextCol < nextChars.count && classify(nextChars[nextCol]) == .whitespace {
                nextCol += 1
            }
            return (curLine, min(nextCol, max(0, nextChars.count - 1)))
        }

        return (curLine, max(0, chars.count - 1))
    }

    private static func moveWordBackward(lines: [String], line: Int, col: Int) -> (line: Int, col: Int) {
        var curLine = line
        var curCol = col

        if curCol == 0 {
            if curLine == 0 {
                return (0, 0)
            }
            curLine -= 1
            let prevChars = Array(lines[curLine])
            if prevChars.isEmpty {
                return (curLine, 0)
            }
            curCol = prevChars.count - 1
            while curCol > 0 && classify(prevChars[curCol]) == .whitespace {
                curCol -= 1
            }
            let targetClass = classify(prevChars[curCol])
            while curCol > 0 && classify(prevChars[curCol - 1]) == targetClass {
                curCol -= 1
            }
            return (curLine, curCol)
        }

        let chars = Array(lines[curLine])
        curCol = min(curCol, chars.count - 1)
        if curCol > 0 {
            curCol -= 1
        }
        while curCol > 0 && classify(chars[curCol]) == .whitespace {
            curCol -= 1
        }
        let targetClass = classify(chars[curCol])
        while curCol > 0 && classify(chars[curCol - 1]) == targetClass {
            curCol -= 1
        }
        return (curLine, curCol)
    }
}
