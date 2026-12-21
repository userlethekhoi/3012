import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - 1. Minimal 44pt Studio Top Bar

    func topNavigationBar(theme: StudioAIChatTheme) -> some View {
        let isApplyingCheckpoint = projectAgent.isApplying || workspace.isApplyingAgentCheckpoint
        return HStack(spacing: 0) {
            // Left: Sidebar / History Drawer (28x28pt)
            StudioIconChipButton(
                systemImage: "line.3.horizontal",
                theme: theme,
                size: 44,
                iconSize: 17,
                weight: .medium,
                tint: theme.textPrimary,
                showsBackground: false,
                isDisabled: isApplyingCheckpoint,
                accessibilityLabel: preferences.tr("Lịch sử đoạn chat", "Chat History")
            ) {
                guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                appInteractions.lightHaptic()
                dismissKeyboard()
                withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                    showHistoryDrawer.toggle()
                }
            }

            Spacer(minLength: 4)

            // Center: 30pt Translucent Model & Quota Pill
            centeredModelSelectorPill(theme: theme)

            Spacer(minLength: 4)

            // Right: New Chat + Optional iPad Split/Expand + 28pt Minimize/Close Chip
            HStack(spacing: 0) {
                StudioIconChipButton(
                    systemImage: "square.and.pencil",
                    theme: theme,
                    size: 44,
                    iconSize: 17,
                    weight: .medium,
                    tint: theme.textPrimary,
                    showsBackground: false,
                    isDisabled: isApplyingCheckpoint,
                    accessibilityLabel: preferences.tr("Đoạn chat mới", "New Chat")
                ) {
                    guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                    appInteractions.lightHaptic()
                    startFreshChat()
                }

                if let onToggleFullScreen {
                    StudioIconChipButton(
                        systemImage: isFullScreenMode
                            ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.up.left.and.arrow.down.right",
                        theme: theme,
                        size: 44,
                        iconSize: 17,
                        weight: .medium,
                        tint: theme.textPrimary,
                        showsBackground: false,
                        accessibilityLabel: isFullScreenMode
                            ? preferences.tr("Thu gọn khung chia đôi", "Switch to Split View")
                            : preferences.tr("Mở toàn màn hình", "Expand Full Screen")
                    ) {
                        onToggleFullScreen()
                    }
                }

                // 28pt Minimize (when running in background) or Close (when idle)
                StudioIconChipButton(
                    systemImage: isBusy ? "chevron.down" : "xmark",
                    theme: theme,
                    size: 44,
                    iconSize: 17,
                    weight: .semibold,
                    tint: isBusy ? theme.accent : theme.textPrimary,
                    showsBackground: false,
                    accessibilityLabel: isBusy
                        ? preferences.tr("Thu nhỏ (Agent tiếp tục chạy ngầm)", "Minimize (Agent continues in background)")
                        : preferences.tr("Quay lại trình soạn thảo Code", "Return to Code Editor")
                ) {
                    appInteractions.lightHaptic()
                    dismissKeyboard()
                    onClose()
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 52)
        .background(theme.canvas)
        .sheet(isPresented: $showAgentModels) {
            AgentModelBrowser(service: aiService)
        }
    }

    private func centeredModelSelectorPill(theme: StudioAIChatTheme) -> some View {
        Menu {
            if !aiService.modelName.isEmpty {
                Section(activeProviderTitle) { Text(aiService.modelName) }
            }
            if !aiService.profiles.isEmpty {
                Section(preferences.tr("Nhà cung cấp", "Providers")) {
                    ForEach(aiService.profiles) { profile in
                        Button {
                            dismissKeyboard()
                            if aiService.activeProfile?.id != profile.id {
                                stopActiveGeneration()
                            }
                            aiService.setActiveProfile(profile.id)
                        } label: {
                            HStack {
                                AIProviderLogo(brand: profile.displayBrand)
                                Text(AIChatBrandingHelper.sanitizedName(profile.name))
                                if aiService.activeProfile?.id == profile.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            if let active = aiService.activeProfile {
                let candidates = AIModelRanker.rankedCandidates(
                    from: active.cachedModels,
                    presetID: active.presetID,
                    filter: active.modelFilter,
                    format: active.format
                )
                if !candidates.isEmpty {
                    Button {
                        dismissKeyboard()
                        showAgentModels = true
                    } label: {
                        Label(AgentModelBrowser.title, systemImage: "magnifyingglass")
                    }
                    Section(preferences.tr("Chọn nhanh Model", "Quick Switch Model")) {
                        ForEach(Array(candidates.prefix(8))) { model in
                            Button {
                                dismissKeyboard()
                                aiService.selectFixedModel(model.id, for: active.id)
                            } label: {
                                if active.resolvedModelID == model.id {
                                    Label(model.id, systemImage: "checkmark")
                                } else {
                                    Text(model.id)
                                }
                            }
                        }
                    }
                }
            }

            // ChatGPT Personal <-> Business Workspace Switcher (Isolated)
            workspaceSwitchMenuSection()

            Section(preferences.tr("Hạn mức & Công cụ", "Quotas & Tools")) {
                Button {
                    activeSheet = .quotaUsage
                } label: {
                    Label(
                        preferences.tr("Token & Hạn mức (Giờ / Tuần)", "Tokens & Quotas (Hourly / Weekly)"),
                        systemImage: "chart.bar.xaxis"
                    )
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showContextInspector.toggle()
                    }
                } label: {
                    let meter = formattedContextMeter(cachedContextUsage)
                    Label(
                        preferences.tr("Ngữ cảnh", "Context") + " (\(meter))",
                        systemImage: "gauge"
                    )
                }

                Button {
                    performCompactConversation()
                } label: {
                    Label(
                        preferences.tr("Nén ngữ cảnh (/compact)", "Compact Context (/compact)"),
                        systemImage: "arrow.down.right.and.arrow.up.left"
                    )
                }
                .disabled(isBusy)

                Button {
                    dismissKeyboard()
                    activeSheet = .memoryManager
                } label: {
                    Label(
                        preferences.tr("Bộ nhớ AI (Global / Project)", "AI Memory (Global / Project)"),
                        systemImage: "bookmark"
                    )
                }

                Button {
                    dismissKeyboard()
                    activeSheet = .projectTools(initialCommand: nil)
                } label: {
                    Label(
                        preferences.tr("Project Memory & Checkpoints", "Project Memory & Checkpoints"),
                        systemImage: "square.stack.3d.up"
                    )
                }

                Button {
                    activeSheet = .config
                } label: {
                    Label(
                        preferences.tr("Cài đặt AI & MCP", "AI Settings & MCP"),
                        systemImage: "slider.horizontal.3"
                    )
                }
            }

            Section(preferences.tr("Định tuyến & Vận hành", "Routing & Runtime")) {
                StudioBackgroundKeepAliveMenuButton(
                    title: preferences.tr("Giữ Agent chạy ngầm", "Background Agent Keep-Alive")
                )

                Button {
                    aiService.enableSmartRouting.toggle()
                } label: {
                    let locked = isActiveProfileBusinessIsolated()
                    let title = locked
                        ? preferences.tr("Smart Routing (Khoá khi dùng Business)", "Smart Routing (Locked on Business)")
                        : preferences.tr("Định tuyến Model thông minh", "Smart Model Routing")
                    if aiService.enableSmartRouting {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(title, systemImage: "arrow.triangle.branch")
                    }
                }

                StudioAutoVerifyMenuButton(
                    onDeviceAgent: onDeviceAgent,
                    title: preferences.tr("Tự kiểm tra & Tự sửa lỗi", "Auto-Verify & Self-Heal")
                )

                Button {
                    aiService.enableAutoFallback.toggle()
                } label: {
                    let title = preferences.tr("Tự dự phòng khi 429/503", "Auto-Fallback on 429/503")
                    if aiService.enableAutoFallback {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(title, systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                if let active = aiService.activeProfile {
                    Button {
                        Task { await aiService.refreshModels(for: active.id) }
                    } label: {
                        Label(
                            preferences.tr("Kiểm tra model mới nhất", "Check Latest Models"),
                            systemImage: "arrow.clockwise"
                        )
                    }
                }
            }

            if aiService.hasActiveUserMessages {
                Divider()
                Button {
                    dismissKeyboard()
                    if aiService.canExportActiveSession, let activeID = aiService.activeSessionID {
                        exportSessionToMarkdown(sessionID: activeID)
                    }
                } label: {
                    Label(
                        preferences.tr("Xuất đoạn chat (.md)", "Export Chat (.md)"),
                        systemImage: "square.and.arrow.up"
                    )
                }
                .disabled(!aiService.canExportActiveSession)
                Button(role: .destructive) {
                    stopActiveGeneration()
                    aiService.clearConversation()
                    onDeviceAgent.activePlan = nil
                    onDeviceAgent.clearLastRunSummary()
                    onDeviceAgent.clearLiveTodoItems()
                    refreshContextBudget()
                } label: {
                    Label(
                        preferences.tr("Xóa nội dung phiên này", "Clear This Chat"),
                        systemImage: "trash"
                    )
                }
            }
        } label: {
            HStack(spacing: 6) {
                AIProviderLogo(
                    brand: activeBrand,
                    size: 19,
                    tint: theme.accent
                )

                VStack(spacing: 1) {
                    Text(activeModelShortLabel)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    StudioActiveQuotaPill(
                        profile: aiService.activeProfile,
                        localAccounts: localAuth.accounts,
                        theme: theme
                    )
                }
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(theme.textSecondary)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(theme.borderStrong))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(preferences.tr("Chọn nhà cung cấp, model và hạn mức", "Select Provider, Model, and Quotas"))
    }

    @ViewBuilder
    private func workspaceSwitchMenuSection() -> some View {
        if let active = aiService.activeProfile {
            switch active.format {
            case .chatgptLocalOAuth:
                if let accountID = active.localAccountID,
                   let account = localAuth.account(id: accountID),
                   !account.workspaces.isEmpty {
                    let activeWSID = active.localWorkspaceID ?? account.selectedWorkspaceID
                    Section(preferences.tr("ChatGPT Workspace (Cách ly)", "ChatGPT Workspaces (Isolated)")) {
                        ForEach(account.workspaces) { ws in
                            let isSelected = (ws.id == activeWSID)
                            Button {
                                guard !isSelected, !ws.isDeactivated else { return }
                                let transition = WorkspaceIsolationGuard.describeWorkspaceTransition(
                                    from: activeWSID,
                                    to: ws.id,
                                    workspaces: account.workspaces
                                )
                                activeAlert = .confirmLocalWorkspaceSwitch(
                                    accountID: account.id,
                                    target: ws,
                                    sourceLabel: transition.source,
                                    crossesBoundary: transition.crossesBoundary
                                )
                            } label: {
                                if isSelected {
                                    Label(ws.displayTitle, systemImage: "checkmark")
                                } else {
                                    Label(ws.displayTitle, systemImage: workspaceBadgeSymbol(ws.classification))
                                }
                            }
                            .disabled(ws.isDeactivated)
                        }
                    }
                }

            case .codexAccount:
                if let workspaces = codexAccount.workspaceCatalog?.workspaces, !workspaces.isEmpty {
                    let selectedID = active.codexWorkspaceID ?? codexAccount.workspaceCatalog?.selectedWorkspaceId
                    let selectedWS = workspaces.first(where: { $0.id == selectedID })
                    Section(preferences.tr("Codex Workspaces (Cách ly)", "Codex Workspaces (Isolated)")) {
                        ForEach(workspaces) { ws in
                            let isSelected = (ws.id == selectedID)
                            let wsClass = codexWorkspaceClassification(workspace: ws, planType: nil)
                            Button {
                                guard !isSelected else { return }
                                activeAlert = .confirmCodexWorkspaceSwitch(
                                    target: ws,
                                    sourceLabel: selectedWS?.label ?? "Workspace"
                                )
                            } label: {
                                if isSelected {
                                    Label(ws.label, systemImage: "checkmark")
                                } else {
                                    Label(ws.label, systemImage: workspaceBadgeSymbol(wsClass))
                                }
                            }
                        }
                    }
                }

            default:
                EmptyView()
            }
        }
    }

    // MARK: - 2. Subtle Conditional Status Strip

    func conditionalStatusStrip(theme: StudioAIChatTheme) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if isActiveProfileBusinessIsolated() {
                    businessIsolationBadge(theme: theme)
                }

                if cachedContextUsage.ratio >= 0.50 || showContextInspector {
                    let meterColor = StudioProgressBar.statusColor(for: cachedContextUsage.clampedRatio)
                    StudioMicroPillButton(
                        title: formattedContextMeter(cachedContextUsage),
                        icon: cachedContextUsage.ratio >= 0.80 ? "exclamationmark.triangle.fill" : "gauge",
                        tone: .custom(meterColor),
                        theme: theme,
                        height: 26
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showContextInspector.toggle()
                        }
                    }

                    StudioMicroPillButton(
                        title: "/compact",
                        icon: "arrow.down.right.and.arrow.up.left",
                        tone: .warning,
                        theme: theme,
                        height: 26,
                        isDisabled: isBusy
                    ) {
                        performCompactConversation()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(theme.canvas)
    }

    @ViewBuilder
    private func businessIsolationBadge(theme: StudioAIChatTheme) -> some View {
        if let active = aiService.activeProfile {
            let info: (classification: WorkspaceClassification, label: String) = {
                switch active.format {
                case .chatgptLocalOAuth:
                    let account = active.localAccountID.flatMap { localAuth.account(id: $0) }
                    let activeWSID = active.localWorkspaceID ?? account?.selectedWorkspaceID
                    let activeWS = account?.workspaces.first(where: { $0.id == activeWSID }) ?? account?.activeWorkspace
                    let cls = activeWS?.classification
                        ?? active.localWorkspaceKind.flatMap(WorkspaceClassification.init(rawValue:))
                        ?? .business
                    let fullLabel = fullReadableWorkspaceBadgeLabel(
                        classification: cls,
                        rawName: activeWS?.name ?? active.localWorkspaceName
                    )
                    return (cls, fullLabel)

                case .codexAccount:
                    let catalog = codexAccount.workspaceCatalog
                    let selectedID = active.codexWorkspaceID ?? catalog?.selectedWorkspaceId
                    let selectedWS = catalog?.workspaces.first(where: { $0.id == selectedID })
                    let cls = codexWorkspaceClassification(
                        workspace: selectedWS,
                        planType: codexAccount.status?.account?.planType
                    )
                    let fullLabel = fullReadableWorkspaceBadgeLabel(
                        classification: cls,
                        rawName: selectedWS?.name ?? codexAccount.status?.account?.workspaceName
                    )
                    return (cls, fullLabel)

                default:
                    let cls = active.localWorkspaceKind.flatMap(WorkspaceClassification.init(rawValue:)) ?? .business
                    return (cls, fullReadableWorkspaceBadgeLabel(classification: cls, rawName: active.localWorkspaceName))
                }
            }()

            let badgeColor = workspaceBadgeColor(info.classification)
            Menu {
                workspaceSwitchMenuSection()
                Divider()
                Button {
                    activeSheet = .quotaUsage
                } label: {
                    Label(
                        preferences.tr("Token & Hạn mức", "Tokens & Quotas"),
                        systemImage: "chart.bar.xaxis"
                    )
                }
                Button {
                    activeSheet = .config
                } label: {
                    Label(
                        preferences.tr("Quản lý Tài khoản & Workspace…", "Manage Accounts & Workspaces…"),
                        systemImage: "person.crop.circle.badge.checkmark"
                    )
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(badgeColor)
                        .frame(width: 5, height: 5)
                    Image(systemName: workspaceBadgeSymbol(info.classification))
                        .font(.system(size: 10, weight: .semibold))
                    Text(info.label)
                        .font(.system(size: 11, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundColor(badgeColor)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(badgeColor.opacity(theme.isDark ? 0.16 : 0.11))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(badgeColor.opacity(0.32), lineWidth: 0.5)
                )
            }
        }
    }

    private func workspaceBadgeColor(_ classification: WorkspaceClassification) -> Color {
        switch classification {
        case .personal: return .green
        case .business: return .indigo
        case .edu: return .purple
        }
    }

    private func workspaceBadgeSymbol(_ classification: WorkspaceClassification) -> String {
        switch classification {
        case .personal: return "person.fill"
        case .business: return "building.2.fill"
        case .edu: return "graduationcap.fill"
        }
    }

    private func fullReadableWorkspaceBadgeLabel(classification: WorkspaceClassification, rawName: String?) -> String {
        let trimmed = (rawName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch classification {
        case .personal:
            return "Personal"
        case .business:
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Workspace") == .orderedSame {
                return "Business Workspace"
            }
            return "Business · \(trimmed)"
        case .edu:
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Workspace") == .orderedSame {
                return "Edu Workspace"
            }
            return "Edu · \(trimmed)"
        }
    }

    func codexWorkspaceClassification(workspace: CodexWorkspace?, planType: String?) -> WorkspaceClassification {
        if let kind = workspace?.kind?.lowercased() {
            if kind == "personal" { return .personal }
            if kind.contains("edu") { return .edu }
            return .business
        }
        return WorkspaceClassification.classify(planType: planType)
    }
}

private struct AgentModelBrowser: View {
    @ObservedObject var service: AIAgentService
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    static var title: String {
        L10n.tr("Tìm mô hình", "Search models", zh: "搜索模型", ja: "モデルを検索", ko: "모델 검색", ru: "Поиск моделей", es: "Buscar modelos")
    }

    var body: some View {
        NavigationView {
            List {
                if let profile = service.activeProfile {
                    let models = AIModelRanker.rankedCandidates(
                        from: profile.cachedModels, presetID: profile.presetID,
                        filter: profile.modelFilter, format: profile.format
                    ).filter { query.isEmpty || ($0.id + " " + $0.displayName).localizedStandardContains(query) }
                    Section(AIChatBrandingHelper.providerDisplayName(for: profile)) {
                        if models.isEmpty {
                            Label(L10n.tr("Không có kết quả", "No results"), systemImage: "magnifyingglass")
                                .foregroundColor(.secondary)
                        }
                        ForEach(models) { model in
                            Button {
                                guard service.activeProfile?.id == profile.id else { return }
                                service.selectFixedModel(model.id, for: profile.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    AIProviderLogo(brand: AIProviderBrand.model(model.id) ?? profile.displayBrand, size: 22)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(model.displayName == model.id
                                             ? AIChatBrandingHelper.shortModelName(model.id, fallback: model.displayName)
                                             : model.displayName).font(.body.weight(.medium))
                                        Text(model.id).font(.caption.monospaced()).foregroundColor(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                    if profile.resolvedModelID == model.id {
                                        Image(systemName: "checkmark").foregroundColor(.accentColor)
                                    }
                                }
                                .multilineTextAlignment(.leading)
                                .padding(.vertical, 6).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(profile.resolvedModelID == model.id ? .isSelected : [])
                        }
                    }
                }
            }
            .navigationTitle(Self.title).navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(Self.title))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Close")) { dismiss() }
                }
            }
        }.navigationViewStyle(.stack)
    }
}
