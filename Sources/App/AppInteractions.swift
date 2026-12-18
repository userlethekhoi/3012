import SwiftUI

/// Read the vault at the instant of the action, even after a suspended picker or task.
struct AppInteractions {
    let isLocked: @MainActor () -> Bool
    let lightHaptic: @MainActor () -> Void
    let keepTunnelAlive: @MainActor (Bool) -> Void

    var documents: @MainActor () -> any DocumentPresentation = { NativeDocumentPickerPresenter.shared }
    var speech: @MainActor () -> any ChatSpeech = { AISpeechService.shared }
    var monitor: @MainActor () -> any WorkspaceMonitor = { PerformanceWatchdogService.shared }
    var session: @MainActor () -> any SessionLifecycle = { CloudAccountService.shared }

    static let live = AppInteractions(
        isLocked: { BiometricVaultService.shared.isLocked },
        lightHaptic: { AgentBackgroundCoordinator.shared.triggerLightHaptic() },
        keepTunnelAlive: { _ = AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive($0) }
    )
}

private enum AppInteractionsKey: EnvironmentKey {
    static let defaultValue = AppInteractions.live
}

extension EnvironmentValues {
    var appInteractions: AppInteractions {
        get { self[AppInteractionsKey.self] }
        set { self[AppInteractionsKey.self] = newValue }
    }
}
