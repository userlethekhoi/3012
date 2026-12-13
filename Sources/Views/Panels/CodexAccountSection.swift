import SwiftUI
import UIKit

struct CodexAccountSection: View {
    @ObservedObject var ai: AIAgentService
    @ObservedObject var service: CodexAccountService
    var profileID: UUID? = nil
    @State private var confirmInstall = false
    @State private var confirmLogout = false
    @State private var selecting = false
    @State private var pendingWorkspace: CodexWorkspace?
    @State private var confirmRelogin = false

    var body: some View {
        Section {
            Text(service.hostLabel).font(.caption).foregroundColor(.secondary)
            Text("Đăng nhập trên trang OpenAI bằng mã thiết bị. Codex chính thức lưu/refresh tài khoản trên VPS này; 3012 không nhận mật khẩu hay OAuth token.")
                .font(.caption).foregroundColor(.secondary)
            if let error = service.errorMessage { Text(error).font(.caption).foregroundColor(.orange) }
            if let install = service.status?.install {
                Text("Runtime: \(install.state)" + (install.bytes.map { " • \($0 / 1024 / 1024) MB" } ?? ""))
                    .font(.caption)
            }
            if let account = service.status?.account, account.isChatGPT {
                Label(account.email ?? "ChatGPT account", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                Text("Gói hiện tại: \(account.planLabel)").font(.caption)
                Text("Workspace: \(account.workspaceName ?? "Chưa được Codex cung cấp tên")").font(.caption)
                Text("Quyền/model/hạn mức theo workspace và seat đã cấp. Đổi workspace trên Safari không tự đổi phiên Codex này.")
                    .font(.caption).foregroundColor(.secondary)
                if let error = service.workspaceError { Text(error).font(.caption).foregroundColor(.orange) }
                if let catalog = service.workspaceCatalog {
                    ForEach(catalog.workspaces) { workspace in
                        Button {
                            pendingWorkspace = workspace
                        } label: {
                            HStack {
                                Text(workspace.label)
                                Spacer()
                                if workspace.id == catalog.selectedWorkspaceId { Image(systemName: "checkmark.circle.fill") }
                            }
                        }.disabled(workspace.id == catalog.selectedWorkspaceId)
                    }
                    Text("Chuyển workspace qua API thử nghiệm của Codex. Nếu tổ chức yêu cầu SSO/đăng nhập mới, dùng nút Đăng nhập lại bên dưới.")
                        .font(.caption).foregroundColor(.secondary)
                }
                Button(L10n.tr("Dùng trong AI Chat", "Use in AI Chat")) {
                    selecting = true
                    Task { await ai.useCodexAccount(profileID: profileID); selecting = false }
                }
                Button(L10n.tr("Đăng xuất Codex trên VPS", "Sign Out Codex on VPS"), role: .destructive) { confirmLogout = true }
                Button(L10n.tr("Đăng nhập lại / Đổi tài khoản hoặc workspace", "Re-sign In / Switch Account or Workspace")) { confirmRelogin = true }
            } else if service.status?.ready == true, service.challenge == nil {
                Button(L10n.tr("Đăng nhập bằng ChatGPT", "Sign in with ChatGPT")) { Task { await service.login() } }
            }
            if let challenge = service.challenge {
                VStack(alignment: .leading, spacing: 8) {
                    Text(challenge.userCode).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                    Button(L10n.tr("Sao chép mã", "Copy Code")) { UIPasteboard.general.string = challenge.userCode }
                    if let url = challenge.trustedURL { Link(L10n.tr("Mở trang đăng nhập OpenAI", "Open OpenAI Sign-In"), destination: url) }
                    Text(L10n.tr(
                        "Nhập mã trên trang OpenAI rồi quay lại 3012. Nếu bị chặn, kiểm tra quyền Device Code Login trong ChatGPT Security hoặc hỏi quản trị workspace.",
                        "Enter the code on OpenAI and return to 3012. If blocked, verify Device Code Login in ChatGPT Security settings."
                    ))
                        .font(.caption).foregroundColor(.secondary)
                    Button(L10n.tr("Hủy đăng nhập", "Cancel Sign-In"), role: .cancel) { Task { await service.cancelLogin() } }
                }
            }
            Button(L10n.tr("Cập nhật tài khoản", "Refresh Account")) { Task { await service.refresh() } }
            Button(L10n.tr("Thiết lập Codex trên VPS", "Set Up Codex Runtime on VPS")) { confirmInstall = true }
            if service.busy || selecting { ProgressView() }
        } header: {
            HStack { AIProviderLogo(brand: .codex); Text("ChatGPT / Codex account") }
        } footer: {
            Text("Cần VPS Linux x64/arm64, Python 3.10+, còn ít nhất 1 GB đĩa. Runtime riêng ~420 MB, không yêu cầu root/Node/npm. Dùng tài khoản SSH riêng trên VPS tin cậy. Chat dùng ngữ cảnh bạn gửi và đề xuất diff để duyệt; quyền Agent chạy lệnh là tính năng riêng.")
        }
        .disabled(service.busy || selecting || ai.isThinking)
        .alert("Cài Codex chính thức? / Install Codex?", isPresented: $confirmInstall) {
            Button("Thiết lập / Set up") { Task { await service.setup() } }
            Button("Hủy / Cancel", role: .cancel) {}
        } message: {
            Text("Tải Codex 0.177.3 từ npm OpenAI, kiểm tra SHA512, lưu trong thư mục riêng trên \(service.hostLabel). Không sửa bản Codex có sẵn. Credential và hội thoại của kết nối này nằm trên VPS bạn chọn.")
        }
        .alert("Đăng xuất tài khoản trên VPS?", isPresented: $confirmLogout) {
            Button("Đăng xuất / Sign out", role: .destructive) { Task { await ai.signOutCodexAccount() } }
            Button("Hủy / Cancel", role: .cancel) {}
        } message: { Text("Dừng phản hồi đang chạy và đăng xuất Codex của kết nối 3012 này. Không đăng xuất ChatGPT trong Safari hoặc trên các thiết bị khác.") }
        .alert("Chuyển workspace Codex?", isPresented: Binding(get: { pendingWorkspace != nil }, set: { if !$0 { pendingWorkspace = nil } })) {
            Button("Chuyển workspace") {
                guard let target = pendingWorkspace else { return }
                pendingWorkspace = nil
                selecting = true
                Task { await ai.switchCodexWorkspace(to: target.id); selecting = false }
            }
            Button("Hủy", role: .cancel) { pendingWorkspace = nil }
        } message: {
            Text("Chuyển sang \(pendingWorkspace?.label ?? ""). Bắt đầu chat mới, giữ lịch sử cũ ở local và tải lại model. Sau đó chọn Dùng trong AI Chat. Ngữ cảnh project bạn chọn vẫn được gửi theo yêu cầu.")
        }
        .alert("Đăng nhập lại để chọn workspace?", isPresented: $confirmRelogin) {
            Button("Đăng nhập lại") {
                selecting = true
                Task { await ai.reloginCodexAccount(); selecting = false }
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Đăng xuất phiên Codex trên VPS và bắt đầu mã thiết bị mới. Chọn tài khoản/workspace mong muốn trên trang OpenAI. Bắt đầu chat mới; lịch sử cũ vẫn lưu local.")
        }
        .task(id: service.challenge?.loginId) {
            while service.challenge != nil && !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
                await service.refresh()
            }
        }
    }
}
