import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

public enum OnDeviceAgentStepStatus: String, Equatable, Sendable {
    case awaitingApproval
    case running
    case succeeded
    case denied
    case failed
}

public struct OnDeviceAgentStep: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let stepIndex: Int
    public let tool: AgentToolKind
    public let summary: String
    public var status: OnDeviceAgentStepStatus
    public var detail: String
    public var durationMs: Int?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        stepIndex: Int,
        tool: AgentToolKind,
        summary: String,
        status: OnDeviceAgentStepStatus,
        detail: String = "",
        durationMs: Int? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.stepIndex = stepIndex
        self.tool = tool
        self.summary = summary
        self.status = status
        self.detail = detail
        self.durationMs = durationMs
        self.timestamp = timestamp
    }
}

public struct OnDeviceAgentPendingApproval: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let invocation: AgentToolInvocation
    public let reason: String
    public let previewText: String
}

public enum OnDeviceAgentApprovalChoice: Sendable {
    case approveOnce
    case allowToolForSession
    case deny
    case stopRun
}

private final class AgentCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

private struct SemanticCandidateFile: Sendable {
    let rel: String
    let url: URL
}

private final class SafeDocsRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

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

    func waitForMetricsIfNeeded(timeoutNanoseconds: UInt64 = 2_000_000_000) async -> Bool {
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

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url?.absoluteString,
              OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(targetURL),
              let targetHost = request.url?.host,
              OnDeviceAgentService.resolveAndValidatePublicHost(targetHost) else {
            completionHandler(nil)
            return
        }
        var sanitized = request
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        var blockedIP: String? = nil
        var verifiedPeerCount = 0
        for transaction in metrics.transactionMetrics {
            if transaction.resourceFetchType == .localCache {
                blockedIP = "local-cache"
                break
            }
            let rawAddress = transaction.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if rawAddress.isEmpty {
                let isSyntheticUnconnected = (transaction.resourceFetchType == .unknown)
                    && transaction.connectStartDate == nil
                    && transaction.domainLookupStartDate == nil
                    && transaction.response == nil
                if isSyntheticUnconnected {
                    continue
                }
                blockedIP = "unverified-peer"
                break
            }
            if !OnDeviceAgentService.isPublicIPAddressString(rawAddress) {
                blockedIP = rawAddress
                break
            }
            verifiedPeerCount += 1
        }
        if blockedIP == nil && verifiedPeerCount == 0 {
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

private final class SafeAgentHTTPRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    let allowedLiveServerPort: Int?
    let originalScheme: String
    let originalHost: String
    let originalPort: Int?
    let initialWasLocalhost: Bool

    private let stateLock = NSLock()
    private var _didBlockUnsafeRedirect = false
    private var _blockedRedirectTarget: String?
    private var _didFinishMetrics = false
    private var _didConnectToNonPublicIP = false
    private var _blockedPeerIP: String?
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    var didBlockUnsafeRedirect: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didBlockUnsafeRedirect
    }

    var blockedRedirectTarget: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _blockedRedirectTarget
    }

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

    private func markBlockedRedirect(_ target: String) {
        stateLock.lock()
        _didBlockUnsafeRedirect = true
        _blockedRedirectTarget = target
        stateLock.unlock()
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

    func waitForMetricsIfNeeded(timeoutNanoseconds: UInt64 = 2_000_000_000) async -> Bool {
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

    private static func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    init(allowedLiveServerPort: Int?, originalURL: URL, initialWasLocalhost: Bool) {
        self.allowedLiveServerPort = allowedLiveServerPort
        self.originalScheme = originalURL.scheme?.lowercased() ?? ""
        self.originalHost = originalURL.host?.lowercased() ?? ""
        self.originalPort = Self.effectivePort(for: originalURL)
        self.initialWasLocalhost = initialWasLocalhost
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url else {
            markBlockedRedirect("(missing redirect URL)")
            completionHandler(nil)
            return
        }
        let targetAbsolute = targetURL.absoluteString
        let effectiveLivePort = initialWasLocalhost ? allowedLiveServerPort : nil
        guard AgentToolkitV3Core.isAllowedAgentHTTPURL(targetAbsolute, allowedLiveServerPort: effectiveLivePort),
              let targetHost = targetURL.host?.lowercased(),
              !targetHost.isEmpty else {
            markBlockedRedirect(targetAbsolute)
            completionHandler(nil)
            return
        }
        let targetScheme = targetURL.scheme?.lowercased() ?? ""
        let isLoopbackLive = (targetScheme == "http")
            && (targetHost == "127.0.0.1" || targetHost == "localhost")
        if !isLoopbackLive {
            guard OnDeviceAgentService.resolveAndValidatePublicHost(targetHost) else {
                markBlockedRedirect(targetAbsolute)
                completionHandler(nil)
                return
            }
        }
        let targetPort = Self.effectivePort(for: targetURL)
        var sanitized = request
        if targetScheme != originalScheme || targetHost != originalHost || targetPort != originalPort {
            let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            let nextMethod = (request.httpMethod ?? "GET").uppercased()
            let isSafeReadMethod = (origMethod == "GET" || origMethod == "HEAD")
                && (nextMethod == "GET" || nextMethod == "HEAD")
            if !isSafeReadMethod || request.httpBody != nil || request.httpBodyStream != nil {
                markBlockedRedirect(targetAbsolute)
                completionHandler(nil)
                return
            }
            let sensitiveSubstrings = ["auth", "token", "key", "secret", "cookie"]
            if let existingHeaders = sanitized.allHTTPHeaderFields {
                for headerName in existingHeaders.keys {
                    let lowered = headerName.lowercased()
                    if lowered == "proxy-authorization"
                        || sensitiveSubstrings.contains(where: { lowered.contains($0) }) {
                        sanitized.setValue(nil, forHTTPHeaderField: headerName)
                    }
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        var blockedIP: String? = nil
        var verifiedPeerCount = 0
        for transaction in metrics.transactionMetrics {
            if transaction.resourceFetchType == .localCache {
                blockedIP = "local-cache"
                break
            }
            let rawAddress = transaction.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if rawAddress.isEmpty {
                let isSyntheticUnconnected = (transaction.resourceFetchType == .unknown)
                    && transaction.connectStartDate == nil
                    && transaction.domainLookupStartDate == nil
                    && transaction.response == nil
                if isSyntheticUnconnected {
                    continue
                }
                blockedIP = "unverified-peer"
                break
            }
            let txURL = transaction.request.url
            let txHost = txURL?.host?.lowercased() ?? ""
            let txIsAllowedLoopback = initialWasLocalhost
                && txURL?.scheme?.lowercased() == "http"
                && (txHost == "127.0.0.1" || txHost == "localhost")
                && allowedLiveServerPort != nil
                && txURL?.port == allowedLiveServerPort
            if txIsAllowedLoopback {
                guard let canonical = OnDeviceAgentService.canonicalIPAddressString(rawAddress),
                      canonical == "127.0.0.1" || canonical == "::1" || canonical == "::ffff:127.0.0.1" else {
                    blockedIP = rawAddress
                    break
                }
                verifiedPeerCount += 1
                continue
            }
            if !OnDeviceAgentService.isPublicIPAddressString(rawAddress) {
                blockedIP = rawAddress
                break
            }
            verifiedPeerCount += 1
        }
        if blockedIP == nil && verifiedPeerCount == 0 {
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

/// Real On-Device Autonomous AI Agent v3 execution engine with native tool calling streaming,
/// 37 workspace/runtime/web power tools, dynamic tool pruning, 4-level permission matrix,
/// zero-delay send pipeline, background execution keep-alive, automatic Checkpoint protection,
/// SecretGuard + symlink + SSRF defenses, autonomous post-edit verification, and unified chat history.
@MainActor
public final class OnDeviceAgentService: ObservableObject {
    /// Live Web F12 preview telemetry hook injected by UI/LiveServer layer without circular dependencies.
    public static var livePreviewTelemetryProvider: (() -> (url: String?, isRunning: Bool, port: Int?, consoleErrors: [String], networkErrors: [String]))? = nil
    /// Latest compiler / Theos build diagnostics hook injected by App/Build services.
    public static var latestBuildDiagnosticsProvider: (() -> String)? = nil

    private static let permissionLevelKey = "3012.onDeviceAgent.permissionLevel"
    private static let maxStepsKey = "3012.onDeviceAgent.maxSteps"
    private static let autoVerifyKey = "3012.onDeviceAgent.autoVerifyAfterEdit"
    private static let autonomousFixLoopKey = "3012.onDeviceAgent.autonomousFixLoopEnabled"

    @Published public var permissionLevel: AgentPermissionLevel {
        didSet { UserDefaults.standard.set(permissionLevel.rawValue, forKey: Self.permissionLevelKey) }
    }
    @Published public var maxSteps: Int {
        didSet {
            let clamped = max(2, min(maxSteps, 32))
            if clamped != maxSteps { maxSteps = clamped; return }
            UserDefaults.standard.set(clamped, forKey: Self.maxStepsKey)
        }
    }
    @Published public var autoVerifyAfterEdit: Bool {
        didSet { UserDefaults.standard.set(autoVerifyAfterEdit, forKey: Self.autoVerifyKey) }
    }
    @Published public var autonomousFixLoopEnabled: Bool = false {
        didSet { UserDefaults.standard.set(autonomousFixLoopEnabled, forKey: Self.autonomousFixLoopKey) }
    }
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var currentTurn: Int = 0
    @Published public private(set) var steps: [OnDeviceAgentStep] = []
    @Published public private(set) var sessionAllowedTools: Set<AgentToolKind> = []
    @Published public private(set) var pendingApproval: OnDeviceAgentPendingApproval? = nil
    @Published public private(set) var assistantNarrative: String = ""
    @Published public private(set) var statusBanner: String? = nil
    @Published public private(set) var lastUsedModelLabel: String = ""
    @Published public private(set) var liveThinkingText: String = ""
    @Published public private(set) var liveStreamingText: String = ""
    @Published public var activePlan: AgentExecutionPlan? = nil
    @Published public private(set) var currentToolSummary: String = ""
    /// Live Agent task checklist updated via `update_agent_todo`.
    @Published public private(set) var liveTodoItems: [AgentTodoItem] = []
    /// Concise 1-line summary for the 32pt Live Process Capsule and Floating Background Agent Pill.
    @Published public private(set) var liveActivityLabel: String = ""
    /// Ordered list of workspace-relative paths modified during the most recent Agent run.
    @Published public private(set) var lastRunModifiedFiles: [String] = []
    /// Newest-first Checkpoint IDs created during the most recent Agent run (ready for LIFO 1-tap rollback).
    @Published public private(set) var lastRunCheckpointIDs: [UUID] = []
    /// Saved checkpoint when an Agent run hits its turn budget, enabling 1-tap "+8 turns" continuation.
    @Published public private(set) var lastRunCheckpoint: AgentRunCheckpointSummary? = nil

    public var canContinueFromCheckpoint: Bool {
        !isRunning && lastRunCheckpoint != nil
    }

    private struct PlannedToolCall: Sendable {
        let callID: String
        let invocation: AgentToolInvocation
        let mcpDescriptor: MCPToolDescriptor?
        let isNativeCall: Bool
    }

    private static let parallelSafeLocalReadTools: Set<AgentToolKind> = [
        .listFiles, .readFile, .readMultipleFiles, .searchCode, .grepRegex,
        .semanticSearch, .findSymbol, .getFileOutline,
        .gitStatus, .gitDiff, .gitLog, .gitLogAndBranch,
        .getDiagnostics, .inspectLivePreview, .inspectBuildErrors,
        .updateAgentTodo, .delegateExplore
    ]

    private struct SemanticIndexCacheKey: Equatable {
        let workspaceRootPath: String
        let fileTreeCount: Int
        let activeTabHash: Int
        let maxFiles: Int
    }

    private struct SemanticIndexCacheEntry {
        let key: SemanticIndexCacheKey
        let index: CodebaseSemanticIndex
    }

    private var runTask: Task<Void, Never>?
    private var activeRunID = UUID()
    private var activeBackgroundJobID: UUID? = nil
    private var approvalContinuation: CheckedContinuation<OnDeviceAgentApprovalChoice, Never>?
    private weak var activeRunner: CodeRunnerService?
    private weak var activeTheosService: TheosBuildService?
    private var activeAssistantMessageID: UUID?
    private weak var activeAIService: AIAgentService?
    private var semanticIndexCache: SemanticIndexCacheEntry?
    private var semanticIndexMutationEpoch: Int = 0
    private var semanticPrewarmTask: Task<Void, Never>? = nil
    private var turnWebCitations: [AIWebSearchResult] = []

    public init() {
        let defaults = UserDefaults.standard
        let rawLevel = defaults.object(forKey: Self.permissionLevelKey) as? Int
        self.permissionLevel = rawLevel.flatMap(AgentPermissionLevel.init(rawValue:)) ?? .askEveryAction
        let savedSteps = defaults.integer(forKey: Self.maxStepsKey)
        self.maxSteps = savedSteps >= 2 ? min(savedSteps, 32) : 12
        if defaults.object(forKey: Self.autoVerifyKey) != nil {
            self.autoVerifyAfterEdit = defaults.bool(forKey: Self.autoVerifyKey)
        } else {
            self.autoVerifyAfterEdit = true
        }
        self.autonomousFixLoopEnabled = defaults.bool(forKey: Self.autonomousFixLoopKey)
    }

    public func resolvePendingApproval(_ choice: OnDeviceAgentApprovalChoice) {
        let cont = approvalContinuation
        approvalContinuation = nil
        pendingApproval = nil
        cont?.resume(returning: choice)
    }

    public func resetSessionPermissions() {
        sessionAllowedTools.removeAll()
    }

    public func clearLog() {
        guard !isRunning else { return }
        steps.removeAll()
        assistantNarrative = ""
        liveThinkingText = ""
        liveStreamingText = ""
        currentToolSummary = ""
        liveTodoItems = []
        liveActivityLabel = ""
        lastRunModifiedFiles = []
        lastRunCheckpointIDs = []
        lastRunCheckpoint = nil
        activePlan = nil
        statusBanner = nil
        currentTurn = 0
        turnWebCitations = []
    }

    public func clearLastRunSummary() {
        lastRunModifiedFiles = []
        lastRunCheckpointIDs = []
        lastRunCheckpoint = nil
    }

    public func dismissRunCheckpoint() {
        lastRunCheckpoint = nil
    }

    /// Resumes an Agent run that paused at the turn budget with +8 additional turns.
    public func continueFromLastCheckpoint(
        extraTurns: Int = 8,
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?,
        intelligence: CodeIntelligenceService? = nil,
        theosService: TheosBuildService? = nil,
        lastConsoleOutput: String = "",
        diagnosticsSummary: String = ""
    ) {
        guard !isRunning, let checkpoint = lastRunCheckpoint else { return }
        lastRunCheckpoint = nil
        let continuationPrompt = checkpoint.buildContinuationPrompt(extraTurns: extraTurns)
        runUnifiedTurn(
            userPrompt: continuationPrompt,
            mode: checkpoint.mode,
            attachedImages: [],
            aiService: aiService,
            workspace: workspace,
            runner: runner,
            projectAgent: projectAgent,
            sshService: sshService,
            gitService: gitService,
            intelligence: intelligence,
            theosService: theosService,
            lastConsoleOutput: lastConsoleOutput,
            diagnosticsSummary: diagnosticsSummary,
            forceAutonomousFixLoop: checkpoint.forceAutonomousFixLoop,
            overrideMaxTurns: max(extraTurns, min(32, maxSteps))
        )
    }

    private static let prioritySourceExtensions: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "rs", "go",
        "c", "cc", "cpp", "h", "hpp", "m", "mm", "x", "xm",
        "java", "kt", "cs", "rb", "php", "astro", "vue", "svelte",
        "html", "css", "scss", "sql", "json", "yml", "yaml", "toml", "md", "sh"
    ]

    private static func prioritizedSemanticCandidates(
        from files: [URL],
        workspace: WorkspaceManager
    ) -> [SemanticCandidateFile] {
        var sourceTier: [SemanticCandidateFile] = []
        var otherTier: [SemanticCandidateFile] = []
        sourceTier.reserveCapacity(files.count)
        for fileURL in files {
            let rel = workspace.relativePath(for: fileURL)
            if AgentContextSecretGuard.isSensitivePath(rel) { continue }
            let lowRel = rel.lowercased()
            if lowRel.contains("/node_modules/")
                || lowRel.hasPrefix("node_modules/")
                || lowRel.contains("/.git/")
                || lowRel.contains("/dist/")
                || lowRel.contains("/build/")
                || lowRel.hasSuffix(".lock")
                || lowRel.hasSuffix("package-lock.json") {
                continue
            }
            let ext = fileURL.pathExtension.lowercased()
            let item = SemanticCandidateFile(rel: rel, url: fileURL)
            if prioritySourceExtensions.contains(ext) {
                sourceTier.append(item)
            } else {
                otherTier.append(item)
            }
        }
        return sourceTier + otherTier
    }

    private nonisolated static func readIndexableContent(
        url: URL,
        rel: String,
        openTabBuffer: String?
    ) -> String? {
        if let live = openTabBuffer {
            if live.utf8.count <= 96 * 1024 {
                return live
            }
            if live.utf8.count <= 512 * 1024 {
                let outline = AgentToolkitV3Core.extractFileOutline(content: live, fileExtension: url.pathExtension)
                if !outline.isEmpty {
                    return outline.prefix(120).map { "line \($0.startLine): \($0.signature)" }.joined(separator: "\n")
                }
            }
            return nil
        }
        if let normal = TextFileTransaction.readSnapshot(at: url, maxBytes: 96 * 1024) {
            return normal
        }
        // Large 96–512 KiB source file: index compact symbol outline so BM25 & find_symbol still discover it!
        if let large = TextFileTransaction.readSnapshot(at: url, maxBytes: 512 * 1024) {
            let outline = AgentToolkitV3Core.extractFileOutline(content: large, fileExtension: url.pathExtension)
            if !outline.isEmpty {
                return outline.prefix(120).map { "line \($0.startLine): \($0.signature)" }.joined(separator: "\n")
            }
        }
        return nil
    }

    /// Prewarms the BM25 semantic codebase index in a detached low-priority background task
    /// when a workspace opens so sending an AI prompt never stalls on disk indexing.
    public func prewarmSemanticIndex(workspace: WorkspaceManager) {
        let rootURL = workspace.rootURL
        let files = workspace.flattenFiles(in: workspace.fileTree)
        let maxFiles = 400
        let cacheKey = computeSemanticIndexCacheKey(
            workspace: workspace,
            fileTreeCount: files.count,
            maxFiles: maxFiles
        )
        if let cached = semanticIndexCache,
           cached.key.workspaceRootPath == cacheKey.workspaceRootPath,
           cached.key.fileTreeCount == cacheKey.fileTreeCount,
           cached.key.activeTabHash == cacheKey.activeTabHash,
           cached.key.maxFiles >= cacheKey.maxFiles {
            return
        }

        semanticPrewarmTask?.cancel()
        let startEpoch = semanticIndexMutationEpoch
        var openTabBuffers: [String: String] = [:]
        var skippedOpenTabPaths = Set<String>()
        for tab in workspace.openTabs {
            let canonPath = WorkspaceManager.canonicalPath(tab.fileURL)
            if tab.isReadOnlyLargeFile {
                skippedOpenTabPaths.insert(canonPath)
            } else {
                openTabBuffers[canonPath] = tab.content
            }
        }

        let candidates = Self.prioritizedSemanticCandidates(from: files, workspace: workspace)

        let buffersSnapshot = openTabBuffers
        let skippedSnapshot = skippedOpenTabPaths
        let candidatesSnapshot = candidates
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)

        semanticPrewarmTask = Task { @MainActor [weak self, weak workspace] in
            let builtIndex = await Task.detached(priority: .utility) { () -> CodebaseSemanticIndex in
                let idx = CodebaseSemanticIndex()
                var entries: [(path: String, content: String)] = []
                entries.reserveCapacity(min(candidatesSnapshot.count, maxFiles))
                for item in candidatesSnapshot {
                    if Task.isCancelled { break }
                    guard entries.count < maxFiles else { break }
                    if OnDeviceAgentService.hasSymlinkInRelativeChain(item.rel, under: rootURL) { continue }
                    let canonPath = WorkspaceManager.canonicalPath(item.url)
                    if skippedSnapshot.contains(canonPath) { continue }
                    guard let text = OnDeviceAgentService.readIndexableContent(
                        url: item.url,
                        rel: item.rel,
                        openTabBuffer: buffersSnapshot[canonPath]
                    ), !text.isEmpty else { continue }
                    entries.append((path: item.rel, content: text))
                }
                if !Task.isCancelled {
                    idx.index(files: entries)
                }
                return idx
            }.value

            guard let self, !Task.isCancelled else { return }
            if let workspace, WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon, self.semanticIndexMutationEpoch == startEpoch {
                self.semanticIndexCache = SemanticIndexCacheEntry(key: cacheKey, index: builtIndex)
            }
            self.semanticPrewarmTask = nil
        }
    }

    private func finalizeActiveStreamingMessage(interrupted: Bool) {
        guard let msgID = activeAssistantMessageID, let ai = activeAIService else {
            activeAssistantMessageID = nil
            activeAIService = nil
            return
        }
        let activeStreamID = ai.streamState.activeMessageID
        if activeStreamID == msgID {
            ai.streamState.flushNow()
        }
        let liveText = ai.streamState.streamingText
        let liveReasoning = ai.streamState.streamingReasoning
        let currentCitations = turnWebCitations
        ai.mutateMessage(msgID) { msg in
            if msg.isStreaming {
                if msg.id == activeStreamID {
                    if liveText.count > msg.text.count {
                        msg.text = liveText
                    }
                    if liveReasoning.count > (msg.thinkingText?.count ?? 0) {
                        msg.thinkingText = liveReasoning
                    }
                }
                if interrupted {
                    let trimmed = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        msg.text = "_(Đã dừng)_"
                    } else if !trimmed.hasSuffix("_(Đã dừng)_") {
                        msg.text += "\n\n_(Đã dừng)_"
                    }
                }
                if !currentCitations.isEmpty {
                    msg.webCitations = currentCitations
                }
                msg.isStreaming = false
            }
        }
        if ai.streamState.activeMessageID == msgID {
            ai.streamState.finish()
        }
        ai.bumpStreamRevision()
        ai.flushHistoryToDisk()
        activeAssistantMessageID = nil
        activeAIService = nil
    }

    public func stop() {
        activeRunID = UUID()
        if let jobID = activeBackgroundJobID {
            activeBackgroundJobID = nil
            AgentBackgroundCoordinator.shared.endJob(id: jobID)
        }
        if approvalContinuation != nil {
            resolvePendingApproval(.stopRun)
        }
        activeRunner?.stopLocalJavaScript()
        if activeTheosService?.isBuilding == true {
            activeTheosService?.cancelBuild()
        }
        runTask?.cancel()
        runTask = nil
        finalizeActiveStreamingMessage(interrupted: true)
        isRunning = false
        pendingApproval = nil
        liveThinkingText = ""
        liveStreamingText = ""
        currentToolSummary = ""
        liveActivityLabel = ""
        turnWebCitations = []
        statusBanner = L10n.tr("Đã dừng On-Device Agent.", "On-Device Agent stopped.")
    }

    public func clearLiveTodoItems() {
        guard !isRunning else { return }
        liveTodoItems = []
    }

    /// Backward-compatible entry point delegating to the Unified Agent v2 engine in `.agent` mode.
    public func startGoal(
        goal rawGoal: String,
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?
    ) {
        runUnifiedTurn(
            userPrompt: rawGoal,
            mode: .agent,
            attachedImages: [],
            aiService: aiService,
            workspace: workspace,
            runner: runner,
            projectAgent: projectAgent,
            sshService: sshService,
            gitService: gitService,
            intelligence: nil,
            theosService: nil,
            lastConsoleOutput: runner.consoleOutput,
            diagnosticsSummary: ""
        )
    }

    /// Unified Chat + Autonomous Agent v2 turn: streams live tokens, thinking blocks, inline tool steps,
    /// proposed edits, and execution plans directly into `aiService.messages`.
    public func runUnifiedTurn(
        userPrompt rawPrompt: String,
        mode: AgentChatMode,
        attachedImages: [AIAttachmentImage] = [],
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?,
        intelligence: CodeIntelligenceService? = nil,
        theosService: TheosBuildService? = nil,
        lastConsoleOutput: String = "",
        diagnosticsSummary: String = "",
        forceAutonomousFixLoop: Bool = false,
        overrideMaxTurns: Int? = nil
    ) {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!prompt.isEmpty || !attachedImages.isEmpty), !isRunning else { return }

        let userText = prompt.isEmpty
            ? L10n.tr("Hãy phân tích hình ảnh đính kèm và đề xuất chỉnh sửa.", "Analyze the attached image(s) and suggest edits.")
            : prompt

        let runID = UUID()
        steps.removeAll()
        assistantNarrative = ""
        liveThinkingText = ""
        liveStreamingText = ""
        currentToolSummary = ""
        liveTodoItems = []
        lastRunModifiedFiles = []
        lastRunCheckpointIDs = []
        lastRunCheckpoint = nil
        turnWebCitations = []
        if mode == .plan {
            activePlan = nil
        }
        currentTurn = 0

        let boundRoot = workspace.rootURL
        let canonicalRoot = WorkspaceManager.canonicalPath(boundRoot)
        let routeIntent: SmartModelRouter.RouteIntent = (mode == .ask) ? .fastLookupOrCompact : .deepCoding
        let resolvedInitialProfile = aiService.resolvedProfileForIntent(routeIntent) ?? aiService.activeProfile

        aiService.activateProject(canonicalRoot)
        aiService.ensureActiveSessionMatchesBoundary(for: resolvedInitialProfile)
        _ = aiService.ensureActiveSessionForUserMessage(for: resolvedInitialProfile, firstUserText: userText)
        aiService.appendMessage(AIChatMessage(
            role: .user,
            text: userText,
            attachedImages: attachedImages,
            modeRaw: mode.rawValue
        ))

        guard let initialProfile = resolvedInitialProfile else {
            let msg = L10n.tr(
                "Chưa có nhà cung cấp AI nào. Mở **Cấu hình AI** để thêm OpenAI, Claude, Gemini, DeepSeek, OpenRouter hoặc Ollama.",
                "No AI provider configured. Open **AI Settings** to add OpenAI, Claude, Gemini, DeepSeek, OpenRouter, or Ollama."
            )
            statusBanner = msg
            assistantNarrative = msg
            liveActivityLabel = ""
            aiService.appendMessage(AIChatMessage(role: .assistant, text: msg, modeRaw: mode.rawValue, isErrorReply: true))
            return
        }

        if initialProfile.format == .codexAccount {
            let msg = L10n.tr(
                "Hồ sơ **Codex (SSH)** hoạt động qua cầu nối riêng — hãy chuyển sang chế độ Ask hoặc dùng ChatGPT Account (Local) / API Key để chạy Agent v2 đa công cụ.",
                "The **Codex (SSH)** profile uses a separate bridge — switch to ChatGPT Account (Local) or an API profile for full multi-tool Agent v2."
            )
            statusBanner = msg
            assistantNarrative = msg
            liveActivityLabel = ""
            aiService.appendMessage(AIChatMessage(role: .assistant, text: msg, modeRaw: mode.rawValue, isErrorReply: true))
            return
        }

        // Step 0 (0ms, BEFORE any disk I/O): register background job, append streaming placeholder, and show instant status.
        activeRunID = runID
        activeRunner = runner
        activeTheosService = theosService
        AgentBackgroundCoordinator.shared.beginJob(id: runID, label: "AI Agent")
        activeBackgroundJobID = runID
        isRunning = true
        liveActivityLabel = L10n.tr("Đang chuẩn bị…", "Preparing…")
        statusBanner = L10n.tr("Đang kết nối…", "Connecting…")

        var placeholder = AIChatMessage(
            role: .assistant,
            text: "",
            isStreaming: true,
            modelLabel: initialProfile.resolvedModelID.isEmpty ? "AI" : initialProfile.resolvedModelID,
            modeRaw: mode.rawValue
        )
        placeholder.providerBrandID = initialProfile.chatBrand?.rawValue
        placeholder.providerLabel = initialProfile.name
        placeholder.workspacePath = canonicalRoot
        aiService.appendMessage(placeholder)
        let assistantMessageID = placeholder.id
        activeAssistantMessageID = assistantMessageID
        activeAIService = aiService
        aiService.streamState.begin(messageID: assistantMessageID)
        aiService.streamState.setStatus(L10n.tr("Đang kết nối…", "Connecting…"))

        runTask = Task { @MainActor [weak self] () -> Void in
            defer {
                AgentBackgroundCoordinator.shared.endJob(id: runID)
            }
            guard let self else { return }
            defer {
                if self.activeBackgroundJobID == runID {
                    self.activeBackgroundJobID = nil
                }
                if self.activeRunID == runID {
                    if self.approvalContinuation != nil {
                        self.resolvePendingApproval(.stopRun)
                    }
                    self.isRunning = false
                    self.pendingApproval = nil
                    self.liveThinkingText = ""
                    self.liveStreamingText = ""
                    self.currentToolSummary = ""
                    self.liveActivityLabel = ""
                    self.runTask = nil
                    self.activeRunner = nil
                    self.activeTheosService = nil
                }
            }
            await self.executeUnifiedLoop(
                runID: runID,
                initialProfile: initialProfile,
                assistantMessageID: assistantMessageID,
                userPrompt: userText,
                mode: mode,
                attachedImages: attachedImages,
                boundRoot: boundRoot,
                aiService: aiService,
                workspace: workspace,
                runner: runner,
                projectAgent: projectAgent,
                sshService: sshService,
                gitService: gitService,
                intelligence: intelligence,
                theosService: theosService,
                lastConsoleOutput: lastConsoleOutput.isEmpty ? runner.consoleOutput : lastConsoleOutput,
                diagnosticsSummary: diagnosticsSummary,
                forceAutonomousFixLoop: forceAutonomousFixLoop,
                overrideMaxTurns: overrideMaxTurns
            )
        }
    }

    // MARK: - Unified Streaming Multi-Turn Agent Loop

    private func executeUnifiedLoop(
        runID: UUID,
        initialProfile: AIProviderProfile,
        assistantMessageID: UUID,
        userPrompt: String,
        mode: AgentChatMode,
        attachedImages: [AIAttachmentImage],
        boundRoot: URL,
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?,
        intelligence: CodeIntelligenceService?,
        theosService: TheosBuildService?,
        lastConsoleOutput: String,
        diagnosticsSummary: String,
        forceAutonomousFixLoop: Bool = false,
        overrideMaxTurns: Int? = nil
    ) async {
        defer {
            if self.activeRunID == runID && self.activeAssistantMessageID == assistantMessageID {
                self.finalizeActiveStreamingMessage(interrupted: Task.isCancelled)
            }
        }

        let boundRootCanon = WorkspaceManager.canonicalPath(boundRoot)
        let workspaceChangedNotice = L10n.tr(
            "Dự án đã đổi — đã dừng Agent để bảo vệ dữ liệu.",
            "Workspace changed — Agent stopped safely."
        )
        await projectAgent.activate(boundRoot)
        guard self.activeRunID == runID, !Task.isCancelled else { return }
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
            abortForWorkspaceSwitch(
                assistantMessageID: assistantMessageID,
                in: aiService,
                visibleNarrative: "",
                notice: workspaceChangedNotice
            )
            return
        }

        let rawWorkspaceRuleDocs = WorkspaceRulesLoader.load(from: boundRoot, maxTotalChars: 4000)

        // Zero-stall semantic retrieval & Repo Map: use warm in-memory index (<2ms) if ready; otherwise prewarm in background without blocking Turn 1!
        let activeFileRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let safeActiveFileContent: String? = {
            guard let tab = workspace.activeTab,
                  !tab.isReadOnlyLargeFile,
                  let rel = activeFileRel,
                  !AgentContextSecretGuard.isSensitivePath(rel),
                  !Self.hasSymlinkInRelativeChain(rel, under: boundRoot) else {
                return nil
            }
            return tab.content
        }()
        let semanticContextBlock: String
        let repoMapBlock: String
        if let cached = semanticIndexCache,
           cached.key.workspaceRootPath == boundRootCanon {
            semanticContextBlock = Self.formatSemanticHits(cached.index.query(userPrompt, topK: 4), maxTotalChars: 5000)
            let focusSet: Set<String> = activeFileRel.map { [$0] } ?? []
            repoMapBlock = cached.index.generateRepoMap(maxChars: 3200, focusPaths: focusSet)
            let currentTreeCount = workspace.flattenFiles(in: workspace.fileTree).count
            let currentKey = computeSemanticIndexCacheKey(workspace: workspace, fileTreeCount: currentTreeCount, maxFiles: 400)
            if cached.key != currentKey {
                prewarmSemanticIndex(workspace: workspace)
            }
        } else {
            semanticContextBlock = ""
            repoMapBlock = ""
            prewarmSemanticIndex(workspace: workspace)
        }
        guard self.activeRunID == runID, !Task.isCancelled else { return }

        let resolvedSkillsBlock = aiService.resolveActiveSkills(in: userPrompt)
        let resolvedMentionsBlock = aiService.resolveMentionedFiles(
            in: userPrompt,
            activeFilePath: activeFileRel
        ) { rel in
            guard let target = self.resolveSafeFile(rel, workspace: workspace) else { return nil }
            return self.readLiveText(url: target.url, workspace: workspace, maxBytes: 256 * 1024)
        }

        let effectivePermission: AgentPermissionLevel = (mode == .agent) ? permissionLevel : .readOnly
        let isTheosProject = theosService?.isTheosWorkspace(boundRoot) ?? false
        let hasSQLFiles = workspaceHasSQLFiles(workspace)
        let liveTelemetry = Self.livePreviewTelemetryProvider?()
        let livePreviewRunning = liveTelemetry?.isRunning ?? false
        let hasMergeConflicts = workspaceHasOpenMergeConflicts(workspace)

        // Dynamic context-aware & schema-deduplicated tool selection (~1,500 tokens saved per turn).
        let builtInTools: [AgentToolKind] = AgentToolKind.allCases.filter { $0 != .mcpTool }
        let selectedToolNames = Set(AgentToolkitV3Core.selectDynamicToolNames(
            modeRaw: mode.rawValue,
            allToolNames: builtInTools.map(\.rawValue),
            sshConnected: sshService.isConnected,
            isTheosProject: isTheosProject,
            hasSQLFiles: hasSQLFiles,
            liveServerRunning: livePreviewRunning,
            hasMergeConflicts: hasMergeConflicts,
            compactDeduplicated: true
        ))
        let enabledTools: [AgentToolKind] = builtInTools.filter { selectedToolNames.contains($0.rawValue) }
        let enabledMCPTools: [MCPToolDescriptor] = (effectivePermission == .readOnly || mode == .ask)
            ? []
            : MCPClientService.shared.allEnabledTools

        let isAutonomousFixLoopActive = (mode == .agent) && (autonomousFixLoopEnabled || forceAutonomousFixLoop)
        let effectiveAutoVerify = autoVerifyAfterEdit || isAutonomousFixLoopActive
        let savedUserMemoryBlock = AIMemoryService.shared.memoryPromptContext(workspaceRoot: boundRoot)
        let filteredRuleDocs: [WorkspaceRuleDocument] = savedUserMemoryBlock.isEmpty ? rawWorkspaceRuleDocs : rawWorkspaceRuleDocs.compactMap { doc in
            let stripped = AIMemoryCore.stripManagedRulesBlock(doc.content)
            return stripped.isEmpty ? nil : WorkspaceRuleDocument(fileName: doc.fileName, content: stripped)
        }
        let workspaceRulesBlock = WorkspaceRulesLoader.mergedPromptBlock(from: filteredRuleDocs)

        // Keep `systemPrompt` 100% static across turns so Anthropic 3-breakpoint & OpenAI/Gemini prefix caches hit!
        let systemPrompt = buildUnifiedSystemPrompt(
            mode: mode,
            workspaceTree: workspace.workspaceSummaryTree(),
            activeFile: nil,
            permissionLevel: effectivePermission,
            sshConnected: sshService.isConnected,
            theosAvailable: isTheosProject,
            enabledTools: enabledTools,
            memoryContext: projectAgent.memory.context(maxCharacters: 3000),
            savedMemoryContext: savedUserMemoryBlock,
            workspaceRulesBlock: workspaceRulesBlock,
            customUserInstructions: aiService.customUserInstructions,
            semanticContextBlock: "",
            diagnosticsSummary: "",
            lastConsoleOutput: "",
            mcpTools: enabledMCPTools,
            autonomousFixLoopActive: isAutonomousFixLoopActive
        )

        let dynamicContextEnvelope = AgentPromptPartitioner.buildDynamicContextEnvelope(
            activeFilePath: activeFileRel,
            activeFileContent: safeActiveFileContent,
            resolvedSkills: resolvedSkillsBlock,
            resolvedMentions: resolvedMentionsBlock,
            repoMap: repoMapBlock,
            semanticHits: semanticContextBlock,
            diagnostics: diagnosticsSummary,
            consoleOutput: lastConsoleOutput
        )

        // Auto-compact long multi-turn threads before building history
        if aiService.currentContextUsage(systemPromptChars: systemPrompt.count).shouldAutoCompact {
            _ = aiService.compactActiveConversation(keepRecent: 6)
        }

        var turns = aiService.conversationHistoryTurns(maxTurns: 14)
        if turns.isEmpty {
            turns = [AIChatTurn(role: .user, text: userPrompt, attachments: attachedImages)]
        }
        if !dynamicContextEnvelope.isEmpty,
           let lastUserIdx = turns.lastIndex(where: { $0.role == .user }) {
            let lastUser = turns[lastUserIdx]
            turns[lastUserIdx] = AIChatTurn(
                role: .user,
                text: dynamicContextEnvelope + "\n\n" + lastUser.text,
                attachments: lastUser.attachments,
                toolCalls: lastUser.toolCalls,
                toolResults: lastUser.toolResults,
                reasoningBlocks: lastUser.reasoningBlocks
            )
        }

        let reasoningEffort = aiService.reasoningEffort
        let resolvedContextWindow = aiService.resolvedContextWindow(for: initialProfile)
        let allowedBuiltInToolNameList = enabledTools.map(\.rawValue)

        let effectiveMaxTurns: Int
        if let overrideMaxTurns, overrideMaxTurns >= 2 {
            effectiveMaxTurns = min(32, overrideMaxTurns)
        } else {
            switch mode {
            case .ask: effectiveMaxTurns = min(4, maxSteps)
            case .plan: effectiveMaxTurns = min(6, maxSteps)
            case .agent: effectiveMaxTurns = isAutonomousFixLoopActive ? max(maxSteps, 16) : maxSteps
            }
        }

        var executedTools = 0
        var shouldStopLoop = false
        var fullVisibleNarrative = ""
        var fullThinkingNarrative = ""
        var totalThinkingSec: Double = 0
        var editedPathsThisRun: Set<String> = []
        var selfHealCycles = 0
        var lastCheckpointID: UUID? = nil
        var lastResolvedTurnMetadata: (modelLabel: String, providerLabel: String, providerBrandID: String?)? = nil
        var doomDetector = AgentDoomLoopDetector()
        var fileVersionTracker = AgentFileVersionTracker()
        if let rel = activeFileRel, let body = safeActiveFileContent {
            fileVersionTracker.recordRead(path: rel, content: body)
        }

        func convertTurnsForGovernor(_ chatTurns: [AIChatTurn]) -> [AgentStructuredProtocolTurn] {
            chatTurns.map { t in
                AgentStructuredProtocolTurn(
                    role: t.role.rawValue,
                    text: t.text,
                    images: [],
                    toolCalls: t.toolCalls,
                    toolResults: t.toolResults,
                    reasoningBlocks: t.reasoningBlocks
                )
            }
        }

        func applyGovernorOptimization(forceCompact: Bool) -> Bool {
            let proto = convertTurnsForGovernor(turns)
            let opt = AgentLoopContextGovernor.evaluateAndOptimize(
                systemPrompt: systemPrompt,
                turns: proto,
                modelID: initialProfile.resolvedModelID,
                explicitWindowTokens: resolvedContextWindow,
                forceCompact: forceCompact
            )
            guard opt.didPruneToolOutputs || opt.didCompactHistory else { return false }
            // Preserve user image attachments on the final user turn when rebuilding
            let tailAttachments: [AIAttachmentImage] = turns.last(where: { $0.role == .user && !$0.attachments.isEmpty })?.attachments ?? []
            var rebuilt: [AIChatTurn] = opt.turns.map { pt in
                AIChatTurn(
                    role: pt.role == "assistant" ? .assistant : .user,
                    text: pt.text,
                    attachments: [],
                    toolCalls: pt.toolCalls,
                    toolResults: pt.toolResults,
                    reasoningBlocks: pt.reasoningBlocks
                )
            }
            if !tailAttachments.isEmpty,
               let lastPlainUser = rebuilt.lastIndex(where: { $0.role == .user && $0.toolResults.isEmpty }) {
                let target = rebuilt[lastPlainUser]
                rebuilt[lastPlainUser] = AIChatTurn(
                    role: .user,
                    text: target.text,
                    attachments: tailAttachments,
                    toolCalls: target.toolCalls,
                    toolResults: target.toolResults,
                    reasoningBlocks: target.reasoningBlocks
                )
            }
            turns = rebuilt
            return true
        }

        func syncApprovedPlanProgress(mutatedPaths: [String], markAllDone: Bool = false) {
            guard var plan = activePlan, plan.isApproved, !plan.steps.isEmpty else { return }
            var changed = false
            if markAllDone {
                for idx in plan.steps.indices where plan.steps[idx].status != .done {
                    plan.steps[idx].status = .done
                    changed = true
                }
            } else {
                if !mutatedPaths.isEmpty {
                    for idx in plan.steps.indices where plan.steps[idx].status != .done {
                        let haystack = (plan.steps[idx].title + " " + plan.steps[idx].detail).lowercased()
                        let hit = mutatedPaths.contains { rel in
                            let base = (rel as NSString).lastPathComponent.lowercased()
                            return haystack.contains(rel.lowercased()) || (!base.isEmpty && haystack.contains(base))
                        }
                        if hit {
                            plan.steps[idx].status = .done
                            changed = true
                        }
                    }
                }
                if !plan.steps.contains(where: { $0.status == .inProgress }),
                   let nextPending = plan.steps.firstIndex(where: { $0.status == .pending }) {
                    plan.steps[nextPending].status = .inProgress
                    changed = true
                }
            }
            guard changed else { return }
            activePlan = plan
            if let planMsgID = aiService.messages.last(where: { $0.executionPlan?.id == plan.id })?.id {
                aiService.mutateMessage(planMsgID) { $0.executionPlan = plan }
            }
        }

        if mode == .agent, activePlan?.isApproved == true {
            syncApprovedPlanProgress(mutatedPaths: [], markAllDone: false)
        }

        for turn in 1...effectiveMaxTurns {
            if Task.isCancelled || shouldStopLoop || self.activeRunID != runID { break }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                abortForWorkspaceSwitch(
                    assistantMessageID: assistantMessageID,
                    in: aiService,
                    visibleNarrative: fullVisibleNarrative,
                    notice: workspaceChangedNotice
                )
                return
            }

            // Mid-loop context budget governor (65% tool-result pruning / 85% safe paired compaction)
            if turn > 1 {
                _ = applyGovernorOptimization(forceCompact: false)
            }

            currentTurn = turn
            currentToolSummary = ""
            let turnLabel = L10n.tr("Lượt \(turn)/\(effectiveMaxTurns): Đang suy luận…", "Turn \(turn)/\(effectiveMaxTurns): Reasoning…")
            statusBanner = turnLabel
            liveActivityLabel = L10n.tr("Đang suy luận…", "Reasoning…")
            aiService.streamState.setStatus(L10n.tr("Đang suy luận…", "Reasoning…"))

            var streamOutcome = await streamSingleTurnWithFallback(
                runID: runID,
                primaryProfileID: initialProfile.id,
                systemPrompt: systemPrompt,
                history: turns,
                tools: enabledTools,
                mcpTools: enabledMCPTools,
                reasoningEffort: reasoningEffort,
                aiService: aiService,
                assistantMessageID: assistantMessageID,
                priorNarrative: fullVisibleNarrative,
                priorThinking: fullThinkingNarrative
            )

            // Automatic 1x recovery on HTTP 400/413/422 context-length overflow via forced mid-loop compaction
            if case .failure(let firstFail) = streamOutcome,
               !firstFail.isCancelled,
               AgentRetryPolicy.isContextLengthError(
                   statusCode: firstFail.primaryError.statusCode,
                   errorMessage: firstFail.primaryError.localizedDescription
               ),
               applyGovernorOptimization(forceCompact: true) {
                let compactMsg = L10n.tr("Ngữ cảnh đầy — đang nén tự động và thử lại…", "Context limit hit — auto-compacting and retrying…")
                statusBanner = compactMsg
                liveActivityLabel = compactMsg
                aiService.streamState.setStatus(compactMsg)
                streamOutcome = await streamSingleTurnWithFallback(
                    runID: runID,
                    primaryProfileID: initialProfile.id,
                    systemPrompt: systemPrompt,
                    history: turns,
                    tools: enabledTools,
                    mcpTools: enabledMCPTools,
                    reasoningEffort: reasoningEffort,
                    aiService: aiService,
                    assistantMessageID: assistantMessageID,
                    priorNarrative: fullVisibleNarrative,
                    priorThinking: fullThinkingNarrative
                )
            }

            guard self.activeRunID == runID else { return }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                abortForWorkspaceSwitch(
                    assistantMessageID: assistantMessageID,
                    in: aiService,
                    visibleNarrative: fullVisibleNarrative,
                    notice: workspaceChangedNotice
                )
                return
            }
            if Task.isCancelled {
                commitStoppedMessage(
                    assistantMessageID: assistantMessageID,
                    in: aiService,
                    visibleNarrative: fullVisibleNarrative,
                    thinkingNarrative: fullThinkingNarrative,
                    thinkingDurationSec: totalThinkingSec,
                    resolvedMetadata: lastResolvedTurnMetadata
                )
                return
            }

            switch streamOutcome {
            case .failure(let failure):
                if failure.isCancelled {
                    commitStoppedMessage(
                        assistantMessageID: assistantMessageID,
                        in: aiService,
                        visibleNarrative: fullVisibleNarrative,
                        thinkingNarrative: fullThinkingNarrative,
                        thinkingDurationSec: totalThinkingSec,
                        resolvedMetadata: lastResolvedTurnMetadata
                    )
                    return
                }
                let errText = failure.displayError.localizedDescription
                let primaryErrText = failure.primaryError.localizedDescription
                let statusHint = (failure.primaryError.statusCode == 429) ? " (HTTP 429 rate limit)" : ""
                statusBanner = errText
                if fullVisibleNarrative.isEmpty {
                    fullVisibleNarrative = errText
                } else {
                    fullVisibleNarrative += "\n\n**Error:** \(errText)"
                }
                assistantNarrative = fullVisibleNarrative
                let currentCitations = turnWebCitations
                aiService.mutateMessage(assistantMessageID) {
                    $0.text = fullVisibleNarrative
                    $0.thinkingText = fullThinkingNarrative.isEmpty ? nil : fullThinkingNarrative
                    $0.thinkingDurationSec = totalThinkingSec > 0 ? totalThinkingSec : nil
                    if !currentCitations.isEmpty { $0.webCitations = currentCitations }
                    $0.isErrorReply = true
                    $0.isStreaming = false
                }
                aiService.evaluateQuotaFallback(
                    errorText: primaryErrText + statusHint,
                    for: initialProfile,
                    excluding: failure.failedBackupIDs
                )
                if aiService.streamState.activeMessageID == assistantMessageID {
                    aiService.streamState.finish()
                }
                aiService.bumpStreamRevision()
                return

            case .success(let turnOutput):
                lastUsedModelLabel = "\(turnOutput.displayProviderLabel) • \(turnOutput.modelLabel)"
                lastResolvedTurnMetadata = (
                    modelLabel: turnOutput.modelLabel,
                    providerLabel: turnOutput.displayProviderLabel,
                    providerBrandID: turnOutput.providerBrandID
                )
                if !turnOutput.thinkingText.isEmpty {
                    if !fullThinkingNarrative.isEmpty { fullThinkingNarrative += "\n\n" }
                    fullThinkingNarrative += turnOutput.thinkingText
                    totalThinkingSec += turnOutput.thinkingDurationSec
                }

                // Record telemetry via AIAgentService and ensure MultiAgentOrchestratorService is synced
                let promptCharsText = systemPrompt + "\n" + turns.map(\.text).joined(separator: "\n")
                aiService.recordTokenTelemetry(
                    projectPath: boundRoot.path,
                    providerName: turnOutput.profileName,
                    modelID: turnOutput.modelLabel,
                    promptText: promptCharsText,
                    outputText: turnOutput.text.isEmpty ? turnOutput.thinkingText : turnOutput.text,
                    exactInputTokens: turnOutput.inputTokens,
                    exactOutputTokens: turnOutput.outputTokens,
                    profileID: turnOutput.profileID
                )
                MultiAgentOrchestratorService.shared.reloadUsageFromPersistence()

                // Combine native tool calls (built-in + mcp__*) & XML <agent_tool> fallback invocations cleanly
                let xmlParsed = OnDeviceAgentToolParser.extract(from: turnOutput.text)
                var plannedCalls: [PlannedToolCall] = []
                var parseErrorToolResults: [AgentToolResultPayload] = []
                var seenNativeCallIDs: Set<String> = []
                var seenSemanticKeys: Set<String> = []
                let hasNativeToolCalls = !turnOutput.toolCalls.isEmpty

                func dedupKey(for inv: AgentToolInvocation) -> String {
                    let canonicalArgs = inv.arguments.keys.sorted().map {
                        "\($0)=\(inv.arguments[$0] ?? "")"
                    }.joined(separator: "\u{1F}")
                    return "\(inv.tool.rawValue)\u{1E}\(canonicalArgs)\u{1E}\(inv.rawBody)"
                }

                func makeAuthoritativeMCPCall(callID: String, qualifiedName: String, argumentsJSON: String, isNativeCall: Bool) -> PlannedToolCall {
                    let desc = MCPClientService.shared.descriptor(forQualifiedName: qualifiedName)
                    let resolvedArgs: [String: String] = [
                        "qualified_name": qualifiedName,
                        "arguments_json": argumentsJSON.isEmpty ? "{}" : argumentsJSON,
                        "server_name": desc?.serverName ?? "",
                        "tool_name": desc?.name ?? qualifiedName,
                        "read_only_hint": (desc?.readOnlyHint == true) ? "true" : "false",
                        "destructive_hint": (desc?.destructiveHint ?? true) ? "true" : "false"
                    ]
                    let inv = AgentToolInvocation(tool: .mcpTool, arguments: resolvedArgs, rawBody: argumentsJSON)
                    return PlannedToolCall(callID: callID, invocation: inv, mcpDescriptor: desc, isNativeCall: isNativeCall)
                }

                func appendNativePlannedCall(_ planned: PlannedToolCall) {
                    let semanticKey = dedupKey(for: planned.invocation)
                    let trimmedID = planned.callID.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedID.isEmpty {
                        // Never collapse distinct native tool calls with distinct non-empty callIDs.
                        if seenNativeCallIDs.insert(trimmedID).inserted {
                            seenSemanticKeys.insert(semanticKey)
                            plannedCalls.append(planned)
                        }
                    } else if seenSemanticKeys.insert(semanticKey).inserted {
                        plannedCalls.append(planned)
                    }
                }

                for nativeCall in turnOutput.toolCalls {
                    let trimmedName = nativeCall.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedName.hasPrefix("mcp__") || MCPClientCore.parseQualifiedToolName(trimmedName) != nil {
                        let planned = makeAuthoritativeMCPCall(
                            callID: nativeCall.id,
                            qualifiedName: trimmedName,
                            argumentsJSON: nativeCall.argumentsJSON,
                            isNativeCall: true
                        )
                        appendNativePlannedCall(planned)
                    } else {
                        switch nativeCall.toParsedInvocation(allowedToolNames: allowedBuiltInToolNameList) {
                        case .valid(let inv):
                            if inv.tool == .mcpTool {
                                let rawQualified = (inv.arguments["qualified_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                let qName = rawQualified.isEmpty
                                    ? (inv.arguments["tool_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                    : rawQualified
                                let rawArgs = inv.arguments["arguments_json"] ?? nativeCall.argumentsJSON
                                let planned = makeAuthoritativeMCPCall(
                                    callID: nativeCall.id,
                                    qualifiedName: qName,
                                    argumentsJSON: rawArgs,
                                    isNativeCall: true
                                )
                                appendNativePlannedCall(planned)
                            } else {
                                appendNativePlannedCall(PlannedToolCall(callID: nativeCall.id, invocation: inv, mcpDescriptor: nil, isNativeCall: true))
                            }
                        case .unknownTool(let rawName, let suggestions):
                            let hint = suggestions.isEmpty
                                ? "Use one of the declared tools."
                                : "Did you mean: \(suggestions.joined(separator: ", "))?"
                            parseErrorToolResults.append(AgentToolResultPayload(
                                callID: nativeCall.id,
                                toolName: rawName.isEmpty ? "unknown" : rawName,
                                output: "Error: Unknown tool '\(rawName)'. \(hint)",
                                isError: true
                            ))
                        case .invalidJSON(let toolName, let detail):
                            parseErrorToolResults.append(AgentToolResultPayload(
                                callID: nativeCall.id,
                                toolName: toolName,
                                output: "Error: Could not parse JSON arguments for '\(toolName)': \(detail). Please re-issue with valid JSON.",
                                isError: true
                            ))
                        }
                    }
                }
                for xmlInv in xmlParsed.invocations {
                    let planned: PlannedToolCall
                    if xmlInv.tool == .mcpTool {
                        let rawQualified = (xmlInv.arguments["qualified_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let qName = rawQualified.isEmpty
                            ? (xmlInv.arguments["tool_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            : rawQualified
                        let rawArgs = xmlInv.arguments["arguments_json"] ?? xmlInv.rawBody
                        planned = makeAuthoritativeMCPCall(
                            callID: xmlInv.id.uuidString,
                            qualifiedName: qName,
                            argumentsJSON: rawArgs,
                            isNativeCall: false
                        )
                    } else {
                        planned = PlannedToolCall(callID: xmlInv.id.uuidString, invocation: xmlInv, mcpDescriptor: nil, isNativeCall: false)
                    }
                    let key = dedupKey(for: planned.invocation)
                    if seenSemanticKeys.insert(key).inserted {
                        plannedCalls.append(planned)
                    }
                }

                // Extract any <execution_plan> block
                let extractedPlan = (mode == .plan || xmlParsed.cleanedText.contains("<execution_plan"))
                    ? AgentPlanParser.extract(from: xmlParsed.cleanedText)
                    : nil
                let cleanedForDisplay = extractedPlan != nil
                    ? AgentPlanParser.stripPlanTags(from: xmlParsed.cleanedText)
                    : xmlParsed.cleanedText

                if let extractedPlan {
                    activePlan = extractedPlan
                }

                if !cleanedForDisplay.isEmpty {
                    if !fullVisibleNarrative.isEmpty { fullVisibleNarrative += "\n\n" }
                    fullVisibleNarrative += cleanedForDisplay
                    assistantNarrative = fullVisibleNarrative
                }

                // Build structured assistant turn transcript for next model turn (preserves native tool_calls & reasoning signatures!)
                if hasNativeToolCalls {
                    turns.append(AIChatTurn(
                        role: .assistant,
                        text: turnOutput.text,
                        toolCalls: turnOutput.toolCalls,
                        reasoningBlocks: turnOutput.reasoningBlocks
                    ))
                } else {
                    turns.append(AIChatTurn(
                        role: .assistant,
                        text: turnOutput.text,
                        reasoningBlocks: turnOutput.reasoningBlocks
                    ))
                }

                // Update live message state
                let currentTextSnapshot = fullVisibleNarrative
                let currentThinkingSnapshot = fullThinkingNarrative
                let currentDurationSnapshot = totalThinkingSec
                let liveCitationsSnapshot = turnWebCitations
                aiService.mutateMessage(assistantMessageID) {
                    $0.modelLabel = turnOutput.modelLabel
                    $0.providerLabel = turnOutput.displayProviderLabel
                    $0.providerBrandID = turnOutput.providerBrandID
                    $0.text = currentTextSnapshot
                    $0.thinkingText = currentThinkingSnapshot.isEmpty ? nil : currentThinkingSnapshot
                    $0.thinkingDurationSec = currentDurationSnapshot > 0 ? currentDurationSnapshot : nil
                    if !liveCitationsSnapshot.isEmpty { $0.webCitations = liveCitationsSnapshot }
                    if let extractedPlan { $0.executionPlan = extractedPlan }
                    if let lastCheckpointID { $0.recordCheckpoint(lastCheckpointID) }
                }
                aiService.streamState.setBuffered(text: currentTextSnapshot, reasoning: currentThinkingSnapshot)
                aiService.streamState.flushNow()
                aiService.bumpStreamRevision()

                // If the model emitted only invalid/unknown native tool calls, feed structured errors back immediately!
                if plannedCalls.isEmpty && !parseErrorToolResults.isEmpty {
                    turns.append(AIChatTurn(
                        role: .user,
                        text: "Fix the tool name or JSON arguments and retry, or answer directly without tool calls.",
                        toolResults: parseErrorToolResults
                    ))
                    continue
                }

                // If the model emitted no tool calls: run optional autonomous post-edit verification before finishing
                if plannedCalls.isEmpty {
                    let maxSelfHealCycles = isAutonomousFixLoopActive ? max(4, effectiveMaxTurns - 2) : 2
                    if mode == .agent && effectiveAutoVerify && !editedPathsThisRun.isEmpty && selfHealCycles < maxSelfHealCycles && turn < effectiveMaxTurns {
                        let verifyErrors = runPostEditVerification(
                            editedPaths: Array(editedPathsThisRun).sorted(),
                            workspace: workspace,
                            includeRuntimeSignals: isAutonomousFixLoopActive
                        )
                        editedPathsThisRun.removeAll()
                        if !verifyErrors.isEmpty {
                            selfHealCycles += 1
                            let verifyStepID = UUID()
                            let summary = L10n.tr("Tự kiểm tra lỗi (\(verifyErrors.count) lỗi)", "Auto-verify (\(verifyErrors.count) error(s))")
                            let detailText = verifyErrors.joined(separator: "\n")
                            steps.append(OnDeviceAgentStep(
                                id: verifyStepID,
                                stepIndex: steps.count + 1,
                                tool: .getDiagnostics,
                                summary: summary,
                                status: .failed,
                                detail: detailText
                            ))
                            syncInlineToolSteps(to: assistantMessageID, in: aiService)
                            turns.append(AIChatTurn(
                                role: .user,
                                text: """
                                <auto_verify_diagnostics cycle="\(selfHealCycles)">
                                Automatic post-edit syntax/lint/runtime verification found error(s) in files you modified:
                                \(detailText)
                                </auto_verify_diagnostics>

                                Please inspect and fix these errors cleanly, then re-verify.
                                """
                            ))
                            continue
                        }
                    }

                    if mode == .agent && activePlan?.isApproved == true {
                        syncApprovedPlanProgress(mutatedPaths: [], markAllDone: true)
                    }
                    lastRunCheckpoint = nil

                    // Extract any <file_edit> / <file_patch> proposals left in prose
                    let (finalProse, parsedEdits) = AIAgentService.extractFileEdits(from: fullVisibleNarrative) { rel in
                        guard let target = self.resolveSafeFile(rel, workspace: workspace) else { return nil }
                        return self.readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024)
                    }
                    let scopedEdits = parsedEdits.map { item -> AgentProposedEdit in
                        var copy = item
                        copy.workspacePath = WorkspaceManager.canonicalPath(boundRoot)
                        copy.checkpointID = nil
                        return copy
                    }
                    let testProposal = AgentTestProposal.extract(from: finalProse)
                    let finalDisplay = testProposal.text.isEmpty
                        ? (activePlan != nil
                            ? L10n.tr("Đã lập kế hoạch bên dưới — bấm duyệt để chạy.", "Execution plan ready below — approve to execute.")
                            : (scopedEdits.isEmpty ? L10n.tr("Đã hoàn tất.", "Completed.") : L10n.tr("(Xem đề xuất bên dưới)", "(Review proposals below)")))
                        : testProposal.text

                    let finalCitations = turnWebCitations
                    aiService.mutateMessage(assistantMessageID) {
                        $0.modelLabel = turnOutput.modelLabel
                        $0.providerLabel = turnOutput.displayProviderLabel
                        $0.providerBrandID = turnOutput.providerBrandID
                        $0.text = finalDisplay
                        $0.proposedEdits = scopedEdits
                        $0.proposedTestCommand = testProposal.command
                        $0.thinkingText = fullThinkingNarrative.isEmpty ? nil : fullThinkingNarrative
                        $0.thinkingDurationSec = totalThinkingSec > 0 ? totalThinkingSec : nil
                        $0.webCitations = finalCitations
                        if let lastCheckpointID { $0.recordCheckpoint(lastCheckpointID) }
                        $0.isStreaming = false
                    }
                    if aiService.streamState.activeMessageID == assistantMessageID {
                        aiService.streamState.finish()
                    }
                    aiService.bumpStreamRevision()

                    statusBanner = L10n.tr(
                        "Hoàn tất sau \(turn) lượt (\(executedTools) công cụ) • \(turnOutput.modelLabel)",
                        "Completed in \(turn) turn(s) (\(executedTools) tool calls) • \(turnOutput.modelLabel)"
                    )
                    liveActivityLabel = ""
                    AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                        title: L10n.tr("AI Agent đã hoàn tất", "AI Agent Completed"),
                        body: L10n.tr(
                            "Hoàn tất sau \(turn) lượt (\(executedTools) công cụ) • \(String(finalDisplay.prefix(100)))",
                            "Completed in \(turn) turn(s) (\(executedTools) tool calls) • \(String(finalDisplay.prefix(100)))"
                        )
                    )
                    AgentBackgroundCoordinator.shared.triggerSuccessHaptic()
                    await projectAgent.record("On-Device Agent", "[\(mode.shortLabel)] \(String(userPrompt.prefix(80))) — \(executedTools) tools", project: boundRoot)
                    return
                }

                // Execute up to 12 tool invocations per turn using wave-partitioned parallelism:
                // contiguous runs of 2+ read-only tools execute concurrently (up to 6 tasks), while mutating tools execute serially at barriers!
                let maxBatchCalls = 12
                let batch = Array(plannedCalls.prefix(maxBatchCalls))
                let deferredCalls = plannedCalls.count > maxBatchCalls ? Array(plannedCalls.dropFirst(maxBatchCalls)) : []

                var nativeToolResults: [AgentToolResultPayload] = parseErrorToolResults
                var xmlToolFeedbackBlocks: [String] = []
                var doomNudges: [String] = []

                let turnLiveTelemetry = Self.livePreviewTelemetryProvider?()
                let activeLiveServerPort = (turnLiveTelemetry?.isRunning == true) ? turnLiveTelemetry?.port : nil

                // Partition batch into contiguous waves of parallel-read vs serial items
                enum BatchWave {
                    case parallelRead([PlannedToolCall])
                    case serial(PlannedToolCall)
                }
                var waves: [BatchWave] = []
                var pendingReadWave: [PlannedToolCall] = []
                func flushReadWave() {
                    if pendingReadWave.count >= 2 {
                        waves.append(.parallelRead(pendingReadWave))
                    } else if let single = pendingReadWave.first {
                        waves.append(.serial(single))
                    }
                    pendingReadWave.removeAll(keepingCapacity: true)
                }
                for planned in batch {
                    if isParallelReadOnlyEligible(
                        planned,
                        effectivePermission: effectivePermission,
                        activeLiveServerPort: activeLiveServerPort
                    ) {
                        pendingReadWave.append(planned)
                    } else {
                        flushReadWave()
                        waves.append(.serial(planned))
                    }
                }
                flushReadWave()

                func recordToolResult(planned: PlannedToolCall, ok: Bool, statusTag: String, rawOutput: String) {
                    let inv = planned.invocation
                    let toolLabel = inv.tool == .mcpTool ? (inv.arguments["qualified_name"] ?? inv.tool.rawValue) : inv.tool.rawValue
                    let clipped = AgentToolOutputClipper.clip(rawOutput, tool: inv.tool, maxChars: 8000)
                    if planned.isNativeCall {
                        nativeToolResults.append(AgentToolResultPayload(
                            callID: planned.callID,
                            toolName: toolLabel,
                            output: clipped,
                            isError: !ok
                        ))
                    } else {
                        xmlToolFeedbackBlocks.append("<tool_result id=\"\(planned.callID)\" tool=\"\(toolLabel)\" status=\"\(statusTag)\">\n\(clipped)\n</tool_result>")
                    }
                }

                func updateSemanticIndexIncrementally(for mutatedPaths: [String]) {
                    guard let cached = semanticIndexCache,
                          cached.key.workspaceRootPath == boundRootCanon else {
                        semanticIndexMutationEpoch &+= 1
                        semanticIndexCache = nil
                        return
                    }
                    semanticIndexMutationEpoch &+= 1
                    for rel in mutatedPaths {
                        if let target = resolveSafeFile(rel, workspace: workspace),
                           let updatedText = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) {
                            fileVersionTracker.recordWrite(path: target.rel, content: updatedText)
                            if let indexable = Self.readIndexableContent(url: target.url, rel: target.rel, openTabBuffer: updatedText) {
                                cached.index.upsertDocument(path: target.rel, content: indexable)
                            } else {
                                cached.index.removeDocument(path: target.rel)
                            }
                        } else {
                            cached.index.removeDocument(path: rel)
                        }
                    }
                    let newTreeCount = workspace.flattenFiles(in: workspace.fileTree).count
                    let updatedKey = computeSemanticIndexCacheKey(
                        workspace: workspace,
                        fileTreeCount: newTreeCount,
                        maxFiles: cached.key.maxFiles
                    )
                    semanticIndexCache = SemanticIndexCacheEntry(key: updatedKey, index: cached.index)
                }

                for wave in waves {
                    if Task.isCancelled || shouldStopLoop || self.activeRunID != runID { break }
                    switch wave {
                    case .parallelRead(let readBatch):
                        var stepIDByIndex: [Int: UUID] = [:]
                        var deniedByIndex: [Int: String] = [:]
                        var runnableItems: [(index: Int, planned: PlannedToolCall)] = []

                        for (idx, planned) in readBatch.enumerated() {
                            let inv = planned.invocation
                            let decision = OnDeviceAgentPolicyEvaluator.evaluate(
                                invocation: inv,
                                level: effectivePermission,
                                sessionAllowedTools: sessionAllowedTools,
                                mcpReadOnlyHint: inv.tool == .mcpTool ? (planned.mcpDescriptor?.readOnlyHint ?? false) : nil,
                                mcpDestructiveHint: inv.tool == .mcpTool ? (planned.mcpDescriptor?.destructiveHint ?? true) : false,
                                allowedLiveServerPort: activeLiveServerPort
                            )
                            let stepID = UUID()
                            stepIDByIndex[idx] = stepID
                            switch decision {
                            case .allow:
                                steps.append(OnDeviceAgentStep(
                                    id: stepID,
                                    stepIndex: steps.count + 1,
                                    tool: inv.tool,
                                    summary: inv.targetSummary,
                                    status: .running,
                                    detail: ""
                                ))
                                runnableItems.append((idx, planned))
                            case .deny(let reason), .requireApproval(let reason):
                                steps.append(OnDeviceAgentStep(
                                    id: stepID,
                                    stepIndex: steps.count + 1,
                                    tool: inv.tool,
                                    summary: inv.targetSummary,
                                    status: .denied,
                                    detail: reason
                                ))
                                deniedByIndex[idx] = reason
                            }
                        }
                        syncInlineToolSteps(to: assistantMessageID, in: aiService)

                        if !runnableItems.isEmpty {
                            currentToolSummary = L10n.tr(
                                "Chạy song song \(runnableItems.count) công cụ đọc",
                                "Running \(runnableItems.count) read tools in parallel"
                            )
                            statusBanner = currentToolSummary
                            liveActivityLabel = L10n.tr(
                                "Đang đọc \(runnableItems.count) nguồn song song…",
                                "Reading \(runnableItems.count) sources…"
                            )
                            aiService.streamState.setStatus(liveActivityLabel)
                        }

                        let maxConcurrency = 6
                        var resultsByIndex: [Int: (ok: Bool, output: String, durationMs: Int)] = [:]
                        await withTaskGroup(of: (index: Int, ok: Bool, output: String, durationMs: Int).self) { group in
                            var nextSlot = 0
                            var inFlight = 0

                            func enqueueNext() {
                                while nextSlot < runnableItems.count && inFlight < maxConcurrency {
                                    let item = runnableItems[nextSlot]
                                    nextSlot += 1
                                    inFlight += 1
                                    group.addTask { @MainActor [weak self] in
                                        guard let self,
                                              self.activeRunID == runID,
                                              !Task.isCancelled,
                                              WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                                            return (item.index, false, "Cancelled", 0)
                                        }
                                        let t0 = Date()
                                        let exec = await self.runTool(
                                            item.planned.invocation,
                                            runID: runID,
                                            workspace: workspace,
                                            runner: runner,
                                            projectAgent: projectAgent,
                                            sshService: sshService,
                                            gitService: gitService,
                                            intelligence: intelligence,
                                            theosService: theosService,
                                            lastConsoleOutput: lastConsoleOutput,
                                            diagnosticsSummary: diagnosticsSummary,
                                            aiService: aiService
                                        )
                                        let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
                                        return (item.index, exec.ok, exec.output, elapsed)
                                    }
                                }
                            }

                            enqueueNext()
                            while let completed = await group.next() {
                                inFlight -= 1
                                resultsByIndex[completed.index] = (completed.ok, completed.output, completed.durationMs)
                                if let stepID = stepIDByIndex[completed.index] {
                                    updateStep(stepID) {
                                        $0.status = completed.ok ? .succeeded : .failed
                                        $0.detail = String(completed.output.prefix(2000))
                                        $0.durationMs = completed.durationMs
                                    }
                                }
                                if !Task.isCancelled && self.activeRunID == runID && WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon {
                                    enqueueNext()
                                }
                            }
                        }

                        guard self.activeRunID == runID else { return }
                        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                            abortForWorkspaceSwitch(
                                assistantMessageID: assistantMessageID,
                                in: aiService,
                                visibleNarrative: fullVisibleNarrative,
                                notice: workspaceChangedNotice
                            )
                            return
                        }
                        executedTools += resultsByIndex.count
                        syncInlineToolSteps(to: assistantMessageID, in: aiService)

                        for (idx, planned) in readBatch.enumerated() {
                            if let deniedReason = deniedByIndex[idx] {
                                recordToolResult(planned: planned, ok: false, statusTag: "denied", rawOutput: deniedReason)
                            } else if let res = resultsByIndex[idx] {
                                if res.ok && planned.invocation.tool == .readFile,
                                   let rawPath = planned.invocation.arguments["path"],
                                   let target = resolveSafeFile(rawPath, workspace: workspace),
                                   let body = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) {
                                    fileVersionTracker.recordRead(path: target.rel, content: body)
                                }
                                recordToolResult(planned: planned, ok: res.ok, statusTag: res.ok ? "ok" : "error", rawOutput: res.output)
                                switch doomDetector.recordToolOutcome(
                                    tool: planned.invocation.tool,
                                    canonicalKey: dedupKey(for: planned.invocation),
                                    succeeded: res.ok
                                ) {
                                case .ok: break
                                case .nudge(let msg): doomNudges.append(msg)
                                case .stop(let msg):
                                    doomNudges.append(msg)
                                    shouldStopLoop = true
                                }
                            }
                        }

                    case .serial(let planned):
                        let invocation = planned.invocation
                        if Task.isCancelled || shouldStopLoop || self.activeRunID != runID { break }
                        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                            abortForWorkspaceSwitch(
                                assistantMessageID: assistantMessageID,
                                in: aiService,
                                visibleNarrative: fullVisibleNarrative,
                                notice: workspaceChangedNotice
                            )
                            return
                        }

                        let toolLabel = invocation.tool == .mcpTool
                            ? (invocation.arguments["qualified_name"] ?? invocation.tool.rawValue)
                            : invocation.tool.rawValue
                        let decision = OnDeviceAgentPolicyEvaluator.evaluate(
                            invocation: invocation,
                            level: effectivePermission,
                            sessionAllowedTools: sessionAllowedTools,
                            mcpReadOnlyHint: invocation.tool == .mcpTool ? (planned.mcpDescriptor?.readOnlyHint ?? false) : nil,
                            mcpDestructiveHint: invocation.tool == .mcpTool ? (planned.mcpDescriptor?.destructiveHint ?? true) : false,
                            allowedLiveServerPort: activeLiveServerPort
                        )
                        let stepNumber = steps.count + 1
                        let stepID = UUID()

                        switch decision {
                        case .deny(let reason):
                            steps.append(OnDeviceAgentStep(
                                id: stepID,
                                stepIndex: stepNumber,
                                tool: invocation.tool,
                                summary: invocation.targetSummary,
                                status: .denied,
                                detail: reason
                            ))
                            syncInlineToolSteps(to: assistantMessageID, in: aiService)
                            recordToolResult(planned: planned, ok: false, statusTag: "denied", rawOutput: reason)
                            continue

                        case .requireApproval(let reason):
                            steps.append(OnDeviceAgentStep(
                                id: stepID,
                                stepIndex: stepNumber,
                                tool: invocation.tool,
                                summary: invocation.targetSummary,
                                status: .awaitingApproval,
                                detail: reason
                            ))
                            syncInlineToolSteps(to: assistantMessageID, in: aiService)
                            currentToolSummary = "\(toolLabel): \(invocation.targetSummary)"
                            statusBanner = L10n.tr(
                                "Chờ bạn duyệt: \(toolLabel) (\(invocation.targetSummary))",
                                "Awaiting approval: \(toolLabel) (\(invocation.targetSummary))"
                            )
                            liveActivityLabel = L10n.tr(
                                "Chờ duyệt: \(invocation.tool.localizedName(isVietnamese: true))",
                                "Approval needed: \(invocation.tool.displayName)"
                            )
                            aiService.streamState.setStatus(liveActivityLabel)
                            let choice = await requestApproval(runID: runID, invocation: invocation, reason: reason)
                            guard self.activeRunID == runID else { return }
                            guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                                abortForWorkspaceSwitch(
                                    assistantMessageID: assistantMessageID,
                                    in: aiService,
                                    visibleNarrative: fullVisibleNarrative,
                                    notice: workspaceChangedNotice
                                )
                                return
                            }
                            switch choice {
                            case .approveOnce:
                                break
                            case .allowToolForSession:
                                sessionAllowedTools.insert(invocation.tool)
                            case .deny:
                                updateStep(stepID) {
                                    $0.status = .denied
                                    $0.detail = L10n.tr("Người dùng đã từ chối thao tác này.", "User denied this action.")
                                }
                                syncInlineToolSteps(to: assistantMessageID, in: aiService)
                                recordToolResult(planned: planned, ok: false, statusTag: "denied", rawOutput: "User denied execution.")
                                continue
                            case .stopRun:
                                updateStep(stepID) {
                                    $0.status = .denied
                                    $0.detail = L10n.tr("Đã dừng bởi người dùng.", "Stopped by user.")
                                }
                                syncInlineToolSteps(to: assistantMessageID, in: aiService)
                                shouldStopLoop = true
                                break
                            }

                        case .allow:
                            steps.append(OnDeviceAgentStep(
                                id: stepID,
                                stepIndex: stepNumber,
                                tool: invocation.tool,
                                summary: invocation.targetSummary,
                                status: .running,
                                detail: ""
                            ))
                            syncInlineToolSteps(to: assistantMessageID, in: aiService)
                        }

                        if shouldStopLoop || Task.isCancelled || self.activeRunID != runID { break }
                        updateStep(stepID) { $0.status = .running }
                        syncInlineToolSteps(to: assistantMessageID, in: aiService)
                        currentToolSummary = "\(toolLabel): \(invocation.targetSummary)"
                        statusBanner = L10n.tr(
                            "Đang chạy \(toolLabel): \(invocation.targetSummary)",
                            "Running \(toolLabel): \(invocation.targetSummary)"
                        )
                        let shortAct = activityLabel(for: invocation)
                        liveActivityLabel = shortAct
                        aiService.streamState.setStatus(shortAct)

                        // Check file freshness before single-file mutations
                        var staleWarning: String? = nil
                        if invocation.tool == .patchFile || invocation.tool == .applyUnifiedDiff || invocation.tool == .writeFile,
                           let rawPath = invocation.arguments["path"],
                           let target = resolveSafeFile(rawPath, workspace: workspace),
                           let currentBody = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) {
                            staleWarning = fileVersionTracker.staleWarningBeforeEdit(path: target.rel, currentContent: currentBody)
                        }

                        let t0 = Date()
                        let exec = await runTool(
                            invocation,
                            runID: runID,
                            workspace: workspace,
                            runner: runner,
                            projectAgent: projectAgent,
                            sshService: sshService,
                            gitService: gitService,
                            intelligence: intelligence,
                            theosService: theosService,
                            lastConsoleOutput: lastConsoleOutput,
                            diagnosticsSummary: diagnosticsSummary,
                            aiService: aiService
                        )
                        guard self.activeRunID == runID else { return }
                        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
                            abortForWorkspaceSwitch(
                                assistantMessageID: assistantMessageID,
                                in: aiService,
                                visibleNarrative: fullVisibleNarrative,
                                notice: workspaceChangedNotice
                            )
                            return
                        }
                        let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)
                        executedTools += 1

                        if exec.ok && invocation.tool == .readFile,
                           let rawPath = invocation.arguments["path"],
                           let target = resolveSafeFile(rawPath, workspace: workspace),
                           let body = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) {
                            fileVersionTracker.recordRead(path: target.rel, content: body)
                        }

                        if exec.ok && !exec.mutatedPaths.isEmpty {
                            editedPathsThisRun.formUnion(exec.mutatedPaths)
                            for path in exec.mutatedPaths where !lastRunModifiedFiles.contains(path) {
                                lastRunModifiedFiles.append(path)
                            }
                            updateSemanticIndexIncrementally(for: exec.mutatedPaths)
                            syncApprovedPlanProgress(mutatedPaths: exec.mutatedPaths, markAllDone: false)
                            if let latestCP = projectAgent.checkpoints.first?.id {
                                lastCheckpointID = latestCP
                                if !lastRunCheckpointIDs.contains(latestCP) {
                                    lastRunCheckpointIDs.insert(latestCP, at: 0)
                                }
                                aiService.mutateMessage(assistantMessageID) {
                                    $0.recordCheckpoint(latestCP)
                                }
                            }
                        }

                        updateStep(stepID) {
                            $0.status = exec.ok ? .succeeded : .failed
                            $0.detail = String(exec.output.prefix(2000))
                            $0.durationMs = elapsedMs
                        }
                        syncInlineToolSteps(to: assistantMessageID, in: aiService)
                        let outputWithFreshness = staleWarning.map { "\(exec.output)\n\n\($0)" } ?? exec.output
                        recordToolResult(planned: planned, ok: exec.ok, statusTag: exec.ok ? "ok" : "error", rawOutput: outputWithFreshness)

                        switch doomDetector.recordToolOutcome(
                            tool: invocation.tool,
                            canonicalKey: dedupKey(for: invocation),
                            succeeded: exec.ok
                        ) {
                        case .ok: break
                        case .nudge(let msg): doomNudges.append(msg)
                        case .stop(let msg):
                            doomNudges.append(msg)
                            shouldStopLoop = true
                        }
                    }
                }

                // Always emit matching deferred responses for any native tool calls beyond the 12-call cap
                // so OpenAI/Anthropic/Gemini never reject an unmatched tool_call_id!
                for deferred in deferredCalls {
                    recordToolResult(
                        planned: deferred,
                        ok: false,
                        statusTag: "deferred",
                        rawOutput: "Deferred: per-turn tool limit (\(maxBatchCalls)) reached. Re-issue this tool call on the next turn if still needed."
                    )
                }

                if shouldStopLoop || Task.isCancelled || self.activeRunID != runID { break }

                var trailingParts: [String] = []
                if !xmlToolFeedbackBlocks.isEmpty {
                    trailingParts.append(xmlToolFeedbackBlocks.joined(separator: "\n\n"))
                }
                if !doomNudges.isEmpty {
                    trailingParts.append("[Guardrail notice]\n" + doomNudges.joined(separator: "\n"))
                }
                if hasNativeToolCalls {
                    turns.append(AIChatTurn(
                        role: .user,
                        text: trailingParts.joined(separator: "\n\n"),
                        toolResults: nativeToolResults
                    ))
                } else {
                    trailingParts.append("Continue toward the user's goal. Call more tools if needed, or provide a concise final summary with no tool calls when complete.")
                    turns.append(AIChatTurn(
                        role: .user,
                        text: trailingParts.joined(separator: "\n\n")
                    ))
                }
            }
        }

        guard self.activeRunID == runID else { return }
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == boundRootCanon else {
            abortForWorkspaceSwitch(
                assistantMessageID: assistantMessageID,
                in: aiService,
                visibleNarrative: fullVisibleNarrative,
                notice: workspaceChangedNotice
            )
            return
        }
        if Task.isCancelled || shouldStopLoop {
            commitStoppedMessage(
                assistantMessageID: assistantMessageID,
                in: aiService,
                visibleNarrative: fullVisibleNarrative,
                thinkingNarrative: fullThinkingNarrative,
                thinkingDurationSec: totalThinkingSec,
                resolvedMetadata: lastResolvedTurnMetadata
            )
        } else {
            let remainingTodos = liveTodoItems
                .filter { $0.status != .done }
                .map(\.title)
            lastRunCheckpoint = AgentRunCheckpointSummary(
                originalGoal: userPrompt,
                mode: mode,
                turnsCompleted: effectiveMaxTurns,
                toolCallsCompleted: executedTools,
                modifiedFiles: lastRunModifiedFiles,
                remainingTodos: remainingTodos,
                lastNarrativeExcerpt: String(fullVisibleNarrative.suffix(500)),
                forceAutonomousFixLoop: forceAutonomousFixLoop
            )
            let budgetBanner = L10n.tr(
                "Đạt giới hạn \(effectiveMaxTurns) lượt (\(executedTools) công cụ). Bấm \"Tiếp tục (+8 lượt)\" bên dưới để chạy tiếp.",
                "Reached \(effectiveMaxTurns)-turn budget (\(executedTools) tool calls). Tap \"Continue (+8 turns)\" below to resume."
            )
            statusBanner = budgetBanner
            let resolvedMeta = lastResolvedTurnMetadata
            let finalCitations = turnWebCitations
            aiService.mutateMessage(assistantMessageID) {
                if let meta = resolvedMeta {
                    $0.modelLabel = meta.modelLabel
                    $0.providerLabel = meta.providerLabel
                    $0.providerBrandID = meta.providerBrandID
                }
                $0.text = fullVisibleNarrative.isEmpty ? budgetBanner : fullVisibleNarrative + "\n\n_\(budgetBanner)_"
                $0.thinkingText = fullThinkingNarrative.isEmpty ? nil : fullThinkingNarrative
                $0.thinkingDurationSec = totalThinkingSec > 0 ? totalThinkingSec : nil
                if !finalCitations.isEmpty { $0.webCitations = finalCitations }
                $0.isStreaming = false
            }
            if aiService.streamState.activeMessageID == assistantMessageID {
                aiService.streamState.finish()
            }
            aiService.bumpStreamRevision()
            liveActivityLabel = ""
            AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                title: L10n.tr("AI Agent tạm dừng theo giới hạn lượt", "AI Agent Reached Turn Budget"),
                body: budgetBanner
            )
            AgentBackgroundCoordinator.shared.triggerSuccessHaptic()
        }
    }

    private func abortForWorkspaceSwitch(
        assistantMessageID: UUID,
        in aiService: AIAgentService,
        visibleNarrative: String,
        notice: String
    ) {
        let cancelDetail = L10n.tr("Dự án đã đổi — đã hủy thao tác.", "Workspace changed — action cancelled.")
        for idx in steps.indices where steps[idx].status == .running || steps[idx].status == .awaitingApproval {
            steps[idx].status = .denied
            steps[idx].detail = cancelDetail
        }
        syncInlineToolSteps(to: assistantMessageID, in: aiService)
        statusBanner = notice
        aiService.mutateMessage(assistantMessageID) {
            $0.text = visibleNarrative.isEmpty ? notice : visibleNarrative + "\n\n_\(notice)_"
            $0.isStreaming = false
        }
        if aiService.streamState.activeMessageID == assistantMessageID {
            aiService.streamState.finish()
        }
        aiService.bumpStreamRevision()
        if aiService.messages.contains(where: { $0.id == assistantMessageID }) {
            aiService.flushHistoryToDisk()
        }
        activeAssistantMessageID = nil
        activeAIService = nil
    }

    private func commitStoppedMessage(
        assistantMessageID: UUID,
        in aiService: AIAgentService,
        visibleNarrative: String,
        thinkingNarrative: String,
        thinkingDurationSec: Double,
        resolvedMetadata: (modelLabel: String, providerLabel: String, providerBrandID: String?)?
    ) {
        if aiService.streamState.activeMessageID == assistantMessageID {
            aiService.streamState.flushNow()
        }
        let activeStreamID = aiService.streamState.activeMessageID
        let liveText = (activeStreamID == assistantMessageID) ? aiService.streamState.streamingText : ""
        let liveReasoning = (activeStreamID == assistantMessageID) ? aiService.streamState.streamingReasoning : ""
        let currentCitations = turnWebCitations
        aiService.mutateMessage(assistantMessageID) {
            if let meta = resolvedMetadata {
                $0.modelLabel = meta.modelLabel
                $0.providerLabel = meta.providerLabel
                $0.providerBrandID = meta.providerBrandID
            }
            let bestText = [$0.text, visibleNarrative, liveText]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .max(by: { $0.count < $1.count }) ?? ""
            let bestThinking = [$0.thinkingText ?? "", thinkingNarrative, liveReasoning]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .max(by: { $0.count < $1.count }) ?? ""

            let trimmedBest = bestText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedBest.isEmpty {
                $0.text = "_(Đã dừng)_"
            } else if trimmedBest.hasSuffix("_(Đã dừng)_") {
                $0.text = bestText
            } else {
                $0.text = bestText + "\n\n_(Đã dừng)_"
            }
            $0.thinkingText = bestThinking.isEmpty ? nil : bestThinking
            if thinkingDurationSec > 0 {
                $0.thinkingDurationSec = thinkingDurationSec
            }
            if !currentCitations.isEmpty {
                $0.webCitations = currentCitations
            }
            $0.isStreaming = false
        }
        if aiService.streamState.activeMessageID == assistantMessageID {
            aiService.streamState.finish()
        }
        aiService.bumpStreamRevision()
    }

    private func isParallelReadOnlyEligible(
        _ planned: PlannedToolCall,
        effectivePermission: AgentPermissionLevel,
        activeLiveServerPort: Int?
    ) -> Bool {
        if planned.invocation.tool == .mcpTool {
            return planned.mcpDescriptor?.readOnlyHint == true
        }
        if planned.invocation.tool == .webSearch {
            let decision = OnDeviceAgentPolicyEvaluator.evaluate(
                invocation: planned.invocation,
                level: effectivePermission,
                sessionAllowedTools: sessionAllowedTools,
                allowedLiveServerPort: activeLiveServerPort
            )
            return decision == .allow
        }
        return Self.parallelSafeLocalReadTools.contains(planned.invocation.tool)
    }

    // MARK: - Single Turn Streaming with Rate-Limit Auto-Fallback

    private struct StreamTurnOutput {
        let text: String
        let thinkingText: String
        let thinkingDurationSec: Double
        let reasoningBlocks: [AgentReasoningBlock]
        let toolCalls: [AgentNativeToolCall]
        let inputTokens: Int?
        let outputTokens: Int?
        let modelLabel: String
        let profileID: UUID
        let profileName: String
        let providerBrandID: String?
        let usedFallback: Bool

        var displayProviderLabel: String {
            usedFallback ? "\(profileName) (Fallback)" : profileName
        }
    }

    private struct StreamTurnFailure: Error {
        let displayError: AIProviderError
        let primaryError: AIProviderError
        let failedBackupIDs: Set<UUID>
        let isCancelled: Bool
    }

    private func streamSingleTurnWithFallback(
        runID: UUID,
        primaryProfileID: UUID,
        systemPrompt: String,
        history: [AIChatTurn],
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor],
        reasoningEffort: AIReasoningEffort,
        aiService: AIAgentService,
        assistantMessageID: UUID,
        priorNarrative: String,
        priorThinking: String
    ) async -> Result<StreamTurnOutput, StreamTurnFailure> {
        let primaryProfile = aiService.profile(id: primaryProfileID)
        let isPrimaryBusiness = primaryProfile.map { aiService.isProfileBusinessIsolated($0) } ?? false

        var candidateIDs: [UUID] = [primaryProfileID]
        if aiService.enableAutoFallback && !isPrimaryBusiness {
            let backups = AIFallbackPolicy.fallbackCandidates(
                excluding: primaryProfileID,
                available: aiService.profiles.map { p in
                    (id: p.id, isEligible: aiService.isProfileReadyForRequest(p) && !aiService.isProfileBusinessIsolated(p))
                }
            )
            candidateIDs.append(contentsOf: backups.prefix(2))
        }

        var primaryError: Error? = nil
        var lastError: Error = AIProviderError.emptyResponse
        var failedBackupIDs: Set<UUID> = []

        func makeAIError(_ err: Error) -> AIProviderError {
            (err as? AIProviderError) ?? .unavailable(err.localizedDescription)
        }

        for (idx, candidateID) in candidateIDs.enumerated() {
            if Task.isCancelled || self.activeRunID != runID {
                return .failure(StreamTurnFailure(
                    displayError: .unavailable("Cancelled"),
                    primaryError: .unavailable("Cancelled"),
                    failedBackupIDs: failedBackupIDs,
                    isCancelled: true
                ))
            }
            let credsRes = await aiService.resolveOutboundCredentials(for: candidateID)
            guard self.activeRunID == runID else {
                return .failure(StreamTurnFailure(
                    displayError: .unavailable("Cancelled"),
                    primaryError: .unavailable("Cancelled"),
                    failedBackupIDs: failedBackupIDs,
                    isCancelled: true
                ))
            }

            switch credsRes {
            case .failure(let err):
                if idx == 0 {
                    primaryError = err
                } else {
                    failedBackupIDs.insert(candidateID)
                }
                lastError = err
                if idx == 0 && (!aiService.enableAutoFallback || isPrimaryBusiness) {
                    return .failure(StreamTurnFailure(
                        displayError: err,
                        primaryError: err,
                        failedBackupIDs: failedBackupIDs,
                        isCancelled: false
                    ))
                }
                continue

            case .success(let creds):
                if idx > 0 && aiService.isProfileBusinessIsolated(creds.profile) {
                    failedBackupIDs.insert(candidateID)
                    continue
                }

                let maxTransientRetries = (idx == 0) ? 2 : 1
                var transientAttempt = 0
                while true {
                    if Task.isCancelled || self.activeRunID != runID {
                        return .failure(StreamTurnFailure(
                            displayError: .unavailable("Cancelled"),
                            primaryError: .unavailable("Cancelled"),
                            failedBackupIDs: failedBackupIDs,
                            isCancelled: true
                        ))
                    }
                    if aiService.streamState.activeMessageID != assistantMessageID {
                        aiService.streamState.begin(messageID: assistantMessageID)
                    }
                    aiService.streamState.setBuffered(text: priorNarrative, reasoning: priorThinking)

                    let stream = AIProviderClient.streamAgentEvents(
                        profile: creds.profile,
                        apiKey: creds.apiKey,
                        systemPrompt: systemPrompt,
                        history: history,
                        tools: tools,
                        mcpTools: mcpTools,
                        extraHeaders: creds.extraHeaders,
                        reasoningEffort: reasoningEffort
                    )

                    var turnText = ""
                    var turnThinking = ""
                    var turnReasoningSignature = ""
                    var thinkingStart: Date? = nil
                    var thinkingDur: Double = 0
                    var nativeCalls: [AgentNativeToolCall] = []
                    var inTok: Int? = nil
                    var outTok: Int? = nil
                    var lastCheckpointAt = CFAbsoluteTimeGetCurrent()
                    var committedLiveMetadata = (idx == 0)
                    var announcedThinkingStatus = false
                    var announcedStreamingTextStatus = false

                    do {
                        for try await chunk in stream {
                            if Task.isCancelled || self.activeRunID != runID {
                                return .failure(StreamTurnFailure(
                                    displayError: .unavailable("Cancelled"),
                                    primaryError: .unavailable("Cancelled"),
                                    failedBackupIDs: failedBackupIDs,
                                    isCancelled: true
                                ))
                            }
                            var streamChanged = false
                            switch chunk {
                            case .thinking(let t):
                                if thinkingStart == nil { thinkingStart = Date() }
                                turnThinking += t
                                streamChanged = true
                                if !announcedThinkingStatus && turnText.isEmpty {
                                    announcedThinkingStatus = true
                                    let label = L10n.tr("Đang suy luận…", "Thinking…")
                                    liveActivityLabel = label
                                    aiService.streamState.setStatus(label)
                                }
                            case .reasoningSignature(let sig):
                                turnReasoningSignature += sig
                            case .text(let s):
                                if let start = thinkingStart, thinkingDur == 0 {
                                    thinkingDur = max(0.1, Date().timeIntervalSince(start))
                                }
                                turnText += s
                                streamChanged = true
                                if !announcedStreamingTextStatus {
                                    announcedStreamingTextStatus = true
                                    liveActivityLabel = L10n.tr("Đang trả lời…", "Responding…")
                                    aiService.streamState.setStatus(nil)
                                }
                            case .toolCall(let tc):
                                nativeCalls.append(tc)
                            case .usage(let i, let o):
                                if i > 0 { inTok = i }
                                if o > 0 { outTok = o }
                            }

                            if streamChanged {
                                let displayStreaming = stripIncompleteAgentToolForDisplay(turnText)
                                let combinedText = priorNarrative.isEmpty
                                    ? displayStreaming
                                    : (displayStreaming.isEmpty ? priorNarrative : priorNarrative + "\n\n" + displayStreaming)
                                let combinedThinking = priorThinking.isEmpty
                                    ? turnThinking
                                    : (turnThinking.isEmpty ? priorThinking : priorThinking + "\n\n" + turnThinking)
                                aiService.streamState.setBuffered(text: combinedText, reasoning: combinedThinking)

                                let now = CFAbsoluteTimeGetCurrent()
                                if !committedLiveMetadata || now - lastCheckpointAt >= 2.5 {
                                    let liveDur = thinkingDur > 0 ? thinkingDur : (thinkingStart.map { max(0.1, Date().timeIntervalSince($0)) } ?? 0)
                                    aiService.mutateMessage(assistantMessageID) {
                                        $0.text = combinedText
                                        $0.thinkingText = combinedThinking.isEmpty ? nil : combinedThinking
                                        $0.thinkingDurationSec = liveDur > 0 ? liveDur : nil
                                        $0.modelLabel = creds.model
                                        $0.providerLabel = idx > 0 ? "\(creds.profile.name) (Fallback)" : creds.profile.name
                                        $0.providerBrandID = creds.profile.chatBrand?.rawValue
                                    }
                                    committedLiveMetadata = true
                                    lastCheckpointAt = now
                                }
                            }
                        }

                        if let start = thinkingStart, thinkingDur == 0 {
                            thinkingDur = max(0.1, Date().timeIntervalSince(start))
                        }
                        let cleanSig = turnReasoningSignature.trimmingCharacters(in: .whitespacesAndNewlines)
                        let blocks: [AgentReasoningBlock]
                        if !turnThinking.isEmpty && !cleanSig.isEmpty {
                            blocks = [AgentReasoningBlock(
                                text: turnThinking,
                                signature: cleanSig,
                                providerTag: creds.profile.format.rawValue
                            )]
                        } else {
                            blocks = []
                        }
                        return .success(StreamTurnOutput(
                            text: turnText,
                            thinkingText: turnThinking,
                            thinkingDurationSec: thinkingDur,
                            reasoningBlocks: blocks,
                            toolCalls: nativeCalls,
                            inputTokens: inTok,
                            outputTokens: outTok,
                            modelLabel: creds.model,
                            profileID: creds.profile.id,
                            profileName: creds.profile.name,
                            providerBrandID: creds.profile.chatBrand?.rawValue,
                            usedFallback: idx > 0
                        ))
                    } catch {
                        if Task.isCancelled || self.activeRunID != runID || error is CancellationError || (error as? URLError)?.code == .cancelled {
                            return .failure(StreamTurnFailure(
                                displayError: .unavailable("Cancelled"),
                                primaryError: .unavailable("Cancelled"),
                                failedBackupIDs: failedBackupIDs,
                                isCancelled: true
                            ))
                        }
                        let nothingEmitted = turnText.isEmpty && turnThinking.isEmpty && nativeCalls.isEmpty
                        let code = (error as? AIProviderError)?.statusCode
                        let errDesc = error.localizedDescription

                        // Transient retry with Retry-After / exponential backoff before failing over
                        if nothingEmitted
                            && transientAttempt < maxTransientRetries
                            && AgentRetryPolicy.isRetryable(statusCode: code, errorMessage: errDesc) {
                            transientAttempt += 1
                            let delaySec = AgentRetryPolicy.retryDelaySeconds(
                                attempt: transientAttempt,
                                retryAfterText: errDesc,
                                jitterSeed: Double.random(in: 0.05...0.35)
                            )
                            let retryLabel = L10n.tr(
                                "Tạm quá tải — thử lại lần \(transientAttempt) sau \(String(format: "%.1f", delaySec))s…",
                                "Temporary limit — retrying (#\(transientAttempt)) in \(String(format: "%.1f", delaySec))s…"
                            )
                            statusBanner = retryLabel
                            liveActivityLabel = retryLabel
                            aiService.streamState.setStatus(retryLabel)
                            try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                            continue
                        }

                        if idx == 0 {
                            primaryError = error
                        } else {
                            failedBackupIDs.insert(candidateID)
                        }
                        lastError = error
                        let canContinue = (idx > 0) || AIFallbackPolicy.shouldFallback(
                            statusCode: code,
                            errorMessage: errDesc
                        )
                        if nothingEmitted
                            && aiService.enableAutoFallback
                            && !isPrimaryBusiness
                            && canContinue
                            && idx + 1 < candidateIDs.count {
                            break
                        }
                        let primaryAI = makeAIError(primaryError ?? error)
                        let displayAI = nothingEmitted ? primaryAI : makeAIError(error)
                        return .failure(StreamTurnFailure(
                            displayError: displayAI,
                            primaryError: primaryAI,
                            failedBackupIDs: failedBackupIDs,
                            isCancelled: false
                        ))
                    }
                }
            }
        }

        let finalPrimary = makeAIError(primaryError ?? lastError)
        return .failure(StreamTurnFailure(
            displayError: finalPrimary,
            primaryError: finalPrimary,
            failedBackupIDs: failedBackupIDs,
            isCancelled: false
        ))
    }

    private func stripIncompleteAgentToolForDisplay(_ raw: String) -> String {
        if let openRange = raw.range(of: "<agent_tool", options: [.caseInsensitive]) {
            return String(raw[..<openRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw
    }

    // MARK: - Approval Continuation (Leak-Free + Cancellation-Safe)

    private func requestApproval(
        runID: UUID,
        invocation: AgentToolInvocation,
        reason: String
    ) async -> OnDeviceAgentApprovalChoice {
        // Never leak a prior continuation if one somehow lingered
        if let prior = approvalContinuation {
            approvalContinuation = nil
            pendingApproval = nil
            prior.resume(returning: .stopRun)
        }

        let preview = buildApprovalPreview(for: invocation)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || self.activeRunID != runID {
                    continuation.resume(returning: .stopRun)
                    return
                }
                self.pendingApproval = OnDeviceAgentPendingApproval(
                    id: invocation.id,
                    invocation: invocation,
                    reason: reason,
                    previewText: preview
                )
                self.approvalContinuation = continuation
                AgentBackgroundCoordinator.shared.notifyIfBackgrounded(
                    title: L10n.tr("Cần duyệt thao tác", "Approval Required"),
                    body: "\(invocation.tool.displayName): \(invocation.targetSummary)"
                )
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeRunID == runID else { return }
                self.resolvePendingApproval(.stopRun)
            }
        }
    }

    private func activityLabel(for invocation: AgentToolInvocation) -> String {
        let shortPath: String = {
            if let p = invocation.arguments["path"], !p.isEmpty {
                return (p as NSString).lastPathComponent
            }
            return invocation.targetSummary
        }()
        switch invocation.tool {
        case .listFiles:
            return L10n.tr("Đang liệt kê file…", "Listing files…")
        case .readFile:
            return L10n.tr("Đang đọc \(shortPath)…", "Reading \(shortPath)…")
        case .readMultipleFiles:
            let count = OnDeviceAgentPolicyEvaluator.parsePathList(from: invocation.arguments["paths"] ?? "").count
            return L10n.tr("Đang đọc \(max(1, count)) file…", "Reading \(max(1, count)) files…")
        case .searchCode, .grepRegex, .semanticSearch:
            return L10n.tr("Đang tìm kiếm code…", "Searching code…")
        case .findSymbol, .getFileOutline:
            return L10n.tr("Đang phân tích cấu trúc…", "Inspecting outline…")
        case .patchFile, .applyUnifiedDiff, .writeFile:
            return L10n.tr("Đang sửa \(shortPath)…", "Editing \(shortPath)…")
        case .multiEdit:
            return L10n.tr("Đang sửa nhiều file…", "Applying multi-file edit…")
        case .batchReplaceInProject:
            let dry = (invocation.arguments["dry_run"] ?? "").lowercased() == "true"
            return dry
                ? L10n.tr("Đang xem trước thay thế…", "Previewing batch replace…")
                : L10n.tr("Đang thay thế hàng loạt…", "Applying batch replace…")
        case .renameMoveFile:
            return L10n.tr("Đang đổi tên / di chuyển file…", "Moving file…")
        case .deleteFile:
            return L10n.tr("Đang xóa \(shortPath)…", "Deleting \(shortPath)…")
        case .undoLastCheckpoint:
            return L10n.tr("Đang hoàn tác Checkpoint…", "Restoring checkpoint…")
        case .resolveMergeConflict:
            return L10n.tr("Đang xử lý xung đột \(shortPath)…", "Resolving conflict in \(shortPath)…")
        case .inspectLivePreview:
            return L10n.tr("Đang kiểm tra Live Preview…", "Inspecting Live Preview…")
        case .runHTTPRequest, .webFetchDocs:
            return L10n.tr("Đang gửi yêu cầu HTTP…", "Sending HTTP request…")
        case .webSearch:
            return L10n.tr("Đang tìm kiếm Web…", "Searching web…")
        case .gitStatus, .gitDiff, .gitLog, .gitLogAndBranch, .gitCommit:
            return L10n.tr("Đang kiểm tra Git…", "Inspecting Git…")
        case .getDiagnostics, .getConsoleLogs, .inspectBuildErrors:
            return L10n.tr("Đang kiểm tra lỗi…", "Inspecting diagnostics…")
        case .runLocalJS, .runLocalSQL, .runSSHCommand, .runTests, .runProjectTests:
            return L10n.tr("Đang chạy kiểm thử…", "Running tests…")
        case .triggerTheosBuild:
            return L10n.tr("Đang build Theos…", "Building Theos…")
        case .updateAgentTodo:
            return L10n.tr("Đang cập nhật checklist…", "Updating checklist…")
        case .delegateExplore:
            return L10n.tr("Sub-Agent đang khám phá code…", "Sub-agent exploring codebase…")
        case .saveProjectMemory:
            return L10n.tr("Đang lưu trí nhớ dự án…", "Saving project memory…")
        case .mcpTool:
            let name = invocation.arguments["tool_name"] ?? "MCP"
            return L10n.tr("Đang chạy MCP: \(name)…", "Running MCP: \(name)…")
        }
    }

    private func buildApprovalPreview(for invocation: AgentToolInvocation) -> String {
        switch invocation.tool {
        case .patchFile:
            let p = invocation.arguments["path"] ?? ""
            let body = invocation.arguments["patch"] ?? invocation.rawBody
            return "File: \(p)\n" + String(body.prefix(600))
        case .applyUnifiedDiff:
            let p = invocation.arguments["path"] ?? ""
            let body = invocation.arguments["diff"] ?? invocation.rawBody
            return "Unified Diff: \(p)\n" + String(body.prefix(600))
        case .multiEdit:
            let body = invocation.arguments["edits"] ?? invocation.rawBody
            return "Multi-File Atomic Edit:\n" + String(body.prefix(600))
        case .batchReplaceInProject:
            let search = invocation.arguments["search"] ?? ""
            let replacement = invocation.arguments["replacement"] ?? ""
            let glob = invocation.arguments["glob"] ?? "*"
            return "Batch Replace (\(glob)):\nFind: \(String(search.prefix(200)))\nReplace: \(String(replacement.prefix(200)))"
        case .writeFile:
            let p = invocation.arguments["path"] ?? ""
            let content = invocation.arguments["content"] ?? invocation.rawBody
            let lines = content.components(separatedBy: "\n").count
            return "Write \(p) (\(lines) lines)\n" + String(content.prefix(500))
        case .renameMoveFile:
            let src = invocation.arguments["from"] ?? invocation.arguments["source"] ?? invocation.arguments["path"] ?? ""
            let dst = invocation.arguments["to"] ?? invocation.arguments["destination"] ?? invocation.arguments["new_path"] ?? ""
            return "Rename / Move: \(src) → \(dst)"
        case .deleteFile:
            return "Delete workspace file: \(invocation.arguments["path"] ?? "")"
        case .undoLastCheckpoint:
            return "Restore latest workspace Checkpoint to undo last edit"
        case .resolveMergeConflict:
            let p = invocation.arguments["path"] ?? ""
            let choice = invocation.arguments["choice"] ?? invocation.arguments["mode"] ?? "resolve"
            return "Resolve Merge Conflict in \(p) (\(choice))"
        case .saveProjectMemory:
            let cat = invocation.arguments["category"] ?? "note"
            let note = invocation.arguments["note"] ?? invocation.arguments["content"] ?? invocation.rawBody
            return "Save Project Memory [\(cat)]:\n" + String(note.prefix(400))
        case .runLocalJS:
            if let path = invocation.arguments["path"], !path.isEmpty {
                return "QuickJS Execute File: \(path)"
            }
            return "QuickJS Snippet:\n" + String((invocation.arguments["code"] ?? invocation.rawBody).prefix(400))
        case .runLocalSQL:
            let db = invocation.arguments["database"] ?? ":memory:"
            let sql = invocation.arguments["sql"] ?? invocation.rawBody
            return "SQLite (\(db)):\n" + String(sql.prefix(400))
        case .runSSHCommand, .runTests, .runProjectTests:
            if let path = invocation.arguments["path"], !path.isEmpty {
                return "Run local test file: \(path)"
            }
            let cmd = invocation.arguments["command"] ?? invocation.rawBody
            return "$ " + (cmd.isEmpty ? "(auto-detected workspace tests)" : cmd)
        case .triggerTheosBuild:
            return "Trigger Theos Build (.deb / .dylib)"
        case .gitCommit:
            let msg = invocation.arguments["message"] ?? ""
            return "git commit -m \"\(msg)\""
        case .webFetchDocs:
            return "HTTPS GET: \(invocation.arguments["url"] ?? "")"
        case .webSearch:
            let q = invocation.arguments["query"] ?? invocation.rawBody
            return "Web Search: \(String(q.prefix(200)))"
        case .runHTTPRequest:
            let method = (invocation.arguments["method"] ?? "GET").uppercased()
            let url = invocation.arguments["url"] ?? ""
            let body = invocation.arguments["body"] ?? ""
            return body.isEmpty ? "\(method) \(url)" : "\(method) \(url)\nBody: \(String(body.prefix(300)))"
        case .mcpTool:
            let server = invocation.arguments["server_name"] ?? ""
            let qName = invocation.arguments["qualified_name"] ?? invocation.arguments["tool_name"] ?? "mcp_tool"
            let rawArgs = invocation.arguments["arguments_json"] ?? invocation.rawBody
            let header = server.isEmpty ? "MCP Tool: \(qName)" : "MCP [\(server)]: \(qName)"
            return "\(header)\n" + String(rawArgs.prefix(500))
        default:
            return invocation.targetSummary
        }
    }

    private func updateStep(_ id: UUID, mutate: (inout OnDeviceAgentStep) -> Void) {
        guard let idx = steps.firstIndex(where: { $0.id == id }) else { return }
        mutate(&steps[idx])
    }

    private func syncInlineToolSteps(to messageID: UUID, in aiService: AIAgentService) {
        let inlineSteps: [AgentInlineToolStep] = steps.map { step in
            AgentInlineToolStep(
                id: step.id,
                toolName: step.tool.rawValue,
                summary: step.summary,
                statusRaw: step.status.rawValue,
                detail: String(step.detail.prefix(800)),
                durationMs: step.durationMs
            )
        }
        aiService.mutateMessage(messageID) {
            $0.toolSteps = inlineSteps
        }
        aiService.bumpStreamRevision()
    }

    // MARK: - Path Security, Symlink Guard & Live Tab Buffers

    private static func normalizeRelativePath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("./") {
            s = String(s.dropFirst(2))
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private nonisolated static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    private nonisolated static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in components {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkViaLstat(current.path) {
                return true
            }
        }
        return false
    }

    private func resolveSafeFile(_ raw: String, workspace: WorkspaceManager) -> (rel: String, url: URL)? {
        let clean = Self.normalizeRelativePath(raw)
        guard !clean.isEmpty,
              AgentFilePatchEngine.isSafeRelativePath(clean),
              !AgentContextSecretGuard.isSensitivePath(clean),
              !Self.hasSymlinkInRelativeChain(clean, under: workspace.rootURL) else {
            return nil
        }
        guard let verifiedURL = try? ProjectFileAccess.target(clean, root: workspace.rootURL) else {
            return nil
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(verifiedURL)
        guard targetCanon.hasPrefix(rootPrefix) else { return nil }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !AgentContextSecretGuard.isSensitivePath(resolvedRel) else { return nil }
        return (clean, verifiedURL)
    }

    private func readLiveText(url: URL, workspace: WorkspaceManager, maxBytes: Int) -> String? {
        let targetCanon = WorkspaceManager.canonicalPath(url)
        if let tab = workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == targetCanon }) {
            if tab.isReadOnlyLargeFile {
                return nil
            }
            if tab.content.utf8.count <= maxBytes {
                return tab.content
            }
            return nil
        }
        return TextFileTransaction.readSnapshot(at: url, maxBytes: maxBytes)
    }

    private func isReadOnlyLargeOpenTab(url: URL, workspace: WorkspaceManager) -> Bool {
        let targetCanon = WorkspaceManager.canonicalPath(url)
        return workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == targetCanon })?.isReadOnlyLargeFile ?? false
    }

    private func computeSemanticIndexCacheKey(
        workspace: WorkspaceManager,
        fileTreeCount: Int,
        maxFiles: Int
    ) -> SemanticIndexCacheKey {
        var hasher = Hasher()
        hasher.combine(semanticIndexMutationEpoch)
        if let active = workspace.activeTab {
            hasher.combine(WorkspaceManager.canonicalPath(active.fileURL))
            hasher.combine(active.content.utf8.count)
            hasher.combine(active.content.hashValue)
        }
        for tab in workspace.openTabs where tab.isDirty {
            hasher.combine(WorkspaceManager.canonicalPath(tab.fileURL))
            hasher.combine(tab.content.utf8.count)
            hasher.combine(tab.content.hashValue)
        }
        return SemanticIndexCacheKey(
            workspaceRootPath: WorkspaceManager.canonicalPath(workspace.rootURL),
            fileTreeCount: fileTreeCount,
            activeTabHash: hasher.finalize(),
            maxFiles: maxFiles
        )
    }

    private func buildWorkspaceSemanticIndex(workspace: WorkspaceManager, maxFiles: Int = 400) async -> CodebaseSemanticIndex {
        let files = workspace.flattenFiles(in: workspace.fileTree)
        let cacheKey = computeSemanticIndexCacheKey(
            workspace: workspace,
            fileTreeCount: files.count,
            maxFiles: maxFiles
        )
        if let cached = semanticIndexCache,
           cached.key.workspaceRootPath == cacheKey.workspaceRootPath,
           cached.key.fileTreeCount == cacheKey.fileTreeCount,
           cached.key.activeTabHash == cacheKey.activeTabHash,
           cached.key.maxFiles >= cacheKey.maxFiles {
            return cached.index
        }

        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let startEpoch = semanticIndexMutationEpoch
        var openTabBuffers: [String: String] = [:]
        var skippedOpenTabPaths = Set<String>()
        for tab in workspace.openTabs {
            let canonPath = WorkspaceManager.canonicalPath(tab.fileURL)
            if tab.isReadOnlyLargeFile {
                skippedOpenTabPaths.insert(canonPath)
            } else {
                openTabBuffers[canonPath] = tab.content
            }
        }

        let candidates = Self.prioritizedSemanticCandidates(from: files, workspace: workspace)

        let buffersSnapshot = openTabBuffers
        let skippedSnapshot = skippedOpenTabPaths
        let candidatesSnapshot = candidates
        let limit = maxFiles

        let builtIndex = await Task.detached(priority: .userInitiated) { () -> CodebaseSemanticIndex in
            let idx = CodebaseSemanticIndex()
            var entries: [(path: String, content: String)] = []
            entries.reserveCapacity(min(candidatesSnapshot.count, limit))
            for item in candidatesSnapshot {
                if Task.isCancelled { break }
                guard entries.count < limit else { break }
                if OnDeviceAgentService.hasSymlinkInRelativeChain(item.rel, under: rootURL) { continue }
                let canonPath = WorkspaceManager.canonicalPath(item.url)
                if skippedSnapshot.contains(canonPath) { continue }
                guard let text = OnDeviceAgentService.readIndexableContent(
                    url: item.url,
                    rel: item.rel,
                    openTabBuffer: buffersSnapshot[canonPath]
                ), !text.isEmpty else { continue }
                entries.append((path: item.rel, content: text))
            }
            if !Task.isCancelled {
                idx.index(files: entries)
            }
            return idx
        }.value

        if !Task.isCancelled && WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon && semanticIndexMutationEpoch == startEpoch {
            semanticIndexCache = SemanticIndexCacheEntry(key: cacheKey, index: builtIndex)
        }
        return builtIndex
    }

    private static func formatSemanticHits(_ hits: [SemanticSearchHit], maxTotalChars: Int) -> String {
        guard !hits.isEmpty else { return "" }
        var remaining = maxTotalChars
        var sections: [String] = []
        for hit in hits where remaining > 200 {
            let syms = hit.symbols.isEmpty ? "" : " (symbols: \(hit.symbols.prefix(6).joined(separator: ", ")))"
            let block = "### \(hit.filePath)\(syms)\n\(hit.snippet)"
            let clipped = String(block.prefix(remaining))
            remaining -= clipped.count
            sections.append(clipped)
        }
        return sections.joined(separator: "\n\n")
    }

    private func workspaceHasSQLFiles(_ workspace: WorkspaceManager) -> Bool {
        let sqlExts: Set<String> = ["sql", "sqlite", "sqlite3", "db"]
        for tab in workspace.openTabs {
            if sqlExts.contains(tab.fileURL.pathExtension.lowercased()) {
                return true
            }
        }
        for node in workspace.fileTree {
            if !node.isDirectory && sqlExts.contains(node.url.pathExtension.lowercased()) {
                return true
            }
            if let children = node.children {
                for child in children.prefix(60) where !child.isDirectory {
                    if sqlExts.contains(child.url.pathExtension.lowercased()) {
                        return true
                    }
                }
            }
        }
        return false
    }

    private func workspaceHasOpenMergeConflicts(_ workspace: WorkspaceManager) -> Bool {
        if let active = workspace.activeTab, !active.isReadOnlyLargeFile,
           GitMergeConflictCore.hasConflictMarkers(active.content) {
            return true
        }
        for tab in workspace.openTabs where !tab.isReadOnlyLargeFile {
            if GitMergeConflictCore.hasConflictMarkers(tab.content) {
                return true
            }
        }
        return false
    }

    private static func parseBoolArg(_ raw: String?, default defaultValue: Bool) -> Bool {
        guard let raw else { return defaultValue }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty { return defaultValue }
        if normalized == "true" || normalized == "1" || normalized == "yes" { return true }
        if normalized == "false" || normalized == "0" || normalized == "no" { return false }
        return defaultValue
    }

    private func runPostEditVerification(
        editedPaths: [String],
        workspace: WorkspaceManager,
        includeRuntimeSignals: Bool = false
    ) -> [String] {
        var errors: [String] = []
        for rel in editedPaths.prefix(10) {
            guard let target = resolveSafeFile(rel, workspace: workspace),
                  let content = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                continue
            }
            let ext = target.url.pathExtension.lowercased()
            if ext == "plist" {
                if let data = content.data(using: .utf8) {
                    do {
                        _ = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                    } catch {
                        errors.append("\(target.rel):1:1 [error] Invalid plist XML: \(error.localizedDescription)")
                    }
                }
            } else if ext == "xml" || ext == "svg" {
                if let data = content.data(using: .utf8) {
                    let parser = XMLParser(data: data)
                    if !parser.parse(), let err = parser.parserError {
                        let line = max(1, parser.lineNumber)
                        let col = max(1, parser.columnNumber)
                        errors.append("\(target.rel):\(line):\(col) [error] XML parse error: \(err.localizedDescription)")
                    }
                }
            } else {
                let lang = CodeLanguage.detect(from: target.url, contentSample: String(content.prefix(600)))
                let diags = CodeIntelligenceService.runFastOfflineDiagnostics(code: content, language: lang)
                for d in diags where d.severity == .error {
                    errors.append("\(target.rel):\(d.line):\(d.column) [error] \(d.message)")
                    if errors.count >= 25 { break }
                }
            }
            if errors.count >= 25 { break }
        }
        if includeRuntimeSignals && errors.count < 25 {
            if let live = Self.livePreviewTelemetryProvider?(), live.isRunning {
                for ce in live.consoleErrors.suffix(5) where !ce.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errors.append("[live_preview_console] \(String(ce.prefix(240)))")
                    if errors.count >= 25 { break }
                }
            }
            if errors.count < 25,
               let buildDiag = Self.latestBuildDiagnosticsProvider?().trimmingCharacters(in: .whitespacesAndNewlines),
               !buildDiag.isEmpty,
               buildDiag.lowercased().contains("error:") {
                let errLines = buildDiag
                    .components(separatedBy: "\n")
                    .filter { $0.lowercased().contains("error:") }
                    .prefix(5)
                for el in errLines {
                    errors.append("[build] \(String(el.prefix(240)))")
                    if errors.count >= 25 { break }
                }
            }
        }
        return errors
    }

    // MARK: - Real On-Device Tool Execution (35 Power Tools + MCP)

    private func runTool(
        _ invocation: AgentToolInvocation,
        runID: UUID,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?,
        intelligence: CodeIntelligenceService?,
        theosService: TheosBuildService?,
        lastConsoleOutput: String,
        diagnosticsSummary: String,
        aiService: AIAgentService
    ) async -> (ok: Bool, output: String, mutatedPaths: [String]) {
        switch invocation.tool {
        case .listFiles:
            let subDir = Self.normalizeRelativePath(invocation.arguments["directory"] ?? "")
            if !subDir.isEmpty && subDir != "." && AgentContextSecretGuard.isSensitivePath(subDir) {
                return (false, "Sensitive directory blocked by SecretGuard.", [])
            }
            let all = workspace.flattenFiles(in: workspace.fileTree).map { workspace.relativePath(for: $0) }
            let filtered = all.filter { rel in
                !AgentContextSecretGuard.isSensitivePath(rel)
                    && !Self.hasSymlinkInRelativeChain(rel, under: workspace.rootURL)
                    && (subDir.isEmpty || subDir == "." || rel.hasPrefix(subDir + "/") || rel == subDir)
            }
            let capped = Array(filtered.prefix(200))
            let suffix = filtered.count > 200 ? "\n... (\(filtered.count - 200) more files)" : ""
            return (true, capped.isEmpty ? "(no files found)" : capped.joined(separator: "\n") + suffix, [])

        case .readFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            guard let text = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                return (false, "Could not read UTF-8 text file (missing, binary, or >512 KiB): \(target.rel)", [])
            }
            let allLines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            let total = allLines.count
            let start = max(1, Int(invocation.arguments["start_line"] ?? "1") ?? 1)
            guard total > 0, start <= total else {
                return (true, "File: \(target.rel) — reached EOF (requested line \(start), file has \(total) line(s)).", [])
            }
            let requestedEnd = Int(invocation.arguments["end_line"] ?? "") ?? min(total, start + 199)
            let end = min(total, max(start, min(requestedEnd, start + 249)))
            let slice = (start...end).map { ln in "\(ln): \(allLines[ln - 1])" }.joined(separator: "\n")
            return (true, "File: \(target.rel) (lines \(start)-\(end) of \(total))\n\(slice)", [])

        case .searchCode:
            let query = (invocation.arguments["query"] ?? invocation.arguments["pattern"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return (false, "Missing 'query' argument.", []) }
            let subDir = Self.normalizeRelativePath(invocation.arguments["directory"] ?? "")
            let useRegex = Self.parseBoolArg(invocation.arguments["regex"], default: false)
                || (invocation.arguments["pattern"] != nil && invocation.arguments["query"] == nil)
            let globArg = invocation.arguments["glob"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveGlob = (globArg?.isEmpty == false) ? globArg : nil
            let caseSensitive = Self.parseBoolArg(invocation.arguments["case_sensitive"], default: false)
            let contextLines = max(0, min(3, Int(invocation.arguments["context_lines"] ?? "0") ?? 0))
            let maxMatches = max(1, min(100, Int(invocation.arguments["max_matches"] ?? "60") ?? 60))

            if useRegex || effectiveGlob != nil || contextLines > 0 {
                let files = workspace.flattenFiles(in: workspace.fileTree)
                var collected: [(path: String, content: String)] = []
                collected.reserveCapacity(min(files.count, 250))
                for fileURL in files {
                    if Task.isCancelled || collected.count >= 250 { break }
                    let rel = workspace.relativePath(for: fileURL)
                    if !subDir.isEmpty && subDir != "." && !rel.hasPrefix(subDir + "/") && rel != subDir { continue }
                    if let g = effectiveGlob, !AgentToolkitV3Core.matchGlob(rel, pattern: g) { continue }
                    guard let safe = resolveSafeFile(rel, workspace: workspace),
                          let text = readLiveText(url: safe.url, workspace: workspace, maxBytes: 256 * 1024) else {
                        continue
                    }
                    collected.append((path: safe.rel, content: text))
                }
                let effectivePattern = useRegex ? query : NSRegularExpression.escapedPattern(for: query)
                do {
                    let hits = try AgentToolkitV3Core.grepRegex(
                        files: collected,
                        pattern: effectivePattern,
                        glob: effectiveGlob,
                        caseSensitive: caseSensitive,
                        contextLines: contextLines,
                        maxMatches: maxMatches
                    )
                    guard !hits.isEmpty else {
                        return (true, "No matches for '\(query)' across \(collected.count) file(s).", [])
                    }
                    let formatted = hits.map { hit -> String in
                        if contextLines > 0 && !hit.contextLines.isEmpty {
                            let ctx = hit.contextLines.map { "  \(String($0.prefix(160)))" }.joined(separator: "\n")
                            return "• \(hit.path):\(hit.line)\n\(ctx)"
                        }
                        return "\(hit.path):\(hit.line): \(String(hit.matchedLine.trimmingCharacters(in: .whitespaces).prefix(160)))"
                    }.joined(separator: "\n")
                    return (true, "Matched \(hits.count) hit(s) for '\(query)':\n\(formatted)", [])
                } catch {
                    return (false, "Invalid regex pattern '\(query)': \(error.localizedDescription)", [])
                }
            }

            let needle = caseSensitive ? query : query.lowercased()
            let files = workspace.flattenFiles(in: workspace.fileTree)
            var hits: [String] = []
            for fileURL in files {
                let rel = workspace.relativePath(for: fileURL)
                if AgentContextSecretGuard.isSensitivePath(rel) { continue }
                if Self.hasSymlinkInRelativeChain(rel, under: workspace.rootURL) { continue }
                if !subDir.isEmpty && subDir != "." && !rel.hasPrefix(subDir + "/") && rel != subDir { continue }
                guard let content = readLiveText(url: fileURL, workspace: workspace, maxBytes: 256 * 1024) else { continue }
                let lines = content.components(separatedBy: "\n")
                for (idx, line) in lines.enumerated() {
                    let haystack = caseSensitive ? line : line.lowercased()
                    if haystack.contains(needle) {
                        hits.append("\(rel):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces).prefix(140))")
                        if hits.count >= maxMatches { break }
                    }
                }
                if hits.count >= maxMatches { break }
            }
            return (true, hits.isEmpty ? "No matches for '\(query)'." : hits.joined(separator: "\n"), [])

        case .semanticSearch:
            let query = (invocation.arguments["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return (false, "Missing 'query' argument.", []) }
            let topK = max(1, min(15, Int(invocation.arguments["top_k"] ?? "6") ?? 6))
            let index = await buildWorkspaceSemanticIndex(workspace: workspace)
            let hits = index.query(query, topK: topK)
            guard !hits.isEmpty else {
                return (true, "No semantic hits for '\(query)' across \(index.indexedFileCount) indexed files.", [])
            }
            let formatted = hits.map { h -> String in
                let syms = h.symbols.isEmpty ? "" : " | symbols: \(h.symbols.prefix(6).joined(separator: ", "))"
                return "• \(h.filePath) (score \(String(format: "%.2f", h.score))\(syms))\n  \(h.snippet.replacingOccurrences(of: "\n", with: "\n  "))"
            }.joined(separator: "\n\n")
            return (true, formatted, [])

        case .findSymbol:
            let sym = (invocation.arguments["symbol"] ?? invocation.arguments["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sym.isEmpty else { return (false, "Missing 'symbol' argument.", []) }
            let index = await buildWorkspaceSemanticIndex(workspace: workspace)
            let lowSym = sym.lowercased()
            let exactDefs = index.symbolDefinitions.filter { $0.name.lowercased() == lowSym }
            let fuzzyDefs = exactDefs.isEmpty
                ? index.symbolDefinitions.filter { $0.name.lowercased().contains(lowSym) }
                : exactDefs
            let callers = index.callers(of: sym)
            var sections: [String] = []
            if !fuzzyDefs.isEmpty {
                let defLines = fuzzyDefs.prefix(25).map { "\($0.filePath):\($0.lineNumber) [\($0.kind)] \($0.name)" }
                sections.append("Definitions (\(fuzzyDefs.count)):\n" + defLines.joined(separator: "\n"))
            } else {
                sections.append("Definitions: none found for '\(sym)'.")
            }
            if !callers.isEmpty {
                sections.append("Callers / References (\(callers.count)):\n" + callers.prefix(30).map { "- \($0)" }.joined(separator: "\n"))
            } else {
                sections.append("Callers / References: none found.")
            }
            return (true, sections.joined(separator: "\n\n"), [])

        case .getDiagnostics:
            var reportLines: [String] = []
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                guard let target = resolveSafeFile(rawPath, workspace: workspace),
                      let content = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    return (false, "Invalid, restricted, or unreadable path: \(rawPath)", [])
                }
                let lang = CodeLanguage.detect(from: target.url, contentSample: String(content.prefix(600)))
                let diags = CodeIntelligenceService.runFastOfflineDiagnostics(code: content, language: lang)
                for d in diags.prefix(40) {
                    reportLines.append("\(target.rel):\(d.line):\(d.column) [\(d.severity.rawValue)] \(d.message)")
                }
            } else if let tab = workspace.activeTab {
                let rel = workspace.relativePath(for: tab.fileURL)
                let canon = WorkspaceManager.canonicalPath(tab.fileURL)
                if !AgentContextSecretGuard.isSensitivePath(rel)
                    && !AgentContextSecretGuard.isSensitivePath(canon) {
                    if let intelligence, !intelligence.diagnostics.isEmpty {
                        for d in intelligence.diagnostics.prefix(30) {
                            reportLines.append("\(rel):\(d.line):\(d.column) [\(d.severity.rawValue)] \(d.message)")
                        }
                    } else if !tab.isReadOnlyLargeFile {
                        let diags = CodeIntelligenceService.runFastOfflineDiagnostics(code: tab.content, language: tab.language)
                        for d in diags.prefix(30) {
                            reportLines.append("\(rel):\(d.line):\(d.column) [\(d.severity.rawValue)] \(d.message)")
                        }
                    }
                }
            }
            return (true, reportLines.isEmpty ? "No syntax/lint diagnostics found (0 errors, 0 warnings)." : reportLines.joined(separator: "\n"), [])

        case .getConsoleLogs:
            let liveConsole = runner.consoleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            let combined = liveConsole.isEmpty ? lastConsoleOutput : liveConsole
            let tail = String(combined.suffix(4000))
            return (true, tail.isEmpty ? "(Console output is empty)" : tail, [])

        case .patchFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                return (false, "Cannot edit read-only large file: \(target.rel)", [])
            }
            guard workspace.saveAllTabs() else {
                return (false, "Could not save open editor tabs before patching \(target.rel).", [])
            }
            guard let original = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024) else {
                return (false, "Target file not found or unreadable: \(target.rel)", [])
            }
            let patchBody = invocation.arguments["patch"] ?? invocation.rawBody
            let hunks = AgentFilePatchEngine.parseHunks(from: patchBody)
            guard !hunks.isEmpty else {
                return (false, "No valid <<<<<<< SEARCH / ======= / >>>>>>> REPLACE blocks found.", [])
            }
            switch AgentFilePatchEngine.apply(hunks: hunks, to: original) {
            case .failed(let reason):
                return (false, "Patch rejected: \(reason)", [])
            case .applied(let updated):
                let change = ProjectFileChange(path: target.rel, before: original, after: updated)
                do {
                    try await projectAgent.applyVPSChanges([change], label: "Agent Patch \(target.rel)", workspace: workspace)
                    let (_, added, removed) = BoundedLineDiff.preview(oldText: original, newText: updated)
                    return (true, "Patched \(target.rel) (+\(added)/-\(removed) lines, checkpoint saved).", [target.rel])
                } catch {
                    return (false, "Checkpoint write failed: \(error.localizedDescription)", [])
                }
            }

        case .multiEdit:
            let rawEdits = invocation.arguments["edits"] ?? invocation.rawBody
            guard let data = rawEdits.data(using: .utf8),
                  let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  !items.isEmpty else {
                return (false, "Invalid 'edits' JSON array for multi_edit.", [])
            }
            guard workspace.saveAllTabs() else {
                return (false, "Could not save open editor tabs before multi_edit.", [])
            }
            var originalByPath: [String: String?] = [:]
            var workingByPath: [String: String] = [:]
            var orderedPaths: [String] = []

            for (idx, item) in items.enumerated() {
                guard let rawPath = item["path"] as? String,
                      let target = resolveSafeFile(rawPath, workspace: workspace) else {
                    return (false, "Item #\(idx + 1) has invalid or restricted path.", [])
                }
                guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                    return (false, "Item #\(idx + 1) targets read-only large file: \(target.rel)", [])
                }
                if originalByPath.index(forKey: target.rel) == nil {
                    let inspection = Self.inspectExistingTextSnapshotForCheckpoint(
                        at: target.url,
                        rel: target.rel,
                        mustExist: false
                    )
                    guard inspection.ok else {
                        return (false, "Item #\(idx + 1): \(inspection.error ?? "Cannot inspect \(target.rel)")", [])
                    }
                    originalByPath.updateValue(inspection.snapshot, forKey: target.rel)
                    orderedPaths.append(target.rel)
                }

                if let patchStr = item["patch"] as? String, !patchStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let base: String?
                    if let cur = workingByPath[target.rel] {
                        base = cur
                    } else if let storedIdx = originalByPath.index(forKey: target.rel) {
                        base = originalByPath[storedIdx].value
                    } else {
                        base = nil
                    }
                    guard let existingText = base else {
                        return (false, "Item #\(idx + 1) cannot patch missing file: \(target.rel)", [])
                    }
                    let hunks = AgentFilePatchEngine.parseHunks(from: patchStr)
                    guard !hunks.isEmpty else {
                        return (false, "Item #\(idx + 1) has invalid SEARCH/REPLACE hunks for \(target.rel).", [])
                    }
                    switch AgentFilePatchEngine.apply(hunks: hunks, to: existingText) {
                    case .failed(let reason):
                        return (false, "Item #\(idx + 1) patch rejected for \(target.rel): \(reason)", [])
                    case .applied(let updated):
                        workingByPath[target.rel] = updated
                    }
                } else if let contentStr = item["content"] as? String {
                    workingByPath[target.rel] = contentStr
                } else {
                    return (false, "Item #\(idx + 1) for \(target.rel) must provide 'patch' or 'content'.", [])
                }
            }

            let changes: [ProjectFileChange] = orderedPaths.compactMap { rel in
                guard let afterText = workingByPath[rel] else { return nil }
                let beforeText: String? = originalByPath.index(forKey: rel).flatMap { originalByPath[$0].value }
                return ProjectFileChange(path: rel, before: beforeText, after: afterText)
            }
            guard !changes.isEmpty else {
                return (false, "No valid file changes produced by multi_edit.", [])
            }
            do {
                try await projectAgent.applyVPSChanges(changes, label: "Agent Multi-Edit (\(changes.count) files)", workspace: workspace)
                let summaryList = changes.map(\.path).joined(separator: ", ")
                return (true, "Applied atomic checkpoint across \(changes.count) file(s): \(summaryList).", changes.map(\.path))
            } catch {
                return (false, "Multi-edit atomic checkpoint failed: \(error.localizedDescription)", [])
            }

        case .writeFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                return (false, "Cannot overwrite read-only large file: \(target.rel)", [])
            }
            guard workspace.saveAllTabs() else {
                return (false, "Could not save open editor tabs before writing \(target.rel).", [])
            }
            let newContent = invocation.arguments["content"] ?? invocation.rawBody
            let inspection = Self.inspectExistingTextSnapshotForCheckpoint(
                at: target.url,
                rel: target.rel,
                mustExist: false
            )
            guard inspection.ok else {
                return (false, inspection.error ?? "Cannot inspect existing file: \(target.rel)", [])
            }
            let existing = inspection.snapshot
            let change = ProjectFileChange(path: target.rel, before: existing, after: newContent)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Agent Write \(target.rel)", workspace: workspace)
                let lineCount = newContent.components(separatedBy: "\n").count
                return (true, "Saved \(target.rel) (\(lineCount) lines, checkpoint recorded).", [target.rel])
            } catch {
                return (false, "Checkpoint write failed: \(error.localizedDescription)", [])
            }

        case .renameMoveFile:
            let rawFrom = invocation.arguments["from"] ?? invocation.arguments["source"] ?? invocation.arguments["path"] ?? ""
            let rawTo = invocation.arguments["to"] ?? invocation.arguments["destination"] ?? invocation.arguments["new_path"] ?? ""
            guard let src = resolveSafeFile(rawFrom, workspace: workspace),
                  let dst = resolveSafeFile(rawTo, workspace: workspace) else {
                return (false, "Invalid or restricted source/destination path.", [])
            }
            guard src.rel != dst.rel else {
                return (false, "Source and destination paths are identical.", [])
            }
            guard !isReadOnlyLargeOpenTab(url: src.url, workspace: workspace),
                  !isReadOnlyLargeOpenTab(url: dst.url, workspace: workspace) else {
                return (false, "Cannot rename/move read-only large file.", [])
            }
            guard FileManager.default.fileExists(atPath: src.url.path) else {
                return (false, "Source file does not exist: \(src.rel)", [])
            }
            guard !FileManager.default.fileExists(atPath: dst.url.path) else {
                return (false, "Destination already exists: \(dst.rel)", [])
            }
            guard workspace.saveAllTabs() else {
                return (false, "Could not save open tabs before moving \(src.rel).", [])
            }
            guard let existingText = TextFileTransaction.readSnapshot(at: src.url, maxBytes: 1024 * 1024) else {
                return (false, "Only UTF-8 text files <= 1 MiB can be moved safely with checkpoint rollback: \(src.rel)", [])
            }
            let changes = [
                ProjectFileChange(path: src.rel, before: existingText, after: nil),
                ProjectFileChange(path: dst.rel, before: nil, after: existingText)
            ]
            do {
                try await projectAgent.applyVPSChanges(changes, label: "Agent Move \(src.rel) → \(dst.rel)", workspace: workspace)
                return (true, "Moved \(src.rel) → \(dst.rel) (atomic checkpoint recorded).", [dst.rel])
            } catch {
                return (false, "Rename/move failed: \(error.localizedDescription)", [])
            }

        case .deleteFile:
            guard let rawPath = invocation.arguments["path"], let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            var preStat = Darwin.stat()
            guard Darwin.lstat(target.url.path, &preStat) == 0 else {
                return (false, "File does not exist: \(target.rel)", [])
            }
            let preType = UInt32(preStat.st_mode) & UInt32(S_IFMT)
            if preType == UInt32(S_IFDIR) {
                return (false, "Cannot delete directory with delete_file: \(target.rel)", [])
            }
            guard preType == UInt32(S_IFREG) else {
                return (false, "Cannot delete non-regular file (symlink/special file): \(target.rel)", [])
            }
            guard workspace.saveAllTabs() else {
                return (false, "Could not save open editor tabs before deleting \(target.rel).", [])
            }
            let inspection = Self.inspectExistingTextSnapshotForCheckpoint(
                at: target.url,
                rel: target.rel,
                mustExist: true
            )
            guard inspection.ok, let existing = inspection.snapshot else {
                return (false, inspection.error ?? "Cannot snapshot file before deleting: \(target.rel)", [])
            }
            let change = ProjectFileChange(path: target.rel, before: existing, after: nil)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Agent Delete \(target.rel)", workspace: workspace)
                return (true, "Deleted \(target.rel) (checkpoint recorded for 1-tap restore).", [target.rel])
            } catch {
                return (false, "Delete failed: \(error.localizedDescription)", [])
            }

        case .runLocalJS:
            let codeToRun: String
            let entryLabel: String
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                guard let target = resolveSafeFile(rawPath, workspace: workspace),
                      let source = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    return (false, "Could not read JS file: \(rawPath)", [])
                }
                codeToRun = source
                entryLabel = target.rel
            } else {
                codeToRun = invocation.arguments["code"] ?? invocation.rawBody
                entryLabel = "agent_inline.js"
            }
            guard !codeToRun.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Empty JavaScript code.", [])
            }
            let res = await runner.executeCodeSnapshot(
                code: codeToRun,
                language: .javascript,
                fileName: entryLabel,
                stdin: "",
                sshService: nil,
                projectRoot: workspace.rootURL,
                entryPath: entryLabel,
                bypassCache: true
            )
            return (!res.failed, "[\(res.backend) • \(res.durationMs)ms]\n\(res.output)", [])

        case .runLocalSQL:
            let sqlText: String
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                guard let target = resolveSafeFile(rawPath, workspace: workspace),
                      let source = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    return (false, "Could not read SQL file: \(rawPath)", [])
                }
                sqlText = source
            } else {
                sqlText = invocation.arguments["sql"] ?? invocation.rawBody
            }
            guard !sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Empty SQL script.", [])
            }
            let dbArg = (invocation.arguments["database"] ?? ":memory:").trimmingCharacters(in: .whitespacesAndNewlines)
            let dbPath: String
            if dbArg.isEmpty || dbArg == ":memory:" {
                dbPath = ":memory:"
            } else if let targetDB = resolveSafeFile(dbArg, workspace: workspace) {
                dbPath = targetDB.url.path
            } else {
                return (false, "Invalid or restricted SQLite database path: \(dbArg)", [])
            }
            let cancelFlag = AgentCancelFlag()
            let sqlResult = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) {
                    SQLiteRunnerCore.execute(
                        sql: sqlText,
                        databasePath: dbPath,
                        timeoutSeconds: 6.0,
                        maxRowsPerQuery: 200,
                        isCancelled: { cancelFlag.isCancelled }
                    )
                }.value
            } onCancel: {
                cancelFlag.cancel()
            }
            return (!sqlResult.failed, "[SQLite3 • \(sqlResult.statementsExecuted) stmt(s) • \(sqlResult.rowsReturned) row(s)]\n\(sqlResult.output)", [])

        case .runSSHCommand:
            let cmd = (invocation.arguments["command"] ?? invocation.rawBody).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { return (false, "Empty SSH command.", []) }
            guard sshService.isConnected else {
                return (false, "No VPS SSH connection active. Connect a VPS in Connections Hub first.", [])
            }
            if let result = await projectAgent.runTest(command: cmd, workspace: workspace, ssh: sshService) {
                return (result.exitCode == 0, "Exit \(result.exitCode)\n\(result.evidence)", [])
            }
            return (false, projectAgent.errorMessage ?? "SSH command did not run.", [])

        case .triggerTheosBuild:
            guard let theosService else {
                return (false, "Theos build service is unavailable in this context.", [])
            }
            guard !theosService.isBuilding else {
                return (false, "A Theos build is already in progress.", [])
            }
            let projectRoot = theosService.resolveTheosProjectRoot(
                activeFileURL: workspace.activeTab?.fileURL,
                workspaceRoot: workspace.rootURL
            ) ?? workspace.rootURL
            guard theosService.isTheosWorkspace(projectRoot) else {
                return (false, "Current workspace does not appear to be a Theos tweak project (missing Makefile / control / .x/.xm).", [])
            }
            guard workspace.saveAllTabs() else {
                return (false, "Could not save open tabs before starting Theos build.", [])
            }
            let prevClean = theosService.cleanBuildOnServer
            if (invocation.arguments["clean"] ?? "").lowercased() == "true" {
                theosService.cleanBuildOnServer = true
            }
            theosService.startBuild(
                workspaceRoot: projectRoot,
                sshService: sshService,
                runner: runner,
                workspace: workspace,
                onWorkspaceChanged: { workspace.reloadTree() }
            )
            let deadline = Date().addingTimeInterval(180)
            while theosService.isBuilding {
                if Task.isCancelled || self.activeRunID != runID {
                    theosService.cancelBuild()
                    theosService.cleanBuildOnServer = prevClean
                    return (false, "Theos build cancelled.", [])
                }
                if Date() > deadline {
                    theosService.cancelBuild()
                    theosService.cleanBuildOnServer = prevClean
                    return (false, "Theos build timed out after 180s.", [])
                }
                do {
                    try await Task.sleep(nanoseconds: 300_000_000)
                } catch {
                    theosService.cancelBuild()
                    theosService.cleanBuildOnServer = prevClean
                    return (false, "Theos build interrupted.", [])
                }
            }
            theosService.cleanBuildOnServer = prevClean
            let log = theosService.buildLog
            let status = theosService.buildStatusText
            let artifactNames = theosService.downloadedArtifacts.map(\.name)
            let errorLines = log
                .components(separatedBy: "\n")
                .filter { line in
                    let low = line.lowercased()
                    return low.contains(": error:") || low.contains("fatal error:") || low.contains("ld: ") || low.contains("make: ***")
                }
            let statusLow = status.lowercased()
            let failed = !errorLines.isEmpty
                || statusLow.contains("lỗi")
                || statusLow.contains("thất bại")
                || statusLow.contains("huỷ")
                || statusLow.contains("fail")
                || statusLow.contains("error")
            var summary = "Theos Build Status: \(status)"
            if !artifactNames.isEmpty {
                summary += "\nArtifacts: \(artifactNames.joined(separator: ", "))"
            }
            if !errorLines.isEmpty {
                summary += "\nCompiler Errors:\n" + errorLines.prefix(25).joined(separator: "\n")
            }
            summary += "\n\nLog tail:\n" + String(log.suffix(3500))
            return (!failed, summary, [])

        case .gitStatus:
            guard let gitService else { return (false, "Git service unavailable.", []) }
            await gitService.refreshStatus(workspaceRoot: workspace.rootURL, sshService: sshService)
            let changed = gitService.changedFiles
                .filter { !AgentContextSecretGuard.isSensitivePath($0.relativePath) }
                .map { "[\($0.statusBadge)] \($0.relativePath)" }
            let header = "Branch: \(gitService.currentBranch) • Changed: \(changed.count)"
            return (true, changed.isEmpty ? "\(header)\nWorking tree clean." : "\(header)\n" + changed.prefix(80).joined(separator: "\n"), [])

        case .gitDiff:
            guard let gitService else { return (false, "Git service unavailable.", []) }
            if let rawPath = invocation.arguments["path"], !rawPath.isEmpty {
                guard let safe = resolveSafeFile(rawPath, workspace: workspace) else {
                    return (false, "Invalid, symlinked, or sensitive path blocked by SecretGuard: \(rawPath)", [])
                }
                let preview = gitService.diffPreview(for: safe.rel, workspaceRoot: workspace.rootURL)
                return (true, preview.isEmpty ? "No diff for \(safe.rel)." : preview, [])
            }
            let safeChanged = gitService.changedFiles.filter { item in
                !AgentContextSecretGuard.isSensitivePath(item.relativePath)
                    && !Self.hasSymlinkInRelativeChain(item.relativePath, under: workspace.rootURL)
            }
            let summaries = safeChanged.prefix(8).map { item -> String in
                let d = gitService.diffPreview(for: item.relativePath, workspaceRoot: workspace.rootURL)
                return "--- \(item.relativePath) ---\n\(String(d.prefix(1200)))"
            }
            return (true, summaries.isEmpty ? "Working tree clean." : summaries.joined(separator: "\n\n"), [])

        case .gitCommit:
            guard let gitService else { return (false, "Git service unavailable.", []) }
            let msg = (invocation.arguments["message"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !msg.isEmpty else { return (false, "Missing 'message' argument for git_commit.", []) }
            var selectedSet: Set<String>? = nil
            if let rawPaths = invocation.arguments["paths"], !rawPaths.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let items = OnDeviceAgentPolicyEvaluator.parsePathList(from: rawPaths)
                    .map { Self.normalizeRelativePath($0) }
                    .filter { !$0.isEmpty }
                for item in items {
                    guard resolveSafeFile(item, workspace: workspace) != nil else {
                        return (false, "Unsafe or sensitive path rejected for commit: \(item)", [])
                    }
                }
                selectedSet = Set(items)
            }
            await gitService.commitAll(
                message: msg,
                workspaceRoot: workspace.rootURL,
                sshService: sshService,
                selectedPaths: selectedSet
            )
            let banner = gitService.statusBanner
            let blocked = !gitService.lastSecretGuardFindings.isEmpty
            return (!blocked, banner.isEmpty ? "Commit completed." : banner, [])

        case .webFetchDocs:
            let rawURL = (invocation.arguments["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL(rawURL),
                  let url = URL(string: rawURL) else {
                return (false, "Blocked unsafe or non-public HTTPS URL (SSRF guard): \(rawURL)", [])
            }
            return await fetchPublicDocs(url: url)

        case .webSearch:
            let rawQuery = invocation.arguments["query"] ?? invocation.rawBody
            let maxResults = max(1, min(5, Int(invocation.arguments["max_results"] ?? "5") ?? 5))
            let result = await executeWebSearch(query: rawQuery, maxResults: maxResults)
            return (result.ok, result.summary, [])

        case .grepRegex:
            let pattern = (invocation.arguments["pattern"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty else {
                return (false, "Missing 'pattern' argument for grep_regex.", [])
            }
            let globArg = invocation.arguments["glob"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveGlob = (globArg?.isEmpty == false) ? globArg : nil
            let caseSensitive = Self.parseBoolArg(invocation.arguments["case_sensitive"], default: false)
            let contextLines = max(0, min(3, Int(invocation.arguments["context_lines"] ?? "1") ?? 1))
            let maxMatches = max(1, min(100, Int(invocation.arguments["max_matches"] ?? "40") ?? 40))

            let files = workspace.flattenFiles(in: workspace.fileTree)
            var collected: [(path: String, content: String)] = []
            collected.reserveCapacity(min(files.count, 200))
            for fileURL in files {
                if Task.isCancelled || collected.count >= 200 { break }
                let rel = workspace.relativePath(for: fileURL)
                if let g = effectiveGlob, !AgentToolkitV3Core.matchGlob(rel, pattern: g) { continue }
                guard let safe = resolveSafeFile(rel, workspace: workspace),
                      let text = readLiveText(url: safe.url, workspace: workspace, maxBytes: 256 * 1024) else {
                    continue
                }
                collected.append((path: safe.rel, content: text))
            }

            do {
                let hits = try AgentToolkitV3Core.grepRegex(
                    files: collected,
                    pattern: pattern,
                    glob: effectiveGlob,
                    caseSensitive: caseSensitive,
                    contextLines: contextLines,
                    maxMatches: maxMatches
                )
                guard !hits.isEmpty else {
                    return (true, "No regex matches for /\(pattern)/ across \(collected.count) file(s).", [])
                }
                let formatted = hits.map { hit -> String in
                    if contextLines > 0 && !hit.contextLines.isEmpty {
                        let ctx = hit.contextLines.map { "  \(String($0.prefix(160)))" }.joined(separator: "\n")
                        return "• \(hit.path):\(hit.line)\n\(ctx)"
                    }
                    return "\(hit.path):\(hit.line): \(String(hit.matchedLine.trimmingCharacters(in: .whitespaces).prefix(160)))"
                }.joined(separator: "\n")
                return (true, "Matched \(hits.count) hit(s) for /\(pattern)/:\n\(formatted)", [])
            } catch {
                return (false, "Invalid regex pattern '\(pattern)': \(error.localizedDescription)", [])
            }

        case .getFileOutline:
            guard let rawPath = invocation.arguments["path"],
                  let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            guard let text = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                return (false, "Could not read UTF-8 text file (missing, binary, or >512 KiB): \(target.rel)", [])
            }
            let symbols = AgentToolkitV3Core.extractFileOutline(
                content: text,
                fileExtension: target.url.pathExtension
            )
            guard !symbols.isEmpty else {
                return (true, "No structural outline symbols detected in \(target.rel).", [])
            }
            let lines = symbols.map { sym -> String in
                let rangeLabel = sym.startLine == sym.endLine ? "L\(sym.startLine)" : "L\(sym.startLine)–L\(sym.endLine)"
                return "\(rangeLabel) \(sym.kind) \(sym.signature)"
            }
            return (true, "Outline for \(target.rel) (\(symbols.count) symbol(s)):\n" + lines.joined(separator: "\n"), [])

        case .readMultipleFiles:
            let rawPaths = invocation.arguments["paths"] ?? invocation.rawBody
            let specs = OnDeviceAgentPolicyEvaluator.parsePathList(from: rawPaths)
            guard !specs.isEmpty else {
                return (false, "Missing 'paths' argument for read_multiple_files.", [])
            }
            let maxLinesPerFile = max(10, min(250, Int(invocation.arguments["max_lines_per_file"] ?? "120") ?? 120))
            let cappedSpecs = Array(specs.prefix(5))
            var sections: [String] = []
            for spec in cappedSpecs {
                let parsed = OnDeviceAgentPolicyEvaluator.splitPathAndLineRange(spec)
                guard let target = resolveSafeFile(parsed.path, workspace: workspace) else {
                    sections.append("=== \(parsed.path) ===\n[Error: Invalid or restricted file path]")
                    continue
                }
                guard let text = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    sections.append("=== \(target.rel) ===\n[Error: Could not read UTF-8 text file (missing, binary, or >512 KiB)]")
                    continue
                }
                let allLines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
                let total = allLines.count
                let start = max(1, parsed.startLine ?? 1)
                guard total > 0, start <= total else {
                    sections.append("=== \(target.rel) ===\n(EOF: requested line \(start), file has \(total) line(s))")
                    continue
                }
                let defaultEnd = min(total, start + maxLinesPerFile - 1)
                let requestedEnd = parsed.endLine ?? defaultEnd
                let end = min(total, max(start, min(requestedEnd, start + 249)))
                let slice = (start...end).map { ln in "\(ln): \(allLines[ln - 1])" }.joined(separator: "\n")
                sections.append("=== \(target.rel) (lines \(start)-\(end) of \(total)) ===\n\(slice)")
            }
            if specs.count > 5 {
                sections.append("(Capped at 5 files per call; \(specs.count - 5) additional path(s) omitted.)")
            }
            return (true, sections.joined(separator: "\n\n"), [])

        case .applyUnifiedDiff:
            guard let rawPath = invocation.arguments["path"],
                  let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                return (false, "Cannot edit read-only large file: \(target.rel)", [])
            }
            guard workspace.saveAllTabs() else {
                return (false, "Could not save open editor tabs before applying diff to \(target.rel).", [])
            }
            let diffText = invocation.arguments["diff"] ?? invocation.rawBody
            guard !diffText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Missing 'diff' argument for apply_unified_diff.", [])
            }
            let diskSnapshot = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024)
            let fileExistsOnDisk = FileManager.default.fileExists(atPath: target.url.path)
            let isPureCreateDiff = diskSnapshot == nil && !fileExistsOnDisk && diffText.contains("@@ -0,0")
            guard let original = diskSnapshot ?? (isPureCreateDiff ? "" : nil) else {
                return (false, "Target file not found or unreadable: \(target.rel)", [])
            }
            let applied = AgentToolkitV3Core.applyUnifiedDiff(original: original, diffText: diffText)
            guard applied.failedHunks == 0 && applied.appliedHunks > 0 else {
                return (false, "Unified diff rejected for \(target.rel): \(applied.errorSummary ?? "Hunk alignment failed.")", [])
            }
            let change = ProjectFileChange(path: target.rel, before: diskSnapshot, after: applied.updatedContent)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Agent Diff \(target.rel)", workspace: workspace)
                let (_, added, removed) = BoundedLineDiff.preview(oldText: original, newText: applied.updatedContent)
                return (true, "Applied unified diff to \(target.rel) (\(applied.appliedHunks) hunk(s), +\(added)/-\(removed) lines, checkpoint saved).", [target.rel])
            } catch {
                return (false, "Checkpoint write failed: \(error.localizedDescription)", [])
            }

        case .batchReplaceInProject:
            let search = invocation.arguments["search"] ?? ""
            guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (false, "Missing non-empty 'search' argument for batch_replace_in_project.", [])
            }
            let replacement = invocation.arguments["replacement"] ?? ""
            let isRegex = Self.parseBoolArg(invocation.arguments["is_regex"], default: false)
            let caseSensitive = Self.parseBoolArg(invocation.arguments["case_sensitive"], default: true)
            let dryRun = Self.parseBoolArg(invocation.arguments["dry_run"], default: false)
            let maxFiles = max(1, min(60, Int(invocation.arguments["max_files"] ?? "25") ?? 25))
            let globArg = invocation.arguments["glob"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveGlob = (globArg?.isEmpty == false) ? globArg : nil

            if !dryRun {
                guard workspace.saveAllTabs() else {
                    return (false, "Could not save open editor tabs before batch_replace_in_project.", [])
                }
            }

            let files = workspace.flattenFiles(in: workspace.fileTree)
            var collected: [(path: String, content: String)] = []
            var originalByPath: [String: String] = [:]
            for fileURL in files {
                if Task.isCancelled || collected.count >= 250 { break }
                let rel = workspace.relativePath(for: fileURL)
                if let g = effectiveGlob, !AgentToolkitV3Core.matchGlob(rel, pattern: g) { continue }
                guard let safe = resolveSafeFile(rel, workspace: workspace),
                      !isReadOnlyLargeOpenTab(url: safe.url, workspace: workspace),
                      let text = readLiveText(url: safe.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    continue
                }
                collected.append((path: safe.rel, content: text))
                originalByPath[safe.rel] = text
            }

            do {
                let matches = try AgentToolkitV3Core.batchReplace(
                    files: collected,
                    search: search,
                    replacement: replacement,
                    isRegex: isRegex,
                    glob: effectiveGlob,
                    caseSensitive: caseSensitive,
                    maxFiles: maxFiles
                )
                guard !matches.isEmpty else {
                    return (true, "No matches found for '\(search)' across \(collected.count) file(s).", [])
                }
                let totalReplacements = matches.reduce(0) { $0 + $1.replacementCount }
                if dryRun {
                    let preview = matches.map { "- \($0.path): \($0.replacementCount) replacement(s)" }.joined(separator: "\n")
                    return (true, "Dry-run preview: \(totalReplacements) replacement(s) across \(matches.count) file(s) (no files modified):\n\(preview)", [])
                }

                let changes: [ProjectFileChange] = matches.map { m in
                    ProjectFileChange(path: m.path, before: originalByPath[m.path], after: m.updatedContent)
                }
                try await projectAgent.applyVPSChanges(changes, label: "Agent Batch Replace (\(changes.count) files)", workspace: workspace)
                let summaryLines = matches.map { "- \($0.path) (\($0.replacementCount))" }.joined(separator: "\n")
                return (true, "Applied \(totalReplacements) replacement(s) across \(changes.count) file(s) in 1 atomic checkpoint:\n\(summaryLines)", changes.map(\.path))
            } catch {
                return (false, "Batch replace failed: \(error.localizedDescription)", [])
            }

        case .undoLastCheckpoint:
            let appliedCheckpoints = projectAgent.checkpoints.filter { $0.state == .applied || $0.state == .recoveryRequired }
            let targetSummary: ProjectCheckpointSummary? = {
                for cpID in lastRunCheckpointIDs {
                    if let match = appliedCheckpoints.first(where: { $0.id == cpID }) {
                        return match
                    }
                }
                return appliedCheckpoints.first ?? projectAgent.checkpoints.first
            }()
            guard let targetCP = targetSummary else {
                return (false, "No workspace Checkpoint available to undo.", [])
            }
            guard targetCP.state != .restored else {
                return (false, "Checkpoint '\(targetCP.label)' has already been restored.", [])
            }
            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else {
                return (false, "Checkpoint rollback skipped: another workspace checkpoint operation is currently in progress.", [])
            }
            guard workspace.saveAllTabs() else {
                return (false, "Checkpoint rollback failed: could not save open editor tabs before restoring '\(targetCP.label)'.", [])
            }
            projectAgent.errorMessage = nil
            await projectAgent.restore(targetCP.id, workspace: workspace, ai: aiService)
            if let err = projectAgent.errorMessage, !err.isEmpty {
                return (false, "Checkpoint rollback failed: \(err)", [])
            }
            let updatedCP = projectAgent.checkpoints.first(where: { $0.id == targetCP.id })
            guard updatedCP?.state == .restored else {
                return (false, "Checkpoint rollback did not complete for '\(targetCP.label)' (workspace state unchanged).", [])
            }
            lastRunCheckpointIDs.removeAll { $0 == targetCP.id }
            semanticIndexMutationEpoch &+= 1
            semanticIndexCache = nil
            return (true, "Restored checkpoint '\(targetCP.label)' (\(targetCP.count) file(s)). Workspace tabs and file tree synced.", [])

        case .inspectLivePreview:
            guard let telemetry = Self.livePreviewTelemetryProvider?() else {
                return (true, "Live Preview telemetry unavailable (Live Server not initialized or preview panel closed).", [])
            }
            var lines: [String] = [
                "Live Server Status: \(telemetry.isRunning ? "RUNNING" : "STOPPED")",
                "URL: \(telemetry.url ?? "(none)")",
                "Port: \(telemetry.port.map(String.init) ?? "(none)")"
            ]
            if telemetry.consoleErrors.isEmpty {
                lines.append("F12 JS Console Errors: (none)")
            } else {
                lines.append("F12 JS Console Errors (\(telemetry.consoleErrors.count)):\n" + telemetry.consoleErrors.suffix(20).map { "- \($0)" }.joined(separator: "\n"))
            }
            if telemetry.networkErrors.isEmpty {
                lines.append("Failed Network Requests: (none)")
            } else {
                lines.append("Failed Network Requests (\(telemetry.networkErrors.count)):\n" + telemetry.networkErrors.suffix(20).map { "- \($0)" }.joined(separator: "\n"))
            }
            return (true, lines.joined(separator: "\n"), [])

        case .runHTTPRequest:
            let rawURL = (invocation.arguments["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let telemetry = Self.livePreviewTelemetryProvider?()
            let livePort = (telemetry?.isRunning == true) ? telemetry?.port : nil
            guard AgentToolkitV3Core.isAllowedAgentHTTPURL(rawURL, allowedLiveServerPort: livePort),
                  let url = URL(string: rawURL) else {
                return (false, "Blocked unsafe HTTP URL (SSRF guard): \(rawURL)", [])
            }
            let rawMethod = (invocation.arguments["method"] ?? "GET").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let method = rawMethod.isEmpty ? "GET" : rawMethod
            return await executeAgentHTTPRequest(
                url: url,
                method: method,
                headersJSON: invocation.arguments["headers"],
                body: invocation.arguments["body"],
                allowedLiveServerPort: livePort
            )

        case .gitLog, .gitLogAndBranch:
            let limit = max(1, min(30, Int(invocation.arguments["limit"] ?? "15") ?? 15))
            let includeConflicts = Self.parseBoolArg(invocation.arguments["include_conflicts"], default: true)
            var sections: [String] = []
            var fetchedFromSSH = false

            if sshService.isConnected, let remoteDir = sshService.remoteDirectoryBound(to: workspace.rootURL) {
                let branchRes = await sshService.executeGitCommandOnVPS(["branch", "--show-current"], in: remoteDir, timeoutSeconds: 15)
                let logRes = await sshService.executeGitCommandOnVPS(["log", "-n", "\(limit)", "--oneline"], in: remoteDir, timeoutSeconds: 15)
                if branchRes.exitCode == 0 || logRes.exitCode == 0 {
                    fetchedFromSSH = true
                    let branch = branchRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    sections.append("Branch (VPS): \(branch.isEmpty ? "(detached)" : branch)")
                    let logOut = logRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    sections.append("Recent Commits (last \(limit)):\n" + (logOut.isEmpty ? "(no commits)" : logOut))
                }
            }

            if !fetchedFromSSH {
                if let gitService {
                    if gitService.commits.isEmpty {
                        await gitService.refreshStatus(workspaceRoot: workspace.rootURL, sshService: sshService)
                    }
                    sections.append("Branch: \(gitService.currentBranch) • Changed files: \(gitService.changedFiles.count)")
                    let formatter = ISO8601DateFormatter()
                    let commitLines = gitService.commits.prefix(limit).map { c in
                        "[\(String(c.id.prefix(8)))] \(formatter.string(from: c.timestamp)) • \(c.message)"
                    }
                    sections.append("Recent Commits:\n" + (commitLines.isEmpty ? "(no local commits recorded yet)" : commitLines.joined(separator: "\n")))
                } else {
                    sections.append("Git service unavailable.")
                }
            }

            if includeConflicts {
                // Scan workspace files for Git merge conflict markers
                var conflictedFiles: [String] = []
                let files = workspace.flattenFiles(in: workspace.fileTree)
                for fileURL in files.prefix(150) {
                    let rel = workspace.relativePath(for: fileURL)
                    if AgentContextSecretGuard.isSensitivePath(rel) { continue }
                    if Self.hasSymlinkInRelativeChain(rel, under: workspace.rootURL) { continue }
                    if let text = readLiveText(url: fileURL, workspace: workspace, maxBytes: 256 * 1024),
                       GitMergeConflictCore.hasConflictMarkers(text) {
                        conflictedFiles.append(rel)
                        if conflictedFiles.count >= 25 { break }
                    }
                }
                if conflictedFiles.isEmpty {
                    sections.append("Merge Conflicts: none detected.")
                } else {
                    sections.append("Merge Conflicts (\(conflictedFiles.count) file(s)):\n" + conflictedFiles.map { "- \($0)" }.joined(separator: "\n"))
                }
            }
            return (true, sections.joined(separator: "\n\n"), [])

        case .resolveMergeConflict:
            guard let rawPath = invocation.arguments["path"],
                  let target = resolveSafeFile(rawPath, workspace: workspace) else {
                return (false, "Invalid or restricted file path.", [])
            }
            guard !isReadOnlyLargeOpenTab(url: target.url, workspace: workspace) else {
                return (false, "Cannot edit read-only large file: \(target.rel)", [])
            }
            guard let liveText = readLiveText(url: target.url, workspace: workspace, maxBytes: 1024 * 1024) else {
                return (false, "Could not read file: \(target.rel)", [])
            }
            let modeArg = (invocation.arguments["mode"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let choiceArg = (invocation.arguments["choice"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            let parsedLive = GitMergeConflictCore.parse(liveText)
            guard !parsedLive.conflicts.isEmpty else {
                return (true, "No Git merge conflict markers found in \(target.rel).", [])
            }

            if modeArg == "inspect" || (modeArg.isEmpty && choiceArg.isEmpty) {
                let hunkSummaries = parsedLive.conflicts.map { block -> String in
                    let curLabel = block.currentLabel.isEmpty ? "CURRENT" : block.currentLabel
                    let incLabel = block.incomingLabel.isEmpty ? "INCOMING" : block.incomingLabel
                    return """
                    Conflict #\(block.index) (lines \(block.startLine)–\(block.endLine)): \(curLabel) vs \(incLabel)
                    --- CURRENT ---
                    \(String(block.currentContent.prefix(400)))
                    --- INCOMING ---
                    \(String(block.incomingContent.prefix(400)))
                    """
                }.joined(separator: "\n\n")
                return (true, "Found \(parsedLive.conflicts.count) conflict(s) in \(target.rel):\n\n\(hunkSummaries)", [])
            }

            let resolvedChoice: MergeConflictChoice
            switch choiceArg {
            case "keep_current", "keepcurrent", "current", "ours":
                resolvedChoice = .keepCurrent
            case "keep_incoming", "keepincoming", "incoming", "theirs":
                resolvedChoice = .keepIncoming
            case "keep_both", "keepboth", "both":
                resolvedChoice = .keepBoth
            case "custom":
                resolvedChoice = .custom
            default:
                return (false, "Invalid 'choice' ('\(choiceArg)'). Use keep_current, keep_incoming, keep_both, or custom.", [])
            }

            let customContent = invocation.arguments["custom_content"] ?? invocation.rawBody
            if resolvedChoice == .custom && invocation.arguments["custom_content"] == nil && invocation.rawBody.isEmpty {
                return (false, "Choice 'custom' requires a 'custom_content' argument.", [])
            }

            guard workspace.saveAllTabs() else {
                return (false, "Could not save open editor tabs before resolving conflict in \(target.rel).", [])
            }
            guard let diskText = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024) else {
                return (false, "Target file unreadable on disk: \(target.rel)", [])
            }
            var doc = GitMergeConflictCore.parse(diskText)
            guard !doc.conflicts.isEmpty else {
                return (true, "No merge conflicts remained in \(target.rel).", [])
            }

            if let rawIdx = invocation.arguments["conflict_index"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawIdx.isEmpty {
                guard let idx = Int(rawIdx), idx >= 0 && idx < doc.conflicts.count else {
                    return (false, "Invalid conflict_index '\(rawIdx)' (file has \(doc.conflicts.count) conflict(s), 0-based).", [])
                }
                doc.conflicts[idx].choice = resolvedChoice
                if resolvedChoice == .custom {
                    doc.conflicts[idx].customResolution = customContent
                }
            } else {
                for i in doc.conflicts.indices {
                    doc.conflicts[i].choice = resolvedChoice
                    if resolvedChoice == .custom {
                        doc.conflicts[i].customResolution = customContent
                    }
                }
            }

            let resolvedOutput = GitMergeConflictCore.applyResolutions(in: doc)
            let change = ProjectFileChange(path: target.rel, before: diskText, after: resolvedOutput)
            do {
                try await projectAgent.applyVPSChanges([change], label: "Resolve Conflict \(target.rel)", workspace: workspace)
                return (true, "Resolved conflict(s) in \(target.rel) using '\(choiceArg)' (remaining unresolved: \(doc.unresolvedCount), checkpoint saved).", [target.rel])
            } catch {
                return (false, "Failed to save resolved conflict: \(error.localizedDescription)", [])
            }

        case .inspectBuildErrors:
            var parts: [String] = []
            if let providerText = Self.latestBuildDiagnosticsProvider?().trimmingCharacters(in: .whitespacesAndNewlines),
               !providerText.isEmpty {
                parts.append("Latest Build Diagnostics:\n\(String(providerText.prefix(2500)))")
            }
            if let theosService {
                let status = theosService.buildStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
                let errLines = theosService.buildLog
                    .components(separatedBy: "\n")
                    .filter { line in
                        let low = line.lowercased()
                        return low.contains(": error:") || low.contains("fatal error:") || low.contains("ld: ") || low.contains("make: ***")
                    }
                if !errLines.isEmpty {
                    parts.append("Theos Build Errors (\(status)):\n" + errLines.prefix(25).joined(separator: "\n"))
                }
            }
            let liveConsole = runner.consoleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            let consoleSource = liveConsole.isEmpty ? lastConsoleOutput : liveConsole
            let consoleTrimmed = consoleSource.trimmingCharacters(in: .whitespacesAndNewlines)
            if !consoleTrimmed.isEmpty {
                parts.append("Latest Console Output:\n\(String(consoleTrimmed.suffix(2000)))")
            }
            let diagTrimmed = diagnosticsSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !diagTrimmed.isEmpty {
                parts.append("Workspace Diagnostics:\n\(String(diagTrimmed.prefix(2000)))")
            } else if let intelligence, !intelligence.diagnostics.isEmpty, let tab = workspace.activeTab {
                let rel = workspace.relativePath(for: tab.fileURL)
                let canon = WorkspaceManager.canonicalPath(tab.fileURL)
                if !AgentContextSecretGuard.isSensitivePath(rel)
                    && !AgentContextSecretGuard.isSensitivePath(canon) {
                    let lines = intelligence.diagnostics.prefix(25).map { d in
                        "\(rel):\(d.line):\(d.column) [\(d.severity.rawValue)] \(d.message)"
                    }
                    parts.append("Active File Diagnostics:\n" + lines.joined(separator: "\n"))
                }
            }
            return (true, parts.isEmpty ? "No build or syntax errors detected." : parts.joined(separator: "\n\n"), [])

        case .runTests, .runProjectTests:
            let explicitPath = (invocation.arguments["path"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let explicitCmd = (invocation.arguments["command"] ?? invocation.rawBody).trimmingCharacters(in: .whitespacesAndNewlines)

            // 1. Offline QuickJS / SQLite test file execution when a local .js/.sql file path is provided
            if !explicitPath.isEmpty {
                guard let target = resolveSafeFile(explicitPath, workspace: workspace),
                      let source = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                    return (false, "Could not read local test file: \(explicitPath)", [])
                }
                let ext = target.url.pathExtension.lowercased()
                if ext == "js" || ext == "mjs" || ext == "cjs" {
                    let res = await runner.executeCodeSnapshot(
                        code: source,
                        language: .javascript,
                        fileName: target.rel,
                        stdin: "",
                        sshService: nil,
                        projectRoot: workspace.rootURL,
                        entryPath: target.rel,
                        bypassCache: true
                    )
                    return (!res.failed, "Local QuickJS Test (\(target.rel)) • Exit \(res.failed ? 1 : 0) • \(res.durationMs)ms\n\(String(res.output.suffix(4000)))", [])
                } else if ext == "sql" {
                    let cancelFlag = AgentCancelFlag()
                    let sqlResult = await withTaskCancellationHandler {
                        await Task.detached(priority: .userInitiated) {
                            SQLiteRunnerCore.execute(
                                sql: source,
                                databasePath: ":memory:",
                                timeoutSeconds: 6.0,
                                maxRowsPerQuery: 200,
                                isCancelled: { cancelFlag.isCancelled }
                            )
                        }.value
                    } onCancel: {
                        cancelFlag.cancel()
                    }
                    return (!sqlResult.failed, "Local SQLite Test (\(target.rel)) • Exit \(sqlResult.failed ? 1 : 0) • \(sqlResult.statementsExecuted) stmt(s)\n\(String(sqlResult.output.suffix(4000)))", [])
                }
            }

            // 2. SSH VPS test suite execution (pytest / npm test / swift test / cargo test / go test)
            let detectedCmd: String = {
                if !explicitCmd.isEmpty { return explicitCmd }
                let snapCmd = AgentTestSnapshot.suggestedCommand(root: workspace.rootURL)
                if !snapCmd.isEmpty { return snapCmd }
                return ProjectTestPresets.detect(in: workspace.rootURL).first?.command ?? ""
            }()

            if sshService.isConnected {
                guard !detectedCmd.isEmpty else {
                    return (false, "Could not auto-detect a project test command. Pass 'command' (e.g. 'pytest -q', 'npm test', 'swift test') or a local .js/.sql 'path'.", [])
                }
                if let result = await projectAgent.runTest(command: detectedCmd, workspace: workspace, ssh: sshService) {
                    let statusTag = result.exitCode == 0 ? "PASSED" : "FAILED"
                    return (
                        result.exitCode == 0,
                        "Test Command: \(detectedCmd)\nExit Code: \(result.exitCode) (\(statusTag))\n\n\(String(result.evidence.suffix(4000)))",
                        []
                    )
                }
                return (false, projectAgent.errorMessage ?? "SSH test command failed to execute.", [])
            }

            // 3. Offline fallback: auto-discover a local .js or .sql test file if SSH is disconnected
            let candidateFiles = workspace.flattenFiles(in: workspace.fileTree)
            if let localJSTest = candidateFiles.first(where: { url in
                let name = url.lastPathComponent.lowercased()
                return name == "test.js" || name == "tests.js" || name.hasSuffix(".test.js") || name.hasSuffix(".spec.js")
            }), let safe = resolveSafeFile(workspace.relativePath(for: localJSTest), workspace: workspace),
               let source = readLiveText(url: safe.url, workspace: workspace, maxBytes: 512 * 1024) {
                let res = await runner.executeCodeSnapshot(
                    code: source,
                    language: .javascript,
                    fileName: safe.rel,
                    stdin: "",
                    sshService: nil,
                    projectRoot: workspace.rootURL,
                    entryPath: safe.rel,
                    bypassCache: true
                )
                return (!res.failed, "Offline QuickJS Test (\(safe.rel)) • Exit \(res.failed ? 1 : 0) • \(res.durationMs)ms\n\(String(res.output.suffix(4000)))", [])
            }

            let hintCmd = detectedCmd.isEmpty ? "project tests" : "'\(detectedCmd)'"
            return (false, "No SSH VPS connected to run \(hintCmd), and no offline .js/.sql test file found. Connect an SSH VPS or pass a local .js/.sql 'path'.", [])

        case .updateAgentTodo:
            let rawTodos = invocation.arguments["todos"] ?? invocation.arguments["items"] ?? invocation.rawBody
            let parsed = AgentToolkitV3Core.parseTodoItems(from: rawTodos)
            liveTodoItems = parsed
            let doneCount = parsed.filter { $0.status == .done }.count
            if let active = parsed.first(where: { $0.status == .inProgress }) {
                liveActivityLabel = active.title
            }
            let lines = parsed.map { item -> String in
                let box: String
                switch item.status {
                case .done: box = "[x]"
                case .inProgress: box = "[~]"
                case .pending: box = "[ ]"
                }
                return "\(box) \(item.title)"
            }
            return (true, "Updated checklist (\(doneCount)/\(parsed.count) done):\n" + (lines.isEmpty ? "(empty)" : lines.joined(separator: "\n")), [])

        case .delegateExplore:
            let question = (invocation.arguments["question"] ?? invocation.arguments["query"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else {
                return (false, "Missing 'question' argument for delegate_explore.", [])
            }
            let focusDir = Self.normalizeRelativePath(invocation.arguments["directory"] ?? "")
            let focusFiles = OnDeviceAgentPolicyEvaluator.parsePathList(from: invocation.arguments["focus_files"] ?? "")
            return await runReadOnlyExploreSubAgent(
                question: question,
                directory: focusDir,
                focusFiles: focusFiles,
                runID: runID,
                workspace: workspace,
                runner: runner,
                projectAgent: projectAgent,
                sshService: sshService,
                gitService: gitService,
                intelligence: intelligence,
                theosService: theosService,
                lastConsoleOutput: lastConsoleOutput,
                diagnosticsSummary: diagnosticsSummary,
                aiService: aiService
            )

        case .saveProjectMemory:
            let rawNote = (invocation.arguments["note"] ?? invocation.arguments["content"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawNote.isEmpty else {
                return (false, "Missing 'note' argument for save_project_memory.", [])
            }
            let category = (invocation.arguments["category"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let formattedNote = category.isEmpty ? rawNote : "[\(category)] \(rawNote)"
            if let err = AIMemoryService.shared.addMemory(
                content: formattedNote,
                scope: .project,
                workspaceRoot: workspace.rootURL
            ) {
                return (false, "Could not save project memory: \(err)", [])
            }
            await projectAgent.record("Project Memory", String(formattedNote.prefix(120)), project: workspace.rootURL)
            return (true, "Saved project memory: \(String(formattedNote.prefix(240)))", [])

        case .mcpTool:
            let qName = (invocation.arguments["qualified_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !qName.isEmpty else {
                return (false, "Missing qualified MCP tool name.", [])
            }
            let rawArgsJSON = (invocation.arguments["arguments_json"] ?? invocation.rawBody)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var argsDict: [String: Any] = [:]
            if !rawArgsJSON.isEmpty,
               let data = rawArgsJSON.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                argsDict = parsed
            }
            do {
                let mcpResult = try await MCPClientService.shared.callTool(qualifiedName: qName, arguments: argsDict)
                let auditStatus = mcpResult.isError ? "error" : "ok"
                await projectAgent.record("MCP Tool", "\(qName) (\(auditStatus))", project: workspace.rootURL)
                let text = mcpResult.contentText.isEmpty ? "(MCP tool returned empty output)" : mcpResult.contentText
                return (!mcpResult.isError, text, [])
            } catch {
                await projectAgent.record("MCP Tool", "\(qName) (failed: \(error.localizedDescription))", project: workspace.rootURL)
                return (false, "MCP tool '\(qName)' failed: \(error.localizedDescription)", [])
            }
        }
    }

    // MARK: - Bounded Read-Only Explore Sub-Agent (`delegate_explore`)

    private func runReadOnlyExploreSubAgent(
        question: String,
        directory: String,
        focusFiles: [String],
        runID: UUID,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        gitService: GitService?,
        intelligence: CodeIntelligenceService?,
        theosService: TheosBuildService?,
        lastConsoleOutput: String,
        diagnosticsSummary: String,
        aiService: AIAgentService
    ) async -> (ok: Bool, output: String, mutatedPaths: [String]) {
        guard let subProfile = aiService.resolvedProfileForIntent(.fastLookupOrCompact) ?? aiService.activeProfile else {
            return (false, "No AI provider configured for delegate_explore.", [])
        }
        guard subProfile.format != .codexAccount else {
            return (false, "delegate_explore is unavailable for Codex SSH bridge profiles.", [])
        }
        let credsRes = await aiService.resolveOutboundCredentials(for: subProfile.id)
        guard case .success(let creds) = credsRes else {
            if case .failure(let err) = credsRes {
                return (false, "delegate_explore credentials failed: \(err.localizedDescription)", [])
            }
            return (false, "delegate_explore credentials unavailable.", [])
        }

        let readOnlyTools: [AgentToolKind] = [
            .listFiles, .readFile, .readMultipleFiles, .searchCode,
            .semanticSearch, .findSymbol, .getFileOutline,
            .gitStatus, .gitDiff, .gitLog
        ]
        let readOnlySet = Set(readOnlyTools)
        let readOnlyNames = readOnlyTools.map(\.rawValue)

        var subSystem = """
        You are a fast, read-only codebase exploration sub-agent inside 3012 IDE.
        Investigate the user's question using ONLY the provided read-only tools, cite exact relative file paths and line numbers, and return a concise answer (under 1,800 characters).
        Never invent file contents or line numbers. When ready, respond directly without tool calls.
        """
        if !directory.isEmpty && directory != "." {
            subSystem += "\nPrioritize subdirectory: `\(directory)`."
        }

        var initialUserParts: [String] = ["Question: \(question)"]
        if !focusFiles.isEmpty {
            initialUserParts.append("Focus files to inspect first: \(focusFiles.prefix(5).joined(separator: ", "))")
        }
        if let cached = semanticIndexCache,
           cached.key.workspaceRootPath == WorkspaceManager.canonicalPath(workspace.rootURL) {
            let map = cached.index.generateRepoMap(maxChars: 1600, focusPaths: Set(focusFiles))
            if !map.isEmpty {
                initialUserParts.append("Repo Map:\n\(map)")
            }
        }

        var subTurns: [AIChatTurn] = [
            AIChatTurn(role: .user, text: initialUserParts.joined(separator: "\n\n"))
        ]
        var finalSummary = ""
        let maxSubTurns = 4

        for _ in 1...maxSubTurns {
            if Task.isCancelled || self.activeRunID != runID {
                return (false, "Cancelled", [])
            }
            let stream = AIProviderClient.streamAgentEvents(
                profile: creds.profile,
                apiKey: creds.apiKey,
                systemPrompt: subSystem,
                history: subTurns,
                tools: readOnlyTools,
                mcpTools: [],
                extraHeaders: creds.extraHeaders,
                reasoningEffort: .fast
            )
            var turnText = ""
            var nativeCalls: [AgentNativeToolCall] = []
            do {
                for try await chunk in stream {
                    if Task.isCancelled || self.activeRunID != runID {
                        return (false, "Cancelled", [])
                    }
                    switch chunk {
                    case .text(let s): turnText += s
                    case .toolCall(let tc): nativeCalls.append(tc)
                    case .thinking, .reasoningSignature, .usage: break
                    }
                }
            } catch {
                if !finalSummary.isEmpty {
                    break
                }
                return (false, "delegate_explore stream failed: \(error.localizedDescription)", [])
            }

            let xmlParsed = OnDeviceAgentToolParser.extract(from: turnText)
            let cleaned = xmlParsed.cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                finalSummary = cleaned
            }

            if nativeCalls.isEmpty && xmlParsed.invocations.isEmpty {
                let answer = finalSummary.isEmpty ? "(No findings returned)" : String(finalSummary.prefix(2000))
                return (true, "[Explore Sub-Agent • \(creds.model)]\n\(answer)", [])
            }

            let hasNative = !nativeCalls.isEmpty
            subTurns.append(AIChatTurn(
                role: .assistant,
                text: turnText,
                toolCalls: hasNative ? nativeCalls : []
            ))

            var nativeResults: [AgentToolResultPayload] = []
            var xmlBlocks: [String] = []
            var executedInSubTurn = 0

            for tc in nativeCalls {
                if executedInSubTurn >= 4 {
                    nativeResults.append(AgentToolResultPayload(
                        callID: tc.id,
                        toolName: tc.name,
                        output: "Deferred: explore sub-agent max 4 tool calls per turn.",
                        isError: true
                    ))
                    continue
                }
                switch tc.toParsedInvocation(allowedToolNames: readOnlyNames) {
                case .valid(let inv):
                    guard readOnlySet.contains(inv.tool),
                          OnDeviceAgentPolicyEvaluator.evaluate(invocation: inv, level: .readOnly) == .allow else {
                        nativeResults.append(AgentToolResultPayload(
                            callID: tc.id,
                            toolName: inv.tool.rawValue,
                            output: "Denied: explore sub-agent is strictly read-only.",
                            isError: true
                        ))
                        continue
                    }
                    executedInSubTurn += 1
                    let res = await runTool(
                        inv,
                        runID: runID,
                        workspace: workspace,
                        runner: runner,
                        projectAgent: projectAgent,
                        sshService: sshService,
                        gitService: gitService,
                        intelligence: intelligence,
                        theosService: theosService,
                        lastConsoleOutput: lastConsoleOutput,
                        diagnosticsSummary: diagnosticsSummary,
                        aiService: aiService
                    )
                    let clipped = AgentToolOutputClipper.clip(res.output, tool: inv.tool, maxChars: 3500)
                    nativeResults.append(AgentToolResultPayload(
                        callID: tc.id,
                        toolName: inv.tool.rawValue,
                        output: clipped,
                        isError: !res.ok
                    ))
                case .unknownTool(let rawName, let suggestions):
                    nativeResults.append(AgentToolResultPayload(
                        callID: tc.id,
                        toolName: rawName,
                        output: "Unknown read-only tool '\(rawName)'. Available: \(suggestions.joined(separator: ", ")).",
                        isError: true
                    ))
                case .invalidJSON(let name, let detail):
                    nativeResults.append(AgentToolResultPayload(
                        callID: tc.id,
                        toolName: name,
                        output: "Invalid JSON for '\(name)': \(detail)",
                        isError: true
                    ))
                }
            }

            if !hasNative {
                for inv in xmlParsed.invocations.prefix(4) {
                    guard readOnlySet.contains(inv.tool),
                          OnDeviceAgentPolicyEvaluator.evaluate(invocation: inv, level: .readOnly) == .allow else {
                        xmlBlocks.append("<tool_result tool=\"\(inv.tool.rawValue)\" status=\"denied\">Read-only sub-agent.</tool_result>")
                        continue
                    }
                    let res = await runTool(
                        inv,
                        runID: runID,
                        workspace: workspace,
                        runner: runner,
                        projectAgent: projectAgent,
                        sshService: sshService,
                        gitService: gitService,
                        intelligence: intelligence,
                        theosService: theosService,
                        lastConsoleOutput: lastConsoleOutput,
                        diagnosticsSummary: diagnosticsSummary,
                        aiService: aiService
                    )
                    let clipped = AgentToolOutputClipper.clip(res.output, tool: inv.tool, maxChars: 3500)
                    xmlBlocks.append("<tool_result tool=\"\(inv.tool.rawValue)\" status=\"\(res.ok ? "ok" : "error")\">\n\(clipped)\n</tool_result>")
                }
            }

            if hasNative {
                subTurns.append(AIChatTurn(role: .user, text: "", toolResults: nativeResults))
            } else {
                subTurns.append(AIChatTurn(
                    role: .user,
                    text: xmlBlocks.joined(separator: "\n\n") + "\n\nProvide a concise cited answer when ready."
                ))
            }
        }

        let fallbackOut = finalSummary.isEmpty
            ? "Explore sub-agent reached its 4-turn limit without a final summary. Inspect key files directly."
            : String(finalSummary.prefix(2000))
        return (true, "[Explore Sub-Agent • \(creds.model)]\n\(fallbackOut)", [])
    }

    private static func inspectExistingTextSnapshotForCheckpoint(
        at url: URL,
        rel: String,
        mustExist: Bool
    ) -> (ok: Bool, snapshot: String?, error: String?) {
        var st = Darwin.stat()
        let existsOnDisk = Darwin.lstat(url.path, &st) == 0
        if !existsOnDisk {
            if mustExist {
                return (false, nil, "File does not exist: \(rel)")
            }
            return (true, nil, nil)
        }
        let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
        if fileType == UInt32(S_IFDIR) {
            return (false, nil, "Target path is a directory, not a regular file: \(rel)")
        }
        guard fileType == UInt32(S_IFREG) else {
            return (false, nil, "Target path is not a regular file (symlinks/special files are not allowed): \(rel)")
        }
        guard let snapshot = TextFileTransaction.readSnapshot(at: url, maxBytes: 2 * 1024 * 1024) else {
            return (false, nil, "Existing file '\(rel)' could not be snapshotted (must be UTF-8 text <= 2 MiB without NUL bytes) for safe checkpoint rollback.")
        }
        return (true, snapshot, nil)
    }

    fileprivate nonisolated static func canonicalIPAddressString(_ rawAddress: String) -> String? {
        var cleaned = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("[") && cleaned.hasSuffix("]") {
            cleaned = String(cleaned.dropFirst().dropLast())
        }
        if let pct = cleaned.firstIndex(of: "%") {
            cleaned = String(cleaned[..<pct])
        }
        guard !cleaned.isEmpty else { return nil }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, cleaned, &addr4) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET, &addr4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                return nil
            }
            return String(cString: buffer)
        }

        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, cleaned, &addr6) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET6, &addr6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                return nil
            }
            return String(cString: buffer).lowercased()
        }

        return nil
    }

    fileprivate nonisolated static func isPublicIPAddressString(_ rawAddress: String) -> Bool {
        guard let canonical = canonicalIPAddressString(rawAddress) else { return false }
        if canonical.contains(":") {
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(canonical)]/")
        }
        return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(canonical)/")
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

    private func executeAgentHTTPRequest(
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

    private func fetchPublicDocs(url: URL) async -> (ok: Bool, output: String, mutatedPaths: [String]) {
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

    // MARK: - Unified System Prompt Builder

    private func buildUnifiedSystemPrompt(
        mode: AgentChatMode,
        workspaceTree: String,
        activeFile: String?,
        permissionLevel: AgentPermissionLevel,
        sshConnected: Bool,
        theosAvailable: Bool,
        enabledTools: [AgentToolKind],
        memoryContext: String,
        savedMemoryContext: String = "",
        workspaceRulesBlock: String,
        customUserInstructions: String,
        semanticContextBlock: String,
        diagnosticsSummary: String,
        lastConsoleOutput: String,
        mcpTools: [MCPToolDescriptor] = [],
        autonomousFixLoopActive: Bool = false
    ) -> String {
        let mcpSummaryBlock: String
        if mcpTools.isEmpty {
            mcpSummaryBlock = ""
        } else {
            let toolList = mcpTools.prefix(40).map { tool -> String in
                let modeTag = tool.readOnlyHint ? "read-only" : "mutating"
                return "`\(tool.qualifiedName)` (\(tool.serverName), \(modeTag))"
            }.joined(separator: ", ")
            mcpSummaryBlock = "\nMCP External Tools: \(toolList)."
        }

        let toolsSummaryBlock: String
        if enabledTools.isEmpty && mcpTools.isEmpty {
            toolsSummaryBlock = "Available Tools: None (direct answer mode)."
        } else {
            let readList = enabledTools.filter(\.isReadOnly).map { "`\($0.rawValue)`" }.joined(separator: ", ")
            let mutateList = enabledTools.filter { !$0.isReadOnly && $0.isFileMutation }.map { "`\($0.rawValue)`" }.joined(separator: ", ")
            let execList = enabledTools.filter { !$0.isReadOnly && !$0.isFileMutation }.map { "`\($0.rawValue)`" }.joined(separator: ", ")
            var lines: [String] = ["Available Tools:"]
            if !readList.isEmpty { lines.append("Read/Inspect: \(readList).") }
            if !mutateList.isEmpty { lines.append("Write/Mutate: \(mutateList).") }
            if !execList.isEmpty { lines.append("Run/Verify/Web: \(execList).") }
            toolsSummaryBlock = lines.joined(separator: "\n") + mcpSummaryBlock
        }

        let activeFileLine = activeFile.map { "\nActive Editor File: \($0)." } ?? ""
        var sections: [String] = [
            """
            You are an AI coding assistant with access to local workspace tools. Use tools when needed to inspect, search, edit, or verify code; be concise and reply in the user's language.
            Current Mode: \(mode.shortLabel) | Permission Level: \(permissionLevel.shortBadge).
            SSH VPS Connected: \(sshConnected ? "YES" : "NO") | Theos Workspace: \(theosAvailable ? "YES" : "NO").\(activeFileLine)

            \(mode.systemInstruction)

            Tool Calling:
            - Prefer native function/tool calls when provided by the API.
            - If native tool calling is unavailable, emit structured XML tool tags:
              <agent_tool name="TOOL_NAME">{"arg":"value"}</agent_tool>
            - For `patch_file`: <agent_tool name="patch_file" path="rel/path">\n<<<<<<< SEARCH\nold\n=======\nnew\n>>>>>>> REPLACE\n</agent_tool>
            - For `apply_unified_diff`: <agent_tool name="apply_unified_diff" path="rel/path">\n@@ -1,3 +1,3 @@\n...\n</agent_tool>
            - For `write_file`: <agent_tool name="write_file" path="rel/path">\nfull content\n</agent_tool>

            \(toolsSummaryBlock)

            Hard Guardrails:
            - Always inspect files before modifying them. Never fabricate contents.
            - Prefer `patch_file`, `apply_unified_diff`, `multi_edit`, or `batch_replace_in_project` (atomic checkpoint) over rewriting whole files.
            - Never attempt to read or write `.env`, private keys, certificates, or paths outside the workspace.
            - Never fabricate test results; only report what tool output confirmed.
            - When finished, respond cleanly without any tool calls.
            """
        ]

        if autonomousFixLoopActive {
            sections.append("Autonomous Fix Loop enabled: after every code edit, verify via inspect_build_errors / inspect_live_preview / run_project_tests, patch any remaining errors using apply_unified_diff, and repeat until clean or stopped.")
        }

        let trimmedCustomInstructions = customUserInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustomInstructions.isEmpty {
            sections.append("Custom User Instructions:\n\(String(trimmedCustomInstructions.prefix(2000)))")
        }
        let trimmedSavedMemory = savedMemoryContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSavedMemory.isEmpty {
            sections.append(trimmedSavedMemory)
        }
        let effectiveWorkspaceRules = trimmedSavedMemory.isEmpty
            ? workspaceRulesBlock
            : AIMemoryCore.stripManagedRulesBlock(workspaceRulesBlock)
        if !effectiveWorkspaceRules.isEmpty {
            sections.append(effectiveWorkspaceRules)
        }
        if !memoryContext.isEmpty {
            sections.append("Project Memory:\n\(memoryContext)")
        }
        sections.append("Workspace Tree:\n\(String(workspaceTree.prefix(3500)))")
        if !semanticContextBlock.isEmpty {
            sections.append("Auto-Retrieved Relevant Files:\n\(semanticContextBlock)")
        }
        if !diagnosticsSummary.isEmpty {
            sections.append("Current Diagnostics:\n\(String(diagnosticsSummary.prefix(2000)))")
        }
        let consoleTail = String(lastConsoleOutput.suffix(1500)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !consoleTail.isEmpty {
            sections.append("Latest Console Output:\n\(consoleTail)")
        }
        return sections.joined(separator: "\n\n")
    }
}
