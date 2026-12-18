import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

extension LocalAIAuthService {
    // MARK: - Flow 2: OpenRouter 1-Tap OAuth PKCE

    @discardableResult
    public func signInOpenRouterOAuth() async -> (record: LocalAIAccountRecord, apiKey: String)? {
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = L10n.tr("Đang mở OpenRouter 1-Tap OAuth...", "Opening OpenRouter 1-Tap OAuth...")
        defer {
            isAuthenticating = false
            activeWebSession = nil
        }

        let pkce = PKCEPair.generate()
        guard let authorizeURL = LocalOAuthEndpoints.openRouterAuthorizeURL(
            callbackURL: LocalOAuthEndpoints.openRouterDefaultCallbackURL,
            codeChallenge: pkce.challenge
        ) else {
            errorMessage = LocalOAuthError.invalidCallbackURL.localizedDescription
            statusMessage = nil
            return nil
        }

        do {
            let callbackURL = try await runCustomSchemeWebAuth(
                authorizeURL: authorizeURL,
                callbackScheme: LocalOAuthEndpoints.customURLScheme,
                ephemeral: false
            )
            let parsed = try LocalOAuthEndpoints.parseOAuthCallback(
                url: callbackURL,
                expectedScheme: LocalOAuthEndpoints.customURLScheme,
                expectedState: nil,
                expectedHost: LocalOAuthEndpoints.openRouterCallbackHost
            )

            statusMessage = L10n.tr("Đang nhận OpenRouter API Key tự động...", "Retrieving OpenRouter API key automatically...")
            guard let exchangeURL = URL(string: "https://openrouter.ai/api/v1/auth/keys") else {
                throw LocalOAuthError.invalidCallbackURL
            }
            var req = URLRequest(url: exchangeURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "code": parsed.code,
                "code_verifier": pkce.verifier,
                "code_challenge_method": "S256"
            ])

            let (data, response) = try await performBoundedAuthData(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let apiKey = (json["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !apiKey.isEmpty else {
                let detail = AIProviderClient.extractErrorMessage(data)
                throw LocalOAuthError.tokenExchangeFailed("OpenRouter (HTTP \(status)): \(detail)")
            }

            let labelInfo = await fetchOpenRouterKeyInfo(apiKey: apiKey)
            let existing = accounts.first(where: { $0.kind == .openRouterOAuth })
            let accountID = existing?.id ?? UUID()
            KeychainVault.saveString(apiKey, forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))

            let record = LocalAIAccountRecord(
                id: accountID,
                kind: .openRouterOAuth,
                email: labelInfo.label,
                displayName: labelInfo.label.isEmpty ? "OpenRouter OAuth" : labelInfo.label,
                planLabel: labelInfo.planLabel,
                workspaces: [],
                selectedWorkspaceID: nil,
                tokenExpiresAt: nil,
                lastRefreshedAt: Date(),
                customOAuthClientID: nil
            )
            upsertAccount(record)
            statusMessage = L10n.tr("Đã kết nối OpenRouter tự động (đã lưu Keychain).", "Connected OpenRouter automatically (saved in Keychain).")
            onAccountAuthenticated?(record)
            return (record, apiKey)
        } catch LocalOAuthError.cancelled {
            statusMessage = nil
            return nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
            return nil
        }
    }

    private func fetchOpenRouterKeyInfo(apiKey: String) async -> (label: String, planLabel: String) {
        guard let url = URL(string: "https://openrouter.ai/api/v1/auth/key") else {
            return ("OpenRouter", "OAuth Key")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await performBoundedAuthData(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let inner = json["data"] as? [String: Any] else {
                return ("OpenRouter", "OAuth Key")
            }
            let label = (inner["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "OpenRouter"
            let isFreeTier = (inner["is_free_tier"] as? Bool) ?? false
            let plan = isFreeTier ? "OpenRouter Free Tier" : "OpenRouter Paid / Credits"
            return (label.isEmpty ? "OpenRouter" : label, plan)
        } catch {
            return ("OpenRouter", "OAuth Key")
        }
    }
}
