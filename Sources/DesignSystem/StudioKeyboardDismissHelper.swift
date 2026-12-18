import SwiftUI
import UIKit

// MARK: - Keyboard Dismissal Utility

public enum StudioKeyboardDismiss {
    @MainActor
    public static func dismiss() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

extension UIResponder {
    @MainActor
    private static weak var studioCurrentFirstResponder: UIResponder?

    @MainActor
    fileprivate static func studioActiveFirstResponder() -> UIResponder? {
        studioCurrentFirstResponder = nil
        UIApplication.shared.sendAction(
            #selector(studioCaptureFirstResponder(_:)),
            to: nil,
            from: nil,
            for: nil
        )
        let responder = studioCurrentFirstResponder
        studioCurrentFirstResponder = nil
        return responder
    }

    @MainActor
    @objc private func studioCaptureFirstResponder(_ sender: Any?) {
        UIResponder.studioCurrentFirstResponder = self
    }
}

// MARK: - Zero-Interference Tap-to-Dismiss Keyboard Backdrop

public struct StudioWindowTapKeyboardDismissView: UIViewRepresentable {
    public init() {}

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIView(context: Context) -> ProbeView {
        let probe = ProbeView()
        probe.backgroundColor = .clear
        probe.isOpaque = false
        probe.isUserInteractionEnabled = false
        probe.onHierarchyChanged = { [weak coordinator = context.coordinator] view in
            coordinator?.attachIfNeeded(for: view)
        }
        return probe
    }

    public func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onHierarchyChanged = { [weak coordinator = context.coordinator] view in
            coordinator?.attachIfNeeded(for: view)
        }
        context.coordinator.attachIfNeeded(for: uiView)
    }

    public static func dismantleUIView(_ uiView: ProbeView, coordinator: Coordinator) {
        uiView.onHierarchyChanged = nil
        coordinator.detach()
    }

    public final class ProbeView: UIView {
        var onHierarchyChanged: (@MainActor (ProbeView) -> Void)?

        public override func didMoveToSuperview() {
            super.didMoveToSuperview()
            onHierarchyChanged?(self)
        }

        public override func didMoveToWindow() {
            super.didMoveToWindow()
            onHierarchyChanged?(self)
        }
    }

    private final class RecognizerCleanupBox: @unchecked Sendable {
        private let lock = NSLock()
        private weak var recognizer: UITapGestureRecognizer?

        func store(_ recognizer: UITapGestureRecognizer?) {
            lock.lock()
            self.recognizer = recognizer
            lock.unlock()
        }

        func take() -> UITapGestureRecognizer? {
            lock.lock()
            let current = recognizer
            recognizer = nil
            lock.unlock()
            return current
        }

        @MainActor
        func detachOnMainActor() {
            guard let existing = take() else { return }
            existing.delegate = nil
            existing.view?.removeGestureRecognizer(existing)
        }

        func scheduleDetachFromDeinit() {
            lock.lock()
            let hasRecognizer = (recognizer != nil)
            lock.unlock()
            guard hasRecognizer else { return }
            Task { @MainActor in
                self.detachOnMainActor()
            }
        }
    }

    @MainActor
    public final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var probeView: UIView?
        private weak var attachedContainer: UIView?
        private var tapRecognizer: UITapGestureRecognizer?
        private let cleanupBox = RecognizerCleanupBox()

        public override init() {
            super.init()
        }

        deinit {
            cleanupBox.scheduleDetachFromDeinit()
        }

        func attachIfNeeded(for probe: UIView) {
            self.probeView = probe
            guard probe.window != nil,
                  let targetContainer = Self.resolveInteractiveContainer(for: probe) else {
                detach()
                return
            }

            if attachedContainer === targetContainer, tapRecognizer?.view === targetContainer {
                return
            }

            detach()

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleBackgroundTap(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.requiresExclusiveTouchType = false
            tap.delegate = self

            targetContainer.addGestureRecognizer(tap)
            attachedContainer = targetContainer
            tapRecognizer = tap
            cleanupBox.store(tap)
        }

        func detach() {
            if let existing = tapRecognizer {
                existing.delegate = nil
                existing.view?.removeGestureRecognizer(existing)
            }
            cleanupBox.detachOnMainActor()
            tapRecognizer = nil
            attachedContainer = nil
        }

        @objc private func handleBackgroundTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            guard let activeResponder = Self.activeTextInputFirstResponder() else { return }
            DispatchQueue.main.async { [weak initialResponder = activeResponder] in
                Task { @MainActor in
                    guard let initialResponder,
                          UIResponder.studioActiveFirstResponder() === initialResponder else {
                        return
                    }
                    StudioKeyboardDismiss.dismiss()
                }
            }
        }

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            guard Self.activeTextInputFirstResponder() != nil else {
                return false
            }

            guard let probe = probeView,
                  probe.window != nil,
                  probe.bounds.width > 1,
                  probe.bounds.height > 1,
                  Self.isProbeVisible(probe, upTo: attachedContainer) else {
                return false
            }

            let pointInProbe = touch.location(in: probe)
            guard probe.bounds.contains(pointInProbe) else {
                return false
            }

            if let touchedView = touch.view,
               Self.isExcludedInteractiveView(touchedView, stoppingAt: attachedContainer) {
                return false
            }

            return true
        }

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        private static func resolveInteractiveContainer(for probe: UIView) -> UIView? {
            var responder: UIResponder? = probe.next
            while let current = responder {
                if let vc = current as? UIViewController,
                   let rootView = vc.view,
                   rootView.isUserInteractionEnabled {
                    return rootView
                }
                responder = current.next
            }
            return probe.window
        }

        private static func isProbeVisible(_ probe: UIView, upTo container: UIView?) -> Bool {
            var current: UIView? = probe
            while let node = current {
                if node.isHidden || node.alpha <= 0.01 {
                    return false
                }
                if node === container {
                    break
                }
                current = node.superview
            }
            return true
        }

        private static func activeTextInputFirstResponder() -> UIResponder? {
            guard let responder = UIResponder.studioActiveFirstResponder() else {
                return nil
            }
            if responder is UITextField
                || responder is UITextView
                || responder is UISearchBar
                || (responder as? UITextInput) != nil {
                return responder
            }
            return nil
        }

        private static func isExcludedInteractiveView(_ view: UIView, stoppingAt container: UIView?) -> Bool {
            let webViewClass: AnyClass? = NSClassFromString("WKWebView")
            var current: UIView? = view

            while let node = current {
                if node is UIControl
                    || node is UITextField
                    || node is UITextView
                    || node is UISearchBar
                    || node is UIPickerView
                    || node is UINavigationBar
                    || node is UITabBar
                    || node is UIToolbar
                    || (node as? UITextInput) != nil {
                    return true
                }

                if let webViewClass, node.isKind(of: webViewClass) {
                    return true
                }

                let className = NSStringFromClass(type(of: node))
                if className.contains("Button")
                    || className.contains("Menu")
                    || className.contains("TextField")
                    || className.contains("TextEditor")
                    || className.contains("WKWebView")
                    || className.contains("WKContentView") {
                    return true
                }

                if node === container {
                    break
                }
                current = node.superview
            }
            return false
        }
    }
}

// MARK: - SwiftUI View Modifiers

private struct StudioKeyboardDismissToolbarModifier: ViewModifier {
    let isVietnamese: Bool
    let isVisible: Bool
    let onInsertMention: (() -> Void)?
    let onInsertSlash: (() -> Void)?

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if isVisible {
                    if let onInsertMention {
                        Button {
                            onInsertMention()
                        } label: {
                            Text("@")
                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                        }
                        .accessibilityLabel(isVietnamese ? "Chèn @ ngữ cảnh" : "Insert @ mention")
                    }

                    if let onInsertSlash {
                        Button {
                            onInsertSlash()
                        } label: {
                            Text("/")
                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                        }
                        .accessibilityLabel(isVietnamese ? "Chèn lệnh /" : "Insert / command")
                    }

                    Spacer()

                    Button {
                        StudioKeyboardDismiss.dismiss()
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .accessibilityLabel(isVietnamese ? "Ẩn bàn phím" : "Dismiss keyboard")
                }
            }
        }
    }
}

public extension View {
    func studioTapToDismissKeyboard() -> some View {
        background(
            StudioWindowTapKeyboardDismissView()
                .allowsHitTesting(false)
        )
    }

    func studioKeyboardDismissToolbar(
        isVietnamese: Bool,
        isVisible: Bool = true,
        onInsertMention: (() -> Void)? = nil,
        onInsertSlash: (() -> Void)? = nil
    ) -> some View {
        modifier(
            StudioKeyboardDismissToolbarModifier(
                isVietnamese: isVietnamese,
                isVisible: isVisible,
                onInsertMention: onInsertMention,
                onInsertSlash: onInsertSlash
            )
        )
    }
}
