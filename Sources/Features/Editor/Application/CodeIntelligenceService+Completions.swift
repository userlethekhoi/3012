import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension CodeIntelligenceService {
    // MARK: - Smart VS Code IntelliSense (Fuzzy + CamelCase + Member Dot/Scope + Emmet + HTML Tag/Attr + Signature Hints)
    public func updateCompletions(
        in text: String,
        selectedRange: NSRange,
        language: CodeLanguage,
        snippets: [CodeSnippetItem],
        enabled: Bool
    ) {
        guard enabled, selectedRange.length == 0 else {
            clearCompletions()
            return
        }
        let nsText = text as NSString
        let cursor = min(max(0, selectedRange.location), nsText.length)
        guard cursor > 0 else {
            clearCompletions()
            return
        }

        // Update Live Function Parameter Signature Help
        updateSignatureHelp(nsText: nsText, cursor: cursor)

        let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
        let linePrefix = nsText.substring(with: NSRange(location: lineRange.location, length: cursor - lineRange.location))
        let lineEnd = lineRange.location + lineRange.length
        let lineSuffix = lineEnd > cursor ? nsText.substring(with: NSRange(location: cursor, length: lineEnd - cursor)) : ""

        let isTypingClosingTag = linePrefix.range(of: #"</[A-Za-z0-9-]*$"#, options: .regularExpression) != nil
        let effectiveLanguage = isTypingClosingTag
            ? language
            : Self.detectEmbeddedWebLanguage(nsText: nsText, cursor: cursor, baseLanguage: language)

        // 1. Check C/C++ #include <header> context
        if (effectiveLanguage == .c || effectiveLanguage == .cpp || effectiveLanguage == .objectiveC),
           let incMatch = linePrefix.range(of: #"#include\s*[<"][A-Za-z0-9_./]*$"#, options: .regularExpression) {
            let fullMatch = String(linePrefix[incMatch])
            let headerQuery: String
            if let openIdx = fullMatch.lastIndex(where: { $0 == "<" || $0 == "\"" }) {
                headerQuery = String(fullMatch[fullMatch.index(after: openIdx)...])
            } else {
                headerQuery = ""
            }
            let repRange = NSRange(location: cursor - (headerQuery as NSString).length, length: (headerQuery as NSString).length)
            let headers = [
                "iostream", "vector", "string", "algorithm", "unordered_map", "unordered_set",
                "map", "set", "queue", "stack", "deque", "cmath", "numeric", "memory",
                "functional", "iomanip", "sstream", "fstream", "optional", "variant",
                "bits/stdc++.h", "stdio.h", "stdlib.h", "stdint.h", "stdbool.h", "string.h"
            ]
            completions = headers.compactMap { h -> CompletionCandidate? in
                guard headerQuery.isEmpty || Self.fuzzyScore(query: headerQuery, candidate: h) > 0 else { return nil }
                let closing = fullMatch.contains("<") ? ">" : "\""
                return CompletionCandidate(
                    label: h,
                    rawTemplate: "\(h)\(closing)$0",
                    detail: "Standard Header",
                    kind: .module,
                    replaceRange: repRange,
                    score: 1000
                )
            }
            return
        }

        // 1.5 Deep Step-by-Step HTML / XML / JSX Context (<tag>, attributes, values, auto-close)
        if [.html, .xml, .vue, .svelte, .astro, .tsx].contains(effectiveLanguage) {
            let htmlContextResults = Self.htmlContextCompletions(
                nsText: nsText,
                linePrefix: linePrefix,
                lineSuffix: lineSuffix,
                cursor: cursor
            )
            if !htmlContextResults.isEmpty {
                completions = htmlContextResults
                return
            }

            if let emmet = Self.tryExpandEmmet(linePrefix: linePrefix, cursor: cursor) {
                completions = [emmet]
                return
            }
        }

        // 2. CSS Property Value Context (after `property: ...`)
        if effectiveLanguage == .css || effectiveLanguage == .scss {
            if let cssValMatches = Self.cssValueCompletions(linePrefix: linePrefix, cursor: cursor), !cssValMatches.isEmpty {
                completions = cssValMatches
                return
            }
        }

        // 3. Check Member Access Trigger (`.` or `->` or `::`)
        if let memberCtx = Self.extractMemberAccessContext(linePrefix: linePrefix, cursor: cursor) {
            let memberItems = Self.memberCatalog(receiver: memberCtx.receiver, accessor: memberCtx.accessor, language: effectiveLanguage)
            var matched: [CompletionCandidate] = []
            for item in memberItems {
                let sc = memberCtx.memberPrefix.isEmpty ? 950 : Self.fuzzyScore(query: memberCtx.memberPrefix, candidate: item.label)
                if sc > 0 {
                    matched.append(CompletionCandidate(
                        label: item.label,
                        rawTemplate: item.template,
                        detail: item.detail,
                        kind: item.kind,
                        replaceRange: memberCtx.replaceRange,
                        score: sc
                    ))
                }
            }
            if !matched.isEmpty {
                matched.sort { $0.score > $1.score }
                completions = Array(matched.prefix(10))
                return
            }
        }

        // 4. General Identifier / Keyword / Fuzzy Subsequence / CamelCase Scan (1+ characters)
        let allowHyphen = (effectiveLanguage == .css || effectiveLanguage == .scss)
        var start = cursor
        while start > 0 {
            let ch = nsText.character(at: start - 1)
            guard let scalar = UnicodeScalar(ch) else { break }
            let isIdent = CharacterSet.alphanumerics.contains(scalar)
                || scalar == "_" || scalar == "#" || scalar == "@" || scalar == "$" || scalar == "%"
                || (allowHyphen && scalar == "-")
            if isIdent {
                start -= 1
            } else {
                break
            }
        }

        let prefixLen = cursor - start
        guard prefixLen >= 1 else {
            if !completions.isEmpty { completions = [] }
            return
        }

        let replaceRange = NSRange(location: start, length: prefixLen)
        let prefix = nsText.substring(with: replaceRange)

        var results: [CompletionCandidate] = []
        var seenLabels = Set<String>()

        func addCandidate(label: String, template: String, detail: String, kind: CompletionKind, bonus: Int = 0) {
            guard label.lowercased() != prefix.lowercased() else { return }
            let baseScore = Self.fuzzyScore(query: prefix, candidate: label)
            guard baseScore > 0 else { return }
            guard seenLabels.insert(label).inserted else { return }
            let recencyBonus = recentAcceptedLabels.contains(label) ? 140 : 0
            results.append(CompletionCandidate(
                label: label,
                rawTemplate: template,
                detail: detail,
                kind: kind,
                replaceRange: replaceRange,
                score: baseScore + bonus + recencyBonus
            ))
        }

        // A. Built-in & OpenVSX Snippets
        for snip in snippets where (snip.language == "all" || snip.language.lowercased() == effectiveLanguage.defaultExtension.lowercased() || snip.language.lowercased() == effectiveLanguage.rawValue.lowercased()) {
            addCandidate(label: snip.prefix, template: snip.body, detail: snip.title, kind: .snippet, bonus: 110)
        }

        // B. Smart Language Templates, Keywords & Stdlib APIs
        for entry in Self.smartLanguageCatalog(for: effectiveLanguage) {
            addCandidate(label: entry.label, template: entry.template, detail: entry.detail, kind: entry.kind, bonus: (entry.kind == .snippet || entry.kind == .emmet) ? 95 : 45)
        }

        // C. Current File Symbols with Exact Signatures
        for sym in symbols {
            let tpl = sym.systemIcon == "function" ? "\(sym.name)($0)" : sym.name
            let k: CompletionKind = sym.systemIcon == "function" ? .function : .type
            addCandidate(label: sym.name, template: tpl, detail: sym.signature, kind: k, bonus: 80)
        }

        // D. Cross-File Workspace Symbols
        for wSym in workspaceSymbols {
            let tpl = wSym.kind == .function ? "\(wSym.name)($0)" : wSym.name
            addCandidate(label: wSym.name, template: tpl, detail: "\(wSym.signature) • \(wSym.fileName)", kind: wSym.kind, bonus: 50)
        }

        // E. Identifiers in Active Buffer (Variables, Parameters, Local Names)
        if let identRegex = try? NSRegularExpression(pattern: #"\b[A-Za-z_][A-Za-z0-9_]{2,}\b"#) {
            let scanLen = min(nsText.length, 75_000)
            let matches = identRegex.matches(in: text, range: NSRange(location: 0, length: scanLen))
            for m in matches {
                let word = nsText.substring(with: m.range)
                addCandidate(label: word, template: word, detail: "Local Identifier", kind: .variable, bonus: 25)
                if results.count >= 45 { break }
            }
        }

        results.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.label.count < b.label.count
        }

        completions = Array(results.prefix(12))
    }

    public func clearCompletions() {
        if !completions.isEmpty { completions = [] }
        if activeSignatureHint != nil { activeSignatureHint = nil }
    }

    // MARK: - Live Parameter Signature Hint (VS Code Parameter Callout)
    private func updateSignatureHelp(nsText: NSString, cursor: Int) {
        let clampedCursor = min(max(0, cursor), nsText.length)
        let lookbackStart = max(0, clampedCursor - 160)
        let slice = Self.safeUTF16Substring(in: nsText, from: lookbackStart, to: clampedCursor)
        // Walk backwards to find an unclosed '('
        var parenDepth = 0
        let chars = Array(slice)
        var openParenIdx: Int? = nil
        for i in stride(from: chars.count - 1, through: 0, by: -1) {
            let c = chars[i]
            if c == ")" { parenDepth += 1 }
            else if c == "(" {
                if parenDepth == 0 {
                    openParenIdx = i
                    break
                } else {
                    parenDepth -= 1
                }
            } else if c == ";" || c == "{" || c == "}" {
                break
            }
        }
        guard let pIdx = openParenIdx, pIdx > 0 else {
            activeSignatureHint = nil
            return
        }
        var nameStart = pIdx
        while nameStart > 0 && (chars[nameStart - 1].isLetter || chars[nameStart - 1].isNumber || chars[nameStart - 1] == "_") {
            nameStart -= 1
        }
        let fnName = String(chars[nameStart..<pIdx])
        guard !fnName.isEmpty, !["if", "for", "while", "switch", "catch"].contains(fnName) else {
            activeSignatureHint = nil
            return
        }
        if let localMatch = symbols.first(where: { $0.name == fnName }) {
            activeSignatureHint = localMatch.signature
        } else if let wsMatch = workspaceSymbols.first(where: { $0.name == fnName }) {
            activeSignatureHint = "\(wsMatch.signature)  [\(wsMatch.fileName)]"
        } else {
            activeSignatureHint = nil
        }
    }

    // MARK: - VS Code Fuzzy & CamelCase Subsequence Scorer
    public static func fuzzyScore(query: String, candidate: String) -> Int {
        guard !query.isEmpty else { return 500 }
        if candidate == query { return 0 }
        let qLower = query.lowercased()
        let cLower = candidate.lowercased()

        // 1. Exact Case Prefix
        if candidate.hasPrefix(query) {
            return 1200 - min(candidate.count, 60)
        }
        // 2. Case-Insensitive Prefix
        if cLower.hasPrefix(qLower) {
            return 1080 - min(candidate.count, 60)
        }
        // 3. Suffix after namespace/dot (e.g. "cout" matches "std::cout")
        if let sep = cLower.lastIndex(where: { $0 == ":" || $0 == "." }),
           cLower[cLower.index(after: sep)...].hasPrefix(qLower) {
            return 1020 - min(candidate.count, 60)
        }

        // 4. CamelCase / snake_case Acronym & Boundary Subsequence Match
        let qChars = Array(qLower)
        let origChars = Array(candidate)
        let cChars = Array(cLower)
        var qIdx = 0
        var boundaryHits = 0
        var consecutiveHits = 0
        var lastMatchIdx = -2

        for (cIdx, ch) in cChars.enumerated() {
            if qIdx < qChars.count && ch == qChars[qIdx] {
                let isBoundary = (cIdx == 0)
                    || origChars[cIdx].isUppercase
                    || (cIdx > 0 && ["_", ".", ":", "-"].contains(origChars[cIdx - 1]))
                if isBoundary { boundaryHits += 1 }
                if cIdx == lastMatchIdx + 1 { consecutiveHits += 1 }
                lastMatchIdx = cIdx
                qIdx += 1
            }
        }

        guard qIdx == qChars.count else { return 0 }

        if boundaryHits == qChars.count {
            // Pure camelCase / snake_case acronym match like "gEBI" -> "getElementById" or "pb" -> "push_back"
            return 940 - min(candidate.count, 60)
        }
        if cLower.contains(qLower) {
            return 800 - min(candidate.count, 60)
        }
        // Require at least half the characters to be boundary or consecutive to avoid noisy matches
        if boundaryHits + consecutiveHits >= max(1, qChars.count - 1) {
            return 640 + (boundaryHits * 25) + (consecutiveHits * 15) - min(candidate.count, 60)
        }
        return 0
    }
}
