import Combine
import Foundation
import UIKit

// MARK: - Multi-Agent Pipeline & Visual Loop Models

public enum MultiAgentStageRole: String, Codable, Equatable, CaseIterable, Sendable {
    case architect
    case coder
    case reviewer

    public var title: String {
        switch self {
        case .architect: return "Architect Spec"
        case .coder: return "Coder Patch"
        case .reviewer: return "Strict Reviewer"
        }
    }

    public var symbol: String {
        switch self {
        case .architect: return "square.stack.3d.up"
        case .coder: return "chevron.left.forwardslash.chevron.right"
        case .reviewer: return "checkmark.shield"
        }
    }
}

public enum MultiAgentStageStatus: String, Codable, Equatable, Sendable {
    case idle
    case running
    case completed
    case failed
    case cancelled
}

public struct MultiAgentStageRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let role: MultiAgentStageRole
    public var title: String
    public var status: MultiAgentStageStatus
    public var output: String
    public var durationMs: Int
    public var modelLabel: String

    public init(
        role: MultiAgentStageRole,
        title: String? = nil,
        status: MultiAgentStageStatus = .idle,
        output: String = "",
        durationMs: Int = 0,
        modelLabel: String = ""
    ) {
        self.id = role.rawValue
        self.role = role
        self.title = title ?? role.title
        self.status = status
        self.output = output
        self.durationMs = durationMs
        self.modelLabel = modelLabel
    }
}

public struct VisualDesignLoopResult: Equatable, Sendable {
    public let pass1HTML: String
    public let critiqueNotes: String
    public let finalHTML: String
    public var savedRelativePath: String?
    public let modelLabel: String
    public let totalDurationMs: Int
    public var workspacePath: String?

    public init(
        pass1HTML: String,
        critiqueNotes: String,
        finalHTML: String,
        savedRelativePath: String? = nil,
        modelLabel: String,
        totalDurationMs: Int,
        workspacePath: String? = nil
    ) {
        self.pass1HTML = pass1HTML
        self.critiqueNotes = critiqueNotes
        self.finalHTML = finalHTML
        self.savedRelativePath = savedRelativePath
        self.modelLabel = modelLabel
        self.totalDurationMs = totalDurationMs
        self.workspacePath = workspacePath
    }
}

// MARK: - Multi-Agent Orchestrator & AI Pro Intelligence Service

@MainActor
public final class MultiAgentOrchestratorService: ObservableObject {
    public static let shared = MultiAgentOrchestratorService()

    private static let queuedTasksKey = "3012.ai.queuedTasks.v1"
    private static let dailyBudgetKey = "3012.ai.dailyBudgetUSD.v1"

    private static let binaryExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "p12", "pfx", "cer", "crt", "der", "p8",
        "key", "mobileprovision", "provisionprofile", "keystore", "jks", "exe", "dll",
        "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    // #2 Multi-Agent Pipeline
    @Published public private(set) var stages: [MultiAgentStageRecord] = MultiAgentOrchestratorService.makeInitialStages()
    @Published public private(set) var isRunningPipeline: Bool = false
    @Published public private(set) var pipelineStatusMessage: String = ""
    @Published public private(set) var proposedEdits: [AgentProposedEdit] = []
    @Published public private(set) var pipelineError: String? = nil

    // #5 Visual Design-to-Code Loop
    @Published public private(set) var isRunningVisualLoop: Bool = false
    @Published public private(set) var visualLoopStatus: String = ""
    @Published public private(set) var visualResult: VisualDesignLoopResult? = nil
    @Published public private(set) var visualError: String? = nil

    // #7 Background Task Queue
    @Published public var queuedTasks: [AgentQueuedTask] = []
    @Published public private(set) var isRunningQueue: Bool = false
    @Published public private(set) var activeQueueTaskID: UUID? = nil
    @Published public private(set) var queueProposedEdits: [UUID: [AgentProposedEdit]] = [:]

    // #6 Token & Cost Telemetry
    @Published public private(set) var usageRecords: [AIUsageRecord] = []
    @Published public var dailyBudgetUSD: Double = 5.0 {
        didSet {
            let clamped = max(0.0, dailyBudgetUSD)
            if clamped != dailyBudgetUSD {
                dailyBudgetUSD = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.dailyBudgetKey)
        }
    }

    // #1, #3, #4 Live Workspace Index, Call Graph, Next-Edit & Rules
    @Published public private(set) var activeRuleDocs: [WorkspaceRuleDocument] = []
    @Published public private(set) var lastSemanticHits: [SemanticSearchHit] = []
    @Published public private(set) var lastCallers: [String] = []
    @Published public private(set) var lastCallGraphSymbol: String = ""
    @Published public private(set) var indexedFileCount: Int = 0
    @Published public private(set) var indexedSymbolCount: Int = 0
    @Published public private(set) var nextEditSuggestions: [NextEditSuggestion] = []

    private let semanticIndex = CodebaseSemanticIndex()
    private var indexedWorkspacePath: String? = nil
    private var nextEditWorkspacePath: String? = nil
    private var activeQueueWorkspacePath: String? = nil
    private let usageStore = AITokenUsageStore(maxRecords: 500)
    private var pipelineTask: Task<Void, Never>?
    private var visualTask: Task<Void, Never>?
    private var queueTask: Task<Void, Never>?
    private var activePipelineRunID = UUID()
    private var activeVisualRunID = UUID()
    private var activeQueueRunID = UUID()
    private var cancellables: Set<AnyCancellable> = []

    public var usageSummary: AITokenUsageSummary {
        usageStore.summarize()
    }

    public init() {
        if UserDefaults.standard.object(forKey: Self.dailyBudgetKey) != nil {
            self.dailyBudgetUSD = max(0.0, UserDefaults.standard.double(forKey: Self.dailyBudgetKey))
        }
        loadPersistedQueue()
        reloadUsageFromPersistence()

        NotificationCenter.default.publisher(for: AIAgentService.tokenUsageRecordedNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self else { return }
                if let rec = note.object as? AIUsageRecord {
                    _ = self.usageStore.record(rec)
                    self.usageRecords = self.usageStore.allRecords()
                } else {
                    self.reloadUsageFromPersistence()
                }
            }
            .store(in: &cancellables)
    }

    private static func makeInitialStages() -> [MultiAgentStageRecord] {
        [
            MultiAgentStageRecord(role: .architect),
            MultiAgentStageRecord(role: .coder),
            MultiAgentStageRecord(role: .reviewer)
        ]
    }

    private func isPinnedProfileBoundaryStillValid(
        pinnedProfileID: UUID,
        expectedBusinessIsolated: Bool,
        expectedBoundaryID: String?,
        aiService: AIAgentService
    ) -> Bool {
        guard let pinnedSnapshot = aiService.currentIsolationSnapshot(for: pinnedProfileID),
              pinnedSnapshot.isBusinessIsolated == expectedBusinessIsolated,
              pinnedSnapshot.boundaryID == expectedBoundaryID else {
            return false
        }
        guard let active = aiService.activeProfile,
              let activeSnapshot = aiService.currentIsolationSnapshot(for: active.id) else {
            return false
        }
        if activeSnapshot.isBusinessIsolated != expectedBusinessIsolated {
            return false
        }
        if expectedBusinessIsolated && activeSnapshot.boundaryID != expectedBoundaryID {
            return false
        }
        return true
    }

    // MARK: - #1, #3, #4 Workspace Rules, Semantic Index, Call Graph & Next-Edit

    public func refreshRulesAndIndex(workspace: WorkspaceManager) {
        let currentCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        if let previousCanon = indexedWorkspacePath, previousCanon != currentCanon {
            lastSemanticHits = []
            lastCallers = []
            lastCallGraphSymbol = ""
            if nextEditWorkspacePath != currentCanon {
                nextEditSuggestions = []
                nextEditWorkspacePath = nil
            }
            if let existingVisual = visualResult,
               let visualWorkspace = existingVisual.workspacePath,
               visualWorkspace != currentCanon {
                visualResult = nil
                visualLoopStatus = ""
                visualError = nil
            }
        }
        activeRuleDocs = WorkspaceRulesLoader.load(from: workspace.rootURL, maxTotalChars: 6000)
        let files = collectWorkspaceTextFiles(workspace: workspace, maxFiles: 200, maxBytesPerFile: 96 * 1024)
        semanticIndex.index(files: files)
        indexedWorkspacePath = currentCanon
        indexedFileCount = semanticIndex.indexedFileCount
        indexedSymbolCount = semanticIndex.symbolDefinitions.count
    }

    public func searchWorkspace(query: String, workspace: WorkspaceManager) {
        let currentCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if indexedWorkspacePath != currentCanon {
                refreshRulesAndIndex(workspace: workspace)
            }
            lastSemanticHits = []
            return
        }
        if semanticIndex.indexedFileCount == 0 || indexedWorkspacePath != currentCanon {
            refreshRulesAndIndex(workspace: workspace)
        }
        lastSemanticHits = semanticIndex.query(trimmed, topK: 8)
    }

    public func findCallers(symbol: String, workspace: WorkspaceManager? = nil) {
        let trimmed = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        lastCallGraphSymbol = trimmed
        guard !trimmed.isEmpty else {
            lastCallers = []
            return
        }
        if let workspace {
            let currentCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
            if semanticIndex.indexedFileCount == 0 || indexedWorkspacePath != currentCanon {
                refreshRulesAndIndex(workspace: workspace)
            }
        }
        lastCallers = semanticIndex.callers(of: trimmed)
    }

    public func computeNextEditPredictions(oldText: String, newText: String, workspace: WorkspaceManager) {
        let currentCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let files = collectWorkspaceTextFiles(workspace: workspace, maxFiles: 150, maxBytesPerFile: 96 * 1024)
        let predicted = NextEditPredictorCore.predictFollowUpEdits(
            oldText: oldText,
            newText: newText,
            targetFiles: files
        )
        nextEditWorkspacePath = currentCanon
        nextEditSuggestions = predicted.map { item in
            var copy = item
            copy.workspacePath = currentCanon
            return copy
        }
    }

    @discardableResult
    public func applyNextEditSuggestion(_ suggestion: NextEditSuggestion, workspace: WorkspaceManager) -> Bool {
        guard !workspace.isApplyingAgentCheckpoint else {
            pipelineError = "Đang áp dụng checkpoint khác; thử lại sau / Another checkpoint mutation is in progress."
            return false
        }
        let currentCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        if let boundPath = suggestion.workspacePath ?? nextEditWorkspacePath, boundPath != currentCanon {
            pipelineError = "Gợi ý sửa thuộc project khác / Next-edit suggestion belongs to another workspace."
            return false
        }
        guard !isBlockedTargetPath(suggestion.filePath, workspace: workspace),
              let currentContent = readSafeWorkspaceFile(relativePath: suggestion.filePath, workspace: workspace) else {
            return false
        }
        let usesCRLF = currentContent.contains("\r\n")
            && !currentContent.replacingOccurrences(of: "\r\n", with: "").contains("\n")
        var lines = currentContent.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let idx = suggestion.lineNumber - 1
        guard lines.indices.contains(idx) else { return false }

        if lines[idx] == suggestion.originalLine {
            lines[idx] = suggestion.suggestedLine
        } else if let fallbackIdx = lines.firstIndex(of: suggestion.originalLine) {
            lines[fallbackIdx] = suggestion.suggestedLine
        } else {
            return false
        }

        let joined = lines.joined(separator: usesCRLF ? "\r\n" : "\n")
        let saved = workspace.applyAgentFileEdit(relativePath: suggestion.filePath, newContent: joined)
        if saved {
            nextEditSuggestions.removeAll { $0.id == suggestion.id }
            pipelineError = nil
        }
        return saved
    }

    // MARK: - #2 Multi-Agent Pipeline (Architect -> Coder -> Reviewer)

    public func stopPipeline() {
        let previousRunID = activePipelineRunID
        activePipelineRunID = UUID()
        AgentBackgroundCoordinator.shared.endJob(id: previousRunID)
        pipelineTask?.cancel()
        pipelineTask = nil
        if isRunningPipeline {
            isRunningPipeline = false
            pipelineStatusMessage = "Stopped"
            for idx in stages.indices where stages[idx].status == .running {
                stages[idx].status = .cancelled
            }
        }
    }

    public func runMultiAgentPipeline(
        goal: String,
        workspace: WorkspaceManager,
        aiService: AIAgentService,
        projectAgent: ProjectAgentService
    ) async {
        let cleanGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanGoal.isEmpty, !isRunningPipeline else { return }
        guard let pinnedProfile = aiService.activeProfile,
              let pinnedIsolation = aiService.currentIsolationSnapshot(for: pinnedProfile.id) else {
            pipelineError = "No active AI provider configured. Open AI Settings first."
            return
        }
        let pinnedProfileID = pinnedProfile.id
        let pinnedBusinessIsolated = pinnedIsolation.isBusinessIsolated
        let pinnedBoundaryID = pinnedIsolation.boundaryID

        pipelineTask?.cancel()
        let runID = UUID()
        activePipelineRunID = runID
        isRunningPipeline = true
        pipelineError = nil
        proposedEdits = []
        stages = Self.makeInitialStages()
        pipelineStatusMessage = "Indexing workspace & rules…"
        AgentBackgroundCoordinator.shared.beginJob(id: runID, label: "Multi-Agent Pipeline")
        defer {
            AgentBackgroundCoordinator.shared.endJob(id: runID)
        }

        let boundRoot = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(boundRoot)

        let task = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.activePipelineRunID == runID {
                    self.isRunningPipeline = false
                    self.pipelineTask = nil
                }
            }

            self.refreshRulesAndIndex(workspace: workspace)
            let semanticHits = self.semanticIndex.query(cleanGoal, topK: 6)
            self.lastSemanticHits = semanticHits

            let rulesBlock = WorkspaceRulesLoader.mergedPromptBlock(from: self.activeRuleDocs)
            let semanticBlock = self.formatSemanticContext(hits: semanticHits, workspace: workspace, maxTotalChars: 14_000)
            let activeFileBlock = self.formatActiveFileContext(workspace: workspace)
            let treeSummary = workspace.workspaceSummaryTree()

            // Stage 1: Architect
            self.pipelineStatusMessage = "Stage 1/3: Architect designing plan…"
            self.stages[0].status = .running
            let archStart = Date()
            let archSystem = """
            You are Stage 1 (Principal Software Architect) in a 3-stage Multi-Agent Coding Pipeline inside 3012 Mobile IDE.
            Analyze the user goal and codebase context, then produce a crisp, actionable implementation specification:
            1. Affected files (exact relative paths)
            2. Interfaces / data flow / edge cases
            3. Step-by-step edit plan for the Coder stage
            4. Security & compatibility invariants to verify in Review
            Do NOT emit <file_edit> or <file_patch> blocks yet. Keep output concise and structured.
            \(rulesBlock.isEmpty ? "" : "\n\n" + rulesBlock)
            """
            let archUser = """
            Goal:
            \(cleanGoal)

            Workspace Tree:
            \(treeSummary)

            \(activeFileBlock)

            Top Semantically Relevant Files:
            \(semanticBlock)
            """
            let archRes = await aiService.collectSingleCompletionPinned(
                profileID: pinnedProfileID,
                expectedBusinessIsolated: pinnedBusinessIsolated,
                expectedIsolationBoundaryID: pinnedBoundaryID,
                systemPrompt: archSystem,
                history: [AIChatTurn(role: .user, text: archUser)]
            )
            let archMs = Int(Date().timeIntervalSince(archStart) * 1000)
            guard self.activePipelineRunID == runID else { return }
            if Task.isCancelled {
                self.stages[0].status = .cancelled
                return
            }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else {
                self.stages[0].status = .cancelled
                self.pipelineStatusMessage = "Aborted (workspace switched)"
                self.pipelineError = "Workspace changed while pipeline was running; aborted safely."
                return
            }
            guard self.isPinnedProfileBoundaryStillValid(
                pinnedProfileID: pinnedProfileID,
                expectedBusinessIsolated: pinnedBusinessIsolated,
                expectedBoundaryID: pinnedBoundaryID,
                aiService: aiService
            ) else {
                self.stages[0].status = .cancelled
                self.pipelineStatusMessage = "Aborted (AI profile/workspace boundary changed)"
                self.pipelineError = "AI profile or Business/Personal isolation boundary changed while pipeline was running; aborted safely."
                return
            }
            let architectSpec: String
            switch archRes {
            case .failure(let err):
                self.stages[0].status = .failed
                self.stages[0].durationMs = archMs
                self.stages[0].output = err.localizedDescription
                self.pipelineError = "Architect failed: \(err.localizedDescription)"
                return
            case .success(let val):
                architectSpec = val.text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.stages[0].status = .completed
                self.stages[0].durationMs = archMs
                self.stages[0].modelLabel = val.modelLabel
                self.stages[0].output = architectSpec
            }

            // Stage 2: Coder
            self.pipelineStatusMessage = "Stage 2/3: Coder generating patches…"
            self.stages[1].status = .running
            let coderStart = Date()
            let coderSystem = """
            You are Stage 2 (Senior Implementation Engineer) in a 3-stage Multi-Agent Coding Pipeline inside 3012 Mobile IDE.
            Implement the Architect's specification accurately.
            For existing files, emit surgical <file_patch path="relative/path"> blocks with SEARCH/REPLACE hunks:
            <file_patch path="relative/path/file.ext">
            <<<<<<< SEARCH
            exact existing lines
            =======
            replacement lines
            >>>>>>> REPLACE
            </file_patch>
            For new files or complete rewrites of short files, emit:
            <file_edit path="relative/path/file.ext">
            complete file content
            </file_edit>
            Do NOT wrap <file_patch> or <file_edit> in markdown code fences.
            \(rulesBlock.isEmpty ? "" : "\n\n" + rulesBlock)
            """
            let coderUser = """
            Original Goal:
            \(cleanGoal)

            Architect Specification (Stage 1):
            \(architectSpec)

            Relevant Codebase Context:
            \(activeFileBlock)
            \(semanticBlock)
            """
            let coderRes = await aiService.collectSingleCompletionPinned(
                profileID: pinnedProfileID,
                expectedBusinessIsolated: pinnedBusinessIsolated,
                expectedIsolationBoundaryID: pinnedBoundaryID,
                systemPrompt: coderSystem,
                history: [AIChatTurn(role: .user, text: coderUser)]
            )
            let coderMs = Int(Date().timeIntervalSince(coderStart) * 1000)
            guard self.activePipelineRunID == runID else { return }
            if Task.isCancelled {
                self.stages[1].status = .cancelled
                return
            }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else {
                self.stages[1].status = .cancelled
                self.pipelineStatusMessage = "Aborted (workspace switched)"
                self.pipelineError = "Workspace changed while pipeline was running; aborted safely."
                return
            }
            guard self.isPinnedProfileBoundaryStillValid(
                pinnedProfileID: pinnedProfileID,
                expectedBusinessIsolated: pinnedBusinessIsolated,
                expectedBoundaryID: pinnedBoundaryID,
                aiService: aiService
            ) else {
                self.stages[1].status = .cancelled
                self.pipelineStatusMessage = "Aborted (AI profile/workspace boundary changed)"
                self.pipelineError = "AI profile or Business/Personal isolation boundary changed while pipeline was running; aborted safely."
                return
            }
            let coderOutput: String
            switch coderRes {
            case .failure(let err):
                self.stages[1].status = .failed
                self.stages[1].durationMs = coderMs
                self.stages[1].output = err.localizedDescription
                self.pipelineError = "Coder failed: \(err.localizedDescription)"
                return
            case .success(let val):
                coderOutput = val.text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.stages[1].status = .completed
                self.stages[1].durationMs = coderMs
                self.stages[1].modelLabel = val.modelLabel
                self.stages[1].output = coderOutput
            }

            // Stage 3: Strict Security & Bug Reviewer
            self.pipelineStatusMessage = "Stage 3/3: Strict Reviewer auditing diff…"
            self.stages[2].status = .running
            let revStart = Date()
            let revSystem = """
            You are Stage 3 (Principal Security & Correctness Reviewer) in a 3-stage Multi-Agent Coding Pipeline.
            Audit Stage 2's proposed changes strictly for:
            - Logic bugs, off-by-one errors, nil/null crashes, concurrency races
            - Security vulnerabilities (injection, XSS, path traversal, secret leaks)
            - Missing imports, syntax errors, and edge-case regressions
            Start your response with either "VERDICT: APPROVED" or "VERDICT: REVISED" followed by concise audit notes.
            If any issue needs fixing, emit the corrected complete <file_patch> or <file_edit> blocks (not wrapped in code fences).
            \(rulesBlock.isEmpty ? "" : "\n\n" + rulesBlock)
            """
            let revUser = """
            Goal:
            \(cleanGoal)

            Architect Spec (Stage 1):
            \(String(architectSpec.prefix(4000)))

            Coder Proposal (Stage 2):
            \(String(coderOutput.prefix(14_000)))
            """
            let revRes = await aiService.collectSingleCompletionPinned(
                profileID: pinnedProfileID,
                expectedBusinessIsolated: pinnedBusinessIsolated,
                expectedIsolationBoundaryID: pinnedBoundaryID,
                systemPrompt: revSystem,
                history: [AIChatTurn(role: .user, text: revUser)]
            )
            let revMs = Int(Date().timeIntervalSince(revStart) * 1000)
            guard self.activePipelineRunID == runID else { return }
            if Task.isCancelled {
                self.stages[2].status = .cancelled
                return
            }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else {
                self.stages[2].status = .cancelled
                self.pipelineStatusMessage = "Aborted (workspace switched)"
                self.pipelineError = "Workspace changed while pipeline was running; aborted safely."
                return
            }
            guard self.isPinnedProfileBoundaryStillValid(
                pinnedProfileID: pinnedProfileID,
                expectedBusinessIsolated: pinnedBusinessIsolated,
                expectedBoundaryID: pinnedBoundaryID,
                aiService: aiService
            ) else {
                self.stages[2].status = .cancelled
                self.pipelineStatusMessage = "Aborted (AI profile/workspace boundary changed)"
                self.pipelineError = "AI profile or Business/Personal isolation boundary changed while pipeline was running; aborted safely."
                return
            }
            let reviewerOutput: String
            switch revRes {
            case .failure(let err):
                self.stages[2].status = .failed
                self.stages[2].durationMs = revMs
                self.stages[2].output = err.localizedDescription
                self.pipelineError = "Reviewer failed: \(err.localizedDescription)"
                return
            case .success(let val):
                reviewerOutput = val.text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.stages[2].status = .completed
                self.stages[2].durationMs = revMs
                self.stages[2].modelLabel = val.modelLabel
                self.stages[2].output = reviewerOutput
            }

            // Extract final edits: overlay Reviewer's edits onto Coder's edits by normalized path
            // so untouched Coder files are preserved and Reviewer <file_patch> hunks resolve
            // against Coder's working copy before falling back to disk.
            let diskFileReader: (String) -> String? = { [weak self] rel in
                guard let self else { return nil }
                return self.readSafeWorkspaceFile(relativePath: rel, workspace: workspace)
            }
            let (_, rawCoderEdits) = AIAgentService.extractFileEdits(from: coderOutput, existingFileReader: diskFileReader)
            let coderEdits = Self.deduplicateEditsByPath(rawCoderEdits)

            var coderWorkingContentByPath: [String: String] = [:]
            var originalBaselineByPath: [String: String?] = [:]
            var mergedByPath: [String: AgentProposedEdit] = [:]
            var orderedPaths: [String] = []

            for edit in coderEdits {
                let norm = Self.normalizedRelativePath(edit.relativePath)
                coderWorkingContentByPath[norm] = edit.newContent
                originalBaselineByPath[norm] = edit.previousContent
                let normalizedEdit = AgentProposedEdit(
                    relativePath: norm,
                    oldContent: edit.previousContent,
                    newContent: edit.newContent
                )
                mergedByPath[norm] = normalizedEdit
                if !orderedPaths.contains(norm) {
                    orderedPaths.append(norm)
                }
            }

            let reviewerFileReader: (String) -> String? = { rel in
                let norm = Self.normalizedRelativePath(rel)
                if let coderWorking = coderWorkingContentByPath[norm] {
                    return coderWorking
                }
                return diskFileReader(norm)
            }
            let (_, rawReviewerEdits) = AIAgentService.extractFileEdits(from: reviewerOutput, existingFileReader: reviewerFileReader)
            let reviewerEdits = Self.deduplicateEditsByPath(rawReviewerEdits)

            func overlayReviewerEdit(_ revEdit: AgentProposedEdit) {
                let norm = Self.normalizedRelativePath(revEdit.relativePath)
                let baseline: String?
                if let storedIdx = originalBaselineByPath.index(forKey: norm) {
                    baseline = originalBaselineByPath[storedIdx].value
                } else {
                    baseline = diskFileReader(norm)
                }
                mergedByPath[norm] = AgentProposedEdit(
                    relativePath: norm,
                    oldContent: baseline,
                    newContent: revEdit.newContent
                )
                if !orderedPaths.contains(norm) {
                    orderedPaths.append(norm)
                }
            }

            var reviewerCoveredPaths: Set<String> = []
            for revEdit in reviewerEdits {
                let norm = Self.normalizedRelativePath(revEdit.relativePath)
                reviewerCoveredPaths.insert(norm)
                overlayReviewerEdit(revEdit)
            }

            // Fallback: if Reviewer anchored a <file_patch> against disk instead of Coder's copy,
            // pick up any remaining paths without overwriting edits that succeeded against Coder.
            let (_, diskFallbackReviewerEdits) = AIAgentService.extractFileEdits(from: reviewerOutput, existingFileReader: diskFileReader)
            for revEdit in Self.deduplicateEditsByPath(diskFallbackReviewerEdits) {
                let norm = Self.normalizedRelativePath(revEdit.relativePath)
                guard !reviewerCoveredPaths.contains(norm) else { continue }
                reviewerCoveredPaths.insert(norm)
                overlayReviewerEdit(revEdit)
            }

            let chosenRaw = orderedPaths.compactMap { mergedByPath[$0] }
            let deduped = Self.deduplicateEditsByPath(chosenRaw)
            self.proposedEdits = deduped.compactMap { edit -> AgentProposedEdit? in
                guard !self.isBlockedTargetPath(edit.relativePath, workspace: workspace) else { return nil }
                var copy = edit
                copy.workspacePath = rootCanon
                return copy
            }
            self.pipelineStatusMessage = self.proposedEdits.isEmpty
                ? "Pipeline finished (no file edits emitted)."
                : "Pipeline complete — \(self.proposedEdits.count) file edit(s) ready for review."
            await projectAgent.record("multi-agent", "Goal: \(String(cleanGoal.prefix(120))) | edits: \(self.proposedEdits.count)", project: boundRoot)
        }

        pipelineTask = task
        await task.value
    }

    @discardableResult
    public func applyProposedEdit(
        _ edit: AgentProposedEdit,
        workspace: WorkspaceManager,
        projectAgent: ProjectAgentService
    ) async -> Bool {
        guard !workspace.isApplyingAgentCheckpoint else {
            pipelineError = "Đang áp dụng checkpoint khác; thử lại sau / Another checkpoint mutation is in progress."
            return false
        }
        let currentRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        guard edit.workspacePath == nil || edit.workspacePath == currentRoot else {
            pipelineError = "Đề xuất thuộc project khác / Proposal belongs to another workspace."
            return false
        }
        guard !isBlockedTargetPath(edit.relativePath, workspace: workspace) else {
            pipelineError = "File nhạy cảm hoặc chỉ đọc bị chặn / Sensitive or read-only file blocked: \(edit.relativePath)"
            return false
        }
        let change = ProjectFileChange(path: edit.relativePath, before: edit.previousContent, after: edit.newContent)
        do {
            try await projectAgent.applyVPSChanges([change], label: "Multi-Agent • \(edit.relativePath)", workspace: workspace)
            if let idx = proposedEdits.firstIndex(where: { $0.id == edit.id }) {
                proposedEdits[idx].state = .applied
            }
            pipelineError = nil
            return true
        } catch {
            pipelineError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func applyAllProposedEdits(
        workspace: WorkspaceManager,
        projectAgent: ProjectAgentService
    ) async -> Int {
        guard !workspace.isApplyingAgentCheckpoint else {
            pipelineError = "Đang áp dụng checkpoint khác; thử lại sau / Another checkpoint mutation is in progress."
            return 0
        }
        let pending = proposedEdits.filter { $0.state == .pending }
        guard !pending.isEmpty else { return 0 }
        let currentRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        guard pending.allSatisfy({ $0.workspacePath == nil || $0.workspacePath == currentRoot }) else {
            pipelineError = "Đề xuất thuộc project khác / Proposals belong to another workspace."
            return 0
        }
        let dedupedPending = Self.deduplicateEditsByPath(pending)
        guard dedupedPending.allSatisfy({ !isBlockedTargetPath($0.relativePath, workspace: workspace) }) else {
            pipelineError = "Có file nhạy cảm hoặc chỉ đọc bị chặn / Sensitive or read-only target file blocked."
            return 0
        }
        let changes = dedupedPending.map { ProjectFileChange(path: $0.relativePath, before: $0.previousContent, after: $0.newContent) }
        do {
            try await projectAgent.applyVPSChanges(changes, label: "Multi-Agent • \(dedupedPending.count) files", workspace: workspace)
            let appliedPaths = Set(dedupedPending.map(\.relativePath))
            for idx in proposedEdits.indices where proposedEdits[idx].state == .pending && appliedPaths.contains(proposedEdits[idx].relativePath) {
                proposedEdits[idx].state = .applied
            }
            pipelineError = nil
            return dedupedPending.count
        } catch {
            pipelineError = error.localizedDescription
            return 0
        }
    }

    public func rejectProposedEdit(id: UUID) {
        if let idx = proposedEdits.firstIndex(where: { $0.id == id }) {
            proposedEdits[idx].state = .rejected
        }
    }

    // MARK: - #5 Visual Design-to-Code Self-Checking Loop

    public func stopVisualLoop() {
        let previousRunID = activeVisualRunID
        activeVisualRunID = UUID()
        AgentBackgroundCoordinator.shared.endJob(id: previousRunID)
        visualTask?.cancel()
        visualTask = nil
        if isRunningVisualLoop {
            isRunningVisualLoop = false
            visualLoopStatus = "Stopped"
        }
    }

    public func runVisualDesignLoop(
        referenceImage: UIImage,
        instruction: String,
        workspace: WorkspaceManager,
        aiService: AIAgentService
    ) async {
        guard !isRunningVisualLoop else { return }
        guard let compressed = NativeDocumentPickerPresenter.downscaleAndCompress(
            referenceImage,
            maxDimension: 1280,
            quality: 0.80
        ) else {
            visualError = "Could not compress reference image."
            return
        }
        guard let profile = aiService.activeProfile,
              let pinnedIsolation = aiService.currentIsolationSnapshot(for: profile.id) else {
            visualError = "No active AI provider configured. Open AI Settings first."
            return
        }
        let pinnedProfileID = profile.id
        let pinnedBusinessIsolated = pinnedIsolation.isBusinessIsolated
        let pinnedBoundaryID = pinnedIsolation.boundaryID

        visualTask?.cancel()
        let runID = UUID()
        activeVisualRunID = runID
        isRunningVisualLoop = true
        visualError = nil
        visualResult = nil
        visualLoopStatus = "Pass 1/2: Generating responsive HTML/CSS/JS from design…"
        AgentBackgroundCoordinator.shared.beginJob(id: runID, label: "Visual Design Loop")
        defer {
            AgentBackgroundCoordinator.shared.endJob(id: runID)
        }

        let attachment = AIAttachmentImage(
            jpegData: compressed.data,
            width: compressed.width,
            height: compressed.height
        )
        let boundRoot = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(boundRoot)
        let cleanInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)

        let task = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.activeVisualRunID == runID {
                    self.isRunningVisualLoop = false
                    self.visualTask = nil
                }
            }

            let overallStart = Date()

            // Pass 1: Vision-to-Code HTML/CSS/JS
            let pass1System = """
            You are a senior frontend UI/UX engineer. Convert the attached reference image into a complete, self-contained single-file responsive HTML5 document (inline <style> and optional <script>).
            Match typography, color palette, spacing, hierarchy, border radii, shadows, and responsive mobile + desktop layout closely.
            Output the complete HTML inside a ```html ... ``` code block.
            """
            let pass1User = cleanInstruction.isEmpty
                ? "Recreate this UI design faithfully as a clean, responsive single-file HTML/CSS/JS page."
                : "Recreate this UI design faithfully as a responsive single-file HTML/CSS/JS page.\nAdditional instructions: \(cleanInstruction)"

            let pass1Res = await self.collectDirectStream(
                profileID: pinnedProfileID,
                systemPrompt: pass1System,
                history: [AIChatTurn(role: .user, text: pass1User, attachments: [attachment])],
                aiService: aiService
            )
            guard self.activeVisualRunID == runID, !Task.isCancelled else { return }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else {
                self.visualLoopStatus = "Aborted (workspace switched)"
                self.visualError = "Workspace changed while visual loop was running; aborted safely."
                return
            }
            guard self.isPinnedProfileBoundaryStillValid(
                pinnedProfileID: pinnedProfileID,
                expectedBusinessIsolated: pinnedBusinessIsolated,
                expectedBoundaryID: pinnedBoundaryID,
                aiService: aiService
            ) else {
                self.visualLoopStatus = "Aborted (AI profile/workspace boundary changed)"
                self.visualError = "AI profile or Business/Personal isolation boundary changed while visual loop was running; aborted safely."
                return
            }

            let pass1Raw: String
            let usedModel: String
            let usedProvider: String
            switch pass1Res {
            case .failure(let err):
                self.visualError = "Pass 1 failed: \(err.localizedDescription)"
                return
            case .success(let val):
                pass1Raw = val.text
                usedModel = val.modelLabel
                usedProvider = val.profileName
                let inTok = AITokenUsageStore.estimateTokens(for: pass1System + "\n" + pass1User) + 768
                let outTok = AITokenUsageStore.estimateTokens(for: pass1Raw)
                aiService.recordTokenTelemetry(
                    projectPath: boundRoot.path,
                    providerName: usedProvider,
                    modelID: usedModel,
                    promptText: pass1System + "\n" + pass1User,
                    outputText: pass1Raw,
                    exactInputTokens: inTok,
                    exactOutputTokens: outTok,
                    profileID: profile.id
                )
            }

            let pass1HTML = Self.extractHTMLDocument(from: pass1Raw)
            guard !pass1HTML.isEmpty else {
                self.visualError = "Pass 1 did not return valid HTML output."
                return
            }

            // Pass 2: Self-Critique & CSS Polish Loop
            self.visualLoopStatus = "Pass 2/2: Self-critiquing layout, contrast & mobile responsiveness…"
            let pass2System = """
            You are a strict design QA reviewer and CSS perfectionist.
            Compare the attached reference image against the Pass 1 HTML/CSS draft below.
            Audit these 5 checklist items:
            1. Layout hierarchy & alignment fidelity vs the reference image
            2. WCAG AA color contrast & typography legibility
            3. Spacing, padding rhythm & visual polish
            4. Mobile viewport responsiveness (390px iPhone up to desktop, zero horizontal overflow)
            5. Semantic HTML & accessibility (aria-label, button focus states, alt text)
            First output a concise `CRITIQUE:` bullet list (3-6 bullets) of exact fixes made, then output the COMPLETE polished HTML inside a ```html ... ``` block.
            """
            let pass2User = """
            Original instructions: \(cleanInstruction.isEmpty ? "(Faithful visual reproduction)" : cleanInstruction)

            Pass 1 HTML/CSS Draft:
            ```html
            \(String(pass1HTML.prefix(16_000)))
            ```
            """

            let pass2Res = await self.collectDirectStream(
                profileID: pinnedProfileID,
                systemPrompt: pass2System,
                history: [AIChatTurn(role: .user, text: pass2User, attachments: [attachment])],
                aiService: aiService
            )
            guard self.activeVisualRunID == runID, !Task.isCancelled else { return }
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else {
                self.visualLoopStatus = "Aborted (workspace switched)"
                self.visualError = "Workspace changed while visual loop was running; aborted safely."
                return
            }
            guard self.isPinnedProfileBoundaryStillValid(
                pinnedProfileID: pinnedProfileID,
                expectedBusinessIsolated: pinnedBusinessIsolated,
                expectedBoundaryID: pinnedBoundaryID,
                aiService: aiService
            ) else {
                self.visualLoopStatus = "Aborted (AI profile/workspace boundary changed)"
                self.visualError = "AI profile or Business/Personal isolation boundary changed while visual loop was running; aborted safely."
                return
            }

            let totalMs = Int(Date().timeIntervalSince(overallStart) * 1000)
            switch pass2Res {
            case .failure(let err):
                // Keep Pass 1 result usable even if Pass 2 hit a transient rate limit
                self.visualResult = VisualDesignLoopResult(
                    pass1HTML: pass1HTML,
                    critiqueNotes: "Pass 2 skipped (\(err.localizedDescription)). Showing Pass 1 output.",
                    finalHTML: pass1HTML,
                    savedRelativePath: nil,
                    modelLabel: "\(usedProvider) • \(usedModel)",
                    totalDurationMs: totalMs,
                    workspacePath: rootCanon
                )
                self.visualLoopStatus = "Pass 1 ready (Pass 2 fallback)."
            case .success(let val):
                let inTok = AITokenUsageStore.estimateTokens(for: pass2System + "\n" + pass2User) + 768
                let outTok = AITokenUsageStore.estimateTokens(for: val.text)
                aiService.recordTokenTelemetry(
                    projectPath: boundRoot.path,
                    providerName: val.profileName,
                    modelID: val.modelLabel,
                    promptText: pass2System + "\n" + pass2User,
                    outputText: val.text,
                    exactInputTokens: inTok,
                    exactOutputTokens: outTok,
                    profileID: profile.id
                )
                let polished = Self.extractHTMLDocument(from: val.text)
                let finalHTML = polished.isEmpty ? pass1HTML : polished
                let critique = Self.extractCritiqueNotes(from: val.text)
                self.visualResult = VisualDesignLoopResult(
                    pass1HTML: pass1HTML,
                    critiqueNotes: critique,
                    finalHTML: finalHTML,
                    savedRelativePath: nil,
                    modelLabel: "\(val.profileName) • \(val.modelLabel)",
                    totalDurationMs: totalMs,
                    workspacePath: rootCanon
                )
                self.visualLoopStatus = "2-Pass Visual Loop complete (\(totalMs) ms)."
            }
        }

        visualTask = task
        await task.value
    }

    @discardableResult
    public func saveVisualPreviewHTML(
        fileName: String = "design_preview.html",
        workspace: WorkspaceManager
    ) -> URL? {
        guard !workspace.isApplyingAgentCheckpoint else {
            visualError = "Đang áp dụng checkpoint khác; thử lại sau / Another checkpoint mutation is in progress."
            return nil
        }
        guard var current = visualResult, !current.finalHTML.isEmpty else { return nil }
        let currentCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        guard current.workspacePath == nil || current.workspacePath == currentCanon else {
            visualError = "Kết quả Visual Loop thuộc project khác / Visual design result belongs to another workspace."
            return nil
        }
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = (trimmed.isEmpty || !WorkspaceManager.isSafeRelativeSyncPath(trimmed))
            ? "design_preview.html"
            : trimmed
        guard !isBlockedTargetPath(safeName, workspace: workspace) else {
            visualError = "Không thể ghi đè file nhạy cảm hoặc chỉ đọc / Blocked sensitive or read-only target: \(safeName)"
            return nil
        }
        guard workspace.applyAgentFileEdit(relativePath: safeName, newContent: current.finalHTML) else {
            visualError = "Could not save \(safeName) into workspace."
            return nil
        }
        current.savedRelativePath = safeName
        visualResult = current
        visualError = nil
        return workspace.rootURL.appendingPathComponent(safeName)
    }

    // MARK: - #7 Background Task Queue Runner

    public func enqueueTask(_ goal: String, workspace: WorkspaceManager? = nil) {
        let boundPath = workspace.map { WorkspaceManager.canonicalPath($0.rootURL) } ?? indexedWorkspacePath
        if AgentTaskQueueEngine.enqueue(goal, workspacePath: boundPath, into: &queuedTasks) != nil {
            persistQueue()
        }
    }

    public func removeTask(id: UUID) {
        guard activeQueueTaskID != id else { return }
        queuedTasks.removeAll { $0.id == id && $0.status != .running }
        queueProposedEdits.removeValue(forKey: id)
        persistQueue()
    }

    public func clearCompletedTasks() {
        let beforeIDs = Set(queuedTasks.map(\.id))
        AgentTaskQueueEngine.clearCompleted(in: &queuedTasks)
        let afterIDs = Set(queuedTasks.map(\.id))
        for removed in beforeIDs.subtracting(afterIDs) {
            queueProposedEdits.removeValue(forKey: removed)
        }
        persistQueue()
    }

    public func stopQueue() {
        let previousRunID = activeQueueRunID
        let targetWorkspacePath = activeQueueWorkspacePath
        activeQueueRunID = UUID()
        activeQueueWorkspacePath = nil
        AgentBackgroundCoordinator.shared.endJob(id: previousRunID)
        queueTask?.cancel()
        queueTask = nil
        AgentTaskQueueEngine.cancelPending(in: &queuedTasks, workspacePath: targetWorkspacePath)
        isRunningQueue = false
        activeQueueTaskID = nil
        persistQueue()
    }

    public func runQueue(
        workspace: WorkspaceManager,
        aiService: AIAgentService,
        projectAgent: ProjectAgentService
    ) async {
        guard !isRunningQueue else { return }
        guard let pinnedProfile = aiService.activeProfile,
              let pinnedIsolation = aiService.currentIsolationSnapshot(for: pinnedProfile.id) else {
            pipelineError = "No active AI provider configured. Open AI Settings first."
            return
        }
        let pinnedProfileID = pinnedProfile.id
        let pinnedBusinessIsolated = pinnedIsolation.isBusinessIsolated
        let pinnedBoundaryID = pinnedIsolation.boundaryID
        let boundRoot = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(boundRoot)
        guard AgentTaskQueueEngine.nextPendingIndex(in: queuedTasks, workspacePath: rootCanon) != nil else {
            if queuedTasks.contains(where: { $0.status == .queued }) {
                pipelineError = "Các tác vụ trong hàng đợi thuộc project khác / Queued tasks belong to another workspace."
            }
            return
        }

        queueTask?.cancel()
        let runID = UUID()
        activeQueueRunID = runID
        activeQueueWorkspacePath = rootCanon
        isRunningQueue = true
        pipelineError = nil
        AgentBackgroundCoordinator.shared.beginJob(id: runID, label: "Agent Task Queue")
        defer {
            AgentBackgroundCoordinator.shared.endJob(id: runID)
        }

        let runner = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.activeQueueRunID == runID {
                    self.isRunningQueue = false
                    self.activeQueueTaskID = nil
                    self.activeQueueWorkspacePath = nil
                    self.queueTask = nil
                    self.persistQueue()
                }
            }

            self.refreshRulesAndIndex(workspace: workspace)
            let rulesBlock = WorkspaceRulesLoader.mergedPromptBlock(from: self.activeRuleDocs)
            let treeSummary = workspace.workspaceSummaryTree()

            while self.activeQueueRunID == runID,
                  !Task.isCancelled,
                  let nextIndex = AgentTaskQueueEngine.nextPendingIndex(in: self.queuedTasks, workspacePath: rootCanon) {
                guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else {
                    AgentTaskQueueEngine.cancelPending(in: &self.queuedTasks, workspacePath: rootCanon)
                    self.pipelineError = "Workspace changed while queue was running; stopped safely."
                    break
                }
                guard self.isPinnedProfileBoundaryStillValid(
                    pinnedProfileID: pinnedProfileID,
                    expectedBusinessIsolated: pinnedBusinessIsolated,
                    expectedBoundaryID: pinnedBoundaryID,
                    aiService: aiService
                ) else {
                    AgentTaskQueueEngine.cancelPending(in: &self.queuedTasks, workspacePath: rootCanon)
                    self.pipelineError = "AI profile or Business/Personal isolation boundary changed while queue was running; stopped safely."
                    break
                }
                if self.queuedTasks[nextIndex].workspacePath == nil {
                    self.queuedTasks[nextIndex].workspacePath = rootCanon
                }
                let taskID = self.queuedTasks[nextIndex].id
                let goal = self.queuedTasks[nextIndex].goal
                self.activeQueueTaskID = taskID
                let pinnedModelLabel = aiService.profile(id: pinnedProfileID)?.resolvedModelID ?? aiService.modelName
                AgentTaskQueueEngine.markRunning(at: nextIndex, in: &self.queuedTasks, modelLabel: pinnedModelLabel)
                self.persistQueue()

                let hits = self.semanticIndex.query(goal, topK: 5)
                let semanticBlock = self.formatSemanticContext(hits: hits, workspace: workspace, maxTotalChars: 10_000)

                let sysPrompt = """
                You are an autonomous background coding worker inside 3012 Mobile IDE.
                Complete the assigned coding goal thoroughly and concisely.
                Emit surgical <file_patch path="..."> SEARCH/REPLACE blocks for existing files or <file_edit path="..."> for new files (without markdown fences).
                Provide a brief summary of findings and changes.
                \(rulesBlock.isEmpty ? "" : "\n\n" + rulesBlock)
                """
                let userPrompt = """
                Queued Task Goal:
                \(goal)

                Workspace Tree:
                \(treeSummary)

                Relevant Files:
                \(semanticBlock)
                """

                let res = await aiService.collectSingleCompletionPinned(
                    profileID: pinnedProfileID,
                    expectedBusinessIsolated: pinnedBusinessIsolated,
                    expectedIsolationBoundaryID: pinnedBoundaryID,
                    systemPrompt: sysPrompt,
                    history: [AIChatTurn(role: .user, text: userPrompt)]
                )

                guard self.activeQueueRunID == runID else { return }
                if Task.isCancelled {
                    AgentTaskQueueEngine.cancelPending(in: &self.queuedTasks, workspacePath: rootCanon)
                    break
                }
                guard WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon else {
                    AgentTaskQueueEngine.cancelPending(in: &self.queuedTasks, workspacePath: rootCanon)
                    self.pipelineError = "Workspace changed while queue was running; stopped safely."
                    break
                }
                guard self.isPinnedProfileBoundaryStillValid(
                    pinnedProfileID: pinnedProfileID,
                    expectedBusinessIsolated: pinnedBusinessIsolated,
                    expectedBoundaryID: pinnedBoundaryID,
                    aiService: aiService
                ) else {
                    AgentTaskQueueEngine.cancelPending(in: &self.queuedTasks, workspacePath: rootCanon)
                    self.pipelineError = "AI profile or Business/Personal isolation boundary changed while queue was running; stopped safely."
                    break
                }

                guard let currentIndex = self.queuedTasks.firstIndex(where: { $0.id == taskID }) else {
                    continue
                }

                switch res {
                case .failure(let err):
                    AgentTaskQueueEngine.markFinished(
                        at: currentIndex,
                        in: &self.queuedTasks,
                        succeeded: false,
                        report: err.localizedDescription
                    )
                case .success(let val):
                    let fileReader: (String) -> String? = { [weak self] rel in
                        guard let self else { return nil }
                        return self.readSafeWorkspaceFile(relativePath: rel, workspace: workspace)
                    }
                    let (cleaned, parsedEdits) = AIAgentService.extractFileEdits(from: val.text, existingFileReader: fileReader)
                    let deduped = Self.deduplicateEditsByPath(parsedEdits)
                    let tagged = deduped.compactMap { item -> AgentProposedEdit? in
                        guard !self.isBlockedTargetPath(item.relativePath, workspace: workspace) else { return nil }
                        var copy = item
                        copy.workspacePath = rootCanon
                        return copy
                    }
                    if !tagged.isEmpty {
                        self.queueProposedEdits[taskID] = tagged
                    }
                    let editNote = tagged.isEmpty
                        ? ""
                        : "\n\n[Proposed edits: \(tagged.map(\.relativePath).joined(separator: ", "))]"
                    let finalReport = (cleaned.isEmpty ? val.text : cleaned) + editNote
                    AgentTaskQueueEngine.markFinished(
                        at: currentIndex,
                        in: &self.queuedTasks,
                        succeeded: true,
                        report: String(finalReport.prefix(4000)),
                        modelLabel: val.modelLabel
                    )
                    await projectAgent.record("queue-task", "Completed: \(String(goal.prefix(100)))", project: boundRoot)
                }
                guard self.activeQueueRunID == runID else { return }
                self.persistQueue()
            }
        }

        queueTask = runner
        await runner.value
    }

    @discardableResult
    public func applyQueueTaskEdits(
        taskID: UUID,
        workspace: WorkspaceManager,
        projectAgent: ProjectAgentService
    ) async -> Int {
        guard !workspace.isApplyingAgentCheckpoint else {
            pipelineError = "Đang áp dụng checkpoint khác; thử lại sau / Another checkpoint mutation is in progress."
            return 0
        }
        guard var edits = queueProposedEdits[taskID] else { return 0 }
        let pending = edits.filter { $0.state == .pending }
        guard !pending.isEmpty else { return 0 }
        let currentRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        if let task = queuedTasks.first(where: { $0.id == taskID }),
           let taskWorkspace = task.workspacePath,
           taskWorkspace != currentRoot {
            pipelineError = "Đề xuất hàng đợi thuộc project khác / Queued proposals belong to another workspace."
            return 0
        }
        guard pending.allSatisfy({ $0.workspacePath == nil || $0.workspacePath == currentRoot }) else {
            pipelineError = "Đề xuất hàng đợi thuộc project khác / Queued proposals belong to another workspace."
            return 0
        }

        let dedupedPending = Self.deduplicateEditsByPath(pending)
        guard dedupedPending.allSatisfy({ !isBlockedTargetPath($0.relativePath, workspace: workspace) }) else {
            pipelineError = "Có file nhạy cảm hoặc chỉ đọc bị chặn / Sensitive or read-only target file blocked."
            return 0
        }
        let changes = dedupedPending.map { ProjectFileChange(path: $0.relativePath, before: $0.previousContent, after: $0.newContent) }
        do {
            try await projectAgent.applyVPSChanges(changes, label: "Queue Task • \(dedupedPending.count) files", workspace: workspace)
            let appliedPaths = Set(dedupedPending.map(\.relativePath))
            for idx in edits.indices where edits[idx].state == .pending && appliedPaths.contains(edits[idx].relativePath) {
                edits[idx].state = .applied
            }
            queueProposedEdits[taskID] = edits
            pipelineError = nil
            return dedupedPending.count
        } catch {
            pipelineError = error.localizedDescription
            return 0
        }
    }

    // MARK: - #6 Token Usage Persistence & Telemetry

    @discardableResult
    public func recordUsage(
        projectName: String,
        providerName: String,
        modelID: String,
        inputTokens: Int,
        outputTokens: Int
    ) -> AIUsageRecord {
        let rec = usageStore.record(
            projectName: projectName.isEmpty ? "Workspace" : projectName,
            providerName: providerName,
            modelID: modelID,
            inputTokens: inputTokens,
            outputTokens: outputTokens
        )
        usageRecords = usageStore.allRecords()
        persistUsage()
        return rec
    }

    public func resetUsageStats() {
        usageStore.clear()
        usageRecords = []
        UserDefaults.standard.removeObject(forKey: AIAgentService.tokenUsageStorageKey)
    }

    public func reloadUsageFromPersistence() {
        if let data = UserDefaults.standard.data(forKey: AIAgentService.tokenUsageStorageKey) {
            _ = usageStore.decodeJSON(data)
        }
        usageRecords = usageStore.allRecords()
    }

    private func persistUsage() {
        if let data = usageStore.encodeJSON() {
            UserDefaults.standard.set(data, forKey: AIAgentService.tokenUsageStorageKey)
        }
    }

    // MARK: - Queue Persistence

    private func loadPersistedQueue() {
        guard let data = UserDefaults.standard.data(forKey: Self.queuedTasksKey),
              var decoded = try? JSONDecoder().decode([AgentQueuedTask].self, from: data) else {
            return
        }
        for idx in decoded.indices where decoded[idx].status == .running {
            decoded[idx].status = .queued
        }
        queuedTasks = decoded
    }

    private func persistQueue() {
        if let data = try? JSONEncoder().encode(queuedTasks) {
            UserDefaults.standard.set(data, forKey: Self.queuedTasksKey)
        }
    }

    // MARK: - Workspace File & Stream Helpers

    private nonisolated static func normalizedRelativePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
    }

    private static func deduplicateEditsByPath(_ edits: [AgentProposedEdit]) -> [AgentProposedEdit] {
        var latestIndexByPath: [String: Int] = [:]
        for (idx, edit) in edits.enumerated() {
            latestIndexByPath[normalizedRelativePath(edit.relativePath)] = idx
        }
        return edits.enumerated().compactMap { idx, edit in
            latestIndexByPath[normalizedRelativePath(edit.relativePath)] == idx ? edit : nil
        }
    }

    private func canonicalResolvedTargetPath(for relativePath: String, rootURL: URL) -> String? {
        let fm = FileManager.default
        let url = rootURL.appendingPathComponent(relativePath)
        var ancestor = url
        var suffix: [String] = []
        while !fm.fileExists(atPath: ancestor.path) {
            if let attrs = try? fm.attributesOfItem(atPath: ancestor.path),
               attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                return nil
            }
            suffix.insert(ancestor.lastPathComponent, at: 0)
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return nil }
            ancestor = parent
        }
        var resolved = ancestor.resolvingSymlinksInPath().standardizedFileURL
        for component in suffix {
            resolved.appendPathComponent(component)
        }
        return WorkspaceManager.canonicalPath(resolved)
    }

    private func isBlockedTargetPath(_ relativePath: String, workspace: WorkspaceManager) -> Bool {
        let clean = Self.normalizedRelativePath(relativePath)
        guard WorkspaceManager.isSafeRelativeSyncPath(clean),
              !AgentContextSecretGuard.isSensitivePath(clean) else {
            return true
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let targetCanon = canonicalResolvedTargetPath(for: clean, rootURL: workspace.rootURL),
              targetCanon.hasPrefix(rootPrefix) else {
            return true
        }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        if AgentContextSecretGuard.isSensitivePath(resolvedRel)
            || AgentContextSecretGuard.isSensitivePath(targetCanon) {
            return true
        }
        if let open = workspace.openTabs.first(where: {
            WorkspaceManager.canonicalPath($0.fileURL) == targetCanon
        }), open.isReadOnlyLargeFile || open.requiresDiskReview {
            return true
        }
        return false
    }

    private func collectWorkspaceTextFiles(
        workspace: WorkspaceManager,
        maxFiles: Int,
        maxBytesPerFile: Int
    ) -> [(path: String, content: String)] {
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        var openTabMap: [String: String] = [:]
        var blockedCanonPaths: Set<String> = []
        for tab in workspace.openTabs {
            let tabCanon = WorkspaceManager.canonicalPath(tab.fileURL)
            if tab.isReadOnlyLargeFile || tab.requiresDiskReview {
                blockedCanonPaths.insert(tabCanon)
                continue
            }
            guard let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
                  !AgentContextSecretGuard.isSensitivePath(rel),
                  !AgentContextSecretGuard.isSensitivePath(tabCanon) else {
                blockedCanonPaths.insert(tabCanon)
                continue
            }
            openTabMap[rel] = tab.content
        }

        let urls = workspace.flattenFiles(in: workspace.fileTree)
        var results: [(path: String, content: String)] = []
        var seen: Set<String> = []

        for url in urls {
            guard results.count < maxFiles else { break }
            let ext = url.pathExtension.lowercased()
            if Self.binaryExtensions.contains(ext) { continue }
            let targetCanon = WorkspaceManager.canonicalPath(url)
            guard targetCanon.hasPrefix(rootPrefix),
                  !blockedCanonPaths.contains(targetCanon) else {
                continue
            }
            let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
            guard let rel = workspace.relativePathIfInsideRoot(url),
                  !seen.contains(rel),
                  !AgentContextSecretGuard.isSensitivePath(rel),
                  !AgentContextSecretGuard.isSensitivePath(resolvedRel),
                  !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
                continue
            }
            seen.insert(rel)
            if let live = openTabMap[rel], live.utf8.count <= maxBytesPerFile {
                results.append((rel, live))
            } else if let disk = TextFileTransaction.readSnapshot(at: url, maxBytes: maxBytesPerFile),
                      !disk.isEmpty {
                results.append((rel, disk))
            }
        }
        return results
    }

    private func readSafeWorkspaceFile(relativePath: String, workspace: WorkspaceManager) -> String? {
        let clean = Self.normalizedRelativePath(relativePath)
        guard WorkspaceManager.isSafeRelativeSyncPath(clean),
              !AgentContextSecretGuard.isSensitivePath(clean) else {
            return nil
        }
        let targetURL = workspace.rootURL.appendingPathComponent(clean)
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else {
            return nil
        }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !AgentContextSecretGuard.isSensitivePath(resolvedRel),
              !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
            return nil
        }
        if let open = workspace.openTabs.first(where: {
            WorkspaceManager.canonicalPath($0.fileURL) == targetCanon
        }) {
            if open.isReadOnlyLargeFile || open.requiresDiskReview {
                return nil
            }
            return open.content
        }
        return TextFileTransaction.readSnapshot(at: targetURL, maxBytes: 256 * 1024)
    }

    private func formatActiveFileContext(workspace: WorkspaceManager) -> String {
        guard let tab = workspace.activeTab else { return "Active file: None" }
        guard let rel = workspace.relativePathIfInsideRoot(tab.fileURL) else {
            return "Active file: [skipped: outside workspace root]"
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(tab.fileURL)
        guard targetCanon.hasPrefix(rootPrefix) else {
            return "Active file: [skipped: outside workspace root]"
        }
        let canonicalRel = String(targetCanon.dropFirst(rootPrefix.count))
        let logicalRel: String? = {
            func normalizePrivatePrefix(_ raw: String) -> String {
                var p = raw
                if p.hasPrefix("/private/var/") || p.hasPrefix("/private/tmp/") {
                    p = String(p.dropFirst("/private".count))
                }
                while p.count > 1 && p.hasSuffix("/") {
                    p.removeLast()
                }
                return p
            }
            let r = normalizePrivatePrefix(workspace.rootURL.standardizedFileURL.path)
            let t = normalizePrivatePrefix(tab.fileURL.standardizedFileURL.path)
            let pre = r == "/" ? "/" : r + "/"
            guard t.hasPrefix(pre) else { return nil }
            let sub = String(t.dropFirst(pre.count))
            return sub.isEmpty ? nil : sub
        }()
        if WorkspaceManager.hasSymlinkInRelativeChain(rel, under: workspace.rootURL)
            || (logicalRel.map { WorkspaceManager.hasSymlinkInRelativeChain($0, under: workspace.rootURL) } ?? false) {
            return "Active file: \(rel) [skipped: symlinked path]"
        }
        if AgentContextSecretGuard.isSensitivePath(rel)
            || (logicalRel.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false)
            || AgentContextSecretGuard.isSensitivePath(canonicalRel)
            || AgentContextSecretGuard.isSensitivePath(targetCanon) {
            return "Active file: \(rel) [redacted by 3012 Secret Guard]"
        }
        if tab.isReadOnlyLargeFile || tab.requiresDiskReview {
            return "Active file: \(rel) [skipped: read-only large file or pending disk review]"
        }
        return "Active file (\(rel)):\n\(String(tab.content.prefix(4500)))"
    }

    private func formatSemanticContext(
        hits: [SemanticSearchHit],
        workspace: WorkspaceManager,
        maxTotalChars: Int
    ) -> String {
        guard !hits.isEmpty else { return "(No semantic matches found)" }
        var remaining = maxTotalChars
        var blocks: [String] = []
        for hit in hits {
            guard remaining > 200 else { break }
            guard let content = readSafeWorkspaceFile(relativePath: hit.filePath, workspace: workspace) else {
                continue
            }
            let perFileCap = min(remaining, 3200)
            let clipped = String(content.prefix(perFileCap))
            remaining -= clipped.count
            let symLine = hit.symbols.isEmpty ? "" : " | symbols: \(hit.symbols.joined(separator: ", "))"
            blocks.append("=== \(hit.filePath) (score: \(String(format: "%.2f", hit.score))\(symLine)) ===\n\(clipped)")
        }
        return blocks.isEmpty ? "(No readable semantic matches)" : blocks.joined(separator: "\n\n")
    }

    private func collectDirectStream(
        profileID: UUID,
        systemPrompt: String,
        history: [AIChatTurn],
        aiService: AIAgentService
    ) async -> Result<(text: String, modelLabel: String, profileName: String), AIProviderError> {
        let prepared = await aiService.streamDirectTurn(
            profileID: profileID,
            systemPrompt: systemPrompt,
            history: history
        )
        switch prepared {
        case .failure(let err):
            return .failure(err)
        case .success(let req):
            var acc = ""
            do {
                for try await chunk in req.stream {
                    if Task.isCancelled { return .failure(.unavailable("Cancelled")) }
                    acc += chunk
                }
                return .success((acc, req.modelLabel, req.profileName))
            } catch {
                return .failure(.unavailable(error.localizedDescription))
            }
        }
    }

    static func extractHTMLDocument(from rawText: String) -> String {
        let pattern = #"```(?:html|htm)?\s*\r?\n([\s\S]*?)```"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let ns = rawText as NSString
            let matches = regex.matches(in: rawText, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let candidate = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let low = candidate.lowercased()
                if low.contains("<!doctype") || low.contains("<html") || low.contains("<body") || low.contains("<div") {
                    return candidate
                }
            }
        }
        if let start = rawText.range(of: "<!doctype html", options: [.caseInsensitive])
            ?? rawText.range(of: "<html", options: [.caseInsensitive]) {
            let sliced = rawText[start.lowerBound...]
            if let end = sliced.range(of: "</html>", options: [.caseInsensitive, .backwards]) {
                return String(sliced[..<end.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return String(sliced).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    static func extractCritiqueNotes(from rawText: String) -> String {
        if let fenceRange = rawText.range(of: "```") {
            let prefix = rawText[..<fenceRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty {
                return String(prefix.prefix(1200))
            }
        }
        return "Polished layout hierarchy, contrast, spacing, mobile viewport & accessibility."
    }
}
