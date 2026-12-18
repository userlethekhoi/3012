import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

@MainActor
private final class PrivacyBlurShieldViewController: UIViewController {
    private let subtitleLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        blurView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(blurView)
        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: view.topAnchor),
            blurView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            blurView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        let iconConfig = UIImage.SymbolConfiguration(pointSize: 40, weight: .semibold)
        let iconView = UIImageView(image: UIImage(systemName: "lock.shield.fill", withConfiguration: iconConfig))
        iconView.tintColor = .tintColor
        iconView.contentMode = .scaleAspectFit

        let titleLabel = UILabel()
        titleLabel.text = "3012 IDE"
        titleLabel.font = .monospacedSystemFont(ofSize: 16, weight: .bold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        refreshLocalizedText()

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, subtitleLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        blurView.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: blurView.contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: blurView.contentView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: blurView.contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: blurView.contentView.trailingAnchor, constant: -24)
        ])
    }

    func refreshLocalizedText() {
        subtitleLabel.text = L10n.tr("Chế độ bảo vệ riêng tư đang bật", "Privacy Shield Active")
    }
}

@MainActor
final class PrivacyBlurWindowCoordinator: NSObject {
    static let shared = PrivacyBlurWindowCoordinator()

    private var shieldWindows: [ObjectIdentifier: UIWindow] = [:]

    private var shouldAllowPrivacyShield: Bool {
        let vault = BiometricVaultService.shared
        return !vault.isLocked
            && !vault.isAuthenticating
            && !vault.isSuppressingPrivacyBlurAfterAuth
            && vault.isPrivacyBlurEnabled
    }

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSceneWillDeactivate(_:)),
            name: UIScene.willDeactivateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSceneDidActivate(_:)),
            name: UIScene.didActivateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSceneDidEnterBackground(_:)),
            name: UIScene.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSceneDidDisconnect(_:)),
            name: UIScene.didDisconnectNotification,
            object: nil
        )
    }

    @objc nonisolated private func handleSceneWillDeactivate(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                let windowScene = notification.object as? UIWindowScene
                self.processSceneWillDeactivate(windowScene)
            }
        } else {
            Task { @MainActor in
                self.syncAllScenes()
            }
        }
    }

    @objc nonisolated private func handleSceneDidActivate(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if !BiometricVaultService.shared.isAuthenticating {
                    BiometricVaultService.shared.clearPostAuthPrivacyBlurSuppression()
                }
                if let windowScene = notification.object as? UIWindowScene {
                    self.tearDownShield(for: ObjectIdentifier(windowScene))
                    self.syncScene(windowScene)
                } else {
                    self.syncAllScenes()
                }
            }
        } else {
            Task { @MainActor in
                if !BiometricVaultService.shared.isAuthenticating {
                    BiometricVaultService.shared.clearPostAuthPrivacyBlurSuppression()
                }
                self.syncAllScenes()
            }
        }
    }

    @objc nonisolated private func handleSceneDidEnterBackground(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if !BiometricVaultService.shared.isAuthenticating {
                    BiometricVaultService.shared.clearPostAuthPrivacyBlurSuppression()
                }
                if let windowScene = notification.object as? UIWindowScene {
                    self.syncScene(windowScene)
                } else {
                    self.syncAllScenes()
                }
            }
        } else {
            Task { @MainActor in
                if !BiometricVaultService.shared.isAuthenticating {
                    BiometricVaultService.shared.clearPostAuthPrivacyBlurSuppression()
                }
                self.syncAllScenes()
            }
        }
    }

    @objc nonisolated private func handleSceneDidDisconnect(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if let windowScene = notification.object as? UIWindowScene {
                    self.tearDownShield(for: ObjectIdentifier(windowScene))
                }
                self.pruneDisconnectedScenes()
            }
        } else {
            Task { @MainActor in
                self.pruneDisconnectedScenes()
            }
        }
    }

    private func processSceneWillDeactivate(_ windowScene: UIWindowScene?) {
        pruneDisconnectedScenes()
        guard shouldAllowPrivacyShield else {
            hideAllShields()
            return
        }
        guard let windowScene else {
            syncAllScenes(visible: true)
            return
        }
        if windowScene.activationState != .foregroundActive {
            syncScene(windowScene, visible: true)
        } else {
            // `willDeactivateNotification` can fire immediately before UIKit transitions
            // `activationState` from `.foregroundActive` to `.foregroundInactive`.
            // Re-sync on the next main runloop turn so `.foregroundActive` scenes are never shielded.
            Task { @MainActor [weak self, weak windowScene] in
                guard let self, let windowScene else { return }
                self.syncScene(windowScene, visible: self.shouldAllowPrivacyShield)
            }
        }
    }

    func syncAllScenes(visible: Bool? = nil) {
        pruneDisconnectedScenes()
        let allowShield = (visible ?? shouldAllowPrivacyShield) && shouldAllowPrivacyShield
        guard allowShield else {
            hideAllShields()
            return
        }

        for case let windowScene as UIWindowScene in UIApplication.shared.connectedScenes {
            applySceneSync(windowScene, allowShield: true)
        }
    }

    func syncScene(_ windowScene: UIWindowScene, visible: Bool? = nil) {
        pruneDisconnectedScenes()
        let allowShield = (visible ?? shouldAllowPrivacyShield) && shouldAllowPrivacyShield
        applySceneSync(windowScene, allowShield: allowShield)
    }

    private func applySceneSync(_ windowScene: UIWindowScene, allowShield: Bool) {
        let sceneID = ObjectIdentifier(windowScene)
        guard allowShield,
              windowScene.activationState != .unattached,
              windowScene.activationState != .foregroundActive else {
            tearDownShield(for: sceneID)
            return
        }

        let preferredStyle = windowScene.windows
            .first(where: { $0 !== shieldWindows[sceneID] })?
            .overrideUserInterfaceStyle ?? .unspecified

        if let existing = shieldWindows[sceneID] {
            existing.frame = windowScene.coordinateSpace.bounds
            existing.windowLevel = UIWindow.Level.alert + 1
            existing.overrideUserInterfaceStyle = preferredStyle
            (existing.rootViewController as? PrivacyBlurShieldViewController)?.refreshLocalizedText()
            existing.isHidden = false
        } else {
            let window = UIWindow(windowScene: windowScene)
            window.frame = windowScene.coordinateSpace.bounds
            window.windowLevel = UIWindow.Level.alert + 1
            window.backgroundColor = .clear
            window.overrideUserInterfaceStyle = preferredStyle
            window.isUserInteractionEnabled = false
            window.isAccessibilityElement = false
            window.accessibilityElementsHidden = true
            window.rootViewController = PrivacyBlurShieldViewController()
            window.isHidden = false
            shieldWindows[sceneID] = window
        }
    }

    private func tearDownShield(for sceneID: ObjectIdentifier) {
        guard let window = shieldWindows.removeValue(forKey: sceneID) else { return }
        window.isHidden = true
        window.rootViewController = nil
    }

    private func hideAllShields() {
        for window in shieldWindows.values {
            window.isHidden = true
            window.rootViewController = nil
        }
        shieldWindows.removeAll()
    }

    private func pruneDisconnectedScenes() {
        let activeSceneIDs = Set(
            UIApplication.shared.connectedScenes.compactMap { scene -> ObjectIdentifier? in
                guard let windowScene = scene as? UIWindowScene,
                      windowScene.activationState != .unattached else { return nil }
                return ObjectIdentifier(windowScene)
            }
        )
        for (id, window) in shieldWindows where !activeSceneIDs.contains(id) {
            window.isHidden = true
            window.rootViewController = nil
            shieldWindows.removeValue(forKey: id)
        }
    }
}
