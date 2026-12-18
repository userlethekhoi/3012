import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(Darwin)
import Darwin
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

extension AIProviderClient {
    // MARK: Model Discovery

    public static func listModels(
        format: AIAPIFormat,
        baseURL: String,
        apiKey: String,
        extraHeaders: [String: String] = [:]
    ) async throws -> [AIModelInfo] {
        let base = normalizedBase(baseURL)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        switch format {
        case .codexAccount:
            throw AIProviderError.unavailable("Codex account requires the bound SSH connection. Open AI Chat / Codex account settings.")
        case .chatgptLocalOAuth:
            return await listChatGPTLocalModels(token: key, accountID: extraHeaders["ChatGPT-Account-Id"])
        case .githubCopilot:
            return try await listGitHubCopilotModels(base: base, copilotToken: key)
        case .openAICompatible, .openAIResponses, .customPost:
            return try await listOpenAICompatibleModels(base: base, key: key, extraHeaders: extraHeaders)
        case .anthropic:
            return try await listAnthropicModels(base: base, key: key, extraHeaders: extraHeaders)
        case .gemini:
            return try await listGeminiModels(base: base, key: key, extraHeaders: extraHeaders)
        case .appleOnDevice:
            let status = appleOnDeviceStatus()
            guard status.available else { throw AIProviderError.unavailable(status.detail) }
            return [AIModelInfo(id: "apple-on-device", displayName: "Apple Intelligence On-Device")]
        }
    }

    private static let curatedChatGPTLocalModels: [AIModelInfo] = [
        AIModelInfo(id: "gpt-5.4", displayName: "GPT-5.4 (ChatGPT Subscription)"),
        AIModelInfo(id: "gpt-5.3-codex", displayName: "GPT-5.3 Codex"),
        AIModelInfo(id: "gpt-5.2-codex", displayName: "GPT-5.2 Codex"),
        AIModelInfo(id: "gpt-5.1-codex", displayName: "GPT-5.1 Codex"),
        AIModelInfo(id: "gpt-5", displayName: "GPT-5"),
        AIModelInfo(id: "gpt-5-mini", displayName: "GPT-5 Mini"),
        AIModelInfo(id: "o3", displayName: "OpenAI o3"),
        AIModelInfo(id: "o4-mini", displayName: "OpenAI o4-mini"),
        AIModelInfo(id: "gpt-4.1", displayName: "GPT-4.1")
    ]

    private static func listChatGPTLocalModels(token: String, accountID: String?) async -> [AIModelInfo] {
        guard !token.isEmpty else { return curatedChatGPTLocalModels }
        let endpoints = [
            "https://chatgpt.com/backend-api/codex/models?client_version=0.177.3",
            "https://chatgpt.com/backend-api/models"
        ]
        var discovered: [AIModelInfo] = []
        var seen = Set<String>()

        for raw in endpoints {
            guard let url = URL(string: raw) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            applyStandardHeaders(to: &req)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
            if let accountID, !accountID.isEmpty {
                req.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
            }
            if let json = try? await fetchJSON(req),
               let dict = json as? [String: Any] {
                let rawList = (dict["models"] as? [[String: Any]]) ?? (dict["data"] as? [[String: Any]]) ?? []
                for item in rawList {
                    let id = (item["slug"] as? String) ?? (item["id"] as? String) ?? (item["model"] as? String) ?? ""
                    let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanID.isEmpty, seen.insert(cleanID).inserted else { continue }
                    let name = (item["title"] as? String) ?? (item["display_name"] as? String) ?? (item["name"] as? String) ?? cleanID
                    let ctx = intValue(item["max_tokens"]) ?? intValue(item["context_window"])
                    discovered.append(AIModelInfo(id: cleanID, displayName: name, contextWindow: ctx))
                }
                if !discovered.isEmpty { break }
            }
        }

        if discovered.isEmpty {
            return curatedChatGPTLocalModels
        }
        return discovered
    }

    private static func listGitHubCopilotModels(base: String, copilotToken: String) async throws -> [AIModelInfo] {
        let effectiveBase = base.isEmpty ? "https://api.githubcopilot.com" : base
        guard let url = AIURLBuilder.modelsURL(base: effectiveBase) else {
            throw AIProviderError.invalidURL(effectiveBase)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        applyStandardHeaders(to: &req)
        if !copilotToken.isEmpty {
            req.setValue("Bearer \(copilotToken)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("vscode-chat", forHTTPHeaderField: "Copilot-Integration-Id")
        req.setValue("3012/8.0", forHTTPHeaderField: "Editor-Version")
        req.setValue("3012-copilot/1.0", forHTTPHeaderField: "Editor-Plugin-Version")

        let json = try await fetchJSON(req)
        let items: [[String: Any]]
        if let dict = json as? [String: Any], let data = dict["data"] as? [[String: Any]] {
            items = data
        } else if let dict = json as? [String: Any], let models = dict["models"] as? [[String: Any]] {
            items = models
        } else if let arr = json as? [[String: Any]] {
            items = arr
        } else {
            items = []
        }

        var pickerModels: [AIModelInfo] = []
        var allChatModels: [AIModelInfo] = []
        for item in items {
            guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { continue }
            let caps = item["capabilities"] as? [String: Any]
            let capType = (caps?["type"] as? String)?.lowercased() ?? "chat"
            if capType == "embeddings" { continue }
            let limits = caps?["limits"] as? [String: Any]
            let ctx = intValue(limits?["max_prompt_tokens"]) ?? intValue(limits?["max_context_window_tokens"])
            let displayName = (item["name"] as? String) ?? id
            let info = AIModelInfo(id: id, displayName: displayName, contextWindow: ctx)
            allChatModels.append(info)
            if (item["model_picker_enabled"] as? Bool) ?? true {
                pickerModels.append(info)
            }
        }
        return pickerModels.isEmpty ? allChatModels : pickerModels
    }

    private static func listOpenAICompatibleModels(base: String, key: String, extraHeaders: [String: String] = [:]) async throws -> [AIModelInfo] {
        guard let url = AIURLBuilder.modelsURL(base: base) else { throw AIProviderError.invalidURL(base) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        applyStandardHeaders(to: &req)
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty { req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization") }
        applyExtraHeaders(extraHeaders, to: &req)
        let json = try await fetchJSON(req)

        let items: [[String: Any]]
        if let dict = json as? [String: Any], let data = dict["data"] as? [[String: Any]] {
            items = data
        } else if let dict = json as? [String: Any], let models = dict["models"] as? [[String: Any]] {
            items = models
        } else if let arr = json as? [[String: Any]] {
            items = arr
        } else {
            items = []
        }

        var seen = Set<String>()
        var parsed: [AIModelInfo] = []
        for item in items {
            let rawID = (item["id"] as? String) ?? (item["model"] as? String) ?? (item["name"] as? String) ?? ""
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            let created = unixDate(item["created"]) ?? isoDate(item["created_at"] as? String)
            let ctx = intValue(item["context_length"]) ?? intValue(item["context_window"]) ?? intValue(item["max_context_length"])
            let name = (item["name"] as? String) ?? (item["display_name"] as? String) ?? id
            parsed.append(AIModelInfo(id: id, displayName: name, createdAt: created, contextWindow: ctx))
        }
        if hostMatches(base, domain: "ai-gateway.kilo.ai"),
           !seen.contains(FreeLLMDirectoryCore.kiloDefaultModel) {
            parsed.insert(
                AIModelInfo(id: FreeLLMDirectoryCore.kiloDefaultModel, displayName: FreeLLMDirectoryCore.kiloDefaultModel),
                at: 0
            )
        }
        return parsed
    }

    private static func listAnthropicModels(base: String, key: String, extraHeaders: [String: String] = [:]) async throws -> [AIModelInfo] {
        guard let modelsURL = AIURLBuilder.modelsURL(base: base),
              var comps = URLComponents(url: modelsURL, resolvingAgainstBaseURL: false) else {
            throw AIProviderError.invalidURL(base)
        }
        comps.queryItems = [URLQueryItem(name: "limit", value: "1000")]
        guard let url = comps.url else { throw AIProviderError.invalidURL(base) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        applyStandardHeaders(to: &req)
        if extraHeaders["X-Anthropic-Auth-Mode"] == "oauth" {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        } else {
            req.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        applyExtraHeaders(extraHeaders, to: &req)
        let json = try await fetchJSON(req)
        guard let dict = json as? [String: Any], let data = dict["data"] as? [[String: Any]] else { return [] }
        return data.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            return AIModelInfo(
                id: id,
                displayName: item["display_name"] as? String,
                createdAt: isoDate(item["created_at"] as? String)
            )
        }
    }

    private static func listGeminiModels(base: String, key: String, extraHeaders: [String: String] = [:]) async throws -> [AIModelInfo] {
        var result: [AIModelInfo] = []
        var pageToken: String? = nil
        for _ in 0..<6 {
            guard let modelsURL = AIURLBuilder.modelsURL(base: base),
                  var comps = URLComponents(url: modelsURL, resolvingAgainstBaseURL: false) else {
                throw AIProviderError.invalidURL(base)
            }
            var query = [URLQueryItem(name: "pageSize", value: "1000")]
            if let token = pageToken { query.append(URLQueryItem(name: "pageToken", value: token)) }
            comps.queryItems = query
            guard let url = comps.url else { throw AIProviderError.invalidURL(base) }
            var req = URLRequest(url: url)
            req.timeoutInterval = 30
            applyStandardHeaders(to: &req)
            if extraHeaders["X-Google-Auth-Mode"] == "oauth" {
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            } else {
                req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            }
            applyExtraHeaders(extraHeaders, to: &req)
            let json = try await fetchJSON(req)
            guard let dict = json as? [String: Any] else { break }
            for item in (dict["models"] as? [[String: Any]]) ?? [] {
                guard let rawName = item["name"] as? String else { continue }
                let methods = (item["supportedGenerationMethods"] as? [String]) ?? []
                guard methods.isEmpty || methods.contains("generateContent") else { continue }
                let id = rawName.hasPrefix("models/") ? String(rawName.dropFirst(7)) : rawName
                result.append(AIModelInfo(
                    id: id,
                    displayName: item["displayName"] as? String,
                    contextWindow: intValue(item["inputTokenLimit"])
                ))
            }
            pageToken = dict["nextPageToken"] as? String
            if pageToken?.isEmpty ?? true { break }
        }
        return result
    }
}
