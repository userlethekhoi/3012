import Foundation
import Combine
import UIKit
import JavaScriptCore
import Runestone

extension EditorAnalysisEngine {
    // MARK: - Offline Real-Time Syntax & Lint Analyzer Across Languages
    static func runFastOfflineDiagnostics(code: String, language: CodeLanguage) -> [EditorDiagnostic] {
        let lines = code.components(separatedBy: "\n")
        let lineOffsets = computeLineUTF16Offsets(lines: lines)
        let totalUTF16Len = (code as NSString).length
        var issues: [EditorDiagnostic] = []

        func lineNSRange(_ oneBasedLine: Int) -> NSRange {
            guard totalUTF16Len > 0, !lineOffsets.isEmpty else { return NSRange(location: 0, length: 0) }
            let idx = min(max(0, oneBasedLine - 1), max(0, lines.count - 1))
            guard idx < lineOffsets.count else { return NSRange(location: 0, length: 0) }
            let start = min(max(0, lineOffsets[idx]), totalUTF16Len)
            let maxAvail = max(0, totalUTF16Len - start)
            let lineLen = (lines[idx] as NSString).length
            let safeLen = min(max(lineLen, min(1, maxAvail)), maxAvail)
            return NSRange(location: start, length: safeLen)
        }

        if language == .json {
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return [] }
            do {
                _ = try JSONSerialization.jsonObject(with: Data(code.utf8), options: [.fragmentsAllowed])
                return []
            } catch let err as NSError {
                let debugDesc = (err.userInfo["NSDebugDescription"] as? String) ?? err.localizedDescription
                let lineNum = extractFirstInt(in: debugDesc, after: "line ") ?? extractFirstInt(in: debugDesc, after: "around line ") ?? 1
                issues.append(EditorDiagnostic(
                    line: lineNum,
                    severity: .error,
                    message: "JSON Syntax Error: \(debugDesc)",
                    range: lineNSRange(lineNum)
                ))
                return issues
            }
        }

        if language == .javascript && code.utf8.count <= 512 * 1024 {
            let trimmedLines = lines.map { $0.trimmingCharacters(in: .whitespaces) }
            let usesESModuleSyntax = trimmedLines.contains { line in
                line.hasPrefix("import ")
                    || line.hasPrefix("import{")
                    || line.hasPrefix("import*")
                    || line.hasPrefix("import\"")
                    || line.hasPrefix("import'")
                    || line.hasPrefix("export ")
                    || line.hasPrefix("export{")
                    || line.hasPrefix("export*")
            }
            if !usesESModuleSyntax, let ctx = JSContext() {
                var jsSyntaxDiag: EditorDiagnostic?
                let hasShebang = lines.first?.hasPrefix("#!") == true
                let sanitizedLines: [String] = hasShebang ? ([""] + Array(lines.dropFirst())) : lines
                let sanitizedCode = sanitizedLines.joined(separator: "\n")
                let usesAwait = sanitizedCode.contains("await ") || sanitizedCode.contains("await(")
                ctx.exceptionHandler = { _, exc in
                    guard let exc else { return }
                    let msg = exc.toString() ?? "JavaScript Syntax Error"
                    let lineOffset = usesAwait ? 2 : 1
                    let rawLine = Int(exc.forProperty("line")?.toInt32() ?? Int32(lineOffset + 1)) - lineOffset
                    let clampedLine = min(max(1, rawLine), max(1, lines.count))
                    jsSyntaxDiag = EditorDiagnostic(
                        line: clampedLine,
                        severity: .error,
                        message: msg,
                        range: lineNSRange(clampedLine)
                    )
                }
                let escaped = sanitizedCode
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "`", with: "\\`")
                    .replacingOccurrences(of: "${", with: "\\${")
                if usesAwait {
                    _ = ctx.evaluateScript("new Function(`return async function(){\\n\(escaped)\\n}`);")
                } else {
                    _ = ctx.evaluateScript("new Function(`\\n\(escaped)\\n`);")
                }
                if let diag = jsSyntaxDiag {
                    issues.append(diag)
                }
            }
        }

        if language == .html || language == .xml || language == .vue {
            let voidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr", "!doctype"]
            let maskedLines = maskHTMLIgnoredBlocks(in: code)
            var tagStack: [(name: String, line: Int)] = []
            if let tagRegex = Self.regexCache.htmlTag {
                for (i, line) in maskedLines.enumerated() {
                    let nsLine = line as NSString
                    for m in tagRegex.matches(in: line, range: NSRange(location: 0, length: nsLine.length)) {
                        let isClosing = nsLine.substring(with: m.range(at: 1)) == "/"
                        let rawTag = nsLine.substring(with: m.range(at: 2)).lowercased()
                        let selfClosing = nsLine.substring(with: m.range(at: 4)) == "/"
                        if rawTag.hasPrefix("!") || rawTag.hasPrefix("?") || voidTags.contains(rawTag) || selfClosing { continue }
                        if isClosing {
                            if let lastIdx = tagStack.lastIndex(where: { $0.name == rawTag }) {
                                for unclosed in tagStack[(lastIdx + 1)...] {
                                    issues.append(EditorDiagnostic(
                                        line: unclosed.line,
                                        severity: .warning,
                                        message: L10n.tr("Thẻ <\(unclosed.name)> chưa được đóng trước </\(rawTag)>.", "Tag <{0}> is not closed before </{1}>.", values: ["\(unclosed.name)", "\(rawTag)"]),
                                        range: lineNSRange(unclosed.line)
                                    ))
                                }
                                tagStack.removeSubrange(lastIdx...)
                            } else {
                                issues.append(EditorDiagnostic(
                                    line: i + 1,
                                    severity: .error,
                                    message: L10n.tr("Thẻ đóng </\(rawTag)> dư thừa.", "Unexpected closing tag </{0}>.", values: ["\(rawTag)"]),
                                    range: lineNSRange(i + 1)
                                ))
                            }
                        } else {
                            tagStack.append((rawTag, i + 1))
                        }
                    }
                }
                for leftover in tagStack.suffix(5) {
                    issues.append(EditorDiagnostic(
                        line: leftover.line,
                        severity: .warning,
                        message: L10n.tr("Thẻ <\(leftover.name)> chưa có thẻ đóng </\(leftover.name)>.", "Missing closing tag </{0}>.", values: ["\(leftover.name)"]),
                        range: lineNSRange(leftover.line)
                    ))
                }
            }
            return Array(issues.prefix(20))
        }

        let proseLanguages: Set<CodeLanguage> = [.markdown, .plainText, .diff, .ini, .regex]
        if !proseLanguages.contains(language) {
            var stack: [(ch: Character, line: Int, col: Int)] = []
            let matchingOpen: [Character: Character] = [")": "(", "}": "{", "]": "["]
            let matchingClose: [Character: Character] = ["(": ")", "{": "}", "[": "]"]
            var inBlockComment = false
            var tripleQuote: Character? = nil
            var inBacktickString = false
            let hashCommentLangs: Set<CodeLanguage> = [.python, .ruby, .perl, .r, .julia, .elixir, .yaml, .toml, .shell, .fish, .powershell, .dockerfile, .makefile, .cmake, .hcl, .nix]

            for (idx, line) in lines.enumerated() {
                let lineNo = idx + 1
                let chars = Array(line)
                var cIdx = 0
                var inStringQuote: Character? = nil

                while cIdx < chars.count {
                    let c = chars[cIdx]
                    if inBlockComment {
                        if c == "*" && cIdx + 1 < chars.count && chars[cIdx + 1] == "/" {
                            inBlockComment = false
                            cIdx += 2
                            continue
                        }
                        cIdx += 1
                        continue
                    }

                    if let tq = tripleQuote {
                        if c == "\\" {
                            cIdx += 2
                            continue
                        }
                        if c == tq && cIdx + 2 < chars.count && chars[cIdx + 1] == tq && chars[cIdx + 2] == tq {
                            tripleQuote = nil
                            cIdx += 3
                            continue
                        }
                        cIdx += 1
                        continue
                    }

                    if inBacktickString {
                        if c == "\\" && language != .go {
                            cIdx += 2
                            continue
                        }
                        if c == "`" {
                            inBacktickString = false
                        }
                        cIdx += 1
                        continue
                    }

                    if let q = inStringQuote {
                        if c == "\\" {
                            cIdx += 2
                            continue
                        } else if c == q {
                            inStringQuote = nil
                        }
                        cIdx += 1
                        continue
                    }

                    if hashCommentLangs.contains(language) && c == "#" { break }
                    if (language == .lua || language == .sql || language == .haskell) && c == "-" && cIdx + 1 < chars.count && chars[cIdx + 1] == "-" { break }

                    if c == "/" && cIdx + 1 < chars.count {
                        if chars[cIdx + 1] == "/" { break }
                        if chars[cIdx + 1] == "*" {
                            inBlockComment = true
                            cIdx += 2
                            continue
                        }
                    }

                    if c == "`" {
                        inBacktickString = true
                        cIdx += 1
                        continue
                    }

                    if c == "\"" || c == "'" {
                        if cIdx + 2 < chars.count && chars[cIdx + 1] == c && chars[cIdx + 2] == c {
                            tripleQuote = c
                            cIdx += 3
                            continue
                        }
                        if language == .cpp && c == "'" && cIdx > 0 && cIdx + 1 < chars.count && chars[cIdx - 1].isNumber && chars[cIdx + 1].isNumber {
                            cIdx += 1
                            continue
                        }
                        if language == .rust && c == "'" {
                            let isCharLiteral = (cIdx + 1 < chars.count && chars[cIdx + 1] == "\\") || (cIdx + 2 < chars.count && chars[cIdx + 2] == "'")
                            if !isCharLiteral {
                                cIdx += 1
                                continue
                            }
                        }
                        inStringQuote = c
                        cIdx += 1
                        continue
                    }

                    if c == "(" || c == "{" || c == "[" {
                        stack.append((c, lineNo, cIdx + 1))
                    } else if let expected = matchingOpen[c] {
                        if let top = stack.last, top.ch == expected {
                            stack.removeLast()
                        } else {
                            issues.append(EditorDiagnostic(
                                line: lineNo,
                                column: cIdx + 1,
                                severity: .error,
                                message: L10n.tr("Dấu ngoặc đóng '\(c)' không khớp.", "Unmatched closing bracket {0}.", values: ["\(c)"]),
                                range: lineNSRange(lineNo)
                            ))
                        }
                    }
                    cIdx += 1
                }

                if let q = inStringQuote, q != "`" && !(language == .rust && q == "'") {
                    issues.append(EditorDiagnostic(
                        line: lineNo,
                        severity: .error,
                        message: L10n.tr("Chuỗi ký tự mở bằng \(q) chưa được đóng trên dòng \(lineNo).", "String starting with {0} is not closed on line {1}.", values: ["\(q)", "\(lineNo)"]),
                        range: lineNSRange(lineNo)
                    ))
                }

                if language == .python && tripleQuote == nil {
                    let stripped = stripPythonTrailingComment(chars).trimmingCharacters(in: .whitespaces)
                    let nsStripped = stripped as NSString
                    if !stripped.isEmpty,
                       !stripped.hasSuffix(":"),
                       !stripped.hasSuffix("\\"),
                       !stripped.hasSuffix(","),
                       !stripped.hasSuffix("("),
                       let pyRegex = Self.regexCache.pyBlock,
                       pyRegex.firstMatch(in: stripped, range: NSRange(location: 0, length: nsStripped.length)) != nil {
                        issues.append(EditorDiagnostic(
                            line: lineNo,
                            severity: .error,
                            message: L10n.tr("Thiếu dấu ':' ở cuối câu lệnh khối Python.", "Python blocks require a colon at the end of the statement."),
                            range: lineNSRange(lineNo)
                        ))
                    }
                }
            }

            for unclosed in stack.suffix(8) {
                let want = matchingClose[unclosed.ch] ?? ")"
                issues.append(EditorDiagnostic(
                    line: unclosed.line,
                    column: unclosed.col,
                    severity: .error,
                    message: L10n.tr("Dấu '\(unclosed.ch)' mở tại dòng \(unclosed.line) chưa có dấu đóng '\(want)'.", "Bracket {0} on line {1} needs a closing {2}.", values: ["\(unclosed.ch)", "\(unclosed.line)", "\(want)"]),
                    range: lineNSRange(unclosed.line)
                ))
            }
        }

        if language == .yaml {
            for (index, rawLine) in lines.enumerated() {
                let leadingIndent = rawLine.prefix { $0 == " " || $0 == "\t" }
                if leadingIndent.contains("\t") {
                    let lineNum = index + 1
                    issues.append(EditorDiagnostic(
                        line: lineNum,
                        column: 1,
                        severity: .error,
                        message: L10n.tr("YAML không cho phép thụt lề bằng phím Tab; hãy dùng dấu cách (Spaces).", "Use spaces instead of tabs for YAML indentation."),
                        range: lineNSRange(lineNum)
                    ))
                    if issues.count >= 25 { break }
                }
            }
        }

        return Array(issues.prefix(25))
    }
}
