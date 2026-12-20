import Darwin
import Foundation
import SwiftUI
import UIKit

extension SecurityVaultSyncSheet {
    // MARK: - Tab 1: Pre-Commit Secret Scanner (#32)

    var secretScannerTab: some View {
        let criticalCount = scanner.secretFindings.filter { $0.severity == .critical }.count
        let highCount = scanner.secretFindings.filter { $0.severity == .high }.count
        let mediumCount = scanner.secretFindings.filter { $0.severity == .medium }.count

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundColor(.red)
                        Text(L10n.tr("Quét Secret toàn Workspace", "Workspace Pre-Commit Secret Scanner"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    Text(L10n.tr(
                        "Phát hiện 20+ mẫu khóa bí mật (AWS, GitHub, AI API, Stripe, Slack/Discord/Telegram, PEM, JWT, DB URI) và file nhạy cảm. Toàn bộ kết quả luôn được che mờ.",
                        "Detects 20+ credential patterns (AWS, GitHub, AI keys, Stripe, webhooks, PEM, JWT, DB URIs) & sensitive paths. Raw secrets are never displayed."
                    ))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .prominent, tint: .accentColor) {
                            runWorkspaceSecretScan()
                        } label: {
                            if scanner.isScanningSecrets {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "magnifyingglass")
                            }
                            Text(L10n.tr("Quét Workspace", "Scan Workspace"))
                        }
                        .disabled(scanner.isScanningSecrets)

                        IDEPillButton(prominence: .secondary, tint: .secondary) {
                            let report = PreCommitSecretScanner.formatRedactedReport(scanner.secretFindings)
                            UIPasteboard.general.string = report
                            actionNotice = L10n.tr("Đã sao chép báo cáo đã che mờ vào Clipboard.", "Copied redacted secret scan report.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                            Text(L10n.tr("Chép báo cáo", "Copy Report"))
                        }
                        .disabled(!scanner.hasRunSecretScan)

                        Spacer()
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if scanner.hasRunSecretScan {
                    // Summary Pills
                    HStack(spacing: 8) {
                        severitySummaryPill(title: L10n.tr("NGHIÊM TRỌNG", "CRITICAL"), count: criticalCount, color: .red)
                        severitySummaryPill(title: L10n.tr("CAO", "HIGH"), count: highCount, color: .orange)
                        severitySummaryPill(title: L10n.tr("TRUNG BÌNH", "MEDIUM"), count: mediumCount, color: Color(red: 0.78, green: 0.54, blue: 0.0))
                        Spacer()
                        Text(L10n.tr("\(scanner.scannedFileCount) file", "{0} files", values: ["\(scanner.scannedFileCount)"]))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    if scanner.secretFindings.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 32))
                                .foregroundColor(.green)
                            Text(L10n.tr(
                                "Tuyệt vời! Không phát hiện secret bị lộ trong \(scanner.scannedFileCount) tệp đã quét.",
                                "All clear! No secrets detected across {0} scanned files.", values: ["\(scanner.scannedFileCount)"]))
                            .font(.system(size: 12.5, weight: .semibold))
                            .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(20)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(12)
                    } else {
                        ForEach(scanner.secretFindings) { finding in
                            secretFindingCard(finding)
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text(L10n.tr(
                            "Bấm \"Quét Workspace\" để kiểm tra rò rỉ khóa bí mật trước khi commit hoặc push.",
                            "Tap \"Scan Workspace\" to inspect your project for leaked secrets before committing."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func secretFindingCard(_ finding: SecretFinding) -> some View {
        let sevColor = secretSeverityColor(finding.severity)
        let canJump = finding.lineNumber > 0
            && AgentFilePatchEngine.isSafeRelativePath(finding.relativePath)
            && !AgentContextSecretGuard.isSensitivePath(finding.relativePath)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(finding.severity.badgeTitle)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(sevColor.opacity(0.18))
                    .foregroundColor(sevColor)
                    .cornerRadius(4)

                Text(finding.ruleTitle)
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)

                Spacer()

                if canJump {
                    Button {
                        jumpToWorkspaceFinding(relativePath: finding.relativePath, line: finding.lineNumber)
                    } label: {
                        HStack(spacing: 3) {
                            Text(L10n.tr("Mở", "Jump"))
                                .font(.system(size: 11, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(finding.lineNumber > 0 ? "\(finding.relativePath):\(finding.lineNumber)" : finding.relativePath)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(finding.redactedSnippet)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(6)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(10)
    }
}
