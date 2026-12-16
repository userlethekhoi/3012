import Foundation

enum AIProviderBrand: String, CaseIterable, Codable, Sendable {
    case openai, codex, claude, deepseek, antigravity, gemini, openrouter, xai, mistral, groq
    case together, fireworks, kimi, qwen, zai, apple, ollama, lmstudio
    case kilo, aihorde, github, cerebras, cloud3012

    var assetName: String { "AIProvider-" + rawValue }
    var sfSymbolName: String? {
        switch self {
        case .kilo: return "terminal"
        case .aihorde: return "server.rack"
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .cerebras: return "cube"
        case .cloud3012: return "icloud.fill"
        default: return nil
        }
    }
    var displayName: String {
        switch self {
        case .openai: return "OpenAI"
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .deepseek: return "DeepSeek"
        case .antigravity: return "Antigravity"
        case .gemini: return "Gemini"
        case .openrouter: return "OpenRouter"
        case .xai: return "xAI"
        case .mistral: return "Mistral AI"
        case .groq: return "Groq"
        case .together: return "Together AI"
        case .fireworks: return "Fireworks AI"
        case .kimi: return "Kimi"
        case .qwen: return "Qwen"
        case .zai: return "Z.ai"
        case .apple: return "Apple"
        case .ollama: return "Ollama"
        case .lmstudio: return "LM Studio"
        case .kilo: return "Kilo Free"
        case .aihorde: return "AI Horde"
        case .github: return "GitHub"
        case .cerebras: return "Cerebras"
        case .cloud3012: return "3012 Cloud"
        }
    }
    static func provider(_ presetID: String) -> AIProviderBrand? {
        switch presetID.lowercased() {
        case "openai_responses", "chatgpt_local": return .openai
        case "anthropic", "claude-code": return .claude
        case "moonshot": return .kimi
        case "openrouter_free": return .openrouter
        case "builtin_free_ai", "kilo-gateway", "kilo": return .kilo
        case "ai_horde_free", "ai-horde", "aihorde": return .aihorde
        case "github_models", "github_copilot", "github-models", "github": return .github
        case "cerebras": return .cerebras
        case "cloud_3012", "3012-cloud", "3012_cloud": return .cloud3012
        case "google", "google-ai-studio", "google-gemini": return .gemini
        case "mistral-ai": return .mistral
        case "together-ai": return .together
        case "fireworks-ai": return .fireworks
        default: return Self(rawValue: presetID.lowercased())
        }
    }
    static func model(_ modelID: String) -> AIProviderBrand? {
        let fullLower = modelID.lowercased()
        if fullLower.hasPrefix("kilo-auto/") { return .kilo }
        if fullLower == "openrouter/free" { return .openrouter }
        let model = fullLower.split(separator: "/").last.map(String.init) ?? ""
        if model.contains("codex") { return .codex }
        if model.hasPrefix("claude") { return .claude }
        if model.hasPrefix("deepseek") { return .deepseek }
        if model.hasPrefix("gemini") { return .gemini }
        if model.hasPrefix("gpt-") || model.hasPrefix("chatgpt-") || ["o1", "o3", "o4"].contains(where: { model == $0 || model.hasPrefix($0 + "-") }) { return .openai }
        if model.hasPrefix("grok") { return .xai }
        if model.hasPrefix("mistral") || model.hasPrefix("codestral") || model.hasPrefix("devstral") { return .mistral }
        if model.hasPrefix("qwen") { return .qwen }
        if model.hasPrefix("kimi") { return .kimi }
        if model.hasPrefix("glm") { return .zai }
        if model == "apple-on-device" { return .apple }
        // An API using OpenAI wire format is not necessarily OpenAI or Codex.
        return nil
    }
}
