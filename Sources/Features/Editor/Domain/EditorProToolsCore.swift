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
