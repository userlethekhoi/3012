import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

extension LocalAIAuthService {
    // MARK: - Flow 1A: ChatGPT Plus/Pro/Business (On-Device OAuth 2.0 PKCE — ZERO VPS)

    @discardableResult
    public func signInChatGPTLocal(
        workspaceHint: String? = nil,
        forceLogin: Bool = false,
        existingAccountID: UUID? = nil
    ) async -> LocalAIAccountRecord? {
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = L10n.tr(
            "Đang mở trang đăng nhập OpenAI / ChatGPT trên iPhone...",
            "Opening OpenAI / ChatGPT sign-in on iPhone..."
        )
        defer {
            isAuthenticating = false
            activeWebSession = nil
            resourcesBox.stopLoopbackServer()
        }

        let pkce = PKCEPair.generate()
        let server = LoopbackOAuthServer(expectedPath: LocalOAuthEndpoints.openAICodexCallbackPath)
        resourcesBox.setLoopbackServer(server)

        do {
            let port = try await server.start(preferredPort: LocalOAuthEndpoints.openAICodexDefaultPort)
            let redirectURI = "http://localhost:\(port)\(LocalOAuthEndpoints.openAICodexCallbackPath)"
            guard let authorizeURL = LocalOAuthEndpoints.chatGPTAuthorizeURL(
                redirectURI: redirectURI,
                codeChallenge: pkce.challenge,
                state: pkce.state,
                workspaceHint: workspaceHint,
                forceLogin: forceLogin
            ) else {
                throw LocalOAuthError.invalidCallbackURL
            }

            let callbackURL = try await runLoopbackWebAuth(
                authorizeURL: authorizeURL,
                server: server,
                ephemeral: forceLogin || workspaceHint != nil
            )
            let parsed = try LocalOAuthEndpoints.parseOAuthCallback(
                url: callbackURL,
                expectedScheme: "http",
                expectedState: pkce.state,
                expectedHost: "127.0.0.1",
                expectedPath: LocalOAuthEndpoints.openAICodexCallbackPath
            )

            statusMessage = L10n.tr("Đang đổi OAuth token và tải danh sách Workspace...", "Exchanging OAuth token and fetching workspaces...")
            let tokens = try await exchangeOpenAIAuthorizationCode(
                code: parsed.code,
                codeVerifier: pkce.verifier,
                redirectURI: redirectURI
            )
            let record = await finalizeChatGPTTokens(
                accessToken: tokens.accessToken,
                refreshToken: tokens.refreshToken,
                idToken: tokens.idToken,
                expiresIn: tokens.expiresIn,
                existingAccountID: existingAccountID,
                preferredWorkspaceID: workspaceHint
            )
            statusMessage = L10n.tr("Đã đăng nhập \(record.displayName).", "Signed in as {0}.", values: ["\(record.displayName)"])
            onAccountAuthenticated?(record)
            return record
        } catch LocalOAuthError.cancelled {
            statusMessage = nil
            return nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
            return nil
        }
    }

    // MARK: - Flow 1B: ChatGPT Local Device Code Flow (Direct on iPhone — ZERO VPS!)

    public func startChatGPTLocalDeviceFlow(existingAccountID: UUID? = nil) {
        cancelActiveDeviceFlow()
        deviceFlowGeneration &+= 1
        let gen = deviceFlowGeneration
        errorMessage = nil
        statusMessage = L10n.tr("Đang tạo mã thiết bị ChatGPT trên iPhone...", "Requesting ChatGPT device code on iPhone...")

        let pollingTask = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            do {
                guard let userCodeURL = URL(string: "https://auth.openai.com/api/accounts/deviceauth/usercode") else {
                    throw LocalOAuthError.invalidCallbackURL
                }
                var req = URLRequest(url: userCodeURL)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
                req.httpBody = try JSONSerialization.data(withJSONObject: [
                    "client_id": LocalOAuthEndpoints.openAICodexClientID
                ])

                let (data, response) = try await self.performBoundedAuthData(for: req)
                guard !Task.isCancelled, self.deviceFlowGeneration == gen else { return }
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(statusCode),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let deviceAuthID = json["device_auth_id"] as? String,
                      let userCode = json["user_code"] as? String,
                      !deviceAuthID.isEmpty, !userCode.isEmpty else {
                    let msg = AIProviderClient.extractErrorMessage(data)
                    throw LocalOAuthError.tokenExchangeFailed("OpenAI Device Code (HTTP \(statusCode)): \(msg)")
                }

                let rawInterval: Int = {
                    if let n = json["interval"] as? Int { return n }
                    if let s = json["interval"] as? String, let n = Int(s) { return n }
                    return 5
                }()
                let interval = max(3, min(rawInterval, 15))
                let rawVerify = (json["verification_uri"] as? String) ?? "https://auth.openai.com/codex/device"
                guard let verificationURL = LocalOAuthEndpoints.trustedVerificationURL(
                    rawVerify,
                    allowedHosts: ["auth.openai.com", "chatgpt.com"],
                    requiredPathPrefix: "/codex/device"
                ) else {
                    throw LocalOAuthError.tokenExchangeFailed("OpenAI trả về verification URL không hợp lệ.")
                }

                let expiresAt = Date().addingTimeInterval(15 * 60)
                self.activeDeviceChallenge = LocalDeviceAuthChallenge(
                    kind: .chatgptLocal,
                    userCode: userCode,
                    verificationURL: verificationURL,
                    expiresAt: expiresAt,
                    pollIntervalSeconds: interval
                )
                self.statusMessage = L10n.tr(
                    "Nhập mã trên trang OpenAI để hoàn tất đăng nhập (không cần VPS).",
                    "Enter the code on OpenAI to finish signing in (no VPS required)."
                )

                try await self.pollChatGPTDeviceAuth(
                    deviceAuthID: deviceAuthID,
                    userCode: userCode,
                    intervalSeconds: interval,
                    expiresAt: expiresAt,
                    generation: gen,
                    existingAccountID: existingAccountID
                )
            } catch is CancellationError {
                if self.deviceFlowGeneration == gen {
                    self.activeDeviceChallenge = nil
                    self.statusMessage = nil
                }
            } catch {
                if self.deviceFlowGeneration == gen {
                    self.activeDeviceChallenge = nil
                    self.errorMessage = error.localizedDescription
                    self.statusMessage = nil
                }
            }
        }
        resourcesBox.setDevicePollingTask(pollingTask)
    }

    private func pollChatGPTDeviceAuth(
        deviceAuthID: String,
        userCode: String,
        intervalSeconds: Int,
        expiresAt: Date,
        generation: UInt64,
        existingAccountID: UUID?
    ) async throws {
        guard let pollURL = URL(string: "https://auth.openai.com/api/accounts/deviceauth/token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var currentInterval = intervalSeconds

        while Date() < expiresAt {
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }
            try await Task.sleep(nanoseconds: UInt64(currentInterval) * 1_000_000_000)
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }

            var req = URLRequest(url: pollURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "device_auth_id": deviceAuthID,
                "user_code": userCode
            ])

            let (data, response) = try await performBoundedAuthData(for: req)
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0

            if (200..<300).contains(code),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let authCode = json["authorization_code"] as? String,
               let verifier = json["code_verifier"] as? String,
               !authCode.isEmpty, !verifier.isEmpty {
                statusMessage = L10n.tr("Đã xác nhận! Đang hoàn tất OAuth token...", "Approved! Finalizing OAuth tokens...")
                let tokens = try await exchangeOpenAIAuthorizationCode(
                    code: authCode,
                    codeVerifier: verifier,
                    redirectURI: LocalOAuthEndpoints.openAIDeviceRedirectURI
                )
                let record = await finalizeChatGPTTokens(
                    accessToken: tokens.accessToken,
                    refreshToken: tokens.refreshToken,
                    idToken: tokens.idToken,
                    expiresIn: tokens.expiresIn,
                    existingAccountID: existingAccountID,
                    preferredWorkspaceID: nil
                )
                activeDeviceChallenge = nil
                statusMessage = L10n.tr("Đã đăng nhập \(record.displayName).", "Signed in as {0}.", values: ["\(record.displayName)"])
                onAccountAuthenticated?(record)
                return
            }

            if code == 403 || code == 404 {
                // Pending user approval on auth.openai.com/codex/device.
                continue
            }
            if code == 429 {
                currentInterval = min(currentInterval + 3, 20)
                continue
            }
            let detail = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.tokenExchangeFailed("Device auth error (HTTP \(code)): \(detail)")
        }

        throw LocalOAuthError.tokenExchangeFailed(L10n.tr(
            "Mã thiết bị đã hết hạn. Vui lòng bấm tạo mã mới.",
            "Device code expired. Please request a new code."
        ))
    }
}
