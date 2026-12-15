import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

public struct VPSHostProfile: Codable, Identifiable, Equatable, Sendable {
    public enum AuthKind: String, Codable, CaseIterable, Identifiable, Sendable {
        case password = "Password"
        case generatedEd25519 = "SSH Key (Ed25519)"

        public var id: String { rawValue }
    }

    public var id: UUID
    public var label: String
    public var host: String
    public var port: Int
    public var username: String
    public var authKind: AuthKind
    public var initialRemotePath: String

    public init(
        id: UUID = UUID(),
        label: String = "My VPS",
        host: String = "",
        port: Int = 22,
        username: String = "root",
        authKind: AuthKind = .password,
        initialRemotePath: String = "."
    ) {
        self.id = id
        self.label = label
        self.host = host
        self.port = port
        self.username = username
        self.authKind = authKind
        self.initialRemotePath = initialRemotePath
    }

    public var keychainPasswordKey: String {
        "vps.password.\(id.uuidString)"
    }
}

public struct SFTPRemoteItem: Identifiable, Equatable {
    public var id: String { fullPath }
    public let name: String
    public let fullPath: String
    public let isDirectory: Bool
    public let sizeBytes: UInt64
}

public struct ActivePortTunnel: Identifiable, Equatable {
    public let id: UUID = UUID()
    public let localPort: UInt16
    public let remoteHost: String
    public let remotePort: UInt16
}

private enum SSHHostKeyVerificationFailure: LocalizedError {
    case notTrusted
    var errorDescription: String? { "Khóa VPS chưa được tin cậy hoặc phiên xác thực đã thay đổi. / VPS host key was not trusted or verification expired." }
}

private final class ConfirmingHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let validate: @Sendable (String) async throws -> Void

    init(validate: @escaping @Sendable (String) async throws -> Void) { self.validate = validate }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let key = String(openSSHPublicKey: hostKey)
        Task {
            do {
                try await validate(key)
                validationCompletePromise.succeed(())
            } catch { validationCompletePromise.fail(error) }
        }
    }
}

private final class TunnelInboundBridgeHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    let nwConnection: NWConnection
    private var inFlightSends: Int = 0
    private var isClosed: Bool = false

    init(nwConnection: NWConnection) {
        self.nwConnection = nwConnection
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        guard let bytes = buffer.readBytes(length: buffer.readableBytes), !bytes.isEmpty else {
            return
        }
        let channel = context.channel
        let eventLoop = context.eventLoop
        inFlightSends += 1
        if inFlightSends == 1 {
            _ = channel.setOption(ChannelOptions.autoRead, value: false)
        }
        nwConnection.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
            eventLoop.execute {
                guard let self else {
                    if error != nil {
                        channel.close(promise: nil)
                    }
                    return
                }
                if error != nil {
                    self.isClosed = true
                    self.nwConnection.cancel()
                    channel.close(promise: nil)
                    return
                }
                self.inFlightSends = max(0, self.inFlightSends - 1)
                if self.inFlightSends == 0 && !self.isClosed {
                    _ = channel.setOption(ChannelOptions.autoRead, value: true)
                    if channel.isActive {
                        channel.read()
                    }
                }
            }
        })
    }

    func channelInactive(context: ChannelHandlerContext) {
        isClosed = true
        nwConnection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [nwConnection] _ in
            nwConnection.cancel()
        })
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        isClosed = true
        nwConnection.cancel()
        context.close(promise: nil)
    }
}

private final class TunnelConnectionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var connectionsByPort: [UInt16: [ObjectIdentifier: NWConnection]] = [:]

    func add(_ conn: NWConnection, forPort port: UInt16) {
        let id = ObjectIdentifier(conn)
        lock.lock()
        var map = connectionsByPort[port] ?? [:]
        map[id] = conn
        connectionsByPort[port] = map
        lock.unlock()
    }

    func remove(_ conn: NWConnection, forPort port: UInt16) {
        let id = ObjectIdentifier(conn)
        lock.lock()
        connectionsByPort[port]?[id] = nil
        if connectionsByPort[port]?.isEmpty == true {
            connectionsByPort[port] = nil
        }
        lock.unlock()
    }

    func cancelAll(forPort port: UInt16) {
        lock.lock()
        let conns = connectionsByPort.removeValue(forKey: port)?.values
        lock.unlock()
        conns?.forEach { $0.cancel() }
    }

    func cancelAll() {
        lock.lock()
        let maps = Array(connectionsByPort.values)
        connectionsByPort.removeAll()
        lock.unlock()
        for map in maps {
            map.values.forEach { $0.cancel() }
        }
    }
}

private final class SSHRuntimeHandlesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _tunnelListeners: [UInt16: NWListener] = [:]
    let tunnelConnectionStore = TunnelConnectionStore()
    private var _ptyTask: Task<Void, Never>?
    private var _ptyWriterTask: Task<Void, Never>?
    private var _ptyWriteContinuation: AsyncStream<ByteBuffer>.Continuation?

    var ptyTask: Task<Void, Never>? {
        get { lock.lock(); defer { lock.unlock() }; return _ptyTask }
        set { lock.lock(); defer { lock.unlock() }; _ptyTask = newValue }
    }

    var ptyWriterTask: Task<Void, Never>? {
        get { lock.lock(); defer { lock.unlock() }; return _ptyWriterTask }
        set { lock.lock(); defer { lock.unlock() }; _ptyWriterTask = newValue }
    }

    var ptyWriteContinuation: AsyncStream<ByteBuffer>.Continuation? {
        get { lock.lock(); defer { lock.unlock() }; return _ptyWriteContinuation }
        set { lock.lock(); defer { lock.unlock() }; _ptyWriteContinuation = newValue }
    }

    func tunnelListener(forPort port: UInt16) -> NWListener? {
        lock.lock()
        defer { lock.unlock() }
        return _tunnelListeners[port]
    }

    func setTunnelListener(_ listener: NWListener, forPort port: UInt16) {
        lock.lock()
        _tunnelListeners[port] = listener
        lock.unlock()
    }

    func removeTunnelListener(forPort port: UInt16) -> NWListener? {
        lock.lock()
        defer { lock.unlock() }
        return _tunnelListeners.removeValue(forKey: port)
    }

    func isCurrentTunnelListener(_ listener: NWListener, forPort port: UInt16) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _tunnelListeners[port] === listener
    }

    func removeTunnelListenerIfMatching(_ listener: NWListener, forPort port: UInt16) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard _tunnelListeners[port] === listener else { return false }
        _tunnelListeners.removeValue(forKey: port)
        return true
    }

    func cancelAndClearPTYHandles(includeMainTask: Bool) {
        lock.lock()
        let task = includeMainTask ? _ptyTask : nil
        if includeMainTask { _ptyTask = nil }
        let cont = _ptyWriteContinuation
        _ptyWriteContinuation = nil
        let writer = _ptyWriterTask
        _ptyWriterTask = nil
        lock.unlock()

        task?.cancel()
        cont?.finish()
        writer?.cancel()
    }

    func cancelAndClearAllTunnels() {
        lock.lock()
        let listeners = Array(_tunnelListeners.values)
        _tunnelListeners.removeAll()
        lock.unlock()

        for listener in listeners {
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
        }
        tunnelConnectionStore.cancelAll()
    }

    func tearDownAll() {
        cancelAndClearPTYHandles(includeMainTask: true)
        cancelAndClearAllTunnels()
    }
}

private final class MainActorClosureBox: @unchecked Sendable {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @MainActor func invoke() { action() }
}

private final class HostKeyPromptGate: @unchecked Sendable {
    private struct ActivePrompt {
        let id: UUID
        var continuation: CheckedContinuation<Bool, Never>?
        var pendingDecision: Bool?
        var dismiss: MainActorClosureBox?
        var timeoutTask: Task<Void, Never>?
    }

    private let lock = NSLock()
    private var active: ActivePrompt?

    func begin(id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active == nil else { return false }
        active = ActivePrompt(id: id)
        return true
    }

    func consumeIfAlreadyFinished(id: UUID) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        guard let prompt = active, prompt.id == id else { return false }
        if let decision = prompt.pendingDecision {
            active = nil
            return decision
        }
        if Task.isCancelled {
            active = nil
            return false
        }
        return nil
    }

    func install(
        id: UUID,
        continuation: CheckedContinuation<Bool, Never>,
        dismiss: MainActorClosureBox,
        timeoutTask: Task<Void, Never>
    ) {
        lock.lock()
        guard var prompt = active, prompt.id == id else {
            lock.unlock()
            timeoutTask.cancel()
            Self.invokeDismiss(dismiss)
            continuation.resume(returning: false)
            return
        }
        if let decision = prompt.pendingDecision {
            active = nil
            lock.unlock()
            timeoutTask.cancel()
            Self.invokeDismiss(dismiss)
            continuation.resume(returning: decision)
            return
        }
        if Task.isCancelled {
            active = nil
            lock.unlock()
            timeoutTask.cancel()
            Self.invokeDismiss(dismiss)
            continuation.resume(returning: false)
            return
        }
        prompt.continuation = continuation
        prompt.dismiss = dismiss
        prompt.timeoutTask = timeoutTask
        active = prompt
        lock.unlock()
    }

    func finish(id: UUID? = nil, accepted: Bool) {
        lock.lock()
        guard var prompt = active else {
            lock.unlock()
            return
        }
        if let id, prompt.id != id {
            lock.unlock()
            return
        }
        let cont = prompt.continuation
        let dismiss = prompt.dismiss
        let timeout = prompt.timeoutTask
        if cont != nil {
            active = nil
        } else {
            prompt.pendingDecision = accepted
            prompt.dismiss = nil
            prompt.timeoutTask = nil
            active = prompt
        }
        lock.unlock()

        timeout?.cancel()
        if let dismiss {
            Self.invokeDismiss(dismiss)
        }
        cont?.resume(returning: accepted)
    }

    func releaseIfMatching(id: UUID) {
        lock.lock()
        guard let prompt = active, prompt.id == id else {
            lock.unlock()
            return
        }
        active = nil
        let cont = prompt.continuation
        let dismiss = prompt.dismiss
        let timeout = prompt.timeoutTask
        lock.unlock()

        timeout?.cancel()
        if let dismiss {
            Self.invokeDismiss(dismiss)
        }
        cont?.resume(returning: false)
    }

    private static func invokeDismiss(_ box: MainActorClosureBox) {
        Task { @MainActor in
            box.invoke()
        }
    }
}

@MainActor
public final class SSHWorkspaceService: ObservableObject {
    @Published public var savedProfiles: [VPSHostProfile] = [] {
        didSet { persistProfiles() }
    }
    @Published public private(set) var connectedProfile: VPSHostProfile?
    @Published public private(set) var isConnecting: Bool = false
    @Published public var statusMessage: String = "Chưa kết nối VPS"
    @Published public var currentRemoteDirectory: String = "/"
    @Published public private(set) var remoteEntries: [SFTPRemoteItem] = []
    @Published public private(set) var activeTunnels: [ActivePortTunnel] = []
    @Published public private(set) var activeMountedRemoteProjectPath: String? = nil
    @Published public private(set) var isMountingRemoteProject: Bool = false
    @Published public private(set) var isProvisioningTheos: Bool = false
    @Published public var isInstallingCompiler: Bool = false
    @Published public private(set) var isPTYReady: Bool = false

    // Interactive PTY Bridge callbacks for SwiftTerm
    public var onPTYOutput: (([UInt8]) -> Void)?
    public var onPTYMakeCompleted: ((Int) -> Void)?
    public private(set) var ptyScrollbackBuffer: [UInt8] = []

    private var sshClient: SSHClient?
    // An uncertain Stop must not silently allow another run on the same VPS.
    private var pendingForegroundRuns: [UUID: String] = [:] {
        didSet { pendingForegroundRunsVersion &+= 1 }
    }
    @Published private var pendingForegroundRunsVersion: Int = 0

    public var hasPendingUnconfirmedRun: Bool {
        guard let id = connectedProfile?.id else { return false }
        return pendingForegroundRuns[id] != nil
    }

    public func clearPendingForegroundRun() {
        guard let id = connectedProfile?.id, let dir = pendingForegroundRuns.removeValue(forKey: id) else { return }
        statusMessage = L10n.tr(
            "Đã xóa trạng thái phiên chạy VPS chưa xác nhận.",
            "Cleared unconfirmed VPS run lock."
        )
        Task { [weak self] in
            _ = try? await self?.executeRunCommand("rm -rf -- " + AgentTestScript.quote(dir))
        }
    }
    private var sftpClient: SFTPClient?
    private let runtimeHandles = SSHRuntimeHandlesBox()
    private var ptyTask: Task<Void, Never>? {
        get { runtimeHandles.ptyTask }
        set { runtimeHandles.ptyTask = newValue }
    }
    private var ptyGeneration: UInt64 = 0
    private var ptyStdinWriter: TTYStdinWriter?
    private var ptyWriteContinuation: AsyncStream<ByteBuffer>.Continuation? {
        get { runtimeHandles.ptyWriteContinuation }
        set { runtimeHandles.ptyWriteContinuation = newValue }
    }
    private var ptyWriterTask: Task<Void, Never>? {
        get { runtimeHandles.ptyWriterTask }
        set { runtimeHandles.ptyWriterTask = newValue }
    }
    private var pendingPTYCommands: [String] = []
    private var ptyRecentTail: String = ""
    private var tunnelConnectionStore: TunnelConnectionStore {
        runtimeHandles.tunnelConnectionStore
    }
    private let tunnelQueue = DispatchQueue(label: "com.dev.app3012.sshtunnel", qos: .userInitiated)

    // Mapping from local cached/mounted paths -> remote SFTP path so Editor tabs sync automatically on Save!
    private var remoteFileBindings: [URL: String] = [:]
    private var directoryBindings: [RemoteDirectoryBindingRecord] = []
    private var verifiedRemoteDirs: Set<String> = []
    private var connectGeneration: UInt64 = 0
    private let hostKeyPromptGate = HostKeyPromptGate()
    private var pendingSFTPMirrorWrites: [URL: (remotePath: String, content: String)] = [:]
    private var activeSFTPMirrorWriteURLs: Set<URL> = []

    public var isConnected: Bool {
        sshClient != nil && connectedProfile != nil
    }

    public init() {
        loadProfiles()
        loadDirectoryBindings()
    }

    deinit {
        hostKeyPromptGate.finish(accepted: false)
        runtimeHandles.tearDownAll()
        Task { @MainActor in
            _ = AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
        }
    }

    // MARK: - Connection Lifecycle
    private static func hostFingerprint(_ key: String) -> String {
        let components = key.split(separator: " ")
        guard components.count >= 2, let wire = Data(base64Encoded: String(components[1])) else { return "Invalid key" }
        return "SHA256:" + Data(SHA256.hash(data: wire)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    private func validateServerKey(_ key: String, profile: VPSHostProfile, generation: UInt64) async throws {
        guard connectGeneration == generation else { throw CancellationError() }
        let host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let account = "ssh.hostkey." + Data("\(host):\(profile.port)".utf8).base64EncodedString()
        let trusted = KeychainVault.loadString(forKey: account)
        if trusted == key { return }
        let id = UUID()
        let gate = hostKeyPromptGate
        guard gate.begin(id: id) else { throw SSHHostKeyVerificationFailure.notTrusted }
        defer { gate.releaseIfMatching(id: id) }
        let fingerprint = Self.hostFingerprint(key)
        let previous = trusted.map { "\n\n" + L10n.tr("Khóa đã lưu", "Saved key") + ":\n" + Self.hostFingerprint($0) } ?? ""
        let message = "\(host):\(profile.port)\n\n\(fingerprint)\(previous)\n\n" + L10n.tr(
            "Đối chiếu fingerprint với quản trị VPS trước khi tin cậy. Thay khóa có thể do cài lại VPS hoặc kết nối sai máy chủ.",
            "Verify this fingerprint with your VPS administrator. A changed key may mean a reinstalled VPS or a different server.")
        let accepted = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if let alreadyDecided = gate.consumeIfAlreadyFinished(id: id) {
                    continuation.resume(returning: alreadyDecided)
                    return
                }
                let rawDismiss = NativeDocumentPickerPresenter.shared.presentSSHTrustPrompt(
                    title: trusted == nil ? L10n.tr("Xác thực VPS lần đầu", "Verify new VPS") : L10n.tr("Khóa VPS đã thay đổi", "VPS key changed"),
                    message: message,
                    changed: trusted != nil,
                    onDecision: { accepted in
                        gate.finish(id: id, accepted: accepted)
                    }
                )
                let dismissBox = MainActorClosureBox(rawDismiss)
                let timeoutTask = Task {
                    do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                    gate.finish(id: id, accepted: false)
                }
                gate.install(
                    id: id,
                    continuation: continuation,
                    dismiss: dismissBox,
                    timeoutTask: timeoutTask
                )
            }
        } onCancel: {
            gate.finish(id: id, accepted: false)
        }
        guard accepted, connectGeneration == generation else { throw SSHHostKeyVerificationFailure.notTrusted }
        KeychainVault.saveString(key, forKey: account)
        guard KeychainVault.loadString(forKey: account) == key else { throw SSHHostKeyVerificationFailure.notTrusted }
    }

    public func connect(to profile: VPSHostProfile, passwordOverride: String? = nil) async {
        guard !profile.host.trimmingCharacters(in: .whitespaces).isEmpty else {
            statusMessage = "Vui lòng nhập IP / Hostname của VPS."
            return
        }
        await disconnect()
        connectGeneration &+= 1
        let gen = connectGeneration
        isConnecting = true
        statusMessage = "Đang kết nối SSH tới \(profile.username)@\(profile.host):\(profile.port)..."

        do {
            let authMethod: SSHAuthenticationMethod
            switch profile.authKind {
            case .password:
                let pwd = passwordOverride ?? KeychainVault.loadString(forKey: profile.keychainPasswordKey) ?? ""
                authMethod = .passwordBased(username: profile.username, password: pwd)
            case .generatedEd25519:
                let keyPair = try KeychainVault.loadOrGenerateDeviceEd25519Key()
                let privKey = try Curve25519.Signing.PrivateKey(rawRepresentation: keyPair.rawPrivateKey)
                authMethod = .ed25519(username: profile.username, privateKey: privKey)
            }

            let client = try await SSHClient.connect(
                host: profile.host.trimmingCharacters(in: .whitespacesAndNewlines),
                port: profile.port,
                authenticationMethod: authMethod,
                hostKeyValidator: .custom(ConfirmingHostKeyValidator { [weak self] key in
                    guard let self else { throw CancellationError() }
                    try await self.validateServerKey(key, profile: profile, generation: gen)
                }),
                reconnect: .once
            )
            guard self.connectGeneration == gen else {
                try? await client.close()
                return
            }

            let sftp: SFTPClient
            do {
                sftp = try await client.openSFTP()
            } catch {
                try? await client.close()
                throw error
            }
            guard self.connectGeneration == gen else {
                try? await sftp.close()
                try? await client.close()
                return
            }
            let resolvedStart = (try? await sftp.getRealPath(atPath: profile.initialRemotePath)) ?? "/"
            guard self.connectGeneration == gen else {
                try? await sftp.close()
                try? await client.close()
                return
            }

            self.sshClient = client
            self.sftpClient = sftp
            self.connectedProfile = profile
            self.currentRemoteDirectory = resolvedStart
            self.isConnecting = false
            self.statusMessage = "Đã kết nối \(profile.username)@\(profile.host)"

            await refreshRemoteDirectory()
            startInteractivePTYShell()
        } catch {
            if self.connectGeneration == gen {
                self.isConnecting = false
                self.statusMessage = "Lỗi kết nối SSH: \(error.localizedDescription)"
            }
        }
    }

    public func disconnect() async {
        connectGeneration &+= 1
        let gen = connectGeneration
        hostKeyPromptGate.finish(accepted: false)
        runtimeHandles.tearDownAll()
        ptyStdinWriter = nil
        isPTYReady = false
        pendingPTYCommands.removeAll()
        ptyRecentTail = ""
        ptyScrollbackBuffer.removeAll()

        activeTunnels.removeAll()
        AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
        remoteFileBindings.removeAll()
        verifiedRemoteDirs.removeAll()
        pendingSFTPMirrorWrites.removeAll()
        activeSFTPMirrorWriteURLs.removeAll()
        activeMountedRemoteProjectPath = nil
        isMountingRemoteProject = false
        isProvisioningTheos = false
        isInstallingCompiler = false

        let oldSFTP = sftpClient
        sftpClient = nil
        let oldClient = sshClient
        sshClient = nil
        connectedProfile = nil
        remoteEntries = []
        isConnecting = false

        if let sftp = oldSFTP {
            try? await sftp.close()
        }

        if let client = oldClient {
            try? await client.close()
        }

        if connectGeneration == gen {
            statusMessage = "Đã ngắt kết nối VPS"
        }
    }

    private nonisolated static func readBoundedSFTPFile(
        _ file: SFTPFile,
        maxBytes: Int,
        chunkSize: Int = 64 * 1024
    ) async throws -> Data {
        let effectiveLimit = maxBytes > 0 ? maxBytes : (128 * 1024 * 1024)
        if let attrs = try? await file.readAttributes(),
           let size = attrs.size,
           size > UInt64(effectiveLimit) {
            throw NSError(
                domain: "SSHWorkspaceService",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "File vượt quá giới hạn \(effectiveLimit) bytes (\(size) bytes)."]
            )
        }
        var data = Data()
        var offset: UInt64 = 0
        let step = max(4096, chunkSize)
        do {
            while true {
                try Task.checkCancellation()
                let remaining = effectiveLimit - data.count
                let requestLen = min(step, remaining + 1)
                let chunk = try await file.read(from: offset, length: UInt32(requestLen))
                let count = chunk.readableBytes
                if count == 0 {
                    break
                }
                if count > remaining {
                    throw NSError(
                        domain: "SSHWorkspaceService",
                        code: 413,
                        userInfo: [NSLocalizedDescriptionKey: "File vượt quá giới hạn \(effectiveLimit) bytes."]
                    )
                }
                data.append(contentsOf: chunk.readableBytesView)
                offset += UInt64(count)
            }
        } catch SFTPError.errorStatus(let status) where status.errorCode.rawValue == 1 {
            // Normal EOF (SSH_FX_EOF = 1)
        }
        return data
    }

    // MARK: - SFTP Remote File Explorer & Seamless Editor Sync
    public func refreshRemoteDirectory(at customPath: String? = nil) async {
        guard let sftp = sftpClient else { return }
        let gen = connectGeneration
        let target = customPath ?? currentRemoteDirectory
        do {
            let canonical = (try? await sftp.getRealPath(atPath: target)) ?? target
            guard self.connectGeneration == gen else { return }
            let namePackets = try await sftp.listDirectory(atPath: canonical)
            guard self.connectGeneration == gen else { return }
            var parsed: [SFTPRemoteItem] = []

            for packet in namePackets {
                for comp in packet.components {
                    let fname = comp.filename
                    guard fname != "." && fname != ".." && !fname.contains("/") && !fname.contains("\\") else { continue }
                    let isDir: Bool
                    if let perms = comp.attributes.permissions {
                        isDir = (perms & 0o170000) == 0o040000
                    } else {
                        isDir = comp.longname.hasPrefix("d")
                    }
                    let joined = canonical == "/" ? "/\(fname)" : "\(canonical)/\(fname)"
                    parsed.append(SFTPRemoteItem(
                        name: fname,
                        fullPath: joined,
                        isDirectory: isDir,
                        sizeBytes: comp.attributes.size ?? 0
                    ))
                }
            }

            parsed.sort { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory && !rhs.isDirectory
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

            self.currentRemoteDirectory = canonical
            self.remoteEntries = parsed
        } catch {
            guard self.connectGeneration == gen else { return }
            self.statusMessage = "Lỗi đọc SFTP: \(error.localizedDescription)"
        }
    }

    public func navigateUpRemoteDirectory() async {
        guard currentRemoteDirectory != "/" else { return }
        let parent = (currentRemoteDirectory as NSString).deletingLastPathComponent
        await refreshRemoteDirectory(at: parent.isEmpty ? "/" : parent)
    }

    public func downloadRemoteFileToLocalCache(remotePath: String, maxBytes: Int = 25 * 1024 * 1024) async -> URL? {
        guard let sftp = sftpClient, let profile = connectedProfile else { return nil }
        let gen = connectGeneration
        do {
            let data = try await sftp.withFile(filePath: remotePath, flags: .read) { file in
                try await Self.readBoundedSFTPFile(file, maxBytes: maxBytes)
            }
            guard self.connectGeneration == gen else { return nil }
            let cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("RemoteSFTP", isDirectory: true)
                .appendingPathComponent(profile.id.uuidString, isDirectory: true)

            let cleanRel = remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let relComponents = cleanRel.split(separator: "/", omittingEmptySubsequences: true)
            guard !relComponents.isEmpty,
                  !cleanRel.contains("\\"),
                  !cleanRel.contains("\0"),
                  relComponents.allSatisfy({ $0 != "." && $0 != ".." }) else {
                throw NSError(domain: "SSHWorkspaceService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invalid SFTP path"])
            }
            let safeRel = relComponents.map(String.init).joined(separator: "/")
            let localMirrorURL = cacheRoot.appendingPathComponent(safeRel)
            let canonRoot = WorkspaceManager.canonicalPath(cacheRoot)
            let canonMirror = WorkspaceManager.canonicalPath(localMirrorURL)
            guard canonMirror.hasPrefix(canonRoot.hasSuffix("/") ? canonRoot : canonRoot + "/") else {
                throw NSError(domain: "SSHWorkspaceService", code: 403, userInfo: [NSLocalizedDescriptionKey: "SFTP path outside cache root"])
            }
            try FileManager.default.createDirectory(at: localMirrorURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: localMirrorURL, options: .atomic)
            remoteFileBindings[localMirrorURL.standardizedFileURL] = remotePath
            return localMirrorURL
        } catch {
            if self.connectGeneration == gen {
                statusMessage = "Không tải được file SFTP: \(error.localizedDescription)"
            }
            return nil
        }
    }

    public func remoteDirectoryBound(to workspaceRoot: URL?) -> String? {
        guard let workspaceRoot, let activeID = connectedProfile?.id else { return nil }
        let canon = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(workspaceRoot))
        return directoryBindings
            .filter {
                $0.profileID == activeID &&
                (canon == $0.localCanonicalPath || canon.hasPrefix($0.localCanonicalPath + "/"))
            }
            .sorted { $0.localCanonicalPath.count > $1.localCanonicalPath.count }
            .first?
            .remotePath
    }

    public func refreshActiveMountedStatus(for workspaceRoot: URL?) {
        activeMountedRemoteProjectPath = remoteDirectoryBound(to: workspaceRoot)
    }

    public func remotePathBound(to localURL: URL) -> String? {
        let stdURL = localURL.standardizedFileURL
        if let direct = remoteFileBindings[stdURL] {
            return direct
        }
        guard let activeID = connectedProfile?.id else { return nil }
        let canon = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(stdURL))
        guard let match = directoryBindings
            .filter({
                $0.profileID == activeID &&
                (canon == $0.localCanonicalPath || canon.hasPrefix($0.localCanonicalPath + "/"))
            })
            .sorted(by: { $0.localCanonicalPath.count > $1.localCanonicalPath.count })
            .first else {
            return nil
        }
        if canon == match.localCanonicalPath {
            return match.remotePath
        }
        let rel = String(canon.dropFirst(match.localCanonicalPath.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !rel.isEmpty else { return match.remotePath }
        return match.remotePath == "/" ? "/\(rel)" : "\(match.remotePath)/\(rel)"
    }

    public func ensureRemoteDirectoryExists(_ remoteDirPath: String) async throws {
        guard let sftp = sftpClient else { return }
        let gen = connectGeneration
        let clean = Self.normalizedCanonDir(remoteDirPath)
        guard !clean.isEmpty, clean != "/" else { return }
        var partial = ""
        for comp in clean.split(separator: "/") {
            guard self.connectGeneration == gen else { return }
            partial += "/\(comp)"
            if verifiedRemoteDirs.contains(partial) { continue }
            try? await sftp.createDirectory(atPath: partial)
            guard self.connectGeneration == gen else { return }
            verifiedRemoteDirs.insert(partial)
        }
    }

    public func syncSavedLocalMirrorIfNeeded(localURL: URL, content: String) {
        let stdURL = localURL.standardizedFileURL
        guard let remotePath = remotePathBound(to: stdURL),
              sftpClient != nil else { return }
        pendingSFTPMirrorWrites[stdURL] = (remotePath: remotePath, content: content)
        guard !activeSFTPMirrorWriteURLs.contains(stdURL) else { return }
        activeSFTPMirrorWriteURLs.insert(stdURL)
        let gen = connectGeneration
        Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.connectGeneration == gen {
                    self.activeSFTPMirrorWriteURLs.remove(stdURL)
                }
            }
            while self.connectGeneration == gen,
                  let next = self.pendingSFTPMirrorWrites.removeValue(forKey: stdURL),
                  let sftp = self.sftpClient {
                do {
                    let parentDir = (next.remotePath as NSString).deletingLastPathComponent
                    if !parentDir.isEmpty && parentDir != "/" && !self.verifiedRemoteDirs.contains(parentDir) {
                        try? await self.ensureRemoteDirectoryExists(parentDir)
                    }
                    var buf = ByteBufferAllocator().buffer(capacity: next.content.utf8.count)
                    buf.writeString(next.content)
                    let finalBuf = buf
                    try await sftp.withFile(filePath: next.remotePath, flags: [.write, .create, .truncate]) { file in
                        try await file.write(finalBuf)
                    }
                    self.statusMessage = "Đã lưu SFTP: \((next.remotePath as NSString).lastPathComponent)"
                } catch {
                    self.statusMessage = "Lỗi lưu SFTP: \(error.localizedDescription)"
                }
            }
        }
    }

    public func flushPendingSFTPWrites(extraDirtyFiles: [(URL, String)] = []) async {
        for (fileURL, content) in extraDirtyFiles {
            syncSavedLocalMirrorIfNeeded(localURL: fileURL, content: content)
        }
        let gen = connectGeneration
        for _ in 0..<250 {
            if connectGeneration != gen { break }
            if pendingSFTPMirrorWrites.isEmpty && activeSFTPMirrorWriteURLs.isEmpty { break }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    public func mountRemoteProjectDirectory(remotePath: String, into workspace: WorkspaceManager) async -> URL? {
        guard !isMountingRemoteProject, workspace.saveAllTabs() else { return nil }
        guard let sftp = sftpClient, let profile = connectedProfile else {
            statusMessage = "Chưa kết nối SSH/SFTP tới VPS."
            return nil
        }
        let generation = connectGeneration
        let originalRoot = workspace.rootURL.standardizedFileURL
        @MainActor func stillCurrent() -> Bool {
            connectGeneration == generation && connectedProfile?.id == profile.id
                && workspace.rootURL.standardizedFileURL == originalRoot
        }
        isMountingRemoteProject = true
        defer { if connectGeneration == generation { isMountingRemoteProject = false } }

        let rawTarget = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTarget = rawTarget.isEmpty ? currentRemoteDirectory : rawTarget
        let expandedTarget: String
        if effectiveTarget == "~" || effectiveTarget.hasPrefix("~/") {
            let homeOut = await executeCommandOnVPS("printf '%s' \"$HOME\"").trimmingCharacters(in: .whitespacesAndNewlines)
            if effectiveTarget == "~" {
                expandedTarget = homeOut.isEmpty ? currentRemoteDirectory : homeOut
            } else {
                let suffix = String(effectiveTarget.dropFirst(2))
                expandedTarget = (homeOut.isEmpty ? currentRemoteDirectory : homeOut) + "/" + suffix
            }
        } else {
            expandedTarget = effectiveTarget
        }

        let resolved = (try? await sftp.getRealPath(atPath: expandedTarget)) ?? expandedTarget
        guard stillCurrent() else { return nil }
        let canonicalRemote = Self.normalizedCanonDir(resolved)

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let profileSlug = Self.sanitizeSlug("\(profile.username)-\(profile.host)-\(profile.port)")
        let remoteFolderName = canonicalRemote == "/" ? "root" : (canonicalRemote as NSString).lastPathComponent
        let safeFolder = Self.sanitizeSlug(remoteFolderName)
        let pathHash = SHA256.hash(data: Data(canonicalRemote.utf8))
            .prefix(4)
            .map { String(format: "%02x", $0) }
            .joined()
        let profileMountDir = docs
            .appendingPathComponent("_RemoteVPS", isDirectory: true)
            .appendingPathComponent(profileSlug, isDirectory: true)
        let legacyMountRoot = profileMountDir.appendingPathComponent(safeFolder, isDirectory: true)
        let hashedMountRoot = profileMountDir.appendingPathComponent("\(safeFolder)-\(pathHash)", isDirectory: true)
        let legacyCanon = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(legacyMountRoot))
        let localMountRoot: URL
        if FileManager.default.fileExists(atPath: legacyMountRoot.path),
           directoryBindings.contains(where: { $0.localCanonicalPath == legacyCanon && $0.profileID == profile.id && $0.remotePath == canonicalRemote }) {
            localMountRoot = legacyMountRoot
        } else {
            localMountRoot = hashedMountRoot
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: localMountRoot.path) {
            let canonicalLocal = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(localMountRoot))
            guard directoryBindings.contains(where: { $0.localCanonicalPath == canonicalLocal && $0.profileID == profile.id && $0.remotePath == canonicalRemote }) else {
                statusMessage = "Cache local đã tồn tại nhưng không khớp project/VPS. Giữ nguyên file; đổi tên thư mục cache trước khi tải mới."
                return nil
            }
            // Reopening a project must not delete offline edits or pending SFTP writes.
            workspace.switchWorkspaceFolder(to: localMountRoot)
            currentRemoteDirectory = canonicalRemote
            refreshActiveMountedStatus(for: localMountRoot)
            if ptyStdinWriter != nil { sendPTYCommand("cd \(Self.shellQuote(canonicalRemote))") }
            statusMessage = "Đã mở cache local của \(canonicalRemote); giữ nguyên thay đổi offline, không tải đè. Git/SFTP dùng để đồng bộ nội dung mới."
            return localMountRoot
        }
        let mountParent = localMountRoot.deletingLastPathComponent()
        let stagingDir = mountParent.appendingPathComponent(".3012-mount-\(UUID().uuidString)", isDirectory: true)
        var didCommitStaging = false
        defer {
            if !didCommitStaging {
                try? fm.removeItem(at: stagingDir)
            }
        }
        do {
            try fm.createDirectory(at: mountParent, withIntermediateDirectories: true)
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            statusMessage = "Không tạo được thư mục gắn VPS: \(error.localizedDescription)"
            return nil
        }

        let skippedDirs: Set<String> = [
            ".theos", ".git", "node_modules", ".build", "build", "DerivedData",
            "Packages", "packages", "obj", ".cache", "__pycache__", "venv", ".venv", "dist", "target"
        ]
        let skippedExts: Set<String> = [
            "o", "dylib", "deb", "ipa", "a", "so", "tbd", "bdic", "zip",
            "tar", "gz", "xz", "png", "jpg", "jpeg", "gif", "webp", "pdf",
            "sqlite", "db", "bin", "exe", "pyc", "class", "jar"
        ]
        let maxFiles = 450
        let maxDepth = 7
        let maxBytesPerFile: UInt64 = 768 * 1024

        var downloadedCount = 0
        var stagedFileBindings: [(relativePath: String, remotePath: String)] = []
        var queue: [(remoteDir: String, localDir: URL, relPrefix: String, depth: Int)] = [(canonicalRemote, stagingDir, "", 0)]
        var qIndex = 0

        while qIndex < queue.count && downloadedCount < maxFiles {
            guard stillCurrent() else { return nil }
            let item = queue[qIndex]
            qIndex += 1
            guard let packets = try? await sftp.listDirectory(atPath: item.remoteDir) else { continue }
            guard stillCurrent() else { return nil }

            for packet in packets {
                for comp in packet.components {
                    let fname = comp.filename
                    guard fname != "." && fname != ".." && !fname.contains("/") && !fname.contains("\\") else { continue }

                    let isDir: Bool
                    let isRegularFile: Bool
                    if let perms = comp.attributes.permissions, (perms & 0o170000) != 0 {
                        let modeType = perms & 0o170000
                        isDir = (modeType == 0o040000)
                        isRegularFile = (modeType == 0o100000)
                    } else {
                        isDir = comp.longname.hasPrefix("d")
                        isRegularFile = comp.longname.hasPrefix("-")
                    }
                    guard isDir || isRegularFile else { continue }

                    let childRemote = item.remoteDir == "/" ? "/\(fname)" : "\(item.remoteDir)/\(fname)"
                    let childLocal = item.localDir.appendingPathComponent(fname, isDirectory: isDir)
                    let childRel = item.relPrefix.isEmpty ? fname : "\(item.relPrefix)/\(fname)"

                    if isDir {
                        guard !skippedDirs.contains(fname), item.depth < maxDepth else { continue }
                        try? fm.createDirectory(at: childLocal, withIntermediateDirectories: true)
                        queue.append((childRemote, childLocal, childRel, item.depth + 1))
                    } else {
                        guard downloadedCount < maxFiles else { break }
                        let ext = (fname as NSString).pathExtension.lowercased()
                        guard !skippedExts.contains(ext) else { continue }
                        if let fileSize = comp.attributes.size, fileSize > maxBytesPerFile { continue }

                        let fileData = try? await sftp.withFile(filePath: childRemote, flags: .read) { file in
                            try await Self.readBoundedSFTPFile(file, maxBytes: Int(maxBytesPerFile))
                        }
                        guard stillCurrent() else { return nil }
                        if let data = fileData {
                            guard UInt64(data.count) <= maxBytesPerFile else { continue }
                            if data.prefix(2048).contains(0) { continue }
                            do {
                                try fm.createDirectory(at: childLocal.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try data.write(to: childLocal, options: .atomic)
                                stagedFileBindings.append((relativePath: childRel, remotePath: childRemote))
                                downloadedCount += 1
                            } catch {
                                continue
                            }
                        }
                    }
                }
            }
        }

        guard stillCurrent(), workspace.saveAllTabs() else { return nil }
        guard !fm.fileExists(atPath: localMountRoot.path) else {
            statusMessage = "Cache local đã tồn tại trước khi hoàn tất tải. Hủy gắn để tránh ghi đè."
            return nil
        }
        do {
            try fm.moveItem(at: stagingDir, to: localMountRoot)
            didCommitStaging = true
        } catch {
            statusMessage = "Không thể hoàn tất gắn thư mục VPS: \(error.localizedDescription)"
            return nil
        }

        let mountPrefix = WorkspaceManager.canonicalPath(localMountRoot) + "/"
        for key in Array(remoteFileBindings.keys) {
            if WorkspaceManager.canonicalPath(key).hasPrefix(mountPrefix) {
                remoteFileBindings.removeValue(forKey: key)
            }
        }
        for binding in stagedFileBindings {
            let finalLocalURL = localMountRoot.appendingPathComponent(binding.relativePath).standardizedFileURL
            remoteFileBindings[finalLocalURL] = binding.remotePath
        }

        let localCanon = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(localMountRoot))
        directoryBindings.removeAll { $0.localCanonicalPath == localCanon }
        directoryBindings.append(RemoteDirectoryBindingRecord(
            localCanonicalPath: localCanon,
            remotePath: canonicalRemote,
            profileID: profile.id
        ))
        persistDirectoryBindings()

        currentRemoteDirectory = canonicalRemote
        await refreshRemoteDirectory(at: canonicalRemote)
        guard stillCurrent() else { return nil }
        workspace.switchWorkspaceFolder(to: localMountRoot)
        refreshActiveMountedStatus(for: localMountRoot)
        if ptyStdinWriter != nil {
            sendPTYCommand("cd \(Self.shellQuote(canonicalRemote))")
        }
        statusMessage = "Đã mở dự án VPS: \(canonicalRemote) (\(downloadedCount) file nguồn, 0 upload khi make)"
        return localMountRoot
    }

    private nonisolated static func isSafeSingleRemoteComponent(_ name: String) -> Bool {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("\0") else {
            return false
        }
        return true
    }

    public func createRemoteFile(named name: String) async -> URL? {
        guard let sftp = sftpClient else { return nil }
        let gen = connectGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSafeSingleRemoteComponent(trimmed) else {
            statusMessage = "Tên file SFTP không hợp lệ (chỉ cho phép tên đơn, không chứa '/', '\\', hoặc '..')."
            return nil
        }
        let remotePath = currentRemoteDirectory == "/" ? "/\(trimmed)" : "\(currentRemoteDirectory)/\(trimmed)"
        let template = CodeLanguage.detect(from: URL(fileURLWithPath: trimmed)).starterTemplate
        do {
            var buf = ByteBufferAllocator().buffer(capacity: template.utf8.count)
            buf.writeString(template)
            let finalBuf = buf
            try await sftp.withFile(filePath: remotePath, flags: [.write, .create, .truncate]) { file in
                try await file.write(finalBuf)
            }
            guard self.connectGeneration == gen else { return nil }
            await refreshRemoteDirectory()
            guard self.connectGeneration == gen else { return nil }
            return await downloadRemoteFileToLocalCache(remotePath: remotePath)
        } catch {
            if self.connectGeneration == gen {
                statusMessage = "Lỗi tạo file SFTP: \(error.localizedDescription)"
            }
            return nil
        }
    }

    public func createRemoteFolder(named name: String) async {
        guard let sftp = sftpClient else { return }
        let gen = connectGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSafeSingleRemoteComponent(trimmed) else {
            statusMessage = "Tên thư mục SFTP không hợp lệ (chỉ cho phép tên đơn, không chứa '/', '\\', hoặc '..')."
            return
        }
        let remotePath = currentRemoteDirectory == "/" ? "/\(trimmed)" : "\(currentRemoteDirectory)/\(trimmed)"
        do {
            try await sftp.createDirectory(atPath: remotePath)
            guard self.connectGeneration == gen else { return }
            await refreshRemoteDirectory()
        } catch {
            if self.connectGeneration == gen {
                statusMessage = "Lỗi tạo thư mục SFTP: \(error.localizedDescription)"
            }
        }
    }

    public func deleteRemoteItem(_ item: SFTPRemoteItem) async {
        guard let sftp = sftpClient else { return }
        let gen = connectGeneration
        do {
            if item.isDirectory {
                try await sftp.rmdir(at: item.fullPath)
            } else {
                try await sftp.remove(at: item.fullPath)
            }
            guard self.connectGeneration == gen else { return }
            await refreshRemoteDirectory()
        } catch {
            if self.connectGeneration == gen {
                statusMessage = "Lỗi xóa trên VPS: \(error.localizedDescription)"
            }
        }
    }

    public func uploadDataViaSFTP(data: Data, remotePath: String) async throws {
        guard let sftp = sftpClient else {
            throw NSError(domain: "SSHWorkspaceService", code: 503, userInfo: [NSLocalizedDescriptionKey: "Chưa kết nối SFTP tới VPS."])
        }
        var buf = ByteBufferAllocator().buffer(capacity: data.count)
        buf.writeBytes(data)
        let finalBuf = buf
        try await sftp.withFile(filePath: remotePath, flags: [.write, .create, .truncate]) { file in
            try await file.write(finalBuf)
        }
    }

    public func downloadDataViaSFTP(remotePath: String, maxBytes: Int = 128 * 1024 * 1024) async throws -> Data {
        guard let sftp = sftpClient else {
            throw NSError(domain: "SSHWorkspaceService", code: 503, userInfo: [NSLocalizedDescriptionKey: "Chưa kết nối SFTP tới VPS."])
        }
        return try await sftp.withFile(filePath: remotePath, flags: .read) { file in
            try await Self.readBoundedSFTPFile(file, maxBytes: maxBytes)
        }
    }

    // MARK: - Remote Command & Zero-Config VPS Code Runner
    public var connectionEpoch: UInt64 { connectGeneration }

    public func executeAgentCommand(_ command: String, timeoutSeconds: Int = 120) async throws -> (exitCode: Int, output: String) {
        guard let client = sshClient else { throw ProjectAgentFailure.recovery("SSH is disconnected") }
        let generation = connectGeneration
        let marker = "__3012_SSH_" + UUID().uuidString + ":"
        let wrapped = "(\n\(command)\n)\n_3012_status=$?\nprintf '\\n\(marker)%s\\n' \"$_3012_status\""
        let buffer = try await executeSSHExecWithTimeout(
            client: client,
            wrappedScript: wrapped,
            maxResponseSize: 256 * 1024,
            timeoutSeconds: timeoutSeconds
        )
        guard generation == connectGeneration else { throw ProjectAgentFailure.recovery("SSH connection changed") }
        let (code, output) = try AgentTestScript.parse(String(buffer: buffer), marker: marker)
        return (code, output)
    }

    private enum SSHCommandExecutionError: LocalizedError {
        case timedOut(seconds: Int)
        case responseTooLarge(maxBytes: Int)

        var errorDescription: String? {
            switch self {
            case .timedOut(let seconds):
                return L10n.tr(
                    "Lệnh SSH vượt quá thời gian chờ (\(seconds)s).",
                    "SSH command timed out after \(seconds)s."
                )
            case .responseTooLarge(let maxBytes):
                return L10n.tr(
                    "Kết quả lệnh SSH vượt giới hạn \(maxBytes / (1024 * 1024)) MiB.",
                    "SSH command output exceeded \(maxBytes / (1024 * 1024)) MiB limit."
                )
            }
        }
    }

    private func executeSSHExecWithTimeout(
        client: SSHClient,
        wrappedScript: String,
        stdinData: Data? = nil,
        maxResponseSize: Int = 4 * 1024 * 1024,
        timeoutSeconds: Int
    ) async throws -> ByteBuffer {
        let clampedTimeout = max(1, timeoutSeconds)
        var data = ByteBuffer()
        try await client.withExec("sh -c " + Self.shellQuote(wrappedScript)) { input, outbound in
            let stdinWriteTask: Task<Void, Never>?
            if let stdinData, !stdinData.isEmpty {
                stdinWriteTask = Task {
                    let chunkSize = 16 * 1024
                    let baseIndex = stdinData.startIndex
                    var offset = 0
                    while offset < stdinData.count && !Task.isCancelled {
                        let end = min(offset + chunkSize, stdinData.count)
                        var chunkBuf = ByteBufferAllocator().buffer(capacity: end - offset)
                        chunkBuf.writeBytes(stdinData[(baseIndex + offset)..<(baseIndex + end)])
                        do {
                            try await outbound.write(chunkBuf)
                        } catch {
                            break
                        }
                        offset = end
                    }
                }
            } else {
                stdinWriteTask = nil
            }
            defer { stdinWriteTask?.cancel() }
            data = try await withThrowingTaskGroup(of: ByteBuffer.self) { group in
                group.addTask {
                    var buffer = ByteBuffer()
                    for try await part in input {
                        try Task.checkCancellation()
                        switch part {
                        case .stdout(let bytes), .stderr(let bytes):
                            guard buffer.readableBytes + bytes.readableBytes <= maxResponseSize else {
                                throw SSHCommandExecutionError.responseTooLarge(maxBytes: maxResponseSize)
                            }
                            buffer.writeImmutableBuffer(bytes)
                        }
                    }
                    try Task.checkCancellation()
                    return buffer
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(clampedTimeout) * 1_000_000_000)
                    throw SSHCommandExecutionError.timedOut(seconds: clampedTimeout)
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw CancellationError() }
                return result
            }
        }
        return data
    }

    public func executeCommandOnVPSWithStdin(
        _ command: String,
        stdinData: Data,
        in directory: String? = nil,
        timeoutSeconds: TimeInterval = 30
    ) async -> (output: String, exitCode: Int) {
        guard let client = sshClient else {
            return ("Chưa kết nối SSH tới VPS.", 1)
        }
        let bodyCommand: String
        if let directory, !directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bodyCommand = "cd \(Self.shellQuote(directory)) && (\n\(command)\n)"
        } else {
            bodyCommand = command
        }
        let marker = "__3012_EXIT_\(UUID().uuidString.replacingOccurrences(of: "-", with: "")):"
        let wrapped = "(\n\(bodyCommand)\n); printf '\\n\(marker)%d__' $?"
        let safeTimeout = timeoutSeconds.isFinite ? min(max(timeoutSeconds, 1.0), 3600.0) : 30.0
        let clampedSeconds = max(1, Int(ceil(safeTimeout)))
        do {
            let buffer = try await executeSSHExecWithTimeout(
                client: client,
                wrappedScript: wrapped,
                stdinData: stdinData,
                maxResponseSize: 4 * 1024 * 1024,
                timeoutSeconds: clampedSeconds
            )
            let raw = String(buffer: buffer)
            guard let markerRange = raw.range(of: marker, options: .backwards) else {
                return (raw, -1)
            }
            let body = String(raw[..<markerRange.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            let afterMarker = raw[markerRange.upperBound...]
            let codeStr = afterMarker.prefix { $0.isNumber || $0 == "-" }
            let exitCode = Int(codeStr) ?? -1
            return (body, exitCode)
        } catch let failed as SSHClient.CommandFailed {
            return ("[Process exited with code \(failed.exitCode)]", Int(failed.exitCode))
        } catch let execErr as SSHCommandExecutionError {
            switch execErr {
            case .timedOut:
                return ("[SSH Error] \(execErr.localizedDescription)", 124)
            case .responseTooLarge:
                return ("[SSH Error] \(execErr.localizedDescription)", 1)
            }
        } catch {
            return ("[SSH Error] \(error.localizedDescription)", 1)
        }
    }

    public func executeCommandOnVPS(_ command: String, timeoutSeconds: Int = 120) async -> String {
        guard let client = sshClient else {
            return "Chưa kết nối SSH tới VPS."
        }
        let marker = "__3012_EXIT_\(UUID().uuidString.replacingOccurrences(of: "-", with: "")):"
        let wrapped = "(\n\(command)\n); printf '\\n\(marker)%d__' $?"
        do {
            let buffer = try await executeSSHExecWithTimeout(
                client: client,
                wrappedScript: wrapped,
                maxResponseSize: 4 * 1024 * 1024,
                timeoutSeconds: timeoutSeconds
            )
            let raw = String(buffer: buffer)
            guard let markerRange = raw.range(of: marker, options: .backwards) else {
                return raw
            }
            let body = String(raw[..<markerRange.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            let afterMarker = raw[markerRange.upperBound...]
            let codeStr = afterMarker.prefix { $0.isNumber || $0 == "-" }
            let exitCode = Int(codeStr) ?? -1
            if exitCode == 0 {
                return body
            }
            if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "[Process exited with code \(exitCode)]"
            }
            return "\(body)\n[Process exited with code \(exitCode)]"
        } catch let failed as SSHClient.CommandFailed {
            return "[Process exited with code \(failed.exitCode)]"
        } catch {
            return "[SSH Error] \(error.localizedDescription)"
        }
    }

    public func executeCommandStdoutOnZeroExit(_ command: String) async -> String? {
        guard let client = sshClient else { return nil }
        do {
            let buffer = try await client.executeCommand(command, maxResponseSize: 4 * 1024 * 1024, mergeStreams: false, inShell: true)
            return String(buffer: buffer)
        } catch {
            return nil
        }
    }

    public nonisolated static func shellQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private nonisolated static func sanitizeSlug(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : Character("-") }
        let collapsed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return collapsed.isEmpty ? "project" : String(collapsed.prefix(48))
    }

    private nonisolated static func normalizedCanonDir(_ raw: String) -> String {
        var s = raw
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    private func shellSingleQuote(_ raw: String) -> String {
        Self.shellQuote(raw)
    }

    /// Runs `git` on the connected SSH VPS with an ephemeral 0700 `GIT_ASKPASS` script fed via stdin and deleted cleanly via `trap`.
    public func executeGitCommandOnVPS(_ gitArgs: [String], in remoteDir: String, githubToken: String? = nil, timeoutSeconds: Int = 120) async -> (exitCode: Int, output: String) {
        guard let client = sshClient else {
            return (1, "Chưa kết nối SSH tới VPS.")
        }
        let dirEsc = shellSingleQuote(remoteDir)
        let argsJoined = gitArgs.map { shellSingleQuote($0) }.joined(separator: " ")
        let cleanToken = (githubToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if !cleanToken.isEmpty {
            let safeTokenLine = cleanToken
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            let script = """
            IFS= read -r _3012_GH_TOK || _3012_GH_TOK=""
            ASKPASS=""
            trap 'rm -f "$ASKPASS"' EXIT INT TERM HUP
            ASKPASS=$(mktemp /tmp/.3012_askpass_XXXXXX) && chmod 700 "$ASKPASS" && cat << 'EOF_3012_ASKPASS' > "$ASKPASS"
            #!/bin/sh
            case "$1" in
            *Username*|*username*) printf '%s\\n' "x-access-token" ;;
            *) printf '%s\\n' "$_3012_GH_TOK" ;;
            esac
            EOF_3012_ASKPASS
            rc=$?
            if [ "$rc" -eq 0 ]; then
                (cd \(dirEsc) && _3012_GH_TOK="$_3012_GH_TOK" GIT_ASKPASS="$ASKPASS" GIT_TERMINAL_PROMPT=0 git -c credential.helper= \(argsJoined) </dev/null)
                rc=$?
            fi
            unset _3012_GH_TOK
            rm -f "$ASKPASS"
            (exit "$rc")
            """
            let res = await executeCommandOnVPSWithStdin(
                script,
                stdinData: Data((safeTokenLine + "\n").utf8),
                in: nil,
                timeoutSeconds: TimeInterval(timeoutSeconds)
            )
            return (res.exitCode, res.output)
        }

        let script = "cd \(dirEsc) && GIT_TERMINAL_PROMPT=0 git \(argsJoined)"
        let marker = "__3012_EXIT_\(UUID().uuidString.replacingOccurrences(of: "-", with: "")):"
        let wrapped = "(\n\(script)\n); printf '\\n\(marker)%d__' $?"
        do {
            let buffer = try await executeSSHExecWithTimeout(
                client: client,
                wrappedScript: wrapped,
                maxResponseSize: 4 * 1024 * 1024,
                timeoutSeconds: timeoutSeconds
            )
            let raw = String(buffer: buffer)
            guard let markerRange = raw.range(of: marker, options: .backwards) else {
                return (-1, raw)
            }
            let body = String(raw[..<markerRange.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            let afterMarker = raw[markerRange.upperBound...]
            let codeStr = afterMarker.prefix { $0.isNumber || $0 == "-" }
            let exitCode = Int(codeStr) ?? -1
            return (exitCode, body)
        } catch let failed as SSHClient.CommandFailed {
            return (Int(failed.exitCode), "[Process exited with code \(failed.exitCode)]")
        } catch let execErr as SSHCommandExecutionError {
            switch execErr {
            case .timedOut:
                return (124, "[SSH Error] \(execErr.localizedDescription)")
            case .responseTooLarge:
                return (1, "[SSH Error] \(execErr.localizedDescription)")
            }
        } catch {
            return (1, "[SSH Error] \(error.localizedDescription)")
        }
    }

    /// All executable languages receive the same bounded saved project snapshot.
    /// A real exit code is returned; stderr text is not a substitute for process status.
    private func executeRunCommand(_ command: String) async throws -> (exitCode: Int, output: String) {
        guard let client = sshClient else { throw ProjectAgentFailure.recovery("SSH is disconnected") }
        let epoch = connectionEpoch
        let marker = "__3012_CTL_" + UUID().uuidString + ":"
        let wrapped = "(\n\(command)\n)\nrc=$?; printf '\\n\(marker)%s\\n' \"$rc\""
        var data = ByteBuffer()
        // Short control commands use their own exec channel. Cancelling the stream closes
        // that channel; it never sends Ctrl-C to an unrelated interactive terminal.
        try await client.withExec("sh -c " + AgentTestScript.quote(wrapped)) { input, _ in
            data = try await withThrowingTaskGroup(of: ByteBuffer.self) { group in
                group.addTask {
                    var buffer = ByteBuffer()
                    for try await part in input {
                        try Task.checkCancellation()
                        switch part {
                        case .stdout(let bytes), .stderr(let bytes):
                            guard buffer.readableBytes + bytes.readableBytes <= 2 * 1024 * 1024 else {
                                throw ProjectAgentFailure.recovery("Run control response too large")
                            }
                            buffer.writeImmutableBuffer(bytes)
                        }
                    }
                    try Task.checkCancellation()
                    return buffer
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: 8_000_000_000)
                    throw ProjectAgentFailure.recovery("Run control SSH response timed out")
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw CancellationError() }
                return result
            }
        }
        guard epoch == connectionEpoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
        let (code, output) = try AgentTestScript.parse(String(buffer: data), marker: marker)
        return (code, output)
    }

    public func executeProjectSnapshot(code: String, language: CodeLanguage, root: URL?, entry: String,
                                       stdin: String) async -> (output: String, exitCode: Int) {
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("3012-run-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: snapshot) }
        let epoch = connectionEpoch
        let profileID = connectedProfile?.id
        var remote: String?
        var launched = false
        do {
            try Task.checkCancellation()
            if let profileID, let previous = pendingForegroundRuns[profileID] {
                let existsCheck = try? await executeRunCommand("[ -d " + AgentTestScript.quote(previous) + " ] && echo PRESENT || echo GONE")
                if let existsCheck, existsCheck.exitCode == 0,
                   existsCheck.output.trimmingCharacters(in: .whitespacesAndNewlines) == "GONE" {
                    pendingForegroundRuns[profileID] = nil
                } else {
                    let reply = try await executeRunCommand(RemoteRunProtocol.poll(previous, cancel: true))
                    guard reply.exitCode == 0, try RemoteRunProtocol.status(reply.output).state == "finished" else {
                        throw ProjectAgentFailure.recovery("Previous VPS run has not acknowledged Stop. Retry after reconnect/cleanup or clear the lock in Connections Hub; no new program was started.")
                    }
                    _ = try? await executeRunCommand("rm -rf -- " + AgentTestScript.quote(previous))
                    pendingForegroundRuns[profileID] = nil
                }
            }
            let plan = try RuntimeRunPlan.make(language: language.rawValue, entry: entry, code: code)
            guard let worker = Bundle.main.url(forResource: "run_supervisor", withExtension: "py") else {
                throw ProjectAgentFailure.recovery("Run supervisor resource is missing")
            }
            let files: [String]
            if let root {
                files = try await Task.detached(priority: .utility) { try AgentTestSnapshot.create(root: root, destination: snapshot) }.value
            } else {
                try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
                files = [entry]
            }
            try Task.checkCancellation()
            let target = try ProjectFileAccess.target(entry, root: snapshot)
            if root != nil, !files.contains(entry) { throw ProjectAgentFailure.invalidPath(entry) }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try code.write(to: target, atomically: true, encoding: .utf8)
            guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            let created = try await executeRunCommand("umask 077; command -v python3 >/dev/null && mktemp -d /tmp/3012-run.XXXXXXXXXX")
            let directory = created.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard created.exitCode == 0, directory.range(of: #"^/tmp/3012-run\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil else {
                throw ProjectAgentFailure.recovery("Python 3.8+ is required for the VPS Run supervisor.")
            }
            remote = directory
            try Task.checkCancellation()
            let project = directory + "/project"
            let made = try await executeRunCommand("mkdir -p -- " + AgentTestScript.quote(project))
            guard made.exitCode == 0 else { throw ProjectAgentFailure.recovery(made.output) }
            var uploadedViaTar = false
            if files.count > 3 {
                if let tarData = try? await Task.detached(priority: .utility, operation: {
                    try SnapshotTarArchive.build(root: snapshot, files: files)
                }).value {
                    try Task.checkCancellation()
                    guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    let remoteTar = directory + "/snapshot.tar"
                    try await uploadDataViaSFTP(data: tarData, remotePath: remoteTar)
                    let extracted = try await executeRunCommand(SnapshotTarArchive.remoteExtractCommand(tarPath: remoteTar, destDir: project))
                    if extracted.exitCode == 0 {
                        uploadedViaTar = true
                    }
                }
            }
            if !uploadedViaTar {
                for relative in files {
                    try Task.checkCancellation()
                    guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    let parent = (relative as NSString).deletingLastPathComponent
                    if !parent.isEmpty {
                        let made = try await executeRunCommand("mkdir -p -- " + AgentTestScript.quote(project + "/" + parent))
                        guard made.exitCode == 0 else { throw ProjectAgentFailure.recovery(made.output) }
                    }
                    let file = try ProjectFileAccess.target(relative, root: snapshot)
                    let data = try await Task.detached(priority: .utility) { try Data(contentsOf: file) }.value
                    try Task.checkCancellation()
                    guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    try await uploadDataViaSFTP(data: data, remotePath: project + "/" + relative)
                    if let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber, mode.intValue & 0o100 != 0 {
                        let chmod = try await executeRunCommand("chmod u+x -- " + AgentTestScript.quote(project + "/" + relative))
                        guard chmod.exitCode == 0 else { throw ProjectAgentFailure.recovery(chmod.output) }
                    }
                }
            }
            for (name, data) in [("supervisor.py", try Data(contentsOf: worker)),
                                  ("request.json", try RemoteRunProtocol.request(command: plan.command)),
                                  ("stdin", Data(stdin.utf8))] {
                try Task.checkCancellation()
                guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                try await uploadDataViaSFTP(data: data, remotePath: directory + "/" + name)
            }
            try Task.checkCancellation()
            guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            // Mark before launch: an uncertain SSH response may still have started the worker.
            launched = true
            if let profileID { pendingForegroundRuns[profileID] = directory }
            let started = try await executeRunCommand(RemoteRunProtocol.launch(directory))
            guard started.exitCode == 0 else { throw ProjectAgentFailure.recovery(started.output) }
            let controlDeadline = Date().addingTimeInterval(135)
            while true {
                try Task.checkCancellation()
                guard Date() < controlDeadline else { throw ProjectAgentFailure.recovery("Supervisor did not acknowledge completion before the control deadline") }
                guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                let reply = try await executeRunCommand(RemoteRunProtocol.poll(directory))
                guard reply.exitCode == 0 else { throw ProjectAgentFailure.recovery(reply.output) }
                let status = try RemoteRunProtocol.status(reply.output)
                if status.state == "finished" {
                    if let profileID { pendingForegroundRuns[profileID] = nil }
                    _ = try? await executeRunCommand("rm -rf -- " + AgentTestScript.quote(directory))
                    let code = status.exitCode ?? 1
                    let note = status.reason == "timeout" ? "\n[Timeout — processes terminated]" : ""
                    return ((status.output ?? "") + note + (code == 0 ? "" : "\n[Exit code: \(code)]"), code)
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        } catch {
            let cancelled = Task.isCancelled
            let cleanupRemote = remote
            let wasLaunched = launched
            // Unstructured cleanup is intentionally not cancelled with the caller's task.
            let acknowledged = await Task { @MainActor () -> Bool in
                guard let remote = cleanupRemote, self.connectionEpoch == epoch else { return false }
                if wasLaunched {
                    let until = Date().addingTimeInterval(8)
                    repeat {
                        guard self.connectionEpoch == epoch else { return false }
                        guard let reply = try? await self.executeRunCommand(RemoteRunProtocol.poll(remote, cancel: true)),
                              reply.exitCode == 0, let status = try? RemoteRunProtocol.status(reply.output) else { return false }
                        if status.state == "finished" {
                            if let profileID { self.pendingForegroundRuns[profileID] = nil }
                            _ = try? await self.executeRunCommand("rm -rf -- " + AgentTestScript.quote(remote))
                            return true
                        }
                        try? await Task.sleep(nanoseconds: 150_000_000)
                    } while Date() < until
                    return false
                }
                _ = try? await self.executeRunCommand("rm -rf -- " + AgentTestScript.quote(remote))
                return true
            }.value
            if cancelled {
                return (acknowledged || remote == nil ? "[Stopped — no run processes remain]" : "[Stop unconfirmed — SSH unavailable. Supervisor stops on lease expiry (20s) or execution deadline (120s).]", 130)
            }
            return ("[Runtime Error] \(error.localizedDescription)" + (launched && !acknowledged ? "\nRemote cleanup unconfirmed; supervisor lease/deadline remains active." : ""), 1)
        }
    }

    public func provisionVPSToolchain() async -> String {
        guard sshClient != nil else { return "Chưa kết nối SSH tới VPS." }
        isInstallingCompiler = true
        defer { isInstallingCompiler = false }
        let script = """
        if command -v apt-get >/dev/null 2>&1; then
          DEBIAN_FRONTEND=noninteractive sudo -n apt-get update && DEBIAN_FRONTEND=noninteractive sudo -n apt-get install -y build-essential gcc g++ gdb clang clangd cmake python3 python3-pip python3-venv nodejs npm git ripgrep || (apt-get update && apt-get install -y build-essential gcc g++ gdb clang clangd cmake python3 python3-pip python3-venv nodejs npm git ripgrep)
        elif command -v apk >/dev/null 2>&1; then
          apk add --no-cache build-base clang python3 py3-pip py3-virtualenv coreutils nodejs npm git ripgrep
        fi
        echo "[OK] Installed versions:"
        g++ --version | head -n 1 || true
        python3 --version || true
        node --version || true
        """
        return await executeCommandOnVPS(script, timeoutSeconds: 300)
    }

    public func provisionTheosOnVPS() async -> String {
        guard sshClient != nil else { return "Chưa kết nối SSH tới VPS." }
        isProvisioningTheos = true
        defer { isProvisioningTheos = false }

        let script = """
        set -e
        if [ -z "$THEOS" ]; then
          for _p in "$HOME/theos" "/opt/theos" "/var/theos" "/usr/local/theos"; do
            if [ -d "$_p/makefiles" ]; then export THEOS="$_p"; break; fi
          done
        fi
        if [ -z "$THEOS" ]; then export THEOS="$HOME/theos"; fi
        echo "[3012] THEOS target: $THEOS"

        if command -v apt-get >/dev/null 2>&1; then
          SUDO=""
          if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then SUDO="sudo -n"; fi
          DEBIAN_FRONTEND=noninteractive $SUDO apt-get update -qq || true
          DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y -qq git curl make clang ldid fakeroot dpkg xz-utils perl unzip zip || true
        elif command -v apk >/dev/null 2>&1; then
          apk add --no-cache git curl make clang ldid fakeroot dpkg xz perl unzip zip || true
        fi

        if [ ! -d "$THEOS/makefiles" ]; then
          echo "[3012] Dang tai Theos ve $THEOS..."
          git clone --recursive --depth=1 https://github.com/theos/theos.git "$THEOS"
        fi

        mkdir -p "$THEOS/sdks"
        if ! ls -d "$THEOS/sdks/"*.sdk >/dev/null 2>&1; then
          echo "[3012] Dang tai iOS SDK vao $THEOS/sdks..."
          rm -rf /tmp/_3012_theos_sdks
          if git clone --depth=1 https://github.com/theos/sdks.git /tmp/_3012_theos_sdks; then
            find /tmp/_3012_theos_sdks -maxdepth 2 -name "*.sdk.tar.xz" -exec tar -xJf {} -C "$THEOS/sdks" \\; 2>/dev/null || true
            find /tmp/_3012_theos_sdks -maxdepth 2 -type d -name "*.sdk" -exec cp -r {} "$THEOS/sdks/" \\; 2>/dev/null || true
            rm -rf /tmp/_3012_theos_sdks
          fi
        fi

        for prof in "$HOME/.bashrc" "$HOME/.profile"; do
          touch "$prof" 2>/dev/null || true
          if ! grep -q "export THEOS=" "$prof" 2>/dev/null; then
            printf '\\nexport THEOS="%s"\\n' "$THEOS" >> "$prof"
          fi
        done

        echo "[OK] THEOS=$THEOS"
        ls -d "$THEOS/sdks/"*.sdk 2>/dev/null | head -n 6 || echo "[!] Chua tim thay .sdk trong $THEOS/sdks"
        command -v make clang ldid dpkg || true
        """
        let output = await executeCommandOnVPS(script, timeoutSeconds: 300)
        statusMessage = output.contains("[OK] THEOS=") ? "Đã cài xong Theos + iOS SDK trên VPS" : "Kiểm tra nhật ký cài Theos trên VPS"
        return output
    }

    // MARK: - Interactive SSH PTY for SwiftTerm
    public func startInteractivePTYShell(cols: Int = 80, rows: Int = 24) {
        guard let client = sshClient else { return }
        runtimeHandles.cancelAndClearPTYHandles(includeMainTask: true)
        ptyStdinWriter = nil
        isPTYReady = false
        ptyRecentTail = ""
        ptyGeneration &+= 1
        let ptyGen = ptyGeneration
        let gen = connectGeneration

        ptyTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.connectGeneration == gen, self.ptyGeneration == ptyGen {
                    self.runtimeHandles.cancelAndClearPTYHandles(includeMainTask: false)
                    self.ptyStdinWriter = nil
                    self.isPTYReady = false
                    self.ptyTask = nil
                }
            }
            let ptyReq = SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true,
                term: "xterm-256color",
                terminalCharacterWidth: max(cols, 40),
                terminalRowHeight: max(rows, 12),
                terminalPixelWidth: 0,
                terminalPixelHeight: 0,
                terminalModes: SSHTerminalModes([:])
            )
            do {
                try await client.withPTY(ptyReq) { inbound, outbound in
                    var capturedContinuation: AsyncStream<ByteBuffer>.Continuation?
                    let writeStream = AsyncStream<ByteBuffer>(bufferingPolicy: .unbounded) { continuation in
                        capturedContinuation = continuation
                    }
                    guard let writeCont = capturedContinuation else { return }
                    let writerTask = Task {
                        for await buf in writeStream {
                            if Task.isCancelled { break }
                            do {
                                try await outbound.write(buf)
                            } catch {
                                break
                            }
                        }
                    }
                    defer {
                        writeCont.finish()
                        writerTask.cancel()
                    }
                    let isActivePTY = await MainActor.run { () -> Bool in
                        guard let self, self.connectGeneration == gen, self.ptyGeneration == ptyGen else {
                            writeCont.finish()
                            writerTask.cancel()
                            return false
                        }
                        self.ptyStdinWriter = outbound
                        self.ptyWriteContinuation = writeCont
                        self.ptyWriterTask = writerTask
                        self.isPTYReady = true
                        let queued = self.pendingPTYCommands
                        self.pendingPTYCommands.removeAll()
                        for cmd in queued {
                            self.sendPTYCommand(cmd)
                        }
                        return true
                    }
                    guard isActivePTY else { return }
                    for try await chunk in inbound {
                        switch chunk {
                        case .stdout(let buf), .stderr(let buf):
                            let bytes = Array(buf.readableBytesView)
                            await MainActor.run {
                                guard let self, self.connectGeneration == gen, self.ptyGeneration == ptyGen else { return }
                                self.ptyScrollbackBuffer.append(contentsOf: bytes)
                                if self.ptyScrollbackBuffer.count > 65_536 {
                                    self.ptyScrollbackBuffer.removeFirst(self.ptyScrollbackBuffer.count - 65_536)
                                }
                                self.onPTYOutput?(bytes)

                                let textChunk = String(decoding: bytes, as: UTF8.self)
                                self.ptyRecentTail.append(textChunk)
                                if self.ptyRecentTail.count > 256 {
                                    self.ptyRecentTail = String(self.ptyRecentTail.suffix(256))
                                }
                                if let code = self.extractMakeExitMarker(from: self.ptyRecentTail) {
                                    self.ptyRecentTail = ""
                                    self.onPTYMakeCompleted?(code)
                                }
                            }
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self, self.connectGeneration == gen, self.ptyGeneration == ptyGen else { return }
                    self.runtimeHandles.cancelAndClearPTYHandles(includeMainTask: false)
                    self.ptyStdinWriter = nil
                    self.isPTYReady = false
                    self.pendingPTYCommands.removeAll()
                    let notice = Array("\r\n[SSH PTY disconnected: \(error.localizedDescription)]\r\n".utf8)
                    self.ptyScrollbackBuffer.append(contentsOf: notice)
                    if self.ptyScrollbackBuffer.count > 65_536 {
                        self.ptyScrollbackBuffer.removeFirst(self.ptyScrollbackBuffer.count - 65_536)
                    }
                    self.onPTYOutput?(notice)
                }
            }
        }
    }

    private func extractMakeExitMarker(from tail: String) -> Int? {
        let prefix = "[3012-MAKE-EXIT:"
        guard let start = tail.range(of: prefix, options: .backwards) else { return nil }
        let after = tail[start.upperBound...]
        guard let endBracket = after.firstIndex(of: "]") else { return nil }
        let codeSlice = after[..<endBracket]
        guard !codeSlice.isEmpty, codeSlice.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        return Int(codeSlice)
    }

    public func sendPTYCommand(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return }
        if ptyWriteContinuation == nil {
            if pendingPTYCommands.count < 8 {
                pendingPTYCommands.append(trimmed)
            }
            if ptyTask == nil, sshClient != nil {
                startInteractivePTYShell()
            }
            return
        }
        sendPTYInput(Array((trimmed + "\n").utf8))
    }

    public func sendPTYInput(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, let continuation = ptyWriteContinuation else { return }
        var buf = ByteBufferAllocator().buffer(capacity: bytes.count)
        buf.writeBytes(bytes)
        continuation.yield(buf)
    }

    public func resizePTY(cols: Int, rows: Int) {
        guard let writer = ptyStdinWriter, cols > 10, rows > 4 else { return }
        Task {
            try? await writer.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
        }
    }

    // MARK: - SSH Local Port Forwarding (Expose VPS port on iPhone localhost -> Safari!)
    public func startLocalPortForward(localPort: UInt16, remoteHost: String = "127.0.0.1", remotePort: UInt16) {
        guard let client = sshClient else {
            statusMessage = "Hãy kết nối SSH trước khi bật Port Forwarding."
            return
        }
        guard localPort >= 1024 else {
            statusMessage = L10n.tr(
                "Cổng cục bộ phải từ 1024 đến 65535.",
                "Local port must be between 1024 and 65535."
            )
            return
        }
        guard remotePort > 0 else {
            statusMessage = L10n.tr(
                "Cổng đích VPS phải lớn hơn 0.",
                "Remote VPS port must be greater than 0."
            )
            return
        }
        if runtimeHandles.tunnelListener(forPort: localPort) != nil {
            stopLocalPortForward(localPort: localPort)
        }
        guard let nwPort = NWEndpoint.Port(rawValue: localPort) else { return }

        let queue = self.tunnelQueue
        let connStore = self.tunnelConnectionStore
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.acceptLocalOnly = true
            let listener = try NWListener(using: params, on: nwPort)

            listener.newConnectionHandler = { nwConn in
                connStore.add(nwConn, forPort: localPort)
                let startOnce = PortForwardOnceFlag()
                nwConn.stateUpdateHandler = { [weak nwConn] state in
                    guard let nwConn else { return }
                    switch state {
                    case .ready:
                        guard startOnce.claim() else { return }
                        Task {
                            do {
                                let originator = try SocketAddress(ipAddress: "127.0.0.1", port: Int(localPort))
                                let settings = SSHChannelType.DirectTCPIP(
                                    targetHost: remoteHost,
                                    targetPort: Int(remotePort),
                                    originatorAddress: originator
                                )
                                let sshChannel = try await client.createDirectTCPIPChannel(using: settings) { ch in
                                    ch.pipeline.addHandler(TunnelInboundBridgeHandler(nwConnection: nwConn))
                                }
                                Self.pumpNWConnectionToSSHChannel(nwConn: nwConn, sshChannel: sshChannel, queue: queue)
                            } catch {
                                nwConn.cancel()
                            }
                        }
                    case .failed, .cancelled:
                        nwConn.stateUpdateHandler = nil
                        connStore.remove(nwConn, forPort: localPort)
                    default:
                        break
                    }
                }
                nwConn.start(queue: queue)
            }

            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready:
                    Task { @MainActor [weak self, weak listener] in
                        guard let self, let listener, self.runtimeHandles.isCurrentTunnelListener(listener, forPort: localPort) else { return }
                        if !self.activeTunnels.contains(where: { $0.localPort == localPort }) {
                            self.activeTunnels.append(ActivePortTunnel(localPort: localPort, remoteHost: remoteHost, remotePort: remotePort))
                        }
                        let keepBgEnabled = UserDefaults.standard.object(forKey: "3012.keepServerBg") as? Bool ?? true
                        if keepBgEnabled {
                            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(true)
                        }
                        self.statusMessage = L10n.tr(
                            "Đã forward localhost:\(localPort) -> VPS \(remoteHost):\(remotePort)",
                            "Forwarded localhost:\(localPort) -> VPS \(remoteHost):\(remotePort)"
                        )
                    }
                case .waiting(let err):
                    if case .posix = err {
                        let message = err.localizedDescription
                        listener?.stateUpdateHandler = nil
                        listener?.newConnectionHandler = nil
                        listener?.cancel()
                        Task { @MainActor [weak self, weak listener] in
                            guard let self, let listener, self.runtimeHandles.removeTunnelListenerIfMatching(listener, forPort: localPort) else { return }
                            self.tunnelConnectionStore.cancelAll(forPort: localPort)
                            self.activeTunnels.removeAll { $0.localPort == localPort }
                            if self.activeTunnels.isEmpty {
                                AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                            }
                            self.statusMessage = L10n.tr(
                                "Cổng forward \(localPort) lỗi: \(message)",
                                "Port forward \(localPort) failed: \(message)"
                            )
                        }
                    }
                case .failed(let err):
                    let message = err.localizedDescription
                    Task { @MainActor [weak self, weak listener] in
                        guard let self, let listener, self.runtimeHandles.removeTunnelListenerIfMatching(listener, forPort: localPort) else { return }
                        self.tunnelConnectionStore.cancelAll(forPort: localPort)
                        self.activeTunnels.removeAll { $0.localPort == localPort }
                        if self.activeTunnels.isEmpty {
                            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                        }
                        self.statusMessage = L10n.tr(
                            "Cổng forward \(localPort) lỗi: \(message)",
                            "Port forward \(localPort) failed: \(message)"
                        )
                    }
                case .cancelled:
                    Task { @MainActor [weak self, weak listener] in
                        guard let self, let listener, self.runtimeHandles.removeTunnelListenerIfMatching(listener, forPort: localPort) else { return }
                        self.tunnelConnectionStore.cancelAll(forPort: localPort)
                        self.activeTunnels.removeAll { $0.localPort == localPort }
                        if self.activeTunnels.isEmpty {
                            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                        }
                    }
                default:
                    break
                }
            }

            runtimeHandles.setTunnelListener(listener, forPort: localPort)
            statusMessage = L10n.tr(
                "Đang mở cổng forward localhost:\(localPort) -> VPS \(remoteHost):\(remotePort)...",
                "Starting port forward localhost:\(localPort) -> VPS \(remoteHost):\(remotePort)..."
            )
            listener.start(queue: tunnelQueue)
        } catch {
            statusMessage = "Không mở được cổng cục bộ \(localPort): \(error.localizedDescription)"
        }
    }

    public func stopLocalPortForward(localPort: UInt16) {
        if let oldListener = runtimeHandles.removeTunnelListener(forPort: localPort) {
            oldListener.stateUpdateHandler = nil
            oldListener.newConnectionHandler = nil
            oldListener.cancel()
        }
        tunnelConnectionStore.cancelAll(forPort: localPort)
        activeTunnels.removeAll { $0.localPort == localPort }
        if activeTunnels.isEmpty {
            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
        }
    }

    nonisolated private static func pumpNWConnectionToSSHChannel(nwConn: NWConnection, sshChannel: Channel, queue: DispatchQueue) {
        nwConn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                var buffer = sshChannel.allocator.buffer(capacity: data.count)
                buffer.writeBytes(data)
                sshChannel.writeAndFlush(buffer).whenComplete { result in
                    switch result {
                    case .success:
                        if isComplete || error != nil {
                            sshChannel.close(promise: nil)
                            nwConn.cancel()
                        } else {
                            pumpNWConnectionToSSHChannel(nwConn: nwConn, sshChannel: sshChannel, queue: queue)
                        }
                    case .failure:
                        sshChannel.close(promise: nil)
                        nwConn.cancel()
                    }
                }
            } else if isComplete || error != nil {
                sshChannel.close(promise: nil)
                nwConn.cancel()
            } else {
                pumpNWConnectionToSSHChannel(nwConn: nwConn, sshChannel: sshChannel, queue: queue)
            }
        }
    }

    // MARK: - Profile Persistence
    public func saveOrUpdateProfile(_ profile: VPSHostProfile, password: String?) {
        if let password, !password.isEmpty {
            KeychainVault.saveString(password, forKey: profile.keychainPasswordKey)
        }
        if let idx = savedProfiles.firstIndex(where: { $0.id == profile.id }) {
            savedProfiles[idx] = profile
        } else {
            savedProfiles.append(profile)
        }
    }

    public func deleteProfile(_ profile: VPSHostProfile) {
        KeychainVault.delete(forKey: profile.keychainPasswordKey)
        savedProfiles.removeAll { $0.id == profile.id }
    }

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(savedProfiles) {
            UserDefaults.standard.set(data, forKey: "3012.vpsProfiles")
        }
    }

    private func loadProfiles() {
        if let data = UserDefaults.standard.data(forKey: "3012.vpsProfiles"),
           let decoded = try? JSONDecoder().decode([VPSHostProfile].self, from: data) {
            self.savedProfiles = decoded
        }
    }

    private func persistDirectoryBindings() {
        if let data = try? JSONEncoder().encode(directoryBindings) {
            UserDefaults.standard.set(data, forKey: "3012.vpsDirectoryBindings")
        }
    }

    private func loadDirectoryBindings() {
        if let data = UserDefaults.standard.data(forKey: "3012.vpsDirectoryBindings"),
           let decoded = try? JSONDecoder().decode([RemoteDirectoryBindingRecord].self, from: data) {
            self.directoryBindings = decoded
        }
    }
}

private struct RemoteDirectoryBindingRecord: Codable {
    let localCanonicalPath: String
    let remotePath: String
    let profileID: UUID
}

private final class PortForwardOnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
