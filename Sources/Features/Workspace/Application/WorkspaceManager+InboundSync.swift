import CryptoKit
import Darwin
import Foundation
import SwiftUI

extension WorkspaceManager {
    // MARK: - Two-Way PC Sync Inbound Operations (Zero Echo)
    public static func isSafeRelativeSyncPath(_ rel: String) -> Bool {
        guard AgentFilePatchEngine.isSafeRelativePath(rel),
              !ProjectFileAccess.hasProtectedSegment(rel) else {
            return false
        }
        let trimmed = rel.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { return false }
        let parts = trimmed.split(separator: "/").map(String.init)
        return !parts.contains("..") && !parts.contains(".") && !trimmed.contains("\\")
    }

    private func isSafeRelativeSyncPath(_ rel: String) -> Bool {
        Self.isSafeRelativeSyncPath(rel) && (try? ProjectFileAccess.target(rel, root: rootURL)) != nil
    }

    public func collectAllSyncableTextFiles(maxFileBytes: Int = 512_000) async -> [String: String] {
        let root = rootURL
        let epoch = projectEpoch
        let worker = Task.detached(priority: .utility) { Self.snapshotCurrentDiskTextFiles(at: root) }
        var result = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        guard !Task.isCancelled, projectEpoch == epoch else { return [:] }
        for tab in openTabs {
            guard !tab.isReadOnlyLargeFile else { continue }
            let rel = relativePath(for: tab.fileURL)
            guard !rel.isEmpty, !isArchiveOrBinaryExtension(tab.fileURL.pathExtension.lowercased()) else { continue }
            if tab.content.utf8.count < maxFileBytes {
                result[rel] = tab.content
            }
        }
        return result
    }

    public func applyRemoteUpsert(relativePath rel: String, content: String, recordConflictTimeline: Bool = true) {
        if !applyingReviewedSync {
            stageSyncReview(operation: .upsert, path: rel, content: content)
            return
        }
        prepareBaselineForMutation()
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteUpsert(relativePath: rel, content: content, recordConflictTimeline: recordConflictTimeline) }
            return
        }
        guard isSafeRelativeSyncPath(rel) else { return }
        let targetURL = rootURL.appendingPathComponent(rel)
        let targetCanon = Self.canonicalPath(targetURL)
        let prevSuppression = suppressOutboundSyncEvents
        suppressOutboundSyncEvents = true
        defer { suppressOutboundSyncEvents = prevSuppression }

        if recordConflictTimeline {
            if let openIdx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }),
               openTabs[openIdx].isDirty,
               openTabs[openIdx].content != content {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: openTabs[openIdx].content, label: "PC Sync Conflict Backup")
            } else if let diskPrev = readTextWithEncodingFallback(from: targetURL), diskPrev != content {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: diskPrev, label: "PC Sync Before")
            }
        }

        do {
            try syncFileChangeBackToExternalMirror(localFileURL: targetURL, content: content)
            try TextFileTransaction.write(content, to: targetURL)
        } catch {
            reportSaveError(error, at: targetURL)
            return
        }
        deletedGhostContents.removeValue(forKey: rel)

        if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
            let clampedLoc = min(openTabs[idx].selectedRangeLocation, (content as NSString).length)
            pendingAutoSaves[openTabs[idx].id]?.cancel()
            pendingAutoSaves[openTabs[idx].id] = nil
            saveTickets[openTabs[idx].id] = nil
            openTabs[idx].content = content
            openTabs[idx].savedContent = content
            openTabs[idx].isRecoveredDraft = false
            openTabs[idx].requiresDiskReview = false
            openTabs[idx].selectedRangeLocation = clampedLoc
            openTabs[idx].selectedRangeLength = 0
        }

        reloadTree()
        onFileSavedOrChanged?()
    }

    public func applyRemoteDelete(relativePath rel: String) {
        if !applyingReviewedSync {
            stageSyncReview(operation: .delete, path: rel)
            return
        }
        prepareBaselineForMutation()
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteDelete(relativePath: rel) }
            return
        }
        guard isSafeRelativeSyncPath(rel) else { return }
        let targetURL = rootURL.appendingPathComponent(rel)
        guard FileManager.default.fileExists(atPath: targetURL.path) else { return }
        let prevSuppression = suppressOutboundSyncEvents
        suppressOutboundSyncEvents = true
        defer { suppressOutboundSyncEvents = prevSuppression }
        deleteItem(at: targetURL)
    }

    public func applyRemoteRename(oldRelativePath: String, newRelativePath: String) {
        if !applyingReviewedSync {
            stageSyncReview(operation: .rename, path: oldRelativePath, newPath: newRelativePath)
            return
        }
        prepareBaselineForMutation()
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteRename(oldRelativePath: oldRelativePath, newRelativePath: newRelativePath) }
            return
        }
        guard isSafeRelativeSyncPath(oldRelativePath), isSafeRelativeSyncPath(newRelativePath) else { return }
        let srcURL = rootURL.appendingPathComponent(oldRelativePath)
        let dstURL = rootURL.appendingPathComponent(newRelativePath)
        guard FileManager.default.fileExists(atPath: srcURL.path) else { return }
        let prevSuppression = suppressOutboundSyncEvents
        suppressOutboundSyncEvents = true
        defer { suppressOutboundSyncEvents = prevSuppression }
        guard saveAllTabs() else { return }

        try? FileManager.default.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if Self.canonicalPath(srcURL.deletingLastPathComponent()) == Self.canonicalPath(dstURL.deletingLastPathComponent()) {
            renameItem(at: srcURL, to: dstURL.lastPathComponent)
        } else {
            let isDir = (try? srcURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let oldCanon = Self.canonicalPath(srcURL)
            let oldPrefix = oldCanon == "/" ? "/" : (oldCanon + "/")
            let oldTabCanons = openTabs.map { Self.canonicalPath($0.fileURL) }
            let oldClosedTabCanons = recentlyClosedTabs.map { Self.canonicalPath($0.fileURL) }
            do {
                let dstCanon = Self.canonicalPath(dstURL)
                if oldCanon == dstCanon { return }
                try TextFileTransaction.moveWithoutReplacing(from: srcURL, to: dstURL)
                let finalDstCanon = Self.canonicalPath(dstURL)
                rebaseFileProviderLinks(from: srcURL, to: dstURL)
                if isDir {
                    let oldBasePrefix = oldRelativePath + "/"
                    let baseKeys = baselineSnapshots.keys.filter { $0 == oldRelativePath || $0.hasPrefix(oldBasePrefix) }
                    for k in baseKeys {
                        if let val = baselineSnapshots.removeValue(forKey: k) {
                            let suffix = String(k.dropFirst(oldRelativePath.count))
                            baselineSnapshots[newRelativePath + suffix] = val
                        }
                    }
                    if !baseKeys.isEmpty { saveBaselineMeta() }

                    let ghostKeys = deletedGhostContents.keys.filter { $0 == oldRelativePath || $0.hasPrefix(oldBasePrefix) }
                    for k in ghostKeys {
                        if let val = deletedGhostContents.removeValue(forKey: k) {
                            let suffix = String(k.dropFirst(oldRelativePath.count))
                            deletedGhostContents[newRelativePath + suffix] = val
                        }
                    }
                    if !ghostKeys.isEmpty { saveDeletedGhostsMeta() }

                    let matchingExternalKeys = externalSingleFileURLs.keys.filter {
                        let keyCanon = Self.canonicalPath(URL(fileURLWithPath: $0))
                        return $0 == oldCanon || $0.hasPrefix(oldPrefix) || keyCanon == oldCanon || keyCanon.hasPrefix(oldPrefix)
                    }
                    for k in matchingExternalKeys {
                        if let entry = externalSingleFileURLs.removeValue(forKey: k) {
                            let baseKey = (k == oldCanon || k.hasPrefix(oldPrefix)) ? k : Self.canonicalPath(URL(fileURLWithPath: k))
                            let tail = String(baseKey.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            let newKey = tail.isEmpty ? finalDstCanon : Self.canonicalPath(dstURL.appendingPathComponent(tail))
                            externalSingleFileURLs[newKey] = entry
                        }
                    }

                    for idx in openTabs.indices {
                        let tPath = oldTabCanons[idx]
                        if tPath == oldCanon || tPath.hasPrefix(oldPrefix) {
                            let tail = String(tPath.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            let newTabURL = tail.isEmpty ? dstURL : dstURL.appendingPathComponent(tail)
                            let oldTab = openTabs[idx]
                            var updated = OpenTab(
                                fileURL: newTabURL,
                                content: oldTab.content,
                                languageOverride: oldTab.languageOverride,
                                isPinned: oldTab.isPinned
                            )
                            updated.savedContent = oldTab.savedContent
                            updated.selectedRangeLocation = oldTab.selectedRangeLocation
                            updated.selectedRangeLength = oldTab.selectedRangeLength
                            updated.isReadOnlyLargeFile = oldTab.isReadOnlyLargeFile
                            updated.isRecoveredDraft = oldTab.isRecoveredDraft
                            updated.recoveryDiskBaseline = oldTab.recoveryDiskBaseline
                            updated.requiresDiskReview = oldTab.requiresDiskReview
                            openTabs[idx] = updated
                            if activeTabID == oldTab.id { activeTabID = updated.id }
                        }
                    }
                    for idx in recentlyClosedTabs.indices {
                        let rPath = oldClosedTabCanons[idx]
                        if rPath == oldCanon || rPath.hasPrefix(oldPrefix) {
                            let tail = String(rPath.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            let newRecURL = tail.isEmpty ? dstURL : dstURL.appendingPathComponent(tail)
                            let oldRec = recentlyClosedTabs[idx]
                            recentlyClosedTabs[idx] = ClosedTabRecord(
                                fileURL: newRecURL,
                                content: oldRec.content,
                                languageOverride: oldRec.languageOverride,
                                isPinned: oldRec.isPinned,
                                selectedRangeLocation: oldRec.selectedRangeLocation,
                                isReadOnlyLargeFile: oldRec.isReadOnlyLargeFile
                            )
                        }
                    }
                } else {
                    if let baseVal = baselineSnapshots.removeValue(forKey: oldRelativePath) {
                        baselineSnapshots[newRelativePath] = baseVal
                        saveBaselineMeta()
                    }
                    if let ghostVal = deletedGhostContents.removeValue(forKey: oldRelativePath) {
                        deletedGhostContents[newRelativePath] = ghostVal
                        saveDeletedGhostsMeta()
                    }
                    if let entry = externalSingleFileURLs.removeValue(forKey: oldCanon) {
                        externalSingleFileURLs[finalDstCanon] = entry
                    }
                    if let oldIdx = openTabs.indices.first(where: { oldTabCanons[$0] == oldCanon }) {
                        let oldTab = openTabs[oldIdx]
                        var updated = OpenTab(
                            fileURL: dstURL,
                            content: oldTab.content,
                            languageOverride: oldTab.languageOverride,
                            isPinned: oldTab.isPinned
                        )
                        updated.savedContent = oldTab.savedContent
                        updated.selectedRangeLocation = oldTab.selectedRangeLocation
                        updated.selectedRangeLength = oldTab.selectedRangeLength
                        updated.isReadOnlyLargeFile = oldTab.isReadOnlyLargeFile
                        updated.isRecoveredDraft = oldTab.isRecoveredDraft
                        updated.recoveryDiskBaseline = oldTab.recoveryDiskBaseline
                        updated.requiresDiskReview = oldTab.requiresDiskReview
                        openTabs[oldIdx] = updated
                        if activeTabID == oldTab.id { activeTabID = updated.id }
                    }
                    for idx in recentlyClosedTabs.indices where oldClosedTabCanons[idx] == oldCanon {
                        let oldRec = recentlyClosedTabs[idx]
                        recentlyClosedTabs[idx] = ClosedTabRecord(
                            fileURL: dstURL,
                            content: oldRec.content,
                            languageOverride: oldRec.languageOverride,
                            isPinned: oldRec.isPinned,
                            selectedRangeLocation: oldRec.selectedRangeLocation,
                            isReadOnlyLargeFile: oldRec.isReadOnlyLargeFile
                        )
                    }
                }
                reloadTree()
                onFileSavedOrChanged?()
            } catch { reportSaveError(error, at: srcURL) }
        }
    }

    public func applyRemoteCreateDirectory(relativePath rel: String) {
        if !applyingReviewedSync {
            stageSyncReview(operation: .mkdir, path: rel)
            return
        }
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteCreateDirectory(relativePath: rel) }
            return
        }
        guard isSafeRelativeSyncPath(rel) else { return }
        let dirURL = rootURL.appendingPathComponent(rel, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        reloadTree()
    }

    public func applyRemoteFullSnapshot(_ files: [String: String]) {
        if !applyingReviewedSync {
            for path in files.keys.sorted() {
                stageSyncReview(operation: .upsert, path: path, content: files[path])
            }
            _ = flushEditorSession()
            return
        }
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteFullSnapshot(files) }
            return
        }
        let prevSuppression = suppressOutboundSyncEvents
        suppressOutboundSyncEvents = true
        defer { suppressOutboundSyncEvents = prevSuppression }

        for (rel, content) in files {
            guard isSafeRelativeSyncPath(rel) else { continue }
            let targetURL = rootURL.appendingPathComponent(rel)
            let targetCanon = Self.canonicalPath(targetURL)
            if let existing = openTabs.first(where: { Self.canonicalPath($0.fileURL) == targetCanon })?.content
                ?? readTextWithEncodingFallback(from: targetURL),
               existing != content {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: existing, label: "PC Sync Pull")
            }
            do {
                try syncFileChangeBackToExternalMirror(localFileURL: targetURL, content: content)
                try TextFileTransaction.write(content, to: targetURL)
            } catch {
                reportSaveError(error, at: targetURL)
                continue
            }
            if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
                let clampedLoc = min(openTabs[idx].selectedRangeLocation, (content as NSString).length)
                pendingAutoSaves[openTabs[idx].id]?.cancel()
                pendingAutoSaves[openTabs[idx].id] = nil
                saveTickets[openTabs[idx].id] = nil
                openTabs[idx].content = content
                openTabs[idx].savedContent = content
                openTabs[idx].selectedRangeLocation = clampedLoc
                openTabs[idx].selectedRangeLength = 0
            }
        }
        reloadTree()
        onFileSavedOrChanged?()
    }
}
