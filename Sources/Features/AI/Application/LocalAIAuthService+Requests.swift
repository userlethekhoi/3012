import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

extension LocalAIAuthService {
    // MARK: - Unified Outbound Access Token Resolution (with Hard Workspace Isolation Guard)

    public func validAccessToken(for profile: AIProviderProfile) async throws -> (token: String, accountIDHeader: String?) {
        guard let accountID = profile.localAccountID,
              let record = account(id: accountID) else {
            throw WorkspaceIsolationError.missingBoundAccount
        }

        switch profile.format {
        case .chatgptLocalOAuth:
            let verifiedWorkspaceID = try WorkspaceIsolationGuard.validateChatGPTOutbound(
                boundWorkspaceID: profile.localWorkspaceID,
                activeWorkspaceID: record.selectedWorkspaceID,
                knownWorkspaces: record.workspaces
            )
            let token = try await refreshChatGPTTokenIfNeeded(
                accountID: accountID,
                workspaceID: verifiedWorkspaceID,
                force: false
            )
            return (token, verifiedWorkspaceID)

        case .githubCopilot:
            let copilotToken = try await validCopilotSessionToken(accountID: accountID)
            return (copilotToken, nil)

        default:
            if let apiKey = storedAPIKey(forAccountID: accountID) {
                return (apiKey, nil)
            }
            if record.kind == .googleGemini {
                let refreshed = try await refreshGoogleOAuthTokenIfNeeded(accountID: accountID)
                return (refreshed, nil)
            }
            if record.kind == .anthropicClaude {
                let refreshed = try await refreshAnthropicOAuthTokenIfNeeded(accountID: accountID)
                return (refreshed, nil)
            }
            let accessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
            if let token = KeychainVault.loadString(forKey: accessKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !token.isEmpty {
                return (token, nil)
            }
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Không tìm thấy token trong Keychain cho \(record.displayName). Vui lòng đăng nhập lại.",
                "No Keychain credentials found for {0}. Please sign in again.", values: ["\(record.displayName)"]))
        }
    }

    public func usesOAuthBearerToken(for profile: AIProviderProfile) -> Bool {
        guard let accountID = profile.localAccountID,
              let record = account(id: accountID) else { return false }
        switch record.kind {
        case .chatgptLocal, .githubCopilot:
            return true
        case .googleGemini, .anthropicClaude:
            return storedAPIKey(forAccountID: accountID) == nil
                && hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
        case .openRouterOAuth:
            return false
        }
    }

    private func refreshGoogleOAuthTokenIfNeeded(accountID: UUID) async throws -> String {
        guard let record = account(id: accountID), record.kind == .googleGemini else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let accessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        let existing = KeychainVault.loadString(forKey: accessKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing, !existing.isEmpty, !record.isTokenExpiringSoon(leewaySeconds: 120) {
            return existing
        }
        let refreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        guard let refreshToken = KeychainVault.loadString(forKey: refreshKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !refreshToken.isEmpty,
              let clientID = record.customOAuthClientID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clientID.isEmpty,
              let tokenURL = URL(string: "https://oauth2.googleapis.com/token") else {
            if let existing, !existing.isEmpty { return existing }
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Phiên Google OAuth đã hết hạn. Vui lòng đăng nhập lại.",
                "Google OAuth session expired. Please sign in again."
            ))
        }

        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = formEncodedBody([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", clientID)
        ])
        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !newAccess.isEmpty else {
            let detail = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.refreshFailed("Google OAuth refresh (HTTP \(status)): \(detail)")
        }
        let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600
        guard var latest = account(id: accountID), latest.kind == .googleGemini else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        KeychainVault.saveString(newAccess, forKey: accessKey)
        latest.tokenExpiresAt = Date().addingTimeInterval(expiresIn)
        latest.lastRefreshedAt = Date()
        upsertAccount(latest)
        return newAccess
    }

    private func refreshAnthropicOAuthTokenIfNeeded(accountID: UUID) async throws -> String {
        guard let record = account(id: accountID), record.kind == .anthropicClaude else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let accessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        let existing = KeychainVault.loadString(forKey: accessKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing, !existing.isEmpty, !record.isTokenExpiringSoon(leewaySeconds: 120) {
            return existing
        }
        let refreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        guard let refreshToken = KeychainVault.loadString(forKey: refreshKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !refreshToken.isEmpty,
              let tokenURL = URL(string: "https://console.anthropic.com/v1/oauth/token") else {
            if let existing, !existing.isEmpty { return existing }
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Phiên Anthropic Claude OAuth đã hết hạn. Vui lòng đăng nhập lại.",
                "Anthropic Claude OAuth session expired. Please sign in again."
            ))
        }

        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": LocalOAuthEndpoints.anthropicOAuthClientID
        ])

        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !newAccess.isEmpty else {
            let detail = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.refreshFailed("Anthropic OAuth refresh (HTTP \(status)): \(detail)")
        }

        let newRefresh = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600
        guard var latest = account(id: accountID), latest.kind == .anthropicClaude else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        KeychainVault.saveString(newAccess, forKey: accessKey)
        if let newRefresh, !newRefresh.isEmpty {
            KeychainVault.saveString(newRefresh, forKey: refreshKey)
        }
        latest.tokenExpiresAt = Date().addingTimeInterval(expiresIn)
        latest.lastRefreshedAt = Date()
        upsertAccount(latest)
        return newAccess
    }

    // MARK: - Device Flow Control & Sign Out

    public func cancelActiveDeviceFlow() {
        deviceFlowGeneration &+= 1
        resourcesBox.cancelDevicePollingTask()
        activeDeviceChallenge = nil
        statusMessage = nil
    }

    public func signOut(accountID: UUID) {
        if let record = account(id: accountID) {
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
            KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
            var workspaceIDs = Set(record.workspaces.map(\.id))
            if let selectedID = record.selectedWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !selectedID.isEmpty {
                workspaceIDs.insert(selectedID)
            }
            for wsID in workspaceIDs {
                KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: wsID))
                KeychainVault.delete(forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: wsID))
            }
        }
        accounts.removeAll { $0.id == accountID }
        persistAccounts()
        statusMessage = L10n.tr("Đã đăng xuất và xoá toàn bộ token khỏi Keychain.", "Signed out and purged all tokens from Keychain.")
    }
}
