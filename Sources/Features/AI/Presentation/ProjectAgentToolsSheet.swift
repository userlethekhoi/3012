import SwiftUI

struct ProjectAgentToolsSheet: View {
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var ai: AIAgentService
    @ObservedObject var ssh: SSHWorkspaceService
    let initialCommand: String?
    var onTestResult: (AgentSSHTestResult) -> Void
    private enum ActiveAlert {
        case confirmTest(command: String)
        case restoreCheckpoint(UUID)

        var title: String {
            switch self {
            case .confirmTest:
                return L10n.tr("Chạy lệnh trên VPS?", "Run on VPS?")
            case .restoreCheckpoint:
                return L10n.tr("Khôi phục checkpoint?", "Restore checkpoint?")
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ProjectMemory()
    @State private var draftRoot: URL?
    @State private var command = ""
    @State private var sendResultToAgent = true
    @State private var activeAlert: ActiveAlert? = nil
    @State private var memorySaved = false
    @State private var commandPresets: [ProjectTestPreset] = []

    init(
        projectAgent: ProjectAgentService,
        workspace: WorkspaceManager,
        ai: AIAgentService,
        ssh: SSHWorkspaceService,
        initialCommand: String? = nil,
        onTestResult: @escaping (AgentSSHTestResult) -> Void
    ) {
        self.projectAgent = projectAgent
        self.workspace = workspace
        self.ai = ai
        self.ssh = ssh
        self.initialCommand = initialCommand
        self.onTestResult = onTestResult
    }

    var body: some View {
        CompatibleNavigationContainer {
            Form {
                VPSAgentTaskSection(workspace: workspace, ai: ai, ssh: ssh, projectAgent: projectAgent, agent: projectAgent.vpsAgent)
                Section(header: Text(workspace.workspaceDisplayName)) {
                    if let error = projectAgent.errorMessage { Text(error).foregroundColor(.red).font(.caption) }
                    Text(L10n.tr("Bộ nhớ riêng project được gửi lại khi đổi model.", "Project memory follows model switches."))
                        .font(.caption).foregroundColor(.secondary)
                    TextField(L10n.tr("Mục tiêu", "Goal"), text: $draft.goal)
                    memoryField(L10n.tr("Kế hoạch", "Plan"), text: $draft.plan)
                    memoryField(L10n.tr("Quyết định", "Decisions"), text: $draft.decisions)
                    memoryField(L10n.tr("Ghi chú", "Notes"), text: $draft.notes)
                    Button(memorySaved ? L10n.tr("Đã lưu", "Saved") : L10n.tr("Lưu bộ nhớ", "Save memory")) {
                        guard draftRoot == workspace.rootURL else { return }
                        Task {
                            await projectAgent.saveMemory(draft, project: workspace.rootURL)
                            memorySaved = projectAgent.errorMessage == nil
                        }
                    }
                    .disabled(projectAgent.isApplying || projectAgent.isRunningTest)
                }
                Section(header: Text(L10n.tr("Checkpoint nhiều file", "Multi-file checkpoints"))) {
                    if projectAgent.checkpoints.isEmpty { Text(L10n.tr("Chưa có điểm khôi phục. App sẽ tạo trước khi áp dụng thay đổi của AI.", "A checkpoint is created before applying AI changes.")).font(.caption) }
                    ForEach(projectAgent.checkpoints) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.label).font(.subheadline)
                            Text("\(L10n.tr("Tệp", "Files")) · \(item.count) • \(checkpointStatus(item.state))").font(.caption).foregroundColor(.secondary)
                            Text(item.date, style: .date).font(.caption2)
                            if item.state != .restored {
                                Button(L10n.tr("Khôi phục cả lượt", "Restore batch")) { activeAlert = .restoreCheckpoint(item.id) }
                                    .disabled(projectAgent.isApplying)
                            }
                        }
                    }
                }
                Section(header: Text(L10n.tr("Kiểm thử SSH", "SSH test"))) {
                    Text(ssh.connectedProfile.map { "SSH: \($0.username)@\($0.host)" } ?? L10n.tr("Chưa kết nối VPS SSH", "SSH disconnected"))
                        .font(.caption)
                    if !commandPresets.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(commandPresets) { preset in
                                    Button {
                                        command = preset.command
                                    } label: {
                                        Label(preset.title, systemImage: preset.icon)
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(command == preset.command ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.14))
                                            .cornerRadius(6)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    TextEditor(text: $command).font(.system(.caption, design: .monospaced)).frame(minHeight: 90)
                    Text(L10n.tr("Chạy bản sao source trong thư mục tạm trên VPS, bằng quyền tài khoản SSH. Lệnh tối đa 180 giây; tự loại cache, .env và một số tệp khóa. Kiểm tra source trước khi gửi. Phụ thuộc cần được cài qua lệnh bạn duyệt.", "Runs a copy on the VPS as your SSH user for up to 180 seconds. Cache, .env and some key files are excluded. Review the source before sending and approve dependency installation commands.") )
                        .font(.caption).foregroundColor(.secondary)
                    Toggle(L10n.tr("Gửi kết quả cho Agent", "Send result to Agent"), isOn: $sendResultToAgent)
                    Button(projectAgent.isRunningTest ? L10n.tr("Đang chạy", "Running…") : L10n.tr("Duyệt và chạy SSH test", "Review and run")) { activeAlert = .confirmTest(command: command) }
                        .disabled(!ssh.isConnected || projectAgent.isRunningTest || projectAgent.isApplying || command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if projectAgent.isRunningTest { Text(projectAgent.testStatus).font(.caption).foregroundColor(.secondary) }
                    if let result = projectAgent.lastTest {
                        Text("\(L10n.tr("Mã thoát", "Exit code")) · \(result.exitCode)").foregroundColor(result.exitCode == 0 ? .green : .red)
                        ScrollView { Text(result.output).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(maxHeight: 220)
                    }
                }
                Section(header: Text(L10n.tr("Bằng chứng gần đây", "Recent evidence"))) {
                    ForEach(Array(projectAgent.memory.events.suffix(8).reversed().enumerated()), id: \.offset) { _, event in
                        VStack(alignment: .leading) {
                            Text(event.kind).font(.caption.bold())
                            Text(event.detail).font(.caption).lineLimit(6)
                        }
                    }
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: AppLanguage.current == .vietnamese)
            .navigationTitle(L10n.tr("Trợ lý dự án", "Project Agent"))
            .onChange(of: draft) { _ in memorySaved = false }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("Đóng", "Close")) { dismiss() } } }
            .task(id: workspace.rootURL) {
                let root = workspace.rootURL
                await projectAgent.activate(root)
                guard root == workspace.rootURL else { return }
                draft = projectAgent.memory
                draftRoot = root
                commandPresets = ProjectTestPresets.detect(in: root)
                command = initialCommand ?? commandPresets.first?.command ?? AgentTestSnapshot.suggestedCommand(root: root)
            }
            .alert(
                activeAlert?.title ?? "",
                isPresented: Binding(
                    get: { activeAlert != nil },
                    set: { if !$0 { activeAlert = nil } }
                ),
                presenting: activeAlert
            ) { alert in
                switch alert {
                case .confirmTest(let approved):
                    Button(L10n.tr("Chạy", "Run")) {
                        Task {
                            if let result = await projectAgent.runTest(command: approved, workspace: workspace, ssh: ssh), sendResultToAgent {
                                dismiss()
                                onTestResult(result)
                            }
                        }
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                case .restoreCheckpoint(let id):
                    Button(L10n.tr("Khôi phục", "Restore"), role: .destructive) {
                        Task { await projectAgent.restore(id, workspace: workspace, ai: ai) }
                    }
                    Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                }
            } message: { alert in
                switch alert {
                case .confirmTest(let approved):
                    Text(approved)
                case .restoreCheckpoint:
                    Text(L10n.tr("Giữ lại thay đổi mới nếu phát hiện xung đột.", "Newer edits are protected by conflict checks."))
                }
            }
        }
    }

    private func checkpointStatus(_ state: ProjectCheckpoint.State) -> String {
        switch state {
        case .prepared, .recoveryRequired: return L10n.tr("Cần khôi phục", "Recovery available")
        case .applied: return L10n.tr("Đã áp dụng", "Applied")
        case .restored: return L10n.tr("Đã khôi phục", "Restored")
        }
    }

    private func memoryField(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption).foregroundColor(.secondary)
            TextEditor(text: text).frame(minHeight: 65)
        }
    }
}
