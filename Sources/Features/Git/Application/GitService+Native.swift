import Foundation

extension GitService {
    func applyNative(_ state: NativeGitState, root: URL) {
        if nativeRoot != root { statusBanner = "" }
        nativeRoot = root
        nativeState = state
        currentBranch = state.branch
        remoteOriginURL = state.origin
        aheadCount = state.ahead
        behindCount = state.behind
        lastSyncedRemoteCommitSHA = state.tracking
        lastLoadedMetaWorkspacePath = WorkspaceManager.canonicalPath(root)
        changedFiles = state.files.map {
            GitChangedFile(relativePath: $0.path, statusBadge: $0.working ?? $0.staged ?? "M")
        }
        commits = state.history.map {
            GitCommitRecord(id: $0.id, message: $0.title, author: $0.author, timestamp: $0.date, snapshotFiles: [:])
        }
    }

    @discardableResult
    func performNative(_ action: NativeGitAction, root: URL) async -> String? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        let account = GitHubAccountService.shared.activeAccount
        let name = account?.login ?? "3012"
        let email = account.map { $0.email.isEmpty ? $0.login + "@users.noreply.github.com" : $0.email } ?? "3012@localhost"
        let token = resolvedGitHubToken
        if case .status = action {} else { statusBanner = "" }
        do {
            let (state, result) = try await NativeGit.shared.run(action, root: root, token: token, name: name, email: email)
            applyNative(state, root: root)
            lastSecretGuardFindings = []
            switch action {
            case .status, .diff, .show: break
            case .push:
                if result.isEmpty {
                    showGitSuccess(L10n.tr("Đã đồng bộ · Không có commit mới", "Up to date · No new commits"))
                    break
                }
                let url = URL(string: String(state.origin.dropLast(4)) + "/commit/" + result)
                showGitSuccess("✓ \(state.origin.dropFirst(19).dropLast(4)) · \(state.branch) · \(result.prefix(8))", commitURL: url)
            case .commit: showGitSuccess("✓ Commit · \(state.branch) · \(result.prefix(8))")
            case .fetch: showGitSuccess("✓ Fetch · origin")
            case .pull: showGitSuccess("✓ Pull · \(state.branch)")
            default: break
            }
            return result
        } catch {
            if NativeGit.exists(root), let refreshed = try? await NativeGit.shared.run(.status, root: root) {
                applyNative(refreshed.0, root: root)
            }
            let reason = error.localizedDescription
            statusBanner = token.isEmpty ? reason : reason.replacingOccurrences(of: token, with: "•••")
            return nil
        }
    }
}

extension NativeGitState {
    var graphRows: [GitGraphCommit] {
        let lines = history.map { item in
            [item.id, item.parents.joined(separator: " "), item.author, item.date.formatted(date: .numeric, time: .omitted),
             item.refs.joined(separator: ","), item.title].map { $0.replacingOccurrences(of: "\u{1F}", with: " ") }.joined(separator: "\u{1F}")
        }
        return GitGraphCore.parseAndLayout(logOutput: lines.joined(separator: "\n"))
    }
}
