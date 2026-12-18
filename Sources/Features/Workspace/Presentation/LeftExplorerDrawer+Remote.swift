import SwiftUI
import UIKit

extension LeftExplorerDrawer {
    // MARK: - 4. Remote SSH, SFTP & Port Tunneling Section (Phase 3)
    @ViewBuilder
    func remoteSSHSection(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(sshService.statusMessage)
                    .font(.system(size: 11))
                    .foregroundColor(sshService.isConnected ? .green : Color(hex: palette.foreground))
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: palette.currentLineBackground))
                    .cornerRadius(6)

                // Saved Hosts + Add Button
                HStack {
                    Text("DANH SÁCH VPS")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    Spacer()
                    Button {
                        guard !vaultService.isLocked else { return }
                        draftVPS = VPSHostProfile()
                        draftVPSPassword = ""
                        showAddVPSSheet = true
                    } label: {
                        Label("Thêm VPS", systemImage: "plus.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(hex: palette.accent))
                    }
                    .disabled(vaultService.isLocked)
                }

                ForEach(sshService.savedProfiles) { prof in
                    let active = (sshService.connectedProfile?.id == prof.id)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(prof.label)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color(hex: palette.foreground))
                            Text("\(prof.username)@\(prof.host):\(prof.port)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                        }
                        Spacer()
                        if active {
                            Button("Ngắt") {
                                guard !vaultService.isLocked, !sshService.isConnecting else { return }
                                Task {
                                    await sshService.disconnect()
                                    AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                                }
                            }
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(.red)
                            .disabled(vaultService.isLocked || sshService.isConnecting)
                        } else {
                            Button("Kết nối") {
                                guard !vaultService.isLocked, !sshService.isConnecting else { return }
                                Task { await sshService.connect(to: prof) }
                            }
                            .font(.system(size: 10.5, weight: .bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(hex: palette.accent))
                            .foregroundColor(.white)
                            .cornerRadius(5)
                            .disabled(vaultService.isLocked || sshService.isConnecting)
                        }
                    }
                    .padding(7)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(7)
                    .contextMenu {
                        Button(role: .destructive) {
                            guard !vaultService.isLocked else { return }
                            sshService.deleteProfile(prof)
                        } label: {
                            Label("Xóa VPS này", systemImage: "trash")
                        }
                    }
                }

                if sshService.isConnected {
                    Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                    let isProvisionBusy = isProvisioningVPS || sshService.isInstallingCompiler
                    // 1-Click Auto Provision Toolchain on VPS
                    Button {
                        guard !vaultService.isLocked, sshService.isConnected, !isProvisionBusy else { return }
                        isProvisioningVPS = true
                        Task {
                            defer { isProvisioningVPS = false }
                            let res = await sshService.provisionVPSToolchain()
                            guard !vaultService.isLocked else { return }
                            provisionOutputText = res
                        }
                    } label: {
                        Label(
                            isProvisionBusy ? "Đang cài g++/python3/node trên VPS..." : "1-Click Cài C++/Python/Node cho VPS",
                            systemImage: "wrench.and.screwdriver"
                        )
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.85))
                        .foregroundColor(.black)
                        .cornerRadius(6)
                    }
                    .disabled(vaultService.isLocked || !sshService.isConnected || isProvisionBusy)
                    .opacity((vaultService.isLocked || !sshService.isConnected || isProvisionBusy) ? 0.55 : 1.0)

                    if let prov = provisionOutputText {
                        Text(prov)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(.green)
                            .lineLimit(5)
                    }

                    // SSH Port Forwarding (VPS -> iPhone localhost -> Safari!)
                    let trimmedTunnelPort = tunnelPortString.trimmingCharacters(in: .whitespacesAndNewlines)
                    let validatedTunnelPort: UInt16? = {
                        guard let parsed = Int(trimmedTunnelPort), parsed >= 1024, parsed <= 65535 else {
                            return nil
                        }
                        return UInt16(parsed)
                    }()

                    VStack(alignment: .leading, spacing: 5) {
                        Text("SSH PORT FORWARDING (XEM WEB VPS TRÊN SAFARI)")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))

                        HStack(spacing: 6) {
                            TextField("Cổng (1024-65535)", text: $tunnelPortString)
                                .keyboardType(.numberPad)
                                .font(.system(size: 12, design: .monospaced))
                                .padding(6)
                                .background(Color(hex: palette.editorBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(6)

                            Button("Forward") {
                                StudioKeyboardDismiss.dismiss()
                                guard !vaultService.isLocked, sshService.isConnected else { return }
                                if let p = validatedTunnelPort {
                                    sshService.startLocalPortForward(localPort: p, remotePort: p)
                                } else {
                                    sshService.statusMessage = preferences.tr(
                                        "Cổng cục bộ phải từ 1024 đến 65535.",
                                        "Local port must be between 1024 and 65535."
                                    )
                                }
                            }
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.cyan.opacity(0.85))
                            .foregroundColor(.black)
                            .cornerRadius(6)
                            .disabled(vaultService.isLocked || !sshService.isConnected || validatedTunnelPort == nil)
                            .opacity((vaultService.isLocked || !sshService.isConnected || validatedTunnelPort == nil) ? 0.55 : 1.0)
                        }

                        if !trimmedTunnelPort.isEmpty && validatedTunnelPort == nil {
                            Text(preferences.tr("Cổng cục bộ hợp lệ: 1024 – 65535", "Valid local port: 1024 – 65535"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundColor(.orange)
                        }

                        ForEach(sshService.activeTunnels) { t in
                            HStack {
                                Text("localhost:\(t.localPort) ⇄ VPS:\(t.remotePort)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(palette.isDark ? .cyan : .blue)
                                Spacer()
                                Button("Safari") {
                                    guard sshService.isConnected, !BiometricVaultService.shared.isLocked else { return }
                                    if preferences.keepServerInBackground {
                                        AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(true)
                                    }
                                    if let u = URL(string: "http://localhost:\(t.localPort)") {
                                        UIApplication.shared.open(u)
                                    }
                                }
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.green)
                                .disabled(!sshService.isConnected || vaultService.isLocked)

                                Button {
                                    guard !vaultService.isLocked else { return }
                                    sshService.stopLocalPortForward(localPort: t.localPort)
                                    if sshService.activeTunnels.isEmpty || !sshService.isConnected {
                                        AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                                    }
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundColor(.red)
                                }
                                .disabled(vaultService.isLocked)
                            }
                        }
                    }

                    Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                    IDEActionButton(prominence: .secondary, tint: .green, compact: true) {
                        guard !vaultService.isLocked, sshService.isConnected, !sshService.isMountingRemoteProject else { return }
                        Task {
                            if await sshService.mountRemoteProjectDirectory(
                                remotePath: sshService.currentRemoteDirectory,
                                into: workspace
                            ) != nil {
                                guard !vaultService.isLocked else { return }
                                onCloseDrawer()
                            }
                        }
                    } label: {
                        Image(systemName: "folder.fill")
                        Text(sshService.isMountingRemoteProject
                             ? preferences.tr("Đang gắn dự án từ VPS...", "Mounting VPS project...")
                             : preferences.tr("Mở Thư Mục VPS Này Làm Dự Án (0 Upload)", "Open This VPS Folder as Project (0 Upload)"))
                    }
                    .disabled(vaultService.isLocked || !sshService.isConnected || sshService.isMountingRemoteProject)

                    // Live SFTP File Browser
                    let isSFTPDisabled = vaultService.isLocked || !sshService.isConnected || isRunningSFTPAction
                    HStack {
                        Button {
                            guard !isSFTPDisabled else { return }
                            isRunningSFTPAction = true
                            Task {
                                defer { isRunningSFTPAction = false }
                                await sshService.navigateUpRemoteDirectory()
                            }
                        } label: {
                            Image(systemName: "arrow.up.doc").font(.system(size: 12)).foregroundColor(Color(hex: palette.accent))
                        }
                        .disabled(isSFTPDisabled)
                        Text(sshService.currentRemoteDirectory)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            guard !isSFTPDisabled else { return }
                            remoteNewName = ""
                            showNewRemoteFileAlert = true
                        } label: {
                            Image(systemName: "doc.badge.plus").font(.system(size: 12)).foregroundColor(Color(hex: palette.foreground))
                        }
                        .disabled(isSFTPDisabled)
                        Button {
                            guard !isSFTPDisabled else { return }
                            remoteNewName = ""
                            showNewRemoteFolderAlert = true
                        } label: {
                            Image(systemName: "folder.badge.plus").font(.system(size: 12)).foregroundColor(Color(hex: palette.foreground))
                        }
                        .disabled(isSFTPDisabled)
                        Button {
                            guard !isSFTPDisabled else { return }
                            isRunningSFTPAction = true
                            Task {
                                defer { isRunningSFTPAction = false }
                                await sshService.refreshRemoteDirectory()
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 11.5)).foregroundColor(Color(hex: palette.gutterForeground))
                        }
                        .disabled(isSFTPDisabled)
                    }

                    ForEach(sshService.remoteEntries) { entry in
                        Button {
                            guard !isSFTPDisabled else { return }
                            isRunningSFTPAction = true
                            if entry.isDirectory {
                                Task {
                                    defer { isRunningSFTPAction = false }
                                    await sshService.refreshRemoteDirectory(at: entry.fullPath)
                                }
                            } else {
                                Task {
                                    defer { isRunningSFTPAction = false }
                                    if let localMirror = await sshService.downloadRemoteFileToLocalCache(remotePath: entry.fullPath) {
                                        guard !vaultService.isLocked else { return }
                                        workspace.openFile(at: localMirror)
                                        onCloseDrawer()
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if entry.isDirectory {
                                    Image(systemName: "folder")
                                        .symbolRenderingMode(.hierarchical)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundColor(Color(hex: palette.accent))
                                } else {
                                    FileLanguageIconView(language: CodeLanguage.detect(from: URL(fileURLWithPath: entry.name)), size: 12)
                                }
                                Text(entry.name)
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                        .disabled(isSFTPDisabled)
                        .contextMenu {
                            Button(role: .destructive) {
                                guard !vaultService.isLocked, sshService.isConnected, !isRunningSFTPAction else { return }
                                isRunningSFTPAction = true
                                Task {
                                    defer { isRunningSFTPAction = false }
                                    await sshService.deleteRemoteItem(entry)
                                }
                            } label: {
                                Label("Xóa trên VPS", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
        .studioTapToDismissKeyboard()
    }
}
