import Foundation

enum ProjectRARVolumes {
    typealias Failure = ProjectProtectedArchive.Failure

    // Give UnRAR a private directory containing only checked, regular siblings.
    // The decoder may open the next volume before reporting a volume change.
    static func extract(_ item:ProjectEntry,root:URL,password:String,to output:URL,work:ArchiveWork) throws {
        let fm = FileManager.default
        let selected = try ProjectFileCatalog.checked(item,root:root)
        let parent = (item.path as NSString).deletingLastPathComponent
        let numbered = ProjectEntry.numbered(item.name)
        let stem = item.unpackName
        let prefix = stem.lowercased() + "."
        var parts:[Int:ProjectEntry] = [:]
        let siblings = try fm.contentsOfDirectory(at:selected.deletingLastPathComponent(),includingPropertiesForKeys:nil)
        for sibling in siblings {
            try work.check()
            let name = sibling.lastPathComponent
            guard name.lowercased().hasPrefix(prefix) else { continue }
            let index:Int
            if numbered != nil {
                guard let n = ProjectEntry.numbered(name), n.stem.caseInsensitiveCompare(stem) == .orderedSame else { continue }
                guard n.index > 0 else { throw Failure.invalidPart }
                index = n.index-1
            } else {
                let suffix = String(name.lowercased().dropFirst(prefix.count))
                if suffix == "rar" { index = 0 }
                else if let part = ProjectEntry.legacyIndex(suffix) { index = part }
                else { continue }
            }
            guard index < 1024, parts[index] == nil else { throw Failure.invalidPart }
            let path = try ProjectFileCatalog.child(name,in:parent)
            let url = try ProjectFileCatalog.resolve(path,root:root)
            let entry = try ProjectFileCatalog.entry(url,path:path)
            guard !entry.folder, entry.bytes > 0 else { throw Failure.invalidPart }
            parts[index] = entry
        }
        guard let first = parts[0], parts.values.contains(item), parts.keys.max() == parts.count-1 else {
            throw Failure.missingPart
        }
        let width = ProjectEntry.numbered(first.name)?.width ?? 0
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:scratch,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:scratch) }
        var total:Int64 = 0
        for part in parts.values {
            guard part.bytes <= ArchiveWork.limit-total else { throw CocoaError(.fileReadTooLarge) }
            total += part.bytes
        }
        try work.ensureSpace(total)
        var offset:Int64 = 0
        var start:URL?
        for i in 0..<parts.count {
            try work.check()
            guard let part = parts[i] else { throw Failure.missingPart }
            let src = try ProjectFileCatalog.checked(part,root:root)
            let name = width == 0 ? "input." + part.ext : "input.part" + String(format:"%0*d",width,i+1) + ".rar"
            let dest = scratch.appendingPathComponent(name)
            try work.copy(src,to:dest,size:part.bytes,offset:offset,total:total)
            offset += part.bytes
            let copy = try ProjectFileCatalog.entry(dest,path:part.path)
            guard !copy.folder, copy.bytes == part.bytes else { throw Failure.invalidPart }
            _ = try ProjectFileCatalog.checked(part,root:root)
            if i == 0 { start = dest }
        }
        guard let start else { throw Failure.missingPart }
        try ProjectProtectedArchive.extract(start,rar:true,password:password,to:output,volumeCount:parts.count,work:work)
        for part in parts.values { _ = try ProjectFileCatalog.checked(part,root:root) }
    }
}
