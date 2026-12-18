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
    @StateObject private var services = AppServices()
    @StateObject private var onDeviceAgent = OnDeviceAgentService()

    init() {
        UNUserNotificationCenter.current().delegate = App3012NotificationDelegate.shared
    }

    var body: some Scene {
        WindowGroup {
            App3012RootVaultContainer {
                MainIDEWorkspaceView(
                    preferences: preferences,
                    workspace: services.workspace,
                    liveServer: services.liveServer,
                    runner: services.runner,
                    aiService: services.aiService,
                    onDeviceAgent: onDeviceAgent,
                    projectAgent: services.projectAgent,
                    gitService: services.gitService,
                    sshService: services.sshService,
                    extStore: services.extStore,
                    intelligence: services.intelligence,
                    timelineService: services.timelineService,
                    theosService: services.theosService,
                    xtoolService: services.xtoolService,
                    daemonService: services.daemonService,
                    pcSyncService: services.pcSyncService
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
