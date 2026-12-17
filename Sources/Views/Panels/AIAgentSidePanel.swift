import Darwin
import Foundation
import SwiftUI
import UIKit

private struct AgentChatBottomAnchorPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private extension View {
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

private enum AgentPanelSheet: Identifiable {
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

private enum AgentPanelAlert: Identifiable {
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
private struct StudioActiveQuotaPill: View {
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
private struct StudioAgentLifecycleObserver: View {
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
private struct StudioAgentScrollTriggerView: View {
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
private struct StudioLiveProcessDock: View {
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
private struct StudioApprovalDock: View {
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
private struct StudioRunSummaryMicroBar: View {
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
private struct StudioBackgroundKeepAliveMenuButton: View {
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
private struct StudioAutoVerifyMenuButton: View {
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
private struct StudioComposerHostView: View {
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

// MARK: - Studio AI Mobile Workspace Side Panel

public struct AIAgentSidePanel: View {
    @ObservedObject var aiService: AIAgentService
    private let onDeviceAgent: OnDeviceAgentService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject private var localAuth: LocalAIAuthService
    @ObservedObject private var codexAccount: CodexAccountService

    var intelligence: CodeIntelligenceService?
    var gitService: GitService?
    var theosService: TheosBuildService?
    var onClose: () -> Void
    var isFullScreenMode: Bool
    var onToggleFullScreen: (() -> Void)?
    var onCaptureLivePreview: (() async -> Data?)?
    var onInsertCodeInEditor: ((String) -> Void)?

    // UI & cached state (NEVER observes streamState, quotaTracker, or mid-run onDeviceAgent updates!)
    @State private var showHistoryDrawer: Bool = false
    @State private var editDraftText: String? = nil
    @State private var editDraftImages: [AIAttachmentImage]? = nil
    @State private var annotatedImageUpdate: AIAnnotatedImageUpdate? = nil
    @State private var statusNotice: String? = nil
    @State private var activeSheet: AgentPanelSheet? = nil
    @State private var pendingPostSheetAction: (() -> Void)? = nil
    @State private var activeAlert: AgentPanelAlert? = nil
    @State private var pendingFollowUpAlert: AgentPanelAlert? = nil
    @State private var lastAlertDismissedAt: Date = .distantPast
    @State private var followUpAlertTask: Task<Void, Never>? = nil
    @State private var newSkillCmd: String = ""
    @State private var newSkillTitle: String = ""
    @State private var newSkillInstruction: String = ""
    @State private var showContextInspector: Bool = false
    @State private var cachedWorkspaceTree: String = ""
    @State private var cachedRelativeFilePaths: [String] = []
    @State private var cachedContextUsage: AgentContextUsage = AgentContextUsage(usedTokens: 0, windowTokens: 128_000)
    @State private var autoFollowBottom: Bool = true
    @State private var forceScrollToBottomNonce: Int = 0
    @State private var lastBottomAnchorMaxY: CGFloat = 0
    @State private var lastViewportHeight: CGFloat = 0
    @State private var isAgentRunning: Bool = false
    @State private var isSubmittingPrompt: Bool = false
    @State private var isReviewingAlternateModel: Bool = false
    @State private var isRollingBackLastRun: Bool = false
    @State private var isCapturingEmptyStatePreview: Bool = false
    @State private var isRunningCodeSnippet: Bool = false
    @State private var suppressNextQueueDrain: Bool = false
    @State private var wasBusyForAutoSpeak: Bool = false
    @State private var lastAutoSpokenMessageID: UUID? = nil
    @State private var observedCheckpointRoot: String = ""
    @State private var observedCheckpointStates: [UUID: ProjectCheckpoint.State] = [:]
    @State private var measuredPanelWidth: CGFloat = 0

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

    private var isBusy: Bool {
        aiService.isThinking || isAgentRunning
    }

    private var isVN: Bool {
        preferences.appLanguage == .vietnamese
    }

    private var activeBrand: AIProviderBrand? {
        aiService.activeProfile?.chatBrand ?? aiService.activeProfile?.displayBrand
    }

    private var activeProviderTitle: String {
        AIChatBrandingHelper.providerDisplayName(for: aiService.activeProfile)
    }

    private var activeModelShortLabel: String {
        AIChatBrandingHelper.shortModelName(aiService.modelName, fallback: activeProviderTitle)
    }

    private var latestMessagePlan: AgentExecutionPlan? {
        aiService.messages.last(where: { $0.executionPlan != nil })?.executionPlan
    }

    private var latestPendingDiffContext: (messageID: UUID, edits: [AgentProposedEdit])? {
        for msg in aiService.messages.reversed() {
            let pending = msg.proposedEdits.filter { $0.state == .pending }
            if !pending.isEmpty {
                return (msg.id, pending)
            }
        }
        return nil
    }

    private var shouldShowConditionalStatusStrip: Bool {
        isActiveProfileBusinessIsolated()
            || cachedContextUsage.ratio >= 0.50
            || showContextInspector
    }

    private var activeAlertTitle: String {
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

    // MARK: - Body

    public var body: some View {
        let palette = preferences.activePalette
        let theme = StudioAIChatTheme.resolve(for: palette)

        ZStack(alignment: .leading) {
            mainChatWorkspace(palette: palette, theme: theme)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Zero-size decoupled lifecycle bridge for `onDeviceAgent.isRunning`
            StudioAgentLifecycleObserver(
                onDeviceAgent: onDeviceAgent,
                isAgentRunning: $isAgentRunning
            ) {
                refreshContextBudget()
                handleBusyTransition()
                drainQueuedPromptIfIdle()
            }

            if showHistoryDrawer {
                let effectiveWidth = measuredPanelWidth > 0 ? measuredPanelWidth : 390
                let drawerWidth = min(312, max(256, effectiveWidth * 0.82))

                Color.black.opacity(theme.isDark ? 0.46 : 0.30)
                    .ignoresSafeArea()
                    .onTapGesture {
                        dismissKeyboard()
                        withAnimation(.easeOut(duration: 0.2)) {
                            showHistoryDrawer = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(1)

                AIChatHistoryDrawer(
                    aiService: aiService,
                    projectPath: workspace.rootURL.path,
                    palette: palette,
                    isVietnamese: isVN,
                    onSelectSession: { sessionID in
                        dismissKeyboard()
                        if aiService.activeSessionID != sessionID {
                            stopActiveGeneration()
                            aiService.switchSession(to: sessionID)
                            onDeviceAgent.activePlan = nil
                            onDeviceAgent.clearLastRunSummary()
                            onDeviceAgent.clearLiveTodoItems()
                            autoFollowBottom = true
                            refreshContextBudget()
                        }
                    },
                    onCreateNewSession: {
                        startFreshChat()
                    },
                    onDeleteSession: { sessionID in
                        let deletingActive = (aiService.activeSessionID == sessionID)
                        if deletingActive {
                            stopActiveGeneration()
                        }
                        aiService.deleteSession(id: sessionID)
                        if deletingActive {
                            onDeviceAgent.activePlan = nil
                            onDeviceAgent.clearLastRunSummary()
                            onDeviceAgent.clearLiveTodoItems()
                        }
                        refreshContextBudget()
                    },
                    onOpenQuotaUsage: {
                        dismissKeyboard()
                        activeSheet = .quotaUsage
                    },
                    onOpenAISettings: {
                        dismissKeyboard()
                        activeSheet = .config
                    },
                    onOpenProjectTools: {
                        dismissKeyboard()
                        activeSheet = .projectTools(initialCommand: nil)
                    },
                    onOpenAIArena: {
                        dismissKeyboard()
                        activeSheet = .aiArena
                    },
                    onOpenSkillCreator: {
                        dismissKeyboard()
                        activeSheet = .skillCreator
                    },
                    onOpenMemoryManager: {
                        dismissKeyboard()
                        activeSheet = .memoryManager
                    },
                    onExportSessionMarkdown: { sessionID in
                        dismissKeyboard()
                        exportSessionToMarkdown(sessionID: sessionID)
                    },
                    onDismiss: {
                        dismissKeyboard()
                        withAnimation(.easeOut(duration: 0.2)) {
                            showHistoryDrawer = false
                        }
                    }
                )
                .frame(width: drawerWidth)
                .shadow(color: Color.black.opacity(0.28), radius: 14, x: 4, y: 0)
                .gesture(
                    DragGesture(minimumDistance: 16)
                        .onEnded { value in
                            if value.translation.width < -50 {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    showHistoryDrawer = false
                                }
                            }
                        }
                )
                .transition(.move(edge: .leading))
                .zIndex(2)
            }
        }
        .background(
            ZStack {
                theme.canvas.ignoresSafeArea()
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            if proxy.size.width > 0 && measuredPanelWidth != proxy.size.width {
                                measuredPanelWidth = proxy.size.width
                            }
                        }
                        .onChange(of: proxy.size.width) { newWidth in
                            if newWidth > 0 && measuredPanelWidth != newWidth {
                                measuredPanelWidth = newWidth
                            }
                        }
                }
                .allowsHitTesting(false)
            }
        )
        .onAppear {
            isAgentRunning = onDeviceAgent.isRunning
            wasBusyForAutoSpeak = isBusy
            observedCheckpointRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
            observedCheckpointStates = Dictionary(
                projectAgent.checkpoints.map { ($0.id, $0.state) },
                uniquingKeysWith: { _, latest in latest }
            )
            refreshWorkspaceCache()
            refreshContextBudget()
            let activeRoot = workspace.rootURL
            Task { @MainActor in
                await projectAgent.activate(activeRoot)
            }
            aiService.prewarmActiveProviderConnection()
            onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
            if !aiService.queuedPrompts.isEmpty && !isBusy {
                drainQueuedPromptIfIdle()
            }
        }
        .onDisappear {
            followUpAlertTask?.cancel()
            followUpAlertTask = nil
            pendingFollowUpAlert = nil
            AISpeechService.shared.stop()
        }
        .task {
            await aiService.refreshStaleModelsIfNeeded()
        }
        .onChange(of: activeSheet?.id) { newID in
            if newID != nil {
                dismissKeyboard()
            }
        }
        .onChange(of: workspace.fileTree) { _ in
            refreshWorkspaceCache()
        }
        .onChange(of: workspace.rootURL) { newRoot in
            activeSheet = nil
            pendingPostSheetAction = nil
            activeAlert = nil
            pendingFollowUpAlert = nil
            followUpAlertTask?.cancel()
            followUpAlertTask = nil
            showHistoryDrawer = false
            onDeviceAgent.stop()
            onDeviceAgent.clearLiveTodoItems()
            onDeviceAgent.clearLastRunSummary()
            statusNotice = nil
            observedCheckpointRoot = WorkspaceManager.canonicalPath(newRoot)
            observedCheckpointStates = [:]
            refreshWorkspaceCache()
            refreshContextBudget()
            Task { @MainActor in
                await projectAgent.activate(newRoot)
            }
            onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
        }
        .onChange(of: projectAgent.checkpoints) { newCheckpoints in
            let currentRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
            let newStateMap = Dictionary(
                newCheckpoints.map { ($0.id, $0.state) },
                uniquingKeysWith: { _, latest in latest }
            )
            if observedCheckpointRoot != currentRootCanon {
                observedCheckpointRoot = currentRootCanon
                observedCheckpointStates = newStateMap
                return
            }
            let newlyRestoredIDs = newCheckpoints.compactMap { item -> UUID? in
                guard item.state == .restored,
                      let priorState = observedCheckpointStates[item.id],
                      priorState != .restored else {
                    return nil
                }
                return item.id
            }
            observedCheckpointStates = newStateMap
            if !newlyRestoredIDs.isEmpty {
                reconcilePendingEditsAfterCheckpointRestore(
                    restoredCheckpointIDs: newlyRestoredIDs,
                    root: workspace.rootURL
                )
            }
        }
        .onChange(of: aiService.messages.count) { _ in
            refreshContextBudget()
        }
        .onChange(of: aiService.isThinking) { _ in
            refreshContextBudget()
            handleBusyTransition()
            drainQueuedPromptIfIdle()
        }
        .onChange(of: aiService.activeProfileID) { _ in
            dismissKeyboard()
            if onDeviceAgent.isRunning {
                onDeviceAgent.stop()
            }
            aiService.prewarmActiveProviderConnection()
            onDeviceAgent.prewarmSemanticIndex(workspace: workspace)
            refreshContextBudget()
        }
        .sheet(item: $activeSheet, onDismiss: {
            guard let action = pendingPostSheetAction else { return }
            pendingPostSheetAction = nil
            guard !BiometricVaultService.shared.isLocked else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                guard !BiometricVaultService.shared.isLocked else { return }
                action()
            }
        }) { sheet in
            switch sheet {
            case .projectTools(let initialCommand):
                ProjectAgentToolsSheet(
                    projectAgent: projectAgent,
                    workspace: workspace,
                    ai: aiService,
                    ssh: sshService,
                    initialCommand: initialCommand
                ) { result in
                    executePrompt(
                        "Phân tích kết quả SSH test thực tế dưới đây, tiếp tục công việc và đề xuất sửa lỗi nếu cần. / Analyze this actual SSH test result and propose fixes if needed.\n\n" + result.evidence,
                        mode: aiService.activeChatMode,
                        images: []
                    )
                }

            case .config:
                AIProviderSettingsSheet(aiService: aiService)

            case .quotaUsage:
                AIQuotaUsageSheet(aiService: aiService)

            case .skillCreator:
                skillCreatorSheet

            case .aiArena:
                AIArenaSheet(
                    aiService: aiService,
                    workspace: workspace,
                    preferences: preferences
                )

            case .hunkDiff(let messageID, let edits):
                AgentHunkDiffReviewSheet(
                    edits: edits,
                    palette: palette,
                    isVietnamese: isVN,
                    isApplyingDisabled: projectAgent.isApplying || workspace.isApplyingAgentCheckpoint,
                    onApplyPartialEdits: { selections in
                        applyPartialHunkEdits(selections, messageID: messageID)
                    },
                    onRejectAll: {
                        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                        let liveEdits = aiService.messages.first(where: { $0.id == messageID })?.proposedEdits
                        for edit in edits where edit.state == .pending {
                            if let live = liveEdits?.first(where: { $0.id == edit.id }), live.state != .pending {
                                continue
                            }
                            aiService.markEditState(messageID: messageID, editID: edit.id, newState: .rejected)
                        }
                    },
                    onDismiss: {
                        activeSheet = nil
                    }
                )

            case .imagePreview(let img):
                AIImageLightboxSheet(
                    attachment: img,
                    isVietnamese: isVN,
                    onDismiss: { activeSheet = nil }
                )

            case .imageAnnotator(let img):
                AIImageAnnotatorSheet(
                    attachment: img,
                    isVietnamese: isVN,
                    onSave: { updatedImage in
                        annotatedImageUpdate = AIAnnotatedImageUpdate(
                            targetID: img.id,
                            replacement: updatedImage
                        )
                        activeSheet = nil
                    },
                    onCancel: {
                        activeSheet = nil
                    }
                )

            case .codeCanvas(let language, let code):
                let canInsertInActiveTab = onInsertCodeInEditor != nil
                    && workspace.activeTab != nil
                    && workspace.activeTab?.isReadOnlyLargeFile == false
                let insertInEditorHandler: ((String) -> Void)? = canInsertInActiveTab ? { editedCode in
                    activeSheet = nil
                    guard workspace.activeTab != nil,
                          workspace.activeTab?.isReadOnlyLargeFile == false,
                          let insert = onInsertCodeInEditor else {
                        statusNotice = preferences.tr(
                            "Không có tệp đang mở có thể ghi để chèn code.",
                            "No writable active tab is open to insert code."
                        )
                        return
                    }
                    insert(editedCode)
                    statusNotice = preferences.tr(
                        "Đã chèn code từ Canvas vào trình soạn thảo.",
                        "Inserted code from Canvas into editor."
                    )
                } : nil
                AICodeCanvasSheet(
                    language: language,
                    code: code,
                    activeFileName: workspace.activeTab?.title,
                    palette: palette,
                    isVietnamese: isVN,
                    onInsertInEditor: insertInEditorHandler,
                    onSmartApply: { targetLanguage, editedCode in
                        pendingPostSheetAction = {
                            handleSmartApplyCode(language: targetLanguage, code: editedCode)
                        }
                        activeSheet = nil
                    },
                    onRunCode: { targetLanguage, editedCode in
                        pendingPostSheetAction = {
                            handleRunCodeSnippet(language: targetLanguage, code: editedCode)
                        }
                        activeSheet = nil
                    },
                    onDismiss: {
                        activeSheet = nil
                    }
                )

            case .memoryManager:
                AIMemoryManagerSheet(
                    workspaceRoot: workspace.rootURL,
                    palette: palette,
                    isVietnamese: isVN,
                    onBeforeRulesSync: {
                        guard !workspace.isApplyingAgentCheckpoint else {
                            return preferences.tr(
                                "Workspace đang bận áp dụng checkpoint — vui lòng thử lại sau.",
                                "Workspace is currently applying a checkpoint — please try again shortly."
                            )
                        }
                        guard !WorkspaceManager.hasSymlinkInRelativeChain(".3012rules", under: workspace.rootURL) else {
                            return nil
                        }
                        let rulesURL = workspace.rootURL.appendingPathComponent(".3012rules")
                        let rulesCanonical = WorkspaceManager.canonicalPath(rulesURL)
                        if let rulesTab = workspace.openTabs.first(where: {
                            WorkspaceManager.canonicalPath($0.fileURL) == rulesCanonical
                        }) {
                            if rulesTab.requiresDiskReview {
                                return preferences.tr(
                                    "Tab .3012rules đang có xung đột đĩa chờ duyệt — hãy xử lý trước khi đồng bộ.",
                                    ".3012rules has a pending disk conflict — resolve it before syncing."
                                )
                            }
                            if rulesTab.isDirty && !rulesTab.isReadOnlyLargeFile {
                                let didSave = workspace.saveTab(rulesTab.id)
                                if !didSave {
                                    return preferences.tr(
                                        "Không thể lưu thay đổi chưa lưu trong tab .3012rules — đã hủy đồng bộ để bảo vệ dữ liệu.",
                                        "Could not save unsaved edits in .3012rules — sync aborted to prevent data loss."
                                    )
                                }
                            }
                        }
                        return nil
                    },
                    onDidSyncRulesFile: {
                        let rulesURL = workspace.rootURL.appendingPathComponent(".3012rules")
                        workspace.reloadTabFromDisk(at: rulesURL)
                        workspace.reloadTree()
                    },
                    onDismiss: {
                        activeSheet = nil
                        refreshContextBudget()
                    }
                )
            }
        }
        .alert(
            activeAlertTitle,
            isPresented: Binding(
                get: { activeAlert != nil },
                set: { isPresented in
                    if !isPresented {
                        activeAlert = nil
                        lastAlertDismissedAt = Date()
                        schedulePendingFollowUpAlertFlush()
                    }
                }
            ),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .confirmLocalWorkspaceSwitch(let accountID, let target, _, _):
                Button(preferences.tr("Chuyển & tạo phiên mới", "Switch & Start Fresh Chat")) {
                    stopActiveGeneration()
                    Task {
                        await aiService.switchLocalChatGPTWorkspace(accountID: accountID, toWorkspaceID: target.id)
                    }
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .confirmCodexWorkspaceSwitch(let target, _):
                Button(preferences.tr("Chuyển & tạo phiên mới", "Switch & Start Fresh Chat")) {
                    stopActiveGeneration()
                    Task {
                        await aiService.switchCodexWorkspace(to: target.id)
                    }
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .confirmQuotaFallbackCrossBoundary(let rec):
                let safeTargetName = AIChatBrandingHelper.sanitizedName(rec.targetDisplayName)
                Button(preferences.tr("Đổi sang \(safeTargetName)", "Switch to \(safeTargetName)")) {
                    dismissKeyboard()
                    stopActiveGeneration()
                    aiService.setActiveProfile(rec.targetProfileID)
                    aiService.dismissQuotaFallbackRecommendation()
                    statusNotice = preferences.tr(
                        "Đã chuyển sang \(safeTargetName) trong phiên cô lập mới.",
                        "Switched to \(safeTargetName) in a fresh isolated session."
                    )
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .confirmTimeTravel(let messageID, let checkpointIDs, _, let originSessionID):
                Button(preferences.tr("Quay lại mốc này", "Restore & Truncate"), role: .destructive) {
                    performTimeTravel(
                        toMessageID: messageID,
                        checkpointIDs: checkpointIDs,
                        originSessionID: originSessionID
                    )
                }
                Button(preferences.tr("Huỷ", "Cancel"), role: .cancel) {}

            case .notice:
                Button(preferences.tr("Đã hiểu", "OK"), role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .confirmLocalWorkspaceSwitch(_, let target, let sourceLabel, let crossesBoundary):
                let detail = crossesBoundary
                    ? preferences.tr(
                        "Chuyển ranh giới Personal ↔ Business sẽ tự động mở phiên chat cô lập mới để ngữ cảnh và mã nguồn không bao giờ rò rỉ chéo.",
                        "Switching across the Personal ↔ Business boundary starts a fresh isolated chat thread so code and context never cross-leak."
                    )
                    : preferences.tr(
                        "Đổi workspace sẽ mở phiên chat cô lập mới và làm mới danh sách model.",
                        "Switching workspaces starts a fresh isolated chat thread and refreshes available models."
                    )
                Text("\(sourceLabel) → \(target.displayTitle)\n\n\(detail)")

            case .confirmCodexWorkspaceSwitch(let target, let sourceLabel):
                Text(preferences.tr(
                    "\(sourceLabel) → \(target.label)\n\nChuyển ranh giới Personal ↔ Business trên Codex sẽ mở phiên chat cô lập mới để tránh rò rỉ dữ liệu.",
                    "\(sourceLabel) → \(target.label)\n\nSwitching Personal ↔ Business workspaces on Codex starts a fresh isolated chat thread to prevent data cross-leak."
                ))

            case .confirmQuotaFallbackCrossBoundary(let rec):
                Text(preferences.tr(
                    "\(rec.reason)\n\nThao tác này chuyển qua ranh giới Personal ↔ Business. Hệ thống sẽ mở phiên chat cô lập mới để ngữ cảnh và mã nguồn không rò rỉ chéo.",
                    "\(rec.reason)\n\nThis switch crosses the Personal ↔ Business boundary. A fresh isolated chat thread will start so code and context never cross-leak."
                ))

            case .confirmTimeTravel(_, let checkpointIDs, let preview, _):
                if checkpointIDs.isEmpty {
                    Text(preferences.tr(
                        "Xóa toàn bộ tin nhắn sau mốc \"\(preview)\" để tiếp tục từ đây.",
                        "Removes all messages after \"\(preview)\" so you can continue from here."
                    ))
                } else {
                    Text(preferences.tr(
                        "Khôi phục \(checkpointIDs.count) Checkpoint file đã thay đổi sau mốc \"\(preview)\" và cắt hội thoại về đúng thời điểm này.",
                        "Restores \(checkpointIDs.count) workspace Checkpoint(s) created after \"\(preview)\" and truncates the thread back to this point."
                    ))
                }

            case .notice(_, let message):
                Text(message)
            }
        }
    }

    // MARK: - Main Workspace Column

    private func mainChatWorkspace(palette: IDEColorPalette, theme: StudioAIChatTheme) -> some View {
        VStack(spacing: 0) {
            topNavigationBar(theme: theme)

            if shouldShowConditionalStatusStrip {
                conditionalStatusStrip(theme: theme)
            }

            if showContextInspector {
                contextInspectorPanel(theme: theme)
            }

            // Decoupled 1-Line Collapsible Live Process Capsule (32pt collapsed default)
            StudioLiveProcessDock(
                onDeviceAgent: onDeviceAgent,
                fallbackPlan: latestMessagePlan,
                theme: theme,
                isVietnamese: isVN,
                isBusy: isBusy,
                onStop: {
                    stopActiveGeneration()
                },
                onExecutePlan: { plan in
                    executeApprovedPlan(plan, sourceMessageID: nil)
                }
            )

            Rectangle()
                .fill(theme.border)
                .frame(height: 0.5)

            if !aiService.hasActiveUserMessages {
                emptyCanvasView(theme: theme)
            } else {
                chatTimelineView(palette: palette, theme: theme)
            }

            // Slim Floating Approval Dock (Decoupled leaf observing only onDeviceAgent)
            StudioApprovalDock(
                onDeviceAgent: onDeviceAgent,
                theme: theme,
                isVietnamese: isVN,
                onStopRun: {
                    suppressNextQueueDrain = true
                    onDeviceAgent.resolvePendingApproval(.stopRun)
                }
            )

            // Slim 30pt Pending Diff Micro-Bar
            if let pendingDiff = latestPendingDiffContext {
                pendingDiffMicroBar(
                    messageID: pendingDiff.messageID,
                    edits: pendingDiff.edits,
                    theme: theme
                )
            }

            // Slim 30pt Post-Run Modified Files Micro-Bar (Decoupled leaf observing only onDeviceAgent)
            StudioRunSummaryMicroBar(
                onDeviceAgent: onDeviceAgent,
                theme: theme,
                isVietnamese: isVN,
                isBusy: isBusy,
                isRollingBack: isRollingBackLastRun,
                isApplyingCheckpoint: projectAgent.isApplying || workspace.isApplyingAgentCheckpoint,
                onInspectDiff: {
                    if let pendingDiff = latestPendingDiffContext {
                        activeSheet = .hunkDiff(messageID: pendingDiff.messageID, edits: pendingDiff.edits)
                    } else {
                        activeSheet = .projectTools(initialCommand: nil)
                    }
                },
                onUndoRun: {
                    rollbackLastAgentRun()
                }
            )

            // Prompt Queue Bar
            if !aiService.queuedPrompts.isEmpty {
                promptQueueBar(theme: theme)
            }

            // Transient Status / Error Notices
            statusBannersSection(theme: theme)

            // Quota-Aware Smart Fallback Micro-Banner (30pt, Personal <-> Business Boundary Safe)
            if let recommendation = aiService.quotaFallbackRecommendation {
                quotaFallbackMicroBanner(recommendation, theme: theme)
            }

            // Isolated Studio Floating Pill Composer
            let activeRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
            StudioComposerHostView(
                aiService: aiService,
                onDeviceAgent: onDeviceAgent,
                isSubmittingPrompt: isSubmittingPrompt,
                palette: palette,
                isVietnamese: isVN,
                workspaceRootPath: workspace.rootURL.path,
                relativeFilePaths: cachedRelativeFilePaths,
                activeTabTitle: workspace.activeTab?.title,
                activeTabRelativePath: activeRel,
                hasSelectionSnippet: workspace.selectedSnippetInActiveTab() != nil,
                editDraftText: $editDraftText,
                editDraftImages: $editDraftImages,
                annotatedImageUpdate: $annotatedImageUpdate,
                onCaptureLivePreview: onCaptureLivePreview,
                onOpenSkillCreator: {
                    dismissKeyboard()
                    activeSheet = .skillCreator
                },
                onCompact: {
                    performCompactConversation()
                },
                onPreviewImage: { img in
                    dismissKeyboard()
                    activeSheet = .imagePreview(img)
                },
                onAnnotateImage: { img in
                    dismissKeyboard()
                    activeSheet = .imageAnnotator(img)
                },
                onSubmitPrompt: { text, images in
                    statusNotice = nil
                    suppressNextQueueDrain = false
                    executePrompt(text, mode: aiService.activeChatMode, images: images)
                },
                onEnqueuePrompt: { text in
                    suppressNextQueueDrain = false
                    aiService.enqueuePrompt(text, mode: aiService.activeChatMode)
                },
                onStopGeneration: {
                    stopActiveGeneration()
                }
            )
            .padding(.top, 5)
        }
        .background(theme.canvas)
    }

    // MARK: - 1. Minimal 44pt Studio Top Bar

    private func topNavigationBar(theme: StudioAIChatTheme) -> some View {
        let isApplyingCheckpoint = projectAgent.isApplying || workspace.isApplyingAgentCheckpoint
        return HStack(spacing: 6) {
            // Left: Sidebar / History Drawer (28x28pt)
            StudioIconChipButton(
                systemImage: "line.3.horizontal",
                theme: theme,
                size: 28,
                iconSize: 13.5,
                weight: .medium,
                tint: theme.textPrimary,
                fill: theme.surface,
                isDisabled: isApplyingCheckpoint,
                accessibilityLabel: preferences.tr("Lịch sử đoạn chat", "Chat History")
            ) {
                guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                dismissKeyboard()
                withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                    showHistoryDrawer.toggle()
                }
            }

            Spacer(minLength: 4)

            // Center: 30pt Translucent Model & Quota Pill
            centeredModelSelectorPill(theme: theme)

            Spacer(minLength: 4)

            // Right: New Chat + Optional iPad Split/Expand + 28pt Minimize/Close Chip
            HStack(spacing: 5) {
                StudioIconChipButton(
                    systemImage: "square.and.pencil",
                    theme: theme,
                    size: 28,
                    iconSize: 13,
                    weight: .medium,
                    tint: theme.textPrimary,
                    fill: theme.surface,
                    isDisabled: isApplyingCheckpoint,
                    accessibilityLabel: preferences.tr("Đoạn chat mới", "New Chat")
                ) {
                    guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    startFreshChat()
                }

                if let onToggleFullScreen {
                    StudioIconChipButton(
                        systemImage: isFullScreenMode
                            ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.up.left.and.arrow.down.right",
                        theme: theme,
                        size: 28,
                        iconSize: 11.5,
                        weight: .medium,
                        tint: theme.textPrimary,
                        fill: theme.surface,
                        accessibilityLabel: isFullScreenMode
                            ? preferences.tr("Thu gọn khung chia đôi", "Switch to Split View")
                            : preferences.tr("Mở toàn màn hình", "Expand Full Screen")
                    ) {
                        onToggleFullScreen()
                    }
                }

                // 28pt Minimize (when running in background) or Close (when idle)
                StudioIconChipButton(
                    systemImage: isBusy ? "chevron.down" : "xmark",
                    theme: theme,
                    size: 28,
                    iconSize: isBusy ? 12.5 : 11.5,
                    weight: .semibold,
                    tint: isBusy ? theme.accent : theme.textPrimary,
                    fill: isBusy
                        ? theme.accent.opacity(theme.isDark ? 0.16 : 0.11)
                        : theme.elevatedChip,
                    borderColor: isBusy ? theme.accent.opacity(0.36) : theme.border,
                    accessibilityLabel: isBusy
                        ? preferences.tr("Thu nhỏ (Agent tiếp tục chạy ngầm)", "Minimize (Agent continues in background)")
                        : preferences.tr("Quay lại trình soạn thảo Code", "Return to Code Editor")
                ) {
                    AgentBackgroundCoordinator.shared.triggerLightHaptic()
                    dismissKeyboard()
                    onClose()
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(theme.canvas)
    }

    private func centeredModelSelectorPill(theme: StudioAIChatTheme) -> some View {
        Menu {
            if !aiService.profiles.isEmpty {
                Section(preferences.tr("Nhà cung cấp", "Providers")) {
                    ForEach(aiService.profiles) { profile in
                        Button {
                            dismissKeyboard()
                            if aiService.activeProfile?.id != profile.id {
                                stopActiveGeneration()
                            }
                            aiService.setActiveProfile(profile.id)
                        } label: {
                            HStack {
                                AIProviderLogo(brand: profile.displayBrand)
                                Text(AIChatBrandingHelper.sanitizedName(profile.name))
                                if aiService.activeProfile?.id == profile.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            if let active = aiService.activeProfile {
                let candidates = AIModelRanker.rankedCandidates(
                    from: active.cachedModels,
                    presetID: active.presetID,
                    filter: active.modelFilter,
                    format: active.format
                )
                if !candidates.isEmpty {
                    Section(preferences.tr("Chọn nhanh Model", "Quick Switch Model")) {
                        ForEach(Array(candidates.prefix(8))) { model in
                            Button {
                                dismissKeyboard()
                                aiService.selectFixedModel(model.id, for: active.id)
                            } label: {
                                if active.resolvedModelID == model.id {
                                    Label(model.id, systemImage: "checkmark")
                                } else {
                                    Text(model.id)
                                }
                            }
                        }
                    }
                }
            }

            // ChatGPT Personal <-> Business Workspace Switcher (Isolated)
            workspaceSwitchMenuSection()

            Section(preferences.tr("Hạn mức & Công cụ", "Quotas & Tools")) {
                Button {
                    activeSheet = .quotaUsage
                } label: {
                    Label(
                        preferences.tr("Token & Hạn mức (Giờ / Tuần)", "Tokens & Quotas (Hourly / Weekly)"),
                        systemImage: "chart.bar.xaxis"
                    )
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showContextInspector.toggle()
                    }
                } label: {
                    let meter = formattedContextMeter(cachedContextUsage)
                    Label(
                        preferences.tr("Ngữ cảnh (\(meter))", "Context (\(meter))"),
                        systemImage: "gauge"
                    )
                }

                Button {
                    performCompactConversation()
                } label: {
                    Label(
                        preferences.tr("Nén ngữ cảnh (/compact)", "Compact Context (/compact)"),
                        systemImage: "arrow.down.right.and.arrow.up.left"
                    )
                }
                .disabled(isBusy)

                Button {
                    dismissKeyboard()
                    activeSheet = .memoryManager
                } label: {
                    Label(
                        preferences.tr("Bộ nhớ AI (Global / Project)", "AI Memory (Global / Project)"),
                        systemImage: "bookmark"
                    )
                }

                Button {
                    dismissKeyboard()
                    activeSheet = .projectTools(initialCommand: nil)
                } label: {
                    Label(
                        preferences.tr("Project Memory & Checkpoints", "Project Memory & Checkpoints"),
                        systemImage: "square.stack.3d.up"
                    )
                }

                Button {
                    activeSheet = .config
                } label: {
                    Label(
                        preferences.tr("Cài đặt AI & MCP", "AI Settings & MCP"),
                        systemImage: "slider.horizontal.3"
                    )
                }
            }

            Section(preferences.tr("Định tuyến & Vận hành", "Routing & Runtime")) {
                StudioBackgroundKeepAliveMenuButton(
                    title: preferences.tr("Giữ Agent chạy ngầm", "Background Agent Keep-Alive")
                )

                Button {
                    aiService.enableSmartRouting.toggle()
                } label: {
                    let locked = isActiveProfileBusinessIsolated()
                    let title = locked
                        ? preferences.tr("Smart Routing (Khoá khi dùng Business)", "Smart Routing (Locked on Business)")
                        : preferences.tr("Định tuyến Model thông minh", "Smart Model Routing")
                    if aiService.enableSmartRouting {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(title, systemImage: "arrow.triangle.branch")
                    }
                }

                StudioAutoVerifyMenuButton(
                    onDeviceAgent: onDeviceAgent,
                    title: preferences.tr("Tự kiểm tra & Tự sửa lỗi", "Auto-Verify & Self-Heal")
                )

                Button {
                    aiService.enableAutoFallback.toggle()
                } label: {
                    let title = preferences.tr("Tự dự phòng khi 429/503", "Auto-Fallback on 429/503")
                    if aiService.enableAutoFallback {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(title, systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                if let active = aiService.activeProfile {
                    Button {
                        Task { await aiService.refreshModels(for: active.id) }
                    } label: {
                        Label(
                            preferences.tr("Kiểm tra model mới nhất", "Check Latest Models"),
                            systemImage: "arrow.clockwise"
                        )
                    }
                }
            }

            if aiService.hasActiveUserMessages {
                Divider()
                Button {
                    dismissKeyboard()
                    if aiService.canExportActiveSession, let activeID = aiService.activeSessionID {
                        exportSessionToMarkdown(sessionID: activeID)
                    }
                } label: {
                    Label(
                        preferences.tr("Xuất đoạn chat (.md)", "Export Chat (.md)"),
                        systemImage: "square.and.arrow.up"
                    )
                }
                .disabled(!aiService.canExportActiveSession)
                Button(role: .destructive) {
                    stopActiveGeneration()
                    aiService.clearConversation()
                    onDeviceAgent.activePlan = nil
                    onDeviceAgent.clearLastRunSummary()
                    onDeviceAgent.clearLiveTodoItems()
                    refreshContextBudget()
                } label: {
                    Label(
                        preferences.tr("Xóa nội dung phiên này", "Clear This Chat"),
                        systemImage: "trash"
                    )
                }
            }
        } label: {
            HStack(spacing: 6) {
                AIProviderLogo(
                    brand: activeBrand,
                    size: 15,
                    tint: theme.textPrimary
                )

                Text(activeModelShortLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                StudioActiveQuotaPill(
                    profile: aiService.activeProfile,
                    localAccounts: localAuth.accounts,
                    theme: theme
                )

                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(theme.textSecondary)
            }
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(theme.surface)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(theme.border, lineWidth: 0.5)
            )
        }
        .accessibilityLabel(preferences.tr("Chọn nhà cung cấp, model và hạn mức", "Select Provider, Model, and Quotas"))
    }

    @ViewBuilder
    private func workspaceSwitchMenuSection() -> some View {
        if let active = aiService.activeProfile {
            switch active.format {
            case .chatgptLocalOAuth:
                if let accountID = active.localAccountID,
                   let account = localAuth.account(id: accountID),
                   !account.workspaces.isEmpty {
                    let activeWSID = active.localWorkspaceID ?? account.selectedWorkspaceID
                    Section(preferences.tr("ChatGPT Workspace (Cách ly)", "ChatGPT Workspaces (Isolated)")) {
                        ForEach(account.workspaces) { ws in
                            let isSelected = (ws.id == activeWSID)
                            Button {
                                guard !isSelected, !ws.isDeactivated else { return }
                                let transition = WorkspaceIsolationGuard.describeWorkspaceTransition(
                                    from: activeWSID,
                                    to: ws.id,
                                    workspaces: account.workspaces
                                )
                                activeAlert = .confirmLocalWorkspaceSwitch(
                                    accountID: account.id,
                                    target: ws,
                                    sourceLabel: transition.source,
                                    crossesBoundary: transition.crossesBoundary
                                )
                            } label: {
                                if isSelected {
                                    Label(ws.displayTitle, systemImage: "checkmark")
                                } else {
                                    Label(ws.displayTitle, systemImage: workspaceBadgeSymbol(ws.classification))
                                }
                            }
                            .disabled(ws.isDeactivated)
                        }
                    }
                }

            case .codexAccount:
                if let workspaces = codexAccount.workspaceCatalog?.workspaces, !workspaces.isEmpty {
                    let selectedID = active.codexWorkspaceID ?? codexAccount.workspaceCatalog?.selectedWorkspaceId
                    let selectedWS = workspaces.first(where: { $0.id == selectedID })
                    Section(preferences.tr("Codex Workspaces (Cách ly)", "Codex Workspaces (Isolated)")) {
                        ForEach(workspaces) { ws in
                            let isSelected = (ws.id == selectedID)
                            let wsClass = codexWorkspaceClassification(workspace: ws, planType: nil)
                            Button {
                                guard !isSelected else { return }
                                activeAlert = .confirmCodexWorkspaceSwitch(
                                    target: ws,
                                    sourceLabel: selectedWS?.label ?? "Workspace"
                                )
                            } label: {
                                if isSelected {
                                    Label(ws.label, systemImage: "checkmark")
                                } else {
                                    Label(ws.label, systemImage: workspaceBadgeSymbol(wsClass))
                                }
                            }
                        }
                    }
                }

            default:
                EmptyView()
            }
        }
    }

    // MARK: - 2. Subtle Conditional Status Strip

    private func conditionalStatusStrip(theme: StudioAIChatTheme) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if isActiveProfileBusinessIsolated() {
                    businessIsolationBadge(theme: theme)
                }

                if cachedContextUsage.ratio >= 0.50 || showContextInspector {
                    let meterColor = StudioProgressBar.statusColor(for: cachedContextUsage.clampedRatio)
                    StudioMicroPillButton(
                        title: formattedContextMeter(cachedContextUsage),
                        icon: cachedContextUsage.ratio >= 0.80 ? "exclamationmark.triangle.fill" : "gauge",
                        tone: .custom(meterColor),
                        theme: theme,
                        height: 26
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showContextInspector.toggle()
                        }
                    }

                    StudioMicroPillButton(
                        title: "/compact",
                        icon: "arrow.down.right.and.arrow.up.left",
                        tone: .warning,
                        theme: theme,
                        height: 26,
                        isDisabled: isBusy
                    ) {
                        performCompactConversation()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(theme.canvas)
    }

    @ViewBuilder
    private func businessIsolationBadge(theme: StudioAIChatTheme) -> some View {
        if let active = aiService.activeProfile {
            let info: (classification: WorkspaceClassification, label: String) = {
                switch active.format {
                case .chatgptLocalOAuth:
                    let account = active.localAccountID.flatMap { localAuth.account(id: $0) }
                    let activeWSID = active.localWorkspaceID ?? account?.selectedWorkspaceID
                    let activeWS = account?.workspaces.first(where: { $0.id == activeWSID }) ?? account?.activeWorkspace
                    let cls = activeWS?.classification
                        ?? active.localWorkspaceKind.flatMap(WorkspaceClassification.init(rawValue:))
                        ?? .business
                    let fullLabel = fullReadableWorkspaceBadgeLabel(
                        classification: cls,
                        rawName: activeWS?.name ?? active.localWorkspaceName
                    )
                    return (cls, fullLabel)

                case .codexAccount:
                    let catalog = codexAccount.workspaceCatalog
                    let selectedID = active.codexWorkspaceID ?? catalog?.selectedWorkspaceId
                    let selectedWS = catalog?.workspaces.first(where: { $0.id == selectedID })
                    let cls = codexWorkspaceClassification(
                        workspace: selectedWS,
                        planType: codexAccount.status?.account?.planType
                    )
                    let fullLabel = fullReadableWorkspaceBadgeLabel(
                        classification: cls,
                        rawName: selectedWS?.name ?? codexAccount.status?.account?.workspaceName
                    )
                    return (cls, fullLabel)

                default:
                    let cls = active.localWorkspaceKind.flatMap(WorkspaceClassification.init(rawValue:)) ?? .business
                    return (cls, fullReadableWorkspaceBadgeLabel(classification: cls, rawName: active.localWorkspaceName))
                }
            }()

            let badgeColor = workspaceBadgeColor(info.classification)
            Menu {
                workspaceSwitchMenuSection()
                Divider()
                Button {
                    activeSheet = .quotaUsage
                } label: {
                    Label(
                        preferences.tr("Token & Hạn mức", "Tokens & Quotas"),
                        systemImage: "chart.bar.xaxis"
                    )
                }
                Button {
                    activeSheet = .config
                } label: {
                    Label(
                        preferences.tr("Quản lý Tài khoản & Workspace…", "Manage Accounts & Workspaces…"),
                        systemImage: "person.crop.circle.badge.checkmark"
                    )
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(badgeColor)
                        .frame(width: 5, height: 5)
                    Image(systemName: workspaceBadgeSymbol(info.classification))
                        .font(.system(size: 10, weight: .semibold))
                    Text(info.label)
                        .font(.system(size: 11, weight: .semibold))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundColor(badgeColor)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(badgeColor.opacity(theme.isDark ? 0.16 : 0.11))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(badgeColor.opacity(0.32), lineWidth: 0.5)
                )
            }
        }
    }

    private func workspaceBadgeColor(_ classification: WorkspaceClassification) -> Color {
        switch classification {
        case .personal: return .green
        case .business: return .indigo
        case .edu: return .purple
        }
    }

    private func workspaceBadgeSymbol(_ classification: WorkspaceClassification) -> String {
        switch classification {
        case .personal: return "person.fill"
        case .business: return "building.2.fill"
        case .edu: return "graduationcap.fill"
        }
    }

    private func fullReadableWorkspaceBadgeLabel(classification: WorkspaceClassification, rawName: String?) -> String {
        let trimmed = (rawName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch classification {
        case .personal:
            return "Personal"
        case .business:
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Workspace") == .orderedSame {
                return "Business Workspace"
            }
            return "Business · \(trimmed)"
        case .edu:
            if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Workspace") == .orderedSame {
                return "Edu Workspace"
            }
            return "Edu · \(trimmed)"
        }
    }

    private func codexWorkspaceClassification(workspace: CodexWorkspace?, planType: String?) -> WorkspaceClassification {
        if let kind = workspace?.kind?.lowercased() {
            if kind == "personal" { return .personal }
            if kind.contains("edu") { return .edu }
            return .business
        }
        return WorkspaceClassification.classify(planType: planType)
    }

    // MARK: - 3. Gemini-Style Clean Empty Canvas (36pt Logo + 30pt Action Chip Strip)

    private struct EmptyActionChip: Identifiable {
        let id: String
        let icon: String
        let title: String
        let action: () -> Void
    }

    private func emptyCanvasView(theme: StudioAIChatTheme) -> some View {
        let activeTab = workspace.activeTab
        let activeRelPath = activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let safeActiveRel: String? = {
            guard let rel = activeRelPath, !AgentContextSecretGuard.isSensitivePath(rel) else { return nil }
            return rel
        }()

        var chips: [EmptyActionChip] = [
            EmptyActionChip(
                id: "explain",
                icon: "doc.text",
                title: preferences.tr("Giải thích code", "Explain code"),
                action: {
                    if let rel = safeActiveRel {
                        executePrompt(
                            preferences.tr(
                                "/explain @\(rel) Giải thích rõ luồng hoạt động và các điểm cần chú ý trong file này.",
                                "/explain @\(rel) Explain how this file works and highlight any potential pitfalls."
                            ),
                            mode: .ask,
                            images: []
                        )
                    } else {
                        executePrompt(
                            preferences.tr(
                                "/explain Tóm tắt kiến trúc và các thành phần chính của dự án hiện tại.",
                                "/explain Summarize the architecture and key modules of this workspace."
                            ),
                            mode: .ask,
                            images: []
                        )
                    }
                }
            ),
            EmptyActionChip(
                id: "fix-bugs",
                icon: "wrench.and.screwdriver",
                title: preferences.tr("Tìm & sửa lỗi", "Find & fix bugs"),
                action: {
                    executePrompt(
                        preferences.tr(
                            "/fix @problems Kiểm tra các lỗi biên dịch, cảnh báo và edge case rồi đề xuất bản sửa sạch.",
                            "/fix @problems Inspect diagnostics, bugs, and edge cases and propose clean fixes."
                        ),
                        mode: aiService.activeChatMode,
                        images: []
                    )
                }
            ),
            EmptyActionChip(
                id: "review-git",
                icon: "arrow.triangle.branch",
                title: preferences.tr("Review Git", "Review Git"),
                action: {
                    executePrompt(
                        preferences.tr(
                            "@git Review toàn bộ các thay đổi Git hiện tại: tìm bug, race condition và đề xuất cải thiện.",
                            "@git Review the current Git diff for bugs, regressions, and edge cases."
                        ),
                        mode: .ask,
                        images: []
                    )
                }
            ),
            EmptyActionChip(
                id: "preview-ui",
                icon: onCaptureLivePreview != nil ? "macwindow" : "slider.horizontal.3",
                title: onCaptureLivePreview != nil
                    ? preferences.tr("Chụp Preview sửa UI", "Capture Preview UI")
                    : preferences.tr("Tái cấu trúc", "Refactor"),
                action: {
                    if onCaptureLivePreview != nil {
                        triggerEmptyStatePreviewFix()
                    } else {
                        executePrompt(
                            preferences.tr(
                                "/refactor Rà soát và tái cấu trúc file đang mở cho gọn, dễ bảo trì hơn.",
                                "/refactor Clean up and modularize the active file while keeping behavior identical."
                            ),
                            mode: aiService.activeChatMode,
                            images: []
                        )
                    }
                }
            ),
            EmptyActionChip(
                id: "write-tests",
                icon: "checkmark.circle",
                title: preferences.tr("Viết test", "Write tests"),
                action: {
                    if let rel = safeActiveRel {
                        executePrompt(
                            preferences.tr(
                                "@\(rel) Viết bộ unit test bao phủ luồng chính và edge case cho file này.",
                                "@\(rel) Write comprehensive unit tests covering main flows and edge cases for this file."
                            ),
                            mode: aiService.activeChatMode,
                            images: []
                        )
                    } else {
                        executePrompt(
                            preferences.tr(
                                "Đề xuất và viết bộ unit test quan trọng nhất cho các module chính trong dự án.",
                                "Propose and write high-value unit tests for the core modules in this project."
                            ),
                            mode: aiService.activeChatMode,
                            images: []
                        )
                    }
                }
            )
        ]

        if aiService.activeChatMode == .agent {
            chips.insert(
                EmptyActionChip(
                    id: "fix-until-green",
                    icon: "checkmark.seal",
                    title: preferences.tr("Tự sửa đến xanh", "Fix Until Green"),
                    action: {
                        executePrompt(
                            preferences.tr(
                                "Kiểm tra toàn bộ lỗi biên dịch, chẩn đoán và test trong dự án, tự sửa từng lỗi và chạy kiểm tra lại cho đến khi tất cả đều xanh.",
                                "Inspect all compiler, diagnostic, and test failures in this project, fix them iteratively, and re-verify until everything passes green."
                            ),
                            mode: .agent,
                            images: [],
                            forceAutonomousFixLoop: true
                        )
                    }
                ),
                at: 0
            )
        }

        return ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 56)

                // Centered 36pt Provider Mark + Clean Model/Provider Title
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(theme.surface)
                            .frame(width: 60, height: 60)
                            .overlay(
                                Circle()
                                    .stroke(theme.border, lineWidth: 0.5)
                            )

                        AIProviderLogo(
                            brand: activeBrand,
                            size: 36,
                            tint: theme.textPrimary
                        )
                    }

                    VStack(spacing: 5) {
                        Text(activeProviderTitle)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                            .lineLimit(1)

                        if activeModelShortLabel.caseInsensitiveCompare(activeProviderTitle) != .orderedSame {
                            Text(activeModelShortLabel)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundColor(theme.textSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 24)
                                .background(theme.surface)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                // Single Clean Horizontal Scrollable Strip of 30pt Action Chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chips) { chip in
                            let loading = (chip.id == "preview-ui" && isCapturingEmptyStatePreview)
                            Button {
                                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                                chip.action()
                            } label: {
                                HStack(spacing: 6) {
                                    if loading {
                                        StudioThinkingRingView(size: 11.5, lineWidth: 1.5)
                                    } else {
                                        Image(systemName: chip.icon)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(theme.accent)
                                    }
                                    Text(chip.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(theme.textPrimary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(theme.surface)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(theme.border, lineWidth: 0.5)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isBusy || isCapturingEmptyStatePreview)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                Spacer(minLength: 32)
            }
            .frame(maxWidth: .infinity)
        }
        .compatibleInteractiveKeyboardDismiss()
        .studioTapToDismissKeyboard()
    }

    private func triggerEmptyStatePreviewFix() {
        guard let capture = onCaptureLivePreview, !isCapturingEmptyStatePreview else { return }
        isCapturingEmptyStatePreview = true
        statusNotice = nil
        Task {
            let capturedData = await capture()
            isCapturingEmptyStatePreview = false
            guard let capturedData, let uiImg = UIImage(data: capturedData) else {
                statusNotice = preferences.tr(
                    "Chưa chụp được Live Web Preview — hãy mở xem trước web trước rồi thử lại.",
                    "Could not capture Live Web Preview — open web preview first and try again."
                )
                return
            }
            let compressed = await Task.detached(priority: .userInitiated) {
                NativeDocumentPickerPresenter.downscaleAndCompress(uiImg)
            }.value
            guard let compressed else { return }
            let attachment = AIAttachmentImage(
                jpegData: compressed.data,
                width: compressed.width,
                height: compressed.height
            )
            executePrompt(
                preferences.tr(
                    "/ui Phân tích ảnh chụp Live Web Preview này, chỉ ra điểm chưa đẹp về bố cục/tương phản và đề xuất sửa code sạch.",
                    "/ui Analyze this Live Web Preview screenshot, identify layout/contrast issues, and propose clean UI fixes."
                ),
                mode: aiService.activeChatMode,
                images: [attachment]
            )
        }
    }

    // MARK: - 4. High-FPS Streaming Chat Timeline (Zero Parent Stream Observation)

    private func chatTimelineView(palette: IDEColorPalette, theme: StudioAIChatTheme) -> some View {
        let canonicalWorkspacePath = WorkspaceManager.canonicalPath(workspace.rootURL)
        let isApplyingEdits = projectAgent.isApplying || workspace.isApplyingAgentCheckpoint
        let streamingLast = aiService.messages.last?.isStreaming ?? false

        return GeometryReader { viewportGeo in
            let viewportHeight = viewportGeo.size.height

            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(aiService.messages) { msg in
                                if msg.role == .assistant && msg.isStreaming {
                                    ActiveStreamingAssistantView(
                                        message: msg,
                                        streamState: aiService.streamState,
                                        palette: palette,
                                        isVietnamese: isVN
                                    )
                                    .id(msg.id)
                                } else {
                                    AIChatMessageRow(
                                        message: msg,
                                        palette: palette,
                                        isVietnamese: isVN,
                                        isBusy: isBusy,
                                        isApplyingEdits: isApplyingEdits,
                                        isReviewingAlternateModel: isReviewingAlternateModel,
                                        canRunSSHTest: msg.workspacePath == canonicalWorkspacePath,
                                        onPreviewImage: { img in
                                            activeSheet = .imagePreview(img)
                                        },
                                        onInsertCodeInEditor: onInsertCodeInEditor,
                                        onEditAndResend: {
                                            handleEditAndResend(message: msg)
                                        },
                                        onRegenerate: {
                                            handleRegenerate(assistantMessage: msg)
                                        },
                                        onTimeTravel: {
                                            promptTimeTravel(to: msg)
                                        },
                                        onFork: {
                                            forkThread(from: msg)
                                        },
                                        onReviewHunks: { edits in
                                            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                            let livePending = livePendingEdits(matching: edits, in: msg.id)
                                            guard !livePending.isEmpty else { return }
                                            activeSheet = .hunkDiff(messageID: msg.id, edits: livePending)
                                        },
                                        onAcceptEdits: { edits in
                                            applyEditsSafely(edits, messageID: msg.id)
                                        },
                                        onRejectAllEdits: {
                                            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                            aiService.rejectAllEdits(in: msg.id)
                                        },
                                        onRejectSingleEdit: { editID in
                                            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                            aiService.markEditState(messageID: msg.id, editID: editID, newState: .rejected)
                                        },
                                        onUndoEdit: { edit in
                                            undoAppliedEdit(messageID: msg.id, edit: edit)
                                        },
                                        onCrossModelReview: { edits in
                                            triggerCrossModelReview(for: edits)
                                        },
                                        onExecutePlan: { plan in
                                            executeApprovedPlan(plan, sourceMessageID: msg.id)
                                        },
                                        onReviewSSHTest: { cmd in
                                            activeSheet = .projectTools(initialCommand: cmd)
                                        },
                                        onResumeCodexStream: {
                                            let generationRoot = workspace.rootURL
                                            Task {
                                                await aiService.resumeCodexStream(messageID: msg.id) { relPath in
                                                    safeExistingFileReader(relPath, expectedRoot: generationRoot)
                                                }
                                            }
                                        },
                                        onOpenCodeCanvas: { language, code in
                                            dismissKeyboard()
                                            activeSheet = .codeCanvas(language: language, code: code)
                                        },
                                        onSmartApplyCode: { language, code in
                                            dismissKeyboard()
                                            handleSmartApplyCode(language: language, code: code)
                                        },
                                        onRunCodeSnippet: { language, code in
                                            dismissKeyboard()
                                            handleRunCodeSnippet(language: language, code: code)
                                        },
                                        onRetryErrorMessage: {
                                            handleRegenerate(assistantMessage: msg)
                                        },
                                        onOpenModelSwitcherForError: {
                                            dismissKeyboard()
                                            activeSheet = .config
                                        }
                                    )
                                    .id(msg.id)
                                }
                            }

                            if aiService.isThinking && !streamingLast && !isAgentRunning {
                                HStack(spacing: 8) {
                                    StudioThinkingRingView(size: 13, lineWidth: 1.6)
                                    Text(preferences.tr("Đang kết nối…", "Connecting…"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(theme.textSecondary)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 11)
                                .frame(height: 32)
                                .background(theme.surface)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
                                .id("live-busy-indicator")
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("agent-chat-bottom")
                                .background(
                                    GeometryReader { anchorGeo in
                                        Color.clear.preference(
                                            key: AgentChatBottomAnchorPreferenceKey.self,
                                            value: anchorGeo.frame(in: .named("agent-chat-scroll")).maxY
                                        )
                                    }
                                )
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 12)
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity)
                    }
                    .coordinateSpace(name: "agent-chat-scroll")
                    .compatibleInteractiveKeyboardDismiss()
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { value in
                                if value.translation.height > 8 {
                                    if autoFollowBottom {
                                        autoFollowBottom = false
                                    }
                                } else if value.translation.height < -8 && lastBottomAnchorMaxY <= viewportHeight + 48 {
                                    if !autoFollowBottom {
                                        autoFollowBottom = true
                                    }
                                }
                            }
                            .onEnded { value in
                                if value.translation.height < -6 && lastBottomAnchorMaxY <= viewportHeight + 48 {
                                    autoFollowBottom = true
                                }
                            }
                    )
                    .onPreferenceChange(AgentChatBottomAnchorPreferenceKey.self) { bottomMaxY in
                        lastBottomAnchorMaxY = bottomMaxY
                        lastViewportHeight = viewportHeight
                    }
                    .onChange(of: aiService.messages.count) { _ in
                        if autoFollowBottom {
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                            }
                        }
                    }
                    .onChange(of: forceScrollToBottomNonce) { _ in
                        autoFollowBottom = true
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                        }
                    }

                    // Isolated leaf observers for throttled stream + agent step auto-scroll
                    StreamAutoScrollTriggerView(
                        streamState: aiService.streamState,
                        autoFollowBottom: autoFollowBottom,
                        scrollProxy: proxy
                    )
                    StudioAgentScrollTriggerView(
                        onDeviceAgent: onDeviceAgent,
                        autoFollowBottom: autoFollowBottom,
                        scrollProxy: proxy
                    )

                    // Sleek 30pt Jump-to-Bottom Chip
                    if !autoFollowBottom && lastBottomAnchorMaxY > max(40, lastViewportHeight) + 28 {
                        StudioIconChipButton(
                            systemImage: "arrow.down",
                            theme: theme,
                            size: 30,
                            iconSize: 12.5,
                            weight: .bold,
                            tint: theme.textPrimary,
                            fill: theme.surface,
                            borderColor: theme.borderStrong,
                            accessibilityLabel: preferences.tr("Cuộn xuống cuối", "Scroll to Bottom")
                        ) {
                            autoFollowBottom = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("agent-chat-bottom", anchor: .bottom)
                            }
                        }
                        .shadow(color: theme.shadow, radius: 6, x: 0, y: 2)
                        .padding(.bottom, 10)
                    }
                }
                .studioTapToDismissKeyboard()
            }
        }
    }

    // MARK: - 5. Slim 30pt Pending Diff Micro-Bar, Queue Bar & Status Banners

    private func pendingDiffMicroBar(
        messageID: UUID,
        edits: [AgentProposedEdit],
        theme: StudioAIChatTheme
    ) -> some View {
        let totalAdded = edits.reduce(0) { $0 + $1.addedCount }
        let totalRemoved = edits.reduce(0) { $0 + $1.removedCount }
        let isApplyingEdits = projectAgent.isApplying || workspace.isApplyingAgentCheckpoint

        return HStack(spacing: 6) {
            Image(systemName: "doc.badge.gearshape")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(theme.accent)

            Text(
                preferences.tr(
                    "\(edits.count) file",
                    "\(edits.count) file\(edits.count == 1 ? "" : "s")"
                )
            )
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(theme.textPrimary)
            .fixedSize(horizontal: true, vertical: false)

            Text("+\(totalAdded)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundColor(theme.positive)
            Text("−\(totalRemoved)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundColor(theme.destructive)

            Spacer(minLength: 4)

            StudioMicroPillButton(
                title: "Diff",
                icon: "text.magnifyingglass",
                tone: .accent,
                theme: theme,
                height: 26,
                horizontalPadding: 8,
                isDisabled: isApplyingEdits
            ) {
                guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                let livePending = livePendingEdits(matching: edits, in: messageID)
                guard !livePending.isEmpty else { return }
                activeSheet = .hunkDiff(messageID: messageID, edits: livePending)
            }

            StudioMicroPillButton(
                title: preferences.tr("Áp dụng", "Apply"),
                icon: "checkmark",
                tone: .solidPositive,
                theme: theme,
                height: 26,
                horizontalPadding: 8,
                isDisabled: isApplyingEdits
            ) {
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                applyEditsSafely(edits, messageID: messageID)
            }

            StudioIconChipButton(
                systemImage: "xmark",
                theme: theme,
                size: 24,
                iconSize: 9.5,
                weight: .bold,
                tint: theme.destructive,
                fill: theme.destructive.opacity(theme.isDark ? 0.16 : 0.10),
                borderColor: theme.destructive.opacity(0.30),
                isDisabled: isApplyingEdits,
                accessibilityLabel: preferences.tr("Từ chối tất cả thay đổi", "Reject All Changes")
            ) {
                guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                aiService.rejectAllEdits(in: messageID)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 30)
        .background(theme.surface)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(theme.accent.opacity(0.32), lineWidth: 0.5)
        )
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private func promptQueueBar(theme: StudioAIChatTheme) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(theme.warning)
                Text(preferences.tr(
                    "Hàng đợi (\(aiService.queuedPrompts.count))",
                    "Queued (\(aiService.queuedPrompts.count))"
                ))
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(theme.warning)
                Spacer()
                StudioMicroPillButton(
                    title: preferences.tr("Xóa hết", "Clear"),
                    tone: .neutral,
                    theme: theme,
                    height: 22,
                    horizontalPadding: 7
                ) {
                    aiService.clearPromptQueue()
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(aiService.queuedPrompts) { queued in
                        HStack(spacing: 5) {
                            Image(systemName: queued.mode.symbol)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(AIChatBrandingHelper.modeAccentColor(queued.mode, theme: theme))
                            Text(queued.text)
                                .font(.system(size: 11.5))
                                .foregroundColor(theme.textPrimary)
                                .lineLimit(1)
                                .frame(maxWidth: 180, alignment: .leading)
                            Button {
                                aiService.removeQueuedPrompt(id: queued.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundColor(theme.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(theme.surface)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(theme.warning.opacity(0.30), lineWidth: 0.5)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 5)
    }

    @ViewBuilder
    private func statusBannersSection(theme: StudioAIChatTheme) -> some View {
        if onDeviceAgent.canContinueFromCheckpoint, let checkpoint = onDeviceAgent.lastRunCheckpoint {
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(theme.accent)
                Text(preferences.tr(
                    "Đã dừng sau \(checkpoint.turnsCompleted) lượt (\(checkpoint.toolCallsCompleted) công cụ).",
                    "Paused at \(checkpoint.turnsCompleted) turns (\(checkpoint.toolCallsCompleted) tools)."
                ))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(theme.textPrimary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    let diagSummary = buildDiagnosticsSummary()
                    let lastOut = runner.consoleOutput
                    onDeviceAgent.continueFromLastCheckpoint(
                        extraTurns: 8,
                        aiService: aiService,
                        workspace: workspace,
                        runner: runner,
                        projectAgent: projectAgent,
                        sshService: sshService,
                        gitService: gitService,
                        intelligence: intelligence,
                        theosService: theosService,
                        lastConsoleOutput: lastOut,
                        diagnosticsSummary: diagSummary
                    )
                } label: {
                    Text(preferences.tr("Tiếp tục (+8)", "Continue (+8)"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(theme.accent)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                Button {
                    onDeviceAgent.dismissRunCheckpoint()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(theme.accent.opacity(theme.isDark ? 0.14 : 0.09))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(theme.accent.opacity(0.28), lineWidth: 0.5)
            )
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }

        if let statusNotice {
            HStack(spacing: 7) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.accent)
                Text(statusNotice)
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    self.statusNotice = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(theme.accent.opacity(theme.isDark ? 0.14 : 0.10))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(theme.accent.opacity(0.28), lineWidth: 0.5)
            )
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }

        if let agentErr = projectAgent.errorMessage {
            warningNoticeBanner(text: agentErr, theme: theme) {
                projectAgent.errorMessage = nil
            }
        }

        if let authErr = localAuth.errorMessage, !authErr.isEmpty {
            warningNoticeBanner(text: authErr, theme: theme) {
                localAuth.errorMessage = nil
            }
        }

        if let historyError = aiService.historySaveError {
            Text(preferences.tr("Chưa lưu được lịch sử chat: ", "Chat history was not saved: ") + historyError)
                .font(.system(size: 11))
                .foregroundColor(theme.warning)
                .padding(.horizontal, 14)
                .padding(.top, 4)
        }
    }

    private func warningNoticeBanner(
        text: String,
        theme: StudioAIChatTheme,
        onDismiss: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 7) {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundColor(theme.warning)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(theme.warning)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(theme.warning.opacity(theme.isDark ? 0.12 : 0.09))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(theme.warning.opacity(0.28), lineWidth: 0.5)
        )
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private func quotaFallbackMicroBanner(
        _ rec: AIQuotaFallbackRecommendation,
        theme: StudioAIChatTheme
    ) -> some View {
        let targetIsBusiness: Bool = {
            guard let targetProfile = aiService.profile(id: rec.targetProfileID) else {
                return rec.crossesBusinessBoundary ? !isActiveProfileBusinessIsolated() : isActiveProfileBusinessIsolated()
            }
            return aiService.isProfileBusinessIsolated(targetProfile)
        }()
        let crossesBoundary = rec.crossesBusinessBoundary || (isActiveProfileBusinessIsolated() != targetIsBusiness)
        let bannerTint = crossesBoundary ? theme.warning : theme.accent
        let safeTargetName = AIChatBrandingHelper.sanitizedName(rec.targetDisplayName)
        let shortTargetName: String = {
            if safeTargetName.count <= 14 { return safeTargetName }
            return String(safeTargetName.prefix(13)) + "…"
        }()

        return HStack(spacing: 6) {
            Image(systemName: crossesBoundary ? "lock.shield.fill" : "bolt.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(bannerTint)

            Text(rec.reason)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            StudioMicroPillButton(
                title: preferences.tr("Đổi: \(shortTargetName)", "Switch: \(shortTargetName)"),
                icon: crossesBoundary ? "lock.shield" : "arrow.triangle.2.circlepath",
                tone: crossesBoundary ? .warning : .solidAccent,
                theme: theme,
                height: 24,
                horizontalPadding: 8
            ) {
                AgentBackgroundCoordinator.shared.triggerLightHaptic()
                dismissKeyboard()
                if crossesBoundary {
                    activeAlert = .confirmQuotaFallbackCrossBoundary(rec)
                } else {
                    stopActiveGeneration()
                    aiService.setActiveProfile(rec.targetProfileID)
                    aiService.dismissQuotaFallbackRecommendation()
                    statusNotice = preferences.tr(
                        "Đã chuyển sang \(safeTargetName).",
                        "Switched to \(safeTargetName)."
                    )
                }
            }
            .lineLimit(1)
            .accessibilityLabel(preferences.tr("Đổi sang \(safeTargetName)", "Switch to \(safeTargetName)"))

            StudioIconChipButton(
                systemImage: "xmark",
                theme: theme,
                size: 22,
                iconSize: 9.5,
                weight: .bold,
                tint: theme.textSecondary,
                fill: theme.elevatedChip,
                accessibilityLabel: preferences.tr("Ẩn gợi ý chuyển model", "Dismiss Fallback Suggestion")
            ) {
                aiService.dismissQuotaFallbackRecommendation()
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 30)
        .background(theme.surface)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(bannerTint.opacity(0.36), lineWidth: 0.5)
        )
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    // MARK: - 6. Context Inspector Panel (Cached Budget, Zero Per-Frame Recalculation)

    private func computeEstimatedContextChars() -> Int {
        let activeChars: Int = {
            guard let tab = workspace.activeTab else { return 0 }
            let rel = workspace.relativePath(for: tab.fileURL)
            return AgentContextSecretGuard.isSensitivePath(rel) ? 0 : tab.content.count
        }()
        let memCap = aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
        let memChars = projectAgent.memory.context(maxCharacters: memCap).count
        let treeChars = cachedWorkspaceTree.count
        let consoleChars = min(1800, runner.consoleOutput.count)
        return activeChars + memChars + treeChars + consoleChars
    }

    private func refreshContextBudget() {
        cachedContextUsage = aiService.currentContextUsage(systemPromptChars: computeEstimatedContextChars())
    }

    private func formattedContextMeter(_ usage: AgentContextUsage) -> String {
        let used = AIQuotaAndUsageCore.formatCompactTokens(usage.usedTokens)
        let window = AIQuotaAndUsageCore.formatCompactTokens(usage.windowTokens)
        return "~\(used) / \(window) (\(usage.percentUsed)%)"
    }

    private func contextInspectorPanel(theme: StudioAIChatTheme) -> some View {
        let activeRel = workspace.activeTab.map { workspace.relativePath(for: $0.fileURL) }
        let isActiveSensitive = activeRel.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false
        let diagCount = intelligence?.diagnostics.count ?? 0
        let gitCount = gitService?.changedFiles.count ?? 0
        let memLen = projectAgent.memory.context(
            maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
        ).count

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(preferences.tr("Ngữ cảnh & Cửa sổ Token", "Context & Token Window"), systemImage: "eye.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(theme.accent)
                Spacer()
                Text(formattedContextMeter(cachedContextUsage))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(StudioProgressBar.statusColor(for: cachedContextUsage.clampedRatio))
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showContextInspector = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }

            StudioProgressBar(progress: cachedContextUsage.clampedRatio, theme: theme, height: 4)

            HStack(spacing: 8) {
                Text(preferences.tr("File đang mở:", "Active:") + " \(activeRel ?? "—")")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(isActiveSensitive ? theme.warning : theme.textPrimary)
                    .lineLimit(1)
                if isActiveSensitive {
                    Text(preferences.tr("Đã ẩn (.env/key)", "Protected"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(theme.warning)
                }
            }

            HStack {
                Text("Files: \(cachedRelativeFilePaths.count) · Memory: \(memLen)c · @problems: \(diagCount) · @git: \(gitCount)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                StudioMicroPillButton(
                    title: preferences.tr("Hạn mức", "Quotas"),
                    icon: "chart.bar.xaxis",
                    tone: .accent,
                    theme: theme,
                    height: 22,
                    horizontalPadding: 7
                ) {
                    activeSheet = .quotaUsage
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border).frame(height: 0.5)
        }
    }

    // MARK: - 7. Custom Slash Skill Manager Sheet

    private var skillCreatorSheet: some View {
        CompatibleNavigationContainer {
            Form {
                Section(preferences.tr("Tạo '/' Skill mới", "Create New '/' Skill")) {
                    TextField("/command (vd: /api, /clean)", text: $newSkillCmd)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField(preferences.tr("Tên ngắn gọn", "Short Title"), text: $newSkillTitle)
                    TextField(
                        preferences.tr("Chỉ dẫn chi tiết cho AI khi gọi skill này…", "Instruction injected when calling this skill…"),
                        text: $newSkillInstruction
                    )
                    Button {
                        aiService.addCustomSkill(
                            slashCommand: newSkillCmd,
                            title: newSkillTitle,
                            instruction: newSkillInstruction
                        )
                        newSkillCmd = ""
                        newSkillTitle = ""
                        newSkillInstruction = ""
                    } label: {
                        Label(preferences.tr("Lưu Slash Skill", "Save Slash Skill"), systemImage: "checkmark.circle.fill")
                    }
                    .disabled(
                        newSkillCmd.trimmingCharacters(in: .whitespaces).isEmpty
                            || newSkillInstruction.trimmingCharacters(in: .whitespaces).isEmpty
                    )
                }

                Section(preferences.tr("Tất cả Skills (/cmd)", "Available Slash Skills")) {
                    ForEach(aiService.allSkills) { skill in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(skill.slashCommand) — \(skill.title)")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundColor(.orange)
                                Text(skill.summary)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if !skill.isBuiltIn {
                                Button(role: .destructive) {
                                    aiService.deleteCustomSkill(id: skill.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle(preferences.tr("Slash Skills (/)", "Slash Skills (/)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        activeSheet = nil
                    }
                }
            }
        }
    }

    // MARK: - 8. Actions, Dispatch, Session Controls & Safety Guards

    private func dismissKeyboard() {
        StudioKeyboardDismiss.dismiss()
    }

    private func startFreshChat() {
        dismissKeyboard()
        stopActiveGeneration()
        aiService.createNewSession()
        onDeviceAgent.activePlan = nil
        onDeviceAgent.clearLastRunSummary()
        onDeviceAgent.clearLiveTodoItems()
        statusNotice = nil
        autoFollowBottom = true
        refreshContextBudget()
    }

    private func refreshWorkspaceCache() {
        cachedWorkspaceTree = workspace.workspaceSummaryTree()
        cachedRelativeFilePaths = workspace.flattenFiles(in: workspace.fileTree)
            .map { workspace.relativePath(for: $0) }
            .filter { !AgentContextSecretGuard.isSensitivePath($0) }
    }

    private func stopActiveGeneration() {
        if onDeviceAgent.isRunning || aiService.isThinking || aiService.streamState.isStreaming {
            suppressNextQueueDrain = true
        }
        AISpeechService.shared.stop()
        if onDeviceAgent.isRunning {
            onDeviceAgent.stop()
        }
        aiService.stopGenerating()
    }

    private func queueOrPresentNoticeAlert(title: String, message: String) {
        let alert = AgentPanelAlert.notice(title: title, message: message)
        let elapsedSinceDismiss = Date().timeIntervalSince(lastAlertDismissedAt)
        if activeAlert == nil && elapsedSinceDismiss >= 0.35 {
            activeAlert = alert
            return
        }
        pendingFollowUpAlert = alert
        if activeAlert == nil {
            schedulePendingFollowUpAlertFlush()
        }
    }

    private func schedulePendingFollowUpAlertFlush() {
        guard pendingFollowUpAlert != nil else { return }
        followUpAlertTask?.cancel()
        let originRoot = workspace.rootURL
        let remainingDelay = max(0.05, 0.35 - Date().timeIntervalSince(lastAlertDismissedAt))
        let delayNs = UInt64(remainingDelay * 1_000_000_000)
        followUpAlertTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: delayNs) } catch { return }
            guard !Task.isCancelled,
                  workspace.rootURL == originRoot,
                  activeAlert == nil,
                  let nextAlert = pendingFollowUpAlert else {
                return
            }
            pendingFollowUpAlert = nil
            followUpAlertTask = nil
            activeAlert = nextAlert
        }
    }

    private func handleBusyTransition() {
        let currentlyBusy = isBusy
        defer { wasBusyForAutoSpeak = currentlyBusy }
        guard wasBusyForAutoSpeak && !currentlyBusy else { return }
        guard AISpeechService.shared.handsFreeAutoSpeak else { return }
        guard let latestAssistant = aiService.messages.last,
              latestAssistant.role == .assistant,
              !latestAssistant.isStreaming,
              latestAssistant.id != lastAutoSpokenMessageID else {
            return
        }
        let trimmed = latestAssistant.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastAutoSpokenMessageID = latestAssistant.id
        AISpeechService.shared.speak(
            messageID: latestAssistant.id,
            text: trimmed,
            isVietnamese: isVN
        )
    }

    private func drainQueuedPromptIfIdle() {
        guard !aiService.isThinking, !onDeviceAgent.isRunning, !isSubmittingPrompt else { return }
        if suppressNextQueueDrain {
            suppressNextQueueDrain = false
            return
        }
        guard let next = aiService.dequeueNextPrompt() else { return }
        Task { @MainActor in
            guard !aiService.isThinking, !onDeviceAgent.isRunning else { return }
            aiService.activeChatMode = next.mode
            executePrompt(next.text, mode: next.mode, images: [])
        }
    }

    private func performCompactConversation() {
        guard !isBusy else { return }
        if aiService.compactActiveConversation(keepRecent: 6) != nil {
            refreshContextBudget()
            statusNotice = preferences.tr(
                "Đã nén lịch sử cũ vào bộ nhớ tóm tắt để giảm token.",
                "Compacted earlier turns into memory summary to free context tokens."
            )
        } else {
            statusNotice = preferences.tr(
                "Cuộc hội thoại hiện còn ngắn (≤ 6 lượt), chưa cần nén.",
                "Conversation is still short (≤ 6 turns); nothing to compact yet."
            )
        }
    }

    private func handleEditAndResend(message: AIChatMessage) {
        guard !isBusy, message.role == .user else { return }
        let savedImages = message.attachedImages
        let previousSessionID = aiService.activeSessionID
        stopActiveGeneration()
        onDeviceAgent.activePlan = nil
        if let originalText = aiService.prepareEditAndResend(messageID: message.id) {
            let sessionChanged = (previousSessionID != aiService.activeSessionID)
            if sessionChanged {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 25_000_000)
                    guard aiService.activeSessionID == nil else { return }
                    editDraftText = originalText
                    editDraftImages = savedImages
                }
            } else {
                editDraftText = originalText
                editDraftImages = savedImages
            }
            refreshContextBudget()
        }
    }

    private func handleRegenerate(assistantMessage: AIChatMessage) {
        guard !isBusy, assistantMessage.role == .assistant else { return }
        guard let assistantIndex = aiService.messages.firstIndex(where: { $0.id == assistantMessage.id }) else {
            return
        }
        var userIdx = assistantIndex - 1
        while userIdx >= 0 && aiService.messages[userIdx].role != .user {
            userIdx -= 1
        }
        guard userIdx >= 0 else { return }

        let targetUserMsg = aiService.messages[userIdx]
        let savedImages = targetUserMsg.attachedImages
        let targetMode = targetUserMsg.modeRaw.flatMap(AgentChatMode.init(rawValue:)) ?? aiService.activeChatMode

        stopActiveGeneration()
        onDeviceAgent.activePlan = nil
        if let promptText = aiService.prepareEditAndResend(messageID: targetUserMsg.id) {
            suppressNextQueueDrain = false
            executePrompt(promptText, mode: targetMode, images: savedImages)
        }
    }

    private func rollbackLastAgentRun() {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard !isBusy, !isRollingBackLastRun, !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else {
            return
        }
        let checkpointIDs = onDeviceAgent.lastRunCheckpointIDs
        guard !checkpointIDs.isEmpty else {
            onDeviceAgent.clearLastRunSummary()
            return
        }

        isRollingBackLastRun = true
        let originRoot = workspace.rootURL
        let originCanon = WorkspaceManager.canonicalPath(originRoot)
        Task {
            defer { isRollingBackLastRun = false }
            await projectAgent.activate(originRoot)
            guard !BiometricVaultService.shared.isLocked,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon else {
                return
            }
            var restoredIDs: [UUID] = []
            for cpID in checkpointIDs {
                if BiometricVaultService.shared.isLocked
                    || WorkspaceManager.canonicalPath(workspace.rootURL) != originCanon {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    return
                }
                if projectAgent.checkpoints.first(where: { $0.id == cpID })?.state == .restored {
                    restoredIDs.append(cpID)
                    continue
                }
                projectAgent.errorMessage = nil
                await projectAgent.restore(cpID, workspace: workspace, ai: aiService)
                let postState = projectAgent.checkpoints.first(where: { $0.id == cpID })?.state
                if postState == .restored {
                    restoredIDs.append(cpID)
                }
                if BiometricVaultService.shared.isLocked
                    || WorkspaceManager.canonicalPath(workspace.rootURL) != originCanon {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    return
                }
                if let err = projectAgent.errorMessage, !err.isEmpty {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    statusNotice = preferences.tr(
                        "Không thể hoàn tác hoàn toàn: \(err)",
                        "Rollback stopped due to error: \(err)"
                    )
                    return
                }
                guard postState == .restored else {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    statusNotice = preferences.tr(
                        "Không thể hoàn tác một checkpoint (chưa lưu được tab hoặc dự án đang bận).",
                        "Could not roll back a checkpoint (unsaved tab or project busy)."
                    )
                    return
                }
            }
            if !restoredIDs.isEmpty {
                reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
            }
            guard !BiometricVaultService.shared.isLocked,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon else {
                return
            }
            onDeviceAgent.clearLastRunSummary()
            statusNotice = preferences.tr(
                "Đã hoàn tác toàn bộ thay đổi của lần chạy Agent vừa rồi.",
                "Rolled back all changes from the last Agent run."
            )
        }
    }

    private func executeApprovedPlan(_ plan: AgentExecutionPlan, sourceMessageID: UUID?) {
        guard !isBusy else { return }
        var approved = plan
        approved.isApproved = true
        onDeviceAgent.activePlan = approved
        let resolvedMessageID = sourceMessageID
            ?? aiService.messages.last(where: { $0.executionPlan?.id == plan.id })?.id
        if let targetMessageID = resolvedMessageID {
            aiService.mutateMessage(targetMessageID) { msg in
                msg.executionPlan = approved
            }
        }
        aiService.activeChatMode = .agent
        suppressNextQueueDrain = false

        let stepsList = approved.steps.enumerated().map { idx, step in
            let detailSuffix = step.detail.isEmpty ? "" : " — \(step.detail)"
            return "\(idx + 1). \(step.title)\(detailSuffix)"
        }.joined(separator: "\n")
        let filesLine = approved.targetFiles.isEmpty
            ? ""
            : "\nTarget files: \(approved.targetFiles.joined(separator: ", "))"

        let executionPrompt = """
        Execute the approved plan "\(approved.title)" step by step in Agent mode.\(filesLine)

        Steps:
        \(stepsList)
        """
        executePrompt(executionPrompt, mode: .agent, images: [])
    }

    private func executePrompt(
        _ rawText: String,
        mode: AgentChatMode,
        images: [AIAttachmentImage],
        forceAutonomousFixLoop: Bool = false
    ) {
        guard !isSubmittingPrompt else { return }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        // Intercept local slash commands in ALL modes (Ask / Plan / Agent)
        if images.isEmpty {
            let low = trimmed.lowercased()
            if low == "/config" || low == "/model" {
                dismissKeyboard()
                activeSheet = .config
                return
            }
            if low == "/quota" || low == "/usage" {
                dismissKeyboard()
                activeSheet = .quotaUsage
                return
            }
            if low == "/memory" {
                dismissKeyboard()
                activeSheet = .memoryManager
                return
            }
            if low == "/checkpoints" || low == "/sshtest" {
                dismissKeyboard()
                activeSheet = .projectTools(initialCommand: nil)
                return
            }
            if low == "/compact" {
                performCompactConversation()
                return
            }
        }

        guard !trimmed.isEmpty || !images.isEmpty else { return }
        AISpeechService.shared.stop()
        isSubmittingPrompt = true
        autoFollowBottom = true
        forceScrollToBottomNonce &+= 1

        let usesCodexBridge = (aiService.activeProfile?.format == .codexAccount)

        if (mode == .agent || mode == .plan) && !usesCodexBridge {
            let diagSummary = buildDiagnosticsSummary()
            let lastOut = runner.consoleOutput
            onDeviceAgent.runUnifiedTurn(
                userPrompt: trimmed,
                mode: mode,
                attachedImages: images,
                aiService: aiService,
                workspace: workspace,
                runner: runner,
                projectAgent: projectAgent,
                sshService: sshService,
                gitService: gitService,
                intelligence: intelligence,
                theosService: theosService,
                lastConsoleOutput: lastOut,
                diagnosticsSummary: diagSummary,
                forceAutonomousFixLoop: forceAutonomousFixLoop
            )
            isSubmittingPrompt = false
        } else {
            submitDirectChatPrompt(trimmed, images: images)
        }
    }

    private func safeActiveTabContext(expectedRoot: URL) -> (path: String, content: String?, snippet: String?)? {
        guard workspace.rootURL == expectedRoot,
              let tab = workspace.activeTab,
              let insideRel = workspace.relativePathIfInsideRoot(tab.fileURL) else {
            return nil
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: tab.fileURL.path),
           (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            return nil
        }
        let stdRoot = expectedRoot.standardizedFileURL.path
        let stdPrefix = stdRoot.hasSuffix("/") ? stdRoot : (stdRoot + "/")
        let stdTarget = tab.fileURL.standardizedFileURL.path
        if stdTarget.hasPrefix(stdPrefix) {
            let lexRel = String(stdTarget.dropFirst(stdPrefix.count))
            if !lexRel.isEmpty {
                if WorkspaceManager.hasSymlinkInRelativeChain(lexRel, under: expectedRoot)
                    || AgentContextSecretGuard.isSensitivePath(lexRel) {
                    return nil
                }
            }
        }
        guard !WorkspaceManager.hasSymlinkInRelativeChain(insideRel, under: expectedRoot) else {
            return nil
        }
        let canonTarget = WorkspaceManager.canonicalPath(tab.fileURL)
        guard !AgentContextSecretGuard.isSensitivePath(insideRel),
              !AgentContextSecretGuard.isSensitivePath(canonTarget),
              !AgentContextSecretGuard.isSensitivePath(tab.fileURL.path),
              !AgentContextSecretGuard.isSensitivePath(tab.title) else {
            return nil
        }
        if tab.isReadOnlyLargeFile {
            return (path: insideRel, content: nil, snippet: nil)
        }
        return (
            path: insideRel,
            content: tab.content,
            snippet: workspace.selectedSnippetInActiveTab()
        )
    }

    private func submitDirectChatPrompt(_ text: String, images: [AIAttachmentImage] = []) {
        let generationRoot = workspace.rootURL
        let safeActive = safeActiveTabContext(expectedRoot: generationRoot)
        let activePath = safeActive?.path
        let activeCode = safeActive?.content
        let snippet = safeActive?.snippet
        let tree = cachedWorkspaceTree.isEmpty ? workspace.workspaceSummaryTree() : cachedWorkspaceTree
        let lastOut = runner.consoleOutput
        let diagText = buildDiagnosticsSummary()

        let gitText: String = {
            guard let git = gitService, !git.changedFiles.isEmpty else { return "" }
            return "Branch: \(git.currentBranch)\n"
                + git.changedFiles.prefix(15).map {
                    "[\($0.statusBadge)] \($0.relativePath) (+\($0.addedLines)/-\($0.removedLines))"
                }.joined(separator: "\n")
        }()

        Task {
            defer { isSubmittingPrompt = false }
            await projectAgent.activate(generationRoot)
            guard workspace.rootURL == generationRoot else { return }
            await projectAgent.record("request", text, project: generationRoot)
            await aiService.sendPrompt(
                userPrompt: text,
                workspaceTree: tree,
                activeFilePath: activePath,
                activeFileContent: activeCode,
                selectedSnippet: snippet,
                lastConsoleOutput: lastOut,
                attachedImages: images,
                diagnosticsSummary: diagText,
                gitDiffSummary: gitText,
                workspaceRootPath: WorkspaceManager.canonicalPath(generationRoot),
                projectMemoryContext: projectAgent.memory.context(
                    maxCharacters: aiService.activeProfile?.format == .appleOnDevice ? 2000 : 10_000
                ),
                existingFileReader: { relPath in
                    safeExistingFileReader(relPath, expectedRoot: generationRoot)
                }
            )
            if workspace.rootURL == generationRoot,
               let reply = aiService.messages.last,
               reply.role == .assistant,
               !reply.isStreaming {
                if let plan = reply.executionPlan {
                    onDeviceAgent.activePlan = plan
                }
                let paths = reply.proposedEdits.map(\.relativePath).joined(separator: ", ")
                await projectAgent.record(
                    "agent response",
                    String(reply.text.prefix(1800)) + "\nProposed files: " + paths,
                    project: generationRoot
                )
            }
        }
    }

    private func buildDiagnosticsSummary() -> String {
        guard let intel = intelligence, !intel.diagnostics.isEmpty else { return "" }
        return intel.diagnostics.prefix(20).map {
            "Line \($0.line) [\($0.severity)]: \($0.message)"
        }.joined(separator: "\n")
    }

    private func safeExistingFileReader(_ relPath: String, expectedRoot: URL) -> String? {
        guard workspace.rootURL == expectedRoot else { return nil }
        let clean = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !clean.isEmpty,
              WorkspaceManager.isSafeRelativeSyncPath(relPath),
              WorkspaceManager.isSafeRelativeSyncPath(clean),
              !WorkspaceManager.hasSymlinkInRelativeChain(clean, under: workspace.rootURL),
              !AgentContextSecretGuard.isSensitivePath(relPath),
              !AgentContextSecretGuard.isSensitivePath(clean) else {
            return nil
        }
        let url = workspace.rootURL.appendingPathComponent(clean)
        let canonRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let canonTarget = WorkspaceManager.canonicalPath(url)
        let rootPrefix = canonRoot.hasSuffix("/") ? canonRoot : (canonRoot + "/")
        guard canonTarget.hasPrefix(rootPrefix) else { return nil }
        let canonicalRel = String(canonTarget.dropFirst(rootPrefix.count))
        guard !canonicalRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(canonicalRel),
              !AgentContextSecretGuard.isSensitivePath(canonTarget) else {
            return nil
        }
        if let tab = workspace.openTabs.first(where: {
            $0.fileURL.standardizedFileURL == url.standardizedFileURL
                || WorkspaceManager.canonicalPath($0.fileURL) == canonTarget
        }) {
            return tab.isReadOnlyLargeFile ? nil : tab.content
        }
        return TextFileTransaction.readSnapshot(at: url, maxBytes: 256 * 1024)
    }

    // MARK: - 9. Checkpoint-Safe Apply, Partial Hunk Apply, Undo, Time-Travel, Fork & Cross-Model Review

    private func livePendingEdits(matching requested: [AgentProposedEdit], in messageID: UUID) -> [AgentProposedEdit] {
        guard let targetMsg = aiService.messages.first(where: { $0.id == messageID }) else {
            return requested.filter { $0.state == .pending }
        }
        let requestedIDs = Set(requested.map(\.id))
        return targetMsg.proposedEdits.filter { requestedIDs.contains($0.id) && $0.state == .pending }
    }

    private func applyEditsSafely(_ edits: [AgentProposedEdit], messageID: UUID) {
        guard !edits.isEmpty, !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        let livePending = livePendingEdits(matching: edits, in: messageID)
        guard !livePending.isEmpty else { return }
        let priorCheckpointID = projectAgent.checkpoints.first?.id
        let appliedIDs = Set(livePending.map(\.id))

        Task {
            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
            projectAgent.errorMessage = nil
            await projectAgent.apply(livePending, messageID: messageID, workspace: workspace, ai: aiService)
            if projectAgent.errorMessage == nil,
               let latestCP = projectAgent.checkpoints.first,
               latestCP.id != priorCheckpointID,
               latestCP.state == .applied {
                aiService.mutateMessage(messageID) { msg in
                    msg.recordCheckpoint(latestCP.id)
                    for idx in msg.proposedEdits.indices where appliedIDs.contains(msg.proposedEdits[idx].id) {
                        if msg.proposedEdits[idx].state == .applied {
                            msg.proposedEdits[idx].checkpointID = latestCP.id
                        }
                    }
                }
            }
        }
    }

    private func applyPartialHunkEdits(
        _ selections: [AgentPartialHunkSelection],
        messageID: UUID
    ) {
        guard !selections.isEmpty, !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        let targetMsg = aiService.messages.first(where: { $0.id == messageID })
        let canonicalRoot = WorkspaceManager.canonicalPath(workspace.rootURL)

        var filteredSelections: [AgentPartialHunkSelection] = []
        for selection in selections {
            if let targetMsg {
                guard let liveExisting = targetMsg.proposedEdits.first(where: { $0.id == selection.originalEditID }),
                      liveExisting.state == .pending,
                      liveExisting.previousContent == selection.resolvedEdit.previousContent,
                      (liveExisting.workspacePath == nil || liveExisting.workspacePath == canonicalRoot) else {
                    continue
                }
                var updated = selection.resolvedEdit
                if updated.workspacePath == nil {
                    updated.workspacePath = liveExisting.workspacePath ?? canonicalRoot
                }
                var updatedRemaining = selection.remainingPendingEdit
                if var remaining = updatedRemaining, remaining.workspacePath == nil {
                    remaining.workspacePath = liveExisting.workspacePath ?? canonicalRoot
                    updatedRemaining = remaining
                }
                filteredSelections.append(AgentPartialHunkSelection(
                    originalEditID: selection.originalEditID,
                    resolvedEdit: updated,
                    remainingPendingEdit: updatedRemaining,
                    acceptedHunkCount: selection.acceptedHunkCount,
                    totalHunkCount: selection.totalHunkCount
                ))
            } else {
                guard selection.resolvedEdit.state == .pending,
                      (selection.resolvedEdit.workspacePath == nil || selection.resolvedEdit.workspacePath == canonicalRoot) else {
                    continue
                }
                var updated = selection.resolvedEdit
                if updated.workspacePath == nil {
                    updated.workspacePath = canonicalRoot
                }
                filteredSelections.append(AgentPartialHunkSelection(
                    originalEditID: selection.originalEditID,
                    resolvedEdit: updated,
                    remainingPendingEdit: nil,
                    acceptedHunkCount: selection.acceptedHunkCount,
                    totalHunkCount: selection.totalHunkCount
                ))
            }
        }

        let editsToApply = filteredSelections.map(\.resolvedEdit)
        guard !editsToApply.isEmpty else {
            statusNotice = preferences.tr(
                "Không còn đề xuất hợp lệ đang chờ áp dụng.",
                "No live pending edits remain to apply."
            )
            return
        }

        let priorCheckpointID = projectAgent.checkpoints.first?.id
        Task {
            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
            projectAgent.errorMessage = nil
            await projectAgent.apply(editsToApply, messageID: messageID, workspace: workspace, ai: aiService)
            if projectAgent.errorMessage == nil,
               let latestCP = projectAgent.checkpoints.first,
               latestCP.id != priorCheckpointID,
               latestCP.state == .applied {
                if targetMsg != nil {
                    var partialRemainingFiles = 0
                    aiService.mutateMessage(messageID) { msg in
                        msg.recordCheckpoint(latestCP.id)
                        for selection in filteredSelections {
                            guard let idx = msg.proposedEdits.firstIndex(where: {
                                $0.id == selection.originalEditID && $0.state == .pending
                            }) else {
                                continue
                            }
                            if var remaining = selection.remainingPendingEdit {
                                remaining.state = .pending
                                remaining.workspacePath = remaining.workspacePath ?? canonicalRoot
                                msg.proposedEdits[idx] = remaining
                                partialRemainingFiles += 1
                            } else {
                                var appliedEdit = selection.resolvedEdit
                                appliedEdit.state = .applied
                                appliedEdit.checkpointID = latestCP.id
                                msg.proposedEdits[idx] = appliedEdit
                            }
                        }
                    }
                    if partialRemainingFiles > 0 {
                        statusNotice = preferences.tr(
                            "Đã áp dụng các hunk đã chọn kèm Checkpoint — các hunk chưa chọn vẫn giữ trạng thái chờ duyệt.",
                            "Applied selected hunks with Checkpoint — unapplied hunks remain pending review."
                        )
                    }
                } else {
                    let fileLabel = editsToApply.map(\.relativePath).joined(separator: ", ")
                    statusNotice = preferences.tr(
                        "Đã áp dụng vào \(fileLabel) kèm Checkpoint hoàn tác.",
                        "Applied changes to \(fileLabel) with rollback Checkpoint."
                    )
                }
            }
        }
    }

    // MARK: - 10. Smart Apply, Code Snippet Runner & Markdown Export

    private func handleSmartApplyCode(language: String, code: String) {
        guard !BiometricVaultService.shared.isLocked else { return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let tab = workspace.activeTab {
            guard !tab.isReadOnlyLargeFile else {
                statusNotice = preferences.tr(
                    "Từ chối Smart Apply: tệp \(tab.title) quá lớn và đang ở chế độ chỉ đọc.",
                    "Refused Smart Apply: \(tab.title) is open in read-only large-file mode."
                )
                return
            }

            guard let activeRel = workspace.relativePathIfInsideRoot(tab.fileURL) else {
                statusNotice = preferences.tr(
                    "Smart Apply chỉ hỗ trợ tệp nằm bên trong thư mục dự án hiện tại.",
                    "Smart Apply only supports files inside the active workspace."
                )
                return
            }

            guard !WorkspaceManager.hasSymlinkInRelativeChain(activeRel, under: workspace.rootURL) else {
                statusNotice = preferences.tr(
                    "Từ chối Smart Apply qua liên kết tượng trưng (symlink): \(activeRel).",
                    "Refused Smart Apply through symbolic link path (\(activeRel))."
                )
                return
            }

            let canonicalTarget = WorkspaceManager.canonicalPath(tab.fileURL)
            guard !AgentContextSecretGuard.isSensitivePath(activeRel),
                  !AgentContextSecretGuard.isSensitivePath(canonicalTarget) else {
                statusNotice = preferences.tr(
                    "Từ chối áp dụng tự động vào file nhạy cảm (\(activeRel)).",
                    "Refused Smart Apply on protected sensitive file (\(activeRel))."
                )
                return
            }

            if tab.content == code {
                statusNotice = preferences.tr(
                    "Nội dung đoạn mã đã giống file đang mở (\(activeRel)).",
                    "Code snippet already matches the active file (\(activeRel))."
                )
                return
            }

            var proposed = AgentProposedEdit(
                relativePath: activeRel,
                oldContent: tab.content,
                newContent: code
            )
            proposed.workspacePath = WorkspaceManager.canonicalPath(workspace.rootURL)
            activeSheet = .hunkDiff(messageID: UUID(), edits: [proposed])
            return
        }

        if isBusy {
            statusNotice = preferences.tr(
                "Đang có phiên AI chạy — mở file mục tiêu hoặc chờ xong để Smart Apply.",
                "An AI turn is currently running — open a target file or wait to Smart Apply."
            )
            return
        }

        let cleanLang = language.trimmingCharacters(in: .whitespacesAndNewlines)
        let langTag = cleanLang.isEmpty ? "" : cleanLang
        let prompt = preferences.tr(
            "Hãy áp dụng an toàn đoạn mã dưới đây vào đúng file phù hợp trong dự án (dùng công cụ sửa file có Checkpoint):\n\n```\(langTag)\n\(code)\n```",
            "Safely apply the following code snippet to the appropriate file in this workspace using checkpointed file edits:\n\n```\(langTag)\n\(code)\n```"
        )
        aiService.activeChatMode = .agent
        executePrompt(prompt, mode: .agent, images: [])
    }

    private func resolvedCodeLanguage(from fenceLanguage: String, code: String) -> CodeLanguage? {
        let key = fenceLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "js", "javascript", "mjs", "cjs", "node":
            return .javascript
        case "ts", "typescript":
            return .typescript
        case "sql", "sqlite", "sqlite3":
            return .sql
        case "py", "python", "python3":
            return .python
        case "c":
            return .c
        case "cpp", "c++", "cc", "cxx", "hpp":
            return .cpp
        case "swift":
            return .swift
        case "rs", "rust":
            return .rust
        case "go", "golang":
            return .go
        case "rb", "ruby":
            return .ruby
        case "php":
            return .php
        case "lua":
            return .lua
        case "java":
            return .java
        case "kt", "kotlin":
            return .kotlin
        case "cs", "csharp", "c#":
            return .csharp
        case "sh", "bash", "zsh", "shell":
            return .shell
        case "dart":
            return .dart
        case "perl", "pl":
            return .perl
        case "r":
            return .r
        default:
            return CodeLanguage.sniffContentLanguage(code)
        }
    }

    private func handleRunCodeSnippet(language: String, code: String) {
        guard !BiometricVaultService.shared.isLocked else { return }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !isRunningCodeSnippet else {
            statusNotice = preferences.tr(
                "Đang chạy một đoạn mã khác — vui lòng đợi giây lát.",
                "Another code snippet is already running — please wait."
            )
            return
        }

        let lowerLang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowerLang == "sql" || lowerLang == "sqlite" || lowerLang == "sqlite3" {
            isRunningCodeSnippet = true
            statusNotice = preferences.tr("Đang chạy SQLite (:memory:)…", "Running SQLite (:memory:)…")
            Task {
                defer { isRunningCodeSnippet = false }
                let result = await Task.detached(priority: .userInitiated) {
                    SQLiteRunnerCore.execute(sql: code, databasePath: ":memory:")
                }.value
                let cleanOut = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                let previewLine = cleanOut.components(separatedBy: .newlines).first ?? cleanOut
                guard !BiometricVaultService.shared.isLocked else { return }
                statusNotice = "SQLite: \(String(previewLine.prefix(120)))"
                activeAlert = .notice(
                    title: result.failed
                        ? preferences.tr("SQLite lỗi", "SQLite Error")
                        : preferences.tr("Kết quả SQLite (:memory:)", "SQLite Result (:memory:)"),
                    message: String(cleanOut.prefix(2400))
                )
            }
            return
        }

        guard let resolvedLang = resolvedCodeLanguage(from: language, code: code),
              resolvedLang != .html,
              resolvedLang != .css,
              resolvedLang != .scss,
              resolvedLang != .json,
              resolvedLang != .json5,
              resolvedLang != .yaml,
              resolvedLang != .toml,
              resolvedLang != .xml,
              resolvedLang != .markdown,
              resolvedLang != .plainText else {
            if lowerLang == "html" || lowerLang == "css" || lowerLang == "scss" {
                statusNotice = preferences.tr(
                    "Dùng Chèn hoặc Smart Apply rồi mở Live Preview để xem trực tiếp HTML/CSS.",
                    "Use Insert or Smart Apply, then open Live Preview to render HTML/CSS."
                )
            } else {
                statusNotice = preferences.tr(
                    "Ngôn ngữ này không chạy trực tiếp dạng snippet — hãy dùng Chèn hoặc Áp dụng vào file.",
                    "This language isn't directly runnable as a snippet — use Insert or Smart Apply instead."
                )
            }
            return
        }

        isRunningCodeSnippet = true
        statusNotice = preferences.tr(
            "Đang chạy đoạn mã \(resolvedLang.shortBadgeName)…",
            "Running \(resolvedLang.shortBadgeName) snippet…"
        )

        let rootSnapshot = workspace.rootURL
        Task {
            defer { isRunningCodeSnippet = false }
            let result = await runner.executeCodeSnapshot(
                code: code,
                language: resolvedLang,
                fileName: "snippet.\(resolvedLang.defaultExtension)",
                stdin: "",
                sshService: sshService,
                projectRoot: rootSnapshot,
                entryPath: nil,
                bypassCache: true
            )
            let cleanOut = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayOutput = cleanOut.isEmpty
                ? preferences.tr("(Không có đầu ra)", "(No output)")
                : cleanOut
            let firstLine = displayOutput.components(separatedBy: .newlines).first ?? displayOutput
            guard !BiometricVaultService.shared.isLocked else { return }
            statusNotice = "\(resolvedLang.shortBadgeName) (\(result.durationMs)ms): \(String(firstLine.prefix(110)))"
            activeAlert = .notice(
                title: "\(resolvedLang.shortBadgeName) · \(result.backend) (\(result.durationMs)ms)",
                message: String(displayOutput.prefix(2400))
            )
        }
    }

    private func exportSessionToMarkdown(sessionID: UUID) {
        guard let exported = aiService.exportSessionMarkdown(sessionID: sessionID) else {
            statusNotice = preferences.tr(
                "Không tìm thấy nội dung đoạn chat để xuất Markdown.",
                "No chat content found to export as Markdown."
            )
            return
        }

        guard !workspace.isApplyingAgentCheckpoint else {
            UIPasteboard.general.string = exported.markdown
            statusNotice = preferences.tr(
                "Đã sao chép Markdown vào bộ nhớ tạm (workspace đang áp dụng Checkpoint).",
                "Copied Markdown to clipboard (workspace is currently applying a Checkpoint)."
            )
            return
        }

        do {
            let safeTarget = try uniqueSafeExportTarget(filename: exported.filename, in: workspace.rootURL)
            try TextFileTransaction.write(exported.markdown, to: safeTarget.url)
            workspace.reloadTree()
            UIPasteboard.general.string = exported.markdown
            statusNotice = preferences.tr(
                "Đã xuất \(safeTarget.relativePath) và sao chép Markdown vào bộ nhớ tạm.",
                "Exported \(safeTarget.relativePath) and copied Markdown to clipboard."
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                presentMarkdownShareSheet(fileURL: safeTarget.url)
            }
        } catch {
            UIPasteboard.general.string = exported.markdown
            statusNotice = preferences.tr(
                "Đã sao chép Markdown vào bộ nhớ tạm (không ghi được file: \(error.localizedDescription)).",
                "Copied Markdown to clipboard (could not write file: \(error.localizedDescription))."
            )
        }
    }

    private func sanitizedExportFilename(_ raw: String) -> String {
        let leaf = (raw.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        let filteredScalars = leaf.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v >= 0x20 && v != 0x7F && scalar != "/" && scalar != "\\" && scalar != ":"
        }
        var cleaned = String(String.UnicodeScalarView(filteredScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            cleaned = "chat-export.md"
        }
        if (cleaned as NSString).pathExtension.isEmpty {
            cleaned += ".md"
        }
        return cleaned
    }

    private func uniqueSafeExportTarget(filename: String, in root: URL) throws -> (url: URL, relativePath: String) {
        let fm = FileManager.default
        let safeFile = sanitizedExportFilename(filename)
        let exportsDirRel = "exports"
        guard !WorkspaceManager.hasSymlinkInRelativeChain(exportsDirRel, under: root) else {
            throw ProjectAgentFailure.invalidPath(exportsDirRel)
        }
        let exportsDirURL = try ProjectFileAccess.target(exportsDirRel, root: root)
        if let attrs = try? fm.attributesOfItem(atPath: exportsDirURL.path),
           (attrs[.type] as? FileAttributeType) != .typeDirectory {
            throw ProjectAgentFailure.invalidPath(exportsDirRel)
        }

        let baseName = (safeFile as NSString).deletingPathExtension
        let ext = (safeFile as NSString).pathExtension.isEmpty ? "md" : (safeFile as NSString).pathExtension
        var candidates: [String] = ["\(exportsDirRel)/\(safeFile)"]
        for suffix in 2...999 {
            candidates.append("\(exportsDirRel)/\(baseName)-\(suffix).\(ext)")
        }
        candidates.append("\(exportsDirRel)/\(baseName)-\(Int(Date().timeIntervalSince1970)).\(ext)")

        for candidateRel in candidates {
            guard WorkspaceManager.isSafeRelativeSyncPath(candidateRel),
                  !WorkspaceManager.hasSymlinkInRelativeChain(candidateRel, under: root),
                  !AgentContextSecretGuard.isSensitivePath(candidateRel) else {
                continue
            }
            let candidateURL = try ProjectFileAccess.target(candidateRel, root: root)
            let alreadyExists = fm.fileExists(atPath: candidateURL.path)
                || (try? fm.attributesOfItem(atPath: candidateURL.path)) != nil
            if !alreadyExists {
                return (url: candidateURL, relativePath: candidateRel)
            }
        }
        throw ProjectAgentFailure.invalidPath("\(exportsDirRel)/\(safeFile)")
    }

    private func presentMarkdownShareSheet(fileURL: URL, attempt: Int = 0) {
        guard !BiometricVaultService.shared.isLocked else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let rootVC = activeScene?.windows.first(where: \.isKeyWindow)?.rootViewController
            ?? activeScene?.windows.first?.rootViewController else {
            return
        }
        var topVC = rootVC
        while let presented = topVC.presentedViewController, !presented.isBeingDismissed {
            topVC = presented
        }
        if topVC.presentedViewController != nil || topVC.isBeingDismissed || topVC.isBeingPresented {
            guard attempt < 3 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard !BiometricVaultService.shared.isLocked else { return }
                presentMarkdownShareSheet(fileURL: fileURL, attempt: attempt + 1)
            }
            return
        }
        guard !BiometricVaultService.shared.isLocked else { return }
        let activityVC = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = topVC.view
            popover.sourceRect = CGRect(
                x: topVC.view.bounds.midX,
                y: topVC.view.bounds.midY,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = []
        }
        topVC.present(activityVC, animated: true)
    }

    private enum LiveFileSnapshotState {
        case content(String)
        case missing
        case unreadableOrUnsafe
    }

    private func safeLiveFileSnapshot(for relPath: String, expectedRoot: URL) -> LiveFileSnapshotState {
        let canonRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        guard canonRoot == WorkspaceManager.canonicalPath(expectedRoot) else { return .unreadableOrUnsafe }
        let clean = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !clean.isEmpty,
              WorkspaceManager.isSafeRelativeSyncPath(relPath),
              WorkspaceManager.isSafeRelativeSyncPath(clean),
              !WorkspaceManager.hasSymlinkInRelativeChain(clean, under: workspace.rootURL),
              !AgentContextSecretGuard.isSensitivePath(relPath),
              !AgentContextSecretGuard.isSensitivePath(clean) else {
            return .unreadableOrUnsafe
        }
        let url = workspace.rootURL.appendingPathComponent(clean)
        let canonTarget = WorkspaceManager.canonicalPath(url)
        let rootPrefix = canonRoot.hasSuffix("/") ? canonRoot : (canonRoot + "/")
        guard canonTarget.hasPrefix(rootPrefix) else { return .unreadableOrUnsafe }
        let canonicalRel = String(canonTarget.dropFirst(rootPrefix.count))
        guard !canonicalRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(canonicalRel),
              !AgentContextSecretGuard.isSensitivePath(canonTarget) else {
            return .unreadableOrUnsafe
        }
        if let tab = workspace.openTabs.first(where: {
            $0.fileURL.standardizedFileURL == url.standardizedFileURL
                || WorkspaceManager.canonicalPath($0.fileURL) == canonTarget
        }) {
            return tab.isReadOnlyLargeFile ? .unreadableOrUnsafe : .content(tab.content)
        }
        var st = Darwin.stat()
        if Darwin.lstat(url.path, &st) != 0 {
            return errno == ENOENT ? .missing : .unreadableOrUnsafe
        }
        guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            return .unreadableOrUnsafe
        }
        guard let diskText = TextFileTransaction.readSnapshot(at: url, maxBytes: 2 * 1024 * 1024) else {
            return .unreadableOrUnsafe
        }
        return .content(diskText)
    }

    private func checkpointAffectedPaths(for checkpointIDs: [UUID], root: URL) -> Set<String> {
        let checkpointsDir = WorkspaceManager.metaDirectory(for: root)
            .appendingPathComponent("agent", isDirectory: true)
            .appendingPathComponent("checkpoints", isDirectory: true)
        let decoder = JSONDecoder()
        var paths = Set<String>()
        for cpID in checkpointIDs {
            let fileURL = checkpointsDir.appendingPathComponent(cpID.uuidString + ".json")
            guard let data = try? Data(contentsOf: fileURL),
                  let cp = try? decoder.decode(ProjectCheckpoint.self, from: data) else {
                continue
            }
            for change in cp.changes {
                let normalized = change.path
                    .replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                if !normalized.isEmpty {
                    paths.insert(normalized)
                }
            }
        }
        return paths
    }

    private func reconcilePendingEditsAfterCheckpointRestore(
        restoredCheckpointIDs: [UUID],
        root: URL
    ) {
        let canonicalRoot = WorkspaceManager.canonicalPath(root)
        guard !restoredCheckpointIDs.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == canonicalRoot else { return }
        let restoredIDSet = Set(restoredCheckpointIDs)
        let restoredPaths = checkpointAffectedPaths(for: restoredCheckpointIDs, root: root)

        let candidateMessageIDs = aiService.messages.compactMap { msg -> UUID? in
            let referencesRestoredCP =
                (msg.messageCheckpointID.map { restoredIDSet.contains($0) } ?? false)
                || msg.messageCheckpointIDs.contains(where: { restoredIDSet.contains($0) })
                || msg.proposedEdits.contains(where: { edit in
                    edit.checkpointID.map { restoredIDSet.contains($0) } ?? false
                })
            let hasMatchingPending = msg.proposedEdits.contains { edit in
                guard edit.state == .pending,
                      (edit.workspacePath == nil || edit.workspacePath == canonicalRoot) else {
                    return false
                }
                if restoredPaths.isEmpty {
                    return referencesRestoredCP
                }
                let normalized = edit.relativePath
                    .replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                return restoredPaths.contains(normalized)
            }
            return (referencesRestoredCP || hasMatchingPending) ? msg.id : nil
        }

        var snapshotCache: [String: LiveFileSnapshotState] = [:]
        for targetMsgID in candidateMessageIDs {
            aiService.mutateMessage(targetMsgID) { msg in
                let messageReferencedRestoredCP =
                    (msg.messageCheckpointID.map { restoredIDSet.contains($0) } ?? false)
                    || msg.messageCheckpointIDs.contains(where: { restoredIDSet.contains($0) })
                    || msg.proposedEdits.contains(where: { edit in
                        edit.checkpointID.map { restoredIDSet.contains($0) } ?? false
                    })

                msg.messageCheckpointIDs.removeAll { restoredIDSet.contains($0) }
                if let singleCP = msg.messageCheckpointID, restoredIDSet.contains(singleCP) {
                    msg.messageCheckpointID = msg.messageCheckpointIDs.last
                }

                for idx in msg.proposedEdits.indices {
                    if let cpID = msg.proposedEdits[idx].checkpointID, restoredIDSet.contains(cpID) {
                        msg.proposedEdits[idx].checkpointID = nil
                        if msg.proposedEdits[idx].state == .applied {
                            msg.proposedEdits[idx].state = .pending
                        }
                    }

                    let edit = msg.proposedEdits[idx]
                    guard edit.state == .pending,
                          (edit.workspacePath == nil || edit.workspacePath == canonicalRoot) else {
                        continue
                    }

                    let normalizedPath = edit.relativePath
                        .replacingOccurrences(of: "\\", with: "/")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                    let targetsRestoredFile = restoredPaths.contains(normalizedPath)
                        || (restoredPaths.isEmpty && messageReferencedRestoredCP)
                    guard targetsRestoredFile else { continue }

                    let snapshot: LiveFileSnapshotState
                    if let cached = snapshotCache[normalizedPath] {
                        snapshot = cached
                    } else {
                        let live = safeLiveFileSnapshot(for: edit.relativePath, expectedRoot: root)
                        snapshotCache[normalizedPath] = live
                        snapshot = live
                    }

                    switch snapshot {
                    case .unreadableOrUnsafe:
                        msg.proposedEdits[idx].state = .rejected
                        msg.proposedEdits[idx].checkpointID = nil
                    case .missing:
                        if edit.previousContent != nil {
                            var refreshed = AgentProposedEdit(
                                relativePath: edit.relativePath,
                                oldContent: nil,
                                newContent: edit.newContent,
                                checkpointID: nil
                            )
                            refreshed.workspacePath = edit.workspacePath ?? canonicalRoot
                            msg.proposedEdits[idx] = refreshed
                        }
                    case .content(let liveContent):
                        if edit.previousContent == liveContent {
                            continue
                        } else if liveContent == edit.newContent {
                            msg.proposedEdits[idx].state = .rejected
                            msg.proposedEdits[idx].checkpointID = nil
                        } else {
                            var refreshed = AgentProposedEdit(
                                relativePath: edit.relativePath,
                                oldContent: liveContent,
                                newContent: edit.newContent,
                                checkpointID: nil
                            )
                            refreshed.workspacePath = edit.workspacePath ?? canonicalRoot
                            msg.proposedEdits[idx] = refreshed
                        }
                    }
                }
            }
        }
    }

    private func undoAppliedEdit(messageID: UUID, edit: AgentProposedEdit) {
        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
        if let cpID = edit.checkpointID {
            let originRoot = workspace.rootURL
            Task {
                projectAgent.errorMessage = nil
                await projectAgent.restore(cpID, workspace: workspace, ai: aiService)
                let stillApplied = projectAgent.checkpoints.first(where: { $0.id == cpID })?.state == .applied
                if projectAgent.errorMessage == nil && !stillApplied {
                    let affectedMessageIDs = aiService.messages
                        .filter { msg in
                            msg.id == messageID
                                || msg.proposedEdits.contains(where: { $0.checkpointID == cpID })
                                || msg.messageCheckpointID == cpID
                                || msg.messageCheckpointIDs.contains(cpID)
                        }
                        .map(\.id)
                    for targetMsgID in affectedMessageIDs {
                        aiService.mutateMessage(targetMsgID) { msg in
                            for idx in msg.proposedEdits.indices {
                                if msg.proposedEdits[idx].checkpointID == cpID
                                    || (targetMsgID == messageID && msg.proposedEdits[idx].id == edit.id) {
                                    msg.proposedEdits[idx].state = .pending
                                    msg.proposedEdits[idx].checkpointID = nil
                                }
                            }
                            msg.messageCheckpointIDs.removeAll { $0 == cpID }
                            if msg.messageCheckpointID == cpID {
                                msg.messageCheckpointID = msg.messageCheckpointIDs.last
                            }
                        }
                    }
                    reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: [cpID], root: originRoot)
                } else if let err = projectAgent.errorMessage, !err.isEmpty {
                    statusNotice = err
                }
            }
        } else {
            aiService.revertAppliedEdit(
                messageID: messageID,
                editID: edit.id,
                restoreHandler: { targetEdit in
                    workspace.applyProposedAgentEdit(targetEdit, reverting: true)
                }
            )
        }
    }

    private func promptTimeTravel(to msg: AIChatMessage) {
        let originRoot = workspace.rootURL
        let originSessionID = aiService.activeSessionID
        Task { @MainActor in
            await projectAgent.activate(originRoot)
            guard workspace.rootURL == originRoot,
                  aiService.activeSessionID == originSessionID else {
                return
            }
            var targetCheckpointIDs = Set<UUID>()
            if let targetIdx = aiService.messages.firstIndex(where: { $0.id == msg.id }) {
                let trailing = aiService.messages[(targetIdx + 1)...]
                for laterMsg in trailing {
                    targetCheckpointIDs.formUnion(laterMsg.messageCheckpointIDs)
                    if let cpID = laterMsg.messageCheckpointID {
                        targetCheckpointIDs.insert(cpID)
                    }
                    for edit in laterMsg.proposedEdits where edit.state == .applied {
                        if let cpID = edit.checkpointID {
                            targetCheckpointIDs.insert(cpID)
                        }
                    }
                }
            }
            let checkpointsToRestore: [UUID] = projectAgent.checkpoints
                .filter { $0.state == .applied && targetCheckpointIDs.contains($0.id) }
                .map(\.id)

            let preview = String(msg.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
            activeAlert = .confirmTimeTravel(
                messageID: msg.id,
                checkpointIDs: checkpointsToRestore,
                preview: preview.isEmpty ? "…" : preview,
                originSessionID: originSessionID
            )
        }
    }

    private func performTimeTravel(
        toMessageID messageID: UUID,
        checkpointIDs: [UUID],
        originSessionID: UUID?
    ) {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard aiService.activeSessionID == originSessionID else { return }
        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else {
            statusNotice = preferences.tr(
                "Đang có thao tác checkpoint khác — vui lòng đợi xong rồi thử lại.",
                "Another checkpoint operation is in progress — please try again shortly."
            )
            return
        }
        stopActiveGeneration()
        onDeviceAgent.activePlan = nil
        let originRoot = workspace.rootURL
        let originCanon = WorkspaceManager.canonicalPath(originRoot)
        Task {
            guard !BiometricVaultService.shared.isLocked,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon,
                  aiService.activeSessionID == originSessionID else {
                return
            }
            var restoredIDs: [UUID] = []
            for cpID in checkpointIDs {
                guard !BiometricVaultService.shared.isLocked,
                      WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon else {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    return
                }
                projectAgent.errorMessage = nil
                await projectAgent.restore(cpID, workspace: workspace, ai: aiService)
                if let err = projectAgent.errorMessage, !err.isEmpty {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    guard !BiometricVaultService.shared.isLocked else { return }
                    queueOrPresentNoticeAlert(
                        title: preferences.tr("Không thể khôi phục Checkpoint", "Checkpoint Restore Failed"),
                        message: preferences.tr(
                            "Đã dừng Time-Travel để bảo vệ lịch sử hội thoại và dữ liệu:\n\(err)",
                            "Time-Travel aborted to protect chat history and files:\n\(err)"
                        )
                    )
                    if aiService.activeSessionID == originSessionID {
                        statusNotice = err
                    }
                    return
                }
                if projectAgent.checkpoints.first(where: { $0.id == cpID })?.state == .applied {
                    if !restoredIDs.isEmpty {
                        reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                    }
                    guard !BiometricVaultService.shared.isLocked else { return }
                    let msg = preferences.tr(
                        "Không thể khôi phục một checkpoint (chưa lưu được tab hoặc dự án đang bận). Đã hủy Time-Travel để giữ nguyên lịch sử.",
                        "Could not restore a checkpoint (unsaved tab or project busy). Time-Travel aborted to preserve chat history."
                    )
                    queueOrPresentNoticeAlert(
                        title: preferences.tr("Không thể khôi phục Checkpoint", "Checkpoint Restore Failed"),
                        message: msg
                    )
                    if aiService.activeSessionID == originSessionID {
                        statusNotice = msg
                    }
                    return
                }
                restoredIDs.append(cpID)
            }
            guard !BiometricVaultService.shared.isLocked,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == originCanon else {
                if !restoredIDs.isEmpty {
                    reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
                }
                return
            }
            if let targetSessionID = originSessionID {
                aiService.truncateMessages(toIncluding: messageID, inSession: targetSessionID)
            } else if aiService.activeSessionID == nil {
                aiService.truncateMessages(toIncluding: messageID)
            }
            if !restoredIDs.isEmpty {
                reconcilePendingEditsAfterCheckpointRestore(restoredCheckpointIDs: restoredIDs, root: originRoot)
            }
            if aiService.activeSessionID == originSessionID {
                refreshContextBudget()
                statusNotice = preferences.tr(
                    "Đã quay lại mốc hội thoại đã chọn.",
                    "Restored conversation to the selected checkpoint."
                )
            }
        }
    }

    private func forkThread(from msg: AIChatMessage) {
        stopActiveGeneration()
        if aiService.forkSession(fromMessageID: msg.id) != nil {
            onDeviceAgent.activePlan = nil
            refreshContextBudget()
            statusNotice = preferences.tr(
                "Đã rẽ nhánh sang phiên chat mới từ mốc này.",
                "Forked into a new chat thread from this message."
            )
        }
    }

    private func isActiveProfileBusinessIsolated() -> Bool {
        guard let active = aiService.activeProfile else { return false }
        if aiService.isProfileBusinessIsolated(active) { return true }
        if active.format == .codexAccount {
            let selectedID = active.codexWorkspaceID ?? codexAccount.workspaceCatalog?.selectedWorkspaceId
            let selectedWS = codexAccount.workspaceCatalog?.workspaces.first(where: { $0.id == selectedID })
            let classification = codexWorkspaceClassification(
                workspace: selectedWS,
                planType: codexAccount.status?.account?.planType
            )
            return classification == .business || classification == .edu
        }
        return false
    }

    private func triggerCrossModelReview(for edits: [AgentProposedEdit]) {
        guard !edits.isEmpty, !isReviewingAlternateModel else { return }

        if isActiveProfileBusinessIsolated(), let active = aiService.activeProfile {
            activeAlert = .notice(
                title: preferences.tr("Bị chặn bởi Cách ly Business/Edu", "Blocked by Business/Edu Isolation"),
                message: preferences.tr(
                    "Bạn đang dùng Workspace Business/Edu (\(active.localWorkspaceName ?? active.name)). Để bảo mật dữ liệu tổ chức, chế độ cách ly chặn gửi diff sang model/nhà cung cấp bên ngoài.",
                    "You are currently on a Business/Edu-isolated workspace (\(active.localWorkspaceName ?? active.name)). To protect organization data, workspace isolation blocks sending diffs to external models."
                )
            )
            return
        }

        let diffSummary = edits.map { edit in
            let preview = edit.diffPreviewLines.prefix(120).joined(separator: "\n")
            return "=== \(edit.relativePath) (+\(edit.addedCount) -\(edit.removedCount)) ===\n\(preview)"
        }.joined(separator: "\n\n")

        let treeSnapshot = cachedWorkspaceTree.isEmpty ? workspace.workspaceSummaryTree() : cachedWorkspaceTree
        let originSessionID = aiService.activeSessionID
        let originRoot = workspace.rootURL
        let requestNotice = preferences.tr(
            "Đang gửi diff để model độc lập kiểm duyệt…",
            "Requesting independent cross-model code review…"
        )
        isReviewingAlternateModel = true
        statusNotice = requestNotice

        Task {
            defer { isReviewingAlternateModel = false }
            let result = await aiService.reviewChangesWithAlternateModel(
                diffSummary: diffSummary,
                workspaceTree: treeSnapshot
            )
            guard aiService.activeSessionID == originSessionID,
                  workspace.rootURL == originRoot else {
                if statusNotice == requestNotice {
                    statusNotice = nil
                }
                return
            }
            switch result {
            case .success(let outcome):
                let header = outcome.usedAlternateModel
                    ? preferences.tr(
                        "**Kiểm duyệt độc lập (\(outcome.modelLabel)):**",
                        "**Independent Cross-Model Review (\(outcome.modelLabel)):**"
                    )
                    : preferences.tr(
                        "**Kiểm duyệt mã nguồn (\(outcome.modelLabel)):**\n_(Chỉ có 1 nhà cung cấp khả dụng — thêm provider khác trong Cấu hình AI để kiểm duyệt chéo độc lập.)_",
                        "**Code Review (\(outcome.modelLabel)):**\n_(Only one eligible provider configured — add another provider in AI Settings for independent cross-model review.)_"
                    )
                var reviewMsg = AIChatMessage(
                    role: .assistant,
                    text: "\(header)\n\n\(outcome.reviewText)",
                    modelLabel: outcome.modelLabel,
                    modeRaw: AgentChatMode.ask.rawValue
                )
                reviewMsg.providerLabel = preferences.tr("Code Reviewer", "Code Reviewer")
                reviewMsg.workspacePath = WorkspaceManager.canonicalPath(originRoot)
                aiService.appendMessage(reviewMsg)
                statusNotice = nil

            case .failure(let err):
                statusNotice = preferences.tr("Review thất bại: ", "Cross-model review failed: ") + err.localizedDescription
            }
        }
    }
}
