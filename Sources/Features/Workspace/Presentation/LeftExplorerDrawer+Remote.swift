import SwiftUI
import UIKit

extension LeftExplorerDrawer {
    // MARK: - 4. Remote SSH, SFTP & Port Tunneling Section (Phase 3)
    @ViewBuilder
    func remoteSSHSection(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Label(sshService.statusMessage, systemImage: sshService.isConnected ? "checkmark.circle" : "network")
                    .font(.system(size: 13))
                    .foregroundColor(sshService.isConnected ? .green : Color(hex: palette.foreground))
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: palette.currentLineBackground))
                    .cornerRadius(6)

                // Saved Hosts + Add Button
                HStack {
                    Text(L10n.tr("DANH SÁCH VPS", "VPS list"))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    Spacer()
                    Button {
                        guard !vaultService.isLocked else { return }
                        draftVPS = VPSHostProfile()
                        draftVPSPassword = ""
                        showAddVPSSheet = true
                    } label: {
                        Label(L10n.tr("Thêm VPS", "Add VPS"), systemImage: "plus.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Color(hex: palette.accent))
                    }
                    .disabled(vaultService.isLocked)
                }

                if sshService.savedProfiles.isEmpty {
                    Text(L10n.tr("Chưa lưu máy chủ nào", "No saved hosts", zh: "没有已保存的主机", ja: "保存されたホストはありません", ko: "저장된 호스트 없음", ru: "Нет сохранённых серверов", es: "Sin servidores guardados"))
                        .font(.subheadline).foregroundColor(Color(hex: palette.gutterForeground))
                }
                if sshService.isConnecting {
                    ProgressView().frame(maxWidth: .infinity)
                }
                ForEach(sshService.savedProfiles) { prof in
                    let active = (sshService.connectedProfile?.id == prof.id)
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(prof.label.isEmpty ? prof.host : prof.label, systemImage: active ? "checkmark.circle.fill" : "server.rack")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(Color(hex: palette.foreground))
                            Text("\(prof.username)@\(prof.host):\(prof.port)")
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                        }
                        if active {
                            Button(L10n.tr("Ngắt", "Disconnect")) {
                                guard !vaultService.isLocked, !sshService.isConnecting else { return }
                                Task {
                                    await sshService.disconnect()
                                    appInteractions.keepTunnelAlive(false)
                                }
                            }
                            .font(.system(size: 13, weight: .bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundColor(.red)
                            .disabled(vaultService.isLocked || sshService.isConnecting)
                        } else {
                            Button(preferences.tr("Kết nối", "Connect")) {
                                guard !vaultService.isLocked, !sshService.isConnecting else { return }
                                Task { await sshService.connect(to: prof) }
                            }
                            .font(.system(size: 13, weight: .bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color(hex: palette.foreground))
                            .foregroundColor(Color(hex: palette.editorBackground))
                            .cornerRadius(5)
                            .disabled(vaultService.isLocked || sshService.isConnecting)
                        }
                    }
                    .padding(12)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(12)
                    .contextMenu {
                        Button(role: .destructive) {
                            guard !vaultService.isLocked else { return }
                            pendingHostRemoval = prof
                        } label: {
                            Label(L10n.tr("Xóa VPS này", "Delete this VPS"), systemImage: "trash")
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
                            isProvisionBusy ? L10n.tr("Đang cài g++/python3/node trên VPS...", "Installing g++/python3/node on VPS…") : L10n.tr("1-Click Cài C++/Python/Node cho VPS", "Install C++, Python and Node on VPS"),
                            systemImage: "wrench.and.screwdriver"
                        )
                        .font(.system(size: 13, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(6)
                    }
                    .disabled(vaultService.isLocked || !sshService.isConnected || isProvisionBusy)
                    .opacity((vaultService.isLocked || !sshService.isConnected || isProvisionBusy) ? 0.55 : 1.0)

                    if let prov = provisionOutputText {
                        Text(prov)
                            .font(.system(size: 13, design: .monospaced))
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
                        Text(L10n.tr("SSH PORT FORWARDING (XEM WEB VPS TRÊN SAFARI)", "SSH port forwarding for Safari"))
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))

                        HStack(spacing: 6) {
                            TextField(L10n.tr("Cổng (1024-65535)", "Port (1024–65535)"), text: $tunnelPortString)
                                .keyboardType(.numberPad)
                                .font(.system(size: 15, design: .monospaced))
                                .padding(6)
                                .background(Color(hex: palette.editorBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(6)

                            Button(L10n.tr("Chuyển tiếp", "Forward")) {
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
                            .font(.system(size: 13, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(6)
                            .disabled(vaultService.isLocked || !sshService.isConnected || validatedTunnelPort == nil)
                            .opacity((vaultService.isLocked || !sshService.isConnected || validatedTunnelPort == nil) ? 0.55 : 1.0)
                        }

                        if !trimmedTunnelPort.isEmpty && validatedTunnelPort == nil {
                            Text(preferences.tr("Cổng cục bộ hợp lệ: 1024 – 65535", "Valid local port: 1024 – 65535"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.orange)
                        }

                        ForEach(sshService.activeTunnels) { t in
                            HStack {
                                Text("localhost:\(t.localPort) ⇄ VPS:\(t.remotePort)")
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundColor(palette.isDark ? .cyan : .blue)
                                Spacer()
                                Button("Safari") {
                                    guard sshService.isConnected, !appInteractions.isLocked() else { return }
                                    if preferences.keepServerInBackground {
                                        appInteractions.keepTunnelAlive(true)
                                    }
                                    if let u = URL(string: "http://localhost:\(t.localPort)") {
                                        UIApplication.shared.open(u)
                                    }
                                }
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.green)
                                .disabled(!sshService.isConnected || vaultService.isLocked)

                                Button {
                                    guard !vaultService.isLocked else { return }
                                    sshService.stopLocalPortForward(localPort: t.localPort)
                                    if sshService.activeTunnels.isEmpty || !sshService.isConnected {
                                        appInteractions.keepTunnelAlive(false)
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
                    Text(sshService.currentRemoteDirectory)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(2).truncationMode(.middle)
                    HStack(spacing: 8) {
                        Button {
                            guard !isSFTPDisabled else { return }
                            isRunningSFTPAction = true
                            Task {
                                defer { isRunningSFTPAction = false }
                                await sshService.navigateUpRemoteDirectory()
                            }
                        } label: {
                            Image(systemName: "arrow.up.doc").font(.system(size: 15)).foregroundColor(Color(hex: palette.accent))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                                .accessibilityLabel(L10n.tr("Thư mục cha", "Parent folder", zh: "上级文件夹", ja: "親フォルダ", ko: "상위 폴더", ru: "Родительская папка", es: "Carpeta superior"))
                        }
                        .disabled(isSFTPDisabled)
                        Button {
                            guard !isSFTPDisabled else { return }
                            remoteNewName = ""
                            showNewRemoteFileAlert = true
                        } label: {
                            Image(systemName: "doc.badge.plus").font(.system(size: 15)).foregroundColor(Color(hex: palette.foreground))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                                .accessibilityLabel(L10n.tr("Tệp mới", "New file", zh: "新建文件", ja: "新規ファイル", ko: "새 파일", ru: "Новый файл", es: "Archivo nuevo"))
                        }
                        .disabled(isSFTPDisabled)
                        Button {
                            guard !isSFTPDisabled else { return }
                            remoteNewName = ""
                            showNewRemoteFolderAlert = true
                        } label: {
                            Image(systemName: "folder.badge.plus").font(.system(size: 15)).foregroundColor(Color(hex: palette.foreground))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                                .accessibilityLabel(L10n.tr("Thư mục mới", "New folder", zh: "新建文件夹", ja: "新規フォルダ", ko: "새 폴더", ru: "Новая папка", es: "Nueva carpeta"))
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
                            Image(systemName: "arrow.clockwise").font(.system(size: 13)).foregroundColor(Color(hex: palette.gutterForeground))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                                .accessibilityLabel(L10n.tr("Làm mới", "Refresh", zh: "刷新", ja: "更新", ko: "새로 고침", ru: "Обновить", es: "Actualizar"))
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
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundColor(Color(hex: palette.accent))
                                } else {
                                    FileLanguageIconView(language: CodeLanguage.detect(from: URL(fileURLWithPath: entry.name)), size: 12)
                                }
                                Text(entry.name).truncationMode(.middle)
                                    .font(.system(size: 15))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .lineLimit(1)
                                Spacer()
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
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
                                Label(L10n.tr("Xóa trên VPS", "Delete on VPS"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
        .studioTapToDismissKeyboard()
        .alert(item: $pendingHostRemoval) { host in
            hostRemovalAlert(host) {
                guard !vaultService.isLocked, sshService.savedProfiles.contains(host) else { return }
                sshService.deleteProfile(host)
            }
        }
    }
}
