import SwiftUI

struct FileProviderSyncSheet: View {
    @ObservedObject var workspace: WorkspaceManager
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    private enum FileProviderAlert {
        case applyDirection(FileProviderDirection)
        case unlink(UUID)

        var title: String {
            switch self {
            case .applyDirection:
                return L10n.tr("Xác nhận chiều đồng bộ", "Confirm Sync Direction")
            case .unlink:
                return L10n.tr("Ngắt liên kết?", "Unlink source?")
            }
        }
    }

    @State private var activeAlert: FileProviderAlert?
    private var selected: FileProviderLink? { workspace.fileProviderLinks.first { $0.id == selectedID } ?? workspace.fileProviderLinks.first }
    private var preview: FileProviderPreview? {
        guard let preview = workspace.fileProviderPreview, preview.linkID == selected?.id else { return nil }
        return preview
    }

    var body: some View {
        CompatibleNavigationContainer {
            List {
                Section {
                    Text(L10n.tr(
                        "Lưu code chỉ đổi bản local. Chọn file, lấy preview mới rồi duyệt chiều nhận/gửi. Không tự gộp hoặc ghi đè nguồn ngoài.",
                        "Saving edits only updates the local copy. Select a file, refresh preview, then confirm receive or send. External files are never silently overwritten."
                    ))
                        .font(.footnote)
                    if let message = workspace.fileProviderMessage { Text(message).font(.footnote).foregroundColor(.secondary) }
                    if workspace.fileProviderBusy { ProgressView(L10n.tr("Đang làm việc với Files…", "Working with Files…")) }
                    Button(L10n.tr("Chọn nguồn gốc cho tab đang mở…", "Link External Source for Active Tab…")) { workspace.selectFileProviderSource() }
                        .disabled(workspace.fileProviderBusy)
                    Text(L10n.tr(
                        "Chọn đúng file gốc, không phải bản sao tạm. Chọn lại nguồn chỉ nối liên kết; vẫn phải xem trước trước khi ghi.",
                        "Choose the original file, not a temp copy. Relinking requires preview confirmation before writing."
                    ))
                        .font(.caption).foregroundColor(.secondary)
                }
                Section(L10n.tr("Liên kết theo project (\(workspace.fileProviderLinks.count))", "Project Links ({0})", values: ["\(workspace.fileProviderLinks.count)"])) {
                    ForEach(workspace.fileProviderLinks) { link in
                        Button { selectedID = link.id } label: {
                            Label(link.relativePath ?? link.name, systemImage: link.isFolder ? "folder" : "doc.text")
                                .font(.system(.body, design: .monospaced))
                        }.disabled(workspace.fileProviderBusy)
                    }
                    if workspace.fileProviderLinks.isEmpty {
                        Text(L10n.tr("Mở file/thư mục từ Files hoặc chọn nguồn cho tab local ở trên.", "Open a file/folder from Files or link a source above."))
                    }
                }
                if let link = selected { linkActions(link) }
                if let preview { previewDetails(preview) }
            }
            .navigationTitle(L10n.tr("Đồng bộ Files/iCloud", "Files / iCloud Sync"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("Xong", "Done")) { dismiss() }.disabled(workspace.fileProviderBusy) } }
            .interactiveDismissDisabled(workspace.fileProviderBusy)
            .task(id: selected?.id) {
                if let link = selected, !link.isFolder { await workspace.previewFileProvider(link.id) }
            }
            .alert(
                activeAlert?.title ?? "",
                isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } }),
                presenting: activeAlert
            ) { alert in
                switch alert {
                case .applyDirection(let direction):
                    Button(direction == .send
                           ? L10n.tr("Ghi bản local về file gốc", "Write Local Copy to External File")
                           : L10n.tr("Nhận bản ngoài về local", "Receive External Copy to Local"), role: .destructive) {
                        Task { await workspace.applyFileProvider(direction) }
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                case .unlink(let id):
                    Button(L10n.tr("Ngắt liên kết", "Unlink"), role: .destructive) {
                        workspace.unlinkFileProvider(id)
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                }
            } message: { alert in
                switch alert {
                case .applyDirection:
                    Text(L10n.tr(
                        "Sẽ thay thế toàn bộ file ở phía được chọn; nếu bản nguồn không tồn tại thì xóa file đích. App kiểm tra lại hai phía và lưu bản sao trước thay đổi. iCloud upload do hệ thống thực hiện sau khi ghi file.",
                        "Replaces the target side with the chosen copy (or deletes if missing) after verifying both sides and saving a backup. iCloud upload is handled asynchronously by iOS."
                    ))
                case .unlink:
                    Text(L10n.tr("Giữ nguyên file hai bên. Với folder, ngắt cả các liên kết con.", "Keeps files on both sides untouched. For folders, child links are also removed."))
                }
            }
        }
    }

    @ViewBuilder
    private func linkActions(_ link: FileProviderLink) -> some View {
        Section(L10n.tr("Nguồn: \(link.name)", "Source: {0}", values: ["\(link.name)"])) {
            Text(link.source.externalURL ?? link.source.documentsPath ?? "Files Bookmark")
                .font(.caption).textSelection(.enabled)
            if let path = link.relativePath { Text(L10n.tr("Đường dẫn trong nguồn: ", "Path in source: ") + path).font(.caption) }
            if link.isFolder {
                Button(L10n.tr("Quét file văn bản hai bên để đối chiếu", "Scan Text Files on Both Sides")) { Task { await workspace.scanFileProviderFolder(link.id) } }
                Text(L10n.tr(
                    "Quét tối đa 400 đường dẫn, bỏ qua binary/file >1 MiB và thư mục build. Từng file cần duyệt riêng.",
                    "Scans up to 400 paths, skipping binaries, >1 MiB files, and build folders. Each file is reviewed individually."
                ))
                    .font(.caption).foregroundColor(.secondary)
            } else {
                Button(L10n.tr("Lấy lại preview hai bên", "Refresh Diff Preview")) { Task { await workspace.previewFileProvider(link.id) } }
            }
            Button(L10n.tr("Chọn lại nguồn / cấp lại quyền…", "Relink Source / Re-authorize…")) { workspace.selectFileProviderSource(for: link.id) }
            Button(L10n.tr("Ngắt liên kết…", "Unlink…"), role: .destructive) { activeAlert = .unlink(link.id) }
        }.disabled(workspace.fileProviderBusy)
    }

    @ViewBuilder
    private func previewDetails(_ preview: FileProviderPreview) -> some View {
        Section(L10n.tr("Trên máy → Tệp/iCloud", "Local → Files/iCloud")) {
            Text(L10n.tr("Trên máy: ", "Local: ") + preview.localURL.lastPathComponent + (preview.local.missing ? L10n.tr(" — không tồn tại", " — missing") : ""))
                .font(.caption)
            Text(L10n.tr("Nguồn: ", "Source: ") + preview.externalURL.path + (preview.external.missing ? L10n.tr(" — không tồn tại", " — missing") : ""))
                .font(.caption).textSelection(.enabled)
            let diff = BoundedLineDiff.preview(oldText: preview.localText ?? "", newText: preview.external.text ?? "")
            ForEach(Array(diff.0.enumerated()), id: \.offset) { _, line in
                Text(String(line.prefix(2000))).font(.system(.caption, design: .monospaced))
                    .foregroundColor(line.hasPrefix("+") ? .green : .red).textSelection(.enabled)
            }
            Text(L10n.tr(
                "Preview tối đa 55 dòng; thao tác dùng toàn bộ nội dung. Bản sao được lưu trong lịch sử Bản nháp & Đồng bộ.",
                "Preview capped at 55 lines; applying uses full contents. Backups are saved in Drafts & Sync."
            ))
                .font(.caption).foregroundColor(.secondary)
            if preview.hasUnsavedBuffer {
                Text(L10n.tr(
                    "Có bản nháp chưa lưu. Lưu local rồi lấy preview mới trước khi gửi.",
                    "Unsaved buffer detected. Save locally and refresh preview before sending."
                ))
                    .font(.footnote).foregroundColor(.orange)
                Button(L10n.tr("Lưu local và lấy lại preview", "Save Local & Refresh Preview")) {
                    Task {
                        if await workspace.saveAllTabsAsync() {
                            await workspace.previewFileProvider(preview.linkID)
                        }
                    }
                }
            }
            Button(preview.external.missing
                   ? L10n.tr("Xóa local theo bản ngoài…", "Delete Local Copy…")
                   : L10n.tr("Nhận Files/iCloud về local…", "Receive From Files/iCloud…"), role: .destructive) { activeAlert = .applyDirection(.receive) }
                .disabled(workspace.fileProviderBusy || preview.identical)
            Button(preview.local.missing
                   ? L10n.tr("Xóa file gốc theo local…", "Delete External File…")
                   : L10n.tr("Ghi local về file gốc…", "Write Local to Files/iCloud…"), role: .destructive) { activeAlert = .applyDirection(.send) }
                .disabled(workspace.fileProviderBusy || preview.identical || preview.hasUnsavedBuffer)
        }
    }
}
