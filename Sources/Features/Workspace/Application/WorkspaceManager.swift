import CryptoKit
import Darwin
import Foundation
import SwiftUI

@MainActor
public final class WorkspaceManager: ObservableObject {
    @Published public internal(set) var rootURL: URL
    @Published public internal(set) var workspaceDisplayName: String = "Workspace"
    @Published public internal(set) var availableWorkspaces: [URL] = []
    @Published public var statusBannerMessage: String? = nil
    @Published public var isApplyingAgentCheckpoint = false
    var deferredAgentMutations: [() -> Void] = []
    @Published public var saveErrorMessage: String? = nil
    @Published public var lastFolderOpenError: String? = nil
    @Published public var lastFolderOpenSucceeded: Bool = false
    @Published public internal(set) var fileTree: [FileNode] = []
    @Published public var openTabs: [OpenTab] = [] { didSet { scheduleEditorSession() } }
    @Published public var activeTabID: URL? { didSet { scheduleEditorSession() } }
    @Published var syncReviews: [EditorSyncReview] = [] { didSet { scheduleEditorSession() } }
    @Published var editorRecoveryMessage: String?
    @Published var syncReviewError: String?
    var continuityReady = false
    var continuityPaused = false
    var continuityTask: Task<Void, Never>?
    var continuityLastQueued = Date.distantPast
    var resourceCache: [URL: EditorResource] = [:]
    var applyingReviewedSync = false
    var incomingSyncOrigin: String?
    var validateIncomingPCReview: ((EditorSyncReview) async throws -> Void)?
    let continuityStore = EditorContinuityStore(directory:
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("3012EditorSessions", isDirectory: true))
    @Published public internal(set) var recentlyClosedTabs: [ClosedTabRecord] = []
    @Published public var searchQuery: String = ""
    @Published public var searchResults: [(url: URL, line: Int, preview: String)] = []
    @Published public internal(set) var fileStatuses: [String: WorkspaceFileDiffStatus] = [:]

    public var canReopenClosedTab: Bool { !recentlyClosedTabs.isEmpty }

    nonisolated public static let maxEditableFileBytes: Int = 2 * 1024 * 1024

    nonisolated static func lstatFileType(atPath path: String) -> UInt32? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return UInt32(st.st_mode) & UInt32(S_IFMT)
    }

    nonisolated static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        lstatFileType(atPath: path) == UInt32(S_IFLNK)
    }

    nonisolated public static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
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

    static let ignoredStatusNames: Set<String> = [".git", ".3012", ".DS_Store", "__MACOSX", ".3012meta", ".ExternalMirror", ".theos", "node_modules", ".build", "DerivedData", "__pycache__"]
    func tracksStatus(for path: String) -> Bool {
        !path.split(separator: "/").contains { Self.ignoredStatusNames.contains(String($0)) }
    }
    var baselineSnapshots: [String: String] = [:]
    var pendingAutoSaves: [URL: Task<Void, Never>] = [:]
    var deletedGhostContents: [String: String] = [:]
    var externalMirroredFolderURL: URL? = nil
    var externalMirrorHasSecurityScope: Bool = false
    var directScopedRootURL: URL? = nil
    var directRootHasSecurityScope: Bool = false
    var externalSingleFileURLs: [String: (url: URL, hasScope: Bool)] = [:]
    var continuityExternalReconnect = false
    @Published var fileProviderLinks: [FileProviderLink] = [] { didSet { scheduleEditorSession() } }
    @Published var fileProviderPreview: FileProviderPreview?
    @Published var fileProviderBusy = false
    @Published var fileProviderMessage: String?

    func releaseExternalSingleFileScopes() {
        for entry in externalSingleFileURLs.values where entry.hasScope {
            entry.url.stopAccessingSecurityScopedResource()
        }
        externalSingleFileURLs.removeAll()
    }

    func releaseActiveFolderSecurityScopes() {
        if let prevMirror = externalMirroredFolderURL, externalMirrorHasSecurityScope {
            prevMirror.stopAccessingSecurityScopedResource()
        }
        externalMirroredFolderURL = nil
        externalMirrorHasSecurityScope = false

        if let prevDirect = directScopedRootURL, directRootHasSecurityScope {
            prevDirect.stopAccessingSecurityScopedResource()
        }
        directScopedRootURL = nil
        directRootHasSecurityScope = false
    }

    public var onFileSavedOrChanged: (() -> Void)?
    public var onAnyTabSavedWithURL: ((URL, String) -> Void)?
    public var onWorkspaceMutation: ((WorkspaceMutationEvent) -> Void)?
    public var suppressOutboundSyncEvents: Bool = false

    public var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    public var activeTab: OpenTab? {
        guard let activeTabID else { return nil }
        return openTabs.first(where: { $0.id == activeTabID })
    }

    public var totalDecoratedFilesCount: Int {
        fileStatuses.values.filter { $0 != .unchanged }.count
    }

    public init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let defaultWorkspace = docs.appendingPathComponent("Workspace", isDirectory: true)
        self.rootURL = defaultWorkspace
        self.workspaceDisplayName = defaultWorkspace.lastPathComponent
        bootstrapDefaultWorkspaceIfNeeded(at: defaultWorkspace)
        if !restoreLastEditorSession() {
            loadOrInitializeBaseline(at: defaultWorkspace)
            reloadTree()
            openPreferredEntryFile()
        }
        refreshAvailableWorkspaces()
        continuityReady = true
        scheduleEditorSession()
    }

    public func refreshAvailableWorkspaces() {
        let fm = FileManager.default
        let docs = documentsDirectory
        let defaultWorkspace = docs.appendingPathComponent("Workspace", isDirectory: true)
        if !fm.fileExists(atPath: defaultWorkspace.path) {
            try? fm.createDirectory(at: defaultWorkspace, withIntermediateDirectories: true)
        }
        let items = (try? fm.contentsOfDirectory(
            at: docs,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var folders: [URL] = []
        for url in items {
            let name = url.lastPathComponent
            if name == "_ExternalFolders" || name == "Inbox" || name == "_RemoteVPS" { continue }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                folders.append(url)
            }
        }
        folders.sort { a, b in
            if a.lastPathComponent == "Workspace" { return true }
            if b.lastPathComponent == "Workspace" { return false }
            return a.lastPathComponent.localizedCaseInsensitiveCompare(b.lastPathComponent) == .orderedAscending
        }
        availableWorkspaces = folders
    }

    public func createNewProjectWorkspace(named rawName: String) {
        let clean = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        let forbidden: Set<String> = ["", ".", "..", "_ExternalFolders", "Inbox", "_RemoteVPS"]
        let folderName = forbidden.contains(clean) ? "Project_\(Int(Date().timeIntervalSince1970) % 10000)" : clean
        let target = documentsDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let readme = target.appendingPathComponent("README.md")
        if !FileManager.default.fileExists(atPath: readme.path) {
            try? "# \(folderName)\n\nCreated in 3012 Mobile IDE.\n".write(to: readme, atomically: true, encoding: .utf8)
        }
        switchWorkspaceFolder(to: target)
    }

    func openPreferredEntryFile() {
        let flat = flattenFiles(in: fileTree)
        let preferredNames = ["index.html", "main.cpp", "main.c", "main.py", "app.py", "index.js", "main.js", "Tweak.xm", "Tweak.x", "Main.swift", "Package.swift", "README.md"]
        for name in preferredNames {
            if let match = flat.first(where: { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }) {
                openFile(at: match)
                return
            }
        }
        let nonArchiveFiles = flat.filter { !isArchiveOrBinaryExtension($0.pathExtension.lowercased()) }
        if let first = nonArchiveFiles.first ?? flat.first {
            openFile(at: first)
        }
    }

    func isArchiveOrBinaryExtension(_ ext: String) -> Bool {
        [
            "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
            "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
            "mp3", "mp4", "mov", "sqlite", "db",
            "p12", "pfx", "cer", "crt", "der", "p8", "key", "mobileprovision", "provisionprofile",
            "keystore", "jks", "exe", "dll", "wasm", "bin", "class", "pyc", "dmg", "pkg"
        ].contains(ext)
    }

    func persistTabContentIfTextFile(_ tab: OpenTab, emitSync: Bool = true) -> Bool {
        guard !tab.isReadOnlyLargeFile else { return true }
        let ext = tab.fileURL.pathExtension.lowercased()
        guard !isArchiveOrBinaryExtension(ext) else { return !tab.isDirty }
        do {
            if tab.requiresDiskReview { throw EditorContinuityFailure.stale }
            if tab.isRecoveredDraft {
                try TextFileTransaction.validate(at: tab.fileURL, expected: tab.recoveryDiskBaseline, buffer: nil, savedBuffer: nil)
            }
            try TextFileTransaction.write(tab.content, to: tab.fileURL)
            try syncFileChangeBackToExternalMirror(localFileURL: tab.fileURL, content: tab.content)
        } catch {
            if tab.isRecoveredDraft, !tab.requiresDiskReview {
                stageRecoveryReview(tab)
                if let index = openTabs.firstIndex(where: { $0.id == tab.id }) { openTabs[index].requiresDiskReview = true }
            }
            reportSaveError(error, at: tab.fileURL)
            return false
        }
        if emitSync && !suppressOutboundSyncEvents,
           let rel = relativePathIfInsideRoot(tab.fileURL) {
            onWorkspaceMutation?(.upsertFile(relativePath: rel, content: tab.content))
        }
        return true
    }

    func reportSaveError(_ error: Error, at url: URL) {
        let message = L10n.tr("Không thể lưu", "Could not save") + " \(url.lastPathComponent): \(error.localizedDescription)"
        if saveErrorMessage != message { saveErrorMessage = message }
        statusBannerMessage = message
    }

    private func bootstrapDefaultWorkspaceIfNeeded(at root: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: root.path) {
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        }
        let existing = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        guard existing.isEmpty else { return }

        let html = """
        <!DOCTYPE html>
        <html lang="vi">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>3012 Live Server</title>
          <link rel="stylesheet" href="style.css" />
        </head>
        <body>
          <div class="container">
            <span class="badge">LIVE SERVER :5500</span>
            <h1>3012 Mobile IDE</h1>
            <p>Sửa code trong <b>3012</b> và mở <code>localhost:5500</code> trên <b>Safari</b> để xem tự động Hot-Reload!</p>
            <button id="counterBtn">Bấm thử: 0</button>
          </div>
          <script src="app.js"></script>
        </body>
        </html>
        """

        let css = """
        * { box-sizing: border-box; }
        body {
          margin: 0;
          font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
          background: radial-gradient(circle at top, #1e293b, #0f172a);
          color: #f8fafc;
          min-height: 100vh;
          display: flex;
          align-items: center;
          justify-content: center;
          padding: 20px;
        }
        .container {
          background: rgba(30, 41, 59, 0.85);
          border: 1px solid rgba(148, 163, 184, 0.25);
          border-radius: 20px;
          padding: 28px;
          max-width: 440px;
          text-align: center;
          box-shadow: 0 20px 50px rgba(0, 0, 0, 0.4);
        }
        .badge {
          background: #3b82f6;
          color: white;
          font-size: 11px;
          font-weight: 700;
          padding: 4px 10px;
          border-radius: 999px;
          letter-spacing: 0.08em;
        }
        button {
          margin-top: 16px;
          background: #10b981;
          color: #052e16;
          border: none;
          padding: 12px 22px;
          border-radius: 12px;
          font-size: 15px;
          font-weight: 700;
          cursor: pointer;
        }
        """

        let js = """
        let count = 0;
        const btn = document.getElementById("counterBtn");
        if (btn) {
          btn.addEventListener("click", () => {
            count++;
            btn.textContent = `Bấm thử: ${count}`;
            console.log("Counter updated:", count);
          });
        }
        """

        let cpp = """
        #include <iostream>
        #include <vector>
        #include <algorithm>

        int main() {
            std::vector<int> nums = {42, 7, 19, 88, 3};
            std::sort(nums.begin(), nums.end());
            std::cout << "3012 Zero-Config C++20 Sorted: ";
            for (int n : nums) std::cout << n << " ";
            std::cout << "\\n";
            return 0;
        }
        """

        let py = """
        def fib(n: int):
            a, b = 0, 1
            res = []
            for _ in range(n):
                res.append(a)
                a, b = b, a + b
            return res

        print("3012 Zero-Config Python:", fib(10))
        """

        let swiftSample = CodeLanguage.swift.starterTemplate
        let readmeSample = """
        # 3012 Mobile IDE Workspace

        Chào mừng bạn đến với **3012** — AI-Native Mobile IDE trên iOS.

        ## Kiến trúc thực thi nhanh
        ```mermaid
        flowchart LR
            Editor["3012 Code Editor"] --> Live["Live Server :5500"]
            Editor --> Runner["Zero-Config Runner / SSH VPS"]
            Editor --> Agent["Coding Agent + Diff Review"]
        ```

        - Bấm biểu tượng **Preview** trên thanh công cụ khi mở file `.md` để xem trực tiếp tài liệu và sơ đồ Mermaid.
        """

        try? html.write(to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try? css.write(to: root.appendingPathComponent("style.css"), atomically: true, encoding: .utf8)
        try? js.write(to: root.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
        try? cpp.write(to: root.appendingPathComponent("main.cpp"), atomically: true, encoding: .utf8)
        try? py.write(to: root.appendingPathComponent("script.py"), atomically: true, encoding: .utf8)
        try? swiftSample.write(to: root.appendingPathComponent("Main.swift"), atomically: true, encoding: .utf8)
        try? readmeSample.write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    }

    public func reloadTree() {
        fileTree = buildNodes(at: rootURL)
        recomputeAllFileStatuses()
    }

    func buildNodes(at directory: URL) -> [FileNode] {
        var remainingBudget = 2500
        return buildNodes(at: directory, depth: 0, remainingBudget: &remainingBudget)
    }

    func buildNodes(at directory: URL, depth: Int, remainingBudget: inout Int) -> [FileNode] {
        guard depth <= 10, remainingBudget > 0 else { return [] }
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        )) ?? []

        let ignoredNames: Set<String> = [
            ".git", ".DS_Store", "__MACOSX", ".3012meta", ".ExternalMirror",
            ".3012baseline.json", ".3012deleted.json",
            "node_modules", ".theos", ".build", "DerivedData", "__pycache__",
            ".venv", "venv", "target", "Pods", ".next", ".nuxt", ".cache", ".gradle"
        ]

        var dirs: [FileNode] = []
        var files: [FileNode] = []
        var existingNamesLower = Set<String>()

        for url in items {
            if remainingBudget <= 0 { break }
            let name = url.lastPathComponent
            if ignoredNames.contains(name) { continue }
            remainingBudget -= 1
            existingNamesLower.insert(name.lowercased())
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isDir = vals?.isDirectory ?? false
            let isSym = (vals?.isSymbolicLink ?? false) || Self.isSymbolicLinkViaLstat(url.path)
            if isSym { continue }
            if isDir {
                let children = depth < 10 ? buildNodes(at: url, depth: depth + 1, remainingBudget: &remainingBudget) : []
                dirs.append(FileNode(url: url, isDirectory: true, children: children))
            } else {
                files.append(FileNode(url: url, isDirectory: false, isDeletedGhost: false, children: nil))
            }
        }

        // Inject recently deleted / baseline-deleted files belonging to this exact folder so they show in Red ("D")
        let dirCanonicalPath = canonicalPath(directory)
        let allDeletedRelPaths = Set(deletedGhostContents.keys).union(
            baselineSnapshots.keys.filter { rel in
                !fm.fileExists(atPath: rootURL.appendingPathComponent(rel).path)
            }
        )
        for rel in allDeletedRelPaths {
            let deletedURL = rootURL.appendingPathComponent(rel)
            let parentPath = canonicalPath(deletedURL.deletingLastPathComponent())
            if parentPath == dirCanonicalPath && !existingNamesLower.contains(deletedURL.lastPathComponent.lowercased()) {
                files.append(FileNode(url: deletedURL, isDirectory: false, isDeletedGhost: true, children: nil))
            }
        }

        dirs.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        files.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return dirs + files
    }
}
