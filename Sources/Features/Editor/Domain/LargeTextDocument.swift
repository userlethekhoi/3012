import Foundation

/// A page is always a real byte range. Preview comments never enter the write path.
struct LargeTextDocument: Sendable {
    typealias Revision = TextFileTransaction.Revision
    typealias Progress = @Sendable (Double) -> Void
    static let mib = 1_048_576
    static let page = 256 * 1024
    static let maximum = 200 * mib
    let url: URL
    let revision: Revision
    let range: Range<Int>
    let text: String
    let paged: Bool
    var writable: Bool { revision.size <= Self.maximum }

    static func input(_ url: URL, expected: Revision) throws -> FileHandle {
        guard try Revision.read(url) == expected else { throw TextFileTransaction.Failure.conflict }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              UInt64(info.st_ino) == expected.inode, info.st_size == expected.size else {
            try? handle.close()
            throw TextFileTransaction.Failure.conflict
        }
        return handle
    }

    private static func bytes(_ file: FileHandle, count: Int, progress: Progress) throws -> Data {
        var result = Data()
        result.reserveCapacity(count)
        while result.count < count {
            try Task.checkCancellation()
            guard let part = try file.read(upToCount: min(page, count - result.count)), !part.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            result.append(part)
            progress(Double(result.count) / Double(count))
        }
        return result
    }

    static func load(_ url: URL, revision: Revision, full: Bool, offset: Int = 0, endingAt: Int? = nil,
                     progress: Progress = { _ in }) throws -> Self {
        guard !full || revision.size <= 50 * mib, offset >= 0, offset <= revision.size,
              (0...revision.size).contains(endingAt ?? 0) else { throw CocoaError(.fileReadTooLarge) }
        let file = try input(url, expected: revision)
        defer { try? file.close() }
        let lo = full ? 0 : endingAt.map { max(0,$0 - page) } ?? offset
        let hi = full ? revision.size : endingAt ?? min(revision.size, lo + page)
        try file.seek(toOffset: UInt64(lo))
        let data = try bytes(file,count:hi - lo,progress:progress)
        var start = 0, end = data.count
        if lo > 0 && endingAt != nil {
            if let newline = data.prefix(4096).firstIndex(of:10) { start = newline + 1 }
            else {
                while start < end && data[start] & 0xc0 == 0x80 { start += 1 }
            }
        }
        if hi < revision.size && endingAt == nil {
            if let newline = data.suffix(4096).lastIndex(of:10) { end = newline + 1 }
            else if end > 0 {
                if data[end-1] == 13 { end -= 1 }
                var lead = end - 1
                while lead > 0 && data[lead] & 0xc0 == 0x80 { lead -= 1 }
                if lead >= 0 {
                    let b = data[lead]
                    let length = b < 128 ? 1 : b < 224 ? 2 : b < 240 ? 3 : 4
                    if end - lead < length { end = lead }
                }
            }
        }
        let text = String(decoding:data[start..<end],as:UTF8.self)
        guard (end > start || revision.size == 0 || lo == revision.size),
              !data[start..<end].contains(0),
              text.utf8.elementsEqual(data[start..<end]) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        guard try Revision.read(url) == revision else { throw TextFileTransaction.Failure.conflict }
        return Self(url:url,revision:revision,range:(lo + start)..<(lo + end),text:text,paged:!full)
    }

    /// Literal UTF-8 search carries partial matches across block boundaries.
    static func locate(_ url: URL, revision: Revision, query: String, from: Int = 0, line: Int? = nil, matchCase: Bool = true) throws -> Int? {
        let file = try input(url,expected:revision)
        defer { try? file.close() }
        guard from >= 0, from <= revision.size, query.utf8.count <= 4096 else { return nil }
        if line == 1 { return 0 }
        var offset = from, number = 1, carry = Data()
        let needle = Data(query.utf8)
        try file.seek(toOffset: UInt64(from))
        while offset < revision.size {
            try Task.checkCancellation()
            guard let data = try file.read(upToCount:min(page,revision.size-offset)), !data.isEmpty else { break }
            if let line {
                for i in data.indices where data[i] == 10 {
                    number += 1
                    if number == line { return offset+i+1 }
                }
            } else if !needle.isEmpty {
                let base = offset - carry.count
                carry.append(data)
                if matchCase {
                    if let match = carry.range(of:needle) { return base + match.lowerBound }
                    carry = Data(carry.suffix(needle.count-1))
                } else {
                    let skip = carry.prefix(3).prefix(while: { $0 & 0xc0 == 0x80 }).count
                    let text = String(decoding:carry.dropFirst(skip),as:UTF8.self)
                    if let match = text.range(of:query,options:.caseInsensitive) {
                        return base + skip + text[..<match.lowerBound].utf8.count
                    }
                    carry = Data(carry.suffix(needle.count*4+4))
                }
            }
            offset += data.count
        }
        return nil
    }

    struct Stage: Sendable {
        let temp: URL
        let target: URL
        let revision: Revision
        func discard() { try? FileManager.default.removeItem(at:temp) }
        func commit() throws {
            guard try Revision.read(target) == revision else { throw TextFileTransaction.Failure.conflict }
            #if canImport(Darwin)
            _ = try FileManager.default.replaceItemAt(target,withItemAt:temp)
            #else
            guard rename(temp.path,target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            #endif
        }
    }

    func prepare(_ replacement: String, backup: URL?, progress: Progress = { _ in }) throws -> Stage {
        guard writable, !replacement.utf8.contains(0),
              replacement.utf8.count <= Self.maximum - (revision.size - range.count) else { throw CocoaError(.fileWriteOutOfSpace) }
        let fm = FileManager.default
        let file = try Self.input(url,expected:revision)
        defer { try? file.close() }
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let stage = Stage(temp:temp,target:url,revision:revision)
        do {
            try Data().write(to:temp, options:.withoutOverwriting)
            let sink = try FileHandle(forWritingTo:temp)
            defer { try? sink.close() }
            func copy(_ span: Range<Int>) throws {
                try file.seek(toOffset:UInt64(span.lowerBound))
                var pos = span.lowerBound
                while pos < span.upperBound {
                    try Task.checkCancellation()
                    guard let chunk = try file.read(upToCount:min(Self.page,span.upperBound-pos)), !chunk.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                    try sink.write(contentsOf:chunk)
                    pos += chunk.count
                    progress(Double(pos) / Double(max(1,revision.size)))
                }
            }
            try copy(0..<range.lowerBound)
            try Task.checkCancellation()
            try sink.write(contentsOf:Data(replacement.utf8))
            try copy(range.upperBound..<revision.size)
            try sink.synchronize()
            try sink.close()
            if let permissions = try fm.attributesOfItem(atPath:url.path)[.posixPermissions] {
                try fm.setAttributes([.posixPermissions:permissions],ofItemAtPath:temp.path)
            }
            if let backup {
                try Task.checkCancellation()
                let copyURL = backup.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
                defer { try? fm.removeItem(at:copyURL) }
                try fm.copyItem(at:url,to:copyURL)
                guard try Revision.read(url) == revision else { throw TextFileTransaction.Failure.conflict }
                if fm.fileExists(atPath:backup.path) {
                    #if canImport(Darwin)
                    _ = try fm.replaceItemAt(backup,withItemAt:copyURL)
                    #else
                    guard rename(copyURL.path,backup.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                    #endif
                } else { try fm.moveItem(at:copyURL,to:backup) }
            }
            try Task.checkCancellation()
            return stage
        } catch { stage.discard(); throw error }
    }
}
