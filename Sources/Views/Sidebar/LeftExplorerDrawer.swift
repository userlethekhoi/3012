import SwiftUI
import UIKit

public enum SidebarActivityTab: Int, CaseIterable, Identifiable {
    case explorer = 0
    case search = 1
    case git = 2
    case ssh = 3
    case extensions = 4

    public var id: Int { rawValue }

    public var icon: String {
        switch self {
        case .explorer: return "doc.on.doc"
        case .search: return "magnifyingglass"
        case .git: return "arrow.triangle.branch"
        case .ssh: return "server.rack"
        case .extensions: return "square.grid.2x2"
        }
    }

    public var title: String {
        switch self {
        case .explorer: return L10n.tr("TRÌNH DUYỆT FILE", "EXPLORER", zh: "文件管理器", ja: "エクスプローラー", ko: "탐색기", ru: "ПРОВОДНИК", es: "EXPLORADOR")
        case .search: return L10n.tr("TÌM KIẾM", "SEARCH", zh: "搜索", ja: "検索", ko: "검색", ru: "ПОИСК", es: "BUSCAR")
        case .git: return L10n.tr("QUẢN LÝ NGUỒN (GIT)", "SOURCE CONTROL", zh: "源代码管理", ja: "ソース管理", ko: "소스 제어", ru: "СИСТЕМА ВЕРСИЙ", es: "CONTROL DE CÓDIGO")
        case .ssh: return "REMOTE - SSH & SFTP"
        case .extensions: return "OPEN VSX EXTENSIONS"
        }
    }
}

public struct LeftExplorerDrawer: View {
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var preferences: EditorPreferences
    @ObservedObject var liveServer: LiveServerService
    @ObservedObject var gitService: GitService
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var extStore: ExtensionStoreService
    @ObservedObject var timelineService: FileTimelineAndArchiveService
    var pcSync: PCSyncService? = nil
    var onInsertSnippet: (String) -> Void
    var onOpenTheosBuilder: () -> Void
    var onOpenXtoolBuilder: () -> Void
    var onRequestOpenSingleFile: (() -> Void)?
    var onRequestOpenFolder: (() -> Void)?
    var onRequestImportZip: (() -> Void)?
    var onOpenPCSyncSheet: () -> Void = {}
    var onOpenLiveShareSheet: () -> Void = {}
    var onOpenPowerToolsSheet: () -> Void = {}
    var onOpenGitHubSheet: (Int) -> Void = { _ in }
    var onJumpToSearchHit: ((URL, Int) -> Void)? = nil
    var onOpenSettings: () -> Void
    var onCloseDrawer: () -> Void

    @ObservedObject private var githubAuth = GitHubAccountService.shared
    @ObservedObject private var vaultService = BiometricVaultService.shared

    @State private var activeActivity: SidebarActivityTab = .explorer
    @State private var showNewFileAlert: Bool = false
    @State private var showNewFolderAlert: Bool = false
    @State private var showNewProjectAlert: Bool = false
    @State private var newItemName: String = ""
    @State private var newProjectName: String = ""
    @State private var targetParentDir: URL?
    @State private var renameTargetURL: URL?
    @State private var showRenameAlert: Bool = false
    @State private var renameText: String = ""
    @State private var exportedZipURL: URL? = nil
    @State private var isExportingZip: Bool = false

    // Search & Replace UI state
    @State private var showSearchReplaceInput: Bool = false
    @State private var workspaceReplaceText: String = ""
    @State private var searchCaseSensitive: Bool = false

    // Git UI state
    @State private var commitMessageInput: String = ""
    @State private var cloneRepoInput: String = ""
    @State private var selectedGitDiffText: String? = nil
    @State private var selectedGitPaths: Set<String> = []
    @State private var remoteBranches: [String] = []
    @State private var isLoadingBranches: Bool = false
    @State private var isRunningGitAction: Bool = false
    @State private var showCreateBranchAlert: Bool = false
    @State private var newBranchNameInput: String = ""

    // SSH UI state
    @State private var showAddVPSSheet: Bool = false
    @State private var draftVPS = VPSHostProfile()
    @State private var draftVPSPassword: String = ""
    @State private var showNewRemoteFileAlert: Bool = false
    @State private var showNewRemoteFolderAlert: Bool = false
    @State private var remoteNewName: String = ""
    @State private var tunnelPortString: String = "3000"
    @FocusState private var isTunnelPortFocused: Bool
    @State private var isProvisioningVPS: Bool = false
    @State private var isRunningSFTPAction: Bool = false
    @State private var provisionOutputText: String? = nil
    @State private var cachedSSHPublicKey: String = ""

    // Extensions UI state
    @State private var openVSXQuery: String = "theme"

    public init(
        workspace: WorkspaceManager,
        preferences: EditorPreferences,
        liveServer: LiveServerService,
        gitService: GitService,
        sshService: SSHWorkspaceService,
        extStore: ExtensionStoreService,
        timelineService: FileTimelineAndArchiveService,
        pcSync: PCSyncService? = nil,
        onInsertSnippet: @escaping (String) -> Void,
        onOpenTheosBuilder: @escaping () -> Void = {},
        onOpenXtoolBuilder: @escaping () -> Void = {},
        onRequestOpenSingleFile: (() -> Void)? = nil,
        onRequestOpenFolder: (() -> Void)? = nil,
        onRequestImportZip: (() -> Void)? = nil,
        onOpenPCSyncSheet: @escaping () -> Void = {},
        onOpenLiveShareSheet: @escaping () -> Void = {},
        onOpenPowerToolsSheet: @escaping () -> Void = {},
        onOpenGitHubSheet: @escaping (Int) -> Void = { _ in },
        onJumpToSearchHit: ((URL, Int) -> Void)? = nil,
        onOpenSettings: @escaping () -> Void,
        onCloseDrawer: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.preferences = preferences
        self.liveServer = liveServer
        self.gitService = gitService
        self.sshService = sshService
        self.extStore = extStore
        self.timelineService = timelineService
        self.pcSync = pcSync
        self.onInsertSnippet = onInsertSnippet
        self.onOpenTheosBuilder = onOpenTheosBuilder
        self.onOpenXtoolBuilder = onOpenXtoolBuilder
        self.onRequestOpenSingleFile = onRequestOpenSingleFile
        self.onRequestOpenFolder = onRequestOpenFolder
        self.onRequestImportZip = onRequestImportZip
        self.onOpenPCSyncSheet = onOpenPCSyncSheet
        self.onOpenLiveShareSheet = onOpenLiveShareSheet
        self.onOpenPowerToolsSheet = onOpenPowerToolsSheet
        self.onOpenGitHubSheet = onOpenGitHubSheet
        self.onJumpToSearchHit = onJumpToSearchHit
        self.onOpenSettings = onOpenSettings
        self.onCloseDrawer = onCloseDrawer
    }

    private func presentLocalPicker(_ mode: WorkspaceDocumentPickerMode) {
        guard !vaultService.isLocked, !workspace.isApplyingAgentCheckpoint else { return }
        onCloseDrawer()
        NativeDocumentPickerPresenter.shared.presentResourcePicker(
            mode: mode,
            initialDelay: 0.28,
            onPickResources: { resources in
                guard !vaultService.isLocked, !workspace.isApplyingAgentCheckpoint else {
                    for resource in resources where resource.hasSecurityScope {
                        resource.url.stopAccessingSecurityScopedResource()
                    }
                    return
                }
                switch mode {
                case .singleFile, .folderFilesCopy:
                    workspace.openExternalSingleFiles(from: resources)
                    liveServer.updateRootDirectory(workspace.rootURL)
                case .folder:
                    if let first = resources.first {
                        for extra in resources.dropFirst() where extra.hasSecurityScope {
                            extra.url.stopAccessingSecurityScopedResource()
                        }
                        workspace.switchWorkspaceFolder(to: first.url, hasSecurityScope: first.hasSecurityScope)
                        liveServer.updateRootDirectory(workspace.rootURL)
                    }
                case .zip:
                    if let first = resources.first {
                        for extra in resources.dropFirst() where extra.hasSecurityScope {
                            extra.url.stopAccessingSecurityScopedResource()
                        }
                        let zipURL = first.url
                        let scoped = first.hasSecurityScope
                        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        Task {
                            defer {
                                if scoped { zipURL.stopAccessingSecurityScopedResource() }
                            }
                            if let importedDir = await timelineService.importProjectZipAsync(from: zipURL, into: docsDir) {
                                guard !vaultService.isLocked else { return }
                                workspace.switchWorkspaceFolder(to: importedDir)
                                liveServer.updateRootDirectory(workspace.rootURL)
                                workspace.statusBannerMessage = preferences.tr(
                                    "Đã giải nén & mở dự án: \(importedDir.lastPathComponent)",
                                    "Extracted & opened project: \(importedDir.lastPathComponent)"
                                )
                            } else if !timelineService.archiveStatusMessage.isEmpty {
                                workspace.statusBannerMessage = timelineService.archiveStatusMessage
                            }
                        }
                    }
                case .themeJSON:
                    for resource in resources where resource.hasSecurityScope {
                        resource.url.stopAccessingSecurityScopedResource()
                    }
                }
            }
        )
    }

    private func extractZipAsync(at url: URL) {
        guard !vaultService.isLocked, !workspace.isApplyingAgentCheckpoint else { return }
        let root = workspace.rootURL
        Task {
            if let extractedDir = await timelineService.extractZipInPlaceAsync(from: url) {
                guard !vaultService.isLocked, workspace.rootURL == root else { return }
                workspace.reloadTree()
                let extractedPrefix = WorkspaceManager.canonicalPath(extractedDir) + "/"
                let skippedBinaryExts: Set<String> = [
                    "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib",
                    "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "mp3", "mp4", "sqlite", "db"
                ]
                let flatInExtracted = workspace.flattenFiles(in: workspace.fileTree).filter { fileURL in
                    WorkspaceManager.canonicalPath(fileURL).hasPrefix(extractedPrefix)
                        && !skippedBinaryExts.contains(fileURL.pathExtension.lowercased())
                }
                if let firstFile = flatInExtracted.first {
                    workspace.openFile(at: firstFile)
                }
                workspace.statusBannerMessage = preferences.tr(
                    "Đã giải nén \(url.lastPathComponent) -> \(extractedDir.lastPathComponent)/",
                    "Extracted \(url.lastPathComponent) -> \(extractedDir.lastPathComponent)/"
                )
                liveServer.notifyFileChanged()
            } else if !timelineService.archiveStatusMessage.isEmpty {
                workspace.statusBannerMessage = timelineService.archiveStatusMessage
            }
        }
    }

    private func triggerOpenSingleFile() {
        onCloseDrawer()
        if let onRequestOpenSingleFile {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                onRequestOpenSingleFile()
            }
        } else {
            presentLocalPicker(.singleFile)
        }
    }

    private func triggerOpenFolder() {
        onCloseDrawer()
        if let onRequestOpenFolder {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                onRequestOpenFolder()
            }
        } else {
            presentLocalPicker(.folder)
        }
    }

    private func triggerImportZip() {
        onCloseDrawer()
        if let onRequestImportZip {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                onRequestImportZip()
            }
        } else {
            presentLocalPicker(.zip)
        }
    }

    @ViewBuilder
    private func starterTemplatesSubmenu() -> some View {
        Menu {
            Button {
                _ = workspace.scaffoldStarterTemplate(kind: .modernWebLanding)
                liveServer.updateRootDirectory(workspace.rootURL)
            } label: {
                Label("Web HTML/CSS/JS Live", systemImage: "globe")
            }
            Button {
                _ = workspace.scaffoldStarterTemplate(kind: .cppCompetitive)
                liveServer.updateRootDirectory(workspace.rootURL)
            } label: {
                Label("C++20 Competitive", systemImage: "terminal")
            }
            Button {
                _ = workspace.scaffoldStarterTemplate(kind: .pythonAutomation)
                liveServer.updateRootDirectory(workspace.rootURL)
            } label: {
                Label("Python 3.12 Automation", systemImage: "terminal")
            }
            Button {
                _ = workspace.scaffoldStarterTemplate(kind: .markdownDocs)
                liveServer.updateRootDirectory(workspace.rootURL)
            } label: {
                Label("Markdown + Mermaid Docs", systemImage: "doc.richtext")
            }
        } label: {
            Label(preferences.tr("Tạo từ Mẫu (Starter Templates)", "Starter Templates"), systemImage: "rectangle.stack.badge.plus")
        }
    }

    public var body: some View {
        let palette = preferences.activePalette

        HStack(spacing: 0) {
            // VS Code Slim Activity Bar (42pt)
            VStack(spacing: 12) {
                Button {
                    onOpenSettings()
                } label: {
                    IDECodeMarkVector(size: 26)
                }
                .buttonStyle(.plain)
                .padding(.top, 10)
                .padding(.bottom, 2)

                ForEach(SidebarActivityTab.allCases) { tab in
                    Button {
                        activeActivity = tab
                        if tab == .git {
                            guard !vaultService.isLocked, !isRunningGitAction else { return }
                            let root = workspace.rootURL
                            Task {
                                await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
                                guard workspace.rootURL == root else { return }
                                if !sshService.isConnected && !gitService.remoteOriginURL.isEmpty {
                                    await gitService.refreshRemoteDivergence(workspaceRoot: root)
                                }
                            }
                        } else if tab == .extensions && extStore.searchResults.isEmpty {
                            guard !vaultService.isLocked else { return }
                            Task { await extStore.searchOpenVSX(query: openVSXQuery) }
                        }
                    } label: {
                        ZStack(alignment: .leading) {
                            if activeActivity == tab {
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(Color(hex: palette.accent))
                                    .frame(width: 2.5, height: 20)
                            }

                            ZStack(alignment: .topTrailing) {
                                Image(systemName: tab.icon)
                                    .symbolRenderingMode(.hierarchical)
                                    .font(.system(size: 15.5, weight: activeActivity == tab ? .semibold : .regular))
                                    .foregroundColor(activeActivity == tab ? Color(hex: palette.foreground) : Color(hex: palette.gutterForeground))
                                    .frame(width: 40, height: 34)

                                if tab == .ssh && sshService.isConnected {
                                    Circle().fill(Color.green).frame(width: 7, height: 7).offset(x: -5, y: 3)
                                } else if tab == .git && workspace.totalDecoratedFilesCount > 0 {
                                    Circle().fill(Color(hex: palette.accent)).frame(width: 7, height: 7).offset(x: -5, y: 3)
                                }
                            }
                        }
                    }
                }

                Spacer()

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 16))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 34, height: 34)
                }
                .padding(.bottom, 10)
            }
            .frame(width: 42)
            .background(Color(hex: palette.headerBackground))

            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

            // Main Sidebar Content Area
            VStack(spacing: 0) {
                HStack {
                    Text(activeActivity.title)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    Spacer()
                    Button {
                        onCloseDrawer()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Color(hex: palette.headerBackground))

                Group {
                    switch activeActivity {
                    case .explorer:
                        explorerSection(palette: palette)
                    case .search:
                        searchSection(palette: palette)
                    case .git:
                        gitSourceControlSection(palette: palette)
                    case .ssh:
                        remoteSSHSection(palette: palette)
                    case .extensions:
                        extensionsMarketplaceSection(palette: palette)
                    }
                }

                Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                // Bottom Status Strip (Open Folder / Import-Export .zip / Go Live)
                HStack(spacing: 6) {
                    Menu {
                        Button {
                            triggerOpenFolder()
                        } label: {
                            Label(preferences.tr("Mở Thư mục trên máy (Folder)", "Open Device Folder (Folder)"), systemImage: "folder")
                        }
                        Button {
                            triggerImportZip()
                        } label: {
                            Label(preferences.tr("Nhập & Tự giải nén .zip", "Import & Auto-Extract .zip"), systemImage: "arrow.down.doc")
                        }
                        Button {
                            newProjectName = ""
                            showNewProjectAlert = true
                        } label: {
                            Label(preferences.tr("Tạo Project Mới...", "New Project Workspace..."), systemImage: "folder.badge.plus")
                        }
                        starterTemplatesSubmenu()
                        Button {
                            guard !vaultService.isLocked, !isExportingZip, !workspace.isApplyingAgentCheckpoint else { return }
                            guard workspace.saveAllTabs() else { return }
                            let root = workspace.rootURL
                            let displayName = workspace.workspaceDisplayName
                            isExportingZip = true
                            Task {
                                defer { isExportingZip = false }
                                let zipURL = await timelineService.exportProjectZipAsync(
                                    workspaceRoot: root,
                                    preferredArchiveName: displayName
                                )
                                guard !vaultService.isLocked, workspace.rootURL == root else { return }
                                exportedZipURL = zipURL
                                if let zipURL {
                                    workspace.statusBannerMessage = preferences.tr(
                                        "Đã đóng gói \(zipURL.lastPathComponent) — bấm Chia sẻ bên dưới.",
                                        "Exported \(zipURL.lastPathComponent) — tap Share below."
                                    )
                                } else if !timelineService.archiveStatusMessage.isEmpty {
                                    workspace.statusBannerMessage = timelineService.archiveStatusMessage
                                }
                            }
                        } label: {
                            Label(
                                isExportingZip
                                    ? preferences.tr("Đang nén .zip...", "Exporting .zip...")
                                    : preferences.tr("Đóng gói Dự án ra .zip", "Export Project as .zip"),
                                systemImage: "doc.zipper"
                            )
                        }
                        .disabled(vaultService.isLocked || isExportingZip)
                        Divider()
                        Button {
                            onOpenTheosBuilder()
                        } label: {
                            Label(preferences.tr("Theos Tweak / Mod Menu (.deb/.dylib)", "Theos Tweak / Mod Menu (.deb/.dylib)"), systemImage: "hammer.fill")
                        }
                        Button {
                            onOpenXtoolBuilder()
                        } label: {
                            Label(preferences.tr("xtool Studio (.ipa / Dylib Injector)", "xtool Studio (.ipa / Dylib Injector)"), systemImage: "cube.transparent.fill")
                        }
                    } label: {
                        Label(preferences.tr("Dự án / .zip", "Project / .zip"), systemImage: "folder.badge.plus")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(Color(hex: palette.foreground))
                    }

                    if let zipURL = exportedZipURL {
                        CompatibleFileShareButton(item: zipURL) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(Color(hex: palette.accent))
                        }
                    }

                    Spacer()

                    Button {
                        if liveServer.isRunning {
                            liveServer.stop()
                        } else {
                            liveServer.start(
                                serving: workspace.rootURL,
                                keepAliveInBackground: preferences.keepServerInBackground
                            )
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(liveServer.isRunning ? Color.green : Color.gray)
                                .frame(width: 6, height: 6)
                            Text(liveServer.isRunning ? "Live :\(liveServer.port)" : "Go Live")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color(hex: palette.currentLineBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(5)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(hex: palette.headerBackground))
            }
            .background(Color(hex: palette.sidebarBackground))
        }
        // Alerts & Sheets
        .compatibleTextInputAlert(
            preferences.tr("Tạo File Mới", "New File"),
            isPresented: $showNewFileAlert,
            text: $newItemName,
            placeholder: preferences.tr("Ví dụ: main.cpp, index.html, app.py", "e.g. main.cpp, index.html, app.py"),
            confirmTitle: preferences.tr("Tạo", "Create"),
            cancelTitle: preferences.tr("Hủy", "Cancel")
        ) {
            let created = workspace.createFile(named: newItemName, in: targetParentDir)
            newItemName = ""
            targetParentDir = nil
            if created != nil {
                onCloseDrawer()
            }
        }
        .compatibleTextInputAlert(
            preferences.tr("Tạo Thư Mục Mới", "New Folder"),
            isPresented: $showNewFolderAlert,
            text: $newItemName,
            placeholder: preferences.tr("Tên thư mục", "Folder name"),
            confirmTitle: preferences.tr("Tạo", "Create"),
            cancelTitle: preferences.tr("Hủy", "Cancel")
        ) {
            workspace.createFolder(named: newItemName, in: targetParentDir)
            newItemName = ""
            targetParentDir = nil
        }
        .compatibleTextInputAlert(
            preferences.tr("Đổi Tên", "Rename"),
            isPresented: $showRenameAlert,
            text: $renameText,
            placeholder: preferences.tr("Tên mới", "New name"),
            confirmTitle: preferences.tr("Lưu", "Save"),
            cancelTitle: preferences.tr("Hủy", "Cancel")
        ) {
            if let url = renameTargetURL {
                workspace.renameItem(at: url, to: renameText)
            }
            renameTargetURL = nil
            showRenameAlert = false
        }
        .onChange(of: showRenameAlert) { presented in
            if !presented {
                DispatchQueue.main.async {
                    renameTargetURL = nil
                }
            }
        }
        .compatibleTextInputAlert(
            "Tạo File Trên VPS (SFTP)",
            isPresented: $showNewRemoteFileAlert,
            text: $remoteNewName,
            placeholder: "Ví dụ: server.cpp, app.py",
            confirmTitle: "Tạo & Mở",
            cancelTitle: "Hủy"
        ) {
            let name = remoteNewName
            remoteNewName = ""
            guard !vaultService.isLocked, sshService.isConnected, !isRunningSFTPAction else { return }
            isRunningSFTPAction = true
            Task {
                defer { isRunningSFTPAction = false }
                if let localMirror = await sshService.createRemoteFile(named: name) {
                    guard !vaultService.isLocked else { return }
                    workspace.openFile(at: localMirror)
                    onCloseDrawer()
                }
            }
        }
        .compatibleTextInputAlert(
            "Tạo Thư Mục Trên VPS",
            isPresented: $showNewRemoteFolderAlert,
            text: $remoteNewName,
            placeholder: "Tên thư mục trên VPS",
            confirmTitle: "Tạo",
            cancelTitle: "Hủy"
        ) {
            let name = remoteNewName
            remoteNewName = ""
            guard !vaultService.isLocked, sshService.isConnected, !isRunningSFTPAction else { return }
            isRunningSFTPAction = true
            Task {
                defer { isRunningSFTPAction = false }
                await sshService.createRemoteFolder(named: name)
            }
        }
        .compatibleTextInputAlert(
            preferences.tr("Tạo Project Mới", "New Project Workspace"),
            isPresented: $showNewProjectAlert,
            text: $newProjectName,
            placeholder: preferences.tr("Tên dự án (ví dụ: MyWebApp)", "Project name (e.g. MyWebApp)"),
            confirmTitle: preferences.tr("Tạo & Mở", "Create & Open"),
            cancelTitle: preferences.tr("Hủy", "Cancel")
        ) {
            workspace.createNewProjectWorkspace(named: newProjectName)
            liveServer.updateRootDirectory(workspace.rootURL)
            newProjectName = ""
        }
        .compatibleTextInputAlert(
            preferences.tr("Tạo Nhánh Mới (Git Branch)", "Create New Git Branch"),
            isPresented: $showCreateBranchAlert,
            text: $newBranchNameInput,
            placeholder: "feature/my-feature",
            confirmTitle: preferences.tr("Tạo & Chuyển", "Create & Switch"),
            cancelTitle: preferences.tr("Hủy", "Cancel")
        ) {
            let branch = newBranchNameInput
            newBranchNameInput = ""
            guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
            let root = workspace.rootURL
            isRunningGitAction = true
            Task {
                defer { isRunningGitAction = false }
                _ = await gitService.createAndCheckoutBranch(name: branch, workspaceRoot: root)
            }
        }
        .sheet(isPresented: $showAddVPSSheet) {
            vpsEditorSheet()
                .onAppear {
                    if cachedSSHPublicKey.isEmpty {
                        cachedSSHPublicKey = KeychainVault.generateOrLoadDeviceEd25519Key().publicKeyAuthorizedLine
                    }
                }
        }
        .onChange(of: sshService.activeTunnels) { tunnels in
            let enable = sshService.isConnected
                && !BiometricVaultService.shared.isLocked
                && preferences.keepServerInBackground
                && !tunnels.isEmpty
            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(enable)
        }
        .onChange(of: sshService.isConnected) { connected in
            if !connected || BiometricVaultService.shared.isLocked {
                AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
            }
        }
        .onChange(of: preferences.keepServerInBackground) { keepAlive in
            let enable = keepAlive
                && sshService.isConnected
                && !BiometricVaultService.shared.isLocked
                && !sshService.activeTunnels.isEmpty
            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(enable)
        }
        .onChange(of: vaultService.isLocked) { locked in
            if locked {
                AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                showAddVPSSheet = false
            }
        }
        .onChange(of: workspace.rootURL) { _ in
            selectedGitPaths.removeAll()
            selectedGitDiffText = nil
            exportedZipURL = nil
        }
    }

    // MARK: - 1. Explorer Section
    @ViewBuilder
    private func explorerSection(palette: IDEColorPalette) -> some View {
        VStack(spacing: 0) {
            // Project Switcher + Quick File/Folder Actions
            HStack(spacing: 6) {
                Menu {
                    if !workspace.availableWorkspaces.isEmpty {
                        Section(preferences.tr("Dự án trên máy", "Device Projects")) {
                            ForEach(workspace.availableWorkspaces, id: \.self) { folderURL in
                                Button {
                                    workspace.switchWorkspaceFolder(to: folderURL)
                                    liveServer.updateRootDirectory(workspace.rootURL)
                                } label: {
                                    if WorkspaceManager.canonicalPath(folderURL) == WorkspaceManager.canonicalPath(workspace.rootURL) {
                                        Label(folderURL.lastPathComponent, systemImage: "checkmark")
                                    } else {
                                        Label(folderURL.lastPathComponent, systemImage: "folder")
                                    }
                                }
                            }
                        }
                        Divider()
                    }
                    Button {
                        triggerOpenSingleFile()
                    } label: {
                        Label(preferences.tr("Mở File lẻ trên máy (File)...", "Open File on Device (File)..."), systemImage: "arrow.up.doc")
                    }
                    Button {
                        triggerOpenFolder()
                    } label: {
                        Label(preferences.tr("Mở Thư mục trên máy (Folder)...", "Open Folder on Device (Folder)..."), systemImage: "folder.badge.plus")
                    }
                    Button {
                        triggerImportZip()
                    } label: {
                        Label(preferences.tr("Nhập & Tự giải nén .zip...", "Import & Auto-Extract .zip..."), systemImage: "doc.zipper")
                    }
                    Button {
                        newProjectName = ""
                        showNewProjectAlert = true
                    } label: {
                        Label(preferences.tr("Tạo Project Mới...", "Create New Project..."), systemImage: "plus.rectangle.on.folder")
                    }
                    starterTemplatesSubmenu()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10))
                            .foregroundColor(Color(hex: palette.accent))
                        Text(workspace.workspaceDisplayName.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.accent))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(hex: palette.currentLineBackground))
                    .cornerRadius(5)
                }

                Spacer()

                if workspace.totalDecoratedFilesCount > 0 {
                    Button {
                        workspace.resetDiffBaselineToCurrentDisk()
                    } label: {
                        Image(systemName: "checkmark.seal")
                            .font(.system(size: 11.5))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                    .help("Đặt trạng thái hiện tại làm mốc chuẩn (Xóa dấu U/A/M/D)")
                }
                Button {
                    targetParentDir = workspace.rootURL
                    newItemName = ""
                    showNewFileAlert = true
                } label: {
                    Image(systemName: "doc.badge.plus").font(.system(size: 12.5)).foregroundColor(Color(hex: palette.foreground))
                }
                Button {
                    targetParentDir = workspace.rootURL
                    newItemName = ""
                    showNewFolderAlert = true
                } label: {
                    Image(systemName: "folder.badge.plus").font(.system(size: 12.5)).foregroundColor(Color(hex: palette.foreground))
                }
                Button {
                    workspace.reloadTree()
                    workspace.refreshAvailableWorkspaces()
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11.5)).foregroundColor(Color(hex: palette.gutterForeground))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            // Prominent 1-Tap Open File / Open Folder / Import Zip Strip
            HStack(spacing: 5) {
                Button {
                    triggerOpenSingleFile()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(preferences.tr("Mở File", "Open File"))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Color(hex: palette.accent).opacity(0.16))
                    .foregroundColor(Color(hex: palette.accent))
                    .cornerRadius(6)
                }

                Button {
                    triggerOpenFolder()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "folder")
                            .font(.system(size: 10, weight: .semibold))
                        Text(preferences.tr("Folder", "Folder"))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.foreground))
                    .cornerRadius(6)
                }

                Button {
                    triggerImportZip()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.zipper")
                            .font(.system(size: 10, weight: .semibold))
                        Text(preferences.tr(".zip", ".zip"))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.foreground))
                    .cornerRadius(6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 5)

            // Quick Strip: PC Sync (Wi-Fi/4G) + Share :5500 + Developer Power Tools
            HStack(spacing: 5) {
                Button {
                    onCloseDrawer()
                    onOpenPCSyncSheet()
                } label: {
                    HStack(spacing: 4) {
                        if pcSync?.isConnected == true {
                            Circle().fill(Color.green).frame(width: 5.5, height: 5.5)
                        } else {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        Text(pcSync?.isConnected == true
                             ? (pcSync?.transportMode == .wifiLAN ? "Wi-Fi" : "4G/5G")
                             : "PC Sync")
                            .font(.system(size: 9.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4.5)
                    .background((pcSync?.isConnected == true) ? Color.green.opacity(0.18) : Color(hex: palette.currentLineBackground))
                    .foregroundColor((pcSync?.isConnected == true) ? .green : Color(hex: palette.foreground))
                    .cornerRadius(6)
                }

                Button {
                    onCloseDrawer()
                    onOpenLiveShareSheet()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(liveServer.isShareLinkEnabled ? "Share (\(liveServer.sharedViewerCount))" : "Share :\(liveServer.port)")
                            .font(.system(size: 9.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4.5)
                    .background(liveServer.isShareLinkEnabled ? Color.green.opacity(0.18) : Color(hex: palette.currentLineBackground))
                    .foregroundColor(liveServer.isShareLinkEnabled ? .green : Color(hex: palette.foreground))
                    .cornerRadius(6)
                }

                Button {
                    onCloseDrawer()
                    onOpenPowerToolsSheet()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Tools")
                            .font(.system(size: 9.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4.5)
                    .background(Color(hex: palette.currentLineBackground))
                    .foregroundColor(Color(hex: palette.accent))
                    .cornerRadius(6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)

            if let banner = workspace.statusBannerMessage, !banner.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundColor(.green)
                    Text(banner)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Color(hex: palette.foreground))
                        .lineLimit(2)
                    Spacer()
                    Button {
                        workspace.statusBannerMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.green.opacity(0.14))
                .cornerRadius(6)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(workspace.fileTree) { node in
                        FileNodeRow(
                            node: node,
                            depth: 0,
                            workspace: workspace,
                            activeURL: workspace.activeTabID,
                            palette: palette,
                            onSelectFile: { url in
                                if url.pathExtension.lowercased() == "zip" {
                                    extractZipAsync(at: url)
                                } else {
                                    workspace.openFile(at: url)
                                    onCloseDrawer()
                                }
                            },
                            onExtractZip: { url in
                                extractZipAsync(at: url)
                            },
                            onNewFileInDir: { dir in
                                targetParentDir = dir
                                newItemName = ""
                                showNewFileAlert = true
                            },
                            onNewFolderInDir: { dir in
                                targetParentDir = dir
                                newItemName = ""
                                showNewFolderAlert = true
                            },
                            onRename: { url in
                                renameText = url.lastPathComponent
                                renameTargetURL = url
                                showRenameAlert = true
                            },
                            onDelete: { url in
                                workspace.deleteItem(at: url)
                            },
                            onRestoreDeleted: { url in
                                workspace.restoreDeletedFile(at: url)
                            },
                            onDismissDeleted: { url in
                                workspace.dismissDeletedGhost(at: url)
                            }
                        )
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 12)
            }
        }
    }

    // MARK: - 2. Search & Replace Section
    @ViewBuilder
    private func searchSection(palette: IDEColorPalette) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(Color(hex: palette.gutterForeground))
                TextField(preferences.tr("Tìm nội dung toàn dự án...", "Search across workspace..."), text: $workspace.searchQuery)
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(hex: palette.foreground))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: workspace.searchQuery) { q in
                        workspace.performWorkspaceSearch(q, caseSensitive: searchCaseSensitive)
                    }

                Button {
                    searchCaseSensitive.toggle()
                    workspace.performWorkspaceSearch(workspace.searchQuery, caseSensitive: searchCaseSensitive)
                } label: {
                    Text("Aa")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(searchCaseSensitive ? Color(hex: palette.accent) : Color(hex: palette.currentLineBackground))
                        .foregroundColor(searchCaseSensitive ? .white : Color(hex: palette.gutterForeground))
                        .cornerRadius(4)
                }

                Button {
                    showSearchReplaceInput.toggle()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 4)
                        .background(showSearchReplaceInput ? Color(hex: palette.accent).opacity(0.22) : Color(hex: palette.currentLineBackground))
                        .foregroundColor(showSearchReplaceInput ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground))
                        .cornerRadius(4)
                }
            }
            .padding(7)
            .background(Color(hex: palette.editorBackground))
            .cornerRadius(7)
            .padding(.horizontal, 10)
            .padding(.top, 8)

            if showSearchReplaceInput {
                VStack(spacing: 6) {
                    TextField(preferences.tr("Thay thế bằng...", "Replace with..."), text: $workspaceReplaceText)
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: palette.foreground))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(7)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(7)

                    Button {
                        let res = workspace.performWorkspaceReplace(
                            query: workspace.searchQuery,
                            replacement: workspaceReplaceText,
                            caseSensitive: searchCaseSensitive
                        )
                        workspace.statusBannerMessage = preferences.tr(
                            "Đã thay thế \(res.replacements) vị trí trong \(res.filesUpdated) file",
                            "Replaced \(res.replacements) occurrences in \(res.filesUpdated) file(s)"
                        )
                    } label: {
                        Label(preferences.tr("Thay thế toàn dự án", "Replace All in Workspace"), systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color(hex: palette.accent))
                            .foregroundColor(.white)
                            .cornerRadius(6)
                    }
                    .disabled(workspace.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 10)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(workspace.searchResults.enumerated()), id: \.offset) { _, hit in
                        Button {
                            if let onJumpToSearchHit {
                                onJumpToSearchHit(hit.url, hit.line)
                            } else {
                                workspace.openFile(at: hit.url)
                                onCloseDrawer()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(workspace.relativePath(for: hit.url)):\(hit.line)")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.accent))
                                Text(hit.preview)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .background(Color(hex: palette.currentLineBackground))
                            .cornerRadius(6)
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            .studioTapToDismissKeyboard()
        }
    }

    // MARK: - 3. Git & GitHub Source Control Section (Phase 2)
    @ViewBuilder
    private func gitSourceControlSection(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                // GitHub Account Status & Quick Hub
                VStack(alignment: .leading, spacing: 6) {
                    if let acc = githubAuth.activeAccount {
                        HStack(spacing: 8) {
                            Image(systemName: acc.hasPrivateRepoAccess ? "checkmark.shield.fill" : "person.crop.circle.badge.checkmark")
                                .font(.system(size: 15))
                                .foregroundColor(.green)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("@\(acc.login)")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(Color(hex: palette.foreground))
                                Text(acc.hasPrivateRepoAccess
                                     ? preferences.tr("Private & Public Repo • \(acc.scopesSummary)", "Private & Public Repos • \(acc.scopesSummary)")
                                     : preferences.tr("Public Repo only (\(acc.scopesSummary))", "Public Repos only (\(acc.scopesSummary))"))
                                    .font(.system(size: 9.5))
                                    .foregroundColor(.green)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                onOpenGitHubSheet(0)
                            } label: {
                                Text(preferences.tr("Đổi", "Switch"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(Color(hex: palette.editorBackground))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .cornerRadius(5)
                            }
                            .buttonStyle(.plain)
                        }

                        HStack(spacing: 6) {
                            Button {
                                onOpenGitHubSheet(1)
                            } label: {
                                Label(preferences.tr("Kho Repo", "Repos"), systemImage: "folder.badge.person.crop")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color.purple.opacity(0.22))
                                    .foregroundColor(.purple)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)

                            Button {
                                onOpenGitHubSheet(2)
                            } label: {
                                Label(preferences.tr("Publish / PR", "Publish / PR"), systemImage: "arrow.up.forward.app")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color(hex: palette.editorBackground))
                                    .foregroundColor(Color(hex: palette.accent))
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Button {
                            onOpenGitHubSheet(0)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "key.fill")
                                    .font(.system(size: 14))
                                    .foregroundColor(.purple)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(preferences.tr("Kết nối Tài khoản GitHub", "Connect GitHub Account"))
                                        .font(.system(size: 11.5, weight: .bold))
                                        .foregroundColor(Color(hex: palette.foreground))
                                    Text(preferences.tr("1-chạm để đọc Private Repo, Pull & Push", "1-tap for Private Repos, Pull & Push"))
                                        .font(.system(size: 9.5))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                            }
                            .padding(8)
                            .background(Color.purple.opacity(0.14))
                            .cornerRadius(7)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(7)
                .background(Color(hex: palette.currentLineBackground))
                .cornerRadius(7)

                if !gitService.statusBanner.isEmpty {
                    Text(gitService.statusBanner)
                        .font(.system(size: 11))
                        .foregroundColor(Color(hex: palette.accent))
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(hex: palette.currentLineBackground))
                        .cornerRadius(6)
                }

                // Commit, Pull & Push Box
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Menu {
                            if !remoteBranches.isEmpty {
                                Section(preferences.tr("Nhánh GitHub Remote", "GitHub Remote Branches")) {
                                    ForEach(remoteBranches, id: \.self) { branch in
                                        Button {
                                            gitService.selectBranch(branch, workspaceRoot: workspace.rootURL)
                                        } label: {
                                            if branch == gitService.currentBranch {
                                                Label(branch, systemImage: "checkmark")
                                            } else {
                                                Text(branch)
                                            }
                                        }
                                    }
                                }
                                Divider()
                            }
                            Button {
                                guard !vaultService.isLocked, !isLoadingBranches, !isRunningGitAction else { return }
                                isLoadingBranches = true
                                Task {
                                    defer { isLoadingBranches = false }
                                    remoteBranches = await gitService.fetchRemoteBranches()
                                }
                            } label: {
                                Label(preferences.tr("Tải danh sách Branch từ GitHub", "Fetch Branches from GitHub"), systemImage: "arrow.clockwise")
                            }
                            .disabled(vaultService.isLocked || isLoadingBranches || isRunningGitAction)
                            Button {
                                guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
                                newBranchNameInput = ""
                                showCreateBranchAlert = true
                            } label: {
                                Label(preferences.tr("Tạo Branch mới...", "Create New Branch..."), systemImage: "plus.circle")
                            }
                            .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy)
                        } label: {
                            HStack(spacing: 4) {
                                Label("Branch: \(gitService.currentBranch)", systemImage: "arrow.triangle.branch")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(hex: palette.foreground))
                                if isLoadingBranches {
                                    ProgressView().scaleEffect(0.6)
                                } else {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                            }
                        }

                        Spacer()

                        if gitService.aheadCount > 0 || gitService.behindCount > 0 {
                            HStack(spacing: 4) {
                                if gitService.aheadCount > 0 {
                                    Text("↑\(gitService.aheadCount)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.green)
                                }
                                if gitService.behindCount > 0 {
                                    Text("↓\(gitService.behindCount)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.orange)
                                }
                            }
                        }

                        Button {
                            guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
                            let root = workspace.rootURL
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
                                guard workspace.rootURL == root else { return }
                                let validPaths = Set(gitService.changedFiles.map(\.relativePath))
                                selectedGitPaths = selectedGitPaths.intersection(validPaths)
                                if sshService.remoteDirectoryBound(to: root) == nil && !gitService.remoteOriginURL.isEmpty {
                                    await gitService.refreshRemoteDivergence(workspaceRoot: root)
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 11))
                        }
                        .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy)
                    }

                    if !gitService.remoteOriginURL.isEmpty {
                        Text(gitService.remoteOriginURL)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    TextField("Commit message...", text: $commitMessageInput)
                        .font(.system(size: 12))
                        .padding(7)
                        .background(Color(hex: palette.editorBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(6)

                    let isGitActionLocked = vaultService.isLocked || isRunningGitAction || gitService.isBusy

                    HStack(spacing: 5) {
                        Button {
                            guard !isGitActionLocked else { return }
                            StudioKeyboardDismiss.dismiss()
                            guard workspace.saveAllTabs() else { return }
                            let root = workspace.rootURL
                            let msg = commitMessageInput
                            let staged = selectedGitPaths.intersection(Set(gitService.changedFiles.map(\.relativePath)))
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                let ok = await gitService.commitAll(
                                    message: msg,
                                    workspaceRoot: root,
                                    sshService: sshService,
                                    selectedPaths: staged.isEmpty ? nil : staged
                                )
                                guard ok, workspace.rootURL == root else { return }
                                commitMessageInput = ""
                                selectedGitPaths.removeAll()
                                workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                            }
                        } label: {
                            let stagedCount = selectedGitPaths.intersection(Set(gitService.changedFiles.map(\.relativePath))).count
                            Label(
                                stagedCount > 0
                                    ? preferences.tr("Commit (\(stagedCount))", "Commit (\(stagedCount))")
                                    : "Commit All",
                                systemImage: "checkmark.circle.fill"
                            )
                                .font(.system(size: 10.5, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(Color(hex: palette.accent))
                                .foregroundColor(.white)
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                        .disabled(isGitActionLocked)
                        .opacity(isGitActionLocked ? 0.55 : 1.0)

                        Button {
                            guard !isGitActionLocked else { return }
                            let root = workspace.rootURL
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                if let boundRemote = sshService.remoteDirectoryBound(to: root) {
                                    guard sshService.isConnected, !BiometricVaultService.shared.isLocked else { return }
                                    let res = await sshService.executeGitCommandOnVPS(
                                        ["pull", "--rebase"],
                                        in: boundRemote,
                                        githubToken: githubAuth.activeToken
                                    )
                                    guard workspace.rootURL == root else { return }
                                    gitService.statusBanner = res.output
                                    await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
                                } else {
                                    let ok = await gitService.pullFromGitHub(into: root, workspace: workspace)
                                    if ok && workspace.rootURL == root {
                                        workspace.reloadTree()
                                        workspace.reloadOpenTabsFromDisk()
                                        workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                    }
                                }
                            }
                        } label: {
                            Label("Pull", systemImage: "icloud.and.arrow.down")
                                .font(.system(size: 10.5, weight: .bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(Color(hex: palette.currentLineBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                        .disabled(isGitActionLocked)
                        .opacity(isGitActionLocked ? 0.55 : 1.0)

                        Button {
                            guard !isGitActionLocked else { return }
                            StudioKeyboardDismiss.dismiss()
                            let root = workspace.rootURL
                            let msg = commitMessageInput
                            let staged = selectedGitPaths.intersection(Set(gitService.changedFiles.map(\.relativePath)))
                            if let boundRemote = sshService.remoteDirectoryBound(to: root) {
                                guard sshService.isConnected, workspace.saveAllTabs() else { return }
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
                                    let trimmedMsg = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !trimmedMsg.isEmpty {
                                        let committed = await gitService.commitAll(
                                            message: trimmedMsg,
                                            workspaceRoot: root,
                                            sshService: sshService,
                                            selectedPaths: staged.isEmpty ? nil : staged
                                        )
                                        guard committed, workspace.rootURL == root else { return }
                                        commitMessageInput = ""
                                        selectedGitPaths.removeAll()
                                        workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                    }
                                    guard sshService.isConnected,
                                          !BiometricVaultService.shared.isLocked,
                                          workspace.rootURL == root else { return }
                                    let res = await sshService.executeGitCommandOnVPS(
                                        ["push"],
                                        in: boundRemote,
                                        githubToken: githubAuth.activeToken
                                    )
                                    guard workspace.rootURL == root else { return }
                                    gitService.statusBanner = res.output
                                    await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
                                }
                            } else {
                                if gitService.resolvedGitHubToken.isEmpty {
                                    gitService.statusBanner = preferences.tr(
                                        "Kết nối tài khoản GitHub để Push trực tiếp lên repository của bạn.",
                                        "Connect your GitHub account to push directly to your repository."
                                    )
                                    onOpenGitHubSheet(0)
                                    return
                                }
                                if gitService.remoteOriginURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    gitService.statusBanner = preferences.tr(
                                        "Workspace chưa gắn GitHub repository — hãy Publish lên GitHub.",
                                        "This workspace has no GitHub remote yet — publish it to GitHub."
                                    )
                                    onOpenGitHubSheet(2)
                                    return
                                }
                                guard workspace.saveAllTabs() else { return }
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
                                    let ok = await gitService.pushToGitHubREST(workspaceRoot: root, commitMessage: msg)
                                    guard ok, workspace.rootURL == root else { return }
                                    if !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        commitMessageInput = ""
                                    }
                                    selectedGitPaths.removeAll()
                                    workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                }
                            }
                        } label: {
                            Label("Push", systemImage: "arrow.up.to.line")
                                .font(.system(size: 10.5, weight: .bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.green.opacity(0.85))
                                .foregroundColor(.black)
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                        .disabled(isGitActionLocked)
                        .opacity(isGitActionLocked ? 0.55 : 1.0)
                    }

                    if gitService.lastPushRejectedNonFastForward && sshService.remoteDirectoryBound(to: workspace.rootURL) == nil {
                        HStack(spacing: 6) {
                            Button {
                                guard !isGitActionLocked else { return }
                                let root = workspace.rootURL
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
                                    let ok = await gitService.pullFromGitHub(into: root, workspace: workspace)
                                    if ok && workspace.rootURL == root {
                                        workspace.reloadTree()
                                        workspace.reloadOpenTabsFromDisk()
                                        workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                    }
                                }
                            } label: {
                                Label(preferences.tr("Pull Trước", "Pull First"), systemImage: "icloud.and.arrow.down")
                                    .font(.system(size: 10, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color.orange.opacity(0.22))
                                    .foregroundColor(.orange)
                                    .cornerRadius(5)
                            }
                            .buttonStyle(.plain)
                            .disabled(isGitActionLocked)
                            .opacity(isGitActionLocked ? 0.55 : 1.0)

                            Button {
                                guard !isGitActionLocked else { return }
                                let root = workspace.rootURL
                                let msg = commitMessageInput
                                guard workspace.saveAllTabs() else { return }
                                isRunningGitAction = true
                                Task {
                                    defer { isRunningGitAction = false }
                                    let ok = await gitService.pushToGitHubREST(workspaceRoot: root, commitMessage: msg, force: true)
                                    guard ok, workspace.rootURL == root else { return }
                                    commitMessageInput = ""
                                    selectedGitPaths.removeAll()
                                    workspace.resetDiffBaselineToCurrentDisk(with: gitService.commits.first?.snapshotFiles)
                                }
                            } label: {
                                Label("Force Push", systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(Color.red.opacity(0.22))
                                    .foregroundColor(.red)
                                    .cornerRadius(5)
                            }
                            .buttonStyle(.plain)
                            .disabled(isGitActionLocked)
                            .opacity(isGitActionLocked ? 0.55 : 1.0)
                        }
                    }
                }

                Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                // Changed Files List
                HStack {
                    Text(preferences.tr("THAY ĐỔI (\(gitService.changedFiles.count))", "CHANGES (\(gitService.changedFiles.count))"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    Spacer()
                    if !gitService.changedFiles.isEmpty {
                        Button {
                            let all = Set(gitService.changedFiles.map(\.relativePath))
                            if selectedGitPaths.intersection(all).count == all.count {
                                selectedGitPaths.removeAll()
                            } else {
                                selectedGitPaths = all
                            }
                        } label: {
                            Text(selectedGitPaths.isEmpty
                                 ? preferences.tr("Chọn từng file", "Select files")
                                 : preferences.tr("Bỏ chọn (\(selectedGitPaths.count))", "Clear (\(selectedGitPaths.count))"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(Color(hex: palette.accent))
                        }
                        .buttonStyle(.plain)
                    }
                }

                ForEach(gitService.changedFiles) { item in
                    let statusColor: Color = {
                        if let hex = item.diffKind.colorHex(isDark: palette.isDark) {
                            return Color(hex: hex)
                        }
                        return Color(hex: palette.foreground)
                    }()
                    let isSelected = selectedGitPaths.contains(item.relativePath)

                    HStack(spacing: 6) {
                        Button {
                            if isSelected {
                                selectedGitPaths.remove(item.relativePath)
                            } else {
                                selectedGitPaths.insert(item.relativePath)
                            }
                        } label: {
                            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                .font(.system(size: 11.5))
                                .foregroundColor(isSelected ? Color(hex: palette.accent) : Color(hex: palette.gutterForeground))
                        }
                        .buttonStyle(.plain)

                        Text(item.statusBadge)
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                            .foregroundColor(statusColor)
                            .frame(width: 15)

                        Button {
                            selectedGitDiffText = gitService.diffPreview(for: item.relativePath, workspaceRoot: workspace.rootURL)
                        } label: {
                            Text(item.relativePath)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundColor(statusColor)
                                .strikethrough(item.diffKind.isStrikethrough, color: statusColor)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if item.addedLines > 0 || item.removedLines > 0 {
                            HStack(spacing: 3) {
                                if item.addedLines > 0 {
                                    Text("+\(item.addedLines)")
                                        .foregroundColor(Color(hex: palette.isDark ? "#73C991" : "#1A7F37"))
                                }
                                if item.removedLines > 0 {
                                    Text("-\(item.removedLines)")
                                        .foregroundColor(Color(hex: palette.isDark ? "#F14C4C" : "#CF222E"))
                                }
                            }
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        }

                        Button {
                            guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
                            let root = workspace.rootURL
                            isRunningGitAction = true
                            Task {
                                defer { isRunningGitAction = false }
                                if item.diffKind == .deleted {
                                    workspace.restoreDeletedFile(at: root.appendingPathComponent(item.relativePath))
                                    await gitService.refreshStatus(workspaceRoot: root, sshService: sshService)
                                } else {
                                    await gitService.discardChanges(for: item.relativePath, workspaceRoot: root)
                                    guard workspace.rootURL == root else { return }
                                    let targetURL = root.appendingPathComponent(item.relativePath)
                                    workspace.reloadTabFromDisk(at: targetURL)
                                    if !FileManager.default.fileExists(atPath: targetURL.path) {
                                        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
                                        if let tabIdx = workspace.openTabs.firstIndex(where: { WorkspaceManager.canonicalPath($0.fileURL) == targetCanon }) {
                                            workspace.openTabs[tabIdx].savedContent = workspace.openTabs[tabIdx].content
                                            workspace.openTabs[tabIdx].isRecoveredDraft = false
                                            let tabID = workspace.openTabs[tabIdx].id
                                            workspace.closeTab(tabID)
                                        }
                                    }
                                    workspace.clearDeletedGhostEntry(relativePath: item.relativePath)
                                    workspace.reloadTree()
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10.5))
                                .foregroundColor(statusColor)
                        }
                        .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy)
                    }
                    .padding(.vertical, 3)
                }

                if let diff = selectedGitDiffText {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Diff Preview").font(.system(size: 10, weight: .bold)).foregroundColor(Color(hex: palette.accent))
                            Spacer()
                            Button("Ẩn") { selectedGitDiffText = nil }.font(.system(size: 10))
                        }
                        Text(diff)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                    }
                    .padding(6)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(6)
                }

                Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                // Clone GitHub Repo (Auth handled automatically via GitHubAccountService)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("CLONE TỪ GITHUB")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                        Spacer()
                        Button {
                            onOpenGitHubSheet(1)
                        } label: {
                            Text(preferences.tr("Chọn từ Kho Repo ↗", "Browse Repos ↗"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.purple)
                        }
                        .buttonStyle(.plain)
                    }

                    TextField("owner/repo hoặc link GitHub...", text: $cloneRepoInput)
                        .font(.system(size: 11.5))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(6)
                        .background(Color(hex: palette.editorBackground))
                        .foregroundColor(Color(hex: palette.foreground))
                        .cornerRadius(6)

                    Button {
                        guard !vaultService.isLocked, !isRunningGitAction, !gitService.isBusy else { return }
                        let repoStr = cloneRepoInput
                        isRunningGitAction = true
                        Task {
                            defer { isRunningGitAction = false }
                            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                            if let clonedURL = await gitService.cloneGitHubRepository(repoInput: repoStr, into: docs) {
                                guard !vaultService.isLocked else { return }
                                workspace.switchWorkspaceFolder(to: clonedURL)
                                liveServer.updateRootDirectory(clonedURL)
                                cloneRepoInput = ""
                            }
                        }
                    } label: {
                        Label((isRunningGitAction || gitService.isBusy) ? "Đang tải..." : "Clone & Mở Project", systemImage: "icloud.and.arrow.down")
                            .font(.system(size: 11, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color(hex: palette.currentLineBackground))
                            .foregroundColor(Color(hex: palette.foreground))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .disabled(vaultService.isLocked || isRunningGitAction || gitService.isBusy || cloneRepoInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(10)
        }
        .studioTapToDismissKeyboard()
    }

    // MARK: - 4. Remote SSH, SFTP & Port Tunneling Section (Phase 3)
    @ViewBuilder
    private func remoteSSHSection(palette: IDEColorPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(sshService.statusMessage)
                    .font(.system(size: 11))
                    .foregroundColor(sshService.isConnected ? .green : Color(hex: palette.foreground))
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: palette.currentLineBackground))
                    .cornerRadius(6)

                // Saved Hosts + Add Button
                HStack {
                    Text("DANH SÁCH VPS")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                    Spacer()
                    Button {
                        guard !vaultService.isLocked else { return }
                        draftVPS = VPSHostProfile()
                        draftVPSPassword = ""
                        showAddVPSSheet = true
                    } label: {
                        Label("Thêm VPS", systemImage: "plus.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(hex: palette.accent))
                    }
                    .disabled(vaultService.isLocked)
                }

                ForEach(sshService.savedProfiles) { prof in
                    let active = (sshService.connectedProfile?.id == prof.id)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(prof.label)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color(hex: palette.foreground))
                            Text("\(prof.username)@\(prof.host):\(prof.port)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(Color(hex: palette.gutterForeground))
                        }
                        Spacer()
                        if active {
                            Button("Ngắt") {
                                guard !vaultService.isLocked, !sshService.isConnecting else { return }
                                Task {
                                    await sshService.disconnect()
                                    AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                                }
                            }
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(.red)
                            .disabled(vaultService.isLocked || sshService.isConnecting)
                        } else {
                            Button("Kết nối") {
                                guard !vaultService.isLocked, !sshService.isConnecting else { return }
                                Task { await sshService.connect(to: prof) }
                            }
                            .font(.system(size: 10.5, weight: .bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(hex: palette.accent))
                            .foregroundColor(.white)
                            .cornerRadius(5)
                            .disabled(vaultService.isLocked || sshService.isConnecting)
                        }
                    }
                    .padding(7)
                    .background(Color(hex: palette.editorBackground))
                    .cornerRadius(7)
                    .contextMenu {
                        Button(role: .destructive) {
                            guard !vaultService.isLocked else { return }
                            sshService.deleteProfile(prof)
                        } label: {
                            Label("Xóa VPS này", systemImage: "trash")
                        }
                    }
                }

                if sshService.isConnected {
                    Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                    let isProvisionBusy = isProvisioningVPS || sshService.isInstallingCompiler
                    // 1-Click Auto Provision Toolchain on VPS
                    Button {
                        guard !vaultService.isLocked, sshService.isConnected, !isProvisionBusy else { return }
                        isProvisioningVPS = true
                        Task {
                            defer { isProvisioningVPS = false }
                            let res = await sshService.provisionVPSToolchain()
                            guard !vaultService.isLocked else { return }
                            provisionOutputText = res
                        }
                    } label: {
                        Label(
                            isProvisionBusy ? "Đang cài g++/python3/node trên VPS..." : "1-Click Cài C++/Python/Node cho VPS",
                            systemImage: "wrench.and.screwdriver"
                        )
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.85))
                        .foregroundColor(.black)
                        .cornerRadius(6)
                    }
                    .disabled(vaultService.isLocked || !sshService.isConnected || isProvisionBusy)
                    .opacity((vaultService.isLocked || !sshService.isConnected || isProvisionBusy) ? 0.55 : 1.0)

                    if let prov = provisionOutputText {
                        Text(prov)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(.green)
                            .lineLimit(5)
                    }

                    // SSH Port Forwarding (VPS -> iPhone localhost -> Safari!)
                    let trimmedTunnelPort = tunnelPortString.trimmingCharacters(in: .whitespacesAndNewlines)
                    let validatedTunnelPort: UInt16? = {
                        guard let parsed = Int(trimmedTunnelPort), parsed >= 1024, parsed <= 65535 else {
                            return nil
                        }
                        return UInt16(parsed)
                    }()

                    VStack(alignment: .leading, spacing: 5) {
                        Text("SSH PORT FORWARDING (XEM WEB VPS TRÊN SAFARI)")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(Color(hex: palette.gutterForeground))

                        HStack(spacing: 6) {
                            TextField("Cổng (1024-65535)", text: $tunnelPortString)
                                .keyboardType(.numberPad)
                                .focused($isTunnelPortFocused)
                                .font(.system(size: 12, design: .monospaced))
                                .padding(6)
                                .background(Color(hex: palette.editorBackground))
                                .foregroundColor(Color(hex: palette.foreground))
                                .cornerRadius(6)
                                .studioKeyboardDismissToolbar(
                                    isVietnamese: preferences.appLanguage == .vietnamese,
                                    isVisible: isTunnelPortFocused
                                )

                            Button("Forward") {
                                guard !vaultService.isLocked, sshService.isConnected else { return }
                                if let p = validatedTunnelPort {
                                    sshService.startLocalPortForward(localPort: p, remotePort: p)
                                } else {
                                    sshService.statusMessage = preferences.tr(
                                        "Cổng cục bộ phải từ 1024 đến 65535.",
                                        "Local port must be between 1024 and 65535."
                                    )
                                }
                            }
                            .font(.system(size: 11, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.cyan.opacity(0.85))
                            .foregroundColor(.black)
                            .cornerRadius(6)
                            .disabled(vaultService.isLocked || !sshService.isConnected || validatedTunnelPort == nil)
                            .opacity((vaultService.isLocked || !sshService.isConnected || validatedTunnelPort == nil) ? 0.55 : 1.0)
                        }

                        if !trimmedTunnelPort.isEmpty && validatedTunnelPort == nil {
                            Text(preferences.tr("Cổng cục bộ hợp lệ: 1024 – 65535", "Valid local port: 1024 – 65535"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundColor(.orange)
                        }

                        ForEach(sshService.activeTunnels) { t in
                            HStack {
                                Text("localhost:\(t.localPort) ⇄ VPS:\(t.remotePort)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(palette.isDark ? .cyan : .blue)
                                Spacer()
                                Button("Safari") {
                                    guard sshService.isConnected, !BiometricVaultService.shared.isLocked else { return }
                                    if preferences.keepServerInBackground {
                                        AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(true)
                                    }
                                    if let u = URL(string: "http://localhost:\(t.localPort)") {
                                        UIApplication.shared.open(u)
                                    }
                                }
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.green)
                                .disabled(!sshService.isConnected || vaultService.isLocked)

                                Button {
                                    guard !vaultService.isLocked else { return }
                                    sshService.stopLocalPortForward(localPort: t.localPort)
                                    if sshService.activeTunnels.isEmpty || !sshService.isConnected {
                                        AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                                    }
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundColor(.red)
                                }
                                .disabled(vaultService.isLocked)
                            }
                        }
                    }

                    Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                    IDEActionButton(prominence: .secondary, tint: .green, compact: true) {
                        guard !vaultService.isLocked, sshService.isConnected, !sshService.isMountingRemoteProject else { return }
                        Task {
                            if await sshService.mountRemoteProjectDirectory(
                                remotePath: sshService.currentRemoteDirectory,
                                into: workspace
                            ) != nil {
                                guard !vaultService.isLocked else { return }
                                onCloseDrawer()
                            }
                        }
                    } label: {
                        Image(systemName: "folder.fill")
                        Text(sshService.isMountingRemoteProject
                             ? preferences.tr("Đang gắn dự án từ VPS...", "Mounting VPS project...")
                             : preferences.tr("Mở Thư Mục VPS Này Làm Dự Án (0 Upload)", "Open This VPS Folder as Project (0 Upload)"))
                    }
                    .disabled(vaultService.isLocked || !sshService.isConnected || sshService.isMountingRemoteProject)

                    // Live SFTP File Browser
                    let isSFTPDisabled = vaultService.isLocked || !sshService.isConnected || isRunningSFTPAction
                    HStack {
                        Button {
                            guard !isSFTPDisabled else { return }
                            isRunningSFTPAction = true
                            Task {
                                defer { isRunningSFTPAction = false }
                                await sshService.navigateUpRemoteDirectory()
                            }
                        } label: {
                            Image(systemName: "arrow.up.doc").font(.system(size: 12)).foregroundColor(Color(hex: palette.accent))
                        }
                        .disabled(isSFTPDisabled)
                        Text(sshService.currentRemoteDirectory)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(Color(hex: palette.foreground))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            guard !isSFTPDisabled else { return }
                            remoteNewName = ""
                            showNewRemoteFileAlert = true
                        } label: {
                            Image(systemName: "doc.badge.plus").font(.system(size: 12)).foregroundColor(Color(hex: palette.foreground))
                        }
                        .disabled(isSFTPDisabled)
                        Button {
                            guard !isSFTPDisabled else { return }
                            remoteNewName = ""
                            showNewRemoteFolderAlert = true
                        } label: {
                            Image(systemName: "folder.badge.plus").font(.system(size: 12)).foregroundColor(Color(hex: palette.foreground))
                        }
                        .disabled(isSFTPDisabled)
                        Button {
                            guard !isSFTPDisabled else { return }
                            isRunningSFTPAction = true
                            Task {
                                defer { isRunningSFTPAction = false }
                                await sshService.refreshRemoteDirectory()
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 11.5)).foregroundColor(Color(hex: palette.gutterForeground))
                        }
                        .disabled(isSFTPDisabled)
                    }

                    ForEach(sshService.remoteEntries) { entry in
                        Button {
                            guard !isSFTPDisabled else { return }
                            isRunningSFTPAction = true
                            if entry.isDirectory {
                                Task {
                                    defer { isRunningSFTPAction = false }
                                    await sshService.refreshRemoteDirectory(at: entry.fullPath)
                                }
                            } else {
                                Task {
                                    defer { isRunningSFTPAction = false }
                                    if let localMirror = await sshService.downloadRemoteFileToLocalCache(remotePath: entry.fullPath) {
                                        guard !vaultService.isLocked else { return }
                                        workspace.openFile(at: localMirror)
                                        onCloseDrawer()
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if entry.isDirectory {
                                    Image(systemName: "folder")
                                        .symbolRenderingMode(.hierarchical)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundColor(Color(hex: palette.accent))
                                } else {
                                    FileLanguageIconView(language: CodeLanguage.detect(from: URL(fileURLWithPath: entry.name)), size: 12)
                                }
                                Text(entry.name)
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(hex: palette.foreground))
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                        .disabled(isSFTPDisabled)
                        .contextMenu {
                            Button(role: .destructive) {
                                guard !vaultService.isLocked, sshService.isConnected, !isRunningSFTPAction else { return }
                                isRunningSFTPAction = true
                                Task {
                                    defer { isRunningSFTPAction = false }
                                    await sshService.deleteRemoteItem(entry)
                                }
                            } label: {
                                Label("Xóa trên VPS", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
        .studioTapToDismissKeyboard()
    }

    // MARK: - 5. Open VSX Extensions & Snippets Section (Phase 4)
    @ViewBuilder
    private func extensionsMarketplaceSection(palette: IDEColorPalette) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                TextField("Tìm trên Open VSX (vd: dracula, catppuccin, snippets)...", text: $openVSXQuery)
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: palette.foreground))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit {
                        guard !vaultService.isLocked else { return }
                        Task { await extStore.searchOpenVSX(query: openVSXQuery) }
                    }
                Button {
                    guard !vaultService.isLocked else { return }
                    Task { await extStore.searchOpenVSX(query: openVSXQuery) }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Color(hex: palette.accent))
                }
            }
            .padding(7)
            .background(Color(hex: palette.editorBackground))
            .cornerRadius(7)
            .padding(.horizontal, 10)
            .padding(.top, 8)

            Text(extStore.storeMessage)
                .font(.system(size: 10.5))
                .foregroundColor(Color(hex: palette.gutterForeground))
                .padding(.horizontal, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    // Quick Snippets Bar
                    Text("CHÈN NHANH CODE SNIPPETS / EMMET")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(extStore.snippets.prefix(16)) { snip in
                                Button {
                                    onInsertSnippet(snip.body)
                                    onCloseDrawer()
                                } label: {
                                    Text(snip.prefix)
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color(hex: palette.currentLineBackground))
                                        .foregroundColor(Color(hex: palette.accent))
                                        .cornerRadius(5)
                                }
                            }
                        }
                    }

                    Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

                    Text("CHỢ EXTENSION OPEN VSX (.VSIX)")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(Color(hex: palette.gutterForeground))

                    if extStore.isSearching {
                        HStack {
                            ProgressView().scaleEffect(0.8)
                            Text("Đang tìm trên open-vsx.org...").font(.system(size: 11)).foregroundColor(.secondary)
                        }
                    }

                    ForEach(extStore.searchResults) { ext in
                        let isInstalled = extStore.installedExtensionIDs.contains(ext.id)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(ext.displayName)
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(Color(hex: palette.foreground))
                                        .lineLimit(1)
                                    Text("\(ext.namespace) • v\(ext.version)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(Color(hex: palette.gutterForeground))
                                }
                                Spacer()
                                Button {
                                    guard !vaultService.isLocked else { return }
                                    Task { await extStore.installVSIXExtension(ext, into: preferences) }
                                } label: {
                                    if extStore.installingID == ext.id {
                                        ProgressView().scaleEffect(0.7)
                                    } else {
                                        Text(isInstalled ? "Đã cài" : "Cài .vsix")
                                            .font(.system(size: 10.5, weight: .bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(isInstalled ? Color.green.opacity(0.25) : Color(hex: palette.accent))
                                            .foregroundColor(isInstalled ? .green : .white)
                                            .cornerRadius(5)
                                    }
                                }
                                .disabled(vaultService.isLocked || extStore.installingID != nil)
                            }
                            if !ext.description.isEmpty {
                                Text(ext.description)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(Color(hex: palette.gutterForeground))
                                    .lineLimit(2)
                            }
                        }
                        .padding(8)
                        .background(Color(hex: palette.editorBackground))
                        .cornerRadius(8)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder
    private func vpsEditorSheet() -> some View {
        CompatibleNavigationContainer {
            Form {
                Section("Thông tin Máy Chủ VPS (SSH & SFTP)") {
                    TextField("Tên gợi nhớ (vd: Ubuntu VPS)", text: $draftVPS.label)
                    TextField("IP hoặc Domain (vd: 103.x.x.x)", text: $draftVPS.host)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Port SSH", value: $draftVPS.port, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                    TextField("Username (vd: root, ubuntu)", text: $draftVPS.username)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Thư mục mặc định (vd: . hoặc /root)", text: $draftVPS.initialRemotePath)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }

                Section("Phương thức Xác Thực (Lưu trong iOS Keychain)") {
                    Picker("Loại xác thực", selection: $draftVPS.authKind) {
                        ForEach(VPSHostProfile.AuthKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }

                    if draftVPS.authKind == .password {
                        SecureField("Mật khẩu SSH", text: $draftVPSPassword)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Public Key Ed25519 của thiết bị (Dán vào ~/.ssh/authorized_keys trên VPS):")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                            Text(cachedSSHPublicKey.isEmpty ? "Đang tải Public Key Ed25519..." : cachedSSHPublicKey)
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(3)
                            Button {
                                if cachedSSHPublicKey.isEmpty {
                                    cachedSSHPublicKey = KeychainVault.generateOrLoadDeviceEd25519Key().publicKeyAuthorizedLine
                                }
                                UIPasteboard.general.string = cachedSSHPublicKey
                            } label: {
                                Label("Copy SSH Public Key", systemImage: "doc.on.doc")
                            }
                        }
                        .onAppear {
                            if cachedSSHPublicKey.isEmpty {
                                cachedSSHPublicKey = KeychainVault.generateOrLoadDeviceEd25519Key().publicKeyAuthorizedLine
                            }
                        }
                    }
                }
            }
            .studioTapToDismissKeyboard()
            .studioKeyboardDismissToolbar(isVietnamese: preferences.appLanguage == .vietnamese)
            .navigationTitle("Thêm Kết Nối VPS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { showAddVPSSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu & Kết nối") {
                        guard !vaultService.isLocked, !sshService.isConnecting else { return }
                        let saved = draftVPS
                        let pwd = draftVPSPassword
                        sshService.saveOrUpdateProfile(saved, password: pwd)
                        showAddVPSSheet = false
                        Task { await sshService.connect(to: saved, passwordOverride: pwd.isEmpty ? nil : pwd) }
                    }
                    .disabled(vaultService.isLocked || sshService.isConnecting)
                }
            }
        }
    }
}

private struct FileNodeRow: View {
    let node: FileNode
    let depth: Int
    @ObservedObject var workspace: WorkspaceManager
    let activeURL: URL?
    let palette: IDEColorPalette
    let onSelectFile: (URL) -> Void
    let onExtractZip: (URL) -> Void
    let onNewFileInDir: (URL) -> Void
    let onNewFolderInDir: (URL) -> Void
    let onRename: (URL) -> Void
    let onDelete: (URL) -> Void
    let onRestoreDeleted: (URL) -> Void
    let onDismissDeleted: (URL) -> Void

    @State private var isExpanded: Bool = true

    private var itemDiffStatus: WorkspaceFileDiffStatus {
        if node.isDirectory {
            return workspace.folderDiffStatus(for: node)
        }
        return workspace.diffStatus(for: node.url, isDeletedGhost: node.isDeletedGhost)
    }

    private var itemTitleColor: Color {
        if let hex = itemDiffStatus.colorHex(isDark: palette.isDark) {
            return Color(hex: hex)
        }
        return Color(hex: palette.foreground)
    }

    var body: some View {
        let isSelected = activeURL.map {
            WorkspaceManager.canonicalPath($0) == WorkspaceManager.canonicalPath(node.url)
        } ?? false
        VStack(alignment: .leading, spacing: 1) {
            Button {
                if node.isDirectory {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                } else if node.isDeletedGhost {
                    onRestoreDeleted(node.url)
                } else {
                    onSelectFile(node.url)
                }
            } label: {
                HStack(spacing: 6) {
                    if node.isDirectory {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(Color(hex: palette.gutterForeground))
                            .frame(width: 12)
                        Image(systemName: "folder")
                            .symbolRenderingMode(.hierarchical)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(Color(hex: palette.accent))
                    } else {
                        Spacer().frame(width: 12)
                        FileLanguageIconView(language: node.language, fileName: node.name, size: 12.5)
                            .opacity(node.isDeletedGhost ? 0.55 : 1.0)
                    }

                    Text(node.name)
                        .font(.system(size: 12.5, weight: isSelected ? .bold : .regular))
                        .foregroundColor(itemTitleColor)
                        .strikethrough(itemDiffStatus.isStrikethrough, color: itemTitleColor)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if node.isDirectory {
                        if let hex = itemDiffStatus.colorHex(isDark: palette.isDark) {
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 6, height: 6)
                                .padding(.trailing, 2)
                        }
                    } else {
                        if node.isDeletedGhost {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(itemTitleColor)
                        }

                        if let badge = itemDiffStatus.badgeText {
                            Text(badge)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(itemTitleColor)
                                .frame(minWidth: 12, alignment: .trailing)
                        }
                    }
                }
                .padding(.leading, CGFloat(depth * 13))
                .padding(.vertical, 5)
                .padding(.horizontal, 5)
                .background(isSelected ? Color(hex: palette.currentLineBackground) : Color.clear)
                .cornerRadius(6)
            }
            .contextMenu {
                if node.isDeletedGhost {
                    Button { onRestoreDeleted(node.url) } label: {
                        Label("Khôi phục File vừa xóa", systemImage: "arrow.uturn.backward")
                    }
                    Button { onDismissDeleted(node.url) } label: {
                        Label("Ẩn khỏi danh sách xóa", systemImage: "eye.slash")
                    }
                } else {
                    if node.isDirectory {
                        Button { onNewFileInDir(node.url) } label: { Label("Tạo File trong này", systemImage: "doc.badge.plus") }
                        Button { onNewFolderInDir(node.url) } label: { Label("Tạo Thư mục con", systemImage: "folder.badge.plus") }
                    } else if node.url.pathExtension.lowercased() == "zip" {
                        Button { onExtractZip(node.url) } label: { Label("Giải nén .zip tại đây", systemImage: "archivebox.fill") }
                    }
                    Button { onRename(node.url) } label: { Label("Đổi tên", systemImage: "pencil") }
                    Button(role: .destructive) { onDelete(node.url) } label: { Label("Xóa", systemImage: "trash") }
                }
            }

            if node.isDirectory, isExpanded, let children = node.children {
                ForEach(children) { child in
                    FileNodeRow(
                        node: child,
                        depth: depth + 1,
                        workspace: workspace,
                        activeURL: activeURL,
                        palette: palette,
                        onSelectFile: onSelectFile,
                        onExtractZip: onExtractZip,
                        onNewFileInDir: onNewFileInDir,
                        onNewFolderInDir: onNewFolderInDir,
                        onRename: onRename,
                        onDelete: onDelete,
                        onRestoreDeleted: onRestoreDeleted,
                        onDismissDeleted: onDismissDeleted
                    )
                }
            }
        }
    }
}
