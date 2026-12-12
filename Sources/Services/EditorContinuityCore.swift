import Foundation

enum EditorContinuityFailure: LocalizedError {
    case invalid(String), limit, stale
    var errorDescription: String? {
        switch self {
        case .invalid(let detail): return detail
        case .limit: return "Vượt ngân sách bản nháp/đồng bộ (8 MiB). Lưu và đóng bớt tab hoặc duyệt bớt thay đổi. / Draft/review budget exceeded."
        case .stale: return "File hoặc bản nháp đã đổi sau khi xem trước. Cập nhật bản xem trước rồi duyệt lại. / Preview is stale."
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
        guard fm.fileExists(atPath: url.path) else {
            if (try? fm.attributesOfItem(atPath: url.path)[.type]) != nil {
                throw EditorContinuityFailure.invalid("Không duyệt symlink hỏng / Broken symlink")
            }
            return Self(entries: [EditorDiskEntry(path: "", kind: .missing, data: nil)])
        }
        var entries: [EditorDiskEntry] = []
        var total = 0
        func append(_ file: URL, path: String) throws {
            let info = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey])
            guard info.isSymbolicLink != true else { throw EditorContinuityFailure.invalid("Symlink cần xử lý thủ công / Review symlinks manually") }
            if info.isDirectory == true {
                entries.append(EditorDiskEntry(path: path, kind: .directory, data: nil))
            } else {
                guard info.isRegularFile == true, let size = info.fileSize, size <= 1_048_576 else { throw EditorContinuityFailure.limit }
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
            let prefix = url.standardizedFileURL.path + "/"
            for case let child as URL in iterator {
                guard child.standardizedFileURL.path.hasPrefix(prefix) else { throw EditorContinuityFailure.stale }
                try append(child, path: String(child.standardizedFileURL.path.dropFirst(prefix.count)))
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
        guard tabs.count <= 64, reviews.count <= 512, bytes <= 8 * 1024 * 1024,
              tabs.allSatisfy({ $0.text.utf8.count <= 1_048_576 && ($0.baseline?.utf8.count ?? 0) <= 1_048_576 }) else {
            throw EditorContinuityFailure.limit
        }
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
