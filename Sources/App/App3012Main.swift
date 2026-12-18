import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

@main
struct App3012Main: App {
    @Environment(\.scenePhase) private var appScenePhase
    @StateObject private var preferences = EditorPreferences()
    @StateObject private var workspace = WorkspaceManager()
    @StateObject private var liveServer = LiveServerService()
    @StateObject private var runner = CodeRunnerService()
    @StateObject private var aiService = AIAgentService()
    @StateObject private var onDeviceAgent = OnDeviceAgentService()
    @StateObject private var projectAgent = ProjectAgentService()
    @StateObject private var gitService = GitService()
    @StateObject private var sshService = SSHWorkspaceService()
    @StateObject private var extStore = ExtensionStoreService()
    @StateObject private var intelligence = CodeIntelligenceService()
    @StateObject private var timelineService = FileTimelineAndArchiveService.shared
    @StateObject private var theosService = TheosBuildService()
    @StateObject private var xtoolService = XtoolBuildService()
    @StateObject private var daemonService = LocalDaemonService()
    @StateObject private var pcSyncService = PCSyncService()

    init() {
        UNUserNotificationCenter.current().delegate = App3012NotificationDelegate.shared
    }

    var body: some Scene {
        WindowGroup {
            App3012RootVaultContainer {
                MainIDEWorkspaceView(
                    preferences: preferences,
                    workspace: workspace,
                    liveServer: liveServer,
                    runner: runner,
                    aiService: aiService,
                    onDeviceAgent: onDeviceAgent,
                    projectAgent: projectAgent,
                    gitService: gitService,
                    sshService: sshService,
                    extStore: extStore,
                    intelligence: intelligence,
                    timelineService: timelineService,
                    theosService: theosService,
                    xtoolService: xtoolService,
                    daemonService: daemonService,
                    pcSyncService: pcSyncService
                )
            }
            .preferredColorScheme(preferences.activePalette.isDark ? .dark : .light)
            .environment(\.locale, Locale(identifier: preferences.appLanguage.localeIdentifier))
        }
        .onChange(of: appScenePhase) { newPhase in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    AppLifecycle.handle(newPhase)
                }
            } else {
                Task { @MainActor in
                    AppLifecycle.handle(newPhase)
                }
            }
        }
    }
}
