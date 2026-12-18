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

public enum AIProviderClient {
    static let redirectGuardDelegate = AIProviderRedirectGuardDelegate()

    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 180
        cfg.timeoutIntervalForResource = 900
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.urlCredentialStorage = nil
        cfg.allowsConstrainedNetworkAccess = true
        cfg.allowsExpensiveNetworkAccess = true
        cfg.multipathServiceType = .none
        return URLSession(configuration: cfg, delegate: redirectGuardDelegate, delegateQueue: nil)
    }()

    static let streamingSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 900
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.urlCredentialStorage = nil
        cfg.allowsConstrainedNetworkAccess = true
        cfg.allowsExpensiveNetworkAccess = true
        cfg.multipathServiceType = .none
        return URLSession(configuration: cfg, delegate: redirectGuardDelegate, delegateQueue: nil)
    }()

    private final class PrewarmTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var lastByHost: [String: TimeInterval] = [:]
        private let debounceInterval: TimeInterval = 45

        func shouldPrewarm(host: String, now: TimeInterval) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if let last = lastByHost[host], (now - last) < debounceInterval {
                return false
            }
            lastByHost[host] = now
            if lastByHost.count > 64 {
                lastByHost = lastByHost.filter { (now - $0.value) < debounceInterval }
            }
            return true
        }
    }

    private static let prewarmTracker = PrewarmTracker()

    /// Warms DNS + TCP + TLS 1.3 + HTTP/2 connection pool for a public `https://` provider origin.
    /// Debounced per host (at most once every 45s) using a lightweight detached HEAD probe.
    public static func prewarmConnection(baseURLString: String) {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              AgentToolkitV3Core.isAllowedAgentHTTPURL(trimmed, allowedLiveServerPort: nil),
              let parsed = URL(string: trimmed),
              parsed.scheme?.lowercased() == "https",
              let rawHost = parsed.host?.lowercased(),
              !AIProviderRedirectGuardDelegate.isNonPublicOrLocalHostLiteral(rawHost) else {
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        guard prewarmTracker.shouldPrewarm(host: rawHost, now: now) else { return }

        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = rawHost
        comps.port = parsed.port
        comps.path = "/"
        guard let originURL = comps.url else { return }

        Task.detached(priority: .utility) {
            guard !AIProviderRedirectGuardDelegate.isCloudMetadataHost(rawHost),
                  AIProviderRedirectGuardDelegate.isSafePublicHost(rawHost) else {
                return
            }
            var req = URLRequest(url: originURL)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 3
            req.cachePolicy = .reloadIgnoringLocalCacheData
            applyStandardHeaders(to: &req)
            _ = try? await streamingSession.data(for: req)
        }
    }

    public static func defaultUserAgentString() -> String {
        let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "5.3.0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "3012/\(appVersion) (iOS \(os.majorVersion).\(os.minorVersion))"
    }

    static func applyStandardHeaders(to req: inout URLRequest) {
        let hasUA = req.allHTTPHeaderFields?.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) ?? false
        if !hasUA {
            req.setValue(defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        }
    }

    private static let placeholderRegex: NSRegularExpression = {
        // Pattern is a compile-time constant and cannot fail.
        try! NSRegularExpression(pattern: #"\{\{[a-z_]+\}\}"#)
    }()

    static let rfc3986Unreserved: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    static func substitutePlaceholders(in template: String, values: [String: String]) -> String {
        let ns = template as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let matches = placeholderRegex.matches(in: template, range: fullRange)
        guard !matches.isEmpty else { return template }

        var result = ""
        result.reserveCapacity(template.count)
        var cursor = 0
        for match in matches {
            let range = match.range
            if range.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
            }
            let token = ns.substring(with: range)
            result += values[token] ?? token
            cursor = range.location + range.length
        }
        if cursor < ns.length {
            result += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return result
    }

    static let isoLock = NSLock()
    static let isoFractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let isoStandardFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func normalizedBase(_ raw: String) -> String {
        AIURLBuilder.normalize(raw).url
    }

    static func hostMatches(_ rawBase: String, domain: String) -> Bool {
        let trimmed = rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !normalizedDomain.isEmpty else { return false }
        let parsedURL = URL(string: trimmed)
            ?? (trimmed.contains("://") ? nil : URL(string: "https://\(trimmed)"))
        guard let rawHost = parsedURL?.host?.lowercased(), !rawHost.isEmpty else {
            return false
        }
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        return host == normalizedDomain || host.hasSuffix("." + normalizedDomain)
    }

    static func mergeCommaSeparatedTokens(existing: String, incoming: String) -> String {
        var ordered: [String] = []
        var seen = Set<String>()
        for raw in [existing, incoming] {
            for part in raw.split(separator: ",") {
                let token = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty else { continue }
                if seen.insert(token.lowercased()).inserted {
                    ordered.append(token)
                }
            }
        }
        return ordered.joined(separator: ",")
    }

    static func applyExtraHeaders(_ extraHeaders: [String: String], to req: inout URLRequest) {
        let internalKeys: Set<String> = ["x-anthropic-auth-mode", "x-google-auth-mode"]
        for (k, v) in extraHeaders {
            let trimmedKey = k.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty, !internalKeys.contains(trimmedKey.lowercased()) else { continue }
            if trimmedKey.caseInsensitiveCompare("Authorization") == .orderedSame {
                let trimmedVal = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedVal.isEmpty || trimmedVal.caseInsensitiveCompare("Bearer") == .orderedSame {
                    continue
                }
            }
            if trimmedKey.caseInsensitiveCompare("anthropic-beta") == .orderedSame {
                let existing = req.value(forHTTPHeaderField: "anthropic-beta") ?? ""
                let merged = mergeCommaSeparatedTokens(existing: existing, incoming: v)
                if !merged.isEmpty {
                    req.setValue(merged, forHTTPHeaderField: "anthropic-beta")
                }
                continue
            }
            req.setValue(v, forHTTPHeaderField: trimmedKey)
        }
    }
}
