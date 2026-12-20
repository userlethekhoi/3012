import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    @discardableResult
    public func addProfile(fromFreeLLM entry: FreeLLMProviderEntry) -> UUID {
        if entry.id == "kilo-gateway" {
            return ensureBuiltInFreeAIProfile(activate: true)
        }
        if entry.id == "ai-horde" {
            return ensureBuiltInBackupAIHordeProfile(activate: true)
        }
        let isKeyless = entry.requiresNoKeyOrSignup
        let slugPresetID = "freellm_\(entry.id)"
        let defaultModel = entry.defaultModelID
        let filterHint = defaultModel.lowercased().contains(":free") ? ":free" : ""
        let dynamicPreset = AIProviderPreset(
            id: slugPresetID,
            name: entry.name,
            format: .openAICompatible,
            baseURL: entry.baseURL,
            requiresAPIKey: !isKeyless,
            isLocal: false,
            symbol: isKeyless ? "terminal" : "cloud",
            defaultModelFilter: filterHint,
            note: entry.rateLimit
        )
        var profile = AIProviderProfile(preset: dynamicPreset)
        profile.allowKeylessAccess = isKeyless
        if let brand = AIProviderBrand.provider(entry.id) {
            profile.brandID = brand.rawValue
        }
        let sameCount = profiles.filter { $0.presetID == slugPresetID }.count
        if sameCount > 0 {
            profile.name = "\(entry.name) \(sameCount + 1)"
        }
        if !entry.models.isEmpty {
            profile.cachedModels = entry.models.map { AIModelInfo(id: $0, displayName: $0) }
        }
        if !defaultModel.isEmpty {
            profile.selectionMode = .fixed
            profile.fixedModelID = defaultModel
        }
        profiles.append(profile)
        if isKeyless,
           let anonKey = entry.anonymousKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !anonKey.isEmpty {
            KeychainVault.saveString(anonKey, forKey: profile.keychainAccount)
        }
        persistProfiles()
        setActiveProfile(profile.id)
        return profile.id
    }

    @discardableResult
    public func addProfile(preset: AIProviderPreset) -> UUID {
        var profile = AIProviderProfile(preset: preset)
        if preset.id == CloudAccountCore.cloudPresetID {
            profile.baseURL = CloudAccountCore.aiGatewayBaseURL(baseURL: cloudBootstrapBaseURL)
        }
        let sameCount = profiles.filter { $0.presetID == preset.id }.count
        if sameCount > 0 { profile.name = "\(preset.name) \(sameCount + 1)" }
        profiles.append(profile)
        saveCustomHeaderSecrets(from: profile)
        persistProfiles()
        setActiveProfile(profile.id)
        return profile.id
    }

    public func updateProfile(_ updated: AIProviderProfile) {
        guard let idx = profiles.firstIndex(where: { $0.id == updated.id }) else { return }
        saveCustomHeaderSecrets(from: updated)
        guard profiles[idx] != updated else { return }
        profiles[idx] = updated
        persistProfiles()
        if updated.id == activeProfileID {
            ensureActiveSessionMatchesBoundary(for: updated)
        }
    }

    public func deleteProfile(id: UUID) {
        let deletedProfile = self.profile(id: id)
        let previousActive = activeProfile
        let deletedWasActive = (previousActive?.id == id || activeProfileID == id)
        if let profile = deletedProfile {
            KeychainVault.delete(forKey: profile.keychainAccount)
            KeychainVault.delete(forKey: profile.customHeadersKeychainAccount)
        }
        profiles.removeAll { $0.id == id }
        lastRefreshMessage[id] = nil
        persistProfiles()
        if deletedWasActive || !profiles.contains(where: { $0.id == activeProfileID }) {
            let nextProfile = profiles.first
            let prevRef = previousActive ?? deletedProfile
            let prevIsolated = prevRef.map { isProfileBusinessIsolated($0) } ?? false
            let nextIsolated = nextProfile.map { isProfileBusinessIsolated($0) } ?? false
            let prevWS = prevRef?.localWorkspaceID ?? prevRef?.codexWorkspaceID
            let nextWS = nextProfile?.localWorkspaceID ?? nextProfile?.codexWorkspaceID
            let crossesBoundary = (prevIsolated != nextIsolated)
                || (prevIsolated && (prevRef?.id != nextProfile?.id || prevWS != nextWS))
                || ((prevWS != nextWS) && (prevWS != nil || nextWS != nil))
            if deletedWasActive {
                stopGenerating()
            }
            if crossesBoundary {
                clearPromptQueue()
                flushHistoryToDisk()
            }
            if let fallbackID = nextProfile?.id {
                activeProfileID = nil
                setActiveProfile(fallbackID)
            } else {
                activeProfileID = nil
            }
            if crossesBoundary {
                ensureActiveSessionMatchesBoundary()
            }
        }
    }

    public func setActiveProfile(_ id: UUID) {
        guard let next = profiles.first(where: { $0.id == id }) else { return }
        let previous = activeProfile
        var crossedBoundary = false
        if let previous, previous.id != next.id {
            let prevIsolated = isProfileBusinessIsolated(previous)
            let nextIsolated = isProfileBusinessIsolated(next)
            let prevWorkspaceID = previous.localWorkspaceID ?? previous.codexWorkspaceID
            let nextWorkspaceID = next.localWorkspaceID ?? next.codexWorkspaceID
            let crossesWorkspace = (prevWorkspaceID != nextWorkspaceID)
                && (prevWorkspaceID != nil || nextWorkspaceID != nil)
            let crossesIsolationBoundary = (prevIsolated != nextIsolated)
                || (prevIsolated && nextIsolated && (previous.id != next.id || prevWorkspaceID != nextWorkspaceID))
                || crossesWorkspace
            if crossesIsolationBoundary {
                crossedBoundary = true
                stopGenerating()
                clearPromptQueue()
                flushHistoryToDisk()
            }
        }

        activeProfileID = id
        quotaFallbackRecommendation = nil

        if next.format == .chatgptLocalOAuth,
           let acctID = next.localAccountID,
           let wsID = next.localWorkspaceID,
           !wsID.isEmpty,
           localAuth.account(id: acctID)?.selectedWorkspaceID != wsID {
            do {
                _ = try localAuth.switchChatGPTWorkspace(accountID: acctID, toWorkspaceID: wsID)
            } catch {
                localAuth.errorMessage = error.localizedDescription
            }
        }
        if crossedBoundary {
            ensureActiveSessionMatchesBoundary(for: next)
        }
        prewarmActiveProviderConnection()
    }

    public func prewarmActiveProviderConnection() {
        guard let active = activeProfile else { return }
        switch active.format {
        case .chatgptLocalOAuth:
            AIProviderClient.prewarmConnection(baseURLString: "https://chatgpt.com")
        case .githubCopilot:
            let base = active.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            AIProviderClient.prewarmConnection(baseURLString: base.isEmpty ? "https://api.githubcopilot.com" : base)
        case .customPost:
            let endpoint = active.customPostConfig?.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let target = endpoint.isEmpty ? active.baseURL : endpoint
            AIProviderClient.prewarmConnection(baseURLString: target)
        case .appleOnDevice, .codexAccount:
            return
        case .openAICompatible, .openAIResponses, .anthropic, .gemini:
            AIProviderClient.prewarmConnection(baseURLString: active.baseURL)
        }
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
            || profile.presetID == CloudAccountCore.cloudPresetID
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
            if latest.presetID == "builtin_free_ai" && models.isEmpty {
                latest.cachedModels = FreeLLMDirectoryCore.kiloFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
            } else if latest.presetID == "ai_horde_free" && models.isEmpty {
                latest.cachedModels = FreeLLMDirectoryCore.aiHordeFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
            } else {
                latest.cachedModels = models
            }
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
               previousModel != resolved, !resolved.isEmpty, profileID == activeProfile?.id,
               hasActiveUserMessages {
                messages.append(AIChatMessage(
                    role: .system,
                    text: L10n.tr("\(latest.name) có model mới hơn: \(resolved) — đã tự động chuyển từ \(previousModel).", "{0} switched automatically to the newer model {1} from {2}.", values: ["\(latest.name)", "\(resolved)", "\(previousModel)"])
                ))
            }
            return true
        } catch {
            if var latest = self.profile(id: profileID), latest.cachedModels.isEmpty {
                if latest.presetID == "builtin_free_ai" {
                    latest.cachedModels = FreeLLMDirectoryCore.kiloFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
                    updateProfile(latest)
                } else if latest.presetID == "ai_horde_free" {
                    latest.cachedModels = FreeLLMDirectoryCore.aiHordeFallbackModels.map { AIModelInfo(id: $0, displayName: $0) }
                    updateProfile(latest)
                }
            }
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
}
