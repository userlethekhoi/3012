import Foundation
#if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS))
import CoreFoundation
#endif

public struct DiffHunk: Identifiable, Codable, Equatable, Sendable {
    public enum Decision: String, Codable, Equatable, Sendable {
        case pending
        case accepted
        case rejected
    }

    public let id: UUID
    public let index: Int
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    public let lines: [String]
    public var decision: Decision

    public init(
        id: UUID = UUID(),
        index: Int,
        oldStart: Int,
        oldCount: Int,
        newStart: Int,
        newCount: Int,
        lines: [String],
        decision: Decision = .pending
    ) {
        self.id = id
        self.index = index
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.lines = lines
        self.decision = decision
    }

    public var header: String {
        "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"
    }

    public var addedCount: Int {
        lines.filter { $0.hasPrefix("+") }.count
    }

    public var removedCount: Int {
        lines.filter { $0.hasPrefix("-") }.count
    }
}

public enum HunkDiffEngine {
    private enum EditOp {
        case equal(oldIdx: Int, newIdx: Int, line: String)
        case delete(oldIdx: Int, line: String)
        case insert(newIdx: Int, line: String)
    }

    private static func splitLogicalLines(_ text: String) -> (lines: [String], hadTrailingNewline: Bool, usesCRLF: Bool) {
        guard !text.isEmpty else { return ([], false, false) }
        let usesCRLF = text.contains("\r\n") && !text.replacingOccurrences(of: "\r\n", with: "").contains("\n")
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let hadTrailingNL = normalized.hasSuffix("\n")
        if hadTrailingNL {
            normalized.removeLast()
        }
        if normalized.isEmpty {
            return (hadTrailingNL ? [""] : [], hadTrailingNL, usesCRLF)
        }
        return (normalized.components(separatedBy: "\n"), hadTrailingNL, usesCRLF)
    }

    public static func computeHunks(oldText: String, newText: String, contextLines: Int = 3) -> [DiffHunk] {
        guard oldText != newText else { return [] }
        let ctx = max(0, contextLines)
        let oldSplit = splitLogicalLines(oldText)
        let newSplit = splitLogicalLines(newText)
        let oldLines = oldSplit.lines
        let newLines = newSplit.lines
        if oldLines == newLines {
            guard oldSplit.hadTrailingNewline != newSplit.hadTrailingNewline, !oldLines.isEmpty else {
                return []
            }
            let lastIdx = oldLines.count - 1
            let startIdx = max(0, lastIdx - ctx)
            var hunkLines: [String] = []
            if startIdx < lastIdx {
                for i in startIdx..<lastIdx {
                    hunkLines.append(" " + oldLines[i])
                }
            }
            hunkLines.append("-" + oldLines[lastIdx])
            hunkLines.append("+" + newLines[lastIdx])
            let count = oldLines.count - startIdx
            return [DiffHunk(
                index: 0,
                oldStart: startIdx + 1,
                oldCount: count,
                newStart: startIdx + 1,
                newCount: count,
                lines: hunkLines,
                decision: .pending
            )]
        }

        let ops = computeEditOps(oldLines: oldLines, newLines: newLines)

        // Identify indices of all non-equal operations
        var changeIndices: [Int] = []
        for (idx, op) in ops.enumerated() {
            if case .equal = op { continue }
            changeIndices.append(idx)
        }
        guard !changeIndices.isEmpty else { return [] }

        // Partition changes into non-overlapping hunk windows separated by > 2 * ctx equal ops
        var ranges: [(start: Int, end: Int)] = []
        var curStart = max(0, changeIndices[0] - ctx)
        var curEnd = min(ops.count - 1, changeIndices[0] + ctx)

        for ci in changeIndices.dropFirst() {
            let nextStart = max(0, ci - ctx)
            let nextEnd = min(ops.count - 1, ci + ctx)
            if nextStart <= curEnd + 1 {
                curEnd = max(curEnd, nextEnd)
            } else {
                ranges.append((curStart, curEnd))
                curStart = nextStart
                curEnd = nextEnd
            }
        }
        ranges.append((curStart, curEnd))

        var hunks: [DiffHunk] = []
        for (hunkIndex, range) in ranges.enumerated() {
            var hunkLines: [String] = []
            var oldCount = 0
            var newCount = 0
            var firstOldIdx: Int? = nil
            var firstNewIdx: Int? = nil

            for opIdx in range.start...range.end {
                switch ops[opIdx] {
                case .equal(let oIdx, let nIdx, let line):
                    if firstOldIdx == nil { firstOldIdx = oIdx }
                    if firstNewIdx == nil { firstNewIdx = nIdx }
                    oldCount += 1
                    newCount += 1
                    hunkLines.append(" " + line)
                case .delete(let oIdx, let line):
                    if firstOldIdx == nil { firstOldIdx = oIdx }
                    oldCount += 1
                    hunkLines.append("-" + line)
                case .insert(let nIdx, let line):
                    if firstNewIdx == nil { firstNewIdx = nIdx }
                    newCount += 1
                    hunkLines.append("+" + line)
                }
            }

            // Compute exact 1-based anchor positions even for pure-insert or pure-delete hunks with 0 context
            let resolvedOldStart: Int
            if let o = firstOldIdx {
                resolvedOldStart = o + 1
            } else {
                resolvedOldStart = countOldLinesBefore(opIndex: range.start, in: ops) + 1
            }

            let resolvedNewStart: Int
            if let n = firstNewIdx {
                resolvedNewStart = n + 1
            } else {
                resolvedNewStart = countNewLinesBefore(opIndex: range.start, in: ops) + 1
            }

            hunks.append(DiffHunk(
                index: hunkIndex,
                oldStart: resolvedOldStart,
                oldCount: oldCount,
                newStart: resolvedNewStart,
                newCount: newCount,
                lines: hunkLines,
                decision: .pending
            ))
        }

        return hunks
    }

    public static func apply(
        hunks: [DiffHunk],
        to oldText: String,
        targetHadTrailingNewline: Bool? = nil
    ) -> String {
        let accepted = hunks
            .filter { $0.decision == .accepted }
            .sorted { lhs, rhs in
                if lhs.oldStart != rhs.oldStart { return lhs.oldStart < rhs.oldStart }
                return lhs.index < rhs.index
            }
        guard !accepted.isEmpty else {
            return oldText
        }

        let oldSplit = splitLogicalLines(oldText)
        let oldLines = oldSplit.lines
        var resultLines: [String] = []
        resultLines.reserveCapacity(oldLines.count + 16)

        var cursor = 0
        for hunk in accepted {
            let targetStart = max(0, min(oldLines.count, hunk.oldStart - 1))
            guard targetStart >= cursor else {
                continue
            }
            if targetStart > cursor {
                resultLines.append(contentsOf: oldLines[cursor..<targetStart])
            }
            for diffLine in hunk.lines {
                guard let prefix = diffLine.first else { continue }
                let body = String(diffLine.dropFirst())
                if prefix == " " || prefix == "+" {
                    resultLines.append(body)
                }
            }
            cursor = min(oldLines.count, targetStart + max(0, hunk.oldCount))
        }

        if cursor < oldLines.count {
            resultLines.append(contentsOf: oldLines[cursor..<oldLines.count])
        }

        if resultLines.isEmpty {
            return ""
        }
        let newline = oldSplit.usesCRLF ? "\r\n" : "\n"
        var joined = resultLines.joined(separator: newline)
        let shouldAppendTrailingNewline: Bool
        if oldText.isEmpty, let targetHadTrailingNewline {
            shouldAppendTrailingNewline = targetHadTrailingNewline
        } else if let targetHadTrailingNewline, accepted.count == hunks.count {
            shouldAppendTrailingNewline = targetHadTrailingNewline
        } else {
            shouldAppendTrailingNewline = oldSplit.hadTrailingNewline
        }
        if shouldAppendTrailingNewline {
            joined.append(newline)
        }
        return joined
    }

    private static func countOldLinesBefore(opIndex: Int, in ops: [EditOp]) -> Int {
        var count = 0
        for i in 0..<min(opIndex, ops.count) {
            switch ops[i] {
            case .equal, .delete: count += 1
            case .insert: break
            }
        }
        return count
    }

    private static func countNewLinesBefore(opIndex: Int, in ops: [EditOp]) -> Int {
        var count = 0
        for i in 0..<min(opIndex, ops.count) {
            switch ops[i] {
            case .equal, .insert: count += 1
            case .delete: break
            }
        }
        return count
    }

    private static func computeEditOps(oldLines: [String], newLines: [String]) -> [EditOp] {
        var ops: [EditOp] = []
        var head = 0
        let minCount = min(oldLines.count, newLines.count)
        while head < minCount && oldLines[head] == newLines[head] {
            ops.append(.equal(oldIdx: head, newIdx: head, line: oldLines[head]))
            head += 1
        }

        var tail = 0
        while tail < (minCount - head)
            && oldLines[oldLines.count - 1 - tail] == newLines[newLines.count - 1 - tail] {
            tail += 1
        }

        let oldMidCount = oldLines.count - head - tail
        let newMidCount = newLines.count - head - tail

        if oldMidCount == 0 {
            for j in 0..<newMidCount {
                ops.append(.insert(newIdx: head + j, line: newLines[head + j]))
            }
        } else if newMidCount == 0 {
            for i in 0..<oldMidCount {
                ops.append(.delete(oldIdx: head + i, line: oldLines[head + i]))
            }
        } else if oldMidCount <= 1_200_000 / max(1, newMidCount) {
            let m = oldMidCount
            let n = newMidCount
            var directions = [UInt8](repeating: 0, count: m * n)
            var below = [Int](repeating: 0, count: n + 1)
            var row = below

            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if oldLines[head + i] == newLines[head + j] {
                        row[j] = below[j + 1] + 1
                        directions[i * n + j] = 0
                    } else if below[j] >= row[j + 1] {
                        row[j] = below[j]
                        directions[i * n + j] = 1
                    } else {
                        row[j] = row[j + 1]
                        directions[i * n + j] = 2
                    }
                }
                swap(&row, &below)
            }

            var i = 0
            var j = 0
            while i < m || j < n {
                if i < m && j < n && directions[i * n + j] == 0 {
                    ops.append(.equal(oldIdx: head + i, newIdx: head + j, line: oldLines[head + i]))
                    i += 1
                    j += 1
                } else if i < m && (j == n || directions[i * n + j] == 1) {
                    ops.append(.delete(oldIdx: head + i, line: oldLines[head + i]))
                    i += 1
                } else {
                    ops.append(.insert(newIdx: head + j, line: newLines[head + j]))
                    j += 1
                }
            }
        } else {
            // Bounded fallback for very large diverging files
            for i in 0..<oldMidCount {
                ops.append(.delete(oldIdx: head + i, line: oldLines[head + i]))
            }
            for j in 0..<newMidCount {
                ops.append(.insert(newIdx: head + j, line: newLines[head + j]))
            }
        }

        if tail > 0 {
            let oldTailStart = oldLines.count - tail
            let newTailStart = newLines.count - tail
            for k in 0..<tail {
                ops.append(.equal(oldIdx: oldTailStart + k, newIdx: newTailStart + k, line: oldLines[oldTailStart + k]))
            }
        }

        return ops
    }
}

// MARK: - 9. Smart Multi-Model Router (Business-Isolated Guard)
