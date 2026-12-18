import CryptoKit
import Darwin
import Foundation
import SwiftUI

extension WorkspaceManager {
    // MARK: - VS Code Working-Tree Diff Baseline & Status Decoration Engine
    public static func metaDirectory(for root: URL) -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let canonical = canonicalPath(root)
        let digest = SHA256.hash(data: Data(canonical.utf8))
        let safeKey = digest.map { String(format: "%02x", $0) }.joined()
        let dir = appSupport
            .appendingPathComponent("3012WorkspaceMeta", isDirectory: true)
            .appendingPathComponent(safeKey, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            // Migrate legacy suffix(64) base64 folder if present
            let rawLegacy = root.standardizedFileURL.path.data(using: .utf8)?
                .base64EncodedString()
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "") ?? ""
            let legacyKey = String(rawLegacy.suffix(64))
            if !legacyKey.isEmpty {
                let legacyDir = appSupport
                    .appendingPathComponent("3012WorkspaceMeta", isDirectory: true)
                    .appendingPathComponent(legacyKey, isDirectory: true)
                if FileManager.default.fileExists(atPath: legacyDir.path) {
                    try? FileManager.default.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? FileManager.default.copyItem(at: legacyDir, to: dir)
                }
            }
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func workspaceMetaDirectory(for root: URL) -> URL {
        Self.metaDirectory(for: root)
    }

    private var baselineMetaURL: URL {
        workspaceMetaDirectory(for: rootURL).appendingPathComponent("baseline.json")
    }

    private var deletedGhostsMetaURL: URL {
        workspaceMetaDirectory(for: rootURL).appendingPathComponent("deleted.json")
    }

    func loadOrInitializeBaseline(at root: URL) {
        deletedGhostContents = [:]
        let metaDir = workspaceMetaDirectory(for: root)
        let newGhostURL = metaDir.appendingPathComponent("deleted.json")
        let legacyGhostURL = root.appendingPathComponent(".3012deleted.json")

        if let ghostData = (try? Data(contentsOf: newGhostURL))
            ?? Self.readBoundedExternalFileData(at: legacyGhostURL, maxBytes: 8 * 1024 * 1024).data,
           let decodedGhosts = try? JSONDecoder().decode([String: String].self, from: ghostData) {
            var filteredGhosts: [String: String] = [:]
            for (rawKey, value) in decodedGhosts {
                guard !rawKey.hasPrefix("/"),
                      !rawKey.contains("\0"),
                      let safeKey = sanitizedSafeRelativePath(rawKey),
                      tracksStatus(for: safeKey) else { continue }
                filteredGhosts[safeKey] = value
            }
            deletedGhostContents = filteredGhosts
        }

        let newBaselineURL = metaDir.appendingPathComponent("baseline.json")
        let legacyBaselineURL = root.appendingPathComponent(".3012baseline.json")

        if let data = (try? Data(contentsOf: newBaselineURL))
            ?? Self.readBoundedExternalFileData(at: legacyBaselineURL, maxBytes: 8 * 1024 * 1024).data,
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            var filteredBaseline: [String: String] = [:]
            for (rawKey, value) in decoded {
                guard !rawKey.hasPrefix("/"),
                      !rawKey.contains("\0"),
                      let safeKey = sanitizedSafeRelativePath(rawKey),
                      tracksStatus(for: safeKey) else { continue }
                filteredBaseline[safeKey] = value
            }
            baselineSnapshots = filteredBaseline
            return
        }

        // Seed initial clean baseline from existing files on disk
        baselineSnapshots = snapshotCurrentDiskTextFiles(at: root)
        saveBaselineMeta()
    }

    public func resetDiffBaselineToCurrentDisk(with customSnapshot: [String: String]? = nil) {
        baselineSnapshots = (customSnapshot ?? snapshotCurrentDiskTextFiles(at: rootURL)).filter { tracksStatus(for: $0.key) }
        deletedGhostContents.removeAll()
        saveBaselineMeta()
        saveDeletedGhostsMeta()
        reloadTree()
    }

    func saveBaselineMeta() {
        if let data = try? JSONEncoder().encode(baselineSnapshots) {
            try? data.write(to: baselineMetaURL, options: .atomic)
        }
    }

    func saveDeletedGhostsMeta() {
        if deletedGhostContents.isEmpty {
            try? FileManager.default.removeItem(at: deletedGhostsMetaURL)
        } else if let data = try? JSONEncoder().encode(deletedGhostContents) {
            try? data.write(to: deletedGhostsMetaURL, options: .atomic)
        }
    }

    func snapshotCurrentDiskTextFiles(at root: URL) -> [String: String] {
        var map: [String: String] = [:]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else { return map }

        let ignoredNames = Self.ignoredStatusNames
        let rootPrefix = canonicalPath(root)
        for case let fileURL as URL in enumerator {
            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) { continue }
            let isDir = fileType == UInt32(S_IFDIR)
            let name = fileURL.lastPathComponent
            if ignoredNames.contains(name) {
                if isDir { enumerator.skipDescendants() }
                continue
            }
            guard !isDir, fileType == UInt32(S_IFREG) else { continue }
            guard !isArchiveOrBinaryExtension(fileURL.pathExtension.lowercased()),
                  st.st_size < 512_000,
                  let text = TextFileTransaction.readSnapshot(at: fileURL) else { continue }
            var rel = canonicalPath(fileURL)
            if rel.hasPrefix(rootPrefix) {
                rel = String(rel.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            if !rel.isEmpty {
                map[rel] = text
            }
        }
        return map
    }

    func updateSingleFileStatus(for url: URL, liveContent: String) {
        let rel = relativePath(for: url)
        let status = WorkspaceFileDiffStatus.classify(
            baselineContent: baselineSnapshots[rel],
            currentContent: liveContent
        )
        if fileStatuses[rel] != status {
            if status == .unchanged {
                fileStatuses.removeValue(forKey: rel)
            } else {
                fileStatuses[rel] = status
            }
        }
    }

    public func recomputeAllFileStatuses() {
        var updated: [String: WorkspaceFileDiffStatus] = [:]
        let diskFiles = snapshotCurrentDiskTextFiles(at: rootURL)

        for (rel, diskContent) in diskFiles {
            let openContent = openTabs.first(where: { relativePath(for: $0.fileURL) == rel })?.content
            let status = WorkspaceFileDiffStatus.classify(
                baselineContent: baselineSnapshots[rel],
                currentContent: openContent ?? diskContent
            )
            if status != .unchanged {
                updated[rel] = status
            }
        }

        let deletedPaths = Set(deletedGhostContents.keys).union(
            baselineSnapshots.keys.filter { diskFiles[$0] == nil }
        )
        let fm = FileManager.default
        for delRel in deletedPaths where diskFiles[delRel] == nil {
            let diskExists = fm.fileExists(atPath: rootURL.appendingPathComponent(delRel).path)
            if !diskExists || deletedGhostContents[delRel] != nil {
                updated[delRel] = .deleted
            }
        }

        if fileStatuses != updated {
            fileStatuses = updated
        }
    }

    public func diffStatus(for url: URL, isDeletedGhost: Bool = false) -> WorkspaceFileDiffStatus {
        if isDeletedGhost { return .deleted }
        let rel = relativePath(for: url)
        return fileStatuses[rel] ?? .unchanged
    }

    public func folderDiffStatus(for node: FileNode) -> WorkspaceFileDiffStatus {
        guard node.isDirectory, let children = node.children else { return .unchanged }
        var highest: WorkspaceFileDiffStatus = .unchanged
        for child in children {
            let childStatus = child.isDirectory ? folderDiffStatus(for: child) : diffStatus(for: child.url, isDeletedGhost: child.isDeletedGhost)
            if childStatus.priorityRank > highest.priorityRank {
                highest = childStatus
            }
        }
        return highest
    }

    public func performWorkspaceSearch(_ query: String, caseSensitive: Bool = false) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            return
        }
        var hits: [(url: URL, line: Int, preview: String)] = []
        for fileURL in flattenFiles(in: fileTree) {
            let ext = fileURL.pathExtension.lowercased()
            guard !isArchiveOrBinaryExtension(ext) else { continue }
            guard !Self.isSymbolicLinkViaLstat(fileURL.path) else { continue }
            let fileCanon = canonicalPath(fileURL)
            let fileRel = relativePathIfInsideRoot(fileURL) ?? fileURL.lastPathComponent
            if AgentContextSecretGuard.isSensitivePath(fileURL.path)
                || AgentContextSecretGuard.isSensitivePath(fileCanon)
                || AgentContextSecretGuard.isSensitivePath(fileRel) {
                continue
            }
            let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
            if vals?.isSymbolicLink == true { continue }
            if let fileSize = vals?.fileSize, fileSize > Self.maxEditableFileBytes { continue }
            let openTab = openTabs.first(where: { Self.canonicalPath($0.fileURL) == fileCanon })
            if openTab?.isReadOnlyLargeFile == true { continue }
            let bufferContent = openTab?.content
            guard let content = bufferContent ?? readTextWithEncodingFallback(from: fileURL) else { continue }
            let normalized = content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let lines = normalized.components(separatedBy: "\n")
            for (idx, lineText) in lines.enumerated() {
                let matched = caseSensitive
                    ? lineText.contains(trimmed)
                    : lineText.localizedCaseInsensitiveContains(trimmed)
                if matched {
                    hits.append((fileURL, idx + 1, lineText.trimmingCharacters(in: .whitespaces)))
                    if hits.count >= 150 { break }
                }
            }
            if hits.count >= 150 { break }
        }
        searchResults = hits
    }

    @discardableResult
    public func performWorkspaceReplace(query: String, replacement: String, caseSensitive: Bool = false) -> (filesUpdated: Int, replacements: Int) {
        guard !isApplyingAgentCheckpoint else { return (0, 0) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (0, 0) }
        var filesUpdated = 0
        var totalReplacements = 0
        let compareOpts: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        for fileURL in flattenFiles(in: fileTree) {
            let ext = fileURL.pathExtension.lowercased()
            guard !isArchiveOrBinaryExtension(ext) else { continue }
            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                  st.st_size <= Int64(Self.maxEditableFileBytes) else {
                continue
            }
            let fileCanon = canonicalPath(fileURL)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let relCheck = relativePathIfInsideRoot(fileURL)
            if let relCheck,
               Self.hasSymlinkInRelativeChain(relCheck, under: rootURL) {
                continue
            }
            if AgentContextSecretGuard.isSensitivePath(fileURL.path)
                || AgentContextSecretGuard.isSensitivePath(fileCanon)
                || (relCheck.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false) {
                continue
            }
            let openIdx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == fileCanon })
            if let openIdx, openTabs[openIdx].isReadOnlyLargeFile || openTabs[openIdx].requiresDiskReview {
                continue
            }
            guard let original = openIdx.map({ openTabs[$0].content }) ?? readTextWithEncodingFallback(from: fileURL) else { continue }
            guard original.utf8.count <= Self.maxEditableFileBytes else { continue }

            var countInFile = 0
            var searchStart = original.startIndex
            while let foundRange = original.range(of: trimmed, options: compareOpts, range: searchStart..<original.endIndex) {
                countInFile += 1
                searchStart = foundRange.upperBound
            }
            guard countInFile > 0 else { continue }

            let updatedText = original.replacingOccurrences(of: trimmed, with: replacement, options: compareOpts)
            guard updatedText.utf8.count <= Self.maxEditableFileBytes else { continue }

            if let openIdx {
                let tabID = openTabs[openIdx].id
                pendingAutoSaves[tabID]?.cancel()
                pendingAutoSaves[tabID] = nil
            }

            FileTimelineAndArchiveService.shared.recordSnapshot(for: fileURL, content: original, label: "Find & Replace")
            do {
                try syncFileChangeBackToExternalMirror(localFileURL: fileURL, content: updatedText)
                try TextFileTransaction.write(updatedText, to: fileURL)
            } catch {
                reportSaveError(error, at: fileURL)
                continue
            }

            if let openIdx {
                openTabs[openIdx].content = updatedText
                openTabs[openIdx].savedContent = updatedText
                openTabs[openIdx].isRecoveredDraft = false
                openTabs[openIdx].requiresDiskReview = false
                onAnyTabSavedWithURL?(fileURL, updatedText)
            }

            let rel = relativePath(for: fileURL)
            if !suppressOutboundSyncEvents && !rel.isEmpty {
                onWorkspaceMutation?(.upsertFile(relativePath: rel, content: updatedText))
            }
            filesUpdated += 1
            totalReplacements += countInFile
        }

        if filesUpdated > 0 {
            recomputeAllFileStatuses()
            onFileSavedOrChanged?()
            performWorkspaceSearch(query, caseSensitive: caseSensitive)
            statusBannerMessage = "Đã thay thế \(totalReplacements) vị trí trong \(filesUpdated) file."
        }
        return (filesUpdated, totalReplacements)
    }
}
