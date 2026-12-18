import Foundation

extension CoreRegressionTests {
    static func testDebugAndTestingCore() {
        // 1. DAPProtocolCore: framing, chunked/multi extraction, oversized rejection, JSON parsing, breakpoints & commands
        guard let req1 = DAPProtocolCore.encodeRequest(seq: 1, command: "initialize", arguments: ["adapterID": "python"]),
              let req2 = DAPProtocolCore.encodeRequest(seq: 2, command: "threads", arguments: nil) else {
            fatalError("Expected DAP requests to encode")
        }
        precondition(DAPProtocolCore.encodeRequest(seq: 3, command: "bad\ncmd", arguments: nil) == nil)

        // Single frame decode
        var singleBuf = req1
        let singleExtracted = DAPProtocolCore.extractFrames(from: &singleBuf)
        precondition(singleExtracted.count == 1 && singleBuf.isEmpty)
        let req1Str = String(data: singleExtracted[0], encoding: .utf8) ?? ""
        precondition(req1Str.contains("\"command\":\"initialize\"") && req1Str.contains("\"seq\":1"))

        // Chunked + multi-frame + case-insensitive LF header decode
        var streamBuf = Data()
        var combined = req1
        combined.append(req2)
        let splitIdx = req1.count / 2
        streamBuf.append(combined.prefix(splitIdx))
        precondition(DAPProtocolCore.extractFrames(from: &streamBuf).isEmpty)
        streamBuf.append(combined.dropFirst(splitIdx))
        let multiExtracted = DAPProtocolCore.extractFrames(from: &streamBuf)
        precondition(multiExtracted.count == 2 && streamBuf.isEmpty)

        let lfPayload = Data("{\"type\":\"event\",\"event\":\"stopped\"}".utf8)
        var lfBuf = Data("content-length: \(lfPayload.count)\n\n".utf8)
        lfBuf.append(lfPayload)
        let lfFrames = DAPProtocolCore.extractFrames(from: &lfBuf)
        precondition(lfFrames.count == 1 && lfFrames[0] == lfPayload && lfBuf.isEmpty)

        // Oversized & negative Content-Length rejected cleanly without infinite loop
        var badBuf = Data("Content-Length: \(DAPProtocolCore.maxFrameBytes + 1)\r\n\r\n".utf8)
        badBuf.append(Data("Content-Length: -5\r\n\r\n".utf8))
        badBuf.append(req2)
        let recoveredFrames = DAPProtocolCore.extractFrames(from: &badBuf)
        precondition(recoveredFrames.count == 1 && badBuf.isEmpty)

        // Stack trace & variables JSON parsing
        let stackJSON = """
        {
          "type": "response",
          "command": "stackTrace",
          "body": {
            "stackFrames": [
              { "id": 10, "name": "solve", "source": { "path": "src/main.py" }, "line": 42, "column": 5 },
              { "id": 11, "name": "main", "source": { "name": "src/main.py" }, "line": 10, "column": 1 }
            ]
          }
        }
        """
        let stackFrames = DAPProtocolCore.parseStackTraceResponse(Data(stackJSON.utf8))
        precondition(stackFrames.count == 2)
        precondition(stackFrames[0].id == 10 && stackFrames[0].name == "solve" && stackFrames[0].sourcePath == "src/main.py" && stackFrames[0].line == 42)
        precondition(stackFrames[1].id == 11 && stackFrames[1].line == 10)

        let varsJSON = """
        {
          "type": "response",
          "command": "variables",
          "body": {
            "variables": [
              { "name": "total", "value": "128", "type": "int", "variablesReference": 0 },
              { "name": "items", "value": "[1, 2, 3]", "type": "list", "variablesReference": 7 }
            ]
          }
        }
        """
        let dapVars = DAPProtocolCore.parseVariablesResponse(Data(varsJSON.utf8))
        precondition(dapVars.count == 2)
        precondition(dapVars[0].name == "total" && dapVars[0].value == "128" && dapVars[0].typeName == "int")
        precondition(dapVars[1].name == "items" && dapVars[1].variablesReference == 7)

        // Breakpoint normalization + SecretGuard / traversal / unsafe condition rejection
        let normalizedBPs = DAPProtocolCore.normalizeBreakpoints([
            DAPBreakpoint(relativePath: "src/b.py", line: 0, condition: "  x > 0  "),
            DAPBreakpoint(relativePath: "././src/a.py", line: 12),
            DAPBreakpoint(relativePath: "src/a.py", line: 12, condition: "i == 3"),
            DAPBreakpoint(relativePath: "src/./nested.py", line: 4),
            DAPBreakpoint(relativePath: "../escape.py", line: 5),
            DAPBreakpoint(relativePath: ".env", line: 1),
            DAPBreakpoint(relativePath: ".ssh/id_ed25519", line: 2),
            DAPBreakpoint(relativePath: "src/c.py", line: 8, condition: "shell id"),
            DAPBreakpoint(relativePath: "src/d.py", line: 9, condition: "__import__('os').system('id')")
        ])
        precondition(normalizedBPs.count == 2)
        precondition(normalizedBPs[0].relativePath == "src/a.py" && normalizedBPs[0].line == 12 && normalizedBPs[0].condition == "i == 3")
        precondition(normalizedBPs[1].relativePath == "src/b.py" && normalizedBPs[1].line == 1 && normalizedBPs[1].condition == "x > 0")

        // Remote debug commands & injection rejection
        let pyDbgCmd = DAPProtocolCore.buildRemoteDebugInspectCommand(language: "python", relativeFilePath: "src/app.py", breakpoints: normalizedBPs)
        precondition(pyDbgCmd != nil)
        precondition(pyDbgCmd?.contains("python3 -c") == true && pyDbgCmd?.contains("'./src/app.py'") == true)
        precondition(pyDbgCmd?.contains("timeout 30s") == true && pyDbgCmd?.contains("< /dev/null") == true)
        precondition(pyDbgCmd?.contains("ast.parse") == true)

        let cppDbgCmd = DAPProtocolCore.buildRemoteDebugInspectCommand(language: "cpp", relativeFilePath: "main.cpp", breakpoints: [DAPBreakpoint(relativePath: "main.cpp", line: 15, condition: "n == 5")])
        precondition(cppDbgCmd != nil)
        precondition(cppDbgCmd?.contains("umask 077") == true && cppDbgCmd?.contains("|| exit 1") == true)
        precondition(cppDbgCmd?.contains("EXIT INT TERM") == true)
        precondition(cppDbgCmd?.contains("g++ -std=c++20 -g -O0 -o \"$T/prog\" './main.cpp'") == true)
        precondition(cppDbgCmd?.contains(" -- ") == false)
        precondition(cppDbgCmd?.contains("gdb -batch") == true && cppDbgCmd?.contains("'break main.cpp:15 if n == 5'") == true)
        precondition(cppDbgCmd?.contains("timeout 30s") == true && cppDbgCmd?.contains("< /dev/null") == true)

        let cDbgCmd = DAPProtocolCore.buildRemoteDebugInspectCommand(language: "c", relativeFilePath: "main.c", breakpoints: [])
        precondition(cDbgCmd != nil && cDbgCmd?.contains("gcc -std=c17 -g -O0 -o \"$T/prog\" './main.c' -lm") == true)

        let nodeDbgCmd = DAPProtocolCore.buildRemoteDebugInspectCommand(language: "node", relativeFilePath: "index.js", breakpoints: [DAPBreakpoint(relativePath: "index.js", line: 7)])
        precondition(nodeDbgCmd != nil)
        precondition(nodeDbgCmd?.contains("node -e") == true && nodeDbgCmd?.contains(" -- './index.js'") == true)
        precondition(nodeDbgCmd?.contains("timeout 30s") == true && nodeDbgCmd?.contains("< /dev/null") == true)

        // Reject sensitive paths, traversal, GDB linespec/flag injection, and condition injection
        precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "python", relativeFilePath: ".env", breakpoints: []) == nil)
        precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "python", relativeFilePath: "../secret.py", breakpoints: []) == nil)
        precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "cpp", relativeFilePath: "-evil.cpp", breakpoints: []) == nil)
        precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "cpp", relativeFilePath: "dir/my file.cpp", breakpoints: []) == nil)
        precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "cpp", relativeFilePath: "main:12.cpp", breakpoints: []) == nil)
        precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "cpp", relativeFilePath: "main;id.cpp", breakpoints: []) == nil)
        precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "cpp", relativeFilePath: "main.cpp", breakpoints: [DAPBreakpoint(relativePath: "bad:1.cpp", line: 5)]) == nil)
        let badConditions = [
            "x == 1\nshell id",
            "x\0y",
            "x == 1\u{2028}shell id",
            "x == 1\u{2029}id",
            "x == 1\u{0085}id",
            "x == 1; id",
            "`id`",
            "$(id)",
            "shell id",
            "system(\"id\")",
            "eval(\"1\")",
            "__import__(\"os\")",
            "process.exit(1)",
            "require(\"child_process\")",
            "Function(\"return 1\")()",
            String(repeating: "a", count: 257)
        ]
        for badCond in badConditions {
            precondition(!DAPProtocolCore.isSafeBreakpointCondition(badCond))
            precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "cpp", relativeFilePath: "main.cpp", breakpoints: [DAPBreakpoint(relativePath: "main.cpp", line: 5, condition: badCond)]) == nil)
            precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "python", relativeFilePath: "app.py", breakpoints: [DAPBreakpoint(relativePath: "app.py", line: 5, condition: badCond)]) == nil)
        }
        precondition(DAPProtocolCore.buildRemoteDebugInspectCommand(language: "ruby", relativeFilePath: "main.rb", breakpoints: []) == nil)

        // GDB & structured debug output parser
        let gdbSample = """
        Breakpoint 1, compute (n=5) at src/calc.cpp:24
        #0  compute (n=5) at src/calc.cpp:24
        #1  0x00005555555551a9 in main () at src/main.cpp:10
        acc = 42
        label = "ok"
        """
        let parsedGDB = DAPProtocolCore.parseDebugInspectOutput(gdbSample)
        precondition(parsedGDB.frames.count == 2)
        precondition(parsedGDB.frames[0].name == "compute" && parsedGDB.frames[0].sourcePath == "src/calc.cpp" && parsedGDB.frames[0].line == 24)
        precondition(parsedGDB.frames[1].name == "main" && parsedGDB.frames[1].sourcePath == "src/main.cpp" && parsedGDB.frames[1].line == 10)
        precondition(parsedGDB.variables.count == 2 && parsedGDB.variables[0].name == "acc" && parsedGDB.variables[0].value == "42")

        let structuredDbg = """
        ===3012_DAP_FRAME===0\tworker\tapp.py\t18\t1
        ===3012_DAP_VAR===count\tint\t99
        """
        let parsedStructDbg = DAPProtocolCore.parseDebugInspectOutput(structuredDbg)
        precondition(parsedStructDbg.frames.count == 1 && parsedStructDbg.frames[0].name == "worker" && parsedStructDbg.frames[0].line == 18)
        precondition(parsedStructDbg.variables.count == 1 && parsedStructDbg.variables[0].typeName == "int" && parsedStructDbg.variables[0].value == "99")

        // 2. TestExplorerCore: framework detection, 6 parsers, single rerun quoting & LCOV coverage
        precondition(TestExplorerCore.detectFramework(workspaceFileNames: ["vitest.config.ts", "package.json"]) == .vitest)
        precondition(TestExplorerCore.detectFramework(workspaceFileNames: ["jest.config.js", "package.json"]) == .jest)
        precondition(TestExplorerCore.detectFramework(workspaceFileNames: ["Cargo.toml", "src/lib.rs"]) == .cargoTest)
        precondition(TestExplorerCore.detectFramework(workspaceFileNames: ["go.mod", "math_test.go"]) == .goTest)
        precondition(TestExplorerCore.detectFramework(workspaceFileNames: ["Package.swift", "Sources/App.swift"]) == .swiftTest)
        precondition(TestExplorerCore.detectFramework(workspaceFileNames: ["pyproject.toml", "tests/test_api.py"]) == .pytest)

        precondition(TestExplorerCore.buildRunAllCommand(framework: .pytest, withCoverage: true).contains("lcov"))
        precondition(!TestExplorerCore.buildRunAllCommand(framework: .pytest, withCoverage: false).contains("--cov"))

        // Single-test rerun quoting, flag injection, sensitive path & traversal rejection across all 6 frameworks
        let rerunPy = TestExplorerCore.buildRerunSingleTestCommand(framework: .pytest, suite: "tests/test_auth.py", testName: "test_token")
        precondition(rerunPy == "python3 -m pytest -v -- 'tests/test_auth.py::test_token'")
        let rerunPyK = TestExplorerCore.buildRerunSingleTestCommand(framework: .pytest, suite: "", testName: "test_token")
        precondition(rerunPyK == "python3 -m pytest -v -k='test_token'")
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .pytest, suite: "", testName: "a or b") == nil)
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .pytest, suite: "", testName: "not") == nil)
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .pytest, suite: "", testName: "and") == nil)
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .pytest, suite: "", testName: "test_x(1)") == nil)

        let rerunJest = TestExplorerCore.buildRerunSingleTestCommand(framework: .jest, suite: "src/auth.test.ts", testName: "signs JWT")
        precondition(rerunJest?.contains("--runTestsByPath './src/auth.test.ts' --testNamePattern=") == true)
        let rerunVitest = TestExplorerCore.buildRerunSingleTestCommand(framework: .vitest, suite: "tests/calc.test.ts", testName: "adds numbers")
        precondition(rerunVitest?.contains("'./tests/calc.test.ts' -t=") == true)
        let rerunSwift = TestExplorerCore.buildRerunSingleTestCommand(framework: .swiftTest, suite: "AuthTests", testName: "testLogin")
        precondition(rerunSwift?.contains("--filter='AuthTests/testLogin'") == true)
        let rerunGo = TestExplorerCore.buildRerunSingleTestCommand(framework: .goTest, suite: "pkg", testName: "TestAdd")
        precondition(rerunGo == "go test -v -run='^TestAdd$' ./...")
        let rerunCargo = TestExplorerCore.buildRerunSingleTestCommand(framework: .cargoTest, suite: "auth", testName: "test_a'b")
        precondition(rerunCargo == "cargo test -- --exact -- 'auth::test_a'\\''b'")

        for fw in TestFrameworkKind.allCases {
            precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: fw, suite: "-flag", testName: "test_ok") == nil)
            precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: fw, suite: "suite", testName: "--exec") == nil)
            precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: fw, suite: ".env", testName: "test_ok") == nil)
            precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: fw, suite: "../evil.ts", testName: "test_ok") == nil)
            precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: fw, suite: "/etc/passwd", testName: "test_ok") == nil)
            precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: fw, suite: "sub\\file.ts", testName: "test_ok") == nil)
        }
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .jest, suite: "a.test.ts", testName: "bad\nrm -rf /") == nil)
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .jest, suite: "secrets/.env.js", testName: "t") == nil)
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .jest, suite: "src/env_config.test.js", testName: "t") != nil)
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .jest, suite: "dir/./a.test.ts", testName: "t") == nil)
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .vitest, suite: "dir/./a.test.ts", testName: "t") == nil)
        precondition(TestExplorerCore.buildRerunSingleTestCommand(framework: .goTest, suite: "pkg", testName: "Test\0Bad") == nil)

        // Parse pytest
        let pytestOut = """
        tests/test_math.py::test_add PASSED [ 33%]
        tests/test_math.py::test_div FAILED [ 66%]
        tests/test_math.py::test_slow SKIPPED (no gpu) [100%]
        FAILED tests/test_math.py::test_div - ZeroDivisionError: division by zero
        """
        let pySummary = TestExplorerCore.parseTestOutput(pytestOut, framework: .pytest)
        precondition(pySummary.passedCount == 1 && pySummary.failedCount == 1 && pySummary.skippedCount == 1)
        precondition(pySummary.cases[1].failureMessage?.contains("ZeroDivisionError") == true)

        // Parse jest
        let jestOut = """
        FAIL src/auth.test.ts
          ✓ signs valid JWT (6 ms)
          ✕ rejects expired JWT (11 ms)
            Expected: 401
            Received: 200
          ○ skips legacy flow
        """
        let jestSummary = TestExplorerCore.parseTestOutput(jestOut, framework: .jest)
        precondition(jestSummary.passedCount == 1 && jestSummary.failedCount == 1 && jestSummary.skippedCount == 1)
        precondition(jestSummary.cases[0].durationMs == 6 && jestSummary.cases[1].suite == "src/auth.test.ts")
        precondition(jestSummary.cases[1].failureMessage?.contains("Expected: 401") == true)

        // Parse vitest
        let vitestOut = """
         ✓ tests/calc.test.ts (2)
         ✓ tests/calc.test.ts > Calc > adds two numbers 4ms
         × tests/calc.test.ts > Calc > divides by zero 9ms
           AssertionError: expected Infinity to be 0
        """
        let vitestSummary = TestExplorerCore.parseTestOutput(vitestOut, framework: .vitest)
        precondition(vitestSummary.passedCount == 1 && vitestSummary.failedCount == 1 && vitestSummary.skippedCount == 0)
        precondition(vitestSummary.cases[0].name == "adds two numbers" && vitestSummary.cases[0].durationMs == 4)
        precondition(vitestSummary.cases[1].failureMessage?.contains("AssertionError") == true)

        // Parse swift test
        let swiftOut = """
        /repo/Tests/AuthTests.swift:42: error: -[AppTests.AuthTests testInvalid] : XCTAssertEqual failed: ("200") is not equal to ("401")
        Test Case '-[AppTests.AuthTests testValid]' passed (0.004 seconds).
        Test Case '-[AppTests.AuthTests testInvalid]' failed (0.015 seconds).
        Test Case '-[AppTests.AuthTests testPending]' skipped (0.001 seconds).
        """
        let swiftSummary = TestExplorerCore.parseTestOutput(swiftOut, framework: .swiftTest)
        precondition(swiftSummary.passedCount == 1 && swiftSummary.failedCount == 1 && swiftSummary.skippedCount == 1)
        precondition(swiftSummary.cases[1].name == "testInvalid" && swiftSummary.cases[1].lineNumber == 42)
        precondition(swiftSummary.cases[1].failureMessage?.contains("XCTAssertEqual") == true)

        // Parse go test
        let goOut = """
        === RUN   TestAdd
        --- PASS: TestAdd (0.00s)
        === RUN   TestDivide
            math_test.go:28: expected 2, got 3
        --- FAIL: TestDivide (0.02s)
        === RUN   TestSkipped
        --- SKIP: TestSkipped (0.00s)
        """
        let goSummary = TestExplorerCore.parseTestOutput(goOut, framework: .goTest)
        precondition(goSummary.passedCount == 1 && goSummary.failedCount == 1 && goSummary.skippedCount == 1)
        precondition(goSummary.cases[1].filePath == "math_test.go" && goSummary.cases[1].lineNumber == 28)
        precondition(goSummary.cases[1].failureMessage?.contains("expected 2, got 3") == true)

        // Parse cargo test
        let cargoOut = """
        test math::tests::test_sum ... ok
        test math::tests::test_overflow ... FAILED
        test math::tests::test_bench ... ignored

        failures:

        ---- math::tests::test_overflow stdout ----
        thread 'math::tests::test_overflow' panicked at src/math.rs:19:9:
        assertion `left == right` failed
        failures:
        """
        let cargoSummary = TestExplorerCore.parseTestOutput(cargoOut, framework: .cargoTest)
        precondition(cargoSummary.passedCount == 1 && cargoSummary.failedCount == 1 && cargoSummary.skippedCount == 1)
        precondition(cargoSummary.cases[1].suite == "math::tests" && cargoSummary.cases[1].name == "test_overflow")
        precondition(cargoSummary.cases[1].filePath == "src/math.rs" && cargoSummary.cases[1].lineNumber == 19)

        // Parse LCOV coverage
        let lcovSample = """
        TN:
        SF:src/math.py
        DA:1,5
        DA:2,5
        DA:3,0
        DA:4,0
        LF:4
        LH:2
        end_of_record
        SF:././src/utils.py
        DA:10,3
        DA:11,1
        LF:2
        LH:2
        end_of_record
        """
        let coverage = TestExplorerCore.parseLCOVCoverage(lcovSample)
        precondition(coverage.count == 2)
        precondition(coverage[0].filePath == "src/math.py" && coverage[0].linesFound == 4 && coverage[0].linesHit == 2)
        precondition(coverage[0].uncoveredLines == [3, 4] && abs(coverage[0].percentage - 50.0) < 0.001)
        precondition(coverage[1].filePath == "src/utils.py" && coverage[1].uncoveredLines.isEmpty && abs(coverage[1].percentage - 100.0) < 0.001)

        // 3. StructuredLogParserCore: JSON (Pino + string), logfmt, syslog, filtering & target validation
        precondition(
            StructuredLogLevel.trace < .debug
                && StructuredLogLevel.debug < .info
                && StructuredLogLevel.info < .warn
                && StructuredLogLevel.warn < .error
                && StructuredLogLevel.error < .fatal
        )

        let pinoLine = #"{"level":50,"time":1700000000,"service":"api","msg":"DB connection failed","status":503,"retry":true}"#
        let pinoEntry = StructuredLogParserCore.parseLine(pinoLine, lineIndex: 0)
        precondition(pinoEntry.isJSON && pinoEntry.level == .error && pinoEntry.service == "api")
        precondition(pinoEntry.message == "DB connection failed")
        precondition(pinoEntry.fields["status"] == "503" && pinoEntry.fields["retry"] == "true")

        let pinoFatal = StructuredLogParserCore.parseLine(#"{"level":60,"msg":"OOM crash"}"#, lineIndex: 1)
        precondition(pinoFatal.level == .fatal && pinoFatal.isJSON)

        let logfmtLine = #"ts=2026-05-01T12:00:00Z level=warn service=queue msg="retrying job" attempt=3"#
        let logfmtEntry = StructuredLogParserCore.parseLine(logfmtLine, lineIndex: 2)
        precondition(!logfmtEntry.isJSON && logfmtEntry.level == .warn && logfmtEntry.service == "queue")
        precondition(logfmtEntry.message == "retrying job" && logfmtEntry.fields["attempt"] == "3")

        let syslogLine = "May 10 12:00:01 vps01 nginx[421]: [ERROR] upstream timed out"
        let syslogEntry = StructuredLogParserCore.parseLine(syslogLine, lineIndex: 3)
        precondition(!syslogEntry.isJSON && syslogEntry.level == .error && syslogEntry.service == "nginx")
        precondition(syslogEntry.timestamp == "May 10 12:00:01" && syslogEntry.message == "upstream timed out")

        let allEntries = [pinoEntry, pinoFatal, logfmtEntry, syslogEntry]
        let onlyErrJSON = StructuredLogParserCore.filter(allEntries, minLevel: .error, searchQuery: "503", onlyJSON: true)
        precondition(onlyErrJSON.count == 1 && onlyErrJSON[0].id == 0)
        let warnOrAbove = StructuredLogParserCore.filter(allEntries, minLevel: .warn, searchQuery: "", onlyJSON: false)
        precondition(warnOrAbove.count == 4)

        let boundedParsed = StructuredLogParserCore.parseLines((1...20).map { "line \($0)" }.joined(separator: "\n"), maxEntries: 5)
        precondition(boundedParsed.count == 5 && boundedParsed.last?.message == "line 20")

        // Service/container validation & command security (remote symlink guard + byte cap)
        precondition(StructuredLogParserCore.isValidServiceOrContainerName("api-server_1.0:latest"))
        precondition(StructuredLogParserCore.isValidServiceOrContainerName("nginx@2.service"))
        precondition(!StructuredLogParserCore.isValidServiceOrContainerName("-flag"))
        precondition(!StructuredLogParserCore.isValidServiceOrContainerName("web; rm -rf /"))
        precondition(!StructuredLogParserCore.isValidServiceOrContainerName("../escape"))
        precondition(!StructuredLogParserCore.isValidServiceOrContainerName("bad\nname"))

        let dockerCmd = StructuredLogParserCore.buildRemoteLogTailCommand(source: .docker, targetName: "api-web", lines: 5000)
        precondition(dockerCmd != nil && dockerCmd?.contains("--tail 1000") == true && dockerCmd?.contains("'api-web'") == true && dockerCmd?.contains("tail -c 524288") == true)
        let journalCmd = StructuredLogParserCore.buildRemoteLogTailCommand(source: .journalctl, targetName: "nginx.service", lines: 100)
        precondition(journalCmd != nil && journalCmd?.contains("tail -c 524288") == true)
        let pm2Cmd = StructuredLogParserCore.buildRemoteLogTailCommand(source: .pm2, targetName: "worker", lines: 100)
        precondition(pm2Cmd != nil && pm2Cmd?.contains("tail -c 524288") == true)
        let fileLogCmd = StructuredLogParserCore.buildRemoteLogTailCommand(source: .workspaceFile, targetName: "logs/server.log", lines: 2)
        precondition(fileLogCmd != nil)
        precondition(fileLogCmd?.contains("tail -n 10") == true && fileLogCmd?.contains("'logs/server.log'") == true)
        precondition(fileLogCmd?.contains("[ ! -L \"$P\" ]") == true && fileLogCmd?.contains("pwd -P") == true && fileLogCmd?.contains("tail -c 524288") == true)
        precondition(StructuredLogParserCore.buildRemoteLogTailCommand(source: .workspaceFile, targetName: ".env", lines: 50) == nil)
        precondition(StructuredLogParserCore.buildRemoteLogTailCommand(source: .workspaceFile, targetName: "../etc/passwd", lines: 50) == nil)
        precondition(StructuredLogParserCore.buildRemoteLogTailCommand(source: .workspaceFile, targetName: "logs/./app.log", lines: 50) == nil)
        precondition(StructuredLogParserCore.buildRemoteLogTailCommand(source: .docker, targetName: "web; id", lines: 50) == nil)

        // 4. CPStressTestCore: command builder, compiler flags, timeout/trap, SecretGuard, line-anchored markers
        let cpCmd = CPStressTestCore.buildStressTestCommand(
            language: .cpp,
            fastRelativePath: "main.cpp",
            bruteRelativePath: "brute.cpp",
            generatorRelativePath: "gen.cpp",
            iterations: 9999
        )
        precondition(cpCmd != nil)
        precondition(cpCmd?.contains("umask 077") == true && cpCmd?.contains("|| exit 1") == true)
        precondition(cpCmd?.contains("mktemp -d") == true && cpCmd?.contains("trap 'rm -rf \"$T\"' EXIT INT TERM") == true)
        precondition(cpCmd?.contains("timeout 5s") == true && cpCmd?.contains("< /dev/null") == true)
        precondition(cpCmd?.contains("g++ -std=c++20 -O2 -o \"$T/fast\" './main.cpp'") == true)
        precondition(cpCmd?.contains("g++ -std=c++20 -O2 --") == false)
        precondition(cpCmd?.contains("diff -u -w -B") == true && cpCmd?.contains("-le 500") == true)

        let cpCCmd = CPStressTestCore.buildStressTestCommand(
            language: .c,
            fastRelativePath: "main.c",
            bruteRelativePath: "brute.c",
            generatorRelativePath: "gen.c",
            iterations: 20
        )
        precondition(cpCCmd != nil && cpCCmd?.contains("gcc -std=c17 -O2 -o \"$T/fast\" './main.c' -lm") == true)
        precondition(cpCCmd?.contains("gcc -std=c17 -O2 --") == false)

        let cpPyCmd = CPStressTestCore.buildStressTestCommand(
            language: .python,
            fastRelativePath: "main.py",
            bruteRelativePath: "brute.py",
            generatorRelativePath: "gen.py",
            iterations: 20
        )
        precondition(cpPyCmd != nil)
        precondition(cpPyCmd?.contains("PYTHONPYCACHEPREFIX=\"$T/pycache\" python3 -m py_compile './main.py' './brute.py' './gen.py'") == true)
        precondition(cpPyCmd?.contains("python3 --") == false && cpPyCmd?.contains("py_compile --") == false)

        precondition(CPStressTestCore.buildStressTestCommand(language: .cpp, fastRelativePath: "../outside.cpp", bruteRelativePath: "brute.cpp", generatorRelativePath: "gen.cpp", iterations: 10) == nil)
        precondition(CPStressTestCore.buildStressTestCommand(language: .python, fastRelativePath: ".env", bruteRelativePath: "brute.py", generatorRelativePath: "gen.py", iterations: 10) == nil)

        let passReport = CPStressTestCore.parseStressTestOutput("===3012_CP_PASS:100===\n", requestedIterations: 100)
        precondition(passReport.allPassed && passReport.passedIterations == 100 && passReport.mismatch == nil && passReport.compilerError == nil)

        // Line-anchored sequential slicing & marker collision resistance
        let collisionMismatchOut = """
        ===3012_CP_MISMATCH_ITER:7===
        ===3012_CP_INPUT===
        4
        -2 5 -1 3
        ===3012_CP_EXPECTED===
        7
        ===3012_CP_ACTUAL===
        debug text ===3012_CP_COMPILE_ERR=== inline
        5
        ===3012_CP_END===
        ===3012_CP_PASS:999===
        """
        let mismatchReport = CPStressTestCore.parseStressTestOutput(collisionMismatchOut, requestedIterations: 50)
        precondition(!mismatchReport.allPassed && mismatchReport.passedIterations == 6 && mismatchReport.compilerError == nil)
        precondition(mismatchReport.mismatch?.iteration == 7)
        precondition(mismatchReport.mismatch?.input == "4\n-2 5 -1 3")
        precondition(mismatchReport.mismatch?.expectedOutput == "7")
        precondition(mismatchReport.mismatch?.actualOutput == "debug text ===3012_CP_COMPILE_ERR=== inline\n5")

        let compileErrOut = """
        ===3012_CP_COMPILE_ERR===
        main.cpp:4:12: error: expected ';' before '}' token
        ===3012_CP_END===
        """
        let compileReport = CPStressTestCore.parseStressTestOutput(compileErrOut, requestedIterations: 50)
        precondition(!compileReport.allPassed && compileReport.mismatch == nil)
        precondition(compileReport.compilerError?.contains("expected ';'") == true)

        for lang in CPLanguage.allCases {
            precondition(!CPStressTestCore.starterGeneratorTemplate(for: lang).isEmpty)
            precondition(!CPStressTestCore.starterBruteForceTemplate(for: lang).isEmpty)
        }
    }
}
