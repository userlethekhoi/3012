import SwiftUI
import UIKit

extension LeftExplorerDrawer {
    // MARK: - 3. Git & GitHub Source Control Section (Phase 2)
    @ViewBuilder
    func gitSourceControlSection(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // GitHub Account Status & Quick Hub
                VStack(alignment: .leading, spacing: 6) {
                    if let acc = githubAuth.activeAccount {
                        HStack(spacing: 8) {
                            Image(systemName: acc.hasPrivateRepoAccess ? "checkmark.shield.fill" : "person.crop.circle.badge.checkmark")
                                .font(.system(size: 15))
                                .foregroundColor(.green)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("@\(acc.login)")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(Color(hex: palette.foreground))
                                Text(acc.hasPrivateRepoAccess
                                     ? preferences.tr("Private & Public Repo • \(acc.scopesSummary)", "Private & Public Repos • {0}", values: ["\(acc.scopesSummary)"])
                                     : preferences.tr("Public Repo only (\(acc.scopesSummary))", "Public Repos only ({0})", values: ["\(acc.scopesSummary)"]))
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(2)
                            }
                            Spacer()
                            Button {
                                onOpenGitHubSheet(0)
                            } label: {
                                Text(preferences.tr("Đổi", "Switch"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(Color(hex: palette.editorBackground))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .cornerRadius(5)
                            }
                            .buttonStyle(.plain)
                        }

                        HStack(spacing: 6) {
                            Button {
                                onOpenGitHubSheet(1)
                            } label: {
                                Label(preferences.tr("Kho Repo", "Repos"), systemImage: "folder.badge.person.crop")
                                    .font(.system(size: 13, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color(hex: palette.editorBackground))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .cornerRadius(10)
                            }
                            .buttonStyle(.plain)

                            Button {
                                onOpenGitHubSheet(2)
                            } label: {
                                Label(preferences.tr("Publish / PR", "Publish / PR"), systemImage: "arrow.up.forward.app")
                                    .font(.system(size: 13, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color(hex: palette.editorBackground))
                                    .foregroundColor(Color(hex: palette.accent))
                                    .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Button {
                            onOpenGitHubSheet(0)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "key.fill")
                                    .font(.system(size: 14))
                                    .foregroundColor(Color(hex: palette.foreground))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(preferences.tr("Kết nối Tài khoản GitHub", "Connect GitHub Account"))
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundColor(Color(hex: palette.foreground))
                                    Text(preferences.tr("1-chạm để đọc Private Repo, Pull & Push", "1-tap for Private Repos, Pull & Push"))
                                        .font(.system(size: 13))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                            .padding(8)
                            .background(Color(hex: palette.editorBackground))
                            .cornerRadius(7)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(7)
                .background(Color(hex: palette.currentLineBackground))
                .cornerRadius(7)

                if !gitService.statusBanner.isEmpty {
                    Text(gitService.statusBanner)
                        .font(.system(size: 13))
                        .foregroundColor(Color(hex: palette.accent))
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(hex: palette.currentLineBackground))
                        .cornerRadius(10)
                }

                // Commit, Pull & Push Box
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Menu {
                            if !remoteBranches.isEmpty {
                                Section(preferences.tr("Nhánh GitHub Remote", "GitHub Remote Branches")) {
                                    ForEach(remoteBranches, id: \.self) { branch in
                                        Button {
                                            gitService.selectBranch(branch, workspaceRoot: workspace.rootURL)
                                        } label: {
                                            if branch == gitService.currentBranch {
                                                Label(branch, systemImage: "checkmark")
                                            } else {
                                                Text(branch)
                                            }
                                        }
                                    }
                                }
                                Divider()
                            }
                            Button {
                                guard !vaultService.isLocked, !isLoadingBranches, !isRunningGitAction else { return }
                                isLoadingBranches = true
                                Task {
                                    defer { isLoadingBranches = false }
                                    remoteBranches = await gitService.fetchRemoteBranches()
                                }
                            } label: {
                                Label(preferences.tr("Tải danh sách Branch từ GitHub", "Fetch Branches from GitHub"), systemImage: "arrow.clockwise")
                            }
                            .disabled(vaultService.isLocked || isLoadingBranches || isRunningGitAction)
                            Button {
                                guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
                                newBranchNameInput = ""
                                showCreateBranchAlert = true
                            } label: {
                                Label(preferences.tr("Tạo Branch mới...", "Create New Branch..."), systemImage: "plus.circle")
                            }
                            .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy)
                        } label: {
                            HStack(spacing: 4) {
                                Label(L10n.tr("Nhánh: \(gitService.currentBranch)", "Branch: {0}", values: ["\(gitService.currentBranch)"]), systemImage: "arrow.triangle.branch")
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.foreground))
                                if isLoadingBranches {
                                    ProgressView().scaleEffect(0.6)
                                } else {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                            }
                        }

                        Spacer()

                        if gitService.aheadCount > 0 || gitService.behindCount > 0 {
                            HStack(spacing: 4) {
                                if gitService.aheadCount > 0 {
                                    Text("↑\(gitService.aheadCount)")
                                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                                        .foregroundColor(.green)
                                }
                                if gitService.behindCount > 0 {
                                    Text("↓\(gitService.behindCount)")
                                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                                        .foregroundColor(.orange)
                                }
                            }
                        }

                        Button {
                            guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
                            let root = workspace.rootURL
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
                                guard workspace.rootURL == root else { return }
                                let validPaths = Set(gitService.changedFiles.map(\.relativePath))
                                selectedGitPaths = selectedGitPaths.intersection(validPaths)
                                if sshService.remoteDirectoryBound(to: root) == nil && !gitService.remoteOriginURL.isEmpty {
                                    await gitService.refreshRemoteDivergence(workspaceRoot: root)
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 13))
                        }
                        .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy)
                    }

                    if !gitService.remoteOriginURL.isEmpty {
                        Text(gitService.remoteOriginURL)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    TextField(L10n.tr("Nội dung commit…", "Commit message..."), text: $commitMessageInput)
                        .font(.subheadline).frame(minHeight: 32)
                        .padding(7)
                        .background(Color(hex: palette.editorBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(10)

                    let isGitActionLocked = vaultService.isLocked || isRunningGitAction || gitService.isBusy

                    Group {
                        Button {
                            guard !isGitActionLocked else { return }
                            StudioKeyboardDismiss.dismiss()
                            let root = workspace.rootURL
                            let msg = commitMessageInput
                            let staged = selectedGitPaths.intersection(Set(gitService.changedFiles.map(\.relativePath)))
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                guard await workspace.saveAllTabsAsync(allowed: { !vaultService.isLocked }),
                                      workspace.rootURL == root else { return }
                                let ok = await gitService.commitAll(
                                    message: msg,
                                    workspaceRoot: root,
                                    sshService: sshService,
                                    selectedPaths: staged.isEmpty ? nil : staged
                                )
                                guard ok, workspace.rootURL == root else { return }
                                commitMessageInput = ""
                                selectedGitPaths.removeAll()
                                workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                            }
                        } label: {
                            let stagedCount = selectedGitPaths.intersection(Set(gitService.changedFiles.map(\.relativePath))).count
                            Label(
                                stagedCount > 0
                                    ? preferences.tr("Commit (\(stagedCount))", "Commit ({0})", values: ["\(stagedCount)"])
                                    : L10n.tr("Commit tất cả", "Commit All", zh: "全部提交", ja: "すべてコミット", ko: "모두 커밋", ru: "Коммит всех", es: "Confirmar todo"),
                                systemImage: "checkmark.circle.fill"
                            )
                                .font(.system(size: 13, weight: .bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Color(hex: palette.foreground))
                                .foregroundColor(Color(hex: palette.editorBackground))
                                .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                        .disabled(isGitActionLocked)
                        .opacity(isGitActionLocked ? 0.55 : 1.0)

                    }
                    HStack(spacing: 8) {
                        Button {
                            guard !isGitActionLocked else { return }
                            let root = workspace.rootURL
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                if let boundRemote = sshService.remoteDirectoryBound(to: root) {
                                    guard sshService.isConnected, !appInteractions.isLocked() else { return }
                                    let res = await sshService.executeGitCommandOnVPS(
                                        ["pull", "--rebase"],
                                        in: boundRemote,
                                        githubToken: githubAuth.activeToken
                                    )
                                    guard workspace.rootURL == root else { return }
                                    gitService.statusBanner = res.output
                                    await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
                                } else {
                                    let ok = await gitService.pullFromGitHub(into: root, workspace: workspace)
                                    if ok && workspace.rootURL == root {
                                        workspace.reloadTree()
                                        workspace.reloadOpenTabsFromDisk()
                                        workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                    }
                                }
                            }
                        } label: {
                            Label(L10n.tr("Kéo về", "Pull"), systemImage: "icloud.and.arrow.down")
                                .font(.system(size: 13, weight: .bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                        .disabled(isGitActionLocked)
                        .opacity(isGitActionLocked ? 0.55 : 1.0)

                        Button {
                            guard !isGitActionLocked else { return }
                            StudioKeyboardDismiss.dismiss()
                            let root = workspace.rootURL
                            let msg = commitMessageInput
                            let staged = selectedGitPaths.intersection(Set(gitService.changedFiles.map(\.relativePath)))
                            if let boundRemote = sshService.remoteDirectoryBound(to: root) {
                                guard sshService.isConnected else { return }
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
                                    guard sshService.isConnected,
                                          await workspace.saveAllTabsAsync(allowed: { !vaultService.isLocked }),
                                          workspace.rootURL == root else { return }
                                    let trimmedMsg = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !trimmedMsg.isEmpty {
                                        let committed = await gitService.commitAll(
                                            message: trimmedMsg,
                                            workspaceRoot: root,
                                            sshService: sshService,
                                            selectedPaths: staged.isEmpty ? nil : staged
                                        )
                                        guard committed, workspace.rootURL == root else { return }
                                        commitMessageInput = ""
                                        selectedGitPaths.removeAll()
                                        workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                    }
                                    guard sshService.isConnected,
                                          !appInteractions.isLocked(),
                                          workspace.rootURL == root else { return }
                                    let res = await sshService.executeGitCommandOnVPS(
                                        ["push"],
                                        in: boundRemote,
                                        githubToken: githubAuth.activeToken
                                    )
                                    guard workspace.rootURL == root else { return }
                                    gitService.statusBanner = res.output
                                    await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
                                }
                            } else {
                                if gitService.resolvedGitHubToken.isEmpty {
                                    gitService.statusBanner = preferences.tr(
                                        "Kết nối tài khoản GitHub để Push trực tiếp lên repository của bạn.",
                                        "Connect your GitHub account to push directly to your repository."
                                    )
                                    onOpenGitHubSheet(0)
                                    return
                                }
                                if gitService.remoteOriginURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    gitService.statusBanner = preferences.tr(
                                        "Workspace chưa gắn GitHub repository — hãy Publish lên GitHub.",
                                        "This workspace has no GitHub remote yet — publish it to GitHub."
                                    )
                                    onOpenGitHubSheet(2)
                                    return
                                }
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
                                    guard await workspace.saveAllTabsAsync(allowed: { !vaultService.isLocked }),
                                          workspace.rootURL == root else { return }
                                    let ok = await gitService.pushToGitHubREST(workspaceRoot: root, commitMessage: msg)
                                    guard ok, workspace.rootURL == root else { return }
                                    if !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        commitMessageInput = ""
                                    }
                                    selectedGitPaths.removeAll()
                                    workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                }
                            }
                        } label: {
                            Label(L10n.tr("Đẩy lên", "Push"), systemImage: "arrow.up.to.line")
                                .font(.system(size: 13, weight: .bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                        .disabled(isGitActionLocked)
                        .opacity(isGitActionLocked ? 0.55 : 1.0)
                    }

                    if gitService.lastPushRejectedNonFastForward && sshService.remoteDirectoryBound(to: workspace.rootURL) == nil {
                        HStack(spacing: 6) {
                            Button {
                                guard !isGitActionLocked else { return }
                                let root = workspace.rootURL
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
                                    let ok = await gitService.pullFromGitHub(into: root, workspace: workspace)
                                    if ok && workspace.rootURL == root {
                                        workspace.reloadTree()
                                        workspace.reloadOpenTabsFromDisk()
                                        workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                    }
                                }
                            } label: {
                                Label(preferences.tr("Pull Trước", "Pull First"), systemImage: "icloud.and.arrow.down")
                                    .font(.system(size: 13, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color.orange.opacity(0.22))
                                    .foregroundColor(.orange)
                                    .cornerRadius(5)
                            }
                            .buttonStyle(.plain)
                            .disabled(isGitActionLocked)
                            .opacity(isGitActionLocked ? 0.55 : 1.0)

                            Button {
                                guard !isGitActionLocked else { return }
                                let root = workspace.rootURL
                                let msg = commitMessageInput
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
                                    guard await workspace.saveAllTabsAsync(allowed: { !vaultService.isLocked }),
                                          workspace.rootURL == root else { return }
                                    let ok = await gitService.pushToGitHubREST(workspaceRoot: root, commitMessage: msg, force: true)
                                    guard ok, workspace.rootURL == root else { return }
                                    commitMessageInput = ""
                                    selectedGitPaths.removeAll()
                                    workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                }
                            } label: {
                                Label(L10n.tr("Ép đẩy lên", "Force Push"), systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color.red.opacity(0.22))
                                    .foregroundColor(.red)
                                    .cornerRadius(5)
                            }
                            .buttonStyle(.plain)
                            .disabled(isGitActionLocked)
                            .opacity(isGitActionLocked ? 0.55 : 1.0)
                        }
                    }
                }

                Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                // Changed Files List
                HStack {
                    Text(preferences.tr("THAY ĐỔI (\(gitService.changedFiles.count))", "CHANGES ({0})", values: ["\(gitService.changedFiles.count)"]))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    Spacer()
                    if !gitService.changedFiles.isEmpty {
                        Button {
                            let all = Set(gitService.changedFiles.map(\.relativePath))
                            if selectedGitPaths.intersection(all).count == all.count {
                                selectedGitPaths.removeAll()
                            } else {
                                selectedGitPaths = all
                            }
                        } label: {
                            let selectedCount = selectedGitPaths.intersection(Set(gitService.changedFiles.map(\.relativePath))).count
                            Text(selectedCount == gitService.changedFiles.count
                                 ? preferences.tr("Bỏ chọn (\(selectedCount))", "Clear ({0})", values: ["\(selectedCount)"])
                                 : L10n.tr("Chọn tất cả", "Select all", zh: "全选", ja: "すべて選択", ko: "모두 선택", ru: "Выбрать все", es: "Seleccionar todo"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Color(hex: palette.accent))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if isRunningGitAction || gitService.isBusy {
                    ProgressView().frame(maxWidth: .infinity)
                } else if gitService.changedFiles.isEmpty && gitService.statusBanner.isEmpty {
                    Label(L10n.tr("Không có thay đổi", "No changes", zh: "无更改", ja: "変更なし", ko: "변경 사항 없음", ru: "Нет изменений", es: "Sin cambios"), systemImage: "checkmark.circle")
                        .font(.subheadline).foregroundColor(Color(hex: palette.foreground))
                }
                ForEach(gitService.changedFiles) { item in
                    let statusColor: Color = {
                        if let hex = item.diffKind.colorHex(isDark: palette.isDark) {
                            return Color(hex: hex)
                        }
                        return Color(hex: palette.foreground)
                    }()
                    let isSelected = selectedGitPaths.contains(item.relativePath)

                    HStack(spacing: 6) {
                        Button {
                            if isSelected {
                                selectedGitPaths.remove(item.relativePath)
                            } else {
                                selectedGitPaths.insert(item.relativePath)
                            }
                        } label: {
                            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                .font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
                                .foregroundColor(isSelected ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground))
                        }
                        .buttonStyle(.plain)

                        .accessibilityLabel(item.relativePath)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])

                        Text(item.statusBadge)
                            .font(.system(size: 13, weight: .black, design: .monospaced))
                            .foregroundColor(statusColor)
                            .frame(width: 15)

                        Button {
                            selectedGitDiffText = gitService.diffPreview(for: item.relativePath, workspaceRoot: workspace.rootURL)
                        } label: {
                            Text(item.relativePath)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundColor(statusColor)
                                .strikethrough(item.diffKind.isStrikethrough, color: statusColor)
                                .truncationMode(.middle)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if item.addedLines > 0 || item.removedLines > 0 {
                            HStack(spacing: 3) {
                                if item.addedLines > 0 {
                                    Text("+\(item.addedLines)")
                                        .foregroundColor(Color(hex: palette.isDark ? "#73C991" : "#1A7F37"))
                                }
                                if item.removedLines > 0 {
                                    Text("-\(item.removedLines)")
                                        .foregroundColor(Color(hex: palette.isDark ? "#F14C4C" : "#CF222E"))
                                }
                            }
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        }

                        Button {
                            guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
                            let root = workspace.rootURL
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                if item.diffKind == .deleted {
                                    guard await workspace.awaitBaseline(workspace.projectEpoch),
                                          workspace.rootURL == root, !vaultService.isLocked else { return }
                                    workspace.restoreDeletedFile(at: root.appendingPathComponent(item.relativePath))
                                    await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
                                } else {
                                    await gitService.discardChanges(for: item.relativePath, workspaceRoot: root)
                                    guard workspace.rootURL == root else { return }
                                    let targetURL = root.appendingPathComponent(item.relativePath)
                                    workspace.reloadTabFromDisk(at: targetURL)
                                    if !FileManager.default.fileExists(atPath: targetURL.path) {
                                        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
                                        if let tabIdx = workspace.openTabs.firstIndex(where: { WorkspaceManager.canonicalPath($0.fileURL) == targetCanon }) {
                                            workspace.openTabs[tabIdx].savedContent = workspace.openTabs[tabIdx].content
                                            workspace.openTabs[tabIdx].isRecoveredDraft = false
                                            let tabID = workspace.openTabs[tabIdx].id
                                            workspace.closeTab(tabID)
                                        }
                                    }
                                    workspace.clearDeletedGhostEntry(relativePath: item.relativePath)
                                    workspace.reloadTree()
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 13))
                                .foregroundColor(statusColor)
                        }
                        .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy)
                    }
                    .padding(.vertical, 3)
                }

                if let diff = selectedGitDiffText {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L10n.tr("Xem trước thay đổi", "Diff Preview")).font(.system(size: 13, weight: .bold)).foregroundColor(Color(hex: palette.accent))
                            Spacer()
                            Button(L10n.tr("Ẩn", "Hide")) { selectedGitDiffText = nil }.font(.system(size: 13))
                        }
                        Text(diff)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                    }
                    .padding(6)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(10)
                }

                Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                // Clone GitHub Repo (Auth handled automatically via GitHubAccountService)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.tr("CLONE TỪ GITHUB", "Clone from GitHub"))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                        Spacer()
                        Button {
                            onOpenGitHubSheet(1)
                        } label: {
                            Text(preferences.tr("Chọn từ Kho Repo ↗", "Browse Repos ↗"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Color(hex: palette.foreground))
                        }
                        .buttonStyle(.plain)
                    }

                    TextField(L10n.tr("owner/repo hoặc link GitHub...", "owner/repo or GitHub link"), text: $cloneRepoInput)
                        .font(.system(size: 13))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(6)
                        .background(Color(hex: palette.editorBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(10)

                    Button {
                        guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
                        let repoStr = cloneRepoInput
                        isRunningGitAction = true
                        Task {
                            defer { isRunningGitAction = false }
                            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                            if let clonedURL = await gitService.cloneGitHubRepository(repoInput: repoStr, into: docs) {
                                guard !vaultService.isLocked else { return }
                                workspace.switchWorkspaceFolder(to: clonedURL)
                                liveServer.updateRootDirectory(clonedURL)
                                cloneRepoInput = ""
                            }
                        }
                    } label: {
                        Label((isRunningGitAction || gitService.isBusy) ? L10n.tr("Đang tải...", "Loading…") : L10n.tr("Clone & Mở Project", "Clone and open project"), systemImage: "icloud.and.arrow.down")
                            .font(.system(size: 13, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(10)
                    }
                    .buttonStyle(.plain)
                    .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy || cloneRepoInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(10)
        }
        .studioTapToDismissKeyboard()
    }
}
