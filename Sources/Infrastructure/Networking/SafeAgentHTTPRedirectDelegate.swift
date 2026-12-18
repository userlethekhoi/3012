import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

final class SafeAgentHTTPRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    let allowedLiveServerPort: Int?
    let originalScheme: String
    let originalHost: String
    let originalPort: Int?
    let initialWasLocalhost: Bool

    private let stateLock = NSLock()
    private var _didBlockUnsafeRedirect = false
    private var _blockedRedirectTarget: String?
    private var _didFinishMetrics = false
    private var _didConnectToNonPublicIP = false
    private var _blockedPeerIP: String?
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    var didBlockUnsafeRedirect: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didBlockUnsafeRedirect
    }

    var blockedRedirectTarget: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _blockedRedirectTarget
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

    private func markBlockedRedirect(_ target: String) {
        stateLock.lock()
        _didBlockUnsafeRedirect = true
        _blockedRedirectTarget = target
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

    private static func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    init(allowedLiveServerPort: Int?, originalURL: URL, initialWasLocalhost: Bool) {
        self.allowedLiveServerPort = allowedLiveServerPort
        self.originalScheme = originalURL.scheme?.lowercased() ?? ""
        self.originalHost = originalURL.host?.lowercased() ?? ""
        self.originalPort = Self.effectivePort(for: originalURL)
        self.initialWasLocalhost = initialWasLocalhost
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url else {
            markBlockedRedirect("(missing redirect URL)")
            completionHandler(nil)
            return
        }
        let targetAbsolute = targetURL.absoluteString
        let effectiveLivePort = initialWasLocalhost ? allowedLiveServerPort : nil
        guard AgentToolkitV3Core.isAllowedAgentHTTPURL(targetAbsolute, allowedLiveServerPort: effectiveLivePort),
              let targetHost = targetURL.host?.lowercased(),
              !targetHost.isEmpty else {
            markBlockedRedirect(targetAbsolute)
            completionHandler(nil)
            return
        }
        let targetScheme = targetURL.scheme?.lowercased() ?? ""
        let isLoopbackLive = (targetScheme == "http")
            && (targetHost == "127.0.0.1" || targetHost == "localhost")
        if !isLoopbackLive {
            guard OnDeviceAgentService.resolveAndValidatePublicHost(targetHost) else {
                markBlockedRedirect(targetAbsolute)
                completionHandler(nil)
                return
            }
        }
        let targetPort = Self.effectivePort(for: targetURL)
        var sanitized = request
        if targetScheme != originalScheme || targetHost != originalHost || targetPort != originalPort {
            let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            let nextMethod = (request.httpMethod ?? "GET").uppercased()
            let isSafeReadMethod = (origMethod == "GET" || origMethod == "HEAD")
                && (nextMethod == "GET" || nextMethod == "HEAD")
            if !isSafeReadMethod || request.httpBody != nil || request.httpBodyStream != nil {
                markBlockedRedirect(targetAbsolute)
                completionHandler(nil)
                return
            }
            let sensitiveSubstrings = ["auth", "token", "key", "secret", "cookie"]
            if let existingHeaders = sanitized.allHTTPHeaderFields {
                for headerName in existingHeaders.keys {
                    let lowered = headerName.lowercased()
                    if lowered == "proxy-authorization"
                        || sensitiveSubstrings.contains(where: { lowered.contains($0) }) {
                        sanitized.setValue(nil, forHTTPHeaderField: headerName)
                    }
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
            let txURL = transaction.request.url
            let txHost = txURL?.host?.lowercased() ?? ""
            let txIsAllowedLoopback = initialWasLocalhost
                && txURL?.scheme?.lowercased() == "http"
                && (txHost == "127.0.0.1" || txHost == "localhost")
                && allowedLiveServerPort != nil
                && txURL?.port == allowedLiveServerPort
            if txIsAllowedLoopback {
                guard let canonical = OnDeviceAgentService.canonicalIPAddressString(rawAddress),
                      canonical == "127.0.0.1" || canonical == "::1" || canonical == "::ffff:127.0.0.1" else {
                    blockedIP = rawAddress
                    break
                }
                verifiedPeerCount += 1
                continue
            }
            if !OnDeviceAgentService.isPublicIPAddressString(rawAddress) {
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
