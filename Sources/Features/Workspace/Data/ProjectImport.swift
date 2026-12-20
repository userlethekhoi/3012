import Foundation

enum ProjectImport {
    static func copyTree(_ source: URL, to target: URL, path: String, remaining: inout Int64,
                         entries: inout Int, depth: Int = 0, onProtected: (() -> Void)? = nil) throws {
        try Task.checkCancellation()
        guard depth <= 64, entries > 0 else { throw CocoaError(.fileReadTooLarge) }
        entries -= 1
        guard ProjectFileCatalog.allowed(path) else { throw CocoaError(.fileReadNoPermission) }
        let item = try ProjectFileCatalog.entry(source, path: path)
        let fm = FileManager.default
        if item.folder {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                if child.lastPathComponent == ".DS_Store" { continue }
                let relative = try ProjectFileCatalog.child(child.lastPathComponent, in: path)
                if let onProtected, !ProjectFileCatalog.allowed(relative) {
                    guard entries > 0 else { throw CocoaError(.fileReadTooLarge) }
                    entries -= 1
                    onProtected()
                    continue
                }
                try copyTree(child, to: target.appendingPathComponent(child.lastPathComponent),
                             path: relative, remaining: &remaining, entries: &entries, depth: depth + 1, onProtected: onProtected)
            }
        } else {
            guard item.bytes >= 0, item.bytes <= remaining else { throw CocoaError(.fileReadTooLarge) }
            // File providers can grant byte access without granting metadata/ACL copying.
            // Copy the contents into a fresh file owned by this app.
            let input = try FileHandle(forReadingFrom:source)
            defer { try? input.close() }
            try Data().write(to:target,options:.withoutOverwriting)
            let output = try FileHandle(forWritingTo:target)
            do {
                var left = item.bytes
                while left > 0 {
                    try Task.checkCancellation()
                    guard let chunk = try input.read(upToCount:Int(min(left,256 * 1024))), !chunk.isEmpty else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    try output.write(contentsOf:chunk)
                    left -= Int64(chunk.count)
                }
                try output.close()
            } catch {
                try? output.close()
                throw error
            }
            guard try ProjectFileCatalog.entry(source,path:path) == item else { throw CocoaError(.fileReadUnknown) }
            let copy = try ProjectFileCatalog.entry(target, path: path)
            guard !copy.folder, copy.bytes == item.bytes else { throw CocoaError(.fileReadUnknown) }
            remaining -= copy.bytes
        }
    }

    static func availablePath(_ name: String, parent: String, root: URL, folder: Bool, keepBoth: Bool = false) throws -> String {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        for index in 1...999 {
            let candidate = index == 1 ? name : "\(stem) (\(index))" + (ext.isEmpty ? "" : "." + ext)
            let path = try ProjectFileCatalog.child(candidate, in: parent)
            let target = try ProjectFileCatalog.resolve(path, root: root)
            if !FileManager.default.fileExists(atPath: target.path) { return path }
            guard keepBoth || (!folder && ext.lowercased() == "3105") else { break }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    static func stage(_ urls:[URL], folderOnly: Bool = false) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        do {
            var remaining:Int64 = 512 * 1024 * 1024
            var entries = 20_000
            for url in urls {
                try Task.checkCancellation()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var issue:NSError?
                var outcome:Result<Void,Error>?
                NSFileCoordinator().coordinate(readingItemAt:url,options:.withoutChanges,error:&issue) { source in
                    outcome = Result {
                        let name = try ProjectFileCatalog.child(url.lastPathComponent,in:"")
                        if folderOnly {
                            guard try ProjectFileCatalog.entry(source, path: name).folder else { throw CocoaError(.fileReadUnknown) }
                        }
                        let stagedPath = dir.resolvingSymlinksInPath().path
                        guard !stagedPath.hasPrefix(source.resolvingSymlinksInPath().path + "/") else {
                            throw CocoaError(.fileReadNoPermission)
                        }
                        try copyTree(source, to: dir.appendingPathComponent(name), path: name,
                                     remaining: &remaining, entries: &entries)
                    }
                }
                if let issue { throw issue }
                guard let outcome else { throw CocoaError(.fileReadUnknown) }
                try outcome.get()
            }
            return dir
        } catch {
            try? fm.removeItem(at:dir)
            throw error
        }
    }
}
