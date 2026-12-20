import Foundation
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif

struct ProjectEntry: Identifiable, Hashable, Sendable {
    let path: String
    let folder: Bool
    let bytes: Int64
    let modified: Date
    let inode: UInt64
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var ext: String { (name as NSString).pathExtension.lowercased() }
    var isRAR:Bool { ext == "rar" || Self.legacyIndex(ext) != nil }
    static func legacyIndex(_ ext:String) -> Int? {
        let bytes = Array(ext.utf8)
        guard bytes.count == 3, (114...122).contains(bytes[0]), (48...57).contains(bytes[1]),
              (48...57).contains(bytes[2]) else { return nil }
        return Int(bytes[0]-114)*100 + Int(bytes[1]-48)*10 + Int(bytes[2]-48) + 1
    }
    static func numbered(_ name:String) -> (stem:String,index:Int,width:Int)? {
        guard name.lowercased().hasSuffix(".rar") else { return nil }
        let base = String(name.dropLast(4))
        guard let marker = base.range(of:".part",options:[.backwards,.caseInsensitive]), marker.lowerBound != base.startIndex else { return nil }
        let digits = base[marker.upperBound...]
        guard (1...8).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let index = Int(digits) else { return nil }
        return (String(base[..<marker.lowerBound]),index,digits.count)
    }
    var unpackName:String {
        Self.numbered(name)?.stem ?? (name as NSString).deletingPathExtension
    }
    var size: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

enum ProjectFileCatalog {
    enum Order: CaseIterable { case name, date, size, kind }
    enum Filter: String, CaseIterable, Sendable {
        case any = "All", folders = "Folders", files = "Files only", images = "Images", archives = "Archives", large = "≥ 10 MB", empty = "0 B"
        func accepts(_ item:ProjectEntry) -> Bool {
            switch self {
            case .any: return true
            case .folders: return item.folder
            case .files: return !item.folder
            case .images: return !item.folder && ["jpg","jpeg","heic","png","gif","webp","tiff","avif","svg"].contains(item.ext)
            case .archives: return !item.folder && (item.isRAR || ["zip","7z","gz","ipa","tar","xz","bz2"].contains(item.ext))
            case .large: return !item.folder && item.bytes >= 10_000_000
            case .empty: return !item.folder && item.bytes == 0
            }
        }
    }
    struct Page: Sendable {
        var entries: [ProjectEntry] = []
        var bytes: Int64 = 0
        var files = 0
        var limited = false
    }

    static func allowed(_ path: String) -> Bool {
        !ProjectFileAccess.hasProtectedSegment(path) && !AgentContextSecretGuard.isSensitivePath(path)
            && !path.split(separator: "/").contains(".ExternalMirror")
    }

    static func resolve(_ path: String, root: URL) throws -> URL {
        guard !path.isEmpty, allowed(path) else { throw CocoaError(.fileReadNoPermission) }
        return try ProjectFileAccess.target(path, root: root)
    }

    static func entry(_ url: URL, path: String) throws -> ProjectEntry {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let type = attrs[.type] as? FileAttributeType
        guard type == .typeDirectory || type == .typeRegular else { throw CocoaError(.fileReadNoPermission) }
        return ProjectEntry(path: path, folder: type == .typeDirectory,
                            bytes: (attrs[.size] as? NSNumber)?.int64Value ?? 0,
                            modified: attrs[.modificationDate] as? Date ?? .distantPast,
                            inode: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
    }

    static func checked(_ item: ProjectEntry, root: URL) throws -> URL {
        let url = try resolve(item.path, root: root)
        guard try entry(url, path: item.path) == item else { throw CocoaError(.fileReadUnknown) }
        return url
    }

    static func child(_ name: String, in parent: String) throws -> String {
        guard name != ".", name != "..", !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { throw CocoaError(.fileWriteInvalidFileName) }
        return parent.isEmpty ? name : parent + "/" + name
    }

    // Read just the visible directory. Only search and storage analysis descend further.
    static func list(root: URL, directory: String, query: String, hidden: Bool, storage: Bool, order: Order, filter: Filter = .any, reverse: Bool = false) throws -> Page {
        let base = directory.isEmpty ? root : try resolve(directory, root: root)
        var page = Page()
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let recursive = filter != .any || storage || !needle.isEmpty
        var pending = [(base, directory)]
        var visited = 0
        outer: while let (dir, prefix) = pending.popLast() {
            try Task.checkCancellation()
            if !prefix.isEmpty { _ = try resolve(prefix, root: root) }
            let children = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                       options: hidden ? [] : [.skipsHiddenFiles])
            for url in children {
                try Task.checkCancellation()
                visited += 1
                if visited > 50000 { page.limited = true; break outer }
                let path = try child(url.lastPathComponent, in: prefix)
                guard allowed(path), let item = try? entry(url, path: path) else { continue }
                if item.folder && recursive { pending.append((url,path)) }
                if !filter.accepts(item) { continue }
                if storage && item.folder { continue }
                if !needle.isEmpty && !item.name.localizedStandardContains(needle) { continue }
                if !item.folder { page.files += 1; page.bytes += item.bytes }
                page.entries.append(item)
            }
        }
        try Task.checkCancellation()
        page.entries.sort { a, b in
            if a.folder != b.folder { return a.folder }
            if storage || order == .size {
                if a.bytes != b.bytes { return a.bytes > b.bytes }
            } else if order == .date && a.modified != b.modified { return a.modified > b.modified }
            else if order == .kind && a.ext != b.ext { return a.ext < b.ext }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        if reverse && !storage { page.entries.reverse() }
        return page
    }

    static func destination(_ name: String, in parent: String, root: URL) throws -> URL {
        let target = try resolve(child(name, in: parent), root: root)
        guard !FileManager.default.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
        return target
    }

    // Validate every selected tree before starting a destructive batch.
    static func validateMutation(_ items: [ProjectEntry], root: URL) throws {
        let paths = Set(items.map(\.path))
        var pending = items
        var count = 0
        while let item = pending.popLast() {
            try Task.checkCancellation()
            count += 1
            guard count <= 50000 else { throw CocoaError(.fileReadTooLarge) }
            let source = try checked(item, root: root)
            if !item.folder { continue }
            for url in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                let path = try child(url.lastPathComponent, in: item.path)
                guard allowed(path), !paths.contains(path) else { throw CocoaError(.fileReadNoPermission) }
                pending.append(try entry(url, path: path))
            }
            _ = try checked(item, root: root)
        }
    }

    // Copy only regular entries. A protected child or link aborts the entire staged copy.
    static func stage(_ items: [ProjectEntry], root: URL, archive: Bool) throws -> URL {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        do {
            let payload = scratch.appendingPathComponent("payload", isDirectory: true)
            try fm.createDirectory(at: payload, withIntermediateDirectories: false)
            var count = 0
            var bytes: Int64 = 0
            var pending = items.map { ($0, payload) }
            while let (item, parent) = pending.popLast() {
                try Task.checkCancellation()
                count += 1
                guard count <= 10000 else { throw CocoaError(.fileReadTooLarge) }
                let src = try checked(item, root: root)
                let dest = parent.appendingPathComponent(item.name)
                if item.folder {
                    try fm.createDirectory(at: dest, withIntermediateDirectories: false)
                    for childURL in try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil) {
                        let path = try child(childURL.lastPathComponent, in: item.path)
                        guard allowed(path) else { throw CocoaError(.fileReadNoPermission) }
                        pending.append((try entry(childURL, path: path), dest))
                    }
                } else {
                    guard item.bytes <= 512 * 1024 * 1024 - bytes else { throw CocoaError(.fileReadTooLarge) }
                    bytes += item.bytes
                    try fm.copyItem(at: src, to: dest)
                    guard try !entry(dest, path: item.path).folder else { throw CocoaError(.fileReadUnknown) }
                    _ = try checked(item, root: root)
                }
            }
            if archive {
                #if canImport(ZIPFoundation)
                try fm.zipItem(at: payload, to: scratch.appendingPathComponent("packed.zip"), shouldKeepParent: false)
                #else
                throw CocoaError(.featureUnsupported)
                #endif
            }
            return scratch
        } catch {
            try? fm.removeItem(at: scratch)
            throw error
        }
    }
}
