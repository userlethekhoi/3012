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

        HStack(spacing: isCompactPhone ? 0 : 4) {
            // Brand Emblem + Activity Drawer Button
            WorkspaceRegion { [self] in
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        showLeftExplorer.toggle()
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(width: 44, height: 44)
                        if sshService.isConnected {
                            Circle().fill(Color.green).frame(width: 6, height: 6).offset(x: 1, y: 4)
                        }
                    }
                }
                .accessibilityLabel(L10n.tr("Tệp", "Files"))
            }

            // Current Workspace Badge (Tap for Command Palette & Quick Open)
            WorkspaceRegion { [self] in
                Button {
                    presentRootSheet(.commandPalette)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10))
                            .foregroundColor(Color(hex: palette.accent))
                        Text(workspace.workspaceDisplayName)
                            .font(.system(size: isCompactPhone ? 14 : 15, weight: .semibold))
                            .foregroundColor(Color(hex: palette.foreground))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if pcSyncService.isConnected {
                            Circle()
                                .fill(pcSyncService.transportMode == .wifiLAN ? Color.green : Color.cyan)
                                .frame(width: 5.5, height: 5.5)
                        }
                    }
                    .padding(.horizontal, isCompactPhone ? 6 : 7)
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .layoutPriority(1)

            Spacer(minLength: 2)

            // Quick Top Edit Strip: Undo / Redo (+ Copy / Paste when >= 360pt)
            if workspace.activeTab != nil && containerWidth >= 680 {
                WorkspaceRegion { [self] in
                    HStack(spacing: 1) {
                        quickHeaderEditButton(icon: "arrow.uturn.backward", palette: palette) {
                            triggerQuickAction(.undo)
                        }
                        quickHeaderEditButton(icon: "arrow.uturn.forward", palette: palette) {
                            triggerQuickAction(.redo)
                        }
                        if containerWidth >= 680 {
                            quickHeaderEditButton(icon: "doc.on.doc", palette: palette) {
                                triggerQuickAction(.copy)
                            }
                            quickHeaderEditButton(icon: "doc.on.clipboard", palette: palette) {
                                triggerQuickAction(.paste)
                            }
                        }
                    }
                    .background(Color(hex: palette.foreground).opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }

            if workspace.activeTab != nil && containerWidth < 680 {
                Button { withAnimation(reduceWorkspaceMotion ? nil : .easeInOut(duration: 0.16)) { editorToolsExpanded.toggle() } } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(Color(hex: editorToolsExpanded ? palette.accent : palette.foreground))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.tr("Soạn thảo", "Editor", zh: "编辑器", ja: "エディタ", ko: "편집기", ru: "Редактор", es: "Editor"))
                .accessibilityAddTraits(editorToolsExpanded ? .isSelected : [])
            }

            // 1-Tap Smart Run Button
            WorkspaceRegion { [self] in
                Button {
                    triggerSmartRun()
                } label: {
                    Group {
                        if runner.canStopExecution {
                            Image(systemName: "stop.fill").foregroundColor(.red)
                        } else if runner.isRunning {
                            ProgressView()
                        } else {
                            Image(systemName: "play.fill").foregroundColor(Color(hex: palette.foreground))
                        }
                    }
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(runner.canStopExecution ? runner.stopActionTitle : L10n.tr("Chạy", "Run"))
            }

            // Tools & Intelligence Menu (Equatable wrapper prevents scroll reset on high-frequency updates)
            WorkspaceRegion { [self] in
                HeaderToolsMenuView(
                    appLanguage: preferences.appLanguage,
                    hasActiveFile: workspace.activeTab != nil,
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
            }

            // Coding Agent Button
            WorkspaceRegion { [self] in
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        showRightAIPanel.toggle()
                    }
                } label: {
                    IDECodeMarkVector(size: 24, showTileBackground: false)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("AI Agent")
                .accessibilityAddTraits(showRightAIPanel ? .isSelected : [])
            }
        }
        .padding(.horizontal, isUltraNarrow ? 6 : 8)
        .frame(height: 46)
        .background(Color(hex: palette.headerBackground).ignoresSafeArea(.container, edges: .top))
    }

    @ViewBuilder
    func quickHeaderEditButton(icon: String, palette: IDEColorPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Color(hex: palette.foreground))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
