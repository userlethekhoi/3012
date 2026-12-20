import CryptoKit
import Foundation
import Network
import SwiftUI

public enum PCSyncTransportMode: String, Equatable {
    case disconnected
    case wifiLAN
    case internet4G

    public var badgeLabel: String {
        switch self {
        case .disconnected: return "Offline"
        case .wifiLAN: return "Wi-Fi LAN"
        case .internet4G: return "4G/5G Relay"
        }
    }
}

public struct PCSyncLogEntry: Identifiable, Equatable {
    public let id = UUID()
    public let timestamp: Date
    public let direction: String // "IN", "OUT", "SYS", "ERR"
    public let detail: String
}

public struct SyncOutboxItem: Codable, Identifiable, Equatable {
    public let id: UUID
    public let kind: String // "upsert", "delete", "rename", "mkdir"
    public let path: String
    public let oldPath: String?
    public let content: String?
    public let isDir: Bool?
    public let queuedAt: Date

    public init(
        id: UUID = UUID(),
        kind: String,
        path: String,
        oldPath: String?,
        content: String?,
        isDir: Bool?,
        queuedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.path = path
        self.oldPath = oldPath
        self.content = content
        self.isDir = isDir
        self.queuedAt = queuedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let decodedUUID = try? c.decode(UUID.self, forKey: .id) {
            self.id = decodedUUID
        } else if let strID = try? c.decode(String.self, forKey: .id),
                  let parsed = UUID(uuidString: strID) {
            self.id = parsed
        } else {
            self.id = UUID()
        }
        self.kind = try c.decode(String.self, forKey: .kind)
        self.path = try c.decode(String.self, forKey: .path)
        self.oldPath = try c.decodeIfPresent(String.self, forKey: .oldPath)
        self.content = try c.decodeIfPresent(String.self, forKey: .content)
        self.isDir = try c.decodeIfPresent(Bool.self, forKey: .isDir)
        self.queuedAt = (try? c.decode(Date.self, forKey: .queuedAt)) ?? Date()
    }
}

private final class PCSyncContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var commandContinuations: [String: CheckedContinuation<(Int, String), Never>] = [:]
    private var reviewContinuations: [String: CheckedContinuation<PCReviewReply, Error>] = [:]
    private var activeSession: URLSession?

    func setActiveSession(_ session: URLSession?) {
        lock.lock()
        activeSession = session
        lock.unlock()
    }

    func setCommand(_ id: String, _ continuation: CheckedContinuation<(Int, String), Never>) {
        lock.lock()
        let displaced = commandContinuations.updateValue(continuation, forKey: id)
        lock.unlock()
        if let displaced {
            let result: (Int, String) = (-1, "Superseded PC Sync command")
            displaced.resume(returning: result)
        }
    }

    func takeCommand(_ id: String) -> CheckedContinuation<(Int, String), Never>? {
        lock.lock()
        defer { lock.unlock() }
        return commandContinuations.removeValue(forKey: id)
    }

    func setReview(_ id: String, _ continuation: CheckedContinuation<PCReviewReply, Error>) {
        lock.lock()
        let displaced = reviewContinuations.updateValue(continuation, forKey: id)
        lock.unlock()
        displaced?.resume(throwing: EditorContinuityFailure.stale)
    }

    func takeReview(_ id: String) -> CheckedContinuation<PCReviewReply, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return reviewContinuations.removeValue(forKey: id)
    }

    func drainAll(commandMessage: String, reviewError: Error, invalidateSession: Bool = false) {
        lock.lock()
        let cmds = commandContinuations
        let reviews = reviewContinuations
        let session = invalidateSession ? activeSession : nil
        commandContinuations.removeAll()
        reviewContinuations.removeAll()
        if invalidateSession {
            activeSession = nil
        }
        lock.unlock()
        session?.invalidateAndCancel()
        for cont in cmds.values {
            let result: (Int, String) = (-1, commandMessage)
            cont.resume(returning: result)
        }
        for cont in reviews.values {
            cont.resume(throwing: reviewError)
        }
    }

    func drainReviews(throwing error: Error) {
        lock.lock()
        let reviews = reviewContinuations
        reviewContinuations.removeAll()
        lock.unlock()
        for cont in reviews.values {
            cont.resume(throwing: error)
        }
    }
}

private final class PCSyncPingTimerBox: @unchecked Sendable {
    private final class TimerRef: @unchecked Sendable {
        let timer: Timer
        init(_ timer: Timer) { self.timer = timer }
    }

    private let lock = NSLock()
    private var timerRef: TimerRef?

    func replace(with newTimer: Timer?) {
        lock.lock()
        let old = timerRef
        timerRef = newTimer.map(TimerRef.init)
        lock.unlock()
        Self.invalidate(old)
    }

    func invalidate() {
        replace(with: nil)
    }

    private static func invalidate(_ ref: TimerRef?) {
        guard let ref else { return }
        if Thread.isMainThread {
            ref.timer.invalidate()
        } else {
            DispatchQueue.main.async {
                ref.timer.invalidate()
            }
        }
    }
}

@MainActor
public final class PCSyncService: NSObject, ObservableObject {
    nonisolated public static let defaultRelayBaseURL = "https://build.kaydus.xyz"
    private static let autoSyncPausedByDismissKey = "3012.pcsync.autoSyncPausedByDismiss"

    @Published public var relayServerURL: String {
        didSet { UserDefaults.standard.set(relayServerURL, forKey: "3012.pcsync.relay") }
    }
    @Published public var permanentSyncKey: String {
        didSet { KeychainVault.saveString(permanentSyncKey, forKey: "pcsync.permanentKey") }
    }
    @Published public var quickPairPin: String = ""
    @Published public var autoConnectEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoConnectEnabled, forKey: "3012.pcsync.autoconnect")
            autoReconnect = autoConnectEnabled
        }
    }

    @Published public var lanWebSocketURL: String {
        didSet { UserDefaults.standard.set(lanWebSocketURL, forKey: "3012.pcsync.lanURL") }
    }
    @Published public var internetWebSocketURL: String {
        didSet { UserDefaults.standard.set(internetWebSocketURL, forKey: "3012.pcsync.wanURL") }
    }
    @Published public var authToken: String {
        didSet { KeychainVault.saveString(authToken, forKey: "3012.pcsync.token") }
    }
    @Published public var autoReconnect: Bool {
        didSet { UserDefaults.standard.set(autoReconnect, forKey: "3012.pcsync.autoReconnect") }
    }
    @Published public var autoSyncEdits: Bool {
        didSet {
            UserDefaults.standard.set(autoSyncEdits, forKey: "3012.pcsync.autoSync")
            if !isDismissingOutbox {
                UserDefaults.standard.set(false, forKey: Self.autoSyncPausedByDismissKey)
            }
        }
    }

    @Published public private(set) var transportMode: PCSyncTransportMode = .disconnected
    @Published public private(set) var isConnecting: Bool = false
    @Published public private(set) var remoteProjectName: String = ""
    @Published public private(set) var remoteRootDir: String = ""
    @Published public private(set) var statusMessage: String = "Chưa kết nối PC VS Code"
    @Published public private(set) var networkInterfaceSummary: String = "Checking..."
    @Published public private(set) var isOnWiFi: Bool = false
    @Published public private(set) var pendingOutboxCount: Int = 0
    @Published public private(set) var syncedFilesCount: Int = 0
    @Published public private(set) var activityLogs: [PCSyncLogEntry] = []
    @Published public private(set) var discoveredWANURL: String = ""
    @Published public private(set) var isRelayRoomActive: Bool = false
    @Published public private(set) var isPeerOnlineInRelay: Bool = false
    @Published public private(set) var isEndToEndEncrypted: Bool = false

    public var isConnected: Bool { transportMode != .disconnected }

    /// Returns `true` only when a real PC pairing credential or active sync session exists
    /// (never from the built-in default relay server URL alone).
    public var hasActivePairedPC: Bool {
        if isConnected || isRelayRoomActive {
            return true
        }
        let hasPerm = !permanentSyncKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasLAN = !lanWebSocketURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasWAN = !internetWebSocketURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasPerm || hasLAN || hasWAN
    }

    private var isDismissingOutbox = false

    private weak var workspaceManager: WorkspaceManager?
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.dev.app3012.pcsync.net")
    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private let pingTimerBox = PCSyncPingTimerBox()
    private var debounceTasks: [String: Task<Void, Never>] = [:]
    private var reconnectTask: Task<Void, Never>?
    private var outbox: [SyncOutboxItem] = [] { didSet { outgoingReviewItems = outbox } }
    private var outboxNeedsPreservation = false
    @Published private(set) var outgoingReviewItems: [SyncOutboxItem] = []
    @Published private(set) var outboxPreview: [PCReviewPath] = []
    @Published private(set) var reviewProtocolAvailable = false
    @Published private(set) var reviewBusy = false
    private var previewOutboxID: UUID?
    private var previewRoot: String?
    private var previewGeneration: UInt64?
    @Published public var showQueueBanner = UserDefaults.standard.object(forKey: "3012.sync.showQueueBanner") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showQueueBanner, forKey: "3012.sync.showQueueBanner") }
    }
    public var pauseWorkspaceSync: Bool {
        get { UserDefaults.standard.bool(forKey: "3012.sync.pause." + (boundWorkspaceStorageKey ?? "")) }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: "3012.sync.pause." + (boundWorkspaceStorageKey ?? ""))
            if newValue {
                for task in debounceTasks.values { task.cancel() }
                debounceTasks.removeAll()
            }
        }
    }

    private var boundWorkspaceStorageKey: String?
    private var remoteWorkspaceIdentity: String?
    private var reviewOrigin: String?
    private var remoteReviewPeerID: String?
    private let continuationBox = PCSyncContinuationBox()
    private var shouldStayConnected: Bool = false

    private var connectionGeneration: UInt64 = 0
    private var isFlushingOutbox: Bool = false
    private var isSessionRelay: Bool = false
    private var activeRelayAESKey: SymmetricKey? = nil
    private var activeRelayRoomSecret: String = ""
    private var activeSessionIsPinPairing: Bool = false
    private var activeHandshakeCompleted: Bool = false
    private let clientDeviceUUID: String = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))
    private var boundWorkspaceCanonicalPath: String? = nil

    public override init() {
        let savedRelay = UserDefaults.standard.string(forKey: "3012.pcsync.relay") ?? Self.defaultRelayBaseURL
        let savedPerm = KeychainVault.loadString(forKey: "pcsync.permanentKey") ?? ""
        let savedAuto = UserDefaults.standard.object(forKey: "3012.pcsync.autoconnect") as? Bool
            ?? UserDefaults.standard.object(forKey: "3012.pcsync.autoReconnect") as? Bool
            ?? true
        self.relayServerURL = savedRelay.isEmpty ? Self.defaultRelayBaseURL : savedRelay
        self.permanentSyncKey = savedPerm
        self.autoConnectEnabled = savedAuto
        self.lanWebSocketURL = UserDefaults.standard.string(forKey: "3012.pcsync.lanURL") ?? ""
        self.internetWebSocketURL = UserDefaults.standard.string(forKey: "3012.pcsync.wanURL") ?? ""
        let legacyTok = KeychainVault.loadString(forKey: "3012.pcsync.token") ?? ""
        self.authToken = legacyTok.isEmpty ? savedPerm : legacyTok
        self.autoReconnect = savedAuto
        self.autoSyncEdits = UserDefaults.standard.object(forKey: "3012.pcsync.autoSync") as? Bool ?? true
        super.init()
        loadOutboxFromDisk()
        if !hasActivePairedPC && !isConnected && !outbox.isEmpty {
            outbox.removeAll()
            pendingOutboxCount = 0
        }
        startNetworkMonitor()
    }

    deinit {
        pathMonitor.cancel()
        pingTimerBox.invalidate()
        continuationBox.drainAll(
            commandMessage: "Disconnected from PC Sync",
            reviewError: EditorContinuityFailure.invalid("PC Sync disconnected"),
            invalidateSession: true
        )
    }

    public func attachWorkspace(_ manager: WorkspaceManager) {
        self.workspaceManager = manager
        handleWorkspaceRootChanged(to: manager.rootURL)
    }

    public func handleWorkspaceRootChanged(to newRoot: URL) {
        let newCanon = WorkspaceManager.canonicalPath(newRoot)
        let previous = boundWorkspaceCanonicalPath
        guard previous != newCanon else { return }
        if boundWorkspaceStorageKey != nil && (isConnected || hasActivePairedPC || !outbox.isEmpty) {
            saveOutboxToDisk()
        }
        boundWorkspaceCanonicalPath = newCanon
        boundWorkspaceStorageKey = workspaceManager?.editorSessionStorageKey
        for (_, task) in debounceTasks { task.cancel() }
        debounceTasks.removeAll()
        outbox = []
        loadOutboxFromDisk()
        if isConnected || isConnecting {
            disconnectInternal(keepDesired: false)
            isConnecting = false
            statusMessage = L10n.tr("Đã đổi Workspace — tạm ngắt PC Sync cũ để tránh ghi đè chéo dự án.", "Workspace changed. Previous PC sync paused to protect your files.")
            appendLog("SYS", "Đổi Workspace: giữ Outbox riêng từng project và ngắt phiên PC Sync cũ.")
        }
    }

    // MARK: - E2EE Key Derivation & AES-256-GCM Helpers (Identical to extension.js & sync.mjs)
    public nonisolated static func deriveRoomID(secret: String) -> String {
        let normalized = "3012-room-v1:" + secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public nonisolated static func deriveAESKey(secret: String) -> SymmetricKey {
        let normalized = "3012-e2ee-v1:" + secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return SymmetricKey(data: Data(digest))
    }

    public nonisolated static func sealRelayPayload(_ dict: [String: Any], key: SymmetricKey) -> String? {
        guard let plainData = try? JSONSerialization.data(withJSONObject: dict),
              let sealed = try? AES.GCM.seal(plainData, using: key),
              let combined = sealed.combined else {
            return nil
        }
        return combined.base64EncodedString()
    }

    public nonisolated static func openRelayPayload(_ base64String: String, key: SymmetricKey) -> [String: Any]? {
        guard let combined = Data(base64Encoded: base64String),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let decrypted = try? AES.GCM.open(box, using: key),
              let obj = try? JSONSerialization.jsonObject(with: decrypted) as? [String: Any] else {
            return nil
        }
        return obj
    }

    @discardableResult
    public func generateNewPermanentKey() -> String {
        let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")
        var suffix = ""
        for _ in 0..<20 {
            let idx = Int.random(in: 0..<alphabet.count)
            suffix.append(alphabet[idx])
        }
        let generated = "3012-\(suffix)"
        permanentSyncKey = generated
        authToken = generated
        return generated
    }

    public func relayWebSocketEndpoint() -> String {
        var raw = relayServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { raw = Self.defaultRelayBaseURL }
        if raw.lowercased().hasPrefix("https://") {
            raw = "wss://" + raw.dropFirst("https://".count)
        } else if raw.lowercased().hasPrefix("http://") {
            raw = "ws://" + raw.dropFirst("http://".count)
        } else if !raw.lowercased().hasPrefix("ws://") && !raw.lowercased().hasPrefix("wss://") {
            raw = "wss://\(raw)"
        }
        while raw.hasSuffix("/") {
            raw.removeLast()
        }
        if !raw.lowercased().hasSuffix("/v1/sync") {
            raw += "/v1/sync"
        }
        return raw
    }

    // MARK: - Network Interface Monitor (Automatic Wi-Fi <-> 4G/5G Handoff)
    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] () -> Void in
                guard let self else { return }
                let hasWiFi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
                let hasCell = path.usesInterfaceType(.cellular)
                let wasWiFi = self.isOnWiFi
                self.isOnWiFi = hasWiFi

                if path.status != .satisfied {
                    self.networkInterfaceSummary = "Offline (Outbox giữ thay đổi)"
                    return
                }
                self.networkInterfaceSummary = hasWiFi ? "Wi-Fi LAN + Internet" : (hasCell ? "4G / 5G Cellular" : "Online")

                if self.shouldStayConnected {
                    if !self.isConnected && !self.isRelayRoomActive {
                        guard !self.isConnecting else { return }
                        await self.connectAuto()
                    } else if wasWiFi && !hasWiFi && self.transportMode == .wifiLAN {
                        guard !self.isConnecting else { return }
                        self.appendLog("SYS", "Mất Wi-Fi -> tự động chuyển sang 4G/5G Relay...")
                        await self.connectAuto()
                    } else if !wasWiFi && hasWiFi && self.transportMode == .internet4G && !self.lanWebSocketURL.isEmpty {
                        guard !self.isConnecting else { return }
                        self.appendLog("SYS", "Đã vào lại Wi-Fi -> thử chuyển nhanh sang LAN...")
                        _ = await self.probeAndUpgradeToLAN(
                            lanURL: self.lanWebSocketURL,
                            token: self.effectiveAuthToken(),
                            currentGen: self.connectionGeneration
                        )
                    }
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    private func effectiveAuthToken() -> String {
        let perm = permanentSyncKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !perm.isEmpty { return perm }
        return authToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 1-Tap Pairing Code Parser (`3012sync://pair?...` or `ws://` / `wss://`)
    nonisolated private static func isValidPairingRelayURL(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 1024 else { return false }
        let forbiddenMeta: Set<UnicodeScalar> = ["'", "\"", ";", "&", "|", "$", "`", "\\"]
        for scalar in raw.unicodeScalars {
            if scalar.value <= 0x20 || scalar.value == 0x7F
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
                || forbiddenMeta.contains(scalar) {
                return false
            }
        }
        guard let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss",
              comps.user == nil,
              comps.password == nil,
              let host = comps.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    nonisolated private static func isValidLANWebSocketURL(_ raw: String) -> Bool {
        guard isValidPairingRelayURL(raw),
              let comps = URLComponents(string: raw),
              comps.scheme?.lowercased() == "ws",
              comps.user == nil,
              comps.password == nil,
              let port = comps.port,
              (1024...65535).contains(port),
              let host = comps.host,
              !host.isEmpty else {
            return false
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.count <= 3 else { return false }
            if part.count > 1 && part.first == "0" { return false }
            guard part.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  let value = UInt8(part) else {
                return false
            }
            octets.append(value)
        }
        if octets[0] == 10 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        return false
    }

    private static func makeEphemeralWebSocketConfiguration(timeoutSeconds: TimeInterval = 60) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = timeoutSeconds
        config.waitsForConnectivity = false
        return config
    }

    nonisolated private static func isValidPairingToken(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 128 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || v == 0x2E // .
                || v == 0x5F // _
                || v == 0x3A // :
                || v == 0x2D // -
        }
    }

    nonisolated private static func isValidPairingPIN(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 16 else { return false }
        return raw.unicodeScalars.allSatisfy { $0.value >= 0x30 && $0.value <= 0x39 }
    }

    @discardableResult
    public func applyPairingString(_ rawInput: String) -> Bool {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if trimmed.lowercased().hasPrefix("3012sync://") {
            guard let comps = URLComponents(string: trimmed),
                  let items = comps.queryItems else {
                return false
            }
            var parsedRelay: String?
            var parsedKey: String?
            var parsedPin: String?
            var parsedLAN: String?
            var parsedWAN: String?
            var parsedToken: String?
            var updated = false

            for item in items {
                guard let val = item.value, !val.isEmpty else { continue }
                switch item.name.lowercased() {
                case "relay":
                    guard Self.isValidPairingRelayURL(val) else { return false }
                    parsedRelay = val
                    updated = true
                case "key":
                    guard Self.isValidPairingToken(val) else { return false }
                    parsedKey = val
                    updated = true
                case "pin":
                    guard Self.isValidPairingPIN(val) else { return false }
                    parsedPin = val
                    updated = true
                case "lan", "ws":
                    guard Self.isValidPairingRelayURL(val) else { return false }
                    parsedLAN = val
                    updated = true
                case "wan", "wss", "tunnel", "internet":
                    guard Self.isValidPairingRelayURL(val) else { return false }
                    parsedWAN = val
                    updated = true
                case "token", "secret":
                    guard Self.isValidPairingToken(val) else { return false }
                    parsedToken = val
                    updated = true
                default:
                    break
                }
            }
            guard updated else { return false }
            if let parsedRelay { relayServerURL = parsedRelay }
            if let parsedKey {
                permanentSyncKey = parsedKey
                authToken = parsedKey
            }
            if let parsedPin { quickPairPin = parsedPin }
            if let parsedLAN { lanWebSocketURL = parsedLAN }
            if let parsedWAN { internetWebSocketURL = parsedWAN }
            if let parsedToken {
                authToken = parsedToken
                if permanentSyncKey.isEmpty {
                    permanentSyncKey = parsedToken
                }
            }
            appendLog("SYS", "Đã nạp cấu hình ghép đôi PC Sync thành công.")
            statusMessage = L10n.tr("Đã lưu thông số ghép đôi. Bấm Kết nối.", "Pairing settings saved. Tap Connect.")
            return true
        }

        if trimmed.lowercased().hasPrefix("wss://") {
            guard Self.isValidPairingRelayURL(trimmed) else { return false }
            if trimmed.lowercased().contains("/v1/sync") {
                relayServerURL = trimmed
            } else {
                internetWebSocketURL = trimmed
            }
            appendLog("SYS", "Đã cập nhật Tunnel/Relay 4G URL: \(trimmed)")
            return true
        }
        if trimmed.lowercased().hasPrefix("ws://") {
            guard Self.isValidPairingRelayURL(trimmed) else { return false }
            lanWebSocketURL = trimmed
            appendLog("SYS", "Đã cập nhật Wi-Fi LAN URL: \(trimmed)")
            return true
        }
        if trimmed.count == 6, Self.isValidPairingPIN(trimmed) {
            quickPairPin = trimmed
            return true
        }
        if (trimmed.hasPrefix("3012-") || trimmed.hasPrefix("k3012_")) && trimmed.count >= 12 {
            guard Self.isValidPairingToken(trimmed) else { return false }
            permanentSyncKey = trimmed
            authToken = trimmed
            return true
        }
        return false
    }

    // MARK: - Auto-Connect on Launch / Foreground
    public func autoConnectIfConfigured() {
        guard autoConnectEnabled else { return }
        let perm = permanentSyncKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDirect = !lanWebSocketURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !internetWebSocketURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !perm.isEmpty || hasDirect else { return }
        guard !isConnected && !isConnecting && !isRelayRoomActive else { return }
        Task { @MainActor [weak self] () -> Void in
            await self?.connectAuto()
        }
    }

    public func connectWithQuickPIN(_ rawPin: String) async {
        let pin = rawPin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pin.isEmpty else {
            statusMessage = L10n.tr("Nhập mã PIN 6 số hiển thị trên VS Code.", "Enter the six-digit PIN shown in VS Code.")
            return
        }
        quickPairPin = pin
        shouldStayConnected = true
        reconnectTask?.cancel()
        disconnectInternal(keepDesired: true)
        isConnecting = true
        defer { isConnecting = false }
        let _ = await connectViaRelay(secret: pin, isPinPairing: true, timeoutSeconds: 8.0)
    }

    // MARK: - Connect (Wi-Fi LAN <5ms -> Permanent Key E2EE Relay -> Legacy Tunnel)
    public func connectAuto() async {
        shouldStayConnected = true
        reconnectTask?.cancel()
        disconnectInternal(keepDesired: true)

        let cleanLAN = lanWebSocketURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanWAN = internetWebSocketURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPerm = permanentSyncKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPin = quickPairPin.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanPerm.isEmpty || !cleanPin.isEmpty || !cleanLAN.isEmpty || !cleanWAN.isEmpty else {
            statusMessage = L10n.tr("Nhập mã PIN 6 số hoặc Khóa Vĩnh Viễn để nối PC.", "Enter a six-digit PIN or permanent key to connect.")
            return
        }

        isConnecting = true
        defer { isConnecting = false }

        if isOnWiFi && !cleanLAN.isEmpty && !effectiveAuthToken().isEmpty {
            statusMessage = L10n.tr("Đang thử nối nhanh Wi-Fi LAN...", "Connecting over Wi-Fi…")
            if await openDirectWebSocket(urlString: cleanLAN, mode: .wifiLAN, token: effectiveAuthToken(), timeoutSeconds: 2.2) {
                return
            }
            appendLog("SYS", "Wi-Fi LAN không phản hồi -> chuyển qua Relay build.kaydus.xyz...")
        }

        if !cleanPerm.isEmpty {
            if await connectViaRelay(secret: cleanPerm, isPinPairing: false, timeoutSeconds: 8.0) {
                return
            }
        }

        if !cleanPin.isEmpty {
            if await connectViaRelay(secret: cleanPin, isPinPairing: true, timeoutSeconds: 8.0) {
                return
            }
        }

        if !cleanWAN.isEmpty {
            statusMessage = L10n.tr("Đang kết nối qua 4G/5G Tunnel...", "Connecting over the mobile network…")
            if await openDirectWebSocket(urlString: cleanWAN, mode: .internet4G, token: effectiveAuthToken(), timeoutSeconds: 8.0) {
                return
            }
        }

        if !isOnWiFi && !cleanLAN.isEmpty && !effectiveAuthToken().isEmpty {
            statusMessage = L10n.tr("Đang thử lại URL LAN...", "Retrying LAN address…")
            if await openDirectWebSocket(urlString: cleanLAN, mode: .wifiLAN, token: effectiveAuthToken(), timeoutSeconds: 3.5) {
                return
            }
        }

        transportMode = .disconnected
        reviewProtocolAvailable = false
        reviewOrigin = nil
        workspaceManager?.incomingSyncOrigin = nil
        outboxPreview = []
        previewOutboxID = nil
        continuationBox.drainReviews(throwing: EditorContinuityFailure.invalid("PC Sync disconnected"))
        statusMessage = L10n.tr("Không thể kết nối PC Sync. Thay đổi vẫn được lưu trong Outbox (\(outbox.count)).", "PC connection failed. Your changes are still saved in the outbox ({0}).", values: ["\(outbox.count)"])
        scheduleReconnectIfNeeded()
    }

    public func disconnect() {
        shouldStayConnected = false
        reconnectTask?.cancel()
        disconnectInternal(keepDesired: false)
        statusMessage = L10n.tr("Đã ngắt kết nối PC Sync", "PC disconnected")
        appendLog("SYS", "Người dùng đã ngắt kết nối.")
    }

    private func disconnectInternal(keepDesired: Bool) {
        connectionGeneration &+= 1
        pingTimerBox.invalidate()
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        continuationBox.setActiveSession(nil)
        isSessionRelay = false
        activeRelayAESKey = nil
        activeRelayRoomSecret = ""
        activeSessionIsPinPairing = false
        activeHandshakeCompleted = false
        isRelayRoomActive = false
        isPeerOnlineInRelay = false
        isEndToEndEncrypted = false
        isFlushingOutbox = false
        reviewProtocolAvailable = false
        reviewOrigin = nil
        workspaceManager?.incomingSyncOrigin = nil
        outboxPreview = []
        previewOutboxID = nil

        if !keepDesired {
            shouldStayConnected = false
        }
        transportMode = .disconnected

        continuationBox.drainAll(
            commandMessage: "Disconnected from PC Sync",
            reviewError: EditorContinuityFailure.invalid("PC Sync disconnected")
        )
    }

    // MARK: - Zero-Knowledge Relay Connection (wss://build.kaydus.xyz/v1/sync)
    private func connectViaRelay(secret: String, isPinPairing: Bool, timeoutSeconds: TimeInterval) async -> Bool {
        let cleanSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSecret.isEmpty else { return false }

        let endpoint = relayWebSocketEndpoint()
        guard let url = URL(string: endpoint) else {
            statusMessage = L10n.tr("Relay URL không hợp lệ: \(endpoint)", "Invalid relay URL: {0}", values: ["\(endpoint)"])
            return false
        }

        connectionGeneration &+= 1
        let gen = connectionGeneration

        self.webSocketTask?.cancel(with: .normalClosure, reason: nil)
        self.urlSession?.invalidateAndCancel()
        let config = Self.makeEphemeralWebSocketConfiguration(timeoutSeconds: 60)
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 16 * 1024 * 1024
        var retainedSession = false
        defer {
            if !retainedSession {
                task.cancel()
                session.finishTasksAndInvalidate()
                if self.webSocketTask === task {
                    self.webSocketTask = nil
                }
                if self.urlSession === session {
                    self.urlSession = nil
                    self.continuationBox.setActiveSession(nil)
                }
            }
        }

        self.urlSession = session
        self.continuationBox.setActiveSession(session)
        self.webSocketTask = task
        self.isSessionRelay = true
        self.activeRelayRoomSecret = cleanSecret
        self.activeRelayAESKey = Self.deriveAESKey(secret: cleanSecret)
        self.activeSessionIsPinPairing = isPinPairing
        self.activeHandshakeCompleted = false
        self.isRelayRoomActive = false
        self.isPeerOnlineInRelay = false
        self.isEndToEndEncrypted = true

        statusMessage = isPinPairing ? "Đang ghép PIN \(cleanSecret) qua Relay..." : "Đang nối Relay E2EE..."
        task.resume()

        let roomID = Self.deriveRoomID(secret: cleanSecret)
        let joinPayload: [String: Any] = [
            "type": "relay_join",
            "room": roomID,
            "role": "mobile",
            "clientId": clientDeviceUUID
        ]
        guard await sendRawJSON(joinPayload, on: task) else {
            if self.connectionGeneration == gen {
                disconnectInternal(keepDesired: self.shouldStayConnected)
            }
            return false
        }

        do {
            let firstMsg = try await receiveMessageWithTimeout(task: task, timeoutSeconds: timeoutSeconds)
            guard self.connectionGeneration == gen, self.webSocketTask === task else { return false }
            self.handleIncomingWebSocketMessage(firstMsg, generation: gen)
            guard self.connectionGeneration == gen, self.webSocketTask === task, self.isRelayRoomActive else {
                if self.connectionGeneration == gen {
                    self.isSessionRelay = false
                    self.activeRelayAESKey = nil
                    self.isRelayRoomActive = false
                    self.isEndToEndEncrypted = false
                }
                return false
            }
            retainedSession = true
            startReceiveLoop(for: task, generation: gen)
            startPingLoop(generation: gen)
            return true
        } catch {
            appendLog("ERR", "Relay lỗi kết nối: \(error.localizedDescription)")
            if self.connectionGeneration == gen {
                self.isSessionRelay = false
                self.activeRelayAESKey = nil
                self.isRelayRoomActive = false
                self.isEndToEndEncrypted = false
            }
            return false
        }
    }

    // MARK: - Direct WebSocket Connection (LAN <5ms or Cloudflare Tunnel)
    private func openDirectWebSocket(
        urlString: String,
        mode: PCSyncTransportMode,
        token: String,
        timeoutSeconds: TimeInterval
    ) async -> Bool {
        var normalized = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.lowercased().hasPrefix("https://") {
            normalized = "wss://" + normalized.dropFirst("https://".count)
        } else if normalized.lowercased().hasPrefix("http://") {
            normalized = "ws://" + normalized.dropFirst("http://".count)
        }
        guard let url = URL(string: normalized) else { return false }

        connectionGeneration &+= 1
        let gen = connectionGeneration

        self.webSocketTask?.cancel(with: .normalClosure, reason: nil)
        self.urlSession?.invalidateAndCancel()
        let config = Self.makeEphemeralWebSocketConfiguration(timeoutSeconds: 60)
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 16 * 1024 * 1024
        var retainedSession = false
        defer {
            if !retainedSession {
                task.cancel()
                session.finishTasksAndInvalidate()
                if self.webSocketTask === task {
                    self.webSocketTask = nil
                }
                if self.urlSession === session {
                    self.urlSession = nil
                    self.continuationBox.setActiveSession(nil)
                }
            }
        }

        self.urlSession = session
        self.continuationBox.setActiveSession(session)
        self.webSocketTask = task
        self.isSessionRelay = false
        self.activeRelayAESKey = nil
        self.activeRelayRoomSecret = ""
        self.activeSessionIsPinPairing = false
        self.activeHandshakeCompleted = false
        self.isRelayRoomActive = false
        self.isPeerOnlineInRelay = false
        self.isEndToEndEncrypted = false

        task.resume()

        let hello: [String: Any] = [
            "type": "hello",
            "token": token,
            "client": "3012-iOS",
            "version": "5.1.0"
        ]
        guard await sendRawJSON(hello, on: task) else {
            return false
        }

        do {
            let firstMsg = try await receiveMessageWithTimeout(task: task, timeoutSeconds: timeoutSeconds)
            guard self.connectionGeneration == gen, self.webSocketTask === task else { return false }
            self.handleIncomingWebSocketMessage(firstMsg, generation: gen, directMode: mode)
            guard self.connectionGeneration == gen, self.webSocketTask === task, self.activeHandshakeCompleted else {
                return false
            }
            retainedSession = true
            startReceiveLoop(for: task, generation: gen)
            startPingLoop(generation: gen)
            return true
        } catch {
            appendLog("ERR", "Kết nối \(mode.badgeLabel) thất bại: \(error.localizedDescription)")
            return false
        }
    }

    private func receiveMessageWithTimeout(
        task: URLSessionWebSocketTask,
        timeoutSeconds: TimeInterval
    ) async throws -> URLSessionWebSocketTask.Message {
        let safeSec = timeoutSeconds.isFinite ? max(0.5, min(timeoutSeconds, 300.0)) : 8.0
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
                group.addTask {
                    try await task.receive()
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(safeSec * 1_000_000_000))
                    task.cancel(with: .goingAway, reason: nil)
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else {
                    throw URLError(.cannotConnectToHost)
                }
                return result
            }
        } onCancel: {
            task.cancel(with: .goingAway, reason: nil)
        }
    }

    @discardableResult
    private func probeAndUpgradeToLAN(lanURL: String, token: String, currentGen: UInt64) async -> Bool {
        let cleanLAN = lanURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOnWiFi, !cleanLAN.isEmpty, !token.isEmpty,
              Self.isValidLANWebSocketURL(cleanLAN),
              transportMode != .wifiLAN,
              connectionGeneration == currentGen,
              let url = URL(string: cleanLAN) else {
            return false
        }

        // Timeout probe quickly via receiveMessageWithTimeout, but keep promoted LAN session healthy when idle
        let cfg = Self.makeEphemeralWebSocketConfiguration(timeoutSeconds: 60)
        let lanSession = URLSession(configuration: cfg)
        let lanTask = lanSession.webSocketTask(with: url)
        lanTask.maximumMessageSize = 16 * 1024 * 1024
        var promotedToActive = false
        defer {
            if !promotedToActive {
                lanTask.cancel(with: .goingAway, reason: nil)
                lanSession.invalidateAndCancel()
            }
        }
        lanTask.resume()

        let hello: [String: Any] = [
            "type": "hello",
            "token": token,
            "client": "3012-iOS-LAN",
            "version": "5.1.0"
        ]
        guard await self.sendRawJSON(hello, on: lanTask) else {
            return false
        }

        do {
            let msg = try await self.receiveMessageWithTimeout(task: lanTask, timeoutSeconds: 1.5)
            guard self.connectionGeneration == currentGen, self.shouldStayConnected else {
                return false
            }
            let rawData: Data
            switch msg {
            case .string(let s): rawData = Data(s.utf8)
            case .data(let d): rawData = d
            @unknown default:
                return false
            }
            guard let obj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
                  (obj["type"] as? String) == "welcome" else {
                return false
            }

            // Switch cleanly to ultra-fast <5ms direct Wi-Fi LAN socket
            self.pingTimerBox.invalidate()
            self.webSocketTask?.cancel(with: .normalClosure, reason: nil)
            self.urlSession?.invalidateAndCancel()
            self.activeRelayRoomSecret = ""
            self.isPeerOnlineInRelay = false
            self.continuationBox.drainAll(
                commandMessage: "Upgraded to Wi-Fi LAN; retry command",
                reviewError: EditorContinuityFailure.stale
            )

            self.connectionGeneration &+= 1
            let lanGen = self.connectionGeneration
            self.urlSession = lanSession
            self.continuationBox.setActiveSession(lanSession)
            self.webSocketTask = lanTask
            promotedToActive = true
            self.isSessionRelay = false
            self.activeRelayAESKey = nil
            self.isRelayRoomActive = false
            self.isEndToEndEncrypted = false
            self.activeHandshakeCompleted = true
            self.transportMode = .wifiLAN
            self.lanWebSocketURL = cleanLAN
            self.statusMessage = L10n.tr("Đang đồng bộ '\(self.remoteProjectName.isEmpty ? "PC" : self.remoteProjectName)' (Wi-Fi LAN <5ms)", "Syncing {0} over Wi-Fi (under 5 ms)", values: ["\(self.remoteProjectName.isEmpty ? "PC" : self.remoteProjectName)"])
            self.appendLog("SYS", "Đã tự nâng cấp lên kết nối Wi-Fi LAN <5ms.")
            self.startReceiveLoop(for: lanTask, generation: lanGen)
            self.startPingLoop(generation: lanGen)
            self.reviewProtocolAvailable = false
            _ = await self.sendProtocolJSON(["type": "hello"], on: lanTask)
            return true
        } catch {
            // Handled by defer when not promoted.
            return false
        }
    }

    private func startReceiveLoop(for task: URLSessionWebSocketTask, generation: UInt64) {
        Task { [weak self] () -> Void in
            while let self, self.webSocketTask === task, self.connectionGeneration == generation {
                do {
                    let message = try await task.receive()
                    guard self.webSocketTask === task, self.connectionGeneration == generation else { break }
                    self.handleIncomingWebSocketMessage(message, generation: generation)
                } catch {
                    if self.webSocketTask === task && self.connectionGeneration == generation {
                        self.transportMode = .disconnected
                        self.isRelayRoomActive = false
                        self.isPeerOnlineInRelay = false
                        self.statusMessage = L10n.tr("Mất kết nối (\(error.localizedDescription))", "Connection lost ({0})", values: ["\(error.localizedDescription)"])
                        self.appendLog("ERR", "Mất kết nối WebSocket: \(error.localizedDescription)")
                        self.disconnectInternal(keepDesired: self.shouldStayConnected)
                        self.scheduleReconnectIfNeeded()
                    }
                    break
                }
            }
        }
    }

    private func startPingLoop(generation: UInt64) {
        let timer = Timer.scheduledTimer(withTimeInterval: 18.0, repeats: true) { [weak self] timer in
            guard self != nil else {
                timer.invalidate()
                return
            }
            Task { @MainActor [weak self] () -> Void in
                guard let self,
                      self.connectionGeneration == generation,
                      let task = self.webSocketTask else { return }
                let ts = Int(Date().timeIntervalSince1970 * 1000)
                if self.isSessionRelay {
                    _ = await self.sendRawJSON(["type": "relay_ping", "ts": ts], on: task)
                    if self.isConnected {
                        _ = await self.sendProtocolJSON(["type": "ping", "ts": ts], on: task)
                    }
                } else if self.isConnected {
                    _ = await self.sendRawJSON(["type": "ping", "ts": ts], on: task)
                }
            }
        }
        pingTimerBox.replace(with: timer)
    }

    private func scheduleReconnectIfNeeded() {
        guard shouldStayConnected, autoReconnect else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] () -> Void in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled, let self, self.shouldStayConnected,
                  !self.isConnected, !self.isRelayRoomActive else { return }
            await self.connectAuto()
        }
    }

    // MARK: - Message Handling (PC -> Mobile)
    private func handleIncomingWebSocketMessage(
        _ message: URLSessionWebSocketTask.Message,
        generation: UInt64,
        directMode: PCSyncTransportMode? = nil
    ) {
        guard generation == connectionGeneration else { return }
        let data: Data
        switch message {
        case .string(let str): data = Data(str.utf8)
        case .data(let d): data = d
        @unknown default: return
        }
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let envType = envelope["type"] as? String else { return }

        // Handle Zero-Knowledge Relay Control Envelopes
        if isSessionRelay {
            switch envType {
            case "relay_joined":
                isRelayRoomActive = true
                let peers = (envelope["peers"] as? [[String: Any]]) ?? []
                let hasPC = peers.contains { ($0["role"] as? String) == "pc" }
                if hasPC {
                    isPeerOnlineInRelay = true
                    statusMessage = L10n.tr("Đang bắt tay E2EE với PC...", "Establishing encrypted connection to PC…")
                    sendRelayHello(generation: generation)
                } else {
                    isPeerOnlineInRelay = false
                    transportMode = .disconnected
                    statusMessage = L10n.tr("Đang chờ PC mở VS Code...", "Waiting for VS Code on your PC…")
                    appendLog("SYS", "Đã vào phòng Relay \(relayServerURL). Chờ PC kết nối...")
                }
                return

            case "relay_peer_joined":
                let role = (envelope["role"] as? String) ?? "pc"
                if role == "pc" {
                    isPeerOnlineInRelay = true
                    statusMessage = L10n.tr("PC vừa online -> Đang bắt tay E2EE...", "PC online. Establishing encrypted connection…")
                    appendLog("SYS", "PC vừa tham gia Relay room -> gửi hello...")
                    sendRelayHello(generation: generation)
                }
                return

            case "relay_peer_left":
                let role = (envelope["role"] as? String) ?? "pc"
                if role == "pc" {
                    let cleanPerm = permanentSyncKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanPerm.isEmpty && activeRelayRoomSecret != cleanPerm {
                        let keepDesired = shouldStayConnected
                        appendLog("SYS", "Phòng PIN tạm đã đóng -> tự động nối lại phòng Relay vĩnh viễn...")
                        disconnectInternal(keepDesired: keepDesired)
                        if keepDesired {
                            Task { @MainActor [weak self] () -> Void in
                                await self?.connectAuto()
                            }
                        }
                        return
                    }
                    isPeerOnlineInRelay = false
                    activeHandshakeCompleted = false
                    transportMode = .disconnected
                    statusMessage = L10n.tr("PC đã tạm ngắt -> Đang chờ PC mở VS Code lại...", "Disconnected. Waiting for VS Code to reopen…")
                    appendLog("SYS", "PC rời khỏi phòng đồng bộ (Outbox vẫn giữ chỉnh sửa).")
                }
                return

            case "relay_error":
                let errMsg = (envelope["message"] as? String) ?? "Relay error"
                statusMessage = L10n.tr("Relay báo lỗi: \(errMsg)", "Relay error: {0}", values: ["\(errMsg)"])
                appendLog("ERR", errMsg)
                disconnectInternal(keepDesired: false)
                return

            case "relay_pong":
                return

            case "relay_packet":
                guard let encryptedB64 = envelope["p"] as? String,
                      let aesKey = activeRelayAESKey,
                      let decrypted = Self.openRelayPayload(encryptedB64, key: aesKey) else {
                    appendLog("ERR", "Giải mã E2EE thất bại (Sai Khóa Đồng Bộ?)")
                    return
                }
                dispatchAppProtocolMessage(decrypted, generation: generation, modeForWelcome: .internet4G)
                return

            default:
                return
            }
        }

        guard !isSessionRelay else { return }
        dispatchAppProtocolMessage(envelope, generation: generation, modeForWelcome: directMode ?? .wifiLAN)
    }

    private func sendRelayHello(generation: UInt64) {
        guard let task = webSocketTask, connectionGeneration == generation else { return }
        let hello: [String: Any] = [
            "type": "hello",
            "client": "3012-iOS",
            "version": "5.1.0",
            "pinPairing": activeSessionIsPinPairing
        ]
        Task { @MainActor [weak self] () -> Void in
            guard let self, self.connectionGeneration == generation else { return }
            _ = await self.sendProtocolJSON(hello, on: task)
        }
    }

    private func dispatchAppProtocolMessage(
        _ obj: [String: Any],
        generation: UInt64,
        modeForWelcome: PCSyncTransportMode
    ) {
        guard generation == connectionGeneration,
              workspaceManager?.editorSessionStorageKey == boundWorkspaceStorageKey,
              let type = obj["type"] as? String else { return }

        switch type {
        case "welcome":
            remoteProjectName = (obj["projectName"] as? String) ?? ""
            remoteRootDir = (obj["rootDir"] as? String) ?? ""
            if let wan = (obj["wanUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               Self.isValidPairingRelayURL(wan) {
                discoveredWANURL = wan
                if internetWebSocketURL.isEmpty {
                    internetWebSocketURL = wan
                }
            }
            let rawLanURL = (obj["lanUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let validatedLanURL = Self.isValidLANWebSocketURL(rawLanURL) ? rawLanURL : ""
            let lanToken = (obj["lanToken"] as? String) ?? ""
            if !validatedLanURL.isEmpty {
                lanWebSocketURL = validatedLanURL
            }
            var upgradedFromPinRelay = false
            var migratedPermanentKey = ""
            if activeSessionIsPinPairing,
               let issuedPerm = (obj["issuedPermanentKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               Self.isValidPairingToken(issuedPerm) {
                let shouldMigratePinRelay = isSessionRelay && activeRelayRoomSecret != issuedPerm
                activeSessionIsPinPairing = false
                permanentSyncKey = issuedPerm
                authToken = issuedPerm
                autoConnectEnabled = true
                quickPairPin = ""
                if shouldMigratePinRelay {
                    upgradedFromPinRelay = true
                    migratedPermanentKey = issuedPerm
                }
                appendLog("SYS", "Đã nhận & lưu Khóa Vĩnh Viễn E2EE tự động nối về sau!")
            }

            transportMode = modeForWelcome
            if UserDefaults.standard.bool(forKey: Self.autoSyncPausedByDismissKey) {
                autoSyncEdits = true
            }
            reviewProtocolAvailable = (obj["reviewProtocol"] as? Int) == 1
            remoteWorkspaceIdentity = obj["rootDir"] as? String
            remoteReviewPeerID = obj["reviewPeerID"] as? String
            if let remoteWorkspaceIdentity, let remoteReviewPeerID {
                let secret = permanentSyncKey.isEmpty ? effectiveAuthToken() : permanentSyncKey
                let digest = SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
                reviewOrigin = remoteReviewPeerID + "|" + remoteWorkspaceIdentity + "#" + digest
                workspaceManager?.incomingSyncOrigin = reviewOrigin
            }
            activeHandshakeCompleted = true
            let modeDesc = isSessionRelay ? "4G/5G E2EE Relay" : modeForWelcome.badgeLabel
            statusMessage = remoteProjectName.isEmpty
                ? "Đã nối PC qua \(modeDesc)"
                : "Đang đồng bộ '\(remoteProjectName)' (\(modeDesc))"
            appendLog("SYS", "Kết nối thành công (\(modeDesc))")

            if upgradedFromPinRelay {
                let permanentSecret = migratedPermanentKey
                let probeTok = lanToken.isEmpty ? self.effectiveAuthToken() : lanToken
                Task { @MainActor [weak self] () -> Void in
                    guard let self, self.connectionGeneration == generation, self.shouldStayConnected else { return }
                    if self.isOnWiFi && !validatedLanURL.isEmpty {
                        let upgradedToLAN = await self.probeAndUpgradeToLAN(
                            lanURL: validatedLanURL,
                            token: probeTok,
                            currentGen: generation
                        )
                        if upgradedToLAN {
                            return
                        }
                    }
                    guard self.connectionGeneration == generation, self.shouldStayConnected else { return }
                    self.appendLog("SYS", "Chuyển từ phòng PIN tạm sang phòng Relay vĩnh viễn...")
                    let migrated = await self.connectViaRelay(
                        secret: permanentSecret,
                        isPinPairing: false,
                        timeoutSeconds: 8.0
                    )
                    if !migrated && self.shouldStayConnected && self.webSocketTask == nil {
                        self.disconnectInternal(keepDesired: true)
                        self.scheduleReconnectIfNeeded()
                    }
                }
            } else {
                // Receive a preview first. Never flush offline changes without an explicit review.
                Task { @MainActor [weak self] () -> Void in
                    guard let self, self.connectionGeneration == generation else { return }
                    guard self.connectionGeneration == generation,
                          self.isConnected,
                          let task = self.webSocketTask else { return }
                    _ = await self.sendProtocolJSON(["type": "request_snapshot"], on: task)
                    self.appendLog("OUT", "Yêu cầu snapshot để xem trước; Outbox chưa gửi.")

                    if self.isSessionRelay && self.isOnWiFi && !validatedLanURL.isEmpty {
                        let probeTok = lanToken.isEmpty ? self.effectiveAuthToken() : lanToken
                        _ = await self.probeAndUpgradeToLAN(lanURL: validatedLanURL, token: probeTok, currentGen: generation)
                    }
                }
            }

        case "error":
            let errText = (obj["message"] as? String) ?? "Authentication or protocol error"
            statusMessage = L10n.tr("PC báo lỗi: \(errText)", "PC error: {0}", values: ["\(errText)"])
            appendLog("ERR", errText)
            if errText.lowercased().contains("token")
                || errText.lowercased().contains("unauthorized")
                || errText.lowercased().contains("sai khoa") {
                shouldStayConnected = false
                disconnectInternal(keepDesired: false)
            }

        case "pong":
            break

        case "snapshot":
            if let files = obj["files"] as? [String: String] {
                workspaceManager?.applyRemoteFullSnapshot(files)
                appendLog("IN", "Snapshot \(files.count) file: thay đổi chờ duyệt, chưa ghi đè.")
            }

        case "upsert":
            if let path = obj["path"] as? String, let content = obj["content"] as? String {
                workspaceManager?.applyRemoteUpsert(relativePath: path, content: content, recordConflictTimeline: true)
                appendLog("IN", "Chờ duyệt PC cập nhật: \(path)")
            }

        case "delete":
            if let path = obj["path"] as? String {
                workspaceManager?.applyRemoteDelete(relativePath: path)
                appendLog("IN", "Chờ duyệt PC xóa: \(path)")
            }

        case "rename":
            if let oldPath = obj["oldPath"] as? String,
               let newPath = (obj["path"] as? String) ?? (obj["newPath"] as? String) {
                workspaceManager?.applyRemoteRename(oldRelativePath: oldPath, newRelativePath: newPath)
                appendLog("IN", "Chờ duyệt PC đổi tên: \(oldPath) -> \(newPath)")
            }

        case "mkdir":
            if let path = obj["path"] as? String {
                workspaceManager?.applyRemoteCreateDirectory(relativePath: path)
                appendLog("IN", "PC tạo thư mục: \(path)")
            }

        case "cmd_result":
            if let id = obj["id"] as? String,
               let cont = continuationBox.takeCommand(id) {
                let code = obj["exitCode"] as? Int ?? 0
                let out = (obj["stdout"] as? String ?? "") + (obj["stderr"] as? String ?? "")
                let result: (Int, String) = (code, out)
                cont.resume(returning: result)
            }
        case "review_state", "review_result":
            if let id = obj["id"] as? String, let continuation = continuationBox.takeReview(id) {
                do {
                    let data = try JSONSerialization.data(withJSONObject: obj)
                    let reply = try JSONDecoder().decode(PCReviewReply.self, from: data)
                    if let error = reply.error { throw EditorContinuityFailure.invalid(error) }
                    continuation.resume(returning: reply)
                } catch { continuation.resume(throwing: error) }
            }

        default:
            break
        }
    }

    // MARK: - Outbound Sync (Mobile -> PC with 250ms debounce & offline Outbox)
    public func handleWorkspaceMutation(_ event: WorkspaceMutationEvent) {
        guard autoSyncEdits, !pauseWorkspaceSync, (isConnected || hasActivePairedPC) else { return }
        switch event {
        case .upsertFile(let rel, let content):
            let key = "upsert::\(rel)"
            debounceTasks[key]?.cancel()
            debounceTasks[key] = Task { [weak self] () -> Void in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self, self.autoSyncEdits, !self.pauseWorkspaceSync, (self.isConnected || self.hasActivePairedPC) else { return }
                let item = SyncOutboxItem(
                    kind: "upsert",
                    path: rel,
                    oldPath: nil,
                    content: content,
                    isDir: nil
                )
                await self.enqueueOrSend(item)
            }

        case .deleteItem(let rel, let isDir):
            debounceTasks["upsert::\(rel)"]?.cancel()
            debounceTasks.removeValue(forKey: "upsert::\(rel)")
            if isDir {
                let keyPrefix = "upsert::\(rel)/"
                for k in debounceTasks.keys where k.hasPrefix(keyPrefix) {
                    debounceTasks[k]?.cancel()
                    debounceTasks.removeValue(forKey: k)
                }
            }
            let item = SyncOutboxItem(
                kind: "delete",
                path: rel,
                oldPath: nil,
                content: nil,
                isDir: isDir
            )
            Task { @MainActor [weak self] () -> Void in
                await self?.enqueueOrSend(item)
            }

        case .renameItem(let oldRel, let newRel, let isDir):
            debounceTasks["upsert::\(oldRel)"]?.cancel()
            debounceTasks.removeValue(forKey: "upsert::\(oldRel)")
            if isDir {
                let keyPrefix = "upsert::\(oldRel)/"
                for k in debounceTasks.keys where k.hasPrefix(keyPrefix) {
                    debounceTasks[k]?.cancel()
                    debounceTasks.removeValue(forKey: k)
                }
            }
            let item = SyncOutboxItem(
                kind: "rename",
                path: newRel,
                oldPath: oldRel,
                content: nil,
                isDir: isDir
            )
            Task { @MainActor [weak self] () -> Void in
                await self?.enqueueOrSend(item)
            }

        case .createDirectory(let rel):
            let item = SyncOutboxItem(
                kind: "mkdir",
                path: rel,
                oldPath: nil,
                content: nil,
                isDir: true
            )
            Task { @MainActor [weak self] () -> Void in
                await self?.enqueueOrSend(item)
            }
        }
    }

    public func pullSnapshotFromPC() async {
        guard let task = webSocketTask, isConnected else { return }
        _ = await sendProtocolJSON(["type": "request_snapshot"], on: task)
        appendLog("OUT", "Yêu cầu tải toàn bộ file từ PC")
    }

    public func pushFullWorkspaceToPC() async {
        guard isConnected, let workspaceManager, await workspaceManager.saveAllTabsAsync() else { return }
        let epoch = workspaceManager.projectEpoch
        let connection = connectionGeneration
        let files = await workspaceManager.collectAllSyncableTextFiles()
        guard !Task.isCancelled, connection == connectionGeneration, isConnected,
              self.workspaceManager === workspaceManager, epoch == workspaceManager.projectEpoch else { return }
        for path in files.keys.sorted() {
            guard !Task.isCancelled, connection == connectionGeneration, isConnected,
                  self.workspaceManager === workspaceManager, epoch == workspaceManager.projectEpoch else { return }
            await enqueueOrSend(SyncOutboxItem(kind: "upsert", path: path, oldPath: nil, content: files[path], isDir: false))
        }
        statusMessage = L10n.tr("Đã xếp hàng; mở Xem trước Outbox để duyệt trước khi ghi lên PC.", "Queued. Review the outbox before sending changes to the PC.")
    }

    public func executeCommandOnPC(_ command: String, timeoutSeconds: TimeInterval = 35) async -> (exitCode: Int, output: String) {
        guard let task = webSocketTask, isConnected else {
            return (-1, "PC Sync chưa kết nối.")
        }
        let safeSec = timeoutSeconds.isFinite ? max(1.0, min(timeoutSeconds, 300.0)) : 35.0
        let reqID = UUID().uuidString
        let box = continuationBox
        let raw: (Int, String) = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Register continuation BEFORE sending to avoid early cmd_result race [PCSYNC-1]
                box.setCommand(reqID, continuation)
                if Task.isCancelled {
                    if let pending = box.takeCommand(reqID) {
                        let res: (Int, String) = (-1, "Đã hủy lệnh PC Sync.")
                        pending.resume(returning: res)
                    }
                    return
                }
                Task { @MainActor [weak self] () -> Void in
                    guard let self else {
                        if let pending = box.takeCommand(reqID) {
                            let res: (Int, String) = (-1, "Disconnected from PC Sync")
                            pending.resume(returning: res)
                        }
                        return
                    }
                    let sent = await self.sendProtocolJSON(["type": "exec_cmd", "id": reqID, "command": command], on: task)
                    if !sent {
                        if let pending = self.continuationBox.takeCommand(reqID) {
                            let res: (Int, String) = (-1, "Không gửi được lệnh tới PC.")
                            pending.resume(returning: res)
                        }
                        return
                    }
                    try? await Task.sleep(nanoseconds: UInt64(safeSec * 1_000_000_000))
                    if let pending = self.continuationBox.takeCommand(reqID) {
                        let res: (Int, String) = (-1, "Hết thời gian chờ phản hồi từ PC (\(Int(safeSec))s).")
                        pending.resume(returning: res)
                    }
                }
            }
        } onCancel: {
            if let pending = box.takeCommand(reqID) {
                let res: (Int, String) = (-1, "Đã hủy lệnh PC Sync.")
                pending.resume(returning: res)
            }
        }
        return (exitCode: raw.0, output: raw.1)
    }

    private func enqueueOrSend(_ item: SyncOutboxItem) async {
        let previous = outbox
        if item.kind == "upsert" {
            outbox.removeAll { $0.kind == "upsert" && $0.path == item.path }
        } else if item.kind == "delete" {
            let prefix = item.path + "/"
            outbox.removeAll { existing in
                (existing.kind == "upsert" || existing.kind == "mkdir") &&
                (existing.path == item.path || (item.isDir == true && existing.path.hasPrefix(prefix)))
            }
        }
        outbox.append(item)
        guard outbox.count <= 512, outbox.reduce(0, { $0 + ($1.content?.utf8.count ?? 0) }) <= 8 * 1024 * 1024 else {
            outbox = previous
            statusMessage = L10n.tr("Outbox vượt 8 MiB/512 mục; file local vẫn giữ nguyên. Duyệt bớt hàng đợi trước.", "Outbox exceeds 8 MiB or 512 items. Local files are safe. Review the queue first.")
            return
        }
        saveOutboxToDisk()

    }

    public func flushOutbox() async {
        statusMessage = L10n.tr("Mở Xem trước Outbox để duyệt từng thay đổi. Không tự ghi đè PC.", "Review each change in the outbox. PC files will not be overwritten automatically.")
    }

    public func clearOutbox() {
        for (_, task) in debounceTasks { task.cancel() }
        debounceTasks.removeAll()
        outbox.removeAll()
        outboxPreview = []
        previewOutboxID = nil
        pendingOutboxCount = 0
        saveOutboxToDisk()
    }

    public func clearOutboxAndDismiss() {
        for (_, task) in debounceTasks { task.cancel() }
        debounceTasks.removeAll()
        outbox.removeAll()
        pendingOutboxCount = 0
        outboxPreview = []
        previewOutboxID = nil
        outboxNeedsPreservation = false
        if boundWorkspaceStorageKey != nil {
            try? FileManager.default.removeItem(at: outboxFileURL)
        }
        if !isConnected {
            isDismissingOutbox = true
            autoSyncEdits = false
            isDismissingOutbox = false
            UserDefaults.standard.set(true, forKey: Self.autoSyncPausedByDismissKey)
        }
    }

    var hasLegacyOutbox: Bool {
        let file = outboxFileURL.deletingLastPathComponent().appendingPathComponent("outbox.json")
        return FileManager.default.fileExists(atPath: file.path)
    }

    func importLegacyOutbox() {
        do {
            let file = outboxFileURL.deletingLastPathComponent().appendingPathComponent("outbox.json")
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 16 * 1024 * 1024 + 1) ?? Data()
            guard data.count <= 16 * 1024 * 1024 else { throw EditorContinuityFailure.limit }
            let items = try JSONDecoder().decode([SyncOutboxItem].self, from: data)
            let combined = outbox + items.filter { item in !outbox.contains(where: { $0.id == item.id }) }
            guard combined.count <= 512, combined.reduce(0, { $0 + ($1.content?.utf8.count ?? 0) }) <= 8 * 1024 * 1024 else { throw EditorContinuityFailure.limit }
            outbox = combined
            saveOutboxToDisk()
            statusMessage = L10n.tr("Đã nhập Outbox cũ vào project này để xem trước; chưa gửi PC.", "Previous outbox imported for review. Nothing sent yet.")
        } catch { statusMessage = error.localizedDescription }
    }

    private func requestPCReview(_ payload: [String: Any], timeoutSeconds: TimeInterval = 25) async throws -> PCReviewReply {
        guard reviewProtocolAvailable, isConnected, let peer = remoteReviewPeerID, let socket = webSocketTask else {
            throw EditorContinuityFailure.invalid("Cập nhật VSIX từ Release hoặc dùng script companion mới do app tạo. Companion cũ chưa hỗ trợ kiểm tra phiên bản file.")
        }
        let safeSec = timeoutSeconds.isFinite ? max(1.0, min(timeoutSeconds, 300.0)) : 35.0
        let id = UUID().uuidString
        var request = payload
        request["id"] = id
        request["peerID"] = peer
        guard let wireText = encodeProtocolJSONText(request) else {
            throw EditorContinuityFailure.invalid("Cannot encode PC review request")
        }
        let box = continuationBox
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                box.setReview(id, continuation)
                if Task.isCancelled {
                    box.takeReview(id)?.resume(throwing: CancellationError())
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self else {
                        box.takeReview(id)?.resume(throwing: EditorContinuityFailure.invalid("PC Sync disconnected"))
                        return
                    }
                    if !(await self.sendWireText(wireText, on: socket)) {
                        self.continuationBox.takeReview(id)?.resume(throwing: EditorContinuityFailure.invalid("Cannot send PC review request"))
                        return
                    }
                    do { try await Task.sleep(nanoseconds: UInt64(safeSec * 1_000_000_000)) } catch { return }
                    self.continuationBox.takeReview(id)?.resume(throwing: EditorContinuityFailure.invalid("PC chưa xác nhận. Outbox được giữ lại; kiểm tra lại trạng thái trước khi thử tiếp."))
                }
            }
        } onCancel: {
            box.takeReview(id)?.resume(throwing: CancellationError())
        }
    }

    func previewOutgoing(_ id: UUID) async {
        guard !reviewBusy, let item = outbox.first(where: { $0.id == id }) else { return }
        reviewBusy = true
        defer { reviewBusy = false }
        outboxPreview = []
        previewOutboxID = nil
        let generation = connectionGeneration
        let key = boundWorkspaceStorageKey
        do {
            if item.kind == "rename" {
                guard let oldPath = item.oldPath, !oldPath.isEmpty, oldPath != item.path else {
                    throw EditorContinuityFailure.stale
                }
            }
            let paths = item.kind == "rename" ? [item.oldPath ?? "", item.path] : [item.path]
            let reply = try await requestPCReview(["type": "review_read", "paths": paths])
            guard generation == connectionGeneration, key == boundWorkspaceStorageKey,
                  workspaceManager?.editorSessionStorageKey == key,
                  outbox.contains(item), let entries = reply.entries, let root = reply.root, root == remoteWorkspaceIdentity,
                  reply.peerID == remoteReviewPeerID,
                  entries.count == paths.count,
                  Set(entries.map(\.path)).count == entries.count,
                  Set(entries.map(\.path)) == Set(paths),
                  entries.allSatisfy({ $0.revision.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }) else {
                throw EditorContinuityFailure.stale
            }
            outboxPreview = entries
            previewOutboxID = id
            previewRoot = root
            previewGeneration = generation
            statusMessage = L10n.tr("Đã lấy bản PC để so sánh. Chỉ ghi khi bạn xác nhận; PC sẽ kiểm tra lại phiên bản.", "PC version loaded for comparison. Changes require confirmation and another version check.")
        } catch { statusMessage = error.localizedDescription }
    }

    func sendReviewedOutgoing(_ id: UUID) async {
        guard !reviewBusy, previewOutboxID == id, previewGeneration == connectionGeneration,
              let root = previewRoot, let item = outbox.first(where: { $0.id == id }),
              let manager = workspaceManager else { statusMessage = L10n.tr("Xem trước thay đổi này trước khi gửi.", "Preview this change before sending."); return }
        reviewBusy = true
        defer { reviewBusy = false }
        let generation = connectionGeneration
        let key = boundWorkspaceStorageKey
        do {
            guard manager.editorSessionStorageKey == key else { throw EditorContinuityFailure.stale }
            let local = try ProjectFileAccess.target(item.path, root: manager.rootURL)
            if item.kind == "upsert" {
                guard let text = item.content,
                      TextFileTransaction.readSnapshot(at: local, maxBytes: WorkspaceManager.maxEditableFileBytes) == text,
                      manager.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == WorkspaceManager.canonicalPath(local) }).map({ $0.content == text }) ?? true else {
                    throw EditorContinuityFailure.stale
                }
            } else if item.kind == "delete" {
                guard !FileManager.default.fileExists(atPath: local.path) else { throw EditorContinuityFailure.stale }
            } else {
                guard FileManager.default.fileExists(atPath: local.path) else { throw EditorContinuityFailure.stale }
            }
            var change: [String: Any] = ["kind": item.kind, "path": item.path]
            change["oldPath"] = item.oldPath
            change["content"] = item.content
            change["isDir"] = item.isDir
            let expected = Dictionary(outboxPreview.map { ($0.path, $0.revision) }, uniquingKeysWith: { _, latest in latest })
            let reply = try await requestPCReview(["type": "review_apply", "root": root, "change": change, "expected": expected])
            guard generation == connectionGeneration, key == boundWorkspaceStorageKey,
                  manager.editorSessionStorageKey == key,
                  reply.success == true, reply.root == root, reply.peerID == remoteReviewPeerID else { throw EditorContinuityFailure.stale }
            outbox.removeAll { $0.id == item.id }
            saveOutboxToDisk()
            if let origin = reviewOrigin {
                manager.discardPCReviewsAfterSending(paths: [item.path, item.oldPath].compactMap { $0 }, origin: origin)
            }
            previewOutboxID = nil
            outboxPreview = []
            syncedFilesCount += 1
            statusMessage = L10n.tr("PC đã xác nhận áp dụng \(item.path).", "PC confirmed applying {0}.", values: ["\(item.path)"])
            appendLog("OUT", "PC xác nhận \(item.kind): \(item.path)")
        } catch {
            previewOutboxID = nil
            statusMessage = error.localizedDescription
        }
    }

    func isOutgoingPreviewReady(_ id: UUID) -> Bool {
        previewOutboxID == id && previewGeneration == connectionGeneration && !outboxPreview.isEmpty
    }

    func discardOutgoing(_ id: UUID) {
        outbox.removeAll { $0.id == id }
        saveOutboxToDisk()
        if previewOutboxID == id { previewOutboxID = nil; outboxPreview = [] }
    }

    func verifyIncomingReview(_ item: EditorSyncReview) async throws {
        guard isConnected, let origin = reviewOrigin, item.origin == origin,
              let root = remoteWorkspaceIdentity else {
            throw EditorContinuityFailure.invalid("Kết nối lại đúng PC/project đã gửi thay đổi này; không áp dụng dữ liệu từ phiên khác.")
        }
        let generation = connectionGeneration
        let paths = item.newPath.map { [item.path, $0] } ?? [item.path]
        let reply = try await requestPCReview(["type": "review_read", "paths": paths])
        guard generation == connectionGeneration, origin == reviewOrigin, reply.root == root, reply.peerID == remoteReviewPeerID,
              let entries = reply.entries, Set(entries.map(\.path)) == Set(paths),
              let source = entries.first(where: { $0.path == item.path }) else { throw EditorContinuityFailure.stale }
        switch item.operation {
        case .upsert:
            guard source.type == "file", source.content == item.incoming else { throw EditorContinuityFailure.stale }
        case .delete:
            guard source.type == "missing" else { throw EditorContinuityFailure.stale }
        case .rename:
            guard source.type == "missing", let path = item.newPath,
                  let destination = entries.first(where: { $0.path == path }), destination.type != "missing" else { throw EditorContinuityFailure.stale }
        case .mkdir:
            guard source.type == "directory" else { throw EditorContinuityFailure.stale }
        case .recovery: throw EditorContinuityFailure.stale
        }
    }

    // MARK: - Transport Encoding (Direct JSON or AES-256-GCM Relay Envelope)
    private func encodeProtocolJSONText(_ dict: [String: Any]) -> String? {
        let wireObj: [String: Any]
        if isSessionRelay {
            guard let aesKey = activeRelayAESKey,
                  let sealedB64 = Self.sealRelayPayload(dict, key: aesKey) else {
                return nil
            }
            wireObj = ["type": "relay_packet", "p": sealedB64]
        } else {
            wireObj = dict
        }
        guard let data = try? JSONSerialization.data(withJSONObject: wireObj),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    private func sendWireText(_ text: String, on task: URLSessionWebSocketTask) async -> Bool {
        do {
            try await task.send(.string(text))
            return true
        } catch {
            return false
        }
    }

    private func sendProtocolJSON(_ dict: [String: Any], on task: URLSessionWebSocketTask) async -> Bool {
        guard let text = encodeProtocolJSONText(dict) else { return false }
        return await sendWireText(text, on: task)
    }

    private func sendRawJSON(_ dict: [String: Any], on task: URLSessionWebSocketTask) async -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else { return false }
        do {
            try await task.send(.string(text))
            return true
        } catch {
            return false
        }
    }

    private var outboxFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = appSupport.appendingPathComponent("3012PCSync", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("outbox-" + (boundWorkspaceStorageKey ?? "unbound") + ".json")
    }

    private func saveOutboxToDisk() {
        pendingOutboxCount = outbox.count
        guard boundWorkspaceStorageKey != nil else { return }
        do {
            if outboxNeedsPreservation, FileManager.default.fileExists(atPath: outboxFileURL.path) {
                let retained = outboxFileURL.deletingLastPathComponent().appendingPathComponent("damaged-outbox-" + UUID().uuidString + ".json")
                try FileManager.default.copyItem(at: outboxFileURL, to: retained)
                outboxNeedsPreservation = false
            }
            try JSONEncoder().encode(outbox).write(to: outboxFileURL, options: .atomic)
        }
        catch { statusMessage = L10n.tr("Không lưu được Outbox: ", "Unable to save outbox: ") + error.localizedDescription }
    }

    private func loadOutboxFromDisk() {
        guard boundWorkspaceStorageKey != nil else { return }
        outboxNeedsPreservation = false
        if !hasActivePairedPC && !isConnected {
            outbox.removeAll()
            pendingOutboxCount = 0
            outboxPreview = []
            previewOutboxID = nil
            try? FileManager.default.removeItem(at: outboxFileURL)
            return
        }
        if let handle = try? FileHandle(forReadingFrom: outboxFileURL) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 16 * 1024 * 1024 + 1), data.count <= 16 * 1024 * 1024,
               let items = try? JSONDecoder().decode([SyncOutboxItem].self, from: data), items.count <= 512,
               items.reduce(0, { $0 + ($1.content?.utf8.count ?? 0) }) <= 8 * 1024 * 1024 {
                outbox = items
            } else {
                outboxNeedsPreservation = true
                statusMessage = L10n.tr("Outbox cũ không đọc được; giữ bản sao file hỏng trước lần ghi tiếp theo.", "Old outbox unreadable. A backup will be kept before the next write.")
            }
        }
        pendingOutboxCount = outbox.count
    }

    private func appendLog(_ direction: String, _ detail: String) {
        activityLogs.insert(PCSyncLogEntry(timestamp: Date(), direction: direction, detail: detail), at: 0)
        if activityLogs.count > 80 {
            activityLogs.removeLast(activityLogs.count - 80)
        }
    }

    // MARK: - Zero-Dependency Node.js Companion Script (Matches GET https://build.kaydus.xyz/sync.mjs)
    public static func generateCompanionScript(
        port: Int = 30120,
        suggestedToken: String,
        relayBaseURL: String = defaultRelayBaseURL
    ) -> String {
        let reviewSupport = Bundle.main.url(forResource: "sync_review", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "throw new Error('Sync review support missing; reinstall 3012');"
        return PCSyncCompanionScript.make(port: port, suggestedToken: suggestedToken,
            relayBaseURL: relayBaseURL, reviewSupport: reviewSupport)
    }
}
