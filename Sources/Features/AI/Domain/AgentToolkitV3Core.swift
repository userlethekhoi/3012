import Foundation

// MARK: - 1. Reasoning Effort & Agent V3 Models

public enum AIReasoningEffort: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case fast
    case balanced
    case deep

    public var id: String { rawValue }

    public var openAIValue: String {
        switch self {
        case .fast: return "low"
        case .balanced: return "medium"
        case .deep: return "high"
        }
    }

    public var anthropicBudgetTokens: Int {
        switch self {
        case .fast: return 0
        case .balanced: return 4096
        case .deep: return 10240
        }
    }

    public var geminiThinkingBudget: Int {
        switch self {
        case .fast: return 0
        case .balanced: return 4096
        case .deep: return 12288
        }
    }

    public func localizedLabel(isVietnamese: Bool) -> String {
        switch self {
        case .fast: return isVietnamese ? "Nhanh" : "Fast"
        case .balanced: return isVietnamese ? "Cân bằng" : "Balanced"
        case .deep: return isVietnamese ? "Sâu" : "Deep"
        }
    }

    public var symbolName: String {
        switch self {
        case .fast: return "hare"
        case .balanced: return "slider.horizontal.3"
        case .deep: return "scope"
        }
    }
}

public struct AgentTodoItem: Identifiable, Codable, Equatable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case pending
        case inProgress = "in_progress"
        case done
    }

    public let id: String
    public var title: String
    public var status: Status

    public init(id: String, title: String, status: Status) {
        self.id = id
        self.title = title
        self.status = status
    }
}

public struct FileOutlineSymbol: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let kind: String
    public let name: String
    public let startLine: Int
    public let endLine: Int
    public let signature: String

    public init(
        id: String,
        kind: String,
        name: String,
        startLine: Int,
        endLine: Int,
        signature: String
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.startLine = startLine
        self.endLine = endLine
        self.signature = signature
    }
}

public struct GrepRegexHit: Equatable, Sendable {
    public let path: String
    public let line: Int
    public let matchedLine: String
    public let contextLines: [String]

    public init(
        path: String,
        line: Int,
        matchedLine: String,
        contextLines: [String]
    ) {
        self.path = path
        self.line = line
        self.matchedLine = matchedLine
        self.contextLines = contextLines
    }
}

public struct UnifiedDiffApplyResult: Equatable, Sendable {
    public let updatedContent: String
    public let appliedHunks: Int
    public let failedHunks: Int
    public let errorSummary: String?

    public init(
        updatedContent: String,
        appliedHunks: Int,
        failedHunks: Int,
        errorSummary: String?
    ) {
        self.updatedContent = updatedContent
        self.appliedHunks = appliedHunks
        self.failedHunks = failedHunks
        self.errorSummary = errorSummary
    }
}

public struct BatchReplaceMatch: Equatable, Sendable {
    public let path: String
    public let replacementCount: Int
    public let updatedContent: String

    public init(
        path: String,
        replacementCount: Int,
        updatedContent: String
    ) {
        self.path = path
        self.replacementCount = replacementCount
        self.updatedContent = updatedContent
    }
}

// MARK: - 2. Pure Foundation Toolkit V3 Core

public enum AgentToolkitV3Core {

    // MARK: Glob Matching

    public static func matchGlob(_ path: String, pattern: String) -> Bool {
        let normalizedPath = normalizeRelativePath(path)
        guard !normalizedPath.isEmpty else { return false }

        let fileName: String
        if let lastSlash = normalizedPath.lastIndex(of: "/") {
            fileName = String(normalizedPath[normalizedPath.index(after: lastSlash)...])
        } else {
            fileName = normalizedPath
        }

        let rawPatterns = pattern.split(separator: ",", omittingEmptySubsequences: true)
        guard !rawPatterns.isEmpty else { return false }

        for rawSubPattern in rawPatterns {
            let trimmed = String(rawSubPattern).trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedPattern = normalizeRelativePath(trimmed)
            guard !normalizedPattern.isEmpty else { continue }

            if !normalizedPattern.contains("/") {
                if matchSingleSegment(fileName, pattern: normalizedPattern) {
                    return true
                }
            } else {
                if matchPathPattern(normalizedPath, pattern: normalizedPattern) {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizeRelativePath(_ raw: String) -> String {
        var value = raw.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("./") {
            value = String(value.dropFirst(2))
        }
        while value.hasPrefix("/") {
            value.removeFirst()
        }
        return value
    }

    private static func matchPathPattern(_ path: String, pattern: String) -> Bool {
        let pathSegments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let patternSegments = pattern.split(separator: "/", omittingEmptySubsequences: false).map(String.init)

        let hasEmbeddedDoubleStar = patternSegments.contains { segment in
            segment.contains("**") && segment != "**"
        }
        if hasEmbeddedDoubleStar {
            return matchPathCharactersWithDoubleStar(Array(path), pattern: Array(pattern))
        }

        var pi = 0
        var si = 0
        var starIdx = -1
        var matchIdx = 0

        while si < pathSegments.count {
            if pi < patternSegments.count && patternSegments[pi] == "**" {
                starIdx = pi
                matchIdx = si
                pi += 1
            } else if pi < patternSegments.count && matchSingleSegment(pathSegments[si], pattern: patternSegments[pi]) {
                pi += 1
                si += 1
            } else if starIdx != -1 {
                pi = starIdx + 1
                matchIdx += 1
                si = matchIdx
            } else {
                return false
            }
        }

        while pi < patternSegments.count && patternSegments[pi] == "**" {
            pi += 1
        }
        return pi == patternSegments.count
    }

    private static func matchSingleSegment(_ text: String, pattern: String) -> Bool {
        let t = Array(text)
        let p = Array(pattern)
        var ti = 0
        var pi = 0
        var starIdx = -1
        var matchIdx = 0

        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) {
                ti += 1
                pi += 1
            } else if pi < p.count && p[pi] == "*" {
                starIdx = pi
                matchIdx = ti
                pi += 1
            } else if starIdx != -1 {
                pi = starIdx + 1
                matchIdx += 1
                ti = matchIdx
            } else {
                return false
            }
        }

        while pi < p.count && p[pi] == "*" {
            pi += 1
        }
        return pi == p.count
    }

    private static func matchPathCharactersWithDoubleStar(_ text: [Character], pattern: [Character]) -> Bool {
        enum Token {
            case literal(Character)
            case question
            case singleStar
            case doubleStar
        }

        var tokens: [Token] = []
        tokens.reserveCapacity(pattern.count)
        var idx = 0
        while idx < pattern.count {
            let ch = pattern[idx]
            if ch == "*" {
                if idx + 1 < pattern.count && pattern[idx + 1] == "*" {
                    while idx < pattern.count && pattern[idx] == "*" {
                        idx += 1
                    }
                    tokens.append(.doubleStar)
                } else {
                    tokens.append(.singleStar)
                    idx += 1
                }
            } else if ch == "?" {
                tokens.append(.question)
                idx += 1
            } else {
                tokens.append(.literal(ch))
                idx += 1
            }
        }

        let n = text.count
        let m = tokens.count
        var dp = Array(repeating: false, count: n + 1)
        dp[0] = true

        for ti in 0..<m {
            var next = Array(repeating: false, count: n + 1)
            switch tokens[ti] {
            case .doubleStar:
                var reachable = false
                for j in 0...n {
                    if dp[j] { reachable = true }
                    next[j] = reachable
                }
            case .singleStar:
                for j in 0...n {
                    if dp[j] {
                        next[j] = true
                        var k = j
                        while k < n && text[k] != "/" {
                            k += 1
                            next[k] = true
                        }
                    }
                }
            case .question:
                for j in 0..<n {
                    if dp[j] && text[j] != "/" {
                        next[j + 1] = true
                    }
                }
            case .literal(let expected):
                for j in 0..<n {
                    if dp[j] && text[j] == expected {
                        next[j + 1] = true
                    }
                }
            }
            dp = next
        }
        return dp[n]
    }

    // MARK: Regex Grep

    public static func grepRegex(
        files: [(path: String, content: String)],
        pattern: String,
        glob: String? = nil,
        caseSensitive: Bool = false,
        contextLines: Int = 2,
        maxMatches: Int = 60
    ) throws -> [GrepRegexHit] {
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        let regex = try NSRegularExpression(pattern: pattern, options: options)

        guard !pattern.isEmpty, maxMatches > 0 else {
            return []
        }

        let clampedContext = max(0, min(5, contextLines))
        let trimmedGlob = glob?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var hits: [GrepRegexHit] = []
        hits.reserveCapacity(min(maxMatches, 32))

        for file in files {
            if !trimmedGlob.isEmpty && !matchGlob(file.path, pattern: trimmedGlob) {
                continue
            }

            let lines = splitLinesNormalized(file.content)
            for idx in 0..<lines.count {
                let line = lines[idx]
                let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
                if regex.firstMatch(in: line, options: [], range: nsRange) != nil {
                    var context: [String] = []
                    if clampedContext > 0 {
                        let lo = max(0, idx - clampedContext)
                        let hi = min(lines.count - 1, idx + clampedContext)
                        context.reserveCapacity(hi - lo + 1)
                        for c in lo...hi {
                            context.append("L\(c + 1): \(lines[c])")
                        }
                    }
                    hits.append(
                        GrepRegexHit(
                            path: file.path,
                            line: idx + 1,
                            matchedLine: line,
                            contextLines: context
                        )
                    )
                    if hits.count >= maxMatches {
                        return hits
                    }
                }
            }
        }
        return hits
    }
}
