import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Unified Git Pro & Collaboration Studio Sheet (#16–#20)

public struct GitProStudioSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @Environment(\.dismiss) var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var liveServer: LiveServerService
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var timelineService: FileTimelineAndArchiveService
    @ObservedObject var githubAuth: GitHubAccountService
    @ObservedObject var collabService: GitHubGistAndCollabService

    public var initialTab: Int
    public var onAskAIMergeConflict: ((String, GitMergeConflictBlock) -> Void)?

    enum StudioTab: Int, CaseIterable {
        case graph = 0
        case blameDiff = 1
        case stashIgnore = 2
        case livePair = 3
        case gists = 4
    }

    struct PendingCommitMutation: Identifiable {
        let id = UUID()
        let sha: String
        let shortSHA: String
        let subject: String
        let action: GitCommitMutationAction
        let workspaceRootCanon: String
        let expectedSSHEpoch: UInt64
    }

    struct PendingStashDrop: Identifiable {
        let id = UUID()
        let entry: GitStashEntry
        let workspaceRootCanon: String
        let expectedSSHEpoch: UInt64
    }

    enum GitProConfirmAlert: Identifiable {
        case commitMutation(PendingCommitMutation)
        case dropStash(PendingStashDrop)

        var id: UUID {
            switch self {
            case .commitMutation(let pending): return pending.id
            case .dropStash(let pending): return pending.id
            }
        }
    }

    struct TimelineVersionChoice: Identifiable, Hashable {
        let id: String
        let label: String
        let content: String
    }

    @State var selectedTab: StudioTab
    @State var actionNotice: String? = nil
    @State var errorNotice: String? = nil
    @State var showMergeConflictSheet: Bool = false
    @State var activeAlert: GitProConfirmAlert? = nil
    @State var needsGraphReloadOnTabVisit: Bool = false
    @State var needsGistReloadOnTabVisit: Bool = false

    // Tab 0 — Graph (#16)
    @State var selectedCommit: GitGraphCommit? = nil
    @State var selectedCommitDiff: String = ""
    @State var isLoadingCommitDiff: Bool = false
    @State var diffLoadRunID: UInt64 = 0

    // Tab 1 — Blame & Timeline Compare (#17)
    @State var blameSubMode: Int = 0 // 0 = Blame, 1 = Timeline Compare
    @State var selectedBlameLine: GitBlameLine? = nil
    @State var oldVersionID: String = ""
    @State var newVersionID: String = "__current__"
    @State var cachedTimelineDiffLines: [String] = []
    @State var cachedTimelineAdded: Int = 0
    @State var cachedTimelineRemoved: Int = 0

    // Tab 2 — Stash & .gitignore (#18)
    @State var stashSubMode: Int = 0 // 0 = Stash, 1 = .gitignore
    @State var newStashMessage: String = ""
    @State var lastStashOutput: String = ""
    @State var isRunningStashAction: Bool = false
    @State var ignoreSearchQuery: String = ""
    @State var selectedIgnoreCategory: String = "ALL"
    @State var selectedIgnorePresetIDs: Set<String> = []
    @State var existingGitIgnoreContent: String = ""
    @State var cachedMergedGitIgnore: String = ""
    @State var cachedGitIgnoreAddedCount: Int = 0
    @State var isWritingGitIgnore: Bool = false

    // Tab 3 — Live Pair (#19)
    @State var hostDisplayName: String = "Host"
    @State var cachedPairQRURL: String = ""
    @State var cachedPairQRImage: UIImage? = nil

    // Tab 4 — Gists (#20)
    @State var gistSourceMode: Int = 0 // 0 = Active File, 1 = Custom Snippet
    @State var gistFileNameInput: String = ""
    @State var gistDescriptionInput: String = ""
    @State var gistSnippetInput: String = ""
    @State var gistIsPublic: Bool = false
    @State var lastPublishedGist: GitHubGistItem? = nil
    @State var inspectedGist: GitHubGistItem? = nil
    @State var isImportingGistFile: Bool = false

    @MainActor
    public init(
        workspace: WorkspaceManager,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        liveServer: LiveServerService,
        preferences: EditorPreferences,
        timelineService: FileTimelineAndArchiveService? = nil,
        githubAuth: GitHubAccountService? = nil,
        collabService: GitHubGistAndCollabService? = nil,
        initialTab: Int = 0,
        onAskAIMergeConflict: ((String, GitMergeConflictBlock) -> Void)? = nil
    ) {
        self.workspace = workspace
        self.projectAgent = projectAgent
        self.sshService = sshService
        self.liveServer = liveServer
        self.preferences = preferences
        self.timelineService = timelineService ?? FileTimelineAndArchiveService.shared
        self.githubAuth = githubAuth ?? GitHubAccountService.shared
        self.collabService = collabService ?? GitHubGistAndCollabService.shared
        self.initialTab = initialTab
        self.onAskAIMergeConflict = onAskAIMergeConflict
        self._selectedTab = State(initialValue: StudioTab(rawValue: initialTab) ?? .graph)
        let deviceName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        self._hostDisplayName = State(initialValue: deviceName.isEmpty ? "Host" : deviceName)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            studioContentWithLifecycle
                .alert(
                    activeAlertTitle,
                    isPresented: activeAlertBinding,
                    presenting: activeAlert,
                    actions: { alert in
                        alertActions(for: alert)
                    },
                    message: { alert in
                        alertMessage(for: alert)
                    }
                )
        }
    }

    private var activeAlertBinding: Binding<Bool> {
        Binding(
            get: { activeAlert != nil },
            set: { isPresented in
                if !isPresented {
                    activeAlert = nil
                }
            }
        )
    }

    private var studioContentWithLifecycle: some View {
        studioContentWithSheet
            .onAppear {
                bootstrapInitialData()
            }
            .onChange(of: selectedTab) { newTab in
                handleTabSelectionChange(newTab)
            }
            .onChange(of: workspace.rootURL) { _ in
                handleWorkspaceRootChange()
            }
            .onChange(of: sshService.connectionEpoch) { _ in
                handleSSHEpochChange()
            }
            .onChange(of: githubAuth.activeAccountID) { _ in
                handleGitHubAccountChange()
            }
            .onChange(of: workspace.activeTabID) { _ in
                handleActiveTabChange()
            }
            .modifier(
                GitProCacheObserverModifier(
                    activeTabContent: workspace.activeTab?.content ?? "",
                    oldVersionID: oldVersionID,
                    newVersionID: newVersionID,
                    snapshotCount: timelineService.activeFileSnapshots.count,
                    selectedIgnorePresetIDs: selectedIgnorePresetIDs,
                    existingGitIgnoreContent: existingGitIgnoreContent,
                    shareablePairURL: liveServer.shareablePairURLString ?? "",
                    onActiveContentChanged: {
                        if selectedTab == .blameDiff && blameSubMode == 1 {
                            recomputeTimelineDiffCache()
                        }
                    },
                    onVersionSelectionChanged: {
                        recomputeTimelineDiffCache()
                    },
                    onSnapshotCountChanged: {
                        syncDefaultTimelineCompareSelection()
                        recomputeTimelineDiffCache()
                    },
                    onIgnoreInputChanged: {
                        recomputeGitIgnorePreviewCache()
                    },
                    onPairURLChanged: {
                        refreshPairQRCodeCache()
                    }
                )
            )
    }

    private var studioContentWithSheet: some View {
        mainStudioStack
            .navigationTitle(preferences.tr("Git Pro & Cộng tác", "Git Pro & Collab"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if mergeConflictTargetTab != nil {
                        Button {
                            showMergeConflictSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.triangle.merge")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(preferences.tr("3-Way Merge", "3-Way Merge"))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundColor(openTabWithMergeConflicts != nil ? .orange : .accentColor)
                        }
                        .accessibilityLabel(preferences.tr("Giải quyết xung đột Git Merge (3-Way)", "3-Way Merge Conflicts"))
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showMergeConflictSheet) {
                mergeConflictSheetView
            }
    }

    private var mainStudioStack: some View {
        let palette = preferences.activePalette
        return VStack(spacing: 0) {
            IDESectionTabs(selection: $selectedTab, items: [
                (.graph, "arrow.triangle.branch", preferences.tr("Đồ thị", "Graph")),
                (.blameDiff, "person.text.rectangle", L10n.tr("Tác giả", "Blame")),
                (.stashIgnore, "tray", L10n.tr("Cất tạm", "Stash")),
                (.livePair, "person.2", L10n.tr("Ghép đôi", "Pair")),
                (.gists, "doc.text", "Gist")
            ])
            Divider()

            if let conflictTab = openTabWithMergeConflicts {
                mergeConflictBannerRow(for: conflictTab)
            }

            if let notice = actionNotice ?? collabService.statusMessage {
                statusBannerRow(text: notice, isError: false) {
                    actionNotice = nil
                    collabService.statusMessage = nil
                }
            }
            if let err = errorNotice ?? collabService.errorMessage {
                statusBannerRow(text: err, isError: true) {
                    errorNotice = nil
                    collabService.errorMessage = nil
                }
            }

            Divider()

            selectedTabContent(palette: palette)
        }
    }

    @ViewBuilder
    private func selectedTabContent(palette: IDEColorPalette) -> some View {
        switch selectedTab {
        case .graph:
            commitGraphTab(palette: palette)
        case .blameDiff:
            blameAndTimelineTab(palette: palette)
        case .stashIgnore:
            stashAndGitIgnoreTab(palette: palette)
        case .livePair:
            livePairCodingTab
        case .gists:
            githubGistsTab(palette: palette)
        }
    }

    private func mergeConflictBannerRow(for conflictTab: OpenTab) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.merge")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.orange)
            Text(preferences.tr(
                "Phát hiện xung đột Git Merge trong \(conflictTab.title)",
                "Merge conflicts detected in {0}", values: ["\(conflictTab.title)"]))
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                showMergeConflictSheet = true
            } label: {
                Text(preferences.tr("Giải quyết 3-Way", "3-Way Merge Conflicts"))
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.orange)
                    .foregroundColor(.white)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.14))
    }

    @ViewBuilder
    private var mergeConflictSheetView: some View {
        if let tab = mergeConflictTargetTab {
            let relPath = workspace.relativePath(for: tab.fileURL)
            let displayFileName = workspace.relativePathIfInsideRoot(tab.fileURL) ?? tab.title
            let isSensitive = AgentContextSecretGuard.isSensitivePath(relPath)
                || AgentContextSecretGuard.isSensitivePath(tab.fileURL.path)
                || AgentContextSecretGuard.isSensitivePath(tab.title)
            GitMergeConflictSheet(
                fileName: displayFileName,
                initialContent: tab.content,
                onApplyResolved: { resolvedText in
                    Task {
                        await applyResolvedMergeContent(resolvedText, for: tab)
                    }
                },
                onAskAIMerge: isSensitive ? nil : { block in
                    handleAskAIMerge(fileName: displayFileName, block: block)
                }
            )
        }
    }

    @ViewBuilder
    private func alertActions(for alert: GitProConfirmAlert) -> some View {
        switch alert {
        case .commitMutation(let pending):
            Button(preferences.tr("Hủy", "Cancel"), role: .cancel) {
                activeAlert = nil
            }
            Button(
                pending.action == .revert
                    ? preferences.tr("Chạy Revert", "Run Revert")
                    : preferences.tr("Chạy Cherry-Pick", "Run Cherry-Pick"),
                role: .destructive
            ) {
                activeAlert = nil
                Task {
                    await executeCommitMutation(pending)
                }
            }
        case .dropStash(let pending):
            Button(preferences.tr("Hủy", "Cancel"), role: .cancel) {
                activeAlert = nil
            }
            Button(preferences.tr("Xóa Drop", "Drop Stash"), role: .destructive) {
                activeAlert = nil
                guard WorkspaceManager.canonicalPath(workspace.rootURL) == pending.workspaceRootCanon,
                      sshService.connectionEpoch == pending.expectedSSHEpoch else {
                    errorNotice = preferences.tr(
                        "Workspace hoặc phiên SSH đã thay đổi; đã hủy xóa Stash.",
                        "Workspace or SSH session changed; aborted Drop Stash."
                    )
                    return
                }
                Task {
                    await performStashAction(.drop, ref: pending.entry.ref)
                }
            }
        }
    }

    @ViewBuilder
    private func alertMessage(for alert: GitProConfirmAlert) -> some View {
        switch alert {
        case .commitMutation(let pending):
            Text(preferences.tr(
                "Thực thi `git \(pending.action.rawValue) \(pending.shortSHA)` trên VPS SSH?\n\(pending.subject)",
                "Run `git {0} {1}` on mounted SSH VPS?\n{2}", values: ["\(pending.action.rawValue)", "\(pending.shortSHA)", "\(pending.subject)"]))
        case .dropStash(let pending):
            Text(preferences.tr(
                "Xóa \(pending.entry.ref) (\(pending.entry.message))? Thao tác này không thể hoàn tác.",
                "Permanently drop {0} ({1})? This cannot be undone.", values: ["\(pending.entry.ref)", "\(pending.entry.message)"]))
        }
    }

    private func handleWorkspaceRootChange() {
        activeAlert = nil
        diffLoadRunID &+= 1
        isLoadingCommitDiff = false
        selectedCommit = nil
        selectedCommitDiff = ""
        selectedBlameLine = nil
        lastStashOutput = ""
        needsGraphReloadOnTabVisit = true
        refreshExistingGitIgnore()
        recomputeGitIgnorePreviewCache()
        if let activeURL = workspace.activeTab?.fileURL {
            timelineService.loadSnapshots(for: activeURL)
        }
        syncDefaultTimelineCompareSelection()
        recomputeTimelineDiffCache()
        seedGistInputsFromActiveTab(force: true)
        refreshPairQRCodeCache()
    }

    private func handleSSHEpochChange() {
        activeAlert = nil
        diffLoadRunID &+= 1
        isLoadingCommitDiff = false
        selectedCommit = nil
        selectedCommitDiff = ""
        selectedBlameLine = nil
        lastStashOutput = ""
        needsGraphReloadOnTabVisit = true
        if selectedTab == .graph {
            needsGraphReloadOnTabVisit = false
            Task {
                await collabService.loadCommitGraph(
                    workspace: workspace,
                    sshService: sshService,
                    timelineService: timelineService
                )
            }
        }
        if selectedTab == .stashIgnore || !sshService.isConnected {
            Task {
                await collabService.loadStashes(workspace: workspace, sshService: sshService)
            }
        }
    }

    private func handleGitHubAccountChange() {
        activeAlert = nil
        lastPublishedGist = nil
        inspectedGist = nil
        needsGistReloadOnTabVisit = true
        if githubAuth.isSignedIn {
            if selectedTab == .gists {
                needsGistReloadOnTabVisit = false
                Task {
                    await collabService.fetchMyGists()
                }
            }
        } else {
            Task {
                await collabService.fetchMyGists()
                collabService.errorMessage = nil
            }
        }
    }

    private func handleActiveTabChange() {
        selectedBlameLine = nil
        if let activeURL = workspace.activeTab?.fileURL {
            timelineService.loadSnapshots(for: activeURL)
        }
        syncDefaultTimelineCompareSelection()
        recomputeTimelineDiffCache()
        seedGistInputsFromActiveTab(force: gistSourceMode == 0)
    }
}
