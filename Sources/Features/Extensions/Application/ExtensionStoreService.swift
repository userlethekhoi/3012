import Combine
import Darwin
import Foundation
import ZIPFoundation

public struct OpenVSXExtensionItem: Identifiable, Equatable, Sendable {
    public var id: String { "\(namespace).\(name)" }
    public let namespace: String
    public let name: String
    public let displayName: String
    public let version: String
    public let description: String
    public let iconURL: String?
    public let downloadVSIXURL: String?
}

public struct CodeSnippetItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String { "\(language):\(prefix):\(title)" }
    public let title: String
    public let prefix: String
    public let body: String
    public let language: String
}

private enum ExtensionStoreNetworkError: LocalizedError, Sendable {
    case unsafeURL(String)
    case dnsBlocked(String)
    case unsafeRedirectOrRemoteIP
    case responseTooLarge(Int)
    case httpError(Int)
    case ioFailure

    var errorDescription: String? {
        switch self {
        case .unsafeURL(let raw):
            return "Blocked non-HTTPS or private/internal URL: \(raw)"
        case .dnsBlocked(let host):
            return "Host '\(host)' resolved to a non-public IP address."
        case .unsafeRedirectOrRemoteIP:
            return "Blocked unsafe redirect or non-public remote IP connection."
        case .responseTooLarge(let limit):
            return "Download exceeds \(limit / (1024 * 1024)) MiB limit."
        case .httpError(let code):
            return "HTTP \(code)"
        case .ioFailure:
            return "Failed to write temporary VSIX download."
        }
    }
}

private final class ExtensionStoreRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    private let stateLock = NSLock()
    private var _didBlockUnsafeRedirect = false
    private var _didConnectToNonPublicIP = false
    private var _blockedRemoteIP: String?
    private var _didFinishMetrics = false
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    var hasSecurityViolation: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didBlockUnsafeRedirect || _didConnectToNonPublicIP
    }

    var blockedRemoteIP: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _blockedRemoteIP
    }

    private func markBlockedRedirect() {
        stateLock.lock()
        _didBlockUnsafeRedirect = true
        stateLock.unlock()
    }

    private func markUnsafeRemoteIP(_ reason: String) {
        stateLock.lock()
        _didConnectToNonPublicIP = true
        if _blockedRemoteIP == nil {
            _blockedRemoteIP = reason
        }
        stateLock.unlock()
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

    private func markMetricsFinished() {
        stateLock.lock()
        _didFinishMetrics = true
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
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

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url,
              OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(targetURL.absoluteString),
              let targetHost = targetURL.host,
              ExtensionStoreService.resolveAndValidatePublicHost(targetHost) else {
            markBlockedRedirect()
            completionHandler(nil)
            return
        }
        var sanitized = request
        let strippedLower: Set<String> = ["authorization", "proxy-authorization", "cookie"]
        if let headers = sanitized.allHTTPHeaderFields {
            for key in headers.keys where strippedLower.contains(key.lowercased()) {
                sanitized.setValue(nil, forHTTPHeaderField: key)
            }
        }
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        defer { markMetricsFinished() }
        var verifiedPeerCount = 0
        for tx in metrics.transactionMetrics {
            if tx.resourceFetchType == .localCache {
                markUnsafeRemoteIP("local-cache")
                task.cancel()
                return
            }
            let remoteIP = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if remoteIP.isEmpty {
                let isSyntheticUnconnected = (tx.resourceFetchType == .unknown)
                    && tx.connectStartDate == nil
                    && tx.domainLookupStartDate == nil
                    && tx.response == nil
                if isSyntheticUnconnected {
                    continue
                }
                markUnsafeRemoteIP("unverified-peer")
                task.cancel()
                return
            }
            if !ExtensionStoreService.isPublicRemoteIPAddress(remoteIP) {
                markUnsafeRemoteIP(remoteIP)
                task.cancel()
                return
            }
            verifiedPeerCount += 1
        }
        if verifiedPeerCount == 0 {
            markUnsafeRemoteIP("unverified-peer")
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        drainMetricsWaiters()
    }
}

private struct ExtractedVSIXPayload: Sendable {
    struct ThemeEntry: Sendable {
        let label: String
        let cleanedJSONData: Data
    }

    let missingPackageJSON: Bool
    let themes: [ThemeEntry]
    let snippets: [CodeSnippetItem]
}

@MainActor
public final class ExtensionStoreService: ObservableObject {
    @Published public var searchResults: [OpenVSXExtensionItem] = []
    @Published public var installedExtensionIDs: Set<String> = []
    @Published public var snippets: [CodeSnippetItem] = ExtensionStoreService.builtInSnippets
    @Published public private(set) var isSearching: Bool = false
    @Published public private(set) var installingID: String?
    @Published public private(set) var searchFailed = false
    @Published public var storeMessage: String = ""

    private var searchGeneration: UInt64 = 0

    nonisolated private static let maxSearchResponseBytes = 5 * 1024 * 1024
    nonisolated private static let maxVSIXDownloadBytes = 25 * 1024 * 1024
    nonisolated private static let maxVSIXEntryCount = 2_000
    nonisolated private static let maxVSIXTotalUncompressedBytes: Int64 = 50 * 1024 * 1024
    nonisolated private static let maxVSIXSingleFileBytes: Int64 = 2 * 1024 * 1024
    nonisolated private static let maxJSONReadBytes = 2 * 1024 * 1024
    nonisolated private static let maxSnippetsPerExtension = 200
    nonisolated private static let maxPersistedCustomSnippets = 500

    public init() {
        if let savedIDs = UserDefaults.standard.array(forKey: "3012.installedExts") as? [String] {
            self.installedExtensionIDs = Set(savedIDs)
        }
        if let data = UserDefaults.standard.data(forKey: "3012.customSnippets"),
           let decoded = try? JSONDecoder().decode([CodeSnippetItem].self, from: data) {
            let capped = Array(decoded.suffix(Self.maxPersistedCustomSnippets))
            self.snippets = Self.builtInSnippets + capped
        }
    }

    fileprivate nonisolated static func isPublicRemoteIPAddress(_ rawIP: String) -> Bool {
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

    fileprivate nonisolated static func resolveAndValidatePublicHost(_ host: String) -> Bool {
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

    nonisolated private static func makeEphemeralSession(
        delegate: ExtensionStoreRedirectDelegate,
        requestTimeout: TimeInterval,
        resourceTimeout: TimeInterval
    ) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.timeoutIntervalForResource = resourceTimeout
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
    }

    nonisolated private static func validatePublicHTTPSAndDNS(_ url: URL) async throws {
        let absolute = url.absoluteString
        guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(absolute),
              let host = url.host,
              !host.isEmpty else {
            throw ExtensionStoreNetworkError.unsafeURL(absolute)
        }
        let dnsOK = await Task.detached(priority: .userInitiated) {
            ExtensionStoreService.resolveAndValidatePublicHost(host)
        }.value
        guard dnsOK else {
            throw ExtensionStoreNetworkError.dnsBlocked(host)
        }
    }

    nonisolated private static func fetchBoundedData(from url: URL, maxBytes: Int) async throws -> (Data, HTTPURLResponse?) {
        try await validatePublicHTTPSAndDNS(url)
        let delegate = ExtensionStoreRedirectDelegate()
        let session = makeEphemeralSession(delegate: delegate, requestTimeout: 20, resourceTimeout: 45)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("3012-Mobile-IDE/9.0", forHTTPHeaderField: "User-Agent")

        let (asyncBytes, response) = try await session.bytes(for: req, delegate: delegate)
        if delegate.hasSecurityViolation {
            throw ExtensionStoreNetworkError.unsafeRedirectOrRemoteIP
        }
        if let finalURL = response.url?.absoluteString,
           !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(finalURL) {
            throw ExtensionStoreNetworkError.unsafeRedirectOrRemoteIP
        }
        if response.expectedContentLength > Int64(maxBytes) {
            throw ExtensionStoreNetworkError.responseTooLarge(maxBytes)
        }

        var data = Data()
        if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxBytes) {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in asyncBytes {
            try Task.checkCancellation()
            if data.count >= maxBytes {
                throw ExtensionStoreNetworkError.responseTooLarge(maxBytes)
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        let metricsOK = await delegate.waitForMetricsIfNeeded()
        if !metricsOK || delegate.hasSecurityViolation {
            throw ExtensionStoreNetworkError.unsafeRedirectOrRemoteIP
        }
        return (data, response as? HTTPURLResponse)
    }

    nonisolated private static func downloadVSIXToTempFile(from url: URL, maxBytes: Int) async throws -> URL {
        try await validatePublicHTTPSAndDNS(url)
        let delegate = ExtensionStoreRedirectDelegate()
        let session = makeEphemeralSession(delegate: delegate, requestTimeout: 30, resourceTimeout: 120)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("3012-Mobile-IDE/9.0", forHTTPHeaderField: "User-Agent")

        let (asyncBytes, response) = try await session.bytes(for: req, delegate: delegate)
        if delegate.hasSecurityViolation {
            throw ExtensionStoreNetworkError.unsafeRedirectOrRemoteIP
        }
        if let finalURL = response.url?.absoluteString,
           !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(finalURL) {
            throw ExtensionStoreNetworkError.unsafeRedirectOrRemoteIP
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ExtensionStoreNetworkError.httpError(http.statusCode)
        }
        if response.expectedContentLength > Int64(maxBytes) {
            throw ExtensionStoreNetworkError.responseTooLarge(maxBytes)
        }

        let fm = FileManager.default
        let tempFile = fm.temporaryDirectory.appendingPathComponent("vsix_dl_\(UUID().uuidString).vsix")
        let fd = Darwin.open(tempFile.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw ExtensionStoreNetworkError.ioFailure
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var totalBytes = 0
        var chunkBuffer = Data()
        chunkBuffer.reserveCapacity(64 * 1024)

        do {
            defer { try? handle.close() }
            for try await byte in asyncBytes {
                try Task.checkCancellation()
                totalBytes += 1
                if totalBytes > maxBytes {
                    throw ExtensionStoreNetworkError.responseTooLarge(maxBytes)
                }
                chunkBuffer.append(byte)
                if chunkBuffer.count >= 64 * 1024 {
                    try handle.write(contentsOf: chunkBuffer)
                    chunkBuffer.removeAll(keepingCapacity: true)
                }
            }
            if !chunkBuffer.isEmpty {
                try handle.write(contentsOf: chunkBuffer)
                chunkBuffer.removeAll(keepingCapacity: false)
            }
        } catch {
            try? fm.removeItem(at: tempFile)
            throw error
        }

        do {
            try Task.checkCancellation()
        } catch {
            try? fm.removeItem(at: tempFile)
            throw error
        }
        let metricsOK = await delegate.waitForMetricsIfNeeded()
        if !metricsOK || delegate.hasSecurityViolation {
            try? fm.removeItem(at: tempFile)
            throw ExtensionStoreNetworkError.unsafeRedirectOrRemoteIP
        }
        return tempFile
    }

    nonisolated private static func fileTypeViaLstat(_ path: String) -> UInt32? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return UInt32(st.st_mode) & UInt32(S_IFMT)
    }

    nonisolated private static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in parts {
            current.appendPathComponent(String(part))
            if fileTypeViaLstat(current.path) == UInt32(S_IFLNK) {
                return true
            }
        }
        return false
    }

    nonisolated private static func readBoundedRegularFile(at url: URL, maxBytes: Int) -> Data? {
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes),
              let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        guard let data = try? (handle.read(upToCount: maxBytes + 1) ?? Data()),
              data.count <= maxBytes else {
            return nil
        }
        return data
    }

    nonisolated private static func extractAndParseVSIX(
        archiveURL: URL,
        fallbackDisplayName: String
    ) throws -> ExtractedVSIXPayload {
        let fm = FileManager.default
        let unzipDir = fm.temporaryDirectory.appendingPathComponent("vsix_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: unzipDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: unzipDir) }

        try SafeZipExtractor.extract(
            from: archiveURL,
            to: unzipDir,
            maxEntries: maxVSIXEntryCount,
            maxTotalUncompressedBytes: maxVSIXTotalUncompressedBytes,
            maxSingleFileBytes: maxVSIXSingleFileBytes
        )

        let unzipCanon = WorkspaceManager.canonicalPath(unzipDir)
        let unzipPrefix = unzipCanon == "/" ? "/" : unzipCanon + "/"

        let extRoot = unzipDir.appendingPathComponent("extension", isDirectory: true)
        guard fileTypeViaLstat(extRoot.path) == UInt32(S_IFDIR) else {
            return ExtractedVSIXPayload(missingPackageJSON: true, themes: [], snippets: [])
        }
        let extRootCanon = WorkspaceManager.canonicalPath(extRoot)
        guard extRootCanon.hasPrefix(unzipPrefix) else {
            return ExtractedVSIXPayload(missingPackageJSON: true, themes: [], snippets: [])
        }
        let extRootPrefix = extRootCanon == "/" ? "/" : extRootCanon + "/"

        let pkgJSONURL = extRoot.appendingPathComponent("package.json")
        guard fileTypeViaLstat(pkgJSONURL.path) == UInt32(S_IFREG),
              WorkspaceManager.canonicalPath(pkgJSONURL).hasPrefix(extRootPrefix),
              let pkgData = readBoundedRegularFile(at: pkgJSONURL, maxBytes: maxJSONReadBytes),
              let pkg = try? JSONSerialization.jsonObject(with: pkgData) as? [String: Any] else {
            return ExtractedVSIXPayload(missingPackageJSON: true, themes: [], snippets: [])
        }

        let contributes = (pkg["contributes"] as? [String: Any]) ?? [:]
        var parsedThemes: [ExtractedVSIXPayload.ThemeEntry] = []
        var parsedSnippets: [CodeSnippetItem] = []

        // 1. Extract & clean VS Code Color Themes (bounded <= 2 MiB, non-symlink regular file inside extRoot)
        if let themesArr = contributes["themes"] as? [[String: Any]] {
            for th in themesArr {
                try Task.checkCancellation()
                guard let relPath = th["path"] as? String else { continue }
                let label = (th["label"] as? String) ?? fallbackDisplayName
                let cleanRel = relPath.hasPrefix("./") ? String(relPath.dropFirst(2)) : relPath
                guard !relPath.hasPrefix("/"),
                      AgentFilePatchEngine.isSafeRelativePath(cleanRel),
                      !hasSymlinkInRelativeChain(cleanRel, under: extRoot) else {
                    continue
                }
                let themeURL = extRoot.appendingPathComponent(cleanRel)
                guard fileTypeViaLstat(themeURL.path) == UInt32(S_IFREG),
                      WorkspaceManager.canonicalPath(themeURL).hasPrefix(extRootPrefix),
                      let rawThemeData = readBoundedRegularFile(at: themeURL, maxBytes: maxJSONReadBytes),
                      let cleanedData = stripJSONComments(from: rawThemeData) else {
                    continue
                }
                parsedThemes.append(ExtractedVSIXPayload.ThemeEntry(label: label, cleanedJSONData: cleanedData))
            }
        }

        // 2. Extract & parse VS Code Snippets (capped at 200 per extension, bounded <= 2 MiB, non-symlink regular file)
        if let snippetsArr = contributes["snippets"] as? [[String: Any]] {
            for sn in snippetsArr {
                try Task.checkCancellation()
                if parsedSnippets.count >= maxSnippetsPerExtension { break }
                guard let relPath = sn["path"] as? String else { continue }
                let lang = (sn["language"] as? String) ?? "all"
                let cleanRel = relPath.hasPrefix("./") ? String(relPath.dropFirst(2)) : relPath
                guard !relPath.hasPrefix("/"),
                      AgentFilePatchEngine.isSafeRelativePath(cleanRel),
                      !hasSymlinkInRelativeChain(cleanRel, under: extRoot) else {
                    continue
                }
                let snipURL = extRoot.appendingPathComponent(cleanRel)
                guard fileTypeViaLstat(snipURL.path) == UInt32(S_IFREG),
                      WorkspaceManager.canonicalPath(snipURL).hasPrefix(extRootPrefix),
                      let rawData = readBoundedRegularFile(at: snipURL, maxBytes: maxJSONReadBytes),
                      let cleaned = stripJSONComments(from: rawData),
                      let dict = try? JSONSerialization.jsonObject(with: cleaned) as? [String: Any] else {
                    continue
                }
                for (title, val) in dict {
                    if parsedSnippets.count >= maxSnippetsPerExtension { break }
                    guard let obj = val as? [String: Any] else { continue }
                    let prefix: String
                    if let p = obj["prefix"] as? String { prefix = p }
                    else if let pArr = obj["prefix"] as? [String], let first = pArr.first { prefix = first }
                    else { continue }

                    let bodyStr: String
                    if let b = obj["body"] as? String { bodyStr = b }
                    else if let bArr = obj["body"] as? [String] { bodyStr = bArr.joined(separator: "\n") }
                    else { continue }

                    let cleanedBody = bodyStr
                        .replacingOccurrences(of: #"\$\{\d+:([^}]+)\}"#, with: "$1", options: .regularExpression)
                        .replacingOccurrences(of: #"\$[1-9]\d*"#, with: "", options: .regularExpression)
                        .replacingOccurrences(of: "$0", with: "")
                    parsedSnippets.append(CodeSnippetItem(title: title, prefix: prefix, body: cleanedBody, language: lang))
                }
            }
        }

        return ExtractedVSIXPayload(
            missingPackageJSON: false,
            themes: parsedThemes,
            snippets: parsedSnippets
        )
    }

    public func searchOpenVSX(query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveQuery = q.isEmpty ? "theme" : q
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "open-vsx.org"
        comps.path = "/api/-/search"
        comps.queryItems = [
            URLQueryItem(name: "query", value: effectiveQuery),
            URLQueryItem(name: "size", value: "24")
        ]
        guard let url = comps.url else { return }

        searchGeneration &+= 1
        let gen = searchGeneration

        searchFailed = false
        isSearching = true
        defer {
            if self.searchGeneration == gen {
                self.isSearching = false
            }
        }

        do {
            let (data, _) = try await Self.fetchBoundedData(from: url, maxBytes: Self.maxSearchResponseBytes)
            guard self.searchGeneration == gen else { return }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let exts = root["extensions"] as? [[String: Any]] else { throw URLError(.cannotParseResponse) }

            var items: [OpenVSXExtensionItem] = []
            for entry in exts {
                guard let ns = entry["namespace"] as? String,
                      let name = entry["name"] as? String else { continue }
                let disp = (entry["displayName"] as? String) ?? name
                let ver = (entry["version"] as? String) ?? "latest"
                let desc = (entry["description"] as? String) ?? ""
                let files = entry["files"] as? [String: Any]
                let dl = files?["download"] as? String
                let icon = files?["icon"] as? String
                items.append(OpenVSXExtensionItem(
                    namespace: ns,
                    name: name,
                    displayName: disp,
                    version: ver,
                    description: desc,
                    iconURL: icon,
                    downloadVSIXURL: dl
                ))
            }
            guard self.searchGeneration == gen else { return }
            self.searchResults = items
        } catch {
            guard self.searchGeneration == gen else { return }
            self.searchFailed = true
        }
    }

    public func installVSIXExtension(_ item: OpenVSXExtensionItem, into preferences: EditorPreferences) async {
        guard installingID == nil else { return }
        guard !BiometricVaultService.shared.isLocked else {
            storeMessage = L10n.tr(
                "Đã hủy cài đặt vì ứng dụng đang bị khóa.",
                "Installation cancelled because the app is locked."
            )
            return
        }
        guard let dlString = item.downloadVSIXURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let dlURL = URL(string: dlString),
              OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(dlURL.absoluteString) else {
            storeMessage = item.displayName + " · " + L10n.tr("Liên kết .vsix không hợp lệ", "Invalid .vsix link", zh: ".vsix 链接无效", ja: "無効な .vsix リンク", ko: "잘못된 .vsix 링크", ru: "Недопустимая ссылка .vsix", es: "Enlace .vsix no válido")
            return
        }
        installingID = item.id
        storeMessage = L10n.tr("Đang cài", "Installing", zh: "安装中", ja: "インストール中", ko: "설치 중", ru: "Установка", es: "Instalando") + " · " + item.displayName
        defer {
            if installingID == item.id {
                installingID = nil
            }
        }

        do {
            let tempFile = try await Self.downloadVSIXToTempFile(from: dlURL, maxBytes: Self.maxVSIXDownloadBytes)
            defer { try? FileManager.default.removeItem(at: tempFile) }

            guard !BiometricVaultService.shared.isLocked else {
                storeMessage = L10n.tr(
                    "Đã hủy cài đặt vì ứng dụng đang bị khóa.",
                    "Installation cancelled because the app is locked."
                )
                return
            }

            let fallbackName = item.displayName
            let payload = try await Task.detached(priority: .userInitiated) {
                try ExtensionStoreService.extractAndParseVSIX(
                    archiveURL: tempFile,
                    fallbackDisplayName: fallbackName
                )
            }.value

            guard !BiometricVaultService.shared.isLocked else {
                storeMessage = L10n.tr(
                    "Đã hủy cài đặt vì ứng dụng đang bị khóa.",
                    "Installation cancelled because the app is locked."
                )
                return
            }

            guard !payload.missingPackageJSON else {
                storeMessage = L10n.tr("Thiếu extension/package.json", "Missing extension/package.json", zh: "缺少 extension/package.json", ja: "extension/package.json がありません", ko: "extension/package.json 누락", ru: "Нет extension/package.json", es: "Falta extension/package.json")
                return
            }

            var importedThemesCount = 0
            for themeEntry in payload.themes {
                if var parsedPalette = VSCodeThemeImporter.parse(
                    jsonData: themeEntry.cleanedJSONData,
                    fallbackName: themeEntry.label
                ) {
                    parsedPalette.name = themeEntry.label
                    preferences.customThemes.removeAll { $0.name == themeEntry.label }
                    preferences.customThemes.append(parsedPalette)
                    preferences.selectedThemeID = parsedPalette.id
                    importedThemesCount += 1
                }
            }

            let importedSnippetsCount = payload.snippets.count
            if !payload.snippets.isEmpty {
                let builtInIDs = Set(Self.builtInSnippets.map(\.id))
                let customExisting = snippets.filter { !builtInIDs.contains($0.id) }
                var dedupByID: [String: CodeSnippetItem] = [:]
                var orderedIDs: [String] = []
                for snip in (customExisting + payload.snippets) {
                    if dedupByID[snip.id] == nil {
                        orderedIDs.append(snip.id)
                    }
                    dedupByID[snip.id] = snip
                }
                let mergedCustom = orderedIDs.compactMap { dedupByID[$0] }
                let filteredCustom = mergedCustom.filter { !builtInIDs.contains($0.id) }
                let cappedCustom = Array(filteredCustom.suffix(Self.maxPersistedCustomSnippets))
                snippets = Self.builtInSnippets + cappedCustom
                if let encoded = try? JSONEncoder().encode(cappedCustom) {
                    UserDefaults.standard.set(encoded, forKey: "3012.customSnippets")
                }
            }

            installedExtensionIDs.insert(item.id)
            UserDefaults.standard.set(Array(installedExtensionIDs), forKey: "3012.installedExts")

            if importedThemesCount > 0 || importedSnippetsCount > 0 {
                storeMessage = L10n.tr("Đã cài", "Installed") + " · \(item.displayName) · +\(importedThemesCount) Theme · +\(importedSnippetsCount) Snippets"
            } else {
                storeMessage = L10n.tr("Đã cài", "Installed") + " · " + item.displayName + " · " + L10n.tr("Không có theme hay snippet tĩnh. LSP chạy qua SSH.", "No static themes or snippets. LSP runs over SSH.", zh: "无静态主题或代码片段。LSP 通过 SSH 运行。", ja: "静的テーマとスニペットなし。LSP は SSH で実行。", ko: "정적 테마와 스니펫 없음. LSP는 SSH에서 실행됩니다.", ru: "Нет статических тем или сниппетов. LSP работает через SSH.", es: "Sin temas ni fragmentos estáticos. LSP funciona por SSH.")
            }
        } catch let netErr as ExtensionStoreNetworkError {
            if case .httpError(let code) = netErr {
                storeMessage = "\(item.displayName).vsix · HTTP \(code)"
            } else {
                storeMessage = ".vsix · \(netErr.localizedDescription)"
            }
        } catch {
            storeMessage = ".vsix · \(error.localizedDescription)"
        }
    }

    // Strip // and /* */ comments from JSONC files common in VS Code themes/snippets
    nonisolated public static func stripJSONComments(from data: Data) -> Data? {
        if (try? JSONSerialization.jsonObject(with: data)) != nil {
            return data
        }
        guard let text = String(data: data, encoding: .utf8) else { return data }
        var uncommented: [Character] = []
        uncommented.reserveCapacity(text.count)
        var inString = false
        var escaped = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inString {
                uncommented.append(c)
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
                i += 1
            } else {
                if c == "\"" {
                    inString = true
                    uncommented.append(c)
                    i += 1
                } else if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                    while i < chars.count && chars[i] != "\n" { i += 1 }
                } else if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                    i += 2
                    while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                    i += 2
                } else {
                    uncommented.append(c)
                    i += 1
                }
            }
        }

        // Remove trailing commas before } or ] ONLY outside string literals
        var cleaned = ""
        cleaned.reserveCapacity(uncommented.count)
        inString = false
        escaped = false
        var j = 0
        while j < uncommented.count {
            let c = uncommented[j]
            if inString {
                cleaned.append(c)
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
                cleaned.append(c)
            } else if c == "," {
                var k = j + 1
                while k < uncommented.count && (uncommented[k] == " " || uncommented[k] == "\t" || uncommented[k] == "\n" || uncommented[k] == "\r") {
                    k += 1
                }
                if k < uncommented.count && (uncommented[k] == "}" || uncommented[k] == "]") {
                    // Omit trailing comma outside string
                } else {
                    cleaned.append(c)
                }
            } else {
                cleaned.append(c)
            }
            j += 1
        }
        return Data(cleaned.utf8)
    }

    // MARK: - Built-in Code Formatter & Diagnostics (Offline + Remote VPS LSP/Tools)
    public static func formatCode(_ code: String, language: CodeLanguage, tabWidth: Int, sshService: SSHWorkspaceService?) async -> String {
        await CodeFormatterService.format(code, language: language, tabWidth: tabWidth, sshService: sshService)
    }

    public static func runSyntaxDiagnostics(code: String, language: CodeLanguage, fileName: String, sshService: SSHWorkspaceService?) async -> String {
        if language == .json {
            do {
                _ = try JSONSerialization.jsonObject(with: Data(code.utf8))
                return L10n.tr("[OK] JSON hợp lệ 100% — không có lỗi cú pháp.", "[OK] Valid JSON. No syntax errors.")
            } catch {
                return "[Syntax Error] JSON: \(error.localizedDescription)"
            }
        }

        if let ssh = sshService, ssh.isConnected {
            let b64 = Data(code.utf8).base64EncodedString()
            let uniqueID = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
            let cmd: String
            switch language {
            case .cpp:
                cmd = "echo '\(b64)' | base64 -d | g++ -std=c++20 -fsyntax-only -x c++ - 2>&1; echo \"__3012_EXIT__:$?\""
            case .c:
                cmd = "echo '\(b64)' | base64 -d | gcc -std=c17 -fsyntax-only -x c - 2>&1; echo \"__3012_EXIT__:$?\""
            case .python:
                cmd = "tmp=\"/tmp/3012_diag_\(uniqueID).py\"; echo '\(b64)' | base64 -d > \"$tmp\" && python3 -m py_compile \"$tmp\" 2>&1; ec=$?; rm -f \"$tmp\"; echo \"__3012_EXIT__:$ec\""
            default:
                cmd = ""
            }
            if !cmd.isEmpty {
                let res = await ssh.executeCommandOnVPS(cmd)
                let lines = res.components(separatedBy: .newlines)
                var exitCode = 0
                var outputLines: [String] = []
                for line in lines {
                    if let range = line.range(of: "__3012_EXIT__:") {
                        let codeStr = line[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                        exitCode = Int(codeStr) ?? 0
                    } else {
                        outputLines.append(line)
                    }
                }
                let trimmed = outputLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if exitCode == 0 && trimmed.isEmpty {
                    return L10n.tr("[OK] LSP / Compiler Check trên VPS: 0 lỗi, 0 cảnh báo.", "[OK] Compiler check on VPS: no errors or warnings.")
                }
                return trimmed.isEmpty ? "[Diagnostics] Compiler exit code \(exitCode)." : "[Diagnostics]\n\(trimmed)"
            }
        }

        // Offline string/comment-aware bracket balance check
        var stack: [Character] = []
        let pairs: [Character: Character] = [")": "(", "}": "{", "]": "["]
        let hashCommentLangs: Set<CodeLanguage> = [.python, .ruby, .perl, .r, .julia, .elixir, .yaml, .toml, .shell, .fish, .powershell, .dockerfile, .makefile, .cmake, .hcl, .nix]
        var inBlockComment = false
        for (lineIdx, line) in code.components(separatedBy: "\n").enumerated() {
            let chars = Array(line)
            var idx = 0
            var inQuote: Character? = nil
            while idx < chars.count {
                let ch = chars[idx]
                if inBlockComment {
                    if ch == "*" && idx + 1 < chars.count && chars[idx + 1] == "/" {
                        inBlockComment = false
                        idx += 2
                        continue
                    }
                    idx += 1
                    continue
                }
                if let q = inQuote {
                    if ch == "\\" { idx += 2; continue }
                    if ch == q { inQuote = nil }
                    idx += 1
                    continue
                }
                if hashCommentLangs.contains(language) && ch == "#" { break }
                if (language == .lua || language == .sql || language == .haskell) && ch == "-" && idx + 1 < chars.count && chars[idx + 1] == "-" { break }
                if ch == "/" && idx + 1 < chars.count {
                    if chars[idx + 1] == "/" { break }
                    if chars[idx + 1] == "*" { inBlockComment = true; idx += 2; continue }
                }
                if ch == "\"" || ch == "'" || ch == "`" {
                    if !(language == .cpp && ch == "'" && idx > 0 && idx + 1 < chars.count && chars[idx - 1].isHexDigit && chars[idx + 1].isHexDigit)
                        && !(language == .rust && ch == "'") {
                        inQuote = ch
                        idx += 1
                        continue
                    }
                }
                if ch == "(" || ch == "{" || ch == "[" {
                    stack.append(ch)
                } else if let expected = pairs[ch] {
                    if stack.last == expected {
                        stack.removeLast()
                    } else {
                        return L10n.tr("[Syntax Warning] Lệch dấu ngoặc '\(ch)' tại dòng \(lineIdx + 1).", "Unmatched bracket {0} on line {1}.", values: ["\(ch)", "\(lineIdx + 1)"])
                    }
                }
                idx += 1
            }
        }
        return stack.isEmpty
            ? "[OK] Kiểm tra cú pháp ngoặc: Cân bằng tốt (Kết nối VPS để bật full clangd/pyright diagnostics)."
            : "[Syntax Warning] Còn \(stack.count) dấu ngoặc mở chưa đóng: \(String(stack))"
    }

    public static let builtInSnippets: [CodeSnippetItem] = [
        CodeSnippetItem(
            title: "HTML5 Boilerplate (Emmet !)",
            prefix: "html5",
            body: """
            <!DOCTYPE html>
            <html lang="en">
            <head>
              <meta charset="UTF-8" />
              <meta name="viewport" content="width=device-width, initial-scale=1.0" />
              <title>Document</title>
            </head>
            <body>
              
            </body>
            </html>
            """,
            language: "html"
        ),
        CodeSnippetItem(
            title: "C++ Competitive Programming Fast I/O",
            prefix: "cpmain",
            body: """
            #include <bits/stdc++.h>
            using namespace std;

            int main() {
                ios::sync_with_stdio(false);
                cin.tie(nullptr);
                
                return 0;
            }
            """,
            language: "cpp"
        ),
        CodeSnippetItem(
            title: "Python Main Guard",
            prefix: "pymain",
            body: """
            def main() -> None:
                pass

            if __name__ == "__main__":
                main()
            """,
            language: "python"
        ),
        CodeSnippetItem(
            title: "JavaScript Fetch Async/Await",
            prefix: "fetchjson",
            body: """
            async function fetchData(url) {
              const res = await fetch(url);
              if (!res.ok) throw new Error(`HTTP ${res.status}`);
              return await res.json();
            }
            """,
            language: "javascript"
        )
    ]
}
