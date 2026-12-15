import Combine
import Foundation
import LocalAuthentication
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Persisted UserDefaults Keys (#31, #32, #34)

public enum BiometricVaultSettingsKeys {
    public static let appLockEnabled = "3012.security.biometricLockEnabled"
    public static let privacyBlurEnabled = "3012.security.privacyBlurEnabled"
    public static let lockGracePeriodSeconds = "3012.security.lockGracePeriodSeconds"
    public static let preCommitSecretGuardEnabled = "3012.security.preCommitSecretGuardEnabled"
    public static let allowedGracePeriods: [Int] = [0, 30, 120, 300]
}

// MARK: - Biometric Vault & Privacy Blur Service (#31)

private final class BiometricAuthEvaluationGate: @unchecked Sendable {
    private let lock = NSLock()
    private let context: LAContext
    private var continuation: CheckedContinuation<(Bool, String?), Never>?
    private var pendingOutcome: (Bool, String?)?
    private var isResolved = false

    init(context: LAContext) {
        self.context = context
    }

    func install(_ continuation: CheckedContinuation<(Bool, String?), Never>) -> Bool {
        lock.lock()
        if isResolved {
            let outcome = pendingOutcome ?? (false, nil)
            pendingOutcome = nil
            lock.unlock()
            continuation.resume(returning: outcome)
            return false
        }
        if Task.isCancelled {
            isResolved = true
            lock.unlock()
            context.invalidate()
            continuation.resume(returning: (false, nil))
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    func finish(success: Bool, errorMessage: String?) {
        lock.lock()
        guard !isResolved else {
            lock.unlock()
            return
        }
        isResolved = true
        let cont = continuation
        continuation = nil
        if cont == nil {
            pendingOutcome = (success, errorMessage)
        }
        lock.unlock()
        cont?.resume(returning: (success, errorMessage))
    }

    func cancel() {
        lock.lock()
        let shouldResolve = !isResolved
        isResolved = true
        let cont = continuation
        continuation = nil
        if shouldResolve && cont == nil {
            pendingOutcome = (false, nil)
        }
        lock.unlock()
        context.invalidate()
        if shouldResolve {
            cont?.resume(returning: (false, nil))
        }
    }
}

@MainActor
public final class BiometricVaultService: ObservableObject {
    public static let shared = BiometricVaultService()
    public static let allowedGracePeriods: [Int] = [0, 30, 120, 300]

    @Published public private(set) var isAppLockEnabled: Bool
    @Published public var isPrivacyBlurEnabled: Bool {
        didSet {
            guard !isReloading else { return }
            defaults.set(isPrivacyBlurEnabled, forKey: BiometricVaultSettingsKeys.privacyBlurEnabled)
            if !isPrivacyBlurEnabled {
                isPrivacyBlurActive = false
            }
        }
    }
    @Published public var lockGracePeriodSeconds: Int {
        didSet {
            let clamped = BiometricVaultService.clampGracePeriod(lockGracePeriodSeconds)
            if lockGracePeriodSeconds != clamped {
                lockGracePeriodSeconds = clamped
                return
            }
            guard !isReloading else { return }
            defaults.set(clamped, forKey: BiometricVaultSettingsKeys.lockGracePeriodSeconds)
        }
    }
    @Published public var isPreCommitSecretGuardEnabled: Bool {
        didSet {
            guard !isReloading else { return }
            defaults.set(isPreCommitSecretGuardEnabled, forKey: BiometricVaultSettingsKeys.preCommitSecretGuardEnabled)
        }
    }

    // Runtime lock, blur & cached biometry capability state (zero LAContext IPC in SwiftUI body)
    @Published public private(set) var isLocked: Bool = false
    @Published public private(set) var isPrivacyBlurActive: Bool = false
    @Published public private(set) var isAuthenticating: Bool = false
    @Published public private(set) var isSuppressingPrivacyBlurAfterAuth: Bool = false
    @Published public private(set) var cachedBiometryType: LABiometryType = .none
    @Published public private(set) var isDeviceAuthAvailable: Bool = false
    @Published public var lastAuthError: String? = nil

    private var backgroundedAt: Date? = nil
    private var postAuthBlurSuppressionTask: Task<Void, Never>? = nil
    private var isReloading: Bool = false
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedLock = defaults.object(forKey: BiometricVaultSettingsKeys.appLockEnabled) as? Bool ?? false
        let savedBlur = defaults.object(forKey: BiometricVaultSettingsKeys.privacyBlurEnabled) as? Bool ?? false
        let rawGrace = defaults.object(forKey: BiometricVaultSettingsKeys.lockGracePeriodSeconds) as? Int ?? 30
        let savedGuard = defaults.object(forKey: BiometricVaultSettingsKeys.preCommitSecretGuardEnabled) as? Bool ?? true

        self.isAppLockEnabled = savedLock
        self.isPrivacyBlurEnabled = savedBlur
        self.lockGracePeriodSeconds = BiometricVaultService.clampGracePeriod(rawGrace)
        self.isPreCommitSecretGuardEnabled = savedGuard
        self.refreshBiometryCapabilities()
        self.isLocked = savedLock && self.isDeviceAuthAvailable
    }

    nonisolated public static func clampGracePeriod(_ seconds: Int) -> Int {
        let allowed = BiometricVaultSettingsKeys.allowedGracePeriods
        if allowed.contains(seconds) {
            return seconds
        }
        if seconds <= 0 {
            return 0
        }
        return allowed.min(by: { abs($0 - seconds) < abs($1 - seconds) }) ?? 30
    }

    nonisolated public static func preCommitSecretGuardDefaultEnabled() -> Bool {
        if let stored = UserDefaults.standard.object(forKey: BiometricVaultSettingsKeys.preCommitSecretGuardEnabled) as? Bool {
            return stored
        }
        return true
    }

    public func refreshBiometryCapabilities() {
        let context = LAContext()
        defer { context.invalidate() }
        let deviceAuthOK = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        isDeviceAuthAvailable = deviceAuthOK
        cachedBiometryType = context.biometryType
    }

    public var biometryDisplayName: String {
        switch cachedBiometryType {
        case .faceID:
            return "Face ID"
        case .touchID:
            return "Touch ID"
        default:
            return L10n.tr("Mật mã thiết bị", "Device Passcode")
        }
    }

    public var biometrySystemImage: String {
        switch cachedBiometryType {
        case .faceID:
            return "faceid"
        case .touchID:
            return "touchid"
        default:
            return "lock.shield.fill"
        }
    }

    public func canUseDeviceAuthentication() -> Bool {
        let context = LAContext()
        defer { context.invalidate() }
        let ok = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        isDeviceAuthAvailable = ok
        return ok
    }

    public func clearPostAuthPrivacyBlurSuppression() {
        postAuthBlurSuppressionTask?.cancel()
        postAuthBlurSuppressionTask = nil
        if isSuppressingPrivacyBlurAfterAuth {
            isSuppressingPrivacyBlurAfterAuth = false
        }
    }

    private func beginAuthenticationCycle() {
        postAuthBlurSuppressionTask?.cancel()
        postAuthBlurSuppressionTask = nil
        isAuthenticating = true
        isSuppressingPrivacyBlurAfterAuth = true
        isPrivacyBlurActive = false
        lastAuthError = nil
    }

    private func finishAuthenticationCycle() {
        isAuthenticating = false
        #if canImport(UIKit)
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let hasActiveScene = windowScenes.contains { $0.activationState == .foregroundActive }
        let hasInactiveScene = windowScenes.contains { $0.activationState == .foregroundInactive }
        #else
        let hasActiveScene = false
        let hasInactiveScene = false
        #endif
        if !hasActiveScene && hasInactiveScene {
            schedulePostAuthBlurSuppressionFallback()
        } else {
            clearPostAuthPrivacyBlurSuppression()
        }
    }

    private func schedulePostAuthBlurSuppressionFallback() {
        postAuthBlurSuppressionTask?.cancel()
        postAuthBlurSuppressionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled, !self.isAuthenticating else { return }
            self.postAuthBlurSuppressionTask = nil
            self.isSuppressingPrivacyBlurAfterAuth = false
            #if canImport(UIKit)
            let windowScenes = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
            let hasActiveScene = windowScenes.contains { $0.activationState == .foregroundActive }
            let hasNonActiveScene = windowScenes.contains {
                $0.activationState == .foregroundInactive || $0.activationState == .background
            }
            if !hasActiveScene && hasNonActiveScene && self.isPrivacyBlurEnabled && !self.isLocked {
                self.isPrivacyBlurActive = true
            }
            #endif
        }
    }

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            if !isAuthenticating && !isSuppressingPrivacyBlurAfterAuth {
                isPrivacyBlurActive = isPrivacyBlurEnabled
            }

        case .background:
            clearPostAuthPrivacyBlurSuppression()
            if backgroundedAt == nil {
                backgroundedAt = Date()
            }
            isPrivacyBlurActive = isPrivacyBlurEnabled
            if isAppLockEnabled && lockGracePeriodSeconds == 0 && isDeviceAuthAvailable {
                isLocked = true
            }

        case .active:
            clearPostAuthPrivacyBlurSuppression()
            refreshBiometryCapabilities()
            isPrivacyBlurActive = false
            if !isDeviceAuthAvailable {
                isLocked = false
            } else if isAppLockEnabled, let leftAt = backgroundedAt {
                let elapsed = Date().timeIntervalSince(leftAt)
                if elapsed < 0 || elapsed >= TimeInterval(lockGracePeriodSeconds) {
                    isLocked = true
                }
            }
            backgroundedAt = nil

        @unknown default:
            break
        }
    }

    public func authenticateAndUnlock(reason: String) async -> Bool {
        guard !isAuthenticating else { return false }
        beginAuthenticationCycle()
        defer { finishAuthenticationCycle() }

        let ok = await evaluateDeviceOwnerAuthentication(reason: reason)
        if ok {
            isLocked = false
            isPrivacyBlurActive = false
            backgroundedAt = nil
            lastAuthError = nil
        }
        return ok
    }

    public func setAppLockEnabled(_ enabled: Bool) async -> Bool {
        if enabled == isAppLockEnabled {
            lastAuthError = nil
            return true
        }
        guard !isAuthenticating else { return false }
        beginAuthenticationCycle()
        defer { finishAuthenticationCycle() }

        guard canUseDeviceAuthentication() else {
            lastAuthError = L10n.tr(
                "Thiết bị chưa thiết lập Face ID, Touch ID hoặc Mật mã màn hình.",
                "Device biometrics or passcode are not configured on this device."
            )
            return false
        }

        let reason = enabled
            ? L10n.tr(
                "Xác thực để bật Khóa sinh trắc học cho 3012 IDE",
                "Authenticate to enable Biometric Vault Lock for 3012 IDE"
            )
            : L10n.tr(
                "Xác thực để tắt Khóa sinh trắc học của 3012 IDE",
                "Authenticate to disable Biometric Vault Lock for 3012 IDE"
            )

        let ok = await evaluateDeviceOwnerAuthentication(reason: reason)
        if ok {
            isAppLockEnabled = enabled
            defaults.set(enabled, forKey: BiometricVaultSettingsKeys.appLockEnabled)
            if !enabled {
                isLocked = false
                backgroundedAt = nil
            }
            lastAuthError = nil
        }
        return ok
    }

    public func lockNow() {
        guard canUseDeviceAuthentication() else {
            lastAuthError = L10n.tr(
                "Thiết bị chưa bật Face ID / Touch ID hoặc mật mã nên không thể khóa.",
                "Cannot lock because device biometrics or passcode are not configured."
            )
            return
        }
        isLocked = true
        lastAuthError = nil
    }

    public func reloadPreferencesFromDefaults() {
        isReloading = true
        defer { isReloading = false }

        refreshBiometryCapabilities()

        let savedBlur = defaults.object(forKey: BiometricVaultSettingsKeys.privacyBlurEnabled) as? Bool ?? false
        let rawGrace = defaults.object(forKey: BiometricVaultSettingsKeys.lockGracePeriodSeconds) as? Int ?? 30
        let savedGuard = defaults.object(forKey: BiometricVaultSettingsKeys.preCommitSecretGuardEnabled) as? Bool ?? true

        // Hardening (C1): Never disable an active App Lock or clear `isLocked` from defaults reload;
        // disabling App Lock may ONLY occur through authenticated `setAppLockEnabled(false)`.
        if !isAppLockEnabled {
            let savedLock = defaults.object(forKey: BiometricVaultSettingsKeys.appLockEnabled) as? Bool ?? false
            let effectiveLock = savedLock && isDeviceAuthAvailable
            isAppLockEnabled = effectiveLock
            if savedLock && !effectiveLock {
                defaults.set(false, forKey: BiometricVaultSettingsKeys.appLockEnabled)
            }
        }
        isPrivacyBlurEnabled = savedBlur
        lockGracePeriodSeconds = BiometricVaultService.clampGracePeriod(rawGrace)
        isPreCommitSecretGuardEnabled = savedGuard

        if !savedBlur {
            isPrivacyBlurActive = false
        }
    }

    private func evaluateDeviceOwnerAuthentication(reason: String) async -> Bool {
        let context = LAContext()
        defer { context.invalidate() }
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            lastAuthError = authError?.localizedDescription
                ?? L10n.tr("Không thể khởi chạy xác thực thiết bị.", "Device authentication is unavailable.")
            return false
        }

        let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = cleanReason.isEmpty
            ? L10n.tr("Mở khóa 3012 Mobile IDE", "Unlock 3012 Mobile IDE")
            : cleanReason

        let gate = BiometricAuthEvaluationGate(context: context)
        let outcome: (Bool, String?) = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<(Bool, String?), Never>) in
                guard gate.install(continuation) else { return }
                context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: prompt) { success, error in
                    gate.finish(success: success, errorMessage: error?.localizedDescription)
                }
            }
        } onCancel: {
            gate.cancel()
        }

        if !outcome.0 {
            lastAuthError = outcome.1 ?? L10n.tr("Xác thực đã bị hủy hoặc thất bại.", "Authentication was cancelled or failed.")
        }
        return outcome.0
    }
}

// MARK: - Reusable Overlays for App3012Main Wiring (#31)

public struct BiometricLockOverlayView: View {
    @ObservedObject var vaultService: BiometricVaultService

    @MainActor
    public init(vaultService: BiometricVaultService? = nil) {
        self.vaultService = vaultService ?? .shared
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 18) {
                ZStack(alignment: .bottomTrailing) {
                    IDECodeMarkVector(size: 68)
                    Image(systemName: vaultService.biometrySystemImage)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .padding(7)
                        .background(Circle().fill(Color.accentColor))
                        .offset(x: 6, y: 6)
                }

                VStack(spacing: 6) {
                    Text(L10n.tr("3012 Vault đang khóa", "3012 Vault Locked"))
                        .font(.system(size: 20, weight: .bold))
                    Text(L10n.tr(
                        "Xác thực bằng \(vaultService.biometryDisplayName) để tiếp tục truy cập mã nguồn.",
                        "Authenticate with \(vaultService.biometryDisplayName) to unlock your workspace."
                    ))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                }

                if let err = vaultService.lastAuthError, !err.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                            .font(.system(size: 12))
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundColor(.orange)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.14))
                    .cornerRadius(10)
                    .padding(.horizontal, 24)
                }

                IDEActionButton(prominence: .prominent, tint: .accentColor, fullWidth: false) {
                    Task {
                        _ = await vaultService.authenticateAndUnlock(
                            reason: L10n.tr(
                                "Mở khóa không gian làm việc 3012 IDE",
                                "Unlock 3012 Mobile IDE workspace"
                            )
                        )
                    }
                } label: {
                    if vaultService.isAuthenticating {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: vaultService.biometrySystemImage)
                    }
                    Text(L10n.tr(
                        "Mở khóa bằng \(vaultService.biometryDisplayName)",
                        "Unlock with \(vaultService.biometryDisplayName)"
                    ))
                }
                .disabled(vaultService.isAuthenticating)
            }
            .padding(28)
            .frame(maxWidth: 360)
        }
        .contentShape(Rectangle())
        .allowsHitTesting(true)
        .accessibilityAddTraits(.isModal)
    }
}

public struct PrivacyBlurShieldOverlayView: View {
    public init() {}

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundColor(.accentColor)
                Text("3012 IDE")
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundColor(.primary)
                Text(L10n.tr("Chế độ bảo vệ riêng tư đang bật", "Privacy Shield Active"))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
        }
        .contentShape(Rectangle())
        .allowsHitTesting(true)
    }
}
