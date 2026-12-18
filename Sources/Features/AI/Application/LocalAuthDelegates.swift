import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

// MARK: - iOS 15.0+ Presentation Anchor for ASWebAuthenticationSession

@MainActor
final class WebAuthPresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        if let keyWindow = activeScene?.windows.first(where: { $0.isKeyWindow && !$0.isHidden }) {
            return keyWindow
        }
        if let normalWindow = activeScene?.windows.first(where: { $0.windowLevel == .normal && !$0.isHidden }) {
            return normalWindow
        }
        if let firstWindow = activeScene?.windows.first {
            return firstWindow
        }
        return UIWindow()
    }
}

// MARK: - Ephemeral Loopback OAuth Callback Listener (127.0.0.1)

final class LoopbackOAuthServer: @unchecked Sendable {
    private final class StartGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<UInt16, Error>?
        private var pendingResult: Result<UInt16, Error>?
        private var isResolved = false
        private weak var listener: NWListener?

        init(listener: NWListener) {
            self.listener = listener
        }

        func install(_ continuation: CheckedContinuation<UInt16, Error>) -> Bool {
            lock.lock()
            if isResolved {
                let result = pendingResult ?? .failure(LocalOAuthError.cancelled)
                pendingResult = nil
                lock.unlock()
                continuation.resume(with: result)
                return false
            }
            if Task.isCancelled {
                isResolved = true
                let activeListener = listener
                listener = nil
                lock.unlock()
                activeListener?.stateUpdateHandler = nil
                activeListener?.newConnectionHandler = nil
                activeListener?.cancel()
                continuation.resume(throwing: LocalOAuthError.cancelled)
                return false
            }
            self.continuation = continuation
            lock.unlock()
            return true
        }

        func resolve(_ result: Result<UInt16, Error>, cancelListener: Bool) {
            lock.lock()
            guard !isResolved else {
                lock.unlock()
                return
            }
            isResolved = true
            let cont = continuation
            continuation = nil
            let activeListener = cancelListener ? listener : nil
            if cancelListener {
                listener = nil
            }
            if cont == nil {
                pendingResult = result
            }
            lock.unlock()

            if let activeListener {
                activeListener.stateUpdateHandler = nil
                activeListener.newConnectionHandler = nil
                activeListener.cancel()
            }
            cont?.resume(with: result)
        }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.dev.app3012.oauth.loopback", qos: .userInitiated)
    private let expectedPath: String
    private var listener: NWListener?
    private var boundPort: UInt16 = 0
    private var startGate: StartGate?
    private var callbackContinuation: CheckedContinuation<URL, Error>?
    private var bufferedResult: Result<URL, Error>?
    private var isStopped = false

    init(expectedPath: String) {
        let trimmed = expectedPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixed = trimmed.isEmpty ? "/" : (trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)")
        self.expectedPath = (prefixed.count > 1 && prefixed.hasSuffix("/"))
            ? String(prefixed.dropLast())
            : prefixed
    }

    func start(preferredPort: UInt16?) async throws -> UInt16 {
        if Task.isCancelled {
            throw LocalOAuthError.cancelled
        }
        if let preferredPort, preferredPort > 0 {
            do {
                return try await startOnPort(preferredPort)
            } catch LocalOAuthError.cancelled {
                throw LocalOAuthError.cancelled
            } catch is CancellationError {
                throw LocalOAuthError.cancelled
            } catch {
                resetForRetry()
            }
        }
        return try await startOnPort(0)
    }

    private func resetForRetry() {
        lock.lock()
        let oldListener = listener
        listener = nil
        boundPort = 0
        let oldStartGate = startGate
        startGate = nil
        callbackContinuation = nil
        bufferedResult = nil
        isStopped = false
        lock.unlock()
        oldStartGate?.resolve(.failure(LocalOAuthError.cancelled), cancelListener: true)
        oldListener?.stateUpdateHandler = nil
        oldListener?.newConnectionHandler = nil
        oldListener?.cancel()
    }

    private func clearListenerIfMatching(_ targetListener: NWListener, gate: StartGate) {
        lock.lock()
        if listener === targetListener {
            listener = nil
        }
        if startGate === gate {
            startGate = nil
        }
        lock.unlock()
    }

    private func clearStartGateIfMatching(_ gate: StartGate) {
        lock.lock()
        if startGate === gate {
            startGate = nil
        }
        lock.unlock()
    }

    private func startOnPort(_ portValue: UInt16) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let endpointPort: NWEndpoint.Port = (portValue > 0 ? NWEndpoint.Port(rawValue: portValue) : nil) ?? .any
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: endpointPort)

        let newListener = try NWListener(using: params)
        let gate = StartGate(listener: newListener)

        return try await withTaskCancellationHandler {
            let timeoutTask = Task { [weak self] () -> Void in
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                } catch {
                    return
                }
                self?.clearListenerIfMatching(newListener, gate: gate)
                gate.resolve(
                    .failure(LocalOAuthError.tokenExchangeFailed("Loopback OAuth listener startup timed out after 5s.")),
                    cancelListener: true
                )
            }
            defer {
                timeoutTask.cancel()
                clearStartGateIfMatching(gate)
            }

            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
                lock.lock()
                if isStopped {
                    lock.unlock()
                    newListener.cancel()
                    continuation.resume(throwing: LocalOAuthError.cancelled)
                    return
                }
                self.listener = newListener
                self.startGate = gate
                lock.unlock()

                guard gate.install(continuation) else {
                    self.clearListenerIfMatching(newListener, gate: gate)
                    return
                }

                newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                    guard let self, let newListener else { return }
                    switch state {
                    case .ready:
                        let resolvedPort = newListener.port?.rawValue ?? 0
                        self.lock.lock()
                        guard self.listener === newListener else {
                            self.lock.unlock()
                            return
                        }
                        self.boundPort = resolvedPort
                        if self.startGate === gate {
                            self.startGate = nil
                        }
                        if resolvedPort == 0 {
                            self.listener = nil
                        }
                        self.lock.unlock()
                        if resolvedPort > 0 {
                            gate.resolve(.success(resolvedPort), cancelListener: false)
                        } else {
                            gate.resolve(.failure(LocalOAuthError.invalidCallbackURL), cancelListener: true)
                        }
                    case .waiting(let nwError):
                        self.lock.lock()
                        guard self.listener === newListener else {
                            self.lock.unlock()
                            return
                        }
                        let isStarting = (self.startGate === gate)
                        if isStarting {
                            self.startGate = nil
                            self.listener = nil
                        }
                        self.lock.unlock()
                        if isStarting {
                            gate.resolve(
                                .failure(LocalOAuthError.tokenExchangeFailed("Loopback port busy: \(nwError.localizedDescription)")),
                                cancelListener: true
                            )
                        }
                    case .failed(let nwError):
                        self.lock.lock()
                        guard self.listener === newListener else {
                            self.lock.unlock()
                            return
                        }
                        let isStarting = (self.startGate === gate)
                        if isStarting {
                            self.startGate = nil
                            self.listener = nil
                        }
                        self.lock.unlock()
                        let failure = LocalOAuthError.tokenExchangeFailed("Loopback listener failed: \(nwError.localizedDescription)")
                        if isStarting {
                            gate.resolve(.failure(failure), cancelListener: true)
                        } else {
                            self.finishCallback(with: .failure(failure))
                        }
                    case .cancelled:
                        self.lock.lock()
                        guard self.listener === newListener else {
                            self.lock.unlock()
                            return
                        }
                        if self.startGate === gate {
                            self.startGate = nil
                        }
                        self.listener = nil
                        self.lock.unlock()
                        gate.resolve(.failure(LocalOAuthError.cancelled), cancelListener: true)
                    default:
                        break
                    }
                }

                newListener.newConnectionHandler = { [weak self] connection in
                    self?.handleConnection(connection)
                }

                newListener.start(queue: queue)
            }
        } onCancel: {
            self.clearListenerIfMatching(newListener, gate: gate)
            gate.resolve(.failure(LocalOAuthError.cancelled), cancelListener: true)
        }
    }

    func waitForCallback(timeoutSeconds: UInt64 = 180) async throws -> URL {
        try await withTaskCancellationHandler {
            let timeoutTask = Task { [weak self] () -> Void in
                do {
                    try await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                } catch {
                    return
                }
                self?.cancel(with: LocalOAuthError.tokenExchangeFailed("Quá thời gian chờ đăng nhập OAuth (\(timeoutSeconds)s)."))
            }
            defer { timeoutTask.cancel() }

            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                lock.lock()
                if let buffered = bufferedResult {
                    bufferedResult = nil
                    lock.unlock()
                    continuation.resume(with: buffered)
                    return
                }
                if isStopped || Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: LocalOAuthError.cancelled)
                    return
                }
                callbackContinuation = continuation
                lock.unlock()
            }
        } onCancel: {
            self.cancel(with: LocalOAuthError.cancelled)
        }
    }

    func cancel(with error: Error = LocalOAuthError.cancelled) {
        finishCallback(with: .failure(error))
        stop()
    }

    func stop() {
        lock.lock()
        isStopped = true
        let activeListener = listener
        listener = nil
        let activeStartGate = startGate
        startGate = nil
        let cbCont = callbackContinuation
        callbackContinuation = nil
        lock.unlock()

        activeStartGate?.resolve(.failure(LocalOAuthError.cancelled), cancelListener: true)
        activeListener?.stateUpdateHandler = nil
        activeListener?.newConnectionHandler = nil
        activeListener?.cancel()
        cbCont?.resume(throwing: LocalOAuthError.cancelled)
    }

    private func finishCallback(with result: Result<URL, Error>) {
        lock.lock()
        let cbCont = callbackContinuation
        callbackContinuation = nil
        if cbCont == nil && bufferedResult == nil && !isStopped {
            bufferedResult = result
        }
        lock.unlock()
        cbCont?.resume(with: result)
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
            let hasCompleteHeaders = accumulated.range(of: headerDelimiter) != nil
            if hasCompleteHeaders || isComplete || error != nil || accumulated.count >= 16_384 {
                self.processHTTPRequest(accumulated, on: connection)
            } else {
                self.receiveHTTPRequest(on: connection, buffer: accumulated)
            }
        }
    }

    private func processHTTPRequest(_ data: Data, on connection: NWConnection) {
        let rawText = String(decoding: data, as: UTF8.self)
        let firstLine = rawText.components(separatedBy: "\r\n").first
            ?? rawText.components(separatedBy: "\n").first
            ?? ""
        let parts = firstLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            sendResponseAndClose(
                statusLine: "HTTP/1.1 400 Bad Request",
                contentType: "text/plain; charset=utf-8",
                body: "Invalid OAuth callback request.",
                on: connection
            )
            return
        }

        let method = parts[0].uppercased()
        guard method == "GET" else {
            sendResponseAndClose(
                statusLine: "HTTP/1.1 405 Method Not Allowed",
                contentType: "text/plain; charset=utf-8",
                body: "Method not allowed.",
                on: connection
            )
            return
        }

        let target = String(parts[1])
        let normalizedTarget: String
        if let absoluteComps = URLComponents(string: target), absoluteComps.scheme != nil {
            let pathPart = absoluteComps.percentEncodedPath.isEmpty ? "/" : absoluteComps.percentEncodedPath
            let queryPart = absoluteComps.percentEncodedQuery.map { "?\($0)" } ?? ""
            normalizedTarget = pathPart + queryPart
        } else {
            normalizedTarget = target.hasPrefix("/") ? target : "/\(target)"
        }

        lock.lock()
        let port = boundPort
        lock.unlock()

        guard let callbackURL = URL(string: "http://127.0.0.1:\(port)\(normalizedTarget)"),
              let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            sendResponseAndClose(
                statusLine: "HTTP/1.1 400 Bad Request",
                contentType: "text/plain; charset=utf-8",
                body: "Malformed callback URL.",
                on: connection
            )
            return
        }

        let rawPath = comps.path.isEmpty ? "/" : comps.path
        let normalizedPath = (rawPath.count > 1 && rawPath.hasSuffix("/"))
            ? String(rawPath.dropLast())
            : rawPath
        if normalizedPath != expectedPath {
            let isIconProbe = normalizedPath == "/favicon.ico"
                || normalizedPath.hasPrefix("/favicon.")
                || normalizedPath.hasPrefix("/apple-touch-icon")
            sendResponseAndClose(
                statusLine: isIconProbe ? "HTTP/1.1 204 No Content" : "HTTP/1.1 404 Not Found",
                contentType: "text/plain; charset=utf-8",
                body: isIconProbe ? "" : "Not found.",
                on: connection
            )
            return
        }

        let html = Self.successHTMLPage()
        sendResponseAndClose(
            statusLine: "HTTP/1.1 200 OK",
            contentType: "text/html; charset=utf-8",
            body: html,
            on: connection
        ) { [weak self] in
            self?.finishCallback(with: .success(callbackURL))
            self?.stop()
        }
    }

    private func sendResponseAndClose(
        statusLine: String,
        contentType: String,
        body: String,
        on connection: NWConnection,
        completion: (@Sendable () -> Void)? = nil
    ) {
        let bodyData = Data(body.utf8)
        let headers = [
            statusLine,
            "Content-Type: \(contentType)",
            "Content-Length: \(bodyData.count)",
            "Cache-Control: no-store",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var payload = Data(headers.utf8)
        payload.append(bodyData)

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
            completion?()
        })
    }

    private static func successHTMLPage() -> String {
        let doneURL = LocalOAuthEndpoints.loopbackDoneRedirectURL
        return """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1" />
          <meta http-equiv="refresh" content="0;url=\(doneURL)" />
          <title>3012 — Đăng nhập thành công</title>
          <style>
            :root { color-scheme: light dark; }
            body {
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
              display: flex; align-items: center; justify-content: center;
              min-height: 100vh; margin: 0; padding: 24px;
              background: #0f172a; color: #f8fafc; text-align: center;
            }
            .card {
              max-width: 420px; padding: 28px 24px; border-radius: 18px;
              background: rgba(30, 41, 59, 0.92); border: 1px solid rgba(148, 163, 184, 0.25);
            }
            h1 { font-size: 20px; margin: 0 0 10px; color: #4ade80; }
            p { font-size: 14px; line-height: 1.5; color: #cbd5e1; margin: 0 0 18px; }
            a.btn {
              display: inline-block; padding: 10px 18px; border-radius: 10px;
              background: #2563eb; color: #ffffff; text-decoration: none; font-weight: 600;
            }
          </style>
        </head>
        <body>
          <div class="card">
            <h1>Đăng nhập thành công!</h1>
            <p>Đã xác thực an toàn — đang tự quay lại <strong>3012</strong>.<br/>Sign-in complete — returning to <strong>3012</strong>.</p>
            <a class="btn" href="\(doneURL)">Quay lại 3012 / Return to 3012</a>
          </div>
          <script>window.location.replace("\(doneURL)");</script>
        </body>
        </html>
        """
    }
}

// MARK: - HTTPS-Only Redirect-Sanitizing Session & Lifecycle Boxes

final class LocalAIAuthRedirectSanitizer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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
        var completedAt: TimeInterval? = nil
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
        let now = Date().timeIntervalSinceReferenceDate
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

    private func pruneCompletedStatesLocked(now: TimeInterval) {
        let ttl: TimeInterval = 15.0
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
        timeoutNanoseconds: UInt64 = 500_000_000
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
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url,
              targetURL.scheme?.lowercased() == "https",
              targetURL.user == nil,
              targetURL.password == nil,
              let rawTargetHost = targetURL.host,
              !rawTargetHost.isEmpty,
              Self.isSafePublicHost(rawTargetHost) else {
            completionHandler(nil)
            return
        }

        var sanitized = request
        let targetHost = rawTargetHost.lowercased()
        let targetPort = targetURL.port ?? 443
        let origURL = task.originalRequest?.url
        let prevURL = response.url
        let origChanged = origURL.map {
            ($0.host?.lowercased() ?? "") != targetHost || ($0.port ?? 443) != targetPort
        } ?? true
        let prevChanged = prevURL.map {
            ($0.host?.lowercased() ?? "") != targetHost || ($0.port ?? 443) != targetPort
        } ?? true
        if origChanged || prevChanged {
            let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            let nextMethod = (request.httpMethod ?? "GET").uppercased()
            let isSafeRead = (origMethod == "GET" || origMethod == "HEAD") && (nextMethod == "GET" || nextMethod == "HEAD")
            if !isSafeRead || request.httpBody != nil || request.httpBodyStream != nil {
                completionHandler(nil)
                return
            }
            let sensitive: Set<String> = ["authorization", "proxy-authorization", "cookie"]
            if let headers = sanitized.allHTTPHeaderFields {
                for key in headers.keys where sensitive.contains(key.lowercased()) {
                    sanitized.setValue(nil, forHTTPHeaderField: key)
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
        var verifiedPublicPeerCount = 0
        for transaction in metrics.transactionMetrics {
            if transaction.resourceFetchType == .localCache {
                blockedIP = "local-cache"
                break
            }
            if let rawAddress = transaction.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawAddress.isEmpty {
                if !Self.isPublicIPAddressString(rawAddress) {
                    blockedIP = rawAddress
                    break
                }
                verifiedPublicPeerCount += 1
            } else {
                blockedIP = "unverified-peer"
                break
            }
        }
        if blockedIP == nil && verifiedPublicPeerCount == 0 {
            blockedIP = "unverified-peer"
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

    private static func isPublicIPAddressString(_ rawAddress: String) -> Bool {
        let host = cleanHostLiteral(rawAddress)
        guard !host.isEmpty else { return false }
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return isPublicIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return isPublicIPv6(v6)
        }
        return false
    }

    private static func isPublicIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        let b2 = (ip >> 8) & 0xFF
        if b0 == 0 { return false } // 0.0.0.0/8
        if b0 == 10 { return false } // 10.0.0.0/8
        if b0 == 100 && (b1 & 0xC0) == 64 { return false } // 100.64.0.0/10 CGNAT / metadata
        if b0 == 127 { return false } // 127.0.0.0/8 loopback
        if b0 == 169 && b1 == 254 { return false } // 169.254.0.0/16 link-local / IMDS
        if b0 == 172 && (b1 & 0xF0) == 16 { return false } // 172.16.0.0/12
        if b0 == 192 && b1 == 0 && b2 == 0 { return false } // 192.0.0.0/24
        if b0 == 192 && b1 == 0 && b2 == 2 { return false } // 192.0.2.0/24
        if b0 == 192 && b1 == 168 { return false } // 192.168.0.0/16
        if b0 == 198 && (b1 == 18 || b1 == 19) { return false } // 198.18.0.0/15
        if b0 == 198 && b1 == 51 && b2 == 100 { return false } // 198.51.100.0/24
        if b0 == 203 && b1 == 0 && b2 == 113 { return false } // 203.0.113.0/24
        if b0 >= 224 { return false } // multicast & reserved
        return true
    }

    private static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return false } // ::
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false } // ::1
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // SIIT IPv4-translated ::ffff:0:0:0/96
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return false } // deprecated IPv4-compatible
        // NAT64 local-use 64:ff9b:1::/48 and well-known 64:ff9b::/96
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 { return false }
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        // 6to4 2002::/16
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // Teredo 2001:0000::/32
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 { return false }
        if (bytes[0] & 0xFE) == 0xFC { return false } // fc00::/7 ULA (includes fd00:ec2::254)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false } // fe80::/10 link-local
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return false } // fec0::/10 site-local
        if bytes[0] == 0xFF { return false } // ff00::/8 multicast
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false } // 2001:db8::/32
        if bytes[0] == 0x01 && bytes[1] == 0x00 && bytes[2..<8].allSatisfy({ $0 == 0 }) { return false } // 100::/64
        return true
    }

    private static func isSafePublicHost(_ rawHost: String) -> Bool {
        let host = cleanHostLiteral(rawHost)
        guard !host.isEmpty else { return false }
        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host == "metadata.google.internal"
            || host == "metadata.goog"
            || host.hasSuffix(".metadata.goog")
            || host == "metadata"
            || host == "instance-data" {
            return false
        }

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
    }
}

final class LocalAIAuthSessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedSession: URLSession?
    private var cachedDelegate: LocalAIAuthRedirectSanitizer?
    private var isInvalidated = false

    func sessionAndDelegate() -> (session: URLSession, delegate: LocalAIAuthRedirectSanitizer) {
        lock.lock()
        defer { lock.unlock() }
        if let existing = cachedSession, let existingDelegate = cachedDelegate, !isInvalidated {
            return (existing, existingDelegate)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        cfg.waitsForConnectivity = false
        let sanitizer = LocalAIAuthRedirectSanitizer()
        let created = URLSession(
            configuration: cfg,
            delegate: sanitizer,
            delegateQueue: nil
        )
        if isInvalidated {
            created.invalidateAndCancel()
        } else {
            cachedSession = created
            cachedDelegate = sanitizer
        }
        return (created, sanitizer)
    }

    func session() -> URLSession {
        sessionAndDelegate().session
    }

    func invalidateAndCancel() {
        lock.lock()
        isInvalidated = true
        let existing = cachedSession
        cachedSession = nil
        cachedDelegate = nil
        lock.unlock()
        existing?.invalidateAndCancel()
    }
}

final class LocalAIAuthResourcesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var devicePollingTask: Task<Void, Never>?
    private var activeLoopbackServer: LoopbackOAuthServer?

    func setDevicePollingTask(_ task: Task<Void, Never>?) {
        lock.lock()
        let previous = devicePollingTask
        devicePollingTask = task
        lock.unlock()
        previous?.cancel()
    }

    func cancelDevicePollingTask() {
        lock.lock()
        let task = devicePollingTask
        devicePollingTask = nil
        lock.unlock()
        task?.cancel()
    }

    func setLoopbackServer(_ server: LoopbackOAuthServer?) {
        lock.lock()
        let previous = activeLoopbackServer
        activeLoopbackServer = server
        lock.unlock()
        if previous !== server {
            previous?.stop()
        }
    }

    func stopLoopbackServer() {
        lock.lock()
        let server = activeLoopbackServer
        activeLoopbackServer = nil
        lock.unlock()
        server?.stop()
    }

    func tearDown() {
        lock.lock()
        let task = devicePollingTask
        let server = activeLoopbackServer
        devicePollingTask = nil
        activeLoopbackServer = nil
        lock.unlock()
        task?.cancel()
        server?.stop()
    }
}
