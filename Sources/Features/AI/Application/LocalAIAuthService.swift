import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

// MARK: - Active Device Flow Challenge (ChatGPT Local & GitHub Copilot)

public struct LocalDeviceAuthChallenge: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let kind: LocalAIAccountKind
    public let userCode: String
    public let verificationURL: URL
    public let expiresAt: Date
    public let pollIntervalSeconds: Int

    public init(
        id: UUID = UUID(),
        kind: LocalAIAccountKind,
        userCode: String,
        verificationURL: URL,
        expiresAt: Date,
        pollIntervalSeconds: Int
    ) {
        self.id = id
        self.kind = kind
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.expiresAt = expiresAt
        self.pollIntervalSeconds = pollIntervalSeconds
    }
}

// MARK: - iOS 15.0+ Presentation Anchor for ASWebAuthenticationSession

@MainActor
private final class WebAuthPresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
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

private final class LoopbackOAuthServer: @unchecked Sendable {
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

private final class LocalAIAuthRedirectSanitizer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

private final class LocalAIAuthSessionBox: @unchecked Sendable {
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

private final class LocalAIAuthResourcesBox: @unchecked Sendable {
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

// MARK: - Unified On-Device Local AI Account Service

@MainActor
public final class LocalAIAuthService: ObservableObject {
    private static let accountsStorageKey = "3012.localAIAuth.accounts.v1"
    private static let googleClientIDStorageKey = "3012.localAIAuth.googleClientID.v1"

    @Published public private(set) var accounts: [LocalAIAccountRecord] = []
    @Published public private(set) var activeDeviceChallenge: LocalDeviceAuthChallenge? = nil
    @Published public private(set) var isAuthenticating: Bool = false
    @Published public var statusMessage: String? = nil
    @Published public var errorMessage: String? = nil
    @Published public var googleCustomClientID: String {
        didSet {
            UserDefaults.standard.set(googleCustomClientID, forKey: Self.googleClientIDStorageKey)
        }
    }

    /// Invoked whenever an async device flow or interactive login finishes so `AIAgentService`
    /// can automatically bind/activate the newly signed-in account.
    public var onAccountAuthenticated: ((LocalAIAccountRecord) -> Void)?

    private let anchor = WebAuthPresentationAnchor()
    private var activeWebSession: ASWebAuthenticationSession?
    private let resourcesBox = LocalAIAuthResourcesBox()
    private var deviceFlowGeneration: UInt64 = 0

    private let httpSessionBox = LocalAIAuthSessionBox()
    private nonisolated var httpSession: URLSession { httpSessionBox.session() }

    private nonisolated func performBoundedAuthData(
        for request: URLRequest,
        maxBytes: Int = 4 * 1024 * 1024
    ) async throws -> (Data, URLResponse) {
        let (session, delegate) = httpSessionBox.sessionAndDelegate()
        let (asyncBytes, response) = try await session.bytes(for: request)
        let task = asyncBytes.task
        delegate.registerTask(task)
        defer { delegate.clearTaskState(for: task) }
        if let finalURL = response.url,
           !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(finalURL.absoluteString) {
            task.cancel()
            throw LocalOAuthError.tokenExchangeFailed("Blocked redirect to untrusted or non-public URL.")
        }
        if response.expectedContentLength > Int64(maxBytes) {
            task.cancel()
            throw LocalOAuthError.tokenExchangeFailed("OAuth response exceeds \(maxBytes / (1024 * 1024)) MiB limit.")
        }
        var data = Data()
        if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxBytes) {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in asyncBytes {
            try Task.checkCancellation()
            if data.count >= maxBytes {
                task.cancel()
                throw LocalOAuthError.tokenExchangeFailed("OAuth response exceeds \(maxBytes / (1024 * 1024)) MiB limit.")
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        let metricsVerified = await delegate.waitForMetricsIfNeeded(for: task)
        try Task.checkCancellation()
        if !metricsVerified || delegate.didConnectToBlockedPeerIP(for: task) {
            throw LocalOAuthError.tokenExchangeFailed("Blocked connection to disallowed or unverified peer IP address.")
        }
        return (data, response)
    }

    public init() {
        self.googleCustomClientID = UserDefaults.standard.string(forKey: Self.googleClientIDStorageKey) ?? ""
        loadAccounts()
    }

    deinit {
        resourcesBox.tearDown()
        httpSessionBox.invalidateAndCancel()
    }

    // MARK: - Account Lookup & Persistence (Metadata Only — ZERO Secrets in UserDefaults)

    public func account(id: UUID) -> LocalAIAccountRecord? {
        accounts.first(where: { $0.id == id })
    }

    public func hasCredentials(for profile: AIProviderProfile) -> Bool {
        guard let accountID = profile.localAccountID,
              let record = account(id: accountID) else {
            return false
        }
        switch record.kind {
        case .chatgptLocal:
            let wsKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: profile.localWorkspaceID)
            let acctKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
            let wsRefresh = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: profile.localWorkspaceID)
            let acctRefresh = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
            return hasNonEmptyKeychainValue(wsKey)
                || hasNonEmptyKeychainValue(acctKey)
                || hasNonEmptyKeychainValue(wsRefresh)
                || hasNonEmptyKeychainValue(acctRefresh)
        case .githubCopilot:
            let ghKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
            let sessionKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
            return hasNonEmptyKeychainValue(ghKey) || hasNonEmptyKeychainValue(sessionKey)
        case .openRouterOAuth:
            return hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
        case .googleGemini, .anthropicClaude:
            return hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
                || hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
                || hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
        }
    }

    public func storedAPIKey(forAccountID accountID: UUID) -> String? {
        let raw = KeychainVault.loadString(forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    private func hasNonEmptyKeychainValue(_ key: String) -> Bool {
        guard let raw = KeychainVault.loadString(forKey: key) else { return false }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func loadAccounts() {
        if let data = UserDefaults.standard.data(forKey: Self.accountsStorageKey),
           let decoded = try? JSONDecoder().decode([LocalAIAccountRecord].self, from: data) {
            accounts = decoded
        }
    }

    private func persistAccounts() {
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: Self.accountsStorageKey)
        }
    }

    private func upsertAccount(_ record: LocalAIAccountRecord) {
        if let idx = accounts.firstIndex(where: { $0.id == record.id }) {
            accounts[idx] = record
        } else {
            accounts.insert(record, at: 0)
        }
        persistAccounts()
    }

    // MARK: - Flow 1A: ChatGPT Plus/Pro/Business (On-Device OAuth 2.0 PKCE — ZERO VPS)

    @discardableResult
    public func signInChatGPTLocal(
        workspaceHint: String? = nil,
        forceLogin: Bool = false,
        existingAccountID: UUID? = nil
    ) async -> LocalAIAccountRecord? {
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = L10n.tr(
            "Đang mở trang đăng nhập OpenAI / ChatGPT trên iPhone...",
            "Opening OpenAI / ChatGPT sign-in on iPhone..."
        )
        defer {
            isAuthenticating = false
            activeWebSession = nil
            resourcesBox.stopLoopbackServer()
        }

        let pkce = PKCEPair.generate()
        let server = LoopbackOAuthServer(expectedPath: LocalOAuthEndpoints.openAICodexCallbackPath)
        resourcesBox.setLoopbackServer(server)

        do {
            let port = try await server.start(preferredPort: LocalOAuthEndpoints.openAICodexDefaultPort)
            let redirectURI = "http://localhost:\(port)\(LocalOAuthEndpoints.openAICodexCallbackPath)"
            guard let authorizeURL = LocalOAuthEndpoints.chatGPTAuthorizeURL(
                redirectURI: redirectURI,
                codeChallenge: pkce.challenge,
                state: pkce.state,
                workspaceHint: workspaceHint,
                forceLogin: forceLogin
            ) else {
                throw LocalOAuthError.invalidCallbackURL
            }

            let callbackURL = try await runLoopbackWebAuth(
                authorizeURL: authorizeURL,
                server: server,
                ephemeral: forceLogin || workspaceHint != nil
            )
            let parsed = try LocalOAuthEndpoints.parseOAuthCallback(
                url: callbackURL,
                expectedScheme: "http",
                expectedState: pkce.state,
                expectedHost: "127.0.0.1",
                expectedPath: LocalOAuthEndpoints.openAICodexCallbackPath
            )

            statusMessage = L10n.tr("Đang đổi OAuth token và tải danh sách Workspace...", "Exchanging OAuth token and fetching workspaces...")
            let tokens = try await exchangeOpenAIAuthorizationCode(
                code: parsed.code,
                codeVerifier: pkce.verifier,
                redirectURI: redirectURI
            )
            let record = await finalizeChatGPTTokens(
                accessToken: tokens.accessToken,
                refreshToken: tokens.refreshToken,
                idToken: tokens.idToken,
                expiresIn: tokens.expiresIn,
                existingAccountID: existingAccountID,
                preferredWorkspaceID: workspaceHint
            )
            statusMessage = L10n.tr("Đã đăng nhập \(record.displayName).", "Signed in as \(record.displayName).")
            onAccountAuthenticated?(record)
            return record
        } catch LocalOAuthError.cancelled {
            statusMessage = nil
            return nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
            return nil
        }
    }

    // MARK: - Flow 1B: ChatGPT Local Device Code Flow (Direct on iPhone — ZERO VPS!)

    public func startChatGPTLocalDeviceFlow(existingAccountID: UUID? = nil) {
        cancelActiveDeviceFlow()
        deviceFlowGeneration &+= 1
        let gen = deviceFlowGeneration
        errorMessage = nil
        statusMessage = L10n.tr("Đang tạo mã thiết bị ChatGPT trên iPhone...", "Requesting ChatGPT device code on iPhone...")

        let pollingTask = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            do {
                guard let userCodeURL = URL(string: "https://auth.openai.com/api/accounts/deviceauth/usercode") else {
                    throw LocalOAuthError.invalidCallbackURL
                }
                var req = URLRequest(url: userCodeURL)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
                req.httpBody = try JSONSerialization.data(withJSONObject: [
                    "client_id": LocalOAuthEndpoints.openAICodexClientID
                ])

                let (data, response) = try await self.performBoundedAuthData(for: req)
                guard !Task.isCancelled, self.deviceFlowGeneration == gen else { return }
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(statusCode),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let deviceAuthID = json["device_auth_id"] as? String,
                      let userCode = json["user_code"] as? String,
                      !deviceAuthID.isEmpty, !userCode.isEmpty else {
                    let msg = AIProviderClient.extractErrorMessage(data)
                    throw LocalOAuthError.tokenExchangeFailed("OpenAI Device Code (HTTP \(statusCode)): \(msg)")
                }

                let rawInterval: Int = {
                    if let n = json["interval"] as? Int { return n }
                    if let s = json["interval"] as? String, let n = Int(s) { return n }
                    return 5
                }()
                let interval = max(3, min(rawInterval, 15))
                let rawVerify = (json["verification_uri"] as? String) ?? "https://auth.openai.com/codex/device"
                guard let verificationURL = LocalOAuthEndpoints.trustedVerificationURL(
                    rawVerify,
                    allowedHosts: ["auth.openai.com", "chatgpt.com"],
                    requiredPathPrefix: "/codex/device"
                ) else {
                    throw LocalOAuthError.tokenExchangeFailed("OpenAI trả về verification URL không hợp lệ.")
                }

                let expiresAt = Date().addingTimeInterval(15 * 60)
                self.activeDeviceChallenge = LocalDeviceAuthChallenge(
                    kind: .chatgptLocal,
                    userCode: userCode,
                    verificationURL: verificationURL,
                    expiresAt: expiresAt,
                    pollIntervalSeconds: interval
                )
                self.statusMessage = L10n.tr(
                    "Nhập mã trên trang OpenAI để hoàn tất đăng nhập (không cần VPS).",
                    "Enter the code on OpenAI to finish signing in (no VPS required)."
                )

                try await self.pollChatGPTDeviceAuth(
                    deviceAuthID: deviceAuthID,
                    userCode: userCode,
                    intervalSeconds: interval,
                    expiresAt: expiresAt,
                    generation: gen,
                    existingAccountID: existingAccountID
                )
            } catch is CancellationError {
                if self.deviceFlowGeneration == gen {
                    self.activeDeviceChallenge = nil
                    self.statusMessage = nil
                }
            } catch {
                if self.deviceFlowGeneration == gen {
                    self.activeDeviceChallenge = nil
                    self.errorMessage = error.localizedDescription
                    self.statusMessage = nil
                }
            }
        }
        resourcesBox.setDevicePollingTask(pollingTask)
    }

    private func pollChatGPTDeviceAuth(
        deviceAuthID: String,
        userCode: String,
        intervalSeconds: Int,
        expiresAt: Date,
        generation: UInt64,
        existingAccountID: UUID?
    ) async throws {
        guard let pollURL = URL(string: "https://auth.openai.com/api/accounts/deviceauth/token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var currentInterval = intervalSeconds

        while Date() < expiresAt {
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }
            try await Task.sleep(nanoseconds: UInt64(currentInterval) * 1_000_000_000)
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }

            var req = URLRequest(url: pollURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "device_auth_id": deviceAuthID,
                "user_code": userCode
            ])

            let (data, response) = try await performBoundedAuthData(for: req)
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0

            if (200..<300).contains(code),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let authCode = json["authorization_code"] as? String,
               let verifier = json["code_verifier"] as? String,
               !authCode.isEmpty, !verifier.isEmpty {
                statusMessage = L10n.tr("Đã xác nhận! Đang hoàn tất OAuth token...", "Approved! Finalizing OAuth tokens...")
                let tokens = try await exchangeOpenAIAuthorizationCode(
                    code: authCode,
                    codeVerifier: verifier,
                    redirectURI: LocalOAuthEndpoints.openAIDeviceRedirectURI
                )
                let record = await finalizeChatGPTTokens(
                    accessToken: tokens.accessToken,
                    refreshToken: tokens.refreshToken,
                    idToken: tokens.idToken,
                    expiresIn: tokens.expiresIn,
                    existingAccountID: existingAccountID,
                    preferredWorkspaceID: nil
                )
                activeDeviceChallenge = nil
                statusMessage = L10n.tr("Đã đăng nhập \(record.displayName).", "Signed in as \(record.displayName).")
                onAccountAuthenticated?(record)
                return
            }

            if code == 403 || code == 404 {
                // Pending user approval on auth.openai.com/codex/device.
                continue
            }
            if code == 429 {
                currentInterval = min(currentInterval + 3, 20)
                continue
            }
            let detail = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.tokenExchangeFailed("Device auth error (HTTP \(code)): \(detail)")
        }

        throw LocalOAuthError.tokenExchangeFailed(L10n.tr(
            "Mã thiết bị đã hết hạn. Vui lòng bấm tạo mã mới.",
            "Device code expired. Please request a new code."
        ))
    }

    // MARK: - ChatGPT Token Helpers & Workspace Isolation Switching

    private struct OpenAITokenBundle {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresIn: TimeInterval?
    }

    private func exchangeOpenAIAuthorizationCode(
        code: String,
        codeVerifier: String,
        redirectURI: String
    ) async throws -> OpenAITokenBundle {
        guard let tokenURL = URL(string: "https://auth.openai.com/oauth/token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        req.httpBody = formEncodedBody([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("client_id", LocalOAuthEndpoints.openAICodexClientID),
            ("code_verifier", codeVerifier)
        ])

        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String,
              !accessToken.isEmpty else {
            let msg = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.tokenExchangeFailed("HTTP \(status): \(msg)")
        }
        let refreshToken = json["refresh_token"] as? String
        let idToken = json["id_token"] as? String
        let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init)
        return OpenAITokenBundle(
            accessToken: accessToken,
            refreshToken: refreshToken,
            idToken: idToken,
            expiresIn: expiresIn
        )
    }

    private func fetchChatGPTWorkspaces(accessToken: String) async -> [LocalChatGPTWorkspace] {
        guard let url = URL(string: "https://chatgpt.com/backend-api/accounts/check/v4-2023-04-27") else {
            return []
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await performBoundedAuthData(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return []
            }
            return LocalChatGPTAccountsCheckParser.parse(data)
        } catch {
            return []
        }
    }

    private func finalizeChatGPTTokens(
        accessToken: String,
        refreshToken: String?,
        idToken: String?,
        expiresIn: TimeInterval?,
        existingAccountID: UUID?,
        preferredWorkspaceID: String?
    ) async -> LocalAIAccountRecord {
        let idClaims = idToken.flatMap { LocalJWTClaims.decodeJWT($0) }
        let accessClaims = LocalJWTClaims.decodeJWT(accessToken)

        let email = idClaims?.email ?? accessClaims?.email ?? ""
        let name = idClaims?.name ?? accessClaims?.name ?? (email.isEmpty ? "ChatGPT Account" : email)
        let planRaw = idClaims?.chatGPTPlanType ?? accessClaims?.chatGPTPlanType ?? ""
        let jwtAccountID = idClaims?.chatGPTAccountID ?? accessClaims?.chatGPTAccountID
        let expiresAt = expiresIn.map { Date().addingTimeInterval($0) }
            ?? accessClaims?.expiresAt
            ?? idClaims?.expiresAt
            ?? Date().addingTimeInterval(3600)

        let fetchedWorkspaces = await fetchChatGPTWorkspaces(accessToken: accessToken)
        let jwtWorkspaces = LocalChatGPTAccountsCheckParser.merge(
            primary: idClaims?.organizations ?? [],
            fallback: accessClaims?.organizations ?? []
        )
        let freshWorkspaces = LocalChatGPTAccountsCheckParser.merge(
            primary: fetchedWorkspaces,
            fallback: jwtWorkspaces
        )

        let matchedExisting = existingAccountID.flatMap { account(id: $0) }
            ?? accounts.first(where: { $0.kind == .chatgptLocal && !email.isEmpty && $0.email.caseInsensitiveCompare(email) == .orderedSame })

        let mergedWorkspaces = LocalChatGPTAccountsCheckParser.merge(
            primary: freshWorkspaces,
            fallback: matchedExisting?.workspaces ?? []
        )

        let accountID = matchedExisting?.id ?? UUID()

        let resolvedWorkspaceID: String? = {
            if let pref = preferredWorkspaceID, mergedWorkspaces.contains(where: { $0.id == pref && !$0.isDeactivated }) {
                return pref
            }
            if let jwtID = jwtAccountID, mergedWorkspaces.contains(where: { $0.id == jwtID && !$0.isDeactivated }) {
                return jwtID
            }
            if let existingSel = matchedExisting?.selectedWorkspaceID,
               mergedWorkspaces.contains(where: { $0.id == existingSel && !$0.isDeactivated }) {
                return existingSel
            }
            return mergedWorkspaces.first(where: { !$0.isDeactivated })?.id ?? jwtAccountID
        }()

        let activeWS = mergedWorkspaces.first(where: { $0.id == resolvedWorkspaceID })
        let planLabel = activeWS?.displayTitle ?? (planRaw.isEmpty ? "ChatGPT" : "ChatGPT \(planRaw.capitalized)")

        // Save tokens strictly inside KeychainVault.
        // When re-authenticating a specific workspace (SSO) or signing into a non-Personal (Business/Edu) workspace
        // while account-level credentials already exist, write ONLY to workspace-scoped keys so shared Personal
        // account-level tokens are never overwritten.
        let acctAccessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        let acctRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        let cleanPreferredWorkspaceID = preferredWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPreferredWorkspace = (cleanPreferredWorkspaceID?.isEmpty == false)
        let hasExistingAccountCreds = hasNonEmptyKeychainValue(acctAccessKey) || hasNonEmptyKeychainValue(acctRefreshKey)
        let workspaceTargetID = (hasPreferredWorkspace ? cleanPreferredWorkspaceID : nil) ?? resolvedWorkspaceID
        let cleanWorkspaceTargetID = workspaceTargetID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isNonPersonalSignIn = (activeWS.map { $0.classification != .personal } ?? false)
            || (WorkspaceClassification.classify(planType: planRaw) != .personal)

        if (hasPreferredWorkspace || isNonPersonalSignIn) && hasExistingAccountCreds,
           let targetWS = cleanWorkspaceTargetID, !targetWS.isEmpty {
            KeychainVault.saveString(accessToken, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: targetWS))
            if let refreshToken, !refreshToken.isEmpty {
                KeychainVault.saveString(refreshToken, forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: targetWS))
            }
        } else if !(isNonPersonalSignIn && hasExistingAccountCreds && !(matchedExisting?.workspaces.isEmpty ?? true)) {
            KeychainVault.saveString(accessToken, forKey: acctAccessKey)
            if let resolvedWorkspaceID {
                KeychainVault.saveString(accessToken, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: resolvedWorkspaceID))
            }
            if let refreshToken, !refreshToken.isEmpty {
                KeychainVault.saveString(refreshToken, forKey: acctRefreshKey)
                if let resolvedWorkspaceID {
                    KeychainVault.saveString(refreshToken, forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: resolvedWorkspaceID))
                }
            }
        }

        let record = LocalAIAccountRecord(
            id: accountID,
            kind: .chatgptLocal,
            email: email,
            displayName: name,
            planLabel: planLabel,
            workspaces: mergedWorkspaces,
            selectedWorkspaceID: resolvedWorkspaceID,
            tokenExpiresAt: expiresAt,
            lastRefreshedAt: Date(),
            customOAuthClientID: nil
        )
        upsertAccount(record)
        return record
    }

    public func refreshChatGPTWorkspaces(accountID: UUID) async throws {
        guard let record = account(id: accountID), record.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let token = try await refreshChatGPTTokenIfNeeded(accountID: accountID, workspaceID: record.selectedWorkspaceID, force: false)
        let fetched = await fetchChatGPTWorkspaces(accessToken: token)
        guard var latest = account(id: accountID), latest.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        if !fetched.isEmpty {
            latest.workspaces = LocalChatGPTAccountsCheckParser.merge(primary: fetched, fallback: latest.workspaces)
            if latest.selectedWorkspaceID == nil || !latest.workspaces.contains(where: { $0.id == latest.selectedWorkspaceID }) {
                latest.selectedWorkspaceID = latest.workspaces.first(where: { !$0.isDeactivated })?.id
            }
            if let active = latest.activeWorkspace {
                latest.planLabel = active.displayTitle
            }
            latest.lastRefreshedAt = Date()
            upsertAccount(latest)
        }
    }

    @discardableResult
    public func switchChatGPTWorkspace(
        accountID: UUID,
        toWorkspaceID targetID: String
    ) throws -> (record: LocalAIAccountRecord, previousWorkspaceID: String?) {
        guard var record = account(id: accountID), record.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        guard let target = record.workspaces.first(where: { $0.id == targetID }) else {
            throw WorkspaceIsolationError.mismatch(expected: targetID, actual: record.selectedWorkspaceID ?? "(none)")
        }
        if target.isDeactivated {
            throw WorkspaceIsolationError.deactivatedWorkspace(target.displayTitle)
        }
        let previous = record.selectedWorkspaceID
        record.selectedWorkspaceID = target.id
        record.planLabel = target.displayTitle
        upsertAccount(record)
        return (record, previous)
    }

    @discardableResult
    public func reauthChatGPTWorkspaceSSO(accountID: UUID, workspaceID: String) async -> LocalAIAccountRecord? {
        await signInChatGPTLocal(workspaceHint: workspaceID, forceLogin: true, existingAccountID: accountID)
    }

    private func refreshChatGPTTokenIfNeeded(
        accountID: UUID,
        workspaceID: String?,
        force: Bool
    ) async throws -> String {
        guard let record = account(id: accountID), record.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let cleanWorkspaceID = workspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveWorkspaceID = (cleanWorkspaceID?.isEmpty == false) ? cleanWorkspaceID : nil
        let targetWorkspace = effectiveWorkspaceID.flatMap { wsID in
            record.workspaces.first(where: { $0.id == wsID })
        }

        let wsAccessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: effectiveWorkspaceID)
        let acctAccessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        let wsAccess = effectiveWorkspaceID != nil
            ? KeychainVault.loadString(forKey: wsAccessKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let acctAccess = KeychainVault.loadString(forKey: acctAccessKey)?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strict Personal <-> Business workspace token isolation:
        // Never fall back to account-level credentials for a Business/non-Personal workspace,
        // or when the account-level JWT `chatGPTAccountID` belongs to a different workspace.
        let acctJWTAccountID = acctAccess
            .flatMap { $0.isEmpty ? nil : LocalJWTClaims.decodeJWT($0)?.chatGPTAccountID }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let allowAccountFallback: Bool
        if let wsID = effectiveWorkspaceID {
            let isNonPersonalWorkspace: Bool
            if let targetWorkspace {
                isNonPersonalWorkspace = (targetWorkspace.classification != .personal)
            } else {
                isNonPersonalWorkspace = record.workspaces.contains(where: { $0.classification != .personal })
            }
            if isNonPersonalWorkspace {
                allowAccountFallback = false
            } else if let acctJWTAccountID, !acctJWTAccountID.isEmpty {
                allowAccountFallback = (acctJWTAccountID == wsID)
            } else {
                allowAccountFallback = record.workspaces.count <= 1
            }
        } else {
            allowAccountFallback = true
        }

        let workspaceReauthError: () -> LocalOAuthError = {
            let title = targetWorkspace?.displayTitle ?? effectiveWorkspaceID ?? "Workspace"
            return LocalOAuthError.refreshFailed(L10n.tr(
                "Workspace '\(title)' yêu cầu đăng nhập SSO riêng để giữ cách ly token (không dùng lại token tài khoản Personal). Hãy bấm 'Đăng nhập lại Workspace (SSO)' trong Cấu hình AI.",
                "Workspace '\(title)' requires dedicated SSO sign-in to preserve token isolation (account-level Personal tokens cannot be reused). Please tap 'Re-authenticate Workspace (SSO)' in AI Settings."
            ))
        }

        let existingAccess = (wsAccess?.isEmpty == false ? wsAccess : nil)
            ?? (allowAccountFallback && acctAccess?.isEmpty == false ? acctAccess : nil)

        if !force, let token = existingAccess, !token.isEmpty {
            let now = Date()
            let isExpiringSoon: Bool
            if let jwtExpiresAt = LocalJWTClaims.decodeJWT(token)?.expiresAt {
                isExpiringSoon = now.addingTimeInterval(120) >= jwtExpiresAt
            } else {
                isExpiringSoon = record.isTokenExpiringSoon(now: now, leewaySeconds: 120)
            }
            if !isExpiringSoon {
                return token
            }
        }

        let wsRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: effectiveWorkspaceID)
        let acctRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        let wsRefresh = effectiveWorkspaceID != nil
            ? KeychainVault.loadString(forKey: wsRefreshKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let acctRefresh = allowAccountFallback
            ? KeychainVault.loadString(forKey: acctRefreshKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let usedWorkspaceRefresh = (wsRefresh?.isEmpty == false)
        guard let refreshToken = (usedWorkspaceRefresh ? wsRefresh : acctRefresh),
              !refreshToken.isEmpty else {
            if !force, let token = existingAccess, !token.isEmpty {
                let isAlreadyExpired = LocalJWTClaims.decodeJWT(token)?.expiresAt.map { Date() >= $0 } ?? false
                if !isAlreadyExpired {
                    return token
                }
            }
            if effectiveWorkspaceID != nil && !allowAccountFallback {
                throw workspaceReauthError()
            }
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Phiên ChatGPT đã hết hạn. Vui lòng đăng nhập lại trong Cấu hình AI.",
                "ChatGPT session expired. Please sign in again in AI Settings."
            ))
        }

        guard let tokenURL = URL(string: "https://auth.openai.com/oauth/token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        req.httpBody = formEncodedBody([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", LocalOAuthEndpoints.openAICodexClientID)
        ])

        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = json["access_token"] as? String,
              !newAccess.isEmpty else {
            let detail = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.refreshFailed("HTTP \(status): \(detail)")
        }

        let newRefresh = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600

        guard var latest = account(id: accountID), latest.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }

        if usedWorkspaceRefresh && effectiveWorkspaceID != nil {
            KeychainVault.saveString(newAccess, forKey: wsAccessKey)
            if let newRefresh, !newRefresh.isEmpty {
                KeychainVault.saveString(newRefresh, forKey: wsRefreshKey)
            }
        } else {
            // Never copy account-level refreshed tokens into workspace-scoped keys.
            KeychainVault.saveString(newAccess, forKey: acctAccessKey)
            if let newRefresh, !newRefresh.isEmpty {
                KeychainVault.saveString(newRefresh, forKey: acctRefreshKey)
            }
            if let wsID = effectiveWorkspaceID,
               let refreshedJWTAccountID = LocalJWTClaims.decodeJWT(newAccess)?.chatGPTAccountID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !refreshedJWTAccountID.isEmpty,
               refreshedJWTAccountID != wsID {
                throw workspaceReauthError()
            }
        }

        if !usedWorkspaceRefresh || latest.selectedWorkspaceID == effectiveWorkspaceID {
            latest.tokenExpiresAt = LocalJWTClaims.decodeJWT(newAccess)?.expiresAt ?? Date().addingTimeInterval(expiresIn)
        }
        latest.lastRefreshedAt = Date()
        upsertAccount(latest)
        return newAccess
    }

    // MARK: - Flow 2: OpenRouter 1-Tap OAuth PKCE

    @discardableResult
    public func signInOpenRouterOAuth() async -> (record: LocalAIAccountRecord, apiKey: String)? {
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = L10n.tr("Đang mở OpenRouter 1-Tap OAuth...", "Opening OpenRouter 1-Tap OAuth...")
        defer {
            isAuthenticating = false
            activeWebSession = nil
        }

        let pkce = PKCEPair.generate()
        guard let authorizeURL = LocalOAuthEndpoints.openRouterAuthorizeURL(
            callbackURL: LocalOAuthEndpoints.openRouterDefaultCallbackURL,
            codeChallenge: pkce.challenge
        ) else {
            errorMessage = LocalOAuthError.invalidCallbackURL.localizedDescription
            statusMessage = nil
            return nil
        }

        do {
            let callbackURL = try await runCustomSchemeWebAuth(
                authorizeURL: authorizeURL,
                callbackScheme: LocalOAuthEndpoints.customURLScheme,
                ephemeral: false
            )
            let parsed = try LocalOAuthEndpoints.parseOAuthCallback(
                url: callbackURL,
                expectedScheme: LocalOAuthEndpoints.customURLScheme,
                expectedState: nil,
                expectedHost: LocalOAuthEndpoints.openRouterCallbackHost
            )

            statusMessage = L10n.tr("Đang nhận OpenRouter API Key tự động...", "Retrieving OpenRouter API key automatically...")
            guard let exchangeURL = URL(string: "https://openrouter.ai/api/v1/auth/keys") else {
                throw LocalOAuthError.invalidCallbackURL
            }
            var req = URLRequest(url: exchangeURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "code": parsed.code,
                "code_verifier": pkce.verifier,
                "code_challenge_method": "S256"
            ])

            let (data, response) = try await performBoundedAuthData(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let apiKey = (json["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !apiKey.isEmpty else {
                let detail = AIProviderClient.extractErrorMessage(data)
                throw LocalOAuthError.tokenExchangeFailed("OpenRouter (HTTP \(status)): \(detail)")
            }

            let labelInfo = await fetchOpenRouterKeyInfo(apiKey: apiKey)
            let existing = accounts.first(where: { $0.kind == .openRouterOAuth })
            let accountID = existing?.id ?? UUID()
            KeychainVault.saveString(apiKey, forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))

            let record = LocalAIAccountRecord(
                id: accountID,
                kind: .openRouterOAuth,
                email: labelInfo.label,
                displayName: labelInfo.label.isEmpty ? "OpenRouter OAuth" : labelInfo.label,
                planLabel: labelInfo.planLabel,
                workspaces: [],
                selectedWorkspaceID: nil,
                tokenExpiresAt: nil,
                lastRefreshedAt: Date(),
                customOAuthClientID: nil
            )
            upsertAccount(record)
            statusMessage = L10n.tr("Đã kết nối OpenRouter tự động (đã lưu Keychain).", "Connected OpenRouter automatically (saved in Keychain).")
            onAccountAuthenticated?(record)
            return (record, apiKey)
        } catch LocalOAuthError.cancelled {
            statusMessage = nil
            return nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
            return nil
        }
    }

    private func fetchOpenRouterKeyInfo(apiKey: String) async -> (label: String, planLabel: String) {
        guard let url = URL(string: "https://openrouter.ai/api/v1/auth/key") else {
            return ("OpenRouter", "OAuth Key")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await performBoundedAuthData(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let inner = json["data"] as? [String: Any] else {
                return ("OpenRouter", "OAuth Key")
            }
            let label = (inner["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "OpenRouter"
            let isFreeTier = (inner["is_free_tier"] as? Bool) ?? false
            let plan = isFreeTier ? "OpenRouter Free Tier" : "OpenRouter Paid / Credits"
            return (label.isEmpty ? "OpenRouter" : label, plan)
        } catch {
            return ("OpenRouter", "OAuth Key")
        }
    }

    // MARK: - Flow 3: GitHub Copilot (On-Device OAuth Device Flow)

    public func startGitHubCopilotDeviceFlow() {
        cancelActiveDeviceFlow()
        deviceFlowGeneration &+= 1
        let gen = deviceFlowGeneration
        errorMessage = nil
        statusMessage = L10n.tr("Đang xin mã đăng nhập GitHub Copilot...", "Requesting GitHub Copilot device code...")

        let pollingTask = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            do {
                guard let codeURL = URL(string: "https://github.com/login/device/code") else {
                    throw LocalOAuthError.invalidCallbackURL
                }
                var req = URLRequest(url: codeURL)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
                req.httpBody = self.formEncodedBody([
                    ("client_id", LocalOAuthEndpoints.githubCopilotClientID),
                    ("scope", "read:user")
                ])

                let (data, response) = try await self.performBoundedAuthData(for: req)
                guard !Task.isCancelled, self.deviceFlowGeneration == gen else { return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let deviceCode = json["device_code"] as? String,
                      let userCode = json["user_code"] as? String,
                      !deviceCode.isEmpty, !userCode.isEmpty else {
                    let msg = AIProviderClient.extractErrorMessage(data)
                    throw LocalOAuthError.tokenExchangeFailed("GitHub Device Flow (HTTP \(status)): \(msg)")
                }

                let rawURI = (json["verification_uri"] as? String) ?? "https://github.com/login/device"
                guard let verificationURL = LocalOAuthEndpoints.trustedVerificationURL(
                    rawURI,
                    allowedHosts: ["github.com"],
                    requiredPathPrefix: "/"
                ) else {
                    throw LocalOAuthError.tokenExchangeFailed("GitHub verification URL không hợp lệ.")
                }

                let expiresIn = (json["expires_in"] as? Int) ?? 900
                let interval = max(5, min((json["interval"] as? Int) ?? 5, 20))
                let expiresAt = Date().addingTimeInterval(TimeInterval(expiresIn))

                self.activeDeviceChallenge = LocalDeviceAuthChallenge(
                    kind: .githubCopilot,
                    userCode: userCode,
                    verificationURL: verificationURL,
                    expiresAt: expiresAt,
                    pollIntervalSeconds: interval
                )
                self.statusMessage = L10n.tr(
                    "Nhập mã trên GitHub rồi quay lại 3012 để kích hoạt Copilot.",
                    "Enter the code on GitHub and return to 3012 to activate Copilot."
                )

                try await self.pollGitHubCopilotDeviceFlow(
                    deviceCode: deviceCode,
                    intervalSeconds: interval,
                    expiresAt: expiresAt,
                    generation: gen
                )
            } catch is CancellationError {
                if self.deviceFlowGeneration == gen {
                    self.activeDeviceChallenge = nil
                    self.statusMessage = nil
                }
            } catch {
                if self.deviceFlowGeneration == gen {
                    self.activeDeviceChallenge = nil
                    self.errorMessage = error.localizedDescription
                    self.statusMessage = nil
                }
            }
        }
        resourcesBox.setDevicePollingTask(pollingTask)
    }

    private func pollGitHubCopilotDeviceFlow(
        deviceCode: String,
        intervalSeconds: Int,
        expiresAt: Date,
        generation: UInt64
    ) async throws {
        guard let tokenURL = URL(string: "https://github.com/login/oauth/access_token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var currentInterval = intervalSeconds

        while Date() < expiresAt {
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }
            try await Task.sleep(nanoseconds: UInt64(currentInterval) * 1_000_000_000)
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }

            var req = URLRequest(url: tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
            req.httpBody = formEncodedBody([
                ("client_id", LocalOAuthEndpoints.githubCopilotClientID),
                ("device_code", deviceCode),
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
            ])

            let (data, _) = try await performBoundedAuthData(for: req)
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            if let ghToken = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !ghToken.isEmpty {
                statusMessage = L10n.tr("Đang xác minh gói GitHub Copilot...", "Verifying GitHub Copilot subscription...")
                let userInfo = await fetchGitHubUserProfile(ghToken: ghToken)
                let copilotSession = try await exchangeGitHubTokenForCopilotSession(ghToken: ghToken)

                let existing = accounts.first(where: {
                    $0.kind == .githubCopilot
                        && !userInfo.login.isEmpty
                        && $0.displayName.caseInsensitiveCompare(userInfo.login) == .orderedSame
                })
                let accountID = existing?.id ?? UUID()

                KeychainVault.saveString(ghToken, forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
                KeychainVault.saveString(copilotSession.token, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))

                let record = LocalAIAccountRecord(
                    id: accountID,
                    kind: .githubCopilot,
                    email: userInfo.email,
                    displayName: userInfo.login.isEmpty ? "GitHub Copilot" : userInfo.login,
                    planLabel: copilotSession.planLabel,
                    workspaces: [],
                    selectedWorkspaceID: nil,
                    tokenExpiresAt: copilotSession.expiresAt,
                    lastRefreshedAt: Date(),
                    customOAuthClientID: nil
                )
                upsertAccount(record)
                activeDeviceChallenge = nil
                statusMessage = L10n.tr("Đã kết nối GitHub Copilot (\(record.planLabel)).", "Connected GitHub Copilot (\(record.planLabel)).")
                onAccountAuthenticated?(record)
                return
            }

            if let err = json["error"] as? String {
                switch err {
                case "authorization_pending":
                    continue
                case "slow_down":
                    currentInterval = min(currentInterval + 5, 30)
                    continue
                case "expired_token":
                    throw LocalOAuthError.tokenExchangeFailed(L10n.tr("Mã GitHub đã hết hạn.", "GitHub device code expired."))
                case "access_denied":
                    throw LocalOAuthError.cancelled
                default:
                    let desc = (json["error_description"] as? String) ?? err
                    throw LocalOAuthError.tokenExchangeFailed(desc)
                }
            }
        }

        throw LocalOAuthError.tokenExchangeFailed(L10n.tr("Mã GitHub đã hết hạn.", "GitHub device code expired."))
    }

    private func fetchGitHubUserProfile(ghToken: String) async -> (login: String, email: String) {
        guard let url = URL(string: "https://api.github.com/user") else { return ("", "") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(ghToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await performBoundedAuthData(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ("", "")
            }
            let login = (json["login"] as? String) ?? ""
            let email = (json["email"] as? String) ?? ""
            return (login, email)
        } catch {
            return ("", "")
        }
    }

    private struct CopilotSessionBundle {
        let token: String
        let expiresAt: Date
        let planLabel: String
    }

    private func exchangeGitHubTokenForCopilotSession(ghToken: String) async throws -> CopilotSessionBundle {
        guard let url = URL(string: "https://api.github.com/copilot_internal/v2/token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("token \(ghToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("3012/8.0", forHTTPHeaderField: "Editor-Version")
        req.setValue("3012-copilot/1.0", forHTTPHeaderField: "Editor-Plugin-Version")
        req.setValue("3012-Mobile-IDE/8.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionToken = (json["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sessionToken.isEmpty else {
            let msg = AIProviderClient.extractErrorMessage(data)
            if status == 401 || status == 403 || status == 404 {
                throw LocalOAuthError.tokenExchangeFailed(L10n.tr(
                    "Tài khoản GitHub này chưa kích hoạt GitHub Copilot Free/Pro/Business (HTTP \(status)): \(msg)",
                    "This GitHub account does not have GitHub Copilot Free/Pro/Business enabled (HTTP \(status)): \(msg)"
                ))
            }
            throw LocalOAuthError.tokenExchangeFailed("Copilot token (HTTP \(status)): \(msg)")
        }

        let expiresAt: Date = {
            if let ts = json["expires_at"] as? Double, ts > 0 {
                return Date(timeIntervalSince1970: ts)
            }
            if let ts = json["expires_at"] as? Int, ts > 0 {
                return Date(timeIntervalSince1970: Double(ts))
            }
            return Date().addingTimeInterval(25 * 60)
        }()
        let skuRaw = (json["sku"] as? String)?.lowercased() ?? ""
        let planLabel: String = {
            if skuRaw.contains("enterprise") { return "Copilot Enterprise" }
            if skuRaw.contains("business") { return "Copilot Business" }
            if skuRaw.contains("pro") || skuRaw.contains("yearly") || skuRaw.contains("monthly") { return "Copilot Pro" }
            if skuRaw.contains("free") { return "Copilot Free" }
            return skuRaw.isEmpty ? "GitHub Copilot" : "Copilot (\(skuRaw))"
        }()
        return CopilotSessionBundle(token: sessionToken, expiresAt: expiresAt, planLabel: planLabel)
    }

    private func validCopilotSessionToken(accountID: UUID) async throws -> String {
        guard let record = account(id: accountID), record.kind == .githubCopilot else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let sessionKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        if let existing = KeychainVault.loadString(forKey: sessionKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty,
           !record.isTokenExpiringSoon(leewaySeconds: 120) {
            return existing
        }

        let ghKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        guard let ghToken = KeychainVault.loadString(forKey: ghKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ghToken.isEmpty else {
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Phiên GitHub Copilot đã hết hạn. Vui lòng đăng nhập lại.",
                "GitHub Copilot session expired. Please sign in again."
            ))
        }

        let refreshed = try await exchangeGitHubTokenForCopilotSession(ghToken: ghToken)
        guard var latest = account(id: accountID), latest.kind == .githubCopilot else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        KeychainVault.saveString(refreshed.token, forKey: sessionKey)
        latest.tokenExpiresAt = refreshed.expiresAt
        latest.planLabel = refreshed.planLabel
        latest.lastRefreshedAt = Date()
        upsertAccount(latest)
        return refreshed.token
    }

    // MARK: - Flow 4: Google Gemini / Google AI (Local API Key + Optional Google OAuth PKCE)

    @discardableResult
    public func signInGoogleGeminiWithAPIKey(_ rawKey: String) async -> (record: LocalAIAccountRecord, apiKey: String)? {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = L10n.tr("Vui lòng nhập Google AI Studio API Key.", "Please enter a Google AI Studio API Key.")
            return nil
        }
        errorMessage = nil
        statusMessage = L10n.tr("Đang lưu Google Gemini API Key vào Keychain...", "Saving Google Gemini API Key to Keychain...")

        let existing = accounts.first(where: { $0.kind == .googleGemini })
        let accountID = existing?.id ?? UUID()
        KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
        KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
        KeychainVault.saveString(trimmed, forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))

        let record = LocalAIAccountRecord(
            id: accountID,
            kind: .googleGemini,
            email: "",
            displayName: "Google AI Studio",
            planLabel: "Gemini API Key",
            workspaces: [],
            selectedWorkspaceID: nil,
            tokenExpiresAt: nil,
            lastRefreshedAt: Date(),
            customOAuthClientID: nil
        )
        upsertAccount(record)
        statusMessage = L10n.tr("Đã kết nối Google Gemini (lưu trong Keychain).", "Connected Google Gemini (saved in Keychain).")
        onAccountAuthenticated?(record)
        return (record, trimmed)
    }

    @discardableResult
    public func signInGoogleGeminiOAuth(clientID rawClientID: String) async -> LocalAIAccountRecord? {
        let clientID = rawClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            errorMessage = L10n.tr(
                "Cần Google Cloud OAuth Client ID (Desktop/iOS) để đăng nhập Google OAuth PKCE.",
                "A Google Cloud OAuth Client ID is required for Google OAuth PKCE."
            )
            return nil
        }
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = L10n.tr("Đang mở Google OAuth 2.0 PKCE...", "Opening Google OAuth 2.0 PKCE...")
        googleCustomClientID = clientID
        defer {
            isAuthenticating = false
            activeWebSession = nil
            resourcesBox.stopLoopbackServer()
        }

        let pkce = PKCEPair.generate()
        let server = LoopbackOAuthServer(expectedPath: "/auth/callback")
        resourcesBox.setLoopbackServer(server)

        do {
            let port = try await server.start(preferredPort: nil)
            let redirectURI = "http://127.0.0.1:\(port)/auth/callback"
            guard let authorizeURL = LocalOAuthEndpoints.googleAuthorizeURL(
                clientID: clientID,
                redirectURI: redirectURI,
                codeChallenge: pkce.challenge,
                state: pkce.state
            ) else {
                throw LocalOAuthError.invalidCallbackURL
            }

            let callbackURL = try await runLoopbackWebAuth(
                authorizeURL: authorizeURL,
                server: server,
                ephemeral: false
            )
            let parsed = try LocalOAuthEndpoints.parseOAuthCallback(
                url: callbackURL,
                expectedScheme: "http",
                expectedState: pkce.state,
                expectedHost: "127.0.0.1",
                expectedPath: "/auth/callback"
            )

            guard let tokenURL = URL(string: "https://oauth2.googleapis.com/token") else {
                throw LocalOAuthError.invalidCallbackURL
            }
            var req = URLRequest(url: tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.httpBody = formEncodedBody([
                ("grant_type", "authorization_code"),
                ("code", parsed.code),
                ("client_id", clientID),
                ("redirect_uri", redirectURI),
                ("code_verifier", pkce.verifier)
            ])

            let (data, response) = try await performBoundedAuthData(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let accessToken = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !accessToken.isEmpty else {
                let msg = AIProviderClient.extractErrorMessage(data)
                throw LocalOAuthError.tokenExchangeFailed("Google OAuth (HTTP \(status)): \(msg)")
            }

            let refreshToken = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let idClaims = (json["id_token"] as? String).flatMap { LocalJWTClaims.decodeJWT($0) }
            let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600

            let existing = accounts.first(where: { $0.kind == .googleGemini })
            let accountID = existing?.id ?? UUID()
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
            KeychainVault.saveString(accessToken, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
            let googleRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
            if let refreshToken, !refreshToken.isEmpty {
                KeychainVault.saveString(refreshToken, forKey: googleRefreshKey)
            } else {
                KeychainVault.delete(forKey: googleRefreshKey)
            }

            let email = idClaims?.email ?? ""
            let record = LocalAIAccountRecord(
                id: accountID,
                kind: .googleGemini,
                email: email,
                displayName: idClaims?.name ?? (email.isEmpty ? "Google Gemini OAuth" : email),
                planLabel: "Google OAuth 2.0",
                workspaces: [],
                selectedWorkspaceID: nil,
                tokenExpiresAt: Date().addingTimeInterval(expiresIn),
                lastRefreshedAt: Date(),
                customOAuthClientID: clientID
            )
            upsertAccount(record)
            statusMessage = L10n.tr("Đã đăng nhập Google Gemini OAuth.", "Signed in with Google Gemini OAuth.")
            onAccountAuthenticated?(record)
            return record
        } catch LocalOAuthError.cancelled {
            statusMessage = nil
            return nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
            return nil
        }
    }

    // MARK: - Flow 5: Anthropic Claude (OAuth PKCE + 1-Tap Console API Key with Prompt Caching)

    @discardableResult
    public func signInAnthropicWithAPIKey(_ rawKey: String) async -> (record: LocalAIAccountRecord, apiKey: String)? {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = L10n.tr("Vui lòng nhập Anthropic API Key.", "Please enter an Anthropic API Key.")
            return nil
        }
        errorMessage = nil
        statusMessage = L10n.tr("Đang lưu Anthropic Claude Key (bật Prompt Caching)...", "Saving Anthropic Claude Key (Prompt Caching ON)...")

        let existing = accounts.first(where: { $0.kind == .anthropicClaude })
        let accountID = existing?.id ?? UUID()
        KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
        KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
        KeychainVault.saveString(trimmed, forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))

        let record = LocalAIAccountRecord(
            id: accountID,
            kind: .anthropicClaude,
            email: "",
            displayName: "Anthropic Claude",
            planLabel: "API Key • Prompt Caching ON",
            workspaces: [],
            selectedWorkspaceID: nil,
            tokenExpiresAt: nil,
            lastRefreshedAt: Date(),
            customOAuthClientID: nil
        )
        upsertAccount(record)
        statusMessage = L10n.tr("Đã kết nối Anthropic Claude.", "Connected Anthropic Claude.")
        onAccountAuthenticated?(record)
        return (record, trimmed)
    }

    @discardableResult
    public func signInAnthropicOAuth() async -> LocalAIAccountRecord? {
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = L10n.tr("Đang mở Anthropic Claude OAuth...", "Opening Anthropic Claude OAuth...")
        defer {
            isAuthenticating = false
            activeWebSession = nil
            resourcesBox.stopLoopbackServer()
        }

        let pkce = PKCEPair.generate()
        let server = LoopbackOAuthServer(expectedPath: "/callback")
        resourcesBox.setLoopbackServer(server)

        do {
            let port = try await server.start(preferredPort: nil)
            let redirectURI = "http://localhost:\(port)/callback"
            guard let authorizeURL = LocalOAuthEndpoints.anthropicAuthorizeURL(
                redirectURI: redirectURI,
                codeChallenge: pkce.challenge,
                state: pkce.state
            ) else {
                throw LocalOAuthError.invalidCallbackURL
            }

            let callbackURL = try await runLoopbackWebAuth(
                authorizeURL: authorizeURL,
                server: server,
                ephemeral: false
            )
            let parsed = try LocalOAuthEndpoints.parseOAuthCallback(
                url: callbackURL,
                expectedScheme: "http",
                expectedState: pkce.state,
                expectedHost: "127.0.0.1",
                expectedPath: "/callback"
            )

            guard let tokenURL = URL(string: "https://console.anthropic.com/v1/oauth/token") else {
                throw LocalOAuthError.invalidCallbackURL
            }
            var req = URLRequest(url: tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "grant_type": "authorization_code",
                "code": parsed.code,
                "state": pkce.state,
                "client_id": LocalOAuthEndpoints.anthropicOAuthClientID,
                "redirect_uri": redirectURI,
                "code_verifier": pkce.verifier
            ])

            let (data, response) = try await performBoundedAuthData(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let accessToken = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !accessToken.isEmpty else {
                let msg = AIProviderClient.extractErrorMessage(data)
                throw LocalOAuthError.tokenExchangeFailed(L10n.tr(
                    "Anthropic từ chối OAuth cho ứng dụng bên thứ 3 (HTTP \(status)): \(msg). Khuyên dùng Anthropic API Key (có Prompt Caching), GitHub Copilot, hoặc OpenRouter 1-Tap OAuth.",
                    "Anthropic declined third-party OAuth (HTTP \(status)): \(msg). Use Anthropic API Key (with Prompt Caching), GitHub Copilot, or OpenRouter 1-Tap OAuth instead."
                ))
            }

            let refreshToken = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600

            let existing = accounts.first(where: { $0.kind == .anthropicClaude })
            let accountID = existing?.id ?? UUID()
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
            KeychainVault.saveString(accessToken, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
            let anthropicRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
            if let refreshToken, !refreshToken.isEmpty {
                KeychainVault.saveString(refreshToken, forKey: anthropicRefreshKey)
            } else {
                KeychainVault.delete(forKey: anthropicRefreshKey)
            }

            let record = LocalAIAccountRecord(
                id: accountID,
                kind: .anthropicClaude,
                email: "",
                displayName: "Anthropic Claude OAuth",
                planLabel: "Claude OAuth • Prompt Caching ON",
                workspaces: [],
                selectedWorkspaceID: nil,
                tokenExpiresAt: Date().addingTimeInterval(expiresIn),
                lastRefreshedAt: Date(),
                customOAuthClientID: nil
            )
            upsertAccount(record)
            statusMessage = L10n.tr("Đã kết nối Anthropic Claude OAuth.", "Connected Anthropic Claude OAuth.")
            onAccountAuthenticated?(record)
            return record
        } catch LocalOAuthError.cancelled {
            statusMessage = nil
            return nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
            return nil
        }
    }

    // MARK: - Unified Outbound Access Token Resolution (with Hard Workspace Isolation Guard)

    public func validAccessToken(for profile: AIProviderProfile) async throws -> (token: String, accountIDHeader: String?) {
        guard let accountID = profile.localAccountID,
              let record = account(id: accountID) else {
            throw WorkspaceIsolationError.missingBoundAccount
        }

        switch profile.format {
        case .chatgptLocalOAuth:
            let verifiedWorkspaceID = try WorkspaceIsolationGuard.validateChatGPTOutbound(
                boundWorkspaceID: profile.localWorkspaceID,
                activeWorkspaceID: record.selectedWorkspaceID,
                knownWorkspaces: record.workspaces
            )
            let token = try await refreshChatGPTTokenIfNeeded(
                accountID: accountID,
                workspaceID: verifiedWorkspaceID,
                force: false
            )
            return (token, verifiedWorkspaceID)

        case .githubCopilot:
            let copilotToken = try await validCopilotSessionToken(accountID: accountID)
            return (copilotToken, nil)

        default:
            if let apiKey = storedAPIKey(forAccountID: accountID) {
                return (apiKey, nil)
            }
            if record.kind == .googleGemini {
                let refreshed = try await refreshGoogleOAuthTokenIfNeeded(accountID: accountID)
                return (refreshed, nil)
            }
            if record.kind == .anthropicClaude {
                let refreshed = try await refreshAnthropicOAuthTokenIfNeeded(accountID: accountID)
                return (refreshed, nil)
            }
            let accessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
            if let token = KeychainVault.loadString(forKey: accessKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !token.isEmpty {
                return (token, nil)
            }
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Không tìm thấy token trong Keychain cho \(record.displayName). Vui lòng đăng nhập lại.",
                "No Keychain credentials found for \(record.displayName). Please sign in again."
            ))
        }
    }

    public func usesOAuthBearerToken(for profile: AIProviderProfile) -> Bool {
        guard let accountID = profile.localAccountID,
              let record = account(id: accountID) else { return false }
        switch record.kind {
        case .chatgptLocal, .githubCopilot:
            return true
        case .googleGemini, .anthropicClaude:
            return storedAPIKey(forAccountID: accountID) == nil
                && hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
        case .openRouterOAuth:
            return false
        }
    }

    private func refreshGoogleOAuthTokenIfNeeded(accountID: UUID) async throws -> String {
        guard let record = account(id: accountID), record.kind == .googleGemini else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let accessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        let existing = KeychainVault.loadString(forKey: accessKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing, !existing.isEmpty, !record.isTokenExpiringSoon(leewaySeconds: 120) {
            return existing
        }
        let refreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        guard let refreshToken = KeychainVault.loadString(forKey: refreshKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !refreshToken.isEmpty,
              let clientID = record.customOAuthClientID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clientID.isEmpty,
              let tokenURL = URL(string: "https://oauth2.googleapis.com/token") else {
            if let existing, !existing.isEmpty { return existing }
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Phiên Google OAuth đã hết hạn. Vui lòng đăng nhập lại.",
                "Google OAuth session expired. Please sign in again."
            ))
        }

        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = formEncodedBody([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", clientID)
        ])
        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !newAccess.isEmpty else {
            let detail = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.refreshFailed("Google OAuth refresh (HTTP \(status)): \(detail)")
        }
        let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600
        guard var latest = account(id: accountID), latest.kind == .googleGemini else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        KeychainVault.saveString(newAccess, forKey: accessKey)
        latest.tokenExpiresAt = Date().addingTimeInterval(expiresIn)
        latest.lastRefreshedAt = Date()
        upsertAccount(latest)
        return newAccess
    }

    private func refreshAnthropicOAuthTokenIfNeeded(accountID: UUID) async throws -> String {
        guard let record = account(id: accountID), record.kind == .anthropicClaude else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let accessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        let existing = KeychainVault.loadString(forKey: accessKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing, !existing.isEmpty, !record.isTokenExpiringSoon(leewaySeconds: 120) {
            return existing
        }
        let refreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        guard let refreshToken = KeychainVault.loadString(forKey: refreshKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !refreshToken.isEmpty,
              let tokenURL = URL(string: "https://console.anthropic.com/v1/oauth/token") else {
            if let existing, !existing.isEmpty { return existing }
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Phiên Anthropic Claude OAuth đã hết hạn. Vui lòng đăng nhập lại.",
                "Anthropic Claude OAuth session expired. Please sign in again."
            ))
        }

        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": LocalOAuthEndpoints.anthropicOAuthClientID
        ])

        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !newAccess.isEmpty else {
            let detail = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.refreshFailed("Anthropic OAuth refresh (HTTP \(status)): \(detail)")
        }

        let newRefresh = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600
        guard var latest = account(id: accountID), latest.kind == .anthropicClaude else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        KeychainVault.saveString(newAccess, forKey: accessKey)
        if let newRefresh, !newRefresh.isEmpty {
            KeychainVault.saveString(newRefresh, forKey: refreshKey)
        }
        latest.tokenExpiresAt = Date().addingTimeInterval(expiresIn)
        latest.lastRefreshedAt = Date()
        upsertAccount(latest)
        return newAccess
    }

    // MARK: - Device Flow Control & Sign Out

    public func cancelActiveDeviceFlow() {
        deviceFlowGeneration &+= 1
        resourcesBox.cancelDevicePollingTask()
        activeDeviceChallenge = nil
        statusMessage = nil
    }

    public func signOut(accountID: UUID) {
        if let record = account(id: accountID) {
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
            var workspaceIDs = Set(record.workspaces.map(\.id))
            if let selectedID = record.selectedWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !selectedID.isEmpty {
                workspaceIDs.insert(selectedID)
            }
            for wsID in workspaceIDs {
                KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: wsID))
                KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: wsID))
            }
        }
        accounts.removeAll { $0.id == accountID }
        persistAccounts()
        statusMessage = L10n.tr("Đã đăng xuất và xoá toàn bộ token khỏi Keychain.", "Signed out and purged all tokens from Keychain.")
    }

    // MARK: - ASWebAuthenticationSession Runners

    private final class CustomSchemeWebAuthGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, Error>?
        private var session: ASWebAuthenticationSession?
        private var pendingResult: Result<URL, Error>?
        private var isFinished = false

        func attach(continuation: CheckedContinuation<URL, Error>, session: ASWebAuthenticationSession) -> Bool {
            lock.lock()
            if isFinished {
                let result = pendingResult ?? .failure(LocalOAuthError.cancelled)
                pendingResult = nil
                lock.unlock()
                continuation.resume(with: result)
                return false
            }
            if Task.isCancelled {
                isFinished = true
                lock.unlock()
                continuation.resume(throwing: LocalOAuthError.cancelled)
                return false
            }
            self.continuation = continuation
            self.session = session
            lock.unlock()
            return true
        }

        func resume(returning value: URL) {
            finish(.success(value), cancelSession: false)
        }

        func resume(throwing error: Error) {
            finish(.failure(error), cancelSession: false)
        }

        func cancel() {
            finish(.failure(LocalOAuthError.cancelled), cancelSession: true)
        }

        private struct UncheckedSendableSessionBox: @unchecked Sendable {
            let session: ASWebAuthenticationSession
        }

        private func finish(_ result: Result<URL, Error>, cancelSession: Bool) {
            lock.lock()
            guard !isFinished else {
                lock.unlock()
                return
            }
            isFinished = true
            let cont = continuation
            continuation = nil
            let activeSession = session
            session = nil
            if cont == nil {
                pendingResult = result
            }
            lock.unlock()

            if cancelSession, let activeSession {
                let sessionBox = UncheckedSendableSessionBox(session: activeSession)
                if Thread.isMainThread {
                    sessionBox.session.cancel()
                } else {
                    DispatchQueue.main.async {
                        sessionBox.session.cancel()
                    }
                }
            }
            cont?.resume(with: result)
        }
    }

    private func runCustomSchemeWebAuth(
        authorizeURL: URL,
        callbackScheme: String,
        ephemeral: Bool
    ) async throws -> URL {
        let gate = CustomSchemeWebAuthGate()
        defer {
            activeWebSession = nil
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let session = ASWebAuthenticationSession(
                    url: authorizeURL,
                    callbackURLScheme: callbackScheme
                ) { callbackURL, error in
                    if let callbackURL {
                        gate.resume(returning: callbackURL)
                        return
                    }
                    if let authError = error as? ASWebAuthenticationSessionError,
                       authError.code == .canceledLogin {
                        gate.resume(throwing: LocalOAuthError.cancelled)
                        return
                    }
                    gate.resume(throwing: error ?? LocalOAuthError.invalidCallbackURL)
                }
                session.presentationContextProvider = anchor
                session.prefersEphemeralWebBrowserSession = ephemeral
                guard gate.attach(continuation: continuation, session: session) else {
                    return
                }
                activeWebSession = session
                if !session.start() {
                    activeWebSession = nil
                    gate.resume(throwing: LocalOAuthError.tokenExchangeFailed("Không thể mở cửa sổ đăng nhập hệ thống (ASWebAuthenticationSession)."))
                }
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private func runLoopbackWebAuth(
        authorizeURL: URL,
        server: LoopbackOAuthServer,
        ephemeral: Bool
    ) async throws -> URL {
        let session = ASWebAuthenticationSession(
            url: authorizeURL,
            callbackURLScheme: LocalOAuthEndpoints.customURLScheme
        ) { [weak server] _, error in
            if let authError = error as? ASWebAuthenticationSessionError,
               authError.code == .canceledLogin {
                server?.cancel(with: LocalOAuthError.cancelled)
            } else if let error {
                server?.cancel(with: error)
            }
        }
        session.presentationContextProvider = anchor
        session.prefersEphemeralWebBrowserSession = ephemeral
        activeWebSession = session
        guard session.start() else {
            activeWebSession = nil
            server.stop()
            throw LocalOAuthError.tokenExchangeFailed("Không thể mở cửa sổ đăng nhập hệ thống (ASWebAuthenticationSession).")
        }
        defer {
            session.cancel()
            activeWebSession = nil
        }
        return try await server.waitForCallback(timeoutSeconds: 180)
    }

    private func formEncodedBody(_ pairs: [(String, String)]) -> Data? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let joined = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return joined.data(using: .utf8)
    }
}
