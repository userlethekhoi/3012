import Darwin
import Foundation
import SwiftUI
import UIKit

/// AI Pro Intelligence Studio (v7.0):
/// - Tab 0: Multi-Agent Pipeline (Architect → Coder → Reviewer) (#2) + Visual Design-to-Code 2-Pass Loop (#5)
/// - Tab 1: Background Task Queue (#7)
/// - Tab 2: Local BM25 Semantic Search, Call Graph (#1), Next-Edit Predictor (#3) & Workspace Rules (#4)
/// - Tab 3: Token, Cost & Daily Quota Telemetry (#6)
public struct AIProIntelligenceSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var orchestrator: MultiAgentOrchestratorService
    @ObservedObject var aiService: AIAgentService
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var preferences: EditorPreferences
    private let liveServer: LiveServerService?
    private let onJumpToLocation: ((URL, Int) -> Void)?

    private enum StudioTab: Int, CaseIterable {
        case multiAgent = 0
        case queue = 1
        case semanticRules = 2
        case tokenUsage = 3
    }

    @State private var selectedTab: StudioTab = .multiAgent
    @State private var actionNotice: String? = nil

    // Tab 0: Multi-Agent & Visual Loop state
    @State private var pipelineGoal: String = ""
    @State private var expandedStageIDs: Set<String> = ["architect", "coder", "reviewer"]
    @State private var expandedEditIDs: Set<UUID> = []
    @State private var selectedDesignImage: UIImage? = nil
    @State private var visualInstruction: String = ""
    @State private var showVisualHTMLPreview: Bool = false

    // Tab 1: Task Queue state
    @State private var newQueueGoal: String = ""
    @State private var expandedQueueIDs: Set<UUID> = []

    // Tab 2: Semantic Search, Call Graph, Rules & Next-Edit state
    @State private var semanticQuery: String = ""
    @State private var callGraphSymbolInput: String = ""
    @State private var expandedRuleIDs: Set<String> = []
    @State private var showManualNextEditDiff: Bool = false
    @State private var manualOldSnippet: String = ""
    @State private var manualNewSnippet: String = ""

    // Tab 3: Usage reset alert
    @State private var showResetUsageAlert: Bool = false

    @MainActor
    public init(
        orchestrator: MultiAgentOrchestratorService? = nil,
        aiService: AIAgentService,
        workspace: WorkspaceManager,
        projectAgent: ProjectAgentService,
        liveServer: LiveServerService? = nil,
        preferences: EditorPreferences,
        onJumpToLocation: ((URL, Int) -> Void)? = nil
    ) {
        self.orchestrator = orchestrator ?? MultiAgentOrchestratorService.shared
        self.aiService = aiService
        self.workspace = workspace
        self.projectAgent = projectAgent
        self.liveServer = liveServer
        self.preferences = preferences
        self.onJumpToLocation = onJumpToLocation
    }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                IDESectionTabs(selection: $selectedTab, items: [
                    (StudioTab.multiAgent, "person.2", preferences.tr("Đa Agent", "Multi-Agent")),
                    (StudioTab.queue, "text.badge.plus", preferences.tr("Hàng đợi", "Queue")),
                    (StudioTab.semanticRules, "list.bullet.rectangle", preferences.tr("Ngữ nghĩa", "Index")),
                    (StudioTab.tokenUsage, "chart.bar", preferences.tr("Token/$", "Usage"))
                ])

                if let notice = actionNotice {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.system(size: 12))
                        Text(notice)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            actionNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.12))
                }

                Divider()

                switch selectedTab {
                case .multiAgent:
                    multiAgentAndVisualTab(palette: palette)
                case .queue:
                    taskQueueTab(palette: palette)
                case .semanticRules:
                    semanticAndRulesTab(palette: palette)
                case .tokenUsage:
                    tokenUsageTab
                }
            }
            .navigationTitle(preferences.tr("AI Intelligence Pro", "AI Intelligence Pro"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                orchestrator.refreshRulesAndIndex(workspace: workspace)
                orchestrator.reloadUsageFromPersistence()
            }
            .alert(
                preferences.tr("Xóa toàn bộ thống kê Token?", "Reset All Token Usage Stats?"),
                isPresented: $showResetUsageAlert
            ) {
                Button(preferences.tr("Hủy", "Cancel"), role: .cancel) {}
                Button(preferences.tr("Xóa sạch", "Reset"), role: .destructive) {
                    orchestrator.resetUsageStats()
                    actionNotice = preferences.tr("Đã đặt lại thống kê token & chi phí.", "Token & cost telemetry reset.")
                }
            } message: {
                Text(preferences.tr(
                    "Hành động này xóa lịch sử ước lượng token và chi phí USD đã lưu cục bộ trên máy.",
                    "This clears all locally stored token and estimated USD usage records."
                ))
            }
        }
    }

    // MARK: - Tab 0: Multi-Agent Pipeline (#2) + Visual Design-to-Code (#5)

    @ViewBuilder
    private func multiAgentAndVisualTab(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                multiAgentPipelineSection(palette: palette)
                visualDesignLoopSection(palette: palette)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func multiAgentPipelineSection(palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "person.3.sequence.fill")
                    .foregroundColor(.accentColor)
                Text(preferences.tr("Đa Agent: Architect → Coder → Reviewer", "Multi-Agent: Architect → Coder → Reviewer"))
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                Text(aiService.modelName)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Text(preferences.tr(
                "Tự động đọc Workspace Rules & Semantic Index, lập kiến trúc (Architect), viết patch (Coder), và soi lỗ hổng bảo mật/logic (Strict Reviewer) trước khi đề xuất Diff.",
                "Auto-loads Workspace Rules & Semantic Index, plans architecture (Architect), writes patches (Coder), and audits security/bugs (Strict Reviewer) before presenting Diffs."
            ))
            .font(.system(size: 11.5))
            .foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: 4) {
                Text(preferences.tr("Mục tiêu kỹ thuật:", "Engineering Goal:"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                TextEditor(text: $pipelineGoal)
                    .font(.system(size: 12.5))
                    .frame(minHeight: 68, maxHeight: 110)
                    .padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
            }

            HStack(spacing: 8) {
                if orchestrator.isRunningPipeline {
                    IDEPillButton(prominence: .secondary, tint: .red) {
                        orchestrator.stopPipeline()
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.75)
                            Text(preferences.tr("Dừng Pipeline", "Stop Pipeline"))
                                .font(.system(size: 12, weight: .bold))
                        }
                    }
                } else {
                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        let goal = pipelineGoal
                        Task {
                            await orchestrator.runMultiAgentPipeline(
                                goal: goal,
                                workspace: workspace,
                                aiService: aiService,
                                projectAgent: projectAgent
                            )
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                            Text(preferences.tr("Chạy 3 Tầng Agent", "Run 3-Stage Pipeline"))
                                .font(.system(size: 12, weight: .bold))
                        }
                    }
                    .disabled(pipelineGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Spacer()

                if !orchestrator.pipelineStatusMessage.isEmpty {
                    Text(orchestrator.pipelineStatusMessage)
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }

            if let err = orchestrator.pipelineError {
                Text(err)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.10))
                    .cornerRadius(8)
            }

            // 3 Pipeline Stage Cards
            ForEach(orchestrator.stages) { stage in
                stageCard(stage, palette: palette)
            }

            // Extracted Proposed Edits Review
            if !orchestrator.proposedEdits.isEmpty {
                proposedEditsSection(palette: palette)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func stageCard(_ stage: MultiAgentStageRecord, palette: IDEColorPalette) -> some View {
        let isExpanded = expandedStageIDs.contains(stage.id)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if isExpanded {
                    expandedStageIDs.remove(stage.id)
                } else {
                    expandedStageIDs.insert(stage.id)
                }
            } label: {
                HStack(spacing: 8) {
                    stageStatusIcon(stage.status)
                    Image(systemName: stage.role.symbol)
                        .font(.system(size: 12))
                        .foregroundColor(.accentColor)
                    Text(stage.title)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.primary)
                    Spacer()
                    if stage.durationMs > 0 {
                        Text("\(stage.durationMs) ms")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                }
            }
            .buttonStyle(.plain)

            if !stage.modelLabel.isEmpty {
                Text(stage.modelLabel)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            if isExpanded && !stage.output.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ScrollView {
                        Text(stage.output)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 170)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(7)

                    HStack {
                        Spacer()
                        Button {
                            UIPasteboard.general.string = stage.output
                            actionNotice = preferences.tr("Đã chép kết quả \(stage.title)", "Copied {0} output", values: ["\(stage.title)"])
                        } label: {
                            Label(preferences.tr("Chép", "Copy"), systemImage: "doc.on.doc")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground))
        .cornerRadius(9)
    }

    @ViewBuilder
    private func stageStatusIcon(_ status: MultiAgentStageStatus) -> some View {
        switch status {
        case .idle:
            Image(systemName: "circle")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        case .running:
            ProgressView()
                .scaleEffect(0.7)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(.red)
        case .cancelled:
            Image(systemName: "minus.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(.orange)
        }
    }

    private var isApplyingCheckpointMutation: Bool {
        projectAgent.isApplying || workspace.isApplyingAgentCheckpoint
    }

    @ViewBuilder
    private func proposedEditsSection(palette: IDEColorPalette) -> some View {
        let pendingCount = orchestrator.proposedEdits.filter { $0.state == .pending }.count
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(preferences.tr("Đề xuất sửa File (\(orchestrator.proposedEdits.count))", "Proposed File Edits ({0})", values: ["\(orchestrator.proposedEdits.count)"]))
                    .font(.system(size: 12.5, weight: .bold))
                Spacer()
                if pendingCount > 0 {
                    IDEPillButton(prominence: .prominent, tint: .green) {
                        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                        Task {
                            guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                            let applied = await orchestrator.applyAllProposedEdits(
                                workspace: workspace,
                                projectAgent: projectAgent
                            )
                            if applied > 0 {
                                actionNotice = preferences.tr("Đã áp dụng \(applied) file kèm Checkpoint.", "Applied {0} file(s) with Checkpoint.", values: ["\(applied)"])
                            }
                        }
                    } label: {
                        Text(preferences.tr("Áp dụng tất cả (\(pendingCount))", "Accept All ({0})", values: ["\(pendingCount)"]))
                            .font(.system(size: 11, weight: .bold))
                    }
                    .disabled(isApplyingCheckpointMutation)
                }
            }

            ForEach(orchestrator.proposedEdits) { edit in
                let expanded = expandedEditIDs.contains(edit.id)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.badge.gearshape")
                            .font(.system(size: 11.5))
                            .foregroundColor(.accentColor)
                        Text(edit.relativePath)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                        Spacer()
                        Text("+\(edit.addedCount)")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.green)
                        Text("-\(edit.removedCount)")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.red)
                        Button {
                            if expanded { expandedEditIDs.remove(edit.id) } else { expandedEditIDs.insert(edit.id) }
                        } label: {
                            Text(expanded ? preferences.tr("Ẩn Diff", "Hide Diff") : "Diff")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.18))
                                .cornerRadius(5)
                        }
                        .buttonStyle(.plain)
                    }

                    if expanded {
                        ScrollView(.horizontal, showsIndicators: true) {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(Array(edit.diffPreviewLines.prefix(60).enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(diffLineColor(line, palette: palette))
                                }
                            }
                            .padding(6)
                        }
                        .frame(maxHeight: 140)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(6)
                    }

                    HStack(spacing: 8) {
                        switch edit.state {
                        case .pending:
                            Button {
                                guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                Task {
                                    guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                    let ok = await orchestrator.applyProposedEdit(
                                        edit,
                                        workspace: workspace,
                                        projectAgent: projectAgent
                                    )
                                    if ok {
                                        actionNotice = preferences.tr("Đã áp dụng \(edit.relativePath)", "Applied {0}", values: ["\(edit.relativePath)"])
                                    }
                                }
                            } label: {
                                Label(preferences.tr("Áp dụng", "Accept"), systemImage: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.green)
                            }
                            .buttonStyle(.borderless)
                            .disabled(isApplyingCheckpointMutation)

                            Button {
                                guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                                orchestrator.rejectProposedEdit(id: edit.id)
                            } label: {
                                Label(preferences.tr("Bỏ qua", "Reject"), systemImage: "xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.borderless)
                            .disabled(isApplyingCheckpointMutation)
                        case .applied:
                            Label(preferences.tr("Đã áp dụng", "Applied"), systemImage: "checkmark.seal.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.green)
                        case .rejected:
                            Label(preferences.tr("Đã bỏ qua", "Rejected"), systemImage: "nosign")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                }
                .padding(9)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private func visualDesignLoopSection(palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "photo.on.rectangle.angled")
                    .foregroundColor(.purple)
                Text(preferences.tr("Visual Design-to-Code (2-Pass Self-Check)", "Visual Design-to-Code (2-Pass Self-Check)"))
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
            }

            Text(preferences.tr(
                "Chọn ảnh mockup/UI từ Thư viện hoặc Clipboard → Pass 1 sinh HTML/CSS/JS responsive → Pass 2 tự kiểm duyệt bố cục, tương phản & mobile viewport → lưu design_preview.html.",
                "Pick a UI screenshot from Photos or Clipboard → Pass 1 generates responsive HTML/CSS/JS → Pass 2 self-critiques layout, contrast & mobile viewport → saves design_preview.html."
            ))
            .font(.system(size: 11.5))
            .foregroundColor(.secondary)

            HStack(spacing: 8) {
                IDEPillButton(prominence: .secondary, tint: .purple) {
                    appInteractions.documents().presentPhotoLibraryPicker(maxCount: 1) { images in
                        if let first = images.first {
                            selectedDesignImage = first
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "photo")
                        Text(preferences.tr("Chọn ảnh", "Pick Photo"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }

                IDEPillButton(prominence: .secondary, tint: .blue) {
                    if let pasted = UIPasteboard.general.image {
                        selectedDesignImage = pasted
                        actionNotice = preferences.tr("Đã dán ảnh từ Clipboard.", "Pasted image from Clipboard.")
                    } else {
                        actionNotice = preferences.tr("Clipboard chưa có hình ảnh.", "No image found in Clipboard.")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.clipboard")
                        Text(preferences.tr("Dán ảnh", "Paste Image"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }

                if selectedDesignImage != nil {
                    Button(role: .destructive) {
                        selectedDesignImage = nil
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                }
                Spacer()
            }

            if let img = selectedDesignImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 150)
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.purple.opacity(0.35), lineWidth: 1))
            }

            TextField(
                preferences.tr("Ghi chú thêm (vd: dark glassmorphism, font Inter, tương tác nút...)", "Extra instructions (e.g. dark glassmorphism, responsive nav...)"),
                text: $visualInstruction
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12))

            HStack(spacing: 8) {
                if orchestrator.isRunningVisualLoop {
                    IDEPillButton(prominence: .secondary, tint: .red) {
                        orchestrator.stopVisualLoop()
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.75)
                            Text(preferences.tr("Dừng vòng lặp", "Stop Loop"))
                                .font(.system(size: 12, weight: .bold))
                        }
                    }
                } else {
                    IDEPillButton(prominence: .prominent, tint: .purple) {
                        guard let img = selectedDesignImage else { return }
                        let notes = visualInstruction
                        Task {
                            await orchestrator.runVisualDesignLoop(
                                referenceImage: img,
                                instruction: notes,
                                workspace: workspace,
                                aiService: aiService
                            )
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.pencil")
                            Text(preferences.tr("Sinh & Tự tối ưu HTML/CSS", "Generate & Self-Polish"))
                                .font(.system(size: 12, weight: .bold))
                        }
                    }
                    .disabled(selectedDesignImage == nil)
                }

                Spacer()
                if !orchestrator.visualLoopStatus.isEmpty {
                    Text(orchestrator.visualLoopStatus)
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }

            if let vErr = orchestrator.visualError {
                Text(vErr)
                    .font(.system(size: 11.5))
                    .foregroundColor(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.10))
                    .cornerRadius(8)
            }

            if let result = orchestrator.visualResult {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(preferences.tr("Nhận xét tự kiểm (Pass 2)", "Pass 2 Self-Critique"))
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.purple)
                        Spacer()
                        Text("\(result.totalDurationMs) ms")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    Text(result.critiqueNotes)
                        .font(.system(size: 11))
                        .foregroundColor(.primary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(7)

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .prominent, tint: .green) {
                            if let savedURL = orchestrator.saveVisualPreviewHTML(fileName: "design_preview.html", workspace: workspace) {
                                workspace.openFile(at: savedURL)
                                actionNotice = preferences.tr("Đã lưu & mở design_preview.html", "Saved & opened design_preview.html")
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "square.and.arrow.down")
                                Text(preferences.tr("Lưu design_preview.html", "Save design_preview.html"))
                                    .font(.system(size: 11, weight: .bold))
                            }
                        }

                        if let liveServer {
                            IDEPillButton(prominence: .secondary, tint: .blue) {
                                if orchestrator.saveVisualPreviewHTML(fileName: "design_preview.html", workspace: workspace) != nil {
                                    if !liveServer.isRunning {
                                        liveServer.start(serving: workspace.rootURL)
                                    } else {
                                        liveServer.updateRootDirectory(workspace.rootURL)
                                        liveServer.notifyFileChanged()
                                    }
                                    liveServer.openInSafari(relativePath: "design_preview.html")
                                    actionNotice = preferences.tr("Đang mở design_preview.html trên Live Server.", "Opening design_preview.html in Live Server.")
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "safari")
                                    Text(L10n.tr("Xem trước trực tiếp", "Live Preview"))
                                        .font(.system(size: 11, weight: .bold))
                                }
                            }
                        }

                        Spacer()
                        Button {
                            showVisualHTMLPreview.toggle()
                        } label: {
                            Text(showVisualHTMLPreview ? preferences.tr("Ẩn mã", "Hide Code") : "HTML")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .buttonStyle(.borderless)
                    }

                    if showVisualHTMLPreview {
                        ScrollView {
                            Text(result.finalHTML)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(Color(hex: palette.foreground))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 170)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(7)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Tab 1: Background Task Queue (#7)

    @ViewBuilder
    private func taskQueueTab(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField(
                        preferences.tr("Thêm mục tiêu code vào hàng đợi chạy tuần tự...", "Add a coding goal to the background queue..."),
                        text: $newQueueGoal
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5))
                    .onSubmit { enqueueNewGoal() }

                    Button {
                        enqueueNewGoal()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 24))
                            .foregroundColor(.accentColor)
                    }
                    .disabled(newQueueGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack(spacing: 8) {
                    if orchestrator.isRunningQueue {
                        IDEPillButton(prominence: .secondary, tint: .red) {
                            orchestrator.stopQueue()
                        } label: {
                            HStack(spacing: 5) {
                                ProgressView().scaleEffect(0.7)
                                Text(preferences.tr("Dừng hàng đợi", "Stop Queue"))
                                    .font(.system(size: 11.5, weight: .bold))
                            }
                        }
                    } else {
                        let pending = orchestrator.queuedTasks.filter { $0.status == .queued }.count
                        IDEPillButton(prominence: .prominent, tint: .accentColor) {
                            Task {
                                await orchestrator.runQueue(
                                    workspace: workspace,
                                    aiService: aiService,
                                    projectAgent: projectAgent
                                )
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "play.circle.fill")
                                Text(preferences.tr("Chạy hàng đợi (\(pending))", "Run Queue ({0})", values: ["\(pending)"]))
                                    .font(.system(size: 11.5, weight: .bold))
                            }
                        }
                        .disabled(pending == 0)
                    }

                    IDEPillButton(prominence: .secondary, tint: .secondary) {
                        orchestrator.clearCompletedTasks()
                    } label: {
                        Text(preferences.tr("Dọn đã xong", "Clear Done"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .disabled(!orchestrator.queuedTasks.contains(where: { $0.status != .queued && $0.status != .running }))

                    Spacer()

                    Text(L10n.tr("\(orchestrator.queuedTasks.count) tác vụ", "{0} tasks", values: ["\(orchestrator.queuedTasks.count)"]))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }

                if let err = orchestrator.pipelineError, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.red)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.10))
                        .cornerRadius(8)
                }
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            Divider()

            if orchestrator.queuedTasks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray.full")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text(preferences.tr("Hàng đợi tác vụ trống", "Background Task Queue is Empty"))
                        .font(.headline)
                    Text(preferences.tr(
                        "Xếp nhiều yêu cầu (ví dụ: viết test, refactor module, rà bảo mật) để AI xử lý lần lượt kèm báo cáo riêng và log token.",
                        "Queue multiple coding goals (tests, refactor, security audit) to run sequentially with per-task reports and token tracking."
                    ))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(orchestrator.queuedTasks) { task in
                            queueTaskCard(task, palette: palette)
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    @ViewBuilder
    private func queueTaskCard(_ task: AgentQueuedTask, palette: IDEColorPalette) -> some View {
        let expanded = expandedQueueIDs.contains(task.id)
        let pendingEdits = (orchestrator.queueProposedEdits[task.id] ?? []).filter { $0.state == .pending }

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                queueStatusBadge(task.status)
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.goal)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                    HStack(spacing: 8) {
                        if !task.modelLabel.isEmpty {
                            Text(task.modelLabel)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Text(Self.shortTimeFormatter.string(from: task.completedAt ?? task.createdAt))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                if task.status != .running {
                    Button(role: .destructive) {
                        orchestrator.removeTask(id: task.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundColor(.red.opacity(0.85))
                    }
                    .buttonStyle(.borderless)
                }
            }

            if !task.report.isEmpty {
                Button {
                    if expanded { expandedQueueIDs.remove(task.id) } else { expandedQueueIDs.insert(task.id) }
                } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? preferences.tr("Thu gọn báo cáo", "Hide Report") : preferences.tr("Xem báo cáo", "View Report"))
                            .font(.system(size: 11, weight: .semibold))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)

                if expanded {
                    ScrollView {
                        Text(task.report)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(7)
                }
            }

            if !pendingEdits.isEmpty {
                IDEPillButton(prominence: .prominent, tint: .green) {
                    guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                    Task {
                        guard !projectAgent.isApplying, !workspace.isApplyingAgentCheckpoint else { return }
                        let applied = await orchestrator.applyQueueTaskEdits(
                            taskID: task.id,
                            workspace: workspace,
                            projectAgent: projectAgent
                        )
                        if applied > 0 {
                            actionNotice = preferences.tr("Đã áp dụng \(applied) file từ hàng đợi.", "Applied {0} file edit(s) from queue task.", values: ["\(applied)"])
                        }
                    }
                } label: {
                    Text(preferences.tr("Áp dụng \(pendingEdits.count) đề xuất sửa file", "Apply {0} Proposed Edit(s)", values: ["\(pendingEdits.count)"]))
                        .font(.system(size: 11, weight: .bold))
                }
                .disabled(isApplyingCheckpointMutation)
            }
        }
        .padding(11)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(10)
    }

    @ViewBuilder
    private func queueStatusBadge(_ status: AgentQueuedTaskStatus) -> some View {
        let info: (text: String, color: Color) = {
            switch status {
            case .queued: return ("QUEUED", .blue)
            case .running: return ("RUN", .orange)
            case .succeeded: return ("DONE", .green)
            case .failed: return ("FAIL", .red)
            case .cancelled: return ("STOP", .gray)
            }
        }()
        HStack(spacing: 4) {
            if status == .running {
                ProgressView().scaleEffect(0.55)
            }
            Text(info.text)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(info.color.opacity(0.18))
        .foregroundColor(info.color)
        .clipShape(Capsule())
    }

    private func enqueueNewGoal() {
        let clean = newQueueGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        orchestrator.enqueueTask(clean, workspace: workspace)
        newQueueGoal = ""
    }

    // MARK: - Tab 2: Semantic Index, Call Graph (#1), Next-Edit (#3) & Workspace Rules (#4)

    @ViewBuilder
    private func semanticAndRulesTab(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                workspaceRulesSection(palette: palette)
                semanticSearchSection(palette: palette)
                callGraphSection
                nextEditSection(palette: palette)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func workspaceRulesSection(palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "doc.text.magnifyingglass")
                    .foregroundColor(.accentColor)
                Text(preferences.tr("Workspace Rules tự động", "Auto-Detected Workspace Rules"))
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Button {
                    orchestrator.refreshRulesAndIndex(workspace: workspace)
                    actionNotice = preferences.tr(
                        "Đã lập chỉ mục \(orchestrator.indexedFileCount) file & \(orchestrator.indexedSymbolCount) symbol.",
                        "Indexed {0} files & {1} symbols.", values: ["\(orchestrator.indexedFileCount)", "\(orchestrator.indexedSymbolCount)"])
                } label: {
                    Label(preferences.tr("Quét lại", "Reindex"), systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
            }

            Text(L10n.tr("Đã lập chỉ mục \(orchestrator.indexedFileCount) tệp • \(orchestrator.indexedSymbolCount) định danh (SecretGuard đang bật)", "{0} files • {1} symbols indexed (SecretGuard active)", values: ["\(orchestrator.indexedFileCount)", "\(orchestrator.indexedSymbolCount)"]))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.secondary)

            if orchestrator.activeRuleDocs.isEmpty {
                Text(preferences.tr(
                    "Chưa phát hiện file quy tắc nào. Thêm .3012rules, .cursorrules, AGENTS.md, CLAUDE.md hoặc .github/copilot-instructions.md vào thư mục gốc dự án để AI tự động tuân thủ.",
                    "No rule files detected yet. Add .3012rules, .cursorrules, AGENTS.md, CLAUDE.md, or .github/copilot-instructions.md in your workspace root for automatic injection."
                ))
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
            } else {
                ForEach(orchestrator.activeRuleDocs) { doc in
                    let isExpanded = expandedRuleIDs.contains(doc.id)
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            if isExpanded { expandedRuleIDs.remove(doc.id) } else { expandedRuleIDs.insert(doc.id) }
                        } label: {
                            HStack {
                                Image(systemName: "checkmark.shield.fill")
                                    .foregroundColor(.green)
                                    .font(.system(size: 11.5))
                                Text(doc.fileName)
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundColor(.primary)
                                Spacer()
                                Text(L10n.tr("\(doc.characterCount) ký tự", "{0} chars", values: ["\(doc.characterCount)"]))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            Text(doc.content)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(Color(hex: palette.foreground))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(7)
                                .background(Color(hex: palette.editorBackground))
                                .cornerRadius(6)
                        }
                    }
                    .padding(8)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func semanticSearchSection(palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass.circle.fill")
                    .foregroundColor(.blue)
                Text(preferences.tr("Tìm kiếm Code BM25 cục bộ", "Local Semantic BM25 Code Search"))
                    .font(.system(size: 13, weight: .bold))
            }

            HStack(spacing: 8) {
                TextField(
                    preferences.tr("Nhập từ khóa, tên hàm hoặc mô tả logic...", "Search keywords, symbols, or logic..."),
                    text: $semanticQuery
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12.5))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    orchestrator.searchWorkspace(query: semanticQuery, workspace: workspace)
                }

                IDEPillButton(prominence: .prominent, tint: .blue) {
                    orchestrator.searchWorkspace(query: semanticQuery, workspace: workspace)
                } label: {
                    Text(preferences.tr("Tìm", "Search"))
                        .font(.system(size: 11.5, weight: .bold))
                }
            }

            if !orchestrator.lastSemanticHits.isEmpty {
                ForEach(orchestrator.lastSemanticHits) { hit in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(hit.filePath)
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "%.2f", hit.score))
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.18))
                                .foregroundColor(.blue)
                                .clipShape(Capsule())
                            Button {
                                openRelativeFile(hit.filePath)
                            } label: {
                                Text(preferences.tr("Mở", "Open"))
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .buttonStyle(.borderless)
                        }

                        if !hit.symbols.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    ForEach(hit.symbols, id: \.self) { sym in
                                        Button {
                                            callGraphSymbolInput = sym
                                            orchestrator.findCallers(symbol: sym, workspace: workspace)
                                        } label: {
                                            Text(sym)
                                                .font(.system(size: 10, design: .monospaced))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.purple.opacity(0.14))
                                                .foregroundColor(.purple)
                                                .cornerRadius(5)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }

                        if !hit.snippet.isEmpty {
                            Text(hit.snippet)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(Color(hex: palette.foreground))
                                .lineLimit(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                                .background(Color(hex: palette.editorBackground))
                                .cornerRadius(6)
                        }
                    }
                    .padding(9)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private var callGraphSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundColor(.purple)
                Text(preferences.tr("Biểu đồ gọi hàm Call Graph", "Symbol Call Graph Lookup"))
                    .font(.system(size: 13, weight: .bold))
            }

            HStack(spacing: 8) {
                TextField(
                    preferences.tr("Tên hàm / class / struct cần tra cứu callers...", "Symbol name to find callers..."),
                    text: $callGraphSymbolInput
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12.5, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    orchestrator.findCallers(symbol: callGraphSymbolInput, workspace: workspace)
                }

                IDEPillButton(prominence: .secondary, tint: .purple) {
                    orchestrator.findCallers(symbol: callGraphSymbolInput, workspace: workspace)
                } label: {
                    Text(preferences.tr("Tra cứu", "Callers"))
                        .font(.system(size: 11.5, weight: .bold))
                }
            }

            if !orchestrator.lastCallGraphSymbol.isEmpty {
                if orchestrator.lastCallers.isEmpty {
                    Text(preferences.tr(
                        "Không tìm thấy điểm gọi nào cho `\(orchestrator.lastCallGraphSymbol)`.",
                        "No callers found for `{0}`.", values: ["\(orchestrator.lastCallGraphSymbol)"]))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(preferences.tr(
                            "\(orchestrator.lastCallers.count) vị trí gọi `\(orchestrator.lastCallGraphSymbol)`:",
                            "{0} caller(s) of `{1}`:", values: ["\(orchestrator.lastCallers.count)", "\(orchestrator.lastCallGraphSymbol)"]))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)

                        ForEach(orchestrator.lastCallers, id: \.self) { caller in
                            HStack {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 10))
                                    .foregroundColor(.purple)
                                Text(caller)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    openRelativeFile(caller, stripCallerSuffix: true)
                                } label: {
                                    Text(preferences.tr("Mở", "Open"))
                                        .font(.system(size: 10.5, weight: .bold))
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .padding(8)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func nextEditSection(palette: IDEColorPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right")
                    .foregroundColor(.orange)
                Text(preferences.tr("Dự đoán Sửa tiếp theo", "Next-Edit Predictor"))
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Button {
                    showManualNextEditDiff.toggle()
                } label: {
                    Text(showManualNextEditDiff ? preferences.tr("Ẩn thử tay", "Hide Custom") : preferences.tr("Thử tay", "Custom Diff"))
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.borderless)
            }

            Text(preferences.tr(
                "Phát hiện đổi tên hàm/biến hoặc thay đổi số tham số trong file đang sửa để gợi ý các dòng cần cập nhật đồng bộ toàn dự án.",
                "Detects identifier renames or parameter count changes to suggest synchronized follow-up edits across workspace files."
            ))
            .font(.system(size: 11.5))
            .foregroundColor(.secondary)

            if let tab = workspace.activeTab {
                IDEPillButton(prominence: .prominent, tint: .orange) {
                    orchestrator.computeNextEditPredictions(
                        oldText: tab.savedContent,
                        newText: tab.content,
                        workspace: workspace
                    )
                    if orchestrator.nextEditSuggestions.isEmpty {
                        actionNotice = preferences.tr(
                            "Chưa thấy đổi tên/chữ ký hàm mới trong thay đổi chưa lưu của \(tab.title).",
                            "No rename or signature changes found in unsaved edits of {0}.", values: ["\(tab.title)"])
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.turn.down.right")
                        Text(preferences.tr("Dự đoán từ thay đổi trong \(tab.title)", "Predict from {0} Edits", values: ["\(tab.title)"]))
                            .font(.system(size: 11.5, weight: .bold))
                    }
                }
            }

            if showManualNextEditDiff {
                VStack(alignment: .leading, spacing: 6) {
                    Text(preferences.tr("Đoạn cũ (Before):", "Before:"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                    TextEditor(text: $manualOldSnippet)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(minHeight: 44, maxHeight: 72)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))

                    Text(preferences.tr("Đoạn mới (After):", "After:"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                    TextEditor(text: $manualNewSnippet)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(minHeight: 44, maxHeight: 72)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))

                    IDEPillButton(prominence: .secondary, tint: .orange) {
                        orchestrator.computeNextEditPredictions(
                            oldText: manualOldSnippet,
                            newText: manualNewSnippet,
                            workspace: workspace
                        )
                    } label: {
                        Text(preferences.tr("Quét toàn Workspace", "Scan Workspace"))
                            .font(.system(size: 11.5, weight: .bold))
                    }
                }
                .padding(8)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)
            }

            if !orchestrator.nextEditSuggestions.isEmpty {
                ForEach(orchestrator.nextEditSuggestions) { suggestion in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("\(suggestion.filePath):\(suggestion.lineNumber)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                            Text(suggestion.reason)
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18))
                                .foregroundColor(.orange)
                                .clipShape(Capsule())
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("- \(suggestion.originalLine)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.red)
                                .lineLimit(2)
                            Text("+ \(suggestion.suggestedLine)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.green)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(6)

                        HStack(spacing: 12) {
                            Button {
                                openRelativeFile(suggestion.filePath, lineNumber: suggestion.lineNumber)
                            } label: {
                                Label(preferences.tr("Mở file", "Jump"), systemImage: "arrow.right.circle")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.borderless)

                            Button {
                                if orchestrator.applyNextEditSuggestion(suggestion, workspace: workspace) {
                                    actionNotice = preferences.tr(
                                        "Đã cập nhật \(suggestion.filePath):\(suggestion.lineNumber)",
                                        "Applied edit at {0}:{1}", values: ["\(suggestion.filePath)", "\(suggestion.lineNumber)"])
                                }
                            } label: {
                                Label(preferences.tr("Áp dụng 1 chạm", "Apply"), systemImage: "checkmark.circle.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.green)
                            }
                            .buttonStyle(.borderless)
                            Spacer()
                        }
                    }
                    .padding(9)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Tab 3: Token, Cost & Quota Telemetry (#6)

    @ViewBuilder
    private var tokenUsageTab: some View {
        let summary = orchestrator.usageSummary
        let overBudget = summary.exceedsDailyBudget(limitUSD: orchestrator.dailyBudgetUSD)

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if overBudget {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                            .font(.system(size: 18))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preferences.tr("Vượt ngân sách AI hôm nay!", "Daily AI Budget Exceeded!"))
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.red)
                            Text(preferences.tr(
                                "Chi phí ước tính hôm nay (\(Self.formatUSD(summary.todayUSD))) vượt ngưỡng \(Self.formatUSD(orchestrator.dailyBudgetUSD)). Cân nhắc chuyển sang model :free / GitHub / Ollama.",
                                "Estimated today spend ({0}) exceeds {1}. Consider switching to :free / GitHub / local models.", values: ["\(Self.formatUSD(summary.todayUSD))", "\(Self.formatUSD(orchestrator.dailyBudgetUSD))"]))
                            .font(.system(size: 11.5))
                            .foregroundColor(.primary)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.red.opacity(0.45), lineWidth: 1))
                    .cornerRadius(10)
                }

                // 2x2 KPI Grid
                HStack(spacing: 10) {
                    metricCard(
                        title: preferences.tr("Token hôm nay", "Today Tokens"),
                        value: Self.formatTokenCount(summary.todayTokens),
                        tint: .blue
                    )
                    metricCard(
                        title: preferences.tr("Chi phí hôm nay", "Today Est. USD"),
                        value: Self.formatUSD(summary.todayUSD),
                        tint: overBudget ? .red : .green
                    )
                }
                HStack(spacing: 10) {
                    metricCard(
                        title: preferences.tr("Tổng Token", "All-Time Tokens"),
                        value: Self.formatTokenCount(summary.totalTokens),
                        tint: .purple
                    )
                    metricCard(
                        title: preferences.tr("Tổng chi phí", "All-Time Est. USD"),
                        value: Self.formatUSD(summary.totalUSD),
                        tint: .orange
                    )
                }

                // Daily Budget Control
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(preferences.tr("Ngân sách cảnh báo mỗi ngày", "Daily Budget Alert Threshold"))
                            .font(.system(size: 12.5, weight: .bold))
                        Spacer()
                        Text(Self.formatUSD(orchestrator.dailyBudgetUSD))
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(.accentColor)
                    }

                    Slider(value: $orchestrator.dailyBudgetUSD, in: 0.5...50.0, step: 0.5)

                    HStack(spacing: 8) {
                        ForEach([1.0, 5.0, 10.0, 25.0], id: \.self) { preset in
                            Button {
                                orchestrator.dailyBudgetUSD = preset
                            } label: {
                                Text("$\(Int(preset))")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(abs(orchestrator.dailyBudgetUSD - preset) < 0.01 ? Color.accentColor : Color.secondary.opacity(0.16))
                                    .foregroundColor(abs(orchestrator.dailyBudgetUSD - preset) < 0.01 ? .white : .primary)
                                    .cornerRadius(7)
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Per-Model Breakdown
                VStack(alignment: .leading, spacing: 8) {
                    Text(preferences.tr("Phân bổ theo Model", "Usage by Model"))
                        .font(.system(size: 13, weight: .bold))

                    if summary.byModel.isEmpty {
                        Text(preferences.tr("Chưa có lượt gọi AI nào được ghi nhận.", "No AI usage recorded yet."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(summary.byModel.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 8) {
                                Text(row.model)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(Self.formatTokenCount(row.tokens)) tok")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                                if row.usd == 0.0 {
                                    Text(L10n.tr("MIỄN PHÍ", "FREE"))
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.18))
                                        .foregroundColor(.green)
                                        .clipShape(Capsule())
                                } else {
                                    Text(Self.formatUSD(row.usd))
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundColor(.primary)
                                }
                            }
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Recent Records + Reset
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(preferences.tr("Lịch sử gần đây (\(orchestrator.usageRecords.count))", "Recent Calls ({0})", values: ["\(orchestrator.usageRecords.count)"]))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Button(role: .destructive) {
                            showResetUsageAlert = true
                        } label: {
                            Label(preferences.tr("Đặt lại", "Reset Stats"), systemImage: "trash")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(.borderless)
                        .disabled(orchestrator.usageRecords.isEmpty)
                    }

                    ForEach(Array(orchestrator.usageRecords.suffix(15).reversed())) { rec in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(rec.providerName) • \(rec.modelID)")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                Text("\(rec.projectName) • \(Self.shortTimeFormatter.string(from: rec.timestamp))")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(rec.inputTokens)→\(rec.outputTokens)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                                Text(rec.estimatedUSD == 0 ? "$0.00" : Self.formatUSD(rec.estimatedUSD))
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(rec.estimatedUSD == 0 ? .green : .primary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func metricCard(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .monospaced))
                .foregroundColor(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(10)
    }

    // MARK: - Helpers

    private static let blockedBinaryExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db",
        "p12", "pfx", "cer", "crt", "der", "p8", "key", "mobileprovision", "provisionprofile",
        "keystore", "jks", "exe", "dll", "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    private static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    private static func isRegularNonSymlinkFile(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
    }

    private static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
        var current = root
        for part in components {
            current = current.appendingPathComponent(String(part))
            if isSymbolicLinkViaLstat(current.path) {
                return true
            }
        }
        return false
    }

    private static func utf16Offset(forOneBasedLine targetLine: Int, in text: String) -> Int {
        guard targetLine > 1 else { return 0 }
        let ns = text as NSString
        var currentLine = 1
        var offset = 0
        while offset < ns.length && currentLine < targetLine {
            let range = ns.range(of: "\n", options: [], range: NSRange(location: offset, length: ns.length - offset))
            if range.location == NSNotFound {
                return ns.length
            }
            offset = range.location + range.length
            currentLine += 1
        }
        return min(offset, ns.length)
    }

    private func openRelativeFile(_ rawPath: String, stripCallerSuffix: Bool = false, lineNumber: Int? = nil) {
        let stripped: String
        if stripCallerSuffix,
           rawPath.hasSuffix(")"),
           let suffixRange = rawPath.range(of: " (", options: .backwards) {
            stripped = String(rawPath[..<suffixRange.lowerBound])
        } else {
            stripped = rawPath
        }
        let cleaned = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WorkspaceManager.isSafeRelativeSyncPath(cleaned),
              AgentFilePatchEngine.isSafeRelativePath(cleaned),
              !AgentContextSecretGuard.isSensitivePath(cleaned),
              !Self.hasSymlinkInRelativeChain(cleaned, under: workspace.rootURL) else {
            return
        }
        let targetURL = workspace.rootURL.appendingPathComponent(cleaned)
        guard Self.isRegularNonSymlinkFile(targetURL.path),
              !Self.blockedBinaryExtensions.contains(targetURL.pathExtension.lowercased()) else {
            return
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else { return }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty,
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            return
        }

        if let lineNumber, lineNumber > 0 {
            if let onJumpToLocation {
                onJumpToLocation(targetURL, lineNumber)
            } else {
                workspace.openFile(at: targetURL)
                if let openedTab = workspace.activeTab,
                   WorkspaceManager.canonicalPath(openedTab.fileURL) == targetCanon {
                    let offset = Self.utf16Offset(forOneBasedLine: lineNumber, in: openedTab.content)
                    let clamped = max(0, min(offset, (openedTab.content as NSString).length))
                    workspace.updateSelectionOnly(NSRange(location: clamped, length: 0))
                }
            }
        } else {
            workspace.openFile(at: targetURL)
        }
        actionNotice = preferences.tr("Đã mở \(resolvedRel)", "Opened {0}", values: ["\(resolvedRel)"])
        dismiss()
    }

    private func diffLineColor(_ line: String, palette: IDEColorPalette) -> Color {
        if line.hasPrefix("+") { return .green }
        if line.hasPrefix("-") { return .red }
        return Color(hex: palette.foreground)
    }

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    private static func formatTokenCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    private static func formatUSD(_ value: Double) -> String {
        if value > 0 && value < 0.01 {
            return String(format: "$%.4f", value)
        }
        return String(format: "$%.2f", value)
    }
}
