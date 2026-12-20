import Foundation

enum EditorContinuityFailure: LocalizedError {
    case invalid(String), limit, stale
    var errorDescription: String? {
        switch self {
        case .invalid(let detail): return detail
        case .limit: return localizedEditorContinuityCore("Vượt ngân sách bản nháp/đồng bộ (8 MiB). Lưu và đóng bớt tab hoặc duyệt bớt thay đổi.", "Draft or sync limit reached (8 MiB). Save and close tabs or review pending changes.")
        case .stale: return localizedEditorContinuityCore("File hoặc bản nháp đã đổi sau khi xem trước. Cập nhật bản xem trước rồi duyệt lại.", "The file or draft changed. Refresh the preview before reviewing again.")
        }
    }
}

struct PCReviewPath: Codable, Equatable {
    let path: String
    let type: String
    let content: String?
    let bytes: Int
    let revision: String
}
struct PCReviewReply: Decodable {
    let id: String
    let entries: [PCReviewPath]?
    let success: Bool?
    let error: String?
    let root: String?
    let peerID: String?
}

struct EditorResource: Codable, Equatable, Sendable {
    var documentsPath: String?
    var externalURL: String?
    var bookmark: Data?
    var storageCost: Int {
        var total = bookmark?.count ?? 0
        total += documentsPath?.utf8.count ?? 0
        total += externalURL?.utf8.count ?? 0
        return total
    }

    static func documentsURL(_ path: String, base: URL, allowRoot: Bool = false) throws -> URL {
        if path.isEmpty, allowRoot { return base }
        return try ProjectFileAccess.target(path, root: base)
    }
}

struct EditorDraftTab: Codable, Equatable, Sendable {
    var resource: EditorResource
    var text: String
    var baseline: String?
    var language: String?
    var pinned: Bool
    var cursor: Int
    var selection: Int
}

struct EditorDiskEntry: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case missing, directory, file }
    var path: String
    var kind: Kind
    var data: Data?
}

/// Exact bounded disk bytes, including binary files, rather than modification dates.
struct EditorDiskSnapshot: Codable, Equatable, Sendable {
    var entries: [EditorDiskEntry]
    var text: String? {
        guard entries.count == 1, entries[0].kind == .file, let data = entries[0].data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    var missing: Bool { entries == [EditorDiskEntry(path: "", kind: .missing, data: nil)] }
    var bytes: Int { entries.reduce(0) { $0 + ($1.data?.count ?? 0) } }
    var storageCost: Int { entries.reduce(0) { $0 + ($1.data?.count ?? 0) + $1.path.utf8.count + 96 } }

    static func capture(_ url: URL) throws -> Self {
        let fm = FileManager.default
        do { _ = try fm.attributesOfItem(atPath: url.path) }
        catch let error as NSError {
            let missingCocoa = error.domain == NSCocoaErrorDomain &&
                (error.code == CocoaError.fileNoSuchFile.rawValue || error.code == CocoaError.fileReadNoSuchFile.rawValue)
            let missingPOSIX = error.domain == NSPOSIXErrorDomain && error.code == 2
            guard missingCocoa || missingPOSIX else { throw error }
            return Self(entries: [EditorDiskEntry(path: "", kind: .missing, data: nil)])
        }
        var entries: [EditorDiskEntry] = []
        var total = 0
        func append(_ file: URL, path: String) throws {
            // URL.resourceValues can retain attributes from before a file was replaced.
            let attributes = try fm.attributesOfItem(atPath: file.path)
            let type = attributes[.type] as? FileAttributeType
            guard type != .typeSymbolicLink else { throw EditorContinuityFailure.invalid("Symlink cần xử lý thủ công / Review symlinks manually") }
            if type == .typeDirectory {
                entries.append(EditorDiskEntry(path: path, kind: .directory, data: nil))
            } else {
                guard type == .typeRegular, let size = (attributes[.size] as? NSNumber)?.intValue, size <= 1_048_576 else { throw EditorContinuityFailure.limit }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 1_048_577) ?? Data()
                total += data.count
                guard data.count <= 1_048_576, total <= 8 * 1024 * 1024 else { throw EditorContinuityFailure.limit }
                entries.append(EditorDiskEntry(path: path, kind: .file, data: data))
            }
            guard entries.count <= 1000 else { throw EditorContinuityFailure.limit }
        }
        try append(url, path: "")
        if entries.first?.kind == .directory {
            var enumerationError: Error?
            guard let iterator = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], errorHandler: { _, error in enumerationError = error; return false }) else {
                throw EditorContinuityFailure.invalid("Không đọc được thư mục / Cannot enumerate folder")
            }
            let basePath = url.resolvingSymlinksInPath().standardizedFileURL.path
            let prefix = basePath == "/" ? "/" : basePath + "/"
            for case let child as URL in iterator {
                let childAttributes = try fm.attributesOfItem(atPath: child.path)
                guard (childAttributes[.type] as? FileAttributeType) != .typeSymbolicLink else {
                    throw EditorContinuityFailure.invalid("Symlink cần xử lý thủ công / Review symlinks manually")
                }
                let childPath = child.resolvingSymlinksInPath().standardizedFileURL.path
                guard childPath.hasPrefix(prefix) else { throw EditorContinuityFailure.stale }
                try append(child, path: String(childPath.dropFirst(prefix.count)))
            }
            if let enumerationError { throw enumerationError }
        }
        return Self(entries: entries.sorted { $0.path < $1.path })
    }
}

struct EditorReviewBuffer: Codable, Equatable, Sendable {
    var path: String
    var text: String
}

struct EditorSyncReview: Codable, Identifiable, Equatable, Sendable {
    enum Operation: String, Codable, Sendable { case upsert, delete, rename, mkdir, recovery }
    var id = UUID()
    var date = Date()
    var source: String
    var origin: String? = nil
    var operation: Operation
    var path: String
    var newPath: String?
    var resource: EditorResource?
    var incoming: String?
    var disk: EditorDiskSnapshot
    var destination: EditorDiskSnapshot?
    var buffers: [EditorReviewBuffer]
    var localText: String? { buffers.first(where: { $0.path == path })?.text ?? disk.text }
    var bytes: Int {
        var total = disk.storageCost
        total += destination?.storageCost ?? 0
        total += incoming?.utf8.count ?? 0
        for buffer in buffers {
            total += buffer.text.utf8.count
            total += buffer.path.utf8.count + 64
        }
        total += path.utf8.count + source.utf8.count + 256
        total += newPath?.utf8.count ?? 0
        total += origin?.utf8.count ?? 0
        total += resource?.storageCost ?? 0
        return total
    }
    func validate(disk current: EditorDiskSnapshot, destination: EditorDiskSnapshot?, buffers: [EditorReviewBuffer]) throws {
        guard disk == current, self.destination == destination, self.buffers == buffers else { throw EditorContinuityFailure.stale }
    }
}

struct EditorSessionSnapshot: Codable, Sendable {
    var version = 1
    var date = Date()
    var key: String
    var root: EditorResource
    var mirror: EditorResource?
    var tabs: [EditorDraftTab]
    var activeIndex: Int?
    var reviews: [EditorSyncReview]
    var externalReconnectRequired: Bool? = nil
    var fileProviderLinks: [FileProviderLink]? = nil

    func validate() throws {
        guard version == 1, key.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw EditorContinuityFailure.invalid("Phiên editor không hợp lệ / Invalid editor session")
        }
        var bytes = root.storageCost
        bytes += mirror?.storageCost ?? 0
        for tab in tabs {
            bytes += tab.text.utf8.count
            bytes += tab.baseline?.utf8.count ?? 0
            bytes += tab.resource.storageCost + 256
        }
        for review in reviews { bytes += review.bytes }
        for link in fileProviderLinks ?? [] { bytes += link.storageCost }
        guard (fileProviderLinks?.count ?? 0) <= 512 else { throw EditorContinuityFailure.limit }
        guard Set((fileProviderLinks ?? []).map(\.id)).count == (fileProviderLinks?.count ?? 0) else { throw EditorContinuityFailure.stale }
        guard tabs.count <= 64, reviews.count <= 512, bytes <= 8 * 1024 * 1024,
              tabs.allSatisfy({ $0.text.utf8.count <= 1_048_576 && ($0.baseline?.utf8.count ?? 0) <= 1_048_576 }) else {
            throw EditorContinuityFailure.limit
        }
    }
}

/// A bookmark belongs to the selected file/folder, never a guessed provider path.
struct FileProviderLink: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var local: EditorResource
    var source: EditorResource
    var relativePath: String? = nil
    var isFolder = false
    var storageCost: Int { local.storageCost + source.storageCost + (relativePath?.utf8.count ?? 0) + 256 }
    var name: String { local.documentsPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? URL(string: local.externalURL ?? "")?.lastPathComponent ?? "File" }
}

struct FileProviderPreview: Equatable, Sendable {
    var linkID: UUID
    var localPath: String
    var externalPath: String
    var localURL: URL { URL(fileURLWithPath: localPath) }
    var externalURL: URL { URL(fileURLWithPath: externalPath) }
    var local: EditorDiskSnapshot
    var external: EditorDiskSnapshot
    var buffer: String?
    var localText: String? { buffer ?? local.text }
    var hasUnsavedBuffer: Bool { buffer != nil && !Self.sameBuffer(buffer, local.text) }
    var identical: Bool { !hasUnsavedBuffer && local == external }
    static func sameBuffer(_ a: String?, _ b: String?) -> Bool {
        a.map { Data($0.utf8) } == b.map { Data($0.utf8) }
    }
    static func == (a: Self, b: Self) -> Bool {
        a.linkID == b.linkID && a.localPath == b.localPath && a.externalPath == b.externalPath
            && a.local == b.local && a.external == b.external && sameBuffer(a.buffer, b.buffer)
    }
}

enum FileProviderDirection: String, Sendable { case receive, send }

enum FileProviderSyncCore {
    static func preview(linkID: UUID, local: URL, external: URL, buffer: String?) throws -> FileProviderPreview {
        let localURL = local.standardizedFileURL.resolvingSymlinksInPath()
        let externalURL = external.standardizedFileURL.resolvingSymlinksInPath()
        guard localURL != externalURL else { throw EditorContinuityFailure.invalid("Nguồn ngoài trùng file local / Source is local file") }
        let a = try EditorDiskSnapshot.capture(local)
        let b = try EditorDiskSnapshot.capture(external)
        for state in [a, b] {
            guard state.missing || (state.entries.count == 1 && state.text != nil && state.entries[0].data?.contains(0) == false) else {
                throw EditorContinuityFailure.invalid("Chỉ đồng bộ file văn bản UTF-8, không symlink/thư mục/nhị phân / Text files only")
            }
        }
        guard (buffer?.utf8.count ?? 0) <= 1_048_576 else { throw EditorContinuityFailure.limit }
        return FileProviderPreview(linkID: linkID, localPath: localURL.path, externalPath: externalURL.path, local: a, external: b, buffer: buffer)
    }

    static func apply(_ preview: FileProviderPreview, direction: FileProviderDirection, local: URL, external: URL,
                      buffer: String?, backups: EditorContinuityStore, beforeWrite: () throws -> Void = {}) throws {
        let current = try self.preview(linkID: preview.linkID, local: local, external: external, buffer: buffer)
        guard current == preview else { throw EditorContinuityFailure.stale }
        if direction == .send, preview.hasUnsavedBuffer {
            throw EditorContinuityFailure.invalid("Lưu bản nháp local rồi lấy lại preview trước khi gửi / Save local draft first")
        }
        let states = [("Local", preview.local), ("Files-iCloud", preview.external)]
        for (label, state) in states {
            try backups.backup(EditorSyncReview(source: "Files/iCloud — " + label, operation: .upsert,
                path: local.lastPathComponent, disk: state,
                buffers: preview.buffer.map { [EditorReviewBuffer(path: local.lastPathComponent, text: $0)] } ?? []))
        }
        // Backup IO can take time; recheck inside the caller's file coordination block.
        try beforeWrite()
        guard try self.preview(linkID: preview.linkID, local: local, external: external, buffer: buffer) == preview else {
            throw EditorContinuityFailure.stale
        }
        let target = direction == .send ? external : local
        let desired = direction == .send ? preview.local : preview.external
        if desired.missing {
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        } else if let data = desired.entries.first?.data {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        } else { throw EditorContinuityFailure.stale }
        guard try EditorDiskSnapshot.capture(target) == desired else { throw EditorContinuityFailure.stale }
    }
}

struct EditorSyncBackupSummary: Codable, Identifiable {
    let id: UUID
    let date: Date
    let path: String
    let source: String
}

struct EditorRecoveredText {
    var text: String
    var baseline: String?
    var dirty: Bool
    var needsReview: Bool

    static func choose(draft: EditorDraftTab, disk: String?) -> Self {
        if disk == draft.text { return Self(text: draft.text, baseline: disk, dirty: false, needsReview: false) }
        if draft.text == draft.baseline, let disk {
            return Self(text: disk, baseline: disk, dirty: false, needsReview: false)
        }
        return Self(text: draft.text, baseline: draft.baseline, dirty: true, needsReview: disk != draft.baseline)
    }
}

/// Serial IO and atomic snapshots; a corrupt/oversized file is retained for recovery.
final class EditorContinuityStore: @unchecked Sendable {
    let directory: URL
    private let queue = DispatchQueue(label: "com.dev.app3012.editor-continuity", qos: .utility)
    private let pendingLock = NSLock()
    private var pending: (EditorSessionSnapshot, @Sendable (String?) -> Void)?
    private var driverScheduled = false
    init(directory: URL) { self.directory = directory }

    private func url(_ key: String) throws -> URL {
        guard key.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw EditorContinuityFailure.stale }
        return directory.appendingPathComponent(key + ".json")
    }
    private func decode(_ url: URL) throws -> EditorSessionSnapshot {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data()
        guard data.count <= 32 * 1024 * 1024 else { throw EditorContinuityFailure.limit }
        let snapshot = try JSONDecoder().decode(EditorSessionSnapshot.self, from: data)
        try snapshot.validate()
        return snapshot
    }
    func loadLast() throws -> EditorSessionSnapshot? {
        try queue.sync {
            let pointer = directory.appendingPathComponent("last.json")
            guard FileManager.default.fileExists(atPath: pointer.path) else { return nil }
            let handle = try FileHandle(forReadingFrom: pointer)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 513) ?? Data()
            guard data.count <= 512 else { throw EditorContinuityFailure.limit }
            let key = try JSONDecoder().decode(String.self, from: data)
            let snapshot = try decode(url(key))
            guard snapshot.key == key else { throw EditorContinuityFailure.stale }
            return snapshot
        }
    }
    func load(key: String) throws -> EditorSessionSnapshot? {
        try queue.sync {
            let file = try url(key)
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let snapshot = try decode(file)
            guard snapshot.key == key else { throw EditorContinuityFailure.stale }
            return snapshot
        }
    }
    func save(_ snapshot: EditorSessionSnapshot) throws {
        try queue.sync { try write(snapshot) }
    }
    func enqueue(_ snapshot: EditorSessionSnapshot, completion: @escaping @Sendable (String?) -> Void) {
        pendingLock.lock()
        let displaced = pending?.1
        pending = (snapshot, completion)
        let start = !driverScheduled
        driverScheduled = true
        pendingLock.unlock()
        displaced?(nil) // Coalesced into a newer snapshot; completion reports IO errors, not every intermediate write.
        guard start else { return }
        queue.async { [self] in
            while true {
                pendingLock.lock()
                let next = pending
                pending = nil
                if next == nil { driverScheduled = false }
                pendingLock.unlock()
                guard let (value, callback) = next else { return }
                do { try write(value); callback(nil) }
                catch { callback(error.localizedDescription) }
            }
        }
    }
    private func write(_ snapshot: EditorSessionSnapshot) throws {
        try snapshot.validate()
        let file = try url(snapshot.key)
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= 32 * 1024 * 1024 else { throw EditorContinuityFailure.limit }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: file.path), (try? decode(file)) == nil {
            try FileManager.default.copyItem(at: file, to: directory.appendingPathComponent("damaged-" + UUID().uuidString + ".json"))
        }
        try data.write(to: file, options: .atomic)
        try JSONEncoder().encode(snapshot.key).write(to: directory.appendingPathComponent("last.json"), options: .atomic)
    }
    func backup(_ item: EditorSyncReview) throws {
        try queue.sync {
            let folder = directory.appendingPathComponent("SyncBackups", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(item).write(to: folder.appendingPathComponent(item.id.uuidString + ".json"), options: .atomic)
            let summary = EditorSyncBackupSummary(id: item.id, date: Date(), path: item.path, source: item.source)
            try JSONEncoder().encode(summary).write(to: folder.appendingPathComponent(item.id.uuidString + ".meta.json"), options: .atomic)
            try JSONEncoder().encode(item.id).write(to: directory.appendingPathComponent("last-backup.json"), options: .atomic)
            for old in try summaries().dropFirst(20) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(old.id.uuidString + ".json"))
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(old.id.uuidString + ".meta.json"))
            }
        }
    }
    private func summaries() throws -> [EditorSyncBackupSummary] {
        let folder = directory.appendingPathComponent("SyncBackups", isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).compactMap { file -> EditorSyncBackupSummary? in
            guard file.lastPathComponent.hasSuffix(".meta.json"), let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 4097), data.count <= 4096,
                  let summary = try? JSONDecoder().decode(EditorSyncBackupSummary.self, from: data),
                  file.lastPathComponent == summary.id.uuidString + ".meta.json" else { return nil }
            return summary
        }.sorted { $0.date > $1.date }
    }
    func backupSummaries() throws -> [EditorSyncBackupSummary] { try queue.sync { try summaries() } }
    func loadBackup(_ id: UUID) throws -> EditorSyncReview {
        try queue.sync {
            let file = directory.appendingPathComponent("SyncBackups/" + id.uuidString + ".json")
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data()
            guard data.count <= 32 * 1024 * 1024 else { throw EditorContinuityFailure.limit }
            let value = try JSONDecoder().decode(EditorSyncReview.self, from: data)
            guard value.id == id else { throw EditorContinuityFailure.stale }
            return value
        }
    }
    func latestBackup() throws -> EditorSyncReview? {
        try queue.sync {
            let pointer = directory.appendingPathComponent("last-backup.json")
            guard FileManager.default.fileExists(atPath: pointer.path) else { return nil }
            let id = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: pointer))
            let file = directory.appendingPathComponent("SyncBackups/" + id.uuidString + ".json")
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data()
            guard data.count <= 32 * 1024 * 1024 else { throw EditorContinuityFailure.limit }
            return try JSONDecoder().decode(EditorSyncReview.self, from: data)
        }
    }
}

// The standalone core test target compiles this file without the app's UI catalog.
private func localizedEditorContinuityCore(_ vi: String, _ en: String, values: [String] = []) -> String {
    #if os(iOS)
    return L10n.tr(vi, en, values: values)
    #else
    return vi
    #endif
}
