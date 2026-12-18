import Combine
import Darwin
import Foundation
import CryptoKit
import ZIPFoundation

final class TheosRedirectValidatingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    private let stateLock = NSLock()
    private var _didConnectToBlockedPeerIP = false
    private var _didFinishMetrics = false
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    var didConnectToBlockedPeerIP: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didConnectToBlockedPeerIP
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

    private func recordMetricsCheck(blocked: Bool) {
        stateLock.lock()
        if blocked {
            _didConnectToBlockedPeerIP = true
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

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        Self.validateRedirect(
            task: task,
            response: response,
            newRequest: request,
            completionHandler: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        var blocked = false
        for tx in metrics.transactionMetrics {
            guard let rawAddress = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAddress.isEmpty else {
                continue
            }
            if !Self.isAllowedPeerIPAddress(rawAddress) {
                blocked = true
                break
            }
        }
        if blocked {
            task.cancel()
        }
        recordMetricsCheck(blocked: blocked)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        drainMetricsWaiters()
    }

    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int
    }

    static func validateRedirect(
        task: URLSessionTask,
        response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url,
              let targetScheme = targetURL.scheme?.lowercased(),
              targetScheme == "https" || targetScheme == "http",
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

        guard isAllowedRedirectHost(rawTargetHost) else {
            completionHandler(nil)
            return
        }

        var sanitized = request
        let targetOrigin = normalizedOrigin(for: targetURL)
        let origOrigin = origURL.map(normalizedOrigin(for:))
        let prevOrigin = prevURL.map(normalizedOrigin(for:))
        let isCrossOrigin = (origOrigin != nil && origOrigin != targetOrigin)
            || (prevOrigin != nil && prevOrigin != targetOrigin)
        if isCrossOrigin {
            let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            let nextMethod = (request.httpMethod ?? "GET").uppercased()
            let isSafeRead = (origMethod == "GET" || origMethod == "HEAD") && (nextMethod == "GET" || nextMethod == "HEAD")
            if !isSafeRead || request.httpBody != nil || request.httpBodyStream != nil {
                completionHandler(nil)
                return
            }
            let sensitive: Set<String> = ["x-device-id", "x-3012-pro-token", "authorization", "cookie"]
            if let headers = sanitized.allHTTPHeaderFields {
                for key in headers.keys where sensitive.contains(key.lowercased()) {
                    sanitized.setValue(nil, forHTTPHeaderField: key)
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "X-Device-ID")
            sanitized.setValue(nil, forHTTPHeaderField: "X-3012-Pro-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }

    private static func normalizedOrigin(for url: URL) -> Origin {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let defaultPort = (scheme == "https") ? 443 : 80
        let port = url.port ?? defaultPort
        return Origin(scheme: scheme, host: host, port: port)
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

    private static func isBlockedMetadataOrLinkLocalIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        if b0 == 169 && b1 == 254 { return true } // 169.254.0.0/16 link-local & cloud metadata (169.254.169.254)
        if b0 == 0 { return true } // 0.0.0.0/8 unspecified
        if ip == 0x6464_64C8 { return true } // 100.100.100.200 cloud metadata
        return false
    }

    private static func isBlockedMetadataOrLinkLocalIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return true }
        if bytes.allSatisfy({ $0 == 0 }) { return true } // ::
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true } // fe80::/10 link-local
        // AWS IPv6 IMDS fd00:ec2::254
        if bytes[0] == 0xFD && bytes[1] == 0x00 && bytes[2] == 0x0E && bytes[3] == 0xC2
            && bytes[4..<14].allSatisfy({ $0 == 0 }) && bytes[14] == 0x02 && bytes[15] == 0x54 {
            return true
        }
        // IPv4-mapped IPv6 ::ffff:a.b.c.d
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // IPv4-translated ::ffff:0:0:0/96 (SIIT)
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // IPv4-compatible IPv6 ::a.b.c.d (::/96, preserving ::1 loopback for local self-hosted builds)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) {
            let isLoopback = bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0 && bytes[15] == 1
            if !isLoopback {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        // NAT64 local-use 64:ff9b:1::/48 (RFC 8215, block unconditionally) and well-known 64:ff9b::/96 (RFC 6052)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 {
                return true
            }
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        // 6to4 2002::/16 (embedded IPv4 in bytes 2..5)
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isBlockedMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        return false
    }

    static func isAllowedPeerIPAddress(_ rawAddress: String) -> Bool {
        let clean = cleanHostLiteral(rawAddress)
        guard !clean.isEmpty else { return false }
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, clean, &v4) == 1 {
            return !isBlockedMetadataOrLinkLocalIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, clean, &v6) == 1 {
            return !isBlockedMetadataOrLinkLocalIPv6(v6)
        }
        return false
    }

    static func isAllowedRedirectHost(_ rawHost: String) -> Bool {
        let host = cleanHostLiteral(rawHost)
        guard !host.isEmpty else { return false }
        if host == "metadata.google.internal"
            || host == "metadata.goog"
            || host.hasSuffix(".metadata.google.internal")
            || host.hasSuffix(".metadata.goog")
            || host == "metadata"
            || host == "instance-data" {
            return false
        }

        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return !isBlockedMetadataOrLinkLocalIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return !isBlockedMetadataOrLinkLocalIPv6(v6)
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(host, nil, &hints, &resultPtr)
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
                if isBlockedMetadataOrLinkLocalIPv4(sin.sin_addr) { return false }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                if isBlockedMetadataOrLinkLocalIPv6(sin6.sin6_addr) { return false }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }
}

final class TheosBoundedUploadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxResponseBytes: Int
    let redirectDelegate: TheosRedirectValidatingDelegate
    private let lock = NSLock()
    private var response: URLResponse?
    private var buffer = Data()
    private var exceededLimit = false
    private var isResolved = false
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var pendingResult: Result<(Data, URLResponse), Error>?
    private weak var activeTask: URLSessionUploadTask?

    init(maxResponseBytes: Int, redirectDelegate: TheosRedirectValidatingDelegate) {
        self.maxResponseBytes = maxResponseBytes
        self.redirectDelegate = redirectDelegate
    }

    func attach(task: URLSessionUploadTask, continuation: CheckedContinuation<(Data, URLResponse), Error>) {
        lock.lock()
        if isResolved {
            let result = pendingResult ?? .failure(CancellationError())
            pendingResult = nil
            lock.unlock()
            task.cancel()
            continuation.resume(with: result)
            return
        }
        if Task.isCancelled {
            isResolved = true
            lock.unlock()
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.activeTask = task
        self.continuation = continuation
        lock.unlock()
        task.resume()
    }

    func cancel() {
        lock.lock()
        let shouldResolve = !isResolved
        isResolved = true
        let task = activeTask
        activeTask = nil
        let cont = continuation
        continuation = nil
        if shouldResolve && cont == nil {
            pendingResult = .failure(CancellationError())
        }
        lock.unlock()
        task?.cancel()
        if shouldResolve {
            cont?.resume(throwing: CancellationError())
        }
    }

    private func resolve(_ result: Result<(Data, URLResponse), Error>) {
        lock.lock()
        guard !isResolved else {
            lock.unlock()
            return
        }
        isResolved = true
        let cont = continuation
        continuation = nil
        activeTask = nil
        if cont == nil {
            pendingResult = result
        }
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        redirectDelegate.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: request,
            completionHandler: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        redirectDelegate.urlSession(session, task: task, didFinishCollecting: metrics)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if response.expectedContentLength > Int64(maxResponseBytes) {
            lock.lock()
            self.response = response
            self.exceededLimit = true
            self.buffer.removeAll(keepingCapacity: false)
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        lock.lock()
        self.response = response
        self.buffer.removeAll(keepingCapacity: false)
        if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxResponseBytes) {
            self.buffer.reserveCapacity(Int(response.expectedContentLength))
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if exceededLimit || isResolved {
            lock.unlock()
            dataTask.cancel()
            return
        }
        if buffer.count + data.count > maxResponseBytes {
            exceededLimit = true
            buffer.removeAll(keepingCapacity: false)
            lock.unlock()
            dataTask.cancel()
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        redirectDelegate.urlSession(session, task: task, didCompleteWithError: error)
        lock.lock()
        let wasExceeded = exceededLimit
        let capturedData = buffer
        let capturedResponse = response ?? task.response
        buffer.removeAll(keepingCapacity: false)
        lock.unlock()

        if wasExceeded {
            resolve(.failure(NSError(
                domain: "TheosBuildService",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "Build server response exceeds 8 MiB limit."]
            )))
            return
        }
        if redirectDelegate.didConnectToBlockedPeerIP {
            resolve(.failure(NSError(
                domain: "TheosBuildService",
                code: -1003,
                userInfo: [NSLocalizedDescriptionKey: "Blocked connection to link-local or cloud metadata address."]
            )))
            return
        }
        if let error {
            resolve(.failure(error))
            return
        }
        guard let capturedResponse else {
            resolve(.failure(URLError(.badServerResponse)))
            return
        }
        resolve(.success((capturedData, capturedResponse)))
    }
}

final class TheosBoundedDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Outcome: Sendable {
        case downloaded(statusCode: Int, contentType: String?, fileURL: URL)
        case exceededSizeLimit
    }

    private let maxBytes: Int64
    private let stagingURL: URL
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Outcome, Error>?
    private var pendingResult: Result<Outcome, Error>?
    private var isResolved = false
    private var exceededLimit = false
    private var blockedPeerIP = false
    private var movedToStaging = false
    private var moveError: Error?
    private weak var activeTask: URLSessionDownloadTask?

    init(maxBytes: Int64, stagingURL: URL) {
        self.maxBytes = maxBytes
        self.stagingURL = stagingURL
    }

    func attach(task: URLSessionDownloadTask, continuation: CheckedContinuation<Outcome, Error>) {
        lock.lock()
        if isResolved {
            let result = pendingResult ?? .failure(CancellationError())
            pendingResult = nil
            lock.unlock()
            task.cancel()
            continuation.resume(with: result)
            return
        }
        if Task.isCancelled {
            isResolved = true
            lock.unlock()
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.activeTask = task
        self.continuation = continuation
        lock.unlock()
        task.resume()
    }

    func cancel() {
        lock.lock()
        let shouldResolve = !isResolved
        isResolved = true
        let task = activeTask
        activeTask = nil
        let cont = continuation
        continuation = nil
        if shouldResolve && cont == nil {
            pendingResult = .failure(CancellationError())
        }
        lock.unlock()
        task?.cancel()
        try? FileManager.default.removeItem(at: stagingURL)
        if shouldResolve {
            cont?.resume(throwing: CancellationError())
        }
    }

    private func resolve(_ result: Result<Outcome, Error>) {
        lock.lock()
        guard !isResolved else {
            lock.unlock()
            try? FileManager.default.removeItem(at: stagingURL)
            return
        }
        isResolved = true
        let cont = continuation
        continuation = nil
        activeTask = nil
        if cont == nil {
            pendingResult = result
        }
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        for tx in metrics.transactionMetrics {
            guard let rawAddress = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAddress.isEmpty else {
                continue
            }
            if !TheosRedirectValidatingDelegate.isAllowedPeerIPAddress(rawAddress) {
                lock.lock()
                blockedPeerIP = true
                lock.unlock()
                task.cancel()
                return
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        TheosRedirectValidatingDelegate.validateRedirect(
            task: task,
            response: response,
            newRequest: request,
            completionHandler: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxBytes || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxBytes) {
            lock.lock()
            exceededLimit = true
            lock.unlock()
            downloadTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        lock.lock()
        let alreadyDone = isResolved
        lock.unlock()
        if alreadyDone {
            try? FileManager.default.removeItem(at: location)
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse,
           http.expectedContentLength > maxBytes {
            lock.lock()
            exceededLimit = true
            lock.unlock()
            try? FileManager.default.removeItem(at: location)
            return
        }
        let diskSize = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value ?? 0
        if diskSize > maxBytes {
            lock.lock()
            exceededLimit = true
            lock.unlock()
            try? FileManager.default.removeItem(at: location)
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
            try fm.moveItem(at: location, to: stagingURL)
            lock.lock()
            if isResolved {
                lock.unlock()
                try? fm.removeItem(at: stagingURL)
                return
            }
            movedToStaging = true
            lock.unlock()
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let wasExceeded = exceededLimit
        let wasBlockedPeer = blockedPeerIP
        let didMove = movedToStaging
        let capturedMoveError = moveError
        lock.unlock()

        if wasBlockedPeer {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.failure(NSError(
                domain: "TheosBuildService",
                code: -1003,
                userInfo: [NSLocalizedDescriptionKey: "Blocked download from link-local or cloud metadata address."]
            )))
            return
        }
        if wasExceeded {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.success(.exceededSizeLimit))
            return
        }
        if let error {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.failure(error))
            return
        }
        if let capturedMoveError {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.failure(capturedMoveError))
            return
        }
        guard didMove, let http = task.response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: stagingURL)
            resolve(.failure(URLError(.badServerResponse)))
            return
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        resolve(.success(.downloaded(statusCode: http.statusCode, contentType: contentType, fileURL: stagingURL)))
    }
}
