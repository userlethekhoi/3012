import SwiftUI

struct FileProviderSyncSheet: View {
    @ObservedObject var workspace: WorkspaceManager
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    @State private var confirmDirection: FileProviderDirection?
    @State private var unlinkID: UUID?
    private var selected: FileProviderLink? { workspace.fileProviderLinks.first { $0.id == selectedID } ?? workspace.fileProviderLinks.first }
    private var preview: FileProviderPreview? {
        guard let preview = workspace.fileProviderPreview, preview.linkID == selected?.id else { return nil }
        return preview
    }

    var body: some View {
        CompatibleNavigationContainer {
            List {
                Section {
                    Text("Lưu code chỉ đổi bản local. Chọn file, lấy preview mới rồi duyệt chiều nhận/gửi. Không tự gộp hoặc ghi đè nguồn ngoài.")
                        .font(.footnote)
                    if let message = workspace.fileProviderMessage { Text(message).font(.footnote).foregroundColor(.secondary) }
                    if workspace.fileProviderBusy { ProgressView("Đang làm việc với Files…") }
                    Button("Chọn nguồn gốc cho tab đang mở…") { workspace.selectFileProviderSource() }
                        .disabled(workspace.fileProviderBusy)
                    Text("Chọn đúng file gốc, không phải bản sao tạm. Chọn lại nguồn chỉ nối liên kết; vẫn phải xem trước trước khi ghi.")
                        .font(.caption).foregroundColor(.secondary)
                }
                Section("Liên kết theo project (\(workspace.fileProviderLinks.count))") {
                    ForEach(workspace.fileProviderLinks) { link in
                        Button { selectedID = link.id } label: {
                            Label(link.relativePath ?? link.name, systemImage: link.isFolder ? "folder" : "doc.text")
                                .font(.system(.body, design: .monospaced))
                        }.disabled(workspace.fileProviderBusy)
                    }
                    if workspace.fileProviderLinks.isEmpty { Text("Mở file/thư mục từ Files hoặc chọn nguồn cho tab local ở trên.") }
                }
                if let link = selected { linkActions(link) }
                if let preview { previewDetails(preview) }
            }
            .navigationTitle("Đồng bộ Files/iCloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() }.disabled(workspace.fileProviderBusy) } }
            .interactiveDismissDisabled(workspace.fileProviderBusy)
            .task(id: selected?.id) {
                if let link = selected, !link.isFolder { await workspace.previewFileProvider(link.id) }
            }
            .alert("Xác nhận chiều đồng bộ", isPresented: Binding(get: { confirmDirection != nil }, set: { if !$0 { confirmDirection = nil } })) {
                Button(confirmDirection == .send ? "Ghi bản local về file gốc" : "Nhận bản ngoài về local", role: .destructive) {
                    if let direction = confirmDirection { Task { await workspace.applyFileProvider(direction) } }
                    confirmDirection = nil
                }
                Button("Hủy", role: .cancel) { confirmDirection = nil }
            } message: {
                Text("Sẽ thay thế toàn bộ file ở phía được chọn; nếu bản nguồn không tồn tại thì xóa file đích. App kiểm tra lại hai phía và lưu bản sao trước thay đổi. iCloud upload do hệ thống thực hiện sau khi ghi file, không phải xác nhận đã đồng bộ lên cloud.")
            }
            .alert("Ngắt liên kết?", isPresented: Binding(get: { unlinkID != nil }, set: { if !$0 { unlinkID = nil } })) {
                Button("Ngắt liên kết", role: .destructive) { if let id = unlinkID { workspace.unlinkFileProvider(id) }; unlinkID = nil }
                Button("Hủy", role: .cancel) { unlinkID = nil }
            } message: { Text("Giữ nguyên file hai bên. Với folder, ngắt cả các liên kết con.") }
        }
    }

    @ViewBuilder
    private func linkActions(_ link: FileProviderLink) -> some View {
        Section("Nguồn: \(link.name)") {
            Text(link.source.externalURL ?? link.source.documentsPath ?? "Bookmark Files")
                .font(.caption).textSelection(.enabled)
            if let path = link.relativePath { Text("Đường dẫn trong nguồn: " + path).font(.caption) }
            if link.isFolder {
                Button("Quét file văn bản hai bên để đối chiếu") { Task { await workspace.scanFileProviderFolder(link.id) } }
                Text("Quét tối đa 400 đường dẫn, bỏ qua binary/file >1 MiB và thư mục build. Từng file cần duyệt riêng. Đổi tên local không tự đổi tên nguồn; file thiếu có thể xóa sau xác nhận.")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                Button("Lấy lại preview hai bên") { Task { await workspace.previewFileProvider(link.id) } }
            }
            Button("Chọn lại nguồn / cấp lại quyền…") { workspace.selectFileProviderSource(for: link.id) }
            Button("Ngắt liên kết…", role: .destructive) { unlinkID = link.id }
        }.disabled(workspace.fileProviderBusy)
    }

    @ViewBuilder
    private func previewDetails(_ preview: FileProviderPreview) -> some View {
        Section("Local → Files/iCloud") {
            Text("Local: " + preview.localURL.lastPathComponent + (preview.local.missing ? " — không tồn tại" : ""))
                .font(.caption)
            Text("Nguồn: " + preview.externalURL.path + (preview.external.missing ? " — không tồn tại" : ""))
                .font(.caption).textSelection(.enabled)
            let diff = BoundedLineDiff.preview(oldText: preview.localText ?? "", newText: preview.external.text ?? "")
            ForEach(Array(diff.0.enumerated()), id: \.offset) { _, line in
                Text(String(line.prefix(2000))).font(.system(.caption, design: .monospaced))
                    .foregroundColor(line.hasPrefix("+") ? .green : .red).textSelection(.enabled)
            }
            Text("Preview tối đa 55 dòng; thao tác dùng toàn bộ nội dung. Bản sao Local và Files-iCloud nằm trong lịch sử Bản nháp & Đồng bộ.")
                .font(.caption).foregroundColor(.secondary)
            if preview.hasUnsavedBuffer {
                Text("Có bản nháp chưa lưu. Lưu local rồi lấy preview mới trước khi gửi; nhận bản ngoài sẽ thay cả bản nháp sau khi sao lưu.")
                    .font(.footnote).foregroundColor(.orange)
                Button("Lưu local và lấy lại preview") {
                    if workspace.saveAllTabs() { Task { await workspace.previewFileProvider(preview.linkID) } }
                }
            }
            Button(preview.external.missing ? "Xóa local theo bản ngoài…" : "Nhận Files/iCloud về local…", role: .destructive) { confirmDirection = .receive }
                .disabled(workspace.fileProviderBusy || preview.identical)
            Button(preview.local.missing ? "Xóa file gốc theo local…" : "Ghi local về file gốc…", role: .destructive) { confirmDirection = .send }
                .disabled(workspace.fileProviderBusy || preview.identical || preview.hasUnsavedBuffer)
        }
    }
}
