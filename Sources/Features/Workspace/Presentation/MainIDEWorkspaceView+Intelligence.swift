import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    // MARK: - Actions & Intelligence Wiring
    func isSensitiveFileURL(_ fileURL: URL) -> Bool {
        let relPath = workspace.relativePath(for: fileURL)
        let canonical = WorkspaceManager.canonicalPath(fileURL)
        return AgentContextSecretGuard.isSensitivePath(relPath)
            || AgentContextSecretGuard.isSensitivePath(fileURL.path)
            || AgentContextSecretGuard.isSensitivePath(canonical)
            || AgentContextSecretGuard.isSensitivePath(fileURL.lastPathComponent)
    }

    func openInlineAIEditIfAllowed() {
        guard !vaultService.isLocked,
              !workspace.isApplyingAgentCheckpoint,
              let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview else { return }
        if isSensitiveFileURL(active.fileURL) {
            workspace.statusBannerMessage = preferences.tr(
                "Đã chặn sửa AI trực tiếp trên tệp chứa bí mật (.env/key/cert).",
                "Inline AI Edit is blocked on sensitive files (.env/key/cert)."
            )
            return
        }
        presentRootSheet(.inlineAIEdit)
    }

    func scheduleProjectAgentActivation(for root: URL) {
        workspaceActivationTask?.cancel()
        let targetCanon = WorkspaceManager.canonicalPath(root)
        workspaceActivationTask = Task { @MainActor () -> Void in
            guard !Task.isCancelled,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == targetCanon else { return }
            await projectAgent.activate(root)
        }
    }

    func scheduleGitStatusRefresh(for root: URL) {
        gitStatusRefreshTask?.cancel()
        let targetCanon = WorkspaceManager.canonicalPath(root)
        gitStatusRefreshTask = Task { @MainActor () -> Void in
            guard !Task.isCancelled,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == targetCanon else { return }
            await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
        }
    }

    nonisolated private static func computeActiveTabMetrics(
        content: String,
        cursorLocation: Int,
        isReadOnlyLargeFile: Bool
    ) -> (lineCount: Int, cursorLine: Int, cursorColumn: Int, hasConflicts: Bool) {
        var lineCount = 1
        for byte in content.utf8 where byte == 0x0A {
            lineCount += 1
        }
        let cursor = cursorLineAndColumn(in: content, location: cursorLocation)
        let hasConflicts = !isReadOnlyLargeFile && GitMergeConflictCore.hasConflictMarkers(content)
        return (lineCount, cursor.line, cursor.column, hasConflicts)
    }

    func scheduleActiveTabMetricsUpdate(
        immediate: Bool,
        textOverride: String? = nil,
        cursorOverride: Int? = nil
    ) {
        editorMetricsRunID &+= 1
        let runID = editorMetricsRunID
        editorMetricsUpdateTask?.cancel()
        editorMetricsUpdateTask = nil
        guard !vaultService.isLocked, let active = workspace.activeTab else {
            cachedActiveLineCount = 1
            cachedHasMergeConflicts = false
            cachedCursorLine = 1
            cachedCursorColumn = 1
            return
        }
        let tabID = active.id
        let content = textOverride ?? active.content
        let cursorLocation = cursorOverride ?? active.selectedRangeLocation
        let isReadOnlyLarge = active.isReadOnlyLargeFile

        if immediate && content.utf8.count <= 64 * 1024 {
            let computed = Self.computeActiveTabMetrics(
                content: content,
                cursorLocation: cursorLocation,
                isReadOnlyLargeFile: isReadOnlyLarge
            )
            cachedActiveLineCount = computed.lineCount
            cachedCursorLine = computed.cursorLine
            cachedCursorColumn = computed.cursorColumn
            cachedHasMergeConflicts = computed.hasConflicts
            return
        }

        editorMetricsUpdateTask = Task { @MainActor () -> Void in
            defer {
                if editorMetricsRunID == runID {
                    editorMetricsUpdateTask = nil
                }
            }
            if !immediate {
                try? await Task.sleep(nanoseconds: 75_000_000)
                guard !Task.isCancelled, editorMetricsRunID == runID, !vaultService.isLocked else { return }
            }
            let worker = Task.detached(priority: .utility) { () -> (lineCount: Int, cursorLine: Int, cursorColumn: Int, hasConflicts: Bool) in
                Self.computeActiveTabMetrics(
                    content: content,
                    cursorLocation: cursorLocation,
                    isReadOnlyLargeFile: isReadOnlyLarge
                )
            }
            let computed = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled,
                  editorMetricsRunID == runID,
                  !vaultService.isLocked,
                  workspace.activeTabID == tabID else { return }
            cachedActiveLineCount = computed.lineCount
            cachedCursorLine = computed.cursorLine
            cachedCursorColumn = computed.cursorColumn
            cachedHasMergeConflicts = computed.hasConflicts
        }
    }

    func applyCompletionCandidate(_ item: CompletionCandidate) {
        guard !vaultService.isLocked,
              !workspace.isApplyingAgentCheckpoint,
              let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview else { return }
        if active.language == .markdown && markdownMode == .preview {
            markdownMode = .editor
        }
        intelligence.recordAcceptedCompletion(item.label)
        completionRequest = CompletionReplacementRequest(
            token: EditorRequestTokenGenerator.next(),
            range: item.replaceRange,
            replacement: item.insertText,
            cursorOffset: item.cursorOffsetInInsert
        )
        intelligence.clearCompletions()
    }

    func triggerJumpToLine(_ line: Int) {
        guard !vaultService.isLocked else { return }
        if workspace.activeTab?.language == .markdown && markdownMode == .preview {
            markdownMode = .editor
        }
        jumpRequest = JumpToLineRequest(
            token: EditorRequestTokenGenerator.next(),
            line: max(1, line)
        )
    }

    private func triggerSelectRange(_ range: NSRange) {
        guard !vaultService.isLocked else { return }
        if workspace.activeTab?.language == .markdown && markdownMode == .preview {
            markdownMode = .editor
        }
        selectRangeRequest = SelectRangeRequest(
            token: EditorRequestTokenGenerator.next(),
            range: range
        )
    }

    func triggerToggleComment() {
        guard !vaultService.isLocked,
              !workspace.isApplyingAgentCheckpoint,
              let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview else { return }
        if active.language == .markdown && markdownMode == .preview {
            markdownMode = .editor
        }
        toggleCommentToken = EditorRequestTokenGenerator.next()
    }

    func triggerQuickAction(_ kind: EditorQuickActionKind) {
        guard !vaultService.isLocked, let active = workspace.activeTab else { return }
        if kind.isMutating {
            guard !workspace.isApplyingAgentCheckpoint,
                  active.id == workspace.activeTabID,
                  !active.isReadOnlyLargeFile,
                  !active.requiresDiskReview else { return }
            if active.language == .markdown && markdownMode == .preview {
                markdownMode = .editor
            }
        }
        quickActionRequest = EditorQuickActionRequest(
            token: EditorRequestTokenGenerator.next(),
            kind: kind
        )
    }

    func cycleOpenTab(step: Int) {
        guard !vaultService.isLocked else { return }
        let tabs = workspace.openTabs
        guard tabs.count > 1 else { return }
        let currentIndex = workspace.activeTabID.flatMap { id in
            tabs.firstIndex(where: { $0.id == id })
        } ?? 0
        let nextIndex = (currentIndex + step + tabs.count) % tabs.count
        workspace.activeTabID = tabs[nextIndex].id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    nonisolated private static func cursorLineAndColumn(in text: String, location: Int) -> (line: Int, column: Int) {
        let utf16 = text.utf16
        let clamped = max(0, min(location, utf16.count))
        var line = 1
        var col = 1
        var idx = utf16.startIndex
        var remaining = clamped
        while remaining > 0, idx < utf16.endIndex {
            if utf16[idx] == 10 {
                line += 1
                col = 1
            } else {
                col += 1
            }
            idx = utf16.index(after: idx)
            remaining -= 1
        }
        return (line, col)
    }

    func mergedHighlightedRanges(for tab: OpenTab) -> [HighlightedRange] {
        let docLen = (tab.content as NSString).length
        var ranges = intelligence.makeRunestoneHighlightedRanges(enabled: preferences.enableLiveDiagnostics).filter {
            $0.range.location >= 0 && $0.range.length > 0 && $0.range.upperBound <= docLen
        }
        guard showInlineFindBar, !findMatchRanges.isEmpty else { return ranges }
        for (idx, range) in findMatchRanges.enumerated() {
            guard range.location >= 0, range.length > 0, range.upperBound <= docLen else { continue }
            let isCurrent = (idx == currentFindMatchIndex)
            let color = isCurrent
                ? UIColor.systemOrange.withAlphaComponent(0.48)
                : UIColor.systemYellow.withAlphaComponent(0.22)
            ranges.append(
                HighlightedRange(
                    id: "find_\(idx)_\(range.location)",
                    range: range,
                    color: color,
                    cornerRadius: 3
                )
            )
        }
        return ranges
    }

    func openInlineFindBar() {
        guard !vaultService.isLocked else { return }
        if workspace.activeTab?.language == .markdown && markdownMode == .preview {
            markdownMode = .editor
        }
        withAnimation(.easeInOut(duration: 0.16)) {
            showInlineFindBar = true
        }
        if !findQuery.isEmpty {
            recomputeFindMatches(jumpToFirst: true)
        }
    }

    func recomputeFindMatches(in explicitCode: String? = nil, jumpToFirst: Bool) {
        guard let tab = workspace.activeTab else {
            findMatchRanges = []
            currentFindMatchIndex = 0
            return
        }
        let code = explicitCode ?? tab.content
        guard !findQuery.isEmpty else {
            findMatchRanges = []
            currentFindMatchIndex = 0
            return
        }
        let nsText = code as NSString
        let docLen = nsText.length
        let options: NSString.CompareOptions = findCaseSensitive ? [] : [.caseInsensitive]
        var matches: [NSRange] = []
        var searchLocation = 0
        let maxMatches = 500

        while searchLocation < docLen, matches.count < maxMatches {
            let searchRange = NSRange(location: searchLocation, length: docLen - searchLocation)
            let found = nsText.range(of: findQuery, options: options, range: searchRange)
            guard found.location != NSNotFound, found.length > 0 else { break }
            matches.append(found)
            searchLocation = found.upperBound
        }

        findMatchRanges = matches
        guard !matches.isEmpty else {
            currentFindMatchIndex = 0
            return
        }

        if let minLoc = findAdvanceMinLocation {
            findAdvanceMinLocation = nil
            currentFindMatchIndex = matches.firstIndex(where: { $0.location >= minLoc }) ?? 0
            triggerSelectRange(matches[currentFindMatchIndex])
        } else if jumpToFirst {
            let cursor = tab.selectedRangeLocation
            currentFindMatchIndex = matches.firstIndex(where: { $0.location >= cursor }) ?? 0
            triggerSelectRange(matches[currentFindMatchIndex])
        } else {
            currentFindMatchIndex = max(0, min(currentFindMatchIndex, matches.count - 1))
        }
    }

    func stepFindMatch(forward: Bool) {
        guard !findQuery.isEmpty else { return }
        if findMatchRanges.isEmpty {
            recomputeFindMatches(jumpToFirst: true)
            return
        }
        let count = findMatchRanges.count
        if forward {
            currentFindMatchIndex = (currentFindMatchIndex + 1) % count
        } else {
            currentFindMatchIndex = (currentFindMatchIndex - 1 + count) % count
        }
        triggerSelectRange(findMatchRanges[currentFindMatchIndex])
    }

    func replaceCurrentFindMatch() {
        guard !vaultService.isLocked,
              !workspace.isApplyingAgentCheckpoint,
              !findMatchRanges.isEmpty,
              let tab = workspace.activeTab,
              tab.id == workspace.activeTabID,
              !tab.isReadOnlyLargeFile,
              !tab.requiresDiskReview,
              currentFindMatchIndex >= 0,
              currentFindMatchIndex < findMatchRanges.count else { return }
        let targetRange = findMatchRanges[currentFindMatchIndex]
        let nsText = tab.content as NSString
        let docLen = nsText.length
        guard targetRange.location >= 0, targetRange.upperBound <= docLen else {
            recomputeFindMatches(jumpToFirst: false)
            return
        }
        let replacementLen = (replaceQuery as NSString).length
        findAdvanceMinLocation = targetRange.location + replacementLen
        let wasPreview = (tab.language == .markdown && markdownMode == .preview)
        if wasPreview {
            markdownMode = .editor
            let updated = nsText.replacingCharacters(in: targetRange, with: replaceQuery)
            let nextCursor = targetRange.location + replacementLen
            workspace.updateActiveContent(
                updated,
                selectedRange: NSRange(location: nextCursor, length: 0),
                autoSave: preferences.enableAutoSave
            )
            recomputeFindMatches(in: updated, jumpToFirst: false)
            scheduleActiveTabMetricsUpdate(immediate: false, textOverride: updated, cursorOverride: nextCursor)
        } else {
            completionRequest = CompletionReplacementRequest(
                token: EditorRequestTokenGenerator.next(),
                range: targetRange,
                replacement: replaceQuery,
                cursorOffset: replacementLen
            )
        }
    }

    func replaceAllFindMatches() {
        guard !vaultService.isLocked,
              !workspace.isApplyingAgentCheckpoint,
              !findQuery.isEmpty,
              let tab = workspace.activeTab,
              tab.id == workspace.activeTabID,
              !tab.isReadOnlyLargeFile,
              !tab.requiresDiskReview else { return }
        findAdvanceMinLocation = nil
        let nsText = tab.content as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let options: NSString.CompareOptions = findCaseSensitive ? [] : [.caseInsensitive]
        let updated = nsText.replacingOccurrences(of: findQuery, with: replaceQuery, options: options, range: fullRange)
        guard updated != tab.content else { return }
        let targetCursor = min((updated as NSString).length, tab.selectedRangeLocation)
        let wasPreview = (tab.language == .markdown && markdownMode == .preview)
        if wasPreview {
            markdownMode = .editor
            workspace.updateActiveContent(
                updated,
                selectedRange: NSRange(location: targetCursor, length: 0),
                autoSave: preferences.enableAutoSave
            )
            scheduleActiveTabMetricsUpdate(immediate: false, textOverride: updated, cursorOverride: targetCursor)
        } else {
            completionRequest = CompletionReplacementRequest(
                token: EditorRequestTokenGenerator.next(),
                range: fullRange,
                replacement: updated,
                cursorOffset: targetCursor
            )
        }
        findMatchRanges = []
        currentFindMatchIndex = 0
    }

    func refreshIntelligenceForActiveTab() {
        guard let active = workspace.activeTab else {
            intelligence.diagnostics = []
            intelligence.symbols = []
            intelligence.activeBreadcrumbSymbol = nil
            return
        }
        intelligence.scheduleAnalysis(
            code: active.content,
            language: active.language,
            fileName: active.title,
            cursorLocation: active.selectedRangeLocation,
            diagnosticsEnabled: preferences.enableLiveDiagnostics,
            sshService: sshService
        )
    }

    func scheduleDebouncedSaveSideEffects(fileURL: URL, content: String) {
        pendingSavedTabs[fileURL.standardizedFileURL] = content
        pendingSaveSideEffectTask?.cancel()
        let delayNs: UInt64 = 550_000_000
        pendingSaveSideEffectTask = Task { @MainActor () -> Void in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            flushPendingSaveSideEffects()
        }
    }

    func flushPendingSaveSideEffects() {
        pendingSaveSideEffectTask?.cancel()
        pendingSaveSideEffectTask = nil
        let batch = pendingSavedTabs
        guard !batch.isEmpty else { return }
        pendingSavedTabs.removeAll()
        for (url, content) in batch {
            // Files inside workspace.rootURL already trigger SFTP mirror sync via workspace.onWorkspaceMutation.
            // Only sync standalone SFTP cached mirrors opened outside workspace.rootURL here to prevent double uploads.
            if workspace.relativePathIfInsideRoot(url) == nil {
                sshService.syncSavedLocalMirrorIfNeeded(localURL: url, content: content)
            }
            if let active = workspace.activeTab, active.fileURL.standardizedFileURL == url {
                intelligence.scheduleAnalysis(
                    code: content,
                    language: active.language,
                    fileName: active.title,
                    cursorLocation: active.selectedRangeLocation,
                    diagnosticsEnabled: preferences.enableLiveDiagnostics,
                    sshService: sshService
                )
            }
        }
        liveServer.notifyFileChanged()
        scheduleGitStatusRefresh(for: workspace.rootURL)
    }
}
