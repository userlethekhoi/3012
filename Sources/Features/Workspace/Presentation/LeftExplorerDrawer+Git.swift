import SwiftUI
import UIKit

extension LeftExplorerDrawer {
    // MARK: - 3. Git & GitHub Source Control Section (Phase 2)
    @ViewBuilder
    func gitSourceControlSection(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                // GitHub Account Status & Quick Hub
                VStack(alignment: .leading, spacing: 6) {
                    if let acc = githubAuth.activeAccount {
                        HStack(spacing: 8) {
                            Image(systemName: acc.hasPrivateRepoAccess ? "checkmark.shield.fill" : "person.crop.circle.badge.checkmark")
                                .font(.system(size: 15))
                                .foregroundColor(.green)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("@\(acc.login)")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(Color(hex: palette.foreground))
                                Text(acc.hasPrivateRepoAccess
                                     ? preferences.tr("Private & Public Repo • \(acc.scopesSummary)", "Private & Public Repos • \(acc.scopesSummary)")
                                     : preferences.tr("Public Repo only (\(acc.scopesSummary))", "Public Repos only (\(acc.scopesSummary))"))
                                    .font(.system(size: 9.5))
                                    .foregroundColor(.green)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                onOpenGitHubSheet(0)
                            } label: {
                                Text(preferences.tr("Đổi", "Switch"))
                                    .font(.system(size: 10, weight: .semibold))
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
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color.purple.opacity(0.22))
                                    .foregroundColor(.purple)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)

                            Button {
                                onOpenGitHubSheet(2)
                            } label: {
                                Label(preferences.tr("Publish / PR", "Publish / PR"), systemImage: "arrow.up.forward.app")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color(hex: palette.editorBackground))
                                    .foregroundColor(Color(hex: palette.accent))
                                    .cornerRadius(6)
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
                                    .foregroundColor(.purple)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(preferences.tr("Kết nối Tài khoản GitHub", "Connect GitHub Account"))
                                        .font(.system(size: 11.5, weight: .bold))
                                        .foregroundColor(Color(hex: palette.foreground))
                                    Text(preferences.tr("1-chạm để đọc Private Repo, Pull & Push", "1-tap for Private Repos, Pull & Push"))
                                        .font(.system(size: 9.5))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                            .padding(8)
                            .background(Color.purple.opacity(0.14))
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
                        .font(.system(size: 11))
                        .foregroundColor(Color(hex: palette.accent))
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(hex: palette.currentLineBackground))
                        .cornerRadius(6)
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
                                Label("Branch: \(gitService.currentBranch)", systemImage: "arrow.triangle.branch")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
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
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.green)
                                }
                                if gitService.behindCount > 0 {
                                    Text("↓\(gitService.behindCount)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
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
                            Image(systemName: "arrow.clockwise").font(.system(size: 11))
                        }
                        .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy)
                    }

                    if !gitService.remoteOriginURL.isEmpty {
                        Text(gitService.remoteOriginURL)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    TextField("Commit message...", text: $commitMessageInput)
                        .font(.system(size: 12))
                        .padding(7)
                        .background(Color(hex: palette.editorBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(6)

                    let isGitActionLocked = vaultService.isLocked || isRunningGitAction || gitService.isBusy

                    HStack(spacing: 5) {
                        Button {
                            guard !isGitActionLocked else { return }
                            StudioKeyboardDismiss.dismiss()
                            guard workspace.saveAllTabs() else { return }
                            let root = workspace.rootURL
                            let msg = commitMessageInput
                            let staged = selectedGitPaths.intersection(Set(gitService.changedFiles.map(\.relativePath)))
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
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
                                    ? preferences.tr("Commit (\(stagedCount))", "Commit (\(stagedCount))")
                                    : "Commit All",
                                systemImage: "checkmark.circle.fill"
                            )
                                .font(.system(size: 10.5, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(Color(hex: palette.accent))
                                .foregroundColor(.white)
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                        .disabled(isGitActionLocked)
                        .opacity(isGitActionLocked ? 0.55 : 1.0)

                        Button {
                            guard !isGitActionLocked else { return }
                            let root = workspace.rootURL
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                if let boundRemote = sshService.remoteDirectoryBound(to: root) {
                                    guard sshService.isConnected, !BiometricVaultService.shared.isLocked else { return }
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
                            Label("Pull", systemImage: "icloud.and.arrow.down")
                                .font(.system(size: 10.5, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(6)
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
                                guard sshService.isConnected, workspace.saveAllTabs() else { return }
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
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
                                          !BiometricVaultService.shared.isLocked,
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
                                guard workspace.saveAllTabs() else { return }
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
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
                            Label("Push", systemImage: "arrow.up.to.line")
                                .font(.system(size: 10.5, weight: .bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.green.opacity(0.85))
                                .foregroundColor(.black)
                                .cornerRadius(6)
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
                                    .font(.system(size: 10, weight: .bold))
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
                                guard workspace.saveAllTabs() else { return }
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
                                    let ok = await gitService.pushToGitHubREST(workspaceRoot: root, commitMessage: msg, force: true)
                                    guard ok, workspace.rootURL == root else { return }
                                    commitMessageInput = ""
                                    selectedGitPaths.removeAll()
                                    workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                }
                            } label: {
                                Label("Force Push", systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10, weight: .bold))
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
                    Text(preferences.tr("THAY ĐỔI (\(gitService.changedFiles.count))", "CHANGES (\(gitService.changedFiles.count))"))
                        .font(.system(size: 10, weight: .bold))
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
                            Text(selectedGitPaths.isEmpty
                                 ? preferences.tr("Chọn từng file", "Select files")
                                 : preferences.tr("Bỏ chọn (\(selectedGitPaths.count))", "Clear (\(selectedGitPaths.count))"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(Color(hex: palette.accent))
                        }
                        .buttonStyle(.plain)
                    }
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
                                .font(.system(size: 11.5))
                                .foregroundColor(isSelected ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground))
                        }
                        .buttonStyle(.plain)

                        Text(item.statusBadge)
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                            .foregroundColor(statusColor)
                            .frame(width: 15)

                        Button {
                            selectedGitDiffText = gitService.diffPreview(for: item.relativePath, workspaceRoot: workspace.rootURL)
                        } label: {
                            Text(item.relativePath)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundColor(statusColor)
                                .strikethrough(item.diffKind.isStrikethrough, color: statusColor)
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
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        }

                        Button {
                            guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
                            let root = workspace.rootURL
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                if item.diffKind == .deleted {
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
                                .font(.system(size: 10.5))
                                .foregroundColor(statusColor)
                        }
                        .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy)
                    }
                    .padding(.vertical, 3)
                }

                if let diff = selectedGitDiffText {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Diff Preview").font(.system(size: 10, weight: .bold)).foregroundColor(Color(hex: palette.accent))
                            Spacer()
                            Button("Ẩn") { selectedGitDiffText = nil }.font(.system(size: 10))
                        }
                        Text(diff)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                    }
                    .padding(6)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(6)
                }

                Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                // Clone GitHub Repo (Auth handled automatically via GitHubAccountService)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("CLONE TỪ GITHUB")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                        Spacer()
                        Button {
                            onOpenGitHubSheet(1)
                        } label: {
                            Text(preferences.tr("Chọn từ Kho Repo ↗", "Browse Repos ↗"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.purple)
                        }
                        .buttonStyle(.plain)
                    }

                    TextField("owner/repo hoặc link GitHub...", text: $cloneRepoInput)
                        .font(.system(size: 11.5))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(6)
                        .background(Color(hex: palette.editorBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(6)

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
                        Label((isRunningGitAction || gitService.isBusy) ? "Đang tải..." : "Clone & Mở Project", systemImage: "icloud.and.arrow.down")
                            .font(.system(size: 11, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(6)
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
