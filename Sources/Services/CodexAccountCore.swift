import Foundation

struct CodexAccountMetadata: Codable, Equatable {
    let type: String
    let email: String?
    let planType: String?
    var isChatGPT: Bool { type == "chatgpt" }
}

struct CodexDeviceChallenge: Codable, Equatable {
    let loginId: String
    let verificationUrl: String
    let userCode: String
    var trustedURL: URL? {
        guard let url = URL(string: verificationUrl), url.scheme == "https",
              ["auth.openai.com", "chatgpt.com"].contains(url.host?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.fragment == nil,
              url.port == nil || url.port == 443,
              url.path == "/codex/device", !userCode.isEmpty, userCode.count <= 100 else { return nil }
        return url
    }
}
struct CodexInstallation: Decodable {
    let state: String
    let detail: String?
    let bytes: Int?
}
struct CodexAccountStatus: Decodable {
    let protocolVersion: Int
    let version: String
    let ready: Bool
    let account: CodexAccountMetadata?
    let challenge: CodexDeviceChallenge?
    let loginError: String?
    let install: CodexInstallation?
    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case version, ready, account, challenge, loginError, install
    }
}
struct CodexModelEntry: Decodable {
    let id: String
    let name: String
    let isDefault: Bool
}
struct CodexModelCatalog: Decodable { let models: [CodexModelEntry] }
struct CodexLoginReply: Decodable { let challenge: CodexDeviceChallenge }
struct CodexBridgeAck: Decodable {}
struct CodexChatJob: Decodable {
    let id: String
    let state: String
    let text: String
    let detail: String
    let model: String
}
struct CodexEnvelope<Result: Decodable>: Decodable {
    let result: Result?
    let error: String?
}

enum CodexAccountProtocol {
    static func hostKey(id: UUID, host: String, port: Int, username: String) -> String {
        let value = [id.uuidString, host, String(port), username]
        return (try? JSONEncoder().encode(value).base64EncodedString()) ?? ""
    }
    static func validRoot(_ path: String, clientID: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\n") && !path.contains("\r") && !path.contains("/../")
            && path.hasSuffix("/.local/share/3012-codex/" + clientID)
            && clientID.range(of: #"^[a-f0-9]{16}$"#, options: .regularExpression) != nil
    }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard data.count <= 196 * 1024 else { throw ProjectAgentFailure.limit("Codex response exceeds budget") }
        let envelope = try JSONDecoder().decode(CodexEnvelope<T>.self, from: data)
        if let error = envelope.error { throw ProjectAgentFailure.recovery(error) }
        guard let result = envelope.result else { throw ProjectAgentFailure.recovery("Codex returned no result") }
        return result
    }
    /// Server replies are snapshots, not append-only deltas. Reject rewrites to avoid duplicate text.
    static func suffix(previous: String, current: String) throws -> String {
        guard current.utf8.count <= 64 * 1024, current.utf8.starts(with: previous.utf8) else {
            throw ProjectAgentFailure.recovery("Codex response changed unexpectedly. Refresh the saved result.")
        }
        return String(decoding: current.utf8.dropFirst(previous.utf8.count), as: UTF8.self)
    }
}
