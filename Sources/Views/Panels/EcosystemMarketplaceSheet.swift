import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

// MARK: - Redirect-Sanitized Bounded Ephemeral HTTP Client (#39, #40, #41)

private enum EcosystemHTTPError: LocalizedError {
    case invalidURL
    case responseTooLarge(Int)
    case httpStatus(Int, String)
    case nonHTTPResponse
    case blockedNonPublicPeer(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return L10n.tr("URL HTTPS công khai không hợp lệ hoặc bị chặn (SSRF).", "Invalid or blocked non-public HTTPS URL.")
        case .responseTooLarge(let limit):
            let kb = max(1, limit / 1024)
            return L10n.tr("Phản hồi vượt quá giới hạn \(kb) KB.", "Response exceeded \(kb) KB safety limit.")
        case .httpStatus(let code, let snippet):
            if snippet.isEmpty {
                return "HTTP \(code)"
            }
            return "HTTP \(code): \(snippet)"
        case .nonHTTPResponse:
            return L10n.tr("Phản hồi máy chủ không phải HTTP.", "Non-HTTP server response.")
        case .blockedNonPublicPeer(let target):
            return L10n.tr(
                "Đã chặn kết nối tới địa chỉ IP không công khai hoặc chưa xác minh (\(target)).",
                "Blocked connection to non-public or unverified peer IP (\(target))."
            )
        }
    }
}

private final class EcosystemRedirectSanitizerDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    private let initialSchemeLower: String
    private let initialHostLower: String
    private let initialPort: Int

    private let stateLock = NSLock()
    private var _didFinishMetrics = false
    private var _didConnectToNonPublicIP = false
    private var _blockedPeerIP: String?
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    init(initialScheme: String, initialHost: String, initialPort: Int) {
        self.initialSchemeLower = initialScheme.lowercased()
        self.initialHostLower = initialHost.lowercased()
        self.initialPort = initialPort
        super.init()
    }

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

    func waitForMetricsIfNeeded(timeoutNanoseconds: UInt64 = 500_000_000) async -> Bool {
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

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url,
              ecosystemIsSafePublicHTTPSURL(targetURL.absoluteString),
              let targetHostRaw = targetURL.host,
              !targetHostRaw.isEmpty else {
            completionHandler(nil)
            return
        }
        let targetPort = targetURL.port ?? 443
        guard Self.resolveAndValidatePublicHost(targetHostRaw, port: targetPort) else {
            completionHandler(nil)
            return
        }
        var sanitized = request
        let targetSchemeLower = targetURL.scheme?.lowercased() ?? ""
        let targetHostLower = targetHostRaw.lowercased()
        let prevSchemeLower = response.url?.scheme?.lowercased() ?? initialSchemeLower
        let prevHostLower = response.url?.host?.lowercased() ?? initialHostLower
        let prevPort = response.url?.port ?? 443
        if targetSchemeLower != initialSchemeLower
            || targetHostLower != initialHostLower
            || targetPort != initialPort
            || targetSchemeLower != prevSchemeLower
            || targetHostLower != prevHostLower
            || targetPort != prevPort {
            let sensitiveLower: Set<String> = [
                "authorization",
                "proxy-authorization",
                "cookie",
                "openai-organization",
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
            sanitized.setValue(nil, forHTTPHeaderField: "OpenAI-Organization")
            sanitized.setValue(nil, forHTTPHeaderField: "X-API-Key")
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
        recordMetricsPeerIPCheck(nonPublicIP: blockedIP)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if error != nil {
            drainMetricsWaiters()
        }
    }
}

private enum EcosystemHTTPClient {
    static let defaultMaxResponseBytes: Int = 2 * 1024 * 1024

    static func sendRequest(
        urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        maxResponseBytes: Int = EcosystemHTTPClient.defaultMaxResponseBytes,
        requestTimeout: TimeInterval = 20,
        resourceTimeout: TimeInterval = 45
    ) async throws -> (statusCode: Int, data: Data) {
        guard ecosystemIsSafePublicHTTPSURL(urlString),
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              let host = url.host,
              !host.isEmpty else {
            throw EcosystemHTTPError.invalidURL
        }

        let initialPort = url.port ?? 443
        let resolvedPublic = await Task.detached(priority: .userInitiated) {
            EcosystemRedirectSanitizerDelegate.resolveAndValidatePublicHost(host, port: initialPort)
        }.value
        try Task.checkCancellation()
        guard resolvedPublic else {
            throw EcosystemHTTPError.blockedNonPublicPeer(host)
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = max(5, requestTimeout)
        config.timeoutIntervalForResource = max(config.timeoutIntervalForRequest, resourceTimeout)
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil

        let delegate = EcosystemRedirectSanitizerDelegate(
            initialScheme: scheme,
            initialHost: host,
            initialPort: initialPort
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var completedNormally = false
        defer {
            if completedNormally {
                session.finishTasksAndInvalidate()
            } else {
                session.invalidateAndCancel()
            }
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("3012-Mobile-IDE/8.0", forHTTPHeaderField: "User-Agent")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let body {
            request.httpBody = body
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }

        let (asyncBytes, response) = try await session.bytes(for: request)
        if let finalURL = response.url?.absoluteString,
           !ecosystemIsSafePublicHTTPSURL(finalURL) {
            asyncBytes.task.cancel()
            throw EcosystemHTTPError.invalidURL
        }
        guard let http = response as? HTTPURLResponse else {
            asyncBytes.task.cancel()
            throw EcosystemHTTPError.nonHTTPResponse
        }
        if http.expectedContentLength > Int64(maxResponseBytes) {
            asyncBytes.task.cancel()
            throw EcosystemHTTPError.responseTooLarge(maxResponseBytes)
        }

        var buffer = Data()
        buffer.reserveCapacity(min(maxResponseBytes, 65_536))
        for try await byte in asyncBytes {
            if Task.isCancelled {
                asyncBytes.task.cancel()
                throw CancellationError()
            }
            if buffer.count >= maxResponseBytes {
                asyncBytes.task.cancel()
                throw EcosystemHTTPError.responseTooLarge(maxResponseBytes)
            }
            buffer.append(byte)
        }

        try Task.checkCancellation()
        let metricsVerified = await delegate.waitForMetricsIfNeeded()
        if !metricsVerified || delegate.didConnectToNonPublicIP {
            let blockedTarget = delegate.blockedPeerIP ?? host
            throw EcosystemHTTPError.blockedNonPublicPeer(blockedTarget)
        }

        guard (200...299).contains(http.statusCode) else {
            let preview = String(data: buffer.prefix(180), encoding: .utf8)?
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw EcosystemHTTPError.httpStatus(http.statusCode, preview)
        }

        completedNormally = true
        return (http.statusCode, buffer)
    }
}

// MARK: - Non-Actor Atomic Filesystem & Workspace Scanner (#41, #42)

private struct ShowcaseScanResult: Sendable {
    let files: [(relativePath: String, lineCount: Int)]
    let truncated: Bool
}

private enum EcosystemWorkspaceHelper {
    static let maxShowcaseFiles: Int = 600
    static let maxShowcaseVisitedEntries: Int = 5_000
    static let maxShowcaseFileBytes: Int = 512 * 1024

    static let extraIgnoredDirs: Set<String> = [
        ".ds_store", "__macosx", ".next", ".nuxt", ".cache", ".gradle", ".theos", "__pycache__"
    ]

    static let binaryExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "exe", "dll", "wasm", "bin", "class", "pyc",
        "dmg", "pkg", "p12", "pfx", "cer", "crt", "der", "p8", "key", "mobileprovision",
        "provisionprofile", "keystore", "jks"
    ]

    static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    static func isNonSymlinkDirectory(atPath path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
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

    /// Atomic symlink-proof regular-file reader using `Darwin.open(O_RDONLY | O_NOFOLLOW | O_NONBLOCK)` + `fstat`.
    static func countLinesAtomically(at url: URL, maxBytes: Int) -> Int? {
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
              data.count <= maxBytes,
              !data.contains(0) else {
            return nil
        }

        if data.isEmpty {
            return 0
        }
        var newlineCount = 0
        for byte in data where byte == 0x0A {
            newlineCount += 1
        }
        if data.last == 0x0A {
            return newlineCount
        }
        return newlineCount + 1
    }

    /// Atomic symlink-proof existing UTF-8 file reader for Checkpoint preparation (`O_NOFOLLOW | O_NONBLOCK`).
    /// Returns `nil` ONLY when the file does not exist (`ENOENT`); throws on symlinks (`ELOOP`), non-regular files,
    /// oversized files, binary payloads, or invalid UTF-8.
    static func readExistingUTF8TextAtomically(at url: URL, maxBytes: Int = 2 * 1024 * 1024) throws -> String? {
        guard maxBytes > 0 && maxBytes < Int.max else {
            throw ProjectAgentFailure.limit("Invalid file size bound")
        }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return nil
            }
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            Darwin.close(fd)
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }
        guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            Darwin.close(fd)
            throw ProjectAgentFailure.invalidPath(url.lastPathComponent)
        }
        guard st.st_size >= 0 && st.st_size <= Int64(maxBytes) else {
            Darwin.close(fd)
            throw ProjectAgentFailure.limit("Text file exceeds 2 MiB: \(url.lastPathComponent)")
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes,
              !data.contains(0),
              let text = String(data: data, encoding: .utf8) else {
            throw ProjectAgentFailure.limit("Text file exceeds 2 MiB or is binary: \(url.lastPathComponent)")
        }
        return text
    }

    static func validateParentDirectoriesExistAsNonSymlinkDirs(
        forRelativePath relativePath: String,
        under root: URL
    ) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return true }
        var current = root
        for idx in 0..<(components.count - 1) {
            current = current.appendingPathComponent(String(components[idx]))
            if isSymbolicLinkViaLstat(current.path) {
                return false
            }
            if FileManager.default.fileExists(atPath: current.path)
                && !isNonSymlinkDirectory(atPath: current.path) {
                return false
            }
        }
        return true
    }

    static func scanWorkspaceForShowcase(root: URL, rootCanon: String) -> ShowcaseScanResult {
        let fm = FileManager.default
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return ShowcaseScanResult(files: [], truncated: false)
        }

        var collected: [(relativePath: String, lineCount: Int)] = []
        var visited = 0
        var truncated = false

        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            if collected.count >= maxShowcaseFiles || visited >= maxShowcaseVisitedEntries {
                truncated = true
                break
            }
            visited += 1

            // Never call skipDescendants() on a symbolic link (Darwin enumerator skips the parent directory).
            if isSymbolicLinkViaLstat(url.path) {
                continue
            }

            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            let isRealDir = isNonSymlinkDirectory(atPath: url.path)
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isDir = isRealDir || (vals?.isDirectory ?? false)

            if ShowcaseCardCore.ignoredShowcaseComponents.contains(lowerName)
                || extraIgnoredDirs.contains(lowerName)
                || lowerName.hasPrefix(".env") {
                if isRealDir {
                    enumerator.skipDescendants()
                }
                continue
            }
            if vals?.isSymbolicLink == true {
                continue
            }
            if isDir { continue }

            let ext = url.pathExtension.lowercased()
            if binaryExtensions.contains(ext) {
                continue
            }

            let fileCanon = WorkspaceManager.canonicalPath(url)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            guard ShowcaseCardCore.isAllowedShowcaseRelativePath(rel),
                  !hasSymlinkInRelativeChain(rel, under: root) else {
                continue
            }

            if let lines = countLinesAtomically(at: url, maxBytes: maxShowcaseFileBytes) {
                collected.append((relativePath: rel, lineCount: lines))
            }
        }

        return ShowcaseScanResult(files: collected, truncated: truncated)
    }
}

// MARK: - iOS 15 CoreGraphics 1200x630 Showcase Card Renderer (#42)

private enum ShowcaseCardImageRenderer {
    private static let barPaletteHexes: [String] = [
        "#38BDF8", "#A78BFA", "#34D399", "#FBBF24", "#FB7185", "#94A3B8"
    ]

    /// Renders a crisp 1200x630 OpenGraph PNG card using iOS 15.0+ `UIGraphicsImageRenderer`.
    /// Must be invoked off-body and cached in `@State`.
    static func renderCardImage(
        stats: ProjectShowcaseStats,
        versionTag: String,
        tagline: String,
        accentHex: String
    ) -> UIImage {
        let canvasSize = CGSize(width: 600, height: 315)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0 // 600x315 @2x = exact 1200x630 PNG
        format.opaque = true

        let accentColor = UIColor(hexString: CommunityMarketplaceCore.isValidHexColor(accentHex) ? accentHex : "#38BDF8")
        let cleanVersion = versionTag.trimmingCharacters(in: .whitespacesAndNewlines)
        let versionLabel = cleanVersion.isEmpty ? "v1.0.0" : String(cleanVersion.prefix(24))
        let cleanTagline = tagline.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTagline = cleanTagline.isEmpty
            ? "Built & shipped natively from 3012 Mobile IDE."
            : cleanTagline

        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let bounds = CGRect(origin: .zero, size: canvasSize)

            // 1. Deep gradient backdrop
            let bgColors = [
                UIColor(hexString: "#090D1A").cgColor,
                UIColor(hexString: "#111B33").cgColor,
                UIColor(hexString: "#0B1325").cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0.0, 0.55, 1.0]) {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: canvasSize.width, y: canvasSize.height),
                    options: []
                )
            }

            // Accent ambient glow in upper right
            cg.saveGState()
            let glowColors = [
                accentColor.withAlphaComponent(0.28).cgColor,
                accentColor.withAlphaComponent(0.0).cgColor
            ] as CFArray
            if let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 1]) {
                cg.drawRadialGradient(
                    glow,
                    startCenter: CGPoint(x: 520, y: 45),
                    startRadius: 8,
                    endCenter: CGPoint(x: 520, y: 45),
                    endRadius: 210,
                    options: []
                )
            }
            cg.restoreGState()

            // 2. Inner glass card container
            let cardRect = bounds.insetBy(dx: 18, dy: 16)
            let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 16)
            UIColor(hexString: "#0F172A").withAlphaComponent(0.84).setFill()
            cardPath.fill()
            UIColor.white.withAlphaComponent(0.14).setStroke()
            cardPath.lineWidth = 1.0
            cardPath.stroke()

            let padX: CGFloat = cardRect.minX + 24
            let contentWidth: CGFloat = cardRect.width - 48

            // 3. Top badge row
            let brandAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 10.5, weight: .bold),
                .foregroundColor: accentColor
            ]
            let brandText = "3012 MOBILE IDE • SHOWCASE" as NSString
            let brandSize = brandText.size(withAttributes: brandAttrs)
            let brandPill = CGRect(x: padX, y: cardRect.minY + 18, width: brandSize.width + 18, height: 22)
            accentColor.withAlphaComponent(0.16).setFill()
            UIBezierPath(roundedRect: brandPill, cornerRadius: 11).fill()
            brandText.draw(at: CGPoint(x: brandPill.minX + 9, y: brandPill.minY + (22 - brandSize.height) / 2), withAttributes: brandAttrs)

            let verAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: UIColor(hexString: "#E2E8F0")
            ]
            let verText = versionLabel as NSString
            let verSize = verText.size(withAttributes: verAttrs)
            let verPill = CGRect(x: cardRect.maxX - 24 - (verSize.width + 18), y: cardRect.minY + 18, width: verSize.width + 18, height: 22)
            UIColor.white.withAlphaComponent(0.10).setFill()
            UIBezierPath(roundedRect: verPill, cornerRadius: 11).fill()
            verText.draw(at: CGPoint(x: verPill.minX + 9, y: verPill.minY + (22 - verSize.height) / 2), withAttributes: verAttrs)

            // 4. Project title & tagline
            let titlePara = NSMutableParagraphStyle()
            titlePara.lineBreakMode = .byTruncatingTail
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 26, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: titlePara
            ]
            (stats.projectName as NSString).draw(
                in: CGRect(x: padX, y: cardRect.minY + 50, width: contentWidth, height: 34),
                withAttributes: titleAttrs
            )

            let tagPara = NSMutableParagraphStyle()
            tagPara.lineBreakMode = .byTruncatingTail
            let tagAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 13, weight: .regular),
                .foregroundColor: UIColor(hexString: "#CBD5E1"),
                .paragraphStyle: tagPara
            ]
            (resolvedTagline as NSString).draw(
                in: CGRect(x: padX, y: cardRect.minY + 86, width: contentWidth, height: 34),
                withAttributes: tagAttrs
            )

            // 5. Key metric pills
            let metrics: [(label: String, value: String)] = [
                ("FILES", "\(stats.totalFiles)"),
                ("LINES", formatLinesCompact(stats.totalLines)),
                ("STACK", "\(stats.languages.count)")
            ]
            let pillGap: CGFloat = 10
            let pillWidth: CGFloat = (contentWidth - pillGap * 2) / 3.0
            let pillY: CGFloat = cardRect.minY + 128

            for (idx, metric) in metrics.enumerated() {
                let rect = CGRect(x: padX + CGFloat(idx) * (pillWidth + pillGap), y: pillY, width: pillWidth, height: 48)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 10)
                UIColor.white.withAlphaComponent(0.06).setFill()
                path.fill()
                UIColor.white.withAlphaComponent(0.10).setStroke()
                path.lineWidth = 0.75
                path.stroke()

                let lblAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
                    .foregroundColor: UIColor(hexString: "#94A3B8")
                ]
                let valAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: 17, weight: .bold),
                    .foregroundColor: UIColor.white
                ]
                (metric.label as NSString).draw(at: CGPoint(x: rect.minX + 12, y: rect.minY + 7), withAttributes: lblAttrs)
                (metric.value as NSString).draw(at: CGPoint(x: rect.minX + 12, y: rect.minY + 21), withAttributes: valAttrs)
            }

            // 6. Language proportion bar + legend
            let barY: CGFloat = cardRect.minY + 190
            let barRect = CGRect(x: padX, y: barY, width: contentWidth, height: 10)
            let barClip = UIBezierPath(roundedRect: barRect, cornerRadius: 5)
            cg.saveGState()
            barClip.addClip()
            UIColor.white.withAlphaComponent(0.08).setFill()
            cg.fill(barRect)

            let topLangs = Array(stats.languages.prefix(5))
            let stretchesFinalSegment = stats.languages.count <= 5
            var xCursor = barRect.minX
            for (idx, lang) in topLangs.enumerated() {
                let frac = CGFloat(min(100.0, max(0.0, lang.percentage)) / 100.0)
                let remainingW = max(0, barRect.maxX - xCursor)
                let segW: CGFloat
                if stretchesFinalSegment && idx == topLangs.count - 1 {
                    segW = remainingW
                } else {
                    segW = min(remainingW, max(2, barRect.width * frac))
                }
                if segW <= 0 { break }
                let segRect = CGRect(x: xCursor, y: barRect.minY, width: segW, height: barRect.height)
                let hex = barPaletteHexes[idx % barPaletteHexes.count]
                UIColor(hexString: hex).setFill()
                cg.fill(segRect)
                xCursor += segW
            }
            cg.restoreGState()

            var legendX = padX
            let legendY = barY + 18
            let legendAttrsBase: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: UIColor(hexString: "#E2E8F0")
            ]
            for (idx, lang) in topLangs.enumerated() {
                let text = "\(lang.language) \(String(format: "%.0f", lang.percentage))%" as NSString
                let size = text.size(withAttributes: legendAttrsBase)
                if legendX + 12 + size.width > cardRect.maxX - 24 { break }
                let dotRect = CGRect(x: legendX, y: legendY + 3, width: 7, height: 7)
                UIColor(hexString: barPaletteHexes[idx % barPaletteHexes.count]).setFill()
                UIBezierPath(ovalIn: dotRect).fill()
                text.draw(at: CGPoint(x: legendX + 11, y: legendY), withAttributes: legendAttrsBase)
                legendX += 24 + size.width
            }

            // 7. Footer bar
            let footerY = cardRect.maxY - 28
            UIColor.white.withAlphaComponent(0.10).setFill()
            cg.fill(CGRect(x: padX, y: footerY - 8, width: contentWidth, height: 0.75))

            let modulesPreview = stats.topLevelEntries.prefix(4).joined(separator: " • ")
            let leftFooter = (modulesPreview.isEmpty ? "Open-Core Mobile Workspace" : modulesPreview) as NSString
            let footerAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 10, weight: .medium),
                .foregroundColor: UIColor(hexString: "#94A3B8"),
                .paragraphStyle: titlePara
            ]
            leftFooter.draw(
                in: CGRect(x: padX, y: footerY, width: contentWidth * 0.68, height: 16),
                withAttributes: footerAttrs
            )

            let rightFooter = "3012 IDE • iOS" as NSString
            let rightAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 10, weight: .bold),
                .foregroundColor: accentColor
            ]
            let rSize = rightFooter.size(withAttributes: rightAttrs)
            rightFooter.draw(at: CGPoint(x: cardRect.maxX - 24 - rSize.width, y: footerY), withAttributes: rightAttrs)
        }
    }

    private static func formatLinesCompact(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if value >= 1_000 {
            return String(format: "%.1fK", Double(value) / 1_000.0)
        }
        return "\(value)"
    }
}

// MARK: - Domain 8 Studio Sheet (#39-#42)

private struct PendingSandboxProvision: Equatable {
    let brokerURL: String
    let template: SandboxTemplateKind
    let region: String
    let ttlMinutes: Int
}

private struct PendingSandboxDestroy: Equatable {
    let brokerURL: String
    let session: CloudSandboxSession
}

private struct PendingMarketplaceFile: Equatable, Sendable {
    let relativePath: String
    let content: String
}

private enum PendingMarketplaceSuccessAction: Equatable {
    case skill(slashCommand: String, title: String, instruction: String, relativePath: String)
    case template(fileCount: Int, folderName: String)
}

private struct PendingMarketplaceOverwrite: Equatable {
    let itemName: String
    let files: [PendingMarketplaceFile]
    let checkpointLabel: String
    let folderToVerify: String
    let expectedRootCanon: String
    let collidingPaths: [String]
    let successAction: PendingMarketplaceSuccessAction
}

private enum EcosystemConfirmAlert: Equatable {
    case provisionSandbox(PendingSandboxProvision)
    case destroySandbox(PendingSandboxDestroy)
    case overwriteMarketplaceFiles(PendingMarketplaceOverwrite)

    var title: String {
        switch self {
        case .provisionSandbox:
            return L10n.tr("Khởi tạo Cloud Linux Sandbox?", "Provision Cloud Linux Sandbox?")
        case .destroySandbox:
            return L10n.tr("Hủy phiên Cloud Sandbox?", "Destroy Cloud Sandbox?")
        case .overwriteMarketplaceFiles:
            return L10n.tr("Ghi đè tệp đã tồn tại?", "Overwrite Existing Files?")
        }
    }

    var message: String {
        switch self {
        case .provisionSandbox(let bound):
            let host = URL(string: bound.brokerURL)?.host ?? bound.brokerURL
            return L10n.tr(
                "Gửi yêu cầu tạo phiên \(bound.template.displayName) tại vùng \(bound.region) (TTL \(bound.ttlMinutes) phút) tới broker \(host).",
                "Send a request to provision a \(bound.template.displayName) sandbox in region \(bound.region) (TTL \(bound.ttlMinutes)m) on broker \(host)."
            )
        case .destroySandbox(let bound):
            let host = URL(string: bound.brokerURL)?.host ?? bound.brokerURL
            return L10n.tr(
                "Phiên \(bound.session.id) sẽ bị chấm dứt và giải phóng trên máy chủ broker \(host).",
                "Sandbox \(bound.session.id) will be terminated on broker \(host)."
            )
        case .overwriteMarketplaceFiles(let pending):
            let previewLimit = 5
            let listed = pending.collidingPaths.prefix(previewLimit).joined(separator: "\n")
            let extraCount = pending.collidingPaths.count - previewLimit
            let suffix = extraCount > 0
                ? "\n" + L10n.tr("... và \(extraCount) tệp khác.", "... and \(extraCount) more file(s).")
                : ""
            return L10n.tr(
                "Cài đặt '\(pending.itemName)' sẽ ghi đè \(pending.collidingPaths.count) tệp hiện có trong workspace (có tạo Checkpoint để hoàn tác):\n\(listed)\(suffix)",
                "Installing '\(pending.itemName)' will overwrite \(pending.collidingPaths.count) existing workspace file(s) (an atomic Checkpoint will be created for undo):\n\(listed)\(suffix)"
            )
        }
    }
}

public struct EcosystemMarketplaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var workspace: WorkspaceManager
    @ObservedObject private var aiService: AIAgentService
    @ObservedObject private var projectAgent: ProjectAgentService
    private let injectedPreferences: EditorPreferences?

    private static let maxPreviewChars = 24_000

    // Keychain accounts (STRICTLY secrets ONLY)
    private static let gatewayKeychainKey = "ecosystem.aigateway.apikey.v1"
    private static let sandboxKeychainKey = "ecosystem.cloudsandbox.token.v1"

    // Non-secret UserDefaults keys (ZERO secrets ever written here)
    private static let gatewayConfigDefaultsKey = "3012.ecosystem.aigateway.config.v1"
    private static let gatewayLinkedProfileDefaultsKey = "3012.ecosystem.aigateway.linkedProfileID.v1"
    private static let sandboxBrokerURLDefaultsKey = "3012.ecosystem.cloudsandbox.brokerURL.v1"
    private static let sandboxRegionDefaultsKey = "3012.ecosystem.cloudsandbox.region.v1"
    private static let sandboxTTLDefaultsKey = "3012.ecosystem.cloudsandbox.ttl.v1"
    private static let sandboxTemplateDefaultsKey = "3012.ecosystem.cloudsandbox.template.v1"
    private static let marketplaceRemoteURLDefaultsKey = "3012.ecosystem.marketplace.remoteURL.v1"

    private enum EcosystemTab: Int, CaseIterable {
        case aiGateway = 0
        case cloudLinux = 1
        case marketplace = 2
        case showcase = 3
    }

    @State private var selectedTab: EcosystemTab
    @State private var customAccentHex: String
    @State private var actionNotice: String? = nil
    @State private var errorNotice: String? = nil

    // Tab 0 — AI Gateway (#39)
    @State private var gatewayDisplayName: String = "Custom AI Gateway"
    @State private var gatewayBaseURL: String = ""
    @State private var gatewayDefaultModel: String = ""
    @State private var gatewayOrgID: String = ""
    @State private var gatewayAPIKeyDraft: String = ""
    @State private var hasStoredGatewayKey: Bool = false
    @State private var isCheckingGateway: Bool = false
    @State private var gatewayQuota: AIGatewayQuotaSnapshot? = nil
    @State private var gatewayModels: [String] = []
    @State private var gatewayFetchTask: Task<Void, Never>? = nil
    @State private var gatewayFetchRunID: UInt64 = 0

    // Tab 1 — Cloud Linux Sandbox (#40)
    @State private var sandboxBrokerURL: String = ""
    @State private var sessionsBrokerURL: String = ""
    @State private var sandboxTokenDraft: String = ""
    @State private var hasStoredSandboxToken: Bool = false
    @State private var selectedSandboxTemplate: SandboxTemplateKind = .ubuntuFull
    @State private var sandboxRegion: String = "us-east"
    @State private var sandboxTTLMinutes: Int = 60
    @State private var sandboxSessions: [CloudSandboxSession] = []
    @State private var selectedSandboxID: String? = nil
    @State private var sandboxCommand: String = "uname -a && pwd"
    @State private var sandboxExecTimeout: Int = 30
    @State private var lastExecResult: CloudSandboxExecResult? = nil
    @State private var isRunningSandboxOp: Bool = false
    @State private var activeAlert: EcosystemConfirmAlert? = nil
    @State private var sandboxOpTask: Task<Void, Never>? = nil
    @State private var sandboxOpRunID: UInt64 = 0

    // Tab 2 — Community Marketplace (#41)
    @State private var selectedMarketplaceFilter: MarketplaceItemKind? = nil
    @State private var marketplaceQuery: String = ""
    @State private var remoteCatalogURL: String = ""
    @State private var remoteCatalogItems: [MarketplaceCatalogItem] = []
    @State private var isFetchingCatalog: Bool = false
    @State private var isInstallingItem: Bool = false
    @State private var expandedMarketplaceID: String? = nil
    @State private var templateFolderDrafts: [String: String] = [:]
    @State private var marketplaceFetchTask: Task<Void, Never>? = nil
    @State private var marketplaceFetchRunID: UInt64 = 0
    @State private var marketplaceInstallTask: Task<Void, Never>? = nil
    @State private var marketplaceInstallRunID: UInt64 = 0

    // Tab 3 — Project Showcase & Changelog (#42)
    @State private var showcaseStats: ProjectShowcaseStats = ProjectShowcaseStats(
        projectName: "Workspace",
        totalFiles: 0,
        totalLines: 0,
        languages: [],
        topLevelEntries: [],
        highlights: []
    )
    @State private var showcaseMermaid: String = ""
    @State private var showcaseVersionTag: String = "v1.0.0"
    @State private var showcaseTagline: String = ""
    @State private var selectedShowcaseStyle: ShowcasePostStyle = .githubReadme
    @State private var showcaseTruncated: Bool = false
    @State private var isScanningShowcase: Bool = false
    @State private var hasScannedShowcase: Bool = false
    @State private var renderedShowcaseImage: UIImage? = nil
    @State private var showcaseScanTask: Task<Void, Never>? = nil
    @State private var showcaseScanRunID: UInt64 = 0

    @MainActor
    public init(
        workspace: WorkspaceManager,
        aiService: AIAgentService,
        projectAgent: ProjectAgentService,
        initialTab: Int = 0,
        preferences: EditorPreferences? = nil
    ) {
        self.workspace = workspace
        self.aiService = aiService
        self.projectAgent = projectAgent
        self.injectedPreferences = preferences
        let initialAccent = preferences?.customAccentHex
            ?? (UserDefaults.standard.string(forKey: "3012.customAccentHex") ?? "")
        self._customAccentHex = State(initialValue: initialAccent)
        self._selectedTab = State(initialValue: EcosystemTab(rawValue: initialTab) ?? .aiGateway)
    }

    private var activeAccentHex: String {
        if CommunityMarketplaceCore.isValidHexColor(customAccentHex) {
            return customAccentHex
        }
        if let injected = injectedPreferences,
           CommunityMarketplaceCore.isValidHexColor(injected.activePalette.accent) {
            return injected.activePalette.accent
        }
        return "#38BDF8"
    }

    private func applyCustomAccentHex(_ hex: String) {
        customAccentHex = hex
        if let injected = injectedPreferences {
            injected.customAccentHex = hex
        } else {
            UserDefaults.standard.set(hex, forKey: "3012.customAccentHex")
            NotificationCenter.default.post(name: .editorPreferencesDidSync, object: nil)
        }
        if hasScannedShowcase {
            refreshCachedShowcaseCardImage()
        }
    }

    private var isAlertPresented: Binding<Bool> {
        Binding(
            get: { activeAlert != nil },
            set: { presented in
                if !presented {
                    activeAlert = nil
                }
            }
        )
    }

    private func boundedPreview(_ text: String) -> String {
        guard text.count > EcosystemMarketplaceSheet.maxPreviewChars else { return text }
        let omitted = text.count - EcosystemMarketplaceSheet.maxPreviewChars
        return String(text.prefix(EcosystemMarketplaceSheet.maxPreviewChars))
            + "\n\n... [+\(omitted) chars truncated in preview — Copy exports full text]"
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                Picker("Ecosystem Tab", selection: $selectedTab) {
                    Text(L10n.tr("AI Gateway", "AI Gateway")).tag(EcosystemTab.aiGateway)
                    Text(L10n.tr("Cloud Linux", "Cloud Linux")).tag(EcosystemTab.cloudLinux)
                    Text(L10n.tr("Chợ cộng đồng", "Marketplace")).tag(EcosystemTab.marketplace)
                    Text(L10n.tr("Showcase", "Showcase")).tag(EcosystemTab.showcase)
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
                case .aiGateway:
                    aiGatewayTab
                case .cloudLinux:
                    cloudSandboxTab
                case .marketplace:
                    marketplaceTab
                case .showcase:
                    showcaseTab
                }
            }
            .navigationTitle(L10n.tr("Hệ sinh thái Open-Core 3012", "3012 Open-Core Ecosystem"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                loadPersistedNonSecretConfigs()
                if selectedTab == .showcase && !hasScannedShowcase {
                    triggerWorkspaceShowcaseScan()
                }
            }
            .onChange(of: selectedTab) { newTab in
                if newTab == .showcase && !hasScannedShowcase {
                    triggerWorkspaceShowcaseScan()
                }
            }
            .onChange(of: workspace.rootURL) { _ in
                handleWorkspaceChanged()
            }
            .onChange(of: gatewayBaseURL) { _ in
                gatewayFetchTask?.cancel()
                gatewayFetchTask = nil
                gatewayFetchRunID &+= 1
                isCheckingGateway = false
                gatewayQuota = nil
                gatewayModels = []
            }
            .onChange(of: sandboxBrokerURL) { newBroker in
                let trimmed = newBroker.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sessionsBrokerURL.isEmpty && trimmed != sessionsBrokerURL {
                    sandboxOpTask?.cancel()
                    sandboxOpTask = nil
                    sandboxOpRunID &+= 1
                    isRunningSandboxOp = false
                    sandboxSessions = []
                    selectedSandboxID = nil
                    lastExecResult = nil
                    sessionsBrokerURL = ""
                    if case .provisionSandbox = activeAlert {
                        activeAlert = nil
                    } else if case .destroySandbox = activeAlert {
                        activeAlert = nil
                    }
                }
            }
            .onDisappear {
                cancelAllBackgroundTasks()
            }
            .alert(
                activeAlert?.title ?? "",
                isPresented: isAlertPresented,
                presenting: activeAlert
            ) { alert in
                switch alert {
                case .provisionSandbox(let bound):
                    Button(L10n.tr("Khởi tạo", "Provision")) {
                        provisionSandbox(bound)
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}

                case .destroySandbox(let bound):
                    Button(L10n.tr("Xóa phiên", "Destroy"), role: .destructive) {
                        destroySandbox(bound)
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}

                case .overwriteMarketplaceFiles(let pending):
                    Button(L10n.tr("Ghi đè & Cài đặt", "Overwrite & Install"), role: .destructive) {
                        confirmPendingMarketplaceOverwrite(pending)
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                }
            } message: { alert in
                Text(alert.message)
            }
        }
    }

    // MARK: - Tab 0: Custom AI Gateway Connector (#39)

    private var aiGatewayTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                openCoreInfoCard(
                    icon: "lock.shield.fill",
                    title: L10n.tr("Connector AI Gateway Tự Chủ (Open-Core)", "Self-Hostable Open-Core AI Gateway"),
                    detail: L10n.tr(
                        "Không gắn cứng API key hay server riêng. Kết nối tới bất kỳ OpenAI-compatible AI Gateway HTTPS công khai nào (LiteLLM, One-API, Cloudflare AI Gateway, proxy riêng). API Key chỉ lưu trong iOS Keychain.",
                        "Zero hardcoded keys or private backends. Connect any self-hosted or public HTTPS OpenAI-compatible AI Gateway. API keys are stored strictly in iOS Keychain."
                    )
                )

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L10n.tr("Cấu hình Gateway", "Gateway Configuration"), icon: "network")

                    labeledTextField(
                        title: L10n.tr("Tên hiển thị", "Display Name"),
                        placeholder: "Custom AI Gateway",
                        text: $gatewayDisplayName
                    )

                    labeledTextField(
                        title: L10n.tr("Base URL (HTTPS công khai)", "Base URL (Public HTTPS)"),
                        placeholder: "https://gateway.yourdomain.com",
                        text: $gatewayBaseURL,
                        isMonospaced: true,
                        keyboardType: .URL
                    )

                    if let normalized = AIGatewayConnectorCore.chatCompletionsURL(fromBaseURL: gatewayBaseURL) {
                        Text(L10n.tr("Endpoint Chat: ", "Chat Endpoint: ") + normalized)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.green)
                            .lineLimit(2)
                    } else if !gatewayBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(L10n.tr("Cần URL HTTPS công khai hợp lệ (chặn HTTP/localhost/IP nội bộ).", "Requires a valid public HTTPS URL (HTTP/localhost/private IPs blocked)."))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.orange)
                    }

                    labeledTextField(
                        title: L10n.tr("Model mặc định", "Default Model"),
                        placeholder: "gpt-4o-mini",
                        text: $gatewayDefaultModel,
                        isMonospaced: true
                    )

                    labeledTextField(
                        title: L10n.tr("Organization ID (tùy chọn — cho kiểm tra Quota/Models)", "Organization ID (Optional — Quota/Models probes)"),
                        placeholder: "org-...",
                        text: $gatewayOrgID,
                        isMonospaced: true
                    )

                    Divider()

                    HStack {
                        Text(L10n.tr("API Key (Keychain)", "API Key (Keychain)"))
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        statusBadge(
                            text: hasStoredGatewayKey
                                ? L10n.tr("Đã lưu Keychain", "Saved in Keychain")
                                : L10n.tr("Chưa lưu Key", "Not Saved"),
                            color: hasStoredGatewayKey ? .green : .secondary
                        )
                    }

                    SecureField(L10n.tr("Nhập Bearer API Key...", "Enter Bearer API Key..."), text: $gatewayAPIKeyDraft)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(9)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)

                    HStack(spacing: 8) {
                        Button {
                            saveGatewayKeyAndConfig()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "key.fill")
                                Text(L10n.tr("Lưu Key", "Save Key"))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)

                        Button(role: .destructive) {
                            clearGatewayKey()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "trash")
                                Text(L10n.tr("Xóa Key", "Clear Key"))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.vertical, 8)
                            .padding(.horizontal, 12)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!hasStoredGatewayKey && gatewayAPIKeyDraft.isEmpty)
                    }

                    HStack(spacing: 8) {
                        Button {
                            checkGatewayQuotaAndModels()
                        } label: {
                            HStack(spacing: 6) {
                                if isCheckingGateway {
                                    ProgressView()
                                        .scaleEffect(0.8)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(L10n.tr("Kiểm tra Quota & Models", "Check Quota & Models"))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isCheckingGateway)

                        Button {
                            applyGatewayToAIAgent()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                Text(L10n.tr("Áp dụng vào AI Agent", "Apply to AI Agent"))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .font(.system(size: 12.5, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if let quota = gatewayQuota {
                    gatewayQuotaCard(quota)
                }

                if !gatewayModels.isEmpty {
                    gatewayModelsCard
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func gatewayQuotaCard(_ quota: AIGatewayQuotaSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionHeader(L10n.tr("Hạn mức Gateway", "Gateway Quota"), icon: "chart.bar.fill")
                Spacer()
                statusBadge(text: quota.planName, color: .blue)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.2))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(quota.usagePercent > 85 ? Color.orange : Color.accentColor)
                        .frame(width: max(0, geo.size.width * CGFloat(quota.usagePercent / 100.0)))
                }
            }
            .frame(height: 9)

            HStack {
                Text(String(format: "%.1f%%", quota.usagePercent))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                Spacer()
                Text(String(format: "%.2f / %.2f credits", quota.usedCredits, quota.totalCredits))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 12) {
                metricMiniPill(
                    label: L10n.tr("Còn lại", "Remaining"),
                    value: String(format: "%.2f", quota.remainingCredits)
                )
                metricMiniPill(
                    label: L10n.tr("Tokens hôm nay", "Tokens Today"),
                    value: "\(quota.usedTokensToday)"
                )
            }

            if let reset = quota.resetAtISO8601 {
                Text(L10n.tr("Đặt lại: ", "Resets: ") + reset)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private var gatewayModelsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(L10n.tr("Models khả dụng (\(gatewayModels.count))", "Available Models (\(gatewayModels.count))"), icon: "square.stack.3d.up")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(gatewayModels.prefix(40), id: \.self) { modelID in
                        let isSelected = gatewayDefaultModel == modelID
                        Button {
                            gatewayDefaultModel = modelID
                            persistGatewayNonSecretConfig()
                            actionNotice = L10n.tr("Đã chọn model \(modelID).", "Selected model \(modelID).")
                        } label: {
                            Text(modelID)
                                .font(.system(size: 11.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isSelected ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                                .foregroundColor(isSelected ? .white : .primary)
                                .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Tab 1: Instant Cloud Linux Sandbox Connector (#40)

    private var cloudSandboxTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                openCoreInfoCard(
                    icon: "server.rack",
                    title: L10n.tr("Cloud Linux Sandbox Tự Chủ", "Self-Hosted Cloud Linux Sandbox"),
                    detail: L10n.tr(
                        "Kết nối tới Sandbox Broker HTTPS mở của riêng bạn (Fly Machines, Docker/Firecracker broker, hoặc VPS API) để tạo máy Linux dùng ngay, chạy lệnh /exec và lấy SSH/HTTPS preview.",
                        "Connect your own open-source HTTPS Sandbox Broker to provision ephemeral Linux dev containers, run remote /exec commands, and retrieve SSH & preview URLs."
                    )
                )

                // Broker Auth Card
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L10n.tr("Kết nối Sandbox Broker", "Sandbox Broker Connection"), icon: "link")

                    labeledTextField(
                        title: L10n.tr("Broker URL (HTTPS công khai)", "Broker URL (Public HTTPS)"),
                        placeholder: "https://sandbox-broker.yourdomain.com",
                        text: $sandboxBrokerURL,
                        isMonospaced: true,
                        keyboardType: .URL
                    )

                    HStack {
                        Text(L10n.tr("Bearer Token (Keychain)", "Bearer Token (Keychain)"))
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        statusBadge(
                            text: hasStoredSandboxToken
                                ? L10n.tr("Đã lưu Keychain", "Saved in Keychain")
                                : L10n.tr("Chưa lưu Token", "Not Saved"),
                            color: hasStoredSandboxToken ? .green : .secondary
                        )
                    }

                    SecureField(L10n.tr("Nhập Broker Bearer Token...", "Enter Broker Bearer Token..."), text: $sandboxTokenDraft)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(9)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)

                    HStack(spacing: 8) {
                        Button {
                            saveSandboxTokenAndConfig()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "key.fill")
                                Text(L10n.tr("Lưu Token", "Save Token"))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)

                        Button(role: .destructive) {
                            clearSandboxToken()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "trash")
                                Text(L10n.tr("Xóa", "Clear"))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.vertical, 8)
                            .padding(.horizontal, 12)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!hasStoredSandboxToken && sandboxTokenDraft.isEmpty)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Provisioning Card
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L10n.tr("Tạo phiên Linux mới", "Provision Linux Sandbox"), icon: "plus.circle.fill")

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(SandboxTemplateKind.allCases) { tpl in
                                let active = selectedSandboxTemplate == tpl
                                Button {
                                    selectedSandboxTemplate = tpl
                                    persistSandboxNonSecretConfig()
                                } label: {
                                    Text(tpl.displayName)
                                        .font(.system(size: 12, weight: active ? .bold : .medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(active ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                                        .foregroundColor(active ? .white : .primary)
                                        .cornerRadius(8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Text(selectedSandboxTemplate.toolchainSummary)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Vùng (Region)", "Region"))
                                .font(.system(size: 11.5, weight: .semibold))
                            TextField("us-east", text: $sandboxRegion)
                                .font(.system(size: 13, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(8)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("TTL (phút)", "TTL (min)"))
                                .font(.system(size: 11.5, weight: .semibold))
                            Stepper("\(sandboxTTLMinutes)m", value: $sandboxTTLMinutes, in: 15...240, step: 15)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            listSandboxes()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.clockwise")
                                Text(L10n.tr("Danh sách phiên", "List Sandboxes"))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isRunningSandboxOp)

                        Button {
                            guard validateSandboxRequestInputs(requireRegion: true) else { return }
                            persistSandboxNonSecretConfig()
                            let boundBroker = sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            let cleanRegion = sandboxRegion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            activeAlert = .provisionSandbox(PendingSandboxProvision(
                                brokerURL: boundBroker,
                                template: selectedSandboxTemplate,
                                region: cleanRegion,
                                ttlMinutes: sandboxTTLMinutes
                            ))
                        } label: {
                            HStack(spacing: 5) {
                                if isRunningSandboxOp {
                                    ProgressView().scaleEffect(0.8)
                                } else {
                                    Image(systemName: "server.rack")
                                }
                                Text(L10n.tr("Khởi tạo Sandbox", "Provision Sandbox"))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .font(.system(size: 12.5, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningSandboxOp)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Active Sandboxes List
                if !sandboxSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader(L10n.tr("Phiên đang hoạt động (\(sandboxSessions.count))", "Active Sandboxes (\(sandboxSessions.count))"), icon: "terminal")
                        ForEach(sandboxSessions) { session in
                            sandboxSessionCard(session)
                        }
                    }
                }

                // Remote /exec Runner
                if let activeID = selectedSandboxID, !activeID.isEmpty {
                    sandboxExecCard(sandboxID: activeID)
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func sandboxSessionCard(_ session: CloudSandboxSession) -> some View {
        let isSelected = selectedSandboxID == session.id
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.id)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                    Text("\(session.template.displayName) • \(session.region) • \(session.cpuCores) vCPU • \(session.memoryMB) MB")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()
                statusBadge(
                    text: session.status.uppercased(),
                    color: session.status.lowercased() == "running" ? .green : .orange
                )
            }

            if let sshCmd = CloudSandboxConnectorCore.safeSSHCommand(for: session) {
                HStack(spacing: 6) {
                    Text(sshCmd)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = sshCmd
                        actionNotice = L10n.tr("Đã sao chép lệnh SSH.", "Copied SSH command.")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                }
                .padding(8)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)
            }

            if let expires = session.expiresAtISO8601 {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 10))
                    Text(L10n.tr("Hết hạn: ", "Expires: ") + expires)
                        .font(.system(size: 10.5, design: .monospaced))
                }
                .foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    selectedSandboxID = session.id
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal")
                        Text(isSelected ? L10n.tr("Đang chọn /exec", "Selected /exec") : L10n.tr("Chạy lệnh", "Run /exec"))
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)

                if let previewStr = session.previewURL,
                   ecosystemIsSafePublicHTTPSURL(previewStr),
                   let previewURL = URL(string: previewStr) {
                    Button {
                        guard !BiometricVaultService.shared.isLocked else { return }
                        UIApplication.shared.open(previewURL, options: [:], completionHandler: nil)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                            Text(L10n.tr("Mở Preview", "Open Preview"))
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button(role: .destructive) {
                    let boundBroker = sessionsBrokerURL.isEmpty
                        ? sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        : sessionsBrokerURL
                    guard CloudSandboxConnectorCore.buildEndpointURL(baseURL: boundBroker, pathSuffix: "/v1/sandboxes") != nil else {
                        errorNotice = L10n.tr("Broker URL không hợp lệ.", "Invalid broker URL.")
                        return
                    }
                    activeAlert = .destroySandbox(PendingSandboxDestroy(brokerURL: boundBroker, session: session))
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .disabled(isRunningSandboxOp)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .cornerRadius(12)
    }

    @ViewBuilder
    private func sandboxExecCard(sandboxID: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(L10n.tr("Chạy lệnh từ xa (/exec) • \(sandboxID)", "Remote Command (/exec) • \(sandboxID)"), icon: "play.fill")

            TextField(L10n.tr("Nhập lệnh shell Linux...", "Enter Linux shell command..."), text: $sandboxCommand)
                .font(.system(size: 12.5, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(9)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)

            HStack {
                Stepper(
                    L10n.tr("Timeout: \(sandboxExecTimeout)s", "Timeout: \(sandboxExecTimeout)s"),
                    value: $sandboxExecTimeout,
                    in: 5...120,
                    step: 5
                )
                .font(.system(size: 12, design: .monospaced))

                Button {
                    execInSandbox(sandboxID: sandboxID)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                        Text(L10n.tr("Chạy", "Run"))
                    }
                    .font(.system(size: 12.5, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRunningSandboxOp)
            }

            if let execResult = lastExecResult {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        statusBadge(
                            text: "EXIT \(execResult.exitCode)",
                            color: execResult.exitCode == 0 ? .green : .red
                        )
                        Text("\(execResult.durationMs) ms")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button {
                            let combined = [execResult.stdout, execResult.stderr]
                                .filter { !$0.isEmpty }
                                .joined(separator: "\n--- stderr ---\n")
                            UIPasteboard.general.string = combined
                            actionNotice = L10n.tr("Đã sao chép kết quả lệnh.", "Copied command output.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.plain)
                    }

                    if !execResult.stdout.isEmpty {
                        ScrollView {
                            Text(boundedPreview(execResult.stdout))
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                        .padding(8)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }

                    if !execResult.stderr.isEmpty {
                        ScrollView {
                            Text(boundedPreview(execResult.stderr))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 120)
                        .padding(8)
                        .background(Color.red.opacity(0.08))
                        .cornerRadius(8)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Tab 2: Community Marketplace (#41)

    private var combinedMarketplaceCatalog: [MarketplaceCatalogItem] {
        var merged = CommunityMarketplaceCore.builtInCatalog
        let existingLower = Set(merged.map { $0.id.lowercased() })
        for remote in remoteCatalogItems {
            if !existingLower.contains(remote.id.lowercased()) {
                merged.append(remote)
            }
        }
        return merged
    }

    private var filteredMarketplaceItems: [MarketplaceCatalogItem] {
        CommunityMarketplaceCore.filterCatalog(
            combinedMarketplaceCatalog,
            kind: selectedMarketplaceFilter,
            query: marketplaceQuery
        )
    }

    private var marketplaceTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Search & Category Pills
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField(
                            L10n.tr("Tìm theme, AI skill hoặc template...", "Search themes, AI skills, or templates..."),
                            text: $marketplaceQuery
                        )
                        .font(.system(size: 13))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            marketplaceFilterPill(title: L10n.tr("Tất cả", "All"), kind: nil)
                            marketplaceFilterPill(title: L10n.tr("Themes", "Themes"), kind: .theme)
                            marketplaceFilterPill(title: L10n.tr("Skills", "Skills"), kind: .skill)
                            marketplaceFilterPill(title: L10n.tr("Templates", "Templates"), kind: .template)
                        }
                    }

                    if !customAccentHex.isEmpty {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color(hex: customAccentHex))
                                .frame(width: 12, height: 12)
                            Text(L10n.tr("Accent đang áp dụng: ", "Active Custom Accent: ") + customAccentHex)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(.secondary)
                            Spacer()
                            Button(L10n.tr("Đặt lại", "Reset")) {
                                applyCustomAccentHex("")
                                actionNotice = L10n.tr("Đã khôi phục màu nhấn theo Theme gốc.", "Restored default theme accent.")
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Optional Remote HTTPS Community Index
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader(L10n.tr("Nguồn Catalog HTTPS mở (tùy chọn)", "Remote HTTPS Index (Optional)"), icon: "globe")
                    HStack(spacing: 8) {
                        TextField("https://.../catalog.json", text: $remoteCatalogURL)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .padding(8)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        Button {
                            fetchRemoteMarketplaceCatalog()
                        } label: {
                            if isFetchingCatalog {
                                ProgressView().scaleEffect(0.8)
                            } else {
                                Text(L10n.tr("Tải", "Fetch"))
                                    .font(.system(size: 12, weight: .bold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isFetchingCatalog)
                    }
                    if !remoteCatalogItems.isEmpty {
                        HStack {
                            Text(L10n.tr("Đã nạp thêm \(remoteCatalogItems.count) mục cộng đồng.", "Loaded \(remoteCatalogItems.count) remote item(s)."))
                                .font(.system(size: 11))
                                .foregroundColor(.green)
                            Spacer()
                            Button(L10n.tr("Xóa nguồn ngoài", "Clear Remote")) {
                                remoteCatalogItems = []
                            }
                            .font(.system(size: 11, weight: .semibold))
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Catalog Cards
                let items = filteredMarketplaceItems
                if items.isEmpty {
                    Text(L10n.tr("Không tìm thấy mục phù hợp.", "No matching marketplace entries."))
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else {
                    ForEach(items) { item in
                        marketplaceItemCard(item)
                    }
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func marketplaceFilterPill(title: String, kind: MarketplaceItemKind?) -> some View {
        let active = selectedMarketplaceFilter == kind
        Button {
            selectedMarketplaceFilter = kind
        } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .bold : .medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                .foregroundColor(active ? .white : .primary)
                .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func marketplaceItemCard(_ item: MarketplaceCatalogItem) -> some View {
        let isExpanded = expandedMarketplaceID == item.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                marketplaceKindIcon(item)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.system(size: 13.5, weight: .bold))
                            .lineLimit(1)
                        Text("v\(item.version)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Text(item.summary)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(3)
                    Text("\(item.author) • \(item.tags.prefix(4).joined(separator: ", "))")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    installMarketplaceItem(item)
                } label: {
                    Text(installButtonLabel(for: item.kind))
                        .font(.system(size: 11.5, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .disabled(isInstallingItem && item.kind != .theme)
            }

            if item.kind == .template {
                HStack(spacing: 8) {
                    Text(L10n.tr("Thư mục đích:", "Folder:"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                    TextField(defaultFolderName(for: item), text: templateFolderBinding(for: item))
                        .font(.system(size: 11.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(6)
                }
            }

            HStack(spacing: 12) {
                if item.kind == .skill || item.kind == .template {
                    Button {
                        expandedMarketplaceID = isExpanded ? nil : item.id
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10))
                            Text(isExpanded
                                 ? L10n.tr("Ẩn chi tiết", "Hide Details")
                                 : L10n.tr("Xem trước nội dung", "Inspect Contents"))
                                .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                }

                if let urlStr = item.homepageURL,
                   ecosystemIsSafePublicHTTPSURL(urlStr),
                   let url = URL(string: urlStr) {
                    Button {
                        guard !BiometricVaultService.shared.isLocked else { return }
                        UIApplication.shared.open(url, options: [:], completionHandler: nil)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 10.5))
                            Text(L10n.tr("Trang nguồn", "Homepage"))
                                .font(.system(size: 11))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                }
            }

            if isExpanded {
                if let skillText = item.skillMarkdown {
                    Text(boundedPreview(skillText))
                        .font(.system(size: 11, design: .monospaced))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                } else if !item.templateFiles.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(item.templateFiles, id: \.relativePath) { file in
                            Text("• \(file.relativePath) (\(file.content.utf8.count) B)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func marketplaceKindIcon(_ item: MarketplaceCatalogItem) -> some View {
        switch item.kind {
        case .theme:
            let hex = item.accentHex ?? "#38BDF8"
            Circle()
                .fill(Color(hex: hex))
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "paintbrush.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.white)
                )
        case .skill:
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.purple.opacity(0.18))
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "terminal")
                        .font(.system(size: 13))
                        .foregroundColor(.purple)
                )
        case .template:
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.blue.opacity(0.18))
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13))
                        .foregroundColor(.blue)
                )
        }
    }

    private func installButtonLabel(for kind: MarketplaceItemKind) -> String {
        switch kind {
        case .theme: return L10n.tr("Áp dụng", "Apply")
        case .skill: return L10n.tr("Cài Skill", "Install")
        case .template: return L10n.tr("Tạo mẫu", "Create")
        }
    }

    // MARK: - Tab 3: Project Showcase & Changelog Generator (#42)

    private var showcaseGeneratedMarkdown: String {
        ShowcaseCardCore.generateMarkdown(
            stats: showcaseStats,
            style: selectedShowcaseStyle,
            versionTag: showcaseVersionTag,
            tagline: showcaseTagline,
            mermaidDiagram: showcaseMermaid
        )
    }

    private var showcaseTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header & Rescan Controls
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionHeader(L10n.tr("Trình tạo Thẻ Showcase & Changelog", "Project Showcase & Changelog"), icon: "square.stack.3d.up.fill")
                        Spacer()
                        Button {
                            triggerWorkspaceShowcaseScan()
                        } label: {
                            HStack(spacing: 4) {
                                if isScanningShowcase {
                                    ProgressView().scaleEffect(0.75)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(L10n.tr("Quét lại", "Rescan"))
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(isScanningShowcase)
                    }

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Phiên bản", "Version Tag"))
                                .font(.system(size: 11, weight: .semibold))
                            TextField("v1.0.0", text: $showcaseVersionTag)
                                .font(.system(size: 12.5, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(8)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)
                        }
                        .frame(width: 116)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Mô tả ngắn (Tagline)", "Tagline"))
                                .font(.system(size: 11, weight: .semibold))
                            TextField(
                                L10n.tr("Built & shipped from 3012 IDE", "Built & shipped from 3012 IDE"),
                                text: $showcaseTagline
                            )
                            .font(.system(size: 12.5))
                            .padding(8)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)
                        }
                    }

                    Button {
                        refreshCachedShowcaseCardImage()
                        actionNotice = L10n.tr("Đã cập nhật thẻ PNG 1200×630.", "Refreshed 1200×630 PNG card.")
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "photo")
                            Text(L10n.tr("Cập nhật ảnh thẻ 1200×630", "Refresh 1200×630 Card Image"))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.bordered)

                    if showcaseTruncated {
                        Text(L10n.tr("Đã quét tối đa 600 tệp nguồn an toàn (tự động bỏ qua tệp nhạy cảm & nhị phân).", "Scanned up to 600 safe source files (sensitive & binary files automatically skipped)."))
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Cached 1200x630 PNG Card Preview (NEVER rendered inside body!)
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L10n.tr("Ảnh Showcase 1200×630 (OpenGraph PNG)", "1200×630 Showcase Card (PNG)"), icon: "photo")

                    if let cardImg = renderedShowcaseImage {
                        Image(uiImage: cardImg)
                            .resizable()
                            .aspectRatio(1200.0 / 630.0, contentMode: .fit)
                            .cornerRadius(12)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                            )

                        HStack(spacing: 8) {
                            Button {
                                copyShowcasePNG()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.on.doc")
                                    Text(L10n.tr("Copy PNG", "Copy PNG"))
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.bordered)

                            Button {
                                saveShowcasePNGToPhotos()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "square.and.arrow.down")
                                    Text(L10n.tr("Lưu vào Ảnh", "Save to Photos"))
                                }
                                .font(.system(size: 12.5, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    } else {
                        Text(L10n.tr("Đang chuẩn bị ảnh thẻ...", "Preparing showcase card image..."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Markdown & Post Generator
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionHeader(L10n.tr("Bài đăng & Changelog", "Post & Changelog"), icon: "doc.on.doc")
                        Spacer()
                        Button {
                            UIPasteboard.general.string = showcaseGeneratedMarkdown
                            actionNotice = L10n.tr("Đã sao chép Markdown!", "Copied Markdown to clipboard!")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.doc")
                                Text(L10n.tr("Copy Markdown", "Copy Markdown"))
                            }
                            .font(.system(size: 11.5, weight: .bold))
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Picker("Style", selection: $selectedShowcaseStyle) {
                        Text("README").tag(ShowcasePostStyle.githubReadme)
                        Text("LinkedIn").tag(ShowcasePostStyle.linkedIn)
                        Text("X Thread").tag(ShowcasePostStyle.xThread)
                        Text("Changelog").tag(ShowcasePostStyle.releaseChangelog)
                    }
                    .pickerStyle(.segmented)

                    ScrollView {
                        Text(boundedPreview(showcaseGeneratedMarkdown))
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    .padding(10)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Mermaid Architecture Diagram Preview
                if !showcaseMermaid.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            sectionHeader(L10n.tr("Sơ đồ kiến trúc Mermaid", "Mermaid Architecture"), icon: "network")
                            Spacer()
                            Button {
                                UIPasteboard.general.string = showcaseMermaid
                                actionNotice = L10n.tr("Đã sao chép mã Mermaid.", "Copied Mermaid diagram.")
                            } label: {
                                Text(L10n.tr("Copy Mermaid", "Copy Mermaid"))
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }

                        ScrollView {
                            Text(showcaseMermaid)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 150)
                        .padding(10)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }
            }
            .padding(14)
        }
    }

    // MARK: - Persistence (Non-Secret UserDefaults + Secret KeychainVault)

    private func loadPersistedNonSecretConfigs() {
        if let data = UserDefaults.standard.data(forKey: Self.gatewayConfigDefaultsKey),
           let cfg = try? JSONDecoder().decode(AIGatewayConfig.self, from: data) {
            gatewayDisplayName = cfg.displayName.isEmpty ? "Custom AI Gateway" : cfg.displayName
            if cfg.baseURLString.isEmpty || AIGatewayConnectorCore.normalizeBaseURL(cfg.baseURLString) != nil {
                gatewayBaseURL = cfg.baseURLString
            }
            gatewayDefaultModel = cfg.defaultModel
            if let org = cfg.organizationID, !ecosystemContainsControlOrNewline(org) {
                gatewayOrgID = org
            }
        }
        hasStoredGatewayKey = !(KeychainVault.loadString(forKey: Self.gatewayKeychainKey) ?? "").isEmpty

        if let savedBroker = UserDefaults.standard.string(forKey: Self.sandboxBrokerURLDefaultsKey),
           savedBroker.isEmpty || CloudSandboxConnectorCore.buildEndpointURL(baseURL: savedBroker, pathSuffix: "/v1/sandboxes") != nil {
            sandboxBrokerURL = savedBroker
        }
        if let savedRegion = UserDefaults.standard.string(forKey: Self.sandboxRegionDefaultsKey),
           CloudSandboxConnectorCore.isValidRegion(savedRegion) {
            sandboxRegion = savedRegion
        }
        let savedTTL = UserDefaults.standard.integer(forKey: Self.sandboxTTLDefaultsKey)
        if savedTTL >= 15 && savedTTL <= 240 {
            sandboxTTLMinutes = savedTTL
        }
        if let savedTpl = UserDefaults.standard.string(forKey: Self.sandboxTemplateDefaultsKey),
           let parsedTpl = SandboxTemplateKind(rawValue: savedTpl) {
            selectedSandboxTemplate = parsedTpl
        }
        hasStoredSandboxToken = !(KeychainVault.loadString(forKey: Self.sandboxKeychainKey) ?? "").isEmpty

        if let savedRemoteCatalog = UserDefaults.standard.string(forKey: Self.marketplaceRemoteURLDefaultsKey),
           savedRemoteCatalog.isEmpty || ecosystemIsSafePublicHTTPSURL(savedRemoteCatalog) {
            remoteCatalogURL = savedRemoteCatalog
        }
    }

    private func persistGatewayNonSecretConfig() {
        let rawOrg = gatewayOrgID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOrg = (!rawOrg.isEmpty && !ecosystemContainsControlOrNewline(rawOrg)) ? rawOrg : nil

        let trimmedBase = gatewayBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let persistedBaseURL: String
        if trimmedBase.isEmpty {
            persistedBaseURL = ""
        } else if let validNormalized = AIGatewayConnectorCore.normalizeBaseURL(trimmedBase) {
            persistedBaseURL = validNormalized
        } else if let prevData = UserDefaults.standard.data(forKey: Self.gatewayConfigDefaultsKey),
                  let prevCfg = try? JSONDecoder().decode(AIGatewayConfig.self, from: prevData),
                  prevCfg.baseURLString.isEmpty || AIGatewayConnectorCore.normalizeBaseURL(prevCfg.baseURLString) != nil {
            persistedBaseURL = prevCfg.baseURLString
        } else {
            persistedBaseURL = ""
        }

        let cleanName = gatewayDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cfg = AIGatewayConfig(
            displayName: (cleanName.isEmpty || ecosystemContainsControlOrNewline(cleanName)) ? "Custom AI Gateway" : cleanName,
            baseURLString: persistedBaseURL,
            defaultModel: gatewayDefaultModel.trimmingCharacters(in: .whitespacesAndNewlines),
            organizationID: cleanOrg
        )
        if let encoded = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(encoded, forKey: Self.gatewayConfigDefaultsKey)
        }
    }

    private func persistSandboxNonSecretConfig() {
        let trimmedBroker = sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBroker.isEmpty {
            UserDefaults.standard.set("", forKey: Self.sandboxBrokerURLDefaultsKey)
        } else if CloudSandboxConnectorCore.buildEndpointURL(baseURL: trimmedBroker, pathSuffix: "/v1/sandboxes") != nil {
            UserDefaults.standard.set(trimmedBroker, forKey: Self.sandboxBrokerURLDefaultsKey)
        }
        let cleanRegion = sandboxRegion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if CloudSandboxConnectorCore.isValidRegion(cleanRegion) {
            UserDefaults.standard.set(cleanRegion, forKey: Self.sandboxRegionDefaultsKey)
        }
        UserDefaults.standard.set(sandboxTTLMinutes, forKey: Self.sandboxTTLDefaultsKey)
        UserDefaults.standard.set(selectedSandboxTemplate.rawValue, forKey: Self.sandboxTemplateDefaultsKey)
    }

    // MARK: - Actions: Tab 0 AI Gateway (#39)

    private func resolveGatewayToken() -> String {
        let draft = gatewayAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty {
            return draft
        }
        return (KeychainVault.loadString(forKey: Self.gatewayKeychainKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveGatewayKeyAndConfig() {
        persistGatewayNonSecretConfig()
        let draft = gatewayAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else {
            errorNotice = L10n.tr("Nhập API Key trước khi lưu vào Keychain.", "Enter an API Key before saving to Keychain.")
            return
        }
        guard !ecosystemContainsControlOrNewline(draft), draft.count <= 4096 else {
            errorNotice = L10n.tr("API Key chứa ký tự điều khiển không hợp lệ.", "API Key contains invalid control characters.")
            return
        }
        KeychainVault.saveString(draft, forKey: Self.gatewayKeychainKey)
        gatewayAPIKeyDraft = ""
        hasStoredGatewayKey = true
        errorNotice = nil
        actionNotice = L10n.tr("Đã lưu API Key an toàn vào iOS Keychain.", "Saved API Key securely to iOS Keychain.")
    }

    private func clearGatewayKey() {
        KeychainVault.delete(forKey: Self.gatewayKeychainKey)
        gatewayAPIKeyDraft = ""
        hasStoredGatewayKey = false
        errorNotice = nil
        actionNotice = L10n.tr("Đã xóa API Key khỏi iOS Keychain.", "Cleared API Key from iOS Keychain.")
    }

    private func checkGatewayQuotaAndModels() {
        persistGatewayNonSecretConfig()
        let token = resolveGatewayToken()
        guard let quotaReq = AIGatewayConnectorCore.buildQuotaRequest(baseURL: gatewayBaseURL, bearerToken: token),
              let modelsReq = AIGatewayConnectorCore.buildModelsRequest(baseURL: gatewayBaseURL, bearerToken: token) else {
            errorNotice = L10n.tr(
                "Cần Base URL HTTPS công khai và Bearer API Key hợp lệ.",
                "Provide a valid public HTTPS Base URL and Bearer API Key."
            )
            return
        }

        let cleanOrg = gatewayOrgID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanOrg.isEmpty && ecosystemContainsControlOrNewline(cleanOrg) {
            errorNotice = L10n.tr("Organization ID chứa ký tự điều khiển không hợp lệ.", "Organization ID contains invalid control characters.")
            return
        }
        var quotaHeaders = quotaReq.headers
        var modelsHeaders = modelsReq.headers
        if !cleanOrg.isEmpty {
            quotaHeaders["OpenAI-Organization"] = cleanOrg
            modelsHeaders["OpenAI-Organization"] = cleanOrg
        }

        gatewayFetchTask?.cancel()
        gatewayFetchRunID &+= 1
        let runID = gatewayFetchRunID
        isCheckingGateway = true
        errorNotice = nil
        actionNotice = nil

        gatewayFetchTask = Task { @MainActor in
            defer {
                if gatewayFetchRunID == runID {
                    isCheckingGateway = false
                    gatewayFetchTask = nil
                }
            }

            var fetchedModels: [String] = []
            var fetchedQuota: AIGatewayQuotaSnapshot? = nil
            var firstError: Error? = nil

            do {
                let (_, modelsData) = try await EcosystemHTTPClient.sendRequest(
                    urlString: modelsReq.urlString,
                    method: "GET",
                    headers: modelsHeaders,
                    maxResponseBytes: EcosystemHTTPClient.defaultMaxResponseBytes
                )
                fetchedModels = AIGatewayConnectorCore.parseModelsList(modelsData)
            } catch {
                firstError = error
            }

            guard !Task.isCancelled, gatewayFetchRunID == runID else { return }

            do {
                let (_, quotaData) = try await EcosystemHTTPClient.sendRequest(
                    urlString: quotaReq.urlString,
                    method: "GET",
                    headers: quotaHeaders,
                    maxResponseBytes: EcosystemHTTPClient.defaultMaxResponseBytes
                )
                fetchedQuota = AIGatewayConnectorCore.parseQuotaSnapshot(quotaData)
            } catch {
                if firstError == nil && fetchedModels.isEmpty {
                    firstError = error
                }
            }

            guard !Task.isCancelled, gatewayFetchRunID == runID else { return }

            if let quota = fetchedQuota {
                gatewayQuota = quota
                if fetchedModels.isEmpty && !quota.availableModels.isEmpty {
                    fetchedModels = quota.availableModels
                }
            }
            if !fetchedModels.isEmpty {
                gatewayModels = fetchedModels
                if gatewayDefaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let firstModel = fetchedModels.first {
                    gatewayDefaultModel = firstModel
                    persistGatewayNonSecretConfig()
                }
            }

            if fetchedQuota != nil || !fetchedModels.isEmpty {
                actionNotice = L10n.tr(
                    "Kết nối Gateway thành công (\(fetchedModels.count) model).",
                    "Gateway verified (\(fetchedModels.count) model(s) discovered)."
                )
            } else if let err = firstError {
                errorNotice = err.localizedDescription
            } else {
                errorNotice = L10n.tr("Không đọc được dữ liệu quota hoặc danh sách model.", "Could not parse quota or model list from gateway.")
            }
        }
    }

    private func applyGatewayToAIAgent() {
        persistGatewayNonSecretConfig()
        guard let openAIBase = AIGatewayConnectorCore.openAICompatibleBaseURL(fromBaseURL: gatewayBaseURL) else {
            errorNotice = L10n.tr("URL AI Gateway phải là HTTPS công khai hợp lệ.", "AI Gateway URL must be a valid public HTTPS URL.")
            return
        }
        let token = resolveGatewayToken()
        guard !token.isEmpty, !ecosystemContainsControlOrNewline(token), token.count <= 4096 else {
            errorNotice = L10n.tr("Hãy nhập hoặc lưu API Key hợp lệ trước khi áp dụng vào AI Agent.", "Enter or save a valid API Key before applying to AI Agent.")
            return
        }

        // Persist API key strictly into KeychainVault if user typed it without tapping Save Key first
        if !gatewayAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            KeychainVault.saveString(token, forKey: Self.gatewayKeychainKey)
            gatewayAPIKeyDraft = ""
            hasStoredGatewayKey = true
        }

        let cleanName = gatewayDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let profileName = (cleanName.isEmpty || ecosystemContainsControlOrNewline(cleanName)) ? "Custom AI Gateway" : cleanName
        let cleanModel = gatewayDefaultModel.trimmingCharacters(in: .whitespacesAndNewlines)

        let existingID: UUID? = {
            if let savedStr = UserDefaults.standard.string(forKey: Self.gatewayLinkedProfileDefaultsKey),
               let savedUUID = UUID(uuidString: savedStr),
               let linked = aiService.profile(id: savedUUID),
               linked.presetID == "custom" {
                return savedUUID
            }
            return aiService.profiles.first(where: {
                $0.presetID == "custom"
                    && $0.format == .openAICompatible
                    && $0.baseURL.lowercased() == openAIBase.lowercased()
            })?.id
        }()

        let targetID: UUID
        if let existingID {
            targetID = existingID
        } else if let customPreset = AIProviderPreset.preset(id: "custom") {
            targetID = aiService.addProfile(preset: customPreset)
        } else {
            errorNotice = L10n.tr("Không tìm thấy preset AI tùy chỉnh.", "Custom AI provider preset not found.")
            return
        }

        guard var profile = aiService.profile(id: targetID) else {
            errorNotice = L10n.tr("Không thể cập nhật cấu hình AI Agent.", "Could not load target AI Agent profile.")
            return
        }

        let baseURLChanged = profile.baseURL.lowercased() != openAIBase.lowercased()
        profile.name = profileName
        profile.format = .openAICompatible
        profile.baseURL = openAIBase
        if !cleanModel.isEmpty {
            profile.selectionMode = .fixed
            profile.fixedModelID = cleanModel
        } else {
            profile.selectionMode = .latestFlagship
            profile.fixedModelID = ""
        }
        if !gatewayModels.isEmpty {
            profile.cachedModels = gatewayModels.map { AIModelInfo(id: $0) }
            profile.lastModelRefresh = Date()
        } else if baseURLChanged {
            profile.cachedModels = []
            profile.lastModelRefresh = nil
        }

        aiService.updateProfile(profile)
        aiService.setAPIKey(token, for: profile.id)
        aiService.setActiveProfile(profile.id)
        UserDefaults.standard.set(profile.id.uuidString, forKey: Self.gatewayLinkedProfileDefaultsKey)

        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã cấu hình & kích hoạt '\(profileName)' làm AI Agent chính (\(openAIBase)).",
            "Configured & activated '\(profileName)' as active AI Agent (\(openAIBase))."
        )
    }

    // MARK: - Actions: Tab 1 Cloud Linux Sandbox (#40)

    private func resolveSandboxToken() -> String {
        let draft = sandboxTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty {
            return draft
        }
        return (KeychainVault.loadString(forKey: Self.sandboxKeychainKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveSandboxTokenAndConfig() {
        persistSandboxNonSecretConfig()
        let draft = sandboxTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else {
            errorNotice = L10n.tr("Nhập Broker Bearer Token trước khi lưu.", "Enter a Broker Bearer Token before saving.")
            return
        }
        guard !ecosystemContainsControlOrNewline(draft), draft.count <= 4096 else {
            errorNotice = L10n.tr("Token chứa ký tự điều khiển không hợp lệ.", "Token contains invalid control characters.")
            return
        }
        KeychainVault.saveString(draft, forKey: Self.sandboxKeychainKey)
        sandboxTokenDraft = ""
        hasStoredSandboxToken = true
        errorNotice = nil
        actionNotice = L10n.tr("Đã lưu Sandbox Token vào iOS Keychain.", "Saved Sandbox Token to iOS Keychain.")
    }

    private func clearSandboxToken() {
        KeychainVault.delete(forKey: Self.sandboxKeychainKey)
        sandboxTokenDraft = ""
        hasStoredSandboxToken = false
        errorNotice = nil
        actionNotice = L10n.tr("Đã xóa Sandbox Token khỏi Keychain.", "Cleared Sandbox Token from Keychain.")
    }

    private func validateSandboxRequestInputs(
        requireRegion: Bool,
        brokerURLOverride: String? = nil,
        regionOverride: String? = nil
    ) -> Bool {
        let brokerURL = brokerURLOverride ?? sandboxBrokerURL
        guard CloudSandboxConnectorCore.buildEndpointURL(baseURL: brokerURL, pathSuffix: "/v1/sandboxes") != nil else {
            errorNotice = L10n.tr("Broker URL phải là HTTPS công khai hợp lệ.", "Broker URL must be a valid public HTTPS URL.")
            return false
        }
        let token = resolveSandboxToken()
        guard !token.isEmpty, !ecosystemContainsControlOrNewline(token), token.count <= 4096 else {
            errorNotice = L10n.tr("Cần Bearer Token hợp lệ (lưu trong Keychain).", "A valid Bearer Token is required.")
            return false
        }
        if requireRegion {
            let cleanRegion = (regionOverride ?? sandboxRegion).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard CloudSandboxConnectorCore.isValidRegion(cleanRegion) else {
                errorNotice = L10n.tr("Region không hợp lệ (ví dụ: us-east, eu-west, sg-1).", "Invalid region format (e.g. us-east, eu-west, sg-1).")
                return false
            }
        }
        return true
    }

    private func listSandboxes() {
        persistSandboxNonSecretConfig()
        let boundBroker = sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validateSandboxRequestInputs(requireRegion: false, brokerURLOverride: boundBroker),
              let urlString = CloudSandboxConnectorCore.buildEndpointURL(baseURL: boundBroker, pathSuffix: "/v1/sandboxes") else {
            return
        }
        let token = resolveSandboxToken()

        sandboxOpTask?.cancel()
        sandboxOpRunID &+= 1
        let runID = sandboxOpRunID
        isRunningSandboxOp = true
        errorNotice = nil
        actionNotice = nil

        sandboxOpTask = Task { @MainActor in
            defer {
                if sandboxOpRunID == runID {
                    isRunningSandboxOp = false
                    sandboxOpTask = nil
                }
            }
            do {
                let (_, data) = try await EcosystemHTTPClient.sendRequest(
                    urlString: urlString,
                    method: "GET",
                    headers: [
                        "Authorization": "Bearer \(token)",
                        "Accept": "application/json"
                    ]
                )
                guard !Task.isCancelled, sandboxOpRunID == runID else { return }
                guard let sessions = CloudSandboxConnectorCore.parseSandboxListStrict(data) else {
                    errorNotice = L10n.tr(
                        "Phản hồi danh sách Sandbox không phải JSON hợp lệ (có thể bị captive portal chặn). Đã giữ nguyên danh sách hiện tại.",
                        "Sandbox list response was not valid broker JSON (possible captive portal). Existing sessions preserved."
                    )
                    return
                }
                sessionsBrokerURL = boundBroker
                sandboxSessions = sessions
                if selectedSandboxID == nil || !sessions.contains(where: { $0.id == selectedSandboxID }) {
                    selectedSandboxID = sessions.first?.id
                }
                actionNotice = L10n.tr("Đã tải \(sessions.count) phiên Cloud Sandbox.", "Loaded \(sessions.count) active Cloud Sandbox session(s).")
            } catch {
                if !Task.isCancelled && sandboxOpRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }

    private func provisionSandbox(_ request: PendingSandboxProvision) {
        guard validateSandboxRequestInputs(
            requireRegion: true,
            brokerURLOverride: request.brokerURL,
            regionOverride: request.region
        ),
              let urlString = CloudSandboxConnectorCore.buildEndpointURL(baseURL: request.brokerURL, pathSuffix: "/v1/sandboxes"),
              let body = CloudSandboxConnectorCore.buildProvisionPayload(
                template: request.template,
                region: request.region,
                ttlMinutes: request.ttlMinutes
              ) else {
            return
        }
        let token = resolveSandboxToken()

        sandboxOpTask?.cancel()
        sandboxOpRunID &+= 1
        let runID = sandboxOpRunID
        isRunningSandboxOp = true
        errorNotice = nil
        actionNotice = nil

        sandboxOpTask = Task { @MainActor in
            defer {
                if sandboxOpRunID == runID {
                    isRunningSandboxOp = false
                    sandboxOpTask = nil
                }
            }
            do {
                let (_, data) = try await EcosystemHTTPClient.sendRequest(
                    urlString: urlString,
                    method: "POST",
                    headers: [
                        "Authorization": "Bearer \(token)",
                        "Accept": "application/json",
                        "Content-Type": "application/json"
                    ],
                    body: body
                )
                guard !Task.isCancelled, sandboxOpRunID == runID else { return }
                if let created = CloudSandboxConnectorCore.parseSandboxSession(data) {
                    if !sessionsBrokerURL.isEmpty && sessionsBrokerURL != request.brokerURL {
                        sandboxSessions = []
                    }
                    sessionsBrokerURL = request.brokerURL
                    sandboxSessions.removeAll { $0.id == created.id }
                    sandboxSessions.insert(created, at: 0)
                    selectedSandboxID = created.id
                    actionNotice = L10n.tr("Đã khởi tạo Sandbox \(created.id)!", "Provisioned Sandbox \(created.id)!")
                } else {
                    errorNotice = L10n.tr("Broker trả dữ liệu phiên Sandbox không hợp lệ.", "Broker returned an invalid sandbox payload.")
                }
            } catch {
                if !Task.isCancelled && sandboxOpRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }

    private func execInSandbox(sandboxID: String) {
        let boundBroker = sessionsBrokerURL.isEmpty
            ? sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            : sessionsBrokerURL
        guard validateSandboxRequestInputs(requireRegion: false, brokerURLOverride: boundBroker) else {
            return
        }
        guard CloudSandboxConnectorCore.isValidSandboxID(sandboxID),
              let urlString = CloudSandboxConnectorCore.buildEndpointURL(
                baseURL: boundBroker,
                pathSuffix: "/v1/sandboxes/\(sandboxID)/exec"
              ) else {
            errorNotice = L10n.tr("Sandbox ID hoặc Broker URL không hợp lệ.", "Invalid Sandbox ID or Broker URL.")
            return
        }
        guard let body = CloudSandboxConnectorCore.buildExecPayload(
            command: sandboxCommand,
            timeoutSeconds: sandboxExecTimeout
        ) else {
            errorNotice = L10n.tr("Lệnh không hợp lệ (rỗng, quá 8 KB hoặc chứa NUL).", "Invalid command (empty, exceeds 8 KB, or contains NUL).")
            return
        }
        let token = resolveSandboxToken()
        let reqTimeout = TimeInterval(sandboxExecTimeout + 15)
        let resTimeout = TimeInterval(sandboxExecTimeout + 30)

        sandboxOpTask?.cancel()
        sandboxOpRunID &+= 1
        let runID = sandboxOpRunID
        isRunningSandboxOp = true
        errorNotice = nil
        actionNotice = nil

        sandboxOpTask = Task { @MainActor in
            defer {
                if sandboxOpRunID == runID {
                    isRunningSandboxOp = false
                    sandboxOpTask = nil
                }
            }
            do {
                let (_, data) = try await EcosystemHTTPClient.sendRequest(
                    urlString: urlString,
                    method: "POST",
                    headers: [
                        "Authorization": "Bearer \(token)",
                        "Accept": "application/json",
                        "Content-Type": "application/json"
                    ],
                    body: body,
                    requestTimeout: reqTimeout,
                    resourceTimeout: resTimeout
                )
                guard !Task.isCancelled, sandboxOpRunID == runID else { return }
                if let parsed = CloudSandboxConnectorCore.parseExecResult(data) {
                    lastExecResult = parsed
                    actionNotice = L10n.tr("Lệnh hoàn tất (exit \(parsed.exitCode), \(parsed.durationMs)ms).", "Command finished (exit \(parsed.exitCode), \(parsed.durationMs)ms).")
                } else {
                    errorNotice = L10n.tr("Không đọc được kết quả /exec từ broker.", "Could not parse /exec response payload.")
                }
            } catch {
                if !Task.isCancelled && sandboxOpRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }

    private func destroySandbox(_ request: PendingSandboxDestroy) {
        let session = request.session
        guard CloudSandboxConnectorCore.isValidSandboxID(session.id),
              validateSandboxRequestInputs(requireRegion: false, brokerURLOverride: request.brokerURL),
              let urlString = CloudSandboxConnectorCore.buildEndpointURL(
                baseURL: request.brokerURL,
                pathSuffix: "/v1/sandboxes/\(session.id)"
              ) else {
            return
        }
        let token = resolveSandboxToken()

        sandboxOpTask?.cancel()
        sandboxOpRunID &+= 1
        let runID = sandboxOpRunID
        isRunningSandboxOp = true
        errorNotice = nil
        actionNotice = nil

        sandboxOpTask = Task { @MainActor in
            defer {
                if sandboxOpRunID == runID {
                    isRunningSandboxOp = false
                    sandboxOpTask = nil
                }
            }
            do {
                _ = try await EcosystemHTTPClient.sendRequest(
                    urlString: urlString,
                    method: "DELETE",
                    headers: [
                        "Authorization": "Bearer \(token)",
                        "Accept": "application/json"
                    ]
                )
                guard !Task.isCancelled, sandboxOpRunID == runID else { return }
                sandboxSessions.removeAll { $0.id == session.id }
                if selectedSandboxID == session.id {
                    selectedSandboxID = sandboxSessions.first?.id
                }
                actionNotice = L10n.tr("Đã hủy phiên Sandbox \(session.id).", "Destroyed Sandbox \(session.id).")
            } catch {
                if !Task.isCancelled && sandboxOpRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Actions: Tab 2 Community Marketplace (#41)

    private func defaultFolderName(for item: MarketplaceCatalogItem) -> String {
        switch item.id {
        case "template-fastapi-service": return "FastAPIStarter"
        case "template-vite-vanilla-web": return "WebStarter"
        case "template-cpp20-cp": return "Cpp20Starter"
        case "template-node-rest-api": return "NodeAPIStarter"
        default:
            let cleaned = item.id
                .replacingOccurrences(of: "template-", with: "")
                .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
            let trimmed = String(cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-.")).prefix(40))
            return CommunityMarketplaceCore.isValidTemplateFolderName(trimmed) ? trimmed : "TemplateStarter"
        }
    }

    private func templateFolderBinding(for item: MarketplaceCatalogItem) -> Binding<String> {
        let fallback = defaultFolderName(for: item)
        return Binding(
            get: { templateFolderDrafts[item.id] ?? fallback },
            set: { templateFolderDrafts[item.id] = $0 }
        )
    }

    private func fetchRemoteMarketplaceCatalog() {
        let cleanURL = remoteCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ecosystemIsSafePublicHTTPSURL(cleanURL) else {
            errorNotice = L10n.tr("URL catalog phải là HTTPS công khai hợp lệ.", "Remote catalog URL must be a valid public HTTPS URL.")
            return
        }
        UserDefaults.standard.set(cleanURL, forKey: Self.marketplaceRemoteURLDefaultsKey)

        marketplaceFetchTask?.cancel()
        marketplaceFetchRunID &+= 1
        let runID = marketplaceFetchRunID
        isFetchingCatalog = true
        errorNotice = nil
        actionNotice = nil

        marketplaceFetchTask = Task { @MainActor in
            defer {
                if marketplaceFetchRunID == runID {
                    isFetchingCatalog = false
                    marketplaceFetchTask = nil
                }
            }
            do {
                let (_, data) = try await EcosystemHTTPClient.sendRequest(
                    urlString: cleanURL,
                    method: "GET",
                    headers: ["Accept": "application/json"],
                    maxResponseBytes: CommunityMarketplaceCore.maxCatalogJSONBytes
                )
                guard !Task.isCancelled, marketplaceFetchRunID == runID else { return }
                if let parsed = CommunityMarketplaceCore.parseRemoteCatalogJSON(data) {
                    remoteCatalogItems = parsed
                    actionNotice = L10n.tr("Đã xác thực & nạp \(parsed.count) mục từ catalog HTTPS.", "Validated & loaded \(parsed.count) item(s) from HTTPS index.")
                } else {
                    errorNotice = L10n.tr("JSON catalog không đúng định dạng hoặc vượt quá 1 MB.", "Invalid catalog JSON schema or exceeds 1 MB cap.")
                }
            } catch {
                if !Task.isCancelled && marketplaceFetchRunID == runID {
                    errorNotice = error.localizedDescription
                }
            }
        }
    }

    private func installMarketplaceItem(_ item: MarketplaceCatalogItem) {
        errorNotice = nil
        actionNotice = nil

        switch item.kind {
        case .theme:
            guard let hex = item.accentHex, CommunityMarketplaceCore.isValidHexColor(hex) else {
                errorNotice = L10n.tr("Mã màu Theme không hợp lệ.", "Invalid theme accent hex color.")
                return
            }
            applyCustomAccentHex(hex)
            actionNotice = L10n.tr(
                "Đã áp dụng màu nhấn '\(item.name)' (\(hex)) vào 3012 IDE!",
                "Applied '\(item.name)' accent (\(hex)) to 3012 IDE!"
            )

        case .skill:
            guard let skillRelPath = CommunityMarketplaceCore.safeSkillRelativePath(for: item),
                  let skillMarkdown = item.skillMarkdown,
                  !skillMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  skillMarkdown.utf8.count <= CommunityMarketplaceCore.maxSkillMarkdownBytes,
                  !skillMarkdown.contains("\0") else {
                errorNotice = L10n.tr("Gói AI Skill không hợp lệ hoặc vượt quá 64 KB.", "Invalid AI skill payload or exceeds 64 KB limit.")
                return
            }
            let slug = ((skillRelPath as NSString).lastPathComponent as NSString).deletingPathExtension
            installWorkspaceFilesAtomically(
                itemName: item.name,
                files: [PendingMarketplaceFile(relativePath: skillRelPath, content: skillMarkdown)],
                checkpointLabel: "Marketplace Skill • \(item.name)",
                folderToVerify: ".3012/skills",
                successAction: .skill(
                    slashCommand: "/\(slug)",
                    title: item.name,
                    instruction: skillMarkdown,
                    relativePath: skillRelPath
                ),
                allowOverwrite: false
            )

        case .template:
            let folderName = (templateFolderDrafts[item.id] ?? defaultFolderName(for: item))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let targetFiles = CommunityMarketplaceCore.safeTemplateInstallFiles(for: item, folderName: folderName) else {
                errorNotice = L10n.tr(
                    "Tên thư mục hoặc đường dẫn tệp mẫu không hợp lệ (chỉ dùng A-Z, 0-9, ., _, -).",
                    "Invalid folder name or unsafe template paths (use A-Z, 0-9, ., _, -)."
                )
                return
            }
            installWorkspaceFilesAtomically(
                itemName: item.name,
                files: targetFiles.map { PendingMarketplaceFile(relativePath: $0.relativePath, content: $0.content) },
                checkpointLabel: "Marketplace Template • \(folderName)",
                folderToVerify: folderName,
                successAction: .template(fileCount: targetFiles.count, folderName: folderName),
                allowOverwrite: false
            )
        }
    }

    private func confirmPendingMarketplaceOverwrite(_ pending: PendingMarketplaceOverwrite) {
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == pending.expectedRootCanon else {
            errorNotice = L10n.tr(
                "Đã hủy ghi đè vì workspace đã thay đổi trong lúc chờ xác nhận.",
                "Cancelled overwrite because the active workspace changed before confirmation."
            )
            return
        }
        installWorkspaceFilesAtomically(
            itemName: pending.itemName,
            files: pending.files,
            checkpointLabel: pending.checkpointLabel,
            folderToVerify: pending.folderToVerify,
            successAction: pending.successAction,
            allowOverwrite: true
        )
    }

    private func handleMarketplaceInstallSuccess(_ action: PendingMarketplaceSuccessAction) {
        switch action {
        case .skill(let slashCommand, let title, let instruction, let relativePath):
            aiService.addCustomSkill(
                slashCommand: slashCommand,
                title: title,
                instruction: instruction
            )
            actionNotice = L10n.tr(
                "Đã cài skill \(slashCommand) và lưu tại \(relativePath) qua Checkpoint!",
                "Installed \(slashCommand) skill and wrote \(relativePath) via atomic Checkpoint!"
            )
        case .template(let fileCount, let folderName):
            actionNotice = L10n.tr(
                "Đã tạo \(fileCount) tệp trong \(folderName)/ qua Checkpoint!",
                "Created \(fileCount) starter file(s) in \(folderName)/ via atomic Checkpoint!"
            )
        }
    }

    private func installWorkspaceFilesAtomically(
        itemName: String,
        files: [PendingMarketplaceFile],
        checkpointLabel: String,
        folderToVerify: String,
        successAction: PendingMarketplaceSuccessAction,
        allowOverwrite: Bool
    ) {
        guard !isInstallingItem, !workspace.isApplyingAgentCheckpoint else {
            errorNotice = L10n.tr("Một thao tác checkpoint khác đang chạy.", "Another checkpoint operation is already in progress.")
            return
        }

        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)

        guard !EcosystemWorkspaceHelper.hasSymlinkInRelativeChain(folderToVerify, under: capturedRoot) else {
            errorNotice = L10n.tr("Thư mục đích chứa symlink không an toàn.", "Target folder path contains an unsafe symlink.")
            return
        }
        let folderParts = folderToVerify.split(separator: "/", omittingEmptySubsequences: true)
        var walkURL = capturedRoot
        for part in folderParts {
            walkURL = walkURL.appendingPathComponent(String(part))
            if FileManager.default.fileExists(atPath: walkURL.path)
                && !EcosystemWorkspaceHelper.isNonSymlinkDirectory(atPath: walkURL.path) {
                errorNotice = L10n.tr("\(folderToVerify) có thành phần không phải thư mục.", "\(folderToVerify) has an existing non-directory path component.")
                return
            }
        }

        // APFS case-insensitive protection for open tabs in read-only large or pending disk review state
        let blockedTabCanons = Set(
            workspace.openTabs
                .filter { $0.isReadOnlyLargeFile || $0.requiresDiskReview }
                .map { WorkspaceManager.canonicalPath($0.fileURL).lowercased() }
        )

        var collidingPaths: [String] = []
        for file in files {
            guard AgentFilePatchEngine.isSafeRelativePath(file.relativePath),
                  !AgentContextSecretGuard.isSensitivePath(file.relativePath),
                  !EcosystemWorkspaceHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot),
                  EcosystemWorkspaceHelper.validateParentDirectoriesExistAsNonSymlinkDirs(
                    forRelativePath: file.relativePath,
                    under: capturedRoot
                  ) else {
                errorNotice = L10n.tr("Đường dẫn tệp không an toàn: \(file.relativePath)", "Unsafe target file path: \(file.relativePath)")
                return
            }
            let targetURL = capturedRoot.appendingPathComponent(file.relativePath)
            if blockedTabCanons.contains(WorkspaceManager.canonicalPath(targetURL).lowercased()) {
                errorNotice = L10n.tr(
                    "Tệp \(file.relativePath) đang ở chế độ chỉ đọc hoặc chờ duyệt đĩa.",
                    "\(file.relativePath) is open in read-only or pending disk review mode."
                )
                return
            }
            if !allowOverwrite {
                var existingStat = Darwin.stat()
                if Darwin.lstat(targetURL.path, &existingStat) == 0 {
                    collidingPaths.append(file.relativePath)
                }
            }
        }

        if !allowOverwrite && !collidingPaths.isEmpty {
            activeAlert = .overwriteMarketplaceFiles(PendingMarketplaceOverwrite(
                itemName: itemName,
                files: files,
                checkpointLabel: checkpointLabel,
                folderToVerify: folderToVerify,
                expectedRootCanon: capturedRootCanon,
                collidingPaths: collidingPaths,
                successAction: successAction
            ))
            return
        }

        if workspace.openTabs.contains(where: { $0.requiresDiskReview && $0.isDirty }) {
            errorNotice = L10n.tr(
                "Hãy giải quyết xung đột đĩa ở tab đang mở trước khi cài đặt.",
                "Resolve pending disk review in open tabs before installing."
            )
            return
        }

        guard workspace.saveAllTabs() else {
            errorNotice = L10n.tr("Không thể lưu các tab đang mở trước khi cài đặt.", "Could not save open tabs before installing.")
            return
        }

        marketplaceInstallTask?.cancel()
        marketplaceInstallRunID &+= 1
        let runID = marketplaceInstallRunID
        isInstallingItem = true

        marketplaceInstallTask = Task { @MainActor in
            defer {
                if marketplaceInstallRunID == runID {
                    isInstallingItem = false
                    marketplaceInstallTask = nil
                }
            }

            let detached = Task.detached(priority: .userInitiated) { () -> Result<[ProjectFileChange], Error> in
                do {
                    guard !EcosystemWorkspaceHelper.hasSymlinkInRelativeChain(folderToVerify, under: capturedRoot) else {
                        throw ProjectAgentFailure.invalidPath(folderToVerify)
                    }
                    var changes: [ProjectFileChange] = []
                    for file in files {
                        if Task.isCancelled { throw CancellationError() }
                        guard !EcosystemWorkspaceHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot),
                              EcosystemWorkspaceHelper.validateParentDirectoriesExistAsNonSymlinkDirs(
                                forRelativePath: file.relativePath,
                                under: capturedRoot
                              ) else {
                            throw ProjectAgentFailure.invalidPath(file.relativePath)
                        }
                        let safeURL = try ProjectFileAccess.target(file.relativePath, root: capturedRoot)
                        let existing = try EcosystemWorkspaceHelper.readExistingUTF8TextAtomically(at: safeURL)
                        if existing != file.content {
                            changes.append(ProjectFileChange(
                                path: file.relativePath,
                                before: existing,
                                after: file.content
                            ))
                        }
                    }
                    return .success(changes)
                } catch {
                    return .failure(error)
                }
            }

            let prepResult = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  marketplaceInstallRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
                  !workspace.isApplyingAgentCheckpoint else {
                if !Task.isCancelled && marketplaceInstallRunID == runID {
                    errorNotice = L10n.tr("Workspace đã thay đổi trước khi ghi Checkpoint.", "Workspace changed before atomic Checkpoint commit.")
                }
                return
            }

            switch prepResult {
            case .failure(let err):
                if !(err is CancellationError) {
                    errorNotice = err.localizedDescription
                }
            case .success(let changes):
                if !allowOverwrite {
                    let lateCollisions = changes.compactMap { $0.before != nil ? $0.path : nil }
                    if !lateCollisions.isEmpty {
                        activeAlert = .overwriteMarketplaceFiles(PendingMarketplaceOverwrite(
                            itemName: itemName,
                            files: files,
                            checkpointLabel: checkpointLabel,
                            folderToVerify: folderToVerify,
                            expectedRootCanon: capturedRootCanon,
                            collidingPaths: lateCollisions,
                            successAction: successAction
                        ))
                        return
                    }
                }
                if changes.isEmpty {
                    handleMarketplaceInstallSuccess(successAction)
                    return
                }
                do {
                    try await projectAgent.applyVPSChanges(
                        changes,
                        label: checkpointLabel,
                        workspace: workspace
                    )
                    guard !Task.isCancelled,
                          marketplaceInstallRunID == runID,
                          WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                        return
                    }
                    handleMarketplaceInstallSuccess(successAction)
                } catch {
                    if !Task.isCancelled && marketplaceInstallRunID == runID {
                        errorNotice = error.localizedDescription
                    }
                }
            }
        }
    }

    // MARK: - Actions: Tab 3 Showcase & Changelog (#42)

    private func triggerWorkspaceShowcaseScan() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let projectName = workspace.workspaceDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? capturedRoot.lastPathComponent
            : workspace.workspaceDisplayName

        showcaseScanTask?.cancel()
        showcaseScanRunID &+= 1
        let runID = showcaseScanRunID
        isScanningShowcase = true
        errorNotice = nil

        showcaseScanTask = Task { @MainActor in
            defer {
                if showcaseScanRunID == runID {
                    isScanningShowcase = false
                    showcaseScanTask = nil
                }
            }

            let detached = Task.detached(priority: .utility) { () -> (ProjectShowcaseStats, String, Bool) in
                let scan = EcosystemWorkspaceHelper.scanWorkspaceForShowcase(root: capturedRoot, rootCanon: capturedRootCanon)
                let stats = ShowcaseCardCore.analyzeWorkspaceFiles(scan.files, projectName: projectName)
                let mermaid = ShowcaseCardCore.generateMermaidArchitecture(
                    projectName: stats.projectName,
                    relativePaths: scan.files.map(\.relativePath),
                    maxNodes: 24
                )
                return (stats, mermaid, scan.truncated)
            }

            let (stats, mermaid, truncated) = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  showcaseScanRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            showcaseStats = stats
            showcaseMermaid = mermaid
            showcaseTruncated = truncated
            hasScannedShowcase = true
            refreshCachedShowcaseCardImage()
        }
    }

    private func refreshCachedShowcaseCardImage() {
        renderedShowcaseImage = ShowcaseCardImageRenderer.renderCardImage(
            stats: showcaseStats,
            versionTag: showcaseVersionTag,
            tagline: showcaseTagline,
            accentHex: activeAccentHex
        )
    }

    private func copyShowcasePNG() {
        let fresh = ShowcaseCardImageRenderer.renderCardImage(
            stats: showcaseStats,
            versionTag: showcaseVersionTag,
            tagline: showcaseTagline,
            accentHex: activeAccentHex
        )
        renderedShowcaseImage = fresh
        if let png = fresh.pngData() {
            UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        } else {
            UIPasteboard.general.image = fresh
        }
        errorNotice = nil
        actionNotice = L10n.tr("Đã sao chép ảnh Showcase PNG 1200×630!", "Copied 1200×630 Showcase PNG to clipboard!")
    }

    private func saveShowcasePNGToPhotos() {
        let fresh = ShowcaseCardImageRenderer.renderCardImage(
            stats: showcaseStats,
            versionTag: showcaseVersionTag,
            tagline: showcaseTagline,
            accentHex: activeAccentHex
        )
        renderedShowcaseImage = fresh
        guard let pngData = fresh.pngData() else {
            errorNotice = L10n.tr("Không thể mã hóa ảnh PNG.", "Failed to encode PNG image.")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    errorNotice = L10n.tr(
                        "Chưa có quyền lưu Ảnh. Hãy cấp quyền trong Cài đặt iOS.",
                        "Photo Library add permission denied in iOS Settings."
                    )
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: pngData, options: nil)
            }) { success, error in
                Task { @MainActor in
                    if success {
                        errorNotice = nil
                        actionNotice = L10n.tr("Đã lưu ảnh Showcase PNG 1200×630 vào Thư viện Ảnh!", "Saved lossless 1200×630 Showcase PNG to Photos!")
                    } else {
                        errorNotice = L10n.tr("Không thể lưu Ảnh: ", "Failed saving to Photos: ") + (error?.localizedDescription ?? "Unknown error")
                    }
                }
            }
        }
    }

    // MARK: - Lifecycle & Shared UI Components

    private func handleWorkspaceChanged() {
        marketplaceInstallTask?.cancel()
        marketplaceInstallTask = nil
        marketplaceInstallRunID &+= 1
        isInstallingItem = false
        if case .overwriteMarketplaceFiles = activeAlert {
            activeAlert = nil
        }

        showcaseScanTask?.cancel()
        showcaseScanTask = nil
        showcaseScanRunID &+= 1
        isScanningShowcase = false
        hasScannedShowcase = false
        renderedShowcaseImage = nil

        if selectedTab == .showcase {
            triggerWorkspaceShowcaseScan()
        }
    }

    private func cancelAllBackgroundTasks() {
        gatewayFetchTask?.cancel()
        gatewayFetchTask = nil
        gatewayFetchRunID &+= 1
        isCheckingGateway = false

        sandboxOpTask?.cancel()
        sandboxOpTask = nil
        sandboxOpRunID &+= 1
        isRunningSandboxOp = false

        marketplaceFetchTask?.cancel()
        marketplaceFetchTask = nil
        marketplaceFetchRunID &+= 1
        isFetchingCatalog = false

        marketplaceInstallTask?.cancel()
        marketplaceInstallTask = nil
        marketplaceInstallRunID &+= 1
        isInstallingItem = false

        showcaseScanTask?.cancel()
        showcaseScanTask = nil
        showcaseScanRunID &+= 1
        isScanningShowcase = false
    }

    @ViewBuilder
    private func openCoreInfoCard(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.accentColor)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func sectionHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundColor(.accentColor)
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
        }
    }

    @ViewBuilder
    private func labeledTextField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        isMonospaced: Bool = false,
        keyboardType: UIKeyboardType = .default
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.secondary)
            TextField(placeholder, text: text)
                .font(isMonospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 13))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(keyboardType)
                .padding(9)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)
        }
    }

    @ViewBuilder
    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16))
            .foregroundColor(color)
            .cornerRadius(6)
    }

    @ViewBuilder
    private func metricMiniPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .tertiarySystemGroupedBackground))
        .cornerRadius(8)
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
