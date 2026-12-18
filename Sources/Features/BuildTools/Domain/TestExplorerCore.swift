import Foundation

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
