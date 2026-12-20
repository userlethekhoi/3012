import SwiftUI

struct VPSAgentTaskSection: View {
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var ai: AIAgentService
    @ObservedObject var ssh: SSHWorkspaceService
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var agent: VPSAgentService
    @State private var goal = ""
    @State private var testCommand = ""
    @State private var steps = 16
    private enum VPSAgentAlert {
        case forceClear
        case start
        case apply
        case remove

        var title: String {
            switch self {
            case .forceClear:
                return L10n.tr("Xóa bản ghi tác vụ trên máy?", "Discard local task record?")
            case .start:
                return L10n.tr("Giao việc cho VPS?", "Start VPS Agent?")
            case .apply:
                return L10n.tr("Áp dụng thay đổi?", "Apply changes?")
            case .remove:
                return L10n.tr("Xóa bản sao VPS?", "Remove remote copy?")
            }
        }
    }

    @State private var activeAlert: VPSAgentAlert?
    @State private var previewChanges = false
    @State private var commandPresets: [ProjectTestPreset] = []

    var body: some View {
        Section(header: Text(L10n.tr("Agent tự động • VPS", "Autonomous agent on VPS"))) {
            Text(L10n.tr("Agent đọc/sửa bản sao project và tự chạy lệnh test đã duyệt. VPS tiếp tục làm khi điện thoại mất mạng; mở lại mục này và bấm cập nhật để lấy kết quả.", "The agent edits a copy and runs approved tests. The VPS continues if your phone disconnects. Return here and refresh to see results."))
                .font(.caption).foregroundColor(.secondary)
            if let error = agent.errorMessage { Text(error).font(.caption).foregroundColor(.orange) }
            if let job = agent.job {
                Text(job.goal).font(.subheadline)
                Text("\(job.username)@\(job.host) • \(job.created.formatted())").font(.caption).foregroundColor(.secondary)
                if let status = agent.status {
                    Text("\(status.state) • \(status.detail)").font(.caption)
                    Text(Date(timeIntervalSince1970: status.updated), style: .relative).font(.caption2)
                    DisclosureGroup(L10n.tr("Hoạt động / Activity", "Activity")) {
                        ForEach(Array(status.events.enumerated()), id: \.offset) { _, event in Text(event).font(.caption) }
                    }
                    if let test = status.tests.last {
                        Text(L10n.tr("Mã thoát kiểm thử: \(test.exitCode)", "Test exit: {0}", values: ["\(test.exitCode)"])).foregroundColor(test.exitCode == 0 ? .green : .red)
                        ScrollView { Text(test.output).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }.frame(maxHeight: 180)
                    }
                }
                Button(L10n.tr("Cập nhật / Reconnect & refresh", "Reconnect and refresh")) { Task { await agent.refresh(ssh: ssh) } }
                Button(L10n.tr("Tiếp tục gửi / Retry submission", "Retry sending")) { Task { await agent.retrySubmission(ssh: ssh) } }
                    .font(.caption)
                Button(L10n.tr("Yêu cầu dừng / Request cancellation", "Request stop"), role: .destructive) { Task { await agent.cancel(ssh: ssh) } }
                if let result = agent.result {
                    Text(result.summary).font(.caption)
                    Button(L10n.tr("Xem \(result.changes.count) file thay đổi / Review changes", "Review changed files ({0})", values: ["\(result.changes.count)"])) { previewChanges = true }
                    Button(job.applied ? L10n.tr("Đã áp dụng", "Applied") : L10n.tr("Áp dụng với checkpoint", "Apply with checkpoint")) { activeAlert = .apply }
                        .disabled(job.applied || result.changes.isEmpty || projectAgent.isApplying || projectAgent.isRunningTest)
                }
                if let state = agent.status?.state, ["completed", "needsReview", "cancelled", "failed", "interrupted"].contains(state) {
                    Button(L10n.tr("Xóa tác vụ và bản sao VPS", "Remove task & remote copy"), role: .destructive) { activeAlert = .remove }
                }
                Button(L10n.tr("Xóa bản ghi trên máy (khi VPS mất/khởi động lại)", "Discard local task record (if VPS was reset)"), role: .destructive) {
                    activeAlert = .forceClear
                }
                .font(.caption)
            } else {
                Text(L10n.tr("Nhà cung cấp: \(ai.activeProfile?.name ?? "—") • \(ai.activeProfile?.resolvedModelID ?? "—")", "Provider: {0} • {1}", values: ["\(ai.activeProfile?.name ?? "—")", "\(ai.activeProfile?.resolvedModelID ?? "—")"])).font(.caption)
                TextField(L10n.tr("Mục tiêu (Agent cần làm gì?)", "Goal (What should the Agent do?)"), text: $goal)
                if !commandPresets.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(commandPresets) { preset in
                                Button {
                                    testCommand = preset.command
                                } label: {
                                    Label(preset.title, systemImage: preset.icon)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(testCommand == preset.command ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.14))
                                        .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                TextEditor(text: $testCommand).font(.system(.caption, design: .monospaced)).frame(minHeight: 65)
                Stepper(L10n.tr("Tối đa \(steps) lượt", "Maximum turns: {0}", values: ["\(steps)"]), value: $steps, in: 4...24, step: 4)
                Text(L10n.tr("Bản đầu hỗ trợ provider OpenAI-compatible HTTPS. API key được chuyển qua SSH đến VPS bạn chọn, lưu riêng cho tác vụ và xóa khi worker kết thúc. Lệnh chạy bằng quyền SSH, không phải sandbox hệ điều hành. Phí API theo tài khoản của bạn; tối đa 20 phút, 180 giây mỗi lần test.", "Requires an OpenAI-compatible HTTPS provider. Your API key goes over SSH to the selected VPS and is removed after the job. Commands use SSH permissions without a system sandbox. Your account pays API fees. Maximum duration is 20 minutes and 180 seconds per test."))
                    .font(.caption).foregroundColor(.secondary)
                Button(L10n.tr("Duyệt và giao việc / Review & start", "Review and start")) { activeAlert = .start }
                    .disabled(!ssh.isConnected || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || testCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || projectAgent.isApplying || projectAgent.isRunningTest)
            }
            if agent.busy { ProgressView() }
        }
        .disabled(agent.busy)
        .task(id: workspace.rootURL) {
            agent.activate(workspace.rootURL)
            commandPresets = ProjectTestPresets.detect(in: workspace.rootURL)
            testCommand = commandPresets.first?.command ?? AgentTestSnapshot.suggestedCommand(root: workspace.rootURL)
        }
        .task(id: "\(agent.job?.id.uuidString ?? "none")|\(ssh.isConnected)") {
            guard agent.job != nil, ssh.isConnected else { return }
            while !Task.isCancelled {
                let state = agent.status?.state
                let active = (state == nil || state == "queued" || state == "running" || state == "uploading")
                guard agent.job != nil, ssh.isConnected, active else { break }
                if !agent.busy {
                    await agent.refresh(ssh: ssh)
                    if agent.errorMessage != nil { break }
                }
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
            }
        }
        .onChange(of: agent.busy) { busy in
            if !busy { agent.activate(workspace.rootURL) }
        }
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } }),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .forceClear:
                Button(L10n.tr("Xóa bản ghi", "Discard record"), role: .destructive) { agent.forceClearLocalJob() }
                Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
            case .start:
                Button(L10n.tr("Giao việc / Start", "Start")) {
                    Task { await agent.start(goal: goal, testCommand: testCommand, steps: steps, workspace: workspace, ssh: ssh, ai: ai) }
                }
                Button(L10n.tr("Hủy / Cancel", "Cancel"), role: .cancel) {}
            case .apply:
                Button(L10n.tr("Áp dụng / Apply", "Apply")) { Task { await agent.apply(workspace: workspace, projectAgent: projectAgent) } }
                Button(L10n.tr("Hủy / Cancel", "Cancel"), role: .cancel) {}
            case .remove:
                Button(L10n.tr("Xóa / Remove", "Remove"), role: .destructive) { Task { await agent.remove(ssh: ssh) } }
                Button(L10n.tr("Hủy / Cancel", "Cancel"), role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .forceClear:
                Text(L10n.tr(
                    "Chỉ xóa nhật ký trên iPhone để bạn có thể giao việc mới nếu VPS đã khởi động lại hoặc mất thư mục tạm. Không xóa file trên VPS.",
                    "Only clears the local iOS job record so you can start a new task if the VPS rebooted or lost its temp directory."
                ))
            case .start:
                Text(L10n.tr("\(goal)\n\nTest: \(testCommand)\n\nSource và API key được gửi đến VPS đã kết nối. Agent được sửa bản sao và chạy test nhiều lần. Thay đổi trên điện thoại cần bạn xem và áp dụng.", "{0}\n\nTest: {1}\n\nSource and API key will be sent to the connected VPS. The agent can edit a copy and run tests repeatedly. Changes on your phone require your approval.", values: ["\(goal)", "\(testCommand)"]))
            case .apply:
                Text(L10n.tr("Kiểm tra diff và kết quả test trước. Checkpoint giữ bản trước khi sửa; nếu file local đã thay đổi thì dừng để bạn xử lý xung đột.", "Check changes and test results first. A checkpoint saves the previous version. If local files changed, resolve the conflict before continuing."))
            case .remove:
                Text(L10n.tr("Xóa source, kết quả và log của tác vụ trên VPS. Hãy áp dụng hoặc lưu kết quả cần giữ trước.", "Delete source, results and logs for this job on the VPS. Save any results you need first."))
            }
        }
        .sheet(isPresented: $previewChanges) {
            CompatibleNavigationContainer {
                List {
                    ForEach(Array((agent.result?.changes ?? []).enumerated()), id: \.offset) { _, change in
                        DisclosureGroup(change.path) {
                            let lines = BoundedLineDiff.preview(oldText: change.before ?? "", newText: change.after ?? "").0
                            Text(lines.joined(separator: "\n")).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
                .navigationTitle(L10n.tr("Thay đổi của trợ lý VPS", "VPS Agent Diff"))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("Đóng / Close", "Close")) { previewChanges = false } } }
            }
        }
    }
}
