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
        scheduleRemoteFormat(active: active, formatted: formatted)
    }

    private func scheduleRemoteFormat(active: OpenTab, formatted: String) {
        let tabID = active.id
        let fileURL = active.fileURL
        if sshService.isConnected && !isSensitiveFileURL(fileURL) {
            let lang = active.language
            let width = preferences.tabWidth
            let baselineText = formatted
            let targetFilePath = fileURL.path
            let epoch = workspace.projectEpoch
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
                      workspace.projectEpoch == epoch,
                      let idx = workspace.openTabs.firstIndex(where: { $0.editorSessionID == active.editorSessionID }),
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
                workspace.requestEditorSave(workspace.openTabs[idx], allowed: { !vaultService.isLocked })
                if workspace.activeTabID == tabID {
                    scheduleActiveTabMetricsUpdate(immediate: false, textOverride: remoteFormatted, cursorOverride: cursorTarget)
                }
            }
        }
    }

    func saveActiveTabWithCheckpoint() {
        guard !vaultService.isLocked, !workspace.isApplyingAgentCheckpoint else { return }
        guard let active = workspace.activeTab else { return }
        flushPendingSaveSideEffects()
        let width = preferences.formatOnSave ? preferences.tabWidth : nil
        workspace.requestEditorSave(active, formatWidth: width, allowed: { !vaultService.isLocked }) { saved in
            timelineService.recordSnapshot(for: active.fileURL, content: saved, label: "Saved")
            if width != nil { scheduleRemoteFormat(active: active, formatted: saved) }
            if workspace.activeTab?.editorSessionID == active.editorSessionID {
                refreshIntelligenceForActiveTab()
            }
        }
    }
}
