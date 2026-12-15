import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

private final class GitHubRedirectSanitizerDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    private let stateLock = NSLock()
    private var _didConnectToNonPublicIP = false
    private var _blockedPeerIP: String?
    private var _didFinishMetrics = false
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    var didConnectToNonPublicIP: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didConnectToNonPublicIP
    }

    var blockedPeerIP: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _blockedPeerIP
    }

    private func hasFinishedMetrics() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didFinishMetrics
    }

    private func installMetricsWaiter(_ continuation: CheckedContinuation<Bool, Never>) -> WaiterInstallResult {
        stateLock.lock()
        if _didFinishMetrics {
            stateLock.unlock()
            return .alreadyFinished
        }
        if Task.isCancelled {
            stateLock.unlock()
            return .cancelled
        }
        _metricsWaiters.append(continuation)
        stateLock.unlock()
        return .installed
    }

    private func drainMetricsWaiters() {
        stateLock.lock()
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        let finished = _didFinishMetrics
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finished)
        }
    }

    private func recordMetricsPeerIPCheck(nonPublicIP: String?) {
        stateLock.lock()
        if let nonPublicIP {
            _didConnectToNonPublicIP = true
            if _blockedPeerIP == nil {
                _blockedPeerIP = nonPublicIP
            }
        }
        _didFinishMetrics = true
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
    }

    func waitForMetricsIfNeeded(timeoutNanoseconds: UInt64 = 2_000_000_000) async -> Bool {
        if hasFinishedMetrics() { return true }
        if Task.isCancelled { return hasFinishedMetrics() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                switch installMetricsWaiter(continuation) {
                case .installed:
                    Task.detached(priority: .utility) { [weak self] in
                        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                        self?.drainMetricsWaiters()
                    }
                case .alreadyFinished:
                    continuation.resume(returning: true)
                case .cancelled:
                    continuation.resume(returning: false)
                }
            }
        } onCancel: {
            self.drainMetricsWaiters()
        }
    }

    static func isPublicRemoteIPAddress(_ rawIP: String) -> Bool {
        var clean = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("[") && clean.hasSuffix("]") {
            clean = String(clean.dropFirst().dropLast())
        }
        if let pctIdx = clean.firstIndex(of: "%") {
            clean = String(clean[..<pctIdx])
        }
        guard !clean.isEmpty else { return false }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, clean, &addr4) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET, &addr4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                return false
            }
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(String(cString: buffer))/")
        }

        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, clean, &addr6) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET6, &addr6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                return false
            }
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(String(cString: buffer))]/")
        }

        return false
    }

    static func resolveAndValidatePublicHost(_ host: String) -> Bool {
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
        guard let newURL = request.url,
              newURL.scheme?.lowercased() == "https",
              newURL.port == nil || newURL.port == 443,
              newURL.user == nil,
              newURL.password == nil,
              OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(newURL.absoluteString),
              let targetHost = newURL.host,
              Self.resolveAndValidatePublicHost(targetHost) else {
            completionHandler(nil)
            return
        }
        var sanitized = request
        let targetHostLower = newURL.host?.lowercased() ?? ""
        let origHostLower = task.originalRequest?.url?.host?.lowercased() ?? ""
        let prevHostLower = response.url?.host?.lowercased() ?? ""
        let isCrossOrigin = (targetHostLower != "api.github.com")
            || (!origHostLower.isEmpty && targetHostLower != origHostLower)
            || (!prevHostLower.isEmpty && targetHostLower != prevHostLower)
        if isCrossOrigin {
            let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            let nextMethod = (request.httpMethod ?? "GET").uppercased()
            let isSafeRead = (origMethod == "GET" || origMethod == "HEAD") && (nextMethod == "GET" || nextMethod == "HEAD")
            if !isSafeRead || request.httpBody != nil || request.httpBodyStream != nil {
                completionHandler(nil)
                return
            }
        }
        if targetHostLower != "api.github.com" {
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

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        var blockedIP: String? = nil
        var verifiedPeerCount = 0
        for transaction in metrics.transactionMetrics {
            if transaction.resourceFetchType == .localCache {
                blockedIP = "local-cache"
                break
            }
            let rawAddress = transaction.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if rawAddress.isEmpty {
                let isSyntheticUnconnected = (transaction.resourceFetchType == .unknown)
                    && transaction.connectStartDate == nil
                    && transaction.domainLookupStartDate == nil
                    && transaction.response == nil
                if isSyntheticUnconnected {
                    continue
                }
                blockedIP = "unverified-peer"
                break
            }
            if !Self.isPublicRemoteIPAddress(rawAddress) {
                blockedIP = rawAddress
                break
            }
            verifiedPeerCount += 1
        }
        if blockedIP == nil && verifiedPeerCount == 0 {
            blockedIP = "unverified-peer"
        }
        if blockedIP != nil {
            task.cancel()
        }
        recordMetricsPeerIPCheck(nonPublicIP: blockedIP)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        drainMetricsWaiters()
    }
}

private final class GitArchiveSessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?

    func getOrCreate() -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let existing = session {
            return existing
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 300
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        let created = URLSession(configuration: cfg, delegate: GitHubRedirectSanitizerDelegate(), delegateQueue: nil)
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

private enum GitSecretScanHelper {
    static let ignoredEntries: Set<String> = [
        ".git", ".3012", ".3012meta", ".ExternalMirror",
        ".3012git.json", ".3012baseline.json", ".3012deleted.json",
        ".DS_Store", "__MACOSX", "node_modules", ".build", "DerivedData",
        "packages", "Pods", ".venv", "venv", "target", ".next", ".nuxt",
        ".cache", ".gradle", ".theos"
    ]

    static let binaryExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf",
        "zip", "rar", "7z", "tar", "gz", "mp3", "mp4", "mov",
        "woff", "woff2", "ttf", "otf", "o", "a", "dylib", "so", "ipa", "deb",
        "sqlite", "db", "exe", "dll", "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in components {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkViaLstat(current.path) {
                return true
            }
        }
        return false
    }

    static func scan(
        in workspaceRoot: URL,
        maxFiles: Int,
        selectedPaths: Set<String>?
    ) -> [SecretFinding] {
        let hasExplicitSelection = (selectedPaths?.isEmpty == false)
        let limit = hasExplicitSelection
            ? max(max(1, maxFiles), selectedPaths?.count ?? 0)
            : max(1, min(maxFiles, 1000))
        let maxFileBytes = 512 * 1024
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        let candidatePaths: [String]
        if let selectedPaths, !selectedPaths.isEmpty {
            candidatePaths = Array(selectedPaths).sorted()
        } else {
            // Always scan fresh live workspace state when no explicit path filter is provided
            candidatePaths = enumerateLiveSafePaths(
                at: workspaceRoot,
                rootPrefix: rootPrefix,
                maxFiles: limit
            )
        }

        var collected: [(relativePath: String, content: String)] = []
        for rel in candidatePaths {
            if Task.isCancelled || (!hasExplicitSelection && collected.count >= limit) { break }
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !hasSymlinkInRelativeChain(rel, under: workspaceRoot) else {
                continue
            }
            let fileURL = workspaceRoot.appendingPathComponent(rel)
            let isSensitive = AgentContextSecretGuard.isSensitivePath(rel)
            let ext = fileURL.pathExtension.lowercased()
            if !isSensitive && binaryExtensions.contains(ext) {
                continue
            }

            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                continue
            }
            let fileCanon = WorkspaceManager.canonicalPath(fileURL)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }

            if st.st_size <= Int64(maxFileBytes),
               let (fd, size) = GitService.openRegularFileDescriptor(fileURL) {
                defer { _ = Darwin.close(fd) }
                if size <= Int64(maxFileBytes) {
                    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                    if let data = try? (handle.read(upToCount: maxFileBytes + 1) ?? Data()),
                       data.count <= maxFileBytes,
                       let text = String(data: data, encoding: .utf8) {
                        collected.append((relativePath: rel, content: text))
                        continue
                    }
                }
            }
            if isSensitive {
                collected.append((relativePath: rel, content: ""))
            }
        }

        return PreCommitSecretScanner.scanFiles(collected, maxFindings: 100)
    }

    private static func enumerateLiveSafePaths(
        at root: URL,
        rootPrefix: String,
        maxFiles: Int
    ) -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }
        var paths: [String] = []
        for case let url as URL in enumerator {
            if Task.isCancelled || paths.count >= maxFiles { break }
            var st = Darwin.stat()
            guard Darwin.lstat(url.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) {
                continue
            }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = url.lastPathComponent
            if ignoredEntries.contains(name) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }

            let canon = WorkspaceManager.canonicalPath(url)
            guard canon.hasPrefix(rootPrefix) else { continue }
            let rel = String(canon.dropFirst(rootPrefix.count))
            guard AgentFilePatchEngine.isSafeRelativePath(rel) else { continue }

            // Skip non-sensitive binary files BEFORE counting against `maxFiles` quota
            let isSensitive = AgentContextSecretGuard.isSensitivePath(rel)
            let ext = url.pathExtension.lowercased()
            if !isSensitive && binaryExtensions.contains(ext) {
                continue
            }
            paths.append(rel)
        }
        return paths.sorted()
    }
}

public struct GitChangedFile: Identifiable, Equatable {
    public var id: String { relativePath }
    public let relativePath: String
    public let statusBadge: String // "U", "A", "M", "D"
    public let diffKind: WorkspaceFileDiffStatus
    public let addedLines: Int
    public let removedLines: Int

    public init(
        relativePath: String,
        statusBadge: String,
        diffKind: WorkspaceFileDiffStatus = .modified,
        addedLines: Int = 0,
        removedLines: Int = 0
    ) {
        self.relativePath = relativePath
        self.statusBadge = statusBadge
        self.diffKind = diffKind
        self.addedLines = addedLines
        self.removedLines = removedLines
    }
}

public struct GitCommitRecord: Codable, Identifiable, Equatable {
    public let id: String
    public let message: String
    public let author: String
    public let timestamp: Date
    public let snapshotFiles: [String: String]
    public var snapshotBinaryHashes: [String: String]? = nil

    public init(
        id: String,
        message: String,
        author: String,
        timestamp: Date,
        snapshotFiles: [String: String],
        snapshotBinaryHashes: [String: String]? = nil
    ) {
        self.id = id
        self.message = message
        self.author = author
        self.timestamp = timestamp
        self.snapshotFiles = snapshotFiles
        self.snapshotBinaryHashes = snapshotBinaryHashes
    }
}

public struct UnifiedDiffLine: Identifiable, Equatable {
    public enum Kind: Equatable {
        case context
        case added
        case removed
    }
    public let id: Int
    public let kind: Kind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let text: String
}

@MainActor
public final class GitService: ObservableObject {
    @Published public var changedFiles: [GitChangedFile] = []
    @Published public var commits: [GitCommitRecord] = []
    @Published public var currentBranch: String = "main"
    @Published public var remoteOriginURL: String = ""
    @Published public var statusBanner: String = ""
    @Published public private(set) var isBusy: Bool = false
    @Published public var aheadCount: Int = 0
    @Published public var behindCount: Int = 0
    @Published public var lastPushRejectedNonFastForward: Bool = false
    @Published public var lastSyncedRemoteCommitSHA: String = ""
    @Published public private(set) var lastSecretGuardFindings: [SecretFinding] = []

    private var pendingPushDeletePaths: [String] = []
    private var lastLoadedMetaWorkspacePath: String = ""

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

    private nonisolated func performBoundedGitHubRequest(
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

    private nonisolated func performBoundedGitHubDownloadToTempFile(
        _ request: URLRequest,
        maxBytes: Int64 = 150 * 1024 * 1024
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

    fileprivate nonisolated static func openRegularFileDescriptor(_ url: URL) -> (fd: Int32, size: Int64)? {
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

    private static func readBoundedRegularWorkspaceFile(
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

    private func makeGitHubRequest(url: URL, method: String = "GET", pat: String) -> URLRequest {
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

    private func isValidGitBranchName(_ branch: String) -> Bool {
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

    private func githubAPIURL(pathSegments: [String], queryItems: [URLQueryItem] = []) -> URL? {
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

    private func metaFileURL(for workspaceRoot: URL) -> URL {
        workspaceMetaDirectory(for: workspaceRoot).appendingPathComponent("git.json")
    }

    private func readBoundedRegularFileData(at url: URL, maxBytes: Int = 8 * 1024 * 1024) -> Data? {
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

    private struct StoredRepoMeta: Codable {
        var branch: String
        var remoteURL: String
        var commits: [GitCommitRecord]
        var lastSyncedRemoteCommitSHA: String?
        var localAheadCount: Int?
        var pendingPushDeletePaths: [String]?
    }

    private func gitBlobSHA1(for data: Data) -> String {
        var payload = Data("blob \(data.count)\0".utf8)
        payload.append(data)
        let digest = Insecure.SHA1.hash(data: payload)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func githubErrorMessage(from data: Data, statusCode: Int) -> String {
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

    private func formatBlockedSecretBanner(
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
            "\(actionEn) blocked — detected \(findings.count) potential secret(s): \(preview)\(overflow)"
        )
    }

    @discardableResult
    public func commitAll(
        message: String,
        workspaceRoot: URL,
        sshService: SSHWorkspaceService?,
        selectedPaths: Set<String>? = nil,
        bypassSecretGuard: Bool = false
    ) async -> Bool {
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
        let previousSnapshot = commits.first?.snapshotFiles ?? fallbackBaseline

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
        pendingPushDeletePaths = Array(mergedDeletes).sorted()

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
        if !remoteOriginURL.isEmpty {
            aheadCount += 1
        }
        saveLocalRepoMeta(workspaceRoot: workspaceRoot)
        await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
        statusBanner = activeFilter != nil
            ? "Committed [\(shortSHA)] (\(activeFilter?.count ?? 0) files): \(msg)"
            : "Committed [\(shortSHA)]: \(msg)"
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
        statusBanner = L10n.tr("Đang đồng bộ nguyên tử lên \(owner)/\(repo) (\(currentBranch))...", "Pushing atomic commit to \(owner)/\(repo) (\(currentBranch))...")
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
                statusBanner = L10n.tr("Không đọc được commit trên GitHub: \(githubErrorMessage(from: commitData, statusCode: commitHTTP))", "Failed to read remote commit: \(githubErrorMessage(from: commitData, statusCode: commitHTTP))")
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
                statusBanner = L10n.tr("Không đọc được cây file trên GitHub: \(githubErrorMessage(from: remoteTreeData, statusCode: remoteTreeHTTP))", "Failed to inspect remote tree: \(githubErrorMessage(from: remoteTreeData, statusCode: remoteTreeHTTP))")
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
                        "Failed uploading blob '\(relPath)': \(githubErrorMessage(from: blobData, statusCode: blobHTTP))"
                    )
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
                        "Cannot push via GitHub REST API: \(skippedLargeCount) changed file(s) exceed the 2 MiB REST push limit. Use SSH Git or exclude large files."
                    )
                    return false
                }
                aheadCount = 0
                pendingPushDeletePaths = []
                lastSyncedRemoteCommitSHA = initialCommitSHA
                saveLocalRepoMeta(workspaceRoot: workspaceRoot)
                await refreshStatus(workspaceRoot: workspaceRoot, sshService: nil)
                statusBanner = L10n.tr(
                    "Code trên máy đã trùng khớp hoàn toàn với GitHub (\(owner)/\(repo)).",
                    "Remote \(owner)/\(repo) is already up to date."
                )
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
                statusBanner = L10n.tr("Tạo Git Tree thất bại: \(githubErrorMessage(from: newTreeData, statusCode: newTreeHTTP))", "Failed creating Git tree: \(githubErrorMessage(from: newTreeData, statusCode: newTreeHTTP))")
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
                statusBanner = L10n.tr("Tạo Commit thất bại: \(githubErrorMessage(from: newCommitData, statusCode: newCommitHTTP))", "Failed creating commit: \(githubErrorMessage(from: newCommitData, statusCode: newCommitHTTP))")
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
                statusBanner = L10n.tr("Cập nhật nhánh thất bại: \(githubErrorMessage(from: patchData, statusCode: patchHTTP))", "Failed updating branch ref: \(githubErrorMessage(from: patchData, statusCode: patchHTTP))")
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
            statusBanner = L10n.tr("Lỗi Git Push: \(error.localizedDescription)", "Git Push error: \(error.localizedDescription)")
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
            "Pushed atomic commit [\(String(commitSHA.prefix(7)))] (+\(uploadedCount) / -\(deletedCount)) to \(owner)/\(repo)."
        )
        if skippedLargeCount > 0 {
            summary += L10n.tr(" (Bỏ qua \(skippedLargeCount) file >2MB)", " (Skipped \(skippedLargeCount) files >2MB)")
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
                statusBanner = L10n.tr("Không khởi tạo được repo trống: \(githubErrorMessage(from: putData, statusCode: putHTTP))", "Failed bootstrapping empty repo: \(githubErrorMessage(from: putData, statusCode: putHTTP))")
                return nil
            }
            if skippedLargeBootstrapCount > 0 {
                statusBanner = L10n.tr(
                    "Không thể khởi tạo repo trống qua GitHub REST API: \(skippedLargeBootstrapCount) file vượt quá giới hạn 2 MB. Hãy dùng Git SSH hoặc thêm file nhỏ hơn 2 MB.",
                    "Cannot bootstrap empty repository via GitHub REST API: \(skippedLargeBootstrapCount) file(s) exceed the 2 MiB REST limit. Use SSH Git or add a file under 2 MiB."
                )
                return nil
            }
        }

        statusBanner = L10n.tr("Không đọc được nhánh '\(branch)': \(githubErrorMessage(from: refData, statusCode: refHTTP))", "Failed reading branch '\(branch)': \(githubErrorMessage(from: refData, statusCode: refHTTP))")
        return nil
    }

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

    private func fetchRemoteBranchHeadSHA(owner: String, repo: String, branch: String, pat: String) async -> String? {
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
                  workspace.saveAllTabs() else { return false }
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
        statusBanner = L10n.tr("Đang Pull nhánh '\(targetBranch)' từ \(owner)/\(repo)...", "Pulling branch '\(targetBranch)' from \(owner)/\(repo)...")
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
                        "Pull failed (HTTP \(code)): check GitHub Account or branch '\(targetBranch)' access."
                    )
                } else {
                    statusBanner = L10n.tr("Pull thất bại (HTTP \(code)).", "Pull failed (HTTP \(code)).")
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
                      workspace.saveAllTabs() else {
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
            self.lastPushRejectedNonFastForward = false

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
            statusBanner = L10n.tr(
                "Đã Pull nhánh '\(targetBranch)' (+\(updatedCount) cập nhật, -\(removedCount) file xóa từ remote).",
                "Pulled '\(targetBranch)' (\(updatedCount) updated, \(removedCount) deleted upstream)."
            )
            return true
        } catch {
            statusBanner = L10n.tr("Lỗi Git Pull: \(error.localizedDescription)", "Git Pull error: \(error.localizedDescription)")
            return false
        }
    }

    public func refreshRemoteDivergence(workspaceRoot: URL) async {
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
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidGitBranchName(clean) else {
            statusBanner = L10n.tr("Tên branch không hợp lệ (không chứa khoảng trắng hoặc '..').", "Invalid branch name.")
            return false
        }

        if let (owner, repo) = parseGitHubOwnerRepo(remoteOriginURL), !resolvedGitHubToken.isEmpty {
            let pat = resolvedGitHubToken
            if let baseSHA = await fetchRemoteBranchHeadSHA(owner: owner, repo: repo, branch: currentBranch, pat: pat),
               let createRefsURL = githubAPIURL(pathSegments: ["repos", owner, repo, "git", "refs"]) {
                var req = makeGitHubRequest(url: createRefsURL, method: "POST", pat: pat)
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try? JSONSerialization.data(withJSONObject: [
                    "ref": "refs/heads/\(clean)",
                    "sha": baseSHA
                ])
                if let (data, resp) = try? await performBoundedGitHubRequest(req),
                   let http = resp as? HTTPURLResponse {
                    if !(200...201).contains(http.statusCode) && http.statusCode != 422 {
                        statusBanner = L10n.tr("Tạo branch trên GitHub thất bại: \(githubErrorMessage(from: data, statusCode: http.statusCode))", "Failed creating remote branch: \(githubErrorMessage(from: data, statusCode: http.statusCode))")
                        return false
                    }
                    lastSyncedRemoteCommitSHA = baseSHA
                }
            }
        }

        currentBranch = clean
        saveLocalRepoMeta(workspaceRoot: workspaceRoot)
        statusBanner = L10n.tr("Đã chuyển sang nhánh '\(clean)'.", "Switched to branch '\(clean)'.")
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
                statusBanner = L10n.tr("Tạo PR thất bại: \(githubErrorMessage(from: data, statusCode: code))", "PR creation failed: \(githubErrorMessage(from: data, statusCode: code))")
                return nil
            }
            statusBanner = L10n.tr("Đã tạo Pull Request thành công!", "Created Pull Request successfully!")
            return htmlURL
        } catch {
            statusBanner = L10n.tr("Lỗi tạo PR: \(error.localizedDescription)", "PR error: \(error.localizedDescription)")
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
        isBusy = true
        statusBanner = L10n.tr("Đang tạo Repository '\(name)' trên GitHub...", "Creating repository '\(name)' on GitHub...")
        do {
            let created = try await GitHubAccountService.shared.createRepository(
                name: name,
                description: description,
                isPrivate: isPrivate
            )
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
            statusBanner = L10n.tr("Publish thất bại: \(error.localizedDescription)", "Publish failed: \(error.localizedDescription)")
            return false
        }
    }

    private struct PullPreflightOutput: Sendable {
        struct ConflictEntry: Sendable {
            let operation: EditorSyncReview.Operation
            let path: String
            let content: String?
            let isBinary: Bool
        }

        struct PendingUpdate: Sendable {
            let source: URL
            let destination: URL
            let relativePath: String
        }

        let archivePaths: Set<String>
        let conflicts: [ConflictEntry]
        let updates: [PendingUpdate]
    }

    private nonisolated static let maxPulledFileBytes: Int64 = 20 * 1024 * 1024
    private nonisolated static let pullCompareChunkBytes = 64 * 1024
    private nonisolated static let maxBinaryBaselineFiles = 200
    private nonisolated static let maxBinaryBaselineTotalBytes: Int64 = 100 * 1024 * 1024

    private nonisolated static func computeFileSHA256Streaming(
        at url: URL,
        maxBytes: Int64 = maxPulledFileBytes
    ) -> (hash: String, bytesRead: Int64)? {
        guard let (fd, size) = openRegularFileDescriptor(url) else {
            return nil
        }
        defer { _ = Darwin.close(fd) }
        guard size <= maxBytes else {
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var hasher = SHA256()
        var totalRead: Int64 = 0
        do {
            while true {
                guard let chunk = try handle.read(upToCount: pullCompareChunkBytes), !chunk.isEmpty else {
                    break
                }
                totalRead += Int64(chunk.count)
                if totalRead > maxBytes {
                    return nil
                }
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return (hex, totalRead)
    }

    private nonisolated static func collectWorkspaceBinaryHashes(
        at root: URL,
        excludingTextPaths textPaths: Set<String>
    ) -> [String: String] {
        var hashes: [String: String] = [:]
        var totalBytesHashed: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else { return hashes }

        let rootCanon = WorkspaceManager.canonicalPath(root)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        for case let fileURL as URL in enumerator {
            if hashes.count >= maxBinaryBaselineFiles || totalBytesHashed >= maxBinaryBaselineTotalBytes {
                break
            }
            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) { continue }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = fileURL.lastPathComponent
            if ignoredWorkspaceEntries.contains(name) || name.hasPrefix(".3012") {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG),
                  st.st_size >= 0,
                  st.st_size <= maxPulledFileBytes else {
                continue
            }
            let remainingBudget = maxBinaryBaselineTotalBytes - totalBytesHashed
            guard st.st_size <= remainingBudget else { continue }

            let fileCanon = WorkspaceManager.canonicalPath(fileURL)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            guard !textPaths.contains(rel),
                  AgentFilePatchEngine.isSafeRelativePath(rel),
                  !ProjectFileAccess.hasProtectedSegment(rel),
                  !AgentContextSecretGuard.isSensitivePath(rel),
                  !GitSecretScanHelper.hasSymlinkInRelativeChain(rel, under: root) else {
                continue
            }
            let perFileCap = min(maxPulledFileBytes, remainingBudget)
            if let result = computeFileSHA256Streaming(at: fileURL, maxBytes: perFileCap) {
                hashes[rel] = result.hash
                totalBytesHashed += result.bytesRead
            }
        }
        return hashes
    }

    private nonisolated static func filesAreEqualChunked(urlA: URL, urlB: URL) -> Bool {
        guard let (fdA, sizeA) = openRegularFileDescriptor(urlA) else {
            return false
        }
        defer { _ = Darwin.close(fdA) }
        guard let (fdB, sizeB) = openRegularFileDescriptor(urlB) else {
            return false
        }
        defer { _ = Darwin.close(fdB) }
        guard sizeA == sizeB else {
            return false
        }
        if sizeA == 0 {
            return true
        }
        let handleA = FileHandle(fileDescriptor: fdA, closeOnDealloc: false)
        let handleB = FileHandle(fileDescriptor: fdB, closeOnDealloc: false)
        do {
            while true {
                let chunkA = try handleA.read(upToCount: pullCompareChunkBytes) ?? Data()
                let chunkB = try handleB.read(upToCount: pullCompareChunkBytes) ?? Data()
                if chunkA.isEmpty && chunkB.isEmpty {
                    return true
                }
                if chunkA != chunkB {
                    return false
                }
            }
        } catch {
            return false
        }
    }

    private nonisolated static func fileMatchesUTF8TextChunked(at url: URL, expectedText: String) -> Bool {
        let expectedData = Data(expectedText.utf8)
        guard let (fd, size) = openRegularFileDescriptor(url) else {
            return false
        }
        defer { _ = Darwin.close(fd) }
        guard size == Int64(expectedData.count) else {
            return false
        }
        if expectedData.isEmpty {
            return true
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            var offset = 0
            while offset < expectedData.count {
                let toRead = min(pullCompareChunkBytes, expectedData.count - offset)
                guard let chunk = try handle.read(upToCount: toRead),
                      chunk.count == toRead,
                      expectedData[offset..<(offset + toRead)] == chunk else {
                    return false
                }
                offset += toRead
            }
            let trailing = try handle.read(upToCount: 1) ?? Data()
            return trailing.isEmpty
        } catch {
            return false
        }
    }

    private nonisolated static func streamCopyAtomicallyBounded(
        from srcURL: URL,
        to dstURL: URL,
        maxBytes: Int64
    ) throws {
        let fm = FileManager.default
        let parentDir = dstURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tmpURL = parentDir.appendingPathComponent(".3012_pull_tmp_\(UUID().uuidString)")
        guard let (inFD, _) = openRegularFileDescriptor(srcURL) else {
            throw ProjectAgentFailure.recovery("Could not open source file for \(dstURL.lastPathComponent).")
        }
        defer { _ = Darwin.close(inFD) }
        let inHandle = FileHandle(fileDescriptor: inFD, closeOnDealloc: false)

        let fd = Darwin.open(tmpURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o644)
        guard fd >= 0 else {
            throw ProjectAgentFailure.recovery("Could not open staging file for \(dstURL.lastPathComponent).")
        }
        let outHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var copied: Int64 = 0
        do {
            defer { try? outHandle.close() }
            while true {
                guard let chunk = try inHandle.read(upToCount: pullCompareChunkBytes), !chunk.isEmpty else {
                    break
                }
                copied += Int64(chunk.count)
                if copied > maxBytes {
                    throw ProjectAgentFailure.limit("Pulled file exceeds \(maxBytes / (1024 * 1024)) MiB limit: \(dstURL.lastPathComponent)")
                }
                try outHandle.write(contentsOf: chunk)
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }

        do {
            var dstStat = Darwin.stat()
            if Darwin.lstat(dstURL.path, &dstStat) == 0 {
                guard (UInt32(dstStat.st_mode) & UInt32(S_IFMT)) != UInt32(S_IFLNK) else {
                    throw ProjectAgentFailure.invalidPath(dstURL.lastPathComponent)
                }
                _ = try fm.replaceItemAt(dstURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: dstURL)
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }
    }

    private nonisolated static func preflightPulledArchive(
        from extractedRoot: URL,
        into workspaceRoot: URL,
        baseline: [String: String],
        baselineBinaryHashes: [String: String]
    ) throws -> PullPreflightOutput {
        let fm = FileManager.default
        let rootPath = WorkspaceManager.canonicalPath(extractedRoot)
        let rootPrefix = rootPath == "/" ? "/" : rootPath + "/"
        guard let enumerator = fm.enumerator(
            at: extractedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw ProjectAgentFailure.recovery("Could not enumerate the downloaded archive; no files changed.")
        }

        var archivePaths = Set<String>()
        var updates: [PullPreflightOutput.PendingUpdate] = []
        var conflicts: [PullPreflightOutput.ConflictEntry] = []

        for case let srcURL as URL in enumerator {
            try Task.checkCancellation()
            var st = Darwin.stat()
            guard Darwin.lstat(srcURL.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) { throw ProjectAgentFailure.invalidPath(srcURL.lastPathComponent) }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = srcURL.lastPathComponent
            if [".git", ".3012", ".3012meta", ".ExternalMirror", ".3012git.json", ".3012baseline.json", ".3012deleted.json", "__MACOSX", ".DS_Store"].contains(name) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }

            let srcCanon = WorkspaceManager.canonicalPath(srcURL)
            guard srcCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(srcCanon.dropFirst(rootPrefix.count))
            guard AgentFilePatchEngine.isSafeRelativePath(rel) else { continue }
            if st.st_size > maxPulledFileBytes {
                throw ProjectAgentFailure.limit("Pulled file exceeds 20 MiB limit: \(rel)")
            }
            archivePaths.insert(rel)

            guard !GitSecretScanHelper.hasSymlinkInRelativeChain(rel, under: workspaceRoot) else {
                throw ProjectAgentFailure.invalidPath(rel)
            }
            let dstURL = try ProjectFileAccess.target(rel, root: workspaceRoot)

            var dstStat = Darwin.stat()
            if Darwin.lstat(dstURL.path, &dstStat) == 0 {
                let dstType = UInt32(dstStat.st_mode) & UInt32(S_IFMT)
                if dstType == UInt32(S_IFLNK) {
                    throw ProjectAgentFailure.invalidPath(rel)
                }
                if filesAreEqualChunked(urlA: srcURL, urlB: dstURL) {
                    continue
                }
                let matchesBaseline: Bool
                if let expectedText = baseline[rel] {
                    matchesBaseline = fileMatchesUTF8TextChunked(at: dstURL, expectedText: expectedText)
                } else if let expectedHash = baselineBinaryHashes[rel],
                          let localDigest = computeFileSHA256Streaming(at: dstURL) {
                    matchesBaseline = (localDigest.hash == expectedHash)
                } else {
                    matchesBaseline = false
                }
                if matchesBaseline {
                    updates.append(PullPreflightOutput.PendingUpdate(source: srcURL, destination: dstURL, relativePath: rel))
                } else {
                    let incomingText = TextFileTransaction.readSnapshot(at: srcURL, maxBytes: 2 * 1024 * 1024)
                    conflicts.append(PullPreflightOutput.ConflictEntry(operation: .upsert, path: rel, content: incomingText, isBinary: incomingText == nil))
                }
            } else if baseline[rel] != nil || baselineBinaryHashes[rel] != nil {
                // Tracked file was deleted locally -> conflict
                let incomingText = TextFileTransaction.readSnapshot(at: srcURL, maxBytes: 2 * 1024 * 1024)
                conflicts.append(PullPreflightOutput.ConflictEntry(operation: .upsert, path: rel, content: incomingText, isBinary: incomingText == nil))
            } else {
                updates.append(PullPreflightOutput.PendingUpdate(source: srcURL, destination: dstURL, relativePath: rel))
            }
        }

        // Preflight upstream deletions before mutating any file
        for (rel, oldText) in baseline where !archivePaths.contains(rel) {
            try Task.checkCancellation()
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !GitSecretScanHelper.hasSymlinkInRelativeChain(rel, under: workspaceRoot) else {
                throw ProjectAgentFailure.invalidPath(rel)
            }
            let localURL = try ProjectFileAccess.target(rel, root: workspaceRoot)
            var localStat = Darwin.stat()
            if Darwin.lstat(localURL.path, &localStat) == 0 {
                if (UInt32(localStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK) {
                    throw ProjectAgentFailure.invalidPath(rel)
                }
                if !fileMatchesUTF8TextChunked(at: localURL, expectedText: oldText) {
                    conflicts.append(PullPreflightOutput.ConflictEntry(operation: .delete, path: rel, content: nil, isBinary: false))
                }
            }
        }

        for (rel, expectedHash) in baselineBinaryHashes where !archivePaths.contains(rel) && baseline[rel] == nil {
            try Task.checkCancellation()
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !GitSecretScanHelper.hasSymlinkInRelativeChain(rel, under: workspaceRoot) else {
                throw ProjectAgentFailure.invalidPath(rel)
            }
            let localURL = try ProjectFileAccess.target(rel, root: workspaceRoot)
            var localStat = Darwin.stat()
            if Darwin.lstat(localURL.path, &localStat) == 0 {
                let localType = UInt32(localStat.st_mode) & UInt32(S_IFMT)
                if localType == UInt32(S_IFLNK) {
                    throw ProjectAgentFailure.invalidPath(rel)
                }
                let matchesExpected: Bool
                if localType == UInt32(S_IFREG),
                   let localDigest = computeFileSHA256Streaming(at: localURL) {
                    matchesExpected = (localDigest.hash == expectedHash)
                } else {
                    matchesExpected = false
                }
                if !matchesExpected {
                    conflicts.append(PullPreflightOutput.ConflictEntry(operation: .delete, path: rel, content: nil, isBinary: true))
                }
            }
        }

        return PullPreflightOutput(archivePaths: archivePaths, conflicts: conflicts, updates: updates)
    }

    private func copyAllPulledFiles(
        from extractedRoot: URL,
        into workspaceRoot: URL,
        baseline: [String: String],
        baselineBinaryHashes: [String: String],
        workspace: WorkspaceManager?
    ) async throws -> (updatedCount: Int, archiveRelativePaths: Set<String>) {
        guard workspace?.isApplyingAgentCheckpoint != true else {
            throw ProjectAgentFailure.recovery("Đang áp dụng checkpoint/Files sync. Chờ hoàn tất rồi Pull lại; chưa thay file từ archive.")
        }

        let preflight = try await Task.detached(priority: .userInitiated) {
            try GitService.preflightPulledArchive(
                from: extractedRoot,
                into: workspaceRoot,
                baseline: baseline,
                baselineBinaryHashes: baselineBinaryHashes
            )
        }.value

        if !preflight.conflicts.isEmpty {
            var binaryConflictPaths: [String] = []
            for item in preflight.conflicts {
                if item.isBinary {
                    binaryConflictPaths.append(item.path)
                } else if item.operation == .upsert {
                    if let text = item.content {
                        workspace?.stageSyncReview(operation: .upsert, path: item.path, content: text, source: "Git Pull")
                    } else {
                        binaryConflictPaths.append(item.path)
                    }
                } else {
                    workspace?.stageSyncReview(operation: item.operation, path: item.path, content: item.content, source: "Git Pull")
                }
            }
            workspace?.flushEditorSession()
            if !binaryConflictPaths.isEmpty {
                let preview = binaryConflictPaths.prefix(3).joined(separator: ", ")
                let extra = binaryConflictPaths.count > 3 ? " (+\(binaryConflictPaths.count - 3))" : ""
                let detail = L10n.tr(
                    "Xung đột file nhị phân/lớn không thể trộn trong khung duyệt văn bản: \(preview)\(extra). Hãy sao lưu hoặc xóa file cục bộ rồi Pull lại.",
                    "Binary/large file conflict cannot be staged for text review: \(preview)\(extra). Back up or remove the local file and pull again."
                )
                throw NSError(domain: "GitService", code: -1005, userInfo: [
                    NSLocalizedDescriptionKey: detail
                ])
            }
            throw ProjectAgentFailure.conflict(preflight.conflicts[0].path)
        }

        // Record bounded local timeline snapshots before overwriting existing files
        for update in preflight.updates {
            if let existingText = TextFileTransaction.readSnapshot(at: update.destination, maxBytes: 512 * 1024) {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: update.destination, content: existingText, label: "Before Git Pull")
            }
        }

        let updatesToApply = preflight.updates
        let updatedCount = try await Task.detached(priority: .userInitiated) {
            var written = 0
            for update in updatesToApply {
                try Task.checkCancellation()
                guard !GitSecretScanHelper.hasSymlinkInRelativeChain(update.relativePath, under: workspaceRoot) else {
                    throw ProjectAgentFailure.invalidPath(update.relativePath)
                }
                try GitService.streamCopyAtomicallyBounded(
                    from: update.source,
                    to: update.destination,
                    maxBytes: GitService.maxPulledFileBytes
                )
                written += 1
            }
            return written
        }.value

        return (updatedCount, preflight.archivePaths)
    }

    private func sanitizeExtractedCloneRoot(_ extractedRoot: URL, inside extractTemp: URL) throws {
        let fm = FileManager.default
        var rootStat = Darwin.stat()
        guard Darwin.lstat(extractedRoot.path, &rootStat) == 0 else {
            throw ProjectAgentFailure.invalidPath(extractedRoot.lastPathComponent)
        }
        let rootType = UInt32(rootStat.st_mode) & UInt32(S_IFMT)
        guard rootType == UInt32(S_IFDIR) else {
            throw ProjectAgentFailure.invalidPath(extractedRoot.lastPathComponent)
        }
        let tempCanon = WorkspaceManager.canonicalPath(extractTemp)
        let tempPrefix = tempCanon == "/" ? "/" : tempCanon + "/"
        let rootCanon = WorkspaceManager.canonicalPath(extractedRoot)
        guard rootCanon == tempCanon || rootCanon.hasPrefix(tempPrefix) else {
            throw ProjectAgentFailure.invalidPath(extractedRoot.lastPathComponent)
        }
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: extractedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw ProjectAgentFailure.invalidPath(extractedRoot.lastPathComponent)
        }
        let legacyMetaNames: Set<String> = [".3012git.json", ".3012baseline.json", ".3012deleted.json"]
        var itemsToRemove: [URL] = []
        for case let itemURL as URL in enumerator {
            var st = Darwin.stat()
            guard Darwin.lstat(itemURL.path, &st) == 0 else {
                throw ProjectAgentFailure.invalidPath(itemURL.lastPathComponent)
            }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) {
                itemsToRemove.append(itemURL)
                continue
            }
            guard fileType == UInt32(S_IFREG) || fileType == UInt32(S_IFDIR) else {
                throw ProjectAgentFailure.invalidPath(itemURL.lastPathComponent)
            }
            let itemCanon = WorkspaceManager.canonicalPath(itemURL)
            guard itemCanon.hasPrefix(rootPrefix) else {
                throw ProjectAgentFailure.invalidPath(itemURL.lastPathComponent)
            }
            if legacyMetaNames.contains(itemURL.lastPathComponent) {
                if fileType == UInt32(S_IFDIR) {
                    enumerator.skipDescendants()
                }
                itemsToRemove.append(itemURL)
            }
        }
        for removeURL in itemsToRemove {
            try fm.removeItem(at: removeURL)
        }
    }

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

    private func parseGitHubOwnerRepo(_ raw: String) -> (String, String)? {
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

    private nonisolated static let ignoredWorkspaceEntries: Set<String> = [
        ".git", ".3012", ".3012meta", ".ExternalMirror",
        ".3012git.json", ".3012baseline.json", ".3012deleted.json",
        ".DS_Store", "__MACOSX", "node_modules", ".build", "DerivedData", "packages"
    ]

    private func collectWorkspaceTextFiles(at root: URL) -> [String: String] {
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

    private func collectWorkspacePushableRelativePaths(at root: URL) -> [String] {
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
        self.currentBranch = trimmed
        self.lastSyncedRemoteCommitSHA = ""
        self.aheadCount = 0
        self.behindCount = 0
        self.lastPushRejectedNonFastForward = false
        self.saveLocalRepoMeta(workspaceRoot: workspaceRoot)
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
        self.remoteOriginURL = trimmed
        self.lastSyncedRemoteCommitSHA = ""
        self.aheadCount = 0
        self.behindCount = 0
        self.lastPushRejectedNonFastForward = false
        self.saveLocalRepoMeta(workspaceRoot: workspaceRoot)
        if !trimmed.isEmpty {
            Task { @MainActor [weak self] () -> Void in
                guard let self else { return }
                await self.refreshRemoteDivergence(workspaceRoot: workspaceRoot)
            }
        }
    }

    private func loadLocalRepoMeta(workspaceRoot: URL) {
        let canonRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let isWorkspaceSwitch = (lastLoadedMetaWorkspacePath != canonRoot)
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
                self.lastPushRejectedNonFastForward = false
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
                self.lastPushRejectedNonFastForward = false
            }
        }
    }

    private func saveLocalRepoMeta(workspaceRoot: URL) {
        let meta = StoredRepoMeta(
            branch: currentBranch,
            remoteURL: remoteOriginURL,
            commits: commits,
            lastSyncedRemoteCommitSHA: lastSyncedRemoteCommitSHA,
            localAheadCount: aheadCount,
            pendingPushDeletePaths: pendingPushDeletePaths
        )
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: metaFileURL(for: workspaceRoot), options: .atomic)
        }
    }
}
