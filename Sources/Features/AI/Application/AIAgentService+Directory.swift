import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    // MARK: - Built-In Zero-Key Free AI & Live Free-LLM Directory

    @discardableResult
    public func ensureBuiltInFreeAIProfile(activate: Bool = true) -> UUID {
        if let existing = profiles.first(where: { $0.presetID == "builtin_free_ai" }) {
            if activate {
                setActiveProfile(existing.id)
            }
            return existing.id
        }
        let preset = AIProviderPreset.preset(id: "builtin_free_ai")
            ?? AIProviderPreset(
                id: "builtin_free_ai",
                name: "Kilo AI Gateway (Free • 0 Key)",
                format: .openAICompatible,
                baseURL: FreeLLMDirectoryCore.kiloGatewayBaseURL,
                requiresAPIKey: false,
                isLocal: false,
                symbol: "terminal",
                defaultModelFilter: ":free, kilo-auto/free, openrouter/free",
                note: "Sẵn dùng ngay không cần API Key hay đăng ký (Kilo AI Gateway • 200 lượt/giờ)"
            )
        let profile = AIProviderProfile(preset: preset)
        profiles.insert(profile, at: 0)
        persistProfiles()
        if activate {
            setActiveProfile(profile.id)
        }
        return profile.id
    }

    @discardableResult
    public func ensureBuiltInBackupAIHordeProfile(activate: Bool = false) -> UUID {
        if let existing = profiles.first(where: { $0.presetID == "ai_horde_free" }) {
            if activate {
                setActiveProfile(existing.id)
            }
            return existing.id
        }
        let preset = AIProviderPreset.preset(id: "ai_horde_free")
            ?? AIProviderPreset(
                id: "ai_horde_free",
                name: "AI Horde Free (Dự phòng • 0 Key)",
                format: .openAICompatible,
                baseURL: FreeLLMDirectoryCore.aiHordeBaseURL,
                requiresAPIKey: false,
                isLocal: false,
                symbol: "server.rack",
                defaultModelFilter: "",
                note: "Cụm cộng đồng miễn phí không cần API Key (dự phòng tự động)"
            )
        let profile = AIProviderProfile(preset: preset)
        profiles.append(profile)
        persistProfiles()
        if activate {
            setActiveProfile(profile.id)
        }
        return profile.id
    }

    func loadCachedFreeLLMDirectory() {
        let defaults = UserDefaults.standard
        let data = defaults.data(forKey: Self.freeLLMDirectoryCacheKey)
            ?? (try? Data(contentsOf: freeLLMDirectoryCacheFileURL))
        guard let data,
              let snapshot = try? JSONDecoder().decode(FreeLLMDirectorySnapshot.self, from: data) else {
            freeLLMDirectory = FreeLLMDirectoryCore.builtInKeylessProviders
            return
        }
        freeLLMDirectory = FreeLLMDirectoryCore.mergedWithBuiltIn(snapshot.providers)
        freeLLMUpdatedAt = snapshot.updatedAt
    }

    private func currentAppVersionAndBuild() -> (version: String, build: Int) {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "9.15.0"
        let buildStr = (info?["CFBundleVersion"] as? String) ?? "57"
        return (version, Int(buildStr) ?? 57)
    }

    func loadCachedCloudBootstrap() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "3012.cachedBeta") == defaults.bool(forKey: "3012.beta"),
              let data = defaults.data(forKey: CloudBootstrapCore.cachedBootstrapSnapshotDefaultsKey),
              let snapshot = try? JSONDecoder().decode(CloudBootstrapSnapshot.self, from: data) else {
            return
        }
        cachedCloudBootstrapSnapshot = snapshot
        applyCloudBootstrapSnapshot(snapshot, applyProviders: !snapshot.providers.isEmpty)
    }

    private func applyCloudBootstrapSnapshot(
        _ snapshot: CloudBootstrapSnapshot,
        applyProviders: Bool,
        ignoreDismissedUpdate: Bool = false
    ) {
        cachedCloudBootstrapSnapshot = snapshot
        cloudFeatureFlags = snapshot.featureFlags
        if applyProviders && !snapshot.providers.isEmpty {
            freeLLMDirectory = snapshot.providers
            if !snapshot.updatedAt.isEmpty {
                freeLLMUpdatedAt = snapshot.updatedAt
            }
            freeLLMDirectoryError = nil
            cloudBootstrapSourceLabel = "3012 Cloud"
            syncManagedFreeProfiles(with: snapshot.providers)
        }

        let defaults = UserDefaults.standard
        let (ver, build) = currentAppVersionAndBuild()
        let dismissedBuildVal = defaults.integer(forKey: CloudBootstrapCore.dismissedUpdateBuildDefaultsKey)
        let dismissedBuild: Int? = (!ignoreDismissedUpdate && dismissedBuildVal > 0) ? dismissedBuildVal : nil
        switch CloudBootstrapCore.evaluateUpdate(
            snapshot: snapshot,
            currentVersion: ver,
            currentBuild: build,
            dismissedBuild: dismissedBuild
        ) {
        case .upToDate:
            cloudAppUpdate = nil
            cloudUpdateRequired = false
        case .optional(let info):
            cloudAppUpdate = info
            cloudUpdateRequired = false
        case .required(let info):
            cloudAppUpdate = info
            cloudUpdateRequired = true
        }

        if let notice = snapshot.announcement,
           !notice.id.hasPrefix("maintenance-") || (Double(notice.id.split(separator: "-").last ?? "") ?? 0) > Date().timeIntervalSince1970 {
            let dismissedID = defaults.string(forKey: CloudBootstrapCore.dismissedAnnouncementIDDefaultsKey)
            if dismissedID == notice.id && notice.level != "critical" {
                cloudAnnouncement = nil
            } else {
                cloudAnnouncement = notice
            }
        } else {
            cloudAnnouncement = nil
        }
    }

    private func syncManagedFreeProfiles(with remoteProviders: [FreeLLMProviderEntry]) {
        let bySlug = Dictionary(remoteProviders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var didMutate = false
        for index in profiles.indices {
            let presetID = profiles[index].presetID
            let slug: String
            if presetID == "builtin_free_ai" {
                slug = "kilo-gateway"
            } else if presetID == "ai_horde_free" {
                slug = "ai-horde"
            } else if presetID.hasPrefix("freellm_") {
                slug = String(presetID.dropFirst("freellm_".count))
            } else {
                continue
            }
            guard let entry = bySlug[slug],
                  !entry.models.isEmpty,
                  !entry.hasTemplatePlaceholder,
                  CloudBootstrapCore.isStrictPublicHTTPSURL(entry.baseURL) else {
                continue
            }
            let newModels = entry.models.map { AIModelInfo(id: $0) }
            if profiles[index].cachedModels.map(\.id) != entry.models {
                profiles[index].cachedModels = newModels
                didMutate = true
            }
            if profiles[index].baseURL != entry.baseURL {
                profiles[index].baseURL = entry.baseURL
                didMutate = true
            }
            if !profiles[index].fixedModelID.isEmpty && !entry.models.contains(profiles[index].fixedModelID) {
                profiles[index].fixedModelID = entry.defaultModelID
                didMutate = true
            }
        }
        if didMutate {
            persistProfiles()
        }
    }

    public func dismissOptionalCloudUpdate() {
        guard !cloudUpdateRequired, let info = cloudAppUpdate else { return }
        UserDefaults.standard.set(info.buildNumber, forKey: CloudBootstrapCore.dismissedUpdateBuildDefaultsKey)
        cloudAppUpdate = nil
    }

    public func dismissCloudAnnouncement() {
        guard let notice = cloudAnnouncement else { return }
        UserDefaults.standard.set(notice.id, forKey: CloudBootstrapCore.dismissedAnnouncementIDDefaultsKey)
        cloudAnnouncement = nil
    }

    private func clearCachedCloudBootstrapState() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: CloudBootstrapCore.cachedBootstrapETagDefaultsKey)
        defaults.removeObject(forKey: CloudBootstrapCore.cachedBootstrapFetchedAtDefaultsKey)
        defaults.removeObject(forKey: CloudBootstrapCore.cachedBootstrapSnapshotDefaultsKey)
        cachedCloudBootstrapSnapshot = nil
        cloudAppUpdate = nil
        cloudUpdateRequired = false
        cloudAnnouncement = nil
        cloudFeatureFlags = [:]
        cloudBootstrapStatusMessage = nil
    }

    @discardableResult
    public func updateCloudBootstrapBaseURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaults = UserDefaults.standard
        if trimmed.isEmpty {
            defaults.removeObject(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
            clearCachedCloudBootstrapState()
            cloudBootstrapBaseURL = CloudBootstrapCore.defaultBaseURL
            CloudAccountService.shared.handleBaseURLChanged()
            return true
        }
        guard CloudBootstrapCore.isValidCustomBaseURL(trimmed) else {
            return false
        }
        let normalized = CloudBootstrapCore.normalizedBaseURL(trimmed)
        defaults.set(normalized, forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
        clearCachedCloudBootstrapState()
        cloudBootstrapBaseURL = normalized
        CloudAccountService.shared.handleBaseURLChanged()
        return true
    }

    /// Auto-provisions or updates the unified `3012 Cloud AI` provider profile from live Cloud Account models.
    public func syncCloudAccountAIProfile(
        models: [CloudGatewayModel],
        user: CloudUserProfile?,
        gatewayBaseURL: String
    ) {
        let existingIdx = profiles.firstIndex(where: { $0.presetID == CloudAccountCore.cloudPresetID })
        guard let user else {
            if let idx = existingIdx {
                var copy = profiles[idx]
                let manualKey = KeychainVault.loadString(forKey: copy.keychainAccount) ?? ""
                if manualKey.isEmpty {
                    copy.name = "3012 Cloud AI"
                    copy.baseURL = gatewayBaseURL
                    copy.cachedModels = []
                    copy.fixedModelID = ""
                    copy.lastModelRefresh = nil
                    updateProfile(copy)
                    if activeProfileID == copy.id {
                        if let readyFallback = profiles.first(where: {
                            $0.id != copy.id && isProfileReadyForRequest($0) && !isProfileBusinessIsolated($0)
                        }) ?? profiles.first(where: { $0.id != copy.id && isProfileReadyForRequest($0) }) {
                            setActiveProfile(readyFallback.id)
                        } else {
                            _ = ensureBuiltInFreeAIProfile(activate: true)
                        }
                    }
                }
            }
            return
        }

        let mappedModels: [AIModelInfo] = models.map { item in
            AIModelInfo(
                id: item.id,
                displayName: item.displayName,
                contextWindow: item.contextWindow > 0 ? item.contextWindow : nil
            )
        }

        if let idx = existingIdx {
            var copy = profiles[idx]
            copy.baseURL = gatewayBaseURL
            copy.name = "3012 Cloud (\(user.planName))"
            copy.brandID = AIProviderBrand.cloud3012.rawValue
            if !mappedModels.isEmpty {
                copy.cachedModels = mappedModels
                copy.lastModelRefresh = Date()
                if copy.fixedModelID.isEmpty || !mappedModels.contains(where: { $0.id == copy.fixedModelID }) {
                    copy.fixedModelID = mappedModels[0].id
                }
            }
            updateProfile(copy)
        } else if let preset = AIProviderPreset.preset(id: CloudAccountCore.cloudPresetID) {
            var created = AIProviderProfile(preset: preset)
            created.baseURL = gatewayBaseURL
            created.name = "3012 Cloud (\(user.planName))"
            created.brandID = AIProviderBrand.cloud3012.rawValue
            created.selectionMode = .fixed
            created.cachedModels = mappedModels
            created.fixedModelID = mappedModels.first?.id ?? ""
            created.lastModelRefresh = mappedModels.isEmpty ? nil : Date()
            profiles.insert(created, at: 0)
            persistProfiles()
            let currentPreset = activeProfile?.presetID ?? ""
            if activeProfile == nil || currentPreset == "builtin_free_ai" || currentPreset == "ai_horde_free" {
                setActiveProfile(created.id)
            }
        }
    }

    public func activateCloudAccountAIProfile() {
        if let existing = profiles.first(where: { $0.presetID == CloudAccountCore.cloudPresetID }) {
            setActiveProfile(existing.id)
        } else if let user = CloudAccountService.shared.user {
            syncCloudAccountAIProfile(
                models: CloudAccountService.shared.gatewayModels,
                user: user,
                gatewayBaseURL: CloudAccountService.shared.aiGatewayBaseURL
            )
            if let created = profiles.first(where: { $0.presetID == CloudAccountCore.cloudPresetID }) {
                setActiveProfile(created.id)
            }
        }
    }

    /// Syncs remote AI models, in-app update notices, announcements, and feature flags from 3012 Cloud.
    /// Returns `true` when 3012 Cloud responded cleanly (HTTP 200 or 304) and delivered providers.
    @discardableResult
    public func refreshCloudBootstrap(force requested: Bool = false) async -> Bool {
        guard !isCheckingCloudBootstrap else { return false }
        let requestedBaseURL = cloudBootstrapBaseURL
        let defaults = UserDefaults.standard
        let pending = defaults.bool(forKey: "3012.pendingCheck")
        if pending { defaults.set(false, forKey: "3012.pendingCheck") }
        let force = requested || pending
        let beta = defaults.bool(forKey: "3012.beta")
        if !force && beta == defaults.bool(forKey: "3012.cachedBeta") {
            let lastFetched = defaults.double(forKey: CloudBootstrapCore.cachedBootstrapFetchedAtDefaultsKey)
            let isFresh = lastFetched > 0 && (Date().timeIntervalSince1970 - lastFetched) < Self.cloudBootstrapRefreshInterval
            if isFresh, let cached = cachedCloudBootstrapSnapshot {
                applyCloudBootstrapSnapshot(cached, applyProviders: !cached.providers.isEmpty)
                return !cached.providers.isEmpty
            }
        }

        let (ver, build) = currentAppVersionAndBuild()
        guard let url = CloudBootstrapCore.bootstrapURL(
            baseURL: requestedBaseURL,
            currentVersion: ver,
            currentBuild: build,
            distribution: CloudBootstrapCore.defaultDistribution
        ),
        let host = url.host,
        !host.isEmpty else {
            if force {
                cloudBootstrapStatusMessage = L10n.tr(
                    "URL 3012 Cloud không hợp lệ (chỉ chấp nhận HTTPS công khai).",
                    "Invalid 3012 Cloud URL (public HTTPS only)."
                )
            }
            return false
        }

        isCheckingCloudBootstrap = true
        defer {
            isCheckingCloudBootstrap = false
            if defaults.bool(forKey: "3012.pendingCheck") {
                Task { _ = await self.refreshCloudBootstrap(force: true) }
            }
        }

        let hostIsPublic = await Task.detached(priority: .userInitiated) {
            FreeLLMDirectoryRedirectBlocker.resolveAndValidatePublicHost(host)
        }.value
        guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
        guard hostIsPublic else {
            if force {
                cloudBootstrapStatusMessage = L10n.tr(
                    "Chưa kết nối được 3012 Cloud hoặc máy chủ không hợp lệ (đang dùng nguồn dự phòng).",
                    "3012 Cloud unreachable or non-public host (using fallback catalog)."
                )
            }
            return false
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let redirectBlocker = FreeLLMDirectoryRedirectBlocker()
        let session = URLSession(configuration: config, delegate: redirectBlocker, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        if requestedBaseURL == CloudBootstrapCore.defaultBaseURL {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            parts?.queryItems?.append(URLQueryItem(name: "channel", value: beta ? "beta" : "stable"))
            parts?.queryItems?.append(URLQueryItem(name: "cohort", value: String(CloudDeviceUpdates.cohort)))
            if let targeted = parts?.url { request.url = targeted }
        }
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        if !force, defaults.bool(forKey: "3012.cachedBeta") == beta, cachedCloudBootstrapSnapshot != nil,
           let cachedETag = defaults.string(forKey: CloudBootstrapCore.cachedBootstrapETagDefaultsKey),
           !cachedETag.isEmpty {
            request.setValue(cachedETag, forHTTPHeaderField: "If-None-Match")
        }

        let maxBytes = 2 * 1024 * 1024
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: redirectBlocker)
            guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
            guard let http = response as? HTTPURLResponse else { return false }

            if http.statusCode == 304 {
                for try await _ in bytes { break }
                let metricsDone = await redirectBlocker.waitForMetricsIfNeeded()
                guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
                guard metricsDone, redirectBlocker.unsafeRemoteIP == nil else { return false }
                defaults.set(Date().timeIntervalSince1970, forKey: CloudBootstrapCore.cachedBootstrapFetchedAtDefaultsKey)
                if let cached = cachedCloudBootstrapSnapshot {
                    applyCloudBootstrapSnapshot(
                        cached,
                        applyProviders: !cached.providers.isEmpty,
                        ignoreDismissedUpdate: force
                    )
                    if force {
                        if let update = cloudAppUpdate {
                            cloudBootstrapStatusMessage = L10n.tr(
                                "Có bản mới v\(update.version) (Build \(update.buildNumber)).",
                                "New version v{0} (Build {1}) available.", values: ["\(update.version)", "\(update.buildNumber)"])
                        } else {
                            cloudBootstrapStatusMessage = L10n.tr(
                                "Bạn đang dùng bản mới nhất (v\(ver) • Build \(build)).",
                                "You are up to date (v{0} • Build {1}).", values: ["\(ver)", "\(build)"])
                        }
                    }
                    return !cached.providers.isEmpty
                }
                return false
            }

            guard (200...299).contains(http.statusCode) else {
                if force, self.cloudBootstrapBaseURL == requestedBaseURL {
                    cloudBootstrapStatusMessage = L10n.tr(
                        "3012 Cloud tạm chưa phản hồi (HTTP \(http.statusCode)). Đang dùng nguồn dự phòng.",
                        "3012 Cloud unavailable (HTTP {0}). Using fallback catalog.", values: ["\(http.statusCode)"])
                }
                return false
            }

            if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
                return false
            }

            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                if data.count >= maxBytes {
                    return false
                }
                data.append(byte)
            }

            let metricsDone = await redirectBlocker.waitForMetricsIfNeeded()
            guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
            guard metricsDone, redirectBlocker.unsafeRemoteIP == nil else {
                return false
            }

            guard let snapshot = CloudBootstrapCore.parseBootstrapJSON(data) else {
                if force, self.cloudBootstrapBaseURL == requestedBaseURL {
                    cloudBootstrapStatusMessage = L10n.tr(
                        "Phản hồi 3012 Cloud không đúng định dạng.",
                        "Unexpected 3012 Cloud payload format."
                    )
                }
                return false
            }

            guard self.cloudBootstrapBaseURL == requestedBaseURL else { return false }
            defaults.set(beta, forKey: "3012.cachedBeta")
            if requestedBaseURL == CloudBootstrapCore.defaultBaseURL {
                let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                CloudDeviceUpdates.shared.pushReady = config?["push_bundle"] as? String == Bundle.main.bundleIdentifier && Bundle.main.bundleIdentifier != nil
                CloudDeviceUpdates.shared.activate()
            }
            if let etag = http.value(forHTTPHeaderField: "ETag"), !etag.isEmpty {
                defaults.set(etag, forKey: CloudBootstrapCore.cachedBootstrapETagDefaultsKey)
            }
            if let encoded = try? JSONEncoder().encode(snapshot), encoded.count <= 512 * 1024 {
                defaults.set(encoded, forKey: CloudBootstrapCore.cachedBootstrapSnapshotDefaultsKey)
            }
            defaults.set(Date().timeIntervalSince1970, forKey: CloudBootstrapCore.cachedBootstrapFetchedAtDefaultsKey)

            applyCloudBootstrapSnapshot(
                snapshot,
                applyProviders: !snapshot.providers.isEmpty,
                ignoreDismissedUpdate: force
            )

            if force {
                if let update = cloudAppUpdate {
                    cloudBootstrapStatusMessage = L10n.tr(
                        "Có bản mới v\(update.version) (Build \(update.buildNumber)).",
                        "New version v{0} (Build {1}) available.", values: ["\(update.version)", "\(update.buildNumber)"])
                } else {
                    cloudBootstrapStatusMessage = L10n.tr(
                        "Đã đồng bộ 3012 Cloud • Bản hiện tại v\(ver) (Build \(build)) là mới nhất.",
                        "Synced 3012 Cloud • Current v{0} (Build {1}) is up to date.", values: ["\(ver)", "\(build)"])
                }
            }
            return !snapshot.providers.isEmpty
        } catch {
            if force, self.cloudBootstrapBaseURL == requestedBaseURL {
                cloudBootstrapStatusMessage = L10n.tr(
                    "Chưa kết nối được 3012 Cloud (đang dùng danh mục dự phòng cục bộ).",
                    "3012 Cloud unreachable right now (using fallback catalog)."
                )
            }
            return false
        }
    }

    public func refreshFreeLLMDirectory(force: Bool = false) async {
        guard !isRefreshingFreeLLMDirectory else { return }
        isRefreshingFreeLLMDirectory = true
        defer { isRefreshingFreeLLMDirectory = false }

        // 1. Prefer 3012 Cloud Control Plane first (instant remote model edits + in-app update notices).
        let cloudDeliveredProviders = await refreshCloudBootstrap(force: force)
        if cloudDeliveredProviders {
            return
        }

        let defaults = UserDefaults.standard
        if !force {
            let lastFetched = defaults.double(forKey: Self.freeLLMDirectoryFetchedAtKey)
            let isFresh = lastFetched > 0 && (Date().timeIntervalSince1970 - lastFetched) < Self.freeLLMDirectoryRefreshInterval
            if isFresh && freeLLMDirectory.count > FreeLLMDirectoryCore.builtInKeylessProviders.count {
                return
            }
        }
        guard let url = URL(string: FreeLLMDirectoryCore.feedURLString),
              url.scheme?.lowercased() == "https",
              let feedHost = url.host,
              !feedHost.isEmpty,
              AgentToolkitV3Core.isAllowedAgentHTTPURL(url.absoluteString, allowedLiveServerPort: nil) else {
            return
        }

        let feedHostPublic = await Task.detached(priority: .userInitiated) {
            FreeLLMDirectoryRedirectBlocker.resolveAndValidatePublicHost(feedHost)
        }.value
        guard feedHostPublic else {
            freeLLMDirectoryError = L10n.tr(
                "Kết nối tới nguồn Free-LLM không hợp lệ. Đang dùng danh sách cục bộ.",
                "Blocked non-public Free-LLM endpoint. Using built-in list."
            )
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let redirectBlocker = FreeLLMDirectoryRedirectBlocker()
        let session = URLSession(configuration: config, delegate: redirectBlocker, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")

        let maxBytes = 2 * 1024 * 1024
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: redirectBlocker)
            if let http = response as? HTTPURLResponse {
                if !(200...299).contains(http.statusCode) {
                    freeLLMDirectoryError = L10n.tr(
                        "Không tải được danh mục Free-LLM (HTTP \(http.statusCode)). Đang dùng danh sách cục bộ.",
                        "Could not refresh Free-LLM catalog (HTTP {0}). Using built-in list.", values: ["\(http.statusCode)"])
                    return
                }
                if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
                    freeLLMDirectoryError = L10n.tr(
                        "Danh mục Free-LLM vượt giới hạn dung lượng (2 MB). Đang dùng danh sách cục bộ.",
                        "Free-LLM catalog exceeds 2 MiB size limit. Using built-in list."
                    )
                    return
                }
            }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                if data.count >= maxBytes {
                    freeLLMDirectoryError = L10n.tr(
                        "Danh mục Free-LLM vượt giới hạn dung lượng (2 MB). Đang dùng danh sách cục bộ.",
                        "Free-LLM catalog exceeds 2 MiB size limit. Using built-in list."
                    )
                    return
                }
                data.append(byte)
            }
            let metricsDone = await redirectBlocker.waitForMetricsIfNeeded()
            guard metricsDone, redirectBlocker.unsafeRemoteIP == nil else {
                freeLLMDirectoryError = L10n.tr(
                    "Kết nối tới nguồn Free-LLM không hợp lệ. Đang dùng danh sách cục bộ.",
                    "Blocked non-public Free-LLM endpoint. Using built-in list."
                )
                return
            }
            guard let snapshot = FreeLLMDirectoryCore.parseDirectoryJSON(data) else {
                freeLLMDirectoryError = L10n.tr(
                    "Dữ liệu danh mục Free-LLM không hợp lệ. Đang dùng danh sách cục bộ.",
                    "Invalid Free-LLM catalog payload. Using built-in list."
                )
                return
            }
            let merged = FreeLLMDirectoryCore.mergedWithBuiltIn(snapshot.providers)
            freeLLMDirectory = merged
            freeLLMUpdatedAt = snapshot.updatedAt
            freeLLMDirectoryError = nil
            cloudBootstrapSourceLabel = "Free-LLM Fallback"

            let persistedSnapshot = FreeLLMDirectorySnapshot(
                updatedAt: snapshot.updatedAt,
                providerCount: merged.count,
                modelCount: snapshot.modelCount,
                providers: merged
            )
            let maxUserDefaultsBytes = 512 * 1024
            if let encoded = try? JSONEncoder().encode(persistedSnapshot) {
                let cacheFileURL = freeLLMDirectoryCacheFileURL
                if encoded.count <= maxUserDefaultsBytes {
                    defaults.set(encoded, forKey: Self.freeLLMDirectoryCacheKey)
                    sessionIOQueue.async {
                        try? FileManager.default.removeItem(at: cacheFileURL)
                    }
                } else {
                    defaults.removeObject(forKey: Self.freeLLMDirectoryCacheKey)
                    sessionIOQueue.async {
                        try? encoded.write(to: cacheFileURL, options: .atomic)
                    }
                }
                defaults.set(Date().timeIntervalSince1970, forKey: Self.freeLLMDirectoryFetchedAtKey)
            }
        } catch {
            freeLLMDirectoryError = L10n.tr(
                "Không thể cập nhật Free-LLM lúc này: \(error.localizedDescription)",
                "Unable to refresh Free-LLM right now: {0}", values: ["\(error.localizedDescription)"])
        }
    }
}
