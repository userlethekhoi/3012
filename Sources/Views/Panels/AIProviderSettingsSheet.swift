import Foundation
import SwiftUI
import UIKit

private enum FreeLLMCatalogFilter: String, CaseIterable, Identifiable {
    case keylessOnly
    case noCardOnly
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keylessOnly: return L10n.tr("Không cần Key", "No API Key")
        case .noCardOnly: return L10n.tr("Không cần Thẻ", "No Card")
        case .all: return L10n.tr("Tất cả", "All")
        }
    }
}

private enum SettingsModal: Identifiable {
    case quotaUsage
    case googleGeminiAuth
    case anthropicAuth
    case addMCPServer
    case editMCPServer(MCPServerConfig)

    var id: String {
        switch self {
        case .quotaUsage: return "quota_usage"
        case .googleGeminiAuth: return "google_gemini_auth"
        case .anthropicAuth: return "anthropic_auth"
        case .addMCPServer: return "add_mcp_server"
        case .editMCPServer(let config): return "edit_mcp_server_\(config.id.uuidString)"
        }
    }
}

private enum SettingsConfirmationAlert: Identifiable {
    case pendingWorkspaceSwitch(
        account: LocalAIAccountRecord,
        target: LocalChatGPTWorkspace,
        sourceLabel: String,
        crossesBoundary: Bool
    )
    case pendingSignOut(account: LocalAIAccountRecord)
    case codex(CodexAccountAlert)

    var id: String {
        switch self {
        case .pendingWorkspaceSwitch(let account, let target, _, _):
            return "switch-\(account.id.uuidString)-\(target.id)"
        case .pendingSignOut(let account):
            return "signout-\(account.id.uuidString)"
        case .codex(let alert):
            return "codex-\(alert.id)"
        }
    }

    var title: String {
        switch self {
        case .pendingWorkspaceSwitch:
            return L10n.tr("Chuyển Workspace ChatGPT?", "Switch ChatGPT Workspace?")
        case .pendingSignOut(let account):
            return L10n.tr("Đăng xuất \(account.displayName)?", "Sign out \(account.displayName)?")
        case .codex(let alert):
            return alert.title
        }
    }
}

/// Generic AI provider manager: users add any number of providers (online or offline),
/// store keys in the Keychain and let 3012 track each provider's newest model automatically.
public struct AIProviderSettingsSheet: View {
    @ObservedObject var aiService: AIAgentService
    @Environment(\.dismiss) private var dismiss
    @State private var editingProfileID: UUID?
    @State private var showAdvancedVPSCodex: Bool = false
    @State private var showFreeLLMCatalog: Bool = false
    @State private var activeModal: SettingsModal? = nil
    @State private var activeAlert: SettingsConfirmationAlert? = nil
    @State private var switchingAccountID: UUID? = nil
    @State private var isRunningCodexAction: Bool = false
    @State private var showCustomInstructions: Bool = false
    @State private var freeLLMFilter: FreeLLMCatalogFilter = .noCardOnly
    @State private var freeLLMSearch: String = ""

    public init(aiService: AIAgentService) {
        self.aiService = aiService
    }

    public var body: some View {
        CompatibleNavigationContainer {
            List {
                Section {
                    ActiveProviderQuotaSummaryRow(
                        activeProfile: aiService.activeProfile,
                        localAccounts: aiService.localAuth.accounts
                    ) {
                        activeModal = .quotaUsage
                    }
                }

                LocalAIAccountHubSection(
                    ai: aiService,
                    localAuth: aiService.localAuth,
                    externalBusyAccountID: switchingAccountID,
                    onOpenQuotaUsage: {
                        activeModal = .quotaUsage
                    },
                    onOpenGoogleGeminiAuth: {
                        activeModal = .googleGeminiAuth
                    },
                    onOpenAnthropicAuth: {
                        activeModal = .anthropicAuth
                    },
                    onRequestSwitchWorkspace: { account, target in
                        let transition = WorkspaceIsolationGuard.describeWorkspaceTransition(
                            from: account.selectedWorkspaceID,
                            to: target.id,
                            workspaces: account.workspaces
                        )
                        activeAlert = .pendingWorkspaceSwitch(
                            account: account,
                            target: target,
                            sourceLabel: transition.source,
                            crossesBoundary: transition.crossesBoundary
                        )
                    },
                    onRequestSignOut: { account in
                        activeAlert = .pendingSignOut(account: account)
                    }
                )

                Section {
                    if aiService.profiles.isEmpty {
                        Text("Chưa có cấu hình AI nào. Đăng nhập 1 chạm ở trên hoặc thêm nhà cung cấp bên dưới — 3012 sẽ tự tải danh sách model mới nhất.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    ForEach(aiService.profiles) { profile in
                        profileRow(profile)
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { aiService.profiles[$0].id }
                        ids.forEach { aiService.deleteProfile(id: $0) }
                    }
                } header: {
                    Text("Cấu hình AI của bạn")
                } footer: {
                    if !aiService.profiles.isEmpty {
                        Text("Chạm để chọn dùng • Chạm biểu tượng (i) để chỉnh sửa • Vuốt trái để xoá.")
                    }
                }

                Section {
                    BackgroundAIToggleRow()

                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("Mức suy nghĩ mặc định", "Default Reasoning Effort"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Picker(
                            L10n.tr("Mức suy nghĩ mặc định", "Default Reasoning Effort"),
                            selection: $aiService.reasoningEffort
                        ) {
                            ForEach(AIReasoningEffort.allCases) { level in
                                Text(level.localizedLabel(isVietnamese: AppLanguage.current == .vietnamese))
                                    .tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                        Text(reasoningEffortCaption(aiService.reasoningEffort))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)

                    DisclosureGroup(isExpanded: $showCustomInstructions) {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack(alignment: .topLeading) {
                                TextEditor(text: $aiService.customUserInstructions)
                                    .font(.system(size: 13))
                                    .frame(minHeight: 96)
                                    .padding(4)

                                if aiService.customUserInstructions.isEmpty {
                                    Text(L10n.tr(
                                        "Để trống để AI trả lời hoàn toàn tự nhiên theo mặc định...",
                                        "Leave empty for completely natural default AI replies..."
                                    ))
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(uiColor: .placeholderText))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 12)
                                    .allowsHitTesting(false)
                                }
                            }
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 0.75)
                            )

                            HStack(spacing: 8) {
                                Text(L10n.tr(
                                    "Ví dụ: phong cách code, thư viện ưa thích hoặc quy ước nhóm.",
                                    "E.g. coding style, preferred libraries, or team conventions."
                                ))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(2)

                                Spacer(minLength: 4)

                                if !aiService.customUserInstructions.isEmpty {
                                    IDEPillButton(prominence: .destructive, tint: .red) {
                                        aiService.customUserInstructions = ""
                                    } label: {
                                        Image(systemName: "xmark")
                                        Text(L10n.tr("Xoá", "Clear"))
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } label: {
                        HStack(spacing: 8) {
                            Text(L10n.tr("Hướng dẫn tuỳ chỉnh (Tuỳ chọn)", "Custom Instructions (Optional)"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(.primary)
                            Spacer(minLength: 4)
                            if !aiService.customUserInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(L10n.tr("Đang bật", "Active"))
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                                    .foregroundColor(.accentColor)
                            }
                        }
                    }
                } header: {
                    Text(L10n.tr("Chạy ngầm, Tốc độ & Tuỳ chỉnh AI", "Background, Speed & AI Customization"))
                }

                Section {
                    Toggle(isOn: $aiService.enableAutoFallback) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tự chuyển AI dự phòng khi quá hạn mức (429)")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("Khi model miễn phí báo Rate Limit / Quota, 3012 tự thử tiếp cấu hình sẵn sàng khác của bạn (không tự nhảy khỏi ChatGPT Business).")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("Tự động dự phòng (Auto-Fallback)")
                }

                Section {
                    instantZeroKeyCard

                    ForEach(AIProviderPreset.all.filter {
                        $0.isFreeTierReady && !$0.isLocal
                            && $0.id != "builtin_free_ai"
                            && $0.id != "ai_horde_free"
                    }) { preset in
                        presetButton(preset)
                    }
                } header: {
                    Text(L10n.tr("AI Miễn Phí (Sẵn dùng 0đ)", "Free AI (Zero-Cost Ready)"))
                } footer: {
                    Text(L10n.tr(
                        "Kilo AI Gateway (Free) và AI Horde dùng ngay không cần API Key hay đăng ký. GitHub Models tự dùng lại GitHub Token trong 3012. Gemini, Groq, Cerebras, OpenRouter :free đều có gói miễn phí cho lập trình viên.",
                        "Kilo AI Gateway (Free) and AI Horde work immediately with zero API key or signup. GitHub Models reuses your 3012 GitHub Token. Gemini, Groq, Cerebras, and OpenRouter :free provide developer free tiers."
                    ))
                }

                freeLLMCatalogSection

                Section("Thêm nhà cung cấp — Online (Khác)") {
                    ForEach(AIProviderPreset.all.filter {
                        !$0.isLocal && !$0.isFreeTierReady
                            && ![.codexAccount, .chatgptLocalOAuth, .githubCopilot].contains($0.format)
                    }) { preset in
                        presetButton(preset)
                    }
                }

                Section {
                    ForEach(AIProviderPreset.all.filter { $0.isLocal }) { preset in
                        presetButton(preset)
                    }
                } header: {
                    Text("Thêm nhà cung cấp — Offline")
                } footer: {
                    Text("Apple On-Device chạy hoàn toàn trên iPhone. Ollama / LM Studio chạy trên máy tính hoặc server cùng mạng Wi-Fi, không cần Internet.")
                }

                MCPServersSettingsSection(
                    onRequestAddServer: {
                        activeModal = .addMCPServer
                    },
                    onRequestEditServer: { server in
                        activeModal = .editMCPServer(server)
                    }
                )

                Section {
                    DisclosureGroup(
                        L10n.tr("Nâng cao: Codex qua VPS SSH (Tùy chọn)", "Advanced: Codex via VPS SSH (Optional)"),
                        isExpanded: $showAdvancedVPSCodex
                    ) {
                        CodexAccountSection(
                            ai: aiService,
                            service: aiService.codexAccount,
                            embedded: true,
                            externalBusy: isRunningCodexAction,
                            onRequestAlert: { codexAlert in
                                activeAlert = .codex(codexAlert)
                            }
                        )
                    }
                } footer: {
                    Text(L10n.tr(
                        "Không bắt buộc: bạn đã có thể đăng nhập ChatGPT & GitHub Copilot trực tiếp trên iPhone ở mục đầu tiên mà không cần VPS.",
                        "Optional: you can sign in to ChatGPT & GitHub Copilot directly on iPhone at the top without any VPS."
                    ))
                }

                Section("Quyền riêng tư") {
                    Text("Mọi OAuth token và API Key lưu mã hoá trong iOS Keychain trên thiết bị. Workspace Personal và Business được cách ly riêng theo từng cấu hình và luồng chat. Kết nối API gửi trực tiếp tới nhà cung cấp bạn chọn; 3012 không vận hành máy chủ trung gian.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Cấu hình AI Agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
            .compatibleNavigationDestination(
                isPresented: Binding(
                    get: { editingProfileID != nil },
                    set: { if !$0 { editingProfileID = nil } }
                )
            ) {
                if let profileID = editingProfileID {
                    AIProviderProfileEditor(aiService: aiService, profileID: profileID)
                }
            }
            .onChange(of: showFreeLLMCatalog) { expanded in
                if expanded {
                    Task { await aiService.refreshFreeLLMDirectory(force: false) }
                }
            }
            .sheet(item: $activeModal) { modal in
                switch modal {
                case .quotaUsage:
                    AIQuotaUsageSheet(aiService: aiService)
                case .googleGeminiAuth:
                    GoogleGeminiLocalAuthSheet(localAuth: aiService.localAuth)
                case .anthropicAuth:
                    AnthropicLocalAuthSheet(localAuth: aiService.localAuth)
                case .addMCPServer:
                    AddEditMCPServerSheet(existingServer: nil)
                case .editMCPServer(let config):
                    AddEditMCPServerSheet(existingServer: config)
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
                case .pendingWorkspaceSwitch(let account, let target, _, _):
                    Button(L10n.tr("Chuyển & tạo phiên chat mới", "Switch & Start Fresh Chat")) {
                        switchingAccountID = account.id
                        Task {
                            await aiService.switchLocalChatGPTWorkspace(
                                accountID: account.id,
                                toWorkspaceID: target.id
                            )
                            switchingAccountID = nil
                        }
                    }
                    Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}

                case .pendingSignOut(let account):
                    Button(L10n.tr("Đăng xuất & xoá Keychain", "Sign Out & Purge Keychain"), role: .destructive) {
                        aiService.signOutLocalAccount(accountID: account.id)
                    }
                    Button(L10n.tr("Huỷ", "Cancel"), role: .cancel) {}

                case .codex(let codexAlert):
                    CodexAccountAlertHelper.actions(
                        for: codexAlert,
                        ai: aiService,
                        service: aiService.codexAccount,
                        onBusyChanged: { busy in
                            isRunningCodexAction = busy
                        }
                    )
                }
            } message: { alert in
                switch alert {
                case .pendingWorkspaceSwitch(_, let target, let sourceLabel, let crossesBoundary):
                    let boundaryNote = crossesBoundary
                        ? L10n.tr(
                            "Chuyển ranh giới Personal ↔ Business sẽ tự động tách hồ sơ riêng và mở phiên chat mới để đảm bảo ngữ cảnh không bao giờ rò rỉ chéo.",
                            "Crossing the Personal ↔ Business boundary automatically uses an isolated profile and starts a fresh chat thread so context can never cross-leak."
                        )
                        : L10n.tr(
                            "Sẽ tạo phiên chat mới và tải lại model cho workspace mới.",
                            "A fresh chat thread will start and models will refresh for the target workspace."
                        )
                    Text("\(sourceLabel) → \(target.displayTitle)\n\n\(boundaryNote)")

                case .pendingSignOut(let account):
                    Text(L10n.tr(
                        "Dừng phản hồi đang chạy, xoá toàn bộ access/refresh token của \(account.displayName) khỏi iOS Keychain và gỡ các hồ sơ liên kết.",
                        "Stops any active generation, deletes all access/refresh tokens for \(account.displayName) from iOS Keychain, and removes bound profiles."
                    ))

                case .codex(let codexAlert):
                    Text(codexAlert.message(hostLabel: aiService.codexAccount.hostLabel))
                }
            }
        }
    }

    private var filteredFreeLLMEntries: [FreeLLMProviderEntry] {
        let query = freeLLMSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return aiService.freeLLMDirectory.filter { entry in
            switch freeLLMFilter {
            case .keylessOnly:
                guard entry.requiresNoKeyOrSignup else { return false }
            case .noCardOnly:
                guard entry.isNoCardRequired else { return false }
            case .all:
                break
            }
            guard !query.isEmpty else { return true }
            if entry.name.lowercased().contains(query) || entry.id.lowercased().contains(query) {
                return true
            }
            return entry.models.contains { $0.lowercased().contains(query) }
        }
    }

    @ViewBuilder
    private var instantZeroKeyCard: some View {
        let isKiloActive = aiService.activeProfile?.presetID == "builtin_free_ai"
        let isHordeActive = aiService.activeProfile?.presetID == "ai_horde_free"

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.green)
                Text(L10n.tr("Dùng ngay không cần API Key", "Instant Use — Zero API Key"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.green)
                Spacer()
                Text("0đ")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.green.opacity(0.16)))
                    .foregroundColor(.green)
            }

            HStack(spacing: 10) {
                AIProviderLogo(brand: .kilo, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text("Kilo Free")
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Text("0 Key")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.green.opacity(0.16)))
                            .foregroundColor(.green)
                    }
                    Text(L10n.tr(
                        "Kilo AI Gateway • 200 lượt/giờ • kilo-auto/free",
                        "Kilo AI Gateway • 200 req/hr • kilo-auto/free"
                    ))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                }
                Spacer(minLength: 6)
                IDEPillButton(prominence: isKiloActive ? .secondary : .prominent, tint: .green) {
                    aiService.ensureBuiltInFreeAIProfile(activate: true)
                } label: {
                    if isKiloActive {
                        Image(systemName: "checkmark.circle.fill")
                        Text(L10n.tr("Đang dùng", "Active"))
                    } else {
                        Text(L10n.tr("Dùng ngay", "Use Now"))
                    }
                }
            }

            Divider()

            HStack(spacing: 10) {
                AIProviderLogo(brand: .aihorde, size: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(L10n.tr("AI Horde Dự phòng", "AI Horde Backup"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Text("0 Key")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.blue.opacity(0.16)))
                            .foregroundColor(.blue)
                    }
                    Text(L10n.tr(
                        "Cụm cộng đồng miễn phí • tự dự phòng khi 429",
                        "Community volunteer queue • auto-fallback on 429"
                    ))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                }
                Spacer(minLength: 6)
                IDEPillButton(prominence: .secondary, tint: isHordeActive ? .green : .blue) {
                    aiService.ensureBuiltInBackupAIHordeProfile(activate: true)
                } label: {
                    if isHordeActive {
                        Image(systemName: "checkmark.circle.fill")
                        Text(L10n.tr("Đang dùng", "Active"))
                    } else {
                        Text(L10n.tr("Dùng ngay", "Use Now"))
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var freeLLMCatalogSection: some View {
        let entries = filteredFreeLLMEntries
        Section {
            DisclosureGroup(isExpanded: $showFreeLLMCatalog) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(L10n.tr("Bộ lọc", "Filter"), selection: $freeLLMFilter) {
                        ForEach(FreeLLMCatalogFilter.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                        TextField(
                            L10n.tr("Tìm nguồn AI hoặc model...", "Search provider or model..."),
                            text: $freeLLMSearch
                        )
                        .font(.system(size: 13))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        if !freeLLMSearch.isEmpty {
                            Button {
                                freeLLMSearch = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(8)

                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L10n.tr(
                                "Hiển thị \(entries.count) / \(aiService.freeLLMDirectory.count) nguồn HTTPS",
                                "Showing \(entries.count) / \(aiService.freeLLMDirectory.count) HTTPS sources"
                            ))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            if !aiService.freeLLMUpdatedAt.isEmpty {
                                Text(L10n.tr("Cập nhật: \(aiService.freeLLMUpdatedAt)", "Updated: \(aiService.freeLLMUpdatedAt)"))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        IDEPillButton(prominence: .secondary, tint: .blue) {
                            Task { await aiService.refreshFreeLLMDirectory(force: true) }
                        } label: {
                            if aiService.isRefreshingFreeLLMDirectory || aiService.isCheckingCloudBootstrap {
                                ProgressView()
                                    .scaleEffect(0.7)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(L10n.tr("Làm mới", "Refresh"))
                        }
                        .disabled(aiService.isRefreshingFreeLLMDirectory || aiService.isCheckingCloudBootstrap)
                    }

                    if let dirErr = aiService.freeLLMDirectoryError, !dirErr.isEmpty {
                        Text(dirErr)
                            .font(.caption2)
                            .foregroundColor(.orange)
                    }
                }
                .padding(.vertical, 4)

                if entries.isEmpty {
                    Text(L10n.tr(
                        "Không tìm thấy nguồn nào khớp bộ lọc. Thử chuyển sang 'Không cần Thẻ' hoặc bấm Làm mới.",
                        "No providers match this filter. Try 'No Card' or tap Refresh."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                } else {
                    ForEach(entries.prefix(60)) { entry in
                        freeLLMEntryRow(entry)
                    }
                    if entries.count > 60 {
                        Text(L10n.tr(
                            "Đang hiện 60/\(entries.count) nguồn đầu tiên — gõ tên hoặc model vào ô tìm kiếm để lọc nhanh.",
                            "Showing first 60/\(entries.count) sources — search by provider or model to narrow results."
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "globe")
                        .foregroundColor(.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.tr(
                            "Danh mục Free-LLM (90+ nguồn miễn phí cập nhật hằng ngày)",
                            "Free-LLM Directory (90+ Daily Free Sources)"
                        ))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.primary)
                        Text(L10n.tr(
                            "Nguồn HTTPS chuẩn OpenAI từ nejib1/Free-LLM • thêm 1 chạm",
                            "Verified HTTPS OpenAI-compatible catalog from nejib1/Free-LLM"
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 4)
                    Text("\(aiService.freeLLMDirectory.count)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.blue.opacity(0.14)))
                        .foregroundColor(.blue)
                }
            }
        }
    }

    @ViewBuilder
    private func freeLLMEntryRow(_ entry: FreeLLMProviderEntry) -> some View {
        let isKeyless = entry.requiresNoKeyOrSignup
        let rateSummary = !entry.rateLimit.isEmpty ? entry.rateLimit : entry.dailyLimit
        HStack(spacing: 10) {
            AIProviderLogo(
                brand: AIProviderBrand.provider(entry.id),
                size: 20,
                fallback: isKeyless ? "terminal" : "cloud"
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(entry.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    if isKeyless {
                        Text("0 Key")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.green.opacity(0.16)))
                            .foregroundColor(.green)
                    } else if entry.isNoCardRequired {
                        Text(L10n.tr("0 Thẻ", "No Card"))
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.blue.opacity(0.14)))
                            .foregroundColor(.blue)
                    }
                }
                let modelText = entry.models.isEmpty
                    ? L10n.tr("Tự tải /models", "Auto /models")
                    : L10n.tr("\(entry.models.count) model", "\(entry.models.count) models")
                Text(rateSummary.isEmpty ? modelText : "\(modelText) • \(rateSummary)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            IDEPillButton(prominence: isKeyless ? .prominent : .secondary, tint: isKeyless ? .green : .blue) {
                let addedID = aiService.addProfile(fromFreeLLM: entry)
                if !isKeyless {
                    editingProfileID = addedID
                }
            } label: {
                Image(systemName: "plus")
                Text(L10n.tr("Thêm", "Add"))
            }
        }
        .padding(.vertical, 2)
    }

    private func profileRow(_ profile: AIProviderProfile) -> some View {
        let isActive = aiService.activeProfile?.id == profile.id
        let model = profile.resolvedModelID
        return HStack(spacing: 10) {
            if profile.format == .githubCopilot {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.indigo)
                    .frame(width: 22, height: 22)
            } else {
                AIProviderLogo(brand: profile.displayBrand, size: 22)
            }
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .foregroundColor(isActive ? .green : .secondary)
                .font(.system(size: 17))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(profile.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    if let kind = profile.localWorkspaceKind {
                        let isBiz = (kind == WorkspaceClassification.business.rawValue)
                        let isEdu = (kind == WorkspaceClassification.edu.rawValue)
                        Text(isBiz ? "Business" : (isEdu ? "Edu" : "Personal"))
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill((isBiz ? Color.blue : (isEdu ? Color.purple : Color.green)).opacity(0.16)))
                            .foregroundColor(isBiz ? .blue : (isEdu ? .purple : .green))
                    }
                }
                Text("\(profile.selectionMode.title) • \(model.isEmpty ? "chưa chọn model" : model)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                editingProfileID = profile.id
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 17))
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            aiService.setActiveProfile(profile.id)
        }
    }

    private func reasoningEffortCaption(_ level: AIReasoningEffort) -> String {
        switch level {
        case .fast:
            return L10n.tr(
                "Nhanh: phản hồi tức thì, tiết kiệm token cho câu hỏi ngắn và chỉnh sửa nhanh.",
                "Fast: instant responses with lower token usage for quick questions and small edits."
            )
        case .balanced:
            return L10n.tr(
                "Cân bằng: mức suy luận tiêu chuẩn phù hợp đa số tác vụ lập trình hằng ngày.",
                "Balanced: standard reasoning depth suited for everyday coding tasks."
            )
        case .deep:
            return L10n.tr(
                "Sâu: dành thêm bước suy luận cho kiến trúc phức tạp, gỡ lỗi khó và refactor lớn.",
                "Deep: extended reasoning budget for complex architecture, tough bugs, and large refactors."
            )
        }
    }

    private func presetButton(_ preset: AIProviderPreset) -> some View {
        Button {
            editingProfileID = aiService.addProfile(preset: preset)
        } label: {
            HStack(spacing: 10) {
                AIProviderLogo(brand: AIProviderBrand.provider(preset.id), size: 22, fallback: preset.symbol)
                    .foregroundColor(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(preset.name)
                        .foregroundColor(.primary)
                    Text(preset.note)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
            }
        }
    }
}

// MARK: - Isolated AI Quota & Background Observer Subviews

private struct ActiveProviderQuotaSummaryRow: View {
    @ObservedObject private var quotaTracker = AIQuotaTrackerService.shared
    let activeProfile: AIProviderProfile?
    let localAccounts: [LocalAIAccountRecord]
    let onTap: () -> Void

    var body: some View {
        let _ = quotaTracker.revision
        let now = Date().timeIntervalSince1970
        let isVI = AppLanguage.current == .vietnamese
        let status = activeProfile.map {
            quotaTracker.status(for: $0, localAccounts: localAccounts)
        }
        let isLive = (status?.primarySummary.isLiveServerMetric ?? false)
            || (status?.weeklySummary.isLiveServerMetric ?? false)

        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.accentColor)
                    .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("Token & Hạn mức (Giờ / Tuần)", "Tokens & Quota (Hourly / Weekly)"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        if isLive {
                            HStack(spacing: 3) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 5, height: 5)
                                Text("Live")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundColor(.green)
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.green.opacity(0.14)))
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    if let status {
                        Text(summaryLine(status: status, now: now, isVietnamese: isVI))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)

                        if !status.policy.isUnlimitedLocal, let rawFraction = status.primarySummary.usedFraction {
                            let clamped = min(1.0, max(0.0, rawFraction))
                            let tint: Color = clamped >= 0.90 ? .red : (clamped >= 0.70 ? .orange : .green)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.secondary.opacity(0.2))
                                    Capsule()
                                        .fill(tint)
                                        .frame(width: clamped > 0 ? max(4, geo.size.width * CGFloat(clamped)) : 0)
                                }
                            }
                            .frame(height: 3.5)
                        }
                    } else {
                        Text(L10n.tr(
                            "Xem hạn mức giờ / tuần và thống kê token theo từng tài khoản",
                            "View hourly / weekly limits and token usage across accounts"
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary.opacity(0.75))
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func summaryLine(status: AIAccountQuotaStatus, now: TimeInterval, isVietnamese: Bool) -> String {
        let primary = status.primarySummary
        let weekly = status.weeklySummary

        let primaryLabel: String = {
            switch primary.window {
            case .oneHour: return isVietnamese ? "Giờ" : "1h"
            case .fiveHours: return isVietnamese ? "Phiên 5h" : "5h"
            case .oneDay: return isVietnamese ? "Ngày" : "24h"
            case .sevenDays: return isVietnamese ? "Tuần" : "7d"
            }
        }()

        let primaryPart: String = {
            if status.policy.isUnlimitedLocal {
                let tok = AIQuotaAndUsageCore.formatCompactTokens(status.hourlySummary.totalTokens)
                return isVietnamese ? "Giờ: \(tok) tok (Local)" : "1h: \(tok) tok (Local)"
            }
            if status.liveHeaderSnapshot?.primaryUsedPercent != nil,
               status.liveHeaderSnapshot?.primaryLimitRequests == nil,
               let fraction = primary.usedFraction {
                return "\(primaryLabel): \(Int((fraction * 100).rounded()))%"
            }
            if let limit = primary.requestsLimit, limit > 0 {
                return "\(primaryLabel): \(primary.requestsUsed)/\(limit)"
            }
            if let fraction = primary.usedFraction {
                return "\(primaryLabel): \(Int((fraction * 100).rounded()))%"
            }
            return "\(primaryLabel): \(AIQuotaAndUsageCore.formatCompactTokens(primary.totalTokens)) tok"
        }()

        let weeklyPart: String = {
            let label = isVietnamese ? "Tuần" : "Week"
            let tok = AIQuotaAndUsageCore.formatCompactTokens(weekly.totalTokens)
            if weekly.isLiveServerMetric, let fraction = weekly.usedFraction {
                let pct = Int((fraction * 100).rounded())
                if weekly.totalTokens > 0 {
                    return "\(label): \(tok) tok (\(pct)%)"
                }
                return "\(label): \(pct)%"
            }
            return "\(label): \(tok) tok"
        }()

        var parts = [primaryPart, weeklyPart]
        if let countdown = AIQuotaAndUsageCore.formatResetCountdown(
            resetAt: primary.resetAt,
            now: now,
            isVietnamese: isVietnamese
        ) {
            parts.append(isVietnamese ? "Làm mới: \(countdown)" : "Reset: \(countdown)")
        }
        return parts.joined(separator: " • ")
    }
}

private struct BackgroundAIToggleRow: View {
    @ObservedObject private var backgroundCoordinator = AgentBackgroundCoordinator.shared

    var body: some View {
        Toggle(isOn: $backgroundCoordinator.enableBackgroundExecution) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("Chạy ngầm AI khi thoát app", "Run AI in Background When Leaving App"))
                    .font(.system(size: 13.5, weight: .semibold))
                Text(L10n.tr(
                    "Giữ phiên AI / Agent tiếp tục chạy khi chuyển app; tự giải phóng âm thanh nền và gửi thông báo ngay khi hoàn tất.",
                    "Keeps AI / Agent alive while you switch apps; automatically releases background audio and notifies you when done."
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }
    }
}

struct AIProviderProfileEditor: View {
    @ObservedObject var aiService: AIAgentService
    let profileID: UUID

    private enum ProfileEditorSheet: String, Identifiable {
        case curlImport
        case customPostInspector

        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var draftProfile: AIProviderProfile? = nil
    @State private var apiKeyInput: String = ""
    @State private var loadedAPIKeySnapshot: String = ""
    @State private var hasLoadedKey: Bool = false
    @State private var keySaveTask: Task<Void, Never>? = nil
    @State private var keySaveGeneration: UInt64 = 0
    @State private var profileSaveTask: Task<Void, Never>? = nil
    @State private var profileSaveGeneration: UInt64 = 0
    @State private var revealKey: Bool = false
    @State private var modelSearch: String = ""
    @State private var showAllModels: Bool = false
    @State private var activeSheet: ProfileEditorSheet? = nil
    @State private var activeCodexAlert: CodexAccountAlert? = nil
    @State private var isRunningCodexAction: Bool = false
    @State private var curlImportText: String = ""
    @State private var curlImportAutoPlaceholders: Bool = true
    @State private var curlImportError: String? = nil
    @State private var templateNotice: String? = nil

    private let templateTokens: [String] = [
        "{{model}}",
        "{{messages}}",
        "{{responses_input}}",
        "{{gemini_contents}}",
        "{{prompt}}",
        "{{system}}",
        "{{stream}}",
        "{{api_key}}"
    ]

    private var editableManualFormats: [AIAPIFormat] {
        AIAPIFormat.allCases.filter {
            ![.appleOnDevice, .codexAccount, .chatgptLocalOAuth, .githubCopilot].contains($0)
        }
    }

    var body: some View {
        Form {
            if let binding = profileBinding {
                let format = binding.wrappedValue.format
                if format == .codexAccount {
                    CodexAccountSection(
                        ai: aiService,
                        service: aiService.codexAccount,
                        profileID: profileID,
                        externalBusy: isRunningCodexAction,
                        onRequestAlert: { codexAlert in
                            activeCodexAlert = codexAlert
                        }
                    )
                    Section("Model Codex") {
                        TextField("Tên hiển thị", text: binding.name)
                        if binding.wrappedValue.cachedModels.isEmpty {
                            Text(L10n.tr("Chưa tải được danh sách model Codex. Hãy kết nối SSH và bấm Cập nhật model.", "No Codex models loaded yet. Connect SSH and tap Refresh."))
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        } else {
                            Picker("Model", selection: binding.fixedModelID) {
                                ForEach(binding.wrappedValue.cachedModels, id: \.id) { model in
                                    Text(model.displayName).tag(model.id)
                                }
                            }
                        }
                        Button("Cập nhật model theo tài khoản") {
                            Task { await aiService.refreshModels(for: profileID) }
                        }
                        .disabled(aiService.isRefreshing(profileID))
                    }
                    accountProfileActionSection
                } else if format == .chatgptLocalOAuth || format == .githubCopilot {
                    localManagedAccountEditor(binding)
                } else {
                    editorContent(binding)
                }
            } else {
                Text("Cấu hình này đã bị xoá.")
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle(draftProfile?.name ?? aiService.profile(id: profileID)?.name ?? "Cấu hình")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let profile = aiService.profile(id: profileID) {
                draftProfile = profile
                // Load ONLY this profile's dedicated Keychain entry (never copy/pin GitHubAccountService live token!).
                hasLoadedKey = false
                let loadedKey = KeychainVault.loadString(forKey: profile.keychainAccount) ?? ""
                loadedAPIKeySnapshot = loadedKey
                apiKeyInput = loadedKey
                hasLoadedKey = true
            }
        }
        .onDisappear {
            flushPendingSaves()
        }
        .onChange(of: apiKeyInput) { newValue in
            guard hasLoadedKey else { return }
            if newValue == loadedAPIKeySnapshot {
                keySaveGeneration &+= 1
                keySaveTask?.cancel()
                keySaveTask = nil
                return
            }
            scheduleKeySave(newValue)
        }
        .onChange(of: aiService.profile(id: profileID)?.lastModelRefresh) { _ in
            syncRefreshedModelMetadata()
        }
        .onChange(of: aiService.profile(id: profileID)?.cachedModels.count) { _ in
            syncRefreshedModelMetadata()
        }
        .onChange(of: aiService.profile(id: profileID)?.fixedModelID) { newFixed in
            guard let newFixed, var current = draftProfile,
                  profileSaveTask == nil,
                  current.fixedModelID != newFixed else { return }
            current.fixedModelID = newFixed
            if let serviceMode = aiService.profile(id: profileID)?.selectionMode {
                current.selectionMode = serviceMode
            }
            draftProfile = current
        }
        .onChange(of: aiService.profile(id: profileID)?.selectionMode) { newMode in
            guard let newMode, var current = draftProfile,
                  profileSaveTask == nil,
                  current.selectionMode != newMode else { return }
            current.selectionMode = newMode
            draftProfile = current
        }
        .onChange(of: activeSheet) { newSheet in
            if newSheet != .curlImport {
                curlImportText = ""
                curlImportError = nil
            }
        }
        .task {
            guard let profile = aiService.profile(id: profileID),
                  shouldAutoRefreshModels(profile) else { return }
            await aiService.refreshModels(for: profileID, announceChanges: false)
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .curlImport:
                curlImportModal
            case .customPostInspector:
                if let rawProfile = aiService.profile(id: profileID) {
                    let hydrated = aiService.hydratedProfile(rawProfile)
                    let cfg = hydrated.customPostConfig ?? AICustomPostConfig(endpointURL: hydrated.baseURL)
                    AICustomPostInspectorSheet(
                        config: cfg,
                        apiKey: apiKeyInput,
                        model: hydrated.resolvedModelID,
                        temperature: hydrated.useCustomTemperature ? hydrated.temperature : nil,
                        maxOutputTokens: hydrated.maxOutputTokens,
                        autoRunOnAppear: true
                    )
                }
            }
        }
        .alert(
            activeCodexAlert?.title ?? "",
            isPresented: Binding(
                get: { activeCodexAlert != nil },
                set: { if !$0 { activeCodexAlert = nil } }
            ),
            presenting: activeCodexAlert
        ) { codexAlert in
            CodexAccountAlertHelper.actions(
                for: codexAlert,
                ai: aiService,
                service: aiService.codexAccount,
                onBusyChanged: { busy in
                    isRunningCodexAction = busy
                }
            )
        } message: { codexAlert in
            Text(codexAlert.message(hostLabel: aiService.codexAccount.hostLabel))
        }
    }

    private func shouldAutoRefreshModels(_ profile: AIProviderProfile) -> Bool {
        guard profile.cachedModels.isEmpty,
              profile.format != .customPost,
              profile.format != .appleOnDevice,
              profile.format != .codexAccount else {
            return false
        }
        let cleanBase = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if profile.format != .chatgptLocalOAuth && profile.format != .githubCopilot {
            if cleanBase.isEmpty || cleanBase == "https://" || cleanBase == "http://"
                || cleanBase.contains("api.example.com")
                || cleanBase.contains("192.168.1.10") {
                return false
            }
        }
        return aiService.isProfileReadyForRequest(profile)
    }

    private func syncRefreshedModelMetadata() {
        guard let live = aiService.profile(id: profileID) else { return }
        if var current = draftProfile {
            current.cachedModels = live.cachedModels
            current.lastModelRefresh = live.lastModelRefresh
            current.fixedModelID = live.fixedModelID
            current.selectionMode = live.selectionMode
            draftProfile = current
        } else {
            draftProfile = live
        }
    }

    private func scheduleKeySave(_ value: String) {
        keySaveTask?.cancel()
        keySaveGeneration &+= 1
        let generation = keySaveGeneration
        keySaveTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            guard !Task.isCancelled, self.keySaveGeneration == generation else { return }
            aiService.setAPIKey(value, for: profileID)
            self.loadedAPIKeySnapshot = value
            if self.keySaveGeneration == generation {
                self.keySaveTask = nil
            }
        }
    }

    private func scheduleProfileSave(_ updated: AIProviderProfile) {
        draftProfile = updated
        profileSaveTask?.cancel()
        profileSaveGeneration &+= 1
        let generation = profileSaveGeneration
        profileSaveTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            guard !Task.isCancelled, self.profileSaveGeneration == generation else { return }
            aiService.updateProfile(updated)
            if self.profileSaveGeneration == generation {
                self.profileSaveTask = nil
            }
        }
    }

    private func commitProfileImmediately(_ updated: AIProviderProfile) {
        profileSaveGeneration &+= 1
        profileSaveTask?.cancel()
        profileSaveTask = nil
        draftProfile = updated
        aiService.updateProfile(updated)
    }

    private func flushPendingSaves() {
        if keySaveTask != nil {
            keySaveGeneration &+= 1
            keySaveTask?.cancel()
            keySaveTask = nil
            if hasLoadedKey && apiKeyInput != loadedAPIKeySnapshot {
                aiService.setAPIKey(apiKeyInput, for: profileID)
                loadedAPIKeySnapshot = apiKeyInput
            }
        }
        if profileSaveTask != nil {
            profileSaveGeneration &+= 1
            profileSaveTask?.cancel()
            profileSaveTask = nil
            if let draft = draftProfile {
                aiService.updateProfile(draft)
            }
        }
    }

    /// Debounced binding over local draft state so typing in text fields never hammers disk/Keychain,
    /// while background model refreshes merge cleanly via `syncRefreshedModelMetadata()`.
    private var profileBinding: Binding<AIProviderProfile>? {
        guard let fallback = draftProfile ?? aiService.profile(id: profileID) else { return nil }
        return Binding(
            get: { draftProfile ?? aiService.profile(id: profileID) ?? fallback },
            set: { scheduleProfileSave($0) }
        )
    }

    @ViewBuilder
    private var accountProfileActionSection: some View {
        Section {
            IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                flushPendingSaves()
                aiService.setActiveProfile(profileID)
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                    Text("Dùng cấu hình này")
                }
            }
            .padding(.vertical, 2)

            IDEActionButton(prominence: .destructive, tint: .red, fullWidth: true, compact: true) {
                keySaveGeneration &+= 1
                profileSaveGeneration &+= 1
                keySaveTask?.cancel()
                keySaveTask = nil
                profileSaveTask?.cancel()
                profileSaveTask = nil
                aiService.deleteProfile(id: profileID)
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                    Text("Xoá cấu hình")
                }
            }
        }
    }

    @ViewBuilder
    private func localManagedAccountEditor(_ p: Binding<AIProviderProfile>) -> some View {
        let profile = p.wrappedValue
        Section(L10n.tr("Tài khoản AI trên iPhone", "On-Device AI Account")) {
            TextField("Tên hiển thị", text: p.name)
            HStack {
                Text(L10n.tr("Giao thức", "Protocol"))
                Spacer()
                Text(profile.format.displayName)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if profile.format == .chatgptLocalOAuth {
                let wsTitle = profile.localWorkspaceName ?? L10n.tr("Mặc định", "Default")
                let isBiz = profile.localWorkspaceKind == WorkspaceClassification.business.rawValue
                let isEdu = profile.localWorkspaceKind == WorkspaceClassification.edu.rawValue
                HStack {
                    Text("Workspace")
                    Spacer()
                    Text(wsTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(isBiz ? .blue : (isEdu ? .purple : .green))
                        .lineLimit(1)
                }
                Text(L10n.tr(
                    "Cấu hình này bị khoá cứng vào Workspace trên để bảo vệ cách ly Personal ↔ Business. Để đổi Workspace, dùng mục Tài khoản AI trên iPhone ở màn hình trước.",
                    "This profile is pinned to the workspace above for strict Personal ↔ Business isolation. Use the On-Device AI Accounts section to switch workspaces."
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }

        modelManagementSections(p, profile: profile)
        accountProfileActionSection
    }

    private func formatBinding(_ p: Binding<AIProviderProfile>) -> Binding<AIAPIFormat> {
        Binding(
            get: { p.wrappedValue.format },
            set: { newFormat in
                var updated = p.wrappedValue
                updated.format = newFormat
                if newFormat == .customPost {
                    if updated.customPostConfig == nil {
                        updated.customPostConfig = AICustomPostConfig(endpointURL: updated.baseURL)
                    }
                    if updated.fixedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        updated.selectionMode = .fixed
                    }
                }
                p.wrappedValue = updated
            }
        )
    }

    private func customPostConfigBinding(_ p: Binding<AIProviderProfile>) -> Binding<AICustomPostConfig> {
        Binding(
            get: { p.wrappedValue.customPostConfig ?? AICustomPostConfig(endpointURL: p.wrappedValue.baseURL) },
            set: { newCfg in
                var updated = p.wrappedValue
                updated.customPostConfig = newCfg
                let cleanURL = newCfg.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanURL.isEmpty {
                    updated.baseURL = cleanURL
                }
                p.wrappedValue = updated
            }
        )
    }

    private func headerStringBinding(
        _ cfg: Binding<AICustomPostConfig>,
        id: UUID,
        keyPath: WritableKeyPath<AICustomHeaderItem, String>
    ) -> Binding<String> {
        Binding(
            get: { cfg.wrappedValue.headers.first(where: { $0.id == id })?[keyPath: keyPath] ?? "" },
            set: { newValue in
                var copy = cfg.wrappedValue
                if let idx = copy.headers.firstIndex(where: { $0.id == id }) {
                    copy.headers[idx][keyPath: keyPath] = newValue
                    if !copy.headers[idx].isSecret && AICustomHeaderItem.looksSensitive(headerName: copy.headers[idx].key, value: copy.headers[idx].value) {
                        copy.headers[idx].isSecret = true
                    }
                    cfg.wrappedValue = copy
                }
            }
        )
    }

    private func headerBoolBinding(
        _ cfg: Binding<AICustomPostConfig>,
        id: UUID,
        keyPath: WritableKeyPath<AICustomHeaderItem, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { cfg.wrappedValue.headers.first(where: { $0.id == id })?[keyPath: keyPath] ?? false },
            set: { newValue in
                var copy = cfg.wrappedValue
                if let idx = copy.headers.firstIndex(where: { $0.id == id }) {
                    copy.headers[idx][keyPath: keyPath] = newValue
                    cfg.wrappedValue = copy
                }
            }
        )
    }

    @ViewBuilder
    private func editorContent(_ p: Binding<AIProviderProfile>) -> some View {
        let profile = p.wrappedValue
        let isApple = profile.format == .appleOnDevice
        let isCustomPost = profile.format == .customPost

        Section("Kết nối") {
            TextField("Tên hiển thị", text: p.name)
            Picker("Logo hiển thị / Provider logo", selection: p.brandID) {
                Text("Tự động / Automatic").tag(nil as String?)
                ForEach(AIProviderBrand.allCases, id: \.rawValue) { brand in
                    HStack { AIProviderLogo(brand: brand); Text(brand.displayName) }.tag(Optional(brand.rawValue))
                }
            }
            Text("Logo chỉ nhận diện kết nối bạn cấu hình. Giao thức, quyền tài khoản và nơi xử lý vẫn theo cấu hình bên dưới.").font(.caption).foregroundColor(.secondary)

            if isApple {
                let status = AIProviderClient.appleOnDeviceStatus()
                Label(status.detail, systemImage: status.available ? "checkmark.seal" : "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundColor(status.available ? .green : .orange)
            } else {
                if !isCustomPost {
                    TextField("Base URL", text: p.baseURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.system(size: 13, design: .monospaced))
                }

                Picker("Định dạng API", selection: formatBinding(p)) {
                    ForEach(editableManualFormats) { format in
                        Text(format.displayName).tag(format)
                    }
                }

                HStack {
                    Group {
                        if revealKey {
                            TextField(
                                isCustomPost ? "API Key (biến {{api_key}}, tùy chọn)" : (profile.requiresAPIKey ? "API Key" : "API Key (không bắt buộc)"),
                                text: $apiKeyInput
                            )
                        } else {
                            SecureField(
                                isCustomPost ? "API Key (biến {{api_key}}, tùy chọn)" : (profile.requiresAPIKey ? "API Key" : "API Key (không bắt buộc)"),
                                text: $apiKeyInput
                            )
                        }
                    }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.system(size: 13, design: .monospaced))

                    Button {
                        revealKey.toggle()
                    } label: {
                        Image(systemName: revealKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                }

                if profile.presetID == "github_models" && apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L10n.tr(
                        "Đang tự dùng GitHub Token từ tài khoản GitHub đang đăng nhập trong 3012 (chỉ nhập ở trên nếu muốn ghi đè PAT riêng).",
                        "Automatically reusing your active 3012 GitHub account token (enter a PAT above only to override)."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                } else if (profile.presetID == "builtin_free_ai" || profile.presetID == "ai_horde_free" || profile.allowKeylessAccess)
                            && apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L10n.tr(
                        "Không cần API Key — cấu hình này sẵn dùng ngay lập tức (chỉ nhập key nếu bạn muốn dùng key riêng).",
                        "No API key required — ready to use immediately (enter a key only if you want to override)."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
            }
        }

        if isCustomPost {
            customPostSections(p)
        }

        if !isApple && !isCustomPost {
            modelManagementSections(p, profile: profile)
        }

        if !isApple {
            if isCustomPost {
                Section {
                    DisclosureGroup("Tuỳ chọn lấy danh sách model (/models)") {
                        modelControlsOnly(p, profile: profile)
                    }
                }
            }

            Section("Nâng cao") {
                if profile.format == .anthropic {
                    Toggle(isOn: p.enablePromptCaching) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Anthropic Prompt Caching", "Anthropic Prompt Caching"))
                            Text(L10n.tr("Tự gắn cache_control cho ngữ cảnh project, giảm đến 90% phí input token.", "Caches system/project context with ephemeral cache_control, cutting repeat input token cost up to 90%."))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                Toggle("Tuỳ chỉnh temperature", isOn: p.useCustomTemperature)
                if profile.useCustomTemperature {
                    HStack {
                        Slider(value: p.temperature, in: 0...2, step: 0.1)
                        Text(String(format: "%.1f", profile.temperature))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 32)
                    }
                }
                Stepper("Max output tokens: \(profile.maxOutputTokens)", value: p.maxOutputTokens, in: 1024...128_000, step: 1024)
            }
        }

        accountProfileActionSection
    }

    @ViewBuilder
    private func customPostSections(_ p: Binding<AIProviderProfile>) -> some View {
        let cfg = customPostConfigBinding(p)

        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Endpoint URL (POST)")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                TextField("https://api.example.com/v1/chat/completions", text: cfg.endpointURL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.system(size: 12.5, design: .monospaced))
            }
            .padding(.vertical, 2)

            HStack(spacing: 8) {
                IDEActionButton(prominence: .secondary, tint: .blue, fullWidth: true, compact: true) {
                    curlImportError = nil
                    activeSheet = .curlImport
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.doc")
                        Text("Import cURL / HTTP")
                    }
                }

                IDEActionButton(prominence: .prominent, tint: .green, fullWidth: true, compact: true) {
                    flushPendingSaves()
                    activeSheet = .customPostInspector
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                        Text("Test & Inspect")
                    }
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Custom POST Endpoint")
        } footer: {
            Text("Tự cấu hình trực tiếp request POST của bạn (URL, Header, Body JSON). 3012 chỉ gửi đúng thông tin bạn cấu hình và dùng User-Agent trung thực, không giả mạo ứng dụng khác.")
        }

        Section {
            ForEach(cfg.wrappedValue.headers) { header in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Toggle("", isOn: headerBoolBinding(cfg, id: header.id, keyPath: \.isEnabled))
                            .labelsHidden()
                        TextField("Header Name (vd: Authorization)", text: headerStringBinding(cfg, id: header.id, keyPath: \.key))
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button {
                            var copy = cfg.wrappedValue
                            if let idx = copy.headers.firstIndex(where: { $0.id == header.id }) {
                                copy.headers[idx].isSecret.toggle()
                                cfg.wrappedValue = copy
                            }
                        } label: {
                            Image(systemName: header.isSecret ? "lock.fill" : "lock.open")
                                .font(.system(size: 13))
                                .foregroundColor(header.isSecret ? .green : .secondary)
                        }
                        .buttonStyle(.borderless)
                        Button(role: .destructive) {
                            var copy = cfg.wrappedValue
                            copy.headers.removeAll { $0.id == header.id }
                            cfg.wrappedValue = copy
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 13))
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.borderless)
                    }

                    if header.isSecret {
                        SecureField("Secret Value (lưu trong Keychain)", text: headerStringBinding(cfg, id: header.id, keyPath: \.value))
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    } else {
                        TextField("Value (hỗ trợ {{api_key}})", text: headerStringBinding(cfg, id: header.id, keyPath: \.value))
                            .font(.system(size: 12, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
                .padding(.vertical, 3)
            }

            HStack(spacing: 8) {
                IDEPillButton(prominence: .secondary, tint: .blue) {
                    var copy = cfg.wrappedValue
                    copy.headers.append(AICustomHeaderItem(key: "X-Custom-Header", value: "", isSecret: false, isEnabled: true))
                    cfg.wrappedValue = copy
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                        Text("Thêm Header")
                    }
                }

                Spacer()

                if cfg.wrappedValue.headers.contains(where: { $0.isSecret }) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.shield")
                        Text("Secret lưu Keychain")
                    }
                    .font(.caption2)
                    .foregroundColor(.green)
                }
            }
        } header: {
            Text("Headers HTTP")
        }

        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    IDEPillButton(prominence: .prominent, tint: .blue) {
                        var copy = cfg.wrappedValue
                        var detected = ""
                        copy.bodyTemplate = AICurlAndRawRequestParser.injectTemplatePlaceholders(
                            in: copy.bodyTemplate,
                            detectedModel: &detected
                        )
                        if !detected.isEmpty && copy.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            copy.defaultModel = detected
                        }
                        cfg.wrappedValue = copy
                        if !detected.isEmpty && p.wrappedValue.fixedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            var updated = p.wrappedValue
                            updated.fixedModelID = detected
                            updated.selectionMode = .fixed
                            p.wrappedValue = updated
                        }
                        templateNotice = "Đã tự gắn biến {{...}} vào JSON Body."
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "curlybraces")
                            Text("Tự gắn biến {{...}}")
                        }
                    }

                    ForEach(templateTokens, id: \.self) { token in
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            UIPasteboard.general.string = token
                            templateNotice = "Đã copy \(token) — chạm vào Body để dán."
                        } label: {
                            Text(token)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            if let notice = templateNotice {
                Text(notice)
                    .font(.caption2)
                    .foregroundColor(.green)
            }

            TextEditor(text: cfg.bodyTemplate)
                .font(.system(size: 12, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(minHeight: 160)
                .padding(4)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 0.75)
                )

            HStack {
                IDEPillButton(prominence: .secondary, tint: .secondary) {
                    var copy = cfg.wrappedValue
                    copy.bodyTemplate = AICustomPostConfig.defaultBodyTemplate
                    cfg.wrappedValue = copy
                    templateNotice = "Đã khôi phục Body JSON mặc định."
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.backward")
                        Text("Mẫu mặc định")
                    }
                }
                Spacer()
            }
        } header: {
            Text("Body JSON Template")
        } footer: {
            Text("Chạm 'Tự gắn biến' để tự đổi model/messages/input/contents/stream thành placeholder động, hoặc chạm từng biến để copy.")
        }

        Section {
            TextField("Model ID mặc định (khi trống)", text: manualModelBinding(p))
                .font(.system(size: 13, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            TextField("Default Model fallback", text: cfg.defaultModel)
                .font(.system(size: 12.5, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            Toggle("Server-Sent Events (SSE Streaming)", isOn: cfg.useSSEResponse)
            Toggle("Cho phép gửi dù chưa điền Model ID", isOn: cfg.allowEmptyModel)

            VStack(alignment: .leading, spacing: 4) {
                Text("Stream Delta Path")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                TextField("choices.0.delta.content", text: cfg.streamDeltaPath)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Fallback Delta Path")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                TextField("delta", text: cfg.streamEventTextFallback)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Non-stream Response Path")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                TextField("choices.0.message.content", text: cfg.responsePath)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
        } header: {
            Text("Phân tích Response & Streaming")
        } footer: {
            Text("Đường dẫn dot-path ngăn cách bằng dấu chấm, ví dụ: choices.0.delta.content, output_text, candidates.0.content.parts.0.text, hoặc content.0.text.")
        }
    }

    @ViewBuilder
    private func modelManagementSections(_ p: Binding<AIProviderProfile>, profile: AIProviderProfile) -> some View {
        Section {
            modelControlsOnly(p, profile: profile)
        } header: {
            Text("Model")
        } footer: {
            Text("Mới nhất: 3012 tự tải danh sách model trực tiếp từ nhà cung cấp (mỗi 6 giờ hoặc khi bạn bấm kiểm tra) và luôn dùng model mới nhất — khi nhà cung cấp ra model mới, app tự chuyển sang mà không cần cập nhật app. Cố định: luôn dùng đúng model bạn chọn.")
        }

        Section {
            TextField("Tìm model...", text: $modelSearch)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            TextField("Hoặc nhập tay model ID", text: manualModelBinding(p))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.system(size: 13, design: .monospaced))

            Toggle("Hiện cả model không phải chat", isOn: $showAllModels)

            let models = visibleModels(profile)
            if models.isEmpty {
                Text(profile.cachedModels.isEmpty ? "Chưa có danh sách — nhập API Key rồi bấm kiểm tra model." : "Không có model nào khớp bộ lọc.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            ForEach(models.prefix(200)) { model in
                Button {
                    var updated = p.wrappedValue
                    updated.selectionMode = .fixed
                    updated.fixedModelID = model.id
                    commitProfileImmediately(updated)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.id)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundColor(.primary)
                            if model.displayName != model.id || model.contextWindow != nil {
                                Text(modelSubtitle(model))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        if profile.selectionMode == .fixed && profile.fixedModelID == model.id {
                            Image(systemName: "checkmark")
                                .foregroundColor(.green)
                        } else if profile.selectionMode != .fixed && profile.resolvedModelID == model.id {
                            Text("Auto")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.green)
                        }
                    }
                }
            }
        } header: {
            Text("Danh sách model từ nhà cung cấp")
        } footer: {
            Text("Sắp xếp từ mới nhất đến cũ nhất. Chạm một model để cố định dùng model đó.")
        }
    }

    @ViewBuilder
    private func modelControlsOnly(_ p: Binding<AIProviderProfile>, profile: AIProviderProfile) -> some View {
        Picker("Chế độ", selection: p.selectionMode) {
            ForEach(AIModelSelectionMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)

        HStack {
            Text("Đang dùng")
            Spacer()
            Text(profile.resolvedModelID.isEmpty ? "chưa chọn" : profile.resolvedModelID)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(profile.resolvedModelID.isEmpty ? .orange : .green)
                .lineLimit(1)
                .truncationMode(.middle)
        }

        TextField("Lọc model (vd: claude, gpt, openai/)", text: p.modelFilter)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .font(.system(size: 13, design: .monospaced))

        Button {
            flushPendingSaves()
            Task { await aiService.refreshModels(for: profileID) }
        } label: {
            HStack {
                Label("Kiểm tra & tải model mới nhất", systemImage: "arrow.clockwise")
                Spacer()
                if aiService.isRefreshing(profileID) {
                    ProgressView()
                }
            }
        }
        .disabled(aiService.isRefreshing(profileID))

        if let message = aiService.lastRefreshMessage[profileID] {
            Text(message)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        if let date = profile.lastModelRefresh {
            Text("Cập nhật lần cuối: \(date.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private var curlImportModal: some View {
        CompatibleNavigationContainer {
            Form {
                Section {
                    TextEditor(text: $curlImportText)
                        .font(.system(size: 12, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: 220)
                } header: {
                    Text("Dán lệnh cURL hoặc Raw HTTP POST")
                } footer: {
                    Text("Hỗ trợ lệnh curl (-X POST, -H, -d, --data-raw) hoặc Raw HTTP captured request (POST /v1/... HTTP/1.1 + Headers + JSON Body).")
                }

                Section {
                    Toggle("Tự gắn {{model}}, {{messages}}, {{stream}}...", isOn: $curlImportAutoPlaceholders)
                }

                if let err = curlImportError {
                    Section {
                        Text(err)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section {
                    IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                        applyCurlImport()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "curlybraces")
                            Text("Phân tích & Áp dụng Request")
                        }
                    }
                    .disabled(curlImportText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Import cURL / Raw HTTP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") {
                        curlImportText = ""
                        curlImportError = nil
                        activeSheet = nil
                    }
                }
            }
        }
    }

    private func applyCurlImport() {
        guard let parsed = AICurlAndRawRequestParser.parse(curlImportText, injectPlaceholders: curlImportAutoPlaceholders) else {
            curlImportError = "Không đọc được lệnh curl hoặc raw HTTP POST. Kiểm tra lại cú pháp và thử dán lại."
            return
        }
        guard var current = draftProfile ?? aiService.profile(id: profileID) else {
            curlImportText = ""
            activeSheet = nil
            return
        }
        current.format = .customPost
        current.customPostConfig = parsed.config
        current.baseURL = parsed.config.endpointURL
        if !parsed.detectedModel.isEmpty {
            current.fixedModelID = parsed.detectedModel
            current.selectionMode = .fixed
        }
        commitProfileImmediately(current)
        curlImportText = ""
        curlImportError = nil
        templateNotice = "Đã import request từ \(parsed.config.endpointURL)"
        activeSheet = nil
    }

    private func manualModelBinding(_ p: Binding<AIProviderProfile>) -> Binding<String> {
        Binding(
            get: { p.wrappedValue.fixedModelID },
            set: { newValue in
                var updated = p.wrappedValue
                updated.fixedModelID = newValue
                if !newValue.trimmingCharacters(in: .whitespaces).isEmpty {
                    updated.selectionMode = .fixed
                }
                p.wrappedValue = updated
            }
        )
    }

    private func visibleModels(_ profile: AIProviderProfile) -> [AIModelInfo] {
        let base: [AIModelInfo]
        if showAllModels {
            base = profile.cachedModels.sorted { AIModelRanker.isNewer($0, than: $1) }
        } else {
            base = AIModelRanker.rankedCandidates(
                from: profile.cachedModels,
                presetID: profile.presetID,
                filter: profile.modelFilter,
                format: profile.format
            )
        }
        let query = modelSearch.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter { ($0.id + " " + $0.displayName).lowercased().contains(query) }
    }

    private func modelSubtitle(_ model: AIModelInfo) -> String {
        var parts: [String] = []
        if model.displayName != model.id { parts.append(model.displayName) }
        if let ctx = model.contextWindow { parts.append("\(ctx / 1000)K context") }
        if let date = model.createdAt { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: " • ")
    }
}
