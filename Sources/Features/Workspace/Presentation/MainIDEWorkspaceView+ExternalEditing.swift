import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    func applyExternalActiveTabContentReplacement(_ updated: String) {
        guard !vaultService.isLocked,
              let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview,
              !workspace.isApplyingAgentCheckpoint else { return }
        let wasPreview = (active.language == .markdown && markdownMode == .preview)
        if wasPreview {
            markdownMode = .editor
        }
        let docLen = (active.content as NSString).length
        let newLen = (updated as NSString).length
        let clampedCursor = min(max(0, active.selectedRangeLocation), newLen)
        if !wasPreview {
            completionRequest = CompletionReplacementRequest(
                token: EditorRequestTokenGenerator.next(),
                range: NSRange(location: 0, length: docLen),
                replacement: updated,
                cursorOffset: clampedCursor
            )
        }
        workspace.updateActiveContent(
            updated,
            selectedRange: NSRange(location: clampedCursor, length: 0),
            autoSave: preferences.enableAutoSave
        )
        refreshIntelligenceForActiveTab()
        scheduleStickyScopeUpdate(immediate: false)
        scheduleActiveTabMetricsUpdate(immediate: false, textOverride: updated, cursorOverride: clampedCursor)
    }

    func applyExternalActiveTabRangeReplacement(range: NSRange, replacement: String) {
        guard !vaultService.isLocked,
              let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview,
              !workspace.isApplyingAgentCheckpoint else { return }
        let nsText = active.content as NSString
        let docLen = nsText.length
        guard range.location >= 0,
              range.length >= 0,
              range.location <= docLen,
              range.length <= docLen - range.location else { return }
        let replacementLen = (replacement as NSString).length
        let wasPreview = (active.language == .markdown && markdownMode == .preview)
        if wasPreview {
            markdownMode = .editor
            let updated = nsText.replacingCharacters(in: range, with: replacement)
            let nextCursor = range.location + replacementLen
            workspace.updateActiveContent(
                updated,
                selectedRange: NSRange(location: nextCursor, length: 0),
                autoSave: preferences.enableAutoSave
            )
            scheduleActiveTabMetricsUpdate(immediate: false, textOverride: updated, cursorOverride: nextCursor)
        } else {
            completionRequest = CompletionReplacementRequest(
                token: EditorRequestTokenGenerator.next(),
                range: range,
                replacement: replacement,
                cursorOffset: replacementLen
            )
        }
        refreshIntelligenceForActiveTab()
        scheduleStickyScopeUpdate(immediate: false)
    }

    func scheduleStickyScopeUpdate(immediate: Bool) {
        stickyScopeRunID &+= 1
        let runID = stickyScopeRunID
        stickyScopeUpdateTask?.cancel()
        stickyScopeUpdateTask = nil
        guard !vaultService.isLocked,
              stickyScrollEnabled,
              let active = workspace.activeTab,
              !active.isReadOnlyLargeFile,
              active.content.utf8.count <= 512 * 1024 else {
            stickyScopeText = ""
            stickyScopeLine = 1
            return
        }
        let tabID = active.id
        let content = active.content
        let cursorLocation = active.selectedRangeLocation
        let languageHint = active.language.defaultExtension

        stickyScopeUpdateTask = Task { @MainActor () -> Void in
            defer {
                if stickyScopeRunID == runID {
                    stickyScopeUpdateTask = nil
                }
            }
            if !immediate {
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled, stickyScopeRunID == runID, !vaultService.isLocked else { return }
            }
            let worker = Task.detached(priority: .utility) { () -> (text: String, line: Int) in
                if Task.isCancelled { return ("", 1) }
                let currentLine = VimMotionCore.lineAndColumn(
                    forUTF16Offset: cursorLocation,
                    in: content
                ).line + 1
                if Task.isCancelled { return ("", 1) }
                let chain = CodeFoldingAndStickyCore.stickyHeaderChain(
                    in: content,
                    atLine: currentLine,
                    languageHint: languageHint
                )
                guard !Task.isCancelled, !chain.isEmpty else {
                    return ("", 1)
                }
                let breadcrumb = chain
                    .map { $0.headerPreview.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " › ")
                let targetLine = chain.last?.startLine ?? 1
                return (breadcrumb, max(1, targetLine))
            }
            let computed = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }

            guard !Task.isCancelled,
                  stickyScopeRunID == runID,
                  !vaultService.isLocked,
                  stickyScrollEnabled,
                  workspace.activeTabID == tabID else { return }
            stickyScopeText = computed.text
            stickyScopeLine = computed.line
        }
    }

    @ViewBuilder
    func stickyScrollScopeBar(palette: IDEColorPalette) -> some View {
        Button {
            triggerJumpToLine(stickyScopeLine)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(Color(hex: palette.accent))
                Text(stickyScopeText)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(hex: palette.gutterForeground))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("L\(stickyScopeLine)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color(hex: palette.accent).opacity(0.85))
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Color(hex: palette.sidebarBackground).opacity(0.95))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))
        }
    }
}
