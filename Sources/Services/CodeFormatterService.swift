import Foundation

public enum CodeFormatterService {

    /// Asynchronous formatter: uses native VPS formatters (clang-format, gofmt, rustfmt, black, prettier, shfmt, etc.) when SSH is connected,
    /// otherwise falls back to the zero-latency built-in language-aware offline formatter.
    @MainActor
    public static func format(
        _ code: String,
        language: CodeLanguage,
        tabWidth: Int,
        sshService: SSHWorkspaceService?,
        filePath: String? = nil
    ) async -> String {
        let maxRemoteFormatUTF8Bytes = 90_000
        if code.utf8.count <= maxRemoteFormatUTF8Bytes,
           let ssh = sshService, ssh.isConnected {
            let isSensitiveFile: Bool
            if let filePath, !filePath.isEmpty {
                let fileURL = URL(fileURLWithPath: filePath)
                let canon = WorkspaceManager.canonicalPath(fileURL)
                isSensitiveFile = AgentContextSecretGuard.isSensitivePath(filePath)
                    || AgentContextSecretGuard.isSensitivePath(canon)
            } else {
                isSensitiveFile = false
            }
            if !isSensitiveFile {
                let hasSensitiveContent = AIWebSearchCore.containsSecretLikeToken(code)
                    || !PreCommitSecretScanner.scanFile(
                        relativePath: filePath ?? "buffer.\(language.defaultExtension)",
                        content: code,
                        maxFindings: 1
                    ).isEmpty
                if !hasSensitiveContent,
                   let remoteCmd = vpsFormatterCommand(for: language, code: code),
                   let res = await ssh.executeCommandStdoutOnZeroExit(remoteCmd),
                   !res.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return res
                }
            }
        }
        return formatOfflineSynchronously(code, language: language, tabWidth: tabWidth)
    }

    /// Zero-latency synchronous offline formatter tailored to each language family (safe to run on every Save).
    public static func formatOfflineSynchronously(
        _ rawCode: String,
        language: CodeLanguage,
        tabWidth: Int
    ) -> String {
        guard !rawCode.isEmpty else { return rawCode }
        let normalized = rawCode.replacingOccurrences(of: "\r\n", with: "\n")

        switch language {
        case .plainText, .diff, .regex:
            return normalized

        case .makefile:
            // Makefiles REQUIRE literal tabs (\t) for recipe lines — only trim trailing spaces!
            return normalized.components(separatedBy: "\n")
                .map { $0.replacingOccurrences(of: #"[ ]+$"#, with: "", options: .regularExpression) }
                .joined(separator: "\n")

        case .json:
            return formatJSON(normalized, tabWidth: tabWidth)

        case .html, .xml, .vue, .svelte, .astro:
            return formatMarkup(normalized, tabWidth: tabWidth)

        case .sql:
            return formatSQL(normalized, tabWidth: tabWidth)

        case .python, .nim:
            return formatSignificantIndentation(normalized, spacesPerTab: 4)

        case .yaml, .elm, .haskell:
            return formatSignificantIndentation(normalized, spacesPerTab: max(2, min(tabWidth, 4)))

        case .markdown, .latex, .ini, .toml, .dockerfile:
            return trimTrailingAndCollapseBlankLines(normalized, maxBlankLines: 2)

        case .go:
            return formatBraceLanguage(normalized, indentUnit: "\t", language: .go)

        case .ruby, .crystal, .lua, .elixir, .erlang, .shell, .fish, .powershell, .pascal, .cmake:
            return formatKeywordBlockLanguage(
                normalized,
                indentUnit: String(repeating: " ", count: max(tabWidth, 2)),
                language: language
            )

        default:
            // C, C++, Obj-C, Rust, Zig, D, Swift, Dart, Java, Kotlin, Scala, Groovy, C#,
            // JS, TS, TSX, PHP, CSS, SCSS, GraphQL, Protobuf, HCL, Bicep, Nix, Solidity, R, Julia, Perl, OCaml, Lisp
            let unit = String(repeating: " ", count: max(tabWidth, 2))
            return formatBraceLanguage(normalized, indentUnit: unit, language: language)
        }
    }

    // MARK: - 1. JSON / JSONC Formatter
    private static func formatJSON(_ code: String, tabWidth: Int) -> String {
        let indentWidth = max(tabWidth, 2)
        if let data = code.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           JSONSerialization.isValidJSONObject(obj),
           let prettyData = try? JSONSerialization.data(
               withJSONObject: obj,
               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
           ),
           let pretty = String(data: prettyData, encoding: .utf8) {
            let lines = pretty.components(separatedBy: "\n")
            let baseUnit = lines.compactMap { line -> Int? in
                let trimmed = line.drop(while: { $0 == " " })
                guard !trimmed.isEmpty else { return nil }
                let spaces = line.count - trimmed.count
                return spaces > 0 ? spaces : nil
            }.min() ?? 2

            if baseUnit != indentWidth && baseUnit > 0 {
                let reindented = lines.map { line -> String in
                    let body = line.drop(while: { $0 == " " })
                    let leadingSpaces = line.count - body.count
                    guard leadingSpaces > 0 else { return line }
                    let level = max(1, Int(round(Double(leadingSpaces) / Double(baseUnit))))
                    return String(repeating: " ", count: level * indentWidth) + body
                }.joined(separator: "\n")
                return reindented + "\n"
            }
            return pretty + "\n"
        }
        // Fallback for scalar JSON literals or JSONC / JSON5 with comments
        return formatBraceLanguage(code, indentUnit: String(repeating: " ", count: indentWidth), language: .json5)
    }

    // MARK: - 2. HTML / XML / Vue / Svelte / Astro Hierarchical Tag Formatter
    private static func formatMarkup(_ code: String, tabWidth: Int) -> String {
        let unit = String(repeating: " ", count: max(tabWidth, 2))
        let voidTags: Set<String> = [
            "area", "base", "br", "col", "embed", "hr", "img", "input",
            "link", "meta", "param", "source", "track", "wbr", "!doctype"
        ]
        var depth = 0
        var inScriptOrStyle = false
        var inHTMLComment = false
        var pendingEmbeddedOpenTag: String? = nil
        var inPendingOpenTag = false
        var pendingAttrQuote: Character? = nil
        var embeddedLines: [String] = []
        var embeddedIsCSS = false
        var rawBlockTag: String? = nil
        var out: [String] = []
        let tagRx = try? NSRegularExpression(pattern: #"<\s*(/?)\s*([a-zA-Z0-9!-]+)([^>]*?)(/?)>"#)

        func stripCommentsAndQuotedAttrs(
            from line: String,
            inComment: inout Bool,
            inTag: inout Bool,
            attrQuote: inout Character?
        ) -> String {
            let chars = Array(line)
            var result = ""
            result.reserveCapacity(chars.count)
            var i = 0
            while i < chars.count {
                if inComment {
                    if i + 2 < chars.count && chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">" {
                        inComment = false
                        i += 3
                    } else {
                        i += 1
                    }
                    continue
                }
                if !inTag {
                    if i + 3 < chars.count
                        && chars[i] == "<" && chars[i + 1] == "!" && chars[i + 2] == "-" && chars[i + 3] == "-" {
                        inComment = true
                        i += 4
                        continue
                    }
                    if chars[i] == "<", i + 1 < chars.count {
                        let next = chars[i + 1]
                        if next.isLetter || next == "/" || next == "!" || next == "?" {
                            inTag = true
                        }
                    }
                    result.append(chars[i])
                    i += 1
                    continue
                }
                let ch = chars[i]
                if let q = attrQuote {
                    if ch == q {
                        attrQuote = nil
                        result.append(ch)
                    }
                    i += 1
                    continue
                }
                if ch == "\"" || ch == "'" {
                    attrQuote = ch
                    result.append(ch)
                    i += 1
                    continue
                }
                if ch == ">" {
                    inTag = false
                    result.append(ch)
                    i += 1
                    continue
                }
                result.append(ch)
                i += 1
            }
            return result
        }

        func isBoundaryChar(_ ch: Character) -> Bool {
            ch == " " || ch == "\t" || ch == "\r" || ch == "\n" || ch == ">" || ch == "/"
        }

        func findClosingTagRange(in line: String, tag: String) -> Range<String.Index>? {
            let needle = "</\(tag)"
            var searchStart = line.startIndex
            while let range = line.range(of: needle, options: [.caseInsensitive], range: searchStart..<line.endIndex) {
                if range.upperBound == line.endIndex || isBoundaryChar(line[range.upperBound]) {
                    return range
                }
                searchStart = range.upperBound
            }
            return nil
        }

        func opensUnclosedTag(_ line: String, tag: String) -> (opened: Bool, hadClosingBracket: Bool) {
            let needle = "<\(tag)"
            var searchStart = line.startIndex
            while let openRange = line.range(of: needle, options: [.caseInsensitive], range: searchStart..<line.endIndex) {
                let afterName = openRange.upperBound
                guard afterName == line.endIndex || isBoundaryChar(line[afterName]) else {
                    searchStart = afterName
                    continue
                }
                var scan = afterName
                var quote: Character? = nil
                var closeBracket: String.Index? = nil
                while scan < line.endIndex {
                    let ch = line[scan]
                    if let q = quote {
                        if ch == q { quote = nil }
                    } else if ch == "\"" || ch == "'" {
                        quote = ch
                    } else if ch == ">" {
                        closeBracket = scan
                        break
                    }
                    scan = line.index(after: scan)
                }
                let isSelfClosing: Bool
                if let gt = closeBracket {
                    let insideTag = line[afterName..<gt].trimmingCharacters(in: .whitespaces)
                    isSelfClosing = insideTag.hasSuffix("/")
                } else {
                    isSelfClosing = false
                }
                if isSelfClosing {
                    searchStart = closeBracket.map { line.index(after: $0) } ?? line.endIndex
                    continue
                }
                let tailStart = closeBracket.map { line.index(after: $0) } ?? line.endIndex
                let tail = String(line[tailStart...])
                if findClosingTagRange(in: tail, tag: tag) == nil {
                    return (true, closeBracket != nil)
                }
                searchStart = tailStart
            }
            return (false, false)
        }

        func tagBalanceDelta(in text: String, skipFirstClosingTag: Bool) -> Int {
            guard let rx = tagRx else { return 0 }
            let ns = text as NSString
            let matches = rx.matches(in: text, range: NSRange(location: 0, length: ns.length))
            var lineDelta = 0
            for (mIdx, m) in matches.enumerated() {
                let isClose = ns.substring(with: m.range(at: 1)) == "/"
                let tagName = ns.substring(with: m.range(at: 2)).lowercased()
                let selfClose = ns.substring(with: m.range(at: 4)) == "/"
                if tagName.hasPrefix("!") || tagName.hasPrefix("?") || voidTags.contains(tagName) || selfClose {
                    continue
                }
                if isClose {
                    if !(mIdx == 0 && skipFirstClosingTag) {
                        lineDelta -= 1
                    }
                } else {
                    lineDelta += 1
                }
            }
            return lineDelta
        }

        func flushEmbeddedScriptOrStyle() {
            guard !embeddedLines.isEmpty else { return }
            let joined = embeddedLines.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let subFormatted = formatBraceLanguage(
                    joined,
                    indentUnit: unit,
                    language: embeddedIsCSS ? .css : .javascript
                )
                let basePrefix = String(repeating: unit, count: depth)
                for subLine in subFormatted.trimmingCharacters(in: .newlines).components(separatedBy: "\n") {
                    let cleanSub = subLine.trimmingCharacters(in: .newlines)
                    out.append(cleanSub.isEmpty ? "" : basePrefix + cleanSub)
                }
            }
            embeddedLines.removeAll()
        }

        for rawLine in code.components(separatedBy: "\n") {
            if let activeRawTag = rawBlockTag {
                out.append(rawLine)
                if let closeRange = findClosingTagRange(in: rawLine, tag: activeRawTag) {
                    rawBlockTag = nil
                    depth = max(0, depth - 1)
                    let tail = String(rawLine[closeRange.lowerBound...])
                    var tailInTag = false
                    var tailAttrQuote: Character? = nil
                    let cleanedTail = stripCommentsAndQuotedAttrs(
                        from: tail,
                        inComment: &inHTMLComment,
                        inTag: &tailInTag,
                        attrQuote: &tailAttrQuote
                    )
                    depth = max(0, depth + tagBalanceDelta(in: cleanedTail, skipFirstClosingTag: true))
                }
                continue
            }

            if let pendingTag = pendingEmbeddedOpenTag {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    if out.last != "" {
                        out.append("")
                    }
                    continue
                }
                out.append(String(repeating: unit, count: depth) + trimmed)
                let cleaned = stripCommentsAndQuotedAttrs(
                    from: trimmed,
                    inComment: &inHTMLComment,
                    inTag: &inPendingOpenTag,
                    attrQuote: &pendingAttrQuote
                )
                if !inPendingOpenTag {
                    pendingEmbeddedOpenTag = nil
                    pendingAttrQuote = nil
                    if let gtIdx = cleaned.firstIndex(of: ">") {
                        let beforeGT = cleaned[..<gtIdx].trimmingCharacters(in: .whitespaces)
                        if beforeGT.hasSuffix("/") {
                            depth = max(0, depth - 1)
                        } else {
                            let tail = String(cleaned[cleaned.index(after: gtIdx)...])
                            if let closeRange = findClosingTagRange(in: tail, tag: pendingTag) {
                                depth = max(0, depth - 1)
                                let afterClose = String(tail[closeRange.lowerBound...])
                                depth = max(0, depth + tagBalanceDelta(in: afterClose, skipFirstClosingTag: true))
                            } else {
                                embeddedIsCSS = (pendingTag == "style")
                                inScriptOrStyle = true
                            }
                        }
                    } else {
                        embeddedIsCSS = (pendingTag == "style")
                        inScriptOrStyle = true
                    }
                }
                continue
            }

            if inScriptOrStyle {
                let closeTagName = embeddedIsCSS ? "style" : "script"
                if let closeRange = findClosingTagRange(in: rawLine, tag: closeTagName) {
                    let beforeClose = String(rawLine[..<closeRange.lowerBound])
                    let closeAndAfter = String(rawLine[closeRange.lowerBound...]).trimmingCharacters(in: .whitespaces)
                    if !beforeClose.trimmingCharacters(in: .whitespaces).isEmpty {
                        embeddedLines.append(beforeClose)
                    }
                    flushEmbeddedScriptOrStyle()
                    inScriptOrStyle = false
                    depth = max(0, depth - 1)
                    out.append(String(repeating: unit, count: depth) + closeAndAfter)
                    var closeInTag = false
                    var closeAttrQuote: Character? = nil
                    let cleanedCloseAndAfter = stripCommentsAndQuotedAttrs(
                        from: closeAndAfter,
                        inComment: &inHTMLComment,
                        inTag: &closeInTag,
                        attrQuote: &closeAttrQuote
                    )
                    depth = max(0, depth + tagBalanceDelta(in: cleanedCloseAndAfter, skipFirstClosingTag: true))
                } else {
                    embeddedLines.append(rawLine)
                }
                continue
            }

            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if out.last != "" {
                    out.append("")
                }
                continue
            }

            var lineInTag = false
            var lineAttrQuote: Character? = nil
            let cleaned = stripCommentsAndQuotedAttrs(
                from: trimmed,
                inComment: &inHTMLComment,
                inTag: &lineInTag,
                attrQuote: &lineAttrQuote
            )
            let cleanedTrimmed = cleaned.trimmingCharacters(in: .whitespaces)
            let startsWithCloseTag = cleanedTrimmed.lowercased().hasPrefix("</")
            if startsWithCloseTag {
                depth = max(0, depth - 1)
            }

            out.append(String(repeating: unit, count: depth) + trimmed)
            depth = max(0, depth + tagBalanceDelta(in: cleaned, skipFirstClosingTag: startsWithCloseTag))

            let preOpen = opensUnclosedTag(cleaned, tag: "pre")
            if preOpen.opened {
                rawBlockTag = "pre"
                if !preOpen.hadClosingBracket { depth += 1 }
                continue
            }
            let textareaOpen = opensUnclosedTag(cleaned, tag: "textarea")
            if textareaOpen.opened {
                rawBlockTag = "textarea"
                if !textareaOpen.hadClosingBracket { depth += 1 }
                continue
            }
            let scriptOpen = opensUnclosedTag(cleaned, tag: "script")
            if scriptOpen.opened {
                embeddedIsCSS = false
                if scriptOpen.hadClosingBracket {
                    inScriptOrStyle = true
                } else {
                    pendingEmbeddedOpenTag = "script"
                    inPendingOpenTag = true
                    pendingAttrQuote = lineAttrQuote
                    depth += 1
                }
                continue
            }
            let styleOpen = opensUnclosedTag(cleaned, tag: "style")
            if styleOpen.opened {
                embeddedIsCSS = true
                if styleOpen.hadClosingBracket {
                    inScriptOrStyle = true
                } else {
                    pendingEmbeddedOpenTag = "style"
                    inPendingOpenTag = true
                    pendingAttrQuote = lineAttrQuote
                    depth += 1
                }
                continue
            }
        }
        if inScriptOrStyle {
            flushEmbeddedScriptOrStyle()
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    // MARK: - 3. SQL Smart Keyword & Clause Formatter
    private static func formatSQL(_ code: String, tabWidth: Int) -> String {
        let singleKeywords: Set<String> = [
            "SELECT", "FROM", "WHERE", "VALUES", "UPDATE", "SET",
            "JOIN", "ON", "HAVING", "LIMIT", "OFFSET", "UNION", "DISTINCT",
            "AND", "OR", "NOT", "NULL", "AS", "COUNT", "SUM", "AVG", "MIN", "MAX",
            "INTO", "INSERT", "DELETE", "CREATE", "ALTER", "DROP", "TABLE",
            "PRIMARY", "FOREIGN", "KEY", "LEFT", "RIGHT", "INNER", "OUTER", "GROUP", "ORDER", "BY"
        ]
        let chars = Array(code)
        var out = ""
        out.reserveCapacity(chars.count)
        var i = 0
        var quoteChar: Character? = nil
        var inLineComment = false
        var inBlockComment = false

        func isIdentChar(_ ch: Character) -> Bool {
            ch.isLetter || ch.isNumber || ch == "_"
        }

        while i < chars.count {
            let c = chars[i]
            if inLineComment {
                out.append(c)
                if c == "\n" { inLineComment = false }
                i += 1
                continue
            }
            if inBlockComment {
                out.append(c)
                if c == "*" && i + 1 < chars.count && chars[i + 1] == "/" {
                    out.append("/")
                    inBlockComment = false
                    i += 2
                    continue
                }
                i += 1
                continue
            }
            if let q = quoteChar {
                out.append(c)
                if c == q {
                    if i + 1 < chars.count && chars[i + 1] == q {
                        out.append(q)
                        i += 2
                        continue
                    }
                    quoteChar = nil
                }
                i += 1
                continue
            }

            if c == "-" && i + 1 < chars.count && chars[i + 1] == "-" {
                out.append("--")
                inLineComment = true
                i += 2
                continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                out.append("/*")
                inBlockComment = true
                i += 2
                continue
            }
            if c == "'" || c == "\"" || c == "`" {
                out.append(c)
                quoteChar = c
                i += 1
                continue
            }
            if isIdentChar(c) {
                var end = i + 1
                while end < chars.count && isIdentChar(chars[end]) {
                    end += 1
                }
                let word = String(chars[i..<end])
                let upper = word.uppercased()
                if singleKeywords.contains(upper) {
                    out.append(upper)
                } else {
                    out.append(word)
                }
                i = end
                continue
            }
            out.append(c)
            i += 1
        }

        // Normalize leading tabs / trailing spaces outside quoted SQL literals without
        // passing SQL through the C-style brace formatter (preserving multi-line '...' and '--' comments).
        let tabReplacement = String(repeating: " ", count: max(tabWidth, 2))
        var formattedLines: [String] = []
        var blankRun = 0
        var activeQuote: Character? = nil
        var activeBlockComment = false

        for rawLine in out.components(separatedBy: "\n") {
            let startedInString = (activeQuote != nil)
            let lineChars = Array(rawLine)
            var idx = 0
            while idx < lineChars.count {
                let ch = lineChars[idx]
                if activeBlockComment {
                    if ch == "*" && idx + 1 < lineChars.count && lineChars[idx + 1] == "/" {
                        activeBlockComment = false
                        idx += 2
                        continue
                    }
                    idx += 1
                    continue
                }
                if let q = activeQuote {
                    if ch == q {
                        if idx + 1 < lineChars.count && lineChars[idx + 1] == q {
                            idx += 2
                            continue
                        }
                        activeQuote = nil
                    }
                    idx += 1
                    continue
                }
                if ch == "-" && idx + 1 < lineChars.count && lineChars[idx + 1] == "-" {
                    break
                }
                if ch == "/" && idx + 1 < lineChars.count && lineChars[idx + 1] == "*" {
                    activeBlockComment = true
                    idx += 2
                    continue
                }
                if ch == "'" || ch == "\"" || ch == "`" {
                    activeQuote = ch
                }
                idx += 1
            }
            let endedInString = (activeQuote != nil)

            if startedInString || endedInString {
                blankRun = 0
                formattedLines.append(rawLine)
                continue
            }

            let trimmedRight = rawLine.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
            if trimmedRight.isEmpty {
                blankRun += 1
                if blankRun <= 1 {
                    formattedLines.append("")
                }
                continue
            }
            blankRun = 0

            var leadingEnd = trimmedRight.startIndex
            while leadingEnd < trimmedRight.endIndex && (trimmedRight[leadingEnd] == " " || trimmedRight[leadingEnd] == "\t") {
                leadingEnd = trimmedRight.index(after: leadingEnd)
            }
            let leading = String(trimmedRight[..<leadingEnd]).replacingOccurrences(of: "\t", with: tabReplacement)
            let body = String(trimmedRight[leadingEnd...])
            formattedLines.append(leading + body)
        }

        return formattedLines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    // MARK: - 4. Significant Indentation Normalizer (Python / YAML / Nim / Elm / Haskell)
    private static func formatSignificantIndentation(_ code: String, spacesPerTab: Int) -> String {
        let tabReplacement = String(repeating: " ", count: spacesPerTab)
        var out: [String] = []
        var blankRun = 0

        for rawLine in code.components(separatedBy: "\n") {
            let trimmedRight = rawLine.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
            if trimmedRight.isEmpty {
                blankRun += 1
                if blankRun <= 2 {
                    out.append("")
                }
                continue
            }
            blankRun = 0
            // Replace only leading tabs with spaces so string literals inside the line remain untouched!
            var leadingEnd = trimmedRight.startIndex
            while leadingEnd < trimmedRight.endIndex && (trimmedRight[leadingEnd] == " " || trimmedRight[leadingEnd] == "\t") {
                leadingEnd = trimmedRight.index(after: leadingEnd)
            }
            let leading = String(trimmedRight[..<leadingEnd]).replacingOccurrences(of: "\t", with: tabReplacement)
            let body = String(trimmedRight[leadingEnd...])
            out.append(leading + body)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    // MARK: - 5. String/Comment-Aware Brace Language Pretty-Printer (C/C++/Rust/Go/Java/TS/Swift/CSS/C#/Dart/PHP...)
    private static func formatBraceLanguage(_ code: String, indentUnit: String, language: CodeLanguage) -> String {
        var depth = 0
        var inBlockComment = false
        var inTripleQuote = false
        var inBacktick = false
        var out: [String] = []
        var blankRun = 0

        for rawLine in code.components(separatedBy: "\n") {
            if inTripleQuote || inBacktick {
                out.append(rawLine)
                let state = scanBraceDelta(
                    in: rawLine,
                    language: language,
                    initiallyInBlockComment: false,
                    initiallyInTripleQuote: inTripleQuote,
                    initiallyInBacktick: inBacktick
                )
                inBlockComment = state.inBlockComment
                inTripleQuote = state.inTripleQuote
                inBacktick = state.inBacktick
                depth = max(0, depth + state.opens - state.closes)
                continue
            }

            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                blankRun += 1
                if blankRun <= 1 {
                    out.append("")
                }
                continue
            }
            blankRun = 0

            // Preprocessor directives in C/C++/Obj-C stay at column 0 (or standard indent)
            if !inBlockComment && (language == .c || language == .cpp || language == .objectiveC) && trimmed.hasPrefix("#") {
                out.append(trimmed)
                continue
            }

            if inBlockComment {
                let prefix = String(repeating: indentUnit, count: depth)
                out.append(prefix + (trimmed.hasPrefix("*") ? " " + trimmed : trimmed))
                let state = scanBraceDelta(
                    in: trimmed,
                    language: language,
                    initiallyInBlockComment: true,
                    initiallyInTripleQuote: false,
                    initiallyInBacktick: false
                )
                inBlockComment = state.inBlockComment
                inTripleQuote = state.inTripleQuote
                inBacktick = state.inBacktick
                depth = max(0, depth + state.opens - state.closes)
                continue
            }

            // Count leading closing braces/brackets before code tokens
            var leadingClosers = 0
            for ch in trimmed {
                if ch == "}" || ch == "]" || ch == ")" {
                    leadingClosers += 1
                } else {
                    break
                }
            }

            var lineDepth = max(0, depth - leadingClosers)

            // Outdent C++/Java/TS switch case/default & C++ access specifiers by 1 level
            let isSwitchCaseOrAccess = trimmed.hasPrefix("case ") ||
                trimmed == "default:" ||
                trimmed == "public:" ||
                trimmed == "private:" ||
                trimmed == "protected:"
            if isSwitchCaseOrAccess && lineDepth > 0 {
                lineDepth -= 1
            }

            let spacedLine = normalizeInlineSpacing(trimmed, language: language)
            out.append(String(repeating: indentUnit, count: lineDepth) + spacedLine)

            // Lexically scan line ignoring strings and comments to compute exact net brace change
            let state = scanBraceDelta(
                in: spacedLine,
                language: language,
                initiallyInBlockComment: false,
                initiallyInTripleQuote: false,
                initiallyInBacktick: false
            )
            inBlockComment = state.inBlockComment
            inTripleQuote = state.inTripleQuote
            inBacktick = state.inBacktick
            let adjustedNet = state.opens - state.closes
            depth = max(0, depth + adjustedNet)
        }

        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func normalizeInlineSpacing(_ line: String, language: CodeLanguage) -> String {
        // Avoid altering comments, preprocessor, strings-heavy lines, or regexes
        if line.hasPrefix("//") || line.hasPrefix("/*") || line.hasPrefix("*") || line.hasPrefix("#") || line.hasPrefix("@") {
            return line
        }
        var result = line
        // Normalize control-flow keyword spacing: "if(" -> "if (", "for(" -> "for (", "while(" -> "while ("
        if language != .css && language != .scss {
            for kw in ["if", "for", "while", "switch", "catch"] {
                result = result.replacingOccurrences(
                    of: "^(\(kw))\\(",
                    with: "$1 (",
                    options: .regularExpression
                )
            }
        }
        // Normalize ") {" spacing when line ends with "){"
        result = result.replacingOccurrences(of: #"\)\{$"#, with: ") {", options: .regularExpression)
        return result
    }

    private static func scanBraceDelta(
        in line: String,
        language: CodeLanguage,
        initiallyInBlockComment: Bool = false,
        initiallyInTripleQuote: Bool = false,
        initiallyInBacktick: Bool = false
    ) -> (opens: Int, closes: Int, inBlockComment: Bool, inTripleQuote: Bool, inBacktick: Bool) {
        let chars = Array(line)
        var i = 0
        var opens = 0
        var closes = 0
        var inBlock = initiallyInBlockComment
        var inTriple = initiallyInTripleQuote
        var inBacktick = initiallyInBacktick
        var quote: Character? = nil

        while i < chars.count {
            let c = chars[i]
            if inBlock {
                if c == "*" && i + 1 < chars.count && chars[i + 1] == "/" {
                    inBlock = false
                    i += 2
                    continue
                }
                i += 1
                continue
            }
            if inTriple {
                if c == "\\" {
                    i += 2
                    continue
                }
                if c == "\"" && i + 2 < chars.count && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                    inTriple = false
                    i += 3
                    continue
                }
                i += 1
                continue
            }
            if inBacktick {
                if c == "\\" && language != .go {
                    i += 2
                    continue
                }
                if c == "`" {
                    inBacktick = false
                }
                i += 1
                continue
            }
            if let q = quote {
                if c == "\\" {
                    i += 2
                    continue
                } else if c == q {
                    quote = nil
                }
                i += 1
                continue
            }
            if c == "/" && i + 1 < chars.count {
                if chars[i + 1] == "/" { break }
                if chars[i + 1] == "*" {
                    inBlock = true
                    i += 2
                    continue
                }
            }
            if (language == .shell || language == .hcl || language == .perl || language == .r || language == .julia) && c == "#" {
                break
            }
            if c == "\"" && i + 2 < chars.count && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                inTriple = true
                i += 3
                continue
            }
            if c == "`" {
                inBacktick = true
                i += 1
                continue
            }
            if c == "'" {
                if language == .cpp, i > 0, i + 1 < chars.count,
                   chars[i - 1].isNumber, chars[i + 1].isNumber {
                    i += 1
                    continue
                }
                if language == .rust {
                    // Only skip actual char literals ('a' or '\n'); preserve Rust lifetimes ('a, 'static)
                    if i + 2 < chars.count && chars[i + 2] == "'" && chars[i + 1] != "\\" {
                        i += 3
                        continue
                    } else if i + 1 < chars.count && chars[i + 1] == "\\" {
                        quote = "'"
                        i += 1
                        continue
                    }
                    i += 1
                    continue
                }
                quote = "'"
                i += 1
                continue
            }
            if c == "\"" {
                quote = "\""
                i += 1
                continue
            }
            if c == "{" || c == "[" || c == "(" {
                opens += 1
            } else if c == "}" || c == "]" || c == ")" {
                closes += 1
            }
            i += 1
        }
        return (opens, closes, inBlock, inTriple, inBacktick)
    }

    // MARK: - 6. Keyword-Block Formatter (Ruby / Lua / Elixir / Shell / Fish / Pascal / CMake)
    private static func formatKeywordBlockLanguage(_ code: String, indentUnit: String, language: CodeLanguage) -> String {
        enum HeredocIndentMode {
            case exact
            case tabsOnly
            case anyWhitespace
        }

        var depth = 0
        var out: [String] = []
        var blankRun = 0
        var activeHeredoc: (delimiter: String, indentMode: HeredocIndentMode)? = nil

        let hashCommentLanguages: Set<CodeLanguage> = [.ruby, .crystal, .elixir, .shell, .fish, .powershell, .cmake]
        let heredocLanguages: Set<CodeLanguage> = [.shell, .fish, .ruby, .crystal]

        func stripLineComment(_ line: String) -> String {
            let chars = Array(line)
            var quote: Character? = nil
            var paramExpansionDepth = 0
            var i = 0
            while i < chars.count {
                let c = chars[i]
                if let q = quote {
                    if q != "'" && c == "\\" {
                        i += 2
                        continue
                    }
                    if c == q {
                        quote = nil
                    }
                    i += 1
                    continue
                }
                if c == "\\" {
                    i += 2
                    continue
                }
                if c == "'" || c == "\"" {
                    quote = c
                    i += 1
                    continue
                }
                if language == .shell || language == .fish {
                    if c == "$" && i + 1 < chars.count {
                        if chars[i + 1] == "#" {
                            i += 2
                            continue
                        }
                        if chars[i + 1] == "{" {
                            paramExpansionDepth += 1
                            i += 2
                            continue
                        }
                    }
                    if paramExpansionDepth > 0 && c == "}" {
                        paramExpansionDepth -= 1
                        i += 1
                        continue
                    }
                }
                if hashCommentLanguages.contains(language), c == "#", paramExpansionDepth == 0 {
                    let isShellLike = (language == .shell || language == .fish)
                    let validHashStart = !isShellLike
                        || i == 0
                        || chars[i - 1].isWhitespace
                        || chars[i - 1] == ";"
                        || chars[i - 1] == "("
                        || chars[i - 1] == ")"
                    if validHashStart {
                        return String(chars[0..<i]).trimmingCharacters(in: .whitespaces)
                    }
                }
                if language == .lua, c == "-", i + 1 < chars.count, chars[i + 1] == "-" {
                    return String(chars[0..<i]).trimmingCharacters(in: .whitespaces)
                }
                i += 1
            }
            return line.trimmingCharacters(in: .whitespaces)
        }

        func extractHeredocDelimiter(from codeLine: String) -> (delimiter: String, indentMode: HeredocIndentMode)? {
            guard heredocLanguages.contains(language) else { return nil }
            let chars = Array(codeLine)
            var quote: Character? = nil
            var arithDepth = 0
            var i = 0
            while i < chars.count {
                let c = chars[i]
                if let q = quote {
                    if q != "'" && c == "\\" {
                        i += 2
                        continue
                    }
                    if c == q { quote = nil }
                    i += 1
                    continue
                }
                if c == "\\" {
                    i += 2
                    continue
                }
                if c == "'" || c == "\"" {
                    quote = c
                    i += 1
                    continue
                }
                if c == "(" && i + 1 < chars.count && chars[i + 1] == "(" {
                    arithDepth += 1
                    i += 2
                    continue
                }
                if arithDepth > 0 && c == ")" && i + 1 < chars.count && chars[i + 1] == ")" {
                    arithDepth -= 1
                    i += 2
                    continue
                }
                if arithDepth == 0 && c == "<" && i + 1 < chars.count && chars[i + 1] == "<" {
                    if i + 2 < chars.count && chars[i + 2] == "<" {
                        while i < chars.count && chars[i] == "<" { i += 1 }
                        continue
                    }
                    if (language == .ruby || language == .crystal), i > 0 {
                        let prev = chars[i - 1]
                        if prev.isLetter || prev.isNumber || prev == "_"
                            || prev == ")" || prev == "]" || prev == "}" || prev == "\"" || prev == "'" {
                            i += 2
                            continue
                        }
                    }
                    var j = i + 2
                    var indentMode: HeredocIndentMode = .exact
                    if j < chars.count {
                        if chars[j] == "-" {
                            indentMode = (language == .shell || language == .fish) ? .tabsOnly : .anyWhitespace
                            j += 1
                        } else if (language == .ruby || language == .crystal) && chars[j] == "~" {
                            indentMode = .anyWhitespace
                            j += 1
                        }
                    }
                    if language == .shell || language == .fish {
                        while j < chars.count && (chars[j] == " " || chars[j] == "\t") {
                            j += 1
                        }
                    }
                    guard j < chars.count else { break }
                    if chars[j] == "'" || chars[j] == "\"" {
                        let delimQuote = chars[j]
                        j += 1
                        let start = j
                        while j < chars.count && chars[j] != delimQuote {
                            j += 1
                        }
                        if j < chars.count, j > start {
                            return (String(chars[start..<j]), indentMode)
                        }
                    } else {
                        if chars[j] == "\\" {
                            j += 1
                        }
                        let start = j
                        while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || chars[j] == "-") {
                            j += 1
                        }
                        if j > start {
                            let delim = String(chars[start..<j])
                            if let first = delim.first, first.isLetter || first == "_" {
                                return (delim, indentMode)
                            }
                        }
                    }
                }
                i += 1
            }
            return nil
        }

        for rawLine in code.components(separatedBy: "\n") {
            if let heredoc = activeHeredoc {
                out.append(rawLine)
                let closesHeredoc: Bool
                switch heredoc.indentMode {
                case .exact:
                    closesHeredoc = (rawLine == heredoc.delimiter)
                case .tabsOnly:
                    closesHeredoc = (String(rawLine.drop(while: { $0 == "\t" })) == heredoc.delimiter)
                case .anyWhitespace:
                    closesHeredoc = (rawLine.trimmingCharacters(in: .whitespaces) == heredoc.delimiter)
                }
                if closesHeredoc {
                    activeHeredoc = nil
                }
                continue
            }

            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                blankRun += 1
                if blankRun <= 1 { out.append("") }
                continue
            }
            blankRun = 0

            let codeOnly = stripLineComment(trimmed)
            let firstWord = codeOnly.split(separator: " ").first.map(String.init)?.lowercased() ?? ""

            let isMidBlock = ["else", "elsif", "elseif", "elif", "rescue", "ensure", "when", "catch"].contains(firstWord)
            let isClosing = ["end", "fi", "done", "esac", "endif", "endif()", "endfunction()", "endmacro()", "until"].contains(firstWord) || codeOnly == "}"

            if isClosing {
                depth = max(0, depth - 1)
            }
            let effectiveDepth = isMidBlock ? max(0, depth - 1) : depth
            out.append(String(repeating: indentUnit, count: effectiveDepth) + trimmed)

            if let startedHeredoc = extractHeredocDelimiter(from: codeOnly) {
                activeHeredoc = startedHeredoc
            }

            let opensBlock: Bool
            switch language {
            case .shell, .fish, .powershell:
                opensBlock = codeOnly.hasSuffix("then") || codeOnly.hasSuffix("do") || codeOnly.hasSuffix("{") || firstWord == "function"
            case .lua:
                opensBlock = (["function", "if", "for", "while", "repeat"].contains(firstWord) || codeOnly.contains("function(")) && !codeOnly.hasSuffix("end")
            case .ruby, .crystal, .elixir:
                opensBlock = (["def", "defp", "defmodule", "class", "module", "if", "unless", "case", "begin"].contains(firstWord) || codeOnly.hasSuffix(" do")) && !codeOnly.hasSuffix(" end")
            case .pascal:
                opensBlock = firstWord == "begin" || codeOnly.lowercased().hasSuffix(" begin")
            case .cmake:
                opensBlock = firstWord.hasPrefix("if(") || firstWord.hasPrefix("foreach(") || firstWord.hasPrefix("function(") || firstWord.hasPrefix("macro(")
            default:
                opensBlock = false
            }

            if opensBlock {
                depth += 1
            }
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func trimTrailingAndCollapseBlankLines(_ code: String, maxBlankLines: Int) -> String {
        var out: [String] = []
        var blanks = 0
        for line in code.components(separatedBy: "\n") {
            let r = line.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
            if r.isEmpty {
                blanks += 1
                if blanks <= maxBlankLines { out.append("") }
            } else {
                blanks = 0
                out.append(r)
            }
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    // MARK: - Remote VPS Industry Formatter Command Router
    private static func vpsFormatterCommand(for language: CodeLanguage, code: String) -> String? {
        guard code.utf8.count <= 90_000 else { return nil }
        let b64 = Data(code.utf8).base64EncodedString()
        switch language {
        case .c, .cpp, .objectiveC, .csharp, .java, .protobuf, .solidity:
            return "command -v clang-format >/dev/null 2>&1 && echo '\(b64)' | base64 -d | clang-format 2>/dev/null"
        case .python:
            return "(command -v black >/dev/null 2>&1 && echo '\(b64)' | base64 -d | black -q - 2>/dev/null) || (command -v autopep8 >/dev/null 2>&1 && echo '\(b64)' | base64 -d | autopep8 - 2>/dev/null)"
        case .go:
            return "command -v gofmt >/dev/null 2>&1 && echo '\(b64)' | base64 -d | gofmt 2>/dev/null"
        case .rust:
            return "command -v rustfmt >/dev/null 2>&1 && echo '\(b64)' | base64 -d | rustfmt 2>/dev/null"
        case .zig:
            return "command -v zig >/dev/null 2>&1 && echo '\(b64)' | base64 -d | zig fmt --stdin 2>/dev/null"
        case .dart:
            return "command -v dart >/dev/null 2>&1 && echo '\(b64)' | base64 -d | dart format 2>/dev/null"
        case .swift:
            return "command -v swift-format >/dev/null 2>&1 && echo '\(b64)' | base64 -d | swift-format 2>/dev/null"
        case .shell:
            return "command -v shfmt >/dev/null 2>&1 && echo '\(b64)' | base64 -d | shfmt -i 2 2>/dev/null"
        case .hcl:
            return "command -v terraform >/dev/null 2>&1 && echo '\(b64)' | base64 -d | terraform fmt - 2>/dev/null"
        case .nix:
            return "command -v nixfmt >/dev/null 2>&1 && echo '\(b64)' | base64 -d | nixfmt 2>/dev/null"
        case .html, .css, .scss, .javascript, .typescript, .tsx, .vue, .svelte, .astro, .yaml, .markdown, .graphql:
            return "command -v prettier >/dev/null 2>&1 && echo '\(b64)' | base64 -d | prettier --stdin-filepath index.\(language.defaultExtension) 2>/dev/null"
        default:
            return nil
        }
    }
}
