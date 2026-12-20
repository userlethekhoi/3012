import Foundation
import SwiftUI

/// Live token, Context Window, and Hourly / Session / Weekly quota dashboard
/// isolated per AI provider profile and ChatGPT Personal vs Business workspace.
public struct AIQuotaUsageSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @ObservedObject private var aiService: AIAgentService
    @ObservedObject private var localAuth: LocalAIAuthService
    @ObservedObject private var codexAccount: CodexAccountService
    @ObservedObject private var quotaTracker: AIQuotaTrackerService
    @ObservedObject private var cloudAccount: CloudAccountService

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var showClearLedgerAlert: Bool = false

    public init(aiService: AIAgentService) {
        self._aiService = ObservedObject(wrappedValue: aiService)
        self._localAuth = ObservedObject(wrappedValue: aiService.localAuth)
        self._codexAccount = ObservedObject(wrappedValue: aiService.codexAccount)
        self._quotaTracker = ObservedObject(wrappedValue: AIQuotaTrackerService.shared)
        self._cloudAccount = ObservedObject(wrappedValue: CloudAccountService.shared)
    }

    private var isVN: Bool {
        AppLanguage.current == .vietnamese
    }

    private func tr(_ vi: String, _ en: String, values: [String]) -> String {
        L10n.tr(vi, en, values: values)
    }

    private func tr(_ vi: String, _ en: String) -> String {
        L10n.tr(vi, en)
    }

    public var body: some View {
        let _ = quotaTracker.revision
        let theme = StudioAIChatTheme.resolve(for: colorScheme)
        let now = Date().timeIntervalSince1970
        let activeProfile = aiService.activeProfile
        let activeStatus = activeProfile.map {
            quotaTracker.status(for: $0, localAccounts: localAuth.accounts)
        }
        let allStatuses = quotaTracker.allAccountStatuses(
            profiles: aiService.profiles,
            localAccounts: localAuth.accounts
        )
        let contextUsage = aiService.currentContextUsage()

        CompatibleNavigationContainer {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    activeHeroSection(
                        profile: activeProfile,
                        status: activeStatus,
                        contextUsage: contextUsage,
                        now: now,
                        theme: theme
                    )

                    connectedAccountsSection(
                        statuses: allStatuses,
                        activeAccountKey: activeStatus?.accountKey,
                        now: now,
                        theme: theme
                    )

                    transparencyFooterSection(theme: theme)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(theme.canvas.ignoresSafeArea())
            .navigationTitle(tr("Token & Hạn mức", "Tokens & Quotas"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Đóng", "Done")) {
                        dismiss()
                    }
                    .font(.system(size: 14, weight: .semibold))
                }
            }
            .alert(
                tr("Xoá thống kê cục bộ?", "Clear Local Usage Stats?"),
                isPresented: $showClearLedgerAlert
            ) {
                Button(tr("Xoá thống kê", "Clear Stats"), role: .destructive) {
                    appInteractions.lightHaptic()
                    quotaTracker.clearLedger()
                }
                Button(tr("Huỷ", "Cancel"), role: .cancel) {}
            } message: {
                Text(tr(
                    "Thao tác này chỉ đặt lại bộ đếm request/token cục bộ trên máy và không ảnh hưởng đến tài khoản hay hạn mức thực tế từ máy chủ AI.",
                    "This resets only the on-device rolling request/token counters and does not affect your actual provider account or server limits."
                ))
            }
        }
    }

    // MARK: - 1. Active Account & Model Hero Card

    @ViewBuilder
    private func activeHeroSection(
        profile: AIProviderProfile?,
        status: AIAccountQuotaStatus?,
        contextUsage: AgentContextUsage,
        now: TimeInterval,
        theme: StudioAIChatTheme
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let profile, let status {
                let brand = profile.chatBrand ?? profile.displayBrand
                let providerLabel = AIChatBrandingHelper.providerDisplayName(for: profile)
                let modelShort = AIChatBrandingHelper.shortModelName(aiService.modelName, fallback: providerLabel)
                let wsBadge = workspaceClassificationBadge(for: profile)
                let activeCloudQuota: CloudQuotaSnapshot? = isMatchingCloud3012Profile(profile)
                    ? cloudAccount.quota
                    : nil
                let hasLiveMetric = (activeCloudQuota != nil)
                    || status.primarySummary.isLiveServerMetric
                    || status.weeklySummary.isLiveServerMetric

                // Hero Header
                HStack(alignment: .top, spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(theme.elevatedChip)
                            .frame(width: 40, height: 40)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .stroke(theme.border, lineWidth: 0.5)
                            )

                        AIProviderLogo(
                            brand: brand,
                            size: 22,
                            tint: theme.textPrimary
                        )
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(AIChatBrandingHelper.sanitizedName(status.displayName))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(theme.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 4)

                            metricSourceBadge(isLiveServer: hasLiveMetric, theme: theme)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                Text(modelShort)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundColor(theme.textSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(theme.elevatedChip)
                                    .clipShape(Capsule())
                                    .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))

                                if let wsBadge {
                                    workspacePill(
                                        label: wsBadge.label,
                                        icon: wsBadge.icon,
                                        color: wsBadge.color,
                                        theme: theme
                                    )
                                }

                                if let cloudQ = activeCloudQuota {
                                    Text(cloudQ.planName)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(theme.accent)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(theme.accent.opacity(theme.isDark ? 0.14 : 0.10))
                                        .clipShape(Capsule())
                                        .overlay(
                                            Capsule().stroke(theme.accent.opacity(0.28), lineWidth: 0.5)
                                        )

                                    workspacePill(
                                        label: cloudQ.formattedCreditUSD,
                                        icon: "creditcard.fill",
                                        color: theme.positive,
                                        theme: theme
                                    )

                                    if cloudQ.priorityBuild || cloudAccount.hasPriorityBuildAccess {
                                        workspacePill(
                                            label: "Pro Build",
                                            icon: "bolt.fill",
                                            color: .orange,
                                            theme: theme
                                        )
                                    }
                                } else {
                                    let planTitle = AIChatBrandingHelper.sanitizedName(status.policy.planTitle)
                                    if !planTitle.isEmpty {
                                        Text(planTitle)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundColor(theme.accent)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(theme.accent.opacity(theme.isDark ? 0.14 : 0.10))
                                            .clipShape(Capsule())
                                            .overlay(
                                                Capsule().stroke(theme.accent.opacity(0.28), lineWidth: 0.5)
                                            )
                                    }
                                }
                            }
                        }
                    }
                }

                Divider().overlay(theme.border)

                // Row 1: Current Session Context Window
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(tr("Context Window phiên hiện tại", "Current Session Context"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                        Spacer(minLength: 6)
                        let usedStr = AIQuotaAndUsageCore.formatCompactTokens(contextUsage.usedTokens)
                        let winStr = AIQuotaAndUsageCore.formatCompactTokens(contextUsage.windowTokens)
                        Text("~\(usedStr) / \(winStr) (\(contextUsage.percentUsed)%)")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(StudioProgressBar.statusColor(for: contextUsage.clampedRatio))
                    }

                    StudioProgressBar(progress: contextUsage.clampedRatio, theme: theme, height: 4)
                }

                if let cloudQ = activeCloudQuota {
                    cloudHeroQuotaRows(cloudQ, theme: theme)
                } else {
                    // Row 2: Primary Hourly / Session / Daily Quota
                    quotaWindowRow(
                        title: L10n.tr(status.primarySummary.window.localizedLabel(isVietnamese: true), status.primarySummary.window.localizedLabel(isVietnamese: false)),
                        summary: status.primarySummary,
                        liveSnapshot: status.liveHeaderSnapshot,
                        isWeekly: false,
                        isUnlimitedLocal: status.policy.isUnlimitedLocal,
                        now: now,
                        theme: theme
                    )

                    // Explicit 1-Hour Rolling micro-metric when primary window is 5h or 24h
                    if status.primarySummary.window != .oneHour {
                        hourlyRollingMicroRow(
                            hourly: status.hourlySummary,
                            now: now,
                            theme: theme
                        )
                    }

                    // Row 3: Weekly Quota (7d)
                    quotaWindowRow(
                        title: L10n.tr(status.weeklySummary.window.localizedLabel(isVietnamese: true), status.weeklySummary.window.localizedLabel(isVietnamese: false)),
                        summary: status.weeklySummary,
                        liveSnapshot: status.liveHeaderSnapshot,
                        isWeekly: true,
                        isUnlimitedLocal: status.policy.isUnlimitedLocal,
                        now: now,
                        theme: theme
                    )
                }

                if let retrySec = status.liveHeaderSnapshot?.retryAfterSeconds, retrySec > 0 {
                    let retryReset = AIQuotaAndUsageCore.formatResetCountdown(
                        resetAt: (status.liveHeaderSnapshot?.capturedAt ?? now) + retrySec,
                        now: now,
                        isVietnamese: isVN
                    )
                    if let retryReset {
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(theme.warning)
                            Text(tr(
                                "Máy chủ yêu cầu chờ \(retryReset) (Retry-After).",
                                "Server requested waiting {0} (Retry-After).", values: ["\(retryReset)"]))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(theme.warning)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.warning.opacity(theme.isDark ? 0.14 : 0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(theme.warning.opacity(0.32), lineWidth: 0.5)
                        )
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Chưa chọn cấu hình AI", "No Active AI Provider"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                        Text(tr(
                            "Chọn hoặc kết nối nhà cung cấp AI để theo dõi token và hạn mức.",
                            "Select or connect an AI provider to monitor token and quota usage."
                        ))
                        .font(.system(size: 12))
                        .foregroundColor(theme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(14)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    private func quotaWindowRow(
        title: String,
        summary: AIQuotaWindowSummary,
        liveSnapshot: AIRateLimitHeaderSnapshot?,
        isWeekly: Bool,
        isUnlimitedLocal: Bool,
        now: TimeInterval,
        theme: StudioAIChatTheme
    ) -> some View {
        let fraction = summary.usedFraction ?? 0
        let isPercentageOnlyLiveMetric = summary.isLiveServerMetric && (
            isWeekly || (liveSnapshot?.primaryUsedPercent != nil && liveSnapshot?.primaryLimitRequests == nil)
        )
        let metricText: String = {
            if isUnlimitedLocal {
                return tr("Cục bộ • \(summary.requestsUsed) req", "Local • {0} req", values: ["\(summary.requestsUsed)"])
            }
            if isPercentageOnlyLiveMetric {
                let pct = Int((min(1.0, max(0.0, fraction)) * 100.0).rounded())
                return summary.requestsUsed > 0 ? "\(pct)% · \(summary.requestsUsed) req" : "\(pct)%"
            }
            if let limit = summary.requestsLimit, limit > 0 {
                let pct = Int((min(1.0, max(0.0, fraction)) * 100.0).rounded())
                return "\(summary.requestsUsed) / \(limit) req (\(pct)%)"
            }
            if let usedFrac = summary.usedFraction {
                return "\(Int((min(1.0, max(0.0, usedFrac)) * 100.0).rounded()))%"
            }
            return "\(summary.requestsUsed) req"
        }()

        let resetLabel = AIQuotaAndUsageCore.formatResetCountdown(
            resetAt: summary.resetAt,
            now: now,
            isVietnamese: isVN
        )

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(metricText)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(
                        isUnlimitedLocal
                            ? theme.positive
                            : StudioProgressBar.statusColor(for: fraction)
                    )
                    .lineLimit(1)
            }

            StudioProgressBar(
                progress: isUnlimitedLocal ? 0 : fraction,
                theme: theme,
                height: 4,
                overrideColor: isUnlimitedLocal ? theme.positive : nil
            )

            HStack(spacing: 6) {
                let inStr = AIQuotaAndUsageCore.formatCompactTokens(summary.inputTokens)
                let outStr = AIQuotaAndUsageCore.formatCompactTokens(summary.outputTokens)
                let cacheSuffix = summary.cachedInputTokens > 0
                    ? " · Cache \(AIQuotaAndUsageCore.formatCompactTokens(summary.cachedInputTokens))"
                    : ""
                Text(L10n.tr("Vào \(inStr) · Ra \(outStr)\(cacheSuffix)", "In {0} · Out {1}{2}", values: ["\(inStr)", "\(outStr)", "\(cacheSuffix)"]))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let resetLabel {
                    HStack(spacing: 3) {
                        Image(systemName: "clock")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(tr("Đặt lại \(resetLabel)", "Resets {0}", values: ["\(resetLabel)"]))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    }
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)
                }
            }
        }
    }

    private func hourlyRollingMicroRow(
        hourly: AIQuotaWindowSummary,
        now: TimeInterval,
        theme: StudioAIChatTheme
    ) -> some View {
        let inStr = AIQuotaAndUsageCore.formatCompactTokens(hourly.inputTokens)
        let outStr = AIQuotaAndUsageCore.formatCompactTokens(hourly.outputTokens)
        let resetLabel = AIQuotaAndUsageCore.formatResetCountdown(
            resetAt: hourly.resetAt,
            now: now,
            isVietnamese: isVN
        )

        return HStack(spacing: 6) {
            Image(systemName: "clock")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(theme.accent)

            Text(tr("1 giờ gần nhất (1h):", "1-Hour Rolling (1h):"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(theme.textPrimary)

            Text(L10n.tr("\(hourly.requestsUsed) yêu cầu · \(inStr)/\(outStr)", "{0} req · {1}/{2}", values: ["\(hourly.requestsUsed)", "\(inStr)", "\(outStr)"]))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(theme.textSecondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if let resetLabel {
                Text(resetLabel)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.elevatedChip)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    // MARK: - 3012 Cloud Live Quota Rows

    @ViewBuilder
    private func cloudHeroQuotaRows(
        _ q: CloudQuotaSnapshot,
        theme: StudioAIChatTheme
    ) -> some View {
        if q.dailyRequestsLimit > 0 {
            let pct = Int((q.dayRequestUsedFraction * 100.0).rounded())
            cloudQuotaProgressRow(
                title: tr("Lượt AI hôm nay (24h)", "Daily AI Requests (24h)"),
                metric: "\(q.dayRequestsUsed) / \(q.dailyRequestsLimit) req (\(pct)%)",
                detail: tr("Còn lại \(q.dayRequestsRemaining) lượt", "{0} requests remaining", values: ["\(q.dayRequestsRemaining)"]),
                fraction: q.dayRequestUsedFraction,
                theme: theme
            )
        }

        if q.dailyTokensLimit > 0 {
            let pct = Int((q.dayTokenUsedFraction * 100.0).rounded())
            let usedStr = CloudAccountCore.formatCompactCount(q.dayTokensUsed)
            let limitStr = CloudAccountCore.formatCompactCount(q.dailyTokensLimit)
            let leftStr = CloudAccountCore.formatCompactCount(q.dayTokensRemaining)
            cloudQuotaProgressRow(
                title: tr("Token trọng số hôm nay", "Daily Weighted Tokens"),
                metric: "\(usedStr) / \(limitStr) (\(pct)%)",
                detail: tr("Còn lại \(leftStr) token", "{0} tokens remaining", values: ["\(leftStr)"]),
                fraction: q.dayTokenUsedFraction,
                theme: theme
            )
        }

        if q.monthlyRequestsLimit > 0 {
            let pct = Int((q.monthRequestUsedFraction * 100.0).rounded())
            cloudQuotaProgressRow(
                title: tr("Lượt AI trong tháng", "Monthly AI Requests"),
                metric: "\(q.monthRequestsUsed) / \(q.monthlyRequestsLimit) req (\(pct)%)",
                detail: tr("Còn lại \(q.monthRequestsRemaining) lượt", "{0} requests remaining", values: ["\(q.monthRequestsRemaining)"]),
                fraction: q.monthRequestUsedFraction,
                theme: theme
            )
        }

        if q.monthlyTokensLimit > 0 {
            let pct = Int((q.monthTokenUsedFraction * 100.0).rounded())
            let usedStr = CloudAccountCore.formatCompactCount(q.monthTokensUsed)
            let limitStr = CloudAccountCore.formatCompactCount(q.monthlyTokensLimit)
            cloudQuotaProgressRow(
                title: tr("Token trọng số tháng", "Monthly Weighted Tokens"),
                metric: "\(usedStr) / \(limitStr) (\(pct)%)",
                detail: tr("Gói \(q.planName) · \(cloudAccount.gatewayModels.count) models", "{0} plan · {1} models", values: ["\(q.planName)", "\(cloudAccount.gatewayModels.count)"]),
                fraction: q.monthTokenUsedFraction,
                theme: theme
            )
        }

        HStack(spacing: 6) {
            Image(systemName: "icloud.and.arrow.up")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(theme.accent)

            Text(tr("Ví Credit:", "Credit:"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(theme.textPrimary)

            Text(q.formattedCreditUSD)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(theme.positive)

            if q.rpmLimit > 0 || q.rphLimit > 0 {
                Text("· \(q.rpmLimit) RPM / \(q.rphLimit) RPH")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let src = cloudAccount.lastBillingSource {
                Text(
                    src == "plan_quota"
                        ? tr("Hạn mức gói", "Plan quota")
                        : (src == "credit_wallet" ? tr("Ví Credit", "Credit") : "Free")
                )
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(theme.textSecondary)
                .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(theme.elevatedChip)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    private func cloudQuotaProgressRow(
        title: String,
        metric: String,
        detail: String,
        fraction: Double,
        theme: StudioAIChatTheme
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(metric)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(StudioProgressBar.statusColor(for: fraction))
                    .lineLimit(1)
            }

            StudioProgressBar(progress: fraction, theme: theme, height: 4)

            Text(detail)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(theme.textSecondary)
                .lineLimit(1)
        }
    }

    private func isMatchingCloud3012Profile(_ profile: AIProviderProfile) -> Bool {
        profile.presetID == CloudAccountCore.cloudPresetID
            && profile.format != .customPost
            && CloudAccountCore.isMatchingCloudGatewayBaseURL(
                profile.baseURL,
                configuredBaseURL: aiService.cloudBootstrapBaseURL
            )
    }

    private func isCloud3012Status(_ status: AIAccountQuotaStatus) -> Bool {
        aiService.profiles.contains { profile in
            isMatchingCloud3012Profile(profile)
                && quotaTracker.accountKey(for: profile) == status.accountKey
        }
    }

    private var hasCloud3012ProfileInProfiles: Bool {
        aiService.profiles.contains { isMatchingCloud3012Profile($0) }
    }

    // MARK: - 2. All Connected Accounts & Providers List

    private func connectedAccountsSection(
        statuses: [AIAccountQuotaStatus],
        activeAccountKey: String?,
        now: TimeInterval,
        theme: StudioAIChatTheme
    ) -> some View {
        let standaloneCloudQuota: CloudQuotaSnapshot? = (cloudAccount.isSignedIn && !hasCloud3012ProfileInProfiles)
            ? cloudAccount.quota
            : nil
        let totalCount = statuses.count + (standaloneCloudQuota != nil ? 1 : 0)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tr("Tất cả tài khoản & AI đã kết nối", "All Connected Accounts & AI"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.textSecondary)
                Spacer()
                Text("\(totalCount)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(theme.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(theme.surface)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(theme.border, lineWidth: 0.5))
            }

            if totalCount == 0 {
                Text(tr(
                    "Chưa có dữ liệu tài khoản nào.",
                    "No connected accounts tracked yet."
                ))
                .font(.system(size: 12.5))
                .foregroundColor(theme.textSecondary)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(theme.border, lineWidth: 0.5)
                )
            } else {
                VStack(spacing: 10) {
                    if let cloudQ = standaloneCloudQuota {
                        cloudAccountCompactCard(
                            displayName: "3012 Cloud (\(cloudQ.planName))",
                            quota: cloudQ,
                            isActive: false,
                            theme: theme
                        )
                    }
                    ForEach(statuses) { status in
                        if isCloud3012Status(status), let cloudQ = cloudAccount.quota {
                            cloudAccountCompactCard(
                                displayName: status.displayName,
                                quota: cloudQ,
                                isActive: status.accountKey == activeAccountKey,
                                theme: theme
                            )
                        } else {
                            accountCompactCard(
                                status: status,
                                isActive: status.accountKey == activeAccountKey,
                                now: now,
                                theme: theme
                            )
                        }
                    }
                }
            }
        }
    }

    private func cloudAccountCompactCard(
        displayName: String,
        quota q: CloudQuotaSnapshot,
        isActive: Bool,
        theme: StudioAIChatTheme
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AIProviderLogo(
                    brand: .cloud3012,
                    size: 17,
                    tint: theme.textPrimary
                )
                .frame(width: 28, height: 28)
                .background(theme.elevatedChip)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(theme.border, lineWidth: 0.5)
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(AIChatBrandingHelper.sanitizedName(displayName))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                            .lineLimit(1)

                        if isActive {
                            Circle()
                                .fill(theme.accent)
                                .frame(width: 6, height: 6)
                        }
                    }

                    HStack(spacing: 5) {
                        Text("\(q.planName) · \(q.formattedCreditUSD)")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(theme.textSecondary)
                            .lineLimit(1)

                        if q.priorityBuild || cloudAccount.hasPriorityBuildAccess {
                            workspacePill(
                                label: "Pro Build",
                                icon: "bolt.fill",
                                color: .orange,
                                theme: theme
                            )
                        }
                    }
                }

                Spacer(minLength: 4)

                metricSourceBadge(isLiveServer: true, theme: theme)
            }

            HStack(spacing: 12) {
                cloudCompactMetricColumn(
                    label: tr("Lượt/Ngày", "Daily Reqs"),
                    value: q.dailyRequestsLimit > 0
                        ? "\(q.dayRequestsUsed)/\(q.dailyRequestsLimit)"
                        : "\(q.dayRequestsUsed) req",
                    sublabel: q.monthlyRequestsLimit > 0
                        ? tr("Tháng: \(q.monthRequestsUsed)/\(q.monthlyRequestsLimit)", "Mo: {0}/{1}", values: ["\(q.monthRequestsUsed)", "\(q.monthlyRequestsLimit)"])
                        : tr("Còn \(q.dayRequestsRemaining)", "{0} left", values: ["\(q.dayRequestsRemaining)"]),
                    fraction: q.dayRequestUsedFraction,
                    theme: theme
                )

                cloudCompactMetricColumn(
                    label: tr("Token/Ngày", "Daily Tokens"),
                    value: q.dailyTokensLimit > 0
                        ? "\(CloudAccountCore.formatCompactCount(q.dayTokensUsed))/\(CloudAccountCore.formatCompactCount(q.dailyTokensLimit))"
                        : CloudAccountCore.formatCompactCount(q.dayTokensUsed),
                    sublabel: q.monthlyTokensLimit > 0
                        ? tr("Tháng: \(CloudAccountCore.formatCompactCount(q.monthTokensUsed))/\(CloudAccountCore.formatCompactCount(q.monthlyTokensLimit))", "Mo: {0}/{1}", values: ["\(CloudAccountCore.formatCompactCount(q.monthTokensUsed))", "\(CloudAccountCore.formatCompactCount(q.monthlyTokensLimit))"])
                        : "\(q.rpmLimit) RPM",
                    fraction: q.dayTokenUsedFraction,
                    theme: theme
                )
            }
        }
        .padding(12)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    isActive ? theme.accent.opacity(0.40) : theme.border,
                    lineWidth: isActive ? 0.8 : 0.5
                )
        )
    }

    private func cloudCompactMetricColumn(
        label: String,
        value: String,
        sublabel: String,
        fraction: Double,
        theme: StudioAIChatTheme
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(value)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(StudioProgressBar.statusColor(for: fraction))
                    .lineLimit(1)
            }

            StudioProgressBar(progress: fraction, theme: theme, height: 4)

            Text(sublabel)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(theme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func accountCompactCard(
        status: AIAccountQuotaStatus,
        isActive: Bool,
        now: TimeInterval,
        theme: StudioAIChatTheme
    ) -> some View {
        let meta = resolveMetadata(for: status)
        let isLive = status.primarySummary.isLiveServerMetric || status.weeklySummary.isLiveServerMetric

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AIProviderLogo(
                    brand: meta.brand,
                    size: 17,
                    tint: theme.textPrimary
                )
                .frame(width: 28, height: 28)
                .background(theme.elevatedChip)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(theme.border, lineWidth: 0.5)
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(AIChatBrandingHelper.sanitizedName(status.displayName))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                            .lineLimit(1)

                        if isActive {
                            Circle()
                                .fill(theme.accent)
                                .frame(width: 6, height: 6)
                        }
                    }

                    HStack(spacing: 5) {
                        Text(AIChatBrandingHelper.sanitizedName(status.policy.planTitle))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(theme.textSecondary)
                            .lineLimit(1)

                        if let wsBadge = meta.workspaceBadge {
                            workspacePill(
                                label: wsBadge.label,
                                icon: wsBadge.icon,
                                color: wsBadge.color,
                                theme: theme
                            )
                        }
                    }
                }

                Spacer(minLength: 4)

                metricSourceBadge(isLiveServer: isLive, theme: theme)
            }

            // Side-by-side Hourly/Primary + Weekly compact quota bars
            HStack(spacing: 12) {
                compactWindowColumn(
                    label: L10n.tr(status.primarySummary.window.shortLabel(isVietnamese: true), status.primarySummary.window.shortLabel(isVietnamese: false)),
                    summary: status.primarySummary,
                    liveSnapshot: status.liveHeaderSnapshot,
                    isWeekly: false,
                    hourlyFallback: status.primarySummary.window != .oneHour ? status.hourlySummary : nil,
                    isUnlimitedLocal: status.policy.isUnlimitedLocal,
                    now: now,
                    theme: theme
                )

                compactWindowColumn(
                    label: L10n.tr(status.weeklySummary.window.shortLabel(isVietnamese: true), status.weeklySummary.window.shortLabel(isVietnamese: false)),
                    summary: status.weeklySummary,
                    liveSnapshot: status.liveHeaderSnapshot,
                    isWeekly: true,
                    hourlyFallback: nil,
                    isUnlimitedLocal: status.policy.isUnlimitedLocal,
                    now: now,
                    theme: theme
                )
            }
        }
        .padding(12)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    isActive ? theme.accent.opacity(0.40) : theme.border,
                    lineWidth: isActive ? 0.8 : 0.5
                )
        )
    }

    private func compactWindowColumn(
        label: String,
        summary: AIQuotaWindowSummary,
        liveSnapshot: AIRateLimitHeaderSnapshot?,
        isWeekly: Bool,
        hourlyFallback: AIQuotaWindowSummary?,
        isUnlimitedLocal: Bool,
        now: TimeInterval,
        theme: StudioAIChatTheme
    ) -> some View {
        let fraction = summary.usedFraction ?? 0
        let isPercentageOnlyLiveMetric = summary.isLiveServerMetric && (
            isWeekly || (liveSnapshot?.primaryUsedPercent != nil && liveSnapshot?.primaryLimitRequests == nil)
        )
        let valueLabel: String = {
            if isUnlimitedLocal {
                return "\(summary.requestsUsed) req"
            }
            if isPercentageOnlyLiveMetric {
                let pct = Int((min(1.0, max(0.0, fraction)) * 100.0).rounded())
                return "\(pct)%"
            }
            if let limit = summary.requestsLimit, limit > 0 {
                return "\(summary.requestsUsed)/\(limit)"
            }
            if let usedFrac = summary.usedFraction {
                return "\(Int((min(1.0, max(0.0, usedFrac)) * 100.0).rounded()))%"
            }
            return "\(summary.requestsUsed) req"
        }()

        let resetLabel = AIQuotaAndUsageCore.formatResetCountdown(
            resetAt: summary.resetAt,
            now: now,
            isVietnamese: isVN
        )

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(theme.textSecondary)
                Spacer(minLength: 2)
                Text(valueLabel)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(
                        isUnlimitedLocal
                            ? theme.positive
                            : StudioProgressBar.statusColor(for: fraction)
                    )
            }

            StudioProgressBar(
                progress: isUnlimitedLocal ? 0 : fraction,
                theme: theme,
                height: 4,
                overrideColor: isUnlimitedLocal ? theme.positive : nil
            )

            HStack(spacing: 4) {
                let tok = AIQuotaAndUsageCore.formatCompactTokens(summary.totalTokens)
                if let hourlyFallback {
                    Text("\(tok) tok · 1h:\(hourlyFallback.requestsUsed)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(theme.textSecondary)
                        .lineLimit(1)
                } else {
                    Text("\(tok) tok")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                if let resetLabel {
                    Text(resetLabel)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(theme.textSecondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 3. Transparent Footer Note & Clear Ledger Control

    private func transparencyFooterSection(theme: StudioAIChatTheme) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                    .padding(.top, 1)

                Text(tr(
                    "Khi máy chủ nhà cung cấp trả về dữ liệu hạn mức trực tiếp (3012 Cloud, OpenAI, ChatGPT/Codex 5h & 7d, Anthropic, OpenRouter, Kilo), bảng này hiển thị trực tiếp số liệu Live Server. Khi không có header từ server, bộ đếm trượt cục bộ tách biệt theo từng tài khoản và từng Workspace Personal / Business sẽ ước tính request & token.",
                    "When providers return live quota data or HTTP rate-limit headers (3012 Cloud, OpenAI, ChatGPT/Codex 5h & 7d, Anthropic, OpenRouter, Kilo), Live Server metrics are shown directly. Otherwise, an isolated per-account and Personal / Business local rolling counter tracks requests and tokens."
                ))
                .font(.system(size: 11.5))
                .foregroundColor(theme.textSecondary)
                .lineSpacing(2.5)
            }

            HStack {
                StudioMicroPillButton(
                    title: tr("Xoá thống kê cục bộ", "Clear Local Stats"),
                    icon: "trash",
                    tone: .destructive,
                    theme: theme,
                    height: 28
                ) {
                    showClearLedgerAlert = true
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(theme.border, lineWidth: 0.5)
        )
    }

    // MARK: - Badges & Metadata Helpers

    private func metricSourceBadge(isLiveServer: Bool, theme: StudioAIChatTheme) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isLiveServer ? theme.positive : theme.textSecondary.opacity(0.65))
                .frame(width: 6, height: 6)
            Text(
                isLiveServer
                    ? "Live Server"
                    : tr("Ước tính cục bộ", "Local Estimate")
            )
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(isLiveServer ? theme.positive : theme.textSecondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            isLiveServer
                ? theme.positive.opacity(theme.isDark ? 0.14 : 0.10)
                : theme.elevatedChip
        )
        .clipShape(Capsule())
        .overlay(
            Capsule().stroke(
                isLiveServer ? theme.positive.opacity(0.32) : theme.border,
                lineWidth: 0.5
            )
        )
    }

    private func workspacePill(
        label: String,
        icon: String,
        color: Color,
        theme: StudioAIChatTheme
    ) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundColor(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(color.opacity(theme.isDark ? 0.16 : 0.11))
        .clipShape(Capsule())
        .overlay(
            Capsule().stroke(color.opacity(0.32), lineWidth: 0.5)
        )
    }

    private struct WorkspaceBadgeInfo {
        let label: String
        let icon: String
        let color: Color
    }

    private func workspaceClassificationBadge(for profile: AIProviderProfile) -> WorkspaceBadgeInfo? {
        switch profile.format {
        case .chatgptLocalOAuth:
            let account = profile.localAccountID.flatMap { localAuth.account(id: $0) }
            let wsID = profile.localWorkspaceID ?? account?.selectedWorkspaceID
            let ws = account?.workspaces.first(where: { $0.id == wsID }) ?? account?.activeWorkspace
            let cls = ws?.classification
                ?? profile.localWorkspaceKind.flatMap(WorkspaceClassification.init(rawValue:))
                ?? .personal
            return badgeInfo(for: cls)

        case .codexAccount:
            let selectedID = profile.codexWorkspaceID ?? codexAccount.workspaceCatalog?.selectedWorkspaceId
            let selectedWS = codexAccount.workspaceCatalog?.workspaces.first(where: { $0.id == selectedID })
            let cls: WorkspaceClassification = {
                if let kind = selectedWS?.kind?.lowercased() {
                    if kind == "personal" { return .personal }
                    if kind.contains("edu") { return .edu }
                    return .business
                }
                return WorkspaceClassification.classify(planType: codexAccount.status?.account?.planType)
            }()
            return badgeInfo(for: cls)

        default:
            if let rawKind = profile.localWorkspaceKind,
               let cls = WorkspaceClassification(rawValue: rawKind) {
                return badgeInfo(for: cls)
            }
            return nil
        }
    }

    private func badgeInfo(for classification: WorkspaceClassification) -> WorkspaceBadgeInfo {
        switch classification {
        case .personal:
            return WorkspaceBadgeInfo(label: "Personal", icon: "person.fill", color: .green)
        case .business:
            return WorkspaceBadgeInfo(label: "Business", icon: "building.2.fill", color: .indigo)
        case .edu:
            return WorkspaceBadgeInfo(label: "Edu", icon: "graduationcap.fill", color: .purple)
        }
    }

    private func resolveMetadata(
        for status: AIAccountQuotaStatus
    ) -> (brand: AIProviderBrand?, workspaceBadge: WorkspaceBadgeInfo?) {
        if let profile = aiService.profiles.first(where: { quotaTracker.accountKey(for: $0) == status.accountKey }) {
            return (profile.chatBrand ?? profile.displayBrand, workspaceClassificationBadge(for: profile))
        }
        if let account = localAuth.accounts.first(where: { acct in
            let key = AIQuotaAndUsageCore.accountKey(
                profileID: acct.id,
                presetID: acct.kind.rawValue,
                localAccountID: acct.id,
                localWorkspaceID: acct.selectedWorkspaceID
            )
            return key == status.accountKey
        }) {
            let brand = account.kind.brandID.flatMap(AIProviderBrand.init(rawValue:))
                ?? (account.kind == .githubCopilot ? .github : nil)
            let wsBadge: WorkspaceBadgeInfo? = {
                guard account.kind == .chatgptLocal else { return nil }
                let cls = account.activeWorkspace?.classification ?? .personal
                return badgeInfo(for: cls)
            }()
            return (brand, wsBadge)
        }
        let low = status.displayName.lowercased()
        let fallbackBrand: AIProviderBrand? = {
            if low.contains("3012 cloud") || low.contains("cloud_3012") { return .cloud3012 }
            if low.contains("chatgpt") || low.contains("openai") { return .openai }
            if low.contains("claude") { return .claude }
            if low.contains("gemini") { return .gemini }
            if low.contains("copilot") || low.contains("github") { return .github }
            if low.contains("kilo") { return .kilo }
            if low.contains("deepseek") { return .deepseek }
            return nil
        }()
        return (fallbackBrand, nil)
    }
}
