import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

extension LocalAIAuthService {
    // MARK: - Flow 4: Google Gemini / Google AI (Local API Key + Optional Google OAuth PKCE)

    @discardableResult
    public func signInGoogleGeminiWithAPIKey(_ rawKey: String) async -> (record: LocalAIAccountRecord, apiKey: String)? {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = L10n.tr("Vui lòng nhập Google AI Studio API Key.", "Please enter a Google AI Studio API Key.")
            return nil
        }
        errorMessage = nil
        statusMessage = L10n.tr("Đang lưu Google Gemini API Key vào Keychain...", "Saving Google Gemini API Key to Keychain...")

        let existing = accounts.first(where: { $0.kind == .googleGemini })
        let accountID = existing?.id ?? UUID()
        KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
        KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
        KeychainVault.saveString(trimmed, forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))

        let record = LocalAIAccountRecord(
            id: accountID,
            kind: .googleGemini,
            email: "",
            displayName: "Google AI Studio",
            planLabel: "Gemini API Key",
            workspaces: [],
            selectedWorkspaceID: nil,
            tokenExpiresAt: nil,
            lastRefreshedAt: Date(),
            customOAuthClientID: nil
        )
        upsertAccount(record)
        statusMessage = L10n.tr("Đã kết nối Google Gemini (lưu trong Keychain).", "Connected Google Gemini (saved in Keychain).")
        onAccountAuthenticated?(record)
        return (record, trimmed)
    }

    @discardableResult
    public func signInGoogleGeminiOAuth(clientID rawClientID: String) async -> LocalAIAccountRecord? {
        let clientID = rawClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            errorMessage = L10n.tr(
                "Cần Google Cloud OAuth Client ID (Desktop/iOS) để đăng nhập Google OAuth PKCE.",
                "A Google Cloud OAuth Client ID is required for Google OAuth PKCE."
            )
            return nil
        }
        guard !isAuthenticating else { return nil }
        isAuthenticating = true
        errorMessage = nil
        statusMessage = L10n.tr("Đang mở Google OAuth 2.0 PKCE...", "Opening Google OAuth 2.0 PKCE...")
        googleCustomClientID = clientID
        defer {
            isAuthenticating = false
            activeWebSession = nil
            resourcesBox.stopLoopbackServer()
        }

        let pkce = PKCEPair.generate()
        let server = LoopbackOAuthServer(expectedPath: "/auth/callback")
        resourcesBox.setLoopbackServer(server)

        do {
            let port = try await server.start(preferredPort: nil)
            let redirectURI = "http://127.0.0.1:\(port)/auth/callback"
            guard let authorizeURL = LocalOAuthEndpoints.googleAuthorizeURL(
                clientID: clientID,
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
                expectedPath: "/auth/callback"
            )

            guard let tokenURL = URL(string: "https://oauth2.googleapis.com/token") else {
                throw LocalOAuthError.invalidCallbackURL
            }
            var req = URLRequest(url: tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.httpBody = formEncodedBody([
                ("grant_type", "authorization_code"),
                ("code", parsed.code),
                ("client_id", clientID),
                ("redirect_uri", redirectURI),
                ("code_verifier", pkce.verifier)
            ])

            let (data, response) = try await performBoundedAuthData(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let accessToken = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !accessToken.isEmpty else {
                let msg = AIProviderClient.extractErrorMessage(data)
                throw LocalOAuthError.tokenExchangeFailed("Google OAuth (HTTP \(status)): \(msg)")
            }

            let refreshToken = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let idClaims = (json["id_token"] as? String).flatMap { LocalJWTClaims.decodeJWT($0) }
            let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600

            let existing = accounts.first(where: { $0.kind == .googleGemini })
            let accountID = existing?.id ?? UUID()
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
            KeychainVault.saveString(accessToken, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
            let googleRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
            if let refreshToken, !refreshToken.isEmpty {
                KeychainVault.saveString(refreshToken, forKey: googleRefreshKey)
            } else {
                KeychainVault.delete(forKey: googleRefreshKey)
            }

            let email = idClaims?.email ?? ""
            let record = LocalAIAccountRecord(
                id: accountID,
                kind: .googleGemini,
                email: email,
                displayName: idClaims?.name ?? (email.isEmpty ? "Google Gemini OAuth" : email),
                planLabel: "Google OAuth 2.0",
                workspaces: [],
                selectedWorkspaceID: nil,
                tokenExpiresAt: Date().addingTimeInterval(expiresIn),
                lastRefreshedAt: Date(),
                customOAuthClientID: clientID
            )
            upsertAccount(record)
            statusMessage = L10n.tr("Đã đăng nhập Google Gemini OAuth.", "Signed in with Google Gemini OAuth.")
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
