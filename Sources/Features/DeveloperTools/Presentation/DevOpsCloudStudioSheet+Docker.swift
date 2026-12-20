import Darwin
import Foundation
import Network
import SwiftUI
import UIKit

extension DevOpsCloudStudioSheet {
    // MARK: - TAB 0: Docker & Compose (#25)

    var dockerTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sshConnectionBanner

                // Toolbar + Compose Actions
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.tr("Docker Containers & Compose", "Docker Containers & Compose"))
                            .font(.system(size: 14, weight: .bold))
                        Spacer()
                        Button {
                            refreshDockerContainers()
                        } label: {
                            HStack(spacing: 4) {
                                if isLoadingDocker {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(L10n.tr("Làm mới", "Refresh"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundColor(.accentColor)
                            .cornerRadius(8)
                        }
                        .disabled(!sshService.isConnected || isLoadingDocker)
                    }

                    HStack(spacing: 8) {
                        Text(L10n.tr("Thư mục Compose:", "Compose Dir:"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                        TextField("/srv/app", text: $dockerComposeDir)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 8) {
                        Button {
                            runDockerAction(.composePs, container: nil)
                        } label: {
                            Label("Compose PS", systemImage: "list.bullet")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(!sshService.isConnected || isLoadingDocker)

                        Button {
                            runDockerAction(.composeUp, container: nil)
                        } label: {
                            Label("Compose Up", systemImage: "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!sshService.isConnected || isLoadingDocker)

                        Button {
                            let rawDir = dockerComposeDir.trimmingCharacters(in: .whitespacesAndNewlines)
                            let validatedDir: String?
                            if rawDir.isEmpty {
                                validatedDir = nil
                            } else {
                                let norm = SFTPDualPaneCore.normalizeRemotePath(rawDir)
                                guard SFTPDualPaneCore.isValidRemotePath(norm) else {
                                    errorNotice = L10n.tr(
                                        "Thư mục Compose không hợp lệ (cần đường dẫn tuyệt đối, không chứa `..`).",
                                        "Invalid Compose directory (must be an absolute path without `..`)."
                                    )
                                    return
                                }
                                validatedDir = norm
                            }
                            requestConfirmation(.dockerComposeDown(composeDir: validatedDir))
                        } label: {
                            Label(L10n.tr("Dừng và gỡ", "Down"), systemImage: "stop.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .disabled(!sshService.isConnected || isLoadingDocker)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground))
                .cornerRadius(12)

                // Container Cards
                if dockerContainers.isEmpty {
                    Text(L10n.tr(
                        "Nhấn Làm mới để liệt kê các container Docker đang chạy hoặc đã dừng trên VPS.",
                        "Tap Refresh to list running and stopped Docker containers on your VPS."
                    ))
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                } else {
                    VStack(spacing: 10) {
                        ForEach(dockerContainers) { item in
                            dockerContainerRow(item)
                        }
                    }
                }

                // Compose Output
                if !dockerComposeOutput.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L10n.tr("Đầu ra Docker Compose", "Docker Compose Output"))
                                .font(.system(size: 12.5, weight: .bold))
                            Spacer()
                            Button(L10n.tr("Xóa", "Clear")) {
                                dockerComposeOutput = ""
                            }
                            .font(.system(size: 11.5))
                        }
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(dockerComposeOutput)
                                .font(.system(size: 11.5, design: .monospaced))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color(uiColor: .tertiarySystemBackground))
                        .cornerRadius(8)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .cornerRadius(12)
                }

                // Container Logs Viewer
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.tr("Nhật ký Container", "Container Logs"))
                            .font(.system(size: 13, weight: .bold))
                        if !dockerLogTarget.isEmpty {
                            Text("(\(dockerLogTarget))")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Picker(L10n.tr("Xem cuối", "Tail"), selection: $dockerLogTail) {
                            ForEach(DevOpsCloudStudioSheet.dockerTailOptions, id: \.self) { count in
                                Text(L10n.tr("\(count) dòng", "{0} lines", values: ["\(count)"])).tag(count)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    if dockerLogsOutput.isEmpty {
                        Text(L10n.tr("Chọn nút Logs trên một container để xem tail log mới nhất.", "Tap Logs on any container to view its recent output."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    } else {
                        HStack {
                            Spacer()
                            Button {
                                copyToClipboard(dockerLogsOutput, label: "Docker Logs")
                            } label: {
                                Label(L10n.tr("Chép", "Copy"), systemImage: "doc.on.doc")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            Button(L10n.tr("Xóa", "Clear")) {
                                dockerLogsOutput = ""
                            }
                            .font(.system(size: 11.5))
                        }
                        ScrollView([.horizontal, .vertical], showsIndicators: true) {
                            Text(dockerLogsOutput)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 140, maxHeight: 280)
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

    private func dockerContainerRow(_ item: DockerContainerInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                        Text(item.state.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .foregroundColor(item.isRunning ? .green : .secondary)
                            .background((item.isRunning ? Color.green : Color.gray).opacity(0.16))
                            .cornerRadius(6)
                    }
                    Text("\(item.image) • \(String(item.id.prefix(12)))")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    Text(item.status)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    if !item.ports.isEmpty {
                        Text(item.ports)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.accentColor)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
            }

            HStack(spacing: 8) {
                if item.isRunning {
                    Button {
                        runDockerAction(.restart, container: item.name)
                    } label: {
                        Label(L10n.tr("Khởi động lại", "Restart"), systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoadingDocker)

                    Button {
                        requestConfirmation(.dockerStop(container: item.name))
                    } label: {
                        Label(L10n.tr("Dừng", "Stop"), systemImage: "stop.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(isLoadingDocker)
                } else {
                    Button {
                        runDockerAction(.start, container: item.name)
                    } label: {
                        Label(L10n.tr("Bắt đầu", "Start"), systemImage: "play.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoadingDocker)
                }

                Button {
                    dockerLogTarget = item.name
                    runDockerAction(.logs(tail: dockerLogTail), container: item.name)
                } label: {
                    Label(L10n.tr("Nhật ký", "Logs"), systemImage: "doc.text")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .disabled(isLoadingDocker)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground))
        .cornerRadius(12)
    }

    private func refreshDockerContainers() {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        dockerRunID &+= 1
        let runID = dockerRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingDocker = true
        errorNotice = nil

        Task {
            let cmd = DockerOutputParser.buildListContainersCommand()
            let output = await sshService.executeCommandOnVPS(cmd)
            guard runID == dockerRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingDocker = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }
            let parsed = DockerOutputParser.parseContainers(output)
            dockerContainers = parsed
            if parsed.isEmpty && output.lowercased().contains("cannot connect") {
                errorNotice = output
            } else {
                actionNotice = L10n.tr(
                    "Tìm thấy \(parsed.count) container Docker.",
                    "Loaded {0} Docker container(s).", values: ["\(parsed.count)"])
            }
        }
    }

    func runDockerAction(
        _ action: DockerAction,
        container: String?,
        overrideComposeDir: String? = nil
    ) {
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
            return
        }
        guard let baseCmd = DockerOutputParser.buildContainerActionCommand(action: action, container: container) else {
            errorNotice = L10n.tr("Tên container Docker không hợp lệ.", "Invalid Docker container name or ID.")
            return
        }

        let finalCmd: String
        switch action {
        case .composePs, .composeUp, .composeDown:
            let rawDir = (overrideComposeDir ?? dockerComposeDir).trimmingCharacters(in: .whitespacesAndNewlines)
            if rawDir.isEmpty {
                finalCmd = baseCmd
            } else {
                let normalizedDir = SFTPDualPaneCore.normalizeRemotePath(rawDir)
                guard SFTPDualPaneCore.isValidRemotePath(normalizedDir) else {
                    errorNotice = L10n.tr(
                        "Thư mục Compose không hợp lệ (cần đường dẫn tuyệt đối, không chứa `..`).",
                        "Invalid Compose directory (must be an absolute path without `..`)."
                    )
                    return
                }
                finalCmd = "cd \(SSHWorkspaceService.shellQuote(normalizedDir)) && \(baseCmd)"
            }
        default:
            finalCmd = baseCmd
        }

        dockerRunID &+= 1
        let runID = dockerRunID
        let capturedEpoch = sshService.connectionEpoch
        let capturedRoot = workspace.rootURL.standardizedFileURL
        isLoadingDocker = true
        errorNotice = nil

        Task {
            let output = await sshService.executeCommandOnVPS(finalCmd)
            guard runID == dockerRunID,
                  capturedEpoch == sshService.connectionEpoch,
                  capturedRoot == workspace.rootURL.standardizedFileURL else {
                return
            }
            isLoadingDocker = false
            if DevOpsCloudStudioSheet.isSSHErrorOutput(output) {
                errorNotice = output
                return
            }

            switch action {
            case .logs:
                dockerLogsOutput = output.isEmpty ? "(No log output)" : output
                actionNotice = L10n.tr("Đã tải nhật ký container.", "Fetched container logs.")
            case .composePs, .composeUp, .composeDown:
                dockerComposeOutput = output.isEmpty ? "(Completed with empty output)" : output
                if output.contains("[Process exited with code") {
                    errorNotice = output
                } else {
                    actionNotice = L10n.tr("Đã thực thi lệnh Docker Compose.", "Docker Compose command completed.")
                    if action == .composeUp || action == .composeDown {
                        refreshDockerContainers()
                    }
                }
            case .start, .stop, .restart:
                if output.contains("[Process exited with code") {
                    errorNotice = output
                } else {
                    actionNotice = output.isEmpty
                        ? L10n.tr("Đã thực thi thao tác container.", "Container action succeeded.")
                        : output
                    refreshDockerContainers()
                }
            }
        }
    }
}
