import Foundation

public enum CodeSnapBackgroundPreset: String, Identifiable, CaseIterable, Equatable, Sendable {
    case hyper
    case oceanic
    case sunset
    case emerald
    case candy
    case crimson
    case midnight
    case transparent

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hyper: return "Hyper"
        case .oceanic: return "Oceanic"
        case .sunset: return "Sunset"
        case .emerald: return "Emerald"
        case .candy: return "Cotton"
        case .crimson: return "Crimson"
        case .midnight: return "Obsidian"
        case .transparent: return "PNG"
        }
    }

    public var gradientHexes: [String] {
        switch self {
        case .hyper: return ["#EC4899", "#8B5CF6", "#3B82F6"]
        case .oceanic: return ["#06B6D4", "#3B82F6", "#1E3A8A"]
        case .sunset: return ["#FB7185", "#F97316", "#FACC15"]
        case .emerald: return ["#10B981", "#06B6D4", "#0F766E"]
        case .candy: return ["#F472B6", "#C084FC", "#60A5FA"]
        case .crimson: return ["#EF4444", "#BE123C", "#4C0519"]
        case .midnight: return ["#334155", "#1E293B", "#0F172A"]
        case .transparent: return []
        }
    }

    public var isTransparent: Bool { self == .transparent }
}

public enum CodeSnapWindowStyle: String, Identifiable, CaseIterable, Equatable, Sendable {
    case macOSColor
    case macOSMono
    case minimal
    case terminalPill

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .macOSColor: return "macOS"
        case .macOSMono: return "Mono"
        case .minimal: return "Clean"
        case .terminalPill: return "Pill"
        }
    }
}

public enum CodeSnapAspectRatio: String, Identifiable, CaseIterable, Equatable, Sendable {
    case auto
    case landscape16x9
    case portrait4x5
    case square1x1

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "Auto"
        case .landscape16x9: return "16:9"
        case .portrait4x5: return "4:5"
        case .square1x1: return "1:1"
        }
    }

    public var ratioValue: Double? {
        switch self {
        case .auto: return nil
        case .landscape16x9: return 16.0 / 9.0
        case .portrait4x5: return 4.0 / 5.0
        case .square1x1: return 1.0
        }
    }
}

public enum CodeSnapTokenKind: Equatable, Sendable {
    case plain
    case comment
    case keyword
    case string
    case number
    case function
    case typeName
    case property
    case operatorToken
    case tag
    case attribute
}

public struct CodeSnapToken: Equatable, Sendable {
    public let kind: CodeSnapTokenKind
    public let text: String

    public init(kind: CodeSnapTokenKind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct CodeSnapExcerpt: Equatable, Sendable {
    public let code: String
    public let lines: [String]
    public let startLineNumber: Int
    public let endLineNumber: Int
    public let totalFileLines: Int
    public let fromSelection: Bool

    public init(
        code: String,
        lines: [String],
        startLineNumber: Int,
        endLineNumber: Int,
        totalFileLines: Int,
        fromSelection: Bool
    ) {
        self.code = code
        self.lines = lines
        self.startLineNumber = startLineNumber
        self.endLineNumber = endLineNumber
        self.totalFileLines = totalFileLines
        self.fromSelection = fromSelection
    }
}

/// Pure-Swift line slicing, auto-dedent, and linear-time multi-language syntax highlighter
/// powering both live SnapCode previews and high-DPI Retina PNG exports.
public enum CodeSnapCore {
    public static func normalizeNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    public static func allLines(of text: String) -> [String] {
        let norm = normalizeNewlines(text)
        if norm.isEmpty { return [""] }
        return norm.components(separatedBy: "\n")
    }

    public static func dedent(_ lines: [String]) -> [String] {
        var minIndent = Int.max
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            var count = 0
            for ch in line {
                if ch == " " { count += 1 }
                else if ch == "\t" { count += 4 }
                else { break }
            }
            if count < minIndent { minIndent = count }
        }
        guard minIndent > 0 && minIndent < Int.max else { return lines }
        return lines.map { line in
            var remaining = minIndent
            var idx = line.startIndex
            while idx < line.endIndex && remaining > 0 {
                let ch = line[idx]
                if ch == " " {
                    remaining -= 1
                    idx = line.index(after: idx)
                } else if ch == "\t" {
                    remaining = max(0, remaining - 4)
                    idx = line.index(after: idx)
                } else {
                    break
                }
            }
            return String(line[idx...])
        }
    }

    public static func extractExcerpt(
        from fullText: String,
        selectedRange: NSRange?,
        autoDedent: Bool = true,
        maxAutoLines: Int = 80
    ) -> CodeSnapExcerpt {
        let fileLines = allLines(of: fullText)
        let total = max(1, fileLines.count)

        if let range = selectedRange, range.length > 0 {
            let ns = fullText as NSString
            let safeLoc = max(0, min(range.location, ns.length))
            let safeLen = max(0, min(range.length, ns.length - safeLoc))
            if safeLen > 0 {
                let prefix = normalizeNewlines(ns.substring(to: safeLoc))
                let startLine = prefix.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                let selectedRaw = normalizeNewlines(ns.substring(with: NSRange(location: safeLoc, length: safeLen)))
                var selectedLines = selectedRaw.components(separatedBy: "\n")
                if selectedLines.count > 1 && selectedLines.last?.isEmpty == true {
                    selectedLines.removeLast()
                }
                let finalLines = autoDedent ? dedent(selectedLines) : selectedLines
                let endLine = min(total, startLine + max(1, finalLines.count) - 1)
                return CodeSnapExcerpt(
                    code: finalLines.joined(separator: "\n"),
                    lines: finalLines,
                    startLineNumber: startLine,
                    endLineNumber: endLine,
                    totalFileLines: total,
                    fromSelection: true
                )
            }
        }

        let endLine = min(total, max(1, maxAutoLines))
        let sliced = Array(fileLines.prefix(endLine))
        let finalLines = autoDedent ? dedent(sliced) : sliced
        return CodeSnapExcerpt(
            code: finalLines.joined(separator: "\n"),
            lines: finalLines,
            startLineNumber: 1,
            endLineNumber: endLine,
            totalFileLines: total,
            fromSelection: false
        )
    }

    public static func extractLines(
        from fullText: String,
        fromLine: Int,
        toLine: Int,
        autoDedent: Bool = true
    ) -> CodeSnapExcerpt {
        let fileLines = allLines(of: fullText)
        let total = max(1, fileLines.count)
        let clampedStart = max(1, min(fromLine, total))
        let clampedEnd = max(clampedStart, min(toLine, total))
        let sliced = Array(fileLines[(clampedStart - 1)...(clampedEnd - 1)])
        let finalLines = autoDedent ? dedent(sliced) : sliced
        return CodeSnapExcerpt(
            code: finalLines.joined(separator: "\n"),
            lines: finalLines,
            startLineNumber: clampedStart,
            endLineNumber: clampedEnd,
            totalFileLines: total,
            fromSelection: false
        )
    }

    public static func tokenize(_ code: String, languageHint: String) -> [[CodeSnapToken]] {
        let lines = allLines(of: code)
        var inBlockComment = false
        let lang = languageHint.lowercased()
        return lines.map { line in
            tokenizeLine(line, languageHint: lang, inBlockComment: &inBlockComment)
        }
    }

    public static func tokenizeLine(
        _ line: String,
        languageHint: String,
        inBlockComment: inout Bool
    ) -> [CodeSnapToken] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let n = chars.count
        var i = 0
        var tokens: [CodeSnapToken] = []
        let keywords = keywordSet(for: languageHint)
        let usesHashComment = hashCommentLanguages.contains(languageHint)
        let usesDashComment = dashCommentLanguages.contains(languageHint)
        let isMarkup = markupLanguages.contains(languageHint)

        func emit(_ kind: CodeSnapTokenKind, _ text: String) {
            guard !text.isEmpty else { return }
            if let last = tokens.last, last.kind == kind {
                tokens[tokens.count - 1] = CodeSnapToken(kind: kind, text: last.text + text)
            } else {
                tokens.append(CodeSnapToken(kind: kind, text: text))
            }
        }

        while i < n {
            if inBlockComment {
                let start = i
                while i < n {
                    if i + 1 < n && chars[i] == "*" && chars[i + 1] == "/" {
                        i += 2
                        inBlockComment = false
                        break
                    }
                    i += 1
                }
                emit(.comment, String(chars[start..<i]))
                continue
            }

            let ch = chars[i]

            // Whitespace
            if ch == " " || ch == "\t" {
                let start = i
                while i < n && (chars[i] == " " || chars[i] == "\t") { i += 1 }
                emit(.plain, String(chars[start..<i]))
                continue
            }

            // Single-line `//` comment
            if ch == "/" && i + 1 < n && chars[i + 1] == "/" {
                emit(.comment, String(chars[i..<n]))
                break
            }

            // Block `/* ... */` comment
            if ch == "/" && i + 1 < n && chars[i + 1] == "*" {
                let start = i
                i += 2
                inBlockComment = true
                while i < n {
                    if i + 1 < n && chars[i] == "*" && chars[i + 1] == "/" {
                        i += 2
                        inBlockComment = false
                        break
                    }
                    i += 1
                }
                emit(.comment, String(chars[start..<i]))
                continue
            }

            // Hash comment (`#`) vs C/Swift preprocessor directive (`#include`, `#if`, `#available`)
            if ch == "#" {
                if usesHashComment {
                    emit(.comment, String(chars[i..<n]))
                    break
                } else {
                    let start = i
                    i += 1
                    while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { i += 1 }
                    emit(.attribute, String(chars[start..<i]))
                    continue
                }
            }

            // Dash comment (`--`) for SQL / Lua / Haskell
            if usesDashComment && ch == "-" && i + 1 < n && chars[i + 1] == "-" {
                emit(.comment, String(chars[i..<n]))
                break
            }

            // Strings ("...", '...', `...`)
            if ch == "\"" || ch == "'" || ch == "`" {
                let quote = ch
                let start = i
                i += 1
                while i < n {
                    if chars[i] == "\\" && i + 1 < n {
                        i += 2
                        continue
                    }
                    if chars[i] == quote {
                        i += 1
                        break
                    }
                    i += 1
                }
                emit(.string, String(chars[start..<i]))
                continue
            }

            // Decorators / Attributes (`@MainActor`, `@app.route`)
            if ch == "@" && i + 1 < n && (chars[i + 1].isLetter || chars[i + 1] == "_") {
                let start = i
                i += 1
                while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { i += 1 }
                emit(.attribute, String(chars[start..<i]))
                continue
            }

            // HTML / XML / JSX tags (`<div`, `</span`)
            if isMarkup && ch == "<" && i + 1 < n {
                let next = chars[i + 1]
                if next == "!" && i + 3 < n && chars[i + 2] == "-" && chars[i + 3] == "-" {
                    let start = i
                    i += 4
                    while i < n {
                        if i + 2 < n && chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">" {
                            i += 3
                            break
                        }
                        i += 1
                    }
                    emit(.comment, String(chars[start..<i]))
                    continue
                }
                if next.isLetter || next == "/" {
                    let start = i
                    i += 1
                    if i < n && chars[i] == "/" { i += 1 }
                    while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "-" || chars[i] == ":" || chars[i] == "_") {
                        i += 1
                    }
                    emit(.tag, String(chars[start..<i]))
                    continue
                }
            }

            // Numbers
            if ch.isNumber || (ch == "." && i + 1 < n && chars[i + 1].isNumber) {
                let start = i
                i += 1
                while i < n {
                    let c = chars[i]
                    if c.isNumber || c == "." || c == "_" || c == "x" || c == "X" || c == "b" || c == "B"
                        || (c >= "a" && c <= "f") || (c >= "A" && c <= "F") {
                        i += 1
                    } else {
                        break
                    }
                }
                emit(.number, String(chars[start..<i]))
                continue
            }

            // Identifiers, keywords, types, functions, properties
            if ch.isLetter || ch == "_" || ch == "$" {
                let start = i
                let precededByDot = (start > 0 && chars[start - 1] == ".")
                i += 1
                while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_" || chars[i] == "$") {
                    i += 1
                }
                let word = String(chars[start..<i])
                var peek = i
                while peek < n && chars[peek] == " " { peek += 1 }
                let followedByCall = (peek < n && chars[peek] == "(")

                if keywords.contains(word) {
                    emit(.keyword, word)
                } else if followedByCall {
                    emit(.function, word)
                } else if let first = word.first, first.isUppercase, word.count > 1 {
                    emit(.typeName, word)
                } else if precededByDot {
                    emit(.property, word)
                } else {
                    emit(.plain, word)
                }
                continue
            }

            // Operators & punctuation
            if operatorChars.contains(ch) {
                emit(.operatorToken, String(ch))
                i += 1
                continue
            }

            emit(.plain, String(ch))
            i += 1
        }

        return tokens
    }

    private static let operatorChars: Set<Character> = Set("+-*/%=!<>&|^~?:")

    private static let hashCommentLanguages: Set<String> = [
        "python", "py", "shell", "shell (bash/zsh)", "bash", "sh", "zsh", "fish", "fish shell",
        "powershell", "ruby", "perl", "yaml", "yml", "toml", "ini / env", "ini", "makefile",
        "dockerfile", "cmake", "r", "julia", "elixir", "crystal", "nim", "nix",
        "terraform / hcl", "graphql"
    ]

    private static let dashCommentLanguages: Set<String> = [
        "sql", "lua", "haskell", "elm"
    ]

    private static let markupLanguages: Set<String> = [
        "html", "xml", "jsx", "tsx", "typescript react (tsx)", "vue", "svelte", "astro", "svg"
    ]

    private static let commonKeywords: Set<String> = [
        "if", "else", "for", "while", "do", "switch", "case", "default", "break", "continue",
        "return", "try", "catch", "throw", "throws", "finally", "import", "export", "from",
        "as", "in", "is", "true", "false", "null", "nil", "none", "None", "True", "False",
        "class", "struct", "enum", "interface", "protocol", "extension", "trait", "impl",
        "func", "function", "def", "fn", "async", "await", "yield", "let", "var", "const",
        "val", "mut", "static", "public", "private", "internal", "protected", "fileprivate",
        "open", "final", "override", "guard", "defer", "where", "init", "deinit", "self",
        "Self", "this", "super", "new", "delete", "typeof", "instanceof", "void", "using",
        "namespace", "package", "module", "type", "typealias", "associatedtype", "some",
        "any", "try?", "try!", "not", "and", "or", "with", "lambda", "pass", "raise",
        "elif", "except", "global", "nonlocal", "assert", "match", "pub", "use", "mod",
        "crate", "ref", "move", "unsafe", "extern", "go", "chan", "select", "range",
        "int", "float", "double", "char", "bool", "long", "short", "unsigned", "signed",
        "auto", "constexpr", "template", "typename", "virtual", "explicit", "nullptr",
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE",
        "CREATE", "TABLE", "JOIN", "LEFT", "RIGHT", "INNER", "ON", "GROUP", "ORDER", "BY", "LIMIT"
    ]

    private static func keywordSet(for languageHint: String) -> Set<String> {
        if languageHint == "plain text" || languageHint == "plaintext" || languageHint == "text" {
            return []
        }
        if languageHint == "json" || languageHint == "json5" {
            return ["true", "false", "null"]
        }
        return commonKeywords
    }
}
