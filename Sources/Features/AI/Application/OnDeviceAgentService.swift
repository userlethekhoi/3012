import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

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
    @Published public internal(set) var isRunning: Bool = false
    @Published public internal(set) var currentTurn: Int = 0
    @Published public internal(set) var steps: [OnDeviceAgentStep] = []
    @Published public internal(set) var sessionAllowedTools: Set<AgentToolKind> = []
    @Published public internal(set) var pendingApproval: OnDeviceAgentPendingApproval? = nil
    @Published public internal(set) var assistantNarrative: String = ""
    @Published public internal(set) var statusBanner: String? = nil
    @Published public internal(set) var lastUsedModelLabel: String = ""
    @Published public private(set) var liveThinkingText: String = ""
    @Published public private(set) var liveStreamingText: String = ""
    @Published public var activePlan: AgentExecutionPlan? = nil
    @Published public internal(set) var currentToolSummary: String = ""
    /// Live Agent task checklist updated via `update_agent_todo`.
    @Published public internal(set) var liveTodoItems: [AgentTodoItem] = []
    /// Concise 1-line summary for the 32pt Live Process Capsule and Floating Background Agent Pill.
    @Published public internal(set) var liveActivityLabel: String = ""
    /// Ordered list of workspace-relative paths modified during the most recent Agent run.
    @Published public internal(set) var lastRunModifiedFiles: [String] = []
    /// Newest-first Checkpoint IDs created during the most recent Agent run (ready for LIFO 1-tap rollback).
    @Published public internal(set) var lastRunCheckpointIDs: [UUID] = []
    /// Saved checkpoint when an Agent run hits its turn budget, enabling 1-tap "+8 turns" continuation.
    @Published public internal(set) var lastRunCheckpoint: AgentRunCheckpointSummary? = nil

    public var canContinueFromCheckpoint: Bool {
        !isRunning && lastRunCheckpoint != nil
    }

    struct PlannedToolCall: Sendable {
        let callID: String
        let invocation: AgentToolInvocation
        let mcpDescriptor: MCPToolDescriptor?
        let isNativeCall: Bool
    }

    static let parallelSafeLocalReadTools: Set<AgentToolKind> = [
        .listFiles, .readFile, .readMultipleFiles, .searchCode, .grepRegex,
        .semanticSearch, .findSymbol, .getFileOutline,
        .gitStatus, .gitDiff, .gitLog, .gitLogAndBranch,
        .getDiagnostics, .inspectLivePreview, .inspectBuildErrors,
        .updateAgentTodo, .delegateExplore
    ]

    struct SemanticIndexCacheKey: Equatable {
        let workspaceRootPath: String
        let fileTreeCount: Int
        let activeTabHash: Int
        let maxFiles: Int
    }

    struct SemanticIndexCacheEntry {
        let key: SemanticIndexCacheKey
        let index: CodebaseSemanticIndex
    }

    private var runTask: Task<Void, Never>?
    var activeRunID = UUID()
    private var activeBackgroundJobID: UUID? = nil
    var approvalContinuation: CheckedContinuation<OnDeviceAgentApprovalChoice, Never>?
    private weak var activeRunner: CodeRunnerService?
    private weak var activeTheosService: TheosBuildService?
    var activeAssistantMessageID: UUID?
    weak var activeAIService: AIAgentService?
    var semanticIndexCache: SemanticIndexCacheEntry?
    var semanticIndexMutationEpoch: Int = 0
    private var semanticPrewarmTask: Task<Void, Never>? = nil
    var turnWebCitations: [AIWebSearchResult] = []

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

    static func prioritizedSemanticCandidates(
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

    nonisolated static func readIndexableContent(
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

    func finalizeActiveStreamingMessage(interrupted: Bool) {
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
}
