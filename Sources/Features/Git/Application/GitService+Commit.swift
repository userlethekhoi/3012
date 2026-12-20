import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

extension GitService {
    // MARK: - Atomic Single-Commit Push via GitHub Git Data Tree API
    @discardableResult
    public func pushToGitHubREST(
        workspaceRoot: URL,
        commitMessage: String,
        force: Bool = false,
        pushAllWorkspaceFiles: Bool = false,
        bypassSecretGuard: Bool = false
    ) async -> Bool {
        guard !isBusy else { return false }
        loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        lastPushRejectedNonFastForward = false

        let pat = resolvedGitHubToken
        guard !pat.isEmpty else {
            statusBanner = L10n.tr("Hãy kết nối Tài khoản GitHub hoặc nhập Token (PAT) để Push.", "Connect your GitHub Account or enter a Token to push.")
            return false
        }
        guard let (owner, repo) = parseGitHubOwnerRepo(remoteOriginURL) else {
            statusBanner = L10n.tr("Chưa có Remote GitHub URL (owner/repo).", "No GitHub remote URL configured.")
            return false
        }

        isBusy = true
        statusBanner = L10n.tr("Đang đồng bộ nguyên tử lên \(owner)/\(repo) (\(currentBranch))...", "Pushing atomic commit to {0}/{1} ({2})...", values: ["\(owner)", "\(repo)", "\(currentBranch)"])
        defer { isBusy = false }

        if !pushAllWorkspaceFiles {
            await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
        }

        var upsertPaths: [String]
        var deletePaths: [String]
        if pushAllWorkspaceFiles {
            upsertPaths = collectWorkspacePushableRelativePaths(at: workspaceRoot)
            deletePaths = []
        } else {
            var upsertSet = Set(changedFiles.filter { $0.statusBadge != "D" }.map(\.relativePath))
            var deleteSet = Set(changedFiles.filter { $0.statusBadge == "D" }.map(\.relativePath))
            deleteSet.formUnion(pendingPushDeletePaths)

            if aheadCount > 0 {
                // User tapped "Commit All" before "Push": include committed workspace files alongside any new working-tree edits
                upsertSet.formUnion(collectWorkspacePushableRelativePaths(at: workspaceRoot))
            }
            deleteSet.subtract(upsertSet)
            upsertPaths = Array(upsertSet).sorted()
            deletePaths = Array(deleteSet).sorted()
        }

        guard !upsertPaths.isEmpty || !deletePaths.isEmpty else {
            statusBanner = L10n.tr("Không có thay đổi nào cần Push.", "Working tree is clean — nothing to push.")
            return false
        }

        if !bypassSecretGuard && BiometricVaultService.preCommitSecretGuardDefaultEnabled() && !upsertPaths.isEmpty {
            let pushFindings = await scanChangedFilesForSecretsAsync(
                in: workspaceRoot,
                maxFiles: max(200, upsertPaths.count),
                selectedPaths: Set(upsertPaths)
            )
            lastSecretGuardFindings = pushFindings
            if !pushFindings.isEmpty {
                statusBanner = formatBlockedSecretBanner(
                    actionVi: "Git Push",
                    actionEn: "Git Push",
                    findings: pushFindings
                )
                return false
            }
        } else {
            lastSecretGuardFindings = []
        }

        do {
            guard let (initialCommitSHA, bootstrappedFirstPath) = try await ensureRemoteBranchRefExists(
                owner: owner,
                repo: repo,
                branch: currentBranch,
                bootstrapCandidates: upsertPaths,
                workspaceRoot: workspaceRoot,
                commitMessage: commitMessage,
                pat: pat
            ) else {
                return false
            }

            if let bootstrappedFirstPath, upsertPaths.count == 1 && deletePaths.isEmpty && upsertPaths[0] == bootstrappedFirstPath {
                let ok = await finalizeSuccessfulPush(
                    commitSHA: initialCommitSHA,
                    commitMessage: commitMessage,
                    workspaceRoot: workspaceRoot,
                    owner: owner,
                    repo: repo,
                    uploadedCount: 1,
                    deletedCount: 0
                )
                await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
                return ok
            }

            // 1. Read commit object -> base tree SHA
            guard let commitURL = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "commits", initialCommitSHA]) else {
                statusBanner = "Invalid GitHub commit URL."
                return false
            }
            let (commitData, commitResp) = try await performBoundedGitHubRequest(makeGitHubRequest(url: commitURL, pat: pat))
            let commitHTTP = (commitResp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(commitHTTP),
                  let commitJSON = try? JSONSerialization.jsonObject(with: commitData) as? [String: Any],
                  let treeObj = commitJSON["tree"] as? [String: Any],
                  let baseTreeSHA = treeObj["sha"] as? String else {
                statusBanner = L10n.tr("Không đọc được commit trên GitHub: \(githubErrorMessage(from: commitData, statusCode: commitHTTP))", "Failed to read remote commit: {0}", values: ["\(githubErrorMessage(from: commitData, statusCode: commitHTTP))"])
                return false
            }

            // 2. Fetch existing remote tree paths & blob SHAs so we never send sha: null for untracked ghosts or re-upload identical blobs
            guard let remoteTreeURL = githubAPIURL(
                pathSegments: ["repos", owner, repo, "git", "trees", baseTreeSHA],
                queryItems: [URLQueryItem(name: "recursive", value: "1")]
            ) else {
                statusBanner = "Invalid GitHub tree URL."
                return false
            }
            let (remoteTreeData, remoteTreeResp) = try await performBoundedGitHubRequest(makeGitHubRequest(url: remoteTreeURL, pat: pat))
            let remoteTreeHTTP = (remoteTreeResp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(remoteTreeHTTP),
                  let remoteTreeJSON = try? JSONSerialization.jsonObject(with: remoteTreeData) as? [String: Any],
                  let remoteNodes = remoteTreeJSON["tree"] as? [[String: Any]] else {
                statusBanner = L10n.tr("Không đọc được cây file trên GitHub: \(githubErrorMessage(from: remoteTreeData, statusCode: remoteTreeHTTP))", "Failed to inspect remote tree: {0}", values: ["\(githubErrorMessage(from: remoteTreeData, statusCode: remoteTreeHTTP))"])
                return false
            }

            var remotePaths = Set<String>()
            var remoteBlobSHAs: [String: String] = [:]
            for node in remoteNodes {
                guard (node["type"] as? String) == "blob",
                      let path = node["path"] as? String else { continue }
                remotePaths.insert(path)
                if let sha = node["sha"] as? String {
                    remoteBlobSHAs[path] = sha
                }
            }

            // 3. Create Git blobs for new/changed files
            guard let blobsURL = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "blobs"]) else { return false }
            var treeEntries: [[String: Any]] = []
            var uploadedCount = 0
            var skippedLargeCount = 0

            for relPath in upsertPaths {
                let readRes = Self.readBoundedRegularWorkspaceFile(
                    relativePath: relPath,
                    workspaceRoot: workspaceRoot,
                    maxBytes: 2_000_000
                )
                if readRes.exceededLimit {
                    skippedLargeCount += 1
                    continue
                }
                guard let fileData = readRes.data else { continue }
                let localSHA1 = gitBlobSHA1(for: fileData)
                if remoteBlobSHAs[relPath] == localSHA1 {
                    continue
                }

                let blobPayload: [String: Any] = [
                    "content": fileData.base64EncodedString(),
                    "encoding": "base64"
                ]
                var blobReq = makeGitHubRequest(url: blobsURL, method: "POST", pat: pat)
                blobReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                blobReq.httpBody = try JSONSerialization.data(withJSONObject: blobPayload)

                let (blobData, blobResp) = try await performBoundedGitHubRequest(blobReq)
                let blobHTTP = (blobResp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(blobHTTP),
                      let blobJSON = try? JSONSerialization.jsonObject(with: blobData) as? [String: Any],
                      let blobSHA = blobJSON["sha"] as? String else {
                    statusBanner = L10n.tr(
                        "Lỗi upload blob '\(relPath)': \(githubErrorMessage(from: blobData, statusCode: blobHTTP))",
                        "Failed uploading blob '{0}': {1}", values: ["\(relPath)", "\(githubErrorMessage(from: blobData, statusCode: blobHTTP))"])
                    return false
                }
                treeEntries.append([
                    "path": relPath,
                    "mode": "100644",
                    "type": "blob",
                    "sha": blobSHA
                ])
                uploadedCount += 1
            }

            var deletedCount = 0
            for delPath in deletePaths where remotePaths.contains(delPath) {
                treeEntries.append([
                    "path": delPath,
                    "mode": "100644",
                    "type": "blob",
                    "sha": NSNull()
                ])
                deletedCount += 1
            }

            if treeEntries.isEmpty {
                if bootstrappedFirstPath != nil {
                    let ok = await finalizeSuccessfulPush(
                        commitSHA: initialCommitSHA,
                        commitMessage: commitMessage,
                        workspaceRoot: workspaceRoot,
                        owner: owner,
                        repo: repo,
                        uploadedCount: 1,
                        deletedCount: 0,
                        skippedLargeCount: skippedLargeCount
                    )
                    await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
                    return ok
                }
                if skippedLargeCount > 0 {
                    statusBanner = L10n.tr(
                        "Không thể Push qua GitHub REST API: \(skippedLargeCount) file thay đổi vượt quá giới hạn 2 MB. Hãy dùng Git SSH hoặc loại trừ file lớn.",
                        "Cannot push via GitHub REST API: {0} changed file(s) exceed the 2 MiB REST push limit. Use SSH Git or exclude large files.", values: ["\(skippedLargeCount)"])
                    return false
                }
                aheadCount = 0
                pendingPushDeletePaths = []
                lastSyncedRemoteCommitSHA = initialCommitSHA
                saveLocalRepoMeta(workspaceRoot: workspaceRoot)
                await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
                statusBanner = L10n.tr(
                    "Code trên máy đã trùng khớp hoàn toàn với GitHub (\(owner)/\(repo)).",
                    "Remote {0}/{1} is already up to date.", values: ["\(owner)", "\(repo)"])
                return true
            }

            // 4. Create new tree
            guard let createTreeURL = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "trees"]) else { return false }
            let treeBody: [String: Any] = [
                "base_tree": baseTreeSHA,
                "tree": treeEntries
            ]
            var treeReq = makeGitHubRequest(url: createTreeURL, method: "POST", pat: pat)
            treeReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            treeReq.httpBody = try JSONSerialization.data(withJSONObject: treeBody)

            let (newTreeData, newTreeResp) = try await performBoundedGitHubRequest(treeReq)
            let newTreeHTTP = (newTreeResp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(newTreeHTTP),
                  let newTreeJSON = try? JSONSerialization.jsonObject(with: newTreeData) as? [String: Any],
                  let newTreeSHA = newTreeJSON["sha"] as? String else {
                statusBanner = L10n.tr("Tạo Git Tree thất bại: \(githubErrorMessage(from: newTreeData, statusCode: newTreeHTTP))", "Failed creating Git tree: {0}", values: ["\(githubErrorMessage(from: newTreeData, statusCode: newTreeHTTP))"])
                return false
            }

            // 5. Create atomic commit
            guard let createCommitURL = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "commits"]) else { return false }
            let finalMessage = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Sync from 3012 Mobile IDE"
                : commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            var commitBody: [String: Any] = [
                "message": finalMessage,
                "tree": newTreeSHA,
                "parents": [initialCommitSHA]
            ]
            if let acct = GitHubAccountService.shared.activeAccount, !acct.email.isEmpty {
                commitBody["author"] = [
                    "name": acct.name.isEmpty ? acct.login : acct.name,
                    "email": acct.email
                ]
            }

            var newCommitReq = makeGitHubRequest(url: createCommitURL, method: "POST", pat: pat)
            newCommitReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            newCommitReq.httpBody = try JSONSerialization.data(withJSONObject: commitBody)

            let (newCommitData, newCommitResp) = try await performBoundedGitHubRequest(newCommitReq)
            let newCommitHTTP = (newCommitResp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(newCommitHTTP),
                  let newCommitJSON = try? JSONSerialization.jsonObject(with: newCommitData) as? [String: Any],
                  let newCommitSHA = newCommitJSON["sha"] as? String else {
                statusBanner = L10n.tr("Tạo Commit thất bại: \(githubErrorMessage(from: newCommitData, statusCode: newCommitHTTP))", "Failed creating commit: {0}", values: ["\(githubErrorMessage(from: newCommitData, statusCode: newCommitHTTP))"])
                return false
            }

            // 6. Fast-forward (or force) branch ref
            let branchSegments = currentBranch.split(separator: "/").map(String.init)
            guard let patchRefURL = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "refs", "heads"] + branchSegments) else { return false }
            let patchBody: [String: Any] = [
                "sha": newCommitSHA,
                "force": force
            ]
            var patchReq = makeGitHubRequest(url: patchRefURL, method: "PATCH", pat: pat)
            patchReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            patchReq.httpBody = try JSONSerialization.data(withJSONObject: patchBody)

            let (patchData, patchResp) = try await performBoundedGitHubRequest(patchReq)
            let patchHTTP = (patchResp as? HTTPURLResponse)?.statusCode ?? 0
            if patchHTTP == 422 && !force {
                lastPushRejectedNonFastForward = true
                statusBanner = L10n.tr(
                    "Push bị từ chối (Non-fast-forward): Remote có commit mới hơn. Hãy Pull trước hoặc bấm Force Push.",
                    "Push rejected (non-fast-forward): remote has newer commits. Pull first or Force Push."
                )
                return false
            }
            guard (200...299).contains(patchHTTP) else {
                statusBanner = L10n.tr("Cập nhật nhánh thất bại: \(githubErrorMessage(from: patchData, statusCode: patchHTTP))", "Failed updating branch ref: {0}", values: ["\(githubErrorMessage(from: patchData, statusCode: patchHTTP))"])
                return false
            }

            let ok = await finalizeSuccessfulPush(
                commitSHA: newCommitSHA,
                commitMessage: finalMessage,
                workspaceRoot: workspaceRoot,
                owner: owner,
                repo: repo,
                uploadedCount: uploadedCount,
                deletedCount: deletedCount,
                skippedLargeCount: skippedLargeCount
            )
            await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
            return ok
        } catch {
            statusBanner = L10n.tr("Lỗi Git Push: \(error.localizedDescription)", "Git Push error: {0}", values: ["\(error.localizedDescription)"])
            return false
        }
    }

    private func finalizeSuccessfulPush(
        commitSHA: String,
        commitMessage: String,
        workspaceRoot: URL,
        owner: String,
        repo: String,
        uploadedCount: Int,
        deletedCount: Int,
        skippedLargeCount: Int = 0
    ) async -> Bool {
        let finalMsg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Sync from 3012 Mobile IDE"
            : commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let authorName = GitHubAccountService.shared.activeAccount?.login ?? "3012 Mobile Dev"
        let snapshotFiles = collectWorkspaceTextFiles(at: workspaceRoot)
        let textKeys = Set(snapshotFiles.keys)
        let binaryHashes = await Task.detached(priority: .utility) {
            GitService.collectWorkspaceBinaryHashes(at: workspaceRoot, excludingTextPaths: textKeys)
        }.value
        let record = GitCommitRecord(
            id: String(commitSHA.prefix(7)),
            message: finalMsg,
            author: authorName,
            timestamp: Date(),
            snapshotFiles: snapshotFiles,
            snapshotBinaryHashes: binaryHashes.isEmpty ? nil : binaryHashes
        )
        commits.insert(record, at: 0)
        if commits.count > 30 {
            commits = Array(commits.prefix(30))
        }
        lastSyncedRemoteCommitSHA = commitSHA
        aheadCount = 0
        behindCount = 0
        pendingPushDeletePaths = []
        lastPushRejectedNonFastForward = false
        saveLocalRepoMeta(workspaceRoot: workspaceRoot)

        var summary = L10n.tr(
            "Đã Push 1 commit [\(String(commitSHA.prefix(7)))] (+\(uploadedCount) / -\(deletedCount) file) lên \(owner)/\(repo).",
            "Pushed atomic commit [{0}] (+{1} / -{2}) to {3}/{4}.", values: ["\(String(commitSHA.prefix(7)))", "\(uploadedCount)", "\(deletedCount)", "\(owner)", "\(repo)"])
        if skippedLargeCount > 0 {
            summary += L10n.tr(" (Bỏ qua \(skippedLargeCount) file >2MB)", " (Skipped {0} files >2MB)", values: ["\(skippedLargeCount)"])
        }
        statusBanner = summary
        return true
    }

    private func ensureRemoteBranchRefExists(
        owner: String,
        repo: String,
        branch: String,
        bootstrapCandidates: [String],
        workspaceRoot: URL,
        commitMessage: String,
        pat: String
    ) async throws -> (commitSHA: String, bootstrappedPath: String?)? {
        let branchSegments = branch.split(separator: "/").map(String.init)
        guard let refURL = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "ref", "heads"] + branchSegments) else {
            return nil
        }
        let (refData, refResp) = try await performBoundedGitHubRequest(makeGitHubRequest(url: refURL, pat: pat))
        let refHTTP = (refResp as? HTTPURLResponse)?.statusCode ?? 0
        if (200...299).contains(refHTTP),
           let json = try? JSONSerialization.jsonObject(with: refData) as? [String: Any],
           let obj = json["object"] as? [String: Any],
           let sha = obj["sha"] as? String {
            return (sha, nil)
        }

        // Check if repo has a default branch we can branch from, OR is completely empty
        if let repoURL = githubAPIURL(pathSegments: ["repos", owner, repo]),
           let (repoData, repoResp) = try? await performBoundedGitHubRequest(makeGitHubRequest(url: repoURL, pat: pat)),
           let repoHTTP = (repoResp as? HTTPURLResponse)?.statusCode,
           (200...299).contains(repoHTTP),
           let repoJSON = try? JSONSerialization.jsonObject(with: repoData) as? [String: Any],
           let defaultBranch = repoJSON["default_branch"] as? String,
           defaultBranch != branch {
            let defSegs = defaultBranch.split(separator: "/").map(String.init)
            if let defRefURL = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "ref", "heads"] + defSegs),
               let (defData, defResp) = try? await performBoundedGitHubRequest(makeGitHubRequest(url: defRefURL, pat: pat)),
               let defHTTP = (defResp as? HTTPURLResponse)?.statusCode,
               (200...299).contains(defHTTP),
               let defJSON = try? JSONSerialization.jsonObject(with: defData) as? [String: Any],
               let defObj = defJSON["object"] as? [String: Any],
               let baseSHA = defObj["sha"] as? String,
               let createRefsURL = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "refs"]) {
                var createReq = makeGitHubRequest(url: createRefsURL, method: "POST", pat: pat)
                createReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                createReq.httpBody = try JSONSerialization.data(withJSONObject: [
                    "ref": "refs/heads/\(branch)",
                    "sha": baseSHA
                ])
                let (_, cResp) = try await performBoundedGitHubRequest(createReq)
                if let cHTTP = (cResp as? HTTPURLResponse)?.statusCode, (200...201).contains(cHTTP) {
                    return (baseSHA, nil)
                }
            }
        }

        // Completely empty repository (HTTP 404/409): bootstrap first eligible file via Contents API so Git Data API unlocks
        if refHTTP == 404 || refHTTP == 409, !bootstrapCandidates.isEmpty {
            var skippedLargeBootstrapCount = 0
            for candidatePath in bootstrapCandidates {
                let candidateRead = Self.readBoundedRegularWorkspaceFile(
                    relativePath: candidatePath,
                    workspaceRoot: workspaceRoot,
                    maxBytes: 2_000_000
                )
                if candidateRead.exceededLimit {
                    skippedLargeBootstrapCount += 1
                    continue
                }
                guard let candidateData = candidateRead.data,
                      let contentsURL = githubAPIURL(pathSegments: ["repos", owner, repo, "contents"] + candidatePath.split(separator: "/").map(String.init)) else {
                    continue
                }
                let putBody: [String: Any] = [
                    "message": commitMessage.isEmpty ? "Initial commit from 3012 Mobile IDE" : commitMessage,
                    "content": candidateData.base64EncodedString(),
                    "branch": branch
                ]
                var putReq = makeGitHubRequest(url: contentsURL, method: "PUT", pat: pat)
                putReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                putReq.httpBody = try JSONSerialization.data(withJSONObject: putBody)
                let (putData, putResp) = try await performBoundedGitHubRequest(putReq)
                let putHTTP = (putResp as? HTTPURLResponse)?.statusCode ?? 0
                if (200...201).contains(putHTTP),
                   let putJSON = try? JSONSerialization.jsonObject(with: putData) as? [String: Any],
                   let commitObj = putJSON["commit"] as? [String: Any],
                   let sha = commitObj["sha"] as? String {
                    return (sha, candidatePath)
                }
                statusBanner = L10n.tr("Không khởi tạo được repo trống: \(githubErrorMessage(from: putData, statusCode: putHTTP))", "Failed bootstrapping empty repo: {0}", values: ["\(githubErrorMessage(from: putData, statusCode: putHTTP))"])
                return nil
            }
            if skippedLargeBootstrapCount > 0 {
                statusBanner = L10n.tr(
                    "Không thể khởi tạo repo trống qua GitHub REST API: \(skippedLargeBootstrapCount) file vượt quá giới hạn 2 MB. Hãy dùng Git SSH hoặc thêm file nhỏ hơn 2 MB.",
                    "Cannot bootstrap empty repository via GitHub REST API: {0} file(s) exceed the 2 MiB REST limit. Use SSH Git or add a file under 2 MiB.", values: ["\(skippedLargeBootstrapCount)"])
                return nil
            }
        }

        statusBanner = L10n.tr("Không đọc được nhánh '\(branch)': \(githubErrorMessage(from: refData, statusCode: refHTTP))", "Failed reading branch '{0}': {1}", values: ["\(branch)", "\(githubErrorMessage(from: refData, statusCode: refHTTP))"])
        return nil
    }
}
