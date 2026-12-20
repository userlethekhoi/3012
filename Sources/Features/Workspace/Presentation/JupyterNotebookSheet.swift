import Darwin
import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - #13 Jupyter Notebook (.ipynb) Studio Sheet

public struct JupyterNotebookSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var preferences: EditorPreferences
    public let initialRelativePath: String?

    @State private var notebookFiles: [String] = []
    @State private var capturedWorkspaceRoot: String = ""
    @State private var selectedRelativePath: String = ""
    @State private var document = JupyterNotebookDocument(languageName: "python", cells: [])
    @State private var runningCellID: String? = nil
    @State private var isRunningAll: Bool = false
    @State private var notebookRunTask: Task<Void, Never>? = nil
    @State private var nextExecutionCount: Int = 1
    @State private var editingMarkdownCellIDs: Set<String> = []
    @State private var hasUnsavedChanges: Bool = false
    @State private var statusBanner: String? = nil
    @State private var errorBanner: String? = nil

    private var isExecutingNotebook: Bool {
        runningCellID != nil || isRunningAll
    }

    public init(
        workspace: WorkspaceManager,
        runner: CodeRunnerService,
        sshService: SSHWorkspaceService,
        preferences: EditorPreferences,
        initialRelativePath: String? = nil
    ) {
        self.workspace = workspace
        self.runner = runner
        self.sshService = sshService
        self.preferences = preferences
        self.initialRelativePath = initialRelativePath
    }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                notebookToolbar

                if let banner = statusBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.system(size: 12))
                        Text(banner)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(2)
                        Spacer()
                        Button { statusBanner = nil } label: {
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

                if let err = errorBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                            .font(.system(size: 12))
                        Text(err)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.red)
                            .lineLimit(3)
                        Spacer()
                        Button { errorBanner = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.12))
                }

                Divider()

                if selectedRelativePath.isEmpty {
                    emptyNotebookView
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(document.cells) { cell in
                                notebookCellCard(cell: cell, palette: palette)
                            }

                            HStack(spacing: 8) {
                                IDEPillButton(prominence: .secondary, tint: .accentColor) {
                                    appendCell(kind: .code)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                        Text(preferences.tr("Ô Code", "Code Cell"))
                                    }
                                }
                                .disabled(isExecutingNotebook)

                                IDEPillButton(prominence: .secondary, tint: .purple) {
                                    appendCell(kind: .markdown)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                        Text(preferences.tr("Ô Markdown", "Markdown Cell"))
                                    }
                                }
                                .disabled(isExecutingNotebook)

                                Spacer()
                            }
                            .padding(.top, 4)
                        }
                        .padding(12)
                    }
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: preferences.appLanguage == .vietnamese)
            .navigationTitle(L10n.tr("Sổ tay Jupyter (.ipynb)", "Jupyter Notebook (.ipynb)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapNotebooks()
            }
            .onDisappear {
                notebookRunTask?.cancel()
                notebookRunTask = nil
            }
            .onChange(of: workspace.rootURL) { _ in
                notebookRunTask?.cancel()
                notebookRunTask = nil
            }
        }
    }

    private var notebookToolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    if notebookFiles.isEmpty {
                        Text(preferences.tr("Chưa có file .ipynb", "No .ipynb files yet"))
                    } else {
                        ForEach(notebookFiles, id: \.self) { path in
                            Button(path) {
                                loadNotebook(relativePath: path)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.text")
                            .foregroundColor(.orange)
                        Text(selectedRelativePath.isEmpty
                             ? preferences.tr("Chọn file .ipynb", "Pick .ipynb file")
                             : selectedRelativePath)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if hasUnsavedChanges {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(8)
                }
                .disabled(isExecutingNotebook)

                Spacer()

                Menu {
                    Button(L10n.tr("Python 3 (SSH / Đám mây)", "Python 3 (SSH / Cloud)")) {
                        document.languageName = "python"
                        hasUnsavedChanges = true
                    }
                    Button(L10n.tr("JavaScript (QuickJS trên máy)", "JavaScript (Local QuickJS)")) {
                        document.languageName = "javascript"
                        hasUnsavedChanges = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "terminal")
                            .font(.system(size: 11))
                        Text(document.languageName.uppercased())
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundColor(.accentColor)
                    .cornerRadius(6)
                }
                .disabled(isExecutingNotebook)
            }

            HStack(spacing: 8) {
                IDEPillButton(prominence: .secondary, tint: .orange) {
                    createSampleNotebook()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.badge.plus")
                        Text(preferences.tr("Tạo mẫu .ipynb", "New Sample"))
                    }
                }
                .disabled(isExecutingNotebook)

                IDEPillButton(prominence: .prominent, tint: .accentColor) {
                    startNotebookRunAll()
                } label: {
                    HStack(spacing: 4) {
                        if isRunningAll {
                            ProgressView().scaleEffect(0.7)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(preferences.tr("Chạy tất cả", "Run All"))
                    }
                }
                .disabled(selectedRelativePath.isEmpty || isExecutingNotebook)

                Spacer()

                IDEPillButton(prominence: .prominent, tint: .green) {
                    saveNotebook()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.down")
                        Text(preferences.tr("Lưu .ipynb", "Save"))
                    }
                }
                .disabled(selectedRelativePath.isEmpty || isExecutingNotebook)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var emptyNotebookView: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.text")
                .font(.system(size: 38))
                .foregroundColor(.orange)
            Text(preferences.tr("Jupyter Notebook Studio (.ipynb)", "Jupyter Notebook Studio (.ipynb)"))
                .font(.headline)
            Text(preferences.tr(
                "Mở file .ipynb trong workspace hoặc tạo notebook mẫu để chỉnh sửa ô Markdown / Code và chạy ngay bằng QuickJS cục bộ hoặc Python (SSH / Cloud).",
                "Open a workspace .ipynb notebook or create a sample notebook to edit Markdown & Code cells and execute via local QuickJS or Python (SSH / Cloud)."
            ))
            .font(.caption)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 28)

            IDEActionButton(prominence: .prominent, tint: .orange, fullWidth: false) {
                createSampleNotebook()
            } label: {
                Label(preferences.tr("Tạo notebook_demo.ipynb", "Create notebook_demo.ipynb"), systemImage: "plus")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func notebookCellCard(cell: NotebookCell, palette: IDEColorPalette) -> some View {
        let cellID = cell.id
        let currentIndex = document.cells.firstIndex(where: { $0.id == cellID })
        let isRunningThis = (runningCellID == cellID)
        let isMarkdownPreview = (cell.kind == .markdown && !editingMarkdownCellIDs.contains(cellID))
        let sourceBinding = Binding<String>(
            get: {
                guard let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) else { return "" }
                return document.cells[resolvedIdx].source
            },
            set: { newValue in
                guard let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) else { return }
                document.cells[resolvedIdx].source = newValue
                hasUnsavedChanges = true
            }
        )

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if cell.kind == .code {
                    let badge = cell.executionCount.map { "In [\($0)]:" } ?? "In [ ]:"
                    Text(badge)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.accentColor)
                } else {
                    Text(cell.kind == .markdown ? "MARKDOWN" : "RAW")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.15))
                        .foregroundColor(.purple)
                        .cornerRadius(4)
                }

                Spacer()

                if cell.kind == .markdown {
                    Button {
                        if editingMarkdownCellIDs.contains(cell.id) {
                            editingMarkdownCellIDs.remove(cell.id)
                        } else {
                            editingMarkdownCellIDs.insert(cell.id)
                        }
                    } label: {
                        Image(systemName: isMarkdownPreview ? "pencil" : "eye")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                }

                if cell.kind == .code {
                    IDEPillButton(prominence: .prominent, tint: .accentColor) {
                        startNotebookCellRun(cellID: cell.id)
                    } label: {
                        HStack(spacing: 4) {
                            if isRunningThis {
                                ProgressView().scaleEffect(0.65)
                            } else {
                                Image(systemName: "play.fill")
                            }
                            Text(preferences.tr("Chạy", "Run"))
                        }
                    }
                    .disabled(isExecutingNotebook)
                }

                Button {
                    if let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) {
                        moveCell(from: resolvedIdx, offset: -1)
                    }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11))
                }
                .disabled((currentIndex ?? 0) == 0 || isExecutingNotebook)
                .buttonStyle(.borderless)

                Button {
                    if let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) {
                        moveCell(from: resolvedIdx, offset: 1)
                    }
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11))
                }
                .disabled((currentIndex ?? document.cells.count) >= document.cells.count - 1 || isExecutingNotebook)
                .buttonStyle(.borderless)

                Button(role: .destructive) {
                    if let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) {
                        deleteCell(at: resolvedIdx)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .foregroundColor(.red)
                }
                .disabled(isExecutingNotebook)
                .buttonStyle(.borderless)
            }

            if isMarkdownPreview {
                VStack(alignment: .leading, spacing: 4) {
                    Text(cell.source.isEmpty ? preferences.tr("(Ô Markdown trống — bấm biểu tượng bút để sửa)", "(Empty Markdown cell — tap pencil to edit)") : cell.source)
                        .font(.system(size: 13))
                        .foregroundColor(cell.source.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(8)
                .onTapGesture {
                    editingMarkdownCellIDs.insert(cell.id)
                }
            } else {
                TextEditor(text: sourceBinding)
                    .font(.system(size: 12.5, design: cell.kind == .code ? .monospaced : .default))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .frame(minHeight: cell.kind == .code ? 76 : 60, maxHeight: 200)
                    .padding(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.28), lineWidth: 1)
                    )
            }

            if cell.kind == .code && !cell.outputs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(preferences.tr("Kết quả đầu ra", "Cell Output"))
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = cell.outputs.joined(separator: "\n")
                            statusBanner = preferences.tr("Đã chép kết quả ô code.", "Copied cell output.")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)

                        Button {
                            if let resolvedIdx = document.cells.firstIndex(where: { $0.id == cellID }) {
                                document.cells[resolvedIdx].outputs = []
                                hasUnsavedChanges = true
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }

                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(cell.outputs.joined(separator: "\n"))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .padding(8)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(7)
                }
            }
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(11)
    }

    private func bootstrapNotebooks() {
        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        refreshNotebookList()
        if let initial = initialRelativePath,
           !initial.isEmpty,
           notebookFiles.contains(initial) {
            loadNotebook(relativePath: initial)
        } else if let active = workspace.activeTab,
                  active.fileURL.pathExtension.lowercased() == "ipynb",
                  let rel = workspace.relativePathIfInsideRoot(active.fileURL),
                  notebookFiles.contains(rel) {
            loadNotebook(relativePath: rel)
        } else if let first = notebookFiles.first, selectedRelativePath.isEmpty {
            loadNotebook(relativePath: first)
        }
    }

    private func refreshNotebookList() {
        notebookFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: false)
            .filter { $0.lowercased().hasSuffix(".ipynb") }
    }

    private func loadNotebook(relativePath: String) {
        guard !isExecutingNotebook else { return }
        guard let resolved = InspectorFileSecurity.resolveExistingSafeFile(relativePath: relativePath, workspace: workspace),
              let read = InspectorFileSecurity.readBoundedData(at: resolved.url, maxBytes: 4 * 1024 * 1024) else {
            errorBanner = preferences.tr("Không thể đọc file notebook.", "Could not read notebook file.")
            return
        }
        do {
            let parsed = try JupyterNotebookCore.parse(data: read.data)
            capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
            selectedRelativePath = resolved.relativePath
            document = parsed
            let maxCount = parsed.cells.compactMap(\.executionCount).max() ?? 0
            nextExecutionCount = maxCount + 1
            hasUnsavedChanges = false
            errorBanner = nil
            statusBanner = preferences.tr("Đã mở \(resolved.relativePath) (\(parsed.cells.count) ô)", "Loaded {0} ({1} cells)", values: ["\(resolved.relativePath)", "\(parsed.cells.count)"])
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func createSampleNotebook() {
        guard !isExecutingNotebook else { return }
        guard !workspace.isApplyingAgentCheckpoint else {
            errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lại sau.", "A checkpoint operation is running; please wait.")
            return
        }
        let sample = JupyterNotebookDocument(
            languageName: "python",
            cells: [
                NotebookCell(
                    id: "intro-md",
                    kind: .markdown,
                    source: "# 3012 Notebook Studio\n\nEdit Markdown & Code cells, run Python (SSH / Cloud) or switch kernel to JavaScript (Local QuickJS), and save valid nbformat 4 `.ipynb`."
                ),
                NotebookCell(
                    id: "sample-code-1",
                    kind: .code,
                    source: "nums = [1, 2, 3, 4, 5]\nprint('Squares:', [n * n for n in nums])\nprint('Sum:', sum(nums))"
                )
            ]
        )

        let relPath = InspectorFileSecurity.uniqueExportRelativePath(
            stem: "notebook_demo",
            suffix: "",
            ext: "ipynb",
            directory: "",
            workspaceRoot: workspace.rootURL
        )
        guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: relPath, workspace: workspace) else {
            errorBanner = preferences.tr("Không thể tạo đường dẫn an toàn cho notebook mẫu.", "Could not resolve safe path for sample notebook.")
            return
        }

        do {
            let data = try JupyterNotebookCore.serialize(sample)
            guard let jsonText = String(data: data, encoding: .utf8) else {
                throw JupyterNotebookError.invalidJSON
            }
            try TextFileTransaction.write(jsonText, to: resolved.url)
            capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
            if !workspace.suppressOutboundSyncEvents {
                workspace.onWorkspaceMutation?(.upsertFile(relativePath: resolved.relativePath, content: jsonText))
            }
            workspace.reloadTree()
            workspace.onFileSavedOrChanged?()
            refreshNotebookList()
            selectedRelativePath = resolved.relativePath
            document = sample
            nextExecutionCount = 1
            hasUnsavedChanges = false
            errorBanner = nil
            statusBanner = preferences.tr("Đã tạo \(resolved.relativePath)", "Created {0}", values: ["\(resolved.relativePath)"])
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func appendCell(kind: NotebookCellKind) {
        guard !isExecutingNotebook else { return }
        let newCell = NotebookCell(
            id: "cell-\(UUID().uuidString.prefix(8))",
            kind: kind,
            source: kind == .markdown ? "## Section Notes" : ""
        )
        document.cells.append(newCell)
        if kind == .markdown {
            editingMarkdownCellIDs.insert(newCell.id)
        }
        hasUnsavedChanges = true
    }

    private func moveCell(from index: Int, offset: Int) {
        guard !isExecutingNotebook else { return }
        let dest = index + offset
        guard document.cells.indices.contains(index), document.cells.indices.contains(dest) else { return }
        document.cells.swapAt(index, dest)
        hasUnsavedChanges = true
    }

    private func deleteCell(at index: Int) {
        guard !isExecutingNotebook else { return }
        guard document.cells.indices.contains(index) else { return }
        let removed = document.cells.remove(at: index)
        editingMarkdownCellIDs.remove(removed.id)
        hasUnsavedChanges = true
    }

    private func startNotebookRunAll() {
        guard !appInteractions.isLocked() else { return }
        guard !isExecutingNotebook else { return }
        notebookRunTask?.cancel()
        notebookRunTask = Task { @MainActor in
            await runAllCodeCells()
            notebookRunTask = nil
        }
    }

    private func startNotebookCellRun(cellID: String) {
        guard !appInteractions.isLocked() else { return }
        guard !isExecutingNotebook else { return }
        notebookRunTask?.cancel()
        notebookRunTask = Task { @MainActor in
            await runCodeCell(cellID: cellID)
            notebookRunTask = nil
        }
    }

    @MainActor
    private func runAllCodeCells() async {
        guard !appInteractions.isLocked(), !Task.isCancelled else { return }
        guard !isExecutingNotebook else { return }
        let capturedRoot = capturedWorkspaceRoot.isEmpty
            ? WorkspaceManager.canonicalPath(workspace.rootURL)
            : capturedWorkspaceRoot
        let capturedPath = selectedRelativePath
        guard !capturedPath.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else {
            return
        }

        isRunningAll = true
        defer { isRunningAll = false }
        let codeCellIDs = document.cells.filter { $0.kind == .code }.map(\.id)
        for cellID in codeCellIDs {
            guard !Task.isCancelled,
                  !appInteractions.isLocked(),
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                  selectedRelativePath == capturedPath else {
                break
            }
            await runCodeCell(cellID: cellID)
        }
    }

    @MainActor
    private func runCodeCell(cellID: String) async {
        guard !appInteractions.isLocked(), !Task.isCancelled else { return }
        guard runningCellID == nil else { return }
        let capturedRoot = capturedWorkspaceRoot.isEmpty
            ? WorkspaceManager.canonicalPath(workspace.rootURL)
            : capturedWorkspaceRoot
        let capturedPath = selectedRelativePath
        guard !capturedPath.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              let startIdx = document.cells.firstIndex(where: { $0.id == cellID }) else {
            return
        }

        let cell = document.cells[startIdx]
        guard cell.kind == .code else { return }
        let trimmed = cell.source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            document.cells[startIdx].outputs = ["(Empty cell)"]
            return
        }

        runningCellID = cell.id
        defer { runningCellID = nil }

        let langLower = document.languageName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isJavaScript = (langLower == "javascript" || langLower == "js" || langLower == "typescript" || langLower == "ts")
        let targetLanguage: CodeLanguage = isJavaScript ? .javascript : .python
        let virtualFileName = isJavaScript ? "notebook_cell.js" : "notebook_cell.py"

        let result = await runner.executeCodeSnapshot(
            code: cell.source,
            language: targetLanguage,
            fileName: virtualFileName,
            stdin: "",
            sshService: isJavaScript ? nil : sshService,
            projectRoot: nil,
            entryPath: nil,
            bypassCache: true
        )

        guard !Task.isCancelled,
              !appInteractions.isLocked(),
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              selectedRelativePath == capturedPath,
              let currentIdx = document.cells.firstIndex(where: { $0.id == cell.id }) else {
            return
        }
        document.cells[currentIdx].executionCount = nextExecutionCount
        nextExecutionCount += 1
        let footer = "[\(result.backend) • \(result.durationMs) ms]"
        document.cells[currentIdx].outputs = [result.output, footer]
        hasUnsavedChanges = true
    }

    private func saveNotebook() {
        guard !appInteractions.isLocked() else { return }
        guard !selectedRelativePath.isEmpty, !isExecutingNotebook else { return }
        guard !workspace.isApplyingAgentCheckpoint else {
            errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lưu lại sau.", "A checkpoint operation is in progress; please wait before saving.")
            return
        }
        guard !capturedWorkspaceRoot.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedWorkspaceRoot else {
            errorBanner = preferences.tr("Workspace đã thay đổi. Mở lại Notebook Studio để tránh ghi nhầm project.", "Workspace changed. Reopen Notebook Studio before saving.")
            return
        }
        guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: selectedRelativePath, workspace: workspace) else {
            errorBanner = preferences.tr("Đường dẫn notebook không hợp lệ hoặc nhạy cảm.", "Blocked unsafe or sensitive notebook path.")
            return
        }

        let savedCanon = WorkspaceManager.canonicalPath(resolved.url)
        if let existingTab = workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == savedCanon }),
           (existingTab.isReadOnlyLargeFile || existingTab.requiresDiskReview) {
            errorBanner = preferences.tr(
                "Không thể ghi đè file đang mở ở chế độ chỉ đọc hoặc chờ duyệt xung đột.",
                "Cannot overwrite a notebook open in read-only large-file or disk-review mode."
            )
            return
        }

        do {
            workspace.cancelPendingAutoSaves()
            let data = try JupyterNotebookCore.serialize(document)
            guard let jsonText = String(data: data, encoding: .utf8) else {
                throw JupyterNotebookError.invalidJSON
            }
            try TextFileTransaction.write(jsonText, to: resolved.url)
            if let tabIdx = workspace.openTabs.firstIndex(where: { WorkspaceManager.canonicalPath($0.fileURL) == savedCanon }) {
                let utf16Length = (jsonText as NSString).length
                workspace.openTabs[tabIdx].content = jsonText
                workspace.openTabs[tabIdx].savedContent = jsonText
                workspace.openTabs[tabIdx].isRecoveredDraft = false
                workspace.openTabs[tabIdx].requiresDiskReview = false
                workspace.openTabs[tabIdx].selectedRangeLocation = min(workspace.openTabs[tabIdx].selectedRangeLocation, utf16Length)
                workspace.openTabs[tabIdx].selectedRangeLength = 0
            }
            if !workspace.suppressOutboundSyncEvents {
                workspace.onWorkspaceMutation?(.upsertFile(relativePath: resolved.relativePath, content: jsonText))
            }
            workspace.reloadTree()
            workspace.onFileSavedOrChanged?()
            hasUnsavedChanges = false
            errorBanner = nil
            statusBanner = preferences.tr("Đã lưu nbformat 4: \(resolved.relativePath)", "Saved nbformat 4: {0}", values: ["\(resolved.relativePath)"])
        } catch {
            errorBanner = error.localizedDescription
        }
    }
}
