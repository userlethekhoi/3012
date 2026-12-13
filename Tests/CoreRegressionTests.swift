import Foundation

@main
enum CoreRegressionTests {
    static func main() async throws {
        try testFileConflictsAndWriteFailures()
        testDiff()
        try await testProjectMemory()
        try await testCheckpoints()
        try testTestSnapshotAndProtocol()
        try testCommonJSResolution()
        testProviderBranding()
        testEditorIdentityAndSmartRun()
        try testCodexAccountProtocol()
        try testNonDestructiveFileOperations()
        testAgentPatchAndSecretGuard()
        try testSnapshotTarArchive()
        try testProjectTestPresets()
        testCodeSnapCore()
        testOnDeviceAgentCore()
        testGitHubPRCore()
        testSQLiteRunnerCore()
        testWebhookInspectorCore()
        testSkillHubCore()
        try testAIWorkspaceIndexCore()
        try testEditorProToolsCore()
        try testGitProCore()
        #if os(Linux)
        try testLinuxRunner()
        #endif
        print("Core regression tests passed: file conflicts, ordered diff, project memory, multi-file checkpoints, test snapshots, SSH test protocol, file_patch/secret guard, tar archive, presets, CodeSnap, OnDeviceAgent, GitHubPR, SQLite3, WebhookInspector, SkillHub, AIWorkspaceIndexCore, EditorProToolsCore and GitProCore.")
    }

    static func expectFailure(file: StaticString = #file, line: UInt = #line, _ operation: () throws -> Void) {
        do {
            try operation()
            fatalError("Expected the operation to fail", file: file, line: line)
        } catch { /* Expected failure. */ }
    }

    static func testCommonJSResolution() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try "module.exports = 42;".write(to: root.appendingPathComponent("lib/math.js"), atomically: true, encoding: .utf8)
        try "{\"name\":\"Tiếng Việt 🙂\"}".write(to: root.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: root.appendingPathComponent("node_modules/example/src"), withIntermediateDirectories: true)
        try "{\"main\":\"src/main.js\"}".write(to: root.appendingPathComponent("node_modules/example/package.json"), atomically: true, encoding: .utf8)
        try "exports.ok = true;".write(to: root.appendingPathComponent("node_modules/example/src/main.js"), atomically: true, encoding: .utf8)
        let resolver = CommonJSModuleResolver(root: root)
        let module = try resolver.resolve("./lib/math", from: "main.js")
        precondition(module.path == "lib/math.js" && module.source.contains("42"))
        let json = try resolver.resolve("../config.json", from: "lib/math.js")
        precondition(json.json && json.source.contains("🙂"))
        let package = try resolver.resolve("example", from: "lib/math.js")
        precondition(package.path == "node_modules/example/src/main.js")
        expectFailure { _ = try resolver.resolve("../../outside", from: "main.js") }
        expectFailure { _ = try resolver.resolve("node:fs", from: "main.js") }
        expectFailure { _ = try resolver.resolve("readline-sync", from: "main.js") }
        try fm.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: root.deletingLastPathComponent())
        expectFailure { _ = try resolver.resolve("./escape/private.js", from: "main.js") }
    }

    static func testProviderBranding() {
        precondition(AIProviderBrand.provider("anthropic") == .claude)
        precondition(AIProviderBrand.provider("openai_responses") == .openai)
        precondition(AIProviderBrand.provider("custom") == nil)
        precondition(AIProviderBrand.model("openai/gpt-5.1-codex") == .codex)
        precondition(AIProviderBrand.model("deepseek/deepseek-chat") == .deepseek)
        precondition(AIProviderBrand.model("anthropic/claude-sonnet-4") == .claude)
        precondition(AIProviderBrand.model("private-company-model") == nil)
        precondition(AIProviderBrand.provider("antigravity") == .antigravity)
    }

    static func testEditorIdentityAndSmartRun() {
        var gate = EditorDocumentGate()
        let first = gate.begin("/project/first.cpp")
        precondition(!gate.acceptsEdits(for: "/project/first.cpp"))
        precondition(gate.commit(first, path: "/project/first.cpp"))
        precondition(gate.acceptsEdits(for: "/project/first.cpp"))
        let second = gate.begin("/project/main.py")
        precondition(!gate.acceptsEdits(for: "/project/first.cpp"))
        precondition(!gate.acceptsEdits(for: "/project/main.py"))
        precondition(!gate.commit(first, path: "/project/first.cpp"))
        precondition(gate.commit(second, path: "/project/main.py"))
        precondition(gate.acceptsEdits(for: "/project/main.py"))
        precondition(!gate.acceptsEdits(for: "/project/first.cpp"))
        let stale = gate.begin("/project/main.py")
        let latest = gate.begin("/project/main.py")
        precondition(!gate.commit(stale, path: "/project/main.py"))
        precondition(gate.commit(latest, path: "/project/main.py"))
        for entry in ["main.py", "server.js", "index.html", "README.md", "notebook.ipynb"] {
            precondition(!SmartRunRouting.usesTheos(entry: entry, projectIsTheos: true))
        }
        precondition(SmartRunRouting.usesTheos(entry: "Tweak.x", projectIsTheos: false))
        precondition(SmartRunRouting.usesTheos(entry: "main.mm", projectIsTheos: true))
        precondition(SmartRunRouting.usesTheos(entry: "Makefile", projectIsTheos: true))
        precondition(!SmartRunRouting.usesTheos(entry: "main.cpp", projectIsTheos: false))
    }

    static func testCodexAccountProtocol() throws {
        func challenge(_ url: String) -> CodexDeviceChallenge {
            CodexDeviceChallenge(loginId: "fixture", verificationUrl: url, userCode: "TEST-ONLY")
        }
        precondition(challenge("https://auth.openai.com/codex/device").trustedURL != nil)
        for bad in ["http://auth.openai.com/codex/device", "https://auth.openai.com.evil.test/codex/device",
                    "https://auth.openai.com@evil.test/codex/device", "https://auth.openai.com:8080/codex/device",
                    "https://auth.openai.com/oauth/token", "https://chatgpt.com/codex/device#fragment"] {
            precondition(challenge(bad).trustedURL == nil)
        }
        let id = UUID()
        let host = CodexAccountProtocol.hostKey(id: id, host: "example.invalid", port: 22, username: "dev")
        precondition(host != CodexAccountProtocol.hostKey(id: id, host: "other.invalid", port: 22, username: "dev"))
        precondition(host != CodexAccountProtocol.hostKey(id: id, host: "example.invalid", port: 2222, username: "dev"))
        precondition(CodexAccountProtocol.validRoot("/home/dev/.local/share/3012-codex/0123456789abcdef", clientID: "0123456789abcdef"))
        precondition(!CodexAccountProtocol.validRoot("/home/dev/../.local/share/3012-codex/0123456789abcdef", clientID: "0123456789abcdef"))
        let unicodeSuffix = try CodexAccountProtocol.suffix(previous: "Hello ", current: "Hello Tiếng Việt 🙂")
        let combiningSuffix = try CodexAccountProtocol.suffix(previous: "e", current: "e\u{301}")
        precondition(unicodeSuffix == "Tiếng Việt 🙂")
        precondition(combiningSuffix == "\u{301}")
        expectFailure { _ = try CodexAccountProtocol.suffix(previous: "prefix", current: "replacement") }
        let data = Data(#"{"result":{"protocol":1,"version":"0.177.3","ready":true,"account":{"type":"chatgpt","email":"test@example.invalid","planType":"plus"}}}"#.utf8)
        let status = try CodexAccountProtocol.decode(CodexAccountStatus.self, from: data)
        precondition(status.account?.isChatGPT == true && status.challenge == nil)
        precondition(status.bridgeRevision == nil && status.account?.workspaceName == nil)
        let business = try JSONDecoder().decode(CodexAccountMetadata.self, from: Data(#"{"type":"chatgpt","email":"same@example.invalid","planType":"team","workspaceName":"Team A"}"#.utf8))
        precondition(business.planLabel == "ChatGPT Business" && business.workspaceName == "Team A")
        let catalog = try JSONDecoder().decode(CodexWorkspaces.self, from: Data(#"{"selectedWorkspaceId":"ws-business","workspaces":[{"id":"ws-business","name":"Team A","kind":"workspace"},{"id":"ws-personal","name":null,"kind":"personal"}]}"#.utf8))
        precondition(catalog.selectedWorkspaceId == "ws-business" && catalog.workspaces[1].label.contains("Personal"))
        expectFailure { let _: CodexAccountStatus = try CodexAccountProtocol.decode(CodexAccountStatus.self, from: Data(#"{"error":"Sign in first"}"#.utf8)) }
        let preset = AIProviderPreset.all.first { $0.id == "codex" }!
        var profile = AIProviderProfile(preset: preset)
        profile.codexHostKey = host
        profile.codexWorkspaceID = "ws-business"
        precondition(!profile.requiresAPIKey && profile.format == .codexAccount)
        let roundTrip = try JSONDecoder().decode(AIProviderProfile.self, from: JSONEncoder().encode(profile))
        precondition(roundTrip.codexHostKey == host && roundTrip.id == profile.id && roundTrip.codexWorkspaceID == "ws-business")
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AIProviderProfile(preset: AIProviderPreset.all.first { $0.id == "deepseek" }!))) as! [String: Any]
        legacy.removeValue(forKey: "codexHostKey")
        legacy.removeValue(forKey: "codexWorkspaceID")
        let old = try JSONDecoder().decode(AIProviderProfile.self, from: JSONSerialization.data(withJSONObject: legacy))
        precondition(old.codexHostKey == nil && old.codexWorkspaceID == nil && old.requiresAPIKey)
    }

    static func testNonDestructiveFileOperations() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.txt")
        let target = root.appendingPathComponent("target.txt")
        try TextFileTransaction.write("source", to: source)
        try TextFileTransaction.write("keep target", to: target)
        expectFailure { try TextFileTransaction.moveWithoutReplacing(from: source, to: target) }
        expectFailure { try TextFileTransaction.restoreDeleted("old snapshot", to: target) }
        let sourceText = try String(contentsOf: source, encoding: .utf8)
        let targetText = try String(contentsOf: target, encoding: .utf8)
        precondition(sourceText == "source" && targetText == "keep target")
        try FileManager.default.removeItem(at: target)
        try TextFileTransaction.moveWithoutReplacing(from: source, to: target)
        precondition(!FileManager.default.fileExists(atPath: source.path))
        try TextFileTransaction.restoreDeleted("restored", to: source)
        let restored = try String(contentsOf: source, encoding: .utf8)
        precondition(restored == "restored")
        precondition(TextFileTransaction.readSnapshot(at: source, maxBytes: 8) == "restored")
        precondition(TextFileTransaction.readSnapshot(at: source, maxBytes: 7) == nil)
        let binary = root.appendingPathComponent("binary.dat")
        try Data([0, 65, 66]).write(to: binary)
        precondition(TextFileTransaction.readSnapshot(at: binary) == nil)
        let empty = root.appendingPathComponent("empty.txt")
        try Data().write(to: empty)
        precondition(TextFileTransaction.readSnapshot(at: empty) == "")
        let brokenLink = root.appendingPathComponent("broken")
        try FileManager.default.createSymbolicLink(at: brokenLink, withDestinationURL: root.appendingPathComponent("missing"))
        expectFailure { try TextFileTransaction.restoreDeleted("must not follow", to: brokenLink) }
        expectFailure { try TextFileTransaction.moveWithoutReplacing(from: source, to: brokenLink) }
        let old = Data("old".utf8), edited = Data("edited".utf8), incoming = Data("remote".utf8)
        try TextFileTransaction.validatePull(existing: old, baseline: "old", incoming: incoming, path: "clean.txt")
        try TextFileTransaction.validatePull(existing: incoming, baseline: "old", incoming: incoming, path: "already.txt")
        try TextFileTransaction.validatePull(existing: nil, baseline: nil, incoming: incoming, path: "new.txt")
        expectFailure { try TextFileTransaction.validatePull(existing: edited, baseline: "old", incoming: incoming, path: "dirty.txt") }
        expectFailure { try TextFileTransaction.validatePull(existing: edited, baseline: nil, incoming: incoming, path: "untracked.bin") }
        expectFailure { try TextFileTransaction.validatePull(existing: nil, baseline: "old", incoming: incoming, path: "locally-deleted.txt") }
    }

    static func expectAsyncFailure(file: StaticString = #file, line: UInt = #line, _ operation: () async throws -> Void) async {
        do { try await operation(); fatalError("Expected failure", file: file, line: line) } catch { }
    }

    static func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("3012-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func testProjectMemory() async throws {
        let base = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let first = ProjectAgentRepository(root: base.appendingPathComponent("a"), directory: base.appendingPathComponent("store-a"))
        let other = ProjectAgentRepository(root: base.appendingPathComponent("b"), directory: base.appendingPathComponent("store-b"))
        var memory = ProjectMemory()
        memory.goal = "Finish the editor"
        memory.plan = "Fix, test, inspect"
        memory.decisions = "Keep Swift; use SSH"
        for number in 0..<40 { memory.record("test", "Evidence \(number)") }
        try await first.saveMemory(memory)
        let reloaded = ProjectAgentRepository(root: base.appendingPathComponent("a"), directory: base.appendingPathComponent("store-a"))
        let loaded = try await reloaded.memory()
        let isolated = try await other.memory()
        assert(loaded.goal == memory.goal && loaded.decisions == memory.decisions)
        assert(loaded.events.count == 30 && loaded.events.last?.detail == "Evidence 39")
        assert(isolated.goal.isEmpty && isolated.events.isEmpty)
        assert(loaded.context(maxCharacters: 350).count <= 350)
        assert(loaded.context(maxCharacters: 0).isEmpty)
        assert(loaded.context().contains("Keep Swift"))
        _ = try await first.recordEvent("SSH test", "Exit code: 7; actual failure")
        let withEvidence = try await reloaded.memory()
        assert(withEvidence.context().contains("Exit code: 7"))
        var staleDraft = loaded
        staleDraft.goal = "Updated goal"
        let updated = try await first.updateNotes(staleDraft)
        assert(updated.goal == "Updated goal" && updated.context().contains("Exit code: 7"))
        staleDraft.notes = String(repeating: "x", count: 4001)
        await expectAsyncFailure { _ = try await first.updateNotes(staleDraft) }
        let preserved = try await first.memory()
        assert(preserved.goal == "Updated goal" && preserved.notes.isEmpty)
        // A corrupt disk record must be surfaced, not silently replaced with empty memory.
        try Data("broken".utf8).write(to: base.appendingPathComponent("store-a/memory.json"))
        await expectAsyncFailure { _ = try await first.memory() }
    }

    static func testCheckpoints() async throws {
        let base = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ProjectAgentRepository(root: root, directory: base.appendingPathComponent("store"))
        let a = root.appendingPathComponent("a.swift")
        let b = root.appendingPathComponent("nested/new.swift")
        try TextFileTransaction.write("old a", to: a)
        let changes = [ProjectFileChange(path: "a.swift", before: "old a", after: "new a"),
                       ProjectFileChange(path: "nested/new.swift", before: nil, after: "new b")]
        let checkpoint = try await store.apply(changes: changes, label: "AI batch", messageID: UUID(), editIDs: [UUID(), UUID()])
        let newA = try ProjectFileAccess.text(at: a)
        assert(newA == "new a")
        // A later manual edit blocks the whole restore, protecting every file.
        try TextFileTransaction.write("manual", to: b)
        await expectAsyncFailure { _ = try await store.restore(checkpoint.id) }
        let unchangedA = try ProjectFileAccess.text(at: a)
        assert(unchangedA == "new a")
        try TextFileTransaction.write("new b", to: b)
        let restored = try await store.restore(checkpoint.id)
        let oldA = try ProjectFileAccess.text(at: a)
        assert(restored.state == .restored && oldA == "old a" && !FileManager.default.fileExists(atPath: b.path))
        await expectAsyncFailure { _ = try await store.restore(checkpoint.id) }
        await expectAsyncFailure { _ = try await store.apply(changes: changes + changes, label: "duplicates", messageID: nil, editIDs: []) }
        await expectAsyncFailure {
            _ = try await store.apply(changes: [ProjectFileChange(path: "../outside", before: nil, after: "x")], label: "bad", messageID: nil, editIDs: [])
        }
        let outside = base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        await expectAsyncFailure {
            _ = try await store.apply(changes: [ProjectFileChange(path: "link/file", before: nil, after: "x")], label: "symlink", messageID: nil, editIDs: [])
        }
        // A second-file write failure rolls back the first file and leaves a journal.
        try TextFileTransaction.write("block", to: root.appendingPathComponent("blocked"))
        await expectAsyncFailure {
            _ = try await store.apply(changes: [changes[0], ProjectFileChange(path: "blocked/file", before: nil, after: "x")], label: "rollback", messageID: nil, editIDs: [])
        }
        let rolledBack = try ProjectFileAccess.text(at: a)
        let journals = try await store.checkpoints()
        assert(rolledBack == "old a" && journals.contains(where: { $0.state == .recoveryRequired }))
        if let pending = journals.first(where: { $0.state == .recoveryRequired }) { _ = try await store.restore(pending.id) }
        // An oversized new file must be rejected before mutation; otherwise Undo could not read it.
        await expectAsyncFailure {
            _ = try await store.apply(changes: [ProjectFileChange(path: "large", before: nil, after: String(repeating: "x", count: 2 * 1024 * 1024 + 1))], label: "large", messageID: nil, editIDs: [])
        }
        assert(!FileManager.default.fileExists(atPath: root.appendingPathComponent("large").path))
    }

    static func testTestSnapshotAndProtocol() throws {
        let base = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("project")
        let copy = base.appendingPathComponent("copy")
        assert(AgentTestSnapshot.suggestedCommand(root: root).isEmpty)
        try TextFileTransaction.write("source", to: root.appendingPathComponent("src/main.py"))
        try TextFileTransaction.write("secret", to: root.appendingPathComponent(".env"))
        try TextFileTransaction.write("secret", to: root.appendingPathComponent(".env.production"))
        try TextFileTransaction.write("key", to: root.appendingPathComponent("private.pem"))
        try TextFileTransaction.write("cache", to: root.appendingPathComponent("node_modules/module.js"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: base)
        let files = try AgentTestSnapshot.create(root: root, destination: copy)
        assert(files == ["src/main.py"], "Unexpected snapshot files: \(files)")
        let copied = try ProjectFileAccess.text(at: copy.appendingPathComponent("src/main.py"))
        assert(copied == "source")
        let parsed = try AgentTestScript.parse("log\n__marker:7\n", marker: "__marker:")
        assert(parsed.0 == 7 && parsed.1 == "log")
        expectFailure { _ = try AgentTestScript.parse("No exit code", marker: "__marker:") }
        let proposal = AgentTestProposal.extract(from: "Try this\n<test_command>python3 -m pytest</test_command>")
        assert(proposal.command == "python3 -m pytest" && proposal.text == "Try this")
        assert(AgentTestProposal.extract(from: "No command").command == nil)
    }

    #if os(Linux)
    static func testLinuxRunner() throws {
        func run(_ command: String, seconds: Int = 5) throws -> (Int, String) {
            let directory = try fixture().appendingPathComponent("space ' quote")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
            let marker = "__test_" + UUID().uuidString + ":"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", AgentTestScript.command(directory: directory.path, command: command, marker: marker, timeoutSeconds: seconds)]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            assert(process.terminationStatus == 0)
            return try AgentTestScript.parse(String(decoding: data, as: UTF8.self), marker: marker)
        }
        let failed = try run("printf 'actual failure'; exit 7")
        assert(failed.0 == 7 && failed.1.contains("actual failure"))
        let noisy = try run("head -c 200000 /dev/zero | tr '\\0' x; exit 3")
        assert(noisy.0 == 3 && noisy.1.utf8.count == 65536)
        let timed = try run("sleep 10", seconds: 1)
        assert(timed.0 == 124)
    }
    #endif

    static func testFileConflictsAndWriteFailures() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("source.swift")
        try TextFileTransaction.validate(at: file, expected: nil, buffer: nil, savedBuffer: nil)
        try TextFileTransaction.write("original", to: file)
        try TextFileTransaction.validate(at: file, expected: "original", buffer: nil, savedBuffer: nil)
        expectFailure { try TextFileTransaction.validate(at: file, expected: nil, buffer: nil, savedBuffer: nil) }
        expectFailure { try TextFileTransaction.validate(at: file, expected: "stale", buffer: nil, savedBuffer: nil) }
        // A proposal based on a dirty editor is valid while disk still matches its saved baseline.
        try TextFileTransaction.validate(at: file, expected: "draft", buffer: "draft", savedBuffer: "original")
        expectFailure { try TextFileTransaction.validate(at: file, expected: "draft", buffer: "new typing", savedBuffer: "original") }
        try TextFileTransaction.write("external change", to: file)
        expectFailure { try TextFileTransaction.validate(at: file, expected: "draft", buffer: "draft", savedBuffer: "original") }
        // Undo must reject newer user edits, including an existing empty file.
        expectFailure { try TextFileTransaction.validate(at: file, expected: "AI result", buffer: nil, savedBuffer: nil) }
        try TextFileTransaction.write("", to: file)
        expectFailure { try TextFileTransaction.validate(at: file, expected: nil, buffer: nil, savedBuffer: nil) }
        try TextFileTransaction.validate(at: file, expected: "", buffer: nil, savedBuffer: nil)
        let blockedParent = directory.appendingPathComponent("not-a-directory")
        try "keep me".write(to: blockedParent, atomically: true, encoding: .utf8)
        expectFailure { try TextFileTransaction.write("new", to: blockedParent.appendingPathComponent("file")) }
        let preserved = try String(contentsOf: blockedParent, encoding: .utf8)
        assert(preserved == "keep me")
        try FileManager.default.removeItem(at: file)
        expectFailure { try TextFileTransaction.validate(at: file, expected: "original", buffer: nil, savedBuffer: nil) }
    }

    static func testDiff() {
        func check(_ old: String, _ new: String, added: Int, removed: Int) {
            let (preview, a, r) = BoundedLineDiff.preview(oldText: old, newText: new)
            assert(a == added && r == removed, "Wrong counts: \(a)/\(r), expected \(added)/\(removed)")
            assert(preview.count <= 55)
            assert(preview.allSatisfy { $0.hasPrefix("+ ") || $0.hasPrefix("- ") })
        }
        check("", "", added: 0, removed: 0)
        check("", "a\nb", added: 2, removed: 0)
        check("a\nb", "", added: 0, removed: 2)
        check("a\nb", "b\na", added: 1, removed: 1)
        check("a\na\nb", "a\nb\nb", added: 1, removed: 1)
        check("a\r\nb", "a\nb", added: 0, removed: 0)
        check("🙂\nTiếng Việt", "🙂\n日本語", added: 1, removed: 1)
        let large = (0..<20_000).map { "line \($0)" }
        var modified = large
        modified[10_000] = "changed"
        check(large.joined(separator: "\n"), modified.joined(separator: "\n"), added: 1, removed: 1)
        check(Array(repeating: "a", count: 1000).joined(separator: "\n"),
              Array(repeating: "b", count: 1000).joined(separator: "\n"), added: 1000, removed: 1000)
        check("a", Array(repeating: "b", count: 10_000).joined(separator: "\n"), added: 10_000, removed: 1)
        // Compare with the standard library on all short binary sequences.
        var sequences: [[String]] = [[]]
        for length in 1...4 {
            for bits in 0..<(1 << length) {
                sequences.append((0..<length).map { (bits & (1 << $0)) == 0 ? "a" : "b" })
            }
        }
        for old in sequences {
            for new in sequences {
                let difference = new.difference(from: old)
                var added = 0, removed = 0
                for change in difference {
                    switch change {
                    case .insert: added += 1
                    case .remove: removed += 1
                    }
                }
                check(old.joined(separator: "\n"), new.joined(separator: "\n"), added: added, removed: removed)
            }
        }
    }

    static func testAgentPatchAndSecretGuard() {
        // 1. Secret Guard checks
        precondition(AgentContextSecretGuard.isSensitivePath(".env"))
        precondition(AgentContextSecretGuard.isSensitivePath("config/.env.production"))
        precondition(AgentContextSecretGuard.isSensitivePath("certs/signing.p12"))
        precondition(AgentContextSecretGuard.isSensitivePath("keys/server.key"))
        precondition(AgentContextSecretGuard.isSensitivePath(".ssh/id_ed25519"))
        precondition(AgentContextSecretGuard.isSensitivePath("credentials.json"))
        precondition(!AgentContextSecretGuard.isSensitivePath(".env.example"))
        precondition(!AgentContextSecretGuard.isSensitivePath(".env.sample"))
        precondition(!AgentContextSecretGuard.isSensitivePath(".ssh/id_ed25519.pub"))
        precondition(!AgentContextSecretGuard.isSensitivePath("Sources/App/Main.swift"))

        // 2. Exact surgical <file_patch> with two hunks
        let original = "func greet() {\n    print(\"old\")\n}\n\nfunc bye() {\n    print(\"bye\")\n}\n"
        let reply = """
        Updating both functions:
        <file_patch path="Sources/Demo.swift">
        <<<<<<< SEARCH
        func greet() {
            print("old")
        }
        =======
        func greet() {
            print("hello 3012")
        }
        >>>>>>> REPLACE
        <<<<<<< SEARCH
            print("bye")
        =======
            print("goodbye 3012")
        >>>>>>> REPLACE
        </file_patch>
        """
        let extracted = AgentFilePatchEngine.extractAndApplyPatches(in: reply) { path in
            path == "Sources/Demo.swift" ? original : nil
        }
        precondition(extracted.failures.isEmpty, "Unexpected patch failures: \(extracted.failures)")
        precondition(extracted.patches.count == 1)
        precondition(extracted.patches[0].newContent.contains("hello 3012"))
        precondition(extracted.patches[0].newContent.contains("goodbye 3012"))

        // 3. Reject ambiguous SEARCH block (matches twice)
        let dupFile = "let x = 1\nlet x = 1\n"
        let ambiguousHunks = [AgentFilePatchEngine.SearchReplaceHunk(search: "let x = 1", replace: "let x = 2")]
        if case .applied = AgentFilePatchEngine.apply(hunks: ambiguousHunks, to: dupFile) {
            fatalError("Ambiguous patch should have been rejected")
        }

        // 4. Reject missing SEARCH block
        let missingHunks = [AgentFilePatchEngine.SearchReplaceHunk(search: "not present", replace: "x")]
        if case .applied = AgentFilePatchEngine.apply(hunks: missingHunks, to: original) {
            fatalError("Missing search block should have been rejected")
        }

        // 5. Preserves CRLF line endings
        let crlf = "a = 1\r\nb = 2\r\n"
        let crlfRes = AgentFilePatchEngine.apply(
            hunks: [AgentFilePatchEngine.SearchReplaceHunk(search: "b = 2", replace: "b = 3")],
            to: crlf
        )
        precondition(crlfRes == .applied("a = 1\r\nb = 3\r\n"))

        // 6. Rejects path traversal in <file_patch>
        let evil = "<file_patch path=\"../outside.txt\">\n<<<<<<< SEARCH\na\n=======\nb\n>>>>>>> REPLACE\n</file_patch>"
        let evilRes = AgentFilePatchEngine.extractAndApplyPatches(in: evil) { _ in "a" }
        precondition(evilRes.patches.isEmpty && evilRes.failures.count == 1)
    }

    static func testSnapshotTarArchive() throws {
        let fm = FileManager.default
        let srcRoot = fm.temporaryDirectory.appendingPathComponent("tar-src-\(UUID().uuidString)")
        let dstRoot = fm.temporaryDirectory.appendingPathComponent("tar-dst-\(UUID().uuidString)")
        let tarFile = fm.temporaryDirectory.appendingPathComponent("tar-out-\(UUID().uuidString).tar")
        try fm.createDirectory(at: srcRoot, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: srcRoot)
            try? fm.removeItem(at: dstRoot)
            try? fm.removeItem(at: tarFile)
        }

        let deepDir = "very/deeply/nested/directory/structure/for/ustar/prefix/testing/segment_one/segment_two/segment_three"
        let deepRel = "\(deepDir)/payload.txt"
        precondition(deepRel.utf8.count > 100)
        try fm.createDirectory(at: srcRoot.appendingPathComponent(deepDir), withIntermediateDirectories: true)
        try "Xin chào Tiếng Việt 🙂\n".write(to: srcRoot.appendingPathComponent(deepRel), atomically: true, encoding: .utf8)

        let scriptURL = srcRoot.appendingPathComponent("run.sh")
        try "#!/bin/sh\necho ok\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let tarData = try SnapshotTarArchive.build(root: srcRoot, files: ["run.sh", deepRel])
        precondition(tarData.count % 512 == 0)
        try tarData.write(to: tarFile, options: .atomic)

        expectFailure {
            _ = try SnapshotTarArchive.build(root: srcRoot, files: ["../escape.txt"])
        }

        // Verify real Python tarfile extraction via SnapshotTarArchive.remoteExtractCommand
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", SnapshotTarArchive.remoteExtractCommand(tarPath: tarFile.path, destDir: dstRoot.path)]
        try proc.run()
        proc.waitUntilExit()
        precondition(proc.terminationStatus == 0, "Python tar extract failed")
        precondition(!fm.fileExists(atPath: tarFile.path), "Temporary tar file should be deleted after extract")

        let extractedDeep = try String(contentsOf: dstRoot.appendingPathComponent(deepRel), encoding: .utf8)
        precondition(extractedDeep == "Xin chào Tiếng Việt 🙂\n")
        let extractedPerms = (try fm.attributesOfItem(atPath: dstRoot.appendingPathComponent("run.sh").path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        precondition(extractedPerms & 0o100 != 0, "Executable bit should be preserved")
    }

    static func testProjectTestPresets() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("presets-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try #"{"scripts":{"test":"jest","build":"tsc","lint":"eslint ."}}"#.write(
            to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8
        )
        try "FOO := bar\nall:\n\techo all\npackage:\n\techo pkg\n".write(
            to: root.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8
        )
        try "[tool.pytest.ini_options]\n".write(
            to: root.appendingPathComponent("pyproject.toml"), atomically: true, encoding: .utf8
        )

        let presets = ProjectTestPresets.detect(in: root)
        let cmds = presets.map(\.command)
        precondition(cmds.contains("npm test"))
        precondition(cmds.contains("npm run build"))
        precondition(cmds.contains("npm run lint"))
        precondition(cmds.contains("pytest -q"))
        precondition(cmds.contains("make package"))
        precondition(!cmds.contains("make FOO"))
    }

    static func testCodeSnapCore() {
        // 1. Auto-dedent preserves relative indentation and ignores blank lines
        let dedented = CodeSnapCore.dedent(["    func demo() {", "        return 42", "", "    }"])
        precondition(dedented == ["func demo() {", "    return 42", "", "}"])

        // 2. Selection extraction preserves exact 1-based starting line number and trims trailing empty line
        let source = "import Foundation\nstruct App {\n    func run() {\n        print(\"hi\")\n    }\n}\n"
        let needle = "    func run() {\n        print(\"hi\")\n    }\n"
        let nsRange = (source as NSString).range(of: needle)
        precondition(nsRange.location != NSNotFound)
        let selected = CodeSnapCore.extractExcerpt(from: source, selectedRange: nsRange, autoDedent: true)
        precondition(selected.fromSelection)
        precondition(selected.startLineNumber == 3 && selected.endLineNumber == 5)
        precondition(selected.lines == ["func run() {", "    print(\"hi\")", "}"])

        // 3. Custom line-range extraction clamps safely
        let ranged = CodeSnapCore.extractLines(from: source, fromLine: 0, toLine: 999, autoDedent: false)
        precondition(!ranged.fromSelection && ranged.startLineNumber == 1 && ranged.endLineNumber == ranged.totalFileLines)

        // 4. Multi-line block comment state carries across lines and closes cleanly
        let swiftTokens = CodeSnapCore.tokenize("/* block\nstill comment */\n@MainActor func greet(name: String) { print(42) }", languageHint: "Swift")
        precondition(swiftTokens.count == 3)
        precondition(swiftTokens[0].first?.kind == .comment)
        precondition(swiftTokens[1].first?.kind == .comment)
        precondition(swiftTokens[2].contains(where: { $0.kind == .attribute && $0.text == "@MainActor" }))
        precondition(swiftTokens[2].contains(where: { $0.kind == .keyword && $0.text == "func" }))
        precondition(swiftTokens[2].contains(where: { $0.kind == .function && $0.text == "greet" }))
        precondition(swiftTokens[2].contains(where: { $0.kind == .typeName && $0.text == "String" }))
        precondition(swiftTokens[2].contains(where: { $0.kind == .number && $0.text == "42" }))

        // 5. Python '#', SQL '--', and TSX/HTML markup tags
        let pyTokens = CodeSnapCore.tokenize("# python comment\ndef run(): return \"ok\"", languageHint: "Python")
        precondition(pyTokens[0].first?.kind == .comment)
        precondition(pyTokens[1].contains(where: { $0.kind == .string && $0.text == "\"ok\"" }))

        let sqlTokens = CodeSnapCore.tokenize("-- note\nSELECT id FROM users", languageHint: "SQL")
        precondition(sqlTokens[0].first?.kind == .comment)
        precondition(sqlTokens[1].contains(where: { $0.kind == .keyword && $0.text == "SELECT" }))

        let tsxTokens = CodeSnapCore.tokenize("<Button className=\"ok\">Hi</Button>", languageHint: "TypeScript React (TSX)")
        precondition(tsxTokens[0].contains(where: { $0.kind == .tag && $0.text == "<Button" }))
        precondition(tsxTokens[0].contains(where: { $0.kind == .tag && $0.text == "</Button" }))

        // 6. Preset invariants
        precondition(CodeSnapBackgroundPreset.transparent.isTransparent && CodeSnapBackgroundPreset.transparent.gradientHexes.isEmpty)
        for preset in CodeSnapBackgroundPreset.allCases where !preset.isTransparent {
            precondition(preset.gradientHexes.count >= 2)
        }
        precondition(CodeSnapAspectRatio.auto.ratioValue == nil)
        precondition(CodeSnapAspectRatio.square1x1.ratioValue == 1.0)
    }

    static func testOnDeviceAgentCore() {
        // 1. Parse XML+JSON and XML+raw body tool invocations
        let raw = """
        Checking files first.
        <agent_tool name="read_file">{"path":"Sources/App.swift","start_line":"1","end_line":"40"}</agent_tool>
        <agent_tool name="patch_file" path="Sources/App.swift">
        <<<<<<< SEARCH
        let x = 1
        =======
        let x = 2
        >>>>>>> REPLACE
        </agent_tool>
        """
        let parsed = OnDeviceAgentToolParser.extract(from: raw)
        precondition(parsed.invocations.count == 2)
        precondition(parsed.invocations[0].tool == .readFile && parsed.invocations[0].arguments["path"] == "Sources/App.swift")
        precondition(parsed.invocations[1].tool == .patchFile && (parsed.invocations[1].arguments["patch"] ?? "").contains("<<<<<<< SEARCH"))
        precondition(!parsed.cleanedText.contains("<agent_tool"))

        // 2. 4-level permission matrix invariants
        let readCall = AgentToolInvocation(tool: .readFile, arguments: ["path": "src/main.swift"])
        let writeCall = AgentToolInvocation(tool: .writeFile, arguments: ["path": "src/main.swift", "content": "hi"])
        let deleteCall = AgentToolInvocation(tool: .deleteFile, arguments: ["path": "src/old.swift"])
        let jsCall = AgentToolInvocation(tool: .runLocalJS, arguments: ["code": "console.log(1)"])

        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: readCall, level: .readOnly) == .allow)
        if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: writeCall, level: .readOnly) {} else {
            fatalError("ReadOnly must deny writeFile")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: writeCall, level: .askEveryAction) {} else {
            fatalError("AskEveryAction must require approval for writeFile")
        }
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: writeCall, level: .workspaceSafeAuto) == .allow)
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: deleteCall, level: .workspaceSafeAuto) {} else {
            fatalError("WorkspaceSafeAuto must require approval for deleteFile")
        }
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: jsCall, level: .workspaceSafeAuto) {} else {
            fatalError("WorkspaceSafeAuto must require approval for runLocalJS")
        }
        precondition(OnDeviceAgentPolicyEvaluator.evaluate(invocation: jsCall, level: .fullAutoGuardrailed) == .allow)
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: deleteCall, level: .fullAutoGuardrailed) {} else {
            fatalError("FullAuto must still gate deleteFile unless granted in session")
        }

        // 3. Hard security blocks at EVERY level (traversal + SecretGuard + dangerous shell)
        let escapeCall = AgentToolInvocation(tool: .readFile, arguments: ["path": "../etc/passwd"])
        let secretCall = AgentToolInvocation(tool: .readFile, arguments: ["path": ".env.production"])
        let dangerSSH = AgentToolInvocation(tool: .runSSHCommand, arguments: ["command": "rm -rf /tmp/x && rm -rf /"])
        for level in AgentPermissionLevel.allCases {
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: escapeCall, level: level) {} else {
                fatalError("Path traversal must be denied at every level")
            }
            if case .deny = OnDeviceAgentPolicyEvaluator.evaluate(invocation: secretCall, level: level) {} else {
                fatalError("Secret file must be denied at every level")
            }
        }
        precondition(OnDeviceAgentPolicyEvaluator.isDangerousShellCommand("rm -rf /"))
        precondition(OnDeviceAgentPolicyEvaluator.isDangerousShellCommand("git push origin main --force"))
        precondition(!OnDeviceAgentPolicyEvaluator.isDangerousShellCommand("pytest -q"))
        if case .requireApproval = OnDeviceAgentPolicyEvaluator.evaluate(invocation: dangerSSH, level: .fullAutoGuardrailed) {} else {
            fatalError("Dangerous SSH command must require approval even at Level 3")
        }

        // 4. Smart Rate-Limit Auto-Fallback policy
        precondition(AIFallbackPolicy.shouldFallback(statusCode: 429, errorMessage: ""))
        precondition(AIFallbackPolicy.shouldFallback(statusCode: 503, errorMessage: ""))
        precondition(AIFallbackPolicy.shouldFallback(statusCode: nil, errorMessage: "RESOURCE_EXHAUSTED quota exceeded"))
        precondition(!AIFallbackPolicy.shouldFallback(statusCode: 400, errorMessage: "Invalid JSON payload"))
        let a = UUID(), b = UUID(), c = UUID()
        let ordered = AIFallbackPolicy.fallbackCandidates(excluding: a, available: [(a, true), (b, false), (c, true)])
        precondition(ordered == [c])
    }

    static func testGitHubPRCore() {
        let parsed = GitHubPRCore.parseOwnerAndRepo(from: "https://github.com/userlethekhoi/3012.git")
        precondition(parsed?.owner == "userlethekhoi" && parsed?.repo == "3012")

        let prJSON = Data(#"[{"id":1,"number":42,"title":"Add SnapCode","body":"desc","state":"open","draft":false,"user":{"login":"dev"},"head":{"ref":"feat/snap"},"base":{"ref":"main"},"html_url":"https://github.com/o/r/pull/42","updated_at":"2026-12-13T10:00:00Z"}]"#.utf8)
        let prs = GitHubPRCore.parsePullRequests(from: prJSON, owner: "o", repo: "r")
        precondition(prs.count == 1 && prs[0].number == 42 && prs[0].headRef == "feat/snap")

        let filesJSON = Data(#"[{"filename":"Sources/A.swift","status":"modified","additions":12,"deletions":3,"patch":"@@ -1,2 +1,2 @@\n-old\n+new"}]"#.utf8)
        let files = GitHubPRCore.parsePRFiles(from: filesJSON)
        precondition(files.count == 1 && files[0].additions == 12 && files[0].patch.contains("+new"))

        let issuesJSON = Data(#"[{"id":10,"number":7,"title":"Bug","state":"open","user":{"login":"u"},"labels":[{"name":"bug"}],"comments":2},{"id":11,"number":8,"title":"Actually a PR","state":"open","pull_request":{"url":"x"}}]"#.utf8)
        let issues = GitHubPRCore.parseIssues(from: issuesJSON, owner: "o", repo: "r")
        precondition(issues.count == 1 && issues[0].number == 7 && issues[0].labels == ["bug"])
    }

    static func testSQLiteRunnerCore() {
        let table = SQLiteRunnerCore.formatTable(columns: ["id", "name"], rows: [["1", "3012"], ["2", "IDE"]])
        precondition(table.contains("| id | name |") && table.contains("(2 rows)"))

        #if canImport(SQLite3)
        let ok = SQLiteRunnerCore.execute(sql: """
        CREATE TABLE items (id INTEGER PRIMARY KEY, title TEXT);
        INSERT INTO items (title) VALUES ('Alpha'), ('Beta');
        SELECT id, title FROM items ORDER BY id;
        """)
        precondition(!ok.failed && ok.statementsExecuted == 3 && ok.rowsReturned == 2)
        precondition(ok.output.contains("Alpha") && ok.output.contains("Beta"))

        let bad = SQLiteRunnerCore.execute(sql: "SELECT * FROM nonexistent_table_xyz;")
        precondition(bad.failed && bad.output.contains("[SQLite Error]"))
        #endif
    }

    static func testWebhookInspectorCore() {
        precondition(WebhookInspectorParser.isWebhookPath("/__webhook"))
        precondition(WebhookInspectorParser.isWebhookPath("/__webhook/stripe"))
        precondition(!WebhookInspectorParser.isWebhookPath("/index.html"))

        let rawHTTP = "POST /__webhook/test?source=ci HTTP/1.1\r\nHost: 127.0.0.1:5500\r\nContent-Type: application/json\r\nContent-Length: 19\r\n\r\n{\"ok\":true,\"v\":600}"
        precondition(WebhookInspectorParser.extractContentLength(from: rawHTTP) == 19)
        let parsed = WebhookInspectorParser.parse(rawData: Data(rawHTTP.utf8), remoteHost: "192.168.1.5")
        precondition(parsed != nil && parsed?.method == "POST" && parsed?.path == "/__webhook/test" && parsed?.query == "source=ci")
        precondition(parsed?.bodyPreview.contains("\"v\" : 600") == true || parsed?.bodyPreview.contains("\"v\": 600") == true)

        let store = WebhookInspectorStore(maxItems: 2)
        _ = store.append(parsed!)
        _ = store.append(parsed!)
        let capped = store.append(parsed!)
        precondition(capped.count == 2)
        store.clear()
        precondition(store.all().isEmpty)
    }

    static func testSkillHubCore() {
        precondition(CuratedSkillPack.catalog.count >= 8)
        let sample = CuratedSkillPack.catalog[0]
        let md = SkillHubCore.renderWorkspaceSkillMarkdown(skill: sample)
        let reparsed = SkillHubCore.parseWorkspaceSkillMarkdown(fileName: "swiftui.md", content: md)
        precondition(reparsed != nil && reparsed?.slashCommand == sample.slashCommand && reparsed?.title == sample.title)
        precondition(reparsed?.sourceLabel == ".3012/skills/swiftui.md")
    }

    static func testAIWorkspaceIndexCore() throws {
        // 1. Semantic BM25 index + Call Graph + SecretGuard exclusion
        let idx = CodebaseSemanticIndex()
        idx.index(files: [
            (
                path: "Sources/AuthService.swift",
                content: """
                public final class AuthService {
                    public func verifySessionToken(raw: String) -> Bool {
                        return raw.hasPrefix("tok_")
                    }
                }
                """
            ),
            (
                path: "Sources/LoginFlow.swift",
                content: """
                func performLogin(token: String) -> Bool {
                    let svc = AuthService()
                    return svc.verifySessionToken(raw: token)
                }
                """
            ),
            (
                path: "Sources/MathUtils.swift",
                content: """
                func computeSum(a: Int, b: Int) -> Int {
                    return a + b
                }
                """
            ),
            (
                path: ".env",
                content: "SECRET_TOKEN=verifySessionToken_super_secret"
            ),
            (
                path: "secrets.json",
                content: "{\"token\": \"verifySessionToken\"}"
            )
        ])

        precondition(idx.indexedFileCount == 3)
        let hits = idx.query("verifySessionToken")
        precondition(!hits.isEmpty && hits[0].filePath == "Sources/AuthService.swift")
        precondition(!hits.contains(where: { $0.filePath == ".env" || $0.filePath == "secrets.json" }))
        precondition(idx.query("SECRET_TOKEN").isEmpty)

        let callers = idx.callers(of: "verifySessionToken")
        precondition(callers.contains("Sources/LoginFlow.swift (performLogin)"))
        precondition(!callers.contains(where: { $0.hasPrefix("Sources/AuthService.swift") }))
        precondition(idx.callGraph["verifySessionToken"]?.contains("Sources/LoginFlow.swift (performLogin)") == true)

        // 2. Next-Edit Predictor (identifier rename + parameter count change + SecretGuard)
        let oldRename = """
        func fetchProfile(id: String) -> String {
            return id
        }
        """
        let newRename = """
        func loadUserProfile(id: String) -> String {
            return id
        }
        """
        let renameSuggestions = NextEditPredictorCore.predictFollowUpEdits(
            oldText: oldRename,
            newText: newRename,
            targetFiles: [
                (path: "Sources/ProfileView.swift", content: "let p = fetchProfile(id: \"42\")\nprint(p)"),
                (path: ".env", content: "fetchProfile=secret_value")
            ]
        )
        precondition(renameSuggestions.count == 1)
        precondition(renameSuggestions[0].filePath == "Sources/ProfileView.swift")
        precondition(renameSuggestions[0].lineNumber == 1)
        precondition(renameSuggestions[0].suggestedLine == "let p = loadUserProfile(id: \"42\")")

        let sigSuggestions = NextEditPredictorCore.predictFollowUpEdits(
            oldText: "func sendPing(host: String) {}",
            newText: "func sendPing(host: String, timeout: Int) {}",
            targetFiles: [
                (path: "Sources/Net.swift", content: "sendPing(host: \"1.1.1.1\")")
            ]
        )
        precondition(sigSuggestions.count == 1 && sigSuggestions[0].suggestedLine.contains("timeout"))

        // 3. WorkspaceRulesLoader priority order + escaping symlink rejection
        let root = try fixture()
        let outside = try fixture()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let fm = FileManager.default
        try "Always enforce iOS 15 compatibility.".write(
            to: root.appendingPathComponent(".3012rules"),
            atomically: true,
            encoding: .utf8
        )
        try "Never commit secrets.".write(
            to: root.appendingPathComponent("AGENTS.md"),
            atomically: true,
            encoding: .utf8
        )
        let outsideSecretFile = outside.appendingPathComponent("escaped_rules.txt")
        try "ESCAPED_OUTSIDE_SECRET".write(to: outsideSecretFile, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent(".cursorrules"),
            withDestinationURL: outsideSecretFile
        )
        let outsideGitHubDir = outside.appendingPathComponent("gh_escape", isDirectory: true)
        try fm.createDirectory(at: outsideGitHubDir, withIntermediateDirectories: true)
        try "ESCAPED_DIR_SECRET".write(
            to: outsideGitHubDir.appendingPathComponent("copilot-instructions.md"),
            atomically: true,
            encoding: .utf8
        )
        try fm.createSymbolicLink(
            at: root.appendingPathComponent(".github"),
            withDestinationURL: outsideGitHubDir
        )
        let inWorkspaceEnv = root.appendingPathComponent(".env")
        try "IN_WORKSPACE_ENV_SECRET=super_secret_key".write(to: inWorkspaceEnv, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent("CLAUDE.md"),
            withDestinationURL: inWorkspaceEnv
        )

        let ruleDocs = WorkspaceRulesLoader.load(from: root, maxTotalChars: 6000)
        precondition(ruleDocs.map(\.fileName) == [".3012rules", "AGENTS.md"])
        let mergedRules = WorkspaceRulesLoader.mergedPromptBlock(from: ruleDocs)
        precondition(mergedRules.contains("Always enforce iOS 15 compatibility."))
        precondition(mergedRules.contains("Never commit secrets."))
        precondition(!mergedRules.contains("ESCAPED_OUTSIDE_SECRET"))
        precondition(!mergedRules.contains("ESCAPED_DIR_SECRET"))
        precondition(!mergedRules.contains("IN_WORKSPACE_ENV_SECRET"))

        // 4. AITokenUsageStore estimation, pricing tiers, daily budget alert & JSON round-trip
        precondition(AITokenUsageStore.estimateTokens(for: "") == 1)
        precondition(AITokenUsageStore.estimateTokens(for: "12345678") == 3)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "deepseek/deepseek-r1:free", inputTokens: 10_000, outputTokens: 5_000) == 0.0)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "gpt-4o", inputTokens: 10_000, outputTokens: 5_000, providerName: "GitHub Models (Free)") == 0.0)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "apple-on-device", inputTokens: 10_000, outputTokens: 5_000) == 0.0)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "qwen2.5", inputTokens: 10_000, outputTokens: 5_000, providerName: "Ollama (LAN)") == 0.0)
        precondition(AITokenUsageStore.estimateCostUSD(modelID: "llama-3", inputTokens: 10_000, outputTokens: 5_000, providerName: "LM Studio (LAN)") == 0.0)

        let miniCost = AITokenUsageStore.estimateCostUSD(modelID: "gpt-4o-mini", inputTokens: 100_000, outputTokens: 50_000)
        let flagshipCost = AITokenUsageStore.estimateCostUSD(modelID: "claude-sonnet-4-5", inputTokens: 100_000, outputTokens: 50_000)
        precondition(miniCost > 0.0 && flagshipCost > miniCost)

        let now = Date()
        let yesterday = now.addingTimeInterval(-86_400 * 2)
        let usageStore = AITokenUsageStore(maxRecords: 500)
        usageStore.record(projectName: "Demo", providerName: "OpenAI", modelID: "gpt-4o", inputTokens: 200_000, outputTokens: 100_000, timestamp: now)
        usageStore.record(projectName: "Demo", providerName: "OpenRouter", modelID: "qwen:free", inputTokens: 50_000, outputTokens: 10_000, timestamp: now)
        usageStore.record(projectName: "Demo", providerName: "OpenAI", modelID: "gpt-4o-mini", inputTokens: 100_000, outputTokens: 50_000, timestamp: yesterday)

        let summary = usageStore.summarize(now: now)
        precondition(summary.todayTokens == 360_000)
        precondition(summary.totalTokens == 510_000)
        precondition(summary.todayUSD > 1.0 && summary.totalUSD > summary.todayUSD)
        precondition(summary.exceedsDailyBudget(limitUSD: 1.0))
        precondition(!summary.exceedsDailyBudget(limitUSD: 10.0))
        precondition(summary.byModel.count == 3)

        guard let encodedUsage = usageStore.encodeJSON() else {
            fatalError("Expected usageStore JSON encoding to succeed")
        }
        let restoredUsage = AITokenUsageStore(maxRecords: 500)
        precondition(restoredUsage.decodeJSON(encodedUsage))
        precondition(restoredUsage.allRecords().count == 3)
        precondition(restoredUsage.summarize(now: now).totalTokens == 510_000)

        // 5. AgentTaskQueueEngine transitions
        var queue: [AgentQueuedTask] = []
        precondition(AgentTaskQueueEngine.enqueue("   ", into: &queue) == nil)
        precondition(AgentTaskQueueEngine.enqueue("Add tests", into: &queue) != nil)
        precondition(AgentTaskQueueEngine.enqueue("Audit auth", into: &queue) != nil)
        precondition(AgentTaskQueueEngine.enqueue("Refactor UI", into: &queue) != nil)
        precondition(AgentTaskQueueEngine.nextPendingIndex(in: queue) == 0)

        AgentTaskQueueEngine.markRunning(at: 0, in: &queue, modelLabel: "gpt-4o")
        precondition(queue[0].status == .running && queue[0].modelLabel == "gpt-4o")
        precondition(AgentTaskQueueEngine.nextPendingIndex(in: queue) == nil)

        AgentTaskQueueEngine.markFinished(at: 0, in: &queue, succeeded: true, report: "All tests green")
        precondition(queue[0].status == .succeeded && queue[0].completedAt != nil)
        precondition(AgentTaskQueueEngine.nextPendingIndex(in: queue) == 1)

        AgentTaskQueueEngine.markRunning(at: 1, in: &queue, modelLabel: "gpt-4o")
        AgentTaskQueueEngine.cancelPending(in: &queue)
        precondition(queue[0].status == .succeeded)
        precondition(queue[1].status == .cancelled && queue[2].status == .cancelled)

        AgentTaskQueueEngine.clearCompleted(in: &queue)
        precondition(queue.isEmpty)
    }

    static func testEditorProToolsCore() throws {
        // 1. CodeFoldingAndStickyCore: brace blocks + Python indent blocks + sticky chain + collapsed preview
        let swiftCode = """
        struct AuthService {
            func verify(token: String) -> Bool {
                let ignored = "string { not a brace"
                // comment { not a brace
                if !token.isEmpty {
                    return true
                }
                return false
            }
        }
        """
        let swiftRegions = CodeFoldingAndStickyCore.detectFoldRegions(in: swiftCode, languageHint: "swift")
        precondition(swiftRegions.count == 3)
        precondition(swiftRegions[0].startLine == 1 && swiftRegions[0].endLine == 10 && swiftRegions[0].depth == 0)
        precondition(swiftRegions[1].startLine == 2 && swiftRegions[1].endLine == 9 && swiftRegions[1].depth == 1)
        precondition(swiftRegions[2].startLine == 5 && swiftRegions[2].endLine == 7 && swiftRegions[2].depth == 2)

        let swiftSticky = CodeFoldingAndStickyCore.stickyHeaderChain(in: swiftCode, atLine: 6, languageHint: "swift")
        precondition(swiftSticky.count == 2)
        precondition(swiftSticky[0].headerPreview.contains("struct AuthService"))
        precondition(swiftSticky[1].headerPreview.contains("func verify"))

        let foldedText = CodeFoldingAndStickyCore.collapsedPreview(
            of: swiftCode,
            foldedStartLines: [2],
            regions: swiftRegions
        )
        precondition(foldedText.contains("… // 7 lines folded"))
        precondition(!foldedText.contains("return true"))

        let pythonCode = """
        class Worker:
            def run(self, items):
                for item in items:
                    print(item)
                return True
        """
        let pyRegions = CodeFoldingAndStickyCore.detectFoldRegions(in: pythonCode, languageHint: "python")
        precondition(pyRegions.count == 3)
        precondition(pyRegions[0].startLine == 1 && pyRegions[0].endLine == 5 && pyRegions[0].depth == 0)
        precondition(pyRegions[1].startLine == 2 && pyRegions[1].endLine == 5 && pyRegions[1].depth == 1)
        precondition(pyRegions[2].startLine == 3 && pyRegions[2].endLine == 4 && pyRegions[2].depth == 2)

        let pySticky = CodeFoldingAndStickyCore.stickyHeaderChain(in: pythonCode, atLine: 4, languageHint: "python")
        precondition(pySticky.count == 2)
        precondition(pySticky[0].headerPreview.contains("class Worker"))
        precondition(pySticky[1].headerPreview.contains("def run"))

        // 2. EditorVisualDecorationCore: rainbow brackets, inline colors, local image references
        let bracketCode = "let x = foo([bar(1), \"{ignored}\"]) // (comment"
        let bracketSpans = EditorVisualDecorationCore.matchRainbowBrackets(in: bracketCode)
        precondition(bracketSpans.count == 3)
        precondition(bracketSpans[0].symbol == "(" && bracketSpans[0].depth == 0)
        precondition(bracketSpans[1].symbol == "[" && bracketSpans[1].depth == 1)
        precondition(bracketSpans[2].symbol == "(" && bracketSpans[2].depth == 2)

        let colorCode = "color: #f0a;\nbg: #1e293b;\nborder: rgb(255, 0, 128);\ninvalid: rgb(300, 0, 0);"
        let colorLiterals = EditorVisualDecorationCore.detectInlineColors(in: colorCode)
        precondition(colorLiterals.count == 3)
        precondition(colorLiterals[0].hexString == "#FF00AA" && colorLiterals[0].lineNumber == 1)
        precondition(colorLiterals[1].hexString == "#1E293B" && colorLiterals[1].lineNumber == 2)
        precondition(colorLiterals[2].hexString == "#FF0080" && colorLiterals[2].lineNumber == 3)
        let nsColor = colorCode as NSString
        precondition(nsColor.substring(with: colorLiterals[0].utf16Range) == "#f0a")
        precondition(nsColor.substring(with: colorLiterals[2].utf16Range) == "rgb(255, 0, 128)")

        let imageCode = """
        const logo = "assets/logo.png";
        const icon = './icons/app.svg';
        const remote = "https://cdn.example.com/banner.webp";
        const unsafe = "../private/leak.jpg";
        """
        let imageRefs = EditorVisualDecorationCore.detectInlineImageReferences(in: imageCode)
        precondition(imageRefs.count == 2)
        precondition(imageRefs[0].relativePath == "assets/logo.png" && imageRefs[0].lineNumber == 1)
        precondition(imageRefs[1].relativePath == "icons/app.svg" && imageRefs[1].lineNumber == 2)

        // 3. ProjectSearchReplaceCore: globs, regex search, previewReplace, SecretGuard .env exclusion
        precondition(ProjectSearchReplaceCore.matchesGlob("Sources/App.swift", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(ProjectSearchReplaceCore.matchesGlob("web/app.ts", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(!ProjectSearchReplaceCore.matchesGlob("Tests/AppTests.swift", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(!ProjectSearchReplaceCore.matchesGlob("node_modules/pkg/index.ts", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(!ProjectSearchReplaceCore.matchesGlob("README.md", pattern: "*.swift, *.ts, !node_modules/*, !Tests/*"))
        precondition(ProjectSearchReplaceCore.matchesGlob("Sources/a1c.swift", pattern: "Sources/a?c.swift"))

        let searchFiles: [(path: String, content: String)] = [
            (path: "Sources/App.swift", content: "let id = \"token_42\"\nlet name = \"ok\""),
            (path: "Tests/AppTests.swift", content: "let id = \"token_99\""),
            (path: ".env", content: "API_TOKEN=token_999")
        ]
        let searchHits = ProjectSearchReplaceCore.search(
            files: searchFiles,
            query: #"token_\d+"#,
            isRegex: true,
            caseSensitive: true,
            globPattern: "*.swift, !Tests/*"
        )
        precondition(searchHits.count == 1)
        precondition(searchHits[0].filePath == "Sources/App.swift" && searchHits[0].lineNumber == 1)

        let unrestrictedHits = ProjectSearchReplaceCore.search(
            files: searchFiles,
            query: "token_",
            isRegex: false,
            caseSensitive: false,
            globPattern: ""
        )
        precondition(!unrestrictedHits.contains(where: { $0.filePath == ".env" }))

        let replacePreviews = ProjectSearchReplaceCore.previewReplace(
            files: searchFiles,
            query: #"token_(\d+)"#,
            replacement: "session_$1",
            isRegex: true,
            caseSensitive: true,
            globPattern: "*.swift, !Tests/*"
        )
        precondition(replacePreviews.count == 1)
        precondition(replacePreviews[0].matchCount == 1)
        precondition(replacePreviews[0].updatedContent.contains("session_42"))

        // 4. BookmarkAndTodoCore
        let todoFiles: [(path: String, content: String)] = [
            (path: "Sources/Engine.swift", content: "// TODO: optimize loop\n/* HACK: temporary guard */"),
            (path: "scripts/build.py", content: "# FIXME: retry on timeout\nprint('ok')"),
            (path: ".env", content: "# TODO: hidden secret")
        ]
        let todos = BookmarkAndTodoCore.scanTodos(in: todoFiles)
        precondition(todos.count == 3)
        precondition(todos[0].tag == "TODO" && todos[0].message == "optimize loop")
        precondition(todos[1].tag == "HACK" && todos[1].message == "temporary guard")
        precondition(todos[2].tag == "FIXME" && todos[2].filePath == "scripts/build.py")

        // 5. JupyterNotebookCore parse + serialize round-trip
        let notebook = JupyterNotebookDocument(
            languageName: "python",
            cells: [
                NotebookCell(id: "md-1", kind: .markdown, source: "# Demo\nNotes"),
                NotebookCell(id: "code-1", kind: .code, source: "x = 2 + 2\nprint(x)", outputs: ["4\n"], executionCount: 3)
            ]
        )
        let nbData = try JupyterNotebookCore.serialize(notebook)
        let parsedNotebook = try JupyterNotebookCore.parse(data: nbData)
        precondition(parsedNotebook == notebook)
        expectFailure { _ = try JupyterNotebookCore.parse(data: Data("not-json".utf8)) }

        // 6. HexDumpCore formatting + truncation cap
        let hexSample = Data("MZ\u{00}\u{01}Hello 3012 IDE!!Extra".utf8)
        let hexFormatted = HexDumpCore.format(data: hexSample, maxBytes: 16384)
        precondition(!hexFormatted.truncated)
        precondition(hexFormatted.totalBytes == hexSample.count)
        precondition(hexFormatted.rows.count == 2)
        precondition(hexFormatted.rows[0].offsetHex == "00000000")
        precondition(hexFormatted.rows[0].hexBytes.hasPrefix("4d 5a 00 01"))
        precondition(hexFormatted.rows[0].asciiPreview == "MZ..Hello 3012 I")
        precondition(hexFormatted.rows[1].offsetHex == "00000010")
        precondition(hexFormatted.rows[1].asciiPreview == "DE!!Extra")

        let truncatedHex = HexDumpCore.format(data: Data(repeating: 0x41, count: 64), maxBytes: 32)
        precondition(truncatedHex.truncated && truncatedHex.totalBytes == 64 && truncatedHex.rows.count == 2)

        // 7. VimMotionCore motions & edit semantics
        var vimText = "alpha beta\ngamma delta\nepsilon zeta"
        var vimLine = 0
        var vimCol = 0
        var vimMode: VimMode = .normal
        var vimYank = ""
        var vimPending = ""

        func applyVim(_ key: String) -> VimEditOutcome {
            let out = VimMotionCore.processKey(
                key,
                text: vimText,
                line: vimLine,
                column: vimCol,
                mode: vimMode,
                yankBuffer: vimYank,
                pendingOperator: &vimPending
            )
            vimText = out.text
            vimLine = out.cursorLine
            vimCol = out.cursorColumn
            vimMode = out.mode
            vimYank = out.yankBuffer
            return out
        }

        _ = applyVim("j")
        precondition(vimLine == 1 && vimCol == 0)
        _ = applyVim("w")
        precondition(vimLine == 1 && vimCol == 6)
        _ = applyVim("b")
        precondition(vimLine == 1 && vimCol == 0)
        _ = applyVim("k")
        precondition(vimLine == 0 && vimCol == 0)
        _ = applyVim("G")
        precondition(vimLine == 2 && vimCol == 0)
        _ = applyVim("g")
        precondition(vimPending == "g")
        _ = applyVim("g")
        precondition(vimPending.isEmpty && vimLine == 0 && vimCol == 0)
        _ = applyVim("yy")
        precondition(vimYank == "alpha beta")
        _ = applyVim("p")
        precondition(vimText.components(separatedBy: "\n").count == 4 && vimLine == 1)
        _ = applyVim("d")
        precondition(vimPending == "d")
        _ = applyVim("d")
        precondition(vimPending.isEmpty && vimText.components(separatedBy: "\n").count == 3)
        let saveOutcome = applyVim(":w")
        precondition(saveOutcome.requestedSave && saveOutcome.mode == .normal)
    }

    static func testGitProCore() throws {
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
