import Foundation

final class PowerToolsWebSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let generation: UInt64
    private let initialScheme: String
    private let initialHost: String
    private let initialPort: Int
    private let initialWasPublic: Bool
    private let secretHeaderNames: Set<String>
    private let onOpen: @Sendable (UInt64, String?) -> Void
    private let onClose: @Sendable (UInt64, Int, Data?) -> Void
    private let onComplete: @Sendable (UInt64, String?) -> Void
    private let onSecurityViolation: @Sendable (UInt64, String) -> Void

    init(
        generation: UInt64,
        initialURL: URL,
        secretHeaderNames: Set<String> = [],
        onOpen: @escaping @Sendable (UInt64, String?) -> Void,
        onClose: @escaping @Sendable (UInt64, Int, Data?) -> Void,
        onComplete: @escaping @Sendable (UInt64, String?) -> Void,
        onSecurityViolation: @escaping @Sendable (UInt64, String) -> Void
    ) {
        self.generation = generation
        let scheme = initialURL.scheme?.lowercased() ?? ""
        let secure = (scheme == "wss" || scheme == "https")
        self.initialScheme = scheme
        self.initialHost = initialURL.host?.lowercased() ?? ""
        self.initialPort = initialURL.port ?? (secure ? 443 : 80)
        self.initialWasPublic = PowerToolsNetworkSecurity.isPublicHostURL(initialURL)
        self.secretHeaderNames = secretHeaderNames
        self.onOpen = onOpen
        self.onClose = onClose
        self.onComplete = onComplete
        self.onSecurityViolation = onSecurityViolation
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        if initialWasPublic,
           let responseURL = webSocketTask.response?.url,
           !PowerToolsNetworkSecurity.isPublicHostURL(responseURL) {
            webSocketTask.cancel(with: .policyViolation, reason: nil)
            onSecurityViolation(generation, responseURL.host ?? initialHost)
            return
        }
        onOpen(generation, `protocol`)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        onClose(generation, closeCode.rawValue, reason)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        guard initialWasPublic else { return }
        for tx in metrics.transactionMetrics {
            if tx.resourceFetchType == .localCache {
                continue
            }
            guard let rawAddress = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAddress.isEmpty else {
                continue
            }
            if !PowerToolsNetworkSecurity.isPublicIPAddress(rawAddress) {
                if let wsTask = task as? URLSessionWebSocketTask {
                    wsTask.cancel(with: .policyViolation, reason: nil)
                } else {
                    task.cancel()
                }
                onSecurityViolation(generation, rawAddress)
                return
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        onComplete(generation, error?.localizedDescription)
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
              ["ws", "wss", "http", "https"].contains(nextScheme),
              let nextHost = nextURL.host?.lowercased(),
              !nextHost.isEmpty else {
            completionHandler(nil)
            return
        }
        let initialSecure = (initialScheme == "wss" || initialScheme == "https")
        let prevScheme = response.url?.scheme?.lowercased() ?? initialScheme
        let prevSecure = (prevScheme == "wss" || prevScheme == "https")
        let nextSecure = (nextScheme == "wss" || nextScheme == "https")

        // Block wss/https -> ws/http downgrade
        if (initialSecure || prevSecure) && !nextSecure {
            completionHandler(nil)
            return
        }

        let prevHost = response.url?.host?.lowercased() ?? initialHost
        let prevPort = response.url?.port ?? (prevSecure ? 443 : 80)
        let nextPort = nextURL.port ?? (nextSecure ? 443 : 80)

        // If the initial target was a public host, block redirects into loopback/link-local/metadata/RFC1918/ULA
        if initialWasPublic {
            guard PowerToolsNetworkSecurity.resolveAndValidatePublicHost(nextHost, port: nextPort) else {
                completionHandler(nil)
                return
            }
        }

        let isCrossOrigin = (nextHost != initialHost)
            || (nextPort != initialPort)
            || (nextSecure != initialSecure)
            || (nextHost != prevHost)
            || (nextPort != prevPort)
            || (nextSecure != prevSecure)

        var sanitized = request
        if isCrossOrigin {
            PowerToolsNetworkSecurity.stripSensitiveHeaders(from: &sanitized, extraHeaderNames: secretHeaderNames)
        }
        completionHandler(sanitized)
    }
}

final class WebSocketCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    func replace(session: URLSession?, webSocketTask: URLSessionWebSocketTask?, receiveTask: Task<Void, Never>?) {
        lock.lock()
        let prevSession = self.session
        let prevWS = self.webSocketTask
        let prevReceive = self.receiveTask
        self.session = session
        self.webSocketTask = webSocketTask
        self.receiveTask = receiveTask
        lock.unlock()

        prevReceive?.cancel()
        prevWS?.cancel(with: .normalClosure, reason: nil)
        prevSession?.invalidateAndCancel()
    }

    func setReceiveTask(_ task: Task<Void, Never>?) {
        lock.lock()
        let prevReceive = self.receiveTask
        self.receiveTask = task
        lock.unlock()
        prevReceive?.cancel()
    }

    func cancelAll() {
        replace(session: nil, webSocketTask: nil, receiveTask: nil)
    }

    deinit {
        cancelAll()
    }
}
