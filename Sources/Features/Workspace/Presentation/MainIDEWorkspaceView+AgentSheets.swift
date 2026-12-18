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
    func aiGitAndSyncSheetContent(for sheet: ActiveRootSheet) -> some View {
        switch sheet {
        case .aiArena:
            AIArenaSheet(
                aiService: aiService,
                workspace: workspace,
                preferences: preferences
            )
        case .skillHub:
            SkillHubSheet(
                aiService: aiService,
                workspace: workspace,
                preferences: preferences
            )
        case .cloudHub(let link):
            CloudHubSheet(workspace: workspace, link: link)
        case .pcSync:
            PCSyncCompanionSheet(
                pcSync: pcSyncService,
                workspace: workspace,
                preferences: preferences,
                pendingPairingProposal: $pendingSyncPairingProposal
            )
        case .liveShare:
            LiveServerShareSheet(
                liveServer: liveServer,
                workspace: workspace,
                preferences: preferences
            )
        case .github(let initialTab):
            GitHubAccountAndReposSheet(
                githubAuth: githubAuth,
                gitService: gitService,
                workspace: workspace,
                liveServer: liveServer,
                preferences: preferences,
                initialTab: initialTab
            )
            .onDisappear {
                liveServer.updateRootDirectory(workspace.rootURL)
            }
        case .sshQuick:
            SSHQuickTerminalSheet(
                sshService: sshService,
                workspace: workspace,
                theosService: theosService,
                runner: runner,
                preferences: preferences
            ) {
                bottomTab = .terminal
                withAnimation { showBottomPanel = true }
            }
        case .projectAgentTools:
            ProjectAgentToolsSheet(
                projectAgent: projectAgent,
                workspace: workspace,
                ai: aiService,
                ssh: sshService,
                initialCommand: nil
            ) { result in
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showRightAIPanel = true
                }
                fixRawErrorWithAgent("SSH Test Exit \(result.exitCode):\n" + result.evidence)
            }
        case .aiConfig:
            AIProviderSettingsSheet(aiService: aiService)
        case .v7Studio(let route):
            v7StudioSheetContent(for: route)
        default:
            EmptyView()
        }
    }
}
