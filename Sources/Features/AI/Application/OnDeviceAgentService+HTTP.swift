import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

extension OnDeviceAgentService {
    func executeAgentHTTPRequest(
        url: URL,
        method: String,
        headersJSON: String?,
        body: String?,
        allowedLiveServerPort: Int?
    ) async -> (ok: Bool, output: String, mutatedPaths: [String]) {
        guard let initialHost = url.host?.lowercased(), !initialHost.isEmpty else {
            return (false, "Blocked URL without a valid host (SSRF guard): \(url.absoluteString)", [])
        }
        let isLocalLiveServer = (url.scheme?.lowercased() == "http")
            && (initialHost == "127.0.0.1" || initialHost == "localhost")
            && (allowedLiveServerPort != nil && url.port == allowedLiveServerPort)

        if !isLocalLiveServer {
            let dnsAllowed = await Task.detached(priority: .userInitiated) {
                OnDeviceAgentService.resolveAndValidatePublicHost(initialHost)
            }.value
            guard dnsAllowed else {
                return (false, "Blocked host resolving to non-public or private IP (SSRF DNS guard): \(initialHost)", [])
            }
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 12
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = SafeAgentHTTPRedirectDelegate(
            allowedLiveServerPort: allowedLiveServerPort,
            originalURL: url,
            initialWasLocalhost: isLocalLiveServer
        )
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 12
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")

        var hasContentType = false
        let blockedHeaders: Set<String> = ["host", "content-length", "connection", "transfer-encoding", "proxy-authorization"]
        if let rawHeaders = headersJSON?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawHeaders.isEmpty,
           let hData = rawHeaders.data(using: .utf8),
           let hObj = try? JSONSerialization.jsonObject(with: hData) as? [String: Any] {
            for (k, v) in hObj {
                let cleanKey = k.trimmingCharacters(in: .whitespacesAndNewlines)
                let lowerKey = cleanKey.lowercased()
                guard !cleanKey.isEmpty,
                      !cleanKey.contains("\r"),
                      !cleanKey.contains("\n"),
                      !blockedHeaders.contains(lowerKey) else { continue }
                let strVal: String
                if let s = v as? String {
                    strVal = s
                } else if let n = v as? NSNumber {
                    #if canImport(CoreFoundation)
                    if CFGetTypeID(n) == CFBooleanGetTypeID() {
                        strVal = n.boolValue ? "true" : "false"
                    } else {
                        strVal = n.stringValue
                    }
                    #else
                    strVal = n.stringValue
                    #endif
                } else {
                    continue
                }
                guard !strVal.contains("\r"), !strVal.contains("\n") else { continue }
                req.setValue(strVal, forHTTPHeaderField: cleanKey)
                if lowerKey == "content-type" { hasContentType = true }
            }
        }

        if method != "GET" && method != "HEAD", let body, !body.isEmpty {
            req.httpBody = Data(body.utf8)
            let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !hasContentType && (trimmedBody.hasPrefix("{") || trimmedBody.hasPrefix("[")) {
                req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        }

        let t0 = Date()
        do {
            let (bytes, response) = try await session.bytes(for: req, delegate: delegate)
            if delegate.didBlockUnsafeRedirect {
                let blockedTarget = delegate.blockedRedirectTarget
                    ?? (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location")
                    ?? "(unknown)"
                return (false, "Blocked unsafe HTTP redirect (SSRF guard): \(blockedTarget)", [])
            }
            let effectiveLivePort = isLocalLiveServer ? allowedLiveServerPort : nil
            if let finalURL = response.url?.absoluteString,
               !AgentToolkitV3Core.isAllowedAgentHTTPURL(finalURL, allowedLiveServerPort: effectiveLivePort) {
                return (false, "Blocked redirect to unsafe destination: \(finalURL)", [])
            }

            let maxReadBytes = 64 * 1024
            var data = Data()
            data.reserveCapacity(8192)
            for try await byte in bytes {
                try Task.checkCancellation()
                data.append(byte)
                if data.count >= maxReadBytes {
                    bytes.task.cancel()
                    break
                }
            }
            try Task.checkCancellation()
            let metricsFinished = await delegate.waitForMetricsIfNeeded()
            let finalHost = response.url?.host?.lowercased() ?? ""
            let finalIsLocalLiveServer = isLocalLiveServer
                && response.url?.scheme?.lowercased() == "http"
                && (finalHost == "127.0.0.1" || finalHost == "localhost")
                && allowedLiveServerPort != nil
                && response.url?.port == allowedLiveServerPort
            if (!finalIsLocalLiveServer && !metricsFinished) || delegate.didConnectToNonPublicIP {
                let peer = delegate.blockedPeerIP ?? (metricsFinished ? "(non-public IP)" : "(unverified peer IP)")
                return (false, "Blocked response from non-public or unverified peer IP (SSRF DNS rebinding guard): \(peer)", [])
            }

            let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            var headerLines: [String] = []
            if let http = response as? HTTPURLResponse {
                let interestingKeys = ["content-type", "content-length", "location", "cache-control", "x-request-id"]
                for (k, v) in http.allHeaderFields {
                    let keyStr = String(describing: k)
                    if interestingKeys.contains(keyStr.lowercased()) {
                        headerLines.append("\(keyStr): \(v)")
                    }
                }
            }

            let maxBodyChars = 8192
            let decoded = String(decoding: data, as: UTF8.self)
            let truncated = decoded.count > maxBodyChars || data.count >= maxReadBytes
            let bodyPreview = truncated
                ? String(decoded.prefix(maxBodyChars)) + "\n… [truncated to 8 KiB]"
                : decoded

            var out = "HTTP \(statusCode) \(method) \(url.absoluteString) (\(elapsedMs)ms, \(data.count) bytes)"
            if !headerLines.isEmpty {
                out += "\nHeaders:\n" + headerLines.sorted().joined(separator: "\n")
            }
            if !bodyPreview.isEmpty {
                out += "\n\nBody:\n\(bodyPreview)"
            }
            return ((200..<400).contains(statusCode), out, [])
        } catch {
            return (false, "HTTP request failed: \(error.localizedDescription)", [])
        }
    }

    private func appendUniqueTurnWebCitations(_ citations: [AIWebSearchResult]) {
        guard !citations.isEmpty else { return }
        var seenURLs = Set(turnWebCitations.map { $0.url.lowercased() })
        for item in citations {
            let key = item.url.lowercased()
            if !key.isEmpty && seenURLs.insert(key).inserted {
                turnWebCitations.append(item)
            }
        }
    }

    public func executeWebSearch(
        query rawQuery: String,
        maxResults: Int = 5
    ) async -> (ok: Bool, summary: String, citations: [AIWebSearchResult]) {
        if AIWebSearchCore.containsSecretLikeToken(rawQuery) {
            return (false, "Web search query appears to contain a secret or credential.", [])
        }
        let cleanQuery = AIWebSearchCore.sanitizeQuery(rawQuery)
        guard !cleanQuery.isEmpty else {
            return (false, "Web search requires a non-empty query.", [])
        }
        if AIWebSearchCore.containsSecretLikeToken(cleanQuery) {
            return (false, "Web search query appears to contain a secret or credential.", [])
        }

        let capturedRunID = activeRunID
        let clampedMax = max(1, min(5, maxResults))
        let endpoints = [
            "https://html.duckduckgo.com/html/",
            "https://lite.duckduckgo.com/lite/"
        ]

        var lastErrorDescription: String? = nil
        for endpointBase in endpoints {
            guard var comps = URLComponents(string: endpointBase) else { continue }
            comps.queryItems = [URLQueryItem(name: "q", value: cleanQuery)]
            guard let url = comps.url,
                  let host = url.host?.lowercased(),
                  !host.isEmpty else {
                continue
            }

            let dnsAllowed = await Task.detached(priority: .userInitiated) {
                OnDeviceAgentService.resolveAndValidatePublicHost(host)
            }.value
            guard dnsAllowed else {
                lastErrorDescription = "Blocked host resolving to non-public or private IP: \(host)"
                continue
            }

            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 12
            cfg.timeoutIntervalForResource = 12
            cfg.httpShouldSetCookies = false
            cfg.httpCookieAcceptPolicy = .never
            cfg.urlCache = nil
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            let delegate = SafeAgentHTTPRedirectDelegate(
                allowedLiveServerPort: nil,
                originalURL: url,
                initialWasLocalhost: false
            )
            let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
            defer { session.invalidateAndCancel() }

            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 12
            req.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                forHTTPHeaderField: "User-Agent"
            )
            req.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            req.setValue("en-US,en;q=0.9,vi;q=0.8", forHTTPHeaderField: "Accept-Language")

            do {
                let (bytes, response) = try await session.bytes(for: req, delegate: delegate)
                if delegate.didBlockUnsafeRedirect {
                    lastErrorDescription = "Blocked unsafe redirect during web search."
                    continue
                }
                if let finalURL = response.url?.absoluteString,
                   !AgentToolkitV3Core.isAllowedAgentHTTPURL(finalURL, allowedLiveServerPort: nil) {
                    lastErrorDescription = "Blocked redirect to unsafe destination: \(finalURL)"
                    continue
                }
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard statusCode == 200 else {
                    lastErrorDescription = "HTTP \(statusCode) while searching \(host)"
                    continue
                }

                let maxBytes = 512 * 1024
                var data = Data()
                data.reserveCapacity(32 * 1024)
                for try await byte in bytes {
                    try Task.checkCancellation()
                    data.append(byte)
                    if data.count >= maxBytes {
                        bytes.task.cancel()
                        break
                    }
                }
                try Task.checkCancellation()
                let metricsFinished = await delegate.waitForMetricsIfNeeded()
                if !metricsFinished || delegate.didConnectToNonPublicIP {
                    let peer = delegate.blockedPeerIP ?? (metricsFinished ? "(non-public IP)" : "(unverified peer IP)")
                    lastErrorDescription = "Blocked web search response from non-public or unverified peer IP (SSRF guard): \(peer)"
                    continue
                }

                let html = String(decoding: data, as: UTF8.self)
                let results = AIWebSearchCore.parseDuckDuckGoHTML(html, maxResults: clampedMax)
                if !results.isEmpty {
                    if self.activeRunID == capturedRunID {
                        appendUniqueTurnWebCitations(results)
                    }
                    let formatted = AIWebSearchCore.formatSearchResultsForAgent(query: cleanQuery, results: results)
                    return (true, formatted, results)
                }
            } catch {
                if Task.isCancelled || error is CancellationError {
                    return (false, "Web search cancelled.", [])
                }
                lastErrorDescription = error.localizedDescription
            }
        }

        if let lastErrorDescription, !lastErrorDescription.isEmpty {
            let emptySummary = AIWebSearchCore.formatSearchResultsForAgent(query: cleanQuery, results: [])
            return (false, "\(emptySummary)\n(\(lastErrorDescription))", [])
        }
        let emptySummary = AIWebSearchCore.formatSearchResultsForAgent(query: cleanQuery, results: [])
        return (true, emptySummary, [])
    }

    func fetchPublicDocs(url: URL) async -> (ok: Bool, output: String, mutatedPaths: [String]) {
        guard let initialHost = url.host, !initialHost.isEmpty else {
            return (false, "Blocked URL without a valid host (SSRF guard): \(url.absoluteString)", [])
        }
        let dnsAllowed = await Task.detached(priority: .userInitiated) {
            OnDeviceAgentService.resolveAndValidatePublicHost(initialHost)
        }.value
        guard dnsAllowed else {
            return (false, "Blocked host resolving to non-public or private IP (SSRF DNS guard): \(initialHost)", [])
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 12
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = SafeDocsRedirectDelegate()
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        req.setValue("text/plain, text/markdown, text/html, application/json;q=0.9", forHTTPHeaderField: "Accept")

        do {
            let (bytes, response) = try await session.bytes(for: req, delegate: delegate)
            if let finalURL = response.url?.absoluteString,
               !OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(finalURL) {
                return (false, "Blocked redirect to unsafe destination: \(finalURL)", [])
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return (false, "HTTP \(http.statusCode) while fetching \(url.absoluteString)", [])
            }
            let maxBytes = 256 * 1024
            var data = Data()
            data.reserveCapacity(min(64 * 1024, maxBytes))
            for try await byte in bytes {
                try Task.checkCancellation()
                data.append(byte)
                if data.count >= maxBytes {
                    bytes.task.cancel()
                    break
                }
            }
            try Task.checkCancellation()
            let metricsFinished = await delegate.waitForMetricsIfNeeded()
            if !metricsFinished || delegate.didConnectToNonPublicIP {
                let peer = delegate.blockedPeerIP ?? (metricsFinished ? "(non-public IP)" : "(unverified peer IP)")
                return (false, "Blocked docs response from non-public or unverified peer IP (SSRF DNS rebinding guard): \(peer)", [])
            }
            let rawText = String(decoding: data, as: UTF8.self)
            let cleaned = Self.stripHTMLToPlainText(rawText)
            let clipped = String(cleaned.prefix(12_000))
            return (true, "Fetched \(url.absoluteString) (\(data.count) bytes):\n\n\(clipped)", [])
        } catch {
            return (false, "Failed to fetch docs: \(error.localizedDescription)", [])
        }
    }

    private static func stripHTMLToPlainText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("<") && (trimmed.lowercased().contains("<html") || trimmed.lowercased().contains("<body") || trimmed.lowercased().contains("<div") || trimmed.lowercased().contains("<p")) else {
            return trimmed
        }
        var text = raw
        let removeBlocks = [
            #"<script\b[^>]*>[\s\S]*?</script>"#,
            #"<style\b[^>]*>[\s\S]*?</style>"#,
            #"<noscript\b[^>]*>[\s\S]*?</noscript>"#,
            #"<!--[\s\S]*?-->"#
        ]
        for pattern in removeBlocks {
            if let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let ns = text as NSString
                text = rx.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: " ")
            }
        }
        if let blockRx = try? NSRegularExpression(pattern: #"</?(?:p|div|br|li|h[1-6]|tr|pre|code|section|article)\b[^>]*>"#, options: [.caseInsensitive]) {
            let ns = text as NSString
            text = blockRx.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "\n")
        }
        if let tagRx = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: []) {
            let ns = text as NSString
            text = tagRx.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'")
        ]
        for (k, v) in entities {
            text = text.replacingOccurrences(of: k, with: v)
        }
        return text
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
