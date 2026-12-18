import Darwin
import Foundation
import SwiftUI
import UIKit

struct AgentChatBottomAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

extension View {
    @ViewBuilder
    func compatibleInteractiveKeyboardDismiss() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }
}

// MARK: - Unified Sheet & Alert Enums (Zero Stacked Modals/Alerts)

enum AgentPanelSheet: Identifiable {
    case projectTools(initialCommand: String?)
    case config
    case quotaUsage
    case skillCreator
    case aiArena
    case hunkDiff(messageID: UUID, edits: [AgentProposedEdit])
    case imagePreview(AIAttachmentImage)
    case imageAnnotator(AIAttachmentImage)
    case codeCanvas(language: String, code: String)
    case memoryManager

    var id: String {
        switch self {
        case .projectTools(let cmd):
            return "projectTools-\(cmd ?? "none")"
        case .config:
            return "config"
        case .quotaUsage:
            return "quotaUsage"
        case .skillCreator:
            return "skillCreator"
        case .aiArena:
            return "aiArena"
        case .hunkDiff(let messageID, let edits):
            let firstID = edits.first?.id.uuidString ?? "empty"
            return "hunkDiff-\(messageID.uuidString)-\(firstID)-\(edits.count)"
        case .imagePreview(let img):
            return "imagePreview-\(img.id.uuidString)"
        case .imageAnnotator(let img):
            return "imageAnnotator-\(img.id.uuidString)"
        case .codeCanvas(let language, let code):
            return "codeCanvas-\(language)-\(code.count)-\(code.hashValue)"
        case .memoryManager:
            return "memoryManager"
        }
    }
}

enum AgentPanelAlert: Identifiable {
    case confirmLocalWorkspaceSwitch(
        accountID: UUID,
        target: LocalChatGPTWorkspace,
        sourceLabel: String,
        crossesBoundary: Bool
    )
    case confirmCodexWorkspaceSwitch(
        target: CodexWorkspace,
        sourceLabel: String
    )
    case confirmQuotaFallbackCrossBoundary(AIQuotaFallbackRecommendation)
    case confirmTimeTravel(
        messageID: UUID,
        checkpointIDs: [UUID],
        preview: String,
        originSessionID: UUID?
    )
    case notice(title: String, message: String)

    var id: String {
        switch self {
        case .confirmLocalWorkspaceSwitch(let accountID, let target, _, _):
            return "ws-local-\(accountID.uuidString)-\(target.id)"
        case .confirmCodexWorkspaceSwitch(let target, _):
            return "ws-codex-\(target.id)"
        case .confirmQuotaFallbackCrossBoundary(let rec):
            return "quota-fallback-cross-\(rec.targetProfileID.uuidString)"
        case .confirmTimeTravel(let messageID, _, _, let originSessionID):
            return "timetravel-\(messageID.uuidString)-\(originSessionID?.uuidString ?? "none")"
        case .notice(let title, let message):
            return "notice-\(title)-\(message.prefix(24))"
        }
    }
}

// MARK: - Decoupled Leaf Subviews (Prevent Message Timeline Invalidations)

/// Leaf observer that ONLY re-renders when `AIQuotaTrackerService.shared` or `CloudAccountService.shared` updates.
struct StudioActiveQuotaPill: View {
    @ObservedObject private var quotaTracker = AIQuotaTrackerService.shared
    @ObservedObject private var cloudAccount = CloudAccountService.shared
    let profile: AIProviderProfile?
    let localAccounts: [LocalAIAccountRecord]
    let theme: StudioAIChatTheme

    var body: some View {
        Group {
            let _ = quotaTracker.revision
            if let profile,
               profile.presetID == CloudAccountCore.cloudPresetID,
               profile.format != .customPost,
               CloudAccountCore.isMatchingCloudGatewayBaseURL(
                   profile.baseURL,
                   configuredBaseURL: cloudAccount.currentBaseURL
               ),
               cloudAccount.isSignedIn {
                if let q = cloudAccount.quota {
                    let peakFrac = max(
                        max(q.dayRequestUsedFraction, q.dayTokenUsedFraction),
                        max(q.monthRequestUsedFraction, q.monthTokenUsedFraction)
                    )
                    let dotColor = peakFrac >= 0.75 ? StudioProgressBar.statusColor(for: peakFrac) : theme.positive
                    HStack(spacing: 4) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 5, height: 5)
                        Text(q.dailyRequestsLimit > 0 ? "\(q.planName) • \(q.dayRequestsRemaining)" : q.planName)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(peakFrac >= 0.85 ? dotColor : theme.textSecondary)
                            .lineLimit(1)
                    }
                } else if let u = cloudAccount.user {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(theme.positive)
                            .frame(width: 5, height: 5)
                        Text(u.planName)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(theme.textSecondary)
                    }
                }
            } else if let profile {
                let status = quotaTracker.status(for: profile, localAccounts: localAccounts)
                if !status.policy.isUnlimitedLocal {
                    let primaryFrac = status.primarySummary.usedFraction ?? 0
                    let weeklyFrac = status.weeklySummary.usedFraction ?? 0
                    let peakFrac = max(primaryFrac, weeklyFrac)
                    let isLive = status.primarySummary.isLiveServerMetric || status.weeklySummary.isLiveServerMetric

                    if peakFrac >= 0.75 {
                        let dotColor = StudioProgressBar.statusColor(for: peakFrac)
                        HStack(spacing: 3) {
                            Circle()
                                .fill(dotColor)
                                .frame(width: 5, height: 5)
                            Text("\(Int((min(1.0, peakFrac) * 100.0).rounded()))%")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundColor(dotColor)
                        }
                    } else if isLive {
                        Circle()
                            .fill(theme.positive)
                            .frame(width: 5, height: 5)
                    } else if status.primarySummary.requestsUsed > 0 || status.weeklySummary.requestsUsed > 0 {
                        Circle()
                            .fill(theme.accent.opacity(0.70))
                            .frame(width: 5, height: 5)
                    }
                }
            }
        }
    }
}

/// Zero-size leaf observer bridging ONLY boolean `onDeviceAgent.isRunning` transitions to root state.
struct StudioAgentLifecycleObserver: View {
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    @Binding var isAgentRunning: Bool
    let onRunStateChanged: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                if isAgentRunning != onDeviceAgent.isRunning {
                    isAgentRunning = onDeviceAgent.isRunning
                }
            }
            .onChange(of: onDeviceAgent.isRunning) { running in
                isAgentRunning = running
                onRunStateChanged()
            }
    }
}

/// Zero-size leaf observer auto-scrolling timeline on agent tool steps without invalidating parent.
struct StudioAgentScrollTriggerView: View {
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    let autoFollowBottom: Bool
    let scrollProxy: ScrollViewProxy

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: onDeviceAgent.steps.count) { _ in
                guard autoFollowBottom else { return }
                scrollProxy.scrollTo("agent-chat-bottom", anchor: .bottom)
            }
    }
}

/// 1-Line Collapsible Live Process Capsule (32pt height collapsed by default; expands to todos or plan steps).
/// Observes ONLY `onDeviceAgent` so mid-run updates never redraw the chat timeline.
struct StudioLiveProcessDock: View {
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    let fallbackPlan: AgentExecutionPlan?
    let theme: StudioAIChatTheme
    let isVietnamese: Bool
    let isBusy: Bool
    let onStop: () -> Void
    let onExecutePlan: (AgentExecutionPlan) -> Void

    @State private var isExpanded: Bool = false
    @State private var dismissedPlanID: UUID? = nil

    private var activePlan: AgentExecutionPlan? {
        if let live = onDeviceAgent.activePlan {
            return live
        }
        if let fallbackPlan, fallbackPlan.id != dismissedPlanID {
            return fallbackPlan
        }
        return nil
    }

    private var shouldDisplay: Bool {
        onDeviceAgent.isRunning
            || !onDeviceAgent.liveTodoItems.isEmpty
            || activePlan != nil
    }

    private var headerLabel: String {
        let liveAct = onDeviceAgent.liveActivityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !liveAct.isEmpty { return liveAct }
        let toolSum = onDeviceAgent.currentToolSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !toolSum.isEmpty { return toolSum }
        if let plan = activePlan, !plan.title.isEmpty { return plan.title }
        if let banner = onDeviceAgent.statusBanner, !banner.isEmpty { return banner }
        return isVietnamese ? "Đang xử lý…" : "Working…"
    }

    private var counterBadge: String? {
        let todos = onDeviceAgent.liveTodoItems
        if !todos.isEmpty {
            let done = todos.filter { $0.status == .done }.count
            return "\(done)/\(todos.count)"
        }
        if let plan = activePlan, !plan.steps.isEmpty {
            return "\(plan.completedCount)/\(plan.steps.count)"
        }
        if onDeviceAgent.isRunning && onDeviceAgent.currentTurn > 0 {
            return "\(onDeviceAgent.currentTurn)/\(onDeviceAgent.maxSteps)"
        }
        return nil
    }

    private var isExpandable: Bool {
        !onDeviceAgent.liveTodoItems.isEmpty || (activePlan?.steps.isEmpty == false)
    }

    private var isAllComplete: Bool {
        guard !onDeviceAgent.isRunning else { return false }
        let todos = onDeviceAgent.liveTodoItems
        if !todos.isEmpty {
            return todos.allSatisfy { $0.status == .done }
        }
        if let plan = activePlan, !plan.steps.isEmpty {
            return plan.completedCount == plan.steps.count
        }
        return false
    }

    var body: some View {
        Group {
            if shouldDisplay {
                VStack(alignment: .leading, spacing: 0) {
                // Collapsed 32pt 1-Line Capsule Row
                HStack(spacing: 7) {
                    Button {
                        guard isExpandable else { return }
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 7) {
                            if onDeviceAgent.isRunning {
                                StudioThinkingRingView(size: 12, lineWidth: 1.6)
                            } else if isAllComplete {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(theme.positive)
                            } else {
                                Image(systemName: "checklist")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(theme.accent)
                            }

                            Text(headerLabel)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(theme.textPrimary)
                                .lineLimit(1)

                            if let counterBadge {
                                Text("· \(counterBadge)")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundColor(theme.textSecondary)
                                    .fixedSize(horizontal: true, vertical: false)
                            }

                            if isExpandable {
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(theme.textSecondary)
                            }

                            Spacer(minLength: 4)
                        }
                        .frame(height: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if onDeviceAgent.isRunning {
                        Button {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            onStop()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(theme.destructive)
                                .frame(width: 24, height: 24)
                                .background(theme.destructive.opacity(theme.isDark ? 0.18 : 0.12))
                                .clipShape(Circle())
                                .overlay(
                                    Circle()
                                        .stroke(theme.destructive.opacity(0.36), lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isVietnamese ? "Dừng tiến trình" : "Stop Process")
                    } else {
                        Button {
                            if let plan = activePlan {
                                dismissedPlanID = plan.id
                            }
                            onDeviceAgent.activePlan = nil
                            onDeviceAgent.clearLiveTodoItems()
                            isExpanded = false
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(theme.textSecondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isVietnamese ? "Ẩn tiến trình" : "Dismiss Process")
                    }
                }
                .padding(.horizontal, 11)
                .frame(height: 32)

                // Expanded Compact Checklist
                if isExpanded && isExpandable {
                    Rectangle()
                        .fill(theme.border)
                        .frame(height: 0.5)
                        .padding(.horizontal, 10)

                    expandedChecklistBody
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                }
            }
            .background(theme.surface)
            .clipShape(
                RoundedRectangle(
                    cornerRadius: isExpanded ? 14 : 16,
                    style: .continuous
                )
            )
            .overlay(
                RoundedRectangle(
                    cornerRadius: isExpanded ? 14 : 16,
                    style: .continuous
                )
                .stroke(
                    onDeviceAgent.isRunning
                        ? theme.accent.opacity(theme.isDark ? 0.36 : 0.28)
                        : theme.border,
                    lineWidth: 0.5
                )
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .onChange(of: fallbackPlan?.id) { newID in
                if let newID, newID != dismissedPlanID {
                    dismissedPlanID = nil
                }
            }
            }
        }
    }

    @ViewBuilder
    private var expandedChecklistBody: some View {
        let todos = onDeviceAgent.liveTodoItems
        if !todos.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(todos) { item in
                    HStack(spacing: 7) {
                        todoStatusIcon(item.status)
                            .frame(width: 13, height: 13)
                        Text(item.title)
                            .strikethrough(item.status == .done)
                            .font(.system(size: 11.5, weight: item.status == .inProgress ? .semibold : .regular))
                            .foregroundColor(
                                item.status == .done ? theme.textSecondary : theme.textPrimary
                            )
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                }
            }
        } else if let plan = activePlan {
            VStack(alignment: .leading, spacing: 6) {
                StudioProgressBar(
                    progress: plan.progressRatio,
                    theme: theme,
                    height: 3.5,
                    overrideColor: plan.progressRatio >= 1.0 ? theme.positive : theme.accent
                )

                ForEach(plan.steps) { step in
                    HStack(alignment: .top, spacing: 7) {
                        planStepIcon(step.status)
                            .frame(width: 13, height: 13)
                            .padding(.top, 1.5)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(step.title)
                                .strikethrough(step.status == .done)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(
                                    step.status == .done ? theme.textSecondary : theme.textPrimary
                                )
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }

                if !plan.isApproved && !isBusy {
                    HStack {
                        StudioMicroPillButton(
                            title: isVietnamese ? "Thực thi Plan" : "Execute Plan",
                            icon: "play.fill",
                            tone: .solidAccent,
                            theme: theme,
                            height: 26,
                            horizontalPadding: 11
                        ) {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            onExecutePlan(plan)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func todoStatusIcon(_ status: AgentTodoItem.Status) -> some View {
        switch status {
        case .pending:
            Image(systemName: "circle")
                .font(.system(size: 10.5))
                .foregroundColor(theme.textSecondary)
        case .inProgress:
            StudioThinkingRingView(size: 11, lineWidth: 1.5)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(theme.positive)
        }
    }

    @ViewBuilder
    private func planStepIcon(_ status: AgentPlanStep.Status) -> some View {
        switch status {
        case .pending:
            Image(systemName: "circle")
                .font(.system(size: 10.5))
                .foregroundColor(theme.textSecondary)
        case .inProgress:
            StudioThinkingRingView(size: 11, lineWidth: 1.5)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(theme.positive)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(theme.destructive)
        }
    }
}

/// Slim Floating Approval Dock directly above composer. Observes ONLY `onDeviceAgent`.
struct StudioApprovalDock: View {
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    let theme: StudioAIChatTheme
    let isVietnamese: Bool
    let onStopRun: () -> Void

    @State private var isPreviewExpanded: Bool = false

    var body: some View {
        Group {
            if let approval = onDeviceAgent.pendingApproval {
                let tool = approval.invocation.tool
            let compactTarget: String = {
                let trimmedReason = approval.reason.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedReason.isEmpty { return trimmedReason }
                return approval.previewText
                    .components(separatedBy: .newlines)
                    .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
            }()

            VStack(alignment: .leading, spacing: 7) {
                // 1-Line Tool Header + Target Summary
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isPreviewExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tool.symbol)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(theme.warning)

                        Text(tool.localizedName(isVietnamese: isVietnamese))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                            .fixedSize(horizontal: true, vertical: false)

                        if !compactTarget.isEmpty {
                            Text("· \(compactTarget)")
                                .font(.system(size: 11.5))
                                .foregroundColor(theme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 4)

                        if !approval.previewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Image(systemName: isPreviewExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(theme.textSecondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isPreviewExpanded, !approval.previewText.isEmpty {
                    ScrollView {
                        Text(approval.previewText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 82)
                    .padding(7)
                    .background(theme.codeBody)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(theme.border, lineWidth: 0.5)
                    )
                }

                // Single Sleek Row of 28pt Micro-Pills
                HStack(spacing: 6) {
                    StudioMicroPillButton(
                        title: isVietnamese ? "Duyệt" : "Approve",
                        icon: "checkmark",
                        tone: .solidAccent,
                        theme: theme,
                        height: 28,
                        horizontalPadding: 11
                    ) {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        isPreviewExpanded = false
                        onDeviceAgent.resolvePendingApproval(.approveOnce)
                    }

                    if tool != .deleteFile && tool != .gitCommit {
                        StudioMicroPillButton(
                            title: isVietnamese ? "Cả phiên" : "Allow Session",
                            tone: .neutral,
                            theme: theme,
                            height: 28,
                            horizontalPadding: 10
                        ) {
                            AgentBackgroundCoordinator.shared.triggerLightHaptic()
                            isPreviewExpanded = false
                            onDeviceAgent.resolvePendingApproval(.allowToolForSession)
                        }
                    }

                    StudioMicroPillButton(
                        title: isVietnamese ? "Từ chối" : "Deny",
                        tone: .neutral,
                        theme: theme,
                        height: 28,
                        horizontalPadding: 10
                    ) {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        isPreviewExpanded = false
                        onDeviceAgent.resolvePendingApproval(.deny)
                    }

                    Spacer(minLength: 2)

                    StudioIconChipButton(
                        systemImage: "xmark",
                        theme: theme,
                        size: 28,
                        iconSize: 11,
                        weight: .bold,
                        tint: theme.destructive,
                        fill: theme.destructive.opacity(theme.isDark ? 0.16 : 0.11),
                        borderColor: theme.destructive.opacity(0.36),
                        accessibilityLabel: isVietnamese ? "Dừng Agent" : "Stop Agent Run"
                    ) {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        isPreviewExpanded = false
                        onStopRun()
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(theme.warning.opacity(0.42), lineWidth: 0.5)
            )
            .padding(.horizontal, 12)
            .padding(.top, 4)
            }
        }
    }
}

/// Slim 30pt Run Summary Micro-Bar shown after Agent edits files. Observes ONLY `onDeviceAgent`.
struct StudioRunSummaryMicroBar: View {
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    let theme: StudioAIChatTheme
    let isVietnamese: Bool
    let isBusy: Bool
    let isRollingBack: Bool
    let isApplyingCheckpoint: Bool
    let onInspectDiff: () -> Void
    let onUndoRun: () -> Void

    var body: some View {
        Group {
            let count = onDeviceAgent.lastRunModifiedFiles.count
            if count > 0 && !onDeviceAgent.isRunning {
            let canRollback = !onDeviceAgent.lastRunCheckpointIDs.isEmpty

            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(theme.positive)

                Text(
                    isVietnamese
                        ? "Đã sửa \(count) file"
                        : "Edited \(count) file\(count == 1 ? "" : "s")"
                )
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(theme.textPrimary)
                .lineLimit(1)

                Spacer(minLength: 4)

                StudioMicroPillButton(
                    title: "Diff",
                    icon: "text.magnifyingglass",
                    tone: .accent,
                    theme: theme,
                    height: 26,
                    horizontalPadding: 8
                ) {
                    onInspectDiff()
                }

                if canRollback {
                    StudioMicroPillButton(
                        title: isVietnamese ? "Hoàn tác" : "Undo",
                        icon: "arrow.uturn.backward",
                        tone: .warning,
                        theme: theme,
                        height: 26,
                        horizontalPadding: 8,
                        isLoading: isRollingBack,
                        isDisabled: isBusy || isApplyingCheckpoint
                    ) {
                        AgentBackgroundCoordinator.shared.triggerLightHaptic()
                        onUndoRun()
                    }
                }

                StudioIconChipButton(
                    systemImage: "xmark",
                    theme: theme,
                    size: 24,
                    iconSize: 9.5,
                    weight: .bold,
                    tint: theme.textSecondary,
                    fill: theme.elevatedChip,
                    accessibilityLabel: isVietnamese ? "Ẩn tóm tắt" : "Dismiss Summary"
                ) {
                    onDeviceAgent.clearLastRunSummary()
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 5)
            .frame(height: 30)
            .background(theme.surface)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(theme.positive.opacity(0.32), lineWidth: 0.5)
            )
            .padding(.horizontal, 12)
            .padding(.top, 4)
            }
        }
    }
}

/// Leaf menu toggle observing `AgentBackgroundCoordinator.shared` without invalidating parent timeline.
struct StudioBackgroundKeepAliveMenuButton: View {
    @ObservedObject private var coordinator = AgentBackgroundCoordinator.shared
    let title: String

    var body: some View {
        Button {
            coordinator.enableBackgroundExecution.toggle()
        } label: {
            if coordinator.enableBackgroundExecution {
                Label(title, systemImage: "checkmark")
            } else {
                Label(title, systemImage: "clock")
            }
        }
    }
}

/// Leaf menu toggle observing `onDeviceAgent.autoVerifyAfterEdit` without invalidating parent timeline.
struct StudioAutoVerifyMenuButton: View {
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    let title: String

    var body: some View {
        Button {
            onDeviceAgent.autoVerifyAfterEdit.toggle()
        } label: {
            if onDeviceAgent.autoVerifyAfterEdit {
                Label(title, systemImage: "checkmark")
            } else {
                Label(title, systemImage: "stethoscope")
            }
        }
    }
}

/// Decoupled host bridging `onDeviceAgent` permission/step settings, `aiService` reasoningEffort,
/// and `AISpeechService` hands-free state into `AIChatComposerView` without invalidating parent timeline.
struct StudioComposerHostView: View {
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var onDeviceAgent: OnDeviceAgentService
    @ObservedObject private var speechService = AISpeechService.shared
    let isSubmittingPrompt: Bool
    let palette: IDEColorPalette
    let isVietnamese: Bool
    let workspaceRootPath: String
    let relativeFilePaths: [String]
    let activeTabTitle: String?
    let activeTabRelativePath: String?
    let hasSelectionSnippet: Bool
    @Binding var editDraftText: String?
    @Binding var editDraftImages: [AIAttachmentImage]?
    @Binding var annotatedImageUpdate: AIAnnotatedImageUpdate?

    let onCaptureLivePreview: (() async -> Data?)?
    let onOpenSkillCreator: () -> Void
    let onCompact: () -> Void
    let onPreviewImage: (AIAttachmentImage) -> Void
    let onAnnotateImage: (AIAttachmentImage) -> Void
    let onSubmitPrompt: (String, [AIAttachmentImage]) -> Void
    let onEnqueuePrompt: (String) -> Void
    let onStopGeneration: () -> Void

    var body: some View {
        AIChatComposerView(
            activeChatMode: aiService.activeChatMode,
            reasoningEffort: aiService.reasoningEffort,
            permissionLevel: onDeviceAgent.permissionLevel,
            maxSteps: onDeviceAgent.maxSteps,
            autoVerifyAfterEdit: onDeviceAgent.autoVerifyAfterEdit,
            hasSessionToolGrants: !onDeviceAgent.sessionAllowedTools.isEmpty,
            isBusy: aiService.isThinking || onDeviceAgent.isRunning,
            isSubmittingPrompt: isSubmittingPrompt,
            palette: palette,
            isVietnamese: isVietnamese,
            workspaceRootPath: workspaceRootPath,
            skills: aiService.allSkills,
            relativeFilePaths: relativeFilePaths,
            activeTabTitle: activeTabTitle,
            activeTabRelativePath: activeTabRelativePath,
            hasSelectionSnippet: hasSelectionSnippet,
            editDraftText: $editDraftText,
            editDraftImages: $editDraftImages,
            sessionID: aiService.activeSessionID,
            autonomousFixLoopEnabled: onDeviceAgent.autonomousFixLoopEnabled,
            handsFreeAutoSpeak: speechService.handsFreeAutoSpeak,
            annotatedImageUpdate: $annotatedImageUpdate,
            onCaptureLivePreview: onCaptureLivePreview,
            onChangeMode: { mode in
                aiService.activeChatMode = mode
            },
            onChangeReasoningEffort: { effort in
                aiService.reasoningEffort = effort
            },
            onChangePermission: { level in
                onDeviceAgent.permissionLevel = level
            },
            onChangeMaxSteps: { limit in
                onDeviceAgent.maxSteps = limit
            },
            onToggleAutoVerify: {
                onDeviceAgent.autoVerifyAfterEdit.toggle()
            },
            onRevokeSessionGrants: {
                onDeviceAgent.resetSessionPermissions()
            },
            onOpenSkillCreator: onOpenSkillCreator,
            onCompact: onCompact,
            onPreviewImage: onPreviewImage,
            onSubmitPrompt: onSubmitPrompt,
            onEnqueuePrompt: onEnqueuePrompt,
            onStopGeneration: onStopGeneration,
            onLoadDraft: { sessionID in
                (
                    text: aiService.draftText(for: sessionID),
                    images: aiService.draftImages(for: sessionID)
                )
            },
            onSaveDraft: { sessionID, text, images in
                aiService.saveDraft(text: text, images: images, for: sessionID)
            },
            onToggleAutonomousFixLoop: {
                onDeviceAgent.autonomousFixLoopEnabled.toggle()
            },
            onToggleHandsFreeAutoSpeak: {
                speechService.handsFreeAutoSpeak.toggle()
                if !speechService.handsFreeAutoSpeak {
                    speechService.stop()
                }
            },
            onAnnotateImage: onAnnotateImage
        )
    }
}
