import SwiftUI

struct OutgoingSyncReviewSheet: View {
    @ObservedObject var service: PCSyncService
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    private enum OutgoingSyncAlert {
        case send(UUID)
        case discard(UUID)
        case importLegacy

        var title: String {
            switch self {
            case .send:
                return L10n.tr("Ghi thay đổi lên PC?", "Write change to PC?")
            case .discard:
                return L10n.tr("Bỏ mục khỏi Outbox?", "Discard outbox item?")
            case .importLegacy:
                return L10n.tr("Hàng đợi cũ thuộc project hiện tại?", "Does legacy outbox belong to this project?")
            }
        }
    }

    @State private var activeAlert: OutgoingSyncAlert?
    private var selected: SyncOutboxItem? {
        service.outgoingReviewItems.first { $0.id == selectedID } ?? service.outgoingReviewItems.first
    }
    var body: some View {
        CompatibleNavigationContainer {
            List {
                Section {
                    Text(L10n.tr(
                        "Outbox được giữ riêng từng project và không tự gửi khi nối lại. Xem bản PC trước; PC kiểm tra lại phiên bản và xác nhận ghi thành công mới xóa mục khỏi hàng đợi.",
                        "Outbox is scoped per project and never auto-sends on reconnect. Preview PC files first; the PC verifies versions before writing and clearing queued items."
                    ))
                        .font(.footnote)
                    Text(service.statusMessage).font(.footnote).foregroundColor(.secondary)
                    if !service.reviewProtocolAvailable {
                        Text(L10n.tr(
                            "Cần VSIX 5.9.0+ từ Release hoặc script companion mới do 3012 tạo. Không gửi qua companion cũ.",
                            "Requires VSIX 5.9.0+ from Releases or the updated companion script. Older companions are blocked."
                        ))
                            .font(.footnote).foregroundColor(.orange)
                    }
                    if service.hasLegacyOutbox {
                        Button(L10n.tr("Nhập hàng đợi cũ vào project này…", "Import Legacy Outbox to This Project…")) { activeAlert = .importLegacy }
                    }
                }
                Section(L10n.tr("Chờ gửi (\(service.outgoingReviewItems.count))", "Queued to Send ({0})", values: ["\(service.outgoingReviewItems.count)"])) {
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
            .navigationTitle(L10n.tr("Xem trước Outbox", "Outbox Preview"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("Xong", "Done")) { dismiss() } } }
            .task(id: selected?.id) {
                if let id = selected?.id { await service.previewOutgoing(id) }
            }
            .alert(
                activeAlert?.title ?? "",
                isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } }),
                presenting: activeAlert
            ) { alert in
                switch alert {
                case .send(let id):
                    Button(L10n.tr("Gửi thay đổi", "Send Change"), role: .destructive) {
                        Task { await service.sendReviewedOutgoing(id) }
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                case .discard(let id):
                    Button(L10n.tr("Bỏ mục", "Discard"), role: .destructive) {
                        service.discardOutgoing(id)
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                case .importLegacy:
                    Button(L10n.tr("Đúng, nhập để xem trước", "Yes, Import for Preview")) {
                        service.importLegacyOutbox()
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                }
            } message: { alert in
                switch alert {
                case .send:
                    Text(L10n.tr(
                        "PC sẽ kiểm tra phiên bản file và từ chối nếu nội dung đã thay đổi hoặc VS Code có buffer chưa lưu. Bản sao trước ghi được giữ trong .3012/sync-backups trên PC.",
                        "PC verifies file versions and rejects stale writes or dirty VS Code buffers. Pre-write backups are stored in .3012/sync-backups on PC."
                    ))
                case .discard:
                    Text(L10n.tr("Không xóa file local hoặc PC; chỉ bỏ yêu cầu gửi này.", "Does not delete files on iPhone or PC; only removes this queued send."))
                case .importLegacy:
                    Text(L10n.tr(
                        "Phiên bản cũ chưa lưu danh tính project trong Outbox. Chỉ nhập khi bạn xác nhận đúng project. App không tự gửi các mục này.",
                        "Older versions did not tag outbox entries with project IDs. Import only if they match this project."
                    ))
                }
            }
        }
    }
    @ViewBuilder
    private func details(_ item: SyncOutboxItem) -> some View {
        Section(L10n.tr("PC → nội dung muốn gửi", "PC → Proposed Update")) {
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
            Text(L10n.tr(
                "Preview tối đa 55 dòng. Đổi tên/xóa thư mục ảnh hưởng toàn bộ cây; phiên bản được kiểm tra trên PC trước khi thực thi.",
                "Preview capped at 55 lines. Directory renames/deletes verify versions on PC before applying."
            ))
                .font(.caption).foregroundColor(.secondary)
            Button(L10n.tr("Lấy lại phiên bản PC", "Refresh PC Version")) { Task { await service.previewOutgoing(item.id) } }
                .disabled(service.reviewBusy || !service.isConnected)
            Button(L10n.tr("Gửi sau khi xem trước", "Send After Preview"), role: .destructive) { activeAlert = .send(item.id) }
                .disabled(service.reviewBusy || !service.isOutgoingPreviewReady(item.id) || !service.reviewProtocolAvailable)
            Button(L10n.tr("Bỏ mục này khỏi hàng đợi", "Discard From Queue"), role: .destructive) { activeAlert = .discard(item.id) }
        }
    }
}
