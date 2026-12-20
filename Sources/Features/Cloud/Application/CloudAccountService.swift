import AuthenticationServices
import Combine
import Foundation
import UIKit

@MainActor
private final class CloudWebAuthPresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        if let keyWindow = activeScene?.windows.first(where: { $0.isKeyWindow && !$0.isHidden }) {
            return keyWindow
        }
        if let normalWindow = activeScene?.windows.first(where: { $0.windowLevel == .normal && !$0.isHidden }) {
            return normalWindow
        }
        if let firstWindow = activeScene?.windows.first {
            return firstWindow
        }
        return UIWindow()
    }
}

/// Manages unified 3012 Cloud authentication (GitHub/Google PKCE OAuth & Email OTP),
/// live subscription quota state, 3012 Cloud AI Gateway models, and Pro BuildServer JWTs.
@MainActor
public final class CloudAccountService: ObservableObject {
    public static let shared = CloudAccountService()

    @Published public private(set) var user: CloudUserProfile? = nil
    @Published public private(set) var quota: CloudQuotaSnapshot? = nil
    @Published public private(set) var gatewayModels: [CloudGatewayModel] = []
    @Published private(set) var passwordEnabled = false
    @Published public private(set) var authProviders: CloudAuthProvidersInfo = CloudAuthProvidersInfo()
    @Published public private(set) var isLoading: Bool = false
    @Published public internal(set) var isAuthenticating: Bool = false
    @Published public private(set) var isSigningOut: Bool = false
    @Published public private(set) var otpPendingEmail: String? = nil
    @Published public private(set) var statusMessage: String? = nil
    @Published public internal(set) var errorMessage: String? = nil
    @Published public private(set) var lastBillingSource: String? = nil
    @Published public private(set) var lastSyncedAt: Date? = nil
    @Published public private(set) var sessionExpiredNotice: Bool = false

    /// Called after account/model sync or sign-out so `AIAgentService` stays synchronized.
    public var onAccountSynced: (([CloudGatewayModel], CloudUserProfile?, String) -> Void)?

    private var activeWebAuthSession: ASWebAuthenticationSession?
    private let presentationAnchor = CloudWebAuthPresentationAnchor()
    private var cachedBuildToken: (token: String, expiresAt: Date)? = nil
    @Published var workspaceLease: WorkspaceLease?
    @Published var quotaCurrent = false
    @Published var accountOffline = false
    private var hasRestoredOnLaunch: Bool = false
    private var sessionGeneration: UInt64 = 0

    private init() {
        reconcileStoredSessionOriginOnLaunch()
        loadCachedProfileAndQuota()
    }

    // MARK: - Accessors

    public var currentBaseURL: String {
        CloudBootstrapCore.normalizedBaseURL(
            UserDefaults.standard.string(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
        )
    }

    private func rawStoredSessionToken() -> String {
        (KeychainVault.loadString(forKey: CloudAccountCore.sessionTokenKeychainKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func storedSessionOrigin() -> String? {
        guard let raw = KeychainVault.loadString(forKey: CloudAccountCore.sessionOriginKeychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private func reconcileStoredSessionOriginOnLaunch() {
        let rawToken = rawStoredSessionToken()
        guard !rawToken.isEmpty else {
            KeychainVault.delete(forKey: CloudAccountCore.sessionOriginKeychainKey)
            return
        }
        if let origin = storedSessionOrigin() {
            if !CloudAccountCore.isSameCloudOrigin(origin, currentBaseURL) {
                sessionGeneration &+= 1
                invalidateLease()
                KeychainVault.delete(forKey: CloudAccountCore.sessionTokenKeychainKey)
                KeychainVault.delete(forKey: CloudAccountCore.sessionOriginKeychainKey)
                clearCachedProfileAndQuota()
            }
        } else {
            KeychainVault.saveString(currentBaseURL, forKey: CloudAccountCore.sessionOriginKeychainKey)
        }
    }

    public var sessionToken: String {
        let token = rawStoredSessionToken()
        guard !token.isEmpty else { return "" }
        if let origin = storedSessionOrigin(),
           !CloudAccountCore.isSameCloudOrigin(origin, currentBaseURL) {
            return ""
        }
        return token
    }

    public var isSignedIn: Bool {
        user != nil && sessionToken.hasPrefix("3012_sess_")
    }

    public var hasPriorityBuildAccess: Bool {
        guard isSignedIn && !accountOffline else { return false }
        return (user?.priorityBuild == true) || (quota?.priorityBuild == true)
    }

    public var deviceID: String {
        if let existing = KeychainVault.loadString(forKey: CloudAccountCore.deviceIDKeychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        let generated = "ios-\(UUID().uuidString.lowercased())"
        KeychainVault.saveString(generated, forKey: CloudAccountCore.deviceIDKeychainKey)
        return generated
    }

    public var aiGatewayBaseURL: String {
        CloudAccountCore.aiGatewayBaseURL(baseURL: currentBaseURL)
    }

    // MARK: - Telemetry Ingestion (Called from AIProviderClient)

    nonisolated public static func ingestHTTPResponseHeaders(
        _ allHeaderFields: [AnyHashable: Any],
        requestURL: URL?
    ) {
        guard let requestURL else { return }
        let configuredBase = UserDefaults.standard.string(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
        guard CloudAccountCore.isMatchingCloudGatewayURL(requestURL, configuredBaseURL: configuredBase) else {
            return
        }
        let telemetry = CloudAccountCore.parseGatewayTelemetryHeaders(allHeaderFields)
        guard !telemetry.isEmpty else { return }
        Task { @MainActor in
            CloudAccountService.shared.applyGatewayTelemetry(telemetry)
        }
    }

    public func applyGatewayTelemetry(_ telemetry: CloudGatewayTelemetryHeaders) {
        guard isSignedIn, !telemetry.isEmpty else { return }
        if let src = telemetry.billingSource {
            lastBillingSource = src
        }
        if let newBalance = telemetry.balanceMicroUSD, let current = user {
            user = current.withUpdatedCredit(newBalance)
            saveCachedProfileAndQuota()
        }
        if let currentQuota = quota {
            quota = currentQuota.applyingLiveTelemetry(telemetry)
            saveCachedProfileAndQuota()
        }
    }

    public func markSessionUnauthorized(ifMatchingToken failedToken: String? = nil) {
        let currentToken = sessionToken
        if let failedToken {
            let trimmedFailed = failedToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedFailed.isEmpty, trimmedFailed == currentToken else {
                return
            }
        }
        guard !currentToken.isEmpty || user != nil else { return }
        sessionGeneration &+= 1
        invalidateLease()
        KeychainVault.delete(forKey: CloudAccountCore.sessionTokenKeychainKey)
        KeychainVault.delete(forKey: CloudAccountCore.sessionOriginKeychainKey)
        cachedBuildToken = nil
        user = nil
        quota = nil
        gatewayModels = []
        sessionExpiredNotice = true
        errorMessage = L10n.tr(
            "Phiên đăng nhập 3012 Cloud đã hết hạn. Vui lòng đăng nhập lại.",
            "Your 3012 Cloud session expired. Please sign in again."
        )
        clearCachedProfileAndQuota()
        onAccountSynced?([], nil, aiGatewayBaseURL)
    }

    // MARK: - Launch Restore & Endpoint Sync

    public func restoreSessionOnLaunch() async {
        guard !hasRestoredOnLaunch else { return }
        hasRestoredOnLaunch = true
        if !sessionToken.isEmpty {
            _ = await refreshAccountAndQuota(silent: true)
        }
    }

    // A subscription or wallet purchase may have completed in the browser.
    func refreshOnResume() async {
        guard hasRestoredOnLaunch, !isAuthenticating, !isSigningOut, !isLoading,
              !sessionToken.isEmpty, Date().timeIntervalSince(lastSyncedAt ?? .distantPast) > 1 else { return }
        _ = await refreshAccountAndQuota(silent: true)
    }

    public func handleBaseURLChanged() {
        cachedBuildToken = nil
        let rawToken = rawStoredSessionToken()
        let savedOrigin = storedSessionOrigin()
        let hasLocalSession = !rawToken.isEmpty || user != nil
        if hasLocalSession {
            let originMatches = savedOrigin.map {
                CloudAccountCore.isSameCloudOrigin($0, currentBaseURL)
            } ?? false
            if !originMatches {
                sessionGeneration &+= 1
                invalidateLease()
                KeychainVault.delete(forKey: CloudAccountCore.sessionTokenKeychainKey)
                KeychainVault.delete(forKey: CloudAccountCore.sessionOriginKeychainKey)
                user = nil
                quota = nil
                gatewayModels = []
                otpPendingEmail = nil
                lastBillingSource = nil
                lastSyncedAt = nil
                sessionExpiredNotice = false
                errorMessage = nil
                statusMessage = L10n.tr(
                    "Đã đăng xuất 3012 Cloud vì máy chủ API đã thay đổi.",
                    "Signed out of 3012 Cloud because the API server origin changed."
                )
                clearCachedProfileAndQuota()
                onAccountSynced?([], nil, aiGatewayBaseURL)
            }
        }
        Task { @MainActor in
            await refreshAuthProviders()
            if isSignedIn {
                _ = await refreshAccountAndQuota(silent: true)
            }
        }
    }

    public func refreshAuthProviders() async {
        let requestedOrigin = currentBaseURL
        guard let url = CloudAccountCore.endpointURL(baseURL: requestedOrigin, path: "/v1/auth/providers") else {
            return
        }
        if let result = try? await performCloudRequest(url: url, method: "GET", bearerToken: nil, jsonBody: nil),
           CloudAccountCore.isSameCloudOrigin(requestedOrigin, currentBaseURL),
           (200...299).contains(result.statusCode),
           let info = CloudAccountCore.parseAuthProvidersJSON(result.data) {
            authProviders = info
            let flags = try? JSONSerialization.jsonObject(with: result.data) as? [String: Any]
            passwordEnabled = (flags?["password"] as? Bool == true) &&
                CloudAccountCore.isSameCloudOrigin(requestedOrigin, CloudBootstrapCore.defaultBaseURL)
        }
    }

    // MARK: - OAuth PKCE Sign-In (GitHub / Google)

    @discardableResult
    public func signInWithOAuth(_ provider: CloudOAuthProvider) async -> Bool {
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = nil
        sessionExpiredNotice = false
        defer { isAuthenticating = false }

        let startOrigin = currentBaseURL
        let pkce = PKCEPair.generate()
        guard let startURL = CloudAccountCore.oauthStartURL(
            baseURL: startOrigin,
            provider: provider,
            codeChallenge: pkce.challenge
        ) else {
            errorMessage = L10n.tr("URL máy chủ 3012 Cloud không hợp lệ.", "Invalid 3012 Cloud endpoint URL.")
            return false
        }

        do {
            let callbackURL = try await runWebAuthSession(startURL: startURL)
            guard CloudAccountCore.isSameCloudOrigin(startOrigin, currentBaseURL) else {
                return false
            }
            switch CloudAccountCore.parseOAuthCallbackCode(from: callbackURL) {
            case .failure(let err):
                let detail = err.localizedDescription
                errorMessage = L10n.tr(
                    "Đăng nhập \(provider.displayName) thất bại: \(detail)",
                    "{0} sign-in failed: {1}", values: ["\(provider.displayName)", "\(detail)"])
                return false
            case .success(let code):
                return await exchangePKCECode(code: code, verifier: pkce.verifier, expectedOrigin: startOrigin)
            }
        } catch LocalOAuthError.cancelled {
            statusMessage = L10n.tr("Đã hủy đăng nhập.", "Sign-in cancelled.")
            return false
        } catch let authErr as ASWebAuthenticationSessionError where authErr.code == .canceledLogin {
            statusMessage = L10n.tr("Đã hủy đăng nhập.", "Sign-in cancelled.")
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private final class CloudWebAuthGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, Error>?
        private var resumed = false
        private var pendingResult: Result<URL, Error>?
        private weak var session: ASWebAuthenticationSession?

        func install(_ continuation: CheckedContinuation<URL, Error>, session: ASWebAuthenticationSession) -> Bool {
            lock.lock()
            if resumed {
                let result = pendingResult ?? .failure(LocalOAuthError.cancelled)
                pendingResult = nil
                lock.unlock()
                continuation.resume(with: result)
                return false
            }
            if Task.isCancelled {
                resumed = true
                lock.unlock()
                continuation.resume(throwing: LocalOAuthError.cancelled)
                return false
            }
            self.continuation = continuation
            self.session = session
            lock.unlock()
            return true
        }

        func resume(with result: Result<URL, Error>) {
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            resumed = true
            let cont = continuation
            continuation = nil
            session = nil
            if cont == nil {
                pendingResult = result
            }
            lock.unlock()
            cont?.resume(with: result)
        }

        private struct UncheckedSendableSessionBox: @unchecked Sendable {
            let session: ASWebAuthenticationSession
        }

        func cancel() {
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            resumed = true
            let cont = continuation
            let active = session
            continuation = nil
            session = nil
            if cont == nil {
                pendingResult = .failure(LocalOAuthError.cancelled)
            }
            lock.unlock()
            if let active {
                let box = UncheckedSendableSessionBox(session: active)
                if Thread.isMainThread {
                    box.session.cancel()
                } else {
                    DispatchQueue.main.async {
                        box.session.cancel()
                    }
                }
            }
            cont?.resume(throwing: LocalOAuthError.cancelled)
        }
    }

    func runWebAuthSession(startURL: URL) async throws -> URL {
        let gate = CloudWebAuthGate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let session = ASWebAuthenticationSession(
                    url: startURL,
                    callbackURLScheme: CloudAccountCore.callbackScheme
                ) { [weak self] callbackURL, error in
                    Task { @MainActor in
                        self?.activeWebAuthSession = nil
                    }
                    if let authError = error as? ASWebAuthenticationSessionError,
                       authError.code == .canceledLogin {
                        gate.resume(with: .failure(LocalOAuthError.cancelled))
                    } else if let error {
                        gate.resume(with: .failure(error))
                    } else if let callbackURL {
                        gate.resume(with: .success(callbackURL))
                    } else {
                        gate.resume(with: .failure(LocalOAuthError.invalidCallbackURL))
                    }
                }
                session.presentationContextProvider = presentationAnchor
                session.prefersEphemeralWebBrowserSession = false
                guard gate.install(continuation, session: session) else {
                    return
                }
                self.activeWebAuthSession = session
                if !session.start() {
                    self.activeWebAuthSession = nil
                    gate.resume(with: .failure(LocalOAuthError.tokenExchangeFailed("Could not start ASWebAuthenticationSession.")))
                }
            }
        } onCancel: {
            gate.cancel()
        }
    }

    func exchangePKCECode(code: String, verifier: String, expectedOrigin: String) async -> Bool {
        let generation = sessionGeneration
        guard let url = CloudAccountCore.endpointURL(baseURL: expectedOrigin, path: "/v1/auth/pkce/exchange") else {
            errorMessage = L10n.tr("URL máy chủ 3012 Cloud không hợp lệ.", "Invalid 3012 Cloud endpoint URL.")
            return false
        }
        do {
            let result = try await performCloudRequest(
                url: url,
                method: "POST",
                bearerToken: nil,
                jsonBody: [
                    "code": code,
                    "code_verifier": verifier
                ]
            )
            guard CloudAccountCore.isSameCloudOrigin(expectedOrigin, currentBaseURL) else {
                return false
            }
            guard (200...299).contains(result.statusCode),
                  let session = CloudAccountCore.parseSessionResponseJSON(result.data) else {
                errorMessage = CloudAccountCore.parseErrorMessage(result.data)
                    ?? L10n.tr("Đổi mã đăng nhập thất bại (HTTP \(result.statusCode)).", "PKCE exchange failed (HTTP {0}).", values: ["\(result.statusCode)"])
                return false
            }
            guard generation == sessionGeneration else { return false }
            applySignedInSession(session, origin: expectedOrigin)
            _ = await refreshAccountAndQuota(silent: true)
            if isSignedIn {
                statusMessage = L10n.tr(
                    "Đã đăng nhập @\(session.user.username) (\(session.user.planName)).",
                    "Signed in as @{0} ({1}).", values: ["\(session.user.username)", "\(session.user.planName)"])
            }
            return isSignedIn
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Email OTP Sign-In

    @discardableResult
    public func requestEmailOTP(email rawEmail: String) async -> Bool {
        guard !isAuthenticating else { return false }
        let email = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email.contains("@"), email.contains(".") else {
            errorMessage = L10n.tr("Email không hợp lệ.", "Please enter a valid email address.")
            return false
        }
        guard let url = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/auth/otp/request") else {
            errorMessage = L10n.tr("URL máy chủ 3012 Cloud không hợp lệ.", "Invalid 3012 Cloud endpoint URL.")
            return false
        }

        isAuthenticating = true
        errorMessage = nil
        statusMessage = nil
        defer { isAuthenticating = false }

        do {
            let result = try await performCloudRequest(
                url: url,
                method: "POST",
                bearerToken: nil,
                jsonBody: ["email": email]
            )
            guard (200...299).contains(result.statusCode) else {
                errorMessage = CloudAccountCore.parseErrorMessage(result.data)
                    ?? L10n.tr("Không gửi được mã OTP (HTTP \(result.statusCode)).", "Failed to send OTP (HTTP {0}).", values: ["\(result.statusCode)"])
                return false
            }
            otpPendingEmail = email
            statusMessage = L10n.tr(
                "Đã gửi mã 6 số tới \(email). Kiểm tra hộp thư (kể cả Spam).",
                "Sent a 6-digit code to {0}. Check your inbox.", values: ["\(email)"])
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func verifyEmailOTP(email rawEmail: String, code rawCode: String) async -> Bool {
        guard !isAuthenticating else { return false }
        let email = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count == 6, code.allSatisfy(\.isNumber) else {
            errorMessage = L10n.tr("Mã OTP phải gồm đúng 6 chữ số.", "OTP code must be 6 digits.")
            return false
        }
        return await authenticateCredentials(path: "/v1/auth/otp/verify", fields: ["email": email, "code": code])
    }

    func updatePasswordAccount(email: String, registering: Bool, code: String? = nil,
                               username: String = "", password: String = "") async throws {
        let origin = currentBaseURL
        let generation = sessionGeneration
        let path = code == nil ? "/v1/auth/password/request" : "/v1/auth/password/confirm"
        guard passwordEnabled, !isAuthenticating, !isSigningOut,
              CloudAccountCore.isSameCloudOrigin(origin, CloudBootstrapCore.defaultBaseURL),
              let url = CloudAccountCore.endpointURL(baseURL: origin, path: path) else {
            throw URLError(.cannotConnectToHost)
        }
        var fields = ["email": email.trimmingCharacters(in: .whitespacesAndNewlines),
                      "purpose": registering ? "register" : "reset"]
        if let code {
            fields["code"] = code
            fields["password"] = password
            if registering { fields["username"] = username }
        }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = nil
        defer { isAuthenticating = false }
        let result = try await performCloudRequest(url: url, method: "POST", bearerToken: nil, jsonBody: fields)
        guard sessionGeneration == generation, CloudAccountCore.isSameCloudOrigin(origin, currentBaseURL)
        else { throw CancellationError() }
        guard (200...299).contains(result.statusCode),
              let reply = try? JSONSerialization.jsonObject(with: result.data) as? [String: Any],
              reply["ok"] as? Bool == true else {
            throw NSError(domain: "3012 Cloud", code: result.statusCode, userInfo: [
                NSLocalizedDescriptionKey: CloudAccountCore.parseErrorMessage(result.data)
                    ?? L10n.tr("Không thể xác minh tài khoản.", "Could not verify account.")
            ])
        }
    }

    func signInWithPassword(identifier: String, password: String) async -> Bool {
        guard passwordEnabled, !isAuthenticating, !isSigningOut,
              CloudAccountCore.isSameCloudOrigin(currentBaseURL, CloudBootstrapCore.defaultBaseURL) else { return false }
        return await authenticateCredentials(path: "/v1/auth/password/login", fields: [
            "identifier": identifier.trimmingCharacters(in: .whitespacesAndNewlines), "password": password
        ])
    }

    private func authenticateCredentials(path: String, fields: [String: String]) async -> Bool {
        let requestedOrigin = currentBaseURL
        let generation = sessionGeneration
        guard let url = CloudAccountCore.endpointURL(baseURL: requestedOrigin, path: path) else { return false }
        var body = fields
        body["client_type"] = "ios"
        isAuthenticating = true
        errorMessage = nil
        statusMessage = nil
        sessionExpiredNotice = false
        defer { isAuthenticating = false }

        do {
            let result = try await performCloudRequest(
                url: url,
                method: "POST",
                bearerToken: nil,
                jsonBody: body
            )
            guard generation == sessionGeneration else { return false }
            guard CloudAccountCore.isSameCloudOrigin(requestedOrigin, currentBaseURL) else {
                return false
            }
            guard (200...299).contains(result.statusCode),
                  let session = CloudAccountCore.parseSessionResponseJSON(result.data) else {
                errorMessage = CloudAccountCore.parseErrorMessage(result.data)
                    ?? L10n.tr("Đăng nhập thất bại (HTTP \(result.statusCode)).", "Sign-in failed (HTTP {0}).", values: ["\(result.statusCode)"])
                return false
            }
            otpPendingEmail = nil
            applySignedInSession(session, origin: requestedOrigin)
            _ = await refreshAccountAndQuota(silent: true)
            if isSignedIn {
                statusMessage = L10n.tr(
                    "Đã đăng nhập @\(session.user.username) (\(session.user.planName)).",
                    "Signed in as @{0} ({1}).", values: ["\(session.user.username)", "\(session.user.planName)"])
            }
            return isSignedIn
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func cancelPendingOTP() {
        otpPendingEmail = nil
        errorMessage = nil
        statusMessage = nil
    }

    // MARK: - Account, Quota & Gateway Model Refresh

    @discardableResult
    public func refreshAccountAndQuota(silent: Bool = false) async -> Bool {
        let startGen = sessionGeneration
        let requestedOrigin = currentBaseURL
        let token = sessionToken
        guard token.hasPrefix("3012_sess_") else {
            if !silent {
                errorMessage = L10n.tr("Bạn chưa đăng nhập tài khoản 3012 Cloud.", "Not signed in to 3012 Cloud.")
            }
            return false
        }
        guard !isLoading else { return false }
        isLoading = true
        if !silent {
            errorMessage = nil
            statusMessage = nil
        }
        defer { isLoading = false }

        guard let meURL = CloudAccountCore.endpointURL(baseURL: requestedOrigin, path: "/v1/auth/me"),
              let quotaURL = CloudAccountCore.endpointURL(baseURL: requestedOrigin, path: "/v1/account/quota"),
              let modelsURL = CloudAccountCore.endpointURL(baseURL: requestedOrigin, path: "/v1/ai/models") else {
            if !silent {
                errorMessage = L10n.tr("URL 3012 Cloud không hợp lệ.", "Invalid 3012 Cloud endpoint URL.")
            }
            return false
        }

        do {
            let meResult = try await performCloudRequest(url: meURL, method: "GET", bearerToken: token, jsonBody: nil)
            guard sessionGeneration == startGen,
                  sessionToken == token,
                  CloudAccountCore.isSameCloudOrigin(requestedOrigin, currentBaseURL) else {
                return false
            }
            if meResult.statusCode == 401 || meResult.statusCode == 403 {
                markSessionUnauthorized(ifMatchingToken: token)
                return false
            }
            if meResult.statusCode >= 500 || meResult.statusCode == 429 {
                restoreOfflineLease(token: token)
            }
            guard (200...299).contains(meResult.statusCode),
                  let freshUser = CloudAccountCore.parseUserMeJSON(meResult.data) else {
                if !silent {
                    errorMessage = CloudAccountCore.parseErrorMessage(meResult.data)
                        ?? L10n.tr("Không thể tải hồ sơ 3012 Cloud.", "Could not load 3012 Cloud profile.")
                }
                return false
            }
            if user?.planID != freshUser.planID || user?.priorityBuild != freshUser.priorityBuild {
                cachedBuildToken = nil
                gatewayModels = []
                quota = nil
            }
            user = freshUser
            confirmLease(userID: freshUser.id, token: token)
            sessionExpiredNotice = false

            let quotaRes = try? await performCloudRequest(url: quotaURL, method: "GET", bearerToken: token, jsonBody: nil)
            guard sessionGeneration == startGen,
                  sessionToken == token,
                  CloudAccountCore.isSameCloudOrigin(requestedOrigin, currentBaseURL) else {
                return false
            }
            if quotaRes?.statusCode == 401 {
                markSessionUnauthorized(ifMatchingToken: token)
                return false
            }
            var quotaSynced = false
            if let quotaRes,
               (200...299).contains(quotaRes.statusCode),
               let freshQuota = CloudAccountCore.parseQuotaJSON(quotaRes.data) {
                quota = freshQuota
                quotaSynced = true
            }

            let modelsRes = try? await performCloudRequest(url: modelsURL, method: "GET", bearerToken: token, jsonBody: nil)
            guard sessionGeneration == startGen,
                  sessionToken == token,
                  CloudAccountCore.isSameCloudOrigin(requestedOrigin, currentBaseURL) else {
                return false
            }
            if modelsRes?.statusCode == 401 {
                markSessionUnauthorized(ifMatchingToken: token)
                return false
            }
            var modelsSynced = false
            if let modelsRes,
               (200...299).contains(modelsRes.statusCode),
               let payload = try? JSONSerialization.jsonObject(with: modelsRes.data) as? [String: Any],
               payload["data"] is [[String: Any]] {
                gatewayModels = CloudAccountCore.parseGatewayModelsJSON(modelsRes.data)
                modelsSynced = true
            }

            quotaCurrent = quotaSynced
            saveCachedProfileAndQuota()
            onAccountSynced?(gatewayModels, user, aiGatewayBaseURL)
            guard quotaSynced && modelsSynced else {
                if !silent {
                    errorMessage = L10n.tr("Chưa đồng bộ đủ hạn mức và danh sách AI. Hãy thử lại.", "Quota or model sync incomplete. Please retry.")
                }
                return false
            }
            lastSyncedAt = Date()
            if !silent {
                statusMessage = L10n.tr(
                    "Đã đồng bộ gói \(freshUser.planName) • \(gatewayModels.count) model khả dụng.",
                    "Synced {0} plan • {1} models available.", values: ["\(freshUser.planName)", "\(gatewayModels.count)"])
            }
            return true
        } catch {
            if sessionGeneration == startGen && sessionToken == token && !Task.isCancelled {
                restoreOfflineLease(token: token)
            }
            if !silent, sessionGeneration == startGen {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    // MARK: - Pro BuildServer JWT

    public func validBuildServerProToken() async -> String? {
        guard hasPriorityBuildAccess else { return nil }
        if let cached = cachedBuildToken, cached.expiresAt > Date().addingTimeInterval(30) {
            return cached.token
        }
        let startGen = sessionGeneration
        let requestedOrigin = currentBaseURL
        let token = sessionToken
        guard token.hasPrefix("3012_sess_"),
              let url = CloudAccountCore.endpointURL(baseURL: requestedOrigin, path: "/v1/account/build-token") else {
            return nil
        }
        do {
            let res = try await performCloudRequest(url: url, method: "POST", bearerToken: token, jsonBody: [:])
            guard sessionGeneration == startGen,
                  sessionToken == token,
                  CloudAccountCore.isSameCloudOrigin(requestedOrigin, currentBaseURL) else {
                return nil
            }
            guard (200...299).contains(res.statusCode),
                  let payload = CloudAccountCore.parseBuildTokenJSON(res.data) else {
                return nil
            }
            let ttl = max(60, payload.expiresInSec - 180)
            cachedBuildToken = (payload.token, Date().addingTimeInterval(TimeInterval(ttl)))
            return payload.token
        } catch {
            return nil
        }
    }

    // MARK: - Sign Out

    public func signOut() async {
        guard !isSigningOut else { return }
        isSigningOut = true
        defer { isSigningOut = false }

        let oldToken = sessionToken
        let logoutOrigin = storedSessionOrigin() ?? currentBaseURL
        let logoutURL = oldToken.hasPrefix("3012_sess_")
            ? CloudAccountCore.endpointURL(baseURL: logoutOrigin, path: "/v1/auth/logout")
            : nil
        let currentDeviceID = deviceID

        sessionGeneration &+= 1
        invalidateLease()
        KeychainVault.delete(forKey: CloudAccountCore.sessionTokenKeychainKey)
        KeychainVault.delete(forKey: CloudAccountCore.sessionOriginKeychainKey)
        cachedBuildToken = nil
        user = nil
        quota = nil
        gatewayModels = []
        otpPendingEmail = nil
        lastBillingSource = nil
        lastSyncedAt = nil
        sessionExpiredNotice = false
        errorMessage = nil
        statusMessage = L10n.tr("Đã đăng xuất khỏi 3012 Cloud.", "Signed out of 3012 Cloud.")
        clearCachedProfileAndQuota()
        onAccountSynced?([], nil, aiGatewayBaseURL)

        if let logoutURL {
            Task.detached(priority: .utility) {
                _ = try? await CloudAccountService.performCloudHTTPRequest(
                    url: logoutURL,
                    method: "POST",
                    bearerToken: oldToken,
                    deviceID: currentDeviceID,
                    bodyData: Data("{}".utf8)
                )
            }
        }
    }

    // MARK: - Private Helpers

    private func applySignedInSession(_ session: CloudSessionPayload, origin: String) {
        sessionGeneration &+= 1
        invalidateLease()
        KeychainVault.saveString(session.token, forKey: CloudAccountCore.sessionTokenKeychainKey)
        KeychainVault.saveString(
            CloudBootstrapCore.normalizedBaseURL(origin),
            forKey: CloudAccountCore.sessionOriginKeychainKey
        )
        cachedBuildToken = nil
        gatewayModels = []
        quota = nil
        lastBillingSource = nil
        lastSyncedAt = nil
        user = session.user
        sessionExpiredNotice = false
        saveCachedProfileAndQuota()
        onAccountSynced?(gatewayModels, session.user, aiGatewayBaseURL)
    }

    private func loadCachedProfileAndQuota() {
        let defaults = UserDefaults.standard
        guard !sessionToken.isEmpty else {
            clearCachedProfileAndQuota()
            return
        }
        if let uData = defaults.data(forKey: CloudAccountCore.cachedUserDefaultsKey),
           let decodedUser = try? JSONDecoder().decode(CloudUserProfile.self, from: uData) {
            user = decodedUser
        }
        if let qData = defaults.data(forKey: CloudAccountCore.cachedQuotaDefaultsKey),
           let decodedQuota = try? JSONDecoder().decode(CloudQuotaSnapshot.self, from: qData) {
            quota = decodedQuota
        }
    }

    private func saveCachedProfileAndQuota() {
        let defaults = UserDefaults.standard
        if let user, let data = try? JSONEncoder().encode(user) {
            defaults.set(data, forKey: CloudAccountCore.cachedUserDefaultsKey)
        }
        if let quota, let data = try? JSONEncoder().encode(quota) {
            defaults.set(data, forKey: CloudAccountCore.cachedQuotaDefaultsKey)
        } else if quota == nil {
            defaults.removeObject(forKey: CloudAccountCore.cachedQuotaDefaultsKey)
        }
    }

    private func clearCachedProfileAndQuota() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: CloudAccountCore.cachedUserDefaultsKey)
        defaults.removeObject(forKey: CloudAccountCore.cachedQuotaDefaultsKey)
    }

    struct CloudHTTPResponse: Sendable {
        let statusCode: Int
        let data: Data
    }

    func performCloudRequest(
        url: URL,
        method: String,
        bearerToken: String?,
        jsonBody: [String: Any]?
    ) async throws -> CloudHTTPResponse {
        let bodyData = try jsonBody.map { try JSONSerialization.data(withJSONObject: $0) }
        return try await Self.performCloudHTTPRequest(
            url: url,
            method: method,
            bearerToken: bearerToken,
            deviceID: deviceID,
            bodyData: bodyData
        )
    }

    nonisolated private static func performCloudHTTPRequest(
        url: URL,
        method: String,
        bearerToken: String?,
        deviceID: String,
        bodyData: Data?
    ) async throws -> CloudHTTPResponse {
        guard CloudBootstrapCore.isStrictPublicHTTPSURL(url.absoluteString),
              let host = url.host,
              !host.isEmpty else {
            throw NSError(
                domain: "CloudAccountService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: L10n.tr("URL 3012 Cloud không hợp lệ.", "Invalid 3012 Cloud URL.")]
            )
        }

        let hostIsPublic = await Task.detached(priority: .userInitiated) {
            FreeLLMDirectoryRedirectBlocker.resolveAndValidatePublicHost(host)
        }.value
        guard hostIsPublic else {
            throw NSError(
                domain: "CloudAccountService",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: L10n.tr("Không thể kết nối máy chủ 3012 Cloud công khai.", "3012 Cloud host is unreachable or non-public.")]
            )
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil

        let redirectBlocker = FreeLLMDirectoryRedirectBlocker()
        let session = URLSession(configuration: config, delegate: redirectBlocker, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        request.setValue(deviceID, forHTTPHeaderField: "X-3012-Device-ID")
        if let bearerToken, !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        if let bodyData {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
        }

        let maxBytes = 2 * 1024 * 1024
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectBlocker)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(
                domain: "CloudAccountService",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: L10n.tr("Phản hồi không hợp lệ từ 3012 Cloud.", "Invalid response from 3012 Cloud.")]
            )
        }
        if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
            throw NSError(
                domain: "CloudAccountService",
                code: -4,
                userInfo: [NSLocalizedDescriptionKey: L10n.tr("Phản hồi 3012 Cloud quá lớn.", "3012 Cloud response exceeded size limit.")]
            )
        }

        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count >= maxBytes {
                throw NSError(
                    domain: "CloudAccountService",
                    code: -4,
                    userInfo: [NSLocalizedDescriptionKey: L10n.tr("Phản hồi 3012 Cloud quá lớn.", "3012 Cloud response exceeded size limit.")]
                )
            }
            data.append(byte)
        }

        let metricsDone = await redirectBlocker.waitForMetricsIfNeeded()
        guard metricsDone, redirectBlocker.unsafeRemoteIP == nil else {
            throw NSError(
                domain: "CloudAccountService",
                code: -5,
                userInfo: [NSLocalizedDescriptionKey: L10n.tr("Đã chặn kết nối tới địa chỉ mạng không hợp lệ.", "Blocked connection to unverified peer IP.")]
            )
        }

        return CloudHTTPResponse(statusCode: http.statusCode, data: data)
    }
}

extension CloudAccountService {
    func hubRequest<T: Decodable>(_ type: T.Type, project: CloudHubLink? = nil,
                                  mine: Bool = false, upload: [String: Any]? = nil) async throws -> T {
        let origin = currentBaseURL
        let token = sessionToken
        let generation = sessionGeneration
        let suffix = project.map { "/\($0.path)/download" } ?? ""
        guard let url = CloudAccountCore.endpointURL(baseURL: origin, path: "/v1/hub/projects" + suffix,
                queryItems: mine ? [URLQueryItem(name: "mine", value: "1")] : []),
              !(mine || upload != nil) || isSignedIn else { throw URLError(.userAuthenticationRequired) }
        let response = try await performCloudRequest(url: url, method: upload == nil ? "GET" : "POST",
            bearerToken: isSignedIn ? token : nil, jsonBody: upload)
        try Task.checkCancellation()
        guard sessionGeneration == generation, token == sessionToken, origin == currentBaseURL else {
            throw CancellationError()
        }
        guard (200...299).contains(response.statusCode) else {
            let info = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any]
            throw NSError(domain: "3012 Hub", code: response.statusCode, userInfo: [
                NSLocalizedDescriptionKey: info?["error"] as? String ?? "Hub HTTP \(response.statusCode)"
            ])
        }
        return try JSONDecoder().decode(type, from: response.data)
    }
}
