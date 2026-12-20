import Foundation
import libarchive

enum ProjectUnpack {
    static func stage(_ item:ProjectEntry,root:URL,password:String,work:ArchiveWork = ArchiveWork()) throws -> URL {
        let fm = FileManager.default
        try work.check()
        guard item.bytes <= ArchiveWork.limit else { throw CocoaError(.fileReadTooLarge) }
        try work.ensureSpace(0)
        let source = try ProjectFileCatalog.checked(item,root:root)
        #if os(iOS) || (canImport(Cunrar) && canImport(PLzmaSDK))
        if item.isRAR || (!password.isEmpty && item.ext == "7z") {
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            try fm.createDirectory(at:dir,withIntermediateDirectories:false)
            do {
                if item.isRAR {
                    try ProjectRARVolumes.extract(item,root:root,password:password,to:dir,work:work)
                } else {
                    try ProjectProtectedArchive.extract(source,rar:false,password:password,to:dir,work:work)
                }
                try work.check()
                _ = try ProjectFileCatalog.checked(item,root:root)
                return dir
            } catch {
                try? fm.removeItem(at:dir)
                try work.check()
                throw error
            }
        }
        #endif
        guard !item.folder, let reader = archive_read_new() else { throw CocoaError(.fileReadUnknown) }
        defer { archive_read_free(reader) }
        archive_read_support_format_7zip(reader)
        archive_read_support_format_rar(reader)
        archive_read_support_format_rar5(reader)
        archive_read_support_format_zip(reader)
        if !password.isEmpty { archive_read_add_passphrase(reader,password) }
        func failure() -> Error {
            let reason = archive_error_string(reader).map { String(cString:$0) } ?? item.name
            return NSError(domain:"3012.Archive",code:1,userInfo:[NSLocalizedDescriptionKey:reason])
        }
        guard archive_read_open_filename(reader,source.path,65536) == ARCHIVE_OK else { throw failure() }
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        do {
            var count = 0, budget = ArchiveWork.limit
            var seen = Set<String>()
            var buffer = [UInt8](repeating:0,count:65536)
            while true {
                try work.check()
                var entry:OpaquePointer?
                let status = archive_read_next_header(reader,&entry)
                if status == ARCHIVE_EOF { break }
                guard status == ARCHIVE_OK, let entry, let raw = archive_entry_pathname_utf8(entry),
                      let name = String(validatingUTF8:raw), !name.hasPrefix("/"), !name.contains("\\"),
                      !name.contains(":"), archive_entry_symlink(entry) == nil, archive_entry_hardlink(entry) == nil
                else { throw failure() }
                let kind = Int(archive_entry_filetype(entry))
                let folder = kind == 0o040000
                guard folder || kind == 0o100000 else { throw CocoaError(.fileReadNoPermission) }
                var components = name.split(separator:"/",omittingEmptySubsequences:false)
                if folder && components.last == "" { components.removeLast() }
                while components.first == "." { components.removeFirst() }
                if components.isEmpty && folder { continue }
                count += 1
                guard count <= 10000, components.count <= 64, name.utf8.count <= 4096 else { throw CocoaError(.fileReadTooLarge) }
                let path = components.joined(separator:"/")
                guard seen.insert(path.lowercased()).inserted else { throw CocoaError(.fileWriteFileExists) }
                let url = try ProjectFileCatalog.resolve(path,root:dir)
                try fm.createDirectory(at:folder ? url : url.deletingLastPathComponent(),withIntermediateDirectories:true)
                if folder { continue }
                let expected = archive_entry_size(entry)
                guard expected <= budget else { throw CocoaError(.fileReadTooLarge) }
                try work.ensureSpace(max(0,expected))
                work.progress(0,bytes:ArchiveWork.limit-budget,name:url.lastPathComponent)
                var written:Int64 = 0
                try Data().write(to:url,options:.withoutOverwriting)
                let out = try FileHandle(forWritingTo:url)
                defer { try? out.close() }
                while true {
                    try work.check()
                    let n = buffer.withUnsafeMutableBytes { archive_read_data(reader,$0.baseAddress,$0.count) }
                    if n == 0 { break }
                    guard n > 0 else { throw failure() }
                    guard n <= budget else { throw CocoaError(.fileReadTooLarge) }
                    budget -= Int64(n)
                    written += Int64(n)
                    try work.written(ArchiveWork.limit-budget,fraction:Double(archive_filter_bytes(reader,-1))/Double(max(1,item.bytes)))
                    try buffer.withUnsafeMutableBytes { ptr in
                        try out.write(contentsOf:Data(bytesNoCopy:ptr.baseAddress!,count:n,deallocator:.none))
                    }
                }
                if archive_entry_size_is_set(entry) != 0 && written != expected { throw failure() }
                try out.close()
            }
            guard count > 0, archive_read_close(reader) == ARCHIVE_OK else { throw failure() }
            _ = try ProjectFileCatalog.checked(item,root:root)
            return dir
        } catch {
            try? fm.removeItem(at:dir)
            throw error
        }
    }
}
