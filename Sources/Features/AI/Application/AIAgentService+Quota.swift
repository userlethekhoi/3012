import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    // MARK: - Profile Accessors

    public var activeProfile: AIProviderProfile? {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first
    }

    public var modelName: String {
        guard let profile = activeProfile else { return L10n.tr("Chưa cấu hình", "Not configured") }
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
        guard profile.format != .customPost else { return "" }
        if profile.presetID == CloudAccountCore.cloudPresetID {
            guard CloudAccountCore.isMatchingCloudGatewayBaseURL(
                profile.baseURL,
                configuredBaseURL: cloudBootstrapBaseURL
            ) else {
                return ""
            }
            return CloudAccountService.shared.sessionToken
        }
        if profile.presetID == "github_models" {
            guard CloudAccountCore.isAllowedGitHubModelsBaseURL(profile.baseURL) else {
                return ""
            }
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
        if profile.presetID == CloudAccountCore.cloudPresetID {
            return !apiKey(for: profile).isEmpty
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

    // MARK: - Smart Quota Fallback Recommendation

    public func isProfileReadyForFallback(_ profile: AIProviderProfile) -> Bool {
        isProfileReadyForRequest(profile)
    }

    private func isProfileFreeTier(_ profile: AIProviderProfile) -> Bool {
        if profile.presetID == CloudAccountCore.cloudPresetID {
            return false
        }
        let presetLower = profile.presetID.lowercased()
        let modelLower = profile.resolvedModelID.lowercased()
        let nameLower = profile.name.lowercased()
        return profile.allowKeylessAccess
            || profile.isLocal
            || profile.format == .appleOnDevice
            || presetLower.contains("free")
            || presetLower == "builtin_free_ai"
            || presetLower == "ai_horde_free"
            || presetLower == "github_models"
            || modelLower.contains(":free")
            || nameLower.contains("(free")
            || nameLower.contains("miễn phí")
    }

    func effectiveQuotaUsedFraction(for profile: AIProviderProfile) -> Double {
        if profile.presetID == CloudAccountCore.cloudPresetID,
           profile.format != .customPost,
           CloudAccountCore.isMatchingCloudGatewayBaseURL(
               profile.baseURL,
               configuredBaseURL: cloudBootstrapBaseURL
           ),
           let q = CloudAccountService.shared.quota {
            return max(
                max(q.dayRequestUsedFraction, q.dayTokenUsedFraction),
                max(q.monthRequestUsedFraction, q.monthTokenUsedFraction)
            )
        }
        let status = AIQuotaTrackerService.shared.status(for: profile, localAccounts: localAuth.accounts)
        if status.policy.isUnlimitedLocal {
            return 0.0
        }
        return max(status.primarySummary.usedFraction ?? 0.0, status.weeklySummary.usedFraction ?? 0.0)
    }

    func isolationBoundaryID(for profile: AIProviderProfile, isBusiness: Bool) -> String? {
        guard isBusiness else { return nil }
        if let localWS = profile.localWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines), !localWS.isEmpty {
            return localWS
        }
        if let codexWS = profile.codexWorkspaceID?.trimmingCharacters(in: .whitespacesAndNewlines), !codexWS.isEmpty {
            return codexWS
        }
        return profile.id.uuidString
    }

    public func evaluateQuotaFallback(
        errorText: String? = nil,
        for failedProfile: AIProviderProfile? = nil,
        excluding failedBackupIDs: Set<UUID> = []
    ) {
        guard let active = failedProfile ?? activeProfile else {
            quotaFallbackRecommendation = nil
            return
        }
        let activeUsedFraction = effectiveQuotaUsedFraction(for: active)
        let activeIsBusiness = isProfileBusinessIsolated(active)
        let activeBoundaryID = isolationBoundaryID(for: active, isBusiness: activeIsBusiness)
        let candidates: [AIQuotaFallbackCandidate] = profiles
            .filter { !failedBackupIDs.contains($0.id) }
            .map { profile in
            let usedFraction = effectiveQuotaUsedFraction(for: profile)
            let resolvedModel = profile.resolvedModelID.isEmpty ? profile.name : profile.resolvedModelID
            let candidateIsBusiness = isProfileBusinessIsolated(profile)
            return AIQuotaFallbackCandidate(
                profileID: profile.id,
                displayName: profile.name,
                modelID: resolvedModel,
                isBusiness: candidateIsBusiness,
                isFreeTier: isProfileFreeTier(profile),
                usedFraction: usedFraction,
                isReady: isProfileReadyForFallback(profile),
                isolationBoundaryID: isolationBoundaryID(for: profile, isBusiness: candidateIsBusiness)
            )
        }
        let isVI = (AppLanguage.current == .vietnamese)
        quotaFallbackRecommendation = AIQuotaFallbackCore.recommendFallback(
            activeProfileID: active.id,
            activeIsBusiness: activeIsBusiness,
            activeUsedFraction: activeUsedFraction,
            errorText: errorText,
            candidates: candidates,
            isVietnamese: isVI,
            activeIsolationBoundaryID: activeBoundaryID
        )
    }

    public func dismissQuotaFallbackRecommendation() {
        quotaFallbackRecommendation = nil
    }

    func quotaErrorContext(for error: Error, fallbackText: String) -> String {
        let statusCode = (error as? AIProviderError)?.statusCode
        let codeHint = (statusCode == 429) ? " HTTP 429 rate limit" : ""
        return "\(error.localizedDescription)\(codeHint)\n\(fallbackText)"
    }

    func resolveOutboundAuth(for profile: AIProviderProfile) async throws -> (apiKey: String, extraHeaders: [String: String]) {
        if profile.presetID == CloudAccountCore.cloudPresetID {
            let directKey = apiKey(for: profile)
            let matchesGateway = (profile.format != .customPost)
                && CloudAccountCore.isMatchingCloudGatewayBaseURL(
                    profile.baseURL,
                    configuredBaseURL: cloudBootstrapBaseURL
                )
            guard !directKey.isEmpty else {
                let manualKey = (KeychainVault.loadString(forKey: profile.keychainAccount) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if manualKey.isEmpty && !matchesGateway {
                    throw AIProviderError.unavailable(L10n.tr(
                        "Cấu hình 3012 Cloud này đang dùng Custom POST hoặc Base URL không khớp máy chủ 3012 Cloud hiện tại. Không tự động gửi token phiên.",
                        "This 3012 Cloud profile uses Custom POST or a Base URL that does not match the configured 3012 Cloud server. Refusing to auto-send your session token."
                    ))
                }
                throw AIProviderError.unavailable(L10n.tr(
                    "Vui lòng đăng nhập tài khoản 3012 Cloud trong Cài đặt để dùng 3012 Cloud AI.",
                    "Please sign in to your 3012 Cloud account in Settings to use 3012 Cloud AI."
                ))
            }
            let headers: [String: String] = matchesGateway
                ? ["X-3012-Device-ID": CloudAccountService.shared.deviceID]
                : [:]
            return (directKey, headers)
        }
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
        if hydrated.format == .chatgptLocalOAuth || hydrated.format == .githubCopilot || hydrated.presetID == CloudAccountCore.cloudPresetID || (hydrated.localAccountID != nil && apiKey(for: hydrated).isEmpty) {
            do {
                resolvedAuth = try await resolveOutboundAuth(for: hydrated)
            } catch {
                return .failure(.unavailable(error.localizedDescription))
            }
        } else {
            let key = apiKey(for: hydrated)
            if hydrated.requiresAPIKey && key.isEmpty {
                return .failure(.unavailable(L10n.tr("Cấu hình \(hydrated.name) chưa có API Key.", "Profile {0} is missing an API key.", values: ["\(hydrated.name)"])))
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
            return .failure(.unavailable(L10n.tr("Chưa xác định được model cho \(hydrated.name).", "Could not resolve model ID for {0}.", values: ["\(hydrated.name)"])))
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
                enablePromptCaching: hydrated.enablePromptCaching,
                reasoningEffort: reasoningEffort,
                quotaAccountKey: AIQuotaTrackerService.shared.accountKey(for: hydrated)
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
        let primaryIsolated = isProfileBusinessIsolated(primary)
        let primaryBoundary = isolationBoundaryID(for: primary, isBusiness: primaryIsolated)
        return await collectSingleCompletionPinned(
            profileID: primary.id,
            expectedBusinessIsolated: primaryIsolated,
            expectedIsolationBoundaryID: primaryBoundary,
            systemPrompt: systemPrompt,
            history: history
        )
    }

    /// Collects a full completion pinned to an originating profile and isolation boundary,
    /// aborting safely if the pinned profile disappears or its Business/Personal isolation boundary changes.
    public func collectSingleCompletionPinned(
        profileID: UUID,
        expectedBusinessIsolated: Bool,
        expectedIsolationBoundaryID: String? = nil,
        systemPrompt: String,
        history: [AIChatTurn]
    ) async -> Result<(text: String, modelLabel: String, switchedFrom: String?), AIProviderError> {
        func verifyBoundaryInvariant() -> Result<AIProviderProfile, AIProviderError> {
            guard let pinned = self.profile(id: profileID) else {
                return .failure(.unavailable(L10n.tr(
                    "Hồ sơ AI đã ghim không còn tồn tại; đã dừng an toàn.",
                    "Pinned AI profile is no longer available; aborted safely."
                )))
            }
            let currentIsolated = isProfileBusinessIsolated(pinned)
            let currentBoundary = isolationBoundaryID(for: pinned, isBusiness: currentIsolated)
            guard currentIsolated == expectedBusinessIsolated else {
                return .failure(.unavailable(L10n.tr(
                    "Ranh giới cách ly Workspace Business/Personal đã thay đổi; đã dừng an toàn.",
                    "Business/Personal workspace isolation boundary changed; aborted safely."
                )))
            }
            if expectedBusinessIsolated,
               let expectedIsolationBoundaryID,
               currentBoundary != expectedIsolationBoundaryID {
                return .failure(.unavailable(L10n.tr(
                    "Workspace Business đã thay đổi trong lúc chạy; đã dừng an toàn.",
                    "Business workspace boundary changed mid-run; aborted safely."
                )))
            }
            return .success(pinned)
        }

        let primary: AIProviderProfile
        switch verifyBoundaryInvariant() {
        case .failure(let err):
            return .failure(err)
        case .success(let resolved):
            primary = resolved
        }

        var candidateIDs: [UUID] = [primary.id]
        if enableAutoFallback && !expectedBusinessIsolated {
            let backups = AIFallbackPolicy.fallbackCandidates(
                excluding: primary.id,
                available: profiles.map { (id: $0.id, isEligible: isProfileReadyForRequest($0) && !isProfileBusinessIsolated($0)) }
            )
            candidateIDs.append(contentsOf: backups.prefix(2))
        }

        var primaryError: Error? = nil
        var lastError: Error = AIProviderError.emptyResponse
        for (idx, candidateID) in candidateIDs.enumerated() {
            if Task.isCancelled { return .failure(.unavailable("Cancelled")) }
            if case .failure(let boundaryErr) = verifyBoundaryInvariant() {
                return .failure(boundaryErr)
            }
            if idx > 0 {
                guard let backupProfile = self.profile(id: candidateID),
                      !isProfileBusinessIsolated(backupProfile) else {
                    continue
                }
            }
            let prepared = await streamDirectTurn(profileID: candidateID, systemPrompt: systemPrompt, history: history)
            switch prepared {
            case .failure(let err):
                if idx == 0 { primaryError = err }
                lastError = err
                if idx == 0 && (!enableAutoFallback || expectedBusinessIsolated) { return .failure(err) }
                continue
            case .success(let req):
                var acc = ""
                do {
                    for try await chunk in req.stream {
                        if Task.isCancelled { return .failure(.unavailable("Cancelled")) }
                        acc += chunk
                    }
                    if case .failure(let boundaryErr) = verifyBoundaryInvariant() {
                        return .failure(boundaryErr)
                    }
                    guard !acc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw AIProviderError.emptyResponse
                    }
                    let historyPromptText = history.map(\.text).joined(separator: "\n")
                    recordTokenTelemetry(
                        projectPath: currentProjectPath,
                        providerName: req.profileName,
                        modelID: req.modelLabel,
                        promptText: systemPrompt + "\n" + historyPromptText,
                        outputText: acc,
                        profileID: candidateID
                    )
                    let switched = idx > 0 ? primary.name : nil
                    return .success((acc, "\(req.profileName) • \(req.modelLabel)", switched))
                } catch {
                    if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                        return .failure(.unavailable("Cancelled"))
                    }
                    if idx == 0 { primaryError = error }
                    lastError = error
                    let code = (error as? AIProviderError)?.statusCode
                    let canContinue = (idx > 0 && acc.isEmpty)
                        || AIFallbackPolicy.shouldFallback(statusCode: code, errorMessage: error.localizedDescription)
                    if enableAutoFallback && !expectedBusinessIsolated
                        && canContinue
                        && idx + 1 < candidateIDs.count {
                        continue
                    }
                    let reported = primaryError ?? error
                    if let aiErr = reported as? AIProviderError {
                        return .failure(aiErr)
                    }
                    return .failure(.unavailable(reported.localizedDescription))
                }
            }
        }
        let reported = primaryError ?? lastError
        if let aiErr = reported as? AIProviderError {
            return .failure(aiErr)
        }
        return .failure(.unavailable(reported.localizedDescription))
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
}
