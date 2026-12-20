import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

extension LocalAIAuthService {
    // MARK: - ChatGPT Token Helpers & Workspace Isolation Switching

    struct OpenAITokenBundle {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresIn: TimeInterval?
    }

    func exchangeOpenAIAuthorizationCode(
        code: String,
        codeVerifier: String,
        redirectURI: String
    ) async throws -> OpenAITokenBundle {
        guard let tokenURL = URL(string: "https://auth.openai.com/oauth/token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        req.httpBody = formEncodedBody([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("client_id", LocalOAuthEndpoints.openAICodexClientID),
            ("code_verifier", codeVerifier)
        ])

        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String,
              !accessToken.isEmpty else {
            let msg = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.tokenExchangeFailed("HTTP \(status): \(msg)")
        }
        let refreshToken = json["refresh_token"] as? String
        let idToken = json["id_token"] as? String
        let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init)
        return OpenAITokenBundle(
            accessToken: accessToken,
            refreshToken: refreshToken,
            idToken: idToken,
            expiresIn: expiresIn
        )
    }

    private func fetchChatGPTWorkspaces(accessToken: String) async -> [LocalChatGPTWorkspace] {
        guard let url = URL(string: "https://chatgpt.com/backend-api/accounts/check/v4-2023-04-27") else {
            return []
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await performBoundedAuthData(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return []
            }
            return LocalChatGPTAccountsCheckParser.parse(data)
        } catch {
            return []
        }
    }

    func finalizeChatGPTTokens(
        accessToken: String,
        refreshToken: String?,
        idToken: String?,
        expiresIn: TimeInterval?,
        existingAccountID: UUID?,
        preferredWorkspaceID: String?
    ) async -> LocalAIAccountRecord {
        let idClaims = idToken.flatMap { LocalJWTClaims.decodeJWT($0) }
        let accessClaims = LocalJWTClaims.decodeJWT(accessToken)

        let email = idClaims?.email ?? accessClaims?.email ?? ""
        let name = idClaims?.name ?? accessClaims?.name ?? (email.isEmpty ? "ChatGPT Account" : email)
        let planRaw = idClaims?.chatGPTPlanType ?? accessClaims?.chatGPTPlanType ?? ""
        let jwtAccountID = idClaims?.chatGPTAccountID ?? accessClaims?.chatGPTAccountID
        let expiresAt = expiresIn.map { Date().addingTimeInterval($0) }
            ?? accessClaims?.expiresAt
            ?? idClaims?.expiresAt
            ?? Date().addingTimeInterval(3600)

        let fetchedWorkspaces = await fetchChatGPTWorkspaces(accessToken: accessToken)
        let jwtWorkspaces = LocalChatGPTAccountsCheckParser.merge(
            primary: idClaims?.organizations ?? [],
            fallback: accessClaims?.organizations ?? []
        )
        let freshWorkspaces = LocalChatGPTAccountsCheckParser.merge(
            primary: fetchedWorkspaces,
            fallback: jwtWorkspaces
        )

        let matchedExisting = existingAccountID.flatMap { account(id: $0) }
            ?? accounts.first(where: { $0.kind == .chatgptLocal && !email.isEmpty && $0.email.caseInsensitiveCompare(email) == .orderedSame })

        let mergedWorkspaces = LocalChatGPTAccountsCheckParser.merge(
            primary: freshWorkspaces,
            fallback: matchedExisting?.workspaces ?? []
        )

        let accountID = matchedExisting?.id ?? UUID()

        let resolvedWorkspaceID: String? = {
            if let pref = preferredWorkspaceID, mergedWorkspaces.contains(where: { $0.id == pref && !$0.isDeactivated }) {
                return pref
            }
            if let jwtID = jwtAccountID, mergedWorkspaces.contains(where: { $0.id == jwtID && !$0.isDeactivated }) {
                return jwtID
            }
            if let existingSel = matchedExisting?.selectedWorkspaceID,
               mergedWorkspaces.contains(where: { $0.id == existingSel && !$0.isDeactivated }) {
                return existingSel
            }
            return mergedWorkspaces.first(where: { !$0.isDeactivated })?.id ?? jwtAccountID
        }()

        let activeWS = mergedWorkspaces.first(where: { $0.id == resolvedWorkspaceID })
        let planLabel = activeWS?.displayTitle ?? (planRaw.isEmpty ? "ChatGPT" : "ChatGPT \(planRaw.capitalized)")

        // Save tokens strictly inside KeychainVault.
        // When re-authenticating a specific workspace (SSO) or signing into a non-Personal (Business/Edu) workspace
        // while account-level credentials already exist, write ONLY to workspace-scoped keys so shared Personal
        // account-level tokens are never overwritten.
        let acctAccessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        let acctRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        let cleanPreferredWorkspaceID = preferredWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPreferredWorkspace = (cleanPreferredWorkspaceID?.isEmpty == false)
        let hasExistingAccountCreds = hasNonEmptyKeychainValue(acctAccessKey) || hasNonEmptyKeychainValue(acctRefreshKey)
        let workspaceTargetID = (hasPreferredWorkspace ? cleanPreferredWorkspaceID : nil) ?? resolvedWorkspaceID
        let cleanWorkspaceTargetID = workspaceTargetID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isNonPersonalSignIn = (activeWS.map { $0.classification != .personal } ?? false)
            || (WorkspaceClassification.classify(planType: planRaw) != .personal)

        if (hasPreferredWorkspace || isNonPersonalSignIn) && hasExistingAccountCreds,
           let targetWS = cleanWorkspaceTargetID, !targetWS.isEmpty {
            KeychainVault.saveString(accessToken, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: targetWS))
            if let refreshToken, !refreshToken.isEmpty {
                KeychainVault.saveString(refreshToken, forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: targetWS))
            }
        } else if !(isNonPersonalSignIn && hasExistingAccountCreds && !(matchedExisting?.workspaces.isEmpty ?? true)) {
            KeychainVault.saveString(accessToken, forKey: acctAccessKey)
            if let resolvedWorkspaceID {
                KeychainVault.saveString(accessToken, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: resolvedWorkspaceID))
            }
            if let refreshToken, !refreshToken.isEmpty {
                KeychainVault.saveString(refreshToken, forKey: acctRefreshKey)
                if let resolvedWorkspaceID {
                    KeychainVault.saveString(refreshToken, forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: resolvedWorkspaceID))
                }
            }
        }

        let record = LocalAIAccountRecord(
            id: accountID,
            kind: .chatgptLocal,
            email: email,
            displayName: name,
            planLabel: planLabel,
            workspaces: mergedWorkspaces,
            selectedWorkspaceID: resolvedWorkspaceID,
            tokenExpiresAt: expiresAt,
            lastRefreshedAt: Date(),
            customOAuthClientID: nil
        )
        upsertAccount(record)
        return record
    }

    public func refreshChatGPTWorkspaces(accountID: UUID) async throws {
        guard let record = account(id: accountID), record.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let token = try await refreshChatGPTTokenIfNeeded(accountID: accountID, workspaceID: record.selectedWorkspaceID, force: false)
        let fetched = await fetchChatGPTWorkspaces(accessToken: token)
        guard var latest = account(id: accountID), latest.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        if !fetched.isEmpty {
            latest.workspaces = LocalChatGPTAccountsCheckParser.merge(primary: fetched, fallback: latest.workspaces)
            if latest.selectedWorkspaceID == nil || !latest.workspaces.contains(where: { $0.id == latest.selectedWorkspaceID }) {
                latest.selectedWorkspaceID = latest.workspaces.first(where: { !$0.isDeactivated })?.id
            }
            if let active = latest.activeWorkspace {
                latest.planLabel = active.displayTitle
            }
            latest.lastRefreshedAt = Date()
            upsertAccount(latest)
        }
    }

    @discardableResult
    public func switchChatGPTWorkspace(
        accountID: UUID,
        toWorkspaceID targetID: String
    ) throws -> (record: LocalAIAccountRecord, previousWorkspaceID: String?) {
        guard var record = account(id: accountID), record.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        guard let target = record.workspaces.first(where: { $0.id == targetID }) else {
            throw WorkspaceIsolationError.mismatch(expected: targetID, actual: record.selectedWorkspaceID ?? "(none)")
        }
        if target.isDeactivated {
            throw WorkspaceIsolationError.deactivatedWorkspace(target.displayTitle)
        }
        let previous = record.selectedWorkspaceID
        record.selectedWorkspaceID = target.id
        record.planLabel = target.displayTitle
        upsertAccount(record)
        return (record, previous)
    }

    @discardableResult
    public func reauthChatGPTWorkspaceSSO(accountID: UUID, workspaceID: String) async -> LocalAIAccountRecord? {
        await signInChatGPTLocal(workspaceHint: workspaceID, forceLogin: true, existingAccountID: accountID)
    }

    func refreshChatGPTTokenIfNeeded(
        accountID: UUID,
        workspaceID: String?,
        force: Bool
    ) async throws -> String {
        guard let record = account(id: accountID), record.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let cleanWorkspaceID = workspaceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveWorkspaceID = (cleanWorkspaceID?.isEmpty == false) ? cleanWorkspaceID : nil
        let targetWorkspace = effectiveWorkspaceID.flatMap { wsID in
            record.workspaces.first(where: { $0.id == wsID })
        }

        let wsAccessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: effectiveWorkspaceID)
        let acctAccessKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        let wsAccess = effectiveWorkspaceID != nil
            ? KeychainVault.loadString(forKey: wsAccessKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let acctAccess = KeychainVault.loadString(forKey: acctAccessKey)?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strict Personal <-> Business workspace token isolation:
        // Never fall back to account-level credentials for a Business/non-Personal workspace,
        // or when the account-level JWT `chatGPTAccountID` belongs to a different workspace.
        let acctJWTAccountID = acctAccess
            .flatMap { $0.isEmpty ? nil : LocalJWTClaims.decodeJWT($0)?.chatGPTAccountID }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let allowAccountFallback: Bool
        if let wsID = effectiveWorkspaceID {
            let isNonPersonalWorkspace: Bool
            if let targetWorkspace {
                isNonPersonalWorkspace = (targetWorkspace.classification != .personal)
            } else {
                isNonPersonalWorkspace = record.workspaces.contains(where: { $0.classification != .personal })
            }
            if isNonPersonalWorkspace {
                allowAccountFallback = false
            } else if let acctJWTAccountID, !acctJWTAccountID.isEmpty {
                allowAccountFallback = (acctJWTAccountID == wsID)
            } else {
                allowAccountFallback = record.workspaces.count <= 1
            }
        } else {
            allowAccountFallback = true
        }

        let workspaceReauthError: () -> LocalOAuthError = {
            let title = targetWorkspace?.displayTitle ?? effectiveWorkspaceID ?? "Workspace"
            return LocalOAuthError.refreshFailed(L10n.tr(
                "Workspace '\(title)' yêu cầu đăng nhập SSO riêng để giữ cách ly token (không dùng lại token tài khoản Personal). Hãy bấm 'Đăng nhập lại Workspace (SSO)' trong Cấu hình AI.",
                "Workspace '{0}' requires dedicated SSO sign-in to preserve token isolation (account-level Personal tokens cannot be reused). Please tap 'Re-authenticate Workspace (SSO)' in AI Settings.", values: ["\(title)"]))
        }

        let existingAccess = (wsAccess?.isEmpty == false ? wsAccess : nil)
            ?? (allowAccountFallback && acctAccess?.isEmpty == false ? acctAccess : nil)

        if !force, let token = existingAccess, !token.isEmpty {
            let now = Date()
            let isExpiringSoon: Bool
            if let jwtExpiresAt = LocalJWTClaims.decodeJWT(token)?.expiresAt {
                isExpiringSoon = now.addingTimeInterval(120) >= jwtExpiresAt
            } else {
                isExpiringSoon = record.isTokenExpiringSoon(now: now, leewaySeconds: 120)
            }
            if !isExpiringSoon {
                return token
            }
        }

        let wsRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: effectiveWorkspaceID)
        let acctRefreshKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        let wsRefresh = effectiveWorkspaceID != nil
            ? KeychainVault.loadString(forKey: wsRefreshKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let acctRefresh = allowAccountFallback
            ? KeychainVault.loadString(forKey: acctRefreshKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let usedWorkspaceRefresh = (wsRefresh?.isEmpty == false)
        guard let refreshToken = (usedWorkspaceRefresh ? wsRefresh : acctRefresh),
              !refreshToken.isEmpty else {
            if !force, let token = existingAccess, !token.isEmpty {
                let isAlreadyExpired = LocalJWTClaims.decodeJWT(token)?.expiresAt.map { Date() >= $0 } ?? false
                if !isAlreadyExpired {
                    return token
                }
            }
            if effectiveWorkspaceID != nil && !allowAccountFallback {
                throw workspaceReauthError()
            }
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Phiên ChatGPT đã hết hạn. Vui lòng đăng nhập lại trong Cấu hình AI.",
                "ChatGPT session expired. Please sign in again in AI Settings."
            ))
        }

        guard let tokenURL = URL(string: "https://auth.openai.com/oauth/token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        req.httpBody = formEncodedBody([
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", LocalOAuthEndpoints.openAICodexClientID)
        ])

        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = json["access_token"] as? String,
              !newAccess.isEmpty else {
            let detail = AIProviderClient.extractErrorMessage(data)
            throw LocalOAuthError.refreshFailed("HTTP \(status): \(detail)")
        }

        let newRefresh = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expiresIn = (json["expires_in"] as? Double) ?? (json["expires_in"] as? Int).map(Double.init) ?? 3600

        guard var latest = account(id: accountID), latest.kind == .chatgptLocal else {
            throw WorkspaceIsolationError.missingBoundAccount
        }

        if usedWorkspaceRefresh && effectiveWorkspaceID != nil {
            KeychainVault.saveString(newAccess, forKey: wsAccessKey)
            if let newRefresh, !newRefresh.isEmpty {
                KeychainVault.saveString(newRefresh, forKey: wsRefreshKey)
            }
        } else {
            // Never copy account-level refreshed tokens into workspace-scoped keys.
            KeychainVault.saveString(newAccess, forKey: acctAccessKey)
            if let newRefresh, !newRefresh.isEmpty {
                KeychainVault.saveString(newRefresh, forKey: acctRefreshKey)
            }
            if let wsID = effectiveWorkspaceID,
               let refreshedJWTAccountID = LocalJWTClaims.decodeJWT(newAccess)?.chatGPTAccountID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !refreshedJWTAccountID.isEmpty,
               refreshedJWTAccountID != wsID {
                throw workspaceReauthError()
            }
        }

        if !usedWorkspaceRefresh || latest.selectedWorkspaceID == effectiveWorkspaceID {
            latest.tokenExpiresAt = LocalJWTClaims.decodeJWT(newAccess)?.expiresAt ?? Date().addingTimeInterval(expiresIn)
        }
        latest.lastRefreshedAt = Date()
        upsertAccount(latest)
        return newAccess
    }
}
