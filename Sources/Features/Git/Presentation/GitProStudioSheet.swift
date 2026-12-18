import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Visual Swim-Lane Commit Graph Rail (#16)

private struct CommitGraphRailCell: View {
    let lane: Int
    let parentLanes: [Int]
    let passThroughLanes: [Int]
    let hasIncomingRail: Bool
    let isMergeCommit: Bool
    let maxLaneCount: Int

    private static let laneColors: [Color] = [
        Color(hex: "#38BDF8"),
        Color(hex: "#34D399"),
        Color(hex: "#A78BFA"),
        Color(hex: "#FB923C"),
        Color(hex: "#F472B6"),
        Color(hex: "#FACC15")
    ]

    private func colorForLane(_ col: Int) -> Color {
        let palette = CommitGraphRailCell.laneColors
        return palette[abs(col) % palette.count]
    }

    var body: some View {
        let laneSpacing: CGFloat = 14
        let leftPad: CGFloat = 10
        let totalCols = max(1, min(maxLaneCount, 6))
        let canvasWidth = leftPad * 2 + CGFloat(max(0, totalCols - 1)) * laneSpacing

        Canvas { context, size in
            let midY = size.height * 0.5
            let nodeX = leftPad + CGFloat(min(lane, 5)) * laneSpacing

            // Continuous pass-through vertical rails
            for col in passThroughLanes where col < 6 {
                let x = leftPad + CGFloat(col) * laneSpacing
                var rail = Path()
                rail.move(to: CGPoint(x: x, y: 0))
                rail.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(rail, with: .color(colorForLane(col).opacity(0.65)), lineWidth: 2)
            }

            // Incoming segment from top to commit node
            if hasIncomingRail {
                var incoming = Path()
                incoming.move(to: CGPoint(x: nodeX, y: 0))
                incoming.addLine(to: CGPoint(x: nodeX, y: midY))
                context.stroke(incoming, with: .color(colorForLane(lane)), lineWidth: 2.2)
            }

            // Outgoing curves from commit node to each parent lane
            for parentCol in parentLanes {
                let clampedCol = min(parentCol, 5)
                let parentX = leftPad + CGFloat(clampedCol) * laneSpacing
                var edge = Path()
                edge.move(to: CGPoint(x: nodeX, y: midY))
                if clampedCol == min(lane, 5) {
                    edge.addLine(to: CGPoint(x: parentX, y: size.height))
                } else {
                    edge.addCurve(
                        to: CGPoint(x: parentX, y: size.height),
                        control1: CGPoint(x: nodeX, y: midY + (size.height - midY) * 0.65),
                        control2: CGPoint(x: parentX, y: midY + (size.height - midY) * 0.35)
                    )
                }
                let strokeColor = clampedCol == min(lane, 5) ? colorForLane(lane) : colorForLane(clampedCol)
                context.stroke(edge, with: .color(strokeColor), lineWidth: 2.2)
            }

            // Commit node circle
            let radius: CGFloat = isMergeCommit ? 5.2 : 4.4
            let circleRect = CGRect(
                x: nodeX - radius,
                y: midY - radius,
                width: radius * 2,
                height: radius * 2
            )
            context.fill(Path(ellipseIn: circleRect), with: .color(colorForLane(lane)))
            if isMergeCommit {
                let innerRect = circleRect.insetBy(dx: 2.0, dy: 2.0)
                context.fill(Path(ellipseIn: innerRect), with: .color(Color.white))
            }
        }
        .frame(width: canvasWidth)
    }
}

// MARK: - Colored Monospace Diff Viewer

private struct MonospaceDiffBlockView: View {
    let lines: [String]
    let palette: IDEColorPalette

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(textColor(for: line))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 1.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(backgroundColor(for: line))
                }
            }
            .padding(.vertical, 6)
        }
        .background(Color(hex: palette.editorBackground))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
    }

    private func textColor(for line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") {
            return Color(hex: palette.accent)
        }
        if line.hasPrefix("@@") {
            return Color.purple
        }
        if line.hasPrefix("+") {
            return Color.green
        }
        if line.hasPrefix("-") {
            return Color.red
        }
        return Color(hex: palette.foreground)
    }

    private func backgroundColor(for line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") {
            return Color.blue.opacity(0.08)
        }
        if line.hasPrefix("+") {
            return Color.green.opacity(0.14)
        }
        if line.hasPrefix("-") {
            return Color.red.opacity(0.14)
        }
        return Color.clear
    }
}

// MARK: - Unified Git Pro & Collaboration Studio Sheet (#16–#20)

public struct GitProStudioSheet: View {
    @Environment(\.dismiss) private var dismiss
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

    private enum StudioTab: Int, CaseIterable {
        case graph = 0
        case blameDiff = 1
        case stashIgnore = 2
        case livePair = 3
        case gists = 4
    }

    private struct PendingCommitMutation: Identifiable {
        let id = UUID()
        let sha: String
        let shortSHA: String
        let subject: String
        let action: GitCommitMutationAction
        let workspaceRootCanon: String
        let expectedSSHEpoch: UInt64
    }

    private struct PendingStashDrop: Identifiable {
        let id = UUID()
        let entry: GitStashEntry
        let workspaceRootCanon: String
        let expectedSSHEpoch: UInt64
    }

    private enum GitProConfirmAlert: Identifiable {
        case commitMutation(PendingCommitMutation)
        case dropStash(PendingStashDrop)

        var id: UUID {
            switch self {
            case .commitMutation(let pending): return pending.id
            case .dropStash(let pending): return pending.id
            }
        }
    }

    private struct TimelineVersionChoice: Identifiable, Hashable {
        let id: String
        let label: String
        let content: String
    }

    @State private var selectedTab: StudioTab
    @State private var actionNotice: String? = nil
    @State private var errorNotice: String? = nil
    @State private var showMergeConflictSheet: Bool = false
    @State private var activeAlert: GitProConfirmAlert? = nil
    @State private var needsGraphReloadOnTabVisit: Bool = false
    @State private var needsGistReloadOnTabVisit: Bool = false

    // Tab 0 — Graph (#16)
    @State private var selectedCommit: GitGraphCommit? = nil
    @State private var selectedCommitDiff: String = ""
    @State private var isLoadingCommitDiff: Bool = false
    @State private var diffLoadRunID: UInt64 = 0

    // Tab 1 — Blame & Timeline Compare (#17)
    @State private var blameSubMode: Int = 0 // 0 = Blame, 1 = Timeline Compare
    @State private var selectedBlameLine: GitBlameLine? = nil
    @State private var oldVersionID: String = ""
    @State private var newVersionID: String = "__current__"
    @State private var cachedTimelineDiffLines: [String] = []
    @State private var cachedTimelineAdded: Int = 0
    @State private var cachedTimelineRemoved: Int = 0

    // Tab 2 — Stash & .gitignore (#18)
    @State private var stashSubMode: Int = 0 // 0 = Stash, 1 = .gitignore
    @State private var newStashMessage: String = ""
    @State private var lastStashOutput: String = ""
    @State private var isRunningStashAction: Bool = false
    @State private var ignoreSearchQuery: String = ""
    @State private var selectedIgnoreCategory: String = "ALL"
    @State private var selectedIgnorePresetIDs: Set<String> = []
    @State private var existingGitIgnoreContent: String = ""
    @State private var cachedMergedGitIgnore: String = ""
    @State private var cachedGitIgnoreAddedCount: Int = 0
    @State private var isWritingGitIgnore: Bool = false

    // Tab 3 — Live Pair (#19)
    @State private var hostDisplayName: String = "Host"
    @State private var cachedPairQRURL: String = ""
    @State private var cachedPairQRImage: UIImage? = nil

    // Tab 4 — Gists (#20)
    @State private var gistSourceMode: Int = 0 // 0 = Active File, 1 = Custom Snippet
    @State private var gistFileNameInput: String = ""
    @State private var gistDescriptionInput: String = ""
    @State private var gistSnippetInput: String = ""
    @State private var gistIsPublic: Bool = false
    @State private var lastPublishedGist: GitHubGistItem? = nil
    @State private var inspectedGist: GitHubGistItem? = nil
    @State private var isImportingGistFile: Bool = false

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
            Picker("Git Pro Tab", selection: $selectedTab) {
                Text(preferences.tr("Đồ thị", "Graph")).tag(StudioTab.graph)
                Text("Blame").tag(StudioTab.blameDiff)
                Text("Stash").tag(StudioTab.stashIgnore)
                Text("Pair").tag(StudioTab.livePair)
                Text("Gist").tag(StudioTab.gists)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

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
                "Merge conflicts detected in \(conflictTab.title)"
            ))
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
                "Run `git \(pending.action.rawValue) \(pending.shortSHA)` on mounted SSH VPS?\n\(pending.subject)"
            ))
        case .dropStash(let pending):
            Text(preferences.tr(
                "Xóa \(pending.entry.ref) (\(pending.entry.message))? Thao tác này không thể hoàn tác.",
                "Permanently drop \(pending.entry.ref) (\(pending.entry.message))? This cannot be undone."
            ))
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

    // MARK: - Lifecycle & Helpers

    private func bootstrapInitialData() {
        refreshExistingGitIgnore()
        recomputeGitIgnorePreviewCache()
        seedGistInputsFromActiveTab(force: false)
        if let activeURL = workspace.activeTab?.fileURL {
            timelineService.loadSnapshots(for: activeURL)
            syncDefaultTimelineCompareSelection()
            recomputeTimelineDiffCache()
        }
        refreshPairQRCodeCache()
        handleTabSelectionChange(selectedTab)
    }

    private var activeAlertTitle: String {
        switch activeAlert {
        case .commitMutation:
            return preferences.tr("Xác nhận thao tác Git", "Confirm Git Operation")
        case .dropStash:
            return preferences.tr("Xóa Stash vĩnh viễn?", "Drop Stash Permanently?")
        case nil:
            return ""
        }
    }

    private static func isDirectoryViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    private func handleTabSelectionChange(_ tab: StudioTab) {
        switch tab {
        case .graph:
            if collabService.graphCommits.isEmpty || needsGraphReloadOnTabVisit {
                needsGraphReloadOnTabVisit = false
                Task {
                    await collabService.loadCommitGraph(
                        workspace: workspace,
                        sshService: sshService,
                        timelineService: timelineService
                    )
                }
            }
        case .blameDiff:
            if let activeURL = workspace.activeTab?.fileURL {
                timelineService.loadSnapshots(for: activeURL)
                syncDefaultTimelineCompareSelection()
                recomputeTimelineDiffCache()
            }
        case .stashIgnore:
            refreshExistingGitIgnore()
            recomputeGitIgnorePreviewCache()
            if collabService.boundRemoteDirectory(workspace: workspace, sshService: sshService) != nil {
                Task {
                    await collabService.loadStashes(workspace: workspace, sshService: sshService)
                }
            }
        case .livePair:
            liveServer.refreshLANAddress()
            refreshPairQRCodeCache()
        case .gists:
            seedGistInputsFromActiveTab(force: gistSourceMode == 0)
            if (collabService.myGists.isEmpty || needsGistReloadOnTabVisit) && githubAuth.isSignedIn {
                needsGistReloadOnTabVisit = false
                Task {
                    await collabService.fetchMyGists()
                }
            }
        }
    }

    private func statusBannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(3)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }

    /// Strict validated workspace file (non-symlink, inside canonical root, SecretGuard clean).
    private var activeValidatedWorkspaceFile: (tab: OpenTab, relativePath: String, canonicalPath: String)? {
        guard let tab = workspace.activeTab,
              let validated = GitHubGistAndCollabService.validatedWorkspaceFile(tab.fileURL, in: workspace) else {
            return nil
        }
        return (tab: tab, relativePath: validated.relativePath, canonicalPath: validated.canonicalPath)
    }

    /// Strict relative path inside workspace root (nil if no tab or tab lies outside workspace root — zero lastPathComponent fallback).
    private var activeStrictRelativePath: String? {
        guard let tab = workspace.activeTab else { return nil }
        return workspace.relativePathIfInsideRoot(tab.fileURL)
    }

    private var isActiveTabSensitiveOrSymlink: Bool {
        guard let tab = workspace.activeTab else { return false }
        return GitHubGistAndCollabService.isSensitiveOrSymlinkFile(tab.fileURL, in: workspace)
    }

    private var isSSHMounted: Bool {
        collabService.boundRemoteDirectory(workspace: workspace, sshService: sshService) != nil
    }

    private var openTabWithMergeConflicts: OpenTab? {
        if let active = workspace.activeTab, GitMergeConflictCore.hasConflictMarkers(active.content) {
            return active
        }
        return workspace.openTabs.first(where: { GitMergeConflictCore.hasConflictMarkers($0.content) })
    }

    private var mergeConflictTargetTab: OpenTab? {
        openTabWithMergeConflicts ?? workspace.activeTab
    }

    private func applyResolvedMergeContent(_ resolvedText: String, for tab: OpenTab) async {
        guard !tab.isReadOnlyLargeFile,
              !tab.requiresDiskReview,
              !workspace.isApplyingAgentCheckpoint else {
            errorNotice = preferences.tr(
                "Tệp đang chỉ đọc hoặc bận xử lý Checkpoint.",
                "File is read-only or busy applying a checkpoint."
            )
            return
        }

        guard !GitHubGistAndCollabService.isLeafSymbolicLink(tab.fileURL) else {
            errorNotice = preferences.tr(
                "Từ chối ghi đè liên kết tượng trưng (symlink): \(tab.title)",
                "Refused to apply merge resolution to symbolic link: \(tab.title)"
            )
            return
        }

        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        if let validated = GitHubGistAndCollabService.validatedWorkspaceFile(tab.fileURL, in: workspace) {
            guard workspace.saveAllTabs() else {
                errorNotice = preferences.tr(
                    "Không thể lưu các tab đang mở trước khi tạo Checkpoint giải quyết xung đột.",
                    "Could not save open tabs before creating a merge conflict checkpoint."
                )
                return
            }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon,
                  !GitHubGistAndCollabService.isLeafSymbolicLink(tab.fileURL) else {
                errorNotice = preferences.tr(
                    "Workspace hoặc tệp đã thay đổi; đã hủy áp dụng kết quả gộp.",
                    "Workspace or target file changed; aborted applying merge resolution."
                )
                return
            }
            let diskBefore: String?
            do {
                diskBefore = try ProjectFileAccess.text(at: tab.fileURL)
            } catch {
                errorNotice = error.localizedDescription
                return
            }
            do {
                let change = ProjectFileChange(
                    path: validated.relativePath,
                    before: diskBefore,
                    after: resolvedText
                )
                try await projectAgent.applyVPSChanges(
                    [change],
                    label: "3-Way Merge: \(validated.relativePath)",
                    workspace: workspace
                )
                guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else { return }
                timelineService.recordSnapshot(for: tab.fileURL, content: resolvedText, label: "3-Way Merge")
                errorNotice = nil
                actionNotice = preferences.tr(
                    "Đã giải quyết xung đột 3-Way cho \(tab.title) kèm Checkpoint an toàn.",
                    "Resolved 3-way merge conflicts in \(tab.title) with a safe checkpoint."
                )
                return
            } catch {
                errorNotice = error.localizedDescription
                return
            }
        }

        if let insideRel = workspace.relativePathIfInsideRoot(tab.fileURL) {
            guard (try? ProjectFileAccess.target(insideRel, root: workspace.rootURL)) != nil else {
                errorNotice = preferences.tr(
                    "Từ chối ghi qua đường dẫn không an toàn hoặc chứa symlink: \(tab.title)",
                    "Refused to write through an unsafe path or symlink chain: \(tab.title)"
                )
                return
            }
            guard workspace.saveAllTabs() else {
                errorNotice = preferences.tr(
                    "Không thể lưu các tab đang mở trước khi áp dụng kết quả giải quyết xung đột.",
                    "Could not save open tabs before applying merge resolution."
                )
                return
            }
        }

        workspace.activeTabID = tab.id
        workspace.updateActiveContent(resolvedText, autoSave: preferences.enableAutoSave)
        timelineService.recordSnapshot(for: tab.fileURL, content: resolvedText, label: "3-Way Merge")
        errorNotice = nil
        actionNotice = preferences.tr(
            "Đã cập nhật kết quả giải quyết xung đột cho \(tab.title).",
            "Updated \(tab.title) with resolved merge content."
        )
    }

    private func handleAskAIMerge(fileName: String, block: GitMergeConflictBlock) {
        guard !AgentContextSecretGuard.isSensitivePath(fileName) else { return }
        showMergeConflictSheet = false
        if let onAskAIMergeConflict {
            onAskAIMergeConflict(fileName, block)
            dismiss()
            return
        }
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
        Propose the clean merged code using <file_patch> or <file_edit>.
        """
        NotificationCenter.default.post(
            name: Notification.Name("3012.fixWithAI"),
            object: prompt,
            userInfo: [
                "prompt": prompt,
                "workspaceRoot": workspace.rootURL.path
            ]
        )
        dismiss()
    }

    // MARK: - Tab 0: Visual Commit Graph (#16)

    @ViewBuilder
    private func commitGraphTab(palette: IDEColorPalette) -> some View {
        let commits = collabService.graphCommits
        let railMeta = computeGraphRailMetadata(for: commits)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: isSSHMounted && !collabService.isUsingLocalFallbackGraph ? "arrow.triangle.branch" : "clock.arrow.circlepath")
                    .foregroundColor(isSSHMounted && !collabService.isUsingLocalFallbackGraph ? .blue : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isSSHMounted && !collabService.isUsingLocalFallbackGraph
                         ? preferences.tr("Đồ thị Git SSH (Topo-Order)", "SSH Git Commit Graph (Topo-Order)")
                         : preferences.tr("Lịch sử Snapshot cục bộ (Fallback)", "Local Snapshot Graph (Fallback)"))
                        .font(.system(size: 13, weight: .semibold))
                    if let remoteDir = collabService.boundRemoteDirectory(workspace: workspace, sshService: sshService) {
                        Text(remoteDir)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(preferences.tr("Mount SSH VPS để xem nhánh, diff, cherry-pick và revert.", "Mount an SSH VPS workspace for branch graph, diffs, cherry-pick & revert."))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Button {
                    Task {
                        await collabService.loadCommitGraph(
                            workspace: workspace,
                            sshService: sshService,
                            timelineService: timelineService
                        )
                    }
                } label: {
                    if collabService.isLoadingGraph {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
                .disabled(collabService.isLoadingGraph)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            Divider()

            if commits.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text(preferences.tr("Chưa có lịch sử commit hoặc snapshot.", "No commits or local snapshots yet."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(commits.enumerated()), id: \.element.id) { index, commit in
                            let rowMeta = railMeta.rows[index]
                            let isSelected = selectedCommit?.sha == commit.sha

                            Button {
                                selectCommit(commit)
                            } label: {
                                HStack(alignment: .center, spacing: 8) {
                                    CommitGraphRailCell(
                                        lane: commit.lane,
                                        parentLanes: commit.parentLanes,
                                        passThroughLanes: rowMeta.passThroughLanes,
                                        hasIncomingRail: rowMeta.hasIncomingRail,
                                        isMergeCommit: commit.parents.count > 1,
                                        maxLaneCount: railMeta.maxLaneCount
                                    )

                                    VStack(alignment: .leading, spacing: 4) {
                                        if !commit.refs.isEmpty {
                                            ScrollView(.horizontal, showsIndicators: false) {
                                                HStack(spacing: 4) {
                                                    ForEach(commit.refs, id: \.self) { ref in
                                                        Text(ref)
                                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                            .padding(.horizontal, 6)
                                                            .padding(.vertical, 2)
                                                            .background(refBadgeColor(ref).opacity(0.18))
                                                            .foregroundColor(refBadgeColor(ref))
                                                            .clipShape(Capsule())
                                                    }
                                                }
                                            }
                                        }

                                        Text(commit.subject.isEmpty ? "(no message)" : commit.subject)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)

                                        HStack(spacing: 8) {
                                            Text(commit.shortSHA)
                                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                                .foregroundColor(.blue)
                                            Text(commit.author)
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(commit.relativeDate)
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 8)
                                    .padding(.trailing, 12)
                                }
                                .frame(minHeight: 58)
                                .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                            }
                            .buttonStyle(.plain)

                            if isSelected {
                                commitInspectorPanel(commit: commit, palette: palette)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                            }

                            Divider()
                        }
                    }
                }
            }
        }
    }

    private struct GraphRowRailMetadata {
        let passThroughLanes: [Int]
        let hasIncomingRail: Bool
    }

    private struct GraphRailMetadata {
        let maxLaneCount: Int
        let rows: [GraphRowRailMetadata]
    }

    private func computeGraphRailMetadata(for commits: [GitGraphCommit]) -> GraphRailMetadata {
        var maxLane = 0
        var activeIncoming: Set<Int> = []
        var rows: [GraphRowRailMetadata] = []
        rows.reserveCapacity(commits.count)

        for commit in commits {
            maxLane = max(maxLane, commit.lane)
            for pLane in commit.parentLanes {
                maxLane = max(maxLane, pLane)
            }

            let hasIncoming = activeIncoming.contains(commit.lane)
            var passThrough = activeIncoming
            passThrough.remove(commit.lane)

            rows.append(GraphRowRailMetadata(
                passThroughLanes: Array(passThrough).sorted(),
                hasIncomingRail: hasIncoming
            ))

            var nextActive = passThrough
            for pLane in commit.parentLanes {
                nextActive.insert(pLane)
            }
            activeIncoming = nextActive
        }

        return GraphRailMetadata(maxLaneCount: maxLane + 1, rows: rows)
    }

    private func refBadgeColor(_ ref: String) -> Color {
        if ref.contains("HEAD") { return .green }
        if ref.hasPrefix("tag:") { return .orange }
        if ref.contains("origin/") { return .purple }
        return .blue
    }

    private func selectCommit(_ commit: GitGraphCommit) {
        diffLoadRunID &+= 1
        isLoadingCommitDiff = false
        if selectedCommit?.sha == commit.sha {
            selectedCommit = nil
            selectedCommitDiff = ""
            return
        }
        selectedCommit = commit
        selectedCommitDiff = ""
    }

    @ViewBuilder
    private func commitInspectorPanel(commit: GitGraphCommit, palette: IDEColorPalette) -> some View {
        let canMutateRemote = isSSHMounted && !collabService.isUsingLocalFallbackGraph && GitGraphCore.isValidCommitSHA(commit.sha)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("SHA:")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(commit.sha)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    UIPasteboard.general.string = commit.sha
                    actionNotice = preferences.tr("Đã copy SHA \(commit.shortSHA).", "Copied SHA \(commit.shortSHA).")
                } label: {
                    Label(preferences.tr("Copy SHA", "Copy SHA"), systemImage: "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            HStack(spacing: 8) {
                Button {
                    let targetSHA = commit.sha
                    let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
                    let capturedEpoch = sshService.connectionEpoch
                    diffLoadRunID &+= 1
                    let runID = diffLoadRunID
                    Task {
                        isLoadingCommitDiff = true
                        defer {
                            if diffLoadRunID == runID {
                                isLoadingCommitDiff = false
                            }
                        }
                        let loadedDiff = await collabService.loadCommitDiff(
                            sha: targetSHA,
                            workspace: workspace,
                            sshService: sshService
                        )
                        guard diffLoadRunID == runID,
                              selectedCommit?.sha == targetSHA,
                              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                              sshService.connectionEpoch == capturedEpoch else {
                            return
                        }
                        selectedCommitDiff = loadedDiff
                    }
                } label: {
                    Label(preferences.tr("Xem Diff", "View Diff"), systemImage: "doc.text.magnifyingglass")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canMutateRemote || isLoadingCommitDiff)

                Button {
                    activeAlert = .commitMutation(PendingCommitMutation(
                        sha: commit.sha,
                        shortSHA: commit.shortSHA,
                        subject: commit.subject,
                        action: .cherryPick,
                        workspaceRootCanon: WorkspaceManager.canonicalPath(workspace.rootURL),
                        expectedSSHEpoch: sshService.connectionEpoch
                    ))
                } label: {
                    Label("Cherry-Pick", systemImage: "arrow.triangle.branch")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canMutateRemote)

                Button {
                    activeAlert = .commitMutation(PendingCommitMutation(
                        sha: commit.sha,
                        shortSHA: commit.shortSHA,
                        subject: commit.subject,
                        action: .revert,
                        workspaceRootCanon: WorkspaceManager.canonicalPath(workspace.rootURL),
                        expectedSSHEpoch: sshService.connectionEpoch
                    ))
                } label: {
                    Label("Revert", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.small)
                .disabled(!canMutateRemote)
            }

            if isLoadingCommitDiff {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(preferences.tr("Đang tải diff commit…", "Loading commit diff…"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else if !selectedCommitDiff.isEmpty {
                let diffLines = Array(selectedCommitDiff.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").prefix(260))
                MonospaceDiffBlockView(lines: diffLines, palette: palette)
                    .frame(maxHeight: 260)
            }
        }
    }

    private func executeCommitMutation(_ pending: PendingCommitMutation) async {
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == pending.workspaceRootCanon,
              sshService.connectionEpoch == pending.expectedSSHEpoch else {
            errorNotice = preferences.tr(
                "Workspace hoặc phiên SSH đã thay đổi; đã hủy thao tác Git.",
                "Workspace or SSH session changed; aborted Git operation."
            )
            return
        }
        let output = await collabService.cherryPickOrRevert(
            sha: pending.sha,
            action: pending.action,
            workspace: workspace,
            sshService: sshService
        )
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == pending.workspaceRootCanon,
              sshService.connectionEpoch == pending.expectedSSHEpoch else {
            return
        }
        if !output.isEmpty {
            selectedCommitDiff = output
        }
        await collabService.loadCommitGraph(
            workspace: workspace,
            sshService: sshService,
            timelineService: timelineService
        )
    }

    // MARK: - Tab 1: Inline Git Blame & Timeline Version Compare (#17)

    @ViewBuilder
    private func blameAndTimelineTab(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            Picker("Blame Submode", selection: $blameSubMode) {
                Text("Git Blame").tag(0)
                Text(preferences.tr("So sánh Timeline", "Timeline Compare")).tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .onChange(of: blameSubMode) { mode in
                if mode == 1 {
                    recomputeTimelineDiffCache()
                }
            }

            Divider()

            if blameSubMode == 0 {
                gitBlameSubView(palette: palette)
            } else {
                timelineCompareSubView(palette: palette)
            }
        }
    }

    @ViewBuilder
    private func gitBlameSubView(palette: IDEColorPalette) -> some View {
        let validatedActive = activeValidatedWorkspaceFile

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundColor(.blue)
                Text(activeStrictRelativePath ?? preferences.tr("Chưa có tệp hợp lệ trong workspace", "No workspace file open"))
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    guard let validated = activeValidatedWorkspaceFile else {
                        errorNotice = preferences.tr(
                            "Không thể chạy git blame: tệp nằm ngoài workspace, là symlink hoặc bị SecretGuard chặn.",
                            "Cannot run git blame: file is outside workspace, is a symbolic link, or is blocked by SecretGuard."
                        )
                        return
                    }
                    Task {
                        await collabService.loadBlame(
                            relativePath: validated.relativePath,
                            workspace: workspace,
                            sshService: sshService
                        )
                    }
                } label: {
                    if collabService.isLoadingBlame {
                        ProgressView()
                    } else {
                        Label(preferences.tr("Tải Blame", "Load Blame"), systemImage: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(validatedActive == nil || collabService.isLoadingBlame)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            if let selected = selectedBlameLine {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(selected.shortSHA) • \(selected.author)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.blue)
                        Spacer()
                        if let ts = selected.timestamp {
                            Text(formatShortDate(ts))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Button {
                            UIPasteboard.general.string = selected.shortSHA
                            actionNotice = preferences.tr("Đã copy \(selected.shortSHA).", "Copied \(selected.shortSHA).")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                    }
                    if !selected.summary.isEmpty {
                        Text(selected.summary)
                            .font(.caption)
                            .foregroundColor(.primary)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.blue.opacity(0.08))
            }

            Divider()

            if collabService.blameLines.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "person.fill")
                        .font(.system(size: 30))
                        .foregroundColor(.secondary)
                    Text(isSSHMounted
                         ? preferences.tr("Bấm 'Tải Blame' để xem tác giả & commit từng dòng.", "Tap 'Load Blame' to inspect per-line authorship and commits.")
                         : preferences.tr("Cần mount SSH VPS để chạy git blame. Bạn có thể dùng tab 'So sánh Timeline' offline ngay bên cạnh.", "Mount SSH VPS for live git blame, or use 'Timeline Compare' offline."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Spacer()
                }
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(collabService.blameLines) { line in
                            let isSelected = selectedBlameLine?.lineNumber == line.lineNumber
                            Button {
                                selectedBlameLine = line
                            } label: {
                                HStack(spacing: 8) {
                                    Text("\(line.lineNumber)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                        .frame(width: 34, alignment: .trailing)

                                    Text(line.shortSHA == "0000000" ? "local  " : line.shortSHA)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundColor(line.shortSHA == "0000000" ? .orange : Color(hex: palette.accent))
                                        .frame(width: 56, alignment: .leading)

                                    Text(line.author)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .frame(width: 88, alignment: .leading)
                                        .lineLimit(1)

                                    Text(line.codeLine.isEmpty ? " " : line.codeLine)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.foreground))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .background(Color(hex: palette.editorBackground))
            }
        }
    }

    @ViewBuilder
    private func timelineCompareSubView(palette: IDEColorPalette) -> some View {
        let choices = buildTimelineVersionChoices()

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let tab = workspace.activeTab {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tab.title)
                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            Text(preferences.tr(
                                "\(timelineService.activeFileSnapshots.count) bản snapshot đã lưu",
                                "\(timelineService.activeFileSnapshots.count) local snapshots saved"
                            ))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button {
                            timelineService.recordSnapshot(
                                for: tab.fileURL,
                                content: tab.content,
                                label: preferences.tr("Mốc thủ công", "Manual Snapshot")
                            )
                            syncDefaultTimelineCompareSelection()
                            recomputeTimelineDiffCache()
                            actionNotice = preferences.tr("Đã lưu mốc snapshot mới cho \(tab.title).", "Saved new snapshot for \(tab.title).")
                        } label: {
                            Label(preferences.tr("Chụp mốc", "Snapshot"), systemImage: "plus.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(10)

                    VStack(spacing: 10) {
                        HStack {
                            Text(preferences.tr("Bản cũ (Base):", "Old Version:"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Picker("Old Version", selection: $oldVersionID) {
                                ForEach(choices) { choice in
                                    Text(choice.label).tag(choice.id)
                                }
                            }
                            .pickerStyle(.menu)
                        }

                        Divider()

                        HStack {
                            Text(preferences.tr("Bản mới (Target):", "New Version:"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Picker("New Version", selection: $newVersionID) {
                                ForEach(choices) { choice in
                                    Text(choice.label).tag(choice.id)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(10)

                    HStack(spacing: 10) {
                        Text("+\(cachedTimelineAdded)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.green)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.15))
                            .clipShape(Capsule())

                        Text("-\(cachedTimelineRemoved)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.red)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.red.opacity(0.15))
                            .clipShape(Capsule())

                        Spacer()

                        if cachedTimelineAdded == 0 && cachedTimelineRemoved == 0 {
                            Text(preferences.tr("Hai phiên bản giống hệt nhau", "Versions are identical"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    MonospaceDiffBlockView(lines: cachedTimelineDiffLines, palette: palette)
                } else {
                    Text(preferences.tr("Hãy mở một tệp trong trình soạn thảo để so sánh phiên bản.", "Open a file in the editor to compare timeline versions."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 40)
                }
            }
            .padding(12)
        }
    }

    private func buildTimelineVersionChoices() -> [TimelineVersionChoice] {
        guard let tab = workspace.activeTab else { return [] }
        var list: [TimelineVersionChoice] = [
            TimelineVersionChoice(
                id: "__current__",
                label: preferences.tr("Đang sửa (Hiện tại)", "Current Editor Buffer"),
                content: tab.content
            ),
            TimelineVersionChoice(
                id: "__saved__",
                label: preferences.tr("Bản đã lưu gần nhất", "Last Saved Buffer"),
                content: tab.savedContent
            )
        ]
        for snap in timelineService.activeFileSnapshots {
            let stamp = formatShortDate(snap.timestamp)
            list.append(TimelineVersionChoice(
                id: snap.id.uuidString,
                label: "\(snap.label) • \(stamp) (\(snap.lineCount)L)",
                content: snap.content
            ))
        }
        return list
    }

    private func syncDefaultTimelineCompareSelection() {
        let choices = buildTimelineVersionChoices()
        if !choices.contains(where: { $0.id == newVersionID }) {
            newVersionID = choices.first?.id ?? "__current__"
        }
        if !choices.contains(where: { $0.id == oldVersionID }) {
            if let firstSnap = timelineService.activeFileSnapshots.first {
                oldVersionID = firstSnap.id.uuidString
            } else {
                oldVersionID = "__saved__"
            }
        }
    }

    private func recomputeTimelineDiffCache() {
        let choices = buildTimelineVersionChoices()
        guard let oldChoice = choices.first(where: { $0.id == oldVersionID }) ?? choices.last,
              let newChoice = choices.first(where: { $0.id == newVersionID }) ?? choices.first else {
            cachedTimelineDiffLines = []
            cachedTimelineAdded = 0
            cachedTimelineRemoved = 0
            return
        }
        let result = GitBlameCore.compareVersions(
            oldLabel: oldChoice.label,
            oldText: oldChoice.content,
            newLabel: newChoice.label,
            newText: newChoice.content
        )
        cachedTimelineDiffLines = result.lines
        cachedTimelineAdded = result.added
        cachedTimelineRemoved = result.removed
    }

    // MARK: - Tab 2: Git Stash Manager & .gitignore Generator (#18)

    @ViewBuilder
    private func stashAndGitIgnoreTab(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            Picker("Stash Submode", selection: $stashSubMode) {
                Text("Git Stash").tag(0)
                Text(".gitignore (\(GitStashAndIgnoreCore.presets.count))").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .onChange(of: stashSubMode) { mode in
                if mode == 1 {
                    refreshExistingGitIgnore()
                    recomputeGitIgnorePreviewCache()
                }
            }

            Divider()

            if stashSubMode == 0 {
                gitStashManagerSubView
            } else {
                gitIgnoreGeneratorSubView(palette: palette)
            }
        }
    }

    @ViewBuilder
    private var gitStashManagerSubView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(preferences.tr("Tạo Stash mới (Push)", "Push New Stash"), systemImage: "tray.and.arrow.down.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                        Spacer()
                        Button {
                            Task {
                                await collabService.loadStashes(workspace: workspace, sshService: sshService)
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .disabled(!isSSHMounted || collabService.isLoadingStashes)
                    }

                    HStack(spacing: 8) {
                        TextField(preferences.tr("Ghi chú stash (tùy chọn)…", "Optional stash message…"), text: $newStashMessage)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 13))

                        Button {
                            let msg = newStashMessage
                            Task {
                                await performStashAction(.push, message: msg)
                                if collabService.lastStashActionSucceeded {
                                    newStashMessage = ""
                                }
                            }
                        } label: {
                            Text("Push")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!isSSHMounted || isRunningStashAction)
                    }

                    if !isSSHMounted {
                        Text(preferences.tr("Mount workspace qua SSH VPS để quản lý git stash.", "Mount this workspace via SSH VPS to manage git stashes."))
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(10)

                if collabService.isLoadingStashes {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding()
                } else if collabService.stashes.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray.full.fill")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text(preferences.tr("Không có mục stash nào.", "No git stashes found."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ForEach(collabService.stashes) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text(entry.ref)
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundColor(.blue)
                                if !entry.branch.isEmpty {
                                    Text(entry.branch)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.purple.opacity(0.16))
                                        .foregroundColor(.purple)
                                        .clipShape(Capsule())
                                }
                                Spacer()
                            }

                            Text(entry.message.isEmpty ? "(no description)" : entry.message)
                                .font(.system(size: 13))
                                .foregroundColor(.primary)

                            HStack(spacing: 8) {
                                Button {
                                    Task { await performStashAction(.apply, ref: entry.ref) }
                                } label: {
                                    Label("Apply", systemImage: "tray.and.arrow.up.fill")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isRunningStashAction)

                                Button {
                                    Task { await performStashAction(.pop, ref: entry.ref) }
                                } label: {
                                    Label("Pop", systemImage: "arrow.uturn.backward")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(isRunningStashAction)

                                Spacer()

                                Button {
                                    activeAlert = .dropStash(PendingStashDrop(
                                        entry: entry,
                                        workspaceRootCanon: WorkspaceManager.canonicalPath(workspace.rootURL),
                                        expectedSSHEpoch: sshService.connectionEpoch
                                    ))
                                } label: {
                                    Label("Drop", systemImage: "trash")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .controlSize(.small)
                                .disabled(isRunningStashAction)
                            }
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(10)
                    }
                }

                if !lastStashOutput.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preferences.tr("Kết quả gần nhất", "Last Output"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(lastStashOutput)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)
                    }
                }
            }
            .padding(12)
        }
    }

    private func performStashAction(_ action: GitStashAction, ref: String? = nil, message: String? = nil) async {
        isRunningStashAction = true
        defer { isRunningStashAction = false }
        lastStashOutput = await collabService.runStashAction(
            action,
            ref: ref,
            message: message,
            workspace: workspace,
            sshService: sshService
        )
    }

    private var ignoreCategories: [String] {
        var seen: Set<String> = []
        var ordered: [String] = ["ALL"]
        for preset in GitStashAndIgnoreCore.presets {
            if seen.insert(preset.category).inserted {
                ordered.append(preset.category)
            }
        }
        return ordered
    }

    private var filteredIgnorePresets: [GitIgnorePreset] {
        let q = ignoreSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return GitStashAndIgnoreCore.presets.filter { preset in
            let catOK = selectedIgnoreCategory == "ALL" || preset.category == selectedIgnoreCategory
            guard catOK else { return false }
            if q.isEmpty { return true }
            return preset.name.lowercased().contains(q)
                || preset.id.lowercased().contains(q)
                || preset.category.lowercased().contains(q)
        }
    }

    private var selectedIgnorePresets: [GitIgnorePreset] {
        GitStashAndIgnoreCore.presets.filter { selectedIgnorePresetIDs.contains($0.id) }
    }

    private func recomputeGitIgnorePreviewCache() {
        let merged = GitStashAndIgnoreCore.mergeGitIgnore(
            existing: existingGitIgnoreContent,
            adding: selectedIgnorePresets
        )
        cachedMergedGitIgnore = merged
        if merged == existingGitIgnoreContent {
            cachedGitIgnoreAddedCount = 0
        } else {
            let (_, addedCount, _) = BoundedLineDiff.preview(
                oldText: existingGitIgnoreContent,
                newText: merged
            )
            cachedGitIgnoreAddedCount = addedCount
        }
    }

    @ViewBuilder
    private func gitIgnoreGeneratorSubView(palette: IDEColorPalette) -> some View {
        let gridColumns = [GridItem(.adaptive(minimum: 132), spacing: 8)]

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField(
                        preferences.tr("Tìm mẫu (Swift, Next.js, Python, Docker…)", "Search templates (Swift, Next.js, Python, Docker…)"),
                        text: $ignoreSearchQuery
                    )
                    .font(.system(size: 13))
                    if !ignoreSearchQuery.isEmpty {
                        Button {
                            ignoreSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(10)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ignoreCategories, id: \.self) { category in
                            let active = selectedIgnoreCategory == category
                            Button {
                                selectedIgnoreCategory = category
                            } label: {
                                Text(category == "ALL" ? preferences.tr("Tất cả", "All") : category)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(active ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground))
                                    .foregroundColor(active ? .white : .primary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack {
                    Text(preferences.tr(
                        "Đã chọn \(selectedIgnorePresetIDs.count) mẫu (\(filteredIgnorePresets.count) hiển thị)",
                        "\(selectedIgnorePresetIDs.count) selected (\(filteredIgnorePresets.count) shown)"
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    Spacer()
                    if !selectedIgnorePresetIDs.isEmpty {
                        Button(preferences.tr("Bỏ chọn", "Clear")) {
                            selectedIgnorePresetIDs.removeAll()
                        }
                        .font(.caption)
                    }
                }

                LazyVGrid(columns: gridColumns, spacing: 8) {
                    ForEach(filteredIgnorePresets) { preset in
                        let isSelected = selectedIgnorePresetIDs.contains(preset.id)
                        Button {
                            if isSelected {
                                selectedIgnorePresetIDs.remove(preset.id)
                            } else {
                                selectedIgnorePresetIDs.insert(preset.id)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundColor(isSelected ? .green : .secondary.opacity(0.35))
                                Text(preset.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(isSelected ? Color.green.opacity(0.14) : Color(uiColor: .secondarySystemGroupedBackground))
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(isSelected ? Color.green.opacity(0.5) : Color.clear, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(preferences.tr("Xem trước .gitignore hợp nhất", "Merged .gitignore Preview"))
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if cachedGitIgnoreAddedCount > 0 {
                            Text("+\(cachedGitIgnoreAddedCount) rules")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(.green)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.15))
                                .clipShape(Capsule())
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(cachedMergedGitIgnore.isEmpty
                             ? preferences.tr("# Chọn một hoặc nhiều mẫu ở trên để xem trước", "# Select one or more presets above to preview")
                             : cachedMergedGitIgnore)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(10)

                    Button {
                        Task {
                            await writeMergedGitIgnoreWithCheckpoint()
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isWritingGitIgnore {
                                ProgressView()
                            } else {
                                Label(
                                    preferences.tr("Ghi .gitignore (Checkpoint Nguyên tử)", "Write .gitignore (Atomic Checkpoint)"),
                                    systemImage: "checkmark.shield.fill"
                                )
                                .font(.system(size: 13.5, weight: .semibold))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedIgnorePresets.isEmpty || cachedGitIgnoreAddedCount == 0 || isWritingGitIgnore)
                }
            }
            .padding(12)
        }
    }

    private func refreshExistingGitIgnore() {
        guard let url = try? ProjectFileAccess.target(".gitignore", root: workspace.rootURL),
              !GitHubGistAndCollabService.isLeafSymbolicLink(url),
              !Self.isDirectoryViaLstat(url.path),
              let text = try? ProjectFileAccess.text(at: url) else {
            existingGitIgnoreContent = ""
            return
        }
        existingGitIgnoreContent = text
    }

    private func writeMergedGitIgnoreWithCheckpoint() async {
        guard !isWritingGitIgnore, !workspace.isApplyingAgentCheckpoint else { return }
        let presetsToApply = selectedIgnorePresets
        guard !presetsToApply.isEmpty else { return }

        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        let targetURL: URL
        do {
            targetURL = try ProjectFileAccess.target(".gitignore", root: workspace.rootURL)
        } catch {
            errorNotice = error.localizedDescription
            return
        }

        if GitHubGistAndCollabService.isLeafSymbolicLink(targetURL) {
            errorNotice = preferences.tr("Từ chối ghi đè liên kết tượng trưng (symlink): .gitignore", "Refused to overwrite symbolic link: .gitignore")
            return
        }
        if Self.isDirectoryViaLstat(targetURL.path) {
            errorNotice = preferences.tr("Từ chối ghi đè vì .gitignore đang là thư mục.", "Refused to overwrite because .gitignore is a directory.")
            return
        }
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else {
            errorNotice = preferences.tr("Đường dẫn .gitignore vượt ngoài workspace gốc.", ".gitignore path escapes canonical workspace root.")
            return
        }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard resolvedRel == ".gitignore" else {
            errorNotice = preferences.tr("Từ chối ghi đè symlink .gitignore.", "Refused to write through a .gitignore symlink.")
            return
        }

        let targetCanonLower = targetCanon.lowercased()
        if let conflictingTab = workspace.openTabs.first(where: {
            WorkspaceManager.canonicalPath($0.fileURL).lowercased() == targetCanonLower
                && ($0.isReadOnlyLargeFile || $0.requiresDiskReview)
        }) {
            errorNotice = preferences.tr(
                "Tệp \(conflictingTab.title) đang chỉ đọc hoặc chờ duyệt khôi phục.",
                "Open tab \(conflictingTab.title) is read-only or requires disk review."
            )
            return
        }

        guard workspace.saveAllTabs() else {
            errorNotice = preferences.tr(
                "Không thể lưu các tab đang mở trước khi tạo Checkpoint.",
                "Could not save open tabs before creating atomic checkpoint."
            )
            return
        }

        guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon,
              !GitHubGistAndCollabService.isLeafSymbolicLink(targetURL),
              !Self.isDirectoryViaLstat(targetURL.path) else {
            errorNotice = preferences.tr(
                "Workspace hoặc .gitignore đã thay đổi; đã hủy ghi.",
                "Workspace or .gitignore changed; aborted write."
            )
            return
        }

        let currentBefore: String?
        do {
            currentBefore = try ProjectFileAccess.text(at: targetURL)
        } catch {
            errorNotice = error.localizedDescription
            return
        }

        let finalMerged = GitStashAndIgnoreCore.mergeGitIgnore(
            existing: currentBefore ?? "",
            adding: presetsToApply
        )
        guard !finalMerged.isEmpty, finalMerged != (currentBefore ?? "") else {
            actionNotice = preferences.tr("Tất cả quy tắc đã có trong .gitignore.", "All selected rules already exist in .gitignore.")
            return
        }

        isWritingGitIgnore = true
        defer { isWritingGitIgnore = false }

        do {
            let change = ProjectFileChange(path: resolvedRel, before: currentBefore, after: finalMerged)
            try await projectAgent.applyVPSChanges(
                [change],
                label: "Update .gitignore (\(presetsToApply.count) presets)",
                workspace: workspace
            )
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else { return }
            existingGitIgnoreContent = finalMerged
            recomputeGitIgnorePreviewCache()
            errorNotice = nil
            actionNotice = preferences.tr(
                "Đã cập nhật .gitignore an toàn với Checkpoint khôi phục.",
                "Updated .gitignore atomically with a rollback checkpoint."
            )
        } catch {
            errorNotice = error.localizedDescription
        }
    }

    // MARK: - Tab 3: Live Pair-Coding Room (#19)

    private func refreshPairQRCodeCache() {
        guard let urlStr = liveServer.shareablePairURLString, !urlStr.isEmpty else {
            cachedPairQRURL = ""
            cachedPairQRImage = nil
            return
        }
        if cachedPairQRURL != urlStr {
            cachedPairQRURL = urlStr
            cachedPairQRImage = LiveServerService.generateQRCodeImage(from: urlStr)
        }
    }

    @ViewBuilder
    private var livePairCodingTab: some View {
        let activeTab = workspace.activeTab
        let activeValidated = activeValidatedWorkspaceFile
        let isSensitiveActive = isActiveTabSensitiveOrSymlink
        let isTabRestricted = (activeTab?.isReadOnlyLargeFile ?? false) || (activeTab?.requiresDiskReview ?? false)
        let isTabOversized = (activeTab?.content.utf8.count ?? 0) > PairRoomStore.maxContentUTF8Bytes

        Form {
            Section {
                HStack {
                    Label(preferences.tr("Tệp hiện tại", "Active File"), systemImage: "doc.text")
                    Spacer()
                    Text(activeStrictRelativePath ?? preferences.tr("Ngoài workspace / Chưa mở", "None / Outside Workspace"))
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                TextField(preferences.tr("Tên hiển thị của bạn (Host)", "Your Host Display Name"), text: $hostDisplayName)
                    .font(.system(size: 14))

                Toggle(isOn: $collabService.pairAutoSyncEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preferences.tr("Đồng bộ trực tiếp vào trình soạn thảo", "Sync Peer Edits to Editor"))
                            .font(.system(size: 14, weight: .medium))
                        Text(preferences.tr(
                            "Chỉ áp dụng khi đúng tệp & workspace chuẩn hóa và không có Checkpoint đang chạy.",
                            "Applies only when canonical active file & workspace match and no checkpoint is running."
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                }
                .tint(.green)
            } header: {
                Text(preferences.tr("Cấu hình phòng Live Pair-Coding", "Live Pair-Coding Configuration"))
            }

            if isSensitiveActive {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundColor(.red)
                        Text(preferences.tr(
                            "SecretGuard chặn chia sẻ tệp nhạy cảm hoặc symlink qua phòng Pair-Coding.",
                            "SecretGuard blocks starting a Pair-Coding room on a sensitive file or symbolic link."
                        ))
                        .font(.caption)
                        .foregroundColor(.red)
                    }
                }
            } else if isTabRestricted || isTabOversized {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(isTabOversized
                             ? preferences.tr("Tệp vượt giới hạn 512 KiB của phòng Live Pair-Coding.", "File exceeds the 512 KiB Live Pair-Coding limit.")
                             : preferences.tr("Tệp đang chỉ đọc cỡ lớn hoặc chờ duyệt khôi phục.", "Active tab is read-only or requires disk review."))
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
            }

            if let snap = liveServer.activePairSnapshot, liveServer.pairRoomStore.isActive {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(preferences.tr("Mã phòng", "Room Code"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(snap.roomCode)
                                .font(.system(size: 22, weight: .bold, design: .monospaced))
                                .foregroundColor(.green)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("rev #\(snap.revision)")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.blue.opacity(0.16))
                                .foregroundColor(.blue)
                                .clipShape(Capsule())
                            Text("by \(snap.updatedBy)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    if let pairURL = liveServer.shareablePairURLString {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(pairURL)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(.blue)
                                .textSelection(.enabled)

                            HStack(spacing: 8) {
                                Button {
                                    UIPasteboard.general.string = pairURL
                                    actionNotice = preferences.tr("Đã copy link phòng Pair-Coding.", "Copied Pair-Coding room URL.")
                                } label: {
                                    Label(preferences.tr("Copy Link", "Copy Link"), systemImage: "doc.on.doc")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button {
                                    pushValidatedHostBufferToActiveRoom()
                                } label: {
                                    Label(preferences.tr("Đẩy Code", "Push Buffer"), systemImage: "square.and.arrow.up")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        if let qr = cachedPairQRImage {
                            HStack {
                                Spacer()
                                VStack(spacing: 4) {
                                    Image(uiImage: qr)
                                        .interpolation(.none)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 148, height: 148)
                                        .padding(8)
                                        .background(Color.white)
                                        .cornerRadius(12)
                                    Text(preferences.tr("Quét QR từ trình duyệt máy khác trên cùng Wi-Fi", "Scan QR from another browser on same Wi-Fi"))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    Button(role: .destructive) {
                        liveServer.stopPairCodingRoom()
                        refreshPairQRCodeCache()
                        actionNotice = preferences.tr("Đã đóng phòng Pair-Coding và thu hồi token.", "Stopped Pair-Coding room and revoked session token.")
                    } label: {
                        HStack {
                            Spacer()
                            Label(preferences.tr("Dừng phòng & Thu hồi Token", "Stop Room & Revoke Token"), systemImage: "stop.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Spacer()
                        }
                    }
                } header: {
                    Text(preferences.tr("Phòng đang hoạt động", "Active Room"))
                }

                Section {
                    if snap.peers.isEmpty {
                        Text(preferences.tr("Chưa có cộng tác viên nào kết nối. Hãy chia sẻ link hoặc mã QR ở trên.", "No peers connected yet. Share the URL or QR code above."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(snap.peers) { peer in
                            HStack {
                                Image(systemName: "person.2.fill")
                                    .foregroundColor(.green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(peer.displayName)
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Text("Ln \(peer.cursorLine) : Col \(peer.cursorColumn)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Text(formatShortDate(peer.lastSeen))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    Text(preferences.tr("Cộng tác viên (\(snap.peers.count))", "Active Peers (\(snap.peers.count))"))
                }
            } else {
                Section {
                    Button {
                        startPairRoomForActiveFile()
                    } label: {
                        HStack {
                            Spacer()
                            Label(preferences.tr("Mở phòng Live Pair-Coding", "Start Live Pair-Coding Room"), systemImage: "play.fill")
                                .font(.system(size: 14.5, weight: .semibold))
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .disabled(activeValidated == nil || isSensitiveActive || isTabRestricted || isTabOversized)
                } footer: {
                    Text(preferences.tr(
                        "Khởi động Live Server cùng liên kết LAN kèm token phiên 128-bit và đồng bộ lạc quan chống ghi đè (Optimistic CAS).",
                        "Starts Live Server with LAN sharing, a 128-bit session token, and optimistic revision CAS conflict protection."
                    ))
                }
            }
        }
    }

    private func startPairRoomForActiveFile() {
        guard let tab = workspace.activeTab else {
            errorNotice = preferences.tr("Hãy mở một tệp trước khi mở phòng Pair-Coding.", "Open a file before starting a Pair-Coding room.")
            return
        }
        if let snap = collabService.startLivePairSession(
            for: tab,
            hostName: hostDisplayName,
            workspace: workspace,
            liveServer: liveServer,
            preferences: preferences
        ) {
            refreshPairQRCodeCache()
            errorNotice = nil
            actionNotice = preferences.tr(
                "Đã mở phòng \(snap.roomCode) cho \(snap.filePath).",
                "Started room \(snap.roomCode) for \(snap.filePath)."
            )
        }
    }

    private func pushValidatedHostBufferToActiveRoom() {
        guard liveServer.pairRoomStore.isActive,
              let expectedRoot = liveServer.activePairWorkspaceRootCanon,
              let expectedFile = liveServer.activePairFileCanon else {
            errorNotice = preferences.tr("Không có phòng Pair-Coding đang hoạt động.", "No active Pair-Coding room.")
            return
        }
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == expectedRoot else {
            errorNotice = preferences.tr("Workspace hiện tại không khớp phòng Pair-Coding.", "Current workspace does not match the active Pair-Coding room.")
            return
        }
        guard let tab = workspace.activeTab else {
            errorNotice = preferences.tr("Chưa mở tệp nào trong trình soạn thảo.", "No active editor tab open.")
            return
        }
        guard !tab.isReadOnlyLargeFile, !tab.requiresDiskReview else {
            errorNotice = preferences.tr("Tệp đang chỉ đọc hoặc chờ duyệt khôi phục.", "Active tab is read-only or requires disk review.")
            return
        }
        guard tab.content.utf8.count <= PairRoomStore.maxContentUTF8Bytes else {
            errorNotice = preferences.tr("Tệp vượt giới hạn 512 KiB của phòng Live Pair-Coding.", "File exceeds the 512 KiB Live Pair-Coding limit.")
            return
        }
        guard let validated = GitHubGistAndCollabService.validatedWorkspaceFile(tab.fileURL, in: workspace),
              validated.canonicalPath == expectedFile else {
            errorNotice = preferences.tr(
                "Tệp đang mở không khớp tệp của phòng Pair-Coding (hoặc bị SecretGuard chặn).",
                "Active tab does not match the active Pair-Coding room's canonical file (or is blocked by SecretGuard)."
            )
            return
        }
        liveServer.pushHostPairContent(
            content: tab.content,
            filePath: validated.relativePath,
            hostName: hostDisplayName
        )
        errorNotice = nil
        actionNotice = preferences.tr("Đã đẩy nội dung mới nhất lên phòng.", "Pushed latest editor buffer to room.")
    }

    // MARK: - Tab 4: GitHub Gists (#20)

    @ViewBuilder
    private func githubGistsTab(palette: IDEColorPalette) -> some View {
        let targetFileName = gistFileNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeTab = workspace.activeTab
        let isBlockedSecret = AgentContextSecretGuard.isSensitivePath(targetFileName)
            || (gistSourceMode == 0 && isActiveTabSensitiveOrSymlink)
        let isRestrictedActiveFile = gistSourceMode == 0 && ((activeTab?.isReadOnlyLargeFile ?? false) || (activeTab?.requiresDiskReview ?? false))

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Account Bar
                HStack(spacing: 8) {
                    Image(systemName: githubAuth.isSignedIn ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(githubAuth.isSignedIn ? .green : .orange)
                    if let acct = githubAuth.activeAccount {
                        Text(preferences.tr("GitHub: @\(acct.login)", "GitHub: @\(acct.login)"))
                            .font(.system(size: 13, weight: .semibold))
                    } else if githubAuth.isSignedIn {
                        Text(preferences.tr("Đã kết nối GitHub Token", "GitHub Token Connected"))
                            .font(.system(size: 13, weight: .semibold))
                    } else {
                        Text(preferences.tr("Chưa đăng nhập GitHub (mở GitHub Hub để kết nối)", "Not signed in to GitHub (open GitHub Hub to sign in)"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(10)

                // Publish Card
                VStack(alignment: .leading, spacing: 10) {
                    Label(preferences.tr("Xuất bản lên GitHub Gist", "Publish to GitHub Gist"), systemImage: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))

                    Picker("Source", selection: $gistSourceMode) {
                        Text(preferences.tr("Tệp đang mở", "Active File")).tag(0)
                        Text(preferences.tr("Đoạn mã tùy chỉnh", "Custom Snippet")).tag(1)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: gistSourceMode) { mode in
                        if mode == 0 {
                            seedGistInputsFromActiveTab(force: true)
                        }
                    }

                    TextField(preferences.tr("Tên tệp Gist (vd: snippet.swift)", "Gist filename (e.g. snippet.swift)"), text: $gistFileNameInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)

                    TextField(preferences.tr("Mô tả Gist (tùy chọn)", "Description (optional)"), text: $gistDescriptionInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))

                    if gistSourceMode == 1 {
                        TextEditor(text: $gistSnippetInput)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 110, maxHeight: 170)
                            .padding(4)
                            .background(Color(hex: palette.editorBackground))
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                            )
                    } else if let tab = activeTab {
                        Text(preferences.tr(
                            "Nguồn: \(activeStrictRelativePath ?? tab.title) • \(tab.content.count) ký tự",
                            "Source: \(activeStrictRelativePath ?? tab.title) • \(tab.content.count) chars"
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    } else {
                        Text(preferences.tr("Chưa có tệp nào đang mở.", "No active file open."))
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    Toggle(isOn: $gistIsPublic) {
                        HStack(spacing: 6) {
                            Image(systemName: gistIsPublic ? "globe" : "lock.fill")
                                .foregroundColor(gistIsPublic ? .blue : .orange)
                            Text(gistIsPublic
                                 ? preferences.tr("Public Gist (Công khai)", "Public Gist")
                                 : preferences.tr("Secret Gist (Ẩn khỏi tìm kiếm)", "Secret Gist"))
                                .font(.system(size: 13, weight: .medium))
                        }
                    }

                    if isBlockedSecret {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundColor(.red)
                            Text(preferences.tr(
                                "SecretGuard chặn tải tệp nhạy cảm hoặc symlink lên Gist.",
                                "SecretGuard blocked publishing this sensitive file or symbolic link to Gist."
                            ))
                            .font(.caption)
                            .foregroundColor(.red)
                        }
                    } else if isRestrictedActiveFile {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                            Text(preferences.tr(
                                "Tệp chỉ đọc cỡ lớn hoặc đang chờ duyệt khôi phục.",
                                "Active tab is a read-only large file or requires disk review."
                            ))
                            .font(.caption)
                            .foregroundColor(.orange)
                        }
                    }

                    Button {
                        Task { await publishActiveOrCustomGist() }
                    } label: {
                        HStack {
                            Spacer()
                            if collabService.isPublishingGist {
                                ProgressView()
                            } else {
                                Label(preferences.tr("Xuất bản Gist", "Publish Gist"), systemImage: "square.and.arrow.up")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        !githubAuth.isSignedIn
                            || collabService.isPublishingGist
                            || isBlockedSecret
                            || isRestrictedActiveFile
                            || targetFileName.isEmpty
                            || (gistSourceMode == 0 && activeTab == nil)
                    )

                    if let created = lastPublishedGist {
                        HStack(spacing: 8) {
                            Image(systemName: "link")
                                .foregroundColor(.green)
                            Text(created.htmlURL)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = created.htmlURL
                                actionNotice = preferences.tr("Đã copy URL Gist.", "Copied Gist URL.")
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            if let url = URL(string: created.htmlURL),
                               url.scheme?.lowercased() == "https",
                               url.user == nil,
                               url.password == nil,
                               (url.port == nil || url.port == 443),
                               let host = url.host?.lowercased(),
                               host == "gist.github.com" || host == "github.com" {
                                Button {
                                    guard !BiometricVaultService.shared.isLocked else { return }
                                    UIApplication.shared.open(url)
                                } label: {
                                    Image(systemName: "safari")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        .padding(8)
                        .background(Color.green.opacity(0.12))
                        .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // My Gists List + Import
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(preferences.tr("Gist của tôi (\(collabService.myGists.count))", "My Gists (\(collabService.myGists.count))"), systemImage: "doc.text.magnifyingglass")
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button {
                            Task { await collabService.fetchMyGists() }
                        } label: {
                            if collabService.isLoadingGists {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                        }
                        .disabled(!githubAuth.isSignedIn || collabService.isLoadingGists)
                    }

                    if collabService.myGists.isEmpty {
                        Text(preferences.tr("Chưa có Gist nào được tải. Bấm làm mới để tải từ GitHub.", "No Gists loaded yet. Tap refresh to fetch from GitHub."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(collabService.myGists) { gist in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Image(systemName: gist.isPublic ? "globe" : "lock.fill")
                                        .font(.system(size: 11))
                                        .foregroundColor(gist.isPublic ? .blue : .orange)
                                    Text(gist.description.isEmpty ? (gist.files.first?.filename ?? gist.id) : gist.description)
                                        .font(.system(size: 13, weight: .semibold))
                                        .lineLimit(2)
                                    Spacer()
                                    Text(formatShortDate(gist.updatedAt))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 4) {
                                        ForEach(gist.files) { file in
                                            Text(file.filename)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.blue.opacity(0.14))
                                                .foregroundColor(.blue)
                                                .clipShape(Capsule())
                                        }
                                    }
                                }

                                HStack(spacing: 8) {
                                    Button {
                                        UIPasteboard.general.string = gist.htmlURL
                                        actionNotice = preferences.tr("Đã copy link Gist.", "Copied Gist URL.")
                                    } label: {
                                        Label("Copy URL", systemImage: "doc.on.doc")
                                            .font(.system(size: 11.5, weight: .semibold))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)

                                    Button {
                                        Task {
                                            if let full = await collabService.fetchGistContent(gistID: gist.id) {
                                                inspectedGist = full
                                            }
                                        }
                                    } label: {
                                        Label(preferences.tr("Mở & Nhập vào Workspace", "Inspect & Import"), systemImage: "square.and.arrow.down")
                                            .font(.system(size: 11.5, weight: .semibold))
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(collabService.isLoadingGistDetail)
                                }

                                if inspectedGist?.id == gist.id, let detailed = inspectedGist {
                                    Divider()
                                    ForEach(detailed.files) { file in
                                        VStack(alignment: .leading, spacing: 6) {
                                            HStack {
                                                Text(file.filename)
                                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                                if file.isTruncated {
                                                    Text(preferences.tr("Bị cắt bớt", "Truncated"))
                                                        .font(.system(size: 10, weight: .bold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Color.orange.opacity(0.18))
                                                        .foregroundColor(.orange)
                                                        .clipShape(Capsule())
                                                }
                                                Spacer()
                                                Button {
                                                    Task { await importGistFileWithCheckpoint(file) }
                                                } label: {
                                                    Label(preferences.tr("Nhập tệp", "Import File"), systemImage: "square.and.arrow.down")
                                                        .font(.system(size: 11, weight: .semibold))
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .tint(.green)
                                                .controlSize(.mini)
                                                .disabled(isImportingGistFile || file.isTruncated)
                                            }
                                            if file.isTruncated {
                                                Text(preferences.tr(
                                                    "GitHub đã cắt bớt nội dung tệp Gist này (>1 MB). Đã chặn nhập để tránh ghi tệp thiếu dữ liệu.",
                                                    "GitHub truncated this Gist file (>1 MB). Import is blocked to prevent writing incomplete data."
                                                ))
                                                .font(.caption2)
                                                .foregroundColor(.orange)
                                            }
                                            if !file.content.isEmpty {
                                                Text(String(file.content.prefix(400)))
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundColor(Color(hex: palette.foreground))
                                                    .lineLimit(8)
                                                    .padding(8)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                    .background(Color(hex: palette.editorBackground))
                                                    .cornerRadius(6)
                                            }
                                        }
                                        .padding(.top, 4)
                                    }
                                }
                            }
                            .padding(10)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(10)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func seedGistInputsFromActiveTab(force: Bool) {
        if let tab = workspace.activeTab {
            if force || gistFileNameInput.isEmpty {
                gistFileNameInput = tab.fileURL.lastPathComponent
            }
        }
    }

    private func publishActiveOrCustomGist() async {
        let content: String
        let sourceRel: String?
        if gistSourceMode == 0 {
            guard let tab = workspace.activeTab else { return }
            guard !tab.isReadOnlyLargeFile, !tab.requiresDiskReview else {
                errorNotice = preferences.tr(
                    "Không thể xuất bản tệp chỉ đọc cỡ lớn hoặc đang chờ duyệt khôi phục.",
                    "Cannot publish a read-only large file or a tab requiring disk review."
                )
                return
            }
            guard !GitHubGistAndCollabService.isSensitiveOrSymlinkFile(tab.fileURL, in: workspace) else {
                errorNotice = preferences.tr(
                    "SecretGuard chặn xuất bản tệp nhạy cảm hoặc symlink lên Gist.",
                    "SecretGuard blocked publishing sensitive file or symbolic link to Gist."
                )
                return
            }
            content = tab.content
            sourceRel = workspace.relativePathIfInsideRoot(tab.fileURL) ?? WorkspaceManager.canonicalPath(tab.fileURL)
        } else {
            content = gistSnippetInput
            sourceRel = nil
        }

        if let created = await collabService.publishGist(
            description: gistDescriptionInput,
            isPublic: gistIsPublic,
            fileName: gistFileNameInput,
            content: content,
            sourceRelativePath: sourceRel
        ) {
            lastPublishedGist = created
            errorNotice = nil
            actionNotice = preferences.tr(
                "Đã tạo Gist \(gistFileNameInput) thành công.",
                "Published Gist \(gistFileNameInput) successfully."
            )
        }
    }

    private func importGistFileWithCheckpoint(_ file: GitHubGistFile) async {
        guard !isImportingGistFile, !workspace.isApplyingAgentCheckpoint else { return }
        guard !file.isTruncated else {
            errorNotice = preferences.tr(
                "GitHub đã cắt bớt nội dung tệp Gist này. Không thể nhập tệp không đầy đủ.",
                "Cannot import a truncated Gist file because its content is incomplete."
            )
            return
        }
        let maxGistImportBytes = 2 * 1024 * 1024
        guard file.content.utf8.count <= maxGistImportBytes else {
            errorNotice = preferences.tr(
                "Nội dung tệp Gist vượt quá giới hạn 2 MiB.",
                "Gist file content exceeds the 2 MiB text import limit."
            )
            return
        }
        guard !file.content.utf8.contains(0) else {
            errorNotice = preferences.tr(
                "Từ chối nhập tệp Gist chứa ký tự NUL (nội dung nhị phân).",
                "Rejected Gist file containing NUL bytes (binary content)."
            )
            return
        }
        guard let safeName = GitHubGistCore.sanitizeGistFileName(file.filename),
              AgentFilePatchEngine.isSafeRelativePath(safeName),
              !AgentContextSecretGuard.isSensitivePath(safeName) else {
            errorNotice = preferences.tr(
                "Từ chối tên tệp Gist không an toàn hoặc nhạy cảm: \(file.filename)",
                "Rejected unsafe or sensitive Gist filename: \(file.filename)"
            )
            return
        }

        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetURL: URL
        do {
            targetURL = try ProjectFileAccess.target(safeName, root: workspace.rootURL)
        } catch {
            errorNotice = error.localizedDescription
            return
        }

        if GitHubGistAndCollabService.isLeafSymbolicLink(targetURL) {
            errorNotice = preferences.tr("Từ chối ghi đè liên kết tượng trưng (symlink): \(safeName)", "Refused to overwrite symbolic link: \(safeName)")
            return
        }
        if Self.isDirectoryViaLstat(targetURL.path) {
            errorNotice = preferences.tr("Từ chối ghi đè vì \(safeName) đang là thư mục.", "Refused to overwrite because \(safeName) is a directory.")
            return
        }
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else {
            errorNotice = preferences.tr("Đường dẫn nhập Gist vượt ngoài thư mục gốc workspace.", "Gist import path escapes canonical workspace root.")
            return
        }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            errorNotice = preferences.tr("SecretGuard chặn nhập tệp nhạy cảm: \(safeName)", "SecretGuard blocked importing sensitive file: \(safeName)")
            return
        }

        let targetCanonLower = targetCanon.lowercased()
        if let conflictingTab = workspace.openTabs.first(where: {
            WorkspaceManager.canonicalPath($0.fileURL).lowercased() == targetCanonLower
                && ($0.isReadOnlyLargeFile || $0.requiresDiskReview)
        }) {
            errorNotice = preferences.tr(
                "Tệp \(conflictingTab.title) đang chỉ đọc hoặc chờ duyệt khôi phục.",
                "Open tab \(conflictingTab.title) is read-only or requires disk review."
            )
            return
        }

        guard workspace.saveAllTabs() else {
            errorNotice = preferences.tr(
                "Không thể lưu các tab đang mở trước khi tạo Checkpoint.",
                "Could not save open tabs before creating atomic checkpoint."
            )
            return
        }

        guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon,
              !GitHubGistAndCollabService.isLeafSymbolicLink(targetURL),
              !Self.isDirectoryViaLstat(targetURL.path) else {
            errorNotice = preferences.tr(
                "Workspace hoặc tệp đích đã thay đổi; đã hủy nhập Gist.",
                "Workspace or target file changed; aborted Gist import."
            )
            return
        }

        let existingBefore: String?
        do {
            existingBefore = try ProjectFileAccess.text(at: targetURL)
        } catch {
            errorNotice = error.localizedDescription
            return
        }

        isImportingGistFile = true
        defer { isImportingGistFile = false }

        do {
            let change = ProjectFileChange(path: resolvedRel, before: existingBefore, after: file.content)
            try await projectAgent.applyVPSChanges(
                [change],
                label: "Import Gist: \(resolvedRel)",
                workspace: workspace
            )
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else { return }
            let alreadyOpen = workspace.openTabs.contains {
                WorkspaceManager.canonicalPath($0.fileURL).lowercased() == targetCanonLower
            }
            if !alreadyOpen {
                workspace.openFile(at: targetURL)
            }
            errorNotice = nil
            actionNotice = preferences.tr(
                "Đã nhập \(resolvedRel) vào Workspace kèm Checkpoint an toàn.",
                "Imported \(resolvedRel) into Workspace with an atomic rollback checkpoint."
            )
        } catch {
            errorNotice = error.localizedDescription
        }
    }

    // MARK: - Date Formatting

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private func formatShortDate(_ date: Date) -> String {
        GitProStudioSheet.shortDateFormatter.string(from: date)
    }
}

private struct GitProCacheObserverModifier: ViewModifier {
    let activeTabContent: String
    let oldVersionID: String
    let newVersionID: String
    let snapshotCount: Int
    let selectedIgnorePresetIDs: Set<String>
    let existingGitIgnoreContent: String
    let shareablePairURL: String
    let onActiveContentChanged: () -> Void
    let onVersionSelectionChanged: () -> Void
    let onSnapshotCountChanged: () -> Void
    let onIgnoreInputChanged: () -> Void
    let onPairURLChanged: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: activeTabContent) { _ in
                onActiveContentChanged()
            }
            .onChange(of: oldVersionID) { _ in
                onVersionSelectionChanged()
            }
            .onChange(of: newVersionID) { _ in
                onVersionSelectionChanged()
            }
            .onChange(of: snapshotCount) { _ in
                onSnapshotCountChanged()
            }
            .onChange(of: selectedIgnorePresetIDs) { _ in
                onIgnoreInputChanged()
            }
            .onChange(of: existingGitIgnoreContent) { _ in
                onIgnoreInputChanged()
            }
            .onChange(of: shareablePairURL) { _ in
                onPairURLChanged()
            }
    }
}
