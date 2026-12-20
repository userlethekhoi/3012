import CryptoKit
import Darwin
import Foundation
import SwiftUI

extension WorkspaceManager {
    /// Suspend without blocking the editor while a project's initial snapshot is being captured.
    func awaitBaseline(_ epoch: UInt64) async -> Bool {
        while let pending = baselineLoad {
            guard !Task.isCancelled, projectEpoch == epoch else { return false }
            await pending.ready()
            guard !Task.isCancelled, projectEpoch == epoch else { return false }
            if baselineLoad === pending { prepareBaselineForMutation() }
        }
        return !Task.isCancelled && projectEpoch == epoch && !isApplyingAgentCheckpoint
    }

    func afterBaseline(_ action: @escaping @MainActor () -> Void) {
        guard baselineLoad != nil else { action(); return }
        let epoch = projectEpoch
        Task { @MainActor [weak self] in
            guard let self, await self.awaitBaseline(epoch) else { return }
            action()
        }
    }

    func handleEditorSaveFailure(_ error: Error, tab: OpenTab) {
        if error is TextFileTransaction.Failure,
           let i = openTabs.firstIndex(where: { $0.editorSessionID == tab.editorSessionID }),
           !openTabs[i].requiresDiskReview {
            openTabs[i].requiresDiskReview = true
            stageRecoveryReview(openTabs[i])
            reportSaveError(EditorContinuityFailure.stale, at: tab.fileURL)
        } else {
            reportSaveError(error, at: tab.fileURL)
        }
    }

    /// Capture the requested revision now, not whichever tab happens to be active after the scan.
    func requestEditorSave(_ tab: OpenTab, formatWidth: Int? = nil,
                           allowed: @escaping @MainActor () -> Bool = { true },
                           completed: @escaping @MainActor (String) -> Void = { _ in }) {
        guard allowed(), !isApplyingAgentCheckpoint, !tab.isReadOnlyLargeFile,
              !tab.requiresDiskReview, !isArchiveOrBinaryExtension(tab.fileURL.pathExtension.lowercased()) else { return }
        let id = tab.id
        let ticket = UUID()
        let epoch = projectEpoch
        let url = tab.fileURL
        let language = tab.language
        let original = tab.content
        let expected = tab.isRecoveredDraft ? tab.recoveryDiskBaseline : tab.savedContent
        pendingAutoSaves.removeValue(forKey: id)?.cancel()
        saveTickets[id] = ticket
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.saveTickets[id] == ticket { self.saveTickets[id] = nil } }
            guard await self.awaitBaseline(epoch), self.saveTickets[id] == ticket, allowed() else { return }
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    let output = formatWidth.map {
                        CodeFormatterService.formatOfflineSynchronously(original, language: language, tabWidth: $0)
                    } ?? original
                    let prepared = try TextFileTransaction.PreparedSave(output, to: url, expected: expected) {
                        Self.readTextWithEncodingFallback(from: $0, maxBytes: max(Self.maxEditableFileBytes, expected?.utf8.count ?? 0))
                    }
                    return (prepared, output)
                }
                let (prepared, output) = try await worker.value
                defer { prepared.discard() }
                guard await self.awaitBaseline(epoch), self.saveTickets[id] == ticket, allowed(),
                      let index = self.openTabs.firstIndex(where: { $0.editorSessionID == tab.editorSessionID }),
                      !self.openTabs[index].requiresDiskReview, !self.openTabs[index].isReadOnlyLargeFile,
                      self.openTabs[index].fileURL == url,
                      self.openTabs[index].isRecoveredDraft == tab.isRecoveredDraft,
                      self.openTabs[index].recoveryDiskBaseline == tab.recoveryDiskBaseline,
                      self.openTabs[index].savedContent.utf8.elementsEqual(tab.savedContent.utf8) else { return }
                try prepared.commit()
                try self.syncFileChangeBackToExternalMirror(localFileURL: url, content: output)
                var current = self.openTabs[index]
                // Later keystrokes stay in the editor and remain dirty for the next save.
                if current.content.utf8.elementsEqual(original.utf8) && !output.utf8.elementsEqual(original.utf8) {
                    current.content = output
                    current.selectedRangeLocation = min(current.selectedRangeLocation, output.utf16.count)
                    current.selectedRangeLength = 0
                }
                current.savedContent = output
                current.isRecoveredDraft = false
                current.recoveryDiskBaseline = nil
                self.openTabs[index] = current
                if let rel = self.relativePathIfInsideRoot(url) {
                    self.updateSingleFileStatus(for: url, liveContent: current.content)
                    if !self.suppressOutboundSyncEvents {
                        self.onWorkspaceMutation?(.upsertFile(relativePath: rel, content: output))
                    }
                }
                self.onFileSavedOrChanged?()
                self.onAnyTabSavedWithURL?(url, output)
                completed(output)
            } catch {
                guard self.projectEpoch == epoch, self.saveTickets[id] == ticket,
                      self.openTabs.contains(where: { $0.editorSessionID == tab.editorSessionID }) else { return }
                self.handleEditorSaveFailure(error, tab: tab)
            }
        }
    }

    public func cancelPendingAutoSaves() {
        for task in pendingAutoSaves.values { task.cancel() }
        pendingAutoSaves.removeAll()
    }

    @discardableResult
    public func saveTab(_ id: URL) -> Bool {
        guard !isApplyingAgentCheckpoint else { return false }
        pendingAutoSaves[id]?.cancel()
        pendingAutoSaves[id] = nil
        guard let idx = openTabs.firstIndex(where: { $0.id == id }) else { return true }
        guard persistTabContentIfTextFile(openTabs[idx]) else { return false }
        openTabs[idx].savedContent = openTabs[idx].content
        openTabs[idx].isRecoveredDraft = false
        openTabs[idx].requiresDiskReview = false
        if relativePathIfInsideRoot(openTabs[idx].fileURL) != nil {
            updateSingleFileStatus(for: openTabs[idx].fileURL, liveContent: openTabs[idx].content)
        }
        onFileSavedOrChanged?()
        onAnyTabSavedWithURL?(openTabs[idx].fileURL, openTabs[idx].content)
        return true
    }

    @discardableResult
    public func saveActiveTab() -> Bool {
        guard let activeTabID else { return true }
        return saveTab(activeTabID)
    }

    @discardableResult
    public func saveAllTabs() -> Bool {
        guard !isApplyingAgentCheckpoint else { return false }
        cancelPendingAutoSaves()
        var didSaveAny = false
        var allSaved = true
        for idx in openTabs.indices {
            guard openTabs[idx].isDirty else { continue }
            guard persistTabContentIfTextFile(openTabs[idx]) else {
                allSaved = false
                continue
            }
            openTabs[idx].savedContent = openTabs[idx].content
            openTabs[idx].isRecoveredDraft = false
            openTabs[idx].requiresDiskReview = false
            updateSingleFileStatus(for: openTabs[idx].fileURL, liveContent: openTabs[idx].content)
            onAnyTabSavedWithURL?(openTabs[idx].fileURL, openTabs[idx].content)
            didSaveAny = true
        }
        if didSaveAny { onFileSavedOrChanged?() }
        return allSaved
    }

    /// Wait for the initial baseline without blocking the main actor, then stage and commit every dirty text tab safely.
    @discardableResult
    public func saveAllTabsAsync(allowed: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        guard allowed(), !isApplyingAgentCheckpoint else { return false }
        let epoch = projectEpoch
        guard await awaitBaseline(epoch), allowed() else { return false }
        cancelPendingAutoSaves()
        var targets: [(tab: OpenTab, ticket: UUID, expected: String?)] = []
        for tab in openTabs where tab.isDirty {
            guard !tab.isReadOnlyLargeFile else { continue }
            let ext = tab.fileURL.pathExtension.lowercased()
            guard !isArchiveOrBinaryExtension(ext) else { return false }
            if tab.requiresDiskReview {
                handleEditorSaveFailure(EditorContinuityFailure.stale, tab: tab)
                return false
            }
            let ticket = UUID()
            saveTickets[tab.id] = ticket
            let expected = tab.isRecoveredDraft ? tab.recoveryDiskBaseline : tab.savedContent
            targets.append((tab, ticket, expected))
        }
        guard !targets.isEmpty else { return true }
        defer {
            for target in targets where saveTickets[target.tab.id] == target.ticket {
                saveTickets[target.tab.id] = nil
            }
        }
        var didSaveAny = false
        var allSaved = true
        for target in targets {
            let tab = target.tab
            let id = tab.id
            let url = tab.fileURL
            let original = tab.content
            let expected = target.expected
            guard projectEpoch == epoch, !Task.isCancelled, !isApplyingAgentCheckpoint,
                  allowed(), saveTickets[id] == target.ticket else { return false }
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    try TextFileTransaction.PreparedSave(original, to: url, expected: expected) {
                        Self.readTextWithEncodingFallback(from: $0, maxBytes: max(Self.maxEditableFileBytes, expected?.utf8.count ?? 0))
                    }
                }
                let prepared = try await worker.value
                defer { prepared.discard() }
                guard await awaitBaseline(epoch), !Task.isCancelled, allowed(),
                      saveTickets[id] == target.ticket,
                      let index = openTabs.firstIndex(where: { $0.editorSessionID == tab.editorSessionID }),
                      !openTabs[index].requiresDiskReview, !openTabs[index].isReadOnlyLargeFile,
                      openTabs[index].fileURL == url,
                      openTabs[index].isRecoveredDraft == tab.isRecoveredDraft,
                      openTabs[index].recoveryDiskBaseline == tab.recoveryDiskBaseline,
                      openTabs[index].savedContent.utf8.elementsEqual(tab.savedContent.utf8) else { return false }
                try prepared.commit()
                try syncFileChangeBackToExternalMirror(localFileURL: url, content: original)
                var current = openTabs[index]
                current.savedContent = original
                current.isRecoveredDraft = false
                current.recoveryDiskBaseline = nil
                openTabs[index] = current
                if let rel = relativePathIfInsideRoot(url) {
                    updateSingleFileStatus(for: url, liveContent: current.content)
                    if !suppressOutboundSyncEvents {
                        onWorkspaceMutation?(.upsertFile(relativePath: rel, content: original))
                    }
                }
                onAnyTabSavedWithURL?(url, original)
                didSaveAny = true
            } catch {
                guard projectEpoch == epoch, saveTickets[id] == target.ticket,
                      openTabs.contains(where: { $0.editorSessionID == tab.editorSessionID }) else { return false }
                handleEditorSaveFailure(error, tab: tab)
                allSaved = false
            }
        }
        if didSaveAny { onFileSavedOrChanged?() }
        guard allSaved, projectEpoch == epoch, !Task.isCancelled, !isApplyingAgentCheckpoint, allowed() else {
            return false
        }
        if openTabs.contains(where: { $0.isDirty && !$0.isReadOnlyLargeFile }) {
            return saveAllTabs()
        }
        return true
    }

    private func recordClosedTab(_ tab: OpenTab) {
        let tabCanon = Self.canonicalPath(tab.fileURL)
        recentlyClosedTabs.removeAll { Self.canonicalPath($0.fileURL) == tabCanon }
        recentlyClosedTabs.insert(
            ClosedTabRecord(
                fileURL: tab.fileURL,
                content: tab.isReadOnlyLargeFile ? "" : tab.content,
                languageOverride: tab.languageOverride,
                isPinned: tab.isPinned,
                selectedRangeLocation: tab.selectedRangeLocation,
                isReadOnlyLargeFile: tab.isReadOnlyLargeFile
            ),
            at: 0
        )
        if recentlyClosedTabs.count > 25 {
            recentlyClosedTabs.removeLast(recentlyClosedTabs.count - 25)
        }
    }

    public func togglePinTab(_ tabID: URL) {
        guard let idx = openTabs.firstIndex(where: { $0.id == tabID }) else { return }
        openTabs[idx].isPinned.toggle()
        let pinned = openTabs.filter { $0.isPinned }
        let unpinned = openTabs.filter { !$0.isPinned }
        openTabs = pinned + unpinned
    }

    public func closeTab(_ tabID: URL) {
        if baselineLoad != nil, let target = openTabs.first(where: { $0.id == tabID }), target.isDirty {
            afterBaseline { [weak self] in
                guard let self, self.openTabs.contains(where: { $0.editorSessionID == target.editorSessionID }) else { return }
                self.closeTab(tabID)
            }
            return
        }
        guard let idx = openTabs.firstIndex(where: { $0.id == tabID }) else { return }
        let closing = openTabs[idx]
        if closing.isDirty {
            guard saveTab(tabID) else { return }
        }
        recordClosedTab(closing)
        openTabs.remove(at: idx)
        if activeTabID == tabID {
            if openTabs.indices.contains(idx) {
                activeTabID = openTabs[idx].id
            } else {
                activeTabID = openTabs.first?.id
            }
        }
    }

    public func closeOtherTabs(keeping tabID: URL) {
        if baselineLoad != nil, let target = openTabs.first(where: { $0.id == tabID }), openTabs.contains(where: { $0.isDirty }) {
            afterBaseline { [weak self] in
                guard let self, self.openTabs.contains(where: { $0.editorSessionID == target.editorSessionID }) else { return }
                self.closeOtherTabs(keeping: tabID)
            }
            return
        }
        guard saveAllTabs() else { return }
        let toClose = openTabs.filter { $0.id != tabID && !$0.isPinned }
        for tab in toClose {
            recordClosedTab(tab)
        }
        openTabs.removeAll { $0.id != tabID && !$0.isPinned }
        if !openTabs.contains(where: { $0.id == activeTabID }) {
            activeTabID = openTabs.first(where: { $0.id == tabID })?.id ?? openTabs.first?.id
        }
    }

    public func closeAllTabs() {
        if baselineLoad != nil && openTabs.contains(where: { $0.isDirty }) {
            let ids = openTabs.map(\.editorSessionID)
            afterBaseline { [weak self] in
                guard let self, self.openTabs.map(\.editorSessionID) == ids else { return }
                self.closeAllTabs()
            }
            return
        }
        guard saveAllTabs() else { return }
        let hasUnpinned = openTabs.contains { !$0.isPinned }
        let toClose = hasUnpinned ? openTabs.filter { !$0.isPinned } : openTabs
        for tab in toClose {
            recordClosedTab(tab)
        }
        if hasUnpinned {
            openTabs.removeAll { !$0.isPinned }
            if let current = activeTabID, !openTabs.contains(where: { $0.id == current }) {
                activeTabID = openTabs.first?.id
            }
        } else {
            openTabs.removeAll()
            activeTabID = nil
        }
    }

    public func reopenLastClosedTab() {
        guard !isApplyingAgentCheckpoint, !recentlyClosedTabs.isEmpty else { return }
        let fm = FileManager.default
        let nextRecord = recentlyClosedTabs[0]
        if !fm.fileExists(atPath: nextRecord.fileURL.path), baselineLoad != nil {
            let expectedURL = nextRecord.fileURL
            afterBaseline { [weak self] in
                guard let self, self.recentlyClosedTabs.first?.fileURL == expectedURL else { return }
                self.reopenLastClosedTab()
            }
            return
        }
        let record = recentlyClosedTabs.removeFirst()
        if !fm.fileExists(atPath: record.fileURL.path) {
            guard !record.isReadOnlyLargeFile,
                  !isArchiveOrBinaryExtension(record.fileURL.pathExtension.lowercased()) else {
                return
            }
            prepareBaselineForMutation()
            do {
                try TextFileTransaction.restoreDeleted(record.content, to: record.fileURL)
                try? syncFileChangeBackToExternalMirror(localFileURL: record.fileURL, content: record.content)
            } catch {
                reportSaveError(error, at: record.fileURL)
                return
            }
            if let rel = relativePathIfInsideRoot(record.fileURL) {
                deletedGhostContents.removeValue(forKey: rel)
                saveDeletedGhostsMeta()
            }
            reloadTree()
        }
        openFile(at: record.fileURL)
        let targetCanon = Self.canonicalPath(record.fileURL)
        if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
            openTabs[idx].languageOverride = record.languageOverride
            let maxLen = (openTabs[idx].content as NSString).length
            openTabs[idx].selectedRangeLocation = max(0, min(record.selectedRangeLocation, maxLen))
            if record.isPinned && !openTabs[idx].isPinned {
                togglePinTab(openTabs[idx].id)
            }
            if let finalTab = openTabs.first(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
                activeTabID = finalTab.id
            }
        }
    }

    public func moveTabToFront(_ tabID: URL) {
        let targetCanon = Self.canonicalPath(tabID)
        guard let idx = openTabs.firstIndex(where: { $0.id == tabID || Self.canonicalPath($0.fileURL) == targetCanon }) else {
            return
        }
        let tab = openTabs.remove(at: idx)
        if tab.isPinned {
            openTabs.insert(tab, at: 0)
        } else {
            let insertIdx = openTabs.firstIndex(where: { !$0.isPinned }) ?? openTabs.count
            openTabs.insert(tab, at: insertIdx)
        }
        activeTabID = tab.id
    }

    func sanitizedSafeRelativePath(_ raw: String) -> String? { Self.sanitizedSafeRelativePath(raw) }
    nonisolated static func sanitizedSafeRelativePath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty, !trimmed.contains("\\") else { return nil }
        let parts = trimmed.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
        return parts.joined(separator: "/")
    }

    @discardableResult
    public func createFile(named rawName: String, in directory: URL? = nil, initialContent: String? = nil) -> URL? {
        prepareBaselineForMutation()
        guard let safeName = sanitizedSafeRelativePath(rawName) else { return nil }
        let parent = directory ?? rootURL
        let rootCanonical = canonicalPath(rootURL)
        let rootPrefix = rootCanonical == "/" ? "/" : (rootCanonical + "/")
        let parentCanonical = canonicalPath(parent)
        guard parentCanonical == rootCanonical || parentCanonical.hasPrefix(rootPrefix) else {
            return nil
        }
        guard !Self.isSymbolicLinkViaLstat(parent.path) else { return nil }
        if parentCanonical.hasPrefix(rootPrefix) {
            let parentRel = String(parentCanonical.dropFirst(rootPrefix.count))
            guard !Self.hasSymlinkInRelativeChain(parentRel, under: rootURL) else { return nil }
        }
        if let parentLexRel = lexicalRelativePathIfUnderRoot(parent),
           Self.hasSymlinkInRelativeChain(parentLexRel, under: rootURL) {
            return nil
        }

        let target = parent.appendingPathComponent(safeName)
        guard !Self.isSymbolicLinkViaLstat(target.path),
              !Self.hasSymlinkInRelativeChain(safeName, under: parent) else {
            return nil
        }
        let targetCanonical = canonicalPath(target)
        guard targetCanonical.hasPrefix(rootPrefix) else {
            return nil
        }
        let targetRel = String(targetCanonical.dropFirst(rootPrefix.count))
        guard !Self.hasSymlinkInRelativeChain(targetRel, under: rootURL) else {
            return nil
        }
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !Self.isSymbolicLinkViaLstat(target.path),
              canonicalPath(target).hasPrefix(rootPrefix) else {
            return nil
        }
        var targetIsDir: ObjCBool = false
        if initialContent == nil,
           FileManager.default.fileExists(atPath: target.path, isDirectory: &targetIsDir) {
            if !targetIsDir.boolValue {
                reloadTree()
                openFile(at: target)
                return target
            }
            return nil
        }
        let rel = relativePath(for: target)
        deletedGhostContents.removeValue(forKey: rel)
        saveDeletedGhostsMeta()
        let lang = CodeLanguage.detect(from: target)
        let body = initialContent ?? lang.starterTemplate
        do {
            try body.write(to: target, atomically: true, encoding: .utf8)
            try? syncFileChangeBackToExternalMirror(localFileURL: target, content: body)
            reloadTree()
            openFile(at: target)
            onFileSavedOrChanged?()
            if !suppressOutboundSyncEvents, let insideRel = relativePathIfInsideRoot(target) {
                onWorkspaceMutation?(.upsertFile(relativePath: insideRel, content: body))
            }
            return target
        } catch {
            return nil
        }
    }

    @discardableResult
    public func applyAgentFileEdit(relativePath: String, newContent: String,
                                   expectedContent: String? = nil, checkForConflicts: Bool = false) -> Bool {
        prepareBaselineForMutation()
        guard !isApplyingAgentCheckpoint else { return false }
        guard let cleaned = sanitizedSafeRelativePath(relativePath) else { return false }
        guard !AgentContextSecretGuard.isSensitivePath(cleaned) else { return false }
        guard !Self.hasSymlinkInRelativeChain(cleaned, under: rootURL) else { return false }
        let targetURL = rootURL.appendingPathComponent(cleaned)
        guard !isArchiveOrBinaryExtension(targetURL.pathExtension.lowercased()) else { return false }
        guard newContent.utf8.count <= Self.maxEditableFileBytes else { return false }
        var st = Darwin.stat()
        if Darwin.lstat(targetURL.path, &st) == 0 {
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            guard fileType == UInt32(S_IFREG),
                  st.st_size <= Int64(Self.maxEditableFileBytes) else {
                return false
            }
        }
        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else { return false }
        let canonicalRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !AgentContextSecretGuard.isSensitivePath(canonicalRel),
              !AgentContextSecretGuard.isSensitivePath(targetCanon) else { return false }
        let tab = openTabs.first { Self.canonicalPath($0.fileURL) == targetCanon }
        if let tab, tab.isReadOnlyLargeFile || tab.requiresDiskReview {
            return false
        }
        do {
            if checkForConflicts {
                try TextFileTransaction.validate(at: targetURL, expected: expectedContent,
                                                 buffer: tab?.content, savedBuffer: tab?.savedContent)
            }
            if let existing = tab?.content ?? readTextWithEncodingFallback(from: targetURL), existing != newContent {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: existing, label: "AI Agent")
            }
            try syncFileChangeBackToExternalMirror(localFileURL: targetURL, content: newContent)
            try TextFileTransaction.write(newContent, to: targetURL)
        } catch {
            reportSaveError(error, at: targetURL)
            return false
        }
        if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
            pendingAutoSaves[openTabs[idx].id]?.cancel()
            pendingAutoSaves[openTabs[idx].id] = nil
            saveTickets[openTabs[idx].id] = nil
            openTabs[idx].content = newContent
            openTabs[idx].savedContent = newContent
            activeTabID = openTabs[idx].id
        } else {
            openFile(at: targetURL)
        }
        reloadTree()
        onFileSavedOrChanged?()
        if !suppressOutboundSyncEvents {
            onWorkspaceMutation?(.upsertFile(relativePath: cleaned, content: newContent))
        }
        return true
    }

    /// Explicit user-action save for the workspace root `.env` file (Visual `.env` Editor).
    /// Bypasses AI-agent `AgentContextSecretGuard` while enforcing regular-file non-symlink,
    /// canonical workspace containment, and 512 KiB size limits.
    @discardableResult
    public func saveUserDotEnvFile(newContent: String) -> Bool {
        prepareBaselineForMutation()
        guard !isApplyingAgentCheckpoint else { return false }
        let maxDotEnvBytes = 512 * 1024
        guard newContent.utf8.count <= maxDotEnvBytes else { return false }

        let target = rootURL.appendingPathComponent(".env")
        var st = Darwin.stat()
        if Darwin.lstat(target.path, &st) == 0 {
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            guard fileType == UInt32(S_IFREG),
                  st.st_size <= Int64(maxDotEnvBytes) else {
                return false
            }
        }

        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = canonicalPath(target)
        guard targetCanon == rootPrefix + ".env",
              targetCanon.hasPrefix(rootPrefix) else {
            return false
        }

        do {
            try TextFileTransaction.write(newContent, to: target)
            try? syncFileChangeBackToExternalMirror(localFileURL: target, content: newContent)
        } catch {
            reportSaveError(error, at: target)
            return false
        }

        deletedGhostContents.removeValue(forKey: ".env")
        saveDeletedGhostsMeta()

        if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
            pendingAutoSaves[openTabs[idx].id]?.cancel()
            pendingAutoSaves[openTabs[idx].id] = nil
            saveTickets[openTabs[idx].id] = nil
            let diskContent = readTextWithEncodingFallback(from: target) ?? newContent
            openTabs[idx].content = diskContent
            openTabs[idx].savedContent = diskContent
            openTabs[idx].isReadOnlyLargeFile = false
            openTabs[idx].isRecoveredDraft = false
            openTabs[idx].requiresDiskReview = false
            openTabs[idx].selectedRangeLocation = min(openTabs[idx].selectedRangeLocation, (diskContent as NSString).length)
            openTabs[idx].selectedRangeLength = 0
        }

        reloadTree()
        onFileSavedOrChanged?()
        return true
    }

    public func applyProposedAgentEdit(_ edit: AgentProposedEdit, reverting: Bool = false) -> Bool {
        if let origin = edit.workspacePath, origin != canonicalPath(rootURL) {
            reportSaveError(TextFileTransaction.Failure.conflict, at: rootURL.appendingPathComponent(edit.relativePath))
            return false
        }
        if !reverting || edit.existedBeforeEdit {
            return applyAgentFileEdit(relativePath: edit.relativePath,
                                      newContent: reverting ? (edit.previousContent ?? "") : edit.newContent,
                                      expectedContent: reverting ? edit.newContent : edit.previousContent,
                                      checkForConflicts: true)
        }
        guard let rel = sanitizedSafeRelativePath(edit.relativePath) else { return false }
        let target = rootURL.appendingPathComponent(rel)
        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : (rootCanon + "/")
        let targetCanon = canonicalPath(target)
        guard targetCanon.hasPrefix(rootPrefix) else { return false }
        let tab = openTabs.first { Self.canonicalPath($0.fileURL) == targetCanon }
        do {
            try TextFileTransaction.validate(at: target, expected: edit.newContent,
                                             buffer: tab?.content, savedBuffer: tab?.savedContent)
        } catch {
            reportSaveError(error, at: target)
            return false
        }
        return deleteItem(at: target)
    }

    public func createFolder(named rawName: String, in directory: URL? = nil) {
        guard let safeName = sanitizedSafeRelativePath(rawName) else { return }
        let parent = directory ?? rootURL
        let rootCanonical = canonicalPath(rootURL)
        let rootPrefix = rootCanonical == "/" ? "/" : (rootCanonical + "/")
        let parentCanonical = canonicalPath(parent)
        guard parentCanonical == rootCanonical || parentCanonical.hasPrefix(rootPrefix) else {
            return
        }
        guard !Self.isSymbolicLinkViaLstat(parent.path) else { return }
        if parentCanonical.hasPrefix(rootPrefix) {
            let parentRel = String(parentCanonical.dropFirst(rootPrefix.count))
            guard !Self.hasSymlinkInRelativeChain(parentRel, under: rootURL) else { return }
        }
        if let parentLexRel = lexicalRelativePathIfUnderRoot(parent),
           Self.hasSymlinkInRelativeChain(parentLexRel, under: rootURL) {
            return
        }

        let target = parent.appendingPathComponent(safeName, isDirectory: true)
        guard !Self.isSymbolicLinkViaLstat(target.path),
              !Self.hasSymlinkInRelativeChain(safeName, under: parent) else {
            return
        }
        let targetCanonical = canonicalPath(target)
        guard targetCanonical.hasPrefix(rootPrefix) else {
            return
        }
        let targetRel = String(targetCanonical.dropFirst(rootPrefix.count))
        guard !Self.hasSymlinkInRelativeChain(targetRel, under: rootURL) else {
            return
        }
        var existingStat = Darwin.stat()
        if Darwin.lstat(target.path, &existingStat) == 0 {
            guard (UInt32(existingStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                return
            }
        }
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        guard !Self.isSymbolicLinkViaLstat(target.path),
              canonicalPath(target).hasPrefix(rootPrefix) else {
            return
        }
        reloadTree()
        if !suppressOutboundSyncEvents, let insideRel = relativePathIfInsideRoot(target) {
            onWorkspaceMutation?(.createDirectory(relativePath: insideRel))
        }
    }

    @discardableResult
    public func deleteItem(at url: URL) -> Bool {
        deleteItem(at:url, trash:nil)
    }

    func deleteItem(at url:URL, trash:ProjectTrash?) -> Bool {
        prepareBaselineForMutation()
        guard !isApplyingAgentCheckpoint else { return false }
        var rootStat = Darwin.stat()
        let rootExists = Darwin.lstat(url.path, &rootStat) == 0
        let rootFileType = rootExists ? (UInt32(rootStat.st_mode) & UInt32(S_IFMT)) : 0
        let isRootSymlink = rootExists && rootFileType == UInt32(S_IFLNK)
        let isDir = rootExists && rootFileType == UInt32(S_IFDIR)
        let targetCanon: String
        if isRootSymlink {
            let parentCanon = Self.canonicalPath(url.deletingLastPathComponent())
            let parentPrefix = parentCanon == "/" ? "/" : (parentCanon + "/")
            targetCanon = parentPrefix + url.lastPathComponent
        } else {
            targetCanon = Self.canonicalPath(url)
        }
        let targetPrefix = targetCanon == "/" ? "/" : (targetCanon + "/")
        let insideRel = isRootSymlink ? nil : relativePathIfInsideRoot(url)
        var ghosts: [String: String] = [:]
        func capture(_ file: URL) {
            let fileCanon = Self.canonicalPath(file)
            if let buffer = openTabs.first(where: { Self.canonicalPath($0.fileURL) == fileCanon })?.content {
                ghosts[relativePath(for: file)] = buffer
            } else if let text = readTextWithEncodingFallback(from: file, maxBytes: 511_999) {
                ghosts[relativePath(for: file)] = text
            }
        }
        if trash == nil && isDir && !isRootSymlink, let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            for case let child as URL in enumerator {
                var childStat = Darwin.stat()
                guard Darwin.lstat(child.path, &childStat) == 0 else { continue }
                let childType = UInt32(childStat.st_mode) & UInt32(S_IFMT)
                if childType == UInt32(S_IFLNK) { continue }
                let childIsDir = childType == UInt32(S_IFDIR)
                if [".git", ".theos", "node_modules"].contains(child.lastPathComponent) {
                    if childIsDir { enumerator.skipDescendants() }
                    continue
                }
                if childType == UInt32(S_IFREG) { capture(child) }
                if ghosts.count >= 50 { break }
            }
        } else if trash == nil && rootFileType == UInt32(S_IFREG) {
            capture(url)
        }
        let matchingTabIDs = Set(openTabs.compactMap { tab -> URL? in
            let tabCanon = Self.canonicalPath(tab.fileURL)
            return (tabCanon == targetCanon || tabCanon.hasPrefix(targetPrefix)) ? tab.id : nil
        })
        let matchingClosedIndices = Set(recentlyClosedTabs.indices.filter { idx in
            let closedCanon = Self.canonicalPath(recentlyClosedTabs[idx].fileURL)
            return closedCanon == targetCanon || closedCanon.hasPrefix(targetPrefix)
        })
        do {
            // External deletion is a separately reviewed Files/iCloud operation.
            if let trash {
                guard let insideRel, !isRootSymlink else { return false }
                try trash.put(url,path:insideRel,root:rootURL)
            } else {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            reportSaveError(error, at: url)
            return false
        }
        deletedGhostContents.merge(ghosts) { _, latest in latest }
        saveDeletedGhostsMeta()
        for removedID in matchingTabIDs {
            pendingAutoSaves[removedID]?.cancel()
            pendingAutoSaves[removedID] = nil
            saveTickets[removedID] = nil
        }
        openTabs.removeAll { tab in
            if matchingTabIDs.contains(tab.id) { return true }
            let tabCanon = Self.canonicalPath(tab.fileURL)
            return tabCanon == targetCanon || tabCanon.hasPrefix(targetPrefix)
        }
        recentlyClosedTabs = recentlyClosedTabs.enumerated().compactMap { idx, rec in
            if matchingClosedIndices.contains(idx) { return nil }
            let closedCanon = Self.canonicalPath(rec.fileURL)
            return (closedCanon == targetCanon || closedCanon.hasPrefix(targetPrefix)) ? nil : rec
        }
        if let active = activeTabID, !openTabs.contains(where: { $0.id == active }) { activeTabID = openTabs.last?.id }
        for key in externalSingleFileURLs.keys.filter({
            let keyCanon = Self.canonicalPath(URL(fileURLWithPath: $0))
            return $0 == targetCanon || $0.hasPrefix(targetPrefix) || keyCanon == targetCanon || keyCanon.hasPrefix(targetPrefix)
        }) {
            if let entry = externalSingleFileURLs.removeValue(forKey: key), entry.hasScope { entry.url.stopAccessingSecurityScopedResource() }
        }
        reloadTree()
        onFileSavedOrChanged?()
        if !suppressOutboundSyncEvents, let insideRel {
            onWorkspaceMutation?(.deleteItem(relativePath: insideRel, isDirectory: isDir))
        }
        return true
    }

    public func restoreDeletedFile(at url: URL) {
        prepareBaselineForMutation()
        guard let rel = relativePathIfInsideRoot(url),
              let safeURL = try? ProjectFileAccess.target(rel, root: rootURL) else {
            return
        }
        guard let restoredBody = deletedGhostContents[rel] ?? baselineSnapshots[rel] else {
            saveErrorMessage = "Không có bản sao nội dung để khôi phục file này. / No content snapshot is available to restore this file."
            return
        }
        do {
            guard !FileManager.default.fileExists(atPath: safeURL.path) else { throw TextFileTransaction.Failure.conflict }
            try syncFileChangeBackToExternalMirror(localFileURL: safeURL, content: restoredBody)
            try TextFileTransaction.restoreDeleted(restoredBody, to: safeURL)
        } catch {
            reportSaveError(error, at: safeURL)
            return
        }
        deletedGhostContents.removeValue(forKey: rel)
        saveDeletedGhostsMeta()
        reloadTree()
        openFile(at: safeURL)
        onFileSavedOrChanged?()
        if !suppressOutboundSyncEvents, let insideRel = relativePathIfInsideRoot(safeURL) {
            onWorkspaceMutation?(.upsertFile(relativePath: insideRel, content: restoredBody))
        }
    }

    public func dismissDeletedGhost(at url: URL) {
        prepareBaselineForMutation()
        let rel = relativePath(for: url)
        deletedGhostContents.removeValue(forKey: rel)
        baselineSnapshots.removeValue(forKey: rel)
        saveDeletedGhostsMeta()
        saveBaselineMeta()
        reloadTree()
    }

    @discardableResult
    public func renameItem(at url: URL, to newName: String, destinationFolder: URL? = nil) -> Bool {
        prepareBaselineForMutation()
        guard !isApplyingAgentCheckpoint else { return false }
        guard saveAllTabs() else { return false }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              destinationFolder != nil || trimmed != url.lastPathComponent,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else { return false }

        var srcStat = Darwin.stat()
        guard Darwin.lstat(url.path, &srcStat) == 0 else { return false }
        let srcType = UInt32(srcStat.st_mode) & UInt32(S_IFMT)
        guard srcType != UInt32(S_IFLNK) else { return false }
        let isDir = (srcType == UInt32(S_IFDIR))

        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : (rootCanon + "/")
        let srcCanon = canonicalPath(url)
        guard srcCanon.hasPrefix(rootPrefix) else { return false }
        let srcRel = String(srcCanon.dropFirst(rootPrefix.count))
        guard !Self.hasSymlinkInRelativeChain(srcRel, under: rootURL) else { return false }
        if let srcLexRel = lexicalRelativePathIfUnderRoot(url),
           Self.hasSymlinkInRelativeChain(srcLexRel, under: rootURL) {
            return false
        }

        let parentURL = destinationFolder ?? url.deletingLastPathComponent()
        let parentPath = canonicalPath(parentURL)
        guard parentPath == rootCanon || parentPath.hasPrefix(rootPrefix),
              !isDir || (parentPath != srcCanon && !parentPath.hasPrefix(srcCanon + "/")),
              Self.lstatFileType(atPath: parentURL.path) == UInt32(S_IFDIR),
              !Self.isSymbolicLinkViaLstat(parentURL.path) else { return false }
        let dest = parentURL.appendingPathComponent(trimmed)
        let destCanon = canonicalPath(dest)
        guard destCanon.hasPrefix(rootPrefix) else { return false }
        let destRel = String(destCanon.dropFirst(rootPrefix.count))
        guard !Self.hasSymlinkInRelativeChain(destRel, under: rootURL) else { return false }
        if let destLexRel = lexicalRelativePathIfUnderRoot(dest),
           Self.hasSymlinkInRelativeChain(destLexRel, under: rootURL) {
            return false
        }

        let isCaseOnlyRename = destinationFolder == nil && url.lastPathComponent.lowercased() == trimmed.lowercased()
        var destStat = Darwin.stat()
        let destLstatOK = (Darwin.lstat(dest.path, &destStat) == 0)
        let destExists = destLstatOK || FileManager.default.fileExists(atPath: dest.path)
        if !isCaseOnlyRename && destExists {
            reportSaveError(TextFileTransaction.Failure.conflict, at: dest)
            return false
        }
        var isSameInodeCaseOnlyRename = false
        if isCaseOnlyRename && destExists {
            guard destLstatOK else {
                reportSaveError(TextFileTransaction.Failure.conflict, at: dest)
                return false
            }
            let destType = UInt32(destStat.st_mode) & UInt32(S_IFMT)
            if destType == UInt32(S_IFLNK) {
                return false
            }
            if destStat.st_dev != srcStat.st_dev || destStat.st_ino != srcStat.st_ino {
                reportSaveError(TextFileTransaction.Failure.conflict, at: dest)
                return false
            }
            isSameInodeCaseOnlyRename = true
        }
        let oldCanon = srcCanon
        let oldPrefix = oldCanon == "/" ? "/" : (oldCanon + "/")
        let oldRel = relativePath(for: url)
        let insideOldBeforeMove = relativePathIfInsideRoot(url)
        let oldTabCanons = openTabs.map { Self.canonicalPath($0.fileURL) }
        let oldClosedTabCanons = recentlyClosedTabs.map { Self.canonicalPath($0.fileURL) }

        do {
            if isSameInodeCaseOnlyRename {
                // Case-insensitive APFS requires a two-step move for case-only renames (e.g. test.c -> Test.c)
                let tempURL = url.deletingLastPathComponent()
                    .appendingPathComponent(".3012_rename_\(UUID().uuidString)_\(trimmed)")
                try FileManager.default.moveItem(at: url, to: tempURL)
                do { try FileManager.default.moveItem(at: tempURL, to: dest) }
                catch {
                    try? FileManager.default.moveItem(at: tempURL, to: url)
                    throw error
                }
            } else {
                try FileManager.default.moveItem(at: url, to: dest)
            }
            let newRel = relativePath(for: dest)
            let finalDestCanon = Self.canonicalPath(dest)
            if isDir {
                let oldBaselinePrefix = oldRel + "/"
                let matchingBaseKeys = baselineSnapshots.keys.filter { $0 == oldRel || $0.hasPrefix(oldBaselinePrefix) }
                for k in matchingBaseKeys {
                    if let val = baselineSnapshots.removeValue(forKey: k) {
                        let suffix = String(k.dropFirst(oldRel.count))
                        baselineSnapshots[newRel + suffix] = val
                    }
                }
                if !matchingBaseKeys.isEmpty { saveBaselineMeta() }

                let matchingGhostKeys = deletedGhostContents.keys.filter { $0 == oldRel || $0.hasPrefix(oldBaselinePrefix) }
                for k in matchingGhostKeys {
                    if let val = deletedGhostContents.removeValue(forKey: k) {
                        let suffix = String(k.dropFirst(oldRel.count))
                        deletedGhostContents[newRel + suffix] = val
                    }
                }
                if !matchingGhostKeys.isEmpty { saveDeletedGhostsMeta() }

                let matchingExternalKeys = externalSingleFileURLs.keys.filter {
                    let keyCanon = Self.canonicalPath(URL(fileURLWithPath: $0))
                    return $0 == oldCanon || $0.hasPrefix(oldPrefix) || keyCanon == oldCanon || keyCanon.hasPrefix(oldPrefix)
                }
                for k in matchingExternalKeys {
                    if let entry = externalSingleFileURLs.removeValue(forKey: k) {
                        let baseKey = (k == oldCanon || k.hasPrefix(oldPrefix)) ? k : Self.canonicalPath(URL(fileURLWithPath: k))
                        let tail = String(baseKey.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let newKey = tail.isEmpty ? finalDestCanon : Self.canonicalPath(dest.appendingPathComponent(tail))
                        externalSingleFileURLs[newKey] = entry
                    }
                }

                let oldActiveID = activeTabID
                for idx in openTabs.indices {
                    let tPath = oldTabCanons[idx]
                    if tPath == oldCanon || tPath.hasPrefix(oldPrefix) {
                        let tail = String(tPath.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let newTabURL = tail.isEmpty ? dest : dest.appendingPathComponent(tail)
                        let oldTab = openTabs[idx]
                        pendingAutoSaves[oldTab.id]?.cancel()
                        pendingAutoSaves[oldTab.id] = nil
                        saveTickets[oldTab.id] = nil
                        var replacement = OpenTab(
                            fileURL: newTabURL,
                            content: oldTab.content,
                            languageOverride: oldTab.languageOverride,
                            isPinned: oldTab.isPinned
                        )
                        replacement.savedContent = oldTab.savedContent
                        replacement.selectedRangeLocation = oldTab.selectedRangeLocation
                        replacement.selectedRangeLength = oldTab.selectedRangeLength
                        replacement.isReadOnlyLargeFile = oldTab.isReadOnlyLargeFile
                        replacement.isRecoveredDraft = oldTab.isRecoveredDraft
                        replacement.recoveryDiskBaseline = oldTab.recoveryDiskBaseline
                        replacement.requiresDiskReview = oldTab.requiresDiskReview
                        openTabs[idx] = replacement
                        if oldActiveID == oldTab.id {
                            activeTabID = replacement.id
                        }
                    }
                }
                for idx in recentlyClosedTabs.indices {
                    let rPath = oldClosedTabCanons[idx]
                    if rPath == oldCanon || rPath.hasPrefix(oldPrefix) {
                        let tail = String(rPath.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let newRecURL = tail.isEmpty ? dest : dest.appendingPathComponent(tail)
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
                if let baseVal = baselineSnapshots.removeValue(forKey: oldRel) {
                    baselineSnapshots[newRel] = baseVal
                    saveBaselineMeta()
                }
                if let ghostVal = deletedGhostContents.removeValue(forKey: oldRel) {
                    deletedGhostContents[newRel] = ghostVal
                    saveDeletedGhostsMeta()
                }
                if let entry = externalSingleFileURLs.removeValue(forKey: oldCanon) {
                    externalSingleFileURLs[finalDestCanon] = entry
                }
                if let idx = openTabs.indices.first(where: { oldTabCanons[$0] == oldCanon }) {
                    let oldTab = openTabs[idx]
                    pendingAutoSaves[oldTab.id]?.cancel()
                    pendingAutoSaves[oldTab.id] = nil
                    saveTickets[oldTab.id] = nil
                    let wasActive = (activeTabID == oldTab.id)
                    openTabs.remove(at: idx)
                    var updated = OpenTab(
                        fileURL: dest,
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
                    openTabs.insert(updated, at: idx)
                    if wasActive { activeTabID = updated.id }
                }
                for idx in recentlyClosedTabs.indices where oldClosedTabCanons[idx] == oldCanon {
                    let oldRec = recentlyClosedTabs[idx]
                    recentlyClosedTabs[idx] = ClosedTabRecord(
                        fileURL: dest,
                        content: oldRec.content,
                        languageOverride: oldRec.languageOverride,
                        isPinned: oldRec.isPinned,
                        selectedRangeLocation: oldRec.selectedRangeLocation,
                        isReadOnlyLargeFile: oldRec.isReadOnlyLargeFile
                    )
                }
            }


            rebaseFileProviderLinks(from: url, to: dest)
            reloadTree()
            onFileSavedOrChanged?()
            if !suppressOutboundSyncEvents,
               let insideOld = insideOldBeforeMove ?? (oldRel.isEmpty ? nil : oldRel),
               let insideNew = relativePathIfInsideRoot(dest) ?? (newRel.isEmpty ? nil : newRel) {
                onWorkspaceMutation?(.renameItem(oldRelativePath: insideOld, newRelativePath: insideNew, isDirectory: isDir))
            }
            return true
        } catch {
            reportSaveError(error, at: url)
            return false
        }
    }
}
