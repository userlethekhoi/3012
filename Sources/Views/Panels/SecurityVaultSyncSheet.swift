import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Strict Redirect-Sanitized Delegate for OSV.dev API (#33)

private final class OSVRedirectSanitizerDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    private struct TaskMetricsState {
        var didFinishMetrics: Bool = false
        var didConnectToNonPublicIP: Bool = false
        var blockedPeerIP: String? = nil
        var waiters: [CheckedContinuation<Bool, Never>] = []
    }

    private let stateLock = NSLock()
    private var taskStates: [Int: TaskMetricsState] = [:]

    static func isAllowedOSVURL(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == DependencyAuditCore.osvAllowedHost,
              url.user == nil,
              url.password == nil,
              (url.port == nil || url.port == 443) else {
            return false
        }
        return true
    }

    static func isPublicIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        let b2 = (ip >> 8) & 0xFF
        if b0 == 0 { return false }
        if b0 == 10 { return false }
        if b0 == 100 && (b1 & 0xC0) == 64 { return false }
        if b0 == 127 { return false }
        if b0 == 169 && b1 == 254 { return false }
        if b0 == 172 && (b1 & 0xF0) == 16 { return false }
        if b0 == 192 && b1 == 0 && b2 == 0 { return false }
        if b0 == 192 && b1 == 0 && b2 == 2 { return false }
        if b0 == 192 && b1 == 168 { return false }
        if b0 == 198 && (b1 == 18 || b1 == 19) { return false }
        if b0 == 198 && b1 == 51 && b2 == 100 { return false }
        if b0 == 203 && b1 == 0 && b2 == 113 { return false }
        if b0 >= 224 { return false }
        return true
    }

    static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return false }
        // :: (unspecified)
        if bytes.allSatisfy({ $0 == 0 }) { return false }
        // ::1 (loopback)
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false }
        // ::ffff:0:0/96 (IPv4-mapped IPv6)
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // ::ffff:0:0:0/96 (IPv4-translated SIIT)
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // ::/96 (deprecated IPv4-compatible IPv6)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return false }
        // 64:ff9b::/96 (NAT64 well-known) and 64:ff9b:1::/48 (NAT64 local-use)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 { return false }
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
            }
            return false
        }
        // 2002::/16 (6to4 — embedded IPv4 in bytes 2..5)
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // 2001::/32 (Teredo)
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 { return false }
        // fc00::/7 (ULA)
        if (bytes[0] & 0xFE) == 0xFC { return false }
        // fe80::/10 (link-local)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false }
        // fec0::/10 (deprecated site-local)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return false }
        // ff00::/8 (multicast)
        if bytes[0] == 0xFF { return false }
        // 2001:db8::/32 (documentation)
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false }
        // 100::/64 (discard-only)
        if bytes[0] == 0x01 && bytes[1] == 0x00 && bytes[2..<8].allSatisfy({ $0 == 0 }) { return false }
        return true
    }

    static func isPublicIPAddressString(_ rawAddress: String) -> Bool {
        var cleaned = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("[") && cleaned.hasSuffix("]") {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        if let pct = cleaned.firstIndex(of: "%") {
            cleaned = String(cleaned[..<pct])
        }
        guard !cleaned.isEmpty else { return false }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, cleaned, &addr4) == 1 {
            return isPublicIPv4(addr4)
        }
        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, cleaned, &addr6) == 1 {
            return isPublicIPv6(addr6)
        }
        return false
    }

    static func resolveAndValidatePublicHost(_ rawHost: String, port: Int = 443) -> Bool {
        var cleanHost = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        while cleanHost.hasSuffix(".") {
            cleanHost.removeLast()
        }
        guard !cleanHost.isEmpty else { return false }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, cleanHost, &addr4) == 1 {
            return isPublicIPv4(addr4)
        }
        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, cleanHost, &addr6) == 1 {
            return isPublicIPv6(addr6)
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(cleanHost, String(port), &hints, &resultPtr)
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
                guard isPublicIPv4(sin.sin_addr) else { return false }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                guard isPublicIPv6(sin6.sin6_addr) else { return false }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }

    func didConnectToNonPublicIP(for taskID: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return taskStates[taskID]?.didConnectToNonPublicIP ?? false
    }

    func blockedPeerIP(for taskID: Int) -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return taskStates[taskID]?.blockedPeerIP
    }

    func clearTaskState(for taskID: Int) {
        stateLock.lock()
        let removed = taskStates.removeValue(forKey: taskID)
        stateLock.unlock()
        if let removed {
            for waiter in removed.waiters {
                waiter.resume(returning: removed.didFinishMetrics)
            }
        }
    }

    private func hasFinishedMetrics(for taskID: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return taskStates[taskID]?.didFinishMetrics ?? false
    }

    private func installMetricsWaiter(
        _ continuation: CheckedContinuation<Bool, Never>,
        for taskID: Int
    ) -> WaiterInstallResult {
        stateLock.lock()
        var state = taskStates[taskID] ?? TaskMetricsState()
        if state.didFinishMetrics {
            stateLock.unlock()
            return .alreadyFinished
        }
        if Task.isCancelled {
            stateLock.unlock()
            return .cancelled
        }
        state.waiters.append(continuation)
        taskStates[taskID] = state
        stateLock.unlock()
        return .installed
    }

    private func drainMetricsWaiters(for taskID: Int) {
        stateLock.lock()
        guard var state = taskStates[taskID] else {
            stateLock.unlock()
            return
        }
        let waiters = state.waiters
        state.waiters.removeAll()
        let finished = state.didFinishMetrics
        taskStates[taskID] = state
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finished)
        }
    }

    private func recordMetricsPeerIPCheck(for taskID: Int, nonPublicIP: String?) {
        stateLock.lock()
        var state = taskStates[taskID] ?? TaskMetricsState()
        if let nonPublicIP {
            state.didConnectToNonPublicIP = true
            if state.blockedPeerIP == nil {
                state.blockedPeerIP = nonPublicIP
            }
        }
        state.didFinishMetrics = true
        let waiters = state.waiters
        state.waiters.removeAll()
        taskStates[taskID] = state
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
    }

    func waitForMetricsIfNeeded(for taskID: Int, timeoutNanoseconds: UInt64 = 500_000_000) async -> Bool {
        if hasFinishedMetrics(for: taskID) { return true }
        if Task.isCancelled { return hasFinishedMetrics(for: taskID) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                switch installMetricsWaiter(continuation, for: taskID) {
                case .installed:
                    Task.detached(priority: .utility) { [weak self] in
                        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                        self?.drainMetricsWaiters(for: taskID)
                    }
                case .alreadyFinished:
                    continuation.resume(returning: true)
                case .cancelled:
                    continuation.resume(returning: false)
                }
            }
        } onCancel: {
            self.drainMetricsWaiters(for: taskID)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              Self.isAllowedOSVURL(url),
              let host = url.host,
              Self.resolveAndValidatePublicHost(host, port: url.port ?? 443) else {
            completionHandler(nil)
            return
        }
        var sanitized = request
        let sensitiveLower: Set<String> = [
            "authorization",
            "proxy-authorization",
            "cookie",
            "x-api-key"
        ]
        if let existingHeaders = sanitized.allHTTPHeaderFields {
            for key in existingHeaders.keys where sensitiveLower.contains(key.lowercased()) {
                sanitized.setValue(nil, forHTTPHeaderField: key)
            }
        }
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        sanitized.setValue(nil, forHTTPHeaderField: "X-API-Key")
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        let taskID = task.taskIdentifier
        var blockedIP: String? = nil
        var verifiedPublicPeerCount = 0
        for transaction in metrics.transactionMetrics {
            if transaction.resourceFetchType == .localCache {
                continue
            }
            guard let rawAddress = transaction.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAddress.isEmpty else {
                blockedIP = "unverified-peer"
                break
            }
            if !Self.isPublicIPAddressString(rawAddress) {
                blockedIP = rawAddress
                break
            }
            verifiedPublicPeerCount += 1
        }
        if blockedIP == nil && verifiedPublicPeerCount == 0 {
            blockedIP = "unverified-peer"
        }
        if blockedIP != nil {
            task.cancel()
        }
        recordMetricsPeerIPCheck(for: taskID, nonPublicIP: blockedIP)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if error != nil {
            drainMetricsWaiters(for: task.taskIdentifier)
        }
    }
}

private enum OSVAuditOutcome: Sendable {
    case success([DependencyVulnerability])
    case httpError(Int)
    case invalidPayload
    case responseTooLarge(Int)
}

private enum OSVBoundedFetchError: LocalizedError {
    case responseTooLarge(Int)
    case unsafeRemoteHost(String)

    var errorDescription: String? {
        switch self {
        case .responseTooLarge(let limit):
            let kb = max(1, limit / 1024)
            return L10n.tr(
                "Phản hồi OSV.dev vượt quá giới hạn \(kb) KiB.",
                "OSV.dev response exceeded \(kb) KiB safety limit."
            )
        case .unsafeRemoteHost(let target):
            return L10n.tr(
                "Đã chặn kết nối OSV.dev tới máy chủ/IP không hợp lệ (\(target)).",
                "Blocked OSV.dev connection to invalid or non-public host/IP (\(target))."
            )
        }
    }
}

// MARK: - Background Scan Result Envelopes

private struct WorkspaceSecretScanOutcome: Sendable {
    let scannedFileCount: Int
    let findings: [SecretFinding]
}

private struct WorkspaceManifestDiscoveryOutcome: Sendable {
    let manifestPaths: [String]
    let dependencies: [DependencySpec]
}

// MARK: - Non-Actor Background Filesystem & Network Helpers

private enum SecurityVaultScannerHelper {
    static let ignoredDirectoryNames: Set<String> = [
        ".git", "node_modules", ".build", "deriveddata", "pods",
        ".3012", ".3012meta", ".externalmirror", ".ds_store", "__macosx",
        ".venv", "venv", "target", ".next", ".nuxt", ".cache", ".gradle", ".theos"
    ]

    static let binaryFileExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "exe", "dll", "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    static func lstatFileType(_ path: String) -> UInt32? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return UInt32(st.st_mode) & UInt32(S_IFMT)
    }

    static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        lstatFileType(path) == UInt32(S_IFLNK)
    }

    static func isRegularNonSymlinkFile(atPath path: String, maxBytes: Int64? = nil) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else { return false }
        if let maxBytes, st.st_size > maxBytes {
            return false
        }
        return true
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

    static func readBoundedUTF8File(at url: URL, maxBytes: Int) -> String? {
        guard maxBytes > 0 && maxBytes < Int.max else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes) else {
            Darwin.close(fd)
            return nil
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard let data = try? (handle.read(upToCount: maxBytes + 1) ?? Data()),
              data.count <= maxBytes else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func scanWorkspace(root: URL, rootCanon: String) -> WorkspaceSecretScanOutcome {
        let fm = FileManager.default
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return WorkspaceSecretScanOutcome(scannedFileCount: 0, findings: [])
        }

        let maxVisitedEntries = 5_000
        let maxFiles = 500
        let maxFileBytes = 512 * 1024
        var visited = 0
        var collected: [(relativePath: String, content: String)] = []

        for case let url as URL in enumerator {
            if Task.isCancelled || collected.count >= maxFiles { break }
            visited += 1
            if visited > maxVisitedEntries { break }
            guard let fileType = lstatFileType(url.path) else { continue }
            if fileType == UInt32(S_IFLNK) {
                continue
            }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = url.lastPathComponent
            if ignoredDirectoryNames.contains(name.lowercased()) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }

            let fileCanon = WorkspaceManager.canonicalPath(url)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !hasSymlinkInRelativeChain(rel, under: root) else {
                continue
            }

            let isSensitive = AgentContextSecretGuard.isSensitivePath(rel)
            let ext = url.pathExtension.lowercased()
            if !isSensitive && binaryFileExtensions.contains(ext) {
                continue
            }

            if let text = readBoundedUTF8File(at: url, maxBytes: maxFileBytes) {
                collected.append((relativePath: rel, content: text))
            } else if isSensitive && isRegularNonSymlinkFile(atPath: url.path) {
                collected.append((relativePath: rel, content: ""))
            }
        }

        let findings = PreCommitSecretScanner.scanFiles(collected, maxFindings: 200)
        return WorkspaceSecretScanOutcome(scannedFileCount: collected.count, findings: findings)
    }

    static func discoverManifests(root: URL, rootCanon: String) -> WorkspaceManifestDiscoveryOutcome {
        let fm = FileManager.default
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return WorkspaceManifestDiscoveryOutcome(manifestPaths: [], dependencies: [])
        }

        let maxVisitedEntries = 2_000
        let maxManifests = 40
        let maxFileBytes = 512 * 1024
        var visited = 0
        var manifestPaths: [String] = []
        var allDeps: [DependencySpec] = []
        var seenDepIDs: Set<String> = []

        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            visited += 1
            if visited > maxVisitedEntries || manifestPaths.count >= maxManifests { break }
            guard let fileType = lstatFileType(url.path) else { continue }
            if fileType == UInt32(S_IFLNK) {
                continue
            }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = url.lastPathComponent
            if ignoredDirectoryNames.contains(name.lowercased()) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }
            guard DependencyAuditCore.supportedManifestFilenames.contains(name) else { continue }

            let fileCanon = WorkspaceManager.canonicalPath(url)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !hasSymlinkInRelativeChain(rel, under: root),
                  let content = readBoundedUTF8File(at: url, maxBytes: maxFileBytes) else {
                continue
            }

            manifestPaths.append(rel)
            let specs = DependencyAuditCore.parseManifest(filename: name, content: content, sourceFile: rel)
            for spec in specs {
                if seenDepIDs.insert(spec.id).inserted {
                    allDeps.append(spec)
                }
            }
        }

        manifestPaths.sort()
        return WorkspaceManifestDiscoveryOutcome(manifestPaths: manifestPaths, dependencies: allDeps)
    }

    private static func readBoundedBytes(
        from asyncBytes: URLSession.AsyncBytes,
        expectedLength: Int64,
        maxBytes: Int
    ) async throws -> Data {
        try Task.checkCancellation()
        if expectedLength > Int64(maxBytes) {
            asyncBytes.task.cancel()
            throw OSVBoundedFetchError.responseTooLarge(maxBytes)
        }
        var buffer = Data()
        buffer.reserveCapacity(min(maxBytes, 65_536))
        for try await byte in asyncBytes {
            if Task.isCancelled {
                asyncBytes.task.cancel()
                throw CancellationError()
            }
            if buffer.count >= maxBytes {
                asyncBytes.task.cancel()
                throw OSVBoundedFetchError.responseTooLarge(maxBytes)
            }
            buffer.append(byte)
        }
        return buffer
    }

    static func auditOSVBatchWithHydration(
        url: URL,
        body: Data,
        dependencies: [DependencySpec]
    ) async throws -> OSVAuditOutcome {
        guard OSVRedirectSanitizerDelegate.isAllowedOSVURL(url),
              let initialHost = url.host else {
            throw OSVBoundedFetchError.unsafeRemoteHost(url.host ?? "invalid-url")
        }
        let initialPort = url.port ?? 443
        let resolvedPublic = await Task.detached(priority: .userInitiated) {
            OSVRedirectSanitizerDelegate.resolveAndValidatePublicHost(initialHost, port: initialPort)
        }.value
        try Task.checkCancellation()
        guard resolvedPublic else {
            throw OSVBoundedFetchError.unsafeRemoteHost(initialHost)
        }

        let batchMaxBytes = 4 * 1024 * 1024
        let detailMaxBytes = 256 * 1024

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        let delegate = OSVRedirectSanitizerDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var completedNormally = false
        defer {
            if completedNormally {
                session.finishTasksAndInvalidate()
            } else {
                session.invalidateAndCancel()
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("3012-Mobile-IDE/6.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = body

        let (batchBytes, batchResponse) = try await session.bytes(for: req)
        let batchTaskID = batchBytes.task.taskIdentifier
        guard OSVRedirectSanitizerDelegate.isAllowedOSVURL(batchResponse.url) else {
            batchBytes.task.cancel()
            delegate.clearTaskState(for: batchTaskID)
            throw OSVBoundedFetchError.unsafeRemoteHost(batchResponse.url?.host ?? initialHost)
        }
        let statusCode = (batchResponse as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(statusCode) else {
            batchBytes.task.cancel()
            delegate.clearTaskState(for: batchTaskID)
            return .httpError(statusCode)
        }

        let batchData: Data
        do {
            batchData = try await readBoundedBytes(
                from: batchBytes,
                expectedLength: batchResponse.expectedContentLength,
                maxBytes: batchMaxBytes
            )
        } catch OSVBoundedFetchError.responseTooLarge(let limit) {
            batchBytes.task.cancel()
            delegate.clearTaskState(for: batchTaskID)
            return .responseTooLarge(limit)
        } catch {
            batchBytes.task.cancel()
            delegate.clearTaskState(for: batchTaskID)
            throw error
        }

        try Task.checkCancellation()
        let batchMetricsVerified = await delegate.waitForMetricsIfNeeded(for: batchTaskID)
        let batchBlocked = !batchMetricsVerified || delegate.didConnectToNonPublicIP(for: batchTaskID)
        let batchBlockedIP = delegate.blockedPeerIP(for: batchTaskID)
        delegate.clearTaskState(for: batchTaskID)
        if batchBlocked {
            batchBytes.task.cancel()
            throw OSVBoundedFetchError.unsafeRemoteHost(batchBlockedIP ?? initialHost)
        }

        guard let initialVulns = DependencyAuditCore.parseOSVQueryBatchResponseStrict(
            batchData,
            dependencies: dependencies
        ) else {
            return .invalidPayload
        }

        // Hydrate up to 20 unique advisories whose `/v1/querybatch` entries omitted summaries
        var idsToHydrate: [String] = []
        var seenHydrateIDs: Set<String> = []
        for vuln in initialVulns where vuln.summary.isEmpty {
            if seenHydrateIDs.insert(vuln.advisoryID).inserted {
                idsToHydrate.append(vuln.advisoryID)
                if idsToHydrate.count >= 20 { break }
            }
        }

        var detailCache: [String: Data] = [:]
        for advisoryID in idsToHydrate {
            if Task.isCancelled { break }
            guard let detailURLStr = DependencyAuditCore.buildOSVVulnDetailURLString(advisoryID: advisoryID),
                  let detailURL = URL(string: detailURLStr),
                  OSVRedirectSanitizerDelegate.isAllowedOSVURL(detailURL) else {
                continue
            }
            var detailReq = URLRequest(url: detailURL)
            detailReq.httpMethod = "GET"
            detailReq.setValue("application/json", forHTTPHeaderField: "Accept")
            detailReq.setValue("3012-Mobile-IDE/6.0", forHTTPHeaderField: "User-Agent")

            do {
                let (dBytes, dResp) = try await session.bytes(for: detailReq)
                let detailTaskID = dBytes.task.taskIdentifier
                guard OSVRedirectSanitizerDelegate.isAllowedOSVURL(dResp.url),
                      let dHTTP = dResp as? HTTPURLResponse,
                      (200...299).contains(dHTTP.statusCode) else {
                    dBytes.task.cancel()
                    delegate.clearTaskState(for: detailTaskID)
                    continue
                }
                let dData: Data
                do {
                    dData = try await readBoundedBytes(
                        from: dBytes,
                        expectedLength: dResp.expectedContentLength,
                        maxBytes: detailMaxBytes
                    )
                } catch {
                    dBytes.task.cancel()
                    delegate.clearTaskState(for: detailTaskID)
                    continue
                }
                let detailMetricsVerified = await delegate.waitForMetricsIfNeeded(for: detailTaskID)
                let detailBlocked = !detailMetricsVerified || delegate.didConnectToNonPublicIP(for: detailTaskID)
                delegate.clearTaskState(for: detailTaskID)
                if detailBlocked {
                    dBytes.task.cancel()
                    continue
                }
                detailCache[advisoryID] = dData
            } catch {
                continue
            }
        }

        let enriched = initialVulns.map { vuln -> DependencyVulnerability in
            if let detailData = detailCache[vuln.advisoryID] {
                return DependencyAuditCore.enrichVulnerability(vuln, withDetailData: detailData)
            }
            return vuln
        }.sorted { lhs, rhs in
            if lhs.severity != rhs.severity {
                return lhs.severity > rhs.severity
            }
            if lhs.packageName.lowercased() != rhs.packageName.lowercased() {
                return lhs.packageName.lowercased() < rhs.packageName.lowercased()
            }
            return lhs.advisoryID < rhs.advisoryID
        }

        if !Task.isCancelled {
            completedNormally = true
        }
        return .success(enriched)
    }

    static func utf16Offset(forOneBasedLine targetLine: Int, in text: String) -> Int {
        guard targetLine > 1 else { return 0 }
        let ns = text as NSString
        var currentLine = 1
        var offset = 0
        while offset < ns.length && currentLine < targetLine {
            let range = ns.range(of: "\n", options: [], range: NSRange(location: offset, length: ns.length - offset))
            if range.location == NSNotFound {
                return ns.length
            }
            offset = range.location + range.length
            currentLine += 1
        }
        return min(offset, ns.length)
    }
}

// MARK: - Unified Security, Biometric Vault, CVE Audit & Settings Sync Studio (#31–#34)

public struct SecurityVaultSyncSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var vaultService: BiometricVaultService

    private let onJumpToLocation: ((String, Int) -> Void)?

    private enum SecurityTab: Int, CaseIterable {
        case vault = 0
        case secrets = 1
        case cveAudit = 2
        case sync = 3
    }

    private enum OfflineManifestKind: String, CaseIterable, Identifiable {
        case packageJSON = "package.json"
        case requirementsTxt = "requirements.txt"
        case cargoToml = "Cargo.toml"
        case packageResolved = "Package.resolved"
        case goMod = "go.mod"

        var id: String { rawValue }
    }

    @State private var selectedTab: SecurityTab
    @State private var actionNotice: String? = nil
    @State private var errorNotice: String? = nil

    // Tab 0 — Biometric Vault (#31)
    @State private var isTogglingAppLock: Bool = false

    // Tab 1 — Pre-Commit Secret Scanner (#32)
    @State private var isScanningSecrets: Bool = false
    @State private var secretScanRunID: UInt64 = 0
    @State private var secretScanTask: Task<Void, Never>? = nil
    @State private var scannedFileCount: Int = 0
    @State private var hasRunSecretScan: Bool = false
    @State private var secretFindings: [SecretFinding] = []

    // Tab 2 — OSV.dev CVE Auditor (#33)
    @State private var isDiscoveringManifests: Bool = false
    @State private var hasAutoDiscoveredManifests: Bool = false
    @State private var manifestDiscoverRunID: UInt64 = 0
    @State private var manifestDiscoverTask: Task<Void, Never>? = nil
    @State private var discoveredManifestPaths: [String] = []
    @State private var parsedDependencies: [DependencySpec] = []
    @State private var dependenciesAreFromWorkspace: Bool = true
    @State private var showOfflinePasteArea: Bool = false
    @State private var offlineManifestKind: OfflineManifestKind = .packageJSON
    @State private var offlineManifestText: String = ""
    @State private var isAuditingCVEs: Bool = false
    @State private var cveAuditRunID: UInt64 = 0
    @State private var cveAuditTask: Task<Void, Never>? = nil
    @State private var hasRunCVEAudit: Bool = false
    @State private var cveVulnerabilities: [DependencyVulnerability] = []

    // Tab 3 — Cross-Device Settings Sync (#34)
    @State private var exportedJSON: String = ""
    @State private var exportedKeyCount: Int = 0
    @State private var exportedScrubbedCount: Int = 0
    @State private var importJSONInput: String = ""
    @State private var pendingImportBundle: SyncSettingsBundle? = nil
    @State private var pendingImportMerge: SyncMergeResult? = nil
    @State private var pendingImportRejectedKeys: [String] = []
    @State private var showApplySyncConfirmAlert: Bool = false

    @MainActor
    public init(
        workspace: WorkspaceManager,
        vaultService: BiometricVaultService? = nil,
        initialTab: Int = 0,
        onJumpToLocation: ((String, Int) -> Void)? = nil
    ) {
        self.workspace = workspace
        self.vaultService = vaultService ?? .shared
        self.onJumpToLocation = onJumpToLocation
        self._selectedTab = State(initialValue: SecurityTab(rawValue: initialTab) ?? .vault)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                Picker("Security Tab", selection: $selectedTab) {
                    Text(L10n.tr("Vault", "Vault")).tag(SecurityTab.vault)
                    Text(L10n.tr("Secrets", "Secrets")).tag(SecurityTab.secrets)
                    Text(L10n.tr("CVE Audit", "CVE Audit")).tag(SecurityTab.cveAudit)
                    Text(L10n.tr("Sync", "Sync")).tag(SecurityTab.sync)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                if let notice = actionNotice {
                    bannerRow(text: notice, isError: false) {
                        actionNotice = nil
                    }
                }
                if let err = errorNotice {
                    bannerRow(text: err, isError: true) {
                        errorNotice = nil
                    }
                }

                Divider()

                switch selectedTab {
                case .vault:
                    vaultPrivacyTab
                case .secrets:
                    secretScannerTab
                case .cveAudit:
                    cveAuditorTab
                case .sync:
                    settingsSyncTab
                }
            }
            .navigationTitle(L10n.tr("Bảo mật, Vault & Đồng bộ", "Security, Vault & Sync"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                vaultService.refreshBiometryCapabilities()
                if selectedTab == .cveAudit && !hasAutoDiscoveredManifests && parsedDependencies.isEmpty {
                    hasAutoDiscoveredManifests = true
                    discoverWorkspaceManifests()
                }
            }
            .onDisappear {
                secretScanTask?.cancel()
                secretScanTask = nil
                manifestDiscoverTask?.cancel()
                manifestDiscoverTask = nil
                cveAuditTask?.cancel()
                cveAuditTask = nil
                secretScanRunID &+= 1
                manifestDiscoverRunID &+= 1
                cveAuditRunID &+= 1
                isScanningSecrets = false
                isDiscoveringManifests = false
                isAuditingCVEs = false
            }
            .onChange(of: selectedTab) { newTab in
                if newTab == .vault {
                    vaultService.refreshBiometryCapabilities()
                } else if newTab == .cveAudit && !hasAutoDiscoveredManifests && parsedDependencies.isEmpty {
                    hasAutoDiscoveredManifests = true
                    discoverWorkspaceManifests()
                }
            }
            .onChange(of: importJSONInput) { _ in
                if pendingImportBundle != nil || pendingImportMerge != nil || !pendingImportRejectedKeys.isEmpty {
                    pendingImportBundle = nil
                    pendingImportMerge = nil
                    pendingImportRejectedKeys = []
                }
            }
            .onChange(of: workspace.rootURL) { _ in
                secretScanTask?.cancel()
                secretScanTask = nil
                manifestDiscoverTask?.cancel()
                manifestDiscoverTask = nil
                cveAuditTask?.cancel()
                cveAuditTask = nil
                secretScanRunID &+= 1
                manifestDiscoverRunID &+= 1
                cveAuditRunID &+= 1
                isScanningSecrets = false
                isDiscoveringManifests = false
                isAuditingCVEs = false
                hasAutoDiscoveredManifests = false
                secretFindings = []
                scannedFileCount = 0
                hasRunSecretScan = false
                if dependenciesAreFromWorkspace {
                    discoveredManifestPaths = []
                    parsedDependencies = []
                    cveVulnerabilities = []
                    hasRunCVEAudit = false
                }
            }
            .alert(
                L10n.tr("Áp dụng gói cài đặt đồng bộ?", "Apply Synced Settings Bundle?"),
                isPresented: $showApplySyncConfirmAlert
            ) {
                Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                Button(L10n.tr("Áp dụng", "Apply")) {
                    applyPendingSyncBundle()
                }
            } message: {
                let added = pendingImportMerge?.addedKeys.count ?? 0
                let updated = pendingImportMerge?.updatedKeys.count ?? 0
                let rejected = pendingImportRejectedKeys.count
                Text(L10n.tr(
                    "Sẽ thêm \(added) mục và cập nhật \(updated) mục cài đặt không chứa bí mật (\(rejected) mục bị từ chối). Khóa API và Keychain sẽ không bị thay đổi.",
                    "This will add \(added) and update \(updated) non-secret preference keys (\(rejected) rejected). API keys and Keychain secrets are never modified."
                ))
            }
        }
    }

    // MARK: - Tab 0: Biometric Vault & Privacy (#31)

    private var vaultPrivacyTab: some View {
        let canAuth = vaultService.isDeviceAuthAvailable
        let appLockBinding = Binding<Bool>(
            get: { vaultService.isAppLockEnabled },
            set: { desired in
                guard !isTogglingAppLock, !vaultService.isAuthenticating else { return }
                isTogglingAppLock = true
                errorNotice = nil
                actionNotice = nil
                Task { @MainActor in
                    defer { isTogglingAppLock = false }
                    let ok = await vaultService.setAppLockEnabled(desired)
                    if ok {
                        actionNotice = desired
                            ? L10n.tr("Đã bật khóa sinh trắc học cho 3012 Vault.", "Biometric Vault App Lock enabled.")
                            : L10n.tr("Đã tắt khóa sinh trắc học.", "Biometric Vault App Lock disabled.")
                    } else if let err = vaultService.lastAuthError {
                        errorNotice = err
                    }
                }
            }
        )

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Capability summary card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: vaultService.biometrySystemImage)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundColor(canAuth ? .accentColor : .orange)
                            .frame(width: 40, height: 40)
                            .background((canAuth ? Color.accentColor : Color.orange).opacity(0.14))
                            .cornerRadius(10)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(vaultService.biometryDisplayName)
                                .font(.system(size: 14, weight: .bold))
                            Text(canAuth
                                 ? L10n.tr("Sẵn sàng bảo vệ Workspace & Vault", "Ready to protect Workspace & Vault")
                                 : L10n.tr("Chưa bật mật mã / sinh trắc học trên thiết bị", "Passcode or biometrics not configured"))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Text(vaultService.isAppLockEnabled
                             ? L10n.tr("ĐANG BẬT", "LOCKED ON")
                             : L10n.tr("TẮT", "OFF"))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background((vaultService.isAppLockEnabled ? Color.green : Color.secondary).opacity(0.16))
                            .foregroundColor(vaultService.isAppLockEnabled ? .green : .secondary)
                            .cornerRadius(6)
                    }

                    if let authErr = vaultService.lastAuthError, !authErr.isEmpty {
                        Text(authErr)
                            .font(.system(size: 11.5))
                            .foregroundColor(.orange)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Vault Lock Controls
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Khóa ứng dụng & Quyền riêng tư", "App Lock & Privacy Shield"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    Toggle(isOn: appLockBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Khóa bằng \(vaultService.biometryDisplayName)", "Require \(vaultService.biometryDisplayName) to Unlock"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(L10n.tr(
                                "Yêu cầu xác thực khi bật/tắt và khi quay lại ứng dụng sau thời gian chờ.",
                                "Requires device authentication to toggle and when returning after the grace period."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        }
                    }
                    .disabled(!canAuth || isTogglingAppLock || vaultService.isAuthenticating)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("Thời gian chờ khóa lại (Grace Period)", "Re-Lock Grace Period"))
                            .font(.system(size: 12, weight: .semibold))
                        Picker("Grace Period", selection: $vaultService.lockGracePeriodSeconds) {
                            Text(L10n.tr("Ngay lập tức", "Immediate")).tag(0)
                            Text("30s").tag(30)
                            Text("2m").tag(120)
                            Text("5m").tag(300)
                        }
                        .pickerStyle(.segmented)
                    }

                    Divider()

                    Toggle(isOn: $vaultService.isPrivacyBlurEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Làm mờ màn hình khi chuyển app (Privacy Blur)", "App Switcher Privacy Blur Shield"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(L10n.tr(
                                "Tự động che mờ code và bí mật trong trình đa nhiệm iOS.",
                                "Automatically hides source code and secrets in the iOS App Switcher snapshot."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        }
                    }

                    Divider()

                    Toggle(isOn: $vaultService.isPreCommitSecretGuardEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Chặn Git Commit khi có Secret", "Pre-Commit Secret Guard"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(L10n.tr(
                                "Quét tự động khóa AWS, GitHub, OpenAI, PEM, DB URI trước khi GitService commit.",
                                "Automatically scans changed files for API keys, PEM keys & DB URIs before GitService commits."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        }
                    }

                    IDEActionButton(prominence: .secondary, tint: .orange) {
                        vaultService.lockNow()
                        if vaultService.isLocked {
                            dismiss()
                        } else if let err = vaultService.lastAuthError {
                            errorNotice = err
                        }
                    } label: {
                        Image(systemName: "lock.fill")
                        Text(L10n.tr("Khóa ngay bây giờ", "Lock Now"))
                    }
                    .disabled(!canAuth || vaultService.isAuthenticating)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    // MARK: - Tab 1: Pre-Commit Secret Scanner (#32)

    private var secretScannerTab: some View {
        let criticalCount = secretFindings.filter { $0.severity == .critical }.count
        let highCount = secretFindings.filter { $0.severity == .high }.count
        let mediumCount = secretFindings.filter { $0.severity == .medium }.count

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundColor(.red)
                        Text(L10n.tr("Quét Secret toàn Workspace", "Workspace Pre-Commit Secret Scanner"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    Text(L10n.tr(
                        "Phát hiện 20+ mẫu khóa bí mật (AWS, GitHub, AI API, Stripe, Slack/Discord/Telegram, PEM, JWT, DB URI) và file nhạy cảm. Toàn bộ kết quả luôn được che mờ.",
                        "Detects 20+ credential patterns (AWS, GitHub, AI keys, Stripe, webhooks, PEM, JWT, DB URIs) & sensitive paths. Raw secrets are never displayed."
                    ))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .prominent, tint: .accentColor) {
                            runWorkspaceSecretScan()
                        } label: {
                            if isScanningSecrets {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "magnifyingglass")
                            }
                            Text(L10n.tr("Quét Workspace", "Scan Workspace"))
                        }
                        .disabled(isScanningSecrets)

                        IDEPillButton(prominence: .secondary, tint: .secondary) {
                            let report = PreCommitSecretScanner.formatRedactedReport(secretFindings)
                            UIPasteboard.general.string = report
                            actionNotice = L10n.tr("Đã sao chép báo cáo đã che mờ vào Clipboard.", "Copied redacted secret scan report.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                            Text(L10n.tr("Chép báo cáo", "Copy Report"))
                        }
                        .disabled(!hasRunSecretScan)

                        Spacer()
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if hasRunSecretScan {
                    // Summary Pills
                    HStack(spacing: 8) {
                        severitySummaryPill(title: "CRITICAL", count: criticalCount, color: .red)
                        severitySummaryPill(title: "HIGH", count: highCount, color: .orange)
                        severitySummaryPill(title: "MEDIUM", count: mediumCount, color: Color(red: 0.78, green: 0.54, blue: 0.0))
                        Spacer()
                        Text(L10n.tr("\(scannedFileCount) file", "\(scannedFileCount) files"))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    if secretFindings.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 32))
                                .foregroundColor(.green)
                            Text(L10n.tr(
                                "Tuyệt vời! Không phát hiện secret bị lộ trong \(scannedFileCount) tệp đã quét.",
                                "All clear! No secrets detected across \(scannedFileCount) scanned files."
                            ))
                            .font(.system(size: 12.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(20)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(12)
                    } else {
                        ForEach(secretFindings) { finding in
                            secretFindingCard(finding)
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text(L10n.tr(
                            "Bấm \"Quét Workspace\" để kiểm tra rò rỉ khóa bí mật trước khi commit hoặc push.",
                            "Tap \"Scan Workspace\" to inspect your project for leaked secrets before committing."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func secretFindingCard(_ finding: SecretFinding) -> some View {
        let sevColor = secretSeverityColor(finding.severity)
        let canJump = finding.lineNumber > 0
            && AgentFilePatchEngine.isSafeRelativePath(finding.relativePath)
            && !AgentContextSecretGuard.isSensitivePath(finding.relativePath)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(finding.severity.badgeTitle)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(sevColor.opacity(0.18))
                    .foregroundColor(sevColor)
                    .cornerRadius(4)

                Text(finding.ruleTitle)
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)

                Spacer()

                if canJump {
                    Button {
                        jumpToWorkspaceFinding(relativePath: finding.relativePath, line: finding.lineNumber)
                    } label: {
                        HStack(spacing: 3) {
                            Text(L10n.tr("Mở", "Jump"))
                                .font(.system(size: 11, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(finding.lineNumber > 0 ? "\(finding.relativePath):\(finding.lineNumber)" : finding.relativePath)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(finding.redactedSnippet)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(6)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(10)
    }

    // MARK: - Tab 2: OSV.dev CVE Auditor (#33)

    private var cveAuditorTab: some View {
        let groupedByEcosystem = Dictionary(grouping: parsedDependencies, by: \.ecosystem)
        let activeEcosystems = DependencyEcosystem.allCases.filter { !(groupedByEcosystem[$0] ?? []).isEmpty }

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "ant.fill")
                            .foregroundColor(.purple)
                        Text(L10n.tr("Kiểm toán CVE Thư viện (OSV.dev)", "Dependency CVE Auditor (OSV.dev)"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    Text(L10n.tr(
                        "Tự động đọc package.json, requirements.txt, Cargo.toml, Package.resolved, go.mod và tra cứu lỗ hổng qua API công khai api.osv.dev (HTTPS).",
                        "Discovers package.json, requirements.txt, Cargo.toml, Package.resolved & go.mod and audits versions via HTTPS api.osv.dev."
                    ))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            discoverWorkspaceManifests()
                        } label: {
                            if isDiscoveringManifests {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Image(systemName: "doc.text")
                            }
                            Text(L10n.tr("Quét Manifest", "Find Manifests"))
                        }
                        .disabled(isDiscoveringManifests || isAuditingCVEs)

                        IDEPillButton(prominence: .prominent, tint: .purple) {
                            runOSVCVEAudit()
                        } label: {
                            if isAuditingCVEs {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "checkmark.shield.fill")
                            }
                            Text(L10n.tr("Kiểm tra OSV.dev", "Audit via OSV.dev"))
                        }
                        .disabled(parsedDependencies.isEmpty || isAuditingCVEs)

                        Spacer()
                    }

                    Button {
                        showOfflinePasteArea.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showOfflinePasteArea ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                            Text(L10n.tr("Dán Manifest thủ công (Offline Parser)", "Paste Manifest Manually (Offline Parser)"))
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.plain)

                    if showOfflinePasteArea {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("Manifest Type", selection: $offlineManifestKind) {
                                ForEach(OfflineManifestKind.allCases) { kind in
                                    Text(kind.rawValue).tag(kind)
                                }
                            }
                            .pickerStyle(.menu)

                            TextEditor(text: $offlineManifestText)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(height: 110)
                                .padding(4)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 0.75)
                                )

                            HStack {
                                IDEPillButton(prominence: .secondary, tint: .green) {
                                    parseOfflinePastedManifest()
                                } label: {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                    Text(L10n.tr("Phân tích Manifest", "Parse Manifest"))
                                }
                                .disabled(offlineManifestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Spacer()

                                Button(L10n.tr("Xóa", "Clear")) {
                                    offlineManifestText = ""
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.secondary)
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Discovered Dependencies Card
                if !parsedDependencies.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L10n.tr(
                                "Thư viện đã phân tích (\(parsedDependencies.count))",
                                "Parsed Dependencies (\(parsedDependencies.count))"
                            ))
                            .font(.system(size: 12.5, weight: .bold))
                            Spacer()
                            if !discoveredManifestPaths.isEmpty {
                                Text("\(discoveredManifestPaths.count) manifest\(discoveredManifestPaths.count == 1 ? "" : "s")")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(activeEcosystems, id: \.self) { eco in
                                    let count = groupedByEcosystem[eco]?.count ?? 0
                                    Text("\(eco.displayName): \(count)")
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.accentColor.opacity(0.14))
                                        .foregroundColor(.accentColor)
                                        .cornerRadius(6)
                                }
                            }
                        }

                        ForEach(parsedDependencies.prefix(25)) { dep in
                            HStack(spacing: 6) {
                                Text(dep.ecosystem.displayName)
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.15))
                                    .cornerRadius(4)
                                Text(dep.name)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(dep.version)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }

                        if parsedDependencies.count > 25 {
                            Text(L10n.tr(
                                "... và \(parsedDependencies.count - 25) thư viện khác (tối đa 250 gói mỗi batch).",
                                "... and \(parsedDependencies.count - 25) more dependencies (up to 250 queried per batch)."
                            ))
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Audit Results
                if hasRunCVEAudit {
                    if cveVulnerabilities.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 30))
                                .foregroundColor(.green)
                            Text(L10n.tr(
                                "Không tìm thấy CVE nào cho \(min(parsedDependencies.count, 250)) gói đã kiểm tra trên OSV.dev.",
                                "No known vulnerabilities found across \(min(parsedDependencies.count, 250)) audited dependencies on OSV.dev."
                            ))
                            .font(.system(size: 12.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(18)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(12)
                    } else {
                        Text(L10n.tr(
                            "Phát hiện \(cveVulnerabilities.count) lỗ hổng bảo mật",
                            "Detected \(cveVulnerabilities.count) Vulnerability Advisories"
                        ))
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.red)

                        ForEach(cveVulnerabilities) { vuln in
                            vulnerabilityCard(vuln)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func vulnerabilityCard(_ vuln: DependencyVulnerability) -> some View {
        let sevColor = vulnerabilitySeverityColor(vuln.severity)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(vuln.severity.badgeTitle)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(sevColor.opacity(0.18))
                    .foregroundColor(sevColor)
                    .cornerRadius(4)

                Text(vuln.advisoryID)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .lineLimit(1)

                Spacer()

                if let fixed = vuln.fixedVersion, !fixed.isEmpty {
                    Text("Fix: \(fixed)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.16))
                        .foregroundColor(.green)
                        .cornerRadius(4)
                }
            }

            Text("\(vuln.packageName) @ \(vuln.installedVersion) (\(vuln.ecosystem.displayName) • \(vuln.sourceFile))")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(vuln.summary.isEmpty
                 ? L10n.tr(
                     "Tư vấn \(vuln.advisoryID) ảnh hưởng \(vuln.packageName) \(vuln.installedVersion).",
                     "Advisory \(vuln.advisoryID) affects \(vuln.packageName) \(vuln.installedVersion)."
                 )
                 : vuln.summary)
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .lineLimit(3)

            if let rawURL = vuln.advisoryURL,
               DependencyAuditCore.isSafeHTTPSAdvisoryURL(rawURL),
               let safeURL = URL(string: rawURL),
               safeURL.scheme?.lowercased() == "https" {
                Button {
                    guard !vaultService.isLocked else { return }
                    UIApplication.shared.open(safeURL)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11))
                        Text(L10n.tr("Xem chi tiết tư vấn bảo mật (HTTPS)", "Open HTTPS Advisory"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(vaultService.isLocked)
            }
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(10)
    }

    // MARK: - Tab 3: Cross-Device Settings Sync (#34)

    private var settingsSyncTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Zero-Secret Guarantee Notice
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundColor(.green)
                        .font(.system(size: 16))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("Cam kết Không đồng bộ Bí mật (Zero-Secret Sync)", "Zero-Secret Sync Guarantee"))
                            .font(.system(size: 12.5, weight: .bold))
                        Text(L10n.tr(
                            "Chỉ xuất/nhập danh sách cho phép (theme, font, tùy chọn editor). API key, token, Keychain, khóa sinh trắc học và quyền thực thi luôn bị loại trừ cục bộ.",
                            "Only allowlisted UI & editor preferences are synced. API keys, tokens, Keychain items, vault lock settings & agent permission policies stay strictly device-local."
                        ))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    }
                }
                .padding(10)
                .background(Color.green.opacity(0.1))
                .cornerRadius(10)

                // Export Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.doc")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Xuất gói cài đặt (Export Bundle)", "Export Settings Bundle"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .prominent, tint: .accentColor) {
                            generateSyncBundleExport()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(L10n.tr("Tạo gói Sync", "Generate Sync Bundle"))
                        }

                        IDEPillButton(prominence: .secondary, tint: .green) {
                            UIPasteboard.general.string = exportedJSON
                            actionNotice = L10n.tr("Đã sao chép JSON đồng bộ vào Clipboard.", "Copied Sync Bundle JSON to clipboard.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                            Text(L10n.tr("Chép JSON", "Copy JSON"))
                        }
                        .disabled(exportedJSON.isEmpty)

                        Spacer()
                    }

                    if !exportedJSON.isEmpty {
                        HStack(spacing: 8) {
                            Text(L10n.tr("Đã xuất: \(exportedKeyCount) khóa", "Exported: \(exportedKeyCount) keys"))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.green)
                            Text(L10n.tr("Đã lọc bỏ: \(exportedScrubbedCount)", "Scrubbed: \(exportedScrubbedCount)"))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.orange)
                        }

                        ScrollView(.vertical, showsIndicators: true) {
                            Text(exportedJSON)
                                .font(.system(size: 10.5, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .frame(height: 120)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Import Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.doc")
                            .foregroundColor(.orange)
                        Text(L10n.tr("Nhập & Xem trước Diff (Import Bundle)", "Import & Preview Diff"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    TextEditor(text: $importJSONInput)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 120)
                        .padding(4)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 0.75)
                        )

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            validateAndPreviewImportBundle()
                        } label: {
                            Image(systemName: "magnifyingglass")
                            Text(L10n.tr("Kiểm tra & Xem Diff", "Validate & Preview Diff"))
                        }
                        .disabled(importJSONInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button(L10n.tr("Dán", "Paste")) {
                            if let clip = UIPasteboard.general.string {
                                importJSONInput = clip
                            }
                        }
                        .font(.system(size: 11.5, weight: .semibold))

                        Button(L10n.tr("Xóa", "Clear")) {
                            importJSONInput = ""
                            pendingImportBundle = nil
                            pendingImportMerge = nil
                            pendingImportRejectedKeys = []
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.secondary)

                        Spacer()
                    }

                    if let merge = pendingImportMerge, let bundle = pendingImportBundle {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.tr(
                                "Gói hợp lệ (schema v\(bundle.schemaVersion) • app \(bundle.appVersion))",
                                "Valid Bundle (schema v\(bundle.schemaVersion) • app \(bundle.appVersion))"
                            ))
                            .font(.system(size: 11.5, weight: .bold))

                            HStack(spacing: 8) {
                                severitySummaryPill(title: "ADD", count: merge.addedKeys.count, color: .green)
                                severitySummaryPill(title: "UPD", count: merge.updatedKeys.count, color: .orange)
                                severitySummaryPill(title: "SAME", count: merge.unchangedKeys.count, color: .secondary)
                                severitySummaryPill(title: "REJ", count: pendingImportRejectedKeys.count, color: .red)
                            }

                            if !merge.addedKeys.isEmpty {
                                syncDiffGroup(title: L10n.tr("Thêm mới", "Added Keys"), keys: merge.addedKeys, values: merge.mergedValues, color: .green)
                            }
                            if !merge.updatedKeys.isEmpty {
                                syncDiffGroup(title: L10n.tr("Cập nhật", "Updated Keys"), keys: merge.updatedKeys, values: merge.mergedValues, color: .orange)
                            }
                            if !pendingImportRejectedKeys.isEmpty {
                                syncDiffGroup(title: L10n.tr("Bị từ chối (không hợp lệ / bí mật)", "Rejected (Disallowed / Secret)"), keys: pendingImportRejectedKeys, values: [:], color: .red)
                            }

                            IDEActionButton(prominence: .prominent, tint: .green) {
                                showApplySyncConfirmAlert = true
                            } label: {
                                Image(systemName: "checkmark.circle.fill")
                                Text(L10n.tr("Áp dụng gói Sync", "Apply Sync Bundle"))
                            }
                            .disabled(merge.addedKeys.isEmpty && merge.updatedKeys.isEmpty)
                        }
                        .padding(10)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func syncDiffGroup(
        title: String,
        keys: [String],
        values: [String: String],
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title) (\(keys.count))")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundColor(color)
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(keys, id: \.self) { key in
                        if let val = values[key] {
                            Text("• \(key) = \(val)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)
                        } else {
                            Text("• \(key)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(color)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxHeight: keys.count > 6 ? 150 : nil)
        }
    }

    // MARK: - Actions: Tab 1 Secret Scanner (#32)

    private func runWorkspaceSecretScan() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        secretScanTask?.cancel()
        secretScanRunID &+= 1
        let runID = secretScanRunID
        isScanningSecrets = true
        errorNotice = nil
        actionNotice = nil

        secretScanTask = Task {
            let detached = Task.detached(priority: .userInitiated) {
                SecurityVaultScannerHelper.scanWorkspace(root: capturedRoot, rootCanon: capturedRootCanon)
            }
            let outcome = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  secretScanRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            isScanningSecrets = false
            secretScanTask = nil
            hasRunSecretScan = true
            scannedFileCount = outcome.scannedFileCount
            secretFindings = outcome.findings
            if outcome.findings.isEmpty {
                actionNotice = L10n.tr(
                    "Quét xong \(outcome.scannedFileCount) tệp — không phát hiện secret.",
                    "Scanned \(outcome.scannedFileCount) files — no secrets detected."
                )
            } else {
                errorNotice = L10n.tr(
                    "Phát hiện \(outcome.findings.count) cảnh báo secret trong \(outcome.scannedFileCount) tệp.",
                    "Found \(outcome.findings.count) potential secret(s) across \(outcome.scannedFileCount) files."
                )
            }
        }
    }

    private func jumpToWorkspaceFinding(relativePath: String, line: Int) {
        guard line > 0,
              AgentFilePatchEngine.isSafeRelativePath(relativePath),
              !AgentContextSecretGuard.isSensitivePath(relativePath) else {
            return
        }
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard !SecurityVaultScannerHelper.hasSymlinkInRelativeChain(relativePath, under: rootURL) else {
            errorNotice = L10n.tr("Không mở liên kết tượng trưng (symlink).", "Refusing to open symlink target.")
            return
        }
        let targetURL = rootURL.appendingPathComponent(relativePath)
        guard SecurityVaultScannerHelper.isRegularNonSymlinkFile(atPath: targetURL.path) else {
            return
        }
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else { return }

        if let onJumpToLocation {
            onJumpToLocation(relativePath, line)
            dismiss()
            return
        }
        workspace.openFile(at: targetURL)
        if let tab = workspace.activeTab {
            let offset = SecurityVaultScannerHelper.utf16Offset(forOneBasedLine: line, in: tab.content)
            workspace.updateSelectionOnly(NSRange(location: offset, length: 0))
        }
        dismiss()
    }

    // MARK: - Actions: Tab 2 OSV.dev CVE Auditor (#33)

    private func discoverWorkspaceManifests() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        manifestDiscoverTask?.cancel()
        manifestDiscoverRunID &+= 1
        let runID = manifestDiscoverRunID
        isDiscoveringManifests = true
        errorNotice = nil
        actionNotice = nil

        manifestDiscoverTask = Task {
            let detached = Task.detached(priority: .userInitiated) {
                SecurityVaultScannerHelper.discoverManifests(root: capturedRoot, rootCanon: capturedRootCanon)
            }
            let outcome = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  manifestDiscoverRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            isDiscoveringManifests = false
            manifestDiscoverTask = nil
            discoveredManifestPaths = outcome.manifestPaths
            parsedDependencies = outcome.dependencies
            dependenciesAreFromWorkspace = true
            cveVulnerabilities = []
            hasRunCVEAudit = false

            if outcome.manifestPaths.isEmpty {
                actionNotice = L10n.tr(
                    "Không tìm thấy tệp manifest (package.json, requirements.txt, Cargo.toml, Package.resolved, go.mod).",
                    "No supported dependency manifests found in this workspace."
                )
            } else {
                actionNotice = L10n.tr(
                    "Đã phân tích \(outcome.dependencies.count) thư viện từ \(outcome.manifestPaths.count) manifest.",
                    "Parsed \(outcome.dependencies.count) dependencies from \(outcome.manifestPaths.count) manifest(s)."
                )
            }
        }
    }

    private func parseOfflinePastedManifest() {
        let raw = offlineManifestText
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let kind = offlineManifestKind
        let specs = DependencyAuditCore.parseManifest(
            filename: kind.rawValue,
            content: raw,
            sourceFile: "pasted/\(kind.rawValue)"
        )
        discoveredManifestPaths = specs.isEmpty ? [] : ["pasted/\(kind.rawValue)"]
        parsedDependencies = specs
        dependenciesAreFromWorkspace = false
        cveVulnerabilities = []
        hasRunCVEAudit = false
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã phân tích offline \(specs.count) thư viện từ \(kind.rawValue).",
            "Parsed \(specs.count) dependencies offline from \(kind.rawValue)."
        )
    }

    private func runOSVCVEAudit() {
        let deps = Array(parsedDependencies.prefix(250))
        guard !deps.isEmpty,
              let body = DependencyAuditCore.buildOSVQueryBatchBody(dependencies: deps, maxBatchSize: 250),
              let url = URL(string: DependencyAuditCore.osvQueryBatchURLString),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == DependencyAuditCore.osvAllowedHost else {
            errorNotice = L10n.tr("Không có thư viện hợp lệ để kiểm tra OSV.dev.", "No valid dependencies to audit.")
            return
        }

        let capturedRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let isFromWorkspace = dependenciesAreFromWorkspace
        cveAuditTask?.cancel()
        cveAuditRunID &+= 1
        let runID = cveAuditRunID
        isAuditingCVEs = true
        errorNotice = nil
        actionNotice = nil

        cveAuditTask = Task {
            do {
                let outcome = try await SecurityVaultScannerHelper.auditOSVBatchWithHydration(
                    url: url,
                    body: body,
                    dependencies: deps
                )
                guard !Task.isCancelled, cveAuditRunID == runID else { return }
                if isFromWorkspace && WorkspaceManager.canonicalPath(workspace.rootURL) != capturedRootCanon {
                    return
                }
                isAuditingCVEs = false
                cveAuditTask = nil

                switch outcome {
                case .httpError(let statusCode):
                    errorNotice = L10n.tr(
                        "OSV.dev trả về lỗi HTTP \(statusCode).",
                        "OSV.dev returned HTTP \(statusCode)."
                    )
                case .invalidPayload:
                    errorNotice = L10n.tr(
                        "Phản hồi từ OSV.dev không hợp lệ (có thể mạng đang bị chặn hoặc captive portal).",
                        "Invalid OSV.dev JSON response (possible proxy or captive portal)."
                    )
                case .responseTooLarge(let limitBytes):
                    errorNotice = L10n.tr(
                        "Phản hồi từ OSV.dev vượt giới hạn an toàn (\(limitBytes / 1024) KiB).",
                        "OSV.dev response exceeded safe size ceiling (\(limitBytes / 1024) KiB)."
                    )
                case .success(let vulns):
                    cveVulnerabilities = vulns
                    hasRunCVEAudit = true
                    if vulns.isEmpty {
                        actionNotice = L10n.tr(
                            "Kiểm toán OSV.dev hoàn tất — 0 CVE cho \(deps.count) thư viện.",
                            "OSV.dev audit complete — 0 vulnerabilities across \(deps.count) dependencies."
                        )
                    } else {
                        errorNotice = L10n.tr(
                            "OSV.dev phát hiện \(vulns.count) lỗ hổng bảo mật!",
                            "OSV.dev reported \(vulns.count) vulnerability advisories!"
                        )
                    }
                }
            } catch {
                guard !Task.isCancelled, cveAuditRunID == runID else { return }
                isAuditingCVEs = false
                cveAuditTask = nil
                errorNotice = L10n.tr(
                    "Lỗi kết nối OSV.dev: \(error.localizedDescription)",
                    "OSV.dev request failed: \(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Actions: Tab 3 Cross-Device Settings Sync (#34)

    private func generateSyncBundleExport() {
        let rawMap = readCandidateDefaultsMapForExport()
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "9.10.0"
        let (bundle, scrubbedCount) = CrossDeviceSyncCore.exportBundle(
            from: rawMap,
            appVersion: appVersion
        )
        guard let json = CrossDeviceSyncCore.encodeBundleJSON(bundle) else {
            errorNotice = L10n.tr("Không thể mã hóa gói JSON đồng bộ.", "Failed to encode Sync Bundle JSON.")
            return
        }
        exportedJSON = json
        exportedKeyCount = bundle.settings.count
        exportedScrubbedCount = scrubbedCount
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã tạo gói Sync (\(bundle.settings.count) cài đặt, lọc bỏ \(scrubbedCount) mục).",
            "Generated Sync Bundle (\(bundle.settings.count) settings, \(scrubbedCount) scrubbed)."
        )
    }

    private func validateAndPreviewImportBundle() {
        guard let decoded = CrossDeviceSyncCore.decodeRawBundleWithRejectionReport(importJSONInput) else {
            pendingImportBundle = nil
            pendingImportMerge = nil
            pendingImportRejectedKeys = []
            errorNotice = L10n.tr(
                "JSON không hợp lệ, vượt quá 256 KiB hoặc schemaVersion không được hỗ trợ.",
                "Invalid Sync Bundle JSON, exceeds 256 KiB, or unsupported schemaVersion."
            )
            return
        }
        let currentAllowed = readCurrentAllowlistedDefaultsMap()
        let merge = CrossDeviceSyncCore.computeMerge(current: currentAllowed, incoming: decoded.bundle)
        let combinedRejected = Array(Set(decoded.rejectedKeys).union(merge.rejectedKeys)).sorted()

        pendingImportBundle = decoded.bundle
        pendingImportMerge = merge
        pendingImportRejectedKeys = combinedRejected
        errorNotice = nil
        actionNotice = L10n.tr(
            "Xem trước Diff: +\(merge.addedKeys.count) mới, ~\(merge.updatedKeys.count) đổi, \(combinedRejected.count) bị từ chối.",
            "Diff preview ready: +\(merge.addedKeys.count) added, ~\(merge.updatedKeys.count) updated, \(combinedRejected.count) rejected."
        )
    }

    private func applyPendingSyncBundle() {
        guard let merge = pendingImportMerge else { return }
        let defaults = UserDefaults.standard
        let keysToWrite = merge.addedKeys + merge.updatedKeys
        var appliedCount = 0

        for key in keysToWrite {
            guard CrossDeviceSyncCore.allowedNonSecretKeys.contains(key),
                  !CrossDeviceSyncCore.isForbiddenSecretKey(key),
                  let rawValue = merge.mergedValues[key],
                  CrossDeviceSyncCore.isValidTypedSyncValue(rawValue, forKey: key),
                  CrossDeviceSyncCore.isSafeSyncValue(rawValue),
                  let valueType = CrossDeviceSyncCore.allowedKeyTypes[key] else {
                continue
            }
            switch valueType {
            case .string:
                defaults.set(rawValue, forKey: key)
                appliedCount += 1
            case .bool:
                if rawValue == "true" {
                    defaults.set(true, forKey: key)
                    appliedCount += 1
                } else if rawValue == "false" {
                    defaults.set(false, forKey: key)
                    appliedCount += 1
                }
            case .int:
                if let intVal = Int(rawValue) {
                    defaults.set(intVal, forKey: key)
                    appliedCount += 1
                }
            case .double:
                if let doubleVal = Double(rawValue), doubleVal.isFinite {
                    defaults.set(doubleVal, forKey: key)
                    appliedCount += 1
                }
            }
        }

        vaultService.reloadPreferencesFromDefaults()
        NotificationCenter.default.post(name: .editorPreferencesDidSync, object: nil)
        pendingImportBundle = nil
        pendingImportMerge = nil
        pendingImportRejectedKeys = []
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã áp dụng và đồng bộ trực tiếp \(appliedCount) cài đặt không chứa bí mật.",
            "Applied and live-reloaded \(appliedCount) validated non-secret preferences."
        )
    }

    private func readCurrentAllowlistedDefaultsMap() -> [String: String] {
        let defaults = UserDefaults.standard
        var map: [String: String] = [:]
        for (key, valueType) in CrossDeviceSyncCore.allowedKeyTypes {
            guard defaults.object(forKey: key) != nil else { continue }
            switch valueType {
            case .string:
                if let s = defaults.string(forKey: key) {
                    map[key] = s
                }
            case .bool:
                if let b = defaults.object(forKey: key) as? Bool {
                    map[key] = b ? "true" : "false"
                }
            case .int:
                if let i = defaults.object(forKey: key) as? Int {
                    map[key] = String(i)
                }
            case .double:
                if let d = defaults.object(forKey: key) as? Double, d.isFinite {
                    map[key] = String(d)
                }
            }
        }
        return map
    }

    private func readCandidateDefaultsMapForExport() -> [String: String] {
        var map = readCurrentAllowlistedDefaultsMap()
        let rep = UserDefaults.standard.dictionaryRepresentation()
        for (key, value) in rep where key.hasPrefix("3012.") {
            if map[key] != nil { continue }
            if let str = value as? String {
                map[key] = str
            } else if let num = value as? NSNumber {
                map[key] = num.stringValue
            }
        }
        return map
    }

    // MARK: - Shared UI Helpers

    private func severitySummaryPill(title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            Text("\(count)")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.15))
        .foregroundColor(color)
        .cornerRadius(6)
    }

    private func secretSeverityColor(_ severity: SecretSeverity) -> Color {
        switch severity {
        case .critical: return .red
        case .high: return .orange
        case .medium: return Color(red: 0.78, green: 0.54, blue: 0.0)
        }
    }

    private func vulnerabilitySeverityColor(_ severity: VulnerabilitySeverity) -> Color {
        switch severity {
        case .critical: return .red
        case .high: return .orange
        case .medium: return Color(red: 0.78, green: 0.54, blue: 0.0)
        case .low: return .blue
        case .unknown: return .secondary
        }
    }

    @ViewBuilder
    private func bannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(isError ? .red : .primary)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }
}
