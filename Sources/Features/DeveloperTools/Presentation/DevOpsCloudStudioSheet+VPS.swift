import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

extension DevOpsCloudStudioSheet {
    // MARK: - TAB 1: VPS Ops Dashboard (#26)

    var vpsOpsTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sshConnectionBanner

                // Refresh Snapshot Bar
                HStack {
                    Text(L10n.tr("Giám sát Tài nguyên & Dịch vụ VPS", "VPS Health, Ports & Services"))
                        .font(.system(size: 14, weight: .bold))
                    Spacer()
                    Button {
                        refreshVPSOpsSnapshot()
                    } label: {
                        HStack(spacing: 4) {
                            if isLoadingVPSOps {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(L10n.tr("Quét VPS", "Snapshot"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundColor(.accentColor)
                        .cornerRadius(8)
                    }
                    .disabled(!sshService.isConnected || isLoadingVPSOps)
                }

                if let snap = vpsSnapshot {
                    // Uptime & Memory
                    VStack(alignment: .leading, spacing: 10) {
                        if !snap.uptimeSummary.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "cpu")
                                    .foregroundColor(.accentColor)
                                Text(snap.loadAverage.isEmpty ? snap.uptimeSummary : "Load: \(snap.loadAverage)")
                                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            }
                            Text(snap.uptimeSummary)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }

                        if let mem = snap.memory {
                            let clampedMemPercent = min(max(mem.usedPercent.isFinite ? mem.usedPercent : 0, 0), 100)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Label(L10n.tr("Bộ nhớ RAM", "Memory"), systemImage: "memorychip")
                                        .font(.system(size: 12.5, weight: .bold))
                                    Spacer()
                                    Text(String(format: "%.1f%% (%@ / %@)", mem.usedPercent, DevOpsCloudStudioSheet.formatBytes(mem.usedBytes), DevOpsCloudStudioSheet.formatBytes(mem.totalBytes)))
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                ProgressView(value: clampedMemPercent, total: 100.0)
                                    .tint(clampedMemPercent >= 90 ? .red : (clampedMemPercent >= 75 ? .orange : .green))
                            }
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)

                    // Disks
                    if !snap.disks.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(L10n.tr("Ổ đĩa (df -P)", "Disk Usage"), systemImage: "externaldrive.fill")
                                .font(.system(size: 13, weight: .bold))
                            ForEach(snap.disks) { disk in
                                let clampedDiskPercent = min(max(Double(disk.usedPercent), 0), 100)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(disk.mountPoint)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        Spacer()
                                        Text("\(disk.usedPercent)% • \(DevOpsCloudStudioSheet.formatKilobytes(disk.usedKilobytes)) / \(DevOpsCloudStudioSheet.formatKilobytes(disk.totalKilobytes))")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    ProgressView(value: clampedDiskPercent, total: 100.0)
                                        .tint(disk.usedPercent >= 90 ? .red : (disk.usedPercent >= 75 ? .orange : .blue))
                                }
                            }
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .cornerRadius(12)
                    }

                    // Listening Ports
                    if !snap.listeningPorts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(L10n.tr("Cổng đang mở (\(snap.listeningPorts.count))", "Listening Ports ({0})", values: ["\(snap.listeningPorts.count)"]), systemImage: "network")
                                .font(.system(size: 13, weight: .bold))
                            ForEach(snap.listeningPorts.prefix(40)) { entry in
                                HStack(spacing: 8) {
                                    Text(entry.proto.uppercased())
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.14))
                                        .foregroundColor(.accentColor)
                                        .cornerRadius(5)
                                    Text("\(entry.localAddress):\(entry.port)")
                                        .font(.system(size: 12, design: .monospaced))
                                    Spacer()
                                    if !entry.processName.isEmpty {
                                        Text(entry.processName)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .cornerRadius(12)
                    }

                    // Systemd & PM2 Services
                    if !snap.services.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(L10n.tr("Dịch vụ systemd & PM2 (\(snap.services.count))", "systemd & PM2 Services ({0})", values: ["\(snap.services.count)"]), systemImage: "terminal.fill")
                                .font(.system(size: 13, weight: .bold))
                            ForEach(snap.services.prefix(50)) { svc in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(svc.manager.rawValue.uppercased())
                                            .font(.system(size: 9.5, weight: .bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.purple.opacity(0.16))
                                            .foregroundColor(.purple)
                                            .cornerRadius(5)
                                        Text(svc.name)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(svc.state) (\(svc.subState))")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundColor(svc.isHealthy ? .green : .orange)
                                    }
                                    if !svc.description.isEmpty {
                                        Text(svc.description)
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    HStack(spacing: 8) {
                                        Button(L10n.tr("Trạng thái", "Status")) {
                                            runVPSServiceAction(manager: svc.manager, serviceName: svc.name, action: .status)
                                        }
                                        .font(.system(size: 11, weight: .semibold))
                                        .buttonStyle(.bordered)
                                        .disabled(!sshService.isConnected || isLoadingVPSOps)

                                        Button(L10n.tr("Khởi động lại", "Restart")) {
                                            requestConfirmation(.vpsServiceAction(manager: svc.manager, name: svc.name, action: .restart))
                                        }
                                        .font(.system(size: 11, weight: .semibold))
                                        .buttonStyle(.bordered)
                                        .tint(.orange)
                                        .disabled(!sshService.isConnected || isLoadingVPSOps)

                                        Button(L10n.tr("Dừng", "Stop")) {
                                            requestConfirmation(.vpsServiceAction(manager: svc.manager, name: svc.name, action: .stop))
                                        }
                                        .font(.system(size: 11, weight: .semibold))
                                        .buttonStyle(.bordered)
                                        .tint(.red)
                                        .disabled(!sshService.isConnected || isLoadingVPSOps)
                                    }
                                }
                                .padding(8)
                                .background(Color(uiColor: .tertiarySystemBackground))
                                .cornerRadius(8)
                            }
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemBackground))
                        .cornerRadius(12)
                    }
                } else {
                    Text(L10n.tr(
                        "Nhấn Quét VPS để thu thập Disk, RAM, Cổng đang lắng nghe và trạng thái systemd/PM2.",
                        "Tap Snapshot to collect Disk, Memory, Listening Ports, and systemd/PM2 service status."
                    ))
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                }

                if !vpsServiceOutput.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L10n.tr("Kết quả Dịch vụ", "Service Output"))
                                .font(.system(size: 12.5, weight: .bold))
                            Spacer()
                            Button(L10n.tr("Xóa", "Clear")) { vpsServiceOutput = "" }
                                .font(.system(size: 11.5))
                        }
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(vpsServiceOutput)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                }

                // SSL Certificate Expiry Checker
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("Kiểm tra Hạn Chứng chỉ SSL/TLS", "SSL Certificate Expiry Checker"), systemImage: "lock.shield.fill")
                        .font(.system(size: 13.5, weight: .bold))
                    HStack(spacing: 8) {
                        TextField("example.com", text: $sslHostInput)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("443", text: $sslPortInput)
                            .font(.system(size: 12.5, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 66)
                        Button {
                            checkSSLCertificate()
                        } label: {
                            if isCheckingSSL {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Text(L10n.tr("Kiểm tra", "Check"))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isCheckingSSL)
                    }

                    if let cert = sslCertStatus {
                        let badgeColor: Color = cert.isExpired ? .red : (cert.isExpiringSoon ? .orange : .green)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(cert.host)
                                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                Spacer()
                                Text(cert.isExpired
                                     ? L10n.tr("ĐÃ HẾT HẠN", "EXPIRED")
                                     : L10n.tr("Còn \(cert.daysRemaining) ngày", "{0}d left", values: ["\(cert.daysRemaining)"]))
                                    .font(.system(size: 11, weight: .bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .foregroundColor(badgeColor)
                                    .background(badgeColor.opacity(0.16))
                                    .cornerRadius(6)
                            }
                            Text(L10n.tr("Chủ thể: \(cert.subject)", "Subject: {0}", values: ["\(cert.subject)"]))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                            Text(L10n.tr("Hết hạn: \(cert.notAfterText)", "Expires: {0}", values: ["\(cert.notAfterText)"]))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        .padding(10)
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func refreshVPSOpsSnapshot() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        vpsOpsRunID &+= 1
        let runID = vpsOpsRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingVPSOps = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(VPSOpsParser.snapshotCommand)
            guard runID == vpsOpsRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingVPSOps = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            vpsSnapshot = VPSOpsParser.parseSnapshot(output)
            actionNotice = L10n.tr("Đã cập nhật snapshot VPS Ops.", "VPS Ops snapshot updated.")
        }
    }

    func runVPSServiceAction(
        manager: VPSServiceManagerKind,
        serviceName: String,
        action: VPSServiceAction
    ) {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let cmd = VPSOpsParser.buildServiceActionCommand(
            manager: manager,
            serviceName: serviceName,
            action: action
        ) else {
            errorNotice = L10n.tr("Tên dịch vụ không hợp lệ.", "Invalid service name.")
            return
        }
        vpsOpsRunID &+= 1
        let runID = vpsOpsRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingVPSOps = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == vpsOpsRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingVPSOps = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            vpsServiceOutput = output.isEmpty ? "(Command finished with no output)" : output
            if action == .status {
                // `systemctl status` legitimately exits with code 3 for inactive/stopped units;
                // display details cleanly in Service Output without dumping multiline status into errorNotice.
                actionNotice = L10n.tr(
                    "Đã tải trạng thái \(serviceName) (xem Kết quả Dịch vụ bên dưới).",
                    "Loaded status for {0} (see Service Output below).", values: ["\(serviceName)"])
            } else if output.contains("[Process exited with code") {
                errorNotice = output
            } else {
                actionNotice = "\(manager.rawValue) \(action.rawValue) \(serviceName)"
                refreshVPSOpsSnapshot()
            }
        }
    }

    private func checkSSLCertificate() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        let host = sslHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(sslPortInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 443
        guard let cmd = VPSOpsParser.buildSSLCheckCommand(host: host, port: port) else {
            errorNotice = L10n.tr("Hostname hoặc cổng SSL không hợp lệ.", "Invalid SSL hostname or port.")
            return
        }

        sslRunID &+= 1
        let runID = sslRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isCheckingSSL = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == sslRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isCheckingSSL = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            if let parsed = VPSOpsParser.parseSSLCertOutput(output, host: host) {
                sslCertStatus = parsed
                actionNotice = L10n.tr(
                    "Chứng chỉ \(host): còn \(parsed.daysRemaining) ngày.",
                    "Certificate for {0}: {1} day(s) remaining.", values: ["\(host)", "\(parsed.daysRemaining)"])
            } else {
                sslCertStatus = nil
                errorNotice = L10n.tr(
                    "Không đọc được chứng chỉ SSL từ \(host):\(port).",
                    "Could not parse SSL certificate from {0}:{1}.", values: ["\(host)", "\(port)"])
            }
        }
    }
}
