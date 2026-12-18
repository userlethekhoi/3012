import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    @ViewBuilder
    func editorAndBuildSheetContent(for sheet: ActiveRootSheet, palette: IDEColorPalette) -> some View {
        switch sheet {
        case .symbolOutline:
            if let activeTab = workspace.activeTab {
                SymbolOutlineSheet(
                    fileName: activeTab.title,
                    symbols: intelligence.symbols,
                    palette: palette,
                    onSelectLine: { line in
                        triggerJumpToLine(line)
                    }
                )
            } else {
                missingActiveFileSheetFallback(palette: palette) {
                    dismissRootSheetProgrammatically()
                }
            }
        case .languagePicker:
            if let activeTab = workspace.activeTab {
                LanguageModePickerSheet(
                    fileName: activeTab.title,
                    autoDetectedLanguage: CodeLanguage.detect(
                        from: activeTab.fileURL,
                        contentSample: String(activeTab.content.prefix(1200))
                    ),
                    currentOverride: activeTab.languageOverride,
                    palette: palette,
                    onSelectOverride: { overrideLang in
                        workspace.setLanguageOverrideForActiveTab(overrideLang)
                        refreshIntelligenceForActiveTab()
                        scheduleStickyScopeUpdate(immediate: true)
                    }
                )
            } else {
                missingActiveFileSheetFallback(palette: palette) {
                    dismissRootSheetProgrammatically()
                }
            }
        case .timeline:
            if let activeTab = workspace.activeTab {
                FileTimelineSheet(
                    fileURL: activeTab.fileURL,
                    currentContent: activeTab.content,
                    timelineService: timelineService,
                    onRestoreContent: { restored in
                        guard !vaultService.isLocked,
                              !workspace.isApplyingAgentCheckpoint,
                              let current = workspace.activeTab,
                              current.id == activeTab.id,
                              !current.isReadOnlyLargeFile,
                              !current.requiresDiskReview else { return }
                        let wasPreview = (current.language == .markdown && markdownMode == .preview)
                        if wasPreview { markdownMode = .editor }
                        let docLen = (current.content as NSString).length
                        let cursorTarget = min(current.selectedRangeLocation, (restored as NSString).length)
                        if wasPreview {
                            workspace.updateActiveContent(
                                restored,
                                selectedRange: NSRange(location: cursorTarget, length: 0),
                                autoSave: preferences.enableAutoSave
                            )
                        } else {
                            completionRequest = CompletionReplacementRequest(
                                token: EditorRequestTokenGenerator.next(),
                                range: NSRange(location: 0, length: docLen),
                                replacement: restored,
                                cursorOffset: cursorTarget
                            )
                        }
                        timelineService.recordSnapshot(for: current.fileURL, content: restored, label: "Restored Snapshot")
                        refreshIntelligenceForActiveTab()
                        scheduleActiveTabMetricsUpdate(immediate: true, textOverride: restored, cursorOverride: cursorTarget)
                    }
                )
            } else {
                missingActiveFileSheetFallback(palette: palette) {
                    dismissRootSheetProgrammatically()
                }
            }
        case .codeSnap:
            if let activeTab = workspace.activeTab {
                CodeSnapPreviewSheet(
                    fileName: activeTab.title,
                    fullCode: activeTab.content,
                    selectedRange: NSRange(location: activeTab.selectedRangeLocation, length: activeTab.selectedRangeLength),
                    language: activeTab.language,
                    preferences: preferences
                )
            } else {
                missingActiveFileSheetFallback(palette: palette) {
                    dismissRootSheetProgrammatically()
                }
            }
        case .inlineAIEdit:
            if let activeTab = workspace.activeTab,
               !activeTab.isReadOnlyLargeFile,
               !activeTab.requiresDiskReview,
               !isSensitiveFileURL(activeTab.fileURL) {
                let capturedTabID = activeTab.id
                InlineAIEditSheet(
                    fileName: activeTab.title,
                    languageName: activeTab.language.rawValue,
                    fullCode: activeTab.content,
                    selectedRange: NSRange(location: activeTab.selectedRangeLocation, length: activeTab.selectedRangeLength),
                    aiService: aiService,
                    preferences: preferences,
                    workspace: workspace,
                    fileURL: activeTab.fileURL,
                    targetTabID: activeTab.id
                ) { range, replacement in
                    guard !vaultService.isLocked,
                          !workspace.isApplyingAgentCheckpoint,
                          let current = workspace.activeTab,
                          current.id == capturedTabID,
                          !current.isReadOnlyLargeFile,
                          !current.requiresDiskReview,
                          !isSensitiveFileURL(current.fileURL) else { return }
                    let nsCurrent = current.content as NSString
                    guard range.location >= 0,
                          range.length >= 0,
                          range.location <= nsCurrent.length,
                          range.length <= nsCurrent.length - range.location else { return }
                    let wasPreview = (current.language == .markdown && markdownMode == .preview)
                    if wasPreview {
                        markdownMode = .editor
                        let updated = nsCurrent.replacingCharacters(in: range, with: replacement)
                        let cursorTarget = range.location + (replacement as NSString).length
                        workspace.updateActiveContent(
                            updated,
                            selectedRange: NSRange(location: cursorTarget, length: 0),
                            autoSave: preferences.enableAutoSave
                        )
                        scheduleActiveTabMetricsUpdate(immediate: true, textOverride: updated, cursorOverride: cursorTarget)
                    } else {
                        completionRequest = CompletionReplacementRequest(
                            token: EditorRequestTokenGenerator.next(),
                            range: range,
                            replacement: replacement,
                            cursorOffset: (replacement as NSString).length
                        )
                    }
                    refreshIntelligenceForActiveTab()
                }
            } else {
                missingActiveFileSheetFallback(palette: palette) {
                    dismissRootSheetProgrammatically()
                }
            }
        case .mergeConflict:
            if let activeTab = workspace.activeTab {
                let displayFileName = workspace.relativePathIfInsideRoot(activeTab.fileURL) ?? activeTab.title
                let isSensitive = isSensitiveFileURL(activeTab.fileURL)
                GitMergeConflictSheet(
                    fileName: displayFileName,
                    initialContent: activeTab.content,
                    onApplyResolved: { resolvedText in
                        applyMergeConflictResolution(resolvedText, for: activeTab)
                    },
                    onAskAIMerge: isSensitive ? nil : { block in
                        askAIToResolveMergeConflict(fileName: displayFileName, fileURL: activeTab.fileURL, block: block)
                    }
                )
            } else {
                missingActiveFileSheetFallback(palette: palette) {
                    dismissRootSheetProgrammatically()
                }
            }
        case .theosBuilder:
            TheosBuilderSheet(
                theosService: theosService,
                workspace: workspace,
                sshService: sshService,
                runner: runner,
                preferences: preferences
            )
        case .xtoolBuilder:
            XtoolBuilderSheet(
                xtoolService: xtoolService,
                workspace: workspace,
                sshService: sshService,
                runner: runner,
                preferences: preferences
            )
        case .serverKiosk:
            ServerKioskModeSheet(
                liveServer: liveServer,
                daemonService: daemonService,
                workspace: workspace,
                preferences: preferences,
                onOpenSSH: { presentRootSheet(.sshQuick) },
                onOpenDaemonManager: { presentRootSheet(.daemonManager) }
            )
        default:
            missingActiveFileSheetFallback(palette: palette) {
                dismissRootSheetProgrammatically()
            }
        }
    }
}
