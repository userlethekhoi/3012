import Foundation

extension AgentToolkitV3Core {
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
}
