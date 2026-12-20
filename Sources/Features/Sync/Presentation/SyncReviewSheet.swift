import SwiftUI

struct SyncReviewSheet: View {
    @ObservedObject var workspace: WorkspaceManager
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    @State private var confirmID: UUID?
    @State private var backups: [EditorSyncBackupSummary] = []
    @State private var showFilesSync = false

    private var selected: EditorSyncReview? {
        workspace.syncReviews.first { $0.id == selectedID } ?? workspace.syncReviews.first
    }
    var body: some View {
        CompatibleNavigationContainer {
            List {
                Section {
                    Text(L10n.tr(
                        "Bản nháp và thay đổi nhận về chưa tự ghi đè file. Duyệt từng thay đổi; bản xem trước cũ sẽ bị chặn nếu file/buffer đã đổi.",
                        "Drafts and incoming sync changes never overwrite files automatically. Review each item; stale previews are blocked if the file or buffer changed."
                    ))
                        .font(.footnote).foregroundColor(.secondary)
                    if let message = workspace.editorRecoveryMessage { Text(message).font(.footnote) }
                    if let error = workspace.syncReviewError { Text(error).foregroundColor(.orange).font(.footnote) }
                    Button(L10n.tr("Đồng bộ Files/iCloud…", "Files/iCloud Sync…")) { showFilesSync = true }
                    Button(L10n.tr("Xuất bản sao trước đồng bộ gần nhất", "Export Latest Pre-Sync Backup")) {
                        if let folder = workspace.exportLastSyncBackup() {
                            workspace.switchWorkspaceFolder(to: folder)
                            dismiss()
                        }
                    }
                }
                Section(L10n.tr("Bản sao trước đồng bộ — 20 lần gần nhất", "Pre-Sync Backups — Last 20")) {
                    ForEach(backups) { backup in
                        Button {
                            if let folder = workspace.exportLastSyncBackup(id: backup.id) {
                                workspace.switchWorkspaceFolder(to: folder)
                                dismiss()
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(backup.path)
                                Text(backup.source).font(.caption).foregroundColor(.secondary)
                                Text(backup.date, style: .date).font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    Text(L10n.tr(
                        "Xuất ra folder mới trong SyncRecovery; không tự ghi đè project hiện tại.",
                        "Exports to a new folder in SyncRecovery without overwriting the current project."
                    )).font(.caption).foregroundColor(.secondary)
                }
                Section(L10n.tr("Thay đổi chờ duyệt (\(workspace.syncReviews.count))", "Pending Changes ({0})", values: ["\(workspace.syncReviews.count)"])) {
                    ForEach(workspace.syncReviews) { item in
                        Button {
                            selectedID = item.id
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.path).font(.system(.body, design: .monospaced))
                                Text(item.source + " • " + item.operation.rawValue).font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    if workspace.syncReviews.isEmpty { Text(L10n.tr("Không có thay đổi chờ duyệt.", "No pending changes.")) }
                }
                if let item = selected { reviewDetails(item) }
            }
            .navigationTitle(L10n.tr("Bản nháp & Đồng bộ", "Drafts & Sync"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("Xong", "Done")) { dismiss() } } }
            .task { backups = workspace.syncBackupSummaries() }
            .sheet(isPresented: $showFilesSync, onDismiss: { backups = workspace.syncBackupSummaries() }) { FileProviderSyncSheet(workspace: workspace) }
            .onChange(of: workspace.syncReviews.count) { _ in backups = workspace.syncBackupSummaries() }
            .alert(
                L10n.tr("Áp dụng bản nhận về?", "Apply incoming change?"),
                isPresented: Binding(get: { confirmID != nil }, set: { if !$0 { confirmID = nil } }),
                presenting: confirmID
            ) { id in
                Button(L10n.tr("Áp dụng", "Apply"), role: .destructive) {
                    Task { await workspace.applySyncReview(id) }
                }
                Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
            } message: { _ in
                Text(L10n.tr(
                    "Thay đổi file/bản nháp theo nội dung đã xem. App lưu bản sao trước khi áp dụng. Với Git Pull, xử lý xung đột xong cần Pull lại để hoàn tất metadata Git.",
                    "Applies the previewed change after creating a backup. For Git Pull conflicts, pull again once resolved to finalize Git metadata."
                ))
            }
        }
    }

    @ViewBuilder
    private func reviewDetails(_ item: EditorSyncReview) -> some View {
        Section(L10n.tr("Xem trước: \(item.path)", "Preview: {0}", values: ["\(item.path)"])) {
            if let destination = item.newPath { Text("→ " + destination).font(.caption) }
            if item.operation == .rename {
                Text(L10n.tr(
                    "Chỉ đổi tên/di chuyển, không thay nội dung local. Nếu đích đã tồn tại, app giữ cả hai bản và từ chối ghi đè.",
                    "Renames or moves only without changing local contents. Refuses to overwrite if the destination already exists."
                )).font(.footnote)
            } else if item.disk.entries.count > 1 {
                Text(L10n.tr(
                    "Thư mục: \(item.disk.entries.count - 1) mục. Chỉ áp dụng nếu toàn bộ nội dung vẫn khớp bản xem trước.",
                    "Directory: {0} items. Applies only if all entries still match this preview.", values: ["\(item.disk.entries.count - 1)"]))
                    .font(.footnote)
                ForEach(Array(item.disk.entries.prefix(80).enumerated()), id: \.offset) { _, entry in
                    Text(entry.path.isEmpty ? "." : entry.path).font(.system(.caption, design: .monospaced))
                }
            } else {
                if item.disk.entries.first?.kind == .file && item.disk.text == nil {
                    Text(L10n.tr(
                        "Bản local là dữ liệu nhị phân/không phải UTF-8; không thể hiện diff văn bản.",
                        "Local file is binary or non-UTF-8; text diff unavailable."
                    )).foregroundColor(.orange).font(.footnote)
                }
                let preview = BoundedLineDiff.preview(oldText: item.localText ?? "", newText: item.incoming ?? "")
                Text(L10n.tr("Local → nhận về: +\(preview.1) / −\(preview.2)", "Local → Incoming: +{0} / −{1}", values: ["\(preview.1)", "\(preview.2)"])).font(.caption)
                ForEach(Array(preview.0.enumerated()), id: \.offset) { _, line in
                    Text(String(line.prefix(2000))).font(.system(.caption, design: .monospaced))
                        .foregroundColor(line.hasPrefix("+") ? .green : .red).textSelection(.enabled)
                }
                Text(L10n.tr(
                    "Xem trước tối đa 55 dòng; nội dung áp dụng là toàn bộ bản nhận về. Xóa/đổi tên không dùng nội dung diff như một file mới.",
                    "Preview capped at 55 lines; applying uses the full incoming file."
                ))
                    .font(.caption).foregroundColor(.secondary)
            }
            Button(L10n.tr("Cập nhật bản local trong preview", "Refresh Local Preview")) { workspace.refreshSyncReview(item.id) }
            Button(item.operation == .recovery
                   ? L10n.tr("Giữ bản nháp để lưu sau", "Keep Draft for Later")
                   : L10n.tr("Giữ local — không nhận thay đổi này", "Keep Local — Skip Change")) {
                workspace.keepLocalSyncReview(item.id)
            }
            Button(item.operation == .recovery
                   ? L10n.tr("Dùng bản đang có trên đĩa", "Use Disk Version")
                   : L10n.tr("Nhận thay đổi", "Apply Incoming Change"), role: .destructive) {
                confirmID = item.id
            }
            .disabled(item.operation == .recovery && !item.disk.missing && item.disk.text == nil)
        }
    }
}
