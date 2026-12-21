import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

extension GitService {
    private static func isValidGitHubIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 100, value != ".", value != ".." else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
                || scalar.value == 95
                || scalar.value == 46
                || scalar.value == 45
        }
    }

    func parseGitHubOwnerRepo(_ raw: String) -> (String, String)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasSuffix(".git") {
            cleaned = String(cleaned.dropLast(4))
        }
        if let range = cleaned.range(of: "github.com/") {
            cleaned = String(cleaned[range.upperBound...])
        } else if let colonRange = cleaned.range(of: "github.com:") {
            cleaned = String(cleaned[colonRange.upperBound...])
        }
        if let qIdx = cleaned.firstIndex(of: "?") {
            cleaned = String(cleaned[..<qIdx])
        }
        if let hIdx = cleaned.firstIndex(of: "#") {
            cleaned = String(cleaned[..<hIdx])
        }
        let comps = cleaned.split(separator: "/").map(String.init)
        guard comps.count >= 2 else { return nil }
        let owner = comps[0]
        let repo = comps[1]
        guard Self.isValidGitHubIdentifier(owner),
              Self.isValidGitHubIdentifier(repo) else {
            return nil
        }
        return (owner, repo)
    }

    nonisolated static let ignoredWorkspaceEntries: Set<String> = [
        ".git", ".3012", ".3012meta", ".ExternalMirror",
        ".3012git.json", ".3012baseline.json", ".3012deleted.json",
        ".DS_Store", "__MACOSX", "node_modules", ".build", "DerivedData", "packages"
    ]

    func collectWorkspaceTextFiles(at root: URL) -> [String: String] {
        var map: [String: String] = [:]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else { return map }

        let rootCanon = WorkspaceManager.canonicalPath(root)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        for case let fileURL as URL in enumerator {
            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) { continue }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = fileURL.lastPathComponent
            if Self.ignoredWorkspaceEntries.contains(name) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }

            guard let text = TextFileTransaction.readSnapshot(at: fileURL) else { continue }
            let fileCanon = WorkspaceManager.canonicalPath(fileURL)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            if WorkspaceManager.isSafeRelativeSyncPath(rel) {
                map[rel] = text
            }
        }
        return map
    }

    func collectWorkspacePushableRelativePaths(at root: URL) -> [String] {
        var list: [String] = []
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else { return list }

        let rootCanon = WorkspaceManager.canonicalPath(root)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        for case let fileURL as URL in enumerator {
            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) { continue }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = fileURL.lastPathComponent
            if Self.ignoredWorkspaceEntries.contains(name) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }

            let fileCanon = WorkspaceManager.canonicalPath(fileURL)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            if WorkspaceManager.isSafeRelativeSyncPath(rel) {
                list.append(rel)
            }
        }
        return list.sorted()
    }

    public func selectBranch(_ branch: String, workspaceRoot: URL) {
        let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidGitBranchName(trimmed) else { return }
        if lastLoadedMetaWorkspacePath != WorkspaceManager.canonicalPath(workspaceRoot) {
            loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        }
        guard self.currentBranch != trimmed else { return }
        guard !isBusy, aheadCount == 0, pendingPushDeletePaths.isEmpty else {
            statusBanner = L10n.tr("Hãy hoàn tất Push trước khi chuyển nhánh hoặc đổi remote.", "Finish pushing before switching branches or remotes.")
            return
        }
        statusBanner = ""
        self.currentBranch = trimmed
        self.lastSyncedRemoteCommitSHA = ""
        self.aheadCount = 0
        self.behindCount = 0
        guard saveLocalRepoMeta(workspaceRoot: workspaceRoot) else {
            loadLocalRepoMeta(workspaceRoot: workspaceRoot)
            return
        }
        Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            await self.refreshRemoteDivergence(workspaceRoot: workspaceRoot)
        }
    }

    public func setRemoteOriginURL(_ rawURL: String, workspaceRoot: URL) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if lastLoadedMetaWorkspacePath != WorkspaceManager.canonicalPath(workspaceRoot) {
            loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        }
        guard self.remoteOriginURL != trimmed else { return }
        guard !isBusy, remoteOriginURL.isEmpty || (aheadCount == 0 && pendingPushDeletePaths.isEmpty) else {
            statusBanner = L10n.tr("Hãy hoàn tất Push trước khi chuyển nhánh hoặc đổi remote.", "Finish pushing before switching branches or remotes.")
            return
        }
        let firstLink = remoteOriginURL.isEmpty && !trimmed.isEmpty
        statusBanner = ""
        self.remoteOriginURL = trimmed
        self.lastSyncedRemoteCommitSHA = ""
        if !firstLink { self.aheadCount = 0 }
        self.behindCount = 0
        guard saveLocalRepoMeta(workspaceRoot: workspaceRoot) else {
            loadLocalRepoMeta(workspaceRoot: workspaceRoot)
            return
        }
        if !trimmed.isEmpty {
            Task { @MainActor [weak self] () -> Void in
                guard let self else { return }
                await self.refreshRemoteDivergence(workspaceRoot: workspaceRoot)
            }
        }
    }

    func loadLocalRepoMeta(workspaceRoot: URL) {
        let canonRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let isWorkspaceSwitch = (lastLoadedMetaWorkspacePath != canonRoot)
        if isWorkspaceSwitch { statusBanner = "" }
        lastLoadedMetaWorkspacePath = canonRoot

        let metaURL = metaFileURL(for: workspaceRoot)
        let legacyURL = workspaceRoot.appendingPathComponent(".3012git.json")
        let hasAppSupportMeta = FileManager.default.fileExists(atPath: metaURL.path)
        let loadedFromLegacy = !hasAppSupportMeta
        let metaData: Data? = hasAppSupportMeta
            ? (try? Data(contentsOf: metaURL))
            : readBoundedRegularFileData(at: legacyURL)
        if let data = metaData,
           let decoded = try? JSONDecoder().decode(StoredRepoMeta.self, from: data) {
            self.currentBranch = decoded.branch
            self.remoteOriginURL = loadedFromLegacy ? "" : decoded.remoteURL
            self.commits = decoded.commits
            self.lastSyncedRemoteCommitSHA = loadedFromLegacy ? "" : (decoded.lastSyncedRemoteCommitSHA ?? "")
            self.aheadCount = loadedFromLegacy ? 0 : (decoded.localAheadCount ?? 0)
            self.pendingPushDeletePaths = loadedFromLegacy ? [] : (decoded.pendingPushDeletePaths ?? [])
            if isWorkspaceSwitch {
                self.changedFiles = []
                self.behindCount = 0
            }
        } else {
            self.currentBranch = "main"
            self.remoteOriginURL = ""
            self.commits = []
            self.lastSyncedRemoteCommitSHA = ""
            self.aheadCount = 0
            self.pendingPushDeletePaths = []
            if isWorkspaceSwitch {
                self.changedFiles = []
                self.behindCount = 0
            }
        }
    }

    @discardableResult
    func saveLocalRepoMeta(workspaceRoot: URL) -> Bool {
        let meta = StoredRepoMeta(
            branch: currentBranch,
            remoteURL: remoteOriginURL,
            commits: commits,
            lastSyncedRemoteCommitSHA: lastSyncedRemoteCommitSHA,
            localAheadCount: aheadCount,
            pendingPushDeletePaths: pendingPushDeletePaths
        )
        do {
            let data = try JSONEncoder().encode(meta)
            try data.write(to: metaFileURL(for: workspaceRoot), options: .atomic)
            return true
        } catch {
            statusBanner = L10n.tr("Không lưu được trạng thái Git trên máy.", "Could not save local Git state.") + " " + error.localizedDescription
            return false
        }
    }
}
