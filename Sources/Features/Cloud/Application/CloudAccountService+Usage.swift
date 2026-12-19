import Foundation

struct CloudUsageRecord: Decodable, Identifiable {
    let id: String
    let model_id: String
    let billing_source: String?
    let cost_microusd: Int64
    let prompt_tokens: Int
    let completion_tokens: Int
    let status_code: Int

    var summary: String {
        if status_code == 0 { return L10n.tr("Đang xử lý", "Pending") }
        let source: String
        switch billing_source {
        case "credit_wallet": source = String(format: "Credit $%.6f", Double(cost_microusd) / 1_000_000)
        case "plan_quota": source = L10n.tr("Trong gói", "Included")
        case "free": source = L10n.tr("Miễn phí", "Free")
        default: source = "3012 Cloud"
        }
        return "\(prompt_tokens + completion_tokens) tokens · " + source
    }
}

extension CloudAccountService {
    func recentUsage() async -> [CloudUsageRecord]? {
        struct Response: Decodable { let logs: [CloudUsageRecord] }
        let token = sessionToken
        guard isSignedIn, !accountOffline,
              let url = CloudAccountCore.endpointURL(baseURL: currentBaseURL, path: "/v1/account/usage"),
              let result = try? await performCloudRequest(url: url, method: "GET", bearerToken: token, jsonBody: nil),
              token == sessionToken else { return nil }
        if result.statusCode == 401 { markSessionUnauthorized(ifMatchingToken: token) }
        guard result.statusCode == 200, let data = try? JSONDecoder().decode(Response.self, from: result.data) else { return nil }
        return Array(data.logs.prefix(5))
    }
}
