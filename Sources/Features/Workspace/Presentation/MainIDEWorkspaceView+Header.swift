import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

extension MainIDEWorkspaceView {
    // MARK: - Top Header Bar (Workspace + Quick Undo/Redo/Copy/Paste + Run + Agent)
    @ViewBuilder
    func topHeaderBar(palette: IDEColorPalette, containerWidth: CGFloat) -> some View {
        let isUltraNarrow = containerWidth < 355
        let isCompactPhone = containerWidth < 395

        HStack(spacing: isUltraNarrow ? 3 : 5) {
            // Brand Emblem + Activity Drawer Button
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showLeftExplorer.toggle()
                }
            } label: {
                HStack(spacing: 3) {
                    if !isUltraNarrow {
                        IDECodeMarkVector(size: isCompactPhone ? 18 : 22, showTileBackground: false)
                    }
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: isCompactPhone ? 12.5 : 13.5, weight: .semibold))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(width: 22, height: 30)
                        if sshService.isConnected {
                            Circle().fill(Color.green).frame(width: 6, height: 6).offset(x: 1, y: 4)
                        }
                    }
                }
            }

            // Current Workspace Badge (Tap for Command Palette & Quick Open)
            Button {
                presentRootSheet(.commandPalette)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10))
                        .foregroundColor(Color(hex: palette.accent))
                    Text(workspace.workspaceDisplayName)
                        .font(.system(size: isCompactPhone ? 10.5 : 11, weight: .semibold))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if pcSyncService.isConnected {
                        Circle()
                            .fill(pcSyncService.transportMode == .wifiLAN ? Color.green : Color.cyan)
                            .frame(width: 5.5, height: 5.5)
                    }
                }
                .padding(.horizontal, isCompactPhone ? 6 : 7)
                .padding(.vertical, 4)
                .background(Color(hex: palette.currentLineBackground))
                .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .layoutPriority(1)

            Spacer(minLength: 2)

            // Quick Top Edit Strip: Undo / Redo (+ Copy / Paste when >= 360pt)
            if workspace.activeTab != nil {
                HStack(spacing: 1) {
                    quickHeaderEditButton(icon: "arrow.uturn.backward", palette: palette) {
                        triggerQuickAction(.undo)
                    }
                    quickHeaderEditButton(icon: "arrow.uturn.forward", palette: palette) {
                        triggerQuickAction(.redo)
                    }
                    if !isUltraNarrow {
                        quickHeaderEditButton(icon: "doc.on.doc", palette: palette) {
                            triggerQuickAction(.copy)
                        }
                        quickHeaderEditButton(icon: "doc.on.clipboard", palette: palette) {
                            triggerQuickAction(.paste)
                        }
                    }
                }
                .padding(2)
                .background(Color(hex: palette.currentLineBackground))
                .cornerRadius(6)
            }

            // 1-Tap Smart Run Button
            Button {
                triggerSmartRun()
            } label: {
                HStack(spacing: 3) {
                    if runner.canStopExecution {
                        Image(systemName: "stop.fill").font(.system(size: 10.5, weight: .bold))
                    } else if runner.isRunning {
                        ProgressView().scaleEffect(0.65)
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    Text(runner.isStopping ? (isCompactPhone ? "Stop…" : "Stopping…") : runner.canStopExecution ? (isCompactPhone ? "Stop" : runner.stopActionTitle) : "Run")
                        .font(.system(size: 11, weight: .bold))
                }
                .padding(.horizontal, isCompactPhone ? 7 : 8)
                .padding(.vertical, 5)
                .background((runner.canStopExecution || runner.isStopping) ? Color.red.opacity(0.88) : Color.green.opacity(0.88))
                .foregroundColor((runner.canStopExecution || runner.isStopping) ? .white : .black)
                .cornerRadius(6)
                .fixedSize(horizontal: true, vertical: false)
            }

            // Tools & Intelligence Menu (Equatable wrapper prevents scroll reset on high-frequency updates)
            HeaderToolsMenuView(
                appLanguage: preferences.appLanguage,
                activeLanguageBadge: workspace.activeTab?.language.shortBadgeName ?? "Auto",
                enableCodeCompletion: preferences.enableCodeCompletion,
                enableLiveDiagnostics: preferences.enableLiveDiagnostics,
                formatOnSave: preferences.formatOnSave,
                liveServerRunning: liveServer.isRunning,
                liveServerPort: liveServer.port,
                isShareLinkEnabled: liveServer.isShareLinkEnabled,
                sharedViewerCount: liveServer.sharedViewerCount,
                sshConnected: sshService.isConnected,
                pcSyncConnected: pcSyncService.isConnected,
                pcSyncTransportLabel: pcSyncService.transportMode.badgeLabel,
                githubLogin: githubAuth.activeAccount?.login ?? "",
                isFullScreenZen: isFullScreenZenMode,
                foregroundHex: palette.foreground,
                accentHex: palette.accent,
                onOpenConnectionsHub: { presentRootSheet(.connectionsHub) },
                onCommandPalette: { presentRootSheet(.commandPalette) },
                onSaveSnapshot: { saveActiveTabWithCheckpoint() },
                onSymbolOutline: {
                    if workspace.activeTab != nil {
                        presentRootSheet(.symbolOutline)
                    }
                },
                onTimeline: {
                    if workspace.activeTab != nil {
                        presentRootSheet(.timeline)
                    }
                },
                onOpenCodeSnap: {
                    if workspace.activeTab != nil {
                        presentRootSheet(.codeSnap)
                    }
                },
                onOpenInlineAIEdit: {
                    openInlineAIEditIfAllowed()
                },
                onOpenServerKiosk: { presentRootSheet(.serverKiosk) },
                onOpenAIAgentChat: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isFullScreenZenMode = false
                        showRightAIPanel = true
                    }
                },
                onOpenLocalAIAccountHub: { presentRootSheet(.aiConfig) },
                onOpenAIArena: { presentRootSheet(.aiArena) },
                onOpenSkillHub: { presentRootSheet(.skillHub) },
                onOpenGitHubPRs: {
                    presentRootSheet(.github(initialTab: 4))
                },
                onSetCodeCompletion: { preferences.enableCodeCompletion = $0 },
                onSetLiveDiagnostics: { preferences.enableLiveDiagnostics = $0 },
                onSetFormatOnSave: { preferences.formatOnSave = $0 },
                onLanguagePicker: {
                    if workspace.activeTab != nil {
                        presentRootSheet(.languagePicker)
                    }
                },
                onFormatDocument: { formatActiveFile() },
                onToggleFullScreenZen: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isFullScreenZenMode.toggle()
                    }
                },
                onOpenSafari: {
                    if !liveServer.isRunning {
                        liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
                    } else if preferences.keepServerInBackground {
                        liveServer.updateBackgroundKeepAlive(enabled: true)
                    }
                    let rel: String
                    if let active = workspace.activeTab, active.language == .html {
                        rel = workspace.relativePath(for: active.fileURL)
                    } else {
                        rel = "index.html"
                    }
                    liveServer.openInSafari(relativePath: rel)
                },
                onOpenLiveShare: {
                    if !liveServer.isRunning {
                        liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
                    } else if preferences.keepServerInBackground {
                        liveServer.updateBackgroundKeepAlive(enabled: true)
                    }
                    liveServer.refreshLANAddress()
                    presentRootSheet(.liveShare)
                },
                onOpenSplitPreview: {
                    bottomTab = .livePreview
                    withAnimation { showBottomPanel = true }
                },
                onToggleTerminal: {
                    bottomTab = .terminal
                    withAnimation { showBottomPanel.toggle() }
                },
                onOpenFindBar: { openInlineFindBar() },
                onOpenPCSync: { presentRootSheet(.pcSync) },
                onOpenGitHub: {
                    presentRootSheet(.github(initialTab: githubAuth.isSignedIn ? 1 : 0))
                },
                onOpenPowerTools: { presentRootSheet(.powerTools) },
                onScaffoldStarter: { kind in
                    _ = workspace.scaffoldStarterTemplate(kind: kind)
                    liveServer.updateRootDirectory(workspace.rootURL)
                },
                onOpenDaemonManager: { presentRootSheet(.daemonManager) },
                onOpenTheos: { presentRootSheet(.theosBuilder) },
                onOpenXtool: { presentRootSheet(.xtoolBuilder) },
                onPickFile: { presentWorkspaceDocumentPicker(.singleFile) },
                onPickFolder: { presentRootSheet(.openFolderHub) },
                onPickZip: { presentWorkspaceDocumentPicker(.zip) },
                onExportZip: { exportWorkspaceAsZipAndShare() },
                onOpenThemeStudio: { presentRootSheet(.themeStudio) },
                onSelectLanguage: { preferences.appLanguage = $0 },
                onOpenSettings: { presentRootSheet(.settings) },
                onOpenV7Studio: { route in
                    presentRootSheet(.v7Studio(route))
                },
                tr: { vi, en, zh, ja, ko, ru, es in
                    preferences.tr(vi, en, zh: zh, ja: ja, ko: ko, ru: ru, es: es)
                },
                langDisplayName: { lang in
                    lang.displayName(in: preferences.appLanguage)
                }
            )
            .equatable()

            // Coding Agent Button
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showRightAIPanel.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isCompactPhone ? "AI" : "Agent")
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, isCompactPhone ? 6.5 : 8)
                .padding(.vertical, 5)
                .background(showRightAIPanel ? Color(hex: palette.accent) : Color(hex: palette.currentLineBackground))
                .foregroundColor(showRightAIPanel ? .white : Color(hex: palette.accent))
                .cornerRadius(6)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, isUltraNarrow ? 6 : 8)
        .frame(height: 38)
        .background(Color(hex: palette.headerBackground).ignoresSafeArea(.container, edges: .top))
    }

    @ViewBuilder
    private func quickHeaderEditButton(icon: String, palette: IDEColorPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Color(hex: palette.foreground))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
