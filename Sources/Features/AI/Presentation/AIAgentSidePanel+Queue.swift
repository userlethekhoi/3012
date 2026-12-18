import Darwin
import Foundation
import SwiftUI
import UIKit

extension AIAgentSidePanel {
    // MARK: - 5. Slim 30pt Pending Diff Micro-Bar, Queue Bar & Status Banners

    func pendingDiffMicroBar(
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

    func promptQueueBar(theme: StudioAIChatTheme) -> some View {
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
    func statusBannersSection(theme: StudioAIChatTheme) -> some View {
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
}
