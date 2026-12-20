import Darwin
import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - #12 Dual-File Split Editor Sheet

public struct DualFileSplitEditorSheet: View {
    @Environment(\.appInteractions) var appInteractions
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences

    private struct SplitPaneState {
        var relativePath: String = ""
        var content: String = ""
        var savedContent: String = ""
        var loadError: String? = nil

        var isDirty: Bool {
            !relativePath.isEmpty && loadError == nil && content != savedContent
        }

        var lineCount: Int {
            guard !content.isEmpty else { return 1 }
            return content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").count
        }
    }

    private enum LayoutMode: String, CaseIterable {
        case auto
        case sideBySide
        case stacked
    }

    private struct PendingPaneSwitch: Identifiable {
        let id = UUID()
        let isA: Bool
        let relativePath: String
    }

    @State private var availableFiles: [String] = []
    @State private var capturedWorkspaceRoot: String = ""
    @State private var paneA = SplitPaneState()
    @State private var paneB = SplitPaneState()
    @State private var layoutMode: LayoutMode = .auto
    @State private var statusBanner: String? = nil
    @State private var errorBanner: String? = nil
    @State private var pendingPaneSwitch: PendingPaneSwitch? = nil

    public init(
        workspace: WorkspaceManager,
        preferences: EditorPreferences
    ) {
        self.workspace = workspace
        self.preferences = preferences
    }

    public var body: some View {
        let palette = preferences.activePalette

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                splitToolbar

                if let banner = statusBanner {
                    noticeBanner(text: banner, isError: false) {
                        statusBanner = nil
                    }
                }
                if let err = errorBanner {
                    noticeBanner(text: err, isError: true) {
                        errorBanner = nil
                    }
                }

                Divider()

                if availableFiles.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 34))
                            .foregroundColor(.secondary)
                        Text(preferences.tr("Chưa có file văn bản nào trong workspace.", "No editable text files found in workspace."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else {
                    GeometryReader { geo in
                        let useHorizontal: Bool = {
                            switch layoutMode {
                            case .sideBySide: return true
                            case .stacked: return false
                            case .auto: return geo.size.width >= 600
                            }
                        }()

                        if useHorizontal {
                            HStack(spacing: 0) {
                                splitPaneView(
                                    title: preferences.tr("Khung A", "Pane A"),
                                    pane: $paneA,
                                    palette: palette,
                                    onSelectPath: { requestSelectPath(isA: true, relativePath: $0) },
                                    onSave: { _ = savePane(isA: true) }
                                )
                                Divider()
                                splitPaneView(
                                    title: preferences.tr("Khung B", "Pane B"),
                                    pane: $paneB,
                                    palette: palette,
                                    onSelectPath: { requestSelectPath(isA: false, relativePath: $0) },
                                    onSave: { _ = savePane(isA: false) }
                                )
                            }
                        } else {
                            VStack(spacing: 0) {
                                splitPaneView(
                                    title: preferences.tr("Khung A", "Pane A"),
                                    pane: $paneA,
                                    palette: palette,
                                    onSelectPath: { requestSelectPath(isA: true, relativePath: $0) },
                                    onSave: { _ = savePane(isA: true) }
                                )
                                Divider()
                                splitPaneView(
                                    title: preferences.tr("Khung B", "Pane B"),
                                    pane: $paneB,
                                    palette: palette,
                                    onSelectPath: { requestSelectPath(isA: false, relativePath: $0) },
                                    onSave: { _ = savePane(isA: false) }
                                )
                            }
                        }
                    }
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: preferences.appLanguage == .vietnamese)
            .navigationTitle(preferences.tr("Chia đôi Editor (2 File)", "Dual-File Split Editor"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapSplitEditor()
            }
            .alert(
                preferences.tr("Có thay đổi chưa lưu", "Unsaved Changes"),
                isPresented: Binding(
                    get: { pendingPaneSwitch != nil },
                    set: { isPresented in
                        if !isPresented { pendingPaneSwitch = nil }
                    }
                ),
                presenting: pendingPaneSwitch
            ) { pending in
                Button(preferences.tr("Lưu & Chuyển", "Save & Switch")) {
                    pendingPaneSwitch = nil
                    if savePane(isA: pending.isA) {
                        if pending.isA {
                            loadPaneA(relativePath: pending.relativePath)
                        } else {
                            loadPaneB(relativePath: pending.relativePath)
                        }
                    }
                }
                Button(preferences.tr("Bỏ thay đổi", "Discard Changes"), role: .destructive) {
                    pendingPaneSwitch = nil
                    if pending.isA {
                        loadPaneA(relativePath: pending.relativePath)
                    } else {
                        loadPaneB(relativePath: pending.relativePath)
                    }
                }
                Button(preferences.tr("Hủy", "Cancel"), role: .cancel) {
                    pendingPaneSwitch = nil
                }
            } message: { pending in
                let paneLabel = pending.isA
                    ? preferences.tr("Khung A", "Pane A")
                    : preferences.tr("Khung B", "Pane B")
                let currentPath = pending.isA ? paneA.relativePath : paneB.relativePath
                Text(preferences.tr(
                    "\(paneLabel) đang có chỉnh sửa chưa lưu tại '\(currentPath)'. Bạn muốn lưu trước khi chuyển sang '\(pending.relativePath)' không?",
                    "{0} has unsaved edits in '{1}'. Save before switching to '{2}'?", values: ["\(paneLabel)", "\(currentPath)", "\(pending.relativePath)"]))
            }
        }
    }

    private var splitToolbar: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        swapPanes()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.left.arrow.right")
                            Text(preferences.tr("Đổi khung", "Swap"))
                        }
                    }

                    IDEPillButton(prominence: .prominent, tint: .green) {
                        saveBothPanes()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.down")
                            Text(preferences.tr("Lưu cả 2", "Save Both"))
                        }
                    }
                    .disabled(!paneA.isDirty && !paneB.isDirty)
                }
            }

            IDESectionTabs(selection: $layoutMode, items: [
                (LayoutMode.auto, "rectangle", preferences.tr("Tự động", "Auto")),
                (LayoutMode.sideBySide, "rectangle.split.2x1", preferences.tr("Ngang", "2-Col")),
                (LayoutMode.stacked, "rectangle.split.1x2", preferences.tr("Dọc", "Stack"))
            ])
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    @ViewBuilder
    private func splitPaneView(
        title: String,
        pane: Binding<SplitPaneState>,
        palette: IDEColorPalette,
        onSelectPath: @escaping (String) -> Void,
        onSave: @escaping () -> Void
    ) -> some View {
        let state = pane.wrappedValue
        let detectedLang: CodeLanguage = state.relativePath.isEmpty
            ? .plainText
            : CodeLanguage.detect(
                from: workspace.rootURL.appendingPathComponent(state.relativePath),
                contentSample: String(state.content.prefix(1200))
            )

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Menu {
                    if !workspace.openTabs.isEmpty {
                        Section(preferences.tr("Tab đang mở", "Open Tabs")) {
                            ForEach(workspace.openTabs) { tab in
                                if !tab.isReadOnlyLargeFile,
                                   !tab.requiresDiskReview,
                                   let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
                                   !AgentContextSecretGuard.isSensitivePath(rel),
                                   !InspectorFileSecurity.binaryExtensions.contains(tab.fileURL.pathExtension.lowercased()) {
                                    Button(rel) {
                                        onSelectPath(rel)
                                    }
                                }
                            }
                        }
                    }
                    Section(preferences.tr("File trong Workspace", "Workspace Files")) {
                        ForEach(availableFiles.prefix(80), id: \.self) { rel in
                            Button(rel) {
                                onSelectPath(rel)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 11))
                            .foregroundColor(.accentColor)
                        Text(state.relativePath.isEmpty ? title : state.relativePath)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if state.isDirty {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(6)
                }

                Spacer()

                Text("\(detectedLang.shortBadgeName) • \(state.lineCount)L")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)

                Button {
                    onSave()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(state.isDirty ? .green : .secondary)
                }
                .disabled(!state.isDirty)
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(hex: palette.headerBackground).opacity(0.9))

            Divider()

            if let loadErr = state.loadError {
                Text(loadErr)
                    .font(.system(size: 11.5))
                    .foregroundColor(.red)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                TextEditor(text: pane.content)
                    .font(.system(size: max(11, min(preferences.fontSize, 18)), design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bootstrapSplitEditor() {
        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        availableFiles = InspectorFileSecurity.listSafeWorkspaceFiles(workspace: workspace, includeBinaries: false)
        guard !availableFiles.isEmpty else { return }

        if paneA.relativePath.isEmpty {
            if let active = workspace.activeTab,
               !active.isReadOnlyLargeFile,
               !active.requiresDiskReview,
               let rel = workspace.relativePathIfInsideRoot(active.fileURL),
               availableFiles.contains(rel) {
                loadPaneA(relativePath: rel)
            } else {
                loadPaneA(relativePath: availableFiles[0])
            }
        }

        if paneB.relativePath.isEmpty {
            let secondTab = workspace.openTabs.compactMap { tab -> String? in
                guard !tab.isReadOnlyLargeFile,
                      !tab.requiresDiskReview,
                      let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
                      rel != paneA.relativePath,
                      availableFiles.contains(rel) else { return nil }
                return rel
            }.first
            let fallback = availableFiles.first(where: { $0 != paneA.relativePath }) ?? paneA.relativePath
            loadPaneB(relativePath: secondTab ?? fallback)
        }
    }

    private func requestSelectPath(isA: Bool, relativePath: String) {
        let current = isA ? paneA : paneB
        if current.isDirty {
            pendingPaneSwitch = PendingPaneSwitch(isA: isA, relativePath: relativePath)
            return
        }
        if isA {
            loadPaneA(relativePath: relativePath)
        } else {
            loadPaneB(relativePath: relativePath)
        }
    }

    private func loadPaneA(relativePath: String) {
        paneA = loadPaneState(relativePath: relativePath)
    }

    private func loadPaneB(relativePath: String) {
        paneB = loadPaneState(relativePath: relativePath)
    }

    private func panesReferToSameFile(_ first: SplitPaneState, _ second: SplitPaneState) -> Bool {
        guard !first.relativePath.isEmpty, !second.relativePath.isEmpty else { return false }
        if first.relativePath == second.relativePath { return true }
        let urlA = workspace.rootURL.appendingPathComponent(first.relativePath)
        let urlB = workspace.rootURL.appendingPathComponent(second.relativePath)
        return WorkspaceManager.canonicalPath(urlA) == WorkspaceManager.canonicalPath(urlB)
    }

    private func loadPaneState(relativePath: String) -> SplitPaneState {
        guard let resolved = InspectorFileSecurity.resolveExistingSafeFile(relativePath: relativePath, workspace: workspace) else {
            return SplitPaneState(
                relativePath: relativePath,
                content: "",
                savedContent: "",
                loadError: preferences.tr("Không thể mở file (ngoài workspace hoặc file nhạy cảm).", "Blocked: file is outside workspace root or sensitive.")
            )
        }

        let targetCanon = WorkspaceManager.canonicalPath(resolved.url)
        if let openTab = workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == targetCanon }) {
            if openTab.isReadOnlyLargeFile || openTab.requiresDiskReview {
                return SplitPaneState(
                    relativePath: resolved.relativePath,
                    content: "",
                    savedContent: "",
                    loadError: preferences.tr(
                        "File đang mở ở chế độ chỉ đọc (file lớn) hoặc cần duyệt xung đột trước khi sửa.",
                        "File is open in read-only large-file mode or requires disk review before editing."
                    )
                )
            }
            return SplitPaneState(
                relativePath: resolved.relativePath,
                content: openTab.content,
                savedContent: openTab.savedContent,
                loadError: nil
            )
        }

        if let text = TextFileTransaction.readSnapshot(at: resolved.url, maxBytes: 1_048_576) {
            return SplitPaneState(
                relativePath: resolved.relativePath,
                content: text,
                savedContent: text,
                loadError: nil
            )
        }

        return SplitPaneState(
            relativePath: resolved.relativePath,
            content: "",
            savedContent: "",
            loadError: preferences.tr("Không đọc được nội dung UTF-8 (file nhị phân hoặc quá 1 MiB).", "Could not read UTF-8 text (binary or > 1 MiB).")
        )
    }

    private func swapPanes() {
        let temp = paneA
        paneA = paneB
        paneB = temp
        statusBanner = preferences.tr("Đã đổi vị trí Khung A ↔ Khung B.", "Swapped Pane A ↔ Pane B.")
    }

    private func saveBothPanes() {
        let sameFile = panesReferToSameFile(paneA, paneB)
        if sameFile && paneA.isDirty && paneB.isDirty {
            if paneA.content != paneB.content {
                errorBanner = preferences.tr(
                    "Xung đột: Cả Khung A và Khung B đều có sửa đổi khác nhau cho '\(paneA.relativePath)'. Hãy lưu từng khung để chọn phiên bản cần giữ.",
                    "Conflict: Both Pane A and Pane B have different unsaved edits to '{0}'. Save one pane individually to choose which version to keep.", values: ["\(paneA.relativePath)"])
                return
            }
            _ = savePane(isA: true)
            return
        }
        if paneA.isDirty {
            _ = savePane(isA: true)
        }
        if paneB.isDirty {
            _ = savePane(isA: false)
        }
    }

    @discardableResult
    private func savePane(isA: Bool) -> Bool {
        guard !appInteractions.isLocked() else { return false }
        let state = isA ? paneA : paneB
        guard !state.relativePath.isEmpty, state.loadError == nil else { return false }
        guard !workspace.isApplyingAgentCheckpoint else {
            errorBanner = preferences.tr("Đang áp dụng Checkpoint, vui lòng thử lưu lại sau.", "A checkpoint operation is in progress; please wait before saving.")
            return false
        }
        guard !capturedWorkspaceRoot.isEmpty,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedWorkspaceRoot else {
            errorBanner = preferences.tr("Workspace đã thay đổi. Đóng và mở lại Split Editor để tránh ghi nhầm project.", "Workspace changed. Reopen Split Editor before saving.")
            return false
        }
        guard let resolved = InspectorFileSecurity.resolveSafeOutputFile(relativePath: state.relativePath, workspace: workspace) else {
            errorBanner = preferences.tr("Đường dẫn không hợp lệ hoặc nhạy cảm.", "Rejected unsafe or sensitive target path.")
            return false
        }

        let savedCanon = WorkspaceManager.canonicalPath(resolved.url)
        if let existingTab = workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == savedCanon }),
           (existingTab.isReadOnlyLargeFile || existingTab.requiresDiskReview) {
            errorBanner = preferences.tr(
                "Không thể ghi đè file đang ở chế độ chỉ đọc hoặc chờ duyệt xung đột.",
                "Cannot overwrite a file open in read-only large-file or disk-review mode."
            )
            return false
        }

        do {
            workspace.cancelPendingAutoSaves()
            try TextFileTransaction.write(state.content, to: resolved.url)
            if let tabIdx = workspace.openTabs.firstIndex(where: { WorkspaceManager.canonicalPath($0.fileURL) == savedCanon }) {
                let utf16Length = (state.content as NSString).length
                workspace.openTabs[tabIdx].content = state.content
                workspace.openTabs[tabIdx].savedContent = state.content
                workspace.openTabs[tabIdx].isRecoveredDraft = false
                workspace.openTabs[tabIdx].requiresDiskReview = false
                workspace.openTabs[tabIdx].selectedRangeLocation = min(workspace.openTabs[tabIdx].selectedRangeLocation, utf16Length)
                workspace.openTabs[tabIdx].selectedRangeLength = 0
            }

            let sameSibling = panesReferToSameFile(paneA, paneB)
            var siblingPreservedWarning: String? = nil
            if isA {
                paneA.savedContent = state.content
                if sameSibling {
                    if paneB.isDirty && paneB.content != state.content {
                        paneB.savedContent = state.content
                        siblingPreservedWarning = preferences.tr(
                            "Đã lưu Khung A. Khung B vẫn giữ bản sửa chưa lưu riêng của cùng file này.",
                            "Saved Pane A. Pane B still holds separate unsaved edits to this file."
                        )
                    } else {
                        paneB.content = state.content
                        paneB.savedContent = state.content
                    }
                }
            } else {
                paneB.savedContent = state.content
                if sameSibling {
                    if paneA.isDirty && paneA.content != state.content {
                        paneA.savedContent = state.content
                        siblingPreservedWarning = preferences.tr(
                            "Đã lưu Khung B. Khung A vẫn giữ bản sửa chưa lưu riêng của cùng file này.",
                            "Saved Pane B. Pane A still holds separate unsaved edits to this file."
                        )
                    } else {
                        paneA.content = state.content
                        paneA.savedContent = state.content
                    }
                }
            }

            // Emit single outbound workspace mutation (handles PC Sync + SFTP mirror once) without double SFTP upload.
            if !workspace.suppressOutboundSyncEvents {
                workspace.onWorkspaceMutation?(.upsertFile(relativePath: resolved.relativePath, content: state.content))
            }
            workspace.recomputeAllFileStatuses()
            workspace.onFileSavedOrChanged?()
            errorBanner = siblingPreservedWarning
            statusBanner = preferences.tr("Đã lưu \(resolved.relativePath)", "Saved {0}", values: ["\(resolved.relativePath)"])
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    @ViewBuilder
    private func noticeBanner(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }
}
