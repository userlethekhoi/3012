import AuthenticationServices
import Combine
import Darwin
import Foundation
import Network
import UIKit

// MARK: - Unified On-Device Local AI Account Service

@MainActor
public final class LocalAIAuthService: ObservableObject {
    private static let accountsStorageKey = "3012.localAIAuth.accounts.v1"
    private static let googleClientIDStorageKey = "3012.localAIAuth.googleClientID.v1"

    @Published public internal(set) var accounts: [LocalAIAccountRecord] = []
    @Published public internal(set) var activeDeviceChallenge: LocalDeviceAuthChallenge? = nil
    @Published public internal(set) var isAuthenticating: Bool = false
    @Published public var statusMessage: String? = nil
    @Published public var errorMessage: String? = nil
    @Published public var googleCustomClientID: String {
        didSet {
            UserDefaults.standard.set(googleCustomClientID, forKey: Self.googleClientIDStorageKey)
        }
    }

    /// Invoked whenever an async device flow or interactive login finishes so `AIAgentService`
    /// can automatically bind/activate the newly signed-in account.
    public var onAccountAuthenticated: ((LocalAIAccountRecord) -> Void)?

    let anchor = WebAuthPresentationAnchor()
    var activeWebSession: ASWebAuthenticationSession?
    let resourcesBox = LocalAIAuthResourcesBox()
    var deviceFlowGeneration: UInt64 = 0

    private let httpSessionBox = LocalAIAuthSessionBox()
    private nonisolated var httpSession: URLSession { httpSessionBox.session() }

    nonisolated func performBoundedAuthData(
        for request: URLRequest,
        maxBytes: Int = 4 * 1024 * 1024
    ) async throws -> (Data, URLResponse) {
        let (session, delegate) = httpSessionBox.sessionAndDelegate()
        let (asyncBytes, response) = try await session.bytes(for: request)
        let task = asyncBytes.task
        delegate.registerTask(task)
        defer { delegate.clearTaskState(for: task) }
        if let finalURL = response.url,
           !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(finalURL.absoluteString) {
            task.cancel()
            throw LocalOAuthError.tokenExchangeFailed("Blocked redirect to untrusted or non-public URL.")
        }
        if response.expectedContentLength > Int64(maxBytes) {
            task.cancel()
            throw LocalOAuthError.tokenExchangeFailed("OAuth response exceeds \(maxBytes / (1024 * 1024)) MiB limit.")
        }
        var data = Data()
        if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxBytes) {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in asyncBytes {
            try Task.checkCancellation()
            if data.count >= maxBytes {
                task.cancel()
                throw LocalOAuthError.tokenExchangeFailed("OAuth response exceeds \(maxBytes / (1024 * 1024)) MiB limit.")
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        let metricsVerified = await delegate.waitForMetricsIfNeeded(for: task)
        try Task.checkCancellation()
        if !metricsVerified || delegate.didConnectToBlockedPeerIP(for: task) {
            throw LocalOAuthError.tokenExchangeFailed("Blocked connection to disallowed or unverified peer IP address.")
        }
        return (data, response)
    }

    public init() {
        self.googleCustomClientID = UserDefaults.standard.string(forKey: Self.googleClientIDStorageKey) ?? ""
        loadAccounts()
    }

    deinit {
        resourcesBox.tearDown()
        httpSessionBox.invalidateAndCancel()
    }

    // MARK: - Account Lookup & Persistence (Metadata Only — ZERO Secrets in UserDefaults)

    public func account(id: UUID) -> LocalAIAccountRecord? {
        accounts.first(where: { $0.id == id })
    }

    public func hasCredentials(for profile: AIProviderProfile) -> Bool {
        guard let accountID = profile.localAccountID,
              let record = account(id: accountID) else {
            return false
        }
        switch record.kind {
        case .chatgptLocal:
            let wsKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: profile.localWorkspaceID)
            let acctKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
            let wsRefresh = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: profile.localWorkspaceID)
            let acctRefresh = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
            return hasNonEmptyKeychainValue(wsKey)
                || hasNonEmptyKeychainValue(acctKey)
                || hasNonEmptyKeychainValue(wsRefresh)
                || hasNonEmptyKeychainValue(acctRefresh)
        case .githubCopilot:
            let ghKey = WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil)
            let sessionKey = WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil)
            return hasNonEmptyKeychainValue(ghKey) || hasNonEmptyKeychainValue(sessionKey)
        case .openRouterOAuth:
            return hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
        case .googleGemini, .anthropicClaude:
            return hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))
                || hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainAccessTokenKey(accountID: accountID, workspaceID: nil))
                || hasNonEmptyKeychainValue(WorkspaceIsolationGuard.keychainRefreshTokenKey(accountID: accountID, workspaceID: nil))
        }
    }

    public func storedAPIKey(forAccountID accountID: UUID) -> String? {
        let raw = KeychainVault.loadString(forKey: WorkspaceIsolationGuard.keychainAPIKey(accountID: accountID))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    func hasNonEmptyKeychainValue(_ key: String) -> Bool {
        guard let raw = KeychainVault.loadString(forKey: key) else { return false }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func loadAccounts() {
        if let data = UserDefaults.standard.data(forKey: Self.accountsStorageKey),
           let decoded = try? JSONDecoder().decode([LocalAIAccountRecord].self, from: data) {
            accounts = decoded
        }
    }

    func persistAccounts() {
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: Self.accountsStorageKey)
        }
    }

    func upsertAccount(_ record: LocalAIAccountRecord) {
        if let idx = accounts.firstIndex(where: { $0.id == record.id }) {
            accounts[idx] = record
        } else {
            accounts.insert(record, at: 0)
        }
        persistAccounts()
    }
}
