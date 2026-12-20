import Foundation

@main
enum LargeTextDocumentTests {
    typealias Doc = LargeTextDocument
    static func main() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:folder) }
        let url = folder.appendingPathComponent("client_entry.lua")
        let backup = folder.appendingPathComponent("client_entry.lua.bak")
        let source = Data(("\u{FEFF}" + String(repeating:"local tên = '🌱'\r\n", count:157286) + "return 'END'").utf8)
        try source.write(to:url)
        let revision = try Doc.Revision.read(url)!
        let insensitive = try Doc.locate(url,revision:revision,query:"TÊN",matchCase:false)
        let sensitive = try Doc.locate(url,revision:revision,query:"TÊN",matchCase:true)
        precondition(insensitive == 9 && sensitive == nil)
        let boundaryURL = folder.appendingPathComponent("boundary.txt")
        try Data((String(repeating:"a",count:Doc.page-2)+"Xin CHÀO").utf8).write(to:boundaryURL)
        let crossing = try Doc.locate(boundaryURL,revision:Doc.Revision.read(boundaryURL)!,query:"xin chào",matchCase:false)
        precondition(crossing == Doc.page-2)
        print("PASS: case-insensitive Vietnamese search and byte offsets across page boundary")
        let full = try Doc.load(url,revision:revision,full:true)
        precondition(Data(full.text.utf8)==source)
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try full.prepare("unexpected",backup:backup)
        }
        do { _ = try await cancelled.value; fatalError("cancelled write") } catch is CancellationError {}
        let untouched = try Data(contentsOf:url)
        precondition(untouched == source && !fm.fileExists(atPath:backup.path))
        print("PASS cancel before write")
        let first = try Doc.load(url,revision:revision,full:false)
        let middle = try Doc.load(url,revision:revision,full:false,offset:first.range.upperBound)
        let before = try Doc.load(url,revision:revision,full:false,endingAt:middle.range.lowerBound)
        precondition(before.range.upperBound==middle.range.lowerBound)
        let line = try Doc.locate(url,revision:revision,query:"",line:157287)
        let found = try Doc.locate(url,revision:revision,query:"return 'END'")
        precondition(line==found && found==source.count-12)
        let patch = "local a = 1\r\n" + middle.text
        var expected = source
        expected.replaceSubrange(middle.range,with:patch.utf8)
        let stage = try middle.prepare(patch,backup:backup)
        try stage.commit()
        let saved = try Data(contentsOf:url)
        let original = try Data(contentsOf:backup)
        precondition(saved == expected && original == source)
        print("PASS Lua \(source.count) bytes UTF-8 BOM, CRLF, jump, paging, backup, suffix")
        let current = try Doc.load(url,revision:Doc.Revision.read(url)!,full:true)
        let fullChange = current.text.replacingOccurrences(of:"local a = 1",with:"local a = 2")
        let edited = try current.prepare(fullChange,backup:backup)
        try edited.commit()
        let editedDisk = try Data(contentsOf:url)
        let secondBackup = try Data(contentsOf:backup)
        precondition(editedDisk==Data(fullChange.utf8) && secondBackup==saved)
        let stale = try Doc.load(url,revision:Doc.Revision.read(url)!,full:false)
        let pending = try stale.prepare("partial",backup:nil)
        defer { pending.discard() }
        try Data("someone else".utf8).write(to:url,options:.atomic)
        do { try pending.commit(); fatalError("stale write") } catch TextFileTransaction.Failure.conflict {}
        let other = try Data(contentsOf:url)
        precondition(other==Data("someone else".utf8))
        print("PASS full edit, atomic conflict")
        let long = String(repeating:"a",count:Doc.page-2) + "🎯" + String(repeating:"b",count:Doc.page+1) + "tail"
        try Data(long.utf8).write(to:url)
        let longRevision = try Doc.Revision.read(url)!
        var pos = 0, text = ""
        while pos < longRevision.size {
            let p = try Doc.load(url,revision:longRevision,full:false,offset:pos)
            precondition(p.range.upperBound>pos)
            text += p.text
            pos = p.range.upperBound
        }
        let cross = try Doc.locate(url,revision:longRevision,query:"🎯")
        precondition(text==long && cross==Doc.page-2)
        try Data([255,0,10]).write(to:url)
        do { _ = try Doc.load(url,revision:Doc.Revision.read(url)!,full:true); fatalError("binary") } catch {}
        try fm.removeItem(at:url)
        try fm.createSymbolicLink(at:url,withDestinationURL:backup)
        do { _ = try Doc.load(url,revision:revision,full:true); fatalError("symlink") } catch {}
        try fm.removeItem(at:url)
        try Data().write(to:url)
        let handle = try FileHandle(forWritingTo:url)
        try handle.truncate(atOffset:UInt64(Doc.maximum+1))
        try handle.seek(toOffset:0)
        try handle.write(contentsOf:Data(repeating:65,count:Doc.page))
        try handle.close()
        let oversized = try Doc.load(url,revision:Doc.Revision.read(url)!,full:false)
        precondition(!oversized.writable)
        do { _ = try oversized.prepare("bad",backup:nil); fatalError("oversized") } catch {}
        let size = 50 * Doc.mib
        let block = Data(repeating: 65, count: Doc.mib)
        try Data().write(to:url,options:.atomic)
        let dest = try FileHandle(forWritingTo:url)
        for _ in 0..<50 { try dest.write(contentsOf:block) }
        try dest.write(contentsOf:Data("tail".utf8))
        try dest.close()
        let huge = try Doc.Revision.read(url)!
        do { _ = try Doc.load(url,revision:huge,full:true); fatalError("full beyond limit") } catch {}
        let part = try Doc.load(url,revision:huge,full:false,offset:size)
        let write = try part.prepare("new end",backup:nil)
        try write.commit()
        let newRevision = try Doc.Revision.read(url)!
        let tail = try Doc.load(url,revision:newRevision,full:false,offset:size-4)
        precondition(tail.text=="AAAAnew end" && newRevision.size==size+7)
        print("PASS 50 MiB page write and last bytes")
        print("PASS UTF-8 crossing, binary, symlink, >200MiB")
    }
}
