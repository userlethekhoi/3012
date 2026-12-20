import Foundation
import SwiftUI
import UIKit

// MARK: - Isolated AI Quota & Background Observer Subviews

struct ActiveProviderQuotaSummaryRow: View {
    @ObservedObject private var quotaTracker = AIQuotaTrackerService.shared
    let activeProfile: AIProviderProfile?
    let localAccounts: [LocalAIAccountRecord]
    let onTap: () -> Void

    var body: some View {
        let _ = quotaTracker.revision
        let now = Date().timeIntervalSince1970
        let isVI = AppLanguage.current == .vietnamese
        let status = activeProfile.map {
            quotaTracker.status(for: $0, localAccounts: localAccounts)
        }
        let isLive = (status?.primarySummary.isLiveServerMetric ?? false)
            || (status?.weeklySummary.isLiveServerMetric ?? false)

        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.accentColor)
                    .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("Token & Hạn mức (Giờ / Tuần)", "Tokens & Quota (Hourly / Weekly)"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        if isLive {
                            HStack(spacing: 3) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 5, height: 5)
                                Text(L10n.tr("Trực tiếp", "Live"))
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundColor(.green)
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.green.opacity(0.14)))
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    if let status {
                        Text(summaryLine(status: status, now: now, isVietnamese: isVI))
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)

                        if !status.policy.isUnlimitedLocal, let rawFraction = status.primarySummary.usedFraction {
                            let clamped = min(1.0, max(0.0, rawFraction))
                            let tint: Color = clamped >= 0.90 ? .red : (clamped >= 0.70 ? .orange : .green)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.secondary.opacity(0.2))
                                    Capsule()
                                        .fill(tint)
                                        .frame(width: clamped > 0 ? max(4, geo.size.width * CGFloat(clamped)) : 0)
                                }
                            }
                            .frame(height: 3.5)
                        }
                    } else {
                        Text(L10n.tr(
                            "Xem hạn mức giờ / tuần và thống kê token theo từng tài khoản",
                            "View hourly / weekly limits and token usage across accounts"
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary.opacity(0.75))
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func summaryLine(status: AIAccountQuotaStatus, now: TimeInterval, isVietnamese: Bool) -> String {
        let primary = status.primarySummary
        let weekly = status.weeklySummary

        let primaryLabel: String = {
            switch primary.window {
            case .oneHour: return L10n.tr("Giờ", "1h")
            case .fiveHours: return L10n.tr("Phiên 5h", "5h")
            case .oneDay: return L10n.tr("Ngày", "24h")
            case .sevenDays: return L10n.tr("Tuần", "7d")
            }
        }()

        let primaryPart: String = {
            if status.policy.isUnlimitedLocal {
                let tok = AIQuotaAndUsageCore.formatCompactTokens(status.hourlySummary.totalTokens)
                return L10n.tr("Giờ: \(tok) tok (Local)", "1h: {0} tok (Local)", values: ["\(tok)"])
            }
            if status.liveHeaderSnapshot?.primaryUsedPercent != nil,
               status.liveHeaderSnapshot?.primaryLimitRequests == nil,
               let fraction = primary.usedFraction {
                return "\(primaryLabel): \(Int((fraction * 100).rounded()))%"
            }
            if let limit = primary.requestsLimit, limit > 0 {
                return "\(primaryLabel): \(primary.requestsUsed)/\(limit)"
            }
            if let fraction = primary.usedFraction {
                return "\(primaryLabel): \(Int((fraction * 100).rounded()))%"
            }
            return "\(primaryLabel): \(AIQuotaAndUsageCore.formatCompactTokens(primary.totalTokens)) tok"
        }()

        let weeklyPart: String = {
            let label = L10n.tr("Tuần", "Week")
            let tok = AIQuotaAndUsageCore.formatCompactTokens(weekly.totalTokens)
            if weekly.isLiveServerMetric, let fraction = weekly.usedFraction {
                let pct = Int((fraction * 100).rounded())
                if weekly.totalTokens > 0 {
                    return "\(label): \(tok) tok (\(pct)%)"
                }
                return "\(label): \(pct)%"
            }
            return "\(label): \(tok) tok"
        }()

        var parts = [primaryPart, weeklyPart]
        if let countdown = AIQuotaAndUsageCore.formatResetCountdown(
            resetAt: primary.resetAt,
            now: now,
            isVietnamese: isVietnamese
        ) {
            parts.append(L10n.tr("Làm mới: \(countdown)", "Reset: {0}", values: ["\(countdown)"]))
        }
        return parts.joined(separator: " • ")
    }
}

struct BackgroundAIToggleRow: View {
    @ObservedObject private var backgroundCoordinator = AgentBackgroundCoordinator.shared

    var body: some View {
        Toggle(isOn: $backgroundCoordinator.enableBackgroundExecution) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("Chạy ngầm AI khi thoát app", "Run AI in Background When Leaving App"))
                    .font(.system(size: 13.5, weight: .semibold))
                Text(L10n.tr(
                    "Giữ phiên AI / Agent tiếp tục chạy khi chuyển app; tự giải phóng âm thanh nền và gửi thông báo ngay khi hoàn tất.",
                    "Keeps AI / Agent alive while you switch apps; automatically releases background audio and notifies you when done."
                ))
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }
    }
}
