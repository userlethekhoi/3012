import Foundation

public enum CloudDeployProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case cloudflarePages
    case vercel
    case railway
    case render

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cloudflarePages: return "Cloudflare Pages"
        case .vercel: return "Vercel"
        case .railway: return "Railway"
        case .render: return "Render"
        }
    }

    public var allowedAPIHost: String {
        switch self {
        case .cloudflarePages: return "api.cloudflare.com"
        case .vercel: return "api.vercel.com"
        case .railway: return "backboard.railway.com"
        case .render: return "api.render.com"
        }
    }

    public var requiresAccountID: Bool {
        self == .cloudflarePages
    }
}

public struct CloudAPIRequestSpec: Equatable, Sendable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data?

    public init(
        url: URL,
        method: String,
        headers: [String: String],
        body: Data? = nil
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }
}

public struct CloudDeploymentRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let provider: CloudDeployProvider
    public let status: String
    public let environment: String
    public let previewURL: String?
    public let commitMessage: String?
    public let createdAtText: String

    public init(
        id: String,
        provider: CloudDeployProvider,
        status: String,
        environment: String,
        previewURL: String?,
        commitMessage: String?,
        createdAtText: String
    ) {
        self.id = id
        self.provider = provider
        self.status = status
        self.environment = environment
        self.previewURL = previewURL
        self.commitMessage = commitMessage
        self.createdAtText = createdAtText
    }
}

public enum CloudDeployCore {
    public static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        for scalar in value.unicodeScalars {
            let v = scalar.value
            if devOpsIsASCIIAlphaNum(v) || v == 95 || v == 45 { // _ -
                continue
            }
            return false
        }
        return true
    }

    public static func isValidBearerToken(_ token: String) -> Bool {
        guard !token.isEmpty,
              token.count <= 4096,
              !devOpsContainsControlOrNewline(token),
              token.trimmingCharacters(in: .whitespacesAndNewlines) == token else {
            return false
        }
        return true
    }

    public static func isSafePublicHTTPSURL(_ rawURL: String) -> Bool {
        guard !rawURL.isEmpty,
              rawURL.count <= 2048,
              !devOpsContainsWhitespaceOrControl(rawURL),
              !rawURL.contains("\\") else {
            return false
        }

        guard let schemeRange = rawURL.range(of: "://") else { return false }
        let schemePart = String(rawURL[..<schemeRange.lowerBound]).lowercased()
        guard schemePart == "https" else { return false }

        let afterScheme = rawURL[schemeRange.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        let authority = String(afterScheme[..<authorityEnd])
        guard !authority.isEmpty,
              !authority.contains("@"),
              !authority.contains("["),
              !authority.contains("]") else {
            return false
        }

        let authorityHost: String
        if let colonIdx = authority.firstIndex(of: ":") {
            let afterColon = authority[authority.index(after: colonIdx)...]
            guard !afterColon.isEmpty,
                  !afterColon.contains(":"),
                  afterColon.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
                  let parsedPort = Int(afterColon),
                  (1...65535).contains(parsedPort) else {
                return false
            }
            authorityHost = String(authority[..<colonIdx])
        } else {
            authorityHost = authority
        }

        guard let comps = URLComponents(string: rawURL),
              comps.scheme?.lowercased() == "https",
              comps.user == nil,
              comps.password == nil,
              let parsedHost = comps.host,
              !parsedHost.isEmpty else {
            return false
        }

        if let port = comps.port, !(1...65535).contains(port) {
            return false
        }

        // Validate ASCII authorityHost directly so macOS 15 / iOS 18 IDNA-decoded `comps.host`
        // does not falsely reject valid ASCII Punycode domains (`xn--...`).
        guard !authorityHost.isEmpty,
              authorityHost.count <= 253,
              !devOpsContainsWhitespaceOrControl(authorityHost),
              !authorityHost.contains(":"),
              !authorityHost.contains("["),
              !authorityHost.contains("]") else {
            return false
        }

        let host = authorityHost.lowercased()
        guard !host.isEmpty,
              !host.hasPrefix("."),
              !host.hasSuffix("."),
              !host.hasPrefix("-"),
              !host.hasSuffix("-"),
              !host.contains("..") else {
            return false
        }

        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host.hasSuffix(".home.arpa")
            || host.hasSuffix(".localdomain") {
            return false
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }

        // Strict 4-octet decimal IPv4 check (blocks leading-zero octal + all RFC 6890 non-public blocks)
        if labels.count == 4 && labels.allSatisfy({ part in
            !part.isEmpty && part.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 })
        }) {
            if labels.contains(where: { $0.count > 1 && $0.hasPrefix("0") }) {
                return false
            }
            guard let o0 = Int(labels[0]), let o1 = Int(labels[1]),
                  let o2 = Int(labels[2]), let o3 = Int(labels[3]),
                  (0...255).contains(o0), (0...255).contains(o1),
                  (0...255).contains(o2), (0...255).contains(o3) else {
                return false
            }
            if o0 == 0 || o0 == 10 || o0 == 127 { return false }
            if o0 == 100 && (64...127).contains(o1) { return false }
            if o0 == 169 && o1 == 254 { return false }
            if o0 == 172 && (16...31).contains(o1) { return false }
            if o0 == 192 && o1 == 0 && o2 == 0 { return false } // 192.0.0.0/24
            if o0 == 192 && o1 == 0 && o2 == 2 { return false } // 192.0.2.0/24 TEST-NET-1
            if o0 == 192 && o1 == 168 { return false }
            if o0 == 198 && (18...19).contains(o1) { return false } // 198.18.0.0/15
            if o0 == 198 && o1 == 51 && o2 == 100 { return false } // 198.51.100.0/24 TEST-NET-2
            if o0 == 203 && o1 == 0 && o2 == 113 { return false } // 203.0.113.0/24 TEST-NET-3
            if o0 >= 224 { return false }
            return URL(string: rawURL) != nil
        }

        // Strict DNS labels + alphabetic or punycode (`xn--`) TLD
        for label in labels {
            guard !label.isEmpty, label.count <= 63,
                  !label.hasPrefix("-"), !label.hasSuffix("-") else {
                return false
            }
            for scalar in label.unicodeScalars {
                let v = scalar.value
                let isLowerAlpha = (v >= 97 && v <= 122)
                let isDigit = (v >= 48 && v <= 57)
                if isLowerAlpha || isDigit || v == 45 {
                    continue
                }
                return false
            }
        }

        guard let tld = labels.last, tld.count >= 2 else { return false }
        let isAllAlphaTLD = tld.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 })
        let isPunycodeTLD = tld.hasPrefix("xn--") && tld.count >= 6
        guard isAllAlphaTLD || isPunycodeTLD else {
            return false
        }

        return URL(string: rawURL) != nil
    }

    public static func buildListDeploymentsRequest(
        provider: CloudDeployProvider,
        token: String,
        projectID: String,
        accountID: String? = nil
    ) -> CloudAPIRequestSpec? {
        guard isValidBearerToken(token), isValidIdentifier(projectID) else {
            return nil
        }

        var headers: [String: String] = [
            "Authorization": "Bearer \(token)",
            "Accept": "application/json"
        ]

        switch provider {
        case .cloudflarePages:
            guard let acc = accountID, isValidIdentifier(acc) else { return nil }
            let urlStr = "https://\(provider.allowedAPIHost)/client/v4/accounts/\(acc)/pages/projects/\(projectID)/deployments?per_page=20"
            guard let url = URL(string: urlStr) else { return nil }
            return CloudAPIRequestSpec(url: url, method: "GET", headers: headers, body: nil)

        case .vercel:
            var urlStr = "https://\(provider.allowedAPIHost)/v6/deployments?projectId=\(projectID)&limit=20"
            if let acc = accountID, !acc.isEmpty {
                guard isValidIdentifier(acc) else { return nil }
                urlStr += "&teamId=\(acc)"
            }
            guard let url = URL(string: urlStr) else { return nil }
            return CloudAPIRequestSpec(url: url, method: "GET", headers: headers, body: nil)

        case .railway:
            headers["Content-Type"] = "application/json"
            guard let url = URL(string: "https://\(provider.allowedAPIHost)/graphql/v2") else {
                return nil
            }
            let payload: [String: Any] = [
                "query": "query($projectId: String!) { deployments(first: 20, input: { projectId: $projectId }) { edges { node { id status createdAt staticUrl url meta } } } }",
                "variables": ["projectId": projectID]
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
                return nil
            }
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: body)

        case .render:
            let urlStr = "https://\(provider.allowedAPIHost)/v1/services/\(projectID)/deploys?limit=20"
            guard let url = URL(string: urlStr) else { return nil }
            return CloudAPIRequestSpec(url: url, method: "GET", headers: headers, body: nil)
        }
    }

    public static func buildTriggerDeployRequest(
        provider: CloudDeployProvider,
        token: String,
        projectID: String,
        accountID: String? = nil,
        deployHookURL: String? = nil
    ) -> CloudAPIRequestSpec? {
        if let rawHook = deployHookURL, !rawHook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard isSafePublicHTTPSURL(rawHook), let hookURL = URL(string: rawHook) else {
                return nil
            }
            // Never forward provider API Bearer token to a self-authenticated deploy hook URL.
            return CloudAPIRequestSpec(
                url: hookURL,
                method: "POST",
                headers: ["Accept": "application/json"],
                body: nil
            )
        }

        guard isValidBearerToken(token), isValidIdentifier(projectID) else {
            return nil
        }

        let headers: [String: String] = [
            "Authorization": "Bearer \(token)",
            "Accept": "application/json",
            "Content-Type": "application/json"
        ]

        switch provider {
        case .cloudflarePages:
            guard let acc = accountID, isValidIdentifier(acc) else { return nil }
            let urlStr = "https://\(provider.allowedAPIHost)/client/v4/accounts/\(acc)/pages/projects/\(projectID)/deployments"
            guard let url = URL(string: urlStr) else { return nil }
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: Data("{}".utf8))

        case .vercel:
            var urlStr = "https://\(provider.allowedAPIHost)/v13/deployments"
            if let acc = accountID, !acc.isEmpty {
                guard isValidIdentifier(acc) else { return nil }
                urlStr += "?teamId=\(acc)"
            }
            guard let url = URL(string: urlStr) else { return nil }
            let payload: [String: Any] = [
                "name": projectID,
                "project": projectID,
                "target": "production"
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
                return nil
            }
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: body)

        case .railway:
            guard let url = URL(string: "https://\(provider.allowedAPIHost)/graphql/v2") else {
                return nil
            }
            let payload: [String: Any] = [
                "query": "mutation($serviceId: String!) { serviceInstanceRedeploy(serviceId: $serviceId) }",
                "variables": ["serviceId": projectID]
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
                return nil
            }
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: body)

        case .render:
            let urlStr = "https://\(provider.allowedAPIHost)/v1/services/\(projectID)/deploys"
            guard let url = URL(string: urlStr) else { return nil }
            let body = Data("{\"clearCache\":\"do_not_clear\"}".utf8)
            return CloudAPIRequestSpec(url: url, method: "POST", headers: headers, body: body)
        }
    }

    public static func parseDeployments(
        _ data: Data,
        provider: CloudDeployProvider
    ) -> [CloudDeploymentRecord] {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return []
        }

        switch provider {
        case .cloudflarePages:
            guard let root = json as? [String: Any],
                  let items = root["result"] as? [[String: Any]] else {
                return []
            }
            return items.compactMap { item in
                guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                let latestStage = item["latest_stage"] as? [String: Any]
                let stage = item["stage"] as? [String: Any]
                let status = (latestStage?["status"] as? String)
                    ?? (stage?["status"] as? String)
                    ?? "unknown"
                let env = (item["environment"] as? String) ?? "production"
                let url = normalizePreviewURL(item["url"] as? String)
                let trigger = item["deployment_trigger"] as? [String: Any]
                let meta = trigger?["metadata"] as? [String: Any]
                let commitMsg = meta?["commit_message"] as? String
                let created = (item["created_on"] as? String) ?? ""
                return CloudDeploymentRecord(
                    id: id,
                    provider: .cloudflarePages,
                    status: status,
                    environment: env,
                    previewURL: url,
                    commitMessage: commitMsg,
                    createdAtText: created
                )
            }

        case .vercel:
            guard let root = json as? [String: Any],
                  let items = root["deployments"] as? [[String: Any]] else {
                return []
            }
            return items.compactMap { item in
                guard let id = (item["uid"] as? String) ?? (item["id"] as? String), !id.isEmpty else {
                    return nil
                }
                let status = (item["readyState"] as? String)
                    ?? (item["state"] as? String)
                    ?? "UNKNOWN"
                let env = (item["target"] as? String) ?? "preview"
                let url = normalizePreviewURL(item["url"] as? String)
                let meta = item["meta"] as? [String: Any]
                let commitMsg = (meta?["githubCommitMessage"] as? String)
                    ?? (meta?["gitCommitMessage"] as? String)
                let createdText: String
                if let ms = devOpsJSONNumberToDouble(item["created"]) {
                    createdText = devOpsFormatUTCISO8601(Date(timeIntervalSince1970: ms / 1000.0))
                } else if let ms = devOpsJSONNumberToDouble(item["createdAt"]) {
                    createdText = devOpsFormatUTCISO8601(Date(timeIntervalSince1970: ms / 1000.0))
                } else if let str = item["createdAt"] as? String {
                    createdText = str
                } else {
                    createdText = ""
                }
                return CloudDeploymentRecord(
                    id: id,
                    provider: .vercel,
                    status: status,
                    environment: env,
                    previewURL: url,
                    commitMessage: commitMsg,
                    createdAtText: createdText
                )
            }

        case .railway:
            guard let root = json as? [String: Any],
                  let dataObj = root["data"] as? [String: Any],
                  let deploymentsObj = dataObj["deployments"] as? [String: Any],
                  let edges = deploymentsObj["edges"] as? [[String: Any]] else {
                return []
            }
            return edges.compactMap { edge in
                guard let node = edge["node"] as? [String: Any],
                      let id = node["id"] as? String, !id.isEmpty else {
                    return nil
                }
                let status = (node["status"] as? String) ?? "UNKNOWN"
                let envObj = node["environment"] as? [String: Any]
                let env = (envObj?["name"] as? String) ?? "production"
                let rawURL = (node["staticUrl"] as? String) ?? (node["url"] as? String)
                let url = normalizePreviewURL(rawURL)
                let meta = node["meta"] as? [String: Any]
                let commitMsg = (meta?["commitMessage"] as? String)
                    ?? (meta?["message"] as? String)
                let created = (node["createdAt"] as? String) ?? ""
                return CloudDeploymentRecord(
                    id: id,
                    provider: .railway,
                    status: status,
                    environment: env,
                    previewURL: url,
                    commitMessage: commitMsg,
                    createdAtText: created
                )
            }

        case .render:
            guard let items = json as? [[String: Any]] else {
                return []
            }
            return items.compactMap { rawItem in
                let deploy = (rawItem["deploy"] as? [String: Any]) ?? rawItem
                guard let id = deploy["id"] as? String, !id.isEmpty else { return nil }
                let status = (deploy["status"] as? String) ?? "unknown"
                let env = (deploy["trigger"] as? String) ?? "production"
                let url = normalizePreviewURL(deploy["url"] as? String)
                let commitObj = deploy["commit"] as? [String: Any]
                let commitMsg = commitObj?["message"] as? String
                let created = (deploy["createdAt"] as? String) ?? ""
                return CloudDeploymentRecord(
                    id: id,
                    provider: .render,
                    status: status,
                    environment: env,
                    previewURL: url,
                    commitMessage: commitMsg,
                    createdAtText: created
                )
            }
        }
    }

    private static func normalizePreviewURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") {
            return trimmed
        }
        return "https://\(trimmed)"
    }
}

// MARK: - #29 SFTP Dual-Pane & SSH ProxyJump
