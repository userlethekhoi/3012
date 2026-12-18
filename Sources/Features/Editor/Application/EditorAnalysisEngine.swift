import Foundation

enum EditorAnalysisEngine {
    final class RegexBox: @unchecked Sendable {
        private let lock = NSLock()
        private var symbolCache: [CodeLanguage: [(NSRegularExpression, Int, String, String)]] = [:]
        let htmlTag = try? NSRegularExpression(pattern: #"<\s*(/?)\s*([a-zA-Z0-9!-]+)([^>]*?)(/?)>"#)
        let gccDiag = try? NSRegularExpression(pattern: #":(\d+):(\d+):\s*(fatal error|error|warning):\s*(.+)$"#)
        let genericLine = try? NSRegularExpression(pattern: #"line\s+(\d+)"#, options: [.caseInsensitive])
        let pyBlock = try? NSRegularExpression(pattern: #"^(def\s+\w+\(.*\)|class\s+\w+.*|if\s+.+|elif\s+.+|else|for\s+.+|while\s+.+|try|except.*|finally|with\s+.+)$"#)

        func cachedSymbols(
            for language: CodeLanguage,
            build: () -> [(NSRegularExpression, Int, String, String)]
        ) -> [(NSRegularExpression, Int, String, String)] {
            lock.lock()
            if let existing = symbolCache[language] {
                lock.unlock()
                return existing
            }
            lock.unlock()
            let compiled = build()
            lock.lock()
            symbolCache[language] = compiled
            lock.unlock()
            return compiled
        }
    }

    static let regexCache = RegexBox()
}
