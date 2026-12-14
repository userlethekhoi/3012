import SwiftUI
import UIKit

private enum CodexAccountAlert: Identifiable {
    case install
    case logout
    case switchWorkspace(CodexWorkspace)
    case relogin

    var id: String {
        switch self {
        case .install: return "install"
        case .logout: return "logout"
        case .switchWorkspace(let ws): return "switch-\(ws.id)"
        case .relogin: return "relogin"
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
        }
    }
}

struct CodexAccountSection: View {
    @ObservedObject var ai: AIAgentService
    @ObservedObject var service: CodexAccountService
    var profileID: UUID? = nil
    var embedded: Bool = false

    @State private var activeAlert: CodexAccountAlert? = nil
    @State private var selecting = false

    private var hasSSHConnection: Bool {
        service.currentHostKey != nil
    }

    private var mutatingRPCDisabled: Bool {
        !hasSSHConnection || service.busy || selecting || ai.isThinking
    }

    var body: some View {
        Group {
            if embedded {
                sectionRows
            } else {
                Section {
                    sectionRows
                } header: {
                    HStack {
                        AIProviderLogo(brand: .codex)
                        Text("ChatGPT / Codex account (VPS SSH)")
                    }
                } footer: {
                    Text("Cần VPS Linux x64/arm64, Python 3.10+, còn ít nhất 1 GB đĩa. Runtime riêng ~420 MB, không yêu cầu root/Node/npm. Dùng tài khoản SSH riêng trên VPS tin cậy. Chat dùng ngữ cảnh bạn gửi và đề xuất diff để duyệt; quyền Agent chạy lệnh là tính năng riêng.")
                }
            }
        }
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(
                get: { activeAlert != nil },
                set: { if !$0 { activeAlert = nil } }
            ),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .install:
                Button(L10n.tr("Thiết lập", "Set up")) {
                    Task { await service.setup() }
                }
                Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .logout:
                Button(L10n.tr("Đăng xuất", "Sign out"), role: .destructive) {
                    Task { await ai.signOutCodexAccount() }
                }
                Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .switchWorkspace(let target):
                Button(L10n.tr("Chuyển workspace", "Switch Workspace")) {
                    selecting = true
                    Task {
                        await ai.switchCodexWorkspace(to: target.id)
                        selecting = false
                    }
                }
                Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .relogin:
                Button(L10n.tr("Đăng nhập lại", "Re-sign in")) {
                    selecting = true
                    Task {
                        await ai.reloginCodexAccount()
                        selecting = false
                    }
                }
                Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .install:
                Text("Tải Codex 0.177.3 từ npm OpenAI, kiểm tra SHA512, lưu trong thư mục riêng trên \(service.hostLabel). Không sửa bản Codex có sẵn. Credential và hội thoại của kết nối này nằm trên VPS bạn chọn.")
            case .logout:
                Text("Dừng phản hồi đang chạy và đăng xuất Codex của kết nối 3012 này. Không đăng xuất ChatGPT trong Safari hoặc trên các thiết bị khác.")
            case .switchWorkspace(let target):
                Text("Chuyển sang \(target.label). Bắt đầu chat mới, giữ lịch sử cũ ở local và tải lại model. Ngữ cảnh project bạn chọn vẫn được gửi theo yêu cầu.")
            case .relogin:
                Text("Đăng xuất phiên Codex trên VPS và bắt đầu mã thiết bị mới. Chọn tài khoản/workspace mong muốn trên trang OpenAI. Bắt đầu chat mới; lịch sử cũ vẫn lưu local.")
            }
        }
        .task(id: service.challenge?.loginId) {
            while service.challenge != nil && !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
                await service.refresh()
            }
        }
    }

    @ViewBuilder
    private var sectionRows: some View {
        Text(service.hostLabel)
            .font(.caption)
            .foregroundColor(hasSSHConnection ? .secondary : .orange)
        Text("Tuỳ chọn nâng cao: chạy Codex CLI trên VPS qua SSH. (Để đăng nhập ChatGPT trực tiếp trên iPhone không cần VPS, dùng mục Tài khoản AI trên iPhone ở trên cùng.)")
            .font(.caption)
            .foregroundColor(.secondary)

        if let error = service.errorMessage {
            Text(error)
                .font(.caption)
                .foregroundColor(.orange)
        }
        if let install = service.status?.install {
            Text("Runtime: \(install.state)" + (install.bytes.map { " • \($0 / 1024 / 1024) MB" } ?? ""))
                .font(.caption)
        }

        if let account = service.status?.account, account.isChatGPT {
            Label(account.email ?? "ChatGPT account", systemImage: "checkmark.circle.fill")
                .foregroundColor(.green)
            Text("Gói hiện tại: \(account.planLabel)").font(.caption)
            Text("Workspace: \(account.workspaceName ?? "Chưa được Codex cung cấp tên")").font(.caption)
            Text("Quyền/model/hạn mức theo workspace và seat đã cấp. Đổi workspace trên Safari không tự đổi phiên Codex này.")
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
                        activeAlert = .switchWorkspace(workspace)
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
                Text("Chuyển workspace qua API thử nghiệm của Codex. Nếu tổ chức yêu cầu SSO/đăng nhập mới, dùng nút Đăng nhập lại bên dưới.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Button(L10n.tr("Dùng trong AI Chat", "Use in AI Chat")) {
                selecting = true
                Task {
                    await ai.useCodexAccount(profileID: profileID)
                    selecting = false
                }
            }
            .disabled(mutatingRPCDisabled)

            Button(L10n.tr("Đăng xuất Codex trên VPS", "Sign Out Codex on VPS"), role: .destructive) {
                activeAlert = .logout
            }
            .disabled(!hasSSHConnection || service.busy || selecting)

            Button(L10n.tr("Đăng nhập lại / Đổi tài khoản hoặc workspace", "Re-sign In / Switch Account or Workspace")) {
                activeAlert = .relogin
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
        .disabled(!hasSSHConnection || service.busy || selecting)

        Button(L10n.tr("Thiết lập Codex trên VPS", "Set Up Codex Runtime on VPS")) {
            activeAlert = .install
        }
        .disabled(mutatingRPCDisabled)

        if service.busy || selecting {
            ProgressView()
        }
    }
}
