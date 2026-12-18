import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Unified Editor Pro Tools Sheet (#8–#15)

public struct EditorProToolsSheet: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var projectAgent: ProjectAgentService
    @ObservedObject var runner: CodeRunnerService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var preferences: EditorPreferences

    public var initialTab: Int
    public var onJumpToLine: ((Int) -> Void)?
    public var onReplaceActiveContent: ((String) -> Void)?
    public var onReplaceActiveRange: ((NSRange, String) -> Void)?

    enum ProTab: Int, CaseIterable {
        case searchReplace = 0
        case bookmarksTodos = 1
        case foldColorsVim = 2
        case splitViewers = 3
    }

    enum ActiveViewerSheet: Identifiable {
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

    static let binaryExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "p12", "pfx", "cer", "crt", "der", "p8",
        "key", "mobileprovision", "provisionprofile", "keystore", "jks", "exe", "dll",
        "wasm", "bin", "class", "pyc", "dmg", "pkg"
    ]

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg"
    ]

    @State var selectedTab: ProTab
    @State var actionNotice: String? = nil
    @State var errorNotice: String? = nil
    @State var activeViewerSheet: ActiveViewerSheet? = nil

    struct CachedReplaceDiff {
        let lines: [String]
        let addedCount: Int
        let removedCount: Int
    }

    struct DocumentParseKey: Equatable {
        let tabID: URL?
        let content: String
        let langHint: String
        let isSensitive: Bool
        let needsDecorations: Bool
    }

    struct CursorScopeKey: Equatable {
        let tabID: URL?
        let cursorLocation: Int
        let contentLength: Int
        let isSensitive: Bool
        let needsDecorations: Bool
    }

    // Tab 0 — Search & Replace (#10)
    @State var searchQuery: String = ""
    @State var replaceQuery: String = ""
    @State var globPattern: String = ""
    @State var isRegexSearch: Bool = false
    @State var isCaseSensitive: Bool = false
    @State var searchMatches: [ProjectSearchMatch] = []
    @State var replacePreviews: [ProjectReplacePreview] = []
    @State var cachedReplaceDiffs: [String: CachedReplaceDiff] = [:]
    @State var selectedReplacePaths: Set<String> = []
    @State var expandedPreviewPaths: Set<String> = []
    @State var capturedWorkspaceRoot: String = ""
    @State var isApplyingReplace: Bool = false

    // Tab 1 — Bookmarks & TODOs (#11)
    @State var bookmarks: [CodeBookmark] = []
    @State var newBookmarkLabel: String = ""
    @State var todoItems: [TodoAnnotationItem] = []
    @State var selectedTodoTag: String = "ALL"

    struct ResolvedInlineImage {
        let url: URL
        let relativePath: String
    }

    // Tab 2 — Fold, Colors & Vim (#8, #9, #15)
    @State var foldedStartLines: Set<Int> = []
    @State var cachedCurrentLine: Int = 1
    @State var cachedFoldRegions: [CodeFoldRegion] = []
    @State var cachedStickyChain: [CodeFoldRegion] = []
    @State var cachedBrackets: [BracketPairSpan] = []
    @State var cachedInlineColors: [InlineColorLiteral] = []
    @State var cachedImageRefs: [InlineImageReference] = []
    @State var cachedCollapsedPreview: String = ""
    @State var cachedContentLines: [String] = []
    @State var thumbnailCache: [String: UIImage] = [:]
    @State var resolvedInlineImageCache: [String: ResolvedInlineImage] = [:]
    @State var cachedSafeRelativePaths: [String] = []
    @State var vimMode: VimMode = .normal
    @State var vimLine: Int = 0
    @State var vimColumn: Int = 0
    @State var vimYankBuffer: String = ""
    @State var vimPendingOperator: String = ""
    @State var vimStatusMessage: String = "-- NORMAL --"
    @State var vimCommandInput: String = ""

    @AppStorage(EditorProSettingsKeys.enableStickyScroll) var enableStickyScroll: Bool = true
    @AppStorage(EditorProSettingsKeys.enableVimQuickBar) var enableVimQuickBar: Bool = false
    @AppStorage(EditorProSettingsKeys.enableThreeFingerTabSwipe) var enableThreeFingerTabSwipe: Bool = true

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
}
