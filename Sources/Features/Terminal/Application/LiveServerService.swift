import Combine
import Darwin
import Foundation
import Network
import UIKit
import CoreImage

private struct LivePairUpdateResponsePayload: Encodable, Sendable {
    let accepted: Bool
    let snapshot: PairDocumentSnapshot
}

@MainActor
public final class LiveServerService: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var port: UInt16 = 5500
    @Published public private(set) var isBackgroundKeepAliveActive: Bool = false
    @Published public private(set) var reloadVersion: Int = 1

    // Share Link Controls (Default OFF — strict owner-only 127.0.0.1 until turned ON)
    @Published public var isShareLinkEnabled: Bool = false {
        didSet {
            shareBox.setEnabled(isShareLinkEnabled)
            if !isShareLinkEnabled {
                closeNonLoopbackConnections()
                recentRemoteViewers.removeAll()
                sharedViewerCount = 0
                activePublicTunnelURL = ""
            }
            refreshLANAddress()
        }
    }
    @Published public var sharePinCode: String = "" {
        didSet {
            let digitsOnly = String(sharePinCode.filter(\.isNumber).prefix(4))
            if digitsOnly != sharePinCode {
                sharePinCode = digitsOnly
                return
            }
            shareBox.setPinCode(digitsOnly)
        }
    }
    @Published public private(set) var sharedViewerCount: Int = 0
    @Published public private(set) var lanIPAddress: String = ""
    @Published public var activePublicTunnelURL: String = ""
    @Published public var isCreatingTunnel: Bool = false
    @Published public var isWebhookInspectorEnabled: Bool = false {
        didSet { webhookEnabledBox.enabled = isWebhookInspectorEnabled }
    }
    @Published public private(set) var capturedWebhooks: [CapturedWebhookRequest] = []
    @Published public private(set) var activePairSnapshot: PairDocumentSnapshot? = nil
    @Published public private(set) var activePairWorkspaceRootCanon: String? = nil
    @Published public private(set) var activePairFileCanon: String? = nil

    public let pairRoomStore = PairRoomStore()
    public var onPairRemoteContentAccepted: ((String, String) -> Void)?
    private var pairHostObserver: AnyCancellable? = nil
    private static let qrCIContext = CIContext()

    private final class LockedListenerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _listener: NWListener?

        var listener: NWListener? {
            get { lock.lock(); defer { lock.unlock() }; return _listener }
            set { lock.lock(); defer { lock.unlock() }; _listener = newValue }
        }

        func cancelAndClear() {
            lock.lock()
            let active = _listener
            _listener = nil
            lock.unlock()
            active?.stateUpdateHandler = nil
            active?.newConnectionHandler = nil
            active?.cancel()
        }
    }

    private let listenerBox = LockedListenerBox()
    private var listener: NWListener? {
        get { listenerBox.listener }
        set { listenerBox.listener = newValue }
    }
    private let serverQueue = DispatchQueue(label: "com.dev.app3012.liveserver", qos: .userInitiated)
    private var rootDirectory: URL?
    private var recentRemoteViewers: [String: Date] = [:]

    private final class LockedRootBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _url: URL?
        var url: URL? {
            get { lock.lock(); defer { lock.unlock() }; return _url }
            set { lock.lock(); defer { lock.unlock() }; _url = newValue }
        }
    }

    private final class VersionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: Int = 1
        var value: Int {
            get { lock.lock(); defer { lock.unlock() }; return _value }
            set { lock.lock(); defer { lock.unlock() }; _value = newValue }
        }
    }

    private final class LockedShareBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _enabled: Bool = false
        private var _pinCode: String = ""
        private var _sessionToken: String = LockedShareBox.makeSessionToken()
        private static let maxTrackedFailedHosts: Int = 512
        private static let failedAttemptTTL: TimeInterval = 300
        private var _failedAttempts: [String: (count: Int, blockedUntil: Date?, updatedAt: Date)] = [:]
        private var _nonLoopbackConns: [ObjectIdentifier: NWConnection] = [:]
        private var _activeConns: [ObjectIdentifier: NWConnection] = [:]

        private static func makeSessionToken() -> String {
            UUID().uuidString.replacingOccurrences(of: "-", with: "")
                + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }

        var enabled: Bool {
            lock.lock(); defer { lock.unlock() }; return _enabled
        }
        var pinCode: String {
            lock.lock(); defer { lock.unlock() }; return _pinCode
        }
        var sessionToken: String {
            lock.lock(); defer { lock.unlock() }; return _sessionToken
        }
        func setEnabled(_ val: Bool) {
            lock.lock()
            _enabled = val
            _sessionToken = Self.makeSessionToken()
            if !val { _failedAttempts.removeAll() }
            lock.unlock()
        }
        func setPinCode(_ val: String) {
            lock.lock()
            _pinCode = val
            _sessionToken = Self.makeSessionToken()
            _failedAttempts.removeAll()
            lock.unlock()
        }
        private func pruneFailedAttemptsLocked(now: Date) {
            _failedAttempts = _failedAttempts.filter { _, entry in
                if let until = entry.blockedUntil {
                    return now < until
                }
                return now.timeIntervalSince(entry.updatedAt) < Self.failedAttemptTTL
            }
            if _failedAttempts.count > Self.maxTrackedFailedHosts {
                let overflow = _failedAttempts.count - Self.maxTrackedFailedHosts
                let victims = _failedAttempts
                    .sorted { lhs, rhs in
                        let lBlocked = lhs.value.blockedUntil != nil
                        let rBlocked = rhs.value.blockedUntil != nil
                        if lBlocked != rBlocked { return !lBlocked }
                        return lhs.value.updatedAt < rhs.value.updatedAt
                    }
                    .prefix(overflow)
                for (key, _) in victims {
                    _failedAttempts.removeValue(forKey: key)
                }
            }
        }
        func isRateLimited(host: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            let now = Date()
            guard let entry = _failedAttempts[host] else { return false }
            if let until = entry.blockedUntil {
                if now < until { return true }
                _failedAttempts.removeValue(forKey: host)
                return false
            }
            if now.timeIntervalSince(entry.updatedAt) >= Self.failedAttemptTTL {
                _failedAttempts.removeValue(forKey: host)
            }
            return false
        }
        func recordFailedPin(host: String) {
            lock.lock(); defer { lock.unlock() }
            let now = Date()
            pruneFailedAttemptsLocked(now: now)
            let priorCount: Int
            if let existing = _failedAttempts[host] {
                if let until = existing.blockedUntil, now >= until {
                    priorCount = 0
                } else {
                    priorCount = existing.count
                }
            } else {
                priorCount = 0
                if _failedAttempts.count >= Self.maxTrackedFailedHosts {
                    if let oldestKey = _failedAttempts.min(by: { lhs, rhs in
                        let lBlocked = lhs.value.blockedUntil != nil
                        let rBlocked = rhs.value.blockedUntil != nil
                        if lBlocked != rBlocked { return !lBlocked }
                        return lhs.value.updatedAt < rhs.value.updatedAt
                    })?.key {
                        _failedAttempts.removeValue(forKey: oldestKey)
                    }
                }
            }
            let current = priorCount + 1
            let until: Date? = current >= 5 ? now.addingTimeInterval(60) : nil
            _failedAttempts[host] = (count: current, blockedUntil: until, updatedAt: now)
        }
        func clearFailedPin(host: String) {
            lock.lock(); defer { lock.unlock() }
            _failedAttempts.removeValue(forKey: host)
        }
        private static let maxActiveConnections: Int = 48

        func tryRegister(_ conn: NWConnection, isNonLoopback: Bool) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            let key = ObjectIdentifier(conn)
            if _activeConns[key] == nil && _activeConns.count >= Self.maxActiveConnections {
                return false
            }
            _activeConns[key] = conn
            if isNonLoopback {
                _nonLoopbackConns[key] = conn
            }
            return true
        }
        func unregister(_ conn: NWConnection) {
            lock.lock()
            let key = ObjectIdentifier(conn)
            _nonLoopbackConns.removeValue(forKey: key)
            _activeConns.removeValue(forKey: key)
            lock.unlock()
        }
        func closeAllNonLoopback() {
            lock.lock()
            let conns = Array(_nonLoopbackConns.values)
            for c in conns {
                _activeConns.removeValue(forKey: ObjectIdentifier(c))
            }
            _nonLoopbackConns.removeAll()
            lock.unlock()
            for c in conns {
                c.cancel()
            }
        }
        func closeAllConnections() {
            lock.lock()
            let conns = Array(_activeConns.values)
            _activeConns.removeAll()
            _nonLoopbackConns.removeAll()
            lock.unlock()
            for c in conns {
                c.cancel()
            }
        }
    }

    private final class LockedBoolBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _enabled: Bool = false
        var enabled: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _enabled }
            set { lock.lock(); defer { lock.unlock() }; _enabled = newValue }
        }
    }

    private let rootBox = LockedRootBox()
    private let versionBox = VersionBox()
    private let shareBox = LockedShareBox()
    private let webhookEnabledBox = LockedBoolBox()
    private let webhookStore = WebhookInspectorStore(maxItems: 50)

    public func clearCapturedWebhooks() {
        webhookStore.clear()
        capturedWebhooks = []
    }

    public var serverBaseURLString: String {
        "http://127.0.0.1:\(port)"
    }

    public var shareableLANURLString: String? {
        guard !lanIPAddress.isEmpty else { return nil }
        return "http://\(lanIPAddress):\(port)"
    }

    public var shareablePairURLString: String? {
        guard pairRoomStore.isActive else { return nil }
        let token = pairRoomStore.sessionToken
        guard !token.isEmpty else { return nil }
        if let lan = shareableLANURLString {
            return "\(lan)/__pair?token=\(token)"
        }
        return "\(serverBaseURLString)/__pair?token=\(token)"
    }

    @discardableResult
    public func startPairCodingRoom(
        filePath: String,
        content: String,
        hostName: String,
        workspaceRootCanon: String? = nil,
        fileCanon: String? = nil
    ) -> PairDocumentSnapshot {
        pairHostObserver?.cancel()
        pairHostObserver = nil
        let snapshot = pairRoomStore.startRoom(filePath: filePath, initialContent: content, hostName: hostName)
        activePairSnapshot = snapshot
        activePairWorkspaceRootCanon = workspaceRootCanon ?? rootDirectory.map { WorkspaceManager.canonicalPath($0) }
        activePairFileCanon = fileCanon
        return snapshot
    }

    public func attachPairHostSyncObserver(_ cancellable: AnyCancellable?) {
        pairHostObserver?.cancel()
        pairHostObserver = cancellable
    }

    public func stopPairCodingRoom() {
        pairRoomStore.stopRoom()
        activePairSnapshot = nil
        activePairWorkspaceRootCanon = nil
        activePairFileCanon = nil
        onPairRemoteContentAccepted = nil
        pairHostObserver?.cancel()
        pairHostObserver = nil
    }

    @discardableResult
    public func pushHostPairContent(content: String, filePath: String, hostName: String) -> PairDocumentSnapshot? {
        let updated = pairRoomStore.updateFromHost(content: content, filePath: filePath, hostName: hostName)
        activePairSnapshot = updated
        return updated
    }

    public init() {
        refreshLANAddress()
    }

    deinit {
        listenerBox.cancelAndClear()
        shareBox.closeAllConnections()
        Task { @MainActor in
            AudioKeepAliveCoordinator.shared.setLiveServerKeepAlive(false)
        }
    }

    public func refreshLANAddress() {
        lanIPAddress = Self.discoverWiFiLANIPAddress() ?? ""
    }

    private func closeNonLoopbackConnections() {
        shareBox.closeAllNonLoopback()
    }

    public func recordRemoteViewer(host: String) {
        let now = Date()
        recentRemoteViewers[host] = now
        recentRemoteViewers = recentRemoteViewers.filter { now.timeIntervalSince($0.value) < 25 }
        let updatedCount = recentRemoteViewers.count
        if sharedViewerCount != updatedCount {
            sharedViewerCount = updatedCount
        }
    }

    public func start(serving directory: URL, preferredPort: UInt16 = 5500, keepAliveInBackground: Bool = true) {
        let newRootCanon = WorkspaceManager.canonicalPath(directory)
        if pairRoomStore.isActive,
           let activeRoot = activePairWorkspaceRootCanon,
           activeRoot != newRootCanon {
            stopPairCodingRoom()
        }
        self.rootDirectory = directory
        self.rootBox.url = directory
        refreshLANAddress()
        if isRunning {
            notifyFileChanged()
            updateBackgroundKeepAlive(enabled: keepAliveInBackground)
            return
        }
        tryStartListener(on: preferredPort, attemptsRemaining: 10, keepAlive: keepAliveInBackground)
    }

    private func tryStartListener(on candidatePort: UInt16, attemptsRemaining: Int, keepAlive: Bool) {
        listenerBox.cancelAndClear()
        guard let nwPort = NWEndpoint.Port(rawValue: candidatePort) else {
            isRunning = false
            isShareLinkEnabled = false
            updateBackgroundKeepAlive(enabled: false)
            return
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: params, on: nwPort)

            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                Task { @MainActor in
                    guard let self, let newListener, self.listener === newListener else { return }
                    switch state {
                    case .ready:
                        self.port = candidatePort
                        self.isRunning = true
                        self.refreshLANAddress()
                        self.updateBackgroundKeepAlive(enabled: keepAlive)
                    case .waiting(let err):
                        if case .posix = err {
                            self.listenerBox.cancelAndClear()
                            self.isRunning = false
                            self.updateBackgroundKeepAlive(enabled: false)
                            if attemptsRemaining > 0 && candidatePort < 65535 {
                                self.tryStartListener(on: candidatePort + 1, attemptsRemaining: attemptsRemaining - 1, keepAlive: keepAlive)
                            } else {
                                self.isShareLinkEnabled = false
                            }
                        }
                    case .failed:
                        self.listenerBox.cancelAndClear()
                        self.isRunning = false
                        self.updateBackgroundKeepAlive(enabled: false)
                        if attemptsRemaining > 0 && candidatePort < 65535 {
                            self.tryStartListener(on: candidatePort + 1, attemptsRemaining: attemptsRemaining - 1, keepAlive: keepAlive)
                        } else {
                            self.isShareLinkEnabled = false
                        }
                    case .cancelled:
                        self.listenerBox.cancelAndClear()
                        self.isRunning = false
                        self.isShareLinkEnabled = false
                        self.updateBackgroundKeepAlive(enabled: false)
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                self.handleHTTPConnection(connection)
            }

            self.listener = newListener
            newListener.start(queue: serverQueue)
        } catch {
            isRunning = false
            updateBackgroundKeepAlive(enabled: false)
            if attemptsRemaining > 0 && candidatePort < 65535 {
                tryStartListener(on: candidatePort + 1, attemptsRemaining: attemptsRemaining - 1, keepAlive: keepAlive)
            } else {
                isShareLinkEnabled = false
            }
        }
    }

    public func stop() {
        stopPairCodingRoom()
        shareBox.closeAllConnections()
        isShareLinkEnabled = false
        listenerBox.cancelAndClear()
        isRunning = false
        updateBackgroundKeepAlive(enabled: false)
    }

    public func updateRootDirectory(_ directory: URL) {
        // Hot-swap root directory atomically without restarting NWListener (keeps :5500 stable!)
        let oldRootCanon = rootDirectory.map { WorkspaceManager.canonicalPath($0) }
        let newRootCanon = WorkspaceManager.canonicalPath(directory)
        if pairRoomStore.isActive,
           (oldRootCanon != newRootCanon || (activePairWorkspaceRootCanon != nil && activePairWorkspaceRootCanon != newRootCanon)) {
            stopPairCodingRoom()
        }
        self.rootDirectory = directory
        self.rootBox.url = directory
        notifyFileChanged()
    }

    public func notifyFileChanged() {
        reloadVersion += 1
        versionBox.value = reloadVersion
    }

    public func openInSafari(relativePath: String = "index.html") {
        guard !BiometricVaultService.shared.isLocked else { return }
        let encoded = Self.encodeRelativePath(relativePath)
        let urlString = encoded.isEmpty ? serverBaseURLString : "http://localhost:\(port)/\(encoded)"
        if let url = URL(string: urlString) {
            UIApplication.shared.open(url)
        }
    }

    public func updateBackgroundKeepAlive(enabled: Bool) {
        let shouldEnable = enabled && isRunning
        isBackgroundKeepAliveActive = AudioKeepAliveCoordinator.shared.setLiveServerKeepAlive(shouldEnable)
    }

    // MARK: - HTTP Request Reader & Share Gatekeeper
    nonisolated private static func endpointHostString(_ endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            switch host {
            case .ipv4(let v4):
                return "\(v4)"
            case .ipv6(let v6):
                return "\(v6)"
            case .name(let name, _):
                return name
            @unknown default:
                return ""
            }
        default:
            return ""
        }
    }

    nonisolated private static func isLoopbackHost(_ rawHost: String) -> Bool {
        let cleaned = rawHost.components(separatedBy: "%").first?.lowercased() ?? ""
        return cleaned == "127.0.0.1"
            || cleaned == "::1"
            || cleaned == "0:0:0:0:0:0:0:1"
            || cleaned == "::ffff:127.0.0.1"
            || cleaned == "localhost"
    }

    nonisolated private func receiveHTTPRequest(
        on connection: NWConnection,
        accumulated: Data,
        completion: @escaping @Sendable (Data?) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                completion(nil)
                return
            }
            var buffer = accumulated
            if let chunk {
                buffer.append(chunk)
            }
            if error != nil {
                completion(nil)
                return
            }
            if (chunk == nil || chunk?.isEmpty == true) && isComplete {
                completion(buffer.isEmpty ? nil : buffer)
                return
            }
            let headerEnd = Data("\r\n\r\n".utf8)
            if let headerRange = buffer.range(of: headerEnd) {
                let headerSlice = buffer[..<headerRange.lowerBound]
                let headerStr = String(data: headerSlice, encoding: .utf8) ?? ""
                let isPairUpdateRoute = headerStr.hasPrefix("POST /__pair/update")
                var isAuthorizedPairUpdate = false
                if isPairUpdateRoute {
                    let firstLine = headerStr.components(separatedBy: "\r\n").first ?? ""
                    let parts = firstLine.split(separator: " ")
                    let rawTarget = parts.count >= 2 ? String(parts[1]) : ""
                    let queryStr = rawTarget.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
                    let pairToken = Self.extractQueryValue(named: "token", from: queryStr)
                    if !self.pairRoomStore.isActive || !self.pairRoomStore.isValidToken(pairToken) {
                        completion(buffer)
                        return
                    }
                    isAuthorizedPairUpdate = true
                }
                let maxAllowedBytes = isAuthorizedPairUpdate ? (1024 * 1024) : 65536
                let declaredBodyLen = WebhookInspectorParser.extractContentLength(from: headerStr)
                if isAuthorizedPairUpdate && declaredBodyLen > max(0, maxAllowedBytes - headerRange.upperBound) {
                    completion(buffer)
                    return
                }
                let expectedBodyLen = min(
                    max(0, maxAllowedBytes - headerRange.upperBound),
                    declaredBodyLen
                )
                let receivedBodyLen = buffer.count - headerRange.upperBound
                if receivedBodyLen >= expectedBodyLen || buffer.count >= maxAllowedBytes || isComplete {
                    completion(buffer.isEmpty ? nil : buffer)
                    return
                }
            } else if buffer.count >= 65536 || isComplete {
                completion(buffer.isEmpty ? nil : buffer)
                return
            }
            self.receiveHTTPRequest(on: connection, accumulated: buffer, completion: completion)
        }
    }

    private final class SendableWorkItemBox: @unchecked Sendable {
        let item: DispatchWorkItem
        init(_ item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }

    nonisolated private func sendAndClose(
        _ response: Data,
        on connection: NWConnection,
        timeoutSeconds: TimeInterval = 20
    ) {
        let sendTimeoutBox = SendableWorkItemBox(DispatchWorkItem { [weak self, weak connection] () -> Void in
            guard let connection else { return }
            self?.shareBox.unregister(connection)
            connection.cancel()
        })
        serverQueue.asyncAfter(deadline: .now() + timeoutSeconds, execute: sendTimeoutBox.item)
        connection.send(content: response, completion: .contentProcessed { [weak self] _ in
            sendTimeoutBox.cancel()
            self?.shareBox.unregister(connection)
            connection.cancel()
        })
    }

    nonisolated private func handleHTTPConnection(_ connection: NWConnection) {
        let remoteHost = Self.endpointHostString(connection.endpoint)
        let isLocalOwner = Self.isLoopbackHost(remoteHost)

        guard shareBox.tryRegister(connection, isNonLoopback: !isLocalOwner) else {
            connection.cancel()
            return
        }

        if !isLocalOwner && !shareBox.enabled {
            let deniedHTML = """
            <html><body style="font-family:-apple-system,sans-serif;background:#0f172a;color:#f8fafc;padding:2rem;">
            <h2>3012 Live Preview — Sharing Is Turned Off</h2>
            <p>Chủ dự án đã tắt liên kết chia sẻ Live Server trên ứng dụng 3012 iOS.</p>
            </body></html>
            """
            let resp = Self.buildHTTPResponse(status: "403 Forbidden", contentType: "text/html; charset=utf-8", body: Data(deniedHTML.utf8), allowCORS: isLocalOwner)
            connection.start(queue: serverQueue)
            sendAndClose(resp, on: connection)
            return
        }

        let timeoutBox = SendableWorkItemBox(DispatchWorkItem { [weak self, weak connection] () -> Void in
            guard let connection else { return }
            self?.shareBox.unregister(connection)
            connection.cancel()
        })
        serverQueue.asyncAfter(deadline: .now() + 10, execute: timeoutBox.item)

        connection.start(queue: serverQueue)
        receiveHTTPRequest(on: connection, accumulated: Data()) { [weak self] data in
            timeoutBox.cancel()
            guard let self else {
                connection.cancel()
                return
            }
            guard let data else {
                self.shareBox.unregister(connection)
                connection.cancel()
                return
            }
            let headerEndMarker = Data("\r\n\r\n".utf8)
            let headerData = data.range(of: headerEndMarker).map { data[..<$0.lowerBound] } ?? data[...]
            guard let requestText = String(data: headerData, encoding: .utf8) else {
                self.shareBox.unregister(connection)
                connection.cancel()
                return
            }

            if !isLocalOwner && !self.shareBox.enabled {
                let resp = Self.buildHTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: Data("403 Sharing Disabled".utf8), allowCORS: isLocalOwner)
                self.sendAndClose(resp, on: connection)
                return
            }

            let lines = requestText.components(separatedBy: "\r\n")
            let firstLine = lines.first ?? "GET / HTTP/1.1"
            let parts = firstLine.split(separator: " ")
            let rawPath = parts.count >= 2 ? String(parts[1]) : "/"
            let pathComps = rawPath.components(separatedBy: "?")
            let pathOnly = pathComps.first ?? "/"
            let queryStr = pathComps.count > 1 ? pathComps[1] : ""

            // Optional 4-digit PIN gate for external shared viewers (owner 127.0.0.1 always bypasses).
            // Token-authenticated /__pair* routes enforce their own high-entropy room token and are exempt from the generic PIN HTML redirect.
            let isPairRoute = (pathOnly == "/__pair" || pathOnly == "/__pair/state" || pathOnly == "/__pair/update")
            let requiredPIN = self.shareBox.pinCode
            let viewerHostKey = remoteHost.isEmpty ? "viewer" : remoteHost
            if !isLocalOwner && !requiredPIN.isEmpty && !isPairRoute {
                let expectedCookie = "3012_auth=\(self.shareBox.sessionToken)"
                let hasValidCookie = lines.contains { line in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard trimmed.lowercased().hasPrefix("cookie:") else { return false }
                    let rawCookies = String(trimmed.dropFirst("cookie:".count))
                    return rawCookies
                        .split(separator: ";")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .contains(expectedCookie)
                }

                if !hasValidCookie {
                    if self.shareBox.isRateLimited(host: viewerHostKey) {
                        let resp = Self.buildHTTPResponse(
                            status: "429 Too Many Requests",
                            contentType: "text/plain; charset=utf-8",
                            body: Data("Too many wrong PIN attempts. Retry in 60 seconds.".utf8),
                            allowCORS: isLocalOwner,
                            extraHeaders: ["Retry-After: 60"]
                        )
                        self.sendAndClose(resp, on: connection)
                        return
                    }

                    let queryPIN = Self.extractQueryValue(named: "pin", from: queryStr)
                    if (pathOnly == "/__3012_auth" || queryPIN != nil), let queryPIN, !queryPIN.isEmpty {
                        if queryPIN == requiredPIN {
                            self.shareBox.clearFailedPin(host: viewerHostKey)
                            let token = self.shareBox.sessionToken
                            let redirHeaders = [
                                "HTTP/1.1 302 Found",
                                "Location: /",
                                "Set-Cookie: 3012_auth=\(token); Path=/; HttpOnly; SameSite=Lax",
                                "Content-Length: 0",
                                "Connection: close",
                                "",
                                ""
                            ].joined(separator: "\r\n")
                            self.sendAndClose(Data(redirHeaders.utf8), on: connection)
                            return
                        } else {
                            self.shareBox.recordFailedPin(host: viewerHostKey)
                        }
                    }

                    let pinHTML = Self.buildPinGateHTML(wrongAttempt: queryPIN != nil && !queryPIN!.isEmpty)
                    let resp = Self.buildHTTPResponse(status: "401 Unauthorized", contentType: "text/html; charset=utf-8", body: Data(pinHTML.utf8), allowCORS: isLocalOwner)
                    self.sendAndClose(resp, on: connection)
                    return
                }
            }

            // Only count external viewers after PIN authentication has succeeded (pair routes count after token check).
            if !isLocalOwner && !isPairRoute {
                Task { @MainActor [weak self] in
                    self?.recordRemoteViewer(host: viewerHostKey)
                }
            }

            if pathOnly == "/__3012_version" {
                let body = Data("\(self.versionBox.value)".utf8)
                let response = Self.buildHTTPResponse(status: "200 OK", contentType: "text/plain; charset=utf-8", body: body, allowCORS: isLocalOwner)
                self.sendAndClose(response, on: connection)
                return
            }

            if WebhookInspectorParser.isWebhookPath(pathOnly) {
                guard self.webhookEnabledBox.enabled else {
                    let resp = Self.buildHTTPResponse(
                        status: "403 Forbidden",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"Webhook Inspector is disabled in 3012"}"#.utf8),
                        allowCORS: true
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }
                guard let captured = WebhookInspectorParser.parse(rawData: data, remoteHost: viewerHostKey) else {
                    let resp = Self.buildHTTPResponse(
                        status: "400 Bad Request",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"Malformed webhook request"}"#.utf8),
                        allowCORS: true
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }
                let updated = self.webhookStore.append(captured)
                Task { @MainActor [weak self] in
                    self?.capturedWebhooks = updated
                }
                let replyPayload: [String: Any] = [
                    "ok": true,
                    "captured": true,
                    "id": captured.id,
                    "method": captured.method
                ]
                let replyBody = (try? JSONSerialization.data(withJSONObject: replyPayload))
                    ?? Data(#"{"ok":true,"captured":true}"#.utf8)
                let resp = Self.buildHTTPResponse(
                    status: "200 OK",
                    contentType: "application/json; charset=utf-8",
                    body: replyBody,
                    allowCORS: true
                )
                self.sendAndClose(resp, on: connection)
                return
            }

            if isPairRoute {
                let httpMethod = parts.first.map { String($0).uppercased() } ?? "GET"
                if !isLocalOwner && !self.shareBox.enabled {
                    let resp = Self.buildHTTPResponse(
                        status: "403 Forbidden",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"LAN sharing is disabled in 3012"}"#.utf8),
                        allowCORS: false
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                guard self.pairRoomStore.isActive else {
                    let resp = Self.buildHTTPResponse(
                        status: "404 Not Found",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"No active pair-coding room"}"#.utf8),
                        allowCORS: false
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                let pairToken = Self.extractQueryValue(named: "token", from: queryStr)
                guard self.pairRoomStore.isValidToken(pairToken) else {
                    let resp = Self.buildHTTPResponse(
                        status: "403 Forbidden",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"Invalid or missing pair room token"}"#.utf8),
                        allowCORS: false
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                if !isLocalOwner {
                    Task { @MainActor [weak self] in
                        self?.recordRemoteViewer(host: viewerHostKey)
                    }
                }

                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601

                if pathOnly == "/__pair" {
                    guard httpMethod == "GET" else {
                        let resp = Self.buildHTTPResponse(
                            status: "405 Method Not Allowed",
                            contentType: "application/json; charset=utf-8",
                            body: Data(#"{"ok":false,"error":"GET required"}"#.utf8),
                            allowCORS: false,
                            extraHeaders: ["Allow: GET"]
                        )
                        self.sendAndClose(resp, on: connection)
                        return
                    }
                    guard let snap = self.pairRoomStore.currentSnapshot() else {
                        let resp = Self.buildHTTPResponse(
                            status: "404 Not Found",
                            contentType: "text/plain; charset=utf-8",
                            body: Data("Pair room closed".utf8),
                            allowCORS: false
                        )
                        self.sendAndClose(resp, on: connection)
                        return
                    }
                    let fileName = (snap.filePath as NSString).lastPathComponent
                    let html = PairRoomStore.buildBrowserPairClientHTML(
                        roomCode: snap.roomCode,
                        fileName: fileName.isEmpty ? snap.filePath : fileName
                    )
                    let resp = Self.buildHTTPResponse(
                        status: "200 OK",
                        contentType: "text/html; charset=utf-8",
                        body: Data(html.utf8),
                        allowCORS: false,
                        extraHeaders: ["Referrer-Policy: no-referrer"]
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                if pathOnly == "/__pair/state" {
                    guard httpMethod == "GET" else {
                        let resp = Self.buildHTTPResponse(
                            status: "405 Method Not Allowed",
                            contentType: "application/json; charset=utf-8",
                            body: Data(#"{"ok":false,"error":"GET required"}"#.utf8),
                            allowCORS: false,
                            extraHeaders: ["Allow: GET"]
                        )
                        self.sendAndClose(resp, on: connection)
                        return
                    }
                    guard let snap = self.pairRoomStore.currentSnapshot(),
                          let jsonData = try? encoder.encode(snap) else {
                        let resp = Self.buildHTTPResponse(
                            status: "404 Not Found",
                            contentType: "application/json; charset=utf-8",
                            body: Data(#"{"ok":false,"error":"Pair room unavailable"}"#.utf8),
                            allowCORS: false
                        )
                        self.sendAndClose(resp, on: connection)
                        return
                    }
                    let resp = Self.buildHTTPResponse(
                        status: "200 OK",
                        contentType: "application/json; charset=utf-8",
                        body: jsonData,
                        allowCORS: false
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                // POST /__pair/update
                guard httpMethod == "POST" else {
                    let resp = Self.buildHTTPResponse(
                        status: "405 Method Not Allowed",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"POST required"}"#.utf8),
                        allowCORS: false,
                        extraHeaders: ["Allow: POST"]
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                let maxPairWireBytes = 1024 * 1024
                let declaredContentLength = WebhookInspectorParser.extractContentLength(from: requestText)
                let headerByteCount = headerData.count + headerEndMarker.count
                if declaredContentLength > max(0, maxPairWireBytes - headerByteCount) {
                    let resp = Self.buildHTTPResponse(
                        status: "413 Payload Too Large",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"Payload exceeds maximum allowed size"}"#.utf8),
                        allowCORS: false
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                let bodySlice: Data
                if let sepRange = data.range(of: headerEndMarker) {
                    bodySlice = Data(data[sepRange.upperBound...])
                } else {
                    bodySlice = Data()
                }

                if declaredContentLength > 0 && bodySlice.count < declaredContentLength {
                    let resp = Self.buildHTTPResponse(
                        status: "400 Bad Request",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"Incomplete request body"}"#.utf8),
                        allowCORS: false
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                guard let jsonObj = try? JSONSerialization.jsonObject(with: bodySlice) as? [String: Any],
                      let newContent = (jsonObj["content"] as? String) ?? (jsonObj["newContent"] as? String) else {
                    let resp = Self.buildHTTPResponse(
                        status: "400 Bad Request",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"Invalid JSON update payload"}"#.utf8),
                        allowCORS: false
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                if newContent.utf8.count > PairRoomStore.maxContentUTF8Bytes {
                    let resp = Self.buildHTTPResponse(
                        status: "413 Payload Too Large",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"Content exceeds 512 KiB limit"}"#.utf8),
                        allowCORS: false
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                let peerID = (jsonObj["peerID"] as? String) ?? viewerHostKey
                let displayName = (jsonObj["displayName"] as? String) ?? "Guest"
                let baseRevision = (jsonObj["baseRevision"] as? Int) ?? 0
                let cursorLine = (jsonObj["cursorLine"] as? Int) ?? 1
                let cursorColumn = (jsonObj["cursorColumn"] as? Int) ?? 1

                let outcome = self.pairRoomStore.applyRemoteUpdate(
                    roomToken: pairToken ?? "",
                    peerID: peerID,
                    displayName: displayName,
                    baseRevision: baseRevision,
                    newContent: newContent,
                    cursorLine: cursorLine,
                    cursorColumn: cursorColumn
                )

                guard let updatedSnap = outcome.snapshot,
                      let replyData = try? encoder.encode(LivePairUpdateResponsePayload(
                          accepted: outcome.accepted,
                          snapshot: updatedSnap
                      )) else {
                    let resp = Self.buildHTTPResponse(
                        status: "403 Forbidden",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"error":"Update rejected"}"#.utf8),
                        allowCORS: false
                    )
                    self.sendAndClose(resp, on: connection)
                    return
                }

                let accepted = outcome.accepted
                let expectedRoomCode = updatedSnap.roomCode
                let expectedRevision = updatedSnap.revision
                let expectedFilePath = updatedSnap.filePath
                let expectedContent = updatedSnap.content
                Task { @MainActor [weak self] in
                    guard let self,
                          self.pairRoomStore.isValidToken(pairToken),
                          let latest = self.pairRoomStore.currentSnapshot(),
                          latest.roomCode == expectedRoomCode else {
                        return
                    }
                    self.activePairSnapshot = latest
                    if accepted && latest.revision == expectedRevision {
                        self.onPairRemoteContentAccepted?(expectedFilePath, expectedContent)
                    }
                }

                let resp = Self.buildHTTPResponse(
                    status: accepted ? "200 OK" : "409 Conflict",
                    contentType: "application/json; charset=utf-8",
                    body: replyData,
                    allowCORS: false
                )
                self.sendAndClose(resp, on: connection)
                return
            }

            guard let rootDir = self.rootBox.url else {
                let resp = Self.buildHTTPResponse(status: "503 Service Unavailable", contentType: "text/plain", body: Data("Workspace not mounted".utf8), allowCORS: isLocalOwner)
                self.sendAndClose(resp, on: connection)
                return
            }

            guard let decodedPath = pathOnly.removingPercentEncoding,
                  !decodedPath.contains("\0") else {
                let resp = Self.buildHTTPResponse(
                    status: "400 Bad Request",
                    contentType: "text/plain; charset=utf-8",
                    body: Data("400 Bad Request".utf8),
                    allowCORS: isLocalOwner
                )
                self.sendAndClose(resp, on: connection)
                return
            }
            let hasForbiddenDotfile = decodedPath
                .split(separator: "/", omittingEmptySubsequences: true)
                .contains { $0.hasPrefix(".") && $0 != ".well-known" }
            if hasForbiddenDotfile {
                let forbidden = Data("403 Forbidden".utf8)
                let resp = Self.buildHTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: forbidden, allowCORS: isLocalOwner)
                self.sendAndClose(resp, on: connection)
                return
            }

            let relative = decodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

            // Prevent path traversal, workspace symlink escapes, post-symlink dotfiles, and secret leaks.
            let resolvedRoot = rootDir.resolvingSymlinksInPath().standardizedFileURL
            if Self.containsWorkspaceSymlink(relativePath: relative, under: resolvedRoot) {
                let forbidden = Data("403 Forbidden".utf8)
                let resp = Self.buildHTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: forbidden, allowCORS: isLocalOwner)
                self.sendAndClose(resp, on: connection)
                return
            }

            let targetURL = (relative.isEmpty ? resolvedRoot : resolvedRoot.appendingPathComponent(relative))
                .resolvingSymlinksInPath()
                .standardizedFileURL
            let rootPath = resolvedRoot.path
            guard Self.isCanonicalPathPermitted(targetURL, rootPath: rootPath) else {
                let forbidden = Data("403 Forbidden".utf8)
                let resp = Self.buildHTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: forbidden, allowCORS: isLocalOwner)
                self.sendAndClose(resp, on: connection)
                return
            }

            let fm = FileManager.default
            var resolvedURL = targetURL
            var isDir: ObjCBool = false
            var directoryToList: URL? = nil

            if fm.fileExists(atPath: resolvedURL.path, isDirectory: &isDir), isDir.boolValue {
                let indexURL = resolvedURL.appendingPathComponent("index.html")
                var isIndexDir: ObjCBool = false
                if fm.fileExists(atPath: indexURL.path, isDirectory: &isIndexDir), !isIndexDir.boolValue {
                    resolvedURL = indexURL
                } else if let fallbackHTML = Self.firstHTMLFile(in: resolvedURL) {
                    resolvedURL = fallbackHTML
                } else {
                    directoryToList = resolvedURL
                }
            } else if relative == "index.html", !fm.fileExists(atPath: resolvedURL.path) {
                if let fallbackHTML = Self.firstHTMLFile(in: resolvedRoot) {
                    resolvedURL = fallbackHTML
                } else {
                    directoryToList = resolvedRoot
                }
            }

            if directoryToList == nil {
                if Self.isSymlinkPath(resolvedURL.path) {
                    let forbidden = Data("403 Forbidden".utf8)
                    let resp = Self.buildHTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: forbidden, allowCORS: isLocalOwner)
                    self.sendAndClose(resp, on: connection)
                    return
                }
                resolvedURL = resolvedURL.resolvingSymlinksInPath().standardizedFileURL
                guard Self.isCanonicalPathPermitted(resolvedURL, rootPath: rootPath) else {
                    let forbidden = Data("403 Forbidden".utf8)
                    let resp = Self.buildHTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: forbidden, allowCORS: isLocalOwner)
                    self.sendAndClose(resp, on: connection)
                    return
                }
            }

            if let listDir = directoryToList {
                let listingHTML = Self.buildDirectoryListingHTML(for: listDir, relativePath: relative)
                let resp = Self.buildHTTPResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(listingHTML.utf8), allowCORS: isLocalOwner)
                self.sendAndClose(resp, on: connection)
                return
            }

            let fd = Darwin.open(resolvedURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                let openErr = errno
                if openErr == ELOOP {
                    let forbidden = Data("403 Forbidden".utf8)
                    let resp = Self.buildHTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: forbidden, allowCORS: isLocalOwner)
                    self.sendAndClose(resp, on: connection)
                    return
                }
                let escapedRel = Self.escapeHTML(relative)
                let notFoundHTML = """
                <html><body style="font-family:sans-serif;background:#0f172a;color:#e2e8f0;padding:2rem;">
                <h2>3012 Live Server — 404 Not Found</h2>
                <p>File <code>/\(escapedRel)</code> does not exist in the current workspace.</p>
                </body></html>
                """
                let resp = Self.buildHTTPResponse(status: "404 Not Found", contentType: "text/html; charset=utf-8", body: Data(notFoundHTML.utf8), allowCORS: isLocalOwner)
                self.sendAndClose(resp, on: connection)
                return
            }
            var st = Darwin.stat()
            guard Darwin.fstat(fd, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                  st.st_size >= 0,
                  let totalFileBytes = Int(exactly: st.st_size) else {
                _ = Darwin.close(fd)
                let forbidden = Data("403 Forbidden".utf8)
                let resp = Self.buildHTTPResponse(status: "403 Forbidden", contentType: "text/plain", body: forbidden, allowCORS: isLocalOwner)
                self.sendAndClose(resp, on: connection)
                return
            }
            let fileHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? fileHandle.close() }

            let ext = resolvedURL.pathExtension.lowercased()
            let mime = Self.mimeType(for: ext)
            let isHTML = (ext == "html" || ext == "htm")

            // Stream Range requests directly via FileHandle without loading the full file into RAM.
            if !isHTML, let rangeHeader = lines.first(where: { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("range:") }) {
                let rawSpec = rangeHeader.trimmingCharacters(in: .whitespaces).dropFirst("range:".count).trimmingCharacters(in: .whitespaces).lowercased()
                if rawSpec.hasPrefix("bytes=") {
                    let byteSpec = String(rawSpec.dropFirst("bytes=".count))
                    let firstRange = byteSpec.split(separator: ",").first.map(String.init) ?? byteSpec
                    let bounds = firstRange.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    if totalFileBytes == 0 {
                        let resp = Self.buildHTTPResponse(
                            status: "416 Range Not Satisfiable",
                            contentType: "text/plain",
                            body: Data(),
                            allowCORS: isLocalOwner,
                            extraHeaders: ["Content-Range: bytes */0", "Accept-Ranges: bytes"]
                        )
                        self.sendAndClose(resp, on: connection)
                        return
                    }
                    if bounds.count == 2 {
                        let startStr = bounds[0].trimmingCharacters(in: .whitespaces)
                        let endStr = bounds[1].trimmingCharacters(in: .whitespaces)
                        var parsedRange: ClosedRange<Int>? = nil
                        let maxChunkBytes = 8 * 1024 * 1024
                        if startStr.isEmpty, let suffixLen = Int(endStr), suffixLen > 0 {
                            let start = max(0, totalFileBytes - min(suffixLen, maxChunkBytes))
                            parsedRange = start...(totalFileBytes - 1)
                        } else if let start = Int(startStr), start >= 0, start < totalFileBytes {
                            let requestedEnd = endStr.isEmpty ? (totalFileBytes - 1) : min(totalFileBytes - 1, Int(endStr) ?? (totalFileBytes - 1))
                            let cappedEnd = min(requestedEnd, start + maxChunkBytes - 1)
                            if start <= cappedEnd {
                                parsedRange = start...cappedEnd
                            }
                        }
                        if let r = parsedRange {
                            do {
                                try fileHandle.seek(toOffset: UInt64(r.lowerBound))
                                guard let slice = try fileHandle.read(upToCount: r.count), !slice.isEmpty else {
                                    let resp = Self.buildHTTPResponse(
                                        status: "416 Range Not Satisfiable",
                                        contentType: "text/plain",
                                        body: Data(),
                                        allowCORS: isLocalOwner,
                                        extraHeaders: ["Content-Range: bytes */\(totalFileBytes)", "Accept-Ranges: bytes"]
                                    )
                                    self.sendAndClose(resp, on: connection)
                                    return
                                }
                                let actualEnd = r.lowerBound + slice.count - 1
                                let resp = Self.buildHTTPResponse(
                                    status: "206 Partial Content",
                                    contentType: mime,
                                    body: slice,
                                    allowCORS: isLocalOwner,
                                    extraHeaders: [
                                        "Accept-Ranges: bytes",
                                        "Content-Range: bytes \(r.lowerBound)-\(actualEnd)/\(totalFileBytes)"
                                    ]
                                )
                                self.sendAndClose(resp, on: connection)
                                return
                            } catch {
                                let resp = Self.buildHTTPResponse(
                                    status: "500 Internal Server Error",
                                    contentType: "text/plain",
                                    body: Data("Could not read requested byte range".utf8),
                                    allowCORS: isLocalOwner
                                )
                                self.sendAndClose(resp, on: connection)
                                return
                            }
                        } else {
                            let resp = Self.buildHTTPResponse(
                                status: "416 Range Not Satisfiable",
                                contentType: "text/plain",
                                body: Data(),
                                allowCORS: isLocalOwner,
                                extraHeaders: ["Content-Range: bytes */\(totalFileBytes)", "Accept-Ranges: bytes"]
                            )
                            self.sendAndClose(resp, on: connection)
                            return
                        }
                    }
                }
            }

            let maxFullResponseBytes = 32 * 1024 * 1024
            if totalFileBytes > maxFullResponseBytes {
                let resp = Self.buildHTTPResponse(
                    status: "413 Payload Too Large",
                    contentType: "text/plain; charset=utf-8",
                    body: Data("File exceeds 32 MiB full-body limit. Request with HTTP Range headers for streaming.".utf8),
                    allowCORS: isLocalOwner,
                    extraHeaders: ["Accept-Ranges: bytes"]
                )
                self.sendAndClose(resp, on: connection)
                return
            }

            guard var fileData = try? (fileHandle.read(upToCount: maxFullResponseBytes + 1) ?? Data()) else {
                let resp = Self.buildHTTPResponse(status: "500 Internal Server Error", contentType: "text/plain", body: Data("Could not read file".utf8), allowCORS: isLocalOwner)
                self.sendAndClose(resp, on: connection)
                return
            }
            if fileData.count > maxFullResponseBytes {
                let resp = Self.buildHTTPResponse(
                    status: "413 Payload Too Large",
                    contentType: "text/plain; charset=utf-8",
                    body: Data("File exceeds 32 MiB full-body limit. Request with HTTP Range headers for streaming.".utf8),
                    allowCORS: isLocalOwner,
                    extraHeaders: ["Accept-Ranges: bytes"]
                )
                self.sendAndClose(resp, on: connection)
                return
            }

            if isHTML, var htmlStr = String(data: fileData, encoding: .utf8) {
                let liveReloadSnippet = """
                <script>
                (function(){
                  let currentVer = null;
                  setInterval(async () => {
                    try {
                      const r = await fetch('/__3012_version', { cache: 'no-store' });
                      if (r.status === 403 || r.status === 401) { window.location.reload(); return; }
                      const v = await r.text();
                      if (currentVer === null) { currentVer = v; }
                      else if (v !== currentVer) { window.location.reload(); }
                    } catch (_) {}
                  }, 450);
                })();
                </script>
                """
                if let range = htmlStr.range(of: "</body>", options: .caseInsensitive) {
                    htmlStr.replaceSubrange(range, with: liveReloadSnippet + "\n</body>")
                } else {
                    htmlStr += liveReloadSnippet
                }
                fileData = Data(htmlStr.utf8)
            }

            let response = Self.buildHTTPResponse(
                status: "200 OK",
                contentType: mime,
                body: fileData,
                allowCORS: isLocalOwner,
                extraHeaders: isHTML ? [] : ["Accept-Ranges: bytes"]
            )
            self.sendAndClose(response, on: connection)
        }
    }

    nonisolated private static func extractQueryValue(named key: String, from query: String) -> String? {
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 && String(kv[0]) == key {
                return String(kv[1]).removingPercentEncoding ?? String(kv[1])
            }
        }
        return nil
    }

    nonisolated private static func buildPinGateHTML(wrongAttempt: Bool) -> String {
        """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>3012 Live Preview — Nhập mã PIN</title>
          <style>
            body { margin:0; min-height:100vh; display:grid; place-items:center; background:#0f172a; color:#f8fafc; font-family:-apple-system,sans-serif; padding:20px; }
            form { max-width:340px; width:100%; background:#1e293b; border:1px solid #334155; border-radius:16px; padding:24px; text-align:center; }
            input { width:100%; box-sizing:border-box; font-size:20px; text-align:center; letter-spacing:8px; padding:12px; border-radius:10px; border:1px solid #475569; background:#0f172a; color:#fff; margin:12px 0; }
            button { width:100%; padding:12px; border-radius:10px; border:0; background:#2563eb; color:#fff; font-weight:700; font-size:15px; cursor:pointer; }
            .err { color:#f87171; font-size:13px; margin-bottom:8px; }
          </style>
        </head>
        <body>
          <form method="GET" action="/__3012_auth">
            <h3>3012 Live Preview</h3>
            <p style="font-size:13px;color:#94a3b8;">Nhập mã PIN 4 số từ chủ dự án để xem.</p>
            \(wrongAttempt ? "<div class='err'>Sai mã PIN, vui lòng thử lại.</div>" : "")
            <input name="pin" type="password" inputmode="numeric" maxlength="4" placeholder="••••" autofocus required />
            <button type="submit">Mở Preview</button>
          </form>
        </body>
        </html>
        """
    }

    nonisolated public static func discoverWiFiLANIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            guard let ifaAddr = interface.ifa_addr else { continue }
            let addrFamily = ifaAddr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                guard let ifaName = interface.ifa_name else { continue }
                let name = String(cString: ifaName)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let rc = getnameinfo(ifaAddr, socklen_t(ifaAddr.pointee.sa_len),
                                         &hostname, socklen_t(hostname.count),
                                         nil, socklen_t(0), NI_NUMERICHOST)
                    guard rc == 0 else { continue }
                    let ip = String(cString: hostname)
                    if !ip.isEmpty && !ip.hasPrefix("127.") {
                        address = ip
                        if name == "en0" { break }
                    }
                }
            }
        }
        return address
    }

    public static func generateQRCodeImage(from text: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = qrCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    nonisolated public static func encodeRelativePath(_ relativePath: String) -> String {
        let segments = relativePath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { seg -> String in
                let s = String(seg)
                return s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s
            }
        return segments.joined(separator: "/")
    }

    nonisolated private static func firstHTMLFile(in directory: URL) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return entries
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            .first { url in
                guard !isSymlinkPath(url.path) else { return false }
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
                let ext = url.pathExtension.lowercased()
                return ext == "html" || ext == "htm"
            }
    }

    nonisolated private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    nonisolated private static func buildDirectoryListingHTML(for directory: URL, relativePath: String) -> String {
        let entries = ((try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []).sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }

        let baseRel = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let listItems: String = entries.compactMap { url -> String? in
            if isSymlinkPath(url.path) {
                return nil
            }
            let name = url.lastPathComponent
            let hrefRel = baseRel.isEmpty ? name : "\(baseRel)/\(name)"
            if AgentContextSecretGuard.isSensitivePath(hrefRel) {
                return nil
            }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let display = isDir ? "\(name)/" : name
            let hrefEncoded = "/" + encodeRelativePath(hrefRel)
            let escapedDisplay = escapeHTML(display)
            return "<li><a href=\"\(hrefEncoded)\">\(escapedDisplay)</a></li>"
        }.joined(separator: "\n")

        let titlePath = escapeHTML(baseRel.isEmpty ? "/" : "/\(baseRel)")
        return """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>3012 Live Server — \(titlePath)</title>
          <style>
            body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; background: #0f172a; color: #e2e8f0; padding: 1.5rem; line-height: 1.6; }
            h2 { color: #10b981; margin-bottom: 0.5rem; }
            ul { list-style: none; padding: 0; }
            li { margin: 0.4rem 0; }
            a { color: #38bdf8; text-decoration: none; font-family: monospace; font-size: 1rem; }
          </style>
        </head>
        <body>
          <h2>3012 Live Server — \(titlePath)</h2>
          <p>Không có tệp <code>index.html</code>. Chọn tệp trong thư mục:</p>
          <ul>\(listItems.isEmpty ? "<li><em>(Thư mục trống)</em></li>" : listItems)</ul>
        </body>
        </html>
        """
    }

    nonisolated private static func isSymlinkPath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    nonisolated private static func containsWorkspaceSymlink(relativePath: String, under resolvedRoot: URL) -> Bool {
        guard !relativePath.isEmpty else { return false }
        var current = resolvedRoot
        for segment in relativePath.split(separator: "/", omittingEmptySubsequences: true) {
            current = current.appendingPathComponent(String(segment))
            if isSymlinkPath(current.path) {
                return true
            }
        }
        return false
    }

    nonisolated private static func isCanonicalPathPermitted(_ canonicalURL: URL, rootPath: String) -> Bool {
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let canonicalRelPath: String
        if canonicalURL.path == rootPath {
            canonicalRelPath = ""
        } else if canonicalURL.path.hasPrefix(rootPrefix) {
            canonicalRelPath = String(canonicalURL.path.dropFirst(rootPrefix.count))
        } else {
            return false
        }
        if canonicalRelPath.isEmpty {
            return true
        }
        let hasForbiddenDotfile = canonicalRelPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .contains { $0.hasPrefix(".") && $0 != ".well-known" }
        if hasForbiddenDotfile {
            return false
        }
        if AgentContextSecretGuard.isSensitivePath(canonicalRelPath) {
            return false
        }
        return true
    }

    nonisolated private static func buildHTTPResponse(
        status: String,
        contentType: String,
        body: Data,
        allowCORS: Bool = false,
        extraHeaders: [String] = []
    ) -> Data {
        var headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store, no-cache, must-revalidate"
        ]
        if allowCORS {
            headerLines.append("Access-Control-Allow-Origin: *")
        }
        headerLines.append(contentsOf: extraHeaders)
        headerLines.append("Connection: close")
        headerLines.append("")
        headerLines.append("")
        let headers = headerLines.joined(separator: "\r\n")
        var full = Data(headers.utf8)
        full.append(body)
        return full
    }

    nonisolated private static func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "ts", "tsx", "jsx": return "text/plain; charset=utf-8"
        case "json", "map": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "ico": return "image/x-icon"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        case "pdf": return "application/pdf"
        case "xml": return "application/xml; charset=utf-8"
        case "wasm": return "application/wasm"
        default: return "text/plain; charset=utf-8"
        }
    }
}
