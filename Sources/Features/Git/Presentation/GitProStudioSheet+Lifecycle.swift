import Darwin
import Foundation
import SwiftUI
import UIKit

extension GitProStudioSheet {
    // MARK: - Lifecycle & Helpers

    func bootstrapInitialData() {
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

    var activeAlertTitle: String {
        switch activeAlert {
        case .commitMutation:
            return preferences.tr("Xác nhận thao tác Git", "Confirm Git Operation")
        case .dropStash:
            return preferences.tr("Xóa Stash vĩnh viễn?", "Drop Stash Permanently?")
        case nil:
            return ""
        }
    }

    static func isDirectoryViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    func handleTabSelectionChange(_ tab: StudioTab) {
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

    func statusBannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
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
    var activeValidatedWorkspaceFile: (tab: OpenTab, relativePath: String, canonicalPath: String)? {
        guard let tab = workspace.activeTab,
              let validated = GitHubGistAndCollabService.validatedWorkspaceFile(tab.fileURL, in: workspace) else {
            return nil
        }
        return (tab: tab, relativePath: validated.relativePath, canonicalPath: validated.canonicalPath)
    }

    /// Strict relative path inside workspace root (nil if no tab or tab lies outside workspace root — zero lastPathComponent fallback).
    var activeStrictRelativePath: String? {
        guard let tab = workspace.activeTab else { return nil }
        return workspace.relativePathIfInsideRoot(tab.fileURL)
    }

    var isActiveTabSensitiveOrSymlink: Bool {
        guard let tab = workspace.activeTab else { return false }
        return GitHubGistAndCollabService.isSensitiveOrSymlinkFile(tab.fileURL, in: workspace)
    }

    var isSSHMounted: Bool {
        collabService.boundRemoteDirectory(workspace: workspace, sshService: sshService) != nil
    }

    var openTabWithMergeConflicts: OpenTab? {
        if let active = workspace.activeTab, GitMergeConflictCore.hasConflictMarkers(active.content) {
            return active
        }
        return workspace.openTabs.first(where: { GitMergeConflictCore.hasConflictMarkers($0.content) })
    }

    var mergeConflictTargetTab: OpenTab? {
        openTabWithMergeConflicts ?? workspace.activeTab
    }

    func applyResolvedMergeContent(_ resolvedText: String, for tab: OpenTab) async {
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
                "Refused to apply merge resolution to symbolic link: {0}", values: ["\(tab.title)"])
            return
        }

        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        if let validated = GitHubGistAndCollabService.validatedWorkspaceFile(tab.fileURL, in: workspace) {
            guard await workspace.saveAllTabsAsync(),
                  WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else {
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
                    "Resolved 3-way merge conflicts in {0} with a safe checkpoint.", values: ["\(tab.title)"])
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
                    "Refused to write through an unsafe path or symlink chain: {0}", values: ["\(tab.title)"])
                return
            }
            guard await workspace.saveAllTabsAsync(),
                  WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else {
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
            "Updated {0} with resolved merge content.", values: ["\(tab.title)"])
    }

    func handleAskAIMerge(fileName: String, block: GitMergeConflictBlock) {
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
}
