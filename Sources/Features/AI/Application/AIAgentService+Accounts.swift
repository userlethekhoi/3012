import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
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
            ) || (previousFormat != .chatgptLocalOAuth && (targetWS?.classification == .business || targetWS?.classification == .edu))
            if needsFreshThread {
                clearPromptQueue()
                flushHistoryToDisk()
            }

            setActiveProfile(value.id)
            if needsFreshThread {
                createNewSession()
            }
            ensureActiveSessionMatchesBoundary(for: value)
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
                    symbol: "chevron.left.forwardslash.chevron.right",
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
            } else {
                setAPIKey("", for: value.id)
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
            } else {
                setAPIKey("", for: value.id)
            }
            setActiveProfile(value.id)
            _ = await refreshModels(for: value.id, announceChanges: false)
        }
    }

    public func switchLocalChatGPTWorkspace(accountID: UUID, toWorkspaceID targetID: String) async {
        stopGenerating()
        clearPromptQueue()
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
        clearPromptQueue()
        localAuth.signOut(accountID: accountID)
        let boundIDs = profiles.filter { $0.localAccountID == accountID }.map(\.id)
        for pid in boundIDs {
            deleteProfile(id: pid)
        }
        if wasActive {
            ensureActiveSessionMatchesBoundary()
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
            let selectedCodexWS = codexAccount.workspaceCatalog?.workspaces.first(where: { $0.id == workspaceID })
            let codexClass = classifyCodexWorkspace(
                workspace: selectedCodexWS,
                planType: codexAccount.status?.account?.planType
            )
            value.localWorkspaceKind = codexClass.rawValue
            value.localWorkspaceName = selectedCodexWS?.name ?? codexAccount.status?.account?.workspaceName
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
                clearPromptQueue()
                flushHistoryToDisk()
            }
            setActiveProfile(value.id)
            if previousWorkspaceID != workspaceID && !messages.isEmpty {
                createNewSession()
            }
            ensureActiveSessionMatchesBoundary(for: value)
            codexAccount.errorMessage = nil
        } catch { codexAccount.errorMessage = error.localizedDescription }
    }

    func switchCodexWorkspace(to id: String) async {
        guard !isThinking else { return }
        clearPromptQueue()
        do {
            try await codexAccount.switchWorkspace(to: id)
            flushHistoryToDisk()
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
        clearPromptQueue()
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
}
