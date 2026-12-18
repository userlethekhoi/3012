import SwiftUI
import UIKit

@MainActor
protocol DocumentPresentation: AnyObject {
    func presentResourcePicker(mode: WorkspaceDocumentPickerMode, initialDelay: TimeInterval,
                               onPickResources: @escaping ([PickedDocumentResource]) -> Void)
    func presentPicker(mode: WorkspaceDocumentPickerMode, initialDelay: TimeInterval,
                       onPickURL: @escaping (URL) -> Void, onPickURLs: (([URL]) -> Void)?)
    func presentCustomFilePicker(allowedExtensions: [String], initialDelay: TimeInterval,
                                 onPickURL: @escaping (URL) -> Void)
    func presentPhotoLibraryPicker(maxCount: Int, initialDelay: TimeInterval,
                                   onPickImages: @escaping ([UIImage]) -> Void)
    func presentCameraPicker(initialDelay: TimeInterval, onUnavailable: (() -> Void)?,
                             onPickImage: @escaping (UIImage) -> Void)
    func presentSaveFailure(_ message: String, onRetry: @escaping () -> Void)
    func presentShareSheet(for url: URL)
}

extension NativeDocumentPickerPresenter: DocumentPresentation {}

extension DocumentPresentation {
    func presentPicker(mode: WorkspaceDocumentPickerMode, onPickURL: @escaping (URL) -> Void) {
        presentPicker(mode: mode, initialDelay: 0.08, onPickURL: onPickURL, onPickURLs: nil)
    }

    func presentCustomFilePicker(allowedExtensions: [String], onPickURL: @escaping (URL) -> Void) {
        presentCustomFilePicker(allowedExtensions: allowedExtensions, initialDelay: 0.08, onPickURL: onPickURL)
    }

    func presentPhotoLibraryPicker(maxCount: Int, onPickImages: @escaping ([UIImage]) -> Void) {
        presentPhotoLibraryPicker(maxCount: maxCount, initialDelay: 0.08, onPickImages: onPickImages)
    }

    func presentCameraPicker(onPickImage: @escaping (UIImage) -> Void) {
        presentCameraPicker(initialDelay: 0.08, onUnavailable: nil, onPickImage: onPickImage)
    }
}

@MainActor
protocol ChatSpeech: AnyObject {
    var handsFreeAutoSpeak: Bool { get }
    func speak(messageID: UUID, text: String, isVietnamese: Bool)
    func stop()
}

extension AISpeechService: ChatSpeech {}

@MainActor
protocol WorkspaceMonitor: AnyObject {
    func start()
    func setActiveScreenTag(_ rawTag: String)
    func handleScenePhaseChange(_ phase: ScenePhase)
}

extension PerformanceWatchdogService: WorkspaceMonitor {}

@MainActor
protocol SessionLifecycle: AnyObject {
    func restoreSessionOnLaunch() async
    func refreshOnResume() async
}

extension CloudAccountService: SessionLifecycle {}
