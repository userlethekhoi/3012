import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

extension GitService {
    private struct PullPreflightOutput: Sendable {
        struct ConflictEntry: Sendable {
            let operation: EditorSyncReview.Operation
            let path: String
            let content: String?
            let isBinary: Bool
        }

        struct PendingUpdate: Sendable {
            let source: URL
            let destination: URL
            let relativePath: String
        }

        let archivePaths: Set<String>
        let conflicts: [ConflictEntry]
        let updates: [PendingUpdate]
    }

    private nonisolated static let maxPulledFileBytes: Int64 = 20 * 1024 * 1024
    private nonisolated static let pullCompareChunkBytes = 64 * 1024
    nonisolated static let maxBinaryBaselineFiles = 200
    private nonisolated static let maxBinaryBaselineTotalBytes: Int64 = 100 * 1024 * 1024

    nonisolated static func computeFileSHA256Streaming(
        at url: URL,
        maxBytes: Int64 = maxPulledFileBytes
    ) -> (hash: String, bytesRead: Int64)? {
        guard let (fd, size) = openRegularFileDescriptor(url) else {
            return nil
        }
        defer { _ = Darwin.close(fd) }
        guard size <= maxBytes else {
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var hasher = SHA256()
        var totalRead: Int64 = 0
        do {
            while true {
                guard let chunk = try handle.read(upToCount: pullCompareChunkBytes), !chunk.isEmpty else {
                    break
                }
                totalRead += Int64(chunk.count)
                if totalRead > maxBytes {
                    return nil
                }
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return (hex, totalRead)
    }

    nonisolated static func collectWorkspaceBinaryHashes(
        at root: URL,
        excludingTextPaths textPaths: Set<String>
    ) -> [String: String] {
        var hashes: [String: String] = [:]
        var totalBytesHashed: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else { return hashes }

        let rootCanon = WorkspaceManager.canonicalPath(root)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        for case let fileURL as URL in enumerator {
            if hashes.count >= maxBinaryBaselineFiles || totalBytesHashed >= maxBinaryBaselineTotalBytes {
                break
            }
            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) { continue }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = fileURL.lastPathComponent
            if ignoredWorkspaceEntries.contains(name) || name.hasPrefix(".3012") {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG),
                  st.st_size >= 0,
                  st.st_size <= maxPulledFileBytes else {
                continue
            }
            let remainingBudget = maxBinaryBaselineTotalBytes - totalBytesHashed
            guard st.st_size <= remainingBudget else { continue }

            let fileCanon = WorkspaceManager.canonicalPath(fileURL)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            guard !textPaths.contains(rel),
                  AgentFilePatchEngine.isSafeRelativePath(rel),
                  !ProjectFileAccess.hasProtectedSegment(rel),
                  !AgentContextSecretGuard.isSensitivePath(rel),
                  !GitSecretScanHelper.hasSymlinkInRelativeChain(rel, under: root) else {
                continue
            }
            let perFileCap = min(maxPulledFileBytes, remainingBudget)
            if let result = computeFileSHA256Streaming(at: fileURL, maxBytes: perFileCap) {
                hashes[rel] = result.hash
                totalBytesHashed += result.bytesRead
            }
        }
        return hashes
    }

    private nonisolated static func filesAreEqualChunked(urlA: URL, urlB: URL) -> Bool {
        guard let (fdA, sizeA) = openRegularFileDescriptor(urlA) else {
            return false
        }
        defer { _ = Darwin.close(fdA) }
        guard let (fdB, sizeB) = openRegularFileDescriptor(urlB) else {
            return false
        }
        defer { _ = Darwin.close(fdB) }
        guard sizeA == sizeB else {
            return false
        }
        if sizeA == 0 {
            return true
        }
        let handleA = FileHandle(fileDescriptor: fdA, closeOnDealloc: false)
        let handleB = FileHandle(fileDescriptor: fdB, closeOnDealloc: false)
        do {
            while true {
                let chunkA = try handleA.read(upToCount: pullCompareChunkBytes) ?? Data()
                let chunkB = try handleB.read(upToCount: pullCompareChunkBytes) ?? Data()
                if chunkA.isEmpty && chunkB.isEmpty {
                    return true
                }
                if chunkA != chunkB {
                    return false
                }
            }
        } catch {
            return false
        }
    }

    private nonisolated static func fileMatchesUTF8TextChunked(at url: URL, expectedText: String) -> Bool {
        let expectedData = Data(expectedText.utf8)
        guard let (fd, size) = openRegularFileDescriptor(url) else {
            return false
        }
        defer { _ = Darwin.close(fd) }
        guard size == Int64(expectedData.count) else {
            return false
        }
        if expectedData.isEmpty {
            return true
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            var offset = 0
            while offset < expectedData.count {
                let toRead = min(pullCompareChunkBytes, expectedData.count - offset)
                guard let chunk = try handle.read(upToCount: toRead),
                      chunk.count == toRead,
                      expectedData[offset..<(offset + toRead)] == chunk else {
                    return false
                }
                offset += toRead
            }
            let trailing = try handle.read(upToCount: 1) ?? Data()
            return trailing.isEmpty
        } catch {
            return false
        }
    }

    private nonisolated static func streamCopyAtomicallyBounded(
        from srcURL: URL,
        to dstURL: URL,
        maxBytes: Int64
    ) throws {
        let fm = FileManager.default
        let parentDir = dstURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tmpURL = parentDir.appendingPathComponent(".3012_pull_tmp_\(UUID().uuidString)")
        guard let (inFD, _) = openRegularFileDescriptor(srcURL) else {
            throw ProjectAgentFailure.recovery("Could not open source file for \(dstURL.lastPathComponent).")
        }
        defer { _ = Darwin.close(inFD) }
        let inHandle = FileHandle(fileDescriptor: inFD, closeOnDealloc: false)

        let fd = Darwin.open(tmpURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o644)
        guard fd >= 0 else {
            throw ProjectAgentFailure.recovery("Could not open staging file for \(dstURL.lastPathComponent).")
        }
        let outHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var copied: Int64 = 0
        do {
            defer { try? outHandle.close() }
            while true {
                guard let chunk = try inHandle.read(upToCount: pullCompareChunkBytes), !chunk.isEmpty else {
                    break
                }
                copied += Int64(chunk.count)
                if copied > maxBytes {
                    throw ProjectAgentFailure.limit("Pulled file exceeds \(maxBytes / (1024 * 1024)) MiB limit: \(dstURL.lastPathComponent)")
                }
                try outHandle.write(contentsOf: chunk)
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }

        do {
            var dstStat = Darwin.stat()
            if Darwin.lstat(dstURL.path, &dstStat) == 0 {
                guard (UInt32(dstStat.st_mode) & UInt32(S_IFMT)) != UInt32(S_IFLNK) else {
                    throw ProjectAgentFailure.invalidPath(dstURL.lastPathComponent)
                }
                _ = try fm.replaceItemAt(dstURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: dstURL)
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }
    }

    private nonisolated static func preflightPulledArchive(
        from extractedRoot: URL,
        into workspaceRoot: URL,
        baseline: [String: String],
        baselineBinaryHashes: [String: String]
    ) throws -> PullPreflightOutput {
        let fm = FileManager.default
        let rootPath = WorkspaceManager.canonicalPath(extractedRoot)
        let rootPrefix = rootPath == "/" ? "/" : rootPath + "/"
        guard let enumerator = fm.enumerator(
            at: extractedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw ProjectAgentFailure.recovery("Could not enumerate the downloaded archive; no files changed.")
        }

        var archivePaths = Set<String>()
        var updates: [PullPreflightOutput.PendingUpdate] = []
        var conflicts: [PullPreflightOutput.ConflictEntry] = []

        for case let srcURL as URL in enumerator {
            try Task.checkCancellation()
            var st = Darwin.stat()
            guard Darwin.lstat(srcURL.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) { throw ProjectAgentFailure.invalidPath(srcURL.lastPathComponent) }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = srcURL.lastPathComponent
            if [".git", ".3012", ".3012meta", ".ExternalMirror", ".3012git.json", ".3012baseline.json", ".3012deleted.json", "__MACOSX", ".DS_Store"].contains(name) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }

            let srcCanon = WorkspaceManager.canonicalPath(srcURL)
            guard srcCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(srcCanon.dropFirst(rootPrefix.count))
            guard AgentFilePatchEngine.isSafeRelativePath(rel) else { continue }
            if st.st_size > maxPulledFileBytes {
                throw ProjectAgentFailure.limit("Pulled file exceeds 20 MiB limit: \(rel)")
            }
            archivePaths.insert(rel)

            guard !GitSecretScanHelper.hasSymlinkInRelativeChain(rel, under: workspaceRoot) else {
                throw ProjectAgentFailure.invalidPath(rel)
            }
            let dstURL = try ProjectFileAccess.target(rel, root: workspaceRoot)

            var dstStat = Darwin.stat()
            if Darwin.lstat(dstURL.path, &dstStat) == 0 {
                let dstType = UInt32(dstStat.st_mode) & UInt32(S_IFMT)
                if dstType == UInt32(S_IFLNK) {
                    throw ProjectAgentFailure.invalidPath(rel)
                }
                if filesAreEqualChunked(urlA: srcURL, urlB: dstURL) {
                    continue
                }
                let matchesBaseline: Bool
                if let expectedText = baseline[rel] {
                    matchesBaseline = fileMatchesUTF8TextChunked(at: dstURL, expectedText: expectedText)
                } else if let expectedHash = baselineBinaryHashes[rel],
                          let localDigest = computeFileSHA256Streaming(at: dstURL) {
                    matchesBaseline = (localDigest.hash == expectedHash)
                } else {
                    matchesBaseline = false
                }
                if matchesBaseline {
                    updates.append(PullPreflightOutput.PendingUpdate(source: srcURL, destination: dstURL, relativePath: rel))
                } else {
                    let incomingText = TextFileTransaction.readSnapshot(at: srcURL, maxBytes: 2 * 1024 * 1024)
                    conflicts.append(PullPreflightOutput.ConflictEntry(operation: .upsert, path: rel, content: incomingText, isBinary: incomingText == nil))
                }
            } else if baseline[rel] != nil || baselineBinaryHashes[rel] != nil {
                // Tracked file was deleted locally -> conflict
                let incomingText = TextFileTransaction.readSnapshot(at: srcURL, maxBytes: 2 * 1024 * 1024)
                conflicts.append(PullPreflightOutput.ConflictEntry(operation: .upsert, path: rel, content: incomingText, isBinary: incomingText == nil))
            } else {
                updates.append(PullPreflightOutput.PendingUpdate(source: srcURL, destination: dstURL, relativePath: rel))
            }
        }

        // Preflight upstream deletions before mutating any file
        for (rel, oldText) in baseline where !archivePaths.contains(rel) {
            try Task.checkCancellation()
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !GitSecretScanHelper.hasSymlinkInRelativeChain(rel, under: workspaceRoot) else {
                throw ProjectAgentFailure.invalidPath(rel)
            }
            let localURL = try ProjectFileAccess.target(rel, root: workspaceRoot)
            var localStat = Darwin.stat()
            if Darwin.lstat(localURL.path, &localStat) == 0 {
                if (UInt32(localStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK) {
                    throw ProjectAgentFailure.invalidPath(rel)
                }
                if !fileMatchesUTF8TextChunked(at: localURL, expectedText: oldText) {
                    conflicts.append(PullPreflightOutput.ConflictEntry(operation: .delete, path: rel, content: nil, isBinary: false))
                }
            }
        }

        for (rel, expectedHash) in baselineBinaryHashes where !archivePaths.contains(rel) && baseline[rel] == nil {
            try Task.checkCancellation()
            guard AgentFilePatchEngine.isSafeRelativePath(rel),
                  !GitSecretScanHelper.hasSymlinkInRelativeChain(rel, under: workspaceRoot) else {
                throw ProjectAgentFailure.invalidPath(rel)
            }
            let localURL = try ProjectFileAccess.target(rel, root: workspaceRoot)
            var localStat = Darwin.stat()
            if Darwin.lstat(localURL.path, &localStat) == 0 {
                let localType = UInt32(localStat.st_mode) & UInt32(S_IFMT)
                if localType == UInt32(S_IFLNK) {
                    throw ProjectAgentFailure.invalidPath(rel)
                }
                let matchesExpected: Bool
                if localType == UInt32(S_IFREG),
                   let localDigest = computeFileSHA256Streaming(at: localURL) {
                    matchesExpected = (localDigest.hash == expectedHash)
                } else {
                    matchesExpected = false
                }
                if !matchesExpected {
                    conflicts.append(PullPreflightOutput.ConflictEntry(operation: .delete, path: rel, content: nil, isBinary: true))
                }
            }
        }

        return PullPreflightOutput(archivePaths: archivePaths, conflicts: conflicts, updates: updates)
    }

    func copyAllPulledFiles(
        from extractedRoot: URL,
        into workspaceRoot: URL,
        baseline: [String: String],
        baselineBinaryHashes: [String: String],
        workspace: WorkspaceManager?
    ) async throws -> (updatedCount: Int, archiveRelativePaths: Set<String>) {
        guard workspace?.isApplyingAgentCheckpoint != true else {
            throw ProjectAgentFailure.recovery("Đang áp dụng checkpoint/Files sync. Chờ hoàn tất rồi Pull lại; chưa thay file từ archive.")
        }

        let preflight = try await Task.detached(priority: .userInitiated) {
            try GitService.preflightPulledArchive(
                from: extractedRoot,
                into: workspaceRoot,
                baseline: baseline,
                baselineBinaryHashes: baselineBinaryHashes
            )
        }.value

        if !preflight.conflicts.isEmpty {
            var binaryConflictPaths: [String] = []
            for item in preflight.conflicts {
                if item.isBinary {
                    binaryConflictPaths.append(item.path)
                } else if item.operation == .upsert {
                    if let text = item.content {
                        workspace?.stageSyncReview(operation: .upsert, path: item.path, content: text, source: "Git Pull")
                    } else {
                        binaryConflictPaths.append(item.path)
                    }
                } else {
                    workspace?.stageSyncReview(operation: item.operation, path: item.path, content: item.content, source: "Git Pull")
                }
            }
            workspace?.flushEditorSession()
            if !binaryConflictPaths.isEmpty {
                let preview = binaryConflictPaths.prefix(3).joined(separator: ", ")
                let extra = binaryConflictPaths.count > 3 ? " (+\(binaryConflictPaths.count - 3))" : ""
                let detail = L10n.tr(
                    "Xung đột file nhị phân/lớn không thể trộn trong khung duyệt văn bản: \(preview)\(extra). Hãy sao lưu hoặc xóa file cục bộ rồi Pull lại.",
                    "Binary/large file conflict cannot be staged for text review: {0}{1}. Back up or remove the local file and pull again.", values: ["\(preview)", "\(extra)"])
                throw NSError(domain: "GitService", code: -1005, userInfo: [
                    NSLocalizedDescriptionKey: detail
                ])
            }
            throw ProjectAgentFailure.conflict(preflight.conflicts[0].path)
        }

        // Record bounded local timeline snapshots before overwriting existing files
        for update in preflight.updates {
            if let existingText = TextFileTransaction.readSnapshot(at: update.destination, maxBytes: 512 * 1024) {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: update.destination, content: existingText, label: "Before Git Pull")
            }
        }

        let updatesToApply = preflight.updates
        let updatedCount = try await Task.detached(priority: .userInitiated) {
            var written = 0
            for update in updatesToApply {
                try Task.checkCancellation()
                guard !GitSecretScanHelper.hasSymlinkInRelativeChain(update.relativePath, under: workspaceRoot) else {
                    throw ProjectAgentFailure.invalidPath(update.relativePath)
                }
                try GitService.streamCopyAtomicallyBounded(
                    from: update.source,
                    to: update.destination,
                    maxBytes: GitService.maxPulledFileBytes
                )
                written += 1
            }
            return written
        }.value

        return (updatedCount, preflight.archivePaths)
    }

    func sanitizeExtractedCloneRoot(_ extractedRoot: URL, inside extractTemp: URL) throws {
        let fm = FileManager.default
        var rootStat = Darwin.stat()
        guard Darwin.lstat(extractedRoot.path, &rootStat) == 0 else {
            throw ProjectAgentFailure.invalidPath(extractedRoot.lastPathComponent)
        }
        let rootType = UInt32(rootStat.st_mode) & UInt32(S_IFMT)
        guard rootType == UInt32(S_IFDIR) else {
            throw ProjectAgentFailure.invalidPath(extractedRoot.lastPathComponent)
        }
        let tempCanon = WorkspaceManager.canonicalPath(extractTemp)
        let tempPrefix = tempCanon == "/" ? "/" : tempCanon + "/"
        let rootCanon = WorkspaceManager.canonicalPath(extractedRoot)
        guard rootCanon == tempCanon || rootCanon.hasPrefix(tempPrefix) else {
            throw ProjectAgentFailure.invalidPath(extractedRoot.lastPathComponent)
        }
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: extractedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw ProjectAgentFailure.invalidPath(extractedRoot.lastPathComponent)
        }
        let legacyMetaNames: Set<String> = [".3012git.json", ".3012baseline.json", ".3012deleted.json"]
        var itemsToRemove: [URL] = []
        for case let itemURL as URL in enumerator {
            var st = Darwin.stat()
            guard Darwin.lstat(itemURL.path, &st) == 0 else {
                throw ProjectAgentFailure.invalidPath(itemURL.lastPathComponent)
            }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) {
                itemsToRemove.append(itemURL)
                continue
            }
            guard fileType == UInt32(S_IFREG) || fileType == UInt32(S_IFDIR) else {
                throw ProjectAgentFailure.invalidPath(itemURL.lastPathComponent)
            }
            let itemCanon = WorkspaceManager.canonicalPath(itemURL)
            guard itemCanon.hasPrefix(rootPrefix) else {
                throw ProjectAgentFailure.invalidPath(itemURL.lastPathComponent)
            }
            if legacyMetaNames.contains(itemURL.lastPathComponent) {
                if fileType == UInt32(S_IFDIR) {
                    enumerator.skipDescendants()
                }
                itemsToRemove.append(itemURL)
            }
        }
        for removeURL in itemsToRemove {
            try fm.removeItem(at: removeURL)
        }
    }
}
