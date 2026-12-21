import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

@MainActor
public final class GitService: ObservableObject {
    @Published var nativeState: NativeGitState?
    @Published var nativeRoot: URL?
    @Published public var changedFiles: [GitChangedFile] = []
    @Published public var commits: [GitCommitRecord] = []
    @Published public var currentBranch: String = "main"
    @Published public var remoteOriginURL: String = ""
    @Published public var statusBanner: String = "" {
        didSet {
            bannerExpiry?.cancel()
            bannerExpiry = nil
            verifiedCommitURL = nil
        }
    }
    @Published private(set) var verifiedCommitURL: URL?
    private var bannerExpiry: Task<Void, Never>?

    func showGitSuccess(_ message: String, commitURL: URL? = nil) {
        statusBanner = message
        verifiedCommitURL = commitURL
        bannerExpiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.statusBanner = ""
        }
    }

    @Published public internal(set) var isBusy: Bool = false
    @Published public var aheadCount: Int = 0
    @Published public var behindCount: Int = 0
    @Published public var lastSyncedRemoteCommitSHA: String = ""
    @Published public internal(set) var lastSecretGuardFindings: [SecretFinding] = []

    var pendingPushDeletePaths: [String] = []
    var lastLoadedMetaWorkspacePath: String = ""

    private let archiveSessionBox = GitArchiveSessionBox()

    public var githubToken: String {
        get { KeychainVault.loadString(forKey: "git.github.pat") ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                KeychainVault.delete(forKey: "git.github.pat")
            } else {
                KeychainVault.saveString(trimmed, forKey: "git.github.pat")
            }
        }
    }

    public var resolvedGitHubToken: String {
        let acctToken = GitHubAccountService.shared.activeToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !acctToken.isEmpty {
            return acctToken
        }
        return githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init() {}

    deinit {
        archiveSessionBox.invalidateAndCancel()
    }

    nonisolated func performBoundedGitHubRequest(
        _ request: URLRequest,
        maxBytes: Int = 10 * 1024 * 1024
    ) async throws -> (Data, URLResponse) {
        let session = archiveSessionBox.getOrCreate()
        let taskDelegate = GitHubRedirectSanitizerDelegate()
        let (asyncBytes, response) = try await session.bytes(for: request, delegate: taskDelegate)
        if let finalURL = response.url,
           !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(finalURL.absoluteString) {
            asyncBytes.task.cancel()
            throw NSError(domain: "GitService", code: -1003, userInfo: [
                NSLocalizedDescriptionKey: "Blocked redirect to untrusted or non-public URL."
            ])
        }
        if response.expectedContentLength > Int64(maxBytes) {
            asyncBytes.task.cancel()
            throw NSError(domain: "GitService", code: -1004, userInfo: [
                NSLocalizedDescriptionKey: "GitHub API response exceeds \(maxBytes / (1024 * 1024)) MiB limit."
            ])
        }
        var data = Data()
        if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxBytes) {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in asyncBytes {
            try Task.checkCancellation()
            if data.count >= maxBytes {
                asyncBytes.task.cancel()
                throw NSError(domain: "GitService", code: -1004, userInfo: [
                    NSLocalizedDescriptionKey: "GitHub API response exceeds \(maxBytes / (1024 * 1024)) MiB limit."
                ])
            }
            data.append(byte)
        }
        let metricsVerified = await taskDelegate.waitForMetricsIfNeeded()
        if !metricsVerified || taskDelegate.didConnectToNonPublicIP {
            throw NSError(domain: "GitService", code: -1003, userInfo: [
                NSLocalizedDescriptionKey: "Blocked connection to non-public peer IP address."
            ])
        }
        return (data, response)
    }

    nonisolated func performBoundedGitHubDownloadToTempFile(
        _ request: URLRequest,
        maxBytes: Int64 = 150 * 1024 * 1024,
        progress: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> (URL?, URLResponse) {
        let session = archiveSessionBox.getOrCreate()
        let taskDelegate = GitHubRedirectSanitizerDelegate()
        let (asyncBytes, response) = try await session.bytes(for: request, delegate: taskDelegate)
        if let finalURL = response.url,
           !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(finalURL.absoluteString) {
            asyncBytes.task.cancel()
            throw NSError(domain: "GitService", code: -1003, userInfo: [
                NSLocalizedDescriptionKey: "Blocked redirect to untrusted or non-public URL."
            ])
        }
        if response.expectedContentLength > maxBytes {
            asyncBytes.task.cancel()
            throw NSError(domain: "GitService", code: -1004, userInfo: [
                NSLocalizedDescriptionKey: "GitHub archive exceeds \(maxBytes / (1024 * 1024)) MiB limit."
            ])
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            asyncBytes.task.cancel()
            let metricsVerified = await taskDelegate.waitForMetricsIfNeeded()
            if !metricsVerified || taskDelegate.didConnectToNonPublicIP {
                throw NSError(domain: "GitService", code: -1003, userInfo: [
                    NSLocalizedDescriptionKey: "Blocked connection to non-public peer IP address."
                ])
            }
            return (nil, response)
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("3012_gh_zip_\(UUID().uuidString).zip")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            asyncBytes.task.cancel()
            throw NSError(domain: "GitService", code: -1005, userInfo: [
                NSLocalizedDescriptionKey: "Could not create temporary download file."
            ])
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var totalWritten: Int64 = 0
        var chunk = Data()
        chunk.reserveCapacity(65_536)
        do {
            defer { try? handle.close() }
            for try await byte in asyncBytes {
                if (totalWritten & 0xFFF) == 0 {
                    try Task.checkCancellation()
                }
                if totalWritten >= maxBytes {
                    asyncBytes.task.cancel()
                    throw NSError(domain: "GitService", code: -1004, userInfo: [
                        NSLocalizedDescriptionKey: "GitHub archive exceeds \(maxBytes / (1024 * 1024)) MiB limit."
                    ])
                }
                chunk.append(byte)
                totalWritten += 1
                if totalWritten % 1048576 == 0, let progress {
                    let total = response.expectedContentLength
                    let suffix = total > 0 ? " (\(min(100, totalWritten * 100 / total))%)" : ""
                    await progress("↓ \(totalWritten / 1048576) MiB\(suffix)")
                }
                if chunk.count >= 65_536 {
                    try Task.checkCancellation()
                    try handle.write(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            if !chunk.isEmpty {
                try handle.write(contentsOf: chunk)
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }

        let metricsVerified = await taskDelegate.waitForMetricsIfNeeded()
        if !metricsVerified || taskDelegate.didConnectToNonPublicIP {
            try? FileManager.default.removeItem(at: tempURL)
            throw NSError(domain: "GitService", code: -1003, userInfo: [
                NSLocalizedDescriptionKey: "Blocked connection to non-public peer IP address."
            ])
        }
        return (tempURL, response)
    }

    nonisolated static func openRegularFileDescriptor(_ url: URL) -> (fd: Int32, size: Int64)? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            _ = Darwin.close(fd)
            return nil
        }
        return (fd, st.st_size)
    }

    static func readBoundedRegularWorkspaceFile(
        relativePath: String,
        workspaceRoot: URL,
        maxBytes: Int = 2_000_000
    ) -> (data: Data?, exceededLimit: Bool) {
        guard AgentFilePatchEngine.isSafeRelativePath(relativePath),
              !GitSecretScanHelper.hasSymlinkInRelativeChain(relativePath, under: workspaceRoot) else {
            return (nil, false)
        }
        let fileURL = workspaceRoot.appendingPathComponent(relativePath)
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard WorkspaceManager.canonicalPath(fileURL).hasPrefix(rootPrefix) else {
            return (nil, false)
        }
        guard let (fd, size) = openRegularFileDescriptor(fileURL) else {
            return (nil, false)
        }
        defer { _ = Darwin.close(fd) }
        if size > Int64(maxBytes) {
            return (nil, true)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? (handle.read(upToCount: maxBytes + 1) ?? Data()) else {
            return (nil, false)
        }
        if data.count > maxBytes {
            return (nil, true)
        }
        return (data, false)
    }

    private func workspaceMetaDirectory(for workspaceRoot: URL) -> URL {
        WorkspaceManager.metaDirectory(for: workspaceRoot)
    }

    func makeGitHubRequest(url: URL, method: String = "GET", pat: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue("3012-Mobile-IDE/5.2", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let cleanPAT = pat.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPAT.isEmpty {
            req.setValue("Bearer \(cleanPAT)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    func isValidGitBranchName(_ branch: String) -> Bool {
        let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(".."),
              !trimmed.contains("\\"),
              !trimmed.contains("\0"),
              !trimmed.hasPrefix("/"),
              !trimmed.hasSuffix("/"),
              !trimmed.contains("//"),
              !trimmed.contains(where: { $0.isWhitespace }) else {
            return false
        }
        let segments = trimmed.split(separator: "/").map(String.init)
        return !segments.isEmpty && segments.allSatisfy { $0 != "." && $0 != ".." }
    }

    func githubAPIURL(pathSegments: [String], queryItems: [URLQueryItem] = []) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        var cleaned: [String] = []
        for rawSegment in pathSegments {
            let trimmed = rawSegment.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty,
                  !trimmed.contains("\\"),
                  !trimmed.contains("\0") else {
                return nil
            }
            let subParts = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            for part in subParts {
                guard !part.isEmpty, part != ".", part != ".." else {
                    return nil
                }
                cleaned.append(part)
            }
        }
        guard !cleaned.isEmpty else { return nil }
        components.path = "/" + cleaned.joined(separator: "/")
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url
    }

    func metaFileURL(for workspaceRoot: URL) -> URL {
        workspaceMetaDirectory(for: workspaceRoot).appendingPathComponent("git.json")
    }

    func readBoundedRegularFileData(at url: URL, maxBytes: Int = 8 * 1024 * 1024) -> Data? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes) else {
            return nil
        }
        let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? (fh.read(upToCount: maxBytes + 1) ?? Data()),
              data.count <= maxBytes else {
            return nil
        }
        return data
    }

    struct StoredRepoMeta: Codable {
        var branch: String
        var remoteURL: String
        var commits: [GitCommitRecord]
        var lastSyncedRemoteCommitSHA: String?
        var localAheadCount: Int?
        var pendingPushDeletePaths: [String]?
    }

    func gitBlobSHA1(for data: Data) -> String {
        var payload = Data("blob \(data.count)\0".utf8)
        payload.append(data)
        let digest = Insecure.SHA1.hash(data: payload)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func githubErrorMessage(from data: Data, statusCode: Int) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let msg = json["message"] as? String, !msg.isEmpty {
            return "\(msg) (HTTP \(statusCode))"
        }
        return "HTTP \(statusCode)"
    }

    public func refreshStatus(workspaceRoot: URL, sshService: SSHWorkspaceService?) async {
        if let ssh = sshService, ssh.isConnected,
           let boundRemote = ssh.remoteDirectoryBound(to: workspaceRoot) {
            let safeDir = boundRemote.replacingOccurrences(of: "'", with: "'\\''")
            let raw = await ssh.executeCommandOnVPS("cd '\(safeDir)' && git rev-parse --abbrev-ref HEAD 2>/dev/null && echo '---SPLIT---' && git status --porcelain 2>/dev/null")
            if raw.contains("---SPLIT---") {
                let parts = raw.components(separatedBy: "---SPLIT---")
                let branch = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                if !branch.isEmpty { currentBranch = branch }
                let lines = parts[1].components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                changedFiles = lines.compactMap { line in
                    let rawLine = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    guard rawLine.count >= 3 else { return nil }
                    let xy = String(rawLine.prefix(2))
                    let code = xy.trimmingCharacters(in: .whitespaces)
                    var rawPath = String(rawLine.dropFirst(2))
                    if rawPath.hasPrefix(" ") {
                        rawPath.removeFirst()
                    }
                    rawPath = rawPath.trimmingCharacters(in: .whitespaces)
                    if (xy.contains("R") || xy.contains("C")),
                       let arrowRange = rawPath.range(of: " -> ", options: .backwards) {
                        rawPath = String(rawPath[arrowRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    }
                    if rawPath.hasPrefix("\""), rawPath.hasSuffix("\""), rawPath.count >= 2 {
                        rawPath = String(rawPath.dropFirst().dropLast())
                            .replacingOccurrences(of: "\\\"", with: "\"")
                            .replacingOccurrences(of: "\\\\", with: "\\")
                    }
                    guard !rawPath.isEmpty else { return nil }
                    let kind: WorkspaceFileDiffStatus
                    let badge: String
                    if code.contains("?") {
                        kind = .untrackedNew
                        badge = "U"
                    } else if code.contains("D") {
                        kind = .deleted
                        badge = "D"
                    } else if code.contains("A") {
                        kind = .addedCode
                        badge = "A"
                    } else {
                        kind = .modified
                        badge = "M"
                    }
                    return GitChangedFile(relativePath: rawPath, statusBadge: badge, diffKind: kind)
                }
                return
            }
        }

        if NativeGit.exists(workspaceRoot) {
            _ = await performNative(.status, root: workspaceRoot)
            return
        }
        nativeState = nil
        nativeRoot = nil
        loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        let currentDisk = collectWorkspaceTextFiles(at: workspaceRoot)
        let metaDir = workspaceMetaDirectory(for: workspaceRoot)
        let fallbackBaseline: [String: String] = {
            if let data = (try? Data(contentsOf: metaDir.appendingPathComponent("baseline.json")))
                ?? readBoundedRegularFileData(at: workspaceRoot.appendingPathComponent(".3012baseline.json")),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                return decoded
            }
            return [:]
        }()
        let deletedGhosts: [String: String] = {
            if let data = (try? Data(contentsOf: metaDir.appendingPathComponent("deleted.json")))
                ?? readBoundedRegularFileData(at: workspaceRoot.appendingPathComponent(".3012deleted.json")),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                return decoded
            }
            return [:]
        }()
        let baseline = commits.first?.snapshotFiles ?? fallbackBaseline

        var diffs: [GitChangedFile] = []
        for (path, content) in currentDisk {
            let status = WorkspaceFileDiffStatus.classify(baselineContent: baseline[path], currentContent: content)
            if status != .unchanged, let badge = status.badgeText {
                let delta = WorkspaceFileDiffStatus.lineDelta(baselineContent: baseline[path], currentContent: content)
                diffs.append(GitChangedFile(
                    relativePath: path,
                    statusBadge: badge,
                    diffKind: status,
                    addedLines: delta.added,
                    removedLines: delta.removed
                ))
            }
        }
        let allDeleted = Set(baseline.keys).union(deletedGhosts.keys).filter { currentDisk[$0] == nil }
        for oldPath in allDeleted {
            let oldText = baseline[oldPath] ?? deletedGhosts[oldPath]
            let delta = WorkspaceFileDiffStatus.lineDelta(baselineContent: oldText, currentContent: nil)
            diffs.append(GitChangedFile(
                relativePath: oldPath,
                statusBadge: "D",
                diffKind: .deleted,
                addedLines: 0,
                removedLines: delta.removed
            ))
        }
        diffs.sort { $0.relativePath < $1.relativePath }
        changedFiles = diffs
    }

    public func scanChangedFilesForSecrets(
        in workspaceRoot: URL,
        maxFiles: Int = 200,
        selectedPaths: Set<String>? = nil
    ) -> [SecretFinding] {
        GitSecretScanHelper.scan(
            in: workspaceRoot,
            maxFiles: maxFiles,
            selectedPaths: selectedPaths
        )
    }

    public func scanChangedFilesForSecretsAsync(
        in workspaceRoot: URL,
        maxFiles: Int = 200,
        selectedPaths: Set<String>? = nil
    ) async -> [SecretFinding] {
        let detached = Task.detached(priority: .userInitiated) {
            GitSecretScanHelper.scan(
                in: workspaceRoot,
                maxFiles: maxFiles,
                selectedPaths: selectedPaths
            )
        }
        return await withTaskCancellationHandler {
            await detached.value
        } onCancel: {
            detached.cancel()
        }
    }

    func formatBlockedSecretBanner(
        actionVi: String,
        actionEn: String,
        findings: [SecretFinding]
    ) -> String {
        let preview = findings.prefix(5).map { finding -> String in
            let location = finding.lineNumber > 0
                ? "\(finding.relativePath):\(finding.lineNumber)"
                : finding.relativePath
            return "[\(finding.severity.badgeTitle)] \(location) (\(finding.ruleTitle))"
        }.joined(separator: "; ")
        let overflow = findings.count > 5 ? " (+\(findings.count - 5))" : ""
        return L10n.tr(
            "Đã chặn \(actionVi) vì phát hiện \(findings.count) secret tiềm ẩn: \(preview)\(overflow)",
            "{0} blocked — detected {1} potential secret(s): {2}{3}", values: ["\(actionEn)", "\(findings.count)", "\(preview)", "\(overflow)"])
    }

    @discardableResult
    public func commitAll(
        message: String,
        workspaceRoot: URL,
        sshService: SSHWorkspaceService?,
        selectedPaths: Set<String>? = nil,
        bypassSecretGuard: Bool = false
    ) async -> Bool {
        if sshService?.remoteDirectoryBound(to: workspaceRoot) == nil && NativeGit.exists(workspaceRoot) {
            guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  await performNative(.status, root: workspaceRoot) != nil, let state = nativeState else { return false }
            let staged = Set(state.files.filter { $0.staged != nil }.map(\.path))
            if let selectedPaths, !selectedPaths.isEmpty, staged != selectedPaths {
                statusBanner = L10n.tr("Hãy commit các tệp đã chọn trước khi đẩy.", "Commit selected files before pushing.")
                return false
            }
            return await performNative(.commit(message), root: workspaceRoot) != nil
        }
        guard !isBusy else { return false }
        let msg = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else {
            statusBanner = L10n.tr("Vui lòng nhập nội dung commit.", "Please enter a commit message.")
            return false
        }
        isBusy = true
        defer { isBusy = false }

        let activeFilter = (selectedPaths?.isEmpty == false) ? selectedPaths : nil

        if !bypassSecretGuard && BiometricVaultService.preCommitSecretGuardDefaultEnabled() {
            let secretFindings = await scanChangedFilesForSecretsAsync(
                in: workspaceRoot,
                maxFiles: 200,
                selectedPaths: activeFilter
            )
            lastSecretGuardFindings = secretFindings
            if !secretFindings.isEmpty {
                statusBanner = formatBlockedSecretBanner(
                    actionVi: "commit",
                    actionEn: "Commit",
                    findings: secretFindings
                )
                return false
            }
        } else {
            lastSecretGuardFindings = []
        }

        if let ssh = sshService, ssh.isConnected,
           let boundRemote = ssh.remoteDirectoryBound(to: workspaceRoot) {
            let safeMsg = msg.replacingOccurrences(of: "'", with: "'\\''")
            let safeDir = boundRemote.replacingOccurrences(of: "'", with: "'\\''")
            let addClause: String
            if let activeFilter {
                let quotedPaths = activeFilter.sorted().map { SSHWorkspaceService.shellQuote($0) }.joined(separator: " ")
                addClause = "git add -- \(quotedPaths)"
            } else {
                addClause = "git add -A"
            }
            let out = await ssh.executeCommandOnVPS("cd '\(safeDir)' && \(addClause) && git commit -m '\(safeMsg)' 2>&1")
            let trimmedOut = out.trimmingCharacters(in: .whitespacesAndNewlines)
            statusBanner = trimmedOut
            await refreshStatus(workspaceRoot: workspaceRoot, sshService: sshService)
            let succeeded = !trimmedOut.hasPrefix("[SSH Error]")
                && !trimmedOut.hasPrefix("Chưa kết nối SSH")
                && !trimmedOut.contains("[Process exited with code")
            return succeeded
        }

        loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        let currentDisk = collectWorkspaceTextFiles(at: workspaceRoot)
        let metaDir = workspaceMetaDirectory(for: workspaceRoot)
        let fallbackBaseline: [String: String] = {
            if let data = (try? Data(contentsOf: metaDir.appendingPathComponent("baseline.json")))
                ?? readBoundedRegularFileData(at: workspaceRoot.appendingPathComponent(".3012baseline.json")),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                return decoded
            }
            return [:]
        }()
        let previousSnapshot = commits.first?.snapshotFiles ?? (lastSyncedRemoteCommitSHA.isEmpty ? [:] : fallbackBaseline)
        let previousID = commits.first?.id
        let branch = currentBranch
        let origin = remoteOriginURL

        let snapshot: [String: String]
        var mergedDeletes = Set(pendingPushDeletePaths)
        if let activeFilter {
            var partial = previousSnapshot
            for path in activeFilter {
                if let content = currentDisk[path] {
                    partial[path] = content
                    mergedDeletes.remove(path)
                } else {
                    partial.removeValue(forKey: path)
                    mergedDeletes.insert(path)
                }
            }
            snapshot = partial
        } else {
            let currentPendingDeletes = Set(previousSnapshot.keys).subtracting(currentDisk.keys)
            mergedDeletes.formUnion(currentPendingDeletes)
            mergedDeletes.subtract(currentDisk.keys)
            snapshot = currentDisk
        }

        let shortSHA = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(7))
        let authorName = GitHubAccountService.shared.activeAccount?.login ?? "3012 Mobile Dev"
        let snapshotKeys = Set(snapshot.keys)
        let binaryHashes: [String: String]
        if let activeFilter {
            let previousBinaryHashes = commits.first?.snapshotBinaryHashes ?? [:]
            binaryHashes = await Task.detached(priority: .utility) {
                var partial = previousBinaryHashes
                let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
                let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
                for path in activeFilter {
                    if snapshotKeys.contains(path) {
                        partial.removeValue(forKey: path)
                    } else if AgentFilePatchEngine.isSafeRelativePath(path),
                              !ProjectFileAccess.hasProtectedSegment(path),
                              !AgentContextSecretGuard.isSensitivePath(path),
                              !GitSecretScanHelper.hasSymlinkInRelativeChain(path, under: workspaceRoot) {
                        let url = workspaceRoot.appendingPathComponent(path)
                        if WorkspaceManager.canonicalPath(url).hasPrefix(rootPrefix),
                           let hashed = GitService.computeFileSHA256Streaming(at: url) {
                            if partial.count < GitService.maxBinaryBaselineFiles || partial[path] != nil {
                                partial[path] = hashed.hash
                            }
                        } else {
                            partial.removeValue(forKey: path)
                        }
                    }
                }
                return partial
            }.value
        } else {
            binaryHashes = await Task.detached(priority: .utility) {
                GitService.collectWorkspaceBinaryHashes(at: workspaceRoot, excludingTextPaths: snapshotKeys)
            }.value
        }
        guard lastLoadedMetaWorkspacePath == WorkspaceManager.canonicalPath(workspaceRoot),
              previousID == commits.first?.id, currentBranch == branch, remoteOriginURL == origin else { return false }
        guard snapshot != previousSnapshot || binaryHashes != (commits.first?.snapshotBinaryHashes ?? [:]) else {
            statusBanner = L10n.tr("Không có thay đổi để commit.", "No changes to commit.")
            return false
        }
        pendingPushDeletePaths = Array(mergedDeletes).sorted()
        let record = GitCommitRecord(
            id: shortSHA,
            message: msg,
            author: authorName,
            timestamp: Date(),
            snapshotFiles: snapshot,
            snapshotBinaryHashes: binaryHashes.isEmpty ? nil : binaryHashes
        )
        commits.insert(record, at: 0)
        if commits.count > 30 {
            commits = Array(commits.prefix(30))
        }
        aheadCount += 1
        guard saveLocalRepoMeta(workspaceRoot: workspaceRoot) else {
            loadLocalRepoMeta(workspaceRoot: workspaceRoot)
            return false
        }
        await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
        showGitSuccess(activeFilter != nil
            ? "Committed [\(shortSHA)] (\(activeFilter?.count ?? 0) files): \(msg)"
            : "Committed [\(shortSHA)]: \(msg)")
        return true
    }

    public func discardChanges(for filePath: String, workspaceRoot: URL) async {
        guard WorkspaceManager.isSafeRelativeSyncPath(filePath),
              !GitSecretScanHelper.hasSymlinkInRelativeChain(filePath, under: workspaceRoot),
              let targetURL = try? ProjectFileAccess.target(filePath, root: workspaceRoot) else {
            return
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard WorkspaceManager.canonicalPath(targetURL).hasPrefix(rootPrefix) else { return }
        var st = Darwin.stat()
        if Darwin.lstat(targetURL.path, &st) == 0 {
            guard (UInt32(st.st_mode) & UInt32(S_IFMT)) != UInt32(S_IFLNK) else { return }
        }

        loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        let metaDir = workspaceMetaDirectory(for: workspaceRoot)
        let fallbackBaseline: [String: String] = {
            if let data = (try? Data(contentsOf: metaDir.appendingPathComponent("baseline.json")))
                ?? readBoundedRegularFileData(at: workspaceRoot.appendingPathComponent(".3012baseline.json")),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                return decoded
            }
            return [:]
        }()
        let deletedMetaURL = metaDir.appendingPathComponent("deleted.json")
        let legacyDeletedURL = workspaceRoot.appendingPathComponent(".3012deleted.json")
        var deletedGhosts: [String: String] = {
            if let data = (try? Data(contentsOf: deletedMetaURL))
                ?? readBoundedRegularFileData(at: legacyDeletedURL),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                return decoded
            }
            return [:]
        }()
        let snapshot = commits.first?.snapshotFiles ?? fallbackBaseline
        if let oldContent = snapshot[filePath] ?? deletedGhosts[filePath] {
            if let current = TextFileTransaction.readSnapshot(at: targetURL, maxBytes: 512 * 1024) {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: current, label: "Before Discard")
            }
            guard !GitSecretScanHelper.hasSymlinkInRelativeChain(filePath, under: workspaceRoot) else { return }
            try? FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var checkStat = Darwin.stat()
            if Darwin.lstat(targetURL.path, &checkStat) == 0 {
                guard (UInt32(checkStat.st_mode) & UInt32(S_IFMT)) != UInt32(S_IFLNK) else { return }
            }
            try? oldContent.write(to: targetURL, atomically: true, encoding: .utf8)
            if deletedGhosts.removeValue(forKey: filePath) != nil {
                try? FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
                if let encoded = try? JSONEncoder().encode(deletedGhosts) {
                    try? encoded.write(to: deletedMetaURL, options: .atomic)
                }
            }
        } else {
            guard !GitSecretScanHelper.hasSymlinkInRelativeChain(filePath, under: workspaceRoot) else { return }
            var rmStat = Darwin.stat()
            guard Darwin.lstat(targetURL.path, &rmStat) == 0,
                  (UInt32(rmStat.st_mode) & UInt32(S_IFMT)) != UInt32(S_IFLNK) else {
                return
            }
            if let current = TextFileTransaction.readSnapshot(at: targetURL, maxBytes: 512 * 1024) {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: current, label: "Before Discard Untracked")
            }
            try? FileManager.default.removeItem(at: targetURL)
        }
        if pendingPushDeletePaths.contains(filePath) {
            pendingPushDeletePaths.removeAll { $0 == filePath }
            saveLocalRepoMeta(workspaceRoot: workspaceRoot)
        }
        await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
    }

    public func diffLines(for filePath: String, workspaceRoot: URL) -> [UnifiedDiffLine] {
        guard WorkspaceManager.isSafeRelativeSyncPath(filePath) else { return [] }
        guard !GitSecretScanHelper.hasSymlinkInRelativeChain(filePath, under: workspaceRoot) else { return [] }
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetURL = workspaceRoot.appendingPathComponent(filePath)
        guard WorkspaceManager.canonicalPath(targetURL).hasPrefix(rootPrefix) else { return [] }

        loadLocalRepoMeta(workspaceRoot: workspaceRoot)
        let metaDir = workspaceMetaDirectory(for: workspaceRoot)
        let fallbackBaseline: [String: String] = {
            if let data = (try? Data(contentsOf: metaDir.appendingPathComponent("baseline.json")))
                ?? readBoundedRegularFileData(at: workspaceRoot.appendingPathComponent(".3012baseline.json")),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                return decoded
            }
            return [:]
        }()
        let oldText = commits.first?.snapshotFiles[filePath] ?? fallbackBaseline[filePath] ?? ""
        var st = Darwin.stat()
        let newText: String
        let maxDiffReadBytes = 8 * 1024 * 1024
        if Darwin.lstat(targetURL.path, &st) == 0 {
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            guard fileType != UInt32(S_IFLNK) else { return [] }
            if fileType == UInt32(S_IFREG), st.st_size >= 0, st.st_size <= Int64(maxDiffReadBytes) {
                let fd = Darwin.open(targetURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                if fd >= 0 {
                    defer { _ = Darwin.close(fd) }
                    var fSt = Darwin.stat()
                    if Darwin.fstat(fd, &fSt) == 0,
                       (UInt32(fSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                       fSt.st_size >= 0,
                       fSt.st_size <= Int64(maxDiffReadBytes) {
                        let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                        if let raw = try? (fh.read(upToCount: maxDiffReadBytes + 1) ?? Data()),
                           raw.count <= maxDiffReadBytes,
                           let decoded = String(data: raw, encoding: .utf8) {
                            newText = decoded
                        } else {
                            newText = ""
                        }
                    } else {
                        newText = ""
                    }
                } else {
                    newText = ""
                }
            } else {
                newText = ""
            }
        } else {
            newText = ""
        }
        return computeOrderedUnifiedDiff(oldText: oldText, newText: newText)
    }

    public func diffPreview(for filePath: String, workspaceRoot: URL) -> String {
        let items = diffLines(for: filePath, workspaceRoot: workspaceRoot)
        var out: [String] = []
        out.append("--- a/\(filePath)")
        out.append("+++ b/\(filePath)")
        for item in items.prefix(350) {
            switch item.kind {
            case .removed: out.append("- \(item.text)")
            case .added: out.append("+ \(item.text)")
            case .context: out.append("  \(item.text)")
            }
        }
        if out.count == 2 {
            out.append("  (No changes)")
        }
        return out.joined(separator: "\n")
    }

    private func computeOrderedUnifiedDiff(oldText: String, newText: String) -> [UnifiedDiffLine] {
        let oldLines = oldText.isEmpty ? [] : oldText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let newLines = newText.isEmpty ? [] : newText.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        var head = 0
        let minLen = min(oldLines.count, newLines.count)
        while head < minLen && oldLines[head] == newLines[head] { head += 1 }
        var tail = 0
        while tail < minLen - head && oldLines[oldLines.count - 1 - tail] == newLines[newLines.count - 1 - tail] {
            tail += 1
        }

        var result: [UnifiedDiffLine] = []
        var seq = 0
        for idx in 0..<head {
            result.append(UnifiedDiffLine(id: seq, kind: .context, oldLineNumber: idx + 1, newLineNumber: idx + 1, text: newLines[idx]))
            seq += 1
        }

        let midOld = Array(oldLines[head..<(oldLines.count - tail)])
        let midNew = Array(newLines[head..<(newLines.count - tail)])
        let m = midOld.count
        let n = midNew.count

        if m == 0 {
            for idx in 0..<n {
                result.append(UnifiedDiffLine(id: seq, kind: .added, oldLineNumber: nil, newLineNumber: head + idx + 1, text: midNew[idx]))
                seq += 1
            }
        } else if n == 0 {
            for idx in 0..<m {
                result.append(UnifiedDiffLine(id: seq, kind: .removed, oldLineNumber: head + idx + 1, newLineNumber: nil, text: midOld[idx]))
                seq += 1
            }
        } else if m > 800_000 / n {
            for (idx, line) in midOld.prefix(250).enumerated() {
                result.append(UnifiedDiffLine(id: seq, kind: .removed, oldLineNumber: head + idx + 1, newLineNumber: nil, text: line))
                seq += 1
            }
            for (idx, line) in midNew.prefix(250).enumerated() {
                result.append(UnifiedDiffLine(id: seq, kind: .added, oldLineNumber: nil, newLineNumber: head + idx + 1, text: line))
                seq += 1
            }
        } else {
            // Bounded 1-byte direction table + 2 score rows (<= 800 KiB instead of 9.6 MiB [[Int]]).
            var directions = [UInt8](repeating: 0, count: m * n)
            var below = [Int](repeating: 0, count: n + 1)
            var row = below
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if midOld[i] == midNew[j] {
                        row[j] = below[j + 1] + 1
                        directions[i * n + j] = 0
                    } else if below[j] >= row[j + 1] {
                        row[j] = below[j]
                        directions[i * n + j] = 1
                    } else {
                        row[j] = row[j + 1]
                        directions[i * n + j] = 2
                    }
                }
                swap(&row, &below)
            }
            var i = 0
            var j = 0
            while i < m || j < n {
                if i < m, j < n, directions[i * n + j] == 0 {
                    result.append(UnifiedDiffLine(id: seq, kind: .context, oldLineNumber: head + i + 1, newLineNumber: head + j + 1, text: midNew[j]))
                    i += 1
                    j += 1
                    seq += 1
                } else if i < m, j == n || directions[i * n + j] == 1 {
                    result.append(UnifiedDiffLine(id: seq, kind: .removed, oldLineNumber: head + i + 1, newLineNumber: nil, text: midOld[i]))
                    i += 1
                    seq += 1
                } else {
                    result.append(UnifiedDiffLine(id: seq, kind: .added, oldLineNumber: nil, newLineNumber: head + j + 1, text: midNew[j]))
                    j += 1
                    seq += 1
                }
            }
        }

        let oldTailStart = oldLines.count - tail
        let newTailStart = newLines.count - tail
        for offset in 0..<tail {
            result.append(UnifiedDiffLine(
                id: seq,
                kind: .context,
                oldLineNumber: oldTailStart + offset + 1,
                newLineNumber: newTailStart + offset + 1,
                text: newLines[newTailStart + offset]
            ))
            seq += 1
        }
        return result
    }
}
