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

public struct CodeSnapLineHighlightRule: Equatable, Hashable, Sendable {
    public let startLine: Int
    public let endLine: Int

    public init(startLine: Int, endLine: Int) {
        let lo = min(startLine, endLine)
        let hi = max(startLine, endLine)
        self.startLine = lo
        self.endLine = hi
    }

    public var range: ClosedRange<Int> {
        startLine...endLine
    }
}

public enum CodeSnapDiffLineKind: Equatable, Hashable, Sendable {
    case none
    case added
    case removed
}

public struct CodeSnapLayoutSpec: Equatable, Sendable {
    public let cardWidth: Double
    public let cardHeight: Double
    public let padding: Double
    public let watermarkHeight: Double
    public let watermarkGap: Double
    public let aspectRatio: CodeSnapAspectRatio
    public let maxCanvasWidth: Double
    public let maxCanvasHeight: Double

    public init(
        cardWidth: Double,
        cardHeight: Double,
        padding: Double,
        watermarkHeight: Double,
        watermarkGap: Double = 8.0,
        aspectRatio: CodeSnapAspectRatio,
        maxCanvasWidth: Double = 1600.0,
        maxCanvasHeight: Double = 2600.0
    ) {
        self.cardWidth = cardWidth
        self.cardHeight = cardHeight
        self.padding = padding
        self.watermarkHeight = watermarkHeight
        self.watermarkGap = watermarkGap
        self.aspectRatio = aspectRatio
        self.maxCanvasWidth = maxCanvasWidth
        self.maxCanvasHeight = maxCanvasHeight
    }
}

public struct CodeSnapLayoutMetrics: Equatable, Sendable {
    /// Final scaled canvas width in points (<= maxCanvasWidth).
    public let canvasWidth: Double
    /// Final scaled canvas height in points (<= maxCanvasHeight).
    public let canvasHeight: Double
    /// Unscaled logical canvas width before applying `scaleFactor`.
    public let logicalCanvasWidth: Double
    /// Unscaled logical canvas height before applying `scaleFactor`.
    public let logicalCanvasHeight: Double
    /// Proportional scale factor applied to logical space (0 < scaleFactor <= 1.0).
    public let scaleFactor: Double
    /// Card origin X in logical (unscaled) canvas coordinates.
    public let cardOriginX: Double
    /// Card origin Y in logical (unscaled) canvas coordinates.
    public let cardOriginY: Double
    /// Watermark origin Y in logical (unscaled) canvas coordinates.
    public let watermarkY: Double

    public init(
        canvasWidth: Double,
        canvasHeight: Double,
        logicalCanvasWidth: Double,
        logicalCanvasHeight: Double,
        scaleFactor: Double,
        cardOriginX: Double,
        cardOriginY: Double,
        watermarkY: Double
    ) {
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        self.logicalCanvasWidth = logicalCanvasWidth
        self.logicalCanvasHeight = logicalCanvasHeight
        self.scaleFactor = scaleFactor
        self.cardOriginX = cardOriginX
        self.cardOriginY = cardOriginY
        self.watermarkY = watermarkY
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
            let count = indentWidth(of: line)
            if count < minIndent { minIndent = count }
        }
        guard minIndent > 0 && minIndent < Int.max else { return lines }
        return lines.map { line in
            var remaining = minIndent
            var residualSpaces = 0
            var idx = line.startIndex
            while idx < line.endIndex && remaining > 0 {
                let ch = line[idx]
                if ch == " " {
                    remaining -= 1
                    idx = line.index(after: idx)
                } else if ch == "\t" {
                    if remaining >= 4 {
                        remaining -= 4
                    } else {
                        residualSpaces = 4 - remaining
                        remaining = 0
                    }
                    idx = line.index(after: idx)
                } else {
                    break
                }
            }
            if residualSpaces > 0 {
                return String(repeating: " ", count: residualSpaces) + String(line[idx...])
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

                // Recover line-0 leading indentation when selection starts mid-line
                let currentLinePrefix: String
                if let lastNL = prefix.lastIndex(of: "\n") {
                    currentLinePrefix = String(prefix[prefix.index(after: lastNL)...])
                } else {
                    currentLinePrefix = prefix
                }
                let leadingWSOfStartLine = String(currentLinePrefix.prefix { $0 == " " || $0 == "\t" })
                let startedAfterWhitespaceOnly = !currentLinePrefix.isEmpty
                    && currentLinePrefix.count == leadingWSOfStartLine.count

                let finalLines: [String]
                if !selectedLines.isEmpty && !selectedLines[0].isEmpty && !leadingWSOfStartLine.isEmpty {
                    if autoDedent {
                        var aligned = selectedLines
                        aligned[0] = leadingWSOfStartLine + aligned[0]
                        finalLines = dedent(aligned)
                    } else if startedAfterWhitespaceOnly && selectedLines.count > 1 {
                        var aligned = selectedLines
                        aligned[0] = leadingWSOfStartLine + aligned[0]
                        finalLines = aligned
                    } else {
                        finalLines = selectedLines
                    }
                } else {
                    finalLines = autoDedent ? dedent(selectedLines) : selectedLines
                }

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

    public static func parseHighlightRules(_ expr: String) -> [CodeSnapLineHighlightRule] {
        let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rawParts = trimmed.split(whereSeparator: { $0 == "," || $0 == ";" })
        var rules: [CodeSnapLineHighlightRule] = []
        for rawPart in rawParts {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }
            let normalized = part
                .replacingOccurrences(of: "–", with: "-")
                .replacingOccurrences(of: "—", with: "-")
                .replacingOccurrences(of: "...", with: "-")
                .replacingOccurrences(of: "..", with: "-")
            if normalized.contains("-") {
                let bounds = normalized.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                guard bounds.count == 2 else { continue }
                guard let lhs = parsePositiveLineToken(String(bounds[0])),
                      let rhs = parsePositiveLineToken(String(bounds[1])) else {
                    continue
                }
                rules.append(CodeSnapLineHighlightRule(startLine: lhs, endLine: rhs))
            } else if let single = parsePositiveLineToken(normalized) {
                rules.append(CodeSnapLineHighlightRule(startLine: single, endLine: single))
            }
        }
        return rules
    }

    public static func parseHighlightLines(_ expr: String, validRange: ClosedRange<Int>) -> Set<Int> {
        let rules = parseHighlightRules(expr)
        guard !rules.isEmpty else { return [] }
        var result = Set<Int>()
        for rule in rules {
            let lo = max(validRange.lowerBound, rule.startLine)
            let hi = min(validRange.upperBound, rule.endLine)
            guard lo <= hi else { continue }
            for lineNumber in lo...hi {
                result.insert(lineNumber)
            }
        }
        return result
    }

    public static func detectDiffLineKind(_ line: String) -> CodeSnapDiffLineKind {
        guard !line.isEmpty else { return .none }
        if line.hasPrefix("+++") || line.hasPrefix("---") {
            return .none
        }
        if line.hasPrefix("++") || line.hasPrefix("--") || line.hasPrefix("->") {
            return .none
        }
        if line.hasPrefix("+") {
            return .added
        }
        if line.hasPrefix("-") {
            return .removed
        }
        return .none
    }

    public static func extractFunctionBlock(
        from fullText: String,
        aroundLine: Int,
        maxLines: Int = 80
    ) -> ClosedRange<Int> {
        let lines = allLines(of: fullText)
        let total = max(1, lines.count)
        let clampedMax = max(1, maxLines)
        let targetIdx = max(0, min(aroundLine - 1, total - 1))

        // Strategy A: Brace-delimited enclosing declaration (Swift, C/C++, JS/TS, Rust, Go, Java, C#, Dart, Kotlin, CSS)
        var idx = targetIdx
        while idx >= 0 {
            if isBraceDeclarationStart(lines[idx]) {
                if let blockEnd = findClosingBraceEnd(in: lines, startingAt: idx, maxSearchLines: max(clampedMax * 4, 400)) {
                    if idx <= targetIdx && targetIdx <= blockEnd {
                        let startWithAttrs = includeLeadingAttributes(in: lines, before: idx)
                        return clampLineRange(startIdx: startWithAttrs, endIdx: blockEnd, aroundIdx: targetIdx, maxLines: clampedMax)
                    }
                }
            }
            idx -= 1
        }

        // Strategy B: Indentation / keyword-delimited block (Python `def`/`class`, Ruby/Elixir `def`/`class`/`module ... end`)
        idx = targetIdx
        while idx >= 0 {
            if isIndentDeclarationStart(lines[idx]) {
                let blockEnd = findIndentBlockEnd(in: lines, startingAt: idx)
                if idx <= targetIdx && targetIdx <= blockEnd {
                    let startWithAttrs = includeLeadingAttributes(in: lines, before: idx)
                    return clampLineRange(startIdx: startWithAttrs, endIdx: blockEnd, aroundIdx: targetIdx, maxLines: clampedMax)
                }
            }
            idx -= 1
        }

        // Strategy C: Fallback clean window around `aroundLine`
        if total <= clampedMax {
            return 1...total
        }
        let fallbackStart = max(0, min(targetIdx - min(5, clampedMax / 4), total - clampedMax))
        let fallbackEnd = min(total - 1, fallbackStart + clampedMax - 1)
        return (fallbackStart + 1)...(fallbackEnd + 1)
    }

    public static func computeCanvasMetrics(_ spec: CodeSnapLayoutSpec) -> CodeSnapLayoutMetrics {
        let cardW = max(1.0, spec.cardWidth)
        let cardH = max(1.0, spec.cardHeight)
        let pad = max(0.0, spec.padding)
        let wmH = max(0.0, spec.watermarkHeight)
        let wmGap = wmH > 0.0 ? max(0.0, spec.watermarkGap) : 0.0
        let wmExtra = wmH > 0.0 ? (wmGap + wmH) : 0.0
        let maxW = max(1.0, spec.maxCanvasWidth)
        let maxH = max(1.0, spec.maxCanvasHeight)

        let contentBlockHeight = cardH + wmExtra
        var logicalW = (cardW + pad * 2.0).rounded(.up)
        var logicalH = (contentBlockHeight + pad * 2.0).rounded(.up)

        if let targetRatio = spec.aspectRatio.ratioValue, targetRatio > 0.0 {
            let currentRatio = logicalW / max(1.0, logicalH)
            if currentRatio < targetRatio {
                logicalW = (logicalH * targetRatio).rounded(.up)
            } else if currentRatio > targetRatio {
                logicalH = (logicalW / targetRatio).rounded(.up)
            }
        }

        let rawScale = min(1.0, min(maxW / logicalW, maxH / logicalH))
        let canvasWidth: Double
        let canvasHeight: Double
        let scaleFactor: Double

        if rawScale < 1.0 {
            if let targetRatio = spec.aspectRatio.ratioValue, targetRatio > 0.0 {
                // Preserve exact aspect ratio inside maxW x maxH
                if (maxW / maxH) >= targetRatio {
                    canvasHeight = maxH
                    canvasWidth = max(1.0, min(maxW, (maxH * targetRatio).rounded()))
                } else {
                    canvasWidth = maxW
                    canvasHeight = max(1.0, min(maxH, (maxW / targetRatio).rounded()))
                }
                scaleFactor = min(1.0, min(canvasWidth / logicalW, canvasHeight / logicalH))
            } else {
                canvasWidth = max(1.0, min(maxW, (logicalW * rawScale).rounded(.up)))
                canvasHeight = max(1.0, min(maxH, (logicalH * rawScale).rounded(.up)))
                scaleFactor = min(1.0, min(canvasWidth / logicalW, canvasHeight / logicalH))
            }
        } else {
            canvasWidth = logicalW
            canvasHeight = logicalH
            scaleFactor = 1.0
        }

        let cardOriginX = max(0.0, ((logicalW - cardW) / 2.0).rounded(.down))
        let cardOriginY = max(0.0, ((logicalH - contentBlockHeight) / 2.0).rounded(.down))
        let watermarkY = cardOriginY + cardH + wmGap

        return CodeSnapLayoutMetrics(
            canvasWidth: canvasWidth,
            canvasHeight: canvasHeight,
            logicalCanvasWidth: logicalW,
            logicalCanvasHeight: logicalH,
            scaleFactor: scaleFactor,
            cardOriginX: cardOriginX,
            cardOriginY: cardOriginY,
            watermarkY: watermarkY
        )
    }

    public static func computeCanvasMetrics(
        cardWidth: Double,
        cardHeight: Double,
        padding: Double,
        watermarkHeight: Double,
        watermarkGap: Double = 8.0,
        aspectRatio: CodeSnapAspectRatio,
        maxCanvasWidth: Double = 1600.0,
        maxCanvasHeight: Double = 2600.0
    ) -> CodeSnapLayoutMetrics {
        computeCanvasMetrics(
            CodeSnapLayoutSpec(
                cardWidth: cardWidth,
                cardHeight: cardHeight,
                padding: padding,
                watermarkHeight: watermarkHeight,
                watermarkGap: watermarkGap,
                aspectRatio: aspectRatio,
                maxCanvasWidth: maxCanvasWidth,
                maxCanvasHeight: maxCanvasHeight
            )
        )
    }

    // MARK: - Private Block & Parsing Helpers

    private static func indentWidth(of line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 4 }
            else { break }
        }
        return count
    }

    private static func parsePositiveLineToken(_ raw: String) -> Int? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("L") || s.hasPrefix("l") {
            s.removeFirst()
        }
        guard !s.isEmpty, let value = Int(s), value > 0 else { return nil }
        return value
    }

    private static func isBraceDeclarationStart(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*") || trimmed.hasPrefix("#") {
            return false
        }
        // Strip leading visibility / storage modifiers so `public let x = 1` isn't misclassified
        var rest = trimmed
        let modifiers = [
            "public ", "private ", "internal ", "protected ", "fileprivate ", "open ",
            "static ", "final ", "override ", "virtual ", "inline ", "extern ", "mutating ",
            "nonmutating ", "convenience ", "required ", "async ", "export ", "default ",
            "declare ", "abstract ", "sealed ", "pub ", "pub(crate) ", "unsafe ", "const "
        ]
        var strippedAny = true
        while strippedAny {
            strippedAny = false
            for mod in modifiers where rest.hasPrefix(mod) {
                rest = String(rest.dropFirst(mod.count)).trimmingCharacters(in: .whitespaces)
                strippedAny = true
                break
            }
        }
        let blockKeywords = [
            "func ", "init(", "init?(", "init!(", "deinit", "struct ", "class ", "enum ", "actor ",
            "protocol ", "extension ", "function ", "fn ", "impl ", "trait ", "mod ",
            "interface ", "namespace ", "record ", "object ", "template"
        ]
        if blockKeywords.contains(where: { rest.hasPrefix($0) }) {
            return true
        }
        if rest.hasPrefix("type ") && rest.contains("{") {
            return true
        }
        // Arrow functions / closure assignments (`const foo = (...) => {`, `let fn = {`)
        if (trimmed.hasPrefix("const ") || trimmed.hasPrefix("let ") || trimmed.hasPrefix("var ")
            || trimmed.hasPrefix("export const ") || trimmed.hasPrefix("export let "))
            && (trimmed.contains("=>") || trimmed.contains("function") || trimmed.contains("{")) {
            return true
        }
        // C / C++ / Java / C# / Dart / Kotlin method signatures like `void render(int x) {`
        let cStyleReturnPrefixes = ["void ", "int ", "bool ", "boolean ", "double ", "float ", "char ", "auto ", "long ", "short ", "unsigned ", "signed ", "String ", "Task<", "Future<"]
        if cStyleReturnPrefixes.contains(where: { rest.hasPrefix($0) }) && rest.contains("(") {
            return true
        }
        // Standalone arrow function method or JS/TS class method `render(x: number) {`
        if trimmed.contains("=> {") {
            return true
        }
        return false
    }

    private static func findClosingBraceEnd(in lines: [String], startingAt startIdx: Int, maxSearchLines: Int) -> Int? {
        var depth = 0
        var parenDepth = 0
        var seenOpenBrace = false
        var inBlockComment = false
        let limit = min(lines.count - 1, startIdx + maxSearchLines)
        let headerScanLimit = min(limit, startIdx + 10)

        for row in startIdx...limit {
            let trimmedRow = lines[row].trimmingCharacters(in: .whitespaces)
            if !seenOpenBrace && row > startIdx {
                if trimmedRow.isEmpty {
                    return nil
                }
                if parenDepth == 0 && !trimmedRow.hasPrefix("{") && !trimmedRow.hasPrefix("where ")
                    && !trimmedRow.hasPrefix("->") && !trimmedRow.hasPrefix("throws")
                    && !trimmedRow.hasPrefix("async") && !trimmedRow.hasPrefix(":") {
                    let prevTrimmed = lines[row - 1].trimmingCharacters(in: .whitespaces)
                    let continuesHeader = prevTrimmed.hasSuffix(",")
                        || prevTrimmed.hasSuffix("(")
                        || prevTrimmed.hasSuffix(")")
                        || prevTrimmed.hasSuffix("->")
                        || prevTrimmed.hasSuffix(":")
                        || prevTrimmed.hasSuffix("=>")
                        || prevTrimmed.hasSuffix("throws")
                        || prevTrimmed.hasSuffix("rethrows")
                        || prevTrimmed.hasSuffix("async")
                        || prevTrimmed.hasSuffix("where")
                    if !continuesHeader {
                        return nil
                    }
                }
            }

            let chars = Array(lines[row])
            let n = chars.count
            var i = 0
            while i < n {
                if inBlockComment {
                    if i + 1 < n && chars[i] == "*" && chars[i + 1] == "/" {
                        inBlockComment = false
                        i += 2
                    } else {
                        i += 1
                    }
                    continue
                }
                let ch = chars[i]
                if ch == "/" && i + 1 < n && chars[i + 1] == "/" {
                    break
                }
                if ch == "/" && i + 1 < n && chars[i + 1] == "*" {
                    inBlockComment = true
                    i += 2
                    continue
                }
                if ch == "\"" || ch == "`" {
                    let quote = ch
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
                    continue
                }
                if ch == "'" {
                    // Guard against C++ digit separators (`1'000`) and Rust lifetime / loop label
                    // annotations (`'a`, `'static`, `'_`, `'outer:`) so they never swallow `{`.
                    let prevChar: Character? = i > 0 ? chars[i - 1] : nil
                    if prevChar?.isNumber == true && i + 1 < n && chars[i + 1].isNumber {
                        i += 1
                        continue
                    }

                    var closeIdx: Int? = nil
                    var k = i + 1
                    while k < n {
                        if chars[k] == "\\" && k + 1 < n {
                            k += 2
                            continue
                        }
                        if chars[k] == "'" {
                            closeIdx = k
                            break
                        }
                        k += 1
                    }
                    guard let matchingQuoteIdx = closeIdx else {
                        i += 1
                        continue
                    }

                    if i + 1 < n && (chars[i + 1] == "_" || chars[i + 1].isLetter) {
                        var j = i + 2
                        while j < n && (chars[j] == "_" || chars[j].isLetter || chars[j].isNumber) {
                            j += 1
                        }
                        let nextChar: Character? = j < n ? chars[j] : nil
                        if nextChar != "'" {
                            var prevNonSpace: Character? = nil
                            var p = i - 1
                            while p >= 0 {
                                if chars[p] != " " && chars[p] != "\t" {
                                    prevNonSpace = chars[p]
                                    break
                                }
                                p -= 1
                            }
                            let ident = String(chars[(i + 1)..<j])
                            let isRustLabelColon = nextChar == ":"
                                && (j + 1 == n || chars[j + 1] == " " || chars[j + 1] == "\t")
                            let isExplicitLifetime = prevChar == "<"
                                || prevChar == "&"
                                || nextChar == ">"
                                || isRustLabelColon
                                || ((ident == "static" || ident == "_")
                                    && (prevNonSpace == ":" || prevNonSpace == "+" || prevNonSpace == ","))
                                || (!seenOpenBrace && prevNonSpace == ","
                                    && (nextChar == "," || nextChar == ">" || nextChar == ":" || nextChar == "+"))
                            if isExplicitLifetime {
                                i = j
                                continue
                            }
                        }
                    }

                    i = matchingQuoteIdx + 1
                    continue
                }
                if ch == "(" {
                    parenDepth += 1
                } else if ch == ")" {
                    parenDepth = max(0, parenDepth - 1)
                } else if ch == "{" {
                    depth += 1
                    seenOpenBrace = true
                } else if ch == "}" {
                    if seenOpenBrace {
                        depth -= 1
                        if depth == 0 {
                            return row
                        }
                    }
                } else if ch == ";" && !seenOpenBrace {
                    // Forward declaration or non-block statement before any `{`
                    return nil
                }
                i += 1
            }

            if !seenOpenBrace && row >= headerScanLimit {
                return nil
            }
        }
        return seenOpenBrace ? limit : nil
    }

    private static func isIndentDeclarationStart(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        return trimmed.hasPrefix("def ")
            || trimmed.hasPrefix("async def ")
            || trimmed.hasPrefix("class ")
            || trimmed.hasPrefix("module ")
    }

    private static func stripTrailingHashComment(_ line: String) -> String {
        let chars = Array(line)
        var inQuote: Character? = nil
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if let q = inQuote {
                if ch == "\\" && i + 1 < chars.count {
                    i += 2
                    continue
                }
                if ch == q { inQuote = nil }
            } else {
                if ch == "\"" || ch == "'" {
                    inQuote = ch
                } else if ch == "#" {
                    return String(chars[0..<i]).trimmingCharacters(in: .whitespaces)
                }
            }
            i += 1
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    private static func findIndentBlockEnd(in lines: [String], startingAt startIdx: Int) -> Int {
        let headerIndent = indentWidth(of: lines[startIdx])
        var lastNonBlank = startIdx
        let startClean = stripTrailingHashComment(lines[startIdx])
        var headerClosed = startClean.hasSuffix(":") || !startClean.contains("(")

        var row = startIdx + 1
        while row < lines.count {
            let trimmed = lines[row].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                row += 1
                continue
            }
            if !headerClosed {
                lastNonBlank = row
                if stripTrailingHashComment(trimmed).hasSuffix(":") {
                    headerClosed = true
                }
                row += 1
                continue
            }
            let currentIndent = indentWidth(of: lines[row])
            if currentIndent <= headerIndent {
                if currentIndent == headerIndent && (trimmed == "end" || trimmed.hasPrefix("end ")) {
                    return row
                }
                break
            }
            lastNonBlank = row
            row += 1
        }
        return lastNonBlank
    }

    private static func includeLeadingAttributes(in lines: [String], before startIdx: Int) -> Int {
        let baseIndent = indentWidth(of: lines[startIdx])
        var result = startIdx
        var steps = 0
        while result > 0 && steps < 4 {
            let prev = lines[result - 1]
            let trimmed = prev.trimmingCharacters(in: .whitespaces)
            if (trimmed.hasPrefix("@") || trimmed.hasPrefix("#[")) && indentWidth(of: prev) == baseIndent {
                result -= 1
                steps += 1
            } else {
                break
            }
        }
        return result
    }

    private static func clampLineRange(startIdx: Int, endIdx: Int, aroundIdx: Int, maxLines: Int) -> ClosedRange<Int> {
        if (endIdx - startIdx + 1) <= maxLines {
            return (startIdx + 1)...(endIdx + 1)
        }
        if (aroundIdx - startIdx) < maxLines {
            return (startIdx + 1)...(startIdx + maxLines)
        }
        let newStart = max(startIdx, min(aroundIdx - (maxLines / 3), endIdx - maxLines + 1))
        let newEnd = min(endIdx, newStart + maxLines - 1)
        return (newStart + 1)...(newEnd + 1)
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
