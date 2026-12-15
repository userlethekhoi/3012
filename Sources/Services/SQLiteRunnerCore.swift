import Foundation
#if canImport(SQLite3)
import SQLite3
#endif

public struct SQLiteExecutionResult: Equatable, Sendable {
    public let output: String
    public let failed: Bool
    public let statementsExecuted: Int
    public let rowsReturned: Int

    public init(output: String, failed: Bool, statementsExecuted: Int, rowsReturned: Int) {
        self.output = output
        self.failed = failed
        self.statementsExecuted = statementsExecuted
        self.rowsReturned = rowsReturned
    }
}

/// Pure-Swift ASCII table formatter and offline native SQLite3 execution engine (zero JIT, zero external binary).
public enum SQLiteRunnerCore {
    /// Formats query columns and rows into a clean fixed-width UTF-8 ASCII table.
    public static func formatTable(columns: [String], rows: [[String]], maxCellWidth: Int = 42) -> String {
        guard !columns.isEmpty else { return "" }
        let safeMaxWidth = max(2, maxCellWidth)
        let safeRows = rows.map { row in
            (0..<columns.count).map { idx -> String in
                let raw = idx < row.count ? row[idx] : "NULL"
                let singleLine = raw.replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                if singleLine.count > safeMaxWidth {
                    return String(singleLine.prefix(safeMaxWidth - 1)) + "…"
                }
                return singleLine
            }
        }

        var widths = columns.map { min(max($0.count, 1), safeMaxWidth) }
        for row in safeRows {
            for i in 0..<columns.count {
                widths[i] = max(widths[i], row[i].count)
            }
        }

        func pad(_ text: String, to width: Int) -> String {
            let truncated = text.count > width ? String(text.prefix(width)) : text
            let padding = max(0, width - truncated.count)
            return truncated + String(repeating: " ", count: padding)
        }

        let border = "+" + widths.map { String(repeating: "-", count: $0 + 2) }.joined(separator: "+") + "+"
        let header = "| " + zip(columns, widths).map { pad($0, to: $1) }.joined(separator: " | ") + " |"
        var lines = [border, header, border]
        for row in safeRows {
            lines.append("| " + zip(row, widths).map { pad($0, to: $1) }.joined(separator: " | ") + " |")
        }
        lines.append(border)
        lines.append("(\(safeRows.count) row\(safeRows.count == 1 ? "" : "s"))")
        return lines.joined(separator: "\n")
    }

    /// Executes a SQL script offline using iOS/macOS built-in `libsqlite3` with strict timeout, cancellation, and row limits.
    public static func execute(
        sql: String,
        databasePath: String = ":memory:",
        timeoutSeconds: TimeInterval = 5.0,
        maxRowsPerQuery: Int = 200,
        isCancelled: (() -> Bool)? = nil
    ) -> SQLiteExecutionResult {
        #if canImport(SQLite3)
        if isCancelled?() == true {
            return SQLiteExecutionResult(output: "[SQLite Cancelled] Execution stopped.", failed: true, statementsExecuted: 0, rowsReturned: 0)
        }
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SQLiteExecutionResult(output: "(Empty SQL script)", failed: false, statementsExecuted: 0, rowsReturned: 0)
        }

        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(databasePath, &db, openFlags, nil) == SQLITE_OK, let handle = db else {
            let err = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "Could not open SQLite database"
            if let db { sqlite3_close(db) }
            return SQLiteExecutionResult(output: "[SQLite Error] \(err)", failed: true, statementsExecuted: 0, rowsReturned: 0)
        }
        defer { sqlite3_close(handle) }
        _ = sqlite3_limit(handle, SQLITE_LIMIT_ATTACHED, 0)
        _ = sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 1_048_576)
        _ = sqlite3_limit(handle, SQLITE_LIMIT_COLUMN, 128)
        guard sqlite3_set_authorizer(handle, { _, actionCode, arg1, _, _, _ -> Int32 in
            if actionCode == SQLITE_ATTACH || actionCode == SQLITE_DETACH {
                return SQLITE_DENY
            }
            if actionCode == SQLITE_PRAGMA, let arg1 {
                let pragmaName = String(cString: arg1).lowercased()
                if pragmaName == "writable_schema" {
                    return SQLITE_DENY
                }
            }
            return SQLITE_OK
        }, nil) == SQLITE_OK else {
            return SQLiteExecutionResult(
                output: "[SQLite Error] Could not install SQLite authorizer.",
                failed: true,
                statementsExecuted: 0,
                rowsReturned: 0
            )
        }
        defer { _ = sqlite3_set_authorizer(handle, nil, nil) }

        final class ExecutionControlBox {
            let deadline: TimeInterval
            let isCancelled: (() -> Bool)?
            var wasCancelled: Bool = false
            init(deadline: TimeInterval, isCancelled: (() -> Bool)?) {
                self.deadline = deadline
                self.isCancelled = isCancelled
            }
        }
        let effectiveTimeout = timeoutSeconds.isFinite ? max(0.5, min(timeoutSeconds, 3600.0)) : 5.0
        let controlBox = ExecutionControlBox(
            deadline: Date().timeIntervalSinceReferenceDate + effectiveTimeout,
            isCancelled: isCancelled
        )
        let rawBox = Unmanaged.passRetained(controlBox)
        defer { rawBox.release() }

        sqlite3_progress_handler(handle, 5000, { ctx -> Int32 in
            guard let ctx else { return 0 }
            let box = Unmanaged<ExecutionControlBox>.fromOpaque(ctx).takeUnretainedValue()
            if box.isCancelled?() == true {
                box.wasCancelled = true
                return 1
            }
            return Date().timeIntervalSinceReferenceDate > box.deadline ? 1 : 0
        }, rawBox.toOpaque())
        defer { sqlite3_progress_handler(handle, 0, nil, nil) }

        let maxStatements = 2_000
        let maxCumulativeOutputBytes = 512 * 1024
        var sections: [String] = []
        var cumulativeOutputBytes = 0
        var statementCount = 0
        var totalStatements = 0
        var totalRows = 0
        var executionFailed = false

        func appendBoundedSection(_ text: String) -> Bool {
            let separatorBytes = sections.isEmpty ? 0 : 2
            let additionBytes = text.utf8.count + separatorBytes
            if cumulativeOutputBytes + additionBytes > maxCumulativeOutputBytes {
                if sections.isEmpty {
                    let remaining = max(0, maxCumulativeOutputBytes)
                    var endIdx = text.startIndex
                    var byteCount = 0
                    while endIdx < text.endIndex {
                        let nextIdx = text.index(after: endIdx)
                        let stepBytes = text[endIdx..<nextIdx].utf8.count
                        if byteCount + stepBytes > remaining { break }
                        byteCount += stepBytes
                        endIdx = nextIdx
                    }
                    if endIdx > text.startIndex {
                        sections.append(String(text[..<endIdx]))
                        cumulativeOutputBytes += byteCount
                    }
                }
                sections.append("[SQLite Output Truncated] Output exceeded \(maxCumulativeOutputBytes / 1024) KB limit.")
                return false
            }
            sections.append(text)
            cumulativeOutputBytes += additionBytes
            return true
        }

        trimmed.utf8CString.withUnsafeBufferPointer { buffer in
            var currentPtr: UnsafePointer<CChar>? = buffer.baseAddress

            while let ptr = currentPtr, ptr.pointee != 0 {
                if controlBox.isCancelled?() == true {
                    controlBox.wasCancelled = true
                    sections.append("[SQLite Cancelled] Execution stopped.")
                    executionFailed = true
                    break
                }
                if Date().timeIntervalSinceReferenceDate > controlBox.deadline {
                    sections.append("[SQLite Timeout] Script exceeded \(Int(effectiveTimeout))s limit.")
                    executionFailed = true
                    break
                }
                var stmt: OpaquePointer?
                var tail: UnsafePointer<CChar>?
                let prepRC = sqlite3_prepare_v2(handle, ptr, -1, &stmt, &tail)
                if prepRC != SQLITE_OK {
                    let msg = sqlite3_errmsg(handle).map { String(cString: $0) } ?? "SQL syntax error"
                    sections.append("[SQLite Error] \(msg)")
                    executionFailed = true
                    break
                }

                currentPtr = tail
                guard let statement = stmt else {
                    if tail == ptr { break }
                    continue
                }
                defer { sqlite3_finalize(statement) }
                statementCount += 1
                if statementCount > maxStatements {
                    sections.append("[SQLite Limit] Script exceeded \(maxStatements) statements limit.")
                    executionFailed = true
                    break
                }
                totalStatements += 1

                let colCount = Int(sqlite3_column_count(statement))
                if colCount > 0 {
                    let cols = (0..<colCount).map { idx -> String in
                        sqlite3_column_name(statement, Int32(idx)).map { String(cString: $0) } ?? "col_\(idx)"
                    }
                    var rows: [[String]] = []
                    var truncated = false
                    while true {
                        let stepRC = sqlite3_step(statement)
                        if stepRC == SQLITE_ROW {
                            if rows.count >= maxRowsPerQuery {
                                truncated = true
                                break
                            }
                            var row: [String] = []
                            for idx in 0..<colCount {
                                let colType = sqlite3_column_type(statement, Int32(idx))
                                if colType == SQLITE_NULL {
                                    row.append("NULL")
                                } else if colType == SQLITE_BLOB {
                                    let blobLen = sqlite3_column_bytes(statement, Int32(idx))
                                    row.append("<BLOB \(blobLen)B>")
                                } else if let textPtr = sqlite3_column_text(statement, Int32(idx)) {
                                    row.append(String(cString: textPtr))
                                } else {
                                    let blobLen = sqlite3_column_bytes(statement, Int32(idx))
                                    row.append("<BLOB \(blobLen)B>")
                                }
                            }
                            rows.append(row)
                            totalRows += 1
                        } else if stepRC == SQLITE_DONE {
                            break
                        } else if stepRC == SQLITE_INTERRUPT {
                            if controlBox.wasCancelled || controlBox.isCancelled?() == true {
                                sections.append("[SQLite Cancelled] Execution stopped.")
                            } else {
                                sections.append("[SQLite Timeout] Query exceeded \(Int(effectiveTimeout))s limit.")
                            }
                            executionFailed = true
                            break
                        } else {
                            let msg = sqlite3_errmsg(handle).map { String(cString: $0) } ?? "Execution failed (code \(stepRC))"
                            sections.append("[SQLite Error] \(msg)")
                            executionFailed = true
                            break
                        }
                    }
                    if !executionFailed {
                        var formatted = formatTable(columns: cols, rows: rows)
                        if truncated {
                            formatted += "\n... (truncated at \(maxRowsPerQuery) rows)"
                        }
                        if !appendBoundedSection(formatted) {
                            break
                        }
                    } else {
                        break
                    }
                } else {
                    let stepRC = sqlite3_step(statement)
                    if stepRC == SQLITE_DONE {
                        let changed = sqlite3_changes(handle)
                        if changed > 0 {
                            if !appendBoundedSection("OK (\(changed) row\(changed == 1 ? "" : "s") affected)") {
                                break
                            }
                        }
                    } else if stepRC == SQLITE_INTERRUPT {
                        if controlBox.wasCancelled || controlBox.isCancelled?() == true {
                            sections.append("[SQLite Cancelled] Execution stopped.")
                        } else {
                            sections.append("[SQLite Timeout] Statement exceeded \(Int(effectiveTimeout))s limit.")
                        }
                        executionFailed = true
                        break
                    } else {
                        let msg = sqlite3_errmsg(handle).map { String(cString: $0) } ?? "Statement failed (code \(stepRC))"
                        sections.append("[SQLite Error] \(msg)")
                        executionFailed = true
                        break
                    }
                }
            }
        }

        let summary = sections.isEmpty
            ? "OK (\(totalStatements) statement\(totalStatements == 1 ? "" : "s") executed in \(databasePath == ":memory:" ? ":memory:" : URL(fileURLWithPath: databasePath).lastPathComponent))"
            : sections.joined(separator: "\n\n")
        return SQLiteExecutionResult(
            output: summary,
            failed: executionFailed,
            statementsExecuted: totalStatements,
            rowsReturned: totalRows
        )
        #else
        return SQLiteExecutionResult(
            output: "[Runtime Error] Native SQLite3 module is unavailable on this platform.",
            failed: true,
            statementsExecuted: 0,
            rowsReturned: 0
        )
        #endif
    }
}
