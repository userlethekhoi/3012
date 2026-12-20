import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

extension EcosystemMarketplaceSheet {
    // MARK: - Tab 0: Custom AI Gateway Connector (#39)

    var aiGatewayTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                openCoreInfoCard(
                    icon: "lock.shield.fill",
                    title: L10n.tr("Connector AI Gateway Tự Chủ (Open-Core)", "Self-Hostable Open-Core AI Gateway"),
                    detail: L10n.tr(
                        "Không gắn cứng API key hay server riêng. Kết nối tới bất kỳ OpenAI-compatible AI Gateway HTTPS công khai nào (LiteLLM, One-API, Cloudflare AI Gateway, proxy riêng). API Key chỉ lưu trong iOS Keychain.",
                        "Zero hardcoded keys or private backends. Connect any self-hosted or public HTTPS OpenAI-compatible AI Gateway. API keys are stored strictly in iOS Keychain."
                    )
                )

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L10n.tr("Cấu hình Gateway", "Gateway Configuration"), icon: "network")

                    labeledTextField(
                        title: L10n.tr("Tên hiển thị", "Display Name"),
                        placeholder: L10n.tr("Cổng AI tùy chỉnh", "Custom AI Gateway"),
                        text: $gatewayDisplayName
                    )

                    labeledTextField(
                        title: L10n.tr("Base URL (HTTPS công khai)", "Base URL (Public HTTPS)"),
                        placeholder: "https://gateway.yourdomain.com",
                        text: $gatewayBaseURL,
                        isMonospaced: true,
                        keyboardType: .URL
                    )

                    if let normalized = AIGatewayConnectorCore.chatCompletionsURL(fromBaseURL: gatewayBaseURL) {
                        Text(L10n.tr("Endpoint Chat: ", "Chat Endpoint: ") + normalized)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.green)
                            .lineLimit(2)
                    } else if !gatewayBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(L10n.tr("Cần URL HTTPS công khai hợp lệ (chặn HTTP/localhost/IP nội bộ).", "Requires a valid public HTTPS URL (HTTP/localhost/private IPs blocked)."))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.orange)
                    }

                    labeledTextField(
                        title: L10n.tr("Model mặc định", "Default Model"),
                        placeholder: "gpt-4o-mini",
                        text: $gatewayDefaultModel,
                        isMonospaced: true
                    )

                    labeledTextField(
                        title: L10n.tr("Organization ID (tùy chọn — cho kiểm tra Quota/Models)", "Organization ID (Optional — Quota/Models probes)"),
                        placeholder: "org-...",
                        text: $gatewayOrgID,
                        isMonospaced: true
                    )

                    Divider()

                    HStack {
                        Text(L10n.tr("API Key (Keychain)", "API Key (Keychain)"))
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        statusBadge(
                            text: hasStoredGatewayKey
                                ? L10n.tr("Đã lưu Keychain", "Saved in Keychain")
                                : L10n.tr("Chưa lưu Key", "Not Saved"),
                            color: hasStoredGatewayKey ? .green : .secondary
                        )
                    }

                    SecureField(L10n.tr("Nhập Bearer API Key...", "Enter Bearer API Key..."), text: $gatewayAPIKeyDraft)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(9)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)

                    HStack(spacing: 8) {
                        Button {
                            saveGatewayKeyAndConfig()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "key.fill")
                                Text(L10n.tr("Lưu Key", "Save Key"))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)

                        Button(role: .destructive) {
                            clearGatewayKey()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "trash")
                                Text(L10n.tr("Xóa Key", "Clear Key"))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.vertical, 8)
                            .padding(.horizontal, 12)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!hasStoredGatewayKey && gatewayAPIKeyDraft.isEmpty)
                    }

                    HStack(spacing: 8) {
                        Button {
                            checkGatewayQuotaAndModels()
                        } label: {
                            HStack(spacing: 6) {
                                if isCheckingGateway {
                                    ProgressView()
                                        .scaleEffect(0.8)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(L10n.tr("Kiểm tra Quota & Models", "Check Quota & Models"))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isCheckingGateway)

                        Button {
                            applyGatewayToAIAgent()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                Text(L10n.tr("Áp dụng vào AI Agent", "Apply to AI Agent"))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .font(.system(size: 12.5, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if let quota = gatewayQuota {
                    gatewayQuotaCard(quota)
                }

                if !gatewayModels.isEmpty {
                    gatewayModelsCard
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func gatewayQuotaCard(_ quota: AIGatewayQuotaSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionHeader(L10n.tr("Hạn mức Gateway", "Gateway Quota"), icon: "chart.bar.fill")
                Spacer()
                statusBadge(text: quota.planName, color: .blue)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.2))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(quota.usagePercent > 85 ? Color.orange : Color.accentColor)
                        .frame(width: max(0, geo.size.width * CGFloat(quota.usagePercent / 100.0)))
                }
            }
            .frame(height: 9)

            HStack {
                Text(String(format: "%.1f%%", quota.usagePercent))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                Spacer()
                Text(String(format: "%.2f / %.2f credits", quota.usedCredits, quota.totalCredits))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 12) {
                metricMiniPill(
                    label: L10n.tr("Còn lại", "Remaining"),
                    value: String(format: "%.2f", quota.remainingCredits)
                )
                metricMiniPill(
                    label: L10n.tr("Tokens hôm nay", "Tokens Today"),
                    value: "\(quota.usedTokensToday)"
                )
            }

            if let reset = quota.resetAtISO8601 {
                Text(L10n.tr("Đặt lại: ", "Resets: ") + reset)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private var gatewayModelsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(L10n.tr("Models khả dụng (\(gatewayModels.count))", "Available Models ({0})", values: ["\(gatewayModels.count)"]), icon: "square.stack.3d.up")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(gatewayModels.prefix(40), id: \.self) { modelID in
                        let isSelected = gatewayDefaultModel == modelID
                        Button {
                            gatewayDefaultModel = modelID
                            persistGatewayNonSecretConfig()
                            actionNotice = L10n.tr("Đã chọn model \(modelID).", "Selected model {0}.", values: ["\(modelID)"])
                        } label: {
                            Text(modelID)
                                .font(.system(size: 11.5, weight: isSelected ? .bold : .medium, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isSelected ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                                .foregroundColor(isSelected ? .white : .primary)
                                .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }
}
