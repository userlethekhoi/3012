import SwiftUI
import UIKit

enum CodexAccountAlert: Identifiable {
    case install
    case logout
    case switchWorkspace(CodexWorkspace)
    case relogin
    case notice(title: String, message: String)

    var id: String {
        switch self {
        case .install: return "install"
        case .logout: return "logout"
        case .switchWorkspace(let ws): return "switch-\(ws.id)"
        case .relogin: return "relogin"
        case .notice(let title, let message): return "notice-\(title)-\(message.prefix(24))"
        }
    }

    var title: String {
        switch self {
        case .install:
            return L10n.tr("Cài Codex chính thức?", "Install Official Codex?")
        case .logout:
            return L10n.tr("Đăng xuất tài khoản trên VPS?", "Sign out Codex on VPS?")
        case .switchWorkspace:
            return L10n.tr("Chuyển workspace Codex?", "Switch Codex Workspace?")
        case .relogin:
            return L10n.tr("Đăng nhập lại để chọn workspace?", "Re-sign in to pick workspace?")
        case .notice(let title, _):
            return title
        }
    }

    func message(hostLabel: String) -> String {
        switch self {
        case .install:
            return L10n.tr("Tải Codex 0.177.3 từ npm OpenAI, kiểm tra SHA512, lưu trong thư mục riêng trên \(hostLabel). Không sửa bản Codex có sẵn. Credential và hội thoại của kết nối này nằm trên VPS bạn chọn.", "Download Codex 0.177.3 from OpenAI on npm, verify SHA512 and store it separately on {0}. Existing installations are unchanged. Credentials and chats for this connection stay on the selected VPS.", values: ["\(hostLabel)"])
        case .logout:
            return L10n.tr("Dừng phản hồi đang chạy và đăng xuất Codex của kết nối 3012 này. Không đăng xuất ChatGPT trong Safari hoặc trên các thiết bị khác.", "Stop the current response and sign out of this Codex connection only. ChatGPT in Safari and other devices will stay signed in.")
        case .switchWorkspace(let target):
            return L10n.tr("Chuyển sang \(target.label). Bắt đầu chat mới, giữ lịch sử cũ ở local và tải lại model. Ngữ cảnh project bạn chọn vẫn được gửi theo yêu cầu.", "Switch to {0} and start a new chat. History stays on this device and models are reloaded. Selected project context will still be sent with requests.", values: ["\(target.label)"])
        case .relogin:
            return L10n.tr("Đăng xuất phiên Codex trên VPS và bắt đầu mã thiết bị mới. Chọn tài khoản/workspace mong muốn trên trang OpenAI. Bắt đầu chat mới; lịch sử cũ vẫn lưu local.", "Sign out of Codex on the VPS and request a new device code. Select an account or workspace on OpenAI. A new chat will start and existing history stays on this device.")
        case .notice(_, let message):
            return message
        }
    }
}

@MainActor
enum CodexAccountAlertHelper {
    @ViewBuilder
    static func actions(
        for alert: CodexAccountAlert,
        ai: AIAgentService,
        service: CodexAccountService,
        onBusyChanged: @escaping @MainActor (Bool) -> Void
    ) -> some View {
        switch alert {
        case .install:
            Button(L10n.tr("Thiết lập", "Set up")) {
                onBusyChanged(true)
                Task { @MainActor in
                    defer { onBusyChanged(false) }
                    await service.setup()
                }
            }
            Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}

        case .logout:
            Button(L10n.tr("Đăng xuất", "Sign out"), role: .destructive) {
                onBusyChanged(true)
                Task { @MainActor in
                    defer { onBusyChanged(false) }
                    await ai.signOutCodexAccount()
                }
            }
            Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}

        case .switchWorkspace(let target):
            Button(L10n.tr("Chuyển workspace", "Switch Workspace")) {
                onBusyChanged(true)
                Task { @MainActor in
                    defer { onBusyChanged(false) }
                    await ai.switchCodexWorkspace(to: target.id)
                }
            }
            Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}

        case .relogin:
            Button(L10n.tr("Đăng nhập lại", "Re-sign in")) {
                onBusyChanged(true)
                Task { @MainActor in
                    defer { onBusyChanged(false) }
                    await ai.reloginCodexAccount()
                }
            }
            Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}

        case .notice:
            Button(L10n.tr("Đã hiểu", "OK"), role: .cancel) {}
        }
    }
}

struct CodexAccountSection: View {
    @ObservedObject var ai: AIAgentService
    @ObservedObject var service: CodexAccountService
    var profileID: UUID? = nil
    var embedded: Bool = false
    var externalBusy: Bool = false
    var onRequestAlert: (CodexAccountAlert) -> Void

    @State private var selecting = false

    private var hasSSHConnection: Bool {
        service.currentHostKey != nil
    }

    private var isActionBusy: Bool {
        service.busy || selecting || externalBusy
    }

    private var mutatingRPCDisabled: Bool {
        !hasSSHConnection || isActionBusy || ai.isThinking
    }

    var body: some View {
        if embedded {
            sectionRows
        } else {
            Section {
                sectionRows
            } header: {
                HStack {
                    AIProviderLogo(brand: .codex)
                    Text(L10n.tr("Tài khoản ChatGPT / Codex (SSH trên VPS)", "ChatGPT / Codex account (VPS SSH)"))
                }
            } footer: {
                Text(L10n.tr("Cần VPS Linux x64/arm64, Python 3.10+, còn ít nhất 1 GB đĩa. Runtime riêng ~420 MB, không yêu cầu root/Node/npm. Dùng tài khoản SSH riêng trên VPS tin cậy. Chat dùng ngữ cảnh bạn gửi và đề xuất diff để duyệt; quyền Agent chạy lệnh là tính năng riêng.", "Requires a Linux x64 or arm64 VPS, Python 3.10+ and 1 GB of free disk space. The private runtime takes about 420 MB without root, Node or npm. Use a dedicated SSH account on a trusted VPS. Chat proposes changes for review. Command execution requires separate permission."))
            }
        }
    }

    @ViewBuilder
    private var sectionRows: some View {
        Text(service.hostLabel)
            .font(.caption)
            .foregroundColor(hasSSHConnection ? .secondary : .orange)
            .task(id: service.challenge?.loginId) {
                while service.challenge != nil && !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
                    await service.refresh()
                }
            }
        Text(L10n.tr("Tuỳ chọn nâng cao: chạy Codex CLI trên VPS qua SSH. (Để đăng nhập ChatGPT trực tiếp trên iPhone không cần VPS, dùng mục Tài khoản AI trên iPhone ở trên cùng.)", "Advanced option to run Codex CLI over SSH on a VPS. To sign in to ChatGPT directly without a VPS, use AI accounts on this iPhone above."))
            .font(.caption)
            .foregroundColor(.secondary)

        if let error = service.errorMessage {
            Text(error)
                .font(.caption)
                .foregroundColor(.orange)
        }
        if let install = service.status?.install {
            Text(L10n.tr("Môi trường chạy: \(install.state)", "Runtime: {0}", values: ["\(install.state)"]) + (install.bytes.map { " • \($0 / 1024 / 1024) MB" } ?? ""))
                .font(.caption)
        }

        if let account = service.status?.account, account.isChatGPT {
            Label(account.email ?? "ChatGPT account", systemImage: "checkmark.circle.fill")
                .foregroundColor(.green)
            Text(L10n.tr("Gói hiện tại: \(account.planLabel)", "Current plan: {0}", values: ["\(account.planLabel)"])).font(.caption)
            Text(L10n.tr("Không gian làm việc: \(account.workspaceName ?? L10n.tr("Chưa được Codex cung cấp tên", "Name unavailable"))", "Workspace: {0}", values: ["\(account.workspaceName ?? L10n.tr("Chưa được Codex cung cấp tên", "Name unavailable"))"])).font(.caption)
            Text(L10n.tr("Quyền/model/hạn mức theo workspace và seat đã cấp. Đổi workspace trên Safari không tự đổi phiên Codex này.", "Access, models and quotas depend on your workspace and seat. Switching in Safari does not change this Codex session."))
                .font(.caption)
                .foregroundColor(.secondary)

            if let error = service.workspaceError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            if let catalog = service.workspaceCatalog {
                ForEach(catalog.workspaces) { workspace in
                    Button {
                        onRequestAlert(.switchWorkspace(workspace))
                    } label: {
                        HStack {
                            Text(workspace.label)
                            Spacer()
                            if workspace.id == catalog.selectedWorkspaceId {
                                Image(systemName: "checkmark.circle.fill")
                            }
                        }
                    }
                    .disabled(workspace.id == catalog.selectedWorkspaceId || mutatingRPCDisabled)
                }
                Text(L10n.tr("Chuyển workspace qua API thử nghiệm của Codex. Nếu tổ chức yêu cầu SSO/đăng nhập mới, dùng nút Đăng nhập lại bên dưới.", "Switch with the experimental Codex API. Sign in again below if your organization requires SSO or a new login."))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Button(L10n.tr("Dùng trong AI Chat", "Use in AI Chat")) {
                selecting = true
                Task { @MainActor in
                    defer { selecting = false }
                    await ai.useCodexAccount(profileID: profileID)
                }
            }
            .disabled(mutatingRPCDisabled)

            Button(L10n.tr("Đăng xuất Codex trên VPS", "Sign Out Codex on VPS"), role: .destructive) {
                onRequestAlert(.logout)
            }
            .disabled(!hasSSHConnection || isActionBusy)

            Button(L10n.tr("Đăng nhập lại / Đổi tài khoản hoặc workspace", "Re-sign In / Switch Account or Workspace")) {
                onRequestAlert(.relogin)
            }
            .disabled(mutatingRPCDisabled)
        } else if service.status?.ready == true, service.challenge == nil {
            Button(L10n.tr("Đăng nhập bằng ChatGPT (VPS)", "Sign in with ChatGPT (VPS)")) {
                Task { await service.login() }
            }
            .disabled(mutatingRPCDisabled)
        }

        // Device challenge card remains interactive even while polling refreshes every 2.5s!
        if let challenge = service.challenge {
            VStack(alignment: .leading, spacing: 8) {
                Text(challenge.userCode)
                    .font(.system(.title3, design: .monospaced))
                    .textSelection(.enabled)
                Button(L10n.tr("Sao chép mã", "Copy Code")) {
                    UIPasteboard.general.string = challenge.userCode
                }
                .buttonStyle(.borderless)
                if let url = challenge.trustedURL {
                    Link(L10n.tr("Mở trang đăng nhập OpenAI", "Open OpenAI Sign-In"), destination: url)
                        .buttonStyle(.borderless)
                }
                Text(L10n.tr(
                    "Nhập mã trên trang OpenAI rồi quay lại 3012. Nếu bị chặn, kiểm tra quyền Device Code Login trong ChatGPT Security hoặc hỏi quản trị workspace.",
                    "Enter the code on OpenAI and return to 3012. If blocked, verify Device Code Login in ChatGPT Security settings."
                ))
                .font(.caption)
                .foregroundColor(.secondary)
                Button(L10n.tr("Hủy đăng nhập", "Cancel Sign-In"), role: .cancel) {
                    Task { await service.cancelLogin() }
                }
                .buttonStyle(.borderless)
                .disabled(!hasSSHConnection)
            }
            .padding(.vertical, 4)
        }

        Button(L10n.tr("Cập nhật tài khoản VPS", "Refresh VPS Account")) {
            Task { await service.refresh() }
        }
        .disabled(!hasSSHConnection || isActionBusy)

        Button(L10n.tr("Thiết lập Codex trên VPS", "Set Up Codex Runtime on VPS")) {
            onRequestAlert(.install)
        }
        .disabled(mutatingRPCDisabled)

        if isActionBusy {
            ProgressView()
        }
    }
}
