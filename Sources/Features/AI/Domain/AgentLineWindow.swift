import Foundation

/// Limit the result, not the size of the input. Never use this partial view for writes.
enum AgentLineWindow {
    static func read(_ url: URL, _ live: String?, _ first: Int, _ last: Int?, _ count: Int) throws -> String {
        let start = min(Int.max - 250, max(1, first))
        let end = min(start + 249, max(start, last ?? (start + min(250, max(1, count)) - 1)))
        var line = 1, pending = Data(), result = "", clipped = false
        func flush() throws {
            guard line >= start else { return }
            if pending.last == 13 { pending.removeLast() }
            if clipped {
                while pending.last.map({ $0 >= 128 }) == true && String(data: pending, encoding: .utf8) == nil {
                    pending.removeLast()
                    if pending.count < 4092 { throw CocoaError(.fileReadInapplicableStringEncoding) }
                }
            }
            guard let text = String(data: pending, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            result += "\(line): " + text + (clipped ? " … [line truncated]" : "") + "\n"
            pending.removeAll(keepingCapacity: true)
            clipped = false
        }
        func consume(_ data: Data) throws -> Bool {
            try Task.checkCancellation()
            guard !data.contains(0) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            var pos = data.startIndex
            while pos < data.endIndex {
                let next = data[pos...].firstIndex(of: 10) ?? data.endIndex
                if line >= start {
                    let stop = min(next, pos + 4096 - pending.count)
                    pending.append(contentsOf: data[pos..<stop])
                    clipped = clipped || stop < next
                }
                if next == data.endIndex { break }
                try flush()
                if line == end || result.utf8.count >= 16000 { return true }
                line += 1
                pos = next + 1
            }
            return false
        }
        if let live {
            var bytes = live.utf8[...]
            while !bytes.isEmpty {
                let part = bytes.prefix(65536)
                if try consume(Data(part)) { return result }
                bytes = bytes[part.endIndex...]
            }
        } else {
            guard let opened = GitService.openRegularFileDescriptor(url) else { throw CocoaError(.fileReadUnknown) }
            let file = FileHandle(fileDescriptor: opened.fd, closeOnDealloc: true)
            defer { try? file.close() }
            if start > 1, let mark = LargeSourceIndex.position(url, before: start) {
                try file.seek(toOffset: mark.offset)
                line = mark.line
            }
            while let chunk = try file.read(upToCount: 65536), !chunk.isEmpty {
                if try consume(chunk) { return result }
            }
        }
        try flush()
        return result + "[EOF at line \(line)]"
    }
}


/// Sparse checkpoints are built lazily during text search and invalidated on disk changes.
enum LargeSourceIndex {
    struct Mark {
        let line: Int
        let offset: UInt64
    }
    private final class Table: NSObject {
        let marks: [Mark]
        init(_ value: [Mark]) { marks = value }
    }
    private static let cache: NSCache<NSString, Table> = {
        let c = NSCache<NSString, Table>()
        c.totalCostLimit = 4 * 1024 * 1024
        c.countLimit = 64
        return c
    }()
    private static func key(_ url: URL) -> NSString? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = a[.modificationDate] as? Date, let size = a[.size], let inode = a[.systemFileNumber] else { return nil }
        return "\(url.path):\(inode):\(size):\(date.timeIntervalSince1970.bitPattern)" as NSString
    }
    static func position(_ url: URL, before line: Int) -> Mark? {
        guard let k = key(url) else { return nil }
        return cache.object(forKey: k)?.marks.last { $0.line <= line }
    }

    static func search(_ url: URL, live: String?, path: String, pattern: String, regex: Bool,
                       sensitive: Bool, limit: Int) throws -> [String] {
        let original = live == nil ? key(url) : nil
        let expression = regex ? try NSRegularExpression(pattern: pattern, options: sensitive ? [] : [.caseInsensitive]) : nil
        let options: String.CompareOptions = sensitive ? [] : [.caseInsensitive]
        var line = 1, offset: UInt64 = 0, previous: UInt64 = 0
        var marks = [Mark](), hits = [String](), pending = Data()
        var matched = false
        func check() {
            guard !matched && !pending.isEmpty else { return }
            let text = String(decoding: pending, as: UTF8.self)
            let range: Range<String.Index>?
            if let expression {
                range = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { Range($0.range, in: text) }
            } else { range = text.range(of: pattern, options: options) }
            if let range {
                let start = text.index(range.lowerBound, offsetBy: -48, limitedBy: text.startIndex) ?? text.startIndex
                hits.append("\(path):\(line): " + text[start...].prefix(180))
                matched = true
            }
        }
        func consume(_ chunk: Data) throws -> Bool {
            try Task.checkCancellation()
            guard !chunk.contains(0) else { return false }
            var pos = chunk.startIndex
            while pos < chunk.endIndex {
                let next = chunk[pos...].firstIndex(of: 10) ?? chunk.endIndex
                if !matched { pending.append(contentsOf: chunk[pos..<next]) }
                offset += UInt64(next - pos)
                if next == chunk.endIndex {
                    if pending.count >= 131072 {
                        check()
                        pending = Data(pending.suffix(max(4096, min(65536, pattern.utf8.count + 4))))
                    }
                    break
                }
                check()
                if hits.count >= limit { return false }
                matched = false
                pending.removeAll(keepingCapacity: true)
                offset += 1
                line += 1
                if offset - previous >= 262144 && marks.count < 32768 {
                    previous = offset
                    marks.append(Mark(line: line, offset: offset))
                }
                pos = next + 1
            }
            return hits.count < limit
        }
        if let live {
            var bytes = live.utf8[...]
            while !bytes.isEmpty {
                let part = bytes.prefix(65536)
                if try !consume(Data(part)) { return hits }
                bytes = bytes[part.endIndex...]
            }
        } else {
            guard let opened = GitService.openRegularFileDescriptor(url) else { return [] }
            let handle = FileHandle(fileDescriptor: opened.fd, closeOnDealloc: true)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
                if try !consume(chunk) { break }
            }
            if let original, key(url) == original, !marks.isEmpty {
                cache.setObject(Table(marks), forKey: original, cost: marks.count * MemoryLayout<Mark>.stride)
            }
        }
        if hits.count < limit { check() }
        return hits
    }
}
