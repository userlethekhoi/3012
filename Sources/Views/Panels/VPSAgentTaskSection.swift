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
    @State private var confirmStart = false
    @State private var confirmApply = false
    @State private var confirmRemove = false
    @State private var previewChanges = false

    var body: some View {
        Section(header: Text("Agent tự động • VPS")) {
            Text("Agent đọc/sửa bản sao project và tự chạy lệnh test đã duyệt. VPS tiếp tục làm khi điện thoại mất mạng; mở lại mục này và bấm cập nhật để lấy kết quả.")
                .font(.caption).foregroundColor(.secondary)
            if let error = agent.errorMessage { Text(error).font(.caption).foregroundColor(.orange) }
            if let job = agent.job {
                Text(job.goal).font(.subheadline)
                Text("\(job.username)@\(job.host) • \(job.created.formatted())").font(.caption).foregroundColor(.secondary)
                if let status = agent.status {
                    Text("\(status.state) • \(status.detail)").font(.caption)
                    Text(Date(timeIntervalSince1970: status.updated), style: .relative).font(.caption2)
                    DisclosureGroup("Hoạt động / Activity") {
                        ForEach(Array(status.events.enumerated()), id: \.offset) { _, event in Text(event).font(.caption) }
                    }
                    if let test = status.tests.last {
                        Text("Test exit: \(test.exitCode)").foregroundColor(test.exitCode == 0 ? .green : .red)
                        ScrollView { Text(test.output).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }.frame(maxHeight: 180)
                    }
                }
                Button("Cập nhật / Reconnect & refresh") { Task { await agent.refresh(ssh: ssh) } }
                Button("Tiếp tục gửi / Retry submission") { Task { await agent.retrySubmission(ssh: ssh) } }
                    .font(.caption)
                Button("Yêu cầu dừng / Request cancellation", role: .destructive) { Task { await agent.cancel(ssh: ssh) } }
                if let result = agent.result {
                    Text(result.summary).font(.caption)
                    Button("Xem \(result.changes.count) file thay đổi / Review changes") { previewChanges = true }
                    Button(job.applied ? "Đã áp dụng / Applied" : "Áp dụng với checkpoint / Apply with checkpoint") { confirmApply = true }
                        .disabled(job.applied || result.changes.isEmpty || projectAgent.isApplying || projectAgent.isRunningTest)
                }
                if let state = agent.status?.state, ["completed", "needsReview", "cancelled", "failed", "interrupted"].contains(state) {
                    Button("Xóa tác vụ và bản sao VPS / Remove task", role: .destructive) { confirmRemove = true }
                }
            } else {
                Text("Provider: \(ai.activeProfile?.name ?? "—") • \(ai.activeProfile?.resolvedModelID ?? "—")").font(.caption)
                TextField("Mục tiêu / What should the Agent do?", text: $goal)
                TextEditor(text: $testCommand).font(.system(.caption, design: .monospaced)).frame(minHeight: 65)
                Stepper("Tối đa \(steps) lượt / turns", value: $steps, in: 4...24, step: 4)
                Text("Bản đầu hỗ trợ provider OpenAI-compatible HTTPS. API key được chuyển qua SSH đến VPS bạn chọn, lưu riêng cho tác vụ và xóa khi worker kết thúc. Lệnh chạy bằng quyền SSH, không phải sandbox hệ điều hành. Phí API theo tài khoản của bạn; tối đa 20 phút, 180 giây mỗi lần test.")
                    .font(.caption).foregroundColor(.secondary)
                Button("Duyệt và giao việc / Review & start") { confirmStart = true }
                    .disabled(!ssh.isConnected || goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || testCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || projectAgent.isApplying || projectAgent.isRunningTest)
            }
            if agent.busy { ProgressView() }
        }
        .disabled(agent.busy)
        .task(id: workspace.rootURL) {
            agent.activate(workspace.rootURL)
            testCommand = AgentTestSnapshot.suggestedCommand(root: workspace.rootURL)
        }
        .onChange(of: agent.busy) { busy in
            if !busy { agent.activate(workspace.rootURL) }
        }
        .alert("Giao việc cho VPS? / Start VPS Agent?", isPresented: $confirmStart) {
            Button("Giao việc / Start") {
                Task { await agent.start(goal: goal, testCommand: testCommand, steps: steps, workspace: workspace, ssh: ssh, ai: ai) }
            }
            Button("Hủy / Cancel", role: .cancel) {}
        } message: {
            Text("\(goal)\n\nTest: \(testCommand)\n\nSource và API key được gửi đến VPS đã kết nối. Agent được sửa bản sao và chạy test nhiều lần. Thay đổi trên điện thoại cần bạn xem và áp dụng.")
        }
        .alert("Áp dụng thay đổi? / Apply changes?", isPresented: $confirmApply) {
            Button("Áp dụng / Apply") { Task { await agent.apply(workspace: workspace, projectAgent: projectAgent) } }
            Button("Hủy / Cancel", role: .cancel) {}
        } message: { Text("Kiểm tra diff và kết quả test trước. Checkpoint giữ bản trước khi sửa; nếu file local đã thay đổi thì dừng để bạn xử lý xung đột.") }
        .alert("Xóa bản sao VPS? / Remove remote copy?", isPresented: $confirmRemove) {
            Button("Xóa / Remove", role: .destructive) { Task { await agent.remove(ssh: ssh) } }
            Button("Hủy / Cancel", role: .cancel) {}
        } message: { Text("Xóa source, kết quả và log của tác vụ trên VPS. Hãy áp dụng hoặc lưu kết quả cần giữ trước.") }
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
                .navigationTitle("VPS Agent Diff")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Đóng / Close") { previewChanges = false } } }
            }
        }
    }
}
