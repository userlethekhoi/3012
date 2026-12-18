import SwiftUI

@MainActor
enum AppLifecycle {
    static func handle(_ phase: ScenePhase) {
        BiometricVaultService.shared.handleScenePhaseChange(phase)
        PerformanceWatchdogService.shared.handleScenePhaseChange(phase)
        PrivacyBlurWindowCoordinator.shared.syncAllScenes()
    }
}
