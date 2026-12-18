import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Generic, user-configurable AI agent: any number of provider profiles, live model discovery
/// (always tracks the provider's newest model), realtime streaming, online + offline backends.
@MainActor
public final class AIAgentService: ObservableObject {
    public let localAuth = LocalAIAuthService()
    let codexAccount = CodexAccountService()
    /// Decoupled streaming token state (intentionally NOT `@Published` to avoid redrawing the editor per token).
    public let streamState = AIAgentStreamState()
    static let profilesKey = "3012.ai.profiles.v2"
    static let activeProfileKey = "3012.ai.activeProfileID"
    private static let customSkillsKey = "3012.ai.customSkills.v1"
    private static let autoFallbackKey = "3012.ai.enableAutoFallback.v1"
    private static let activeChatModeKey = "3012.ai.activeChatMode.v1"
    private static let reasoningEffortKey = "3012.ai.reasoningEffort.v1"
    private static let customUserInstructionsKey = "3012.ai.customUserInstructions.v1"
    private static let enableSmartRoutingKey = "3012.ai.enableSmartRouting.v1"
    private static let fastRouteProfileKey = "3012.ai.fastRouteProfileID.v1"
    private static let strongRouteProfileKey = "3012.ai.strongRouteProfileID.v1"
    static let freeLLMDirectoryCacheKey = "3012.ai.freeLLMDirectory.cache.v1"
    static let freeLLMDirectoryFetchedAtKey = "3012.ai.freeLLMDirectory.fetchedAt.v1"
    public static let tokenUsageStorageKey = "3012.ai.tokenUsageRecords.v1"
    public static let tokenUsageRecordedNotification = Notification.Name("3012.ai.tokenUsageRecorded")
    /// How often the model catalogue is re-fetched to pick up newly released models.
    static let modelRefreshInterval: TimeInterval = 6 * 3600
    /// How often the remote `nejib1/Free-LLM` daily directory is refreshed.
    static let freeLLMDirectoryRefreshInterval: TimeInterval = 12 * 3600
    /// How often the 3012 Cloud bootstrap (remote AI catalog + app updates) is polled automatically.
    static let cloudBootstrapRefreshInterval: TimeInterval = 4 * 3600

    @Published public internal(set) var profiles: [AIProviderProfile] = []
    @Published public var activeProfileID: UUID? {
        didSet { UserDefaults.standard.set(activeProfileID?.uuidString, forKey: Self.activeProfileKey) }
    }
    @Published public var enableAutoFallback: Bool = true {
        didSet { UserDefaults.standard.set(enableAutoFallback, forKey: Self.autoFallbackKey) }
    }
    @Published public var activeChatMode: AgentChatMode = .agent {
        didSet { UserDefaults.standard.set(activeChatMode.rawValue, forKey: Self.activeChatModeKey) }
    }
    @Published public var reasoningEffort: AIReasoningEffort = .balanced {
        didSet { UserDefaults.standard.set(reasoningEffort.rawValue, forKey: Self.reasoningEffortKey) }
    }
    @Published public var customUserInstructions: String = "" {
        didSet { UserDefaults.standard.set(customUserInstructions, forKey: Self.customUserInstructionsKey) }
    }
    @Published public var enableSmartRouting: Bool = false {
        didSet { UserDefaults.standard.set(enableSmartRouting, forKey: Self.enableSmartRoutingKey) }
    }
    @Published public var fastRouteProfileID: UUID? = nil {
        didSet { UserDefaults.standard.set(fastRouteProfileID?.uuidString, forKey: Self.fastRouteProfileKey) }
    }
    @Published public var strongRouteProfileID: UUID? = nil {
        didSet { UserDefaults.standard.set(strongRouteProfileID?.uuidString, forKey: Self.strongRouteProfileKey) }
    }
    @Published public var queuedPrompts: [QueuedAgentPrompt] = []
    @Published public var lastCompactionSummary: String? = nil
    @Published public private(set) var customSkills: [AgentSkill] = []
    @Published public internal(set) var sessions: [AIChatSession] = []
    @Published public var activeSessionID: UUID?
    @Published public var messages: [AIChatMessage] = [] {
        didSet { scheduleSessionSync() }
    }
    @Published public internal(set) var isThinking: Bool = false
    @Published public internal(set) var refreshingProfileIDs: Set<UUID> = []
    @Published public var lastRefreshMessage: [UUID: String] = [:]
    @Published public internal(set) var freeLLMDirectory: [FreeLLMProviderEntry] = FreeLLMDirectoryCore.builtInKeylessProviders
    @Published public internal(set) var freeLLMUpdatedAt: String = ""
    @Published public internal(set) var isRefreshingFreeLLMDirectory: Bool = false
    @Published public internal(set) var freeLLMDirectoryError: String? = nil
    @Published public internal(set) var cloudAppUpdate: CloudAppUpdateInfo? = nil
    @Published public internal(set) var cloudUpdateRequired: Bool = false
    @Published public internal(set) var cloudAnnouncement: CloudAnnouncement? = nil
    @Published public internal(set) var cloudFeatureFlags: [String: String] = [:]
    @Published public internal(set) var isCheckingCloudBootstrap: Bool = false
    @Published public internal(set) var cloudBootstrapSourceLabel: String = ""
    @Published public internal(set) var cloudBootstrapStatusMessage: String? = nil
    @Published public internal(set) var cloudBootstrapBaseURL: String = CloudBootstrapCore.defaultBaseURL
    var cachedCloudBootstrapSnapshot: CloudBootstrapSnapshot? = nil
    @Published public var quotaFallbackRecommendation: AIQuotaFallbackRecommendation? = nil
    /// Bumped while streaming so the chat view can keep scrolled to the bottom.
    @Published public internal(set) var streamRevision: Int = 0

    var sessionDraftTexts: [UUID: String] = [:]
    var sessionDraftImages: [UUID: [AIAttachmentImage]] = [:]
    var generationTask: Task<Void, Never>?
    var activeGenerationID = UUID()
    var isLoadingSession = false
    public internal(set) var currentProjectPath: String?

    nonisolated static func canonicalizeProjectPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var normalized = WorkspaceManager.canonicalPath(URL(fileURLWithPath: trimmed))
        if normalized.hasPrefix("/private/var/") || normalized.hasPrefix("/private/tmp/") {
            normalized = String(normalized.dropFirst("/private".count))
        }
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    func sessionMatchesCurrentProject(_ session: AIChatSession) -> Bool {
        guard let wsPath = session.workspacePath else { return true }
        guard let currentProjectPath else { return false }
        return Self.canonicalizeProjectPath(wsPath) == Self.canonicalizeProjectPath(currentProjectPath)
    }

    public func liveMessages(for session: AIChatSession) -> [AIChatMessage] {
        (session.id == activeSessionID) ? messages : session.messages
    }

    public func isSessionHistoryEligible(_ session: AIChatSession) -> Bool {
        let live = liveMessages(for: session)
        return ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: live.map(\.role.rawValue))
    }

    public var hasActiveUserMessages: Bool {
        ChatSessionHistoryCore.hasAtLeastOneUserMessage(roles: messages.map(\.role.rawValue))
    }

    public var canExportActiveSession: Bool {
        guard let activeID = activeSessionID,
              hasActiveUserMessages,
              sessions.contains(where: { $0.id == activeID }) else {
            return false
        }
        return true
    }

    public var projectSessions: [AIChatSession] {
        sessions
            .filter {
                sessionMatchesCurrentProject($0)
                    && isSessionCompatibleWithActiveBoundary($0)
                    && isSessionHistoryEligible($0)
            }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.updatedAt > rhs.updatedAt
            }
    }
    var sessionCheckpointTask: Task<Void, Never>?
    let sessionIOQueue = DispatchQueue(label: "com.dev.app3012.ai-history", qos: .utility)
    @Published public internal(set) var historySaveError: String?
    public var onTokenUsageRecorded: ((AIUsageRecord) -> Void)?

    public var allSkills: [AgentSkill] {
        AgentSkill.builtInSkills + customSkills
    }

    public init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.autoFallbackKey) != nil {
            self.enableAutoFallback = defaults.bool(forKey: Self.autoFallbackKey)
        } else {
            self.enableAutoFallback = true
        }
        if let rawMode = defaults.string(forKey: Self.activeChatModeKey),
           let parsedMode = AgentChatMode(rawValue: rawMode) {
            self.activeChatMode = parsedMode
        } else {
            self.activeChatMode = .agent
        }
        if let rawEffort = defaults.string(forKey: Self.reasoningEffortKey),
           let parsedEffort = AIReasoningEffort(rawValue: rawEffort) {
            self.reasoningEffort = parsedEffort
        } else {
            self.reasoningEffort = .balanced
        }
        self.customUserInstructions = defaults.string(forKey: Self.customUserInstructionsKey) ?? ""
        self.enableSmartRouting = defaults.bool(forKey: Self.enableSmartRoutingKey)
        if let rawFast = defaults.string(forKey: Self.fastRouteProfileKey) {
            self.fastRouteProfileID = UUID(uuidString: rawFast)
        }
        if let rawStrong = defaults.string(forKey: Self.strongRouteProfileKey) {
            self.strongRouteProfileID = UUID(uuidString: rawStrong)
        }
        loadProfiles()
        if profiles.isEmpty {
            let primaryID = ensureBuiltInFreeAIProfile(activate: false)
            _ = ensureBuiltInBackupAIHordeProfile(activate: false)
            activeProfileID = primaryID
        }
        self.cloudBootstrapBaseURL = CloudBootstrapCore.normalizedBaseURL(
            defaults.string(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
        )
        loadCachedFreeLLMDirectory()
        loadCachedCloudBootstrap()
        loadCustomSkills()
        loadSessions()
        localAuth.onAccountAuthenticated = { [weak self] record in
            guard let self else { return }
            Task { @MainActor [weak self] () -> Void in
                await self?.useLocalAccount(accountID: record.id, workspaceID: record.selectedWorkspaceID)
            }
        }
        CloudAccountService.shared.onAccountSynced = { [weak self] models, user, gatewayBase in
            self?.syncCloudAccountAIProfile(models: models, user: user, gatewayBaseURL: gatewayBase)
        }
        if CloudAccountService.shared.isSignedIn {
            syncCloudAccountAIProfile(
                models: CloudAccountService.shared.gatewayModels,
                user: CloudAccountService.shared.user,
                gatewayBaseURL: CloudAccountService.shared.aiGatewayBaseURL
            )
        }
    }

    // MARK: - Slash Skills
    public func addCustomSkill(slashCommand: String, title: String, instruction: String) {
        let cleanCmd = slashCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInst = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCmd.isEmpty, !cleanInst.isEmpty else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let skill = AgentSkill(
            slashCommand: cleanCmd,
            title: cleanTitle.isEmpty ? cleanCmd : cleanTitle,
            summary: String(cleanInst.prefix(64)),
            instruction: cleanInst,
            isBuiltIn: false
        )
        customSkills.removeAll { $0.slashCommand == skill.slashCommand }
        customSkills.append(skill)
        persistCustomSkills()
    }

    public func deleteCustomSkill(id: String) {
        customSkills.removeAll { $0.id == id }
        persistCustomSkills()
    }

    private func loadCustomSkills() {
        if let data = UserDefaults.standard.data(forKey: Self.customSkillsKey),
           let decoded = try? JSONDecoder().decode([AgentSkill].self, from: data) {
            customSkills = decoded
        }
    }

    private func persistCustomSkills() {
        if let data = try? JSONEncoder().encode(customSkills) {
            UserDefaults.standard.set(data, forKey: Self.customSkillsKey)
        }
    }
}
