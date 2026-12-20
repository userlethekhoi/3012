import Darwin
import Foundation
import SwiftUI
import UIKit

extension GitProStudioSheet {
    // MARK: - Tab 2: Git Stash Manager & .gitignore Generator (#18)

    @ViewBuilder
    func stashAndGitIgnoreTab(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            Picker(L10n.tr("Chế độ cất tạm", "Stash Submode"), selection: $stashSubMode) {
                Text(L10n.tr("Cất tạm Git", "Git Stash")).tag(0)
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
                            Text(L10n.tr("Đẩy lên", "Push"))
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
                                    Label(L10n.tr("Áp dụng", "Apply"), systemImage: "tray.and.arrow.up.fill")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isRunningStashAction)

                                Button {
                                    Task { await performStashAction(.pop, ref: entry.ref) }
                                } label: {
                                    Label(L10n.tr("Lấy ra", "Pop"), systemImage: "arrow.uturn.backward")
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
                                    Label(L10n.tr("Xóa bản cất", "Drop"), systemImage: "trash")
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

    func performStashAction(_ action: GitStashAction, ref: String? = nil, message: String? = nil) async {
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

    func recomputeGitIgnorePreviewCache() {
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
                        "{0} selected ({1} shown)", values: ["\(selectedIgnorePresetIDs.count)", "\(filteredIgnorePresets.count)"]))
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
                            Text(L10n.tr("+\(cachedGitIgnoreAddedCount) quy tắc", "+{0} rules", values: ["\(cachedGitIgnoreAddedCount)"]))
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

    func refreshExistingGitIgnore() {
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
                "Open tab {0} is read-only or requires disk review.", values: ["\(conflictingTab.title)"])
            return
        }

        guard await workspace.saveAllTabsAsync() else {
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
}
