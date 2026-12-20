import Darwin
import Foundation
import SwiftUI
import UIKit

extension DebugTestOpsSheet {
    // MARK: - Tab 0: Visual Debugging (DAP) (#21)

    @ViewBuilder
    var dapDebugTab: some View {
        let hasSSHMount = boundRemoteDirectory != nil

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Active file & SSH status card
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "ant.fill")
                            .foregroundColor(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Phiên gỡ lỗi DAP / Remote Snapshot", "DAP & Remote Debug Snapshot"))
                                .font(.system(size: 13.5, weight: .semibold))
                            if let activePath = cachedActiveDebugPath {
                                Text(activePath)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundColor(.blue)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            } else if let blockReason = cachedActiveDebugBlockReason {
                                Text(blockReason)
                                    .font(.caption)
                                    .foregroundColor(.orange)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                    }

                    Picker(L10n.tr("Ngôn ngữ", "Language"), selection: $debugLanguage) {
                        ForEach(Self.debugLanguageOptions, id: \.id) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        Button {
                            debugTask?.cancel()
                            debugTask = Task { @MainActor in
                                await runRemoteDebugSnapshot()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isRunningDebug {
                                    ProgressView()
                                } else {
                                    Image(systemName: "play.fill")
                                }
                                Text(L10n.tr("Chụp Debug qua SSH", "Run Remote Debug Snapshot"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningDebug || cachedActiveDebugPath == nil || !hasSSHMount)

                        Button {
                            showDebugOfflinePaste.toggle()
                        } label: {
                            Label(L10n.tr("Offline", "Offline"), systemImage: "doc.text")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    if !hasSSHMount {
                        Text(L10n.tr(
                            "Mount workspace qua SSH VPS để chạy gỡ lỗi từ xa, hoặc dùng chế độ dán Offline DAP/GDB.",
                            "Mount this workspace via SSH VPS for remote debugging, or use Offline DAP/GDB Inspector."
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Breakpoints card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(
                            L10n.tr("Điểm dừng (\(breakpoints.count))", "Breakpoints ({0})", values: ["\(breakpoints.count)"]),
                            systemImage: "circle.fill"
                        )
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.red)
                        Spacer()
                        if !breakpoints.isEmpty {
                            Button(L10n.tr("Xóa hết", "Clear")) {
                                breakpoints = []
                            }
                            .font(.caption)
                            .foregroundColor(.red)
                        }
                    }

                    HStack(spacing: 8) {
                        TextField(L10n.tr("Dòng", "Line"), text: $newBreakpointLineText)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                            .frame(width: 72)

                        TextField(L10n.tr("Điều kiện (tùy chọn, vd: i == 5)", "Condition (optional, e.g. i == 5)"), text: $newBreakpointCondition)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)

                        Button {
                            addBreakpointForActiveFile()
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 20))
                        }
                        .disabled(cachedActiveDebugPath == nil)
                    }

                    if breakpoints.isEmpty {
                        Text(L10n.tr("Chưa đặt breakpoint nào. Nếu để trống sẽ dừng ở đầu hàm chính.", "No breakpoints configured. If empty, debug snapshot stops at entry."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(breakpoints) { bp in
                            HStack(spacing: 8) {
                                Button {
                                    toggleBreakpoint(bp)
                                } label: {
                                    Image(systemName: bp.enabled ? "circle.fill" : "minus.circle.fill")
                                        .foregroundColor(bp.enabled ? .red : .secondary)
                                        .font(.system(size: 13))
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(bp.relativePath):\(bp.line)")
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundColor(bp.enabled ? .primary : .secondary)
                                    if let cond = bp.condition, !cond.isEmpty {
                                        Text("if \(cond)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(.orange)
                                    }
                                }

                                Spacer()

                                Button {
                                    safeJumpToWorkspaceLocation(rawPath: bp.relativePath, line: bp.line)
                                } label: {
                                    Image(systemName: "arrow.right.circle.fill")
                                        .foregroundColor(.blue)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    removeBreakpoint(bp)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Offline DAP / GDB Output Inspector
                if showDebugOfflinePaste {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("Dán gói DAP Frame / JSON hoặc kết quả GDB", "Paste DAP Frames / JSON or GDB Output"))
                            .font(.system(size: 13, weight: .semibold))

                        TextEditor(text: $debugOfflinePasteText)
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(minHeight: 96, maxHeight: 150)
                            .padding(4)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        HStack {
                            Button {
                                parseOfflineDebugPaste()
                            } label: {
                                Label(L10n.tr("Phân tích Snapshot", "Inspect Snapshot"), systemImage: "magnifyingglass")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(debugOfflinePasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Button(L10n.tr("Xóa", "Clear")) {
                                debugOfflinePasteText = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Call Stack Card
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        L10n.tr("Ngăn xếp lời gọi (\(debugFrames.count))", "Call Stack ({0})", values: ["\(debugFrames.count)"]),
                        systemImage: "list.bullet.rectangle"
                    )
                    .font(.system(size: 13.5, weight: .semibold))

                    if debugFrames.isEmpty {
                        Text(L10n.tr("Chưa có khung ngăn xếp nào.", "No stack frames captured yet."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(debugFrames.enumerated()), id: \.offset) { _, frame in
                            Button {
                                safeJumpToWorkspaceLocation(rawPath: frame.sourcePath, line: frame.line)
                            } label: {
                                HStack(spacing: 8) {
                                    Text("#\(frame.id)")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundColor(.blue)
                                        .frame(width: 28, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(frame.name)
                                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        if let src = frame.sourcePath {
                                            Text("\(src):\(frame.line)")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    Spacer()
                                    if frame.sourcePath != nil {
                                        Image(systemName: "arrow.right.circle.fill")
                                            .font(.system(size: 13))
                                            .foregroundColor(.blue)
                                    }
                                }
                                .padding(8)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Local Variables Card
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        L10n.tr("Biến cục bộ (\(debugVariables.count))", "Local Variables ({0})", values: ["\(debugVariables.count)"]),
                        systemImage: "slider.horizontal.3"
                    )
                    .font(.system(size: 13.5, weight: .semibold))

                    if debugVariables.isEmpty {
                        Text(L10n.tr("Chưa có biến cục bộ nào.", "No local variables captured yet."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(debugVariables.enumerated()), id: \.offset) { _, variable in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(variable.name)
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundColor(.purple)
                                    if let typeName = variable.typeName, !typeName.isEmpty {
                                        Text(typeName)
                                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.blue.opacity(0.14))
                                            .foregroundColor(.blue)
                                            .clipShape(Capsule())
                                    }
                                    Spacer()
                                }
                                Text(variable.value)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .textSelection(.enabled)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if !debugRawOutput.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Nhật ký Debug gốc", "Raw Debug Output"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(String(debugRawOutput.prefix(6000)))
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(8)
                        }
                        .frame(maxHeight: 140)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
            }
            .padding(12)
        }
    }

    private func addBreakpointForActiveFile() {
        guard let active = validatedActiveTabForDebug() else {
            errorNotice = computeActiveTabDebugBlockReason() ?? L10n.tr("Không thể đặt breakpoint cho tệp này.", "Cannot add breakpoint for this file.")
            refreshValidationCaches()
            return
        }
        guard let parsedLine = Int(newBreakpointLineText.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsedLine >= 1 else {
            errorNotice = L10n.tr("Số dòng breakpoint phải >= 1.", "Breakpoint line number must be >= 1.")
            return
        }
        guard DAPProtocolCore.isSafeBreakpointCondition(newBreakpointCondition) else {
            errorNotice = L10n.tr(
                "Điều kiện breakpoint không an toàn (chặn ký tự điều khiển, ;, $, backtick hoặc hàm thực thi).",
                "Unsafe breakpoint condition (control chars, ;, $, backticks, or execution primitives are blocked)."
            )
            return
        }
        let condTrimmed = newBreakpointCondition.trimmingCharacters(in: .whitespaces)
        let bp = DAPBreakpoint(
            relativePath: active.target.relativePath,
            line: parsedLine,
            condition: condTrimmed.isEmpty ? nil : condTrimmed,
            enabled: true
        )
        var next = breakpoints
        next.append(bp)
        breakpoints = DAPProtocolCore.normalizeBreakpoints(next)
        newBreakpointCondition = ""
        errorNotice = nil
        actionNotice = L10n.tr("Đã thêm breakpoint \(bp.relativePath):\(bp.line).", "Added breakpoint {0}:{1}.", values: ["\(bp.relativePath)", "\(bp.line)"])
    }

    private func toggleBreakpoint(_ bp: DAPBreakpoint) {
        let updated = breakpoints.map { item -> DAPBreakpoint in
            guard item.id == bp.id else { return item }
            return DAPBreakpoint(
                relativePath: item.relativePath,
                line: item.line,
                condition: item.condition,
                enabled: !item.enabled
            )
        }
        breakpoints = DAPProtocolCore.normalizeBreakpoints(updated)
    }

    private func removeBreakpoint(_ bp: DAPBreakpoint) {
        breakpoints.removeAll { $0.id == bp.id }
    }

    private func runRemoteDebugSnapshot() async {
        guard let active = validatedActiveTabForDebug() else {
            errorNotice = computeActiveTabDebugBlockReason() ?? L10n.tr("Tệp hiện tại không hợp lệ để gỡ lỗi.", "Active file is not valid for debugging.")
            refreshValidationCaches()
            return
        }
        guard breakpoints.allSatisfy({ validatedRelativeTarget($0.relativePath) != nil }) else {
            errorNotice = L10n.tr(
                "Có breakpoint trỏ tới tệp ngoài workspace, symlink hoặc tệp nhạy cảm. Hãy xóa trước khi chạy.",
                "A configured breakpoint targets an unsafe path, symbolic link, or sensitive file. Remove it before running."
            )
            return
        }
        guard let remoteDir = boundRemoteDirectory else {
            errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để chạy gỡ lỗi từ xa.", "Mount this workspace via SSH VPS to run remote debugging.")
            return
        }
        guard let cmd = DAPProtocolCore.buildRemoteDebugInspectCommand(
            language: debugLanguage,
            relativeFilePath: active.target.relativePath,
            breakpoints: breakpoints
        ) else {
            errorNotice = L10n.tr("Từ chối lệnh gỡ lỗi (đường dẫn, ngôn ngữ hoặc điều kiện breakpoint không hợp lệ).", "Rejected debug command (invalid path, language, or breakpoint condition).")
            return
        }

        debugRunID &+= 1
        let runID = debugRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        isRunningDebug = true
        errorNotice = nil
        defer {
            if debugRunID == runID {
                isRunningDebug = false
                debugTask = nil
            }
        }

        await sshService.flushPendingSFTPWrites()
        guard !Task.isCancelled,
              debugRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch,
              sshService.isConnected else {
            return
        }

        let wrapped = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && (\(cmd))"
        let output = await sshService.executeCommandOnVPS(wrapped)

        guard !Task.isCancelled,
              debugRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            return
        }

        debugRawOutput = output
        let parsed = DAPProtocolCore.parseDebugInspectOutput(output)
        debugFrames = parsed.frames
        debugVariables = parsed.variables
        actionNotice = L10n.tr(
            "Đã chụp \(parsed.frames.count) frame và \(parsed.variables.count) biến cục bộ.",
            "Captured {0} stack frames and {1} local variables.", values: ["\(parsed.frames.count)", "\(parsed.variables.count)"])
    }

    private func parseOfflineDebugPaste() {
        let raw = debugOfflinePasteText
        var frames: [DAPStackFrame] = []
        var variables: [DAPVariable] = []

        var buffer = Data(raw.utf8)
        let extracted = DAPProtocolCore.extractFrames(from: &buffer)
        for payload in extracted {
            frames.append(contentsOf: DAPProtocolCore.parseStackTraceResponse(payload))
            variables.append(contentsOf: DAPProtocolCore.parseVariablesResponse(payload))
        }

        if frames.isEmpty && variables.isEmpty, let directData = raw.data(using: .utf8) {
            frames.append(contentsOf: DAPProtocolCore.parseStackTraceResponse(directData))
            variables.append(contentsOf: DAPProtocolCore.parseVariablesResponse(directData))
        }

        let textParsed = DAPProtocolCore.parseDebugInspectOutput(raw)
        if frames.isEmpty {
            frames = textParsed.frames
        }
        if variables.isEmpty {
            variables = textParsed.variables
        }

        debugFrames = frames
        debugVariables = variables
        debugRawOutput = raw
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã phân tích offline: \(frames.count) frame, \(variables.count) biến.",
            "Parsed offline snapshot: {0} frames, {1} variables.", values: ["\(frames.count)", "\(variables.count)"])
    }
}
