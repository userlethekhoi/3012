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
    func coreWorkspaceSheetContent(for sheet: ActiveRootSheet, palette: IDEColorPalette) -> some View {
        switch sheet {
        case .syncReview:
            SyncReviewSheet(workspace: workspace)
        case .filesSync:
            FileProviderSyncSheet(workspace: workspace)
        case .settings:
            SettingsAndThemesSheet(
                preferences: preferences,
                liveServer: liveServer,
                runner: runner,
                daemonService: daemonService,
                aiService: aiService,
                onOpenCloudHub: { presentRootSheet(.cloudHub(nil)) },
                onOpenDaemonManager: {
                    presentRootSheet(.daemonManager)
                }
            )
        case .daemonManager:
            LocalDaemonManagerSheet(
                daemonService: daemonService,
                workspace: workspace,
                preferences: preferences
            )
        case .themeStudio:
            ThemeStudioEditorSheet(preferences: preferences)
        case .commandPalette:
            CommandPaletteSheet(
                workspace: workspace,
                preferences: preferences,
                commands: buildPaletteCommands()
            )
        case .openFolderHub:
            OpenFolderHubSheet(
                workspace: workspace,
                onRequestReopenHub: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        guard !vaultService.isLocked else { return }
                        presentRootSheet(.openFolderHub)
                    }
                },
                onOpenGitHubRepos: {
                    presentRootSheet(.github(initialTab: githubAuth.isSignedIn ? 1 : 0))
                }
            )
            .onDisappear {
                liveServer.updateRootDirectory(workspace.rootURL)
            }
        case .connectionsHub:
            ConnectionsHubSheet(
                workspace: workspace,
                preferences: preferences,
                sshService: sshService,
                pcSyncService: pcSyncService,
                liveServer: liveServer,
                aiService: aiService,
                codexAccount: aiService.codexAccount,
                projectAgent: projectAgent,
                vpsAgent: projectAgent.vpsAgent,
                daemonService: daemonService,
                theosService: theosService,
                xtoolService: xtoolService,
                onOpenSSH: { presentRootSheet(.sshQuick) },
                onOpenGitHub: { tab in
                    presentRootSheet(.github(initialTab: tab))
                },
                onOpenPCSync: { presentRootSheet(.pcSync) },
                onOpenSyncReview: { presentRootSheet(.syncReview) },
                onOpenFilesSync: { presentRootSheet(.filesSync) },
                onOpenLiveShare: { presentRootSheet(.liveShare) },
                onOpenAIConfig: { presentRootSheet(.aiConfig) },
                onOpenProjectAgentTools: { presentRootSheet(.projectAgentTools) },
                onOpenDaemonManager: { presentRootSheet(.daemonManager) },
                onOpenTheos: { presentRootSheet(.theosBuilder) },
                onOpenXtool: { presentRootSheet(.xtoolBuilder) }
            )
        case .powerTools:
            DeveloperPowerToolsSheet(
                workspace: workspace,
                runner: runner,
                sshService: sshService,
                preferences: preferences
            )
        default:
            missingActiveFileSheetFallback(palette: palette) {
                dismissRootSheetProgrammatically()
            }
        }
    }
}
