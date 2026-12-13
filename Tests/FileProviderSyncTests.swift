import Foundation

enum FileProviderSyncTests {
    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let local = root.appendingPathComponent("local/code.py")
        let source = root.appendingPathComponent("provider/code.py")
        let store = EditorContinuityStore(directory: root.appendingPathComponent("Backups"))
        let id = UUID()
        func write(_ text: String, _ url: URL) throws { try TextFileTransaction.write(text, to: url) }
        func expectFailure(line: UInt = #line, _ action: () throws -> Void) {
            do { try action(); fatalError("Expected Files sync rejection at test line \(line)") } catch {}
        }
        func preview(_ buffer: String? = nil) throws -> FileProviderPreview {
            try FileProviderSyncCore.preview(linkID: id, local: local, external: source, buffer: buffer)
        }
        try write("local Tiếng Việt 🙂", local)
        try write("source", source)
        let initial = try preview("local Tiếng Việt 🙂")
        try write("change", source)
        expectFailure { try FileProviderSyncCore.apply(initial, direction: .send, local: local, external: source, buffer: initial.buffer, backups: store) }
        precondition(tryText(source) == "change")
        let fresh = try preview("local Tiếng Việt 🙂")
        expectFailure { try FileProviderSyncCore.apply(fresh, direction: .send, local: local, external: source, buffer: "new draft", backups: store) }
        try write("disk changed", local)
        expectFailure { try FileProviderSyncCore.apply(fresh, direction: .send, local: local, external: source, buffer: fresh.buffer, backups: store) }
        let unsaved = try preview("draft")
        expectFailure { try FileProviderSyncCore.apply(unsaved, direction: .send, local: local, external: source, buffer: "draft", backups: store) }
        // Receiving saves the current draft in backups before replacing it.
        try FileProviderSyncCore.apply(unsaved, direction: .receive, local: local, external: source, buffer: "draft", backups: store)
        precondition(tryText(local) == "change")
        let histories = try store.backupSummaries()
        precondition(histories.count == 2)
        let backups = try histories.map { try store.loadBackup($0.id) }
        precondition(backups.contains { $0.disk.text == "disk changed" && $0.buffers.first?.text == "draft" })
        precondition(backups.contains { $0.disk.text == "change" })
        try write("print('🙂')", local)
        let sending = try preview()
        try FileProviderSyncCore.apply(sending, direction: .send, local: local, external: source, buffer: nil, backups: store)
        precondition(tryText(source) == "print('🙂')")
        // A successful apply cannot be repeated with the old preview.
        expectFailure { try FileProviderSyncCore.apply(sending, direction: .send, local: local, external: source, buffer: nil, backups: store) }
        let old = try preview()
        try fm.removeItem(at: source)
        expectFailure { try FileProviderSyncCore.apply(old, direction: .send, local: local, external: source, buffer: nil, backups: store) }
        let deleted = try preview()
        try FileProviderSyncCore.apply(deleted, direction: .receive, local: local, external: source, buffer: nil, backups: store)
        precondition(!fm.fileExists(atPath: local.path))
        try write("source delete me", source)
        let localDeleted = try preview()
        try FileProviderSyncCore.apply(localDeleted, direction: .send, local: local, external: source, buffer: nil, backups: store)
        precondition(!fm.fileExists(atPath: source.path))
        try write("new", local)
        let nested = root.appendingPathComponent("provider/new/deep/file.py")
        let create = try FileProviderSyncCore.preview(linkID: id, local: local, external: nested, buffer: nil)
        try FileProviderSyncCore.apply(create, direction: .send, local: local, external: nested, buffer: nil, backups: store)
        precondition(tryText(nested) == "new")
        expectFailure { _ = try FileProviderSyncCore.preview(linkID: id, local: local, external: local, buffer: nil) }
        try Data([0, 255]).write(to: source)
        expectFailure { _ = try preview() }
        try Data(repeating: 65, count: 1_048_577).write(to: source)
        expectFailure { _ = try preview() }
        try fm.removeItem(at: source)
        try fm.createSymbolicLink(at: source, withDestinationURL: nested)
        expectFailure { _ = try preview() }
        try fm.removeItem(at: source)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        expectFailure { _ = try preview() }
        try fm.removeItem(at: source)
        try write("original", source)
        let wrongTarget = root.appendingPathComponent("other.py")
        try write("original", wrongTarget)
        let bound = try preview()
        expectFailure { try FileProviderSyncCore.apply(bound, direction: .send, local: local, external: wrongTarget, buffer: nil, backups: store) }
        let badDirectory = root.appendingPathComponent("not-a-backup-directory")
        try write("file", badDirectory)
        let failingStore = EditorContinuityStore(directory: badDirectory)
        expectFailure { try FileProviderSyncCore.apply(bound, direction: .send, local: local, external: source, buffer: nil, backups: failingStore) }
        precondition(tryText(source) == "original")
        expectFailure {
            try FileProviderSyncCore.apply(bound, direction: .send, local: local, external: source, buffer: nil, backups: store) {
                throw EditorContinuityFailure.stale // Cancelled/deadline elapsed during backups.
            }
        }
        precondition(tryText(source) == "original")
        expectFailure {
            try FileProviderSyncCore.apply(bound, direction: .send, local: local, external: source, buffer: nil, backups: store) {
                try write("changed during backup", source)
            }
        }
        precondition(tryText(source) == "changed during backup")
        // Swift String equality normalizes Unicode; file/buffer safety must compare bytes.
        try write("\u{00e9}", local)
        try write("e\u{0301}", source)
        let unicode = try preview("\u{00e9}")
        precondition(!unicode.identical)
        precondition(FileProviderPreview.sameBuffer("\u{00e9}", "e\u{0301}") == false)
        expectFailure { try FileProviderSyncCore.apply(unicode, direction: .send, local: local, external: source, buffer: "e\u{0301}", backups: store) }
        // Link metadata survives a journal restart; no preview/permission success is presumed.
        var state = EditorContinuityTests.state()
        let resource = EditorResource(documentsPath: nil, externalURL: source.absoluteString, bookmark: Data([1, 2, 3]))
        state.fileProviderLinks = [FileProviderLink(local: state.tabs[0].resource, source: resource, relativePath: "nested/code.py")]
        let journal = EditorContinuityStore(directory: root.appendingPathComponent("Journal"))
        try journal.save(state)
        let reloaded = try journal.loadLast()!
        precondition(reloaded.fileProviderLinks == state.fileProviderLinks)
        #if canImport(Darwin)
        let parent = source.deletingLastPathComponent()
        let mode = try fm.attributesOfItem(atPath: parent.path)[.posixPermissions]!
        do {
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: parent.path)
            defer { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: parent.path) }
            expectFailure { _ = try preview() } // EACCES is not a deleted source.
        }
        try coordinatedCases(root: root, store: store)
        #endif
        print("Files sync passed: exact two-sided stale checks, buffer safety, direction, delete/create, binary/symlink/limits, failed-backup preservation and durable links.")
    }

    private static func tryText(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "<unreadable>" }

    #if canImport(Darwin)
    private static func coordinatedCases(root: URL, store: EditorContinuityStore) throws {
        let local = root.appendingPathComponent("native-local/a.py")
        let external = root.appendingPathComponent("native-provider/deep/a.py")
        try TextFileTransaction.write("native local", to: local)
        try FileManager.default.createDirectory(at: external.deletingLastPathComponent().deletingLastPathComponent(), withIntermediateDirectories: true)
        let id = UUID()
        let create = try FileProviderSyncIO.preview(linkID: id, local: local, external: external, buffer: nil)
        try FileProviderSyncIO.apply(create, direction: .send, local: local, external: external, buffer: nil, backups: store)
        precondition(tryText(external) == "native local")
        try TextFileTransaction.write("provider update", to: external)
        let received = try FileProviderSyncIO.preview(linkID: id, local: local, external: external, buffer: nil)
        try FileProviderSyncIO.apply(received, direction: .receive, local: local, external: external, buffer: nil, backups: store)
        precondition(tryText(local) == "provider update")
        try FileManager.default.removeItem(at: external)
        let removed = try FileProviderSyncIO.preview(linkID: id, local: local, external: external, buffer: nil)
        try FileProviderSyncIO.apply(removed, direction: .receive, local: local, external: external, buffer: nil, backups: store)
        precondition(!FileManager.default.fileExists(atPath: local.path))
        print("Native NSFileCoordinator passed: create nested source, receive and missing-source deletion.")
    }
    #endif
}
