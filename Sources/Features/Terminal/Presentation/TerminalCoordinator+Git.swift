import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

extension SwiftTermTerminalContainer.Coordinator {
    @MainActor
    private func nativeCommand(_ sub: String, _ args: [String], _ root: URL,
                               _ emit: @escaping @MainActor (String) -> Void) async {
        let git = parent.gitService
        let workspace = parent.workspace
        guard !git.isBusy, await workspace.saveAllTabsAsync(), workspace.rootURL == root else {
            emit("Git busy or workspace not saved\n")
            return
        }
        if !NativeGit.exists(root) {
            git.loadLocalRepoMeta(workspaceRoot: root)
            guard git.aheadCount == 0 || git.remoteOriginURL.isEmpty else { emit("Push before migration\n"); return }
            let action = NativeGitAction.initialize(git.remoteOriginURL, git.currentBranch, git.lastSyncedRemoteCommitSHA)
            guard await git.performNative(action, root: root) != nil else { emit(git.statusBanner + "\n"); return }
        }
        guard await git.performNative(.status, root: root) != nil, let state = git.nativeState, workspace.rootURL == root else {
            emit(git.statusBanner + "\n"); return
        }
        let action: NativeGitAction
        switch sub {
        case "status", "init":
            emit("On branch \(state.branch) ↑\(state.ahead) ↓\(state.behind)\n")
            for file in state.files { emit("\(file.staged ?? " ")\(file.working ?? " ") \(file.path)\n") }
            if state.files.isEmpty { emit("Working tree clean\n") }
            return
        case "add" where !args.isEmpty:
            action = .stage(args == ["."] || args == ["-A"] ? [] : args)
        case "restore" where args.first == "--staged" && args.count > 1:
            action = .unstage(args == ["--staged", "."] ? [] : Array(args.dropFirst()))
        case "commit" where args.first == "-m" && args.count >= 2:
            action = .commit(args.dropFirst().joined(separator: " "))
        case "log":
            for item in state.history { emit("\(item.id.prefix(8)) \(item.title)\n") }
            return
        case "diff":
            let cached = args.first == "--cached" || args.first == "--staged"
            let paths = cached ? Array(args.dropFirst()) : args
            let targets = state.files.filter { (paths.isEmpty || paths.contains($0.path)) && (cached ? $0.staged : $0.working) != nil }
            for item in targets.prefix(50) {
                guard let patch = await git.performNative(.diff(item.path, cached), root: root) else { emit(git.statusBanner + "\n"); return }
                emit(patch + "\n")
            }
            return
        case "branch" where args.isEmpty || args == ["-a"]:
            for name in state.branches { emit((state.branch == name ? "* " : "  ") + name + "\n") }
            return
        case "checkout", "switch":
            if args.count == 2, args[0] == "-b" || args[0] == "-c" { action = .branch(args[1]) }
            else if args.count == 1 { action = .checkout(args[0]) }
            else { emit("git switch [-c] <branch>\n"); return }
        case "remote" where args.count == 3 && args[0] == "add" && args[1] == "origin":
            action = .remote(args[2])
        case "remote" where args.isEmpty || args == ["-v"]:
            emit("origin \(state.origin)\n"); return
        case "push", "pull", "fetch":
            guard args.isEmpty || args == ["origin"] || args == ["origin", state.branch] else {
                emit("Expected origin \(state.branch). Force push disabled.\n"); return
            }
            action = sub == "push" ? .push : sub == "pull" ? .pull : .fetch
        case "merge" where args.count == 1:
            action = .merge((args[0].hasPrefix("origin/") ? "refs/remotes/" : "refs/heads/") + args[0])
        case "stash" where args.isEmpty || args == ["push"]: action = .stash
        case "stash" where args == ["apply"] && !state.stashes.isEmpty: action = .restore(state.stashes[0])
        default:
            emit("Git Native: status, add, restore --staged, diff, commit -m, log, branch, switch, remote, stash, fetch, pull, push\n")
            return
        }
        guard let result = await git.performNative(action, root: root) else { emit(git.statusBanner + "\n"); return }
        guard workspace.rootURL == root else { return }
        switch action {
        case .pull, .checkout, .stash, .restore, .merge, .track: workspace.reloadTree(); workspace.reloadOpenTabsFromDisk()
        default: break
        }
        emit((git.statusBanner.isEmpty ? "✓ \(sub) \(result)" : git.statusBanner) + "\n")
    }

    // MARK: - Git Subcommand Handler
    @MainActor
    func handleGitCommand(
        args: [String],
        cwd: URL,
        emit: @escaping @MainActor (String) -> Void
    ) async {
        if parent.sshService.isConnected {
            let gitArgs = args.isEmpty ? ["status"] : args
            let res = await parent.sshService.runTerminalGit(gitArgs)
            let out = res.output.trimmingCharacters(in: .newlines)
            emit(out.isEmpty ? "(exit \(res.exitCode))\n" : out + "\n")
            return
        }

        let sub = args.first?.lowercased() ?? "status"
        let root = parent.workspace.rootURL

        if sub != "clone", NativeGit.exists(root) || sub == "init" {
            await nativeCommand(sub, Array(args.dropFirst()), root, emit)
            return
        }
        switch sub {
        case "status":
            await parent.gitService.refreshStatus(workspaceRoot: root, sshService: nil)
            if !parent.gitService.remoteOriginURL.isEmpty {
                await parent.gitService.refreshRemoteDivergence(workspaceRoot: root)
            }
            emit("On branch \(parent.gitService.currentBranch)")
            if parent.gitService.aheadCount > 0 || parent.gitService.behindCount > 0 {
                emit(" [ahead \(parent.gitService.aheadCount), behind \(parent.gitService.behindCount)]")
            }
            emit("\n")
            if !parent.gitService.remoteOriginURL.isEmpty {
                emit("Remote: \(parent.gitService.remoteOriginURL)\n")
            }
            if parent.gitService.changedFiles.isEmpty {
                emit("nothing to commit, working tree clean\n")
            } else {
                for item in parent.gitService.changedFiles {
                    emit("  [\(item.statusBadge)] \(item.relativePath) (+\(item.addedLines)/-\(item.removedLines))\n")
                }
            }
        case "init":
            await parent.gitService.refreshStatus(workspaceRoot: root, sshService: nil)
            emit("Initialized local 3012 Git repository tracking in \(root.lastPathComponent)\n")
        case "add":
            await parent.gitService.refreshStatus(workspaceRoot: root, sshService: nil)
            emit("Staged changes in workspace (\(parent.gitService.changedFiles.count) modified/untracked files).\n")
        case "commit":
            var message = "Update from 3012 Terminal"
            if let mIdx = args.firstIndex(where: { $0 == "-m" || $0 == "-am" }), mIdx + 1 < args.count {
                message = args[mIdx + 1]
            }
            guard await parent.workspace.saveAllTabsAsync(), parent.workspace.rootURL == root else {
                emit("\u{001B}[31mgit commit: failed to save open tabs before committing.\u{001B}[0m\n")
                return
            }
            let ok = await parent.gitService.commitAll(message: message, workspaceRoot: root, sshService: nil)
            guard !Task.isCancelled, parent.workspace.rootURL == root else {
                return
            }
            if ok {
                parent.workspace.resetDiffBaselineToCurrentDisk(with: parent.gitService.commits.first?.snapshotFiles)
                emit("\u{001B}[32m\(parent.gitService.statusBanner)\u{001B}[0m\n")
            } else {
                emit("\u{001B}[31m\(parent.gitService.statusBanner)\u{001B}[0m\n")
            }
        case "log":
            await parent.gitService.refreshStatus(workspaceRoot: root, sshService: nil)
            if parent.gitService.commits.isEmpty {
                emit("No commits yet. Run: git commit -m \"Initial commit\"\n")
            } else {
                for c in parent.gitService.commits.prefix(15) {
                    emit("commit \(c.id) | \(c.author) | \(c.message)\n")
                }
            }
        case "diff":
            if let fileArg = args.dropFirst().first {
                let target = resolvePath(fileArg, cwd: cwd)
                guard isWithinWorkspace(target, allowRoot: false) else {
                    emit("\u{001B}[31mgit diff: refusing path outside Workspace '\(fileArg)'\u{001B}[0m\n")
                    return
                }
                let rel = parent.workspace.relativePath(for: target)
                emit(parent.gitService.diffPreview(for: rel, workspaceRoot: root) + "\n")
            } else {
                await parent.gitService.refreshStatus(workspaceRoot: root, sshService: nil)
                for item in parent.gitService.changedFiles.prefix(8) {
                    emit("--- \(item.relativePath) ---\n")
                    emit(parent.gitService.diffPreview(for: item.relativePath, workspaceRoot: root) + "\n")
                }
            }
        case "branch":
            await parent.gitService.refreshStatus(workspaceRoot: root, sshService: nil)
            let rest = Array(args.dropFirst())
            if rest.contains("-a") || rest.contains("-r") || rest.contains("--all") {
                emit("* \(parent.gitService.currentBranch)\n")
                let remotes = await parent.gitService.fetchRemoteBranches()
                for b in remotes {
                    emit("  remotes/origin/\(b)\n")
                }
            } else if let newBranch = rest.first(where: { !$0.hasPrefix("-") }) {
                let ok = await parent.gitService.createAndCheckoutBranch(name: newBranch, workspaceRoot: root)
                emit(ok ? "\u{001B}[32m\(parent.gitService.statusBanner)\u{001B}[0m\n" : "\u{001B}[31m\(parent.gitService.statusBanner)\u{001B}[0m\n")
            } else {
                emit("* \(parent.gitService.currentBranch)\n")
            }
        case "checkout", "switch":
            await parent.gitService.refreshStatus(workspaceRoot: root, sshService: nil)
            let rest = Array(args.dropFirst())
            if let idx = rest.firstIndex(where: { $0 == "-b" || $0 == "-c" }), idx + 1 < rest.count {
                let newBranch = rest[idx + 1]
                let ok = await parent.gitService.createAndCheckoutBranch(name: newBranch, workspaceRoot: root)
                emit(ok ? "\u{001B}[32m\(parent.gitService.statusBanner)\u{001B}[0m\n" : "\u{001B}[31m\(parent.gitService.statusBanner)\u{001B}[0m\n")
            } else if let targetBranch = rest.first(where: { !$0.hasPrefix("-") }) {
                parent.gitService.selectBranch(targetBranch, workspaceRoot: root)
                guard parent.gitService.currentBranch == targetBranch else {
                    emit("git \(sub): \(parent.gitService.statusBanner)\n")
                    return
                }
                emit("Switched to branch '\(targetBranch)'\n")
            } else {
                emit("usage: git \(sub) [-b|-c] <branch>\n")
            }
        case "remote":
            await parent.gitService.refreshStatus(workspaceRoot: root, sshService: nil)
            let rest = Array(args.dropFirst())
            if rest.isEmpty || rest == ["-v"] {
                if parent.gitService.remoteOriginURL.isEmpty {
                    emit("(no remote 'origin' configured)\n")
                } else {
                    emit("origin\t\(parent.gitService.remoteOriginURL) (fetch)\n")
                    emit("origin\t\(parent.gitService.remoteOriginURL) (push)\n")
                }
            } else if (rest.first == "add" || rest.first == "set-url") && rest.count >= 3 {
                guard rest[1] == "origin" else {
                    emit("Only origin is supported for local workspaces.\n")
                    return
                }
                let remoteURL = rest[2]
                parent.gitService.setRemoteOriginURL(remoteURL, workspaceRoot: root)
                guard parent.gitService.remoteOriginURL == remoteURL else {
                    emit("git remote: \(parent.gitService.statusBanner)\n")
                    return
                }
                emit("Remote 'origin' updated.\n")
            } else {
                emit("usage: git remote [-v | add origin <url> | set-url origin <url>]\n")
            }
        case "pull":
            let rest = Array(args.dropFirst())
            let branchArg = rest.last(where: { !$0.hasPrefix("-") && $0 != "origin" })
            let ok = await parent.gitService.pullFromGitHub(into: root, branchOverride: branchArg, workspace: parent.workspace)
            guard !Task.isCancelled, parent.workspace.rootURL == root else { return }
            if ok {
                parent.workspace.reloadTree()
                parent.workspace.reloadOpenTabsFromDisk()
                parent.workspace.resetDiffBaselineToCurrentDisk(with: parent.gitService.commits.first?.snapshotFiles)
                emit("\u{001B}[32m\(parent.gitService.statusBanner)\u{001B}[0m\n")
            } else {
                emit("\u{001B}[31m\(parent.gitService.statusBanner)\u{001B}[0m\n")
            }
        case "push":
            guard await parent.workspace.saveAllTabsAsync(), parent.workspace.rootURL == root else { return }
            let rest = Array(args.dropFirst())
            let force = rest.contains("-f") || rest.contains("--force")
            let target = rest.filter { !["-f", "--force", "-u", "--set-upstream"].contains($0) }
            await parent.gitService.refreshStatus(workspaceRoot: root, sshService: nil)
            guard parent.workspace.rootURL == root else { return }
            let branch = parent.gitService.currentBranch
            guard target.isEmpty || target == ["origin"] || target == ["origin", branch] else {
                emit("Local push only supports origin \(branch). Check the current branch.\n")
                return
            }
            let ok = await parent.gitService.pushToGitHubREST(
                workspaceRoot: root,
                commitMessage: "",
                force: force,
                pushAllWorkspaceFiles: false
            )
            guard !Task.isCancelled, parent.workspace.rootURL == root else { return }
            if ok {
                parent.workspace.resetDiffBaselineToCurrentDisk(with: parent.gitService.commits.first?.snapshotFiles)
                emit("\u{001B}[32m\(parent.gitService.statusBanner)\u{001B}[0m\n")
            } else {
                emit("\u{001B}[31m\(parent.gitService.statusBanner)\u{001B}[0m\n")
            }
        case "clone":
            let rest = Array(args.dropFirst())
            var branchArg: String? = nil
            if let bIdx = rest.firstIndex(where: { $0 == "-b" || $0 == "--branch" }), bIdx + 1 < rest.count {
                branchArg = rest[bIdx + 1]
            }
            var skipNext = false
            var repoInput: String? = nil
            for token in rest {
                if skipNext {
                    skipNext = false
                    continue
                }
                if token == "-b" || token == "--branch" {
                    skipNext = true
                    continue
                }
                if !token.hasPrefix("-") {
                    repoInput = token
                    break
                }
            }
            guard let repo = repoInput else {
                emit("usage: git clone [-b <branch>] <owner/repo | https://github.com/owner/repo>\n")
                return
            }
            emit("Cloning \(repo) into Documents workspace...\n")
            if let dest = await parent.gitService.cloneGitHubRepository(
                repoInput: repo,
                into: parent.workspace.documentsDirectory,
                branchOverride: branchArg,
                progress: { message in emit(message + "\n") }
            ) {
                guard !Task.isCancelled else { return }
                self.lastSyncedWorkspaceRoot = dest.standardizedFileURL
                parent.workspace.switchWorkspaceFolder(to: dest)
                self.localCWD = dest
                emit("\u{001B}[32m[CLONED]\u{001B}[0m \(repo) -> opened workspace \(dest.lastPathComponent)/\n")
            } else {
                guard !Task.isCancelled else { return }
                emit("\u{001B}[31m\(parent.gitService.statusBanner)\u{001B}[0m\n")
            }
        default:
            emit("3012 Git CLI: status, init, add, commit -m \"...\", log, diff [file], branch [-a|<name>], checkout [-b] <branch>, switch, remote [-v|add origin|set-url origin], pull, push [-f], clone [-b <branch>] <repo>\n")
        }
    }

    @MainActor
    func handleGitHubCLICommand(
        args: [String],
        cwd: URL,
        emit: @escaping @MainActor (String) -> Void
    ) async {
        let auth = GitHubAccountService.shared
        let group = args.first?.lowercased() ?? ""
        let sub = args.dropFirst().first?.lowercased() ?? ""
        let rest = Array(args.dropFirst(2))

        switch group {
        case "auth":
            switch sub {
            case "status":
                if let acc = auth.activeAccount {
                    let privLabel = acc.hasPrivateRepoAccess ? "Private+Public" : "Public only"
                    emit("\u{001B}[32m✓ Logged in to github.com as @\(acc.login)\u{001B}[0m [\(acc.authKind) • \(privLabel)]\n")
                    emit("  Scopes: \(acc.scopesSummary)\n")
                    emit("  Saved accounts: \(auth.accounts.count)\n")
                } else {
                    emit("Not logged in to GitHub. Run: gh auth login <token>\n")
                }
            case "login":
                let tokenArg = rest.first(where: { !$0.hasPrefix("-") })
                if let tok = tokenArg, !tok.isEmpty {
                    let ok = await auth.signInWithToken(tok, authKind: "pat")
                    if ok, let acc = auth.activeAccount {
                        emit("\u{001B}[32m✓ Authenticated as @\(acc.login)\u{001B}[0m\n")
                    } else {
                        emit("\u{001B}[31m\(auth.errorMessage ?? "GitHub login failed.")\u{001B}[0m\n")
                    }
                } else {
                    auth.startDeviceFlow()
                    emit("Starting GitHub 1-Tap Device Flow...\n")
                    for _ in 0..<12 {
                        if case .requestingCode = auth.deviceFlowState {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                        } else {
                            break
                        }
                    }
                    switch auth.deviceFlowState {
                    case .awaitingUser(let code, let uri, _):
                        emit("One-time code: \u{001B}[1;33m\(code)\u{001B}[0m\nOpen: \(uri)\nWaiting for authorization...\n")
                    case .failed(let err):
                        emit("\u{001B}[31m\(err)\u{001B}[0m\n")
                    default:
                        emit("Open the GitHub panel in 3012 to finish Device Flow sign-in, or run: gh auth login <pat_token>\n")
                    }
                }
            case "switch":
                guard let target = rest.first(where: { !$0.hasPrefix("-") }) else {
                    emit("usage: gh auth switch <username>\n")
                    return
                }
                let clean = target.hasPrefix("@") ? String(target.dropFirst()) : target
                if let acc = auth.accounts.first(where: { $0.login.caseInsensitiveCompare(clean) == .orderedSame }) {
                    auth.switchActiveAccount(to: acc.id)
                    emit("\u{001B}[32m✓ Switched GitHub account to @\(acc.login)\u{001B}[0m\n")
                } else {
                    emit("\u{001B}[31mAccount '\(clean)' not found in saved Keychain accounts.\u{001B}[0m\n")
                }
            case "logout":
                if let acc = auth.activeAccount {
                    let login = acc.login
                    auth.signOutAccount(id: acc.id)
                    emit("Signed out @\(login)\n")
                } else {
                    emit("No active GitHub account.\n")
                }
            default:
                emit("usage: gh auth <status | login [token] | switch <user> | logout>\n")
            }

        case "repo":
            switch sub {
            case "list":
                guard auth.isSignedIn else {
                    emit("Not logged in. Run: gh auth login <token>\n")
                    return
                }
                if auth.repositories.isEmpty || rest.contains("--refresh") {
                    await auth.refreshRepositories(reset: true)
                }
                if auth.repositories.isEmpty {
                    emit("No repositories found for @\(auth.activeAccount?.login ?? "").\n")
                } else {
                    for repo in auth.repositories.prefix(30) {
                        let badge = repo.isPrivate ? "\u{001B}[33mPRIVATE\u{001B}[0m" : "\u{001B}[32mPUBLIC \u{001B}[0m"
                        emit("  \(badge)  \(repo.fullName)  [\(repo.defaultBranch)]\n")
                    }
                }
            case "clone":
                var branchArg: String? = nil
                if let bIdx = rest.firstIndex(where: { $0 == "-b" || $0 == "--branch" }), bIdx + 1 < rest.count {
                    branchArg = rest[bIdx + 1]
                }
                var skipNext = false
                var repoInput: String? = nil
                for token in rest {
                    if skipNext {
                        skipNext = false
                        continue
                    }
                    if token == "-b" || token == "--branch" {
                        skipNext = true
                        continue
                    }
                    if !token.hasPrefix("-") {
                        repoInput = token
                        break
                    }
                }
                guard let repo = repoInput else {
                    emit("usage: gh repo clone <owner/repo> [-b <branch>]\n")
                    return
                }
                emit("Cloning \(repo) into Documents workspace...\n")
                if let dest = await parent.gitService.cloneGitHubRepository(
                    repoInput: repo,
                    into: parent.workspace.documentsDirectory,
                    branchOverride: branchArg
                ) {
                    guard !Task.isCancelled else { return }
                    self.lastSyncedWorkspaceRoot = dest.standardizedFileURL
                    parent.workspace.switchWorkspaceFolder(to: dest)
                    self.localCWD = dest
                    emit("\u{001B}[32m[CLONED]\u{001B}[0m \(repo) -> opened workspace \(dest.lastPathComponent)/\n")
                } else {
                    guard !Task.isCancelled else { return }
                    emit("\u{001B}[31m\(parent.gitService.statusBanner)\u{001B}[0m\n")
                }
            case "create":
                var repoName: String? = nil
                var skipCreateVal = false
                for token in rest {
                    if skipCreateVal {
                        skipCreateVal = false
                        continue
                    }
                    if token == "-d" || token == "--description" {
                        skipCreateVal = true
                        continue
                    }
                    if !token.hasPrefix("-") {
                        repoName = token
                        break
                    }
                }
                guard let name = repoName else {
                    emit("usage: gh repo create <name> [--private|--public] [-d <description>] [--push]\n")
                    return
                }
                let isPrivate = !rest.contains("--public")
                var desc = ""
                if let dIdx = rest.firstIndex(where: { $0 == "-d" || $0 == "--description" }), dIdx + 1 < rest.count {
                    desc = rest[dIdx + 1]
                }
                if rest.contains("--push") {
                    let publishRoot = parent.workspace.rootURL
                    guard await parent.workspace.saveAllTabsAsync(), parent.workspace.rootURL == publishRoot else { return }
                    let ok = await parent.gitService.publishWorkspaceToNewRepo(
                        name: name,
                        description: desc,
                        isPrivate: isPrivate,
                        workspaceRoot: parent.workspace.rootURL
                    )
                    emit((ok ? "\u{001B}[32m" : "\u{001B}[31m") + parent.gitService.statusBanner + "\u{001B}[0m\n")
                } else {
                    do {
                        let created = try await auth.createRepository(name: name, description: desc, isPrivate: isPrivate)
                        emit("\u{001B}[32m[CREATED]\u{001B}[0m \(created.htmlURL)\n")
                    } catch {
                        emit("\u{001B}[31m\(error.localizedDescription)\u{001B}[0m\n")
                    }
                }
            default:
                emit("usage: gh repo <list | clone <owner/repo> [-b <branch>] | create <name> [--private|--public] [--push]>\n")
            }

        case "pr":
            if sub == "create" {
                var title = "Update from 3012 IDE"
                var body = ""
                var base = "main"
                if let tIdx = rest.firstIndex(where: { $0 == "-t" || $0 == "--title" }), tIdx + 1 < rest.count {
                    title = rest[tIdx + 1]
                }
                if let bIdx = rest.firstIndex(where: { $0 == "-b" || $0 == "--body" }), bIdx + 1 < rest.count {
                    body = rest[bIdx + 1]
                }
                if let baseIdx = rest.firstIndex(where: { $0 == "-B" || $0 == "--base" }), baseIdx + 1 < rest.count {
                    base = rest[baseIdx + 1]
                }
                if let prURL = await parent.gitService.createPullRequest(title: title, body: body, head: nil, base: base) {
                    emit("\u{001B}[32m[PR CREATED]\u{001B}[0m \(prURL)\n")
                } else {
                    emit("\u{001B}[31m\(parent.gitService.statusBanner)\u{001B}[0m\n")
                }
            } else {
                emit("usage: gh pr create [-t <title>] [-b <body>] [-B <base_branch>]\n")
            }

        default:
            emit("3012 GitHub CLI (gh): gh auth <status|login|switch|logout> | gh repo <list|clone|create> | gh pr create\n")
        }
    }
}
