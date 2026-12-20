import Foundation

@main
struct BinaryAndFolderTests {
    static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let src = base.appendingPathComponent("source/docs")
        let target = base.appendingPathComponent("nested/docs")
        try fm.createDirectory(at:src.appendingPathComponent("sub/empty"),withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:base) }
        try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
        let file = src.appendingPathComponent("sub/sample.3105")
        var bytes = Data("3105PATCH\0bplist00".utf8)
        bytes.append(Data(repeating:0xFF,count:2_472_845 - bytes.count))
        try bytes.write(to:file)
        // A provider may supply a temporary URL with no original extension.
        let temporary = base.appendingPathComponent("provider.tmp")
        try bytes.write(to:temporary)
        let offer = try DropCopy(url:temporary,suggested:"AOV")
        try fm.removeItem(at:temporary)
        let staged = try Data(contentsOf:offer.directory.appendingPathComponent(offer.name))
        precondition(offer.name == "AOV.3105" && staged == bytes)
        precondition((try? DropCopy(url:file,suggested:"../AOV.3105")) == nil)
        let folderOffer = try DropCopy(url:src,suggested:"Folder")
        let nested = try Data(contentsOf:folderOffer.directory.appendingPathComponent("Folder/sub/sample.3105"))
        precondition(nested == bytes)
        let pack = base.appendingPathComponent("helpers",isDirectory:true)
        try fm.createDirectory(at:pack.appendingPathComponent("con/rỗng"),withIntermediateDirectories:true)
        for i in 0..<43 {
            let url = pack.appendingPathComponent("con/tệp-\(i).swift")
            try Data("let value = \(i)".utf8).write(to:url)
            try fm.setAttributes([.posixPermissions:0o444],ofItemAtPath:url.path)
        }
        try fm.createDirectory(at:pack.appendingPathComponent(".git"),withIntermediateDirectories:false)
        try Data("fixture".utf8).write(to:pack.appendingPathComponent("con/.env"))
        let tree = try DropCopy(url:pack,suggested:"helpers",folderOnly:true)
        let name = try ProjectImport.availablePath(tree.name,parent:"nested",root:base,folder:true)
        let dest = try ProjectFileCatalog.resolve(name,root:base)
        try fm.moveItem(at:tree.directory.appendingPathComponent(tree.name),to:dest)
        precondition(name == "nested/helpers")
        precondition(tree.skipped == 2)
        precondition(!fm.fileExists(atPath:dest.appendingPathComponent(".git").path))
        precondition(!fm.fileExists(atPath:dest.appendingPathComponent("con/.env").path))
        let sibling = try ProjectImport.availablePath(tree.name,parent:"nested",root:base,folder:true,keepBoth:true)
        precondition(sibling == "nested/helpers (2)")
        precondition(fm.fileExists(atPath:dest.appendingPathComponent("con/rỗng").path))
        for i in 0..<43 {
            let location = "con/tệp-\(i).swift"
            let copied = try Data(contentsOf:dest.appendingPathComponent(location))
            let original = try Data(contentsOf:pack.appendingPathComponent(location))
            precondition(copied == original && copied == Data("let value = \(i)".utf8))
        }
        precondition((try? DropCopy(url:file,suggested:"helpers",folderOnly:true)) == nil)
        precondition((try? ProjectImport.availablePath(tree.name,parent:"nested",root:base,folder:true)) == nil)
        print("PASS: 43 read-only files, Unicode paths, nested destination, empty directory, reject thumbnail and duplicate")
        let externalSample = base.appendingPathComponent("externalSample.lua")
        let content = Data(repeating:65,count:9*1024*1024+7)
        try content.write(to:externalSample)
        let stagedURL = try ExternalStage.stageExternalFile(externalSample)
        defer { try? fm.removeItem(at:stagedURL) }
        let saved = try Data(contentsOf:stagedURL)
        precondition(saved == content && fm.fileExists(atPath:externalSample.path))
        precondition((try? ExternalStage.stageExternalFile(src)) == nil)
        print("PASS: externalSample file over 8 MiB copied exactly, source retained, folder rejected")
        let search = base.appendingPathComponent("find.bin")
        let needle = "Chào 🌱"
        for mode in [BinaryPage.Format.utf8, .little, .big, .hex] {
            let pattern = mode.encode(mode == .hex ? "01 FF A0 00 9F" : needle)!
            precondition(mode.decode(pattern) == (mode == .hex ? "01 FF A0 00 9F" : needle))
            var payload = Data(repeating:0,count:600_000)
            let a = 262143, b = payload.count-pattern.count
            for pos in [a,b] { payload.replaceSubrange(pos..<pos+pattern.count,with:pattern) }
            try payload.write(to:search)
            let reader = try BinaryPage.read(search,offset:0)
            for (start,back,want) in [(0,false,a),(a+1,false,b),(b+1,false,a),(a,true,b),(b,true,a)] {
                let found = try reader.find(search,pattern:pattern,from:start,backwards:back)
                precondition(found == want)
            }
            let miss = try reader.find(search,pattern:[123,123],from:0,backwards:false)
            precondition(miss == nil)
            let match = try BinaryPage.read(search,offset:a)
            var edited = match.bytes
            let replacement = mode.encode(mode == .hex ? "02 03 04 05 06" : "Chào 🌲")!
            edited.replaceSubrange(0..<pattern.count,with:replacement)
            let change = try match.stage(search,replacement:edited)
            try change.commit()
            payload.replaceSubrange(a..<a+pattern.count,with:replacement)
            let actual = try Data(contentsOf:search)
            precondition(actual == payload)
            precondition((try? reader.find(search,pattern:pattern,from:0,backwards:false)) == nil)
        }
        print("PASS: UTF-8, UTF-16 LE/BE, hex, forward/backward wrap, block boundary, exact edit, stale revision")
        precondition(BinaryPage.detectsBinary(file))
        precondition(BinaryPage.recognize(bytes))
        precondition(!BinaryPage.recognize(Data("print('Tiếng Việt')".utf8)))
        precondition(!BinaryPage.recognize(Data([255,254,65,0])))
        let page = try BinaryPage.read(file,offset:0)
        let row = page.row(0,columns:8)
        precondition(row.hex == "33 31 30 35 50 41 54 43" && row.ascii == "3105PATC")
        precondition(page.bytes.count == 4096 && page.total == bytes.count)
        let tail = try BinaryPage.read(file,offset:bytes.count-1)
        precondition(tail.bytes == [255] && tail.row(0,columns:8).ascii == ".")
        precondition((try? BinaryPage.read(file,offset:bytes.count)) == nil)
        var remaining:Int64 = 5_000_000
        var entries = 100
        try ProjectImport.copyTree(src,to:target,path:"docs",remaining:&remaining,entries:&entries)
        let copied = try Data(contentsOf:target.appendingPathComponent("sub/sample.3105"))
        precondition(bytes == copied && fm.fileExists(atPath:target.appendingPathComponent("sub/empty").path))
        precondition((try? ProjectFileCatalog.destination("docs",in:"nested",root:base)) == nil)
        precondition((try? ProjectFileCatalog.destination("bad",in:"../out",root:base)) == nil)
        let xcode = base.appendingPathComponent("ThreeOneOSFive.xcodeproj")
        try fm.createDirectory(at:xcode,withIntermediateDirectories:false)
        try Data("// project".utf8).write(to:xcode.appendingPathComponent("project.pbxproj"))
        let projectCopy = base.appendingPathComponent("nested/ThreeOneOSFive.xcodeproj")
        try ProjectImport.copyTree(xcode,to:projectCopy,path:projectCopy.lastPathComponent,remaining:&remaining,entries:&entries)
        precondition(fm.fileExists(atPath:projectCopy.appendingPathComponent("project.pbxproj").path))
        let empty = src.appendingPathComponent("empty.bin")
        try Data().write(to:empty)
        let emptyPage = try BinaryPage.read(empty, offset:0)
        precondition(emptyPage.total == 0 && emptyPage.bytes.isEmpty)
        let page2 = try BinaryPage.read(file,offset:4096)
        precondition(page2.row(0,columns:16).address == "00001000")
        precondition(BinaryPage.hasPatchHeader(file))
        precondition(BinaryPage.parseHex("00 aF\t0d\nFF") == [0,175,13,255])
        for bad in ["FF0","", "1X","-1","00GG","0x31","é2",String(repeating:"00",count:4097)] {
            precondition(BinaryPage.parseHex(bad) == nil)
        }
        let duplicate = try ProjectImport.availablePath("sample.3105",parent:"nested/docs/sub",root:base,folder:false)
        precondition(duplicate == "nested/docs/sub/sample (2).3105")
        try Data().write(to:base.appendingPathComponent(duplicate))
        let third = try ProjectImport.availablePath("sample.3105",parent:"nested/docs/sub",root:base,folder:false)
        precondition(third == "nested/docs/sub/sample (3).3105")
        precondition((try? ProjectImport.availablePath("docs",parent:"nested",root:base,folder:true)) == nil)
        let original = try Data(contentsOf:file)
        precondition(original.count == 2_472_845)
        let changed = try BinaryPage.read(file,offset:0x4000)
        precondition(changed.row(0x1a8,columns:8).address == "000041A8")
        var patch = changed.bytes
        patch[0] = 0
        patch[4095] = 0x7a
        precondition((try? changed.stage(file,replacement:[0])) == nil)
        precondition((try? changed.stage(file,replacement:changed.bytes)) == nil)
        let prepared = try changed.stage(file,replacement:patch)
        let unchanged = try Data(contentsOf:file)
        precondition(unchanged == original)
        try prepared.commit()
        let backup = try Data(contentsOf:prepared.backup)
        var expected = original
        expected[0x4000] = 0
        expected[0x4fff] = 0x7a
        let committed = try Data(contentsOf:file)
        precondition(committed == expected && backup == original && committed.count == original.count)
        precondition((try? changed.stage(file,replacement:patch)) == nil)
        let last = try BinaryPage.read(file,offset:original.count-1)
        let cancelled = try last.stage(file,replacement:[1])
        cancelled.discard()
        let afterCancel = try Data(contentsOf:file)
        precondition(afterCancel == committed && !fm.fileExists(atPath:cancelled.backup.path))
        let conflict = try last.stage(file,replacement:[1])
        try Data("external update".utf8).write(to:file,options:.atomic)
        precondition((try? conflict.commit()) == nil)
        conflict.discard()
        let external = try Data(contentsOf:file)
        precondition(external == Data("external update".utf8))
        precondition(!fm.fileExists(atPath:conflict.temporary.path) && !fm.fileExists(atPath:conflict.backup.path))
        print("PASS: hex validation, duplicate .3105 naming, staged save, exact length and byte diff, backup, stale edit, conflict cleanup")
        let link = src.appendingPathComponent("link")
        try fm.createSymbolicLink(at:link,withDestinationURL:target)
        let out = base.appendingPathComponent("out")
        precondition((try? ProjectImport.copyTree(link,to:out,path:"link",remaining:&remaining,entries:&entries)) == nil)
        precondition((try? ProjectImport.copyTree(file,to:out,path:".env",remaining:&remaining,entries:&entries)) == nil)
        remaining = 5
        precondition((try? ProjectImport.copyTree(file,to:out,path:"sample",remaining:&remaining,entries:&entries)) == nil)
        precondition(!fm.fileExists(atPath:out.path))
        print("PASS: binary signature, UTF, 8-byte hex, bounds, nested folder, empty folder, exact copy, conflicts, traversal, symlink, protected path, size limit")
    }
}
