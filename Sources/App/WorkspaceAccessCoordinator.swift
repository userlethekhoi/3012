import Foundation
import Combine
import LocalAuthentication

/// Shared across scenes. The device workspace is local, never uploaded on account change.
@MainActor
final class WorkspaceAccessCoordinator: ObservableObject {
    @Published private(set) var services: AppServices?
    @Published private(set) var checking = true
    @Published private(set) var needsOwner = false
    @Published private(set) var warning: String?
    private var restoring = false
    private var authorizing = false
    private var identity: String?
    private let ownerKey = "3012.workspace.lastAccount"
    private let account = CloudAccountService.shared

    func restore() async {
        guard !restoring else { return }
        restoring = true
        defer { restoring = false; checking = false }
        if !checking {
            await account.refreshOnResume()
        } else {
            if let old = account.user?.id, KeychainVault.loadString(forKey: ownerKey) == nil {
                KeychainVault.saveString(old, forKey: ownerKey)
            }
            await account.restoreSessionOnLaunch()
        }
        reconcile()
    }

    func reconcile() {
        guard let lease = account.workspaceLease, lease.userID == account.user?.id,
              account.isSignedIn, Date().timeIntervalSince(lease.checkedAt) >= 0,
              Date().timeIntervalSince(lease.checkedAt) < 604800 else {
            needsOwner = false
            close()
            return
        }
        if identity == lease.userID { return }
        close()
        if let old = KeychainVault.loadString(forKey: ownerKey), old != lease.userID {
            needsOwner = true
            return
        }
        open(lease.userID)
    }

    func authorizeDevice() async {
        guard needsOwner, !authorizing, let id = account.workspaceLease?.userID else { return }
        authorizing = true
        defer { authorizing = false }
        do {
            let ok = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                localizedReason: L10n.tr("Cho phép tài khoản này dùng dự án và cấu hình cục bộ trên máy.",
                                         "Allow this account to access this device’s local projects and settings."))
            guard ok, account.workspaceLease?.userID == id, account.user?.id == id else { return }
            open(id)
        } catch {
            warning = L10n.tr("Chưa xác minh chủ thiết bị. Hãy thử lại hoặc dùng tài khoản trước.",
                              "Device verification failed. Retry or use the previous account.")
        }
    }

    private func open(_ id: String) {
        KeychainVault.saveString(id, forKey: ownerKey)
        guard KeychainVault.loadString(forKey: ownerKey) == id else {
            warning = L10n.tr("Không lưu được phiên cục bộ.", "Cannot save local session.")
            return
        }
        needsOwner = false
        warning = nil
        identity = id
        services = AppServices()
    }

    private func close() {
        guard let old = services else { return }
        identity = nil
        old.aiService.stopGenerating()
        old.onDeviceAgent.stop()
        old.runner.stopExecution()
        old.pcSyncService.disconnect()
        old.liveServer.stop()
        old.aiService.flushHistoryToDisk()
        if !old.workspace.flushEditorSession() {
            warning = L10n.tr("Không lưu được bản nháp. Hãy kiểm tra dung lượng máy.",
                              "Draft save failed. Check your device storage.")
        }
        Task { await old.sshService.disconnect() }
        services = nil
    }
}
