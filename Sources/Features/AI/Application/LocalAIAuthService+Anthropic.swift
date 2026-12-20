import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

extension LocalAIAuthService {
    // MARK: - Flow 5: Anthropic Claude (OAuth PKCE + 1-Tap Console API Key with Prompt Caching)

    @discardableResult
    public func signInAnthropicWithAPIKey(_ rawKey: String) async -> (record: LocalAIAccountRecord, apiKey: String)? {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = L10n.tr("Vui lòng nhập Anthropic API Key.", "Please enter an Anthropic API Key.")
            return nil
        }
        errorMessage = nil
        statusMessage = L10n.tr("Đang lưu Anthropic Claude Key (bật Prompt Caching)...", "Saving Anthropic Claude Key (Prompt Caching ON)...")

        let existing = accounts.first(where: { $0.kind == .anthropicClaude })
        let accountID = existing?.id ?? UUID()
        KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
        KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
        KeychainVault.saveString(trimmed, forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))

        let record = LocalAIAccountRecord(
            id: accountID,
            kind: .anthropicClaude,
            email: "",
            displayName: "Anthropic Claude",
            planLabel: "API Key • Prompt Caching ON",
            workspaces: [],
            selectedWorkspaceID: nil,
            tokenExpiresAt: nil,
            lastRefreshedAt: Date(),
            customOAuthClientID: nil
        )
        upsertAccount(record)
        statusMessage = L10n.tr("Đã kết nối Anthropic Claude.", "Connected Anthropic Claude.")
        onAccountAuthenticated?(record)
        return (record, trimmed)
    }

    @discardableResult
    public func signInAnthropicOAuth() async -> LocalAIAccountRecord? {
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = L10n.tr("Đang mở Anthropic Claude OAuth...", "Opening Anthropic Claude OAuth...")
        defer {
            isAuthenticating = false
            activeWebSession = nil
            resourcesBox.stopLoopbackServer()
        }

        let pkce = PKCEPair.generate()
        let server = LoopbackOAuthServer(expectedPath: "/callback")
        resourcesBox.setLoopbackServer(server)

        do {
            let port = try await server.start(preferredPort: nil)
            let redirectURI = "http://localhost:\(port)/callback"
            guard let authorizeURL = LocalOAuthEndpoints.anthropicAuthorizeURL(
                redirectURI: redirectURI,
                codeChallenge: pkce.challenge,
                state: pkce.state
            ) else {
                throw LocalOAuthError.invalidCallbackURL
            }

            let callbackURL = try await runLoopbackWebAuth(
                authorizeURL: authorizeURL,
                server: server,
                ephemeral: false
            )
            let parsed = try LocalOAuthEndpoints.parseOAuthCallback(
                url: callbackURL,
                expectedScheme: "http",
                expectedState: pkce.state,
                expectedHost: "127.0.0.1",
                expectedPath: "/callback"
            )

            guard let tokenURL = URL(string: "https://console.anthropic.com/v1/oauth/token") else {
                throw LocalOAuthError.invalidCallbackURL
            }
            var req = URLRequest(url: tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "grant_type": "authorization_code",
                "code": parsed.code,
                "state": pkce.state,
                "client_id": LocalOAuthEndpoints.anthropicOAuthClientID,
                "redirect_uri": redirectURI,
                "code_verifier": pkce.verifier
            ])

            let (data, response) = try await performBoundedAuthData(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let accessToken = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !accessToken.isEmpty else {
                let msg = AIProviderClient.extractErrorMessage(data)
                throw LocalOAuthError.tokenExchangeFailed(L10n.tr(
                    "Anthropic từ chối OAuth cho ứng dụng bên thứ 3 (HTTP \(status)): \(msg). Khuyên dùng Anthropic API Key (có Prompt Caching), GitHub Copilot, hoặc OpenRouter 1-Tap OAuth.",
                    "Anthropic declined third-party OAuth (HTTP {0}): {1}. Use Anthropic API Key (with Prompt Caching), GitHub Copilot, or OpenRouter 1-Tap OAuth instead.", values: ["\(status)", "\(msg)"]))
            }

            let refreshToken = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600

            let existing = accounts.first(where: { $0.kind == .anthropicClaude })
            let accountID = existing?.id ?? UUID()
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
            KeychainVault.saveString(accessToken, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
            let anthropicRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
            if let refreshToken, !refreshToken.isEmpty {
                KeychainVault.saveString(refreshToken, forKey: anthropicRefreshKey)
            } else {
                KeychainVault.delete(forKey: anthropicRefreshKey)
            }

            let record = LocalAIAccountRecord(
                id: accountID,
                kind: .anthropicClaude,
                email: "",
                displayName: "Anthropic Claude OAuth",
                planLabel: "Claude OAuth • Prompt Caching ON",
                workspaces: [],
                selectedWorkspaceID: nil,
                tokenExpiresAt: Date().addingTimeInterval(expiresIn),
                lastRefreshedAt: Date(),
                customOAuthClientID: nil
            )
            upsertAccount(record)
            statusMessage = L10n.tr("Đã kết nối Anthropic Claude OAuth.", "Connected Anthropic Claude OAuth.")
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
}
