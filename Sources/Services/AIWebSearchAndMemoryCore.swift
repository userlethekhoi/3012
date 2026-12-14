import Foundation

// MARK: - 1. Web Search Core

public struct AIWebSearchResult: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let url: String
    public let domain: String
    public let snippet: String

    public init(
        id: String? = nil,
        title: String,
        url: String,
        domain: String? = nil,
        snippet: String
    ) {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDomain: String
        if let explicitDomain = domain?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitDomain.isEmpty {
            resolvedDomain = explicitDomain.lowercased()
        } else {
            resolvedDomain = AIWebSearchCore.extractDomain(from: trimmedURL)
        }
        let resolvedID: String
        if let explicitID = id?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitID.isEmpty {
            resolvedID = explicitID
        } else if !trimmedURL.isEmpty {
            resolvedID = trimmedURL
        } else {
            resolvedID = UUID().uuidString
        }
        self.id = resolvedID
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.url = trimmedURL
        self.domain = resolvedDomain
        self.snippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum AIWebSearchCore {
    private static let maxQueryLength = 300
    private static let maxTitleLength = 160
    private static let maxSnippetLength = 320

    private static let secretPatterns: [String] = [
        #"-----BEGIN [^\n]*[\s\S]*?-----END [^\n]*"#,
        #"-----BEGIN [^\n]*"#,
        #"(?i)(?<![A-Za-z0-9])bearer[ \t]+[A-Za-z0-9._~+/=-]{12,}"#,
        #"eyJ[A-Za-z0-9_-]{15,}\.eyJ[A-Za-z0-9_-]{15,}(?:\.[A-Za-z0-9_-]*)?"#,
        #"(?<![A-Za-z0-9])github_pat_[A-Za-z0-9_-]{12,}"#,
        #"(?<![A-Za-z0-9])(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_-]{12,}"#,
        #"(?<![A-Za-z0-9])sk-(?:proj|ant|or-v1)-[A-Za-z0-9_-]{8,}"#,
        #"(?<![A-Za-z0-9])sk_[A-Za-z]+_[A-Za-z0-9_-]{8,}"#,
        #"(?<![A-Za-z0-9])sk-[A-Za-z0-9_-]{12,}"#,
        #"(?<![A-Za-z0-9])AIza[A-Za-z0-9_-]{12,}"#,
        #"(?<![A-Za-z0-9])AKIA[0-9A-Z]{16}"#,
        #"(?<![A-Za-z0-9])xox[baprs]-[A-Za-z0-9-]{10,}"#,
        #"(?<![A-Za-z0-9])(?:glpat-|gsk_)[A-Za-z0-9_-]{12,}"#
    ]

    public static func containsSecretLikeToken(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for pattern in secretPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            if regex.firstMatch(in: text, options: [], range: fullRange) != nil {
                return true
            }
        }
        return false
    }

    public static func sanitizeQuery(_ raw: String) -> String {
        var cleaned = raw
        for pattern in secretPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
        }
        cleaned = collapseWhitespace(cleaned)
        if cleaned.count > maxQueryLength {
            cleaned = String(cleaned.prefix(maxQueryLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    public static func extractDomain(from urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var host = URLComponents(string: trimmed)?.host
        if host == nil && !trimmed.contains("://") && !trimmed.hasPrefix("//") {
            host = URLComponents(string: "https://" + trimmed)?.host
        } else if host == nil && trimmed.hasPrefix("//") {
            host = URLComponents(string: "https:" + trimmed)?.host
        }

        guard var resolved = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !resolved.isEmpty else {
            return ""
        }
        while resolved.hasSuffix(".") {
            resolved.removeLast()
        }
        if resolved.hasPrefix("www.") && resolved.count > 4 {
            resolved = String(resolved.dropFirst(4))
        }
        return resolved
    }

    public static func decodeDuckDuckGoRedirectURL(_ rawHref: String) -> String? {
        let decodedHref = decodeEntitiesOnly(rawHref).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decodedHref.isEmpty else { return nil }

        var currentHref = decodedHref
        for _ in 0..<2 {
            let normalizedHref = normalizeDuckDuckGoCandidateHref(currentHref)
            guard let components = URLComponents(string: normalizedHref),
                  let host = components.host?.lowercased(),
                  !host.isEmpty else {
                return nil
            }

            let isDuckDuckGoHost = (host == "duckduckgo.com" || host.hasSuffix(".duckduckgo.com"))
            if !isDuckDuckGoHost {
                currentHref = normalizedHref
                break
            }

            let pathLower = components.path.lowercased()
            let isRedirectPath = isDuckDuckGoRedirectPath(pathLower)
            if let uddgValue = components.queryItems?.first(where: { $0.name.lowercased() == "uddg" })?.value {
                var target = decodeEntitiesOnly(uddgValue).trimmingCharacters(in: .whitespacesAndNewlines)
                let lowerTarget = target.lowercased()
                if (lowerTarget.hasPrefix("https%3a") || lowerTarget.hasPrefix("http%3a") || lowerTarget.hasPrefix("%2f")),
                   let unescaped = target.removingPercentEncoding {
                    target = unescaped.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard !target.isEmpty else { return nil }
                currentHref = target
                continue
            } else if isRedirectPath {
                // Reject internal DuckDuckGo tracker / ad redirects without a destination uddg parameter.
                return nil
            } else {
                currentHref = normalizedHref
                break
            }
        }

        let finalCandidate = normalizeDuckDuckGoCandidateHref(currentHref)
        guard let finalComponents = URLComponents(string: finalCandidate),
              let finalHost = finalComponents.host?.lowercased(),
              !finalHost.isEmpty else {
            return nil
        }
        let finalIsDDG = (finalHost == "duckduckgo.com" || finalHost.hasSuffix(".duckduckgo.com"))
        if finalIsDDG {
            let finalPath = finalComponents.path.lowercased()
            let hasUddg = finalComponents.queryItems?.contains(where: { $0.name.lowercased() == "uddg" }) ?? false
            if isDuckDuckGoRedirectPath(finalPath) || hasUddg {
                return nil
            }
        }

        guard AgentToolkitV3Core.isAllowedAgentHTTPURL(finalCandidate, allowedLiveServerPort: nil) else {
            return nil
        }
        return finalCandidate
    }

    private static func normalizeDuckDuckGoCandidateHref(_ href: String) -> String {
        if href.hasPrefix("//") {
            return "https:" + href
        }
        if href.hasPrefix("/l/?") || href.hasPrefix("/l?") {
            return "https://duckduckgo.com" + href
        }
        return href
    }

    private static func isDuckDuckGoRedirectPath(_ pathLower: String) -> Bool {
        pathLower == "/l/" || pathLower == "/l" || pathLower.hasPrefix("/l/")
            || pathLower == "/y.js" || pathLower.hasPrefix("/y.js")
    }

    public static func decodeHTMLEntities(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var working = text
        if let brRegex = try? NSRegularExpression(pattern: #"<br\s*/?>"#, options: [.caseInsensitive]) {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = brRegex.stringByReplacingMatches(in: working, options: [], range: range, withTemplate: " ")
        }
        if let tagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: []) {
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            working = tagRegex.stringByReplacingMatches(in: working, options: [], range: range, withTemplate: "")
        }
        return decodeEntitiesOnly(working)
    }

    public static func parseDuckDuckGoHTML(_ html: String, maxResults: Int = 5) -> [AIWebSearchResult] {
        guard !html.isEmpty else { return [] }
        let limit = max(1, min(maxResults, 10))

        guard let anchorRegex = try? NSRegularExpression(
            pattern: #"<a\b([^>]*)>([\s\S]*?)</a>"#,
            options: [.caseInsensitive]
        ),
        let snippetRegex = try? NSRegularExpression(
            pattern: #"<(a|div|td|span|p)\b([^>]*)>([\s\S]*?)</\1>"#,
            options: [.caseInsensitive]
        ) else {
            return []
        }

        struct CandidateAnchor {
            let startIndex: String.Index
            let endIndex: String.Index
            let href: String
            let titleHTML: String
        }

        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        let anchorMatches = anchorRegex.matches(in: html, options: [], range: fullRange)

        var candidates: [CandidateAnchor] = []
        for match in anchorMatches {
            guard match.numberOfRanges >= 3,
                  let wholeRange = Range(match.range(at: 0), in: html),
                  let attrsRange = Range(match.range(at: 1), in: html),
                  let bodyRange = Range(match.range(at: 2), in: html) else {
                continue
            }
            let attrs = String(html[attrsRange])
            let isResultAnchor = hasCSSClass("result__a", in: attrs) || hasCSSClass("result-link", in: attrs)
            guard isResultAnchor,
                  let href = extractHTMLAttribute("href", from: attrs),
                  !href.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            candidates.append(
                CandidateAnchor(
                    startIndex: wholeRange.lowerBound,
                    endIndex: wholeRange.upperBound,
                    href: href,
                    titleHTML: String(html[bodyRange])
                )
            )
        }

        guard !candidates.isEmpty else { return [] }

        var results: [AIWebSearchResult] = []
        var seenURLKeys: Set<String> = []

        for idx in candidates.indices {
            if results.count >= limit { break }
            let candidate = candidates[idx]
            guard let decodedURL = decodeDuckDuckGoRedirectURL(candidate.href) else {
                continue
            }
            let dedupeKey = normalizeURLForDeduplication(decodedURL)
            guard seenURLKeys.insert(dedupeKey).inserted else {
                continue
            }

            let domain = extractDomain(from: decodedURL)
            var title = collapseWhitespace(decodeHTMLEntities(candidate.titleHTML))
            if title.isEmpty {
                title = domain.isEmpty ? decodedURL : domain
            }
            title = truncateText(title, maxLength: maxTitleLength)

            let sliceEnd: String.Index
            if idx + 1 < candidates.count {
                sliceEnd = candidates[idx + 1].startIndex
            } else {
                sliceEnd = html.index(candidate.endIndex, offsetBy: 4000, limitedBy: html.endIndex) ?? html.endIndex
            }

            var snippet = ""
            if candidate.endIndex < sliceEnd {
                let slice = String(html[candidate.endIndex..<sliceEnd])
                let sliceRange = NSRange(slice.startIndex..<slice.endIndex, in: slice)
                let snippetMatches = snippetRegex.matches(in: slice, options: [], range: sliceRange)
                for sMatch in snippetMatches {
                    guard sMatch.numberOfRanges >= 4,
                          let sAttrsRange = Range(sMatch.range(at: 2), in: slice),
                          let sBodyRange = Range(sMatch.range(at: 3), in: slice) else {
                        continue
                    }
                    let sAttrs = String(slice[sAttrsRange])
                    if hasCSSClass("result__snippet", in: sAttrs) || hasCSSClass("result-snippet", in: sAttrs) {
                        snippet = truncateText(
                            collapseWhitespace(decodeHTMLEntities(String(slice[sBodyRange]))),
                            maxLength: maxSnippetLength
                        )
                        break
                    }
                }
            }

            results.append(
                AIWebSearchResult(
                    title: title,
                    url: decodedURL,
                    domain: domain,
                    snippet: snippet
                )
            )
        }

        return results
    }

    public static func formatSearchResultsForAgent(query: String, results: [AIWebSearchResult]) -> String {
        let cleanQuery = sanitizeQuery(query)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let headerQuery = cleanQuery.isEmpty ? (trimmedQuery.isEmpty ? "" : "[redacted]") : cleanQuery
        guard !results.isEmpty else {
            return "Web search for \"\(headerQuery)\": no results found."
        }

        var lines: [String] = []
        lines.append("Web search results for \"\(headerQuery)\":")
        for (index, item) in results.enumerated() {
            let domainSuffix = item.domain.isEmpty ? "" : " (\(item.domain))"
            lines.append("\(index + 1). \(item.title)\(domainSuffix)")
            lines.append("   URL: \(item.url)")
            if !item.snippet.isEmpty {
                lines.append("   \(item.snippet)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Private Helpers

    private static func decodeEntitiesOnly(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var output = ""
        output.reserveCapacity(text.count)

        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            if ch == "&" {
                let searchStart = text.index(after: index)
                let searchLimit = text.index(searchStart, offsetBy: 12, limitedBy: text.endIndex) ?? text.endIndex
                if let semi = text[searchStart..<searchLimit].firstIndex(of: ";") {
                    let token = String(text[searchStart..<semi])
                    if let decoded = decodeSingleHTMLEntity(token) {
                        output.append(decoded)
                        index = text.index(after: semi)
                        continue
                    }
                }
            }
            output.append(ch)
            index = text.index(after: index)
        }
        return output
    }

    private static func decodeSingleHTMLEntity(_ token: String) -> String? {
        guard !token.isEmpty else { return nil }
        if token.hasPrefix("#") {
            let rest = token.dropFirst()
            guard !rest.isEmpty else { return nil }
            let codePoint: UInt32?
            if rest.hasPrefix("x") || rest.hasPrefix("X") {
                codePoint = UInt32(rest.dropFirst(), radix: 16)
            } else {
                codePoint = UInt32(rest, radix: 10)
            }
            guard let value = codePoint, let scalar = UnicodeScalar(value) else { return nil }
            if value == 0xA0 { return " " }
            return String(scalar)
        }

        switch token {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        case "mdash": return "—"
        case "ndash": return "–"
        case "hellip": return "…"
        case "lsquo": return "‘"
        case "rsquo": return "’"
        case "ldquo": return "“"
        case "rdquo": return "”"
        case "middot": return "·"
        case "bull": return "•"
        case "copy": return "©"
        case "reg": return "®"
        case "trade": return "™"
        default: return nil
        }
    }

    private static func extractHTMLAttribute(_ name: String, from attrs: String) -> String? {
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"(?:^|\s)"# + escapedName + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(attrs.startIndex..<attrs.endIndex, in: attrs)
        guard let match = regex.firstMatch(in: attrs, options: [], range: range) else {
            return nil
        }
        for group in 1...3 where group < match.numberOfRanges {
            let groupRange = match.range(at: group)
            if groupRange.location != NSNotFound, let swiftRange = Range(groupRange, in: attrs) {
                return String(attrs[swiftRange])
            }
        }
        return nil
    }

    private static func hasCSSClass(_ targetClass: String, in attrs: String) -> Bool {
        guard let classValue = extractHTMLAttribute("class", from: attrs) else { return false }
        let targetLower = targetClass.lowercased()
        return classValue
            .split(whereSeparator: { $0.isWhitespace })
            .contains { $0.lowercased() == targetLower }
    }

    private static func normalizeURLForDeduplication(_ urlString: String) -> String {
        guard var components = URLComponents(string: urlString) else {
            return urlString.lowercased()
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        var path = components.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path == "/" {
            path = ""
        }
        components.path = path
        return components.string ?? urlString.lowercased()
    }

    fileprivate static func collapseWhitespace(_ text: String) -> String {
        let parts = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        return parts.joined(separator: " ")
    }

    private static func truncateText(_ text: String, maxLength: Int) -> String {
        guard maxLength > 0, text.count > maxLength else { return text }
        if maxLength == 1 { return "…" }
        let prefix = String(text.prefix(maxLength - 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix + "…"
    }
}

// MARK: - 2. AI Memory Core

public enum AIMemoryScope: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case global
    case project
}

public struct AIMemoryItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var content: String
    public var scope: AIMemoryScope
    public var workspacePath: String?
    public var isEnabled: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        content: String,
        scope: AIMemoryScope,
        workspacePath: String? = nil,
        isEnabled: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.content = content
        self.scope = scope
        self.workspacePath = workspacePath
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum AIMemoryValidationError: Error, Equatable, Sendable {
    case empty
    case tooLong(max: Int)
    case containsSecret
}

public enum AIMemoryCore {
    public static let maxContentLength = 600
    public static let rulesMarkerStart = "<!-- 3012-memory:start -->"
    public static let rulesMarkerEnd = "<!-- 3012-memory:end -->"

    public static func normalizeWorkspacePath(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !normalized.isEmpty else { return nil }
        if normalized.hasPrefix("/private/var/") || normalized.hasPrefix("/private/tmp/") {
            normalized = String(normalized.dropFirst("/private".count))
        }
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    public static func validateContent(_ raw: String) -> Result<String, AIMemoryValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.empty)
        }
        guard trimmed.count <= maxContentLength else {
            return .failure(.tooLong(max: maxContentLength))
        }
        if AIWebSearchCore.containsSecretLikeToken(trimmed) {
            return .failure(.containsSecret)
        }
        return .success(trimmed)
    }

    public static func renderPromptSection(
        items: [AIMemoryItem],
        workspacePath: String?,
        maxCharacters: Int = 1800
    ) -> String {
        guard maxCharacters > 0 else { return "" }
        let normalizedTarget = normalizeWorkspacePath(workspacePath)

        let matching = items.filter { item in
            guard item.isEnabled else { return false }
            switch item.scope {
            case .global:
                return true
            case .project:
                guard let normalizedTarget,
                      let itemPath = normalizeWorkspacePath(item.workspacePath) else {
                    return false
                }
                return itemPath == normalizedTarget
            }
        }

        guard !matching.isEmpty else { return "" }

        let ordered = matching.filter { $0.scope == .global } + matching.filter { $0.scope == .project }

        var uniqueLines: [String] = []
        var seenKeys: Set<String> = []
        for item in ordered {
            guard case .success(let valid) = validateContent(item.content) else { continue }
            let singleLine = AIWebSearchCore.collapseWhitespace(valid)
            guard !singleLine.isEmpty else { continue }
            let dedupeKey = singleLine.lowercased()
            if seenKeys.insert(dedupeKey).inserted {
                uniqueLines.append(singleLine)
            }
        }

        guard !uniqueLines.isEmpty else { return "" }

        let header = "User & Project Preferences:"
        guard header.count < maxCharacters else { return "" }

        var output = header
        var appendedCount = 0

        for line in uniqueLines {
            let bullet = "\n- \(line)"
            if output.count + bullet.count <= maxCharacters {
                output.append(bullet)
                appendedCount += 1
            } else if appendedCount == 0 {
                let remaining = maxCharacters - output.count - 3 // "\n- "
                if remaining >= 8 {
                    let clipped = String(line.prefix(remaining - 1)).trimmingCharacters(in: .whitespaces)
                    output.append("\n- \(clipped)…")
                    appendedCount += 1
                }
                break
            } else {
                break
            }
        }

        return appendedCount > 0 ? output : ""
    }

    public static func parseRulesMarkdown(_ markdown: String) -> [String] {
        guard !markdown.isEmpty else { return [] }
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var inCodeFence = false
        var inHTMLComment = false
        var parsed: [String] = []
        var seen: Set<String> = []

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }

            if inHTMLComment {
                if trimmed.contains("-->") {
                    inHTMLComment = false
                }
                continue
            }
            if trimmed.hasPrefix("<!--") {
                if !trimmed.contains("-->") {
                    inHTMLComment = true
                }
                continue
            }

            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            let bulletBody: String?
            if trimmed.hasPrefix("- ") {
                bulletBody = String(trimmed.dropFirst(2))
            } else if trimmed.hasPrefix("* ") {
                bulletBody = String(trimmed.dropFirst(2))
            } else {
                bulletBody = nil
            }

            guard let candidate = bulletBody,
                  case .success(let valid) = validateContent(candidate) else {
                continue
            }
            let key = AIWebSearchCore.collapseWhitespace(valid).lowercased()
            if seen.insert(key).inserted {
                parsed.append(valid)
            }
        }

        return parsed
    }

    public static func stripManagedRulesBlock(_ markdown: String) -> String {
        guard !markdown.isEmpty,
              markdown.contains(rulesMarkerStart) else {
            return markdown
        }

        var working = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var didStrip = false

        while let startRange = working.range(of: rulesMarkerStart),
              let endRange = working.range(of: rulesMarkerEnd, range: startRange.upperBound..<working.endIndex) {
            var lineLower = startRange.lowerBound
            while lineLower > working.startIndex {
                let prev = working.index(before: lineLower)
                if working[prev] == " " || working[prev] == "\t" {
                    lineLower = prev
                } else {
                    break
                }
            }
            let isLineStart = (lineLower == working.startIndex) || (working[working.index(before: lineLower)] == "\n")

            var lineUpper = endRange.upperBound
            while lineUpper < working.endIndex && (working[lineUpper] == " " || working[lineUpper] == "\t") {
                lineUpper = working.index(after: lineUpper)
            }
            let isLineEnd = (lineUpper == working.endIndex) || (working[lineUpper] == "\n")

            if isLineStart && isLineEnd {
                if lineUpper < working.endIndex && working[lineUpper] == "\n" {
                    lineUpper = working.index(after: lineUpper)
                }
                working.removeSubrange(lineLower..<lineUpper)
            } else {
                working.removeSubrange(startRange.lowerBound..<endRange.upperBound)
            }
            didStrip = true
        }

        guard didStrip else {
            return markdown
        }

        while working.contains("\n\n\n") {
            working = working.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        return working.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func mergeIntoRulesMarkdown(existing: String, projectMemories: [AIMemoryItem]) -> String {
        let externalRules = parseRulesMarkdown(stripManagedRulesBlock(existing))
        var seen = Set(
            externalRules.map { AIWebSearchCore.collapseWhitespace($0).lowercased() }
        )

        var bullets: [String] = []
        for item in projectMemories where item.isEnabled {
            guard case .success(let valid) = validateContent(item.content) else { continue }
            let singleLine = AIWebSearchCore.collapseWhitespace(valid)
            guard !singleLine.isEmpty else { continue }
            if seen.insert(singleLine.lowercased()).inserted {
                bullets.append("- \(singleLine)")
            }
        }

        let managedBlock: String
        if bullets.isEmpty {
            managedBlock = "\(rulesMarkerStart)\n\(rulesMarkerEnd)"
        } else {
            managedBlock = ([rulesMarkerStart, "## Project Memory"] + bullets + [rulesMarkerEnd]).joined(separator: "\n")
        }

        if let startRange = existing.range(of: rulesMarkerStart),
           let endRange = existing.range(of: rulesMarkerEnd, range: startRange.upperBound..<existing.endIndex) {
            let prefix = existing[..<startRange.lowerBound]
            let suffix = existing[endRange.upperBound...]
            return String(prefix) + managedBlock + String(suffix)
        }

        if bullets.isEmpty {
            return existing
        }

        let trimmedRight = existing.replacingOccurrences(
            of: #"[ \t\r\n]+$"#,
            with: "",
            options: .regularExpression
        )
        if trimmedRight.isEmpty {
            return managedBlock + "\n"
        }
        return trimmedRight + "\n\n" + managedBlock + "\n"
    }
}

// MARK: - 3. Deep Chat Search & Markdown Export Core

public struct AIChatExportMessage: Equatable, Sendable {
    public let role: String
    public let text: String
    public let timestamp: Date
    public let modelLabel: String?
    public let citations: [AIWebSearchResult]

    public init(
        role: String,
        text: String,
        timestamp: Date,
        modelLabel: String? = nil,
        citations: [AIWebSearchResult] = []
    ) {
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.modelLabel = modelLabel
        self.citations = citations
    }
}

public enum AIChatHistorySearchCore {
    public static func makeExcerpt(text: String, query: String, maxLength: Int = 92) -> String? {
        let singleLine = AIWebSearchCore.collapseWhitespace(text)
        let cleanQuery = AIWebSearchCore.collapseWhitespace(query)
        guard !singleLine.isEmpty, !cleanQuery.isEmpty else { return nil }

        let foldedText = singleLine
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")
        let foldedQuery = cleanQuery
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")

        guard let matchRange = foldedText.range(
            of: foldedQuery,
            options: [.caseInsensitive, .diacriticInsensitive]
        ) else {
            return nil
        }

        let limit = max(12, maxLength)
        let chars = Array(singleLine)
        if chars.count <= limit {
            return singleLine
        }

        let matchStart = min(chars.count, foldedText.distance(from: foldedText.startIndex, to: matchRange.lowerBound))
        let matchEnd = min(chars.count, foldedText.distance(from: foldedText.startIndex, to: matchRange.upperBound))
        let matchLength = max(1, matchEnd - matchStart)

        let matchCenter = matchStart + (matchLength / 2)
        var windowStart = max(0, min(chars.count - limit, matchCenter - (limit / 2)))
        var windowEnd = min(chars.count, windowStart + limit)

        let clippedLeading = windowStart > 0
        let clippedTrailing = windowEnd < chars.count
        let ellipsisCost = (clippedLeading ? 1 : 0) + (clippedTrailing ? 1 : 0)
        let contentBudget = max(1, limit - ellipsisCost)

        if windowEnd - windowStart > contentBudget {
            if !clippedLeading {
                windowEnd = min(chars.count, windowStart + contentBudget)
            } else if !clippedTrailing {
                windowStart = max(0, windowEnd - contentBudget)
            } else {
                let trimTotal = (windowEnd - windowStart) - contentBudget
                let trimLeft = trimTotal / 2
                let trimRight = trimTotal - trimLeft
                windowStart += trimLeft
                windowEnd -= trimRight
            }
        }

        let slice = String(chars[windowStart..<windowEnd]).trimmingCharacters(in: .whitespaces)
        return (clippedLeading ? "…" : "") + slice + (clippedTrailing ? "…" : "")
    }

    public static func exportSessionMarkdown(
        title: String,
        modelName: String?,
        messages: [AIChatExportMessage]
    ) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let headingTitle = cleanTitle.isEmpty ? "Untitled Chat" : cleanTitle

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"

        var sections: [String] = []
        sections.append("# \(headingTitle)")

        var metadataLines: [String] = []
        if let model = modelName?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            metadataLines.append("- Model: `\(model)`")
        }
        metadataLines.append("- Messages: \(messages.count)")
        sections.append(metadataLines.joined(separator: "\n"))
        sections.append("---")

        for message in messages {
            let roleHeading = normalizedRoleHeading(message.role)
            let timestampText = formatter.string(from: message.timestamp)
            let modelSuffix: String
            if let label = message.modelLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                modelSuffix = " (`\(label)`)"
            } else {
                modelSuffix = ""
            }

            var blockLines: [String] = []
            blockLines.append("### \(roleHeading)\(modelSuffix) — \(timestampText)")
            blockLines.append("")

            let bodyText = message.text.trimmingCharacters(in: .newlines)
            blockLines.append(bodyText.isEmpty ? "_(Empty message)_" : bodyText)

            if !message.citations.isEmpty {
                blockLines.append("")
                blockLines.append("#### Sources")
                for citation in message.citations {
                    let safeTitle = citation.title
                        .replacingOccurrences(of: "[", with: "\\[")
                        .replacingOccurrences(of: "]", with: "\\]")
                    let linkLabel = safeTitle.isEmpty ? citation.url : safeTitle
                    if citation.domain.isEmpty {
                        blockLines.append("- [\(linkLabel)](\(citation.url))")
                    } else {
                        blockLines.append("- [\(linkLabel)](\(citation.url)) — \(citation.domain)")
                    }
                }
            }

            sections.append(blockLines.joined(separator: "\n"))
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    public static func safeExportFilename(title: String) -> String {
        let folded = title
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()

        var slug = ""
        slug.reserveCapacity(min(folded.count, 64))
        var previousWasDash = false

        for scalar in folded.unicodeScalars {
            let isLowerAlpha = (scalar.value >= 97 && scalar.value <= 122)
            let isDigit = (scalar.value >= 48 && scalar.value <= 57)
            if isLowerAlpha || isDigit {
                slug.append(Character(scalar))
                previousWasDash = false
            } else if !slug.isEmpty && !previousWasDash {
                slug.append("-")
                previousWasDash = true
            }
            if slug.count >= 64 { break }
        }

        while slug.hasSuffix("-") {
            slug.removeLast()
        }

        let base = slug.isEmpty ? "chat-export" : slug
        return "\(base).md"
    }

    private static func normalizedRoleHeading(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "user": return "User"
        case "assistant": return "Assistant"
        case "system": return "System"
        case "": return "Message"
        default:
            return trimmed.prefix(1).uppercased() + String(trimmed.dropFirst())
        }
    }
}

// MARK: - 4. Quota-Aware Smart Fallback Core

public struct AIQuotaFallbackCandidate: Equatable, Sendable {
    public let profileID: UUID
    public let displayName: String
    public let modelID: String
    public let isBusiness: Bool
    public let isFreeTier: Bool
    public let usedFraction: Double
    public let isReady: Bool
    public let isolationBoundaryID: String?

    public init(
        profileID: UUID,
        displayName: String,
        modelID: String,
        isBusiness: Bool,
        isFreeTier: Bool,
        usedFraction: Double,
        isReady: Bool,
        isolationBoundaryID: String? = nil
    ) {
        self.profileID = profileID
        self.displayName = displayName
        self.modelID = modelID
        self.isBusiness = isBusiness
        self.isFreeTier = isFreeTier
        self.usedFraction = usedFraction
        self.isReady = isReady
        let trimmedBoundary = isolationBoundaryID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isolationBoundaryID = (trimmedBoundary?.isEmpty == false) ? trimmedBoundary : nil
    }
}

public struct AIQuotaFallbackRecommendation: Identifiable, Equatable, Sendable {
    public var id: UUID { targetProfileID }
    public let targetProfileID: UUID
    public let targetDisplayName: String
    public let targetModelID: String
    public let reason: String
    public let crossesBusinessBoundary: Bool

    public init(
        targetProfileID: UUID,
        targetDisplayName: String,
        targetModelID: String,
        reason: String,
        crossesBusinessBoundary: Bool
    ) {
        self.targetProfileID = targetProfileID
        self.targetDisplayName = targetDisplayName
        self.targetModelID = targetModelID
        self.reason = reason
        self.crossesBusinessBoundary = crossesBusinessBoundary
    }
}

public enum AIQuotaFallbackCore {
    private static let quotaKeywords: [String] = [
        "rate limit",
        "rate_limit",
        "ratelimit",
        "quota",
        "too many requests",
        "retry-after",
        "insufficient_quota",
        "overloaded",
        "limit reached",
        "hạn mức",
        "han muc"
    ]

    public static func isQuotaOrRateLimitError(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }

        if quotaKeywords.contains(where: { lower.contains($0) }) {
            return true
        }

        if let regex = try? NSRegularExpression(pattern: #"(?<![0-9])429(?![0-9])"#, options: []) {
            let range = NSRange(lower.startIndex..<lower.endIndex, in: lower)
            if regex.firstMatch(in: lower, options: [], range: range) != nil {
                return true
            }
        }
        return false
    }

    public static func recommendFallback(
        activeProfileID: UUID,
        activeIsBusiness: Bool,
        activeUsedFraction: Double,
        errorText: String?,
        candidates: [AIQuotaFallbackCandidate],
        isVietnamese: Bool,
        activeIsolationBoundaryID: String? = nil
    ) -> AIQuotaFallbackRecommendation? {
        let isRateLimitError = isQuotaOrRateLimitError(errorText ?? "")
        let isNearQuotaExhaustion = activeUsedFraction.isFinite && activeUsedFraction >= 0.95
        guard isNearQuotaExhaustion || isRateLimitError else {
            return nil
        }

        let eligible = candidates.filter { candidate in
            candidate.profileID != activeProfileID
                && candidate.isReady
                && candidate.usedFraction.isFinite
                && candidate.usedFraction < 0.85
        }
        guard !eligible.isEmpty else { return nil }

        let trimmedActiveBoundary = activeIsolationBoundaryID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveActiveBoundary = (trimmedActiveBoundary?.isEmpty == false) ? trimmedActiveBoundary : nil

        let crossesBoundaryFor: (AIQuotaFallbackCandidate) -> Bool = { candidate in
            if candidate.isBusiness != activeIsBusiness {
                return true
            }
            if activeIsBusiness && candidate.isBusiness,
               let activeOrg = effectiveActiveBoundary,
               let candidateOrg = candidate.isolationBoundaryID,
               activeOrg != candidateOrg {
                return true
            }
            return false
        }

        let sameBoundary = eligible.filter { !crossesBoundaryFor($0) }
        let crossBoundary = eligible.filter { crossesBoundaryFor($0) }

        let rankSort: (AIQuotaFallbackCandidate, AIQuotaFallbackCandidate) -> Bool = { lhs, rhs in
            if lhs.usedFraction != rhs.usedFraction {
                return lhs.usedFraction < rhs.usedFraction
            }
            if lhs.isFreeTier != rhs.isFreeTier {
                return !lhs.isFreeTier
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }

        let exactOrgMatches: [AIQuotaFallbackCandidate]
        let sameBoundaryFallback: [AIQuotaFallbackCandidate]
        if activeIsBusiness, let activeOrg = effectiveActiveBoundary {
            exactOrgMatches = sameBoundary.filter { $0.isolationBoundaryID == activeOrg }
            sameBoundaryFallback = sameBoundary.filter { $0.isolationBoundaryID != activeOrg }
        } else {
            exactOrgMatches = sameBoundary
            sameBoundaryFallback = []
        }

        let selected: AIQuotaFallbackCandidate
        let crossesBoundary: Bool

        if let exactMatch = exactOrgMatches.sorted(by: rankSort).first {
            selected = exactMatch
            crossesBoundary = false
        } else if let sameBest = sameBoundaryFallback.sorted(by: rankSort).first {
            selected = sameBest
            crossesBoundary = false
        } else if let crossBest = crossBoundary.sorted(by: rankSort).first {
            selected = crossBest
            crossesBoundary = true
        } else {
            return nil
        }

        let usedPercent = Int((max(0.0, min(1.0, selected.usedFraction)) * 100.0).rounded())
        let reason: String
        if crossesBoundary {
            if activeIsBusiness && selected.isBusiness {
                if isVietnamese {
                    reason = isRateLimitError
                        ? "Tổ chức công việc hiện tại gặp giới hạn tốc độ — gợi ý chuyển sang hồ sơ công việc khác \(selected.displayName) (\(usedPercent)% đã dùng)."
                        : "Hạn mức tổ chức công việc hiện tại gần hết — gợi ý chuyển sang hồ sơ công việc khác \(selected.displayName) (\(usedPercent)% đã dùng)."
                } else {
                    reason = isRateLimitError
                        ? "Current business organization hit a rate limit — fallback to different business profile \(selected.displayName) (\(usedPercent)% used)."
                        : "Current business organization quota nearly exhausted — fallback to different business profile \(selected.displayName) (\(usedPercent)% used)."
                }
            } else if activeIsBusiness {
                if isVietnamese {
                    reason = isRateLimitError
                        ? "Tài khoản công việc gặp giới hạn tốc độ — gợi ý chuyển sang hồ sơ cá nhân \(selected.displayName) (\(usedPercent)% đã dùng)."
                        : "Hạn mức công việc gần hết — gợi ý chuyển sang hồ sơ cá nhân \(selected.displayName) (\(usedPercent)% đã dùng)."
                } else {
                    reason = isRateLimitError
                        ? "Business profile hit a rate limit — fallback to personal profile \(selected.displayName) (\(usedPercent)% used)."
                        : "Business quota nearly exhausted — fallback to personal profile \(selected.displayName) (\(usedPercent)% used)."
                }
            } else {
                if isVietnamese {
                    reason = isRateLimitError
                        ? "Hồ sơ cá nhân gặp giới hạn tốc độ — chỉ còn hồ sơ công việc \(selected.displayName) sẵn sàng (\(usedPercent)% đã dùng)."
                        : "Hạn mức cá nhân gần hết — chỉ còn hồ sơ công việc \(selected.displayName) sẵn sàng (\(usedPercent)% đã dùng)."
                } else {
                    reason = isRateLimitError
                        ? "Personal profile hit a rate limit — only business profile \(selected.displayName) is ready (\(usedPercent)% used)."
                        : "Personal quota nearly exhausted — only business profile \(selected.displayName) is ready (\(usedPercent)% used)."
                }
            }
        } else {
            if isVietnamese {
                reason = isRateLimitError
                    ? "Gặp giới hạn tốc độ (429) — chuyển sang \(selected.displayName) (\(usedPercent)% đã dùng)."
                    : "Hạn mức gần đầy (≥95%) — chuyển sang \(selected.displayName) (\(usedPercent)% đã dùng)."
            } else {
                reason = isRateLimitError
                    ? "Rate limit hit — switch to \(selected.displayName) (\(usedPercent)% used)."
                    : "Quota nearly full (≥95%) — switch to \(selected.displayName) (\(usedPercent)% used)."
            }
        }

        return AIQuotaFallbackRecommendation(
            targetProfileID: selected.profileID,
            targetDisplayName: selected.displayName,
            targetModelID: selected.modelID,
            reason: reason,
            crossesBusinessBoundary: crossesBoundary
        )
    }
}
