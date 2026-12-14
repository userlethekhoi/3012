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
}

/// Real On-Device Autonomous AI Agent v2 execution engine with native tool calling streaming,
/// 22 workspace/runtime/web tools, 4-level permission matrix, automatic Checkpoint protection,
/// SecretGuard + symlink + SSRF defenses, autonomous post-edit verification, and unified chat history.
@MainActor
public final class OnDeviceAgentService: ObservableObject {
    private static let permissionLevelKey = "3012.onDeviceAgent.permissionLevel"
    private static let maxStepsKey = "3012.onDeviceAgent.maxSteps"
    private static let autoVerifyKey = "3012.onDeviceAgent.autoVerifyAfterEdit"

    @Published public var permissionLevel: AgentPermissionLevel {
        didSet { UserDefaults.standard.set(permissionLevel.rawValue, forKey: Self.permissionLevelKey) }
    }
    @Published public var maxSteps: Int {
        didSet {
            let clamped = max(2, min(maxSteps, 16))
            if clamped != maxSteps { maxSteps = clamped; return }
            UserDefaults.standard.set(clamped, forKey: Self.maxStepsKey)
        }
    }
    @Published public var autoVerifyAfterEdit: Bool {
        didSet { UserDefaults.standard.set(autoVerifyAfterEdit, forKey: Self.autoVerifyKey) }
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
    /// Ordered list of workspace-relative paths modified during the most recent Agent run.
    @Published public private(set) var lastRunModifiedFiles: [String] = []
    /// Newest-first Checkpoint IDs created during the most recent Agent run (ready for LIFO 1-tap rollback).
    @Published public private(set) var lastRunCheckpointIDs: [UUID] = []

    private struct PlannedToolCall: Sendable {
        let callID: String
        let invocation: AgentToolInvocation
        let mcpDescriptor: MCPToolDescriptor?
    }

    private static let parallelSafeLocalReadTools: Set<AgentToolKind> = [
        .listFiles, .readFile, .searchCode, .semanticSearch,
        .findSymbol, .gitStatus, .gitDiff, .getDiagnostics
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
    private var approvalContinuation: CheckedContinuation<OnDeviceAgentApprovalChoice, Never>?
    private weak var activeRunner: CodeRunnerService?
    private weak var activeTheosService: TheosBuildService?
    private var activeAssistantMessageID: UUID?
    private weak var activeAIService: AIAgentService?
    private var semanticIndexCache: SemanticIndexCacheEntry?
    private var semanticIndexMutationEpoch: Int = 0

    public init() {
        let defaults = UserDefaults.standard
        let rawLevel = defaults.object(forKey: Self.permissionLevelKey) as? Int
        self.permissionLevel = rawLevel.flatMap(AgentPermissionLevel.init(rawValue:)) ?? .askEveryAction
        let savedSteps = defaults.integer(forKey: Self.maxStepsKey)
        self.maxSteps = savedSteps >= 2 ? min(savedSteps, 16) : 8
        if defaults.object(forKey: Self.autoVerifyKey) != nil {
            self.autoVerifyAfterEdit = defaults.bool(forKey: Self.autoVerifyKey)
        } else {
            self.autoVerifyAfterEdit = true
        }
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
        lastRunModifiedFiles = []
        lastRunCheckpointIDs = []
        activePlan = nil
        statusBanner = nil
        currentTurn = 0
    }

    public func clearLastRunSummary() {
        lastRunModifiedFiles = []
        lastRunCheckpointIDs = []
    }

    private func finalizeActiveStreamingMessage(interrupted: Bool) {
        guard let msgID = activeAssistantMessageID, let ai = activeAIService else {
            activeAssistantMessageID = nil
            activeAIService = nil
            return
        }
        ai.streamState.flushNow()
        let activeStreamID = ai.streamState.activeMessageID
        let liveText = ai.streamState.streamingText
        let liveReasoning = ai.streamState.streamingReasoning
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
                msg.isStreaming = false
            }
        }
        ai.streamState.finish()
        ai.bumpStreamRevision()
        ai.flushHistoryToDisk()
        activeAssistantMessageID = nil
        activeAIService = nil
    }

    public func stop() {
        activeRunID = UUID()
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
        statusBanner = L10n.tr("Đã dừng On-Device Agent.", "On-Device Agent stopped.")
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
        diagnosticsSummary: String = ""
    ) {
        let prompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!prompt.isEmpty || !attachedImages.isEmpty), !isRunning else { return }

        let userText = prompt.isEmpty
            ? L10n.tr("Hãy phân tích hình ảnh đính kèm và đề xuất chỉnh sửa.", "Analyze the attached image(s) and suggest edits.")
            : prompt

        let runID = UUID()
        activeRunID = runID
        activeRunner = runner
        activeTheosService = theosService
        steps.removeAll()
        assistantNarrative = ""
        liveThinkingText = ""
        liveStreamingText = ""
        currentToolSummary = ""
        lastRunModifiedFiles = []
        lastRunCheckpointIDs = []
        if mode == .plan {
            activePlan = nil
        }
        statusBanner = L10n.tr("Đang khởi động Agent...", "Starting Agent...")
        currentTurn = 0
        isRunning = true

        aiService.activateProject(workspace.rootURL.path)
        aiService.appendMessage(AIChatMessage(
            role: .user,
            text: userText,
            attachedImages: attachedImages,
            modeRaw: mode.rawValue
        ))

        let boundRoot = workspace.rootURL
        runTask = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.activeRunID == runID {
                    if self.approvalContinuation != nil {
                        self.resolvePendingApproval(.stopRun)
                    }
                    self.isRunning = false
                    self.pendingApproval = nil
                    self.liveThinkingText = ""
                    self.liveStreamingText = ""
                    self.currentToolSummary = ""
                    self.runTask = nil
                    self.activeRunner = nil
                    self.activeTheosService = nil
                }
            }
            await self.executeUnifiedLoop(
                runID: runID,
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
                diagnosticsSummary: diagnosticsSummary
            )
        }
    }

    // MARK: - Unified Streaming Multi-Turn Agent Loop

    private func executeUnifiedLoop(
        runID: UUID,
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
        diagnosticsSummary: String
    ) async {
        await projectAgent.activate(boundRoot)
        guard self.activeRunID == runID, !Task.isCancelled else { return }

        let routeIntent: SmartModelRouter.RouteIntent = (mode == .ask) ? .fastLookupOrCompact : .deepCoding
        guard let initialProfile = aiService.resolvedProfileForIntent(routeIntent) ?? aiService.activeProfile else {
            let msg = L10n.tr(
                "Chưa có nhà cung cấp AI nào. Mở **Cấu hình AI** để thêm OpenAI, Claude, Gemini, DeepSeek, OpenRouter hoặc Ollama.",
                "No AI provider configured. Open **AI Settings** to add OpenAI, Claude, Gemini, DeepSeek, OpenRouter, or Ollama."
            )
            statusBanner = msg
            assistantNarrative = msg
            aiService.appendMessage(AIChatMessage(role: .assistant, text: msg, modeRaw: mode.rawValue))
            return
        }

        if initialProfile.format == .codexAccount {
            let msg = L10n.tr(
                "Hồ sơ **Codex (SSH)** hoạt động qua cầu nối riêng — hãy chuyển sang chế độ Ask hoặc dùng ChatGPT Account (Local) / API Key để chạy Agent v2 đa công cụ.",
                "The **Codex (SSH)** profile uses a separate bridge — switch to ChatGPT Account (Local) or an API profile for full multi-tool Agent v2."
            )
            statusBanner = msg
            assistantNarrative = msg
            aiService.appendMessage(AIChatMessage(role: .assistant, text: msg, modeRaw: mode.rawValue))
            return
        }

        let workspaceRulesBlock = WorkspaceRulesLoader.mergedPromptBlock(
            from: WorkspaceRulesLoader.load(from: boundRoot, maxTotalChars: 4000)
        )
        let semanticContextBlock = await buildAutomaticSemanticContext(
            query: userPrompt,
            workspace: workspace,
            maxTotalChars: 6000
        )
        guard self.activeRunID == runID, !Task.isCancelled else { return }

        let effectivePermission: AgentPermissionLevel = (mode == .agent) ? permissionLevel : .readOnly
        let builtInTools: [AgentToolKind] = AgentToolKind.allCases.filter { $0 != .mcpTool }
        let enabledTools: [AgentToolKind] = (mode == .agent)
            ? builtInTools
            : builtInTools.filter(\.isReadOnly)
        let enabledMCPTools: [MCPToolDescriptor] = (effectivePermission == .readOnly)
            ? []
            : MCPClientService.shared.allEnabledTools

        let systemPrompt = buildUnifiedSystemPrompt(
            mode: mode,
            workspaceTree: workspace.workspaceSummaryTree(),
            activeFile: workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) },
            permissionLevel: effectivePermission,
            sshConnected: sshService.isConnected,
            theosAvailable: theosService?.isTheosWorkspace(boundRoot) ?? false,
            memoryContext: projectAgent.memory.context(maxCharacters: 3000),
            workspaceRulesBlock: workspaceRulesBlock,
            semanticContextBlock: semanticContextBlock,
            diagnosticsSummary: diagnosticsSummary,
            lastConsoleOutput: lastConsoleOutput,
            mcpTools: enabledMCPTools
        )

        // Auto-compact long multi-turn threads before building history
        if aiService.currentContextUsage(systemPromptChars: systemPrompt.count).shouldAutoCompact {
            _ = aiService.compactActiveConversation(keepRecent: 6)
        }

        var turns = aiService.conversationHistoryTurns(maxTurns: 14)
        if turns.isEmpty {
            turns = [AIChatTurn(role: .user, text: userPrompt, attachments: attachedImages)]
        }

        var placeholder = AIChatMessage(
            role: .assistant,
            text: "",
            isStreaming: true,
            modelLabel: initialProfile.resolvedModelID.isEmpty ? "AI" : initialProfile.resolvedModelID,
            modeRaw: mode.rawValue
        )
        placeholder.providerBrandID = initialProfile.chatBrand?.rawValue
        placeholder.providerLabel = initialProfile.name
        placeholder.workspacePath = boundRoot.path
        aiService.appendMessage(placeholder)
        let assistantMessageID = placeholder.id
        activeAssistantMessageID = assistantMessageID
        activeAIService = aiService
        aiService.streamState.begin(messageID: assistantMessageID)
        defer {
            if self.activeRunID == runID && self.activeAssistantMessageID == assistantMessageID {
                self.finalizeActiveStreamingMessage(interrupted: Task.isCancelled)
            }
        }

        let effectiveMaxTurns: Int
        switch mode {
        case .ask: effectiveMaxTurns = min(3, maxSteps)
        case .plan: effectiveMaxTurns = min(4, maxSteps)
        case .agent: effectiveMaxTurns = maxSteps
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

        for turn in 1...effectiveMaxTurns {
            if Task.isCancelled || shouldStopLoop || self.activeRunID != runID { break }
            guard workspace.rootURL == boundRoot else {
                let msg = L10n.tr("Dự án đã đổi — đã dừng Agent để bảo vệ dữ liệu.", "Workspace changed — Agent stopped safely.")
                statusBanner = msg
                aiService.mutateMessage(assistantMessageID) {
                    $0.text = fullVisibleNarrative.isEmpty ? msg : fullVisibleNarrative + "\n\n_\(msg)_"
                    $0.isStreaming = false
                }
                return
            }

            currentTurn = turn
            currentToolSummary = ""
            statusBanner = L10n.tr("Lượt \(turn)/\(effectiveMaxTurns): Đang suy luận...", "Turn \(turn)/\(effectiveMaxTurns): Reasoning...")

            let streamOutcome = await streamSingleTurnWithFallback(
                runID: runID,
                primaryProfileID: initialProfile.id,
                systemPrompt: systemPrompt,
                history: turns,
                tools: enabledTools,
                mcpTools: enabledMCPTools,
                aiService: aiService,
                assistantMessageID: assistantMessageID,
                priorNarrative: fullVisibleNarrative,
                priorThinking: fullThinkingNarrative
            )

            guard self.activeRunID == runID else { return }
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
            case .failure(let err):
                let errText = err.localizedDescription
                statusBanner = errText
                if fullVisibleNarrative.isEmpty {
                    fullVisibleNarrative = errText
                } else {
                    fullVisibleNarrative += "\n\n**Error:** \(errText)"
                }
                assistantNarrative = fullVisibleNarrative
                aiService.mutateMessage(assistantMessageID) {
                    $0.text = fullVisibleNarrative
                    $0.thinkingText = fullThinkingNarrative.isEmpty ? nil : fullThinkingNarrative
                    $0.thinkingDurationSec = totalThinkingSec > 0 ? totalThinkingSec : nil
                    $0.isStreaming = false
                }
                aiService.streamState.finish()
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
                    exactOutputTokens: turnOutput.outputTokens
                )
                MultiAgentOrchestratorService.shared.reloadUsageFromPersistence()

                // Combine native tool calls (built-in + mcp__*) & XML <agent_tool> fallback invocations cleanly
                let xmlParsed = OnDeviceAgentToolParser.extract(from: turnOutput.text)
                var plannedCalls: [PlannedToolCall] = []
                var seenKeys: Set<String> = []

                func makeAuthoritativeMCPCall(callID: String, qualifiedName: String, argumentsJSON: String) -> PlannedToolCall {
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
                    return PlannedToolCall(callID: callID, invocation: inv, mcpDescriptor: desc)
                }

                for nativeCall in turnOutput.toolCalls {
                    let trimmedName = nativeCall.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedName.hasPrefix("mcp__") || MCPClientCore.parseQualifiedToolName(trimmedName) != nil {
                        let planned = makeAuthoritativeMCPCall(
                            callID: nativeCall.id,
                            qualifiedName: trimmedName,
                            argumentsJSON: nativeCall.argumentsJSON
                        )
                        let key = "\(planned.invocation.tool.rawValue)|\(planned.invocation.targetSummary)|\(planned.invocation.rawBody.prefix(64))"
                        if seenKeys.insert(key).inserted {
                            plannedCalls.append(planned)
                        }
                    } else if let inv = nativeCall.toInvocation() {
                        if inv.tool == .mcpTool {
                            let rawQualified = (inv.arguments["qualified_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let qName = rawQualified.isEmpty
                                ? (inv.arguments["tool_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                : rawQualified
                            let rawArgs = inv.arguments["arguments_json"] ?? nativeCall.argumentsJSON
                            let planned = makeAuthoritativeMCPCall(
                                callID: nativeCall.id,
                                qualifiedName: qName,
                                argumentsJSON: rawArgs
                            )
                            let key = "\(planned.invocation.tool.rawValue)|\(planned.invocation.targetSummary)|\(planned.invocation.rawBody.prefix(64))"
                            if seenKeys.insert(key).inserted {
                                plannedCalls.append(planned)
                            }
                        } else {
                            let key = "\(inv.tool.rawValue)|\(inv.targetSummary)|\(inv.rawBody.prefix(64))"
                            if seenKeys.insert(key).inserted {
                                plannedCalls.append(PlannedToolCall(callID: nativeCall.id, invocation: inv, mcpDescriptor: nil))
                            }
                        }
                    }
                }
                for xmlInv in xmlParsed.invocations {
                    if xmlInv.tool == .mcpTool {
                        let rawQualified = (xmlInv.arguments["qualified_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let qName = rawQualified.isEmpty
                            ? (xmlInv.arguments["tool_name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            : rawQualified
                        let rawArgs = xmlInv.arguments["arguments_json"] ?? xmlInv.rawBody
                        let planned = makeAuthoritativeMCPCall(
                            callID: xmlInv.id.uuidString,
                            qualifiedName: qName,
                            argumentsJSON: rawArgs
                        )
                        let key = "\(planned.invocation.tool.rawValue)|\(planned.invocation.targetSummary)|\(planned.invocation.rawBody.prefix(64))"
                        if seenKeys.insert(key).inserted {
                            plannedCalls.append(planned)
                        }
                    } else {
                        let key = "\(xmlInv.tool.rawValue)|\(xmlInv.targetSummary)|\(xmlInv.rawBody.prefix(64))"
                        if seenKeys.insert(key).inserted {
                            plannedCalls.append(PlannedToolCall(callID: xmlInv.id.uuidString, invocation: xmlInv, mcpDescriptor: nil))
                        }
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

                // Build assistant turn transcript for next model turn
                var assistantTurnRecord = turnOutput.text
                if !turnOutput.toolCalls.isEmpty && assistantTurnRecord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let callDesc = turnOutput.toolCalls.map { "Called tool `\($0.name)` with args `\($0.argumentsJSON)`" }.joined(separator: "\n")
                    assistantTurnRecord = callDesc
                }
                turns.append(AIChatTurn(role: .assistant, text: assistantTurnRecord))

                // Update live message state
                let currentTextSnapshot = fullVisibleNarrative
                let currentThinkingSnapshot = fullThinkingNarrative
                let currentDurationSnapshot = totalThinkingSec
                aiService.mutateMessage(assistantMessageID) {
                    $0.modelLabel = turnOutput.modelLabel
                    $0.providerLabel = turnOutput.displayProviderLabel
                    $0.providerBrandID = turnOutput.providerBrandID
                    $0.text = currentTextSnapshot
                    $0.thinkingText = currentThinkingSnapshot.isEmpty ? nil : currentThinkingSnapshot
                    $0.thinkingDurationSec = currentDurationSnapshot > 0 ? currentDurationSnapshot : nil
                    if let extractedPlan { $0.executionPlan = extractedPlan }
                    if let lastCheckpointID { $0.recordCheckpoint(lastCheckpointID) }
                }
                aiService.streamState.setBuffered(text: currentTextSnapshot, reasoning: currentThinkingSnapshot)
                aiService.streamState.flushNow()
                aiService.bumpStreamRevision()

                // If the model emitted no tool calls: run optional autonomous post-edit verification before finishing
                if plannedCalls.isEmpty {
                    if mode == .agent && autoVerifyAfterEdit && !editedPathsThisRun.isEmpty && selfHealCycles < 2 && turn < effectiveMaxTurns {
                        let verifyErrors = runPostEditVerification(editedPaths: Array(editedPathsThisRun).sorted(), workspace: workspace)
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
                                Automatic post-edit syntax/lint verification found error(s) in files you modified:
                                \(detailText)
                                </auto_verify_diagnostics>

                                Please inspect and fix these errors cleanly, then re-verify.
                                """
                            ))
                            continue
                        }
                    }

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

                    aiService.mutateMessage(assistantMessageID) {
                        $0.modelLabel = turnOutput.modelLabel
                        $0.providerLabel = turnOutput.displayProviderLabel
                        $0.providerBrandID = turnOutput.providerBrandID
                        $0.text = finalDisplay
                        $0.proposedEdits = scopedEdits
                        $0.proposedTestCommand = testProposal.command
                        $0.thinkingText = fullThinkingNarrative.isEmpty ? nil : fullThinkingNarrative
                        $0.thinkingDurationSec = totalThinkingSec > 0 ? totalThinkingSec : nil
                        if let lastCheckpointID { $0.recordCheckpoint(lastCheckpointID) }
                        $0.isStreaming = false
                    }
                    aiService.streamState.finish()
                    aiService.bumpStreamRevision()

                    statusBanner = L10n.tr(
                        "Hoàn tất sau \(turn) lượt (\(executedTools) công cụ) • \(turnOutput.modelLabel)",
                        "Completed in \(turn) turn(s) (\(executedTools) tool calls) • \(turnOutput.modelLabel)"
                    )
                    await projectAgent.record("On-Device Agent", "[\(mode.shortLabel)] \(String(userPrompt.prefix(80))) — \(executedTools) tools", project: boundRoot)
                    return
                }

                // Execute tool invocations (up to 6 per turn), parallelizing batches of 2+ read-only tools up to 4 concurrent tasks
                let batch = Array(plannedCalls.prefix(6))
                var toolFeedbackBlocks: [String] = []
                let allBatchReadOnly = batch.count >= 2 && batch.allSatisfy { isParallelReadOnlyEligible($0) }

                if allBatchReadOnly {
                    var stepIDByIndex: [Int: UUID] = [:]
                    var deniedFeedbackByIndex: [Int: String] = [:]
                    var runnableItems: [(index: Int, planned: PlannedToolCall)] = []

                    for (idx, planned) in batch.enumerated() {
                        let inv = planned.invocation
                        let decision = OnDeviceAgentPolicyEvaluator.evaluate(
                            invocation: inv,
                            level: effectivePermission,
                            sessionAllowedTools: sessionAllowedTools,
                            mcpReadOnlyHint: inv.tool == .mcpTool ? (planned.mcpDescriptor?.readOnlyHint ?? false) : nil,
                            mcpDestructiveHint: inv.tool == .mcpTool ? (planned.mcpDescriptor?.destructiveHint ?? true) : false
                        )
                        let stepID = UUID()
                        stepIDByIndex[idx] = stepID
                        let toolLabel = inv.tool == .mcpTool ? (inv.arguments["qualified_name"] ?? inv.tool.rawValue) : inv.tool.rawValue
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
                            deniedFeedbackByIndex[idx] = "<tool_result id=\"\(planned.callID)\" tool=\"\(toolLabel)\" status=\"denied\">\(reason)</tool_result>"
                        }
                    }
                    syncInlineToolSteps(to: assistantMessageID, in: aiService)

                    if !runnableItems.isEmpty {
                        currentToolSummary = L10n.tr(
                            "Chạy song song \(runnableItems.count) công cụ đọc",
                            "Running \(runnableItems.count) read tools in parallel"
                        )
                        statusBanner = currentToolSummary
                    }

                    let maxConcurrency = 4
                    var resultsByIndex: [Int: (ok: Bool, output: String, durationMs: Int)] = [:]
                    await withTaskGroup(of: (index: Int, ok: Bool, output: String, durationMs: Int).self) { group in
                        var nextSlot = 0
                        var inFlight = 0

                        while nextSlot < runnableItems.count && inFlight < maxConcurrency {
                            let item = runnableItems[nextSlot]
                            nextSlot += 1
                            inFlight += 1
                            group.addTask { @MainActor [weak self] in
                                guard let self, self.activeRunID == runID, !Task.isCancelled else {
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
                                    lastConsoleOutput: lastConsoleOutput
                                )
                                let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
                                return (item.index, exec.ok, exec.output, elapsed)
                            }
                        }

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
                            if nextSlot < runnableItems.count && !Task.isCancelled && self.activeRunID == runID {
                                let item = runnableItems[nextSlot]
                                nextSlot += 1
                                inFlight += 1
                                group.addTask { @MainActor [weak self] in
                                    guard let self, self.activeRunID == runID, !Task.isCancelled else {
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
                                        lastConsoleOutput: lastConsoleOutput
                                    )
                                    let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
                                    return (item.index, exec.ok, exec.output, elapsed)
                                }
                            }
                        }
                    }

                    guard self.activeRunID == runID else { return }
                    executedTools += resultsByIndex.count
                    syncInlineToolSteps(to: assistantMessageID, in: aiService)

                    // Preserve exact original toolCallID order in tool results
                    for (idx, planned) in batch.enumerated() {
                        if let deniedBlock = deniedFeedbackByIndex[idx] {
                            toolFeedbackBlocks.append(deniedBlock)
                        } else if let res = resultsByIndex[idx] {
                            let inv = planned.invocation
                            let toolLabel = inv.tool == .mcpTool ? (inv.arguments["qualified_name"] ?? inv.tool.rawValue) : inv.tool.rawValue
                            let clippedForModel = String(res.output.prefix(8000))
                            toolFeedbackBlocks.append("<tool_result id=\"\(planned.callID)\" tool=\"\(toolLabel)\" status=\"\(res.ok ? "ok" : "error")\">\n\(clippedForModel)\n</tool_result>")
                        }
                    }
                } else {
                    for planned in batch {
                        let invocation = planned.invocation
                        if Task.isCancelled || shouldStopLoop || self.activeRunID != runID { break }
                        guard workspace.rootURL == boundRoot else {
                            shouldStopLoop = true
                            break
                        }

                        let toolLabel = invocation.tool == .mcpTool
                            ? (invocation.arguments["qualified_name"] ?? invocation.tool.rawValue)
                            : invocation.tool.rawValue
                        let decision = OnDeviceAgentPolicyEvaluator.evaluate(
                            invocation: invocation,
                            level: effectivePermission,
                            sessionAllowedTools: sessionAllowedTools,
                            mcpReadOnlyHint: invocation.tool == .mcpTool ? (planned.mcpDescriptor?.readOnlyHint ?? false) : nil,
                            mcpDestructiveHint: invocation.tool == .mcpTool ? (planned.mcpDescriptor?.destructiveHint ?? true) : false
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
                            toolFeedbackBlocks.append("<tool_result id=\"\(planned.callID)\" tool=\"\(toolLabel)\" status=\"denied\">\(reason)</tool_result>")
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
                            let choice = await requestApproval(runID: runID, invocation: invocation, reason: reason)
                            guard self.activeRunID == runID else { return }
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
                                toolFeedbackBlocks.append("<tool_result id=\"\(planned.callID)\" tool=\"\(toolLabel)\" status=\"denied\">User denied execution.</tool_result>")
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
                            lastConsoleOutput: lastConsoleOutput
                        )
                        guard self.activeRunID == runID else { return }
                        let elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)
                        executedTools += 1

                        if exec.ok && !exec.mutatedPaths.isEmpty {
                            editedPathsThisRun.formUnion(exec.mutatedPaths)
                            for path in exec.mutatedPaths where !lastRunModifiedFiles.contains(path) {
                                lastRunModifiedFiles.append(path)
                            }
                            semanticIndexMutationEpoch &+= 1
                            semanticIndexCache = nil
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
                        let clippedForModel = String(exec.output.prefix(8000))
                        toolFeedbackBlocks.append("<tool_result id=\"\(planned.callID)\" tool=\"\(toolLabel)\" status=\"\(exec.ok ? "ok" : "error")\">\n\(clippedForModel)\n</tool_result>")
                    }
                }

                if shouldStopLoop || Task.isCancelled || self.activeRunID != runID { break }
                turns.append(AIChatTurn(
                    role: .user,
                    text: toolFeedbackBlocks.joined(separator: "\n\n")
                        + "\n\nContinue toward the user's goal. Call more tools if needed, or provide a concise final summary with no tool calls when complete."
                ))
            }
        }

        guard self.activeRunID == runID else { return }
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
            let budgetBanner = L10n.tr(
                "Đạt giới hạn \(effectiveMaxTurns) lượt (\(executedTools) công cụ). Bạn có thể tăng số lượt hoặc yêu cầu chạy tiếp.",
                "Reached \(effectiveMaxTurns)-turn budget (\(executedTools) tool calls). You can continue or increase max turns."
            )
            statusBanner = budgetBanner
            let resolvedMeta = lastResolvedTurnMetadata
            aiService.mutateMessage(assistantMessageID) {
                if let meta = resolvedMeta {
                    $0.modelLabel = meta.modelLabel
                    $0.providerLabel = meta.providerLabel
                    $0.providerBrandID = meta.providerBrandID
                }
                $0.text = fullVisibleNarrative.isEmpty ? budgetBanner : fullVisibleNarrative + "\n\n_\(budgetBanner)_"
                $0.thinkingText = fullThinkingNarrative.isEmpty ? nil : fullThinkingNarrative
                $0.thinkingDurationSec = totalThinkingSec > 0 ? totalThinkingSec : nil
                $0.isStreaming = false
            }
            aiService.streamState.finish()
            aiService.bumpStreamRevision()
        }
    }

    private func commitStoppedMessage(
        assistantMessageID: UUID,
        in aiService: AIAgentService,
        visibleNarrative: String,
        thinkingNarrative: String,
        thinkingDurationSec: Double,
        resolvedMetadata: (modelLabel: String, providerLabel: String, providerBrandID: String?)?
    ) {
        aiService.streamState.flushNow()
        let activeStreamID = aiService.streamState.activeMessageID
        let liveText = (activeStreamID == assistantMessageID) ? aiService.streamState.streamingText : ""
        let liveReasoning = (activeStreamID == assistantMessageID) ? aiService.streamState.streamingReasoning : ""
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
            $0.isStreaming = false
        }
        aiService.streamState.finish()
        aiService.bumpStreamRevision()
    }

    private func isParallelReadOnlyEligible(_ planned: PlannedToolCall) -> Bool {
        if planned.invocation.tool == .mcpTool {
            return planned.mcpDescriptor?.readOnlyHint == true
        }
        return Self.parallelSafeLocalReadTools.contains(planned.invocation.tool)
    }

    // MARK: - Single Turn Streaming with Rate-Limit Auto-Fallback

    private struct StreamTurnOutput {
        let text: String
        let thinkingText: String
        let thinkingDurationSec: Double
        let toolCalls: [AgentNativeToolCall]
        let inputTokens: Int?
        let outputTokens: Int?
        let modelLabel: String
        let profileName: String
        let providerBrandID: String?
        let usedFallback: Bool

        var displayProviderLabel: String {
            usedFallback ? "\(profileName) (Fallback)" : profileName
        }
    }

    private func streamSingleTurnWithFallback(
        runID: UUID,
        primaryProfileID: UUID,
        systemPrompt: String,
        history: [AIChatTurn],
        tools: [AgentToolKind],
        mcpTools: [MCPToolDescriptor],
        aiService: AIAgentService,
        assistantMessageID: UUID,
        priorNarrative: String,
        priorThinking: String
    ) async -> Result<StreamTurnOutput, AIProviderError> {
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

        var lastError: Error = AIProviderError.emptyResponse
        for (idx, candidateID) in candidateIDs.enumerated() {
            if Task.isCancelled || self.activeRunID != runID {
                return .failure(.unavailable("Cancelled"))
            }
            let credsRes = await aiService.resolveOutboundCredentials(for: candidateID)
            guard self.activeRunID == runID else { return .failure(.unavailable("Cancelled")) }

            switch credsRes {
            case .failure(let err):
                lastError = err
                if idx == 0 && (!aiService.enableAutoFallback || isPrimaryBusiness) {
                    return .failure(err)
                }
                continue

            case .success(let creds):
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
                    extraHeaders: creds.extraHeaders
                )

                var turnText = ""
                var turnThinking = ""
                var thinkingStart: Date? = nil
                var thinkingDur: Double = 0
                var nativeCalls: [AgentNativeToolCall] = []
                var inTok: Int? = nil
                var outTok: Int? = nil
                var lastCheckpointAt = CFAbsoluteTimeGetCurrent()
                var committedLiveMetadata = (idx == 0)

                do {
                    for try await chunk in stream {
                        if Task.isCancelled || self.activeRunID != runID {
                            return .failure(.unavailable("Cancelled"))
                        }
                        var streamChanged = false
                        switch chunk {
                        case .thinking(let t):
                            if thinkingStart == nil { thinkingStart = Date() }
                            turnThinking += t
                            streamChanged = true
                        case .text(let s):
                            if let start = thinkingStart, thinkingDur == 0 {
                                thinkingDur = max(0.1, Date().timeIntervalSince(start))
                            }
                            turnText += s
                            streamChanged = true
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
                    return .success(StreamTurnOutput(
                        text: turnText,
                        thinkingText: turnThinking,
                        thinkingDurationSec: thinkingDur,
                        toolCalls: nativeCalls,
                        inputTokens: inTok,
                        outputTokens: outTok,
                        modelLabel: creds.model,
                        profileName: creds.profile.name,
                        providerBrandID: creds.profile.chatBrand?.rawValue,
                        usedFallback: idx > 0
                    ))
                } catch {
                    lastError = error
                    let nothingEmitted = turnText.isEmpty && turnThinking.isEmpty && nativeCalls.isEmpty
                    let code = (error as? AIProviderError)?.statusCode
                    if nothingEmitted
                        && aiService.enableAutoFallback
                        && !isPrimaryBusiness
                        && AIFallbackPolicy.shouldFallback(statusCode: code, errorMessage: error.localizedDescription)
                        && idx + 1 < candidateIDs.count {
                        continue
                    }
                    if let aiErr = error as? AIProviderError {
                        return .failure(aiErr)
                    }
                    return .failure(.unavailable(error.localizedDescription))
                }
            }
        }

        if let aiErr = lastError as? AIProviderError {
            return .failure(aiErr)
        }
        return .failure(.unavailable(lastError.localizedDescription))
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
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeRunID == runID else { return }
                self.resolvePendingApproval(.stopRun)
            }
        }
    }

    private func buildApprovalPreview(for invocation: AgentToolInvocation) -> String {
        switch invocation.tool {
        case .patchFile:
            let p = invocation.arguments["path"] ?? ""
            let body = invocation.arguments["patch"] ?? invocation.rawBody
            return "File: \(p)\n" + String(body.prefix(600))
        case .multiEdit:
            let body = invocation.arguments["edits"] ?? invocation.rawBody
            return "Multi-File Atomic Edit:\n" + String(body.prefix(600))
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
        case .runLocalJS:
            if let path = invocation.arguments["path"], !path.isEmpty {
                return "QuickJS Execute File: \(path)"
            }
            return "QuickJS Snippet:\n" + String((invocation.arguments["code"] ?? invocation.rawBody).prefix(400))
        case .runLocalSQL:
            let db = invocation.arguments["database"] ?? ":memory:"
            let sql = invocation.arguments["sql"] ?? invocation.rawBody
            return "SQLite (\(db)):\n" + String(sql.prefix(400))
        case .runSSHCommand, .runTests:
            let cmd = invocation.arguments["command"] ?? invocation.rawBody
            return "$ " + (cmd.isEmpty ? "(auto-detected workspace tests)" : cmd)
        case .triggerTheosBuild:
            return "Trigger Theos Build (.deb / .dylib)"
        case .gitCommit:
            let msg = invocation.arguments["message"] ?? ""
            return "git commit -m \"\(msg)\""
        case .webFetchDocs:
            return "HTTPS GET: \(invocation.arguments["url"] ?? "")"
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
        if let tab = workspace.openTabs.first(where: { $0.fileURL.standardizedFileURL == url.standardizedFileURL }) {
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
        workspace.openTabs.first(where: { $0.fileURL.standardizedFileURL == url.standardizedFileURL })?.isReadOnlyLargeFile ?? false
    }

    private func computeSemanticIndexCacheKey(
        workspace: WorkspaceManager,
        fileTreeCount: Int,
        maxFiles: Int
    ) -> SemanticIndexCacheKey {
        var hasher = Hasher()
        hasher.combine(semanticIndexMutationEpoch)
        if let active = workspace.activeTab {
            hasher.combine(active.fileURL.standardizedFileURL.path)
            hasher.combine(active.content.utf8.count)
            hasher.combine(active.content.hashValue)
        }
        for tab in workspace.openTabs where tab.isDirty {
            hasher.combine(tab.fileURL.standardizedFileURL.path)
            hasher.combine(tab.content.utf8.count)
            hasher.combine(tab.content.hashValue)
        }
        return SemanticIndexCacheKey(
            workspaceRootPath: workspace.rootURL.standardizedFileURL.path,
            fileTreeCount: fileTreeCount,
            activeTabHash: hasher.finalize(),
            maxFiles: maxFiles
        )
    }

    private func buildWorkspaceSemanticIndex(workspace: WorkspaceManager, maxFiles: Int = 180) async -> CodebaseSemanticIndex {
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
        let startEpoch = semanticIndexMutationEpoch
        var openTabBuffers: [String: String] = [:]
        var skippedOpenTabPaths = Set<String>()
        for tab in workspace.openTabs {
            let stdPath = tab.fileURL.standardizedFileURL.path
            if tab.isReadOnlyLargeFile || tab.content.utf8.count > 96 * 1024 {
                skippedOpenTabPaths.insert(stdPath)
            } else {
                openTabBuffers[stdPath] = tab.content
            }
        }

        var candidates: [SemanticCandidateFile] = []
        candidates.reserveCapacity(files.count)
        for fileURL in files {
            let rel = workspace.relativePath(for: fileURL)
            if AgentContextSecretGuard.isSensitivePath(rel) { continue }
            candidates.append(SemanticCandidateFile(rel: rel, url: fileURL))
        }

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
                let stdPath = item.url.standardizedFileURL.path
                if skippedSnapshot.contains(stdPath) { continue }
                let content: String?
                if let live = buffersSnapshot[stdPath] {
                    content = live
                } else {
                    content = TextFileTransaction.readSnapshot(at: item.url, maxBytes: 96 * 1024)
                }
                guard let text = content, !text.isEmpty else { continue }
                entries.append((path: item.rel, content: text))
            }
            if !Task.isCancelled {
                idx.index(files: entries)
            }
            return idx
        }.value

        if !Task.isCancelled && workspace.rootURL == rootURL && semanticIndexMutationEpoch == startEpoch {
            semanticIndexCache = SemanticIndexCacheEntry(key: cacheKey, index: builtIndex)
        }
        return builtIndex
    }

    private func buildAutomaticSemanticContext(query: String, workspace: WorkspaceManager, maxTotalChars: Int) async -> String {
        let index = await buildWorkspaceSemanticIndex(workspace: workspace, maxFiles: 120)
        guard !Task.isCancelled else { return "" }
        let hits = index.query(query, topK: 4)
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

    private func runPostEditVerification(editedPaths: [String], workspace: WorkspaceManager) -> [String] {
        var errors: [String] = []
        for rel in editedPaths.prefix(8) {
            guard let target = resolveSafeFile(rel, workspace: workspace),
                  let content = readLiveText(url: target.url, workspace: workspace, maxBytes: 512 * 1024) else {
                continue
            }
            let lang = CodeLanguage.detect(from: target.url, contentSample: String(content.prefix(600)))
            let diags = CodeIntelligenceService.runFastOfflineDiagnostics(code: content, language: lang)
            for d in diags where d.severity == .error {
                errors.append("\(target.rel):\(d.line):\(d.column) [error] \(d.message)")
                if errors.count >= 25 { break }
            }
            if errors.count >= 25 { break }
        }
        return errors
    }

    // MARK: - Real On-Device Tool Execution (22 Tools)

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
        lastConsoleOutput: String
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
            let query = (invocation.arguments["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return (false, "Missing 'query' argument.", []) }
            let subDir = Self.normalizeRelativePath(invocation.arguments["directory"] ?? "")
            let lowQuery = query.lowercased()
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
                    if line.lowercased().contains(lowQuery) {
                        hits.append("\(rel):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces).prefix(140))")
                        if hits.count >= 60 { break }
                    }
                }
                if hits.count >= 60 { break }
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
            } else {
                if let intelligence, !intelligence.diagnostics.isEmpty {
                    let activeName = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) } ?? "(active)"
                    for d in intelligence.diagnostics.prefix(30) {
                        reportLines.append("\(activeName):\(d.line):\(d.column) [\(d.severity.rawValue)] \(d.message)")
                    }
                } else if let tab = workspace.activeTab, !tab.isReadOnlyLargeFile {
                    let rel = workspace.relativePath(for: tab.fileURL)
                    if !AgentContextSecretGuard.isSensitivePath(rel) {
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
                    let disk = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024)
                    originalByPath.updateValue(disk, forKey: target.rel)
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
            let existing = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024)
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
            guard FileManager.default.fileExists(atPath: target.url.path) else {
                return (false, "File does not exist: \(target.rel)", [])
            }
            guard workspace.saveAllTabs() else {
                return (false, "Could not save open editor tabs before deleting \(target.rel).", [])
            }
            let existing = TextFileTransaction.readSnapshot(at: target.url, maxBytes: 1024 * 1024)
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

        case .runTests:
            let explicitCmd = (invocation.arguments["command"] ?? invocation.rawBody).trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedCmd = explicitCmd.isEmpty ? AgentTestSnapshot.suggestedCommand(root: workspace.rootURL) : explicitCmd
            guard !resolvedCmd.isEmpty else {
                return (false, "Could not auto-detect a test command for this project. Pass an explicit 'command' argument.", [])
            }
            guard sshService.isConnected else {
                return (false, "No VPS SSH connection active to run '\(resolvedCmd)'. Connect an SSH VPS or use `run_local_js` / `run_local_sql` for offline tests.", [])
            }
            if let result = await projectAgent.runTest(command: resolvedCmd, workspace: workspace, ssh: sshService) {
                return (result.exitCode == 0, "Test command: \(resolvedCmd)\nExit \(result.exitCode)\n\(result.evidence)", [])
            }
            return (false, projectAgent.errorMessage ?? "Test command failed to execute.", [])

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

        case .gitLog:
            guard let gitService else { return (false, "Git service unavailable.", []) }
            let limit = max(1, min(30, Int(invocation.arguments["limit"] ?? "15") ?? 15))
            if gitService.commits.isEmpty {
                await gitService.refreshStatus(workspaceRoot: workspace.rootURL, sshService: sshService)
            }
            let formatter = ISO8601DateFormatter()
            let lines = gitService.commits.prefix(limit).map { c in
                "[\(c.id)] \(formatter.string(from: c.timestamp)) • \(c.author) • \(c.message) (\(c.snapshotFiles.count) files)"
            }
            return (true, lines.isEmpty ? "No local commits recorded yet." : lines.joined(separator: "\n"), [])

        case .gitCommit:
            guard let gitService else { return (false, "Git service unavailable.", []) }
            let msg = (invocation.arguments["message"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !msg.isEmpty else { return (false, "Missing 'message' argument for git_commit.", []) }
            var selectedSet: Set<String>? = nil
            if let rawPaths = invocation.arguments["paths"], !rawPaths.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let items = rawPaths.split(separator: ",").map { Self.normalizeRelativePath(String($0)) }.filter { !$0.isEmpty }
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
        let delegate = SafeDocsRedirectDelegate()
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12
        req.setValue(AIProviderClient.defaultUserAgentString(), forHTTPHeaderField: "User-Agent")
        req.setValue("text/plain, text/markdown, text/html, application/json;q=0.9", forHTTPHeaderField: "Accept")

        do {
            let (bytes, response) = try await session.bytes(for: req)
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
                if data.count >= maxBytes { break }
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
        memoryContext: String,
        workspaceRulesBlock: String,
        semanticContextBlock: String,
        diagnosticsSummary: String,
        lastConsoleOutput: String,
        mcpTools: [MCPToolDescriptor] = []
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

        var sections: [String] = [
            """
            You are an AI coding assistant with access to local workspace tools. Use tools when needed to inspect, search, edit, or verify code; be concise and reply in the user's language.
            Current Mode: \(mode.shortLabel) | Permission Level: \(permissionLevel.shortBadge).
            SSH VPS Connected: \(sshConnected ? "YES" : "NO") | Theos Workspace: \(theosAvailable ? "YES" : "NO").
            Active Editor File: \(activeFile ?? "(none)").

            \(mode.systemInstruction)

            Tool Calling:
            - Prefer native function/tool calls when provided by the API.
            - If native tool calling is unavailable, emit structured XML tool tags:
              <agent_tool name="TOOL_NAME">{"arg":"value"}</agent_tool>
            - For `patch_file`: <agent_tool name="patch_file" path="rel/path">\n<<<<<<< SEARCH\nold\n=======\nnew\n>>>>>>> REPLACE\n</agent_tool>
            - For `write_file`: <agent_tool name="write_file" path="rel/path">\nfull content\n</agent_tool>

            Available Tools:
            Read/Inspect: `list_files`, `read_file`, `search_code`, `semantic_search`, `find_symbol`, `get_diagnostics`, `get_console_logs`, `git_status`, `git_diff`, `git_log`.
            Write/Mutate: `patch_file`, `multi_edit`, `write_file`, `rename_move_file`, `delete_file`.
            Run/Verify/Web: `run_local_js`, `run_local_sql`, `run_ssh_command`, `run_tests`, `trigger_theos_build`, `git_commit`, `web_fetch_docs`.\(mcpSummaryBlock)

            Hard Guardrails:
            - Always inspect files before modifying them. Never fabricate contents.
            - Prefer `patch_file` or `multi_edit` (atomic checkpoint) over rewriting whole files.
            - Never attempt to read or write `.env`, private keys, certificates, or paths outside the workspace.
            - Never fabricate test results; only report what tool output confirmed.
            - When finished, respond cleanly without any tool calls.
            """
        ]

        if !workspaceRulesBlock.isEmpty {
            sections.append(workspaceRulesBlock)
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
