import Foundation

/// A single structured Markdown block parsed from an AI assistant message for low-overhead rendering.
public struct AIMarkdownBlock: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case paragraph(String)
        case heading(level: Int, text: String)
        case codeBlock(language: String, code: String)
        case bulletList([String])
        case quote(String)
        case horizontalRule
    }

    public let id: String
    public let kind: Kind

    public init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

/// Fast single-pass O(n) Markdown block parser with zero backtracking regular expressions.
/// Gracefully handles unclosed code fences during live token streaming.
public enum AIMarkdownBlockParser {
    public static func parse(_ markdown: String) -> [AIMarkdownBlock] {
        guard !markdown.isEmpty else { return [] }

        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var blocks: [AIMarkdownBlock] = []
        blocks.reserveCapacity(max(4, lines.count / 4))

        var paragraphLines: [String] = []
        var listItems: [String] = []
        var quoteLines: [String] = []

        var inCodeBlock = false
        var fenceChar: Character = "`"
        var fenceLength = 0
        var codeLanguage = ""
        var codeLines: [String] = []

        func appendBlock(_ kind: AIMarkdownBlock.Kind, tag: String) {
            let id = "block-\(blocks.count)-\(tag)"
            blocks.append(AIMarkdownBlock(id: id, kind: kind))
        }

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let text = paragraphLines.joined(separator: "\n")
            paragraphLines.removeAll(keepingCapacity: true)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                appendBlock(.paragraph(text), tag: "paragraph")
            }
        }

        func flushList() {
            guard !listItems.isEmpty else { return }
            let items = listItems
            listItems.removeAll(keepingCapacity: true)
            appendBlock(.bulletList(items), tag: "list")
        }

        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            let text = quoteLines.joined(separator: "\n")
            quoteLines.removeAll(keepingCapacity: true)
            appendBlock(.quote(text), tag: "quote")
        }

        func flushAllTextBuffers() {
            flushParagraph()
            flushList()
            flushQuote()
        }

        for line in lines {
            if inCodeBlock {
                if isClosingFence(line, fenceChar: fenceChar, minLength: fenceLength) {
                    appendBlock(.codeBlock(language: codeLanguage, code: codeLines.joined(separator: "\n")), tag: "code")
                    inCodeBlock = false
                    codeLanguage = ""
                    codeLines.removeAll(keepingCapacity: true)
                } else {
                    codeLines.append(line)
                }
                continue
            }

            if let opening = parseOpeningFence(line) {
                flushAllTextBuffers()
                inCodeBlock = true
                fenceChar = opening.char
                fenceLength = opening.length
                codeLanguage = opening.language
                codeLines.removeAll(keepingCapacity: true)
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushAllTextBuffers()
                continue
            }

            if let heading = parseHeading(line) {
                flushAllTextBuffers()
                appendBlock(.heading(level: heading.level, text: heading.text), tag: "heading")
                continue
            }

            if isHorizontalRule(line) {
                flushAllTextBuffers()
                appendBlock(.horizontalRule, tag: "hr")
                continue
            }

            if let quoteText = parseQuoteLine(line) {
                flushParagraph()
                flushList()
                quoteLines.append(quoteText)
                continue
            }

            if let listItem = parseListItem(line) {
                flushParagraph()
                flushQuote()
                listItems.append(listItem)
                continue
            }

            flushList()
            flushQuote()
            paragraphLines.append(line)
        }

        if inCodeBlock {
            appendBlock(.codeBlock(language: codeLanguage, code: codeLines.joined(separator: "\n")), tag: "code")
        } else {
            flushAllTextBuffers()
        }

        return blocks
    }

    // MARK: - Private Line Scanners

    private static func dropUpToThreeLeadingSpaces(_ line: String) -> Substring {
        var idx = line.startIndex
        var count = 0
        while idx < line.endIndex && count < 3 && line[idx] == " " {
            idx = line.index(after: idx)
            count += 1
        }
        return line[idx...]
    }

    private static func parseOpeningFence(_ line: String) -> (char: Character, length: Int, language: String)? {
        let slice = dropUpToThreeLeadingSpaces(line)
        guard let first = slice.first, first == "`" || first == "~" else { return nil }

        var idx = slice.startIndex
        var count = 0
        while idx < slice.endIndex && slice[idx] == first {
            idx = slice.index(after: idx)
            count += 1
        }
        guard count >= 3 else { return nil }

        let info = slice[idx...].trimmingCharacters(in: .whitespaces)
        // Per CommonMark, backtick fence info strings cannot contain backticks (prevents inline ```foo``` false positives).
        if first == "`" && info.contains("`") {
            return nil
        }

        let language = info.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
        return (char: first, length: count, language: language)
    }

    private static func isClosingFence(_ line: String, fenceChar: Character, minLength: Int) -> Bool {
        let slice = dropUpToThreeLeadingSpaces(line)
        var idx = slice.startIndex
        var count = 0
        while idx < slice.endIndex && slice[idx] == fenceChar {
            idx = slice.index(after: idx)
            count += 1
        }
        guard count >= minLength else { return false }
        return slice[idx...].allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        let slice = dropUpToThreeLeadingSpaces(line)
        var idx = slice.startIndex
        var level = 0
        while idx < slice.endIndex && slice[idx] == "#" {
            level += 1
            idx = slice.index(after: idx)
            if level > 6 {
                return nil
            }
        }
        guard level >= 1 else { return nil }
        guard idx < slice.endIndex, slice[idx] == " " || slice[idx] == "\t" else {
            return nil
        }

        var text = slice[idx...].trimmingCharacters(in: .whitespaces)
        // Strip optional CommonMark closing `#` sequence preceded by whitespace.
        if text.hasSuffix("#") {
            var end = text.endIndex
            while end > text.startIndex && text[text.index(before: end)] == "#" {
                end = text.index(before: end)
            }
            if end == text.startIndex {
                text = ""
            } else if text[text.index(before: end)] == " " || text[text.index(before: end)] == "\t" {
                text = text[..<end].trimmingCharacters(in: .whitespaces)
            }
        }

        guard !text.isEmpty else { return nil }
        return (level: level, text: text)
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let slice = dropUpToThreeLeadingSpaces(line)
        guard let marker = slice.first, marker == "-" || marker == "*" || marker == "_" else {
            return false
        }
        var markerCount = 0
        for ch in slice {
            if ch == marker {
                markerCount += 1
            } else if ch != " " && ch != "\t" {
                return false
            }
        }
        return markerCount >= 3
    }

    private static func parseQuoteLine(_ line: String) -> String? {
        let slice = dropUpToThreeLeadingSpaces(line)
        guard slice.first == ">" else { return nil }
        var content = slice.dropFirst()
        if content.first == " " {
            content = content.dropFirst()
        }
        return String(content)
    }

    private static func parseListItem(_ line: String) -> String? {
        let trimmedLeading = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = trimmedLeading.first else { return nil }

        // Unordered bullet markers: `- `, `* `, `+ `, `• `
        if first == "-" || first == "*" || first == "+" || first == "•" {
            let afterMarker = trimmedLeading.dropFirst()
            guard let sep = afterMarker.first, sep == " " || sep == "\t" else {
                return nil
            }
            let itemText = afterMarker.dropFirst().trimmingCharacters(in: .whitespaces)
            return itemText.isEmpty ? nil : itemText
        }

        // Ordered list markers: `1. item` or `1) item`
        var idx = trimmedLeading.startIndex
        var digitCount = 0
        while idx < trimmedLeading.endIndex,
              let scalar = trimmedLeading[idx].unicodeScalars.first,
              trimmedLeading[idx].unicodeScalars.count == 1,
              scalar.value >= 48 && scalar.value <= 57 {
            digitCount += 1
            if digitCount > 9 { return nil }
            idx = trimmedLeading.index(after: idx)
        }
        guard digitCount >= 1, idx < trimmedLeading.endIndex else { return nil }
        let delimiter = trimmedLeading[idx]
        guard delimiter == "." || delimiter == ")" else { return nil }
        let afterDelimiter = trimmedLeading.index(after: idx)
        guard afterDelimiter < trimmedLeading.endIndex,
              trimmedLeading[afterDelimiter] == " " || trimmedLeading[afterDelimiter] == "\t" else {
            return nil
        }
        let itemText = trimmedLeading[trimmedLeading.index(after: afterDelimiter)...]
            .trimmingCharacters(in: .whitespaces)
        return itemText.isEmpty ? nil : itemText
    }
}

/// Deterministic token-stream coalescer that batches rapid AI stream deltas at a bounded flush interval.
public struct AIStreamCoalescerCore: Equatable, Sendable {
    private var pendingText: String = ""
    private var pendingReasoning: String = ""
    private var lastFlushTimestamp: TimeInterval = 0
    public let intervalSeconds: TimeInterval

    public init(intervalSeconds: TimeInterval = 0.055) {
        self.intervalSeconds = max(0, intervalSeconds)
    }

    /// Indicates whether any buffered text or reasoning is awaiting flush.
    public var hasPending: Bool {
        !pendingText.isEmpty || !pendingReasoning.isEmpty
    }

    /// Appends incoming stream deltas and returns a coalesced batch when `intervalSeconds` has elapsed.
    public mutating func append(
        text: String,
        reasoning: String,
        now: TimeInterval
    ) -> (text: String, reasoning: String)? {
        if !text.isEmpty {
            pendingText += text
        }
        if !reasoning.isEmpty {
            pendingReasoning += reasoning
        }
        guard hasPending else { return nil }

        if now - lastFlushTimestamp >= intervalSeconds {
            return flushAll(now: now)
        }
        return nil
    }

    /// Immediately flushes all buffered text and reasoning, returning `nil` if buffers are empty.
    public mutating func flushAll(now: TimeInterval) -> (text: String, reasoning: String)? {
        guard hasPending else { return nil }
        let batch = (text: pendingText, reasoning: pendingReasoning)
        pendingText = ""
        pendingReasoning = ""
        lastFlushTimestamp = now
        return batch
    }

    /// Clears all buffered deltas and resets the flush clock.
    public mutating func reset() {
        pendingText = ""
        pendingReasoning = ""
        lastFlushTimestamp = 0
    }
}

/// Pure Foundation Fill-In-the-Middle context extraction, prompting, and sanitization for inline AI ghost text.
public enum AIGhostTextCore {
    public struct CompletionContext: Equatable, Sendable {
        public let fileName: String
        public let language: String
        public let prefix: String
        public let suffix: String

        public init(
            fileName: String,
            language: String,
            prefix: String,
            suffix: String
        ) {
            self.fileName = fileName
            self.language = language
            self.prefix = prefix
            self.suffix = suffix
        }
    }

    /// Extracts bounded prefix/suffix completion context around a UTF-16 cursor offset.
    /// Safely clamps out-of-bounds or mid-surrogate/grapheme UTF-16 offsets without crashing,
    /// and returns `nil` for empty text or mid-word cursor positions right before an alphanumeric char.
    public static func extractContext(
        fullText: String,
        cursorUTF16Offset: Int,
        fileName: String,
        language: String,
        maxPrefixChars: Int = 2400,
        maxSuffixChars: Int = 800
    ) -> CompletionContext? {
        guard fullText.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return nil
        }

        let utf16 = fullText.utf16
        let clampedOffset = max(0, min(cursorUTF16Offset, utf16.count))
        var utf16Index = utf16.index(utf16.startIndex, offsetBy: clampedOffset)
        var resolvedIndex = String.Index(utf16Index, within: fullText)

        while resolvedIndex == nil, utf16Index > utf16.startIndex {
            utf16Index = utf16.index(before: utf16Index)
            resolvedIndex = String.Index(utf16Index, within: fullText)
        }
        let cursorIndex = resolvedIndex ?? fullText.startIndex

        // Suppress ghost text when cursor is mid-word directly before an alphanumeric character.
        if cursorIndex > fullText.startIndex && cursorIndex < fullText.endIndex {
            let previousChar = fullText[fullText.index(before: cursorIndex)]
            let nextChar = fullText[cursorIndex]
            if isWordCharacter(previousChar) && isWordCharacter(nextChar) {
                return nil
            }
        }

        let safeMaxPrefix = max(0, maxPrefixChars)
        let safeMaxSuffix = max(0, maxSuffixChars)
        let prefixSlice = fullText[..<cursorIndex]
        let suffixSlice = fullText[cursorIndex...]

        let prefix = safeMaxPrefix == 0 ? "" : String(prefixSlice.suffix(safeMaxPrefix))
        let suffix = safeMaxSuffix == 0 ? "" : String(suffixSlice.prefix(safeMaxSuffix))

        return CompletionContext(
            fileName: fileName,
            language: language,
            prefix: prefix,
            suffix: suffix
        )
    }

    /// Builds a concise Fill-In-the-Middle completion prompt for inline code suggestions.
    public static func buildCompletionPrompt(context: CompletionContext) -> String {
        let safeFile = context.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLang = context.language.trimmingCharacters(in: .whitespacesAndNewlines)
        let headerFile = safeFile.isEmpty ? "untitled" : safeFile
        let headerLang = safeLang.isEmpty ? "plaintext" : safeLang

        return """
        Complete the code at <CURSOR> in \(headerFile) (\(headerLang)).
        Output ONLY the exact raw code to insert at <CURSOR>.
        Do NOT wrap in markdown code fences, do NOT explain, and do NOT repeat surrounding prefix or suffix.

        <CODE>
        \(context.prefix)<CURSOR>\(context.suffix)
        </CODE>
        """
    }

    /// Cleans a raw LLM completion by stripping markdown fences, deduplicating overlapping prefix/suffix text,
    /// capping line count to `maxLines`, and rejecting empty or repetitive garbage output.
    public static func sanitizeSuggestion(
        _ raw: String,
        prefix: String,
        suffix: String,
        maxLines: Int = 8
    ) -> String? {
        guard !raw.isEmpty else { return nil }

        var candidate = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        candidate = stripMarkdownCodeFences(candidate)
        if candidate.contains("<CURSOR>") {
            candidate = candidate.replacingOccurrences(of: "<CURSOR>", with: "")
        }

        let normalizedPrefix = prefix
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let normalizedSuffix = suffix
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        candidate = stripPrefixOverlap(candidate, prefix: normalizedPrefix)
        candidate = stripSuffixOverlap(candidate, suffix: normalizedSuffix)

        let lineLimit = max(1, maxLines)
        var lines = candidate.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.count > lineLimit {
            lines = Array(lines.prefix(lineLimit))
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeLast()
        }
        candidate = lines.joined(separator: "\n")

        guard !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        guard !isRepetitiveGarbage(candidate) else {
            return nil
        }

        return candidate
    }

    // MARK: - Private Helpers

    private static func isWordCharacter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        if scalar.value == 95 { return true } // '_'
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private static func stripMarkdownCodeFences(_ text: String) -> String {
        let trimmedLeading = text.drop(while: { $0 == "\n" || $0 == " " || $0 == "\t" })

        if trimmedLeading.hasPrefix("```") || trimmedLeading.hasPrefix("~~~") {
            let fenceChar: Character = trimmedLeading.hasPrefix("```") ? "`" : "~"
            var fenceCount = 0
            var idx = trimmedLeading.startIndex
            while idx < trimmedLeading.endIndex && trimmedLeading[idx] == fenceChar {
                fenceCount += 1
                idx = trimmedLeading.index(after: idx)
            }

            let lines = String(trimmedLeading).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard lines.count >= 2 else {
                // Single-line fenced snippet like ```return true```
                let remainder = String(trimmedLeading.dropFirst(fenceCount))
                if remainder.hasSuffix(String(repeating: fenceChar, count: fenceCount)) {
                    return String(remainder.dropLast(fenceCount))
                }
                return ""
            }

            var extracted: [String] = []
            for line in lines.dropFirst() {
                let lineTrimmed = line.trimmingCharacters(in: .whitespaces)
                if lineTrimmed.count >= fenceCount && lineTrimmed.allSatisfy({ $0 == fenceChar }) {
                    break
                }
                extracted.append(line)
            }
            return extracted.joined(separator: "\n")
        }

        let trimmedBoth = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBoth.contains("\n"),
           trimmedBoth.count >= 2,
           trimmedBoth.hasPrefix("`"),
           trimmedBoth.hasSuffix("`"),
           !trimmedBoth.hasPrefix("``") {
            return String(trimmedBoth.dropFirst().dropLast())
        }

        return text
    }

    private static func stripPrefixOverlap(_ suggestion: String, prefix: String) -> String {
        guard !suggestion.isEmpty, !prefix.isEmpty else { return suggestion }

        if suggestion.hasPrefix(prefix) {
            return String(suggestion.dropFirst(prefix.count))
        }

        // Handle multi-line suffix-of-prefix echo (e.g. model repeating the last 2-4 lines of prefix).
        let prefixLines = prefix.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if prefixLines.count >= 2 {
            let maxLinesToCheck = min(4, prefixLines.count)
            for count in stride(from: maxLinesToCheck, through: 2, by: -1) {
                let tailBlock = prefixLines.suffix(count).joined(separator: "\n")
                if !tailBlock.isEmpty && tailBlock.count <= 400 && suggestion.hasPrefix(tailBlock) {
                    return String(suggestion.dropFirst(tailBlock.count))
                }
            }
        }

        let currentPrefixLine = prefixLines.last ?? prefix
        if !currentPrefixLine.isEmpty && suggestion.hasPrefix(currentPrefixLine) {
            return String(suggestion.dropFirst(currentPrefixLine.count))
        }

        let candidateWindow = String(currentPrefixLine.suffix(120))
        let maxOverlap = min(candidateWindow.count, suggestion.count)
        if maxOverlap >= 3 {
            let prefixChars = Array(candidateWindow)
            let suggestionChars = Array(suggestion.prefix(maxOverlap))
            for overlap in stride(from: maxOverlap, through: 3, by: -1) {
                let start = prefixChars.count - overlap
                var matches = true
                for offset in 0..<overlap {
                    if prefixChars[start + offset] != suggestionChars[offset] {
                        matches = false
                        break
                    }
                }
                if matches {
                    return String(suggestion.dropFirst(overlap))
                }
            }
        }

        return suggestion
    }

    private static func stripSuffixOverlap(_ suggestion: String, suffix: String) -> String {
        guard !suggestion.isEmpty, !suffix.isEmpty else { return suggestion }

        let suffixWindow = String(suffix.prefix(120))
        let maxOverlap = min(suggestion.count, suffixWindow.count)
        if maxOverlap >= 2 {
            let suggestionChars = Array(suggestion.suffix(maxOverlap))
            let suffixChars = Array(suffixWindow.prefix(maxOverlap))
            for overlap in stride(from: maxOverlap, through: 2, by: -1) {
                let start = suggestionChars.count - overlap
                var matches = true
                for offset in 0..<overlap {
                    if suggestionChars[start + offset] != suffixChars[offset] {
                        matches = false
                        break
                    }
                }
                if matches {
                    return String(suggestion.dropLast(overlap))
                }
            }
        }

        return suggestion
    }

    private static func isRepetitiveGarbage(_ text: String) -> Bool {
        // 1. Check identical repeated non-empty lines (>= 4 identical lines of length >= 4, or >= 6 short lines).
        let nonEmptyLines = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if let first = nonEmptyLines.first, nonEmptyLines.allSatisfy({ $0 == first }) {
            let isClosingDelimiterOnly = first == "}" || first == ")" || first == "]" || first == ");" || first == "},"
            if (nonEmptyLines.count >= 4 && first.count >= 4)
                || (nonEmptyLines.count >= 6 && !isClosingDelimiterOnly) {
                return true
            }
        }

        // 2. Check periodic short-pattern looping across >= 24 characters (e.g. "aaaa...", "abcabcabc...").
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(trimmed)
        guard chars.count >= 24 else { return false }

        let maxUnit = min(12, chars.count / 4)
        for unitLength in 1...maxUnit {
            var periodic = true
            for index in unitLength..<chars.count {
                if chars[index] != chars[index % unitLength] {
                    periodic = false
                    break
                }
            }
            if periodic && (chars.count / unitLength) >= 6 {
                return true
            }
        }

        return false
    }
}
