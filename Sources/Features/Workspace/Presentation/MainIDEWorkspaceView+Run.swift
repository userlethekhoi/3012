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
    func triggerSmartRun() {
        guard !vaultService.isLocked, !workspace.isApplyingAgentCheckpoint else { return }
        if runner.canStopExecution { runner.stopExecution(); return }
        guard !runner.isRunning else {
            bottomTab = .output
            withAnimation { showBottomPanel = true }
            return
        }
        guard let initialActive = workspace.activeTab,
              initialActive.id == workspace.activeTabID,
              !initialActive.isReadOnlyLargeFile,
              !initialActive.requiresDiskReview else { return }
        if workspace.baselineLoad != nil {
            workspace.afterBaseline {
                guard workspace.activeTab?.editorSessionID == initialActive.editorSessionID,
                      !runner.canStopExecution, !runner.isRunning else { return }
                triggerSmartRun()
            }
            return
        }
        guard DocumentSave.perform(
            flush: flushPendingSaveSideEffects,
            format: applyFormatOnSaveIfEnabled,
            persist: { workspace.saveActiveTab() }
        ) else { return }
        guard let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview else { return }

        if isTheosBuildContext(activeTab: active) {
            if (theosService.buildMode == .directVPSTerminal || theosService.buildMode == .privateSSHVPS) && !sshService.isConnected {
                presentRootSheet(.sshQuick)
                return
            }
            if theosService.buildMode == .communityServer && !theosService.hasAcceptedPrivacyConsent {
                presentRootSheet(.theosBuilder)
                return
            }
            let targetTheosRoot = theosService.resolveTheosProjectRoot(
                activeFileURL: active.fileURL,
                workspaceRoot: workspace.rootURL
            ) ?? workspace.rootURL
            guard workspace.saveAllTabs() else { return }
            bottomTab = (theosService.buildMode == .directVPSTerminal) ? .terminal : .output
            withAnimation { showBottomPanel = true }
            theosService.startBuild(
                workspaceRoot: targetTheosRoot,
                sshService: sshService,
                runner: runner,
                workspace: workspace,
                onWorkspaceChanged: { [weak workspace] in
                    workspace?.reloadTree()
                }
            )
            return
        }

        if isXtoolBuildContext(activeTab: active) {
            if xtoolService.buildMode == .privateSSHVPS && !sshService.isConnected {
                presentRootSheet(.xtoolBuilder)
                return
            }
            guard workspace.saveAllTabs() else { return }
            bottomTab = .output
            withAnimation { showBottomPanel = true }
            xtoolService.startBuild(
                workspaceRoot: workspace.rootURL,
                sshService: sshService,
                runner: runner,
                onWorkspaceChanged: { [weak workspace] in
                    workspace?.reloadTree()
                }
            )
            return
        }

        if active.language == .markdown {
            markdownMode = (markdownMode == .preview) ? .editor : .preview
            return
        }

        if active.language == .html || active.language == .css || active.language == .scss {
            if !liveServer.isRunning {
                // Split Preview runs in-app; keep-alive activates lazily on Safari/Share
                liveServer.start(serving: workspace.rootURL, keepAliveInBackground: false)
            } else {
                liveServer.notifyFileChanged()
            }
            bottomTab = .livePreview
            withAnimation { showBottomPanel = true }
        } else {
            bottomTab = .output
            withAnimation { showBottomPanel = true }
            guard workspace.saveAllTabs() else { return }
            let runRoot = workspace.rootURL
            let runTabID = active.id
            let runEntry = workspace.relativePath(for: active.fileURL)
            let runCode = active.content
            let runLanguage = active.language
            let runTitle = active.title
            Task { @MainActor () -> Void in
                guard !vaultService.isLocked,
                      !workspace.isApplyingAgentCheckpoint,
                      workspace.rootURL == runRoot,
                      workspace.activeTabID == runTabID else { return }
                await runner.runCode(code: runCode, language: runLanguage, fileName: runTitle, sshService: sshService,
                                     projectRoot: runRoot, entryPath: runEntry)
            }
        }
    }

    func formatActiveFile() {
        guard !vaultService.isLocked,
              !workspace.isApplyingAgentCheckpoint,
              let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview else { return }
        let tabID = active.id
        let filePath = active.fileURL.path
        let originalContent = active.content
        let lang = active.language
        let width = preferences.tabWidth
        Task { @MainActor () -> Void in
            let formatted = await CodeFormatterService.format(
                originalContent,
                language: lang,
                tabWidth: width,
                sshService: sshService,
                filePath: filePath
            )
            guard !vaultService.isLocked,
                  !workspace.isApplyingAgentCheckpoint,
                  let current = workspace.activeTab,
                  current.id == tabID,
                  !current.isReadOnlyLargeFile,
                  !current.requiresDiskReview,
                  current.content == originalContent,
                  formatted != originalContent else { return }
            let docLen = (originalContent as NSString).length
            let targetCursor = min(current.selectedRangeLocation, (formatted as NSString).length)
            let wasPreview = (current.language == .markdown && markdownMode == .preview)
            if wasPreview {
                markdownMode = .editor
                workspace.updateActiveContent(
                    formatted,
                    selectedRange: NSRange(location: targetCursor, length: 0),
                    autoSave: preferences.enableAutoSave
                )
                scheduleActiveTabMetricsUpdate(immediate: false, textOverride: formatted, cursorOverride: targetCursor)
            } else {
                completionRequest = CompletionReplacementRequest(
                    token: EditorRequestTokenGenerator.next(),
                    range: NSRange(location: 0, length: docLen),
                    replacement: formatted,
                    cursorOffset: targetCursor
                )
            }
            refreshIntelligenceForActiveTab()
        }
    }

    func checkSyntaxAndLSPDiagnostics() {
        guard let active = workspace.activeTab else { return }
        bottomTab = .problems
        withAnimation { showBottomPanel = true }
        intelligence.scheduleAnalysis(
            code: active.content,
            language: active.language,
            fileName: active.title,
            cursorLocation: active.selectedRangeLocation,
            diagnosticsEnabled: true,
            sshService: sshService
        )
    }

    func insertTextIntoActiveTab(_ snippet: String) {
        guard !vaultService.isLocked,
              !workspace.isApplyingAgentCheckpoint,
              let active = workspace.activeTab,
              active.id == workspace.activeTabID,
              !active.isReadOnlyLargeFile,
              !active.requiresDiskReview else { return }
        let ns = active.content as NSString
        let loc = min(max(0, active.selectedRangeLocation), ns.length)
        let len = min(max(0, active.selectedRangeLength), ns.length - loc)
        let targetRange = NSRange(location: loc, length: len)
        let snippetLen = (snippet as NSString).length
        let wasPreview = (active.language == .markdown && markdownMode == .preview)
        if wasPreview {
            markdownMode = .editor
            let updated = ns.replacingCharacters(in: targetRange, with: snippet)
            let nextCursor = loc + snippetLen
            workspace.updateActiveContent(
                updated,
                selectedRange: NSRange(location: nextCursor, length: 0),
                autoSave: preferences.enableAutoSave
            )
            scheduleActiveTabMetricsUpdate(immediate: false, textOverride: updated, cursorOverride: nextCursor)
        } else {
            completionRequest = CompletionReplacementRequest(
                token: EditorRequestTokenGenerator.next(),
                range: targetRange,
                replacement: snippet,
                cursorOffset: snippetLen
            )
        }
        refreshIntelligenceForActiveTab()
    }

    func insertAICodeAtCursor(_ code: String) {
        guard !vaultService.isLocked, !code.isEmpty else { return }
        dismissInlineGhostSuggestion()
        insertTextIntoActiveTab(code)
    }

    func dismissInlineGhostSuggestion() {
        ghostCompletionRunID &+= 1
        ghostCompletionTask?.cancel()
        ghostCompletionTask = nil
        if inlineGhostSuggestion != nil {
            inlineGhostSuggestion = nil
        }
    }

    var isAIPanelObscuringEditor: Bool {
        guard showRightAIPanel else { return false }
        if !isWideWorkspaceLayout {
            return true
        }
        return !isFullScreenZenMode && isAIChatFullScreenOnPad
    }

    func scheduleInlineGhostCompletion(
        for tabID: URL,
        text: String,
        cursorRange: NSRange,
        fileName: String,
        language: CodeLanguage
    ) {
        ghostCompletionRunID &+= 1
        let runID = ghostCompletionRunID
        ghostCompletionTask?.cancel()
        ghostCompletionTask = nil
        if inlineGhostSuggestion != nil {
            inlineGhostSuggestion = nil
        }

        guard preferences.enableInlineGhostText,
              !vaultService.isLocked,
              !isAIPanelObscuringEditor,
              cursorRange.length == 0,
              !text.isEmpty,
              text.utf8.count <= 256 * 1024 else {
            return
        }

        if let active = workspace.activeTab, active.id == tabID {
            guard !active.isReadOnlyLargeFile,
                  !active.requiresDiskReview,
                  !isSensitiveFileURL(active.fileURL),
                  !AgentContextSecretGuard.isSensitivePath(fileName) else {
                return
            }
        }

        let cursorOffset = cursorRange.location
        let languageName = language.rawValue

        ghostCompletionTask = Task { @MainActor () -> Void in
            defer {
                if ghostCompletionRunID == runID {
                    ghostCompletionTask = nil
                }
            }
            try? await Task.sleep(nanoseconds: 480_000_000)
            guard !Task.isCancelled,
                  ghostCompletionRunID == runID,
                  preferences.enableInlineGhostText,
                  !vaultService.isLocked,
                  !isAIPanelObscuringEditor,
                  let currentTab = workspace.activeTab,
                  currentTab.id == tabID,
                  !currentTab.isReadOnlyLargeFile,
                  currentTab.selectedRangeLength == 0,
                  currentTab.selectedRangeLocation == cursorOffset,
                  currentTab.content == text else {
                return
            }

            let suggestion = await aiService.requestInlineGhostCompletion(
                fullText: text,
                cursorUTF16Offset: cursorOffset,
                fileName: fileName,
                language: languageName
            )

            guard !Task.isCancelled,
                  ghostCompletionRunID == runID,
                  preferences.enableInlineGhostText,
                  !vaultService.isLocked,
                  !isAIPanelObscuringEditor,
                  let latestTab = workspace.activeTab,
                  latestTab.id == tabID,
                  !latestTab.isReadOnlyLargeFile,
                  latestTab.selectedRangeLength == 0,
                  latestTab.selectedRangeLocation == cursorOffset,
                  latestTab.content == text,
                  let suggestion,
                  !suggestion.isEmpty else {
                return
            }
            inlineGhostSuggestion = suggestion
        }
    }

    func acceptInlineGhostSuggestion() {
        guard let suggestion = inlineGhostSuggestion,
              !suggestion.isEmpty,
              !vaultService.isLocked,
              let active = workspace.activeTab,
              !active.isReadOnlyLargeFile,
              !workspace.isApplyingAgentCheckpoint else {
            dismissInlineGhostSuggestion()
            return
        }
        dismissInlineGhostSuggestion()
        intelligence.clearCompletions()
        let ns = active.content as NSString
        let loc = min(max(0, active.selectedRangeLocation), ns.length)
        let len = min(max(0, active.selectedRangeLength), ns.length - loc)
        let insertionLength = (suggestion as NSString).length
        completionRequest = CompletionReplacementRequest(
            token: EditorRequestTokenGenerator.next(),
            range: NSRange(location: loc, length: len),
            replacement: suggestion,
            cursorOffset: insertionLength
        )
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
