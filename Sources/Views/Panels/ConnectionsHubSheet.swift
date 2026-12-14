import SwiftUI

/// Unified Connections & Live Status Hub: single place to inspect and manage
/// VPS SSH, GitHub / Actions CI, PC Sync, AI & Codex Account, Live Server, iCloud Files, and running builds/agents.
struct ConnectionsHubSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var pcSyncService: PCSyncService
    @ObservedObject var liveServer: LiveServerService
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var codexAccount: CodexAccountService
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var vpsAgent: VPSAgentService
    @ObservedObject var daemonService: LocalDaemonService
    @ObservedObject var theosService: TheosBuildService
    @ObservedObject var xtoolService: XtoolBuildService
    @ObservedObject private var githubAuth = GitHubAccountService.shared

    var onOpenSSH: () -> Void
    var onOpenGitHub: (Int) -> Void
    var onOpenPCSync: () -> Void
    var onOpenSyncReview: () -> Void
    var onOpenFilesSync: () -> Void
    var onOpenLiveShare: () -> Void
    var onOpenAIConfig: () -> Void
    var onOpenProjectAgentTools: () -> Void
    var onOpenDaemonManager: () -> Void
    var onOpenTheos: () -> Void
    var onOpenXtool: () -> Void

    @State private var pendingDismissAction: (() -> Void)? = nil

    var body: some View {
        CompatibleNavigationContainer {
            Form {
                // 1. Live Tasks & Alerts (only shown when something active or needs attention)
                if hasActiveOrAlertItems {
                    Section(preferences.tr("Đang chạy & Cần chú ý", "Active Tasks & Alerts")) {
                        if let vpsJob = vpsAgent.job {
                            let st = vpsAgent.status?.state ?? "pending"
                            HStack(spacing: 10) {
                                statusDot(color: st == "running" || st == "queued" ? .orange : .blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("VPS Agent • \(st)")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(vpsJob.goal)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button(preferences.tr("Mở", "Open")) {
                                    dismissAndRun { onOpenProjectAgentTools() }
                                }
                                .buttonStyle(.bordered)
                            }
                        }

                        if theosService.isBuilding {
                            HStack(spacing: 10) {
                                ProgressView().scaleEffect(0.8)
                                Text(preferences.tr("Đang build Theos Tweak...", "Theos build in progress..."))
                                    .font(.system(size: 13, weight: .semibold))
                                Spacer()
                                Button(preferences.tr("Xem", "View")) {
                                    dismissAndRun { onOpenTheos() }
                                }
                                .buttonStyle(.bordered)
                            }
                        }

                        if xtoolService.isBuilding {
                            HStack(spacing: 10) {
                                ProgressView().scaleEffect(0.8)
                                Text(preferences.tr("Đang build xtool SwiftUI .ipa...", "xtool build in progress..."))
                                    .font(.system(size: 13, weight: .semibold))
                                Spacer()
                                Button(preferences.tr("Xem", "View")) {
                                    dismissAndRun { onOpenXtool() }
                                }
                                .buttonStyle(.bordered)
                            }
                        }

                        if !workspace.syncReviews.isEmpty || pcSyncService.pendingOutboxCount > 0 {
                            HStack(spacing: 10) {
                                statusDot(color: .orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preferences.tr("Thay đổi đồng bộ chờ duyệt", "Pending Sync Reviews"))
                                        .font(.system(size: 13, weight: .semibold))
                                    Text("Incoming: \(workspace.syncReviews.count) • Outbox: \(pcSyncService.pendingOutboxCount)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button(preferences.tr("Duyệt", "Review")) {
                                    let openSyncReview = !workspace.syncReviews.isEmpty
                                    dismissAndRun {
                                        if openSyncReview {
                                            onOpenSyncReview()
                                        } else {
                                            onOpenPCSync()
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }

                        if sshService.hasPendingUnconfirmedRun {
                            HStack(spacing: 10) {
                                statusDot(color: .red)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preferences.tr("Phiên chạy VPS chưa xác nhận dừng", "Unconfirmed VPS Run Lock"))
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(preferences.tr("Xóa khóa nếu VPS đã khởi động lại.", "Clear lock if VPS rebooted."))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button(preferences.tr("Mở khóa", "Clear"), role: .destructive) {
                                    sshService.clearPendingForegroundRun()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }

                // 2. VPS SSH & Remote Tunnels
                Section(preferences.tr("Máy chủ VPS (SSH / SFTP)", "VPS Server (SSH / SFTP)")) {
                    HStack(spacing: 10) {
                        statusDot(color: sshService.isConnected ? .green : (sshService.isConnecting ? .orange : .gray))
                        VStack(alignment: .leading, spacing: 2) {
                            if let profile = sshService.connectedProfile {
                                Text("\(profile.label) (\(profile.username)@\(profile.host))")
                                    .font(.system(size: 13, weight: .semibold))
                                let mounted = sshService.remoteDirectoryBound(to: workspace.rootURL)
                                Text(mounted.map { "Mounted: \($0)" } ?? "Tunnels: \(sshService.activeTunnels.count) • \(sshService.currentRemoteDirectory)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            } else {
                                Text(preferences.tr("Chưa kết nối VPS", "Not Connected"))
                                    .font(.system(size: 13, weight: .semibold))
                                Text(preferences.tr("Đã lưu \(sshService.savedProfiles.count) hồ sơ VPS", "\(sshService.savedProfiles.count) saved VPS profiles"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Button(sshService.isConnected ? preferences.tr("Quản lý", "Manage") : preferences.tr("Kết nối", "Connect")) {
                            dismissAndRun { onOpenSSH() }
                        }
                        .buttonStyle(.bordered)
                    }
                }

                // 3. GitHub & Actions CI
                Section("GitHub & Actions CI") {
                    HStack(spacing: 10) {
                        statusDot(color: githubAuth.isSignedIn ? .green : .gray)
                        VStack(alignment: .leading, spacing: 2) {
                            if let acct = githubAuth.activeAccount {
                                Text("@\(acct.login)")
                                    .font(.system(size: 13, weight: .semibold))
                                Text(acct.hasPrivateRepoAccess ? "Private & Public Repos" : "Public Repos")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            } else {
                                Text(preferences.tr("Chưa đăng nhập GitHub", "GitHub Not Signed In"))
                                    .font(.system(size: 13, weight: .semibold))
                                Text(preferences.tr("Đăng nhập để Pull/Push và xem Actions CI", "Sign in for Pull/Push and Actions CI"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Button(preferences.tr("Kho Repo", "Repos")) {
                            let targetTab = githubAuth.isSignedIn ? 1 : 0
                            dismissAndRun { onOpenGitHub(targetTab) }
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        dismissAndRun { onOpenGitHub(3) }
                    } label: {
                        Label(preferences.tr("Xem GitHub Actions & Releases (CI)", "View GitHub Actions & Releases (CI)"), systemImage: "gearshape.2")
                    }
                }

                // 4. PC <-> Mobile Sync & iCloud Files
                Section(preferences.tr("Đồng bộ PC & Files/iCloud", "PC Sync & Files/iCloud")) {
                    HStack(spacing: 10) {
                        statusDot(color: pcSyncService.isConnected ? (pcSyncService.transportMode == .wifiLAN ? .green : .cyan) : .gray)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pcSyncService.isConnected ? "PC Sync • \(pcSyncService.transportMode.badgeLabel)" : "PC <-> Mobile Sync")
                                .font(.system(size: 13, weight: .semibold))
                            Text(pcSyncService.isConnected
                                 ? preferences.tr("Đang kết nối với VS Code / PC", "Connected to VS Code / PC")
                                 : preferences.tr("Ngoại tuyến • Quét QR hoặc Relay 4G/5G", "Offline • Pair via QR or 4G/5G Relay"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(preferences.tr("Mở", "Open")) {
                            dismissAndRun { onOpenPCSync() }
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack(spacing: 10) {
                        statusDot(color: workspace.fileProviderLinks.isEmpty ? .gray : .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Files / iCloud Drive")
                                .font(.system(size: 13, weight: .semibold))
                            Text(preferences.tr("\(workspace.fileProviderLinks.count) file đã liên kết", "\(workspace.fileProviderLinks.count) linked files"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(preferences.tr("Đồng bộ", "Sync")) {
                            dismissAndRun { onOpenFilesSync() }
                        }
                        .buttonStyle(.bordered)
                    }
                }

                // 5. AI Provider & Codex Account
                Section(preferences.tr("AI Coding Agent & Codex", "AI Coding Agent & Codex")) {
                    HStack(spacing: 10) {
                        statusDot(color: aiService.activeProfile != nil ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(aiService.activeProfile?.name ?? preferences.tr("Chưa cấu hình AI", "No AI Provider"))
                                .font(.system(size: 13, weight: .semibold))
                            Text("Model: \(aiService.modelName)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            if let acct = codexAccount.status?.account, acct.isChatGPT {
                                Text("Codex ChatGPT: \(acct.email ?? "Signed in") • \(acct.workspaceName ?? "Personal")")
                                    .font(.caption2)
                                    .foregroundColor(.green)
                            }
                        }
                        Spacer()
                        Button(preferences.tr("Cấu hình", "Config")) {
                            dismissAndRun { onOpenAIConfig() }
                        }
                        .buttonStyle(.bordered)
                    }
                }

                // 6. Live Server & Local Daemon
                Section(preferences.tr("Live Server & Tác vụ trên máy", "Live Server & On-Device Runner")) {
                    HStack(spacing: 10) {
                        statusDot(color: liveServer.isRunning ? .green : .gray)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(liveServer.isRunning ? "Live Server :\(liveServer.port)" : "Live Server (OFF)")
                                .font(.system(size: 13, weight: .semibold))
                            Text(liveServer.isShareLinkEnabled
                                 ? preferences.tr("Đang chia sẻ LAN • \(liveServer.sharedViewerCount) người xem", "LAN Sharing ON • \(liveServer.sharedViewerCount) viewers")
                                 : preferences.tr("Chỉ nội bộ 127.0.0.1", "Localhost 127.0.0.1 only"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(liveServer.isRunning ? preferences.tr("Chia sẻ", "Share") : preferences.tr("Bật", "Start")) {
                            if !liveServer.isRunning {
                                liveServer.start(serving: workspace.rootURL, keepAliveInBackground: preferences.keepServerInBackground)
                            } else {
                                dismissAndRun { onOpenLiveShare() }
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    HStack(spacing: 10) {
                        statusDot(color: daemonService.runningJobsCount > 0 ? .green : .gray)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preferences.tr("Tiến trình JS cục bộ", "Local JS Jobs"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(preferences.tr("\(daemonService.runningJobsCount) đang chạy", "\(daemonService.runningJobsCount) running"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(preferences.tr("Quản lý", "Manage")) {
                            dismissAndRun { onOpenDaemonManager() }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .navigationTitle(preferences.tr("Trung tâm Kết nối", "Connections Hub"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) { dismiss() }
                }
            }
        }
        .onDisappear {
            guard let action = pendingDismissAction else { return }
            pendingDismissAction = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: action)
        }
    }

    private func dismissAndRun(_ action: @escaping () -> Void) {
        pendingDismissAction = action
        dismiss()
    }

    private var hasActiveOrAlertItems: Bool {
        vpsAgent.job != nil
            || theosService.isBuilding
            || xtoolService.isBuilding
            || !workspace.syncReviews.isEmpty
            || pcSyncService.pendingOutboxCount > 0
            || sshService.hasPendingUnconfirmedRun
    }

    private func statusDot(color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
    }
}
