import Darwin
import Foundation
import SwiftUI
import UIKit

extension DebugTestOpsSheet {
    // MARK: - Tab 2: Live Structured Log Tail (#23)

    @ViewBuilder
    var liveLogTailTab: some View {
        let isRemoteMode = logMode != .offlinePaste
        let canFetchRemote = isRemoteMode && cachedLogTargetValid

        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Source & Target Configuration Card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label(L10n.tr("Luồng Nhật ký Cấu trúc", "Live Structured Log Tail"), systemImage: "terminal")
                                .font(.system(size: 13.5, weight: .semibold))
                            Spacer()
                            Picker(L10n.tr("Mã nguồn", "Source"), selection: $logMode) {
                                ForEach(LogInputMode.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .pickerStyle(.menu)
                        }

                        if isRemoteMode {
                            HStack(spacing: 8) {
                                TextField(logTargetPlaceholder, text: $logTargetInput)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled(true)

                                Picker(L10n.tr("Dòng", "Lines"), selection: $logTailLines) {
                                    ForEach(Self.tailLineChoices, id: \.self) { count in
                                        Text("\(count)L").tag(count)
                                    }
                                }
                                .pickerStyle(.menu)
                                .frame(width: 72)
                            }

                            if !logTargetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !canFetchRemote {
                                Text(logTargetValidationErrorText)
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                            }

                            HStack(spacing: 10) {
                                Button {
                                    logFetchTask?.cancel()
                                    logFetchTask = Task { @MainActor in
                                        await fetchLogsOnce()
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        if isFetchingLogs {
                                            ProgressView()
                                        } else {
                                            Image(systemName: "arrow.clockwise")
                                        }
                                        Text(L10n.tr("Tải ngay", "Fetch Now"))
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(!canFetchRemote || isFetchingLogs)

                                Toggle(isOn: $isAutoPollingLogs) {
                                    Text(L10n.tr("Tự cập nhật (4s)", "Auto-Poll (4s)"))
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .tint(.green)
                                .disabled(!canFetchRemote && !isAutoPollingLogs)
                            }
                        } else {
                            TextEditor(text: $logOfflinePasteText)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(minHeight: 90, maxHeight: 140)
                                .padding(4)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)

                            Button {
                                allLogEntries = StructuredLogParserCore.parseLines(logOfflinePasteText, maxEntries: 2000)
                                recomputeFilteredLogs()
                                errorNotice = nil
                                actionNotice = L10n.tr(
                                    "Đã phân tích \(allLogEntries.count) dòng nhật ký.",
                                    "Parsed {0} structured log entries.", values: ["\(allLogEntries.count)"])
                            } label: {
                                Label(L10n.tr("Phân tích Log", "Parse Logs"), systemImage: "magnifyingglass")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(logOfflinePasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)

                    // Filter Bar Card
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.secondary)
                            TextField(L10n.tr("Tìm theo nội dung, service hoặc key=value…", "Filter by message, service, or field…"), text: $logSearchQuery)
                                .font(.system(size: 12.5))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                            if !logSearchQuery.isEmpty {
                                Button {
                                    logSearchQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(Array(Self.filterLogLevels.enumerated()), id: \.offset) { _, lvl in
                                    let active = selectedMinLogLevel == lvl
                                    Button {
                                        selectedMinLogLevel = lvl
                                    } label: {
                                        Text(lvl?.label ?? "ALL")
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(active ? logLevelColor(lvl ?? .info) : Color(uiColor: .tertiarySystemGroupedBackground))
                                            .foregroundColor(active ? .white : .primary)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        HStack {
                            Toggle(isOn: $logOnlyJSON) {
                                Text(L10n.tr("Chỉ hiện dòng JSON", "JSON Only"))
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .tint(.blue)
                            Spacer()
                            Text("\(filteredLogEntries.count)/\(allLogEntries.count)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)

                    // Entries List
                    if filteredLogEntries.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "terminal")
                                .font(.system(size: 28))
                                .foregroundColor(.secondary)
                            Text(L10n.tr("Chưa có dòng log nào để hiển thị.", "No log entries to display."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(filteredLogEntries) { entry in
                                structuredLogRow(entry)
                            }
                        }
                    }
                }
                .padding(12)
            }
        }
    }

    private var logTargetPlaceholder: String {
        switch logMode {
        case .docker: return L10n.tr("Tên container Docker (vd: api-server)", "Docker container (e.g. api-server)")
        case .journalctl: return L10n.tr("Tên service systemd (vd: nginx.service)", "Systemd unit (e.g. nginx.service)")
        case .pm2: return L10n.tr("Tên app PM2 (vd: web-app)", "PM2 app name (e.g. web-app)")
        case .workspaceFile: return L10n.tr("Đường dẫn file log (vd: logs/app.log)", "Relative log path (e.g. logs/app.log)")
        case .offlinePaste: return ""
        }
    }

    private var logTargetValidationErrorText: String {
        if !sshService.isConnected {
            return L10n.tr("Chưa kết nối SSH VPS.", "Not connected to SSH VPS.")
        }
        if logMode == .workspaceFile {
            if boundRemoteDirectory == nil {
                return L10n.tr("Cần mount workspace qua SSH VPS để đọc tệp log workspace.", "Mount workspace over SSH VPS to tail a workspace file.")
            }
            return L10n.tr("Đường dẫn tệp bị SecretGuard chặn, là symlink, hoặc không hợp lệ.", "File path is blocked by SecretGuard, a symbolic link, or invalid.")
        }
        return L10n.tr("Tên service/container chỉ cho phép [A-Za-z0-9_.:@-] và không bắt đầu bằng '-'.", "Service/container name must match [A-Za-z0-9_.:@-] and cannot start with '-'.")
    }

    @ViewBuilder
    private func structuredLogRow(_ entry: StructuredLogEntry) -> some View {
        let isExpanded = expandedLogIDs.contains(entry.id)
        let color = logLevelColor(entry.level)

        VStack(alignment: .leading, spacing: 6) {
            Button {
                if isExpanded {
                    expandedLogIDs.remove(entry.id)
                } else {
                    expandedLogIDs.insert(entry.id)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.level.label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(color.opacity(0.18))
                            .foregroundColor(color)
                            .clipShape(Capsule())

                        if entry.isJSON {
                            Text("JSON")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.purple.opacity(0.16))
                                .foregroundColor(.purple)
                                .clipShape(Capsule())
                        }

                        if let svc = entry.service, !svc.isEmpty {
                            Text(svc)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(.blue)
                                .lineLimit(1)
                        }

                        Spacer()

                        if let ts = entry.timestamp, !ts.isEmpty {
                            Text(ts)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text(entry.message)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(isExpanded ? 12 : 3)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                if !entry.fields.isEmpty {
                    let sortedKeys = entry.fields.keys.sorted()
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(sortedKeys, id: \.self) { key in
                            HStack(alignment: .top, spacing: 6) {
                                Text(key)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(.purple)
                                Text(entry.fields[key] ?? "")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(7)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(6)
                }

                HStack {
                    Button {
                        UIPasteboard.general.string = entry.rawLine
                        actionNotice = L10n.tr("Đã sao chép dòng log.", "Copied raw log line.")
                    } label: {
                        Label(L10n.tr("Copy dòng gốc", "Copy Raw"), systemImage: "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Spacer()
                }
            }
        }
        .padding(9)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(9)
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(color.opacity(0.28), lineWidth: 1)
        )
    }

    private func logLevelColor(_ level: StructuredLogLevel) -> Color {
        switch level {
        case .fatal, .error: return .red
        case .warn: return .orange
        case .info: return .blue
        case .debug: return .green
        case .trace, .unknown: return .secondary
        }
    }

    func startLogAutoPolling() {
        logPollTask?.cancel()
        guard selectedTab == .logs, logMode != .offlinePaste, sshService.isConnected else {
            isAutoPollingLogs = false
            return
        }
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        logPollTask = Task { @MainActor in
            while !Task.isCancelled && isAutoPollingLogs {
                guard selectedTab == .logs,
                      WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                      sshService.connectionEpoch == capturedEpoch,
                      sshService.isConnected,
                      logMode != .offlinePaste else {
                    isAutoPollingLogs = false
                    break
                }
                await fetchLogsOnce(silentNotice: true)
                guard !Task.isCancelled && isAutoPollingLogs else { break }
                do {
                    try await Task.sleep(nanoseconds: 4_000_000_000)
                } catch {
                    break
                }
            }
        }
    }

    func stopLogAutoPolling() {
        logPollTask?.cancel()
        logPollTask = nil
        if isAutoPollingLogs {
            isAutoPollingLogs = false
        }
    }

    private func fetchLogsOnce(silentNotice: Bool = false) async {
        guard let remoteSource = logMode.remoteSource else {
            stopLogAutoPolling()
            return
        }
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH VPS.", "Not connected to SSH VPS.")
            stopLogAutoPolling()
            return
        }

        let trimmedTarget = logTargetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var effectiveTarget = trimmedTarget
        var remotePrefixDir: String? = nil

        if remoteSource == .workspaceFile {
            guard let remoteDir = boundRemoteDirectory else {
                errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để đọc tệp log workspace.", "Mount workspace over SSH VPS to tail a workspace file.")
                stopLogAutoPolling()
                return
            }
            guard let validated = validatedRelativeTarget(trimmedTarget) else {
                errorNotice = L10n.tr("SecretGuard hoặc kiểm tra symlink đã chặn tệp này.", "Blocked by SecretGuard or symbolic link validation.")
                stopLogAutoPolling()
                return
            }
            effectiveTarget = validated.relativePath
            remotePrefixDir = remoteDir
        }

        guard let cmd = StructuredLogParserCore.buildRemoteLogTailCommand(
            source: remoteSource,
            targetName: effectiveTarget,
            lines: logTailLines
        ) else {
            errorNotice = L10n.tr("Tên nguồn log không hợp lệ.", "Invalid log target name.")
            stopLogAutoPolling()
            return
        }

        logTailRunID &+= 1
        let runID = logTailRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        isFetchingLogs = true
        if !silentNotice { errorNotice = nil }
        defer {
            if logTailRunID == runID {
                isFetchingLogs = false
                logFetchTask = nil
            }
        }

        let fullCommand: String
        if let remotePrefixDir {
            fullCommand = "cd \(SSHWorkspaceService.shellQuote(remotePrefixDir)) && (\(cmd))"
        } else {
            fullCommand = cmd
        }

        let output = await sshService.executeCommandOnVPS(fullCommand)

        guard !Task.isCancelled,
              logTailRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            stopLogAutoPolling()
            return
        }

        allLogEntries = StructuredLogParserCore.parseLines(output, maxEntries: 2000)
        recomputeFilteredLogs()
        if !silentNotice {
            actionNotice = L10n.tr(
                "Đã tải \(allLogEntries.count) dòng log từ \(logMode.displayName).",
                "Fetched {0} log lines from {1}.", values: ["\(allLogEntries.count)", "\(logMode.displayName)"])
        }
    }
}
