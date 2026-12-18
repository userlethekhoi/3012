import Foundation

extension CoreRegressionTests {
    static func testV912Pass7HardeningRegressions() throws {
        // 1. OnDeviceAgentToolParser.extract: CRLF single-character handling (zero trap/corruption)
        let crlfOnlyStatus = OnDeviceAgentToolParser.extract(from: "<agent_tool name=\"git_status\">\r\n</agent_tool>")
        precondition(crlfOnlyStatus.invocations.count == 1)
        precondition(crlfOnlyStatus.invocations[0].tool == .gitStatus)
        precondition(crlfOnlyStatus.invocations[0].rawBody == "")

        let lfCrlfStatus = OnDeviceAgentToolParser.extract(from: "<agent_tool name=\"git_status\">\n\r\n</agent_tool>")
        precondition(lfCrlfStatus.invocations.count == 1)
        precondition(lfCrlfStatus.invocations[0].tool == .gitStatus)
        precondition(lfCrlfStatus.invocations[0].rawBody == "")

        let crlfWrite = OnDeviceAgentToolParser.extract(
            from: "<agent_tool name=\"write_file\" path=\"a.py\">\r\nprint(1)\r\n</agent_tool>"
        )
        precondition(crlfWrite.invocations.count == 1)
        precondition(crlfWrite.invocations[0].tool == .writeFile)
        precondition(crlfWrite.invocations[0].arguments["path"] == "a.py")
        precondition(crlfWrite.invocations[0].arguments["content"] == "print(1)")
        precondition(crlfWrite.invocations[0].rawBody == "print(1)")

        // 2. VPSOpsParser.parseSnapshot: extreme disk used/total ratio clamped to 100 without Int(Double) trap
        let hugeDiskRaw = """
        ===3012_OPS_DF===
        Filesystem     1024-blocks      Used Available Capacity Mounted on
        /dev/sda1 1 18446744073709551615 0 - /
        ===3012_OPS_END===
        """
        let hugeDiskSnap = VPSOpsParser.parseSnapshot(hugeDiskRaw)
        precondition(hugeDiskSnap.disks.count == 1)
        precondition(hugeDiskSnap.disks[0].filesystem == "/dev/sda1")
        precondition(hugeDiskSnap.disks[0].mountPoint == "/")
        precondition(hugeDiskSnap.disks[0].usedPercent == 100)

        // 3. GitGraphCore.buildFallbackFromLocalSnapshots: extreme timestamps never trap
        let extremeSnapshots: [(id: String, timestamp: Date, label: String)] = [
            (id: "snap-future", timestamp: Date(timeIntervalSince1970: 1e20), label: "Far future"),
            (id: "snap-past", timestamp: Date(timeIntervalSince1970: -1e20), label: "Far past")
        ]
        let extremeCommits = GitGraphCore.buildFallbackFromLocalSnapshots(entries: extremeSnapshots)
        precondition(extremeCommits.count == 2)
        precondition(extremeCommits[0].sha == "snap-future" && extremeCommits[0].relativeDate == "just now")
        precondition(extremeCommits[1].sha == "snap-past" && extremeCommits[1].relativeDate.hasSuffix("d ago"))

        // 4. Darwin NSNumber/Bool JSON bridge parity in JupyterNotebookCore and FreeLLMDirectoryCore
        let notebookJSON = #"""
        {
          "nbformat": 4,
          "nbformat_minor": 5,
          "metadata": { "kernelspec": { "language": "python" } },
          "cells": [
            { "id": "c1", "cell_type": "code", "execution_count": 1, "source": ["print(1)"], "outputs": [] },
            { "id": "c2", "cell_type": "code", "execution_count": 0, "source": ["print(0)"], "outputs": [] },
            { "id": "c3", "cell_type": "code", "execution_count": true, "source": ["print(2)"], "outputs": [] }
          ]
        }
        """#
        let parsedNotebook = try JupyterNotebookCore.parse(data: Data(notebookJSON.utf8))
        precondition(parsedNotebook.cells.count == 3)
        precondition(parsedNotebook.cells[0].executionCount == 1, "execution_count: 1 must parse as 1, not nil")
        precondition(parsedNotebook.cells[1].executionCount == 0, "execution_count: 0 must parse as 0, not nil")
        precondition(parsedNotebook.cells[2].executionCount == nil, "execution_count: true must parse as nil")

        let modelCountOneJSON = #"""
        {
          "updated_at": "2026-12-15T00:00:00Z",
          "model_count": 1,
          "providers": [
            {
              "slug": "count-one-provider",
              "name": "Count One Provider",
              "openai_base_url": "https://api.example.com/v1",
              "signup_requirement": "registration",
              "verified": true,
              "openai_compatible": true,
              "models": []
            }
          ]
        }
        """#
        guard let modelCountOneSnap = FreeLLMDirectoryCore.parseDirectoryJSON(Data(modelCountOneJSON.utf8)) else {
            fatalError("FreeLLMDirectoryCore.parseDirectoryJSON failed for model_count: 1")
        }
        precondition(modelCountOneSnap.modelCount == 1, "model_count: 1 must parse as 1 on both Darwin and Linux")

        let modelCountBoolJSON = #"""
        {
          "updated_at": "2026-12-15T00:00:00Z",
          "model_count": true,
          "providers": [
            {
              "slug": "count-bool-provider",
              "name": "Count Bool Provider",
              "openai_base_url": "https://api.example.com/v1",
              "signup_requirement": "registration",
              "verified": true,
              "openai_compatible": true,
              "models": []
            }
          ]
        }
        """#
        guard let modelCountBoolSnap = FreeLLMDirectoryCore.parseDirectoryJSON(Data(modelCountBoolJSON.utf8)) else {
            fatalError("FreeLLMDirectoryCore.parseDirectoryJSON failed for model_count: true")
        }
        precondition(modelCountBoolSnap.modelCount == 0, "model_count: true must not parse as 1")

        // 5. SQLiteRunnerCore.execute: 2,500 statements hit statement cap cleanly without hang or unbounded output
        #if canImport(SQLite3)
        let manySelects = String(repeating: "SELECT 1;\n", count: 2_500)
        let limitResult = SQLiteRunnerCore.execute(sql: manySelects)
        precondition(limitResult.failed, "2,500 SELECT statements must fail cleanly at statement limit")
        precondition(limitResult.statementsExecuted == 2_000, "SQLiteRunnerCore must stop at 2,000 statements")
        precondition(limitResult.output.contains("[SQLite Limit]"), "Expected [SQLite Limit] marker in output")
        precondition(limitResult.output.utf8.count <= 512 * 1024 + 256, "Output size must stay bounded")
        #endif

        // 6. PCSyncCompanionScript.swift exec_cmd: pgidGone / process.kill(-pid, 0) guard before clearing killTimer
        let fm = FileManager.default
        let repoRootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let companionScriptURL = repoRootURL.appendingPathComponent("Sources/Features/Sync/Data/PCSyncCompanionScript.swift")
        if fm.fileExists(atPath: companionScriptURL.path) {
            let companionSource = try String(contentsOf: companionScriptURL, encoding: .utf8)
                .replacingOccurrences(of: "\r\n", with: "\n")
            precondition(
                companionSource.contains("let pgidGone = false;")
                    && companionSource.contains("process.kill(-pid, 0)")
                    && companionSource.contains("if (!pgidGone)")
                    && companionSource.contains("ch.on(\"exit\", checkPgidGone);"),
                "PCSyncCompanionScript exec_cmd must guard killTimer teardown with pgidGone / process.kill(-pid, 0)"
            )
            precondition(
                !companionSource.contains("ch.on(\"exit\", clearKillTimer);"),
                "PCSyncCompanionScript exec_cmd must not unconditionally clear killTimer on shell exit"
            )
        }
    }

    static func testV913Pass8HardeningRegressions() throws {
        // 1. AgentToolkitV3Core.parseTodoItems: Darwin/Linux NSNumber vs Bool strictness
        let todoJSON = #"""
        [
          {"id": true, "title": "Fix 5 tests", "completed": 1},
          {"id": 1, "title": "Real numeric id task", "completed": true},
          {"id": false, "title": "Numeric done flag", "done": 1}
        ]
        """#
        let parsedTodos = AgentToolkitV3Core.parseTodoItems(from: todoJSON)
        precondition(parsedTodos.count == 3, "Expected 3 todo items")
        precondition(parsedTodos[0].title == "Fix 5 tests")
        precondition(parsedTodos[0].id == "todo-1" && parsedTodos[0].id != "1", "id: true must not coerce to \"1\"")
        precondition(parsedTodos[0].status == .pending, "completed: 1 must stay .pending, not .done")
        precondition(parsedTodos[1].id == "1", "Real numeric id 1 must parse as \"1\"")
        precondition(parsedTodos[1].status == .done, "Real boolean completed: true must parse as .done")
        precondition(parsedTodos[2].id == "todo-3" && parsedTodos[2].id != "0", "id: false must not coerce to \"0\"")
        precondition(parsedTodos[2].status == .pending, "done: 1 must stay .pending, not .done")

        // 2. LocalJWTClaims.decodeJWT & LocalChatGPTAccountsCheckParser.parse: strict exp & is_deactivated types
        let jwtHeader = LocalAuthBase64URL.encode(Data(#"{"alg":"none","typ":"JWT"}"#.utf8))
        let boolExpPayload = LocalAuthBase64URL.encode(
            Data(#"{"sub":"u-bool","email":"bool@example.com","exp":true}"#.utf8)
        )
        guard let boolExpClaims = LocalJWTClaims.decodeJWT("\(jwtHeader).\(boolExpPayload).") else {
            fatalError("LocalJWTClaims.decodeJWT must decode payload when exp is boolean")
        }
        precondition(boolExpClaims.expiresAt == nil, "JWT exp: true must yield expiresAt == nil")

        let numericExpPayload = LocalAuthBase64URL.encode(
            Data(#"{"sub":"u-num","email":"num@example.com","exp":1900000000}"#.utf8)
        )
        guard let numericExpClaims = LocalJWTClaims.decodeJWT("\(jwtHeader).\(numericExpPayload).") else {
            fatalError("LocalJWTClaims.decodeJWT must decode numeric exp")
        }
        precondition(numericExpClaims.expiresAt == Date(timeIntervalSince1970: 1_900_000_000))

        let accountsCheckJSON = #"""
        {
          "account_ordering": ["acct_num_flag", "acct_bool_flag"],
          "accounts": {
            "acct_num_flag": {
              "account": {
                "account_id": "acct_num_flag",
                "name": "Numeric Flag WS",
                "structure": "workspace",
                "plan_type": "team",
                "is_deactivated": 1
              }
            },
            "acct_bool_flag": {
              "account": {
                "account_id": "acct_bool_flag",
                "name": "Real Deactivated WS",
                "structure": "workspace",
                "plan_type": "team",
                "is_deactivated": true
              }
            }
          }
        }
        """#
        let parsedAccounts = LocalChatGPTAccountsCheckParser.parse(Data(accountsCheckJSON.utf8))
        precondition(parsedAccounts.count == 2)
        precondition(parsedAccounts[0].id == "acct_num_flag")
        precondition(parsedAccounts[0].isDeactivated == false, "is_deactivated: 1 must not coerce to true")
        precondition(parsedAccounts[1].id == "acct_bool_flag")
        precondition(parsedAccounts[1].isDeactivated == true, "is_deactivated: true must parse as true")

        // 3. GitHubGistCore (GitProCore.swift): strict public/truncated booleans & size integer
        let gistCoercionJSON = #"""
        {
          "id": "gist-pass8-coerce",
          "description": "Strict JSON type check",
          "public": 1,
          "html_url": "https://gist.github.com/gist-pass8-coerce",
          "updated_at": "2026-12-15T00:00:00Z",
          "files": {
            "main.swift": {
              "filename": "main.swift",
              "language": "Swift",
              "size": true,
              "raw_url": "https://gist.githubusercontent.com/raw/main.swift",
              "content": "print(12345)",
              "truncated": 1
            }
          }
        }
        """#
        guard let coercedGist = GitHubGistCore.parseSingleGist(from: Data(gistCoercionJSON.utf8)) else {
            fatalError("GitHubGistCore.parseSingleGist failed")
        }
        precondition(coercedGist.isPublic == false, "Gist public: 1 must not coerce to true")
        precondition(coercedGist.files.count == 1)
        precondition(coercedGist.files[0].isTruncated == false, "Gist truncated: 1 must not coerce to true")
        precondition(
            coercedGist.files[0].size == "print(12345)".utf8.count,
            "Gist size: true must not coerce to 1 and should fall back to content byte count"
        )

        let gistValidJSON = #"""
        [
          {
            "id": "gist-pass8-valid",
            "description": "Valid Gist types",
            "public": true,
            "html_url": "https://gist.github.com/gist-pass8-valid",
            "updated_at": "2026-12-15T00:00:00Z",
            "files": {
              "a.txt": {
                "filename": "a.txt",
                "language": "Text",
                "size": 1,
                "raw_url": "https://gist.githubusercontent.com/raw/a.txt",
                "content": "hello",
                "truncated": true
              }
            }
          }
        ]
        """#
        let validGists = GitHubGistCore.parseGistList(from: Data(gistValidJSON.utf8))
        precondition(validGists.count == 1)
        precondition(validGists[0].isPublic == true)
        precondition(validGists[0].files.count == 1)
        precondition(validGists[0].files[0].isTruncated == true)
        precondition(validGists[0].files[0].size == 1)

        // 4. GitHubPRCore.parsePullRequests: strict draft boolean & number integer
        let prTypesJSON = #"""
        [
          {
            "id": 1001,
            "number": true,
            "title": "Boolean number PR must be rejected",
            "state": "open",
            "draft": false
          },
          {
            "id": 1002,
            "number": 42,
            "title": "Numeric draft PR",
            "state": "open",
            "draft": 1,
            "user": { "login": "octocat" },
            "head": { "ref": "feat-pass8" },
            "base": { "ref": "main" }
          },
          {
            "id": 1003,
            "number": 1,
            "title": "Real number 1 and draft true PR",
            "state": "open",
            "draft": true,
            "user": { "login": "octocat" },
            "head": { "ref": "feat-valid" },
            "base": { "ref": "main" }
          }
        ]
        """#
        let parsedPRs = GitHubPRCore.parsePullRequests(from: Data(prTypesJSON.utf8), owner: "o", repo: "r")
        precondition(parsedPRs.count == 2, "PR with number: true must be dropped")
        precondition(parsedPRs[0].id == 1002 && parsedPRs[0].number == 42)
        precondition(parsedPRs[0].isDraft == false, "PR draft: 1 must not coerce to true")
        precondition(parsedPRs[1].id == 1003 && parsedPRs[1].number == 1)
        precondition(parsedPRs[1].isDraft == true, "PR draft: true must parse as true")
    }
}
