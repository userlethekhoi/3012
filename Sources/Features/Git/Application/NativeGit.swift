import Foundation
import libgit2

struct NativeGitFile: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let staged: String?
    let working: String?
}

struct NativeGitLog: Identifiable, Sendable {
    let id: String
    let parents: [String]
    let title: String
    let author: String
    let date: Date
    let refs: [String]
}

struct NativeGitState: Sendable {
    var branch = ""
    var head = ""
    var origin = ""
    var tracking = ""
    var ahead = 0
    var behind = 0
    var files: [NativeGitFile] = []
    var history: [NativeGitLog] = []
    var branches: [String] = []
    var stashes: [String] = []
    var remoteBranches: [String] = []
    var merging = false

    var canPush: Bool {
        !origin.isEmpty && origin != "Unsupported origin" && !head.isEmpty && !merging &&
            behind == 0 && (tracking.isEmpty || ahead > 0)
    }
}

enum NativeGitAction: Sendable {
    case status, initialize(String, String, String), clone(String, String?)
    case stage([String]), unstage([String]), commit(String), remote(String)
    case diff(String, Bool), show(String), branch(String), checkout(String)
    case fetch, pull, push, stash, restore(String), merge(String), track(String)
}

struct NativeGitFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private func str(_ ptr: UnsafePointer<CChar>?) -> String {
    ptr.map { String(cString: $0) } ?? ""
}

private func oidText(_ ptr: UnsafePointer<git_oid>?) -> String {
    guard let ptr else { return "" }
    var buf = [CChar](repeating: 0, count: 65)
    git_oid_tostr(&buf, buf.count, ptr)
    return String(cString: buf)
}

private func checkGit(_ result: Int32) throws {
    if result < 0 {
        let reason = str(git_error_last()?.pointee.message)
        throw NativeGitFailure(reason.isEmpty ? "Git (\(result))" : reason)
    }
}

private final class GitTransfer {
    let token: String
    let url: String
    var attempted = false
    var rejection: String?
    init(_ token: String, _ url: String) { self.token = token; self.url = url }

    func callbacks() throws -> git_remote_callbacks {
        var cb = git_remote_callbacks()
        try checkGit(git_remote_init_callbacks(&cb, 1))
        cb.payload = Unmanaged.passUnretained(self).toOpaque()
        cb.credentials = { out, url, _, types, payload in
            guard let payload else { return -1 }
            let transfer = Unmanaged<GitTransfer>.fromOpaque(payload).takeUnretainedValue()
            guard !transfer.attempted, !transfer.token.isEmpty, str(url) == transfer.url,
                  types & GIT_CREDENTIAL_USERPASS_PLAINTEXT.rawValue != 0 else { return -1 }
            transfer.attempted = true
            return git_credential_userpass_plaintext_new(out, "x-access-token", transfer.token)
        }
        cb.transfer_progress = { stats, _ in
            guard let stats, stats.pointee.received_bytes <= 250_000_000, !Task.isCancelled else { return -1 }
            return 0
        }
        cb.push_update_reference = { _, status, payload in
            if let payload, let status {
                Unmanaged<GitTransfer>.fromOpaque(payload).takeUnretainedValue().rejection = str(status)
            }
            return 0
        }
        return cb
    }
}

// Every libgit2 handle stays inside one synchronous actor operation.
actor NativeGit {
    static let shared = NativeGit()
    private init() { _ = git_libgit2_init() }

    nonisolated static func exists(_ root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
    }

    nonisolated static func github(_ raw: String) throws -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://github.com/", "git@github.com:"] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        if value.hasSuffix(".git") { value.removeLast(4) }
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ part in
            !part.isEmpty && part.count <= 100 && part != "." && part != ".." &&
            part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) }
        }) else { throw NativeGitFailure("GitHub: owner/repo") }
        return "https://github.com/\(value).git"
    }

    func run(_ action: NativeGitAction, root: URL, token: String = "", name: String = "3012",
             email: String = "3012@localhost") throws -> (NativeGitState, String) {
        switch action {
        case .initialize(let origin, let branch, let base):
            try initialize(root, origin, branch, base, token)
        case .clone(let origin, let branch):
            try clone(root, origin, branch, token)
        default: break
        }
        let dot = root.appendingPathComponent(".git")
        let values = try dot.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw NativeGitFailure("Unsupported .git") }
        var handle: OpaquePointer?
        try checkGit(git_repository_open_ext(&handle, root.path, GIT_REPOSITORY_OPEN_NO_SEARCH.rawValue, nil))
        guard let repo = handle else { throw NativeGitFailure("Git") }
        defer { git_repository_free(repo) }
        guard URL(fileURLWithPath: str(git_repository_workdir(repo))).resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path else {
            throw NativeGitFailure("Unexpected Git worktree")
        }
        var result = ""
        switch action {
        case .initialize, .clone, .status: break
        case .stage(let paths): try stage(repo, paths, false)
        case .unstage(let paths): try stage(repo, paths, true)
        case .commit(let message): result = try commit(repo, message, name, email)
        case .remote(let raw):
            let url = try Self.github(raw)
            guard originURL(repo).isEmpty else { throw NativeGitFailure("origin already exists") }
            try addOrigin(repo, url)
        case .diff(let path, let cached): result = try diff(repo, path, cached, nil)
        case .show(let sha): result = try diff(repo, nil, false, sha)
        case .branch(let branch): try checkout(repo, branch, create: true)
        case .checkout(let branch): try checkout(repo, branch, create: false)
        case .merge(let source): try merge(repo, source)
        case .track(let branch): try track(repo, branch)
        case .fetch: try fetch(repo, token)
        case .pull: try pull(repo, token)
        case .push: result = try push(repo, token)
        case .stash:
            var id = git_oid()
            let sig = try signature(name, email)
            defer { git_signature_free(sig) }
            try checkGit(git_stash_save(&id, repo, sig, "3012", GIT_STASH_DEFAULT.rawValue))
        case .restore(let sha):
            guard try files(repo).isEmpty, try stashList(repo).first == sha else { throw NativeGitFailure("Check working tree and stash") }
            try checkGit(git_stash_apply(repo, 0, nil))
        }
        return (try state(repo), result)
    }

    private func headName(_ repo: OpaquePointer) throws -> String {
        var ref: OpaquePointer?
        try checkGit(git_reference_lookup(&ref, repo, "HEAD"))
        defer { git_reference_free(ref) }
        let target = str(git_reference_symbolic_target(ref))
        guard target.hasPrefix("refs/heads/") else { throw NativeGitFailure("Detached HEAD") }
        return String(target.dropFirst(11))
    }

    private func oid(_ repo: OpaquePointer, _ ref: String = "HEAD") throws -> git_oid? {
        var id = git_oid()
        let rc = git_reference_name_to_id(&id, repo, ref)
        if rc == GIT_ENOTFOUND.rawValue || rc == GIT_EUNBORNBRANCH.rawValue { return nil }
        try checkGit(rc)
        return id
    }

    private func files(_ repo: OpaquePointer) throws -> [NativeGitFile] {
        var options = git_status_options()
        try checkGit(git_status_options_init(&options, 1))
        options.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue
        var list: OpaquePointer?
        try checkGit(git_status_list_new(&list, repo, &options))
        defer { git_status_list_free(list) }
        var changes = [NativeGitFile]()
        for i in 0..<git_status_list_entrycount(list) {
            guard let e = git_status_byindex(list, i)?.pointee else { continue }
            let path = str(e.index_to_workdir?.pointee.new_file.path ?? e.head_to_index?.pointee.new_file.path)
            guard !path.isEmpty else { continue }
            let flags = e.status.rawValue
            func has(_ flag: git_status_t) -> Bool { flags & flag.rawValue != 0 }
            let index = has(GIT_STATUS_INDEX_NEW) ? "A" : has(GIT_STATUS_INDEX_DELETED) ? "D" : e.head_to_index != nil ? "M" : nil
            let work = has(GIT_STATUS_CONFLICTED) ? "!" : has(GIT_STATUS_WT_NEW) ? "?" : has(GIT_STATUS_WT_DELETED) ? "D" : e.index_to_workdir != nil ? "M" : nil
            changes.append(.init(path: path, staged: index, working: work))
        }
        return changes
    }

    private func state(_ repo: OpaquePointer) throws -> NativeGitState {
        var s = NativeGitState()
        s.branch = try headName(repo)
        s.merging = git_repository_state(repo) == GIT_REPOSITORY_STATE_MERGE.rawValue
        s.origin = originURL(repo)
        s.files = try files(repo)
        s.stashes = try stashList(repo)
        var labels = [String: [String]]()
        var refs = git_strarray()
        try checkGit(git_reference_list(&refs, repo))
        defer { git_strarray_dispose(&refs) }
        for i in 0..<refs.count {
            let name = str(refs.strings[i])
            var ref: OpaquePointer?
            try checkGit(git_reference_lookup(&ref, repo, name))
            defer { git_reference_free(ref) }
            let short = str(git_reference_shorthand(ref))
            if git_reference_is_branch(ref) == 1 { s.branches.append(short) }
            if name.hasPrefix("refs/remotes/origin/"), name != "refs/remotes/origin/HEAD" {
                s.remoteBranches.append(String(name.dropFirst("refs/remotes/origin/".count)))
            }
            labels[oidText(git_reference_target(ref)), default: []].append(short)
        }
        guard var head = try oid(repo) else { return s }
        s.head = oidText(&head)
        if var remote = try oid(repo, "refs/remotes/origin/" + s.branch) {
            s.tracking = oidText(&remote)
            try checkGit(git_graph_ahead_behind(&s.ahead, &s.behind, repo, &head, &remote))
        }
        var walk: OpaquePointer?
        try checkGit(git_revwalk_new(&walk, repo))
        defer { git_revwalk_free(walk) }
        try checkGit(git_revwalk_sorting(walk, GIT_SORT_TOPOLOGICAL.rawValue | GIT_SORT_TIME.rawValue))
        try checkGit(git_revwalk_push_head(walk))
        try checkGit(git_revwalk_push_glob(walk, "refs/heads/*"))
        try checkGit(git_revwalk_push_glob(walk, "refs/remotes/origin/*"))
        var id = git_oid()
        while s.history.count < 100 && git_revwalk_next(&id, walk) == 0 {
            var c: OpaquePointer?
            try checkGit(git_commit_lookup(&c, repo, &id))
            defer { git_commit_free(c) }
            let sha = oidText(&id)
            let parents = (0..<git_commit_parentcount(c)).map { oidText(git_commit_parent_id(c, $0)) }
            s.history.append(.init(id: sha, parents: parents, title: str(git_commit_summary(c)),
                author: str(git_commit_author(c)?.pointee.name), date: Date(timeIntervalSince1970: Double(git_commit_time(c))),
                refs: labels[sha] ?? []))
        }
        return s
    }

    private func stashList(_ repo: OpaquePointer) throws -> [String] {
        var ids: [String] = []
        try withUnsafeMutablePointer(to: &ids) { pointer in
            try checkGit(git_stash_foreach(repo, { _, _, oid, payload in
                payload?.assumingMemoryBound(to: [String].self).pointee.append(oidText(oid))
                return 0
            }, UnsafeMutableRawPointer(pointer)))
        }
        return ids
    }

    private func stage(_ repo: OpaquePointer, _ paths: [String], _ undo: Bool) throws {
        var index: OpaquePointer?
        try checkGit(git_repository_index(&index, repo))
        defer { git_index_free(index) }
        var prior: OpaquePointer?
        defer { git_index_free(prior) }
        if undo, var id = try oid(repo) {
            var tree: OpaquePointer?
            try treeOfCommit(&tree, repo, &id)
            defer { git_tree_free(tree) }
            try checkGit(git_index_new(&prior))
            try checkGit(git_index_read_tree(prior, tree))
        }
        let changes = try files(repo)
        let selected = Set(paths)
        let targets = changes.filter { (selected.isEmpty || selected.contains($0.path)) && (undo ? $0.staged : $0.working) != nil }
        guard !targets.isEmpty, selected.isEmpty || targets.count == selected.count else { throw NativeGitFailure("No matching changes") }
        for item in targets {
            let path = item.path
            if undo {
                if let prior, let entry = git_index_get_bypath(prior, path, 0) {
                    try checkGit(git_index_add(index, entry))
                } else { try checkGit(git_index_remove_bypath(index, path)) }
            } else if item.working == "D" {
                try checkGit(git_index_remove_bypath(index, path))
            } else {
                try checkGit(git_index_add_bypath(index, path))
                if item.working == "!", let entry = git_index_get_bypath(index, path, 0) {
                    var id = entry.pointee.id
                    var blob: OpaquePointer?
                    try checkGit(git_blob_lookup(&blob, repo, &id))
                    defer { git_blob_free(blob) }
                    guard git_blob_is_binary(blob) == 0, git_blob_rawsize(blob) < 2_000_000 else {
                        throw NativeGitFailure("Manual merge required · " + path)
                    }
                    if let bytes = git_blob_rawcontent(blob) {
                        let text = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(git_blob_rawsize(blob))), as: UTF8.self)
                        if text.contains("<<<<<<< ") || text.contains(">>>>>>> ") {
                            throw NativeGitFailure("Resolve conflict · " + path)
                        }
                    }
                }
            }
        }
        try checkGit(git_index_write(index))
    }

    private func treeOfCommit(_ tree: inout OpaquePointer?, _ repo: OpaquePointer, _ id: inout git_oid) throws {
        var c: OpaquePointer?
        try checkGit(git_commit_lookup(&c, repo, &id))
        defer { git_commit_free(c) }
        try checkGit(git_commit_tree(&tree, c))
    }

    private func signature(_ name: String, _ email: String) throws -> UnsafeMutablePointer<git_signature>? {
        var sig: UnsafeMutablePointer<git_signature>?
        try checkGit(git_signature_now(&sig, name, email))
        return sig
    }

    private func commit(_ repo: OpaquePointer, _ message: String, _ name: String, _ email: String) throws -> String {
        let merging = git_repository_state(repo) == GIT_REPOSITORY_STATE_MERGE.rawValue
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              merging || git_repository_state(repo) == 0 else { throw NativeGitFailure("Check commit message and repository state") }
        var index: OpaquePointer?
        try checkGit(git_repository_index(&index, repo))
        defer { git_index_free(index) }
        let staged = try files(repo).contains { $0.staged != nil }
        guard git_index_has_conflicts(index) == 0, staged || merging else {
            throw NativeGitFailure("Stage changes before committing")
        }
        var treeID = git_oid(), id = git_oid()
        try checkGit(git_index_write_tree(&treeID, index))
        var tree: OpaquePointer?
        try checkGit(git_tree_lookup(&tree, repo, &treeID))
        defer { git_tree_free(tree) }
        var parent: OpaquePointer?
        if var head = try oid(repo) { try checkGit(git_commit_lookup(&parent, repo, &head)) }
        defer { git_commit_free(parent) }
        let sig = try signature(name, email)
        defer { git_signature_free(sig) }
        try scanChanges(repo, parent, tree)
        var parents: [OpaquePointer?] = parent == nil ? [] : [parent]
        var incoming: OpaquePointer?
        defer { git_commit_free(incoming) }
        if merging {
            let url = URL(fileURLWithPath: str(git_repository_path(repo))).appendingPathComponent("MERGE_HEAD")
            let sha = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            guard sha.count == 40, sha.allSatisfy({ $0.isHexDigit }) else { throw NativeGitFailure("Invalid MERGE_HEAD") }
            var oid = git_oid()
            try checkGit(git_oid_fromstr(&oid, sha))
            try checkGit(git_commit_lookup(&incoming, repo, &oid))
            parents.append(incoming)
        }
        let count = parents.count
        try checkGit(git_commit_create(&id, repo, "HEAD", sig, sig, nil, message, tree, count, &parents))
        if merging { try checkGit(git_repository_state_cleanup(repo)) }
        return oidText(&id)
    }

    // Inspect the exact Git objects being sent, even if the editor has changed since staging.
    private func scanChanges(_ repo: OpaquePointer, _ parent: OpaquePointer?, _ tree: OpaquePointer?) throws {
        var before: OpaquePointer?, diff: OpaquePointer?
        defer { git_tree_free(before); git_diff_free(diff) }
        if let parent { try checkGit(git_commit_tree(&before, parent)) }
        try checkGit(git_diff_tree_to_tree(&diff, repo, before, tree, nil))
        for i in 0..<git_diff_num_deltas(diff) {
            guard let entry = git_diff_get_delta(diff, i)?.pointee else { throw NativeGitFailure("Missing delta") }
            if entry.status == GIT_DELTA_DELETED { continue }
            let path = str(entry.new_file.path)
            if AgentContextSecretGuard.isSensitivePath(path) { throw NativeGitFailure("Secret Guard · " + path) }
            var id = entry.new_file.id
            var blob: OpaquePointer?
            try checkGit(git_blob_lookup(&blob, repo, &id))
            defer { git_blob_free(blob) }
            if git_blob_is_binary(blob) == 1 { continue }
            guard git_blob_rawsize(blob) <= 2_000_000 else { throw NativeGitFailure("Secret Guard · >2 MB · " + path) }
            if git_blob_rawsize(blob) == 0 { continue }
            guard let bytes = git_blob_rawcontent(blob),
                  let text = String(data: Data(bytes: bytes, count: Int(git_blob_rawsize(blob))), encoding: .utf8),
                  PreCommitSecretScanner.scanFiles([(relativePath: path, content: text)], maxFindings: 1).isEmpty else {
                throw NativeGitFailure("Secret Guard · " + path)
            }
        }
    }

    private func scanOutgoing(_ repo: OpaquePointer) throws {
        var walk: OpaquePointer?
        try checkGit(git_revwalk_new(&walk, repo))
        defer { git_revwalk_free(walk) }
        try checkGit(git_revwalk_push_head(walk))
        try checkGit(git_revwalk_hide_glob(walk, "refs/remotes/origin/*"))
        var id = git_oid()
        while true {
            let rc = git_revwalk_next(&id, walk)
            if rc == GIT_ITEROVER.rawValue { break }
            try checkGit(rc)
            var c: OpaquePointer?, parent: OpaquePointer?, tree: OpaquePointer?
            defer { git_commit_free(c); git_commit_free(parent); git_tree_free(tree) }
            try checkGit(git_commit_lookup(&c, repo, &id))
            if git_commit_parentcount(c) > 0 { try checkGit(git_commit_parent(&parent, c, 0)) }
            try checkGit(git_commit_tree(&tree, c))
            try scanChanges(repo, parent, tree)
        }
    }

    private func diff(_ repo: OpaquePointer, _ path: String?, _ cached: Bool, _ sha: String?) throws -> String {
        var old: OpaquePointer?, new: OpaquePointer?, delta: OpaquePointer?
        defer { git_tree_free(old); git_tree_free(new); git_diff_free(delta) }
        var opts = git_diff_options()
        try checkGit(git_diff_options_init(&opts, 1))
        opts.max_size = 2_000_000
        opts.flags = GIT_DIFF_INCLUDE_UNTRACKED.rawValue | GIT_DIFF_SHOW_UNTRACKED_CONTENT.rawValue | GIT_DIFF_DISABLE_PATHSPEC_MATCH.rawValue
        let name = path.flatMap { strdup($0) }
        defer { free(name) }
        var pointer = name
        try withUnsafeMutablePointer(to: &pointer) { ptr in
            if path != nil { opts.pathspec = git_strarray(strings: ptr, count: 1) }
            if let sha {
                var id = git_oid()
                try checkGit(git_oid_fromstr(&id, sha))
                var c: OpaquePointer?
                try checkGit(git_commit_lookup(&c, repo, &id))
                defer { git_commit_free(c) }
                try checkGit(git_commit_tree(&new, c))
                if let parent = git_commit_parent_id(c, 0) {
                    var p = parent.pointee
                    try treeOfCommit(&old, repo, &p)
                }
                try checkGit(git_diff_tree_to_tree(&delta, repo, old, new, &opts))
            } else if cached {
                if var id = try oid(repo) { try treeOfCommit(&old, repo, &id) }
                try checkGit(git_diff_tree_to_index(&delta, repo, old, nil, &opts))
            } else {
                try checkGit(git_diff_index_to_workdir(&delta, repo, nil, &opts))
            }
        }
        var output = ""
        for i in 0..<git_diff_num_deltas(delta) {
            if output.utf8.count > 300_000 { output += "\n…"; break }
            var patch: OpaquePointer?
            try checkGit(git_patch_from_diff(&patch, delta, i))
            defer { git_patch_free(patch) }
            var buffer = git_buf()
            defer { git_buf_dispose(&buffer) }
            if let patch {
                try checkGit(git_patch_to_buf(&buffer, patch))
                output += String(str(buffer.ptr).prefix(300_000))
                if buffer.size > 300_000 { output += "\n…" }
            } else { output += str(git_diff_get_delta(delta, i)?.pointee.new_file.path) + " · binary\n" }
        }
        return output
    }

    private func checkout(_ repo: OpaquePointer, _ branch: String, create: Bool) throws {
        guard try files(repo).isEmpty, git_repository_state(repo) == 0 else { throw NativeGitFailure("Commit or stash first") }
        var ref: OpaquePointer?, c: OpaquePointer?
        defer { git_reference_free(ref); git_commit_free(c) }
        let target = "refs/heads/" + branch
        let source = create ? "HEAD" : target
        guard var id = try oid(repo, source) else { throw NativeGitFailure("Missing branch or first commit") }
        try checkGit(git_commit_lookup(&c, repo, &id))
        if create {
            try checkGit(git_branch_create(&ref, repo, branch, c, 0))
        } else {
            try safeCheckout(repo, c)
        }
        try checkGit(git_repository_set_head(repo, target))
    }

    private func track(_ repo: OpaquePointer, _ branch: String) throws {
        guard try files(repo).isEmpty, git_repository_state(repo) == 0,
              var target = try oid(repo, "refs/remotes/origin/" + branch) else { throw NativeGitFailure("Check working tree and branch") }
        var c: OpaquePointer?, ref: OpaquePointer?
        defer { git_reference_free(ref); git_commit_free(c) }
        try checkGit(git_commit_lookup(&c, repo, &target))
        try checkGit(git_branch_create(&ref, repo, branch, c, 0))
        try checkGit(git_branch_set_upstream(ref, "origin/" + branch))
        try safeCheckout(repo, c)
        try checkGit(git_repository_set_head(repo, "refs/heads/" + branch))
    }

    private func merge(_ repo: OpaquePointer, _ source: String) throws {
        guard try files(repo).isEmpty, git_repository_state(repo) == 0,
              source.hasPrefix("refs/heads/") || source.hasPrefix("refs/remotes/origin/"),
              var target = try oid(repo, source), var head = try oid(repo) else {
            throw NativeGitFailure("Check branch · Commit or stash first")
        }
        if oidText(&head) == oidText(&target) || git_graph_descendant_of(repo, &head, &target) == 1 { return }
        var annotated: OpaquePointer?
        try checkGit(git_annotated_commit_lookup(&annotated, repo, &target))
        defer { git_annotated_commit_free(annotated) }
        var options = git_checkout_options()
        try checkGit(git_checkout_options_init(&options, 1))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue | GIT_CHECKOUT_DONT_OVERWRITE_IGNORED.rawValue | GIT_CHECKOUT_ALLOW_CONFLICTS.rawValue
        try checkGit(git_merge(repo, &annotated, 1, nil, &options))
    }

    private func safeCheckout(_ repo: OpaquePointer, _ c: OpaquePointer?) throws {
        var opts = git_checkout_options()
        try checkGit(git_checkout_options_init(&opts, 1))
        opts.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue | GIT_CHECKOUT_DONT_OVERWRITE_IGNORED.rawValue
        try checkGit(git_checkout_tree(repo, c, &opts))
    }

    private func originURL(_ repo: OpaquePointer) -> String {
        var remote: OpaquePointer?
        guard git_remote_lookup(&remote, repo, "origin") == 0 else { return "" }
        defer { git_remote_free(remote) }
        let raw = str(git_remote_url(remote))
        return (try? Self.github(raw)) ?? "Unsupported origin"
    }

    private func addOrigin(_ repo: OpaquePointer, _ url: String) throws {
        var remote: OpaquePointer?
        try checkGit(git_remote_create(&remote, repo, "origin", url))
        git_remote_free(remote)
    }

    private func transfer(_ repo: OpaquePointer, _ token: String, pushBranch: String? = nil) throws {
        var remote: OpaquePointer?
        try checkGit(git_remote_lookup(&remote, repo, "origin"))
        defer { git_remote_free(remote) }
        let raw = str(git_remote_url(remote))
        #if NATIVE_GIT_TESTS
        let localFixture = raw.hasPrefix("file:///tmp/") && token == "fixture"
        #else
        let localFixture = false
        #endif
        guard localFixture || ((try? Self.github(raw)) == raw && git_remote_pushurl(remote) == nil) else {
            throw NativeGitFailure("Use HTTPS github.com origin")
        }
        let context = GitTransfer(token, raw)
        defer { withExtendedLifetime(context) {} }
        let spec = pushBranch.map { "refs/heads/\($0):refs/heads/\($0)" } ?? "+refs/heads/*:refs/remotes/origin/*"
        var pointer = strdup(spec)
        defer { free(pointer) }
        try withUnsafeMutablePointer(to: &pointer) { ptr in
            var specs = git_strarray(strings: ptr, count: 1)
            if pushBranch != nil {
                var opts = git_push_options()
                try checkGit(git_push_options_init(&opts, 1))
                opts.callbacks = try context.callbacks()
                opts.follow_redirects = GIT_REMOTE_REDIRECT_NONE
                try checkGit(git_remote_push(remote, &specs, &opts))
                if let rejection = context.rejection { throw NativeGitFailure(rejection) }
            } else {
                var opts = git_fetch_options()
                try checkGit(git_fetch_options_init(&opts, 1))
                opts.callbacks = try context.callbacks()
                opts.follow_redirects = GIT_REMOTE_REDIRECT_NONE
                opts.prune = GIT_FETCH_PRUNE
                try checkGit(git_remote_fetch(remote, &specs, &opts, nil))
            }
        }
    }

    private func fetch(_ repo: OpaquePointer, _ token: String) throws { try transfer(repo, token) }

    private func push(_ repo: OpaquePointer, _ token: String) throws -> String {
        guard git_repository_state(repo) == 0 else { throw NativeGitFailure("Finish merge before push") }
        let branch = try headName(repo)
        guard var id = try oid(repo), !token.isEmpty else { throw NativeGitFailure("GitHub login and commit required") }
        let expected = oidText(&id)
        try fetch(repo, token)
        if var upstream = try oid(repo, "refs/remotes/origin/" + branch) {
            // No transfer took place. Only return a SHA for a verified update.
            if oidText(&upstream) == expected { return "" }
            guard git_graph_descendant_of(repo, &id, &upstream) == 1 else { throw NativeGitFailure("Non-fast-forward · Pull / merge") }
        }
        try scanOutgoing(repo)
        try transfer(repo, token, pushBranch: branch)
        try fetch(repo, token)
        guard var confirmed = try oid(repo, "refs/remotes/origin/" + branch), oidText(&confirmed) == expected else {
            throw NativeGitFailure("Push not verified · " + branch)
        }
        return expected
    }

    private func pull(_ repo: OpaquePointer, _ token: String) throws {
        try fetch(repo, token)
        let branch = try headName(repo)
        guard try files(repo).isEmpty, git_repository_state(repo) == 0 else { throw NativeGitFailure("Commit or stash first") }
        guard var current = try oid(repo), var next = try oid(repo, "refs/remotes/origin/" + branch) else { throw NativeGitFailure("Missing upstream") }
        if oidText(&current) == oidText(&next) { return }
        guard git_graph_descendant_of(repo, &next, &current) == 1 else { throw NativeGitFailure("Fast-forward only · merge required") }
        var c: OpaquePointer?, ref: OpaquePointer?
        defer { git_commit_free(c); git_reference_free(ref) }
        try checkGit(git_commit_lookup(&c, repo, &next))
        try safeCheckout(repo, c)
        try checkGit(git_reference_create_matching(&ref, repo, "refs/heads/" + branch, &next, 1, &current, "3012 pull"))
    }

    private func clone(_ root: URL, _ origin: String, _ branch: String?, _ token: String) throws {
        let url = try Self.github(origin)
        let context = GitTransfer(token, url)
        defer { withExtendedLifetime(context) {} }
        var opts = git_clone_options()
        try checkGit(git_clone_options_init(&opts, 1))
        opts.fetch_opts.callbacks = try context.callbacks()
        opts.fetch_opts.follow_redirects = GIT_REMOTE_REDIRECT_NONE
        opts.local = GIT_CLONE_NO_LOCAL
        let name = branch.flatMap { strdup($0) }
        defer { free(name) }
        if let name { opts.checkout_branch = UnsafePointer(name) }
        var repo: OpaquePointer?
        try checkGit(git_clone(&repo, url, root.path, &opts))
        git_repository_free(repo)
    }

    // Prepare the index away from the live project. Only move metadata into place.
    private func initialize(_ root: URL, _ origin: String, _ branch: String, _ base: String, _ token: String) throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        var repo: OpaquePointer?
        try checkGit(git_repository_init(&repo, temp.path, 0))
        defer { git_repository_free(repo) }
        guard let repo else { throw NativeGitFailure("init") }
        let ref = "refs/heads/" + branch
        try checkGit(git_repository_set_head(repo, ref))
        if !origin.isEmpty {
            try addOrigin(repo, Self.github(origin))
            try fetch(repo, token)
            if var tip = try oid(repo, "refs/remotes/origin/" + branch) {
                guard !base.isEmpty, oidText(&tip) == base else { throw NativeGitFailure("Remote changed · clone separately") }
                var commit: OpaquePointer?
                try checkGit(git_commit_lookup(&commit, repo, &tip))
                defer { git_commit_free(commit) }
                try checkGit(git_reset(repo, commit, GIT_RESET_MIXED, nil))
            } else if !base.isEmpty { throw NativeGitFailure("Missing remote branch") }
        }
        let dot = temp.appendingPathComponent(".git")
        try "\n.3012/\n.3012meta/\n.3012*.json\n.ExternalMirror/\n.DS_Store\n".write(to: dot.appendingPathComponent("info/exclude"), atomically: true, encoding: .utf8)
        try fm.moveItem(at: dot, to: root.appendingPathComponent(".git"))
    }
}
