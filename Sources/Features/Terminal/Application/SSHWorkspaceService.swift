import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

@MainActor
public final class SSHWorkspaceService: ObservableObject {
    private let profileStore = SSHProfileStore()
    @Published public var savedProfiles: [VPSHostProfile] = [] {
        didSet { profileStore.saveProfiles(savedProfiles) }
    }
    @Published public internal(set) var connectedProfile: VPSHostProfile?
    @Published public internal(set) var isConnecting: Bool = false
    @Published public var statusMessage: String = "Chưa kết nối VPS"
    @Published public var currentRemoteDirectory: String = "/"
    @Published public internal(set) var remoteEntries: [SFTPRemoteItem] = []
    @Published public internal(set) var activeTunnels: [ActivePortTunnel] = []
    @Published public internal(set) var activeMountedRemoteProjectPath: String? = nil
    @Published public internal(set) var isMountingRemoteProject: Bool = false
    @Published public internal(set) var isProvisioningTheos: Bool = false
    @Published public var isInstallingCompiler: Bool = false
    @Published public internal(set) var isPTYReady: Bool = false

    // Interactive PTY Bridge callbacks for SwiftTerm
    public var onPTYOutput: (([UInt8]) -> Void)?
    public var onPTYMakeCompleted: ((Int) -> Void)?
    public internal(set) var ptyScrollbackBuffer: [UInt8] = []

    var sshClient: SSHClient?
    // An uncertain Stop must not silently allow another run on the same VPS.
    var pendingForegroundRuns: [UUID: String] = [:] {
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
    var sftpClient: SFTPClient?
    let runtimeHandles = SSHRuntimeHandlesBox()
    var ptyTask: Task<Void, Never>? {
        get { runtimeHandles.ptyTask }
        set { runtimeHandles.ptyTask = newValue }
    }
    var ptyGeneration: UInt64 = 0
    var ptyStdinWriter: TTYStdinWriter?
    var ptyWriteContinuation: AsyncStream<ByteBuffer>.Continuation? {
        get { runtimeHandles.ptyWriteContinuation }
        set { runtimeHandles.ptyWriteContinuation = newValue }
    }
    var ptyWriterTask: Task<Void, Never>? {
        get { runtimeHandles.ptyWriterTask }
        set { runtimeHandles.ptyWriterTask = newValue }
    }
    var pendingPTYCommands: [String] = []
    var ptyRecentTail: String = ""
    var tunnelConnectionStore: TunnelConnectionStore {
        runtimeHandles.tunnelConnectionStore
    }
    let tunnelQueue = DispatchQueue(label: "com.dev.app3012.sshtunnel", qos: .userInitiated)

    // Mapping from local cached/mounted paths -> remote SFTP path so Editor tabs sync automatically on Save!
    var remoteFileBindings: [URL: String] = [:]
    var directoryBindings: [RemoteDirectoryBindingRecord] = []
    var verifiedRemoteDirs: Set<String> = []
    var connectGeneration: UInt64 = 0
    let hostKeyPromptGate = HostKeyPromptGate()
    var pendingSFTPMirrorWrites: [URL: (remotePath: String, content: String)] = [:]
    var activeSFTPMirrorWriteURLs: Set<URL> = []

    func persistDirectoryBindings() {
        profileStore.saveBindings(directoryBindings)
    }

    public var isConnected: Bool {
        sshClient != nil && connectedProfile != nil
    }

    public init() {
        if let profiles = profileStore.profiles() { savedProfiles = profiles }
        if let bindings = profileStore.bindings() { directoryBindings = bindings }
    }

    deinit {
        hostKeyPromptGate.finish(accepted: false)
        runtimeHandles.tearDownAll()
        Task { @MainActor in
            _ = AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
        }
    }
}
