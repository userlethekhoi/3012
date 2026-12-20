import CryptoKit
import Darwin
import Foundation
import SwiftUI

extension WorkspaceManager {
    // MARK: - VS Code Working-Tree Diff Baseline & Status Decoration Engine
    nonisolated public static func metaDirectory(for root: URL) -> URL {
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

    typealias DiffState = (base: [String: String], ghosts: [String: String])

    // One writer for initial/reset metadata. The worker never calls back into the main actor.
    final class BaselineLoad: @unchecked Sendable {
        private static let queue = DispatchQueue(label: "3012.workspace.baseline", qos: .userInitiated)
        private let done = DispatchGroup()
        private var result: DiffState = ([:], [:])
        private let lock = NSLock()
        private var cancelled = false
        private let reset: Bool

        init(root: URL, reset: Bool = false, custom: [String: String]? = nil) {
            self.reset = reset
            done.enter()
            Self.queue.async { [self] in
                defer { done.leave() }
                if shouldStop() { return }
                result = WorkspaceManager.readBaseline(root: root, reset: reset, custom: custom, stop: shouldStop)
            }
        }

        func cancel() {
            lock.lock()
            // Explicit baseline resets must finish even if the user changes projects.
            if !reset { cancelled = true }
            lock.unlock()
        }

        private func shouldStop() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func ready() async {
            await withCheckedContinuation { continuation in
                done.notify(queue: .global(qos: .userInitiated)) { continuation.resume() }
            }
        }

        func value() -> DiffState {
            // Only an immediate synchronous write racing the initial read needs to wait.
            done.wait()
            return result
        }
    }

    func prepareBaselineForMutation() {
        guard let load = baselineLoad else { return }
        let state = load.value()
        baselineSnapshots = state.base
        deletedGhostContents = state.ghosts
        baselineLoad = nil
    }

    func loadOrInitializeBaseline(at root: URL) {
        saveTickets.removeAll()
        projectEpoch &+= 1
        folderRequest &+= 1
        isPreparingFolder = false
        treeTask?.cancel()
        statusTask?.cancel()
        searchTask?.cancel()
        baselineLoad?.cancel()
        pendingEntry = false
        fileTree = []
        fileStatuses = [:]
        baselineSnapshots = [:]
        deletedGhostContents = [:]
        searchResults = []
        isSearchingFiles = false
        baselineLoad = BaselineLoad(root: root)
    }

    nonisolated private static func readBaseline(root: URL, reset: Bool, custom: [String: String]?,
                                                stop: () -> Bool) -> DiffState {
        var deletedGhostContents: [String: String] = [:]
        let metaDir = metaDirectory(for: root)
        let newBaselineURL = metaDir.appendingPathComponent("baseline.json")
        let newGhostURL = metaDir.appendingPathComponent("deleted.json")
        let legacyGhostURL = root.appendingPathComponent(".3012deleted.json")

        if !reset, let ghostData = (try? Data(contentsOf: newGhostURL))
            ?? Self.readBoundedExternalFileData(at: legacyGhostURL, maxBytes: 8 * 1024 * 1024).data,
           let decodedGhosts = try? JSONDecoder().decode([String: String].self, from: ghostData) {
            var filteredGhosts: [String: String] = [:]
            for (rawKey, value) in decodedGhosts {
                if stop() { return ([:], [:]) }
                guard !rawKey.hasPrefix("/"),
                      !rawKey.contains("\0"),
                      let safeKey = sanitizedSafeRelativePath(rawKey),
                      tracksStatus(for: safeKey) else { continue }
                filteredGhosts[safeKey] = value
            }
            deletedGhostContents = filteredGhosts
        }

        let legacyBaselineURL = root.appendingPathComponent(".3012baseline.json")

        if !reset, let data = (try? Data(contentsOf: newBaselineURL))
            ?? Self.readBoundedExternalFileData(at: legacyBaselineURL, maxBytes: 8 * 1024 * 1024).data,
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            var filteredBaseline: [String: String] = [:]
            for (rawKey, value) in decoded {
                if stop() { return ([:], [:]) }
                guard !rawKey.hasPrefix("/"),
                      !rawKey.contains("\0"),
                      let safeKey = sanitizedSafeRelativePath(rawKey),
                      tracksStatus(for: safeKey) else { continue }
                filteredBaseline[safeKey] = value
            }
            return (filteredBaseline, deletedGhostContents)
        }

        var base = custom?.filter { tracksStatus(for: $0.key) } ?? [:]
        if custom == nil {
            visitDiskTextFiles(at: root, stop: stop) { base[$0] = $1 }
        }
        guard !stop() else { return ([:], [:]) }
        if let data = try? JSONEncoder().encode(base), !stop() {
            try? data.write(to: newBaselineURL, options: .atomic)
        }
        if reset { try? FileManager.default.removeItem(at: newGhostURL) }
        return (base, deletedGhostContents)
    }

    public func resetDiffBaselineToCurrentDisk(with customSnapshot: [String: String]? = nil) {
        baselineLoad?.cancel()
        baselineLoad = BaselineLoad(root: rootURL, reset: true, custom: customSnapshot)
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

    nonisolated static func snapshotCurrentDiskTextFiles(at root: URL) -> [String: String] {
        var map: [String: String] = [:]
        visitDiskTextFiles(at: root) { map[$0] = $1 }
        return map
    }

    nonisolated private static func visitDiskTextFiles(at root: URL, stop: () -> Bool = { Task.isCancelled }, visit: (String, String) -> Void) {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else { return }

        let ignoredNames = Self.ignoredStatusNames
        let rootPath = canonicalPath(root)
        let rootPrefix = rootPath == "/" ? "/" : rootPath + "/"
        for case let fileURL as URL in enumerator {
            if stop() { return }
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
                  st.st_size < 512_000 else { continue }
            autoreleasepool {
                guard let text = TextFileTransaction.readSnapshot(at: fileURL) else { return }
                let path = canonicalPath(fileURL)
                guard path.hasPrefix(rootPrefix) else { return }
                let rel = String(path.dropFirst(rootPrefix.count))
                if !rel.isEmpty { visit(rel, text) }
            }
        }
    }

    func updateSingleFileStatus(for url: URL, liveContent: String) {
        guard baselineLoad == nil else { return }
        let rel = relativePath(for: url)
        let status = WorkspaceFileDiffStatus.classify(
            baselineContent: baselineSnapshots[rel],
            currentContent: liveContent
        )
        if statusTask != nil { statusEdits[rel] = status }
        if (fileStatuses[rel] ?? .unchanged) != status {
            if status == .unchanged {
                fileStatuses.removeValue(forKey: rel)
            } else {
                fileStatuses[rel] = status
            }
        }
    }

    public func recomputeAllFileStatuses() {
        guard treeTask == nil, baselineLoad == nil else { return }
        statusTask?.cancel()
        let root = rootURL
        let base = baselineSnapshots
        let ghosts = deletedGhostContents
        statusEdits.removeAll()
        var open: [String: String] = [:]
        for tab in openTabs where !tab.isReadOnlyLargeFile {
            if let rel = relativePathIfInsideRoot(tab.fileURL), open[rel] == nil { open[rel] = tab.content }
        }
        let buffers = open
        statusTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) {
                Self.diskStatuses(rootURL: root, baselineSnapshots: base, deletedGhostContents: ghosts, buffers: buffers)
            }
            var updated = await withTaskCancellationHandler(operation: {
                await worker.value
            }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled, self.rootURL == root else { return }
            // Replay edits made while the worker was comparing the snapshot.
            for (rel, status) in self.statusEdits {
                updated[rel] = status == .unchanged ? nil : status
            }
            self.statusEdits.removeAll()
            if self.fileStatuses != updated { self.fileStatuses = updated }
            self.statusTask = nil
        }
    }

    nonisolated static func diskStatuses(rootURL: URL, baselineSnapshots: [String: String],
                                         deletedGhostContents: [String: String], buffers: [String: String]) -> [String: WorkspaceFileDiffStatus] {
        var updated: [String: WorkspaceFileDiffStatus] = [:]
        // Keep only paths between iterations. A second full snapshot can exhaust memory.
        var deletedPaths = Set(baselineSnapshots.keys).union(deletedGhostContents.keys)
        visitDiskTextFiles(at: rootURL) { rel, diskContent in
            deletedPaths.remove(rel)
            let status = WorkspaceFileDiffStatus.classify(
                baselineContent: baselineSnapshots[rel],
                currentContent: buffers[rel] ?? diskContent
            )
            if status != .unchanged {
                updated[rel] = status
            }
        }

        let fm = FileManager.default
        for delRel in deletedPaths {
            if Task.isCancelled { return [:] }
            let diskExists = fm.fileExists(atPath: rootURL.appendingPathComponent(delRel).path)
            if !diskExists || deletedGhostContents[delRel] != nil {
                updated[delRel] = .deleted
            }
        }

        return updated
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

    typealias SearchHit = (url: URL, line: Int, preview: String)
    typealias SearchBuffer = (url: URL, text: String, readOnly: Bool)

    public func performWorkspaceSearch(_ query: String, caseSensitive: Bool = false) {
        searchTask?.cancel()
        searchResults = []
        isSearchingFiles = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard isSearchingFiles else { searchTask = nil; return }
        searchTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
            guard let self else { return }
            let hits = await self.searchFiles(query, caseSensitive: caseSensitive)
            guard !Task.isCancelled else { return }
            self.searchResults = hits
            self.isSearchingFiles = false
            self.searchTask = nil
        }
    }

    func searchFiles(_ query: String, caseSensitive: Bool = false) async -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, await waitForTree() else { return [] }
        let root = rootURL
        let epoch = projectEpoch
        let files = flattenFiles(in: fileTree)
        let buffers: [SearchBuffer] = openTabs.map { ($0.fileURL, $0.content, $0.isReadOnlyLargeFile) }
        let worker = Task.detached(priority: .userInitiated) {
            Self.scanMatches(root: root, files: files, buffers: buffers, query: trimmed, caseSensitive: caseSensitive, replace: false)
        }
        let result = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        return !Task.isCancelled && projectEpoch == epoch ? result.hits : []
    }

    nonisolated static func scanMatches(root: URL, files: [URL], buffers: [SearchBuffer], query: String,
                                        caseSensitive: Bool, replace: Bool) -> (hits: [SearchHit], matches: [URL: Data]) {
        let base = canonicalPath(root)
        let prefix = base == "/" ? "/" : base + "/"
        let open = Dictionary(buffers.map { (canonicalPath($0.url), $0) }, uniquingKeysWith: { first, _ in first })
        var hits = [SearchHit]()
        var matches = [URL: Data]()
        for url in files {
            if Task.isCancelled { break }
            guard !isArchiveOrBinaryExtension(url.pathExtension.lowercased()), !isSymbolicLinkViaLstat(url.path) else { continue }
            let path = canonicalPath(url)
            guard path.hasPrefix(prefix) else { continue }
            let rel = String(path.dropFirst(prefix.count))
            guard !AgentContextSecretGuard.isSensitivePath(url.path), !AgentContextSecretGuard.isSensitivePath(path),
                  !AgentContextSecretGuard.isSensitivePath(rel), !hasSymlinkInRelativeChain(rel, under: root),
                  open[path]?.readOnly != true else { continue }
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
            guard vals?.isSymbolicLink != true, (vals?.fileSize ?? 0) <= maxEditableFileBytes,
                  let content = open[path]?.text ?? readTextWithEncodingFallback(from: url) else { continue }
            if replace {
                if content.utf8.count <= maxEditableFileBytes,
                   content.range(of: query, options: caseSensitive ? [] : [.caseInsensitive]) != nil {
                    matches[url] = Data(SHA256.hash(data: Data(content.utf8)))
                }
                continue
            }
            // Skip line enumeration entirely for negative matches in large files.
            guard caseSensitive ? content.contains(query) : content.localizedCaseInsensitiveContains(query) else { continue }
            var number = 0
            content.enumerateLines { line, stop in
                number += 1
                if caseSensitive ? line.contains(query) : line.localizedCaseInsensitiveContains(query) {
                    hits.append((url, number, line.trimmingCharacters(in: .whitespaces)))
                }
                stop = hits.count >= 150 || Task.isCancelled
            }
            if hits.count >= 150 { break }
        }
        return (hits, matches)
    }

    @discardableResult
    public func performWorkspaceReplace(query: String, replacement: String, caseSensitive: Bool = false) async -> (filesUpdated: Int, replacements: Int) {
        guard !isApplyingAgentCheckpoint, !isReplacingFiles else { return (0, 0) }
        isReplacingFiles = true
        defer { isReplacingFiles = false }
        guard await waitForTree() else { return (0, 0) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (0, 0) }
        var filesUpdated = 0
        var totalReplacements = 0
        let compareOpts: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        let epoch = projectEpoch
        let root = rootURL
        let files = flattenFiles(in: fileTree)
        let buffers: [SearchBuffer] = openTabs.map { ($0.fileURL, $0.content, $0.isReadOnlyLargeFile || $0.requiresDiskReview) }
        let worker = Task.detached(priority: .userInitiated) {
            Self.scanMatches(root: root, files: files, buffers: buffers, query: trimmed, caseSensitive: caseSensitive, replace: true)
        }
        let result = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        guard epoch == projectEpoch, !Task.isCancelled, !isApplyingAgentCheckpoint else { return (0, 0) }
        for fileURL in files where result.matches[fileURL] != nil {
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
            guard original.utf8.count <= Self.maxEditableFileBytes,
                  Data(SHA256.hash(data: Data(original.utf8))) == result.matches[fileURL] else { continue }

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
                saveTickets[tabID] = nil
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
            if searchQuery == query { performWorkspaceSearch(query, caseSensitive: caseSensitive) }
            statusBannerMessage = "Đã thay thế \(totalReplacements) vị trí trong \(filesUpdated) file."
        }
        return (filesUpdated, totalReplacements)
    }
}
