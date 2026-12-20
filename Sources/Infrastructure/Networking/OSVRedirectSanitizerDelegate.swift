import Darwin
import Foundation

// MARK: - Strict Redirect-Sanitized Delegate for OSV.dev API (#33)

final class OSVRedirectSanitizerDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

enum OSVAuditOutcome: Sendable {
    case success([DependencyVulnerability])
    case httpError(Int)
    case invalidPayload
    case responseTooLarge(Int)
}

enum OSVBoundedFetchError: LocalizedError {
    case responseTooLarge(Int)
    case unsafeRemoteHost(String)

    var errorDescription: String? {
        switch self {
        case .responseTooLarge(let limit):
            let kb = max(1, limit / 1024)
            return L10n.tr(
                "Phản hồi OSV.dev vượt quá giới hạn \(kb) KiB.",
                "OSV.dev response exceeded {0} KiB safety limit.", values: ["\(kb)"])
        case .unsafeRemoteHost(let target):
            return L10n.tr(
                "Đã chặn kết nối OSV.dev tới máy chủ/IP không hợp lệ (\(target)).",
                "Blocked OSV.dev connection to invalid or non-public host/IP ({0}).", values: ["\(target)"])
        }
    }
}
