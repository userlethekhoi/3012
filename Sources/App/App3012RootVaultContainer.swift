import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

struct App3012RootVaultContainer<Content: View>: View {
    @ObservedObject private var vaultService = BiometricVaultService.shared
    @Environment(\.scenePhase) private var scenePhase
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    private var showLocalPrivacyBlur: Bool {
        !vaultService.isLocked
            && !vaultService.isAuthenticating
            && !vaultService.isSuppressingPrivacyBlurAfterAuth
            && vaultService.isPrivacyBlurEnabled
            && scenePhase != .active
    }

    var body: some View {
        ZStack {
            content
                .disabled(vaultService.isLocked)
                .allowsHitTesting(!vaultService.isLocked)
                .accessibilityHidden(vaultService.isLocked)

            if showLocalPrivacyBlur {
                PrivacyBlurShieldOverlayView()
                    .zIndex(998)
                    .transition(.opacity)
            }

            if vaultService.isLocked {
                BiometricLockOverlayView(vaultService: vaultService)
                    .zIndex(999)
                    .transition(.opacity)
            }
        }
        .onAppear {
            PrivacyBlurWindowCoordinator.shared.syncAllScenes()
        }
        .onChange(of: showLocalPrivacyBlur) { _ in
            PrivacyBlurWindowCoordinator.shared.syncAllScenes()
        }
        .onChange(of: scenePhase) { _ in
            PrivacyBlurWindowCoordinator.shared.syncAllScenes()
        }
        .onChange(of: vaultService.isAuthenticating) { _ in
            PrivacyBlurWindowCoordinator.shared.syncAllScenes()
        }
        .onChange(of: vaultService.isSuppressingPrivacyBlurAfterAuth) { _ in
            PrivacyBlurWindowCoordinator.shared.syncAllScenes()
        }
        .onChange(of: vaultService.isPrivacyBlurEnabled) { _ in
            PrivacyBlurWindowCoordinator.shared.syncAllScenes()
        }
        .onChange(of: vaultService.isLocked) { locked in
            PrivacyBlurWindowCoordinator.shared.syncAllScenes()
            if locked {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder),
                    to: nil,
                    from: nil,
                    for: nil
                )
                for case let windowScene as UIWindowScene in UIApplication.shared.connectedScenes {
                    for window in windowScene.windows {
                        window.rootViewController?.dismiss(animated: false)
                    }
                }
            }
        }
    }
}
