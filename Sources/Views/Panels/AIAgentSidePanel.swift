import Foundation
import SwiftUI
import UIKit

// MARK: - Bounded Image & Markdown Caches

private enum AIChatImageCache {
    static let shared: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 36 * 1024 * 1024
        return cache
    }()

    static func image(for attachment: AIAttachmentImage) -> UIImage? {
        let key = attachment.id.uuidString as NSString
        if let cached = shared.object(forKey: key) {
            return cached
        }
        guard let decoded = UIImage(data: attachment.jpegData) else { return nil }
        let pixelCost = Int(decoded.size.width * decoded.scale * decoded.size.height * decoded.scale * 4)
        shared.setObject(decoded, forKey: key, cost: max(1, pixelCost))
        return decoded
    }
}

private final class CachedAttributedMarkdown: NSObject {
    let value: AttributedString
    init(_ value: AttributedString) {
        self.value = value
    }
}

private enum AIChatMarkdownCache {
    static let shared: NSCache<NSString, CachedAttributedMarkdown> = {
        let cache = NSCache<NSString, CachedAttributedMarkdown>()
        cache.countLimit = 128
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func rendered(messageID: UUID, text: String) -> AttributedString {
        let key = "\(messageID.uuidString)|\(text)" as NSString
        if let cached = shared.object(forKey: key) {
            return cached.value
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        shared.setObject(CachedAttributedMarkdown(parsed), forKey: key, cost: max(1, text.utf8.count * 2))
        return parsed
    }
}

private struct AgentChatBottomAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Unified Sheet & Alert Enums (Zero Stacked Modals/Alerts)

private enum AgentPanelSheet: Identifiable {
    case projectTools(initialCommand: String?)
    case config
    case skillCreator
    case hunkDiff(messageID: UUID, edits: [AgentProposedEdit])

    var id: String {
        switch self {
        case .projectTools(let cmd):
            return "projectTools-\(cmd ?? "none")"
        case .config:
            return "config"
        case .skillCreator:
            return "skillCreator"
        case .hunkDiff(let messageID, let edits):
            let firstID = edits.first?.id.uuidString ?? "empty"
            return "hunkDiff-\(messageID.uuidString)-\(firstID)-\(edits.count)"
        }
    }
}

private enum AgentPanelAlert: Identifiable {
    case confirmLocalWorkspaceSwitch(
        accountID: UUID,
        target: LocalChatGPTWorkspace,
        sourceLabel: String,
        crossesBoundary: Bool
    )
    case confirmCodexWorkspaceSwitch(
        target: CodexWorkspace,
        sourceLabel: String
    )
    case confirmTimeTravel(
        messageID: UUID,
        checkpointIDs: [UUID],
        preview: String
    )
    case notice(title: String, message: String)

    var id: String {
        switch self {
        case .confirmLocalWorkspaceSwitch(let accountID, let target, _, _):
            return "ws-local-\(accountID.uuidString)-\(target.id)"
        case .confirmCodexWorkspaceSwitch(let target, _):
            return "ws-codex-\(target.id)"
        case .confirmTimeTravel(let messageID, _, _):
            return "timetravel-\(messageID.uuidString)"
        case .notice(let title, let message):
            return "notice-\(title)-\(message.prefix(24))"
        }
    }
}

// MARK: - Unified AI Agent Side Panel v2

public struct AIAgentSidePanel: View {
    private static let maxPendingImages = 4

    @ObservedObject var aiService: AIAgentService
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject private var localAuth: LocalAIAuthService
    @ObservedObject private var codexAccount: CodexAccountService
    var intelligence: CodeIntelligenceService?
    var gitService: GitService?
    var theosService: TheosBuildService?
    var onClose: () -> Void

    @State private var promptInput: String = ""
    @State private var pendingImages: [AIAttachmentImage] = []
    @State private var inFlightImageAttachments: Int = 0
    @State private var attachmentNotice: String? = nil
    @State private var statusNotice: String? = nil
    @State private var activeSheet: AgentPanelSheet? = nil
    @State private var activeAlert: AgentPanelAlert? = nil
    @State private var newSkillCmd: String = ""
    @State private var newSkillTitle: String = ""
    @State private var newSkillInstruction: String = ""
    @State private var showContextInspector: Bool = false
    @State private var isLivePlanExpanded: Bool = true
    @State private var expandedThinkingMessageIDs: Set<UUID> = []
    @State private var expandedToolTimelineMessageIDs: Set<UUID> = []
    @State private var expandedSystemMessageIDs: Set<UUID> = []
    @State private var cachedWorkspaceTree: String = ""
    @State private var cachedRelativeFilePaths: [String] = []
    @State private var autoFollowBottom: Bool = true
    @State private var lastBottomAnchorMaxY: CGFloat = 0
    @State private var lastViewportHeight: CGFloat = 0
    @State private var isSubmittingPrompt: Bool = false
    @State private var isReviewingAlternateModel: Bool = false
    @State private var suppressNextQueueDrain: Bool = false
    @StateObject private var voiceDictation = VoiceDictationService()
    @State private var voiceBasePrompt: String = ""

    public init(
        aiService: AIAgentService,
        onDeviceAgent: OnDeviceAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        preferences: EditorPreferences,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        intelligence: CodeIntelligenceService? = nil,
        gitService: GitService? = nil,
        theosService: TheosBuildService? = nil,
        onClose: @escaping () -> Void
    ) {
        self.aiService = aiService
        self.onDeviceAgent = onDeviceAgent
        self.workspace = workspace
        self.runner = runner
        self.preferences = preferences
        self.projectAgent = projectAgent
        self.sshService = sshService
        self._localAuth = ObservedObject(wrappedValue: aiService.localAuth)
        self._codexAccount = ObservedObject(wrappedValue: aiService.codexAccount)
        self.intelligence = intelligence
        self.gitService = gitService
        self.theosService = theosService
        self.onClose = onClose
    }

    private enum TriggerMatch {
        case slash(query: String)
        case mention(query: String)
    }

    private var activeTrigger: TriggerMatch? {
        let s = promptInput
        guard !s.isEmpty else { return nil }
        let start = s.lastIndex(where: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .map { s.index(after: $0) } ?? s.startIndex
        let token = String(s[start..<s.endIndex])
        if token.hasPrefix("/") {
            return .slash(query: String(token.dropFirst()).lowercased())
        }
        if token.hasPrefix("@") {
            return .mention(query: String(token.dropFirst()).lowercased())
        }
        return nil
    }

    private var isBusy: Bool {
        aiService.isThinking || onDeviceAgent.isRunning
    }

    private var canSend: Bool {
        !promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty
    }

    private var canQueueText: Bool {
        !promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isVN: Bool {
        preferences.appLanguage == .vietnamese
    }

    private var currentLivePlan: AgentExecutionPlan? {
        onDeviceAgent.activePlan ?? aiService.messages.last(where: { $0.executionPlan != nil })?.executionPlan
    }

    private var latestPendingDiffContext: (messageID: UUID, edits: [AgentProposedEdit])? {
        for msg in aiService.messages.reversed() {
            let pending = msg.proposedEdits.filter { $0.state == .pending }
            if !pending.isEmpty {
                return (msg.id, pending)
            }
        }
        return nil
    }

    private var activeAlertTitle: String {
        guard let alert = activeAlert else { return "" }
        switch alert {
        case .confirmLocalWorkspaceSwitch:
            return preferences.tr("Chuyển Workspace ChatGPT?", "Switch ChatGPT Workspace?")
        case .confirmCodexWorkspaceSwitch:
            return preferences.tr("Chuyển Workspace Codex?", "Switch Codex Workspace?")
        case .confirmTimeTravel:
            return preferences.tr("Quay lại mốc hội thoại này?", "Time-Travel to This Message?")
        case .notice(let title, _):
            return title
        }
    }

    private func subtleHairlineColor(_ palette: IDEColorPalette) -> Color {
        palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10)
    }

    // MARK: - Body

    public var body: some View {
        let palette = preferences.activePalette

        VStack(spacing: 0) {
            headerBar(palette: palette)
            modeAndPermissionBar(palette: palette)
            quickContextBar(palette: palette)

            if showContextInspector {
                contextInspectorPanel(palette: palette)
            }

            if let livePlan = currentLivePlan {
                livePlanChecklistBanner(plan: livePlan, palette: palette)
            }

            Divider().overlay(subtleHairlineColor(palette))

            chatTimelineView(palette: palette)

            // Sticky Approval Card (always reachable directly above composer)
            if let approval = onDeviceAgent.pendingApproval {
                stickyApprovalCard(approval, palette: palette)
            }

            // Floating Pending Diff Summary Bar
            if let pendingDiff = latestPendingDiffContext {
                pendingDiffSummaryBar(
                    messageID: pendingDiff.messageID,
                    edits: pendingDiff.edits,
                    palette: palette
                )
            }

            // Prompt Queue Bar
            if !aiService.queuedPrompts.isEmpty {
                promptQueueBar(palette: palette)
            }

            // Live /Skill and @Mention Autocomplete Popover
            if let trigger = activeTrigger {
                triggerAutocompleteBar(trigger: trigger, palette: palette)
            }

            // Pending Multimodal Image Strip
            if !pendingImages.isEmpty {
                pendingImagesStrip(palette: palette)
            }

            statusBannersSection(palette: palette)

            Divider().overlay(subtleHairlineColor(palette))

            composerBar(palette: palette)
        }
        .background(Color(hex: palette.sidebarBackground))
        .onAppear {
            refreshWorkspaceCache()
            if !aiService.queuedPrompts.isEmpty && !isBusy {
                drainQueuedPromptIfIdle()
            }
        }
        .task {
            await aiService.refreshStaleModelsIfNeeded()
        }
        .onChange(of: workspace.fileTree) { _ in
            refreshWorkspaceCache()
        }
        .onChange(of: workspace.rootURL) { _ in
            activeSheet = nil
            voiceDictation.stop()
            onDeviceAgent.stop()
            statusNotice = nil
            refreshWorkspaceCache()
        }
        .onChange(of: aiService.isThinking) { _ in
            drainQueuedPromptIfIdle()
        }
        .onChange(of: onDeviceAgent.isRunning) { _ in
            drainQueuedPromptIfIdle()
        }
        .onChange(of: aiService.activeProfileID) { _ in
            if onDeviceAgent.isRunning {
                onDeviceAgent.stop()
            }
        }
        .onDisappear {
            voiceDictation.stop()
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .projectTools(let initialCommand):
                ProjectAgentToolsSheet(
                    projectAgent: projectAgent,
                    workspace: workspace,
                    ai: aiService,
                    ssh: sshService,
                    initialCommand: initialCommand
                ) { result in
                    executePrompt(
                        "Phân tích kết quả SSH test thực tế dưới đây, tiếp tục công việc và đề xuất sửa lỗi nếu cần. / Analyze this actual SSH test result and propose fixes if needed.\n\n" + result.evidence,
                        mode: aiService.activeChatMode,
                        images: []
                    )
                }

            case .config:
                AIProviderSettingsSheet(aiService: aiService)

            case .skillCreator:
                skillCreatorSheet

            case .hunkDiff(let messageID, let edits):
                AgentHunkDiffReviewSheet(
                    edits: edits,
                    palette: palette,
                    isVietnamese: isVN,
                    onApplyPartialEdits: { pairs in
                        applyPartialHunkEdits(pairs, messageID: messageID)
                    },
                    onRejectAll: {
                        for edit in edits {
                            aiService.markEditState(messageID: messageID, editID: edit.id, newState: .rejected)
                        }
                    },
                    onDismiss: {
                        activeSheet = nil
                    }
                )
            }
        }
        .alert(
            activeAlertTitle,
            isPresented: Binding(
                get: { activeAlert != nil },
                set: { if !$0 { activeAlert = nil } }
            ),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .confirmLocalWorkspaceSwitch(let accountID, let target, _, _):
                Button(preferences.tr("Chuyển & tạo phiên mới", "Switch & Start Fresh Chat")) {
                    stopActiveGeneration()
                    Task {
                        await aiService.switchLocalChatGPTWorkspace(accountID: accountID, toWorkspaceID: target.id)
                    }
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .confirmCodexWorkspaceSwitch(let target, _):
                Button(preferences.tr("Chuyển & tạo phiên mới", "Switch & Start Fresh Chat")) {
                    stopActiveGeneration()
                    Task {
                        await aiService.switchCodexWorkspace(to: target.id)
                    }
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .confirmTimeTravel(let messageID, let checkpointIDs, _):
                Button(preferences.tr("Quay lại mốc này", "Restore & Truncate"), role: .destructive) {
                    performTimeTravel(toMessageID: messageID, checkpointIDs: checkpointIDs)
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .notice:
                Button(preferences.tr("Đã hiểu", "OK"), role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .confirmLocalWorkspaceSwitch(_, let target, let sourceLabel, let crossesBoundary):
                let detail = crossesBoundary
                    ? preferences.tr(
                        "Chuyển ranh giới Personal ↔ Business sẽ tự động mở phiên chat cô lập mới để ngữ cảnh và mã nguồn không bao giờ rò rỉ chéo.",
                        "Switching across the Personal ↔ Business boundary starts a fresh isolated chat thread so code and context never cross-leak."
                    )
                    : preferences.tr(
                        "Đổi workspace sẽ mở phiên chat cô lập mới và làm mới danh sách model.",
                        "Switching workspaces starts a fresh isolated chat thread and refreshes available models."
                    )
                Text("\(sourceLabel) → \(target.displayTitle)\n\n\(detail)")

            case .confirmCodexWorkspaceSwitch(let target, let sourceLabel):
                Text(preferences.tr(
                    "\(sourceLabel) → \(target.label)\n\nChuyển ranh giới Personal ↔ Business trên Codex sẽ mở phiên chat cô lập mới để tránh rò rỉ dữ liệu.",
                    "\(sourceLabel) → \(target.label)\n\nSwitching Personal ↔ Business workspaces on Codex starts a fresh isolated chat thread to prevent data cross-leak."
                ))

            case .confirmTimeTravel(_, let checkpointIDs, let preview):
                if checkpointIDs.isEmpty {
                    Text(preferences.tr(
                        "Xóa toàn bộ tin nhắn sau mốc \"\(preview)\" để tiếp tục từ đây.",
                        "Removes all messages after \"\(preview)\" so you can continue from here."
                    ))
                } else {
                    Text(preferences.tr(
                        "Khôi phục \(checkpointIDs.count) Checkpoint file đã thay đổi sau mốc \"\(preview)\" và cắt hội thoại về đúng thời điểm này.",
                        "Restores \(checkpointIDs.count) workspace Checkpoint(s) created after \"\(preview)\" and truncates the thread back to this point."
                    ))
                }

            case .notice(_, let message):
                Text(message)
            }
        }
    }

    // MARK: - 1. Header Bar (Brand + Model/Provider Pill + Threads + Overflow + Close)

    private func headerBar(palette: IDEColorPalette) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 5) {
                AIProviderLogo(brand: aiService.activeProfile?.chatBrand, size: 17)
                Text("Agent")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)

            modelAndRoutingMenu(palette: palette)
                .frame(maxWidth: 165, alignment: .leading)
                .padding(.leading, 2)

            Spacer(minLength: 4)

            threadSwitcherMenu(palette: palette)

            headerOverflowMenu(palette: palette)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preferences.tr("Đóng Agent", "Close Agent"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(hex: palette.headerBackground))
    }

    private func headerOverflowMenu(palette: IDEColorPalette) -> some View {
        Menu {
            Button {
                activeSheet = .projectTools(initialCommand: nil)
            } label: {
                Label(
                    preferences.tr("Bộ nhớ Dự án, Checkpoints & SSH Tests", "Project Memory, Checkpoints & SSH Tests"),
                    systemImage: "square.stack.3d.up"
                )
            }

            Button {
                activeSheet = .config
            } label: {
                Label(
                    preferences.tr("Cấu hình AI & Model miễn phí...", "Configure AI & Free Models..."),
                    systemImage: "slider.horizontal.3"
                )
            }

            Divider()

            Button(role: .destructive) {
                aiService.clearConversation()
                onDeviceAgent.activePlan = nil
            } label: {
                Label(
                    preferences.tr("Xóa cuộc hội thoại", "Clear Conversation"),
                    systemImage: "trash"
                )
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Color(hex: palette.foreground))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(preferences.tr("Tùy chọn Agent", "Agent Options"))
    }

    @ViewBuilder
    private func workspaceSafetyBadgeView(palette: IDEColorPalette) -> some View {
        if let active = aiService.activeProfile {
            switch active.format {
            case .chatgptLocalOAuth:
                let account = active.localAccountID.flatMap { localAuth.account(id: $0) }
                let activeWSID = active.localWorkspaceID ?? account?.selectedWorkspaceID
                let activeWS = account?.workspaces.first(where: { $0.id == activeWSID }) ?? account?.activeWorkspace
                let classification = activeWS?.classification
                    ?? active.localWorkspaceKind.flatMap(WorkspaceClassification.init(rawValue:))
                    ?? .personal
                let wsShortName = shortWorkspaceBadgeLabel(
                    classification: classification,
                    rawName: activeWS?.name ?? active.localWorkspaceName
                )
                let badgeColor = workspaceBadgeColor(classification)

                Menu {
                    if let account {
                        Section(account.email.isEmpty ? account.displayName : account.email) {
                            if account.workspaces.isEmpty {
                                Text(wsShortName)
                            } else {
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
                    }
                    Divider()
                    Button {
                        activeSheet = .config
                    } label: {
                        Label(
                            preferences.tr("Quản lý Tài khoản & Workspace...", "Manage Accounts & Workspaces..."),
                            systemImage: "person.crop.circle.badge.checkmark"
                        )
                    }
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(badgeColor)
                            .frame(width: 6, height: 6)
                        Image(systemName: workspaceBadgeSymbol(classification))
                            .font(.system(size: 9, weight: .semibold))
                        Text(wsShortName)
                            .font(.system(size: 10, weight: .bold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(badgeColor.opacity(0.16))
                    .foregroundColor(badgeColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(badgeColor.opacity(0.42), lineWidth: 0.8)
                    )
                    .cornerRadius(6)
                }

            case .codexAccount:
                let catalog = codexAccount.workspaceCatalog
                let selectedID = active.codexWorkspaceID ?? catalog?.selectedWorkspaceId
                let selectedWS = catalog?.workspaces.first(where: { $0.id == selectedID })
                let classification = codexWorkspaceClassification(
                    workspace: selectedWS,
                    planType: codexAccount.status?.account?.planType
                )
                let wsShortName = shortWorkspaceBadgeLabel(
                    classification: classification,
                    rawName: selectedWS?.name ?? codexAccount.status?.account?.workspaceName
                )
                let badgeColor = workspaceBadgeColor(classification)

                Menu {
                    if let workspaces = catalog?.workspaces, !workspaces.isEmpty {
                        Section(preferences.tr("Codex Workspaces (Cách ly)", "Codex Workspaces (Isolated)")) {
                            ForEach(workspaces) { ws in
                                let isSelected = (ws.id == selectedID)
                                let wsClass = codexWorkspaceClassification(workspace: ws, planType: nil)
                                Button {
                                    guard !isSelected else { return }
                                    activeAlert = .confirmCodexWorkspaceSwitch(
                                        target: ws,
                                        sourceLabel: selectedWS?.label ?? wsShortName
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
                    Button {
                        Task { await aiService.codexAccount.refresh() }
                    } label: {
                        Label(preferences.tr("Làm mới danh sách Workspace", "Refresh Workspaces"), systemImage: "arrow.clockwise")
                    }
                    Divider()
                    Button {
                        activeSheet = .config
                    } label: {
                        Label(preferences.tr("Cấu hình Codex...", "Codex Settings..."), systemImage: "slider.horizontal.3")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(badgeColor)
                            .frame(width: 6, height: 6)
                        Image(systemName: workspaceBadgeSymbol(classification))
                            .font(.system(size: 9, weight: .semibold))
                        Text(wsShortName)
                            .font(.system(size: 10, weight: .bold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(badgeColor.opacity(0.16))
                    .foregroundColor(badgeColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(badgeColor.opacity(0.42), lineWidth: 0.8)
                    )
                    .cornerRadius(6)
                }

            case .githubCopilot:
                let copilotTint: Color = palette.isDark ? .cyan : .blue
                Button {
                    activeSheet = .config
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(copilotTint)
                            .frame(width: 6, height: 6)
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 9, weight: .bold))
                        Text("Copilot")
                            .font(.system(size: 10, weight: .bold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(copilotTint.opacity(0.16))
                    .foregroundColor(copilotTint)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(copilotTint.opacity(0.42), lineWidth: 0.8)
                    )
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preferences.tr("Cấu hình GitHub Copilot", "GitHub Copilot Settings"))

            default:
                if AIProviderPreset.preset(id: active.presetID)?.isFreeTierReady == true {
                    Button {
                        activeSheet = .config
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 6, height: 6)
                            Image(systemName: active.isLocal ? "desktopcomputer" : "person.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text(active.isLocal ? "Local" : "Free AI")
                                .font(.system(size: 10, weight: .bold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.16))
                        .foregroundColor(.green)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.green.opacity(0.42), lineWidth: 0.8)
                        )
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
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

    private func shortWorkspaceBadgeLabel(classification: WorkspaceClassification, rawName: String?) -> String {
        let trimmed = (rawName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch classification {
        case .personal:
            return "Personal"
        case .business:
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Workspace") == .orderedSame {
                return "Business"
            }
            return "Business: \(String(trimmed.prefix(14)))"
        case .edu:
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Workspace") == .orderedSame {
                return "Edu"
            }
            return "Edu: \(String(trimmed.prefix(14)))"
        }
    }

    private func codexWorkspaceClassification(workspace: CodexWorkspace?, planType: String?) -> WorkspaceClassification {
        if let kind = workspace?.kind?.lowercased() {
            if kind == "personal" { return .personal }
            if kind.contains("edu") { return .edu }
            return .business
        }
        return WorkspaceClassification.classify(planType: planType)
    }

    private func modelAndRoutingMenu(palette: IDEColorPalette) -> some View {
        Menu {
            if !aiService.profiles.isEmpty {
                Section(preferences.tr("Nhà cung cấp", "Providers")) {
                    ForEach(aiService.profiles) { profile in
                        Button {
                            if aiService.activeProfile?.id != profile.id {
                                stopActiveGeneration()
                            }
                            aiService.setActiveProfile(profile.id)
                        } label: {
                            HStack {
                                AIProviderLogo(brand: profile.displayBrand)
                                Text(profile.name)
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
                    Section(preferences.tr("Chọn nhanh Model", "Quick Switch Model")) {
                        ForEach(Array(candidates.prefix(8))) { model in
                            Button {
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

            Section(preferences.tr("Định tuyến & Tự kiểm tra", "Routing & Verification")) {
                Button {
                    aiService.enableSmartRouting.toggle()
                } label: {
                    let isBusinessLocked = isActiveProfileBusinessIsolated()
                    let title = isBusinessLocked
                        ? preferences.tr("Smart Model Routing (Khoá khi dùng Business)", "Smart Model Routing (Locked on Business)")
                        : preferences.tr("Định tuyến Model thông minh", "Smart Model Routing")
                    if aiService.enableSmartRouting {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(title, systemImage: "arrow.triangle.branch")
                    }
                }

                Button {
                    onDeviceAgent.autoVerifyAfterEdit.toggle()
                } label: {
                    let title = preferences.tr("Tự kiểm tra & Tự sửa lỗi", "Auto-Verify & Self-Heal")
                    if onDeviceAgent.autoVerifyAfterEdit {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(title, systemImage: "stethoscope")
                    }
                }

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
            }

            Divider()

            if let active = aiService.activeProfile {
                Button {
                    Task { await aiService.refreshModels(for: active.id) }
                } label: {
                    Label(preferences.tr("Kiểm tra model mới nhất", "Check Latest Models"), systemImage: "arrow.clockwise")
                }
            }

            Button {
                activeSheet = .config
            } label: {
                Label(preferences.tr("Cấu hình AI...", "Configure AI..."), systemImage: "slider.horizontal.3")
            }
        } label: {
            HStack(spacing: 4) {
                if let active = aiService.activeProfile, active.isLocal {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 9, weight: .bold))
                }
                if aiService.enableSmartRouting {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(Color(hex: palette.accent))
                }
                Text(aiService.modelName)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(Color(hex: palette.currentLineBackground))
            .cornerRadius(6)
            .foregroundColor(Color(hex: palette.foreground))
        }
    }

    private func threadSwitcherMenu(palette: IDEColorPalette) -> some View {
        Menu {
            Button {
                aiService.createNewSession()
                onDeviceAgent.activePlan = nil
            } label: {
                Label(preferences.tr("Phiên chat mới", "New Chat Thread"), systemImage: "plus.bubble")
            }

            if !aiService.projectSessions.isEmpty {
                Section(preferences.tr("Lịch sử phiên dự án", "Project Chat Threads")) {
                    ForEach(aiService.projectSessions) { session in
                        Button {
                            aiService.switchSession(to: session.id)
                            onDeviceAgent.activePlan = nil
                        } label: {
                            if session.id == aiService.activeSessionID {
                                Label(session.title, systemImage: "checkmark")
                            } else {
                                Text(session.title)
                            }
                        }
                    }
                }
            }

            Divider()

            Button {
                activeSheet = .skillCreator
            } label: {
                Label(preferences.tr("Quản lý '/' Skills...", "Manage '/' Skills..."), systemImage: "slash.circle")
            }

            if let currentID = aiService.activeSessionID, aiService.projectSessions.count > 1 {
                Button(role: .destructive) {
                    aiService.deleteSession(id: currentID)
                    onDeviceAgent.activePlan = nil
                } label: {
                    Label(preferences.tr("Xóa phiên hiện tại", "Delete This Thread"), systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Color(hex: palette.gutterForeground))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(preferences.tr("Phiên hội thoại & Skills", "Chat Threads & Skills"))
    }

    // MARK: - 2. Secondary Control Strip (Unified 3-Mode Ask/Plan/Agent + L0-L3 Shield)

    private func modeAndPermissionBar(palette: IDEColorPalette) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(AgentChatMode.allCases) { mode in
                    let isSelected = (aiService.activeChatMode == mode)
                    Button {
                        aiService.activeChatMode = mode
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: mode.symbol)
                                .font(.system(size: 9.5, weight: .bold))
                            Text(mode.shortLabel)
                                .font(.system(size: 10.5, weight: isSelected ? .bold : .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            isSelected
                                ? modeAccentColor(mode, palette: palette).opacity(0.24)
                                : Color.clear
                        )
                        .foregroundColor(
                            isSelected
                                ? modeAccentColor(mode, palette: palette)
                                : Color(hex: palette.gutterForeground)
                        )
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color(hex: palette.editorBackground))
            .cornerRadius(7)

            Spacer(minLength: 4)

            // 4-Level Permission Matrix Shield Pill
            Menu {
                Section(preferences.tr("Ma trận Cấp quyền Agent (L0–L3)", "Agent Permission Matrix (L0–L3)")) {
                    ForEach(AgentPermissionLevel.allCases) { level in
                        Button {
                            onDeviceAgent.permissionLevel = level
                        } label: {
                            if onDeviceAgent.permissionLevel == level {
                                Label(level.title(isVietnamese: isVN), systemImage: "checkmark")
                            } else {
                                Text(level.title(isVietnamese: isVN))
                            }
                        }
                    }
                }
                Section(preferences.tr("Giới hạn lượt tự động", "Max Autonomous Turns")) {
                    ForEach([4, 8, 12, 16], id: \.self) { limit in
                        Button {
                            onDeviceAgent.maxSteps = limit
                        } label: {
                            if onDeviceAgent.maxSteps == limit {
                                Label("\(limit) \(preferences.tr("lượt", "turns"))", systemImage: "checkmark")
                            } else {
                                Text("\(limit) \(preferences.tr("lượt", "turns"))")
                            }
                        }
                    }
                }
                Section(preferences.tr("Kiểm chứng sau khi sửa", "Post-Edit Verification")) {
                    Button {
                        onDeviceAgent.autoVerifyAfterEdit.toggle()
                    } label: {
                        let label = preferences.tr("Tự kiểm tra & Tự sửa lỗi", "Auto-Verify & Self-Heal")
                        if onDeviceAgent.autoVerifyAfterEdit {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
                if !onDeviceAgent.sessionAllowedTools.isEmpty {
                    Divider()
                    Button(role: .destructive) {
                        onDeviceAgent.resetSessionPermissions()
                    } label: {
                        Label(
                            preferences.tr("Thu hồi quyền đã cấp phiên này", "Revoke Session Tool Grants"),
                            systemImage: "lock.rotation"
                        )
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: onDeviceAgent.permissionLevel.symbol)
                        .font(.system(size: 10, weight: .bold))
                    Text(onDeviceAgent.permissionLevel.shortBadge)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(permissionColor(onDeviceAgent.permissionLevel).opacity(0.18))
                .foregroundColor(permissionColor(onDeviceAgent.permissionLevel))
                .cornerRadius(6)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(hex: palette.sidebarBackground))
    }

    private func modeAccentColor(_ mode: AgentChatMode, palette: IDEColorPalette) -> Color {
        switch mode {
        case .ask: return palette.isDark ? .cyan : .blue
        case .plan: return .orange
        case .agent: return Color(hex: palette.accent)
        }
    }

    private func permissionColor(_ level: AgentPermissionLevel) -> Color {
        switch level {
        case .readOnly: return .blue
        case .askEveryAction: return .orange
        case .workspaceSafeAuto: return .green
        case .fullAutoGuardrailed: return .purple
        }
    }

    // MARK: - 3. Quick Context Bar + Context Window Meter Pill + 1-Tap Compact

    private func quickContextBar(palette: IDEColorPalette) -> some View {
        let usage = aiService.currentContextUsage(systemPromptChars: estimatedContextChars)
        let meterColor = contextMeterColor(usage: usage, palette: palette)
        let meterLabel = formattedContextMeter(usage)

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                workspaceSafetyBadgeView(palette: palette)

                // Context Window Meter Pill
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showContextInspector.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: usage.ratio >= 0.80 ? "exclamationmark.triangle.fill" : "gauge")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(meterLabel)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        (usage.ratio >= 0.65 || showContextInspector)
                            ? meterColor.opacity(0.20)
                            : Color(hex: palette.currentLineBackground)
                    )
                    .foregroundColor(meterColor)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)

                // 1-Tap Compact Button
                Button {
                    performCompactConversation()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 9, weight: .bold))
                        Text("Compact")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        usage.ratio >= 0.65
                            ? Color.orange.opacity(0.24)
                            : Color(hex: palette.currentLineBackground)
                    )
                    .foregroundColor(usage.ratio >= 0.65 ? .orange : Color(hex: palette.gutterForeground))
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)

                if let active = workspace.activeTab {
                    let relPath = workspace.relativePath(for: active.fileURL)
                    if !AgentContextSecretGuard.isSensitivePath(relPath) {
                        Button {
                            insertAtEnd("@\(relPath) ")
                        } label: {
                            Label(active.title, systemImage: "doc.text.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color(hex: palette.accent).opacity(0.2))
                                .foregroundColor(Color(hex: palette.accent))
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if workspace.selectedSnippetInActiveTab() != nil {
                    Button {
                        insertAtEnd("@selection ")
                    } label: {
                        Label("@selection", systemImage: "selection.pin.in.out")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.purple.opacity(0.22))
                            .foregroundColor(.purple)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }

                ForEach([
                    ("/fix", preferences.tr("Sửa lỗi file đang mở với /fix", "/fix active file bugs")),
                    ("/ui", preferences.tr("Thiết kế / sửa UI với /ui", "/ui design & polish")),
                    ("/refactor", preferences.tr("Làm sạch & tối ưu với /refactor", "/refactor cleanly")),
                    ("@problems", nil),
                    ("@git", nil)
                ], id: \.0) { chip, instantPrompt in
                    Button {
                        if let instantPrompt, promptInput.trimmingCharacters(in: .whitespaces).isEmpty {
                            promptInput = "\(chip) \(instantPrompt)"
                        } else {
                            insertAtEnd("\(chip) ")
                        }
                    } label: {
                        Text(chip)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(chip.hasPrefix("/") ? Color.orange : (palette.isDark ? Color.cyan : Color.blue))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    activeSheet = .skillCreator
                } label: {
                    Label("+ /Skill", systemImage: "plus")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
        .background(Color(hex: palette.sidebarBackground))
    }

    private func contextMeterColor(usage: AgentContextUsage, palette: IDEColorPalette) -> Color {
        if usage.ratio >= 0.80 { return .red }
        if usage.ratio >= 0.65 { return .orange }
        return showContextInspector ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground)
    }

    private func formatCompactTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            let m = Double(count) / 1_000_000.0
            return m == floor(m) ? "\(Int(m))M" : String(format: "%.1fM", m)
        }
        if count >= 10_000 {
            return "\(count / 1000)K"
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1000.0)
        }
        return "\(count)"
    }

    private func formattedContextMeter(_ usage: AgentContextUsage) -> String {
        "~\(formatCompactTokens(usage.usedTokens)) / \(formatCompactTokens(usage.windowTokens)) (\(usage.percentUsed)%)"
    }

    // MARK: - 4. Collapsible Live Execution Plan Checklist Banner

    private func livePlanChecklistBanner(plan: AgentExecutionPlan, palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isLivePlanExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "list.bullet.rectangle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.orange)
                        Text(plan.title)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(hex: palette.foreground))
                            .lineLimit(1)
                        Text("\(plan.completedCount)/\(plan.steps.count)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.20))
                            .foregroundColor(.orange)
                            .cornerRadius(4)
                        Spacer()
                        Image(systemName: isLivePlanExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                }
                .buttonStyle(.plain)

                if onDeviceAgent.activePlan != nil && !onDeviceAgent.isRunning {
                    Button {
                        onDeviceAgent.activePlan = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Progress Bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(subtleHairlineColor(palette))
                        .frame(height: 3)
                    Capsule()
                        .fill(plan.progressRatio >= 1.0 ? Color.green : Color.orange)
                        .frame(width: max(0, geo.size.width * CGFloat(plan.progressRatio)), height: 3)
                }
            }
            .frame(height: 3)

            if isLivePlanExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(plan.steps) { step in
                        HStack(alignment: .top, spacing: 6) {
                            planStepIcon(step.status)
                                .frame(width: 13, height: 13)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(step.title)
                                    .strikethrough(step.status == .done)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(
                                        step.status == .done
                                            ? Color(hex: palette.gutterForeground)
                                            : Color(hex: palette.foreground)
                                    )
                                if !step.detail.isEmpty {
                                    Text(step.detail)
                                        .font(.system(size: 9.5))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }

                    if !plan.isApproved && !isBusy {
                        Button {
                            executeApprovedPlan(plan, sourceMessageID: nil)
                        } label: {
                            Label(
                                preferences.tr("Thực thi Plan (Agent)", "Execute Plan (Agent)"),
                                systemImage: "play.fill"
                            )
                            .font(.system(size: 10.5, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.orange)
                            .foregroundColor(.white)
                            .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.08))
        .overlay(alignment: .bottom) {
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color.orange.opacity(0.28))
        }
    }

    @ViewBuilder
    private func planStepIcon(_ status: AgentPlanStep.Status) -> some View {
        switch status {
        case .pending:
            Image(systemName: "circle")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        case .inProgress:
            ProgressView()
                .scaleEffect(0.55)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(.red)
        }
    }

    // MARK: - 5. Unified Streaming Timeline (Smart Scroll-Up Respect)

    private func chatTimelineView(palette: IDEColorPalette) -> some View {
        GeometryReader { viewportGeo in
            let viewportHeight = viewportGeo.size.height

            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(aiService.messages) { msg in
                                messageBubble(msg, palette: palette)
                                    .id(msg.id)
                            }

                            if isBusy {
                                liveBusyIndicatorRow(palette: palette)
                                    .id("live-busy-indicator")
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("agent-chat-bottom")
                                .background(
                                    GeometryReader { anchorGeo in
                                        Color.clear.preference(
                                            key: AgentChatBottomAnchorPreferenceKey.self,
                                            value: anchorGeo.frame(in: .named("agent-chat-scroll")).maxY
                                        )
                                    }
                                )
                        }
                        .padding(10)
                    }
                    .coordinateSpace(name: "agent-chat-scroll")
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { value in
                                if value.translation.height > 8 {
                                    if autoFollowBottom {
                                        autoFollowBottom = false
                                    }
                                } else if value.translation.height < -8 && lastBottomAnchorMaxY <= viewportHeight + 48 {
                                    if !autoFollowBottom {
                                        autoFollowBottom = true
                                    }
                                }
                            }
                            .onEnded { value in
                                if value.translation.height < -6 && lastBottomAnchorMaxY <= viewportHeight + 48 {
                                    autoFollowBottom = true
                                }
                            }
                    )
                    .onPreferenceChange(AgentChatBottomAnchorPreferenceKey.self) { bottomMaxY in
                        lastBottomAnchorMaxY = bottomMaxY
                        lastViewportHeight = viewportHeight
                    }
                    .onChange(of: aiService.messages.count) { _ in
                        if autoFollowBottom {
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                            }
                        }
                    }
                    .onChange(of: aiService.streamRevision) { _ in
                        if autoFollowBottom {
                            proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: onDeviceAgent.steps.count) { _ in
                        if autoFollowBottom {
                            proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                        }
                    }

                    if !autoFollowBottom && lastBottomAnchorMaxY > max(40, lastViewportHeight) + 20 {
                        Button {
                            autoFollowBottom = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 10, weight: .bold))
                                Text(preferences.tr("Cuộn xuống", "Scroll down"))
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(hex: palette.accent))
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                            .shadow(color: .black.opacity(0.35), radius: 5, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(10)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func liveBusyIndicatorRow(palette: IDEColorPalette) -> some View {
        let streamingLast = aiService.messages.last?.isStreaming ?? false
        let liveTool = onDeviceAgent.currentToolSummary
        let statusText: String? = {
            if !liveTool.isEmpty {
                return preferences.tr("Đang chạy: ", "Running: ") + liveTool
            }
            if onDeviceAgent.isRunning, let banner = onDeviceAgent.statusBanner, !banner.isEmpty {
                return banner
            }
            if aiService.isThinking && !streamingLast {
                return preferences.tr("Đang chuẩn bị model...", "Preparing model...")
            }
            return nil
        }()

        if let statusText {
            HStack(spacing: 7) {
                ProgressView()
                    .scaleEffect(0.72)
                Text(statusText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .lineLimit(2)
                Spacer(minLength: 0)
                if onDeviceAgent.isRunning && onDeviceAgent.currentTurn > 0 {
                    Text("\(onDeviceAgent.currentTurn)/\(onDeviceAgent.maxSteps)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(Color(hex: palette.accent))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color(hex: palette.currentLineBackground).opacity(0.65))
            .cornerRadius(8)
        }
    }

    // MARK: - 6. Sticky Approval Card (Directly Above Composer)

    private func stickyApprovalCard(_ approval: OnDeviceAgentPendingApproval, palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.orange)
                Text(preferences.tr("Yêu cầu cấp quyền thao tác", "Action Approval Required"))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.orange)
                Spacer()
                Text(approval.invocation.tool.rawValue)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.22))
                    .foregroundColor(.orange)
                    .cornerRadius(4)
            }

            Text(approval.reason)
                .font(.system(size: 10.5))
                .foregroundColor(Color(hex: palette.foreground))
                .lineLimit(2)

            ScrollView {
                Text(approval.previewText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 82)
            .padding(6)
            .background(Color(hex: palette.editorBackground))
            .cornerRadius(6)

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        onDeviceAgent.resolvePendingApproval(.approveOnce)
                    } label: {
                        Text(preferences.tr("Duyệt 1 lần", "Approve Once"))
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(Color.green)
                            .foregroundColor(.white)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)

                    if approval.invocation.tool != .deleteFile && approval.invocation.tool != .gitCommit {
                        Button {
                            onDeviceAgent.resolvePendingApproval(.allowToolForSession)
                        } label: {
                            Text(preferences.tr("Cho cả phiên", "Allow Session"))
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(Color.blue.opacity(0.20))
                                .foregroundColor(.blue)
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        onDeviceAgent.resolvePendingApproval(.deny)
                    } label: {
                        Text(preferences.tr("Từ chối", "Deny"))
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(Color.red.opacity(0.20))
                            .foregroundColor(.red)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)

                    Button {
                        suppressNextQueueDrain = true
                        onDeviceAgent.resolvePendingApproval(.stopRun)
                    } label: {
                        Text(preferences.tr("Dừng", "Stop"))
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(subtleHairlineColor(palette))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(9)
        .background(Color.orange.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.orange.opacity(0.60), lineWidth: 1.2)
        )
        .cornerRadius(9)
        .padding(.horizontal, 8)
        .padding(.top, 6)
    }

    // MARK: - 7. Floating Pending Diff Summary Bar Above Composer

    private func pendingDiffSummaryBar(
        messageID: UUID,
        edits: [AgentProposedEdit],
        palette: IDEColorPalette
    ) -> some View {
        let totalAdded = edits.reduce(0) { $0 + $1.addedCount }
        let totalRemoved = edits.reduce(0) { $0 + $1.removedCount }

        return VStack(spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "doc.badge.gearshape")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(hex: palette.accent))
                Text(preferences.tr(
                    "\(edits.count) file thay đổi",
                    "\(edits.count) file\(edits.count == 1 ? "" : "s") changed"
                ))
                .font(.system(size: 10.5, weight: .bold))
                .foregroundColor(Color(hex: palette.foreground))

                Text("•")
                    .foregroundColor(Color(hex: palette.gutterForeground))

                Text("+\(totalAdded)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(.green)
                Text("−\(totalRemoved)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(.red)

                Spacer()

                Button {
                    triggerCrossModelReview(for: edits)
                } label: {
                    if isReviewingAlternateModel {
                        ProgressView()
                            .scaleEffect(0.6)
                    } else {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.purple)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isReviewingAlternateModel || isBusy)
                .accessibilityLabel(preferences.tr("Review bằng model khác", "Cross-Model Review"))
            }

            HStack(spacing: 6) {
                Button {
                    activeSheet = .hunkDiff(messageID: messageID, edits: edits)
                } label: {
                    Label(preferences.tr("Duyệt Hunk", "Review Hunks"), systemImage: "text.magnifyingglass")
                        .font(.system(size: 10.5, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(Color(hex: palette.accent).opacity(0.22))
                        .foregroundColor(Color(hex: palette.accent))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Button {
                    applyEditsSafely(edits, messageID: messageID)
                } label: {
                    Label(preferences.tr("Duyệt tất cả", "Accept All"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(Color.green)
                        .foregroundColor(.white)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .disabled(projectAgent.isApplying)

                Button {
                    aiService.rejectAllEdits(in: messageID)
                } label: {
                    Text(preferences.tr("Từ chối", "Reject"))
                        .font(.system(size: 10.5, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.red.opacity(0.20))
                        .foregroundColor(.red)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color(hex: palette.currentLineBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(hex: palette.accent).opacity(0.35), lineWidth: 1)
        )
        .cornerRadius(8)
        .padding(.horizontal, 8)
        .padding(.top, 5)
    }

    // MARK: - 8. Prompt Queue Bar Above Composer

    private func promptQueueBar(palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.orange)
                Text(preferences.tr(
                    "Hàng đợi (\(aiService.queuedPrompts.count))",
                    "Queued (\(aiService.queuedPrompts.count))"
                ))
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.orange)
                Spacer()
                Button {
                    aiService.clearPromptQueue()
                } label: {
                    Text(preferences.tr("Xóa hết", "Clear"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(aiService.queuedPrompts) { queued in
                        HStack(spacing: 4) {
                            Image(systemName: queued.mode.symbol)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(modeAccentColor(queued.mode, palette: palette))
                            Text(queued.text)
                                .font(.system(size: 10))
                                .foregroundColor(Color(hex: palette.foreground))
                                .lineLimit(1)
                                .frame(maxWidth: 160, alignment: .leading)
                            Button {
                                aiService.removeQueuedPrompt(id: queued.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color(hex: palette.editorBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.orange.opacity(0.30), lineWidth: 0.8)
                        )
                        .cornerRadius(6)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(hex: palette.headerBackground).opacity(0.92))
    }

    // MARK: - 9. Autocomplete Popover (/Skill & @Mention — Zero Disk Syscalls, Fresh Range at Tap)

    @ViewBuilder
    private func triggerAutocompleteBar(trigger: TriggerMatch, palette: IDEColorPalette) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                switch trigger {
                case .slash(let query):
                    let systemShortcuts: [(cmd: String, title: String)] = [
                        ("/compact", preferences.tr("Nén ngữ cảnh hội thoại", "Compact Conversation Context")),
                        ("/memory", preferences.tr("Mở Bộ nhớ Dự án", "Open Project Memory")),
                        ("/checkpoints", preferences.tr("Xem Checkpoints khôi phục", "Open Restore Checkpoints")),
                        ("/sshtest", preferences.tr("Mở SSH Test & VPS Agent", "Open SSH Test & VPS Agent")),
                        ("/config", preferences.tr("Cấu hình AI & Model", "Configure AI & Models")),
                        ("/model", preferences.tr("Đổi Model đang dùng", "Switch Active Model"))
                    ].filter { query.isEmpty || $0.cmd.contains(query) || $0.title.lowercased().contains(query) }

                    ForEach(systemShortcuts, id: \.cmd) { item in
                        Button {
                            replaceActiveTriggerToken(with: "\(item.cmd) ")
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.cmd)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(palette.isDark ? .cyan : .blue)
                                Text(item.title)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(hex: palette.currentLineBackground))
                            .cornerRadius(7)
                        }
                        .buttonStyle(.plain)
                    }

                    let matched = aiService.allSkills.filter {
                        query.isEmpty || $0.slashCommand.lowercased().contains(query) || $0.title.lowercased().contains(query)
                    }
                    ForEach(matched) { skill in
                        Button {
                            replaceActiveTriggerToken(with: "\(skill.slashCommand) ")
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(skill.slashCommand)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(.orange)
                                Text(skill.title)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(hex: palette.currentLineBackground))
                            .cornerRadius(7)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        activeSheet = .skillCreator
                    } label: {
                        Label(preferences.tr("Tạo Skill mới", "New Skill"), systemImage: "plus.circle")
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.18))
                            .foregroundColor(.orange)
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)

                case .mention(let query):
                    let builtins = ["@active", "@selection", "@problems", "@terminal", "@git"]
                    let safeFiles = cachedRelativeFilePaths
                        .filter { !AgentContextSecretGuard.isSensitivePath($0) }
                        .map { "@\($0)" }
                    let candidates = (builtins + safeFiles).filter {
                        query.isEmpty || $0.lowercased().contains(query)
                    }
                    ForEach(Array(candidates.prefix(14)), id: \.self) { item in
                        Button {
                            replaceActiveTriggerToken(with: "\(item) ")
                        } label: {
                            Text(item)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(builtins.contains(item) ? (palette.isDark ? .cyan : .blue) : Color(hex: palette.foreground))
                                .cornerRadius(7)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color(hex: palette.headerBackground))
    }

    // MARK: - 10. Pending Images Strip & Status Banners & Composer

    private func pendingImagesStrip(palette: IDEColorPalette) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pendingImages) { img in
                    ZStack(alignment: .topTrailing) {
                        if let uiImg = AIChatImageCache.image(for: img) {
                            Image(uiImage: uiImg)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color(hex: palette.accent).opacity(0.6), lineWidth: 1)
                                )
                        }
                        Button {
                            pendingImages.removeAll { $0.id == img.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundColor(.white)
                                .background(Color.black.opacity(0.7).clipShape(Circle()))
                        }
                        .offset(x: 4, y: -4)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color(hex: palette.headerBackground).opacity(0.85))
    }

    @ViewBuilder
    private func statusBannersSection(palette: IDEColorPalette) -> some View {
        if let statusNotice {
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(hex: palette.accent))
                Text(statusNotice)
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    self.statusNotice = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color(hex: palette.accent).opacity(0.12))
        }

        if let attachmentNotice {
            Text(attachmentNotice)
                .font(.system(size: 10.5))
                .foregroundColor(.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: palette.headerBackground))
        }

        if let voiceErr = voiceDictation.errorMessage {
            Text(voiceErr)
                .font(.system(size: 10.5))
                .foregroundColor(.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: palette.headerBackground))
        }

        if let agentErr = projectAgent.errorMessage {
            HStack(spacing: 6) {
                Text(agentErr)
                    .font(.system(size: 10.5))
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    projectAgent.errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.orange)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.orange.opacity(0.10))
        }

        if let authErr = localAuth.errorMessage, !authErr.isEmpty {
            HStack(spacing: 6) {
                Text(authErr)
                    .font(.system(size: 10.5))
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    localAuth.errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.orange)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.orange.opacity(0.10))
        }

        if let historyError = aiService.historySaveError {
            Text(preferences.tr("Chưa lưu được lịch sử chat: ", "Chat history was not saved: ") + historyError)
                .font(.system(size: 10.5))
                .foregroundColor(.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
        }
    }

    private func composerBar(palette: IDEColorPalette) -> some View {
        let placeholderText: String = {
            if isBusy {
                return preferences.tr("Gõ tiếp để xếp vào hàng đợi...", "Type next prompt to queue...")
            }
            switch aiService.activeChatMode {
            case .ask:
                return preferences.tr("Hỏi nhanh về code, /skill, @file...", "Ask about code, /skill, @file...")
            case .plan:
                return preferences.tr("Mô tả tính năng cần lập kế hoạch...", "Describe feature to architect & plan...")
            case .agent:
                return preferences.tr("Giao việc cho Agent (/fix, @file, đính ảnh)...", "Give Agent a goal (/fix, @file, attach image)...")
            }
        }()

        return HStack(alignment: .bottom, spacing: 6) {
            Menu {
                Button {
                    let remaining = max(1, Self.maxPendingImages - (pendingImages.count + inFlightImageAttachments))
                    NativeDocumentPickerPresenter.shared.presentPhotoLibraryPicker(maxCount: remaining) { images in
                        for image in images {
                            attachUIImage(image)
                        }
                    }
                } label: {
                    Label(preferences.tr("Chọn ảnh từ Thư viện", "Choose Photo from Library"), systemImage: "photo.on.rectangle")
                }

                Button {
                    NativeDocumentPickerPresenter.shared.presentCameraPicker { image in
                        attachUIImage(image)
                    }
                } label: {
                    Label(preferences.tr("Chụp ảnh bằng Camera", "Take Photo with Camera"), systemImage: "camera")
                }

                Button {
                    if let clipImg = UIPasteboard.general.image {
                        attachUIImage(clipImg)
                    } else {
                        attachmentNotice = preferences.tr("Clipboard hiện chưa có hình ảnh.", "No image found in clipboard.")
                    }
                } label: {
                    Label(preferences.tr("Dán ảnh từ Clipboard", "Paste Image from Clipboard"), systemImage: "doc.on.clipboard")
                }

                Divider()

                Button {
                    insertAtEnd("/")
                } label: {
                    Label(preferences.tr("Gắn Skill ('/')", "Insert '/' Skill"), systemImage: "slash.circle")
                }

                Button {
                    insertAtEnd("@")
                } label: {
                    Label(preferences.tr("Tag File / Context ('@')", "Tag File / Context ('@')"), systemImage: "at")
                }

                Button {
                    performCompactConversation()
                } label: {
                    Label(preferences.tr("Nén ngữ cảnh (/compact)", "Compact Context (/compact)"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(Color(hex: palette.accent))
                    .frame(width: 28, height: 32)
            }

            Group {
                if #available(iOS 16.0, *) {
                    TextField(placeholderText, text: $promptInput, axis: .vertical)
                        .lineLimit(1...4)
                } else {
                    TextField(placeholderText, text: $promptInput)
                }
            }
            .font(.system(size: 13))
            .padding(8)
            .background(Color(hex: palette.editorBackground))
            .foregroundColor(Color(hex: palette.foreground))
            .cornerRadius(8)
            .onSubmit {
                handleComposerPrimaryAction()
            }

            // Voice Dictation Toggle
            Button {
                if voiceDictation.isRecording {
                    voiceDictation.stop()
                } else {
                    voiceBasePrompt = promptInput
                    let localeID = isVN ? "vi-VN" : "en-US"
                    voiceDictation.toggle(localeIdentifier: localeID) { spoken in
                        let prefix = voiceBasePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                        promptInput = prefix.isEmpty ? spoken : "\(prefix) \(spoken)"
                    }
                }
            } label: {
                Image(systemName: voiceDictation.isRecording ? "mic.circle.fill" : "mic.circle")
                    .font(.system(size: 22))
                    .foregroundColor(voiceDictation.isRecording ? .red : Color(hex: palette.gutterForeground))
                    .frame(width: 28, height: 32)
            }
            .accessibilityLabel(preferences.tr("Nhập lệnh bằng giọng nói", "Voice Dictation"))

            if isBusy {
                if canQueueText {
                    Button {
                        enqueueCurrentPrompt()
                    } label: {
                        Image(systemName: "text.badge.plus")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(.orange)
                            .frame(width: 28, height: 32)
                    }
                    .accessibilityLabel(preferences.tr("Thêm vào hàng đợi", "Enqueue Prompt"))
                }

                Button {
                    stopActiveGeneration()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 26))
                        .foregroundColor(.red.opacity(0.88))
                }
                .accessibilityLabel(preferences.tr("Dừng Agent", "Stop Agent"))
            } else {
                Button {
                    handleComposerPrimaryAction()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 26))
                        .foregroundColor((!canSend || isSubmittingPrompt) ? .gray : Color(hex: palette.accent))
                }
                .disabled(!canSend || isSubmittingPrompt)
            }
        }
        .padding(8)
        .background(Color(hex: palette.headerBackground))
    }

    // MARK: - 11. Message Bubbles, Thinking Drawer, Compact Tool Timeline, Plan & Diff Cards

    @ViewBuilder
    private func messageBubble(_ msg: AIChatMessage, palette: IDEColorPalette) -> some View {
        if msg.role == .system {
            let isLongSystem = msg.text.count > 160
            let isExpanded = expandedSystemMessageIDs.contains(msg.id)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.top, 2)
                    Text(isLongSystem && !isExpanded ? String(msg.text.prefix(140)) + "…" : msg.text)
                        .font(.system(size: 10.5))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isLongSystem {
                        Button {
                            if isExpanded {
                                expandedSystemMessageIDs.remove(msg.id)
                            } else {
                                expandedSystemMessageIDs.insert(msg.id)
                            }
                        } label: {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .foregroundColor(Color(hex: palette.gutterForeground))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(hex: palette.currentLineBackground).opacity(0.6))
            .cornerRadius(8)
        } else {
            chatBubble(msg, palette: palette)
        }
    }

    @ViewBuilder
    private func chatBubble(_ msg: AIChatMessage, palette: IDEColorPalette) -> some View {
        let pendingEditsCount = msg.proposedEdits.filter { $0.state == .pending }.count
        let isLastStreamingAssistant = (msg.role == .assistant && msg.isStreaming && msg.id == aiService.messages.last?.id)
        let effectiveThinking: String? = {
            if let t = msg.thinkingText, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return t
            }
            if isLastStreamingAssistant && !onDeviceAgent.liveThinkingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return onDeviceAgent.liveThinkingText
            }
            return nil
        }()

        VStack(alignment: .leading, spacing: 8) {
            // Message Header
            HStack(spacing: 5) {
                if msg.role == .user {
                    Image(systemName: "person")
                        .font(.system(size: 9.5, weight: .semibold))
                } else {
                    AIProviderLogo(
                        brand: msg.providerBrandID.flatMap(AIProviderBrand.init(rawValue:))
                            ?? AIProviderBrand.model(msg.modelLabel ?? ""),
                        size: 15
                    )
                }

                Text(msg.role == .user ? preferences.tr("Bạn", "You") : "3012 Agent")
                    .font(.system(size: 10, weight: .bold))

                if let modeRaw = msg.modeRaw, let mode = AgentChatMode(rawValue: modeRaw) {
                    Text(mode.shortLabel)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(modeAccentColor(mode, palette: palette).opacity(0.18))
                        .foregroundColor(modeAccentColor(mode, palette: palette))
                        .cornerRadius(3)
                }

                if let model = msg.modelLabel, msg.role == .assistant {
                    Text(model)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .lineLimit(1)
                }

                if let provider = msg.providerLabel, msg.role == .assistant {
                    Text(provider)
                        .font(.system(size: 9))
                        .lineLimit(1)
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }

                Spacer(minLength: 4)

                if msg.role == .user {
                    Menu {
                        Button {
                            promptTimeTravel(to: msg)
                        } label: {
                            Label(
                                preferences.tr("Quay lại mốc này (Time-Travel)", "Time-Travel to Here"),
                                systemImage: "clock.arrow.circlepath"
                            )
                        }
                        Button {
                            forkThread(from: msg)
                        } label: {
                            Label(
                                preferences.tr("Rẽ nhánh hội thoại (Fork)", "Fork Thread Here"),
                                systemImage: "arrow.triangle.branch"
                            )
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                    }
                }
            }
            .foregroundColor(msg.role == .user ? Color(hex: palette.accent) : .green)

            // Attached Images
            if !msg.attachedImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(msg.attachedImages) { img in
                            if let uiImg = AIChatImageCache.image(for: img) {
                                Image(uiImage: uiImg)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            }

            // Collapsible Thinking Drawer (for assistant reasoning tokens)
            if msg.role == .assistant, let thinkingText = effectiveThinking {
                thinkingDrawer(
                    messageID: msg.id,
                    thinkingText: thinkingText,
                    durationSec: msg.thinkingDurationSec,
                    isLiveThinking: msg.isStreaming && msg.text.isEmpty,
                    palette: palette
                )
            }

            // Compact Grouped Tool Timeline (for assistant tool calls)
            if msg.role == .assistant && !msg.toolSteps.isEmpty {
                groupedToolTimeline(
                    messageID: msg.id,
                    steps: msg.toolSteps,
                    palette: palette
                )
            }

            // Message Body (Plain text during streaming for 60fps performance; NSCache markdown when finished)
            if msg.isStreaming && msg.text.isEmpty {
                if effectiveThinking == nil && msg.toolSteps.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.7)
                        Text(preferences.tr("Đang kết nối model...", "Connecting to model..."))
                            .font(.system(size: 11))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                }
            } else if !msg.text.isEmpty {
                if msg.isStreaming {
                    Text(msg.text + " ▍")
                        .font(.system(size: 12.5))
                        .foregroundColor(Color(hex: palette.foreground))
                        .textSelection(.enabled)
                } else {
                    Text(AIChatMarkdownCache.rendered(messageID: msg.id, text: msg.text))
                        .font(.system(size: 12.5))
                        .foregroundColor(Color(hex: palette.foreground))
                        .textSelection(.enabled)
                }
            }

            // Execution Plan Card with 1-Tap "Thực thi Plan (Agent)"
            if let plan = msg.executionPlan {
                executionPlanCard(plan: plan, messageID: msg.id, palette: palette)
            }

            // Multi-Edit Controls & Cross-Model Review Row
            if msg.role == .assistant && !msg.proposedEdits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if pendingEditsCount > 1 {
                            Button {
                                let pending = msg.proposedEdits.filter { $0.state == .pending }
                                applyEditsSafely(pending, messageID: msg.id)
                            } label: {
                                Label(
                                    preferences.tr("Duyệt tất cả (\(pendingEditsCount))", "Accept All (\(pendingEditsCount))"),
                                    systemImage: "checkmark.circle.fill"
                                )
                                .font(.system(size: 10, weight: .bold))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.green)
                                .foregroundColor(.white)
                                .cornerRadius(6)
                            }
                            .buttonStyle(.plain)

                            Button {
                                aiService.rejectAllEdits(in: msg.id)
                            } label: {
                                Label(preferences.tr("Từ chối hết", "Reject All"), systemImage: "xmark.circle")
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.red.opacity(0.18))
                                    .foregroundColor(.red)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            triggerCrossModelReview(for: msg.proposedEdits)
                        } label: {
                            HStack(spacing: 4) {
                                if isReviewingAlternateModel {
                                    ProgressView().scaleEffect(0.55)
                                } else {
                                    Image(systemName: "checkmark.shield")
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                                Text(preferences.tr("Review bằng model khác", "Cross-Model Review"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.purple.opacity(0.18))
                            .foregroundColor(.purple)
                            .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                        .disabled(isReviewingAlternateModel || isBusy)
                    }
                }
            }

            // Proposed SSH Test Command
            if let command = msg.proposedTestCommand {
                VStack(alignment: .leading, spacing: 5) {
                    Text(command)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Button(preferences.tr("Duyệt SSH test", "Review SSH test")) {
                        activeSheet = .projectTools(initialCommand: command)
                    }
                    .disabled(
                        msg.proposedEdits.contains(where: { $0.state == .pending })
                            || msg.workspacePath != WorkspaceManager.canonicalPath(workspace.rootURL)
                    )
                    if msg.proposedEdits.contains(where: { $0.state == .pending }) {
                        Text(preferences.tr(
                            "Áp dụng hoặc bỏ qua diff trước khi test",
                            "Resolve pending edits before testing"
                        ))
                        .font(.caption2)
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                }
            }

            // Resume Interrupted Codex Stream
            if msg.pendingCodexOperationID != nil && !msg.isStreaming && msg.role == .assistant {
                Button {
                    let generationRoot = workspace.rootURL
                    Task {
                        await aiService.resumeCodexStream(messageID: msg.id) { relPath in
                            safeExistingFileReader(relPath, expectedRoot: generationRoot)
                        }
                    }
                } label: {
                    Label(
                        preferences.tr("Tiếp tục nhận phản hồi Codex", "Resume Codex Stream"),
                        systemImage: "arrow.clockwise.circle.fill"
                    )
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(hex: palette.accent).opacity(0.22))
                    .foregroundColor(Color(hex: palette.accent))
                    .cornerRadius(6)
                }
                .disabled(aiService.isThinking)
            }

            // Per-File Edit Diff Cards
            ForEach(msg.proposedEdits) { edit in
                diffCard(messageID: msg.id, edit: edit, palette: palette)
            }
        }
        .padding(9)
        .background(
            msg.role == .user
                ? Color(hex: palette.accent).opacity(0.14)
                : Color(hex: palette.editorBackground)
        )
        .cornerRadius(10)
        .contextMenu {
            if msg.role == .user {
                Button {
                    promptTimeTravel(to: msg)
                } label: {
                    Label(
                        preferences.tr("Quay lại mốc này (Time-Travel)", "Time-Travel to Here"),
                        systemImage: "clock.arrow.circlepath"
                    )
                }
                Button {
                    forkThread(from: msg)
                } label: {
                    Label(
                        preferences.tr("Rẽ nhánh hội thoại (Fork)", "Fork Thread Here"),
                        systemImage: "arrow.triangle.branch"
                    )
                }
            }
            Button {
                UIPasteboard.general.string = msg.text
            } label: {
                Label(preferences.tr("Sao chép nội dung", "Copy Text"), systemImage: "doc.on.doc")
            }
        }
    }

    // MARK: - Collapsible Thinking Drawer

    private func thinkingDrawer(
        messageID: UUID,
        thinkingText: String,
        durationSec: Double?,
        isLiveThinking: Bool,
        palette: IDEColorPalette
    ) -> some View {
        let isExpanded = expandedThinkingMessageIDs.contains(messageID)
        let durationBadge: String = {
            if let dur = durationSec, dur > 0 {
                return String(format: "%.1fs", dur)
            }
            return isLiveThinking ? "…" : ""
        }()

        return VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isExpanded {
                        expandedThinkingMessageIDs.remove(messageID)
                    } else {
                        expandedThinkingMessageIDs.insert(messageID)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if isLiveThinking {
                        ProgressView().scaleEffect(0.6)
                    } else {
                        Image(systemName: "list.bullet.indent")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.purple)
                    }
                    Text(preferences.tr("Quá trình suy luận", "Reasoning"))
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.purple)
                    if !durationBadge.isEmpty {
                        Text("(\(durationBadge))")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView {
                    Text(thinkingText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 160)
                .padding(.horizontal, 8)
                .padding(.bottom, 7)
            }
        }
        .background(Color.purple.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.purple.opacity(0.24), lineWidth: 0.8)
        )
        .cornerRadius(7)
    }

    // MARK: - Compact Grouped Tool Timeline

    private func groupedToolTimeline(
        messageID: UUID,
        steps: [AgentInlineToolStep],
        palette: IDEColorPalette
    ) -> some View {
        let isExpanded = expandedToolTimelineMessageIDs.contains(messageID)
        var readCount = 0
        var editCount = 0
        var checkCount = 0
        var hasRunning = false
        var hasFailed = false

        for step in steps {
            if step.statusRaw == OnDeviceAgentStepStatus.running.rawValue
                || step.statusRaw == OnDeviceAgentStepStatus.awaitingApproval.rawValue {
                hasRunning = true
            } else if step.statusRaw == OnDeviceAgentStepStatus.failed.rawValue
                || step.statusRaw == OnDeviceAgentStepStatus.denied.rawValue {
                hasFailed = true
            }
            if let kind = AgentToolKind(rawValue: step.toolName) {
                if kind.isFileMutation {
                    editCount += 1
                } else if kind.isCommandExecution || kind == .getDiagnostics || kind == .getConsoleLogs || kind == .gitCommit {
                    checkCount += 1
                } else {
                    readCount += 1
                }
            } else {
                readCount += 1
            }
        }

        var segments: [String] = [
            preferences.tr("Đã dùng \(steps.count) công cụ", "Used \(steps.count) tool\(steps.count == 1 ? "" : "s")")
        ]
        if readCount > 0 {
            segments.append(preferences.tr("\(readCount) đọc", "\(readCount) read"))
        }
        if editCount > 0 {
            segments.append(preferences.tr("\(editCount) sửa", "\(editCount) edit"))
        }
        if checkCount > 0 {
            segments.append(preferences.tr("\(checkCount) kiểm tra", "\(checkCount) check"))
        }
        let summaryText = segments.joined(separator: " • ") + (hasRunning ? "" : (hasFailed ? " !" : " ✓"))
        let accentTint: Color = hasRunning ? (palette.isDark ? .cyan : .blue) : (hasFailed ? .orange : .green)

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isExpanded {
                        expandedToolTimelineMessageIDs.remove(messageID)
                    } else {
                        expandedToolTimelineMessageIDs.insert(messageID)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if hasRunning {
                        ProgressView().scaleEffect(0.6)
                    } else {
                        Image(systemName: hasFailed ? "exclamationmark.triangle.fill" : "wrench.and.screwdriver.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(accentTint)
                    }
                    Text(summaryText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
                        let toolKind = AgentToolKind(rawValue: step.toolName)
                        let statusColor = inlineToolStatusColor(step.statusRaw, palette: palette)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Image(systemName: toolKind?.symbol ?? "wrench")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(statusColor)
                                Text("#\(idx + 1) \(step.toolName)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.foreground))
                                Text(step.summary)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(1)
                                Spacer()
                                if let ms = step.durationMs {
                                    Text("\(ms)ms")
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                                Text(step.statusRaw)
                                    .font(.system(size: 8.5, weight: .bold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                                    .background(statusColor.opacity(0.18))
                                    .foregroundColor(statusColor)
                                    .cornerRadius(4)
                            }
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(4)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(6)
                        .background(Color(hex: palette.sidebarBackground))
                        .cornerRadius(6)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.bottom, 7)
            }
        }
        .background(Color(hex: palette.currentLineBackground).opacity(0.75))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(accentTint.opacity(0.28), lineWidth: 0.8)
        )
        .cornerRadius(7)
    }

    private func inlineToolStatusColor(_ raw: String, palette: IDEColorPalette) -> Color {
        switch raw {
        case OnDeviceAgentStepStatus.awaitingApproval.rawValue: return .orange
        case OnDeviceAgentStepStatus.running.rawValue: return palette.isDark ? .cyan : .blue
        case OnDeviceAgentStepStatus.succeeded.rawValue: return .green
        case OnDeviceAgentStepStatus.denied.rawValue: return palette.isDark ? .yellow : .orange
        case OnDeviceAgentStepStatus.failed.rawValue: return .red
        default: return .secondary
        }
    }

    // MARK: - Execution Plan Card Inside Plan Message

    private func executionPlanCard(
        plan: AgentExecutionPlan,
        messageID: UUID,
        palette: IDEColorPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.rectangle.fill")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.orange)
                Text(plan.title)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(Color(hex: palette.foreground))
                Spacer()
                if plan.isApproved {
                    Label(preferences.tr("Đã duyệt", "Approved"), systemImage: "checkmark.seal.fill")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.green)
                }
            }

            if !plan.targetFiles.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(plan.targetFiles, id: \.self) { file in
                            Text(file)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color(hex: palette.accent).opacity(0.16))
                                .foregroundColor(Color(hex: palette.accent))
                                .cornerRadius(4)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(plan.steps.enumerated()), id: \.element.id) { idx, step in
                    HStack(alignment: .top, spacing: 6) {
                        Text("\(idx + 1).")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(step.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(Color(hex: palette.foreground))
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 10))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                        }
                    }
                }
            }

            Button {
                executeApprovedPlan(plan, sourceMessageID: messageID)
            } label: {
                Label(
                    preferences.tr("Thực thi Plan (Agent)", "Execute Plan (Agent)"),
                    systemImage: "play.fill"
                )
                .font(.system(size: 11.5, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(isBusy ? Color.secondary.opacity(0.22) : Color.orange)
                .foregroundColor(isBusy ? .secondary : .white)
                .cornerRadius(7)
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
        }
        .padding(9)
        .background(Color.orange.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.orange.opacity(0.40), lineWidth: 1)
        )
        .cornerRadius(8)
    }

    // MARK: - Per-File Diff Card (With Hunk Review + Checkpoint-Safe Undo)

    @ViewBuilder
    private func diffCard(messageID: UUID, edit: AgentProposedEdit, palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: edit.existedBeforeEdit ? "doc.text.fill" : "doc.badge.plus")
                    .foregroundColor(Color(hex: palette.accent))
                Text(edit.relativePath)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("+\(edit.addedCount) -\(edit.removedCount)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                Spacer()
                switch edit.state {
                case .applied:
                    HStack(spacing: 6) {
                        Label(preferences.tr("Đã áp dụng", "Applied"), systemImage: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.green)
                        if edit.checkpointID != nil || edit.previousContent != nil || !edit.existedBeforeEdit {
                            Button {
                                undoAppliedEdit(messageID: messageID, edit: edit)
                            } label: {
                                Text("Undo")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.22))
                                    .foregroundColor(.orange)
                                    .cornerRadius(4)
                            }
                            .buttonStyle(.plain)
                            .disabled(projectAgent.isApplying || workspace.isApplyingAgentCheckpoint)
                        }
                    }
                case .rejected:
                    Label(preferences.tr("Đã bỏ qua", "Rejected"), systemImage: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                case .pending:
                    EmptyView()
                }
            }

            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(edit.diffPreviewLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(
                                line.hasPrefix("+") ? Color.green :
                                (line.hasPrefix("-") ? Color.red : Color(hex: palette.gutterForeground))
                            )
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 150)
            .background(Color(hex: palette.editorBackground))
            .cornerRadius(6)

            if edit.state == .pending {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button {
                            activeSheet = .hunkDiff(messageID: messageID, edits: [edit])
                        } label: {
                            Label(preferences.tr("Duyệt Hunk", "Review Hunks"), systemImage: "text.magnifyingglass")
                                .font(.system(size: 10.5, weight: .bold))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color(hex: palette.accent).opacity(0.22))
                                .foregroundColor(Color(hex: palette.accent))
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)

                        Button {
                            applyEditsSafely([edit], messageID: messageID)
                        } label: {
                            Label(preferences.tr("Accept", "Accept"), systemImage: "checkmark.circle.fill")
                                .font(.system(size: 10.5, weight: .bold))
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.green)
                                .foregroundColor(.white)
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)

                        Button {
                            aiService.markEditState(messageID: messageID, editID: edit.id, newState: .rejected)
                        } label: {
                            Label(preferences.tr("Reject", "Reject"), systemImage: "xmark")
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.red.opacity(0.2))
                                .foregroundColor(.red)
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(8)
        .background(Color(hex: palette.currentLineBackground))
        .cornerRadius(8)
        .disabled(projectAgent.isApplying)
    }

    // MARK: - 12. Context Inspector Panel (Zero Disk Syscalls)

    private var estimatedContextChars: Int {
        let activeChars: Int = {
            guard let tab = workspace.activeTab else { return 0 }
            let rel = workspace.relativePath(for: tab.fileURL)
            return AgentContextSecretGuard.isSensitivePath(rel) ? 0 : tab.content.count
        }()
        let memCap = aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
        let memChars = projectAgent.memory.context(maxCharacters: memCap).count
        let treeChars = cachedWorkspaceTree.count
        let consoleChars = min(1800, runner.consoleOutput.count)
        return activeChars + memChars + treeChars + consoleChars + promptInput.count
    }

    @ViewBuilder
    private func contextInspectorPanel(palette: IDEColorPalette) -> some View {
        let activeRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let isActiveSensitive = activeRel.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false
        let diagCount = intelligence?.diagnostics.count ?? 0
        let gitCount = gitService?.changedFiles.count ?? 0
        let memLen = projectAgent.memory.context(maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000).count
        let usage = aiService.currentContextUsage(systemPromptChars: estimatedContextChars)

        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(preferences.tr("Ngữ cảnh & Cửa sổ Token", "Context & Token Window"), systemImage: "eye.fill")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(Color(hex: palette.accent))
                Spacer()
                Text(formattedContextMeter(usage))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(contextMeterColor(usage: usage, palette: palette))
                Button {
                    performCompactConversation()
                } label: {
                    Text("/compact")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.20))
                        .foregroundColor(.orange)
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }

            HStack(spacing: 8) {
                Text(preferences.tr("File đang mở:", "Active:") + " \(activeRel ?? "—")")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(isActiveSensitive ? .orange : Color(hex: palette.foreground))
                    .lineLimit(1)
                if isActiveSensitive {
                    Text(preferences.tr("Đã ẩn (.env/key)", "Protected"))
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.orange)
                }
            }

            Text("Files: \(cachedRelativeFilePaths.count) • Memory: \(memLen) chars • @problems: \(diagCount) • @git: \(gitCount) • SecretGuard: ON")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundColor(Color(hex: palette.gutterForeground))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(hex: palette.currentLineBackground).opacity(0.85))
    }

    // MARK: - 13. Custom Slash Skill Manager Sheet

    private var skillCreatorSheet: some View {
        CompatibleNavigationContainer {
            Form {
                Section(preferences.tr("Tạo '/' Skill mới cho AI Agent", "Create New '/' Agent Skill")) {
                    TextField("/command (vd: /api, /clean)", text: $newSkillCmd)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(preferences.tr("Tên ngắn gọn", "Short Title"), text: $newSkillTitle)
                    TextField(
                        preferences.tr("Chỉ dẫn chi tiết cho AI khi gọi skill này...", "Instruction injected when calling this skill..."),
                        text: $newSkillInstruction
                    )
                    Button {
                        aiService.addCustomSkill(slashCommand: newSkillCmd, title: newSkillTitle, instruction: newSkillInstruction)
                        newSkillCmd = ""
                        newSkillTitle = ""
                        newSkillInstruction = ""
                    } label: {
                        Label(preferences.tr("Lưu Slash Skill", "Save Slash Skill"), systemImage: "checkmark.circle.fill")
                    }
                    .disabled(
                        newSkillCmd.trimmingCharacters(in: .whitespaces).isEmpty
                            || newSkillInstruction.trimmingCharacters(in: .whitespaces).isEmpty
                    )
                }

                Section(preferences.tr("Tất cả Skills (/cmd)", "Available Slash Skills")) {
                    ForEach(aiService.allSkills) { skill in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(skill.slashCommand) — \(skill.title)")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.orange)
                                Text(skill.summary)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if !skill.isBuiltIn {
                                Button(role: .destructive) {
                                    aiService.deleteCustomSkill(id: skill.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle(preferences.tr("Slash Skills (/)", "Agent '/' Skills"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        activeSheet = nil
                    }
                }
            }
        }
    }

    // MARK: - 14. Actions, Caching, Prompt Dispatch & Safety Guards

    private func refreshWorkspaceCache() {
        cachedWorkspaceTree = workspace.workspaceSummaryTree()
        cachedRelativeFilePaths = workspace.flattenFiles(in: workspace.fileTree)
            .map { workspace.relativePath(for: $0) }
            .filter { !AgentContextSecretGuard.isSensitivePath($0) }
    }

    private func insertAtEnd(_ token: String) {
        if !promptInput.isEmpty && !promptInput.hasSuffix(" ") && !promptInput.hasSuffix("\n") {
            promptInput += " "
        }
        promptInput += token
    }

    private func replaceActiveTriggerToken(with replacement: String) {
        guard !promptInput.isEmpty else {
            promptInput = replacement
            return
        }
        let start = promptInput.lastIndex(where: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .map { promptInput.index(after: $0) } ?? promptInput.startIndex
        promptInput.replaceSubrange(start..<promptInput.endIndex, with: replacement)
    }

    private func attachUIImage(_ image: UIImage) {
        let currentTotal = pendingImages.count + inFlightImageAttachments
        guard currentTotal < Self.maxPendingImages else {
            attachmentNotice = preferences.tr(
                "Tối đa \(Self.maxPendingImages) ảnh đính kèm cho mỗi tin nhắn.",
                "Maximum \(Self.maxPendingImages) attached images per message."
            )
            return
        }
        inFlightImageAttachments += 1
        attachmentNotice = nil

        Task {
            let compressed = await Task.detached(priority: .userInitiated) {
                NativeDocumentPickerPresenter.downscaleAndCompress(image)
            }.value
            inFlightImageAttachments = max(0, inFlightImageAttachments - 1)
            guard let compressed else { return }
            guard pendingImages.count < Self.maxPendingImages else {
                attachmentNotice = preferences.tr(
                    "Tối đa \(Self.maxPendingImages) ảnh đính kèm cho mỗi tin nhắn.",
                    "Maximum \(Self.maxPendingImages) attached images per message."
                )
                return
            }
            pendingImages.append(AIAttachmentImage(
                jpegData: compressed.data,
                width: compressed.width,
                height: compressed.height
            ))
        }
    }

    private func handleComposerPrimaryAction() {
        voiceDictation.stop()
        if isBusy {
            enqueueCurrentPrompt()
            return
        }
        guard canSend, !isSubmittingPrompt else { return }
        let current = promptInput
        let imgs = pendingImages
        promptInput = ""
        pendingImages = []
        attachmentNotice = nil
        statusNotice = nil
        suppressNextQueueDrain = false
        executePrompt(current, mode: aiService.activeChatMode, images: imgs)
    }

    private func enqueueCurrentPrompt() {
        let trimmed = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        suppressNextQueueDrain = false
        aiService.enqueuePrompt(trimmed, mode: aiService.activeChatMode)
        promptInput = ""
    }

    private func stopActiveGeneration() {
        suppressNextQueueDrain = true
        if onDeviceAgent.isRunning {
            onDeviceAgent.stop()
        }
        if aiService.isThinking {
            aiService.stopGenerating()
        }
    }

    private func drainQueuedPromptIfIdle() {
        guard !aiService.isThinking, !onDeviceAgent.isRunning, !isSubmittingPrompt else { return }
        if suppressNextQueueDrain {
            suppressNextQueueDrain = false
            return
        }
        guard let next = aiService.dequeueNextPrompt() else { return }
        Task { @MainActor in
            guard !aiService.isThinking, !onDeviceAgent.isRunning else { return }
            aiService.activeChatMode = next.mode
            executePrompt(next.text, mode: next.mode, images: [])
        }
    }

    private func performCompactConversation() {
        guard !isBusy else { return }
        if aiService.compactActiveConversation(keepRecent: 6) != nil {
            statusNotice = preferences.tr(
                "Đã nén lịch sử cũ vào bộ nhớ tóm tắt để giảm token.",
                "Compacted earlier turns into memory summary to free context tokens."
            )
        } else {
            statusNotice = preferences.tr(
                "Cuộc hội thoại hiện còn ngắn (≤ 6 lượt), chưa cần nén.",
                "Conversation is still short (≤ 6 turns); nothing to compact yet."
            )
        }
    }

    private func executeApprovedPlan(_ plan: AgentExecutionPlan, sourceMessageID: UUID?) {
        guard !isBusy else { return }
        var approved = plan
        approved.isApproved = true
        onDeviceAgent.activePlan = approved
        isLivePlanExpanded = true
        let resolvedMessageID = sourceMessageID
            ?? aiService.messages.last(where: { $0.executionPlan?.id == plan.id })?.id
        if let targetMessageID = resolvedMessageID {
            aiService.mutateMessage(targetMessageID) { msg in
                msg.executionPlan = approved
            }
        }
        aiService.activeChatMode = .agent
        suppressNextQueueDrain = false

        let stepsList = approved.steps.enumerated().map { idx, step in
            let detailSuffix = step.detail.isEmpty ? "" : " — \(step.detail)"
            return "\(idx + 1). \(step.title)\(detailSuffix)"
        }.joined(separator: "\n")
        let filesLine = approved.targetFiles.isEmpty
            ? ""
            : "\nTarget files: \(approved.targetFiles.joined(separator: ", "))"

        let executionPrompt = """
        Execute the approved plan "\(approved.title)" step by step in Agent mode.\(filesLine)

        Steps:
        \(stepsList)
        """
        executePrompt(executionPrompt, mode: .agent, images: [])
    }

    private func executePrompt(_ rawText: String, mode: AgentChatMode, images: [AIAttachmentImage]) {
        guard !isSubmittingPrompt else { return }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        // Intercept local slash commands in ALL modes (Ask / Plan / Agent)
        if images.isEmpty {
            let low = trimmed.lowercased()
            if low == "/config" || low == "/model" {
                activeSheet = .config
                return
            }
            if low == "/memory" || low == "/checkpoints" || low == "/sshtest" {
                activeSheet = .projectTools(initialCommand: nil)
                return
            }
            if low == "/compact" {
                performCompactConversation()
                return
            }
        }

        guard !trimmed.isEmpty || !images.isEmpty else { return }
        isSubmittingPrompt = true
        autoFollowBottom = true

        let usesCodexBridge = (aiService.activeProfile?.format == .codexAccount)

        if (mode == .agent || mode == .plan) && !usesCodexBridge {
            let diagSummary = buildDiagnosticsSummary()
            let lastOut = runner.consoleOutput
            onDeviceAgent.runUnifiedTurn(
                userPrompt: trimmed,
                mode: mode,
                attachedImages: images,
                aiService: aiService,
                workspace: workspace,
                runner: runner,
                projectAgent: projectAgent,
                sshService: sshService,
                gitService: gitService,
                intelligence: intelligence,
                theosService: theosService,
                lastConsoleOutput: lastOut,
                diagnosticsSummary: diagSummary
            )
            isSubmittingPrompt = false
        } else {
            submitDirectChatPrompt(trimmed, images: images)
        }
    }

    private func submitDirectChatPrompt(_ text: String, images: [AIAttachmentImage] = []) {
        let generationRoot = workspace.rootURL
        let activePath = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let activeCode: String? = {
            guard let tab = workspace.activeTab, !tab.isReadOnlyLargeFile else { return nil }
            if let activePath, AgentContextSecretGuard.isSensitivePath(activePath) { return nil }
            return tab.content
        }()
        let snippet = workspace.selectedSnippetInActiveTab()
        let tree = cachedWorkspaceTree.isEmpty ? workspace.workspaceSummaryTree() : cachedWorkspaceTree
        let lastOut = runner.consoleOutput
        let diagText = buildDiagnosticsSummary()

        let gitText: String = {
            guard let git = gitService, !git.changedFiles.isEmpty else { return "" }
            return "Branch: \(git.currentBranch)\n"
                + git.changedFiles.prefix(15).map {
                    "[\($0.statusBadge)] \($0.relativePath) (+\($0.addedLines)/-\($0.removedLines))"
                }.joined(separator: "\n")
        }()

        Task {
            defer { isSubmittingPrompt = false }
            await projectAgent.activate(generationRoot)
            guard workspace.rootURL == generationRoot else { return }
            await projectAgent.record("request", text, project: generationRoot)
            await aiService.sendPrompt(
                userPrompt: text,
                workspaceTree: tree,
                activeFilePath: activePath,
                activeFileContent: activeCode,
                selectedSnippet: snippet,
                lastConsoleOutput: lastOut,
                attachedImages: images,
                diagnosticsSummary: diagText,
                gitDiffSummary: gitText,
                workspaceRootPath: WorkspaceManager.canonicalPath(generationRoot),
                projectMemoryContext: projectAgent.memory.context(
                    maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
                ),
                existingFileReader: { relPath in
                    safeExistingFileReader(relPath, expectedRoot: generationRoot)
                }
            )
            if workspace.rootURL == generationRoot,
               let reply = aiService.messages.last,
               reply.role == .assistant,
               !reply.isStreaming {
                if let plan = reply.executionPlan {
                    onDeviceAgent.activePlan = plan
                }
                let paths = reply.proposedEdits.map(\.relativePath).joined(separator: ", ")
                await projectAgent.record(
                    "agent response",
                    String(reply.text.prefix(1800)) + "\nProposed files: " + paths,
                    project: generationRoot
                )
            }
        }
    }

    private func buildDiagnosticsSummary() -> String {
        guard let intel = intelligence, !intel.diagnostics.isEmpty else { return "" }
        return intel.diagnostics.prefix(20).map {
            "Line \($0.line) [\($0.severity)]: \($0.message)"
        }.joined(separator: "\n")
    }

    private func safeExistingFileReader(_ relPath: String, expectedRoot: URL) -> String? {
        guard workspace.rootURL == expectedRoot,
              WorkspaceManager.isSafeRelativeSyncPath(relPath),
              !AgentContextSecretGuard.isSensitivePath(relPath) else { return nil }
        let clean = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let url = workspace.rootURL.appendingPathComponent(clean)
        let canonRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let canonTarget = WorkspaceManager.canonicalPath(url)
        guard canonTarget == canonRoot || canonTarget.hasPrefix(canonRoot + "/") else { return nil }
        if let tab = workspace.openTabs.first(where: { $0.fileURL.standardizedFileURL == url.standardizedFileURL }) {
            return tab.isReadOnlyLargeFile ? nil : tab.content
        }
        return TextFileTransaction.readSnapshot(at: url, maxBytes: 256 * 1024)
    }

    // MARK: - 15. Checkpoint-Safe Apply, Partial Hunk Apply, Undo, Time-Travel, Fork & Cross-Model Review

    private func applyEditsSafely(_ edits: [AgentProposedEdit], messageID: UUID) {
        guard !edits.isEmpty, !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        let priorCheckpointID = projectAgent.checkpoints.first?.id
        let appliedIDs = Set(edits.map(\.id))

        Task {
            projectAgent.errorMessage = nil
            await projectAgent.apply(edits, messageID: messageID, workspace: workspace, ai: aiService)
            if projectAgent.errorMessage == nil,
               let latestCP = projectAgent.checkpoints.first,
               latestCP.id != priorCheckpointID,
               latestCP.state == .applied {
                aiService.mutateMessage(messageID) { msg in
                    msg.recordCheckpoint(latestCP.id)
                    for idx in msg.proposedEdits.indices where appliedIDs.contains(msg.proposedEdits[idx].id) {
                        if msg.proposedEdits[idx].state == .applied {
                            msg.proposedEdits[idx].checkpointID = latestCP.id
                        }
                    }
                }
            }
        }
    }

    private func applyPartialHunkEdits(
        _ pairs: [(originalEditID: UUID, resolvedEdit: AgentProposedEdit)],
        messageID: UUID
    ) {
        guard !pairs.isEmpty, !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        guard let targetMsg = aiService.messages.first(where: { $0.id == messageID }) else { return }

        var resolvedPairs: [(originalEditID: UUID, resolvedEdit: AgentProposedEdit)] = []
        for pair in pairs {
            var updated = pair.resolvedEdit
            if let existing = targetMsg.proposedEdits.first(where: { $0.id == pair.originalEditID }),
               updated.workspacePath == nil {
                updated.workspacePath = existing.workspacePath
            }
            resolvedPairs.append((originalEditID: pair.originalEditID, resolvedEdit: updated))
        }
        let editsToApply = resolvedPairs.map(\.resolvedEdit)
        guard !editsToApply.isEmpty else { return }

        let priorCheckpointID = projectAgent.checkpoints.first?.id
        Task {
            projectAgent.errorMessage = nil
            await projectAgent.apply(editsToApply, messageID: messageID, workspace: workspace, ai: aiService)
            if projectAgent.errorMessage == nil,
               let latestCP = projectAgent.checkpoints.first,
               latestCP.id != priorCheckpointID,
               latestCP.state == .applied {
                aiService.mutateMessage(messageID) { msg in
                    msg.recordCheckpoint(latestCP.id)
                    for pair in resolvedPairs {
                        var appliedEdit = pair.resolvedEdit
                        appliedEdit.state = .applied
                        appliedEdit.checkpointID = latestCP.id
                        if let idx = msg.proposedEdits.firstIndex(where: { $0.id == pair.originalEditID }) {
                            msg.proposedEdits[idx] = appliedEdit
                        }
                    }
                }
            }
        }
    }

    private func undoAppliedEdit(messageID: UUID, edit: AgentProposedEdit) {
        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        if let cpID = edit.checkpointID {
            Task {
                projectAgent.errorMessage = nil
                await projectAgent.restore(cpID, workspace: workspace, ai: aiService)
                let stillApplied = projectAgent.checkpoints.first(where: { $0.id == cpID })?.state == .applied
                if projectAgent.errorMessage == nil && !stillApplied {
                    let affectedMessageIDs = aiService.messages
                        .filter { msg in
                            msg.id == messageID
                                || msg.proposedEdits.contains(where: { $0.checkpointID == cpID })
                                || msg.messageCheckpointID == cpID
                                || msg.messageCheckpointIDs.contains(cpID)
                        }
                        .map(\.id)
                    for targetMsgID in affectedMessageIDs {
                        aiService.mutateMessage(targetMsgID) { msg in
                            for idx in msg.proposedEdits.indices {
                                if msg.proposedEdits[idx].checkpointID == cpID
                                    || (targetMsgID == messageID && msg.proposedEdits[idx].id == edit.id) {
                                    msg.proposedEdits[idx].state = .pending
                                    msg.proposedEdits[idx].checkpointID = nil
                                }
                            }
                            msg.messageCheckpointIDs.removeAll { $0 == cpID }
                            if msg.messageCheckpointID == cpID {
                                msg.messageCheckpointID = msg.messageCheckpointIDs.last
                            }
                        }
                    }
                } else if let err = projectAgent.errorMessage, !err.isEmpty {
                    statusNotice = err
                }
            }
        } else {
            aiService.revertAppliedEdit(
                messageID: messageID,
                editID: edit.id,
                restoreHandler: { targetEdit in
                    workspace.applyProposedAgentEdit(targetEdit, reverting: true)
                }
            )
        }
    }

    private func promptTimeTravel(to msg: AIChatMessage) {
        var targetCheckpointIDs = Set<UUID>()
        if let targetIdx = aiService.messages.firstIndex(where: { $0.id == msg.id }) {
            let trailing = aiService.messages[(targetIdx + 1)...]
            for laterMsg in trailing {
                targetCheckpointIDs.formUnion(laterMsg.messageCheckpointIDs)
                if let cpID = laterMsg.messageCheckpointID {
                    targetCheckpointIDs.insert(cpID)
                }
                for edit in laterMsg.proposedEdits where edit.state == .applied {
                    if let cpID = edit.checkpointID {
                        targetCheckpointIDs.insert(cpID)
                    }
                }
            }
        }
        // Strictly newest-first order matching projectAgent.checkpoints
        let checkpointsToRestore: [UUID] = projectAgent.checkpoints
            .filter { $0.state == .applied && targetCheckpointIDs.contains($0.id) }
            .map(\.id)

        let preview = String(msg.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        activeAlert = .confirmTimeTravel(
            messageID: msg.id,
            checkpointIDs: checkpointsToRestore,
            preview: preview.isEmpty ? "..." : preview
        )
    }

    private func performTimeTravel(toMessageID messageID: UUID, checkpointIDs: [UUID]) {
        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else {
            statusNotice = preferences.tr(
                "Đang có thao tác checkpoint khác — vui lòng đợi xong rồi thử lại.",
                "Another checkpoint operation is in progress — please try again shortly."
            )
            return
        }
        stopActiveGeneration()
        onDeviceAgent.activePlan = nil
        Task {
            for cpID in checkpointIDs {
                projectAgent.errorMessage = nil
                await projectAgent.restore(cpID, workspace: workspace, ai: aiService)
                if let err = projectAgent.errorMessage, !err.isEmpty {
                    activeAlert = .notice(
                        title: preferences.tr("Không thể khôi phục Checkpoint", "Checkpoint Restore Failed"),
                        message: preferences.tr(
                            "Đã dừng Time-Travel để bảo vệ lịch sử hội thoại và dữ liệu:\n\(err)",
                            "Time-Travel aborted to protect chat history and files:\n\(err)"
                        )
                    )
                    statusNotice = err
                    return
                }
                if projectAgent.checkpoints.first(where: { $0.id == cpID })?.state == .applied {
                    let msg = preferences.tr(
                        "Không thể khôi phục một checkpoint (chưa lưu được tab hoặc dự án đang bận). Đã hủy Time-Travel để giữ nguyên lịch sử.",
                        "Could not restore a checkpoint (unsaved tab or project busy). Time-Travel aborted to preserve chat history."
                    )
                    activeAlert = .notice(
                        title: preferences.tr("Không thể khôi phục Checkpoint", "Checkpoint Restore Failed"),
                        message: msg
                    )
                    statusNotice = msg
                    return
                }
            }
            aiService.truncateMessages(toIncluding: messageID)
            statusNotice = preferences.tr(
                "Đã quay lại mốc hội thoại đã chọn.",
                "Restored conversation to the selected checkpoint."
            )
        }
    }

    private func forkThread(from msg: AIChatMessage) {
        stopActiveGeneration()
        if aiService.forkSession(fromMessageID: msg.id) != nil {
            onDeviceAgent.activePlan = nil
            statusNotice = preferences.tr(
                "Đã rẽ nhánh sang phiên chat mới từ mốc này.",
                "Forked into a new chat thread from this message."
            )
        }
    }

    private func isActiveProfileBusinessIsolated() -> Bool {
        guard let active = aiService.activeProfile else { return false }
        if aiService.isProfileBusinessIsolated(active) { return true }
        if active.format == .codexAccount {
            let selectedID = active.codexWorkspaceID ?? codexAccount.workspaceCatalog?.selectedWorkspaceId
            let selectedWS = codexAccount.workspaceCatalog?.workspaces.first(where: { $0.id == selectedID })
            let classification = codexWorkspaceClassification(
                workspace: selectedWS,
                planType: codexAccount.status?.account?.planType
            )
            return classification == .business || classification == .edu
        }
        return false
    }

    private func triggerCrossModelReview(for edits: [AgentProposedEdit]) {
        guard !edits.isEmpty, !isReviewingAlternateModel else { return }

        // Hard Privacy Guard: Strictly block cross-model review on Business/Edu-isolated ChatGPT/Codex profiles
        if isActiveProfileBusinessIsolated(), let active = aiService.activeProfile {
            activeAlert = .notice(
                title: preferences.tr("Bị chặn bởi Cách ly Business/Edu", "Blocked by Business/Edu Isolation"),
                message: preferences.tr(
                    "Bạn đang dùng Workspace ChatGPT Business/Edu (\(active.localWorkspaceName ?? active.name)). Để bảo mật dữ liệu tổ chức, 3012 chặn gửi diff sang model/nhà cung cấp bên ngoài.",
                    "You are currently on a Business/Edu-isolated ChatGPT workspace (\(active.localWorkspaceName ?? active.name)). To protect organization data, 3012 blocks sending diffs to external models."
                )
            )
            return
        }

        let diffSummary = edits.map { edit in
            let preview = edit.diffPreviewLines.prefix(120).joined(separator: "\n")
            return "=== \(edit.relativePath) (+\(edit.addedCount) -\(edit.removedCount)) ===\n\(preview)"
        }.joined(separator: "\n\n")

        let treeSnapshot = cachedWorkspaceTree.isEmpty ? workspace.workspaceSummaryTree() : cachedWorkspaceTree
        isReviewingAlternateModel = true
        statusNotice = preferences.tr(
            "Đang gửi diff để model độc lập kiểm duyệt...",
            "Requesting independent cross-model code review..."
        )

        Task {
            defer { isReviewingAlternateModel = false }
            let result = await aiService.reviewChangesWithAlternateModel(
                diffSummary: diffSummary,
                workspaceTree: treeSnapshot
            )
            switch result {
            case .success(let outcome):
                let header = outcome.usedAlternateModel
                    ? preferences.tr(
                        "**Kiểm duyệt độc lập (\(outcome.modelLabel)):**",
                        "**Independent Cross-Model Review (\(outcome.modelLabel)):**"
                    )
                    : preferences.tr(
                        "**Kiểm duyệt mã nguồn (\(outcome.modelLabel)):**\n_(Chỉ có 1 nhà cung cấp khả dụng — thêm provider khác trong Cấu hình AI để kiểm duyệt chéo độc lập.)_",
                        "**Code Review (\(outcome.modelLabel)):**\n_(Only one eligible provider configured — add another provider in AI Settings for independent cross-model review.)_"
                    )
                var reviewMsg = AIChatMessage(
                    role: .assistant,
                    text: "\(header)\n\n\(outcome.reviewText)",
                    modelLabel: outcome.modelLabel,
                    modeRaw: AgentChatMode.ask.rawValue
                )
                reviewMsg.providerLabel = preferences.tr("Code Reviewer", "Code Reviewer")
                reviewMsg.workspacePath = WorkspaceManager.canonicalPath(workspace.rootURL)
                aiService.appendMessage(reviewMsg)
                statusNotice = nil

            case .failure(let err):
                statusNotice = preferences.tr("Review thất bại: ", "Cross-model review failed: ") + err.localizedDescription
            }
        }
    }
}
