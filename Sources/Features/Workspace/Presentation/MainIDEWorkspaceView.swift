import WorkspaceKit
import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

// Defer each heavy builder until SwiftUI evaluates that region's body.
// A fixed-size boundary keeps nested view values off the parent's launch stack.
@MainActor
struct WorkspaceRegion: View {
    private let render: @MainActor () -> AnyView

    init<Content: View>(@ViewBuilder _ content: @escaping @MainActor () -> Content) {
        render = { AnyView(content()) }
    }

    var body: some View { render() }
}

public struct MainIDEWorkspaceView: View {
    @Environment(\.accessibilityReduceMotion) var reduceWorkspaceMotion
    @State var editorToolsExpanded = false
    @EnvironmentObject var pendingWorkspaceLink: PendingWorkspaceLink
    @Environment(\.appInteractions) var appInteractions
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
    @ObservedObject var githubAuth = GitHubAccountService.shared
    @ObservedObject var vaultService = BiometricVaultService.shared

    @Environment(\.scenePhase) var scenePhase
    @AppStorage("3012.releaseBanner") var releaseBanner = true
    @AppStorage(EditorProSettingsKeys.enableStickyScroll) var stickyScrollEnabled: Bool = true
    @AppStorage(EditorProSettingsKeys.enableThreeFingerTabSwipe) private var enableThreeFingerTabSwipe: Bool = true

    @State var showLeftExplorer: Bool = false
    @State var showRightAIPanel: Bool = false
    @State var isAIChatFullScreenOnPad: Bool = false
    @State var isWideWorkspaceLayout: Bool = false
    @State var workspaceWidth: CGFloat = 0
    @State var hasResolvedWorkspaceLayout: Bool = false
    @State var showBottomPanel: Bool = false
    @State var bottomTab: BottomPanelTab = .terminal
    @State var bottomDetent: BottomPanelDetent = .half
    @State var sheets = SheetQueue<ActiveRootSheet>()
    @State var pendingSyncPairingProposal: PendingSyncPairingProposal? = nil

    @StateObject var metrics = EditorMetricsViewModel()

    @State var workspaceActivationTask: Task<Void, Never>? = nil
    @State var gitStatusRefreshTask: Task<Void, Never>? = nil
    @State var isExportingWorkspaceZip: Bool = false

    @State var inlineGhostSuggestion: String? = nil
    @State var ghostCompletionTask: Task<Void, Never>? = nil
    @State var ghostCompletionRunID: UInt64 = 0

    @State var stickyScopeText: String = ""
    @State var stickyScopeLine: Int = 1
    @State var stickyScopeUpdateTask: Task<Void, Never>? = nil
    @State var stickyScopeRunID: UInt64 = 0

    @State var rootDropPath: String?
    @State var dropFolderPicker = false
    @State var folderPickerTarget: String?
    @State var folderPickerEpoch: UInt64 = 0
    @State var rootDropImportTask: Task<Void, Never>? = nil
    @State var rootDropRunID: UInt64 = 0
    @State var rootDropStatusToast: String? = nil
    @State var rootDropToastDismissTask: Task<Void, Never>? = nil
    @State var rootDropToastID: UInt64 = 0
    @State var cloudBootstrapLaunchTask: Task<Void, Never>? = nil
    @State var hasTriggeredCloudBootstrapLaunch: Bool = false

    @State var isFullScreenZenMode: Bool = false
    @State var isEditorKeyboardActive: Bool = false
    @State var pendingSaveSideEffectTask: Task<Void, Never>? = nil
    @State var pendingSavedTabs: [URL: String] = [:]
    @State var findAdvanceMinLocation: Int? = nil

    @State var markdownMode: MarkdownDisplayMode = .editor
    @State var toggleCommentToken: Int = 0
    @State var completionRequest: CompletionReplacementRequest? = nil
    @State var jumpRequest: JumpToLineRequest? = nil
    @State var selectRangeRequest: SelectRangeRequest? = nil
    @State var quickActionRequest: EditorQuickActionRequest? = nil
    @State var showQuickNewFileAlert: Bool = false
    @State var quickNewFileName: String = ""
    @State var showInlineFindBar: Bool = false
    @State var showReplaceRow: Bool = false
    @State var findQuery: String = ""
    @State var replaceQuery: String = ""
    @State var findCaseSensitive: Bool = false
    @State var findMatchRanges: [NSRange] = []
    @State var currentFindMatchIndex: Int = 0
    @State var showGoToLineAlert: Bool = false
    @State var goToLineInput: String = ""

    // Resizable Split View States (Editor/Markdown Split, Bottom Panel Height, Right AI Agent Width)
    @State var editorSplitRatio: CGFloat = 0.50
    @State var dragStartEditorSplitRatio: CGFloat? = nil
    @State var customBottomPanelHeight: CGFloat? = nil
    @State var dragStartBottomHeight: CGFloat? = nil
    @State var rightAIPanelRatio: CGFloat = 0.38
    @State var dragStartRightAIWidth: CGFloat? = nil

    public var body: some View {
        let palette = preferences.activePalette
        return applyRootPresentation(
            to: applyPreferenceAndEventModifiers(
                to: applyWorkspaceLifecycleModifiers(to: mainWorkspaceContent(palette: palette))
            ),
            palette: palette
        )
        .transaction { transaction in
            if reduceWorkspaceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    // Reserve editor space only on a wide iPad. Narrow splits keep the modal drawer.
    private var dockedExplorerWidth: CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .pad, workspaceWidth >= 1100,
              showLeftExplorer, !isFullScreenZenMode,
              !(showRightAIPanel && isAIChatFullScreenOnPad) else { return 0 }
        return 320
    }

    private func mainWorkspaceContent(palette: IDEColorPalette) -> some View {
        ZStack {
            Color(hex: palette.editorBackground)
                .ignoresSafeArea()

            // Hidden Hardware Bluetooth / Magic Keyboard Shortcuts Responder
            if !vaultService.isLocked {
                WorkspaceRegion { [self] in
                    hardwareKeyboardShortcutsHost
                }
            }

            GeometryReader { geo in
                let size = CGSize(width: max(0, geo.size.width - dockedExplorerWidth), height: geo.size.height)
                let isWideLayout = size.width >= 680
                let isPadAIFullScreen = !isFullScreenZenMode && showRightAIPanel && isWideWorkspaceLayout && isAIChatFullScreenOnPad
                let isCompactAIFullScreen = showRightAIPanel && !isWideWorkspaceLayout

                ZStack(alignment: .topTrailing) {
                    VStack(spacing: 0) {
                        if !isFullScreenZenMode && !isPadAIFullScreen {
                            // 1. Ultra-Slim Top Header Bar (Responsive down to 320pt iPad Slide Over & 375pt iPhone 7/8)
                            WorkspaceRegion { [self] in
                                topHeaderBar(palette: palette, containerWidth: size.width)
                            }
                            WorkspaceRegion { [self] in
                                continuityStatusBar
                            }

                            // 2. Dedicated VS Code File Tab Bar Row (Newest on Left -> Older pushed Right)
                            if !workspace.openTabs.isEmpty {
                                WorkspaceRegion { [self] in
                                    openFilesTabStrip(palette: palette)
                                }
                            }

                            // 3. Slim 27pt Breadcrumb, Diagnostics, Quick Toggles & Markdown/Timeline Strip
                            if let activeTab = workspace.activeTab {
                                if editorToolsExpanded || isWideLayout {
                                    WorkspaceRegion { [self] in
                                        editorSubToolbar(activeTab: activeTab, palette: palette, showEditActions: !isWideLayout)
                                    }
                                }
                                if showInlineFindBar {
                                    WorkspaceRegion { [self] in
                                        inlineFindReplaceBar(activeTab: activeTab, palette: palette)
                                    }
                                }
                            }
                        }

                        if let largeTab = workspace.activeTab, largeTab.isReadOnlyLargeFile, !largeTab.isBinaryPreview {
                            LargeFileBar(workspace:workspace,preferences:preferences,tab:largeTab)
                                .id(largeTab.editorSessionID)
                        }

                        // 4. Central Workspace Area (Editor / Markdown Preview + Optional Side-by-Side or Full-Screen Agent)
                        HStack(spacing: 0) {
                            VStack(spacing: 0) {
                                ZStack(alignment: .bottom) {
                                    if let activeTab = workspace.activeTab {
                                        WorkspaceRegion { [self] in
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
                                        }
                                    } else {
                                        WorkspaceRegion { [self] in
                                            emptyEditorPlaceholder(palette: palette)
                                        }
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
                                    WorkspaceRegion { [self] in
                                        bottomSplitSection(totalHeight: size.height, palette: palette)
                                    }
                                }
                            }
                            .frame(width: isPadAIFullScreen ? 0 : nil)
                            .opacity(isPadAIFullScreen ? 0 : 1)
                            .allowsHitTesting(!isPadAIFullScreen)
                            .clipped()

                            // Side-by-side (or toggleable full-screen) Coding Agent Panel when screen is wide (Landscape iPhone / iPad)
                            if !isFullScreenZenMode && showRightAIPanel && isWideWorkspaceLayout {
                                WorkspaceRegion { [self] in
                                    rightAISplitSection(totalWidth: size.width, palette: palette)
                                }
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
                .padding(.leading, dockedExplorerWidth)
                .onAppear {
                    syncWorkspaceGeometry(width: geo.size.width)
                }
                .onChange(of: geo.size.width) { newWidth in
                    syncWorkspaceGeometry(width: newWidth)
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
                                    isFullScreenZenMode = false
                                    showRightAIPanel = true
                                }
                            }
                        }
                )
            }
            .ignoresSafeArea(
                .container,
                edges: (!isFullScreenZenMode && (showBottomPanel || showRightAIPanel)) ? [] : .bottom
            )

            // Left Explorer Drawer Overlay (Direct ZStack siblings so .opacity and .move(edge: .leading) transitions animate natively)
            if showLeftExplorer {
                let drawerWidth = dockedExplorerWidth > 0 ? dockedExplorerWidth : min((workspaceWidth > 0 ? workspaceWidth : 390) * 0.86, 350)

                if dockedExplorerWidth == 0 {
                    Color.black.opacity(0.42)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showLeftExplorer = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(9)
                }

                HStack(spacing: 0) {
                    // Full 5-Tab VS Code Activity Sidebar Drawer (Explorer, Search, Git, SSH/SFTP, OpenVSX)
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
                            presentRootSheet(.theosBuilder)
                        },
                        onOpenXtoolBuilder: {
                            showLeftExplorer = false
                            presentRootSheet(.xtoolBuilder)
                        },
                        onRequestOpenSingleFile: {
                            presentWorkspaceDocumentPicker(.singleFile)
                        },
                        onRequestOpenFolder: {
                            showLeftExplorer = false
                            presentRootSheet(.openFolderHub)
                        },
                        onRequestImportZip: {
                            presentWorkspaceDocumentPicker(.zip)
                        },
                        onOpenPCSyncSheet: {
                            showLeftExplorer = false
                            presentRootSheet(.pcSync)
                        },
                        onOpenLiveShareSheet: {
                            showLeftExplorer = false
                            liveServer.updateBackgroundKeepAlive(enabled: preferences.keepServerInBackground)
                            presentRootSheet(.liveShare)
                        },
                        onOpenPowerToolsSheet: {
                            showLeftExplorer = false
                            presentRootSheet(.powerTools)
                        },
                        onOpenGitHubSheet: { tab in
                            showLeftExplorer = false
                            presentRootSheet(.github(initialTab: tab))
                        },
                        onJumpToSearchHit: { url, line in
                            guard !vaultService.isLocked else { return }
                            let targetCanon = WorkspaceManager.canonicalPath(url).lowercased()
                            workspace.openFile(at: url)
                            showLeftExplorer = false
                            guard let opened = workspace.activeTab,
                                  WorkspaceManager.canonicalPath(opened.fileURL).lowercased() == targetCanon else { return }
                            let targetTabID = opened.id
                            if opened.language == .markdown && markdownMode == .preview {
                                markdownMode = .editor
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                guard !vaultService.isLocked,
                                      let current = workspace.activeTab,
                                      current.id == targetTabID,
                                      WorkspaceManager.canonicalPath(current.fileURL).lowercased() == targetCanon else { return }
                                triggerJumpToLine(max(1, line))
                            }
                        },
                        onOpenSettings: {
                            showLeftExplorer = false
                            presentRootSheet(.settings)
                        },
                        onCloseDrawer: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showLeftExplorer = false
                            }
                        }
                    )
                    .frame(width: drawerWidth)

                    Spacer(minLength: 0)
                }
                .transition(.move(edge: .leading))
                .zIndex(10)
            }

            // Full-Screen Mobile AI Chat Workspace (100% edge-to-edge on iPhone / compact width).
            // Presented directly inside the root ZStack (outside GeometryReader) so SwiftUI's native
            // keyboard safe-area avoidance animates cleanly in lockstep on iOS 15-27 without clipping.
            if showRightAIPanel && !isWideWorkspaceLayout {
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(hex: palette.editorBackground).ignoresSafeArea())
                .transition(.move(edge: .trailing))
                .zIndex(11)
            }

            rootDropFeedbackOverlays(palette: palette)
            cloudUpdateAndAnnouncementOverlays(palette: palette)
        }
    }
}
