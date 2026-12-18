import Combine
import Darwin
import Foundation

private enum PowerToolsHTTPClientError: LocalizedError {
    case invalidURL
    case responseTooLarge(Int)
    case unsafeRemoteHost(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid HTTP/HTTPS URL"
        case .responseTooLarge(let limit):
            let mb = max(1, limit / (1024 * 1024))
            return "Response exceeds \(mb) MiB safety limit"
        case .unsafeRemoteHost(let target):
            return "Blocked non-public or unverified remote host/IP (\(target))"
        }
    }
}

enum PowerToolsNetworkSecurity {
    private static let safeCrossOriginHeaders: Set<String> = [
        "accept",
        "accept-encoding",
        "accept-language",
        "cache-control",
        "content-type",
        "pragma",
        "user-agent"
    ]

    static func isSafeCrossOriginHeaderName(_ name: String) -> Bool {
        safeCrossOriginHeaders.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func isPublicHost(_ rawHost: String) -> Bool {
        var clean = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean.hasPrefix("[") && clean.hasSuffix("]") {
            clean = String(clean.dropFirst().dropLast())
        }
        if let pctIdx = clean.firstIndex(of: "%") {
            clean = String(clean[..<pctIdx])
        }
        guard !clean.isEmpty else { return false }
        if clean.contains(":") {
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(clean)]/")
        }
        return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(clean)/")
    }

    static func isPublicHostURL(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty else { return false }
        return isPublicHost(host)
    }

    static func isPublicIPAddress(_ rawIP: String) -> Bool {
        var clean = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("[") && clean.hasSuffix("]") {
            clean = String(clean.dropFirst().dropLast())
        }
        if let pctIdx = clean.firstIndex(of: "%") {
            clean = String(clean[..<pctIdx])
        }
        guard !clean.isEmpty else { return false }
        if clean.contains(":") {
            var v6 = in6_addr()
            guard Darwin.inet_pton(AF_INET6, clean, &v6) == 1 else { return false }
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(clean)]/")
        }
        var v4 = in_addr()
        guard Darwin.inet_pton(AF_INET, clean, &v4) == 1 else { return false }
        return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(clean)/")
    }

    static func resolveAndValidatePublicHost(_ host: String, port: Int? = nil) -> Bool {
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        guard !cleanHost.isEmpty, isPublicHost(cleanHost) else { return false }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        let servicePort = String(port ?? 443)
        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(cleanHost, servicePort, &hints, &resultPtr)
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
                guard isPublicIPAddress(ip) else { return false }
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
                guard isPublicIPAddress(ip) else { return false }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }

    static func stripSensitiveHeaders(from request: inout URLRequest, extraHeaderNames: Set<String>) {
        var sensitiveLower: Set<String> = [
            "authorization",
            "proxy-authorization",
            "cookie",
            "x-api-key"
        ]
        for name in extraHeaderNames {
            let lowered = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !lowered.isEmpty {
                sensitiveLower.insert(lowered)
            }
        }
        if let headers = request.allHTTPHeaderFields {
            for key in headers.keys where sensitiveLower.contains(key.lowercased()) {
                request.setValue(nil, forHTTPHeaderField: key)
            }
        }
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        request.setValue(nil, forHTTPHeaderField: "X-API-Key")
        for name in extraHeaderNames {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                request.setValue(nil, forHTTPHeaderField: trimmed)
            }
        }
    }
}

private final class PowerToolsHTTPRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    private let initialScheme: String
    private let initialHost: String
    private let initialPort: Int
    let initialWasPublic: Bool
    private let secretHeaderNames: Set<String>

    private let stateLock = NSLock()
    private var _didFinishMetrics = false
    private var _didConnectToNonPublicIP = false
    private var _blockedPeerIP: String?
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    init(initialURL: URL, secretHeaderNames: Set<String> = []) {
        let scheme = initialURL.scheme?.lowercased() ?? ""
        self.initialScheme = scheme
        self.initialHost = initialURL.host?.lowercased() ?? ""
        self.initialPort = initialURL.port ?? (scheme == "https" ? 443 : 80)
        self.initialWasPublic = PowerToolsNetworkSecurity.isPublicHostURL(initialURL)
        self.secretHeaderNames = secretHeaderNames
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
        guard initialWasPublic else { return true }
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
        guard let nextURL = request.url,
              let nextScheme = nextURL.scheme?.lowercased(),
              (nextScheme == "http" || nextScheme == "https"),
              let nextHost = nextURL.host?.lowercased(),
              !nextHost.isEmpty else {
            completionHandler(nil)
            return
        }
        let nextPort = nextURL.port ?? (nextScheme == "https" ? 443 : 80)
        let prevScheme = response.url?.scheme?.lowercased() ?? initialScheme
        let prevHost = response.url?.host?.lowercased() ?? initialHost
        let prevPort = response.url?.port ?? (prevScheme == "https" ? 443 : 80)

        // Block HTTPS -> HTTP downgrade
        if (initialScheme == "https" || prevScheme == "https") && nextScheme != "https" {
            completionHandler(nil)
            return
        }

        // If the initial target was a public host, block redirects into loopback/link-local/metadata/RFC1918/ULA
        if initialWasPublic {
            guard PowerToolsNetworkSecurity.resolveAndValidatePublicHost(nextHost, port: nextPort) else {
                completionHandler(nil)
                return
            }
        }

        let isCrossOrigin = (nextScheme != initialScheme)
            || (nextHost != initialHost)
            || (nextPort != initialPort)
            || (nextScheme != prevScheme)
            || (nextHost != prevHost)
            || (nextPort != prevPort)

        var sanitized = request
        if isCrossOrigin {
            PowerToolsNetworkSecurity.stripSensitiveHeaders(from: &sanitized, extraHeaderNames: secretHeaderNames)
        }
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        guard initialWasPublic else {
            recordMetricsPeerIPCheck(nonPublicIP: nil)
            return
        }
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
            if !PowerToolsNetworkSecurity.isPublicIPAddress(rawAddress) {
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

enum PowerToolsBoundedHTTPClient {
    static let maxResponseBytes: Int = 2 * 1024 * 1024
    static let maxPreviewBytes: Int = 64 * 1024

    static func perform(
        _ request: URLRequest,
        secretHeaderNames: Set<String> = [],
        maxBytes: Int = PowerToolsBoundedHTTPClient.maxResponseBytes
    ) async throws -> (statusCode: Int, data: Data) {
        guard let initialURL = request.url,
              let scheme = initialURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let initialHost = initialURL.host,
              !initialHost.isEmpty else {
            throw PowerToolsHTTPClientError.invalidURL
        }

        let initialWasPublic = PowerToolsNetworkSecurity.isPublicHostURL(initialURL)
        if initialWasPublic {
            let initialPort = initialURL.port ?? (scheme == "https" ? 443 : 80)
            let hostToResolve = initialHost
            let dnsOK = await Task.detached(priority: .userInitiated) {
                PowerToolsNetworkSecurity.resolveAndValidatePublicHost(hostToResolve, port: initialPort)
            }.value
            try Task.checkCancellation()
            guard dnsOK else {
                throw PowerToolsHTTPClientError.unsafeRemoteHost(initialHost)
            }
        }

        var effectiveSecretHeaders = secretHeaderNames
        if let headers = request.allHTTPHeaderFields {
            for key in headers.keys where !PowerToolsNetworkSecurity.isSafeCrossOriginHeaderName(key) {
                effectiveSecretHeaders.insert(key)
            }
        }
        let config = URLSessionConfiguration.ephemeral
        let reqTimeout = request.timeoutInterval > 0 ? request.timeoutInterval : 20
        config.timeoutIntervalForRequest = max(5, reqTimeout)
        config.timeoutIntervalForResource = max(30, config.timeoutIntervalForRequest + 15)
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let delegate = PowerToolsHTTPRedirectDelegate(
            initialURL: initialURL,
            secretHeaderNames: effectiveSecretHeaders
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

        let (asyncBytes, response) = try await session.bytes(for: request)
        if initialWasPublic,
           let finalURL = response.url,
           !PowerToolsNetworkSecurity.isPublicHostURL(finalURL) {
            asyncBytes.task.cancel()
            throw PowerToolsHTTPClientError.unsafeRemoteHost(finalURL.host ?? initialHost)
        }
        if response.expectedContentLength > Int64(maxBytes) {
            asyncBytes.task.cancel()
            throw PowerToolsHTTPClientError.responseTooLarge(maxBytes)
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
                throw PowerToolsHTTPClientError.responseTooLarge(maxBytes)
            }
            buffer.append(byte)
        }

        try Task.checkCancellation()
        if initialWasPublic {
            let metricsVerified = await delegate.waitForMetricsIfNeeded()
            if !metricsVerified || delegate.didConnectToNonPublicIP {
                let blockedTarget = delegate.blockedPeerIP ?? initialHost
                throw PowerToolsHTTPClientError.unsafeRemoteHost(blockedTarget)
            }
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        completedNormally = true
        return (status, buffer)
    }

    static func formatResponseBodyPreview(
        from data: Data,
        maxPreviewBytes: Int = PowerToolsBoundedHTTPClient.maxPreviewBytes
    ) -> String {
        let rawText: String
        if data.count <= maxPreviewBytes,
           let obj = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let prettyStr = String(data: pretty, encoding: .utf8) {
            rawText = prettyStr
        } else if let text = String(data: data, encoding: .utf8) {
            rawText = text
        } else {
            return "<\(data.count) bytes>"
        }
        return truncateUTF8Preview(rawText, maxBytes: maxPreviewBytes)
    }

    static func truncateUTF8Preview(
        _ text: String,
        maxBytes: Int = PowerToolsBoundedHTTPClient.maxPreviewBytes
    ) -> String {
        let utf8Count = text.utf8.count
        guard utf8Count > maxBytes else { return text }
        var endIdx = text.startIndex
        var byteTotal = 0
        for idx in text.indices {
            let charBytes = text[idx].utf8.count
            if byteTotal + charBytes > maxBytes {
                break
            }
            byteTotal += charBytes
            endIdx = text.index(after: idx)
        }
        let omittedBytes = utf8Count - byteTotal
        return String(text[..<endIdx]) + "\n\n... [Truncated at 64 KiB preview cap; +\(omittedBytes) bytes omitted]"
    }
}
