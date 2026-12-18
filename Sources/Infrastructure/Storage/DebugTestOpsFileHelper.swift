import Darwin
import Foundation

enum DebugTestOpsFileHelper {
    struct ScaffoldBaselines: Sendable {
        let bruteBefore: String?
        let genBefore: String?
    }

    static func readExistingUTF8TextAtomically(
        at url: URL,
        relativePath: String,
        maxBytes: Int = 2 * 1024 * 1024
    ) throws -> String? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let openErr = errno
            if openErr == ENOENT {
                return nil
            }
            if openErr == ELOOP || openErr == EISDIR || openErr == ENOTDIR {
                throw ProjectAgentFailure.invalidPath(relativePath)
            }
            let posixDesc = NSError(domain: NSPOSIXErrorDomain, code: Int(openErr)).localizedDescription
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(openErr),
                userInfo: [NSLocalizedDescriptionKey: "Failed to open \(relativePath): \(posixDesc)"]
            )
        }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            let statErr = errno
            Darwin.close(fd)
            let posixDesc = NSError(domain: NSPOSIXErrorDomain, code: Int(statErr)).localizedDescription
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(statErr),
                userInfo: [NSLocalizedDescriptionKey: "Failed to inspect \(relativePath): \(posixDesc)"]
            )
        }

        let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
        guard fileType == UInt32(S_IFREG) else {
            Darwin.close(fd)
            throw ProjectAgentFailure.invalidPath(relativePath)
        }

        guard st.st_size >= 0 && st.st_size <= Int64(maxBytes) else {
            Darwin.close(fd)
            throw ProjectAgentFailure.limit("Text file exceeds \(maxBytes / (1024 * 1024)) MiB: \(url.lastPathComponent)")
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }

        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw ProjectAgentFailure.limit("Text file exceeds \(maxBytes / (1024 * 1024)) MiB or is binary: \(url.lastPathComponent)")
        }
        return text
    }

    static func utf16Offset(forOneBasedLine targetLine: Int, in text: String) -> Int {
        guard targetLine > 1 else { return 0 }
        let ns = text as NSString
        var currentLine = 1
        var offset = 0
        while offset < ns.length && currentLine < targetLine {
            let range = ns.range(of: "\n", options: [], range: NSRange(location: offset, length: ns.length - offset))
            if range.location == NSNotFound {
                return ns.length
            }
            offset = range.location + range.length
            currentLine += 1
        }
        return min(offset, ns.length)
    }
}
