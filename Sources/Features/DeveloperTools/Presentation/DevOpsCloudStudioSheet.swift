import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

// MARK: - DevOps & Cloud Studio Sheet

public struct DevOpsCloudStudioSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var vault = BiometricVaultService.shared

    enum StudioTab: Int, CaseIterable, Identifiable {
        case docker = 0
        case vpsOps = 1
        case multiDB = 2
        case cloud = 3
        case sftpJump = 4
        case netCrypto = 5

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .docker: return "Docker"
            case .vpsOps: return "VPS Ops"
            case .multiDB: return "Multi-DB"
            case .cloud: return "Cloud"
            case .sftpJump: return "SFTP/Jump"
            case .netCrypto: return "Net/Crypto"
            }
        }

        var icon: String {
            switch self {
            case .docker: return "shippingbox.fill"
            case .vpsOps: return "server.rack"
            case .multiDB: return "cylinder.split.1x2"
            case .cloud: return "icloud.and.arrow.up"
            case .sftpJump: return "folder.fill"
            case .netCrypto: return "wrench.and.screwdriver.fill"
            }
        }
    }

    enum TransformMode: String, CaseIterable, Identifiable {
        case base64Encode = "Base64 Enc"
        case base64Decode = "Base64 Dec"
        case base64URLEncode = "B64URL Enc"
        case base64URLDecode = "B64URL Dec"
        case urlEncode = "URL Enc"
        case urlDecode = "URL Dec"
        case hexEncode = "Hex Enc"
        case hexDecode = "Hex Dec"
        case sha256 = "SHA-256"
        case uuidv4 = "UUID v4"

        var id: String { rawValue }
    }

    struct ConfirmationEnvelope: Identifiable {
        let id = UUID()
        let action: PendingConfirmation
        let expectedSSHEpoch: UInt64
        let expectedRoot: URL
    }

    enum PendingConfirmation {
        case dockerStop(container: String)
        case dockerComposeDown(composeDir: String?)
        case vpsServiceAction(manager: VPSServiceManagerKind, name: String, action: VPSServiceAction)
        case dbMutatingQuery(config: DBConnectionConfig, query: String)
        case cloudTriggerDeploy(provider: CloudDeployProvider, spec: CloudAPIRequestSpec, expectedHost: String)
        case sftpChmod(remotePath: String, octal: String)

        var requiresSSHMatch: Bool {
            switch self {
            case .cloudTriggerDeploy:
                return false
            case .dockerStop, .dockerComposeDown, .vpsServiceAction, .dbMutatingQuery, .sftpChmod:
                return true
            }
        }

        var title: String {
            switch self {
            case .dockerStop:
                return L10n.tr("Dừng Container Docker?", "Stop Docker Container?")
            case .dockerComposeDown:
                return L10n.tr("Chạy Docker Compose Down?", "Run Docker Compose Down?")
            case .vpsServiceAction(_, _, let action):
                return L10n.tr("Xác nhận \(action.rawValue) dịch vụ VPS?", "Confirm VPS Service {0}?", values: ["\(action.rawValue)"])
            case .dbMutatingQuery:
                return L10n.tr("Truy vấn có thay đổi dữ liệu!", "Mutating Database Command!")
            case .cloudTriggerDeploy(let provider, _, _):
                return L10n.tr("Kích hoạt Deploy \(provider.displayName)?", "Trigger {0} Deploy?", values: ["\(provider.displayName)"])
            case .sftpChmod:
                return L10n.tr("Áp dụng quyền chmod trên VPS?", "Apply chmod Permissions on VPS?")
            }
        }

        var message: String {
            switch self {
            case .dockerStop(let container):
                return L10n.tr(
                    "Dừng container '\(container)' trên VPS SSH hiện tại?",
                    "Stop container '{0}' on the connected SSH VPS?", values: ["\(container)"])
            case .dockerComposeDown(let dir):
                let dirLabel = dir.map { " (\($0))" } ?? ""
                return L10n.tr(
                    "Thao tác `docker compose down`\(dirLabel) sẽ dừng và gỡ các container trong stack hiện tại.",
                    "`docker compose down`{0} will stop and remove containers in the current compose stack.", values: ["\(dirLabel)"])
            case .vpsServiceAction(let manager, let name, let action):
                return L10n.tr(
                    "Thực thi `\(manager.rawValue) \(action.rawValue)` cho dịch vụ '\(name)' trên VPS?",
                    "Execute `{0} {1}` for service '{2}' on VPS?", values: ["\(manager.rawValue)", "\(action.rawValue)", "\(name)"])
            case .dbMutatingQuery(let config, let query):
                let preview = String(query.prefix(160))
                return L10n.tr(
                    "Lệnh \(config.engine.displayName) này có thể sửa hoặc xóa dữ liệu:\n\(preview)",
                    "This {0} command may modify or delete data:\n{1}", values: ["\(config.engine.displayName)", "\(preview)"])
            case .cloudTriggerDeploy(let provider, _, _):
                return L10n.tr(
                    "Gửi yêu cầu triển khai mới lên \(provider.displayName)?",
                    "Send a new deployment trigger request to {0}?", values: ["\(provider.displayName)"])
            case .sftpChmod(let path, let octal):
                return L10n.tr(
                    "Đặt quyền `chmod \(octal)` cho tệp/thư mục:\n\(path)",
                    "Set `chmod {0}` on remote path:\n{1}", values: ["\(octal)", "\(path)"])
            }
        }

        var confirmButtonLabel: String {
            switch self {
            case .dockerStop: return L10n.tr("Dừng Container", "Stop Container")
            case .dockerComposeDown: return "Compose Down"
            case .vpsServiceAction(_, _, let action): return action.rawValue.capitalized
            case .dbMutatingQuery: return L10n.tr("Vẫn thực thi", "Execute Anyway")
            case .cloudTriggerDeploy: return L10n.tr("Deploy ngay", "Trigger Deploy")
            case .sftpChmod(_, let octal): return "chmod \(octal)"
            }
        }
    }

    // Shared Studio State
    @State var selectedTab: StudioTab
    @State var actionNotice: String? = nil
    @State var errorNotice: String? = nil
    @State var pendingConfirmation: ConfirmationEnvelope? = nil

    // Tab 0 — Docker (#25)
    @State var dockerContainers: [DockerContainerInfo] = []
    @State var dockerComposeDir: String = ""
    @State var dockerLogTarget: String = ""
    @State var dockerLogTail: Int = 100
    @State var dockerLogsOutput: String = ""
    @State var dockerComposeOutput: String = ""
    @State var isLoadingDocker: Bool = false
    @State var dockerRunID: UInt64 = 0

    // Tab 1 — VPS Ops (#26)
    @State var vpsSnapshot: VPSOpsSnapshot? = nil
    @State var vpsServiceOutput: String = ""
    @State var isLoadingVPSOps: Bool = false
    @State var vpsOpsRunID: UInt64 = 0
    @State var sslHostInput: String = ""
    @State var sslPortInput: String = "443"
    @State var sslCertStatus: VPSSSLCertStatus? = nil
    @State var isCheckingSSL: Bool = false
    @State var sslRunID: UInt64 = 0

    // Tab 2 — Multi-DB (#27)
    @State var dbEngine: DBEngineKind = .postgres
    @State var dbHost: String = "127.0.0.1"
    @State var dbPortText: String = "5432"
    @State var dbUsername: String = "postgres"
    @State var dbDatabase: String = "postgres"
    @State var dbPasswordInput: String = ""
    @State var dbHasStoredPassword: Bool = false
    @State var dbQueryText: String = "SELECT version();"
    @State var dbQueryIsMutating: Bool = false
    @State var dbResult: DBQueryResult? = nil
    @State var isRunningDB: Bool = false
    @State var dbRunID: UInt64 = 0

    // Tab 3 — Cloud Deploy (#28)
    @State var cloudProvider: CloudDeployProvider = .cloudflarePages
    @State var cloudProjectID: String = ""
    @State var cloudAccountID: String = ""
    @State var cloudTokenInput: String = ""
    @State var cloudHookURLInput: String = ""
    @State var cloudHasStoredSecret: Bool = false
    @State var cloudDeployments: [CloudDeploymentRecord] = []
    @State var isRunningCloud: Bool = false
    @State var cloudRunID: UInt64 = 0
    @State var cloudTask: Task<Void, Never>? = nil

    // Tab 4 — SFTP & ProxyJump (#29)
    @State var localWorkspaceFiles: [String] = []
    @State var excludedSecretCount: Int = 0
    @State var sftpPathInput: String = "/"
    @State var sftpLoadedPath: String = "/"
    @State var sftpEntries: [SFTPEntry] = []
    @State var isLoadingSFTP: Bool = false
    @State var sftpRunID: UInt64 = 0
    @State var chmodTargetPath: String = ""
    @State var chmodPerms: ChmodPermissions = ChmodPermissions(
        ownerR: true, ownerW: true, ownerX: true,
        groupR: true, groupW: false, groupX: true,
        otherR: true, otherW: false, otherX: true
    )
    @State var pjAlias: String = "prod-app"
    @State var pjHost: String = "10.0.1.20"
    @State var pjPortText: String = "22"
    @State var pjUser: String = "deploy"
    @State var pjJumpHost: String = "bastion.example.com"
    @State var pjJumpPortText: String = "22"
    @State var pjJumpUser: String = "ubuntu"
    @State var pjIdentityFile: String = "~/.ssh/id_ed25519"
    @State var renderedProxyJumpConfig: String = ""

    // Tab 5 — Net, JWT, Cron & Crypto (#30)
    @State var tcpHostInput: String = "1.1.1.1"
    @State var tcpPortInput: String = "443"
    @State var isProbingTCP: Bool = false
    @State var tcpProbeResultText: String = ""
    @State var tcpProbeIsReachable: Bool? = nil
    @State var tcpProbeRunID: UInt64 = 0
    @State var activeTCPProbeController: TCPProbeController? = nil
    @State var tcpProbeTask: Task<Void, Never>? = nil

    @State var jwtInput: String = ""
    @State var jwtDecoded: JWTDecodedParts? = nil
    @State var jwtError: String? = nil

    @State var cronInput: String = "*/15 * * * *"
    @State var cronExplanation: String = ""
    @State var cronIsValid: Bool = true

    @State var cryptoInput: String = "3012 Mobile IDE"
    @State var cryptoMode: TransformMode = .sha256
    @State var cryptoOutput: String = ""

    @State var qrInputText: String = "https://localhost:5500"
    @State var generatedQRImage: UIImage? = nil

    static let dockerTailOptions: [Int] = [50, 100, 200, 500]
    static let cronPresets: [String] = [
        "*/5 * * * *",
        "0 9 * * 1-5",
        "30 2 1 * *",
        "0 */6 * * *"
    ]

    @MainActor
    public init(
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService,
        initialTab: Int = 0
    ) {
        self.workspace = workspace
        self.sshService = sshService
        self._selectedTab = State(initialValue: StudioTab(rawValue: initialTab) ?? .docker)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                tabBarView

                if let notice = actionNotice {
                    statusBanner(text: notice, isError: false) {
                        actionNotice = nil
                    }
                }
                if let err = errorNotice {
                    statusBanner(text: err, isError: true) {
                        errorNotice = nil
                    }
                }

                Divider()

                switch selectedTab {
                case .docker:
                    dockerTabView
                case .vpsOps:
                    vpsOpsTabView
                case .multiDB:
                    multiDBTabView
                case .cloud:
                    cloudDeployTabView
                case .sftpJump:
                    sftpAndProxyJumpTabView
                case .netCrypto:
                    netCryptoBeltTabView
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: AppLanguage.current == .vietnamese)
            .navigationTitle(L10n.tr("DevOps, Cloud & Tiện ích Mạng", "DevOps, Cloud & Net Belt"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        cancelActiveTasks()
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapInitialState()
            }
            .onDisappear {
                cancelActiveTasks()
            }
            .onChange(of: sshService.connectionEpoch) { _ in
                invalidateSSHRuns()
                clearStaleConfirmationAndRemoteOutputs()
                dockerContainers = []
                vpsSnapshot = nil
                sftpEntries = []
                dbResult = nil
                syncRemotePathsFromSSH(forceReset: true)
            }
            .onChange(of: workspace.rootURL) { _ in
                invalidateAllRuns()
                clearStaleConfirmationAndRemoteOutputs()
                refreshLocalWorkspaceFiles()
                syncRemotePathsFromSSH(forceReset: true)
            }
            .onChange(of: workspace.fileTree.count) { _ in
                refreshLocalWorkspaceFiles()
            }
            .onChange(of: dbEngine) { newEngine in
                applyDBEngineDefaults(newEngine)
                loadDBPasswordFromKeychain(for: newEngine)
                dbQueryIsMutating = MultiDBQueryCore.isMutatingQuery(dbQueryText, engine: newEngine)
            }
            .onChange(of: dbQueryText) { newQuery in
                dbQueryIsMutating = MultiDBQueryCore.isMutatingQuery(newQuery, engine: dbEngine)
            }
            .onChange(of: cloudProvider) { newProvider in
                cloudRunID &+= 1
                cloudTask?.cancel()
                cloudTask = nil
                isRunningCloud = false
                cloudDeployments = []
                loadCloudSecretsFromKeychain(for: newProvider)
            }
            .onChange(of: cronInput) { newExpr in
                updateCronExplanation(newExpr)
            }
            .onChange(of: cryptoMode) { _ in
                runCryptoTransform()
            }
            .onChange(of: pjAlias) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjHost) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjPortText) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjUser) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjJumpHost) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjJumpPortText) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjJumpUser) { _ in refreshProxyJumpPreview() }
            .onChange(of: pjIdentityFile) { _ in refreshProxyJumpPreview() }
            .alert(
                pendingConfirmation?.action.title ?? L10n.tr("Xác nhận thao tác", "Confirm Action"),
                isPresented: Binding(
                    get: { pendingConfirmation != nil },
                    set: { if !$0 { pendingConfirmation = nil } }
                ),
                presenting: pendingConfirmation
            ) { envelope in
                Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {
                    pendingConfirmation = nil
                }
                Button(envelope.action.confirmButtonLabel, role: .destructive) {
                    pendingConfirmation = nil
                    executeConfirmedAction(envelope)
                }
            } message: { envelope in
                Text(envelope.action.message)
            }
        }
    }
}
