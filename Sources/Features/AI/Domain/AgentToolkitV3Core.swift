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

    // MARK: Structural File Outline Extractor

    public static func extractFileOutline(content: String, fileExtension: String) -> [FileOutlineSymbol] {
        guard !content.isEmpty else { return [] }
        let lines = splitLinesNormalized(content)
        guard !lines.isEmpty else { return [] }

        var ext = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ext.hasPrefix(".") {
            ext.removeFirst()
        }

        switch ext {
        case "py", "pyw":
            return extractPythonOutline(lines: lines)
        case "rb":
            return extractRubyOutline(lines: lines)
        default:
            let family = OutlineLanguageFamily.from(extension: ext)
            return extractBraceFamilyOutline(lines: lines, family: family)
        }
    }

    private enum OutlineLanguageFamily {
        case swift
        case tsjs
        case go
        case rust
        case cObjCLogos
        case javaCSharp
        case kotlin
        case php
        case generic

        static func from(extension ext: String) -> OutlineLanguageFamily {
            switch ext {
            case "swift":
                return .swift
            case "ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts":
                return .tsjs
            case "go":
                return .go
            case "rs":
                return .rust
            case "c", "h", "cc", "cpp", "cxx", "hpp", "hh", "m", "mm", "x", "xm", "xi", "xmi":
                return .cObjCLogos
            case "java", "cs":
                return .javaCSharp
            case "kt", "kts":
                return .kotlin
            case "php":
                return .php
            default:
                return .generic
            }
        }

        var supportsSingleQuoteFullStrings: Bool {
            switch self {
            case .tsjs, .php: return true
            default: return false
            }
        }

        var supportsCharLiterals: Bool {
            switch self {
            case .go, .rust, .cObjCLogos, .javaCSharp, .kotlin: return true
            default: return false
            }
        }

        var supportsBacktickStrings: Bool {
            switch self {
            case .tsjs, .go: return true
            default: return false
            }
        }

        var backtickAllowsEscape: Bool {
            self == .tsjs
        }

        var supportsHashLineComments: Bool {
            self == .php
        }
    }

    private struct MutableOutlineSymbol {
        let id: String
        let kind: String
        let name: String
        let startLine: Int
        var endLine: Int
        let signature: String

        func freeze() -> FileOutlineSymbol {
            FileOutlineSymbol(
                id: id,
                kind: kind,
                name: name,
                startLine: startLine,
                endLine: max(startLine, endLine),
                signature: signature
            )
        }
    }

    private struct PendingBraceBlock {
        let symbolIndex: Int
        let kind: String
        let baseDepth: Int
        var hasOpenedBrace: Bool
        let isLogosDirective: Bool
        let isObjCContainer: Bool
    }

    private struct CompiledOutlinePatterns {
        let swiftType: NSRegularExpression?
        let swiftExtension: NSRegularExpression?
        let swiftFunc: NSRegularExpression?
        let swiftInit: NSRegularExpression?
        let swiftTypealias: NSRegularExpression?

        let tsTypeDecl: NSRegularExpression?
        let tsFuncDecl: NSRegularExpression?
        let tsArrowFunc: NSRegularExpression?
        let tsMethod: NSRegularExpression?

        let goTypeDecl: NSRegularExpression?
        let goMethodDecl: NSRegularExpression?
        let goFuncDecl: NSRegularExpression?

        let rustTypeDecl: NSRegularExpression?
        let rustImplDecl: NSRegularExpression?
        let rustFnDecl: NSRegularExpression?

        let logosDirective: NSRegularExpression?
        let logosCtorDtor: NSRegularExpression?
        let objcContainer: NSRegularExpression?
        let objcMethod: NSRegularExpression?
        let cTypeDecl: NSRegularExpression?
        let cFuncDecl: NSRegularExpression?

        let javaTypeDecl: NSRegularExpression?
        let javaMethodDecl: NSRegularExpression?

        let kotlinTypeDecl: NSRegularExpression?
        let kotlinFunDecl: NSRegularExpression?

        let phpTypeDecl: NSRegularExpression?
        let phpFuncDecl: NSRegularExpression?

        let genericDecl: NSRegularExpression?

        init(family: OutlineLanguageFamily) {
            func compile(_ pattern: String) -> NSRegularExpression? {
                try? NSRegularExpression(pattern: pattern, options: [])
            }

            switch family {
            case .swift:
                swiftType = compile(#"^(?:(?:@[A-Za-z_][\w.]*(?:\([^)]*\))?|\b(?:public|private|fileprivate|internal|open|final|indirect|nonisolated|distributed)\b)\s+)*(class|struct|enum|protocol|actor)\s+([A-Za-z_][\w]*)\b"#)
                swiftExtension = compile(#"^(?:(?:@[A-Za-z_][\w.]*(?:\([^)]*\))?|\b(?:public|private|fileprivate|internal|open|nonisolated)\b)\s+)*extension\s+([A-Za-z_][\w.]*)"#)
                swiftFunc = compile(#"^(?:(?:@[A-Za-z_][\w.]*(?:\([^)]*\))?|\b(?:public|private|fileprivate|internal|open|final|static|class|override|mutating|nonmutating|nonisolated|distributed|optional|dynamic|consuming|borrowing)\b)\s+)*func\s+([^\s<(]+)"#)
                swiftInit = compile(#"^(?:(?:@[A-Za-z_][\w.]*(?:\([^)]*\))?|\b(?:public|private|fileprivate|internal|open|convenience|required|override|nonisolated|optional|dynamic)\b)\s+)*(init(?=[?!]?\s*[<(])|deinit(?=\s*\{|\s*$))"#)
                swiftTypealias = compile(#"^(?:(?:public|private|fileprivate|internal|open)\s+)*typealias\s+([A-Za-z_][\w]*)\b"#)
                tsTypeDecl = nil; tsFuncDecl = nil; tsArrowFunc = nil; tsMethod = nil
                goTypeDecl = nil; goMethodDecl = nil; goFuncDecl = nil
                rustTypeDecl = nil; rustImplDecl = nil; rustFnDecl = nil
                logosDirective = nil; logosCtorDtor = nil; objcContainer = nil; objcMethod = nil; cTypeDecl = nil; cFuncDecl = nil
                javaTypeDecl = nil; javaMethodDecl = nil
                kotlinTypeDecl = nil; kotlinFunDecl = nil
                phpTypeDecl = nil; phpFuncDecl = nil
                genericDecl = nil

            case .tsjs:
                swiftType = nil; swiftExtension = nil; swiftFunc = nil; swiftInit = nil; swiftTypealias = nil
                tsTypeDecl = compile(#"^(?:export\s+)?(?:default\s+)?(?:declare\s+)?(?:abstract\s+)?(class|interface|type|enum|namespace)\s+([A-Za-z_$][\w$]*)\b"#)
                tsFuncDecl = compile(#"^(?:export\s+)?(?:default\s+)?(?:declare\s+)?(?:async\s+)?function\s*\*?\s*([A-Za-z_$][\w$]*)\s*(?:<[^>]*>)?\s*\("#)
                tsArrowFunc = compile(#"^(?:export\s+)?(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*(?::[^=]+)?=\s*(?:async\s+)?(?:<[^>]*>\s*)?(?:\([^)]*\)(?:\s*:[^{=]+)?|[A-Za-z_$][\w$]*)\s*=>|^(?:export\s+)?(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*(?::[^=]+)?=\s*(?:async\s+)?function\b"#)
                tsMethod = compile(#"^(?:(?:public|private|protected|static|readonly|abstract|override|async|get|set)\s+)*([A-Za-z_$#][\w$]*)\s*(?:<[^>]*>)?\s*\([^)]*\)\s*(?::[^{;]+)?\{"#)
                goTypeDecl = nil; goMethodDecl = nil; goFuncDecl = nil
                rustTypeDecl = nil; rustImplDecl = nil; rustFnDecl = nil
                logosDirective = nil; logosCtorDtor = nil; objcContainer = nil; objcMethod = nil; cTypeDecl = nil; cFuncDecl = nil
                javaTypeDecl = nil; javaMethodDecl = nil
                kotlinTypeDecl = nil; kotlinFunDecl = nil
                phpTypeDecl = nil; phpFuncDecl = nil
                genericDecl = nil

            case .go:
                swiftType = nil; swiftExtension = nil; swiftFunc = nil; swiftInit = nil; swiftTypealias = nil
                tsTypeDecl = nil; tsFuncDecl = nil; tsArrowFunc = nil; tsMethod = nil
                goTypeDecl = compile(#"^type\s+([A-Za-z_][\w]*)(?:\[[^\]]*\])?\s+(struct|interface|\S+)"#)
                goMethodDecl = compile(#"^func\s*\([^)]+\)\s*([A-Za-z_][\w]*)\s*(?:\[[^\]]*\])?\s*\("#)
                goFuncDecl = compile(#"^func\s+([A-Za-z_][\w]*)\s*(?:\[[^\]]*\])?\s*\("#)
                rustTypeDecl = nil; rustImplDecl = nil; rustFnDecl = nil
                logosDirective = nil; logosCtorDtor = nil; objcContainer = nil; objcMethod = nil; cTypeDecl = nil; cFuncDecl = nil
                javaTypeDecl = nil; javaMethodDecl = nil
                kotlinTypeDecl = nil; kotlinFunDecl = nil
                phpTypeDecl = nil; phpFuncDecl = nil
                genericDecl = nil

            case .rust:
                swiftType = nil; swiftExtension = nil; swiftFunc = nil; swiftInit = nil; swiftTypealias = nil
                tsTypeDecl = nil; tsFuncDecl = nil; tsArrowFunc = nil; tsMethod = nil
                goTypeDecl = nil; goMethodDecl = nil; goFuncDecl = nil
                rustTypeDecl = compile(#"^(?:pub(?:\([^)]*\))?\s+)?(?:unsafe\s+)?(struct|enum|trait|mod|type)\s+([A-Za-z_][\w]*)\b"#)
                rustImplDecl = compile(#"^(?:unsafe\s+)?impl(?:<[^>]*>)?\s+(?:[A-Za-z_][\w:<>]*\s+for\s+)?([A-Za-z_][\w:]*)"#)
                rustFnDecl = compile(#"^(?:pub(?:\([^)]*\))?\s+)?(?:const\s+)?(?:async\s+)?(?:unsafe\s+)?(?:extern(?:\s+"[^"]*")?\s+)?fn\s+([A-Za-z_][\w]*)\b"#)
                logosDirective = nil; logosCtorDtor = nil; objcContainer = nil; objcMethod = nil; cTypeDecl = nil; cFuncDecl = nil
                javaTypeDecl = nil; javaMethodDecl = nil
                kotlinTypeDecl = nil; kotlinFunDecl = nil
                phpTypeDecl = nil; phpFuncDecl = nil
                genericDecl = nil

            case .cObjCLogos:
                swiftType = nil; swiftExtension = nil; swiftFunc = nil; swiftInit = nil; swiftTypealias = nil
                tsTypeDecl = nil; tsFuncDecl = nil; tsArrowFunc = nil; tsMethod = nil
                goTypeDecl = nil; goMethodDecl = nil; goFuncDecl = nil
                rustTypeDecl = nil; rustImplDecl = nil; rustFnDecl = nil
                logosDirective = compile(#"^%(hook|subclass|group)\s+([A-Za-z_][\w]*)"#)
                logosCtorDtor = compile(#"^%(ctor|dtor)\b"#)
                objcContainer = compile(#"^@(interface|implementation|protocol)\s+([A-Za-z_][\w]*)"#)
                objcMethod = compile(#"^[+-]\s*\([^)]+\)\s*([A-Za-z_][\w]*:?)"#)
                cTypeDecl = compile(#"^(?:template\s*<[^>]*>\s*)?(?:typedef\s+)?(class|struct|enum(?:\s+class)?|namespace|union)\s+([A-Za-z_][\w]*)\b"#)
                cFuncDecl = compile(#"^(?:template\s*<[^>]*>\s*)?(?:(?:static|inline|virtual|extern|explicit|constexpr|consteval|friend|unsigned|signed|long|short|struct|enum|const)\s+)*[A-Za-z_~][\w:*&<>\s]*?[\s*&]+([A-Za-z_~][\w:~]*)\s*\([^;]*(?:\)\s*(?:const\b|override\b|final\b|noexcept(?:\([^)]*\))?\b|\s)*(?:\{|$)|$)"#)
                javaTypeDecl = nil; javaMethodDecl = nil
                kotlinTypeDecl = nil; kotlinFunDecl = nil
                phpTypeDecl = nil; phpFuncDecl = nil
                genericDecl = nil

            case .javaCSharp:
                swiftType = nil; swiftExtension = nil; swiftFunc = nil; swiftInit = nil; swiftTypealias = nil
                tsTypeDecl = nil; tsFuncDecl = nil; tsArrowFunc = nil; tsMethod = nil
                goTypeDecl = nil; goMethodDecl = nil; goFuncDecl = nil
                rustTypeDecl = nil; rustImplDecl = nil; rustFnDecl = nil
                logosDirective = nil; logosCtorDtor = nil; objcContainer = nil; objcMethod = nil; cTypeDecl = nil; cFuncDecl = nil
                javaTypeDecl = compile(#"^(?:(?:public|private|protected|internal|static|final|abstract|sealed|partial|readonly|unsafe|record)\s+)*(class|interface|enum|struct|record|namespace)\s+([A-Za-z_][\w.]*)"#)
                javaMethodDecl = compile(#"^(?:(?:public|private|protected|internal|static|final|abstract|virtual|override|async|synchronized|native|sealed|extern|new)\s+)+(?:<[^>]+>\s+)?(?:[A-Za-z_][\w.<>,\[\]?\s]*?\s+)?([A-Za-z_][\w]*)\s*(?:<[^>]+>)?\s*\([^;]*\)\s*(?:throws\s+[^{;]+|where\s+[^{;]+)?(?:\{|$)"#)
                kotlinTypeDecl = nil; kotlinFunDecl = nil
                phpTypeDecl = nil; phpFuncDecl = nil
                genericDecl = nil

            case .kotlin:
                swiftType = nil; swiftExtension = nil; swiftFunc = nil; swiftInit = nil; swiftTypealias = nil
                tsTypeDecl = nil; tsFuncDecl = nil; tsArrowFunc = nil; tsMethod = nil
                goTypeDecl = nil; goMethodDecl = nil; goFuncDecl = nil
                rustTypeDecl = nil; rustImplDecl = nil; rustFnDecl = nil
                logosDirective = nil; logosCtorDtor = nil; objcContainer = nil; objcMethod = nil; cTypeDecl = nil; cFuncDecl = nil
                javaTypeDecl = nil; javaMethodDecl = nil
                kotlinTypeDecl = compile(#"^(?:(?:public|private|protected|internal|open|final|abstract|sealed|data|inner|enum|annotation|value|inline|companion)\s+)*(class|interface|object|typealias)\s+([A-Za-z_][\w]*)\b"#)
                kotlinFunDecl = compile(#"^(?:(?:public|private|protected|internal|open|final|abstract|override|suspend|inline|infix|operator|tailrec|external)\s+)*fun\s+(?:<[^>]+>\s+)?(?:[A-Za-z_][\w.?<>]*\.)?([A-Za-z_][\w]*)\s*\("#)
                phpTypeDecl = nil; phpFuncDecl = nil
                genericDecl = nil

            case .php:
                swiftType = nil; swiftExtension = nil; swiftFunc = nil; swiftInit = nil; swiftTypealias = nil
                tsTypeDecl = nil; tsFuncDecl = nil; tsArrowFunc = nil; tsMethod = nil
                goTypeDecl = nil; goMethodDecl = nil; goFuncDecl = nil
                rustTypeDecl = nil; rustImplDecl = nil; rustFnDecl = nil
                logosDirective = nil; logosCtorDtor = nil; objcContainer = nil; objcMethod = nil; cTypeDecl = nil; cFuncDecl = nil
                javaTypeDecl = nil; javaMethodDecl = nil
                kotlinTypeDecl = nil; kotlinFunDecl = nil
                phpTypeDecl = compile(#"^(?:(?:abstract|final|readonly)\s+)*(namespace|class|interface|trait|enum)\s+([A-Za-z_][\w\\]*)"#)
                phpFuncDecl = compile(#"^(?:(?:public|private|protected|static|final|abstract)\s+)*function\s+&?\s*([A-Za-z_][\w]*)\s*\("#)
                genericDecl = nil

            case .generic:
                swiftType = nil; swiftExtension = nil; swiftFunc = nil; swiftInit = nil; swiftTypealias = nil
                tsTypeDecl = nil; tsFuncDecl = nil; tsArrowFunc = nil; tsMethod = nil
                goTypeDecl = nil; goMethodDecl = nil; goFuncDecl = nil
                rustTypeDecl = nil; rustImplDecl = nil; rustFnDecl = nil
                logosDirective = nil; logosCtorDtor = nil; objcContainer = nil; objcMethod = nil; cTypeDecl = nil; cFuncDecl = nil
                javaTypeDecl = nil; javaMethodDecl = nil
                kotlinTypeDecl = nil; kotlinFunDecl = nil
                phpTypeDecl = nil; phpFuncDecl = nil
                genericDecl = compile(#"^(?:(?:public|private|protected|internal|export|static|async|final|abstract)\s+)*(class|struct|enum|interface|protocol|func|function|fn|def)\s+([A-Za-z_][\w]*)"#)
            }
        }
    }

    private struct DetectedDeclaration {
        let kind: String
        let name: String
        let isSingleLineOnly: Bool
        let isLogosDirective: Bool
        let isObjCContainer: Bool
    }

    private static let controlFlowKeywords: Set<String> = [
        "if", "else", "for", "while", "switch", "catch", "do", "try",
        "return", "throw", "sizeof", "typeof", "delete", "new", "case",
        "default", "with", "synchronized", "lock", "using", "fixed",
        "foreach", "checked", "unchecked", "when", "guard", "defer",
        "repeat", "let", "var", "const", "await", "yield", "import", "package"
    ]

    private static let containerKinds: Set<String> = [
        "class", "struct", "interface", "enum", "protocol", "actor",
        "extension", "object", "record", "trait", "impl", "namespace",
        "hook", "subclass", "group", "implementation", "mod"
    ]

    private static func extractBraceFamilyOutline(lines: [String], family: OutlineLanguageFamily) -> [FileOutlineSymbol] {
        let maxSymbols = 200
        let patterns = CompiledOutlinePatterns(family: family)
        var symbols: [MutableOutlineSymbol] = []
        var stack: [PendingBraceBlock] = []
        var braceDepth = 0
        var inBlockComment = false

        for idx in 0..<lines.count {
            let lineNumber = idx + 1
            let rawLine = lines[idx]
            let scan = scanCodeLineBraces(rawLine, family: family, inBlockComment: &inBlockComment)
            let code = scan.strippedCode.trimmingCharacters(in: .whitespacesAndNewlines)
            let depthBeforeLine = braceDepth

            // Check Logos %end and ObjC @end directives before parsing new declarations
            if family == .cObjCLogos {
                if code == "%end" || code.hasPrefix("%end ") || code.hasPrefix("%end;") {
                    if let stackPos = stack.lastIndex(where: { $0.isLogosDirective }) {
                        let block = stack.remove(at: stackPos)
                        symbols[block.symbolIndex].endLine = lineNumber
                    }
                } else if code == "@end" || code.hasPrefix("@end ") || code.hasPrefix("@end;") {
                    if let stackPos = stack.lastIndex(where: { $0.isObjCContainer }) {
                        let block = stack.remove(at: stackPos)
                        symbols[block.symbolIndex].endLine = lineNumber
                    }
                }
            }

            // Try detecting a new declaration if under the cap and code is non-empty
            if symbols.count < maxSymbols && !code.isEmpty {
                let enclosingKind = stack.last?.kind
                if let decl = detectBraceFamilyDeclaration(
                    code: code,
                    family: family,
                    patterns: patterns,
                    braceDepth: depthBeforeLine,
                    enclosingKind: enclosingKind
                ) {
                    // Close any stale awaiting-brace declarations at the same or deeper depth
                    while let last = stack.last,
                          !last.isLogosDirective,
                          !last.isObjCContainer,
                          !last.hasOpenedBrace,
                          last.baseDepth >= depthBeforeLine {
                        let popped = stack.removeLast()
                        symbols[popped.symbolIndex].endLine = symbols[popped.symbolIndex].startLine
                    }

                    let sig = truncatedSignature(rawLine.trimmingCharacters(in: .whitespacesAndNewlines))
                    let symID = "\(decl.kind):\(decl.name):\(lineNumber)"
                    let symIdx = symbols.count
                    symbols.append(
                        MutableOutlineSymbol(
                            id: symID,
                            kind: decl.kind,
                            name: decl.name,
                            startLine: lineNumber,
                            endLine: lineNumber,
                            signature: sig
                        )
                    )

                    if decl.isLogosDirective {
                        stack.append(
                            PendingBraceBlock(
                                symbolIndex: symIdx,
                                kind: decl.kind,
                                baseDepth: depthBeforeLine,
                                hasOpenedBrace: false,
                                isLogosDirective: true,
                                isObjCContainer: false
                            )
                        )
                    } else if decl.isObjCContainer {
                        stack.append(
                            PendingBraceBlock(
                                symbolIndex: symIdx,
                                kind: decl.kind,
                                baseDepth: depthBeforeLine,
                                hasOpenedBrace: false,
                                isLogosDirective: false,
                                isObjCContainer: true
                            )
                        )
                    } else if !decl.isSingleLineOnly {
                        let endsWithSemicolonNoBrace = code.hasSuffix(";") && scan.opens == 0
                        if !endsWithSemicolonNoBrace {
                            stack.append(
                                PendingBraceBlock(
                                    symbolIndex: symIdx,
                                    kind: decl.kind,
                                    baseDepth: depthBeforeLine,
                                    hasOpenedBrace: false,
                                    isLogosDirective: false,
                                    isObjCContainer: false
                                )
                            )
                        }
                    }
                }
            }

            // Apply brace events in exact order across the line so single-line `{ ... }` opens & closes accurately
            for event in scan.braceEvents {
                if event == "{" {
                    let depthAtOpen = braceDepth
                    braceDepth += 1
                    for sIdx in stride(from: stack.count - 1, through: 0, by: -1) {
                        if !stack[sIdx].isLogosDirective && !stack[sIdx].isObjCContainer && !stack[sIdx].hasOpenedBrace && stack[sIdx].baseDepth == depthAtOpen {
                            stack[sIdx].hasOpenedBrace = true
                            break
                        }
                    }
                } else {
                    braceDepth = max(0, braceDepth - 1)
                    while let top = stack.last, !top.isLogosDirective, !top.isObjCContainer {
                        if top.hasOpenedBrace && braceDepth <= top.baseDepth {
                            let popped = stack.removeLast()
                            symbols[popped.symbolIndex].endLine = lineNumber
                        } else if !top.hasOpenedBrace && braceDepth < top.baseDepth {
                            let popped = stack.removeLast()
                            symbols[popped.symbolIndex].endLine = symbols[popped.symbolIndex].startLine
                        } else {
                            break
                        }
                    }
                }
            }

            // If an awaiting-brace C/Java/TS prototype ended on a later line with `;` without opening `{`
            if scan.opens == 0 && code.hasSuffix(";") {
                while let top = stack.last,
                      !top.isLogosDirective,
                      !top.isObjCContainer,
                      !top.hasOpenedBrace,
                      top.baseDepth == braceDepth {
                    let popped = stack.removeLast()
                    symbols[popped.symbolIndex].endLine = lineNumber
                }
            }
        }

        // Finalize any unclosed symbols at EOF
        for pending in stack {
            if pending.hasOpenedBrace || pending.isLogosDirective || pending.isObjCContainer {
                symbols[pending.symbolIndex].endLine = lines.count
            } else {
                symbols[pending.symbolIndex].endLine = symbols[pending.symbolIndex].startLine
            }
        }

        return symbols.map { $0.freeze() }
    }

    private struct LineBraceScan {
        let opens: Int
        let closes: Int
        let braceEvents: [Character]
        let strippedCode: String
    }

    private static func scanCodeLineBraces(
        _ line: String,
        family: OutlineLanguageFamily,
        inBlockComment: inout Bool
    ) -> LineBraceScan {
        let chars = Array(line)
        let n = chars.count
        var i = 0
        var inDoubleQuote = false
        var inSingleQuote = false
        var inBacktick = false
        var opens = 0
        var closes = 0
        var events: [Character] = []
        var stripped: [Character] = []
        stripped.reserveCapacity(n)

        while i < n {
            let c = chars[i]
            let next: Character? = (i + 1 < n) ? chars[i + 1] : nil

            if inBlockComment {
                if c == "*" && next == "/" {
                    inBlockComment = false
                    i += 2
                } else {
                    i += 1
                }
                continue
            }

            if inDoubleQuote {
                if c == "\\" && i + 1 < n {
                    i += 2
                } else if c == "\"" {
                    inDoubleQuote = false
                    i += 1
                } else {
                    i += 1
                }
                continue
            }

            if inSingleQuote {
                if c == "\\" && i + 1 < n {
                    i += 2
                } else if c == "'" {
                    inSingleQuote = false
                    i += 1
                } else {
                    i += 1
                }
                continue
            }

            if inBacktick {
                if family.backtickAllowsEscape && c == "\\" && i + 1 < n {
                    i += 2
                } else if c == "`" {
                    inBacktick = false
                    i += 1
                } else {
                    i += 1
                }
                continue
            }

            // Line comments
            if c == "/" && next == "/" {
                break
            }
            if family.supportsHashLineComments && c == "#" {
                break
            }

            // Block comments
            if c == "/" && next == "*" {
                inBlockComment = true
                i += 2
                continue
            }

            // String / char literals
            if c == "\"" {
                inDoubleQuote = true
                stripped.append(c)
                i += 1
                continue
            }

            if c == "'" {
                if family.supportsSingleQuoteFullStrings {
                    inSingleQuote = true
                    stripped.append(c)
                    i += 1
                    continue
                } else if family.supportsCharLiterals {
                    // Only skip short single-character literals like 'a', '\n', '\'' (never Rust lifetimes like 'a)
                    if let charEnd = matchShortCharLiteralEnd(chars, from: i) {
                        stripped.append("'")
                        i = charEnd + 1
                        continue
                    }
                }
            }

            if c == "`" && family.supportsBacktickStrings {
                inBacktick = true
                stripped.append(c)
                i += 1
                continue
            }

            if c == "{" {
                opens += 1
                events.append("{")
            } else if c == "}" {
                closes += 1
                events.append("}")
            }
            stripped.append(c)
            i += 1
        }

        return LineBraceScan(
            opens: opens,
            closes: closes,
            braceEvents: events,
            strippedCode: String(stripped)
        )
    }

    private static func matchShortCharLiteralEnd(_ chars: [Character], from start: Int) -> Int? {
        let n = chars.count
        guard start + 2 < n else { return nil }
        if chars[start + 1] == "\\" {
            // Escaped char literal like '\n', '\'', '\x7f', '\u{7f}'
            let limit = min(n - 1, start + 10)
            var j = start + 2
            if j < n { j += 1 }
            while j <= limit {
                if chars[j] == "'" { return j }
                j += 1
            }
            return nil
        } else if chars[start + 2] == "'" {
            return start + 2
        }
        return nil
    }

    private static func detectBraceFamilyDeclaration(
        code: String,
        family: OutlineLanguageFamily,
        patterns: CompiledOutlinePatterns,
        braceDepth: Int,
        enclosingKind: String?
    ) -> DetectedDeclaration? {
        switch family {
        case .swift:
            if let rx = patterns.swiftFunc, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: "func", name: g[1], isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.swiftInit, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: g[1], name: g[1], isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.swiftType, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                let kind = g[1]
                let name = g[2]
                // Avoid misparsing `class func` / `class var` / `class let` / `class subscript`
                if kind == "class" && ["func", "var", "let", "subscript", "override", "final"].contains(name) {
                    return nil
                }
                return DetectedDeclaration(kind: kind, name: name, isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.swiftExtension, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: "extension", name: g[1], isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.swiftTypealias, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: "typealias", name: g[1], isSingleLineOnly: true, isLogosDirective: false, isObjCContainer: false)
            }
            return nil

        case .tsjs:
            if let rx = patterns.tsTypeDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                let kind = g[1]
                let isSingle = (kind == "type" && !code.contains("{"))
                return DetectedDeclaration(kind: kind, name: g[2], isSingleLineOnly: isSingle, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.tsFuncDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: "function", name: g[1], isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.tsArrowFunc, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3 {
                let name = !g[1].isEmpty ? g[1] : g[2]
                if !name.isEmpty {
                    let isSingle = !code.contains("{")
                    return DetectedDeclaration(kind: "function", name: name, isSingleLineOnly: isSingle, isLogosDirective: false, isObjCContainer: false)
                }
            }
            if let enclosing = enclosingKind, containerKinds.contains(enclosing),
               let rx = patterns.tsMethod, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                let name = g[1]
                if !controlFlowKeywords.contains(name) {
                    return DetectedDeclaration(kind: "method", name: name, isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
                }
            }
            return nil

        case .go:
            if let rx = patterns.goTypeDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty {
                let rawKind = g[2]
                let kind = (rawKind == "struct" || rawKind == "interface") ? rawKind : "type"
                let isSingle = (kind == "type" && !code.contains("{"))
                return DetectedDeclaration(kind: kind, name: g[1], isSingleLineOnly: isSingle, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.goMethodDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: "method", name: g[1], isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.goFuncDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: "func", name: g[1], isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            return nil

        case .rust:
            if let rx = patterns.rustTypeDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                let kind = g[1]
                let isSingle = (kind == "type" || code.hasSuffix(";"))
                return DetectedDeclaration(kind: kind, name: g[2], isSingleLineOnly: isSingle, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.rustImplDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: "impl", name: g[1], isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.rustFnDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: "fn", name: g[1], isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            return nil

        case .cObjCLogos:
            if let rx = patterns.logosDirective, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                return DetectedDeclaration(kind: g[1], name: g[2], isSingleLineOnly: false, isLogosDirective: true, isObjCContainer: false)
            }
            if let rx = patterns.logosCtorDtor, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: g[1], name: "%\(g[1])", isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.objcContainer, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                return DetectedDeclaration(kind: g[1], name: g[2], isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: true)
            }
            if let rx = patterns.objcMethod, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                return DetectedDeclaration(kind: "method", name: g[1], isSingleLineOnly: code.hasSuffix(";"), isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.cTypeDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                let kind = g[1].hasPrefix("enum") ? "enum" : g[1]
                return DetectedDeclaration(kind: kind, name: g[2], isSingleLineOnly: code.hasSuffix(";"), isLogosDirective: false, isObjCContainer: false)
            }
            if braceDepth <= 2 && !code.hasPrefix("#") && !code.hasSuffix(";"),
               (enclosingKind == nil || containerKinds.contains(enclosingKind ?? "")),
               let parenIndex = code.firstIndex(of: "("),
               !code[..<parenIndex].contains("="),
               let firstWord = code.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "(" }).first.map(String.init),
               !controlFlowKeywords.contains(firstWord),
               let rx = patterns.cFuncDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                let name = g[1]
                let baseName = name.split(separator: ":").last.map(String.init) ?? name
                if !controlFlowKeywords.contains(baseName) {
                    let isMethod = (enclosingKind == "class" || enclosingKind == "struct" || name.contains("::"))
                    return DetectedDeclaration(kind: isMethod ? "method" : "function", name: name, isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
                }
            }
            return nil

        case .javaCSharp:
            if let rx = patterns.javaTypeDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                return DetectedDeclaration(kind: g[1], name: g[2], isSingleLineOnly: code.hasSuffix(";"), isLogosDirective: false, isObjCContainer: false)
            }
            if let enclosing = enclosingKind, containerKinds.contains(enclosing),
               !code.hasSuffix(";"),
               let parenIndex = code.firstIndex(of: "("),
               !code[..<parenIndex].contains("="),
               let rx = patterns.javaMethodDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                let name = g[1]
                if !controlFlowKeywords.contains(name) {
                    return DetectedDeclaration(kind: "method", name: name, isSingleLineOnly: false, isLogosDirective: false, isObjCContainer: false)
                }
            }
            return nil

        case .kotlin:
            if let rx = patterns.kotlinTypeDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                let kind = g[1]
                let isSingle = (kind == "typealias" || (!code.contains("{") && kind == "class" && code.contains(")")))
                return DetectedDeclaration(kind: kind, name: g[2], isSingleLineOnly: isSingle, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.kotlinFunDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                let isSingle = !code.contains("{") && code.contains("=")
                return DetectedDeclaration(kind: "fun", name: g[1], isSingleLineOnly: isSingle, isLogosDirective: false, isObjCContainer: false)
            }
            return nil

        case .php:
            if let rx = patterns.phpTypeDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                let kind = g[1]
                let isSingle = (kind == "namespace" && code.hasSuffix(";"))
                return DetectedDeclaration(kind: kind, name: g[2], isSingleLineOnly: isSingle, isLogosDirective: false, isObjCContainer: false)
            }
            if let rx = patterns.phpFuncDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 2, !g[1].isEmpty {
                let isMethod = (enclosingKind == "class" || enclosingKind == "trait" || enclosingKind == "interface")
                return DetectedDeclaration(kind: isMethod ? "method" : "function", name: g[1], isSingleLineOnly: code.hasSuffix(";"), isLogosDirective: false, isObjCContainer: false)
            }
            return nil

        case .generic:
            if let rx = patterns.genericDecl, let g = firstRegexMatchGroups(rx, in: code), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                return DetectedDeclaration(kind: g[1], name: g[2], isSingleLineOnly: code.hasSuffix(";"), isLogosDirective: false, isObjCContainer: false)
            }
            return nil
        }
    }

    private static func extractPythonOutline(lines: [String]) -> [FileOutlineSymbol] {
        let maxSymbols = 200
        let classRegex = try? NSRegularExpression(pattern: #"^class\s+([A-Za-z_][\w]*)\b"#, options: [])
        let defRegex = try? NSRegularExpression(pattern: #"^(?:async\s+)?def\s+([A-Za-z_][\w]*)\s*\("#, options: [])

        var symbols: [MutableOutlineSymbol] = []
        var stack: [(symbolIndex: Int, indent: Int, kind: String)] = []
        var inTripleQuote: String? = nil
        var lastCodeLine = 0

        for idx in 0..<lines.count {
            let lineNumber = idx + 1
            let rawLine = lines[idx]
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if let delim = inTripleQuote {
                if countOccurrences(of: delim, in: trimmed) % 2 == 1 {
                    inTripleQuote = nil
                }
                lastCodeLine = lineNumber
                continue
            }

            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            // Detect entry into multi-line triple-quoted string / docstring
            if trimmed.hasPrefix("\"\"\"") {
                if countOccurrences(of: "\"\"\"", in: trimmed) % 2 == 1 {
                    inTripleQuote = "\"\"\""
                }
                lastCodeLine = lineNumber
                continue
            }
            if trimmed.hasPrefix("'''") {
                if countOccurrences(of: "'''", in: trimmed) % 2 == 1 {
                    inTripleQuote = "'''"
                }
                lastCodeLine = lineNumber
                continue
            }

            let indent = leadingIndentColumns(rawLine)

            // Close any blocks whose indentation has ended
            while let top = stack.last, indent <= top.indent {
                let popped = stack.removeLast()
                symbols[popped.symbolIndex].endLine = max(symbols[popped.symbolIndex].startLine, lastCodeLine)
            }

            if symbols.count < maxSymbols {
                var detected: (kind: String, name: String)? = nil
                if let rx = classRegex, let g = firstRegexMatchGroups(rx, in: trimmed), g.count >= 2, !g[1].isEmpty {
                    detected = ("class", g[1])
                } else if let rx = defRegex, let g = firstRegexMatchGroups(rx, in: trimmed), g.count >= 2, !g[1].isEmpty {
                    let isMethod = stack.last?.kind == "class"
                    detected = (isMethod ? "method" : "function", g[1])
                }

                if let decl = detected {
                    let symIdx = symbols.count
                    symbols.append(
                        MutableOutlineSymbol(
                            id: "\(decl.kind):\(decl.name):\(lineNumber)",
                            kind: decl.kind,
                            name: decl.name,
                            startLine: lineNumber,
                            endLine: lineNumber,
                            signature: truncatedSignature(trimmed)
                        )
                    )
                    stack.append((symbolIndex: symIdx, indent: indent, kind: decl.kind))
                }
            }

            lastCodeLine = lineNumber
        }

        let finalLine = max(lastCodeLine, 1)
        for pending in stack {
            symbols[pending.symbolIndex].endLine = max(symbols[pending.symbolIndex].startLine, finalLine)
        }
        return symbols.map { $0.freeze() }
    }

    private static func extractRubyOutline(lines: [String]) -> [FileOutlineSymbol] {
        let maxSymbols = 200
        let classOrModuleRegex = try? NSRegularExpression(pattern: #"^(class|module)\s+([A-Za-z_][\w:]*)"#, options: [])
        let defRegex = try? NSRegularExpression(pattern: #"^def\s+((?:self\.)?[A-Za-z_][\w?!=\[\]]*)"#, options: [])
        let blockOpenerRegex = try? NSRegularExpression(pattern: #"^(?:if|unless|case|while|until|for|begin)\b|\bdo(?:\s*\|[^|]*\|)?\s*$"#, options: [])

        var symbols: [MutableOutlineSymbol] = []
        // nil symbolIndex represents non-symbol control-flow blocks (if/case/do/begin)
        var stack: [(symbolIndex: Int?, indent: Int)] = []
        var lastCodeLine = 0

        for idx in 0..<lines.count {
            let lineNumber = idx + 1
            let rawLine = lines[idx]
            let stripped = stripRubyLineComment(rawLine)
            let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)

            if trimmed.isEmpty {
                continue
            }

            let indent = leadingIndentColumns(rawLine)

            // Check `end` line
            if trimmed == "end" || trimmed.hasPrefix("end ") || trimmed.hasPrefix("end;") || trimmed.hasPrefix("end.") || trimmed.hasPrefix("end)") {
                if let popped = stack.popLast(), let symIdx = popped.symbolIndex {
                    symbols[symIdx].endLine = lineNumber
                }
                lastCodeLine = lineNumber
                continue
            }

            var matchedDecl = false
            if let rx = classOrModuleRegex, let g = firstRegexMatchGroups(rx, in: trimmed), g.count >= 3, !g[1].isEmpty, !g[2].isEmpty {
                matchedDecl = true
                let isInlineEnd = trimmed.hasSuffix("; end") || trimmed.hasSuffix(" end")
                if symbols.count < maxSymbols {
                    let symIdx = symbols.count
                    symbols.append(
                        MutableOutlineSymbol(
                            id: "\(g[1]):\(g[2]):\(lineNumber)",
                            kind: g[1],
                            name: g[2],
                            startLine: lineNumber,
                            endLine: lineNumber,
                            signature: truncatedSignature(trimmed)
                        )
                    )
                    if !isInlineEnd {
                        stack.append((symbolIndex: symIdx, indent: indent))
                    }
                } else if !isInlineEnd {
                    stack.append((symbolIndex: nil, indent: indent))
                }
            } else if let rx = defRegex, let g = firstRegexMatchGroups(rx, in: trimmed), g.count >= 2, !g[1].isEmpty {
                matchedDecl = true
                let isInlineEnd = trimmed.hasSuffix("; end") || trimmed.hasSuffix(" end") || isRubyEndlessMethod(trimmed)
                if symbols.count < maxSymbols {
                    let symIdx = symbols.count
                    symbols.append(
                        MutableOutlineSymbol(
                            id: "def:\(g[1]):\(lineNumber)",
                            kind: "def",
                            name: g[1],
                            startLine: lineNumber,
                            endLine: lineNumber,
                            signature: truncatedSignature(trimmed)
                        )
                    )
                    if !isInlineEnd {
                        stack.append((symbolIndex: symIdx, indent: indent))
                    }
                } else if !isInlineEnd {
                    stack.append((symbolIndex: nil, indent: indent))
                }
            }

            if !matchedDecl,
               let rx = blockOpenerRegex,
               firstRegexMatchGroups(rx, in: trimmed) != nil,
               !(trimmed.hasSuffix("; end") || trimmed.hasSuffix(" end")) {
                stack.append((symbolIndex: nil, indent: indent))
            }

            lastCodeLine = lineNumber
        }

        let finalLine = max(lastCodeLine, 1)
        for pending in stack {
            if let symIdx = pending.symbolIndex {
                symbols[symIdx].endLine = max(symbols[symIdx].startLine, finalLine)
            }
        }
        return symbols.map { $0.freeze() }
    }

    private static func stripRubyLineComment(_ line: String) -> String {
        var inSingle = false
        var inDouble = false
        var escaped = false
        var out: [Character] = []
        out.reserveCapacity(line.count)
        for ch in line {
            if escaped {
                out.append(ch)
                escaped = false
                continue
            }
            if (inSingle || inDouble) && ch == "\\" {
                out.append(ch)
                escaped = true
                continue
            }
            if !inDouble && ch == "'" {
                inSingle.toggle()
                out.append(ch)
                continue
            }
            if !inSingle && ch == "\"" {
                inDouble.toggle()
                out.append(ch)
                continue
            }
            if !inSingle && !inDouble && ch == "#" {
                break
            }
            out.append(ch)
        }
        return String(out)
    }

    private static func isRubyEndlessMethod(_ trimmed: String) -> Bool {
        // Ruby 3 endless method: `def foo(x) = x + 1` (distinguish from setter `def foo=(val)`)
        guard let eqIdx = trimmed.firstIndex(of: "=") else { return false }
        let before = trimmed[..<eqIdx]
        let afterIdx = trimmed.index(after: eqIdx)
        guard afterIdx < trimmed.endIndex else { return false }
        let afterChar = trimmed[afterIdx]
        if afterChar == "=" || afterChar == ">" { return false }
        return before.hasSuffix(" ")
    }

    private static func leadingIndentColumns(_ line: String) -> Int {
        var cols = 0
        for ch in line {
            if ch == " " {
                cols += 1
            } else if ch == "\t" {
                cols += 4
            } else {
                break
            }
        }
        return cols
    }

    private static func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        let hChars = Array(haystack)
        let nChars = Array(needle)
        guard hChars.count >= nChars.count else { return 0 }
        var count = 0
        var i = 0
        while i <= hChars.count - nChars.count {
            var match = true
            for j in 0..<nChars.count {
                if hChars[i + j] != nChars[j] {
                    match = false
                    break
                }
            }
            if match {
                count += 1
                i += nChars.count
            } else {
                i += 1
            }
        }
        return count
    }

    private static func truncatedSignature(_ raw: String) -> String {
        if raw.count <= 160 { return raw }
        return String(raw.prefix(157)) + "..."
    }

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

    // MARK: Strict SSRF URL Guard

    public static func isAllowedAgentHTTPURL(_ raw: String, allowedLiveServerPort: Int?) -> Bool {
        guard !raw.isEmpty else { return false }

        // Reject any whitespace, control characters, or backslashes anywhere in the URL
        for scalar in raw.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F {
                return false
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return false
            }
            if scalar == "\\" {
                return false
            }
        }

        // Must have explicit `scheme://authority` structure
        guard let (rawScheme, rawAuthority) = extractSchemeAndAuthority(from: raw),
              !rawAuthority.isEmpty else {
            return false
        }

        // Reject credentials (`@`) in authority and all IPv6 literal brackets (`[`, `]`)
        if rawAuthority.contains("@") || rawAuthority.contains("[") || rawAuthority.contains("]") {
            return false
        }

        guard let components = URLComponents(string: raw),
              let compScheme = components.scheme?.lowercased(),
              compScheme == rawScheme.lowercased(),
              components.user == nil,
              components.password == nil,
              let rawHost = components.host,
              !rawHost.isEmpty else {
            return false
        }

        // Reject all IPv6 literals
        if rawHost.contains(":") || rawHost.contains("[") || rawHost.contains("]") {
            return false
        }

        // Strictly parse optional explicit port from authority (reject empty port, multiple colons, out-of-range)
        let authorityParts = rawAuthority.split(separator: ":", omittingEmptySubsequences: false)
        guard authorityParts.count == 1 || authorityParts.count == 2 else {
            return false
        }

        let explicitPort: Int?
        if authorityParts.count == 2 {
            let portStr = String(authorityParts[1])
            guard !portStr.isEmpty,
                  !(portStr.count > 1 && portStr.hasPrefix("0")),
                  portStr.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let parsedPort = Int(portStr),
                  (1...65535).contains(parsedPort),
                  components.port == parsedPort else {
                return false
            }
            explicitPort = parsedPort
        } else {
            guard components.port == nil else { return false }
            explicitPort = nil
        }

        let lowerHost = rawHost.lowercased()
        guard String(authorityParts[0]).lowercased() == lowerHost else {
            return false
        }

        // Branch 1: Explicit localhost / 127.0.0.1 Live Server HTTP allowlist
        if compScheme == "http" {
            guard let livePort = allowedLiveServerPort,
                  (1024...65535).contains(livePort),
                  let urlPort = explicitPort,
                  urlPort == livePort,
                  (lowerHost == "127.0.0.1" || lowerHost == "localhost") else {
                return false
            }
            return true
        }

        // Branch 2: All other URLs require strict HTTPS + public host
        guard compScheme == "https" else {
            return false
        }

        var host = lowerHost
        if host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty,
              host.count <= 253,
              !host.hasPrefix("."),
              !host.hasSuffix("."),
              !host.contains("..") else {
            return false
        }

        let blockedExactHosts: Set<String> = [
            "localhost",
            "localhost.localdomain",
            "ip6-localhost",
            "ip6-loopback",
            "metadata",
            "metadata.google.internal",
            "metadata.goog",
            "instance-data",
            "kubernetes",
            "kubernetes.default",
            "kubernetes.default.svc"
        ]
        if blockedExactHosts.contains(host) {
            return false
        }

        let blockedSuffixes = [
            ".localhost",
            ".local",
            ".internal",
            ".localdomain",
            ".home.arpa",
            ".lan",
            ".intranet",
            ".corp",
            ".localnet"
        ]
        if blockedSuffixes.contains(where: { host.hasSuffix($0) }) {
            return false
        }

        // Numeric / obfuscated IPv4 check (reject octal, hex, decimal-integer, shorthand, and private/reserved IPv4)
        if looksLikeNumericOrObfuscatedIPv4(host) {
            guard let octets = parseStrictDecimalIPv4(host) else {
                return false
            }
            return !isPrivateOrReservedIPv4(octets)
        }

        // Valid public DNS hostname: >= 2 labels, valid ASCII LDH labels, non-numeric TLD
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2 else { return false }

        for label in labels {
            guard !label.isEmpty,
                  label.count <= 63,
                  !label.hasPrefix("-"),
                  !label.hasSuffix("-") else {
                return false
            }
            for scalar in label.unicodeScalars {
                let isLowerAlpha = (scalar.value >= 97 && scalar.value <= 122)
                let isDigit = (scalar.value >= 48 && scalar.value <= 57)
                if !(isLowerAlpha || isDigit || scalar == "-") {
                    return false
                }
            }
        }

        // TLD must be a valid alphabetic TLD (>= 2 ASCII letters) or punycode TLD (`xn--...`)
        guard let tld = labels.last else {
            return false
        }
        let isAlphaTLD = tld.count >= 2 && tld.unicodeScalars.allSatisfy { $0.value >= 97 && $0.value <= 122 }
        let isPunycodeTLD = tld.hasPrefix("xn--") && tld.count >= 6
        guard isAlphaTLD || isPunycodeTLD else {
            return false
        }

        return true
    }

    private static func extractSchemeAndAuthority(from raw: String) -> (scheme: String, authority: String)? {
        let chars = Array(raw)
        var sepIndex: Int? = nil
        if chars.count >= 3 {
            for i in 0...(chars.count - 3) {
                if chars[i] == ":" && chars[i + 1] == "/" && chars[i + 2] == "/" {
                    sepIndex = i
                    break
                }
            }
        }
        guard let schemeEnd = sepIndex, schemeEnd > 0 else { return nil }
        let scheme = String(chars[0..<schemeEnd])
        let authStart = schemeEnd + 3
        guard authStart < chars.count else { return nil }

        var authEnd = chars.count
        for i in authStart..<chars.count {
            let c = chars[i]
            if c == "/" || c == "?" || c == "#" {
                authEnd = i
                break
            }
        }
        let authority = String(chars[authStart..<authEnd])
        return (scheme, authority)
    }

    private static func looksLikeNumericOrObfuscatedIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return false }

        for part in parts {
            guard !part.isEmpty else { return true }
            if part.hasPrefix("0x") {
                let hexPart = String(part.dropFirst(2))
                if hexPart.isEmpty || !isAllASCIIHex(hexPart) {
                    return false
                }
            } else if !isAllASCIIDigits(part) {
                return false
            }
        }
        return true
    }

    private static func parseStrictDecimalIPv4(_ host: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4 else { return nil }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, isAllASCIIDigits(part) else { return nil }
            // Reject leading zeros (octal ambiguity like 0177.0.0.1)
            if part.count > 1 && part.hasPrefix("0") { return nil }
            guard let val = UInt8(part) else { return nil }
            octets.append(val)
        }
        return (octets[0], octets[1], octets[2], octets[3])
    }

    private static func isPrivateOrReservedIPv4(_ ip: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
        let (a, b, c, _) = ip
        if a == 0 { return true }                            // 0.0.0.0/8 ("this" network)
        if a == 10 { return true }                           // 10.0.0.0/8 RFC 1918
        if a == 100 && (64...127).contains(b) { return true } // 100.64.0.0/10 CGNAT
        if a == 127 { return true }                          // 127.0.0.0/8 loopback
        if a == 169 && b == 254 { return true }              // 169.254.0.0/16 link-local / cloud metadata IMDS
        if a == 172 && (16...31).contains(b) { return true } // 172.16.0.0/12 RFC 1918
        if a == 192 && b == 0 && (c == 0 || c == 2) { return true } // 192.0.0.0/24 & TEST-NET-1
        if a == 192 && b == 88 && c == 99 { return true }    // 192.88.99.0/24 6to4 relay
        if a == 192 && b == 168 { return true }              // 192.168.0.0/16 RFC 1918
        if a == 198 && (b == 18 || b == 19) { return true }  // 198.18.0.0/15 benchmarking
        if a == 198 && b == 51 && c == 100 { return true }   // 198.51.100.0/24 TEST-NET-2
        if a == 203 && b == 0 && c == 113 { return true }    // 203.0.113.0/24 TEST-NET-3
        if a >= 224 { return true }                          // 224.0.0.0/4 multicast + 240.0.0.0/4 reserved + broadcast
        return false
    }

    private static func isAllASCIIDigits(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    private static func isAllASCIIHex(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 97 && scalar.value <= 102)
                || (scalar.value >= 65 && scalar.value <= 70)
        }
    }

    // MARK: Dynamic Context-Aware Tool Selection

    public static func selectDynamicToolNames(
        modeRaw: String,
        allToolNames: [String],
        sshConnected: Bool,
        isTheosProject: Bool,
        hasSQLFiles: Bool,
        liveServerRunning: Bool,
        hasMergeConflicts: Bool,
        compactDeduplicated: Bool = false
    ) -> [String] {
        let mode = modeRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let legacyDuplicateNames: Set<String> = [
            "grep_regex",
            "git_log_and_branch",
            "run_project_tests"
        ]

        switch mode {
        case "ask":
            return []

        case "plan":
            var allowedPlanTools: Set<String> = [
                "list_files",
                "read_file",
                "read_multiple_files",
                "get_file_outline",
                "search_code",
                "grep_regex",
                "semantic_search",
                "find_symbol",
                "git_status",
                "git_diff",
                "git_log",
                "git_log_and_branch",
                "get_diagnostics",
                "inspect_build_errors",
                "update_agent_todo",
                "delegate_explore"
            ]
            if liveServerRunning {
                allowedPlanTools.insert("inspect_live_preview")
            }
            if compactDeduplicated {
                allowedPlanTools.subtract(legacyDuplicateNames)
            }
            return allToolNames.filter { allowedPlanTools.contains($0) }

        case "agent":
            var omittedTools: Set<String> = []
            if !isTheosProject {
                omittedTools.insert("trigger_theos_build")
            }
            if !sshConnected {
                omittedTools.insert("run_ssh_command")
            }
            if !hasSQLFiles {
                omittedTools.insert("run_local_sql")
            }
            if !liveServerRunning {
                omittedTools.insert("inspect_live_preview")
            }
            if !hasMergeConflicts {
                omittedTools.insert("resolve_merge_conflict")
            }
            if compactDeduplicated {
                omittedTools.formUnion(legacyDuplicateNames)
            }
            return allToolNames.filter { !omittedTools.contains($0) }

        default:
            return []
        }
    }

    // MARK: Agent Todo Checklist Parser

    public static func parseTodoItems(from rawJSON: String) -> [AgentTodoItem] {
        let maxItems = 20
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let cleaned = stripOuterCodeFence(trimmed)

        if let jsonItems = parseTodoItemsFromJSON(cleaned, maxItems: maxItems) {
            return jsonItems
        }

        return parseTodoItemsFromMarkdown(cleaned, maxItems: maxItems)
    }

    private static func stripOuterCodeFence(_ text: String) -> String {
        guard text.hasPrefix("```") else { return text }
        let lines = splitLinesNormalized(text)
        guard lines.count >= 2 else { return text }
        var start = 0
        if lines[0].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            start = 1
        }
        var end = lines.count
        if end > start && lines[end - 1].trimmingCharacters(in: .whitespaces) == "```" {
            end -= 1
        }
        return lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseTodoItemsFromJSON(_ text: String, maxItems: Int) -> [AgentTodoItem]? {
        guard let data = text.data(using: .utf8),
              let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return nil
        }

        let rawArray: [Any]
        if let arr = jsonObject as? [Any] {
            rawArray = arr
        } else if let dict = jsonObject as? [String: Any] {
            if let arr = dict["items"] as? [Any] {
                rawArray = arr
            } else if let arr = dict["todos"] as? [Any] {
                rawArray = arr
            } else if let arr = dict["tasks"] as? [Any] {
                rawArray = arr
            } else {
                return nil
            }
        } else {
            return nil
        }

        var items: [AgentTodoItem] = []
        var usedIDs: Set<String> = []
        items.reserveCapacity(min(rawArray.count, maxItems))

        for entry in rawArray {
            guard items.count < maxItems else { break }
            guard let dict = entry as? [String: Any] else { continue }

            let titleKeys = ["title", "text", "task", "content", "label"]
            let rawTitle = titleKeys.lazy.compactMap { dict[$0] as? String }.first ?? ""
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }

            var rawID = ""
            if let idStr = dict["id"] as? String {
                rawID = idStr.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let idInt = strictJSONInt(dict["id"]) {
                rawID = String(idInt)
            } else if let raw = dict["id"], !(raw is NSNull), !isJSONBool(raw) {
                if let idNum = raw as? NSNumber, idNum.doubleValue.isFinite {
                    rawID = idNum.stringValue
                } else if let idDouble = raw as? Double, idDouble.isFinite {
                    rawID = String(idDouble)
                }
            }
            if rawID.isEmpty {
                rawID = "todo-\(items.count + 1)"
            }
            var uniqueID = rawID
            var suffix = 2
            while usedIDs.contains(uniqueID) {
                uniqueID = "\(rawID)-\(suffix)"
                suffix += 1
            }
            usedIDs.insert(uniqueID)

            let status = parseTodoStatus(from: dict)
            items.append(AgentTodoItem(id: uniqueID, title: title, status: status))
        }

        return items
    }

    private static func parseTodoStatus(from dict: [String: Any]) -> AgentTodoItem.Status {
        if let statusRaw = (dict["status"] as? String) ?? (dict["state"] as? String) {
            let normalized = statusRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch normalized {
            case "done", "completed", "complete", "finished", "x":
                return .done
            case "in_progress", "inprogress", "in-progress", "active", "working", "running", "doing", "~":
                return .inProgress
            default:
                return .pending
            }
        }
        if let doneBool = strictJSONBool(dict["done"]), doneBool {
            return .done
        }
        if let completedBool = strictJSONBool(dict["completed"]), completedBool {
            return .done
        }
        return .pending
    }

    private static func parseTodoItemsFromMarkdown(_ text: String, maxItems: Int) -> [AgentTodoItem] {
        guard let checkboxRegex = try? NSRegularExpression(
            pattern: #"^\s*(?:[-*+]|\d+\.)\s*\[([ xX~/\->]?)\]\s*(.+)$"#,
            options: []
        ) else {
            return []
        }

        let lines = splitLinesNormalized(text)
        var items: [AgentTodoItem] = []

        for line in lines {
            guard items.count < maxItems else { break }
            guard let groups = firstRegexMatchGroups(checkboxRegex, in: line), groups.count >= 3 else {
                continue
            }
            let marker = groups[1].trimmingCharacters(in: .whitespaces).lowercased()
            let title = groups[2].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }

            let status: AgentTodoItem.Status
            switch marker {
            case "x":
                status = .done
            case "~", "/", "-", ">":
                status = .inProgress
            default:
                status = .pending
            }

            items.append(
                AgentTodoItem(
                    id: "todo-\(items.count + 1)",
                    title: title,
                    status: status
                )
            )
        }
        return items
    }

    // MARK: Shared Pure-Foundation Helpers

    private static func isJSONBool(_ value: Any) -> Bool {
        #if os(Linux)
        return value is Bool
        #else
        if let num = value as? NSNumber, type(of: num) == type(of: NSNumber(value: true)) {
            return true
        }
        return false
        #endif
    }

    private static func strictJSONBool(_ value: Any?) -> Bool? {
        guard let value, !(value is NSNull), isJSONBool(value) else { return nil }
        return value as? Bool
    }

    private static func strictJSONInt(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull), !isJSONBool(value) else { return nil }
        if let i = value as? Int { return i }
        if let i64 = value as? Int64 { return Int(exactly: i64) }
        if let u64 = value as? UInt64 { return Int(exactly: u64) }
        return nil
    }

    private static func splitLinesNormalized(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    private static func firstRegexMatchGroups(_ regex: NSRegularExpression, in text: String) -> [String]? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else {
            return nil
        }
        var groups: [String] = []
        groups.reserveCapacity(match.numberOfRanges)
        for i in 0..<match.numberOfRanges {
            let r = match.range(at: i)
            if r.location != NSNotFound, let swiftRange = Range(r, in: text) {
                groups.append(String(text[swiftRange]))
            } else {
                groups.append("")
            }
        }
        return groups
    }
}
