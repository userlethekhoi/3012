import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Live WebSocket Tester Controller (iOS 15+ URLSessionWebSocketTask)

private enum WebSocketLogDirection {
    case outgoing
    case incoming
    case system
    case error

    var badgeMeta: (label: String, color: Color) {
        switch self {
        case .outgoing: return ("OUT", .blue)
        case .incoming: return ("IN", .green)
        case .system: return ("SYS", .secondary)
        case .error: return ("ERR", .red)
        }
    }
}

struct WebSocketLogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let direction: WebSocketLogDirection
    let payload: String

    var formattedTime: String {
        timestamp.formatted(date: .omitted, time: .standard)
    }
}

private final class PowerToolsWebSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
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

private final class WebSocketCancellationBox: @unchecked Sendable {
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

@MainActor
final class LiveWebSocketTesterController: ObservableObject {
    @Published var isConnected: Bool = false
    @Published var isConnecting: Bool = false
    @Published var statusDetail: String = ""
    @Published var messages: [WebSocketLogEntry] = []

    private var activeTask: URLSessionWebSocketTask?
    private var connectionGeneration: UInt64 = 0
    private var activeSecretValues: [String] = []
    private let cancellationBox = WebSocketCancellationBox()

    private func scrub(_ text: String, extraSecrets: [String] = []) -> String {
        guard !text.isEmpty else { return text }
        var output = text
        for secret in activeSecretValues where !secret.isEmpty {
            output = output.replacingOccurrences(of: secret, with: "<REDACTED>")
        }
        for secret in extraSecrets where !secret.isEmpty {
            output = output.replacingOccurrences(of: secret, with: "<REDACTED>")
        }
        return output
    }

    private func handleDisconnect(generation: UInt64, isError: Bool, message: String) {
        guard connectionGeneration == generation,
              (isConnected || isConnecting || activeTask != nil) else {
            return
        }
        let safeMessage = scrub(message)
        connectionGeneration &+= 1
        isConnecting = false
        isConnected = false
        activeTask = nil
        activeSecretValues = []
        cancellationBox.cancelAll()
        if isError {
            statusDetail = safeMessage
            appendEntry(direction: .error, payload: safeMessage)
        } else {
            appendEntry(direction: .system, payload: safeMessage)
        }
    }

    func connect(
        rawURL: String,
        displayURL: String? = nil,
        headers: [HTTPHeaderPair] = [],
        secretValues: [String] = [],
        secretHeaderNames: Set<String> = []
    ) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss",
              let host = url.host,
              !host.isEmpty else {
            statusDetail = L10n.tr("URL WebSocket phải bắt đầu bằng ws:// hoặc wss://", "WebSocket URL must start with ws:// or wss://")
            appendEntry(direction: .error, payload: statusDetail)
            return
        }

        disconnect(silent: true)
        connectionGeneration &+= 1
        let gen = connectionGeneration
        var dedupSecrets: [String] = []
        for secret in secretValues where !secret.isEmpty {
            if !dedupSecrets.contains(secret) {
                dedupSecrets.append(secret)
            }
        }
        activeSecretValues = dedupSecrets

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        var effectiveSecretHeaders = secretHeaderNames
        for pair in headers {
            request.setValue(pair.value, forHTTPHeaderField: pair.key)
            if !PowerToolsNetworkSecurity.isSafeCrossOriginHeaderName(pair.key)
                || dedupSecrets.contains(where: { pair.value.contains($0) }) {
                effectiveSecretHeaders.insert(pair.key)
            }
        }

        isConnecting = true
        isConnected = false
        let safeShownURL = scrub(displayURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? trimmed)
        statusDetail = safeShownURL
        appendEntry(direction: .system, payload: "Connecting to \(safeShownURL)…")

        if PowerToolsNetworkSecurity.isPublicHostURL(url) {
            let hostToResolve = host
            let portToResolve = url.port ?? (scheme == "wss" ? 443 : 80)
            let capturedRequest = request
            let capturedSecretHeaders = effectiveSecretHeaders
            let dnsTask = Task { @MainActor [weak self] in
                let dnsOK = await Task.detached(priority: .userInitiated) {
                    PowerToolsNetworkSecurity.resolveAndValidatePublicHost(hostToResolve, port: portToResolve)
                }.value
                guard !Task.isCancelled, let self, self.connectionGeneration == gen else { return }
                guard dnsOK else {
                    self.handleDisconnect(
                        generation: gen,
                        isError: true,
                        message: L10n.tr(
                            "Đã chặn kết nối WebSocket: tên miền '\(hostToResolve)' phân giải về IP không công khai (SSRF DNS Guard).",
                            "Blocked WebSocket connection: host '\(hostToResolve)' resolved to a non-public IP address (SSRF DNS Guard)."
                        )
                    )
                    return
                }
                self.startWebSocketHandshake(
                    generation: gen,
                    url: url,
                    request: capturedRequest,
                    effectiveSecretHeaders: capturedSecretHeaders
                )
            }
            cancellationBox.setReceiveTask(dnsTask)
        } else {
            startWebSocketHandshake(
                generation: gen,
                url: url,
                request: request,
                effectiveSecretHeaders: effectiveSecretHeaders
            )
        }
    }

    private func startWebSocketHandshake(
        generation gen: UInt64,
        url: URL,
        request: URLRequest,
        effectiveSecretHeaders: Set<String>
    ) {
        guard connectionGeneration == gen else { return }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let delegate = PowerToolsWebSocketDelegate(
            generation: gen,
            initialURL: url,
            secretHeaderNames: effectiveSecretHeaders,
            onOpen: { [weak self] openGen, negotiatedProtocol in
                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == openGen else { return }
                    if !self.isConnected {
                        self.isConnecting = false
                        self.isConnected = true
                        let protoLabel = negotiatedProtocol.map { " (\($0))" } ?? ""
                        self.appendEntry(direction: .system, payload: "Connected\(protoLabel)")
                    }
                }
            },
            onClose: { [weak self] closeGen, closeCodeRaw, reasonData in
                let reasonText = reasonData.flatMap { String(data: $0, encoding: .utf8) }
                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == closeGen else { return }
                    let detail: String
                    if let reasonText, !reasonText.isEmpty {
                        detail = "Closed (code \(closeCodeRaw)): \(reasonText)"
                    } else {
                        detail = "Closed (code \(closeCodeRaw))"
                    }
                    self.handleDisconnect(generation: closeGen, isError: false, message: detail)
                }
            },
            onComplete: { [weak self] completeGen, errorDescription in
                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == completeGen else { return }
                    if let errorDescription {
                        let wasConnected = self.isConnected
                        let prefix = wasConnected ? "Disconnected" : "Handshake failed"
                        self.handleDisconnect(
                            generation: completeGen,
                            isError: !wasConnected,
                            message: "\(prefix): \(errorDescription)"
                        )
                    } else {
                        self.handleDisconnect(generation: completeGen, isError: false, message: "Disconnected")
                    }
                }
            },
            onSecurityViolation: { [weak self] secGen, blockedIP in
                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == secGen else { return }
                    self.handleDisconnect(
                        generation: secGen,
                        isError: true,
                        message: L10n.tr(
                            "Đã ngắt kết nối WebSocket: máy chủ phản hồi từ IP không công khai (\(blockedIP)).",
                            "Disconnected WebSocket: remote peer resolved to a non-public IP address (\(blockedIP))."
                        )
                    )
                }
            }
        )

        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let wsTask = session.webSocketTask(with: request)
        activeTask = wsTask

        let loop = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await wsTask.receive()
                    guard let self, self.connectionGeneration == gen else { break }
                    if !self.isConnected {
                        self.isConnecting = false
                        self.isConnected = true
                    }
                    switch message {
                    case .string(let text):
                        let bounded = self.scrub(PowerToolsBoundedHTTPClient.truncateUTF8Preview(text))
                        self.appendEntry(direction: .incoming, payload: bounded)
                    case .data(let data):
                        let preview = self.scrub(
                            PowerToolsBoundedHTTPClient.truncateUTF8Preview(
                                String(data: data, encoding: .utf8) ?? "<Binary \(data.count) bytes>"
                            )
                        )
                        self.appendEntry(direction: .incoming, payload: preview)
                    @unknown default:
                        self.appendEntry(direction: .incoming, payload: "<Unknown WebSocket frame>")
                    }
                } catch {
                    guard let self, self.connectionGeneration == gen else { break }
                    let wasConnected = self.isConnected
                    let prefix = wasConnected ? "Disconnected" : "Handshake failed"
                    self.handleDisconnect(
                        generation: gen,
                        isError: !wasConnected,
                        message: "\(prefix): \(error.localizedDescription)"
                    )
                    break
                }
            }
        }
        cancellationBox.replace(session: session, webSocketTask: wsTask, receiveTask: loop)
        wsTask.resume()
    }

    func send(text: String, displayText: String? = nil, secretValues: [String] = []) async {
        guard let wsTask = activeTask, isConnected else { return }
        for secret in secretValues where !secret.isEmpty {
            if !activeSecretValues.contains(secret) {
                activeSecretValues.append(secret)
            }
        }
        let safeDisplay = scrub(displayText ?? text, extraSecrets: secretValues)
        appendEntry(direction: .outgoing, payload: safeDisplay)
        do {
            try await wsTask.send(.string(text))
        } catch {
            appendEntry(direction: .error, payload: "Send failed: \(scrub(error.localizedDescription, extraSecrets: secretValues))")
        }
    }

    func disconnect(silent: Bool) {
        let wasActive = isConnected || isConnecting || activeTask != nil
        connectionGeneration &+= 1
        activeTask = nil
        activeSecretValues = []
        cancellationBox.cancelAll()
        isConnected = false
        isConnecting = false
        if !silent && wasActive {
            appendEntry(direction: .system, payload: "Disconnected by user")
        }
    }

    func clearLog() {
        messages.removeAll()
    }

    private func appendEntry(direction: WebSocketLogDirection, payload: String) {
        messages.insert(
            WebSocketLogEntry(timestamp: Date(), direction: direction, payload: payload),
            at: 0
        )
        if messages.count > 200 {
            messages = Array(messages.prefix(200))
        }
    }
}
