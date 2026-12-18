import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

struct ThreeFingerTabSwipeHost: UIViewRepresentable {
    let isEnabled: Bool
    let onSwipeLeft: () -> Void
    let onSwipeRight: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onSwipeLeft: onSwipeLeft, onSwipeRight: onSwipeRight)
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onWindowChanged = { [weak coord = context.coordinator] anchor, window in
            coord?.attach(hostView: anchor, to: window)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onSwipeLeft = onSwipeLeft
        context.coordinator.onSwipeRight = onSwipeRight
        context.coordinator.attach(hostView: uiView, to: uiView.window)
        context.coordinator.updateEnabledState()
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        uiView.onWindowChanged = nil
        coordinator.detach()
    }

    final class AnchorView: UIView {
        var onWindowChanged: ((AnchorView, UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChanged?(self, window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var onSwipeLeft: () -> Void
        var onSwipeRight: () -> Void
        private weak var hostView: UIView?
        private weak var attachedWindow: UIWindow?
        private var leftSwipe: UISwipeGestureRecognizer?
        private var rightSwipe: UISwipeGestureRecognizer?

        init(isEnabled: Bool, onSwipeLeft: @escaping () -> Void, onSwipeRight: @escaping () -> Void) {
            self.isEnabled = isEnabled
            self.onSwipeLeft = onSwipeLeft
            self.onSwipeRight = onSwipeRight
            super.init()
        }

        func attach(hostView: UIView, to window: UIWindow?) {
            self.hostView = hostView
            guard attachedWindow !== window else {
                updateEnabledState()
                return
            }
            detach()
            guard let window else { return }

            let left = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            left.direction = .left
            left.numberOfTouchesRequired = 3
            left.cancelsTouchesInView = false
            left.delaysTouchesBegan = false
            left.delegate = self

            let right = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            right.direction = .right
            right.numberOfTouchesRequired = 3
            right.cancelsTouchesInView = false
            right.delaysTouchesBegan = false
            right.delegate = self

            window.addGestureRecognizer(left)
            window.addGestureRecognizer(right)
            attachedWindow = window
            leftSwipe = left
            rightSwipe = right
            updateEnabledState()
        }

        func updateEnabledState() {
            leftSwipe?.isEnabled = isEnabled
            rightSwipe?.isEnabled = isEnabled
        }

        func detach() {
            if let left = leftSwipe {
                left.view?.removeGestureRecognizer(left)
            }
            if let right = rightSwipe {
                right.view?.removeGestureRecognizer(right)
            }
            leftSwipe = nil
            rightSwipe = nil
            attachedWindow = nil
        }

        @objc private func handleSwipe(_ recognizer: UISwipeGestureRecognizer) {
            guard isEnabled, recognizer.state == .ended else { return }
            if recognizer.direction == .left {
                onSwipeLeft()
            } else if recognizer.direction == .right {
                onSwipeRight()
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled,
                  let host = hostView,
                  let window = host.window,
                  !host.isHidden,
                  host.alpha > 0.01,
                  window.rootViewController?.presentedViewController == nil else {
                return false
            }
            let point = gestureRecognizer.location(in: host)
            return host.bounds.contains(point)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
