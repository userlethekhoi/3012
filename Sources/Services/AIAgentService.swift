import Foundation
import Combine

public struct AgentSkill: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var slashCommand: String
    public var title: String
    public var summary: String
    public var instruction: String
    public let isBuiltIn: Bool

    public init(
        id: String = UUID().uuidString,
        slashCommand: String,
        title: String,
        summary: String,
        instruction: String,
        isBuiltIn: Bool = false
    ) {
        let normalized = slashCommand.hasPrefix("/") ? slashCommand : "/\(slashCommand)"
        self.id = id
        self.slashCommand = normalized.lowercased()
        self.title = title
        self.summary = summary
        self.instruction = instruction
        self.isBuiltIn = isBuiltIn
    }

    public static let builtInSkills: [AgentSkill] = [
        AgentSkill(
            id: "skill.fix",
            slashCommand: "/fix",
            title: "Fix Compile & Runtime Bugs",
            summary: "Tự chẩn đoán lỗi syntax/runtime từ console & @problems rồi vá sạch.",
            instruction: "Focus on finding and fixing all compiler errors, runtime crashes, edge cases, and warnings. Output complete fixed <file_edit> blocks.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.ui",
            slashCommand: "/ui",
            title: "Pro UI / Vision Clone",
            summary: "Thiết kế giao diện HTML/CSS/SwiftUI đẹp chuẩn từ mô tả hoặc ảnh.",
            instruction: "Act as a senior UI/UX engineer. Match layout, spacing, typography, dark/light contrast, responsive design, and visual polish accurately. If images are attached, inspect every visual element closely.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.refactor",
            slashCommand: "/refactor",
            title: "Clean Refactor",
            summary: "Tách hàm gọn gàng, bỏ trùng lặp, giữ nguyên hành vi.",
            instruction: "Refactor for readability, modularity, zero duplicated logic, and strong error handling while preserving existing public APIs and behavior.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.test",
            slashCommand: "/test",
            title: "Write Unit Tests & Edge Cases",
            summary: "Sinh test case kiểm thử đầy đủ cả happy-path & biên.",
            instruction: "Generate thorough, deterministic test cases covering boundary conditions, empty inputs, and error handling.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.explain",
            slashCommand: "/explain",
            title: "Deep Code Walkthrough",
            summary: "Giải thích luồng chạy, độ phức tạp và điểm nghẽn.",
            instruction: "Explain architecture, control flow, state transitions, complexity, and potential pitfalls clearly and concisely.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.security",
            slashCommand: "/security",
            title: "Security & Privacy Audit",
            summary: "Quét lỗ hổng XSS, injection, path traversal, rò rỉ token.",
            instruction: "Audit code thoroughly for injection, XSS, path traversal, insecure secrets, auth bypasses, and race conditions; provide hardened fixes.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.mermaid",
            slashCommand: "/mermaid",
            title: "Architecture Mermaid Diagram",
            summary: "Vẽ sơ đồ flowchart/sequence Mermaid cho code hiện tại.",
            instruction: "Produce clear, syntactically valid Mermaid diagrams (flowchart LR / sequenceDiagram) documenting the system or active file.",
            isBuiltIn: true
        ),
        AgentSkill(
            id: "skill.commit",
            slashCommand: "/commit",
            title: "Draft Git Commit Message",
            summary: "Tóm tắt các thay đổi @git thành commit message chuẩn.",
            instruction: "Review @git changes and produce a concise Conventional Commit message with a bulleted summary of key changes.",
            isBuiltIn: true
        )
    ]
}

public struct AgentProposedEdit: Identifiable, Codable, Equatable, Sendable {
    public enum DecisionState: String, Codable, Equatable, Sendable {
        case pending
        case applied
        case rejected
    }

    public let id: UUID
    public let relativePath: String
    public let previousContent: String?
    public let newContent: String
    public let diffPreviewLines: [String]
    public let addedCount: Int
    public let removedCount: Int
    public var state: DecisionState
    public let existedBeforeEdit: Bool
    public var workspacePath: String? = nil

    public init(relativePath: String, oldContent: String?, newContent: String) {
        self.id = UUID()
        self.relativePath = relativePath
        self.previousContent = oldContent
        self.newContent = newContent
        self.existedBeforeEdit = (oldContent != nil)
        let (lines, added, removed) = Self.computeOrderedDiff(oldText: oldContent ?? "", newText: newContent)
        self.diffPreviewLines = lines
        self.addedCount = added
        self.removedCount = removed
        self.state = .pending
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.relativePath = try container.decode(String.self, forKey: .relativePath)
        let prev = try container.decodeIfPresent(String.self, forKey: .previousContent)
        self.previousContent = prev
        self.newContent = try container.decode(String.self, forKey: .newContent)
        self.diffPreviewLines = try container.decode([String].self, forKey: .diffPreviewLines)
        self.addedCount = try container.decode(Int.self, forKey: .addedCount)
        self.removedCount = try container.decode(Int.self, forKey: .removedCount)
        self.state = try container.decode(DecisionState.self, forKey: .state)
        self.existedBeforeEdit = try container.decodeIfPresent(Bool.self, forKey: .existedBeforeEdit) ?? (prev != nil)
        self.workspacePath = try container.decodeIfPresent(String.self, forKey: .workspacePath)
    }

    private static func computeOrderedDiff(oldText: String, newText: String) -> ([String], Int, Int) {
        BoundedLineDiff.preview(oldText: oldText, newText: newText)
    }
}

public struct AIChatMessage: Identifiable, Codable, Equatable, Sendable {
    public enum Role: String, Codable, Equatable, Sendable {
        case user
        case assistant
        case system
    }

    public let id: UUID
    public let role: Role
    public var text: String
    public var attachedImages: [AIAttachmentImage]
    public var proposedEdits: [AgentProposedEdit]
    public var proposedTestCommand: String? = nil
    public var workspacePath: String? = nil
    public var isStreaming: Bool
    public var modelLabel: String?
    public var providerBrandID: String? = nil
    public var providerLabel: String? = nil
    public var pendingCodexOperationID: UUID? = nil
    public var pendingCodexProfileID: UUID? = nil
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        attachedImages: [AIAttachmentImage] = [],
        proposedEdits: [AgentProposedEdit] = [],
        isStreaming: Bool = false,
        modelLabel: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.attachedImages = attachedImages
        self.proposedEdits = proposedEdits
        self.isStreaming = isStreaming
        self.modelLabel = modelLabel
        self.timestamp = timestamp
    }
}

public struct AIChatSession: Identifiable, Codable, Equatable, Sendable {
    public var workspacePath: String? = nil
    public let id: UUID
    public var title: String
    public let createdAt: Date
    public var updatedAt: Date
    public var messages: [AIChatMessage]

    public init(id: UUID = UUID(), title: String, messages: [AIChatMessage]) {
        self.id = id
        self.title = title
        self.createdAt = Date()
        self.updatedAt = Date()
        self.messages = messages
    }
}

/// Generic, user-configurable AI agent: any number of provider profiles, live model discovery
/// (always tracks the provider's newest model), realtime streaming, online + offline backends.
@MainActor
public final class AIAgentService: ObservableObject {
    public let localAuth = LocalAIAuthService()
    let codexAccount = CodexAccountService()
    private static let profilesKey = "3012.ai.profiles.v2"
    private static let activeProfileKey = "3012.ai.activeProfileID"
    private static let customSkillsKey = "3012.ai.customSkills.v1"
    private static let autoFallbackKey = "3012.ai.enableAutoFallback.v1"
    public static let tokenUsageStorageKey = "3012.ai.tokenUsageRecords.v1"
    public static let tokenUsageRecordedNotification = Notification.Name("3012.ai.tokenUsageRecorded")
    /// How often the model catalogue is re-fetched to pick up newly released models.
    private static let modelRefreshInterval: TimeInterval = 6 * 3600

    private static let defaultWelcomeMessage = AIChatMessage(
        role: .assistant,
        text: "Xin chào! Mình là **3012 Coding Agent**.\n\nGõ `/` để gọi Skill (`/fix`, `/ui`, `/refactor`, `/test`...), `@` để gắn file hoặc context (`@problems`, `@terminal`, `@git`), hoặc đính kèm ảnh chụp giao diện / lỗi để mình sửa trực tiếp."
    )

    @Published public private(set) var profiles: [AIProviderProfile] = []
    @Published public var activeProfileID: UUID? {
        didSet { UserDefaults.standard.set(activeProfileID?.uuidString, forKey: Self.activeProfileKey) }
    }
    @Published public var enableAutoFallback: Bool = true {
        didSet { UserDefaults.standard.set(enableAutoFallback, forKey: Self.autoFallbackKey) }
    }
    @Published public private(set) var customSkills: [AgentSkill] = []
    @Published public private(set) var sessions: [AIChatSession] = []
    @Published public var activeSessionID: UUID?
    @Published public var messages: [AIChatMessage] = [AIAgentService.defaultWelcomeMessage] {
        didSet { scheduleSessionSync() }
    }
    @Published public private(set) var isThinking: Bool = false
    @Published public private(set) var refreshingProfileIDs: Set<UUID> = []
    @Published public var lastRefreshMessage: [UUID: String] = [:]
    /// Bumped while streaming so the chat view can keep scrolled to the bottom.
    @Published public private(set) var streamRevision: Int = 0

    private var generationTask: Task<Void, Never>?
    private var activeGenerationID = UUID()
    private var isLoadingSession = false
    public private(set) var currentProjectPath: String?
    public var projectSessions: [AIChatSession] { sessions.filter { $0.workspacePath == currentProjectPath || $0.workspacePath == nil } }
    private var sessionCheckpointTask: Task<Void, Never>?
    private let sessionIOQueue = DispatchQueue(label: "com.dev.app3012.ai-history", qos: .utility)
    @Published public private(set) var historySaveError: String?
    public var onTokenUsageRecorded: ((AIUsageRecord) -> Void)?

    public var allSkills: [AgentSkill] {
        AgentSkill.builtInSkills + customSkills
    }

    public init() {
        if UserDefaults.standard.object(forKey: Self.autoFallbackKey) != nil {
            self.enableAutoFallback = UserDefaults.standard.bool(forKey: Self.autoFallbackKey)
        } else {
            self.enableAutoFallback = true
        }
        loadProfiles()
        loadCustomSkills()
        loadSessions()
        localAuth.onAccountAuthenticated = { [weak self] record in
            guard let self else { return }
            Task { @MainActor [weak self] () -> Void in
                await self?.useLocalAccount(accountID: record.id, workspaceID: record.selectedWorkspaceID)
            }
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

    // MARK: - Multi-Session Chat History
    private var sessionsFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = appSupport.appendingPathComponent("3012AIAgent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sessions.json")
    }

    private func loadSessions() {
        isLoadingSession = true
        defer { isLoadingSession = false }
        if let data = try? Data(contentsOf: sessionsFileURL),
           let decoded = try? JSONDecoder().decode([AIChatSession].self, from: data),
           !decoded.isEmpty {
            sessions = decoded.map { session in
                var restored = session
                for index in restored.messages.indices where restored.messages[index].isStreaming {
                    restored.messages[index].isStreaming = false
                    restored.messages[index].text += "\n\n_(Phiên trước bị gián đoạn / Previous response interrupted)_"
                }
                return restored
            }
            activeSessionID = sessions.first?.id
            messages = sessions.first?.messages ?? [Self.defaultWelcomeMessage]
            return
        }
        let initial = AIChatSession(title: "Phiên mới", messages: [Self.defaultWelcomeMessage])
        sessions = [initial]
        activeSessionID = initial.id
        messages = initial.messages
    }

    private func scheduleSessionSync() {
        guard !isLoadingSession else { return }
        if messages.last?.isStreaming == true {
            guard sessionCheckpointTask == nil else { return }
            sessionCheckpointTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                guard let self else { return }
                self.sessionCheckpointTask = nil
                self.syncMessagesToActiveSession()
            }
        } else {
            sessionCheckpointTask?.cancel()
            sessionCheckpointTask = nil
            syncMessagesToActiveSession()
        }
    }

    public func flushHistoryToDisk() {
        sessionCheckpointTask?.cancel()
        sessionCheckpointTask = nil
        syncMessagesToActiveSession()
    }

    private func syncMessagesToActiveSession() {
        guard !isLoadingSession, !sessions.isEmpty else { return }
        if let activeSessionID, let idx = sessions.firstIndex(where: { $0.id == activeSessionID }) {
            sessions[idx].messages = messages
            sessions[idx].updatedAt = Date()
            if sessions[idx].title == "Phiên mới",
               let firstUser = messages.first(where: { $0.role == .user && !$0.text.isEmpty }) {
                sessions[idx].title = String(firstUser.text.prefix(34))
            }
            persistSessions()
        }
    }

    private static func pruneSessions(_ raw: [AIChatSession], keepingActiveID: UUID?) -> [AIChatSession] {
        let sorted = raw.sorted { $0.updatedAt > $1.updatedAt }
        var perProjectCounts: [String: Int] = [:]
        var kept: [AIChatSession] = []
        for session in sorted {
            let bucket = session.workspacePath ?? "__global__"
            let count = perProjectCounts[bucket, default: 0]
            let isActive = (session.id == keepingActiveID)
            if isActive || (count < 15 && kept.count < 60) {
                kept.append(session)
                perProjectCounts[bucket] = count + 1
            }
        }
        return kept
    }

    private func persistSessions() {
        guard !isLoadingSession else { return }
        let snapshot = Self.pruneSessions(sessions, keepingActiveID: activeSessionID)
        if snapshot.count != sessions.count {
            sessions = snapshot
        }
        let fileURL = sessionsFileURL
        // A serial queue preserves snapshot order; JSON encoding and atomic
        // disk writes must not stall typing or streaming on the main actor.
        sessionIOQueue.async { [weak self] in
            let errorMessage: String? = autoreleasepool {
                do {
                    let data = try JSONEncoder().encode(snapshot)
                    try data.write(to: fileURL, options: .atomic)
                    return nil
                } catch { return error.localizedDescription }
            }
            Task { @MainActor [weak self] in self?.historySaveError = errorMessage }
        }
    }

    public func activateProject(_ path: String) {
        guard path != currentProjectPath else { return }
        stopGenerating()
        flushHistoryToDisk()
        currentProjectPath = path
        if let session = sessions
            .filter({ $0.workspacePath == path })
            .sorted(by: { $0.updatedAt > $1.updatedAt })
            .first {
            activeSessionID = session.id
            messages = session.messages
        } else { createNewSession() }
    }

    public func createNewSession() {
        stopGenerating()
        var fresh = AIChatSession(title: "Phiên mới", messages: [Self.defaultWelcomeMessage])
        fresh.workspacePath = currentProjectPath
        sessions.insert(fresh, at: 0)
        sessions = Self.pruneSessions(sessions, keepingActiveID: fresh.id)
        activeSessionID = fresh.id
        messages = fresh.messages
        persistSessions()
    }

    public func switchSession(to id: UUID) {
        guard activeSessionID != id else { return }
        stopGenerating()
        flushHistoryToDisk()
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].workspacePath == nil || sessions[index].workspacePath == currentProjectPath else { return }
        sessions[index].workspacePath = currentProjectPath
        let target = sessions[index]
        activeSessionID = id
        messages = target.messages
    }

    public func deleteSession(id: UUID) {
        stopGenerating()
        sessions.removeAll { $0.id == id }
        if sessions.isEmpty {
            createNewSession()
        } else if activeSessionID == id {
            if let target = sessions.first(where: { $0.workspacePath == currentProjectPath }) {
                activeSessionID = target.id
                messages = target.messages
            } else { createNewSession() }
        }
        persistSessions()
    }

    // MARK: - Profile Accessors

    public var activeProfile: AIProviderProfile? {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first
    }

    public var modelName: String {
        guard let profile = activeProfile else { return "Chưa cấu hình" }
        let model = profile.resolvedModelID
        return model.isEmpty ? "Chọn model" : model
    }

    public func profile(id: UUID) -> AIProviderProfile? {
        profiles.first(where: { $0.id == id })
    }

    public func isRefreshing(_ profileID: UUID) -> Bool {
        refreshingProfileIDs.contains(profileID)
    }

    public func apiKey(for profile: AIProviderProfile) -> String {
        let stored = KeychainVault.loadString(forKey: profile.keychainAccount) ?? ""
        if !stored.isEmpty { return stored }
        if profile.presetID == "github_models" {
            return GitHubAccountService.shared.activeToken
        }
        return ""
    }

    public func isProfileReadyForRequest(_ profile: AIProviderProfile) -> Bool {
        if profile.format == .codexAccount { return false }
        if profile.format == .appleOnDevice {
            return AIProviderClient.appleOnDeviceStatus().available
        }
        if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot {
            return localAuth.hasCredentials(for: profile)
        }
        if profile.localAccountID != nil && localAuth.hasCredentials(for: profile) {
            return true
        }
        let key = apiKey(for: profile)
        if profile.presetID == "github_models" {
            return !key.isEmpty
        }
        if profile.requiresAPIKey {
            return !key.isEmpty
        }
        return !profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func resolveOutboundAuth(for profile: AIProviderProfile) async throws -> (apiKey: String, extraHeaders: [String: String]) {
        if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot {
            let resolved = try await localAuth.validAccessToken(for: profile)
            var headers: [String: String] = [:]
            if let acctHeader = resolved.accountIDHeader, !acctHeader.isEmpty {
                headers["ChatGPT-Account-Id"] = acctHeader
            }
            return (resolved.token, headers)
        }
        let directKey = apiKey(for: profile)
        if !directKey.isEmpty {
            return (directKey, [:])
        }
        if profile.localAccountID != nil {
            let resolved = try await localAuth.validAccessToken(for: profile)
            var headers: [String: String] = [:]
            if localAuth.usesOAuthBearerToken(for: profile) {
                if profile.format == .anthropic {
                    headers["X-Anthropic-Auth-Mode"] = "oauth"
                } else if profile.format == .gemini {
                    headers["X-Google-Auth-Mode"] = "oauth"
                }
            }
            return (resolved.token, headers)
        }
        return ("", [:])
    }

    /// Runs a single streaming request for a specific profile (used by AI Model Arena and Inline AI Edit).
    public func streamDirectTurn(
        profileID: UUID,
        systemPrompt: String,
        history: [AIChatTurn]
    ) async -> Result<(stream: AsyncThrowingStream<String, Error>, modelLabel: String, profileName: String), AIProviderError> {
        guard let raw = self.profile(id: profileID) else {
            return .failure(.unavailable(L10n.tr("Không tìm thấy cấu hình AI.", "AI profile not found.")))
        }
        var hydrated = hydratedProfile(raw)
        let resolvedAuth: (apiKey: String, extraHeaders: [String: String])
        if hydrated.format == .chatgptLocalOAuth || hydrated.format == .githubCopilot || (hydrated.localAccountID != nil && apiKey(for: hydrated).isEmpty) {
            do {
                resolvedAuth = try await resolveOutboundAuth(for: hydrated)
            } catch {
                return .failure(.unavailable(error.localizedDescription))
            }
        } else {
            let key = apiKey(for: hydrated)
            if hydrated.requiresAPIKey && key.isEmpty {
                return .failure(.unavailable(L10n.tr("Cấu hình \(hydrated.name) chưa có API Key.", "Profile \(hydrated.name) is missing an API key.")))
            }
            if hydrated.presetID == "github_models" && key.isEmpty {
                return .failure(.unavailable(L10n.tr("Hãy đăng nhập GitHub trong 3012 hoặc nhập GitHub Token cho GitHub Models.", "Sign in to GitHub in 3012 or enter a GitHub Token for GitHub Models.")))
            }
            resolvedAuth = (key, [:])
        }
        var model = hydrated.resolvedModelID
        if model.isEmpty && hydrated.format != .customPost {
            _ = await refreshModels(for: profileID, announceChanges: false)
            if let refreshed = self.profile(id: profileID) {
                hydrated = hydratedProfile(refreshed)
                model = hydrated.resolvedModelID
            }
        }
        let allowsEmptyModel = (hydrated.format == .customPost) && (hydrated.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            return .failure(.unavailable(L10n.tr("Chưa xác định được model cho \(hydrated.name).", "Could not resolve model ID for \(hydrated.name).")))
        }
        let stream: AsyncThrowingStream<String, Error>
        if hydrated.format == .codexAccount {
            stream = codexAccount.stream(profile: hydrated, system: systemPrompt, history: history, operation: UUID())
        } else {
            stream = AIProviderClient.streamChat(
                format: hydrated.format,
                baseURL: hydrated.baseURL,
                apiKey: resolvedAuth.apiKey,
                model: model,
                systemPrompt: systemPrompt,
                history: history,
                temperature: hydrated.useCustomTemperature ? hydrated.temperature : nil,
                maxOutputTokens: hydrated.maxOutputTokens,
                customConfig: hydrated.customPostConfig,
                extraHeaders: resolvedAuth.extraHeaders,
                enablePromptCaching: hydrated.enablePromptCaching
            )
        }
        return .success((stream, model.isEmpty ? "custom-post" : model, hydrated.name))
    }

    /// Collects a full completion using the active profile, automatically failing over to backup profiles on 429/503 if enabled.
    public func collectSingleCompletionWithFallback(
        systemPrompt: String,
        history: [AIChatTurn]
    ) async -> Result<(text: String, modelLabel: String, switchedFrom: String?), AIProviderError> {
        guard let primary = activeProfile else {
            return .failure(.unavailable(L10n.tr("Chưa cấu hình AI nào. Mở Cấu hình AI để thêm provider miễn phí hoặc API key.", "No AI provider configured. Open AI Settings to add a free provider or API key.")))
        }
        var candidateIDs: [UUID] = [primary.id]
        if enableAutoFallback {
            let backups = AIFallbackPolicy.fallbackCandidates(
                excluding: primary.id,
                available: profiles.map { (id: $0.id, isEligible: isProfileReadyForRequest($0)) }
            )
            candidateIDs.append(contentsOf: backups.prefix(2))
        }

        var lastError: Error = AIProviderError.emptyResponse
        for (idx, candidateID) in candidateIDs.enumerated() {
            if Task.isCancelled { return .failure(.unavailable("Cancelled")) }
            let prepared = await streamDirectTurn(profileID: candidateID, systemPrompt: systemPrompt, history: history)
            switch prepared {
            case .failure(let err):
                lastError = err
                if idx == 0 && !enableAutoFallback { return .failure(err) }
                continue
            case .success(let req):
                do {
                    var acc = ""
                    for try await chunk in req.stream {
                        if Task.isCancelled { return .failure(.unavailable("Cancelled")) }
                        acc += chunk
                    }
                    let switched = idx > 0 ? primary.name : nil
                    return .success((acc, "\(req.profileName) • \(req.modelLabel)", switched))
                } catch {
                    lastError = error
                    let code = (error as? AIProviderError)?.statusCode
                    if enableAutoFallback && AIFallbackPolicy.shouldFallback(statusCode: code, errorMessage: error.localizedDescription) && idx + 1 < candidateIDs.count {
                        continue
                    }
                    return .failure(.unavailable(error.localizedDescription))
                }
            }
        }
        return .failure(.unavailable(lastError.localizedDescription))
    }

    public func setAPIKey(_ key: String, for profileID: UUID) {
        guard let profile = self.profile(id: profileID) else { return }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainVault.delete(forKey: profile.keychainAccount)
        } else {
            KeychainVault.saveString(trimmed, forKey: profile.keychainAccount)
        }
    }

    public func loadCustomHeaderSecrets(for profile: AIProviderProfile) -> [String: String] {
        guard let raw = KeychainVault.loadString(forKey: profile.customHeadersKeychainAccount),
              let data = raw.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    public func saveCustomHeaderSecrets(from profile: AIProviderProfile) {
        guard let cfg = profile.customPostConfig else {
            KeychainVault.delete(forKey: profile.customHeadersKeychainAccount)
            return
        }
        var secrets: [String: String] = [:]
        for item in cfg.headers where item.isSecret {
            let trimmedVal = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedVal.isEmpty {
                secrets[item.id.uuidString] = item.value
            }
        }
        if secrets.isEmpty {
            KeychainVault.delete(forKey: profile.customHeadersKeychainAccount)
        } else if let data = try? JSONEncoder().encode(secrets),
                  let jsonStr = String(data: data, encoding: .utf8) {
            KeychainVault.saveString(jsonStr, forKey: profile.customHeadersKeychainAccount)
        }
    }

    public func hydratedProfile(_ profile: AIProviderProfile) -> AIProviderProfile {
        guard var cfg = profile.customPostConfig else { return profile }
        let secrets = loadCustomHeaderSecrets(for: profile)
        guard !secrets.isEmpty else { return profile }
        cfg.headers = cfg.headers.map { item in
            var copy = item
            if copy.isSecret, let secret = secrets[copy.id.uuidString], !secret.isEmpty {
                copy.value = secret
            }
            return copy
        }
        var updated = profile
        updated.customPostConfig = cfg
        return updated
    }

    // MARK: - Unified Local AI Account Binding & Workspace Isolation

    public func useLocalAccount(accountID: UUID, workspaceID: String? = nil) async {
        guard let initialAccount = localAuth.account(id: accountID) else {
            localAuth.errorMessage = WorkspaceIsolationError.missingBoundAccount.localizedDescription
            return
        }

        switch initialAccount.kind {
        case .chatgptLocal:
            var record = initialAccount
            let targetWSID = workspaceID ?? record.selectedWorkspaceID
            if let targetWSID, targetWSID != record.selectedWorkspaceID {
                do {
                    let switched = try localAuth.switchChatGPTWorkspace(accountID: accountID, toWorkspaceID: targetWSID)
                    record = switched.record
                } catch {
                    localAuth.errorMessage = error.localizedDescription
                    return
                }
            }
            let effectiveWSID = record.selectedWorkspaceID
            let targetWS = record.workspaces.first(where: { $0.id == effectiveWSID })
            let previousWorkspaceID = activeProfile?.localWorkspaceID ?? activeProfile?.codexWorkspaceID
            let previousFormat = activeProfile?.format

            // Always create or reuse a dedicated isolated profile per (accountID, workspaceID).
            // NEVER mutate another workspace's profile in-place.
            let existing = profiles.first(where: {
                $0.format == .chatgptLocalOAuth
                    && $0.localAccountID == accountID
                    && $0.localWorkspaceID == effectiveWSID
            })
            let preset = AIProviderPreset.preset(id: "chatgpt_local")
                ?? AIProviderPreset(
                    id: "chatgpt_local",
                    name: "ChatGPT Account (Local)",
                    format: .chatgptLocalOAuth,
                    baseURL: "https://chatgpt.com/backend-api/codex/responses",
                    requiresAPIKey: false,
                    isLocal: false,
                    symbol: "person.crop.circle.badge.checkmark",
                    defaultModelFilter: "",
                    note: ""
                )
            var value = existing ?? AIProviderProfile(preset: preset)
            value.format = .chatgptLocalOAuth
            value.presetID = "chatgpt_local"
            value.baseURL = "https://chatgpt.com/backend-api/codex/responses"
            value.brandID = "openai"
            value.localAccountID = accountID
            value.localWorkspaceID = effectiveWSID
            value.localWorkspaceName = targetWS?.displayTitle ?? record.planLabel
            value.localWorkspaceKind = targetWS?.classification.rawValue
            let labelSuffix = targetWS?.displayTitle ?? (record.planLabel.isEmpty ? record.displayName : record.planLabel)
            value.name = "ChatGPT • \(labelSuffix)"

            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }

            let needsFreshThread = WorkspaceIsolationGuard.requiresFreshChatThread(
                previousWorkspaceID: previousWorkspaceID,
                nextWorkspaceID: effectiveWSID,
                workspaces: record.workspaces
            ) || (previousFormat != .chatgptLocalOAuth && targetWS?.classification == .business)
            if needsFreshThread {
                flushHistoryToDisk()
                createNewSession()
            }

            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)

        case .githubCopilot:
            let existing = profiles.first(where: { $0.format == .githubCopilot && $0.localAccountID == accountID })
            let preset = AIProviderPreset.preset(id: "github_copilot")
                ?? AIProviderPreset(
                    id: "github_copilot",
                    name: "GitHub Copilot",
                    format: .githubCopilot,
                    baseURL: "https://api.githubcopilot.com",
                    requiresAPIKey: false,
                    isLocal: false,
                    symbol: "sparkles",
                    defaultModelFilter: "",
                    note: ""
                )
            var value = existing ?? AIProviderProfile(preset: preset)
            value.format = .githubCopilot
            value.presetID = "github_copilot"
            value.baseURL = "https://api.githubcopilot.com"
            value.localAccountID = accountID
            value.name = "Copilot • \(initialAccount.displayName)"
            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }
            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)

        case .openRouterOAuth:
            let existing = profiles.first(where: { $0.presetID == "openrouter" && $0.localAccountID == accountID })
            guard let preset = AIProviderPreset.preset(id: "openrouter") else { return }
            var value = existing ?? AIProviderProfile(preset: preset)
            value.localAccountID = accountID
            value.brandID = "openrouter"
            value.name = "OpenRouter • \(initialAccount.displayName)"
            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }
            if let key = localAuth.storedAPIKey(forAccountID: accountID) {
                setAPIKey(key, for: value.id)
            }
            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)

        case .googleGemini:
            let existing = profiles.first(where: { $0.format == .gemini && $0.localAccountID == accountID })
            guard let preset = AIProviderPreset.preset(id: "gemini") else { return }
            var value = existing ?? AIProviderProfile(preset: preset)
            value.localAccountID = accountID
            value.brandID = "gemini"
            value.name = "Gemini • \(initialAccount.displayName)"
            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }
            if let key = localAuth.storedAPIKey(forAccountID: accountID) {
                setAPIKey(key, for: value.id)
            }
            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)

        case .anthropicClaude:
            let existing = profiles.first(where: { $0.format == .anthropic && $0.localAccountID == accountID })
            guard let preset = AIProviderPreset.preset(id: "anthropic") else { return }
            var value = existing ?? AIProviderProfile(preset: preset)
            value.localAccountID = accountID
            value.brandID = "claude"
            value.enablePromptCaching = true
            value.name = "Claude • \(initialAccount.displayName)"
            if existing == nil {
                profiles.append(value)
                persistProfiles()
            } else {
                updateProfile(value)
            }
            if let key = localAuth.storedAPIKey(forAccountID: accountID) {
                setAPIKey(key, for: value.id)
            }
            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)
        }
    }

    public func switchLocalChatGPTWorkspace(accountID: UUID, toWorkspaceID targetID: String) async {
        stopGenerating()
        do {
            _ = try localAuth.switchChatGPTWorkspace(accountID: accountID, toWorkspaceID: targetID)
            await useLocalAccount(accountID: accountID, workspaceID: targetID)
            localAuth.errorMessage = nil
        } catch {
            localAuth.errorMessage = error.localizedDescription
        }
    }

    public func signOutLocalAccount(accountID: UUID) {
        let wasActive = activeProfile?.localAccountID == accountID
        stopGenerating()
        localAuth.signOut(accountID: accountID)
        let boundIDs = profiles.filter { $0.localAccountID == accountID }.map(\.id)
        for pid in boundIDs {
            deleteProfile(id: pid)
        }
        if wasActive {
            flushHistoryToDisk()
            createNewSession()
        }
    }

    // MARK: - Profile Management
    func useCodexAccount(profileID: UUID? = nil) async {
        do {
            await codexAccount.refresh()
            guard let host = codexAccount.currentHostKey, codexAccount.status?.account?.isChatGPT == true else {
                throw ProjectAgentFailure.recovery("Đăng nhập ChatGPT trên VPS này trước.")
            }
            let workspaceID = codexAccount.workspaceCatalog?.selectedWorkspaceId
            let previousWorkspaceID = activeProfile?.codexWorkspaceID
            let models = try await codexAccount.models(boundHost: host, workspaceID: workspaceID)
            guard !models.isEmpty else { throw ProjectAgentFailure.recovery("Tài khoản chưa trả model Codex khả dụng.") }
            let existing = profileID.flatMap { self.profile(id: $0) }
                ?? profiles.first(where: { $0.format == .codexAccount && $0.codexHostKey == host && $0.codexWorkspaceID == workspaceID })
            var value = existing ?? AIProviderProfile(preset: AIProviderPreset.all.first { $0.id == "codex" }!)
            value.format = .codexAccount
            value.presetID = "codex"
            value.baseURL = ""
            value.brandID = "codex"
            value.codexHostKey = host
            value.codexWorkspaceID = workspaceID
            if existing == nil {
                value.name = "Codex • " + (codexAccount.status?.account?.workspaceName ?? codexAccount.hostLabel)
            }
            value.cachedModels = models
            value.lastModelRefresh = Date()
            value.selectionMode = .fixed
            if !models.contains(where: { $0.id == value.fixedModelID }) {
                value.fixedModelID = codexAccount.preferredModelID ?? models[0].id
            }
            if existing == nil { profiles.append(value); persistProfiles() }
            else { updateProfile(value) }
            if previousWorkspaceID != workspaceID {
                flushHistoryToDisk()
                createNewSession()
            }
            setActiveProfile(value.id)
            codexAccount.errorMessage = nil
        } catch { codexAccount.errorMessage = error.localizedDescription }
    }

    func switchCodexWorkspace(to id: String) async {
        guard !isThinking else { return }
        do {
            try await codexAccount.switchWorkspace(to: id)
            flushHistoryToDisk()
            createNewSession()
            let host = codexAccount.currentHostKey
            for index in profiles.indices where profiles[index].format == .codexAccount && profiles[index].codexHostKey == host {
                profiles[index].cachedModels = []
                profiles[index].fixedModelID = ""
            }
            persistProfiles()
            await codexAccount.refresh()
            if activeProfile?.format == .codexAccount && activeProfile?.codexHostKey == host {
                await useCodexAccount()
            }
        } catch { codexAccount.errorMessage = error.localizedDescription }
    }

    func reloginCodexAccount() async {
        guard !isThinking else { return }
        await signOutCodexAccount()
        guard codexAccount.errorMessage == nil else { return }
        await codexAccount.refresh()
        await codexAccount.login()
    }

    func signOutCodexAccount() async {
        stopGenerating()
        let host = codexAccount.currentHostKey
        await codexAccount.logout()
        guard codexAccount.errorMessage == nil else { return }
        flushHistoryToDisk()
        createNewSession()
        for index in profiles.indices where profiles[index].format == .codexAccount && profiles[index].codexHostKey == host {
            profiles[index].cachedModels = []
            profiles[index].fixedModelID = ""
        }
        persistProfiles()
    }


    @discardableResult
    public func addProfile(preset: AIProviderPreset) -> UUID {
        var profile = AIProviderProfile(preset: preset)
        let sameCount = profiles.filter { $0.presetID == preset.id }.count
        if sameCount > 0 { profile.name = "\(preset.name) \(sameCount + 1)" }
        profiles.append(profile)
        saveCustomHeaderSecrets(from: profile)
        persistProfiles()
        activeProfileID = profile.id
        return profile.id
    }

    public func updateProfile(_ updated: AIProviderProfile) {
        guard let idx = profiles.firstIndex(where: { $0.id == updated.id }) else { return }
        saveCustomHeaderSecrets(from: updated)
        guard profiles[idx] != updated else { return }
        profiles[idx] = updated
        persistProfiles()
    }

    public func deleteProfile(id: UUID) {
        if let profile = self.profile(id: id) {
            KeychainVault.delete(forKey: profile.keychainAccount)
            KeychainVault.delete(forKey: profile.customHeadersKeychainAccount)
        }
        profiles.removeAll { $0.id == id }
        lastRefreshMessage[id] = nil
        persistProfiles()
        if activeProfileID == id || !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = profiles.first?.id
        }
    }

    public func setActiveProfile(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
    }

    public func selectFixedModel(_ modelID: String, for profileID: UUID) {
        guard var profile = self.profile(id: profileID) else { return }
        profile.selectionMode = .fixed
        profile.fixedModelID = modelID
        updateProfile(profile)
    }

    // MARK: - Live Model Discovery (auto-tracks newest releases)

    @discardableResult
    public func refreshModels(for profileID: UUID, announceChanges: Bool = true) async -> Bool {
        guard let profile = self.profile(id: profileID), !refreshingProfileIDs.contains(profileID) else { return false }
        let isLocalManaged = (profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot)
            || (profile.localAccountID != nil && apiKey(for: profile).isEmpty)
        let key = apiKey(for: profile)
        if !isLocalManaged && profile.requiresAPIKey && key.isEmpty {
            lastRefreshMessage[profileID] = "Chưa nhập API Key."
            return false
        }

        let discoveryBaseURL: String
        if profile.format == .customPost {
            let trimmedBase = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackEndpoint = profile.customPostConfig?.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            discoveryBaseURL = !trimmedBase.isEmpty && trimmedBase != "https://" ? trimmedBase : fallbackEndpoint
        } else {
            discoveryBaseURL = profile.baseURL
        }

        refreshingProfileIDs.insert(profileID)
        defer { refreshingProfileIDs.remove(profileID) }
        let previousModel = profile.resolvedModelID

        do {
            let models: [AIModelInfo]
            if profile.format == .codexAccount {
                models = try await codexAccount.models(boundHost: profile.codexHostKey, workspaceID: profile.codexWorkspaceID)
            } else if isLocalManaged {
                let auth = try await resolveOutboundAuth(for: profile)
                models = try await AIProviderClient.listModels(
                    format: profile.format,
                    baseURL: discoveryBaseURL,
                    apiKey: auth.apiKey,
                    extraHeaders: auth.extraHeaders
                )
            } else {
                models = try await AIProviderClient.listModels(format: profile.format, baseURL: discoveryBaseURL, apiKey: key)
            }
            guard var latest = self.profile(id: profileID) else { return false }
            latest.cachedModels = models
            latest.lastModelRefresh = Date()
            if latest.format == .codexAccount {
                latest.selectionMode = .fixed
                if !models.contains(where: { $0.id == latest.fixedModelID }) {
                    latest.fixedModelID = codexAccount.preferredModelID ?? models.first?.id ?? ""
                }
            } else if latest.format == .chatgptLocalOAuth || latest.format == .githubCopilot {
                if latest.selectionMode == .fixed && !models.contains(where: { $0.id == latest.fixedModelID }) {
                    latest.fixedModelID = models.first?.id ?? ""
                }
            }
            updateProfile(latest)

            let resolved = latest.resolvedModelID
            let chatCount = AIModelRanker.rankedCandidates(
                from: models,
                presetID: latest.presetID,
                filter: latest.modelFilter,
                format: latest.format
            ).count
            lastRefreshMessage[profileID] = "Đã tải \(models.count) model (\(chatCount) model chat). Đang dùng: \(resolved.isEmpty ? "chưa chọn" : resolved)"

            if announceChanges, latest.selectionMode != .fixed, !previousModel.isEmpty,
               previousModel != resolved, !resolved.isEmpty, profileID == activeProfile?.id {
                messages.append(AIChatMessage(
                    role: .system,
                    text: "\(latest.name) có model mới hơn: \(resolved) — đã tự động chuyển từ \(previousModel)."
                ))
            }
            return true
        } catch {
            lastRefreshMessage[profileID] = "Không tải được danh sách model: \(error.localizedDescription)"
            return false
        }
    }

    /// Called when the agent panel appears; re-fetches the catalogue if it is older than the refresh interval.
    public func refreshStaleModelsIfNeeded() async {
        guard let profile = activeProfile,
              profile.format != .customPost,
              profile.format != .appleOnDevice else { return }
        let isStale = profile.lastModelRefresh.map { Date().timeIntervalSince($0) > Self.modelRefreshInterval } ?? true
        if isStale {
            await refreshModels(for: profile.id)
        }
    }

    // MARK: - Conversation

    public func clearConversation() {
        stopGenerating()
        messages = [
            AIChatMessage(role: .assistant, text: "Đã làm mới phiên trò chuyện. Hãy giao yêu cầu mới cho mình nhé!")
        ]
    }

    public func stopGenerating() {
        activeGenerationID = UUID()
        generationTask?.cancel()
        generationTask = nil
        isThinking = false
        for idx in messages.indices where messages[idx].isStreaming {
            let existing = messages[idx].text
            messages[idx].text = (existing.isEmpty ? "" : existing + "\n\n") + "_(Đã dừng)_"
            messages[idx].isStreaming = false
            messages[idx].pendingCodexOperationID = nil
            messages[idx].pendingCodexProfileID = nil
        }
        streamRevision &+= 1
    }

    public func markEditState(messageID: UUID, editID: UUID, newState: AgentProposedEdit.DecisionState) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let eIdx = messages[mIdx].proposedEdits.firstIndex(where: { $0.id == editID }) else { return }
        messages[mIdx].proposedEdits[eIdx].state = newState
    }

    public func acceptAllEdits(in messageID: UUID, applyHandler: (AgentProposedEdit) -> Bool) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        var editsCopy = messages[mIdx].proposedEdits
        var changed = false
        for eIdx in editsCopy.indices where editsCopy[eIdx].state == .pending {
            let edit = editsCopy[eIdx]
            guard applyHandler(edit) else { continue }
            editsCopy[eIdx].state = .applied
            changed = true
        }
        if changed {
            messages[mIdx].proposedEdits = editsCopy
        }
    }

    public func rejectAllEdits(in messageID: UUID) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        var editsCopy = messages[mIdx].proposedEdits
        var changed = false
        for eIdx in editsCopy.indices where editsCopy[eIdx].state == .pending {
            editsCopy[eIdx].state = .rejected
            changed = true
        }
        if changed {
            messages[mIdx].proposedEdits = editsCopy
        }
    }

    public func revertAppliedEdit(messageID: UUID, editID: UUID,
                                  restoreHandler: (AgentProposedEdit) -> Bool) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let eIdx = messages[mIdx].proposedEdits.firstIndex(where: { $0.id == editID }),
              messages[mIdx].proposedEdits[eIdx].state == .applied else { return }
        guard restoreHandler(messages[mIdx].proposedEdits[eIdx]) else { return }
        messages[mIdx].proposedEdits[eIdx].state = .pending
    }

    public func sendPrompt(
        userPrompt: String,
        workspaceTree: String,
        activeFilePath: String?,
        activeFileContent: String?,
        selectedSnippet: String?,
        lastConsoleOutput: String,
        attachedImages: [AIAttachmentImage] = [],
        diagnosticsSummary: String = "",
        gitDiffSummary: String = "",
        workspaceRootPath: String? = nil,
        projectMemoryContext: String = "",
        existingFileReader: @escaping (String) -> String?
    ) async {
        let cleanPrompt = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!cleanPrompt.isEmpty || !attachedImages.isEmpty), !isThinking else { return }

        if let workspaceRootPath { activateProject(workspaceRootPath) }
        let userText = cleanPrompt.isEmpty ? "Hãy phân tích hình ảnh đính kèm và đề xuất chỉnh sửa." : cleanPrompt
        messages.append(AIChatMessage(role: .user, text: userText, attachedImages: attachedImages))

        guard let profile = activeProfile else {
            messages.append(AIChatMessage(
                role: .assistant,
                text: "Chưa có nhà cung cấp AI nào. Bấm vào tên model ở đầu khung Agent > **Cấu hình AI** để thêm OpenAI, Claude, Gemini, DeepSeek, OpenRouter, Ollama, Apple On-Device hoặc endpoint riêng của bạn."
            ))
            return
        }
        let key = apiKey(for: profile)
        if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot {
            if !localAuth.hasCredentials(for: profile) {
                messages.append(AIChatMessage(
                    role: .assistant,
                    text: "Tài khoản **\(profile.name)** chưa được đăng nhập trên iPhone. Mở **Cấu hình AI** để đăng nhập trực tiếp (không cần VPS)."
                ))
                return
            }
        } else if (profile.requiresAPIKey || profile.presetID == "github_models") && key.isEmpty && !(profile.localAccountID != nil && localAuth.hasCredentials(for: profile)) {
            let msg = profile.presetID == "github_models"
                ? "Cấu hình **GitHub Models (Free)** cần bạn đăng nhập GitHub trong 3012 (menu GitHub) hoặc nhập GitHub PAT vào **Cấu hình AI**."
                : "Cấu hình **\(profile.name)** chưa có API Key. Mở **Cấu hình AI** để nhập key (được lưu an toàn trong iOS Keychain)."
            messages.append(AIChatMessage(role: .assistant, text: msg))
            return
        }

        // Resolve @mentions & /skills cleanly before invoking provider
        var fileSnapshots: [String: String] = [:]
        var missingFiles = Set<String>()
        if let activeFilePath, let activeFileContent { fileSnapshots[activeFilePath] = activeFileContent }
        let snapshotReader: (String) -> String? = { path in
            if let captured = fileSnapshots[path] { return captured }
            if missingFiles.contains(path) { return nil }
            if let content = existingFileReader(path) {
                fileSnapshots[path] = content
                return content
            }
            missingFiles.insert(path)
            return nil
        }
        let activeSkillInstructions = resolveActiveSkills(in: userText)
        let mentionedFilesBlock = resolveMentionedFiles(in: userText, activeFilePath: activeFilePath, existingFileReader: snapshotReader)
        let workspaceRulesBlock: String = {
            guard let workspaceRootPath, !workspaceRootPath.isEmpty else { return "" }
            let rootURL = URL(fileURLWithPath: workspaceRootPath, isDirectory: true)
            let ruleDocs = WorkspaceRulesLoader.load(from: rootURL, maxTotalChars: 4000)
            return WorkspaceRulesLoader.mergedPromptBlock(from: ruleDocs)
        }()

        isThinking = true
        let generationID = UUID()
        activeGenerationID = generationID
        let context = PromptContext(
            workspaceTree: workspaceTree,
            activeFilePath: activeFilePath,
            activeFileContent: activeFileContent,
            selectedSnippet: selectedSnippet,
            lastConsoleOutput: lastConsoleOutput,
            diagnosticsSummary: diagnosticsSummary,
            gitDiffSummary: gitDiffSummary,
            mentionedFilesBlock: mentionedFilesBlock,
            activeSkillInstructions: activeSkillInstructions,
            projectMemoryContext: projectMemoryContext,
            workspaceRulesBlock: workspaceRulesBlock
        )
        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            await self.runGeneration(
                generationID: generationID,
                profileID: profile.id,
                apiKey: key,
                context: context,
                workspaceRootPath: workspaceRootPath,
                existingFileReader: snapshotReader
            )
        }
        generationTask = task
        await task.value
        if activeGenerationID == generationID {
            generationTask = nil
            isThinking = false
        }
    }

    private func resolveActiveSkills(in prompt: String) -> String {
        let lower = prompt.lowercased()
        let ns = lower as NSString
        let matched = allSkills.filter { skill in
            let escaped = NSRegularExpression.escapedPattern(for: skill.slashCommand.lowercased())
            let pattern = "(?:^|\\s)\(escaped)(?=$|[\\s.,!?;:)])"
            guard let rx = try? NSRegularExpression(pattern: pattern, options: []) else { return false }
            return rx.firstMatch(in: lower, range: NSRange(location: 0, length: ns.length)) != nil
        }
        guard !matched.isEmpty else { return "" }
        return matched.map { "Skill \($0.slashCommand) (\($0.title)): \($0.instruction)" }.joined(separator: "\n")
    }

    private func resolveMentionedFiles(
        in prompt: String,
        activeFilePath: String?,
        existingFileReader: (String) -> String?
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"@([A-Za-z0-9_\-./]+)"#) else { return "" }
        let ns = prompt as NSString
        let matches = regex.matches(in: prompt, range: NSRange(location: 0, length: ns.length))
        var seen: Set<String> = []
        var sections: [String] = []
        let reserved: Set<String> = ["active", "selection", "problems", "terminal", "git"]

        for m in matches where sections.count < 5 {
            let rawToken = ns.substring(with: m.range(at: 1))
            let token = rawToken.hasPrefix("./") ? String(rawToken.dropFirst(2)) : rawToken
            let low = token.lowercased()
            if reserved.contains(low) || seen.contains(token) { continue }
            guard !rawToken.hasPrefix("/"), WorkspaceManager.isSafeRelativeSyncPath(token) else { continue }
            if AgentContextSecretGuard.isSensitivePath(token) {
                seen.insert(token)
                sections.append("=== @\(token) ===\n[Skipped automatically by 3012 Secret Guard — do not send secret/key/env files to AI models]")
                continue
            }
            if token == activeFilePath { continue }
            seen.insert(token)
            if let body = existingFileReader(token) {
                let clipped = String(body.prefix(4500))
                sections.append("=== @\(token) ===\n\(clipped)")
            }
        }
        return sections.joined(separator: "\n\n")
    }

    // MARK: - Terminal Coding Agent CLI (claude / opencode / ai)
    public func runTerminalAgentCLI(
        cliName: String,
        rawArgs: String,
        cwd: URL,
        workspace: WorkspaceManager,
        lastConsoleOutput: String,
        onPrint: @escaping @MainActor (String) -> Void
    ) async {
        let generationRoot = workspace.rootURL
        let trimmed = rawArgs.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let firstCmd = tokens.first.map { String($0).lowercased() } ?? ""
        let restArg = tokens.count > 1 ? String(tokens[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

        if firstCmd == "help" || firstCmd == "--help" || firstCmd == "-h" {
            onPrint("""
            \(cliName) — 3012 On-Device AI Coding CLI (Full Workspace Sandbox Access)
            Usage:
              \(cliName) "<prompt>"        Run AI task reading/writing files directly in current folder
              \(cliName)                   Enter interactive \(cliName) REPL mode
              \(cliName) auth <API_KEY>    Save API key to iOS Keychain (auto-detects Claude/OpenAI/Gemini/OpenRouter/DeepSeek)
              \(cliName) models            List configured AI provider profiles & active model
              \(cliName) model <model_id>  Pin specific model ID (or switch profile by name)
              \(cliName) clear             Reset conversation context
            \n
            """)
            return
        }

        if firstCmd == "clear" || firstCmd == "/clear" {
            clearConversation()
            onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Cleared conversation history.\n")
            return
        }

        if firstCmd == "models" || firstCmd == "/models" {
            if profiles.isEmpty {
                onPrint("No AI profiles configured yet. Run: \(cliName) auth <YOUR_API_KEY>\n")
                return
            }
            onPrint("Configured AI Profiles (active: *):\n")
            for p in profiles {
                let mark = (p.id == activeProfile?.id) ? "*" : " "
                let mod = p.resolvedModelID.isEmpty ? "(auto-latest)" : p.resolvedModelID
                let hasKey = !p.requiresAPIKey || !apiKey(for: p).isEmpty
                onPrint("  \(mark) \(p.name) | model: \(mod) | key: \(hasKey ? "OK" : "MISSING")\n")
            }
            return
        }

        if firstCmd == "model" || firstCmd == "/model" {
            if restArg.isEmpty {
                onPrint("Active: \(activeProfile?.name ?? "None") -> \(modelName)\n")
                return
            }
            if let matchedProfile = profiles.first(where: { $0.name.localizedCaseInsensitiveContains(restArg) || $0.presetID.localizedCaseInsensitiveContains(restArg) }) {
                setActiveProfile(matchedProfile.id)
                onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Switched profile to \(matchedProfile.name) (\(modelName)).\n")
            } else if let current = activeProfile {
                selectFixedModel(restArg, for: current.id)
                onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Pinned model to \(restArg) on \(current.name).\n")
            } else {
                onPrint("No active profile. Run: \(cliName) auth <YOUR_API_KEY>\n")
            }
            return
        }

        if firstCmd == "auth" || firstCmd == "/key" || firstCmd == "login" {
            guard !restArg.isEmpty else {
                onPrint("Usage: \(cliName) auth <YOUR_API_KEY>\n")
                return
            }
            var targetID = activeProfile?.id
            if targetID == nil {
                let detectedPresetID: String = {
                    if restArg.hasPrefix("sk-ant-") { return "anthropic" }
                    if restArg.hasPrefix("AIza") { return "gemini" }
                    if restArg.hasPrefix("sk-or-") { return "openrouter" }
                    if restArg.hasPrefix("gsk_") { return "groq" }
                    if cliName == "claude" { return "anthropic" }
                    return "openai"
                }()
                if let preset = AIProviderPreset.preset(id: detectedPresetID) {
                    targetID = addProfile(preset: preset)
                }
            }
            if let id = targetID, let p = profile(id: id) {
                setAPIKey(restArg, for: id)
                onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Saved API key securely in iOS Keychain for \(p.name).\n")
                let ok = await refreshModels(for: id, announceChanges: false)
                if ok {
                    onPrint("\u{001B}[32m[\(cliName.uppercased())]\u{001B}[0m Active model ready: \(modelName)\n")
                }
            }
            return
        }

        let promptText = stripSurroundingQuotes(trimmed)
        guard !promptText.isEmpty else { return }
        guard !isThinking else {
            onPrint("\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Agent is already generating a response. Stop it first before starting another CLI request.\n")
            return
        }
        if activeProfile?.format == .codexAccount {
            onPrint("ChatGPT/Codex account: mở AI Chat để gửi yêu cầu và duyệt diff. Terminal Agent dùng cấu hình API riêng.\n")
            return
        }

        let relCWD = workspace.relativePath(for: cwd)
        let displayDir = (cwd.standardizedFileURL == workspace.rootURL.standardizedFileURL) ? "." : relCWD
        onPrint("\u{001B}[36m[SCAN]\u{001B}[0m Reading files in \(displayDir) (Full Sandbox Access)...\n")

        let (scannedTree, scannedSnapshot) = collectDirectoryContext(cwd: cwd, workspace: workspace)

        guard var active = activeProfile, isProfileReadyForRequest(active) else {
            await offlineSynthesizeCLIResponse(cliName: cliName, prompt: promptText, cwd: cwd, workspace: workspace, scannedTree: scannedTree, onPrint: onPrint)
            return
        }

        var hydratedActive = hydratedProfile(active)
        let cliAuth: (apiKey: String, extraHeaders: [String: String])
        do {
            cliAuth = try await resolveOutboundAuth(for: hydratedActive)
        } catch {
            onPrint("\u{001B}[31m[\(cliName.uppercased()) AUTH]\u{001B}[0m \(error.localizedDescription)\n")
            return
        }
        var model = hydratedActive.resolvedModelID
        if model.isEmpty && hydratedActive.format != .customPost {
            _ = await refreshModels(for: hydratedActive.id, announceChanges: false)
            if let refreshed = profile(id: hydratedActive.id) {
                active = hydratedProfile(refreshed)
                hydratedActive = active
                model = active.resolvedModelID
            }
        }
        let allowsEmptyModel = (hydratedActive.format == .customPost) && (hydratedActive.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            onPrint("\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Could not resolve model ID. Switching to built-in offline scaffolder...\n")
            await offlineSynthesizeCLIResponse(cliName: cliName, prompt: promptText, cwd: cwd, workspace: workspace, scannedTree: scannedTree, onPrint: onPrint)
            return
        }

        let displayModel = model.isEmpty ? "custom-post" : model
        onPrint("\u{001B}[1;35m[\(cliName.uppercased()) • \(displayModel)]\u{001B}[0m Thinking & editing files...\n")
        messages.append(AIChatMessage(role: .user, text: "[\(cliName) CLI @ \(displayDir)] \(promptText)"))

        let cliRulesBlock = WorkspaceRulesLoader.mergedPromptBlock(
            from: WorkspaceRulesLoader.load(from: workspace.rootURL, maxTotalChars: 3000)
        )
        let cliContext = PromptContext(
            workspaceTree: scannedTree,
            activeFilePath: workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) },
            activeFileContent: scannedSnapshot + (workspace.activeTab.map { "\n--- ACTIVE TAB ---\n\($0.content)" } ?? ""),
            selectedSnippet: nil,
            lastConsoleOutput: lastConsoleOutput,
            diagnosticsSummary: "",
            gitDiffSummary: "",
            mentionedFilesBlock: "",
            activeSkillInstructions: resolveActiveSkills(in: promptText),
            workspaceRulesBlock: cliRulesBlock
        )
        let systemPrompt = hydratedActive.format == .appleOnDevice
            ? buildCompactSystemPrompt(cliContext)
            : buildSystemPrompt(cliContext)

        let finalProfile = hydratedActive
        let finalModel = model
        let generationID = UUID()
        activeGenerationID = generationID
        isThinking = true

        let cliTask = Task { [weak self] () -> Void in
            guard let self else { return }
            let stream = AIProviderClient.streamChat(
                format: finalProfile.format,
                baseURL: finalProfile.baseURL,
                apiKey: cliAuth.apiKey,
                model: finalModel,
                systemPrompt: systemPrompt,
                history: [AIChatTurn(role: .user, text: promptText)],
                temperature: finalProfile.useCustomTemperature ? finalProfile.temperature : nil,
                maxOutputTokens: finalProfile.maxOutputTokens,
                customConfig: finalProfile.customPostConfig,
                extraHeaders: cliAuth.extraHeaders,
                enablePromptCaching: finalProfile.enablePromptCaching
            )

            var accumulated = ""
            do {
                for try await chunk in stream {
                    guard self.activeGenerationID == generationID else { return }
                    accumulated += chunk
                    onPrint(chunk)
                }
                guard self.activeGenerationID == generationID else { return }
                guard workspace.rootURL == generationRoot else {
                    onPrint("\n[3012] Workspace changed; skipped applying the response.\n")
                    return
                }
                let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
                let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
                let (cleaned, rawEdits) = Self.extractFileEdits(from: accumulated) { rel in
                    let resolvedRel = self.resolveWorkspaceRelativePath(rel, cwd: cwd, workspace: workspace)
                    guard WorkspaceManager.isSafeRelativeSyncPath(resolvedRel),
                          !AgentContextSecretGuard.isSensitivePath(resolvedRel) else { return nil }
                    let targetURL = workspace.rootURL.appendingPathComponent(resolvedRel)
                    guard WorkspaceManager.canonicalPath(targetURL).hasPrefix(rootPrefix) else { return nil }
                    return TextFileTransaction.readSnapshot(at: targetURL, maxBytes: 256 * 1024)
                }

                var finalEdits = rawEdits
                if !finalEdits.isEmpty {
                    onPrint("\n")
                    for idx in finalEdits.indices {
                        let finalRel = self.resolveWorkspaceRelativePath(finalEdits[idx].relativePath, cwd: cwd, workspace: workspace)
                        let targetURL = workspace.rootURL.appendingPathComponent(finalRel)
                        guard WorkspaceManager.isSafeRelativeSyncPath(finalRel),
                              WorkspaceManager.canonicalPath(targetURL).hasPrefix(rootPrefix) else {
                            finalEdits[idx].state = .rejected
                            onPrint("\u{001B}[31m[SKIP]\u{001B}[0m Unsafe path rejected: \(finalEdits[idx].relativePath)\n")
                            continue
                        }
                        var resolvedEdit = AgentProposedEdit(relativePath: finalRel,
                                                             oldContent: finalEdits[idx].previousContent,
                                                             newContent: finalEdits[idx].newContent)
                        resolvedEdit.workspacePath = rootCanon
                        guard workspace.applyProposedAgentEdit(resolvedEdit) else {
                            onPrint("[3012] Could not save \(finalRel); kept the proposal pending.\n")
                            continue
                        }
                        resolvedEdit.state = .applied
                        finalEdits[idx] = resolvedEdit
                        let lines = finalEdits[idx].newContent.components(separatedBy: "\n").count
                        onPrint("\u{001B}[1;32m[WRITE]\u{001B}[0m \(finalRel) (\(lines) lines) -> opened in Editor.\n")
                    }
                } else {
                    onPrint("\n")
                }
                self.messages.append(AIChatMessage(role: .assistant, text: cleaned.isEmpty ? accumulated : cleaned, proposedEdits: finalEdits, modelLabel: finalModel))
                self.recordTokenTelemetry(
                    projectPath: workspace.rootURL.path,
                    providerName: finalProfile.name,
                    modelID: displayModel,
                    promptText: systemPrompt + "\n" + promptText,
                    outputText: accumulated
                )
                self.persistSessions()
            } catch {
                if Task.isCancelled || error is CancellationError {
                    onPrint("\n\u{001B}[33m[\(cliName.uppercased())]\u{001B}[0m Stopped.\n")
                } else {
                    onPrint("\n\u{001B}[31m[\(cliName.uppercased()) ERROR]\u{001B}[0m \(error.localizedDescription)\n")
                }
            }
        }
        generationTask = cliTask
        await cliTask.value
        if activeGenerationID == generationID {
            generationTask = nil
            isThinking = false
        }
    }

    private func collectDirectoryContext(cwd: URL, workspace: WorkspaceManager) -> (tree: String, contents: String) {
        let tree = workspace.workspaceSummaryTree()
        var urls: [URL] = []
        if let items = try? FileManager.default.contentsOfDirectory(
            at: cwd,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for u in items {
                let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if !isDir { urls.append(u) }
            }
        }
        if urls.count < 8 {
            for u in workspace.flattenFiles(in: workspace.fileTree) where !urls.contains(u) {
                urls.append(u)
            }
        }
        var budget = 22_000
        var blocks: [String] = []
        for url in urls.prefix(12) {
            let rel = workspace.relativePath(for: url)
            if AgentContextSecretGuard.isSensitivePath(rel) { continue }
            guard budget > 0,
                  let text = TextFileTransaction.readSnapshot(at: url, maxBytes: 64 * 1024),
                  !text.isEmpty else { continue }
            let clipped = String(text.prefix(min(budget, 4_000)))
            budget -= clipped.count
            blocks.append("=== FILE: \(rel) ===\n\(clipped)")
        }
        return (tree, blocks.joined(separator: "\n\n"))
    }

    private func resolveWorkspaceRelativePath(_ rawPath: String, cwd: URL, workspace: WorkspaceManager) -> String {
        let cleaned = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if cwd.standardizedFileURL == workspace.rootURL.standardizedFileURL {
            return cleaned
        }
        let relCWD = workspace.relativePath(for: cwd)
        let rootCandidate = workspace.rootURL.appendingPathComponent(cleaned)
        if cleaned.hasPrefix(relCWD + "/") || FileManager.default.fileExists(atPath: rootCandidate.path) {
            return cleaned
        }
        return "\(relCWD)/\(cleaned)"
    }

    private func stripSurroundingQuotes(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2, ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    private func offlineSynthesizeCLIResponse(
        cliName: String,
        prompt: String,
        cwd: URL,
        workspace: WorkspaceManager,
        scannedTree: String,
        onPrint: @escaping @MainActor (String) -> Void
    ) async {
        let lower = prompt.lowercased()
        let explicitFile = extractFilename(from: prompt)
        onPrint("\u{001B}[1;33m[\(cliName.uppercased()) LOCAL]\u{001B}[0m Running offline workspace assistant (no API key required)...\n")

        if let fileName = explicitFile {
            let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
            let codeBody: String = {
                switch ext {
                case "html", "htm":
                    return "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n  <meta charset=\"UTF-8\" />\n  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\" />\n  <title>\(fileName)</title>\n</head>\n<body>\n  <h1>Generated by 3012 \(cliName) CLI</h1>\n  <p>Prompt: \(prompt)</p>\n</body>\n</html>\n"
                case "js", "mjs":
                    if lower.contains("bot") || lower.contains("telegram") {
                        return "const token = process.env.TELEGRAM_BOT_TOKEN || '';\nconst bot = new TelegramBot(token);\nbot.onCommand('start', async (msg) => {\n  await bot.sendMessage(msg.chat.id, 'Hello from 3012 \(cliName) CLI!');\n});\nbot.startPolling(1200);\n"
                    }
                    return "// Generated by 3012 \(cliName) CLI\nconsole.log('Running \(fileName) on 3012!');\n"
                case "py":
                    return "# Generated by 3012 \(cliName) CLI\ndef main():\n    print(\"Hello from \(fileName)!\")\n\nif __name__ == \"__main__\":\n    main()\n"
                case "cpp", "cc":
                    return "#include <iostream>\nusing namespace std;\nint main() {\n    cout << \"Hello from \(fileName)!\" << endl;\n    return 0;\n}\n"
                case "c":
                    return "#include <stdio.h>\nint main(void) {\n    printf(\"Hello from \(fileName)!\\n\");\n    return 0;\n}\n"
                default:
                    return "// \(fileName) — generated by 3012 \(cliName) CLI\n// Task: \(prompt)\n"
                }
            }()
            let finalRel = resolveWorkspaceRelativePath(fileName, cwd: cwd, workspace: workspace)
            guard workspace.applyAgentFileEdit(relativePath: finalRel, newContent: codeBody) else {
                onPrint("[3012] Could not save \(finalRel).\n")
                return
            }
            onPrint("\u{001B}[1;32m[WRITE]\u{001B}[0m Created \(finalRel) and opened it in 3012 Editor.\n")
        } else {
            onPrint("Workspace files scanned:\n\(scannedTree)\n")
        }
        onPrint("\u{001B}[36m[TIP]\u{001B}[0m Run '\(cliName) auth <YOUR_API_KEY>' or configure Agent Settings to enable full LLM coding streaming.\n")
    }

    private func extractFilename(from text: String) -> String? {
        let pattern = #"\b([A-Za-z0-9_\-./]+\.(?:html|htm|css|js|ts|py|c|cpp|h|hpp|swift|json|md|txt|sh|xm|x|lua|go|rs))\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    // MARK: - Generation Pipeline

    private struct PromptContext {
        let workspaceTree: String
        let activeFilePath: String?
        let activeFileContent: String?
        let selectedSnippet: String?
        let lastConsoleOutput: String
        let diagnosticsSummary: String
        let gitDiffSummary: String
        let mentionedFilesBlock: String
        let activeSkillInstructions: String
        var projectMemoryContext: String = ""
        var workspaceRulesBlock: String = ""
    }

    private func runGeneration(
        generationID: UUID,
        profileID: UUID,
        apiKey: String,
        context: PromptContext,
        workspaceRootPath: String?,
        existingFileReader: @escaping (String) -> String?
    ) async {
        guard let rawProfile = self.profile(id: profileID), self.activeGenerationID == generationID else { return }
        var profile = hydratedProfile(rawProfile)

        var model = profile.resolvedModelID
        if model.isEmpty && profile.format != .customPost {
            await refreshModels(for: profileID, announceChanges: false)
            guard self.activeGenerationID == generationID else { return }
            if let refreshed = self.profile(id: profileID) {
                profile = hydratedProfile(refreshed)
                model = profile.resolvedModelID
            }
        }
        guard self.activeGenerationID == generationID else { return }
        let allowsEmptyModel = (profile.format == .customPost) && (profile.customPostConfig?.allowEmptyModel ?? true)
        guard !model.isEmpty || allowsEmptyModel else {
            let detail = lastRefreshMessage[profileID].map { "\n\n\($0)" } ?? ""
            messages.append(AIChatMessage(
                role: .assistant,
                text: "Chưa xác định được model cho **\(profile.name)**. Mở **Cấu hình AI** để làm mới danh sách model hoặc nhập tay model ID.\(detail)"
            ))
            return
        }

        let systemPrompt = profile.format == .appleOnDevice
            ? buildCompactSystemPrompt(context)
            : buildSystemPrompt(context)
        let history = buildHistory()

        let displayModel = model.isEmpty ? "custom-post" : model
        var placeholder = AIChatMessage(role: .assistant, text: "", isStreaming: true, modelLabel: displayModel)
        placeholder.providerBrandID = profile.chatBrand?.rawValue
        placeholder.providerLabel = profile.name
        placeholder.workspacePath = workspaceRootPath
        if profile.format == .codexAccount {
            placeholder.pendingCodexOperationID = placeholder.id
            placeholder.pendingCodexProfileID = profile.id
        }
        messages.append(placeholder)
        let messageID = placeholder.id

        let stream: AsyncThrowingStream<String, Error>
        if profile.format == .codexAccount {
            stream = codexAccount.stream(profile: profile, system: systemPrompt, history: history, operation: messageID)
        } else {
            let outboundAuth: (apiKey: String, extraHeaders: [String: String])
            if profile.format == .chatgptLocalOAuth || profile.format == .githubCopilot || (profile.localAccountID != nil && apiKey.isEmpty) {
                do {
                    outboundAuth = try await resolveOutboundAuth(for: profile)
                } catch {
                    updateMessage(messageID) {
                        $0.text = error.localizedDescription
                        $0.isStreaming = false
                    }
                    streamRevision &+= 1
                    return
                }
            } else {
                outboundAuth = (apiKey, [:])
            }
            stream = AIProviderClient.streamChat(
                format: profile.format,
                baseURL: profile.baseURL,
                apiKey: outboundAuth.apiKey,
                model: model,
                systemPrompt: systemPrompt,
                history: history,
                temperature: profile.useCustomTemperature ? profile.temperature : nil,
                maxOutputTokens: profile.maxOutputTokens,
                customConfig: profile.customPostConfig,
                extraHeaders: outboundAuth.extraHeaders,
                enablePromptCaching: profile.enablePromptCaching
            )
        }

        var accumulated = ""
        var lastFlush = Date.distantPast
        do {
            for try await chunk in stream {
                guard self.activeGenerationID == generationID else { return }
                accumulated += chunk
                let now = Date()
                if now.timeIntervalSince(lastFlush) > 0.05 {
                    updateMessage(messageID) { $0.text = accumulated }
                    streamRevision &+= 1
                    lastFlush = now
                }
            }
            guard self.activeGenerationID == generationID else { return }
            if Task.isCancelled {
                finishStopped(messageID, accumulated: accumulated)
            } else {
                let (cleaned, parsedEdits) = Self.extractFileEdits(from: accumulated, existingFileReader: existingFileReader)
                let edits = parsedEdits.map { parsed -> AgentProposedEdit in
                    var edit = parsed
                    edit.workspacePath = workspaceRootPath
                    return edit
                }
                let testProposal = AgentTestProposal.extract(from: cleaned)
                updateMessage(messageID) {
                    $0.text = testProposal.text.isEmpty ? "(Xem đề xuất bên dưới / Review proposals below.)" : testProposal.text
                    $0.proposedTestCommand = testProposal.command
                    $0.proposedEdits = edits
                    $0.isStreaming = false
                    $0.pendingCodexOperationID = nil
                    $0.pendingCodexProfileID = nil
                }
                let historyPromptText = history.map(\.text).joined(separator: "\n")
                recordTokenTelemetry(
                    projectPath: workspaceRootPath,
                    providerName: profile.name,
                    modelID: displayModel,
                    promptText: systemPrompt + "\n" + historyPromptText,
                    outputText: accumulated
                )
            }
        } catch {
            guard self.activeGenerationID == generationID else { return }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                finishStopped(messageID, accumulated: accumulated)
            } else if enableAutoFallback && accumulated.isEmpty && profile.format != .codexAccount
                        && !(profile.format == .chatgptLocalOAuth && profile.localWorkspaceKind == WorkspaceClassification.business.rawValue) &&
                        AIFallbackPolicy.shouldFallback(
                            statusCode: (error as? AIProviderError)?.statusCode,
                            errorMessage: error.localizedDescription
                        ) {
                let backups = AIFallbackPolicy.fallbackCandidates(
                    excluding: profile.id,
                    available: profiles.map { (id: $0.id, isEligible: isProfileReadyForRequest($0)) }
                )
                if let backupID = backups.first,
                   case .success(let backupReq) = await streamDirectTurn(profileID: backupID, systemPrompt: systemPrompt, history: history) {
                    updateMessage(messageID) {
                        $0.modelLabel = backupReq.modelLabel
                        $0.providerLabel = "\(backupReq.profileName) (Fallback)"
                        $0.text = "_⚡ \(profile.name) chạm giới hạn — tự chuyển sang **\(backupReq.profileName)** (`\(backupReq.modelLabel)`)..._\n\n"
                    }
                    var fallbackAccumulated = ""
                    var fbFlush = Date.distantPast
                    do {
                        for try await chunk in backupReq.stream {
                            guard self.activeGenerationID == generationID else { return }
                            fallbackAccumulated += chunk
                            let now = Date()
                            if now.timeIntervalSince(fbFlush) > 0.05 {
                                updateMessage(messageID) {
                                    $0.text = "_⚡ Auto-Fallback → **\(backupReq.profileName)** (`\(backupReq.modelLabel)`)_\n\n" + fallbackAccumulated
                                }
                                streamRevision &+= 1
                                fbFlush = now
                            }
                        }
                        guard self.activeGenerationID == generationID else { return }
                        let (cleaned, parsedEdits) = Self.extractFileEdits(from: fallbackAccumulated, existingFileReader: existingFileReader)
                        let edits = parsedEdits.map { parsed -> AgentProposedEdit in
                            var edit = parsed
                            edit.workspacePath = workspaceRootPath
                            return edit
                        }
                        let testProposal = AgentTestProposal.extract(from: cleaned)
                        let banner = "_⚡ Auto-Fallback: \(profile.name) → **\(backupReq.profileName)** (`\(backupReq.modelLabel)`)_\n\n"
                        updateMessage(messageID) {
                            $0.text = banner + (testProposal.text.isEmpty ? "(Xem đề xuất bên dưới / Review proposals below.)" : testProposal.text)
                            $0.proposedTestCommand = testProposal.command
                            $0.proposedEdits = edits
                            $0.isStreaming = false
                        }
                        let historyPromptText = history.map(\.text).joined(separator: "\n")
                        recordTokenTelemetry(
                            projectPath: workspaceRootPath,
                            providerName: backupReq.profileName,
                            modelID: backupReq.modelLabel,
                            promptText: systemPrompt + "\n" + historyPromptText,
                            outputText: fallbackAccumulated
                        )
                    } catch {
                        guard self.activeGenerationID == generationID else { return }
                        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                            finishStopped(messageID, accumulated: fallbackAccumulated)
                        } else {
                            let errorText = friendlyErrorText(error, profile: profile, model: model)
                            updateMessage(messageID) {
                                $0.text = fallbackAccumulated.isEmpty ? errorText : fallbackAccumulated + "\n\n" + errorText
                                $0.isStreaming = false
                            }
                        }
                    }
                } else {
                    let errorText = friendlyErrorText(error, profile: profile, model: model)
                    updateMessage(messageID) {
                        $0.text = errorText
                        $0.isStreaming = false
                    }
                }
            } else {
                let errorText = friendlyErrorText(error, profile: profile, model: model)
                updateMessage(messageID) {
                    $0.text = accumulated.isEmpty ? errorText : accumulated + "\n\n" + errorText
                    $0.isStreaming = false
                }
            }
        }
        if self.activeGenerationID == generationID {
            streamRevision &+= 1
        }
    }

    /// Re-attaches to an interrupted Codex VPS operation (`recoverOnly: true`) after app suspension or transient SSH loss.
    public func resumeCodexStream(
        messageID: UUID,
        existingFileReader: @escaping (String) -> String?
    ) async {
        guard !isThinking,
              let msg = messages.first(where: { $0.id == messageID }),
              let operationID = msg.pendingCodexOperationID else { return }
        let matchedProfile = msg.pendingCodexProfileID.flatMap { self.profile(id: $0) }
            ?? profiles.first(where: { $0.format == .codexAccount })
        guard let profile = matchedProfile else {
            updateMessage(messageID) {
                $0.text += "\n\n_(Không tìm thấy hồ sơ Codex đang gắn với VPS để khôi phục.)_"
                $0.pendingCodexOperationID = nil
                $0.pendingCodexProfileID = nil
            }
            return
        }

        let workspaceRootPath = msg.workspacePath ?? currentProjectPath
        isThinking = true
        let generationID = UUID()
        activeGenerationID = generationID
        updateMessage(messageID) {
            $0.isStreaming = true
        }

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            let stream = self.codexAccount.stream(
                profile: profile,
                system: "",
                history: [],
                operation: operationID,
                recoverOnly: true
            )
            var accumulated = ""
            var lastFlush = Date.distantPast
            do {
                for try await chunk in stream {
                    guard self.activeGenerationID == generationID else { return }
                    accumulated += chunk
                    let now = Date()
                    if now.timeIntervalSince(lastFlush) > 0.05 {
                        self.updateMessage(messageID) { $0.text = accumulated }
                        self.streamRevision &+= 1
                        lastFlush = now
                    }
                }
                guard self.activeGenerationID == generationID else { return }
                let (cleaned, parsedEdits) = Self.extractFileEdits(from: accumulated, existingFileReader: existingFileReader)
                let edits = parsedEdits.map { parsed -> AgentProposedEdit in
                    var edit = parsed
                    edit.workspacePath = workspaceRootPath
                    return edit
                }
                let testProposal = AgentTestProposal.extract(from: cleaned)
                self.updateMessage(messageID) {
                    $0.text = testProposal.text.isEmpty ? "(Xem đề xuất bên dưới / Review proposals below.)" : testProposal.text
                    $0.proposedTestCommand = testProposal.command
                    $0.proposedEdits = edits
                    $0.isStreaming = false
                    $0.pendingCodexOperationID = nil
                    $0.pendingCodexProfileID = nil
                }
            } catch {
                guard self.activeGenerationID == generationID else { return }
                if Task.isCancelled || error is CancellationError {
                    self.finishStopped(messageID, accumulated: accumulated)
                } else {
                    let errMsg = error.localizedDescription
                    self.updateMessage(messageID) {
                        if !accumulated.isEmpty { $0.text = accumulated }
                        $0.text += "\n\n_(Khôi phục Codex thất bại: \(errMsg))_"
                        $0.isStreaming = false
                    }
                }
            }
            if self.activeGenerationID == generationID {
                self.streamRevision &+= 1
            }
        }
        generationTask = task
        await task.value
        if activeGenerationID == generationID {
            generationTask = nil
            isThinking = false
        }
    }

    private func finishStopped(_ id: UUID, accumulated: String) {
        updateMessage(id) {
            $0.text = (accumulated.isEmpty ? "" : accumulated + "\n\n") + "_(Đã dừng)_"
            $0.isStreaming = false
            $0.pendingCodexOperationID = nil
            $0.pendingCodexProfileID = nil
        }
    }

    private func updateMessage(_ id: UUID, _ mutate: (inout AIChatMessage) -> Void) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        mutate(&messages[idx])
    }

    private func friendlyErrorText(_ error: Error, profile: AIProviderProfile, model: String) -> String {
        let raw = error.localizedDescription
        switch (error as? AIProviderError)?.statusCode {
        case 401, 403:
            return "Lỗi xác thực với \(profile.name): API Key không hợp lệ hoặc không có quyền dùng model `\(model)`.\n\n\(raw)"
        case 404:
            return "Model `\(model)` không tồn tại hoặc không hỗ trợ endpoint này. Hãy làm mới danh sách model hoặc chọn model khác.\n\n\(raw)"
        case 429:
            return "\(profile.name) báo vượt hạn mức (rate limit / hết credit). Thử lại sau hoặc chuyển sang cấu hình khác.\n\n\(raw)"
        default:
            if let urlError = error as? URLError {
                switch urlError.code {
                case .notConnectedToInternet, .networkConnectionLost:
                    return "Không có kết nối mạng. Bạn có thể chuyển sang Apple On-Device hoặc Ollama/LM Studio trong mạng LAN để dùng offline."
                case .cannotConnectToHost, .cannotFindHost, .timedOut:
                    return "Không kết nối được tới \(profile.baseURL). Kiểm tra Base URL" + (profile.isLocal ? ", máy chủ local đang chạy và iPhone cùng mạng Wi-Fi." : ".")
                default:
                    break
                }
            }
            return "Lỗi khi gọi \(profile.name): \(raw)"
        }
    }

    private func buildHistory() -> [AIChatTurn] {
        let nonStreaming = messages.filter { $0.role != .system && !$0.isStreaming }
        var turns: [AIChatTurn] = []
        for (idx, msg) in nonStreaming.enumerated() {
            var text = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if idx < nonStreaming.count - 1 {
                text = Self.compactFileEditBlocks(in: text)
            }
            guard !text.isEmpty || !msg.attachedImages.isEmpty else { continue }
            let role: AIChatTurn.Role = msg.role == .user ? .user : .assistant
            if let last = turns.last, last.role == role {
                turns[turns.count - 1] = AIChatTurn(
                    role: role,
                    text: last.text + (text.isEmpty ? "" : "\n\n" + text),
                    attachments: last.attachments + msg.attachedImages
                )
            } else {
                turns.append(AIChatTurn(role: role, text: text, attachments: msg.attachedImages))
            }
        }
        var recent = Array(turns.suffix(12))
        while let first = recent.first, first.role == .assistant {
            recent.removeFirst()
        }
        return recent
    }

    private static func compactFileEditBlocks(in text: String) -> String {
        var output = text
        for tag in ["file_edit", "file_patch"] {
            guard output.contains("<\(tag)"),
                  let regex = try? NSRegularExpression(pattern: "<\(tag)\\b[^>]*path\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>[\\s\\S]*?</\(tag)>", options: []) else {
                continue
            }
            let ns = output as NSString
            let matches = regex.matches(in: output, options: [], range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let path = ns.substring(with: match.range(at: 1))
                if let swiftRange = Range(match.range, in: output) {
                    output.replaceSubrange(swiftRange, with: "[\(tag): \(path)]")
                }
            }
        }
        return output
    }

    private func buildSystemPrompt(_ ctx: PromptContext) -> String {
        var sections: [String] = [
            """
            You are the built-in Coding Agent inside '3012', a native iOS / iPadOS code editor (similar to Cursor, VS Code Copilot and Antigravity).
            Reply in the user's language. Keep explanations concise and mobile-friendly.
            To modify an existing file cleanly (especially larger files), prefer surgical SEARCH/REPLACE patches:
            <file_patch path="relative/path/to/file.ext">
            <<<<<<< SEARCH
            exact existing lines with enough surrounding context to match uniquely
            =======
            replacement lines
            >>>>>>> REPLACE
            </file_patch>
            To create a new file or replace a short file completely, output the COMPLETE file content inside:
            <file_edit path="relative/path/to/file.ext">
            ...full file content...
            </file_edit>
            Do NOT wrap <file_patch> or <file_edit> inside markdown code fences. You may output multiple blocks in one reply.
            To propose a Linux SSH test, emit one <test_command>shell command</test_command> outside file edits.
            This command is a proposal: the user must approve it. It runs on a temporary source copy on the connected VPS, not on the live project. Include dependency installation only when needed and explain it. Never claim tests passed without actual exit-code/log evidence.
            Source upload excludes caches, .env files and key files; tests needing those fixtures must say so.
            """
        ]

        if !ctx.workspaceRulesBlock.isEmpty { sections.append(ctx.workspaceRulesBlock) }
        if !ctx.projectMemoryContext.isEmpty { sections.append(ctx.projectMemoryContext) }
        if !ctx.activeSkillInstructions.isEmpty {
            sections.append("Active Slash Skills:\n\(ctx.activeSkillInstructions)")
        }
        sections.append("Workspace files:\n\(ctx.workspaceTree)")
        sections.append("Active file: \(ctx.activeFilePath ?? "None")")
        if let snippet = ctx.selectedSnippet, !snippet.isEmpty {
            sections.append("Selected snippet:\n\(snippet)")
        }
        sections.append("Active file content:\n\(ctx.activeFileContent ?? "(No open file)")")
        if !ctx.mentionedFilesBlock.isEmpty {
            sections.append("Referenced @files:\n\(ctx.mentionedFilesBlock)")
        }
        if !ctx.diagnosticsSummary.isEmpty {
            sections.append("Current @problems diagnostics:\n\(ctx.diagnosticsSummary)")
        }
        if !ctx.gitDiffSummary.isEmpty {
            sections.append("Current @git status/diff:\n\(ctx.gitDiffSummary)")
        }
        sections.append("Latest @terminal / console output:\n\(String(ctx.lastConsoleOutput.suffix(1800)))")

        return sections.joined(separator: "\n\n")
    }

    /// The on-device model has a small context window, so the context is trimmed aggressively.
    private func buildCompactSystemPrompt(_ ctx: PromptContext) -> String {
        let file = ctx.activeFileContent.map { String($0.prefix(4000)) } ?? "(No open file)"
        let rulesLine = ctx.workspaceRulesBlock.isEmpty ? "" : "Rules:\n\(String(ctx.workspaceRulesBlock.prefix(1200)))\n"
        return """
        You are a concise coding assistant inside the 3012 iOS code editor. Reply in the user's language.
        To change a file, output the complete file inside <file_edit path="relative/path">...</file_edit>.
        \(rulesLine)Active file: \(ctx.activeFilePath ?? "None")
        \(ctx.selectedSnippet.map { "Selection:\n\(String($0.prefix(1200)))\n" } ?? "")
        File content:
        \(file)
        Project memory: \(String(ctx.projectMemoryContext.prefix(2000)))
        To propose an SSH test for approval: <test_command>shell command</test_command>. Never claim it ran without evidence.
        Console: \(String(ctx.lastConsoleOutput.suffix(500)))
        """
    }

    // MARK: - Persistence & Migration

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Self.profilesKey)
        }
    }

    private func loadProfiles() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.profilesKey),
           let decoded = try? JSONDecoder().decode([AIProviderProfile].self, from: data) {
            profiles = decoded.map { hydratedProfile($0) }
        } else {
            profiles = migrateLegacyConfiguration()
            persistProfiles()
        }
        if let raw = defaults.string(forKey: Self.activeProfileKey),
           let id = UUID(uuidString: raw),
           profiles.contains(where: { $0.id == id }) {
            activeProfileID = id
        } else {
            activeProfileID = profiles.first?.id
        }
    }

    /// Converts the single-provider settings of v3.3 and earlier into a profile and moves
    /// the API key out of UserDefaults into the Keychain.
    private func migrateLegacyConfiguration() -> [AIProviderProfile] {
        let defaults = UserDefaults.standard
        let legacyKeys = ["3012.aiProvider", "3012.aiApiKey", "3012.aiModel", "3012.aiBaseURL"]
        let apiKey = (defaults.string(forKey: "3012.aiApiKey") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let providerRaw = defaults.string(forKey: "3012.aiProvider") ?? ""
        let model = (defaults.string(forKey: "3012.aiModel") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = (defaults.string(forKey: "3012.aiBaseURL") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        defer { legacyKeys.forEach { defaults.removeObject(forKey: $0) } }

        guard !apiKey.isEmpty else { return [] }

        let presetID: String
        switch providerRaw {
        case "Google Gemini":
            presetID = "gemini"
        case "Anthropic Claude":
            presetID = "anthropic"
        default:
            let host = baseURL.lowercased()
            if host.contains("deepseek") {
                presetID = "deepseek"
            } else if host.contains("openrouter") {
                presetID = "openrouter"
            } else if host.isEmpty || host.contains("api.openai.com") {
                presetID = "openai"
            } else {
                presetID = "custom"
            }
        }
        guard let preset = AIProviderPreset.preset(id: presetID) else { return [] }

        var profile = AIProviderProfile(preset: preset)
        if !baseURL.isEmpty { profile.baseURL = baseURL }
        let oldBuiltInDefaults: Set<String> = ["gemini-2.5-flash", "gpt-4o-mini", "claude-3-5-sonnet-latest"]
        if !model.isEmpty && !oldBuiltInDefaults.contains(model) {
            profile.selectionMode = .fixed
            profile.fixedModelID = model
        }
        KeychainVault.saveString(apiKey, forKey: profile.keychainAccount)
        return [profile]
    }

    // MARK: - Token Telemetry (#6)

    private func recordTokenTelemetry(
        projectPath: String?,
        providerName: String,
        modelID: String,
        promptText: String,
        outputText: String
    ) {
        let trimmedOutput = outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOutput.isEmpty else { return }

        let inputTokens = AITokenUsageStore.estimateTokens(for: promptText)
        let outputTokens = AITokenUsageStore.estimateTokens(for: trimmedOutput)
        let resolvedPath = projectPath ?? currentProjectPath
        let projectName = resolvedPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Workspace"

        let store = AITokenUsageStore()
        if let existingData = UserDefaults.standard.data(forKey: Self.tokenUsageStorageKey) {
            _ = store.decodeJSON(existingData)
        }
        let rec = store.record(
            projectName: projectName.isEmpty ? "Workspace" : projectName,
            providerName: providerName,
            modelID: modelID,
            inputTokens: inputTokens,
            outputTokens: outputTokens
        )
        if let encoded = store.encodeJSON() {
            UserDefaults.standard.set(encoded, forKey: Self.tokenUsageStorageKey)
        }
        NotificationCenter.default.post(name: Self.tokenUsageRecordedNotification, object: rec)
        onTokenUsageRecorded?(rec)
    }

    // MARK: - File Edit Extraction

    public static func extractFileEdits(
        from rawText: String,
        existingFileReader: (String) -> String?
    ) -> (String, [AgentProposedEdit]) {
        // 1. Parse and apply surgical <file_patch> SEARCH/REPLACE blocks first.
        let patchResult = AgentFilePatchEngine.extractAndApplyPatches(in: rawText, existingFileReader: existingFileReader)
        var stripped = patchResult.text
        var edits: [AgentProposedEdit] = patchResult.patches.map { patch in
            AgentProposedEdit(relativePath: patch.path, oldContent: patch.oldContent, newContent: patch.newContent)
        }

        // 2. Parse full-file <file_edit> blocks.
        let pattern = #"<file_edit\b[^>]*path\s*=\s*["']([^"']+)["'][^>]*>[ \t]*(?:\r?\n)?([\s\S]*?)(?:\r?\n[ \t]*)?</file_edit>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return (stripped.trimmingCharacters(in: .whitespacesAndNewlines), edits)
        }
        let nsText = stripped as NSString
        let matches = regex.matches(in: stripped, options: [], range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else {
            return (stripped.trimmingCharacters(in: .whitespacesAndNewlines), edits)
        }

        var fullEdits: [AgentProposedEdit] = []
        for match in matches.reversed() {
            let rawPath = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedPath = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
            guard !rawPath.hasPrefix("/"), WorkspaceManager.isSafeRelativeSyncPath(normalizedPath) else {
                continue
            }
            var code = nsText.substring(with: match.range(at: 2))
            // Unwrap accidental outer markdown code fence inside <file_edit>
            if code.hasPrefix("```") {
                var lines = code.components(separatedBy: "\n")
                if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
                if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
                code = lines.joined(separator: "\n")
            }
            let existing = existingFileReader(normalizedPath)
            fullEdits.insert(AgentProposedEdit(relativePath: normalizedPath, oldContent: existing, newContent: code), at: 0)
            if let swiftRange = Range(match.range, in: stripped) {
                stripped.replaceSubrange(swiftRange, with: "\n*Đề xuất cập nhật file `\(normalizedPath)` (xem bảng Diff bên dưới)*\n")
            }
        }
        edits.append(contentsOf: fullEdits)

        return (stripped.trimmingCharacters(in: .whitespacesAndNewlines), edits)
    }
}
