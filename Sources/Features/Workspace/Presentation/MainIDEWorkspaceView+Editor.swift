import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    // MARK: - Central Editor + Floating Live Autocomplete + Markdown/Mermaid View
    @ViewBuilder
    var continuityStatusBar: some View {
        let showPendingOutbox = pcSyncService.showQueueBanner && pcSyncService.pendingOutboxCount > 0
            && workspace.editorRecoveryMessage == nil && workspace.syncReviewError == nil
            && (pcSyncService.isConnected || pcSyncService.hasActivePairedPC)
        Group {
            if !workspace.syncReviews.isEmpty || workspace.editorRecoveryMessage != nil || workspace.syncReviewError != nil || showPendingOutbox {
                HStack(spacing: 8) {
                    Button {
                        if workspace.syncReviews.isEmpty && showPendingOutbox { presentRootSheet(.pcSync) }
                        else { presentRootSheet(.syncReview) }
                    } label: {
                        Label(
                            workspace.syncReviews.isEmpty
                                ? (showPendingOutbox
                                    ? preferences.tr("Outbox chờ duyệt (\(pcSyncService.pendingOutboxCount))", "Pending Outbox ({0})", values: ["\(pcSyncService.pendingOutboxCount)"])
                                    : preferences.tr("Bản nháp & Đồng bộ", "Drafts & Sync"))
                                : preferences.tr("Duyệt đồng bộ (\(workspace.syncReviews.count))", "Review Sync ({0})", values: ["\(workspace.syncReviews.count)"]),
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if !workspace.fileProviderLinks.isEmpty {
                        Button("Files/iCloud") { presentRootSheet(.filesSync) }.font(.system(size: 12, weight: .semibold))
                    }
                    if workspace.syncReviews.isEmpty && showPendingOutbox {
                        Menu {
                            Toggle(preferences.tr("Tạm dừng xếp hàng cho dự án này", "Pause queueing for this project"), isOn: $pcSyncService.pauseWorkspaceSync)
                            Button(preferences.tr("Ẩn thanh chờ đồng bộ", "Hide pending sync banner")) {
                                pcSyncService.showQueueBanner = false
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(width: 44, height: 36)
                        }
                    } else if workspace.syncReviews.isEmpty && !showPendingOutbox {
                        Button {
                            workspace.editorRecoveryMessage = nil
                            workspace.syncReviewError = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preferences.tr("Đóng thông báo", "Dismiss Notice"))
                    }
                }
                .padding(.horizontal, 12).frame(minHeight: 36)
                .background(Color.orange.opacity(0.12))
            }
        }
    }

    @ViewBuilder
    func centralEditorAndPreviewArea(activeTab: OpenTab, palette: IDEColorPalette, isWide: Bool) -> some View {
        let showMarkdownSplit = (activeTab.language == .markdown && markdownMode == .split)
        let showMarkdownOnly = (activeTab.language == .markdown && markdownMode == .preview)
        let markdownBaseDir = activeTab.fileURL.deletingLastPathComponent()

        if activeTab.isBinaryPreview {
            BinaryPageView(url: activeTab.fileURL, palette: palette, workspace: workspace).id(activeTab.editorSessionID)
        } else if showMarkdownOnly {
            MarkdownMermaidPreviewView(markdown: activeTab.content, palette: palette, baseDirectoryURL: markdownBaseDir)
        } else if showMarkdownSplit {
            GeometryReader { splitGeo in
                if isWide {
                    let availW = max(160, splitGeo.size.width - 14)
                    let leftW = min(max(availW * editorSplitRatio, 100), max(100, availW - 100))
                    let rightW = max(100, availW - leftW)
                    HStack(spacing: 0) {
                        editorWithAutocompleteOverlay(activeTab: activeTab, palette: palette)
                            .frame(width: leftW)
                        resizableSplitBar(
                            isHorizontal: false,
                            palette: palette,
                            onDragChanged: { value in
                                if dragStartEditorSplitRatio == nil {
                                    dragStartEditorSplitRatio = editorSplitRatio
                                }
                                let baseRatio = dragStartEditorSplitRatio ?? editorSplitRatio
                                let delta = value.translation.width / max(availW, 1)
                                editorSplitRatio = min(max(baseRatio + delta, 0.22), 0.78)
                            },
                            onDragEnded: {
                                dragStartEditorSplitRatio = nil
                            },
                            onDoubleTapReset: {
                                editorSplitRatio = 0.50
                            }
                        )
                        MarkdownMermaidPreviewView(markdown: activeTab.content, palette: palette, baseDirectoryURL: markdownBaseDir)
                            .frame(width: rightW)
                    }
                } else {
                    let availH = max(160, splitGeo.size.height - 14)
                    let topH = min(max(availH * editorSplitRatio, 90), max(90, availH - 90))
                    let bottomH = max(90, availH - topH)
                    VStack(spacing: 0) {
                        editorWithAutocompleteOverlay(activeTab: activeTab, palette: palette)
                            .frame(height: topH)
                        resizableSplitBar(
                            isHorizontal: true,
                            palette: palette,
                            onDragChanged: { value in
                                if dragStartEditorSplitRatio == nil {
                                    dragStartEditorSplitRatio = editorSplitRatio
                                }
                                let baseRatio = dragStartEditorSplitRatio ?? editorSplitRatio
                                let delta = value.translation.height / max(availH, 1)
                                editorSplitRatio = min(max(baseRatio + delta, 0.22), 0.78)
                            },
                            onDragEnded: {
                                dragStartEditorSplitRatio = nil
                            },
                            onDoubleTapReset: {
                                editorSplitRatio = 0.50
                            }
                        )
                        MarkdownMermaidPreviewView(markdown: activeTab.content, palette: palette, baseDirectoryURL: markdownBaseDir)
                            .frame(height: bottomH)
                    }
                }
            }
        } else {
            editorWithAutocompleteOverlay(activeTab: activeTab, palette: palette)
        }
    }

    @ViewBuilder
    func bottomSplitSection(totalHeight: CGFloat, palette: IDEColorPalette) -> some View {
        let minBottomH: CGFloat = min(120, max(72, totalHeight * 0.25))
        let maxBottomH = max(minBottomH, min(totalHeight * 0.80, totalHeight - 110))
        let activeBottomH = min(
            max(customBottomPanelHeight ?? bottomDetent.height(in: totalHeight), minBottomH),
            maxBottomH
        )
        resizableSplitBar(
            isHorizontal: true,
            palette: palette,
            onDragChanged: { value in
                if dragStartBottomHeight == nil {
                    dragStartBottomHeight = activeBottomH
                }
                let base = dragStartBottomHeight ?? activeBottomH
                customBottomPanelHeight = min(max(base - value.translation.height, 120), maxBottomH)
            },
            onDragEnded: {
                dragStartBottomHeight = nil
            },
            onDoubleTapReset: {
                customBottomPanelHeight = nil
            }
        )
        BottomConsolePreviewPanel(
            selectedTab: $bottomTab,
            detent: $bottomDetent,
            runner: runner,
            liveServer: liveServer,
            sshService: sshService,
            daemonService: daemonService,
            workspace: workspace,
            preferences: preferences,
            intelligence: intelligence,
            aiService: aiService,
            gitService: gitService,
            xtoolService: xtoolService,
            theosService: theosService,
            onJumpToLine: { line in
                triggerJumpToLine(line)
            },
            onFixDiagnosticWithAgent: { diag in
                fixDiagnosticWithAgent(diag)
            },
            onOpenDaemonManager: {
                presentRootSheet(.daemonManager)
            },
            onOpenShareSheet: {
                presentRootSheet(.liveShare)
            },
            onFixRawErrorWithAgent: { rawError in
                fixRawErrorWithAgent(rawError)
            },
            onOpenSSHQuickSheet: {
                presentRootSheet(.sshQuick)
            },
            onClose: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showBottomPanel = false
                }
            }
        )
        .frame(height: activeBottomH)
        .onChange(of: bottomDetent) { _ in
            customBottomPanelHeight = nil
        }
    }

    @ViewBuilder
    func rightAISplitSection(totalWidth: CGFloat, palette: IDEColorPalette) -> some View {
        // The editor must remain usable next to the 14pt divider, even after docking the sidebar.
        let limits = WorkspaceSplitLimits(width: totalWidth)
        let maxAIW = limits.maximum
        let activeAIW = isAIChatFullScreenOnPad
            ? totalWidth
            : min(max(totalWidth * rightAIPanelRatio, limits.minimum), maxAIW)

        if !isAIChatFullScreenOnPad {
            resizableSplitBar(
                isHorizontal: false,
                palette: palette,
                onDragChanged: { value in
                    if dragStartRightAIWidth == nil {
                        dragStartRightAIWidth = activeAIW
                    }
                    let baseW = dragStartRightAIWidth ?? activeAIW
                    let clampedW = min(max(baseW - value.translation.width, limits.minimum), maxAIW)
                    rightAIPanelRatio = clampedW / max(totalWidth, 1)
                },
                onDragEnded: {
                    dragStartRightAIWidth = nil
                },
                onDoubleTapReset: {
                    rightAIPanelRatio = 0.38
                }
            )
        }
        AIAgentSidePanel(
            aiService: aiService,
            onDeviceAgent: onDeviceAgent,
            workspace: workspace,
            runner: runner,
            preferences: preferences,
            projectAgent: projectAgent,
            sshService: sshService,
            intelligence: intelligence,
            gitService: gitService,
            theosService: theosService,
            onClose: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showRightAIPanel = false
                    isAIChatFullScreenOnPad = false
                }
            },
            isFullScreenMode: isAIChatFullScreenOnPad,
            onToggleFullScreen: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isAIChatFullScreenOnPad.toggle()
                }
            },
            onCaptureLivePreview: {
                await LivePreviewSnapshotBridge.shared.captureJPEGData()
            },
            onInsertCodeInEditor: { code in
                insertAICodeAtCursor(code)
            }
        )
        .frame(width: activeAIW)
    }

    @ViewBuilder
    private func resizableSplitBar(
        isHorizontal: Bool,
        palette: IDEColorPalette,
        onDragChanged: @escaping (DragGesture.Value) -> Void,
        onDragEnded: @escaping () -> Void,
        onDoubleTapReset: @escaping () -> Void
    ) -> some View {
        ZStack {
            Rectangle()
                .fill(Color(hex: palette.headerBackground).opacity(0.90))
            Capsule()
                .fill(Color(hex: palette.foreground).opacity(0.33))
                .frame(
                    width: isHorizontal ? 38 : 3.5,
                    height: isHorizontal ? 3.5 : 38
                )
        }
        .frame(height: isHorizontal ? 14 : nil)
        .frame(width: isHorizontal ? nil : 14)
        .frame(maxWidth: isHorizontal ? .infinity : nil, maxHeight: isHorizontal ? nil : .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    onDragChanged(value)
                }
                .onEnded { _ in
                    onDragEnded()
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.easeInOut(duration: 0.18)) {
                onDoubleTapReset()
            }
        }
        .accessibilityElement()
        .accessibilityLabel(isHorizontal ? "Console" : "Agent")
        .accessibilityAction { onDoubleTapReset() }
    }

    @ViewBuilder
    private func editorWithAutocompleteOverlay(activeTab: OpenTab, palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            if !activeTab.isReadOnlyLargeFile && metrics.value.hasConflicts {
                mergeConflictInlineBanner(activeTab: activeTab, palette: palette)
            }

            if stickyScrollEnabled && !stickyScopeText.isEmpty {
                stickyScrollScopeBar(palette: palette)
            }

            ZStack(alignment: .bottomLeading) {
                makeRunestoneEditor(activeTab: activeTab)
                    .id(activeTab.isReadOnlyLargeFile)

                // Floating VS Code Smart IntelliSense & Parameter Signature Widget (hidden when keyboard closes)
                if isEditorKeyboardActive && preferences.enableCodeCompletion && (!intelligence.completions.isEmpty || intelligence.activeSignatureHint != nil) {
                    liveAutocompleteFloatingBar(palette: palette)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
    }

    private func makeRunestoneEditor(activeTab: OpenTab) -> RunestoneEditorView {
        var editor = RunestoneEditorView(
            fileURL: activeTab.fileURL,
            text: activeTab.content,
            language: activeTab.language,
            preferences: preferences,
            isEditable: !workspace.isApplyingAgentCheckpoint && !activeTab.isReadOnlyLargeFile,
            initialSelection: NSRange(location: activeTab.selectedRangeLocation, length: activeTab.selectedRangeLength),
            highlightedRanges: mergedHighlightedRanges(for: activeTab),
            completionRequest: completionRequest,
            jumpRequest: jumpRequest,
            selectRangeRequest: selectRangeRequest,
            quickActionRequest: quickActionRequest,
            toggleCommentToken: toggleCommentToken,
            onAcceptPrimaryCompletion: {
                guard preferences.enableCodeCompletion, let top = intelligence.completions.first else {
                    return false
                }
                applyCompletionCandidate(top)
                return true
            },
            onTextChange: { updatedCode, range in
                guard workspace.activeTabID == activeTab.id else { return }
                workspace.updateActiveContent(updatedCode, selectedRange: range, autoSave: preferences.enableAutoSave)
                let allSnips = extStore.snippets
                intelligence.updateCompletions(
                    in: updatedCode,
                    selectedRange: range,
                    language: activeTab.language,
                    snippets: allSnips,
                    enabled: preferences.enableCodeCompletion
                )
                intelligence.scheduleAnalysis(
                    code: updatedCode,
                    language: activeTab.language,
                    fileName: activeTab.title,
                    cursorLocation: range.location,
                    diagnosticsEnabled: preferences.enableLiveDiagnostics,
                    sshService: sshService
                )
                if showInlineFindBar {
                    recomputeFindMatches(in: updatedCode, jumpToFirst: false)
                }
                scheduleStickyScopeUpdate(immediate: false)
                scheduleActiveTabMetricsUpdate(immediate: false, textOverride: updatedCode, cursorOverride: range.location)
                scheduleInlineGhostCompletion(
                    for: activeTab.id,
                    text: updatedCode,
                    cursorRange: range,
                    fileName: activeTab.title,
                    language: activeTab.language
                )
            },
            onSelectionChange: { range in
                guard workspace.activeTabID == activeTab.id else { return }
                let previousLocation = workspace.activeTab?.selectedRangeLocation ?? activeTab.selectedRangeLocation
                let previousLength = workspace.activeTab?.selectedRangeLength ?? activeTab.selectedRangeLength
                let selectionChanged = (range.location != previousLocation || range.length != previousLength)
                workspace.updateSelectionOnly(range)
                if selectionChanged || range.length > 0 {
                    dismissInlineGhostSuggestion()
                }
                let liveText = workspace.activeTab?.content ?? activeTab.content
                if range.length > 0 {
                    intelligence.clearCompletions()
                } else if let top = intelligence.completions.first,
                          top.replaceRange.location < 0 || range.location < top.replaceRange.location ||
                          range.location - top.replaceRange.location > top.replaceRange.length {
                    intelligence.clearCompletions()
                }
                scheduleStickyScopeUpdate(immediate: false)
                scheduleActiveTabMetricsUpdate(immediate: false, textOverride: liveText, cursorOverride: range.location)
            },
            onToggleAI: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showRightAIPanel.toggle()
                    if showRightAIPanel {
                        isFullScreenZenMode = false
                    }
                }
            },
            onTriggerGoToLine: {
                goToLineInput = "\(metrics.value.cursorLine)"
                showGoToLineAlert = true
            },
            onTriggerFindBar: {
                openInlineFindBar()
            },
            onEditingChanged: { active in
                isEditorKeyboardActive = active
                if !active {
                    intelligence.clearCompletions()
                    dismissInlineGhostSuggestion()
                }
            },
            ghostSuggestion: preferences.enableInlineGhostText ? inlineGhostSuggestion : nil,
            onAcceptGhostSuggestion: {
                acceptInlineGhostSuggestion()
            },
            onDismissGhostSuggestion: {
                dismissInlineGhostSuggestion()
            }
        )
        editor.completionGhostSuggestion = preferences.enableCodeCompletion ? intelligence.completions.first : nil
        editor.onFlushPendingEditForFile = { pendingURL, updatedCode, range in
            guard !vaultService.isLocked, !workspace.isApplyingAgentCheckpoint else { return }
            let targetStd = pendingURL.standardizedFileURL
            if workspace.activeTabID == targetStd {
                workspace.updateActiveContent(updatedCode, selectedRange: range, autoSave: preferences.enableAutoSave)
            } else if let idx = workspace.openTabs.firstIndex(where: { $0.id == targetStd || $0.fileURL.standardizedFileURL == targetStd }),
                      !workspace.openTabs[idx].isReadOnlyLargeFile {
                let changed = workspace.openTabs[idx].content != updatedCode
                    || workspace.openTabs[idx].selectedRangeLocation != range.location
                    || workspace.openTabs[idx].selectedRangeLength != range.length
                guard changed else { return }
                workspace.openTabs[idx].content = updatedCode
                workspace.openTabs[idx].selectedRangeLocation = range.location
                workspace.openTabs[idx].selectedRangeLength = range.length
                if preferences.enableAutoSave {
                    workspace.requestEditorSave(workspace.openTabs[idx])
                }
            }
        }
        return editor
    }

    @ViewBuilder
    private func mergeConflictInlineBanner(activeTab: OpenTab, palette: IDEColorPalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.merge")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundColor(.orange)

            Text(preferences.tr("Phát hiện xung đột Git Merge", "Git Merge Conflicts Detected"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(Color(hex: palette.foreground))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                presentRootSheet(.mergeConflict)
            } label: {
                Text(preferences.tr("Giải quyết 3-Way", "Resolve 3-Way"))
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.orange)
                    .foregroundColor(.white)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preferences.tr("Giải quyết xung đột Git Merge cho \(activeTab.title)", "Resolve 3-Way Git Merge Conflicts for {0}", values: ["\(activeTab.title)"]))
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Color.orange.opacity(palette.isDark ? 0.16 : 0.12))
        .overlay(alignment: .bottom) {
            Divider().overlay(Color.orange.opacity(0.32))
        }
    }

    private func completionKindColor(_ kind: CompletionKind, palette: IDEColorPalette) -> Color {
        switch kind {
        case .emmet: return .orange
        case .snippet: return Color(hex: palette.accent)
        case .method, .function: return Color(hex: palette.function)
        case .type: return Color(hex: palette.typeName)
        case .property: return Color(hex: palette.property)
        case .variable: return Color(hex: palette.variable)
        case .keyword: return Color(hex: palette.keyword)
        case .module: return Color(hex: palette.string)
        }
    }

    @ViewBuilder
    private func liveAutocompleteFloatingBar(palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            // 1. Live Function Parameter Signature Callout (when typing inside fn(...))
            if let sig = intelligence.activeSignatureHint {
                HStack(spacing: 6) {
                    Image(systemName: "function")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.function))
                    Text(sig)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if intelligence.completions.isEmpty {
                        Button {
                            intelligence.clearCompletions()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(hex: palette.editorBackground).opacity(0.9))
                .cornerRadius(6)
            }

            // 2. Fuzzy / CamelCase / Member Dot / Emmet Completion Strip
            if !intelligence.completions.isEmpty {
                HStack(spacing: 6) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(intelligence.completions.enumerated()), id: \.element.id) { idx, item in
                                Button {
                                    applyCompletionCandidate(item)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: item.kind.systemIcon)
                                            .symbolRenderingMode(.hierarchical)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(completionKindColor(item.kind, palette: palette))

                                        Text(item.label)
                                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                                            .foregroundColor(Color(hex: palette.foreground))

                                        Text(item.detail)
                                            .font(.system(size: 10))
                                            .foregroundColor(Color(hex: palette.gutterForeground))
                                            .lineLimit(1)

                                        if idx == 0 {
                                            Text("Tab")
                                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Color(hex: palette.accent).opacity(0.22))
                                                .foregroundColor(Color(hex: palette.accent))
                                                .cornerRadius(3)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color(hex: palette.editorBackground))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7)
                                            .stroke(idx == 0 ? Color(hex: palette.accent).opacity(0.8) : (palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10)), lineWidth: 1)
                                    )
                                    .cornerRadius(7)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Button {
                        intelligence.clearCompletions()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .frame(width: 24, height: 24)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(hex: palette.headerBackground).opacity(0.97))
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color(hex: palette.currentLineBackground), lineWidth: 1)
        )
        .cornerRadius(9)
        .shadow(color: .black.opacity(0.32), radius: 8, x: 0, y: 3)
    }
}

private struct WorkspaceSplitLimits {
    let minimum: CGFloat
    let maximum: CGFloat

    init(width: CGFloat) {
        let available = max(0, width - 14)
        let editor = min(320, available / 2)
        minimum = min(340, available - editor)
        maximum = max(minimum, min(available - editor, width * 0.65))
    }
}
