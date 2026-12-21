import Foundation

@main struct NativeGitChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        func run(_ action: NativeGitAction) async throws -> (NativeGitState, String) {
            print(action)
            return try await NativeGit.shared.run(action, root: root)
        }
        func git(_ args: String...) throws -> String {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", root.path] + args
            p.standardOutput = pipe
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            precondition(p.terminationStatus == 0)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        let file = root.appendingPathComponent("a.txt")
        try "one".write(to: file, atomically: true, encoding: .utf8)
        try Data([0, 1, 2]).write(to: root.appendingPathComponent("b.bin"))
        let initial = try await run(.initialize("", "main", ""))
        precondition(initial.0.files.count == 2)
        _ = try await run(.stage(["a.txt"]))
        try "two".write(to: file, atomically: true, encoding: .utf8)
        let diff = try await run(.diff("a.txt", true))
        precondition(diff.1.contains("+one"))
        let first = try await run(.commit("first"))
        let actual = try git("rev-parse", "HEAD")
        let data = try git("show", "HEAD:a.txt")
        precondition(first.1 == actual && data == "one" && first.0.files.count == 2)
        _ = try await run(.stage([]))
        _ = try await run(.unstage(["b.bin"]))
        let staged = try git("diff", "--cached", "--name-only")
        precondition(staged == "a.txt")
        _ = try await run(.stage([]))
        let second = try await run(.commit("second"))
        precondition(second.0.files.isEmpty && second.0.history[0].parents == [actual])
        _ = try await run(.branch("feature/mobile"))
        try FileManager.default.removeItem(at: file)
        _ = try await run(.stage([]))
        let third = try await run(.commit("remove"))
        let patch = try await run(.show(third.1))
        precondition(patch.1.contains("-two"))
        _ = try await run(.checkout("main"))
        try "three".write(to: file, atomically: true, encoding: .utf8)
        do { _ = try await run(.checkout("feature/mobile")); fatalError("Dirty checkout") } catch {}
        let stash = try await run(.stash)
        precondition(stash.0.files.isEmpty && stash.0.stashes.count == 1)
        let restored = try await run(.restore(stash.0.stashes[0]))
        precondition(restored.0.files.count == 1)
        let text = try String(contentsOf: file, encoding: .utf8)
        precondition(text == "three")
        #if NATIVE_GIT_TESTS
        let bare = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: bare) }
        _ = try git("init", "--bare", "-b", "main", bare.path)
        _ = try git("remote", "add", "origin", bare.absoluteString)
        var candidate = try await run(.status).0
        // The UI accepts GitHub URLs only. The actual test transfer stays local.
        candidate.origin = "https://github.com/example/fixture.git"
        precondition(candidate.canPush)
        let push = try await NativeGit.shared.run(.push, root: root, token: "fixture")
        let pushed = try git("--git-dir=" + bare.path, "rev-parse", "refs/heads/main")
        precondition(pushed == second.1 && push.1 == pushed && push.0.ahead == 0)
        candidate = push.0
        candidate.origin = "https://github.com/example/fixture.git"
        precondition(!candidate.canPush)
        candidate.ahead = 1
        precondition(candidate.canPush)
        candidate.behind = 1
        precondition(!candidate.canPush)
        let repeated = try await NativeGit.shared.run(.push, root: root, token: "fixture")
        precondition(repeated.1.isEmpty && repeated.0.head == pushed && !repeated.0.canPush)
        _ = try await run(.stash)
        _ = try git("push", "origin", "feature/mobile:main")
        let pulled = try await NativeGit.shared.run(.pull, root: root, token: "fixture")
        precondition(pulled.0.head == third.1 && !FileManager.default.fileExists(atPath: file.path))
        print("Bare push, SHA verification and fast-forward passed")
        _ = try git("push", "origin", "feature/mobile:topic/remote")
        _ = try await NativeGit.shared.run(.fetch, root: root, token: "fixture")
        let tracked = try await run(.track("topic/remote"))
        precondition(tracked.0.branch == "topic/remote" && tracked.0.tracking == third.1)
        _ = try await run(.checkout("main"))
        #endif
        _ = try await run(.branch("left"))
        try "left".write(to: file, atomically: true, encoding: .utf8)
        _ = try await run(.stage([]))
        _ = try await run(.commit("left"))
        _ = try await run(.checkout("main"))
        try "right".write(to: file, atomically: true, encoding: .utf8)
        _ = try await run(.stage([]))
        _ = try await run(.commit("right"))
        let conflict = try await run(.merge("refs/heads/left"))
        precondition(conflict.0.merging && conflict.0.files.contains { $0.working == "!" })
        do { _ = try await run(.stage([])); fatalError("conflict markers should block stage") } catch {}
        try "resolved".write(to: file, atomically: true, encoding: .utf8)
        _ = try await run(.stage([]))
        let merge = try await run(.commit("merge"))
        let parents = try git("show", "-s", "--format=%P", "HEAD")
        precondition(!merge.0.merging && parents.split(separator: " ").count == 2)
        try "demo".write(to: root.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        _ = try await run(.stage([".env"]))
        do { _ = try await run(.commit("should fail")); fatalError("Secret Guard failed") }
        catch { precondition(error.localizedDescription.contains("Secret Guard")) }
        _ = try await run(.unstage([".env"]))
        try FileManager.default.removeItem(at: root.appendingPathComponent(".env"))
        try "ignored.txt\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "ignored".write(to: root.appendingPathComponent("ignored.txt"), atomically: true, encoding: .utf8)
        let ignored = try await run(.status)
        precondition(!ignored.0.files.contains { $0.path == "ignored.txt" })
        try FileManager.default.removeItem(at: root.appendingPathComponent("ignored.txt"))
        try FileManager.default.removeItem(at: root.appendingPathComponent(".gitignore"))
        let renamed = root.appendingPathComponent("tên mới.txt")
        try FileManager.default.moveItem(at: file, to: renamed)
        _ = try await run(.stage([]))
        _ = try await run(.commit("rename"))
        let renamedStatus = try git("status", "--porcelain")
        precondition(renamedStatus.isEmpty)
        #if NATIVE_GIT_TESTS
        _ = try git("-c", "user.name=Fixture", "-c", "user.email=fixture@localhost", "switch", "-c", "pc", third.1)
        try "pc edits".write(to: file, atomically: true, encoding: .utf8)
        _ = try git("add", "a.txt")
        _ = try git("-c", "user.name=Fixture", "-c", "user.email=fixture@localhost", "commit", "-m", "PC")
        let pcHead = try git("rev-parse", "HEAD")
        _ = try git("push", "origin", "pc:main")
        _ = try git("switch", "main")
        do { _ = try await NativeGit.shared.run(.push, root: root, token: "fixture"); fatalError("divergence") }
        catch { precondition(error.localizedDescription.contains("Non-fast-forward")) }
        let remoteHead = try git("--git-dir=" + bare.path, "rev-parse", "refs/heads/main")
        precondition(pcHead == remoteHead && FileManager.default.fileExists(atPath: renamed.path))
        print("Diverged push blocked; both histories intact")
        #endif
        _ = try git("fsck", "--full")
        print("Native Git + Git CLI passed")
        if CommandLine.arguments.contains("--network") {
            let remote = root.appendingPathComponent("example")
            let state = try await NativeGit.shared.run(.clone("octocat/Hello-World", nil), root: remote)
            let after = try await NativeGit.shared.run(.fetch, root: remote)
            precondition(state.0.head.count == 40 && after.0.tracking == after.0.head)
            let migrated = root.appendingPathComponent("snapshot")
            try FileManager.default.createDirectory(at: migrated, withIntermediateDirectories: false)
            let userFile = migrated.appendingPathComponent("README")
            try "local edits".write(to: userFile, atomically: true, encoding: .utf8)
            let migration = try await NativeGit.shared.run(.initialize("octocat/Hello-World", state.0.branch, state.0.head), root: migrated)
            let retained = try String(contentsOf: userFile, encoding: .utf8)
            precondition(retained == "local edits" && migration.0.head == state.0.head && !migration.0.files.isEmpty)
            print("Public HTTPS clone, fetch and non-destructive migration passed")
        }
    }
}
