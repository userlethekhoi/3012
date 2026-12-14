import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

public enum MarkdownDisplayMode: String, CaseIterable, Identifiable {
    case editor = "Code"
    case split = "Split"
    case preview = "Preview"

    public var id: String { rawValue }
}

private enum V7StudioSheetRoute: Identifiable, Equatable {
    case aiProIntelligence
    case editorProTools(initialTab: Int)
    case dualSplitEditor
    case jupyterNotebook
    case hexAssetStudio
    case gitProStudio(initialTab: Int)
    case debugTestOps(initialTab: Int)
    case devOpsCloudStudio(initialTab: Int)
    case securityVaultSync(initialTab: Int)
    case productivityTour(initialTab: Int)
    case ecosystemMarketplace(initialTab: Int)

    var id: String {
        switch self {
        case .aiProIntelligence:
            return "aiProIntelligence"
        case .editorProTools(let tab):
            return "editorProTools:\(tab)"
        case .dualSplitEditor:
            return "dualSplitEditor"
        case .jupyterNotebook:
            return "jupyterNotebook"
        case .hexAssetStudio:
            return "hexAssetStudio"
        case .gitProStudio(let tab):
            return "gitProStudio:\(tab)"
        case .debugTestOps(let tab):
            return "debugTestOps:\(tab)"
        case .devOpsCloudStudio(let tab):
            return "devOpsCloudStudio:\(tab)"
        case .securityVaultSync(let tab):
            return "securityVaultSync:\(tab)"
        case .productivityTour(let tab):
            return "productivityTour:\(tab)"
        case .ecosystemMarketplace(let tab):
            return "ecosystemMarketplace:\(tab)"
        }
    }
}

private struct App3012RootVaultContainer<Content: View>: View {
    @ObservedObject private var vaultService = BiometricVaultService.shared
    @Environment(\.scenePhase) private var scenePhase
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let showLocalPrivacyBlur = !vaultService.isLocked && (
            vaultService.isPrivacyBlurActive || (vaultService.isPrivacyBlurEnabled && scenePhase != .active)
        )

        ZStack {
            content
                .disabled(vaultService.isLocked)
                .allowsHitTesting(!vaultService.isLocked)
                .accessibilityHidden(vaultService.isLocked)

            if showLocalPrivacyBlur {
                PrivacyBlurShieldOverlayView()
                    .zIndex(998)
                    .transition(.opacity)
            }

            if vaultService.isLocked {
                BiometricLockOverlayView(vaultService: vaultService)
                    .zIndex(999)
                    .transition(.opacity)
            }
        }
        .onChange(of: vaultService.isLocked) { locked in
            if locked {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder),
                    to: nil,
                    from: nil,
                    for: nil
                )
                for case let windowScene as UIWindowScene in UIApplication.shared.connectedScenes {
                    for window in windowScene.windows {
                        window.rootViewController?.dismiss(animated: false)
                    }
                }
            }
        }
    }
}

private final class App3012NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = App3012NotificationDelegate()

    @MainActor static var pendingOpenAIChatOnAppear: Bool = false

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let route = response.notification.request.content.userInfo["route"] as? String
        Task { @MainActor in
            if route == AgentBackgroundCoordinator.openAIChatNotification.rawValue {
                Self.pendingOpenAIChatOnAppear = true
                NotificationCenter.default.post(
                    name: AgentBackgroundCoordinator.openAIChatNotification,
                    object: nil
                )
            }
        }
        completionHandler()
    }
}

@main
struct App3012Main: App {
    @Environment(\.scenePhase) private var appScenePhase
    @StateObject private var preferences = EditorPreferences()
    @StateObject private var workspace = WorkspaceManager()
    @StateObject private var liveServer = LiveServerService()
    @StateObject private var runner = CodeRunnerService()
    @StateObject private var aiService = AIAgentService()
    @StateObject private var onDeviceAgent = OnDeviceAgentService()
    @StateObject private var projectAgent = ProjectAgentService()
    @StateObject private var gitService = GitService()
    @StateObject private var sshService = SSHWorkspaceService()
    @StateObject private var extStore = ExtensionStoreService()
    @StateObject private var intelligence = CodeIntelligenceService()
    @StateObject private var timelineService = FileTimelineAndArchiveService.shared
    @StateObject private var theosService = TheosBuildService()
    @StateObject private var xtoolService = XtoolBuildService()
    @StateObject private var daemonService = LocalDaemonService()
    @StateObject private var pcSyncService = PCSyncService()

    init() {
        UNUserNotificationCenter.current().delegate = App3012NotificationDelegate.shared
    }

    var body: some Scene {
        WindowGroup {
            App3012RootVaultContainer {
                MainIDEWorkspaceView(
                    preferences: preferences,
                    workspace: workspace,
                    liveServer: liveServer,
                    runner: runner,
                    aiService: aiService,
                    onDeviceAgent: onDeviceAgent,
                    projectAgent: projectAgent,
                    gitService: gitService,
                    sshService: sshService,
                    extStore: extStore,
                    intelligence: intelligence,
                    timelineService: timelineService,
                    theosService: theosService,
                    xtoolService: xtoolService,
                    daemonService: daemonService,
                    pcSyncService: pcSyncService
                )
            }
            .preferredColorScheme(preferences.activePalette.isDark ? .dark : .light)
            .environment(\.locale, Locale(identifier: preferences.appLanguage.localeIdentifier))
        }
        .onChange(of: appScenePhase) { newPhase in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    BiometricVaultService.shared.handleScenePhaseChange(newPhase)
                    PerformanceWatchdogService.shared.handleScenePhaseChange(newPhase)
                }
            } else {
                Task { @MainActor in
                    BiometricVaultService.shared.handleScenePhaseChange(newPhase)
                    PerformanceWatchdogService.shared.handleScenePhaseChange(newPhase)
                }
            }
        }
    }
}

public struct MainIDEWorkspaceView: View {
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var liveServer: LiveServerService
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var aiService: AIAgentService
    let onDeviceAgent: OnDeviceAgentService
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var gitService: GitService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var extStore: ExtensionStoreService
    @ObservedObject var intelligence: CodeIntelligenceService
    @ObservedObject var timelineService: FileTimelineAndArchiveService
    @ObservedObject var theosService: TheosBuildService
    @ObservedObject var xtoolService: XtoolBuildService
    @ObservedObject var daemonService: LocalDaemonService
    @ObservedObject var pcSyncService: PCSyncService
    @ObservedObject private var githubAuth = GitHubAccountService.shared
    @ObservedObject private var vaultService = BiometricVaultService.shared

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(EditorProSettingsKeys.enableStickyScroll) private var stickyScrollEnabled: Bool = true
    @AppStorage(EditorProSettingsKeys.enableThreeFingerTabSwipe) private var enableThreeFingerTabSwipe: Bool = true

    @State private var showLeftExplorer: Bool = false
    @State private var showRightAIPanel: Bool = false
    @State private var isAIChatFullScreenOnPad: Bool = false
    @State private var isWideWorkspaceLayout: Bool = false
    @State private var showBottomPanel: Bool = false
    @State private var bottomTab: BottomPanelTab = .terminal
    @State private var bottomDetent: BottomPanelDetent = .half
    @State private var showSettingsSheet: Bool = false
    @State private var showCommandPalette: Bool = false
    @State private var showSymbolOutlineSheet: Bool = false
    @State private var showLanguagePickerSheet: Bool = false
    @State private var showTimelineSheet: Bool = false
    @State private var showCodeSnapSheet: Bool = false
    @State private var showInlineAIEditSheet: Bool = false
    @State private var showServerKioskSheet: Bool = false
    @State private var showAIArenaSheet: Bool = false
    @State private var showSkillHubSheet: Bool = false
    @State private var showThemeStudioDirect: Bool = false
    @State private var showTheosBuilderSheet: Bool = false
    @State private var showXtoolBuilderSheet: Bool = false
    @State private var showSSHQuickSheet: Bool = false
    @State private var showDaemonManagerSheet: Bool = false
    @State private var showPCSyncSheet: Bool = false
    @State private var showSyncReviewSheet = false
    @State private var showFilesSyncSheet = false
    @State private var showLiveShareSheet: Bool = false
    @State private var showPowerToolsSheet: Bool = false
    @State private var showOpenFolderHubSheet: Bool = false
    @State private var showGitHubSheet: Bool = false
    @State private var githubSheetInitialTab: Int = 0
    @State private var showConnectionsHubSheet: Bool = false
    @State private var showProjectAgentToolsSheet: Bool = false
    @State private var showAIConfigSheet: Bool = false
    @State private var showMergeConflictSheet: Bool = false
    @State private var activeV7StudioSheet: V7StudioSheetRoute? = nil

    @State private var inlineGhostSuggestion: String? = nil
    @State private var ghostCompletionTask: Task<Void, Never>? = nil
    @State private var ghostCompletionRunID: UInt64 = 0

    @State private var stickyScopeText: String = ""
    @State private var stickyScopeLine: Int = 1
    @State private var stickyScopeUpdateTask: Task<Void, Never>? = nil
    @State private var stickyScopeRunID: UInt64 = 0

    @State private var isRootDropTargeted: Bool = false
    @State private var rootDropImportTask: Task<Void, Never>? = nil
    @State private var rootDropRunID: UInt64 = 0
    @State private var rootDropStatusToast: String? = nil
    @State private var rootDropToastDismissTask: Task<Void, Never>? = nil
    @State private var rootDropToastID: UInt64 = 0

    @State private var isFullScreenZenMode: Bool = false
    @State private var isEditorKeyboardActive: Bool = false
    @State private var pendingSaveSideEffectTask: Task<Void, Never>? = nil
    @State private var pendingSavedTabs: [URL: String] = [:]
    @State private var findAdvanceMinLocation: Int? = nil

    @State private var markdownMode: MarkdownDisplayMode = .editor
    @State private var toggleCommentToken: Int = 0
    @State private var completionRequest: CompletionReplacementRequest? = nil
    @State private var jumpRequest: JumpToLineRequest? = nil
    @State private var selectRangeRequest: SelectRangeRequest? = nil
    @State private var quickActionRequest: EditorQuickActionRequest? = nil
    @State private var showQuickNewFileAlert: Bool = false
    @State private var quickNewFileName: String = ""
    @State private var showInlineFindBar: Bool = false
    @State private var showReplaceRow: Bool = false
    @State private var findQuery: String = ""
    @State private var replaceQuery: String = ""
    @State private var findCaseSensitive: Bool = false
    @State private var findMatchRanges: [NSRange] = []
    @State private var currentFindMatchIndex: Int = 0
    @State private var showGoToLineAlert: Bool = false
    @State private var goToLineInput: String = ""

    // Resizable Split View States (Editor/Markdown Split, Bottom Panel Height, Right AI Agent Width)
    @State private var editorSplitRatio: CGFloat = 0.50
    @State private var dragStartEditorSplitRatio: CGFloat? = nil
    @State private var customBottomPanelHeight: CGFloat? = nil
    @State private var dragStartBottomHeight: CGFloat? = nil
    @State private var rightAIPanelRatio: CGFloat = 0.38
    @State private var dragStartRightAIWidth: CGFloat? = nil

    public var body: some View {
        let palette = preferences.activePalette
        return applyToolAndV7Sheets(
            to: applyWorkspaceSheets(
                to: applyLifecycleModifiers(to: mainWorkspaceContent(palette: palette)),
                palette: palette
            )
        )
    }

    private func mainWorkspaceContent(palette: IDEColorPalette) -> some View {
        ZStack {
            Color(hex: palette.editorBackground)
                .ignoresSafeArea()

            // Hidden Hardware Bluetooth / Magic Keyboard Shortcuts Responder
            if !vaultService.isLocked {
                hardwareKeyboardShortcutsHost
            }

            GeometryReader { geo in
                let isWideLayout = geo.size.width >= 680
                let isPadAIFullScreen = !isFullScreenZenMode && showRightAIPanel && isWideLayout && isAIChatFullScreenOnPad
                let isCompactAIFullScreen = showRightAIPanel && !isWideLayout

                ZStack(alignment: .topTrailing) {
                    VStack(spacing: 0) {
                        if !isFullScreenZenMode && !isPadAIFullScreen {
                            // 1. Ultra-Slim Top Header Bar (Responsive down to 320pt iPad Slide Over & 375pt iPhone 7/8)
                            topHeaderBar(palette: palette, containerWidth: geo.size.width)
                            continuityStatusBar

                            // 2. Dedicated VS Code File Tab Bar Row (Newest on Left -> Older pushed Right)
                            if !workspace.openTabs.isEmpty {
                                openFilesTabStrip(palette: palette)
                            }

                            // 3. Slim 27pt Breadcrumb, Diagnostics, Quick Toggles & Markdown/Timeline Strip
                            if let activeTab = workspace.activeTab {
                                editorSubToolbar(activeTab: activeTab, palette: palette)
                                if showInlineFindBar {
                                    inlineFindReplaceBar(activeTab: activeTab, palette: palette)
                                }
                            }
                        }

                        // 4. Central Workspace Area (Editor / Markdown Preview + Optional Side-by-Side or Full-Screen Agent)
                        HStack(spacing: 0) {
                            VStack(spacing: 0) {
                                ZStack(alignment: .bottom) {
                                    if let activeTab = workspace.activeTab {
                                        centralEditorAndPreviewArea(activeTab: activeTab, palette: palette, isWide: isWideLayout)
                                            .background(
                                                ThreeFingerTabSwipeHost(
                                                    isEnabled: enableThreeFingerTabSwipe
                                                        && !vaultService.isLocked
                                                        && workspace.openTabs.count > 1
                                                        && !showLeftExplorer
                                                        && !isCompactAIFullScreen
                                                        && !isPadAIFullScreen,
                                                    onSwipeLeft: { cycleOpenTab(step: 1) },
                                                    onSwipeRight: { cycleOpenTab(step: -1) }
                                                )
                                            )
                                    } else {
                                        emptyEditorPlaceholder(palette: palette)
                                    }

                                    if !showRightAIPanel && !showLeftExplorer && !vaultService.isLocked {
                                        let isAutocompleteShown = isEditorKeyboardActive
                                            && preferences.enableCodeCompletion
                                            && (!intelligence.completions.isEmpty || intelligence.activeSignatureHint != nil)
                                        FloatingBackgroundAgentPillHost(
                                            aiService: aiService,
                                            onDeviceAgent: onDeviceAgent,
                                            isDark: palette.isDark,
                                            isVietnamese: preferences.appLanguage == .vietnamese,
                                            bottomPadding: isAutocompleteShown ? 54 : 14,
                                            onOpen: {
                                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                                    isFullScreenZenMode = false
                                                    showRightAIPanel = true
                                                }
                                            }
                                        )
                                    }
                                }

                                if !isFullScreenZenMode && !isPadAIFullScreen && showBottomPanel {
                                    bottomSplitSection(totalHeight: geo.size.height, palette: palette)
                                }
                            }
                            .frame(width: isPadAIFullScreen ? 0 : nil)
                            .opacity(isPadAIFullScreen ? 0 : 1)
                            .allowsHitTesting(!isPadAIFullScreen)
                            .clipped()

                            // Side-by-side (or toggleable full-screen) Coding Agent Panel when screen is wide (Landscape iPhone / iPad)
                            if !isFullScreenZenMode && showRightAIPanel && isWideLayout {
                                rightAISplitSection(totalWidth: geo.size.width, palette: palette)
                            }
                        }
                    }
                    .background(Color(hex: palette.editorBackground))
                    .allowsHitTesting(!isCompactAIFullScreen)
                    .accessibilityHidden(isCompactAIFullScreen)

                    // Subtle Floating Button to Exit Full-Screen Zen Mode
                    if isFullScreenZenMode {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isFullScreenZenMode = false
                            }
                        } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color(hex: palette.accent))
                                .padding(8)
                                .background(Color(hex: palette.headerBackground).opacity(0.88))
                                .clipShape(Circle())
                                .overlay(
                                    Circle().stroke(Color(hex: palette.accent).opacity(0.35), lineWidth: 1)
                                )
                        }
                        .padding(.top, 8)
                        .padding(.trailing, 10)
                        .zIndex(9)
                    }
                }
                .onAppear {
                    if isWideWorkspaceLayout != isWideLayout {
                        isWideWorkspaceLayout = isWideLayout
                    }
                }
                .onChange(of: isWideLayout) { wide in
                    if isWideWorkspaceLayout != wide {
                        isWideWorkspaceLayout = wide
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 22, coordinateSpace: .local)
                        .onEnded { value in
                            guard !isCompactAIFullScreen, !isPadAIFullScreen else { return }
                            guard abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                            if value.startLocation.x < 24 && value.translation.width > 55 {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    showLeftExplorer = true
                                }
                            } else if value.startLocation.x > geo.size.width - 24 && value.translation.width < -55 {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    showRightAIPanel = true
                                }
                            }
                        }
                )
            }
            .ignoresSafeArea(
                .container,
                edges: (!isFullScreenZenMode && (showBottomPanel || (showRightAIPanel && isAIChatFullScreenOnPad))) ? [] : .bottom
            )

            // Portrait Overlay Drawers Layer (Respects Safe Area & Keyboard)
            GeometryReader { overlayGeo in
                let isWideLayout = overlayGeo.size.width >= 680

                ZStack(alignment: .leading) {
                    // Dimming Backdrop for Left Explorer Drawer Only (AI Chat on iPhone is 100% full-screen edge-to-edge)
                    if showLeftExplorer {
                        Color.black.opacity(0.42)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showLeftExplorer = false
                                }
                            }
                    }

                    // Full 5-Tab VS Code Activity Sidebar Drawer (Explorer, Search, Git, SSH/SFTP, OpenVSX)
                    if showLeftExplorer {
                        LeftExplorerDrawer(
                            workspace: workspace,
                            preferences: preferences,
                            liveServer: liveServer,
                            gitService: gitService,
                            sshService: sshService,
                            extStore: extStore,
                            timelineService: timelineService,
                            pcSync: pcSyncService,
                            onInsertSnippet: { snippetBody in
                                insertTextIntoActiveTab(snippetBody)
                            },
                            onOpenTheosBuilder: {
                                showLeftExplorer = false
                                showTheosBuilderSheet = true
                            },
                            onOpenXtoolBuilder: {
                                showLeftExplorer = false
                                showXtoolBuilderSheet = true
                            },
                            onRequestOpenSingleFile: {
                                presentWorkspaceDocumentPicker(.singleFile)
                            },
                            onRequestOpenFolder: {
                                showLeftExplorer = false
                                showOpenFolderHubSheet = true
                            },
                            onRequestImportZip: {
                                presentWorkspaceDocumentPicker(.zip)
                            },
                            onOpenPCSyncSheet: {
                                showLeftExplorer = false
                                showPCSyncSheet = true
                            },
                            onOpenLiveShareSheet: {
                                showLeftExplorer = false
                                liveServer.updateBackgroundKeepAlive(enabled: preferences.keepServerInBackground)
                                showLiveShareSheet = true
                            },
                            onOpenPowerToolsSheet: {
                                showLeftExplorer = false
                                showPowerToolsSheet = true
                            },
                            onOpenGitHubSheet: { tab in
                                showLeftExplorer = false
                                githubSheetInitialTab = tab
                                showGitHubSheet = true
                            },
                            onJumpToSearchHit: { url, line in
                                workspace.openFile(at: url)
                                showLeftExplorer = false
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                    guard !vaultService.isLocked else { return }
                                    triggerJumpToLine(line)
                                }
                            },
                            onOpenSettings: {
                                showLeftExplorer = false
                                showSettingsSheet = true
                            },
                            onCloseDrawer: {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showLeftExplorer = false
                                }
                            }
                        )
                        .frame(width: min(overlayGeo.size.width * 0.86, 350))
                        .transition(.move(edge: .leading))
                        .zIndex(10)
                    }

                    // Full-Screen Mobile AI Chat Workspace (100% edge-to-edge on iPhone / compact width)
                    if showRightAIPanel && !isWideLayout {
                        AIAgentSidePanel(
                            aiService: aiService,
                            onDeviceAgent: onDeviceAgent,
                            workspace: workspace,
                            runner: runner,
                            preferences: preferences,
                            projectAgent: projectAgent,
                            sshService: sshService,
                            intelligence: intelligence,
                            gitService: gitService,
                            theosService: theosService,
                            onClose: {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showRightAIPanel = false
                                }
                            },
                            isFullScreenMode: true,
                            onToggleFullScreen: nil,
                            onCaptureLivePreview: {
                                await LivePreviewSnapshotBridge.shared.captureJPEGData()
                            },
                            onInsertCodeInEditor: { code in
                                insertAICodeAtCursor(code)
                            }
                        )
                        .frame(width: overlayGeo.size.width, height: overlayGeo.size.height)
                        .background(Color(hex: palette.editorBackground).ignoresSafeArea())
                        .transition(.move(edge: .trailing))
                        .zIndex(11)
                    }
                }
            }

            rootDropFeedbackOverlays(palette: palette)
        }
    }

    private func applyLifecycleModifiers<Content: View>(to content: Content) -> some View {
        content
            .onDrop(of: [UTType.fileURL, UTType.item], isTargeted: $isRootDropTargeted) { providers in
                handleRootFileDrop(providers)
            }
            .onDisappear {
                dismissInlineGhostSuggestion()
                stickyScopeRunID &+= 1
                stickyScopeUpdateTask?.cancel()
                stickyScopeUpdateTask = nil
                rootDropRunID &+= 1
                rootDropImportTask?.cancel()
                rootDropImportTask = nil
                rootDropToastID &+= 1
                rootDropToastDismissTask?.cancel()
                rootDropToastDismissTask = nil
                pendingSaveSideEffectTask?.cancel()
                pendingSaveSideEffectTask = nil
            }
            .onAppear {
                PerformanceWatchdogService.shared.start()
                PerformanceWatchdogService.shared.setActiveScreenTag(showRightAIPanel ? "ai_chat" : "editor")
                aiService.codexAccount.attach(sshService)
                aiService.activateProject(WorkspaceManager.canonicalPath(workspace.rootURL))
                Task { await projectAgent.activate(workspace.rootURL) }
                workspace.onFileSavedOrChanged = { [weak liveServer] in
                    liveServer?.notifyFileChanged()
                }
                workspace.onAnyTabSavedWithURL = { fileURL, updatedText in
                    scheduleDebouncedSaveSideEffects(fileURL: fileURL, content: updatedText)
                }
                pcSyncService.attachWorkspace(workspace)
                workspace.validateIncomingPCReview = { [weak pcSyncService] item in
                    guard let pcSyncService else { throw EditorContinuityFailure.stale }
                    try await pcSyncService.verifyIncomingReview(item)
                }
                theosService.onOpenTerminalForLiveMake = {
                    bottomTab = .terminal
                    withAnimation { showBottomPanel = true }
                }
                theosService.onBeforeRemoteMake = {
                    flushPendingSaveSideEffects()
                }
                sshService.refreshActiveMountedStatus(for: workspace.rootURL)
                workspace.onWorkspaceMutation = { [weak pcSyncService, weak sshService, weak workspace] event in
                    pcSyncService?.handleWorkspaceMutation(event)
                    if case .upsertFile(let rel, let content) = event,
                       let root = workspace?.rootURL {
                        sshService?.syncSavedLocalMirrorIfNeeded(
                            localURL: root.appendingPathComponent(rel),
                            content: content
                        )
                    }
                }
                pcSyncService.autoConnectIfConfigured()
                Task { @MainActor () -> Void in
                    await gitService.refreshStatus(workspaceRoot: workspace.rootURL, sshService: sshService)
                }
                liveServer.start(
                    serving: workspace.rootURL,
                    keepAliveInBackground: false
                )
                LivePreviewTelemetryStore.shared.bindLiveServer(liveServer)
                OnDeviceAgentService.latestBuildDiagnosticsProvider = { [weak intelligence, weak runner, weak theosService, weak workspace] in
                    var sections: [String] = []

                    if let intelligence, !intelligence.diagnostics.isEmpty {
                        let activePath = workspace?.activeTab.map { tab in
                            workspace?.relativePath(for: tab.fileURL) ?? tab.title
                        } ?? "(active)"
                        let diagLines = intelligence.diagnostics.prefix(25).map { diag in
                            "\(activePath):\(diag.line):\(diag.column) [\(diag.severity.rawValue)] \(diag.message)"
                        }
                        sections.append("Editor Diagnostics (\(intelligence.diagnostics.count)):\n" + diagLines.joined(separator: "\n"))
                    }

                    if let theosService {
                        let rawLog = theosService.buildLog.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !rawLog.isEmpty {
                            let errorLines = rawLog
                                .components(separatedBy: "\n")
                                .filter { line in
                                    let low = line.lowercased()
                                    return low.contains(": error:")
                                        || low.contains("fatal error:")
                                        || low.contains("ld: ")
                                        || low.contains("make: ***")
                                        || low.contains("undefined symbol")
                                }
                            if !errorLines.isEmpty {
                                let status = theosService.buildStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
                                sections.append("Theos Build Errors (\(status)):\n" + errorLines.suffix(25).joined(separator: "\n"))
                            }
                        }
                    }

                    if let runner {
                        let summary = runner.lastErrorSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                        if runner.lastExecutionFailed || !summary.isEmpty {
                            let tail = String(runner.consoleOutput.suffix(1_200)).trimmingCharacters(in: .whitespacesAndNewlines)
                            let body = summary.isEmpty ? tail : summary
                            if !body.isEmpty {
                                sections.append("Runner Error Output:\n\(body)")
                            }
                        }
                    }

                    return String(sections.joined(separator: "\n\n").prefix(2_400))
                }
                intelligence.reindexWorkspaceFiles(workspace.flattenFiles(in: workspace.fileTree))
                onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
                refreshIntelligenceForActiveTab()
                scheduleStickyScopeUpdate(immediate: true)
                if App3012NotificationDelegate.pendingOpenAIChatOnAppear {
                    guard !vaultService.isLocked else { return }
                    App3012NotificationDelegate.pendingOpenAIChatOnAppear = false
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isFullScreenZenMode = false
                        showRightAIPanel = true
                    }
                }
            }
            .onChange(of: scenePhase) { newPhase in
                PerformanceWatchdogService.shared.handleScenePhaseChange(newPhase)
                switch newPhase {
                case .active:
                    pcSyncService.autoConnectIfConfigured()
                case .inactive, .background:
                    workspace.flushEditorSession()
                    aiService.flushHistoryToDisk()
                    flushPendingSaveSideEffects()
                    if preferences.enableAutoSave {
                        workspace.saveAllTabs()
                        flushPendingSaveSideEffects()
                    }
                    workspace.flushEditorSession()
                @unknown default:
                    break
                }
            }
            .onChange(of: workspace.saveErrorMessage) { message in
                guard !vaultService.isLocked, let message else { return }
                NativeDocumentPickerPresenter.shared.presentSaveFailure(message) {
                    if workspace.saveAllTabs() { workspace.saveErrorMessage = nil }
                }
            }
            .onChange(of: workspace.fileTree) { updatedTree in
                intelligence.reindexWorkspaceFiles(workspace.flattenFiles(in: updatedTree))
            }
            .onChange(of: workspace.rootURL) { newRoot in
                dismissInlineGhostSuggestion()
                if onDeviceAgent.isRunning || onDeviceAgent.pendingApproval != nil {
                    onDeviceAgent.stop()
                }
                onDeviceAgent.activePlan = nil
                onDeviceAgent.clearLiveTodoItems()
                rootDropRunID &+= 1
                rootDropImportTask?.cancel()
                rootDropImportTask = nil
                aiService.activateProject(WorkspaceManager.canonicalPath(newRoot))
                Task { await projectAgent.activate(newRoot) }
                liveServer.updateRootDirectory(newRoot)
                pcSyncService.handleWorkspaceRootChanged(to: newRoot)
                sshService.refreshActiveMountedStatus(for: newRoot)
                Task { @MainActor () -> Void in
                    await gitService.refreshStatus(workspaceRoot: newRoot, sshService: sshService)
                }
                intelligence.reindexWorkspaceFiles(workspace.flattenFiles(in: workspace.fileTree))
                onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
                if workspace.activeTab?.language != .markdown {
                    markdownMode = .editor
                }
                refreshIntelligenceForActiveTab()
                scheduleStickyScopeUpdate(immediate: true)
            }
            .onChange(of: workspace.activeTabID) { _ in
                dismissInlineGhostSuggestion()
                flushPendingSaveSideEffects()
                intelligence.clearCompletions()
                if workspace.activeTab?.language != .markdown {
                    markdownMode = .editor
                }
                if showInlineFindBar {
                    recomputeFindMatches(jumpToFirst: false)
                }
                refreshIntelligenceForActiveTab()
                scheduleStickyScopeUpdate(immediate: true)
            }
            .onChange(of: stickyScrollEnabled) { _ in
                scheduleStickyScopeUpdate(immediate: true)
            }
            .onChange(of: vaultService.isLocked) { locked in
                if locked {
                    if onDeviceAgent.isRunning || onDeviceAgent.pendingApproval != nil {
                        onDeviceAgent.stop()
                    }
                    aiService.stopGenerating()
                    stickyScopeRunID &+= 1
                    stickyScopeUpdateTask?.cancel()
                    stickyScopeUpdateTask = nil
                    stickyScopeText = ""
                    stickyScopeLine = 1
                    rootDropRunID &+= 1
                    rootDropImportTask?.cancel()
                    rootDropImportTask = nil
                    isRootDropTargeted = false
                    rootDropToastID &+= 1
                    rootDropToastDismissTask?.cancel()
                    rootDropToastDismissTask = nil
                    rootDropStatusToast = nil
                    dismissAllPresentedSheetsForVaultLock()
                } else {
                    scheduleStickyScopeUpdate(immediate: true)
                    if App3012NotificationDelegate.pendingOpenAIChatOnAppear {
                        App3012NotificationDelegate.pendingOpenAIChatOnAppear = false
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isFullScreenZenMode = false
                            showRightAIPanel = true
                        }
                    }
                }
            }
            .onChange(of: preferences.enableAutoSave) { enabled in
                if !enabled { workspace.cancelPendingAutoSaves() }
            }
            .onChange(of: sshService.activeTunnels) { tunnels in
                AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(
                    preferences.keepServerInBackground && sshService.isConnected && !tunnels.isEmpty
                )
            }
            .onChange(of: sshService.isConnected) { connected in
                if !connected {
                    AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                }
            }
            .onChange(of: preferences.keepServerInBackground) { enabled in
                AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(
                    enabled && sshService.isConnected && !sshService.activeTunnels.isEmpty
                )
            }
            .onChange(of: preferences.enableLiveDiagnostics) { enabled in
                if enabled {
                    refreshIntelligenceForActiveTab()
                } else {
                    intelligence.diagnostics = []
                }
            }
            .onChange(of: preferences.enableCodeCompletion) { enabled in
                if !enabled {
                    intelligence.clearCompletions()
                }
            }
            .onChange(of: preferences.enableInlineGhostText) { enabled in
                if !enabled {
                    dismissInlineGhostSuggestion()
                }
            }
            .onChange(of: showRightAIPanel) { isOpen in
                PerformanceWatchdogService.shared.setActiveScreenTag(isOpen ? "ai_chat" : "editor")
                if !isOpen {
                    isAIChatFullScreenOnPad = false
                    scheduleStickyScopeUpdate(immediate: true)
                }
            }
            .onChange(of: isAIPanelObscuringEditor) { obscuring in
                if obscuring {
                    dismissInlineGhostSuggestion()
                }
            }
            .onOpenURL { url in
                guard !vaultService.isLocked else { return }
                if url.scheme?.lowercased() == LocalOAuthEndpoints.customURLScheme {
                    // OAuth callback handled by ASWebAuthenticationSession / loopback; ignore cleanly.
                    return
                }
                if githubAuth.handleIncomingURL(url) {
                    githubSheetInitialTab = 0
                    showGitHubSheet = true
                    return
                }
                if url.scheme?.lowercased() == "3012sync" {
                    if pcSyncService.applyPairingString(url.absoluteString) {
                        showPCSyncSheet = true
                    }
                    return
                }
                workspace.handleIncomingURL(url)
                liveServer.updateRootDirectory(workspace.rootURL)
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("3012.fixWithAI")).receive(on: DispatchQueue.main)) { note in
                guard !vaultService.isLocked else { return }
                if let targetRoot = note.userInfo?["workspaceRoot"] as? String, !targetRoot.isEmpty {
                    let currentRoot = workspace.rootURL.path
                    if targetRoot != currentRoot
                        && WorkspaceManager.canonicalPath(URL(fileURLWithPath: targetRoot)) != WorkspaceManager.canonicalPath(workspace.rootURL) {
                        return
                    }
                }
                let prompt = ((note.userInfo?["prompt"] as? String) ?? (note.object as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                dispatchFixWithAIPrompt(prompt)
            }
            .onReceive(NotificationCenter.default.publisher(for: ProCodingAccessoryBar.vimSaveCommandNotification).receive(on: DispatchQueue.main)) { _ in
                guard !vaultService.isLocked else { return }
                saveActiveTabWithCheckpoint()
            }
            .onReceive(NotificationCenter.default.publisher(for: AgentBackgroundCoordinator.openAIChatNotification).receive(on: DispatchQueue.main)) { _ in
                guard !vaultService.isLocked else { return }
                App3012NotificationDelegate.pendingOpenAIChatOnAppear = false
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    isFullScreenZenMode = false
                    showRightAIPanel = true
                }
            }
    }

    private func applyWorkspaceSheets<Content: View>(to content: Content, palette: IDEColorPalette) -> some View {
        content
            .sheet(isPresented: $showSyncReviewSheet) {
                SyncReviewSheet(workspace: workspace)
            }
            .sheet(isPresented: $showFilesSyncSheet) { FileProviderSyncSheet(workspace: workspace) }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsAndThemesSheet(
                    preferences: preferences,
                    liveServer: liveServer,
                    runner: runner,
                    daemonService: daemonService,
                    onOpenDaemonManager: {
                        showDaemonManagerSheet = true
                    }
                )
            }
            .sheet(isPresented: $showDaemonManagerSheet) {
                LocalDaemonManagerSheet(
                    daemonService: daemonService,
                    workspace: workspace,
                    preferences: preferences
                )
            }
            .sheet(isPresented: $showThemeStudioDirect) {
                ThemeStudioEditorSheet(preferences: preferences)
            }
            .sheet(isPresented: $showTheosBuilderSheet) {
                TheosBuilderSheet(
                    theosService: theosService,
                    workspace: workspace,
                    sshService: sshService,
                    runner: runner,
                    preferences: preferences
                )
            }
            .sheet(isPresented: $showXtoolBuilderSheet) {
                XtoolBuilderSheet(
                    xtoolService: xtoolService,
                    workspace: workspace,
                    sshService: sshService,
                    runner: runner,
                    preferences: preferences
                )
            }
            .sheet(isPresented: $showCommandPalette) {
                CommandPaletteSheet(
                    workspace: workspace,
                    preferences: preferences,
                    commands: buildPaletteCommands()
                )
            }
            .sheet(isPresented: $showSymbolOutlineSheet) {
                if let activeTab = workspace.activeTab {
                    SymbolOutlineSheet(
                        fileName: activeTab.title,
                        symbols: intelligence.symbols,
                        palette: palette,
                        onSelectLine: { line in
                            triggerJumpToLine(line)
                        }
                    )
                } else {
                    missingActiveFileSheetFallback(palette: palette) {
                        showSymbolOutlineSheet = false
                    }
                }
            }
            .sheet(isPresented: $showLanguagePickerSheet) {
                if let activeTab = workspace.activeTab {
                    LanguageModePickerSheet(
                        fileName: activeTab.title,
                        autoDetectedLanguage: CodeLanguage.detect(
                            from: activeTab.fileURL,
                            contentSample: String(activeTab.content.prefix(1200))
                        ),
                        currentOverride: activeTab.languageOverride,
                        palette: palette,
                        onSelectOverride: { overrideLang in
                            workspace.setLanguageOverrideForActiveTab(overrideLang)
                            refreshIntelligenceForActiveTab()
                            scheduleStickyScopeUpdate(immediate: true)
                        }
                    )
                } else {
                    missingActiveFileSheetFallback(palette: palette) {
                        showLanguagePickerSheet = false
                    }
                }
            }
            .sheet(isPresented: $showTimelineSheet) {
                if let activeTab = workspace.activeTab {
                    FileTimelineSheet(
                        fileURL: activeTab.fileURL,
                        currentContent: activeTab.content,
                        timelineService: timelineService,
                        onRestoreContent: { restored in
                            guard workspace.activeTab?.id == activeTab.id else { return }
                            let docLen = (activeTab.content as NSString).length
                            let nextToken = (completionRequest?.token ?? 0) + 1
                            completionRequest = CompletionReplacementRequest(
                                token: nextToken,
                                range: NSRange(location: 0, length: docLen),
                                replacement: restored,
                                cursorOffset: min(activeTab.selectedRangeLocation, (restored as NSString).length)
                            )
                            timelineService.recordSnapshot(for: activeTab.fileURL, content: restored, label: "Restored Snapshot")
                            refreshIntelligenceForActiveTab()
                        }
                    )
                } else {
                    missingActiveFileSheetFallback(palette: palette) {
                        showTimelineSheet = false
                    }
                }
            }
            .sheet(isPresented: $showCodeSnapSheet) {
                if let activeTab = workspace.activeTab {
                    CodeSnapPreviewSheet(
                        fileName: activeTab.title,
                        fullCode: activeTab.content,
                        selectedRange: NSRange(location: activeTab.selectedRangeLocation, length: activeTab.selectedRangeLength),
                        language: activeTab.language,
                        preferences: preferences
                    )
                } else {
                    missingActiveFileSheetFallback(palette: palette) {
                        showCodeSnapSheet = false
                    }
                }
            }
            .sheet(isPresented: $showInlineAIEditSheet) {
                if let activeTab = workspace.activeTab {
                    InlineAIEditSheet(
                        fileName: activeTab.title,
                        languageName: activeTab.language.rawValue,
                        fullCode: activeTab.content,
                        selectedRange: NSRange(location: activeTab.selectedRangeLocation, length: activeTab.selectedRangeLength),
                        aiService: aiService,
                        preferences: preferences
                    ) { range, replacement in
                        let nextToken = (completionRequest?.token ?? 0) + 1
                        completionRequest = CompletionReplacementRequest(
                            token: nextToken,
                            range: range,
                            replacement: replacement,
                            cursorOffset: (replacement as NSString).length
                        )
                        refreshIntelligenceForActiveTab()
                    }
                } else {
                    missingActiveFileSheetFallback(palette: palette) {
                        showInlineAIEditSheet = false
                    }
                }
            }
            .sheet(isPresented: $showMergeConflictSheet) {
                if let activeTab = workspace.activeTab {
                    let relPath = workspace.relativePath(for: activeTab.fileURL)
                    let displayFileName = workspace.relativePathIfInsideRoot(activeTab.fileURL) ?? activeTab.title
                    let isSensitive = AgentContextSecretGuard.isSensitivePath(relPath)
                        || AgentContextSecretGuard.isSensitivePath(activeTab.fileURL.path)
                        || AgentContextSecretGuard.isSensitivePath(activeTab.title)
                    GitMergeConflictSheet(
                        fileName: displayFileName,
                        initialContent: activeTab.content,
                        onApplyResolved: { resolvedText in
                            applyMergeConflictResolution(resolvedText, for: activeTab)
                        },
                        onAskAIMerge: isSensitive ? nil : { block in
                            askAIToResolveMergeConflict(fileName: displayFileName, block: block)
                        }
                    )
                } else {
                    missingActiveFileSheetFallback(palette: palette) {
                        showMergeConflictSheet = false
                    }
                }
            }
    }

    private func applyToolAndV7Sheets<Content: View>(to content: Content) -> some View {
        content
            .sheet(isPresented: $showServerKioskSheet) {
                ServerKioskModeSheet(
                    liveServer: liveServer,
                    daemonService: daemonService,
                    workspace: workspace,
                    preferences: preferences,
                    onOpenSSH: { showSSHQuickSheet = true },
                    onOpenDaemonManager: { showDaemonManagerSheet = true }
                )
            }
            .sheet(isPresented: $showAIArenaSheet) {
                AIArenaSheet(
                    aiService: aiService,
                    workspace: workspace,
                    preferences: preferences
                )
            }
            .sheet(isPresented: $showSkillHubSheet) {
                SkillHubSheet(
                    aiService: aiService,
                    workspace: workspace,
                    preferences: preferences
                )
            }
            .sheet(isPresented: $showPCSyncSheet) {
                PCSyncCompanionSheet(
                    pcSync: pcSyncService,
                    workspace: workspace,
                    preferences: preferences
                )
            }
            .sheet(isPresented: $showLiveShareSheet) {
                LiveServerShareSheet(
                    liveServer: liveServer,
                    workspace: workspace,
                    preferences: preferences
                )
            }
            .sheet(isPresented: $showPowerToolsSheet) {
                DeveloperPowerToolsSheet(
                    workspace: workspace,
                    runner: runner,
                    sshService: sshService,
                    preferences: preferences
                )
            }
            .sheet(isPresented: $showOpenFolderHubSheet) {
                OpenFolderHubSheet(
                    workspace: workspace,
                    onRequestReopenHub: {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            guard !vaultService.isLocked else { return }
                            showOpenFolderHubSheet = true
                        }
                    },
                    onOpenGitHubRepos: {
                        githubSheetInitialTab = githubAuth.isSignedIn ? 1 : 0
                        showGitHubSheet = true
                    }
                )
                .onDisappear {
                    liveServer.updateRootDirectory(workspace.rootURL)
                }
            }
            .sheet(isPresented: $showGitHubSheet) {
                GitHubAccountAndReposSheet(
                    githubAuth: githubAuth,
                    gitService: gitService,
                    workspace: workspace,
                    liveServer: liveServer,
                    preferences: preferences,
                    initialTab: githubSheetInitialTab
                )
                .onDisappear {
                    liveServer.updateRootDirectory(workspace.rootURL)
                }
            }
            .sheet(isPresented: $showSSHQuickSheet) {
                SSHQuickTerminalSheet(
                    sshService: sshService,
                    workspace: workspace,
                    theosService: theosService,
                    runner: runner,
                    preferences: preferences
                ) {
                    bottomTab = .terminal
                    withAnimation { showBottomPanel = true }
                }
            }
            .sheet(isPresented: $showConnectionsHubSheet) {
                ConnectionsHubSheet(
                    workspace: workspace,
                    preferences: preferences,
                    sshService: sshService,
                    pcSyncService: pcSyncService,
                    liveServer: liveServer,
                    aiService: aiService,
                    codexAccount: aiService.codexAccount,
                    projectAgent: projectAgent,
                    vpsAgent: projectAgent.vpsAgent,
                    daemonService: daemonService,
                    theosService: theosService,
                    xtoolService: xtoolService,
                    onOpenSSH: { showSSHQuickSheet = true },
                    onOpenGitHub: { tab in
                        githubSheetInitialTab = tab
                        showGitHubSheet = true
                    },
                    onOpenPCSync: { showPCSyncSheet = true },
                    onOpenSyncReview: { showSyncReviewSheet = true },
                    onOpenFilesSync: { showFilesSyncSheet = true },
                    onOpenLiveShare: { showLiveShareSheet = true },
                    onOpenAIConfig: { showAIConfigSheet = true },
                    onOpenProjectAgentTools: { showProjectAgentToolsSheet = true },
                    onOpenDaemonManager: { showDaemonManagerSheet = true },
                    onOpenTheos: { showTheosBuilderSheet = true },
                    onOpenXtool: { showXtoolBuilderSheet = true }
                )
            }
            .sheet(isPresented: $showProjectAgentToolsSheet) {
                ProjectAgentToolsSheet(
                    projectAgent: projectAgent,
                    workspace: workspace,
                    ai: aiService,
                    ssh: sshService,
                    initialCommand: nil
                ) { result in
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        showRightAIPanel = true
                    }
                    fixRawErrorWithAgent("SSH Test Exit \(result.exitCode):\n" + result.evidence)
                }
            }
            .sheet(isPresented: $showAIConfigSheet) {
                AIProviderSettingsSheet(aiService: aiService)
            }
            .sheet(item: $activeV7StudioSheet) { route in
                v7StudioSheetContent(for: route)
            }
            .compatibleTextInputAlert(
                preferences.tr("Tạo File Mới", "New File"),
                isPresented: $showQuickNewFileAlert,
                text: $quickNewFileName,
                placeholder: preferences.tr("Tên file (vd: script.py)", "File name (e.g. script.py)"),
                confirmTitle: preferences.tr("Tạo", "Create"),
                cancelTitle: preferences.tr("Hủy", "Cancel"),
                onConfirm: {
                    let name = quickNewFileName
                    quickNewFileName = ""
                    if let created = workspace.createFile(named: name) {
                        workspace.openFile(at: created)
                    }
                }
            )
            .compatibleTextInputAlert(
                preferences.tr("Đi tới dòng (Go to Line)", "Go to Line"),
                isPresented: $showGoToLineAlert,
                text: $goToLineInput,
                placeholder: preferences.tr("Số dòng (vd: 42)", "Line number (e.g. 42)"),
                message: workspace.activeTab.map { tab in
                    let totalLines = max(1, tab.content.reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
                    return preferences.tr("File hiện có \(totalLines) dòng.", "File has \(totalLines) lines.")
                },
                confirmTitle: preferences.tr("Đi tới", "Go"),
                cancelTitle: preferences.tr("Hủy", "Cancel"),
                keyboardType: .numberPad,
                onConfirm: {
                    if let lineNum = Int(goToLineInput.trimmingCharacters(in: .whitespacesAndNewlines)), lineNum > 0 {
                        triggerJumpToLine(lineNum)
                    }
                    goToLineInput = ""
                }
            )
    }

    // MARK: - Central Editor + Floating Live Autocomplete + Markdown/Mermaid View
    @ViewBuilder
    private var continuityStatusBar: some View {
        let showPendingOutbox = pcSyncService.pendingOutboxCount > 0
            && (pcSyncService.isConnected || pcSyncService.hasActivePairedPC)
        Group {
            if !workspace.syncReviews.isEmpty || workspace.editorRecoveryMessage != nil || workspace.syncReviewError != nil || showPendingOutbox {
                HStack(spacing: 8) {
                    Button {
                        if workspace.syncReviews.isEmpty && showPendingOutbox { showPCSyncSheet = true }
                        else { showSyncReviewSheet = true }
                    } label: {
                        Label(
                            workspace.syncReviews.isEmpty
                                ? (showPendingOutbox
                                    ? preferences.tr("Outbox chờ duyệt (\(pcSyncService.pendingOutboxCount))", "Pending Outbox (\(pcSyncService.pendingOutboxCount))")
                                    : preferences.tr("Bản nháp & Đồng bộ", "Drafts & Sync"))
                                : preferences.tr("Duyệt đồng bộ (\(workspace.syncReviews.count))", "Review Sync (\(workspace.syncReviews.count))"),
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if !workspace.fileProviderLinks.isEmpty {
                        Button("Files/iCloud") { showFilesSyncSheet = true }.font(.system(size: 12, weight: .semibold))
                    }
                    if workspace.syncReviews.isEmpty && showPendingOutbox {
                        Button {
                            pcSyncService.clearOutboxAndDismiss()
                            workspace.editorRecoveryMessage = nil
                            workspace.syncReviewError = nil
                        } label: {
                            Text(preferences.tr("Xoá", "Clear"))
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9)
                                .frame(height: 26)
                                .background(Color.orange.opacity(0.22))
                                .foregroundColor(.orange)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preferences.tr("Đóng & Xoá Outbox", "Dismiss & Clear Outbox"))
                    } else if workspace.syncReviews.isEmpty && !showPendingOutbox {
                        Button {
                            workspace.editorRecoveryMessage = nil
                            workspace.syncReviewError = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preferences.tr("Đóng thông báo", "Dismiss Notice"))
                    }
                }
                .padding(.horizontal, 12).frame(minHeight: 36)
                .background(Color.orange.opacity(0.12))
            }
        }
    }

    @ViewBuilder
    private func centralEditorAndPreviewArea(activeTab: OpenTab, palette: IDEColorPalette, isWide: Bool) -> some View {
        let showMarkdownSplit = (activeTab.language == .markdown && markdownMode == .split)
        let showMarkdownOnly = (activeTab.language == .markdown && markdownMode == .preview)
        let markdownBaseDir = activeTab.fileURL.deletingLastPathComponent()

        if showMarkdownOnly {
            MarkdownMermaidPreviewView(markdown: activeTab.content, palette: palette, baseDirectoryURL: markdownBaseDir)
        } else if showMarkdownSplit {
            GeometryReader { splitGeo in
                if isWide {
                    let availW = max(160, splitGeo.size.width - 14)
                    let leftW = min(max(availW * editorSplitRatio, 100), max(100, availW - 100))
                    let rightW = max(100, availW - leftW)
                    HStack(spacing: 0) {
                        editorWithAutocompleteOverlay(activeTab: activeTab, palette: palette)
                            .frame(width: leftW)
                        resizableSplitBar(
                            isHorizontal: false,
                            palette: palette,
                            onDragChanged: { value in
                                if dragStartEditorSplitRatio == nil {
                                    dragStartEditorSplitRatio = editorSplitRatio
                                }
                                let baseRatio = dragStartEditorSplitRatio ?? editorSplitRatio
                                let delta = value.translation.width / max(availW, 1)
                                editorSplitRatio = min(max(baseRatio + delta, 0.22), 0.78)
                            },
                            onDragEnded: {
                                dragStartEditorSplitRatio = nil
                            },
                            onDoubleTapReset: {
                                editorSplitRatio = 0.50
                            }
                        )
                        MarkdownMermaidPreviewView(markdown: activeTab.content, palette: palette, baseDirectoryURL: markdownBaseDir)
                            .frame(width: rightW)
                    }
                } else {
                    let availH = max(160, splitGeo.size.height - 14)
                    let topH = min(max(availH * editorSplitRatio, 90), max(90, availH - 90))
                    let bottomH = max(90, availH - topH)
                    VStack(spacing: 0) {
                        editorWithAutocompleteOverlay(activeTab: activeTab, palette: palette)
                            .frame(height: topH)
                        resizableSplitBar(
                            isHorizontal: true,
                            palette: palette,
                            onDragChanged: { value in
                                if dragStartEditorSplitRatio == nil {
                                    dragStartEditorSplitRatio = editorSplitRatio
                                }
                                let baseRatio = dragStartEditorSplitRatio ?? editorSplitRatio
                                let delta = value.translation.height / max(availH, 1)
                                editorSplitRatio = min(max(baseRatio + delta, 0.22), 0.78)
                            },
                            onDragEnded: {
                                dragStartEditorSplitRatio = nil
                            },
                            onDoubleTapReset: {
                                editorSplitRatio = 0.50
                            }
                        )
                        MarkdownMermaidPreviewView(markdown: activeTab.content, palette: palette, baseDirectoryURL: markdownBaseDir)
                            .frame(height: bottomH)
                    }
                }
            }
        } else {
            editorWithAutocompleteOverlay(activeTab: activeTab, palette: palette)
        }
    }

    @ViewBuilder
    private func bottomSplitSection(totalHeight: CGFloat, palette: IDEColorPalette) -> some View {
        let minBottomH: CGFloat = min(120, max(72, totalHeight * 0.25))
        let maxBottomH = max(minBottomH, min(totalHeight * 0.80, totalHeight - 110))
        let activeBottomH = min(
            max(customBottomPanelHeight ?? bottomDetent.height(in: totalHeight), minBottomH),
            maxBottomH
        )
        resizableSplitBar(
            isHorizontal: true,
            palette: palette,
            onDragChanged: { value in
                if dragStartBottomHeight == nil {
                    dragStartBottomHeight = activeBottomH
                }
                let base = dragStartBottomHeight ?? activeBottomH
                customBottomPanelHeight = min(max(base - value.translation.height, 120), maxBottomH)
            },
            onDragEnded: {
                dragStartBottomHeight = nil
            },
            onDoubleTapReset: {
                customBottomPanelHeight = nil
            }
        )
        BottomConsolePreviewPanel(
            selectedTab: $bottomTab,
            detent: $bottomDetent,
            runner: runner,
            liveServer: liveServer,
            sshService: sshService,
            daemonService: daemonService,
            workspace: workspace,
            preferences: preferences,
            intelligence: intelligence,
            aiService: aiService,
            gitService: gitService,
            xtoolService: xtoolService,
            theosService: theosService,
            onJumpToLine: { line in
                triggerJumpToLine(line)
            },
            onFixDiagnosticWithAgent: { diag in
                fixDiagnosticWithAgent(diag)
            },
            onOpenDaemonManager: {
                showDaemonManagerSheet = true
            },
            onOpenShareSheet: {
                showLiveShareSheet = true
            },
            onFixRawErrorWithAgent: { rawError in
                fixRawErrorWithAgent(rawError)
            },
            onOpenSSHQuickSheet: {
                showSSHQuickSheet = true
            },
            onClose: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showBottomPanel = false
                }
            }
        )
        .frame(height: activeBottomH)
        .onChange(of: bottomDetent) { _ in
            customBottomPanelHeight = nil
        }
    }

    @ViewBuilder
    private func rightAISplitSection(totalWidth: CGFloat, palette: IDEColorPalette) -> some View {
        let maxAIW = max(280, totalWidth * 0.65)
        let activeAIW = isAIChatFullScreenOnPad
            ? totalWidth
            : min(max(totalWidth * rightAIPanelRatio, 240), maxAIW)

        if !isAIChatFullScreenOnPad {
            resizableSplitBar(
                isHorizontal: false,
                palette: palette,
                onDragChanged: { value in
                    if dragStartRightAIWidth == nil {
                        dragStartRightAIWidth = activeAIW
                    }
                    let baseW = dragStartRightAIWidth ?? activeAIW
                    let clampedW = min(max(baseW - value.translation.width, 240), maxAIW)
                    rightAIPanelRatio = clampedW / max(totalWidth, 1)
                },
                onDragEnded: {
                    dragStartRightAIWidth = nil
                },
                onDoubleTapReset: {
                    rightAIPanelRatio = 0.38
                }
            )
        }
        AIAgentSidePanel(
            aiService: aiService,
            onDeviceAgent: onDeviceAgent,
            workspace: workspace,
            runner: runner,
            preferences: preferences,
            projectAgent: projectAgent,
            sshService: sshService,
            intelligence: intelligence,
            gitService: gitService,
            theosService: theosService,
            onClose: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showRightAIPanel = false
                    isAIChatFullScreenOnPad = false
                }
            },
            isFullScreenMode: isAIChatFullScreenOnPad,
            onToggleFullScreen: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isAIChatFullScreenOnPad.toggle()
                }
            },
            onCaptureLivePreview: {
                await LivePreviewSnapshotBridge.shared.captureJPEGData()
            },
            onInsertCodeInEditor: { code in
                insertAICodeAtCursor(code)
            }
        )
        .frame(width: activeAIW)
    }

    @ViewBuilder
    private func resizableSplitBar(
        isHorizontal: Bool,
        palette: IDEColorPalette,
        onDragChanged: @escaping (DragGesture.Value) -> Void,
        onDragEnded: @escaping () -> Void,
        onDoubleTapReset: @escaping () -> Void
    ) -> some View {
        ZStack {
            Rectangle()
                .fill(Color(hex: palette.headerBackground).opacity(0.90))
            Capsule()
                .fill(Color(hex: palette.accent).opacity(0.65))
                .frame(
                    width: isHorizontal ? 38 : 3.5,
                    height: isHorizontal ? 3.5 : 38
                )
        }
        .frame(height: isHorizontal ? 14 : nil)
        .frame(width: isHorizontal ? nil : 14)
        .frame(maxWidth: isHorizontal ? .infinity : nil, maxHeight: isHorizontal ? nil : .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    onDragChanged(value)
                }
                .onEnded { _ in
                    onDragEnded()
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.easeInOut(duration: 0.18)) {
                onDoubleTapReset()
            }
        }
        .overlay(Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10)))
    }

    @ViewBuilder
    private func editorWithAutocompleteOverlay(activeTab: OpenTab, palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            if !activeTab.isReadOnlyLargeFile && GitMergeConflictCore.hasConflictMarkers(activeTab.content) {
                mergeConflictInlineBanner(activeTab: activeTab, palette: palette)
            }

            if stickyScrollEnabled && !stickyScopeText.isEmpty {
                stickyScrollScopeBar(palette: palette)
            }

            ZStack(alignment: .bottomLeading) {
                makeRunestoneEditor(activeTab: activeTab)

                // Floating VS Code Smart IntelliSense & Parameter Signature Widget (hidden when keyboard closes)
                if isEditorKeyboardActive && preferences.enableCodeCompletion && (!intelligence.completions.isEmpty || intelligence.activeSignatureHint != nil) {
                    liveAutocompleteFloatingBar(palette: palette)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
    }

    private func makeRunestoneEditor(activeTab: OpenTab) -> RunestoneEditorView {
        var editor = RunestoneEditorView(
            fileURL: activeTab.fileURL,
            text: activeTab.content,
            language: activeTab.language,
            preferences: preferences,
            isEditable: !workspace.isApplyingAgentCheckpoint && !activeTab.isReadOnlyLargeFile,
            initialSelection: NSRange(location: activeTab.selectedRangeLocation, length: activeTab.selectedRangeLength),
            highlightedRanges: mergedHighlightedRanges(for: activeTab),
            completionRequest: completionRequest,
            jumpRequest: jumpRequest,
            selectRangeRequest: selectRangeRequest,
            quickActionRequest: quickActionRequest,
            toggleCommentToken: toggleCommentToken,
            onAcceptPrimaryCompletion: {
                guard preferences.enableCodeCompletion, let top = intelligence.completions.first else {
                    return false
                }
                applyCompletionCandidate(top)
                return true
            },
            onTextChange: { updatedCode, range in
                guard workspace.activeTabID == activeTab.id else { return }
                workspace.updateActiveContent(updatedCode, selectedRange: range, autoSave: preferences.enableAutoSave)
                let allSnips = extStore.snippets
                intelligence.updateCompletions(
                    in: updatedCode,
                    selectedRange: range,
                    language: activeTab.language,
                    snippets: allSnips,
                    enabled: preferences.enableCodeCompletion
                )
                intelligence.scheduleAnalysis(
                    code: updatedCode,
                    language: activeTab.language,
                    fileName: activeTab.title,
                    cursorLocation: range.location,
                    diagnosticsEnabled: preferences.enableLiveDiagnostics,
                    sshService: sshService
                )
                if showInlineFindBar {
                    recomputeFindMatches(in: updatedCode, jumpToFirst: false)
                }
                scheduleStickyScopeUpdate(immediate: false)
                scheduleInlineGhostCompletion(
                    for: activeTab.id,
                    text: updatedCode,
                    cursorRange: range,
                    fileName: activeTab.title,
                    language: activeTab.language
                )
            },
            onSelectionChange: { range in
                guard workspace.activeTabID == activeTab.id else { return }
                let previousLocation = workspace.activeTab?.selectedRangeLocation ?? activeTab.selectedRangeLocation
                let previousLength = workspace.activeTab?.selectedRangeLength ?? activeTab.selectedRangeLength
                let selectionChanged = (range.location != previousLocation || range.length != previousLength)
                workspace.updateSelectionOnly(range)
                if selectionChanged || range.length > 0 {
                    dismissInlineGhostSuggestion()
                }
                let liveText = workspace.activeTab?.content ?? activeTab.content
                intelligence.updateActiveBreadcrumb(cursorLocation: range.location, in: liveText)
                if range.length > 0 {
                    intelligence.clearCompletions()
                } else if let top = intelligence.completions.first,
                          range.location < top.replaceRange.location || range.location > top.replaceRange.upperBound {
                    intelligence.clearCompletions()
                }
                scheduleStickyScopeUpdate(immediate: false)
            },
            onToggleAI: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showRightAIPanel.toggle()
                }
            },
            onTriggerGoToLine: {
                let cursor = cursorLineAndColumn(in: activeTab.content, location: activeTab.selectedRangeLocation)
                goToLineInput = "\(cursor.line)"
                showGoToLineAlert = true
            },
            onTriggerFindBar: {
                openInlineFindBar()
            },
            onEditingChanged: { active in
                isEditorKeyboardActive = active
                if !active {
                    intelligence.clearCompletions()
                    dismissInlineGhostSuggestion()
                }
            },
            ghostSuggestion: preferences.enableInlineGhostText ? inlineGhostSuggestion : nil,
            onAcceptGhostSuggestion: {
                acceptInlineGhostSuggestion()
            },
            onDismissGhostSuggestion: {
                dismissInlineGhostSuggestion()
            }
        )
        editor.completionGhostSuggestion = preferences.enableCodeCompletion ? intelligence.completions.first : nil
        return editor
    }

    @ViewBuilder
    private func mergeConflictInlineBanner(activeTab: OpenTab, palette: IDEColorPalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.merge")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundColor(.orange)

            Text(preferences.tr("Phát hiện xung đột Git Merge", "Git Merge Conflicts Detected"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(Color(hex: palette.foreground))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                showMergeConflictSheet = true
            } label: {
                Text(preferences.tr("Giải quyết 3-Way", "Resolve 3-Way"))
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.orange)
                    .foregroundColor(.white)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preferences.tr("Giải quyết xung đột Git Merge cho \(activeTab.title)", "Resolve 3-Way Git Merge Conflicts for \(activeTab.title)"))
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Color.orange.opacity(palette.isDark ? 0.16 : 0.12))
        .overlay(alignment: .bottom) {
            Divider().overlay(Color.orange.opacity(0.32))
        }
    }

    private func completionKindColor(_ kind: CompletionKind, palette: IDEColorPalette) -> Color {
        switch kind {
        case .emmet: return .orange
        case .snippet: return Color(hex: palette.accent)
        case .method, .function: return Color(hex: palette.function)
        case .type: return Color(hex: palette.typeName)
        case .property: return Color(hex: palette.property)
        case .variable: return Color(hex: palette.variable)
        case .keyword: return Color(hex: palette.keyword)
        case .module: return Color(hex: palette.string)
        }
    }

    @ViewBuilder
    private func liveAutocompleteFloatingBar(palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            // 1. Live Function Parameter Signature Callout (when typing inside fn(...))
            if let sig = intelligence.activeSignatureHint {
                HStack(spacing: 6) {
                    Image(systemName: "function")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.function))
                    Text(sig)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if intelligence.completions.isEmpty {
                        Button {
                            intelligence.clearCompletions()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(hex: palette.editorBackground).opacity(0.9))
                .cornerRadius(6)
            }

            // 2. Fuzzy / CamelCase / Member Dot / Emmet Completion Strip
            if !intelligence.completions.isEmpty {
                HStack(spacing: 6) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(intelligence.completions.enumerated()), id: \.element.id) { idx, item in
                                Button {
                                    applyCompletionCandidate(item)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: item.kind.systemIcon)
                                            .symbolRenderingMode(.hierarchical)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(completionKindColor(item.kind, palette: palette))

                                        Text(item.label)
                                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                                            .foregroundColor(Color(hex: palette.foreground))

                                        Text(item.detail)
                                            .font(.system(size: 10))
                                            .foregroundColor(Color(hex: palette.gutterForeground))
                                            .lineLimit(1)

                                        if idx == 0 {
                                            Text("Tab")
                                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Color(hex: palette.accent).opacity(0.22))
                                                .foregroundColor(Color(hex: palette.accent))
                                                .cornerRadius(3)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color(hex: palette.editorBackground))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7)
                                            .stroke(idx == 0 ? Color(hex: palette.accent).opacity(0.8) : (palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10)), lineWidth: 1)
                                    )
                                    .cornerRadius(7)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Button {
                        intelligence.clearCompletions()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .frame(width: 24, height: 24)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(hex: palette.headerBackground).opacity(0.97))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color(hex: palette.currentLineBackground), lineWidth: 1)
        )
        .cornerRadius(9)
        .shadow(color: .black.opacity(0.32), radius: 8, x: 0, y: 3)
    }

    // MARK: - Slim Sub-Toolbar (Breadcrumbs + Language Mode + Format + Quick Tools + Diagnostics + Timeline)
    @ViewBuilder
    private func editorSubToolbar(activeTab: OpenTab, palette: IDEColorPalette) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button { showFilesSyncSheet = true } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "icloud.and.arrow.up").font(.system(size: 13)).frame(width: 30, height: 26)
                        if !workspace.fileProviderLinks.isEmpty {
                            Circle()
                                .fill(Color(hex: palette.accent))
                                .frame(width: 6, height: 6)
                                .offset(x: -2, y: 3)
                        }
                    }
                }.accessibilityLabel(preferences.tr("Đồng bộ Files/iCloud", "Files/iCloud Sync"))

                // Connections & Live Task Pill
                Button {
                    showConnectionsHubSheet = true
                } label: {
                    HStack(spacing: 4) {
                        let anyConnected = sshService.isConnected || pcSyncService.isConnected || liveServer.isRunning
                        Circle()
                            .fill(sshService.hasPendingUnconfirmedRun ? Color.red : (anyConnected ? Color.green : Color.gray))
                            .frame(width: 5.5, height: 5.5)
                        Text(preferences.tr("Kết nối", "Hub"))
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.foreground))
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)

                if let vpsState = projectAgent.vpsAgent.status?.state,
                   ["queued", "running", "uploading"].contains(vpsState) {
                    Button {
                        showProjectAgentToolsSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            ProgressView().scaleEffect(0.55)
                            Text("VPS Agent")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.22))
                        .foregroundColor(.orange)
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }

                if activeTab.isReadOnlyLargeFile {
                    Text(preferences.tr("Chỉ đọc >2 MiB", "Read-Only >2 MiB"))
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.20))
                        .foregroundColor(.orange)
                        .cornerRadius(4)
                }
                // 1. Breadcrumb & Symbol Outline Trigger
                if preferences.showBreadcrumbs {
                    Button {
                        showSymbolOutlineSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(workspace.relativePath(for: activeTab.fileURL))
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                                .fixedSize(horizontal: true, vertical: false)

                            if let activeSym = intelligence.activeBreadcrumbSymbol {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                Text(activeSym)
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.accent))
                                    .fixedSize(horizontal: true, vertical: false)
                            } else if !intelligence.symbols.isEmpty {
                                Image(systemName: "list.bullet.indent")
                                    .font(.system(size: 9.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                // 1.5 Live Cursor Position (Ln, Col) + 1-Tap Go to Line
                let cursorPos = cursorLineAndColumn(in: activeTab.content, location: activeTab.selectedRangeLocation)
                Button {
                    goToLineInput = "\(cursorPos.line)"
                    showGoToLineAlert = true
                } label: {
                    Text("Ln \(cursorPos.line), Col \(cursorPos.column)")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)

                // 2. Markdown & Mermaid Live Preview Mode Picker
                if activeTab.language == .markdown {
                    HStack(spacing: 2) {
                        ForEach(MarkdownDisplayMode.allCases) { mode in
                            Button {
                                markdownMode = mode
                            } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 9.5, weight: markdownMode == mode ? .bold : .regular))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(markdownMode == mode ? Color(hex: palette.accent) : Color.clear)
                                    .foregroundColor(markdownMode == mode ? .white : Color(hex: palette.gutterForeground))
                                    .cornerRadius(4)
                            }
                        }
                    }
                    .padding(1)
                    .background(Color(hex: palette.currentLineBackground))
                    .cornerRadius(5)
                }

                // 3. VS Code Language Mode Selector Badge (64 Languages + Auto-Detect)
                Button {
                    showLanguagePickerSheet = true
                } label: {
                    HStack(spacing: 3) {
                        FileLanguageIconView(language: activeTab.language, fileName: activeTab.title, size: 9.5)
                        Text(activeTab.language.shortBadgeName)
                            .font(.system(size: 9.5, weight: .semibold))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.foreground))
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)

                // 4. 1-Tap Format Code Button
                Button {
                    formatActiveFile()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "text.alignleft")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(preferences.tr("Format", "Format"))
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.foreground))
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)

                // 4.1 1-Tap Toggle Comment & Inline Find/Replace Pills
                Button {
                    toggleCommentToken += 1
                } label: {
                    Text("//")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)

                Button {
                    if showInlineFindBar {
                        showInlineFindBar = false
                        findMatchRanges = []
                    } else {
                        openInlineFindBar()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(preferences.tr("Tìm", "Find"))
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(showInlineFindBar ? Color(hex: palette.accent).opacity(0.22) : Color(hex: palette.currentLineBackground))
                    .foregroundColor(showInlineFindBar ? Color(hex: palette.accent) : Color(hex: palette.foreground))
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)

                // 4.2 Quick Line / Clipboard Menu (Cut, Select All, Duplicate/Delete Line)
                if activeTab.selectedRangeLength > 0 {
                    Menu {
                        Button {
                            runSelectionAIAction(
                                slashCommand: "/explain",
                                instruction: "Giải thích rõ đoạn code đang chọn ở trên hoạt động như thế nào."
                            )
                        } label: {
                            Label(preferences.tr("Giải thích đoạn chọn (/explain)", "Explain Selection (/explain)"), systemImage: "text.bubble")
                        }
                        Button {
                            runSelectionAIAction(
                                slashCommand: "/refactor",
                                instruction: "Tối ưu / Refactor đoạn code đang chọn cho sạch hơn, nhanh hơn và đề xuất bằng <file_edit>."
                            )
                        } label: {
                            Label(preferences.tr("Tối ưu đoạn chọn (/refactor)", "Refactor Selection (/refactor)"), systemImage: "arrow.triangle.2.circlepath")
                        }
                        Button {
                            runSelectionAIAction(
                                slashCommand: "/fix",
                                instruction: "Tìm lỗi tiềm ẩn trong đoạn code đang chọn và sửa lại bằng <file_edit>."
                            )
                        } label: {
                            Label(preferences.tr("Tìm & sửa lỗi đoạn chọn (/fix)", "Fix Selection (/fix)"), systemImage: "wrench.and.screwdriver")
                        }
                        Button {
                            runSelectionAIAction(
                                slashCommand: "/test",
                                instruction: "Viết Unit Test cho đoạn code đang chọn và đề xuất bằng <file_edit>."
                            )
                        } label: {
                            Label(preferences.tr("Viết Test cho đoạn chọn (/test)", "Generate Tests (/test)"), systemImage: "checkmark.seal")
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("AI")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(hex: palette.accent).opacity(0.22))
                        .foregroundColor(Color(hex: palette.accent))
                        .cornerRadius(4)
                    }

                    Button {
                        showInlineAIEditSheet = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("⌘K")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.22))
                        .foregroundColor(.purple)
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)

                    Button {
                        showCodeSnapSheet = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("Snap")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.pink.opacity(0.20))
                        .foregroundColor(.pink)
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }

                Menu {
                    Button { triggerQuickAction(.undo) } label: {
                        Label(preferences.tr("Hoàn tác (Ctrl+Z)", "Undo (Ctrl+Z)"), systemImage: "arrow.uturn.backward")
                    }
                    Button { triggerQuickAction(.redo) } label: {
                        Label(preferences.tr("Làm lại (Ctrl+Y)", "Redo (Ctrl+Y)"), systemImage: "arrow.uturn.forward")
                    }
                    Divider()
                    Button { triggerQuickAction(.copy) } label: {
                        Label(preferences.tr("Sao chép / Dòng hiện tại (Ctrl+C)", "Copy / Current Line (Ctrl+C)"), systemImage: "doc.on.doc")
                    }
                    Button { triggerQuickAction(.paste) } label: {
                        Label(preferences.tr("Dán (Ctrl+V)", "Paste (Ctrl+V)"), systemImage: "doc.on.clipboard")
                    }
                    Button { triggerQuickAction(.cut) } label: {
                        Label(preferences.tr("Cắt / Dòng hiện tại (Ctrl+X)", "Cut / Current Line (Ctrl+X)"), systemImage: "scissors")
                    }
                    Button { triggerQuickAction(.selectAll) } label: {
                        Label(preferences.tr("Chọn tất cả (Ctrl+A)", "Select All (Ctrl+A)"), systemImage: "selection.pin.in.out")
                    }
                    Divider()
                    Button { toggleCommentToken += 1 } label: {
                        Label(preferences.tr("Chú thích dòng (Cmd+/)", "Toggle Comment (Cmd+/)"), systemImage: "number")
                    }
                    Button { triggerQuickAction(.moveLineUp) } label: {
                        Label(preferences.tr("Đẩy dòng lên (Alt+↑)", "Move Line Up (Alt+↑)"), systemImage: "arrow.up.to.line")
                    }
                    Button { triggerQuickAction(.moveLineDown) } label: {
                        Label(preferences.tr("Đẩy dòng xuống (Alt+↓)", "Move Line Down (Alt+↓)"), systemImage: "arrow.down.to.line")
                    }
                    Button { triggerQuickAction(.duplicateLine) } label: {
                        Label(preferences.tr("Nhân đôi dòng", "Duplicate Line"), systemImage: "plus.square.on.square")
                    }
                    Button { triggerQuickAction(.deleteLine) } label: {
                        Label(preferences.tr("Xóa dòng hiện tại", "Delete Line"), systemImage: "delete.left")
                    }
                    Divider()
                    Button { openInlineFindBar() } label: {
                        Label(preferences.tr("Tìm & Thay thế (Cmd+F)", "Find & Replace (Cmd+F)"), systemImage: "magnifyingglass")
                    }
                    Button {
                        goToLineInput = "\(cursorPos.line)"
                        showGoToLineAlert = true
                    } label: {
                        Label(preferences.tr("Đi tới dòng... (Ctrl+G)", "Go to Line... (Ctrl+G)"), systemImage: "arrow.right.to.line")
                    }
                    Button { workspace.reopenLastClosedTab() } label: {
                        Label(preferences.tr("Mở lại Tab vừa đóng (Cmd+Shift+T)", "Reopen Closed Tab (Cmd+Shift+T)"), systemImage: "arrow.uturn.left.circle")
                    }
                    .disabled(!workspace.canReopenClosedTab)
                    Divider()
                    Button { showInlineAIEditSheet = true } label: {
                        Label(preferences.tr("Sửa nhanh AI tại chỗ (⌘K)", "Inline AI Edit (Cmd+K)"), systemImage: "square.and.pencil")
                    }
                    Button { showCodeSnapSheet = true } label: {
                        Label(preferences.tr("Chụp ảnh Code (SnapCode)", "SnapCode Screenshot"), systemImage: "camera.viewfinder")
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "scissors")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(preferences.tr("Sửa", "Edit"))
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.foreground))
                    .cornerRadius(4)
                }

                // 4.5 Theos Build Pill (when inside a Theos project or Logos/control file)
                if isTheosBuildContext(activeTab: activeTab) {
                    Button {
                        showTheosBuilderSheet = true
                    } label: {
                        HStack(spacing: 3) {
                            if theosService.isBuilding {
                                ProgressView().scaleEffect(0.55)
                            } else {
                                Image(systemName: "hammer.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            Text("Theos .deb")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(hex: palette.accent).opacity(0.18))
                        .foregroundColor(Color(hex: palette.accent))
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }

                // 4.6 xtool SwiftPM / .ipa Pill
                if isXtoolBuildContext(activeTab: activeTab) {
                    Button {
                        showXtoolBuilderSheet = true
                    } label: {
                        HStack(spacing: 3) {
                            if xtoolService.isBuilding || xtoolService.isInjecting {
                                ProgressView().scaleEffect(0.55)
                            } else {
                                Image(systemName: "cube.transparent.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            Text("xtool .ipa")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.18))
                        .foregroundColor(.blue)
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }

                // 5. Quick Smart Autocomplete Status Pill (1-Tap Toggle)
                Button {
                    preferences.enableCodeCompletion.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "text.cursor")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(preferences.enableCodeCompletion
                             ? preferences.tr("Gợi ý: ON", "Hint: ON", zh: "提示: 开", ja: "補完: ON", ko: "자동완성: ON", ru: "Подсказки: ВКЛ", es: "Sugerir: ON")
                             : preferences.tr("Gợi ý: OFF", "Hint: OFF", zh: "提示: 关", ja: "補完: OFF", ko: "자동완성: OFF", ru: "Подсказки: ВЫКЛ", es: "Sugerir: OFF"))
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(preferences.enableCodeCompletion ? Color(hex: palette.accent).opacity(0.16) : Color(hex: palette.currentLineBackground))
                    .foregroundColor(preferences.enableCodeCompletion ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground))
                    .cornerRadius(4)
                }

                // 6. Inline Error / Warning Status Pill (Tap opens Problems or jumps to error)
                Button {
                    if !preferences.enableLiveDiagnostics {
                        preferences.enableLiveDiagnostics = true
                    } else {
                        bottomTab = .problems
                        withAnimation { showBottomPanel = true }
                        if let firstDiag = intelligence.diagnostics.first {
                            triggerJumpToLine(firstDiag.line)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        if !preferences.enableLiveDiagnostics {
                            Image(systemName: "eye.slash")
                                .font(.system(size: 9.5))
                            Text(preferences.tr("Báo lỗi: OFF", "Lint: OFF", zh: "诊断: 关", ja: "診断: OFF", ko: "진단: OFF", ru: "Ошибки: ВЫКЛ", es: "Errores: OFF"))
                                .font(.system(size: 9.5, weight: .semibold))
                        } else if intelligence.errorCount > 0 {
                            Image(systemName: "xmark.octagon")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("\(intelligence.errorCount) \(preferences.tr("lỗi", "err", zh: "错", ja: "エラー", ko: "오류", ru: "ош.", es: "err"))")
                                .font(.system(size: 9.5, weight: .bold))
                        } else if intelligence.warningCount > 0 {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("\(intelligence.warningCount) \(preferences.tr("cảnh báo", "warn", zh: "警", ja: "警告", ko: "경고", ru: "пред.", es: "aviso"))")
                                .font(.system(size: 9.5, weight: .bold))
                        } else {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("0 \(preferences.tr("lỗi", "err", zh: "错", ja: "エラー", ko: "오류", ru: "ош.", es: "err"))")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(diagnosticPillBackground(palette: palette))
                    .foregroundColor(diagnosticPillForeground(palette: palette))
                    .cornerRadius(4)
                }

                // 7. Local File Version Timeline Button
                Button {
                    showTimelineSheet = true
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                }

                // 7.5 1-Tap SnapCode (CodeSnap-style Preview & PNG Export — hidden while selection pill already shows Snap)
                if activeTab.selectedRangeLength == 0 {
                    Button {
                        showCodeSnapSheet = true
                    } label: {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(hex: palette.accent))
                    }
                    .buttonStyle(.plain)
                }

                // 8. 1-Tap Full-Screen Zen Mode Toggle
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isFullScreenZenMode.toggle()
                    }
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(hex: palette.accent))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(hex: palette.accent).opacity(0.14))
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
        }
        .frame(height: 27)
        .background(Color(hex: palette.sidebarBackground))
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
        }
    }

    // MARK: - VS Code Inline Find & Replace Bar (Undo-Safe)
    @ViewBuilder
    private func inlineFindReplaceBar(activeTab: OpenTab, palette: IDEColorPalette) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        showReplaceRow.toggle()
                    }
                } label: {
                    Image(systemName: showReplaceRow ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 22, height: 26)
                        .background(Color(hex: palette.currentLineBackground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)

                HStack(spacing: 4) {
                    TextField(preferences.tr("Tìm trong file...", "Find in file..."), text: $findQuery)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color(hex: palette.foreground))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { stepFindMatch(forward: true) }
                        .onChange(of: findQuery) { _ in
                            recomputeFindMatches(jumpToFirst: true)
                        }

                    if !findQuery.isEmpty {
                        Button {
                            findQuery = ""
                            findMatchRanges = []
                            currentFindMatchIndex = 0
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color(hex: palette.editorBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10), lineWidth: 0.8)
                )
                .cornerRadius(5)

                Text(findMatchRanges.isEmpty ? (findQuery.isEmpty ? "0/0" : "0/0") : "\(currentFindMatchIndex + 1)/\(findMatchRanges.count)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(findMatchRanges.isEmpty && !findQuery.isEmpty ? .red : Color(hex: palette.gutterForeground))
                    .fixedSize(horizontal: true, vertical: false)

                Button {
                    findCaseSensitive.toggle()
                    recomputeFindMatches(jumpToFirst: true)
                } label: {
                    Text("Aa")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .frame(width: 25, height: 26)
                        .background(findCaseSensitive ? Color(hex: palette.accent).opacity(0.28) : Color(hex: palette.currentLineBackground))
                        .foregroundColor(findCaseSensitive ? Color(hex: palette.accent) : Color(hex: palette.foreground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)

                Button { stepFindMatch(forward: false) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 24, height: 26)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(findMatchRanges.isEmpty)

                Button { stepFindMatch(forward: true) } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 24, height: 26)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(findMatchRanges.isEmpty)

                Button {
                    showInlineFindBar = false
                    findMatchRanges = []
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(width: 24, height: 26)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
            }

            if showReplaceRow {
                HStack(spacing: 5) {
                    Spacer().frame(width: 22)

                    TextField(preferences.tr("Thay bằng...", "Replace with..."), text: $replaceQuery)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Color(hex: palette.foreground))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color(hex: palette.editorBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10), lineWidth: 0.8)
                        )
                        .cornerRadius(5)

                    Button {
                        replaceCurrentFindMatch()
                    } label: {
                        Text(preferences.tr("Thay", "Replace"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .disabled(findMatchRanges.isEmpty)

                    Button {
                        replaceAllFindMatches()
                    } label: {
                        Text(preferences.tr("Tất cả", "All"))
                            .font(.system(size: 10.5, weight: .bold))
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Color(hex: palette.accent).opacity(0.22))
                            .foregroundColor(Color(hex: palette.accent))
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .disabled(findMatchRanges.isEmpty)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(hex: palette.sidebarBackground))
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
        }
    }

    private func diagnosticPillBackground(palette: IDEColorPalette) -> Color {
        if !preferences.enableLiveDiagnostics { return Color(hex: palette.currentLineBackground) }
        if intelligence.errorCount > 0 { return Color.red.opacity(0.18) }
        if intelligence.warningCount > 0 { return Color.orange.opacity(0.18) }
        return Color.green.opacity(0.14)
    }

    private func diagnosticPillForeground(palette: IDEColorPalette) -> Color {
        if !preferences.enableLiveDiagnostics { return Color(hex: palette.gutterForeground) }
        if intelligence.errorCount > 0 { return .red }
        if intelligence.warningCount > 0 { return .orange }
        return .green
    }

    // MARK: - Top Header Bar (Workspace + Quick Undo/Redo/Copy/Paste + Run + Agent)
    @ViewBuilder
    private func topHeaderBar(palette: IDEColorPalette, containerWidth: CGFloat) -> some View {
        let isUltraNarrow = containerWidth < 355
        let isCompactPhone = containerWidth < 395

        HStack(spacing: isUltraNarrow ? 3 : 5) {
            // Brand Emblem + Activity Drawer Button
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showLeftExplorer.toggle()
                }
            } label: {
                HStack(spacing: 3) {
                    if !isUltraNarrow {
                        IDECodeMarkVector(size: isCompactPhone ? 18 : 22)
                    }
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: isCompactPhone ? 12.5 : 13.5, weight: .semibold))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(width: 22, height: 30)
                        if sshService.isConnected {
                            Circle().fill(Color.green).frame(width: 6, height: 6).offset(x: 1, y: 4)
                        }
                    }
                }
            }

            // Current Workspace Badge (Tap for Command Palette & Quick Open)
            Button {
                showCommandPalette = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10))
                        .foregroundColor(Color(hex: palette.accent))
                    Text(workspace.workspaceDisplayName)
                        .font(.system(size: isCompactPhone ? 10.5 : 11, weight: .semibold))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if pcSyncService.isConnected {
                        Circle()
                            .fill(pcSyncService.transportMode == .wifiLAN ? Color.green : Color.cyan)
                            .frame(width: 5.5, height: 5.5)
                    }
                }
                .padding(.horizontal, isCompactPhone ? 6 : 7)
                .padding(.vertical, 4)
                .background(Color(hex: palette.currentLineBackground))
                .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .layoutPriority(1)

            Spacer(minLength: 2)

            // Quick Top Edit Strip: Undo / Redo (+ Copy / Paste when >= 360pt)
            if workspace.activeTab != nil {
                HStack(spacing: 1) {
                    quickHeaderEditButton(icon: "arrow.uturn.backward", palette: palette) {
                        triggerQuickAction(.undo)
                    }
                    quickHeaderEditButton(icon: "arrow.uturn.forward", palette: palette) {
                        triggerQuickAction(.redo)
                    }
                    if !isUltraNarrow {
                        quickHeaderEditButton(icon: "doc.on.doc", palette: palette) {
                            triggerQuickAction(.copy)
                        }
                        quickHeaderEditButton(icon: "doc.on.clipboard", palette: palette) {
                            triggerQuickAction(.paste)
                        }
                    }
                }
                .padding(2)
                .background(Color(hex: palette.currentLineBackground))
                .cornerRadius(6)
            }

            // 1-Tap Smart Run Button
            Button {
                triggerSmartRun()
            } label: {
                HStack(spacing: 3) {
                    if runner.canStopExecution {
                        Image(systemName: "stop.fill").font(.system(size: 10.5, weight: .bold))
                    } else if runner.isRunning {
                        ProgressView().scaleEffect(0.65)
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    Text(runner.isStopping ? (isCompactPhone ? "Stop…" : "Stopping…") : runner.canStopExecution ? (isCompactPhone ? "Stop" : runner.stopActionTitle) : "Run")
                        .font(.system(size: 11, weight: .bold))
                }
                .padding(.horizontal, isCompactPhone ? 7 : 8)
                .padding(.vertical, 5)
                .background((runner.canStopExecution || runner.isStopping) ? Color.red.opacity(0.88) : Color.green.opacity(0.88))
                .foregroundColor((runner.canStopExecution || runner.isStopping) ? .white : .black)
                .cornerRadius(6)
                .fixedSize(horizontal: true, vertical: false)
            }

            // Tools & Intelligence Menu (Equatable wrapper prevents scroll reset on high-frequency updates)
            HeaderToolsMenuView(
                appLanguage: preferences.appLanguage,
                activeLanguageBadge: workspace.activeTab?.language.shortBadgeName ?? "Auto",
                enableCodeCompletion: preferences.enableCodeCompletion,
                enableLiveDiagnostics: preferences.enableLiveDiagnostics,
                formatOnSave: preferences.formatOnSave,
                liveServerRunning: liveServer.isRunning,
                liveServerPort: liveServer.port,
                isShareLinkEnabled: liveServer.isShareLinkEnabled,
                sharedViewerCount: liveServer.sharedViewerCount,
                sshConnected: sshService.isConnected,
                pcSyncConnected: pcSyncService.isConnected,
                pcSyncTransportLabel: pcSyncService.transportMode.badgeLabel,
                githubLogin: githubAuth.activeAccount?.login ?? "",
                isFullScreenZen: isFullScreenZenMode,
                foregroundHex: palette.foreground,
                accentHex: palette.accent,
                onOpenConnectionsHub: { showConnectionsHubSheet = true },
                onCommandPalette: { showCommandPalette = true },
                onSaveSnapshot: { saveActiveTabWithCheckpoint() },
                onSymbolOutline: {
                    if workspace.activeTab != nil {
                        showSymbolOutlineSheet = true
                    }
                },
                onTimeline: {
                    if workspace.activeTab != nil {
                        showTimelineSheet = true
                    }
                },
                onOpenCodeSnap: {
                    if workspace.activeTab != nil {
                        showCodeSnapSheet = true
                    }
                },
                onOpenInlineAIEdit: {
                    if workspace.activeTab != nil {
                        showInlineAIEditSheet = true
                    }
                },
                onOpenServerKiosk: { showServerKioskSheet = true },
                onOpenAIAgentChat: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isFullScreenZenMode = false
                        showRightAIPanel = true
                    }
                },
                onOpenLocalAIAccountHub: { showAIConfigSheet = true },
                onOpenAIArena: { showAIArenaSheet = true },
                onOpenSkillHub: { showSkillHubSheet = true },
                onOpenGitHubPRs: {
                    githubSheetInitialTab = 4
                    showGitHubSheet = true
                },
                onSetCodeCompletion: { preferences.enableCodeCompletion = $0 },
                onSetLiveDiagnostics: { preferences.enableLiveDiagnostics = $0 },
                onSetFormatOnSave: { preferences.formatOnSave = $0 },
                onLanguagePicker: {
                    if workspace.activeTab != nil {
                        showLanguagePickerSheet = true
                    }
                },
                onFormatDocument: { formatActiveFile() },
                onToggleFullScreenZen: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isFullScreenZenMode.toggle()
                    }
                },
                onOpenSafari: {
                    if !liveServer.isRunning {
                        liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
                    } else if preferences.keepServerInBackground {
                        liveServer.updateBackgroundKeepAlive(enabled: true)
                    }
                    let rel: String
                    if let active = workspace.activeTab, active.language == .html {
                        rel = workspace.relativePath(for: active.fileURL)
                    } else {
                        rel = "index.html"
                    }
                    liveServer.openInSafari(relativePath: rel)
                },
                onOpenLiveShare: {
                    if !liveServer.isRunning {
                        liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
                    } else if preferences.keepServerInBackground {
                        liveServer.updateBackgroundKeepAlive(enabled: true)
                    }
                    liveServer.refreshLANAddress()
                    showLiveShareSheet = true
                },
                onOpenSplitPreview: {
                    bottomTab = .livePreview
                    withAnimation { showBottomPanel = true }
                },
                onToggleTerminal: {
                    bottomTab = .terminal
                    withAnimation { showBottomPanel.toggle() }
                },
                onOpenFindBar: { openInlineFindBar() },
                onOpenPCSync: { showPCSyncSheet = true },
                onOpenGitHub: {
                    githubSheetInitialTab = githubAuth.isSignedIn ? 1 : 0
                    showGitHubSheet = true
                },
                onOpenPowerTools: { showPowerToolsSheet = true },
                onScaffoldStarter: { kind in
                    _ = workspace.scaffoldStarterTemplate(kind: kind)
                    liveServer.updateRootDirectory(workspace.rootURL)
                },
                onOpenDaemonManager: { showDaemonManagerSheet = true },
                onOpenTheos: { showTheosBuilderSheet = true },
                onOpenXtool: { showXtoolBuilderSheet = true },
                onPickFile: { presentWorkspaceDocumentPicker(.singleFile) },
                onPickFolder: { showOpenFolderHubSheet = true },
                onPickZip: { presentWorkspaceDocumentPicker(.zip) },
                onExportZip: { exportWorkspaceAsZipAndShare() },
                onOpenThemeStudio: { showThemeStudioDirect = true },
                onSelectLanguage: { preferences.appLanguage = $0 },
                onOpenSettings: { showSettingsSheet = true },
                onOpenV7Studio: { route in
                    guard !vaultService.isLocked else { return }
                    activeV7StudioSheet = route
                },
                tr: { vi, en, zh, ja, ko, ru, es in
                    preferences.tr(vi, en, zh: zh, ja: ja, ko: ko, ru: ru, es: es)
                },
                langDisplayName: { lang in
                    lang.displayName(in: preferences.appLanguage)
                }
            )
            .equatable()

            // Coding Agent Button
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showRightAIPanel.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isCompactPhone ? "AI" : "Agent")
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, isCompactPhone ? 6.5 : 8)
                .padding(.vertical, 5)
                .background(showRightAIPanel ? Color(hex: palette.accent) : Color(hex: palette.currentLineBackground))
                .foregroundColor(showRightAIPanel ? .white : Color(hex: palette.accent))
                .cornerRadius(6)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, isUltraNarrow ? 6 : 8)
        .frame(height: 38)
        .background(Color(hex: palette.headerBackground).ignoresSafeArea(.container, edges: .top))
    }

    @ViewBuilder
    private func quickHeaderEditButton(icon: String, palette: IDEColorPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Color(hex: palette.foreground))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Dedicated VS Code Open File Tab Strip (Newest Left -> Older pushed Right)
    @ViewBuilder
    private func openFilesTabStrip(palette: IDEColorPalette) -> some View {
        HStack(spacing: 4) {
            // Quick '+' New File Button
            Button {
                quickNewFileName = ""
                showQuickNewFileAlert = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(hex: palette.accent))
                    .frame(width: 26, height: 26)
                    .background(Color(hex: palette.currentLineBackground))
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)

            // Quick 1-Tap Open Standalone File(s) from Files.app
            Button {
                presentWorkspaceDocumentPicker(.singleFile)
            } label: {
                Image(systemName: "arrow.up.doc")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(hex: palette.foreground))
                    .frame(width: 26, height: 26)
                    .background(Color(hex: palette.currentLineBackground))
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)

            // 1-Tap Reopen Last Closed Tab Button
            if workspace.canReopenClosedTab {
                Button {
                    workspace.reopenLastClosedTab()
                } label: {
                    Image(systemName: "arrow.uturn.left.circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.foreground))
                        .frame(width: 26, height: 26)
                        .background(Color(hex: palette.currentLineBackground))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }

            ScrollViewReader { scrollProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(workspace.openTabs) { tab in
                            let isSelected = (workspace.activeTabID == tab.id)
                            let isRemoteSFTP = (sshService.remotePathBound(to: tab.fileURL) != nil)
                            let tabDiffStatus = workspace.diffStatus(for: tab.fileURL)
                            let tabStatusColor: Color = {
                                if let hex = tabDiffStatus.colorHex(isDark: palette.isDark) {
                                    return Color(hex: hex)
                                }
                                return Color(hex: isSelected ? palette.foreground : palette.gutterForeground)
                            }()

                            VStack(spacing: 0) {
                                // Top VS Code active tab accent bar
                                Rectangle()
                                    .fill(isSelected ? Color(hex: palette.accent) : Color.clear)
                                    .frame(height: 2.5)

                                HStack(spacing: 5) {
                                    if tab.isPinned {
                                        Image(systemName: "pin.fill")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundColor(Color(hex: palette.accent))
                                    }
                                    if isRemoteSFTP {
                                        Image(systemName: "icloud")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundColor(.cyan)
                                    } else {
                                        FileLanguageIconView(language: tab.language, fileName: tab.title, size: 11)
                                    }

                                    Text(tab.title)
                                        .font(.system(size: 12, weight: isSelected ? .bold : .regular))
                                        .foregroundColor(tabStatusColor)
                                        .strikethrough(tabDiffStatus.isStrikethrough, color: tabStatusColor)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)

                                    if let badge = tabDiffStatus.badgeText {
                                        Text(badge)
                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            .foregroundColor(tabStatusColor)
                                    } else if tab.isDirty {
                                        Circle()
                                            .fill(Color(hex: palette.accent))
                                            .frame(width: 5.5, height: 5.5)
                                    }

                                    Button {
                                        workspace.closeTab(tab.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundColor(Color(hex: palette.gutterForeground))
                                            .frame(width: 16, height: 16)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                            }
                            .background(isSelected ? Color(hex: palette.editorBackground) : Color(hex: palette.sidebarBackground).opacity(0.65))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(isSelected ? Color(hex: palette.accent).opacity(0.45) : (palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10)), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .opacity(isSelected ? 1.0 : 0.76)
                            .id(tab.id)
                            .onTapGesture {
                                workspace.activeTabID = tab.id
                            }
                            .contextMenu {
                                Button {
                                    workspace.togglePinTab(tab.id)
                                } label: {
                                    Label(
                                        tab.isPinned
                                            ? preferences.tr("Bỏ ghim Tab", "Unpin Tab")
                                            : preferences.tr("Ghim Tab bên trái", "Pin Tab"),
                                        systemImage: tab.isPinned ? "pin.slash" : "pin"
                                    )
                                }
                                Button {
                                    workspace.moveTabToFront(tab.id)
                                } label: {
                                    Label(preferences.tr("Đưa sang trái (Đầu danh sách)", "Move Tab to Leftmost"), systemImage: "arrow.left.to.line")
                                }
                                Button {
                                    UIPasteboard.general.string = workspace.relativePath(for: tab.fileURL)
                                } label: {
                                    Label(preferences.tr("Sao chép đường dẫn", "Copy Relative Path"), systemImage: "doc.on.doc")
                                }
                                if workspace.canReopenClosedTab {
                                    Button {
                                        workspace.reopenLastClosedTab()
                                    } label: {
                                        Label(preferences.tr("Mở lại Tab vừa đóng", "Reopen Closed Tab"), systemImage: "arrow.uturn.left.circle")
                                    }
                                }
                                Divider()
                                Button {
                                    workspace.closeTab(tab.id)
                                } label: {
                                    Label(preferences.tr("Đóng Tab này", "Close Tab"), systemImage: "xmark")
                                }
                                Button {
                                    workspace.closeOtherTabs(keeping: tab.id)
                                } label: {
                                    Label(preferences.tr("Đóng các Tab khác", "Close Other Tabs"), systemImage: "xmark.square")
                                }
                                Button(role: .destructive) {
                                    workspace.closeAllTabs()
                                } label: {
                                    Label(preferences.tr("Đóng tất cả Tab", "Close All Tabs"), systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .onChange(of: workspace.activeTabID) { newID in
                    if let newID {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            scrollProxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 35)
        .background(Color(hex: palette.headerBackground).opacity(0.92))
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
        }
    }

    // MARK: - Hidden Bluetooth / Magic Keyboard Shortcuts Responder
    @ViewBuilder
    private var hardwareKeyboardShortcutsHost: some View {
        ZStack {
            Button("") { presentWorkspaceDocumentPicker(.singleFile) }
                .keyboardShortcut("o", modifiers: .command)
            Button("") { saveActiveTabWithCheckpoint() }
                .keyboardShortcut("s", modifiers: .command)
            Button("") { triggerSmartRun() }
                .keyboardShortcut("r", modifiers: .command)
            Button("") { showCommandPalette = true }
                .keyboardShortcut("p", modifiers: .command)
            Button("") { toggleCommentToken += 1 }
                .keyboardShortcut("/", modifiers: .command)
            Button("") { openInlineFindBar() }
                .keyboardShortcut("f", modifiers: .command)
            Button("") {
                if showInlineFindBar {
                    stepFindMatch(forward: true)
                } else if workspace.activeTab != nil {
                    goToLineInput = ""
                    showGoToLineAlert = true
                }
            }
            .keyboardShortcut("g", modifiers: .command)
            Button("") {
                if workspace.activeTab != nil {
                    goToLineInput = ""
                    showGoToLineAlert = true
                }
            }
            .keyboardShortcut("g", modifiers: .control)
            Button("") {
                if let activeID = workspace.activeTabID {
                    workspace.closeTab(activeID)
                }
            }
            .keyboardShortcut("w", modifiers: .command)
            Button("") { workspace.reopenLastClosedTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("") {
                quickNewFileName = ""
                showQuickNewFileAlert = true
            }
            .keyboardShortcut("n", modifiers: .command)
            Button("") { triggerQuickAction(.moveLineUp) }
                .keyboardShortcut(.upArrow, modifiers: .option)
            Button("") { triggerQuickAction(.moveLineDown) }
                .keyboardShortcut(.downArrow, modifiers: .option)
            if showInlineFindBar {
                Button("") {
                    showInlineFindBar = false
                    findMatchRanges = []
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
            Button("") {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showLeftExplorer.toggle()
                }
            }
            .keyboardShortcut("b", modifiers: .command)
            Button("") {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showRightAIPanel.toggle()
                }
            }
            .keyboardShortcut("i", modifiers: .command)
            Button("") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showBottomPanel.toggle()
                }
            }
            .keyboardShortcut("j", modifiers: .command)
            Button("") { formatActiveFile() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("") {
                if workspace.activeTab != nil {
                    showInlineAIEditSheet = true
                }
            }
            .keyboardShortcut("k", modifiers: .command)
            Button("") { cycleOpenTab(step: -1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("") { cycleOpenTab(step: 1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func emptyEditorPlaceholder(palette: IDEColorPalette) -> some View {
        GeometryReader { placeholderGeo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 16) {
                    IDECodeMarkVector(size: 76)
                        .shadow(color: Color.black.opacity(0.28), radius: 12, x: 0, y: 6)

                    VStack(spacing: 8) {
                        Brand3012WordmarkView(
                            height: 28,
                            inkColor: Color(hex: palette.foreground)
                        )

                        Text("NATIVE CODE EDITOR & REMOTE WORKSTATION")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .tracking(1.3)
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }

                    Text(preferences.tr(
                        "Vuốt mép trái: Explorer • Git • SSH SFTP • OpenVSX\nVuốt mép phải: Coding Agent   |   Cmd+P: Command Palette",
                        "Swipe left edge: Explorer • Git • SSH SFTP • OpenVSX\nSwipe right edge: Coding Agent   |   Cmd+P: Command Palette",
                        zh: "左边缘右滑：Explorer • Git • SSH SFTP • OpenVSX\n右边缘左滑：Coding Agent   |   Cmd+P：命令面板",
                        ja: "左端スワイプ：Explorer • Git • SSH SFTP • OpenVSX\n右端スワイプ：Coding Agent   |   Cmd+P：コマンドパレット",
                        ko: "왼쪽 스와이프: Explorer • Git • SSH SFTP • OpenVSX\n오른쪽 스와이프: Coding Agent   |   Cmd+P: 명령 팔레트",
                        ru: "Свайп слева: Explorer • Git • SSH SFTP • OpenVSX\nСвайп справа: Coding Agent   |   Cmd+P: Палитра команд",
                        es: "Deslizar izq.: Explorer • Git • SSH SFTP • OpenVSX\nDeslizar der.: Coding Agent   |   Cmd+P: Paleta de comandos"
                    ))
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                    HStack(spacing: 12) {
                        Button {
                            showLeftExplorer = true
                        } label: {
                            Label(preferences.tr("Mở Sidebar", "Open Sidebar", zh: "打开侧边栏", ja: "サイドバー", ko: "사이드바 열기", ru: "Открыть панель", es: "Abrir barra"), systemImage: "sidebar.left")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(8)
                        }

                        Button {
                            showCommandPalette = true
                        } label: {
                            Label("Command Palette", systemImage: "command")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color(hex: palette.accent))
                                .foregroundColor(.white)
                                .cornerRadius(8)
                        }
                    }

                    VStack(spacing: 9) {
                        Button {
                            presentWorkspaceDocumentPicker(.singleFile)
                        } label: {
                            Label(preferences.tr("Mở File lẻ (File)", "Open Standalone File (File)"), systemImage: "arrow.up.doc")
                                .font(.system(size: 12.5, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color(hex: palette.accent).opacity(0.18))
                                .foregroundColor(Color(hex: palette.accent))
                                .cornerRadius(7)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showOpenFolderHubSheet = true
                            } label: {
                                Label(preferences.tr("Mở Thư mục (Folder)", "Open Folder (Folder)"), systemImage: "folder")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color(hex: palette.currentLineBackground))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .cornerRadius(7)
                            }

                            Button {
                                presentWorkspaceDocumentPicker(.zip)
                            } label: {
                                Label(preferences.tr("Nhập & Giải nén .zip", "Import & Extract .zip"), systemImage: "doc.zipper")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color(hex: palette.currentLineBackground))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .cornerRadius(7)
                            }
                        }

                        HStack(spacing: 10) {
                            Button {
                                showPCSyncSheet = true
                            } label: {
                                Label(preferences.tr("Đồng bộ PC (Wi-Fi / 4G)", "PC Sync (Wi-Fi / 4G)"), systemImage: "desktopcomputer")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color.green.opacity(0.16))
                                    .foregroundColor(.green)
                                    .cornerRadius(7)
                            }

                            Button {
                                showPowerToolsSheet = true
                            } label: {
                                Label(preferences.tr("Công cụ Dev", "Dev Tools"), systemImage: "wrench.and.screwdriver")
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color(hex: palette.currentLineBackground))
                                    .foregroundColor(Color(hex: palette.accent))
                                    .cornerRadius(7)
                            }
                        }

                        Button {
                            githubSheetInitialTab = githubAuth.isSignedIn ? 1 : 0
                            showGitHubSheet = true
                        } label: {
                            Label(
                                githubAuth.activeAccount.map { acc in
                                    preferences.tr("GitHub: @\(acc.login) (Kho Repo)", "GitHub: @\(acc.login) (Repos)")
                                } ?? preferences.tr("Kết nối GitHub & Clone Private Repo", "Connect GitHub & Clone Private Repos"),
                                systemImage: "arrow.triangle.branch"
                            )
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color.purple.opacity(0.18))
                            .foregroundColor(.purple)
                            .cornerRadius(7)
                        }
                    }

                    if workspace.canReopenClosedTab {
                        Button {
                            workspace.reopenLastClosedTab()
                        } label: {
                            Label(preferences.tr("Mở lại Tab vừa đóng (Cmd+Shift+T)", "Reopen Last Closed Tab (Cmd+Shift+T)"), systemImage: "arrow.uturn.left.circle")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(7)
                        }
                    }

                    HStack(spacing: 10) {
                        Menu {
                            ForEach(AppLanguage.allCases) { lang in
                                Button {
                                    preferences.appLanguage = lang
                                } label: {
                                    if preferences.appLanguage == lang {
                                        Label("\(lang.shortBadge) — \(lang.displayName(in: preferences.appLanguage))", systemImage: "checkmark")
                                    } else {
                                        Text("\(lang.shortBadge) — \(lang.displayName(in: preferences.appLanguage))")
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "globe")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("\(preferences.appLanguage.shortBadge) • \(preferences.appLanguage.displayName(in: preferences.appLanguage))")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(7)
                        }

                        Button {
                            showSettingsSheet = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(preferences.tr("Cài đặt & Thông tin", "Settings & Info", zh: "设置与信息", ja: "設定と情報", ko: "설정 및 정보", ru: "Настройки", es: "Ajustes"))
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.accent))
                            .cornerRadius(7)
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 20)
                .frame(minWidth: placeholderGeo.size.width, minHeight: placeholderGeo.size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Intelligence Wiring
    private func applyCompletionCandidate(_ item: CompletionCandidate) {
        intelligence.recordAcceptedCompletion(item.label)
        let nextToken = (completionRequest?.token ?? 0) + 1
        completionRequest = CompletionReplacementRequest(
            token: nextToken,
            range: item.replaceRange,
            replacement: item.insertText,
            cursorOffset: item.cursorOffsetInInsert
        )
        intelligence.clearCompletions()
    }

    private func triggerJumpToLine(_ line: Int) {
        let nextToken = (jumpRequest?.token ?? 0) + 1
        jumpRequest = JumpToLineRequest(token: nextToken, line: line)
    }

    private func triggerSelectRange(_ range: NSRange) {
        let nextToken = (selectRangeRequest?.token ?? 0) + 1
        selectRangeRequest = SelectRangeRequest(token: nextToken, range: range)
    }

    private func triggerQuickAction(_ kind: EditorQuickActionKind) {
        let nextToken = (quickActionRequest?.token ?? 0) + 1
        quickActionRequest = EditorQuickActionRequest(token: nextToken, kind: kind)
    }

    private func cycleOpenTab(step: Int) {
        guard !vaultService.isLocked else { return }
        let tabs = workspace.openTabs
        guard tabs.count > 1 else { return }
        let currentIndex = workspace.activeTabID.flatMap { id in
            tabs.firstIndex(where: { $0.id == id })
        } ?? 0
        let nextIndex = (currentIndex + step + tabs.count) % tabs.count
        workspace.activeTabID = tabs[nextIndex].id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func cursorLineAndColumn(in text: String, location: Int) -> (line: Int, column: Int) {
        let utf16 = text.utf16
        let clamped = max(0, min(location, utf16.count))
        var line = 1
        var col = 1
        var idx = utf16.startIndex
        var remaining = clamped
        while remaining > 0, idx < utf16.endIndex {
            if utf16[idx] == 10 {
                line += 1
                col = 1
            } else {
                col += 1
            }
            idx = utf16.index(after: idx)
            remaining -= 1
        }
        return (line, col)
    }

    private func mergedHighlightedRanges(for tab: OpenTab) -> [HighlightedRange] {
        let docLen = (tab.content as NSString).length
        var ranges = intelligence.makeRunestoneHighlightedRanges(enabled: preferences.enableLiveDiagnostics).filter {
            $0.range.location >= 0 && $0.range.length > 0 && $0.range.upperBound <= docLen
        }
        guard showInlineFindBar, !findMatchRanges.isEmpty else { return ranges }
        for (idx, range) in findMatchRanges.enumerated() {
            guard range.location >= 0, range.length > 0, range.upperBound <= docLen else { continue }
            let isCurrent = (idx == currentFindMatchIndex)
            let color = isCurrent
                ? UIColor.systemOrange.withAlphaComponent(0.48)
                : UIColor.systemYellow.withAlphaComponent(0.22)
            ranges.append(
                HighlightedRange(
                    id: "find_\(idx)_\(range.location)",
                    range: range,
                    color: color,
                    cornerRadius: 3
                )
            )
        }
        return ranges
    }

    private func openInlineFindBar() {
        withAnimation(.easeInOut(duration: 0.16)) {
            showInlineFindBar = true
        }
        if !findQuery.isEmpty {
            recomputeFindMatches(jumpToFirst: true)
        }
    }

    private func recomputeFindMatches(in explicitCode: String? = nil, jumpToFirst: Bool) {
        guard let tab = workspace.activeTab else {
            findMatchRanges = []
            currentFindMatchIndex = 0
            return
        }
        let code = explicitCode ?? tab.content
        guard !findQuery.isEmpty else {
            findMatchRanges = []
            currentFindMatchIndex = 0
            return
        }
        let nsText = code as NSString
        let docLen = nsText.length
        let options: NSString.CompareOptions = findCaseSensitive ? [] : [.caseInsensitive]
        var matches: [NSRange] = []
        var searchLocation = 0
        let maxMatches = 500

        while searchLocation < docLen, matches.count < maxMatches {
            let searchRange = NSRange(location: searchLocation, length: docLen - searchLocation)
            let found = nsText.range(of: findQuery, options: options, range: searchRange)
            guard found.location != NSNotFound, found.length > 0 else { break }
            matches.append(found)
            searchLocation = found.upperBound
        }

        findMatchRanges = matches
        guard !matches.isEmpty else {
            currentFindMatchIndex = 0
            return
        }

        if let minLoc = findAdvanceMinLocation {
            findAdvanceMinLocation = nil
            currentFindMatchIndex = matches.firstIndex(where: { $0.location >= minLoc }) ?? 0
            triggerSelectRange(matches[currentFindMatchIndex])
        } else if jumpToFirst {
            let cursor = tab.selectedRangeLocation
            currentFindMatchIndex = matches.firstIndex(where: { $0.location >= cursor }) ?? 0
            triggerSelectRange(matches[currentFindMatchIndex])
        } else {
            currentFindMatchIndex = max(0, min(currentFindMatchIndex, matches.count - 1))
        }
    }

    private func stepFindMatch(forward: Bool) {
        guard !findQuery.isEmpty else { return }
        if findMatchRanges.isEmpty {
            recomputeFindMatches(jumpToFirst: true)
            return
        }
        let count = findMatchRanges.count
        if forward {
            currentFindMatchIndex = (currentFindMatchIndex + 1) % count
        } else {
            currentFindMatchIndex = (currentFindMatchIndex - 1 + count) % count
        }
        triggerSelectRange(findMatchRanges[currentFindMatchIndex])
    }

    private func replaceCurrentFindMatch() {
        guard !findMatchRanges.isEmpty,
              let tab = workspace.activeTab,
              currentFindMatchIndex >= 0,
              currentFindMatchIndex < findMatchRanges.count else { return }
        let targetRange = findMatchRanges[currentFindMatchIndex]
        let docLen = (tab.content as NSString).length
        guard targetRange.location >= 0, targetRange.upperBound <= docLen else {
            recomputeFindMatches(jumpToFirst: false)
            return
        }
        findAdvanceMinLocation = targetRange.location + (replaceQuery as NSString).length
        let nextToken = (completionRequest?.token ?? 0) + 1
        completionRequest = CompletionReplacementRequest(
            token: nextToken,
            range: targetRange,
            replacement: replaceQuery,
            cursorOffset: (replaceQuery as NSString).length
        )
    }

    private func replaceAllFindMatches() {
        guard !findQuery.isEmpty, let tab = workspace.activeTab else { return }
        findAdvanceMinLocation = nil
        let nsText = tab.content as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let options: NSString.CompareOptions = findCaseSensitive ? [] : [.caseInsensitive]
        let updated = nsText.replacingOccurrences(of: findQuery, with: replaceQuery, options: options, range: fullRange)
        guard updated != tab.content else { return }
        let nextToken = (completionRequest?.token ?? 0) + 1
        completionRequest = CompletionReplacementRequest(
            token: nextToken,
            range: fullRange,
            replacement: updated,
            cursorOffset: min((updated as NSString).length, tab.selectedRangeLocation)
        )
        findMatchRanges = []
        currentFindMatchIndex = 0
    }

    private func refreshIntelligenceForActiveTab() {
        guard let active = workspace.activeTab else {
            intelligence.diagnostics = []
            intelligence.symbols = []
            intelligence.activeBreadcrumbSymbol = nil
            return
        }
        intelligence.scheduleAnalysis(
            code: active.content,
            language: active.language,
            fileName: active.title,
            cursorLocation: active.selectedRangeLocation,
            diagnosticsEnabled: preferences.enableLiveDiagnostics,
            sshService: sshService
        )
    }

    private func scheduleDebouncedSaveSideEffects(fileURL: URL, content: String) {
        pendingSavedTabs[fileURL.standardizedFileURL] = content
        pendingSaveSideEffectTask?.cancel()
        let delayNs: UInt64 = 550_000_000
        pendingSaveSideEffectTask = Task { @MainActor () -> Void in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            flushPendingSaveSideEffects()
        }
    }

    private func flushPendingSaveSideEffects() {
        pendingSaveSideEffectTask?.cancel()
        pendingSaveSideEffectTask = nil
        let batch = pendingSavedTabs
        guard !batch.isEmpty else { return }
        pendingSavedTabs.removeAll()
        for (url, content) in batch {
            sshService.syncSavedLocalMirrorIfNeeded(localURL: url, content: content)
            if let active = workspace.activeTab, active.fileURL.standardizedFileURL == url {
                intelligence.scheduleAnalysis(
                    code: content,
                    language: active.language,
                    fileName: active.title,
                    cursorLocation: active.selectedRangeLocation,
                    diagnosticsEnabled: preferences.enableLiveDiagnostics,
                    sshService: sshService
                )
            }
        }
        liveServer.notifyFileChanged()
        Task { @MainActor () -> Void in
            await gitService.refreshStatus(workspaceRoot: workspace.rootURL, sshService: sshService)
        }
    }

    private func applyFormatOnSaveIfEnabled() {
        guard preferences.formatOnSave, let active = workspace.activeTab, !active.isReadOnlyLargeFile else { return }
        let tabID = active.id
        let original = active.content
        let formatted = CodeFormatterService.formatOfflineSynchronously(
            original,
            language: active.language,
            tabWidth: preferences.tabWidth
        )
        if formatted != original {
            let docLen = (original as NSString).length
            let nextToken = (completionRequest?.token ?? 0) + 1
            completionRequest = CompletionReplacementRequest(
                token: nextToken,
                range: NSRange(location: 0, length: docLen),
                replacement: formatted,
                cursorOffset: min(active.selectedRangeLocation, (formatted as NSString).length)
            )
            workspace.updateActiveContent(formatted, autoSave: true)
        }
        if sshService.isConnected {
            let lang = active.language
            let width = preferences.tabWidth
            let baselineText = formatted
            Task { @MainActor () -> Void in
                let remoteFormatted = await CodeFormatterService.format(
                    baselineText,
                    language: lang,
                    tabWidth: width,
                    sshService: sshService
                )
                guard let current = workspace.activeTab,
                      current.id == tabID,
                      current.content == baselineText,
                      remoteFormatted != baselineText else { return }
                let docLen = (current.content as NSString).length
                let nextToken = (completionRequest?.token ?? 0) + 1
                completionRequest = CompletionReplacementRequest(
                    token: nextToken,
                    range: NSRange(location: 0, length: docLen),
                    replacement: remoteFormatted,
                    cursorOffset: min(current.selectedRangeLocation, (remoteFormatted as NSString).length)
                )
                workspace.updateActiveContent(remoteFormatted, autoSave: true)
            }
        }
    }

    private func saveActiveTabWithCheckpoint() {
        flushPendingSaveSideEffects()
        applyFormatOnSaveIfEnabled()
        guard workspace.saveActiveTab() else { return }
        flushPendingSaveSideEffects()
        if let active = workspace.activeTab {
            timelineService.recordSnapshot(for: active.fileURL, content: active.content, label: "Saved")
        }
        refreshIntelligenceForActiveTab()
    }

    private func exportWorkspaceAsZipAndShare() {
        flushPendingSaveSideEffects()
        guard workspace.saveAllTabs() else { return }
        if let zipURL = timelineService.exportProjectZip(
            workspaceRoot: workspace.rootURL,
            preferredArchiveName: workspace.workspaceDisplayName
        ) {
            NativeDocumentPickerPresenter.shared.presentShareSheet(for: zipURL)
        }
    }

    private func presentWorkspaceDocumentPicker(_ mode: WorkspaceDocumentPickerMode, delay: TimeInterval = 0.08) {
        guard !vaultService.isLocked else { return }
        if mode == .folder {
            showOpenFolderHubSheet = true
            return
        }
        NativeDocumentPickerPresenter.shared.presentResourcePicker(
            mode: mode,
            initialDelay: delay
        ) { resources in
            guard !vaultService.isLocked, !resources.isEmpty else { return }
            switch mode {
            case .singleFile:
                workspace.openExternalSingleFiles(from: resources)
                liveServer.updateRootDirectory(workspace.rootURL)
            case .folder:
                let first = resources[0]
                workspace.switchWorkspaceFolder(to: first.url, hasSecurityScope: first.hasSecurityScope)
                liveServer.updateRootDirectory(workspace.rootURL)
            case .zip:
                let first = resources[0]
                if workspace.importAndOpenZip(from: first.url, hasSecurityScope: first.hasSecurityScope) {
                    liveServer.updateRootDirectory(workspace.rootURL)
                }
            case .themeJSON, .folderFilesCopy:
                break
            }
        }
    }

    private func currentDiagnosticsSummary() -> String {
        intelligence.diagnostics.prefix(20).map {
            "Line \($0.line) [\($0.severity == .error ? "ERROR" : "WARN")]: \($0.message)"
        }.joined(separator: "\n")
    }

    private func currentGitDiffSummary() -> String {
        gitService.changedFiles.prefix(20).map {
            "\($0.statusBadge) \($0.relativePath) (+\($0.addedLines)/-\($0.removedLines))"
        }.joined(separator: "\n")
    }

    private func agentExistingFileReader(_ relPath: String) -> String? {
        guard WorkspaceManager.isSafeRelativeSyncPath(relPath),
              !AgentContextSecretGuard.isSensitivePath(relPath) else { return nil }
        let clean = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let url = workspace.rootURL.appendingPathComponent(clean)
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let targetCanon = WorkspaceManager.canonicalPath(url)
        guard targetCanon.hasPrefix(rootCanon + "/") else { return nil }
        if let tab = workspace.openTabs.first(where: { $0.fileURL.standardizedFileURL == url.standardizedFileURL }) {
            return tab.isReadOnlyLargeFile ? nil : tab.content
        }
        return TextFileTransaction.readSnapshot(at: url, maxBytes: 256 * 1024)
    }

    private func dispatchFixWithAIPrompt(_ rawPrompt: String) {
        guard !vaultService.isLocked else { return }
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isFullScreenZenMode = false
            showRightAIPanel = true
        }
        guard !prompt.isEmpty else { return }
        aiService.activeChatMode = .agent
        if onDeviceAgent.isRunning || aiService.isThinking {
            aiService.enqueuePrompt(prompt, mode: .agent)
            return
        }
        if aiService.activeProfile?.format == .codexAccount {
            let active = workspace.activeTab
            let relPath = active.map { workspace.relativePath(for: $0.fileURL) }
            let diags = currentDiagnosticsSummary()
            let gitDiff = currentGitDiffSummary()
            let generationRoot = workspace.rootURL
            let rootPath = WorkspaceManager.canonicalPath(generationRoot)
            let memoryCtx = projectAgent.memory.context(maxCharacters: 10_000)
            let isSafeToShare: Bool = {
                guard let active, let relPath else { return false }
                return !active.isReadOnlyLargeFile && !AgentContextSecretGuard.isSensitivePath(relPath)
            }()
            let safeActiveContent: String? = isSafeToShare ? active?.content : nil
            let snippet: String? = isSafeToShare ? workspace.selectedSnippetInActiveTab() : nil
            let tree = workspace.workspaceSummaryTree()
            let consoleOut = runner.consoleOutput
            Task {
                await projectAgent.activate(generationRoot)
                guard workspace.rootURL == generationRoot else { return }
                await aiService.sendPrompt(
                    userPrompt: prompt,
                    workspaceTree: tree,
                    activeFilePath: relPath,
                    activeFileContent: safeActiveContent,
                    selectedSnippet: snippet,
                    lastConsoleOutput: consoleOut,
                    diagnosticsSummary: diags,
                    gitDiffSummary: gitDiff,
                    workspaceRootPath: rootPath,
                    projectMemoryContext: memoryCtx,
                    existingFileReader: { rel in
                        agentExistingFileReader(rel)
                    }
                )
            }
        } else {
            onDeviceAgent.runUnifiedTurn(
                userPrompt: prompt,
                mode: .agent,
                attachedImages: [],
                aiService: aiService,
                workspace: workspace,
                runner: runner,
                projectAgent: projectAgent,
                sshService: sshService,
                gitService: gitService,
                intelligence: intelligence,
                theosService: theosService,
                lastConsoleOutput: runner.consoleOutput,
                diagnosticsSummary: currentDiagnosticsSummary()
            )
        }
    }

    private func fixDiagnosticWithAgent(_ diag: EditorDiagnostic) {
        guard let active = workspace.activeTab else { return }
        let relPath = workspace.relativePath(for: active.fileURL)
        let prompt = "/fix Hãy sửa lỗi sau tại dòng \(diag.line) trong file \(relPath): \"\(diag.message)\". Đề xuất bản sửa bằng <file_patch> hoặc <file_edit>."
        dispatchFixWithAIPrompt(prompt)
    }

    private func fixRawErrorWithAgent(_ rawError: String) {
        let active = workspace.activeTab
        let relPath = active.map { workspace.relativePath(for: $0.fileURL) }
        let targetNote = relPath.map { "File hiện tại: \($0)\n" } ?? ""
        let prompt = "/fix \(targetNote)Hãy phân tích lỗi bên dưới, tìm nguyên nhân gốc rễ và sửa hoàn chỉnh bằng <file_patch> hoặc <file_edit>:\n```\n\(rawError)\n```"
        dispatchFixWithAIPrompt(prompt)
    }

    private func runSelectionAIAction(slashCommand: String, instruction: String) {
        guard !vaultService.isLocked else { return }
        guard let active = workspace.activeTab else { return }
        let relPath = workspace.relativePath(for: active.fileURL)
        let isSafeToShare = !active.isReadOnlyLargeFile && !AgentContextSecretGuard.isSensitivePath(relPath)
        let safeActiveContent: String? = isSafeToShare ? active.content : nil
        let snippet: String? = isSafeToShare ? workspace.selectedSnippetInActiveTab() : nil
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isFullScreenZenMode = false
            showRightAIPanel = true
        }
        let prompt = "\(slashCommand) @selection (trong \(relPath))\n\(instruction)"
        if aiService.isThinking || onDeviceAgent.isRunning {
            aiService.enqueuePrompt(prompt)
            return
        }
        let diags = currentDiagnosticsSummary()
        let gitDiff = currentGitDiffSummary()
        let rootPath = WorkspaceManager.canonicalPath(workspace.rootURL)
        let memoryCtx = projectAgent.memory.context(maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000)
        Task {
            await aiService.sendPrompt(
                userPrompt: prompt,
                workspaceTree: workspace.workspaceSummaryTree(),
                activeFilePath: relPath,
                activeFileContent: safeActiveContent,
                selectedSnippet: snippet,
                lastConsoleOutput: runner.consoleOutput,
                diagnosticsSummary: diags,
                gitDiffSummary: gitDiff,
                workspaceRootPath: rootPath,
                projectMemoryContext: memoryCtx,
                existingFileReader: { rel in
                    agentExistingFileReader(rel)
                }
            )
        }
    }

    private func isTheosBuildContext(activeTab: OpenTab) -> Bool {
        // Scripts and preview documents must not trigger a project build just because
        // a Theos Makefile exists in a parent directory.
        guard SmartRunRouting.usesTheos(entry: activeTab.fileURL.path, projectIsTheos: true) else { return false }
        let ext = activeTab.fileURL.pathExtension.lowercased()
        if ["x", "xm", "xi", "xmi"].contains(ext) { return true }
        return SmartRunRouting.usesTheos(entry: activeTab.fileURL.path, projectIsTheos:
            theosService.resolveTheosProjectRoot(activeFileURL: activeTab.fileURL, workspaceRoot: workspace.rootURL) != nil)
    }

    private func isXtoolBuildContext(activeTab: OpenTab) -> Bool {
        let lowerName = activeTab.fileURL.lastPathComponent.lowercased()
        if lowerName == "xtool.yml" {
            return true
        }
        if lowerName == "package.swift" && xtoolService.isXtoolWorkspace(workspace.rootURL) {
            return true
        }
        return activeTab.language == .swift && xtoolService.isXtoolWorkspace(workspace.rootURL)
    }

    private func triggerSmartRun() {
        guard !workspace.isApplyingAgentCheckpoint else { return }
        if runner.canStopExecution { runner.stopExecution(); return }
        guard !runner.isRunning else {
            bottomTab = .output
            withAnimation { showBottomPanel = true }
            return
        }
        flushPendingSaveSideEffects()
        applyFormatOnSaveIfEnabled()
        guard workspace.saveActiveTab() else { return }
        flushPendingSaveSideEffects()
        guard let active = workspace.activeTab else { return }

        if isTheosBuildContext(activeTab: active) {
            if (theosService.buildMode == .directVPSTerminal || theosService.buildMode == .privateSSHVPS) && !sshService.isConnected {
                showSSHQuickSheet = true
                return
            }
            if theosService.buildMode == .communityServer && !theosService.hasAcceptedPrivacyConsent {
                showTheosBuilderSheet = true
                return
            }
            let targetTheosRoot = theosService.resolveTheosProjectRoot(
                activeFileURL: active.fileURL,
                workspaceRoot: workspace.rootURL
            ) ?? workspace.rootURL
            guard workspace.saveAllTabs() else { return }
            bottomTab = (theosService.buildMode == .directVPSTerminal) ? .terminal : .output
            withAnimation { showBottomPanel = true }
            theosService.startBuild(
                workspaceRoot: targetTheosRoot,
                sshService: sshService,
                runner: runner,
                workspace: workspace,
                onWorkspaceChanged: { [weak workspace] in
                    workspace?.reloadTree()
                }
            )
            return
        }

        if isXtoolBuildContext(activeTab: active) {
            if xtoolService.buildMode == .privateSSHVPS && !sshService.isConnected {
                showXtoolBuilderSheet = true
                return
            }
            guard workspace.saveAllTabs() else { return }
            bottomTab = .output
            withAnimation { showBottomPanel = true }
            xtoolService.startBuild(
                workspaceRoot: workspace.rootURL,
                sshService: sshService,
                runner: runner,
                onWorkspaceChanged: { [weak workspace] in
                    workspace?.reloadTree()
                }
            )
            return
        }

        if active.language == .markdown {
            markdownMode = (markdownMode == .preview) ? .editor : .preview
            return
        }

        if active.language == .html || active.language == .css || active.language == .scss {
            if !liveServer.isRunning {
                // Split Preview runs in-app; keep-alive activates lazily on Safari/Share
                liveServer.start(serving: workspace.rootURL, keepAliveInBackground: false)
            } else {
                liveServer.notifyFileChanged()
            }
            bottomTab = .livePreview
            withAnimation { showBottomPanel = true }
        } else {
            bottomTab = .output
            withAnimation { showBottomPanel = true }
            guard workspace.saveAllTabs() else { return }
            let runRoot = workspace.rootURL
            let runEntry = workspace.relativePath(for: active.fileURL)
            Task { @MainActor () -> Void in
                guard workspace.rootURL == runRoot else { return }
                await runner.runCode(code: active.content, language: active.language, fileName: active.title, sshService: sshService,
                                     projectRoot: runRoot, entryPath: runEntry)
            }
        }
    }

    private func formatActiveFile() {
        guard let active = workspace.activeTab else { return }
        let tabID = active.id
        let originalContent = active.content
        let lang = active.language
        let width = preferences.tabWidth
        Task { @MainActor () -> Void in
            let formatted = await CodeFormatterService.format(
                originalContent,
                language: lang,
                tabWidth: width,
                sshService: sshService
            )
            guard let current = workspace.activeTab,
                  current.id == tabID,
                  current.content == originalContent,
                  formatted != originalContent else { return }
            let docLen = (originalContent as NSString).length
            let nextToken = (completionRequest?.token ?? 0) + 1
            completionRequest = CompletionReplacementRequest(
                token: nextToken,
                range: NSRange(location: 0, length: docLen),
                replacement: formatted,
                cursorOffset: min(current.selectedRangeLocation, (formatted as NSString).length)
            )
            refreshIntelligenceForActiveTab()
        }
    }

    private func checkSyntaxAndLSPDiagnostics() {
        guard let active = workspace.activeTab else { return }
        bottomTab = .problems
        withAnimation { showBottomPanel = true }
        intelligence.scheduleAnalysis(
            code: active.content,
            language: active.language,
            fileName: active.title,
            cursorLocation: active.selectedRangeLocation,
            diagnosticsEnabled: true,
            sshService: sshService
        )
    }

    private func insertTextIntoActiveTab(_ snippet: String) {
        guard let active = workspace.activeTab, !active.isReadOnlyLargeFile else { return }
        if active.language == .markdown && markdownMode == .preview {
            markdownMode = .editor
        }
        let ns = active.content as NSString
        let loc = min(max(0, active.selectedRangeLocation), ns.length)
        let len = min(max(0, active.selectedRangeLength), ns.length - loc)
        let nextToken = (completionRequest?.token ?? 0) + 1
        completionRequest = CompletionReplacementRequest(
            token: nextToken,
            range: NSRange(location: loc, length: len),
            replacement: snippet,
            cursorOffset: (snippet as NSString).length
        )
        refreshIntelligenceForActiveTab()
    }

    private func insertAICodeAtCursor(_ code: String) {
        guard !vaultService.isLocked, !code.isEmpty else { return }
        dismissInlineGhostSuggestion()
        insertTextIntoActiveTab(code)
    }

    private func dismissInlineGhostSuggestion() {
        ghostCompletionRunID &+= 1
        ghostCompletionTask?.cancel()
        ghostCompletionTask = nil
        if inlineGhostSuggestion != nil {
            inlineGhostSuggestion = nil
        }
    }

    private var isAIPanelObscuringEditor: Bool {
        guard showRightAIPanel else { return false }
        if !isWideWorkspaceLayout {
            return true
        }
        return !isFullScreenZenMode && isAIChatFullScreenOnPad
    }

    private func scheduleInlineGhostCompletion(
        for tabID: URL,
        text: String,
        cursorRange: NSRange,
        fileName: String,
        language: CodeLanguage
    ) {
        ghostCompletionRunID &+= 1
        let runID = ghostCompletionRunID
        ghostCompletionTask?.cancel()
        ghostCompletionTask = nil
        if inlineGhostSuggestion != nil {
            inlineGhostSuggestion = nil
        }

        guard preferences.enableInlineGhostText,
              !vaultService.isLocked,
              !isAIPanelObscuringEditor,
              cursorRange.length == 0,
              !text.isEmpty,
              text.utf8.count <= 256 * 1024 else {
            return
        }

        if let active = workspace.activeTab, active.id == tabID {
            let relPath = workspace.relativePath(for: active.fileURL)
            guard !active.isReadOnlyLargeFile,
                  !AgentContextSecretGuard.isSensitivePath(relPath),
                  !AgentContextSecretGuard.isSensitivePath(fileName) else {
                return
            }
        }

        let cursorOffset = cursorRange.location
        let languageName = language.rawValue

        ghostCompletionTask = Task { @MainActor () -> Void in
            defer {
                if ghostCompletionRunID == runID {
                    ghostCompletionTask = nil
                }
            }
            try? await Task.sleep(nanoseconds: 480_000_000)
            guard !Task.isCancelled,
                  ghostCompletionRunID == runID,
                  preferences.enableInlineGhostText,
                  !vaultService.isLocked,
                  !isAIPanelObscuringEditor,
                  let currentTab = workspace.activeTab,
                  currentTab.id == tabID,
                  !currentTab.isReadOnlyLargeFile,
                  currentTab.selectedRangeLength == 0,
                  currentTab.selectedRangeLocation == cursorOffset,
                  currentTab.content == text else {
                return
            }

            let suggestion = await aiService.requestInlineGhostCompletion(
                fullText: text,
                cursorUTF16Offset: cursorOffset,
                fileName: fileName,
                language: languageName
            )

            guard !Task.isCancelled,
                  ghostCompletionRunID == runID,
                  preferences.enableInlineGhostText,
                  !vaultService.isLocked,
                  !isAIPanelObscuringEditor,
                  let latestTab = workspace.activeTab,
                  latestTab.id == tabID,
                  !latestTab.isReadOnlyLargeFile,
                  latestTab.selectedRangeLength == 0,
                  latestTab.selectedRangeLocation == cursorOffset,
                  latestTab.content == text,
                  let suggestion,
                  !suggestion.isEmpty else {
                return
            }
            inlineGhostSuggestion = suggestion
        }
    }

    private func acceptInlineGhostSuggestion() {
        guard let suggestion = inlineGhostSuggestion,
              !suggestion.isEmpty,
              !vaultService.isLocked,
              let active = workspace.activeTab,
              !active.isReadOnlyLargeFile,
              !workspace.isApplyingAgentCheckpoint else {
            dismissInlineGhostSuggestion()
            return
        }
        dismissInlineGhostSuggestion()
        intelligence.clearCompletions()
        let ns = active.content as NSString
        let loc = min(max(0, active.selectedRangeLocation), ns.length)
        let len = min(max(0, active.selectedRangeLength), ns.length - loc)
        let insertionLength = (suggestion as NSString).length
        let nextToken = (completionRequest?.token ?? 0) + 1
        completionRequest = CompletionReplacementRequest(
            token: nextToken,
            range: NSRange(location: loc, length: len),
            replacement: suggestion,
            cursorOffset: insertionLength
        )
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func applyMergeConflictResolution(_ resolvedText: String, for tab: OpenTab) {
        showMergeConflictSheet = false
        guard !vaultService.isLocked,
              !tab.isReadOnlyLargeFile,
              !tab.requiresDiskReview,
              !workspace.isApplyingAgentCheckpoint else {
            return
        }

        let targetTabID = tab.id
        let targetURL = tab.fileURL
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)

        if let rel = workspace.relativePathIfInsideRoot(targetURL),
           AgentFilePatchEngine.isSafeRelativePath(rel),
           !AgentContextSecretGuard.isSensitivePath(rel),
           !hasSymlinkInRelativeChain(rel, under: workspace.rootURL),
           isRegularNonSymlinkFilePath(targetURL.path) {
            Task { @MainActor () -> Void in
                if workspace.saveAllTabs(),
                   let diskBefore = try? ProjectFileAccess.text(at: targetURL) {
                    do {
                        let change = ProjectFileChange(path: rel, before: diskBefore, after: resolvedText)
                        try await projectAgent.applyVPSChanges(
                            [change],
                            label: "3-Way Merge: \(rel)",
                            workspace: workspace
                        )
                        guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else { return }
                        timelineService.recordSnapshot(for: targetURL, content: resolvedText, label: "3-Way Merge")
                        refreshIntelligenceForActiveTab()
                        scheduleStickyScopeUpdate(immediate: true)
                        return
                    } catch {
                        // Fall through to in-editor replacement if checkpoint preconditions changed
                    }
                }
                guard workspace.activeTabID == targetTabID else { return }
                applyExternalActiveTabContentReplacement(resolvedText)
                timelineService.recordSnapshot(for: targetURL, content: resolvedText, label: "3-Way Merge")
            }
            return
        }

        guard workspace.activeTabID == targetTabID else { return }
        applyExternalActiveTabContentReplacement(resolvedText)
        timelineService.recordSnapshot(for: targetURL, content: resolvedText, label: "3-Way Merge")
    }

    private func askAIToResolveMergeConflict(fileName: String, block: GitMergeConflictBlock) {
        guard !AgentContextSecretGuard.isSensitivePath(fileName) else { return }
        showMergeConflictSheet = false
        activeV7StudioSheet = nil
        let baseSection: String
        if let baseContent = block.baseContent {
            baseSection = """
            Base (\(block.baseLabel ?? "base")):
            ```
            \(baseContent)
            ```
            """
        } else {
            baseSection = ""
        }
        let prompt = """
        Resolve the Git merge conflict in `\(fileName)` (Conflict #\(block.index + 1), lines \(block.startLine)-\(block.endLine)).
        Current (\(block.currentLabel.isEmpty ? "HEAD" : block.currentLabel)):
        ```
        \(block.currentContent)
        ```
        \(baseSection)
        Incoming (\(block.incomingLabel.isEmpty ? "incoming" : block.incomingLabel)):
        ```
        \(block.incomingContent)
        ```
        Propose the cleanly merged code for this file using <file_patch> or <file_edit>.
        """
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            guard !vaultService.isLocked else { return }
            dispatchFixWithAIPrompt(prompt)
        }
    }

    private func buildPaletteCommands() -> [(title: String, icon: String, action: () -> Void)] {
        [
            (preferences.tr("Chạy File hiện tại (Cmd+R)", "Run Active File (Cmd+R)"), "play.fill", { triggerSmartRun() }),
            (preferences.tr("Lưu File & Tạo Mốc Lịch Sử (Cmd+S)", "Save File & Record Snapshot (Cmd+S)"), "externaldrive.badge.checkmark", { saveActiveTabWithCheckpoint() }),
            (preferences.tr("Đi tới Symbol Outline trong File", "Go to Symbol Outline in File"), "list.bullet.indent", {
                if workspace.activeTab != nil { showSymbolOutlineSheet = true }
            }),
            (preferences.tr("Tìm kiếm & Thay thế trong File (Cmd+F)", "Find & Replace in File (Cmd+F)"), "magnifyingglass", { openInlineFindBar() }),
            (preferences.tr("Đi tới dòng (Go to Line) (Ctrl+G)", "Go to Line (Ctrl+G)"), "arrow.right.to.line", {
                if workspace.activeTab != nil {
                    goToLineInput = ""
                    showGoToLineAlert = true
                }
            }),
            (preferences.tr("Mở lại Tab vừa đóng (Cmd+Shift+T)", "Reopen Closed Tab (Cmd+Shift+T)"), "arrow.uturn.left.circle", { workspace.reopenLastClosedTab() }),
            (preferences.tr("Ghim / Bỏ ghim Tab đang mở", "Pin / Unpin Active Tab"), "pin", {
                if let activeID = workspace.activeTabID {
                    workspace.togglePinTab(activeID)
                }
            }),
            (preferences.tr("Đẩy dòng hiện tại lên trên (Alt+↑)", "Move Current Line Up (Alt+↑)"), "arrow.up.to.line", { triggerQuickAction(.moveLineUp) }),
            (preferences.tr("Đẩy dòng hiện tại xuống dưới (Alt+↓)", "Move Current Line Down (Alt+↓)"), "arrow.down.to.line", { triggerQuickAction(.moveLineDown) }),
            (preferences.tr("Mở Lịch sử Phiên bản File (Timeline)", "Open File Version Timeline (Restore Snapshot)"), "clock.arrow.circlepath", {
                if workspace.activeTab != nil { showTimelineSheet = true }
            }),
            (preferences.tr("SnapCode: Xem trước & Chụp ảnh Code đẹp (PNG @3x)", "SnapCode: Preview & Export Code Screenshot (PNG @3x)"), "camera.viewfinder", {
                if workspace.activeTab != nil { showCodeSnapSheet = true }
            }),
            (preferences.tr("Sửa nhanh AI tại chỗ (Cmd+K Inline Edit)", "Inline AI Edit (Cmd+K)"), "square.and.pencil", {
                if workspace.activeTab != nil { showInlineAIEditSheet = true }
            }),
            (preferences.tr("iPhone Server Kiosk & Webhook Inspector (/__webhook/*)", "iPhone Server Kiosk & Webhook Inspector (/__webhook/*)"), "server.rack", {
                showServerKioskSheet = true
            }),
            (preferences.tr("AI Model Arena — So sánh 2 Model trực tiếp", "AI Model Arena — Side-by-Side Comparison"), "square.split.2x1", {
                showAIArenaSheet = true
            }),
            (preferences.tr("Skill Hub — Thư viện & .3012/skills/*.md", "Skill Hub — Curated & Workspace Skills"), "square.stack.3d.up", {
                showSkillHubSheet = true
            }),
            (preferences.tr("Giải quyết xung đột Git Merge (3-Way)", "Resolve Git Merge Conflicts (3-Way)"), "arrow.triangle.merge", {
                if workspace.activeTab != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
                        guard !vaultService.isLocked, workspace.activeTab != nil else { return }
                        showMergeConflictSheet = true
                    }
                }
            }),
            (preferences.tr("GitHub Pull Requests & Issues (Review / Merge)", "GitHub Pull Requests & Issues (Review / Merge)"), "arrow.triangle.pull", {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard !vaultService.isLocked else { return }
                    githubSheetInitialTab = 4
                    showGitHubSheet = true
                }
            }),
            (preferences.tr("Chế độ Toàn Màn Hình (Full-Screen Zen)", "Toggle Full-Screen Zen Mode"), "arrow.up.left.and.arrow.down.right", {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isFullScreenZenMode.toggle()
                }
            }),
            (preferences.tr("Bật/tắt Chú thích dòng (Cmd+/)", "Toggle Line Comment (Cmd+/)"), "number", { toggleCommentToken += 1 }),
            (preferences.tr("Bật/tắt Gợi ý Code thông minh", "Toggle Live Code Autocomplete") + " (\(preferences.enableCodeCompletion ? "ON" : "OFF"))", "text.cursor", {
                preferences.enableCodeCompletion.toggle()
            }),
            (preferences.tr("Bật/tắt Báo lỗi trực tiếp", "Toggle Inline Error Highlighting") + " (\(preferences.enableLiveDiagnostics ? "ON" : "OFF"))", "exclamationmark.triangle", {
                preferences.enableLiveDiagnostics.toggle()
            }),
            (preferences.tr("Mở Theme Studio (Tự chỉnh màu Code & App)", "Open Theme Studio (Customize Code & App Colors)"), "paintpalette", {
                showThemeStudioDirect = true
            }),
            (preferences.tr("Chọn Ngôn ngữ Code (64 Ngôn ngữ / Auto)", "Select Code Language Mode (64 Languages / Auto-Detect)"), "chevron.left.forwardslash.chevron.right", {
                if workspace.activeTab != nil { showLanguagePickerSheet = true }
            }),
            (preferences.tr("Format Document theo Ngôn ngữ (Cmd+Shift+F)", "Format Document by Language (Cmd+Shift+F)"), "text.alignleft", { formatActiveFile() }),
            (preferences.tr("Bật/tắt Tự động Format khi Lưu & Chạy", "Toggle Auto-Format on Save & Run") + " (\(preferences.formatOnSave ? "ON" : "OFF"))", "arrow.triangle.2.circlepath", {
                preferences.formatOnSave.toggle()
            }),
            (preferences.tr("Xem Problems & Báo lỗi trực tiếp", "Show Problems & Inline Diagnostics"), "checklist", { checkSyntaxAndLSPDiagnostics() }),
            (preferences.tr("Trung tâm Kết nối (VPS / GitHub / PC Sync / AI / Live)", "Connections Hub (VPS / GitHub / PC Sync / AI / Live)"), "dot.radiowaves.left.and.right", { showConnectionsHubSheet = true }),
            (preferences.tr("GitHub Actions & Releases (CI)", "GitHub Actions & Releases (CI)"), "gearshape.2", {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard !vaultService.isLocked else { return }
                    githubSheetInitialTab = 3
                    showGitHubSheet = true
                }
            }),
            (preferences.tr("Chạy Bot Telegram & Tác vụ JS Cục bộ (Trên Máy)", "Local On-Device JS Jobs & Telegram Bot Runner"), "waveform.path.ecg", { showDaemonManagerSheet = true }),
            (preferences.tr("Tạo & Build Theos Tweak / Mod Menu (.deb / .dylib)", "Build Theos Tweak / Mod Menu (.deb / .dylib)"), "hammer.fill", { showTheosBuilderSheet = true }),
            (preferences.tr("xtool Studio — Build SwiftUI .ipa & Nhúng .dylib", "xtool Studio — Build SwiftUI .ipa & Inject .dylib"), "cube.transparent.fill", { showXtoolBuilderSheet = true }),
            (preferences.tr("Mở File lẻ trên máy (File)... (Cmd+O)", "Open File on Device (File)... (Cmd+O)"), "arrow.up.doc", {
                presentWorkspaceDocumentPicker(.singleFile, delay: 0.35)
            }),
            (preferences.tr("Mở Thư mục trên máy (Folder)...", "Open Folder on Device (Folder)..."), "folder.badge.plus", {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard !vaultService.isLocked else { return }
                    showOpenFolderHubSheet = true
                }
            }),
            (preferences.tr("Nhập & Tự giải nén File .zip...", "Import & Auto-Extract .zip Archive..."), "doc.zipper", {
                presentWorkspaceDocumentPicker(.zip, delay: 0.35)
            }),
            (preferences.tr("Đồng bộ 2 chiều PC <-> Mobile (Wi-Fi / 4G)", "2-Way PC <-> Mobile Sync (Wi-Fi / 4G)"), "desktopcomputer", {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard !vaultService.isLocked else { return }
                    showPCSyncSheet = true
                }
            }),
            (preferences.tr("GitHub: Tài khoản, Clone Private Repo & Publish", "GitHub: Account, Clone Private Repo & Publish"), "arrow.triangle.branch", {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard !vaultService.isLocked else { return }
                    githubSheetInitialTab = githubAuth.isSignedIn ? 1 : 0
                    showGitHubSheet = true
                }
            }),
            (preferences.tr("Chia sẻ Link Live Preview (:\(liveServer.port))", "Share Live Preview Link (:\(liveServer.port))"), "dot.radiowaves.left.and.right", {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard !vaultService.isLocked else { return }
                    if !liveServer.isRunning {
                        liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
                    } else if preferences.keepServerInBackground {
                        liveServer.updateBackgroundKeepAlive(enabled: true)
                    }
                    liveServer.refreshLANAddress()
                    showLiveShareSheet = true
                }
            }),
            (preferences.tr("Bộ Công Cụ Dev (CP Judge / API / .env / Color)", "Developer Power Tools (CP Judge / API / .env / Color)"), "wrench.and.screwdriver.fill", {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard !vaultService.isLocked else { return }
                    showPowerToolsSheet = true
                }
            }),
            (preferences.tr("Xuất Dự án ra File .zip", "Export Project Workspace as .zip"), "square.and.arrow.up", { exportWorkspaceAsZipAndShare() }),
            (preferences.tr("Mở Live Server localhost:\(liveServer.port) trên Safari", "Open Live Server localhost:\(liveServer.port) in Safari"), "safari", {
                if !liveServer.isRunning {
                    liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
                } else if preferences.keepServerInBackground {
                    liveServer.updateBackgroundKeepAlive(enabled: true)
                }
                liveServer.openInSafari()
            }),
            (preferences.tr("Đóng/mở Xterm / SSH PTY Terminal (Cmd+J)", "Toggle Xterm / SSH PTY Terminal (Cmd+J)"), "terminal", {
                bottomTab = .terminal
                withAnimation { showBottomPanel.toggle() }
            }),
            (preferences.tr("Gắn Terminal Linux VPS & Mở Dự Án SSH (0 Upload)", "Attach Linux VPS Terminal & Mount SSH Project"), "server.rack", {
                showSSHQuickSheet = true
            }),
            (preferences.tr("Mở khung AI Agent Chat (Cmd+I)", "Toggle AI Agent Chat (Cmd+I)"), "bubble.left.and.bubble.right", {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    isFullScreenZenMode = false
                    showRightAIPanel.toggle()
                }
            }),
            (preferences.tr("Cấu hình tài khoản AI Local (OAuth / API Key / Workspace)", "Local AI Account Hub (OAuth / API Keys / Workspaces)"), "person.crop.circle.badge.checkmark", {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
                    guard !vaultService.isLocked else { return }
                    showAIConfigSheet = true
                }
            }),
            (preferences.tr("Ngôn ngữ Giao diện & Thông tin Tác giả (\(IDEAuthorInfo.telegramHandle))", "Interface Language & Author Info (\(IDEAuthorInfo.telegramHandle))"), "globe", {
                showSettingsSheet = true
            }),
            (preferences.tr("Mở Cài đặt, Theme & Font chữ", "Open Themes, Fonts & IDE Settings"), "slider.horizontal.3", {
                showSettingsSheet = true
            }),
            // MARK: Pro Studios
            (preferences.tr("AI Pro — Multi-Agent Swarm, Queue, BM25 Index & Token/$", "AI Pro — Multi-Agent Swarm, Queue, BM25 Index & Usage"), "square.stack.3d.up", {
                presentV7StudioFromPalette(.aiProIntelligence)
            }),
            (preferences.tr("Editor Pro — Tìm & Thay thế toàn Project (Regex + Diff)", "Editor Pro — Project Search & Replace (Regex + Diff)"), "text.magnifyingglass", {
                presentV7StudioFromPalette(.editorProTools(initialTab: 0))
            }),
            (preferences.tr("Editor Pro — Bookmarks & TODO/FIXME Explorer", "Editor Pro — Bookmarks & TODO/FIXME Explorer"), "bookmark", {
                presentV7StudioFromPalette(.editorProTools(initialTab: 1))
            }),
            (preferences.tr("Editor Pro — Code Folding, Sticky Scroll, Colors & Vim", "Editor Pro — Code Folding, Sticky Scroll, Colors & Vim"), "paintpalette", {
                presentV7StudioFromPalette(.editorProTools(initialTab: 2))
            }),
            (preferences.tr("Dual-File Split Editor — Soạn 2 tệp song song", "Dual-File Split Editor — Edit 2 Files Side by Side"), "rectangle.split.2x1", {
                presentV7StudioFromPalette(.dualSplitEditor)
            }),
            (preferences.tr("Jupyter Notebook (.ipynb) — Chạy từng Cell", "Jupyter Notebook (.ipynb) — Interactive Cell Runner"), "book.closed", {
                presentV7StudioFromPalette(.jupyterNotebook)
            }),
            (preferences.tr("Hex & Asset Studio — Hex Dump, PNG/JPEG & SVG Inspector", "Hex & Asset Studio — Hex Dump, PNG/JPEG & SVG Inspector"), "photo.on.rectangle", {
                presentV7StudioFromPalette(.hexAssetStudio)
            }),
            (preferences.tr("Git Pro — Visual Commit Graph (Swim-Lane)", "Git Pro — Visual Commit Graph (Swim-Lane)"), "arrow.triangle.branch", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 0))
            }),
            (preferences.tr("Git Pro — Git Blame & Timeline Diff Compare", "Git Pro — Git Blame & Timeline Diff Compare"), "clock.arrow.circlepath", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 1))
            }),
            (preferences.tr("Git Pro — Git Stash & .gitignore Generator", "Git Pro — Git Stash & .gitignore Generator"), "tray.and.arrow.down", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 2))
            }),
            (preferences.tr("Git Pro — LAN Live Pair Coding (Read/Write)", "Git Pro — LAN Live Pair Coding (Read/Write)"), "person.2", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 3))
            }),
            (preferences.tr("Git Pro — GitHub Gist Publish & Import", "Git Pro — GitHub Gist Publish & Import"), "doc.on.doc", {
                presentV7StudioFromPalette(.gitProStudio(initialTab: 4))
            }),
            (preferences.tr("Debug & Test — DAP Breakpoints & Stack Inspector", "Debug & Test — DAP Breakpoints & Stack Inspector"), "ant", {
                presentV7StudioFromPalette(.debugTestOps(initialTab: 0))
            }),
            (preferences.tr("Debug & Test — Multi-Framework Test Explorer & LCOV", "Debug & Test — Multi-Framework Test Explorer & LCOV"), "checkmark.seal", {
                presentV7StudioFromPalette(.debugTestOps(initialTab: 1))
            }),
            (preferences.tr("Debug & Test — Live Structured Log Tail (Docker/PM2/JSON)", "Debug & Test — Live Structured Log Tail (Docker/PM2/JSON)"), "doc.text.magnifyingglass", {
                presentV7StudioFromPalette(.debugTestOps(initialTab: 2))
            }),
            (preferences.tr("Debug & Test — CP Stress Tester (main vs brute vs gen)", "Debug & Test — CP Stress Tester (main vs brute vs gen)"), "flame", {
                presentV7StudioFromPalette(.debugTestOps(initialTab: 3))
            }),
            (preferences.tr("DevOps & Cloud — Docker & Compose Manager (SSH)", "DevOps & Cloud — Docker & Compose Manager (SSH)"), "shippingbox", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 0))
            }),
            (preferences.tr("DevOps & Cloud — VPS Systemd / PM2 / RAM Ops", "DevOps & Cloud — VPS Systemd / PM2 / RAM Ops"), "server.rack", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 1))
            }),
            (preferences.tr("DevOps & Cloud — Multi-DB Explorer (Postgres/MySQL/Redis/Mongo)", "DevOps & Cloud — Multi-DB Explorer (Postgres/MySQL/Redis/Mongo)"), "cylinder.split.1x2", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 2))
            }),
            (preferences.tr("DevOps & Cloud — Cloud Deploy (Vercel/Cloudflare/Railway/Fly)", "DevOps & Cloud — Cloud Deploy (Vercel/Cloudflare/Railway/Fly)"), "icloud.and.arrow.up", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 3))
            }),
            (preferences.tr("DevOps & Cloud — SFTP File Manager, chmod & ProxyJump", "DevOps & Cloud — SFTP File Manager, chmod & ProxyJump"), "folder.fill", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 4))
            }),
            (preferences.tr("DevOps & Cloud — Net Probe, JWT, Cron & Crypto Belt", "DevOps & Cloud — Net Probe, JWT, Cron & Crypto Belt"), "network", {
                presentV7StudioFromPalette(.devOpsCloudStudio(initialTab: 5))
            }),
            (preferences.tr("Security — Biometric Face ID Vault & Privacy Blur", "Security — Biometric Face ID Vault & Privacy Blur"), "lock.shield", {
                presentV7StudioFromPalette(.securityVaultSync(initialTab: 0))
            }),
            (preferences.tr("Security — Pre-Commit Secret Scanner", "Security — Pre-Commit Secret Scanner"), "exclamationmark.shield", {
                presentV7StudioFromPalette(.securityVaultSync(initialTab: 1))
            }),
            (preferences.tr("Security — Dependency CVE Auditor (OSV.dev)", "Security — Dependency CVE Auditor (OSV.dev)"), "checkmark.shield", {
                presentV7StudioFromPalette(.securityVaultSync(initialTab: 2))
            }),
            (preferences.tr("Security — Cross-Device Safe Settings Sync (No Secrets)", "Security — Cross-Device Safe Settings Sync (No Secrets)"), "arrow.triangle.2.circlepath", {
                presentV7StudioFromPalette(.securityVaultSync(initialTab: 3))
            }),
            (preferences.tr("Productivity — Code Walkthrough Slide Deck", "Productivity — Code Walkthrough Slide Deck"), "play.rectangle", {
                presentV7StudioFromPalette(.productivityTour(initialTab: 0))
            }),
            (preferences.tr("Productivity — Pomodoro Focus & Coding Analytics", "Productivity — Pomodoro Focus & Coding Analytics"), "timer", {
                presentV7StudioFromPalette(.productivityTour(initialTab: 1))
            }),
            (preferences.tr("Productivity — Interactive 30s Onboarding Tour", "Productivity — Interactive 30s Onboarding Tour"), "map", {
                presentV7StudioFromPalette(.productivityTour(initialTab: 2))
            }),
            (preferences.tr("Productivity — iPadOS Desktop Pro, Drag & Drop & Shortcuts", "Productivity — iPadOS Desktop Pro, Drag & Drop & Shortcuts"), "keyboard", {
                presentV7StudioFromPalette(.productivityTour(initialTab: 3))
            }),
            (preferences.tr("Ecosystem — Self-Hostable AI Gateway Connector", "Ecosystem — Self-Hostable AI Gateway Connector"), "dot.radiowaves.left.and.right", {
                presentV7StudioFromPalette(.ecosystemMarketplace(initialTab: 0))
            }),
            (preferences.tr("Ecosystem — Cloud Linux Sandbox Broker Connector", "Ecosystem — Cloud Linux Sandbox Broker Connector"), "terminal", {
                presentV7StudioFromPalette(.ecosystemMarketplace(initialTab: 1))
            }),
            (preferences.tr("Ecosystem — Community Theme / Skill / Template Marketplace", "Ecosystem — Community Theme / Skill / Template Marketplace"), "bag", {
                presentV7StudioFromPalette(.ecosystemMarketplace(initialTab: 2))
            }),
            (preferences.tr("Ecosystem — Project Showcase Card Generator (PNG)", "Ecosystem — Project Showcase Card Generator (PNG)"), "photo", {
                presentV7StudioFromPalette(.ecosystemMarketplace(initialTab: 3))
            })
        ]
    }

    // MARK: - v7.0.0 Pro Studios Sheet Router, Safe Navigation, Sticky Scroll & Root Drop

    private static let blockedJumpExtensions: Set<String> = [
        "zip", "ipa", "deb", "tar", "gz", "tgz", "rar", "7z", "dmg", "pkg"
    ]

    @ViewBuilder
    private func v7StudioSheetContent(for route: V7StudioSheetRoute) -> some View {
        switch route {
        case .aiProIntelligence:
            AIProIntelligenceSheet(
                aiService: aiService,
                workspace: workspace,
                projectAgent: projectAgent,
                liveServer: liveServer,
                preferences: preferences,
                onJumpToLocation: { url, line in
                    guard !vaultService.isLocked else { return }
                    guard let rel = workspace.relativePathIfInsideRoot(url) else { return }
                    safeJumpToLocation(relativePath: rel, line: line)
                }
            )
        case .editorProTools(let initialTab):
            EditorProToolsSheet(
                workspace: workspace,
                projectAgent: projectAgent,
                runner: runner,
                sshService: sshService,
                preferences: preferences,
                initialTab: initialTab,
                onJumpToLine: { line in
                    guard !vaultService.isLocked else { return }
                    triggerJumpToLine(max(1, line))
                },
                onReplaceActiveContent: { updated in
                    applyExternalActiveTabContentReplacement(updated)
                },
                onReplaceActiveRange: { range, replacement in
                    applyExternalActiveTabRangeReplacement(range: range, replacement: replacement)
                }
            )
        case .dualSplitEditor:
            DualFileSplitEditorSheet(
                workspace: workspace,
                preferences: preferences
            )
        case .jupyterNotebook:
            JupyterNotebookSheet(
                workspace: workspace,
                runner: runner,
                sshService: sshService,
                preferences: preferences,
                initialRelativePath: activeSafeRelativePath(requiredExtension: "ipynb")
            )
        case .hexAssetStudio:
            HexAndAssetStudioSheet(
                workspace: workspace,
                preferences: preferences,
                initialRelativePath: activeSafeRelativePath(requiredExtension: nil)
            )
        case .gitProStudio(let initialTab):
            GitProStudioSheet(
                workspace: workspace,
                projectAgent: projectAgent,
                sshService: sshService,
                liveServer: liveServer,
                preferences: preferences,
                timelineService: timelineService,
                githubAuth: githubAuth,
                initialTab: initialTab,
                onAskAIMergeConflict: { fileName, block in
                    askAIToResolveMergeConflict(fileName: fileName, block: block)
                }
            )
        case .debugTestOps(let initialTab):
            DebugTestOpsSheet(
                workspace: workspace,
                sshService: sshService,
                projectAgent: projectAgent,
                initialTab: initialTab,
                onJumpToLocation: { relPath, line in
                    safeJumpToLocation(relativePath: relPath, line: line)
                }
            )
        case .devOpsCloudStudio(let initialTab):
            DevOpsCloudStudioSheet(
                workspace: workspace,
                sshService: sshService,
                initialTab: initialTab
            )
        case .securityVaultSync(let initialTab):
            SecurityVaultSyncSheet(
                workspace: workspace,
                vaultService: vaultService,
                initialTab: initialTab,
                onJumpToLocation: { relPath, line in
                    safeJumpToLocation(relativePath: relPath, line: line)
                }
            )
        case .productivityTour(let initialTab):
            ProductivityAndTourSheet(
                workspace: workspace,
                projectAgent: projectAgent,
                initialTab: initialTab,
                onJumpToLocation: { relPath, line in
                    safeJumpToLocation(relativePath: relPath, line: line)
                },
                onRunActiveFile: {
                    activeV7StudioSheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        guard !vaultService.isLocked else { return }
                        triggerSmartRun()
                    }
                },
                onOpenAIAssistant: {
                    activeV7StudioSheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        guard !vaultService.isLocked else { return }
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            showRightAIPanel = true
                        }
                    }
                }
            )
        case .ecosystemMarketplace(let initialTab):
            EcosystemMarketplaceSheet(
                workspace: workspace,
                aiService: aiService,
                projectAgent: projectAgent,
                initialTab: initialTab,
                preferences: preferences
            )
        }
    }

    private func presentV7StudioFromPalette(_ route: V7StudioSheetRoute) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
            guard !vaultService.isLocked else { return }
            activeV7StudioSheet = route
        }
    }

    private func dismissAllPresentedSheetsForVaultLock() {
        activeV7StudioSheet = nil
        showSettingsSheet = false
        showCommandPalette = false
        showSymbolOutlineSheet = false
        showLanguagePickerSheet = false
        showTimelineSheet = false
        showCodeSnapSheet = false
        showInlineAIEditSheet = false
        showServerKioskSheet = false
        showAIArenaSheet = false
        showSkillHubSheet = false
        showThemeStudioDirect = false
        showTheosBuilderSheet = false
        showXtoolBuilderSheet = false
        showSSHQuickSheet = false
        showDaemonManagerSheet = false
        showPCSyncSheet = false
        showSyncReviewSheet = false
        showFilesSyncSheet = false
        showLiveShareSheet = false
        showPowerToolsSheet = false
        showOpenFolderHubSheet = false
        showGitHubSheet = false
        showConnectionsHubSheet = false
        showProjectAgentToolsSheet = false
        showAIConfigSheet = false
        showMergeConflictSheet = false
        isAIChatFullScreenOnPad = false
        dismissInlineGhostSuggestion()
        showQuickNewFileAlert = false
        showGoToLineAlert = false
        showLeftExplorer = false
        showRightAIPanel = false
    }

    private func isSymbolicLinkPath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    private func isRegularNonSymlinkFilePath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
    }

    private func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in parts {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkPath(current.path) {
                return true
            }
        }
        return false
    }

    private func activeSafeRelativePath(requiredExtension: String?) -> String? {
        guard let active = workspace.activeTab,
              let rel = workspace.relativePathIfInsideRoot(active.fileURL),
              AgentFilePatchEngine.isSafeRelativePath(rel),
              !AgentContextSecretGuard.isSensitivePath(rel),
              !hasSymlinkInRelativeChain(rel, under: workspace.rootURL),
              isRegularNonSymlinkFilePath(active.fileURL.path) else {
            return nil
        }
        if let requiredExtension {
            let ext = active.fileURL.pathExtension.lowercased()
            guard ext == requiredExtension.lowercased() else { return nil }
        }
        return rel
    }

    private func utf16Offset(forOneBasedLine targetLine: Int, in text: String) -> Int {
        guard targetLine > 1 else { return 0 }
        let ns = text as NSString
        var currentLine = 1
        var offset = 0
        while offset < ns.length && currentLine < targetLine {
            let range = ns.range(of: "\n", options: [], range: NSRange(location: offset, length: ns.length - offset))
            if range.location == NSNotFound {
                return ns.length
            }
            offset = range.location + range.length
            currentLine += 1
        }
        return min(offset, ns.length)
    }

    private func safeJumpToLocation(relativePath: String, line: Int) {
        guard !vaultService.isLocked else { return }
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRel = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
        guard AgentFilePatchEngine.isSafeRelativePath(cleanRel),
              !AgentContextSecretGuard.isSensitivePath(cleanRel) else {
            return
        }
        let ext = (cleanRel as NSString).pathExtension.lowercased()
        guard !MainIDEWorkspaceView.blockedJumpExtensions.contains(ext) else {
            return
        }
        let rootURL = workspace.rootURL
        guard !hasSymlinkInRelativeChain(cleanRel, under: rootURL) else {
            return
        }
        let targetURL = rootURL.appendingPathComponent(cleanRel)
        guard isRegularNonSymlinkFilePath(targetURL.path) else {
            return
        }
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else {
            return
        }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            return
        }

        activeV7StudioSheet = nil
        workspace.openFile(at: targetURL)

        guard let openedTab = workspace.activeTab,
              WorkspaceManager.canonicalPath(openedTab.fileURL).lowercased() == targetCanon.lowercased() else {
            return
        }
        let targetTabID = openedTab.id
        let totalLines = max(1, openedTab.content.reduce(1) { $1 == "\n" ? $0 + 1 : $0 })
        let clampedLine = min(totalLines, max(1, line))
        let offset = utf16Offset(forOneBasedLine: clampedLine, in: openedTab.content)
        let clampedOffset = max(0, min(offset, (openedTab.content as NSString).length))
        workspace.updateSelectionOnly(NSRange(location: clampedOffset, length: 0))
        scheduleStickyScopeUpdate(immediate: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            guard !vaultService.isLocked, workspace.activeTabID == targetTabID else { return }
            triggerJumpToLine(clampedLine)
        }
    }

    private func applyExternalActiveTabContentReplacement(_ updated: String) {
        guard !vaultService.isLocked,
              let active = workspace.activeTab,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview,
              !workspace.isApplyingAgentCheckpoint else { return }
        if active.language == .markdown && markdownMode == .preview {
            markdownMode = .editor
        }
        let docLen = (active.content as NSString).length
        let newLen = (updated as NSString).length
        let clampedCursor = min(max(0, active.selectedRangeLocation), newLen)
        let nextToken = (completionRequest?.token ?? 0) + 1
        completionRequest = CompletionReplacementRequest(
            token: nextToken,
            range: NSRange(location: 0, length: docLen),
            replacement: updated,
            cursorOffset: clampedCursor
        )
        workspace.updateActiveContent(updated, autoSave: preferences.enableAutoSave)
        refreshIntelligenceForActiveTab()
        scheduleStickyScopeUpdate(immediate: false)
    }

    private func applyExternalActiveTabRangeReplacement(range: NSRange, replacement: String) {
        guard !vaultService.isLocked,
              let active = workspace.activeTab,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview,
              !workspace.isApplyingAgentCheckpoint else { return }
        if active.language == .markdown && markdownMode == .preview {
            markdownMode = .editor
        }
        let docLen = (active.content as NSString).length
        guard range.location >= 0,
              range.length >= 0,
              range.location <= docLen,
              range.length <= docLen - range.location else { return }
        let nextToken = (completionRequest?.token ?? 0) + 1
        completionRequest = CompletionReplacementRequest(
            token: nextToken,
            range: range,
            replacement: replacement,
            cursorOffset: (replacement as NSString).length
        )
        refreshIntelligenceForActiveTab()
        scheduleStickyScopeUpdate(immediate: false)
    }

    private func scheduleStickyScopeUpdate(immediate: Bool) {
        stickyScopeRunID &+= 1
        let runID = stickyScopeRunID
        stickyScopeUpdateTask?.cancel()
        stickyScopeUpdateTask = nil
        guard !vaultService.isLocked,
              stickyScrollEnabled,
              let active = workspace.activeTab,
              !active.isReadOnlyLargeFile,
              active.content.utf8.count <= 512 * 1024 else {
            stickyScopeText = ""
            stickyScopeLine = 1
            return
        }
        let tabID = active.id
        let content = active.content
        let cursorLocation = active.selectedRangeLocation
        let languageHint = active.language.defaultExtension

        stickyScopeUpdateTask = Task { @MainActor () -> Void in
            defer {
                if stickyScopeRunID == runID {
                    stickyScopeUpdateTask = nil
                }
            }
            if !immediate {
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled, stickyScopeRunID == runID, !vaultService.isLocked else { return }
            }
            let worker = Task.detached(priority: .utility) { () -> (text: String, line: Int) in
                if Task.isCancelled { return ("", 1) }
                let currentLine = VimMotionCore.lineAndColumn(
                    forUTF16Offset: cursorLocation,
                    in: content
                ).line + 1
                if Task.isCancelled { return ("", 1) }
                let chain = CodeFoldingAndStickyCore.stickyHeaderChain(
                    in: content,
                    atLine: currentLine,
                    languageHint: languageHint
                )
                guard !Task.isCancelled, !chain.isEmpty else {
                    return ("", 1)
                }
                let breadcrumb = chain
                    .map { $0.headerPreview.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " › ")
                let targetLine = chain.last?.startLine ?? 1
                return (breadcrumb, max(1, targetLine))
            }
            let computed = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }

            guard !Task.isCancelled,
                  stickyScopeRunID == runID,
                  !vaultService.isLocked,
                  stickyScrollEnabled,
                  workspace.activeTabID == tabID else { return }
            stickyScopeText = computed.text
            stickyScopeLine = computed.line
        }
    }

    @ViewBuilder
    private func stickyScrollScopeBar(palette: IDEColorPalette) -> some View {
        Button {
            triggerJumpToLine(stickyScopeLine)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(Color(hex: palette.accent))
                Text(stickyScopeText)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("L\(stickyScopeLine)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.accent).opacity(0.85))
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Color(hex: palette.sidebarBackground).opacity(0.95))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
        }
    }

    private func handleRootFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !vaultService.isLocked,
              rootDropImportTask == nil,
              !workspace.isApplyingAgentCheckpoint,
              !providers.isEmpty else {
            return false
        }
        rootDropRunID &+= 1
        let runID = rootDropRunID
        let capturedRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        rootDropImportTask = Task { @MainActor () -> Void in
            defer {
                if rootDropRunID == runID {
                    rootDropImportTask = nil
                }
            }
            let outcome = await WorkspaceFileDropImporter.importDroppedProviders(
                providers,
                into: workspace,
                projectAgent: projectAgent,
                targetSubfolder: nil
            )
            guard !Task.isCancelled,
                  rootDropRunID == runID,
                  !vaultService.isLocked,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else { return }
            if !outcome.importedPaths.isEmpty {
                let count = outcome.importedPaths.count
                let first = outcome.importedPaths[0]
                let msg = count == 1
                    ? preferences.tr("Đã nhập tệp kéo thả: \(first)", "Imported dropped file: \(first)")
                    : preferences.tr("Đã nhập \(count) tệp kéo thả vào Workspace", "Imported \(count) dropped files into Workspace")
                showRootDropToast(msg)
            } else if let firstSkip = outcome.skippedReasons.first {
                showRootDropToast(preferences.tr("Bỏ qua kéo thả: \(firstSkip)", "Drop skipped: \(firstSkip)"))
            }
        }
        return true
    }

    private func showRootDropToast(_ message: String) {
        rootDropToastID &+= 1
        let toastID = rootDropToastID
        rootDropToastDismissTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            rootDropStatusToast = message
        }
        rootDropToastDismissTask = Task { @MainActor () -> Void in
            defer {
                if rootDropToastID == toastID {
                    rootDropToastDismissTask = nil
                }
            }
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, rootDropToastID == toastID else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                rootDropStatusToast = nil
            }
        }
    }

    @ViewBuilder
    private func rootDropFeedbackOverlays(palette: IDEColorPalette) -> some View {
        if isRootDropTargeted && !vaultService.isLocked {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color(hex: palette.accent), style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                .background(Color(hex: palette.accent).opacity(0.08).cornerRadius(12))
                .padding(6)
                .allowsHitTesting(false)
                .zIndex(15)
        }

        if let toast = rootDropStatusToast, !vaultService.isLocked {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.accent))
                    Text(toast)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        rootDropToastDismissTask?.cancel()
                        withAnimation(.easeInOut(duration: 0.15)) {
                            rootDropStatusToast = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(hex: palette.headerBackground).opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(hex: palette.accent).opacity(0.45), lineWidth: 1)
                )
                .cornerRadius(10)
                .shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 3)
                .padding(.horizontal, 14)
                .padding(.top, 46)

                Spacer(minLength: 0)
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .zIndex(16)
        }
    }

    @ViewBuilder
    private func missingActiveFileSheetFallback(palette: IDEColorPalette, onDismiss: @escaping () -> Void) -> some View {
        CompatibleNavigationContainer {
            VStack(spacing: 14) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                Text(preferences.tr("Không có tệp nào đang mở.", "No active file open."))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: false, compact: true, action: onDismiss) {
                    Text(preferences.tr("Đóng", "Done"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: palette.editorBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done"), action: onDismiss)
                }
            }
        }
    }
}

private struct HeaderToolsMenuView: View, Equatable {
    let appLanguage: AppLanguage
    let activeLanguageBadge: String
    let enableCodeCompletion: Bool
    let enableLiveDiagnostics: Bool
    let formatOnSave: Bool
    let liveServerRunning: Bool
    let liveServerPort: UInt16
    let isShareLinkEnabled: Bool
    let sharedViewerCount: Int
    let sshConnected: Bool
    let pcSyncConnected: Bool
    let pcSyncTransportLabel: String
    let githubLogin: String
    let isFullScreenZen: Bool
    let foregroundHex: String
    let accentHex: String

    let onOpenConnectionsHub: () -> Void
    let onCommandPalette: () -> Void
    let onSaveSnapshot: () -> Void
    let onSymbolOutline: () -> Void
    let onTimeline: () -> Void
    let onOpenCodeSnap: () -> Void
    let onOpenInlineAIEdit: () -> Void
    let onOpenServerKiosk: () -> Void
    let onOpenAIAgentChat: () -> Void
    let onOpenLocalAIAccountHub: () -> Void
    let onOpenAIArena: () -> Void
    let onOpenSkillHub: () -> Void
    let onOpenGitHubPRs: () -> Void
    let onSetCodeCompletion: (Bool) -> Void
    let onSetLiveDiagnostics: (Bool) -> Void
    let onSetFormatOnSave: (Bool) -> Void
    let onLanguagePicker: () -> Void
    let onFormatDocument: () -> Void
    let onToggleFullScreenZen: () -> Void
    let onOpenSafari: () -> Void
    let onOpenLiveShare: () -> Void
    let onOpenSplitPreview: () -> Void
    let onToggleTerminal: () -> Void
    let onOpenFindBar: () -> Void
    let onOpenPCSync: () -> Void
    let onOpenGitHub: () -> Void
    let onOpenPowerTools: () -> Void
    let onScaffoldStarter: (ProjectStarterKind) -> Void
    let onOpenDaemonManager: () -> Void
    let onOpenTheos: () -> Void
    let onOpenXtool: () -> Void
    let onPickFile: () -> Void
    let onPickFolder: () -> Void
    let onPickZip: () -> Void
    let onExportZip: () -> Void
    let onOpenThemeStudio: () -> Void
    let onSelectLanguage: (AppLanguage) -> Void
    let onOpenSettings: () -> Void
    let onOpenV7Studio: (V7StudioSheetRoute) -> Void
    let tr: (String, String, String?, String?, String?, String?, String?) -> String
    let langDisplayName: (AppLanguage) -> String

    static func == (lhs: HeaderToolsMenuView, rhs: HeaderToolsMenuView) -> Bool {
        lhs.appLanguage == rhs.appLanguage &&
        lhs.activeLanguageBadge == rhs.activeLanguageBadge &&
        lhs.enableCodeCompletion == rhs.enableCodeCompletion &&
        lhs.enableLiveDiagnostics == rhs.enableLiveDiagnostics &&
        lhs.formatOnSave == rhs.formatOnSave &&
        lhs.liveServerRunning == rhs.liveServerRunning &&
        lhs.liveServerPort == rhs.liveServerPort &&
        lhs.isShareLinkEnabled == rhs.isShareLinkEnabled &&
        lhs.sharedViewerCount == rhs.sharedViewerCount &&
        lhs.sshConnected == rhs.sshConnected &&
        lhs.pcSyncConnected == rhs.pcSyncConnected &&
        lhs.pcSyncTransportLabel == rhs.pcSyncTransportLabel &&
        lhs.githubLogin == rhs.githubLogin &&
        lhs.isFullScreenZen == rhs.isFullScreenZen &&
        lhs.foregroundHex == rhs.foregroundHex &&
        lhs.accentHex == rhs.accentHex
    }

    var body: some View {
        Menu {
            // Top 4 high-frequency quick actions
            Button(action: onOpenConnectionsHub) {
                Label(tr("Trung tâm Kết nối", "Connections Hub", nil, nil, nil, nil, nil), systemImage: "network")
            }

            Button(action: onCommandPalette) {
                Label(tr("Command Palette", "Command Palette", nil, nil, nil, nil, nil), systemImage: "command")
            }

            Button(action: onOpenCodeSnap) {
                Label(tr("SnapCode — Chụp ảnh Code", "SnapCode — Code Screenshot", nil, nil, nil, nil, nil), systemImage: "camera.viewfinder")
            }

            Button(action: onToggleFullScreenZen) {
                Label(
                    isFullScreenZen
                        ? tr("Thoát Toàn Màn Hình", "Exit Full-Screen Zen", nil, nil, nil, nil, nil)
                        : tr("Toàn Màn Hình (Zen)", "Full-Screen Zen Mode", nil, nil, nil, nil, nil),
                    systemImage: "arrow.up.left.and.arrow.down.right"
                )
            }

            Divider()

            // Pro Studios (All 8 Studios & File Inspectors — Zero Toolbar Bloat)
            Menu {
                Menu {
                    Button { onOpenV7Studio(.aiProIntelligence) } label: {
                        Label(tr("AI Pro (Swarm, Queue, Index, Usage)", "AI Pro (Swarm, Queue, Index, Usage)", nil, nil, nil, nil, nil), systemImage: "square.stack.3d.up")
                    }
                    Button { onOpenV7Studio(.editorProTools(initialTab: 0)) } label: {
                        Label(tr("Editor Pro (Tìm/Thay, Marks, Fold, Vim)", "Editor Pro (Search, Marks, Fold, Vim)", nil, nil, nil, nil, nil), systemImage: "text.magnifyingglass")
                    }
                    Button { onOpenV7Studio(.editorProTools(initialTab: 2)) } label: {
                        Label(tr("Fold, Sticky Scroll, Colors & Vim", "Fold, Sticky Scroll, Colors & Vim", nil, nil, nil, nil, nil), systemImage: "paintpalette")
                    }
                    Divider()
                    Button { onOpenV7Studio(.dualSplitEditor) } label: {
                        Label(tr("Dual-File Split Editor", "Dual-File Split Editor", nil, nil, nil, nil, nil), systemImage: "rectangle.split.2x1")
                    }
                    Button { onOpenV7Studio(.jupyterNotebook) } label: {
                        Label(tr("Jupyter Notebook (.ipynb)", "Jupyter Notebook (.ipynb)", nil, nil, nil, nil, nil), systemImage: "book.closed")
                    }
                    Button { onOpenV7Studio(.hexAssetStudio) } label: {
                        Label(tr("Hex & Asset Studio (PNG/SVG/Bin)", "Hex & Asset Studio (PNG/SVG/Bin)", nil, nil, nil, nil, nil), systemImage: "photo.on.rectangle")
                    }
                } label: {
                    Label(tr("AI & Editor Pro", "AI & Editor Pro", nil, nil, nil, nil, nil), systemImage: "slider.horizontal.3")
                }

                Menu {
                    Button { onOpenV7Studio(.gitProStudio(initialTab: 0)) } label: {
                        Label(tr("Git Pro (Graph, Blame, Stash, Pair, Gist)", "Git Pro (Graph, Blame, Stash, Pair, Gist)", nil, nil, nil, nil, nil), systemImage: "arrow.triangle.branch")
                    }
                    Button { onOpenV7Studio(.gitProStudio(initialTab: 3)) } label: {
                        Label(tr("LAN Live Pair Coding & Gist", "LAN Live Pair Coding & Gist", nil, nil, nil, nil, nil), systemImage: "person.2")
                    }
                    Divider()
                    Button { onOpenV7Studio(.debugTestOps(initialTab: 0)) } label: {
                        Label(tr("Debug & Test (DAP, Tests, Logs, CP)", "Debug & Test (DAP, Tests, Logs, CP)", nil, nil, nil, nil, nil), systemImage: "ant")
                    }
                    Button { onOpenV7Studio(.debugTestOps(initialTab: 2)) } label: {
                        Label(tr("Live Log Tail & CP Stress Tester", "Live Log Tail & CP Stress Tester", nil, nil, nil, nil, nil), systemImage: "doc.text.magnifyingglass")
                    }
                } label: {
                    Label(tr("Git & Debug Pro", "Git & Debug Pro", nil, nil, nil, nil, nil), systemImage: "arrow.triangle.branch")
                }

                Menu {
                    Button { onOpenV7Studio(.devOpsCloudStudio(initialTab: 0)) } label: {
                        Label(tr("DevOps & Cloud (Docker, VPS, DB, SFTP)", "DevOps & Cloud (Docker, VPS, DB, SFTP)", nil, nil, nil, nil, nil), systemImage: "shippingbox")
                    }
                    Button { onOpenV7Studio(.devOpsCloudStudio(initialTab: 5)) } label: {
                        Label(tr("Net Probe, JWT, Cron & Crypto Belt", "Net Probe, JWT, Cron & Crypto Belt", nil, nil, nil, nil, nil), systemImage: "network")
                    }
                    Divider()
                    Button { onOpenV7Studio(.securityVaultSync(initialTab: 0)) } label: {
                        Label(tr("Security Vault (Face ID, Blur & Sync)", "Security Vault (Face ID, Blur & Sync)", nil, nil, nil, nil, nil), systemImage: "lock.shield")
                    }
                    Button { onOpenV7Studio(.securityVaultSync(initialTab: 1)) } label: {
                        Label(tr("Secret Scanner & OSV.dev CVE Audit", "Secret Scanner & OSV.dev CVE Audit", nil, nil, nil, nil, nil), systemImage: "exclamationmark.shield")
                    }
                } label: {
                    Label(tr("DevOps & Security", "DevOps & Security", nil, nil, nil, nil, nil), systemImage: "server.rack")
                }

                Menu {
                    Button { onOpenV7Studio(.productivityTour(initialTab: 0)) } label: {
                        Label(tr("Walkthrough, Pomodoro & Tour 30s", "Walkthrough, Pomodoro & 30s Tour", nil, nil, nil, nil, nil), systemImage: "play.rectangle")
                    }
                    Button { onOpenV7Studio(.productivityTour(initialTab: 3)) } label: {
                        Label(tr("iPadOS Pro, Drag & Drop & Shortcuts", "iPadOS Pro, Drag & Drop & Shortcuts", nil, nil, nil, nil, nil), systemImage: "keyboard")
                    }
                    Divider()
                    Button { onOpenV7Studio(.ecosystemMarketplace(initialTab: 0)) } label: {
                        Label(tr("Marketplace, AI Gateway & Cloud Linux", "Marketplace, AI Gateway & Cloud Linux", nil, nil, nil, nil, nil), systemImage: "bag")
                    }
                    Button { onOpenV7Studio(.ecosystemMarketplace(initialTab: 3)) } label: {
                        Label(tr("Project Showcase Card (PNG)", "Project Showcase Card (PNG)", nil, nil, nil, nil, nil), systemImage: "photo")
                    }
                } label: {
                    Label(tr("Năng suất & Hệ sinh thái", "Productivity & Ecosystem", nil, nil, nil, nil, nil), systemImage: "rectangle.stack")
                }
            } label: {
                Label(tr("Pro Studios", "Pro Studios", nil, nil, nil, nil, nil), systemImage: "square.grid.2x2.fill")
            }

            Divider()

            // 1. Editor & Code Intelligence Submenu
            Menu {
                Button(action: onOpenInlineAIEdit) {
                    Label(tr("Sửa nhanh AI tại chỗ (⌘K)", "Inline AI Edit (Cmd+K)", nil, nil, nil, nil, nil), systemImage: "square.and.pencil")
                }
                Button(action: onSaveSnapshot) {
                    Label(tr("Lưu File & Tạo Mốc Lịch Sử", "Save & Record Snapshot", nil, nil, nil, nil, nil), systemImage: "externaldrive.badge.checkmark")
                }
                Button(action: onOpenFindBar) {
                    Label(tr("Tìm kiếm & Thay thế", "Find & Replace", nil, nil, nil, nil, nil), systemImage: "magnifyingglass")
                }
                Button(action: onFormatDocument) {
                    Label(tr("Format Document", "Format Document", nil, nil, nil, nil, nil), systemImage: "text.alignleft")
                }
                Button(action: onSymbolOutline) {
                    Label(tr("Danh sách Hàm / Class", "Symbol Outline", nil, nil, nil, nil, nil), systemImage: "list.bullet.indent")
                }
                Button(action: onTimeline) {
                    Label(tr("Lịch sử Phiên bản (Timeline)", "File Version Timeline", nil, nil, nil, nil, nil), systemImage: "clock.arrow.circlepath")
                }
                Button(action: onLanguagePicker) {
                    Label(tr("Ngôn ngữ Code", "Language Mode", nil, nil, nil, nil, nil) + " (\(activeLanguageBadge))", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Divider()
                Toggle(isOn: Binding(get: { enableCodeCompletion }, set: onSetCodeCompletion)) {
                    Label(tr("Gợi ý Code (IntelliSense)", "Smart IntelliSense", nil, nil, nil, nil, nil), systemImage: "text.cursor")
                }
                Toggle(isOn: Binding(get: { enableLiveDiagnostics }, set: onSetLiveDiagnostics)) {
                    Label(tr("Báo lỗi trực tiếp", "Inline Diagnostics", nil, nil, nil, nil, nil), systemImage: "exclamationmark.triangle")
                }
                Toggle(isOn: Binding(get: { formatOnSave }, set: onSetFormatOnSave)) {
                    Label(tr("Tự Format khi Lưu/Chạy", "Auto-Format on Save", nil, nil, nil, nil, nil), systemImage: "arrow.triangle.2.circlepath")
                }
            } label: {
                Label(tr("Soạn thảo & Mã nguồn", "Editor & Code", nil, nil, nil, nil, nil), systemImage: "chevron.left.forwardslash.chevron.right")
            }

            // 2. Live Preview, Terminal & Kiosk Server Submenu
            Menu {
                Button(action: onOpenSplitPreview) {
                    Label(tr("Split Preview & Web F12 Pro", "Split Preview & Web F12 Pro", nil, nil, nil, nil, nil), systemImage: "rectangle.split.1x2")
                }
                Button(action: onOpenSafari) {
                    Label(tr("Mở localhost:\(liveServerPort) trên Safari", "Open localhost:\(liveServerPort) in Safari", nil, nil, nil, nil, nil), systemImage: "safari")
                }
                Button(action: onOpenLiveShare) {
                    Label(
                        isShareLinkEnabled
                            ? tr("Chia sẻ Live (BẬT • \(sharedViewerCount))", "Share Live (ON • \(sharedViewerCount))", nil, nil, nil, nil, nil)
                            : tr("Chia sẻ Link Live (:\(liveServerPort))", "Share Live Link (:\(liveServerPort))", nil, nil, nil, nil, nil),
                        systemImage: "dot.radiowaves.left.and.right"
                    )
                }
                Button(action: onOpenServerKiosk) {
                    Label(tr("iPhone Server Kiosk & Webhook Inspector", "iPhone Server Kiosk & Webhook Inspector", nil, nil, nil, nil, nil), systemImage: "server.rack")
                }
                Button(action: onToggleTerminal) {
                    Label(
                        sshConnected
                            ? tr("Mở SSH PTY Terminal", "Open SSH PTY Terminal", nil, nil, nil, nil, nil)
                            : tr("Mở Terminal (SwiftTerm)", "Open Terminal (SwiftTerm)", nil, nil, nil, nil, nil),
                        systemImage: "terminal"
                    )
                }
                Button(action: onOpenDaemonManager) {
                    Label(
                        tr(
                            "Tác vụ JS Cục bộ & Bot Telegram",
                            "Local JS Jobs & Telegram Bots",
                            "本机 JS 任务与 Bot",
                            "端末内 JS ジョブ＆Bot",
                            "기기 내 JS 작업 & 봇",
                            "Локальные JS-задачи и боты",
                            "Tareas JS y Bots (Local)"
                        ),
                        systemImage: "waveform.path.ecg"
                    )
                }
            } label: {
                Label(tr("Chạy, Live & Server Kiosk", "Run, Live & Server Kiosk", nil, nil, nil, nil, nil), systemImage: "play.rectangle.on.rectangle")
            }

            // 3. GitHub, PC Sync & AI Pro Submenu
            Menu {
                Button(action: onOpenGitHub) {
                    Label(
                        githubLogin.isEmpty
                            ? tr("GitHub: Đăng nhập & Kho Repo", "GitHub: Sign In & Repos", nil, nil, nil, nil, nil)
                            : tr("GitHub (@\(githubLogin)) • Repos & CI", "GitHub (@\(githubLogin)) • Repos & CI", nil, nil, nil, nil, nil),
                        systemImage: "arrow.triangle.branch"
                    )
                }
                Button(action: onOpenGitHubPRs) {
                    Label(tr("GitHub PR Review & Issues", "GitHub PR Review & Issues", nil, nil, nil, nil, nil), systemImage: "arrow.triangle.pull")
                }
                Button(action: onOpenPCSync) {
                    Label(
                        pcSyncConnected
                            ? tr("Đồng bộ PC <-> Mobile (\(pcSyncTransportLabel))", "PC <-> Mobile Sync (\(pcSyncTransportLabel))", nil, nil, nil, nil, nil)
                            : tr("Đồng bộ 2 chiều PC <-> Mobile", "2-Way PC <-> Mobile Sync", nil, nil, nil, nil, nil),
                        systemImage: "desktopcomputer"
                    )
                }
                Divider()
                Button(action: onOpenAIAgentChat) {
                    Label(tr("AI Agent Chat (Ask / Plan / Agent)", "AI Agent Chat (Ask / Plan / Agent)", nil, nil, nil, nil, nil), systemImage: "bubble.left.and.bubble.right")
                }
                Button(action: onOpenLocalAIAccountHub) {
                    Label(tr("Cấu hình tài khoản AI Local", "Local AI Account Hub", nil, nil, nil, nil, nil), systemImage: "person.crop.circle.badge.checkmark")
                }
                Button(action: onOpenAIArena) {
                    Label(tr("AI Model Arena (So sánh 2 Model)", "AI Model Arena (Compare 2 Models)", nil, nil, nil, nil, nil), systemImage: "square.split.2x1")
                }
                Button(action: onOpenSkillHub) {
                    Label(tr("Skill Hub (.3012/skills & Thư viện)", "Skill Hub (Catalog & Workspace)", nil, nil, nil, nil, nil), systemImage: "square.stack.3d.up")
                }
                Button(action: onOpenPowerTools) {
                    Label(tr("Bộ Công Cụ Dev (CP / API / .env)", "Developer Power Tools", nil, nil, nil, nil, nil), systemImage: "wrench.and.screwdriver.fill")
                }
            } label: {
                Label(tr("GitHub, Đồng bộ & AI Pro", "GitHub, Sync & AI Pro", nil, nil, nil, nil, nil), systemImage: "square.grid.2x2")
            }

            // 4. Build, Workspace & Files Submenu
            Menu {
                Button(action: onPickFile) {
                    Label(tr("Mở File lẻ (Files)...", "Open File...", nil, nil, nil, nil, nil), systemImage: "arrow.up.doc")
                }
                Button(action: onPickFolder) {
                    Label(tr("Mở Thư mục (Folder)...", "Open Folder...", nil, nil, nil, nil, nil), systemImage: "folder.badge.plus")
                }
                Button(action: onPickZip) {
                    Label(tr("Nhập & Giải nén .zip...", "Import .zip...", nil, nil, nil, nil, nil), systemImage: "doc.zipper")
                }
                Button(action: onExportZip) {
                    Label(tr("Xuất Dự án .zip", "Export Workspace .zip", nil, nil, nil, nil, nil), systemImage: "square.and.arrow.up")
                }
                Divider()
                Menu {
                    Button { onScaffoldStarter(.modernWebLanding) } label: {
                        Label("Web HTML/CSS/JS Live", systemImage: "globe")
                    }
                    Button { onScaffoldStarter(.cppCompetitive) } label: {
                        Label("C++20 Competitive", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Button { onScaffoldStarter(.pythonAutomation) } label: {
                        Label("Python 3.12 Automation", systemImage: "terminal")
                    }
                    Button { onScaffoldStarter(.markdownDocs) } label: {
                        Label("Markdown + Mermaid Docs", systemImage: "doc.richtext")
                    }
                } label: {
                    Label(tr("Tạo Dự Án Mẫu", "Starter Templates", nil, nil, nil, nil, nil), systemImage: "rectangle.stack.badge.plus")
                }
                Divider()
                Button(action: onOpenTheos) {
                    Label(tr("Theos Tweak (.deb / .dylib)", "Theos Tweak Builder", nil, nil, nil, nil, nil), systemImage: "hammer.fill")
                }
                Button(action: onOpenXtool) {
                    Label(tr("xtool Studio (.ipa / .dylib)", "xtool Studio", nil, nil, nil, nil, nil), systemImage: "cube.transparent.fill")
                }
            } label: {
                Label(tr("Tệp, Dự án & Build", "Files, Projects & Build", nil, nil, nil, nil, nil), systemImage: "folder.badge.gearshape")
            }

            Divider()

            Button(action: onOpenThemeStudio) {
                Label(tr("Theme Studio", "Theme Studio", nil, nil, nil, nil, nil), systemImage: "paintpalette")
            }

            Menu {
                ForEach(AppLanguage.allCases) { lang in
                    Button {
                        onSelectLanguage(lang)
                    } label: {
                        if appLanguage == lang {
                            Label("\(lang.shortBadge) — \(langDisplayName(lang))", systemImage: "checkmark")
                        } else {
                            Text("\(lang.shortBadge) — \(langDisplayName(lang))")
                        }
                    }
                }
            } label: {
                Label(
                    tr("Ngôn ngữ App", "App Language", "应用语言", "アプリ言語", "앱 언어", "Язык приложения", "Idioma de la app") + " (\(appLanguage.shortBadge))",
                    systemImage: "globe"
                )
            }

            Button(action: onOpenSettings) {
                Label(tr("Theme, Font & Cài đặt", "Themes, Fonts & Settings", nil, nil, nil, nil, nil), systemImage: "slider.horizontal.3")
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis.circle")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(hex: foregroundHex))
                    .frame(width: 28, height: 30)
                if liveServerRunning || isShareLinkEnabled {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 5, height: 5)
                        .offset(x: -3, y: 5)
                }
            }
        }
    }
}

private struct FloatingBackgroundAgentPillHost: View {
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    let isDark: Bool
    let isVietnamese: Bool
    let bottomPadding: CGFloat
    let onOpen: () -> Void

    private var isVisible: Bool {
        aiService.isThinking || onDeviceAgent.isRunning || onDeviceAgent.pendingApproval != nil
    }

    private var needsApproval: Bool {
        onDeviceAgent.pendingApproval != nil
    }

    private var statusText: String {
        if needsApproval {
            return isVietnamese ? "Cần duyệt thao tác" : "Approval required"
        }
        let activity = onDeviceAgent.liveActivityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !activity.isEmpty {
            return activity
        }
        let toolSummary = onDeviceAgent.currentToolSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !toolSummary.isEmpty {
            return toolSummary
        }
        return isVietnamese ? "AI đang chạy ngầm…" : "AI running in background…"
    }

    private var todoBadgeText: String? {
        guard !needsApproval, !onDeviceAgent.liveTodoItems.isEmpty else { return nil }
        let doneCount = onDeviceAgent.liveTodoItems.filter { $0.status == .done }.count
        return "\(doneCount)/\(onDeviceAgent.liveTodoItems.count)"
    }

    var body: some View {
        Group {
            if isVisible {
                FloatingBackgroundAgentPill(
                    needsApproval: needsApproval,
                    statusText: statusText,
                    todoBadgeText: todoBadgeText,
                    isDark: isDark,
                    isVietnamese: isVietnamese,
                    onOpen: onOpen,
                    onStop: {
                        if onDeviceAgent.isRunning || onDeviceAgent.pendingApproval != nil {
                            onDeviceAgent.stop()
                        }
                        if aiService.isThinking {
                            aiService.stopGenerating()
                        }
                    }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, bottomPadding)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isVisible)
    }
}

private struct FloatingBackgroundAgentPill: View {
    let needsApproval: Bool
    let statusText: String
    let todoBadgeText: String?
    let isDark: Bool
    let isVietnamese: Bool
    let onOpen: () -> Void
    let onStop: () -> Void

    @State private var pulseExpanded: Bool = false

    private var indicatorColor: Color {
        needsApproval ? Color.orange : Color(red: 0.36, green: 0.45, blue: 0.98)
    }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(indicatorColor.opacity(pulseExpanded ? 0.16 : 0.36))
                    .frame(width: pulseExpanded ? 14 : 9, height: pulseExpanded ? 14 : 9)
                Circle()
                    .fill(indicatorColor)
                    .frame(width: 7, height: 7)
            }
            .frame(width: 14, height: 14)

            Text(statusText)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)

            if let badge = todoBadgeText {
                Text(badge)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.55))
                    .fixedSize()
            }

            Button {
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                onOpen()
            } label: {
                Text(isVietnamese ? "Mở" : "Open")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(indicatorColor)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                onStop()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.red)
                    .frame(width: 24, height: 24)
                    .background(Color.red.opacity(isDark ? 0.22 : 0.14))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isVietnamese ? "Dừng AI đang chạy" : "Stop running AI")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 34)
        .background(
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(
                    isDark
                        ? Color(red: 0.09, green: 0.10, blue: 0.14).opacity(0.62)
                        : Color.white.opacity(0.74)
                )
            }
        )
        .overlay(
            Capsule().stroke(
                needsApproval
                    ? Color.orange.opacity(0.45)
                    : (isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.12)),
                lineWidth: 0.5
            )
        )
        .shadow(color: Color.black.opacity(isDark ? 0.36 : 0.14), radius: 10, x: 0, y: 4)
        .frame(maxWidth: 360)
        .onAppear {
            pulseExpanded = false
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                pulseExpanded = true
            }
        }
        .onDisappear {
            pulseExpanded = false
        }
    }
}

private struct ThreeFingerTabSwipeHost: UIViewRepresentable {
    let isEnabled: Bool
    let onSwipeLeft: () -> Void
    let onSwipeRight: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onSwipeLeft: onSwipeLeft, onSwipeRight: onSwipeRight)
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onWindowChanged = { [weak coord = context.coordinator] anchor, window in
            coord?.attach(hostView: anchor, to: window)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onSwipeLeft = onSwipeLeft
        context.coordinator.onSwipeRight = onSwipeRight
        context.coordinator.attach(hostView: uiView, to: uiView.window)
        context.coordinator.updateEnabledState()
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        uiView.onWindowChanged = nil
        coordinator.detach()
    }

    final class AnchorView: UIView {
        var onWindowChanged: ((AnchorView, UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChanged?(self, window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var onSwipeLeft: () -> Void
        var onSwipeRight: () -> Void
        private weak var hostView: UIView?
        private weak var attachedWindow: UIWindow?
        private var leftSwipe: UISwipeGestureRecognizer?
        private var rightSwipe: UISwipeGestureRecognizer?

        init(isEnabled: Bool, onSwipeLeft: @escaping () -> Void, onSwipeRight: @escaping () -> Void) {
            self.isEnabled = isEnabled
            self.onSwipeLeft = onSwipeLeft
            self.onSwipeRight = onSwipeRight
            super.init()
        }

        func attach(hostView: UIView, to window: UIWindow?) {
            self.hostView = hostView
            guard attachedWindow !== window else {
                updateEnabledState()
                return
            }
            detach()
            guard let window else { return }

            let left = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            left.direction = .left
            left.numberOfTouchesRequired = 3
            left.cancelsTouchesInView = false
            left.delaysTouchesBegan = false
            left.delegate = self

            let right = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            right.direction = .right
            right.numberOfTouchesRequired = 3
            right.cancelsTouchesInView = false
            right.delaysTouchesBegan = false
            right.delegate = self

            window.addGestureRecognizer(left)
            window.addGestureRecognizer(right)
            attachedWindow = window
            leftSwipe = left
            rightSwipe = right
            updateEnabledState()
        }

        func updateEnabledState() {
            leftSwipe?.isEnabled = isEnabled
            rightSwipe?.isEnabled = isEnabled
        }

        func detach() {
            if let left = leftSwipe {
                left.view?.removeGestureRecognizer(left)
            }
            if let right = rightSwipe {
                right.view?.removeGestureRecognizer(right)
            }
            leftSwipe = nil
            rightSwipe = nil
            attachedWindow = nil
        }

        @objc private func handleSwipe(_ recognizer: UISwipeGestureRecognizer) {
            guard isEnabled, recognizer.state == .ended else { return }
            if recognizer.direction == .left {
                onSwipeLeft()
            } else if recognizer.direction == .right {
                onSwipeRight()
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled,
                  let host = hostView,
                  let window = host.window,
                  !host.isHidden,
                  host.alpha > 0.01,
                  window.rootViewController?.presentedViewController == nil else {
                return false
            }
            let point = gestureRecognizer.location(in: host)
            return host.bounds.contains(point)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
