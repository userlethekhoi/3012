import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    func applyPreferenceAndEventModifiers<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: stickyScrollEnabled) { _ in
                scheduleStickyScopeUpdate(immediate: true)
            }
            .onChange(of: vaultService.isLocked) { locked in
                if locked {
                    if onDeviceAgent.isRunning || onDeviceAgent.pendingApproval != nil {
                        onDeviceAgent.stop()
                    }
                    aiService.stopGenerating()
                    appInteractions.keepTunnelAlive(false)
                    stickyScopeRunID &+= 1
                    stickyScopeUpdateTask?.cancel()
                    stickyScopeUpdateTask = nil
                    stickyScopeText = ""
                    stickyScopeLine = 1
                    metrics.cancel()
                    rootDropRunID &+= 1
                    rootDropImportTask?.cancel()
                    rootDropImportTask = nil
                    rootDropPath = nil
                    rootDropToastID &+= 1
                    rootDropToastDismissTask?.cancel()
                    rootDropToastDismissTask = nil
                    rootDropStatusToast = nil
                    dismissAllPresentedSheetsForVaultLock()
                } else {
                    scheduleStickyScopeUpdate(immediate: true)
                    scheduleActiveTabMetricsUpdate(immediate: true)
                    if let deferred = pendingWorkspaceLink.url, deferred.isFileURL {
                        pendingWorkspaceLink.url = deferred
                    }
                    openPendingDaemon()
                    if App3012NotificationDelegate.pendingOpenAIChatOnAppear {
                        App3012NotificationDelegate.pendingOpenAIChatOnAppear = false
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isFullScreenZenMode = false
                            showRightAIPanel = true
                        }
                    }
                }
            }
            .onChange(of: preferences.enableAutoSave) { enabled in
                if !enabled { workspace.cancelPendingAutoSaves() }
            }
            .onChange(of: sshService.activeTunnels) { tunnels in
                appInteractions.keepTunnelAlive(
                    !vaultService.isLocked && preferences.keepServerInBackground && sshService.isConnected && !tunnels.isEmpty
                )
            }
            .onChange(of: sshService.isConnected) { connected in
                if !connected || vaultService.isLocked {
                    appInteractions.keepTunnelAlive(false)
                }
            }
            .onChange(of: preferences.keepServerInBackground) { enabled in
                appInteractions.keepTunnelAlive(
                    !vaultService.isLocked && enabled && sshService.isConnected && !sshService.activeTunnels.isEmpty
                )
            }
            .onChange(of: preferences.enableLiveDiagnostics) { enabled in
                if enabled {
                    refreshIntelligenceForActiveTab()
                } else {
                    intelligence.diagnostics = []
                }
            }
            .onChange(of: preferences.enableCodeCompletion) { enabled in
                if !enabled {
                    intelligence.clearCompletions()
                }
            }
            .onChange(of: preferences.enableInlineGhostText) { enabled in
                if !enabled {
                    dismissInlineGhostSuggestion()
                }
            }
            .onChange(of: showRightAIPanel) { isOpen in
                appInteractions.monitor().setActiveScreenTag(isOpen ? "ai_chat" : "editor")
                if !isOpen {
                    isAIChatFullScreenOnPad = false
                    scheduleStickyScopeUpdate(immediate: true)
                }
            }
            .onChange(of: isAIPanelObscuringEditor) { obscuring in
                if obscuring {
                    dismissInlineGhostSuggestion()
                }
            }
            .onReceive(pendingWorkspaceLink.$url.compactMap { $0 }.receive(on: DispatchQueue.main)) { url in
                guard pendingWorkspaceLink.url == url else { return }
                guard !vaultService.isLocked else { return }
                pendingWorkspaceLink.url = nil
                if url.scheme?.lowercased() == LocalOAuthEndpoints.customURLScheme {
                    // OAuth callback handled by ASWebAuthenticationSession / loopback; ignore cleanly.
                    return
                }
                if githubAuth.handleIncomingURL(url) {
                    presentRootSheet(.github(initialTab: 0))
                    return
                }
                if let link = CloudHubLink(url: url) {
                    presentRootSheet(.cloudHub(link))
                    return
                }
                if url.scheme?.lowercased() == "3012sync" {
                    if let proposal = PendingSyncPairingProposal.parse(from: url) {
                        pendingSyncPairingProposal = proposal
                        presentRootSheet(.pcSync)
                    }
                    return
                }
                guard url.isFileURL else { return }
                workspace.handleIncomingURL(url)
                liveServer.updateRootDirectory(workspace.rootURL)
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("3012.fixWithAI")).receive(on: DispatchQueue.main)) { note in
                guard !vaultService.isLocked else { return }
                if let targetRoot = note.userInfo?["workspaceRoot"] as? String, !targetRoot.isEmpty {
                    let currentRoot = workspace.rootURL.path
                    if targetRoot != currentRoot
                        && WorkspaceManager.canonicalPath(URL(fileURLWithPath: targetRoot)) != WorkspaceManager.canonicalPath(workspace.rootURL) {
                        return
                    }
                }
                let prompt = ((note.userInfo?["prompt"] as? String) ?? (note.object as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                dispatchFixWithAIPrompt(prompt)
            }
            .onReceive(NotificationCenter.default.publisher(for: ProCodingAccessoryBar.vimSaveCommandNotification).receive(on: DispatchQueue.main)) { _ in
                guard !vaultService.isLocked else { return }
                saveActiveTabWithCheckpoint()
            }
            .onReceive(NotificationCenter.default.publisher(for: AgentBackgroundCoordinator.openAIChatNotification).receive(on: DispatchQueue.main)) { _ in
                guard !vaultService.isLocked else { return }
                App3012NotificationDelegate.pendingOpenAIChatOnAppear = false
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    isFullScreenZenMode = false
                    showRightAIPanel = true
                }
            }
    }
}
