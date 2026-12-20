import Darwin
import Foundation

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
            return L10n.tr("Phản hồi vượt quá giới hạn \(kb) KB.", "Response exceeded {0} KB safety limit.", values: ["\(kb)"])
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
                "Blocked connection to non-public or unverified peer IP ({0}).", values: ["\(target)"])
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

enum EcosystemHTTPClient {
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

struct ShowcaseScanResult: Sendable {
    let files: [(relativePath: String, lineCount: Int)]
    let truncated: Bool
}
