import SwiftUI
import UIKit

public struct LeftExplorerDrawer: View {
    @Environment(\.appInteractions) var appInteractions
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

    @ObservedObject var githubAuth = GitHubAccountService.shared
    @ObservedObject var vaultService = BiometricVaultService.shared

    @State private var activeActivity: SidebarActivityTab = .explorer
    @State var pendingHostRemoval: VPSHostProfile?
    @State private var extractionJob:ArchiveWork?
    @State var showProjectFiles = false
    @State var showNewFileAlert: Bool = false
    @State var showNewFolderAlert: Bool = false
    @State var showNewProjectAlert: Bool = false
    @State var newItemName: String = ""
    @State var newProjectName: String = ""
    @State var targetParentDir: URL?
    @State var renameTargetURL: URL?
    @State var showRenameAlert: Bool = false
    @State var renameText: String = ""
    @State private var exportedZipURL: URL? = nil
    @State private var isExportingZip: Bool = false

    // Search & Replace UI state
    @State var showSearchReplaceInput: Bool = false
    @State var workspaceReplaceText: String = ""
    @State var searchCaseSensitive: Bool = false

    // Git UI state
    @State var commitMessageInput: String = ""
    @State var cloneRepoInput: String = ""
    @State var selectedGitDiffText: String? = nil
    @State var confirmNativeGit = false
    @State var selectedGitPaths: Set<String> = []
    @State var remoteBranches: [String] = []
    @State var isLoadingBranches: Bool = false
    @State var isRunningGitAction: Bool = false
    @State var showCreateBranchAlert: Bool = false
    @State var newBranchNameInput: String = ""

    // SSH UI state
    @State var showAddVPSSheet: Bool = false
    @State var draftVPS = VPSHostProfile()
    @State var draftVPSPassword: String = ""
    @State var showNewRemoteFileAlert: Bool = false
    @State var showNewRemoteFolderAlert: Bool = false
    @State var remoteNewName: String = ""
    @State var tunnelPortString: String = "3000"
    @State var isProvisioningVPS: Bool = false
    @State var isRunningSFTPAction: Bool = false
    @State var provisionOutputText: String? = nil
    @State var cachedSSHPublicKey: String = ""

    // Extensions UI state
    @State var openVSXQuery: String = "theme"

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
        appInteractions.documents().presentResourcePicker(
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
                        workspace.switchWorkspaceFolder(to: first.url, hasSecurityScope: first.hasSecurityScope,
                                                        canOpen: { !vaultService.isLocked }) {
                            liveServer.updateRootDirectory(workspace.rootURL)
                        }
                    }
                case .zip:
                    if let first = resources.first {
                        for extra in resources.dropFirst() where extra.hasSecurityScope {
                            extra.url.stopAccessingSecurityScopedResource()
                        }
                        guard first.url.pathExtension.lowercased() == "zip" else {
                            workspace.openExternalSingleFiles(from: [first])
                            return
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
                                    "Extracted & opened project: {0}", values: ["\(importedDir.lastPathComponent)"])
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

    func extractZipAsync(at url: URL) {
        guard !vaultService.isLocked, !workspace.isApplyingAgentCheckpoint else { return }
        guard extractionJob == nil, let path = workspace.lexicalRelativePathIfUnderRoot(url),
              (try? ProjectFileCatalog.resolve(path,root:workspace.rootURL)) != nil else { return }
        let root = workspace.rootURL
        let job = ArchiveWork()
        extractionJob = job
        Task {
            defer { extractionJob = nil }
            if let extractedDir = await timelineService.extractZipInPlaceAsync(from:url,work:job) {
                guard !vaultService.isLocked, workspace.rootURL == root else { return }
                workspace.reloadTree()
                guard await workspace.waitForTree(), !vaultService.isLocked, workspace.rootURL == root else { return }
                let extractedPrefix = WorkspaceManager.canonicalPath(extractedDir) + "/"
                let skippedBinaryExts: Set<String> = [
                    "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib",
                    "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "mp3", "mp4", "sqlite", "db"
                ]
                let candidate = workspace.flattenFiles(in:workspace.fileTree).first { fileURL in
                    !skippedBinaryExts.contains(fileURL.pathExtension.lowercased())
                        && fileURL.path.hasPrefix(extractedDir.path + "/")
                }
                if let firstFile = candidate, WorkspaceManager.canonicalPath(firstFile).hasPrefix(extractedPrefix),
                   let size = try? firstFile.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 1_048_576 {
                    workspace.openFile(at: firstFile)
                }
                workspace.statusBannerMessage = preferences.tr(
                    "Đã giải nén \(url.lastPathComponent) -> \(extractedDir.lastPathComponent)/",
                    "Extracted {0} -> {1}/", values: ["\(url.lastPathComponent)", "\(extractedDir.lastPathComponent)"])
                liveServer.notifyFileChanged()
            } else if !job.snapshot.cancelled && !timelineService.archiveStatusMessage.isEmpty {
                workspace.statusBannerMessage = timelineService.archiveStatusMessage
            }
        }
    }

    func triggerOpenSingleFile() {
        onCloseDrawer()
        if let onRequestOpenSingleFile {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                onRequestOpenSingleFile()
            }
        } else {
            presentLocalPicker(.singleFile)
        }
    }

    func triggerOpenFolder() {
        onCloseDrawer()
        if let onRequestOpenFolder {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                onRequestOpenFolder()
            }
        } else {
            presentLocalPicker(.folder)
        }
    }

    func triggerImportZip() {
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
    func starterTemplatesSubmenu() -> some View {
        Menu {
            Button {
                _ = workspace.scaffoldStarterTemplate(kind: .modernWebLanding)
                liveServer.updateRootDirectory(workspace.rootURL)
            } label: {
                Label(L10n.tr("Web trực tiếp HTML/CSS/JS", "Web HTML/CSS/JS Live"), systemImage: "globe")
            }
            Button {
                _ = workspace.scaffoldStarterTemplate(kind: .cppCompetitive)
                liveServer.updateRootDirectory(workspace.rootURL)
            } label: {
                Label(L10n.tr("Thi đấu C++20", "C++20 Competitive"), systemImage: "terminal")
            }
            Button {
                _ = workspace.scaffoldStarterTemplate(kind: .pythonAutomation)
                liveServer.updateRootDirectory(workspace.rootURL)
            } label: {
                Label(L10n.tr("Tự động hóa Python 3.12", "Python 3.12 Automation"), systemImage: "terminal")
            }
            Button {
                _ = workspace.scaffoldStarterTemplate(kind: .markdownDocs)
                liveServer.updateRootDirectory(workspace.rootURL)
            } label: {
                Label(L10n.tr("Tài liệu Markdown + Mermaid", "Markdown + Mermaid Docs"), systemImage: "doc.richtext")
            }
        } label: {
            Label(preferences.tr("Tạo từ Mẫu (Starter Templates)", "Starter Templates"), systemImage: "rectangle.stack.badge.plus")
        }
    }

    public var body: some View {
        let palette = preferences.activePalette

        HStack(spacing: 0) {
            // VS Code Slim Activity Bar (42pt)
            ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 6) {
                Button {
                    onOpenSettings()
                } label: {
                    IDECodeMarkVector(size: 26, showTileBackground: false)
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
                                    .font(.system(size: 18, weight: activeActivity == tab ? .semibold : .regular))
                                    .foregroundColor(activeActivity == tab ? Color(hex: palette.foreground) : Color(hex: palette.gutterForeground))
                                    .frame(width: 48, height: 44)

                                if tab == .ssh && sshService.isConnected {
                                    Circle().fill(Color.green).frame(width: 7, height: 7).offset(x: -5, y: 3)
                                } else if tab == .git && workspace.totalDecoratedFilesCount > 0 {
                                    Circle().fill(Color(hex: palette.accent)).frame(width: 7, height: 7).offset(x: -5, y: 3)
                                }
                            }
                        }
                    }
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(activeActivity == tab ? .isSelected : [])
                }

                Spacer()

                Button {
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .symbolRenderingMode(.hierarchical)
                        .font(.system(size: 16))
                        .foregroundColor(Color(hex: palette.gutterForeground))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(L10n.tr("Cài đặt", "Settings"))
                .padding(.bottom, 10)
            }
            }
            .frame(width: 52)
            .background(Color(hex: palette.headerBackground))

            Divider().overlay(palette.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.10))

            // Main Sidebar Content Area
            VStack(spacing: 0) {
                HStack {
                    Text(activeActivity.title)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundColor(Color(hex: palette.foreground))
                    Spacer()
                    Button {
                        onCloseDrawer()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15))
                            .foregroundColor(Color(hex: palette.foreground))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(L10n.tr("Đóng", "Close"))
                }
                .padding(.leading, 12)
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

                CloudAccountRow()
                    .foregroundColor(Color(hex: palette.gutterForeground))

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
                            let root = workspace.rootURL
                            let displayName = workspace.workspaceDisplayName
                            isExportingZip = true
                            Task {
                                defer { isExportingZip = false }
                                guard await workspace.saveAllTabsAsync(allowed: { !vaultService.isLocked }),
                                      workspace.rootURL == root else { return }
                                let zipURL = await timelineService.exportProjectZipAsync(
                                    workspaceRoot: root,
                                    preferredArchiveName: displayName
                                )
                                guard !vaultService.isLocked, workspace.rootURL == root else { return }
                                exportedZipURL = zipURL
                                if let zipURL {
                                    workspace.statusBannerMessage = preferences.tr(
                                        "Đã đóng gói \(zipURL.lastPathComponent) — bấm Chia sẻ bên dưới.",
                                        "Exported {0} — tap Share below.", values: ["\(zipURL.lastPathComponent)"])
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
            confirmTitle: preferences.tr(L10n.tr("Tạo", "Create"), "Create"),
            cancelTitle: preferences.tr("Hủy", "Cancel")
        ) {
            let name = newItemName
            let directory = targetParentDir
            newItemName = ""
            targetParentDir = nil
            workspace.afterBaseline {
                guard !vaultService.isLocked else { return }
                if workspace.createFile(named: name, in: directory) != nil { onCloseDrawer() }
            }
        }
        .compatibleTextInputAlert(
            preferences.tr("Tạo Thư Mục Mới", "New Folder"),
            isPresented: $showNewFolderAlert,
            text: $newItemName,
            placeholder: preferences.tr("Tên thư mục", "Folder name"),
            confirmTitle: preferences.tr(L10n.tr("Tạo", "Create"), "Create"),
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
                let name = renameText
                workspace.afterBaseline {
                    guard !vaultService.isLocked else { return }
                    workspace.renameItem(at: url, to: name)
                }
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
            placeholder: L10n.tr("Ví dụ: server.cpp, app.py", "Example: server.cpp, app.py"),
            confirmTitle: L10n.tr("Tạo & Mở", "Create and open"),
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
            placeholder: L10n.tr("Tên thư mục trên VPS", "Folder name on VPS"),
            confirmTitle: L10n.tr("Tạo", "Create"),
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
            confirmTitle: preferences.tr(L10n.tr("Tạo & Mở", "Create and open"), "Create & Open"),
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
        .disabled(extractionJob != nil)
        .overlay {
            if let job = extractionJob { ArchiveProgressPanel(job:job,preferences:preferences) }
        }
        .onChange(of:workspace.projectEpoch) { _ in extractionJob?.cancel() }
        .onChange(of:vaultService.isLocked) { if $0 { extractionJob?.cancel() } }
        .onDisappear { extractionJob?.cancel() }
        .fullScreenCover(isPresented: $showProjectFiles) {
            ProjectFileWindows(workspace: workspace, preferences: preferences, vault: vaultService,
                             timeline: timelineService, ssh: sshService, root: workspace.rootURL,
                             epoch: workspace.projectEpoch, openEditor: onCloseDrawer, pickFolder: triggerOpenFolder)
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
                && !appInteractions.isLocked()
                && preferences.keepServerInBackground
                && !tunnels.isEmpty
            appInteractions.keepTunnelAlive(enable)
        }
        .onChange(of: sshService.isConnected) { connected in
            if !connected || appInteractions.isLocked() {
                appInteractions.keepTunnelAlive(false)
            }
        }
        .onChange(of: preferences.keepServerInBackground) { keepAlive in
            let enable = keepAlive
                && sshService.isConnected
                && !appInteractions.isLocked()
                && !sshService.activeTunnels.isEmpty
            appInteractions.keepTunnelAlive(enable)
        }
        .onChange(of: vaultService.isLocked) { locked in
            if locked {
                appInteractions.keepTunnelAlive(false)
                showAddVPSSheet = false
            }
        }
        .onChange(of: workspace.rootURL) { _ in
            selectedGitPaths.removeAll()
            selectedGitDiffText = nil
            exportedZipURL = nil
        }
    }
}
