import Foundation

// MARK: - Hoisted Compiled Regular Expressions

enum DebugCoreRegex {
    static let ansi = try? NSRegularExpression(pattern: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#, options: [])
    static let gdbFrame = try? NSRegularExpression(
        pattern: #"^#(\d+)\s+(?:0x[0-9a-fA-F]+\s+in\s+)?([^\s(]+)(?:\s*\([^)]*\))?(?:\s+(?:at|from)\s+(.+?)(?::(\d+))?)?$"#,
        options: []
    )
    static let gdbVar = try? NSRegularExpression(pattern: #"^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+)$"#, options: [])

    // Test Explorer regexes
    static let pytestSummaryFail = try? NSRegularExpression(
        pattern: #"^(?:FAILED|ERROR)\s+([^\s]+::[^\s]+)(?:\s+-\s+(.+))?$"#,
        options: []
    )
    static let pytestItem = try? NSRegularExpression(
        pattern: #"^([^\s]+::[^\s]+)\s+(PASSED|FAILED|SKIPPED|XFAIL|XPASS|ERROR)\b(?:\s*\(([^)]*)\))?"#,
        options: []
    )
    static let jestSuiteHeader = try? NSRegularExpression(pattern: #"^(?:PASS|FAIL)\s+([^\s(]+)"#, options: [])
    static let jestTestLine = try? NSRegularExpression(
        pattern: #"^\s*(✓|√|✔|✕|×|✗|✘|○|↓|✎|PASS|FAIL|SKIP)\s+(.+?)(?:\s+\((\d+(?:\.\d+)?)\s*(ms|s)\)|\s+(\d+(?:\.\d+)?)(ms|s))?$"#,
        options: []
    )
    static let vitestGroupCount = try? NSRegularExpression(pattern: #"\(\d+(?:\s+tests?)?\)$"#, options: [])
    static let xcFail = try? NSRegularExpression(
        pattern: #"^(.+?\.swift):(\d+):\s*error:\s*(?:-\[([^\s\]]+)\s+([^\]]+)\]|([^\s:]+))\s*:\s*(.+)$"#,
        options: []
    )
    static let xcCase = try? NSRegularExpression(
        pattern: #"^Test Case\s+'([^']+)'\s+(passed|failed|skipped)\s+\((\d+(?:\.\d+)?)\s+seconds\)"#,
        options: []
    )
    static let swiftTesting = try? NSRegularExpression(
        pattern: #"^[✔✘◇]\s+Test\s+"([^"]+)"\s+(passed|failed|skipped)(?:\s+after\s+(\d+(?:\.\d+)?)\s+seconds)?"#,
        options: []
    )
    static let goRun = try? NSRegularExpression(pattern: #"^===\s+RUN\s+([^\s]+)"#, options: [])
    static let goResult = try? NSRegularExpression(
        pattern: #"^---\s+(PASS|FAIL|SKIP):\s+([^\s]+)\s+\((\d+(?:\.\d+)?)s\)"#,
        options: []
    )
    static let goLoc = try? NSRegularExpression(pattern: #"^([^\s:]+\.go):(\d+):\s*(.+)$"#, options: [])
    static let cargoBlockHeader = try? NSRegularExpression(pattern: #"^----\s+([^\s]+)\s+stdout\s+----$"#, options: [])
    static let cargoPanicLoc = try? NSRegularExpression(pattern: #"panicked at\s+([^:\s]+\.rs):(\d+)"#, options: [])
    static let cargoTest = try? NSRegularExpression(pattern: #"^test\s+([^\s]+)\s+\.\.\.\s+(ok|FAILED|ignored)\b"#, options: [])

    // Structured Log Parser regexes
    static let isoTimestamp = try? NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)\s+(.*)$"#,
        options: []
    )
    static let isoUnit = try? NSRegularExpression(
        pattern: #"^[^\s]+\s+([^\s:\[]+)(?:\[\d+\])?:\s*(.*)$"#,
        options: []
    )
    static let syslog = try? NSRegularExpression(
        pattern: #"^([A-Z][a-z]{2}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2})\s+([^\s]+)\s+([^\s:\[]+)(?:\[\d+\])?:\s*(.*)$"#,
        options: []
    )
    static let levelPrefix = try? NSRegularExpression(
        pattern: #"^(?:\[(TRACE|DEBUG|INFO|WARN|WARNING|ERROR|ERR|FATAL|CRITICAL|PANIC)\]|(TRACE|DEBUG|INFO|WARN|WARNING|ERROR|ERR|FATAL|CRITICAL|PANIC)\s*[:\-])\s*(.*)$"#,
        options: [.caseInsensitive]
    )
}

// MARK: - Shared Private Helpers

func debugCoreShellSingleQuote(_ raw: String) -> String {
    "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func debugCoreContainsControlOrNewline(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v < 0x20 || v == 0x7F || v == 0x85 || v == 0x2028 || v == 0x2029 {
            return true
        }
    }
    return false
}

func debugCoreValidatedRelativePath(_ rawPath: String) -> String? {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !debugCoreContainsControlOrNewline(trimmed) else { return nil }
    var normalized = trimmed
    while normalized.hasPrefix("./") {
        normalized = String(normalized.dropFirst(2))
    }
    guard !normalized.isEmpty,
          AgentFilePatchEngine.isSafeRelativePath(normalized),
          !AgentContextSecretGuard.isSensitivePath(normalized) else {
        return nil
    }
    let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
    guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
        return nil
    }
    return normalized
}

func debugCoreIsSafeGDBPath(_ path: String) -> Bool {
    guard let normalized = debugCoreValidatedRelativePath(path),
          !normalized.hasPrefix("-") else {
        return false
    }
    for scalar in normalized.unicodeScalars {
        if scalar.properties.isWhitespace {
            return false
        }
        switch scalar.value {
        case 0x3A, 0x27, 0x22, 0x3B, 0x7C, 0x24, 0x60: // : ' " ; | $ `
            return false
        default:
            break
        }
    }
    return true
}

private let debugCoreUnsafeConditionIdentifiers: Set<String> = [
    "shell", "process", "child_process", "global", "globalthis", "window",
    "constructor", "prototype", "eval", "exec", "system", "popen",
    "require", "import", "export", "function", "lambda", "new", "delete",
    "throw", "yield", "await", "async", "debugger", "with", "return",
    "compile", "globals", "locals", "getattr", "setattr", "delattr", "breakpoint"
]

private let debugCoreConditionKeywordOps: Set<String> = ["and", "or", "not", "in", "is"]

private func debugCoreIsASCIIIdentStart(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95
}

private func debugCoreIsASCIIIdentContinue(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 95
}

private func debugCoreIsASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value >= 48 && scalar.value <= 57
}

private func debugCoreIsASCIIHexDigit(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    return (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102)
}

func debugCoreIsSafeBreakpointCondition(_ raw: String) -> Bool {
    guard !debugCoreContainsControlOrNewline(raw) else { return false }
    let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    guard trimmed.count <= 256 else { return false }
    if trimmed.isEmpty { return true }

    // Reject shell/GDB/JS meta characters anywhere in the condition.
    for scalar in trimmed.unicodeScalars {
        switch scalar.value {
        case 0x3B, 0x60, 0x24: // ; ` $
            return false
        default:
            break
        }
    }

    let scalars = Array(trimmed.unicodeScalars)
    let count = scalars.count
    var idx = 0
    var expectOperand = true
    var lastWasIdentOrMember = false
    var unaryDepth = 0
    var parenDepth = 0

    func skipSpaces() {
        while idx < count && (scalars[idx].value == 0x20 || scalars[idx].value == 0x09) {
            idx += 1
        }
    }

    func readWord() -> String {
        let start = idx
        while idx < count && debugCoreIsASCIIIdentContinue(scalars[idx]) {
            idx += 1
        }
        return String(String.UnicodeScalarView(scalars[start..<idx]))
    }

    while true {
        skipSpaces()
        if idx >= count { break }
        let s = scalars[idx]
        let v = s.value

        if expectOperand {
            // Balanced parenthesized grouping: `(` only allowed where an operand is expected (max depth <= 8)
            if v == 0x28 { // (
                parenDepth += 1
                guard parenDepth <= 8 else { return false }
                idx += 1
                lastWasIdentOrMember = false
                unaryDepth = 0
                continue
            }

            // Unary prefix operators: !, +, - (rejecting ++, --, +=, -=, !=, ->)
            if v == 0x21 { // !
                if idx + 1 < count && scalars[idx + 1].value == 0x3D { return false }
                unaryDepth += 1
                guard unaryDepth <= 4 else { return false }
                idx += 1
                lastWasIdentOrMember = false
                continue
            }
            if v == 0x2B || v == 0x2D { // + or -
                if idx + 1 < count {
                    let nv = scalars[idx + 1].value
                    if nv == v || nv == 0x3D || (v == 0x2D && nv == 0x3E) { return false }
                }
                unaryDepth += 1
                guard unaryDepth <= 4 else { return false }
                idx += 1
                lastWasIdentOrMember = false
                continue
            }

            // String literal: '...' or "..."
            if v == 0x27 || v == 0x22 {
                let quote = v
                idx += 1
                var closed = false
                while idx < count {
                    let cv = scalars[idx].value
                    if cv == 0x5C {
                        guard idx + 1 < count else { return false }
                        let ev = scalars[idx + 1].value
                        guard ev == 0x27 || ev == 0x22 || ev == 0x5C || ev == 0x6E || ev == 0x72 || ev == 0x74 || ev == 0x30 else {
                            return false
                        }
                        idx += 2
                        continue
                    }
                    if cv == quote {
                        idx += 1
                        closed = true
                        break
                    }
                    idx += 1
                }
                guard closed else { return false }
                expectOperand = false
                lastWasIdentOrMember = false
                unaryDepth = 0
                continue
            }

            // Number literal: hex (0x...) or decimal/float
            if debugCoreIsASCIIDigit(s) {
                if v == 0x30 && idx + 1 < count && (scalars[idx + 1].value == 0x78 || scalars[idx + 1].value == 0x58) {
                    idx += 2
                    let hexStart = idx
                    while idx < count && debugCoreIsASCIIHexDigit(scalars[idx]) {
                        idx += 1
                    }
                    guard idx > hexStart else { return false }
                } else {
                    while idx < count && debugCoreIsASCIIDigit(scalars[idx]) {
                        idx += 1
                    }
                    if idx < count && scalars[idx].value == 0x2E {
                        idx += 1
                        let fracStart = idx
                        while idx < count && debugCoreIsASCIIDigit(scalars[idx]) {
                            idx += 1
                        }
                        guard idx > fracStart else { return false }
                    }
                }
                if idx < count && (debugCoreIsASCIIIdentStart(scalars[idx]) || scalars[idx].value == 0x2E) {
                    return false
                }
                expectOperand = false
                lastWasIdentOrMember = false
                unaryDepth = 0
                continue
            }

            // Identifier or Python unary `not`
            if debugCoreIsASCIIIdentStart(s) {
                let word = readWord()
                if word == "not" {
                    unaryDepth += 1
                    guard unaryDepth <= 4 else { return false }
                    lastWasIdentOrMember = false
                    continue
                }
                if debugCoreConditionKeywordOps.contains(word) {
                    return false
                }
                if word.hasPrefix("__") || debugCoreUnsafeConditionIdentifiers.contains(word.lowercased()) {
                    return false
                }
                expectOperand = false
                lastWasIdentOrMember = true
                unaryDepth = 0
                continue
            }

            // Reject bracket expressions `[`, empty `)`, arrow functions, etc.
            return false
        } else {
            // Closing parenthesis for balanced grouping (blocks `(x)(1)` and `(x).prop` by clearing `lastWasIdentOrMember`)
            if v == 0x29 { // )
                guard parenDepth > 0 else { return false }
                parenDepth -= 1
                idx += 1
                lastWasIdentOrMember = false
                continue
            }

            // Post-operand: safe member access (`.` / `->`) or constant integer index `[0]`
            if lastWasIdentOrMember && v == 0x2E { // .
                idx += 1
                skipSpaces()
                guard idx < count && debugCoreIsASCIIIdentStart(scalars[idx]) else { return false }
                let prop = readWord()
                if prop.hasPrefix("__")
                    || debugCoreConditionKeywordOps.contains(prop)
                    || debugCoreUnsafeConditionIdentifiers.contains(prop.lowercased()) {
                    return false
                }
                lastWasIdentOrMember = true
                continue
            }
            if lastWasIdentOrMember && v == 0x2D && idx + 1 < count && scalars[idx + 1].value == 0x3E { // ->
                idx += 2
                skipSpaces()
                guard idx < count && debugCoreIsASCIIIdentStart(scalars[idx]) else { return false }
                let prop = readWord()
                if prop.hasPrefix("__")
                    || debugCoreConditionKeywordOps.contains(prop)
                    || debugCoreUnsafeConditionIdentifiers.contains(prop.lowercased()) {
                    return false
                }
                lastWasIdentOrMember = true
                continue
            }
            if lastWasIdentOrMember && v == 0x5B { // [non-negative integer]
                idx += 1
                let digitStart = idx
                while idx < count && debugCoreIsASCIIDigit(scalars[idx]) {
                    idx += 1
                }
                let digitLen = idx - digitStart
                guard digitLen >= 1 && digitLen <= 9 && idx < count && scalars[idx].value == 0x5D else {
                    return false
                }
                idx += 1
                lastWasIdentOrMember = true
                continue
            }

            // Comparison / logical / arithmetic binary operators (NO assignment `=`, NO `=>`, NO `(`, NO `++`/`--`/`**`)
            if v == 0x3D { // == or === only
                guard idx + 1 < count && scalars[idx + 1].value == 0x3D else { return false }
                idx += 2
                if idx < count && scalars[idx].value == 0x3D {
                    idx += 1
                }
                if idx < count && scalars[idx].value == 0x3D { return false }
                expectOperand = true
                lastWasIdentOrMember = false
                continue
            }
            if v == 0x21 { // != or !== only
                guard idx + 1 < count && scalars[idx + 1].value == 0x3D else { return false }
                idx += 2
                if idx < count && scalars[idx].value == 0x3D {
                    idx += 1
                }
                if idx < count && scalars[idx].value == 0x3D { return false }
                expectOperand = true
                lastWasIdentOrMember = false
                continue
            }
            if v == 0x3C || v == 0x3E { // <, <=, <<, >, >=, >>
                idx += 1
                if idx < count && scalars[idx].value == 0x3D {
                    idx += 1
                } else if idx < count && scalars[idx].value == v {
                    idx += 1
                    if idx < count && (scalars[idx].value == 0x3D || scalars[idx].value == v) {
                        return false
                    }
                }
                expectOperand = true
                lastWasIdentOrMember = false
                continue
            }
            if v == 0x26 || v == 0x7C { // &, &&, |, ||
                idx += 1
                if idx < count && scalars[idx].value == v {
                    idx += 1
                }
                if idx < count && (scalars[idx].value == 0x3D || scalars[idx].value == v) {
                    return false
                }
                expectOperand = true
                lastWasIdentOrMember = false
                continue
            }
            if v == 0x2B || v == 0x2D { // +, -
                if idx + 1 < count {
                    let nv = scalars[idx + 1].value
                    if nv == 0x3D || nv == v || (v == 0x2D && nv == 0x3E) { return false }
                }
                idx += 1
                expectOperand = true
                lastWasIdentOrMember = false
                continue
            }
            if v == 0x2A || v == 0x2F || v == 0x25 || v == 0x5E { // *, /, %, ^
                if idx + 1 < count {
                    let nv = scalars[idx + 1].value
                    if nv == 0x3D { return false }
                    if v == 0x2A && nv == 0x2A { return false }
                    if v == 0x2F && (nv == 0x2F || nv == 0x2A) { return false }
                }
                idx += 1
                expectOperand = true
                lastWasIdentOrMember = false
                continue
            }

            // Python keyword binary operators: and, or, in, is [not], not in
            if debugCoreIsASCIIIdentStart(s) {
                let word = readWord()
                if word == "and" || word == "or" || word == "in" {
                    expectOperand = true
                    lastWasIdentOrMember = false
                    continue
                }
                if word == "is" {
                    let saved = idx
                    skipSpaces()
                    if idx < count && debugCoreIsASCIIIdentStart(scalars[idx]) {
                        let nextWord = readWord()
                        if nextWord != "not" {
                            idx = saved
                        }
                    } else {
                        idx = saved
                    }
                    expectOperand = true
                    lastWasIdentOrMember = false
                    continue
                }
                if word == "not" {
                    skipSpaces()
                    guard idx < count && debugCoreIsASCIIIdentStart(scalars[idx]) else { return false }
                    guard readWord() == "in" else { return false }
                    expectOperand = true
                    lastWasIdentOrMember = false
                    continue
                }
                return false
            }

            return false
        }
    }

    return !expectOperand && parenDepth == 0
}

func debugCoreStripANSI(_ text: String) -> String {
    guard text.contains("\u{1B}"), let regex = DebugCoreRegex.ansi else { return text }
    let ns = text as NSString
    return regex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
}

func debugCoreEscapeRegexLiteral(_ raw: String) -> String {
    NSRegularExpression.escapedPattern(for: raw)
}

func debugCoreWrapWithTimeout(_ command: String, seconds: Int) -> String {
    let clamped = max(1, min(seconds, 600))
    return "if command -v timeout >/dev/null 2>&1; then timeout \(clamped)s \(command); else \(command); fi"
}

// MARK: - #21 Visual Debugging (DAP Protocol & Breakpoints)
