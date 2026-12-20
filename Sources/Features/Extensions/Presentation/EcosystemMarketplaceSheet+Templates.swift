import Darwin
import Foundation
import Photos
import SwiftUI
import UIKit

extension EcosystemMarketplaceSheet {
    // MARK: - Tab 1: Instant Cloud Linux Sandbox Connector (#40)

    var cloudSandboxTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                openCoreInfoCard(
                    icon: "server.rack",
                    title: L10n.tr("Cloud Linux Sandbox Tự Chủ", "Self-Hosted Cloud Linux Sandbox"),
                    detail: L10n.tr(
                        "Kết nối tới Sandbox Broker HTTPS mở của riêng bạn (Fly Machines, Docker/Firecracker broker, hoặc VPS API) để tạo máy Linux dùng ngay, chạy lệnh /exec và lấy SSH/HTTPS preview.",
                        "Connect your own open-source HTTPS Sandbox Broker to provision ephemeral Linux dev containers, run remote /exec commands, and retrieve SSH & preview URLs."
                    )
                )

                // Broker Auth Card
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L10n.tr("Kết nối Sandbox Broker", "Sandbox Broker Connection"), icon: "link")

                    labeledTextField(
                        title: L10n.tr("Broker URL (HTTPS công khai)", "Broker URL (Public HTTPS)"),
                        placeholder: "https://sandbox-broker.yourdomain.com",
                        text: $sandboxBrokerURL,
                        isMonospaced: true,
                        keyboardType: .URL
                    )

                    HStack {
                        Text(L10n.tr("Bearer Token (Keychain)", "Bearer Token (Keychain)"))
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        statusBadge(
                            text: hasStoredSandboxToken
                                ? L10n.tr("Đã lưu Keychain", "Saved in Keychain")
                                : L10n.tr("Chưa lưu Token", "Not Saved"),
                            color: hasStoredSandboxToken ? .green : .secondary
                        )
                    }

                    SecureField(L10n.tr("Nhập Broker Bearer Token...", "Enter Broker Bearer Token..."), text: $sandboxTokenDraft)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(9)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)

                    HStack(spacing: 8) {
                        Button {
                            saveSandboxTokenAndConfig()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "key.fill")
                                Text(L10n.tr("Lưu Token", "Save Token"))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)

                        Button(role: .destructive) {
                            clearSandboxToken()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "trash")
                                Text(L10n.tr("Xóa", "Clear"))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.vertical, 8)
                            .padding(.horizontal, 12)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!hasStoredSandboxToken && sandboxTokenDraft.isEmpty)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Provisioning Card
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L10n.tr("Tạo phiên Linux mới", "Provision Linux Sandbox"), icon: "plus.circle.fill")

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(SandboxTemplateKind.allCases) { tpl in
                                let active = selectedSandboxTemplate == tpl
                                Button {
                                    selectedSandboxTemplate = tpl
                                    persistSandboxNonSecretConfig()
                                } label: {
                                    Text(tpl.displayName)
                                        .font(.system(size: 12, weight: active ? .bold : .medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(active ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                                        .foregroundColor(active ? .white : .primary)
                                        .cornerRadius(8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Text(selectedSandboxTemplate.toolchainSummary)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Vùng (Region)", "Region"))
                                .font(.system(size: 11.5, weight: .semibold))
                            TextField("us-east", text: $sandboxRegion)
                                .font(.system(size: 13, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(8)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("TTL (phút)", "TTL (min)"))
                                .font(.system(size: 11.5, weight: .semibold))
                            Stepper("\(sandboxTTLMinutes)m", value: $sandboxTTLMinutes, in: 15...240, step: 15)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            listSandboxes()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.clockwise")
                                Text(L10n.tr("Danh sách phiên", "List Sandboxes"))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isRunningSandboxOp)

                        Button {
                            guard validateSandboxRequestInputs(requireRegion: true) else { return }
                            persistSandboxNonSecretConfig()
                            let boundBroker = sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            let cleanRegion = sandboxRegion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            activeAlert = .provisionSandbox(PendingSandboxProvision(
                                brokerURL: boundBroker,
                                template: selectedSandboxTemplate,
                                region: cleanRegion,
                                ttlMinutes: sandboxTTLMinutes
                            ))
                        } label: {
                            HStack(spacing: 5) {
                                if isRunningSandboxOp {
                                    ProgressView().scaleEffect(0.8)
                                } else {
                                    Image(systemName: "server.rack")
                                }
                                Text(L10n.tr("Khởi tạo Sandbox", "Provision Sandbox"))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .font(.system(size: 12.5, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningSandboxOp)
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Active Sandboxes List
                if !sandboxSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader(L10n.tr("Phiên đang hoạt động (\(sandboxSessions.count))", "Active Sandboxes ({0})", values: ["\(sandboxSessions.count)"]), icon: "terminal")
                        ForEach(sandboxSessions) { session in
                            sandboxSessionCard(session)
                        }
                    }
                }

                // Remote /exec Runner
                if let activeID = selectedSandboxID, !activeID.isEmpty {
                    sandboxExecCard(sandboxID: activeID)
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func sandboxSessionCard(_ session: CloudSandboxSession) -> some View {
        let isSelected = selectedSandboxID == session.id
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.id)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                    Text("\(session.template.displayName) • \(session.region) • \(session.cpuCores) vCPU • \(session.memoryMB) MB")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()
                statusBadge(
                    text: session.status.uppercased(),
                    color: session.status.lowercased() == "running" ? .green : .orange
                )
            }

            if let sshCmd = CloudSandboxConnectorCore.safeSSHCommand(for: session) {
                HStack(spacing: 6) {
                    Text(sshCmd)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = sshCmd
                        actionNotice = L10n.tr("Đã sao chép lệnh SSH.", "Copied SSH command.")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                }
                .padding(8)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)
            }

            if let expires = session.expiresAtISO8601 {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 10))
                    Text(L10n.tr("Hết hạn: ", "Expires: ") + expires)
                        .font(.system(size: 10.5, design: .monospaced))
                }
                .foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    selectedSandboxID = session.id
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal")
                        Text(isSelected ? L10n.tr("Đang chọn /exec", "Selected /exec") : L10n.tr("Chạy lệnh", "Run /exec"))
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)

                if let previewStr = session.previewURL,
                   ecosystemIsSafePublicHTTPSURL(previewStr),
                   let previewURL = URL(string: previewStr) {
                    Button {
                        guard !appInteractions.isLocked() else { return }
                        UIApplication.shared.open(previewURL, options: [:], completionHandler: nil)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                            Text(L10n.tr("Mở Preview", "Open Preview"))
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button(role: .destructive) {
                    let boundBroker = sessionsBrokerURL.isEmpty
                        ? sandboxBrokerURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        : sessionsBrokerURL
                    guard CloudSandboxConnectorCore.buildEndpointURL(baseURL: boundBroker, pathSuffix: "/v1/sandboxes") != nil else {
                        errorNotice = L10n.tr("Broker URL không hợp lệ.", "Invalid broker URL.")
                        return
                    }
                    activeAlert = .destroySandbox(PendingSandboxDestroy(brokerURL: boundBroker, session: session))
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .disabled(isRunningSandboxOp)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .cornerRadius(12)
    }

    @ViewBuilder
    private func sandboxExecCard(sandboxID: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(L10n.tr("Chạy lệnh từ xa (/exec) • \(sandboxID)", "Remote Command (/exec) • {0}", values: ["\(sandboxID)"]), icon: "play.fill")

            TextField(L10n.tr("Nhập lệnh shell Linux...", "Enter Linux shell command..."), text: $sandboxCommand)
                .font(.system(size: 12.5, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(9)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)

            HStack {
                Stepper(
                    L10n.tr("Timeout: \(sandboxExecTimeout)s", "Timeout: {0}s", values: ["\(sandboxExecTimeout)"]),
                    value: $sandboxExecTimeout,
                    in: 5...120,
                    step: 5
                )
                .font(.system(size: 12, design: .monospaced))

                Button {
                    execInSandbox(sandboxID: sandboxID)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                        Text(L10n.tr("Chạy", "Run"))
                    }
                    .font(.system(size: 12.5, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRunningSandboxOp)
            }

            if let execResult = lastExecResult {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        statusBadge(
                            text: "EXIT \(execResult.exitCode)",
                            color: execResult.exitCode == 0 ? .green : .red
                        )
                        Text("\(execResult.durationMs) ms")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button {
                            let combined = [execResult.stdout, execResult.stderr]
                                .filter { !$0.isEmpty }
                                .joined(separator: "\n--- stderr ---\n")
                            UIPasteboard.general.string = combined
                            actionNotice = L10n.tr("Đã sao chép kết quả lệnh.", "Copied command output.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.plain)
                    }

                    if !execResult.stdout.isEmpty {
                        ScrollView {
                            Text(boundedPreview(execResult.stdout))
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                        .padding(8)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }

                    if !execResult.stderr.isEmpty {
                        ScrollView {
                            Text(boundedPreview(execResult.stderr))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 120)
                        .padding(8)
                        .background(Color.red.opacity(0.08))
                        .cornerRadius(8)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }
}
