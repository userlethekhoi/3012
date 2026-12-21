import Foundation

extension CoreRegressionTests {
    static func testGitProCore() throws {
        let pushedSHA = String(repeating: "a", count: 40)
        let receipt = Data("""
        {"ref":"refs/heads/feature/ui","object":{"type":"commit","sha":"\(pushedSHA)"}}
        """.utf8)
        precondition(GitPushReceipt.matches(receipt, branch: "feature/ui", sha: pushedSHA))
        precondition(!GitPushReceipt.matches(receipt, branch: "main", sha: pushedSHA))
        precondition(!GitPushReceipt.matches(receipt, branch: "feature/ui", sha: String(repeating: "b", count: 40)))
        precondition(!GitPushReceipt.matches(Data(), branch: "feature/ui", sha: pushedSHA))

        // 1. GitGraphCore: command, SHA validation, linear + merge multi-lane layout & local fallback
        let logCmd = GitGraphCore.gitLogCommand(limit: 25)
        precondition(logCmd.contains("git log -n 25 --topo-order --decorate=short"))
        precondition(GitGraphCore.isValidCommitSHA("a1b2c3d"))
        precondition(GitGraphCore.isValidCommitSHA("0123456789abcdef0123456789abcdef01234567"))
        precondition(!GitGraphCore.isValidCommitSHA("abc"))
        precondition(!GitGraphCore.isValidCommitSHA("a1b2c3d; rm -rf /"))

        let sep = "\u{1F}"
        let linearLog = [
            ["2222222aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "Alice", "2 hours ago", "HEAD -> main", "Add feature"].joined(separator: sep),
            ["1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "", "Alice", "1 day ago", "", "Initial commit"].joined(separator: sep)
        ].joined(separator: "\n")
        let linearCommits = GitGraphCore.parseAndLayout(logOutput: linearLog)
        precondition(linearCommits.count == 2)
        precondition(linearCommits[0].lane == 0 && linearCommits[0].parentLanes == [0] && linearCommits[0].refs == ["HEAD -> main"])
        precondition(linearCommits[1].lane == 0 && linearCommits[1].parentLanes.isEmpty)

        let mergeLog = [
            ["aaaaaaa111111111111111111111111111111111", "bbbbbbb222222222222222222222222222222222 ccccccc333333333333333333333333333333333", "Khoi", "10 mins ago", "HEAD -> main, tag: v7.0", "Merge feat/pair"].joined(separator: sep),
            ["bbbbbbb222222222222222222222222222222222", "ddddddd444444444444444444444444444444444", "Khoi", "1 hour ago", "", "Main hotfix"].joined(separator: sep),
            ["ccccccc333333333333333333333333333333333", "ddddddd444444444444444444444444444444444", "Bob", "2 hours ago", "origin/feat", "Implement pair room"].joined(separator: sep),
            ["ddddddd444444444444444444444444444444444", "", "Khoi", "3 days ago", "", "Root base"].joined(separator: sep)
        ].joined(separator: "\n")
        let mergeCommits = GitGraphCore.parseAndLayout(logOutput: mergeLog)
        precondition(mergeCommits.count == 4)
        precondition(mergeCommits[0].lane == 0 && mergeCommits[0].parentLanes == [0, 1])
        precondition(mergeCommits[0].refs == ["HEAD -> main", "tag: v7.0"])
        precondition(mergeCommits[1].lane == 0 && mergeCommits[1].parentLanes == [0])
        precondition(mergeCommits[2].lane == 1 && mergeCommits[2].parentLanes == [0])
        precondition(mergeCommits[3].lane == 0 && mergeCommits[3].parentLanes.isEmpty)

        let now = Date()
        let fallbackGraph = GitGraphCore.buildFallbackFromLocalSnapshots(entries: [
            (id: "older111", timestamp: now.addingTimeInterval(-3600), label: "Auto-Save"),
            (id: "newer222", timestamp: now, label: "Manual Checkpoint")
        ])
        precondition(fallbackGraph.count == 2)
        precondition(fallbackGraph[0].sha == "newer222" && fallbackGraph[0].lane == 0 && fallbackGraph[0].parentLanes == [0])
        precondition(fallbackGraph[0].refs == ["HEAD -> local"])
        precondition(fallbackGraph[1].sha == "older111" && fallbackGraph[1].parentLanes.isEmpty)

        // 2. GitBlameCore: porcelain blame parser + timeline version compare
        let porcelain = """
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 1 1 2
        author Alice Dev
        author-mail <alice@example.com>
        author-time 1700000000
        author-tz +0000
        summary Initial implementation
        filename App.swift
        \tlet x = 1
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 2 2
        filename App.swift
        \tlet y = 2
        bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb 3 3 1
        author Bob Reviewer
        author-time 1700003600
        summary Add sum print
        filename App.swift
        \tprint(x + y)
        """
        let blame = GitBlameCore.parsePorcelainBlame(porcelain)
        precondition(blame.count == 3)
        precondition(blame[0].lineNumber == 1 && blame[0].shortSHA == "aaaaaaa" && blame[0].author == "Alice Dev")
        precondition(blame[0].timestamp == Date(timeIntervalSince1970: 1700000000))
        precondition(blame[0].summary == "Initial implementation" && blame[0].codeLine == "let x = 1")
        precondition(blame[1].lineNumber == 2 && blame[1].author == "Alice Dev" && blame[1].codeLine == "let y = 2")
        precondition(blame[2].lineNumber == 3 && blame[2].shortSHA == "bbbbbbb" && blame[2].author == "Bob Reviewer" && blame[2].codeLine == "print(x + y)")

        // Uncommitted zero-SHA lines & CRLF line endings
        let crlfUncommitted = [
            "0000000000000000000000000000000000000000 1 1 1",
            "author Not Committed Yet",
            "author-time 1700007200",
            "summary Working tree draft",
            "filename App.swift",
            "\tlet draft = true"
        ].joined(separator: "\r\n") + "\r\n"
        let uncommittedBlame = GitBlameCore.parsePorcelainBlame(crlfUncommitted)
        precondition(uncommittedBlame.count == 1)
        precondition(uncommittedBlame[0].lineNumber == 1)
        precondition(uncommittedBlame[0].shortSHA == "0000000")
        precondition(uncommittedBlame[0].author == "Not Committed Yet")
        precondition(uncommittedBlame[0].summary == "Working tree draft")
        precondition(uncommittedBlame[0].codeLine == "let draft = true")

        let compared = GitBlameCore.compareVersions(
            oldLabel: "v1",
            oldText: "alpha\nbeta\ngamma",
            newLabel: "v2",
            newText: "alpha\nbeta-v2\ngamma\ndelta"
        )
        precondition(compared.added == 2 && compared.removed == 1)
        precondition(compared.lines.first == "--- v1" && compared.lines.dropFirst().first == "+++ v2")
        precondition(compared.lines.contains("- beta") && compared.lines.contains("+ beta-v2") && compared.lines.contains("+ delta"))

        // 3. GitStashAndIgnoreCore: stash parser + 50+ presets + deduplicated merge
        precondition(GitStashAndIgnoreCore.isValidStashRef("stash@{0}"))
        precondition(GitStashAndIgnoreCore.isValidStashRef("stash@{42}"))
        precondition(!GitStashAndIgnoreCore.isValidStashRef("stash@{0}; id"))
        precondition(!GitStashAndIgnoreCore.isValidStashRef("HEAD"))

        let stashRaw = """
        stash@{0}: WIP on main: a1b2c3d Save quick fix
        stash@{1}: On feature/collab: draft pair room
        """
        let stashes = GitStashAndIgnoreCore.parseStashList(stashRaw)
        precondition(stashes.count == 2)
        precondition(stashes[0].ref == "stash@{0}" && stashes[0].branch == "main" && stashes[0].message == "a1b2c3d Save quick fix")
        precondition(stashes[1].ref == "stash@{1}" && stashes[1].branch == "feature/collab" && stashes[1].message == "draft pair room")

        precondition(GitStashAndIgnoreCore.presets.count >= 50)
        precondition(Set(GitStashAndIgnoreCore.presets.map(\.id)).count == GitStashAndIgnoreCore.presets.count)

        guard let nodePreset = GitStashAndIgnoreCore.presets.first(where: { $0.id == "node" }),
              let macPreset = GitStashAndIgnoreCore.presets.first(where: { $0.id == "macos" }) else {
            fatalError("Expected node and macos .gitignore presets")
        }
        let merged1 = GitStashAndIgnoreCore.mergeGitIgnore(
            existing: ".DS_Store\nnode_modules/\n",
            adding: [nodePreset, macPreset]
        )
        precondition(merged1.contains("# --- Node.js / JS / TS ---"))
        precondition(merged1.contains("# --- macOS ---"))
        let mergedLines = merged1.components(separatedBy: "\n")
        precondition(mergedLines.filter { $0 == ".DS_Store" }.count == 1)
        precondition(mergedLines.filter { $0 == "node_modules/" }.count == 1)
        let merged2 = GitStashAndIgnoreCore.mergeGitIgnore(existing: merged1, adding: [nodePreset, macPreset])
        precondition(merged2 == merged1)

        // 4. PairRoomStore: lifecycle, token validation, optimistic CAS, host sync & HTML
        let room = PairRoomStore()
        precondition(!room.isActive && room.currentSnapshot() == nil)
        let started = room.startRoom(filePath: "Sources/Main.swift", initialContent: "let v = 1", hostName: "Host")
        precondition(room.isActive && started.roomCode.count == 6 && started.revision == 1)
        let token = room.sessionToken
        precondition(token.count == 32 && room.isValidToken(token) && !room.isValidToken("bad-token"))

        let badTokenUpdate = room.applyRemoteUpdate(
            roomToken: "bad-token",
            peerID: "p0",
            displayName: "Attacker",
            baseRevision: 1,
            newContent: "pwned",
            cursorLine: 1,
            cursorColumn: 1
        )
        precondition(!badTokenUpdate.accepted && badTokenUpdate.snapshot == nil)

        let validUpdate = room.applyRemoteUpdate(
            roomToken: token,
            peerID: "p1",
            displayName: "Peer A",
            baseRevision: 1,
            newContent: "let v = 2",
            cursorLine: 1,
            cursorColumn: 10
        )
        precondition(validUpdate.accepted)
        precondition(validUpdate.snapshot?.revision == 2 && validUpdate.snapshot?.content == "let v = 2")
        precondition(validUpdate.snapshot?.peers.count == 1 && validUpdate.snapshot?.peers[0].cursorColumn == 10)

        let staleUpdate = room.applyRemoteUpdate(
            roomToken: token,
            peerID: "p2",
            displayName: "Peer B",
            baseRevision: 1,
            newContent: "stale clobber",
            cursorLine: 1,
            cursorColumn: 3
        )
        precondition(!staleUpdate.accepted)
        precondition(staleUpdate.snapshot?.revision == 2 && staleUpdate.snapshot?.content == "let v = 2")
        precondition(staleUpdate.snapshot?.peers.count == 2)

        let hostUpdated = room.updateFromHost(content: "let v = 3", filePath: "Sources/Main.swift", hostName: "Host")
        precondition(hostUpdated?.revision == 3 && hostUpdated?.content == "let v = 3")

        // Oversized remote update (> maxContentUTF8Bytes) rejected without mutating snapshot
        let oversizedPayload = String(repeating: "A", count: PairRoomStore.maxContentUTF8Bytes + 1)
        let oversizedUpdate = room.applyRemoteUpdate(
            roomToken: token,
            peerID: "p3",
            displayName: "Oversized Peer",
            baseRevision: 3,
            newContent: oversizedPayload,
            cursorLine: 1,
            cursorColumn: 1
        )
        precondition(!oversizedUpdate.accepted)
        precondition(oversizedUpdate.snapshot?.revision == 3 && oversizedUpdate.snapshot?.content == "let v = 3")
        precondition(oversizedUpdate.snapshot?.peers.count == 2)

        // XSS escape verification in generated Pair HTML
        let xssFileName = "</title><script>alert(1)</script>"
        let pairHTML = PairRoomStore.buildBrowserPairClientHTML(roomCode: started.roomCode, fileName: xssFileName)
        precondition(pairHTML.contains(started.roomCode))
        precondition(!pairHTML.contains(xssFileName))
        precondition(pairHTML.contains("&lt;/title&gt;&lt;script&gt;alert(1)&lt;/script&gt;"))
        precondition(pairHTML.contains("/__pair/state") && pairHTML.contains("/__pair/update"))

        room.stopRoom()
        precondition(!room.isActive && room.currentSnapshot() == nil && !room.isValidToken(token))

        // 5. GitHubGistCore: payload validation + list/single JSON parsers
        let payloadData = try GitHubGistCore.buildCreatePayload(
            description: "Quick helper",
            isPublic: false,
            fileName: "helper.swift",
            content: "func hi() { print(1) }"
        )
        guard let payloadObj = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let filesObj = payloadObj["files"] as? [String: [String: String]] else {
            fatalError("Expected valid Gist payload JSON")
        }
        precondition((payloadObj["public"] as? Bool) == false)
        precondition((payloadObj["description"] as? String) == "Quick helper")
        precondition(filesObj["helper.swift"]?["content"] == "func hi() { print(1) }")

        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: "../escape.swift", content: "x") }
        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: ".env", content: "SECRET=1") }
        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: ".env.production", content: "SECRET=1") }
        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: "id_ed25519", content: "PRIVATE KEY") }
        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: "cert.p12", content: "CERT") }
        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: "sub/file.swift", content: "x") }
        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: "..", content: "x") }
        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: "bad\0.txt", content: "x") }
        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: "bad\n.txt", content: "x") }
        expectFailure { _ = try GitHubGistCore.buildCreatePayload(description: "", isPublic: false, fileName: "ok.swift", content: "   ") }

        precondition(GitHubGistCore.sanitizeGistFileName("sub/file.swift") == nil)
        precondition(GitHubGistCore.sanitizeGistFileName("..") == nil)
        precondition(GitHubGistCore.sanitizeGistFileName("bad\0.txt") == nil)
        precondition(GitHubGistCore.sanitizeGistFileName("bad\n.txt") == nil)
        precondition(GitHubGistCore.sanitizeGistFileName("bad\r.txt") == nil)

        let singleJSON = """
        {
          "id": "abc123def456",
          "description": "My Gist",
          "public": true,
          "html_url": "https://gist.github.com/abc123def456",
          "updated_at": "2026-01-15T10:30:00Z",
          "files": {
            "demo.py": {
              "filename": "demo.py",
              "language": "Python",
              "size": 14,
              "raw_url": "https://gist.githubusercontent.com/raw/demo.py",
              "content": "print('hello')",
              "truncated": false
            },
            "huge.log": {
              "filename": "huge.log",
              "language": "Text",
              "size": 2000000,
              "raw_url": "https://gist.githubusercontent.com/raw/huge.log",
              "content": "partial...",
              "truncated": true
            }
          }
        }
        """
        guard let singleGist = GitHubGistCore.parseSingleGist(from: Data(singleJSON.utf8)) else {
            fatalError("Expected single Gist JSON to parse")
        }
        precondition(singleGist.id == "abc123def456" && singleGist.isPublic && singleGist.files.count == 2)
        precondition(singleGist.files[0].filename == "demo.py" && singleGist.files[0].content == "print('hello')" && !singleGist.files[0].isTruncated)
        precondition(singleGist.files[1].filename == "huge.log" && singleGist.files[1].isTruncated)

        let listGists = GitHubGistCore.parseGistList(from: Data("[\(singleJSON)]".utf8))
        precondition(listGists.count == 1 && listGists[0] == singleGist)
    }
}
