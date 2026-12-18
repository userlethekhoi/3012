import Darwin
import SwiftUI
import UIKit
import SwiftTerm
import ZIPFoundation

extension SwiftTermTerminalContainer.Coordinator {
    private enum TerminalHTTPError: LocalizedError, Sendable {
        case blockedURL
        case unsafeRemoteIP
        case responseTooLarge(Int)

        var errorDescription: String? {
            switch self {
            case .blockedURL:
                return "Blocked URL scheme, redirect downgrade, or private/internal host"
            case .unsafeRemoteIP:
                return "SSRF security violation: remote IP could not be verified as a public address"
            case .responseTooLarge(let limit):
                if limit >= 1024 * 1024 {
                    return "Download exceeds \(limit / (1024 * 1024)) MiB limit"
                }
                return "Download exceeds \(limit) byte limit"
            }
        }
    }

    private final class TerminalBoundedTransferDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private enum WaiterInstallResult {
            case installed
            case alreadyFinished
            case cancelled
        }

        private let lock = NSLock()
        let maxBytes: Int
        var buffer = Data()
        private var response: URLResponse? = nil
        private var continuation: CheckedContinuation<(Data, URLResponse), Error>? = nil
        private weak var activeTask: URLSessionDataTask? = nil
        private var finished: Bool = false
        private var cancelled: Bool = false
        private var failureError: Error? = nil
        private var _didViolateSecurity: Bool = false
        private var _didFinishMetrics: Bool = false
        private var _didVerifyPublicRemoteIP: Bool = false
        private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

        init(maxBytes: Int) {
            self.maxBytes = maxBytes
        }

        var hasSecurityViolation: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _didViolateSecurity
        }

        var isMetricsPublicIPVerified: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _didFinishMetrics && _didVerifyPublicRemoteIP && !_didViolateSecurity
        }

        func discardBuffer() {
            lock.lock()
            buffer.removeAll(keepingCapacity: false)
            lock.unlock()
        }

        private func hasFinishedMetrics() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return _didFinishMetrics
        }

        private func installMetricsWaiter(_ continuation: CheckedContinuation<Bool, Never>) -> WaiterInstallResult {
            lock.lock()
            if _didFinishMetrics {
                lock.unlock()
                return .alreadyFinished
            }
            if Task.isCancelled {
                lock.unlock()
                return .cancelled
            }
            _metricsWaiters.append(continuation)
            lock.unlock()
            return .installed
        }

        private func markMetricsFinished() {
            lock.lock()
            _didFinishMetrics = true
            let waiters = _metricsWaiters
            _metricsWaiters.removeAll()
            lock.unlock()
            for waiter in waiters {
                waiter.resume(returning: true)
            }
        }

        private func drainMetricsWaiters() {
            lock.lock()
            let waiters = _metricsWaiters
            _metricsWaiters.removeAll()
            let metricsFinished = _didFinishMetrics
            lock.unlock()
            for waiter in waiters {
                waiter.resume(returning: metricsFinished)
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

        func attach(
            continuation: CheckedContinuation<(Data, URLResponse), Error>,
            task: URLSessionDataTask
        ) {
            lock.lock()
            if cancelled || finished {
                finished = true
                lock.unlock()
                task.cancel()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            self.activeTask = task
            lock.unlock()
            task.resume()
        }

        func cancelTransfer() {
            lock.lock()
            cancelled = true
            let task = activeTask
            let cont: CheckedContinuation<(Data, URLResponse), Error>?
            if !finished {
                finished = true
                cont = continuation
                continuation = nil
                buffer.removeAll(keepingCapacity: false)
            } else {
                cont = nil
            }
            let waiters = _metricsWaiters
            _metricsWaiters.removeAll()
            let metricsFinished = _didFinishMetrics
            lock.unlock()
            task?.cancel()
            cont?.resume(throwing: CancellationError())
            for waiter in waiters {
                waiter.resume(returning: metricsFinished)
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            let prevScheme = response.url?.scheme?.lowercased() ?? "https"
            guard let nextURL = request.url,
                  let nextScheme = nextURL.scheme?.lowercased(),
                  !(prevScheme == "https" && nextScheme != "https"),
                  nextScheme == "https",
                  SwiftTermTerminalContainer.Coordinator.isAllowedTerminalHTTPURL(nextURL.absoluteString),
                  let nextHost = nextURL.host,
                  SwiftTermTerminalContainer.Coordinator.resolveAndValidatePublicHost(nextHost, port: nextURL.port) else {
                lock.lock()
                _didViolateSecurity = true
                buffer.removeAll(keepingCapacity: false)
                if failureError == nil {
                    failureError = TerminalHTTPError.blockedURL
                }
                lock.unlock()
                task.cancel()
                completionHandler(nil)
                return
            }
            var sanitized = request
            let prevHost = response.url?.host?.lowercased() ?? ""
            let prevPort = response.url?.port ?? 443
            let nextPort = nextURL.port ?? 443
            if prevHost != nextHost.lowercased() || prevPort != nextPort {
                let strippedLower: Set<String> = ["authorization", "proxy-authorization", "cookie", "x-api-key"]
                if let headers = sanitized.allHTTPHeaderFields {
                    for key in headers.keys where strippedLower.contains(key.lowercased()) {
                        sanitized.setValue(nil, forHTTPHeaderField: key)
                    }
                }
                sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
                sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
                sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
                sanitized.setValue(nil, forHTTPHeaderField: "X-API-Key")
            }
            completionHandler(sanitized)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            if let finalURL = response.url?.absoluteString,
               !SwiftTermTerminalContainer.Coordinator.isAllowedTerminalHTTPURL(finalURL) {
                lock.lock()
                _didViolateSecurity = true
                buffer.removeAll(keepingCapacity: false)
                if failureError == nil {
                    failureError = TerminalHTTPError.blockedURL
                }
                lock.unlock()
                completionHandler(.cancel)
                return
            }
            if response.expectedContentLength > Int64(maxBytes) {
                lock.lock()
                if failureError == nil {
                    failureError = TerminalHTTPError.responseTooLarge(maxBytes)
                }
                lock.unlock()
                completionHandler(.cancel)
                return
            }
            lock.lock()
            self.response = response
            if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxBytes) {
                buffer.reserveCapacity(Int(response.expectedContentLength))
            }
            let shouldCancel = cancelled || finished || _didViolateSecurity
            lock.unlock()
            completionHandler(shouldCancel ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            if finished || cancelled || _didViolateSecurity {
                buffer.removeAll(keepingCapacity: false)
                lock.unlock()
                dataTask.cancel()
                return
            }
            if buffer.count + data.count > maxBytes {
                buffer.removeAll(keepingCapacity: false)
                if failureError == nil {
                    failureError = TerminalHTTPError.responseTooLarge(maxBytes)
                }
                lock.unlock()
                dataTask.cancel()
                return
            }
            buffer.append(data)
            lock.unlock()
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didFinishCollecting metrics: URLSessionTaskMetrics
        ) {
            defer { markMetricsFinished() }

            let txs = metrics.transactionMetrics
            guard !txs.isEmpty else {
                lock.lock()
                _didVerifyPublicRemoteIP = false
                _didViolateSecurity = true
                buffer.removeAll(keepingCapacity: false)
                lock.unlock()
                return
            }

            var sawExplicitNonPublicIP = false
            var allPublicVerified = true
            for tx in txs {
                guard let rawIP = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawIP.isEmpty else {
                    allPublicVerified = false
                    continue
                }
                if !SwiftTermTerminalContainer.Coordinator.isPublicRemoteIPAddress(rawIP) {
                    sawExplicitNonPublicIP = true
                    allPublicVerified = false
                    break
                }
            }

            if allPublicVerified {
                lock.lock()
                _didVerifyPublicRemoteIP = true
                lock.unlock()
            } else {
                lock.lock()
                _didVerifyPublicRemoteIP = false
                _didViolateSecurity = true
                buffer.removeAll(keepingCapacity: false)
                if sawExplicitNonPublicIP && failureError == nil {
                    failureError = TerminalHTTPError.unsafeRemoteIP
                }
                lock.unlock()
                if sawExplicitNonPublicIP {
                    task.cancel()
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            if finished {
                lock.unlock()
                drainMetricsWaiters()
                return
            }
            finished = true
            let cont = continuation
            continuation = nil

            let result: Result<(Data, URLResponse), Error>
            if let overrideErr = failureError {
                buffer.removeAll(keepingCapacity: false)
                result = .failure(overrideErr)
            } else if cancelled {
                buffer.removeAll(keepingCapacity: false)
                result = .failure(CancellationError())
            } else if let error {
                buffer.removeAll(keepingCapacity: false)
                result = .failure(error)
            } else if _didViolateSecurity || (_didFinishMetrics && !_didVerifyPublicRemoteIP) {
                buffer.removeAll(keepingCapacity: false)
                result = .failure(TerminalHTTPError.unsafeRemoteIP)
            } else if let resp = response {
                if let finalURL = resp.url?.absoluteString, !SwiftTermTerminalContainer.Coordinator.isAllowedTerminalHTTPURL(finalURL) {
                    buffer.removeAll(keepingCapacity: false)
                    result = .failure(TerminalHTTPError.blockedURL)
                } else {
                    let out = buffer
                    buffer.removeAll(keepingCapacity: false)
                    result = .success((out, resp))
                }
            } else {
                buffer.removeAll(keepingCapacity: false)
                result = .failure(URLError(.badServerResponse))
            }
            lock.unlock()
            cont?.resume(with: result)
            // Drain metrics waiters on failure WITHOUT setting _didFinishMetrics = true (fail-closed);
            // on success, allow waitForMetricsIfNeeded's 500ms window to await didFinishCollecting.
            if case .failure = result {
                drainMetricsWaiters()
            }
        }
    }

    static func isAllowedTerminalHTTPURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" else {
            return false
        }
        return AgentToolkitV3Core.isAllowedAgentHTTPURL(trimmed, allowedLiveServerPort: nil)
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
        if clean.contains(":") {
            var v6 = in6_addr()
            guard Darwin.inet_pton(AF_INET6, clean, &v6) == 1 else { return false }
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(clean)]/")
        }
        var v4 = in_addr()
        guard Darwin.inet_pton(AF_INET, clean, &v4) == 1 else { return false }
        return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(clean)/")
    }

    private static func resolveAndValidatePublicHost(_ host: String, port: Int? = nil) -> Bool {
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        guard !cleanHost.isEmpty else { return false }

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
                guard isPublicRemoteIPAddress(ip) else { return false }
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
                guard isPublicRemoteIPAddress(ip) else { return false }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }

    private static func makeEphemeralURLSessionConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 30)
        return config
    }

    static func streamBoundedDownload(
        for request: URLRequest,
        maxBytes: Int = 10 * 1024 * 1024
    ) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        guard let initialURL = request.url,
              isAllowedTerminalHTTPURL(initialURL.absoluteString),
              let initialHost = initialURL.host,
              !initialHost.isEmpty else {
            throw TerminalHTTPError.blockedURL
        }
        let hostToResolve = initialHost
        let portToResolve = initialURL.port
        let dnsOK = await Task.detached(priority: .utility) {
            SwiftTermTerminalContainer.Coordinator.resolveAndValidatePublicHost(hostToResolve, port: portToResolve)
        }.value
        try Task.checkCancellation()
        guard dnsOK else {
            throw TerminalHTTPError.blockedURL
        }

        let timeout = request.timeoutInterval > 0 ? request.timeoutInterval : 30
        let config = makeEphemeralURLSessionConfiguration(timeout: timeout)
        let delegate = TerminalBoundedTransferDelegate(maxBytes: maxBytes)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                delegate.attach(continuation: continuation, task: task)
            }
        } onCancel: {
            delegate.cancelTransfer()
        }

        let metricsVerified = await delegate.waitForMetricsIfNeeded(timeoutNanoseconds: 500_000_000)
        if !metricsVerified || !delegate.isMetricsPublicIPVerified || delegate.hasSecurityViolation {
            delegate.discardBuffer()
            throw TerminalHTTPError.unsafeRemoteIP
        }
        return result
    }
}
