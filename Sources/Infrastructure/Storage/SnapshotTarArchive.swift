import Foundation

public enum SnapshotTarError: LocalizedError, Equatable {
    case unsafePath(String)
    case pathTooLong(String)
    case archiveTooLarge(Int)
    case unreadableFile(String)

    public var errorDescription: String? {
        switch self {
        case .unsafePath(let path):
            return "Unsafe archive path: \(path)"
        case .pathTooLong(let path):
            return "Archive path exceeds ustar limit: \(path)"
        case .archiveTooLarge(let limit):
            return "Snapshot archive exceeds \(limit / (1024 * 1024)) MiB limit."
        case .unreadableFile(let path):
            return "Could not read file for snapshot archive: \(path)"
        }
    }
}

/// Pure-Swift POSIX ustar `.tar` builder for single-shot SFTP uploads of project snapshots.
public enum SnapshotTarArchive {
    public static let defaultMaxBytes = 20 * 1024 * 1024

    public static func build(root: URL, files: [String], maxBytes: Int = defaultMaxBytes) throws -> Data {
        var archive = Data()
        archive.reserveCapacity(min(maxBytes, max(4096, files.count * 2048)))
        let fm = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : (resolvedRoot.path + "/")

        for relative in files {
            try validateRelativePath(relative)
            let (prefix, name) = try splitUstarPath(relative)
            var walkURL = resolvedRoot
            for component in relative.split(separator: "/") {
                walkURL.appendPathComponent(String(component))
                guard let compAttrs = try? fm.attributesOfItem(atPath: walkURL.path) else {
                    throw SnapshotTarError.unreadableFile(relative)
                }
                if (compAttrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                    throw SnapshotTarError.unsafePath(relative)
                }
            }
            let fileURL = resolvedRoot.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
            guard fileURL.path.hasPrefix(rootPrefix) else {
                throw SnapshotTarError.unsafePath(relative)
            }
            guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
                  (attrs[.type] as? FileAttributeType) == .typeRegular else {
                throw SnapshotTarError.unreadableFile(relative)
            }
            guard maxBytes >= 1536, archive.count <= maxBytes - 1536 else {
                throw SnapshotTarError.archiveTooLarge(maxBytes)
            }
            let remaining = maxBytes - 1536 - archive.count
            let rawFileSize: Int64? = (attrs[.size] as? NSNumber)?.int64Value
                ?? (attrs[.size] as? UInt64).flatMap { Int64(exactly: $0) }
                ?? (attrs[.size] as? Int).map(Int64.init)
            guard let metaSize = rawFileSize, metaSize >= 0 else {
                throw SnapshotTarError.unreadableFile(relative)
            }
            guard metaSize <= Int64(remaining) else {
                throw SnapshotTarError.archiveTooLarge(maxBytes)
            }
            let expectedPaddedLen = ((Int(metaSize) + 511) / 512) * 512
            if expectedPaddedLen > remaining {
                throw SnapshotTarError.archiveTooLarge(maxBytes)
            }
            let content: Data
            do {
                let handle = try FileHandle(forReadingFrom: fileURL)
                defer { try? handle.close() }
                content = try handle.read(upToCount: remaining + 1) ?? Data()
            } catch {
                throw SnapshotTarError.unreadableFile(relative)
            }
            guard content.count <= remaining else {
                throw SnapshotTarError.archiveTooLarge(maxBytes)
            }
            let paddedContentLen = ((content.count + 511) / 512) * 512
            if paddedContentLen > remaining {
                throw SnapshotTarError.archiveTooLarge(maxBytes)
            }
            let rawPerm = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
            let mode = (rawPerm & 0o100 != 0) ? 0o755 : 0o644
            let mtime = Int((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
            let header = makeHeader(name: name, prefix: prefix, mode: mode, size: content.count, mtime: max(0, mtime))
            archive.append(header)
            archive.append(content)
            let pad = paddedContentLen - content.count
            if pad > 0 {
                archive.append(Data(count: pad))
            }
        }

        if archive.count + 1024 > maxBytes {
            throw SnapshotTarError.archiveTooLarge(maxBytes)
        }
        // POSIX tar end-of-archive marker: two 512-byte zero blocks.
        archive.append(Data(count: 1024))
        return archive
    }

    /// Generates a safe shell command that extracts only regular files within `destDir` using Python's `tarfile`
    /// and removes the temporary tar archive afterwards.
    public static func remoteExtractCommand(tarPath: String, destDir: String) -> String {
        let py = """
        import os, sys, tarfile
        tar_path, dest_dir = sys.argv[1], os.path.realpath(sys.argv[2])
        os.makedirs(dest_dir, exist_ok=True)
        try:
            with tarfile.open(tar_path, 'r:') as tf:
                for m in tf.getmembers():
                    if not m.isfile():
                        continue
                    rel = m.name.replace('\\\\', '/')
                    if not rel or rel.startswith('/') or '\\x00' in rel:
                        raise ValueError('unsafe member: ' + rel)
                    parts = [p for p in rel.split('/') if p]
                    if not parts or any(p in ('.', '..') for p in parts):
                        raise ValueError('unsafe member: ' + rel)
                    target = os.path.realpath(os.path.join(dest_dir, *parts))
                    if not target.startswith(dest_dir + os.sep):
                        raise ValueError('path escape: ' + rel)
                    os.makedirs(os.path.dirname(target), exist_ok=True)
                    src = tf.extractfile(m)
                    if src is None:
                        continue
                    with src, open(target, 'wb') as out:
                        while True:
                            chunk = src.read(65536)
                            if not chunk:
                                break
                            out.write(chunk)
                    os.chmod(target, 0o755 if (m.mode & 0o100) else 0o644)
        finally:
            try:
                os.unlink(tar_path)
            except OSError:
                pass
        """
        return "python3 -c \(shellQuote(py)) \(shellQuote(tarPath)) \(shellQuote(destDir))"
    }

    private static func validateRelativePath(_ path: String) throws {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains("\\"),
              !path.contains("\0") else {
            throw SnapshotTarError.unsafePath(path)
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                throw SnapshotTarError.unsafePath(path)
            }
        }
    }

    private static func splitUstarPath(_ path: String) throws -> (prefix: String, name: String) {
        if path.utf8.count <= 100 {
            return ("", path)
        }
        // Try splitting on '/' from right to left so name <= 100 bytes and prefix <= 155 bytes.
        var idx = path.endIndex
        while let slash = path[..<idx].lastIndex(of: "/") {
            let prefix = String(path[..<slash])
            let name = String(path[path.index(after: slash)...])
            if !name.isEmpty && name.utf8.count <= 100 && prefix.utf8.count <= 155 {
                return (prefix, name)
            }
            idx = slash
        }
        throw SnapshotTarError.pathTooLong(path)
    }

    private static func makeHeader(name: String, prefix: String, mode: Int, size: Int, mtime: Int) -> Data {
        var header = Data(count: 512)
        writeASCII(name, into: &header, offset: 0, maxLength: 100)
        writeOctal(mode, into: &header, offset: 100, width: 8)
        writeOctal(0, into: &header, offset: 108, width: 8)
        writeOctal(0, into: &header, offset: 116, width: 8)
        writeOctal(size, into: &header, offset: 124, width: 12)
        writeOctal(mtime, into: &header, offset: 136, width: 12)
        // Checksum field filled with spaces while computing checksum.
        for i in 148..<156 { header[i] = 0x20 }
        header[156] = UInt8(ascii: "0")
        writeASCII("ustar", into: &header, offset: 257, maxLength: 6)
        header[263] = UInt8(ascii: "0")
        header[264] = UInt8(ascii: "0")
        if !prefix.isEmpty {
            writeASCII(prefix, into: &header, offset: 345, maxLength: 155)
        }

        var checksum = 0
        for byte in header { checksum += Int(byte) }
        let ckRaw = String(checksum, radix: 8)
        let ckStr = ckRaw.count >= 6
            ? String(ckRaw.suffix(6))
            : String(repeating: "0", count: 6 - ckRaw.count) + ckRaw
        let ckBytes = Array(ckStr.utf8)
        for (i, b) in ckBytes.enumerated() {
            header[148 + i] = b
        }
        header[154] = 0
        header[155] = 0x20
        return header
    }

    private static func writeASCII(_ text: String, into buffer: inout Data, offset: Int, maxLength: Int) {
        let bytes = Array(text.utf8.prefix(maxLength))
        for (i, b) in bytes.enumerated() {
            buffer[offset + i] = b
        }
    }

    private static func writeOctal(_ value: Int, into buffer: inout Data, offset: Int, width: Int) {
        let digits = width - 1
        let formatted = String(value, radix: 8)
        let padded = formatted.count >= digits
            ? String(formatted.suffix(digits))
            : String(repeating: "0", count: digits - formatted.count) + formatted
        let bytes = Array(padded.utf8)
        for (i, b) in bytes.enumerated() {
            buffer[offset + i] = b
        }
        buffer[offset + digits] = 0
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
