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
            return L10n.tr("Đăng xuất \(account.displayName)?", "Sign out {0}?", values: ["\(account.displayName)"])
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
                        Text(L10n.tr("Chưa có cấu hình AI nào. Đăng nhập 1 chạm ở trên hoặc thêm nhà cung cấp bên dưới — 3012 sẽ tự tải danh sách model mới nhất.", "No AI profile yet. Sign in above or add a provider below. 3012 will load the latest models."))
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
                    Text(L10n.tr("Cấu hình AI của bạn", "Your AI profiles"))
                } footer: {
                    if !aiService.profiles.isEmpty {
                        Text(L10n.tr("Chạm để chọn dùng • Chạm biểu tượng (i) để chỉnh sửa • Vuốt trái để xoá.", "Tap to select. Use the info button to edit."))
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
                                Text(L10n.tr(level.localizedLabel(isVietnamese: true), level.localizedLabel(isVietnamese: false)))
                                    .tag(level)
                            }
                        }
                        .pickerStyle(.menu)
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
                            Text(L10n.tr("Tự chuyển AI dự phòng khi quá hạn mức (429)", "Switch providers on quota error (429)"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(L10n.tr("Khi model miễn phí báo Rate Limit / Quota, 3012 tự thử tiếp cấu hình sẵn sàng khác của bạn (không tự nhảy khỏi ChatGPT Business).", "When a free model reaches its rate or quota limit, 3012 tries another available profile without leaving ChatGPT Business."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text(L10n.tr("Tự động dự phòng (Auto-Fallback)", "Automatic fallback"))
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

                Section(L10n.tr("Thêm nhà cung cấp — Online (Khác)", "Add online provider")) {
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
                    Text(L10n.tr("Thêm nhà cung cấp — Offline", "Add offline provider"))
                } footer: {
                    Text(L10n.tr("Apple On-Device chạy hoàn toàn trên iPhone. Ollama / LM Studio chạy trên máy tính hoặc server cùng mạng Wi-Fi, không cần Internet.", "Apple runs on this iPhone. Ollama and LM Studio run on your computer or server on the same Wi-Fi network without internet."))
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

                Section(L10n.tr("Quyền riêng tư", "Privacy")) {
                    Text(L10n.tr("Mọi OAuth token và API Key lưu mã hoá trong iOS Keychain trên thiết bị. Workspace Personal và Business được cách ly riêng theo từng cấu hình và luồng chat. Kết nối API gửi trực tiếp tới nhà cung cấp bạn chọn; 3012 không vận hành máy chủ trung gian.", "OAuth tokens and API keys are encrypted in the iOS Keychain. Personal and Business workspaces are isolated by profile and chat. Requests go directly to your provider without an intermediary server run by 3012."))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle(L10n.tr("Cấu hình AI Agent", "AI Agent settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Xong", "Done")) { dismiss() }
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
                        "Stops any active generation, deletes all access/refresh tokens for {0} from iOS Keychain, and removes bound profiles.", values: ["\(account.displayName)"]))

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
                        Text(L10n.tr("Không cần khóa", "0 Key"))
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
                        Text(L10n.tr("Không cần khóa", "0 Key"))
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
                    .pickerStyle(.menu)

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
                                "Showing {0} / {1} HTTPS sources", values: ["\(entries.count)", "\(aiService.freeLLMDirectory.count)"]))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            if !aiService.freeLLMUpdatedAt.isEmpty {
                                Text(L10n.tr("Cập nhật: \(aiService.freeLLMUpdatedAt)", "Updated: {0}", values: ["\(aiService.freeLLMUpdatedAt)"]))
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
                            "Showing first 60/{0} sources — search by provider or model to narrow results.", values: ["\(entries.count)"]))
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
                        Text(L10n.tr("Không cần khóa", "0 Key"))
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
                    : L10n.tr("\(entry.models.count) model", "{0} models", values: ["\(entry.models.count)"])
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
                Text("\(profile.selectionMode.title) • \(model.isEmpty ? L10n.tr("Chưa chọn mô hình", "No model selected") : model)")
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
