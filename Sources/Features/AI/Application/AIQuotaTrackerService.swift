import Foundation
import Combine

/// Persisted per-account / per-workspace rolling token & rate-limit tracker (1h / 5h / 24h / 7d).
/// Combines live HTTP rate-limit headers (when returned by servers like OpenAI, ChatGPT/Codex,
/// Anthropic, OpenRouter, or Kilo) with local rolling usage accounting isolated per account & workspace.
@MainActor
public final class AIQuotaTrackerService: ObservableObject {
    public static let shared = AIQuotaTrackerService()

    @Published public private(set) var revision: Int = 0
    @Published public private(set) var lastUpdatedAt: Date? = nil

    private var payload: AIQuotaLedgerPayload = AIQuotaLedgerPayload()
    private let ioQueue = DispatchQueue(label: "com.dev.app3012.quota-ledger", qos: .utility)
    private let storageURL: URL
    private var saveWorkItem: DispatchWorkItem? = nil

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("3012AIAgent", isDirectory: true)
        self.storageURL = dir.appendingPathComponent("quota_ledger.json")
        loadFromDisk()
    }

    // MARK: - Recording

    public func recordUsage(
        accountKey: String,
        providerName: String,
        modelID: String,
        inputTokens: Int,
        outputTokens: Int,
        cachedInputTokens: Int = 0
    ) {
        let now = Date().timeIntervalSince1970
        let event = AIQuotaUsageEvent(
            timestamp: now,
            accountKey: accountKey,
            providerName: providerName,
            modelID: modelID,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cachedInputTokens: cachedInputTokens
        )
        AIQuotaAndUsageCore.record(event: event, into: &payload, now: now)
        revision &+= 1
        lastUpdatedAt = Date()
        scheduleSave()
    }

    /// Safe to invoke from any nonisolated networking Task after receiving an `HTTPURLResponse`.
    nonisolated public static func ingestHTTPResponseHeaders(
        _ allHeaderFields: [AnyHashable: Any],
        accountKey: String
    ) {
        var stringHeaders: [String: String] = [:]
        stringHeaders.reserveCapacity(allHeaderFields.count)
        for (rawKey, rawVal) in allHeaderFields {
            let key = String(describing: rawKey)
            let val = String(describing: rawVal)
            if !key.isEmpty && !val.isEmpty {
                stringHeaders[key] = val
            }
        }
        let now = Date().timeIntervalSince1970
        guard let snapshot = AIQuotaAndUsageCore.parseRateLimitHeaders(
            stringHeaders,
            accountKey: accountKey,
            now: now
        ) else {
            return
        }
        Task { @MainActor in
            let tracker = AIQuotaTrackerService.shared
            AIQuotaAndUsageCore.recordLiveHeaders(snapshot, into: &tracker.payload, now: now)
            tracker.revision &+= 1
            tracker.lastUpdatedAt = Date()
            tracker.scheduleSave()
        }
    }

    public func clearLedger() {
        payload = AIQuotaLedgerPayload()
        revision &+= 1
        lastUpdatedAt = Date()
        saveWorkItem?.cancel()
        let url = storageURL
        ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Queries

    public func accountKey(for profile: AIProviderProfile) -> String {
        if profile.format == .codexAccount {
            let host = (profile.codexHostKey ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let ws = (profile.codexWorkspaceID ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let hostPart = host.isEmpty ? profile.id.uuidString.lowercased() : host
            let wsPart = ws.isEmpty ? "default" : ws
            return "codex:\(hostPart):\(wsPart)"
        }
        return AIQuotaAndUsageCore.accountKey(
            profileID: profile.id,
            presetID: profile.presetID,
            localAccountID: profile.localAccountID,
            localWorkspaceID: profile.localWorkspaceID
        )
    }

    public func status(
        for profile: AIProviderProfile,
        localAccounts: [LocalAIAccountRecord] = []
    ) -> AIAccountQuotaStatus {
        let key = accountKey(for: profile)
        let matchedAccount = profile.localAccountID.flatMap { acctID in
            localAccounts.first(where: { $0.id == acctID })
        }
        let planLabel: String = {
            if let ws = matchedAccount?.workspaces.first(where: { $0.id == profile.localWorkspaceID }) {
                switch ws.classification {
                case .business: return "Business"
                case .edu: return "Edu"
                case .personal: return ws.planDisplayName
                }
            }
            if let plan = matchedAccount?.planLabel, !plan.isEmpty {
                return plan
            }
            let kindLower = profile.localWorkspaceKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if kindLower == WorkspaceClassification.business.rawValue { return "Business" }
            if kindLower == WorkspaceClassification.edu.rawValue { return "Edu" }
            return ""
        }()
        let policy = AIQuotaAndUsageCore.defaultPolicy(
            presetID: profile.presetID,
            providerName: profile.name,
            planLabel: planLabel,
            isLocalEndpoint: profile.isLocal
        )
        let displayName: String = {
            if let wsName = profile.localWorkspaceName, !wsName.isEmpty {
                return "\(profile.name) • \(wsName)"
            }
            return profile.name
        }()
        return AIQuotaAndUsageCore.summarize(
            accountKey: key,
            displayName: displayName,
            policy: policy,
            payload: payload,
            now: Date().timeIntervalSince1970
        )
    }

    public func status(for account: LocalAIAccountRecord) -> AIAccountQuotaStatus {
        let wsID = account.selectedWorkspaceID ?? account.activeWorkspace?.id
        let key = AIQuotaAndUsageCore.accountKey(
            profileID: account.id,
            presetID: account.kind.rawValue,
            localAccountID: account.id,
            localWorkspaceID: wsID
        )
        let planHint: String = {
            if let ws = account.activeWorkspace {
                switch ws.classification {
                case .business: return "Business"
                case .edu: return "Edu"
                case .personal: return ws.planDisplayName
                }
            }
            return account.planLabel
        }()
        let policy = AIQuotaAndUsageCore.defaultPolicy(
            presetID: account.kind.rawValue,
            providerName: account.kind.displayName,
            planLabel: planHint,
            isLocalEndpoint: false
        )
        let label: String = {
            if let ws = account.activeWorkspace {
                return "\(account.displayName.isEmpty ? account.kind.displayName : account.displayName) • \(ws.displayTitle)"
            }
            return account.displayName.isEmpty ? account.kind.displayName : account.displayName
        }()
        return AIQuotaAndUsageCore.summarize(
            accountKey: key,
            displayName: label,
            policy: policy,
            payload: payload,
            now: Date().timeIntervalSince1970
        )
    }

    public func allAccountStatuses(
        profiles: [AIProviderProfile],
        localAccounts: [LocalAIAccountRecord]
    ) -> [AIAccountQuotaStatus] {
        var result: [AIAccountQuotaStatus] = []
        var seenKeys: Set<String> = []
        for profile in profiles {
            let st = status(for: profile, localAccounts: localAccounts)
            if seenKeys.insert(st.accountKey).inserted {
                result.append(st)
            }
        }
        for account in localAccounts {
            let st = status(for: account)
            if seenKeys.insert(st.accountKey).inserted {
                result.append(st)
            }
        }
        return result
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode(AIQuotaLedgerPayload.self, from: data) else {
            return
        }
        var cleaned = decoded
        AIQuotaAndUsageCore.prune(payload: &cleaned, now: Date().timeIntervalSince1970)
        self.payload = cleaned
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let snapshot = self.payload
        let url = self.storageURL
        let item = DispatchWorkItem { [ioQueue] in
            ioQueue.async {
                do {
                    let dir = url.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    var dirResource = URLResourceValues()
                    dirResource.isExcludedFromBackup = true
                    var mutableDir = dir
                    try? mutableDir.setResourceValues(dirResource)
                    let data = try JSONEncoder().encode(snapshot)
                    try data.write(to: url, options: .atomic)
                } catch {
                    // Best-effort local quota persistence
                }
            }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }
}
