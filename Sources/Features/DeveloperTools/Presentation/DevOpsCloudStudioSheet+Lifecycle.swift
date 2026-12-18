import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

extension DevOpsCloudStudioSheet {
    // MARK: - Horizontal 6-Pill Tab Bar

    var tabBarView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(StudioTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 12, weight: .semibold))
                            Text(tab.title)
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundColor(isSelected ? .white : .primary)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.accentColor : Color(uiColor: .secondarySystemFill))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Shared Banners & Helpers

    func statusBanner(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 13))
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.secondary)
                    .font(.system(size: 14))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }

    var sshConnectionBanner: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(sshService.isConnected ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            if let profile = sshService.connectedProfile, sshService.isConnected {
                Text("SSH: \(profile.username)@\(profile.host):\(profile.port)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .lineLimit(1)
            } else {
                Text(L10n.tr(
                    "Chưa kết nối SSH VPS — mở mục Kết nối để đăng nhập VPS trước.",
                    "SSH VPS disconnected — connect a VPS profile in Connections Hub first."
                ))
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            }
            Spacer(minLength: 4)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemBackground))
        .cornerRadius(10)
    }

    func requestConfirmation(_ item: PendingConfirmation) {
        pendingConfirmation = ConfirmationEnvelope(
            action: item,
            expectedSSHEpoch: sshService.connectionEpoch,
            expectedRoot: workspace.rootURL.standardizedFileURL
        )
    }

    func executeConfirmedAction(_ envelope: ConfirmationEnvelope) {
        guard envelope.expectedRoot == workspace.rootURL.standardizedFileURL else {
            errorNotice = L10n.tr(
                "Đã hủy thao tác vì workspace đã thay đổi trong lúc chờ xác nhận.",
                "Cancelled action because the active workspace changed before confirmation."
            )
            return
        }
        if envelope.action.requiresSSHMatch {
            guard sshService.isConnected, envelope.expectedSSHEpoch == sshService.connectionEpoch else {
                errorNotice = L10n.tr(
                    "Đã hủy thao tác vì phiên SSH VPS đã thay đổi trong lúc chờ xác nhận.",
                    "Cancelled action because the SSH VPS connection changed before confirmation."
                )
                return
            }
        }
        switch envelope.action {
        case .dockerStop(let container):
            runDockerAction(.stop, container: container)
        case .dockerComposeDown(let composeDir):
            runDockerAction(.composeDown, container: nil, overrideComposeDir: composeDir)
        case .vpsServiceAction(let manager, let name, let action):
            runVPSServiceAction(manager: manager, serviceName: name, action: action)
        case .dbMutatingQuery(let config, let query):
            executeDBQueryNow(config: config, query: query)
        case .cloudTriggerDeploy(let provider, let spec, let expectedHost):
            executeCloudTriggerDeploy(provider: provider, spec: spec, expectedHost: expectedHost)
        case .sftpChmod(let path, let octal):
            executeSFTPChmod(remotePath: path, octal: octal)
        }
    }

    func clearStaleConfirmationAndRemoteOutputs() {
        pendingConfirmation = nil
        chmodTargetPath = ""
        dockerLogTarget = ""
        dockerLogsOutput = ""
        dockerComposeOutput = ""
        vpsServiceOutput = ""
        sslCertStatus = nil
    }

    static func isSSHErrorOutput(_ output: String) -> Bool {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[SSH Error]") || trimmed.hasPrefix("Chưa kết nối SSH")
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        let val = Double(bytes)
        if val >= gb {
            return String(format: "%.1f GiB", val / gb)
        } else if val >= mb {
            return String(format: "%.1f MiB", val / mb)
        } else if val >= kb {
            return String(format: "%.1f KiB", val / kb)
        }
        return "\(bytes) B"
    }

    static func formatKilobytes(_ kilobytes: UInt64) -> String {
        formatBytes(kilobytes &* 1024)
    }

    static func dbPasswordKeychainKey(for engine: DBEngineKind) -> String {
        "devOpsDBPassword.\(engine.rawValue)"
    }

    static func cloudTokenKeychainKey(for provider: CloudDeployProvider) -> String {
        "devOpsCloudToken.\(provider.rawValue)"
    }

    static func cloudHookKeychainKey(for provider: CloudDeployProvider) -> String {
        "devOpsCloudHook.\(provider.rawValue)"
    }

    func copyToClipboard(_ text: String, label: String) {
        UIPasteboard.general.string = text
        errorNotice = nil
        actionNotice = L10n.tr("Đã sao chép \(label).", "Copied \(label).")
    }

    // MARK: - Lifecycle & State Sync

    func bootstrapInitialState() {
        syncRemotePathsFromSSH()
        refreshLocalWorkspaceFiles()
        loadDBPasswordFromKeychain(for: dbEngine)
        dbQueryIsMutating = MultiDBQueryCore.isMutatingQuery(dbQueryText, engine: dbEngine)
        loadCloudSecretsFromKeychain(for: cloudProvider)
        refreshProxyJumpPreview()
        updateCronExplanation(cronInput)
        runCryptoTransform()
    }

    func syncRemotePathsFromSSH(forceReset: Bool = false) {
        let bound = sshService.remoteDirectoryBound(to: workspace.rootURL)
        let preferredDir = bound ?? sshService.currentRemoteDirectory
        if forceReset || dockerComposeDir.isEmpty || !SFTPDualPaneCore.isValidRemotePath(dockerComposeDir) {
            dockerComposeDir = SFTPDualPaneCore.isValidRemotePath(preferredDir) ? preferredDir : "/"
        }
        if SFTPDualPaneCore.isValidRemotePath(preferredDir) {
            let norm = SFTPDualPaneCore.normalizeRemotePath(preferredDir)
            sftpPathInput = norm
            sftpLoadedPath = norm
        }
    }

    func refreshLocalWorkspaceFiles() {
        let allURLs = workspace.flattenFiles(in: workspace.fileTree)
        var visible: [String] = []
        var hiddenCount = 0
        for url in allURLs {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                continue
            }
            guard let rel = workspace.relativePathIfInsideRoot(url) else {
                continue
            }
            if AgentContextSecretGuard.isSensitivePath(rel) {
                hiddenCount += 1
                continue
            }
            visible.append(rel)
            if visible.count >= 250 { break }
        }
        localWorkspaceFiles = visible
        excludedSecretCount = hiddenCount
    }

    func invalidateSSHRuns() {
        dockerRunID &+= 1
        vpsOpsRunID &+= 1
        sslRunID &+= 1
        dbRunID &+= 1
        sftpRunID &+= 1
        isLoadingDocker = false
        isLoadingVPSOps = false
        isCheckingSSL = false
        isRunningDB = false
        isLoadingSFTP = false
    }

    func invalidateAllRuns() {
        invalidateSSHRuns()
        cloudRunID &+= 1
        cloudTask?.cancel()
        cloudTask = nil
        isRunningCloud = false
        cancelTCPProbe()
    }

    func cancelActiveTasks() {
        invalidateAllRuns()
    }

    func cancelTCPProbe() {
        tcpProbeRunID &+= 1
        tcpProbeTask?.cancel()
        tcpProbeTask = nil
        activeTCPProbeController?.cancel()
        activeTCPProbeController = nil
        isProbingTCP = false
    }
}
