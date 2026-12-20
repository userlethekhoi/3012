import Darwin
import Foundation
import SwiftUI
import UIKit

extension SecurityVaultSyncSheet {
    // MARK: - Tab 0: Biometric Vault & Privacy (#31)

    var vaultPrivacyTab: some View {
        let canAuth = vaultService.isDeviceAuthAvailable
        let appLockBinding = Binding<Bool>(
            get: { vaultService.isAppLockEnabled },
            set: { desired in
                guard !isTogglingAppLock, !vaultService.isAuthenticating else { return }
                isTogglingAppLock = true
                errorNotice = nil
                actionNotice = nil
                Task { @MainActor in
                    defer { isTogglingAppLock = false }
                    let ok = await vaultService.setAppLockEnabled(desired)
                    if ok {
                        actionNotice = desired
                            ? L10n.tr("Đã bật khóa sinh trắc học cho 3012 Vault.", "Biometric Vault App Lock enabled.")
                            : L10n.tr("Đã tắt khóa sinh trắc học.", "Biometric Vault App Lock disabled.")
                    } else if let err = vaultService.lastAuthError {
                        errorNotice = err
                    }
                }
            }
        )

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Capability summary card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: vaultService.biometrySystemImage)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundColor(canAuth ? .accentColor : .orange)
                            .frame(width: 40, height: 40)
                            .background((canAuth ? Color.accentColor : Color.orange).opacity(0.14))
                            .cornerRadius(10)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(vaultService.biometryDisplayName)
                                .font(.system(size: 14, weight: .bold))
                            Text(canAuth
                                 ? L10n.tr("Sẵn sàng bảo vệ Workspace & Vault", "Ready to protect Workspace & Vault")
                                 : L10n.tr("Chưa bật mật mã / sinh trắc học trên thiết bị", "Passcode or biometrics not configured"))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Text(vaultService.isAppLockEnabled
                             ? L10n.tr("ĐANG BẬT", "LOCKED ON")
                             : L10n.tr("TẮT", "OFF"))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background((vaultService.isAppLockEnabled ? Color.green : Color.secondary).opacity(0.16))
                            .foregroundColor(vaultService.isAppLockEnabled ? .green : .secondary)
                            .cornerRadius(6)
                    }

                    if let authErr = vaultService.lastAuthError, !authErr.isEmpty {
                        Text(authErr)
                            .font(.system(size: 11.5))
                            .foregroundColor(.orange)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Vault Lock Controls
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Khóa ứng dụng & Quyền riêng tư", "App Lock & Privacy Shield"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    Toggle(isOn: appLockBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Khóa bằng \(vaultService.biometryDisplayName)", "Require {0} to Unlock", values: ["\(vaultService.biometryDisplayName)"]))
                                .font(.system(size: 13, weight: .semibold))
                            Text(L10n.tr(
                                "Yêu cầu xác thực khi bật/tắt và khi quay lại ứng dụng sau thời gian chờ.",
                                "Requires device authentication to toggle and when returning after the grace period."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        }
                    }
                    .disabled(!canAuth || isTogglingAppLock || vaultService.isAuthenticating)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("Thời gian chờ khóa lại (Grace Period)", "Re-Lock Grace Period"))
                            .font(.system(size: 12, weight: .semibold))
                        Picker(L10n.tr("Thời gian gia hạn", "Grace Period"), selection: $vaultService.lockGracePeriodSeconds) {
                            Text(L10n.tr("Ngay lập tức", "Immediate")).tag(0)
                            Text("30s").tag(30)
                            Text("2m").tag(120)
                            Text("5m").tag(300)
                        }
                        .pickerStyle(.segmented)
                    }

                    Divider()

                    Toggle(isOn: $vaultService.isPrivacyBlurEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Làm mờ màn hình khi chuyển app (Privacy Blur)", "App Switcher Privacy Blur Shield"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(L10n.tr(
                                "Tự động che mờ code và bí mật trong trình đa nhiệm iOS.",
                                "Automatically hides source code and secrets in the iOS App Switcher snapshot."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        }
                    }

                    Divider()

                    Toggle(isOn: $vaultService.isPreCommitSecretGuardEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Chặn Git Commit khi có Secret", "Pre-Commit Secret Guard"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(L10n.tr(
                                "Quét tự động khóa AWS, GitHub, OpenAI, PEM, DB URI trước khi GitService commit.",
                                "Automatically scans changed files for API keys, PEM keys & DB URIs before GitService commits."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        }
                    }

                    IDEActionButton(prominence: .secondary, tint: .orange) {
                        vaultService.lockNow()
                        if vaultService.isLocked {
                            dismiss()
                        } else if let err = vaultService.lastAuthError {
                            errorNotice = err
                        }
                    } label: {
                        Image(systemName: "lock.fill")
                        Text(L10n.tr("Khóa ngay bây giờ", "Lock Now"))
                    }
                    .disabled(!canAuth || vaultService.isAuthenticating)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }
}
