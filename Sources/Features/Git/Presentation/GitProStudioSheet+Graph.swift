import Darwin
import Foundation
import SwiftUI
import UIKit

extension GitProStudioSheet {
    // MARK: - Tab 0: Visual Commit Graph (#16)

    @ViewBuilder
    func commitGraphTab(palette: IDEColorPalette) -> some View {
        let native = !isSSHMounted && NativeGit.exists(workspace.rootURL)
        let commits = collabService.graphCommits
        let railMeta = computeGraphRailMetadata(for: commits)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: (native || isSSHMounted) && !collabService.isUsingLocalFallbackGraph ? "arrow.triangle.branch" : "clock.arrow.circlepath")
                    .foregroundColor((native || isSSHMounted) && !collabService.isUsingLocalFallbackGraph ? .blue : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(native ? "Git Native" : isSSHMounted && !collabService.isUsingLocalFallbackGraph
                         ? preferences.tr("Đồ thị Git SSH (Topo-Order)", "SSH Git Commit Graph (Topo-Order)")
                         : preferences.tr("Lịch sử Snapshot cục bộ (Fallback)", "Local Snapshot Graph (Fallback)"))
                        .font(.system(size: 13, weight: .semibold))
                    if let remoteDir = collabService.boundRemoteDirectory(workspace: workspace, sshService: sshService) {
                        Text(remoteDir)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else if !native {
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
                    actionNotice = preferences.tr("Đã copy SHA \(commit.shortSHA).", "Copied SHA {0}.", values: ["\(commit.shortSHA)"])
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
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled((!canMutateRemote && !NativeGit.exists(workspace.rootURL)) || isLoadingCommitDiff)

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
                    Label(L10n.tr("Áp dụng commit", "Cherry-Pick"), systemImage: "arrow.triangle.branch")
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
                    Label(L10n.tr("Hoàn nguyên", "Revert"), systemImage: "arrow.uturn.backward")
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

    func executeCommitMutation(_ pending: PendingCommitMutation) async {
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
}
