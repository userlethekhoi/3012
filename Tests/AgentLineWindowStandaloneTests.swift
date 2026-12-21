import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Standalone test double; not a test of GitService security checks.
enum GitService {
    static func openRegularFileDescriptor(_ url: URL) -> (fd: Int32, size: Int64)? {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0 else { close(fd); return nil }
        return (fd, Int64(info.st_size))
    }
}

@main
struct AgentLineWindowStandaloneTests {
    static func main() async throws {
        let lines = (1...100).map { "line\($0) " + String(repeating: "x", count: 100) }
        let content = lines.joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try content.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        for live in [Optional(content), nil] {
            let page = try AgentLineWindow.read(url, live, 1, nil, 250)
            precondition(page.utf8.count <= 6200)
            let marker = "[Page limit; continue with start_line="
            guard let range = page.range(of: marker) else { fatalError("missing cursor") }
            let next = Int(page[range.upperBound...].dropLast())!
            precondition(next > 1 && next <= 100)
            let expected = lines.enumerated().map { "\($0.offset + 1): \($0.element)\n" }
            precondition(String(page[..<range.lowerBound]) == expected.prefix(next - 1).joined())
            let rest = try AgentLineWindow.read(url, live, next, nil, 250)
            precondition(rest == expected.dropFirst(next - 1).joined() + "[EOF at line 100]")
        }
        var sections = AgentFileSections()
        let large = String(repeating: "x", count: 6000)
        precondition(sections.append(large, index: 0))
        precondition(!sections.append(large, index: 1))
        precondition(sections.text.hasPrefix(large) && sections.text.contains("path #2") && sections.text.count < 8000)
        let long = String(repeating: "abc\r\n", count: 20000) + "last"
        try long.write(to: url, atomically: true, encoding: .utf8)
        for live in [Optional(long), nil] {
            let window = try AgentLineWindow.read(url, live, 20000, nil, 1)
            precondition(window == "20000: abc\n[Line limit; continue with start_line=20001]")
            let eof = try AgentLineWindow.read(url, live, 20001, nil, 1)
            precondition(eof == "20001: last\n[EOF at line 20001]")
        }
        let writable = AgentLineWindow.fileResult(path: "a", body: "1: line", readOnly: false)
        let restricted = AgentLineWindow.fileResult(path: "a", body: "1: line", readOnly: true)
        precondition(writable == "File: a\n1: line")
        precondition(restricted.contains("[Read-only.") && restricted.hasSuffix("\n1: line"))
        precondition(AgentLineWindow.lookupKey(in: "Fix CODE_078 in fee.py") == "CODE_078")
        precondition(AgentLineWindow.lookupKey(in: "Compare A11 to B12") == nil)
        precondition(AgentLineWindow.lookupKey(in: "Read 123 lines") == nil)
        precondition(AgentLineWindow.lookupKey(in: "Issue ABC-123 and ABC-123") == "ABC-123")
        let records = (1...300).map { "ID\($0) dữ liệu mẫu " + String(repeating: "x", count: 20) }
        let table = records.joined(separator: "\n")
        try table.write(to: url, atomically: true, encoding: .utf8)
        for live in [Optional(table), nil] {
            let preview = try AgentLineWindow.readTool(url, live, 1, nil, 200, lookup: "ID299")
            precondition(preview.contains("299: \(records[298])") && preview.hasPrefix("1: ID1 "))
            precondition(preview.contains("start_line=") && preview.utf8.count <= 6000)
            let full = try AgentLineWindow.read(url, live, 1, nil, 200)
            for key in ["ID", "missing", nil] {
                let ordinary = try AgentLineWindow.readTool(url, live, 1, nil, 200, lookup: key)
                precondition(ordinary == full)
            }
            let exact = try AgentLineWindow.readTool(url, live, 1, 2, 200, lookup: "ID299")
            precondition(exact == "1: \(records[0])\n2: \(records[1])\n")
            let later = try AgentLineWindow.readTool(url, live, 290, nil, 200, lookup: "ID10")
            precondition(later.hasPrefix("290: ") && !later.contains("matching snippets"))
        }
        let medium = (1...40).map { "SKU\($0): " + String(repeating: "v", count: 82) }.joined(separator: "\n")
        try medium.write(to: url, atomically: true, encoding: .utf8)
        for live in [Optional(medium), nil] {
            let beginning = try AgentLineWindow.readTool(url, live, 1, nil, 200, lookup: "SKU3:")
            precondition(beginning.components(separatedBy: "SKU3:").count == 2)
            precondition(beginning.contains("start_line=") && !beginning.contains("Matching snippets"))
            let targeted = try AgentLineWindow.readTool(url, live, 1, nil, 200, lookup: "SKU39:")
            precondition(targeted.contains("39: SKU39:") && targeted.utf8.count < 1600)
            let normal = try AgentLineWindow.readTool(url, live, 1, nil, 200, lookup: nil)
            precondition(normal.contains("40: SKU40:") && normal.contains("[EOF at line 40]"))
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try AgentLineWindow.read(url, "", 1, nil, 1)
        }
        do { _ = try await cancelled.value; fatalError("Expected cancellation") }
        catch is CancellationError {}
        let firstLine = String(repeating: "a", count: 3500)
        let lastLine = String(repeating: "b", count: 3000)
        let boundaryContent = firstLine + "\n" + lastLine
        try boundaryContent.write(to: url, atomically: true, encoding: .utf8)
        for live in [Optional(boundaryContent), nil] {
            let page = try AgentLineWindow.read(url, live, 1, nil, 250)
            precondition(page == "1: " + firstLine + "\n[Page limit; continue with start_line=2]")
            let tail = try AgentLineWindow.read(url, live, 2, nil, 250)
            precondition(tail == "2: " + lastLine + "\n[EOF at line 2]")
        }
        let unicodeLine = String(repeating: "界", count: 1366)
        let unicodeContent = unicodeLine + "\nend"
        try unicodeContent.write(to: url, atomically: true, encoding: .utf8)
        for live in [Optional(unicodeContent), nil] {
            let page = try AgentLineWindow.read(url, live, 1, nil, 250)
            precondition(page == "1: " + String(repeating: "界", count: 1365) + " … [line truncated]\n2: end\n[EOF at line 2]")
        }
    }
}