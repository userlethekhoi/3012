import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

import WorkspaceKit

extension MainIDEWorkspaceView {
    func applyFormatOnSaveIfEnabled() {
        guard preferences.formatOnSave,
              !vaultService.isLocked,
              !workspace.isApplyingAgentCheckpoint,
              let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview else { return }
        let tabID = active.id
        let fileURL = active.fileURL
        let original = active.content
        let formatted = CodeFormatterService.formatOfflineSynchronously(
            original,
            language: active.language,
            tabWidth: preferences.tabWidth
        )
        if formatted != original {
            let docLen = (original as NSString).length
            let cursorTarget = min(active.selectedRangeLocation, (formatted as NSString).length)
            if !(active.language == .markdown && markdownMode == .preview) {
                completionRequest = CompletionReplacementRequest(
                    token: EditorRequestTokenGenerator.next(),
                    range: NSRange(location: 0, length: docLen),
                    replacement: formatted,
                    cursorOffset: cursorTarget
                )
            }
            workspace.updateActiveContent(formatted, autoSave: false)
            scheduleActiveTabMetricsUpdate(immediate: false, textOverride: formatted, cursorOverride: cursorTarget)
        }
        if sshService.isConnected && !isSensitiveFileURL(fileURL) {
            let lang = active.language
            let width = preferences.tabWidth
            let baselineText = formatted
            let targetFilePath = fileURL.path
            let expectedRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
            Task { @MainActor () -> Void in
                let remoteFormatted = await CodeFormatterService.format(
                    baselineText,
                    language: lang,
                    tabWidth: width,
                    sshService: sshService,
                    filePath: targetFilePath
                )
                guard !vaultService.isLocked,
                      !workspace.isApplyingAgentCheckpoint,
                      WorkspaceManager.canonicalPath(workspace.rootURL) == expectedRootCanon,
                      let idx = workspace.openTabs.firstIndex(where: { $0.id == tabID }),
                      !workspace.openTabs[idx].isReadOnlyLargeFile,
                      !workspace.openTabs[idx].requiresDiskReview,
                      workspace.openTabs[idx].content == baselineText,
                      remoteFormatted != baselineText else { return }
                let cursorTarget = min(workspace.openTabs[idx].selectedRangeLocation, (remoteFormatted as NSString).length)
                if workspace.activeTabID == tabID && !(workspace.openTabs[idx].language == .markdown && markdownMode == .preview) {
                    let docLen = (workspace.openTabs[idx].content as NSString).length
                    completionRequest = CompletionReplacementRequest(
                        token: EditorRequestTokenGenerator.next(),
                        range: NSRange(location: 0, length: docLen),
                        replacement: remoteFormatted,
                        cursorOffset: cursorTarget
                    )
                }
                workspace.openTabs[idx].content = remoteFormatted
                workspace.openTabs[idx].selectedRangeLocation = cursorTarget
                workspace.openTabs[idx].selectedRangeLength = 0
                _ = workspace.saveTab(tabID)
                if workspace.activeTabID == tabID {
                    scheduleActiveTabMetricsUpdate(immediate: false, textOverride: remoteFormatted, cursorOverride: cursorTarget)
                }
            }
        }
    }

    func saveActiveTabWithCheckpoint() {
        guard !vaultService.isLocked, !workspace.isApplyingAgentCheckpoint else { return }
        guard DocumentSave.perform(
            flush: flushPendingSaveSideEffects,
            format: applyFormatOnSaveIfEnabled,
            persist: { workspace.saveActiveTab() }
        ) else { return }
        if let active = workspace.activeTab {
            timelineService.recordSnapshot(for: active.fileURL, content: active.content, label: "Saved")
        }
        refreshIntelligenceForActiveTab()
    }
}
