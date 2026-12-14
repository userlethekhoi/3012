import Foundation
import SwiftUI
import UIKit

private struct AgentChatBottomAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private extension View {
    @ViewBuilder
    func compatibleInteractiveKeyboardDismiss() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }
}

// MARK: - Unified Sheet & Alert Enums (Zero Stacked Modals/Alerts)

private enum AgentPanelSheet: Identifiable {
    case projectTools(initialCommand: String?)
    case config
    case skillCreator
    case aiArena
    case hunkDiff(messageID: UUID, edits: [AgentProposedEdit])
    case imagePreview(AIAttachmentImage)

    var id: String {
        switch self {
        case .projectTools(let cmd):
            return "projectTools-\(cmd ?? "none")"
        case .config:
            return "config"
        case .skillCreator:
            return "skillCreator"
        case .aiArena:
            return "aiArena"
        case .hunkDiff(let messageID, let edits):
            let firstID = edits.first?.id.uuidString ?? "empty"
            return "hunkDiff-\(messageID.uuidString)-\(firstID)-\(edits.count)"
        case .imagePreview(let img):
            return "imagePreview-\(img.id.uuidString)"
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

// MARK: - Full-Screen ChatGPT / Claude / Gemini Mobile AI Workspace

public struct AIAgentSidePanel: View {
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
    var isFullScreenMode: Bool
    var onToggleFullScreen: (() -> Void)?
    var onCaptureLivePreview: (() async -> Data?)?
    var onInsertCodeInEditor: ((String) -> Void)?

    // UI & cached state (NEVER holds composer typing state or live streamState!)
    @State private var showHistoryDrawer: Bool = false
    @State private var editDraftText: String? = nil
    @State private var statusNotice: String? = nil
    @State private var activeSheet: AgentPanelSheet? = nil
    @State private var activeAlert: AgentPanelAlert? = nil
    @State private var newSkillCmd: String = ""
    @State private var newSkillTitle: String = ""
    @State private var newSkillInstruction: String = ""
    @State private var showContextInspector: Bool = false
    @State private var isLivePlanExpanded: Bool = true
    @State private var cachedWorkspaceTree: String = ""
    @State private var cachedRelativeFilePaths: [String] = []
    @State private var cachedContextUsage: AgentContextUsage = AgentContextUsage(usedTokens: 0, windowTokens: 128_000)
    @State private var autoFollowBottom: Bool = true
    @State private var lastBottomAnchorMaxY: CGFloat = 0
    @State private var lastViewportHeight: CGFloat = 0
    @State private var isSubmittingPrompt: Bool = false
    @State private var isReviewingAlternateModel: Bool = false
    @State private var isRollingBackLastRun: Bool = false
    @State private var isCapturingEmptyStatePreview: Bool = false
    @State private var suppressNextQueueDrain: Bool = false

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
        onClose: @escaping () -> Void,
        isFullScreenMode: Bool = false,
        onToggleFullScreen: (() -> Void)? = nil,
        onCaptureLivePreview: (() async -> Data?)? = nil,
        onInsertCodeInEditor: ((String) -> Void)? = nil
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
        self.isFullScreenMode = isFullScreenMode
        self.onToggleFullScreen = onToggleFullScreen
        self.onCaptureLivePreview = onCaptureLivePreview
        self.onInsertCodeInEditor = onInsertCodeInEditor
    }

    private var isBusy: Bool {
        aiService.isThinking || onDeviceAgent.isRunning
    }

    private var isVN: Bool {
        preferences.appLanguage == .vietnamese
    }

    private var activeBrand: AIProviderBrand? {
        aiService.activeProfile?.chatBrand ?? aiService.activeProfile?.displayBrand
    }

    private var activeProviderTitle: String {
        AIChatBrandingHelper.providerDisplayName(for: aiService.activeProfile)
    }

    private var activeModelShortLabel: String {
        AIChatBrandingHelper.shortModelName(aiService.modelName, fallback: activeProviderTitle)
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

    private var shouldShowConditionalStatusStrip: Bool {
        isActiveProfileBusinessIsolated()
            || cachedContextUsage.ratio >= 0.50
            || showContextInspector
            || !onDeviceAgent.lastRunModifiedFiles.isEmpty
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

    // MARK: - Body

    public var body: some View {
        let palette = preferences.activePalette

        GeometryReader { containerGeo in
            ZStack(alignment: .leading) {
                mainChatWorkspace(palette: palette)

                if showHistoryDrawer {
                    Color.black.opacity(0.38)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.2)) {
                                showHistoryDrawer = false
                            }
                        }
                        .transition(.opacity)
                        .zIndex(1)

                    let drawerWidth = min(312, max(256, containerGeo.size.width * 0.82))
                    AIChatHistoryDrawer(
                        aiService: aiService,
                        projectPath: workspace.rootURL.path,
                        palette: palette,
                        isVietnamese: isVN,
                        onSelectSession: { sessionID in
                            aiService.switchSession(to: sessionID)
                            onDeviceAgent.activePlan = nil
                            onDeviceAgent.clearLastRunSummary()
                            autoFollowBottom = true
                            refreshContextBudget()
                        },
                        onCreateNewSession: {
                            startFreshChat()
                        },
                        onDeleteSession: { sessionID in
                            aiService.deleteSession(id: sessionID)
                            onDeviceAgent.activePlan = nil
                            refreshContextBudget()
                        },
                        onOpenAISettings: {
                            activeSheet = .config
                        },
                        onOpenProjectTools: {
                            activeSheet = .projectTools(initialCommand: nil)
                        },
                        onOpenAIArena: {
                            activeSheet = .aiArena
                        },
                        onOpenSkillCreator: {
                            activeSheet = .skillCreator
                        },
                        onDismiss: {
                            withAnimation(.easeOut(duration: 0.2)) {
                                showHistoryDrawer = false
                            }
                        }
                    )
                    .frame(width: drawerWidth)
                    .shadow(color: Color.black.opacity(0.28), radius: 14, x: 4, y: 0)
                    .gesture(
                        DragGesture(minimumDistance: 16)
                            .onEnded { value in
                                if value.translation.width < -50 {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        showHistoryDrawer = false
                                    }
                                }
                            }
                    )
                    .transition(.move(edge: .leading))
                    .zIndex(2)
                }
            }
        }
        .background(Color(hex: palette.editorBackground))
        .onAppear {
            refreshWorkspaceCache()
            refreshContextBudget()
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
            showHistoryDrawer = false
            onDeviceAgent.stop()
            statusNotice = nil
            refreshWorkspaceCache()
            refreshContextBudget()
        }
        .onChange(of: aiService.messages.count) { _ in
            refreshContextBudget()
        }
        .onChange(of: aiService.isThinking) { _ in
            refreshContextBudget()
            drainQueuedPromptIfIdle()
        }
        .onChange(of: onDeviceAgent.isRunning) { _ in
            refreshContextBudget()
            drainQueuedPromptIfIdle()
        }
        .onChange(of: aiService.activeProfileID) { _ in
            if onDeviceAgent.isRunning {
                onDeviceAgent.stop()
            }
            refreshContextBudget()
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

            case .aiArena:
                AIArenaSheet(
                    aiService: aiService,
                    workspace: workspace,
                    preferences: preferences
                )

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

            case .imagePreview(let img):
                AIImageLightboxSheet(
                    attachment: img,
                    isVietnamese: isVN,
                    onDismiss: { activeSheet = nil }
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

    // MARK: - Main Workspace Column

    private func mainChatWorkspace(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            topNavigationBar(palette: palette)

            if shouldShowConditionalStatusStrip {
                conditionalStatusStrip(palette: palette)
            }

            if showContextInspector {
                contextInspectorPanel(palette: palette)
            }

            if let livePlan = currentLivePlan {
                livePlanChecklistBanner(plan: livePlan, palette: palette)
            }

            Divider().overlay(AIChatBrandingHelper.subtleHairlineColor(palette))

            if aiService.messages.isEmpty {
                emptyCanvasView(palette: palette)
            } else {
                chatTimelineView(palette: palette)
            }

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

            // Transient Status / Error Notices
            statusBannersSection(palette: palette)

            // Isolated Floating Pill Composer (owns all typing & dictation state)
            let activeRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
            AIChatComposerView(
                activeChatMode: aiService.activeChatMode,
                permissionLevel: onDeviceAgent.permissionLevel,
                maxSteps: onDeviceAgent.maxSteps,
                autoVerifyAfterEdit: onDeviceAgent.autoVerifyAfterEdit,
                hasSessionToolGrants: !onDeviceAgent.sessionAllowedTools.isEmpty,
                isBusy: isBusy,
                isSubmittingPrompt: isSubmittingPrompt,
                palette: palette,
                isVietnamese: isVN,
                workspaceRootPath: workspace.rootURL.path,
                skills: aiService.allSkills,
                relativeFilePaths: cachedRelativeFilePaths,
                activeTabTitle: workspace.activeTab?.title,
                activeTabRelativePath: activeRel,
                hasSelectionSnippet: workspace.selectedSnippetInActiveTab() != nil,
                editDraftText: $editDraftText,
                onCaptureLivePreview: onCaptureLivePreview,
                onChangeMode: { mode in
                    aiService.activeChatMode = mode
                },
                onChangePermission: { level in
                    onDeviceAgent.permissionLevel = level
                },
                onChangeMaxSteps: { limit in
                    onDeviceAgent.maxSteps = limit
                },
                onToggleAutoVerify: {
                    onDeviceAgent.autoVerifyAfterEdit.toggle()
                },
                onRevokeSessionGrants: {
                    onDeviceAgent.resetSessionPermissions()
                },
                onOpenSkillCreator: {
                    activeSheet = .skillCreator
                },
                onCompact: {
                    performCompactConversation()
                },
                onPreviewImage: { img in
                    activeSheet = .imagePreview(img)
                },
                onSubmitPrompt: { text, images in
                    statusNotice = nil
                    suppressNextQueueDrain = false
                    executePrompt(text, mode: aiService.activeChatMode, images: images)
                },
                onEnqueuePrompt: { text in
                    suppressNextQueueDrain = false
                    aiService.enqueuePrompt(text, mode: aiService.activeChatMode)
                },
                onStopGeneration: {
                    stopActiveGeneration()
                }
            )
            .padding(.top, 4)
        }
        .background(Color(hex: palette.editorBackground))
    }

    // MARK: - 1. Clean 3-Item Top Bar (48pt Height)

    private func topNavigationBar(palette: IDEColorPalette) -> some View {
        HStack(spacing: 6) {
            // Left: Sidebar / History Drawer Toggle (36x36)
            Button {
                dismissKeyboard()
                withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                    showHistoryDrawer.toggle()
                }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preferences.tr("Lịch sử đoạn chat", "Chat History"))

            Spacer(minLength: 4)

            // Center: Model Selector Pill
            centeredModelSelectorPill(palette: palette)

            Spacer(minLength: 4)

            // Right: New Chat + Optional iPad Full-Screen Toggle + Code/Close Pill
            HStack(spacing: 4) {
                Button {
                    startFreshChat()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundColor(Color(hex: palette.foreground))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preferences.tr("Đoạn chat mới", "New Chat"))

                if let onToggleFullScreen {
                    Button {
                        onToggleFullScreen()
                    } label: {
                        Image(
                            systemName: isFullScreenMode
                                ? "arrow.down.right.and.arrow.up.left"
                                : "arrow.up.left.and.arrow.down.right"
                        )
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Color(hex: palette.foreground))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        isFullScreenMode
                            ? preferences.tr("Thu gọn khung chia đôi", "Switch to Split View")
                            : preferences.tr("Mở toàn màn hình", "Expand Full Screen")
                    )
                }

                Button {
                    dismissKeyboard()
                    onClose()
                } label: {
                    if isFullScreenMode {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("Code")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(Color(hex: palette.foreground))
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.8)
                        )
                    } else {
                        Image(systemName: "xmark")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(width: 32, height: 32)
                            .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                            .clipShape(Circle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preferences.tr("Quay lại trình soạn thảo Code", "Return to Code Editor"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background(Color(hex: palette.editorBackground))
    }

    private func centeredModelSelectorPill(palette: IDEColorPalette) -> some View {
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

            // Personal <-> Business Workspace Switching (with Isolation Alert)
            workspaceSwitchMenuSection()

            Section(preferences.tr("Ngữ cảnh & Công cụ", "Context & Tools")) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showContextInspector.toggle()
                    }
                } label: {
                    let meter = formattedContextMeter(cachedContextUsage)
                    Label(
                        preferences.tr("Ngữ cảnh (\(meter))", "Context (\(meter))"),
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
                        preferences.tr("Cài đặt AI & MCP Servers", "AI Settings & MCP Servers"),
                        systemImage: "slider.horizontal.3"
                    )
                }
            }

            Section(preferences.tr("Định tuyến & Kiểm chứng", "Routing & Verification")) {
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

            if !aiService.messages.isEmpty {
                Divider()
                Button(role: .destructive) {
                    aiService.clearConversation()
                    onDeviceAgent.activePlan = nil
                    onDeviceAgent.clearLastRunSummary()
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
                    size: 16,
                    tint: Color(hex: palette.foreground)
                )

                Text(activeModelShortLabel)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(hex: palette.foreground))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color(hex: palette.gutterForeground))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.8)
            )
        }
        .accessibilityLabel(preferences.tr("Chọn nhà cung cấp và model AI", "Select AI Provider and Model"))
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

    // MARK: - 2. Subtle Conditional Status Strip (Hidden When Clean/Idle)

    private func conditionalStatusStrip(palette: IDEColorPalette) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if isActiveProfileBusinessIsolated() {
                    businessIsolationBadge(palette: palette)
                }

                if cachedContextUsage.ratio >= 0.50 || showContextInspector {
                    let meterColor = contextMeterColor(usage: cachedContextUsage, palette: palette)
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showContextInspector.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: cachedContextUsage.ratio >= 0.80 ? "exclamationmark.triangle.fill" : "gauge")
                                .font(.system(size: 10, weight: .bold))
                            Text(formattedContextMeter(cachedContextUsage))
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        }
                        .foregroundColor(meterColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(meterColor.opacity(0.15))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        performCompactConversation()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("/compact")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        }
                        .foregroundColor(.orange)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.16))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                if !onDeviceAgent.lastRunModifiedFiles.isEmpty {
                    agentRunSummaryPill(palette: palette)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(hex: palette.editorBackground))
    }

    @ViewBuilder
    private func businessIsolationBadge(palette: IDEColorPalette) -> some View {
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
                    activeSheet = .config
                } label: {
                    Label(
                        preferences.tr("Quản lý Tài khoản & Workspace...", "Manage Accounts & Workspaces..."),
                        systemImage: "person.crop.circle.badge.checkmark"
                    )
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(badgeColor)
                        .frame(width: 6, height: 6)
                    Image(systemName: workspaceBadgeSymbol(info.classification))
                        .font(.system(size: 10, weight: .semibold))
                    Text(info.label)
                        .font(.system(size: 11, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundColor(badgeColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(badgeColor.opacity(0.15))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(badgeColor.opacity(0.38), lineWidth: 0.8)
                )
            }
        }
    }

    private func agentRunSummaryPill(palette: IDEColorPalette) -> some View {
        let count = onDeviceAgent.lastRunModifiedFiles.count
        let canRollback = !onDeviceAgent.lastRunCheckpointIDs.isEmpty

        return HStack(spacing: 7) {
            Image(systemName: "doc.badge.gearshape")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.green)

            Text(
                preferences.tr(
                    "Đã sửa \(count) file",
                    "Edited \(count) file\(count == 1 ? "" : "s")"
                )
            )
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(Color(hex: palette.foreground))
            .fixedSize(horizontal: true, vertical: false)

            if canRollback {
                Button {
                    rollbackLastAgentRun()
                } label: {
                    if isRollingBackLastRun {
                        ProgressView()
                            .scaleEffect(0.58)
                            .frame(width: 16, height: 16)
                    } else {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 9.5, weight: .bold))
                            Text(preferences.tr("Hoàn tác", "Undo"))
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .foregroundColor(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.orange.opacity(0.18))
                        .clipShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
                .disabled(isBusy || isRollingBackLastRun || projectAgent.isApplying || workspace.isApplyingAgentCheckpoint)
            }

            Button {
                onDeviceAgent.clearLastRunSummary()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preferences.tr("Ẩn tóm tắt thay đổi", "Dismiss Edit Summary"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(Color.green.opacity(palette.isDark ? 0.14 : 0.10))
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(Color.green.opacity(0.32), lineWidth: 0.8)
        )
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
            return "Business • \(trimmed)"
        case .edu:
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Workspace") == .orderedSame {
                return "Edu Workspace"
            }
            return "Edu • \(trimmed)"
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

    // MARK: - 3. Pure Empty Canvas (Pure AI Intermediary / Zero Pre-Canned Bubble)

    private struct EmptySuggestionItem: Identifiable {
        let id: String
        let icon: String
        let title: String
        let subtitle: String
        let action: () -> Void
    }

    private func emptyCanvasView(palette: IDEColorPalette) -> some View {
        let activeTab = workspace.activeTab
        let activeRelPath = activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let safeActiveFileTitle: String? = {
            guard let tab = activeTab, let rel = activeRelPath, !AgentContextSecretGuard.isSensitivePath(rel) else {
                return nil
            }
            return tab.title
        }()

        let suggestions: [EmptySuggestionItem] = [
            EmptySuggestionItem(
                id: "explain",
                icon: "doc.text",
                title: safeActiveFileTitle.map { preferences.tr("Giải thích \($0)", "Explain \($0)") }
                    ?? preferences.tr("Kiến trúc dự án", "Project overview"),
                subtitle: safeActiveFileTitle != nil
                    ? preferences.tr("Tóm tắt luồng xử lý & điểm lưu ý", "Walk through logic & edge cases")
                    : preferences.tr("Đọc nhanh cấu trúc & file chính", "Inspect modules & entry points"),
                action: {
                    if let rel = activeRelPath, !AgentContextSecretGuard.isSensitivePath(rel) {
                        executePrompt(
                            preferences.tr(
                                "/explain @\(rel) Giải thích rõ luồng hoạt động và các điểm cần chú ý trong file này.",
                                "/explain @\(rel) Explain how this file works and highlight any potential pitfalls."
                            ),
                            mode: .ask,
                            images: []
                        )
                    } else {
                        executePrompt(
                            preferences.tr(
                                "/explain Tóm tắt kiến trúc và các thành phần chính của dự án hiện tại.",
                                "/explain Summarize the architecture and key modules of this workspace."
                            ),
                            mode: .ask,
                            images: []
                        )
                    }
                }
            ),
            EmptySuggestionItem(
                id: "fix-bugs",
                icon: "wrench.and.screwdriver",
                title: preferences.tr("Tìm & sửa lỗi", "Find & fix bugs"),
                subtitle: preferences.tr("Quét @problems & tự vá sạch", "Inspect @problems & patch cleanly"),
                action: {
                    executePrompt(
                        preferences.tr(
                            "/fix @problems Kiểm tra các lỗi biên dịch, cảnh báo và edge case rồi đề xuất bản sửa sạch.",
                            "/fix @problems Inspect diagnostics, bugs, and edge cases and propose clean fixes."
                        ),
                        mode: aiService.activeChatMode,
                        images: []
                    )
                }
            ),
            EmptySuggestionItem(
                id: "review-git",
                icon: "arrow.triangle.branch",
                title: preferences.tr("Review Git diff", "Review Git diff"),
                subtitle: preferences.tr("Kiểm tra thay đổi trước commit", "Audit local changes before commit"),
                action: {
                    executePrompt(
                        preferences.tr(
                            "@git Review toàn bộ các thay đổi Git hiện tại: tìm bug, race condition và đề xuất cải thiện.",
                            "@git Review the current Git diff for bugs, regressions, and edge cases."
                        ),
                        mode: .ask,
                        images: []
                    )
                }
            ),
            EmptySuggestionItem(
                id: "visual-or-refactor",
                icon: onCaptureLivePreview != nil ? "macwindow" : "slider.horizontal.3",
                title: onCaptureLivePreview != nil
                    ? preferences.tr("Chụp Preview sửa UI", "Capture Preview UI")
                    : preferences.tr("Tái cấu trúc sạch", "Clean refactor"),
                subtitle: onCaptureLivePreview != nil
                    ? preferences.tr("Gửi ảnh Live Web để chỉnh giao diện", "Snap Live Web Preview to polish UI")
                    : preferences.tr("Gọn code, bỏ trùng lặp với /refactor", "Simplify & modularize via /refactor"),
                action: {
                    if onCaptureLivePreview != nil {
                        triggerEmptyStatePreviewFix()
                    } else {
                        executePrompt(
                            preferences.tr(
                                "/refactor Rà soát và tái cấu trúc file đang mở cho gọn, dễ bảo trì hơn.",
                                "/refactor Clean up and modularize the active file while keeping behavior identical."
                            ),
                            mode: aiService.activeChatMode,
                            images: []
                        )
                    }
                }
            )
        ]

        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]

        return ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 28)

                // Provider Hero Mark + Title (Pure Intermediary Branding)
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                            .frame(width: 72, height: 72)
                            .overlay(
                                Circle()
                                    .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 1)
                            )

                        AIProviderLogo(
                            brand: activeBrand,
                            size: 42,
                            tint: Color(hex: palette.foreground)
                        )
                    }

                    VStack(spacing: 5) {
                        Text(activeProviderTitle)
                            .font(.system(size: 21, weight: .bold))
                            .foregroundColor(Color(hex: palette.foreground))
                            .lineLimit(1)

                        if activeModelShortLabel.caseInsensitiveCompare(activeProviderTitle) != .orderedSame {
                            Text(activeModelShortLabel)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3.5)
                                .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                                .clipShape(Capsule())
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                // 2x2 Clean Tappable Suggestion Cards
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(suggestions) { item in
                        Button {
                            item.action()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(Color(hex: palette.accent))
                                    Spacer(minLength: 0)
                                    if item.id == "visual-or-refactor" && isCapturingEmptyStatePreview {
                                        ProgressView()
                                            .scaleEffect(0.65)
                                    }
                                }

                                Text(item.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .lineLimit(1)
                                    .multilineTextAlignment(.leading)

                                Text(item.subtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
                            .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 0.9)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy || isCapturingEmptyStatePreview)
                    }
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: 560)

                Spacer(minLength: 24)
            }
            .frame(maxWidth: .infinity)
        }
        .compatibleInteractiveKeyboardDismiss()
    }

    private func triggerEmptyStatePreviewFix() {
        guard let capture = onCaptureLivePreview, !isCapturingEmptyStatePreview else { return }
        isCapturingEmptyStatePreview = true
        statusNotice = nil
        Task {
            let capturedData = await capture()
            isCapturingEmptyStatePreview = false
            guard let capturedData, let uiImg = UIImage(data: capturedData) else {
                statusNotice = preferences.tr(
                    "Chưa chụp được Live Web Preview — hãy mở xem trước web trước rồi thử lại.",
                    "Could not capture Live Web Preview — open web preview first and try again."
                )
                return
            }
            let compressed = await Task.detached(priority: .userInitiated) {
                NativeDocumentPickerPresenter.downscaleAndCompress(uiImg)
            }.value
            guard let compressed else { return }
            let attachment = AIAttachmentImage(
                jpegData: compressed.data,
                width: compressed.width,
                height: compressed.height
            )
            executePrompt(
                preferences.tr(
                    "/ui Phân tích ảnh chụp Live Web Preview này, chỉ ra điểm chưa đẹp về bố cục/tương phản và đề xuất sửa code sạch.",
                    "/ui Analyze this Live Web Preview screenshot, identify layout/contrast issues, and propose clean UI fixes."
                ),
                mode: aiService.activeChatMode,
                images: [attachment]
            )
        }
    }

    // MARK: - 4. High-FPS Streaming Chat Timeline (Zero Parent Stream Observation)

    private func chatTimelineView(palette: IDEColorPalette) -> some View {
        let canonicalWorkspacePath = WorkspaceManager.canonicalPath(workspace.rootURL)
        let isApplyingEdits = projectAgent.isApplying || workspace.isApplyingAgentCheckpoint

        return GeometryReader { viewportGeo in
            let viewportHeight = viewportGeo.size.height

            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(aiService.messages) { msg in
                                if msg.role == .assistant && msg.isStreaming {
                                    ActiveStreamingAssistantView(
                                        message: msg,
                                        streamState: aiService.streamState,
                                        palette: palette,
                                        isVietnamese: isVN
                                    )
                                    .id(msg.id)
                                } else {
                                    AIChatMessageRow(
                                        message: msg,
                                        palette: palette,
                                        isVietnamese: isVN,
                                        isBusy: isBusy,
                                        isApplyingEdits: isApplyingEdits,
                                        isReviewingAlternateModel: isReviewingAlternateModel,
                                        canRunSSHTest: msg.workspacePath == canonicalWorkspacePath,
                                        onPreviewImage: { img in
                                            activeSheet = .imagePreview(img)
                                        },
                                        onInsertCodeInEditor: onInsertCodeInEditor,
                                        onEditAndResend: {
                                            handleEditAndResend(message: msg)
                                        },
                                        onRegenerate: {
                                            handleRegenerate(assistantMessage: msg)
                                        },
                                        onTimeTravel: {
                                            promptTimeTravel(to: msg)
                                        },
                                        onFork: {
                                            forkThread(from: msg)
                                        },
                                        onReviewHunks: { edits in
                                            activeSheet = .hunkDiff(messageID: msg.id, edits: edits)
                                        },
                                        onAcceptEdits: { edits in
                                            applyEditsSafely(edits, messageID: msg.id)
                                        },
                                        onRejectAllEdits: {
                                            aiService.rejectAllEdits(in: msg.id)
                                        },
                                        onRejectSingleEdit: { editID in
                                            aiService.markEditState(messageID: msg.id, editID: editID, newState: .rejected)
                                        },
                                        onUndoEdit: { edit in
                                            undoAppliedEdit(messageID: msg.id, edit: edit)
                                        },
                                        onCrossModelReview: { edits in
                                            triggerCrossModelReview(for: edits)
                                        },
                                        onExecutePlan: { plan in
                                            executeApprovedPlan(plan, sourceMessageID: msg.id)
                                        },
                                        onReviewSSHTest: { cmd in
                                            activeSheet = .projectTools(initialCommand: cmd)
                                        },
                                        onResumeCodexStream: {
                                            let generationRoot = workspace.rootURL
                                            Task {
                                                await aiService.resumeCodexStream(messageID: msg.id) { relPath in
                                                    safeExistingFileReader(relPath, expectedRoot: generationRoot)
                                                }
                                            }
                                        }
                                    )
                                    .id(msg.id)
                                }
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
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 12)
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity)
                    }
                    .coordinateSpace(name: "agent-chat-scroll")
                    .compatibleInteractiveKeyboardDismiss()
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
                    .onChange(of: onDeviceAgent.steps.count) { _ in
                        if autoFollowBottom {
                            proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                        }
                    }

                    // Isolated leaf observer for throttled stream auto-scroll (max 1 scroll / 120ms)
                    StreamAutoScrollTriggerView(
                        streamState: aiService.streamState,
                        autoFollowBottom: autoFollowBottom,
                        scrollProxy: proxy
                    )

                    // Floating jump-to-bottom circular button (ChatGPT / Claude Mobile style)
                    if !autoFollowBottom && lastBottomAnchorMaxY > max(40, lastViewportHeight) + 28 {
                        Button {
                            autoFollowBottom = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(Color(hex: palette.foreground))
                                .frame(width: 34, height: 34)
                                .background(Color(hex: palette.sidebarBackground))
                                .clipShape(Circle())
                                .overlay(
                                    Circle()
                                        .stroke(AIChatBrandingHelper.subtleHairlineColor(palette), lineWidth: 1)
                                )
                                .shadow(color: Color.black.opacity(0.24), radius: 6, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 10)
                        .accessibilityLabel(preferences.tr("Cuộn xuống cuối", "Scroll to Bottom"))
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
                return preferences.tr("Đang chuẩn bị phản hồi...", "Preparing response...")
            }
            return nil
        }()

        if let statusText {
            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.70)
                Text(statusText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .lineLimit(2)
                Spacer(minLength: 0)
                if onDeviceAgent.isRunning && onDeviceAgent.currentTurn > 0 {
                    Text("\(onDeviceAgent.currentTurn)/\(onDeviceAgent.maxSteps)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(Color(hex: palette.accent))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: - 5. Collapsible Live Execution Plan Checklist Banner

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
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.orange)
                        Text(plan.title)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(Color(hex: palette.foreground))
                            .lineLimit(1)
                        Text("\(plan.completedCount)/\(plan.steps.count)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18))
                            .foregroundColor(.orange)
                            .clipShape(Capsule())
                        Spacer()
                        Image(systemName: isLivePlanExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                }
                .buttonStyle(.plain)

                if onDeviceAgent.activePlan != nil && !onDeviceAgent.isRunning {
                    Button {
                        onDeviceAgent.activePlan = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(AIChatBrandingHelper.subtleHairlineColor(palette))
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
                        HStack(alignment: .top, spacing: 7) {
                            planStepIcon(step.status)
                                .frame(width: 14, height: 14)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(step.title)
                                    .strikethrough(step.status == .done)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(
                                        step.status == .done
                                            ? Color(hex: palette.gutterForeground)
                                            : Color(hex: palette.foreground)
                                    )
                                if !step.detail.isEmpty {
                                    Text(step.detail)
                                        .font(.system(size: 10.5))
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
                            .font(.system(size: 11.5, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(Color.orange)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(palette.isDark ? 0.10 : 0.07))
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
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
        case .inProgress:
            ProgressView()
                .scaleEffect(0.55)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11.5))
                .foregroundColor(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11.5))
                .foregroundColor(.red)
        }
    }

    // MARK: - 6. Sticky Approval Card, Floating Pending Diff Summary, Prompt Queue & Status Banners

    private func stickyApprovalCard(_ approval: OnDeviceAgentPendingApproval, palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.orange)
                Text(preferences.tr("Yêu cầu cấp quyền thao tác", "Action Approval Required"))
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.orange)
                Spacer()
                Text(approval.invocation.tool.rawValue)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.orange.opacity(0.20))
                    .foregroundColor(.orange)
                    .clipShape(Capsule())
            }

            Text(approval.reason)
                .font(.system(size: 11.5))
                .foregroundColor(Color(hex: palette.foreground))
                .lineLimit(2)

            ScrollView {
                Text(approval.previewText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 86)
            .padding(8)
            .background(Color(hex: palette.sidebarBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Button {
                        onDeviceAgent.resolvePendingApproval(.approveOnce)
                    } label: {
                        Text(preferences.tr("Duyệt 1 lần", "Approve Once"))
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.green)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    if approval.invocation.tool != .deleteFile && approval.invocation.tool != .gitCommit {
                        Button {
                            onDeviceAgent.resolvePendingApproval(.allowToolForSession)
                        } label: {
                            Text(preferences.tr("Cho cả phiên", "Allow Session"))
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color.blue.opacity(0.18))
                                .foregroundColor(.blue)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        onDeviceAgent.resolvePendingApproval(.deny)
                    } label: {
                        Text(preferences.tr("Từ chối", "Deny"))
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.red.opacity(0.18))
                            .foregroundColor(.red)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        suppressNextQueueDrain = true
                        onDeviceAgent.resolvePendingApproval(.stopRun)
                    } label: {
                        Text(preferences.tr("Dừng", "Stop"))
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
                            .foregroundColor(Color(hex: palette.foreground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(Color.orange.opacity(palette.isDark ? 0.14 : 0.09))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.orange.opacity(0.55), lineWidth: 1.1)
        )
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private func pendingDiffSummaryBar(
        messageID: UUID,
        edits: [AgentProposedEdit],
        palette: IDEColorPalette
    ) -> some View {
        let totalAdded = edits.reduce(0) { $0 + $1.addedCount }
        let totalRemoved = edits.reduce(0) { $0 + $1.removedCount }

        return VStack(spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "doc.badge.gearshape")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Color(hex: palette.accent))
                Text(preferences.tr(
                    "\(edits.count) file thay đổi",
                    "\(edits.count) file\(edits.count == 1 ? "" : "s") changed"
                ))
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(Color(hex: palette.foreground))

                Text("•")
                    .foregroundColor(Color(hex: palette.gutterForeground))

                Text("+\(totalAdded)")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundColor(.green)
                Text("−\(totalRemoved)")
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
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
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.purple)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isReviewingAlternateModel || isBusy)
                .accessibilityLabel(preferences.tr("Review bằng model khác", "Cross-Model Review"))
            }

            HStack(spacing: 7) {
                Button {
                    activeSheet = .hunkDiff(messageID: messageID, edits: edits)
                } label: {
                    Label(preferences.tr("Duyệt Hunk", "Review Hunks"), systemImage: "text.magnifyingglass")
                        .font(.system(size: 11.5, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color(hex: palette.accent).opacity(0.18))
                        .foregroundColor(Color(hex: palette.accent))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    applyEditsSafely(edits, messageID: messageID)
                } label: {
                    Label(preferences.tr("Duyệt tất cả", "Accept All"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.green)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(projectAgent.isApplying)

                Button {
                    aiService.rejectAllEdits(in: messageID)
                } label: {
                    Text(preferences.tr("Từ chối", "Reject"))
                        .font(.system(size: 11.5, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.red.opacity(0.16))
                        .foregroundColor(.red)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(hex: palette.accent).opacity(0.32), lineWidth: 1)
        )
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private func promptQueueBar(palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.orange)
                Text(preferences.tr(
                    "Hàng đợi (\(aiService.queuedPrompts.count))",
                    "Queued (\(aiService.queuedPrompts.count))"
                ))
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.orange)
                Spacer()
                Button {
                    aiService.clearPromptQueue()
                } label: {
                    Text(preferences.tr("Xóa hết", "Clear"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(aiService.queuedPrompts) { queued in
                        HStack(spacing: 5) {
                            Image(systemName: queued.mode.symbol)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(AIChatBrandingHelper.modeAccentColor(queued.mode, palette: palette))
                            Text(queued.text)
                                .font(.system(size: 11.5))
                                .foregroundColor(Color(hex: palette.foreground))
                                .lineLimit(1)
                                .frame(maxWidth: 180, alignment: .leading)
                            Button {
                                aiService.removeQueuedPrompt(id: queued.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color(hex: palette.sidebarBackground))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.orange.opacity(0.30), lineWidth: 0.8)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func statusBannersSection(palette: IDEColorPalette) -> some View {
        if let statusNotice {
            HStack(spacing: 7) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundColor(Color(hex: palette.accent))
                Text(statusNotice)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    self.statusNotice = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(hex: palette.accent).opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }

        if let agentErr = projectAgent.errorMessage {
            HStack(spacing: 7) {
                Text(agentErr)
                    .font(.system(size: 11.5))
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    projectAgent.errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.orange)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }

        if let authErr = localAuth.errorMessage, !authErr.isEmpty {
            HStack(spacing: 7) {
                Text(authErr)
                    .font(.system(size: 11.5))
                    .foregroundColor(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    localAuth.errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.orange)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }

        if let historyError = aiService.historySaveError {
            Text(preferences.tr("Chưa lưu được lịch sử chat: ", "Chat history was not saved: ") + historyError)
                .font(.system(size: 11))
                .foregroundColor(.orange)
                .padding(.horizontal, 14)
                .padding(.top, 4)
        }
    }

    // MARK: - 7. Context Inspector Panel (Cached Budget, Zero Per-Frame Recalculation)

    private func computeEstimatedContextChars() -> Int {
        let activeChars: Int = {
            guard let tab = workspace.activeTab else { return 0 }
            let rel = workspace.relativePath(for: tab.fileURL)
            return AgentContextSecretGuard.isSensitivePath(rel) ? 0 : tab.content.count
        }()
        let memCap = aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
        let memChars = projectAgent.memory.context(maxCharacters: memCap).count
        let treeChars = cachedWorkspaceTree.count
        let consoleChars = min(1800, runner.consoleOutput.count)
        return activeChars + memChars + treeChars + consoleChars
    }

    private func refreshContextBudget() {
        cachedContextUsage = aiService.currentContextUsage(systemPromptChars: computeEstimatedContextChars())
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

    private func contextInspectorPanel(palette: IDEColorPalette) -> some View {
        let activeRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let isActiveSensitive = activeRel.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false
        let diagCount = intelligence?.diagnostics.count ?? 0
        let gitCount = gitService?.changedFiles.count ?? 0
        let memLen = projectAgent.memory.context(
            maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
        ).count

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(preferences.tr("Ngữ cảnh & Cửa sổ Token", "Context & Token Window"), systemImage: "eye.fill")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(Color(hex: palette.accent))
                Spacer()
                Text(formattedContextMeter(cachedContextUsage))
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(contextMeterColor(usage: cachedContextUsage, palette: palette))
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showContextInspector = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Text(preferences.tr("File đang mở:", "Active:") + " \(activeRel ?? "—")")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(isActiveSensitive ? .orange : Color(hex: palette.foreground))
                    .lineLimit(1)
                if isActiveSensitive {
                    Text(preferences.tr("Đã ẩn (.env/key)", "Protected"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.orange)
                }
            }

            Text("Files: \(cachedRelativeFilePaths.count) • Memory: \(memLen) chars • @problems: \(diagCount) • @git: \(gitCount) • SecretGuard: ON")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(Color(hex: palette.gutterForeground))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AIChatBrandingHelper.elevatedSurfaceColor(palette))
    }

    // MARK: - 8. Custom Slash Skill Manager Sheet

    private var skillCreatorSheet: some View {
        CompatibleNavigationContainer {
            Form {
                Section(preferences.tr("Tạo '/' Skill mới", "Create New '/' Skill")) {
                    TextField("/command (vd: /api, /clean)", text: $newSkillCmd)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(preferences.tr("Tên ngắn gọn", "Short Title"), text: $newSkillTitle)
                    TextField(
                        preferences.tr("Chỉ dẫn chi tiết cho AI khi gọi skill này...", "Instruction injected when calling this skill..."),
                        text: $newSkillInstruction
                    )
                    Button {
                        aiService.addCustomSkill(
                            slashCommand: newSkillCmd,
                            title: newSkillTitle,
                            instruction: newSkillInstruction
                        )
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
            .navigationTitle(preferences.tr("Slash Skills (/)", "Slash Skills (/)"))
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

    // MARK: - 9. Actions, Dispatch, Session Controls & Safety Guards

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func startFreshChat() {
        stopActiveGeneration()
        aiService.createNewSession()
        onDeviceAgent.activePlan = nil
        onDeviceAgent.clearLastRunSummary()
        statusNotice = nil
        autoFollowBottom = true
        refreshContextBudget()
    }

    private func refreshWorkspaceCache() {
        cachedWorkspaceTree = workspace.workspaceSummaryTree()
        cachedRelativeFilePaths = workspace.flattenFiles(in: workspace.fileTree)
            .map { workspace.relativePath(for: $0) }
            .filter { !AgentContextSecretGuard.isSensitivePath($0) }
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
            refreshContextBudget()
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

    private func handleEditAndResend(message: AIChatMessage) {
        guard !isBusy, message.role == .user else { return }
        stopActiveGeneration()
        onDeviceAgent.activePlan = nil
        if let originalText = aiService.prepareEditAndResend(messageID: message.id) {
            editDraftText = originalText
            refreshContextBudget()
        }
    }

    private func handleRegenerate(assistantMessage: AIChatMessage) {
        guard !isBusy, assistantMessage.role == .assistant else { return }
        guard let assistantIndex = aiService.messages.firstIndex(where: { $0.id == assistantMessage.id }) else {
            return
        }
        var userIdx = assistantIndex - 1
        while userIdx >= 0 && aiService.messages[userIdx].role != .user {
            userIdx -= 1
        }
        guard userIdx >= 0 else { return }

        let targetUserMsg = aiService.messages[userIdx]
        let savedImages = targetUserMsg.attachedImages
        let targetMode = targetUserMsg.modeRaw.flatMap(AgentChatMode.init(rawValue:)) ?? aiService.activeChatMode

        stopActiveGeneration()
        onDeviceAgent.activePlan = nil
        if let promptText = aiService.prepareEditAndResend(messageID: targetUserMsg.id) {
            suppressNextQueueDrain = false
            executePrompt(promptText, mode: targetMode, images: savedImages)
        }
    }

    private func rollbackLastAgentRun() {
        guard !isBusy, !isRollingBackLastRun, !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else {
            return
        }
        let checkpointIDs = onDeviceAgent.lastRunCheckpointIDs
        guard !checkpointIDs.isEmpty else {
            onDeviceAgent.clearLastRunSummary()
            return
        }

        isRollingBackLastRun = true
        Task {
            defer { isRollingBackLastRun = false }
            for cpID in checkpointIDs {
                projectAgent.errorMessage = nil
                await projectAgent.restore(cpID, workspace: workspace, ai: aiService)
                if let err = projectAgent.errorMessage, !err.isEmpty {
                    statusNotice = preferences.tr(
                        "Không thể hoàn tác hoàn toàn: \(err)",
                        "Rollback stopped due to error: \(err)"
                    )
                    return
                }
                if projectAgent.checkpoints.first(where: { $0.id == cpID })?.state == .applied {
                    statusNotice = preferences.tr(
                        "Không thể hoàn tác một checkpoint (chưa lưu được tab hoặc dự án đang bận).",
                        "Could not roll back a checkpoint (unsaved tab or project busy)."
                    )
                    return
                }
            }
            onDeviceAgent.clearLastRunSummary()
            statusNotice = preferences.tr(
                "Đã hoàn tác toàn bộ thay đổi của lần chạy Agent vừa rồi.",
                "Rolled back all changes from the last Agent run."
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

    // MARK: - 10. Checkpoint-Safe Apply, Partial Hunk Apply, Undo, Time-Travel, Fork & Cross-Model Review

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
            refreshContextBudget()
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
            refreshContextBudget()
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

        if isActiveProfileBusinessIsolated(), let active = aiService.activeProfile {
            activeAlert = .notice(
                title: preferences.tr("Bị chặn bởi Cách ly Business/Edu", "Blocked by Business/Edu Isolation"),
                message: preferences.tr(
                    "Bạn đang dùng Workspace Business/Edu (\(active.localWorkspaceName ?? active.name)). Để bảo mật dữ liệu tổ chức, chế độ cách ly chặn gửi diff sang model/nhà cung cấp bên ngoài.",
                    "You are currently on a Business/Edu-isolated workspace (\(active.localWorkspaceName ?? active.name)). To protect organization data, workspace isolation blocks sending diffs to external models."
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
