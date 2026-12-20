import Foundation
import SQLite3

enum ProjectSQL {
    struct Result:Sendable {
        let columns:[String]
        var rows:[[String]]
        let changes:Int
        let more:Bool
    }
    static func run(_ url:URL,sql:String,edit:Bool) throws -> Result {
        var handle:OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(url.path,&handle,edit ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY,nil) == SQLITE_OK,
              let db = handle else { throw CocoaError(.fileReadUnknown) }
        func failure() -> Error {
            NSError(domain:"3012.SQL",code:Int(sqlite3_errcode(db)),userInfo:[NSLocalizedDescriptionKey:String(cString:sqlite3_errmsg(db))])
        }
        sqlite3_limit(db,SQLITE_LIMIT_LENGTH,4_194_304)
        sqlite3_limit(db,SQLITE_LIMIT_COLUMN,128)
        sqlite3_limit(db,SQLITE_LIMIT_SQL_LENGTH,65536)
        sqlite3_limit(db,SQLITE_LIMIT_ATTACHED,0)
        sqlite3_exec(db,"PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON; PRAGMA temp_store=MEMORY",nil,nil,nil)
        if edit {
            guard sqlite3_exec(db,"BEGIN IMMEDIATE",nil,nil,nil) == SQLITE_OK else { throw failure() }
        }
        defer {
            if edit && sqlite3_get_autocommit(db) == 0 {
                sqlite3_set_authorizer(db,nil,nil)
                sqlite3_exec(db,"ROLLBACK",nil,nil,nil)
            }
        }
        var ticks = 0
        return try withUnsafeMutablePointer(to:&ticks) { counter in
            sqlite3_progress_handler(db,1000,{ ptr in
                guard let counter = ptr?.assumingMemoryBound(to:Int.self) else { return 1 }
                counter.pointee += 1
                return counter.pointee > 5000 || Task.isCancelled ? 1 : 0
            },counter)
            defer { sqlite3_progress_handler(db,0,nil,nil) }
            sqlite3_set_authorizer(db,{ _, action, _, arg, _, _ in
                switch action {
                case SQLITE_SELECT,SQLITE_READ,SQLITE_INSERT,SQLITE_UPDATE,SQLITE_DELETE,SQLITE_RECURSIVE:
                    return SQLITE_OK
                case SQLITE_FUNCTION:
                    guard let arg, !["load_extension","writefile","readfile","fts3_tokenizer","zipfile"].contains(String(cString:arg).lowercased()) else { return SQLITE_DENY }
                    return SQLITE_OK
                default: return SQLITE_DENY
                }
            },nil)
            var stmt:OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            try sql.withCString { raw in
                var tail:UnsafePointer<CChar>?
                guard !sql.contains("\0"), sqlite3_prepare_v2(db,raw,-1,&stmt,&tail) == SQLITE_OK else { throw failure() }
                guard let tail, String(cString:tail).trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            }
            guard let stmt, (sqlite3_stmt_readonly(stmt) == 0) == edit else { throw CocoaError(.fileWriteNoPermission) }
            let range = 0..<sqlite3_column_count(stmt)
            let columns = range.map { String(cString:sqlite3_column_name(stmt,$0)) }
            var rows:[[String]] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { break }
                guard step == SQLITE_ROW else { throw failure() }
                if rows.count == 250 {
                    guard !edit else { throw CocoaError(.fileReadTooLarge) }
                    return Result(columns:columns,rows:rows,changes:0,more:true)
                }
                rows.append(range.map { i in
                    if sqlite3_column_type(stmt,i) == SQLITE_NULL { return "NULL" }
                    if sqlite3_column_type(stmt,i) == SQLITE_BLOB { return "BLOB · \(sqlite3_column_bytes(stmt,i)) B" }
                    guard let ptr = sqlite3_column_text(stmt,i) else { return "" }
                    let length = Int(sqlite3_column_bytes(stmt,i))
                    return String(decoding:UnsafeBufferPointer(start:ptr,count:min(length,512)),as:UTF8.self) + (length > 512 ? "…" : "")
                })
            }
            if edit {
                sqlite3_set_authorizer(db,nil,nil)
                guard sqlite3_exec(db,"COMMIT",nil,nil,nil) == SQLITE_OK else { throw failure() }
            }
            return Result(columns:columns,rows:rows,changes:Int(sqlite3_changes(db)),more:false)
        }
    }

    static func snapshot(_ source:URL) throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".sqlite")
        var success = false
        defer { if !success { try? FileManager.default.removeItem(at:target) } }
        var src:OpaquePointer?, dst:OpaquePointer?
        defer { sqlite3_close(src); sqlite3_close(dst) }
        guard let size = try source.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 512*1024*1024 else {
            throw CocoaError(.fileReadTooLarge)
        }
        guard sqlite3_open_v2(source.path,&src,SQLITE_OPEN_READONLY,nil) == SQLITE_OK,
              sqlite3_open(target.path,&dst) == SQLITE_OK,
              let backup = sqlite3_backup_init(dst,"main",src,"main") else { throw CocoaError(.fileReadUnknown) }
        var status = SQLITE_OK
        var pages = 0
        while status == SQLITE_OK && pages < 131072 && !Task.isCancelled {
            status = sqlite3_backup_step(backup,128)
            pages += 128
        }
        let finish = sqlite3_backup_finish(backup)
        guard status == SQLITE_DONE, finish == SQLITE_OK,
              !Task.isCancelled,
              sqlite3_exec(dst,"PRAGMA journal_mode=DELETE",nil,nil,nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        success = true
        return target
    }
}
