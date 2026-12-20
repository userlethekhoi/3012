import Foundation
import CryptoKit
import ZIPFoundation

enum ProjectFileReport {
    static func generate(_ item:ProjectEntry, root:URL, contents:Bool) throws -> [String] {
        let url = try ProjectFileCatalog.checked(item,root:root)
        if item.folder {
            let result = try ProjectFileCatalog.list(root:root,directory:item.path,query:"",hidden:true,storage:true,order:.size)
            let total = ByteCountFormatter.string(fromByteCount:result.bytes,countStyle:.file)
            return ["\(result.limited ? "≥ " : "")\(result.files) · \(total)"] +
                result.entries.prefix(50).map { "\($0.size)   \($0.path)" }
        }
        if contents {
            let zip = try Archive(url:url,accessMode:.read)
            var lines:[String] = []
            for member in zip {
                try Task.checkCancellation()
                guard lines.count < 1000 else { lines.append("…"); break }
                let size = ByteCountFormatter.string(fromByteCount:Int64(clamping:member.uncompressedSize),countStyle:.file)
                lines.append("\(size)   \(member.path.prefix(512))")
            }
            _ = try ProjectFileCatalog.checked(item,root:root)
            return lines
        }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        var digest = SHA256()
        var count:Int64 = 0
        while let chunk = try handle.read(upToCount:256*1024), !chunk.isEmpty {
            try Task.checkCancellation()
            count += Int64(chunk.count)
            guard count <= item.bytes else { throw CocoaError(.fileReadUnknown) }
            digest.update(data:chunk)
        }
        guard count == item.bytes else { throw CocoaError(.fileReadUnknown) }
        _ = try ProjectFileCatalog.checked(item,root:root)
        return [digest.finalize().map { String(format:"%02x",$0) }.joined()]
    }
}
