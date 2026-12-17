import Foundation

/// Protects local secrets (`.env`, private keys, certificates, credentials) from being
/// silently injected into cloud AI prompts via `@mentions`, active-file readers, or CLI directory scans.
public enum AgentContextSecretGuard {
    private static let safeEnvSuffixes: Set<String> = [
        ".env.example", ".env.sample", ".env.template", ".env.dist"
    ]

    private static let exactSensitiveNames: Set<String> = [
        ".env", "credentials.json", "secrets.json", "secrets.yml", "secrets.yaml",
        ".npmrc", ".pypirc", ".netrc", "service-account.json", "serviceaccount.json",
        "google-services.json", "googleservice-info.plist", "auth.json", ".htpasswd"
    ]

    private static let sensitiveExtensions: Set<String> = [
        "pem", "key", "p12", "pfx", "p8", "jks", "keystore",
        "mobileprovision", "provisionprofile", "kdbx", "ovpn"
    ]

    private static let sensitiveKeyPrefixes: [String] = [
        "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"
    ]

    private static let protectedSegments: Set<String> = [
        ".git", ".git-credentials", ".3012meta", ".3012", ".3012vault",
        ".3012baseline.json", ".3012deleted.json"
    ]

    public static func normalizedSegment(_ raw: Substring) -> String {
        var clean = raw.lowercased()
        while clean.hasSuffix(".") || clean.hasSuffix(" ") {
            clean.removeLast()
        }
        return clean
    }

    public static func isProtectedSegment(_ normalizedSegment: String) -> Bool {
        protectedSegments.contains(normalizedSegment)
    }

    public static func hasProtectedSegment(_ rawPath: String) -> Bool {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        for part in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            if protectedSegments.contains(normalizedSegment(part)) {
                return true
            }
        }
        return false
    }

    /// Exact user-facing IDE config paths inside `.3012/` that are legitimately
    /// created/edited through Marketplace Skills and Code Walkthrough checkpoints:
    /// `.3012/walkthrough.json` and `.3012/skills/<non-hidden>.md`.
    /// All other `.3012/` paths (e.g. `.3012/sync-backups/...`, trailing-dot `.3012./...`,
    /// nested subdirs, or non-`.md` files) remain strictly blocked.
    public static func isAllowedUserDot3012Path(rawSegments: [Substring], requireRoot: Bool = true) -> Bool {
        let dotIdx: Int
        if requireRoot {
            guard rawSegments.first == ".3012" else { return false }
            dotIdx = 0
        } else {
            guard let foundIdx = rawSegments.firstIndex(where: { normalizedSegment($0) == ".3012" }),
                  rawSegments[foundIdx] == ".3012" else {
                return false
            }
            dotIdx = foundIdx
        }
        let suffix = Array(rawSegments[dotIdx...])
        if suffix.dropFirst().contains(where: { normalizedSegment($0) == ".3012" }) {
            return false
        }
        if suffix.count == 2, suffix[1] == "walkthrough.json" {
            return true
        }
        if suffix.count == 3, suffix[1] == "skills" {
            let name = String(suffix[2])
            let lower = name.lowercased()
            return name.trimmingCharacters(in: .whitespacesAndNewlines) == name
                && !name.hasPrefix(".")
                && lower.hasSuffix(".md")
                && name.count > 3
                && !name.contains(":")
                && name.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
        }
        return false
    }

    public static func isSensitivePath(_ rawPath: String) -> Bool {
        let slashNormalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        let isAbsolute = slashNormalized.trimmingCharacters(in: .whitespaces).hasPrefix("/")
        let normalized = slashNormalized.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !normalized.isEmpty else { return false }

        let rawSegments = normalized.split(separator: "/", omittingEmptySubsequences: true)
        let components = rawSegments.map { normalizedSegment($0) }
        guard let fileName = components.last, !fileName.isEmpty else { return false }

        let allowDot3012 = isAllowedUserDot3012Path(rawSegments: rawSegments, requireRoot: !isAbsolute)
        if components.contains(where: { protectedSegments.contains($0) && !($0 == ".3012" && allowDot3012) }) {
            return true
        }
        if safeEnvSuffixes.contains(fileName) {
            return false
        }
        if components.contains(".ssh") || components.contains(".aws") {
            return !fileName.hasSuffix(".pub")
        }
        if exactSensitiveNames.contains(fileName) {
            return true
        }
        if fileName.hasPrefix(".env.") {
            return true
        }
        if !fileName.hasSuffix(".pub") {
            for prefix in sensitiveKeyPrefixes {
                if fileName == prefix || fileName.hasPrefix(prefix + ".") {
                    return true
                }
            }
        }
        if let dotIdx = fileName.lastIndex(of: ".") {
            let ext = String(fileName[fileName.index(after: dotIdx)...])
            if sensitiveExtensions.contains(ext) {
                return true
            }
        }
        return false
    }
}

/// Pure-Swift `<file_patch path="...">` SEARCH/REPLACE parser and applicator.
/// Safe by design: refuses ambiguous (>1 match) or missing (0 match) hunks instead of corrupting files.
public enum AgentFilePatchEngine {
    public struct SearchReplaceHunk: Equatable, Sendable {
        public let search: String
        public let replace: String

        public init(search: String, replace: String) {
            self.search = search
            self.replace = replace
        }
    }

    public enum PatchApplyResult: Equatable, Sendable {
        case applied(String)
        case failed(String)
    }

    public struct ExtractedPatch: Equatable, Sendable {
        public let path: String
        public let oldContent: String
        public let newContent: String

        public init(path: String, oldContent: String, newContent: String) {
            self.path = path
            self.oldContent = oldContent
            self.newContent = newContent
        }
    }

    public struct PatchFailure: Equatable, Sendable {
        public let path: String
        public let reason: String

        public init(path: String, reason: String) {
            self.path = path
            self.reason = reason
        }
    }

    public static func isSafeRelativePath(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else {
            return false
        }
        let cleaned = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        let allowDot3012 = AgentContextSecretGuard.isAllowedUserDot3012Path(rawSegments: parts, requireRoot: true)
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                return false
            }
            let norm = AgentContextSecretGuard.normalizedSegment(part)
            if norm.isEmpty || (AgentContextSecretGuard.isProtectedSegment(norm) && !(norm == ".3012" && allowDot3012)) {
                return false
            }
        }
        return true
    }

    public static func parseHunks(from rawBody: String) -> [SearchReplaceHunk] {
        var normalized = rawBody.replacingOccurrences(of: "\r\n", with: "\n")
        // Unwrap accidental markdown code fence wrapping the patch block
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            var fenceLines = trimmed.components(separatedBy: "\n")
            if fenceLines.first?.hasPrefix("```") == true { fenceLines.removeFirst() }
            if fenceLines.last?.trimmingCharacters(in: .whitespaces) == "```" { fenceLines.removeLast() }
            normalized = fenceLines.joined(separator: "\n")
        }

        let lines = normalized.components(separatedBy: "\n")
        var hunks: [SearchReplaceHunk] = []
        var idx = 0
        while idx < lines.count {
            let line = lines[idx].trimmingCharacters(in: .whitespaces)
            if line == "<<<<<<< SEARCH" || line == "<<<<<<<" {
                idx += 1
                var searchLines: [String] = []
                var foundSep = false
                while idx < lines.count {
                    if lines[idx].trimmingCharacters(in: .whitespaces) == "=======" {
                        foundSep = true
                        idx += 1
                        break
                    }
                    searchLines.append(lines[idx])
                    idx += 1
                }
                guard foundSep else { break }

                var replaceLines: [String] = []
                var foundEnd = false
                while idx < lines.count {
                    let marker = lines[idx].trimmingCharacters(in: .whitespaces)
                    if marker == ">>>>>>> REPLACE" || marker == ">>>>>>>" {
                        foundEnd = true
                        idx += 1
                        break
                    }
                    replaceLines.append(lines[idx])
                    idx += 1
                }
                guard foundEnd else { break }
                hunks.append(SearchReplaceHunk(
                    search: searchLines.joined(separator: "\n"),
                    replace: replaceLines.joined(separator: "\n")
                ))
            } else {
                idx += 1
            }
        }
        return hunks
    }

    public static func apply(hunks: [SearchReplaceHunk], to original: String) -> PatchApplyResult {
        guard !hunks.isEmpty else {
            return .failed("No valid SEARCH/REPLACE hunks found.")
        }
        let usesCRLF = original.contains("\r\n") && !original.replacingOccurrences(of: "\r\n", with: "").contains("\n")
        var current = original.replacingOccurrences(of: "\r\n", with: "\n")

        for (index, hunk) in hunks.enumerated() {
            let search = hunk.search.replacingOccurrences(of: "\r\n", with: "\n")
            let replace = hunk.replace.replacingOccurrences(of: "\r\n", with: "\n")
            guard !search.isEmpty else {
                return .failed("Hunk #\(index + 1) has an empty SEARCH block.")
            }

            // 1. Exact substring match (must be unique)
            let exactRanges = allRanges(of: search, in: current)
            if exactRanges.count == 1 {
                let effectiveRange = rangeForExactReplacement(
                    matchedRange: exactRanges[0],
                    search: search,
                    replace: replace,
                    in: current
                )
                current.replaceSubrange(effectiveRange, with: replace)
                continue
            }
            if exactRanges.count > 1 {
                return .failed("Hunk #\(index + 1) matched \(exactRanges.count) locations; add more context lines.")
            }

            // 2. Whitespace-trimmed line match fallback (still requires strict uniqueness)
            let curLines = current.components(separatedBy: "\n")
            let searchLines = search.components(separatedBy: "\n")
            let trimmedSearch = searchLines.map { $0.trimmingCharacters(in: .whitespaces) }
            guard searchLines.count <= curLines.count else {
                let hint = closestMatchDiagnostic(curLines: curLines, searchLines: searchLines) ?? ""
                return .failed("Hunk #\(index + 1) SEARCH block not found in file.\(hint)")
            }

            var matchStarts: [Int] = []
            for start in 0...(curLines.count - searchLines.count) {
                var allEqual = true
                for offset in 0..<searchLines.count {
                    if curLines[start + offset].trimmingCharacters(in: .whitespaces) != trimmedSearch[offset] {
                        allEqual = false
                        break
                    }
                }
                if allEqual {
                    matchStarts.append(start)
                }
            }

            if matchStarts.count == 1 {
                let start = matchStarts[0]
                let matchedLines = Array(curLines[start..<(start + searchLines.count)])
                let replacementLines = adjustedReplacementLines(
                    replace: replace,
                    searchLines: searchLines,
                    matchedLines: matchedLines
                )
                var updated = curLines
                updated.replaceSubrange(start..<(start + searchLines.count), with: replacementLines)
                current = updated.joined(separator: "\n")
                continue
            }
            if matchStarts.count > 1 {
                return .failed("Hunk #\(index + 1) matched \(matchStarts.count) locations (trimmed); add more context lines.")
            }

            // 3. Stage-3 fuzzy line-match fallback (>= 3 non-empty lines, >= 90% similarity, strictly unique)
            let fuzzyStarts = findFuzzyLineMatchStarts(
                curLines: curLines,
                searchLines: searchLines,
                minSimilarity: 0.90,
                minNonEmptyLines: 3
            )
            if fuzzyStarts.count == 1 {
                let start = fuzzyStarts[0]
                let matchedLines = Array(curLines[start..<(start + searchLines.count)])
                let replacementLines = adjustedReplacementLines(
                    replace: replace,
                    searchLines: searchLines,
                    matchedLines: matchedLines
                )
                var updated = curLines
                updated.replaceSubrange(start..<(start + searchLines.count), with: replacementLines)
                current = updated.joined(separator: "\n")
            } else if fuzzyStarts.count > 1 {
                return .failed("Hunk #\(index + 1) matched \(fuzzyStarts.count) locations (fuzzy); add more context lines.")
            } else {
                let hint = closestMatchDiagnostic(curLines: curLines, searchLines: searchLines) ?? ""
                return .failed("Hunk #\(index + 1) SEARCH block not found in file.\(hint)")
            }
        }

        let finalOutput = usesCRLF ? current.replacingOccurrences(of: "\n", with: "\r\n") : current
        return .applied(finalOutput)
    }

    public static func extractAndApplyPatches(
        in rawText: String,
        existingFileReader: (String) -> String?
    ) -> (text: String, patches: [ExtractedPatch], failures: [PatchFailure]) {
        let pattern = #"<file_patch\b[^>]*path\s*=\s*["']([^"']+)["'][^>]*>[ \t]*(?:\r?\n)?([\s\S]*?)(?:\r?\n[ \t]*)?</file_patch>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return (rawText, [], [])
        }
        let nsText = rawText as NSString
        let matches = regex.matches(in: rawText, options: [], range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else {
            return (rawText, [], [])
        }

        // Process forward so sequential patches targeting the same file compose cleanly.
        var workingContents: [String: String] = [:]
        var originalContents: [String: String] = [:]
        var orderedPaths: [String] = []
        var failures: [PatchFailure] = []
        var replacementNotes: [(NSRange, String)] = []

        for match in matches {
            let rawPath = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedPath = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
            guard isSafeRelativePath(normalizedPath) else {
                failures.append(PatchFailure(path: rawPath, reason: "Unsafe relative path rejected."))
                replacementNotes.append((match.range, "\n*Bỏ qua patch không hợp lệ cho `\(rawPath)`*\n"))
                continue
            }
            guard !AgentContextSecretGuard.isSensitivePath(normalizedPath) else {
                failures.append(PatchFailure(path: rawPath, reason: "Sensitive or protected path rejected."))
                replacementNotes.append((match.range, "\n*Bỏ qua patch file nhạy cảm `\(rawPath)`*\n"))
                continue
            }
            let body = nsText.substring(with: match.range(at: 2))
            let hunks = parseHunks(from: body)
            guard !hunks.isEmpty else {
                failures.append(PatchFailure(path: normalizedPath, reason: "No SEARCH/REPLACE hunks found."))
                replacementNotes.append((match.range, "\n*Patch cho `\(normalizedPath)` không đúng định dạng SEARCH/REPLACE*\n"))
                continue
            }

            let baseContent: String
            if let existingWorking = workingContents[normalizedPath] {
                baseContent = existingWorking
            } else if let disk = existingFileReader(normalizedPath) {
                originalContents[normalizedPath] = disk
                baseContent = disk
            } else {
                failures.append(PatchFailure(path: normalizedPath, reason: "Target file does not exist for <file_patch>; use <file_edit> to create new files."))
                replacementNotes.append((match.range, "\n*Không thể patch file mới `\(normalizedPath)` (cần `<file_edit>`)*\n"))
                continue
            }

            switch apply(hunks: hunks, to: baseContent) {
            case .applied(let updated):
                workingContents[normalizedPath] = updated
                if !orderedPaths.contains(normalizedPath) {
                    orderedPaths.append(normalizedPath)
                }
                replacementNotes.append((match.range, "\n*Đề xuất patch file `\(normalizedPath)` (\(hunks.count) khối thay đổi — xem bảng Diff bên dưới)*\n"))
            case .failed(let reason):
                failures.append(PatchFailure(path: normalizedPath, reason: reason))
                replacementNotes.append((match.range, "\n*Patch cho `\(normalizedPath)` chưa khớp: \(reason)*\n"))
            }
        }

        var stripped = rawText
        for (nsRange, note) in replacementNotes.reversed() {
            if let swiftRange = Range(nsRange, in: stripped) {
                stripped.replaceSubrange(swiftRange, with: note)
            }
        }

        let patches: [ExtractedPatch] = orderedPaths.compactMap { path in
            guard let old = originalContents[path], let updated = workingContents[path] else { return nil }
            return ExtractedPatch(path: path, oldContent: old, newContent: updated)
        }
        return (stripped, patches, failures)
    }

    private static func allRanges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
    }

    private static func rangeForExactReplacement(
        matchedRange: Range<String.Index>,
        search: String,
        replace: String,
        in current: String
    ) -> Range<String.Index> {
        guard replace.isEmpty, !search.hasSuffix("\n") else {
            return matchedRange
        }
        let startsAtLineStart = matchedRange.lowerBound == current.startIndex
            || current[current.index(before: matchedRange.lowerBound)] == "\n"
        let endsAtLineEnd = matchedRange.upperBound == current.endIndex
            || current[matchedRange.upperBound] == "\n"
        guard startsAtLineStart && endsAtLineEnd else {
            return matchedRange
        }
        if matchedRange.upperBound < current.endIndex && current[matchedRange.upperBound] == "\n" {
            return matchedRange.lowerBound..<current.index(after: matchedRange.upperBound)
        }
        if matchedRange.lowerBound > current.startIndex {
            return current.index(before: matchedRange.lowerBound)..<matchedRange.upperBound
        }
        return matchedRange
    }

    private static func leadingIndentation(of line: String) -> String {
        var prefix = ""
        for ch in line {
            if ch == " " || ch == "\t" {
                prefix.append(ch)
            } else {
                break
            }
        }
        return prefix
    }

    private static func adjustedReplacementLines(
        replace: String,
        searchLines: [String],
        matchedLines: [String]
    ) -> [String] {
        guard !replace.isEmpty else { return [] }
        let rawLines = replace.components(separatedBy: "\n")

        var origIndent: String?
        var searchIndent: String?
        let pairCount = min(searchLines.count, matchedLines.count)
        for idx in 0..<pairCount {
            if !searchLines[idx].trimmingCharacters(in: .whitespaces).isEmpty,
               !matchedLines[idx].trimmingCharacters(in: .whitespaces).isEmpty {
                origIndent = leadingIndentation(of: matchedLines[idx])
                searchIndent = leadingIndentation(of: searchLines[idx])
                break
            }
        }
        if origIndent == nil {
            origIndent = matchedLines
                .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
                .map(leadingIndentation)
        }
        if searchIndent == nil {
            searchIndent = searchLines
                .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
                .map(leadingIndentation)
        }

        guard let originalPrefix = origIndent,
              let searchPrefix = searchIndent,
              originalPrefix != searchPrefix else {
            return rawLines
        }

        if originalPrefix.hasPrefix(searchPrefix) {
            let extraIndent = String(originalPrefix.dropFirst(searchPrefix.count))
            return rawLines.map { line in
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    return ""
                }
                return extraIndent + line
            }
        }

        if searchPrefix.hasPrefix(originalPrefix) {
            let excessIndent = String(searchPrefix.dropFirst(originalPrefix.count))
            return rawLines.map { line in
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    return ""
                }
                if line.hasPrefix(excessIndent) {
                    return String(line.dropFirst(excessIndent.count))
                }
                var dropCount = 0
                for ch in line {
                    if dropCount < excessIndent.count && (ch == " " || ch == "\t") {
                        dropCount += 1
                    } else {
                        break
                    }
                }
                return String(line.dropFirst(dropCount))
            }
        }

        return rawLines.map { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                return ""
            }
            if !searchPrefix.isEmpty && line.hasPrefix(searchPrefix) {
                return originalPrefix + String(line.dropFirst(searchPrefix.count))
            }
            return line
        }
    }

    private static func normalizeLineForFuzzy(_ line: String) -> String {
        line
            .trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func boundedEditDistance(_ a: [Character], _ b: [Character], maxDistance: Int) -> Int {
        if a == b { return 0 }
        let m = a.count
        let n = b.count
        if abs(m - n) > maxDistance { return maxDistance + 1 }
        if m == 0 { return n }
        if n == 0 { return m }

        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            var rowMin = curr[0]
            let ai = a[i - 1]
            for j in 1...n {
                let cost = (ai == b[j - 1]) ? 0 : 1
                let del = prev[j] + 1
                let ins = curr[j - 1] + 1
                let sub = prev[j - 1] + cost
                let val = min(del, min(ins, sub))
                curr[j] = val
                if val < rowMin { rowMin = val }
            }
            if rowMin > maxDistance {
                return maxDistance + 1
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }

    private static func findFuzzyLineMatchStarts(
        curLines: [String],
        searchLines: [String],
        minSimilarity: Double = 0.90,
        minNonEmptyLines: Int = 3
    ) -> [Int] {
        guard searchLines.count <= curLines.count else { return [] }
        let normSearch = searchLines.map(normalizeLineForFuzzy)
        let nonEmptyCount = normSearch.filter { !$0.isEmpty }.count
        guard nonEmptyCount >= minNonEmptyLines else { return [] }

        let normCur = curLines.map(normalizeLineForFuzzy)
        let searchChars = normSearch.map(Array.init)
        let curChars = normCur.map(Array.init)

        var matchedStarts: [Int] = []
        let maxStart = curLines.count - searchLines.count
        for start in 0...maxStart {
            var totalMaxChars = 0
            for offset in 0..<searchLines.count {
                totalMaxChars += max(curChars[start + offset].count, searchChars[offset].count)
            }
            guard totalMaxChars > 0 else { continue }
            let maxAllowedDistance = Int((Double(totalMaxChars) * (1.0 - minSimilarity) + 1e-9).rounded(.down))

            var totalDistance = 0
            var matchedNonEmptyLines = 0
            var failed = false
            for offset in 0..<searchLines.count {
                let a = curChars[start + offset]
                let b = searchChars[offset]
                let lineMax = max(a.count, b.count)
                if a == b {
                    if !b.isEmpty { matchedNonEmptyLines += 1 }
                    continue
                }
                if a.isEmpty || b.isEmpty {
                    totalDistance += lineMax
                    if totalDistance > maxAllowedDistance {
                        failed = true
                        break
                    }
                    continue
                }
                let remainingBudget = maxAllowedDistance - totalDistance
                if abs(a.count - b.count) > remainingBudget {
                    failed = true
                    break
                }
                let dist: Int
                if lineMax > 2000 {
                    dist = remainingBudget + 1
                } else {
                    dist = boundedEditDistance(a, b, maxDistance: remainingBudget)
                }
                totalDistance += dist
                if totalDistance > maxAllowedDistance {
                    failed = true
                    break
                }
                let lineSim = 1.0 - (Double(dist) / Double(max(1, lineMax)))
                if !b.isEmpty && lineSim >= 0.75 {
                    matchedNonEmptyLines += 1
                }
            }
            if failed { continue }
            let similarity = 1.0 - (Double(totalDistance) / Double(totalMaxChars))
            if similarity >= minSimilarity && matchedNonEmptyLines >= minNonEmptyLines {
                matchedStarts.append(start)
            }
        }
        return matchedStarts
    }

    private static func tokenSet(for line: String) -> Set<String> {
        let lower = line.lowercased()
        var tokens: Set<String> = []
        var current = ""
        for scalar in lower.unicodeScalars {
            let isWord = (scalar.value >= 97 && scalar.value <= 122)
                || (scalar.value >= 48 && scalar.value <= 57)
                || scalar == "_"
            if isWord {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.insert(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.insert(current)
        }
        return tokens
    }

    private static func closestMatchDiagnostic(curLines: [String], searchLines: [String]) -> String? {
        guard !curLines.isEmpty, !searchLines.isEmpty else { return nil }
        let normSearch = searchLines.map(normalizeLineForFuzzy).filter { !$0.isEmpty }
        guard !normSearch.isEmpty else { return nil }

        // Keep diagnostic search fast on huge files
        let scanCount = min(curLines.count, 4000)
        let windowSize = min(max(1, searchLines.count), scanCount)
        let searchTokenBag = normSearch.reduce(into: Set<String>()) { $0.formUnion(tokenSet(for: $1)) }
        guard !searchTokenBag.isEmpty else { return nil }

        let normCur = (0..<scanCount).map { normalizeLineForFuzzy(curLines[$0]) }
        let curTokens = normCur.map(tokenSet(for:))

        var bestStart = 0
        var bestScore = 0.0
        let maxStart = max(0, scanCount - windowSize)
        for start in 0...maxStart {
            var windowTokens: Set<String> = []
            var exactNormHits = 0
            for offset in 0..<windowSize {
                windowTokens.formUnion(curTokens[start + offset])
                if offset < normSearch.count && normCur[start + offset] == normSearch[offset] {
                    exactNormHits += 1
                }
            }
            let intersectionCount = searchTokenBag.intersection(windowTokens).count
            let unionCount = max(1, searchTokenBag.union(windowTokens).count)
            let jaccard = Double(intersectionCount) / Double(unionCount)
            let lineBonus = Double(exactNormHits) / Double(max(1, normSearch.count))
            let combined = (jaccard * 0.65) + (lineBonus * 0.35)
            if combined > bestScore {
                bestScore = combined
                bestStart = start
            }
        }

        guard bestScore >= 0.32 else { return nil }
        let pct = min(99, max(32, Int((bestScore * 100.0).rounded())))
        let previewCount = min(windowSize, 12)
        let endLine = min(curLines.count, bestStart + previewCount)
        var snippetLines: [String] = []
        var totalChars = 0
        for idx in bestStart..<endLine {
            let formatted = "\(idx + 1): \(curLines[idx])"
            if totalChars + formatted.count > 900 && !snippetLines.isEmpty { break }
            snippetLines.append(formatted)
            totalChars += formatted.count + 1
        }
        guard !snippetLines.isEmpty else { return nil }
        let rangeEnd = bestStart + windowSize
        return "\nClosest match at lines \(bestStart + 1)-\(rangeEnd) (~\(pct)% similar):\n" + snippetLines.joined(separator: "\n")
    }
}
