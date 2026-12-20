import Foundation

@main
enum EditorContinuityTests {
    static let key = String(repeating: "a", count: 64)
    static let otherKey = String(repeating: "b", count: 64)
    static func main() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--restore" {
            let store = EditorContinuityStore(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
            let restored = try store.loadLast()!
            precondition(restored.tabs[0].text == "draft Tiếng Việt 🙂" && restored.tabs[0].baseline == "saved")
            precondition(restored.tabs[0].pinned && restored.tabs[0].cursor == 8)
            precondition(restored.reviews.count == 1)
            precondition(restored.externalReconnectRequired == true)
            print("Fresh process restored draft, baseline, tab metadata and review")
            return
        }
        try choices()
        try diskAndReview()
        try stagedSaves()
        try storeAndRestart()
        try FileProviderSyncTests.run()
        companionScriptSanitization()
        if CommandLine.arguments.count > 1 {
            let support = try String(contentsOfFile: "Tools/vscode-3012-sync/sync_review.js", encoding: .utf8)
            let script = PCSyncCompanionScript.make(port: 30120, suggestedToken: "test-review",
                relayBaseURL: "http://127.0.0.1:1", reviewSupport: support)
            try script.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
        }
        print("Editor continuity passed: restart, baseline conflicts, bounded journals, exact disk/buffer previews, corrupt-file retention and project separation.")
    }
    static func expectFailure(_ action: () throws -> Void) {
        do { try action(); fatalError("Expected a safety rejection") } catch {}
    }
    static func tab(_ text: String, _ baseline: String?) -> EditorDraftTab {
        EditorDraftTab(resource: EditorResource(documentsPath: "Project/main.py", externalURL: nil, bookmark: nil),
            text: text, baseline: baseline, language: "Python", pinned: true, cursor: 8, selection: 2)
    }
    static func choices() throws {
        let clean = EditorRecoveredText.choose(draft: tab("saved", "saved"), disk: "external")
        precondition(clean.text == "external" && !clean.dirty && !clean.needsReview)
        let draft = EditorRecoveredText.choose(draft: tab("draft", "saved"), disk: "saved")
        precondition(draft.text == "draft" && draft.dirty && !draft.needsReview)
        let conflict = EditorRecoveredText.choose(draft: tab("draft", "saved"), disk: "external")
        precondition(conflict.text == "draft" && conflict.needsReview)
        let missing = EditorRecoveredText.choose(draft: tab("", ""), disk: nil)
        precondition(missing.dirty && missing.needsReview)
        precondition(!EditorRecoveredText.choose(draft: tab("draft", "saved"), disk: "draft").dirty)
        let docs = FileManager.default.temporaryDirectory
        expectFailure { _ = try EditorResource.documentsURL("../outside", base: docs) }
        expectFailure { _ = try EditorResource.documentsURL("/outside", base: docs) }
        let rebased = try EditorResource.documentsURL("Project/main.py", base: docs)
        precondition(rebased.path == docs.appendingPathComponent("Project/main.py").path)
    }
    static func stagedSaves() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("source.txt")
        func prepare(_ text: String, _ expected: String?) throws -> TextFileTransaction.PreparedSave {
            try TextFileTransaction.PreparedSave(text, to: url, expected: expected) {
                TextFileTransaction.readSnapshot(at: $0)
            }
        }
        let first = try prepare("Tiếng Việt 🙂", nil)
        defer { first.discard() }
        try first.commit()
        let stale = try prepare("stale", "Tiếng Việt 🙂")
        defer { stale.discard() }
        let fresh = try prepare("latest", "Tiếng Việt 🙂")
        defer { fresh.discard() }
        try fresh.commit()
        expectFailure { try stale.commit() }
        precondition(TextFileTransaction.readSnapshot(at: url) == "latest")
        let pending = try prepare("blocked", "latest")
        defer { pending.discard() }
        try TextFileTransaction.write("extern", to: url)
        expectFailure { try pending.commit() }
        precondition(TextFileTransaction.readSnapshot(at: url) == "extern")
        expectFailure { _ = try prepare("modified", nil) }
        try TextFileTransaction.write("e\u{301}", to: url)
        expectFailure { _ = try prepare("changed", "é") }
        try FileManager.default.removeItem(at: url)
        expectFailure { _ = try prepare("stale", "extern") }
        let other = dir.appendingPathComponent("other.txt")
        try TextFileTransaction.write("protected", to: other)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: other)
        expectFailure { _ = try prepare("stale", "protected") }
        precondition(TextFileTransaction.readSnapshot(at: other) == "protected")
        print("Staged save checks passed")
    }

    static func diskAndReview() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.txt")
        try "old".write(to: file, atomically: true, encoding: .utf8)
        let snapshot = try EditorDiskSnapshot.capture(file)
        let item = EditorSyncReview(source: "PC Sync", operation: .upsert, path: "a.txt",
            incoming: "incoming", disk: snapshot, buffers: [EditorReviewBuffer(path: "a.txt", text: "draft")])
        try item.validate(disk: snapshot, destination: nil, buffers: item.buffers)
        expectFailure { try item.validate(disk: snapshot, destination: nil, buffers: []) }
        try "new".write(to: file, atomically: true, encoding: .utf8)
        let changed = try EditorDiskSnapshot.capture(file)
        expectFailure { try item.validate(disk: changed, destination: nil, buffers: item.buffers) }
        let actual = try String(contentsOf: file, encoding: .utf8)
        precondition(actual == "new")
        let tree = try EditorDiskSnapshot.capture(folder)
        try Data([0, 255, 42]).write(to: folder.appendingPathComponent("binary"))
        let after = try EditorDiskSnapshot.capture(folder)
        precondition(tree != after)
        let binary = try EditorDiskSnapshot.capture(folder.appendingPathComponent("binary"))
        precondition(binary.text == nil && binary.bytes == 3)
        let link = folder.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        expectFailure { _ = try EditorDiskSnapshot.capture(link) }
        expectFailure { _ = try EditorDiskSnapshot.capture(folder) }
        try fm.removeItem(at: link)
        try Data(repeating: 65, count: 1_048_577).write(to: file)
        expectFailure { _ = try EditorDiskSnapshot.capture(file) }
        try fm.removeItem(at: file)
        let gone = try EditorDiskSnapshot.capture(file)
        precondition(gone.missing)
    }
    static func state(key: String = key) -> EditorSessionSnapshot {
        let draft = tab("draft Tiếng Việt 🙂", "saved")
        let disk = EditorDiskSnapshot(entries: [EditorDiskEntry(path: "", kind: .file, data: Data("external".utf8))])
        let review = EditorSyncReview(source: "PC Sync", operation: .upsert, path: "main.py",
            incoming: "remote", disk: disk, buffers: [])
        return EditorSessionSnapshot(key: key, root: EditorResource(documentsPath: "Project", externalURL: nil, bookmark: nil),
            tabs: [draft], activeIndex: 0, reviews: [review], externalReconnectRequired: true)
    }
    static func storeAndRestart() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: directory) }
        let store = EditorContinuityStore(directory: directory)
        try store.save(state())
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--restore", directory.path]
        let output = Pipe()
        child.standardOutput = output
        try child.run()
        child.waitUntilExit()
        precondition(child.terminationStatus == 0)
        try store.save(state(key: otherKey))
        let a = try store.load(key: key)!
        let b = try store.loadLast()!
        precondition(a.key == key && b.key == otherKey)
        var oversized = state()
        oversized.tabs[0].text = String(repeating: "a", count: 1_048_577)
        expectFailure { try store.save(oversized) }
        let preserved = try store.load(key: key)!
        precondition(preserved.tabs[0].text == "draft Tiếng Việt 🙂")
        try Data("damaged journal".utf8).write(to: directory.appendingPathComponent(key + ".json"))
        expectFailure { _ = try store.load(key: key) }
        try store.save(state())
        let damaged = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("damaged-") }
        precondition(damaged.count == 1)
        let raw = try String(contentsOf: damaged[0], encoding: .utf8)
        precondition(raw == "damaged journal")
        let group = DispatchGroup()
        for index in 0..<20 {
            var value = state()
            value.tabs[0].text = "queued \(index)"
            group.enter()
            store.enqueue(value) { error in precondition(error == nil); group.leave() }
        }
        try store.save(state()) // Waits behind all earlier queued writes.
        group.wait()
        let last = try store.loadLast()!
        precondition(last.tabs[0].text == state().tabs[0].text)
        try store.backup(last.reviews[0])
        let backup = try store.latestBackup()!
        precondition(backup == last.reviews[0])
        for _ in 0..<24 {
            var item = last.reviews[0]
            item.id = UUID()
            try store.backup(item)
        }
        let histories = try store.backupSummaries()
        precondition(histories.count == 20)
        expectFailure { _ = try store.loadBackup(backup.id) }
        let retained = try store.loadBackup(histories[0].id)
        precondition(retained.id == histories[0].id)
        expectFailure { _ = try store.load(key: "../outside") }
        try JSONEncoder().encode(state(key: key)).write(to: directory.appendingPathComponent(otherKey + ".json"))
        expectFailure { _ = try store.load(key: otherKey) }
    }

    static func companionScriptSanitization() {
        let maliciousRelayURLs = [
            "https://relay.example.com\nprocess.exit(1)",
            "https://relay.example.com\rconsole.log(1)",
            "https://relay.example.com\u{2028}alert(1)",
            "https://relay.example.com\u{2029}evil()"
        ]
        for badRelay in maliciousRelayURLs {
            let script = PCSyncCompanionScript.make(
                port: 30120,
                suggestedToken: "k3012_test_token\u{2028}bad",
                relayBaseURL: badRelay,
                reviewSupport: "// stub"
            )
            precondition(script.contains(PCSyncCompanionScript.defaultRelayBaseURL))
            precondition(!script.contains("process.exit(1)"))
            precondition(!script.contains("console.log(1)"))
            precondition(!script.contains("alert(1)"))
            precondition(!script.contains("evil()"))
            precondition(!script.contains("\u{2028}") && !script.contains("\u{2029}"))
        }
    }
}
