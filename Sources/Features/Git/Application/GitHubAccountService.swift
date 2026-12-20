import Combine
import Darwin
import Foundation
import UIKit

private final class GitHubAccountRedirectSanitizer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private struct TaskKey: Hashable, Sendable {
        let objectID: ObjectIdentifier
        let taskIdentifier: Int

        init(_ task: URLSessionTask) {
            self.objectID = ObjectIdentifier(task)
            self.taskIdentifier = task.taskIdentifier
        }
    }

    private struct TaskPeerState {
        var didFinishMetrics: Bool = false
        var didComplete: Bool = false
        var isTrackedByCaller: Bool = false
        var removeOnComplete: Bool = false
        var blockedPeerIP: String? = nil
        var waiters: [CheckedContinuation<Bool, Never>] = []
        var completedAt: TimeInterval? = nil
    }

    private enum WaiterInstallResult {
        case installed
        case alreadyFinished(Bool)
        case cancelled
    }

    private let stateLock = NSLock()
    private var taskStates: [TaskKey: TaskPeerState] = [:]

    func registerTask(_ task: URLSessionTask) {
        let key = TaskKey(task)
        stateLock.lock()
        var state = taskStates[key] ?? TaskPeerState()
        state.isTrackedByCaller = true
        state.removeOnComplete = false
        taskStates[key] = state
        stateLock.unlock()
    }

    func clearTaskState(for task: URLSessionTask) {
        let key = TaskKey(task)
        stateLock.lock()
        var waiters: [CheckedContinuation<Bool, Never>] = []
        var finishedMetrics = false
        if var state = taskStates[key] {
            waiters = state.waiters
            state.waiters.removeAll()
            finishedMetrics = state.didFinishMetrics
            if state.didComplete {
                taskStates.removeValue(forKey: key)
            } else {
                state.isTrackedByCaller = false
                state.removeOnComplete = true
                taskStates[key] = state
            }
        }
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finishedMetrics)
        }
    }

    func didConnectToBlockedPeerIP(for task: URLSessionTask) -> Bool {
        let key = TaskKey(task)
        stateLock.lock()
        let blocked = taskStates[key]?.blockedPeerIP != nil
        stateLock.unlock()
        return blocked
    }

    private func hasFinishedMetrics(for key: TaskKey) -> Bool {
        stateLock.lock()
        let finished = taskStates[key]?.didFinishMetrics ?? false
        stateLock.unlock()
        return finished
    }

    private func installMetricsWaiter(
        _ continuation: CheckedContinuation<Bool, Never>,
        for key: TaskKey
    ) -> WaiterInstallResult {
        stateLock.lock()
        defer { stateLock.unlock() }
        var state = taskStates[key] ?? TaskPeerState()
        if state.didFinishMetrics {
            return .alreadyFinished(true)
        }
        if state.didComplete {
            return .alreadyFinished(false)
        }
        if Task.isCancelled {
            return .cancelled
        }
        state.waiters.append(continuation)
        taskStates[key] = state
        return .installed
    }

    private func drainMetricsWaiters(for key: TaskKey) {
        stateLock.lock()
        var waiters: [CheckedContinuation<Bool, Never>] = []
        var finished = false
        if var state = taskStates[key] {
            waiters = state.waiters
            state.waiters.removeAll()
            finished = state.didFinishMetrics
            taskStates[key] = state
        }
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finished)
        }
    }

    private func recordMetricsPeerIPCheck(for key: TaskKey, blockedIP: String?) {
        stateLock.lock()
        var state = taskStates[key] ?? TaskPeerState()
        if let blockedIP, state.blockedPeerIP == nil {
            state.blockedPeerIP = blockedIP
        }
        state.didFinishMetrics = true
        let waiters = state.waiters
        state.waiters.removeAll()
        taskStates[key] = state
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
    }

    private func markTaskCompleted(for key: TaskKey) {
        let now = Date().timeIntervalSinceReferenceDate
        stateLock.lock()
        var waiters: [CheckedContinuation<Bool, Never>] = []
        var finishedMetrics = false
        if var state = taskStates[key] {
            waiters = state.waiters
            state.waiters.removeAll()
            finishedMetrics = state.didFinishMetrics
            if state.removeOnComplete {
                taskStates.removeValue(forKey: key)
            } else {
                state.didComplete = true
                state.completedAt = now
                taskStates[key] = state
            }
        } else {
            var state = TaskPeerState()
            state.didComplete = true
            state.completedAt = now
            taskStates[key] = state
        }
        pruneCompletedStatesLocked(now: now)
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finishedMetrics)
        }
    }

    private func pruneCompletedStatesLocked(now: TimeInterval) {
        let ttl: TimeInterval = 15.0
        if taskStates.count > 16 {
            taskStates = taskStates.filter { _, state in
                if state.isTrackedByCaller || !state.didComplete {
                    return true
                }
                if let completedAt = state.completedAt {
                    return (now - completedAt) < ttl
                }
                return false
            }
        }
        if taskStates.count > 128 {
            let staleKeys = taskStates
                .filter { !$0.value.isTrackedByCaller && $0.value.didComplete }
                .sorted { ($0.value.completedAt ?? 0) < ($1.value.completedAt ?? 0) }
                .prefix(taskStates.count - 64)
                .map(\.key)
            for staleKey in staleKeys {
                taskStates.removeValue(forKey: staleKey)
            }
        }
    }

    func waitForMetricsIfNeeded(
        for task: URLSessionTask,
        timeoutNanoseconds: UInt64 = 500_000_000
    ) async -> Bool {
        let key = TaskKey(task)
        if hasFinishedMetrics(for: key) { return true }
        if Task.isCancelled { return hasFinishedMetrics(for: key) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                switch installMetricsWaiter(continuation, for: key) {
                case .installed:
                    Task.detached(priority: .utility) { [weak self] in
                        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                        self?.drainMetricsWaiters(for: key)
                    }
                case .alreadyFinished(let finished):
                    continuation.resume(returning: finished)
                case .cancelled:
                    continuation.resume(returning: false)
                }
            }
        } onCancel: {
            self.drainMetricsWaiters(for: key)
        }
    }

    private static func isPublicRemoteIPAddress(_ rawIP: String) -> Bool {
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
        let host = targetURL.host?.lowercased() ?? ""
        let origHost = task.originalRequest?.url?.host?.lowercased() ?? ""
        let prevHost = response.url?.host?.lowercased() ?? ""
        let isTrustedGitHubHost = (host == "api.github.com" || host == "github.com")
        let isCrossOrigin = !isTrustedGitHubHost
            || (!origHost.isEmpty && host != origHost)
            || (!prevHost.isEmpty && host != prevHost)
        if isCrossOrigin {
            let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            let nextMethod = (request.httpMethod ?? "GET").uppercased()
            let isSafeRead = (origMethod == "GET" || origMethod == "HEAD") && (nextMethod == "GET" || nextMethod == "HEAD")
            if !isSafeRead || request.httpBody != nil || request.httpBodyStream != nil {
                completionHandler(nil)
                return
            }
        }
        if !isTrustedGitHubHost {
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
        var verifiedPublicPeerCount = 0
        for transaction in metrics.transactionMetrics {
            if transaction.resourceFetchType == .localCache {
                blockedIP = "local-cache"
                break
            }
            if let rawAddress = transaction.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawAddress.isEmpty {
                if !Self.isPublicRemoteIPAddress(rawAddress) {
                    blockedIP = rawAddress
                    break
                }
                verifiedPublicPeerCount += 1
            } else {
                blockedIP = "unverified-peer"
                break
            }
        }
        if blockedIP == nil && verifiedPublicPeerCount == 0 {
            blockedIP = "unverified-peer"
        }
        if blockedIP != nil {
            task.cancel()
        }
        recordMetricsPeerIPCheck(for: TaskKey(task), blockedIP: blockedIP)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        markTaskCompleted(for: TaskKey(task))
    }
}

private final class GitHubAccountSessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var delegate: GitHubAccountRedirectSanitizer?

    func getOrCreate() -> (session: URLSession, delegate: GitHubAccountRedirectSanitizer) {
        lock.lock()
        defer { lock.unlock() }
        if let existing = session, let existingDelegate = delegate {
            return (existing, existingDelegate)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        let sanitizer = GitHubAccountRedirectSanitizer()
        let created = URLSession(configuration: cfg, delegate: sanitizer, delegateQueue: nil)
        session = created
        delegate = sanitizer
        return (created, sanitizer)
    }

    func invalidateAndCancel() {
        lock.lock()
        let existing = session
        session = nil
        delegate = nil
        lock.unlock()
        existing?.invalidateAndCancel()
    }
}

public struct GitHubAccountProfile: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var login: String
    public var name: String
    public var email: String
    public var avatarURL: String
    public var authKind: String
    public var hasPrivateRepoAccess: Bool
    public var scopesSummary: String
    public var addedAt: Date

    public init(
        id: String,
        login: String,
        name: String,
        email: String,
        avatarURL: String,
        authKind: String,
        hasPrivateRepoAccess: Bool,
        scopesSummary: String,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.login = login
        self.name = name
        self.email = email
        self.avatarURL = avatarURL
        self.authKind = authKind
        self.hasPrivateRepoAccess = hasPrivateRepoAccess
        self.scopesSummary = scopesSummary
        self.addedAt = addedAt
    }
}

public struct GitHubRepoItem: Codable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let fullName: String
    public let ownerLogin: String
    public let isPrivate: Bool
    public let isFork: Bool
    public let description: String
    public let language: String
    public let stargazersCount: Int
    public let updatedAt: Date
    public let defaultBranch: String
    public let cloneURL: String
    public let htmlURL: String
    public let isOrganizationRepo: Bool
    public var isStarred: Bool

    public init(
        id: Int,
        name: String,
        fullName: String,
        ownerLogin: String,
        isPrivate: Bool,
        isFork: Bool,
        description: String,
        language: String,
        stargazersCount: Int,
        updatedAt: Date,
        defaultBranch: String,
        cloneURL: String,
        htmlURL: String,
        isOrganizationRepo: Bool,
        isStarred: Bool
    ) {
        self.id = id
        self.name = name
        self.fullName = fullName
        self.ownerLogin = ownerLogin
        self.isPrivate = isPrivate
        self.isFork = isFork
        self.description = description
        self.language = language
        self.stargazersCount = stargazersCount
        self.updatedAt = updatedAt
        self.defaultBranch = defaultBranch
        self.cloneURL = cloneURL
        self.htmlURL = htmlURL
        self.isOrganizationRepo = isOrganizationRepo
        self.isStarred = isStarred
    }
}

public struct GitHubWorkflowRun: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let displayTitle: String
    public let headBranch: String
    public let headSHA: String
    public let status: String
    public let conclusion: String
    public let event: String
    public let runNumber: Int
    public let htmlURL: String
    public let updatedAt: Date
}

public struct GitHubReleaseAsset: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let sizeBytes: Int
    public let downloadURL: String
    public let downloadCount: Int
}

public struct GitHubReleaseItem: Identifiable, Equatable, Sendable {
    public let id: Int
    public let tagName: String
    public let name: String
    public let htmlURL: String
    public let publishedAt: Date
    public let isPrerelease: Bool
    public let assets: [GitHubReleaseAsset]
}

public enum GitHubDeviceFlowState: Equatable, Sendable {
    case idle
    case requestingCode
    case awaitingUser(userCode: String, verificationURI: String, expiresIn: Int)
    case authorized(login: String)
    case failed(String)
}

@MainActor
public final class GitHubAccountService: ObservableObject {
    public static let shared = GitHubAccountService()

    @Published public private(set) var accounts: [GitHubAccountProfile] = []
    @Published public private(set) var activeAccountID: String? = nil
    @Published public private(set) var repositories: [GitHubRepoItem] = []
    @Published public private(set) var starredRepositories: [GitHubRepoItem] = []
    @Published public private(set) var isLoadingRepos: Bool = false
    @Published public private(set) var hasMoreRepoPages: Bool = false
    @Published public private(set) var isAuthenticating: Bool = false
    @Published public var deviceFlowState: GitHubDeviceFlowState = .idle
    @Published public var statusMessage: String = ""
    @Published public var errorMessage: String? = nil
    @Published public var customOAuthClientID: String {
        didSet {
            UserDefaults.standard.set(customOAuthClientID, forKey: customClientIDKey)
        }
    }

    private let defaultOAuthClientID = "178c6fc778ccc68e1d6a"
    private let accountsKey = "3012.github.accounts"
    private let activeAccountKey = "3012.github.activeAccountID"
    private let customClientIDKey = "3012.github.oauthClientID"
    private let legacyPATKey = "git.github.pat"
    private let isoFormatter: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt
    }()

    private var currentRepoPage: Int = 1
    private var pollingTask: Task<Void, Never>? = nil
    private var repoFetchGeneration: UInt64 = 0
    private var deviceFlowGeneration: UInt64 = 0
    private var authGeneration: UInt64 = 0
    private let apiSessionBox = GitHubAccountSessionBox()

    deinit {
        apiSessionBox.invalidateAndCancel()
    }

    private nonisolated func performBoundedRequest(
        _ request: URLRequest,
        maxBytes: Int = 10 * 1024 * 1024
    ) async throws -> (Data, URLResponse) {
        let (session, delegate) = apiSessionBox.getOrCreate()
        let (asyncBytes, response) = try await session.bytes(for: request)
        let task = asyncBytes.task
        delegate.registerTask(task)
        defer { delegate.clearTaskState(for: task) }
        if let finalURL = response.url,
           !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(finalURL.absoluteString) {
            task.cancel()
            throw NSError(domain: "GitHubAccountService", code: -1003, userInfo: [
                NSLocalizedDescriptionKey: "Blocked redirect to untrusted or non-public URL."
            ])
        }
        if response.expectedContentLength > Int64(maxBytes) {
            task.cancel()
            throw NSError(domain: "GitHubAccountService", code: -1004, userInfo: [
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
                task.cancel()
                throw NSError(domain: "GitHubAccountService", code: -1004, userInfo: [
                    NSLocalizedDescriptionKey: "GitHub API response exceeds \(maxBytes / (1024 * 1024)) MiB limit."
                ])
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        let metricsVerified = await delegate.waitForMetricsIfNeeded(for: task)
        try Task.checkCancellation()
        if !metricsVerified || delegate.didConnectToBlockedPeerIP(for: task) {
            throw NSError(domain: "GitHubAccountService", code: -1003, userInfo: [
                NSLocalizedDescriptionKey: "Blocked connection to disallowed or unverified peer IP address."
            ])
        }
        return (data, response)
    }

    public var effectiveOAuthClientID: String {
        let custom = customOAuthClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? defaultOAuthClientID : custom
    }

    public var activeAccount: GitHubAccountProfile? {
        guard let activeAccountID else { return accounts.first }
        return accounts.first(where: { $0.id == activeAccountID }) ?? accounts.first
    }

    public var isSignedIn: Bool {
        activeAccount != nil || !activeToken.isEmpty
    }

    public var activeToken: String {
        if let acct = activeAccount {
            return (KeychainVault.loadString(forKey: tokenKey(for: acct.id)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard accounts.isEmpty else { return "" }
        return (KeychainVault.loadString(forKey: legacyPATKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init() {
        self.customOAuthClientID = UserDefaults.standard.string(forKey: customClientIDKey) ?? ""
        loadPersistedAccounts()

        if accounts.isEmpty {
            let legacy = (KeychainVault.loadString(forKey: legacyPATKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacy.isEmpty {
                Task { @MainActor [weak self] () -> Void in
                    guard let self else { return }
                    _ = await self.signInWithToken(legacy, authKind: "pat", silentMigration: true)
                }
            }
        } else {
            syncActiveTokenToLegacyPAT()
        }
    }

    private func tokenKey(for accountID: String) -> String {
        "github.account.token.\(accountID)"
    }

    private func loadPersistedAccounts() {
        if let data = UserDefaults.standard.data(forKey: accountsKey),
           let decoded = try? JSONDecoder().decode([GitHubAccountProfile].self, from: data) {
            accounts = decoded
        }
        let storedActive = UserDefaults.standard.string(forKey: activeAccountKey)
        if let storedActive, accounts.contains(where: { $0.id == storedActive }) {
            activeAccountID = storedActive
        } else {
            activeAccountID = accounts.first?.id
        }
    }

    private func persistAccounts() {
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: accountsKey)
        }
        if let activeAccountID {
            UserDefaults.standard.set(activeAccountID, forKey: activeAccountKey)
        } else {
            UserDefaults.standard.removeObject(forKey: activeAccountKey)
        }
    }

    private func syncActiveTokenToLegacyPAT() {
        if let acct = activeAccount,
           let token = KeychainVault.loadString(forKey: tokenKey(for: acct.id))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !token.isEmpty {
            KeychainVault.saveString(token, forKey: legacyPATKey)
        } else {
            KeychainVault.delete(forKey: legacyPATKey)
        }
    }

    private func makeGitHubAPIRequest(url: URL, method: String = "GET", token: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue("3012-Mobile-IDE/5.2", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func githubAPIURL(pathSegments: [String], queryItems: [URLQueryItem] = []) -> URL? {
        guard !pathSegments.isEmpty else { return nil }
        var validated: [String] = []
        validated.reserveCapacity(pathSegments.count)
        for rawSegment in pathSegments {
            let segment = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !segment.isEmpty,
                  segment != ".",
                  segment != "..",
                  !segment.contains("/"),
                  !segment.contains("\\") else {
                return nil
            }
            validated.append(segment)
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/" + validated.joined(separator: "/")
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url
    }

    private func formEncode(_ pairs: [(String, String)]) -> Data? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = pairs.map { key, value -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return encoded.data(using: .utf8)
    }

    private func validatedGitHubVerificationURI(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = (trimmed?.isEmpty == false) ? trimmed! : "https://github.com/login/device"
        guard let url = URL(string: candidate),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com",
              url.user == nil,
              url.password == nil,
              url.port == nil || url.port == 443,
              url.path.hasPrefix("/") else {
            return nil
        }
        return url.absoluteString
    }

    // MARK: - 1-Tap GitHub OAuth Device Flow
    public func startDeviceFlow(scope: String = "repo read:org user:email workflow gist") {
        deviceFlowGeneration &+= 1
        let flowGen = deviceFlowGeneration
        pollingTask?.cancel()
        pollingTask = nil
        errorMessage = nil
        deviceFlowState = .requestingCode
        statusMessage = L10n.tr("Đang xin mã đăng nhập từ GitHub...", "Requesting GitHub login code...")

        let clientID = effectiveOAuthClientID
        pollingTask = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            guard let codeURL = URL(string: "https://github.com/login/device/code") else {
                self.deviceFlowState = .failed("URL GitHub Device Flow không hợp lệ.")
                return
            }
            var req = URLRequest(url: codeURL)
            req.httpMethod = "POST"
            req.timeoutInterval = 30
            req.setValue("3012-Mobile-IDE/5.2", forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = self.formEncode([
                ("client_id", clientID),
                ("scope", scope)
            ])

            do {
                guard !Task.isCancelled, self.deviceFlowGeneration == flowGen else { return }
                let (data, resp) = try await self.performBoundedRequest(req)
                guard !Task.isCancelled, self.deviceFlowGeneration == flowGen else { return }
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    let msg = L10n.tr("Không đọc được phản hồi từ GitHub (HTTP \(status)).", "Invalid GitHub response (HTTP {0}).", values: ["\(status)"])
                    self.deviceFlowState = .failed(msg)
                    self.errorMessage = msg
                    return
                }
                if let errCode = json["error"] as? String {
                    let desc = (json["error_description"] as? String) ?? errCode
                    self.deviceFlowState = .failed(desc)
                    self.errorMessage = desc
                    return
                }
                guard (200...299).contains(status),
                      let deviceCode = json["device_code"] as? String,
                      let userCode = json["user_code"] as? String else {
                    let msg = (json["error_description"] as? String)
                        ?? L10n.tr("GitHub từ chối tạo mã Device Flow (HTTP \(status)).", "GitHub refused Device Flow request (HTTP {0}).", values: ["\(status)"])
                    self.deviceFlowState = .failed(msg)
                    self.errorMessage = msg
                    return
                }

                guard let verificationURI = self.validatedGitHubVerificationURI(json["verification_uri"] as? String) else {
                    let msg = L10n.tr("URL xác thực GitHub không hợp lệ.", "GitHub returned an untrusted verification URL.")
                    self.deviceFlowState = .failed(msg)
                    self.errorMessage = msg
                    return
                }
                let expiresIn = max(30, (json["expires_in"] as? Int) ?? 900)
                var intervalSeconds = max(5, min(300, (json["interval"] as? Int) ?? 5))

                UIPasteboard.general.string = userCode
                self.deviceFlowState = .awaitingUser(
                    userCode: userCode,
                    verificationURI: verificationURI,
                    expiresIn: expiresIn
                )
                self.statusMessage = L10n.tr(
                    "Đã copy mã \(userCode). Hãy mở trình duyệt GitHub và dán mã để cấp quyền.",
                    "Copied code {0}. Open GitHub in browser and authorize access.", values: ["\(userCode)"])

                guard let tokenURL = URL(string: "https://github.com/login/oauth/access_token") else {
                    self.deviceFlowState = .failed("URL OAuth Token không hợp lệ.")
                    return
                }

                let deadline = Date().addingTimeInterval(TimeInterval(expiresIn))
                while !Task.isCancelled && self.deviceFlowGeneration == flowGen && Date() < deadline {
                    try? await Task.sleep(nanoseconds: UInt64(intervalSeconds) * 1_000_000_000)
                    guard !Task.isCancelled, self.deviceFlowGeneration == flowGen else { return }

                    var pollReq = URLRequest(url: tokenURL)
                    pollReq.httpMethod = "POST"
                    pollReq.timeoutInterval = 30
                    pollReq.setValue("3012-Mobile-IDE/5.2", forHTTPHeaderField: "User-Agent")
                    pollReq.setValue("application/json", forHTTPHeaderField: "Accept")
                    pollReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    pollReq.httpBody = self.formEncode([
                        ("client_id", clientID),
                        ("device_code", deviceCode),
                        ("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
                    ])

                    let pollResult = try? await self.performBoundedRequest(pollReq)
                    guard !Task.isCancelled, self.deviceFlowGeneration == flowGen else { return }
                    guard let (pollData, _) = pollResult,
                          let pollJSON = try? JSONSerialization.jsonObject(with: pollData) as? [String: Any] else {
                        continue
                    }

                    if let accessToken = pollJSON["access_token"] as? String, !accessToken.isEmpty {
                        guard !Task.isCancelled, self.deviceFlowGeneration == flowGen else { return }
                        let ok = await self.signInWithToken(accessToken, authKind: "oauth_device")
                        guard !Task.isCancelled, self.deviceFlowGeneration == flowGen else { return }
                        if ok, let login = self.activeAccount?.login {
                            self.deviceFlowState = .authorized(login: login)
                        } else if !ok {
                            let errText = self.errorMessage ?? L10n.tr("Không thể xác thực tài khoản GitHub.", "Failed to verify GitHub account.")
                            self.deviceFlowState = .failed(errText)
                        }
                        return
                    }

                    if let err = pollJSON["error"] as? String {
                        switch err {
                        case "authorization_pending":
                            continue
                        case "slow_down":
                            if let serverInterval = pollJSON["interval"] as? Int, serverInterval > intervalSeconds {
                                intervalSeconds = min(300, serverInterval)
                            } else {
                                intervalSeconds = min(300, intervalSeconds + 5)
                            }
                        case "expired_token":
                            let msg = L10n.tr("Mã xác nhận đã hết hạn. Vui lòng thử lại.", "Device code expired. Please try again.")
                            self.deviceFlowState = .failed(msg)
                            self.errorMessage = msg
                            return
                        case "access_denied":
                            let msg = L10n.tr("Bạn đã từ chối cấp quyền trên GitHub.", "Authorization was denied on GitHub.")
                            self.deviceFlowState = .failed(msg)
                            self.errorMessage = msg
                            return
                        default:
                            let desc = (pollJSON["error_description"] as? String) ?? err
                            self.deviceFlowState = .failed(desc)
                            self.errorMessage = desc
                            return
                        }
                    }
                }

                if !Task.isCancelled && self.deviceFlowGeneration == flowGen {
                    let msg = L10n.tr("Hết thời gian chờ xác nhận GitHub.", "Timed out waiting for GitHub authorization.")
                    self.deviceFlowState = .failed(msg)
                    self.errorMessage = msg
                }
            } catch {
                if !Task.isCancelled && self.deviceFlowGeneration == flowGen {
                    let msg = error.localizedDescription
                    self.deviceFlowState = .failed(msg)
                    self.errorMessage = msg
                }
            }
        }
    }

    public func cancelDeviceFlow() {
        deviceFlowGeneration &+= 1
        pollingTask?.cancel()
        pollingTask = nil
        deviceFlowState = .idle
        statusMessage = L10n.tr("Đã hủy phiên đăng nhập GitHub.", "Cancelled GitHub login.")
    }

    // MARK: - Sign In With Token (PAT / OAuth Token) & Scope Inspection
    @discardableResult
    public func signInWithToken(_ rawToken: String, authKind: String = "pat", silentMigration: Bool = false) async -> Bool {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            if !silentMigration {
                errorMessage = L10n.tr("Vui lòng nhập GitHub Token hợp lệ.", "Please enter a valid GitHub Token.")
            }
            return false
        }
        guard let userURL = githubAPIURL(pathSegments: ["user"]) else { return false }

        if authKind != "oauth_device" {
            deviceFlowGeneration &+= 1
            pollingTask?.cancel()
            pollingTask = nil
            if deviceFlowState != .idle {
                deviceFlowState = .idle
            }
        }

        authGeneration &+= 1
        let currentAuthGen = authGeneration
        isAuthenticating = true
        if !silentMigration {
            errorMessage = nil
            statusMessage = L10n.tr("Đang kiểm tra tài khoản GitHub...", "Verifying GitHub account...")
        }
        defer {
            if self.authGeneration == currentAuthGen {
                self.isAuthenticating = false
            }
        }

        do {
            guard !Task.isCancelled, self.authGeneration == currentAuthGen else { return false }
            let userReq = makeGitHubAPIRequest(url: userURL, token: token)
            let (data, resp) = try await performBoundedRequest(userReq)
            guard !Task.isCancelled, self.authGeneration == currentAuthGen else { return false }
            guard let http = resp as? HTTPURLResponse else {
                if !silentMigration {
                    errorMessage = L10n.tr("Không nhận được phản hồi HTTP từ GitHub.", "No HTTP response from GitHub.")
                }
                return false
            }

            guard (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let login = json["login"] as? String, !login.isEmpty else {
                if silentMigration && http.statusCode == 401 {
                    KeychainVault.delete(forKey: legacyPATKey)
                }
                if !silentMigration {
                    let apiMsg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
                    if http.statusCode == 401 {
                        errorMessage = L10n.tr("Token không hợp lệ hoặc đã bị thu hồi (HTTP 401).", "Invalid or revoked GitHub token (HTTP 401).")
                    } else {
                        errorMessage = apiMsg ?? L10n.tr("Đăng nhập GitHub thất bại (HTTP \(http.statusCode)).", "GitHub sign-in failed (HTTP {0}).", values: ["\(http.statusCode)"])
                    }
                }
                return false
            }

            let idString: String
            if let numID = json["id"] as? Int {
                idString = String(numID)
            } else {
                idString = login.lowercased()
            }
            let displayName = ((json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? login
            let avatarURL = (json["avatar_url"] as? String) ?? ""
            var resolvedEmail = ((json["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
            if resolvedEmail.isEmpty {
                resolvedEmail = await fetchPrimaryEmail(token: token) ?? "\(idString)+\(login)@users.noreply.github.com"
                guard !Task.isCancelled, self.authGeneration == currentAuthGen else { return false }
            }

            // Classic PATs & OAuth tokens report X-OAuth-Scopes header; Fine-grained PATs (github_pat_...) omit it.
            let oauthScopesEntry = http.allHeaderFields.first { key, _ in
                "\(key)".lowercased() == "x-oauth-scopes"
            }
            var hasPrivateAccess = false
            var scopesSummary = ""
            if let headerValue = oauthScopesEntry?.value as? String {
                let rawScopesHeader = headerValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let scopes = rawScopesHeader
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                hasPrivateAccess = scopes.contains("repo")
                scopesSummary = scopes.isEmpty
                    ? L10n.tr("Không có scope (Chỉ đọc Public)", "No scopes (Public read-only)")
                    : scopes.joined(separator: ", ")
            } else {
                let canReadPrivate = await probePrivateRepoAccess(token: token, userJSON: json)
                guard !Task.isCancelled, self.authGeneration == currentAuthGen else { return false }
                hasPrivateAccess = canReadPrivate
                scopesSummary = canReadPrivate
                    ? L10n.tr("Fine-grained / App Token (Private OK)", "Fine-grained / App Token (Private OK)")
                    : L10n.tr("Public Only (chỉ đọc repo công khai)", "Public Only (limited scope)")
            }

            let profile = GitHubAccountProfile(
                id: idString,
                login: login,
                name: displayName,
                email: resolvedEmail,
                avatarURL: avatarURL,
                authKind: authKind,
                hasPrivateRepoAccess: hasPrivateAccess,
                scopesSummary: scopesSummary,
                addedAt: Date()
            )

            KeychainVault.saveString(token, forKey: tokenKey(for: idString))
            KeychainVault.saveString(token, forKey: legacyPATKey)

            if let existingIdx = accounts.firstIndex(where: { $0.id == idString }) {
                accounts[existingIdx] = profile
            } else {
                accounts.insert(profile, at: 0)
            }
            activeAccountID = idString
            persistAccounts()

            statusMessage = L10n.tr("Đã kết nối @\(login) (\(hasPrivateAccess ? "Private & Public" : "Public")).", "Connected @{0} ({1}).", values: ["\(login)", "\(hasPrivateAccess ? "Private & Public" : "Public")"])
            await refreshRepositories(reset: true)
            return true
        } catch {
            if !Task.isCancelled && self.authGeneration == currentAuthGen && !silentMigration {
                errorMessage = L10n.tr("Lỗi kết nối GitHub: \(error.localizedDescription)", "GitHub connection error: {0}", values: ["\(error.localizedDescription)"])
            }
            return false
        }
    }

    private func fetchPrimaryEmail(token: String) async -> String? {
        guard let url = githubAPIURL(pathSegments: ["user", "emails"]) else { return nil }
        let req = makeGitHubAPIRequest(url: url, token: token)
        guard let (data, resp) = try? await performBoundedRequest(req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        if let primary = items.first(where: { ($0["primary"] as? Bool) == true && ($0["verified"] as? Bool) == true }),
           let email = primary["email"] as? String {
            return email
        }
        return items.first(where: { ($0["verified"] as? Bool) == true })?["email"] as? String
    }

    private func probePrivateRepoAccess(token: String, userJSON: [String: Any]) async -> Bool {
        if (userJSON["total_private_repos"] as? Int) != nil || (userJSON["owned_private_repos"] as? Int) != nil {
            return true
        }
        guard let url = githubAPIURL(
            pathSegments: ["user", "repos"],
            queryItems: [
                URLQueryItem(name: "visibility", value: "private"),
                URLQueryItem(name: "per_page", value: "1")
            ]
        ) else {
            return false
        }
        let req = makeGitHubAPIRequest(url: url, token: token)
        guard let (data, resp) = try? await performBoundedRequest(req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return false
        }
        return !items.isEmpty
    }

    // MARK: - Multi-Account Switching & Sign Out
    public func switchActiveAccount(to id: String) {
        guard accounts.contains(where: { $0.id == id }) else { return }
        repoFetchGeneration &+= 1
        activeAccountID = id
        persistAccounts()
        syncActiveTokenToLegacyPAT()
        repositories = []
        starredRepositories = []
        hasMoreRepoPages = false
        errorMessage = nil
        if let login = activeAccount?.login {
            statusMessage = L10n.tr("Đã chuyển sang tài khoản @\(login).", "Switched to @{0}.", values: ["\(login)"])
        }
        Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            await self.refreshRepositories(reset: true)
        }
    }

    public func signOutAccount(id: String) {
        let wasActive = (activeAccountID == id)
        accounts.removeAll { $0.id == id }
        KeychainVault.delete(forKey: tokenKey(for: id))
        if wasActive || activeAccountID == nil {
            activeAccountID = accounts.first?.id
        }
        persistAccounts()
        if let active = activeAccount {
            syncActiveTokenToLegacyPAT()
            if wasActive {
                repoFetchGeneration &+= 1
                repositories = []
                starredRepositories = []
                hasMoreRepoPages = false
                statusMessage = L10n.tr("Đã đăng xuất tài khoản cũ, đang dùng @\(active.login).", "Signed out account; active account is @{0}.", values: ["\(active.login)"])
                Task { @MainActor [weak self] () -> Void in
                    guard let self else { return }
                    await self.refreshRepositories(reset: true)
                }
            }
        } else {
            repoFetchGeneration &+= 1
            KeychainVault.delete(forKey: legacyPATKey)
            repositories = []
            starredRepositories = []
            hasMoreRepoPages = false
            statusMessage = L10n.tr("Đã đăng xuất khỏi GitHub.", "Signed out from GitHub.")
        }
    }

    // MARK: - Deep Link (`3012sync://github-auth`)
    public func handleIncomingURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "3012sync",
              url.host?.lowercased() == "github-auth" else {
            return false
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let hasRawToken = items.contains {
            ($0.name == "token" || $0.name == "pat")
                && !($0.value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        if hasRawToken {
            errorMessage = L10n.tr(
                "Vì lý do bảo mật, 3012 không tự động đăng nhập từ token trong liên kết ngoài. Hãy dùng GitHub Device Flow hoặc dán PAT thủ công trong Cài đặt GitHub.",
                "For security, 3012 rejects automatic sign-in from tokens in external URLs. Please use GitHub Device Flow or paste your PAT manually in GitHub Settings."
            )
            statusMessage = ""
        } else {
            statusMessage = L10n.tr(
                "Hãy đăng nhập GitHub bằng Device Flow hoặc dán PAT trong Cài đặt GitHub.",
                "Sign in to GitHub using Device Flow or a Personal Access Token in GitHub Settings."
            )
        }
        return true
    }

    // MARK: - Repositories, Branches & Creation
    public func refreshRepositories(reset: Bool = true) async {
        repoFetchGeneration &+= 1
        let fetchGen = repoFetchGeneration
        let capturedAccountID = activeAccountID
        let capturedLogin = activeAccount?.login.lowercased() ?? ""
        let token = activeToken
        guard !token.isEmpty else {
            repositories = []
            starredRepositories = []
            hasMoreRepoPages = false
            return
        }

        let targetPage = reset ? 1 : (currentRepoPage + 1)
        isLoadingRepos = true
        errorMessage = nil
        defer {
            if self.repoFetchGeneration == fetchGen {
                isLoadingRepos = false
            }
        }

        guard let reposURL = githubAPIURL(
            pathSegments: ["user", "repos"],
            queryItems: [
                URLQueryItem(name: "per_page", value: "100"),
                URLQueryItem(name: "sort", value: "updated"),
                URLQueryItem(name: "direction", value: "desc"),
                URLQueryItem(name: "affiliation", value: "owner,collaborator,organization_member"),
                URLQueryItem(name: "visibility", value: "all"),
                URLQueryItem(name: "page", value: String(targetPage))
            ]
        ) else {
            return
        }

        do {
            let repoReq = makeGitHubAPIRequest(url: reposURL, token: token)
            async let repoResponse = performBoundedRequest(repoReq)

            var fetchedStarred: [GitHubRepoItem]? = nil
            var starredIDs = Set(starredRepositories.map(\.id))

            if reset,
               let starURL = githubAPIURL(
                   pathSegments: ["user", "starred"],
                   queryItems: [URLQueryItem(name: "per_page", value: "100")]
               ) {
                let starReq = makeGitHubAPIRequest(url: starURL, token: token)
                if let (starData, starResp) = try? await performBoundedRequest(starReq),
                   let starHTTP = starResp as? HTTPURLResponse,
                   (200...299).contains(starHTTP.statusCode),
                   let starArray = try? JSONSerialization.jsonObject(with: starData) as? [[String: Any]] {
                    let parsedStars = starArray.compactMap { parseRepoJSON($0, activeLoginOverride: capturedLogin, forcedStarred: true) }
                    fetchedStarred = parsedStars
                    starredIDs = Set(parsedStars.map(\.id))
                }
            }

            let (repoData, resp) = try await repoResponse
            guard self.repoFetchGeneration == fetchGen, self.activeAccountID == capturedAccountID else { return }
            guard let http = resp as? HTTPURLResponse else {
                errorMessage = L10n.tr("Lỗi phản hồi từ GitHub API.", "Invalid GitHub API response.")
                return
            }
            guard (200...299).contains(http.statusCode),
                  let rawArray = try? JSONSerialization.jsonObject(with: repoData) as? [[String: Any]] else {
                let msg = (try? JSONSerialization.jsonObject(with: repoData) as? [String: Any])?["message"] as? String
                errorMessage = msg ?? L10n.tr("Không thể tải danh sách repo (HTTP \(http.statusCode)).", "Failed to load repositories (HTTP {0}).", values: ["\(http.statusCode)"])
                return
            }

            let parsedPage = rawArray.compactMap { dict -> GitHubRepoItem? in
                guard var item = parseRepoJSON(dict, activeLoginOverride: capturedLogin) else { return nil }
                if starredIDs.contains(item.id) {
                    item.isStarred = true
                }
                return item
            }

            if let fetchedStarred {
                starredRepositories = fetchedStarred
            }

            if reset {
                repositories = parsedPage
                currentRepoPage = 1
            } else {
                var existingIDs = Set(repositories.map(\.id))
                for item in parsedPage where !existingIDs.contains(item.id) {
                    existingIDs.insert(item.id)
                    repositories.append(item)
                }
                currentRepoPage = targetPage
            }
            hasMoreRepoPages = (parsedPage.count == 100)

            let privateCount = repositories.filter(\.isPrivate).count
            statusMessage = L10n.tr(
                "Đã tải \(repositories.count) repo (\(privateCount) Private).",
                "Loaded {0} repositories ({1} Private).", values: ["\(repositories.count)", "\(privateCount)"])
        } catch {
            guard self.repoFetchGeneration == fetchGen, self.activeAccountID == capturedAccountID else { return }
            errorMessage = L10n.tr("Lỗi tải kho repo: \(error.localizedDescription)", "Error loading repositories: {0}", values: ["\(error.localizedDescription)"])
        }
    }

    public func fetchBranches(owner: String, repo: String) async -> [String] {
        guard let url = githubAPIURL(
            pathSegments: ["repos", owner, repo, "branches"],
            queryItems: [URLQueryItem(name: "per_page", value: "100")]
        ) else {
            return []
        }
        let req = makeGitHubAPIRequest(url: url, token: activeToken)
        guard let (data, resp) = try? await performBoundedRequest(req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return arr.compactMap { $0["name"] as? String }
    }

    public func createRepository(name: String, description: String, isPrivate: Bool) async throws -> GitHubRepoItem {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("Tên repository không được để trống.", "Repository name cannot be empty.")
            ])
        }
        let token = activeToken
        guard !token.isEmpty else {
            throw NSError(domain: "GitHubAccountService", code: 401, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("Bạn chưa kết nối tài khoản GitHub.", "No GitHub account connected.")
            ])
        }
        guard let url = githubAPIURL(pathSegments: ["user", "repos"]) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [
                NSLocalizedDescriptionKey: "Invalid GitHub API URL"
            ])
        }

        let payload: [String: Any] = [
            "name": cleanName,
            "description": description.trimmingCharacters(in: .whitespacesAndNewlines),
            "private": isPrivate,
            "auto_init": true
        ]
        var req = makeGitHubAPIRequest(url: url, method: "POST", token: token)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await performBoundedRequest(req)
        guard let http = resp as? HTTPURLResponse else {
            throw NSError(domain: "GitHubAccountService", code: 500, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("Không nhận được phản hồi từ GitHub.", "No response from GitHub.")
            ])
        }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (200...201).contains(http.statusCode),
              let dict = json,
              let createdItem = parseRepoJSON(dict) else {
            let apiMsg = (json?["message"] as? String) ?? L10n.tr("Tạo repository thất bại (HTTP \(http.statusCode)).", "Failed to create repository (HTTP {0}).", values: ["\(http.statusCode)"])
            throw NSError(domain: "GitHubAccountService", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: apiMsg
            ])
        }

        repositories.removeAll { $0.id == createdItem.id }
        repositories.insert(createdItem, at: 0)
        return createdItem
    }

    // MARK: - GitHub Actions CI & Releases
    public func fetchWorkflowRuns(owner: String, repo: String, limit: Int = 15) async throws -> [GitHubWorkflowRun] {
        guard let url = githubAPIURL(
            pathSegments: ["repos", owner, repo, "actions", "runs"],
            queryItems: [URLQueryItem(name: "per_page", value: "\(max(1, min(limit, 30)))")]
        ) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid repository URL"])
        }
        let req = makeGitHubAPIRequest(url: url, token: activeToken)
        let (data, resp) = try await performBoundedRequest(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = json["workflow_runs"] as? [[String: Any]] else {
            let apiMsg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String
            throw NSError(domain: "GitHubAccountService", code: status, userInfo: [
                NSLocalizedDescriptionKey: apiMsg ?? L10n.tr("Không tải được GitHub Actions (HTTP \(status)).", "Could not load GitHub Actions (HTTP {0}).", values: ["\(status)"])
            ])
        }
        return arr.compactMap { item in
            guard let id = item["id"] as? Int else { return nil }
            let name = (item["name"] as? String) ?? "Workflow"
            let title = (item["display_title"] as? String) ?? name
            let branch = (item["head_branch"] as? String) ?? ""
            let sha = String(((item["head_sha"] as? String) ?? "").prefix(7))
            let runStatus = (item["status"] as? String) ?? "unknown"
            let conclusion = (item["conclusion"] as? String) ?? ""
            let event = (item["event"] as? String) ?? ""
            let runNumber = (item["run_number"] as? Int) ?? 0
            let htmlURL = (item["html_url"] as? String) ?? "https://github.com/\(owner)/\(repo)/actions/runs/\(id)"
            let updatedStr = (item["updated_at"] as? String) ?? (item["created_at"] as? String)
            let updatedAt = updatedStr.flatMap { isoFormatter.date(from: $0) } ?? Date()
            return GitHubWorkflowRun(
                id: id,
                name: name,
                displayTitle: title,
                headBranch: branch,
                headSHA: sha,
                status: runStatus,
                conclusion: conclusion,
                event: event,
                runNumber: runNumber,
                htmlURL: htmlURL,
                updatedAt: updatedAt
            )
        }
    }

    public func rerunFailedJobs(owner: String, repo: String, runID: Int) async throws {
        let token = activeToken
        guard !token.isEmpty else {
            throw NSError(domain: "GitHubAccountService", code: 401, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("Cần đăng nhập GitHub (quyền workflow) để chạy lại Actions.", "Sign in to GitHub (with workflow scope) to re-run jobs.")
            ])
        }
        guard let url = githubAPIURL(pathSegments: ["repos", owner, repo, "actions", "runs", "\(runID)", "rerun-failed-jobs"]) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid run URL"])
        }
        let req = makeGitHubAPIRequest(url: url, method: "POST", token: token)
        let (data, resp) = try await performBoundedRequest(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let apiMsg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String
            throw NSError(domain: "GitHubAccountService", code: status, userInfo: [
                NSLocalizedDescriptionKey: apiMsg ?? L10n.tr("Chạy lại thất bại (HTTP \(status)).", "Re-run failed (HTTP {0}).", values: ["\(status)"])
            ])
        }
    }

    public func fetchReleases(owner: String, repo: String, limit: Int = 8) async throws -> [GitHubReleaseItem] {
        guard let url = githubAPIURL(
            pathSegments: ["repos", owner, repo, "releases"],
            queryItems: [URLQueryItem(name: "per_page", value: "\(max(1, min(limit, 20)))")]
        ) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid releases URL"])
        }
        let req = makeGitHubAPIRequest(url: url, token: activeToken)
        let (data, resp) = try await performBoundedRequest(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return arr.compactMap { item in
            guard let id = item["id"] as? Int,
                  let tag = item["tag_name"] as? String else { return nil }
            let name = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tag
            let htmlURL = (item["html_url"] as? String) ?? "https://github.com/\(owner)/\(repo)/releases/tag/\(tag)"
            let pubStr = (item["published_at"] as? String) ?? (item["created_at"] as? String)
            let publishedAt = pubStr.flatMap { isoFormatter.date(from: $0) } ?? Date()
            let prerelease = (item["prerelease"] as? Bool) ?? false
            let rawAssets = (item["assets"] as? [[String: Any]]) ?? []
            let assets: [GitHubReleaseAsset] = rawAssets.compactMap { asset in
                guard let aid = asset["id"] as? Int,
                      let aname = asset["name"] as? String,
                      let dl = asset["browser_download_url"] as? String else { return nil }
                return GitHubReleaseAsset(
                    id: aid,
                    name: aname,
                    sizeBytes: (asset["size"] as? Int) ?? 0,
                    downloadURL: dl,
                    downloadCount: (asset["download_count"] as? Int) ?? 0
                )
            }
            return GitHubReleaseItem(
                id: id,
                tagName: tag,
                name: name,
                htmlURL: htmlURL,
                publishedAt: publishedAt,
                isPrerelease: prerelease,
                assets: assets
            )
        }
    }

    // MARK: - Pull Requests & Issues Pro (Mobile Review, Approve, Merge, Issues)

    public func fetchPullRequests(owner: String, repo: String, state: String = "open", limit: Int = 20) async throws -> [GitHubPullRequestItem] {
        guard let url = githubAPIURL(
            pathSegments: ["repos", owner, repo, "pulls"],
            queryItems: [
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "per_page", value: "\(max(1, min(limit, 30)))")
            ]
        ) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid PR URL"])
        }
        let req = makeGitHubAPIRequest(url: url, token: activeToken)
        let (data, resp) = try await performBoundedRequest(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let apiMsg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String
            throw NSError(domain: "GitHubAccountService", code: status, userInfo: [
                NSLocalizedDescriptionKey: apiMsg ?? L10n.tr("Không tải được Pull Requests (HTTP \(status)).", "Could not load Pull Requests (HTTP {0}).", values: ["\(status)"])
            ])
        }
        return GitHubPRCore.parsePullRequests(from: data, owner: owner, repo: repo)
    }

    public func fetchPullRequestFiles(owner: String, repo: String, number: Int) async throws -> [GitHubPRFileChange] {
        guard let url = githubAPIURL(
            pathSegments: ["repos", owner, repo, "pulls", "\(number)", "files"],
            queryItems: [URLQueryItem(name: "per_page", value: "50")]
        ) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid PR files URL"])
        }
        let req = makeGitHubAPIRequest(url: url, token: activeToken)
        let (data, resp) = try await performBoundedRequest(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw NSError(domain: "GitHubAccountService", code: status, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("Không tải được file diff PR (HTTP \(status)).", "Could not load PR diff files (HTTP {0}).", values: ["\(status)"])
            ])
        }
        return GitHubPRCore.parsePRFiles(from: data)
    }

    public func submitPullRequestReview(
        owner: String,
        repo: String,
        number: Int,
        event: GitHubReviewEvent,
        body: String
    ) async throws {
        let token = activeToken
        guard !token.isEmpty else {
            throw NSError(domain: "GitHubAccountService", code: 401, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("Cần đăng nhập GitHub để duyệt PR.", "Sign in to GitHub to review PRs.")
            ])
        }
        guard let url = githubAPIURL(pathSegments: ["repos", owner, repo, "pulls", "\(number)", "reviews"]) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid review URL"])
        }
        var req = makeGitHubAPIRequest(url: url, method: "POST", token: token)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["event": event.rawValue]
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            payload["body"] = trimmed
        } else if event != .approve {
            payload["body"] = "Reviewed from 3012 Mobile IDE"
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await performBoundedRequest(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let apiMsg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String
            throw NSError(domain: "GitHubAccountService", code: status, userInfo: [
                NSLocalizedDescriptionKey: apiMsg ?? L10n.tr("Gửi review PR thất bại (HTTP \(status)).", "PR review failed (HTTP {0}).", values: ["\(status)"])
            ])
        }
    }

    public func mergePullRequest(
        owner: String,
        repo: String,
        number: Int,
        method: GitHubMergeMethod,
        commitTitle: String? = nil
    ) async throws -> String {
        let token = activeToken
        guard !token.isEmpty else {
            throw NSError(domain: "GitHubAccountService", code: 401, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("Cần đăng nhập GitHub để Merge PR.", "Sign in to GitHub to merge PRs.")
            ])
        }
        guard let url = githubAPIURL(pathSegments: ["repos", owner, repo, "pulls", "\(number)", "merge"]) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid merge URL"])
        }
        var req = makeGitHubAPIRequest(url: url, method: "PUT", token: token)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["merge_method": method.rawValue]
        if let title = commitTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            payload["commit_title"] = title
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await performBoundedRequest(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200...299).contains(status) else {
            let apiMsg = json?["message"] as? String
            throw NSError(domain: "GitHubAccountService", code: status, userInfo: [
                NSLocalizedDescriptionKey: apiMsg ?? L10n.tr("Merge PR thất bại (HTTP \(status)).", "PR merge failed (HTTP {0}).", values: ["\(status)"])
            ])
        }
        return (json?["message"] as? String) ?? "Pull Request #\(number) merged!"
    }

    public func fetchIssues(owner: String, repo: String, state: String = "open", limit: Int = 20) async throws -> [GitHubIssueItem] {
        guard let url = githubAPIURL(
            pathSegments: ["repos", owner, repo, "issues"],
            queryItems: [
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "per_page", value: "\(max(1, min(limit, 30)))")
            ]
        ) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid issues URL"])
        }
        let req = makeGitHubAPIRequest(url: url, token: activeToken)
        let (data, resp) = try await performBoundedRequest(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let apiMsg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String
            throw NSError(domain: "GitHubAccountService", code: status, userInfo: [
                NSLocalizedDescriptionKey: apiMsg ?? L10n.tr("Không tải được Issues (HTTP \(status)).", "Could not load Issues (HTTP {0}).", values: ["\(status)"])
            ])
        }
        return GitHubPRCore.parseIssues(from: data, owner: owner, repo: repo)
    }

    public func createIssue(owner: String, repo: String, title: String, body: String) async throws -> GitHubIssueItem {
        let token = activeToken
        guard !token.isEmpty else {
            throw NSError(domain: "GitHubAccountService", code: 401, userInfo: [
                NSLocalizedDescriptionKey: L10n.tr("Cần đăng nhập GitHub để tạo Issue.", "Sign in to GitHub to create issues.")
            ])
        }
        guard let url = githubAPIURL(pathSegments: ["repos", owner, repo, "issues"]) else {
            throw NSError(domain: "GitHubAccountService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid issue URL"])
        }
        var req = makeGitHubAPIRequest(url: url, method: "POST", token: token)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = ["title": title, "body": body]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await performBoundedRequest(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status),
              let parsed = GitHubPRCore.parseIssues(from: Data("[\(String(data: data, encoding: .utf8) ?? "{}")]".utf8), owner: owner, repo: repo).first else {
            let apiMsg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String
            throw NSError(domain: "GitHubAccountService", code: status, userInfo: [
                NSLocalizedDescriptionKey: apiMsg ?? L10n.tr("Tạo Issue thất bại (HTTP \(status)).", "Could not create Issue (HTTP {0}).", values: ["\(status)"])
            ])
        }
        return parsed
    }

    private func parseRepoJSON(_ dict: [String: Any], activeLoginOverride: String? = nil, forcedStarred: Bool = false) -> GitHubRepoItem? {
        guard let id = dict["id"] as? Int,
              let name = dict["name"] as? String,
              let fullName = dict["full_name"] as? String else {
            return nil
        }
        let ownerDict = dict["owner"] as? [String: Any]
        let ownerLogin = (ownerDict?["login"] as? String) ?? (fullName.split(separator: "/").first.map(String.init) ?? "")
        let ownerType = (ownerDict?["type"] as? String) ?? ""
        let activeLogin = (activeLoginOverride ?? activeAccount?.login ?? "").lowercased()
        let isOrg = (ownerType == "Organization") || (!activeLogin.isEmpty && ownerLogin.lowercased() != activeLogin)
        let updatedStr = dict["updated_at"] as? String ?? dict["pushed_at"] as? String
        let updatedAt = updatedStr.flatMap { isoFormatter.date(from: $0) } ?? Date()

        return GitHubRepoItem(
            id: id,
            name: name,
            fullName: fullName,
            ownerLogin: ownerLogin,
            isPrivate: (dict["private"] as? Bool) ?? false,
            isFork: (dict["fork"] as? Bool) ?? false,
            description: (dict["description"] as? String) ?? "",
            language: (dict["language"] as? String) ?? "",
            stargazersCount: (dict["stargazers_count"] as? Int) ?? 0,
            updatedAt: updatedAt,
            defaultBranch: ((dict["default_branch"] as? String)?.isEmpty == false ? (dict["default_branch"] as? String) : nil) ?? "main",
            cloneURL: (dict["clone_url"] as? String) ?? "https://github.com/\(fullName).git",
            htmlURL: (dict["html_url"] as? String) ?? "https://github.com/\(fullName)",
            isOrganizationRepo: isOrg,
            isStarred: forcedStarred
        )
    }
}
