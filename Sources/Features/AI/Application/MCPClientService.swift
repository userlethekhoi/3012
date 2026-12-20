import Combine
import Darwin
import Foundation

public enum MCPServiceError: LocalizedError, Sendable {
    case unsafeURL(String)
    case dnsBlocked(String)
    case serverNotFound(String)
    case serverDisabled(String)
    case invalidToolName(String)
    case invalidRequestPayload
    case responseTooLarge(Int)
    case httpError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .unsafeURL(let raw):
            return L10n.tr(
                "URL MCP không hợp lệ hoặc bị chặn bởi hàng rào SSRF (chỉ chấp nhận HTTPS công khai): \(raw)",
                "Invalid or SSRF-blocked MCP URL (public HTTPS required): {0}", values: ["\(raw)"])
        case .dnsBlocked(let host):
            return L10n.tr(
                "Tên miền MCP '\(host)' phân giải về IP nội bộ/không công khai (bị chặn bởi SSRF DNS Guard).",
                "MCP host '{0}' resolved to a non-public/private IP (blocked by SSRF DNS Guard).", values: ["\(host)"])
        case .serverNotFound(let slug):
            return L10n.tr(
                "Không tìm thấy máy chủ MCP khớp với '\(slug)'.",
                "No MCP server found matching '{0}'.", values: ["\(slug)"])
        case .serverDisabled(let name):
            return L10n.tr(
                "Máy chủ MCP '\(name)' đang tắt.",
                "MCP server '{0}' is currently disabled.", values: ["\(name)"])
        case .invalidToolName(let name):
            return L10n.tr(
                "Tên công cụ MCP không hợp lệ: \(name)",
                "Invalid qualified MCP tool name: {0}", values: ["\(name)"])
        case .invalidRequestPayload:
            return L10n.tr(
                "Không thể đóng gói yêu cầu JSON-RPC cho công cụ MCP.",
                "Could not encode JSON-RPC payload for MCP request."
            )
        case .responseTooLarge(let maxBytes):
            return L10n.tr(
                "Phản hồi từ máy chủ MCP vượt quá giới hạn \(maxBytes / (1024 * 1024)) MiB.",
                "MCP server response exceeded the {0} MiB limit.", values: ["\(maxBytes / (1024 * 1024))"])
        case .httpError(let status, let detail):
            return detail.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(detail)"
        }
    }
}

private final class SafeMCPRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    private let originalHost: String
    private let originalPort: Int
    private let authHeaderName: String

    private let stateLock = NSLock()
    private var _didFinishMetrics = false
    private var _didConnectToNonPublicIP = false
    private var _blockedPeerIP: String?
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    var didConnectToNonPublicIP: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didConnectToNonPublicIP
    }

    var blockedPeerIP: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _blockedPeerIP
    }

    private func hasFinishedMetrics() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didFinishMetrics
    }

    private func installMetricsWaiter(_ continuation: CheckedContinuation<Bool, Never>) -> WaiterInstallResult {
        stateLock.lock()
        if _didFinishMetrics {
            stateLock.unlock()
            return .alreadyFinished
        }
        if Task.isCancelled {
            stateLock.unlock()
            return .cancelled
        }
        _metricsWaiters.append(continuation)
        stateLock.unlock()
        return .installed
    }

    private func drainMetricsWaiters() {
        stateLock.lock()
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        let finished = _didFinishMetrics
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finished)
        }
    }

    private func recordMetricsPeerIPCheck(nonPublicIP: String?) {
        stateLock.lock()
        if let nonPublicIP {
            _didConnectToNonPublicIP = true
            if _blockedPeerIP == nil {
                _blockedPeerIP = nonPublicIP
            }
        }
        _didFinishMetrics = true
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
    }

    func waitForMetricsIfNeeded(timeoutNanoseconds: UInt64 = 500_000_000) async -> Bool {
        if hasFinishedMetrics() { return true }
        if Task.isCancelled { return hasFinishedMetrics() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                switch installMetricsWaiter(continuation) {
                case .installed:
                    Task.detached(priority: .utility) { [weak self] in
                        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                        self?.drainMetricsWaiters()
                    }
                case .alreadyFinished:
                    continuation.resume(returning: true)
                case .cancelled:
                    continuation.resume(returning: false)
                }
            }
        } onCancel: {
            self.drainMetricsWaiters()
        }
    }

    init(originalHost: String, originalPort: Int?, authHeaderName: String) {
        self.originalHost = originalHost.lowercased()
        self.originalPort = originalPort ?? 443
        self.authHeaderName = authHeaderName
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURLObj = request.url,
              MCPClientCore.isSafePublicHTTPSURL(targetURLObj.absoluteString),
              let targetHost = targetURLObj.host,
              MCPClientService.resolveAndValidatePublicHost(targetHost) else {
            completionHandler(nil)
            return
        }
        var sanitized = request
        let targetPort = targetURLObj.port ?? 443
        let isCrossOrigin = (targetHost.lowercased() != originalHost) || (targetPort != originalPort)
        if isCrossOrigin {
            let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            let nextMethod = (request.httpMethod ?? "GET").uppercased()
            let isSafeRead = (origMethod == "GET" || origMethod == "HEAD") && (nextMethod == "GET" || nextMethod == "HEAD")
            if !isSafeRead || request.httpBody != nil || request.httpBodyStream != nil {
                completionHandler(nil)
                return
            }
            var blockedLower: Set<String> = [
                "authorization",
                "proxy-authorization",
                "cookie",
                "mcp-session-id"
            ]
            let loweredAuth = authHeaderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !loweredAuth.isEmpty {
                blockedLower.insert(loweredAuth)
            }
            if let existingHeaders = sanitized.allHTTPHeaderFields {
                for key in existingHeaders.keys where blockedLower.contains(key.lowercased()) {
                    sanitized.setValue(nil, forHTTPHeaderField: key)
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
            sanitized.setValue(nil, forHTTPHeaderField: "Mcp-Session-Id")
            if !authHeaderName.isEmpty {
                sanitized.setValue(nil, forHTTPHeaderField: authHeaderName)
            }
        }
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        var blockedIP: String? = nil
        var verifiedPublicPeerCount = 0
        for transaction in metrics.transactionMetrics {
            if let rawAddress = transaction.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawAddress.isEmpty {
                if !MCPClientService.isPublicIPAddressString(rawAddress) {
                    blockedIP = rawAddress
                    break
                }
                verifiedPublicPeerCount += 1
            } else if transaction.resourceFetchType != .localCache {
                blockedIP = "unverified-peer"
                break
            }
        }
        if blockedIP == nil && verifiedPublicPeerCount == 0 {
            blockedIP = "unverified-peer"
        }
        if blockedIP != nil {
            task.cancel()
        }
        recordMetricsPeerIPCheck(nonPublicIP: blockedIP)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        drainMetricsWaiters()
    }
}

/// Manages remote HTTPS MCP (Model Context Protocol) servers, Keychain-backed auth tokens,
/// tool discovery (`initialize` + `tools/list`), and SSRF-guarded JSON-RPC `tools/call` dispatch.
@MainActor
public final class MCPClientService: ObservableObject {
    public static let shared = MCPClientService()

    private static let serversStorageKey = "3012.mcp.servers.v1"
    private static let discoveryTimeoutSeconds: TimeInterval = 15
    private static let callTimeoutSeconds: TimeInterval = 30
    private static let maxResponseBytes: Int = 2 * 1024 * 1024
    private static let reservedAuthHeaderNames: Set<String> = [
        "host",
        "content-length",
        "transfer-encoding",
        "connection",
        "mcp-session-id",
        "content-type",
        "accept"
    ]

    @Published public private(set) var servers: [MCPServerConfig] = []
    @Published public private(set) var toolsByServer: [UUID: [MCPToolDescriptor]] = [:]
    @Published public private(set) var serverErrors: [UUID: String] = [:]
    @Published public private(set) var isRefreshing: Bool = false

    private var sessionIDsByServer: [UUID: String] = [:]
    private var nextRequestID: Int = 1

    private func enabledServerSlugCounts() -> [String: Int] {
        var counts: [String: Int] = [:]
        for server in servers where server.isEnabled {
            counts[server.slug, default: 0] += 1
        }
        return counts
    }

    private func effectiveSlug(for server: MCPServerConfig, enabledSlugCounts: [String: Int]) -> String {
        let base = server.slug
        guard (enabledSlugCounts[base] ?? 0) > 1 else {
            return base
        }
        let shortID = String(server.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(6))
        let maxBaseLen = max(1, 24 - 1 - shortID.count)
        let clippedBase = MCPClientCore.sanitizeSlug(base, maxLength: maxBaseLen)
        return MCPClientCore.sanitizeSlug("\(clippedBase)_\(shortID)", maxLength: 24)
    }

    public var allEnabledTools: [MCPToolDescriptor] {
        let slugCounts = enabledServerSlugCounts()
        var result: [MCPToolDescriptor] = []
        var seenQualified: Set<String> = []
        for server in servers where server.isEnabled {
            guard let list = toolsByServer[server.id] else { continue }
            let resolvedSlug = effectiveSlug(for: server, enabledSlugCounts: slugCounts)
            for tool in list {
                let effectiveTool: MCPToolDescriptor
                if tool.serverSlug == resolvedSlug {
                    effectiveTool = tool
                } else {
                    effectiveTool = MCPToolDescriptor(
                        serverID: tool.serverID,
                        serverSlug: resolvedSlug,
                        serverName: tool.serverName,
                        name: tool.name,
                        description: tool.description,
                        inputSchemaJSON: tool.inputSchemaJSON,
                        readOnlyHint: tool.readOnlyHint,
                        destructiveHint: tool.destructiveHint
                    )
                }
                if seenQualified.insert(effectiveTool.qualifiedName).inserted {
                    result.append(effectiveTool)
                }
            }
        }
        return result
    }

    public init() {
        loadServers()
    }

    // MARK: - Server Management & Keychain Auth

    @discardableResult
    public func addServer(
        name: String,
        endpointURL: String,
        isEnabled: Bool = true,
        authHeaderName: String = "Authorization",
        authHeaderPrefix: String = "Bearer ",
        authToken: String? = nil
    ) -> MCPServerConfig {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanURL = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHeader = Self.sanitizedAuthHeaderName(authHeaderName)
        let cleanPrefix = Self.sanitizedAuthHeaderPrefix(authHeaderPrefix)
        let config = MCPServerConfig(
            name: cleanName.isEmpty ? "MCP Server" : cleanName,
            endpointURL: cleanURL,
            isEnabled: isEnabled,
            authHeaderName: cleanHeader,
            authHeaderPrefix: cleanPrefix
        )
        addServer(config, authToken: authToken)
        return config
    }

    public func addServer(_ config: MCPServerConfig, authToken: String? = nil) {
        let cleanConfig = Self.sanitizedServerConfig(config)
        servers.append(cleanConfig)
        persistServers()
        if let token = authToken {
            setAuthToken(token, for: cleanConfig.id)
        }
    }

    public func updateServer(_ config: MCPServerConfig) {
        guard let idx = servers.firstIndex(where: { $0.id == config.id }) else { return }
        let cleanConfig = Self.sanitizedServerConfig(config)
        let endpointChanged = (servers[idx].endpointURL != cleanConfig.endpointURL)
        servers[idx] = cleanConfig
        if endpointChanged {
            sessionIDsByServer[cleanConfig.id] = nil
            toolsByServer[cleanConfig.id] = nil
            serverErrors[cleanConfig.id] = nil
        }
        if !cleanConfig.isEnabled {
            serverErrors[cleanConfig.id] = nil
        }
        persistServers()
    }

    public func deleteServer(id: UUID) {
        if let existing = servers.first(where: { $0.id == id }) {
            KeychainVault.delete(forKey: existing.keychainAccountKey)
        } else {
            KeychainVault.delete(forKey: "mcp_server_token_\(id.uuidString)")
        }
        servers.removeAll { $0.id == id }
        toolsByServer[id] = nil
        serverErrors[id] = nil
        sessionIDsByServer[id] = nil
        persistServers()
    }

    public func setAuthToken(_ token: String, for serverID: UUID) {
        let accountKey = servers.first(where: { $0.id == serverID })?.keychainAccountKey
            ?? "mcp_server_token_\(serverID.uuidString)"
        let trimmed = Self.stripHeaderLineBreaks(token).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainVault.delete(forKey: accountKey)
        } else {
            KeychainVault.saveString(trimmed, forKey: accountKey)
        }
        sessionIDsByServer[serverID] = nil
    }

    public func hasAuthToken(for serverID: UUID) -> Bool {
        let accountKey = servers.first(where: { $0.id == serverID })?.keychainAccountKey
            ?? "mcp_server_token_\(serverID.uuidString)"
        guard let raw = KeychainVault.loadString(forKey: accountKey) else { return false }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func descriptor(forQualifiedName qualifiedName: String) -> MCPToolDescriptor? {
        allEnabledTools.first(where: { $0.qualifiedName == qualifiedName })
    }

    // MARK: - Discovery & Refresh

    private func isCurrentServer(_ server: MCPServerConfig) -> Bool {
        servers.first(where: { $0.id == server.id })?.endpointURL == server.endpointURL
    }

    public func refreshTools(for serverID: UUID) async {
        guard let server = servers.first(where: { $0.id == serverID }) else { return }
        guard MCPClientCore.isSafePublicHTTPSURL(server.endpointURL) else {
            toolsByServer[serverID] = []
            serverErrors[serverID] = MCPServiceError.unsafeURL(server.endpointURL).localizedDescription
            return
        }

        do {
            try await validatePublicEndpoint(server.endpointURL)
            guard isCurrentServer(server) else { return }
            if let initBody = MCPClientCore.buildInitializeRequest(id: allocateRequestID()) {
                let initResponse = try await postJSONRPC(
                    body: initBody,
                    to: server,
                    timeout: Self.discoveryTimeoutSeconds
                )
                guard isCurrentServer(server) else { return }
                if let sid = initResponse.sessionID, !sid.isEmpty {
                    sessionIDsByServer[serverID] = sid
                }
            }

            guard let listBody = MCPClientCore.buildListToolsRequest(id: allocateRequestID()) else {
                throw MCPServiceError.invalidRequestPayload
            }
            let listResponse = try await postJSONRPC(
                body: listBody,
                to: server,
                timeout: Self.discoveryTimeoutSeconds
            )
            guard isCurrentServer(server) else { return }
            if let sid = listResponse.sessionID, !sid.isEmpty {
                sessionIDsByServer[serverID] = sid
            }

            let discovered = try MCPClientCore.parseToolsListResponse(
                listResponse.data,
                server: server,
                contentType: listResponse.contentType
            )
            guard isCurrentServer(server) else { return }
            toolsByServer[serverID] = discovered
            serverErrors[serverID] = nil
        } catch {
            if Task.isCancelled { return }
            guard isCurrentServer(server) else { return }
            serverErrors[serverID] = error.localizedDescription
        }
    }

    public func refreshAllEnabledServers() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let enabledIDs = servers.filter(\.isEnabled).map(\.id)
        for id in enabledIDs {
            if Task.isCancelled { break }
            await refreshTools(for: id)
        }
    }

    // MARK: - Tool Invocation

    public func callTool(qualifiedName: String, arguments: [String: Any]) async throws -> MCPToolCallResult {
        let server: MCPServerConfig
        let actualToolName: String

        if let exactDescriptor = descriptor(forQualifiedName: qualifiedName),
           let matchedServer = servers.first(where: { $0.id == exactDescriptor.serverID && $0.isEnabled }) {
            server = matchedServer
            actualToolName = exactDescriptor.name
        } else if let parsed = MCPClientCore.parseQualifiedToolName(qualifiedName) {
            let slugCounts = enabledServerSlugCounts()
            if let exactEffectiveMatch = servers.first(where: {
                $0.isEnabled && effectiveSlug(for: $0, enabledSlugCounts: slugCounts) == parsed.serverSlug
            }) {
                server = exactEffectiveMatch
                actualToolName = parsed.toolName
            } else if let matchedServer = servers.first(where: { $0.isEnabled && $0.slug == parsed.serverSlug }) {
                server = matchedServer
                actualToolName = parsed.toolName
            } else if let disabledServer = servers.first(where: { !$0.isEnabled && $0.slug == parsed.serverSlug }) {
                throw MCPServiceError.serverDisabled(disabledServer.name)
            } else {
                throw MCPServiceError.serverNotFound(parsed.serverSlug)
            }
        } else {
            throw MCPServiceError.invalidToolName(qualifiedName)
        }

        guard server.isEnabled else {
            throw MCPServiceError.serverDisabled(server.name)
        }

        // Always enforce SSRF public HTTPS + DNS validation before every outbound MCP request.
        try await validatePublicEndpoint(server.endpointURL)
        guard isCurrentServer(server) else {
            throw MCPServiceError.serverNotFound(server.slug)
        }

        if sessionIDsByServer[server.id] == nil,
           let initBody = MCPClientCore.buildInitializeRequest(id: allocateRequestID()) {
            let initRes = try? await postJSONRPC(
                body: initBody,
                to: server,
                timeout: Self.discoveryTimeoutSeconds
            )
            guard isCurrentServer(server) else {
                throw MCPServiceError.serverNotFound(server.slug)
            }
            if let sid = initRes?.sessionID, !sid.isEmpty {
                sessionIDsByServer[server.id] = sid
            }
        }

        guard let callBody = MCPClientCore.buildCallToolRequest(
            id: allocateRequestID(),
            toolName: actualToolName,
            arguments: arguments
        ) else {
            throw MCPServiceError.invalidRequestPayload
        }

        do {
            let response = try await postJSONRPC(
                body: callBody,
                to: server,
                timeout: Self.callTimeoutSeconds
            )
            if isCurrentServer(server), let sid = response.sessionID, !sid.isEmpty {
                sessionIDsByServer[server.id] = sid
            }
            return try MCPClientCore.parseToolCallResponse(
                response.data,
                contentType: response.contentType
            )
        } catch MCPServiceError.httpError(let code, let detail) where sessionIDsByServer[server.id] != nil && (code == 404 || (code == 400 && Self.isSessionErrorDetail(detail))) {
            guard isCurrentServer(server) else {
                throw MCPServiceError.httpError(code, detail)
            }
            // Session expired on Streamable HTTP server: re-initialize once and retry cleanly.
            sessionIDsByServer[server.id] = nil
            if let initBody = MCPClientCore.buildInitializeRequest(id: allocateRequestID()) {
                let initRes = try? await postJSONRPC(body: initBody, to: server, timeout: Self.discoveryTimeoutSeconds)
                guard isCurrentServer(server) else {
                    throw MCPServiceError.serverNotFound(server.slug)
                }
                if let sid = initRes?.sessionID, !sid.isEmpty {
                    sessionIDsByServer[server.id] = sid
                }
            }
            guard let retryBody = MCPClientCore.buildCallToolRequest(
                id: allocateRequestID(),
                toolName: actualToolName,
                arguments: arguments
            ) else {
                throw MCPServiceError.invalidRequestPayload
            }
            let retryResponse = try await postJSONRPC(
                body: retryBody,
                to: server,
                timeout: Self.callTimeoutSeconds
            )
            if isCurrentServer(server), let sid = retryResponse.sessionID, !sid.isEmpty {
                sessionIDsByServer[server.id] = sid
            }
            return try MCPClientCore.parseToolCallResponse(
                retryResponse.data,
                contentType: retryResponse.contentType
            )
        }
    }

    // MARK: - Persistence

    private func loadServers() {
        guard let data = UserDefaults.standard.data(forKey: Self.serversStorageKey),
              let decoded = try? JSONDecoder().decode([MCPServerConfig].self, from: data) else {
            servers = []
            return
        }
        servers = decoded.map(Self.sanitizedServerConfig)
    }

    private func persistServers() {
        if let data = try? JSONEncoder().encode(servers) {
            UserDefaults.standard.set(data, forKey: Self.serversStorageKey)
        }
    }

    private func allocateRequestID() -> Int {
        let id = nextRequestID
        nextRequestID = (nextRequestID >= Int.max - 1) ? 1 : (nextRequestID + 1)
        return id
    }

    private static func isSessionErrorDetail(_ detail: String) -> Bool {
        let lower = detail.lowercased()
        return lower.contains("session") || lower.contains("mcp-session-id")
    }

    private func loadAuthToken(for server: MCPServerConfig) -> String? {
        guard let raw = KeychainVault.loadString(forKey: server.keychainAccountKey) else { return nil }
        let trimmed = Self.stripHeaderLineBreaks(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stripHeaderLineBreaks(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: "")
           .replacingOccurrences(of: "\n", with: "")
    }

    private static func isValidHTTPHeaderName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return v > 0x20 && v < 0x7F && v != 0x3A
        }
    }

    private static func sanitizedAuthHeaderName(_ raw: String) -> String {
        let cleaned = stripHeaderLineBreaks(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidHTTPHeaderName(cleaned) else { return "Authorization" }
        if reservedAuthHeaderNames.contains(cleaned.lowercased()) {
            return "Authorization"
        }
        return cleaned
    }

    private static func sanitizedAuthHeaderPrefix(_ raw: String) -> String {
        stripHeaderLineBreaks(raw)
    }

    private static func sanitizedServerConfig(_ config: MCPServerConfig) -> MCPServerConfig {
        var copy = config
        copy.authHeaderName = sanitizedAuthHeaderName(config.authHeaderName)
        copy.authHeaderPrefix = sanitizedAuthHeaderPrefix(config.authHeaderPrefix)
        return copy
    }

    // MARK: - SSRF-Guarded HTTPS Transport

    private func validatePublicEndpoint(_ rawURL: String) async throws {
        guard MCPClientCore.isSafePublicHTTPSURL(rawURL),
              let url = URL(string: rawURL),
              let host = url.host,
              !host.isEmpty else {
            throw MCPServiceError.unsafeURL(rawURL)
        }
        let allowed = await Task.detached(priority: .userInitiated) {
            MCPClientService.resolveAndValidatePublicHost(host)
        }.value
        guard allowed else {
            throw MCPServiceError.dnsBlocked(host)
        }
    }

    private func postJSONRPC(
        body: Data,
        to server: MCPServerConfig,
        timeout: TimeInterval
    ) async throws -> (data: Data, contentType: String?, sessionID: String?) {
        guard MCPClientCore.isSafePublicHTTPSURL(server.endpointURL),
              let url = URL(string: server.endpointURL),
              let host = url.host,
              !host.isEmpty else {
            throw MCPServiceError.unsafeURL(server.endpointURL)
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never

        let headerName = Self.sanitizedAuthHeaderName(server.authHeaderName)
        let delegate = SafeMCPRedirectDelegate(
            originalHost: host,
            originalPort: url.port,
            authHeaderName: headerName
        )
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")

        if let rawSID = sessionIDsByServer[server.id] {
            let cleanSID = Self.stripHeaderLineBreaks(rawSID).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanSID.isEmpty {
                req.setValue(cleanSID, forHTTPHeaderField: "Mcp-Session-Id")
            }
        }
        if let token = loadAuthToken(for: server), !headerName.isEmpty {
            let rawPrefix = Self.sanitizedAuthHeaderPrefix(server.authHeaderPrefix)
            let effectivePrefix: String
            if rawPrefix.caseInsensitiveCompare("Bearer") == .orderedSame
                || rawPrefix.caseInsensitiveCompare("Basic") == .orderedSame
                || rawPrefix.caseInsensitiveCompare("Token") == .orderedSame {
                effectivePrefix = rawPrefix + " "
            } else {
                effectivePrefix = rawPrefix
            }
            req.setValue("\(effectivePrefix)\(token)", forHTTPHeaderField: headerName)
        }

        let (bytes, response) = try await session.bytes(for: req)
        if let finalURL = response.url?.absoluteString,
           !MCPClientCore.isSafePublicHTTPSURL(finalURL) {
            bytes.task.cancel()
            throw MCPServiceError.unsafeURL(finalURL)
        }
        if response.expectedContentLength > Int64(Self.maxResponseBytes) {
            bytes.task.cancel()
            throw MCPServiceError.responseTooLarge(Self.maxResponseBytes)
        }

        var data = Data()
        data.reserveCapacity(16 * 1024)
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count >= Self.maxResponseBytes {
                bytes.task.cancel()
                throw MCPServiceError.responseTooLarge(Self.maxResponseBytes)
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        let metricsFinished = await delegate.waitForMetricsIfNeeded()
        if !metricsFinished || delegate.didConnectToNonPublicIP {
            throw MCPServiceError.dnsBlocked(delegate.blockedPeerIP ?? host)
        }

        var contentType: String? = nil
        var sessionID: String? = nil
        if let http = response as? HTTPURLResponse {
            contentType = http.value(forHTTPHeaderField: "Content-Type")
            sessionID = http.value(forHTTPHeaderField: "Mcp-Session-Id")
            if !(200..<300).contains(http.statusCode) {
                let snippet = String(decoding: data.prefix(400), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw MCPServiceError.httpError(http.statusCode, snippet)
            }
        }
        return (data, contentType, sessionID)
    }

    fileprivate nonisolated static func isPublicIPAddressString(_ rawAddress: String) -> Bool {
        var cleaned = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("[") && cleaned.hasSuffix("]") {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        if let pct = cleaned.firstIndex(of: "%") {
            cleaned = String(cleaned[..<pct])
        }
        guard !cleaned.isEmpty else { return false }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, cleaned, &addr4) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET, &addr4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                return false
            }
            let ip = String(cString: buffer)
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(ip)/")
        }

        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, cleaned, &addr6) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET6, &addr6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                return false
            }
            let ip = String(cString: buffer)
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(ip)]/")
        }

        return false
    }

    fileprivate nonisolated static func resolveAndValidatePublicHost(_ host: String) -> Bool {
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        guard !cleanHost.isEmpty else { return false }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(cleanHost, "443", &hints, &resultPtr)
        guard status == 0, let first = resultPtr else { return false }
        defer { Darwin.freeaddrinfo(first) }

        var resolvedCount = 0
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            cursor = current.pointee.ai_next
            guard let sa = current.pointee.ai_addr else { return false }
            if current.pointee.ai_family == AF_INET,
               Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                var sin = sockaddr_in()
                Darwin.memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                var addr = sin.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(ip)/") else {
                    return false
                }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                var addr = sin6.sin6_addr
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(ip)]/") else {
                    return false
                }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }
}
