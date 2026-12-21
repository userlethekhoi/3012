import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

extension GitService {
    public func fetchRemoteBranches() async -> [String] {
        guard let (owner, repo) = parseGitHubOwnerRepo(remoteOriginURL) else { return [currentBranch] }
        let pat = resolvedGitHubToken
        guard let url = githubAPIURL(pathSegments: ["repos", owner, repo, "branches"], queryItems: [URLQueryItem(name: "per_page", value: "50")]) else { return [currentBranch] }
        let req = makeGitHubRequest(url: url, pat: pat)
        guard let (data, resp) = try? await performBoundedGitHubRequest(req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return [currentBranch]
        }
        let names = arr.compactMap { $0["name"] as? String }
        return names.isEmpty ? [currentBranch] : names
    }

    func fetchRemoteBranchHeadSHA(owner: String, repo: String, branch: String, pat: String) async -> String? {
        let branchSegs = branch.split(separator: "/").map(String.init)
        guard let url = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "ref", "heads"] + branchSegs) else {
            return nil
        }
        let req = makeGitHubRequest(url: url, pat: pat)
        guard let (data, resp) = try? await performBoundedGitHubRequest(req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let obj = json["object"] as? [String: Any],
              let sha = obj["sha"] as? String else {
            return nil
        }
        return sha
    }

    @discardableResult
    public func pullFromGitHub(into workspaceRoot: URL, branchOverride: String? = nil, workspace: WorkspaceManager? = nil) async -> Bool {
        guard !isBusy else { return false }
        if let workspace {
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(workspaceRoot),
                  await workspace.saveAllTabsAsync(),
                  WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(workspaceRoot) else { return false }
        }
        loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        guard aheadCount == 0 else {
            statusBanner = L10n.tr("Có commit chưa push. Push hoặc xử lý trên Git SSH trước khi Pull.", "Unpushed commits exist. Push or resolve using SSH Git before pulling.")
            return false
        }
        let previousBaseline = commits.first?.snapshotFiles ?? [:]
        let previousBinaryBaseline = commits.first?.snapshotBinaryHashes ?? [:]
        let originalCommit = commits.first?.id
        let originalRemote = remoteOriginURL
        guard let (owner, repo) = parseGitHubOwnerRepo(remoteOriginURL) else {
            statusBanner = L10n.tr("Chưa có Remote GitHub URL (owner/repo).", "No GitHub remote URL configured.")
            return false
        }
        let cleanOverride = branchOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanOverride, !cleanOverride.isEmpty, !isValidGitBranchName(cleanOverride) {
            statusBanner = L10n.tr("Nhánh không hợp lệ.", "Invalid branch name.")
            return false
        }
        let targetBranch = (cleanOverride?.isEmpty == false) ? cleanOverride! : currentBranch
        guard isValidGitBranchName(targetBranch) else {
            statusBanner = L10n.tr("Nhánh không hợp lệ.", "Invalid branch name.")
            return false
        }

        isBusy = true
        statusBanner = L10n.tr("Đang Pull nhánh '\(targetBranch)' từ \(owner)/\(repo)...", "Pulling branch '{0}' from {1}/{2}...", values: ["\(targetBranch)", "\(owner)", "\(repo)"])
        defer { isBusy = false }

        do {
            let pat = resolvedGitHubToken
            guard let remoteHeadSHA = await fetchRemoteBranchHeadSHA(owner: owner, repo: repo, branch: targetBranch, pat: pat),
                  !remoteHeadSHA.isEmpty else {
                statusBanner = L10n.tr("Không xác nhận được commit remote; chưa thay đổi file.", "Cannot verify the remote commit; no files changed.")
                return false
            }
            guard let zipEndpoint = githubAPIURL(pathSegments: ["repos", owner, repo, "zipball", remoteHeadSHA]) else {
                statusBanner = L10n.tr("URL nhánh không hợp lệ.", "Invalid branch URL.")
                return false
            }
            let zipReq = makeGitHubRequest(url: zipEndpoint, pat: pat)
            let (tempZipURLOpt, response) = try await performBoundedGitHubDownloadToTempFile(zipReq, maxBytes: 150 * 1024 * 1024)
            defer {
                if let tempZipURLOpt {
                    try? FileManager.default.removeItem(at: tempZipURLOpt)
                }
            }
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let tempZipURL = tempZipURLOpt else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 || code == 403 || code == 404 {
                    statusBanner = L10n.tr(
                        "Pull thất bại (HTTP \(code)): kiểm tra Tài khoản GitHub hoặc quyền truy cập nhánh '\(targetBranch)'.",
                        "Pull failed (HTTP {0}): check GitHub Account or branch '{1}' access.", values: ["\(code)", "\(targetBranch)"])
                } else {
                    statusBanner = L10n.tr("Pull thất bại (HTTP \(code)).", "Pull failed (HTTP {0}).", values: ["\(code)"])
                }
                return false
            }

            let fm = FileManager.default
            let extractTemp = fm.temporaryDirectory.appendingPathComponent("gh_pull_\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: extractTemp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: extractTemp) }
            try await Task.detached(priority: .userInitiated) {
                try SafeZipExtractor.extract(from: tempZipURL, to: extractTemp)
            }.value
            let innerItems = (try? fm.contentsOfDirectory(at: extractTemp, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
            let extractedRoot = innerItems.first(where: { item in
                var st = Darwin.stat()
                guard Darwin.lstat(item.path, &st) == 0 else { return false }
                let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
                return fileType == UInt32(S_IFDIR) && item.lastPathComponent != "__MACOSX"
            }) ?? extractTemp
            let extractTempCanon = WorkspaceManager.canonicalPath(extractTemp)
            let extractTempPrefix = extractTempCanon == "/" ? "/" : extractTempCanon + "/"
            var rootStat = Darwin.stat()
            let extractedRootCanon = WorkspaceManager.canonicalPath(extractedRoot)
            guard Darwin.lstat(extractedRoot.path, &rootStat) == 0,
                  (UInt32(rootStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR),
                  (extractedRootCanon == extractTempCanon || extractedRootCanon.hasPrefix(extractTempPrefix)) else {
                statusBanner = L10n.tr("Archive tải về không hợp lệ hoặc chứa symlink thoát sandbox.", "Downloaded archive root is invalid or escapes sandbox.")
                return false
            }

            guard originalRemote == remoteOriginURL, originalCommit == commits.first?.id else {
                statusBanner = L10n.tr("Repository đã đổi trong lúc tải; hủy Pull.", "Repository changed during download; pull cancelled.")
                return false
            }
            if let workspace {
                guard WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(workspaceRoot),
                      await workspace.saveAllTabsAsync(),
                      WorkspaceManager.canonicalPath(workspace.rootURL) == WorkspaceManager.canonicalPath(workspaceRoot) else {
                    statusBanner = L10n.tr("Project đã đổi hoặc chưa lưu được file; hủy Pull.", "Project changed or files could not be saved; pull cancelled.")
                    return false
                }
            }
            let (updatedCount, archiveRelPaths) = try await copyAllPulledFiles(
                from: extractedRoot,
                into: workspaceRoot,
                baseline: previousBaseline,
                baselineBinaryHashes: previousBinaryBaseline,
                workspace: workspace
            )

            // Remove tracked files that were deleted upstream ONLY when they have no local uncommitted edits
            let workspaceRootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
            let workspaceRootPrefix = workspaceRootCanon == "/" ? "/" : workspaceRootCanon + "/"
            var removedCount = 0
            for (trackedRel, oldText) in previousBaseline where !archiveRelPaths.contains(trackedRel) {
                guard WorkspaceManager.isSafeRelativeSyncPath(trackedRel),
                      !GitSecretScanHelper.hasSymlinkInRelativeChain(trackedRel, under: workspaceRoot),
                      let localURL = try? ProjectFileAccess.target(trackedRel, root: workspaceRoot) else {
                    continue
                }
                var st = Darwin.stat()
                guard Darwin.lstat(localURL.path, &st) == 0,
                      (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                      WorkspaceManager.canonicalPath(localURL).hasPrefix(workspaceRootPrefix) else {
                    continue
                }
                if let currentLocalText = TextFileTransaction.readSnapshot(at: localURL, maxBytes: 2 * 1024 * 1024),
                   currentLocalText == oldText {
                    FileTimelineAndArchiveService.shared.recordSnapshot(for: localURL, content: currentLocalText, label: "Before Git Pull Remove")
                    try fm.removeItem(at: localURL)
                    removedCount += 1
                }
            }
            for (trackedRel, expectedHash) in previousBinaryBaseline where !archiveRelPaths.contains(trackedRel) && previousBaseline[trackedRel] == nil {
                guard WorkspaceManager.isSafeRelativeSyncPath(trackedRel),
                      !GitSecretScanHelper.hasSymlinkInRelativeChain(trackedRel, under: workspaceRoot),
                      let localURL = try? ProjectFileAccess.target(trackedRel, root: workspaceRoot) else {
                    continue
                }
                var st = Darwin.stat()
                guard Darwin.lstat(localURL.path, &st) == 0,
                      (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                      WorkspaceManager.canonicalPath(localURL).hasPrefix(workspaceRootPrefix) else {
                    continue
                }
                if let localDigest = Self.computeFileSHA256Streaming(at: localURL),
                   localDigest.hash == expectedHash {
                    try fm.removeItem(at: localURL)
                    removedCount += 1
                }
            }

            self.currentBranch = targetBranch
            if !remoteHeadSHA.isEmpty {
                self.lastSyncedRemoteCommitSHA = remoteHeadSHA
            }
            self.aheadCount = 0
            self.behindCount = 0
            self.pendingPushDeletePaths = []

            let pulledTextFiles = collectWorkspaceTextFiles(at: extractedRoot)
            let pulledTextKeys = Set(pulledTextFiles.keys)
            let pulledBinaryHashes = await Task.detached(priority: .utility) {
                GitService.collectWorkspaceBinaryHashes(at: extractedRoot, excludingTextPaths: pulledTextKeys)
            }.value
            let latestCommit = GitCommitRecord(
                id: remoteHeadSHA.isEmpty ? String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(7)) : String(remoteHeadSHA.prefix(7)),
                message: "Pulled \(owner)/\(repo) (\(targetBranch))",
                author: owner,
                timestamp: Date(),
                snapshotFiles: pulledTextFiles,
                snapshotBinaryHashes: pulledBinaryHashes.isEmpty ? nil : pulledBinaryHashes
            )
            commits.insert(latestCommit, at: 0)
            if commits.count > 30 { commits = Array(commits.prefix(30)) }
            saveLocalRepoMeta(workspaceRoot: workspaceRoot)
            await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
            showGitSuccess(L10n.tr(
                "Đã Pull nhánh '\(targetBranch)' (+\(updatedCount) cập nhật, -\(removedCount) file xóa từ remote).",
                "Pulled '{0}' ({1} updated, {2} deleted upstream).", values: ["\(targetBranch)", "\(updatedCount)", "\(removedCount)"]))
            return true
        } catch {
            statusBanner = L10n.tr("Lỗi Git Pull: \(error.localizedDescription)", "Git Pull error: {0}", values: ["\(error.localizedDescription)"])
            return false
        }
    }

    public func refreshRemoteDivergence(workspaceRoot: URL) async {
        if NativeGit.exists(workspaceRoot) { return }
        loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        guard !lastSyncedRemoteCommitSHA.isEmpty,
              let (owner, repo) = parseGitHubOwnerRepo(remoteOriginURL) else {
            return
        }
        let pat = resolvedGitHubToken
        let rangeExpr = "\(lastSyncedRemoteCommitSHA)...\(currentBranch)"
        guard let url = githubAPIURL(pathSegments: ["repos", owner, repo, "compare", rangeExpr]) else { return }
        let req = makeGitHubRequest(url: url, pat: pat)
        guard let (data, resp) = try? await performBoundedGitHubRequest(req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        behindCount = (json["ahead_by"] as? Int) ?? 0
    }

    @discardableResult
    public func createAndCheckoutBranch(name: String, workspaceRoot: URL) async -> Bool {
        loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        guard !isBusy, aheadCount == 0, pendingPushDeletePaths.isEmpty else {
            statusBanner = L10n.tr("Hãy hoàn tất Push trước khi chuyển nhánh hoặc đổi remote.", "Finish pushing before switching branches or remotes.")
            return false
        }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidGitBranchName(clean) else {
            statusBanner = L10n.tr("Tên branch không hợp lệ (không chứa khoảng trắng hoặc '..').", "Invalid branch name.")
            return false
        }

        isBusy = true
        defer { isBusy = false }
        if !remoteOriginURL.isEmpty {
            let pat = resolvedGitHubToken
            let origin = remoteOriginURL
            let source = currentBranch
            let root = WorkspaceManager.canonicalPath(workspaceRoot)
            let failure = L10n.tr("Không thể xác minh nhánh trên GitHub.", "Could not verify the GitHub branch.")
            guard let (owner, repo) = parseGitHubOwnerRepo(origin), !pat.isEmpty,
                  let baseSHA = await fetchRemoteBranchHeadSHA(owner: owner, repo: repo, branch: source, pat: pat),
                  let url = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "refs"]),
                  lastLoadedMetaWorkspacePath == root, currentBranch == source, remoteOriginURL == origin else {
                statusBanner = failure
                return false
            }
            do {
                var req = makeGitHubRequest(url: url, method: "POST", pat: pat)
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: ["ref": "refs/heads/\(clean)", "sha": baseSHA])
                let (data, resp) = try await performBoundedGitHubRequest(req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 201, GitPushReceipt.matches(data, branch: clean, sha: baseSHA),
                      lastLoadedMetaWorkspacePath == root, currentBranch == source, remoteOriginURL == origin else {
                    statusBanner = githubErrorMessage(from: data, statusCode: code)
                    return false
                }
                lastSyncedRemoteCommitSHA = baseSHA
            } catch {
                statusBanner = error.localizedDescription
                return false
            }
        }

        currentBranch = clean
        guard saveLocalRepoMeta(workspaceRoot: workspaceRoot) else {
            loadLocalRepoMeta(workspaceRoot: workspaceRoot)
            return false
        }
        showGitSuccess(L10n.tr("Đã chuyển sang nhánh '\(clean)'.", "Switched to branch '{0}'.", values: ["\(clean)"]))
        return true
    }

    public func createPullRequest(title: String, body: String, head: String? = nil, base: String = "main") async -> String? {
        guard !isBusy else { return nil }
        let pat = resolvedGitHubToken
        guard !pat.isEmpty else {
            statusBanner = L10n.tr("Cần kết nối Tài khoản GitHub để tạo Pull Request.", "Connect your GitHub Account to create a Pull Request.")
            return nil
        }
        guard let (owner, repo) = parseGitHubOwnerRepo(remoteOriginURL),
              let url = githubAPIURL(pathSegments: ["repos", owner, repo, "pulls"]) else {
            statusBanner = L10n.tr("Workspace hiện chưa có Remote GitHub.", "No GitHub remote configured for this workspace.")
            return nil
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            statusBanner = L10n.tr("Nhập tiêu đề Pull Request.", "Enter a Pull Request title.")
            return nil
        }
        let sourceHead = (head?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? currentBranch
        let targetBase = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "main" : base.trimmingCharacters(in: .whitespacesAndNewlines)

        isBusy = true
        defer { isBusy = false }

        do {
            var req = makeGitHubRequest(url: url, method: "POST", pat: pat)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "title": cleanTitle,
                "body": body,
                "head": sourceHead,
                "base": targetBase
            ])
            let (data, resp) = try await performBoundedGitHubRequest(req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...201).contains(code),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let htmlURL = json["html_url"] as? String else {
                statusBanner = L10n.tr("Tạo PR thất bại: \(githubErrorMessage(from: data, statusCode: code))", "PR creation failed: {0}", values: ["\(githubErrorMessage(from: data, statusCode: code))"])
                return nil
            }
            statusBanner = L10n.tr("Đã tạo Pull Request thành công!", "Created Pull Request successfully!")
            return htmlURL
        } catch {
            statusBanner = L10n.tr("Lỗi tạo PR: \(error.localizedDescription)", "PR error: {0}", values: ["\(error.localizedDescription)"])
            return nil
        }
    }

    @discardableResult
    public func publishWorkspaceToNewRepo(
        name: String,
        description: String,
        isPrivate: Bool,
        workspaceRoot: URL
    ) async -> Bool {
        guard !isBusy else { return false }
        let native = NativeGit.exists(workspaceRoot)
        if native {
            guard await performNative(.status, root: workspaceRoot) != nil else { return false }
            guard remoteOriginURL.isEmpty, nativeState?.head.isEmpty == false else {
                statusBanner = "Git · Commit → origin → Push"
                return false
            }
        }
        isBusy = true
        statusBanner = L10n.tr("Đang tạo Repository '\(name)' trên GitHub...", "Creating repository '{0}' on GitHub...", values: ["\(name)"])
        do {
            let created = try await GitHubAccountService.shared.createRepository(
                name: name,
                description: description,
                isPrivate: isPrivate
            )
            if native {
                isBusy = false
                guard await performNative(.remote(created.cloneURL), root: workspaceRoot) != nil else { return false }
                return await performNative(.push, root: workspaceRoot) != nil
            }
            remoteOriginURL = created.cloneURL
            currentBranch = created.defaultBranch
            lastSyncedRemoteCommitSHA = ""
            aheadCount = 0
            behindCount = 0
            pendingPushDeletePaths = []
            lastLoadedMetaWorkspacePath = WorkspaceManager.canonicalPath(workspaceRoot)
            saveLocalRepoMeta(workspaceRoot: workspaceRoot)
            isBusy = false

            let pushed = await pushToGitHubREST(
                workspaceRoot: workspaceRoot,
                commitMessage: "Initial commit from 3012 Mobile IDE",
                force: false,
                pushAllWorkspaceFiles: true
            )
            return pushed
        } catch {
            isBusy = false
            statusBanner = L10n.tr("Publish thất bại: \(error.localizedDescription)", "Publish failed: {0}", values: ["\(error.localizedDescription)"])
            return false
        }
    }
}
