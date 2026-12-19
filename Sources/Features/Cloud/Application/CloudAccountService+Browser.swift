import Foundation
import CryptoKit
import AuthenticationServices

@MainActor
extension CloudAccountService {
    private static let pendingKey = "3012.auth.browser.v1"
    private static let leaseKey = "3012.auth.offline.v1"

    private func store<T: Codable>(_ value: T, key: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let encoded = data.base64EncodedString()
        KeychainVault.saveString(encoded, forKey: key)
        return KeychainVault.loadString(forKey: key) == encoded
    }

    private func read<T: Codable>(_ key: String) -> T? {
        guard let raw = KeychainVault.loadString(forKey: key),
              let data = Data(base64Encoded: raw) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func fingerprint(_ token: String) -> String {
        Data(SHA256.hash(data: Data(token.utf8))).base64EncodedString()
    }

    func invalidateLease() {
        workspaceLease = nil
        quotaCurrent = false
        accountOffline = false
        KeychainVault.delete(forKey: Self.leaseKey)
        KeychainVault.delete(forKey: Self.pendingKey)
    }

    func confirmLease(userID: String, token: String) {
        guard CloudAccountCore.isSameCloudOrigin(currentBaseURL, CloudBootstrapCore.defaultBaseURL),
              !userID.isEmpty, sessionToken == token else { return }
        let lease = WorkspaceLease(userID: userID, fingerprint: fingerprint(token), checkedAt: Date())
        _ = store(lease, key: Self.leaseKey)
        accountOffline = false
        workspaceLease = lease
    }

    func restoreOfflineLease(token: String) {
        guard let lease: WorkspaceLease = read(Self.leaseKey),
              CloudAccountCore.isSameCloudOrigin(currentBaseURL, CloudBootstrapCore.defaultBaseURL),
              let id = user?.id, !token.isEmpty, sessionToken == token,
              lease.allows(user: id, tokenID: fingerprint(token), now: Date()) else {
            workspaceLease = nil
            return
        }
        quotaCurrent = false
        accountOffline = true
        workspaceLease = lease
    }

    func beginBrowserLogin(register: Bool) async {
        guard !isAuthenticating, !isSigningOut, !isLoading, sessionToken.isEmpty else { return }
        isAuthenticating = true
        errorMessage = nil
        defer {
            isAuthenticating = false
            KeychainVault.delete(forKey: Self.pendingKey)
        }
        do {
            let pkce = PKCEPair.generate()
            let origin = CloudBootstrapCore.defaultBaseURL
            guard CloudAccountCore.isSameCloudOrigin(currentBaseURL, origin),
                  let url = CloudAccountCore.endpointURL(baseURL: origin, path: "/v1/auth/ios/start")
            else { throw URLError(.badURL) }
            let result = try await performCloudRequest(url: url, method: "POST", bearerToken: nil,
                jsonBody: ["code_challenge": pkce.challenge, "state": pkce.state, "method": "S256"])
            guard result.statusCode == 200,
                  let body = try? JSONDecoder().decode([String:String].self, from: result.data),
                  let tx = body["tx"], tx.count == 48,
                  tx.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }),
                  let web = CloudAccountCore.webPortalURL(path: "/connect/ios?tx=" + tx + (register ? "&mode=register" : "")),
                  store(CloudBrowserAttempt(verifier: pkce.verifier, state: pkce.state, created: Date()), key: Self.pendingKey)
            else {
                errorMessage = CloudAccountCore.parseErrorMessage(result.data) ?? L10n.tr("Không thể tạo phiên. Thử lại.", "Could not start sign-in. Try again.")
                return
            }
            let callback = try await runWebAuthSession(startURL: web)
            await consumeBrowserCallback(callback)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            errorMessage = nil
        } catch {
            errorMessage = L10n.tr("Không thể kết nối. Hãy thử lại.", "Could not connect. Please retry.")
        }
    }

    func resumeBrowserLogin(_ url: URL) async {
        guard !isAuthenticating, !isSigningOut, sessionToken.isEmpty else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        await consumeBrowserCallback(url)
    }

    private func consumeBrowserCallback(_ url: URL) async {
        guard let pending: CloudBrowserAttempt = read(Self.pendingKey),
              let code = pending.code(from: url, now: Date()),
              CloudAccountCore.isSameCloudOrigin(currentBaseURL, CloudBootstrapCore.defaultBaseURL)
        else {
            errorMessage = L10n.tr("Liên kết không hợp lệ hoặc đã hết hạn.", "Invalid or expired link.")
            return
        }
        KeychainVault.delete(forKey: Self.pendingKey)
        _ = await exchangePKCECode(code: code, verifier: pending.verifier, expectedOrigin: CloudBootstrapCore.defaultBaseURL)
    }
}
