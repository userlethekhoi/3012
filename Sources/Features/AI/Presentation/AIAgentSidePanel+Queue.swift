import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - Changes, queued prompts and notices

    func pendingDiffMicroBar(
        messageID: UUID,
        edits: [AgentProposedEdit],
        theme: StudioAIChatTheme
    ) -> some View {
        let totalAdded = edits.reduce(0) { $0 + $1.addedCount }
        let totalRemoved = edits.reduce(0) { $0 + $1.removedCount }
        let isApplyingEdits = projectAgent.isApplying || workspace.isApplyingAgentCheckpoint

        return HStack(spacing: 4) {
            Button {
                guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                let livePending = livePendingEdits(matching: edits, in: messageID)
                guard !livePending.isEmpty else { return }
                activeSheet = .hunkDiff(messageID: messageID, edits: livePending)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Label(preferences.tr("\(edits.count) tệp", "Files: {0}", values: ["\(edits.count)"]), systemImage: "doc.on.doc")
                        .font(.subheadline.weight(.medium)).foregroundColor(theme.textPrimary)
                    HStack(spacing: 6) {
                        Text("+\(totalAdded)").foregroundColor(theme.positive)
                        Text("−\(totalRemoved)").foregroundColor(theme.destructive)
                    }
                    .font(.caption.monospacedDigit())
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .accessibilityHint(L10n.tr("Thay đổi", "Diff"))

            Button {
                appInteractions.lightHaptic()
                applyEditsSafely(edits, messageID: messageID)
            } label: {
                Text(preferences.tr("Áp dụng", "Apply"))
                    .font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .foregroundColor(theme.canvas)
                    .background(theme.textPrimary, in: RoundedRectangle(cornerRadius: 12))
            }

            Button {
                guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                aiService.rejectAllEdits(in: messageID)
            } label: {
                Image(systemName: "xmark").font(.body)
                    .frame(width: 44, height: 44).foregroundColor(theme.textSecondary)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(preferences.tr("Từ chối tất cả thay đổi", "Reject All Changes"))
        }
        .buttonStyle(.plain)
        .disabled(isApplyingEdits)
        .padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 6)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12).padding(.top, 4)
    }

    func promptQueueBar(theme: StudioAIChatTheme) -> some View {
        let title = preferences.tr("Hàng đợi (\(aiService.queuedPrompts.count))", "Queued ({0})", values: ["\(aiService.queuedPrompts.count)"])
        return HStack(spacing: 8) {
            QueueActions(title: title, theme: theme) {
                aiService.clearPromptQueue()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(aiService.queuedPrompts) { queued in
                        HStack(spacing: 4) {
                            Image(systemName: queued.mode.symbol).font(.caption)
                            Text(queued.text).lineLimit(1).font(.callout)
                                .frame(maxWidth: 180, alignment: .leading)
                            Button {
                                aiService.removeQueuedPrompt(id: queued.id)
                            } label: {
                                Image(systemName: "xmark.circle").font(.body)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel(L10n.tr("Bỏ khỏi hàng đợi", "Remove from queue", zh: "从队列移除", ja: "キューから削除", ko: "대기열에서 제거", ru: "Удалить из очереди", es: "Quitar de la cola"))
                            .accessibilityValue(queued.text)
                        }.foregroundColor(theme.textSecondary)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    func statusBannersSection(theme: StudioAIChatTheme) -> some View {
        if onDeviceAgent.canContinueFromCheckpoint, let checkpoint = onDeviceAgent.lastRunCheckpoint {
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(theme.accent)
                Text(preferences.tr(
                    "Đã dừng sau \(checkpoint.turnsCompleted) lượt (\(checkpoint.toolCallsCompleted) công cụ).",
                    "Paused at {0} turns ({1} tools).", values: ["\(checkpoint.turnsCompleted)", "\(checkpoint.toolCallsCompleted)"]))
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

    func quotaFallbackMicroBanner(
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
        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: crossesBoundary ? "lock.shield.fill" : "arrow.triangle.2.circlepath")
                .font(.body).foregroundColor(bannerTint)
            VStack(alignment: .leading, spacing: 4) {
                Text(rec.reason).font(.footnote).foregroundColor(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    appInteractions.lightHaptic()
                    dismissKeyboard()
                    if crossesBoundary {
                        activeAlert = .confirmQuotaFallbackCrossBoundary(rec)
                    } else {
                        stopActiveGeneration()
                        aiService.setActiveProfile(rec.targetProfileID)
                        aiService.dismissQuotaFallbackRecommendation()
                        statusNotice = preferences.tr(
                            "Đã chuyển sang \(safeTargetName).",
                            "Switched to {0}.", values: ["\(safeTargetName)"])
                    }
                } label: {
                    Text(preferences.tr("Đổi sang \(safeTargetName)", "Switch to {0}", values: ["\(safeTargetName)"]))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(theme.textPrimary).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }

            StudioIconChipButton(
                systemImage: "xmark",
                theme: theme,
                size: 44,
                iconSize: 14,
                weight: .bold,
                tint: theme.textSecondary,
                showsBackground: false,
                accessibilityLabel: preferences.tr("Ẩn gợi ý chuyển model", "Dismiss Fallback Suggestion")
            ) {
                aiService.dismissQuotaFallbackRecommendation()
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .padding(.vertical, 6)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }
}

private struct QueueActions: View {
    let title: String
    let theme: StudioAIChatTheme
    let clear: () -> Void
    @State private var confirmClear = false

    var body: some View {
        Button { confirmClear = true } label: {
            HStack(spacing: 6) {
                Text(title).font(.subheadline.weight(.medium))
                Image(systemName: "chevron.down").font(.caption2)
            }
            .foregroundColor(theme.textPrimary)
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .confirmationDialog(title, isPresented: $confirmClear, titleVisibility: .visible) {
            Button(L10n.tr("Xóa hết", "Clear"), role: .destructive, action: clear)
        }
    }
}
