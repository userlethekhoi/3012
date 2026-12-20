import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

extension DevOpsCloudStudioSheet {
    // MARK: - TAB 4: SFTP Dual-Pane & SSH ProxyJump (#29)

    var sftpAndProxyJumpTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sshConnectionBanner

                // Pane A: Local Workspace Files (SecretGuard filtered)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(
                            L10n.tr("Workspace cục bộ (\(localWorkspaceFiles.count))", "Local Workspace ({0})", values: ["\(localWorkspaceFiles.count)"]),
                            systemImage: "folder.fill"
                        )
                        .font(.system(size: 13, weight: .bold))
                        Spacer()
                        if excludedSecretCount > 0 {
                            Label(L10n.tr("Đã ẩn \(excludedSecretCount)", "{0} hidden", values: ["\(excludedSecretCount)"]), systemImage: "lock.shield.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.orange)
                        }
                    }

                    if localWorkspaceFiles.isEmpty {
                        Text(L10n.tr("Chưa có tệp nào trong workspace.", "No workspace files found."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(localWorkspaceFiles, id: \.self) { relPath in
                                    HStack(spacing: 6) {
                                        Image(systemName: "doc.text")
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                        Text(relPath)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .lineLimit(1)
                                        Spacer()
                                        Button {
                                            copyToClipboard(relPath, label: "Path")
                                        } label: {
                                            Image(systemName: "doc.on.doc")
                                                .font(.system(size: 11))
                                        }
                                        .buttonStyle(.plain)
                                        .foregroundColor(.secondary)
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                        .frame(maxHeight: 140)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Pane B: Remote VPS SFTP Browser
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L10n.tr("Trình duyệt VPS (ls -la)", "Remote VPS Browser"), systemImage: "server.rack")
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Button {
                            navigateSFTPParent()
                        } label: {
                            Label("..", systemImage: "arrow.turn.left.up")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(!sshService.isConnected || isLoadingSFTP || sftpLoadedPath == "/")

                        Button {
                            listRemoteSFTPDirectory(at: sftpLoadedPath)
                        } label: {
                            if isLoadingSFTP {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(!sshService.isConnected || isLoadingSFTP)
                    }

                    HStack(spacing: 8) {
                        TextField("/var/www", text: $sftpPathInput)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        Button(L10n.tr("Đi tới", "Go")) {
                            listRemoteSFTPDirectory(at: sftpPathInput)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isLoadingSFTP)
                    }

                    if sftpEntries.isEmpty {
                        Text(L10n.tr("Nhấn Đi tới hoặc Làm mới để liệt kê thư mục từ xa.", "Tap Go or Refresh to list the remote directory."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(sftpEntries.prefix(120)) { entry in
                                remoteSFTPRow(entry)
                            }
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Visual 3x3 chmod Editor
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L10n.tr("Chỉnh quyền chmod", "Visual chmod"), systemImage: "lock.shield.fill")
                            .font(.system(size: 13.5, weight: .bold))
                        Spacer()
                        Text("\(chmodPerms.octalString)  (\(chmodPerms.symbolicString))")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.accentColor)
                    }

                    TextField("/var/www/app/script.sh", text: $chmodTargetPath)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                    VStack(spacing: 6) {
                        chmodMatrixRow(title: L10n.tr("Chủ sở hữu", "Owner"), r: $chmodPerms.ownerR, w: $chmodPerms.ownerW, x: $chmodPerms.ownerX)
                        chmodMatrixRow(title: L10n.tr("Nhóm", "Group"), r: $chmodPerms.groupR, w: $chmodPerms.groupW, x: $chmodPerms.groupX)
                        chmodMatrixRow(title: L10n.tr("Khác", "Other"), r: $chmodPerms.otherR, w: $chmodPerms.otherW, x: $chmodPerms.otherX)
                    }

                    HStack {
                        Spacer()
                        Button {
                            let target = SFTPDualPaneCore.normalizeRemotePath(chmodTargetPath)
                            guard SFTPDualPaneCore.buildChmodCommand(remotePath: target, octal: chmodPerms.octalString) != nil else {
                                errorNotice = L10n.tr(
                                    "Đường dẫn từ xa không hợp lệ (không thể chmod `/` hoặc chứa `..`).",
                                    "Invalid remote path (cannot chmod `/` or traverse `..`)."
                                )
                                return
                            }
                            requestConfirmation(.sftpChmod(remotePath: target, octal: chmodPerms.octalString))
                        } label: {
                            Label(L10n.tr("Áp dụng chmod \(chmodPerms.octalString)", "Apply chmod {0}", values: ["\(chmodPerms.octalString)"]), systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isLoadingSFTP)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // SSH ProxyJump Config Generator
                VStack(alignment: .leading, spacing: 10) {
                    Label("SSH ProxyJump (~/.ssh/config)", systemImage: "link")
                        .font(.system(size: 13.5, weight: .bold))

                    HStack(spacing: 8) {
                        TextField(L10n.tr("Bí danh", "Alias"), text: $pjAlias)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField(L10n.tr("Người dùng đích", "Target User"), text: $pjUser)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 8) {
                        TextField(L10n.tr("Máy đích", "Target Host"), text: $pjHost)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("22", text: $pjPortText)
                            .font(.system(size: 12, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                    }

                    HStack(spacing: 8) {
                        TextField(L10n.tr("Người dùng trung gian", "Jump User"), text: $pjJumpUser)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField(L10n.tr("Máy trung gian", "Jump Host"), text: $pjJumpHost)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                        TextField("22", text: $pjJumpPortText)
                            .font(.system(size: 12, design: .monospaced))
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 64)
                    }

                    TextField(L10n.tr("Tệp khóa (tùy chọn, ví dụ ~/.ssh/id_ed25519)", "IdentityFile (optional, e.g. ~/.ssh/id_ed25519)"), text: $pjIdentityFile)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)

                    if renderedProxyJumpConfig.isEmpty {
                        Text(L10n.tr(
                            "Kiểm tra lại thông số Host/User/Port (không chứa khoảng trắng, dấu ngoặc hoặc ký tự điều khiển).",
                            "Check Host/User/Port fields (no whitespace, quotes, or control characters allowed)."
                        ))
                        .font(.system(size: 11.5))
                        .foregroundColor(.orange)
                    } else {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(renderedProxyJumpConfig)
                                .font(.system(size: 11.5, design: .monospaced))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)

                        HStack {
                            Spacer()
                            Button {
                                copyToClipboard(renderedProxyJumpConfig, label: "SSH ProxyJump Config")
                            } label: {
                                Label(L10n.tr("Chép ~/.ssh/config", "Copy Config"), systemImage: "doc.on.doc")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func remoteSFTPRow(_ entry: SFTPEntry) -> some View {
        let base = SFTPDualPaneCore.normalizeRemotePath(sftpLoadedPath)
        let fullPath = base == "/" ? "/\(entry.name)" : "\(base)/\(entry.name)"

        return HStack(spacing: 8) {
            Image(systemName: entry.isDirectory ? "folder.fill" : (entry.isSymlink ? "link" : "doc.text"))
                .foregroundColor(entry.isDirectory ? .accentColor : .secondary)
                .font(.system(size: 13))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(entry.name)
                        .font(.system(size: 12, weight: entry.isDirectory ? .bold : .medium, design: .monospaced))
                        .lineLimit(1)
                    if let target = entry.linkTarget {
                        Text("-> \(target)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Text("\(entry.permissions)  \(DevOpsCloudStudioSheet.formatBytes(entry.sizeBytes))  \(entry.modifiedText)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 4)

            Button {
                chmodTargetPath = fullPath
                if let parsed = ChmodPermissions.fromPermissionString(entry.permissions) {
                    chmodPerms = parsed
                }
            } label: {
                Text("chmod")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundColor(.accentColor)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)

            if entry.isDirectory {
                Button {
                    listRemoteSFTPDirectory(at: fullPath)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(Color(uiColor: .tertiarySystemBackground))
        .cornerRadius(8)
    }

    private func chmodMatrixRow(title: String, r: Binding<Bool>, w: Binding<Bool>, x: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .frame(width: 54, alignment: .leading)
            chmodTogglePill(label: "R (4)", isOn: r)
            chmodTogglePill(label: "W (2)", isOn: w)
            chmodTogglePill(label: "X (1)", isOn: x)
            Spacer(minLength: 0)
        }
    }

    private func chmodTogglePill(label: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundColor(isOn.wrappedValue ? .white : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(isOn.wrappedValue ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
                )
        }
        .buttonStyle(.plain)
    }

    private func navigateSFTPParent() {
        let current = SFTPDualPaneCore.normalizeRemotePath(sftpLoadedPath)
        guard current != "/" else { return }
        let parent = (current as NSString).deletingLastPathComponent
        let nextPath = parent.isEmpty ? "/" : parent
        listRemoteSFTPDirectory(at: nextPath)
    }

    private func listRemoteSFTPDirectory(at rawPath: String) {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        let normalized = SFTPDualPaneCore.normalizeRemotePath(rawPath)
        guard let cmd = SFTPDualPaneCore.buildListDirectoryCommand(remotePath: normalized) else {
            errorNotice = L10n.tr("Đường dẫn thư mục VPS không hợp lệ.", "Invalid remote directory path.")
            return
        }
        sftpRunID &+= 1
        let runID = sftpRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingSFTP = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == sftpRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingSFTP = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) || output.contains("[Process exited with code") {
                errorNotice = output
                return
            }
            sftpLoadedPath = normalized
            sftpPathInput = normalized
            sftpEntries = SFTPDualPaneCore.parseLsLongOutput(output)
            actionNotice = L10n.tr(
                "Đã tải \(sftpEntries.count) mục trong \(normalized).",
                "Loaded {0} item(s) in {1}.", values: ["\(sftpEntries.count)", "\(normalized)"])
        }
    }

    func executeSFTPChmod(remotePath: String, octal: String) {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let cmd = SFTPDualPaneCore.buildChmodCommand(remotePath: remotePath, octal: octal) else {
            errorNotice = L10n.tr("Lệnh chmod không hợp lệ.", "Invalid chmod target or mode.")
            return
        }
        sftpRunID &+= 1
        let runID = sftpRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingSFTP = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == sftpRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingSFTP = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) || output.contains("[Process exited with code") {
                errorNotice = output
                return
            }
            actionNotice = L10n.tr("Đã áp dụng chmod \(octal) cho \(remotePath).", "Applied chmod {0} to {1}.", values: ["\(octal)", "\(remotePath)"])
            listRemoteSFTPDirectory(at: sftpLoadedPath)
        }
    }

    func refreshProxyJumpPreview() {
        guard let port = Int(pjPortText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let jumpPort = Int(pjJumpPortText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            renderedProxyJumpConfig = ""
            return
        }
        let trimmedIdentity = pjIdentityFile.trimmingCharacters(in: .whitespacesAndNewlines)
        let cfg = SSHProxyJumpConfig(
            alias: pjAlias.trimmingCharacters(in: .whitespacesAndNewlines),
            host: pjHost.trimmingCharacters(in: .whitespacesAndNewlines),
            port: port,
            user: pjUser.trimmingCharacters(in: .whitespacesAndNewlines),
            jumpHost: pjJumpHost.trimmingCharacters(in: .whitespacesAndNewlines),
            jumpPort: jumpPort,
            jumpUser: pjJumpUser.trimmingCharacters(in: .whitespacesAndNewlines),
            identityFile: trimmedIdentity.isEmpty ? nil : trimmedIdentity
        )
        renderedProxyJumpConfig = cfg.renderSSHConfigBlock() ?? ""
    }
}
