import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - Body

    @ViewBuilder
    public var body: some View {
        let palette = preferences.activePalette
        let theme = StudioAIChatTheme.resolve(for: palette)

        ZStack(alignment: .leading) {
            mainChatWorkspace(palette: palette, theme: theme)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(showHistoryDrawer)
                .allowsHitTesting(!showHistoryDrawer)

            // Zero-size decoupled lifecycle bridge for `onDeviceAgent.isRunning`
            StudioAgentLifecycleObserver(
                onDeviceAgent: onDeviceAgent,
                isAgentRunning: $isAgentRunning
            ) {
                refreshContextBudget()
                handleBusyTransition()
                drainQueuedPromptIfIdle()
            }

            if showHistoryDrawer {
                let effectiveWidth = measuredPanelWidth > 0 ? measuredPanelWidth : 390
                let drawerWidth = min(320, effectiveWidth * 0.88)

                Color.black.opacity(theme.isDark ? 0.46 : 0.30)
                    .ignoresSafeArea()
                    .onTapGesture {
                        dismissKeyboard()
                        withAnimation(.easeOut(duration: 0.2)) {
                            showHistoryDrawer = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(1)

                AIChatHistoryDrawer(
                    aiService: aiService,
                    projectPath: workspace.rootURL.path,
                    palette: palette,
                    isVietnamese: isVN,
                    onSelectSession: { sessionID in
                        dismissKeyboard()
                        if aiService.activeSessionID != sessionID {
                            stopActiveGeneration()
                            aiService.switchSession(to: sessionID)
                            onDeviceAgent.activePlan = nil
                            onDeviceAgent.clearLastRunSummary()
                            onDeviceAgent.clearLiveTodoItems()
                            autoFollowBottom = true
                            refreshContextBudget()
                        }
                    },
                    onCreateNewSession: {
                        startFreshChat()
                    },
                    onDeleteSession: { sessionID in
                        let deletingActive = (aiService.activeSessionID == sessionID)
                        if deletingActive {
                            stopActiveGeneration()
                        }
                        aiService.deleteSession(id: sessionID)
                        if deletingActive {
                            onDeviceAgent.activePlan = nil
                            onDeviceAgent.clearLastRunSummary()
                            onDeviceAgent.clearLiveTodoItems()
                        }
                        refreshContextBudget()
                    },
                    onOpenQuotaUsage: {
                        dismissKeyboard()
                        activeSheet = .quotaUsage
                    },
                    onOpenAISettings: {
                        dismissKeyboard()
                        activeSheet = .config
                    },
                    onOpenProjectTools: {
                        dismissKeyboard()
                        activeSheet = .projectTools(initialCommand: nil)
                    },
                    onOpenAIArena: {
                        dismissKeyboard()
                        activeSheet = .aiArena
                    },
                    onOpenSkillCreator: {
                        dismissKeyboard()
                        activeSheet = .skillCreator
                    },
                    onOpenMemoryManager: {
                        dismissKeyboard()
                        activeSheet = .memoryManager
                    },
                    onExportSessionMarkdown: { sessionID in
                        dismissKeyboard()
                        exportSessionToMarkdown(sessionID: sessionID)
                    },
                    onDismiss: {
                        dismissKeyboard()
                        withAnimation(.easeOut(duration: 0.2)) {
                            showHistoryDrawer = false
                        }
                    }
                )
                .frame(width: drawerWidth)
                .shadow(color: Color.black.opacity(0.28), radius: 14, x: 4, y: 0)
                .gesture(
                    DragGesture(minimumDistance: 16)
                        .onEnded { value in
                            if value.translation.width < -50 {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    showHistoryDrawer = false
                                }
                            }
                        }
                )
                .transition(.move(edge: .leading))
                .zIndex(2)
            }
        }
        .transaction { transaction in
            if reduceAgentMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .background(
            ZStack {
                theme.canvas.ignoresSafeArea()
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            if proxy.size.width > 0 && measuredPanelWidth != proxy.size.width {
                                measuredPanelWidth = proxy.size.width
                            }
                        }
                        .onChange(of: proxy.size.width) { newWidth in
                            if newWidth > 0 && measuredPanelWidth != newWidth {
                                measuredPanelWidth = newWidth
                            }
                        }
                }
                .allowsHitTesting(false)
            }
        )
        .onAppear {
            isAgentRunning = onDeviceAgent.isRunning
            wasBusyForAutoSpeak = isBusy
            observedCheckpointRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
            observedCheckpointStates = Dictionary(
                projectAgent.checkpoints.map { ($0.id, $0.state) },
                uniquingKeysWith: { _, latest in latest }
            )
            refreshWorkspaceCache()
            refreshContextBudget()
            let activeRoot = workspace.rootURL
            Task { @MainActor in
                await projectAgent.activate(activeRoot)
            }
            aiService.prewarmActiveProviderConnection()
            onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
            if !aiService.queuedPrompts.isEmpty && !isBusy {
                drainQueuedPromptIfIdle()
            }
        }
        .onDisappear {
            workspaceCacheTask?.cancel()
            workspaceCacheTask = nil
            followUpAlertTask?.cancel()
            followUpAlertTask = nil
            pendingFollowUpAlert = nil
            appInteractions.speech().stop()
        }
        .task {
            await aiService.refreshStaleModelsIfNeeded()
        }
        .onChange(of: activeSheet?.id) { newID in
            if newID != nil {
                dismissKeyboard()
            }
        }
        .onChange(of: workspace.fileTree) { _ in
            refreshWorkspaceCache()
        }
        .onChange(of: workspace.rootURL) { newRoot in
            activeSheet = nil
            pendingPostSheetAction = nil
            activeAlert = nil
            pendingFollowUpAlert = nil
            followUpAlertTask?.cancel()
            followUpAlertTask = nil
            showHistoryDrawer = false
            onDeviceAgent.stop()
            onDeviceAgent.clearLiveTodoItems()
            onDeviceAgent.clearLastRunSummary()
            statusNotice = nil
            observedCheckpointRoot = WorkspaceManager.canonicalPath(newRoot)
            observedCheckpointStates = [:]
            refreshWorkspaceCache()
            refreshContextBudget()
            Task { @MainActor in
                await projectAgent.activate(newRoot)
            }
            onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
        }
        .onChange(of: projectAgent.checkpoints) { newCheckpoints in
            let currentRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
            let newStateMap = Dictionary(
                newCheckpoints.map { ($0.id, $0.state) },
                uniquingKeysWith: { _, latest in latest }
            )
            if observedCheckpointRoot != currentRootCanon {
                observedCheckpointRoot = currentRootCanon
                observedCheckpointStates = newStateMap
                return
            }
            let newlyRestoredIDs = newCheckpoints.compactMap { item -> UUID? in
                guard item.state == .restored,
                      let priorState = observedCheckpointStates[item.id],
                      priorState != .restored else {
                    return nil
                }
                return item.id
            }
            observedCheckpointStates = newStateMap
            if !newlyRestoredIDs.isEmpty {
                reconcilePendingEditsAfterCheckpointRestore(
                    restoredCheckpointIDs: newlyRestoredIDs,
                    root: workspace.rootURL
                )
            }
        }
        .onChange(of: aiService.messages.count) { _ in
            refreshContextBudget()
        }
        .onChange(of: aiService.isThinking) { _ in
            refreshContextBudget()
            handleBusyTransition()
            drainQueuedPromptIfIdle()
        }
        .onChange(of: aiService.activeProfileID) { _ in
            dismissKeyboard()
            if onDeviceAgent.isRunning {
                onDeviceAgent.stop()
            }
            aiService.prewarmActiveProviderConnection()
            onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
            refreshContextBudget()
        }
        .sheet(item: $activeSheet, onDismiss: {
            guard let action = pendingPostSheetAction else { return }
            pendingPostSheetAction = nil
            guard !appInteractions.isLocked() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                guard !appInteractions.isLocked() else { return }
                action()
            }
        }) { sheet in
            switch sheet {
            case .projectTools(let initialCommand):
                ProjectAgentToolsSheet(
                    projectAgent: projectAgent,
                    workspace: workspace,
                    ai: aiService,
                    ssh: sshService,
                    initialCommand: initialCommand
                ) { result in
                    executePrompt(
                        "Phân tích kết quả SSH test thực tế dưới đây, tiếp tục công việc và đề xuất sửa lỗi nếu cần. / Analyze this actual SSH test result and propose fixes if needed.\n\n" + result.evidence,
                        mode: aiService.activeChatMode,
                        images: []
                    )
                }

            case .config:
                AIProviderSettingsSheet(aiService: aiService)

            case .quotaUsage:
                AIQuotaUsageSheet(aiService: aiService)

            case .skillCreator:
                skillCreatorSheet

            case .aiArena:
                AIArenaSheet(
                    aiService: aiService,
                    workspace: workspace,
                    preferences: preferences
                )

            case .hunkDiff(let messageID, let edits):
                AgentHunkDiffReviewSheet(
                    edits: edits,
                    palette: palette,
                    isVietnamese: isVN,
                    isApplyingDisabled: projectAgent.isApplying || workspace.isApplyingAgentCheckpoint,
                    onApplyPartialEdits: { selections in
                        applyPartialHunkEdits(selections, messageID: messageID)
                    },
                    onRejectAll: {
                        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                        let liveEdits = aiService.messages.first(where: { $0.id == messageID })?.proposedEdits
                        for edit in edits where edit.state == .pending {
                            if let live = liveEdits?.first(where: { $0.id == edit.id }), live.state != .pending {
                                continue
                            }
                            aiService.markEditState(messageID: messageID, editID: edit.id, newState: .rejected)
                        }
                    },
                    onDismiss: {
                        activeSheet = nil
                    }
                )

            case .imagePreview(let img):
                AIImageLightboxSheet(
                    attachment: img,
                    isVietnamese: isVN,
                    onDismiss: { activeSheet = nil }
                )

            case .imageAnnotator(let img):
                AIImageAnnotatorSheet(
                    attachment: img,
                    isVietnamese: isVN,
                    onSave: { updatedImage in
                        annotatedImageUpdate = AIAnnotatedImageUpdate(
                            targetID: img.id,
                            replacement: updatedImage
                        )
                        activeSheet = nil
                    },
                    onCancel: {
                        activeSheet = nil
                    }
                )

            case .codeCanvas(let language, let code):
                let canInsertInActiveTab = onInsertCodeInEditor != nil
                    && workspace.activeTab != nil
                    && workspace.activeTab?.isReadOnlyLargeFile == false
                let insertInEditorHandler: ((String) -> Void)? = canInsertInActiveTab ? { editedCode in
                    activeSheet = nil
                    guard workspace.activeTab != nil,
                          workspace.activeTab?.isReadOnlyLargeFile == false,
                          let insert = onInsertCodeInEditor else {
                        statusNotice = preferences.tr(
                            "Không có tệp đang mở có thể ghi để chèn code.",
                            "No writable active tab is open to insert code."
                        )
                        return
                    }
                    insert(editedCode)
                    statusNotice = preferences.tr(
                        "Đã chèn code từ Canvas vào trình soạn thảo.",
                        "Inserted code from Canvas into editor."
                    )
                } : nil
                AICodeCanvasSheet(
                    language: language,
                    code: code,
                    activeFileName: workspace.activeTab?.title,
                    palette: palette,
                    isVietnamese: isVN,
                    onInsertInEditor: insertInEditorHandler,
                    onSmartApply: { targetLanguage, editedCode in
                        pendingPostSheetAction = {
                            handleSmartApplyCode(language: targetLanguage, code: editedCode)
                        }
                        activeSheet = nil
                    },
                    onRunCode: { targetLanguage, editedCode in
                        pendingPostSheetAction = {
                            handleRunCodeSnippet(language: targetLanguage, code: editedCode)
                        }
                        activeSheet = nil
                    },
                    onDismiss: {
                        activeSheet = nil
                    }
                )

            case .memoryManager:
                AIMemoryManagerSheet(
                    workspaceRoot: workspace.rootURL,
                    palette: palette,
                    isVietnamese: isVN,
                    onBeforeRulesSync: {
                        guard !workspace.isApplyingAgentCheckpoint else {
                            return preferences.tr(
                                "Workspace đang bận áp dụng checkpoint — vui lòng thử lại sau.",
                                "Workspace is currently applying a checkpoint — please try again shortly."
                            )
                        }
                        guard !WorkspaceManager.hasSymlinkInRelativeChain(".3012rules", under: workspace.rootURL) else {
                            return nil
                        }
                        let rulesURL = workspace.rootURL.appendingPathComponent(".3012rules")
                        let rulesCanonical = WorkspaceManager.canonicalPath(rulesURL)
                        if let rulesTab = workspace.openTabs.first(where: {
                            WorkspaceManager.canonicalPath($0.fileURL) == rulesCanonical
                        }) {
                            if rulesTab.requiresDiskReview {
                                return preferences.tr(
                                    "Tab .3012rules đang có xung đột đĩa chờ duyệt — hãy xử lý trước khi đồng bộ.",
                                    ".3012rules has a pending disk conflict — resolve it before syncing."
                                )
                            }
                            if rulesTab.isDirty && !rulesTab.isReadOnlyLargeFile {
                                let didSave = workspace.saveTab(rulesTab.id)
                                if !didSave {
                                    return preferences.tr(
                                        "Không thể lưu thay đổi chưa lưu trong tab .3012rules — đã hủy đồng bộ để bảo vệ dữ liệu.",
                                        "Could not save unsaved edits in .3012rules — sync aborted to prevent data loss."
                                    )
                                }
                            }
                        }
                        return nil
                    },
                    onDidSyncRulesFile: {
                        let rulesURL = workspace.rootURL.appendingPathComponent(".3012rules")
                        workspace.reloadTabFromDisk(at: rulesURL)
                        workspace.reloadTree()
                    },
                    onDismiss: {
                        activeSheet = nil
                        refreshContextBudget()
                    }
                )
            }
        }
        .alert(
            activeAlertTitle,
            isPresented: Binding(
                get: { activeAlert != nil },
                set: { isPresented in
                    if !isPresented {
                        activeAlert = nil
                        lastAlertDismissedAt = Date()
                        schedulePendingFollowUpAlertFlush()
                    }
                }
            ),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .confirmLocalWorkspaceSwitch(let accountID, let target, _, _):
                Button(preferences.tr("Chuyển & tạo phiên mới", "Switch & Start Fresh Chat")) {
                    stopActiveGeneration()
                    Task {
                        await aiService.switchLocalChatGPTWorkspace(accountID: accountID, toWorkspaceID: target.id)
                    }
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .confirmCodexWorkspaceSwitch(let target, _):
                Button(preferences.tr("Chuyển & tạo phiên mới", "Switch & Start Fresh Chat")) {
                    stopActiveGeneration()
                    Task {
                        await aiService.switchCodexWorkspace(to: target.id)
                    }
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .confirmQuotaFallbackCrossBoundary(let rec):
                let safeTargetName = AIChatBrandingHelper.sanitizedName(rec.targetDisplayName)
                Button(preferences.tr("Đổi sang \(safeTargetName)", "Switch to {0}", values: ["\(safeTargetName)"])) {
                    dismissKeyboard()
                    stopActiveGeneration()
                    aiService.setActiveProfile(rec.targetProfileID)
                    aiService.dismissQuotaFallbackRecommendation()
                    statusNotice = preferences.tr(
                        "Đã chuyển sang \(safeTargetName) trong phiên cô lập mới.",
                        "Switched to {0} in a fresh isolated session.", values: ["\(safeTargetName)"])
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .confirmTimeTravel(let messageID, let checkpointIDs, _, let originSessionID):
                Button(preferences.tr("Quay lại mốc này", "Restore & Truncate"), role: .destructive) {
                    performTimeTravel(
                        toMessageID: messageID,
                        checkpointIDs: checkpointIDs,
                        originSessionID: originSessionID
                    )
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .notice:
                Button(preferences.tr("Đã hiểu", "OK"), role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .confirmLocalWorkspaceSwitch(_, let target, let sourceLabel, let crossesBoundary):
                let detail = crossesBoundary
                    ? preferences.tr(
                        "Chuyển ranh giới Personal ↔ Business sẽ tự động mở phiên chat cô lập mới để ngữ cảnh và mã nguồn không bao giờ rò rỉ chéo.",
                        "Switching across the Personal ↔ Business boundary starts a fresh isolated chat thread so code and context never cross-leak."
                    )
                    : preferences.tr(
                        "Đổi workspace sẽ mở phiên chat cô lập mới và làm mới danh sách model.",
                        "Switching workspaces starts a fresh isolated chat thread and refreshes available models."
                    )
                Text("\(sourceLabel) → \(target.displayTitle)\n\n\(detail)")

            case .confirmCodexWorkspaceSwitch(let target, let sourceLabel):
                Text(preferences.tr(
                    "\(sourceLabel) → \(target.label)\n\nChuyển ranh giới Personal ↔ Business trên Codex sẽ mở phiên chat cô lập mới để tránh rò rỉ dữ liệu.",
                    "{0} → {1}\n\nSwitching Personal ↔ Business workspaces on Codex starts a fresh isolated chat thread to prevent data cross-leak.", values: ["\(sourceLabel)", "\(target.label)"]))

            case .confirmQuotaFallbackCrossBoundary(let rec):
                Text(preferences.tr(
                    "\(rec.reason)\n\nThao tác này chuyển qua ranh giới Personal ↔ Business. Hệ thống sẽ mở phiên chat cô lập mới để ngữ cảnh và mã nguồn không rò rỉ chéo.",
                    "{0}\n\nThis switch crosses the Personal ↔ Business boundary. A fresh isolated chat thread will start so code and context never cross-leak.", values: ["\(rec.reason)"]))

            case .confirmTimeTravel(_, let checkpointIDs, let preview, _):
                if checkpointIDs.isEmpty {
                    Text(preferences.tr(
                        "Xóa toàn bộ tin nhắn sau mốc \"\(preview)\" để tiếp tục từ đây.",
                        "Removes all messages after \"{0}\" so you can continue from here.", values: ["\(preview)"]))
                } else {
                    Text(preferences.tr(
                        "Khôi phục \(checkpointIDs.count) Checkpoint file đã thay đổi sau mốc \"\(preview)\" và cắt hội thoại về đúng thời điểm này.",
                        "Restores {0} workspace Checkpoint(s) created after \"{1}\" and truncates the thread back to this point.", values: ["\(checkpointIDs.count)", "\(preview)"]))
                }

            case .notice(_, let message):
                Text(message)
            }
        }
    }
}
