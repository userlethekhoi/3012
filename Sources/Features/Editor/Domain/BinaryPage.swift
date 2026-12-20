import Foundation

struct BinaryPage: Sendable {
    static let length = 4096
    let offset: Int
    let total: Int
    let bytes: [UInt8]
    let revision: Revision

    struct Revision: Equatable, Sendable {
        let inode: UInt64
        let device: UInt64
        let size: Int
        let modified: Date
        init(_ url: URL) throws {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let inode = attrs[.systemFileNumber] as? NSNumber,
                  let device = attrs[.systemNumber] as? NSNumber,
                  let size = attrs[.size] as? NSNumber,
                  let modified = attrs[.modificationDate] as? Date else { throw CocoaError(.fileReadNoPermission) }
            self.inode = inode.uint64Value
            self.device = device.uint64Value
            self.size = size.intValue
            self.modified = modified
        }
    }

    static func hasPatchHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 9)) == Data("3105PATCH".utf8)
    }

    static func parseHex(_ text: String) -> [UInt8]? {
        guard text.utf8.count <= length * 4 else { return nil }
        let chars = text.utf8.filter { ![9,10,13,32].contains($0) }
        guard !chars.isEmpty, chars.count.isMultiple(of: 2), chars.count <= length * 2 else { return nil }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        var bytes = [UInt8]()
        for i in stride(from:0,to:chars.count,by:2) {
            guard let high = nibble(chars[i]), let low = nibble(chars[i+1]) else { return nil }
            bytes.append(high * 16 + low)
        }
        return bytes
    }

    struct StagedEdit: Sendable {
        let target: URL
        let temporary: URL
        let backup: URL
        let original: BinaryPage

        func discard() {
            try? FileManager.default.removeItem(at:temporary)
            try? FileManager.default.removeItem(at:backup)
        }

        func commit() throws {
            guard try Revision(target) == original.revision,
                  try BinaryPage.read(target,offset:original.offset).bytes == original.bytes else {
                throw CocoaError(.fileWriteFileExists)
            }
            guard rename(temporary.path,target.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)
            }
        }
    }

    func stage(_ target: URL, replacement: [UInt8]) throws -> StagedEdit {
        guard replacement.count == bytes.count, replacement != bytes,
              try Revision(target) == revision else { throw CocoaError(.fileWriteFileExists) }
        let fm = FileManager.default
        let parent = target.deletingLastPathComponent()
        let id = UUID().uuidString
        let backup = parent.appendingPathComponent(String(target.lastPathComponent.prefix(40)) + "." + id.prefix(8) + ".bak")
        let temp = parent.appendingPathComponent(".3012-hex-" + id)
        let edit = StagedEdit(target:target,temporary:temp,backup:backup,original:self)
        try fm.copyItem(at:target,to:backup)
        do {
            try Task.checkCancellation()
            try fm.copyItem(at:backup,to:temp)
            guard try Revision(temp).size == total,
                  try BinaryPage.read(temp,offset:offset).bytes == bytes else { throw CocoaError(.fileWriteUnknown) }
            let output = try FileHandle(forWritingTo: temp)
            do {
                try output.seek(toOffset:UInt64(offset))
                try output.write(contentsOf:Data(replacement))
                try output.synchronize()
                try output.close()
            } catch { try? output.close(); throw error }
            guard try BinaryPage.read(temp,offset:offset).bytes == replacement else { throw CocoaError(.fileWriteUnknown) }
            return edit
        } catch {
            edit.discard()
            throw error
        }
    }


    static func recognize(_ data: Data) -> Bool {
        if data.starts(with: [0xff,0xfe]) || data.starts(with: [0xfe,0xff]) { return false }
        return data.starts(with: "3105PATCH".utf8) || data.starts(with: "bplist00".utf8) || data.contains(0)
    }

    static func detectsBinary(_ url: URL) -> Bool {
        if ["3105", "bin", "wasm", "dylib", "exe", "dll", "pyc"].contains(url.pathExtension.lowercased()) { return true }
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let prefix = try? file.read(upToCount: 1024) else { return false }
        return recognize(prefix)
    }

    static func read(_ url: URL, offset: Int) throws -> BinaryPage {
        let revision = try Revision(url)
        guard offset >= 0 else {
            throw CocoaError(.fileReadNoPermission)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let total = try file.seekToEnd()
        guard total <= UInt64(Int.max), offset < total || (total == 0 && offset == 0) else {
            throw CocoaError(.fileReadUnknown)
        }
        try file.seek(toOffset: UInt64(offset))
        let data = try file.read(upToCount: length) ?? Data()
        guard data.count == min(length, Int(total)-offset), try Revision(url) == revision else {
            throw CocoaError(.fileReadUnknown)
        }
        return BinaryPage(offset: offset,total: Int(total),bytes: Array(data),revision:revision)
    }

    func row(_ start: Int, columns: Int) -> (address: String, hex: String, ascii: String) {
        let slice = bytes.dropFirst(start).prefix(columns)
        return (String(format: "%08llX", Int64(offset + start)),
                slice.map { String(format: "%02X", $0) }.joined(separator: " "),
                String(slice.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "." }))
    }
}

extension BinaryPage {
    enum Format: String, CaseIterable {
        case utf8 = "UTF-8", little = "UTF-16 LE", big = "UTF-16 BE", hex = "Hex"

        func encode(_ value: String) -> [UInt8]? {
            guard !value.isEmpty, value.utf8.count <= BinaryPage.length * 4 else { return nil }
            if self == .hex { return BinaryPage.parseHex(value) }
            let encoding: String.Encoding = self == .utf8 ? .utf8 : (self == .little ? .utf16LittleEndian : .utf16BigEndian)
            guard let data = value.data(using:encoding), data.count <= BinaryPage.length else { return nil }
            return Array(data)
        }
        func decode(_ bytes: [UInt8]) -> String? {
            if self == .hex { return bytes.map { String(format:"%02X",$0) }.joined(separator:" ") }
            let encoding: String.Encoding = self == .utf8 ? .utf8 : (self == .little ? .utf16LittleEndian : .utf16BigEndian)
            guard let text = String(bytes:bytes,encoding:encoding), encode(text) == bytes else { return nil }
            return text
        }
    }

    // Partition by start position, overlapping each read so matches can cross a block.
    func find(_ url:URL, pattern:[UInt8], from:Int, backwards:Bool) throws -> Int? {
        guard !pattern.isEmpty, pattern.count <= Self.length, try Revision(url) == revision else {
            throw CocoaError(.fileReadUnknown)
        }
        let limit = total - pattern.count + 1
        guard limit > 0 else { return nil }
        let pivot = min(limit,max(0,from))
        let ranges = backwards ? [0..<pivot,pivot..<limit] : [pivot..<limit,0..<pivot]
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let needle = Data(pattern)
        let block = 256 * 1024
        for range in ranges {
            var lo = range.lowerBound, hi = range.upperBound
            while lo < hi {
                try Task.checkCancellation()
                let start = backwards ? max(lo,hi-block) : lo
                let end = backwards ? hi : lo + min(block,hi-lo)
                let count = end-start + pattern.count-1
                try handle.seek(toOffset:UInt64(start))
                guard let chunk = try handle.read(upToCount:count), chunk.count == count else {
                    throw CocoaError(.fileReadUnknown)
                }
                if let hit = chunk.range(of:needle,options:backwards ? .backwards : []) {
                    guard try Revision(url) == revision else { throw CocoaError(.fileReadUnknown) }
                    return start + hit.lowerBound
                }
                if backwards { hi = start } else { lo = end }
            }
        }
        guard try Revision(url) == revision else { throw CocoaError(.fileReadUnknown) }
        return nil
    }
}
