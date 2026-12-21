import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Studio AI Mobile Workspace Side Panel

public struct AIAgentSidePanel: View {
    @Environment(\.appInteractions) var appInteractions
    @ObservedObject var aiService: AIAgentService
    let onDeviceAgent: OnDeviceAgentService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var localAuth: LocalAIAuthService
    @ObservedObject var codexAccount: CodexAccountService

    var intelligence: CodeIntelligenceService?
    var gitService: GitService?
    var theosService: TheosBuildService?
    var onClose: () -> Void
    var isFullScreenMode: Bool
    var onToggleFullScreen: (() -> Void)?
    var onCaptureLivePreview: (() async -> Data?)?
    var onInsertCodeInEditor: ((String) -> Void)?

    // UI & cached state (NEVER observes streamState, quotaTracker, or mid-run onDeviceAgent updates!)
    @Environment(\.accessibilityReduceMotion) var reduceAgentMotion
    @State var showAgentModels = false
    @Environment(\.dynamicTypeSize) var starterTypeSize
    @State var starterDraft: AgentStarterDraft?
    @State var expandedStarters = false
    @State var showHistoryDrawer: Bool = false
    @State var editDraftText: String? = nil
    @State var editDraftImages: [AIAttachmentImage]? = nil
    @State var annotatedImageUpdate: AIAnnotatedImageUpdate? = nil
    @State var statusNotice: String? = nil
    @State var activeSheet: AgentPanelSheet? = nil
    @State var pendingPostSheetAction: (() -> Void)? = nil
    @State var activeAlert: AgentPanelAlert? = nil
    @State var pendingFollowUpAlert: AgentPanelAlert? = nil
    @State var lastAlertDismissedAt: Date = .distantPast
    @State var followUpAlertTask: Task<Void, Never>? = nil
    @State var newSkillCmd: String = ""
    @State var newSkillTitle: String = ""
    @State var newSkillInstruction: String = ""
    @State var showContextInspector: Bool = false
    @State var workspaceCacheTask: Task<Void, Never>?
    @State var cachedWorkspaceTree: String = ""
    @State var cachedRelativeFilePaths: [String] = []
    @State var cachedContextUsage: AgentContextUsage = AgentContextUsage(usedTokens: 0, windowTokens: 128_000)
    @State var autoFollowBottom: Bool = true
    @State var forceScrollToBottomNonce: Int = 0
    @State var lastBottomAnchorMaxY: CGFloat = 0
    @State var lastViewportHeight: CGFloat = 0
    @State var isAgentRunning: Bool = false
    @State var isSubmittingPrompt: Bool = false
    @State var isReviewingAlternateModel: Bool = false
    @State var isRollingBackLastRun: Bool = false
    @State var isCapturingEmptyStatePreview: Bool = false
    @State var isRunningCodeSnippet: Bool = false
    @State var suppressNextQueueDrain: Bool = false
    @State var wasBusyForAutoSpeak: Bool = false
    @State var lastAutoSpokenMessageID: UUID? = nil
    @State var observedCheckpointRoot: String = ""
    @State var observedCheckpointStates: [UUID: ProjectCheckpoint.State] = [:]
    @State var measuredPanelWidth: CGFloat = 0

    public init(
        aiService: AIAgentService,
        onDeviceAgent: OnDeviceAgentService,
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        preferences: EditorPreferences,
        projectAgent: ProjectAgentService,
        sshService: SSHWorkspaceService,
        intelligence: CodeIntelligenceService? = nil,
        gitService: GitService? = nil,
        theosService: TheosBuildService? = nil,
        onClose: @escaping () -> Void,
        isFullScreenMode: Bool = false,
        onToggleFullScreen: (() -> Void)? = nil,
        onCaptureLivePreview: (() async -> Data?)? = nil,
        onInsertCodeInEditor: ((String) -> Void)? = nil
    ) {
        self.aiService = aiService
        self.onDeviceAgent = onDeviceAgent
        self.workspace = workspace
        self.runner = runner
        self.preferences = preferences
        self.projectAgent = projectAgent
        self.sshService = sshService
        self._localAuth = ObservedObject(wrappedValue: aiService.localAuth)
        self._codexAccount = ObservedObject(wrappedValue: aiService.codexAccount)
        self.intelligence = intelligence
        self.gitService = gitService
        self.theosService = theosService
        self.onClose = onClose
        self.isFullScreenMode = isFullScreenMode
        self.onToggleFullScreen = onToggleFullScreen
        self.onCaptureLivePreview = onCaptureLivePreview
        self.onInsertCodeInEditor = onInsertCodeInEditor
    }

    var isBusy: Bool {
        aiService.isThinking || isAgentRunning
    }

    var isVN: Bool {
        preferences.appLanguage == .vietnamese
    }

    var activeBrand: AIProviderBrand? {
        aiService.activeProfile?.chatBrand ?? aiService.activeProfile?.displayBrand
    }

    var activeProviderTitle: String {
        AIChatBrandingHelper.providerDisplayName(for: aiService.activeProfile)
    }

    var activeModelShortLabel: String {
        AIChatBrandingHelper.shortModelName(aiService.modelName, fallback: activeProviderTitle)
    }

    var latestMessagePlan: AgentExecutionPlan? {
        aiService.messages.last(where: { $0.executionPlan != nil })?.executionPlan
    }

    var latestPendingDiffContext: (messageID: UUID, edits: [AgentProposedEdit])? {
        for msg in aiService.messages.reversed() {
            let pending = msg.proposedEdits.filter { $0.state == .pending }
            if !pending.isEmpty {
                return (msg.id, pending)
            }
        }
        return nil
    }

    var shouldShowConditionalStatusStrip: Bool {
        isActiveProfileBusinessIsolated()
            || cachedContextUsage.ratio >= 0.50
            || showContextInspector
    }

    var activeAlertTitle: String {
        guard let alert = activeAlert else { return "" }
        switch alert {
        case .confirmLocalWorkspaceSwitch:
            return preferences.tr("Chuyển Workspace ChatGPT?", "Switch ChatGPT Workspace?")
        case .confirmCodexWorkspaceSwitch:
            return preferences.tr("Chuyển Workspace Codex?", "Switch Codex Workspace?")
        case .confirmQuotaFallbackCrossBoundary:
            return preferences.tr(
                "Xác nhận đổi ranh giới Personal ↔ Business?",
                "Confirm Personal ↔ Business Switch?"
            )
        case .confirmTimeTravel:
            return preferences.tr("Quay lại mốc hội thoại này?", "Time-Travel to This Message?")
        case .notice(let title, _):
            return title
        }
    }
}
