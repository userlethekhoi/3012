import Foundation

// MARK: - Hoisted Compiled Regular Expressions

private enum DebugCoreRegex {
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

private func debugCoreShellSingleQuote(_ raw: String) -> String {
    "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func debugCoreContainsControlOrNewline(_ raw: String) -> Bool {
    for scalar in raw.unicodeScalars {
        let v = scalar.value
        if v < 0x20 || v == 0x7F || v == 0x85 || v == 0x2028 || v == 0x2029 {
            return true
        }
    }
    return false
}

private func debugCoreValidatedRelativePath(_ rawPath: String) -> String? {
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

private func debugCoreIsSafeGDBPath(_ path: String) -> Bool {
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

private func debugCoreIsSafeBreakpointCondition(_ raw: String) -> Bool {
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

private func debugCoreStripANSI(_ text: String) -> String {
    guard text.contains("\u{1B}"), let regex = DebugCoreRegex.ansi else { return text }
    let ns = text as NSString
    return regex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
}

private func debugCoreEscapeRegexLiteral(_ raw: String) -> String {
    NSRegularExpression.escapedPattern(for: raw)
}

private func debugCoreWrapWithTimeout(_ command: String, seconds: Int) -> String {
    let clamped = max(1, min(seconds, 600))
    return "if command -v timeout >/dev/null 2>&1; then timeout \(clamped)s \(command); else \(command); fi"
}

// MARK: - #21 Visual Debugging (DAP Protocol & Breakpoints)

public struct DAPBreakpoint: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { "\(relativePath):\(line)" }
    public let relativePath: String
    public let line: Int
    public let condition: String?
    public let enabled: Bool

    public init(
        relativePath: String,
        line: Int,
        condition: String? = nil,
        enabled: Bool = true
    ) {
        self.relativePath = relativePath
        self.line = line
        self.condition = condition
        self.enabled = enabled
    }
}

public struct DAPStackFrame: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let sourcePath: String?
    public let line: Int
    public let column: Int

    public init(
        id: Int,
        name: String,
        sourcePath: String?,
        line: Int,
        column: Int = 1
    ) {
        self.id = id
        self.name = name
        self.sourcePath = sourcePath
        self.line = line
        self.column = column
    }
}

public struct DAPVariable: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(name)#\(variablesReference)#\(typeName ?? "")" }
    public let name: String
    public let value: String
    public let typeName: String?
    public let variablesReference: Int

    public init(
        name: String,
        value: String,
        typeName: String? = nil,
        variablesReference: Int = 0
    ) {
        self.name = name
        self.value = value
        self.typeName = typeName
        self.variablesReference = variablesReference
    }
}

public enum DAPProtocolCore {
    public static let maxFrameBytes: Int = 2 * 1024 * 1024
    private static let maxHeaderBytes: Int = 16 * 1024

    public static func encodeFrame(payload: Data) -> Data {
        var result = Data("Content-Length: \(payload.count)\r\n\r\n".utf8)
        result.append(payload)
        return result
    }

    public static func encodeRequest(
        seq: Int,
        command: String,
        arguments: [String: Any]? = nil
    ) -> Data? {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty, !debugCoreContainsControlOrNewline(trimmedCommand) else {
            return nil
        }
        var payloadDict: [String: Any] = [
            "seq": seq,
            "type": "request",
            "command": trimmedCommand
        ]
        if let arguments {
            payloadDict["arguments"] = arguments
        }
        guard JSONSerialization.isValidJSONObject(payloadDict),
              let jsonData = try? JSONSerialization.data(withJSONObject: payloadDict, options: [.sortedKeys]) else {
            return nil
        }
        return encodeFrame(payload: jsonData)
    }

    public static func extractFrames(from buffer: inout Data) -> [Data] {
        var frames: [Data] = []
        let crlfSeparator = Data("\r\n\r\n".utf8)
        let lfSeparator = Data("\n\n".utf8)

        while !buffer.isEmpty {
            let crlfRange = buffer.range(of: crlfSeparator)
            let lfRange = buffer.range(of: lfSeparator)

            let separatorRange: Range<Data.Index>?
            switch (crlfRange, lfRange) {
            case let (a?, b?):
                separatorRange = a.lowerBound <= b.lowerBound ? a : b
            case let (a?, nil):
                separatorRange = a
            case let (nil, b?):
                separatorRange = b
            case (nil, nil):
                separatorRange = nil
            }

            guard let headerEnd = separatorRange else {
                if buffer.count > maxHeaderBytes {
                    buffer.removeAll(keepingCapacity: false)
                }
                break
            }

            let headerData = buffer[buffer.startIndex..<headerEnd.lowerBound]
            let headerText = String(data: headerData, encoding: .utf8) ?? ""
            let bodyStart = headerEnd.upperBound

            guard let contentLength = parseContentLengthHeader(headerText),
                  contentLength >= 0,
                  contentLength <= maxFrameBytes else {
                // Always advance past invalid/oversized headers to prevent infinite loops.
                buffer = Data(buffer[bodyStart...])
                continue
            }

            let remainingBodyBytes = buffer.distance(from: bodyStart, to: buffer.endIndex)
            if remainingBodyBytes < contentLength {
                break
            }

            let bodyEnd = buffer.index(bodyStart, offsetBy: contentLength)
            let framePayload = Data(buffer[bodyStart..<bodyEnd])
            frames.append(framePayload)
            buffer = Data(buffer[bodyEnd...])
        }

        return frames
    }

    private static func parseContentLengthHeader(_ headerBlock: String) -> Int? {
        let lines = headerBlock.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for rawLine in lines {
            guard let colonIdx = rawLine.firstIndex(of: ":") else { continue }
            let key = rawLine[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "content-length" else { continue }
            let valueStr = rawLine[rawLine.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
            guard !valueStr.isEmpty,
                  valueStr.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let parsed = Int(valueStr) else {
                return nil
            }
            return parsed
        }
        return nil
    }

    public static func parseStackTraceResponse(_ data: Data) -> [DAPStackFrame] {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return []
        }
        let body = root["body"] as? [String: Any]
        let rawFrames = (body?["stackFrames"] as? [[String: Any]])
            ?? (root["stackFrames"] as? [[String: Any]])
            ?? []

        var result: [DAPStackFrame] = []
        result.reserveCapacity(rawFrames.count)
        for (idx, item) in rawFrames.enumerated() {
            let id = (item["id"] as? Int) ?? (idx + 1)
            let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeName = (name?.isEmpty == false) ? (name ?? "<frame>") : "<frame>"
            let sourceObj = item["source"] as? [String: Any]
            let sourcePath = (sourceObj?["path"] as? String)
                ?? (sourceObj?["name"] as? String)
                ?? (item["sourcePath"] as? String)
            let line = max(1, (item["line"] as? Int) ?? 1)
            let column = max(1, (item["column"] as? Int) ?? 1)
            result.append(DAPStackFrame(
                id: id,
                name: safeName,
                sourcePath: sourcePath,
                line: line,
                column: column
            ))
        }
        return result
    }

    public static func parseVariablesResponse(_ data: Data) -> [DAPVariable] {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return []
        }
        let body = root["body"] as? [String: Any]
        let rawVariables = (body?["variables"] as? [[String: Any]])
            ?? (root["variables"] as? [[String: Any]])
            ?? []

        var result: [DAPVariable] = []
        result.reserveCapacity(rawVariables.count)
        for item in rawVariables {
            guard let rawName = item["name"] as? String else { continue }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let value: String
            if let str = item["value"] as? String {
                value = str
            } else if let anyVal = item["value"] {
                value = String(describing: anyVal)
            } else {
                value = ""
            }
            let typeName = item["type"] as? String
            let ref = (item["variablesReference"] as? Int) ?? 0
            result.append(DAPVariable(
                name: name,
                value: value,
                typeName: typeName,
                variablesReference: max(0, ref)
            ))
        }
        return result
    }

    public static func isSafeBreakpointCondition(_ rawCondition: String) -> Bool {
        debugCoreIsSafeBreakpointCondition(rawCondition)
    }

    public static func normalizeBreakpoints(_ breakpoints: [DAPBreakpoint]) -> [DAPBreakpoint] {
        var deduped: [String: DAPBreakpoint] = [:]
        for bp in breakpoints {
            guard let safePath = debugCoreValidatedRelativePath(bp.relativePath) else {
                continue
            }
            let clampedLine = max(1, bp.line)
            let cleanedCondition: String?
            if let rawCond = bp.condition {
                guard debugCoreIsSafeBreakpointCondition(rawCond) else {
                    continue
                }
                let trimmed = rawCond.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                cleanedCondition = trimmed.isEmpty ? nil : trimmed
            } else {
                cleanedCondition = nil
            }
            let normalized = DAPBreakpoint(
                relativePath: safePath,
                line: clampedLine,
                condition: cleanedCondition,
                enabled: bp.enabled
            )
            deduped[normalized.id] = normalized
        }
        return deduped.values.sorted { lhs, rhs in
            if lhs.relativePath != rhs.relativePath {
                return lhs.relativePath < rhs.relativePath
            }
            return lhs.line < rhs.line
        }
    }

    public static func buildRemoteDebugInspectCommand(
        language: String,
        relativeFilePath: String,
        breakpoints: [DAPBreakpoint]
    ) -> String? {
        guard let safeTarget = debugCoreValidatedRelativePath(relativeFilePath) else {
            return nil
        }

        // Strict pre-validation: reject any breakpoint containing unsafe/sensitive paths
        // or unsafe/control/injection conditions.
        for bp in breakpoints {
            guard debugCoreValidatedRelativePath(bp.relativePath) != nil else {
                return nil
            }
            if let cond = bp.condition, !debugCoreIsSafeBreakpointCondition(cond) {
                return nil
            }
        }

        let activeBPs = normalizeBreakpoints(breakpoints).filter(\.enabled)
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch lang {
        case "python", "py", "python3":
            let bpSpecs: [[String: Any]] = activeBPs.map { bp in
                var dict: [String: Any] = [
                    "path": bp.relativePath,
                    "line": bp.line
                ]
                if let cond = bp.condition {
                    dict["condition"] = cond
                }
                return dict
            }
            guard let jsonData = try? JSONSerialization.data(withJSONObject: bpSpecs, options: [.sortedKeys]),
                  let bpJSON = String(data: jsonData, encoding: .utf8) else {
                return nil
            }

            let pyScript = """
            import sys, os, json, bdb, ast
            target = os.path.abspath(sys.argv[1])
            bps = json.loads(sys.argv[2])
            _SAFE_BUILTINS = {'len': len, 'abs': abs, 'min': min, 'max': max, 'int': int, 'float': float, 'str': str, 'bool': bool}
            _SAFE_NODES = (
                ast.Expression, ast.Constant, ast.Name, ast.Load, ast.BoolOp, ast.And, ast.Or,
                ast.UnaryOp, ast.Not, ast.UAdd, ast.USub, ast.Invert, ast.BinOp, ast.Add, ast.Sub,
                ast.Mult, ast.Div, ast.FloorDiv, ast.Mod, ast.Pow, ast.BitAnd, ast.BitOr, ast.BitXor,
                ast.LShift, ast.RShift, ast.Compare, ast.Eq, ast.NotEq, ast.Lt, ast.LtE, ast.Gt, ast.GtE,
                ast.Is, ast.IsNot, ast.In, ast.NotIn, ast.Subscript, ast.Slice, ast.List, ast.Tuple,
                ast.Set, ast.Dict, ast.Attribute, ast.Call
            ) + ((ast.Index,) if hasattr(ast, 'Index') else ())
            def _safe_eval_cond(expr, f_globals, f_locals):
                tree = ast.parse(expr, mode='eval')
                for node in ast.walk(tree):
                    if not isinstance(node, _SAFE_NODES):
                        return False
                    if isinstance(node, ast.Name) and node.id.startswith('__'):
                        return False
                    if isinstance(node, ast.Attribute) and node.attr.startswith('_'):
                        return False
                    if isinstance(node, ast.Call):
                        if not isinstance(node.func, ast.Name) or node.func.id not in _SAFE_BUILTINS or node.keywords:
                            return False
                env = {k: v for k, v in f_globals.items() if k != '__builtins__'}
                env.update(f_locals)
                return bool(eval(compile(tree, '<bp>', 'eval'), {'__builtins__': _SAFE_BUILTINS}, env))
            class Snap(bdb.Bdb):
                def __init__(self):
                    super().__init__()
                    self.done = False
                def _matches(self, frame):
                    fn = os.path.abspath(frame.f_code.co_filename)
                    if not bps:
                        return fn == target
                    for bp in bps:
                        bp_abs = os.path.abspath(bp['path'])
                        if fn == bp_abs and frame.f_lineno == int(bp['line']):
                            cond = bp.get('condition')
                            if cond:
                                try:
                                    if not _safe_eval_cond(cond, frame.f_globals, frame.f_locals):
                                        continue
                                except Exception:
                                    continue
                            return True
                    return False
                def user_line(self, frame):
                    if self.done:
                        self.set_quit()
                        return
                    if self._matches(frame):
                        self.done = True
                        cur = frame
                        fid = 0
                        while cur is not None and fid < 32:
                            rel = os.path.relpath(cur.f_code.co_filename, os.getcwd())
                            print('===3012_DAP_FRAME==={}\\t{}\\t{}\\t{}\\t1'.format(fid, cur.f_code.co_name, rel, cur.f_lineno))
                            cur = cur.f_back
                            fid += 1
                        shown = 0
                        for k, v in sorted(frame.f_locals.items()):
                            if str(k).startswith('__') and str(k).endswith('__'):
                                continue
                            if shown >= 64:
                                break
                            r = repr(v).replace('\\r', ' ').replace('\\n', ' ')[:200]
                            print('===3012_DAP_VAR==={}\\t{}\\t{}'.format(k, type(v).__name__, r))
                            shown += 1
                        self.set_quit()
            with open(target, 'r', encoding='utf-8') as f:
                src = f.read()
            code = compile(src, target, 'exec')
            Snap().run(code, {'__name__': '__main__', '__file__': target})
            """
            let pyCmd = "python3 -c \(debugCoreShellSingleQuote(pyScript)) \(debugCoreShellSingleQuote("./" + safeTarget)) \(debugCoreShellSingleQuote(bpJSON)) < /dev/null"
            return debugCoreWrapWithTimeout(pyCmd, seconds: 30)

        case "cpp", "c++", "cc", "cxx", "c":
            guard debugCoreIsSafeGDBPath(safeTarget) else { return nil }
            for bp in breakpoints {
                guard debugCoreIsSafeGDBPath(bp.relativePath) else { return nil }
            }
            let compiler = (lang == "c") ? "gcc -std=c17 -g -O0" : "g++ -std=c++20 -g -O0"
            var gdbFlags: [String] = []
            if activeBPs.isEmpty {
                gdbFlags.append("-ex " + debugCoreShellSingleQuote("break main"))
            } else {
                for bp in activeBPs {
                    let breakCmd: String
                    if let cond = bp.condition, !cond.isEmpty {
                        breakCmd = "break \(bp.relativePath):\(bp.line) if \(cond)"
                    } else {
                        breakCmd = "break \(bp.relativePath):\(bp.line)"
                    }
                    gdbFlags.append("-ex " + debugCoreShellSingleQuote(breakCmd))
                }
            }
            gdbFlags.append("-ex " + debugCoreShellSingleQuote("run"))
            gdbFlags.append("-ex " + debugCoreShellSingleQuote("bt 32"))
            gdbFlags.append("-ex " + debugCoreShellSingleQuote("info locals"))
            gdbFlags.append("-ex " + debugCoreShellSingleQuote("quit"))
            let joinedFlags = gdbFlags.joined(separator: " ")
            let gdbCmd = "gdb -batch -nx \(joinedFlags) \"$T/prog\" < /dev/null"
            let timedGdb = debugCoreWrapWithTimeout(gdbCmd, seconds: 30)
            let linkFlag = (lang == "c") ? " -lm" : ""
            return "umask 077; T=$(mktemp -d /tmp/3012-dbg.XXXXXX) || exit 1; trap 'rm -rf \"$T\"' EXIT INT TERM; \(compiler) -o \"$T/prog\" \(debugCoreShellSingleQuote("./" + safeTarget))\(linkFlag) && \(timedGdb)"

        case "node", "js", "javascript", "ts", "typescript":
            let bpSpecs: [[String: Any]] = activeBPs.map { bp in
                var dict: [String: Any] = [
                    "path": bp.relativePath,
                    "line": bp.line
                ]
                if let cond = bp.condition {
                    dict["condition"] = cond
                }
                return dict
            }
            guard let jsonData = try? JSONSerialization.data(withJSONObject: bpSpecs, options: [.sortedKeys]),
                  let bpJSON = String(data: jsonData, encoding: .utf8) else {
                return nil
            }
            let nodeWrapper = """
            const inspector = require('inspector');
            const path = require('path');
            const url = require('url');
            const toFsPath = (u) => {
              if (!u) return '';
              if (u.startsWith('file://')) {
                try { return url.fileURLToPath(u); } catch (_) {
                  const stripped = u.replace(/^file:\\/\\//, '');
                  try { return decodeURIComponent(stripped); } catch (__) { return stripped; }
                }
              }
              return u;
            };
            const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&');
            const suffixRegex = (relPath) => {
              const raw = '/' + String(relPath).replace(/\\\\/g, '/').replace(/^\\/+/, '');
              const enc = encodeURI(raw);
              return enc === raw ? escapeRegex(raw) + '$' : '(?:' + escapeRegex(raw) + '|' + escapeRegex(enc) + ')$';
            };
            const target = path.resolve(process.argv[1]);
            const bps = JSON.parse(process.argv[2]);
            const session = new inspector.Session();
            session.connect();
            let done = false;
            const scripts = new Map();
            session.on('Debugger.scriptParsed', (m) => {
              scripts.set(m.params.scriptId, m.params.url || '');
            });
            const wantedPaths = bps.length > 0 ? bps.map((b) => path.resolve(b.path)) : [target];
            session.on('Debugger.paused', (m) => {
              if (done) { session.post('Debugger.resume'); return; }
              const frames = m.params.callFrames || [];
              const top = frames[0];
              if (!top) {
                session.post('Debugger.resume');
                return;
              }
              const topUrl = scripts.get(top.location.scriptId) || top.url || '';
              const normTop = toFsPath(topUrl);
              const resolvedTop = normTop ? path.resolve(normTop) : '';
              if (!wantedPaths.includes(resolvedTop)) {
                session.post('Debugger.resume');
                return;
              }
              done = true;
              frames.slice(0, 32).forEach((f, idx) => {
                const u = toFsPath(scripts.get(f.location.scriptId) || f.url || '');
                const rel = u ? path.relative(process.cwd(), u) : '<anonymous>';
                console.log('===3012_DAP_FRAME===' + idx + '\\t' + (f.functionName || '<anonymous>') + '\\t' + rel + '\\t' + (f.location.lineNumber + 1) + '\\t' + ((f.location.columnNumber || 0) + 1));
              });
              const localScope = (top.scopeChain || []).find((s) => s.type === 'local' || s.type === 'block');
              if (localScope && localScope.object && localScope.object.objectId) {
                session.post('Runtime.getProperties', { objectId: localScope.object.objectId, ownProperties: true }, (err, res) => {
                  if (!err && res && Array.isArray(res.result)) {
                    res.result.slice(0, 64).forEach((p) => {
                      if (!p.value) return;
                      const v = p.value.description !== undefined ? String(p.value.description) : String(p.value.value);
                      console.log('===3012_DAP_VAR===' + p.name + '\\t' + (p.value.type || 'any') + '\\t' + v.replace(/[\\r\\n]+/g, ' ').slice(0, 200));
                    });
                  }
                });
              }
              session.post('Debugger.disable');
              process.exit(0);
            });
            session.post('Debugger.enable');
            if (bps.length === 0) {
              const targetRel = path.relative(process.cwd(), target);
              session.post('Debugger.setBreakpointByUrl', { lineNumber: 0, urlRegex: suffixRegex(targetRel) });
            } else {
              bps.forEach((bp) => {
                const opts = { lineNumber: Math.max(0, Number(bp.line) - 1), urlRegex: suffixRegex(bp.path) };
                if (bp.condition) opts.condition = bp.condition;
                session.post('Debugger.setBreakpointByUrl', opts);
              });
            }
            require(target);
            """
            let nodeCmd = "node -e \(debugCoreShellSingleQuote(nodeWrapper)) -- \(debugCoreShellSingleQuote("./" + safeTarget)) \(debugCoreShellSingleQuote(bpJSON)) < /dev/null"
            return debugCoreWrapWithTimeout(nodeCmd, seconds: 30)

        default:
            return nil
        }
    }

    public static func parseDebugInspectOutput(_ output: String) -> (frames: [DAPStackFrame], variables: [DAPVariable]) {
        let cleaned = debugCoreStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")

        var frames: [DAPStackFrame] = []
        var variables: [DAPVariable] = []
        var seenFrameKeys: Set<String> = []
        var seenVarNames: Set<String> = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("===3012_DAP_FRAME===") {
                let payload = String(line.dropFirst("===3012_DAP_FRAME===".count))
                let parts = payload.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 4 {
                    let fid = Int(parts[0]) ?? frames.count
                    let name = parts[1].isEmpty ? "<frame>" : parts[1]
                    let sourcePath = parts[2].isEmpty ? nil : parts[2]
                    let lineNum = max(1, Int(parts[3]) ?? 1)
                    let colNum = parts.count >= 5 ? max(1, Int(parts[4]) ?? 1) : 1
                    let key = "\(fid)|\(name)|\(sourcePath ?? "")|\(lineNum)"
                    if seenFrameKeys.insert(key).inserted {
                        frames.append(DAPStackFrame(
                            id: fid,
                            name: name,
                            sourcePath: sourcePath,
                            line: lineNum,
                            column: colNum
                        ))
                    }
                }
                continue
            }

            if line.hasPrefix("===3012_DAP_VAR===") {
                let payload = String(line.dropFirst("===3012_DAP_VAR===".count))
                let parts = payload.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 3, !parts[0].isEmpty {
                    let name = parts[0]
                    let typeName = parts[1].isEmpty ? nil : parts[1]
                    let val = parts[2...].joined(separator: "\t")
                    if seenVarNames.insert(name).inserted {
                        variables.append(DAPVariable(name: name, value: val, typeName: typeName, variablesReference: 0))
                    }
                } else if parts.count == 2, !parts[0].isEmpty {
                    let name = parts[0]
                    if seenVarNames.insert(name).inserted {
                        variables.append(DAPVariable(name: name, value: parts[1], typeName: nil, variablesReference: 0))
                    }
                }
                continue
            }

            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)

            if line.hasPrefix("#"), let regex = DebugCoreRegex.gdbFrame,
               let match = regex.firstMatch(in: line, options: [], range: fullRange) {
                let fidStr = nsLine.substring(with: match.range(at: 1))
                let fnName = nsLine.substring(with: match.range(at: 2))
                let srcPath: String? = match.range(at: 3).location != NSNotFound
                    ? nsLine.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
                    : nil
                let lineNum: Int = match.range(at: 4).location != NSNotFound
                    ? max(1, Int(nsLine.substring(with: match.range(at: 4))) ?? 1)
                    : 1
                let fid = Int(fidStr) ?? frames.count
                let key = "\(fid)|\(fnName)|\(srcPath ?? "")|\(lineNum)"
                if seenFrameKeys.insert(key).inserted {
                    frames.append(DAPStackFrame(
                        id: fid,
                        name: fnName,
                        sourcePath: srcPath,
                        line: lineNum,
                        column: 1
                    ))
                }
                continue
            }

            if !line.hasPrefix("Breakpoint ")
                && !line.hasPrefix("Temporary ")
                && !line.hasPrefix("Thread ")
                && !line.hasPrefix("Starting ")
                && !line.hasPrefix("[")
                && !line.hasPrefix("No locals"),
               let regex = DebugCoreRegex.gdbVar,
               let match = regex.firstMatch(in: line, options: [], range: fullRange) {
                let name = nsLine.substring(with: match.range(at: 1))
                let value = nsLine.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                if seenVarNames.insert(name).inserted {
                    variables.append(DAPVariable(name: name, value: value, typeName: nil, variablesReference: 0))
                }
            }
        }

        return (frames, variables)
    }
}

// MARK: - #22 Test Explorer & LCOV Coverage

public enum TestFrameworkKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case pytest
    case jest
    case vitest
    case swiftTest
    case goTest
    case cargoTest

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pytest: return "Pytest"
        case .jest: return "Jest"
        case .vitest: return "Vitest"
        case .swiftTest: return "Swift Test"
        case .goTest: return "Go Test"
        case .cargoTest: return "Cargo Test"
        }
    }
}

public enum TestOutcome: String, Codable, Equatable, Sendable {
    case passed
    case failed
    case skipped
}

public struct TestCaseResult: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(suite)::\(name)" }
    public let suite: String
    public let name: String
    public let outcome: TestOutcome
    public let durationMs: Int?
    public let failureMessage: String?
    public let filePath: String?
    public let lineNumber: Int?

    public init(
        suite: String,
        name: String,
        outcome: TestOutcome,
        durationMs: Int? = nil,
        failureMessage: String? = nil,
        filePath: String? = nil,
        lineNumber: Int? = nil
    ) {
        self.suite = suite
        self.name = name
        self.outcome = outcome
        self.durationMs = durationMs
        self.failureMessage = failureMessage
        self.filePath = filePath
        self.lineNumber = lineNumber
    }
}

public struct TestSuiteSummary: Codable, Equatable, Sendable {
    public let framework: TestFrameworkKind
    public let cases: [TestCaseResult]
    public let passedCount: Int
    public let failedCount: Int
    public let skippedCount: Int
    public let totalDurationMs: Int?

    public init(
        framework: TestFrameworkKind,
        cases: [TestCaseResult],
        passedCount: Int,
        failedCount: Int,
        skippedCount: Int,
        totalDurationMs: Int? = nil
    ) {
        self.framework = framework
        self.cases = cases
        self.passedCount = passedCount
        self.failedCount = failedCount
        self.skippedCount = skippedCount
        self.totalDurationMs = totalDurationMs
    }
}

public struct FileCoverageSummary: Identifiable, Codable, Equatable, Sendable {
    public var id: String { filePath }
    public let filePath: String
    public let linesFound: Int
    public let linesHit: Int
    public let uncoveredLines: [Int]
    public let percentage: Double

    public init(
        filePath: String,
        linesFound: Int,
        linesHit: Int,
        uncoveredLines: [Int],
        percentage: Double
    ) {
        self.filePath = filePath
        self.linesFound = linesFound
        self.linesHit = linesHit
        self.uncoveredLines = uncoveredLines
        self.percentage = percentage
    }
}

public enum TestExplorerCore {
    public static func detectFramework(workspaceFileNames: [String]) -> TestFrameworkKind {
        let loweredPaths = workspaceFileNames.map {
            $0.replacingOccurrences(of: "\\", with: "/").lowercased()
        }
        let baseNames = Set(loweredPaths.map { path in
            if let slash = path.lastIndex(of: "/") {
                return String(path[path.index(after: slash)...])
            }
            return path
        })

        let vitestConfigs: Set<String> = ["vitest.config.ts", "vitest.config.js", "vitest.config.mts", "vitest.config.mjs"]
        if !baseNames.isDisjoint(with: vitestConfigs) {
            return .vitest
        }

        let jestConfigs: Set<String> = ["jest.config.js", "jest.config.ts", "jest.config.cjs", "jest.config.mjs", "jest.config.json"]
        if !baseNames.isDisjoint(with: jestConfigs) {
            return .jest
        }

        if baseNames.contains("cargo.toml") {
            return .cargoTest
        }
        if baseNames.contains("go.mod") || baseNames.contains(where: { $0.hasSuffix("_test.go") }) {
            return .goTest
        }
        if baseNames.contains("package.swift") {
            return .swiftTest
        }

        let pytestMarkers: Set<String> = ["pytest.ini", "pyproject.toml", "conftest.py", "tox.ini", "requirements.txt"]
        if !baseNames.isDisjoint(with: pytestMarkers)
            || baseNames.contains(where: { ($0.hasPrefix("test_") || $0.hasSuffix("_test.py")) && $0.hasSuffix(".py") }) {
            return .pytest
        }

        if baseNames.contains("package.json")
            || baseNames.contains(where: { $0.hasSuffix(".test.ts") || $0.hasSuffix(".spec.ts") || $0.hasSuffix(".test.js") || $0.hasSuffix(".spec.js") }) {
            return .jest
        }

        if baseNames.contains(where: { $0.hasSuffix(".swift") }) {
            return .swiftTest
        }
        if baseNames.contains(where: { $0.hasSuffix(".rs") }) {
            return .cargoTest
        }
        if baseNames.contains(where: { $0.hasSuffix(".go") }) {
            return .goTest
        }
        return .pytest
    }

    public static func buildRunAllCommand(framework: TestFrameworkKind, withCoverage: Bool) -> String {
        switch framework {
        case .pytest:
            return withCoverage
                ? "python3 -m pytest -v --cov=. --cov-report=lcov:coverage.lcov"
                : "python3 -m pytest -v"
        case .jest:
            return withCoverage
                ? "npx jest --verbose --coverage --coverageReporters=lcov --coverageReporters=text-summary"
                : "npx jest --verbose"
        case .vitest:
            return withCoverage
                ? "npx vitest run --reporter=verbose --coverage --coverage.reporter=lcov"
                : "npx vitest run --reporter=verbose"
        case .swiftTest:
            return withCoverage
                ? "swift test --enable-code-coverage"
                : "swift test"
        case .goTest:
            return withCoverage
                ? "go test -v -coverprofile=coverage.out ./..."
                : "go test -v ./..."
        case .cargoTest:
            return withCoverage
                ? "cargo test -- --nocapture"
                : "cargo test"
        }
    }

    public static func buildRerunSingleTestCommand(
        framework: TestFrameworkKind,
        suite: String,
        testName: String
    ) -> String? {
        guard !debugCoreContainsControlOrNewline(suite),
              !debugCoreContainsControlOrNewline(testName) else {
            return nil
        }
        let cleanSuite = suite.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = testName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty,
              cleanName.count <= 512,
              cleanSuite.count <= 512,
              !cleanSuite.hasPrefix("-"),
              !cleanName.hasPrefix("-") else {
            return nil
        }

        if !cleanSuite.isEmpty {
            if AgentContextSecretGuard.isSensitivePath(cleanSuite)
                || cleanSuite == ".."
                || cleanSuite.contains("..")
                || cleanSuite.hasPrefix("/")
                || cleanSuite.contains("\\") {
                return nil
            }
        }

        switch framework {
        case .pytest:
            if !cleanSuite.isEmpty {
                let firstSegment = cleanSuite.components(separatedBy: "::").first ?? cleanSuite
                if firstSegment.hasSuffix(".py") || firstSegment.contains("/") || firstSegment.hasPrefix(".") {
                    guard let safeSuite = debugCoreValidatedRelativePath(firstSegment) else {
                        return nil
                    }
                    let rest = String(cleanSuite.dropFirst(firstSegment.count))
                    guard !rest.contains(".."), !rest.hasPrefix("-") else { return nil }
                    let nodeID = "\(safeSuite)\(rest)::\(cleanName)"
                    return "python3 -m pytest -v -- \(debugCoreShellSingleQuote(nodeID))"
                }
            }
            guard isSafePytestKIdentifier(cleanName) else { return nil }
            return "python3 -m pytest -v -k=\(debugCoreShellSingleQuote(cleanName))"

        case .jest:
            if isSafeJSTestFilePath(cleanSuite) || cleanSuite.contains("/") {
                guard let safeSuite = debugCoreValidatedRelativePath(cleanSuite) else {
                    return nil
                }
                return "npx jest --verbose --runTestsByPath \(debugCoreShellSingleQuote("./" + safeSuite)) --testNamePattern=\(debugCoreShellSingleQuote(debugCoreEscapeRegexLiteral(cleanName)))"
            }
            let pattern = cleanSuite.isEmpty ? cleanName : "\(cleanSuite) \(cleanName)"
            return "npx jest --verbose --testNamePattern=\(debugCoreShellSingleQuote(debugCoreEscapeRegexLiteral(pattern)))"

        case .vitest:
            if isSafeJSTestFilePath(cleanSuite) || cleanSuite.contains("/") {
                guard let safeSuite = debugCoreValidatedRelativePath(cleanSuite) else {
                    return nil
                }
                return "npx vitest run --reporter=verbose \(debugCoreShellSingleQuote("./" + safeSuite)) -t=\(debugCoreShellSingleQuote(debugCoreEscapeRegexLiteral(cleanName)))"
            }
            let pattern = cleanSuite.isEmpty ? cleanName : "\(cleanSuite) \(cleanName)"
            return "npx vitest run --reporter=verbose -t=\(debugCoreShellSingleQuote(debugCoreEscapeRegexLiteral(pattern)))"

        case .swiftTest:
            let escapedName = debugCoreEscapeRegexLiteral(cleanName)
            let filter = cleanSuite.isEmpty
                ? escapedName
                : "\(debugCoreEscapeRegexLiteral(cleanSuite))/\(escapedName)"
            return "swift test --filter=\(debugCoreShellSingleQuote(filter))"

        case .goTest:
            let anchored = "^\(debugCoreEscapeRegexLiteral(cleanName))$"
            return "go test -v -run=\(debugCoreShellSingleQuote(anchored)) ./..."

        case .cargoTest:
            let target = cleanSuite.isEmpty ? cleanName : "\(cleanSuite)::\(cleanName)"
            return "cargo test -- --exact -- \(debugCoreShellSingleQuote(target))"
        }
    }

    private static func isSafePytestKIdentifier(_ raw: String) -> Bool {
        guard !raw.isEmpty, !raw.hasPrefix("-") else { return false }
        let lowered = raw.lowercased()
        if lowered == "and" || lowered == "or" || lowered == "not" {
            return false
        }
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isAllowed = (v == 95 || v == 46 || v == 58 || v == 47 || v == 45) // _ . : / -
            if !isAlphaNum && !isAllowed {
                return false
            }
        }
        return true
    }

    private static func isSafeJSTestFilePath(_ path: String) -> Bool {
        let lower = path.lowercased()
        let exts = [".js", ".jsx", ".ts", ".tsx", ".mjs", ".cjs"]
        return exts.contains(where: { lower.hasSuffix($0) })
    }

    private static func safeDurationMs(_ raw: Double, multiplier: Double) -> Int? {
        guard raw.isFinite && raw >= 0 && multiplier.isFinite && multiplier > 0 else { return nil }
        let scaled = (raw * multiplier).rounded()
        guard scaled.isFinite && scaled >= 0 else { return nil }
        return Int(min(scaled, 86_400_000.0))
    }

    public static func parseTestOutput(_ output: String, framework: TestFrameworkKind) -> TestSuiteSummary {
        let cleaned = debugCoreStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = cleaned.components(separatedBy: "\n")

        let cases: [TestCaseResult]
        switch framework {
        case .pytest:
            cases = parsePytestLines(lines)
        case .jest, .vitest:
            cases = parseJestOrVitestLines(lines)
        case .swiftTest:
            cases = parseSwiftTestLines(lines)
        case .goTest:
            cases = parseGoTestLines(lines)
        case .cargoTest:
            cases = parseCargoTestLines(lines)
        }

        let passed = cases.filter { $0.outcome == .passed }.count
        let failed = cases.filter { $0.outcome == .failed }.count
        let skipped = cases.filter { $0.outcome == .skipped }.count
        let knownDurations = cases.compactMap(\.durationMs)
        let totalDuration: Int? = knownDurations.isEmpty ? nil : knownDurations.reduce(0) { acc, item in
            let (sum, overflow) = acc.addingReportingOverflow(item)
            return overflow ? Int.max : sum
        }

        return TestSuiteSummary(
            framework: framework,
            cases: cases,
            passedCount: passed,
            failedCount: failed,
            skippedCount: skipped,
            totalDurationMs: totalDuration
        )
    }

    private static func parsePytestLines(_ lines: [String]) -> [TestCaseResult] {
        var cases: [TestCaseResult] = []
        var failureNotes: [String: String] = [:]

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let ns = trimmed as NSString
            if let regex = DebugCoreRegex.pytestSummaryFail,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) {
                let nodeID = ns.substring(with: match.range(at: 1))
                if match.range(at: 2).location != NSNotFound {
                    failureNotes[nodeID] = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                }
            }
        }

        var seenIDs: Set<String> = []
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let ns = trimmed as NSString
            guard let regex = DebugCoreRegex.pytestItem,
                  let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) else {
                continue
            }
            let nodeID = ns.substring(with: match.range(at: 1))
            guard seenIDs.insert(nodeID).inserted else { continue }
            let statusStr = ns.substring(with: match.range(at: 2))
            let parenNote = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)) : nil

            let outcome: TestOutcome
            switch statusStr {
            case "PASSED", "XPASS": outcome = .passed
            case "SKIPPED", "XFAIL": outcome = .skipped
            default: outcome = .failed
            }

            let splitRange = nodeID.range(of: "::", options: .backwards)
            let suite: String
            let name: String
            if let splitRange {
                suite = String(nodeID[..<splitRange.lowerBound])
                name = String(nodeID[splitRange.upperBound...])
            } else {
                suite = "pytest"
                name = nodeID
            }

            let filePart = suite.components(separatedBy: "::").first
            let filePath = (filePart?.hasSuffix(".py") == true) ? filePart : nil
            let failMsg = outcome == .failed ? (failureNotes[nodeID] ?? parenNote) : nil

            cases.append(TestCaseResult(
                suite: suite,
                name: name,
                outcome: outcome,
                durationMs: nil,
                failureMessage: failMsg,
                filePath: filePath,
                lineNumber: nil
            ))
        }
        return cases
    }

    private static func parseJestOrVitestLines(_ lines: [String]) -> [TestCaseResult] {
        var cases: [TestCaseResult] = []
        var currentSuite = "default"
        var currentFilePath: String? = nil

        var idx = 0
        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let nsTrim = trimmed as NSString

            if let headerRegex = DebugCoreRegex.jestSuiteHeader,
               let hMatch = headerRegex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: nsTrim.length)) {
                let path = nsTrim.substring(with: hMatch.range(at: 1))
                currentSuite = path
                currentFilePath = path
                idx += 1
                continue
            }

            let nsLine = line as NSString
            if let regex = DebugCoreRegex.jestTestLine,
               let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)) {
                let marker = nsLine.substring(with: match.range(at: 1))
                let rawBody = nsLine.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)

                // Ignore Vitest file/describe summary headers like "✓ src/foo.test.ts (3 tests) 12ms" or "✓ Calculator (2)"
                let nsRawBody = rawBody as NSString
                if (marker == "✓" || marker == "×" || marker == "✕" || marker == "✔" || marker == "✘")
                    && !rawBody.contains(" > "),
                   let grpRegex = DebugCoreRegex.vitestGroupCount,
                   grpRegex.firstMatch(in: rawBody, options: [], range: NSRange(location: 0, length: nsRawBody.length)) != nil {
                    if let firstToken = rawBody.split(separator: " ").first {
                        let candidate = String(firstToken)
                        if isSafeJSTestFilePath(candidate) {
                            currentSuite = candidate
                            currentFilePath = candidate
                        }
                    }
                    idx += 1
                    continue
                }

                let outcome: TestOutcome
                switch marker {
                case "✓", "√", "✔", "PASS": outcome = .passed
                case "✕", "×", "✗", "✘", "FAIL": outcome = .failed
                default: outcome = .skipped
                }

                var durationMs: Int? = nil
                if match.range(at: 3).location != NSNotFound, match.range(at: 4).location != NSNotFound,
                   let val = Double(nsLine.substring(with: match.range(at: 3))) {
                    let unit = nsLine.substring(with: match.range(at: 4))
                    durationMs = safeDurationMs(val, multiplier: unit == "s" ? 1000.0 : 1.0)
                } else if match.range(at: 5).location != NSNotFound, match.range(at: 6).location != NSNotFound,
                          let val = Double(nsLine.substring(with: match.range(at: 5))) {
                    let unit = nsLine.substring(with: match.range(at: 6))
                    durationMs = safeDurationMs(val, multiplier: unit == "s" ? 1000.0 : 1.0)
                }

                var suiteName = currentSuite
                var testName = rawBody
                var filePath = currentFilePath

                if rawBody.contains(" > ") {
                    let segments = rawBody.components(separatedBy: " > ").map { $0.trimmingCharacters(in: .whitespaces) }
                    if segments.count >= 2 {
                        if let first = segments.first, isSafeJSTestFilePath(first) {
                            filePath = first
                            suiteName = first
                        } else {
                            suiteName = segments.dropLast().joined(separator: " > ")
                        }
                        testName = segments.last ?? rawBody
                    }
                }

                var failureMessage: String? = nil
                if outcome == .failed {
                    var errLines: [String] = []
                    var look = idx + 1
                    while look < lines.count && errLines.count < 5 {
                        let nextTrim = lines[look].trimmingCharacters(in: .whitespaces)
                        if nextTrim.isEmpty { break }
                        if nextTrim.hasPrefix("✓") || nextTrim.hasPrefix("✕") || nextTrim.hasPrefix("×")
                            || nextTrim.hasPrefix("○") || nextTrim.hasPrefix("PASS ") || nextTrim.hasPrefix("FAIL ") {
                            break
                        }
                        if nextTrim.contains("Error") || nextTrim.hasPrefix("Expected") || nextTrim.hasPrefix("Received") || nextTrim.hasPrefix("Assertion") || nextTrim.hasPrefix("->") {
                            errLines.append(nextTrim)
                        }
                        look += 1
                    }
                    if !errLines.isEmpty {
                        failureMessage = errLines.joined(separator: "\n")
                    }
                }

                cases.append(TestCaseResult(
                    suite: suiteName,
                    name: testName,
                    outcome: outcome,
                    durationMs: durationMs,
                    failureMessage: failureMessage,
                    filePath: filePath,
                    lineNumber: nil
                ))
            }
            idx += 1
        }
        return cases
    }

    private static func parseSwiftTestLines(_ lines: [String]) -> [TestCaseResult] {
        var cases: [TestCaseResult] = []
        var failureByKey: [String: (message: String, file: String?, line: Int?)] = [:]

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let ns = trimmed as NSString
            if let regex = DebugCoreRegex.xcFail,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) {
                let file = ns.substring(with: match.range(at: 1))
                let lineNum = Int(ns.substring(with: match.range(at: 2)))
                let msg = ns.substring(with: match.range(at: 6)).trimmingCharacters(in: .whitespaces)
                if match.range(at: 3).location != NSNotFound && match.range(at: 4).location != NSNotFound {
                    let cls = ns.substring(with: match.range(at: 3))
                    let fn = ns.substring(with: match.range(at: 4))
                    let shortCls = cls.components(separatedBy: ".").last ?? cls
                    failureByKey["\(cls)::\(fn)"] = (msg, file, lineNum)
                    failureByKey["\(shortCls)::\(fn)"] = (msg, file, lineNum)
                } else if match.range(at: 5).location != NSNotFound {
                    let key = ns.substring(with: match.range(at: 5))
                    failureByKey[key] = (msg, file, lineNum)
                }
            }
        }

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let ns = trimmed as NSString

            if let regex = DebugCoreRegex.xcCase,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) {
                let identifier = ns.substring(with: match.range(at: 1))
                let statusStr = ns.substring(with: match.range(at: 2))
                let ms = Double(ns.substring(with: match.range(at: 3))).flatMap { safeDurationMs($0, multiplier: 1000.0) }

                let suite: String
                let name: String
                if identifier.hasPrefix("-[") && identifier.hasSuffix("]") {
                    let inner = String(identifier.dropFirst(2).dropLast(1))
                    let parts = inner.split(separator: " ", maxSplits: 1).map(String.init)
                    suite = parts.first ?? "XCTest"
                    name = parts.count > 1 ? parts[1] : inner
                } else if let dot = identifier.lastIndex(of: ".") {
                    suite = String(identifier[..<dot])
                    name = String(identifier[identifier.index(after: dot)...])
                } else {
                    suite = "XCTest"
                    name = identifier
                }

                let outcome: TestOutcome
                switch statusStr {
                case "passed": outcome = .passed
                case "failed": outcome = .failed
                default: outcome = .skipped
                }

                let shortSuite = suite.components(separatedBy: ".").last ?? suite
                let diag = failureByKey["\(suite)::\(name)"] ?? failureByKey["\(shortSuite)::\(name)"]

                cases.append(TestCaseResult(
                    suite: suite,
                    name: name,
                    outcome: outcome,
                    durationMs: ms,
                    failureMessage: outcome == .failed ? diag?.message : nil,
                    filePath: diag?.file,
                    lineNumber: diag?.line
                ))
                continue
            }

            if let regex = DebugCoreRegex.swiftTesting,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) {
                let name = ns.substring(with: match.range(at: 1))
                let statusStr = ns.substring(with: match.range(at: 2))
                let ms: Int?
                if match.range(at: 3).location != NSNotFound, let secs = Double(ns.substring(with: match.range(at: 3))) {
                    ms = safeDurationMs(secs, multiplier: 1000.0)
                } else {
                    ms = nil
                }
                let outcome: TestOutcome
                switch statusStr {
                case "passed": outcome = .passed
                case "failed": outcome = .failed
                default: outcome = .skipped
                }
                cases.append(TestCaseResult(
                    suite: "SwiftTesting",
                    name: name,
                    outcome: outcome,
                    durationMs: ms
                ))
            }
        }
        return cases
    }

    private static func parseGoTestLines(_ lines: [String]) -> [TestCaseResult] {
        var cases: [TestCaseResult] = []
        var activeTestName: String? = nil
        var activeLogs: [String] = []
        var activeFile: String? = nil
        var activeLine: Int? = nil

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let ns = trimmed as NSString

            if let regex = DebugCoreRegex.goRun,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) {
                activeTestName = ns.substring(with: match.range(at: 1))
                activeLogs = []
                activeFile = nil
                activeLine = nil
                continue
            }

            if let regex = DebugCoreRegex.goResult,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) {
                let status = ns.substring(with: match.range(at: 1))
                let name = ns.substring(with: match.range(at: 2))
                let ms = Double(ns.substring(with: match.range(at: 3))).flatMap { safeDurationMs($0, multiplier: 1000.0) }

                let outcome: TestOutcome
                switch status {
                case "PASS": outcome = .passed
                case "FAIL": outcome = .failed
                default: outcome = .skipped
                }

                let failMsg = (outcome == .failed && activeTestName == name && !activeLogs.isEmpty)
                    ? activeLogs.joined(separator: "\n")
                    : nil
                let suite = name.contains("/") ? String(name.prefix(while: { $0 != "/" })) : "go"

                cases.append(TestCaseResult(
                    suite: suite,
                    name: name,
                    outcome: outcome,
                    durationMs: ms,
                    failureMessage: failMsg,
                    filePath: activeTestName == name ? activeFile : nil,
                    lineNumber: activeTestName == name ? activeLine : nil
                ))
                if activeTestName == name {
                    activeTestName = nil
                    activeLogs = []
                    activeFile = nil
                    activeLine = nil
                }
                continue
            }

            if activeTestName != nil,
               let regex = DebugCoreRegex.goLoc,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) {
                if activeFile == nil {
                    activeFile = ns.substring(with: match.range(at: 1))
                    activeLine = Int(ns.substring(with: match.range(at: 2)))
                }
                activeLogs.append(ns.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces))
            }
        }
        return cases
    }

    private static func parseCargoTestLines(_ lines: [String]) -> [TestCaseResult] {
        var failureMap: [String: (message: String, file: String?, line: Int?)] = [:]
        var currentFailKey: String? = nil
        var failBuffer: [String] = []
        var failFile: String? = nil
        var failLine: Int? = nil

        func flushFailBlock() {
            if let key = currentFailKey, !failBuffer.isEmpty {
                failureMap[key] = (failBuffer.joined(separator: "\n"), failFile, failLine)
            }
            currentFailKey = nil
            failBuffer = []
            failFile = nil
            failLine = nil
        }

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let ns = trimmed as NSString
            if let regex = DebugCoreRegex.cargoBlockHeader,
               let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) {
                flushFailBlock()
                currentFailKey = ns.substring(with: match.range(at: 1))
                continue
            }
            if currentFailKey != nil {
                if trimmed == "failures:" || trimmed.hasPrefix("test result:") {
                    flushFailBlock()
                    continue
                }
                if !trimmed.isEmpty {
                    if failFile == nil, let pRegex = DebugCoreRegex.cargoPanicLoc,
                       let pMatch = pRegex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) {
                        failFile = ns.substring(with: pMatch.range(at: 1))
                        failLine = Int(ns.substring(with: pMatch.range(at: 2)))
                    }
                    if failBuffer.count < 6 {
                        failBuffer.append(trimmed)
                    }
                }
            }
        }
        flushFailBlock()

        var cases: [TestCaseResult] = []
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            let ns = trimmed as NSString
            guard let regex = DebugCoreRegex.cargoTest,
                  let match = regex.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: ns.length)) else {
                continue
            }
            let fullName = ns.substring(with: match.range(at: 1))
            let status = ns.substring(with: match.range(at: 2))
            let outcome: TestOutcome
            switch status {
            case "ok": outcome = .passed
            case "FAILED": outcome = .failed
            default: outcome = .skipped
            }

            let suite: String
            let name: String
            if let sep = fullName.range(of: "::", options: .backwards) {
                suite = String(fullName[..<sep.lowerBound])
                name = String(fullName[sep.upperBound...])
            } else {
                suite = "cargo"
                name = fullName
            }

            let diag = outcome == .failed ? failureMap[fullName] : nil
            cases.append(TestCaseResult(
                suite: suite,
                name: name,
                outcome: outcome,
                durationMs: nil,
                failureMessage: diag?.message,
                filePath: diag?.file,
                lineNumber: diag?.line
            ))
        }
        return cases
    }

    public static func parseLCOVCoverage(_ lcov: String) -> [FileCoverageSummary] {
        let normalized = lcov.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var results: [FileCoverageSummary] = []
        var currentFile: String? = nil
        var daHits: [Int: Int] = [:]
        var explicitLF: Int? = nil
        var explicitLH: Int? = nil

        func finalizeCurrent() {
            guard let file = currentFile, !file.isEmpty else { return }
            let uncoveredAll = daHits
                .filter { $0.value <= 0 }
                .map(\.key)
                .sorted()
            let cappedUncovered = uncoveredAll.count > 500 ? Array(uncoveredAll.prefix(500)) : uncoveredAll

            let found = max(0, explicitLF ?? daHits.count)
            let rawHit = max(0, explicitLH ?? daHits.values.filter { $0 > 0 }.count)
            let hit = found > 0 ? min(rawHit, found) : 0
            let pct: Double = found > 0
                ? min(100.0, max(0.0, (Double(hit) / Double(found)) * 100.0))
                : 0.0

            results.append(FileCoverageSummary(
                filePath: file,
                linesFound: found,
                linesHit: hit,
                uncoveredLines: cappedUncovered,
                percentage: pct
            ))
            currentFile = nil
            daHits = [:]
            explicitLF = nil
            explicitLH = nil
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("SF:") {
                if currentFile != nil {
                    finalizeCurrent()
                }
                var path = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                while path.hasPrefix("./") {
                    path = String(path.dropFirst(2))
                }
                currentFile = path
            } else if line.hasPrefix("DA:") {
                let body = String(line.dropFirst(3))
                let parts = body.split(separator: ",", omittingEmptySubsequences: false)
                if parts.count >= 2,
                   let lineNo = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                   let hits = Int(parts[1].trimmingCharacters(in: .whitespaces)),
                   lineNo >= 1 {
                    let prev = daHits[lineNo] ?? 0
                    daHits[lineNo] = max(prev, hits)
                }
            } else if line.hasPrefix("LF:") {
                explicitLF = Int(String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("LH:") {
                explicitLH = Int(String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces))
            } else if line == "end_of_record" {
                finalizeCurrent()
            }
        }

        finalizeCurrent()
        return results.sorted { $0.filePath < $1.filePath }
    }
}

// MARK: - #23 Live Structured Log Tail

public enum StructuredLogLevel: Int, CaseIterable, Comparable, Codable, Identifiable, Sendable {
    case unknown = 0
    case trace = 1
    case debug = 2
    case info = 3
    case warn = 4
    case error = 5
    case fatal = 6

    public var id: Int { rawValue }

    public static func < (lhs: StructuredLogLevel, rhs: StructuredLogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .unknown: return "LOG"
        case .trace: return "TRACE"
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .warn: return "WARN"
        case .error: return "ERROR"
        case .fatal: return "FATAL"
        }
    }
}

public enum LogTailSourceKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case docker
    case journalctl
    case pm2
    case workspaceFile

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .docker: return "Docker"
        case .journalctl: return "Journald"
        case .pm2: return "PM2"
        case .workspaceFile: return "Workspace File"
        }
    }
}

public struct StructuredLogEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let timestamp: String?
    public let level: StructuredLogLevel
    public let service: String?
    public let message: String
    public let fields: [String: String]
    public let isJSON: Bool
    public let rawLine: String

    public init(
        id: Int,
        timestamp: String?,
        level: StructuredLogLevel,
        service: String?,
        message: String,
        fields: [String: String] = [:],
        isJSON: Bool = false,
        rawLine: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.service = service
        self.message = message
        self.fields = fields
        self.isJSON = isJSON
        self.rawLine = rawLine
    }
}

public enum StructuredLogParserCore {
    public static func parseLine(_ rawLine: String, lineIndex: Int) -> StructuredLogEntry {
        let stripped = debugCoreStripANSI(rawLine).trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
        let trimmed = stripped.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
           let jsonEntry = parseJSONLine(trimmed, rawLine: stripped, lineIndex: lineIndex) {
            return jsonEntry
        }

        if let logfmtEntry = parseLogfmtLine(trimmed, rawLine: stripped, lineIndex: lineIndex) {
            return logfmtEntry
        }

        return parsePlainOrSyslogLine(trimmed, rawLine: stripped, lineIndex: lineIndex)
    }

    public static func parseLines(_ text: String, maxEntries: Int = 2000) -> [StructuredLogEntry] {
        let limit = max(1, maxEntries)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let allNonEmpty = normalized
            .components(separatedBy: "\n")
            .enumerated()
            .filter { !$0.element.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        let slice = allNonEmpty.count > limit
            ? Array(allNonEmpty.suffix(limit))
            : allNonEmpty

        return slice.map { pair in
            parseLine(pair.element, lineIndex: pair.offset)
        }
    }

    public static func filter(
        _ entries: [StructuredLogEntry],
        minLevel: StructuredLogLevel?,
        searchQuery: String,
        onlyJSON: Bool
    ) -> [StructuredLogEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.filter { entry in
            if onlyJSON && !entry.isJSON {
                return false
            }
            if let minLevel, entry.level < minLevel {
                return false
            }
            if q.isEmpty {
                return true
            }
            if entry.message.lowercased().contains(q)
                || entry.rawLine.lowercased().contains(q)
                || (entry.service?.lowercased().contains(q) == true) {
                return true
            }
            for (k, v) in entry.fields {
                if k.lowercased().contains(q) || v.lowercased().contains(q) {
                    return true
                }
            }
            return false
        }
    }

    public static func isValidServiceOrContainerName(_ name: String) -> Bool {
        guard !name.isEmpty,
              name.count <= 128,
              !name.hasPrefix("-"),
              !name.contains("..") else {
            return false
        }
        for scalar in name.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isAllowedPunct = (v == 95 || v == 46 || v == 58 || v == 64 || v == 45) // _ . : @ -
            if !isAlphaNum && !isAllowedPunct {
                return false
            }
        }
        return true
    }

    public static func buildRemoteLogTailCommand(
        source: LogTailSourceKind,
        targetName: String,
        lines: Int
    ) -> String? {
        guard !debugCoreContainsControlOrNewline(targetName) else { return nil }
        let trimmed = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let clampedLines = max(10, min(lines, 1000))

        switch source {
        case .docker:
            guard isValidServiceOrContainerName(trimmed) else { return nil }
            return "docker logs --tail \(clampedLines) --timestamps -- \(debugCoreShellSingleQuote(trimmed)) 2>&1 | tail -c 524288"
        case .journalctl:
            guard isValidServiceOrContainerName(trimmed) else { return nil }
            return "journalctl -u \(debugCoreShellSingleQuote(trimmed)) -n \(clampedLines) --no-pager -o short-iso 2>&1 | tail -c 524288"
        case .pm2:
            guard isValidServiceOrContainerName(trimmed) else { return nil }
            return "pm2 logs \(debugCoreShellSingleQuote(trimmed)) --nostream --lines \(clampedLines) 2>&1 | tail -c 524288"
        case .workspaceFile:
            guard let safeRel = debugCoreValidatedRelativePath(trimmed) else { return nil }
            let qTarget = debugCoreShellSingleQuote(safeRel)
            return "W=$(pwd -P) && P=\(qTarget) && [ -f \"$P\" ] && [ ! -L \"$P\" ] && D=$(cd \"$(dirname -- \"$P\")\" 2>/dev/null && pwd -P) && case \"$D/$(basename -- \"$P\")\" in \"$W\"/*) tail -n \(clampedLines) -- \"$P\" 2>&1 | tail -c 524288 ;; *) echo 'Refused symlink escape' >&2; exit 1 ;; esac"
        }
    }

    // MARK: - Private Log Parsers

    private static func parseJSONLine(_ trimmed: String, rawLine: String, lineIndex: Int) -> StructuredLogEntry? {
        guard let data = trimmed.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return nil
        }

        let levelKeys = ["level", "severity", "lvl", "log.level"]
        let timeKeys = ["timestamp", "time", "ts", "@timestamp", "date"]
        let serviceKeys = ["service", "logger", "component", "app", "module", "name"]
        let msgKeys = ["msg", "message", "event", "err", "error"]

        var consumedKeys: Set<String> = []

        var detectedLevel: StructuredLogLevel = .unknown
        for key in levelKeys {
            if let val = dict[key] {
                let parsed = mapLevelValue(val)
                if parsed != .unknown {
                    detectedLevel = parsed
                    consumedKeys.insert(key)
                    break
                }
            }
        }

        var detectedTime: String? = nil
        for key in timeKeys {
            if let val = dict[key], let str = scalarToString(val) {
                detectedTime = str
                consumedKeys.insert(key)
                break
            }
        }

        var detectedService: String? = nil
        for key in serviceKeys {
            if let val = dict[key], let str = scalarToString(val) {
                detectedService = str
                consumedKeys.insert(key)
                break
            }
        }

        var detectedMsg: String? = nil
        for key in msgKeys {
            if let str = dict[key] as? String {
                detectedMsg = str
                consumedKeys.insert(key)
                break
            }
        }

        var fields: [String: String] = [:]
        for (key, value) in dict where !consumedKeys.contains(key) {
            if let scalar = scalarToString(value) {
                fields[key] = scalar
            }
        }

        return StructuredLogEntry(
            id: lineIndex,
            timestamp: detectedTime,
            level: detectedLevel,
            service: detectedService,
            message: detectedMsg ?? trimmed,
            fields: fields,
            isJSON: true,
            rawLine: rawLine
        )
    }

    private static func isJSONBoolean(_ value: Any) -> Bool {
        #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS)
        if let num = value as? NSNumber {
            return CFGetTypeID(num) == CFBooleanGetTypeID()
        }
        return false
        #else
        return value is Bool
        #endif
    }

    private static func scalarToString(_ value: Any) -> String? {
        if let str = value as? String {
            return str
        }
        if isJSONBoolean(value), let flag = value as? Bool {
            return flag ? "true" : "false"
        }
        if let num = value as? NSNumber {
            return num.stringValue
        }
        if let intVal = value as? Int {
            return String(intVal)
        }
        if let dblVal = value as? Double {
            return String(dblVal)
        }
        return nil
    }

    private static func mapNumericLevel(_ numeric: Int) -> StructuredLogLevel {
        if numeric <= 10 { return .trace }
        if numeric <= 20 { return .debug }
        if numeric <= 30 { return .info }
        if numeric <= 40 { return .warn }
        if numeric <= 50 { return .error }
        return .fatal
    }

    private static func mapLevelValue(_ value: Any) -> StructuredLogLevel {
        if let str = value as? String {
            return mapLevelString(str)
        }
        if isJSONBoolean(value) {
            return .unknown
        }
        if let num = value as? NSNumber {
            let dbl = num.doubleValue
            guard dbl.isFinite else { return .unknown }
            let clamped = min(max(dbl, 0.0), 100.0)
            return mapNumericLevel(Int(clamped))
        }
        if let intVal = value as? Int {
            return mapNumericLevel(intVal)
        }
        if let dblVal = value as? Double {
            guard dblVal.isFinite else { return .unknown }
            let clamped = min(max(dblVal, 0.0), 100.0)
            return mapNumericLevel(Int(clamped))
        }
        return .unknown
    }

    private static func mapLevelString(_ raw: String) -> StructuredLogLevel {
        let lower = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]:"))).lowercased()
        switch lower {
        case "trace", "trc", "verbose":
            return .trace
        case "debug", "dbg":
            return .debug
        case "info", "inf", "information", "notice":
            return .info
        case "warn", "warning", "wrn":
            return .warn
        case "error", "err", "fail", "failure":
            return .error
        case "fatal", "crit", "critical", "emerg", "emergency", "alert", "panic":
            return .fatal
        default:
            return .unknown
        }
    }

    private static func parseLogfmtLine(_ trimmed: String, rawLine: String, lineIndex: Int) -> StructuredLogEntry? {
        let chars = Array(trimmed)
        let count = chars.count
        var i = 0
        var pairs: [(String, String)] = []

        while i < count {
            while i < count && chars[i].isWhitespace { i += 1 }
            if i >= count { break }

            let keyStart = i
            while i < count && !chars[i].isWhitespace && chars[i] != "=" {
                i += 1
            }
            if i >= count || chars[i] != "=" || i == keyStart {
                return nil
            }
            let key = String(chars[keyStart..<i])
            guard key.unicodeScalars.allSatisfy({ s in
                let v = s.value
                return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95 || v == 45 || v == 46
            }) else {
                return nil
            }
            i += 1 // skip '='

            var val = ""
            if i < count && chars[i] == "\"" {
                i += 1
                while i < count && chars[i] != "\"" {
                    if chars[i] == "\\" && i + 1 < count {
                        i += 1
                    }
                    val.append(chars[i])
                    i += 1
                }
                if i < count && chars[i] == "\"" {
                    i += 1
                }
            } else {
                let valStart = i
                while i < count && !chars[i].isWhitespace {
                    i += 1
                }
                val = String(chars[valStart..<i])
            }
            pairs.append((key, val))
        }

        guard pairs.count >= 2 else { return nil }

        var level: StructuredLogLevel = .unknown
        var timestamp: String? = nil
        var service: String? = nil
        var message: String? = nil
        var fields: [String: String] = [:]

        for (k, v) in pairs {
            switch k.lowercased() {
            case "level", "lvl", "severity":
                let mapped = mapLevelString(v)
                if mapped != .unknown {
                    level = mapped
                } else if let num = Int(v) {
                    level = mapNumericLevel(num)
                } else {
                    fields[k] = v
                }
            case "ts", "time", "timestamp":
                timestamp = v
            case "service", "component", "logger", "app":
                service = v
            case "msg", "message":
                message = v
            default:
                fields[k] = v
            }
        }

        return StructuredLogEntry(
            id: lineIndex,
            timestamp: timestamp,
            level: level,
            service: service,
            message: message ?? trimmed,
            fields: fields,
            isJSON: false,
            rawLine: rawLine
        )
    }

    private static func parsePlainOrSyslogLine(_ trimmed: String, rawLine: String, lineIndex: Int) -> StructuredLogEntry {
        var working = trimmed
        var timestamp: String? = nil
        var service: String? = nil
        var level: StructuredLogLevel = .unknown

        let nsWork = working as NSString
        if let regex = DebugCoreRegex.isoTimestamp,
           let match = regex.firstMatch(in: working, options: [], range: NSRange(location: 0, length: nsWork.length)) {
            timestamp = nsWork.substring(with: match.range(at: 1))
            working = nsWork.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            let nsAfterISO = working as NSString
            if let uRegex = DebugCoreRegex.isoUnit,
               let uMatch = uRegex.firstMatch(in: working, options: [], range: NSRange(location: 0, length: nsAfterISO.length)) {
                let candidateSvc = nsAfterISO.substring(with: uMatch.range(at: 1))
                if !candidateSvc.hasPrefix("[") && mapLevelString(candidateSvc) == .unknown {
                    service = candidateSvc
                    working = nsAfterISO.substring(with: uMatch.range(at: 2)).trimmingCharacters(in: .whitespaces)
                }
            }
        } else if let regex = DebugCoreRegex.syslog,
                  let match = regex.firstMatch(in: working, options: [], range: NSRange(location: 0, length: nsWork.length)) {
            timestamp = nsWork.substring(with: match.range(at: 1))
            service = nsWork.substring(with: match.range(at: 3))
            working = nsWork.substring(with: match.range(at: 4)).trimmingCharacters(in: .whitespaces)
        }

        let nsWorking = working as NSString
        if let regex = DebugCoreRegex.levelPrefix,
           let match = regex.firstMatch(in: working, options: [], range: NSRange(location: 0, length: nsWorking.length)) {
            let tokenRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            if tokenRange.location != NSNotFound {
                level = mapLevelString(nsWorking.substring(with: tokenRange))
            }
            if match.range(at: 3).location != NSNotFound {
                let rest = nsWorking.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    working = rest
                }
            }
        } else {
            let upper = working.uppercased()
            if upper.contains("FATAL") || upper.contains("PANIC") || upper.contains("CRITICAL") {
                level = .fatal
            } else if upper.contains("ERROR") || upper.contains("EXCEPTION") {
                level = .error
            } else if upper.contains("WARN") {
                level = .warn
            } else if upper.contains("DEBUG") {
                level = .debug
            } else if upper.contains("INFO") {
                level = .info
            }
        }

        return StructuredLogEntry(
            id: lineIndex,
            timestamp: timestamp,
            level: level,
            service: service,
            message: working.isEmpty ? trimmed : working,
            fields: [:],
            isJSON: false,
            rawLine: rawLine
        )
    }
}

// MARK: - #24 CP Auto Stress-Tester

public enum CPLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case cpp
    case c
    case python

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cpp: return "C++20"
        case .c: return "C17"
        case .python: return "Python 3"
        }
    }

    public var fileExtension: String {
        switch self {
        case .cpp: return "cpp"
        case .c: return "c"
        case .python: return "py"
        }
    }
}

public struct CPStressTestCaseMismatch: Codable, Equatable, Sendable {
    public let iteration: Int
    public let input: String
    public let expectedOutput: String
    public let actualOutput: String

    public init(
        iteration: Int,
        input: String,
        expectedOutput: String,
        actualOutput: String
    ) {
        self.iteration = iteration
        self.input = input
        self.expectedOutput = expectedOutput
        self.actualOutput = actualOutput
    }
}

public struct CPStressTestReport: Codable, Equatable, Sendable {
    public let passedIterations: Int
    public let requestedIterations: Int
    public let mismatch: CPStressTestCaseMismatch?
    public let compilerError: String?

    public var allPassed: Bool {
        mismatch == nil && compilerError == nil && requestedIterations > 0 && passedIterations >= requestedIterations
    }

    public init(
        passedIterations: Int,
        requestedIterations: Int,
        mismatch: CPStressTestCaseMismatch? = nil,
        compilerError: String? = nil
    ) {
        self.passedIterations = passedIterations
        self.requestedIterations = requestedIterations
        self.mismatch = mismatch
        self.compilerError = compilerError
    }
}

public enum CPStressTestCore {
    public static func buildStressTestCommand(
        language: CPLanguage,
        fastRelativePath: String,
        bruteRelativePath: String,
        generatorRelativePath: String,
        iterations: Int
    ) -> String? {
        guard let safeFast = debugCoreValidatedRelativePath(fastRelativePath),
              let safeBrute = debugCoreValidatedRelativePath(bruteRelativePath),
              let safeGen = debugCoreValidatedRelativePath(generatorRelativePath) else {
            return nil
        }

        let count = max(1, min(iterations, 500))
        let qDotFast = debugCoreShellSingleQuote("./" + safeFast)
        let qDotBrute = debugCoreShellSingleQuote("./" + safeBrute)
        let qDotGen = debugCoreShellSingleQuote("./" + safeGen)

        let compileAndExecStep: String
        let runGen: String
        let runBrute: String
        let runFast: String

        switch language {
        case .cpp:
            compileAndExecStep = """
            if ! g++ -std=c++20 -O2 -o "$T/fast" \(qDotFast) 2>"$T/cerr.txt" || ! g++ -std=c++20 -O2 -o "$T/brute" \(qDotBrute) 2>>"$T/cerr.txt" || ! g++ -std=c++20 -O2 -o "$T/gen" \(qDotGen) 2>>"$T/cerr.txt"; then
              printf '===3012_CP_COMPILE_ERR===\\n'
              cat "$T/cerr.txt"
              printf '\\n===3012_CP_END===\\n'
              exit 1
            fi
            """
            runGen = "run_t \"$T/gen\" \"$i\" < /dev/null > \"$T/in.txt\" 2>\"$T/gerr.txt\""
            runBrute = "run_t \"$T/brute\" < \"$T/in.txt\" > \"$T/exp.txt\" 2>&1"
            runFast = "run_t \"$T/fast\" < \"$T/in.txt\" > \"$T/act.txt\" 2>&1"

        case .c:
            compileAndExecStep = """
            if ! gcc -std=c17 -O2 -o "$T/fast" \(qDotFast) -lm 2>"$T/cerr.txt" || ! gcc -std=c17 -O2 -o "$T/brute" \(qDotBrute) -lm 2>>"$T/cerr.txt" || ! gcc -std=c17 -O2 -o "$T/gen" \(qDotGen) -lm 2>>"$T/cerr.txt"; then
              printf '===3012_CP_COMPILE_ERR===\\n'
              cat "$T/cerr.txt"
              printf '\\n===3012_CP_END===\\n'
              exit 1
            fi
            """
            runGen = "run_t \"$T/gen\" \"$i\" < /dev/null > \"$T/in.txt\" 2>\"$T/gerr.txt\""
            runBrute = "run_t \"$T/brute\" < \"$T/in.txt\" > \"$T/exp.txt\" 2>&1"
            runFast = "run_t \"$T/fast\" < \"$T/in.txt\" > \"$T/act.txt\" 2>&1"

        case .python:
            compileAndExecStep = """
            if ! PYTHONPYCACHEPREFIX="$T/pycache" python3 -m py_compile \(qDotFast) \(qDotBrute) \(qDotGen) 2>"$T/cerr.txt"; then
              printf '===3012_CP_COMPILE_ERR===\\n'
              cat "$T/cerr.txt"
              printf '\\n===3012_CP_END===\\n'
              exit 1
            fi
            """
            runGen = "run_t python3 \(qDotGen) \"$i\" < /dev/null > \"$T/in.txt\" 2>\"$T/gerr.txt\""
            runBrute = "run_t python3 \(qDotBrute) < \"$T/in.txt\" > \"$T/exp.txt\" 2>&1"
            runFast = "run_t python3 \(qDotFast) < \"$T/in.txt\" > \"$T/act.txt\" 2>&1"
        }

        return """
        umask 077
        T=$(mktemp -d /tmp/3012-cp.XXXXXX) || exit 1
        trap 'rm -rf "$T"' EXIT INT TERM
        run_t() { if command -v timeout >/dev/null 2>&1; then timeout 5s "$@"; else "$@"; fi; }
        \(compileAndExecStep)
        i=1
        while [ "$i" -le \(count) ]; do
          if ! \(runGen); then
            printf '===3012_CP_COMPILE_ERR===\\n'
            printf 'Generator failed on iteration %d\\n' "$i"
            cat "$T/gerr.txt" 2>/dev/null || true
            printf '\\n===3012_CP_END===\\n'
            exit 1
          fi
          \(runBrute); brc=$?
          if [ "$brc" -eq 124 ]; then
            printf '\\n[Brute TLE after 5s]\\n' >> "$T/exp.txt"
          elif [ "$brc" -ne 0 ]; then
            printf '\\n[Brute exited with code %d]\\n' "$brc" >> "$T/exp.txt"
          fi
          \(runFast); frc=$?
          if [ "$frc" -eq 124 ]; then
            printf '\\n[Fast TLE after 5s]\\n' >> "$T/act.txt"
          elif [ "$frc" -ne 0 ]; then
            printf '\\n[Fast exited with code %d]\\n' "$frc" >> "$T/act.txt"
          fi
          if [ "$brc" -ne "$frc" ] || ! diff -u -w -B "$T/exp.txt" "$T/act.txt" >/dev/null 2>&1; then
            printf '===3012_CP_MISMATCH_ITER:%d===\\n' "$i"
            printf '===3012_CP_INPUT===\\n'
            head -c 16384 "$T/in.txt"
            printf '\\n===3012_CP_EXPECTED===\\n'
            head -c 16384 "$T/exp.txt"
            printf '\\n===3012_CP_ACTUAL===\\n'
            head -c 16384 "$T/act.txt"
            printf '\\n===3012_CP_END===\\n'
            exit 1
          fi
          i=$((i + 1))
        done
        printf '===3012_CP_PASS:%d===\\n' \(count)
        """
    }

    public static func parseStressTestOutput(
        _ output: String,
        requestedIterations: Int
    ) -> CPStressTestReport {
        let normalized = debugCoreStripANSI(output).replacingOccurrences(of: "\r\n", with: "\n")
        let req = max(0, requestedIterations)
        let lines = normalized.components(separatedBy: "\n")

        for idx in 0..<lines.count {
            let line = lines[idx]

            if line == "===3012_CP_COMPILE_ERR===" {
                var bodyLines: [String] = []
                var cursor = idx + 1
                while cursor < lines.count {
                    if lines[cursor] == "===3012_CP_END===" {
                        break
                    }
                    bodyLines.append(lines[cursor])
                    cursor += 1
                }
                let errText = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return CPStressTestReport(
                    passedIterations: 0,
                    requestedIterations: req,
                    mismatch: nil,
                    compilerError: errText.isEmpty ? "Compilation failed." : errText
                )
            }

            if let iter = parseExactDelimitedIntLine(line, prefix: "===3012_CP_MISMATCH_ITER:", suffix: "===") {
                let clampedIter = max(1, iter)
                var cursor = idx + 1
                while cursor < lines.count && lines[cursor] != "===3012_CP_INPUT===" {
                    cursor += 1
                }
                if cursor < lines.count && lines[cursor] == "===3012_CP_INPUT===" {
                    cursor += 1
                }
                let (inputLines, afterInput) = collectLinesUntil(lines, from: cursor, marker: "===3012_CP_EXPECTED===")
                let (expectedLines, afterExpected) = collectLinesUntil(lines, from: afterInput, marker: "===3012_CP_ACTUAL===")
                let (actualLines, _) = collectLinesUntil(lines, from: afterExpected, marker: "===3012_CP_END===")

                return CPStressTestReport(
                    passedIterations: max(0, clampedIter - 1),
                    requestedIterations: req,
                    mismatch: CPStressTestCaseMismatch(
                        iteration: clampedIter,
                        input: trimSingleTrailingEmptyLine(inputLines).joined(separator: "\n"),
                        expectedOutput: trimSingleTrailingEmptyLine(expectedLines).joined(separator: "\n"),
                        actualOutput: trimSingleTrailingEmptyLine(actualLines).joined(separator: "\n")
                    ),
                    compilerError: nil
                )
            }

            if let passed = parseExactDelimitedIntLine(line, prefix: "===3012_CP_PASS:", suffix: "===") {
                return CPStressTestReport(
                    passedIterations: max(0, passed),
                    requestedIterations: req,
                    mismatch: nil,
                    compilerError: nil
                )
            }
        }

        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        return CPStressTestReport(
            passedIterations: 0,
            requestedIterations: req,
            mismatch: nil,
            compilerError: trimmed.isEmpty ? nil : trimmed
        )
    }

    private static func parseExactDelimitedIntLine(_ line: String, prefix: String, suffix: String) -> Int? {
        guard line.hasPrefix(prefix), line.hasSuffix(suffix), line.count > prefix.count + suffix.count else {
            return nil
        }
        let start = line.index(line.startIndex, offsetBy: prefix.count)
        let end = line.index(line.endIndex, offsetBy: -suffix.count)
        let middle = line[start..<end]
        guard !middle.isEmpty, middle.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else {
            return nil
        }
        return Int(middle)
    }

    private static func collectLinesUntil(
        _ lines: [String],
        from startIndex: Int,
        marker: String
    ) -> (collected: [String], nextIndex: Int) {
        var collected: [String] = []
        var cursor = startIndex
        while cursor < lines.count {
            if lines[cursor] == marker {
                return (collected, cursor + 1)
            }
            collected.append(lines[cursor])
            cursor += 1
        }
        return (collected, cursor)
    }

    private static func trimSingleTrailingEmptyLine(_ lines: [String]) -> [String] {
        if lines.last == "" && lines.count > 1 {
            return Array(lines.dropLast())
        }
        return lines
    }

    public static func starterGeneratorTemplate(for language: CPLanguage) -> String {
        switch language {
        case .cpp:
            return """
            #include <cstdlib>
            #include <iostream>
            #include <random>

            int main(int argc, char* argv[]) {
                unsigned int seed = (argc > 1) ? static_cast<unsigned int>(std::strtoul(argv[1], nullptr, 10)) : 1u;
                std::mt19937 rng(seed);
                std::uniform_int_distribution<int> nDist(1, 20);
                std::uniform_int_distribution<int> valDist(-50, 50);

                int n = nDist(rng);
                std::cout << n << "\\n";
                for (int i = 0; i < n; ++i) {
                    if (i > 0) std::cout << ' ';
                    std::cout << valDist(rng);
                }
                std::cout << "\\n";
                return 0;
            }
            """
        case .c:
            return """
            #include <stdio.h>
            #include <stdlib.h>

            int main(int argc, char* argv[]) {
                unsigned int seed = (argc > 1) ? (unsigned int)strtoul(argv[1], NULL, 10) : 1u;
                srand(seed);
                int n = (rand() % 20) + 1;
                printf("%d\\n", n);
                for (int i = 0; i < n; ++i) {
                    if (i > 0) putchar(' ');
                    int v = (rand() % 101) - 50;
                    printf("%d", v);
                }
                putchar('\\n');
                return 0;
            }
            """
        case .python:
            return """
            import random
            import sys

            seed = int(sys.argv[1]) if len(sys.argv) > 1 else 1
            rng = random.Random(seed)
            n = rng.randint(1, 20)
            arr = [rng.randint(-50, 50) for _ in range(n)]
            print(n)
            print(" ".join(map(str, arr)))
            """
        }
    }

    public static func starterBruteForceTemplate(for language: CPLanguage) -> String {
        switch language {
        case .cpp:
            return """
            #include <algorithm>
            #include <iostream>
            #include <limits>
            #include <vector>

            // O(N^2) reference brute-force solution (e.g., Maximum Subarray Sum)
            int main() {
                int n = 0;
                if (!(std::cin >> n) || n <= 0) return 0;
                std::vector<long long> a(n);
                for (int i = 0; i < n; ++i) std::cin >> a[i];

                long long best = std::numeric_limits<long long>::min();
                for (int l = 0; l < n; ++l) {
                    long long sum = 0;
                    for (int r = l; r < n; ++r) {
                        sum += a[r];
                        best = std::max(best, sum);
                    }
                }
                std::cout << best << "\\n";
                return 0;
            }
            """
        case .c:
            return """
            #include <limits.h>
            #include <stdio.h>
            #include <stdlib.h>

            // O(N^2) reference brute-force solution (e.g., Maximum Subarray Sum)
            int main(void) {
                int n = 0;
                if (scanf("%d", &n) != 1 || n <= 0) return 0;
                long long* a = (long long*)malloc((size_t)n * sizeof(long long));
                if (!a) return 1;
                for (int i = 0; i < n; ++i) {
                    if (scanf("%lld", &a[i]) != 1) { free(a); return 1; }
                }
                long long best = LLONG_MIN;
                for (int l = 0; l < n; ++l) {
                    long long sum = 0;
                    for (int r = l; r < n; ++r) {
                        sum += a[r];
                        if (sum > best) best = sum;
                    }
                }
                printf("%lld\\n", best);
                free(a);
                return 0;
            }
            """
        case .python:
            return """
            import sys

            # O(N^2) reference brute-force solution (e.g., Maximum Subarray Sum)
            data = list(map(int, sys.stdin.read().split()))
            if data:
                n = data[0]
                arr = data[1 : 1 + n]
                best = None
                for l in range(len(arr)):
                    total = 0
                    for r in range(l, len(arr)):
                        total += arr[r]
                        if best is None or total > best:
                            best = total
                if best is not None:
                    print(best)
            """
        }
    }
}
