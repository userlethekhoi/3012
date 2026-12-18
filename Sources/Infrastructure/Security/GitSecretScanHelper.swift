import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

enum GitSecretScanHelper {
    static let ignoredEntries: Set<String> = [
        ".git", ".3012", ".3012meta", ".ExternalMirror",
        ".3012git.json", ".3012baseline.json", ".3012deleted.json",
        ".DS_Store", "__MACOSX", "node_modules", ".build", "DerivedData",
        "packages", "Pods", ".venv", "venv", "target", ".next", ".nuxt",
        ".cache", ".gradle", ".theos"
    ]

    static let binaryExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf",
        "zip", "rar", "7z", "tar", "gz", "mp3", "mp4", "mov",
        "woff", "woff2", "ttf", "otf", "o", "a", "dylib", "so", "ipa", "deb",
        "sqlite", "db", "exe", "dll", "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in components {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkViaLstat(current.path) {
                return true
            }
        }
        return false
    }

    static func scan(
        in workspaceRoot: URL,
        maxFiles: Int,
        selectedPaths: Set<String>?
    ) -> [SecretFinding] {
        let hasExplicitSelection = (selectedPaths?.isEmpty == false)
        let limit = hasExplicitSelection
            ? max(max(1, maxFiles), selectedPaths?.count ?? 0)
            : max(1, min(maxFiles, 1000))
        let maxFileBytes = 512 * 1024
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        let candidatePaths: [String]
        if let selectedPaths, !selectedPaths.isEmpty {
            candidatePaths = Array(selectedPaths).sorted()
        } else {
            // Always scan fresh live workspace state when no explicit path filter is provided
            candidatePaths = enumerateLiveSafePaths(
                at: workspaceRoot,
                rootPrefix: rootPrefix,
                maxFiles: limit
            )
        }

        var collected: [(relativePath: String, content: String)] = []
        for rel in candidatePaths {
            if Task.isCancelled || (!hasExplicitSelection && collected.count >= limit) { break }
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !hasSymlinkInRelativeChain(rel, under: workspaceRoot) else {
                continue
            }
            let fileURL = workspaceRoot.appendingPathComponent(rel)
            let isSensitive = AgentContextSecretGuard.isSensitivePath(rel)
            let ext = fileURL.pathExtension.lowercased()
            if !isSensitive && binaryExtensions.contains(ext) {
                continue
            }

            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                continue
            }
            let fileCanon = WorkspaceManager.canonicalPath(fileURL)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }

            if st.st_size <= Int64(maxFileBytes),
               let (fd, size) = GitService.openRegularFileDescriptor(fileURL) {
                defer { _ = Darwin.close(fd) }
                if size <= Int64(maxFileBytes) {
                    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                    if let data = try? (handle.read(upToCount: maxFileBytes + 1) ?? Data()),
                       data.count <= maxFileBytes,
                       let text = String(data: data, encoding: .utf8) {
                        collected.append((relativePath: rel, content: text))
                        continue
                    }
                }
            }
            if isSensitive {
                collected.append((relativePath: rel, content: ""))
            }
        }

        return PreCommitSecretScanner.scanFiles(collected, maxFindings: 100)
    }

    private static func enumerateLiveSafePaths(
        at root: URL,
        rootPrefix: String,
        maxFiles: Int
    ) -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }
        var paths: [String] = []
        for case let url as URL in enumerator {
            if Task.isCancelled || paths.count >= maxFiles { break }
            var st = Darwin.stat()
            guard Darwin.lstat(url.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) {
                continue
            }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = url.lastPathComponent
            if ignoredEntries.contains(name) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }

            let canon = WorkspaceManager.canonicalPath(url)
            guard canon.hasPrefix(rootPrefix) else { continue }
            let rel = String(canon.dropFirst(rootPrefix.count))
            guard AgentFilePatchEngine.isSafeRelativePath(rel) else { continue }

            // Skip non-sensitive binary files BEFORE counting against `maxFiles` quota
            let isSensitive = AgentContextSecretGuard.isSensitivePath(rel)
            let ext = url.pathExtension.lowercased()
            if !isSensitive && binaryExtensions.contains(ext) {
                continue
            }
            paths.append(rel)
        }
        return paths.sorted()
    }
}
