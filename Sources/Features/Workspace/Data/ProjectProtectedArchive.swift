import Foundation
import Cunrar
import PLzmaSDK

enum ProjectProtectedArchive {
    enum Failure:Error { case invalid, unsupported, missingPart, invalidPart }

    private struct Output {
        let directory:URL
        var seen = Set<String>()
        var remaining = UInt64(ArchiveWork.limit)

        mutating func target(_ name:String,folder:Bool,size:UInt64) throws -> URL {
            let raw = name.replacingOccurrences(of:"\\",with:"/")
            guard !raw.hasPrefix("/"), !raw.contains(":"), !raw.contains("\0"), raw.utf8.count <= 4096 else { throw Failure.invalid }
            var parts = raw.split(separator:"/",omittingEmptySubsequences:false)
            if folder && parts.last == "" { parts.removeLast() }
            while parts.first == "." { parts.removeFirst() }
            let path = parts.joined(separator:"/")
            guard parts.count <= 64, seen.count < 10000, size <= remaining else { throw CocoaError(.fileReadTooLarge) }
            guard seen.insert(path.lowercased()).inserted else { throw CocoaError(.fileWriteFileExists) }
            remaining -= size
            let url = try ProjectFileCatalog.resolve(path,root:directory)
            try FileManager.default.createDirectory(at:folder ? url : url.deletingLastPathComponent(),withIntermediateDirectories:true)
            if !folder && FileManager.default.fileExists(atPath:url.path) { throw CocoaError(.fileWriteFileExists) }
            return url
        }
    }

    static func extract(_ url:URL,rar:Bool,password:String,to directory:URL,volumeCount:Int = 1,work:ArchiveWork) throws {
        guard (rar || !password.isEmpty), !password.contains("\0") else { throw Failure.invalid }
        if rar { try readRAR(url,password,directory,volumeCount,work) }
        else {
            do { try readSeven(url,password,directory,work) }
            catch is PLzmaSDK.Exception { throw Failure.invalid }
        }
    }

    private final class SevenProgress:PLzmaSDK.DecoderDelegate {
        let work:ArchiveWork
        var total:Int64 = 0
        init(_ work:ArchiveWork) { self.work = work }
        func decoder(decoder:PLzmaSDK.Decoder,path:String,progress:Double) {
            guard progress.isFinite else { return }
            work.progress(progress,bytes:Int64(Double(total)*min(1,max(0,progress))),name:(path as NSString).lastPathComponent)
        }
    }

    private static func readSeven(_ url:URL,_ password:String,_ directory:URL,_ work:ArchiveWork) throws {
        let input = try InStream(path:PLzmaSDK.Path(url.path))
        let observer = SevenProgress(work)
        let decoder = try PLzmaSDK.Decoder(stream:input,fileType:.sevenZ,delegate:observer)
        work.onCancel { try? decoder.abort() }
        defer { work.onCancel(nil); withExtendedLifetime(observer) {} }
        try work.check()
        try decoder.setPassword(password)
        guard try decoder.open() else { throw Failure.invalid }
        let count = try decoder.count()
        guard count > 0, count <= 10000 else { throw Failure.unsupported }
        var output = Output(directory:directory)
        let streams = try ItemOutStreamArray(capacity:count)
        var files:[(URL,UInt64)] = []
        for index in 0..<count {
            try work.check()
            let item = try decoder.item(at:index)
            let target = try output.target(item.path().description,folder:item.isDir,size:item.size)
            if !item.isDir {
                let stream = try OutStream(path:PLzmaSDK.Path(target.path))
                try streams.add(item:item,stream:stream)
                files.append((target,item.size))
            }
        }
        observer.total = ArchiveWork.limit - Int64(output.remaining)
        try work.ensureSpace(observer.total)
        if !files.isEmpty {
            guard try decoder.extract(itemsToStreams:streams) else { throw Failure.invalid }
        }
        for (target,size) in files {
            try work.check()
            let entry = try ProjectFileCatalog.entry(target,path:target.lastPathComponent)
            guard !entry.folder, entry.bytes == size else { throw Failure.invalid }
        }
    }

    private final class Sink {
        let work:ArchiveWork
        let volumes:Int
        var total:Int64 = 0
        var packed:Double = 0
        var ratio:Double = 0
        let sourceSize:Double
        init(_ work:ArchiveWork,_ volumes:Int,_ size:Int64) {
            self.work = work
            self.volumes = volumes
            sourceSize = Double(max(1,size))
        }
        var passphrase:[Int32] = []
        var openedParts = 1
        var missingPart = false
        var file:FileHandle?
        var remaining:UInt64 = 0
        var error:Error?
        func append(_ address:Int,_ count:Int) -> Int32 {
            guard !Task.isCancelled, let file, let ptr = UnsafeRawPointer(bitPattern:address),
                  count >= 0, count <= remaining else { return -1 }
            do {
                total += Int64(count)
                packed += Double(count)*ratio
                let fraction = volumes > 1 ? Double(openedParts-1)/Double(volumes) : packed/sourceSize
                try work.written(total,fraction:fraction)
                try file.write(contentsOf:Data(bytesNoCopy:UnsafeMutableRawPointer(mutating:ptr),count:count,deallocator:.none))
                remaining -= UInt64(count)
                return 1
            } catch { self.error = error; return -1 }
        }
    }

    private static func readRAR(_ url:URL,_ password:String,_ directory:URL,_ volumeCount:Int,_ work:ArchiveWork) throws {
        var output = Output(directory:directory)
        var flags = RAROpenArchiveDataEx()
        flags.OpenMode = UInt32(RAR_OM_EXTRACT)
        let sink = Sink(work,volumeCount,try ProjectFileCatalog.entry(url,path:url.lastPathComponent).bytes)
        sink.passphrase = password.unicodeScalars.map { Int32($0.value) } + [0]
        let retained = Unmanaged.passRetained(sink)
        defer { retained.release() }
        flags.UserData = Int(bitPattern:retained.toOpaque())
        flags.Callback = { event,context,addr,len in
            guard let raw = UnsafeRawPointer(bitPattern:context) else { return -1 }
            let owner = Unmanaged<Sink>.fromOpaque(raw).takeUnretainedValue()
            if event == UCM_CHANGEVOLUMEW.rawValue || event == UCM_CHANGEVOLUME.rawValue {
                if len == RAR_VOL_NOTIFY {
                    // UnRAR reports every transition twice, once per string encoding.
                    if event == UCM_CHANGEVOLUMEW.rawValue { owner.openedParts += 1 }
                    return 1
                }
                owner.missingPart = true
                return -1
            }
            if event == UCM_NEEDPASSWORDW.rawValue, owner.passphrase.count > 1, len >= owner.passphrase.count,
               let dest = UnsafeMutablePointer<Int32>(bitPattern:addr) {
                for (index,scalar) in owner.passphrase.enumerated() { dest[index] = scalar }
                return 1
            }
            guard event == UCM_PROCESSDATA.rawValue else { return -1 }
            return owner.append(addr,len)
        }
        var path = url.path.utf8CString
        try path.withUnsafeMutableBufferPointer { chars in
            flags.ArcName = chars.baseAddress
            guard let archive = RAROpenArchiveEx(&flags) else { throw Failure.invalid }
            defer { RARCloseArchive(archive) }
            if flags.Flags & UInt32(ROADF_VOLUME) != 0 && flags.Flags & UInt32(ROADF_FIRSTVOLUME) == 0 {
                throw Failure.missingPart
            }
            while true {
                try work.check()
                var header = RARHeaderDataEx()
                let result = RARReadHeaderEx(archive,&header)
                if sink.missingPart || result == ERAR_EOPEN { throw Failure.missingPart }
                if result == ERAR_END_ARCHIVE { break }
                guard result == ERAR_SUCCESS else { throw Failure.invalid }
                guard header.RedirType == 0, header.DictSize <= 131072,
                      header.Flags & UInt32(RHDF_SPLITBEFORE) == 0 else { throw Failure.unsupported }
                let name = withUnsafeBytes(of:&header.FileName) { String(decoding:$0.prefix(while:{ $0 != 0 }),as:UTF8.self) }
                let folder = header.Flags & UInt32(RHDF_DIRECTORY) != 0
                let size = UInt64(header.UnpSizeHigh) << 32 | UInt64(header.UnpSize)
                let target = try output.target(name,folder:folder,size:size)
                try work.ensureSpace(Int64(size))
                work.progress(0,bytes:sink.total,name:target.lastPathComponent)
                let packed = UInt64(header.PackSizeHigh) << 32 | UInt64(header.PackSize)
                sink.ratio = Double(packed)/Double(max(1,size))
                sink.remaining = size
                if !folder {
                    try Data().write(to:target,options:.withoutOverwriting)
                    sink.file = try FileHandle(forWritingTo:target)
                }
                // TEST streams decoded bytes to our sink. Never let the archive choose a disk path.
                let status = RARProcessFile(archive,RAR_TEST,nil,nil)
                try sink.file?.close()
                sink.file = nil
                if sink.missingPart || status == ERAR_EOPEN { throw Failure.missingPart }
                if let error = sink.error { throw error }
                guard status == ERAR_SUCCESS, sink.remaining == 0 else { throw Failure.invalid }
            }
            guard sink.openedParts == volumeCount else { throw Failure.invalidPart }
            guard !output.seen.isEmpty else { throw Failure.invalid }
        }
    }
}
