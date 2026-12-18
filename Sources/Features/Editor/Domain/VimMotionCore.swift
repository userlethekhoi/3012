import Foundation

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
                text: text,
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
                text: text,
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
                    text: text,
                    cursorLine: curLine,
                    cursorColumn: clampNormalCol(lineIdx: curLine, col: curCol),
                    mode: .normal,
                    yankBuffer: curYank,
                    statusMessage: "Written (:\(trimmedCmd))",
                    requestedSave: true
                )
            }
            return VimEditOutcome(
                text: text,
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
                text: text,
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
                text: text,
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
                text: text,
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Move left (h)"
            )

        case "l":
            curCol = clampNormalCol(lineIdx: curLine, col: curCol + 1)
            return VimEditOutcome(
                text: text,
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
                text: text,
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
                text: text,
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Move up (k)"
            )

        case "0":
            curCol = 0
            return VimEditOutcome(
                text: text,
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Line start (0)"
            )

        case "$":
            curCol = max(0, lines[curLine].count - 1)
            return VimEditOutcome(
                text: text,
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Line end ($)"
            )

        case "w":
            let nextPos = moveWordForward(lines: lines, line: curLine, col: curCol)
            return VimEditOutcome(
                text: text,
                cursorLine: nextPos.line,
                cursorColumn: nextPos.col,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Next word (w)"
            )

        case "b":
            let prevPos = moveWordBackward(lines: lines, line: curLine, col: curCol)
            return VimEditOutcome(
                text: text,
                cursorLine: prevPos.line,
                cursorColumn: prevPos.col,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Previous word (b)"
            )

        case "gg":
            return VimEditOutcome(
                text: text,
                cursorLine: 0,
                cursorColumn: 0,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Top of file (gg)"
            )

        case "G":
            let lastLine = max(0, lines.count - 1)
            return VimEditOutcome(
                text: text,
                cursorLine: lastLine,
                cursorColumn: 0,
                mode: curMode,
                yankBuffer: curYank,
                statusMessage: "Bottom of file (G)"
            )

        case "i":
            return VimEditOutcome(
                text: text,
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: .insert,
                yankBuffer: curYank,
                statusMessage: "-- INSERT --"
            )

        case "a":
            let insertCol = min(lines[curLine].count, curCol + (lines[curLine].isEmpty ? 0 : 1))
            return VimEditOutcome(
                text: text,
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
                text: text,
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: toggledMode,
                yankBuffer: curYank,
                statusMessage: toggledMode == .visual ? "-- VISUAL --" : "-- NORMAL --"
            )

        case "x":
            var didDelete = false
            if !lines[curLine].isEmpty && curCol < lines[curLine].count {
                var chars = Array(lines[curLine])
                curYank = String(chars.remove(at: curCol))
                lines[curLine] = String(chars)
                curCol = clampNormalCol(lineIdx: curLine, col: curCol)
                didDelete = true
            }
            return VimEditOutcome(
                text: didDelete ? lines.joined(separator: "\n") : text,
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
                text: text,
                cursorLine: curLine,
                cursorColumn: curCol,
                mode: .normal,
                yankBuffer: curYank,
                statusMessage: "Yanked line (yy)"
            )

        case "p":
            guard !curYank.isEmpty else {
                return VimEditOutcome(
                    text: text,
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
                text: text,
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
