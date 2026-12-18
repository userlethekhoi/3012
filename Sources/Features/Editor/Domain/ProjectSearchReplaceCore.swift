import Foundation

public struct ProjectSearchMatch: Identifiable, Equatable, Sendable {
    public let id: String
    public let filePath: String
    public let lineNumber: Int
    public let lineText: String
    public let matchCount: Int

    public init(
        id: String? = nil,
        filePath: String,
        lineNumber: Int,
        lineText: String,
        matchCount: Int
    ) {
        self.id = id ?? "\(filePath):\(lineNumber)"
        self.filePath = filePath
        self.lineNumber = lineNumber
        self.lineText = lineText
        self.matchCount = matchCount
    }
}

public struct ProjectReplacePreview: Identifiable, Equatable, Sendable {
    public let id: String
    public let filePath: String
    public let matchCount: Int
    public let originalContent: String
    public let updatedContent: String

    public init(
        id: String? = nil,
        filePath: String,
        matchCount: Int,
        originalContent: String,
        updatedContent: String
    ) {
        self.id = id ?? filePath
        self.filePath = filePath
        self.matchCount = matchCount
        self.originalContent = originalContent
        self.updatedContent = updatedContent
    }
}

public enum ProjectSearchReplaceCore {
    public static func matchesGlob(_ path: String, pattern rawPattern: String) -> Bool {
        let tokens = rawPattern
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return true }

        let normalizedPath = normalizeRelativePath(path)
        let fileName = normalizedPath.split(separator: "/").last.map(String.init) ?? normalizedPath

        var positives: [String] = []
        var negatives: [String] = []
        for token in tokens {
            if token.hasPrefix("!") {
                let body = String(token.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    negatives.append(body)
                }
            } else {
                positives.append(token)
            }
        }

        if !positives.isEmpty {
            let matchedPositive = positives.contains { singleGlobMatches(path: normalizedPath, fileName: fileName, glob: $0) }
            if !matchedPositive {
                return false
            }
        }

        for neg in negatives {
            if singleGlobMatches(path: normalizedPath, fileName: fileName, glob: neg) {
                return false
            }
        }
        return true
    }

    public static func search(
        files: [(path: String, content: String)],
        query: String,
        isRegex: Bool,
        caseSensitive: Bool,
        globPattern: String,
        maxMatches: Int = 400
    ) -> [ProjectSearchMatch] {
        guard !query.isEmpty, maxMatches > 0 else { return [] }
        guard let regex = compileQueryRegex(query: query, isRegex: isRegex, caseSensitive: caseSensitive) else {
            return []
        }

        var results: [ProjectSearchMatch] = []
        for entry in files {
            if Task.isCancelled { return [] }
            let cleanPath = normalizeRelativePath(entry.path)
            guard !cleanPath.isEmpty,
                  !AgentContextSecretGuard.isSensitivePath(cleanPath),
                  matchesGlob(cleanPath, pattern: globPattern) else {
                continue
            }

            let normalizedContent = entry.content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let lines = normalizedContent.components(separatedBy: "\n")

            for (idx, line) in lines.enumerated() {
                if idx % 256 == 0 && Task.isCancelled { return [] }
                let nsLine = line as NSString
                let count = regex.numberOfMatches(
                    in: line,
                    options: [],
                    range: NSRange(location: 0, length: nsLine.length)
                )
                if count > 0 {
                    let lineNo = idx + 1
                    results.append(ProjectSearchMatch(
                        id: "\(cleanPath):\(lineNo)",
                        filePath: cleanPath,
                        lineNumber: lineNo,
                        lineText: String(line.prefix(240)),
                        matchCount: count
                    ))
                    if results.count >= maxMatches {
                        return results
                    }
                }
            }
        }
        return results
    }

    public static func previewReplace(
        files: [(path: String, content: String)],
        query: String,
        replacement: String,
        isRegex: Bool,
        caseSensitive: Bool,
        globPattern: String
    ) -> [ProjectReplacePreview] {
        guard !query.isEmpty else { return [] }
        guard let regex = compileQueryRegex(query: query, isRegex: isRegex, caseSensitive: caseSensitive) else {
            return []
        }
        let template = isRegex
            ? replacement
            : NSRegularExpression.escapedTemplate(for: replacement)

        var previews: [ProjectReplacePreview] = []
        for entry in files {
            if Task.isCancelled { return [] }
            let cleanPath = normalizeRelativePath(entry.path)
            guard !cleanPath.isEmpty,
                  !AgentContextSecretGuard.isSensitivePath(cleanPath),
                  matchesGlob(cleanPath, pattern: globPattern) else {
                continue
            }

            let nsContent = entry.content as NSString
            let fullRange = NSRange(location: 0, length: nsContent.length)
            let count = regex.numberOfMatches(in: entry.content, options: [], range: fullRange)
            guard count > 0 else { continue }

            let updated = regex.stringByReplacingMatches(
                in: entry.content,
                options: [],
                range: fullRange,
                withTemplate: template
            )
            if updated != entry.content {
                previews.append(ProjectReplacePreview(
                    id: cleanPath,
                    filePath: cleanPath,
                    matchCount: count,
                    originalContent: entry.content,
                    updatedContent: updated
                ))
            }
        }
        return previews
    }

    private static func compileQueryRegex(
        query: String,
        isRegex: Bool,
        caseSensitive: Bool
    ) -> NSRegularExpression? {
        let pattern = isRegex ? query : NSRegularExpression.escapedPattern(for: query)
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        return try? NSRegularExpression(pattern: pattern, options: options)
    }

    private static func normalizeRelativePath(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("./") {
            cleaned = String(cleaned.dropFirst(2))
        }
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        return cleaned
    }

    private static func singleGlobMatches(path: String, fileName: String, glob rawGlob: String) -> Bool {
        let glob = normalizeRelativePath(rawGlob)
        guard !glob.isEmpty else { return false }

        let hasSlash = glob.contains("/")
        let regexBody = globToRegexBody(glob, matchAcrossSlashes: hasSlash)
        let fullPattern = hasSlash ? "(?:^|/)\(regexBody)$" : "^\(regexBody)$"
        guard let regex = try? NSRegularExpression(pattern: fullPattern, options: [.caseInsensitive]) else {
            return false
        }
        let target = hasSlash ? path : fileName
        let nsTarget = target as NSString
        return regex.firstMatch(in: target, options: [], range: NSRange(location: 0, length: nsTarget.length)) != nil
    }

    private static func globToRegexBody(_ glob: String, matchAcrossSlashes: Bool) -> String {
        let chars = Array(glob)
        var out = ""
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "*" {
                if i + 1 < chars.count && chars[i + 1] == "*" {
                    out += ".*"
                    i += 2
                } else {
                    out += matchAcrossSlashes ? ".*" : "[^/]*"
                    i += 1
                }
            } else if ch == "?" {
                out += "[^/]"
                i += 1
            } else {
                out += NSRegularExpression.escapedPattern(for: String(ch))
                i += 1
            }
        }
        return out
    }
}

// MARK: - #11 Bookmarks & TODO/FIXME Explorer
