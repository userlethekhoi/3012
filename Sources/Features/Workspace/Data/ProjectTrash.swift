import Foundation

struct ProjectTrash: Sendable {
    struct Record: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        let path: String
        let date: Date
    }
    let base: URL
    private var fm: FileManager { .default }

    init(scope: String, support: URL? = nil) throws {
        guard scope.count == 64, scope.allSatisfy(\.isHexDigit) else { throw CocoaError(.fileReadNoPermission) }
        var dir = try support ?? FileManager.default.url(for:.applicationSupportDirectory, in:.userDomainMask, appropriateFor:nil, create:true)
        for part in ["3012Trash",scope] {
            dir.appendPathComponent(part,isDirectory:true)
            if !FileManager.default.fileExists(atPath:dir.path) {
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
            }
            guard try ProjectFileCatalog.entry(dir,path:part).folder else { throw CocoaError(.fileWriteNoPermission) }
        }
        base = dir
    }

    private func bucket(_ record:Record) -> URL {
        base.appendingPathComponent(record.id.uuidString,isDirectory:true)
    }

    func put(_ url:URL, path:String, root:URL) throws {
        guard try ProjectFileCatalog.resolve(path,root:root).standardizedFileURL.path == url.standardizedFileURL.path else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let record = Record(id:UUID(),path:path,date:Date())
        let dir = bucket(record)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        try JSONEncoder().encode(record).write(to:dir.appendingPathComponent("info.json"),options:.withoutOverwriting)
        try TextFileTransaction.moveWithoutReplacing(from:url,to:dir.appendingPathComponent("content"))
    }

    private func read(_ dir:URL) throws -> Record {
        let meta = dir.appendingPathComponent("info.json")
        guard UUID(uuidString:dir.lastPathComponent) != nil,
              try ProjectFileCatalog.entry(dir,path:"").folder,
              try ProjectFileCatalog.entry(meta,path:"").bytes < 65536 else { throw CocoaError(.fileReadCorruptFile) }
        let record = try JSONDecoder().decode(Record.self,from:Data(contentsOf:meta))
        guard record.id.uuidString == dir.lastPathComponent else { throw CocoaError(.fileReadCorruptFile) }
        _ = try ProjectFileCatalog.entry(dir.appendingPathComponent("content"),path:record.path)
        return record
    }

    func list() throws -> [Record] {
        try fm.contentsOfDirectory(at:base,includingPropertiesForKeys:nil)
            .compactMap { try? read($0) }.sorted { $0.date > $1.date }
    }

    func restore(_ record:Record, root:URL, into folder:String? = nil) throws {
        let dir = bucket(record)
        guard try read(dir) == record else { throw CocoaError(.fileReadUnknown) }
        let parent = folder ?? (record.path as NSString).deletingLastPathComponent
        let target = try ProjectFileCatalog.destination((record.path as NSString).lastPathComponent,in:parent,root:root)
        let source = dir.appendingPathComponent("content")
        try TextFileTransaction.moveWithoutReplacing(from:source,to:target)
        try? fm.removeItem(at:dir.appendingPathComponent("info.json"))
        if (try? fm.contentsOfDirectory(atPath:dir.path).isEmpty) == true { try? fm.removeItem(at:dir) }
    }

    func purge(_ record:Record) throws {
        let dir = bucket(record)
        guard try read(dir) == record else { throw CocoaError(.fileReadUnknown) }
        try fm.removeItem(at:dir)
    }
}
