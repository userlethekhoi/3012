import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

final class AIProviderRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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
        var completedAt: CFAbsoluteTime? = nil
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
        let now = CFAbsoluteTimeGetCurrent()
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

    private func pruneCompletedStatesLocked(now: CFAbsoluteTime) {
        let ttl: CFAbsoluteTime = 15.0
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
        timeoutNanoseconds: UInt64 = 2_000_000_000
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

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        let origHost = task.originalRequest?.url?.host ?? ""
        let originalWasPublic = !origHost.isEmpty && !Self.isNonPublicOrLocalHostLiteral(origHost)
        var blockedIP: String? = nil
        for tx in metrics.transactionMetrics {
            guard let rawAddress = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAddress.isEmpty else {
                continue
            }
            if Self.isCloudMetadataOrLinkLocalIPString(rawAddress) {
                blockedIP = rawAddress
                break
            }
            if originalWasPublic && !Self.isPublicIPAddressString(rawAddress) {
                blockedIP = rawAddress
                break
            }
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

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let origMethod = task.originalRequest?.httpMethod?.uppercased()
        let nextMethod = request.httpMethod?.uppercased()
        if origMethod == "HEAD" || nextMethod == "HEAD" {
            completionHandler(nil)
            return
        }

        guard let targetURL = request.url,
              let targetScheme = targetURL.scheme?.lowercased(),
              (targetScheme == "http" || targetScheme == "https"),
              targetURL.user == nil,
              targetURL.password == nil,
              let rawTargetHost = targetURL.host,
              !rawTargetHost.isEmpty else {
            completionHandler(nil)
            return
        }

        let origURL = task.originalRequest?.url
        let prevURL = response.url
        let origScheme = origURL?.scheme?.lowercased()
        let prevScheme = prevURL?.scheme?.lowercased()
        if (origScheme == "https" || prevScheme == "https") && targetScheme != "https" {
            completionHandler(nil)
            return
        }

        if Self.isCloudMetadataHost(rawTargetHost) {
            completionHandler(nil)
            return
        }

        let origHost = origURL?.host ?? prevURL?.host ?? ""
        let originalWasPublic = !origHost.isEmpty && !Self.isNonPublicOrLocalHostLiteral(origHost)
        if originalWasPublic && !Self.isSafePublicHost(rawTargetHost) {
            completionHandler(nil)
            return
        }

        let targetHostNorm = Self.cleanHostLiteral(rawTargetHost)
        let targetPort = Self.effectivePort(for: targetURL)
        let origCrossOrigin = origURL.map {
            ($0.scheme?.lowercased() ?? "") != targetScheme
                || Self.cleanHostLiteral($0.host ?? "") != targetHostNorm
                || Self.effectivePort(for: $0) != targetPort
        } ?? true
        let prevCrossOrigin = prevURL.map {
            ($0.scheme?.lowercased() ?? "") != targetScheme
                || Self.cleanHostLiteral($0.host ?? "") != targetHostNorm
                || Self.effectivePort(for: $0) != targetPort
        } ?? true

        if origCrossOrigin || prevCrossOrigin {
            let isMutatingOrHasBody = (origMethod != "GET" && origMethod != nil)
                || (nextMethod != "GET" && nextMethod != nil)
                || request.httpBody != nil
                || request.httpBodyStream != nil
            if isMutatingOrHasBody {
                completionHandler(nil)
                return
            }

            var sanitized = request
            let blockedExact: Set<String> = [
                "authorization",
                "proxy-authorization",
                "cookie",
                "x-api-key",
                "x-goog-api-key",
                "chatgpt-account-id"
            ]
            let sensitiveSubstrings = ["auth", "token", "key", "secret", "cookie"]
            if let existing = sanitized.allHTTPHeaderFields {
                for headerName in existing.keys {
                    let lowered = headerName.lowercased()
                    if blockedExact.contains(lowered)
                        || sensitiveSubstrings.contains(where: { lowered.contains($0) }) {
                        sanitized.setValue(nil, forHTTPHeaderField: headerName)
                    }
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
            sanitized.setValue(nil, forHTTPHeaderField: "x-api-key")
            sanitized.setValue(nil, forHTTPHeaderField: "x-goog-api-key")
            sanitized.setValue(nil, forHTTPHeaderField: "ChatGPT-Account-Id")
            completionHandler(sanitized)
            return
        }

        completionHandler(request)
    }

    private static func effectivePort(for url: URL) -> Int {
        if let port = url.port { return port }
        return url.scheme?.lowercased() == "https" ? 443 : 80
    }

    private static func cleanHostLiteral(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIdx = host.firstIndex(of: "%") {
            host = String(host[..<zoneIdx])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    static func isCloudMetadataHost(_ rawHost: String) -> Bool {
        let host = cleanHostLiteral(rawHost)
        guard !host.isEmpty else { return false }
        if host == "169.254.169.254"
            || host == "169.254.170.2"
            || host == "100.100.100.200"
            || host == "fd00:ec2::254"
            || host == "metadata"
            || host == "metadata.google.internal"
            || host == "metadata.goog"
            || host == "instance-data"
            || host.hasSuffix(".metadata.google.internal")
            || host.hasSuffix(".metadata.goog") {
            return true
        }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return isCloudMetadataOrLinkLocalIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return isCloudMetadataOrLinkLocalIPv6(v6)
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(host, nil, &hints, &resultPtr)
        if status == 0, let first = resultPtr {
            defer { Darwin.freeaddrinfo(first) }
            var cursor: UnsafeMutablePointer<addrinfo>? = first
            while let current = cursor {
                cursor = current.pointee.ai_next
                guard let sa = current.pointee.ai_addr else { continue }
                if current.pointee.ai_family == AF_INET,
                   Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                    var sin = sockaddr_in()
                    Darwin.memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                    if isCloudMetadataOrLinkLocalIPv4(sin.sin_addr) {
                        return true
                    }
                } else if current.pointee.ai_family == AF_INET6,
                          Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                    var sin6 = sockaddr_in6()
                    Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                    if isCloudMetadataOrLinkLocalIPv6(sin6.sin6_addr) {
                        return true
                    }
                }
            }
        }
        #endif
        return false
    }

    static func isNonPublicOrLocalHostLiteral(_ rawHost: String) -> Bool {
        let host = cleanHostLiteral(rawHost)
        guard !host.isEmpty else { return true }
        let blockedExact: Set<String> = [
            "localhost", "localhost.localdomain", "ip6-localhost", "ip6-loopback",
            "metadata", "metadata.google.internal", "metadata.goog", "instance-data",
            "kubernetes", "kubernetes.default", "kubernetes.default.svc"
        ]
        if blockedExact.contains(host) { return true }
        let blockedSuffixes = [
            ".localhost", ".local", ".internal", ".localdomain",
            ".home.arpa", ".lan", ".intranet", ".corp", ".localnet"
        ]
        if blockedSuffixes.contains(where: { host.hasSuffix($0) }) { return true }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return !isPublicIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return !isPublicIPv6(v6)
        }
        #endif
        if !host.contains(".") { return true }
        return false
    }

    private static func isCloudMetadataOrLinkLocalIPString(_ rawAddress: String) -> Bool {
        let host = cleanHostLiteral(rawAddress)
        guard !host.isEmpty else { return false }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return isCloudMetadataOrLinkLocalIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return isCloudMetadataOrLinkLocalIPv6(v6)
        }
        #endif
        return false
    }

    private static func isPublicIPAddressString(_ rawAddress: String) -> Bool {
        let host = cleanHostLiteral(rawAddress)
        guard !host.isEmpty else { return false }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return isPublicIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return isPublicIPv6(v6)
        }
        return false
        #else
        return AgentToolkitV3Core.isAllowedAgentHTTPURL("https://\(host)", allowedLiveServerPort: nil)
        #endif
    }

    #if canImport(Darwin)
    private static func isCloudMetadataOrLinkLocalIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        let b2 = (ip >> 8) & 0xFF
        let b3 = ip & 0xFF
        if b0 == 169 && b1 == 254 { return true }
        if b0 == 100 && b1 == 100 && b2 == 100 && b3 == 200 { return true }
        return false
    }

    private static func isCloudMetadataOrLinkLocalIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return false }
        // Link-local fe80::/10
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
        // AWS IMDSv2 IPv6 fd00:ec2::254
        if bytes[0] == 0xFD && bytes[1] == 0x00 && bytes[2] == 0x0E && bytes[3] == 0xC2
            && bytes[4..<14].allSatisfy({ $0 == 0 })
            && bytes[14] == 0x02 && bytes[15] == 0x54 {
            return true
        }
        // IPv4-mapped ::ffff:0:0/96
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // IPv4-translated ::ffff:0:0:0/96 (SIIT)
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // IPv4-compatible ::/96 (excluding :: and ::1)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            if v4 > 1 {
                return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        // NAT64 local-use 64:ff9b:1::/48 (RFC 8215, block unconditionally) and well-known 64:ff9b::/96 (RFC 6052)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 {
                return true
            }
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        // 6to4 2002::/16 (embedded IPv4 in bytes 2..5)
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        return false
    }

    private static func isPublicIPv4(_ addr: in_addr) -> Bool {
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

    private static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return false }
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false }
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return false }
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 { return false }
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 { return false } // Teredo 2001::/32
        if (bytes[0] & 0xFE) == 0xFC { return false }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return false }
        if bytes[0] == 0xFF { return false }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false }
        if bytes[0] == 0x01 && bytes[1] == 0x00 && bytes[2..<8].allSatisfy({ $0 == 0 }) { return false }
        return true
    }
    #endif

    static func isSafePublicHost(_ rawHost: String) -> Bool {
        let host = cleanHostLiteral(rawHost)
        guard !host.isEmpty, !isNonPublicOrLocalHostLiteral(host) else { return false }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return isPublicIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return isPublicIPv6(v6)
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(host, "443", &hints, &resultPtr)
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
        #else
        return AgentToolkitV3Core.isAllowedAgentHTTPURL("https://\(host)", allowedLiveServerPort: nil)
        #endif
    }
}

// MARK: - Generic Provider Client (model discovery + realtime streaming)
