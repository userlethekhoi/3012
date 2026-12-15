import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

public enum WorkspaceDocumentPickerMode: String, Identifiable, Sendable {
    case singleFile
    case folder
    case folderFilesCopy
    case zip
    case themeJSON

    public var id: String { rawValue }
}

public struct PickedDocumentResource: Sendable {
    public let url: URL
    public let hasSecurityScope: Bool
    public let isTemporaryCopy: Bool

    public init(url: URL, hasSecurityScope: Bool, isTemporaryCopy: Bool) {
        self.url = url
        self.hasSecurityScope = hasSecurityScope
        self.isTemporaryCopy = isTemporaryCopy
    }
}

private final class IndexedImageBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(Int, UIImage)] = []

    func append(_ image: UIImage, at index: Int) {
        lock.lock()
        entries.append((index, image))
        lock.unlock()
    }

    func sortedImages() -> [UIImage] {
        lock.lock()
        let snapshot = entries
        lock.unlock()
        return snapshot.sorted { $0.0 < $1.0 }.map { $0.1 }
    }
}

private final class ItemProviderBatchBox: @unchecked Sendable {
    let providers: [NSItemProvider]

    init(_ providers: [NSItemProvider]) {
        self.providers = providers
    }
}

/// Native UIKit presenter that avoids SwiftUI `.sheet` / `UIMenu` / `CommandPaletteSheet` dismissal collisions
/// when opening system Files/Folders (`UIDocumentPickerViewController`), Photo Library (`PHPickerViewController`),
/// or Camera (`UIImagePickerController`), while capturing security-scoped URL access synchronously in the delegate callback.
@MainActor
public final class NativeDocumentPickerPresenter: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate, UIAdaptivePresentationControllerDelegate {
    public static let shared = NativeDocumentPickerPresenter()

    private struct DocumentPickerEntry {
        let isCopy: Bool
        let onPickSingle: ((URL) -> Void)?
        let onPickMultiple: (([URL]) -> Void)?
        let onPickResources: (([PickedDocumentResource]) -> Void)?
    }

    private var documentPickerEntries: [ObjectIdentifier: DocumentPickerEntry] = [:]
    private var photoPickerCallbacks: [ObjectIdentifier: ([UIImage]) -> Void] = [:]
    private var cameraPickerCallbacks: [ObjectIdentifier: (UIImage) -> Void] = [:]
    private var isPickerPresentationInFlight: Bool = false
    private weak var activePresentedController: UIViewController?

    private var hasActiveOrPendingPicker: Bool {
        if isPickerPresentationInFlight {
            return true
        }
        if let active = activePresentedController {
            if active.isBeingPresented || (active.presentingViewController != nil && !active.isBeingDismissed) {
                return true
            }
            activePresentedController = nil
        }
        return false
    }

    private override init() {
        super.init()
    }

    // MARK: - Top-Most Presenter Discovery & Menu-Safe Presentation
    private func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let normalWindows = activeScene?.windows.filter { $0.windowLevel == .normal && !$0.isHidden } ?? []
        return normalWindows.first(where: { $0.isKeyWindow })
            ?? normalWindows.first
            ?? activeScene?.windows.first(where: { $0.isKeyWindow })
            ?? activeScene?.windows.first
    }

    private func topMostPresenter() -> UIViewController? {
        guard var top = keyWindow()?.rootViewController else { return nil }
        while let presented = top.presentedViewController {
            let className = String(describing: type(of: presented))
            if presented.isBeingDismissed
                || presented.isBeingPresented
                || className.contains("ContextMenu")
                || className.contains("_UIAlertControllerTextFieldViewController") {
                break
            }
            top = presented
        }
        return top
    }

    private func isTransientTransitionController(_ vc: UIViewController) -> Bool {
        let className = String(describing: type(of: vc))
        return vc.isBeingDismissed
            || vc.isBeingPresented
            || vc.presentedViewController != nil
            || className.contains("ContextMenu")
            || className.contains("PopoverPresentation")
    }

    private func presentWhenReady(
        _ viewController: UIViewController,
        retries: Int = 16,
        onPresented: (() -> Void)? = nil,
        onAborted: (() -> Void)? = nil
    ) {
        guard !BiometricVaultService.shared.isLocked else {
            onAborted?()
            return
        }
        guard !viewController.isBeingPresented, viewController.presentingViewController == nil else {
            return
        }
        if let top = topMostPresenter(), !isTransientTransitionController(top) {
            if let activity = viewController as? UIActivityViewController,
               let pop = activity.popoverPresentationController {
                pop.sourceView = top.view
                pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
                pop.permittedArrowDirections = []
            }
            onPresented?()
            top.present(viewController, animated: true)
            return
        }

        if retries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] () -> Void in
                guard !BiometricVaultService.shared.isLocked else {
                    onAborted?()
                    return
                }
                self?.presentWhenReady(
                    viewController,
                    retries: retries - 1,
                    onPresented: onPresented,
                    onAborted: onAborted
                )
            }
        } else {
            onAborted?()
        }
    }

    private func presentAlertWhenReady(
        _ alert: UIAlertController,
        retries: Int = 24,
        onAborted: (() -> Void)? = nil,
        shouldPresent: (() -> Bool)? = nil
    ) {
        guard shouldPresent?() != false else { return }
        guard !BiometricVaultService.shared.isLocked else {
            onAborted?()
            return
        }
        guard !alert.isBeingPresented, alert.presentingViewController == nil else {
            return
        }
        if let top = topMostPresenter(), !isTransientTransitionController(top) {
            if let pop = alert.popoverPresentationController {
                pop.sourceView = top.view
                pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
                pop.permittedArrowDirections = []
            }
            top.present(alert, animated: true)
            return
        }

        if retries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] () -> Void in
                guard shouldPresent?() != false else { return }
                guard !BiometricVaultService.shared.isLocked else {
                    onAborted?()
                    return
                }
                self?.presentAlertWhenReady(alert, retries: retries - 1, onAborted: onAborted, shouldPresent: shouldPresent)
            }
        } else {
            onAborted?()
        }
    }

    @MainActor
    public func presentShareSheet(for url: URL) {
        guard !BiometricVaultService.shared.isLocked else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] () -> Void in
            guard !BiometricVaultService.shared.isLocked else { return }
            self?.presentWhenReady(activity, retries: 20)
        }
    }

    // MARK: - System Files / Folders / Archives Picker
    public func presentSSHTrustPrompt(title: String, message: String, changed: Bool,
                                      onDecision: @escaping (Bool) -> Void) -> () -> Void {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.tr("Hủy", "Cancel"), style: .cancel) { _ in onDecision(false) })
        alert.addAction(UIAlertAction(title: L10n.tr("Tin cậy khóa này", "Trust this key"),
                                     style: changed ? .destructive : .default) { _ in onDecision(true) })
        var cancelled = false
        presentAlertWhenReady(alert, onAborted: { onDecision(false) }, shouldPresent: { !cancelled })
        return { cancelled = true; alert.dismiss(animated: true) }
    }

    public func presentSaveFailure(_ message: String, onRetry: @escaping () -> Void) {
        let alert = UIAlertController(title: L10n.tr("Chưa lưu được file", "File was not saved"),
                                      message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.tr("Đóng", "Close"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.tr("Thử lưu lại", "Retry save"), style: .default) { _ in onRetry() })
        presentAlertWhenReady(alert)
    }

    public func presentPicker(
        mode: WorkspaceDocumentPickerMode,
        initialDelay: TimeInterval = 0.08,
        onPickURL: @escaping (URL) -> Void,
        onPickURLs: (([URL]) -> Void)? = nil
    ) {
        presentResourcePicker(mode: mode, initialDelay: initialDelay) { resources in
            guard !resources.isEmpty else { return }
            defer {
                for res in resources where res.hasSecurityScope && !res.isTemporaryCopy {
                    res.url.stopAccessingSecurityScopedResource()
                }
            }
            if let onPickURLs {
                onPickURLs(resources.map(\.url))
            } else {
                for res in resources {
                    onPickURL(res.url)
                }
            }
        }
    }

    public func presentCustomFilePicker(
        allowedExtensions: [String],
        initialDelay: TimeInterval = 0.08,
        onPickURL: @escaping (URL) -> Void
    ) {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard !hasActiveOrPendingPicker else { return }

        var resolvedTypes: [UTType] = []
        for rawExt in allowedExtensions {
            let clean = rawExt.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
            guard !clean.isEmpty else { continue }
            if let ut = UTType(filenameExtension: clean), !resolvedTypes.contains(ut) {
                resolvedTypes.append(ut)
            }
            if clean == "zip" || clean == "ipa" {
                if !resolvedTypes.contains(.archive) { resolvedTypes.append(.archive) }
            }
        }
        // Include `.data` / `.item` so unregistered binary extensions such as `.ipa` or `.dylib` remain selectable on iOS 15+.
        for fallback in [UTType.data, UTType.item] where !resolvedTypes.contains(fallback) {
            resolvedTypes.append(fallback)
        }

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: resolvedTypes, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        picker.presentationController?.delegate = self

        let pickerID = ObjectIdentifier(picker)
        documentPickerEntries[pickerID] = DocumentPickerEntry(
            isCopy: true,
            onPickSingle: onPickURL,
            onPickMultiple: nil,
            onPickResources: nil
        )
        isPickerPresentationInFlight = true
        activePresentedController = picker

        schedulePickerPresentation(picker, id: pickerID, initialDelay: initialDelay)
    }

    public func presentResourcePicker(
        mode: WorkspaceDocumentPickerMode,
        initialDelay: TimeInterval = 0.08,
        onPickResources: @escaping ([PickedDocumentResource]) -> Void
    ) {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard !hasActiveOrPendingPicker else { return }

        let picker: UIDocumentPickerViewController
        let isCopyMode: Bool
        switch mode {
        case .folder:
            // Important on iOS 15-26: use the convenience initializer without `asCopy:` for `.folder`
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            picker.allowsMultipleSelection = false
            isCopyMode = false
        case .singleFile:
            picker = UIDocumentPickerViewController(
                forOpeningContentTypes: [.item, .data, .content, .text, .sourceCode],
                asCopy: false
            )
            picker.allowsMultipleSelection = true
            isCopyMode = false
        case .folderFilesCopy:
            picker = UIDocumentPickerViewController(
                forOpeningContentTypes: [.item, .data, .content, .text, .sourceCode],
                asCopy: true
            )
            picker.allowsMultipleSelection = true
            isCopyMode = true
        case .zip:
            picker = UIDocumentPickerViewController(
                forOpeningContentTypes: [.zip, .archive, .data],
                asCopy: true
            )
            picker.allowsMultipleSelection = false
            isCopyMode = true
        case .themeJSON:
            picker = UIDocumentPickerViewController(
                forOpeningContentTypes: [.json, .data],
                asCopy: true
            )
            picker.allowsMultipleSelection = false
            isCopyMode = true
        }
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        picker.presentationController?.delegate = self

        let pickerID = ObjectIdentifier(picker)
        documentPickerEntries[pickerID] = DocumentPickerEntry(
            isCopy: isCopyMode,
            onPickSingle: nil,
            onPickMultiple: nil,
            onPickResources: onPickResources
        )
        isPickerPresentationInFlight = true
        activePresentedController = picker

        schedulePickerPresentation(picker, id: pickerID, initialDelay: initialDelay)
    }

    private func startPresentingPicker(_ picker: UIViewController, id: ObjectIdentifier) {
        presentWhenReady(
            picker,
            onPresented: { [weak self] in
                self?.isPickerPresentationInFlight = false
            },
            onAborted: { [weak self] in
                self?.clearCallbacks(for: id, controller: picker)
            }
        )
    }

    private func schedulePickerPresentation(
        _ picker: UIViewController,
        id: ObjectIdentifier,
        initialDelay: TimeInterval
    ) {
        if initialDelay > 0 {
            let delayNs = UInt64(initialDelay * 1_000_000_000)
            Task { @MainActor [weak self] () -> Void in
                try? await Task.sleep(nanoseconds: delayNs)
                guard let self else { return }
                guard !BiometricVaultService.shared.isLocked else {
                    self.clearCallbacks(for: id, controller: picker)
                    return
                }
                self.startPresentingPicker(picker, id: id)
            }
        } else {
            startPresentingPicker(picker, id: id)
        }
    }

    public nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        // Synchronously acquire security-scoped access before returning control to FileProvider
        var scopedEntries: [(url: URL, acquired: Bool)] = []
        for url in urls {
            let acquired = url.startAccessingSecurityScopedResource()
            scopedEntries.append((url, acquired))
        }
        let controllerID = ObjectIdentifier(controller)
        Task { @MainActor [weak self] () -> Void in
            guard let self,
                  let entry = self.documentPickerEntries.removeValue(forKey: controllerID) else {
                for item in scopedEntries where item.acquired {
                    item.url.stopAccessingSecurityScopedResource()
                }
                if self?.activePresentedController === controller {
                    self?.activePresentedController = nil
                    self?.isPickerPresentationInFlight = false
                }
                return
            }
            if self.activePresentedController === controller {
                self.activePresentedController = nil
                self.isPickerPresentationInFlight = false
            }
            guard !BiometricVaultService.shared.isLocked else {
                for item in scopedEntries where item.acquired {
                    item.url.stopAccessingSecurityScopedResource()
                }
                return
            }

            if entry.isCopy {
                // In asCopy mode the URLs point to temporary inbox copies; release temporary FileProvider scopes safely.
                defer {
                    for item in scopedEntries where item.acquired {
                        item.url.stopAccessingSecurityScopedResource()
                    }
                }
                let resources = scopedEntries.map {
                    PickedDocumentResource(url: $0.url, hasSecurityScope: false, isTemporaryCopy: true)
                }
                if !resources.isEmpty {
                    if let resourcesCallback = entry.onPickResources {
                        resourcesCallback(resources)
                    } else if let multi = entry.onPickMultiple {
                        multi(resources.map(\.url))
                    } else if let single = entry.onPickSingle {
                        for res in resources {
                            single(res.url)
                        }
                    }
                }
            } else {
                // Keep security scopes alive and transfer ownership to WorkspaceManager via `PickedDocumentResource`.
                let resources = scopedEntries.map {
                    PickedDocumentResource(url: $0.url, hasSecurityScope: $0.acquired, isTemporaryCopy: false)
                }
                guard !resources.isEmpty else { return }
                if let resourcesCallback = entry.onPickResources {
                    resourcesCallback(resources)
                } else {
                    defer {
                        for item in scopedEntries where item.acquired {
                            item.url.stopAccessingSecurityScopedResource()
                        }
                    }
                    if let multi = entry.onPickMultiple {
                        multi(resources.map(\.url))
                    } else if let single = entry.onPickSingle {
                        for res in resources {
                            single(res.url)
                        }
                    }
                }
            }
        }
    }

    public nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let controllerID = ObjectIdentifier(controller)
        Task { @MainActor [weak self] () -> Void in
            self?.clearCallbacks(for: controllerID, controller: controller)
        }
    }

    // MARK: - iOS 15 Compatible UIKit Text Input Alert
    public func presentTextInputAlert(
        title: String,
        message: String? = nil,
        initialText: String = "",
        placeholder: String = "",
        confirmTitle: String,
        cancelTitle: String,
        isDestructive: Bool = false,
        keyboardType: UIKeyboardType = .default,
        onConfirm: @escaping (String) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        guard !BiometricVaultService.shared.isLocked else {
            onCancel?()
            return
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { textField in
            textField.text = initialText
            textField.placeholder = placeholder
            textField.keyboardType = keyboardType
            textField.autocorrectionType = .no
            textField.autocapitalizationType = .none
            textField.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: cancelTitle, style: .cancel) { _ in
            onCancel?()
        })
        alert.addAction(
            UIAlertAction(title: confirmTitle, style: isDestructive ? .destructive : .default) { [weak alert] _ in
                let value = alert?.textFields?.first?.text ?? initialText
                onConfirm(value)
            }
        )
        // Defer slightly so UIKit .contextMenu / Menu dismissal on iOS 15 finishes cleanly
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] () -> Void in
            guard !BiometricVaultService.shared.isLocked else {
                onCancel?()
                return
            }
            self?.presentAlertWhenReady(alert, retries: 24, onAborted: onCancel)
        }
    }

    // MARK: - Photo Library Vision Picker (PHPicker - iOS 14+/15+ Compatible)
    public func presentPhotoLibraryPicker(
        maxCount: Int = 4,
        initialDelay: TimeInterval = 0.08,
        onPickImages: @escaping ([UIImage]) -> Void
    ) {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard !hasActiveOrPendingPicker else { return }

        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = maxCount
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        picker.presentationController?.delegate = self

        let pickerID = ObjectIdentifier(picker)
        photoPickerCallbacks[pickerID] = onPickImages
        isPickerPresentationInFlight = true
        activePresentedController = picker

        schedulePickerPresentation(picker, id: pickerID, initialDelay: initialDelay)
    }

    private nonisolated static func loadImages(
        from batch: ItemProviderBatchBox
    ) async -> [UIImage] {
        await withCheckedContinuation { continuation in
            let group = DispatchGroup()
            let buffer = IndexedImageBuffer()

            for (index, provider) in batch.providers.enumerated() {
                guard provider.canLoadObject(ofClass: UIImage.self) else { continue }
                group.enter()
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    if let img = object as? UIImage {
                        buffer.append(img, at: index)
                    }
                    group.leave()
                }
            }

            group.notify(queue: .main) {
                continuation.resume(returning: buffer.sortedImages())
            }
        }
    }

    public nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let controllerID = ObjectIdentifier(picker)
        let providerBatch = ItemProviderBatchBox(results.map(\.itemProvider))
        Task { @MainActor [weak self] () -> Void in
            // Capture and remove callback BEFORE dismissing the picker so dismissal delegates cannot clear it.
            let callback = self?.photoPickerCallbacks.removeValue(forKey: controllerID)
            if self?.activePresentedController === picker {
                self?.activePresentedController = nil
                self?.isPickerPresentationInFlight = false
            }
            picker.dismiss(animated: true)

            guard !providerBatch.providers.isEmpty, let callback else {
                return
            }
            let sorted = await Self.loadImages(from: providerBatch)
            if !sorted.isEmpty {
                callback(sorted)
            }
        }
    }

    // MARK: - Camera Vision Picker (UIImagePickerController - iOS 15+ Compatible)
    public func presentCameraPicker(
        initialDelay: TimeInterval = 0.08,
        onUnavailable: (() -> Void)? = nil,
        onPickImage: @escaping (UIImage) -> Void
    ) {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            onUnavailable?()
            return
        }
        guard !hasActiveOrPendingPicker else { return }

        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.allowsEditing = false
        picker.delegate = self
        picker.presentationController?.delegate = self

        let pickerID = ObjectIdentifier(picker)
        cameraPickerCallbacks[pickerID] = onPickImage
        isPickerPresentationInFlight = true
        activePresentedController = picker

        schedulePickerPresentation(picker, id: pickerID, initialDelay: initialDelay)
    }

    public nonisolated func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        let image = (info[.editedImage] as? UIImage) ?? (info[.originalImage] as? UIImage)
        let controllerID = ObjectIdentifier(picker)
        Task { @MainActor [weak self] () -> Void in
            let cb = self?.cameraPickerCallbacks.removeValue(forKey: controllerID)
            if self?.activePresentedController === picker {
                self?.activePresentedController = nil
                self?.isPickerPresentationInFlight = false
            }
            picker.dismiss(animated: true)
            if let image {
                cb?(image)
            }
        }
    }

    public nonisolated func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        let controllerID = ObjectIdentifier(picker)
        Task { @MainActor [weak self] () -> Void in
            self?.clearCallbacks(for: controllerID, controller: picker)
            picker.dismiss(animated: true)
        }
    }

    public nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            let dismissedVC = presentationController.presentedViewController
            let dismissedID = ObjectIdentifier(dismissedVC)
            self.clearCallbacks(for: dismissedID, controller: dismissedVC)
        }
    }

    private func clearCallbacks(for id: ObjectIdentifier, controller: UIViewController? = nil) {
        documentPickerEntries.removeValue(forKey: id)
        photoPickerCallbacks.removeValue(forKey: id)
        cameraPickerCallbacks.removeValue(forKey: id)
        if let controller, activePresentedController === controller {
            activePresentedController = nil
            isPickerPresentationInFlight = false
        } else if let active = activePresentedController, ObjectIdentifier(active) == id {
            activePresentedController = nil
            isPickerPresentationInFlight = false
        }
    }

    // MARK: - Vision Image Compression Helper
    public nonisolated static func downscaleAndCompress(
        _ image: UIImage,
        maxDimension: CGFloat = 1280,
        quality: CGFloat = 0.80
    ) -> (data: Data, width: Int, height: Int)? {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth > 0 && pixelHeight > 0 else { return nil }
        let maxSide = max(pixelWidth, pixelHeight)
        let scale = maxSide > maxDimension ? (maxDimension / maxSide) : 1.0
        let targetSize = CGSize(
            width: max(1, floor(pixelWidth * scale)),
            height: max(1, floor(pixelHeight * scale))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let data = rendered.jpegData(compressionQuality: quality) else { return nil }
        return (data, Int(targetSize.width), Int(targetSize.height))
    }
}
