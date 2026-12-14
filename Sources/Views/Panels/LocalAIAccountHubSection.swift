import Foundation
import SwiftUI
import UIKit

public struct LocalAIAccountHubSection: View {
    @ObservedObject var ai: AIAgentService
    @ObservedObject var localAuth: LocalAIAuthService
    let externalBusyAccountID: UUID?
    let onOpenQuotaUsage: () -> Void
    let onOpenGoogleGeminiAuth: () -> Void
    let onOpenAnthropicAuth: () -> Void
    let onRequestSwitchWorkspace: (LocalAIAccountRecord, LocalChatGPTWorkspace) -> Void
    let onRequestSignOut: (LocalAIAccountRecord) -> Void

    @State private var busyAccountID: UUID? = nil
    @State private var copiedFeedback: Bool = false

    public init(
        ai: AIAgentService,
        localAuth: LocalAIAuthService,
        externalBusyAccountID: UUID? = nil,
        onOpenQuotaUsage: @escaping () -> Void = {},
        onOpenGoogleGeminiAuth: @escaping () -> Void = {},
        onOpenAnthropicAuth: @escaping () -> Void = {},
        onRequestSwitchWorkspace: @escaping (LocalAIAccountRecord, LocalChatGPTWorkspace) -> Void = { _, _ in },
        onRequestSignOut: @escaping (LocalAIAccountRecord) -> Void = { _ in }
    ) {
        self.ai = ai
        self.localAuth = localAuth
        self.externalBusyAccountID = externalBusyAccountID
        self.onOpenQuotaUsage = onOpenQuotaUsage
        self.onOpenGoogleGeminiAuth = onOpenGoogleGeminiAuth
        self.onOpenAnthropicAuth = onOpenAnthropicAuth
        self.onRequestSwitchWorkspace = onRequestSwitchWorkspace
        self.onRequestSignOut = onRequestSignOut
    }

    public var body: some View {
        Section {
            if let status = localAuth.statusMessage, !status.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    if localAuth.isAuthenticating || localAuth.activeDeviceChallenge != nil {
                        ProgressView()
                            .scaleEffect(0.85)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                    }
                    Text(status)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if let error = localAuth.errorMessage, !error.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }

            // Active Device Code Flow Card (NEVER disabled while polling!)
            if let challenge = localAuth.activeDeviceChallenge {
                deviceCodeCard(challenge)
            }

            // Connected Local Accounts
            if !localAuth.accounts.isEmpty {
                ForEach(localAuth.accounts) { account in
                    connectedAccountRow(account)
                }
            }

            // 1-Tap On-Device Sign-In Buttons
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("Đăng nhập 1 chạm ngay trên iPhone", "1-Tap On-Device Sign-In"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)

                IDEActionButton(prominence: .prominent, tint: .green, fullWidth: true) {
                    Task {
                        _ = await localAuth.signInChatGPTLocal()
                    }
                } label: {
                    AIProviderLogo(brand: .openai, size: 16, tint: .white)
                    Text(L10n.tr("ChatGPT (Plus / Pro / Business)", "ChatGPT (Plus / Pro / Business)"))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .disabled(localAuth.isAuthenticating)

                HStack(spacing: 8) {
                    IDEActionButton(prominence: .secondary, tint: .green, fullWidth: true, compact: true) {
                        localAuth.startChatGPTLocalDeviceFlow()
                    } label: {
                        Image(systemName: "qrcode")
                        Text(L10n.tr("Mã thiết bị", "Device Code"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .disabled(localAuth.isAuthenticating)

                    IDEActionButton(prominence: .secondary, tint: .indigo, fullWidth: true, compact: true) {
                        localAuth.startGitHubCopilotDeviceFlow()
                    } label: {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                        Text("Copilot")
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .disabled(localAuth.isAuthenticating)
                }

                HStack(spacing: 8) {
                    IDEActionButton(prominence: .secondary, tint: .blue, fullWidth: true, compact: true) {
                        Task {
                            _ = await localAuth.signInOpenRouterOAuth()
                        }
                    } label: {
                        AIProviderLogo(brand: .openrouter, size: 14)
                        Text(L10n.tr("OpenRouter 1-Tap", "OpenRouter 1-Tap"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .disabled(localAuth.isAuthenticating)

                    IDEActionButton(prominence: .secondary, tint: .orange, fullWidth: true, compact: true) {
                        onOpenGoogleGeminiAuth()
                    } label: {
                        AIProviderLogo(brand: .gemini, size: 14)
                        Text("Google Gemini")
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                }

                IDEActionButton(prominence: .secondary, tint: .purple, fullWidth: true, compact: true) {
                    onOpenAnthropicAuth()
                } label: {
                    AIProviderLogo(brand: .claude, size: 14)
                    Text(L10n.tr("Anthropic Claude (Prompt Caching)", "Anthropic Claude (Prompt Caching)"))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(.vertical, 4)
        } header: {
            HStack(spacing: 6) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .foregroundColor(.accentColor)
                Text(L10n.tr("Tài khoản AI trên iPhone (Không cần VPS)", "On-Device AI Accounts (No VPS)"))
            }
        } footer: {
            Text(L10n.tr(
                "100% đăng nhập trực tiếp trên iPhone, mọi OAuth/API token lưu mã hoá trong iOS Keychain. Workspace Personal và Business của ChatGPT được cách ly tuyệt đối theo từng hồ sơ và phiên chat. Lưu ý: Google Antigravity IDE không có OAuth quota API công khai và Anthropic có thể giới hạn OAuth tiêu dùng với IDE bên thứ 3 — khi bị hạn chế hãy dùng GitHub Copilot, OpenRouter 1-Tap OAuth, Gemini API hoặc Anthropic API Key.",
                "100% on-device iPhone sign-in with all OAuth/API tokens stored encrypted in iOS Keychain. ChatGPT Personal and Business workspaces are strictly isolated per profile and chat thread. Note: Google Antigravity IDE has no public third-party OAuth quota API and Anthropic may restrict consumer OAuth for third-party IDEs — use GitHub Copilot, OpenRouter 1-Tap OAuth, Gemini API, or Anthropic API Key for uninterrupted access."
            ))
        }
    }

    // MARK: - Device Code Flow Card (Interactive during polling)

    @ViewBuilder
    private func deviceCodeCard(_ challenge: LocalDeviceAuthChallenge) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: challenge.kind == .githubCopilot ? "chevron.left.forwardslash.chevron.right" : "lock.shield.fill")
                    .foregroundColor(challenge.kind == .githubCopilot ? .indigo : .green)
                Text(challenge.kind == .githubCopilot
                     ? L10n.tr("Mã thiết bị GitHub Copilot", "GitHub Copilot Device Code")
                     : L10n.tr("Mã thiết bị ChatGPT (Local iPhone)", "ChatGPT Device Code (Local iPhone)"))
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                ProgressView()
                    .scaleEffect(0.8)
            }

            HStack {
                Text(challenge.userCode)
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                IDEPillButton(prominence: .secondary, tint: .blue) {
                    UIPasteboard.general.string = challenge.userCode
                    copiedFeedback = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                        copiedFeedback = false
                    }
                } label: {
                    Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                    Text(copiedFeedback ? L10n.tr("Đã chép", "Copied") : L10n.tr("Sao chép", "Copy"))
                }
            }
            .padding(10)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .cornerRadius(10)

            HStack(spacing: 8) {
                Link(destination: challenge.verificationURL) {
                    HStack(spacing: 5) {
                        Image(systemName: "safari")
                        Text(L10n.tr("Mở trang xác nhận", "Open Verification Page"))
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.blue))
                }
                .buttonStyle(.plain)

                IDEActionButton(prominence: .destructive, tint: .red, fullWidth: false, compact: true) {
                    localAuth.cancelActiveDeviceFlow()
                } label: {
                    Text(L10n.tr("Huỷ", "Cancel"))
                }
            }

            Text(L10n.tr(
                "3012 đang tự lắng nghe kết quả đăng nhập ngay trên iPhone (không cần VPS). Sau khi bấm Cho phép trên trình duyệt, quay lại app.",
                "3012 is polling directly on iPhone (no VPS required). After approving in Safari, return to 3012."
            ))
            .font(.caption2)
            .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Connected Account Row

    @ViewBuilder
    private func connectedAccountRow(_ account: LocalAIAccountRecord) -> some View {
        let isBusy = busyAccountID == account.id || externalBusyAccountID == account.id
        let isActiveInChat = ai.activeProfile?.localAccountID == account.id

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                accountBrandIcon(account.kind)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(account.displayName.isEmpty ? account.kind.displayName : account.displayName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        if isActiveInChat {
                            Text(L10n.tr("Đang dùng", "Active"))
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.green.opacity(0.16)))
                                .foregroundColor(.green)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    if !account.email.isEmpty && account.email != account.displayName {
                        Text(account.email)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if isBusy {
                    ProgressView()
                        .scaleEffect(0.8)
                }
            }

            // Plan / Workspace Badge + Token Health
            HStack(spacing: 6) {
                if account.kind == .chatgptLocal, let ws = account.activeWorkspace {
                    workspaceBadge(ws)
                } else {
                    Text(account.planLabel.isEmpty ? account.kind.displayName : account.planLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.blue.opacity(0.14)))
                        .foregroundColor(.blue)
                }

                Spacer(minLength: 4)

                Text(tokenStatusLabel(for: account))
                    .font(.caption2)
                    .foregroundColor(account.isTokenExpiringSoon(leewaySeconds: 300) ? .orange : .secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }

            // Personal <-> Business Workspace Switcher (ChatGPT Local)
            if account.kind == .chatgptLocal && account.workspaces.count > 1 {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.tr("Chuyển Workspace (Cách ly Personal ↔ Business):", "Switch Workspace (Isolated Personal ↔ Business):"))
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    ForEach(account.workspaces) { ws in
                        let isSelected = ws.id == account.selectedWorkspaceID
                        Button {
                            guard !isSelected, !ws.isDeactivated else { return }
                            onRequestSwitchWorkspace(account, ws)
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(workspaceColor(ws.classification))
                                    .frame(width: 8, height: 8)
                                Text(ws.displayTitle)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                    .foregroundColor(ws.isDeactivated ? .secondary : .primary)
                                    .lineLimit(1)
                                Spacer()
                                if ws.isDeactivated {
                                    Text(L10n.tr("Tắt", "Inactive"))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                } else if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(workspaceColor(ws.classification))
                                } else {
                                    Text(L10n.tr("Chuyển", "Switch"))
                                        .font(.caption2)
                                        .foregroundColor(.blue)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected
                                          ? workspaceColor(ws.classification).opacity(0.12)
                                          : Color(uiColor: .secondarySystemGroupedBackground))
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isSelected || ws.isDeactivated || isBusy)
                    }
                }
            }

            // Compact Quota & Token Micro-Strip (isolated observer leaf)
            AccountQuotaMicroStrip(account: account) {
                onOpenQuotaUsage()
            }

            // Account Action Buttons (2-row 100%-visible layout — zero horizontal clipping)
            VStack(spacing: 6) {
                IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true, compact: true) {
                    busyAccountID = account.id
                    Task {
                        await ai.useLocalAccount(accountID: account.id, workspaceID: account.selectedWorkspaceID)
                        busyAccountID = nil
                    }
                } label: {
                    Image(systemName: "message.fill")
                    Text(L10n.tr("Dùng trong AI Chat", "Use in AI Chat"))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .disabled(isBusy)

                HStack(spacing: 6) {
                    if account.kind == .chatgptLocal {
                        CompactAccountActionButton(
                            systemImage: "arrow.clockwise",
                            title: L10n.tr("Workspace", "Workspaces"),
                            tint: .green,
                            isDestructive: false
                        ) {
                            busyAccountID = account.id
                            Task {
                                do {
                                    try await localAuth.refreshChatGPTWorkspaces(accountID: account.id)
                                    localAuth.statusMessage = L10n.tr("Đã cập nhật danh sách Workspace.", "Workspaces refreshed.")
                                } catch {
                                    localAuth.errorMessage = error.localizedDescription
                                }
                                busyAccountID = nil
                            }
                        }
                        .disabled(isBusy)

                        CompactAccountActionButton(
                            systemImage: "key.fill",
                            title: "SSO",
                            tint: .indigo,
                            isDestructive: false
                        ) {
                            Task {
                                let targetID = account.selectedWorkspaceID ?? ""
                                _ = await localAuth.reauthChatGPTWorkspaceSSO(accountID: account.id, workspaceID: targetID)
                            }
                        }
                        .disabled(localAuth.isAuthenticating || isBusy)
                    }

                    CompactAccountActionButton(
                        systemImage: "rectangle.portrait.and.arrow.right",
                        title: L10n.tr("Đăng xuất", "Sign Out"),
                        tint: .red,
                        isDestructive: true
                    ) {
                        onRequestSignOut(account)
                    }
                    .disabled(isBusy)
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func accountBrandIcon(_ kind: LocalAIAccountKind) -> some View {
        switch kind {
        case .chatgptLocal:
            AIProviderLogo(brand: .openai, size: 22)
        case .githubCopilot:
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.indigo)
                .frame(width: 22, height: 22)
        case .openRouterOAuth:
            AIProviderLogo(brand: .openrouter, size: 22)
        case .googleGemini:
            AIProviderLogo(brand: .gemini, size: 22)
        case .anthropicClaude:
            AIProviderLogo(brand: .claude, size: 22)
        }
    }

    @ViewBuilder
    private func workspaceBadge(_ workspace: LocalChatGPTWorkspace) -> some View {
        let color = workspaceColor(workspace.classification)
        HStack(spacing: 4) {
            Image(systemName: workspace.classification == .personal ? "person.fill" : (workspace.classification == .business ? "building.2.fill" : "graduationcap.fill"))
                .font(.system(size: 10))
            Text(workspace.displayTitle)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.16)))
        .foregroundColor(color)
    }

    private func workspaceColor(_ classification: WorkspaceClassification) -> Color {
        switch classification {
        case .personal: return .green
        case .business: return .blue
        case .edu: return .purple
        }
    }

    private func tokenStatusLabel(for account: LocalAIAccountRecord) -> String {
        if let exp = account.tokenExpiresAt {
            if exp <= Date() {
                return L10n.tr("Tự làm mới khi gọi", "Auto-refresh on next call")
            }
            return L10n.tr("Hạn: ", "Exp: ") + exp.formatted(date: .omitted, time: .shortened)
        }
        return L10n.tr("Keychain OK", "Keychain OK")
    }
}

// MARK: - Isolated Per-Account Quota Micro-Strip (Zero Parent Churn)

private struct AccountQuotaMicroStrip: View {
    @ObservedObject private var quotaTracker = AIQuotaTrackerService.shared
    let account: LocalAIAccountRecord
    let onTap: () -> Void

    var body: some View {
        let _ = quotaTracker.revision
        let now = Date().timeIntervalSince1970
        let isVI = AppLanguage.current == .vietnamese
        let status = quotaTracker.status(for: account)
        let primary = status.primarySummary
        let weekly = status.weeklySummary
        let fraction = min(1.0, max(0.0, primary.usedFraction ?? 0.0))
        let isLive = primary.isLiveServerMetric || weekly.isLiveServerMetric
        let resetText = AIQuotaAndUsageCore.formatResetCountdown(
            resetAt: primary.resetAt,
            now: now,
            isVietnamese: isVI
        )
        let barColor = progressColor(for: fraction)

        Button(action: onTap) {
            HStack(spacing: 5) {
                Text(primaryMetricText(status: status))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .layoutPriority(1)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.22))
                        .frame(width: 28, height: 3.5)
                    Capsule()
                        .fill(barColor)
                        .frame(width: fraction > 0 ? max(3, 28 * CGFloat(fraction)) : 0, height: 3.5)
                }

                if let resetText {
                    Text(resetText)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }

                Text("•")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary.opacity(0.6))

                Text(weeklyMetricText(weekly: weekly))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.74)

                Spacer(minLength: 2)

                if isLive {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 5, height: 5)
                        Text("Live")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(.green)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.secondary.opacity(0.75))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("Xem chi tiết token và hạn mức", "View token and quota details"))
    }

    private func shortWindowPrefix(_ kind: AIQuotaWindowKind) -> String {
        switch kind {
        case .oneHour: return "1h"
        case .fiveHours: return "5h"
        case .oneDay: return "24h"
        case .sevenDays: return "7d"
        }
    }

    private func primaryMetricText(status: AIAccountQuotaStatus) -> String {
        let primary = status.primarySummary
        let prefix = shortWindowPrefix(primary.window)
        if status.policy.isUnlimitedLocal {
            return "\(prefix): \(AIQuotaAndUsageCore.formatCompactTokens(primary.totalTokens)) tok"
        }
        if status.liveHeaderSnapshot?.primaryUsedPercent != nil,
           status.liveHeaderSnapshot?.primaryLimitRequests == nil,
           let fraction = primary.usedFraction {
            let pct = Int((min(1.0, max(0.0, fraction)) * 100).rounded())
            return "\(prefix): \(pct)%"
        }
        if let limit = primary.requestsLimit, limit > 0 {
            return "\(prefix): \(primary.requestsUsed)/\(limit)"
        }
        if let fraction = primary.usedFraction {
            let pct = Int((min(1.0, max(0.0, fraction)) * 100).rounded())
            return "\(prefix): \(pct)%"
        }
        return "\(prefix): \(AIQuotaAndUsageCore.formatCompactTokens(primary.totalTokens)) tok"
    }

    private func weeklyMetricText(weekly: AIQuotaWindowSummary) -> String {
        let label = "7d"
        let tokText = AIQuotaAndUsageCore.formatCompactTokens(weekly.totalTokens)
        if weekly.isLiveServerMetric, let fraction = weekly.usedFraction {
            let pct = Int((min(1.0, max(0.0, fraction)) * 100).rounded())
            if weekly.totalTokens > 0 {
                return "\(label): \(tokText) tok (\(pct)%)"
            }
            return "\(label): \(pct)%"
        }
        return "\(label): \(tokText) tok"
    }

    private func progressColor(for fraction: Double) -> Color {
        if fraction >= 0.90 {
            return .red
        }
        if fraction >= 0.70 {
            return .orange
        }
        return .green
    }
}

// MARK: - Equal-Width Compact Row Action Button (375pt iPhone Safe)

private struct CompactAccountActionButton: View {
    let systemImage: String
    let title: String
    let tint: Color
    let isDestructive: Bool
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let activeTint: Color = isDestructive ? .red : tint
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            .foregroundColor(activeTint)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(activeTint.opacity(0.13))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(activeTint.opacity(isDestructive ? 0.28 : 0.24), lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(isEnabled ? 1.0 : 0.45)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Google Gemini Local Sign-In Sheet (AI Studio 1-Tap + Optional Google OAuth PKCE)

struct GoogleGeminiLocalAuthSheet: View {
    @ObservedObject var localAuth: LocalAIAuthService
    @Environment(\.dismiss) private var dismiss

    @State private var apiKeyInput: String = ""
    @State private var oauthClientIDInput: String = ""
    @State private var clipboardHint: String? = nil

    var body: some View {
        CompatibleNavigationContainer {
            Form {
                Section {
                    if let studioURL = URL(string: "https://aistudio.google.com/apikey") {
                        Link(destination: studioURL) {
                            HStack {
                                Image(systemName: "safari")
                                Text(L10n.tr("Mở Google AI Studio để lấy Key miễn phí", "Open Google AI Studio for Free API Key"))
                                Spacer()
                                Image(systemName: "arrow.up.right.square")
                                    .foregroundColor(.secondary)
                            }
                        }
                    }

                    SecureField("AIza...", text: $apiKeyInput)
                        .font(.system(size: 13, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    if let hint = clipboardHint {
                        Button {
                            apiKeyInput = hint
                            clipboardHint = nil
                        } label: {
                            Label(L10n.tr("Dán tự động key Google từ Clipboard", "Auto-Paste Google Key from Clipboard"), systemImage: "doc.on.clipboard")
                                .font(.caption)
                        }
                    }

                    IDEActionButton(prominence: .prominent, tint: .blue, fullWidth: true) {
                        Task {
                            let res = await localAuth.signInGoogleGeminiWithAPIKey(apiKeyInput)
                            if res != nil {
                                apiKeyInput = ""
                                dismiss()
                            }
                        }
                    } label: {
                        Text(L10n.tr("Lưu & Dùng Google Gemini", "Save & Use Google Gemini"))
                    }
                    .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text(L10n.tr("Google AI Studio (Nhanh nhất • Miễn phí)", "Google AI Studio (Fastest • Free Tier)"))
                }

                Section {
                    TextField(L10n.tr("Google Cloud OAuth Client ID (Desktop/iOS)", "Google Cloud OAuth Client ID"), text: $oauthClientIDInput)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    IDEActionButton(prominence: .secondary, tint: .orange, fullWidth: true) {
                        Task {
                            let rec = await localAuth.signInGoogleGeminiOAuth(clientID: oauthClientIDInput)
                            if rec != nil {
                                dismiss()
                            }
                        }
                    } label: {
                        Image(systemName: "key.fill")
                        Text(L10n.tr("Đăng nhập Google OAuth 2.0 PKCE", "Sign in with Google OAuth 2.0 PKCE"))
                    }
                    .disabled(oauthClientIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || localAuth.isAuthenticating)
                } header: {
                    Text(L10n.tr("Tuỳ chọn: Google OAuth 2.0 (Vertex / Cloud)", "Optional: Google OAuth 2.0 (Vertex / Cloud)"))
                } footer: {
                    Text(L10n.tr(
                        "Google Antigravity IDE hiện không có API OAuth quota công khai cho ứng dụng bên thứ 3. Dùng Google AI Studio API Key hoặc Google Cloud OAuth Client ID là đường chính thức ổn định nhất.",
                        "Google Antigravity IDE does not publish a third-party OAuth quota API. Google AI Studio API Key or your Google Cloud OAuth Client ID is the official, reliable path."
                    ))
                }
            }
            .navigationTitle("Google Gemini")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Đóng", "Close")) { dismiss() }
                }
            }
            .onAppear {
                oauthClientIDInput = localAuth.googleCustomClientID
                if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   clip.hasPrefix("AIza"), clip.count >= 25 {
                    clipboardHint = clip
                }
            }
        }
    }
}

// MARK: - Anthropic Claude Local Sign-In Sheet (Console API Key + Prompt Caching + OAuth PKCE)

struct AnthropicLocalAuthSheet: View {
    @ObservedObject var localAuth: LocalAIAuthService
    @Environment(\.dismiss) private var dismiss

    @State private var apiKeyInput: String = ""
    @State private var clipboardHint: String? = nil

    var body: some View {
        CompatibleNavigationContainer {
            Form {
                Section {
                    if let consoleURL = URL(string: "https://console.anthropic.com/settings/keys") {
                        Link(destination: consoleURL) {
                            HStack {
                                Image(systemName: "safari")
                                Text(L10n.tr("Mở Anthropic Console lấy API Key", "Open Anthropic Console for API Key"))
                                Spacer()
                                Image(systemName: "arrow.up.right.square")
                                    .foregroundColor(.secondary)
                            }
                        }
                    }

                    SecureField("sk-ant-...", text: $apiKeyInput)
                        .font(.system(size: 13, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    if let hint = clipboardHint {
                        Button {
                            apiKeyInput = hint
                            clipboardHint = nil
                        } label: {
                            Label(L10n.tr("Dán tự động Anthropic Key từ Clipboard", "Auto-Paste Anthropic Key from Clipboard"), systemImage: "doc.on.clipboard")
                                .font(.caption)
                        }
                    }

                    IDEActionButton(prominence: .prominent, tint: .purple, fullWidth: true) {
                        Task {
                            let res = await localAuth.signInAnthropicWithAPIKey(apiKeyInput)
                            if res != nil {
                                apiKeyInput = ""
                                dismiss()
                            }
                        }
                    } label: {
                        Text(L10n.tr("Lưu & Bật Prompt Caching", "Save & Enable Prompt Caching"))
                    }
                    .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text(L10n.tr("Anthropic API Key (Khuyên dùng • Prompt Caching -90% phí)", "Anthropic API Key (Recommended • Prompt Caching)"))
                }

                Section {
                    IDEActionButton(prominence: .secondary, tint: .purple, fullWidth: true) {
                        Task {
                            let rec = await localAuth.signInAnthropicOAuth()
                            if rec != nil {
                                dismiss()
                            }
                        }
                    } label: {
                        Image(systemName: "key")
                        Text(L10n.tr("Thử Anthropic OAuth PKCE", "Try Anthropic OAuth PKCE"))
                    }
                    .disabled(localAuth.isAuthenticating)
                } header: {
                    Text(L10n.tr("Thử nghiệm: Anthropic OAuth", "Experimental: Anthropic OAuth"))
                } footer: {
                    Text(L10n.tr(
                        "Anthropic có thể từ chối OAuth tiêu dùng đối với IDE bên thứ 3. Nếu gặp lỗi, hãy dùng Anthropic API Key (đã bật Prompt Caching mặc định), GitHub Copilot (có Claude Sonnet), hoặc OpenRouter 1-Tap OAuth.",
                        "Anthropic may decline consumer OAuth for third-party IDEs. If declined, use an Anthropic API Key (Prompt Caching enabled by default), GitHub Copilot (includes Claude Sonnet), or OpenRouter 1-Tap OAuth."
                    ))
                }
            }
            .navigationTitle("Anthropic Claude")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Đóng", "Close")) { dismiss() }
                }
            }
            .onAppear {
                if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   clip.hasPrefix("sk-ant-"), clip.count >= 25 {
                    clipboardHint = clip
                }
            }
        }
    }
}
