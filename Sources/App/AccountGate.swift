import SwiftUI
import Combine

@MainActor
final class PendingWorkspaceLink: ObservableObject {
    @Published var url: URL?
}

struct AccountGate: View {
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var coordinator: WorkspaceAccessCoordinator
    @ObservedObject private var account = CloudAccountService.shared
    @ObservedObject private var vault = BiometricVaultService.shared
    @StateObject private var pending = PendingWorkspaceLink()
    @Environment(\.scenePhase) private var phase
    @State private var callback: URL?
    private let tick = Timer.publish(every: 180, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if let services = coordinator.services,
               account.workspaceLease?.userID == account.user?.id, account.workspaceLease != nil {
                MainIDEWorkspaceView(
                    preferences: preferences,
                    workspace: services.workspace,
                    liveServer: services.liveServer,
                    runner: services.runner,
                    aiService: services.aiService,
                    onDeviceAgent: services.onDeviceAgent,
                    projectAgent: services.projectAgent,
                    gitService: services.gitService,
                    sshService: services.sshService,
                    extStore: services.extStore,
                    intelligence: services.intelligence,
                    timelineService: services.timelineService,
                    theosService: services.theosService,
                    xtoolService: services.xtoolService,
                    daemonService: services.daemonService,
                    pcSyncService: services.pcSyncService
                )
                .environmentObject(pending)
                .id(ObjectIdentifier(services))
            } else if coordinator.checking && !account.isAuthenticating {
                ProgressView(L10n.tr("Đang xác minh phiên…", "Verifying session…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                welcome
            }
        }
        .task { await refresh() }
        .onChange(of: phase) { next in
            if next == .active { Task { await refresh() } }
        }
        .onChange(of: vault.isLocked) { locked in
            if !locked { Task { await refresh() } }
        }
        .onChange(of: account.workspaceLease?.userID) { id in
            if id == nil { pending.url = nil }
            if !vault.isLocked || id == nil { coordinator.reconcile() }
        }
        .onReceive(tick) { _ in
            if phase == .active && !vault.isLocked && coordinator.services != nil {
                Task { await refresh() }
            }
        }
        .onOpenURL { url in
            if url.scheme?.lowercased() == CloudAccountCore.callbackScheme {
                guard url.host?.lowercased() == CloudAccountCore.callbackHost else { return }
                callback = url
                Task { await handleCallback() }
            } else if !vault.isLocked || url.isFileURL {
                pending.url = url
            }
        }
    }

    @MainActor private func handleCallback() async {
        guard !vault.isLocked, let url = callback else { return }
        callback = nil
        await account.resumeBrowserLogin(url)
    }

    @MainActor private func refresh() async {
        guard !vault.isLocked else { return }
        await handleCallback()
        coordinator.reconcile()
        await coordinator.restore()
    }

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 20) {
                IDECodeMarkVector(size: 68, showTileBackground: false)
                Brand3012WordmarkView(height: 30)
                Text(L10n.tr("Không gian lập trình của bạn", "Your coding workspace"))
                    .font(.title3.weight(.semibold))
                if let message = coordinator.warning ?? account.errorMessage {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.callout).padding(14)
                        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                }
                if coordinator.needsOwner {
                    Text(L10n.tr("Bạn đã đổi tài khoản. Chỉ tiếp tục nếu muốn dùng chung dự án, lịch sử và khóa cá nhân trên máy này.",
                                 "Account changed. Continue only to share local projects, history and keys on this device."))
                    Button(L10n.tr("Xác minh chủ thiết bị", "Verify device owner")) {
                        Task { await coordinator.authorizeDevice() }
                    }.buttonStyle(.borderedProminent)
                } else if account.isLoading || account.isAuthenticating || account.isSigningOut {
                    ProgressView(L10n.tr("Đang kết nối…", "Connecting…"))
                } else if !CloudAccountCore.isSameCloudOrigin(account.currentBaseURL, CloudBootstrapCore.defaultBaseURL) {
                    Button(L10n.tr("Dùng máy chủ chính thức 3012", "Use the official 3012 server")) {
                        UserDefaults.standard.removeObject(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
                        account.handleBaseURLChanged()
                        Task { await refresh() }
                    }
                } else if account.sessionToken.isEmpty {
                    Button {
                        Task { await account.beginBrowserLogin(register: false) }
                    } label: {
                        Label(L10n.tr("Đăng nhập 3012", "Sign in to 3012"), systemImage: "arrow.up.right")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 42)
                    }
                    .buttonStyle(.borderedProminent).tint(.primary)
                    .foregroundColor(Color(UIColor.systemBackground))
                    Button(L10n.tr("Tạo tài khoản", "Create account")) {
                        Task { await account.beginBrowserLogin(register: true) }
                    }
                    Text("3012.kaydus.xyz").font(.caption).foregroundColor(.secondary)
                } else {
                    Text(L10n.tr("Cần kết nối để xác minh phiên đăng nhập.", "Connect to verify your session."))
                    Button(L10n.tr("Thử lại", "Retry")) {
                        Task { _ = await account.refreshAccountAndQuota(); coordinator.reconcile() }
                    }
                }
                if !account.sessionToken.isEmpty && !account.isLoading && !account.isAuthenticating {
                    Button(L10n.tr("Đăng xuất", "Sign out")) { Task { await account.signOut() } }
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 360)
            .padding(.horizontal, 28).padding(.vertical, 56)
            .frame(maxWidth: .infinity)
        }
    }
}
