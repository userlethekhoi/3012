import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Persisted UserDefaults Keys for Editor Pro Toggles (#8, #15)

public enum EditorProSettingsKeys {
    public static let enableStickyScroll = "3012.editor.enableStickyScroll"
    public static let enableVimQuickBar = "3012.editor.enableVimQuickBar"
    public static let enableThreeFingerTabSwipe = "3012.editor.enableThreeFingerTabSwipe"
}

// MARK: - Unified Editor Pro Tools Sheet (#8–#15)

public struct EditorProToolsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var preferences: EditorPreferences

    public var initialTab: Int
    public var onJumpToLine: ((Int) -> Void)?
    public var onReplaceActiveContent: ((String) -> Void)?
    public var onReplaceActiveRange: ((NSRange, String) -> Void)?

    private enum ProTab: Int, CaseIterable {
        case searchReplace = 0
        case bookmarksTodos = 1
        case foldColorsVim = 2
        case splitViewers = 3
    }

    private enum ActiveViewerSheet: Identifiable {
        case dualSplit
        case notebook(initialPath: String?)
        case hexAsset(initialPath: String?)

        var id: String {
            switch self {
            case .dualSplit: return "dualSplit"
            case .notebook(let p): return "notebook:\(p ?? "")"
            case .hexAsset(let p): return "hexAsset:\(p ?? "")"
            }
        }
    }

    private static let binaryExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "p12", "pfx", "cer", "crt", "der", "p8",
        "key", "mobileprovision", "provisionprofile", "keystore", "jks", "exe", "dll",
        "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg"
    ]

    @State private var selectedTab: ProTab
    @State private var actionNotice: String? = nil
    @State private var errorNotice: String? = nil
    @State private var activeViewerSheet: ActiveViewerSheet? = nil

    private struct CachedReplaceDiff {
        let lines: [String]
        let addedCount: Int
        let removedCount: Int
    }

    private struct DocumentParseKey: Equatable {
        let tabID: URL?
        let content: String
        let langHint: String
        let isSensitive: Bool
        let needsDecorations: Bool
    }

    private struct CursorScopeKey: Equatable {
        let tabID: URL?
        let cursorLocation: Int
        let contentLength: Int
        let isSensitive: Bool
        let needsDecorations: Bool
    }

    // Tab 0 — Search & Replace (#10)
    @State private var searchQuery: String = ""
    @State private var replaceQuery: String = ""
    @State private var globPattern: String = ""
    @State private var isRegexSearch: Bool = false
    @State private var isCaseSensitive: Bool = false
    @State private var searchMatches: [ProjectSearchMatch] = []
    @State private var replacePreviews: [ProjectReplacePreview] = []
    @State private var cachedReplaceDiffs: [String: CachedReplaceDiff] = [:]
    @State private var selectedReplacePaths: Set<String> = []
    @State private var expandedPreviewPaths: Set<String> = []
    @State private var capturedWorkspaceRoot: String = ""
    @State private var isApplyingReplace: Bool = false

    // Tab 1 — Bookmarks & TODOs (#11)
    @State private var bookmarks: [CodeBookmark] = []
    @State private var newBookmarkLabel: String = ""
    @State private var todoItems: [TodoAnnotationItem] = []
    @State private var selectedTodoTag: String = "ALL"

    private struct ResolvedInlineImage {
        let url: URL
        let relativePath: String
    }

    // Tab 2 — Fold, Colors & Vim (#8, #9, #15)
    @State private var foldedStartLines: Set<Int> = []
    @State private var cachedCurrentLine: Int = 1
    @State private var cachedFoldRegions: [CodeFoldRegion] = []
    @State private var cachedStickyChain: [CodeFoldRegion] = []
    @State private var cachedBrackets: [BracketPairSpan] = []
    @State private var cachedInlineColors: [InlineColorLiteral] = []
    @State private var cachedImageRefs: [InlineImageReference] = []
    @State private var cachedCollapsedPreview: String = ""
    @State private var cachedContentLines: [String] = []
    @State private var thumbnailCache: [String: UIImage] = [:]
    @State private var resolvedInlineImageCache: [String: ResolvedInlineImage] = [:]
    @State private var cachedSafeRelativePaths: [String] = []
    @State private var vimMode: VimMode = .normal
    @State private var vimLine: Int = 0
    @State private var vimColumn: Int = 0
    @State private var vimYankBuffer: String = ""
    @State private var vimPendingOperator: String = ""
    @State private var vimStatusMessage: String = "-- NORMAL --"
    @State private var vimCommandInput: String = ""

    @AppStorage(EditorProSettingsKeys.enableStickyScroll) private var enableStickyScroll: Bool = true
    @AppStorage(EditorProSettingsKeys.enableVimQuickBar) private var enableVimQuickBar: Bool = false
    @AppStorage(EditorProSettingsKeys.enableThreeFingerTabSwipe) private var enableThreeFingerTabSwipe: Bool = true

    public init(
        workspace: WorkspaceManager,
        projectAgent: ProjectAgentService,
        runner: CodeRunnerService,
        sshService: SSHWorkspaceService,
        preferences: EditorPreferences,
        initialTab: Int = 0,
        onJumpToLine: ((Int) -> Void)? = nil,
        onReplaceActiveContent: ((String) -> Void)? = nil,
        onReplaceActiveRange: ((NSRange, String) -> Void)? = nil
    ) {
        self.workspace = workspace
        self.projectAgent = projectAgent
        self.runner = runner
        self.sshService = sshService
        self.preferences = preferences
        self.initialTab = initialTab
        self.onJumpToLine = onJumpToLine
        self.onReplaceActiveContent = onReplaceActiveContent
        self.onReplaceActiveRange = onReplaceActiveRange
        self._selectedTab = State(initialValue: ProTab(rawValue: initialTab) ?? .searchReplace)
    }

    public var body: some View {
        let palette = preferences.activePalette
        let activeTab = workspace.activeTab
        let activeSensitive = activeTab.map { isSensitiveTab($0) } ?? false
        let needsDecorations = (selectedTab == .foldColorsVim)
        let docParseKey = DocumentParseKey(
            tabID: activeTab?.id,
            content: activeSensitive ? "" : (activeTab?.content ?? ""),
            langHint: activeTab?.language.defaultExtension ?? "",
            isSensitive: activeSensitive,
            needsDecorations: needsDecorations
        )
        let cursorScopeKey = CursorScopeKey(
            tabID: activeTab?.id,
            cursorLocation: activeTab?.selectedRangeLocation ?? 0,
            contentLength: activeSensitive ? 0 : (activeTab?.content.utf16.count ?? 0),
            isSensitive: activeSensitive,
            needsDecorations: needsDecorations
        )

        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                Picker("Editor Pro Tab", selection: $selectedTab) {
                    Text(preferences.tr("Tìm/Thay", "Search")).tag(ProTab.searchReplace)
                    Text(preferences.tr("Dấu/TODO", "Marks")).tag(ProTab.bookmarksTodos)
                    Text(preferences.tr("Fold/Vim", "Fold/Vim")).tag(ProTab.foldColorsVim)
                    Text(preferences.tr("Chia/Xem", "Viewers")).tag(ProTab.splitViewers)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                if let notice = actionNotice {
                    bannerRow(text: notice, isError: false) {
                        actionNotice = nil
                    }
                }
                if let err = errorNotice {
                    bannerRow(text: err, isError: true) {
                        errorNotice = nil
                    }
                }

                Divider()

                switch selectedTab {
                case .searchReplace:
                    searchReplaceTab(palette: palette)
                case .bookmarksTodos:
                    bookmarksAndTodosTab
                case .foldColorsVim:
                    foldColorsAndVimTab(palette: palette)
                case .splitViewers:
                    splitAndViewersTab
                }
            }
            .navigationTitle(preferences.tr("Công cụ Editor Pro", "Editor Pro Tools"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(preferences.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                loadBookmarksForCurrentWorkspace()
                refreshTodos()
                syncVimCursorFromActiveTab()
                refreshActiveDecorations()
                refreshCursorScope()
                refreshInlineThumbnails()
                refreshSafeRelativePaths()
            }
            .onChange(of: selectedTab) { newTab in
                if newTab == .foldColorsVim {
                    refreshActiveDecorations()
                    refreshCursorScope()
                    refreshInlineThumbnails()
                } else if newTab == .splitViewers {
                    refreshSafeRelativePaths()
                } else if newTab == .bookmarksTodos {
                    refreshCursorScope()
                }
            }
            .onChange(of: docParseKey) { _ in
                refreshActiveDecorations()
                if selectedTab == .foldColorsVim {
                    refreshInlineThumbnails()
                }
            }
            .onChange(of: cursorScopeKey) { _ in
                refreshCursorScope()
            }
            .onChange(of: foldedStartLines) { _ in
                refreshCollapsedPreview()
            }
            .onChange(of: workspace.activeTabID) { _ in
                foldedStartLines.removeAll()
                thumbnailCache.removeAll()
                resolvedInlineImageCache.removeAll()
                syncVimCursorFromActiveTab()
                refreshActiveDecorations()
                refreshCursorScope()
                if selectedTab == .foldColorsVim {
                    refreshInlineThumbnails()
                }
            }
            .onChange(of: workspace.rootURL) { _ in
                searchMatches = []
                replacePreviews = []
                cachedReplaceDiffs = [:]
                selectedReplacePaths.removeAll()
                expandedPreviewPaths.removeAll()
                capturedWorkspaceRoot = ""
                bookmarks = []
                todoItems = []
                foldedStartLines.removeAll()
                thumbnailCache.removeAll()
                resolvedInlineImageCache.removeAll()
                loadBookmarksForCurrentWorkspace()
                refreshTodos()
                syncVimCursorFromActiveTab()
                refreshActiveDecorations()
                refreshCursorScope()
                refreshInlineThumbnails()
                refreshSafeRelativePaths()
            }
            .sheet(item: $activeViewerSheet) { viewer in
                switch viewer {
                case .dualSplit:
                    DualFileSplitEditorSheet(workspace: workspace, preferences: preferences)
                case .notebook(let initialPath):
                    JupyterNotebookSheet(
                        workspace: workspace,
                        runner: runner,
                        sshService: sshService,
                        preferences: preferences,
                        initialRelativePath: initialPath
                    )
                case .hexAsset(let initialPath):
                    HexAndAssetStudioSheet(
                        workspace: workspace,
                        preferences: preferences,
                        initialRelativePath: initialPath
                    )
                }
            }
        }
    }

    // MARK: - Tab 0: Project-Wide Search & Replace (#10)

    @ViewBuilder
    private func searchReplaceTab(palette: IDEColorPalette) -> some View {
        let groupedMatches = Dictionary(grouping: searchMatches, by: \.filePath)
        let previewMap = Dictionary(replacePreviews.map { ($0.filePath, $0) }, uniquingKeysWith: { first, _ in first })
        let orderedPaths = Array(Set(groupedMatches.keys).union(previewMap.keys))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let selectedPreviews = replacePreviews.filter { selectedReplacePaths.contains($0.filePath) }
        let totalSelectedMatches = selectedPreviews.reduce(0) { $0 + $1.matchCount }

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.accentColor)
                        Text(preferences.tr("Tìm & Thay thế toàn Project (Regex + Glob)", "Project-Wide Search & Replace (Regex + Glob)"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    TextField(preferences.tr("Từ khóa hoặc biểu thức Regex...", "Search query or regex pattern..."), text: $searchQuery)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { runProjectSearch() }

                    TextField(preferences.tr("Chuỗi thay thế (tùy chọn)...", "Replacement text (optional)..."), text: $replaceQuery)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    TextField(preferences.tr("Bộ lọc Glob (vd: *.swift, !Tests/*, !node_modules/*)", "File glob (e.g. *.swift, !Tests/*, !node_modules/*)"), text: $globPattern)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            globChip(label: preferences.tr("Tất cả", "All"), pattern: "")
                            globChip(label: "*.swift, !Tests/*", pattern: "*.swift, !Tests/*")
                            globChip(label: "*.ts, *.js, !node_modules/*", pattern: "*.ts, *.js, !node_modules/*")
                            globChip(label: "*.py", pattern: "*.py")
                        }
                    }

                    HStack(spacing: 12) {
                        Toggle("Regex", isOn: $isRegexSearch)
                            .toggleStyle(.switch)
                            .labelsHidden()
                        Text("Regex")
                            .font(.system(size: 11.5, weight: .semibold))

                        Spacer().frame(width: 8)

                        Toggle("Case", isOn: $isCaseSensitive)
                            .toggleStyle(.switch)
                            .labelsHidden()
                        Text(preferences.tr("Phân biệt HOA/thường", "Case Sensitive"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }

                    HStack(spacing: 8) {
                        IDEPillButton(prominence: .prominent, tint: .accentColor) {
                            runProjectSearch()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "magnifyingglass")
                                Text(preferences.tr("Tìm kiếm", "Search"))
                            }
                        }
                        .disabled(searchQuery.isEmpty)

                        IDEPillButton(prominence: .secondary, tint: .orange) {
                            runProjectReplacePreview()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.left.arrow.right")
                                Text(preferences.tr("Xem trước Diff", "Preview Replace"))
                            }
                        }
                        .disabled(searchQuery.isEmpty)

                        Spacer()
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if !replacePreviews.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(preferences.tr(
                                "Đã chọn \(selectedPreviews.count)/\(replacePreviews.count) file (\(totalSelectedMatches) vị trí)",
                                "Selected \(selectedPreviews.count)/\(replacePreviews.count) files (\(totalSelectedMatches) matches)"
                            ))
                            .font(.system(size: 12, weight: .bold))
                            Spacer()
                            Button(selectedReplacePaths.count == replacePreviews.count
                                   ? preferences.tr("Bỏ chọn hết", "Deselect All")
                                   : preferences.tr("Chọn tất cả", "Select All")) {
                                if selectedReplacePaths.count == replacePreviews.count {
                                    selectedReplacePaths.removeAll()
                                } else {
                                    selectedReplacePaths = Set(replacePreviews.map(\.filePath))
                                }
                            }
                            .font(.system(size: 11, weight: .semibold))
                        }

                        if selectedPreviews.count > 100 {
                            Text(preferences.tr(
                                "Checkpoint nguyên tử hỗ trợ tối đa 100 file mỗi lần áp dụng. Hãy thu hẹp Glob hoặc bỏ bớt file.",
                                "Atomic checkpoints support up to 100 files per batch. Refine your glob or deselect files."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.orange)
                        }

                        IDEActionButton(prominence: .prominent, tint: .green, compact: true) {
                            Task {
                                await applySelectedReplacementsWithCheckpoint()
                            }
                        } label: {
                            if isApplyingReplace {
                                ProgressView().scaleEffect(0.75)
                            } else {
                                Image(systemName: "checkmark.shield")
                            }
                            Text(preferences.tr(
                                "Áp dụng \(selectedPreviews.count) file kèm Checkpoint",
                                "Apply Selected with Checkpoint (\(selectedPreviews.count))"
                            ))
                        }
                        .disabled(selectedPreviews.isEmpty || selectedPreviews.count > 100 || isApplyingReplace)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                if orderedPaths.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text(preferences.tr(
                            "Nhập từ khóa và bấm Tìm kiếm hoặc Xem trước Diff.\nFile bí mật (.env, key, cert) luôn được tự động loại trừ.",
                            "Enter a query and tap Search or Preview Replace.\nSensitive files (.env, keys, certs) are always excluded automatically."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ForEach(orderedPaths, id: \.self) { filePath in
                        let fileMatches = groupedMatches[filePath] ?? []
                        let preview = previewMap[filePath]
                        let isSelected = selectedReplacePaths.contains(filePath)
                        let isExpanded = expandedPreviewPaths.contains(filePath)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                if preview != nil {
                                    Button {
                                        if isSelected {
                                            selectedReplacePaths.remove(filePath)
                                        } else {
                                            selectedReplacePaths.insert(filePath)
                                        }
                                    } label: {
                                        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                            .font(.system(size: 16))
                                            .foregroundColor(isSelected ? .accentColor : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Image(systemName: "doc.text")
                                    .font(.system(size: 12))
                                    .foregroundColor(.accentColor)

                                Text(filePath)
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer()

                                if let cachedDiff = cachedReplaceDiffs[filePath] {
                                    Text("+\(cachedDiff.addedCount)/-\(cachedDiff.removedCount)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.green)
                                }

                                let count = preview?.matchCount ?? fileMatches.reduce(0) { $0 + $1.matchCount }
                                Text("\(count)")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15))
                                    .foregroundColor(.accentColor)
                                    .cornerRadius(5)
                            }

                            if preview != nil {
                                Button {
                                    if isExpanded {
                                        expandedPreviewPaths.remove(filePath)
                                    } else {
                                        expandedPreviewPaths.insert(filePath)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 9.5, weight: .bold))
                                        Text(isExpanded ? preferences.tr("Ẩn diff", "Hide diff") : preferences.tr("Xem diff trước/sau", "Show before/after diff"))
                                            .font(.system(size: 10.5, weight: .semibold))
                                    }
                                    .foregroundColor(.orange)
                                }
                                .buttonStyle(.plain)

                                if isExpanded, let cachedDiff = cachedReplaceDiffs[filePath] {
                                    VStack(alignment: .leading, spacing: 2) {
                                        ForEach(Array(cachedDiff.lines.prefix(24).enumerated()), id: \.offset) { _, dLine in
                                            Text(dLine)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundColor(dLine.hasPrefix("+") ? Color.green : (dLine.hasPrefix("-") ? Color.red : Color(hex: palette.foreground)))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    .padding(8)
                                    .background(Color(hex: palette.editorBackground))
                                    .cornerRadius(7)
                                }
                            }

                            ForEach(fileMatches.prefix(15)) { match in
                                Button {
                                    openWorkspaceFileAndJump(relativePath: match.filePath, line: match.lineNumber)
                                } label: {
                                    HStack(alignment: .top, spacing: 6) {
                                        Text(":\(match.lineNumber)")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .frame(minWidth: 34, alignment: .trailing)
                                        Text(match.lineText.trimmingCharacters(in: .whitespaces))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.vertical, 3)
                                    .padding(.horizontal, 6)
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                    .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(10)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(10)
                    }
                }
            }
            .padding(12)
        }
    }

    private func globChip(label: String, pattern: String) -> some View {
        let active = globPattern == pattern
        return Button {
            globPattern = pattern
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(active ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                .foregroundColor(active ? .white : .primary)
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 1: Bookmarks & TODO/FIXME Explorer (#11)

    private var bookmarksAndTodosTab: some View {
        let activeSafeRel: String? = {
            guard let tab = workspace.activeTab,
                  !isSensitiveTab(tab),
                  let rel = workspace.relativePathIfInsideRoot(tab.fileURL) else {
                return nil
            }
            return rel
        }()
        let activeCursorLine = cachedCurrentLine
        let todoTags = ["ALL", "TODO", "FIXME", "HACK", "BUG", "NOTE"]
        let filteredTodos = selectedTodoTag == "ALL"
            ? todoItems
            : todoItems.filter { $0.tag == selectedTodoTag }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Bookmarks Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "bookmark.fill")
                            .foregroundColor(.accentColor)
                        Text(preferences.tr("Dấu trang Mã nguồn (Bookmarks)", "Code Bookmarks"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text("\(bookmarks.count)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    if let rel = activeSafeRel {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(rel):\(activeCursorLine)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(.accentColor)

                            HStack(spacing: 8) {
                                TextField(preferences.tr("Ghi chú dấu trang (tùy chọn)...", "Bookmark label (optional)..."), text: $newBookmarkLabel)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12))

                                IDEPillButton(prominence: .prominent, tint: .accentColor) {
                                    addBookmark(filePath: rel, line: activeCursorLine)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "bookmark")
                                        Text(preferences.tr("Ghim", "Pin"))
                                    }
                                }
                            }
                        }
                    } else {
                        Text(preferences.tr(
                            "Mở một file không nhạy cảm trong workspace để ghim dấu trang.",
                            "Open a non-sensitive workspace file to pin a bookmark at the cursor line."
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }

                    if bookmarks.isEmpty {
                        Text(preferences.tr("Chưa có dấu trang nào cho project này.", "No bookmarks saved for this workspace yet."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(bookmarks) { mark in
                            HStack(spacing: 8) {
                                Button {
                                    openWorkspaceFileAndJump(relativePath: mark.filePath, line: mark.lineNumber)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "bookmark.fill")
                                            .font(.system(size: 12))
                                            .foregroundColor(.orange)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(mark.label.isEmpty ? "\(mark.filePath):\(mark.lineNumber)" : mark.label)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            Text("\(mark.filePath):\(mark.lineNumber)")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)

                                Button(role: .destructive) {
                                    removeBookmark(id: mark.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.borderless)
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

                // TODO / FIXME Explorer Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "checklist")
                            .foregroundColor(.green)
                        Text(preferences.tr("Trình duyệt TODO / FIXME / HACK", "TODO / FIXME / HACK Explorer"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        IDEPillButton(prominence: .secondary, tint: .accentColor) {
                            refreshTodos()
                            actionNotice = preferences.tr("Đã quét lại \(todoItems.count) mục TODO/FIXME.", "Rescanned \(todoItems.count) annotations.")
                        } label: {
                            Text(preferences.tr("Quét lại", "Scan"))
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(todoTags, id: \.self) { tag in
                                let count = tag == "ALL" ? todoItems.count : todoItems.filter { $0.tag == tag }.count
                                let active = selectedTodoTag == tag
                                Button {
                                    selectedTodoTag = tag
                                } label: {
                                    Text("\(tag) (\(count))")
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(active ? todoTagColor(tag) : Color(uiColor: .tertiarySystemGroupedBackground))
                                        .foregroundColor(active ? .white : .primary)
                                        .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if filteredTodos.isEmpty {
                        Text(preferences.tr("Không tìm thấy ghi chú TODO/FIXME nào khớp bộ lọc.", "No TODO/FIXME annotations match the active filter."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(filteredTodos) { item in
                            Button {
                                openWorkspaceFileAndJump(relativePath: item.filePath, line: item.lineNumber)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Text(item.tag)
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(todoTagColor(item.tag).opacity(0.18))
                                        .foregroundColor(todoTagColor(item.tag))
                                        .cornerRadius(4)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.message.isEmpty ? "(No description)" : item.message)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundColor(.primary)
                                            .lineLimit(2)
                                        Text("\(item.filePath):\(item.lineNumber)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.secondary)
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
            }
            .padding(12)
        }
    }

    // MARK: - Tab 2: Fold, Inline Colors, Image Refs & Vim (#8, #9, #15)

    @ViewBuilder
    private func foldColorsAndVimTab(palette: IDEColorPalette) -> some View {
        let activeTab = workspace.activeTab
        let isActiveSensitive = activeTab.map { isSensitiveTab($0) } ?? false

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let tab = activeTab, !isActiveSensitive {
                    // #8 Sticky Scroll & Fold Navigator
                    foldAndStickySection(
                        currentLine: cachedCurrentLine,
                        stickyChain: cachedStickyChain,
                        regions: cachedFoldRegions,
                        palette: palette
                    )

                    // #9 Rainbow Brackets, Inline Color Swatches & Local Image Refs
                    visualDecorationsSection(
                        tab: tab,
                        brackets: cachedBrackets,
                        inlineColors: cachedInlineColors,
                        imageRefs: cachedImageRefs
                    )

                    // #15 Interactive Vim Modal Pad
                    vimInteractivePadSection(tab: tab, palette: palette)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text(isActiveSensitive
                             ? preferences.tr("File đang mở được bảo vệ bởi Secret Guard.", "Active file is protected by Secret Guard.")
                             : preferences.tr("Hãy mở 1 file code để dùng Code Folding, Color Picker và Vim Pad.", "Open a code file to use Code Folding, Inline Colors & Vim Pad."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(20)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Persisted Pro Editor Toggles (#8, #15)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundColor(.accentColor)
                        Text(preferences.tr("Tùy chọn Editor Pro & Cử chỉ", "Editor Pro & Touch Gesture Settings"))
                            .font(.system(size: 13, weight: .bold))
                    }

                    Toggle(preferences.tr("Ghim thanh Sticky Scroll Header", "Sticky Scroll Header"), isOn: $enableStickyScroll)
                        .font(.system(size: 12.5))
                    Toggle(preferences.tr("Thanh Vim Quick Bar trên bàn phím", "Vim Quick Bar Accessory"), isOn: $enableVimQuickBar)
                        .font(.system(size: 12.5))
                    Toggle(preferences.tr("Vuốt 3 ngón chuyển Tab nhanh", "3-Finger Tab Swipe Gesture"), isOn: $enableThreeFingerTabSwipe)
                        .font(.system(size: 12.5))
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func foldAndStickySection(
        currentLine: Int,
        stickyChain: [CodeFoldRegion],
        regions: [CodeFoldRegion],
        palette: IDEColorPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "chevron.right")
                    .foregroundColor(.accentColor)
                Text(preferences.tr("Sticky Scroll & Thu gọn khối", "Sticky Scroll & Code Folding"))
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Text("L\(currentLine) • \(regions.count) blocks")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            // Live Sticky Breadcrumb Bar
            if !stickyChain.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(stickyChain.enumerated()), id: \.element.id) { idx, scope in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.secondary)
                            }
                            Button {
                                jumpAndDismiss(line: scope.startLine)
                            } label: {
                                Text("L\(scope.startLine): \(String(scope.headerPreview.prefix(36)))")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(Color.accentColor.opacity(0.14))
                                    .foregroundColor(.accentColor)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                Text(preferences.tr("Con trỏ hiện ở cấp ngoài cùng (top-level).", "Cursor is currently at top-level scope."))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            if !regions.isEmpty {
                HStack(spacing: 8) {
                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                        foldedStartLines = Set(regions.map(\.startLine))
                    } label: {
                        Text(preferences.tr("Thu gọn hết", "Fold All"))
                    }

                    IDEPillButton(prominence: .secondary, tint: .secondary) {
                        foldedStartLines.removeAll()
                    } label: {
                        Text(preferences.tr("Mở hết", "Expand All"))
                    }

                    Spacer()
                }

                VStack(spacing: 5) {
                    ForEach(regions.prefix(35)) { region in
                        let isFolded = foldedStartLines.contains(region.startLine)
                        HStack(spacing: 6) {
                            Button {
                                if isFolded {
                                    foldedStartLines.remove(region.startLine)
                                } else {
                                    foldedStartLines.insert(region.startLine)
                                }
                            } label: {
                                Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundColor(isFolded ? .orange : .secondary)
                                    .frame(width: 20, height: 20)
                            }
                            .buttonStyle(.plain)

                            Button {
                                jumpAndDismiss(line: region.startLine)
                            } label: {
                                HStack(spacing: 6) {
                                    Text("L\(region.startLine)–\(region.endLine)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.accentColor)
                                    Text(region.headerPreview)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.leading, CGFloat(min(region.depth, 4)) * 12)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(6)
                    }
                }

                if !foldedStartLines.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preferences.tr("Xem trước mã sau khi thu gọn:", "Collapsed Preview:"))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondary)
                        ScrollView {
                            Text(cachedCollapsedPreview)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(Color(hex: palette.foreground))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 170)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(8)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func visualDecorationsSection(
        tab: OpenTab,
        brackets: [BracketPairSpan],
        inlineColors: [InlineColorLiteral],
        imageRefs: [InlineImageReference]
    ) -> some View {
        let maxDepth = brackets.map(\.depth).max().map { $0 + 1 } ?? 0
        let rainbowHexes = preferences.activePalette.isDark
            ? ["#FFD700", "#DA70D6", "#179FFF", "#50FA7B", "#FF9E64", "#F7768E"]
            : ["#B45309", "#9333EA", "#0284C7", "#15803D", "#C2410C", "#BE123C"]

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "paintpalette")
                    .foregroundColor(.purple)
                Text(preferences.tr("Ngoặc cầu vồng, Mã màu & Ảnh nội tuyến", "Rainbow Brackets, Inline Colors & Images"))
                    .font(.system(size: 13, weight: .bold))
            }

            // Rainbow Brackets Summary
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(preferences.tr("Cặp ngoặc khớp: \(brackets.count)", "Matched Brackets: \(brackets.count)"))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    Spacer()
                    Text(preferences.tr("Độ sâu tối đa: \(maxDepth)", "Max Depth: \(maxDepth)"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }

                HStack(spacing: 6) {
                    ForEach(0..<min(max(maxDepth, 3), rainbowHexes.count), id: \.self) { depthIdx in
                        let depthCount = brackets.filter { $0.depth % rainbowHexes.count == depthIdx }.count
                        Text("D\(depthIdx): \(depthCount)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color(hex: rainbowHexes[depthIdx]).opacity(0.22))
                            .foregroundColor(Color(hex: rainbowHexes[depthIdx]))
                            .cornerRadius(5)
                    }
                }
            }
            .padding(8)
            .background(Color(uiColor: .tertiarySystemGroupedBackground))
            .cornerRadius(8)

            // Inline Colors with Live ColorPicker
            VStack(alignment: .leading, spacing: 6) {
                Text(preferences.tr("Bảng màu trong file (\(inlineColors.count))", "Inline Color Swatches (\(inlineColors.count))"))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.secondary)

                if inlineColors.isEmpty {
                    Text(preferences.tr("Không phát hiện mã #hex hoặc rgb(...) trong file đang mở.", "No #hex or rgb(...) literals detected in active file."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(inlineColors.prefix(20)) { colorItem in
                        let colorBinding = Binding<Color>(
                            get: { Color(hex: colorItem.hexString) },
                            set: { picked in
                                let newHex = picked.toHexString().uppercased()
                                guard newHex != colorItem.hexString.uppercased() else { return }
                                replaceInlineColor(colorItem, withHex: newHex, in: tab)
                            }
                        )

                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color(hex: colorItem.hexString))
                                .frame(width: 22, height: 22)
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.2), lineWidth: 0.75))

                            Button {
                                jumpAndDismiss(line: colorItem.lineNumber)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(colorItem.rawText)
                                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                        .foregroundColor(.primary)
                                    Text("L\(colorItem.lineNumber) → \(colorItem.hexString)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            ColorPicker("", selection: colorBinding, supportsOpacity: false)
                                .labelsHidden()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
            }

            // Inline Image References
            VStack(alignment: .leading, spacing: 6) {
                Text(preferences.tr("Ảnh cục bộ tham chiếu (\(imageRefs.count))", "Local Image References (\(imageRefs.count))"))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.secondary)

                if imageRefs.isEmpty {
                    Text(preferences.tr("Không có đường dẫn ảnh cục bộ (.png/.jpg/.svg/.webp) trong file.", "No local image paths (.png/.jpg/.svg/.webp) found in file."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(imageRefs.prefix(15)) { ref in
                        let resolved = resolvedInlineImageCache[ref.relativePath]
                        HStack(spacing: 8) {
                            if let resolved, let thumb = thumbnailCache[resolved.relativePath] {
                                Image(uiImage: thumb)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 28, height: 28)
                                    .cornerRadius(5)
                            } else {
                                Image(systemName: "photo")
                                    .font(.system(size: 15))
                                    .foregroundColor(.secondary)
                                    .frame(width: 28, height: 28)
                            }

                            VStack(alignment: .leading, spacing: 1) {
                                Text(ref.relativePath)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .lineLimit(1)
                                Text("L\(ref.lineNumber)" + (resolved != nil ? " • Found" : " • Not on disk"))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(resolved != nil ? .green : .secondary)
                            }

                            Spacer()

                            if let resolved {
                                IDEPillButton(prominence: .secondary, tint: .accentColor) {
                                    activeViewerSheet = .hexAsset(initialPath: resolved.relativePath)
                                } label: {
                                    Text(preferences.tr("Xem", "Inspect"))
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func vimInteractivePadSection(tab: OpenTab, palette: IDEColorPalette) -> some View {
        let lines = cachedContentLines
        let safeLineIdx = max(0, min(vimLine, max(0, lines.count - 1)))
        let currentLinePreview = lines.indices.contains(safeLineIdx) ? lines[safeLineIdx] : ""

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "terminal")
                    .foregroundColor(.green)
                Text(preferences.tr("Vim Command & Motion Pad", "Vim Command & Motion Pad"))
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Text(vimMode.rawValue.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(vimModeColor(vimMode).opacity(0.2))
                    .foregroundColor(vimModeColor(vimMode))
                    .cornerRadius(5)
            }

            HStack {
                Text("Ln \(safeLineIdx + 1), Col \(vimColumn + 1)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.accentColor)
                if !vimPendingOperator.isEmpty {
                    Text("[\(vimPendingOperator)…]")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.orange)
                }
                Spacer()
                Text(vimStatusMessage)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Text("L\(safeLineIdx + 1): \(currentLinePreview)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Color(hex: palette.foreground))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color(hex: palette.editorBackground))
                .cornerRadius(7)

            // Mode & Escape Row
            HStack(spacing: 6) {
                vimKeyButton("Esc", tint: .orange) { sendVimKey("Escape", tab: tab) }
                vimKeyButton("i", tint: .green) { sendVimKey("i", tab: tab) }
                vimKeyButton("a", tint: .green) { sendVimKey("a", tab: tab) }
                vimKeyButton("o", tint: .green) { sendVimKey("o", tab: tab) }
                vimKeyButton("v", tint: .purple) { sendVimKey("v", tab: tab) }
                vimKeyButton(":w", tint: .blue) { sendVimKey(":w", tab: tab) }
            }

            // Motions Row
            HStack(spacing: 6) {
                vimKeyButton("h") { sendVimKey("h", tab: tab) }
                vimKeyButton("j") { sendVimKey("j", tab: tab) }
                vimKeyButton("k") { sendVimKey("k", tab: tab) }
                vimKeyButton("l") { sendVimKey("l", tab: tab) }
                vimKeyButton("0") { sendVimKey("0", tab: tab) }
                vimKeyButton("$") { sendVimKey("$", tab: tab) }
                vimKeyButton("w") { sendVimKey("w", tab: tab) }
                vimKeyButton("b") { sendVimKey("b", tab: tab) }
            }

            // Jumps & Edits Row
            HStack(spacing: 6) {
                vimKeyButton("gg", tint: .accentColor) { sendVimKey("gg", tab: tab) }
                vimKeyButton("G", tint: .accentColor) { sendVimKey("G", tab: tab) }
                vimKeyButton("x", tint: .red) { sendVimKey("x", tab: tab) }
                vimKeyButton("dd", tint: .red) { sendVimKey("dd", tab: tab) }
                vimKeyButton("yy", tint: .teal) { sendVimKey("yy", tab: tab) }
                vimKeyButton("p", tint: .teal) { sendVimKey("p", tab: tab) }
            }

            HStack(spacing: 8) {
                TextField(
                    vimMode == .insert
                        ? preferences.tr("Nhập văn bản chèn (Insert mode)...", "Type text to insert (Insert mode)...")
                        : preferences.tr("Gõ lệnh Vim (vd: :w, gg, dd, yy, p)...", "Type Vim command (e.g. :w, gg, dd, yy, p)..."),
                    text: $vimCommandInput
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    submitVimCommandInput(tab: tab)
                }

                IDEPillButton(prominence: .prominent, tint: .green) {
                    submitVimCommandInput(tab: tab)
                } label: {
                    Text(preferences.tr("Chạy", "Send"))
                }
                .disabled(vimCommandInput.isEmpty)
            }

            if !vimYankBuffer.isEmpty {
                Text("Yank: \(String(vimYankBuffer.prefix(64)))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private func vimKeyButton(_ title: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundColor(tint == .primary ? .primary : tint)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 3: Split Editor & File Viewers (#12, #13, #14)

    private var splitAndViewersTab: some View {
        let allSafeFiles = cachedSafeRelativePaths
        let notebookFiles = allSafeFiles.filter { $0.lowercased().hasSuffix(".ipynb") }
        let assetFiles = allSafeFiles.filter { path in
            let ext = (path as NSString).pathExtension.lowercased()
            return Self.imageExtensions.contains(ext) || Self.binaryExtensions.contains(ext)
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                viewerLauncherCard(
                    icon: "rectangle.split.2x1",
                    tint: .blue,
                    title: preferences.tr("Dual-File Split Editor", "Dual-File Split Editor"),
                    subtitle: preferences.tr(
                        "Mở và chỉnh sửa đồng thời 2 file bất kỳ cạnh nhau (hoặc xếp dọc trên iPhone), đổi khung nhanh và lưu an toàn qua TextFileTransaction.",
                        "Open and edit any 2 workspace files side-by-side (or stacked on narrow iPhone), swap panes, and save atomically via TextFileTransaction."
                    ),
                    badge: "\(allSafeFiles.count) files",
                    buttonTitle: preferences.tr("Mở Split Editor", "Open Split Editor")
                ) {
                    activeViewerSheet = .dualSplit
                }

                viewerLauncherCard(
                    icon: "doc.text",
                    tint: .orange,
                    title: preferences.tr("Jupyter Notebook Studio (.ipynb)", "Jupyter Notebook Studio (.ipynb)"),
                    subtitle: preferences.tr(
                        "Đọc, chỉnh sửa ô Markdown & Code, chạy trực tiếp JS cục bộ (QuickJS) hoặc Python (SSH / Cloud) và lưu chuẩn nbformat 4.",
                        "Open, edit Markdown & Code cells, run JS locally (QuickJS) or Python (SSH / Cloud), and save valid nbformat 4 JSON."
                    ),
                    badge: "\(notebookFiles.count) .ipynb",
                    buttonTitle: preferences.tr("Mở Notebook Studio", "Open Notebook Studio")
                ) {
                    activeViewerSheet = .notebook(initialPath: notebookFiles.first)
                }

                if !notebookFiles.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(notebookFiles.prefix(8), id: \.self) { path in
                                IDEPillButton(prominence: .secondary, tint: .orange) {
                                    activeViewerSheet = .notebook(initialPath: path)
                                } label: {
                                    Text(path)
                                }
                            }
                        }
                    }
                }

                viewerLauncherCard(
                    icon: "photo",
                    tint: .purple,
                    title: preferences.tr("Hex Dump & Image / SVG Studio", "Hex Dump & Image / SVG Studio"),
                    subtitle: preferences.tr(
                        "Zoom ảnh PNG/JPG/WebP/GIF, nén lại JPEG/PNG, kết xuất SVG → PNG trong WKWebView tắt JS, và soi mã Hex + ASCII 16 byte/dòng cho mọi file nhị phân.",
                        "Inspect & zoom PNG/JPG/WebP/GIF, compress/re-export JPEG/PNG, sandboxed SVG → PNG rasterizer, and 16-byte Hex + ASCII dump for binaries."
                    ),
                    badge: "\(assetFiles.count) assets",
                    buttonTitle: preferences.tr("Mở Hex & Asset Studio", "Open Hex & Asset Studio")
                ) {
                    activeViewerSheet = .hexAsset(initialPath: assetFiles.first)
                }

                if !assetFiles.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(assetFiles.prefix(10), id: \.self) { path in
                                IDEPillButton(prominence: .secondary, tint: .purple) {
                                    activeViewerSheet = .hexAsset(initialPath: path)
                                } label: {
                                    Text((path as NSString).lastPathComponent)
                                }
                            }
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func viewerLauncherCard(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        badge: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(tint)
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                Text(badge)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.16))
                    .foregroundColor(tint)
                    .cornerRadius(5)
            }

            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)

            IDEActionButton(prominence: .prominent, tint: tint, compact: true, action: action) {
                Label(buttonTitle, systemImage: icon)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Actions & Security Helpers

    private func isSensitiveTab(_ tab: OpenTab) -> Bool {
        if let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
           AgentContextSecretGuard.isSensitivePath(rel) {
            return true
        }
        if AgentContextSecretGuard.isSensitivePath(tab.fileURL.path) {
            return true
        }
        let canonPath = WorkspaceManager.canonicalPath(tab.fileURL)
        if AgentContextSecretGuard.isSensitivePath(canonPath) {
            return true
        }
        if AgentContextSecretGuard.isSensitivePath(tab.fileURL.lastPathComponent) {
            return true
        }
        if AgentContextSecretGuard.isSensitivePath(tab.title) {
            return true
        }
        return false
    }

    private func refreshActiveDecorations() {
        guard let tab = workspace.activeTab, !isSensitiveTab(tab) else {
            cachedFoldRegions = []
            cachedStickyChain = []
            cachedBrackets = []
            cachedInlineColors = []
            cachedImageRefs = []
            cachedCollapsedPreview = ""
            cachedContentLines = []
            return
        }
        guard selectedTab == .foldColorsVim else {
            return
        }
        let langHint = tab.language.defaultExtension
        let content = tab.content
        let regions = CodeFoldingAndStickyCore.detectFoldRegions(in: content, languageHint: langHint)
        cachedFoldRegions = regions
        cachedBrackets = EditorVisualDecorationCore.matchRainbowBrackets(in: content)
        cachedInlineColors = EditorVisualDecorationCore.detectInlineColors(in: content)
        cachedImageRefs = EditorVisualDecorationCore.detectInlineImageReferences(in: content)
        cachedContentLines = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        refreshCursorScope()
        refreshCollapsedPreview()
    }

    private func refreshCursorScope() {
        guard let tab = workspace.activeTab, !isSensitiveTab(tab) else {
            cachedCurrentLine = 1
            cachedStickyChain = []
            return
        }
        let line = VimMotionCore.lineAndColumn(forUTF16Offset: tab.selectedRangeLocation, in: tab.content).line + 1
        cachedCurrentLine = line
        if selectedTab == .foldColorsVim {
            cachedStickyChain = CodeFoldingAndStickyCore.stickyHeaderChain(
                in: tab.content,
                atLine: line,
                languageHint: tab.language.defaultExtension
            )
        }
    }

    private func refreshCollapsedPreview() {
        guard selectedTab == .foldColorsVim,
              !foldedStartLines.isEmpty,
              let tab = workspace.activeTab,
              !isSensitiveTab(tab) else {
            cachedCollapsedPreview = ""
            return
        }
        cachedCollapsedPreview = CodeFoldingAndStickyCore.collapsedPreview(
            of: tab.content,
            foldedStartLines: foldedStartLines,
            regions: cachedFoldRegions
        )
    }

    private func collectSafeWorkspaceTextFiles(
        maxFiles: Int = 300,
        maxBytesPerFile: Int = 512 * 1024
    ) -> [(path: String, content: String)] {
        var openTabMap: [String: String] = [:]
        for tab in workspace.openTabs where !tab.isReadOnlyLargeFile {
            guard let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            openTabMap[rel] = tab.content
        }

        let urls = workspace.flattenFiles(in: workspace.fileTree)
        var results: [(path: String, content: String)] = []
        var seen: Set<String> = []

        for url in urls {
            guard results.count < maxFiles else { break }
            let ext = url.pathExtension.lowercased()
            if Self.binaryExtensions.contains(ext) { continue }
            guard let rel = workspace.relativePathIfInsideRoot(url),
                  !seen.contains(rel),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            seen.insert(rel)
            if let live = openTabMap[rel], live.utf8.count <= maxBytesPerFile {
                results.append((rel, live))
            } else if let disk = TextFileTransaction.readSnapshot(at: url, maxBytes: maxBytesPerFile) {
                results.append((rel, disk))
            }
        }
        return results
    }

    private func refreshSafeRelativePaths() {
        cachedSafeRelativePaths = collectAllSafeRelativePaths()
    }

    private func collectAllSafeRelativePaths() -> [String] {
        var paths: [String] = []
        var seen: Set<String> = []
        for url in workspace.flattenFiles(in: workspace.fileTree) {
            guard let rel = workspace.relativePathIfInsideRoot(url),
                  !AgentContextSecretGuard.isSensitivePath(rel) else {
                continue
            }
            if seen.insert(rel).inserted {
                paths.append(rel)
            }
        }
        return paths.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func runProjectSearch() {
        errorNotice = nil
        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let files = collectSafeWorkspaceTextFiles()
        searchMatches = ProjectSearchReplaceCore.search(
            files: files,
            query: searchQuery,
            isRegex: isRegexSearch,
            caseSensitive: isCaseSensitive,
            globPattern: globPattern,
            maxMatches: 400
        )
        replacePreviews = []
        cachedReplaceDiffs = [:]
        selectedReplacePaths.removeAll()
        actionNotice = preferences.tr(
            "Tìm thấy \(searchMatches.count) dòng khớp.",
            "Found \(searchMatches.count) matching lines."
        )
    }

    private func runProjectReplacePreview() {
        errorNotice = nil
        capturedWorkspaceRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let files = collectSafeWorkspaceTextFiles()
        searchMatches = ProjectSearchReplaceCore.search(
            files: files,
            query: searchQuery,
            isRegex: isRegexSearch,
            caseSensitive: isCaseSensitive,
            globPattern: globPattern,
            maxMatches: 400
        )
        let previews = ProjectSearchReplaceCore.previewReplace(
            files: files,
            query: searchQuery,
            replacement: replaceQuery,
            isRegex: isRegexSearch,
            caseSensitive: isCaseSensitive,
            globPattern: globPattern
        )
        replacePreviews = previews
        var diffs: [String: CachedReplaceDiff] = [:]
        diffs.reserveCapacity(previews.count)
        for preview in previews {
            let computed = BoundedLineDiff.preview(oldText: preview.originalContent, newText: preview.updatedContent)
            diffs[preview.filePath] = CachedReplaceDiff(
                lines: computed.0,
                addedCount: computed.1,
                removedCount: computed.2
            )
        }
        cachedReplaceDiffs = diffs
        selectedReplacePaths = Set(previews.prefix(100).map(\.filePath))
        actionNotice = preferences.tr(
            "Xem trước thay thế trên \(previews.count) file.",
            "Prepared replace preview for \(previews.count) files."
        )
    }

    @MainActor
    private func applySelectedReplacementsWithCheckpoint() async {
        guard !BiometricVaultService.shared.isLocked else { return }
        guard !isApplyingReplace else { return }
        let currentRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        guard !capturedWorkspaceRoot.isEmpty, currentRootCanon == capturedWorkspaceRoot else {
            errorNotice = preferences.tr(
                "Workspace đã đổi sau khi xem trước. Hãy bấm Xem trước Diff lại.",
                "Workspace changed after preview. Please run Preview Replace again."
            )
            return
        }

        let selected = replacePreviews.filter { selectedReplacePaths.contains($0.filePath) }
        guard !selected.isEmpty else { return }
        guard selected.count <= 100 else {
            errorNotice = preferences.tr(
                "Tối đa 100 file mỗi lần Checkpoint nguyên tử.",
                "Maximum 100 files per atomic checkpoint."
            )
            return
        }

        let rootPrefix = currentRootCanon == "/" ? "/" : currentRootCanon + "/"
        var verifiedChanges: [ProjectFileChange] = []
        var seenResolvedPaths: Set<String> = []
        for preview in selected {
            guard AgentFilePatchEngine.isSafeRelativePath(preview.filePath),
                  !AgentContextSecretGuard.isSensitivePath(preview.filePath) else {
                errorNotice = preferences.tr("Từ chối đường dẫn không an toàn: \(preview.filePath)", "Rejected unsafe path: \(preview.filePath)")
                return
            }
            guard !WorkspaceManager.hasSymlinkInRelativeChain(preview.filePath, under: workspace.rootURL) else {
                errorNotice = preferences.tr("Từ chối liên kết mềm (symlink): \(preview.filePath)", "Rejected symbolic link in path: \(preview.filePath)")
                return
            }
            let targetURL = workspace.rootURL.appendingPathComponent(preview.filePath)
            var st = Darwin.stat()
            guard Darwin.lstat(targetURL.path, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                errorNotice = preferences.tr("Từ chối file không hợp lệ hoặc liên kết mềm: \(preview.filePath)", "Rejected non-regular file or symbolic link: \(preview.filePath)")
                return
            }
            let targetCanon = WorkspaceManager.canonicalPath(targetURL)
            guard targetCanon.hasPrefix(rootPrefix) else {
                errorNotice = preferences.tr("Đường dẫn vượt ngoài thư mục gốc workspace: \(preview.filePath)", "Path escapes canonical workspace root: \(preview.filePath)")
                return
            }
            let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
            guard !resolvedRel.isEmpty,
                  !WorkspaceManager.hasSymlinkInRelativeChain(resolvedRel, under: workspace.rootURL),
                  !AgentContextSecretGuard.isSensitivePath(resolvedRel),
                  !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
                errorNotice = preferences.tr("Từ chối file nhạy cảm hoặc liên kết mềm: \(preview.filePath)", "Blocked sensitive file or symbolic link: \(preview.filePath)")
                return
            }
            guard seenResolvedPaths.insert(resolvedRel).inserted else { continue }
            verifiedChanges.append(ProjectFileChange(
                path: resolvedRel,
                before: preview.originalContent,
                after: preview.updatedContent
            ))
        }

        isApplyingReplace = true
        defer { isApplyingReplace = false }

        do {
            try await projectAgent.applyVPSChanges(
                verifiedChanges,
                label: "Search & Replace (\(verifiedChanges.count) files)",
                workspace: workspace
            )
            let count = verifiedChanges.count
            replacePreviews = []
            cachedReplaceDiffs = [:]
            searchMatches = []
            selectedReplacePaths.removeAll()
            errorNotice = nil
            actionNotice = preferences.tr(
                "Đã áp dụng thay thế an toàn trên \(count) file kèm Checkpoint khôi phục.",
                "Applied checkpointed replace across \(count) files."
            )
        } catch {
            errorNotice = error.localizedDescription
        }
    }

    private func openWorkspaceFileAndJump(relativePath: String, line: Int) {
        let cleaned = relativePath.hasPrefix("./") ? String(relativePath.dropFirst(2)) : relativePath
        guard AgentFilePatchEngine.isSafeRelativePath(cleaned),
              !AgentContextSecretGuard.isSensitivePath(cleaned) else {
            errorNotice = preferences.tr("Từ chối mở đường dẫn nhạy cảm hoặc không hợp lệ.", "Blocked unsafe or sensitive file path.")
            return
        }
        let targetURL = workspace.rootURL.appendingPathComponent(cleaned)
        guard FileManager.default.fileExists(atPath: targetURL.path),
              let vals = try? targetURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              vals.isRegularFile == true,
              vals.isSymbolicLink != true,
              targetURL.pathExtension.lowercased() != "zip" else {
            errorNotice = preferences.tr("File không tồn tại, là liên kết mềm hoặc định dạng lưu trữ (.zip).", "Target file does not exist, is a symlink, or is a zip archive.")
            return
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else {
            errorNotice = preferences.tr("File nằm ngoài thư mục workspace.", "File is outside canonical workspace root.")
            return
        }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !resolvedRel.isEmpty, !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            errorNotice = preferences.tr("File bị chặn bởi Secret Guard.", "File blocked by Secret Guard.")
            return
        }

        workspace.openFile(at: targetURL)
        guard let active = workspace.activeTab,
              WorkspaceManager.canonicalPath(active.fileURL) == targetCanon else {
            errorNotice = preferences.tr("Không thể chuyển sang tab mục tiêu.", "Could not switch to the target file tab.")
            return
        }
        jumpAndDismiss(line: max(1, line))
    }

    private func jumpAndDismiss(line: Int) {
        let targetLine = max(1, line)
        if let tab = workspace.activeTab {
            let offset = VimMotionCore.utf16Offset(forLine: targetLine - 1, column: 0, in: tab.content)
            workspace.updateSelectionOnly(NSRange(location: offset, length: 0))
        }
        onJumpToLine?(targetLine)
        dismiss()
    }

    // MARK: - Bookmark Persistence (Per Canonical Workspace Root)

    private var bookmarkStorageKey: String {
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        return "3012.editor.bookmarks.v1.\(rootCanon)"
    }

    private func loadBookmarksForCurrentWorkspace() {
        guard let data = UserDefaults.standard.data(forKey: bookmarkStorageKey),
              let decoded = try? JSONDecoder().decode([CodeBookmark].self, from: data) else {
            bookmarks = []
            return
        }
        bookmarks = decoded.filter { !AgentContextSecretGuard.isSensitivePath($0.filePath) }
    }

    private func saveBookmarksForCurrentWorkspace() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: bookmarkStorageKey)
        }
    }

    private func addBookmark(filePath: String, line: Int) {
        let cleanLabel = newBookmarkLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = cleanLabel.isEmpty ? "\((filePath as NSString).lastPathComponent):\(line)" : cleanLabel
        let item = CodeBookmark(filePath: filePath, lineNumber: line, label: label)
        bookmarks.insert(item, at: 0)
        newBookmarkLabel = ""
        saveBookmarksForCurrentWorkspace()
        actionNotice = preferences.tr("Đã ghim dấu trang tại \(filePath):\(line)", "Pinned bookmark at \(filePath):\(line)")
    }

    private func removeBookmark(id: UUID) {
        bookmarks.removeAll { $0.id == id }
        saveBookmarksForCurrentWorkspace()
    }

    private func refreshTodos() {
        let files = collectSafeWorkspaceTextFiles()
        todoItems = BookmarkAndTodoCore.scanTodos(in: files, maxItems: 300)
    }

    private func todoTagColor(_ tag: String) -> Color {
        switch tag {
        case "FIXME", "BUG": return .red
        case "HACK": return .orange
        case "NOTE": return .green
        case "TODO": return .blue
        default: return .accentColor
        }
    }

    // MARK: - Inline Color Edit, Image Ref Resolution & Vim Pad Actions

    private func replaceInlineColor(_ literal: InlineColorLiteral, withHex newHex: String, in tab: OpenTab) {
        guard !workspace.isApplyingAgentCheckpoint,
              let currentTab = workspace.activeTab,
              currentTab.id == tab.id,
              !currentTab.isReadOnlyLargeFile else {
            return
        }
        let ns = currentTab.content as NSString
        guard literal.utf16Range.location >= 0,
              literal.utf16Range.location + literal.utf16Range.length <= ns.length else {
            return
        }
        let currentSlice = ns.substring(with: literal.utf16Range)
        guard currentSlice == literal.rawText else { return }

        if let onReplaceActiveRange {
            onReplaceActiveRange(literal.utf16Range, newHex)
        } else {
            let updated = ns.replacingCharacters(in: literal.utf16Range, with: newHex)
            applyActiveTextChange(updated, cursorUTF16Offset: literal.utf16Range.location + (newHex as NSString).length)
        }
        actionNotice = preferences.tr(
            "Đã đổi \(literal.rawText) → \(newHex) (L\(literal.lineNumber))",
            "Updated \(literal.rawText) → \(newHex) (L\(literal.lineNumber))"
        )
    }

    private func resolveInlineImageURL(
        _ relativePath: String,
        relativeTo activeFileURL: URL
    ) -> (url: URL, relativePath: String)? {
        guard AgentFilePatchEngine.isSafeRelativePath(relativePath),
              !AgentContextSecretGuard.isSensitivePath(relativePath) else {
            return nil
        }

        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        let candidates: [URL] = [
            activeFileURL.deletingLastPathComponent().appendingPathComponent(relativePath),
            workspace.rootURL.appendingPathComponent(relativePath)
        ]

        for candidate in candidates {
            guard FileManager.default.fileExists(atPath: candidate.path),
                  let vals = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  vals.isRegularFile == true,
                  vals.isSymbolicLink != true else {
                continue
            }
            let targetCanon = WorkspaceManager.canonicalPath(candidate)
            guard targetCanon.hasPrefix(rootPrefix) else { continue }
            let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
            guard !resolvedRel.isEmpty, !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
                continue
            }
            return (candidate, resolvedRel)
        }
        return nil
    }

    private func refreshInlineThumbnails() {
        guard let tab = workspace.activeTab, !isSensitiveTab(tab) else {
            thumbnailCache.removeAll()
            resolvedInlineImageCache.removeAll()
            return
        }
        let refs = cachedImageRefs.isEmpty
            ? EditorVisualDecorationCore.detectInlineImageReferences(in: tab.content)
            : cachedImageRefs
        var updatedResolved: [String: ResolvedInlineImage] = [:]
        var updatedThumbs: [String: UIImage] = [:]
        for ref in refs.prefix(15) {
            guard let resolved = resolveInlineImageURL(ref.relativePath, relativeTo: tab.fileURL) else { continue }
            updatedResolved[ref.relativePath] = ResolvedInlineImage(url: resolved.url, relativePath: resolved.relativePath)
            if let existing = thumbnailCache[resolved.relativePath] {
                updatedThumbs[resolved.relativePath] = existing
            } else if let loaded = loadSmallThumbnail(at: resolved.url) {
                updatedThumbs[resolved.relativePath] = loaded
            }
        }
        resolvedInlineImageCache = updatedResolved
        thumbnailCache = updatedThumbs
    }

    private func loadSmallThumbnail(at url: URL) -> UIImage? {
        let maxThumbBytes = 6 * 1024 * 1024
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return nil
        }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size > 0,
              st.st_size <= Int64(maxThumbBytes) else {
            return nil
        }

        let maxReadBytes = maxThumbBytes + 1
        var data = Data()
        data.reserveCapacity(Int(min(st.st_size, Int64(maxThumbBytes))))
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count < maxReadBytes {
            let toRead = min(buffer.count, maxReadBytes - data.count)
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if bytesRead > 0 {
                data.append(contentsOf: buffer[..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard !data.isEmpty, data.count <= maxThumbBytes else {
            return nil
        }
        return UIImage(data: data)
    }

    private func syncVimCursorFromActiveTab() {
        guard let tab = workspace.activeTab else { return }
        let pos = VimMotionCore.lineAndColumn(forUTF16Offset: tab.selectedRangeLocation, in: tab.content)
        vimLine = pos.line
        vimColumn = pos.column
    }

    private func submitVimCommandInput(tab: OpenTab) {
        let input = vimCommandInput
        guard !input.isEmpty else { return }
        vimCommandInput = ""
        sendVimKey(input, tab: tab)
    }

    private func sendVimKey(_ key: String, tab: OpenTab) {
        guard !workspace.isApplyingAgentCheckpoint,
              let currentTab = workspace.activeTab,
              currentTab.id == tab.id,
              !currentTab.isReadOnlyLargeFile else {
            return
        }
        var pending = vimPendingOperator
        let outcome = VimMotionCore.processKey(
            key,
            text: currentTab.content,
            line: vimLine,
            column: vimColumn,
            mode: vimMode,
            yankBuffer: vimYankBuffer,
            pendingOperator: &pending
        )
        vimPendingOperator = pending
        vimMode = outcome.mode
        vimLine = outcome.cursorLine
        vimColumn = outcome.cursorColumn
        vimYankBuffer = outcome.yankBuffer
        vimStatusMessage = outcome.statusMessage

        let newOffset = VimMotionCore.utf16Offset(forLine: outcome.cursorLine, column: outcome.cursorColumn, in: outcome.text)
        if outcome.text != currentTab.content {
            applyActiveTextChange(outcome.text, cursorUTF16Offset: newOffset)
        } else {
            workspace.updateSelectionOnly(NSRange(location: newOffset, length: 0))
            onJumpToLine?(outcome.cursorLine + 1)
        }

        if outcome.requestedSave {
            if workspace.saveActiveTab() {
                actionNotice = preferences.tr("Vim :w — Đã lưu file đang mở.", "Vim :w — Saved active file.")
            } else {
                errorNotice = workspace.saveErrorMessage ?? preferences.tr("Không thể lưu file.", "Could not save file.")
            }
        }
    }

    private func applyActiveTextChange(_ updatedText: String, cursorUTF16Offset: Int) {
        let clampedOffset = max(0, min(cursorUTF16Offset, (updatedText as NSString).length))
        let targetRange = NSRange(location: clampedOffset, length: 0)
        if let onReplaceActiveContent {
            // Sync target cursor offset BEFORE invoking onReplaceActiveContent so downstream
            // replacement handlers (e.g. Runestone completionRequest) preserve the new Vim cursor
            // instead of clamping and restoring the stale pre-edit offset.
            workspace.updateSelectionOnly(targetRange)
            onReplaceActiveContent(updatedText)
            workspace.updateSelectionOnly(targetRange)
        } else {
            workspace.updateActiveContent(
                updatedText,
                selectedRange: targetRange,
                autoSave: preferences.enableAutoSave
            )
        }
    }

    private func vimModeColor(_ mode: VimMode) -> Color {
        switch mode {
        case .normal: return .blue
        case .insert: return .green
        case .visual: return .purple
        case .command: return .orange
        }
    }

    @ViewBuilder
    private func bannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(isError ? .red : .primary)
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
