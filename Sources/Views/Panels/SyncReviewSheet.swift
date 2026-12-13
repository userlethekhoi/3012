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
                    Text("Bản nháp và thay đổi nhận về chưa tự ghi đè file. Duyệt từng thay đổi; bản xem trước cũ sẽ bị chặn nếu file/buffer đã đổi.")
                        .font(.footnote).foregroundColor(.secondary)
                    if let message = workspace.editorRecoveryMessage { Text(message).font(.footnote) }
                    if let error = workspace.syncReviewError { Text(error).foregroundColor(.orange).font(.footnote) }
                    Button("Đồng bộ Files/iCloud…") { showFilesSync = true }
                    Button("Xuất bản sao trước đồng bộ gần nhất") {
                        if let folder = workspace.exportLastSyncBackup() {
                            workspace.switchWorkspaceFolder(to: folder)
                            dismiss()
                        }
                    }
                }
                Section("Bản sao trước đồng bộ — 20 lần gần nhất") {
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
                    Text("Xuất ra folder mới trong SyncRecovery; không tự ghi đè project hiện tại.").font(.caption).foregroundColor(.secondary)
                }
                Section("Thay đổi chờ duyệt (\(workspace.syncReviews.count))") {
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
                    if workspace.syncReviews.isEmpty { Text("Không có thay đổi chờ duyệt.") }
                }
                if let item = selected { reviewDetails(item) }
            }
            .navigationTitle("Bản nháp & Đồng bộ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } } }
            .task { backups = workspace.syncBackupSummaries() }
            .sheet(isPresented: $showFilesSync, onDismiss: { backups = workspace.syncBackupSummaries() }) { FileProviderSyncSheet(workspace: workspace) }
            .onChange(of: workspace.syncReviews.count) { _ in backups = workspace.syncBackupSummaries() }
            .alert("Áp dụng bản nhận về?", isPresented: Binding(get: { confirmID != nil }, set: { if !$0 { confirmID = nil } })) {
                Button("Áp dụng", role: .destructive) {
                    if let id = confirmID { Task { await workspace.applySyncReview(id) } }
                    confirmID = nil
                }
                Button("Hủy", role: .cancel) { confirmID = nil }
            } message: {
                Text("Thay đổi file/bản nháp theo nội dung đã xem. App lưu bản sao trước khi áp dụng. Với Git Pull, xử lý xung đột xong cần Pull lại để hoàn tất metadata Git.")
            }
        }
    }

    @ViewBuilder
    private func reviewDetails(_ item: EditorSyncReview) -> some View {
        Section("Xem trước: \(item.path)") {
            if let destination = item.newPath { Text("→ " + destination).font(.caption) }
            if item.operation == .rename {
                Text("Chỉ đổi tên/di chuyển, không thay nội dung local. Nếu đích đã tồn tại, app giữ cả hai bản và từ chối ghi đè.").font(.footnote)
            } else if item.disk.entries.count > 1 {
                Text("Thư mục: \(item.disk.entries.count - 1) mục. Chỉ áp dụng nếu toàn bộ nội dung vẫn khớp bản xem trước.")
                    .font(.footnote)
                ForEach(Array(item.disk.entries.prefix(80).enumerated()), id: \.offset) { _, entry in
                    Text(entry.path.isEmpty ? "." : entry.path).font(.system(.caption, design: .monospaced))
                }
            } else {
                if item.disk.entries.first?.kind == .file && item.disk.text == nil {
                    Text("Bản local là dữ liệu nhị phân/không phải UTF-8; không thể hiện diff văn bản.").foregroundColor(.orange).font(.footnote)
                }
                let preview = BoundedLineDiff.preview(oldText: item.localText ?? "", newText: item.incoming ?? "")
                Text("Local → nhận về: +\(preview.1) / −\(preview.2)").font(.caption)
                ForEach(Array(preview.0.enumerated()), id: \.offset) { _, line in
                    Text(String(line.prefix(2000))).font(.system(.caption, design: .monospaced))
                        .foregroundColor(line.hasPrefix("+") ? .green : .red).textSelection(.enabled)
                }
                Text("Xem trước tối đa 55 dòng; nội dung áp dụng là toàn bộ bản nhận về. Xóa/đổi tên không dùng nội dung diff như một file mới.")
                    .font(.caption).foregroundColor(.secondary)
            }
            Button("Cập nhật bản local trong preview") { workspace.refreshSyncReview(item.id) }
            Button(item.operation == .recovery ? "Giữ bản nháp để lưu sau" : "Giữ local — không nhận thay đổi này") {
                workspace.keepLocalSyncReview(item.id)
            }
            Button(item.operation == .recovery ? "Dùng bản đang có trên đĩa" : "Nhận thay đổi", role: .destructive) {
                confirmID = item.id
            }
            .disabled(item.operation == .recovery && !item.disk.missing && item.disk.text == nil)
        }
    }
}
