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
    @UIApplicationDelegateAdaptor(AppPushDelegate.self) private var pushDelegate
    @Environment(\.scenePhase) private var appScenePhase
    @StateObject private var preferences = EditorPreferences()
    @StateObject private var coordinator = WorkspaceAccessCoordinator()

    init() {
        UNUserNotificationCenter.current().delegate = App3012NotificationDelegate.shared
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["APP3012_DROP_SMOKE"] == "1" {
            Task { @MainActor in
                do { try await FolderDropSmoke.run() }
                catch { fatalError("Folder drop smoke failed: \(error)") }
            }
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            App3012RootVaultContainer {
                AccountGate(preferences: preferences, coordinator: coordinator)
            }
            .buttonBorderShape(.capsule)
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
