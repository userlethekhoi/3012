import Foundation
import SQLite3

enum ProjectFilePreview {
    static func xml(_ url: URL) throws -> String {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576 else {
            throw CocoaError(.fileReadTooLarge)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 1_048_577) ?? Data()
        guard data.count <= 1_048_576 else { throw CocoaError(.fileReadTooLarge) }
        let value = try PropertyListSerialization.propertyList(from: data, format: nil)
        let result = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        guard result.count <= 2_097_152 else { throw CocoaError(.fileReadTooLarge) }
        return String(decoding: result, as: UTF8.self)
    }

    static func encode(_ xml:String,binary:Bool) throws -> Data {
        guard xml.utf8.count <= 2_097_152 else { throw CocoaError(.fileReadTooLarge) }
        let object = try PropertyListSerialization.propertyList(from:Data(xml.utf8),format:nil)
        return try PropertyListSerialization.data(fromPropertyList:object,format:binary ? .binary : .xml,options:0)
    }

    struct Table: Sendable {
        var names: [String] = []
        var columns: [String] = []
        var rows: [[String]] = []
    }

    static func table(_ url: URL, selected: String?) throws -> Table {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadUnknown)
        }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 4_194_304)
        sqlite3_limit(db, SQLITE_LIMIT_COLUMN, 256)
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        var result = Table()
        func read(_ sql: String, body: (OpaquePointer) -> Void) throws {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
                  let statement, sqlite3_stmt_readonly(statement) == 1 else { throw CocoaError(.fileReadCorruptFile) }
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                try Task.checkCancellation()
                body(statement)
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw CocoaError(.fileReadCorruptFile) }
        }
        try read("SELECT name FROM sqlite_master WHERE type='table' AND rootpage>0 ORDER BY name LIMIT 256") { stmt in
            if let value = sqlite3_column_text(stmt, 0) { result.names.append(String(cString: value)) }
        }
        guard let name = selected ?? result.names.first, result.names.contains(name) else { return result }
        let quoted = name.replacingOccurrences(of: "\"", with: "\"\"")
        try read("SELECT * FROM \"\(quoted)\" LIMIT 100") { stmt in
            let columns = 0..<sqlite3_column_count(stmt)
            if result.columns.isEmpty {
                result.columns = columns.map { sqlite3_column_name(stmt, $0).map { String(cString: $0) } ?? "" }
            }
            result.rows.append(columns.map { i in
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_NULL: return "NULL"
                case SQLITE_BLOB: return "BLOB · \(sqlite3_column_bytes(stmt,i)) B"
                default:
                    guard let value = sqlite3_column_text(stmt,i) else { return "" }
                    let n = min(256, Int(sqlite3_column_bytes(stmt,i)))
                    return String(decoding: UnsafeBufferPointer(start: value, count: n), as: UTF8.self)
                }
            })
        }
        return result
    }
}
