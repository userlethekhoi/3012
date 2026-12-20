import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

extension LocalAIAuthService {
    // MARK: - Flow 3: GitHub Copilot (On-Device OAuth Device Flow)

    public func startGitHubCopilotDeviceFlow() {
        cancelActiveDeviceFlow()
        deviceFlowGeneration &+= 1
        let gen = deviceFlowGeneration
        errorMessage = nil
        statusMessage = L10n.tr("Đang xin mã đăng nhập GitHub Copilot...", "Requesting GitHub Copilot device code...")

        let pollingTask = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            do {
                guard let codeURL = URL(string: "https://github.com/login/device/code") else {
                    throw LocalOAuthError.invalidCallbackURL
                }
                var req = URLRequest(url: codeURL)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
                req.httpBody = self.formEncodedBody([
                    ("client_id", LocalOAuthEndpoints.githubCopilotClientID),
                    ("scope", "read:user")
                ])

                let (data, response) = try await self.performBoundedAuthData(for: req)
                guard !Task.isCancelled, self.deviceFlowGeneration == gen else { return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let deviceCode = json["device_code"] as? String,
                      let userCode = json["user_code"] as? String,
                      !deviceCode.isEmpty, !userCode.isEmpty else {
                    let msg = AIProviderClient.extractErrorMessage(data)
                    throw LocalOAuthError.tokenExchangeFailed("GitHub Device Flow (HTTP \(status)): \(msg)")
                }

                let rawURI = (json["verification_uri"] as? String) ?? "https://github.com/login/device"
                guard let verificationURL = LocalOAuthEndpoints.trustedVerificationURL(
                    rawURI,
                    allowedHosts: ["github.com"],
                    requiredPathPrefix: "/"
                ) else {
                    throw LocalOAuthError.tokenExchangeFailed("GitHub verification URL không hợp lệ.")
                }

                let expiresIn = (json["expires_in"] as? Int) ?? 900
                let interval = max(5, min((json["interval"] as? Int) ?? 5, 20))
                let expiresAt = Date().addingTimeInterval(TimeInterval(expiresIn))

                self.activeDeviceChallenge = LocalDeviceAuthChallenge(
                    kind: .githubCopilot,
                    userCode: userCode,
                    verificationURL: verificationURL,
                    expiresAt: expiresAt,
                    pollIntervalSeconds: interval
                )
                self.statusMessage = L10n.tr(
                    "Nhập mã trên GitHub rồi quay lại 3012 để kích hoạt Copilot.",
                    "Enter the code on GitHub and return to 3012 to activate Copilot."
                )

                try await self.pollGitHubCopilotDeviceFlow(
                    deviceCode: deviceCode,
                    intervalSeconds: interval,
                    expiresAt: expiresAt,
                    generation: gen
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

    private func pollGitHubCopilotDeviceFlow(
        deviceCode: String,
        intervalSeconds: Int,
        expiresAt: Date,
        generation: UInt64
    ) async throws {
        guard let tokenURL = URL(string: "https://github.com/login/oauth/access_token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var currentInterval = intervalSeconds

        while Date() < expiresAt {
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }
            try await Task.sleep(nanoseconds: UInt64(currentInterval) * 1_000_000_000)
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }

            var req = URLRequest(url: tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
            req.httpBody = formEncodedBody([
                ("client_id", LocalOAuthEndpoints.githubCopilotClientID),
                ("device_code", deviceCode),
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
            ])

            let (data, _) = try await performBoundedAuthData(for: req)
            try Task.checkCancellation()
            guard deviceFlowGeneration == generation else { return }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            if let ghToken = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !ghToken.isEmpty {
                statusMessage = L10n.tr("Đang xác minh gói GitHub Copilot...", "Verifying GitHub Copilot subscription...")
                let userInfo = await fetchGitHubUserProfile(ghToken: ghToken)
                let copilotSession = try await exchangeGitHubTokenForCopilotSession(ghToken: ghToken)

                let existing = accounts.first(where: {
                    $0.kind == .githubCopilot
                        && !userInfo.login.isEmpty
                        && $0.displayName.caseInsensitiveCompare(userInfo.login) == .orderedSame
                })
                let accountID = existing?.id ?? UUID()

                KeychainVault.saveString(ghToken, forKey: WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
                KeychainVault.saveString(copilotSession.token, forKey: WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))

                let record = LocalAIAccountRecord(
                    id: accountID,
                    kind: .githubCopilot,
                    email: userInfo.email,
                    displayName: userInfo.login.isEmpty ? "GitHub Copilot" : userInfo.login,
                    planLabel: copilotSession.planLabel,
                    workspaces: [],
                    selectedWorkspaceID: nil,
                    tokenExpiresAt: copilotSession.expiresAt,
                    lastRefreshedAt: Date(),
                    customOAuthClientID: nil
                )
                upsertAccount(record)
                activeDeviceChallenge = nil
                statusMessage = L10n.tr("Đã kết nối GitHub Copilot (\(record.planLabel)).", "Connected GitHub Copilot ({0}).", values: ["\(record.planLabel)"])
                onAccountAuthenticated?(record)
                return
            }

            if let err = json["error"] as? String {
                switch err {
                case "authorization_pending":
                    continue
                case "slow_down":
                    currentInterval = min(currentInterval + 5, 30)
                    continue
                case "expired_token":
                    throw LocalOAuthError.tokenExchangeFailed(L10n.tr("Mã GitHub đã hết hạn.", "GitHub device code expired."))
                case "access_denied":
                    throw LocalOAuthError.cancelled
                default:
                    let desc = (json["error_description"] as? String) ?? err
                    throw LocalOAuthError.tokenExchangeFailed(desc)
                }
            }
        }

        throw LocalOAuthError.tokenExchangeFailed(L10n.tr("Mã GitHub đã hết hạn.", "GitHub device code expired."))
    }

    private func fetchGitHubUserProfile(ghToken: String) async -> (login: String, email: String) {
        guard let url = URL(string: "https://api.github.com/user") else { return ("", "") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(ghToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await performBoundedAuthData(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ("", "")
            }
            let login = (json["login"] as? String) ?? ""
            let email = (json["email"] as? String) ?? ""
            return (login, email)
        } catch {
            return ("", "")
        }
    }

    private struct CopilotSessionBundle {
        let token: String
        let expiresAt: Date
        let planLabel: String
    }

    private func exchangeGitHubTokenForCopilotSession(ghToken: String) async throws -> CopilotSessionBundle {
        guard let url = URL(string: "https://api.github.com/copilot_internal/v2/token") else {
            throw LocalOAuthError.invalidCallbackURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("token \(ghToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("3012/8.0", forHTTPHeaderField: "Editor-Version")
        req.setValue("3012-copilot/1.0", forHTTPHeaderField: "Editor-Plugin-Version")
        req.setValue("3012-Mobile-IDE/8.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await performBoundedAuthData(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionToken = (json["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sessionToken.isEmpty else {
            let msg = AIProviderClient.extractErrorMessage(data)
            if status == 401 || status == 403 || status == 404 {
                throw LocalOAuthError.tokenExchangeFailed(L10n.tr(
                    "Tài khoản GitHub này chưa kích hoạt GitHub Copilot Free/Pro/Business (HTTP \(status)): \(msg)",
                    "This GitHub account does not have GitHub Copilot Free/Pro/Business enabled (HTTP {0}): {1}", values: ["\(status)", "\(msg)"]))
            }
            throw LocalOAuthError.tokenExchangeFailed("Copilot token (HTTP \(status)): \(msg)")
        }

        let expiresAt: Date = {
            if let ts = json["expires_at"] as? Double, ts > 0 {
                return Date(timeIntervalSince1970: ts)
            }
            if let ts = json["expires_at"] as? Int, ts > 0 {
                return Date(timeIntervalSince1970: Double(ts))
            }
            return Date().addingTimeInterval(25 * 60)
        }()
        let skuRaw = (json["sku"] as? String)?.lowercased() ?? ""
        let planLabel: String = {
            if skuRaw.contains("enterprise") { return "Copilot Enterprise" }
            if skuRaw.contains("business") { return "Copilot Business" }
            if skuRaw.contains("pro") || skuRaw.contains("yearly") || skuRaw.contains("monthly") { return "Copilot Pro" }
            if skuRaw.contains("free") { return "Copilot Free" }
            return skuRaw.isEmpty ? "GitHub Copilot" : "Copilot (\(skuRaw))"
        }()
        return CopilotSessionBundle(token: sessionToken, expiresAt: expiresAt, planLabel: planLabel)
    }

    func validCopilotSessionToken(accountID: UUID) async throws -> String {
        guard let record = account(id: accountID), record.kind == .githubCopilot else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        let sessionKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
        if let existing = KeychainVault.loadString(forKey: sessionKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty,
           !record.isTokenExpiringSoon(leewaySeconds: 120) {
            return existing
        }

        let ghKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
        guard let ghToken = KeychainVault.loadString(forKey: ghKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ghToken.isEmpty else {
            throw LocalOAuthError.refreshFailed(L10n.tr(
                "Phiên GitHub Copilot đã hết hạn. Vui lòng đăng nhập lại.",
                "GitHub Copilot session expired. Please sign in again."
            ))
        }

        let refreshed = try await exchangeGitHubTokenForCopilotSession(ghToken: ghToken)
        guard var latest = account(id: accountID), latest.kind == .githubCopilot else {
            throw WorkspaceIsolationError.missingBoundAccount
        }
        KeychainVault.saveString(refreshed.token, forKey: sessionKey)
        latest.tokenExpiresAt = refreshed.expiresAt
        latest.planLabel = refreshed.planLabel
        latest.lastRefreshedAt = Date()
        upsertAccount(latest)
        return refreshed.token
    }
}
