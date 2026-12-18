import Foundation

/// User resolution strategy for a single Git merge conflict block.
public enum MergeConflictChoice: String, Codable, Equatable, Sendable {
    case keepCurrent
    case keepIncoming
    case keepBoth
    case custom
}

/// A parsed Git merge conflict block (supports standard 2-way and diff3 `|||||||` formats).
public struct GitMergeConflictBlock: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let index: Int
    public let startLine: Int
    public let endLine: Int
    public let currentLabel: String
    public let baseLabel: String?
    public let incomingLabel: String
    public let currentContent: String
    public let baseContent: String?
    public let incomingContent: String
    public var choice: MergeConflictChoice?
    public var customResolution: String?

    public init(
        index: Int,
        startLine: Int,
        endLine: Int,
        currentLabel: String,
        baseLabel: String? = nil,
        incomingLabel: String,
        currentContent: String,
        baseContent: String? = nil,
        incomingContent: String,
        choice: MergeConflictChoice? = nil,
        customResolution: String? = nil
    ) {
        self.id = "conflict-\(index)-\(startLine)"
        self.index = index
        self.startLine = startLine
        self.endLine = endLine
        self.currentLabel = currentLabel
        self.baseLabel = baseLabel
        self.incomingLabel = incomingLabel
        self.currentContent = currentContent
        self.baseContent = baseContent
        self.incomingContent = incomingContent
        self.choice = choice
        self.customResolution = customResolution
    }

    /// Returns the resolved text for the chosen strategy, or `nil` if unresolved.
    public var resolvedText: String? {
        guard let choice else { return nil }
        switch choice {
        case .keepCurrent:
            return currentContent
        case .keepIncoming:
            return incomingContent
        case .keepBoth:
            if currentContent.isEmpty {
                return incomingContent
            }
            if incomingContent.isEmpty {
                return currentContent
            }
            let separator = (currentContent.contains("\r\n") || incomingContent.contains("\r\n")) ? "\r\n" : "\n"
            return currentContent + separator + incomingContent
        case .custom:
            return customResolution
        }
    }
}

/// Parsed document containing original source text, detected line ending, and merge conflict blocks.
public struct GitMergeConflictDocument: Equatable, Sendable {
    public let originalText: String
    public let lineEnding: String
    public var conflicts: [GitMergeConflictBlock]

    public init(
        originalText: String,
        lineEnding: String,
        conflicts: [GitMergeConflictBlock]
    ) {
        self.originalText = originalText
        self.lineEnding = lineEnding
        self.conflicts = conflicts
    }

    public var unresolvedCount: Int {
        conflicts.reduce(0) { partial, block in
            partial + (block.resolvedText == nil ? 1 : 0)
        }
    }

    public var isFullyResolved: Bool {
        unresolvedCount == 0
    }
}

/// Pure Foundation parser and resolver for Git 2-way and diff3 merge conflict markers.
public enum GitMergeConflictCore {
    private struct PhysicalLine {
        let content: String
        let terminator: String
    }

    private enum ParsePhase {
        case current
        case base
        case incoming
    }

    private struct ActiveConflict {
        let startLine: Int
        let currentLabel: String
        var baseLabel: String?
        var phase: ParsePhase
        var currentLines: [String]
        var baseLines: [String]
        var incomingLines: [String]
    }

    /// Returns `true` if `text` contains at least one well-formed Git conflict block.
    public static func hasConflictMarkers(_ text: String) -> Bool {
        guard text.contains("<<<<<<<"),
              text.contains("======="),
              text.contains(">>>>>>>") else {
            return false
        }
        return !parse(text).conflicts.isEmpty
    }

    /// Parses standard 2-way (`<<<<<<<` / `=======` / `>>>>>>>`) and diff3 (`<<<<<<<` / `|||||||` / `=======` / `>>>>>>>`)
    /// conflict blocks while preserving exact CRLF/LF line endings and ignoring malformed/unclosed markers gracefully.
    public static func parse(_ text: String) -> GitMergeConflictDocument {
        let lineEnding = text.contains("\r\n") ? "\r\n" : "\n"
        guard !text.isEmpty,
              text.contains("<<<<<<<"),
              text.contains("======="),
              text.contains(">>>>>>>") else {
            return GitMergeConflictDocument(
                originalText: text,
                lineEnding: lineEnding,
                conflicts: []
            )
        }

        let lines = splitPhysicalLines(text)
        var conflicts: [GitMergeConflictBlock] = []
        var active: ActiveConflict?

        for (zeroIndex, line) in lines.enumerated() {
            let lineNumber = zeroIndex + 1
            let content = line.content

            if let label = parseMarkerLine(content, marker: "<<<<<<<") {
                // Any previously open unclosed conflict is abandoned gracefully so original text is never corrupted.
                active = ActiveConflict(
                    startLine: lineNumber,
                    currentLabel: label,
                    baseLabel: nil,
                    phase: .current,
                    currentLines: [],
                    baseLines: [],
                    incomingLines: []
                )
                continue
            }

            guard var current = active else {
                continue
            }

            if current.phase == .current, let baseLabel = parseMarkerLine(content, marker: "|||||||") {
                current.baseLabel = baseLabel
                current.phase = .base
                active = current
                continue
            }

            if (current.phase == .current || current.phase == .base), content == "=======" {
                current.phase = .incoming
                active = current
                continue
            }

            if current.phase == .incoming, let incomingLabel = parseMarkerLine(content, marker: ">>>>>>>") {
                let block = GitMergeConflictBlock(
                    index: conflicts.count,
                    startLine: current.startLine,
                    endLine: lineNumber,
                    currentLabel: current.currentLabel,
                    baseLabel: current.baseLabel,
                    incomingLabel: incomingLabel,
                    currentContent: current.currentLines.joined(separator: "\n"),
                    baseContent: current.baseLabel != nil ? current.baseLines.joined(separator: "\n") : nil,
                    incomingContent: current.incomingLines.joined(separator: "\n"),
                    choice: nil,
                    customResolution: nil
                )
                conflicts.append(block)
                active = nil
                continue
            }

            switch current.phase {
            case .current:
                current.currentLines.append(content)
            case .base:
                current.baseLines.append(content)
            case .incoming:
                current.incomingLines.append(content)
            }
            active = current
        }

        return GitMergeConflictDocument(
            originalText: text,
            lineEnding: lineEnding,
            conflicts: conflicts
        )
    }

    /// Reconstructs the document by replacing resolved conflict blocks with their chosen text
    /// while leaving unresolved blocks and surrounding lines intact with exact original line endings.
    public static func applyResolutions(in document: GitMergeConflictDocument) -> String {
        guard !document.conflicts.isEmpty else {
            return document.originalText
        }

        let lines = splitPhysicalLines(document.originalText)
        guard !lines.isEmpty else {
            return document.originalText
        }

        let sortedConflicts = document.conflicts.sorted { lhs, rhs in
            if lhs.startLine != rhs.startLine {
                return lhs.startLine < rhs.startLine
            }
            return lhs.index < rhs.index
        }

        var output = ""
        output.reserveCapacity(document.originalText.count)

        var cursorLine = 1
        let totalLines = lines.count

        for block in sortedConflicts {
            guard block.startLine >= cursorLine,
                  block.startLine <= totalLines,
                  block.endLine >= block.startLine,
                  block.endLine <= totalLines else {
                continue
            }

            while cursorLine < block.startLine {
                let line = lines[cursorLine - 1]
                output += line.content
                output += line.terminator
                cursorLine += 1
            }

            if let resolved = block.resolvedText {
                let closingTerminator = lines[block.endLine - 1].terminator
                if !resolved.isEmpty {
                    let normalized = normalizeLineEndings(resolved, to: document.lineEnding)
                    output += normalized
                    output += closingTerminator
                }
            } else {
                for idx in block.startLine...block.endLine {
                    let line = lines[idx - 1]
                    output += line.content
                    output += line.terminator
                }
            }

            cursorLine = block.endLine + 1
        }

        while cursorLine <= totalLines {
            let line = lines[cursorLine - 1]
            output += line.content
            output += line.terminator
            cursorLine += 1
        }

        return output
    }

    /// Returns a copy of `document` with `choice` applied to every conflict block.
    public static func resolveAll(
        in document: GitMergeConflictDocument,
        choice: MergeConflictChoice
    ) -> GitMergeConflictDocument {
        var updated = document
        for idx in updated.conflicts.indices {
            updated.conflicts[idx].choice = choice
        }
        return updated
    }

    // MARK: - Private Helpers

    private static func splitPhysicalLines(_ text: String) -> [PhysicalLine] {
        guard !text.isEmpty else { return [] }
        var result: [PhysicalLine] = []
        var lineStart = text.startIndex
        var index = text.startIndex

        while index < text.endIndex {
            let ch = text[index]
            if ch == "\r\n" {
                let content = String(text[lineStart..<index])
                result.append(PhysicalLine(content: content, terminator: "\r\n"))
                index = text.index(after: index)
                lineStart = index
            } else if ch == "\n" {
                let content = String(text[lineStart..<index])
                result.append(PhysicalLine(content: content, terminator: "\n"))
                index = text.index(after: index)
                lineStart = index
            } else {
                index = text.index(after: index)
            }
        }

        if lineStart < text.endIndex {
            result.append(PhysicalLine(content: String(text[lineStart..<text.endIndex]), terminator: ""))
        }

        return result
    }

    private static func parseMarkerLine(_ line: String, marker: String) -> String? {
        guard line.hasPrefix(marker) else { return nil }
        let suffix = line.dropFirst(marker.count)
        if suffix.isEmpty {
            return ""
        }
        guard let first = suffix.first, first == " " || first == "\t" else {
            return nil
        }
        return suffix.trimmingCharacters(in: .whitespaces)
    }

    private static func normalizeLineEndings(_ text: String, to target: String) -> String {
        let lfOnly = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if target == "\n" {
            return lfOnly
        }
        return lfOnly.replacingOccurrences(of: "\n", with: target)
    }
}
