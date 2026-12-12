import SwiftUI

struct OutgoingSyncReviewSheet: View {
    @ObservedObject var service: PCSyncService
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    @State private var confirmSend: UUID?
    @State private var confirmDiscard: UUID?
    @State private var confirmLegacy = false
    private var selected: SyncOutboxItem? {
        service.outgoingReviewItems.first { $0.id == selectedID } ?? service.outgoingReviewItems.first
    }
    var body: some View {
        CompatibleNavigationContainer {
            List {
                Section {
                    Text("Outbox được giữ riêng từng project và không tự gửi khi nối lại. Xem bản PC trước; PC kiểm tra lại phiên bản và xác nhận ghi thành công mới xóa mục khỏi hàng đợi.")
                        .font(.footnote)
                    Text(service.statusMessage).font(.footnote).foregroundColor(.secondary)
                    if !service.reviewProtocolAvailable {
                        Text("Cần VSIX 5.9.0 từ Release hoặc script companion mới do 3012 tạo. Không gửi qua companion cũ.")
                            .font(.footnote).foregroundColor(.orange)
                    }
                    if service.hasLegacyOutbox {
                        Button("Nhập hàng đợi cũ vào project này…") { confirmLegacy = true }
                    }
                }
                Section("Chờ gửi (\(service.outgoingReviewItems.count))") {
                    ForEach(service.outgoingReviewItems) { item in
                        Button { selectedID = item.id } label: {
                            VStack(alignment: .leading) {
                                Text(item.path).font(.system(.body, design: .monospaced))
                                Text(item.kind).font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
                if let item = selected { details(item) }
            }
            .navigationTitle("Xem trước Outbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } } }
            .task(id: selected?.id) {
                if let id = selected?.id { await service.previewOutgoing(id) }
            }
            .alert("Ghi thay đổi lên PC?", isPresented: Binding(get: { confirmSend != nil }, set: { if !$0 { confirmSend = nil } })) {
                Button("Gửi thay đổi", role: .destructive) {
                    if let id = confirmSend { Task { await service.sendReviewedOutgoing(id) } }
                    confirmSend = nil
                }
                Button("Hủy", role: .cancel) { confirmSend = nil }
            } message: { Text("PC sẽ kiểm tra phiên bản file và từ chối nếu nội dung đã thay đổi hoặc VS Code có buffer chưa lưu. Bản sao trước ghi được giữ trong .3012/sync-backups trên PC.") }
            .alert("Bỏ mục khỏi Outbox?", isPresented: Binding(get: { confirmDiscard != nil }, set: { if !$0 { confirmDiscard = nil } })) {
                Button("Bỏ mục", role: .destructive) {
                    if let id = confirmDiscard { service.discardOutgoing(id) }
                    confirmDiscard = nil
                }
                Button("Hủy", role: .cancel) { confirmDiscard = nil }
            } message: { Text("Không xóa file local hoặc PC; chỉ bỏ yêu cầu gửi này.") }
            .alert("Hàng đợi cũ thuộc project hiện tại?", isPresented: $confirmLegacy) {
                Button("Đúng, nhập để xem trước") { service.importLegacyOutbox() }
                Button("Hủy", role: .cancel) {}
            } message: { Text("Phiên bản cũ chưa lưu danh tính project trong Outbox. Chỉ nhập khi bạn xác nhận đúng project. App không tự gửi các mục này.") }
        }
    }
    @ViewBuilder
    private func details(_ item: SyncOutboxItem) -> some View {
        Section("PC → nội dung muốn gửi") {
            if let old = item.oldPath { Text(old + " → " + item.path).font(.caption) }
            if service.reviewBusy { ProgressView() }
            ForEach(service.outboxPreview, id: \.path) { entry in
                Text(entry.path + " • " + entry.type + " • \(entry.bytes) byte").font(.caption)
                if item.kind == "upsert", entry.path == item.path {
                    let diff = BoundedLineDiff.preview(oldText: entry.content ?? "", newText: item.content ?? "")
                    ForEach(Array(diff.0.enumerated()), id: \.offset) { _, line in
                        Text(String(line.prefix(2000))).font(.system(.caption, design: .monospaced))
                            .foregroundColor(line.hasPrefix("+") ? .green : .red).textSelection(.enabled)
                    }
                }
            }
            Text("Preview tối đa 55 dòng. Đổi tên/xóa thư mục ảnh hưởng toàn bộ cây; phiên bản được kiểm tra trên PC trước khi thực thi.")
                .font(.caption).foregroundColor(.secondary)
            Button("Lấy lại phiên bản PC") { Task { await service.previewOutgoing(item.id) } }
                .disabled(service.reviewBusy || !service.isConnected)
            Button("Gửi sau khi xem trước", role: .destructive) { confirmSend = item.id }
                .disabled(service.reviewBusy || !service.isOutgoingPreviewReady(item.id) || !service.reviewProtocolAvailable)
            Button("Bỏ mục này khỏi hàng đợi", role: .destructive) { confirmDiscard = item.id }
        }
    }
}
