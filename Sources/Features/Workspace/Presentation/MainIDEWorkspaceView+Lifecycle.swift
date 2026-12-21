import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    func syncWorkspaceGeometry(width: CGFloat) {
        guard width > 0 else { return }
        if workspaceWidth != width {
            workspaceWidth = width
        }
        let wide = width >= 680
        if isWideWorkspaceLayout != wide {
            isWideWorkspaceLayout = wide
        }
        if !hasResolvedWorkspaceLayout {
            hasResolvedWorkspaceLayout = true
            consumePendingNotificationOpenAIChatIfReady()
        }
    }

    func openPendingDaemon() {
        guard DaemonNotifications.pending, !vaultService.isLocked else { return }
        DaemonNotifications.pending = false
        presentRootSheet(.daemonManager)
    }

    private func consumePendingNotificationOpenAIChatIfReady() {
        openPendingDaemon()
        guard hasResolvedWorkspaceLayout,
              App3012NotificationDelegate.pendingOpenAIChatOnAppear,
              !vaultService.isLocked else {
            return
        }
        App3012NotificationDelegate.pendingOpenAIChatOnAppear = false
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            isFullScreenZenMode = false
            showRightAIPanel = true
        }
    }

    func applyWorkspaceLifecycleModifiers<Content: View>(to content: Content) -> some View {
        content
            .environment(\.workspaceDropPath, rootDropPath)
            .environment(\.importFolderHere, { path in
                guard !vaultService.isLocked, rootDropImportTask == nil else { return }
                folderPickerTarget = path
                folderPickerEpoch = workspace.projectEpoch
                dropFolderPicker = true
            })
            .fileImporter(isPresented:$dropFolderPicker,allowedContentTypes:[.folder],onCompletion:importFolderHere)
            .background(NativeFileDrop(
                enabled: !vaultService.isLocked && rootDropImportTask == nil && !workspace.isApplyingAgentCheckpoint,
                directory:"",hover:{ rootDropPath = $0 },
                accept:{ providers,path in handleRootFileDrop(providers,destination:path) }
            ))
            .onChange(of:workspace.projectEpoch) { _ in rootDropPath = nil }
            .onDisappear {
                dismissInlineGhostSuggestion()
                stickyScopeRunID &+= 1
                stickyScopeUpdateTask?.cancel()
                stickyScopeUpdateTask = nil
                metrics.cancel()
                workspaceActivationTask?.cancel()
                workspaceActivationTask = nil
                gitStatusRefreshTask?.cancel()
                gitStatusRefreshTask = nil
                rootDropRunID &+= 1
                rootDropImportTask?.cancel()
                rootDropImportTask = nil
                rootDropToastID &+= 1
                rootDropToastDismissTask?.cancel()
                rootDropToastDismissTask = nil
                pendingSaveSideEffectTask?.cancel()
                pendingSaveSideEffectTask = nil
                pendingSavedTabs.removeAll()
                cloudBootstrapLaunchTask?.cancel()
                cloudBootstrapLaunchTask = nil
            }
            .onAppear {
                if DaemonNotifications.enabled { Task { await DaemonNotifications.configure() } }
                openPendingDaemon()
                appInteractions.monitor().start()
                appInteractions.monitor().setActiveScreenTag(showRightAIPanel ? "ai_chat" : "editor")
                aiService.codexAccount.attach(sshService)
                aiService.activateProject(WorkspaceManager.canonicalPath(workspace.rootURL))
                if !hasTriggeredCloudBootstrapLaunch {
                    hasTriggeredCloudBootstrapLaunch = true
                    CloudDeviceUpdates.shared.activate()
                    cloudBootstrapLaunchTask?.cancel()
                    cloudBootstrapLaunchTask = Task { @MainActor () -> Void in
                        await aiService.refreshFreeLLMDirectory(force: false)
                    }
                }
                scheduleProjectAgentActivation(for: workspace.rootURL)
                workspace.onFileSavedOrChanged = { [weak liveServer, weak workspace] in
                    workspace?.diskChangeVersion &+= 1
                    liveServer?.notifyFileChanged()
                }
                workspace.onAnyTabSavedWithURL = { fileURL, updatedText in
                    scheduleDebouncedSaveSideEffects(fileURL: fileURL, content: updatedText)
                }
                pcSyncService.attachWorkspace(workspace)
                workspace.validateIncomingPCReview = { [weak pcSyncService] item in
                    guard let pcSyncService else { throw EditorContinuityFailure.stale }
                    try await pcSyncService.verifyIncomingReview(item)
                }
                theosService.onOpenTerminalForLiveMake = {
                    guard !vaultService.isLocked else { return }
                    bottomTab = .terminal
                    withAnimation { showBottomPanel = true }
                }
                theosService.onBeforeRemoteMake = {
                    flushPendingSaveSideEffects()
                }
                sshService.refreshActiveMountedStatus(for: workspace.rootURL)
                workspace.onWorkspaceMutation = { [weak pcSyncService, weak sshService, weak workspace] event in
                    pcSyncService?.handleWorkspaceMutation(event)
                    if case .upsertFile(let rel, let content) = event,
                       let root = workspace?.rootURL {
                        sshService?.syncSavedLocalMirrorIfNeeded(
                            localURL: root.appendingPathComponent(rel),
                            content: content
                        )
                    }
                }
                pcSyncService.autoConnectIfConfigured()
                scheduleGitStatusRefresh(for: workspace.rootURL)
                liveServer.start(
                    serving: workspace.rootURL,
                    keepAliveInBackground: false
                )
                LivePreviewTelemetryStore.shared.bindLiveServer(liveServer)
                OnDeviceAgentService.latestBuildDiagnosticsProvider = { [weak intelligence, weak runner, weak theosService, weak workspace] in
                    var sections: [String] = []

                    if let intelligence, !intelligence.diagnostics.isEmpty {
                        let activeTab = workspace?.activeTab
                        let isSensitiveActive: Bool = {
                            guard let tab = activeTab else { return false }
                            let rel = workspace?.relativePath(for: tab.fileURL) ?? tab.title
                            let canon = WorkspaceManager.canonicalPath(tab.fileURL)
                            return AgentContextSecretGuard.isSensitivePath(rel)
                                || AgentContextSecretGuard.isSensitivePath(tab.fileURL.path)
                                || AgentContextSecretGuard.isSensitivePath(canon)
                                || AgentContextSecretGuard.isSensitivePath(tab.title)
                        }()
                        if !isSensitiveActive {
                            let activePath = activeTab.map { tab in
                                workspace?.relativePath(for: tab.fileURL) ?? tab.title
                            } ?? "(active)"
                            let diagLines = intelligence.diagnostics.prefix(25).map { diag in
                                "\(activePath):\(diag.line):\(diag.column) [\(diag.severity.rawValue)] \(diag.message)"
                            }
                            sections.append("Editor Diagnostics (\(intelligence.diagnostics.count)):\n" + diagLines.joined(separator: "\n"))
                        }
                    }

                    if let theosService {
                        let rawLog = theosService.buildLog.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !rawLog.isEmpty {
                            let errorLines = rawLog
                                .components(separatedBy: "\n")
                                .filter { line in
                                    let low = line.lowercased()
                                    return low.contains(": error:")
                                        || low.contains("fatal error:")
                                        || low.contains("ld: ")
                                        || low.contains("make: ***")
                                        || low.contains("undefined symbol")
                                }
                            if !errorLines.isEmpty {
                                let status = theosService.buildStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
                                sections.append("Theos Build Errors (\(status)):\n" + errorLines.suffix(25).joined(separator: "\n"))
                            }
                        }
                    }

                    if let runner {
                        let summary = runner.lastErrorSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                        if runner.lastExecutionFailed || !summary.isEmpty {
                            let tail = String(runner.consoleOutput.suffix(1_200)).trimmingCharacters(in: .whitespacesAndNewlines)
                            let body = summary.isEmpty ? tail : summary
                            if !body.isEmpty {
                                sections.append("Runner Error Output:\n\(body)")
                            }
                        }
                    }

                    return String(sections.joined(separator: "\n\n").prefix(2_400))
                }
                intelligence.reindexWorkspaceFiles(workspace.flattenFiles(in: workspace.fileTree))
                onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
                refreshIntelligenceForActiveTab()
                scheduleStickyScopeUpdate(immediate: true)
                scheduleActiveTabMetricsUpdate(immediate: true)
                consumePendingNotificationOpenAIChatIfReady()
            }
            .onReceive(NotificationCenter.default.publisher(for: DaemonNotifications.open)) { _ in
                openPendingDaemon()
            }
            .onReceive(NotificationCenter.default.publisher(for: CloudDeviceUpdates.check)) { _ in
                Task { _ = await aiService.refreshCloudBootstrap(force: true) }
            }
            .onChange(of: scenePhase) { newPhase in
                appInteractions.monitor().handleScenePhaseChange(newPhase)
                switch newPhase {
                case .active:
                    if !aiService.isCheckingCloudBootstrap {
                        Task { _ = await aiService.refreshCloudBootstrap(force: false) }
                    }
                    openPendingDaemon()
                    pcSyncService.autoConnectIfConfigured()
                case .inactive, .background:
                    workspace.flushEditorSession()
                    aiService.flushHistoryToDisk()
                    flushPendingSaveSideEffects()
                    if preferences.enableAutoSave {
                        workspace.saveAllTabs()
                        flushPendingSaveSideEffects()
                    }
                    workspace.flushEditorSession()
                @unknown default:
                    break
                }
            }
            .onChange(of: workspace.saveErrorMessage) { message in
                guard !vaultService.isLocked, let message else { return }
                appInteractions.documents().presentSaveFailure(message) {
                    Task { @MainActor in
                        if await workspace.saveAllTabsAsync(allowed: { !vaultService.isLocked }) {
                            workspace.saveErrorMessage = nil
                        }
                    }
                }
            }
            .onChange(of: workspace.fileTree) { updatedTree in
                intelligence.reindexWorkspaceFiles(workspace.flattenFiles(in: updatedTree))
            }
            .onChange(of: workspace.rootURL) { newRoot in
                dismissInlineGhostSuggestion()
                pendingSaveSideEffectTask?.cancel()
                pendingSaveSideEffectTask = nil
                pendingSavedTabs.removeAll()
                if onDeviceAgent.isRunning || onDeviceAgent.pendingApproval != nil {
                    onDeviceAgent.stop()
                }
                onDeviceAgent.activePlan = nil
                onDeviceAgent.clearLiveTodoItems()
                onDeviceAgent.clearLastRunSummary()
                rootDropRunID &+= 1
                rootDropImportTask?.cancel()
                rootDropImportTask = nil
                aiService.activateProject(WorkspaceManager.canonicalPath(newRoot))
                scheduleProjectAgentActivation(for: newRoot)
                liveServer.updateRootDirectory(newRoot)
                pcSyncService.handleWorkspaceRootChanged(to: newRoot)
                sshService.refreshActiveMountedStatus(for: newRoot)
                scheduleGitStatusRefresh(for: newRoot)
                intelligence.reindexWorkspaceFiles(workspace.flattenFiles(in: workspace.fileTree))
                onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
                if workspace.activeTab?.language != .markdown {
                    markdownMode = .editor
                }
                refreshIntelligenceForActiveTab()
                scheduleStickyScopeUpdate(immediate: true)
                scheduleActiveTabMetricsUpdate(immediate: true)
            }
            .onChange(of: workspace.activeTabID) { _ in
                dismissInlineGhostSuggestion()
                flushPendingSaveSideEffects()
                intelligence.clearCompletions()
                if workspace.activeTab?.language != .markdown {
                    markdownMode = .editor
                }
                if showInlineFindBar {
                    recomputeFindMatches(jumpToFirst: false)
                }
                refreshIntelligenceForActiveTab()
                scheduleStickyScopeUpdate(immediate: true)
                scheduleActiveTabMetricsUpdate(immediate: true)
            }
    }
}
