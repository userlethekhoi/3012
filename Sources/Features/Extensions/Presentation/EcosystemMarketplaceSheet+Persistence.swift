import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

extension EcosystemMarketplaceSheet {
    // MARK: - Persistence (Non-Secret UserDefaults + Secret KeychainVault)

    func loadPersistedNonSecretConfigs() {
        if let data = UserDefaults.standard.data(forKey: Self.gatewayConfigDefaultsKey),
           let cfg = try? JSONDecoder().decode(AIGatewayConfig.self, from: data) {
            gatewayDisplayName = cfg.displayName.isEmpty ? "Custom AI Gateway" : cfg.displayName
            if cfg.baseURLString.isEmpty || AIGatewayConnectorCore.normalizeBaseURL(cfg.baseURLString) != nil {
                gatewayBaseURL = cfg.baseURLString
            }
            gatewayDefaultModel = cfg.defaultModel
            if let org = cfg.organizationID, !ecosystemContainsControlOrNewline(org) {
                gatewayOrgID = org
            }
        }
        hasStoredGatewayKey = !(KeychainVault.loadString(forKey: Self.gatewayKeychainKey) ?? "").isEmpty

        if let savedBroker = UserDefaults.standard.string(forKey: Self.sandboxBrokerURLDefaultsKey),
           savedBroker.isEmpty || CloudSandboxConnectorCore.buildEndpointURL(baseURL: savedBroker, pathSuffix: "/v1/sandboxes") != nil {
            sandboxBrokerURL = savedBroker
        }
        if let savedRegion = UserDefaults.standard.string(forKey: Self.sandboxRegionDefaultsKey),
           CloudSandboxConnectorCore.isValidRegion(savedRegion) {
            sandboxRegion = savedRegion
        }
        let savedTTL = UserDefaults.standard.integer(forKey: Self.sandboxTTLDefaultsKey)
        if savedTTL >= 15 && savedTTL <= 240 {
            sandboxTTLMinutes = savedTTL
        }
        if let savedTpl = UserDefaults.standard.string(forKey: Self.sandboxTemplateDefaultsKey),
           let parsedTpl = SandboxTemplateKind(rawValue: savedTpl) {
            selectedSandboxTemplate = parsedTpl
        }
        hasStoredSandboxToken = !(KeychainVault.loadString(forKey: Self.sandboxKeychainKey) ?? "").isEmpty

        if let savedRemoteCatalog = UserDefaults.standard.string(forKey: Self.marketplaceRemoteURLDefaultsKey),
           savedRemoteCatalog.isEmpty || ecosystemIsSafePublicHTTPSURL(savedRemoteCatalog) {
            remoteCatalogURL = savedRemoteCatalog
        }
    }

    func persistGatewayNonSecretConfig() {
        let rawOrg = gatewayOrgID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOrg = (!rawOrg.isEmpty && !ecosystemContainsControlOrNewline(rawOrg)) ? rawOrg : nil

        let trimmedBase = gatewayBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let persistedBaseURL: String
        if trimmedBase.isEmpty {
            persistedBaseURL = ""
        } else if let validNormalized = AIGatewayConnectorCore.normalizeBaseURL(trimmedBase) {
            persistedBaseURL = validNormalized
        } else if let prevData = UserDefaults.standard.data(forKey: Self.gatewayConfigDefaultsKey),
                  let prevCfg = try? JSONDecoder().decode(AIGatewayConfig.self, from: prevData),
                  prevCfg.baseURLString.isEmpty || AIGatewayConnectorCore.normalizeBaseURL(prevCfg.baseURLString) != nil {
            persistedBaseURL = prevCfg.baseURLString
        } else {
            persistedBaseURL = ""
        }

        let cleanName = gatewayDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cfg = AIGatewayConfig(
            displayName: (cleanName.isEmpty || ecosystemContainsControlOrNewline(cleanName)) ? "Custom AI Gateway" : cleanName,
            baseURLString: persistedBaseURL,
            defaultModel: gatewayDefaultModel.trimmingCharacters(in: .whitespacesAndNewlines),
            organizationID: cleanOrg
        )
        if let encoded = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(encoded, forKey: Self.gatewayConfigDefaultsKey)
        }
    }

    func persistSandboxNonSecretConfig() {
        let trimmedBroker = sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBroker.isEmpty {
            UserDefaults.standard.set("", forKey: Self.sandboxBrokerURLDefaultsKey)
        } else if CloudSandboxConnectorCore.buildEndpointURL(baseURL: trimmedBroker, pathSuffix: "/v1/sandboxes") != nil {
            UserDefaults.standard.set(trimmedBroker, forKey: Self.sandboxBrokerURLDefaultsKey)
        }
        let cleanRegion = sandboxRegion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if CloudSandboxConnectorCore.isValidRegion(cleanRegion) {
            UserDefaults.standard.set(cleanRegion, forKey: Self.sandboxRegionDefaultsKey)
        }
        UserDefaults.standard.set(sandboxTTLMinutes, forKey: Self.sandboxTTLDefaultsKey)
        UserDefaults.standard.set(selectedSandboxTemplate.rawValue, forKey: Self.sandboxTemplateDefaultsKey)
    }

    // MARK: - Actions: Tab 0 AI Gateway (#39)

    private func resolveGatewayToken() -> String {
        let draft = gatewayAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty {
            return draft
        }
        return (KeychainVault.loadString(forKey: Self.gatewayKeychainKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func saveGatewayKeyAndConfig() {
        persistGatewayNonSecretConfig()
        let draft = gatewayAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else {
            errorNotice = L10n.tr("Nhập API Key trước khi lưu vào Keychain.", "Enter an API Key before saving to Keychain.")
            return
        }
        guard !ecosystemContainsControlOrNewline(draft), draft.count <= 4096 else {
            errorNotice = L10n.tr("API Key chứa ký tự điều khiển không hợp lệ.", "API Key contains invalid control characters.")
            return
        }
        KeychainVault.saveString(draft, forKey: Self.gatewayKeychainKey)
        gatewayAPIKeyDraft = ""
        hasStoredGatewayKey = true
        errorNotice = nil
        actionNotice = L10n.tr("Đã lưu API Key an toàn vào iOS Keychain.", "Saved API Key securely to iOS Keychain.")
    }

    func clearGatewayKey() {
        KeychainVault.delete(forKey: Self.gatewayKeychainKey)
        gatewayAPIKeyDraft = ""
        hasStoredGatewayKey = false
        errorNotice = nil
        actionNotice = L10n.tr("Đã xóa API Key khỏi iOS Keychain.", "Cleared API Key from iOS Keychain.")
    }

    func checkGatewayQuotaAndModels() {
        persistGatewayNonSecretConfig()
        let token = resolveGatewayToken()
        guard let quotaReq = AIGatewayConnectorCore.buildQuotaRequest(baseURL: gatewayBaseURL, bearerToken: token),
              let modelsReq = AIGatewayConnectorCore.buildModelsRequest(baseURL: gatewayBaseURL, bearerToken: token) else {
            errorNotice = L10n.tr(
                "Cần Base URL HTTPS công khai và Bearer API Key hợp lệ.",
                "Provide a valid public HTTPS Base URL and Bearer API Key."
            )
            return
        }

        let cleanOrg = gatewayOrgID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanOrg.isEmpty && ecosystemContainsControlOrNewline(cleanOrg) {
            errorNotice = L10n.tr("Organization ID chứa ký tự điều khiển không hợp lệ.", "Organization ID contains invalid control characters.")
            return
        }
        var quotaHeaders = quotaReq.headers
        var modelsHeaders = modelsReq.headers
        if !cleanOrg.isEmpty {
            quotaHeaders["OpenAI-Organization"] = cleanOrg
            modelsHeaders["OpenAI-Organization"] = cleanOrg
        }

        gatewayFetchTask?.cancel()
        gatewayFetchRunID &+= 1
        let runID = gatewayFetchRunID
        isCheckingGateway = true
        errorNotice = nil
        actionNotice = nil

        gatewayFetchTask = Task { @MainActor in
            defer {
                if gatewayFetchRunID == runID {
                    isCheckingGateway = false
                    gatewayFetchTask = nil
                }
            }

            var fetchedModels: [String] = []
            var fetchedQuota: AIGatewayQuotaSnapshot? = nil
            var firstError: Error? = nil

            do {
                let (_, modelsData) = try await EcosystemHTTPClient.sendRequest(
                    urlString: modelsReq.urlString,
                    method: "GET",
                    headers: modelsHeaders,
                    maxResponseBytes: EcosystemHTTPClient.defaultMaxResponseBytes
                )
                fetchedModels = AIGatewayConnectorCore.parseModelsList(modelsData)
            } catch {
                firstError = error
            }

            guard !Task.isCancelled, gatewayFetchRunID == runID else { return }

            do {
                let (_, quotaData) = try await EcosystemHTTPClient.sendRequest(
                    urlString: quotaReq.urlString,
                    method: "GET",
                    headers: quotaHeaders,
                    maxResponseBytes: EcosystemHTTPClient.defaultMaxResponseBytes
                )
                fetchedQuota = AIGatewayConnectorCore.parseQuotaSnapshot(quotaData)
            } catch {
                if firstError == nil && fetchedModels.isEmpty {
                    firstError = error
                }
            }

            guard !Task.isCancelled, gatewayFetchRunID == runID else { return }

            if let quota = fetchedQuota {
                gatewayQuota = quota
                if fetchedModels.isEmpty && !quota.availableModels.isEmpty {
                    fetchedModels = quota.availableModels
                }
            }
            if !fetchedModels.isEmpty {
                gatewayModels = fetchedModels
                if gatewayDefaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let firstModel = fetchedModels.first {
                    gatewayDefaultModel = firstModel
                    persistGatewayNonSecretConfig()
                }
            }

            if fetchedQuota != nil || !fetchedModels.isEmpty {
                actionNotice = L10n.tr(
                    "Kết nối Gateway thành công (\(fetchedModels.count) model).",
                    "Gateway verified ({0} model(s) discovered).", values: ["\(fetchedModels.count)"])
            } else if let err = firstError {
                errorNotice = err.localizedDescription
            } else {
                errorNotice = L10n.tr("Không đọc được dữ liệu quota hoặc danh sách model.", "Could not parse quota or model list from gateway.")
            }
        }
    }

    func applyGatewayToAIAgent() {
        persistGatewayNonSecretConfig()
        guard let openAIBase = AIGatewayConnectorCore.openAICompatibleBaseURL(fromBaseURL: gatewayBaseURL) else {
            errorNotice = L10n.tr("URL AI Gateway phải là HTTPS công khai hợp lệ.", "AI Gateway URL must be a valid public HTTPS URL.")
            return
        }
        let token = resolveGatewayToken()
        guard !token.isEmpty, !ecosystemContainsControlOrNewline(token), token.count <= 4096 else {
            errorNotice = L10n.tr("Hãy nhập hoặc lưu API Key hợp lệ trước khi áp dụng vào AI Agent.", "Enter or save a valid API Key before applying to AI Agent.")
            return
        }

        // Persist API key strictly into KeychainVault if user typed it without tapping Save Key first
        if !gatewayAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            KeychainVault.saveString(token, forKey: Self.gatewayKeychainKey)
            gatewayAPIKeyDraft = ""
            hasStoredGatewayKey = true
        }

        let cleanName = gatewayDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let profileName = (cleanName.isEmpty || ecosystemContainsControlOrNewline(cleanName)) ? "Custom AI Gateway" : cleanName
        let cleanModel = gatewayDefaultModel.trimmingCharacters(in: .whitespacesAndNewlines)

        let existingID: UUID? = {
            if let savedStr = UserDefaults.standard.string(forKey: Self.gatewayLinkedProfileDefaultsKey),
               let savedUUID = UUID(uuidString: savedStr),
               let linked = aiService.profile(id: savedUUID),
               linked.presetID == "custom" {
                return savedUUID
            }
            return aiService.profiles.first(where: {
                $0.presetID == "custom"
                    && $0.format == .openAICompatible
                    && $0.baseURL.lowercased() == openAIBase.lowercased()
            })?.id
        }()

        let targetID: UUID
        if let existingID {
            targetID = existingID
        } else if let customPreset = AIProviderPreset.preset(id: "custom") {
            targetID = aiService.addProfile(preset: customPreset)
        } else {
            errorNotice = L10n.tr("Không tìm thấy preset AI tùy chỉnh.", "Custom AI provider preset not found.")
            return
        }

        guard var profile = aiService.profile(id: targetID) else {
            errorNotice = L10n.tr("Không thể cập nhật cấu hình AI Agent.", "Could not load target AI Agent profile.")
            return
        }

        let baseURLChanged = profile.baseURL.lowercased() != openAIBase.lowercased()
        profile.name = profileName
        profile.format = .openAICompatible
        profile.baseURL = openAIBase
        if !cleanModel.isEmpty {
            profile.selectionMode = .fixed
            profile.fixedModelID = cleanModel
        } else {
            profile.selectionMode = .latestFlagship
            profile.fixedModelID = ""
        }
        if !gatewayModels.isEmpty {
            profile.cachedModels = gatewayModels.map { AIModelInfo(id: $0) }
            profile.lastModelRefresh = Date()
        } else if baseURLChanged {
            profile.cachedModels = []
            profile.lastModelRefresh = nil
        }

        aiService.updateProfile(profile)
        aiService.setAPIKey(token, for: profile.id)
        aiService.setActiveProfile(profile.id)
        UserDefaults.standard.set(profile.id.uuidString, forKey: Self.gatewayLinkedProfileDefaultsKey)

        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã cấu hình & kích hoạt '\(profileName)' làm AI Agent chính (\(openAIBase)).",
            "Configured & activated '{0}' as active AI Agent ({1}).", values: ["\(profileName)", "\(openAIBase)"])
    }
}
