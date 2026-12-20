import Darwin
import Foundation
import SwiftUI
import UIKit

extension GitProStudioSheet {
    // MARK: - Tab 4: GitHub Gists (#20)

    @ViewBuilder
    func githubGistsTab(palette: IDEColorPalette) -> some View {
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
                        Text(preferences.tr("GitHub: @\(acct.login)", "GitHub: @{0}", values: ["\(acct.login)"]))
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

                    Picker(L10n.tr("Mã nguồn", "Source"), selection: $gistSourceMode) {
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
                            "Source: {0} • {1} chars", values: ["\(activeStrictRelativePath ?? tab.title)", "\(tab.content.count)"]))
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
                                    guard !appInteractions.isLocked() else { return }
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
                        Label(preferences.tr("Gist của tôi (\(collabService.myGists.count))", "My Gists ({0})", values: ["\(collabService.myGists.count)"]), systemImage: "doc.text.magnifyingglass")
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
                                        Label(L10n.tr("Sao chép URL", "Copy URL"), systemImage: "doc.on.doc")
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

    func seedGistInputsFromActiveTab(force: Bool) {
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
                "Published Gist {0} successfully.", values: ["\(gistFileNameInput)"])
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
                "Rejected unsafe or sensitive Gist filename: {0}", values: ["\(file.filename)"])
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
            errorNotice = preferences.tr("Từ chối ghi đè liên kết tượng trưng (symlink): \(safeName)", "Refused to overwrite symbolic link: {0}", values: ["\(safeName)"])
            return
        }
        if Self.isDirectoryViaLstat(targetURL.path) {
            errorNotice = preferences.tr("Từ chối ghi đè vì \(safeName) đang là thư mục.", "Refused to overwrite because {0} is a directory.", values: ["\(safeName)"])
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
            errorNotice = preferences.tr("SecretGuard chặn nhập tệp nhạy cảm: \(safeName)", "SecretGuard blocked importing sensitive file: {0}", values: ["\(safeName)"])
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
                "Imported {0} into Workspace with an atomic rollback checkpoint.", values: ["\(resolvedRel)"])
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

    func formatShortDate(_ date: Date) -> String {
        GitProStudioSheet.shortDateFormatter.string(from: date)
    }
}
