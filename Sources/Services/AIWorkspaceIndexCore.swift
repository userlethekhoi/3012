import Foundation

// MARK: - #1 Local Codebase Semantic Index & Call Graph

public struct SymbolDefinition: Equatable, Hashable, Sendable {
    public let name: String
    public let kind: String
    public let filePath: String
    public let lineNumber: Int

    public init(name: String, kind: String, filePath: String, lineNumber: Int) {
        self.name = name
        self.kind = kind
        self.filePath = filePath
        self.lineNumber = lineNumber
    }
}

public struct SemanticSearchHit: Identifiable, Equatable, Sendable {
    public let id: String
    public let filePath: String
    public let score: Double
    public let matchedTerms: [String]
    public let symbols: [String]
    public let snippet: String

    public init(
        id: String? = nil,
        filePath: String,
        score: Double,
        matchedTerms: [String],
        symbols: [String],
        snippet: String
    ) {
        self.id = id ?? filePath
        self.filePath = filePath
        self.score = score
        self.matchedTerms = matchedTerms
        self.symbols = symbols
        self.snippet = snippet
    }
}

/// Pure-Swift local BM25 semantic code search index, symbol extractor, and caller→callee graph.
/// Automatically excludes secret/credential paths via `AgentContextSecretGuard`.
public final class CodebaseSemanticIndex: @unchecked Sendable {
    private struct IndexedDocument {
        let filePath: String
        let lines: [String]
        let termFrequencies: [String: Int]
        let docLength: Int
        let symbols: [SymbolDefinition]
        let symbolNamesLower: Set<String>
    }

    private let lock = NSLock()
    private var documents: [IndexedDocument] = []
    private var documentFrequency: [String: Int] = [:]
    private var averageDocLength: Double = 1.0
    private var allSymbolsStorage: [SymbolDefinition] = []
    private var callGraphStorage: [String: Set<String>] = [:]

    public init() {}

    public var callGraph: [String: Set<String>] {
        lock.lock()
        defer { lock.unlock() }
        return callGraphStorage
    }

    public var indexedFileCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return documents.count
    }

    public var symbolDefinitions: [SymbolDefinition] {
        lock.lock()
        defer { lock.unlock() }
        return allSymbolsStorage
    }

    public func index(files: [(path: String, content: String)]) {
        var newDocs: [IndexedDocument] = []
        var newDF: [String: Int] = [:]
        var newAllSymbols: [SymbolDefinition] = []
        var totalLength = 0

        for entry in files {
            let cleanPath = entry.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanPath.isEmpty else { continue }
            guard !AgentContextSecretGuard.isSensitivePath(cleanPath) else { continue }
            guard !entry.content.contains("\0") else { continue }

            let normalized = entry.content.replacingOccurrences(of: "\r\n", with: "\n")
            let lines = normalized.components(separatedBy: "\n")
            let symbols = Self.extractSymbols(from: lines, filePath: cleanPath)
            newAllSymbols.append(contentsOf: symbols)

            var tokens = Self.tokenizeForBM25(cleanPath)
            tokens.append(contentsOf: Self.tokenizeForBM25(normalized))
            for sym in symbols {
                tokens.append(contentsOf: Self.tokenizeForBM25(sym.name))
            }

            var tf: [String: Int] = [:]
            for token in tokens {
                tf[token, default: 0] += 1
            }
            for uniqueTerm in tf.keys {
                newDF[uniqueTerm, default: 0] += 1
            }

            let docLen = max(1, tokens.count)
            totalLength += docLen

            let symbolNamesLower = Set(symbols.map { $0.name.lowercased() })
            newDocs.append(IndexedDocument(
                filePath: cleanPath,
                lines: lines,
                termFrequencies: tf,
                docLength: docLen,
                symbols: symbols,
                symbolNamesLower: symbolNamesLower
            ))
        }

        let avgLen = newDocs.isEmpty ? 1.0 : Double(totalLength) / Double(newDocs.count)
        let builtCallGraph = Self.buildCallGraph(documents: newDocs, allSymbols: newAllSymbols)

        lock.lock()
        self.documents = newDocs
        self.documentFrequency = newDF
        self.averageDocLength = avgLen
        self.allSymbolsStorage = newAllSymbols
        self.callGraphStorage = builtCallGraph
        lock.unlock()
    }

    public func query(_ text: String, topK: Int = 6) -> [SemanticSearchHit] {
        let queryTerms = Array(Set(Self.tokenizeForBM25(text))).sorted()
        guard !queryTerms.isEmpty else { return [] }

        lock.lock()
        let docs = self.documents
        let dfMap = self.documentFrequency
        let avgDL = self.averageDocLength
        lock.unlock()

        guard !docs.isEmpty else { return [] }
        let nDocs = Double(docs.count)
        let k1 = 1.5
        let b = 0.75

        var hits: [SemanticSearchHit] = []
        for doc in docs {
            var score = 0.0
            var matched: [String] = []
            let dl = Double(doc.docLength)

            for term in queryTerms {
                guard let tfInt = doc.termFrequencies[term], tfInt > 0 else { continue }
                matched.append(term)
                let tf = Double(tfInt)
                let df = Double(dfMap[term] ?? 1)
                let idf = log(((nDocs - df + 0.5) / (df + 0.5)) + 1.0)
                let denom = tf + k1 * (1.0 - b + b * (dl / max(1.0, avgDL)))
                score += idf * ((tf * (k1 + 1.0)) / max(0.0001, denom))

                if doc.symbolNamesLower.contains(term) {
                    score += 1.25
                }
            }

            guard score > 0.0, !matched.isEmpty else { continue }
            let snippet = Self.extractBestSnippet(lines: doc.lines, matchedTerms: matched)
            let symbolNames = Array(doc.symbols.prefix(8).map(\.name))
            hits.append(SemanticSearchHit(
                filePath: doc.filePath,
                score: (score * 1000.0).rounded() / 1000.0,
                matchedTerms: matched.sorted(),
                symbols: symbolNames,
                snippet: snippet
            ))
        }

        hits.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.filePath < rhs.filePath
        }
        return Array(hits.prefix(max(1, topK)))
    }

    public func callers(of symbolName: String) -> [String] {
        let trimmed = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        lock.lock()
        let exact = callGraphStorage[trimmed]
        let fallback: Set<String>?
        if exact == nil {
            let lower = trimmed.lowercased()
            var merged: Set<String> = []
            for (key, value) in callGraphStorage where key.lowercased() == lower {
                merged.formUnion(value)
            }
            fallback = merged.isEmpty ? nil : merged
        } else {
            fallback = nil
        }
        lock.unlock()

        let resolved = exact ?? fallback ?? []
        return resolved.sorted()
    }

    // MARK: - Tokenization & Parsing Helpers

    static func tokenizeForBM25(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""

        func flushWord(_ word: String) {
            guard word.count >= 2 else { return }
            let lower = word.lowercased()
            result.append(lower)
            let subParts = splitIdentifierParts(word)
            if subParts.count > 1 {
                for part in subParts where part.count >= 2 {
                    let lowPart = part.lowercased()
                    if lowPart != lower {
                        result.append(lowPart)
                    }
                }
            }
        }

        for scalar in text.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                flushWord(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            flushWord(current)
        }
        return result
    }

    private static func splitIdentifierParts(_ word: String) -> [String] {
        var parts: [String] = []
        for snakePiece in word.split(separator: "_", omittingEmptySubsequences: true) {
            let chars = Array(snakePiece)
            var start = 0
            for idx in 1..<chars.count {
                let prev = chars[idx - 1]
                let curr = chars[idx]
                let nextIsLower = (idx + 1 < chars.count) && chars[idx + 1].isLowercase
                let splitBoundary = (prev.isLowercase && curr.isUppercase)
                    || (prev.isUppercase && curr.isUppercase && nextIsLower)
                    || (prev.isLetter && curr.isNumber)
                    || (prev.isNumber && curr.isLetter)
                if splitBoundary {
                    parts.append(String(chars[start..<idx]))
                    start = idx
                }
            }
            if start < chars.count {
                parts.append(String(chars[start..<chars.count]))
            }
        }
        return parts
    }

    private static let declPatterns: [(kindOverride: String?, regex: NSRegularExpression)] = {
        let specs: [(String?, String)] = [
            ("func", #"^\s*(?:(?:public|private|internal|fileprivate|open|override)\s+)*class\s+func\s+([A-Za-z_][A-Za-z0-9_]*)"#),
            (nil, #"^\s*(?:(?:public|private|internal|fileprivate|open|final|static|override|mutating|nonmutating|async|export|default|abstract|declare|inline|extern)\s+)*(func|class|struct|enum|protocol|actor|interface|trait|function)\s+([A-Za-z_][A-Za-z0-9_]*)"#),
            ("def", #"^\s*(?:async\s+)?def\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#),
            ("func", #"^\s*(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)"#),
            ("func", #"^\s*func\s*\([^)]*\)\s*([A-Za-z_][A-Za-z0-9_]*)\s*\("#),
            (nil, #"^\s*(?:export\s+)?(const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*=\s*(?:async\s+)?(?:\([^)]*\)|[A-Za-z_$][A-Za-z0-9_$]*)\s*=>"#),
            (nil, #"^\s*(?:export\s+)?(const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*=\s*(?:async\s+)?function\b"#)
        ]
        var compiled: [(String?, NSRegularExpression)] = []
        for (override, pattern) in specs {
            if let rx = try? NSRegularExpression(pattern: pattern, options: []) {
                compiled.append((override, rx))
            }
        }
        return compiled
    }()

    static func extractSymbols(from lines: [String], filePath: String) -> [SymbolDefinition] {
        var found: [SymbolDefinition] = []
        var seen: Set<String> = []

        for (zeroIdx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty
                || trimmed.hasPrefix("//")
                || trimmed.hasPrefix("#")
                || trimmed.hasPrefix("/*")
                || trimmed.hasPrefix("*") {
                continue
            }
            let nsLine = rawLine as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)

            for (override, regex) in declPatterns {
                guard let match = regex.firstMatch(in: rawLine, options: [], range: fullRange) else {
                    continue
                }
                let kind: String
                let name: String
                if let override {
                    guard match.numberOfRanges >= 2 else { continue }
                    kind = override
                    name = nsLine.substring(with: match.range(at: 1))
                } else {
                    guard match.numberOfRanges >= 3 else { continue }
                    kind = nsLine.substring(with: match.range(at: 1))
                    name = nsLine.substring(with: match.range(at: 2))
                }
                guard name.count >= 2, !["func", "var", "let", "init", "subscript"].contains(name) else { continue }
                let lineNumber = zeroIdx + 1
                let dedupeKey = "\(lineNumber):\(kind):\(name)"
                if !seen.contains(dedupeKey) {
                    seen.insert(dedupeKey)
                    found.append(SymbolDefinition(
                        name: name,
                        kind: kind,
                        filePath: filePath,
                        lineNumber: lineNumber
                    ))
                }
                break
            }
        }
        return found
    }

    private static let identifierRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b([A-Za-z_][A-Za-z0-9_]*)\b"#,
        options: []
    )

    private static func buildCallGraph(
        documents: [IndexedDocument],
        allSymbols: [SymbolDefinition]
    ) -> [String: Set<String>] {
        let knownSymbols = Set(allSymbols.map(\.name).filter { $0.count >= 2 })
        guard !knownSymbols.isEmpty, let identRx = identifierRegex else { return [:] }

        var declarationLocations: [String: Set<String>] = [:]
        for sym in allSymbols {
            declarationLocations[sym.name, default: []].insert("\(sym.filePath)#\(sym.lineNumber)")
        }

        var graph: [String: Set<String>] = [:]
        let callableKinds: Set<String> = ["func", "def", "function", "const", "let", "var"]

        for doc in documents {
            var symbolsByLine: [Int: SymbolDefinition] = [:]
            for sym in doc.symbols {
                symbolsByLine[sym.lineNumber] = sym
            }
            var currentEnclosingCallable: String?

            for (zeroIdx, rawLine) in doc.lines.enumerated() {
                let lineNumber = zeroIdx + 1
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if let decl = symbolsByLine[lineNumber], callableKinds.contains(decl.kind) {
                    currentEnclosingCallable = decl.name
                }
                if trimmed.isEmpty
                    || trimmed.hasPrefix("//")
                    || trimmed.hasPrefix("#")
                    || trimmed.hasPrefix("/*")
                    || trimmed.hasPrefix("*")
                    || trimmed.hasPrefix("import ") {
                    continue
                }

                let codePart = stripCommentsAndStrings(from: rawLine)
                let nsCode = codePart as NSString
                let matches = identRx.matches(in: codePart, options: [], range: NSRange(location: 0, length: nsCode.length))

                for match in matches {
                    let token = nsCode.substring(with: match.range(at: 1))
                    guard knownSymbols.contains(token) else { continue }
                    let locKey = "\(doc.filePath)#\(lineNumber)"
                    if declarationLocations[token]?.contains(locKey) == true {
                        continue
                    }
                    let callerLabel: String
                    if let enclosing = currentEnclosingCallable, enclosing != token {
                        callerLabel = "\(doc.filePath) (\(enclosing))"
                    } else {
                        callerLabel = doc.filePath
                    }
                    graph[token, default: []].insert(callerLabel)
                }
            }
        }
        return graph
    }

    private static func stripCommentsAndStrings(from line: String) -> String {
        let chars = Array(line)
        var out = ""
        out.reserveCapacity(chars.count)
        var i = 0
        var quote: Character?
        var escaped = false

        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == q {
                    quote = nil
                }
                out.append(" ")
                i += 1
                continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                break
            }
            if c == "#" {
                break
            }
            if c == "\"" || c == "'" {
                quote = c
                out.append(" ")
                i += 1
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }

    private static func extractBestSnippet(lines: [String], matchedTerms: [String]) -> String {
        guard !lines.isEmpty else { return "" }
        var bestIdx = 0
        var bestHits = -1
        for (idx, line) in lines.enumerated() {
            let low = line.lowercased()
            var count = 0
            for term in matchedTerms where low.contains(term) {
                count += 1
            }
            if count > bestHits {
                bestHits = count
                bestIdx = idx
            }
        }
        let start = max(0, bestIdx - 1)
        let end = min(lines.count - 1, bestIdx + 2)
        let excerpt = lines[start...end]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return String(excerpt.prefix(260))
    }
}

// MARK: - #3 Next-Edit Predictor

public struct NextEditSuggestion: Identifiable, Equatable, Sendable {
    public let id: String
    public let filePath: String
    public let lineNumber: Int
    public let originalLine: String
    public let suggestedLine: String
    public let reason: String

    public init(
        id: String? = nil,
        filePath: String,
        lineNumber: Int,
        originalLine: String,
        suggestedLine: String,
        reason: String
    ) {
        self.id = id ?? "\(filePath):\(lineNumber)"
        self.filePath = filePath
        self.lineNumber = lineNumber
        self.originalLine = originalLine
        self.suggestedLine = suggestedLine
        self.reason = reason
    }
}

public enum NextEditPredictorCore {
    private static let ignoredKeywords: Set<String> = [
        "if", "else", "for", "while", "switch", "case", "default", "break", "continue",
        "return", "func", "def", "function", "class", "struct", "enum", "protocol",
        "let", "var", "const", "public", "private", "internal", "fileprivate", "open",
        "static", "final", "async", "await", "try", "catch", "throw", "throws", "import",
        "true", "false", "nil", "null", "none", "self", "super", "this", "void", "guard",
        "in", "as", "is", "new", "export", "from", "with", "mutating", "override"
    ]

    private struct SignatureChange {
        let name: String
        let oldCount: Int
        let newCount: Int
        let addedParams: [String]
    }

    public static func predictFollowUpEdits(
        oldText: String,
        newText: String,
        targetFiles: [(path: String, content: String)]
    ) -> [NextEditSuggestion] {
        guard oldText != newText, !targetFiles.isEmpty else { return [] }

        let oldNorm = oldText.replacingOccurrences(of: "\r\n", with: "\n")
        let newNorm = newText.replacingOccurrences(of: "\r\n", with: "\n")
        let oldLines = oldNorm.components(separatedBy: "\n")
        let newLines = newNorm.components(separatedBy: "\n")

        let changedPairs = extractChangedLinePairs(oldLines: oldLines, newLines: newLines)
        let renames = detectIdentifierRenames(changedPairs: changedPairs, oldText: oldNorm, newText: newNorm)
        let sigChanges = detectSignatureChanges(changedPairs: changedPairs)

        guard !renames.isEmpty || !sigChanges.isEmpty else { return [] }

        var suggestions: [NextEditSuggestion] = []
        var seenLineKeys: Set<String> = []
        let maxSuggestions = 40

        for target in targetFiles {
            guard suggestions.count < maxSuggestions else { break }
            let cleanPath = target.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanPath.isEmpty, !AgentContextSecretGuard.isSensitivePath(cleanPath) else { continue }

            let lines = target.content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            for (zeroIdx, originalLine) in lines.enumerated() {
                guard suggestions.count < maxSuggestions else { break }
                let trimmed = originalLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("//") || trimmed.hasPrefix("#") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*") {
                    continue
                }
                let lineNumber = zeroIdx + 1
                let lineKey = "\(cleanPath)#\(lineNumber)"
                if seenLineKeys.contains(lineKey) { continue }

                var matchedSuggestion: NextEditSuggestion?
                for (oldIdent, newIdent) in renames {
                    let replaced = replaceWholeIdentifier(oldIdent, with: newIdent, in: originalLine)
                    if replaced != originalLine {
                        matchedSuggestion = NextEditSuggestion(
                            filePath: cleanPath,
                            lineNumber: lineNumber,
                            originalLine: originalLine,
                            suggestedLine: replaced,
                            reason: "Rename '\(oldIdent)' → '\(newIdent)'"
                        )
                        break
                    }
                }

                if matchedSuggestion == nil {
                    for sig in sigChanges {
                        if let updated = suggestCallSiteUpdate(in: originalLine, signature: sig) {
                            matchedSuggestion = NextEditSuggestion(
                                filePath: cleanPath,
                                lineNumber: lineNumber,
                                originalLine: originalLine,
                                suggestedLine: updated,
                                reason: "Update '\(sig.name)' arguments (\(sig.oldCount) → \(sig.newCount))"
                            )
                            break
                        }
                    }
                }

                if let matchedSuggestion {
                    seenLineKeys.insert(lineKey)
                    suggestions.append(matchedSuggestion)
                }
            }
        }

        return suggestions
    }

    private static func extractChangedLinePairs(oldLines: [String], newLines: [String]) -> [(String, String)] {
        var prefix = 0
        let minCount = min(oldLines.count, newLines.count)
        while prefix < minCount && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (minCount - prefix)
            && oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }
        let oldMid = Array(oldLines[prefix..<(oldLines.count - suffix)])
        let newMid = Array(newLines[prefix..<(newLines.count - suffix)])
        let pairCount = min(oldMid.count, newMid.count)
        var pairs: [(String, String)] = []
        for idx in 0..<pairCount where oldMid[idx] != newMid[idx] {
            pairs.append((oldMid[idx], newMid[idx]))
        }
        return pairs
    }

    private static func detectIdentifierRenames(
        changedPairs: [(String, String)],
        oldText: String,
        newText: String
    ) -> [(old: String, new: String)] {
        var renames: [(old: String, new: String)] = []
        var seen: Set<String> = []

        for (oldLine, newLine) in changedPairs {
            let oldTokens = structuralTokens(oldLine)
            let newTokens = structuralTokens(newLine)
            guard oldTokens.count == newTokens.count else { continue }

            var diffPairs: [(String, String)] = []
            var nonIdentChanged = false
            for (oTok, nTok) in zip(oldTokens, newTokens) where oTok != nTok {
                if isIdentifierToken(oTok) && isIdentifierToken(nTok) {
                    diffPairs.append((oTok, nTok))
                } else {
                    nonIdentChanged = true
                    break
                }
            }
            guard !nonIdentChanged, !diffPairs.isEmpty else { continue }
            let uniqueOlds = Set(diffPairs.map(\.0))
            let uniqueNews = Set(diffPairs.map(\.1))
            guard uniqueOlds.count == 1, uniqueNews.count == 1,
                  let oldIdent = uniqueOlds.first,
                  let newIdent = uniqueNews.first,
                  oldIdent.count >= 2, newIdent.count >= 2,
                  !ignoredKeywords.contains(oldIdent.lowercased()),
                  !ignoredKeywords.contains(newIdent.lowercased()) else {
                continue
            }

            let oldInOld = countWholeIdentifier(oldIdent, in: oldText)
            let oldInNew = countWholeIdentifier(oldIdent, in: newText)
            let newInOld = countWholeIdentifier(newIdent, in: oldText)
            let newInNew = countWholeIdentifier(newIdent, in: newText)
            guard oldInNew < oldInOld && newInNew > newInOld else { continue }

            let key = "\(oldIdent)->\(newIdent)"
            if !seen.contains(key) {
                seen.insert(key)
                renames.append((oldIdent, newIdent))
            }
        }
        return renames
    }

    private static let signatureRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:^|\s)(?:func|def|function)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*)\)"#,
        options: []
    )

    private static func detectSignatureChanges(changedPairs: [(String, String)]) -> [SignatureChange] {
        guard let sigRx = signatureRegex else { return [] }
        var changes: [SignatureChange] = []
        var seenNames: Set<String> = []

        for (oldLine, newLine) in changedPairs {
            let nsOld = oldLine as NSString
            let nsNew = newLine as NSString
            guard let oldMatch = sigRx.firstMatch(in: oldLine, range: NSRange(location: 0, length: nsOld.length)),
                  let newMatch = sigRx.firstMatch(in: newLine, range: NSRange(location: 0, length: nsNew.length)) else {
                continue
            }
            let oldName = nsOld.substring(with: oldMatch.range(at: 1))
            let newName = nsNew.substring(with: newMatch.range(at: 1))
            guard oldName == newName, !seenNames.contains(oldName) else { continue }

            let oldParams = splitTopLevelArguments(nsOld.substring(with: oldMatch.range(at: 2)))
            let newParams = splitTopLevelArguments(nsNew.substring(with: newMatch.range(at: 2)))
            guard oldParams.count != newParams.count else { continue }

            var added: [String] = []
            if newParams.count > oldParams.count {
                for rawParam in newParams.dropFirst(oldParams.count) {
                    let cleaned = rawParam
                        .split(separator: ":")
                        .first?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .split(separator: " ")
                        .first
                        .map(String.init) ?? "arg"
                    added.append(cleaned == "_" ? "arg" : cleaned)
                }
            }
            seenNames.insert(oldName)
            changes.append(SignatureChange(
                name: oldName,
                oldCount: oldParams.count,
                newCount: newParams.count,
                addedParams: added
            ))
        }
        return changes
    }

    private static func suggestCallSiteUpdate(in line: String, signature: SignatureChange) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("func ") || trimmed.hasPrefix("def ") || trimmed.hasPrefix("function ")
            || trimmed.contains(" func \(signature.name)(") || trimmed.contains(" def \(signature.name)(") {
            return nil
        }

        let escaped = NSRegularExpression.escapedPattern(for: signature.name)
        guard let callRx = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_])\(escaped)\\s*\\(", options: []) else {
            return nil
        }
        let nsLine = line as NSString
        guard let match = callRx.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)) else {
            return nil
        }
        let openParenOffset = match.range.location + match.range.length - 1
        guard let openIdx = Range(NSRange(location: openParenOffset, length: 1), in: line)?.lowerBound else {
            return nil
        }

        var depth = 0
        var closeIdx: String.Index?
        var idx = openIdx
        while idx < line.endIndex {
            let c = line[idx]
            if c == "(" { depth += 1 }
            else if c == ")" {
                depth -= 1
                if depth == 0 {
                    closeIdx = idx
                    break
                }
            }
            idx = line.index(after: idx)
        }
        guard let closeIdx else { return nil }

        let innerStart = line.index(after: openIdx)
        let inner = String(line[innerStart..<closeIdx])
        let existingArgs = splitTopLevelArguments(inner)
        guard existingArgs.count == signature.oldCount else { return nil }

        let updatedArgs: [String]
        if signature.newCount > signature.oldCount {
            let placeholders = signature.addedParams.map { "/* \($0) */" }
            updatedArgs = existingArgs + placeholders
        } else {
            updatedArgs = Array(existingArgs.prefix(signature.newCount))
        }
        let replacementInner = updatedArgs.joined(separator: ", ")
        var updatedLine = line
        updatedLine.replaceSubrange(innerStart..<closeIdx, with: replacementInner)
        return updatedLine == line ? nil : updatedLine
    }

    private static func splitTopLevelArguments(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var args: [String] = []
        var current = ""
        var paren = 0
        var bracket = 0
        var angle = 0
        var quote: Character?

        for c in trimmed {
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
                continue
            }
            if c == "\"" || c == "'" {
                quote = c
                current.append(c)
                continue
            }
            if c == "(" { paren += 1 }
            else if c == ")" { paren = max(0, paren - 1) }
            else if c == "[" { bracket += 1 }
            else if c == "]" { bracket = max(0, bracket - 1) }
            else if c == "<" { angle += 1 }
            else if c == ">" { angle = max(0, angle - 1) }

            if c == "," && paren == 0 && bracket == 0 && angle == 0 {
                args.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            } else {
                current.append(c)
            }
        }
        let last = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty { args.append(last) }
        return args
    }

    private static func structuralTokens(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentIsIdent = false

        for c in line {
            let isIdentChar = c.isLetter || c.isNumber || c == "_"
            if c.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            if isIdentChar {
                if !current.isEmpty && !currentIsIdent {
                    tokens.append(current)
                    current = ""
                }
                current.append(c)
                currentIsIdent = true
            } else {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                tokens.append(String(c))
                currentIsIdent = false
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func isIdentifierToken(_ token: String) -> Bool {
        guard let first = token.first, first.isLetter || first == "_" else { return false }
        return token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func countWholeIdentifier(_ ident: String, in text: String) -> Int {
        let escaped = NSRegularExpression.escapedPattern(for: ident)
        guard let rx = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])") else {
            return 0
        }
        let ns = text as NSString
        return rx.numberOfMatches(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func replaceWholeIdentifier(_ oldIdent: String, with newIdent: String, in line: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: oldIdent)
        guard let rx = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])") else {
            return line
        }
        let ns = line as NSString
        return rx.stringByReplacingMatches(
            in: line,
            options: [],
            range: NSRange(location: 0, length: ns.length),
            withTemplate: NSRegularExpression.escapedTemplate(for: newIdent)
        )
    }
}

// MARK: - #4 Workspace Rules Auto-Reader

public struct WorkspaceRuleDocument: Identifiable, Equatable, Sendable {
    public let id: String
    public let fileName: String
    public let content: String
    public let characterCount: Int

    public init(fileName: String, content: String) {
        self.id = fileName
        self.fileName = fileName
        self.content = content
        self.characterCount = content.count
    }
}

public enum WorkspaceRulesLoader {
    public static let candidateFileNames: [String] = [
        ".3012rules",
        ".cursorrules",
        "AGENTS.md",
        "CLAUDE.md",
        ".github/copilot-instructions.md"
    ]

    public static func load(from workspaceRoot: URL, maxTotalChars: Int = 6000) -> [WorkspaceRuleDocument] {
        guard maxTotalChars > 0 else { return [] }
        let fm = FileManager.default
        let rootCanonical = canonicalPath(workspaceRoot)
        let rootPrefix = rootCanonical == "/" ? "/" : rootCanonical + "/"

        var remaining = maxTotalChars
        var docs: [WorkspaceRuleDocument] = []

        for fileName in candidateFileNames {
            guard remaining > 0 else { break }
            guard !AgentContextSecretGuard.isSensitivePath(fileName) else { continue }

            let candidateURL = workspaceRoot.appendingPathComponent(fileName)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: candidateURL.path, isDirectory: &isDir), !isDir.boolValue else {
                continue
            }

            // Reject symlinks (including intermediate directories) that resolve outside workspaceRoot
            // or resolve to secret/sensitive paths inside the workspace (e.g. CLAUDE.md -> .env).
            let resolvedPath = canonicalPath(candidateURL)
            guard resolvedPath.hasPrefix(rootPrefix) else {
                continue
            }
            let resolvedRelative = String(resolvedPath.dropFirst(rootPrefix.count))
            guard !AgentContextSecretGuard.isSensitivePath(resolvedRelative) else {
                continue
            }

            guard let handle = try? FileHandle(forReadingFrom: candidateURL) else { continue }
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: 128 * 1024)) ?? Data()
            guard !data.isEmpty, !data.contains(0) else {
                continue
            }
            let rawText = String(decoding: data, as: UTF8.self)

            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let clipped = String(trimmed.prefix(remaining))
            docs.append(WorkspaceRuleDocument(fileName: fileName, content: clipped))
            remaining -= clipped.count
        }
        return docs
    }

    public static func mergedPromptBlock(from docs: [WorkspaceRuleDocument]) -> String {
        guard !docs.isEmpty else { return "" }
        let blocks = docs.map { doc in
            "--- \(doc.fileName) ---\n\(doc.content)"
        }
        return "Workspace Coding Rules (auto-loaded from repository):\n" + blocks.joined(separator: "\n\n")
    }

    private static func canonicalPath(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
            path = String(path.dropFirst("/private".count))
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }
}

// MARK: - #6 Token, Cost & Quota Telemetry

public struct AIUsageRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let projectName: String
    public let providerName: String
    public let modelID: String
    public let inputTokens: Int
    public let outputTokens: Int
    public let estimatedUSD: Double

    public var totalTokens: Int { inputTokens + outputTokens }

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        projectName: String,
        providerName: String,
        modelID: String,
        inputTokens: Int,
        outputTokens: Int,
        estimatedUSD: Double
    ) {
        self.id = id
        self.timestamp = timestamp
        self.projectName = projectName
        self.providerName = providerName
        self.modelID = modelID
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.estimatedUSD = max(0.0, estimatedUSD)
    }
}

public struct AITokenUsageSummary: Sendable {
    public let todayTokens: Int
    public let todayUSD: Double
    public let totalTokens: Int
    public let totalUSD: Double
    public let byModel: [(model: String, tokens: Int, usd: Double)]

    public init(
        todayTokens: Int,
        todayUSD: Double,
        totalTokens: Int,
        totalUSD: Double,
        byModel: [(model: String, tokens: Int, usd: Double)]
    ) {
        self.todayTokens = todayTokens
        self.todayUSD = todayUSD
        self.totalTokens = totalTokens
        self.totalUSD = totalUSD
        self.byModel = byModel
    }

    public func exceedsDailyBudget(limitUSD: Double) -> Bool {
        limitUSD > 0.0 && todayUSD > limitUSD
    }
}

public final class AITokenUsageStore: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [AIUsageRecord]
    public let maxRecords: Int

    public init(records: [AIUsageRecord] = [], maxRecords: Int = 500) {
        self.maxRecords = max(1, maxRecords)
        if records.count > self.maxRecords {
            self.records = Array(records.suffix(self.maxRecords))
        } else {
            self.records = records
        }
    }

    public static func estimateTokens(for text: String) -> Int {
        max(1, Int(ceil(Double(text.utf8.count) / 3.8)))
    }

    public static func estimateCostUSD(
        modelID: String,
        inputTokens: Int,
        outputTokens: Int,
        providerName: String = ""
    ) -> Double {
        let lowModel = modelID.lowercased()
        let combined = (modelID + " " + providerName).lowercased()

        // Free / local / zero-cost tiers
        if lowModel.contains(":free")
            || combined.contains("github")
            || combined.contains("apple-on-device")
            || combined.contains("apple on-device")
            || combined.contains("ollama")
            || combined.contains("lmstudio")
            || combined.contains("lm studio") {
            return 0.0
        }

        let inputPerMillion: Double
        let outputPerMillion: Double

        if lowModel.contains("mini")
            || lowModel.contains("flash")
            || lowModel.contains("haiku")
            || lowModel.contains("nano")
            || lowModel.contains("lite")
            || lowModel.contains("small")
            || lowModel.contains("deepseek-chat")
            || lowModel.contains("8b")
            || lowModel.contains("7b") {
            inputPerMillion = 0.25
            outputPerMillion = 1.00
        } else if lowModel.contains("opus")
            || lowModel.contains("o1-pro")
            || lowModel.contains("o3-pro") {
            inputPerMillion = 15.0
            outputPerMillion = 75.0
        } else {
            // Flagship tier (GPT-4o / GPT-4.1 / Claude Sonnet / Gemini Pro / Reasoner)
            inputPerMillion = 3.0
            outputPerMillion = 15.0
        }

        let inCost = (Double(max(0, inputTokens)) / 1_000_000.0) * inputPerMillion
        let outCost = (Double(max(0, outputTokens)) / 1_000_000.0) * outputPerMillion
        return ((inCost + outCost) * 1_000_000.0).rounded() / 1_000_000.0
    }

    @discardableResult
    public func record(
        projectName: String,
        providerName: String,
        modelID: String,
        inputTokens: Int,
        outputTokens: Int,
        timestamp: Date = Date()
    ) -> AIUsageRecord {
        let usd = Self.estimateCostUSD(
            modelID: modelID,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            providerName: providerName
        )
        let item = AIUsageRecord(
            timestamp: timestamp,
            projectName: projectName,
            providerName: providerName,
            modelID: modelID,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            estimatedUSD: usd
        )
        return record(item)
    }

    @discardableResult
    public func record(_ item: AIUsageRecord) -> AIUsageRecord {
        lock.lock()
        defer { lock.unlock() }
        if !records.contains(where: { $0.id == item.id }) {
            records.append(item)
            if records.count > maxRecords {
                records.removeFirst(records.count - maxRecords)
            }
        }
        return item
    }

    public func allRecords() -> [AIUsageRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        records.removeAll()
    }

    public func summarize(now: Date = Date(), calendar: Calendar = .current) -> AITokenUsageSummary {
        lock.lock()
        let snapshot = records
        lock.unlock()

        var todayTokens = 0
        var todayUSD = 0.0
        var totalTokens = 0
        var totalUSD = 0.0
        var modelAgg: [String: (tokens: Int, usd: Double)] = [:]

        for rec in snapshot {
            let tok = rec.totalTokens
            totalTokens += tok
            totalUSD += rec.estimatedUSD

            if calendar.isDate(rec.timestamp, inSameDayAs: now) {
                todayTokens += tok
                todayUSD += rec.estimatedUSD
            }

            let modelKey = rec.modelID.isEmpty ? rec.providerName : rec.modelID
            let prev = modelAgg[modelKey] ?? (0, 0.0)
            modelAgg[modelKey] = (prev.tokens + tok, prev.usd + rec.estimatedUSD)
        }

        let byModel: [(model: String, tokens: Int, usd: Double)] = modelAgg
            .map { (model: $0.key, tokens: $0.value.tokens, usd: $0.value.usd) }
            .sorted { lhs, rhs in
                if lhs.usd != rhs.usd { return lhs.usd > rhs.usd }
                if lhs.tokens != rhs.tokens { return lhs.tokens > rhs.tokens }
                return lhs.model < rhs.model
            }

        return AITokenUsageSummary(
            todayTokens: todayTokens,
            todayUSD: todayUSD,
            totalTokens: totalTokens,
            totalUSD: totalUSD,
            byModel: byModel
        )
    }

    public func encodeJSON() -> Data? {
        lock.lock()
        let snapshot = records
        lock.unlock()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(snapshot)
    }

    @discardableResult
    public func decodeJSON(_ data: Data) -> Bool {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        let decoded: [AIUsageRecord]
        if let parsed = try? isoDecoder.decode([AIUsageRecord].self, from: data) {
            decoded = parsed
        } else if let fallback = try? JSONDecoder().decode([AIUsageRecord].self, from: data) {
            decoded = fallback
        } else {
            return false
        }

        lock.lock()
        if decoded.count > maxRecords {
            records = Array(decoded.suffix(maxRecords))
        } else {
            records = decoded
        }
        lock.unlock()
        return true
    }
}

// MARK: - #7 Background Task Queue Core

public enum AgentQueuedTaskStatus: String, Codable, Equatable, CaseIterable, Sendable {
    case queued
    case running
    case succeeded
    case failed
    case cancelled
}

public struct AgentQueuedTask: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var goal: String
    public var status: AgentQueuedTaskStatus
    public var report: String
    public let createdAt: Date
    public var completedAt: Date?
    public var modelLabel: String

    public init(
        id: UUID = UUID(),
        goal: String,
        status: AgentQueuedTaskStatus = .queued,
        report: String = "",
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        modelLabel: String = ""
    ) {
        self.id = id
        self.goal = goal
        self.status = status
        self.report = report
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.modelLabel = modelLabel
    }
}

public enum AgentTaskQueueEngine {
    @discardableResult
    public static func enqueue(
        _ goal: String,
        into tasks: inout [AgentQueuedTask],
        now: Date = Date()
    ) -> AgentQueuedTask? {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let item = AgentQueuedTask(goal: trimmed, status: .queued, createdAt: now)
        tasks.append(item)
        return item
    }

    public static func nextPendingIndex(in tasks: [AgentQueuedTask]) -> Int? {
        guard !tasks.contains(where: { $0.status == .running }) else { return nil }
        return tasks.firstIndex(where: { $0.status == .queued })
    }

    public static func markRunning(
        at index: Int,
        in tasks: inout [AgentQueuedTask],
        modelLabel: String = ""
    ) {
        guard tasks.indices.contains(index), tasks[index].status == .queued else { return }
        tasks[index].status = .running
        if !modelLabel.isEmpty {
            tasks[index].modelLabel = modelLabel
        }
    }

    public static func markFinished(
        at index: Int,
        in tasks: inout [AgentQueuedTask],
        succeeded: Bool,
        report: String,
        modelLabel: String = "",
        now: Date = Date()
    ) {
        guard tasks.indices.contains(index) else { return }
        tasks[index].status = succeeded ? .succeeded : .failed
        tasks[index].report = report
        tasks[index].completedAt = now
        if !modelLabel.isEmpty {
            tasks[index].modelLabel = modelLabel
        }
    }

    public static func cancelPending(in tasks: inout [AgentQueuedTask], now: Date = Date()) {
        for idx in tasks.indices where tasks[idx].status == .queued || tasks[idx].status == .running {
            tasks[idx].status = .cancelled
            if tasks[idx].completedAt == nil {
                tasks[idx].completedAt = now
            }
            if tasks[idx].report.isEmpty {
                tasks[idx].report = "Cancelled"
            }
        }
    }

    public static func clearCompleted(in tasks: inout [AgentQueuedTask]) {
        tasks.removeAll { task in
            task.status == .succeeded || task.status == .failed || task.status == .cancelled
        }
    }
}
