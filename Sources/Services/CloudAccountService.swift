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
    @Published public private(set) var authProviders: CloudAuthProvidersInfo = CloudAuthProvidersInfo()
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var isAuthenticating: Bool = false
    @Published public private(set) var otpPendingEmail: String? = nil
    @Published public private(set) var statusMessage: String? = nil
    @Published public private(set) var errorMessage: String? = nil
    @Published public private(set) var lastBillingSource: String? = nil
    @Published public private(set) var lastSyncedAt: Date? = nil
    @Published public private(set) var sessionExpiredNotice: Bool = false

    /// Called after account/model sync or sign-out so `AIAgentService` stays synchronized.
    public var onAccountSynced: (([CloudGatewayModel], CloudUserProfile?, String) -> Void)?

    private var activeWebAuthSession: ASWebAuthenticationSession?
    private let presentationAnchor = CloudWebAuthPresentationAnchor()
    private var cachedBuildToken: (token: String, expiresAt: Date)? = nil
    private var hasRestoredOnLaunch: Bool = false

    private init() {
        loadCachedProfileAndQuota()
    }

    // MARK: - Accessors

    public var currentBaseURL: String {
        CloudBootstrapCore.normalizedBaseURL(
            UserDefaults.standard.string(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
        )
    }

    public var sessionToken: String {
        (KeychainVault.loadString(forKey: CloudAccountCore.sessionTokenKeychainKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isSignedIn: Bool {
        user != nil && sessionToken.hasPrefix("3012_sess_")
    }

    public var hasPriorityBuildAccess: Bool {
        guard isSignedIn else { return false }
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
        guard !telemetry.isEmpty else { return }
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

    public func markSessionUnauthorized() {
        guard !sessionToken.isEmpty || user != nil else { return }
        KeychainVault.delete(forKey: CloudAccountCore.sessionTokenKeychainKey)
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
        await refreshAuthProviders()
        if !sessionToken.isEmpty {
            _ = await refreshAccountAndQuota(silent: true)
        }
    }

    public func handleBaseURLChanged() {
        cachedBuildToken = nil
        Task { @MainActor in
            await refreshAuthProviders()
            if isSignedIn {
                _ = await refreshAccountAndQuota(silent: true)
            }
        }
    }

    public func refreshAuthProviders() async {
        guard let url = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/auth/providers") else {
            return
        }
        if let result = try? await performCloudRequest(url: url, method: "GET", bearerToken: nil, jsonBody: nil),
           (200...299).contains(result.statusCode),
           let info = CloudAccountCore.parseAuthProvidersJSON(result.data) {
            authProviders = info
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

        let pkce = PKCEPair.generate()
        guard let startURL = CloudAccountCore.oauthStartURL(
            baseURL: currentBaseURL,
            provider: provider,
            codeChallenge: pkce.challenge
        ) else {
            errorMessage = L10n.tr("URL máy chủ 3012 Cloud không hợp lệ.", "Invalid 3012 Cloud endpoint URL.")
            return false
        }

        do {
            let callbackURL = try await runWebAuthSession(startURL: startURL)
            switch CloudAccountCore.parseOAuthCallbackCode(from: callbackURL) {
            case .failure(let err):
                let detail = err.localizedDescription
                errorMessage = L10n.tr(
                    "Đăng nhập \(provider.displayName) thất bại: \(detail)",
                    "\(provider.displayName) sign-in failed: \(detail)"
                )
                return false
            case .success(let code):
                return await exchangePKCECode(code: code, verifier: pkce.verifier)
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
        private weak var session: ASWebAuthenticationSession?

        func install(_ continuation: CheckedContinuation<URL, Error>, session: ASWebAuthenticationSession) {
            lock.lock()
            self.continuation = continuation
            self.session = session
            lock.unlock()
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

    private func runWebAuthSession(startURL: URL) async throws -> URL {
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
                gate.install(continuation, session: session)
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

    private func exchangePKCECode(code: String, verifier: String) async -> Bool {
        guard let url = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/auth/pkce/exchange") else {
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
            guard (200...299).contains(result.statusCode),
                  let session = CloudAccountCore.parseSessionResponseJSON(result.data) else {
                errorMessage = CloudAccountCore.parseErrorMessage(result.data)
                    ?? L10n.tr("Đổi mã đăng nhập thất bại (HTTP \(result.statusCode)).", "PKCE exchange failed (HTTP \(result.statusCode)).")
                return false
            }
            applySignedInSession(session)
            _ = await refreshAccountAndQuota(silent: true)
            statusMessage = L10n.tr(
                "Đã đăng nhập @\(session.user.username) (\(session.user.planName)).",
                "Signed in as @\(session.user.username) (\(session.user.planName))."
            )
            return true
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
                    ?? L10n.tr("Không gửi được mã OTP (HTTP \(result.statusCode)).", "Failed to send OTP (HTTP \(result.statusCode)).")
                return false
            }
            otpPendingEmail = email
            statusMessage = L10n.tr(
                "Đã gửi mã 6 số tới \(email). Kiểm tra hộp thư (kể cả Spam).",
                "Sent a 6-digit code to \(email). Check your inbox."
            )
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
        guard let url = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/auth/otp/verify") else {
            errorMessage = L10n.tr("URL máy chủ 3012 Cloud không hợp lệ.", "Invalid 3012 Cloud endpoint URL.")
            return false
        }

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
                jsonBody: [
                    "email": email,
                    "code": code,
                    "client_type": "ios"
                ]
            )
            guard (200...299).contains(result.statusCode),
                  let session = CloudAccountCore.parseSessionResponseJSON(result.data) else {
                errorMessage = CloudAccountCore.parseErrorMessage(result.data)
                    ?? L10n.tr("Xác thực OTP thất bại (HTTP \(result.statusCode)).", "OTP verification failed (HTTP \(result.statusCode)).")
                return false
            }
            otpPendingEmail = nil
            applySignedInSession(session)
            _ = await refreshAccountAndQuota(silent: true)
            statusMessage = L10n.tr(
                "Đã đăng nhập @\(session.user.username) (\(session.user.planName)).",
                "Signed in as @\(session.user.username) (\(session.user.planName))."
            )
            return true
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

        guard let meURL = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/auth/me"),
              let quotaURL = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/account/quota"),
              let modelsURL = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/ai/models") else {
            if !silent {
                errorMessage = L10n.tr("URL 3012 Cloud không hợp lệ.", "Invalid 3012 Cloud endpoint URL.")
            }
            return false
        }

        do {
            let meResult = try await performCloudRequest(url: meURL, method: "GET", bearerToken: token, jsonBody: nil)
            if meResult.statusCode == 401 || meResult.statusCode == 403 {
                markSessionUnauthorized()
                return false
            }
            guard (200...299).contains(meResult.statusCode),
                  let freshUser = CloudAccountCore.parseUserMeJSON(meResult.data) else {
                if !silent {
                    errorMessage = CloudAccountCore.parseErrorMessage(meResult.data)
                        ?? L10n.tr("Không thể tải hồ sơ 3012 Cloud.", "Could not load 3012 Cloud profile.")
                }
                return false
            }
            user = freshUser
            sessionExpiredNotice = false

            if let quotaRes = try? await performCloudRequest(url: quotaURL, method: "GET", bearerToken: token, jsonBody: nil),
               (200...299).contains(quotaRes.statusCode),
               let freshQuota = CloudAccountCore.parseQuotaJSON(quotaRes.data) {
                quota = freshQuota
            }

            if let modelsRes = try? await performCloudRequest(url: modelsURL, method: "GET", bearerToken: token, jsonBody: nil),
               (200...299).contains(modelsRes.statusCode) {
                gatewayModels = CloudAccountCore.parseGatewayModelsJSON(modelsRes.data)
            }

            lastSyncedAt = Date()
            saveCachedProfileAndQuota()
            onAccountSynced?(gatewayModels, user, aiGatewayBaseURL)
            if !silent {
                statusMessage = L10n.tr(
                    "Đã đồng bộ gói \(freshUser.planName) • \(gatewayModels.count) model khả dụng.",
                    "Synced \(freshUser.planName) plan • \(gatewayModels.count) models available."
                )
            }
            return true
        } catch {
            if !silent {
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
        let token = sessionToken
        guard token.hasPrefix("3012_sess_"),
              let url = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/account/build-token") else {
            return nil
        }
        do {
            let res = try await performCloudRequest(url: url, method: "POST", bearerToken: token, jsonBody: [:])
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
        let token = sessionToken
        if token.hasPrefix("3012_sess_"),
           let url = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/auth/logout") {
            _ = try? await performCloudRequest(url: url, method: "POST", bearerToken: token, jsonBody: [:])
        }
        KeychainVault.delete(forKey: CloudAccountCore.sessionTokenKeychainKey)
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
    }

    // MARK: - Private Helpers

    private func applySignedInSession(_ session: CloudSessionPayload) {
        KeychainVault.saveString(session.token, forKey: CloudAccountCore.sessionTokenKeychainKey)
        cachedBuildToken = nil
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
        }
    }

    private func clearCachedProfileAndQuota() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: CloudAccountCore.cachedUserDefaultsKey)
        defaults.removeObject(forKey: CloudAccountCore.cachedQuotaDefaultsKey)
    }

    private struct CloudHTTPResponse {
        let statusCode: Int
        let data: Data
    }

    private func performCloudRequest(
        url: URL,
        method: String,
        bearerToken: String?,
        jsonBody: [String: Any]?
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
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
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
