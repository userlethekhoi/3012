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

// MARK: - Errors

public enum AIProviderError: LocalizedError {
    case invalidURL(String)
    case http(Int, String)
    case unavailable(String)
    case emptyResponse
    case invalidResponse

    public var statusCode: Int? {
        if case .http(let code, _) = self { return code }
        return nil
    }

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return "Base URL không hợp lệ: \(raw)"
        case .http(let code, let message): return code > 0 ? "HTTP \(code): \(message)" : message
        case .unavailable(let reason): return reason
        case .emptyResponse: return "Model không trả về nội dung."
        case .invalidResponse: return "Phản hồi từ máy chủ AI không hợp lệ hoặc vượt giới hạn dung lượng."
        }
    }
}

public struct AIAttachmentImage: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let jpegData: Data
    public let width: Int
    public let height: Int

    public init(id: UUID = UUID(), jpegData: Data, width: Int, height: Int) {
        self.id = id
        self.jpegData = jpegData
        self.width = width
        self.height = height
    }

    public var base64JPEG: String {
        jpegData.base64EncodedString()
    }
}

public struct AIChatTurn: Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public let role: Role
    public let text: String
    public let attachments: [AIAttachmentImage]
    public let toolCalls: [AgentNativeToolCall]
    public let toolResults: [AgentToolResultPayload]
    public let reasoningBlocks: [AgentReasoningBlock]

    public init(
        role: Role,
        text: String,
        attachments: [AIAttachmentImage] = [],
        toolCalls: [AgentNativeToolCall] = [],
        toolResults: [AgentToolResultPayload] = [],
        reasoningBlocks: [AgentReasoningBlock] = []
    ) {
        self.role = role
        self.text = text
        self.attachments = attachments
        self.toolCalls = toolCalls
        self.toolResults = toolResults
        self.reasoningBlocks = reasoningBlocks
    }
}

// MARK: - URL Normalization (prevents duplicate /v1/v1 or endpoint suffix duplication)

public enum AIURLBuilder {
    static func isAllowedHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return false
        }
        return true
    }

    static func validatedHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              isAllowedHTTPURL(url) else {
            return nil
        }
        return url
    }

    static func normalize(_ raw: String) -> (url: String, isExactEndpoint: Bool) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isExact: Bool
        if s.hasSuffix("#") {
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            isExact = true
        } else {
            isExact = false
        }
        while s.hasSuffix("/") { s.removeLast() }
        let candidate = isExact ? s : collapseDuplicateV1(in: s)
        guard validatedHTTPURL(candidate) != nil else {
            return ("", isExact)
        }
        return (candidate, isExact)
    }

    static func collapseDuplicateV1(in raw: String) -> String {
        var result = raw
        while result.contains("/v1/v1") {
            result = result.replacingOccurrences(of: "/v1/v1", with: "/v1")
        }
        return result
    }

    public static func modelsURL(base raw: String) -> URL? {
        let (clean, _) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        let stripped: String
        if clean.hasSuffix("/chat/completions") {
            stripped = String(clean.dropLast("/chat/completions".count))
        } else if clean.hasSuffix("/responses") {
            stripped = String(clean.dropLast("/responses".count))
        } else if clean.hasSuffix("/messages") {
            stripped = String(clean.dropLast("/messages".count))
        } else if clean.hasSuffix("/models") {
            return validatedHTTPURL(clean)
        } else {
            stripped = clean
        }
        return validatedHTTPURL(collapseDuplicateV1(in: stripped + "/models"))
    }

    public static func chatCompletionsURL(base raw: String) -> URL? {
        let (clean, isExact) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        if isExact || clean.hasSuffix("/chat/completions") {
            return validatedHTTPURL(clean)
        }
        if clean.hasSuffix("/v1/chat") {
            return validatedHTTPURL(clean + "/completions")
        }
        return validatedHTTPURL(collapseDuplicateV1(in: clean + "/chat/completions"))
    }

    public static func responsesURL(base raw: String) -> URL? {
        let (clean, isExact) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        if isExact || clean.hasSuffix("/responses") {
            return validatedHTTPURL(clean)
        }
        if clean.hasSuffix("/chat/completions") {
            let root = String(clean.dropLast("/chat/completions".count))
            return validatedHTTPURL(collapseDuplicateV1(in: root + "/responses"))
        }
        return validatedHTTPURL(collapseDuplicateV1(in: clean + "/responses"))
    }

    public static func anthropicMessagesURL(base raw: String) -> URL? {
        let (clean, isExact) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        if isExact || clean.hasSuffix("/messages") {
            return validatedHTTPURL(clean)
        }
        return validatedHTTPURL(collapseDuplicateV1(in: clean + "/messages"))
    }

    public static func geminiStreamURL(base raw: String, model: String) -> URL? {
        let (clean, isExact) = normalize(raw)
        guard !clean.isEmpty else { return nil }
        if isExact || clean.contains(":streamGenerateContent") {
            return validatedHTTPURL(clean)
        }
        let modelPath = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        let encodedModelPath = modelPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? modelPath
        return validatedHTTPURL("\(clean)/models/\(encodedModelPath):streamGenerateContent?alt=sse")
    }
}

// MARK: - Live Custom POST Inspection Result

public struct AICustomPostInspectionResult: Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let endpointURL: String
    public let httpMethod: String
    public let statusCode: Int?
    public let durationSeconds: Double
    public let responseByteCount: Int
    public let renderedRequestText: String
    public let rawResponseText: String
    public let extractedAssistantText: String
    public let errorMessage: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        endpointURL: String,
        httpMethod: String = "POST",
        statusCode: Int?,
        durationSeconds: Double,
        responseByteCount: Int,
        renderedRequestText: String,
        rawResponseText: String,
        extractedAssistantText: String,
        errorMessage: String?
    ) {
        self.id = id
        self.timestamp = timestamp
        self.endpointURL = endpointURL
        self.httpMethod = httpMethod
        self.statusCode = statusCode
        self.durationSeconds = durationSeconds
        self.responseByteCount = responseByteCount
        self.renderedRequestText = renderedRequestText
        self.rawResponseText = rawResponseText
        self.extractedAssistantText = extractedAssistantText
        self.errorMessage = errorMessage
    }

    public var formattedDuration: String {
        String(format: "%.2fs", durationSeconds)
    }

    public var formattedBytes: String {
        if responseByteCount < 1024 {
            return "\(responseByteCount) B"
        }
        return String(format: "%.1fkb", Double(responseByteCount) / 1024.0)
    }
}

// MARK: - Hardened Redirect Guard Delegate

private final class AIProviderRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private struct TaskKey: Hashable, Sendable {
        let objectID: ObjectIdentifier
        let taskIdentifier: Int

        init(_ task: URLSessionTask) {
            self.objectID = ObjectIdentifier(task)
            self.taskIdentifier = task.taskIdentifier
        }
    }

    private struct TaskPeerState {
        var didFinishMetrics: Bool = false
        var didComplete: Bool = false
        var isTrackedByCaller: Bool = false
        var removeOnComplete: Bool = false
        var blockedPeerIP: String? = nil
        var waiters: [CheckedContinuation<Bool, Never>] = []
        var completedAt: CFAbsoluteTime? = nil
    }

    private enum WaiterInstallResult {
        case installed
        case alreadyFinished(Bool)
        case cancelled
    }

    private let stateLock = NSLock()
    private var taskStates: [TaskKey: TaskPeerState] = [:]

    func registerTask(_ task: URLSessionTask) {
        let key = TaskKey(task)
        stateLock.lock()
        var state = taskStates[key] ?? TaskPeerState()
        state.isTrackedByCaller = true
        state.removeOnComplete = false
        taskStates[key] = state
        stateLock.unlock()
    }

    func clearTaskState(for task: URLSessionTask) {
        let key = TaskKey(task)
        stateLock.lock()
        var waiters: [CheckedContinuation<Bool, Never>] = []
        var finishedMetrics = false
        if var state = taskStates[key] {
            waiters = state.waiters
            state.waiters.removeAll()
            finishedMetrics = state.didFinishMetrics
            if state.didComplete {
                taskStates.removeValue(forKey: key)
            } else {
                state.isTrackedByCaller = false
                state.removeOnComplete = true
                taskStates[key] = state
            }
        }
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finishedMetrics)
        }
    }

    func didConnectToBlockedPeerIP(for task: URLSessionTask) -> Bool {
        let key = TaskKey(task)
        stateLock.lock()
        let blocked = taskStates[key]?.blockedPeerIP != nil
        stateLock.unlock()
        return blocked
    }

    private func hasFinishedMetrics(for key: TaskKey) -> Bool {
        stateLock.lock()
        let finished = taskStates[key]?.didFinishMetrics ?? false
        stateLock.unlock()
        return finished
    }

    private func installMetricsWaiter(
        _ continuation: CheckedContinuation<Bool, Never>,
        for key: TaskKey
    ) -> WaiterInstallResult {
        stateLock.lock()
        defer { stateLock.unlock() }
        var state = taskStates[key] ?? TaskPeerState()
        if state.didFinishMetrics {
            return .alreadyFinished(true)
        }
        if state.didComplete {
            return .alreadyFinished(false)
        }
        if Task.isCancelled {
            return .cancelled
        }
        state.waiters.append(continuation)
        taskStates[key] = state
        return .installed
    }

    private func drainMetricsWaiters(for key: TaskKey) {
        stateLock.lock()
        var waiters: [CheckedContinuation<Bool, Never>] = []
        var finished = false
        if var state = taskStates[key] {
            waiters = state.waiters
            state.waiters.removeAll()
            finished = state.didFinishMetrics
            taskStates[key] = state
        }
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finished)
        }
    }

    private func recordMetricsPeerIPCheck(for key: TaskKey, blockedIP: String?) {
        stateLock.lock()
        var state = taskStates[key] ?? TaskPeerState()
        if let blockedIP, state.blockedPeerIP == nil {
            state.blockedPeerIP = blockedIP
        }
        state.didFinishMetrics = true
        let waiters = state.waiters
        state.waiters.removeAll()
        taskStates[key] = state
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
    }

    private func markTaskCompleted(for key: TaskKey) {
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        var waiters: [CheckedContinuation<Bool, Never>] = []
        var finishedMetrics = false
        if var state = taskStates[key] {
            waiters = state.waiters
            state.waiters.removeAll()
            finishedMetrics = state.didFinishMetrics
            if state.removeOnComplete {
                taskStates.removeValue(forKey: key)
            } else {
                state.didComplete = true
                state.completedAt = now
                taskStates[key] = state
            }
        } else {
            var state = TaskPeerState()
            state.didComplete = true
            state.completedAt = now
            taskStates[key] = state
        }
        pruneCompletedStatesLocked(now: now)
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finishedMetrics)
        }
    }

    private func pruneCompletedStatesLocked(now: CFAbsoluteTime) {
        let ttl: CFAbsoluteTime = 15.0
        if taskStates.count > 16 {
            taskStates = taskStates.filter { _, state in
                if state.isTrackedByCaller || !state.didComplete {
                    return true
                }
                if let completedAt = state.completedAt {
                    return (now - completedAt) < ttl
                }
                return false
            }
        }
        if taskStates.count > 128 {
            let staleKeys = taskStates
                .filter { !$0.value.isTrackedByCaller && $0.value.didComplete }
                .sorted { ($0.value.completedAt ?? 0) < ($1.value.completedAt ?? 0) }
                .prefix(taskStates.count - 64)
                .map(\.key)
            for staleKey in staleKeys {
                taskStates.removeValue(forKey: staleKey)
            }
        }
    }

    func waitForMetricsIfNeeded(
        for task: URLSessionTask,
        timeoutNanoseconds: UInt64 = 2_000_000_000
    ) async -> Bool {
        let key = TaskKey(task)
        if hasFinishedMetrics(for: key) { return true }
        if Task.isCancelled { return hasFinishedMetrics(for: key) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                switch installMetricsWaiter(continuation, for: key) {
                case .installed:
                    Task.detached(priority: .utility) { [weak self] in
                        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                        self?.drainMetricsWaiters(for: key)
                    }
                case .alreadyFinished(let finished):
                    continuation.resume(returning: finished)
                case .cancelled:
                    continuation.resume(returning: false)
                }
            }
        } onCancel: {
            self.drainMetricsWaiters(for: key)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        let origHost = task.originalRequest?.url?.host ?? ""
        let originalWasPublic = !origHost.isEmpty && !Self.isNonPublicOrLocalHostLiteral(origHost)
        var blockedIP: String? = nil
        for tx in metrics.transactionMetrics {
            guard let rawAddress = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAddress.isEmpty else {
                continue
            }
            if Self.isCloudMetadataOrLinkLocalIPString(rawAddress) {
                blockedIP = rawAddress
                break
            }
            if originalWasPublic && !Self.isPublicIPAddressString(rawAddress) {
                blockedIP = rawAddress
                break
            }
        }
        if blockedIP != nil {
            task.cancel()
        }
        recordMetricsPeerIPCheck(for: TaskKey(task), blockedIP: blockedIP)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        markTaskCompleted(for: TaskKey(task))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let origMethod = task.originalRequest?.httpMethod?.uppercased()
        let nextMethod = request.httpMethod?.uppercased()
        if origMethod == "HEAD" || nextMethod == "HEAD" {
            completionHandler(nil)
            return
        }

        guard let targetURL = request.url,
              let targetScheme = targetURL.scheme?.lowercased(),
              (targetScheme == "http" || targetScheme == "https"),
              targetURL.user == nil,
              targetURL.password == nil,
              let rawTargetHost = targetURL.host,
              !rawTargetHost.isEmpty else {
            completionHandler(nil)
            return
        }

        let origURL = task.originalRequest?.url
        let prevURL = response.url
        let origScheme = origURL?.scheme?.lowercased()
        let prevScheme = prevURL?.scheme?.lowercased()
        if (origScheme == "https" || prevScheme == "https") && targetScheme != "https" {
            completionHandler(nil)
            return
        }

        if Self.isCloudMetadataHost(rawTargetHost) {
            completionHandler(nil)
            return
        }

        let origHost = origURL?.host ?? prevURL?.host ?? ""
        let originalWasPublic = !origHost.isEmpty && !Self.isNonPublicOrLocalHostLiteral(origHost)
        if originalWasPublic && !Self.isSafePublicHost(rawTargetHost) {
            completionHandler(nil)
            return
        }

        let targetHostNorm = Self.cleanHostLiteral(rawTargetHost)
        let targetPort = Self.effectivePort(for: targetURL)
        let origCrossOrigin = origURL.map {
            ($0.scheme?.lowercased() ?? "") != targetScheme
                || Self.cleanHostLiteral($0.host ?? "") != targetHostNorm
                || Self.effectivePort(for: $0) != targetPort
        } ?? true
        let prevCrossOrigin = prevURL.map {
            ($0.scheme?.lowercased() ?? "") != targetScheme
                || Self.cleanHostLiteral($0.host ?? "") != targetHostNorm
                || Self.effectivePort(for: $0) != targetPort
        } ?? true

        if origCrossOrigin || prevCrossOrigin {
            let isMutatingOrHasBody = (origMethod != "GET" && origMethod != nil)
                || (nextMethod != "GET" && nextMethod != nil)
                || request.httpBody != nil
                || request.httpBodyStream != nil
            if isMutatingOrHasBody {
                completionHandler(nil)
                return
            }

            var sanitized = request
            let blockedExact: Set<String> = [
                "authorization",
                "proxy-authorization",
                "cookie",
                "x-api-key",
                "x-goog-api-key",
                "chatgpt-account-id"
            ]
            let sensitiveSubstrings = ["auth", "token", "key", "secret", "cookie"]
            if let existing = sanitized.allHTTPHeaderFields {
                for headerName in existing.keys {
                    let lowered = headerName.lowercased()
                    if blockedExact.contains(lowered)
                        || sensitiveSubstrings.contains(where: { lowered.contains($0) }) {
                        sanitized.setValue(nil, forHTTPHeaderField: headerName)
                    }
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
            sanitized.setValue(nil, forHTTPHeaderField: "x-api-key")
            sanitized.setValue(nil, forHTTPHeaderField: "x-goog-api-key")
            sanitized.setValue(nil, forHTTPHeaderField: "ChatGPT-Account-Id")
            completionHandler(sanitized)
            return
        }

        completionHandler(request)
    }

    private static func effectivePort(for url: URL) -> Int {
        if let port = url.port { return port }
        return url.scheme?.lowercased() == "https" ? 443 : 80
    }

    private static func cleanHostLiteral(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIdx = host.firstIndex(of: "%") {
            host = String(host[..<zoneIdx])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    static func isCloudMetadataHost(_ rawHost: String) -> Bool {
        let host = cleanHostLiteral(rawHost)
        guard !host.isEmpty else { return false }
        if host == "169.254.169.254"
            || host == "169.254.170.2"
            || host == "100.100.100.200"
            || host == "fd00:ec2::254"
            || host == "metadata"
            || host == "metadata.google.internal"
            || host == "metadata.goog"
            || host == "instance-data"
            || host.hasSuffix(".metadata.google.internal")
            || host.hasSuffix(".metadata.goog") {
            return true
        }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return isCloudMetadataOrLinkLocalIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return isCloudMetadataOrLinkLocalIPv6(v6)
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(host, nil, &hints, &resultPtr)
        if status == 0, let first = resultPtr {
            defer { Darwin.freeaddrinfo(first) }
            var cursor: UnsafeMutablePointer<addrinfo>? = first
            while let current = cursor {
                cursor = current.pointee.ai_next
                guard let sa = current.pointee.ai_addr else { continue }
                if current.pointee.ai_family == AF_INET,
                   Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                    var sin = sockaddr_in()
                    Darwin.memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                    if isCloudMetadataOrLinkLocalIPv4(sin.sin_addr) {
                        return true
                    }
                } else if current.pointee.ai_family == AF_INET6,
                          Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                    var sin6 = sockaddr_in6()
                    Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                    if isCloudMetadataOrLinkLocalIPv6(sin6.sin6_addr) {
                        return true
                    }
                }
            }
        }
        #endif
        return false
    }

    static func isNonPublicOrLocalHostLiteral(_ rawHost: String) -> Bool {
        let host = cleanHostLiteral(rawHost)
        guard !host.isEmpty else { return true }
        let blockedExact: Set<String> = [
            "localhost", "localhost.localdomain", "ip6-localhost", "ip6-loopback",
            "metadata", "metadata.google.internal", "metadata.goog", "instance-data",
            "kubernetes", "kubernetes.default", "kubernetes.default.svc"
        ]
        if blockedExact.contains(host) { return true }
        let blockedSuffixes = [
            ".localhost", ".local", ".internal", ".localdomain",
            ".home.arpa", ".lan", ".intranet", ".corp", ".localnet"
        ]
        if blockedSuffixes.contains(where: { host.hasSuffix($0) }) { return true }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return !isPublicIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return !isPublicIPv6(v6)
        }
        #endif
        if !host.contains(".") { return true }
        return false
    }

    private static func isCloudMetadataOrLinkLocalIPString(_ rawAddress: String) -> Bool {
        let host = cleanHostLiteral(rawAddress)
        guard !host.isEmpty else { return false }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return isCloudMetadataOrLinkLocalIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return isCloudMetadataOrLinkLocalIPv6(v6)
        }
        #endif
        return false
    }

    private static func isPublicIPAddressString(_ rawAddress: String) -> Bool {
        let host = cleanHostLiteral(rawAddress)
        guard !host.isEmpty else { return false }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return isPublicIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return isPublicIPv6(v6)
        }
        return false
        #else
        return AgentToolkitV3Core.isAllowedAgentHTTPURL("https://\(host)", allowedLiveServerPort: nil)
        #endif
    }

    #if canImport(Darwin)
    private static func isCloudMetadataOrLinkLocalIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        let b2 = (ip >> 8) & 0xFF
        let b3 = ip & 0xFF
        if b0 == 169 && b1 == 254 { return true }
        if b0 == 100 && b1 == 100 && b2 == 100 && b3 == 200 { return true }
        return false
    }

    private static func isCloudMetadataOrLinkLocalIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return false }
        // Link-local fe80::/10
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
        // AWS IMDSv2 IPv6 fd00:ec2::254
        if bytes[0] == 0xFD && bytes[1] == 0x00 && bytes[2] == 0x0E && bytes[3] == 0xC2
            && bytes[4..<14].allSatisfy({ $0 == 0 })
            && bytes[14] == 0x02 && bytes[15] == 0x54 {
            return true
        }
        // IPv4-mapped ::ffff:0:0/96
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // IPv4-translated ::ffff:0:0:0/96 (SIIT)
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        // IPv4-compatible ::/96 (excluding :: and ::1)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            if v4 > 1 {
                return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        // NAT64 local-use 64:ff9b:1::/48 (RFC 8215, block unconditionally) and well-known 64:ff9b::/96 (RFC 6052)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 {
                return true
            }
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        // 6to4 2002::/16 (embedded IPv4 in bytes 2..5)
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isCloudMetadataOrLinkLocalIPv4(in_addr(s_addr: v4.bigEndian))
        }
        return false
    }

    private static func isPublicIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        let b2 = (ip >> 8) & 0xFF
        if b0 == 0 { return false }
        if b0 == 10 { return false }
        if b0 == 100 && (b1 & 0xC0) == 64 { return false }
        if b0 == 127 { return false }
        if b0 == 169 && b1 == 254 { return false }
        if b0 == 172 && (b1 & 0xF0) == 16 { return false }
        if b0 == 192 && b1 == 0 && b2 == 0 { return false }
        if b0 == 192 && b1 == 0 && b2 == 2 { return false }
        if b0 == 192 && b1 == 168 { return false }
        if b0 == 198 && (b1 == 18 || b1 == 19) { return false }
        if b0 == 198 && b1 == 51 && b2 == 100 { return false }
        if b0 == 203 && b1 == 0 && b2 == 113 { return false }
        if b0 >= 224 { return false }
        return true
    }

    private static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return false }
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false }
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return false }
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            if bytes[4] == 0x00 && bytes[5] == 0x01 { return false }
            if bytes[4..<12].allSatisfy({ $0 == 0 }) {
                let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
            }
        }
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 { return false } // Teredo 2001::/32
        if (bytes[0] & 0xFE) == 0xFC { return false }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return false }
        if bytes[0] == 0xFF { return false }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false }
        if bytes[0] == 0x01 && bytes[1] == 0x00 && bytes[2..<8].allSatisfy({ $0 == 0 }) { return false }
        return true
    }
    #endif

    static func isSafePublicHost(_ rawHost: String) -> Bool {
        let host = cleanHostLiteral(rawHost)
        guard !host.isEmpty, !isNonPublicOrLocalHostLiteral(host) else { return false }
        #if canImport(Darwin)
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, host, &v4) == 1 {
            return isPublicIPv4(v4)
        }
        var v6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, host, &v6) == 1 {
            return isPublicIPv6(v6)
        }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(host, "443", &hints, &resultPtr)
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
                guard isPublicIPv4(sin.sin_addr) else { return false }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                guard isPublicIPv6(sin6.sin6_addr) else { return false }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
        #else
        return AgentToolkitV3Core.isAllowedAgentHTTPURL("https://\(host)", allowedLiveServerPort: nil)
        #endif
    }
}

// MARK: - Generic Provider Client (model discovery + realtime streaming)

public enum AIProviderClient {
    private static let redirectGuardDelegate = AIProviderRedirectGuardDelegate()

    private static let session: URLSession = {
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

    private static let streamingSession: URLSession = {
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

    private static func applyStandardHeaders(to req: inout URLRequest) {
        let hasUA = req.allHTTPHeaderFields?.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) ?? false
        if !hasUA {
            req.setValue(defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        }
    }

    private static let placeholderRegex: NSRegularExpression = {
        // Pattern is a compile-time constant and cannot fail.
        try! NSRegularExpression(pattern: #"\{\{[a-z_]+\}\}"#)
    }()

    private static let rfc3986Unreserved: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    private static func substitutePlaceholders(in template: String, values: [String: String]) -> String {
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

    private static let isoLock = NSLock()
    private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoStandardFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func normalizedBase(_ raw: String) -> String {
        AIURLBuilder.normalize(raw).url
    }

    private static func hostMatches(_ rawBase: String, domain: String) -> Bool {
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

    private static func mergeCommaSeparatedTokens(existing: String, incoming: String) -> String {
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

    private static func applyExtraHeaders(_ extraHeaders: [String: String], to req: inout URLRequest) {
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

    // MARK: Realtime Streaming Chat

    public static func streamChat(
        format: AIAPIFormat,
        baseURL: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxOutputTokens: Int,
        customConfig: AICustomPostConfig? = nil,
        extraHeaders: [String: String] = [:],
        enablePromptCaching: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        quotaAccountKey: String? = nil
    ) -> AsyncThrowingStream<String, Error> {
        let rawBase = baseURL
        let base = normalizedBase(baseURL)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return AsyncThrowingStream { continuation in
            let task = Task {
                await Self.$currentQuotaAccountKey.withValue(quotaAccountKey) {
                    do {
                        let emit: (String) -> Void = { continuation.yield($0) }
                        switch format {
                        case .codexAccount:
                            throw AIProviderError.unavailable("Use the Codex account bridge through the native AI Chat.")
                        case .chatgptLocalOAuth:
                            try await streamChatGPTLocalOAuth(base: rawBase, key: key, model: model, system: systemPrompt,
                                                              history: history, extraHeaders: extraHeaders,
                                                              reasoningEffort: reasoningEffort, emit: emit)
                        case .githubCopilot:
                            try await streamGitHubCopilot(base: rawBase, key: key, model: model, system: systemPrompt,
                                                          history: history, temperature: temperature,
                                                          maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                          reasoningEffort: reasoningEffort, emit: emit)
                        case .openAICompatible:
                            try await streamOpenAICompatible(base: rawBase, key: key, model: model, system: systemPrompt,
                                                             history: history, temperature: temperature,
                                                             maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                             reasoningEffort: reasoningEffort, emit: emit)
                        case .openAIResponses:
                            try await streamOpenAIResponses(base: rawBase, key: key, model: model, system: systemPrompt,
                                                            history: history, temperature: temperature,
                                                            maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                            reasoningEffort: reasoningEffort, emit: emit)
                        case .anthropic:
                            try await streamAnthropic(base: rawBase, key: key, model: model, system: systemPrompt,
                                                      history: history, temperature: temperature,
                                                      maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                      enablePromptCaching: enablePromptCaching,
                                                      reasoningEffort: reasoningEffort, emit: emit)
                        case .gemini:
                            try await streamGemini(base: rawBase, key: key, model: model, system: systemPrompt,
                                                   history: history, temperature: temperature,
                                                   maxTokens: maxOutputTokens, extraHeaders: extraHeaders,
                                                   reasoningEffort: reasoningEffort, emit: emit)
                        case .customPost:
                            let cfg = customConfig ?? AICustomPostConfig(endpointURL: base.isEmpty ? rawBase : base)
                            try await streamCustomPost(config: cfg, key: key, model: model, system: systemPrompt,
                                                       history: history, temperature: temperature,
                                                       maxTokens: maxOutputTokens, emit: emit)
                        case .appleOnDevice:
                            try await runAppleOnDevice(system: systemPrompt, history: history, emit: emit)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    // MARK: Unified Agent Event Streaming (Text + Thinking + Native Tool Calls + Usage)

    @TaskLocal private static var currentQuotaAccountKey: String? = nil

    public static func streamAgentEvents(
        profile: AIProviderProfile,
        apiKey: String,
        systemPrompt: String,
        history: [AIChatTurn],
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String] = [:],
        reasoningEffort: AIReasoningEffort = .balanced
    ) -> AsyncThrowingStream<AgentStreamChunk, Error> {
        let format = profile.format
        let rawBase = profile.baseURL
        let base = normalizedBase(profile.baseURL)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = profile.resolvedModelID
        let temperature: Double? = profile.useCustomTemperature ? profile.temperature : nil
        let maxOutputTokens = profile.maxOutputTokens
        let customConfig = profile.customPostConfig
        let enablePromptCaching = profile.enablePromptCaching
        let builtInTools = tools.filter { $0 != .mcpTool }
        let quotaAccountKey = AIQuotaAndUsageCore.accountKey(
            profileID: profile.id,
            presetID: profile.presetID,
            localAccountID: profile.localAccountID,
            localWorkspaceID: profile.localWorkspaceID
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                await Self.$currentQuotaAccountKey.withValue(quotaAccountKey) {
                var reasoningParser = AgentReasoningParser()
                do {
                    let emitRaw: (AgentStreamChunk) -> Void = { chunk in
                        continuation.yield(chunk)
                    }
                    let emitVisibleText: (String) -> Void = { delta in
                        let parsed = reasoningParser.ingest(delta)
                        if !parsed.thinkingText.isEmpty {
                            continuation.yield(.thinking(parsed.thinkingText))
                        }
                        if !parsed.visibleText.isEmpty {
                            continuation.yield(.text(parsed.visibleText))
                        }
                    }

                    switch format {
                    case .codexAccount:
                        throw AIProviderError.unavailable("Use the Codex account bridge through the native AI Chat.")
                    case .chatgptLocalOAuth:
                        try await streamResponsesEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: nil,
                            maxTokens: 0,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            isChatGPTLocal: true,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .githubCopilot:
                        try await streamGitHubCopilotEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .openAICompatible:
                        try await streamOpenAICompatibleEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .openAIResponses:
                        try await streamResponsesEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            isChatGPTLocal: false,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .anthropic:
                        try await streamAnthropicEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            enablePromptCaching: enablePromptCaching,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .gemini:
                        try await streamGeminiEvents(
                            base: rawBase,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            tools: builtInTools,
                            mcpTools: mcpTools,
                            extraHeaders: extraHeaders,
                            reasoningEffort: reasoningEffort,
                            emit: emitRaw,
                            emitText: emitVisibleText
                        )
                    case .customPost:
                        let cfg = customConfig ?? AICustomPostConfig(endpointURL: base.isEmpty ? rawBase : base)
                        try await streamCustomPost(
                            config: cfg,
                            key: key,
                            model: model,
                            system: systemPrompt,
                            history: history,
                            temperature: temperature,
                            maxTokens: maxOutputTokens,
                            emit: emitVisibleText
                        )
                    case .appleOnDevice:
                        try await runAppleOnDevice(
                            system: systemPrompt,
                            history: history,
                            emit: emitVisibleText
                        )
                    }

                    let flushed = reasoningParser.flush()
                    if !flushed.thinkingText.isEmpty {
                        continuation.yield(.thinking(flushed.thinkingText))
                    }
                    if !flushed.visibleText.isEmpty {
                        continuation.yield(.text(flushed.visibleText))
                    }
                    continuation.finish()
                } catch {
                    let flushed = reasoningParser.flush()
                    if !flushed.thinkingText.isEmpty {
                        continuation.yield(.thinking(flushed.thinkingText))
                    }
                    if !flushed.visibleText.isEmpty {
                        continuation.yield(.text(flushed.visibleText))
                    }
                    continuation.finish(throwing: error)
                }
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    private static func supportsOpenAIStreamOptionsUsage(base: String) -> Bool {
        let hosts = [
            "api.openai.com",
            "openrouter.ai",
            "api.deepseek.com",
            "api.groq.com",
            "api.x.ai",
            "api.cerebras.ai",
            "api.3012.kaydus.xyz"
        ]
        if hosts.contains(where: { hostMatches(base, domain: $0) }) {
            return true
        }
        if let baseURL = URL(string: base) {
            let configured = UserDefaults.standard.string(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
            return CloudAccountCore.isMatchingCloudGatewayURL(baseURL, configuredBaseURL: configured)
        }
        return false
    }

    private static func streamGitHubCopilotEvents(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String],
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        let effectiveBase = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "https://api.githubcopilot.com"
            : base
        var mergedHeaders = extraHeaders
        mergedHeaders["Copilot-Integration-Id"] = "vscode-chat"
        mergedHeaders["Editor-Version"] = "3012/8.0"
        mergedHeaders["Editor-Plugin-Version"] = "3012-copilot/1.0"
        mergedHeaders["Openai-Intent"] = "conversation-panel"
        if historyContainsUserImages(history) {
            mergedHeaders["Copilot-Vision-Request"] = "true"
        }
        try await streamOpenAICompatibleEvents(
            base: effectiveBase,
            key: key,
            model: model,
            system: system,
            history: history,
            temperature: temperature,
            maxTokens: maxTokens,
            tools: tools,
            mcpTools: mcpTools,
            extraHeaders: mergedHeaders,
            reasoningEffort: reasoningEffort,
            emit: emit,
            emitText: emitText
        )
    }

    private static func streamOpenAICompatibleEvents(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String] = [:],
        allowToolFallbackRetry: Bool = true,
        allowStreamOptions: Bool = true,
        allowReasoningEffort: Bool = true,
        allowParallelToolCalls: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.chatCompletionsURL(base: base) else { throw AIProviderError.invalidURL(base) }
        let messages = buildOpenAIMessages(system: system, history: history, includeSystem: true)
        let reasoning = isReasoningModel(model)
        let lowerModel = model.lowercased()
        let attachTools = (!tools.isEmpty || !mcpTools.isEmpty)
            && !lowerModel.contains("o1-mini")
            && !lowerModel.contains("o1-preview")
        let attachReasoningEffort = allowReasoningEffort
            && shouldAttachOpenAIReasoningEffort(base: base, model: model, effort: reasoningEffort)

        var payload: [String: Any] = ["model": model, "messages": messages, "stream": true]
        if let temperature, !reasoning { payload["temperature"] = temperature }
        if maxTokens > 0 {
            payload[reasoning ? "max_completion_tokens" : "max_tokens"] = maxTokens
        }
        if attachReasoningEffort {
            payload["reasoning_effort"] = reasoningEffort.openAIValue
        }
        var attachedParallelToolCalls = false
        if attachTools {
            var allTools = AgentToolSchemaBuilder.openAIChatTools(for: tools)
            allTools.append(contentsOf: openAIChatMCPTools(for: mcpTools))
            if !allTools.isEmpty {
                payload["tools"] = allTools
                payload["tool_choice"] = "auto"
                if allowParallelToolCalls {
                    payload["parallel_tool_calls"] = true
                    attachedParallelToolCalls = true
                }
            }
        }
        let includeStreamOptions = allowStreamOptions && supportsOpenAIStreamOptionsUsage(base: base)
        if includeStreamOptions {
            payload["stream_options"] = ["include_usage": true]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyStandardHeaders(to: &req)
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty { req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization") }
        if hostMatches(base, domain: "openrouter.ai") {
            req.setValue("https://github.com/userlethekhoi/3012", forHTTPHeaderField: "HTTP-Referer")
            req.setValue("3012 Mobile IDE", forHTTPHeaderField: "X-Title")
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        var toolBuilders: [Int: (id: String, name: String, args: String)] = [:]

        func flushToolBuilders() {
            guard !toolBuilders.isEmpty else { return }
            let sorted = toolBuilders.sorted { $0.key < $1.key }
            toolBuilders.removeAll(keepingCapacity: false)
            for (_, entry) in sorted {
                let cleanName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanName.isEmpty else { continue }
                let call = AgentNativeToolCall(
                    id: entry.id.isEmpty ? UUID().uuidString : entry.id,
                    name: cleanName,
                    argumentsJSON: entry.args.isEmpty ? "{}" : entry.args
                )
                produced = true
                emit(.toolCall(call))
            }
        }

        do {
            let leftover = try await consumeSSE(req) { event in
                if let usage = event["usage"] as? [String: Any] {
                    let inTok = intValue(usage["prompt_tokens"]) ?? intValue(usage["input_tokens"]) ?? 0
                    let outTok = intValue(usage["completion_tokens"]) ?? intValue(usage["output_tokens"]) ?? 0
                    if inTok > 0 || outTok > 0 {
                        emit(.usage(inputTokens: inTok, outputTokens: outTok))
                    }
                }
                guard let choices = event["choices"] as? [[String: Any]],
                      let firstChoice = choices.first else { return }
                if let delta = firstChoice["delta"] as? [String: Any] {
                    if let reasoningDelta = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String),
                       !reasoningDelta.isEmpty {
                        produced = true
                        emit(.thinking(reasoningDelta))
                    }
                    if let content = delta["content"] as? String, !content.isEmpty {
                        produced = true
                        emitText(content)
                    }
                    if let tcs = delta["tool_calls"] as? [[String: Any]] {
                        for tc in tcs {
                            let fn = tc["function"] as? [String: Any]
                            let tid = (tc["id"] as? String) ?? ""
                            let fnName = (fn?["name"] as? String) ?? ""
                            let idx: Int
                            if let explicitIdx = intValue(tc["index"]) {
                                idx = explicitIdx
                            } else if !tid.isEmpty,
                                      let existingIdx = toolBuilders.first(where: { $0.value.id == tid })?.key {
                                idx = existingIdx
                            } else if tid.isEmpty && fnName.isEmpty {
                                idx = toolBuilders.keys.max() ?? 0
                            } else {
                                idx = toolBuilders.keys.max().map { $0 + 1 } ?? 0
                            }
                            var entry = toolBuilders[idx] ?? (id: "", name: "", args: "")
                            if !tid.isEmpty {
                                entry.id = tid
                            }
                            if let fn {
                                if !fnName.isEmpty {
                                    if entry.name.isEmpty {
                                        entry.name = fnName
                                    } else if fnName != entry.name {
                                        entry.name += fnName
                                    }
                                }
                                if let a = fn["arguments"] as? String, !a.isEmpty {
                                    entry.args += a
                                }
                            }
                            toolBuilders[idx] = entry
                            produced = true
                        }
                    }
                }
                if let finishReason = firstChoice["finish_reason"] as? String, finishReason == "tool_calls" {
                    flushToolBuilders()
                }
            }

            flushToolBuilders()

            // Non-streaming JSON fallback
            if !produced, let obj = jsonObject(leftover) {
                if let usage = obj["usage"] as? [String: Any] {
                    let inTok = intValue(usage["prompt_tokens"]) ?? intValue(usage["input_tokens"]) ?? 0
                    let outTok = intValue(usage["completion_tokens"]) ?? intValue(usage["output_tokens"]) ?? 0
                    if inTok > 0 || outTok > 0 {
                        emit(.usage(inputTokens: inTok, outputTokens: outTok))
                    }
                }
                if let choices = obj["choices"] as? [[String: Any]],
                   let message = choices.first?["message"] as? [String: Any] {
                    if let reasoningText = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String),
                       !reasoningText.isEmpty {
                        produced = true
                        emit(.thinking(reasoningText))
                    }
                    if let content = message["content"] as? String, !content.isEmpty {
                        produced = true
                        emitText(content)
                    }
                    if let tcs = message["tool_calls"] as? [[String: Any]] {
                        for tc in tcs {
                            guard let fn = tc["function"] as? [String: Any],
                                  let name = fn["name"] as? String, !name.isEmpty else { continue }
                            let tid = (tc["id"] as? String) ?? UUID().uuidString
                            let argsStr: String
                            if let s = fn["arguments"] as? String {
                                argsStr = s
                            } else if let dict = fn["arguments"] as? [String: Any] {
                                argsStr = jsonSerializedString(dict, fallback: "{}")
                            } else {
                                argsStr = "{}"
                            }
                            produced = true
                            emit(.toolCall(AgentNativeToolCall(id: tid, name: name, argumentsJSON: argsStr)))
                        }
                    }
                }
            }

            if !produced {
                throw AIProviderError.emptyResponse
            }
        } catch let err as AIProviderError {
            if !produced, case .http(let code, let detail) = err {
                let low = detail.lowercased()
                let isParallelToolCallsError = attachedParallelToolCalls
                    && (code == 400 || code == 422)
                    && (low.contains("parallel_tool_calls")
                        || low.contains("extra_forbidden")
                        || low.contains("unrecognized")
                        || low.contains("unknown field")
                        || low.contains("unknown parameter"))
                if isParallelToolCallsError {
                    try await streamOpenAICompatibleEvents(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        tools: tools,
                        mcpTools: mcpTools,
                        extraHeaders: extraHeaders,
                        allowToolFallbackRetry: allowToolFallbackRetry,
                        allowStreamOptions: allowStreamOptions,
                        allowReasoningEffort: allowReasoningEffort,
                        allowParallelToolCalls: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
                let isReasoningEffortError = attachReasoningEffort
                    && (code == 400 || code == 422)
                    && (low.contains("reasoning_effort")
                        || low.contains("reasoning")
                        || low.contains("extra_forbidden")
                        || low.contains("unrecognized")
                        || low.contains("unknown field")
                        || low.contains("unknown parameter"))
                if isReasoningEffortError {
                    try await streamOpenAICompatibleEvents(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        tools: tools,
                        mcpTools: mcpTools,
                        extraHeaders: extraHeaders,
                        allowToolFallbackRetry: allowToolFallbackRetry,
                        allowStreamOptions: allowStreamOptions,
                        allowReasoningEffort: false,
                        allowParallelToolCalls: allowParallelToolCalls,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
                let isStreamOptionsError = includeStreamOptions
                    && (code == 400 || code == 422)
                    && (low.contains("stream_options")
                        || low.contains("include_usage")
                        || low.contains("extra_forbidden")
                        || low.contains("unrecognized")
                        || low.contains("unknown field")
                        || low.contains("unknown parameter")
                        || (!attachTools && low.contains("unsupported")))
                if isStreamOptionsError {
                    try await streamOpenAICompatibleEvents(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        tools: tools,
                        mcpTools: mcpTools,
                        extraHeaders: extraHeaders,
                        allowToolFallbackRetry: allowToolFallbackRetry,
                        allowStreamOptions: false,
                        allowReasoningEffort: allowReasoningEffort,
                        allowParallelToolCalls: allowParallelToolCalls,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
                // Gracefully fall back to XML tool protocol if a provider/model rejects native `tools` parameter
                if allowToolFallbackRetry && attachTools && (code == 400 || code == 404 || code == 422),
                   (low.contains("tool") || low.contains("function") || low.contains("unsupported")) {
                    try await streamOpenAICompatibleEvents(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        tools: [],
                        mcpTools: [],
                        extraHeaders: extraHeaders,
                        allowToolFallbackRetry: false,
                        allowStreamOptions: false,
                        allowReasoningEffort: allowReasoningEffort,
                        allowParallelToolCalls: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
            }
            throw err
        }
    }

    private static func streamResponsesEvents(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String],
        isChatGPTLocal: Bool,
        allowReasoning: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        let url: URL
        if isChatGPTLocal {
            let endpointString = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "https://chatgpt.com/backend-api/codex/responses"
                : base.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = AIURLBuilder.validatedHTTPURL(endpointString) else {
                throw AIProviderError.invalidURL(endpointString)
            }
            url = parsed
        } else {
            guard let parsed = AIURLBuilder.responsesURL(base: base) else {
                throw AIProviderError.invalidURL(base)
            }
            url = parsed
        }

        let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: Any] = [
            "model": model,
            "input": buildResponsesInput(history: history),
            "stream": true
        ]
        var attachedReasoning = false
        if isChatGPTLocal {
            payload["instructions"] = trimmedSystem.isEmpty ? "You are a helpful assistant." : trimmedSystem
            payload["store"] = false
            if allowReasoning {
                payload["reasoning"] = [
                    "effort": reasoningEffort.openAIValue,
                    "summary": "auto"
                ]
                attachedReasoning = true
            }
        } else {
            if !trimmedSystem.isEmpty { payload["instructions"] = system }
            if let temperature, !isReasoningModel(model) { payload["temperature"] = temperature }
            if maxTokens > 0 { payload["max_output_tokens"] = maxTokens }
            if allowReasoning && looksLikeReasoningCapableModel(model) {
                payload["reasoning"] = [
                    "effort": reasoningEffort.openAIValue,
                    "summary": "auto"
                ]
                attachedReasoning = true
            }
        }
        if !tools.isEmpty || !mcpTools.isEmpty {
            var allTools = AgentToolSchemaBuilder.openAIResponsesTools(for: tools)
            allTools.append(contentsOf: openAIResponsesMCPTools(for: mcpTools))
            if !allTools.isEmpty {
                payload["tools"] = allTools
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if isChatGPTLocal {
            req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        }
        applyStandardHeaders(to: &req)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if !isChatGPTLocal && hostMatches(base, domain: "openrouter.ai") {
            req.setValue("https://github.com/userlethekhoi/3012", forHTTPHeaderField: "HTTP-Referer")
            req.setValue("3012 Mobile IDE", forHTTPHeaderField: "X-Title")
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        var completedFallbackText = ""
        var callsByItemID: [String: (callID: String, name: String, args: String)] = [:]
        var callOrder: [String] = []
        var itemIDByOutputIndex: [Int: String] = [:]
        var emittedItemIDs: Set<String> = []

        func extractResponsesOutputText(from dict: [String: Any]) -> String? {
            if let t = dict["output_text"] as? String, !t.isEmpty { return t }
            let target = (dict["response"] as? [String: Any]) ?? dict
            if let t = target["output_text"] as? String, !t.isEmpty { return t }
            if let output = target["output"] as? [[String: Any]] {
                var joined = ""
                for item in output {
                    if let contents = item["content"] as? [[String: Any]] {
                        for part in contents {
                            if let txt = part["text"] as? String { joined += txt }
                        }
                    }
                }
                if !joined.isEmpty { return joined }
            }
            return nil
        }

        func emitCompletedFunctionCalls(from dict: [String: Any]) {
            let target = (dict["response"] as? [String: Any]) ?? dict
            guard let output = target["output"] as? [[String: Any]] else { return }
            for item in output where (item["type"] as? String) == "function_call" {
                let rawItemID = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let rawCallID = (item["call_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let itemID = rawItemID ?? rawCallID ?? UUID().uuidString
                let callID = rawCallID ?? itemID
                guard !emittedItemIDs.contains(itemID) && !emittedItemIDs.contains(callID) else { continue }
                guard let name = item["name"] as? String, !name.isEmpty else { continue }
                emittedItemIDs.insert(itemID)
                emittedItemIDs.insert(callID)
                let args = (item["arguments"] as? String) ?? "{}"
                produced = true
                emit(.toolCall(AgentNativeToolCall(id: callID, name: name, argumentsJSON: args.isEmpty ? "{}" : args)))
            }
        }

        do {
            let leftover = try await consumeSSE(req) { event in
                let eventType = (event["type"] as? String) ?? ""
                if eventType == "response.failed" || eventType == "error" {
                    let errObj = nonNullError(from: event)
                        ?? (event["response"] as? [String: Any]).flatMap { nonNullError(from: $0) }
                    let statusCode = errObj.flatMap { extractHTTPStatusCode(from: $0) }
                        ?? extractHTTPStatusCode(from: event)
                        ?? 0
                    throw AIProviderError.http(statusCode, errObj.map { messageText(from: $0) } ?? "Responses API error")
                }

                if eventType == "response.reasoning_summary_text.delta"
                    || eventType == "response.reasoning.delta"
                    || eventType == "response.reasoning_text.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    produced = true
                    emit(.thinking(delta))
                    return
                }

                if eventType == "response.output_text.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    produced = true
                    emitText(delta)
                    return
                }

                if eventType == "response.output_item.added",
                   let item = event["item"] as? [String: Any],
                   (item["type"] as? String) == "function_call" {
                    let outIdx = intValue(event["output_index"])
                    let itemID = (item["id"] as? String) ?? outIdx.map { "out_\($0)" } ?? UUID().uuidString
                    let callID = (item["call_id"] as? String) ?? itemID
                    let name = (item["name"] as? String) ?? ""
                    let args = (item["arguments"] as? String) ?? ""
                    if callsByItemID[itemID] == nil {
                        callOrder.append(itemID)
                    }
                    callsByItemID[itemID] = (callID: callID, name: name, args: args)
                    if let outIdx { itemIDByOutputIndex[outIdx] = itemID }
                    produced = true
                    return
                }

                if eventType == "response.function_call_arguments.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    let itemID = (event["item_id"] as? String)
                        ?? intValue(event["output_index"]).flatMap { itemIDByOutputIndex[$0] }
                        ?? callOrder.last
                    if let itemID, var existing = callsByItemID[itemID] {
                        existing.args += delta
                        callsByItemID[itemID] = existing
                    }
                    produced = true
                    return
                }

                if eventType == "response.function_call_arguments.done" {
                    let itemID = (event["item_id"] as? String)
                        ?? intValue(event["output_index"]).flatMap { itemIDByOutputIndex[$0] }
                        ?? callOrder.last
                    if let itemID, var existing = callsByItemID[itemID],
                       let fullArgs = event["arguments"] as? String, !fullArgs.isEmpty, existing.args.isEmpty {
                        existing.args = fullArgs
                        callsByItemID[itemID] = existing
                    }
                    return
                }

                if eventType == "response.output_item.done",
                   let item = event["item"] as? [String: Any],
                   (item["type"] as? String) == "function_call" {
                    let outIdx = intValue(event["output_index"])
                    let rawItemID = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let rawCallID = (item["call_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let itemID = rawItemID
                        ?? outIdx.flatMap { itemIDByOutputIndex[$0] }
                        ?? rawCallID
                        ?? UUID().uuidString
                    let accumulated = callsByItemID.removeValue(forKey: itemID)
                    let name = ((item["name"] as? String)?.isEmpty == false ? (item["name"] as? String) : nil) ?? accumulated?.name ?? ""
                    let callID = rawCallID ?? accumulated?.callID ?? itemID
                    let itemArgs = (item["arguments"] as? String) ?? ""
                    let finalArgs = !itemArgs.isEmpty ? itemArgs : (accumulated?.args ?? "{}")
                    if !name.isEmpty, !emittedItemIDs.contains(itemID) && !emittedItemIDs.contains(callID) {
                        emittedItemIDs.insert(itemID)
                        emittedItemIDs.insert(callID)
                        produced = true
                        emit(.toolCall(AgentNativeToolCall(id: callID, name: name, argumentsJSON: finalArgs.isEmpty ? "{}" : finalArgs)))
                    }
                    return
                }

                // Proxy compatibility for OpenAI Chat Completions deltas on /responses
                if let choices = event["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any] {
                    if let r = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !r.isEmpty {
                        produced = true
                        emit(.thinking(r))
                    }
                    if let content = delta["content"] as? String, !content.isEmpty {
                        produced = true
                        emitText(content)
                        return
                    }
                }

                if eventType == "response.completed" || eventType == "response.done" || eventType == "response.incomplete" {
                    let respObj = (event["response"] as? [String: Any]) ?? event
                    if let usage = respObj["usage"] as? [String: Any] {
                        let inTok = intValue(usage["input_tokens"]) ?? intValue(usage["prompt_tokens"]) ?? 0
                        let outTok = intValue(usage["output_tokens"]) ?? intValue(usage["completion_tokens"]) ?? 0
                        if inTok > 0 || outTok > 0 {
                            emit(.usage(inputTokens: inTok, outputTokens: outTok))
                        }
                    }
                    if completedFallbackText.isEmpty {
                        completedFallbackText = extractResponsesOutputText(from: event) ?? ""
                    }
                    emitCompletedFunctionCalls(from: event)
                }
            }

            // Flush any unfinished function_call builders
            for itemID in callOrder {
                guard let pending = callsByItemID.removeValue(forKey: itemID),
                      !pending.name.isEmpty else { continue }
                let callID = pending.callID.isEmpty ? itemID : pending.callID
                guard !emittedItemIDs.contains(itemID) && !emittedItemIDs.contains(callID) else { continue }
                emittedItemIDs.insert(itemID)
                emittedItemIDs.insert(callID)
                produced = true
                emit(.toolCall(AgentNativeToolCall(
                    id: callID,
                    name: pending.name,
                    argumentsJSON: pending.args.isEmpty ? "{}" : pending.args
                )))
            }

            if !produced {
                if !completedFallbackText.isEmpty {
                    produced = true
                    emitText(completedFallbackText)
                } else if let obj = jsonObject(leftover) {
                    let respObj = (obj["response"] as? [String: Any]) ?? obj
                    if let usage = respObj["usage"] as? [String: Any] {
                        let inTok = intValue(usage["input_tokens"]) ?? intValue(usage["prompt_tokens"]) ?? 0
                        let outTok = intValue(usage["output_tokens"]) ?? intValue(usage["completion_tokens"]) ?? 0
                        if inTok > 0 || outTok > 0 {
                            emit(.usage(inputTokens: inTok, outputTokens: outTok))
                        }
                    }
                    emitCompletedFunctionCalls(from: obj)
                    if let extracted = extractResponsesOutputText(from: obj) {
                        produced = true
                        emitText(extracted)
                    } else if let choices = obj["choices"] as? [[String: Any]],
                              let message = choices.first?["message"] as? [String: Any],
                              let content = message["content"] as? String, !content.isEmpty {
                        produced = true
                        emitText(content)
                    }
                }
            }

            if !produced {
                throw AIProviderError.emptyResponse
            }
        } catch let err as AIProviderError {
            if !produced, attachedReasoning, case .http(let code, let detail) = err,
               (code == 400 || code == 422),
               detail.lowercased().contains("reasoning") {
                try await streamResponsesEvents(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    tools: tools,
                    mcpTools: mcpTools,
                    extraHeaders: extraHeaders,
                    isChatGPTLocal: isChatGPTLocal,
                    allowReasoning: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit,
                    emitText: emitText
                )
                return
            }
            if isChatGPTLocal, case .http(let code, let detail) = err, code == 401 || code == 403 {
                throw AIProviderError.http(
                    code,
                    "\(detail) — Nếu tài khoản Business/Org yêu cầu SSO hoặc hạn chế endpoint trực tiếp, hãy bấm 'SSO / Đăng nhập lại' trong Cấu hình AI hoặc thử model khác."
                )
            }
            throw err
        }
    }

    private static func streamAnthropicEvents(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String] = [:],
        enablePromptCaching: Bool = true,
        allowThinking: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.anthropicMessagesURL(base: base) else { throw AIProviderError.invalidURL(base) }
        let formattedMessages = buildAnthropicMessages(history: history, enablePromptCaching: enablePromptCaching)
        let lowerModel = model.lowercased()
        let isLegacyClaude3 = lowerModel.contains("claude-3-")
            && !lowerModel.contains("3-5")
            && !lowerModel.contains("3.5")
            && !lowerModel.contains("3-7")
            && !lowerModel.contains("3.7")
        let effectiveMax = isLegacyClaude3 ? min(maxTokens, 4096) : maxTokens
        let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)

        var payload: [String: Any] = [
            "model": model,
            "max_tokens": max(1024, effectiveMax),
            "messages": formattedMessages,
            "stream": true
        ]
        var betaFlags: [String] = []
        if enablePromptCaching {
            betaFlags.append("prompt-caching-2024-07-31")
        }
        if !trimmedSystem.isEmpty {
            if enablePromptCaching {
                payload["system"] = [
                    [
                        "type": "text",
                        "text": system,
                        "cache_control": ["type": "ephemeral"]
                    ]
                ]
            } else {
                payload["system"] = system
            }
        }
        if !tools.isEmpty || !mcpTools.isEmpty {
            var allTools = AgentToolSchemaBuilder.anthropicTools(for: tools)
            allTools.append(contentsOf: anthropicMCPTools(for: mcpTools))
            if !allTools.isEmpty {
                payload["tools"] = AgentStructuredMessageSerializer.applyAnthropicToolCacheBreakpoint(
                    allTools,
                    enabled: enablePromptCaching
                )
            }
        }
        let thinkingAttached = applyAnthropicReasoning(
            to: &payload,
            model: model,
            effectiveMaxTokens: effectiveMax,
            temperature: temperature,
            reasoningEffort: reasoningEffort,
            allowThinking: allowThinking
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyStandardHeaders(to: &req)
        if extraHeaders["X-Anthropic-Auth-Mode"] == "oauth" {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            betaFlags.append("oauth-2025-04-20")
        } else {
            req.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if !betaFlags.isEmpty {
            let deduped = mergeCommaSeparatedTokens(existing: "", incoming: betaFlags.joined(separator: ","))
            if !deduped.isEmpty {
                req.setValue(deduped, forHTTPHeaderField: "anthropic-beta")
            }
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        var inputTokens = 0
        var outputTokens = 0
        var toolBlocks: [Int: (id: String, name: String, args: String, hasInitialInputOnly: Bool)] = [:]

        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                let eventType = (event["type"] as? String) ?? ""
                switch eventType {
                case "message_start":
                    if let msg = event["message"] as? [String: Any],
                       let usage = msg["usage"] as? [String: Any] {
                        inputTokens = (intValue(usage["input_tokens"]) ?? 0)
                            + (intValue(usage["cache_read_input_tokens"]) ?? 0)
                            + (intValue(usage["cache_creation_input_tokens"]) ?? 0)
                    }
                case "message_delta":
                    if let usage = event["usage"] as? [String: Any],
                       let outTok = intValue(usage["output_tokens"]) {
                        outputTokens = outTok
                    }
                case "content_block_start":
                    let idx = intValue(event["index"]) ?? toolBlocks.count
                    if let block = event["content_block"] as? [String: Any],
                       (block["type"] as? String) == "tool_use" {
                        let tid = (block["id"] as? String) ?? UUID().uuidString
                        let name = (block["name"] as? String) ?? ""
                        var initialArgs = ""
                        var hasInitialInputOnly = false
                        if let inputDict = block["input"] as? [String: Any], !inputDict.isEmpty {
                            initialArgs = jsonSerializedString(inputDict, fallback: "")
                            hasInitialInputOnly = !initialArgs.isEmpty
                        }
                        toolBlocks[idx] = (id: tid, name: name, args: initialArgs, hasInitialInputOnly: hasInitialInputOnly)
                        produced = true
                    }
                case "content_block_delta":
                    let idx = intValue(event["index"]) ?? 0
                    guard let delta = event["delta"] as? [String: Any],
                          let deltaType = delta["type"] as? String else { return }
                    if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                        produced = true
                        emitText(text)
                    } else if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                        produced = true
                        emit(.thinking(thinking))
                    } else if deltaType == "signature_delta", let sig = delta["signature"] as? String, !sig.isEmpty {
                        produced = true
                        emit(.reasoningSignature(sig))
                    } else if deltaType == "input_json_delta", let partial = delta["partial_json"] as? String {
                        if var entry = toolBlocks[idx], !partial.isEmpty {
                            if entry.hasInitialInputOnly {
                                entry.args = partial
                                entry.hasInitialInputOnly = false
                            } else {
                                entry.args += partial
                            }
                            toolBlocks[idx] = entry
                        }
                    }
                case "content_block_stop":
                    let idx = intValue(event["index"]) ?? 0
                    if let entry = toolBlocks.removeValue(forKey: idx), !entry.name.isEmpty {
                        produced = true
                        emit(.toolCall(AgentNativeToolCall(
                            id: entry.id,
                            name: entry.name,
                            argumentsJSON: entry.args.isEmpty ? "{}" : entry.args
                        )))
                    }
                default:
                    break
                }
            }
        } catch let err as AIProviderError {
            if !produced, thinkingAttached, case .http(let code, let detail) = err,
               (code == 400 || code == 422) {
                let low = detail.lowercased()
                if low.contains("thinking") || low.contains("budget_tokens") {
                    try await streamAnthropicEvents(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        tools: tools,
                        mcpTools: mcpTools,
                        extraHeaders: extraHeaders,
                        enablePromptCaching: enablePromptCaching,
                        allowThinking: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit,
                        emitText: emitText
                    )
                    return
                }
            }
            throw err
        }

        // Flush any unclosed tool blocks
        for (_, entry) in toolBlocks.sorted(by: { $0.key < $1.key }) where !entry.name.isEmpty {
            produced = true
            emit(.toolCall(AgentNativeToolCall(
                id: entry.id,
                name: entry.name,
                argumentsJSON: entry.args.isEmpty ? "{}" : entry.args
            )))
        }

        // Non-streaming JSON fallback
        if !produced, let obj = jsonObject(leftover) {
            if let usage = obj["usage"] as? [String: Any] {
                let baseIn = intValue(usage["input_tokens"])
                let cacheRead = intValue(usage["cache_read_input_tokens"])
                let cacheCreate = intValue(usage["cache_creation_input_tokens"])
                if baseIn != nil || cacheRead != nil || cacheCreate != nil {
                    inputTokens = (baseIn ?? 0) + (cacheRead ?? 0) + (cacheCreate ?? 0)
                }
                outputTokens = intValue(usage["output_tokens"]) ?? outputTokens
            }
            if let contentBlocks = obj["content"] as? [[String: Any]] {
                for block in contentBlocks {
                    let bType = (block["type"] as? String) ?? ""
                    if bType == "thinking", let th = block["thinking"] as? String, !th.isEmpty {
                        produced = true
                        emit(.thinking(th))
                    } else if bType == "text", let txt = block["text"] as? String, !txt.isEmpty {
                        produced = true
                        emitText(txt)
                    } else if bType == "tool_use", let name = block["name"] as? String, !name.isEmpty {
                        let tid = (block["id"] as? String) ?? UUID().uuidString
                        let argsJSON = (block["input"] as? [String: Any]).map { jsonSerializedString($0, fallback: "{}") } ?? "{}"
                        produced = true
                        emit(.toolCall(AgentNativeToolCall(id: tid, name: name, argumentsJSON: argsJSON)))
                    }
                }
            }
        }

        if inputTokens > 0 || outputTokens > 0 {
            emit(.usage(inputTokens: inputTokens, outputTokens: outputTokens))
        }
        if !produced {
            throw AIProviderError.emptyResponse
        }
    }

    private static func streamGeminiEvents(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor] = [],
        extraHeaders: [String: String] = [:],
        allowThinkingConfig: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (AgentStreamChunk) -> Void,
        emitText: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.geminiStreamURL(base: base, model: model) else {
            throw AIProviderError.invalidURL(base)
        }
        var payload: [String: Any] = [
            "contents": buildGeminiContents(history: history)
        ]
        if !system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["systemInstruction"] = ["parts": [["text": system]]]
        }
        var genConfig: [String: Any] = [:]
        if let temperature { genConfig["temperature"] = temperature }
        if maxTokens > 0 { genConfig["maxOutputTokens"] = maxTokens }
        let attachedThinkingConfig = allowThinkingConfig && applyGeminiReasoning(
            to: &genConfig,
            model: model,
            reasoningEffort: reasoningEffort
        )
        if !genConfig.isEmpty { payload["generationConfig"] = genConfig }
        if !tools.isEmpty || !mcpTools.isEmpty {
            var declarations: [[String: Any]] = (AgentToolSchemaBuilder.geminiTools(for: tools).first?["functionDeclarations"] as? [[String: Any]]) ?? []
            declarations.append(contentsOf: geminiMCPDeclarations(for: mcpTools))
            if !declarations.isEmpty {
                payload["tools"] = [["functionDeclarations": declarations]]
            }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyStandardHeaders(to: &req)
        if extraHeaders["X-Google-Auth-Mode"] == "oauth" {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        } else {
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var blockedFinishReason: String? = nil
        var lastInputTokens = 0
        var lastCandidateTokens = 0
        var lastThoughtsTokens = 0
        var lastOutputTokens = 0
        let blockedFinishReasons: Set<String> = [
            "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY", "LANGUAGE"
        ]

        func emitGeminiEvent(_ event: [String: Any]) throws -> Bool {
            if let feedback = event["promptFeedback"] as? [String: Any],
               let reason = feedback["blockReason"] as? String, !reason.isEmpty {
                throw AIProviderError.unavailable("Gemini đã chặn yêu cầu: \(reason)")
            }
            if let usage = event["usageMetadata"] as? [String: Any] {
                if let inTok = intValue(usage["promptTokenCount"]) { lastInputTokens = inTok }
                if let candTok = intValue(usage["candidatesTokenCount"]) { lastCandidateTokens = candTok }
                if let thoughtsTok = intValue(usage["thoughtsTokenCount"]) { lastThoughtsTokens = thoughtsTok }
                lastOutputTokens = lastCandidateTokens + lastThoughtsTokens
            }
            guard let candidates = event["candidates"] as? [[String: Any]],
                  let firstCandidate = candidates.first else { return false }
            if let finishReason = firstCandidate["finishReason"] as? String,
               blockedFinishReasons.contains(finishReason.uppercased()) {
                blockedFinishReason = finishReason
            }
            guard let content = firstCandidate["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else { return false }
            var emitted = false
            for part in parts {
                let thoughtSig = (part["thoughtSignature"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if (part["thought"] as? Bool) == true {
                    if let thoughtText = part["text"] as? String, !thoughtText.isEmpty {
                        emit(.thinking(thoughtText))
                        emitted = true
                    }
                    if let thoughtSig, !thoughtSig.isEmpty {
                        emit(.reasoningSignature(thoughtSig))
                        emitted = true
                    }
                    continue
                }
                if let text = part["text"] as? String, !text.isEmpty {
                    emitText(text)
                    emitted = true
                }
                if let fc = part["functionCall"] as? [String: Any],
                   let name = fc["name"] as? String, !name.isEmpty {
                    let argsJSON = fc["args"].map { jsonSerializedString($0, fallback: "{}") } ?? "{}"
                    let nativeID = (fc["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedID = (nativeID?.isEmpty == false) ? nativeID! : UUID().uuidString
                    emit(.toolCall(AgentNativeToolCall(
                        id: resolvedID,
                        name: name,
                        argumentsJSON: argsJSON,
                        thoughtSignature: (thoughtSig?.isEmpty == false) ? thoughtSig : nil
                    )))
                    emitted = true
                }
            }
            return emitted
        }

        var produced = false
        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                if try emitGeminiEvent(event) {
                    produced = true
                }
            }
        } catch let err as AIProviderError {
            if !produced, attachedThinkingConfig, case .http(let code, let detail) = err,
               (code == 400 || code == 422),
               detail.lowercased().contains("thinking") {
                try await streamGeminiEvents(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    tools: tools,
                    mcpTools: mcpTools,
                    extraHeaders: extraHeaders,
                    allowThinkingConfig: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit,
                    emitText: emitText
                )
                return
            }
            throw err
        }
        if !produced, !leftover.isEmpty {
            if let obj = jsonObject(leftover) {
                if try emitGeminiEvent(obj) {
                    produced = true
                }
            } else if let data = leftover.data(using: .utf8),
                      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for item in arr {
                    if let err = nonNullError(from: item) {
                        throw AIProviderError.http(
                            extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: item) ?? 0,
                            messageText(from: err)
                        )
                    }
                    if try emitGeminiEvent(item) {
                        produced = true
                    }
                }
            }
        }
        if lastInputTokens > 0 || lastOutputTokens > 0 {
            emit(.usage(inputTokens: lastInputTokens, outputTokens: lastOutputTokens))
        }
        if !produced {
            if let reason = blockedFinishReason {
                throw AIProviderError.unavailable("Gemini đã chặn phản hồi (\(reason)).")
            }
            throw AIProviderError.emptyResponse
        }
    }

    private static func detectImageMIMEType(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "image/png"
        }
        if bytes.count >= 4, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 {
            return "image/gif"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "image/webp"
        }
        return "image/jpeg"
    }

    private static func historyContainsUserImages(_ history: [AIChatTurn]) -> Bool {
        history.contains { turn in
            turn.role == .user && turn.attachments.contains(where: { !$0.jpegData.isEmpty })
        }
    }

    private static func mcpToolParametersObject(from schemaJSON: String) -> [String: Any] {
        let trimmed = schemaJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           let data = trimmed.data(using: .utf8),
           var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if obj["type"] == nil {
                obj["type"] = "object"
            }
            if obj["properties"] == nil && (obj["type"] as? String) == "object" {
                obj["properties"] = [String: Any]()
            }
            return obj
        }
        return ["type": "object", "properties": [String: Any]()]
    }

    private static func sanitizeGeminiSchema(_ schema: [String: Any]) -> [String: Any] {
        let unsupportedKeys: Set<String> = [
            "$schema", "$id", "$defs", "definitions", "$ref", "additionalProperties",
            "title", "default", "examples", "const", "oneOf", "anyOf", "allOf"
        ]
        var cleaned: [String: Any] = [:]
        for (key, value) in schema {
            if unsupportedKeys.contains(key) { continue }
            if key == "properties", let props = value as? [String: Any] {
                var sanitizedProps: [String: Any] = [:]
                for (propName, propVal) in props {
                    if let propDict = propVal as? [String: Any] {
                        sanitizedProps[propName] = sanitizeGeminiSchema(propDict)
                    }
                }
                cleaned[key] = sanitizedProps
            } else if key == "items", let itemDict = value as? [String: Any] {
                cleaned[key] = sanitizeGeminiSchema(itemDict)
            } else {
                cleaned[key] = value
            }
        }
        if cleaned["type"] == nil {
            cleaned["type"] = "object"
        }
        if cleaned["properties"] == nil && (cleaned["type"] as? String) == "object" {
            cleaned["properties"] = [String: Any]()
        }
        return cleaned
    }

    private static func openAIChatMCPTools(for descriptors: [MCPToolDescriptor]) -> [[String: Any]] {
        descriptors.map { tool in
            let desc = tool.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                "type": "function",
                "function": [
                    "name": tool.qualifiedName,
                    "description": desc.isEmpty ? "MCP tool \(tool.name) from \(tool.serverName)" : desc,
                    "parameters": mcpToolParametersObject(from: tool.inputSchemaJSON)
                ]
            ]
        }
    }

    private static func openAIResponsesMCPTools(for descriptors: [MCPToolDescriptor]) -> [[String: Any]] {
        descriptors.map { tool in
            let desc = tool.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                "type": "function",
                "name": tool.qualifiedName,
                "description": desc.isEmpty ? "MCP tool \(tool.name) from \(tool.serverName)" : desc,
                "parameters": mcpToolParametersObject(from: tool.inputSchemaJSON)
            ]
        }
    }

    private static func anthropicMCPTools(for descriptors: [MCPToolDescriptor]) -> [[String: Any]] {
        descriptors.map { tool in
            let desc = tool.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                "name": tool.qualifiedName,
                "description": desc.isEmpty ? "MCP tool \(tool.name) from \(tool.serverName)" : desc,
                "input_schema": mcpToolParametersObject(from: tool.inputSchemaJSON)
            ]
        }
    }

    private static func geminiMCPDeclarations(for descriptors: [MCPToolDescriptor]) -> [[String: Any]] {
        descriptors.map { tool in
            let desc = tool.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                "name": tool.qualifiedName,
                "description": desc.isEmpty ? "MCP tool \(tool.name) from \(tool.serverName)" : desc,
                "parameters": sanitizeGeminiSchema(mcpToolParametersObject(from: tool.inputSchemaJSON))
            ]
        }
    }

    private static func toStructuredProtocolTurns(_ history: [AIChatTurn]) -> [AgentStructuredProtocolTurn] {
        history.map { turn in
            let validImages: [AgentStructuredImagePayload] = turn.role == .user
                ? turn.attachments.filter { !$0.jpegData.isEmpty }.map { img in
                    AgentStructuredImagePayload(
                        mimeType: detectImageMIMEType(img.jpegData),
                        base64Data: img.base64JPEG
                    )
                }
                : []
            return AgentStructuredProtocolTurn(
                role: turn.role.rawValue,
                text: turn.text,
                images: validImages,
                toolCalls: turn.toolCalls,
                toolResults: turn.toolResults,
                reasoningBlocks: turn.reasoningBlocks
            )
        }
    }

    private static func buildOpenAIMessages(system: String, history: [AIChatTurn], includeSystem: Bool) -> [[String: Any]] {
        AgentStructuredMessageSerializer.buildOpenAIChatMessages(
            system: system,
            turns: toStructuredProtocolTurns(history),
            includeSystem: includeSystem
        )
    }

    private static func buildResponsesInput(history: [AIChatTurn]) -> [[String: Any]] {
        AgentStructuredMessageSerializer.buildOpenAIResponsesInput(
            turns: toStructuredProtocolTurns(history)
        )
    }

    private static func buildAnthropicMessages(history: [AIChatTurn], enablePromptCaching: Bool = false) -> [[String: Any]] {
        AgentStructuredMessageSerializer.buildAnthropicMessages(
            turns: toStructuredProtocolTurns(history),
            enablePromptCaching: enablePromptCaching
        )
    }

    private static func buildGeminiContents(history: [AIChatTurn]) -> [[String: Any]] {
        AgentStructuredMessageSerializer.buildGeminiContents(
            turns: toStructuredProtocolTurns(history)
        )
    }

    private static func isReasoningModel(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let segments = lower.split(separator: "/").map(String.init)
        let lastSeg = segments.last ?? lower
        let vendorPrefix = segments.count > 1 ? segments.first : nil

        let isOpenAIReasoningPrefix = lastSeg.hasPrefix("o1") || lastSeg.hasPrefix("o3")
            || lastSeg.hasPrefix("o4") || lastSeg.hasPrefix("gpt-5") || lastSeg.hasPrefix("gpt-6")
        if isOpenAIReasoningPrefix && (vendorPrefix == nil || vendorPrefix == "openai") {
            return true
        }
        let isOpenAIModelPrefix = (vendorPrefix == "openai")
            || (vendorPrefix == nil && (lastSeg.hasPrefix("gpt-") || lastSeg.hasPrefix("o1") || lastSeg.hasPrefix("o3") || lastSeg.hasPrefix("o4")))
        if isOpenAIModelPrefix && (lastSeg.hasSuffix("-pro") || lastSeg.contains("-pro-")) {
            return true
        }
        return false
    }

    private static func looksLikeReasoningCapableModel(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lastSeg = lower.split(separator: "/").last.map(String.init) ?? lower
        if lastSeg.hasPrefix("o1-mini") || lastSeg.hasPrefix("o1-preview") {
            return false
        }
        return lastSeg.hasPrefix("o1")
            || lastSeg.hasPrefix("o3")
            || lastSeg.hasPrefix("o4")
            || lastSeg.hasPrefix("gpt-5")
            || lastSeg.hasPrefix("gpt-6")
            || lastSeg.contains("deepseek-r1")
            || lastSeg.contains("deepseek-reasoner")
            || lastSeg.contains("reasoning")
    }

    private static func shouldAttachOpenAIReasoningEffort(
        base: String,
        model: String,
        effort: AIReasoningEffort
    ) -> Bool {
        let isOpenAIHost = hostMatches(base, domain: "api.openai.com") || hostMatches(base, domain: "chatgpt.com")
        let isOpenRouterHost = hostMatches(base, domain: "openrouter.ai")
        let isCopilotHost = hostMatches(base, domain: "api.githubcopilot.com")
        guard isOpenAIHost || isOpenRouterHost || isCopilotHost else {
            return false
        }
        if isOpenRouterHost {
            return looksLikeReasoningCapableModel(model) || effort != .balanced
        }
        return looksLikeReasoningCapableModel(model)
    }

    private static func supportsAnthropicExtendedThinking(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("claude-3-7")
            || lower.contains("claude-3.7")
            || lower.contains("claude-4")
            || lower.contains("sonnet-4")
            || lower.contains("opus-4")
    }

    @discardableResult
    private static func applyAnthropicReasoning(
        to payload: inout [String: Any],
        model: String,
        effectiveMaxTokens: Int,
        temperature: Double?,
        reasoningEffort: AIReasoningEffort,
        allowThinking: Bool
    ) -> Bool {
        let baseMax = max(1024, effectiveMaxTokens)
        let budget = reasoningEffort.anthropicBudgetTokens
        if allowThinking,
           reasoningEffort != .fast,
           supportsAnthropicExtendedThinking(model),
           budget >= 1024 {
            payload["max_tokens"] = max(baseMax, budget + 2048)
            payload["thinking"] = [
                "type": "enabled",
                "budget_tokens": budget
            ]
            // Anthropic forbids non-1.0 temperature when extended thinking is enabled.
            return true
        }
        payload["max_tokens"] = baseMax
        if let temperature {
            payload["temperature"] = min(1.0, temperature)
        }
        return false
    }

    private static func supportsGeminiThinkingConfig(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("image") || lower.contains("tts") || lower.contains("embedding") {
            return false
        }
        return lower.contains("gemini-2.5")
            || lower.contains("gemini-2-5")
            || lower.contains("gemini-3")
    }

    @discardableResult
    private static func applyGeminiReasoning(
        to genConfig: inout [String: Any],
        model: String,
        reasoningEffort: AIReasoningEffort
    ) -> Bool {
        guard supportsGeminiThinkingConfig(model) else {
            return false
        }
        let rawBudget = reasoningEffort.geminiThinkingBudget
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Gemini 2.5 Pro requires thinking enabled (minimum budget 128); 0 is valid for Flash.
        let effectiveBudget = (rawBudget == 0 && lower.contains("2.5-pro")) ? 128 : rawBudget
        genConfig["thinkingConfig"] = ["thinkingBudget": effectiveBudget]
        return true
    }

    private static func streamChatGPTLocalOAuth(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        extraHeaders: [String: String],
        allowReasoning: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        let endpointString = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "https://chatgpt.com/backend-api/codex/responses"
            : base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = AIURLBuilder.validatedHTTPURL(endpointString) else {
            throw AIProviderError.invalidURL(endpointString)
        }
        let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: Any] = [
            "model": model,
            "instructions": trimmedSystem.isEmpty ? "You are a helpful assistant." : trimmedSystem,
            "input": buildResponsesInput(history: history),
            "store": false,
            "stream": true
        ]
        if allowReasoning {
            payload["reasoning"] = [
                "effort": reasoningEffort.openAIValue,
                "summary": "auto"
            ]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        applyStandardHeaders(to: &req)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        var completedFallbackText = ""

        func extractResponsesOutputText(from dict: [String: Any]) -> String? {
            if let t = dict["output_text"] as? String, !t.isEmpty { return t }
            let target = (dict["response"] as? [String: Any]) ?? dict
            if let t = target["output_text"] as? String, !t.isEmpty { return t }
            if let output = target["output"] as? [[String: Any]] {
                var joined = ""
                for item in output {
                    if let contents = item["content"] as? [[String: Any]] {
                        for part in contents {
                            if let txt = part["text"] as? String { joined += txt }
                        }
                    }
                }
                if !joined.isEmpty { return joined }
            }
            return nil
        }

        do {
            let leftover = try await consumeSSE(req) { event in
                let eventType = (event["type"] as? String) ?? ""
                if eventType == "response.failed" || eventType == "error" {
                    let errObj = nonNullError(from: event)
                        ?? (event["response"] as? [String: Any]).flatMap { nonNullError(from: $0) }
                    let statusCode = errObj.flatMap { extractHTTPStatusCode(from: $0) }
                        ?? extractHTTPStatusCode(from: event)
                        ?? 0
                    throw AIProviderError.http(statusCode, errObj.map { messageText(from: $0) } ?? "ChatGPT Codex endpoint error")
                }
                if eventType == "response.output_text.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    produced = true
                    emit(delta)
                    return
                }
                if let choices = event["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any],
                   let content = delta["content"] as? String, !content.isEmpty {
                    produced = true
                    emit(content)
                    return
                }
                if (eventType == "response.completed" || eventType == "response.done" || eventType == "response.incomplete") && completedFallbackText.isEmpty {
                    completedFallbackText = extractResponsesOutputText(from: event) ?? ""
                }
            }

            if !produced {
                if !completedFallbackText.isEmpty {
                    produced = true
                    emit(completedFallbackText)
                } else if let obj = jsonObject(leftover), let extracted = extractResponsesOutputText(from: obj) {
                    produced = true
                    emit(extracted)
                }
            }
            if !produced {
                throw AIProviderError.emptyResponse
            }
        } catch let err as AIProviderError {
            if !produced, allowReasoning, case .http(let code, let detail) = err,
               (code == 400 || code == 422),
               detail.lowercased().contains("reasoning") {
                try await streamChatGPTLocalOAuth(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    extraHeaders: extraHeaders,
                    allowReasoning: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit
                )
                return
            }
            if case .http(let code, let detail) = err, code == 401 || code == 403 {
                throw AIProviderError.http(
                    code,
                    "\(detail) — Nếu tài khoản Business/Org yêu cầu SSO hoặc hạn chế endpoint trực tiếp, hãy bấm 'SSO / Đăng nhập lại' trong Cấu hình AI hoặc thử model khác."
                )
            }
            throw err
        }
    }

    private static func streamGitHubCopilot(
        base: String,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        extraHeaders: [String: String],
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        let effectiveBase = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "https://api.githubcopilot.com"
            : base
        var mergedHeaders = extraHeaders
        mergedHeaders["Copilot-Integration-Id"] = "vscode-chat"
        mergedHeaders["Editor-Version"] = "3012/8.0"
        mergedHeaders["Editor-Plugin-Version"] = "3012-copilot/1.0"
        mergedHeaders["Openai-Intent"] = "conversation-panel"
        if historyContainsUserImages(history) {
            mergedHeaders["Copilot-Vision-Request"] = "true"
        }
        try await streamOpenAICompatible(
            base: effectiveBase,
            key: key,
            model: model,
            system: system,
            history: history,
            temperature: temperature,
            maxTokens: maxTokens,
            extraHeaders: mergedHeaders,
            reasoningEffort: reasoningEffort,
            emit: emit
        )
    }

    private static func streamOpenAICompatible(
        base: String, key: String, model: String, system: String,
        history: [AIChatTurn], temperature: Double?, maxTokens: Int,
        extraHeaders: [String: String] = [:],
        allowReasoningEffort: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.chatCompletionsURL(base: base) else { throw AIProviderError.invalidURL(base) }
        let messages = buildOpenAIMessages(system: system, history: history, includeSystem: true)
        let reasoning = isReasoningModel(model)
        let attachReasoningEffort = allowReasoningEffort
            && shouldAttachOpenAIReasoningEffort(base: base, model: model, effort: reasoningEffort)
        var payload: [String: Any] = ["model": model, "messages": messages, "stream": true]
        if let temperature, !reasoning { payload["temperature"] = temperature }
        if maxTokens > 0 {
            payload[reasoning ? "max_completion_tokens" : "max_tokens"] = maxTokens
        }
        if attachReasoningEffort {
            payload["reasoning_effort"] = reasoningEffort.openAIValue
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyStandardHeaders(to: &req)
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty { req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization") }
        if hostMatches(base, domain: "openrouter.ai") {
            req.setValue("https://github.com/userlethekhoi/3012", forHTTPHeaderField: "HTTP-Referer")
            req.setValue("3012 Mobile IDE", forHTTPHeaderField: "X-Title")
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                if let choices = event["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any],
                   let content = delta["content"] as? String, !content.isEmpty {
                    produced = true
                    emit(content)
                }
            }
        } catch let err as AIProviderError {
            if !produced, attachReasoningEffort, case .http(let code, let detail) = err,
               (code == 400 || code == 422) {
                let low = detail.lowercased()
                if low.contains("reasoning_effort") || low.contains("reasoning")
                    || low.contains("extra_forbidden") || low.contains("unrecognized")
                    || low.contains("unknown field") || low.contains("unknown parameter") {
                    try await streamOpenAICompatible(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        extraHeaders: extraHeaders,
                        allowReasoningEffort: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit
                    )
                    return
                }
            }
            throw err
        }
        // Some self-hosted servers ignore `stream: true` and return a single JSON body.
        if !produced, let obj = jsonObject(leftover),
           let choices = obj["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String, !content.isEmpty {
            produced = true
            emit(content)
        }
        if !produced {
            throw AIProviderError.emptyResponse
        }
    }

    private static func streamOpenAIResponses(
        base: String, key: String, model: String, system: String,
        history: [AIChatTurn], temperature: Double?, maxTokens: Int,
        extraHeaders: [String: String] = [:],
        allowReasoning: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.responsesURL(base: base) else { throw AIProviderError.invalidURL(base) }
        var payload: [String: Any] = [
            "model": model,
            "input": buildResponsesInput(history: history),
            "stream": true
        ]
        if !system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["instructions"] = system
        }
        if let temperature, !isReasoningModel(model) {
            payload["temperature"] = temperature
        }
        if maxTokens > 0 {
            payload["max_output_tokens"] = maxTokens
        }
        let attachedReasoning = allowReasoning && looksLikeReasoningCapableModel(model)
        if attachedReasoning {
            payload["reasoning"] = [
                "effort": reasoningEffort.openAIValue,
                "summary": "auto"
            ]
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyStandardHeaders(to: &req)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if hostMatches(base, domain: "openrouter.ai") {
            req.setValue("https://github.com/userlethekhoi/3012", forHTTPHeaderField: "HTTP-Referer")
            req.setValue("3012 Mobile IDE", forHTTPHeaderField: "X-Title")
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        var completedFallbackText = ""

        func extractResponsesOutputText(from dict: [String: Any]) -> String? {
            if let t = dict["output_text"] as? String, !t.isEmpty { return t }
            let target = (dict["response"] as? [String: Any]) ?? dict
            if let t = target["output_text"] as? String, !t.isEmpty { return t }
            if let output = target["output"] as? [[String: Any]] {
                var joined = ""
                for item in output {
                    if let contents = item["content"] as? [[String: Any]] {
                        for part in contents {
                            if let txt = part["text"] as? String {
                                joined += txt
                            }
                        }
                    }
                }
                if !joined.isEmpty { return joined }
            }
            return nil
        }

        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                let eventType = (event["type"] as? String) ?? ""
                if eventType == "response.failed" || eventType == "error" {
                    let errObj = nonNullError(from: event)
                        ?? (event["response"] as? [String: Any]).flatMap { nonNullError(from: $0) }
                    let statusCode = errObj.flatMap { extractHTTPStatusCode(from: $0) }
                        ?? extractHTTPStatusCode(from: event)
                        ?? 0
                    throw AIProviderError.http(statusCode, errObj.map { messageText(from: $0) } ?? "Responses API error")
                }
                if eventType == "response.output_text.delta",
                   let delta = event["delta"] as? String, !delta.isEmpty {
                    produced = true
                    emit(delta)
                    return
                }
                // Compatibility if proxy relays OpenAI Chat Completions deltas on /responses.
                if let choices = event["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any],
                   let content = delta["content"] as? String, !content.isEmpty {
                    produced = true
                    emit(content)
                    return
                }
                if (eventType == "response.completed" || eventType == "response.done" || eventType == "response.incomplete") && completedFallbackText.isEmpty {
                    completedFallbackText = extractResponsesOutputText(from: event) ?? ""
                }
            }
        } catch let err as AIProviderError {
            if !produced, attachedReasoning, case .http(let code, let detail) = err,
               (code == 400 || code == 422),
               detail.lowercased().contains("reasoning") {
                try await streamOpenAIResponses(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    extraHeaders: extraHeaders,
                    allowReasoning: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit
                )
                return
            }
            throw err
        }

        if !produced {
            if !completedFallbackText.isEmpty {
                produced = true
                emit(completedFallbackText)
            } else if let obj = jsonObject(leftover), let extracted = extractResponsesOutputText(from: obj) {
                produced = true
                emit(extracted)
            } else if let obj = jsonObject(leftover),
                      let choices = obj["choices"] as? [[String: Any]],
                      let message = choices.first?["message"] as? [String: Any],
                      let content = message["content"] as? String, !content.isEmpty {
                produced = true
                emit(content)
            }
        }
        if !produced {
            throw AIProviderError.emptyResponse
        }
    }

    private static func streamAnthropic(
        base: String, key: String, model: String, system: String,
        history: [AIChatTurn], temperature: Double?, maxTokens: Int,
        extraHeaders: [String: String] = [:],
        enablePromptCaching: Bool = true,
        allowThinking: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.anthropicMessagesURL(base: base) else { throw AIProviderError.invalidURL(base) }
        let formattedMessages = buildAnthropicMessages(history: history)
        let lowerModel = model.lowercased()
        let isLegacyClaude3 = lowerModel.contains("claude-3-")
            && !lowerModel.contains("3-5")
            && !lowerModel.contains("3.5")
            && !lowerModel.contains("3-7")
            && !lowerModel.contains("3.7")
        let effectiveMax = isLegacyClaude3 ? min(maxTokens, 4096) : maxTokens
        let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: Any] = [
            "model": model,
            "max_tokens": max(1024, effectiveMax),
            "messages": formattedMessages,
            "stream": true
        ]
        var betaFlags: [String] = []
        if !trimmedSystem.isEmpty {
            if enablePromptCaching {
                payload["system"] = [
                    [
                        "type": "text",
                        "text": system,
                        "cache_control": ["type": "ephemeral"]
                    ]
                ]
                betaFlags.append("prompt-caching-2024-07-31")
            } else {
                payload["system"] = system
            }
        }
        let thinkingAttached = applyAnthropicReasoning(
            to: &payload,
            model: model,
            effectiveMaxTokens: effectiveMax,
            temperature: temperature,
            reasoningEffort: reasoningEffort,
            allowThinking: allowThinking
        )

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyStandardHeaders(to: &req)
        if extraHeaders["X-Anthropic-Auth-Mode"] == "oauth" {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            betaFlags.append("oauth-2025-04-20")
        } else {
            req.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if !betaFlags.isEmpty {
            let deduped = mergeCommaSeparatedTokens(existing: "", incoming: betaFlags.joined(separator: ","))
            if !deduped.isEmpty {
                req.setValue(deduped, forHTTPHeaderField: "anthropic-beta")
            }
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var produced = false
        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                guard (event["type"] as? String) == "content_block_delta",
                      let delta = event["delta"] as? [String: Any],
                      (delta["type"] as? String) == "text_delta",
                      let text = delta["text"] as? String else { return }
                produced = true
                emit(text)
            }
        } catch let err as AIProviderError {
            if !produced, thinkingAttached, case .http(let code, let detail) = err,
               (code == 400 || code == 422) {
                let low = detail.lowercased()
                if low.contains("thinking") || low.contains("budget_tokens") {
                    try await streamAnthropic(
                        base: base,
                        key: key,
                        model: model,
                        system: system,
                        history: history,
                        temperature: temperature,
                        maxTokens: maxTokens,
                        extraHeaders: extraHeaders,
                        enablePromptCaching: enablePromptCaching,
                        allowThinking: false,
                        reasoningEffort: reasoningEffort,
                        emit: emit
                    )
                    return
                }
            }
            throw err
        }
        if !produced, let obj = jsonObject(leftover),
           let contentBlocks = obj["content"] as? [[String: Any]] {
            let text = contentBlocks.compactMap { ($0["type"] as? String) == "text" ? ($0["text"] as? String) : nil }.joined()
            if !text.isEmpty {
                produced = true
                emit(text)
            }
        }
        if !produced {
            throw AIProviderError.emptyResponse
        }
    }

    private static func streamGemini(
        base: String, key: String, model: String, system: String,
        history: [AIChatTurn], temperature: Double?, maxTokens: Int,
        extraHeaders: [String: String] = [:],
        allowThinkingConfig: Bool = true,
        reasoningEffort: AIReasoningEffort = .balanced,
        emit: (String) -> Void
    ) async throws {
        guard let url = AIURLBuilder.geminiStreamURL(base: base, model: model) else {
            throw AIProviderError.invalidURL(base)
        }
        var payload: [String: Any] = [
            "contents": buildGeminiContents(history: history)
        ]
        if !system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["systemInstruction"] = ["parts": [["text": system]]]
        }
        var genConfig: [String: Any] = [:]
        if let temperature { genConfig["temperature"] = temperature }
        if maxTokens > 0 { genConfig["maxOutputTokens"] = maxTokens }
        let attachedThinkingConfig = allowThinkingConfig && applyGeminiReasoning(
            to: &genConfig,
            model: model,
            reasoningEffort: reasoningEffort
        )
        if !genConfig.isEmpty { payload["generationConfig"] = genConfig }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyStandardHeaders(to: &req)
        if extraHeaders["X-Google-Auth-Mode"] == "oauth" {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        } else {
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        applyExtraHeaders(extraHeaders, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        var blockedFinishReason: String? = nil
        let blockedFinishReasons: Set<String> = [
            "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY", "LANGUAGE"
        ]

        func emitGeminiEvent(_ event: [String: Any]) throws -> Bool {
            if let feedback = event["promptFeedback"] as? [String: Any],
               let reason = feedback["blockReason"] as? String, !reason.isEmpty {
                throw AIProviderError.unavailable("Gemini đã chặn yêu cầu: \(reason)")
            }
            guard let candidates = event["candidates"] as? [[String: Any]],
                  let firstCandidate = candidates.first else { return false }
            if let finishReason = firstCandidate["finishReason"] as? String,
               blockedFinishReasons.contains(finishReason.uppercased()) {
                blockedFinishReason = finishReason
            }
            guard let content = firstCandidate["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else { return false }
            var emitted = false
            for part in parts where (part["thought"] as? Bool) != true {
                if let text = part["text"] as? String, !text.isEmpty {
                    emit(text)
                    emitted = true
                }
            }
            return emitted
        }

        var produced = false
        let leftover: String
        do {
            leftover = try await consumeSSE(req) { event in
                if try emitGeminiEvent(event) {
                    produced = true
                }
            }
        } catch let err as AIProviderError {
            if !produced, attachedThinkingConfig, case .http(let code, let detail) = err,
               (code == 400 || code == 422),
               detail.lowercased().contains("thinking") {
                try await streamGemini(
                    base: base,
                    key: key,
                    model: model,
                    system: system,
                    history: history,
                    temperature: temperature,
                    maxTokens: maxTokens,
                    extraHeaders: extraHeaders,
                    allowThinkingConfig: false,
                    reasoningEffort: reasoningEffort,
                    emit: emit
                )
                return
            }
            throw err
        }
        if !produced, !leftover.isEmpty {
            if let obj = jsonObject(leftover) {
                if try emitGeminiEvent(obj) {
                    produced = true
                }
            } else if let data = leftover.data(using: .utf8),
                      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for item in arr {
                    if let err = nonNullError(from: item) {
                        throw AIProviderError.http(
                            extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: item) ?? 0,
                            messageText(from: err)
                        )
                    }
                    if try emitGeminiEvent(item) {
                        produced = true
                    }
                }
            }
        }
        if !produced {
            if let reason = blockedFinishReason {
                throw AIProviderError.unavailable("Gemini đã chặn phản hồi (\(reason)).")
            }
            throw AIProviderError.emptyResponse
        }
    }

    // MARK: - Custom POST API Engine & Live Request/Response Inspector

    public static func renderCustomPostBody(
        template: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        apiKey: String,
        temperature: Double?,
        maxTokens: Int,
        stream: Bool
    ) -> String {
        let messagesJSON = jsonSerializedString(buildOpenAIMessages(system: system, history: history, includeSystem: true), fallback: "[]")
        let messagesNoSysJSON = jsonSerializedString(buildOpenAIMessages(system: system, history: history, includeSystem: false), fallback: "[]")
        let responsesInputJSON = jsonSerializedString(buildResponsesInput(history: history), fallback: "[]")
        let geminiContentsJSON = jsonSerializedString(buildGeminiContents(history: history), fallback: "[]")
        let lastUserPrompt = history.last(where: { $0.role == .user })?.text ?? history.last?.text ?? ""

        let tempNum = temperature.map { String(format: "%.2f", $0) } ?? "0.2"
        let maxTokStr = String(max(256, maxTokens))
        let streamStr = stream ? "true" : "false"

        let replacements: [String: String] = [
            "{{messages_no_system}}": messagesNoSysJSON,
            "{{messages}}": messagesJSON,
            "{{responses_input}}": responsesInputJSON,
            "{{gemini_contents}}": geminiContentsJSON,
            "{{prompt_json}}": jsonQuotedString(lastUserPrompt),
            "{{system_json}}": jsonQuotedString(system),
            "{{model}}": jsonEscapedInnerString(model),
            "{{system}}": jsonEscapedInnerString(system),
            "{{prompt}}": jsonEscapedInnerString(lastUserPrompt),
            "{{api_key}}": jsonEscapedInnerString(apiKey),
            "{{temperature}}": tempNum,
            "{{max_tokens}}": maxTokStr,
            "{{stream}}": streamStr
        ]
        return substitutePlaceholders(in: template, values: replacements)
    }

    public static func buildCustomPostURLRequest(
        config: AICustomPostConfig,
        apiKey: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int
    ) throws -> (request: URLRequest, renderedPreview: String) {
        let built = try buildCustomPostURLRequestInternal(
            config: config,
            apiKey: apiKey,
            model: model,
            system: system,
            history: history,
            temperature: temperature,
            maxTokens: maxTokens
        )
        return (built.request, built.renderedPreview)
    }

    private static func buildCustomPostURLRequestInternal(
        config: AICustomPostConfig,
        apiKey: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int
    ) throws -> (request: URLRequest, renderedPreview: String, maskedEndpointURL: String) {
        let effectiveModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? config.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        let trimmedEndpoint = config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let encodedModel = effectiveModel.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? effectiveModel
        let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? apiKey
        let maskedKeyToken = apiKey.isEmpty ? "" : maskSecretPreview(apiKey)

        let rawURL = substitutePlaceholders(
            in: trimmedEndpoint,
            values: [
                "{{model}}": encodedModel,
                "{{api_key}}": encodedKey
            ]
        )
        guard let url = AIURLBuilder.validatedHTTPURL(rawURL) else {
            throw AIProviderError.invalidURL(config.endpointURL)
        }

        let sentinel = "__3012_MASKED_API_KEY__"
        let sentinelURLString = substitutePlaceholders(
            in: trimmedEndpoint,
            values: [
                "{{model}}": encodedModel,
                "{{api_key}}": apiKey.isEmpty ? "" : sentinel
            ]
        )
        let maskedEndpointURL = sentinelURLString.replacingOccurrences(of: sentinel, with: maskedKeyToken)
        let previewPathWithQuery: String
        if let pURL = URL(string: sentinelURLString) {
            let rawPathWithQuery = (pURL.path.isEmpty ? "/" : pURL.path) + (pURL.query.map { "?\($0)" } ?? "")
            previewPathWithQuery = rawPathWithQuery.replacingOccurrences(of: sentinel, with: maskedKeyToken)
        } else {
            let rawPathWithQuery = (url.path.isEmpty ? "/" : url.path) + (url.query.map { "?\($0)" } ?? "")
            previewPathWithQuery = encodedKey.isEmpty ? rawPathWithQuery : rawPathWithQuery.replacingOccurrences(of: encodedKey, with: maskedKeyToken)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"

        var hasContentType = false
        var hasAccept = false
        var previewHeaders: [(String, String)] = []

        for item in config.headers where item.isEnabled {
            let headerKey = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !headerKey.isEmpty else { continue }
            let resolvedVal = substitutePlaceholders(
                in: item.value,
                values: [
                    "{{api_key}}": apiKey,
                    "{{model}}": effectiveModel
                ]
            )

            if headerKey.caseInsensitiveCompare("Content-Type") == .orderedSame { hasContentType = true }
            if headerKey.caseInsensitiveCompare("Accept") == .orderedSame { hasAccept = true }
            req.setValue(resolvedVal, forHTTPHeaderField: headerKey)

            let maskedVal: String
            if item.isSecret || (!apiKey.isEmpty && item.value.contains("{{api_key}}")) {
                maskedVal = maskSecretPreview(resolvedVal)
            } else {
                maskedVal = resolvedVal
            }
            previewHeaders.append((headerKey, maskedVal))
        }

        if !hasContentType {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            previewHeaders.append(("Content-Type", "application/json"))
        }
        if !hasAccept && config.useSSEResponse {
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            previewHeaders.append(("Accept", "text/event-stream"))
        }

        applyStandardHeaders(to: &req)
        if !previewHeaders.contains(where: { $0.0.caseInsensitiveCompare("User-Agent") == .orderedSame }),
           let ua = req.value(forHTTPHeaderField: "User-Agent") {
            previewHeaders.append(("User-Agent", ua))
        }

        let bodyText = renderCustomPostBody(
            template: config.bodyTemplate,
            model: effectiveModel,
            system: system,
            history: history,
            apiKey: apiKey,
            temperature: temperature,
            maxTokens: maxTokens,
            stream: config.useSSEResponse
        )
        let previewBodyText = renderCustomPostBody(
            template: config.bodyTemplate,
            model: effectiveModel,
            system: system,
            history: history,
            apiKey: maskedKeyToken,
            temperature: temperature,
            maxTokens: maxTokens,
            stream: config.useSSEResponse
        )
        req.httpBody = bodyText.data(using: .utf8)

        var lines: [String] = ["POST \(previewPathWithQuery) HTTP/1.1"]
        if let host = url.host {
            let portSuffix = url.port.map { ":\($0)" } ?? ""
            lines.append("Host: \(host)\(portSuffix)")
        }
        for (hk, hv) in previewHeaders {
            lines.append("\(hk): \(hv)")
        }
        lines.append("")
        lines.append(previewBodyText)

        return (req, lines.joined(separator: "\n"), maskedEndpointURL)
    }

    public static func extractValue(atDotPath path: String, from root: Any) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed
            .replacingOccurrences(of: "[", with: ".")
            .replacingOccurrences(of: "]", with: "")
        let segments = normalized.split(separator: ".").map(String.init)
        guard !segments.isEmpty else { return nil }

        var current: Any = root
        for seg in segments {
            if let dict = current as? [String: Any] {
                guard let next = dict[seg] else { return nil }
                current = next
            } else if let arr = current as? [Any], let idx = Int(seg), arr.indices.contains(idx) {
                current = arr[idx]
            } else {
                return nil
            }
        }
        if let str = current as? String {
            return str
        }
        if let parts = current as? [[String: Any]] {
            let texts = parts.compactMap { $0["text"] as? String }
            return texts.isEmpty ? nil : texts.joined()
        }
        return nil
    }

    public static func extractDeltaOrFullText(
        from event: [String: Any],
        primaryPath: String,
        fallbackPath: String,
        isFinalPass: Bool = false
    ) -> String? {
        let eventType = (event["type"] as? String) ?? ""
        let isTerminalDoneEvent = [
            "response.output_text.done",
            "response.content_part.done",
            "response.output_item.done",
            "response.completed",
            "response.done",
            "response.incomplete",
            "content_block_stop"
        ].contains(eventType)

        if !isFinalPass && isTerminalDoneEvent {
            return nil
        }

        let allowsBareDelta: Bool
        if isFinalPass || eventType.isEmpty {
            allowsBareDelta = true
        } else if eventType.hasPrefix("response.") {
            allowsBareDelta = (eventType == "response.output_text.delta")
        } else {
            allowsBareDelta = eventType.contains("delta")
        }

        let trimmedPrimary = primaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFallback = fallbackPath.trimmingCharacters(in: .whitespacesAndNewlines)

        if (trimmedPrimary != "delta" || allowsBareDelta),
           let s = extractValue(atDotPath: trimmedPrimary, from: event), !s.isEmpty {
            return s
        }
        if (trimmedFallback != "delta" || allowsBareDelta),
           let s = extractValue(atDotPath: trimmedFallback, from: event), !s.isEmpty {
            return s
        }

        let candidates = isFinalPass
            ? [
                "choices.0.message.content",
                "output_text",
                "response.output_text",
                "output.0.content.0.text",
                "response.output.0.content.0.text",
                "candidates.0.content.parts.0.text",
                "content.0.text",
                "choices.0.delta.content",
                "delta.text",
                "delta",
                "text",
                "content"
            ]
            : [
                "choices.0.delta.content",
                "delta.text",
                "candidates.0.content.parts.0.text",
                "output_text",
                "choices.0.message.content"
            ]
        for candidate in candidates {
            if candidate == "delta" && !allowsBareDelta {
                continue
            }
            if let s = extractValue(atDotPath: candidate, from: event), !s.isEmpty {
                return s
            }
        }
        if eventType == "response.output_text.delta", let d = event["delta"] as? String, !d.isEmpty {
            return d
        }
        return nil
    }

    private static func streamCustomPost(
        config: AICustomPostConfig,
        key: String,
        model: String,
        system: String,
        history: [AIChatTurn],
        temperature: Double?,
        maxTokens: Int,
        emit: (String) -> Void
    ) async throws {
        let built = try buildCustomPostURLRequest(
            config: config,
            apiKey: key,
            model: model,
            system: system,
            history: history,
            temperature: temperature,
            maxTokens: maxTokens
        )

        var produced = false
        var finalEvents: [[String: Any]] = []

        if config.useSSEResponse {
            let leftover = try await consumeSSE(built.request) { event in
                if finalEvents.count < 8 { finalEvents.append(event) }
                else { finalEvents[finalEvents.count - 1] = event }
                if let chunk = extractDeltaOrFullText(
                    from: event,
                    primaryPath: config.streamDeltaPath,
                    fallbackPath: config.streamEventTextFallback,
                    isFinalPass: false
                ), !chunk.isEmpty {
                    produced = true
                    emit(chunk)
                }
            }
            if !produced {
                if let obj = jsonObject(leftover),
                   let text = extractDeltaOrFullText(
                       from: obj,
                       primaryPath: config.responsePath,
                       fallbackPath: config.streamDeltaPath,
                       isFinalPass: true
                   ), !text.isEmpty {
                    produced = true
                    emit(text)
                } else {
                    for ev in finalEvents.reversed() {
                        if let text = extractDeltaOrFullText(
                            from: ev,
                            primaryPath: config.responsePath,
                            fallbackPath: config.streamEventTextFallback,
                            isFinalPass: true
                        ), !text.isEmpty {
                            produced = true
                            emit(text)
                            break
                        }
                    }
                }
            }
            if !produced {
                throw AIProviderError.emptyResponse
            }
        } else {
            let (data, _) = try await readBoundedResponseData(
                from: streamingSession,
                for: built.request,
                maxBytes: 8 * 1024 * 1024
            )
            if let json = try? JSONSerialization.jsonObject(with: data) {
                if let dict = json as? [String: Any] {
                    if let err = nonNullError(from: dict) {
                        throw AIProviderError.http(
                            extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: dict) ?? 0,
                            messageText(from: err)
                        )
                    }
                    if let text = extractDeltaOrFullText(
                        from: dict,
                        primaryPath: config.responsePath,
                        fallbackPath: config.streamDeltaPath,
                        isFinalPass: true
                    ), !text.isEmpty {
                        emit(text)
                        return
                    }
                } else if let text = extractValue(atDotPath: config.responsePath, from: json), !text.isEmpty {
                    emit(text)
                    return
                }
            }
            let raw = String(decoding: trimIncompleteTrailingUTF8(data), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                emit(raw)
            } else {
                throw AIProviderError.emptyResponse
            }
        }
    }

    /// Executes a live Custom POST request and streams raw bytes + metrics for `AICustomPostInspectorSheet`.
    public static func inspectCustomPost(
        config: AICustomPostConfig,
        apiKey: String,
        model: String,
        prompt: String,
        systemPrompt: String = "You are a helpful coding assistant.",
        temperature: Double? = nil,
        maxOutputTokens: Int = 2048,
        onLiveUpdate: (@MainActor @Sendable (AICustomPostInspectionResult) -> Void)? = nil
    ) async -> AICustomPostInspectionResult {
        let start = CFAbsoluteTimeGetCurrent()
        let history = [AIChatTurn(role: .user, text: prompt.isEmpty ? "Hey" : prompt)]

        let built: (request: URLRequest, renderedPreview: String, maskedEndpointURL: String)
        do {
            built = try buildCustomPostURLRequestInternal(
                config: config,
                apiKey: apiKey,
                model: model,
                system: systemPrompt,
                history: history,
                temperature: temperature,
                maxTokens: maxOutputTokens
            )
        } catch {
            return AICustomPostInspectionResult(
                endpointURL: config.endpointURL,
                statusCode: nil,
                durationSeconds: 0,
                responseByteCount: 0,
                renderedRequestText: config.bodyTemplate,
                rawResponseText: "",
                extractedAssistantText: "",
                errorMessage: error.localizedDescription
            )
        }

        var capturedStatus: Int? = nil
        var rawData = Data()
        var extracted = ""
        var lineBuffer: [UInt8] = []
        var eventDataLines: [String] = []
        var eventDataBytes = 0
        let maxInspectorEventBytes = 4 * 1024 * 1024
        var lastPublishAt = CFAbsoluteTimeGetCurrent()

        func makeSnapshot(error: String? = nil) -> AICustomPostInspectionResult {
            let elapsed = max(0, CFAbsoluteTimeGetCurrent() - start)
            let safeData = trimIncompleteTrailingUTF8(rawData)
            let rawText = String(decoding: safeData, as: UTF8.self)
            return AICustomPostInspectionResult(
                endpointURL: built.maskedEndpointURL,
                statusCode: capturedStatus,
                durationSeconds: elapsed,
                responseByteCount: rawData.count,
                renderedRequestText: built.renderedPreview,
                rawResponseText: rawText,
                extractedAssistantText: extracted,
                errorMessage: error
            )
        }

        func consumeInspectorSSELine(_ bytesLine: [UInt8]) throws {
            var slice = bytesLine
            if slice.last == 0x0D { slice.removeLast() }
            let line = String(decoding: slice, as: UTF8.self)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                let payload = eventDataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                eventDataLines.removeAll(keepingCapacity: true)
                eventDataBytes = 0
                if !payload.isEmpty && payload != "[DONE]", let obj = jsonObject(payload) {
                    if let chunk = extractDeltaOrFullText(
                        from: obj,
                        primaryPath: config.streamDeltaPath,
                        fallbackPath: config.streamEventTextFallback,
                        isFinalPass: false
                    ) {
                        extracted += chunk
                    }
                }
            } else if trimmed.hasPrefix("data:") {
                var val = String(trimmed.dropFirst(5))
                if val.hasPrefix(" ") { val.removeFirst() }
                if val.trimmingCharacters(in: .whitespaces) != "[DONE]" {
                    if !eventDataLines.isEmpty,
                       eventDataLines.count <= 8,
                       eventDataBytes <= 256 * 1024,
                       let firstLine = eventDataLines.first?.trimmingCharacters(in: .whitespaces),
                       let lastLine = eventDataLines.last?.trimmingCharacters(in: .whitespaces),
                       firstLine.hasPrefix("{"),
                       lastLine.hasSuffix("}"),
                       let obj = jsonObject(eventDataLines.joined(separator: "\n")) {
                        eventDataLines.removeAll(keepingCapacity: true)
                        eventDataBytes = 0
                        if let chunk = extractDeltaOrFullText(
                            from: obj,
                            primaryPath: config.streamDeltaPath,
                            fallbackPath: config.streamEventTextFallback,
                            isFinalPass: false
                        ) {
                            extracted += chunk
                        }
                    }
                    let additionBytes = val.utf8.count + (eventDataLines.isEmpty ? 0 : 1)
                    if eventDataBytes + additionBytes > maxInspectorEventBytes {
                        throw AIProviderError.invalidResponse
                    }
                    eventDataLines.append(val)
                    eventDataBytes += additionBytes
                }
            } else if config.useSSEResponse && eventDataLines.isEmpty,
                      trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
                      let obj = jsonObject(trimmed),
                      let chunk = extractDeltaOrFullText(
                          from: obj,
                          primaryPath: config.streamDeltaPath,
                          fallbackPath: config.streamEventTextFallback,
                          isFinalPass: false
                      ) {
                extracted += chunk
            }
        }

        do {
            try await validateRequestHostPreflight(built.request)
            let (bytes, response) = try await streamingSession.bytes(for: built.request)
            let task = bytes.task
            redirectGuardDelegate.registerTask(task)
            defer { redirectGuardDelegate.clearTaskState(for: task) }
            if let http = response as? HTTPURLResponse {
                capturedStatus = http.statusCode
            }
            if let onLiveUpdate {
                await onLiveUpdate(makeSnapshot())
            }

            var pendingCR = false
            for try await byte in bytes {
                try Task.checkCancellation()
                rawData.append(byte)
                if pendingCR {
                    pendingCR = false
                    if byte == 0x0A {
                        let now = CFAbsoluteTimeGetCurrent()
                        if now - lastPublishAt >= 0.08, let onLiveUpdate {
                            lastPublishAt = now
                            await onLiveUpdate(makeSnapshot())
                        }
                        if rawData.count > 2_000_000 {
                            task.cancel()
                            break
                        }
                        continue
                    }
                }
                if byte == 0x0A || byte == 0x0D {
                    if byte == 0x0D { pendingCR = true }
                    try consumeInspectorSSELine(lineBuffer)
                    lineBuffer.removeAll(keepingCapacity: true)
                } else {
                    lineBuffer.append(byte)
                }
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastPublishAt >= 0.08, let onLiveUpdate {
                    lastPublishAt = now
                    await onLiveUpdate(makeSnapshot())
                }
                if rawData.count > 2_000_000 {
                    task.cancel()
                    break
                }
            }
            try Task.checkCancellation()
            let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
            try Task.checkCancellation()
            if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
                rawData.removeAll(keepingCapacity: false)
                extracted = ""
                throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
            }
            if !lineBuffer.isEmpty {
                try consumeInspectorSSELine(lineBuffer)
            }
            try consumeInspectorSSELine([])

            if extracted.isEmpty {
                let rawText = String(decoding: trimIncompleteTrailingUTF8(rawData), as: UTF8.self)
                if let obj = jsonObject(rawText),
                   let full = extractDeltaOrFullText(
                       from: obj,
                       primaryPath: config.responsePath,
                       fallbackPath: config.streamDeltaPath,
                       isFinalPass: true
                   ) {
                    extracted = full
                }
            }

            let httpErr: String? = (capturedStatus.map { !(200..<300).contains($0) } ?? false)
                ? "HTTP \(capturedStatus ?? 0): \(extractErrorMessage(rawData))"
                : nil
            return makeSnapshot(error: httpErr)
        } catch {
            return makeSnapshot(error: error.localizedDescription)
        }
    }

    // MARK: Apple On-Device (Foundation Models, fully offline)

    public static func appleOnDeviceStatus() -> (available: Bool, detail: String) {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return (true, "Sẵn sàng — chạy hoàn toàn offline trên thiết bị, không gửi dữ liệu ra ngoài.")
            case .unavailable(let reason):
                return (false, "Chưa khả dụng trên máy này (\(String(describing: reason))). Hãy bật Apple Intelligence trong Cài đặt.")
            @unknown default:
                return (false, "Apple Intelligence chưa khả dụng trên máy này.")
            }
        }
        #endif
        return (false, "Cần iOS 26 trở lên và thiết bị hỗ trợ Apple Intelligence (iPhone 15 Pro trở lên, iPad M1 trở lên).")
    }

    private static func runAppleOnDevice(system: String, history: [AIChatTurn], emit: (String) -> Void) async throws {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let status = appleOnDeviceStatus()
            guard status.available else { throw AIProviderError.unavailable(status.detail) }
            var transcript = ""
            for turn in history.suffix(6) {
                let raw = turn.attachments.isEmpty ? turn.text : "\(turn.text)\n[Attached \(turn.attachments.count) image(s)]"
                let clipped = raw.count > 1800 ? String(raw.suffix(1800)) : raw
                transcript += (turn.role == .user ? "User: " : "Assistant: ") + clipped + "\n\n"
            }
            let sysPrefix = system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? ""
                : String(system.prefix(3500)) + "\n\n"
            let remainingBudget = max(1000, 11_000 - sysPrefix.count)
            let tail = transcript + "Assistant:"
            let boundedTail = tail.count > remainingBudget ? String(tail.suffix(remainingBudget)) : tail
            let prompt = sysPrefix + boundedTail
            let session = LanguageModelSession()
            let response = try await session.respond(to: prompt)
            emit(response.content)
            return
        }
        #endif
        throw AIProviderError.unavailable(appleOnDeviceStatus().detail)
    }

    // MARK: Networking Helpers

    private static func validateRequestHostPreflight(_ request: URLRequest) async throws {
        guard let host = request.url?.host, !host.isEmpty else { return }
        let isMetadata = await Task.detached(priority: .userInitiated) {
            AIProviderRedirectGuardDelegate.isCloudMetadataHost(host)
        }.value
        try Task.checkCancellation()
        if isMetadata {
            throw AIProviderError.unavailable("Blocked connection to disallowed cloud metadata host.")
        }
        if !AIProviderRedirectGuardDelegate.isNonPublicOrLocalHostLiteral(host) {
            let safe = await Task.detached(priority: .userInitiated) {
                AIProviderRedirectGuardDelegate.isSafePublicHost(host)
            }.value
            try Task.checkCancellation()
            guard safe else {
                throw AIProviderError.unavailable("Blocked connection to disallowed or non-public host.")
            }
        }
    }

    /// Reads a Server-Sent-Events stream line by line in realtime using strict LF splitting
    /// (preserving multi-byte UTF-8 sequences that contain 0x85). Returns any non-SSE body text.
    private static func consumeSSE(
        _ request: URLRequest,
        onEvent: ([String: Any]) throws -> Void
    ) async throws -> String {
        try await validateRequestHostPreflight(request)
        let (bytes, response) = try await streamingSession.bytes(for: request)
        let task = bytes.task
        redirectGuardDelegate.registerTask(task)
        defer { redirectGuardDelegate.clearTaskState(for: task) }

        if let http = response as? HTTPURLResponse {
            if !(200..<300).contains(http.statusCode) {
                var body = Data()
                for try await byte in bytes {
                    try Task.checkCancellation()
                    body.append(byte)
                    if body.count > 32_000 {
                        task.cancel()
                        break
                    }
                }
                try Task.checkCancellation()
                let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
                try Task.checkCancellation()
                if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
                    throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
                }
                if let qKey = Self.currentQuotaAccountKey {
                    AIQuotaTrackerService.ingestHTTPResponseHeaders(http.allHeaderFields, accountKey: qKey)
                }
                ingestCloudGatewayResponseIfNeeded(http: http, request: request, checkUnauthorized: true)
                throw AIProviderError.http(http.statusCode, extractErrorMessage(body))
            }
            if let qKey = Self.currentQuotaAccountKey {
                AIQuotaTrackerService.ingestHTTPResponseHeaders(http.allHeaderFields, accountKey: qKey)
            }
            ingestCloudGatewayResponseIfNeeded(http: http, request: request, checkUnauthorized: false)
        }

        let maxSSELineBytes = 4 * 1024 * 1024
        let maxSSEEventBytes = 4 * 1024 * 1024
        let maxSSELeftoverBytes = 1 * 1024 * 1024
        var lineBytes: [UInt8] = []
        var eventDataLines: [String] = []
        var eventDataBytes = 0
        var leftoverBytes: [UInt8] = []
        var firstNDJSONLineBytes: [UInt8] = []
        var ndjsonLineCount = 0

        func emitParsedSSEEvent(_ event: [String: Any]) throws {
            if let err = nonNullError(from: event) {
                throw AIProviderError.http(
                    extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: event) ?? 0,
                    messageText(from: err)
                )
            }
            try onEvent(event)
        }

        func flushSSEEvent() throws -> Bool {
            guard !eventDataLines.isEmpty else { return false }
            let payload = eventDataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            eventDataLines.removeAll(keepingCapacity: true)
            eventDataBytes = 0
            if payload.isEmpty { return false }
            if payload == "[DONE]" { return true }
            guard let event = jsonObject(payload) else { return false }
            try emitParsedSSEEvent(event)
            return false
        }

        func processLineBytes(_ rawLineBytes: [UInt8]) throws -> Bool {
            var slice = rawLineBytes
            if slice.last == 0x0D {
                slice.removeLast()
            }
            let rawLine = String(decoding: slice, as: UTF8.self)
            if rawLine.isEmpty {
                return try flushSSEEvent()
            }
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(":") {
                return false
            }
            if trimmed.hasPrefix("data:") {
                var value = String(trimmed.dropFirst(5))
                if value.hasPrefix(" ") { value.removeFirst() }
                if value.trimmingCharacters(in: .whitespaces) == "[DONE]" {
                    _ = try flushSSEEvent()
                    return true
                }
                if !eventDataLines.isEmpty,
                   eventDataLines.count <= 8,
                   eventDataBytes <= 256 * 1024,
                   let firstLine = eventDataLines.first?.trimmingCharacters(in: .whitespaces),
                   let lastLine = eventDataLines.last?.trimmingCharacters(in: .whitespaces),
                   firstLine.hasPrefix("{"),
                   lastLine.hasSuffix("}"),
                   let parsedEvent = jsonObject(eventDataLines.joined(separator: "\n")) {
                    eventDataLines.removeAll(keepingCapacity: true)
                    eventDataBytes = 0
                    try emitParsedSSEEvent(parsedEvent)
                }
                let additionBytes = value.utf8.count + (eventDataLines.isEmpty ? 0 : 1)
                if eventDataBytes + additionBytes > maxSSEEventBytes {
                    throw AIProviderError.invalidResponse
                }
                eventDataLines.append(value)
                eventDataBytes += additionBytes
            } else if trimmed.hasPrefix("event:") || trimmed.hasPrefix("id:") || trimmed.hasPrefix("retry:") {
                // SSE control fields
            } else if eventDataLines.isEmpty && leftoverBytes.isEmpty,
                      trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
                      let obj = jsonObject(trimmed) {
                if let err = nonNullError(from: obj) {
                    throw AIProviderError.http(
                        extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: obj) ?? 0,
                        messageText(from: err)
                    )
                }
                ndjsonLineCount += 1
                if ndjsonLineCount == 1 {
                    firstNDJSONLineBytes = slice
                } else if ndjsonLineCount == 2 {
                    firstNDJSONLineBytes.removeAll(keepingCapacity: false)
                }
                try onEvent(obj)
            } else {
                if leftoverBytes.count + slice.count + 1 > maxSSELeftoverBytes {
                    throw AIProviderError.invalidResponse
                }
                leftoverBytes.append(contentsOf: slice)
                leftoverBytes.append(0x0A)
            }
            return false
        }

        var pendingCR = false
        for try await byte in bytes {
            try Task.checkCancellation()
            if pendingCR {
                pendingCR = false
                if byte == 0x0A { continue }
            }
            if byte == 0x0A || byte == 0x0D {
                if byte == 0x0D { pendingCR = true }
                if try processLineBytes(lineBytes) {
                    lineBytes.removeAll(keepingCapacity: true)
                    task.cancel()
                    break
                }
                lineBytes.removeAll(keepingCapacity: true)
            } else {
                if lineBytes.count >= maxSSELineBytes {
                    task.cancel()
                    throw AIProviderError.invalidResponse
                }
                lineBytes.append(byte)
            }
        }
        try Task.checkCancellation()
        let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
        try Task.checkCancellation()
        if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
            throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
        }
        if !lineBytes.isEmpty {
            _ = try processLineBytes(lineBytes)
        }
        _ = try flushSSEEvent()

        let effectiveLeftoverBytes = (leftoverBytes.isEmpty && ndjsonLineCount == 1)
            ? firstNDJSONLineBytes
            : leftoverBytes
        let leftover = String(decoding: effectiveLeftoverBytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let obj = jsonObject(leftover), let err = nonNullError(from: obj) {
            throw AIProviderError.http(
                extractHTTPStatusCode(from: err) ?? extractHTTPStatusCode(from: obj) ?? 0,
                messageText(from: err)
            )
        }
        return leftover
    }

    private static func ingestCloudGatewayResponseIfNeeded(
        http: HTTPURLResponse,
        request: URLRequest,
        checkUnauthorized: Bool
    ) {
        CloudAccountService.ingestHTTPResponseHeaders(http.allHeaderFields, requestURL: request.url)
        guard checkUnauthorized,
              http.statusCode == 401,
              let reqURL = request.url,
              let authHeader = request.value(forHTTPHeaderField: "Authorization"),
              authHeader.hasPrefix("Bearer 3012_sess_") else {
            return
        }
        let configured = UserDefaults.standard.string(forKey: CloudBootstrapCore.customBaseURLDefaultsKey)
        guard CloudAccountCore.isMatchingCloudGatewayURL(reqURL, configuredBaseURL: configured) else {
            return
        }
        let failedToken = String(authHeader.dropFirst("Bearer ".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            CloudAccountService.shared.markSessionUnauthorized(ifMatchingToken: failedToken)
        }
    }

    private static func readBoundedResponseData(
        from targetSession: URLSession,
        for request: URLRequest,
        maxBytes: Int
    ) async throws -> (Data, URLResponse) {
        try await validateRequestHostPreflight(request)
        let (bytes, response) = try await targetSession.bytes(for: request)
        let task = bytes.task
        redirectGuardDelegate.registerTask(task)
        defer { redirectGuardDelegate.clearTaskState(for: task) }

        var data = Data()
        if let http = response as? HTTPURLResponse {
            if !(200..<300).contains(http.statusCode) {
                for try await byte in bytes {
                    try Task.checkCancellation()
                    data.append(byte)
                    if data.count >= 32_000 {
                        task.cancel()
                        break
                    }
                }
                try Task.checkCancellation()
                let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
                try Task.checkCancellation()
                if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
                    throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
                }
                if let qKey = Self.currentQuotaAccountKey {
                    AIQuotaTrackerService.ingestHTTPResponseHeaders(http.allHeaderFields, accountKey: qKey)
                }
                ingestCloudGatewayResponseIfNeeded(http: http, request: request, checkUnauthorized: true)
                throw AIProviderError.http(http.statusCode, extractErrorMessage(data))
            }
            if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
                task.cancel()
                throw AIProviderError.invalidResponse
            }
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            if data.count >= maxBytes {
                task.cancel()
                throw AIProviderError.invalidResponse
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        let metricsVerified = await redirectGuardDelegate.waitForMetricsIfNeeded(for: task)
        try Task.checkCancellation()
        if !metricsVerified || redirectGuardDelegate.didConnectToBlockedPeerIP(for: task) {
            throw AIProviderError.unavailable("Blocked connection to disallowed or unverified peer IP address.")
        }
        if let http = response as? HTTPURLResponse {
            if let qKey = Self.currentQuotaAccountKey {
                AIQuotaTrackerService.ingestHTTPResponseHeaders(http.allHeaderFields, accountKey: qKey)
            }
            ingestCloudGatewayResponseIfNeeded(http: http, request: request, checkUnauthorized: false)
        }
        return (data, response)
    }

    private static func fetchJSON(_ request: URLRequest) async throws -> Any {
        let (data, _) = try await readBoundedResponseData(
            from: session,
            for: request,
            maxBytes: 4 * 1024 * 1024
        )
        return try JSONSerialization.jsonObject(with: data)
    }

    private static func jsonObject(_ text: String) -> [String: Any]? {
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func jsonSerializedString(_ object: Any, fallback: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            return fallback
        }
        return str
    }

    private static func jsonQuotedString(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes]),
           let arrStr = String(data: data, encoding: .utf8),
           arrStr.count >= 2 {
            return String(arrStr.dropFirst().dropLast())
        }
        return "\"\""
    }

    private static func jsonEscapedInnerString(_ value: String) -> String {
        let quoted = jsonQuotedString(value)
        if quoted.count >= 2 && quoted.hasPrefix("\"") && quoted.hasSuffix("\"") {
            return String(quoted.dropFirst().dropLast())
        }
        return value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
    }

    private static func maskSecretPreview(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.lowercased().hasPrefix("bearer ") {
            let token = String(trimmed.dropFirst(7))
            let tail = token.count > 4 ? String(token.suffix(4)) : ""
            return "Bearer ••••••••\(tail)"
        }
        let tail = trimmed.count > 4 ? String(trimmed.suffix(4)) : ""
        return "••••••••\(tail)"
    }

    private static func trimIncompleteTrailingUTF8(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        let tail = Array(data.suffix(4))
        var idx = tail.count - 1
        if tail[idx] < 0x80 { return data }
        var contCount = 0
        while idx > 0 && (tail[idx] & 0xC0) == 0x80 && contCount < 3 {
            contCount += 1
            idx -= 1
        }
        let lead = tail[idx]
        let expectedLength: Int
        if (lead & 0xE0) == 0xC0 {
            expectedLength = 2
        } else if (lead & 0xF0) == 0xE0 {
            expectedLength = 3
        } else if (lead & 0xF8) == 0xF0 {
            expectedLength = 4
        } else {
            return data
        }
        let actualLength = tail.count - idx
        if actualLength < expectedLength {
            return data.dropLast(actualLength)
        }
        return data
    }

    private static func nonNullError(from dict: [String: Any]) -> Any? {
        guard let raw = dict["error"] else { return nil }
        if raw is NSNull { return nil }
        if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            if !num.boolValue { return nil }
        }
        if let str = raw as? String, str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        return raw
    }

    private static func extractHTTPStatusCode(from error: Any) -> Int? {
        func validStatus(_ value: Int?) -> Int? {
            guard let value, (100...599).contains(value) else { return nil }
            return value
        }
        func parseCode(_ raw: Any?) -> Int? {
            if let n = intValue(raw) {
                return validStatus(n)
            }
            if let s = raw as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if let n = Int(trimmed) {
                    return validStatus(n)
                }
                switch trimmed.lowercased() {
                case "rate_limit_exceeded", "rate_limit_error", "resource_exhausted", "too_many_requests":
                    return 429
                case "overloaded_error", "service_unavailable":
                    return 503
                case "invalid_api_key", "authentication_error", "unauthorized":
                    return 401
                case "permission_error", "forbidden":
                    return 403
                case "not_found_error", "model_not_found":
                    return 404
                default:
                    return nil
                }
            }
            return nil
        }
        guard let dict = error as? [String: Any] else { return nil }
        if let code = parseCode(dict["status_code"])
            ?? parseCode(dict["statusCode"])
            ?? parseCode(dict["http_status"])
            ?? parseCode(dict["code"])
            ?? parseCode(dict["status"]) {
            return code
        }
        if let nested = dict["error"] {
            return extractHTTPStatusCode(from: nested)
        }
        return nil
    }

    private static func messageText(from error: Any) -> String {
        if let dict = error as? [String: Any] {
            if let msg = dict["message"] as? String { return msg }
            if let type = dict["type"] as? String { return type }
        }
        if let str = error as? String { return str }
        return String(describing: error)
    }

    static func extractErrorMessage(_ data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) {
            if let dict = json as? [String: Any] {
                if let err = nonNullError(from: dict) { return messageText(from: err) }
                if let msg = dict["message"] as? String { return msg }
                if let detail = dict["detail"] as? String { return detail }
            }
            if let arr = json as? [[String: Any]], let first = arr.first, let err = nonNullError(from: first) {
                return messageText(from: err)
            }
        }
        let safePrefix = trimIncompleteTrailingUTF8(data.prefix(400))
        let raw = String(decoding: safePrefix, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Máy chủ không trả về nội dung." : raw
    }

    private static func intValue(_ any: Any?) -> Int? {
        guard let num = any as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        return num.intValue
    }

    private static func unixDate(_ any: Any?) -> Date? {
        guard let num = any as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let value = num.doubleValue
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }

    private static func isoDate(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        isoLock.lock()
        defer { isoLock.unlock() }
        if let d = isoFractionalFormatter.date(from: string) { return d }
        return isoStandardFormatter.date(from: string)
    }
}
