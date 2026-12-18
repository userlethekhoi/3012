import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

extension GitService {
    // MARK: - Clone GitHub Repository Directly on iOS (Supports Private & Public Repos via Redirect Sanitizer)
    public func cloneGitHubRepository(
        repoInput: String,
        into parentDocumentsURL: URL,
        branchOverride: String? = nil
    ) async -> URL? {
        guard !isBusy else { return nil }
        guard let (owner, repo) = parseGitHubOwnerRepo(repoInput) else {
            statusBanner = L10n.tr("Nhập dạng owner/repo hoặc https://github.com/owner/repo", "Enter owner/repo or https://github.com/owner/repo")
            return nil
        }
        guard let metaURL = githubAPIURL(pathSegments: ["repos", owner, repo]) else {
            statusBanner = L10n.tr("Tên repository không hợp lệ.", "Invalid repository name.")
            return nil
        }

        isBusy = true
        statusBanner = L10n.tr("Đang tải repository \(owner)/\(repo) từ GitHub...", "Cloning \(owner)/\(repo) from GitHub...")
        defer { isBusy = false }

        do {
            let pat = resolvedGitHubToken
            let metaReq = makeGitHubRequest(url: metaURL, pat: pat)
            let (metaData, metaResp) = try await performBoundedGitHubRequest(metaReq)
            let metaStatus = (metaResp as? HTTPURLResponse)?.statusCode ?? 0
            switch metaStatus {
            case 200...299:
                break
            case 401:
                statusBanner = L10n.tr("Token GitHub không hợp lệ hoặc đã hết hạn. Hãy đăng nhập lại trong GitHub Account.", "GitHub token expired or invalid (HTTP 401).")
                return nil
            case 403:
                statusBanner = L10n.tr("Token không đủ quyền truy cập \(owner)/\(repo) (cần scope repo hoặc Contents: Read).", "Insufficient GitHub permissions for \(owner)/\(repo) (HTTP 403).")
                return nil
            case 404:
                statusBanner = pat.isEmpty
                    ? L10n.tr("Không tìm thấy \(owner)/\(repo). Nếu là Private Repo, hãy kết nối Tài khoản GitHub trước.", "Repository \(owner)/\(repo) not found (connect GitHub Account if Private).")
                    : L10n.tr("Không tìm thấy \(owner)/\(repo) hoặc tài khoản chưa được cấp quyền truy cập.", "Repository \(owner)/\(repo) not found or unauthorized.")
                return nil
            default:
                statusBanner = L10n.tr("Lỗi đọc thông tin repo: \(githubErrorMessage(from: metaData, statusCode: metaStatus))", "Repo lookup failed: \(githubErrorMessage(from: metaData, statusCode: metaStatus))")
                return nil
            }

            var defaultBranch = "main"
            if let json = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any],
               let br = json["default_branch"] as? String, !br.isEmpty {
                defaultBranch = br
            }

            let cleanOverride = branchOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let cleanOverride, !cleanOverride.isEmpty, !isValidGitBranchName(cleanOverride) {
                statusBanner = L10n.tr("Nhánh không hợp lệ.", "Invalid branch name.")
                return nil
            }
            let targetBranch = (cleanOverride?.isEmpty == false) ? cleanOverride! : defaultBranch
            guard isValidGitBranchName(targetBranch) else {
                statusBanner = L10n.tr("Nhánh không hợp lệ.", "Invalid branch name.")
                return nil
            }
            let branchSegments = targetBranch.split(separator: "/").map(String.init)
            guard let zipEndpoint = githubAPIURL(pathSegments: ["repos", owner, repo, "zipball"] + branchSegments) else {
                statusBanner = L10n.tr("Nhánh không hợp lệ.", "Invalid branch name.")
                return nil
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
                if code == 404 {
                    statusBanner = L10n.tr("Repo \(owner)/\(repo) đang trống (chưa có commit trên nhánh '\(targetBranch)').", "Repository branch '\(targetBranch)' is empty or missing (HTTP 404).")
                } else {
                    statusBanner = L10n.tr("Tải archive thất bại (HTTP \(code)).", "Failed to download archive (HTTP \(code)).")
                }
                return nil
            }

            let remoteHeadSHA = await fetchRemoteBranchHeadSHA(owner: owner, repo: repo, branch: targetBranch, pat: pat) ?? ""

            let fm = FileManager.default
            let extractTemp = fm.temporaryDirectory.appendingPathComponent("gh_clone_\(UUID().uuidString)", isDirectory: true)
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
            try sanitizeExtractedCloneRoot(extractedRoot, inside: extractTemp)

            let parentCanon = WorkspaceManager.canonicalPath(parentDocumentsURL)
            let parentPrefix = parentCanon == "/" ? "/" : parentCanon + "/"
            var destination = parentDocumentsURL.appendingPathComponent(repo, isDirectory: true)
            if fm.fileExists(atPath: destination.path) {
                let existing = (try? fm.contentsOfDirectory(atPath: destination.path)) ?? []
                if existing.isEmpty {
                    try? fm.removeItem(at: destination)
                } else {
                    var suffix = 2
                    while fm.fileExists(atPath: parentDocumentsURL.appendingPathComponent("\(repo)-\(suffix)", isDirectory: true).path) {
                        suffix += 1
                    }
                    destination = parentDocumentsURL.appendingPathComponent("\(repo)-\(suffix)", isDirectory: true)
                }
            }
            guard WorkspaceManager.canonicalPath(destination).hasPrefix(parentPrefix) else {
                statusBanner = L10n.tr("Tên repository không hợp lệ.", "Invalid repository name.")
                return nil
            }
            try fm.moveItem(at: extractedRoot, to: destination)

            self.currentBranch = targetBranch
            self.remoteOriginURL = "https://github.com/\(owner)/\(repo).git"
            self.lastSyncedRemoteCommitSHA = remoteHeadSHA
            self.aheadCount = 0
            self.behindCount = 0
            self.pendingPushDeletePaths = []
            self.lastPushRejectedNonFastForward = false
            self.lastLoadedMetaWorkspacePath = WorkspaceManager.canonicalPath(destination)

            let initialFiles = collectWorkspaceTextFiles(at: destination)
            let initialTextKeys = Set(initialFiles.keys)
            let initialBinaryHashes = await Task.detached(priority: .utility) {
                GitService.collectWorkspaceBinaryHashes(at: destination, excludingTextPaths: initialTextKeys)
            }.value
            self.commits = [
                GitCommitRecord(
                    id: remoteHeadSHA.isEmpty ? "initial" : String(remoteHeadSHA.prefix(7)),
                    message: "Cloned \(owner)/\(repo) (\(targetBranch))",
                    author: owner,
                    timestamp: Date(),
                    snapshotFiles: initialFiles,
                    snapshotBinaryHashes: initialBinaryHashes.isEmpty ? nil : initialBinaryHashes
                )
            ]
            saveLocalRepoMeta(workspaceRoot: destination)
            await refreshStatus(workspaceRoot: destination, sshService: nil)
            statusBanner = L10n.tr(
                "Đã clone \(owner)/\(repo) (\(targetBranch)) vào \(destination.lastPathComponent).",
                "Cloned \(owner)/\(repo) (\(targetBranch)) to \(destination.lastPathComponent)."
            )
            return destination
        } catch {
            statusBanner = L10n.tr("Lỗi clone GitHub: \(error.localizedDescription)", "GitHub clone error: \(error.localizedDescription)")
            return nil
        }
    }
}
