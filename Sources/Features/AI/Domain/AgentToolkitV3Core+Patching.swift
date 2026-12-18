import Foundation

extension AgentToolkitV3Core {
    // MARK: Unified Diff Application (Atomic Fail-Safe)

    private struct ParsedDiffHunk {
        let header: String
        let oldStart: Int
        let oldCount: Int
        let newStart: Int
        let newCount: Int
        let expectedOldLines: [String]
        let replacementNewLines: [String]
    }

    public static func applyUnifiedDiff(original: String, diffText: String) -> UnifiedDiffApplyResult {
        let usesCRLF = original.contains("\r\n")
        let lineEnding = usesCRLF ? "\r\n" : "\n"
        let hadTrailingNewline = original.hasSuffix("\n") || original.hasSuffix("\r\n")

        let normalizedOriginal = original.replacingOccurrences(of: "\r\n", with: "\n")
        var workingLines: [String]
        if normalizedOriginal.isEmpty {
            workingLines = []
        } else {
            var split = normalizedOriginal.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if hadTrailingNewline, let last = split.last, last.isEmpty {
                split.removeLast()
            }
            workingLines = split
        }

        let hunks = parseUnifiedDiffHunks(diffText)
        guard !hunks.isEmpty else {
            return UnifiedDiffApplyResult(
                updatedContent: original,
                appliedHunks: 0,
                failedHunks: 1,
                errorSummary: "No valid unified diff hunks (@@ -old +new @@) found."
            )
        }

        let maxFuzzyRadius = 40
        let wideFuzzyRadius = 200
        var lineOffset = 0
        var matchedCount = 0
        var failedCount = 0
        var errors: [String] = []

        for (index, hunk) in hunks.enumerated() {
            let hunkNumber = index + 1
            guard (0...1_000_000).contains(hunk.oldStart),
                  (0...1_000_000).contains(hunk.newStart) else {
                failedCount += 1
                errors.append("Hunk #\(hunkNumber) (\(hunk.header)) line number is out of safe bounds.")
                continue
            }

            if hunk.expectedOldLines.isEmpty {
                // Pure insertion hunk (e.g. @@ -0,0 +1,3 @@ or @@ -5,0 +6,2 @@)
                let (insertAt, insertOverflow) = hunk.oldStart.addingReportingOverflow(lineOffset)
                if !insertOverflow && insertAt >= 0 && insertAt <= workingLines.count {
                    workingLines.insert(contentsOf: hunk.replacementNewLines, at: insertAt)
                    let (nextOffset, offsetOverflow) = lineOffset.addingReportingOverflow(hunk.replacementNewLines.count)
                    lineOffset = offsetOverflow ? 1_000_000 : max(-1_000_000, min(1_000_000, nextOffset))
                    matchedCount += 1
                } else {
                    failedCount += 1
                    errors.append("Hunk #\(hunkNumber) (\(hunk.header)) insertion line is out of range.")
                }
                continue
            }

            let expectedBase = max(0, min(1_000_000, hunk.oldStart - 1))
            let (rawExpectedIndex, expectedOverflow) = expectedBase.addingReportingOverflow(lineOffset)
            guard !expectedOverflow else {
                failedCount += 1
                errors.append("Hunk #\(hunkNumber) (\(hunk.header)) expected line is out of range.")
                continue
            }
            let expectedIndex = max(0, min(1_000_000, rawExpectedIndex))
            let oldLen = hunk.expectedOldLines.count

            guard oldLen <= workingLines.count else {
                failedCount += 1
                errors.append("Hunk #\(hunkNumber) (\(hunk.header)) expects \(oldLen) lines but target has only \(workingLines.count).")
                continue
            }

            let maxStart = workingLines.count - oldLen

            func matchesExact(at start: Int) -> Bool {
                guard start >= 0 && start <= maxStart else { return false }
                for offset in 0..<oldLen {
                    if workingLines[start + offset] != hunk.expectedOldLines[offset] {
                        return false
                    }
                }
                return true
            }

            func matchesTrimmed(at start: Int) -> Bool {
                guard start >= 0 && start <= maxStart else { return false }
                for offset in 0..<oldLen {
                    let a = workingLines[start + offset].trimmingCharacters(in: .whitespaces)
                    let b = hunk.expectedOldLines[offset].trimmingCharacters(in: .whitespaces)
                    if a != b {
                        return false
                    }
                }
                return true
            }

            var alignedStart: Int? = nil

            // 1. Exact alignment at expected line
            if matchesExact(at: expectedIndex) {
                alignedStart = expectedIndex
            } else {
                // 2. Staged exact fuzzy search: ±40 first, then ±200 (closest distance first)
                for radius in [maxFuzzyRadius, wideFuzzyRadius] where alignedStart == nil {
                    let prevStart = (radius == maxFuzzyRadius) ? 1 : (maxFuzzyRadius + 1)
                    if prevStart <= radius {
                        for delta in prevStart...radius {
                            let earlier = expectedIndex - delta
                            if earlier >= 0 && matchesExact(at: earlier) {
                                alignedStart = earlier
                                break
                            }
                            let later = expectedIndex + delta
                            if later <= maxStart && matchesExact(at: later) {
                                alignedStart = later
                                break
                            }
                        }
                    }
                }
            }

            // 2b. Full-file exact fallback ONLY if strictly unique (handles severely drifted hunk headers)
            if alignedStart == nil && workingLines.count <= 8000 {
                var fullExactCandidates: [Int] = []
                for candidate in 0...maxStart {
                    if matchesExact(at: candidate) {
                        fullExactCandidates.append(candidate)
                        if fullExactCandidates.count > 1 { break }
                    }
                }
                if fullExactCandidates.count == 1 {
                    alignedStart = fullExactCandidates[0]
                }
            }

            // 3. Whitespace-trimmed fallback within ±40, then ±200 ONLY if unique
            if alignedStart == nil {
                var ambiguousRadius: Int? = nil
                var ambiguousCount = 0
                for radius in [maxFuzzyRadius, wideFuzzyRadius] where alignedStart == nil {
                    let searchLow = max(0, expectedIndex - radius)
                    let searchHigh = min(maxStart, expectedIndex + radius)
                    var trimmedCandidates: [Int] = []
                    if searchLow <= searchHigh {
                        for candidate in searchLow...searchHigh {
                            if matchesTrimmed(at: candidate) {
                                trimmedCandidates.append(candidate)
                            }
                        }
                    }
                    if trimmedCandidates.count == 1 {
                        alignedStart = trimmedCandidates[0]
                    } else if trimmedCandidates.count > 1 {
                        ambiguousRadius = radius
                        ambiguousCount = trimmedCandidates.count
                        break
                    }
                }
                if let ambRadius = ambiguousRadius {
                    failedCount += 1
                    errors.append("Hunk #\(hunkNumber) (\(hunk.header)) had \(ambiguousCount) ambiguous whitespace-trimmed matches within ±\(ambRadius) lines.")
                    continue
                }
            }

            guard let start = alignedStart else {
                failedCount += 1
                let previewStart = max(0, min(workingLines.count - 1, expectedIndex - 2))
                let previewEnd = min(workingLines.count, previewStart + min(8, max(3, oldLen + 2)))
                let aroundLines = (previewStart..<previewEnd).map { "\($0 + 1): \(workingLines[$0])" }.joined(separator: "\n")
                let snippetSuffix = aroundLines.isEmpty ? "" : "\nActual lines around line \(expectedIndex + 1):\n\(aroundLines)"
                errors.append("Hunk #\(hunkNumber) (\(hunk.header)) failed to align around expected line \(expectedIndex + 1).\(snippetSuffix)")
                continue
            }

            workingLines.replaceSubrange(start..<(start + oldLen), with: hunk.replacementNewLines)
            let rawNewOffset = (start - expectedBase) + (hunk.replacementNewLines.count - oldLen)
            lineOffset = max(-1_000_000, min(1_000_000, rawNewOffset))
            matchedCount += 1
        }

        // Atomic fail-safe: if ANY hunk failed, return original untouched!
        if failedCount > 0 {
            return UnifiedDiffApplyResult(
                updatedContent: original,
                appliedHunks: 0,
                failedHunks: failedCount,
                errorSummary: errors.joined(separator: " | ")
            )
        }

        let rejoined: String
        if workingLines.isEmpty {
            rejoined = ""
        } else {
            rejoined = workingLines.joined(separator: lineEnding) + (hadTrailingNewline ? lineEnding : "")
        }

        return UnifiedDiffApplyResult(
            updatedContent: rejoined,
            appliedHunks: matchedCount,
            failedHunks: 0,
            errorSummary: nil
        )
    }

    private static func parseUnifiedDiffHunks(_ diffText: String) -> [ParsedDiffHunk] {
        let lines = splitLinesNormalized(diffText)
        guard let hunkHeaderRegex = try? NSRegularExpression(
            pattern: #"^@@\s*-(\d+)(?:,(\d+))?\s+\+(\d+)(?:,(\d+))?\s*@@"#,
            options: []
        ) else {
            return []
        }

        var hunks: [ParsedDiffHunk] = []
        var idx = 0

        while idx < lines.count {
            let line = lines[idx]
            guard let groups = firstRegexMatchGroups(hunkHeaderRegex, in: line), groups.count >= 5,
                  let oldStart = Int(groups[1]),
                  let newStart = Int(groups[3]),
                  (0...1_000_000).contains(oldStart),
                  (0...1_000_000).contains(newStart) else {
                idx += 1
                continue
            }

            let rawOldCount = groups[2].isEmpty ? 1 : (Int(groups[2]) ?? -1)
            let rawNewCount = groups[4].isEmpty ? 1 : (Int(groups[4]) ?? -1)
            guard (0...1_000_000).contains(rawOldCount),
                  (0...1_000_000).contains(rawNewCount) else {
                idx += 1
                continue
            }
            let oldCount = rawOldCount
            let newCount = rawNewCount
            let header = groups[0]

            var expectedOld: [String] = []
            var replacementNew: [String] = []
            var oldSeen = 0
            var newSeen = 0

            idx += 1
            while idx < lines.count {
                let bodyLine = lines[idx]
                if bodyLine.hasPrefix("@@ ") || bodyLine.hasPrefix("@@-") || bodyLine.hasPrefix("diff --git ") || bodyLine.hasPrefix("```") {
                    break
                }
                if oldSeen >= oldCount && newSeen >= newCount {
                    if bodyLine.hasPrefix("--- ") || bodyLine.hasPrefix("+++ ") || bodyLine.isEmpty {
                        break
                    }
                }

                if bodyLine.hasPrefix(" ") {
                    let content = String(bodyLine.dropFirst())
                    expectedOld.append(content)
                    replacementNew.append(content)
                    oldSeen += 1
                    newSeen += 1
                } else if bodyLine.hasPrefix("-") {
                    // Guard against a file header `--- a/foo` after hunk lines are exhausted
                    if bodyLine.hasPrefix("--- ") && oldSeen >= oldCount && newSeen >= newCount {
                        break
                    }
                    expectedOld.append(String(bodyLine.dropFirst()))
                    oldSeen += 1
                } else if bodyLine.hasPrefix("+") {
                    if bodyLine.hasPrefix("+++ ") && oldSeen >= oldCount && newSeen >= newCount {
                        break
                    }
                    replacementNew.append(String(bodyLine.dropFirst()))
                    newSeen += 1
                } else if bodyLine.hasPrefix("\\") {
                    // `\ No newline at end of file` metadata marker
                } else if bodyLine.isEmpty && (oldSeen < oldCount || newSeen < newCount) {
                    // Blank context line whose leading space was trimmed
                    expectedOld.append("")
                    replacementNew.append("")
                    oldSeen += 1
                    newSeen += 1
                } else {
                    break
                }
                idx += 1
            }

            if !expectedOld.isEmpty || !replacementNew.isEmpty {
                hunks.append(
                    ParsedDiffHunk(
                        header: header,
                        oldStart: oldStart,
                        oldCount: oldCount,
                        newStart: newStart,
                        newCount: newCount,
                        expectedOldLines: expectedOld,
                        replacementNewLines: replacementNew
                    )
                )
            }
        }
        return hunks
    }

    // MARK: Batch Replace

    public static func batchReplace(
        files: [(path: String, content: String)],
        search: String,
        replacement: String,
        isRegex: Bool = false,
        glob: String? = nil,
        caseSensitive: Bool = true,
        maxFiles: Int = 40
    ) throws -> [BatchReplaceMatch] {
        guard !search.isEmpty else {
            throw NSError(
                domain: "AgentToolkitV3Core",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Search pattern must not be empty."]
            )
        }

        let regexOptions: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        let effectivePattern = isRegex ? search : NSRegularExpression.escapedPattern(for: search)
        let effectiveTemplate = isRegex ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
        let regex = try NSRegularExpression(pattern: effectivePattern, options: regexOptions)

        guard maxFiles > 0 else { return [] }

        let trimmedGlob = glob?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var results: [BatchReplaceMatch] = []

        for file in files {
            if !trimmedGlob.isEmpty && !matchGlob(file.path, pattern: trimmedGlob) {
                continue
            }

            let fullRange = NSRange(file.content.startIndex..<file.content.endIndex, in: file.content)
            let count = regex.numberOfMatches(in: file.content, options: [], range: fullRange)
            guard count > 0 else { continue }

            let updated = regex.stringByReplacingMatches(
                in: file.content,
                options: [],
                range: fullRange,
                withTemplate: effectiveTemplate
            )
            results.append(
                BatchReplaceMatch(
                    path: file.path,
                    replacementCount: count,
                    updatedContent: updated
                )
            )
            if results.count >= maxFiles {
                break
            }
        }
        return results
    }
}
