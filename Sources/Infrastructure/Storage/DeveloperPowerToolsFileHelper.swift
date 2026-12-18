import Combine
import Darwin
import Foundation

enum DeveloperPowerToolsFileHelper {
    enum AtomicTextReadResult {
        case missing
        case success(String)
        case symlinkOrUnsafe
        case notRegularFile
        case tooLarge
        case unreadable
    }

    static let maxDotEnvBytes: Int = 512 * 1024
    static let maxHTTPCollectionFileBytes: Int = 512 * 1024
    static let maxHTTPScanVisitedEntries: Int = 4_000
    static let skipDirsLowercased: Set<String> = [
        ".git", "node_modules", ".build", "deriveddata", "pods", ".swiftpm", ".ssh", ".aws"
    ]

    static func isSymbolicLinkPath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    static func isRegularNonSymlinkFilePath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
    }

    static func isDirectoryNonSymlinkPath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in parts {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkPath(current.path) {
                return true
            }
        }
        return false
    }

    static func isCanonicalPathInsideRoot(_ url: URL, rootCanon: String) -> Bool {
        let targetCanon = WorkspaceManager.canonicalPath(url)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        return targetCanon.hasPrefix(rootPrefix)
    }

    static func isCanonicalPathInsideOrEqualRoot(_ url: URL, rootCanon: String) -> Bool {
        let targetCanon = WorkspaceManager.canonicalPath(url)
        if targetCanon == rootCanon { return true }
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        return targetCanon.hasPrefix(rootPrefix)
    }

    static func relativePathIfInsideRoot(_ url: URL, rootCanon: String) -> String? {
        let targetCanon = WorkspaceManager.canonicalPath(url)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard targetCanon.hasPrefix(rootPrefix) else { return nil }
        return String(targetCanon.dropFirst(rootPrefix.count))
    }

    static func readRegularUTF8FileAtomically(at url: URL, maxBytes: Int) -> AtomicTextReadResult {
        guard maxBytes > 0 && maxBytes < Int.max else { return .unreadable }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return .missing
            }
            if err == ELOOP {
                return .symlinkOrUnsafe
            }
            return .unreadable
        }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            Darwin.close(fd)
            return .unreadable
        }
        guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            Darwin.close(fd)
            return .notRegularFile
        }
        guard st.st_size >= 0 && st.st_size <= Int64(maxBytes) else {
            Darwin.close(fd)
            return .tooLarge
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard let data = try? (handle.read(upToCount: maxBytes + 1) ?? Data()) else {
            return .unreadable
        }
        guard data.count <= maxBytes else {
            return .tooLarge
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return .unreadable
        }
        return .success(text)
    }

    static func scanWorkspaceHTTPFiles(root: URL, rootCanon: String) -> [String] {
        let fm = FileManager.default
        var found: [String] = []
        var seen: Set<String> = []

        let requestsDir = root.appendingPathComponent(".3012/requests", isDirectory: true)
        if !Task.isCancelled,
           !hasSymlinkInRelativeChain(".3012/requests", under: root),
           isDirectoryNonSymlinkPath(requestsDir.path),
           isCanonicalPathInsideRoot(requestsDir, rootCanon: rootCanon),
           let items = try? fm.contentsOfDirectory(at: requestsDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for url in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if Task.isCancelled { break }
                let ext = url.pathExtension.lowercased()
                guard ext == "http" || ext == "rest" else { continue }
                guard isRegularNonSymlinkFilePath(url.path),
                      let rel = relativePathIfInsideRoot(url, rootCanon: rootCanon),
                      AgentFilePatchEngine.isSafeRelativePath(rel),
                      !AgentContextSecretGuard.isSensitivePath(rel),
                      !hasSymlinkInRelativeChain(rel, under: root) else {
                    continue
                }
                if seen.insert(rel).inserted {
                    found.append(rel)
                }
            }
        }

        if !Task.isCancelled,
           let enumerator = fm.enumerator(
               at: root,
               includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
               options: []
           ) {
            var visited = 0
            while let obj = enumerator.nextObject() as? URL {
                if Task.isCancelled { break }
                visited += 1
                if visited > maxHTTPScanVisitedEntries { break }
                // Never call skipDescendants() on symlinks or files on Darwin.
                if isSymbolicLinkPath(obj.path) {
                    continue
                }
                if isDirectoryNonSymlinkPath(obj.path) {
                    let lowerName = obj.lastPathComponent.lowercased()
                    if skipDirsLowercased.contains(lowerName)
                        || !isCanonicalPathInsideRoot(obj, rootCanon: rootCanon) {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard isRegularNonSymlinkFilePath(obj.path) else { continue }
                let ext = obj.pathExtension.lowercased()
                guard ext == "http" || ext == "rest" else { continue }
                guard let rel = relativePathIfInsideRoot(obj, rootCanon: rootCanon),
                      AgentFilePatchEngine.isSafeRelativePath(rel),
                      !AgentContextSecretGuard.isSensitivePath(rel),
                      !hasSymlinkInRelativeChain(rel, under: root) else {
                    continue
                }
                if seen.insert(rel).inserted {
                    found.append(rel)
                }
                if found.count >= 40 { break }
            }
        }

        return found
    }
}
