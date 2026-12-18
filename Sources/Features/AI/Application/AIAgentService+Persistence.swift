import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension AIAgentService {
    // MARK: - Persistence & Migration

    func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Self.profilesKey)
        }
    }

    func loadProfiles() {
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

    public func recordTokenTelemetry(
        projectPath: String?,
        providerName: String,
        modelID: String,
        promptText: String,
        outputText: String,
        exactInputTokens: Int? = nil,
        exactOutputTokens: Int? = nil,
        profileID: UUID? = nil
    ) {
        let trimmedOutput = outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOutput.isEmpty || (exactOutputTokens ?? 0) > 0 else { return }

        let inputTokens: Int
        if let exactIn = exactInputTokens, exactIn > 0 {
            inputTokens = exactIn
        } else {
            inputTokens = AITokenUsageStore.estimateTokens(for: promptText)
        }
        let outputTokens: Int
        if let exactOut = exactOutputTokens, exactOut > 0 {
            outputTokens = exactOut
        } else {
            outputTokens = AITokenUsageStore.estimateTokens(for: trimmedOutput)
        }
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
        let targetProfile = profileID.flatMap { self.profile(id: $0) }
            ?? self.profiles.first(where: { $0.name == providerName })
            ?? self.activeProfile
        if let targetProfile {
            let key = AIQuotaTrackerService.shared.accountKey(for: targetProfile)
            AIQuotaTrackerService.shared.recordUsage(
                accountKey: key,
                providerName: providerName,
                modelID: modelID,
                inputTokens: inputTokens,
                outputTokens: outputTokens
            )
        }
        if let active = activeProfile, effectiveQuotaUsedFraction(for: active) >= 0.95 {
            evaluateQuotaFallback(errorText: nil)
        }
        NotificationCenter.default.post(name: Self.tokenUsageRecordedNotification, object: rec)
        onTokenUsageRecorded?(rec)
    }

    // MARK: - File Edit Extraction

    public static func extractFileEdits(
        from rawText: String,
        existingFileReader: (String) -> String?
    ) -> (String, [AgentProposedEdit]) {
        func safeReader(_ raw: String) -> String? {
            let clean = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            guard !AgentContextSecretGuard.isSensitivePath(clean) else { return nil }
            return existingFileReader(clean)
        }
        // 1. Parse and apply surgical <file_patch> SEARCH/REPLACE blocks first.
        let patchResult = AgentFilePatchEngine.extractAndApplyPatches(in: rawText, existingFileReader: safeReader)
        var stripped = patchResult.text

        // Maintain deterministic ordered composition by normalized path so multiple edits
        // targeting the same file never produce duplicate path entries for Accept All.
        var originalByPath: [String: String?] = [:]
        var workingByPath: [String: String] = [:]
        var orderedPaths: [String] = []

        for patch in patchResult.patches {
            let norm = patch.path.hasPrefix("./") ? String(patch.path.dropFirst(2)) : patch.path
            guard !AgentContextSecretGuard.isSensitivePath(norm) else { continue }
            if originalByPath.index(forKey: norm) == nil {
                originalByPath.updateValue(patch.oldContent, forKey: norm)
                if !orderedPaths.contains(norm) {
                    orderedPaths.append(norm)
                }
            }
            workingByPath[norm] = patch.newContent
        }

        // 2. Parse full-file <file_edit> blocks forward so sequential edits compose cleanly.
        let pattern = #"<file_edit\b[^>]*path\s*=\s*["']([^"']+)["'][^>]*>[ \t]*(?:\r?\n)?([\s\S]*?)(?:\r?\n[ \t]*)?</file_edit>"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
            let nsText = stripped as NSString
            let matches = regex.matches(in: stripped, options: [], range: NSRange(location: 0, length: nsText.length))
            var replacementNotes: [(NSRange, String)] = []

            for match in matches {
                let rawPath = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let normalizedPath = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : rawPath
                guard !rawPath.hasPrefix("/"), WorkspaceManager.isSafeRelativeSyncPath(normalizedPath) else {
                    continue
                }
                if AgentContextSecretGuard.isSensitivePath(normalizedPath) {
                    replacementNotes.append((match.range, "\n*SecretGuard đã chặn đề xuất chỉnh sửa file nhạy cảm `\(normalizedPath)`*\n"))
                    continue
                }
                var code = nsText.substring(with: match.range(at: 2))
                // Unwrap accidental outer markdown code fence inside <file_edit>
                if code.hasPrefix("```") {
                    var lines = code.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
                    if lines.first?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") == true {
                        lines.removeFirst()
                    }
                    if lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "```" {
                        lines.removeLast()
                    }
                    code = lines.joined(separator: "\n")
                }
                if originalByPath.index(forKey: normalizedPath) == nil {
                    originalByPath.updateValue(safeReader(normalizedPath), forKey: normalizedPath)
                    if !orderedPaths.contains(normalizedPath) {
                        orderedPaths.append(normalizedPath)
                    }
                }
                workingByPath[normalizedPath] = code
                replacementNotes.append((match.range, "\n*Đề xuất cập nhật file `\(normalizedPath)` (xem bảng Diff bên dưới)*\n"))
            }

            for (nsRange, note) in replacementNotes.reversed() {
                if let swiftRange = Range(nsRange, in: stripped) {
                    stripped.replaceSubrange(swiftRange, with: note)
                }
            }
        }

        let edits: [AgentProposedEdit] = orderedPaths.compactMap { path in
            guard let finalCode = workingByPath[path] else { return nil }
            let baseline: String?
            if let idx = originalByPath.index(forKey: path) {
                baseline = originalByPath[idx].value
            } else {
                baseline = nil
            }
            return AgentProposedEdit(relativePath: path, oldContent: baseline, newContent: finalCode)
        }

        return (stripped.trimmingCharacters(in: .whitespacesAndNewlines), edits)
    }
}
