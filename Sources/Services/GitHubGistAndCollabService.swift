import Combine
import Darwin
import Foundation

public enum GitCommitMutationAction: String, CaseIterable, Identifiable, Sendable {
    case cherryPick = "cherry-pick"
    case revert = "revert"

    public var id: String { rawValue }
}

public enum GitStashAction: String, CaseIterable, Identifiable, Sendable {
    case push = "push"
    case pop = "pop"
    case apply = "apply"
    case drop = "drop"

    public var id: String { rawValue }
}

private final class GistAPIRedirectSanitizer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private static func resolveAndValidatePublicHost(_ host: String) -> Bool {
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        guard !cleanHost.isEmpty else { return false }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(cleanHost, "443", &hints, &resultPtr)
        guard status == 0, let first = resultPtr else { return false }
        defer { Darwin.freeaddrinfo(first) }

        var resolvedCount = 0
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            cursor = current.pointee.ai_next
            guard let sa = current.pointee.ai_addr else { return false }
            if current.pointee.ai_family == AF_INET,
               Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                var sin = sockaddr_in()
                Darwin.memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                var addr = sin.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(ip)/") else {
                    return false
                }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                var addr = sin6.sin6_addr
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(ip)]/") else {
                    return false
                }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url,
              targetURL.scheme?.lowercased() == "https",
              targetURL.port == nil || targetURL.port == 443,
              targetURL.user == nil,
              targetURL.password == nil,
              OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(targetURL.absoluteString),
              let targetHost = targetURL.host,
              Self.resolveAndValidatePublicHost(targetHost) else {
            completionHandler(nil)
            return
        }
        var sanitized = request
        let isTrustedGitHubAPI = targetURL.host?.lowercased() == "api.github.com"
            && (targetURL.port == nil || targetURL.port == 443)
            && targetURL.user == nil
            && targetURL.password == nil
        if !isTrustedGitHubAPI {
            let sensitiveLower: Set<String> = ["authorization", "proxy-authorization", "cookie"]
            if let existing = sanitized.allHTTPHeaderFields {
                for key in existing.keys where sensitiveLower.contains(key.lowercased()) {
                    sanitized.setValue(nil, forHTTPHeaderField: key)
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }
}

private final class GistAPISessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?

    func getOrCreate() -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let existing = session {
            return existing
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        cfg.urlCache = nil
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        let created = URLSession(configuration: cfg, delegate: GistAPIRedirectSanitizer(), delegateQueue: nil)
        session = created
        return created
    }

    func invalidateAndCancel() {
        lock.lock()
        let existing = session
        session = nil
        lock.unlock()
        existing?.invalidateAndCancel()
    }
}

@MainActor
public final class GitHubGistAndCollabService: ObservableObject {
    public static let shared = GitHubGistAndCollabService()

    // #16 Commit Graph state
    @Published public private(set) var graphCommits: [GitGraphCommit] = []
    @Published public private(set) var isUsingLocalFallbackGraph: Bool = false
    @Published public private(set) var isLoadingGraph: Bool = false

    // #17 Inline Git Blame state
    @Published public private(set) var blameLines: [GitBlameLine] = []
    @Published public private(set) var blameFilePath: String = ""
    @Published public private(set) var isLoadingBlame: Bool = false

    // #18 Git Stash state
    @Published public private(set) var stashes: [GitStashEntry] = []
    @Published public private(set) var isLoadingStashes: Bool = false
    @Published public private(set) var lastStashActionSucceeded: Bool = false

    // #19 Live Pair Editor Sync toggle
    @Published public var pairAutoSyncEnabled: Bool = true

    // #20 GitHub Gist state
    @Published public private(set) var myGists: [GitHubGistItem] = []
    @Published public private(set) var isLoadingGists: Bool = false
    @Published public private(set) var isLoadingGistDetail: Bool = false
    @Published public private(set) var isPublishingGist: Bool = false

    // Shared feedback
    @Published public var statusMessage: String? = nil
    @Published public var errorMessage: String? = nil

    // Monotonic run-IDs to discard stale async completions
    private var graphLoadRunID: UInt64 = 0
    private var blameLoadRunID: UInt64 = 0
    private var stashLoadRunID: UInt64 = 0
    private var gistListRunID: UInt64 = 0
    private var gistDetailRunID: UInt64 = 0

    // Live Pair-Coding sync tracking to avoid overwriting newer peer revisions on tab switches
    private var lastAcceptedPairRoomCode: String? = nil
    private var lastAcceptedPairContent: String? = nil
    private var lastAcceptedPairRevision: Int? = nil
    private var lastObservedPairTabContent: String? = nil

    private let apiSessionBox = GistAPISessionBox()

    public init() {}

    deinit {
        apiSessionBox.invalidateAndCancel()
    }

    private nonisolated func performBoundedGistRequest(
        _ request: URLRequest,
        maxBytes: Int = 2 * 1024 * 1024
    ) async throws -> (Data, URLResponse) {
        let session = apiSessionBox.getOrCreate()
        let (asyncBytes, response) = try await session.bytes(for: request)
        if let finalURL = response.url,
           !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(finalURL.absoluteString) {
            asyncBytes.task.cancel()
            throw NSError(domain: "GitHubGistAndCollabService", code: -1003, userInfo: [
                NSLocalizedDescriptionKey: "Blocked redirect to untrusted or non-public URL."
            ])
        }
        if response.expectedContentLength > Int64(maxBytes) {
            asyncBytes.task.cancel()
            throw NSError(domain: "GitHubGistAndCollabService", code: -1004, userInfo: [
                NSLocalizedDescriptionKey: "Gist API response exceeds \(maxBytes / (1024 * 1024)) MiB limit."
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
                throw NSError(domain: "GitHubGistAndCollabService", code: -1004, userInfo: [
                    NSLocalizedDescriptionKey: "Gist API response exceeds \(maxBytes / (1024 * 1024)) MiB limit."
                ])
            }
            data.append(byte)
        }
        return (data, response)
    }

    // MARK: - Strict Workspace Path, Symlink & SecretGuard Validation

    public static func isLeafSymbolicLink(_ url: URL) -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    /// Validates that `fileURL` is a non-symlink file strictly inside the canonical workspace root
    /// and that neither its raw path, canonical path, nor relative path matches `AgentContextSecretGuard`.
    public static func validatedWorkspaceFile(
        _ fileURL: URL,
        in workspace: WorkspaceManager
    ) -> (relativePath: String, canonicalPath: String)? {
        guard !isLeafSymbolicLink(fileURL) else { return nil }
        guard let relPath = workspace.relativePathIfInsideRoot(fileURL),
              AgentFilePatchEngine.isSafeRelativePath(relPath) else {
            return nil
        }
        guard let targetURL = try? ProjectFileAccess.target(relPath, root: workspace.rootURL),
              !isLeafSymbolicLink(targetURL) else {
            return nil
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else { return nil }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty else { return nil }

        let pathsToAudit = [fileURL.path, targetCanon, relPath, resolvedRel]
        for candidate in pathsToAudit {
            if AgentContextSecretGuard.isSensitivePath(candidate) {
                return nil
            }
        }
        return (relativePath: resolvedRel, canonicalPath: targetCanon)
    }

    public static func isSensitiveOrSymlinkFile(_ fileURL: URL, in workspace: WorkspaceManager) -> Bool {
        if isLeafSymbolicLink(fileURL) { return true }
        let canon = WorkspaceManager.canonicalPath(fileURL)
        if AgentContextSecretGuard.isSensitivePath(fileURL.path)
            || AgentContextSecretGuard.isSensitivePath(canon) {
            return true
        }
        if let rel = workspace.relativePathIfInsideRoot(fileURL) {
            if AgentContextSecretGuard.isSensitivePath(rel) { return true }
            let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
            let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
            if canon.hasPrefix(rootPrefix) {
                let resolvedRel = String(canon.dropFirst(rootPrefix.count))
                if AgentContextSecretGuard.isSensitivePath(resolvedRel) { return true }
            }
        }
        return false
    }

    // MARK: - GitHub API Helpers

    private func makeGitHubAPIRequest(
        pathSegments: [String],
        queryItems: [URLQueryItem] = [],
        method: String = "GET",
        token: String
    ) -> URLRequest? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        let cleaned = pathSegments
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            .filter { !$0.isEmpty }
        components.path = "/" + cleaned.joined(separator: "/")
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue("3012-Mobile-IDE/7.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if method != "GET" {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func isValidGistID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed.count <= 64 else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
        }
    }

    // MARK: - #20 GitHub Gist REST API v3

    public func fetchMyGists(limit: Int = 20) async {
        let capturedAccountID = GitHubAccountService.shared.activeAccountID
        let token = GitHubAccountService.shared.activeToken
        guard !token.isEmpty else {
            myGists = []
            errorMessage = L10n.tr(
                "Chưa kết nối tài khoản GitHub. Hãy đăng nhập GitHub (có quyền gist) trước.",
                "Not signed in to GitHub. Sign in with a token that includes the gist scope."
            )
            return
        }

        let clamped = max(1, min(limit, 100))
        guard let req = makeGitHubAPIRequest(
            pathSegments: ["gists"],
            queryItems: [URLQueryItem(name: "per_page", value: String(clamped))],
            method: "GET",
            token: token
        ) else {
            return
        }

        gistListRunID &+= 1
        let runID = gistListRunID
        isLoadingGists = true
        errorMessage = nil
        defer {
            if self.gistListRunID == runID {
                isLoadingGists = false
            }
        }

        do {
            let (data, resp) = try await performBoundedGistRequest(req)
            guard self.gistListRunID == runID,
                  GitHubAccountService.shared.activeAccountID == capturedAccountID,
                  GitHubAccountService.shared.activeToken == token else {
                return
            }
            guard let http = resp as? HTTPURLResponse else {
                errorMessage = L10n.tr("Không nhận được phản hồi HTTP từ GitHub.", "No HTTP response from GitHub.")
                return
            }
            guard (200...299).contains(http.statusCode) else {
                let apiMsg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
                errorMessage = apiMsg ?? L10n.tr(
                    "Không thể tải danh sách Gist (HTTP \(http.statusCode)).",
                    "Failed to load Gists (HTTP \(http.statusCode))."
                )
                return
            }
            let parsed = GitHubGistCore.parseGistList(from: data)
            myGists = parsed
            statusMessage = L10n.tr(
                "Đã tải \(parsed.count) Gist từ GitHub.",
                "Loaded \(parsed.count) Gists from GitHub."
            )
        } catch {
            guard self.gistListRunID == runID,
                  GitHubAccountService.shared.activeAccountID == capturedAccountID else {
                return
            }
            errorMessage = L10n.tr(
                "Lỗi tải Gist: \(error.localizedDescription)",
                "Failed to load Gists: \(error.localizedDescription)"
            )
        }
    }

    public func publishGist(
        description: String,
        isPublic: Bool,
        fileName: String,
        content: String,
        sourceRelativePath: String? = nil
    ) async -> GitHubGistItem? {
        let cleanName = GitHubGistCore.sanitizeGistFileName(fileName)
            ?? fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if AgentContextSecretGuard.isSensitivePath(fileName)
            || AgentContextSecretGuard.isSensitivePath(cleanName)
            || (sourceRelativePath.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false) {
            errorMessage = L10n.tr(
                "SecretGuard đã chặn xuất bản tệp nhạy cảm lên Gist: \(fileName)",
                "SecretGuard blocked publishing sensitive file to Gist: \(fileName)"
            )
            return nil
        }

        if BiometricVaultService.preCommitSecretGuardDefaultEnabled() {
            let scanPath: String
            if let sourceRel = sourceRelativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !sourceRel.isEmpty {
                scanPath = sourceRel
            } else {
                scanPath = cleanName
            }
            let findings = PreCommitSecretScanner.scanFiles([(relativePath: scanPath, content: content)], maxFindings: 20)
            if !findings.isEmpty {
                let titles = findings.prefix(3).map { finding -> String in
                    finding.lineNumber > 0
                        ? "\(finding.ruleTitle) (L\(finding.lineNumber))"
                        : finding.ruleTitle
                }.joined(separator: ", ")
                let overflow = findings.count > 3 ? " (+\(findings.count - 3))" : ""
                errorMessage = L10n.tr(
                    "SecretGuard đã chặn xuất bản Gist vì phát hiện \(findings.count) secret tiềm ẩn: \(titles)\(overflow)",
                    "SecretGuard blocked publishing Gist — detected \(findings.count) potential secret(s): \(titles)\(overflow)"
                )
                return nil
            }
        }

        let capturedAccountID = GitHubAccountService.shared.activeAccountID
        let token = GitHubAccountService.shared.activeToken
        guard !token.isEmpty else {
            errorMessage = L10n.tr(
                "Chưa có GitHub Token. Hãy đăng nhập GitHub trước khi tạo Gist.",
                "Missing GitHub Token. Please sign in to GitHub before publishing a Gist."
            )
            return nil
        }

        let payloadData: Data
        do {
            payloadData = try GitHubGistCore.buildCreatePayload(
                description: description,
                isPublic: isPublic,
                fileName: fileName,
                content: content
            )
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }

        guard var req = makeGitHubAPIRequest(
            pathSegments: ["gists"],
            method: "POST",
            token: token
        ) else {
            return nil
        }
        req.httpBody = payloadData

        isPublishingGist = true
        errorMessage = nil
        defer { isPublishingGist = false }

        do {
            let (data, resp) = try await performBoundedGistRequest(req)
            guard let http = resp as? HTTPURLResponse else {
                errorMessage = L10n.tr("Không nhận được phản hồi HTTP từ GitHub.", "No HTTP response from GitHub.")
                return nil
            }
            guard (200...299).contains(http.statusCode),
                  let created = GitHubGistCore.parseSingleGist(from: data) else {
                let apiMsg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
                errorMessage = apiMsg ?? L10n.tr(
                    "Xuất bản Gist thất bại (HTTP \(http.statusCode)). Kiểm tra quyền scope 'gist'.",
                    "Failed to publish Gist (HTTP \(http.statusCode)). Check that your token includes the 'gist' scope."
                )
                return nil
            }
            if GitHubAccountService.shared.activeAccountID == capturedAccountID {
                myGists.removeAll { $0.id == created.id }
                myGists.insert(created, at: 0)
            }
            statusMessage = L10n.tr(
                "Đã xuất bản Gist \(fileName) thành công.",
                "Published Gist \(fileName) successfully."
            )
            return created
        } catch {
            errorMessage = L10n.tr(
                "Lỗi xuất bản Gist: \(error.localizedDescription)",
                "Error publishing Gist: \(error.localizedDescription)"
            )
            return nil
        }
    }

    public func fetchGistContent(gistID: String) async -> GitHubGistItem? {
        let cleanID = gistID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidGistID(cleanID) else {
            errorMessage = L10n.tr("ID Gist không hợp lệ.", "Invalid Gist ID.")
            return nil
        }
        let capturedAccountID = GitHubAccountService.shared.activeAccountID
        let token = GitHubAccountService.shared.activeToken
        guard let req = makeGitHubAPIRequest(
            pathSegments: ["gists", cleanID],
            method: "GET",
            token: token
        ) else {
            return nil
        }

        gistDetailRunID &+= 1
        let runID = gistDetailRunID
        isLoadingGistDetail = true
        errorMessage = nil
        defer {
            if self.gistDetailRunID == runID {
                isLoadingGistDetail = false
            }
        }

        do {
            let (data, resp) = try await performBoundedGistRequest(req)
            guard self.gistDetailRunID == runID else { return nil }
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let item = GitHubGistCore.parseSingleGist(from: data) else {
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let apiMsg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
                errorMessage = apiMsg ?? L10n.tr(
                    "Không thể đọc nội dung Gist (HTTP \(status)).",
                    "Could not fetch Gist content (HTTP \(status))."
                )
                return nil
            }
            if GitHubAccountService.shared.activeAccountID == capturedAccountID,
               let idx = myGists.firstIndex(where: { $0.id == item.id }) {
                myGists[idx] = item
            }
            return item
        } catch {
            if self.gistDetailRunID == runID {
                errorMessage = L10n.tr(
                    "Lỗi đọc Gist: \(error.localizedDescription)",
                    "Error fetching Gist: \(error.localizedDescription)"
                )
            }
            return nil
        }
    }

    // MARK: - #19 Live Pair-Coding Host Session Lifecycle (Persists Across Sheet Dismissal)

    @discardableResult
    public func startLivePairSession(
        for tab: OpenTab,
        hostName: String,
        workspace: WorkspaceManager,
        liveServer: LiveServerService,
        preferences: EditorPreferences
    ) -> PairDocumentSnapshot? {
        guard !tab.isReadOnlyLargeFile, !tab.requiresDiskReview else {
            errorMessage = L10n.tr(
                "Không thể mở phòng Pair-Coding cho tệp chỉ đọc cỡ lớn hoặc đang chờ duyệt khôi phục.",
                "Cannot start a Pair-Coding room for a read-only large file or a tab requiring disk review."
            )
            return nil
        }
        guard tab.content.utf8.count <= PairRoomStore.maxContentUTF8Bytes else {
            errorMessage = L10n.tr(
                "Tệp vượt giới hạn 512 KiB của Live Pair-Coding.",
                "File exceeds the 512 KiB Live Pair-Coding limit."
            )
            return nil
        }
        guard let validated = GitHubGistAndCollabService.validatedWorkspaceFile(tab.fileURL, in: workspace) else {
            errorMessage = L10n.tr(
                "SecretGuard chặn hoặc tệp nằm ngoài workspace chuẩn hóa (hoặc là symlink).",
                "Blocked by SecretGuard, symbolic link, or file outside the canonical workspace root."
            )
            return nil
        }

        let capturedRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedFileCanon = validated.canonicalPath
        let capturedRelPath = validated.relativePath

        liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
        liveServer.isShareLinkEnabled = true
        liveServer.refreshLANAddress()

        let snap = liveServer.startPairCodingRoom(
            filePath: capturedRelPath,
            content: tab.content,
            hostName: hostName,
            workspaceRootCanon: capturedRootCanon,
            fileCanon: capturedFileCanon
        )
        let capturedRoomCode = snap.roomCode
        self.lastAcceptedPairRoomCode = capturedRoomCode
        self.lastAcceptedPairContent = snap.content
        self.lastAcceptedPairRevision = snap.revision
        self.lastObservedPairTabContent = tab.content

        liveServer.onPairRemoteContentAccepted = { [weak self, weak workspace, weak liveServer, weak preferences] acceptedFilePath, acceptedContent in
            guard let self, let workspace, let liveServer, let preferences else { return }
            guard !workspace.isApplyingAgentCheckpoint else { return }
            guard liveServer.pairRoomStore.isActive,
                  let activeSnap = liveServer.activePairSnapshot,
                  activeSnap.roomCode == capturedRoomCode,
                  liveServer.activePairWorkspaceRootCanon == capturedRootCanon,
                  liveServer.activePairFileCanon == capturedFileCanon else {
                return
            }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                liveServer.stopPairCodingRoom()
                return
            }
            guard let expectedURL = try? ProjectFileAccess.target(acceptedFilePath, root: workspace.rootURL),
                  !GitHubGistAndCollabService.isLeafSymbolicLink(expectedURL),
                  WorkspaceManager.canonicalPath(expectedURL) == capturedFileCanon else {
                return
            }

            // Record accepted peer state before checking auto-sync so hostSyncObserver never clobbers it.
            self.lastAcceptedPairRoomCode = capturedRoomCode
            self.lastAcceptedPairContent = acceptedContent
            self.lastAcceptedPairRevision = activeSnap.revision

            guard self.pairAutoSyncEnabled else { return }
            guard let tabIdx = workspace.openTabs.firstIndex(where: { tabItem in
                !GitHubGistAndCollabService.isLeafSymbolicLink(tabItem.fileURL)
                    && WorkspaceManager.canonicalPath(tabItem.fileURL) == capturedFileCanon
            }) else {
                return
            }
            let matchingTab = workspace.openTabs[tabIdx]
            guard !matchingTab.isReadOnlyLargeFile,
                  !matchingTab.requiresDiskReview else {
                return
            }
            guard let validatedTab = GitHubGistAndCollabService.validatedWorkspaceFile(matchingTab.fileURL, in: workspace),
                  validatedTab.canonicalPath == capturedFileCanon else {
                return
            }

            self.lastObservedPairTabContent = acceptedContent
            guard matchingTab.content != acceptedContent else { return }

            if workspace.activeTabID == matchingTab.id {
                workspace.updateActiveContent(acceptedContent, autoSave: preferences.enableAutoSave)
            } else {
                let utf16Length = (acceptedContent as NSString).length
                workspace.openTabs[tabIdx].content = acceptedContent
                workspace.openTabs[tabIdx].selectedRangeLocation = min(workspace.openTabs[tabIdx].selectedRangeLocation, utf16Length)
                workspace.openTabs[tabIdx].selectedRangeLength = 0
                if preferences.enableAutoSave,
                   (try? TextFileTransaction.write(acceptedContent, to: expectedURL)) != nil {
                    workspace.openTabs[tabIdx].savedContent = acceptedContent
                    workspace.openTabs[tabIdx].isRecoveredDraft = false
                    workspace.openTabs[tabIdx].requiresDiskReview = false
                    workspace.onFileSavedOrChanged?()
                    workspace.onAnyTabSavedWithURL?(expectedURL, acceptedContent)
                }
            }
        }

        // Persistent Combine observer so host edits keep pushing to peers even after dismissing GitProStudioSheet.
        let hostSyncObserver = workspace.$openTabs
            .combineLatest(workspace.$rootURL)
            .sink { [weak self, weak workspace, weak liveServer] _, _ in
                Task { @MainActor [weak self, weak workspace, weak liveServer] in
                    guard let self, let workspace, let liveServer else { return }
                    guard liveServer.pairRoomStore.isActive else { return }
                    let currentRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
                    guard currentRootCanon == capturedRootCanon else {
                        liveServer.stopPairCodingRoom()
                        return
                    }
                    guard let activeSnap = liveServer.activePairSnapshot,
                          activeSnap.roomCode == capturedRoomCode,
                          liveServer.activePairWorkspaceRootCanon == capturedRootCanon,
                          liveServer.activePairFileCanon == capturedFileCanon else {
                        return
                    }
                    guard !workspace.isApplyingAgentCheckpoint else { return }
                    guard let matchingTab = workspace.openTabs.first(where: { tabItem in
                        !GitHubGistAndCollabService.isLeafSymbolicLink(tabItem.fileURL)
                            && WorkspaceManager.canonicalPath(tabItem.fileURL) == capturedFileCanon
                    }) else {
                        return
                    }
                    guard !matchingTab.isReadOnlyLargeFile,
                          !matchingTab.requiresDiskReview,
                          matchingTab.content.utf8.count <= PairRoomStore.maxContentUTF8Bytes,
                          GitHubGistAndCollabService.validatedWorkspaceFile(matchingTab.fileURL, in: workspace)?.canonicalPath == capturedFileCanon else {
                        return
                    }
                    let tabContent = matchingTab.content
                    if self.lastAcceptedPairRoomCode == capturedRoomCode {
                        if let lastObserved = self.lastObservedPairTabContent, tabContent == lastObserved {
                            return
                        }
                        if let lastRev = self.lastAcceptedPairRevision,
                           activeSnap.revision >= lastRev,
                           self.lastAcceptedPairContent == activeSnap.content,
                           tabContent == self.lastAcceptedPairContent {
                            self.lastObservedPairTabContent = tabContent
                            return
                        }
                    }
                    guard activeSnap.content != tabContent else {
                        self.lastObservedPairTabContent = tabContent
                        return
                    }
                    self.lastObservedPairTabContent = tabContent
                    if let pushed = liveServer.pushHostPairContent(
                        content: tabContent,
                        filePath: capturedRelPath,
                        hostName: hostName
                    ) {
                        self.lastAcceptedPairRoomCode = capturedRoomCode
                        self.lastAcceptedPairContent = pushed.content
                        self.lastAcceptedPairRevision = pushed.revision
                    }
                }
            }
        liveServer.attachPairHostSyncObserver(hostSyncObserver)

        errorMessage = nil
        statusMessage = L10n.tr(
            "Đã mở phòng \(snap.roomCode) cho \(capturedRelPath).",
            "Started room \(snap.roomCode) for \(capturedRelPath)."
        )
        return snap
    }

    // MARK: - SSH Remote Directory Guard

    public func boundRemoteDirectory(
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService
    ) -> String? {
        guard sshService.isConnected,
              let remoteDir = sshService.remoteDirectoryBound(to: workspace.rootURL),
              !remoteDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return remoteDir
    }

    // MARK: - #16 Visual Commit Graph (SSH + Local Fallback)

    public func loadCommitGraph(
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService,
        timelineService: FileTimelineAndArchiveService,
        limit: Int = 40
    ) async {
        graphLoadRunID &+= 1
        let runID = graphLoadRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        isLoadingGraph = true
        errorMessage = nil
        defer {
            if self.graphLoadRunID == runID {
                isLoadingGraph = false
            }
        }

        let clamped = max(1, min(limit, 500))
        if let remoteDir = boundRemoteDirectory(workspace: workspace, sshService: sshService) {
            let result = await sshService.executeGitCommandOnVPS(
                ["log", "-n", String(clamped), "--topo-order", "--decorate=short", "--format=%H%x1f%P%x1f%an%x1f%ar%x1f%D%x1f%s"],
                in: remoteDir
            )
            guard self.graphLoadRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                  sshService.connectionEpoch == capturedEpoch else {
                return
            }
            if result.exitCode == 0 {
                let parsed = GitGraphCore.parseAndLayout(logOutput: result.output)
                if !parsed.isEmpty {
                    graphCommits = parsed
                    isUsingLocalFallbackGraph = false
                    statusMessage = L10n.tr(
                        "Đã tải \(parsed.count) commit từ SSH Git.",
                        "Loaded \(parsed.count) commits from SSH Git."
                    )
                    return
                }
            } else {
                errorMessage = L10n.tr(
                    "Thư mục SSH chưa phải kho Git; hiển thị lịch sử Snapshot cục bộ.",
                    "Mounted SSH folder is not a Git repository; showing local snapshot history."
                )
            }
        }

        guard self.graphLoadRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else {
            return
        }
        if let activeURL = workspace.activeTab?.fileURL {
            timelineService.loadSnapshots(for: activeURL)
        }
        let entries = timelineService.activeFileSnapshots.map { snap in
            (
                id: snap.id.uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                timestamp: snap.timestamp,
                label: snap.label
            )
        }
        graphCommits = GitGraphCore.buildFallbackFromLocalSnapshots(entries: entries)
        isUsingLocalFallbackGraph = true
    }

    public func loadCommitDiff(
        sha: String,
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService
    ) async -> String {
        let cleanSHA = sha.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GitGraphCore.isValidCommitSHA(cleanSHA) else {
            return L10n.tr("Mã commit SHA không hợp lệ.", "Invalid commit SHA.")
        }
        guard let remoteDir = boundRemoteDirectory(workspace: workspace, sshService: sshService) else {
            return L10n.tr(
                "Cần gắn kết SSH VPS cho workspace hiện tại để xem diff commit.",
                "Mount this workspace over SSH VPS to inspect commit diffs."
            )
        }

        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        let result = await sshService.executeGitCommandOnVPS(
            ["show", "--stat", "--patch", "--no-color", cleanSHA],
            in: remoteDir
        )
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return ""
        }
        if result.exitCode == 0 {
            let maxChars = 200_000
            if result.output.count > maxChars {
                return String(result.output.prefix(maxChars)) + "\n… [diff truncated at 200 KB]"
            }
            return result.output
        }
        return result.output.isEmpty
            ? L10n.tr("git show thất bại (mã \(result.exitCode)).", "git show failed (exit \(result.exitCode)).")
            : result.output
    }

    public func cherryPickOrRevert(
        sha: String,
        action: GitCommitMutationAction,
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService
    ) async -> String {
        let cleanSHA = sha.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GitGraphCore.isValidCommitSHA(cleanSHA) else {
            let msg = L10n.tr("Từ chối SHA không hợp lệ (chỉ chấp nhận 7–40 ký tự hex).", "Rejected invalid commit SHA (must be 7–40 hex characters).")
            errorMessage = msg
            return msg
        }
        guard let remoteDir = boundRemoteDirectory(workspace: workspace, sshService: sshService) else {
            let msg = L10n.tr("Workspace hiện tại chưa được mount qua SSH VPS.", "Current workspace is not mounted to an SSH VPS.")
            errorMessage = msg
            return msg
        }

        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        let gitArgs: [String]
        switch action {
        case .cherryPick:
            gitArgs = ["-c", "core.editor=true", "cherry-pick", cleanSHA]
        case .revert:
            gitArgs = ["-c", "core.editor=true", "revert", "--no-edit", cleanSHA]
        }

        let result = await sshService.executeGitCommandOnVPS(gitArgs, in: remoteDir)
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return ""
        }
        if result.exitCode == 0 {
            errorMessage = nil
            statusMessage = L10n.tr(
                "Đã thực thi git \(action.rawValue) \(String(cleanSHA.prefix(7))) thành công.",
                "git \(action.rawValue) \(String(cleanSHA.prefix(7))) succeeded."
            )
        } else {
            errorMessage = L10n.tr(
                "git \(action.rawValue) thất bại (mã \(result.exitCode)).",
                "git \(action.rawValue) failed (exit \(result.exitCode))."
            )
        }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - #17 Inline Git Blame

    public func loadBlame(
        relativePath: String,
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService
    ) async {
        let trimmedPath = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPath = trimmedPath.hasPrefix("./") ? String(trimmedPath.dropFirst(2)) : trimmedPath
        guard AgentFilePatchEngine.isSafeRelativePath(normalizedPath) else {
            errorMessage = L10n.tr("Đường dẫn tệp không hợp lệ.", "Invalid relative file path.")
            blameLines = []
            return
        }

        // Strict post-symlink canonical & SecretGuard check before invoking SSH git blame
        guard let targetURL = try? ProjectFileAccess.target(normalizedPath, root: workspace.rootURL),
              !GitHubGistAndCollabService.isLeafSymbolicLink(targetURL) else {
            errorMessage = L10n.tr(
                "Từ chối chạy git blame trên đường dẫn symlink hoặc vượt ngoài workspace.",
                "Refused to run git blame on a symbolic link or path outside the workspace."
            )
            blameLines = []
            return
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else {
            errorMessage = L10n.tr("Đường dẫn tệp vượt ngoài thư mục gốc workspace.", "Target file escapes canonical workspace root.")
            blameLines = []
            return
        }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(normalizedPath),
              !AgentContextSecretGuard.isSensitivePath(targetURL.path),
              !AgentContextSecretGuard.isSensitivePath(targetCanon),
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            errorMessage = L10n.tr("SecretGuard chặn đọc blame cho tệp nhạy cảm.", "SecretGuard blocked blame for sensitive file.")
            blameLines = []
            return
        }

        guard let remoteDir = boundRemoteDirectory(workspace: workspace, sshService: sshService) else {
            blameLines = []
            blameFilePath = resolvedRel
            errorMessage = L10n.tr(
                "Cần mount workspace qua SSH VPS để chạy git blame.",
                "Mount this workspace via SSH VPS to run git blame."
            )
            return
        }

        blameLoadRunID &+= 1
        let runID = blameLoadRunID
        let capturedEpoch = sshService.connectionEpoch

        isLoadingBlame = true
        errorMessage = nil
        blameFilePath = resolvedRel
        defer {
            if self.blameLoadRunID == runID {
                isLoadingBlame = false
            }
        }

        let result = await sshService.executeGitCommandOnVPS(
            ["blame", "--line-porcelain", "--", resolvedRel],
            in: remoteDir
        )
        guard self.blameLoadRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if result.exitCode == 0 {
            blameLines = GitBlameCore.parsePorcelainBlame(result.output)
            statusMessage = L10n.tr(
                "Đã tải Git Blame (\(blameLines.count) dòng) cho \(resolvedRel).",
                "Loaded Git Blame (\(blameLines.count) lines) for \(resolvedRel)."
            )
        } else {
            blameLines = []
            let trimmed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            errorMessage = trimmed.isEmpty
                ? L10n.tr("git blame thất bại (mã \(result.exitCode)).", "git blame failed (exit \(result.exitCode)).")
                : String(trimmed.prefix(240))
        }
    }

    // MARK: - #18 Git Stash Manager

    public func loadStashes(
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService
    ) async {
        guard let remoteDir = boundRemoteDirectory(workspace: workspace, sshService: sshService) else {
            stashes = []
            return
        }

        stashLoadRunID &+= 1
        let runID = stashLoadRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        isLoadingStashes = true
        errorMessage = nil
        defer {
            if self.stashLoadRunID == runID {
                isLoadingStashes = false
            }
        }

        let result = await sshService.executeGitCommandOnVPS(["stash", "list"], in: remoteDir)
        guard self.stashLoadRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if result.exitCode == 0 {
            stashes = GitStashAndIgnoreCore.parseStashList(result.output)
        } else {
            stashes = []
            let trimmed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            errorMessage = trimmed.isEmpty
                ? L10n.tr("Không thể đọc git stash list.", "Could not load git stash list.")
                : String(trimmed.prefix(240))
        }
    }

    public func runStashAction(
        _ action: GitStashAction,
        ref: String? = nil,
        message: String? = nil,
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService
    ) async -> String {
        lastStashActionSucceeded = false
        guard let remoteDir = boundRemoteDirectory(workspace: workspace, sshService: sshService) else {
            let msg = L10n.tr("Workspace hiện tại chưa được mount qua SSH VPS.", "Current workspace is not mounted to an SSH VPS.")
            errorMessage = msg
            return msg
        }

        let gitArgs: [String]
        switch action {
        case .push:
            let cleanedMsg = (message ?? "")
                .replacingOccurrences(of: "\0", with: "")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanedMsg.isEmpty {
                gitArgs = ["stash", "push"]
            } else {
                gitArgs = ["stash", "push", "-m", String(cleanedMsg.prefix(160))]
            }
        case .pop, .apply, .drop:
            guard let ref, GitStashAndIgnoreCore.isValidStashRef(ref) else {
                let msg = L10n.tr("Tham chiếu stash không hợp lệ (phải có dạng stash@{N}).", "Invalid stash reference (must match stash@{N}).")
                errorMessage = msg
                return msg
            }
            gitArgs = ["stash", action.rawValue, ref]
        }

        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        let result = await sshService.executeGitCommandOnVPS(gitArgs, in: remoteDir)
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return ""
        }

        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.exitCode == 0 {
            lastStashActionSucceeded = true
            errorMessage = nil
            statusMessage = L10n.tr(
                "git stash \(action.rawValue) thành công.",
                "git stash \(action.rawValue) succeeded."
            )
            await loadStashes(workspace: workspace, sshService: sshService)
        } else {
            lastStashActionSucceeded = false
            errorMessage = output.isEmpty
                ? L10n.tr("git stash \(action.rawValue) thất bại (mã \(result.exitCode)).", "git stash \(action.rawValue) failed (exit \(result.exitCode)).")
                : String(output.prefix(240))
        }
        return output
    }
}
