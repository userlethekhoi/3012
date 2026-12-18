import Darwin
import Foundation
import ZIPFoundation

enum TerminalFileStore {
    static func isSymbolicLinkPath(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    static func isDirectoryPathNoFollow(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    static func isSameFilesystemItem(_ lhsPath: String, _ rhsPath: String) -> Bool {
        var lhsStat = Darwin.stat()
        var rhsStat = Darwin.stat()
        guard Darwin.lstat(lhsPath, &lhsStat) == 0,
              Darwin.lstat(rhsPath, &rhsStat) == 0 else {
            return false
        }
        return lhsStat.st_dev == rhsStat.st_dev && lhsStat.st_ino == rhsStat.st_ino
    }

    static func normalizeLexicalPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
            path = String(path.dropFirst("/private".count))
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func hasSymlinkInChain(relativePath: String, under root: URL) -> Bool {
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

    // MARK: - Helpers
    private static let maxTerminalFileReadBytes: Int = 2 * 1024 * 1024

    enum TerminalFileReadResult {
        case text(String)
        case tooLarge(Int64)
        case unreadable
    }

    struct StagedZipSummary: Sendable {
        let copiedFiles: Int
        let skippedSensitive: Int
        let skippedSymlinks: Int
    }

    private enum TerminalZipError: LocalizedError {
        case sourceMissing
        case sensitiveSource(String)
        case symlinkRejected(String)
        case emptyArchive
        case tooManyFiles(Int)

        var errorDescription: String? {
            switch self {
            case .sourceMissing:
                return "Source file or directory does not exist."
            case .sensitiveSource(let name):
                return "Refusing to archive sensitive file '\(name)'."
            case .symlinkRejected(let name):
                return "Refusing to archive symbolic link '\(name)'."
            case .emptyArchive:
                return "No archivable non-sensitive files found."
            case .tooManyFiles(let limit):
                return "Archive source exceeds maximum file limit (\(limit))."
            }
        }
    }

    static func readBoundedUTF8File(
        at url: URL,
        maxBytes: Int = maxTerminalFileReadBytes
    ) -> TerminalFileReadResult {
        guard maxBytes >= 0 else { return .unreadable }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return .unreadable
        }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            return .unreadable
        }
        if st.st_size > Int64(maxBytes) {
            return .tooLarge(st.st_size)
        }

        let maxReadBytes = maxBytes < Int.max ? maxBytes + 1 : Int.max
        var data = Data()
        if st.st_size > 0 {
            data.reserveCapacity(Int(min(st.st_size, Int64(maxBytes))))
        }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count < maxReadBytes {
            let toRead = min(buffer.count, maxReadBytes - data.count)
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if bytesRead > 0 {
                data.append(contentsOf: buffer[..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return .unreadable
            }
        }
        if data.count > maxBytes {
            return .tooLarge(Int64(data.count))
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return .unreadable
        }
        return .text(text)
    }

    static func readBoundedData(
        at url: URL,
        maxBytes: Int = maxTerminalFileReadBytes
    ) -> Data? {
        guard maxBytes >= 0 else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return nil
        }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes) else {
            return nil
        }

        let maxReadBytes = maxBytes < Int.max ? maxBytes + 1 : Int.max
        var data = Data()
        if st.st_size > 0 {
            data.reserveCapacity(Int(min(st.st_size, Int64(maxBytes))))
        }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count < maxReadBytes {
            let toRead = min(buffer.count, maxReadBytes - data.count)
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if bytesRead > 0 {
                data.append(contentsOf: buffer[..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard data.count <= maxBytes else { return nil }
        return data
    }

    static func stageAndZipSafely(
        sourceURL: URL,
        targetZipURL: URL,
        workspaceRoot: URL,
        maxFiles: Int = 5_000
    ) throws -> StagedZipSummary {
        let bgFM = FileManager.default
        var srcStat = Darwin.stat()
        guard Darwin.lstat(sourceURL.path, &srcStat) == 0 else {
            throw TerminalZipError.sourceMissing
        }
        let srcType = UInt32(srcStat.st_mode) & UInt32(S_IFMT)
        if srcType == UInt32(S_IFLNK) {
            throw TerminalZipError.symlinkRejected(sourceURL.lastPathComponent)
        }

        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : (rootCanon + "/")
        let targetZipCanon = WorkspaceManager.canonicalPath(targetZipURL)
        let targetZipStd = targetZipURL.standardizedFileURL.path

        let tempRoot = bgFM.temporaryDirectory
            .appendingPathComponent("3012-term-zip-\(UUID().uuidString)", isDirectory: true)
        try bgFM.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? bgFM.removeItem(at: tempRoot) }

        let stageRoot = tempRoot.appendingPathComponent("stage", isDirectory: true)
        try bgFM.createDirectory(at: stageRoot, withIntermediateDirectories: true)
        let tempArchiveURL = tempRoot.appendingPathComponent("archive.zip")

        let topName = sourceURL.lastPathComponent.isEmpty || sourceURL.lastPathComponent == "/"
            ? "workspace"
            : sourceURL.lastPathComponent

        var copiedFiles = 0
        var skippedSensitive = 0
        var skippedSymlinks = 0

        func isSensitiveCandidate(_ url: URL) -> Bool {
            let canon = WorkspaceManager.canonicalPath(url)
            if canon.hasPrefix(rootPrefix) {
                let wsRel = String(canon.dropFirst(rootPrefix.count))
                if AgentContextSecretGuard.isSensitivePath(wsRel) {
                    return true
                }
            }
            return AgentContextSecretGuard.isSensitivePath(url.lastPathComponent)
                || AgentContextSecretGuard.isSensitivePath(canon)
        }

        func copyDirectoryContents(from dirURL: URL, to stagedDirURL: URL, depth: Int) throws {
            try Task.checkCancellation()
            guard depth < 40 else { return }
            try bgFM.createDirectory(at: stagedDirURL, withIntermediateDirectories: true)
            let entries = try bgFM.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: nil,
                options: []
            )
            for item in entries {
                try Task.checkCancellation()
                var st = Darwin.stat()
                guard Darwin.lstat(item.path, &st) == 0 else { continue }
                let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
                if fileType == UInt32(S_IFLNK) {
                    skippedSymlinks += 1
                    continue
                }

                let itemCanon = WorkspaceManager.canonicalPath(item)
                if itemCanon == targetZipCanon || item.standardizedFileURL.path == targetZipStd {
                    continue
                }
                guard itemCanon == rootCanon || itemCanon.hasPrefix(rootPrefix) else {
                    continue
                }

                let stagedDest = stagedDirURL.appendingPathComponent(item.lastPathComponent)
                if fileType == UInt32(S_IFDIR) {
                    let lowerName = item.lastPathComponent.lowercased()
                    if lowerName == ".ssh" || lowerName == ".aws" {
                        skippedSensitive += 1
                        continue
                    }
                    try copyDirectoryContents(from: item, to: stagedDest, depth: depth + 1)
                } else if fileType == UInt32(S_IFREG) {
                    if isSensitiveCandidate(item) {
                        skippedSensitive += 1
                        continue
                    }
                    copiedFiles += 1
                    if copiedFiles > maxFiles {
                        throw TerminalZipError.tooManyFiles(maxFiles)
                    }
                    try bgFM.copyItem(at: item, to: stagedDest)
                }
            }
        }

        if srcType == UInt32(S_IFDIR) {
            let stagedFolder = stageRoot.appendingPathComponent(topName, isDirectory: true)
            try copyDirectoryContents(from: sourceURL, to: stagedFolder, depth: 0)
            guard copiedFiles > 0 else {
                throw TerminalZipError.emptyArchive
            }
            try bgFM.zipItem(at: stagedFolder, to: tempArchiveURL, shouldKeepParent: true)
        } else if srcType == UInt32(S_IFREG) {
            if isSensitiveCandidate(sourceURL) {
                throw TerminalZipError.sensitiveSource(topName)
            }
            let stagedFile = stageRoot.appendingPathComponent(topName)
            try bgFM.copyItem(at: sourceURL, to: stagedFile)
            copiedFiles = 1
            try bgFM.zipItem(at: stagedFile, to: tempArchiveURL, shouldKeepParent: false)
        } else {
            throw TerminalZipError.sourceMissing
        }

        try Task.checkCancellation()
        try bgFM.createDirectory(at: targetZipURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if isSymbolicLinkPath(targetZipURL.path) {
            throw TerminalZipError.symlinkRejected(targetZipURL.lastPathComponent)
        }
        if bgFM.fileExists(atPath: targetZipURL.path) {
            _ = try bgFM.replaceItemAt(targetZipURL, withItemAt: tempArchiveURL)
        } else {
            try bgFM.moveItem(at: tempArchiveURL, to: targetZipURL)
        }
        return StagedZipSummary(
            copiedFiles: copiedFiles,
            skippedSensitive: skippedSensitive,
            skippedSymlinks: skippedSymlinks
        )
    }
}
