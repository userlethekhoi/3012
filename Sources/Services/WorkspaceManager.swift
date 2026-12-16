import CryptoKit
import Darwin
import Foundation
import SwiftUI

public enum WorkspaceMutationEvent: Equatable {
    case upsertFile(relativePath: String, content: String)
    case deleteItem(relativePath: String, isDirectory: Bool)
    case renameItem(oldRelativePath: String, newRelativePath: String, isDirectory: Bool)
    case createDirectory(relativePath: String)
}

public enum ProjectStarterKind: String, CaseIterable, Identifiable {
    case modernWebLanding
    case cppCompetitive
    case pythonAutomation
    case markdownDocs

    public var id: String { rawValue }

    public var folderPrefix: String {
        switch self {
        case .modernWebLanding: return "WebStarter"
        case .cppCompetitive: return "CPPSolution"
        case .pythonAutomation: return "PyBotScript"
        case .markdownDocs: return "DocsMermaid"
        }
    }
}

public struct ClosedTabRecord: Equatable {
    public let fileURL: URL
    public let content: String
    public let languageOverride: CodeLanguage?
    public let isPinned: Bool
    public let selectedRangeLocation: Int
    public let isReadOnlyLargeFile: Bool

    public init(
        fileURL: URL,
        content: String,
        languageOverride: CodeLanguage? = nil,
        isPinned: Bool = false,
        selectedRangeLocation: Int = 0,
        isReadOnlyLargeFile: Bool = false
    ) {
        self.fileURL = fileURL
        self.content = content
        self.languageOverride = languageOverride
        self.isPinned = isPinned
        self.selectedRangeLocation = selectedRangeLocation
        self.isReadOnlyLargeFile = isReadOnlyLargeFile
    }
}

@MainActor
public final class WorkspaceManager: ObservableObject {
    @Published public private(set) var rootURL: URL
    @Published public private(set) var workspaceDisplayName: String = "Workspace"
    @Published public private(set) var availableWorkspaces: [URL] = []
    @Published public var statusBannerMessage: String? = nil
    @Published public var isApplyingAgentCheckpoint = false
    private var deferredAgentMutations: [() -> Void] = []
    @Published public var saveErrorMessage: String? = nil
    @Published public var lastFolderOpenError: String? = nil
    @Published public var lastFolderOpenSucceeded: Bool = false
    @Published public private(set) var fileTree: [FileNode] = []
    @Published public var openTabs: [OpenTab] = [] { didSet { scheduleEditorSession() } }
    @Published public var activeTabID: URL? { didSet { scheduleEditorSession() } }
    @Published private(set) var syncReviews: [EditorSyncReview] = [] { didSet { scheduleEditorSession() } }
    @Published var editorRecoveryMessage: String?
    @Published var syncReviewError: String?
    private var continuityReady = false
    private var continuityPaused = false
    private var continuityTask: Task<Void, Never>?
    private var continuityLastQueued = Date.distantPast
    private var resourceCache: [URL: EditorResource] = [:]
    private var applyingReviewedSync = false
    var incomingSyncOrigin: String?
    var validateIncomingPCReview: ((EditorSyncReview) async throws -> Void)?
    private let continuityStore = EditorContinuityStore(directory:
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("3012EditorSessions", isDirectory: true))
    @Published public private(set) var recentlyClosedTabs: [ClosedTabRecord] = []
    @Published public var searchQuery: String = ""
    @Published public var searchResults: [(url: URL, line: Int, preview: String)] = []
    @Published public private(set) var fileStatuses: [String: WorkspaceFileDiffStatus] = [:]

    public var canReopenClosedTab: Bool { !recentlyClosedTabs.isEmpty }

    nonisolated public static let maxEditableFileBytes: Int = 2 * 1024 * 1024

    nonisolated private static func lstatFileType(atPath path: String) -> UInt32? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return UInt32(st.st_mode) & UInt32(S_IFMT)
    }

    nonisolated private static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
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

    private static let ignoredStatusNames: Set<String> = [".git", ".3012", ".DS_Store", "__MACOSX", ".3012meta", ".ExternalMirror", ".theos", "node_modules", ".build", "DerivedData", "__pycache__"]
    private func tracksStatus(for path: String) -> Bool {
        !path.split(separator: "/").contains { Self.ignoredStatusNames.contains(String($0)) }
    }
    private var baselineSnapshots: [String: String] = [:]
    private var pendingAutoSaves: [URL: Task<Void, Never>] = [:]
    private var deletedGhostContents: [String: String] = [:]
    private var externalMirroredFolderURL: URL? = nil
    private var externalMirrorHasSecurityScope: Bool = false
    private var directScopedRootURL: URL? = nil
    private var directRootHasSecurityScope: Bool = false
    private var externalSingleFileURLs: [String: (url: URL, hasScope: Bool)] = [:]
    private var continuityExternalReconnect = false
    @Published private(set) var fileProviderLinks: [FileProviderLink] = [] { didSet { scheduleEditorSession() } }
    @Published private(set) var fileProviderPreview: FileProviderPreview?
    @Published private(set) var fileProviderBusy = false
    @Published var fileProviderMessage: String?

    private func releaseExternalSingleFileScopes() {
        for entry in externalSingleFileURLs.values where entry.hasScope {
            entry.url.stopAccessingSecurityScopedResource()
        }
        externalSingleFileURLs.removeAll()
    }

    private func releaseActiveFolderSecurityScopes() {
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

    private func openPreferredEntryFile() {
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

    private func isArchiveOrBinaryExtension(_ ext: String) -> Bool {
        [
            "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
            "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
            "mp3", "mp4", "mov", "sqlite", "db",
            "p12", "pfx", "cer", "crt", "der", "p8", "key", "mobileprovision", "provisionprofile",
            "keystore", "jks", "exe", "dll", "wasm", "bin", "class", "pyc", "dmg", "pkg"
        ].contains(ext)
    }

    private func persistTabContentIfTextFile(_ tab: OpenTab, emitSync: Bool = true) -> Bool {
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

    private func reportSaveError(_ error: Error, at url: URL) {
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

    private func buildNodes(at directory: URL) -> [FileNode] {
        var remainingBudget = 2500
        return buildNodes(at: directory, depth: 0, remainingBudget: &remainingBudget)
    }

    private func buildNodes(at directory: URL, depth: Int, remainingBudget: inout Int) -> [FileNode] {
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

    public func flattenFiles(in nodes: [FileNode]) -> [URL] {
        var result: [URL] = []
        for node in nodes {
            if node.isDeletedGhost { continue }
            if node.isDirectory, let children = node.children {
                result.append(contentsOf: flattenFiles(in: children))
            } else {
                result.append(node.url)
            }
        }
        return result
    }

    nonisolated public static func canonicalPath(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
            path = String(path.dropFirst("/private".count))
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private func canonicalPath(_ url: URL) -> String {
        Self.canonicalPath(url)
    }

    private func normalizedLexicalPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") {
            path = String(path.dropFirst("/private".count))
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private func lexicalRelativePathIfUnderRoot(_ url: URL) -> String? {
        let lex = normalizedLexicalPath(url)
        for base in [normalizedLexicalPath(rootURL), canonicalPath(rootURL)] {
            let prefix = base == "/" ? "/" : (base + "/")
            if lex.hasPrefix(prefix) {
                let rel = String(lex.dropFirst(prefix.count))
                return rel.isEmpty ? nil : rel
            }
        }
        return nil
    }

    public func relativePathIfInsideRoot(_ url: URL) -> String? {
        let rootCanonical = canonicalPath(rootURL)
        let targetCanonical = canonicalPath(url)
        let rootPrefix = rootCanonical.hasSuffix("/") ? rootCanonical : (rootCanonical + "/")
        if targetCanonical.hasPrefix(rootPrefix) {
            let rel = String(targetCanonical.dropFirst(rootPrefix.count))
            return rel.isEmpty ? nil : rel
        }
        return nil
    }

    public func relativePath(for url: URL) -> String {
        relativePathIfInsideRoot(url) ?? url.lastPathComponent
    }

    public func workspaceSummaryTree() -> String {
        let urls = flattenFiles(in: fileTree)
        if urls.isEmpty { return "(Empty workspace)" }
        let limit = 300
        var lines = urls.prefix(limit).map { "- \(relativePath(for: $0))" }
        if urls.count > limit {
            lines.append("- ... (+\(urls.count - limit) more files)")
        }
        return lines.joined(separator: "\n")
    }

    public func openFile(at url: URL) {
        guard !Self.isSymbolicLinkViaLstat(url.path) else { return }
        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : (rootCanon + "/")
        if let lexRel = lexicalRelativePathIfUnderRoot(url) {
            guard !Self.hasSymlinkInRelativeChain(lexRel, under: rootURL) else { return }
            let targetCanon = canonicalPath(url)
            guard targetCanon.hasPrefix(rootPrefix) else { return }
            let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
            guard !Self.hasSymlinkInRelativeChain(resolvedRel, under: rootURL) else { return }
        } else if let insideRel = relativePathIfInsideRoot(url) {
            guard !Self.hasSymlinkInRelativeChain(insideRel, under: rootURL) else { return }
        }
        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            var zipStat = Darwin.stat()
            guard Darwin.lstat(url.path, &zipStat) == 0 else { return }
            let zipType = UInt32(zipStat.st_mode) & UInt32(S_IFMT)
            if zipType == UInt32(S_IFREG) {
                extractZipAtURL(url)
                return
            }
            if zipType != UInt32(S_IFDIR) {
                return
            }
        }
        var entryStat = Darwin.stat()
        guard Darwin.lstat(url.path, &entryStat) == 0 else {
            statusBannerMessage = L10n.tr(
                "Không thể mở \(url.lastPathComponent): tệp không tồn tại hoặc không truy cập được.",
                "Could not open \(url.lastPathComponent): file missing or inaccessible."
            )
            return
        }
        let entryType = UInt32(entryStat.st_mode) & UInt32(S_IFMT)
        if entryType == UInt32(S_IFDIR) {
            switchWorkspaceFolder(to: url)
            return
        }
        guard entryType == UInt32(S_IFREG) else {
            statusBannerMessage = L10n.tr(
                "Không thể mở \(url.lastPathComponent): chỉ hỗ trợ tệp thông thường.",
                "Cannot open \(url.lastPathComponent): only regular files are supported."
            )
            return
        }
        let urlCanon = Self.canonicalPath(url)
        if let existing = openTabs.first(where: { Self.canonicalPath($0.fileURL) == urlCanon }) {
            activeTabID = existing.id
            return
        }
        let maxEditableBytes = Self.maxEditableFileBytes
        let largePreviewBytes = 256 * 1024
        let fileSize = entryStat.st_size > 0 ? Int(min(entryStat.st_size, Int64(Int.max))) : 0
        let text: String
        var isReadOnlyLarge = false
        if isArchiveOrBinaryExtension(ext) {
            text = "// [Binary / Archive File: \(url.lastPathComponent)]\n// Không thể hiển thị trực tiếp dưới dạng văn bản."
        } else if entryStat.st_size > Int64(maxEditableBytes) {
            isReadOnlyLarge = true
            text = readLargeFilePreview(from: url, byteLimit: largePreviewBytes, totalBytes: fileSize)
            statusBannerMessage = L10n.tr(
                "Đã mở \(url.lastPathComponent) ở chế độ chỉ đọc (file lớn > 2 MiB)",
                "Opened \(url.lastPathComponent) in read-only preview (> 2 MiB)"
            )
        } else if let loadedText = readTextWithEncodingFallback(from: url) {
            text = loadedText
        } else {
            var retryStat = Darwin.stat()
            if Darwin.lstat(url.path, &retryStat) == 0,
               (UInt32(retryStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
               retryStat.st_size > Int64(maxEditableBytes) {
                isReadOnlyLarge = true
                let retrySize = Int(min(retryStat.st_size, Int64(Int.max)))
                text = readLargeFilePreview(from: url, byteLimit: largePreviewBytes, totalBytes: retrySize)
                statusBannerMessage = L10n.tr(
                    "Đã mở \(url.lastPathComponent) ở chế độ chỉ đọc (file lớn > 2 MiB)",
                    "Opened \(url.lastPathComponent) in read-only preview (> 2 MiB)"
                )
            } else {
                statusBannerMessage = L10n.tr(
                    "Không thể đọc nội dung \(url.lastPathComponent).",
                    "Could not read \(url.lastPathComponent)."
                )
                return
            }
        }
        recentlyClosedTabs.removeAll { Self.canonicalPath($0.fileURL) == urlCanon }
        var tab = OpenTab(fileURL: url, content: text)
        tab.isReadOnlyLargeFile = isReadOnlyLarge
        let insertIdx = openTabs.firstIndex(where: { !$0.isPinned }) ?? openTabs.count
        openTabs.insert(tab, at: insertIdx)
        activeTabID = tab.id
    }

    private func readLargeFilePreview(from url: URL, byteLimit: Int, totalBytes: Int) -> String {
        let mb = String(format: "%.2f", Double(totalBytes) / (1024.0 * 1024.0))
        let header = "// [Read-Only Preview: \(url.lastPathComponent) — \(mb) MiB]\n"
            + "// " + L10n.tr(
                "File lớn hơn 2 MiB nên mở chỉ đọc (hiển thị \(byteLimit / 1024) KiB đầu) để bảo vệ RAM.",
                "File exceeds 2 MiB and opened in read-only preview (first \(byteLimit / 1024) KiB) to protect memory."
            ) + "\n\n"
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return header + "// (Could not open file)"
        }
        defer { _ = Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            return header + "// (Could not open file)"
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = (try? handle.read(upToCount: byteLimit)) ?? Data()
        let decoded = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        return header + decoded
    }

    nonisolated private static let maxExternalImportFileBytes = 8 * 1024 * 1024

    nonisolated private static func readBoundedExternalFileData(
        at url: URL,
        maxBytes: Int = WorkspaceManager.maxExternalImportFileBytes
    ) -> (data: Data?, exceededLimit: Bool) {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return (nil, false) }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            return (nil, false)
        }
        if st.st_size > Int64(maxBytes) {
            return (nil, true)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? (handle.read(upToCount: maxBytes + 1) ?? Data()) else {
            return (nil, false)
        }
        if data.count > maxBytes {
            return (nil, true)
        }
        return (data, false)
    }

    private func readTextWithEncodingFallback(
        from url: URL,
        maxBytes: Int = WorkspaceManager.maxEditableFileBytes
    ) -> String? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes) else {
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? (handle.read(upToCount: maxBytes + 1) ?? Data()),
              data.count <= maxBytes else {
            return nil
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return latin1
        }
        return nil
    }

    public func updateActiveContent(_ newText: String, selectedRange: NSRange? = nil, autoSave: Bool = true) {
        guard !isApplyingAgentCheckpoint else { return }
        guard let activeTabID,
              let idx = openTabs.firstIndex(where: { $0.id == activeTabID }),
              !openTabs[idx].isReadOnlyLargeFile else { return }
        openTabs[idx].content = newText
        if let selectedRange {
            openTabs[idx].selectedRangeLocation = selectedRange.location
            openTabs[idx].selectedRangeLength = selectedRange.length
        }
        pendingAutoSaves[activeTabID]?.cancel()
        pendingAutoSaves[activeTabID] = nil
        if autoSave {
            pendingAutoSaves[activeTabID] = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
                guard let self else { return }
                self.pendingAutoSaves[activeTabID] = nil
                self.saveTab(activeTabID)
            }
        }
        updateSingleFileStatus(for: openTabs[idx].fileURL, liveContent: newText)
    }

    public func updateSelectionOnly(_ range: NSRange) {
        guard let activeTabID,
              let idx = openTabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        if openTabs[idx].selectedRangeLocation == range.location && openTabs[idx].selectedRangeLength == range.length {
            return
        }
        openTabs[idx].selectedRangeLocation = range.location
        openTabs[idx].selectedRangeLength = range.length
    }

    public func setLanguageOverrideForActiveTab(_ overrideLanguage: CodeLanguage?) {
        guard let activeTabID,
              let idx = openTabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        openTabs[idx].languageOverride = overrideLanguage
    }

    public func selectedSnippetInActiveTab() -> String? {
        guard let tab = activeTab,
              !tab.isReadOnlyLargeFile,
              tab.selectedRangeLength > 0 else { return nil }
        let rel = relativePath(for: tab.fileURL)
        let canon = canonicalPath(tab.fileURL)
        guard !AgentContextSecretGuard.isSensitivePath(rel),
              !AgentContextSecretGuard.isSensitivePath(canon) else { return nil }
        let ns = tab.content as NSString
        let safeLoc = max(0, min(tab.selectedRangeLocation, ns.length))
        let safeLen = max(0, min(tab.selectedRangeLength, ns.length - safeLoc))
        guard safeLen > 0 else { return nil }
        return ns.substring(with: NSRange(location: safeLoc, length: safeLen))
    }

    public func cancelPendingAutoSaves() {
        for task in pendingAutoSaves.values { task.cancel() }
        pendingAutoSaves.removeAll()
    }

    @discardableResult
    public func saveTab(_ id: URL) -> Bool {
        guard !isApplyingAgentCheckpoint else { return false }
        pendingAutoSaves[id]?.cancel()
        pendingAutoSaves[id] = nil
        guard let idx = openTabs.firstIndex(where: { $0.id == id }) else { return true }
        guard persistTabContentIfTextFile(openTabs[idx]) else { return false }
        openTabs[idx].savedContent = openTabs[idx].content
        openTabs[idx].isRecoveredDraft = false
        openTabs[idx].requiresDiskReview = false
        if relativePathIfInsideRoot(openTabs[idx].fileURL) != nil {
            updateSingleFileStatus(for: openTabs[idx].fileURL, liveContent: openTabs[idx].content)
        }
        onFileSavedOrChanged?()
        onAnyTabSavedWithURL?(openTabs[idx].fileURL, openTabs[idx].content)
        return true
    }

    @discardableResult
    public func saveActiveTab() -> Bool {
        guard let activeTabID else { return true }
        return saveTab(activeTabID)
    }

    @discardableResult
    public func saveAllTabs() -> Bool {
        guard !isApplyingAgentCheckpoint else { return false }
        cancelPendingAutoSaves()
        var didSaveAny = false
        var allSaved = true
        for idx in openTabs.indices {
            guard openTabs[idx].isDirty else { continue }
            guard persistTabContentIfTextFile(openTabs[idx]) else {
                allSaved = false
                continue
            }
            openTabs[idx].savedContent = openTabs[idx].content
            openTabs[idx].isRecoveredDraft = false
            openTabs[idx].requiresDiskReview = false
            updateSingleFileStatus(for: openTabs[idx].fileURL, liveContent: openTabs[idx].content)
            onAnyTabSavedWithURL?(openTabs[idx].fileURL, openTabs[idx].content)
            didSaveAny = true
        }
        if didSaveAny { onFileSavedOrChanged?() }
        return allSaved
    }

    private func recordClosedTab(_ tab: OpenTab) {
        let tabCanon = Self.canonicalPath(tab.fileURL)
        recentlyClosedTabs.removeAll { Self.canonicalPath($0.fileURL) == tabCanon }
        recentlyClosedTabs.insert(
            ClosedTabRecord(
                fileURL: tab.fileURL,
                content: tab.isReadOnlyLargeFile ? "" : tab.content,
                languageOverride: tab.languageOverride,
                isPinned: tab.isPinned,
                selectedRangeLocation: tab.selectedRangeLocation,
                isReadOnlyLargeFile: tab.isReadOnlyLargeFile
            ),
            at: 0
        )
        if recentlyClosedTabs.count > 25 {
            recentlyClosedTabs.removeLast(recentlyClosedTabs.count - 25)
        }
    }

    public func togglePinTab(_ tabID: URL) {
        guard let idx = openTabs.firstIndex(where: { $0.id == tabID }) else { return }
        openTabs[idx].isPinned.toggle()
        let pinned = openTabs.filter { $0.isPinned }
        let unpinned = openTabs.filter { !$0.isPinned }
        openTabs = pinned + unpinned
    }

    public func closeTab(_ tabID: URL) {
        guard let idx = openTabs.firstIndex(where: { $0.id == tabID }) else { return }
        let closing = openTabs[idx]
        if closing.isDirty {
            guard saveTab(tabID) else { return }
        }
        recordClosedTab(closing)
        openTabs.remove(at: idx)
        if activeTabID == tabID {
            if openTabs.indices.contains(idx) {
                activeTabID = openTabs[idx].id
            } else {
                activeTabID = openTabs.first?.id
            }
        }
    }

    public func closeOtherTabs(keeping tabID: URL) {
        guard saveAllTabs() else { return }
        let toClose = openTabs.filter { $0.id != tabID && !$0.isPinned }
        for tab in toClose {
            recordClosedTab(tab)
        }
        openTabs.removeAll { $0.id != tabID && !$0.isPinned }
        if !openTabs.contains(where: { $0.id == activeTabID }) {
            activeTabID = openTabs.first(where: { $0.id == tabID })?.id ?? openTabs.first?.id
        }
    }

    public func closeAllTabs() {
        guard saveAllTabs() else { return }
        let hasUnpinned = openTabs.contains { !$0.isPinned }
        let toClose = hasUnpinned ? openTabs.filter { !$0.isPinned } : openTabs
        for tab in toClose {
            recordClosedTab(tab)
        }
        if hasUnpinned {
            openTabs.removeAll { !$0.isPinned }
            if let current = activeTabID, !openTabs.contains(where: { $0.id == current }) {
                activeTabID = openTabs.first?.id
            }
        } else {
            openTabs.removeAll()
            activeTabID = nil
        }
    }

    public func reopenLastClosedTab() {
        guard !recentlyClosedTabs.isEmpty else { return }
        let record = recentlyClosedTabs.removeFirst()
        let fm = FileManager.default
        if !fm.fileExists(atPath: record.fileURL.path) {
            guard !record.isReadOnlyLargeFile,
                  !isArchiveOrBinaryExtension(record.fileURL.pathExtension.lowercased()) else {
                return
            }
            let parent = record.fileURL.deletingLastPathComponent()
            try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
            try? record.content.write(to: record.fileURL, atomically: true, encoding: .utf8)
            try? syncFileChangeBackToExternalMirror(localFileURL: record.fileURL, content: record.content)
            reloadTree()
        }
        openFile(at: record.fileURL)
        let targetCanon = Self.canonicalPath(record.fileURL)
        if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
            openTabs[idx].languageOverride = record.languageOverride
            let maxLen = (openTabs[idx].content as NSString).length
            openTabs[idx].selectedRangeLocation = max(0, min(record.selectedRangeLocation, maxLen))
            if record.isPinned && !openTabs[idx].isPinned {
                togglePinTab(openTabs[idx].id)
            }
            if let finalTab = openTabs.first(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
                activeTabID = finalTab.id
            }
        }
    }

    public func moveTabToFront(_ tabID: URL) {
        let targetCanon = Self.canonicalPath(tabID)
        guard let idx = openTabs.firstIndex(where: { $0.id == tabID || Self.canonicalPath($0.fileURL) == targetCanon }) else {
            return
        }
        let tab = openTabs.remove(at: idx)
        if tab.isPinned {
            openTabs.insert(tab, at: 0)
        } else {
            let insertIdx = openTabs.firstIndex(where: { !$0.isPinned }) ?? openTabs.count
            openTabs.insert(tab, at: insertIdx)
        }
        activeTabID = tab.id
    }

    private func sanitizedSafeRelativePath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty, !trimmed.contains("\\") else { return nil }
        let parts = trimmed.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
        return parts.joined(separator: "/")
    }

    @discardableResult
    public func createFile(named rawName: String, in directory: URL? = nil, initialContent: String? = nil) -> URL? {
        guard let safeName = sanitizedSafeRelativePath(rawName) else { return nil }
        let parent = directory ?? rootURL
        let rootCanonical = canonicalPath(rootURL)
        let rootPrefix = rootCanonical == "/" ? "/" : (rootCanonical + "/")
        let parentCanonical = canonicalPath(parent)
        guard parentCanonical == rootCanonical || parentCanonical.hasPrefix(rootPrefix) else {
            return nil
        }
        guard !Self.isSymbolicLinkViaLstat(parent.path) else { return nil }
        if parentCanonical.hasPrefix(rootPrefix) {
            let parentRel = String(parentCanonical.dropFirst(rootPrefix.count))
            guard !Self.hasSymlinkInRelativeChain(parentRel, under: rootURL) else { return nil }
        }
        if let parentLexRel = lexicalRelativePathIfUnderRoot(parent),
           Self.hasSymlinkInRelativeChain(parentLexRel, under: rootURL) {
            return nil
        }

        let target = parent.appendingPathComponent(safeName)
        guard !Self.isSymbolicLinkViaLstat(target.path),
              !Self.hasSymlinkInRelativeChain(safeName, under: parent) else {
            return nil
        }
        let targetCanonical = canonicalPath(target)
        guard targetCanonical.hasPrefix(rootPrefix) else {
            return nil
        }
        let targetRel = String(targetCanonical.dropFirst(rootPrefix.count))
        guard !Self.hasSymlinkInRelativeChain(targetRel, under: rootURL) else {
            return nil
        }
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !Self.isSymbolicLinkViaLstat(target.path),
              canonicalPath(target).hasPrefix(rootPrefix) else {
            return nil
        }
        var targetIsDir: ObjCBool = false
        if initialContent == nil,
           FileManager.default.fileExists(atPath: target.path, isDirectory: &targetIsDir) {
            if !targetIsDir.boolValue {
                reloadTree()
                openFile(at: target)
                return target
            }
            return nil
        }
        let rel = relativePath(for: target)
        deletedGhostContents.removeValue(forKey: rel)
        saveDeletedGhostsMeta()
        let lang = CodeLanguage.detect(from: target)
        let body = initialContent ?? lang.starterTemplate
        do {
            try body.write(to: target, atomically: true, encoding: .utf8)
            try? syncFileChangeBackToExternalMirror(localFileURL: target, content: body)
            reloadTree()
            openFile(at: target)
            onFileSavedOrChanged?()
            if !suppressOutboundSyncEvents, let insideRel = relativePathIfInsideRoot(target) {
                onWorkspaceMutation?(.upsertFile(relativePath: insideRel, content: body))
            }
            return target
        } catch {
            return nil
        }
    }

    @discardableResult
    public func applyAgentFileEdit(relativePath: String, newContent: String,
                                   expectedContent: String? = nil, checkForConflicts: Bool = false) -> Bool {
        guard !isApplyingAgentCheckpoint else { return false }
        guard let cleaned = sanitizedSafeRelativePath(relativePath) else { return false }
        guard !AgentContextSecretGuard.isSensitivePath(cleaned) else { return false }
        guard !Self.hasSymlinkInRelativeChain(cleaned, under: rootURL) else { return false }
        let targetURL = rootURL.appendingPathComponent(cleaned)
        guard !isArchiveOrBinaryExtension(targetURL.pathExtension.lowercased()) else { return false }
        guard newContent.utf8.count <= Self.maxEditableFileBytes else { return false }
        var st = Darwin.stat()
        if Darwin.lstat(targetURL.path, &st) == 0 {
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            guard fileType == UInt32(S_IFREG),
                  st.st_size <= Int64(Self.maxEditableFileBytes) else {
                return false
            }
        }
        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else { return false }
        let canonicalRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !AgentContextSecretGuard.isSensitivePath(canonicalRel),
              !AgentContextSecretGuard.isSensitivePath(targetCanon) else { return false }
        let tab = openTabs.first { Self.canonicalPath($0.fileURL) == targetCanon }
        if let tab, tab.isReadOnlyLargeFile || tab.requiresDiskReview {
            return false
        }
        do {
            if checkForConflicts {
                try TextFileTransaction.validate(at: targetURL, expected: expectedContent,
                                                 buffer: tab?.content, savedBuffer: tab?.savedContent)
            }
            if let existing = tab?.content ?? readTextWithEncodingFallback(from: targetURL), existing != newContent {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: existing, label: "AI Agent")
            }
            try syncFileChangeBackToExternalMirror(localFileURL: targetURL, content: newContent)
            try TextFileTransaction.write(newContent, to: targetURL)
        } catch {
            reportSaveError(error, at: targetURL)
            return false
        }
        if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
            pendingAutoSaves[openTabs[idx].id]?.cancel()
            pendingAutoSaves[openTabs[idx].id] = nil
            openTabs[idx].content = newContent
            openTabs[idx].savedContent = newContent
            activeTabID = openTabs[idx].id
        } else {
            openFile(at: targetURL)
        }
        reloadTree()
        onFileSavedOrChanged?()
        if !suppressOutboundSyncEvents {
            onWorkspaceMutation?(.upsertFile(relativePath: cleaned, content: newContent))
        }
        return true
    }

    /// Explicit user-action save for the workspace root `.env` file (Visual `.env` Editor).
    /// Bypasses AI-agent `AgentContextSecretGuard` while enforcing regular-file non-symlink,
    /// canonical workspace containment, and 512 KiB size limits.
    @discardableResult
    public func saveUserDotEnvFile(newContent: String) -> Bool {
        guard !isApplyingAgentCheckpoint else { return false }
        let maxDotEnvBytes = 512 * 1024
        guard newContent.utf8.count <= maxDotEnvBytes else { return false }

        let target = rootURL.appendingPathComponent(".env")
        var st = Darwin.stat()
        if Darwin.lstat(target.path, &st) == 0 {
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            guard fileType == UInt32(S_IFREG),
                  st.st_size <= Int64(maxDotEnvBytes) else {
                return false
            }
        }

        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = canonicalPath(target)
        guard targetCanon == rootPrefix + ".env",
              targetCanon.hasPrefix(rootPrefix) else {
            return false
        }

        do {
            try TextFileTransaction.write(newContent, to: target)
            try? syncFileChangeBackToExternalMirror(localFileURL: target, content: newContent)
        } catch {
            reportSaveError(error, at: target)
            return false
        }

        deletedGhostContents.removeValue(forKey: ".env")
        saveDeletedGhostsMeta()

        if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
            pendingAutoSaves[openTabs[idx].id]?.cancel()
            pendingAutoSaves[openTabs[idx].id] = nil
            let diskContent = readTextWithEncodingFallback(from: target) ?? newContent
            openTabs[idx].content = diskContent
            openTabs[idx].savedContent = diskContent
            openTabs[idx].isReadOnlyLargeFile = false
            openTabs[idx].isRecoveredDraft = false
            openTabs[idx].requiresDiskReview = false
            openTabs[idx].selectedRangeLocation = min(openTabs[idx].selectedRangeLocation, (diskContent as NSString).length)
            openTabs[idx].selectedRangeLength = 0
        }

        reloadTree()
        onFileSavedOrChanged?()
        return true
    }

    public func applyProposedAgentEdit(_ edit: AgentProposedEdit, reverting: Bool = false) -> Bool {
        if let origin = edit.workspacePath, origin != canonicalPath(rootURL) {
            reportSaveError(TextFileTransaction.Failure.conflict, at: rootURL.appendingPathComponent(edit.relativePath))
            return false
        }
        if !reverting || edit.existedBeforeEdit {
            return applyAgentFileEdit(relativePath: edit.relativePath,
                                      newContent: reverting ? (edit.previousContent ?? "") : edit.newContent,
                                      expectedContent: reverting ? edit.newContent : edit.previousContent,
                                      checkForConflicts: true)
        }
        guard let rel = sanitizedSafeRelativePath(edit.relativePath) else { return false }
        let target = rootURL.appendingPathComponent(rel)
        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : (rootCanon + "/")
        let targetCanon = canonicalPath(target)
        guard targetCanon.hasPrefix(rootPrefix) else { return false }
        let tab = openTabs.first { Self.canonicalPath($0.fileURL) == targetCanon }
        do {
            try TextFileTransaction.validate(at: target, expected: edit.newContent,
                                             buffer: tab?.content, savedBuffer: tab?.savedContent)
        } catch {
            reportSaveError(error, at: target)
            return false
        }
        return deleteItem(at: target)
    }

    public func createFolder(named rawName: String, in directory: URL? = nil) {
        guard let safeName = sanitizedSafeRelativePath(rawName) else { return }
        let parent = directory ?? rootURL
        let rootCanonical = canonicalPath(rootURL)
        let rootPrefix = rootCanonical == "/" ? "/" : (rootCanonical + "/")
        let parentCanonical = canonicalPath(parent)
        guard parentCanonical == rootCanonical || parentCanonical.hasPrefix(rootPrefix) else {
            return
        }
        guard !Self.isSymbolicLinkViaLstat(parent.path) else { return }
        if parentCanonical.hasPrefix(rootPrefix) {
            let parentRel = String(parentCanonical.dropFirst(rootPrefix.count))
            guard !Self.hasSymlinkInRelativeChain(parentRel, under: rootURL) else { return }
        }
        if let parentLexRel = lexicalRelativePathIfUnderRoot(parent),
           Self.hasSymlinkInRelativeChain(parentLexRel, under: rootURL) {
            return
        }

        let target = parent.appendingPathComponent(safeName, isDirectory: true)
        guard !Self.isSymbolicLinkViaLstat(target.path),
              !Self.hasSymlinkInRelativeChain(safeName, under: parent) else {
            return
        }
        let targetCanonical = canonicalPath(target)
        guard targetCanonical.hasPrefix(rootPrefix) else {
            return
        }
        let targetRel = String(targetCanonical.dropFirst(rootPrefix.count))
        guard !Self.hasSymlinkInRelativeChain(targetRel, under: rootURL) else {
            return
        }
        var existingStat = Darwin.stat()
        if Darwin.lstat(target.path, &existingStat) == 0 {
            guard (UInt32(existingStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                return
            }
        }
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        guard !Self.isSymbolicLinkViaLstat(target.path),
              canonicalPath(target).hasPrefix(rootPrefix) else {
            return
        }
        reloadTree()
        if !suppressOutboundSyncEvents, let insideRel = relativePathIfInsideRoot(target) {
            onWorkspaceMutation?(.createDirectory(relativePath: insideRel))
        }
    }

    @discardableResult
    public func deleteItem(at url: URL) -> Bool {
        guard !isApplyingAgentCheckpoint else { return false }
        var rootStat = Darwin.stat()
        let rootExists = Darwin.lstat(url.path, &rootStat) == 0
        let rootFileType = rootExists ? (UInt32(rootStat.st_mode) & UInt32(S_IFMT)) : 0
        let isRootSymlink = rootExists && rootFileType == UInt32(S_IFLNK)
        let isDir = rootExists && rootFileType == UInt32(S_IFDIR)
        let targetCanon: String
        if isRootSymlink {
            let parentCanon = Self.canonicalPath(url.deletingLastPathComponent())
            let parentPrefix = parentCanon == "/" ? "/" : (parentCanon + "/")
            targetCanon = parentPrefix + url.lastPathComponent
        } else {
            targetCanon = Self.canonicalPath(url)
        }
        let targetPrefix = targetCanon == "/" ? "/" : (targetCanon + "/")
        let insideRel = isRootSymlink ? nil : relativePathIfInsideRoot(url)
        var ghosts: [String: String] = [:]
        func capture(_ file: URL) {
            let fileCanon = Self.canonicalPath(file)
            if let buffer = openTabs.first(where: { Self.canonicalPath($0.fileURL) == fileCanon })?.content {
                ghosts[relativePath(for: file)] = buffer
            } else if let text = readTextWithEncodingFallback(from: file, maxBytes: 511_999) {
                ghosts[relativePath(for: file)] = text
            }
        }
        if isDir && !isRootSymlink, let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            for case let child as URL in enumerator {
                var childStat = Darwin.stat()
                guard Darwin.lstat(child.path, &childStat) == 0 else { continue }
                let childType = UInt32(childStat.st_mode) & UInt32(S_IFMT)
                if childType == UInt32(S_IFLNK) { continue }
                let childIsDir = childType == UInt32(S_IFDIR)
                if [".git", ".theos", "node_modules"].contains(child.lastPathComponent) {
                    if childIsDir { enumerator.skipDescendants() }
                    continue
                }
                if childType == UInt32(S_IFREG) { capture(child) }
                if ghosts.count >= 50 { break }
            }
        } else if rootFileType == UInt32(S_IFREG) {
            capture(url)
        }
        let matchingTabIDs = Set(openTabs.compactMap { tab -> URL? in
            let tabCanon = Self.canonicalPath(tab.fileURL)
            return (tabCanon == targetCanon || tabCanon.hasPrefix(targetPrefix)) ? tab.id : nil
        })
        let matchingClosedIndices = Set(recentlyClosedTabs.indices.filter { idx in
            let closedCanon = Self.canonicalPath(recentlyClosedTabs[idx].fileURL)
            return closedCanon == targetCanon || closedCanon.hasPrefix(targetPrefix)
        })
        do {
            // External deletion is a separately reviewed Files/iCloud operation.
            try FileManager.default.removeItem(at: url)
        } catch {
            reportSaveError(error, at: url)
            return false
        }
        deletedGhostContents.merge(ghosts) { _, latest in latest }
        saveDeletedGhostsMeta()
        openTabs.removeAll { tab in
            if matchingTabIDs.contains(tab.id) { return true }
            let tabCanon = Self.canonicalPath(tab.fileURL)
            return tabCanon == targetCanon || tabCanon.hasPrefix(targetPrefix)
        }
        recentlyClosedTabs = recentlyClosedTabs.enumerated().compactMap { idx, rec in
            if matchingClosedIndices.contains(idx) { return nil }
            let closedCanon = Self.canonicalPath(rec.fileURL)
            return (closedCanon == targetCanon || closedCanon.hasPrefix(targetPrefix)) ? nil : rec
        }
        if let active = activeTabID, !openTabs.contains(where: { $0.id == active }) { activeTabID = openTabs.last?.id }
        for key in externalSingleFileURLs.keys.filter({
            let keyCanon = Self.canonicalPath(URL(fileURLWithPath: $0))
            return $0 == targetCanon || $0.hasPrefix(targetPrefix) || keyCanon == targetCanon || keyCanon.hasPrefix(targetPrefix)
        }) {
            if let entry = externalSingleFileURLs.removeValue(forKey: key), entry.hasScope { entry.url.stopAccessingSecurityScopedResource() }
        }
        reloadTree()
        onFileSavedOrChanged?()
        if !suppressOutboundSyncEvents, let insideRel {
            onWorkspaceMutation?(.deleteItem(relativePath: insideRel, isDirectory: isDir))
        }
        return true
    }

    public func restoreDeletedFile(at url: URL) {
        guard let rel = relativePathIfInsideRoot(url),
              let safeURL = try? ProjectFileAccess.target(rel, root: rootURL) else {
            return
        }
        guard let restoredBody = deletedGhostContents[rel] ?? baselineSnapshots[rel] else {
            saveErrorMessage = "Không có bản sao nội dung để khôi phục file này. / No content snapshot is available to restore this file."
            return
        }
        do {
            guard !FileManager.default.fileExists(atPath: safeURL.path) else { throw TextFileTransaction.Failure.conflict }
            try syncFileChangeBackToExternalMirror(localFileURL: safeURL, content: restoredBody)
            try TextFileTransaction.restoreDeleted(restoredBody, to: safeURL)
        } catch {
            reportSaveError(error, at: safeURL)
            return
        }
        deletedGhostContents.removeValue(forKey: rel)
        saveDeletedGhostsMeta()
        reloadTree()
        openFile(at: safeURL)
        onFileSavedOrChanged?()
        if !suppressOutboundSyncEvents, let insideRel = relativePathIfInsideRoot(safeURL) {
            onWorkspaceMutation?(.upsertFile(relativePath: insideRel, content: restoredBody))
        }
    }

    public func dismissDeletedGhost(at url: URL) {
        let rel = relativePath(for: url)
        deletedGhostContents.removeValue(forKey: rel)
        baselineSnapshots.removeValue(forKey: rel)
        saveDeletedGhostsMeta()
        saveBaselineMeta()
        reloadTree()
    }

    @discardableResult
    public func renameItem(at url: URL, to newName: String) -> Bool {
        guard !isApplyingAgentCheckpoint else { return false }
        guard saveAllTabs() else { return false }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              trimmed != url.lastPathComponent,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else { return false }

        var srcStat = Darwin.stat()
        guard Darwin.lstat(url.path, &srcStat) == 0 else { return false }
        let srcType = UInt32(srcStat.st_mode) & UInt32(S_IFMT)
        guard srcType != UInt32(S_IFLNK) else { return false }
        let isDir = (srcType == UInt32(S_IFDIR))

        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : (rootCanon + "/")
        let srcCanon = canonicalPath(url)
        guard srcCanon.hasPrefix(rootPrefix) else { return false }
        let srcRel = String(srcCanon.dropFirst(rootPrefix.count))
        guard !Self.hasSymlinkInRelativeChain(srcRel, under: rootURL) else { return false }
        if let srcLexRel = lexicalRelativePathIfUnderRoot(url),
           Self.hasSymlinkInRelativeChain(srcLexRel, under: rootURL) {
            return false
        }

        let parentURL = url.deletingLastPathComponent()
        guard !Self.isSymbolicLinkViaLstat(parentURL.path) else { return false }
        let dest = parentURL.appendingPathComponent(trimmed)
        let destCanon = canonicalPath(dest)
        guard destCanon.hasPrefix(rootPrefix) else { return false }
        let destRel = String(destCanon.dropFirst(rootPrefix.count))
        guard !Self.hasSymlinkInRelativeChain(destRel, under: rootURL) else { return false }
        if let destLexRel = lexicalRelativePathIfUnderRoot(dest),
           Self.hasSymlinkInRelativeChain(destLexRel, under: rootURL) {
            return false
        }

        let isCaseOnlyRename = url.lastPathComponent.lowercased() == trimmed.lowercased()
        var destStat = Darwin.stat()
        let destLstatOK = (Darwin.lstat(dest.path, &destStat) == 0)
        let destExists = destLstatOK || FileManager.default.fileExists(atPath: dest.path)
        if !isCaseOnlyRename && destExists {
            reportSaveError(TextFileTransaction.Failure.conflict, at: dest)
            return false
        }
        var isSameInodeCaseOnlyRename = false
        if isCaseOnlyRename && destExists {
            guard destLstatOK else {
                reportSaveError(TextFileTransaction.Failure.conflict, at: dest)
                return false
            }
            let destType = UInt32(destStat.st_mode) & UInt32(S_IFMT)
            if destType == UInt32(S_IFLNK) {
                return false
            }
            if destStat.st_dev != srcStat.st_dev || destStat.st_ino != srcStat.st_ino {
                reportSaveError(TextFileTransaction.Failure.conflict, at: dest)
                return false
            }
            isSameInodeCaseOnlyRename = true
        }
        let oldCanon = srcCanon
        let oldPrefix = oldCanon == "/" ? "/" : (oldCanon + "/")
        let oldRel = relativePath(for: url)
        let insideOldBeforeMove = relativePathIfInsideRoot(url)
        let oldTabCanons = openTabs.map { Self.canonicalPath($0.fileURL) }
        let oldClosedTabCanons = recentlyClosedTabs.map { Self.canonicalPath($0.fileURL) }

        do {
            if isSameInodeCaseOnlyRename {
                // Case-insensitive APFS requires a two-step move for case-only renames (e.g. test.c -> Test.c)
                let tempURL = url.deletingLastPathComponent()
                    .appendingPathComponent(".3012_rename_\(UUID().uuidString)_\(trimmed)")
                try FileManager.default.moveItem(at: url, to: tempURL)
                do { try FileManager.default.moveItem(at: tempURL, to: dest) }
                catch {
                    try? FileManager.default.moveItem(at: tempURL, to: url)
                    throw error
                }
            } else {
                try FileManager.default.moveItem(at: url, to: dest)
            }
            let newRel = relativePath(for: dest)
            let finalDestCanon = Self.canonicalPath(dest)
            if isDir {
                let oldBaselinePrefix = oldRel + "/"
                let matchingBaseKeys = baselineSnapshots.keys.filter { $0 == oldRel || $0.hasPrefix(oldBaselinePrefix) }
                for k in matchingBaseKeys {
                    if let val = baselineSnapshots.removeValue(forKey: k) {
                        let suffix = String(k.dropFirst(oldRel.count))
                        baselineSnapshots[newRel + suffix] = val
                    }
                }
                if !matchingBaseKeys.isEmpty { saveBaselineMeta() }

                let matchingGhostKeys = deletedGhostContents.keys.filter { $0 == oldRel || $0.hasPrefix(oldBaselinePrefix) }
                for k in matchingGhostKeys {
                    if let val = deletedGhostContents.removeValue(forKey: k) {
                        let suffix = String(k.dropFirst(oldRel.count))
                        deletedGhostContents[newRel + suffix] = val
                    }
                }
                if !matchingGhostKeys.isEmpty { saveDeletedGhostsMeta() }

                let matchingExternalKeys = externalSingleFileURLs.keys.filter {
                    let keyCanon = Self.canonicalPath(URL(fileURLWithPath: $0))
                    return $0 == oldCanon || $0.hasPrefix(oldPrefix) || keyCanon == oldCanon || keyCanon.hasPrefix(oldPrefix)
                }
                for k in matchingExternalKeys {
                    if let entry = externalSingleFileURLs.removeValue(forKey: k) {
                        let baseKey = (k == oldCanon || k.hasPrefix(oldPrefix)) ? k : Self.canonicalPath(URL(fileURLWithPath: k))
                        let tail = String(baseKey.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let newKey = tail.isEmpty ? finalDestCanon : Self.canonicalPath(dest.appendingPathComponent(tail))
                        externalSingleFileURLs[newKey] = entry
                    }
                }

                let oldActiveID = activeTabID
                for idx in openTabs.indices {
                    let tPath = oldTabCanons[idx]
                    if tPath == oldCanon || tPath.hasPrefix(oldPrefix) {
                        let tail = String(tPath.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let newTabURL = tail.isEmpty ? dest : dest.appendingPathComponent(tail)
                        let oldTab = openTabs[idx]
                        var replacement = OpenTab(
                            fileURL: newTabURL,
                            content: oldTab.content,
                            languageOverride: oldTab.languageOverride,
                            isPinned: oldTab.isPinned
                        )
                        replacement.savedContent = oldTab.savedContent
                        replacement.selectedRangeLocation = oldTab.selectedRangeLocation
                        replacement.selectedRangeLength = oldTab.selectedRangeLength
                        replacement.isReadOnlyLargeFile = oldTab.isReadOnlyLargeFile
                        replacement.isRecoveredDraft = oldTab.isRecoveredDraft
                        replacement.recoveryDiskBaseline = oldTab.recoveryDiskBaseline
                        replacement.requiresDiskReview = oldTab.requiresDiskReview
                        openTabs[idx] = replacement
                        if oldActiveID == oldTab.id {
                            activeTabID = replacement.id
                        }
                    }
                }
                for idx in recentlyClosedTabs.indices {
                    let rPath = oldClosedTabCanons[idx]
                    if rPath == oldCanon || rPath.hasPrefix(oldPrefix) {
                        let tail = String(rPath.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let newRecURL = tail.isEmpty ? dest : dest.appendingPathComponent(tail)
                        let oldRec = recentlyClosedTabs[idx]
                        recentlyClosedTabs[idx] = ClosedTabRecord(
                            fileURL: newRecURL,
                            content: oldRec.content,
                            languageOverride: oldRec.languageOverride,
                            isPinned: oldRec.isPinned,
                            selectedRangeLocation: oldRec.selectedRangeLocation,
                            isReadOnlyLargeFile: oldRec.isReadOnlyLargeFile
                        )
                    }
                }
            } else {
                if let baseVal = baselineSnapshots.removeValue(forKey: oldRel) {
                    baselineSnapshots[newRel] = baseVal
                    saveBaselineMeta()
                }
                if let ghostVal = deletedGhostContents.removeValue(forKey: oldRel) {
                    deletedGhostContents[newRel] = ghostVal
                    saveDeletedGhostsMeta()
                }
                if let entry = externalSingleFileURLs.removeValue(forKey: oldCanon) {
                    externalSingleFileURLs[finalDestCanon] = entry
                }
                if let idx = openTabs.indices.first(where: { oldTabCanons[$0] == oldCanon }) {
                    let oldTab = openTabs[idx]
                    let wasActive = (activeTabID == oldTab.id)
                    openTabs.remove(at: idx)
                    var updated = OpenTab(
                        fileURL: dest,
                        content: oldTab.content,
                        languageOverride: oldTab.languageOverride,
                        isPinned: oldTab.isPinned
                    )
                    updated.savedContent = oldTab.savedContent
                    updated.selectedRangeLocation = oldTab.selectedRangeLocation
                    updated.selectedRangeLength = oldTab.selectedRangeLength
                    updated.isReadOnlyLargeFile = oldTab.isReadOnlyLargeFile
                    updated.isRecoveredDraft = oldTab.isRecoveredDraft
                    updated.recoveryDiskBaseline = oldTab.recoveryDiskBaseline
                    updated.requiresDiskReview = oldTab.requiresDiskReview
                    openTabs.insert(updated, at: idx)
                    if wasActive { activeTabID = updated.id }
                }
                for idx in recentlyClosedTabs.indices where oldClosedTabCanons[idx] == oldCanon {
                    let oldRec = recentlyClosedTabs[idx]
                    recentlyClosedTabs[idx] = ClosedTabRecord(
                        fileURL: dest,
                        content: oldRec.content,
                        languageOverride: oldRec.languageOverride,
                        isPinned: oldRec.isPinned,
                        selectedRangeLocation: oldRec.selectedRangeLocation,
                        isReadOnlyLargeFile: oldRec.isReadOnlyLargeFile
                    )
                }
            }


            rebaseFileProviderLinks(from: url, to: dest)
            reloadTree()
            onFileSavedOrChanged?()
            if !suppressOutboundSyncEvents,
               let insideOld = insideOldBeforeMove ?? (oldRel.isEmpty ? nil : oldRel),
               let insideNew = relativePathIfInsideRoot(dest) ?? (newRel.isEmpty ? nil : newRel) {
                onWorkspaceMutation?(.renameItem(oldRelativePath: insideOld, newRelativePath: insideNew, isDirectory: isDir))
            }
            return true
        } catch {
            reportSaveError(error, at: url)
            return false
        }
    }

    private func stableShortHash(_ input: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for b in input.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        return String(format: "%08llx", hash & 0xFFFF_FFFF)
    }

    public func switchWorkspaceFolder(to externalURL: URL, hasSecurityScope: Bool = false) {
        guard !isApplyingAgentCheckpoint else {
            if hasSecurityScope { externalURL.stopAccessingSecurityScopedResource() }
            return
        }
        lastFolderOpenError = nil
        lastFolderOpenSucceeded = false

        if externalURL.pathExtension.lowercased() == "zip" {
            importAndOpenZip(from: externalURL, hasSecurityScope: hasSecurityScope)
            return
        }

        // Keep the current workspace and its security scopes if any save fails.
        guard saveAllTabs() else {
            if hasSecurityScope { externalURL.stopAccessingSecurityScopedResource() }
            lastFolderOpenError = saveErrorMessage
            return
        }
        guard flushEditorSession() else {
            if hasSecurityScope { externalURL.stopAccessingSecurityScopedResource() }
            lastFolderOpenError = editorRecoveryMessage
            return
        }
        continuityPaused = true
        defer { continuityPaused = false; scheduleEditorSession() }

        let fm = FileManager.default
        let docsCanonical = canonicalPath(documentsDirectory)
        let docsPrefix = docsCanonical == "/" ? "/" : (docsCanonical + "/")
        let targetCanonical = canonicalPath(externalURL)
        let rawFolderName = externalURL.lastPathComponent
        let safeFolderName = rawFolderName.isEmpty ? "ExternalProject" : rawFolderName

        if targetCanonical == docsCanonical || targetCanonical.hasPrefix(docsPrefix) {
            // Already inside Documents/ container -> full direct R/W
            if hasSecurityScope {
                externalURL.stopAccessingSecurityScopedResource()
            }
            releaseActiveFolderSecurityScopes()
            releaseExternalSingleFileScopes()
            try? fm.createDirectory(at: externalURL, withIntermediateDirectories: true)
            self.rootURL = externalURL
            self.workspaceDisplayName = safeFolderName
            self.externalMirroredFolderURL = nil
            self.externalMirrorHasSecurityScope = false
            self.directScopedRootURL = nil
            self.directRootHasSecurityScope = false
        } else {
            // External folder picked from Files.app / iCloud Drive / Downloads:
            let acquiredScope = hasSecurityScope ? true : externalURL.startAccessingSecurityScopedResource()
            if let bookmark = try? externalURL.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(bookmark, forKey: "3012.lastExternalFolderBookmark")
            }

            let mirrorContainer = documentsDirectory.appendingPathComponent("_ExternalFolders", isDirectory: true)
            try? fm.createDirectory(at: mirrorContainer, withIntermediateDirectories: true)
            let localMirror = mirrorContainer.appendingPathComponent("\(safeFolderName)-\(stableShortHash(targetCanonical))", isDirectory: true)
            let mirrorResult = mirrorExternalDirectory(from: externalURL, to: localMirror)
            if mirrorResult.success {
                releaseActiveFolderSecurityScopes()
                releaseExternalSingleFileScopes()
                self.rootURL = localMirror
                self.workspaceDisplayName = safeFolderName
                self.externalMirroredFolderURL = nil
                self.externalMirrorHasSecurityScope = false
                // The retained scope is owned separately; no legacy automatic write-back.
                self.externalSingleFileURLs[targetCanonical] = (externalURL, acquiredScope)
                self.directScopedRootURL = nil
                self.directRootHasSecurityScope = false
            } else {
                // iOS (.p12 sideload) denied folder FileProvider access — preserve active workspace and show banner!
                if acquiredScope {
                    externalURL.stopAccessingSecurityScopedResource()
                }
                let detail = mirrorResult.errorDetail ?? "Permission denied (Code=257)"
                let msg = L10n.tr(
                    "iOS (.p12 sideload) từ chối quyền mở trực tiếp thư mục \"\(safeFolderName)\" qua Files.app (\(detail)). Hãy dùng \"Chọn các File trong thư mục\" hoặc nhập file \".zip\" để mở 100% thành công.",
                    "iOS (.p12 sideload) blocked direct Files.app folder access for \"\(safeFolderName)\" (\(detail)). Use \"Pick Folder Files\" or import a .zip archive instead."
                )
                lastFolderOpenError = msg
                lastFolderOpenSucceeded = false
                statusBannerMessage = msg
                return
            }
        }

        self.openTabs.removeAll()
        self.syncReviews.removeAll()
        self.fileProviderLinks.removeAll()
        self.fileProviderPreview = nil
        self.fileProviderMessage = nil
        self.continuityExternalReconnect = false
        self.recentlyClosedTabs.removeAll()
        self.activeTabID = nil
        loadOrInitializeBaseline(at: self.rootURL)
        reloadTree()
        refreshAvailableWorkspaces()
        if let previous = try? continuityStore.load(key: editorSessionKey) {
            _ = restoreEditorSession(previous, reopenRoot: false)
        } else { openPreferredEntryFile() }
        if !targetCanonical.hasPrefix(docsPrefix), targetCanonical != docsCanonical {
            registerFileProviderLink(local: rootURL, source: externalURL, folder: true)
        }
        lastFolderOpenError = nil
        lastFolderOpenSucceeded = true
        statusBannerMessage = "Đã mở thư mục: \(self.workspaceDisplayName)"
        onFileSavedOrChanged?()
    }

    public func listInternalProjectFolders() -> [URL] {
        refreshAvailableWorkspaces()
        return availableWorkspaces
    }

    @discardableResult
    public func importCopiedItemsIntoProjectFolder(folderName rawName: String, resources: [PickedDocumentResource]) -> URL? {
        guard !isApplyingAgentCheckpoint else {
            for res in resources where res.hasSecurityScope {
                res.url.stopAccessingSecurityScopedResource()
            }
            return nil
        }
        guard !resources.isEmpty else { return nil }
        if resources.count == 1, resources[0].url.pathExtension.lowercased() == "zip" {
            let ok = importAndOpenZip(from: resources[0].url, hasSecurityScope: resources[0].hasSecurityScope)
            return ok ? self.rootURL : nil
        }
        let fallbackName = "Imported_\(Int(Date().timeIntervalSince1970) % 10000)"
        let clean = rawName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = (clean.isEmpty || clean == "." || clean == ".." || clean.hasPrefix("."))
            ? fallbackName
            : clean
        let fm = FileManager.default
        try? fm.createDirectory(at: documentsDirectory, withIntermediateDirectories: true)
        let docsCanon = Self.canonicalPath(documentsDirectory)
        let docsPrefix = docsCanon == "/" ? "/" : (docsCanon + "/")

        var target = documentsDirectory.appendingPathComponent(baseName, isDirectory: true)
        var suffixCounter = 0
        while Self.lstatFileType(atPath: target.path) != nil {
            suffixCounter += 1
            let shortTag = String(UUID().uuidString.prefix(6)).lowercased()
            target = documentsDirectory.appendingPathComponent("\(baseName)-\(suffixCounter)-\(shortTag)", isDirectory: true)
        }
        guard Self.canonicalPath(target).hasPrefix(docsPrefix) else {
            for res in resources where res.hasSecurityScope {
                res.url.stopAccessingSecurityScopedResource()
            }
            return nil
        }
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
        } catch {
            for res in resources where res.hasSecurityScope {
                res.url.stopAccessingSecurityScopedResource()
            }
            return nil
        }

        let targetCanon = Self.canonicalPath(target)
        let targetPrefix = targetCanon == "/" ? "/" : (targetCanon + "/")
        var importedCount = 0
        for res in resources {
            defer {
                if res.hasSecurityScope {
                    res.url.stopAccessingSecurityScopedResource()
                }
            }
            let fileName = res.url.lastPathComponent
            guard !fileName.isEmpty,
                  fileName != ".",
                  fileName != "..",
                  !fileName.contains("/"),
                  !fileName.contains("\\"),
                  !fileName.contains("\0"),
                  AgentFilePatchEngine.isSafeRelativePath(fileName),
                  !ProjectFileAccess.hasProtectedSegment(fileName) else { continue }
            let dst = target.appendingPathComponent(fileName)
            guard Self.canonicalPath(dst).hasPrefix(targetPrefix) else { continue }
            var readResult = Self.readBoundedExternalFileData(at: res.url)
            if readResult.data == nil && !readResult.exceededLimit {
                let coordinator = NSFileCoordinator(filePresenter: nil)
                var coordErr: NSError?
                coordinator.coordinate(readingItemAt: res.url, options: .withoutChanges, error: &coordErr) { coordURL in
                    readResult = Self.readBoundedExternalFileData(at: coordURL)
                }
            }
            if readResult.exceededLimit {
                continue
            }
            if let data = readResult.data {
                try? data.write(to: dst, options: .atomic)
                importedCount += 1
            }
        }

        guard importedCount > 0 else {
            try? fm.removeItem(at: target)
            let msg = L10n.tr(
                "Không thể đọc nội dung các file đã chọn.",
                "Could not read the selected files."
            )
            lastFolderOpenError = msg
            lastFolderOpenSucceeded = false
            statusBannerMessage = msg
            return nil
        }

        switchWorkspaceFolder(to: target, hasSecurityScope: false)
        statusBannerMessage = L10n.tr(
            "Đã nhập \(importedCount) file vào thư mục \(target.lastPathComponent)/",
            "Imported \(importedCount) file(s) into \(target.lastPathComponent)/"
        )
        return target
    }

    @discardableResult
    public func importAndOpenZip(from zipURL: URL, hasSecurityScope: Bool = false) -> Bool {
        defer {
            if hasSecurityScope {
                zipURL.stopAccessingSecurityScopedResource()
            }
        }
        guard !isApplyingAgentCheckpoint else { return false }
        guard saveAllTabs() else { return false }
        guard flushEditorSession() else { return false }
        continuityPaused = true
        defer { continuityPaused = false; scheduleEditorSession() }
        guard let importedDir = FileTimelineAndArchiveService.shared.importProjectZip(from: zipURL, into: documentsDirectory) else {
            let msg = FileTimelineAndArchiveService.shared.archiveStatusMessage
            lastFolderOpenError = msg
            lastFolderOpenSucceeded = false
            statusBannerMessage = msg
            return false
        }
        releaseActiveFolderSecurityScopes()
        releaseExternalSingleFileScopes()
        self.rootURL = importedDir
        self.workspaceDisplayName = importedDir.lastPathComponent
        self.openTabs.removeAll()
        self.syncReviews.removeAll()
        self.fileProviderLinks.removeAll()
        self.fileProviderPreview = nil
        self.fileProviderMessage = nil
        self.continuityExternalReconnect = false
        self.recentlyClosedTabs.removeAll()
        self.activeTabID = nil
        loadOrInitializeBaseline(at: importedDir)
        reloadTree()
        refreshAvailableWorkspaces()
        openPreferredEntryFile()
        lastFolderOpenError = nil
        lastFolderOpenSucceeded = true
        statusBannerMessage = "Đã giải nén & mở dự án: \(importedDir.lastPathComponent)"
        onFileSavedOrChanged?()
        return true
    }

    public func extractZipAtURL(_ zipURL: URL) {
        if let extractedDir = FileTimelineAndArchiveService.shared.extractZipInPlace(from: zipURL) {
            reloadTree()
            let flatInExtracted = flattenFiles(in: buildNodes(at: extractedDir))
                .filter { !isArchiveOrBinaryExtension($0.pathExtension.lowercased()) }
            if let firstFile = flatInExtracted.first {
                openFile(at: firstFile)
            }
            statusBannerMessage = "Đã giải nén \(zipURL.lastPathComponent) -> \(extractedDir.lastPathComponent)/"
            onFileSavedOrChanged?()
        } else {
            statusBannerMessage = FileTimelineAndArchiveService.shared.archiveStatusMessage
        }
    }

    public func openExternalSingleFiles(from resources: [PickedDocumentResource]) {
        for resource in resources {
            openExternalSingleFile(
                from: resource.url,
                hasSecurityScope: resource.hasSecurityScope,
                isTemporaryCopy: resource.isTemporaryCopy
            )
        }
    }

    public func openExternalSingleFile(
        from externalURL: URL,
        hasSecurityScope: Bool = false,
        isTemporaryCopy: Bool = false
    ) {
        guard !isApplyingAgentCheckpoint else {
            if hasSecurityScope { externalURL.stopAccessingSecurityScopedResource() }
            return
        }
        let actualScope = hasSecurityScope ? true : (!isTemporaryCopy && externalURL.startAccessingSecurityScopedResource())
        let ext = externalURL.pathExtension.lowercased()
        let isDir = (try? externalURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false

        if ext == "zip" {
            importAndOpenZip(from: externalURL, hasSecurityScope: actualScope)
            return
        }
        if isDir {
            switchWorkspaceFolder(to: externalURL, hasSecurityScope: actualScope)
            return
        }

        let docsCanonical = canonicalPath(documentsDirectory)
        let docsPrefix = docsCanonical == "/" ? "/" : (docsCanonical + "/")
        let inboxCanonical = canonicalPath(documentsDirectory.appendingPathComponent("Inbox", isDirectory: true))
        let inboxPrefix = inboxCanonical == "/" ? "/" : (inboxCanonical + "/")
        let targetCanonical = canonicalPath(externalURL)
        let isInboxURL = targetCanonical.hasPrefix(inboxPrefix)
        if !isTemporaryCopy && !isInboxURL && targetCanonical.hasPrefix(docsPrefix) {
            if actualScope { externalURL.stopAccessingSecurityScopedResource() }
            reloadTree()
            openFile(at: externalURL)
            statusBannerMessage = "Đã mở file: \(externalURL.lastPathComponent)"
            return
        }

        // External standalone file (or Inbox copy) from Files.app / iCloud Drive / Downloads:
        // Copy into active workspace so Live Server, 1-Tap Run, Terminal & AI Agent work immediately,
        // and retain security scope (when not temporary) so edits sync back to the original external file on save.
        var dest = rootURL.appendingPathComponent(externalURL.lastPathComponent)
        if canonicalPath(externalURL) == canonicalPath(dest) {
            if actualScope { externalURL.stopAccessingSecurityScopedResource() }
            reloadTree()
            openFile(at: dest)
            statusBannerMessage = "Đã mở file: \(dest.lastPathComponent)"
            onFileSavedOrChanged?()
            return
        }

        var readResult = Self.readBoundedExternalFileData(at: externalURL)
        if readResult.data == nil && !readResult.exceededLimit {
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordErr: NSError?
            coordinator.coordinate(readingItemAt: externalURL, options: .withoutChanges, error: &coordErr) { coordURL in
                readResult = Self.readBoundedExternalFileData(at: coordURL)
            }
        }

        if readResult.exceededLimit {
            if actualScope { externalURL.stopAccessingSecurityScopedResource() }
            statusBannerMessage = L10n.tr(
                "File \(externalURL.lastPathComponent) vượt giới hạn nhập 8 MiB.",
                "File \(externalURL.lastPathComponent) exceeds the 8 MiB import limit."
            )
            return
        }

        guard let data = readResult.data else {
            if actualScope { externalURL.stopAccessingSecurityScopedResource() }
            statusBannerMessage = "Không đọc được file: \(externalURL.lastPathComponent)"
            return
        }

        // Import never replaces a same-named project file or its unsaved buffer.
        if FileManager.default.fileExists(atPath: dest.path) || openTabs.contains(where: { Self.canonicalPath($0.fileURL) == Self.canonicalPath(dest) }) {
            let stem = dest.deletingPathExtension().lastPathComponent
            let suffix = dest.pathExtension
            let name = stem + "-import-" + UUID().uuidString + (suffix.isEmpty ? "" : "." + suffix)
            dest = rootURL.appendingPathComponent(name)
        }

        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
        } catch {
            if actualScope { externalURL.stopAccessingSecurityScopedResource() }
            statusBannerMessage = "Không thể lưu bản sao file \(externalURL.lastPathComponent): \(error.localizedDescription)"
            return
        }

        if isInboxURL {
            try? FileManager.default.removeItem(at: externalURL)
        }

        let destCanon = Self.canonicalPath(dest)
        if isTemporaryCopy || isInboxURL {
            if actualScope { externalURL.stopAccessingSecurityScopedResource() }
        } else {
            let destKey = destCanon
            if let oldEntry = externalSingleFileURLs[destKey],
               oldEntry.hasScope,
               Self.canonicalPath(oldEntry.url) != targetCanonical {
                oldEntry.url.stopAccessingSecurityScopedResource()
            }
            externalSingleFileURLs[destKey] = (url: externalURL, hasScope: actualScope)
            registerFileProviderLink(local: dest, source: externalURL)
        }

        reloadTree()
        if let existingIdx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == destCanon }) {
            let refreshed = readTextWithEncodingFallback(from: dest) ?? openTabs[existingIdx].content
            openTabs[existingIdx].content = refreshed
            openTabs[existingIdx].savedContent = refreshed
            activeTabID = openTabs[existingIdx].id
        } else {
            openFile(at: dest)
        }
        statusBannerMessage = "Đã mở file lẻ: \(dest.lastPathComponent)"
        onFileSavedOrChanged?()
    }

    public func handleIncomingURL(_ url: URL) {
        openExternalSingleFile(from: url)
    }

    private func mirrorExternalDirectory(from externalURL: URL, to localMirror: URL) -> (success: Bool, errorDetail: String?) {
        let fm = FileManager.default
        let tempCopy = fm.temporaryDirectory.appendingPathComponent("mirror_\(UUID().uuidString)", isDirectory: true)

        func performDirectCopy(from sourceDir: URL) throws {
            let _ = try fm.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: [.isDirectoryKey], options: [])
            if fm.fileExists(atPath: tempCopy.path) {
                try? fm.removeItem(at: tempCopy)
            }
            try fm.createDirectory(at: tempCopy, withIntermediateDirectories: true)
            try copyDirectoryContentsRecursively(from: sourceDir, to: tempCopy)
            if fm.fileExists(atPath: localMirror.path) {
                // Existing mirrors may contain offline edits. Merge new paths only.
                try copyDirectoryContentsRecursively(from: tempCopy, to: localMirror, preserveExisting: true)
                try? fm.removeItem(at: tempCopy)
                return
            }
            try fm.createDirectory(at: localMirror.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: tempCopy, to: localMirror)
        }

        // 1. Direct filesystem traversal FIRST (avoids NSFileCoordinator Code=257 trap on .p12 sideloads)
        do {
            try performDirectCopy(from: externalURL)
            return (true, nil)
        } catch let directErr {
            try? fm.removeItem(at: tempCopy)
            // 2. Coordinated fallback for iCloud / FileProvider items that require downloading/coordination
            var success = false
            var coordError: NSError?
            var innerErrorDetail: String?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: externalURL, options: .withoutChanges, error: &coordError) { coordinatedURL in
                do {
                    try performDirectCopy(from: coordinatedURL)
                    success = true
                } catch {
                    try? fm.removeItem(at: tempCopy)
                    innerErrorDetail = error.localizedDescription
                    success = false
                }
            }
            if success {
                return (true, nil)
            }
            let combinedErr = coordError?.localizedDescription ?? innerErrorDetail ?? directErr.localizedDescription
            return (false, combinedErr)
        }
    }

    private struct MirrorCopyBudget {
        static let maxFileCount: Int = 10_000
        static let maxTotalBytes: Int64 = 512 * 1024 * 1024
        var fileCount: Int = 0
        var totalBytes: Int64 = 0
    }

    private func copyDirectoryContentsRecursively(from srcDir: URL, to dstDir: URL, preserveExisting: Bool = false) throws {
        var budget = MirrorCopyBudget()
        try copyDirectoryContentsRecursively(from: srcDir, to: dstDir, preserveExisting: preserveExisting, budget: &budget)
    }

    private func copyDirectoryContentsRecursively(
        from srcDir: URL,
        to dstDir: URL,
        preserveExisting: Bool,
        budget: inout MirrorCopyBudget
    ) throws {
        let fm = FileManager.default
        guard Self.lstatFileType(atPath: srcDir.path) == UInt32(S_IFDIR) else { return }
        let items = try fm.contentsOfDirectory(
            at: srcDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey],
            options: []
        )
        for item in items {
            if budget.fileCount >= MirrorCopyBudget.maxFileCount || budget.totalBytes >= MirrorCopyBudget.maxTotalBytes {
                break
            }
            let name = item.lastPathComponent
            if name == ".DS_Store" || name == "__MACOSX" { continue }

            var srcStat = Darwin.stat()
            guard Darwin.lstat(item.path, &srcStat) == 0 else { continue }
            let srcType = UInt32(srcStat.st_mode) & UInt32(S_IFMT)
            if srcType == UInt32(S_IFLNK) { continue }
            guard srcType == UInt32(S_IFDIR) || srcType == UInt32(S_IFREG) else { continue }

            let isICloudPlaceholder = name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > 8
            if isICloudPlaceholder {
                let realName = String(name.dropFirst().dropLast(".icloud".count))
                if !realName.isEmpty, realName != ".", realName != ".." {
                    try? fm.startDownloadingUbiquitousItem(at: srcDir.appendingPathComponent(realName))
                }
                try? fm.startDownloadingUbiquitousItem(at: item)
                continue
            }

            let vals = try? item.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
            if vals?.isUbiquitousItem == true {
                let status = vals?.ubiquitousItemDownloadingStatus
                if status == .notDownloaded {
                    try? fm.startDownloadingUbiquitousItem(at: item)
                    continue
                }
                if status != .current {
                    try? fm.startDownloadingUbiquitousItem(at: item)
                }
            }

            let dstItem = dstDir.appendingPathComponent(name)
            if let dstType = Self.lstatFileType(atPath: dstItem.path) {
                if dstType == UInt32(S_IFLNK) { continue }
                if preserveExisting {
                    if srcType == UInt32(S_IFDIR), dstType == UInt32(S_IFDIR) {
                        try copyDirectoryContentsRecursively(from: item, to: dstItem, preserveExisting: true, budget: &budget)
                    }
                    continue
                }
            }

            if srcType == UInt32(S_IFDIR) {
                try fm.createDirectory(at: dstItem, withIntermediateDirectories: true)
                try copyDirectoryContentsRecursively(from: item, to: dstItem, preserveExisting: preserveExisting, budget: &budget)
            } else {
                let itemSize = max(0, Int64(srcStat.st_size))
                guard budget.fileCount + 1 <= MirrorCopyBudget.maxFileCount else { break }
                guard budget.totalBytes <= MirrorCopyBudget.maxTotalBytes - itemSize else { continue }
                if vals?.isUbiquitousItem == true && vals?.ubiquitousItemDownloadingStatus != .current {
                    do {
                        try fm.copyItem(at: item, to: dstItem)
                    } catch {
                        continue
                    }
                } else {
                    try fm.copyItem(at: item, to: dstItem)
                }
                budget.fileCount += 1
                budget.totalBytes += itemSize
            }
        }
    }

    private func syncFileChangeBackToExternalMirror(localFileURL: URL, content: String) throws {
        // Saving, Agent checkpoints and PC/Git operations change the local cache only.
        // A fresh, explicit Files/iCloud preview is required for every external write.
        ensureFileProviderChildLink(for: localFileURL)
        fileProviderPreview = nil
        if fileProviderLinks.contains(where: { !$0.isFolder && $0.local == editorResource(localFileURL) }) {
            fileProviderMessage = "Local đã đổi. Mở Đồng bộ Files để so sánh và duyệt ghi về nguồn."
        }
    }

    // MARK: - VS Code Working-Tree Diff Baseline & Status Decoration Engine
    public static func metaDirectory(for root: URL) -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let canonical = canonicalPath(root)
        let digest = SHA256.hash(data: Data(canonical.utf8))
        let safeKey = digest.map { String(format: "%02x", $0) }.joined()
        let dir = appSupport
            .appendingPathComponent("3012WorkspaceMeta", isDirectory: true)
            .appendingPathComponent(safeKey, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            // Migrate legacy suffix(64) base64 folder if present
            let rawLegacy = root.standardizedFileURL.path.data(using: .utf8)?
                .base64EncodedString()
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "") ?? ""
            let legacyKey = String(rawLegacy.suffix(64))
            if !legacyKey.isEmpty {
                let legacyDir = appSupport
                    .appendingPathComponent("3012WorkspaceMeta", isDirectory: true)
                    .appendingPathComponent(legacyKey, isDirectory: true)
                if FileManager.default.fileExists(atPath: legacyDir.path) {
                    try? FileManager.default.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? FileManager.default.copyItem(at: legacyDir, to: dir)
                }
            }
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func workspaceMetaDirectory(for root: URL) -> URL {
        Self.metaDirectory(for: root)
    }

    private var baselineMetaURL: URL {
        workspaceMetaDirectory(for: rootURL).appendingPathComponent("baseline.json")
    }

    private var deletedGhostsMetaURL: URL {
        workspaceMetaDirectory(for: rootURL).appendingPathComponent("deleted.json")
    }

    private func loadOrInitializeBaseline(at root: URL) {
        deletedGhostContents = [:]
        let metaDir = workspaceMetaDirectory(for: root)
        let newGhostURL = metaDir.appendingPathComponent("deleted.json")
        let legacyGhostURL = root.appendingPathComponent(".3012deleted.json")

        if let ghostData = (try? Data(contentsOf: newGhostURL))
            ?? Self.readBoundedExternalFileData(at: legacyGhostURL, maxBytes: 8 * 1024 * 1024).data,
           let decodedGhosts = try? JSONDecoder().decode([String: String].self, from: ghostData) {
            var filteredGhosts: [String: String] = [:]
            for (rawKey, value) in decodedGhosts {
                guard !rawKey.hasPrefix("/"),
                      !rawKey.contains("\0"),
                      let safeKey = sanitizedSafeRelativePath(rawKey),
                      tracksStatus(for: safeKey) else { continue }
                filteredGhosts[safeKey] = value
            }
            deletedGhostContents = filteredGhosts
        }

        let newBaselineURL = metaDir.appendingPathComponent("baseline.json")
        let legacyBaselineURL = root.appendingPathComponent(".3012baseline.json")

        if let data = (try? Data(contentsOf: newBaselineURL))
            ?? Self.readBoundedExternalFileData(at: legacyBaselineURL, maxBytes: 8 * 1024 * 1024).data,
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            var filteredBaseline: [String: String] = [:]
            for (rawKey, value) in decoded {
                guard !rawKey.hasPrefix("/"),
                      !rawKey.contains("\0"),
                      let safeKey = sanitizedSafeRelativePath(rawKey),
                      tracksStatus(for: safeKey) else { continue }
                filteredBaseline[safeKey] = value
            }
            baselineSnapshots = filteredBaseline
            return
        }

        // Seed initial clean baseline from existing files on disk
        baselineSnapshots = snapshotCurrentDiskTextFiles(at: root)
        saveBaselineMeta()
    }

    public func resetDiffBaselineToCurrentDisk(with customSnapshot: [String: String]? = nil) {
        baselineSnapshots = (customSnapshot ?? snapshotCurrentDiskTextFiles(at: rootURL)).filter { tracksStatus(for: $0.key) }
        deletedGhostContents.removeAll()
        saveBaselineMeta()
        saveDeletedGhostsMeta()
        reloadTree()
    }

    private func saveBaselineMeta() {
        if let data = try? JSONEncoder().encode(baselineSnapshots) {
            try? data.write(to: baselineMetaURL, options: .atomic)
        }
    }

    private func saveDeletedGhostsMeta() {
        if deletedGhostContents.isEmpty {
            try? FileManager.default.removeItem(at: deletedGhostsMetaURL)
        } else if let data = try? JSONEncoder().encode(deletedGhostContents) {
            try? data.write(to: deletedGhostsMetaURL, options: .atomic)
        }
    }

    private func snapshotCurrentDiskTextFiles(at root: URL) -> [String: String] {
        var map: [String: String] = [:]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else { return map }

        let ignoredNames = Self.ignoredStatusNames
        let rootPrefix = canonicalPath(root)
        for case let fileURL as URL in enumerator {
            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0 else { continue }
            let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
            if fileType == UInt32(S_IFLNK) { continue }
            let isDir = fileType == UInt32(S_IFDIR)
            let name = fileURL.lastPathComponent
            if ignoredNames.contains(name) {
                if isDir { enumerator.skipDescendants() }
                continue
            }
            guard !isDir, fileType == UInt32(S_IFREG) else { continue }
            guard !isArchiveOrBinaryExtension(fileURL.pathExtension.lowercased()),
                  st.st_size < 512_000,
                  let text = TextFileTransaction.readSnapshot(at: fileURL) else { continue }
            var rel = canonicalPath(fileURL)
            if rel.hasPrefix(rootPrefix) {
                rel = String(rel.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            if !rel.isEmpty {
                map[rel] = text
            }
        }
        return map
    }

    private func updateSingleFileStatus(for url: URL, liveContent: String) {
        let rel = relativePath(for: url)
        let status = WorkspaceFileDiffStatus.classify(
            baselineContent: baselineSnapshots[rel],
            currentContent: liveContent
        )
        if fileStatuses[rel] != status {
            if status == .unchanged {
                fileStatuses.removeValue(forKey: rel)
            } else {
                fileStatuses[rel] = status
            }
        }
    }

    public func recomputeAllFileStatuses() {
        var updated: [String: WorkspaceFileDiffStatus] = [:]
        let diskFiles = snapshotCurrentDiskTextFiles(at: rootURL)

        for (rel, diskContent) in diskFiles {
            let openContent = openTabs.first(where: { relativePath(for: $0.fileURL) == rel })?.content
            let status = WorkspaceFileDiffStatus.classify(
                baselineContent: baselineSnapshots[rel],
                currentContent: openContent ?? diskContent
            )
            if status != .unchanged {
                updated[rel] = status
            }
        }

        let deletedPaths = Set(deletedGhostContents.keys).union(
            baselineSnapshots.keys.filter { diskFiles[$0] == nil }
        )
        let fm = FileManager.default
        for delRel in deletedPaths where diskFiles[delRel] == nil {
            let diskExists = fm.fileExists(atPath: rootURL.appendingPathComponent(delRel).path)
            if !diskExists || deletedGhostContents[delRel] != nil {
                updated[delRel] = .deleted
            }
        }

        if fileStatuses != updated {
            fileStatuses = updated
        }
    }

    public func diffStatus(for url: URL, isDeletedGhost: Bool = false) -> WorkspaceFileDiffStatus {
        if isDeletedGhost { return .deleted }
        let rel = relativePath(for: url)
        return fileStatuses[rel] ?? .unchanged
    }

    public func folderDiffStatus(for node: FileNode) -> WorkspaceFileDiffStatus {
        guard node.isDirectory, let children = node.children else { return .unchanged }
        var highest: WorkspaceFileDiffStatus = .unchanged
        for child in children {
            let childStatus = child.isDirectory ? folderDiffStatus(for: child) : diffStatus(for: child.url, isDeletedGhost: child.isDeletedGhost)
            if childStatus.priorityRank > highest.priorityRank {
                highest = childStatus
            }
        }
        return highest
    }

    public func performWorkspaceSearch(_ query: String, caseSensitive: Bool = false) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            return
        }
        var hits: [(url: URL, line: Int, preview: String)] = []
        for fileURL in flattenFiles(in: fileTree) {
            let ext = fileURL.pathExtension.lowercased()
            guard !isArchiveOrBinaryExtension(ext) else { continue }
            guard !Self.isSymbolicLinkViaLstat(fileURL.path) else { continue }
            let fileCanon = canonicalPath(fileURL)
            let fileRel = relativePathIfInsideRoot(fileURL) ?? fileURL.lastPathComponent
            if AgentContextSecretGuard.isSensitivePath(fileURL.path)
                || AgentContextSecretGuard.isSensitivePath(fileCanon)
                || AgentContextSecretGuard.isSensitivePath(fileRel) {
                continue
            }
            let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
            if vals?.isSymbolicLink == true { continue }
            if let fileSize = vals?.fileSize, fileSize > Self.maxEditableFileBytes { continue }
            let openTab = openTabs.first(where: { Self.canonicalPath($0.fileURL) == fileCanon })
            if openTab?.isReadOnlyLargeFile == true { continue }
            let bufferContent = openTab?.content
            guard let content = bufferContent ?? readTextWithEncodingFallback(from: fileURL) else { continue }
            let normalized = content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let lines = normalized.components(separatedBy: "\n")
            for (idx, lineText) in lines.enumerated() {
                let matched = caseSensitive
                    ? lineText.contains(trimmed)
                    : lineText.localizedCaseInsensitiveContains(trimmed)
                if matched {
                    hits.append((fileURL, idx + 1, lineText.trimmingCharacters(in: .whitespaces)))
                    if hits.count >= 150 { break }
                }
            }
            if hits.count >= 150 { break }
        }
        searchResults = hits
    }

    @discardableResult
    public func performWorkspaceReplace(query: String, replacement: String, caseSensitive: Bool = false) -> (filesUpdated: Int, replacements: Int) {
        guard !isApplyingAgentCheckpoint else { return (0, 0) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (0, 0) }
        var filesUpdated = 0
        var totalReplacements = 0
        let compareOpts: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        let rootCanon = canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        for fileURL in flattenFiles(in: fileTree) {
            let ext = fileURL.pathExtension.lowercased()
            guard !isArchiveOrBinaryExtension(ext) else { continue }
            var st = Darwin.stat()
            guard Darwin.lstat(fileURL.path, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                  st.st_size <= Int64(Self.maxEditableFileBytes) else {
                continue
            }
            let fileCanon = canonicalPath(fileURL)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let relCheck = relativePathIfInsideRoot(fileURL)
            if let relCheck,
               Self.hasSymlinkInRelativeChain(relCheck, under: rootURL) {
                continue
            }
            if AgentContextSecretGuard.isSensitivePath(fileURL.path)
                || AgentContextSecretGuard.isSensitivePath(fileCanon)
                || (relCheck.map { AgentContextSecretGuard.isSensitivePath($0) } ?? false) {
                continue
            }
            let openIdx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == fileCanon })
            if let openIdx, openTabs[openIdx].isReadOnlyLargeFile || openTabs[openIdx].requiresDiskReview {
                continue
            }
            guard let original = openIdx.map({ openTabs[$0].content }) ?? readTextWithEncodingFallback(from: fileURL) else { continue }
            guard original.utf8.count <= Self.maxEditableFileBytes else { continue }

            var countInFile = 0
            var searchStart = original.startIndex
            while let foundRange = original.range(of: trimmed, options: compareOpts, range: searchStart..<original.endIndex) {
                countInFile += 1
                searchStart = foundRange.upperBound
            }
            guard countInFile > 0 else { continue }

            let updatedText = original.replacingOccurrences(of: trimmed, with: replacement, options: compareOpts)
            guard updatedText.utf8.count <= Self.maxEditableFileBytes else { continue }

            if let openIdx {
                let tabID = openTabs[openIdx].id
                pendingAutoSaves[tabID]?.cancel()
                pendingAutoSaves[tabID] = nil
            }

            FileTimelineAndArchiveService.shared.recordSnapshot(for: fileURL, content: original, label: "Find & Replace")
            do {
                try syncFileChangeBackToExternalMirror(localFileURL: fileURL, content: updatedText)
                try TextFileTransaction.write(updatedText, to: fileURL)
            } catch {
                reportSaveError(error, at: fileURL)
                continue
            }

            if let openIdx {
                openTabs[openIdx].content = updatedText
                openTabs[openIdx].savedContent = updatedText
                openTabs[openIdx].isRecoveredDraft = false
                openTabs[openIdx].requiresDiskReview = false
                onAnyTabSavedWithURL?(fileURL, updatedText)
            }

            let rel = relativePath(for: fileURL)
            if !suppressOutboundSyncEvents && !rel.isEmpty {
                onWorkspaceMutation?(.upsertFile(relativePath: rel, content: updatedText))
            }
            filesUpdated += 1
            totalReplacements += countInFile
        }

        if filesUpdated > 0 {
            recomputeAllFileStatuses()
            onFileSavedOrChanged?()
            performWorkspaceSearch(query, caseSensitive: caseSensitive)
            statusBannerMessage = "Đã thay thế \(totalReplacements) vị trí trong \(filesUpdated) file."
        }
        return (filesUpdated, totalReplacements)
    }

    // MARK: - Two-Way PC Sync Inbound Operations (Zero Echo)
    public static func isSafeRelativeSyncPath(_ rel: String) -> Bool {
        guard AgentFilePatchEngine.isSafeRelativePath(rel),
              !ProjectFileAccess.hasProtectedSegment(rel) else {
            return false
        }
        let trimmed = rel.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { return false }
        let parts = trimmed.split(separator: "/").map(String.init)
        return !parts.contains("..") && !parts.contains(".") && !trimmed.contains("\\")
    }

    private func isSafeRelativeSyncPath(_ rel: String) -> Bool {
        Self.isSafeRelativeSyncPath(rel) && (try? ProjectFileAccess.target(rel, root: rootURL)) != nil
    }

    public func collectAllSyncableTextFiles(maxFileBytes: Int = 512_000) -> [String: String] {
        var result = snapshotCurrentDiskTextFiles(at: rootURL)
        for tab in openTabs {
            guard !tab.isReadOnlyLargeFile else { continue }
            let rel = relativePath(for: tab.fileURL)
            guard !rel.isEmpty, !isArchiveOrBinaryExtension(tab.fileURL.pathExtension.lowercased()) else { continue }
            if tab.content.utf8.count < maxFileBytes {
                result[rel] = tab.content
            }
        }
        return result
    }

    public func applyRemoteUpsert(relativePath rel: String, content: String, recordConflictTimeline: Bool = true) {
        if !applyingReviewedSync {
            stageSyncReview(operation: .upsert, path: rel, content: content)
            return
        }
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteUpsert(relativePath: rel, content: content, recordConflictTimeline: recordConflictTimeline) }
            return
        }
        guard isSafeRelativeSyncPath(rel) else { return }
        let targetURL = rootURL.appendingPathComponent(rel)
        let targetCanon = Self.canonicalPath(targetURL)
        let prevSuppression = suppressOutboundSyncEvents
        suppressOutboundSyncEvents = true
        defer { suppressOutboundSyncEvents = prevSuppression }

        if recordConflictTimeline {
            if let openIdx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }),
               openTabs[openIdx].isDirty,
               openTabs[openIdx].content != content {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: openTabs[openIdx].content, label: "PC Sync Conflict Backup")
            } else if let diskPrev = readTextWithEncodingFallback(from: targetURL), diskPrev != content {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: diskPrev, label: "PC Sync Before")
            }
        }

        do {
            try syncFileChangeBackToExternalMirror(localFileURL: targetURL, content: content)
            try TextFileTransaction.write(content, to: targetURL)
        } catch {
            reportSaveError(error, at: targetURL)
            return
        }
        deletedGhostContents.removeValue(forKey: rel)

        if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
            let clampedLoc = min(openTabs[idx].selectedRangeLocation, (content as NSString).length)
            pendingAutoSaves[openTabs[idx].id]?.cancel()
            pendingAutoSaves[openTabs[idx].id] = nil
            openTabs[idx].content = content
            openTabs[idx].savedContent = content
            openTabs[idx].isRecoveredDraft = false
            openTabs[idx].requiresDiskReview = false
            openTabs[idx].selectedRangeLocation = clampedLoc
            openTabs[idx].selectedRangeLength = 0
        }

        reloadTree()
        onFileSavedOrChanged?()
    }

    public func applyRemoteDelete(relativePath rel: String) {
        if !applyingReviewedSync {
            stageSyncReview(operation: .delete, path: rel)
            return
        }
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteDelete(relativePath: rel) }
            return
        }
        guard isSafeRelativeSyncPath(rel) else { return }
        let targetURL = rootURL.appendingPathComponent(rel)
        guard FileManager.default.fileExists(atPath: targetURL.path) else { return }
        let prevSuppression = suppressOutboundSyncEvents
        suppressOutboundSyncEvents = true
        defer { suppressOutboundSyncEvents = prevSuppression }
        deleteItem(at: targetURL)
    }

    public func applyRemoteRename(oldRelativePath: String, newRelativePath: String) {
        if !applyingReviewedSync {
            stageSyncReview(operation: .rename, path: oldRelativePath, newPath: newRelativePath)
            return
        }
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteRename(oldRelativePath: oldRelativePath, newRelativePath: newRelativePath) }
            return
        }
        guard isSafeRelativeSyncPath(oldRelativePath), isSafeRelativeSyncPath(newRelativePath) else { return }
        let srcURL = rootURL.appendingPathComponent(oldRelativePath)
        let dstURL = rootURL.appendingPathComponent(newRelativePath)
        guard FileManager.default.fileExists(atPath: srcURL.path) else { return }
        let prevSuppression = suppressOutboundSyncEvents
        suppressOutboundSyncEvents = true
        defer { suppressOutboundSyncEvents = prevSuppression }
        guard saveAllTabs() else { return }

        try? FileManager.default.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if Self.canonicalPath(srcURL.deletingLastPathComponent()) == Self.canonicalPath(dstURL.deletingLastPathComponent()) {
            renameItem(at: srcURL, to: dstURL.lastPathComponent)
        } else {
            let isDir = (try? srcURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let oldCanon = Self.canonicalPath(srcURL)
            let oldPrefix = oldCanon == "/" ? "/" : (oldCanon + "/")
            let oldTabCanons = openTabs.map { Self.canonicalPath($0.fileURL) }
            let oldClosedTabCanons = recentlyClosedTabs.map { Self.canonicalPath($0.fileURL) }
            do {
                let dstCanon = Self.canonicalPath(dstURL)
                if oldCanon == dstCanon { return }
                try TextFileTransaction.moveWithoutReplacing(from: srcURL, to: dstURL)
                let finalDstCanon = Self.canonicalPath(dstURL)
                rebaseFileProviderLinks(from: srcURL, to: dstURL)
                if isDir {
                    let oldBasePrefix = oldRelativePath + "/"
                    let baseKeys = baselineSnapshots.keys.filter { $0 == oldRelativePath || $0.hasPrefix(oldBasePrefix) }
                    for k in baseKeys {
                        if let val = baselineSnapshots.removeValue(forKey: k) {
                            let suffix = String(k.dropFirst(oldRelativePath.count))
                            baselineSnapshots[newRelativePath + suffix] = val
                        }
                    }
                    if !baseKeys.isEmpty { saveBaselineMeta() }

                    let ghostKeys = deletedGhostContents.keys.filter { $0 == oldRelativePath || $0.hasPrefix(oldBasePrefix) }
                    for k in ghostKeys {
                        if let val = deletedGhostContents.removeValue(forKey: k) {
                            let suffix = String(k.dropFirst(oldRelativePath.count))
                            deletedGhostContents[newRelativePath + suffix] = val
                        }
                    }
                    if !ghostKeys.isEmpty { saveDeletedGhostsMeta() }

                    let matchingExternalKeys = externalSingleFileURLs.keys.filter {
                        let keyCanon = Self.canonicalPath(URL(fileURLWithPath: $0))
                        return $0 == oldCanon || $0.hasPrefix(oldPrefix) || keyCanon == oldCanon || keyCanon.hasPrefix(oldPrefix)
                    }
                    for k in matchingExternalKeys {
                        if let entry = externalSingleFileURLs.removeValue(forKey: k) {
                            let baseKey = (k == oldCanon || k.hasPrefix(oldPrefix)) ? k : Self.canonicalPath(URL(fileURLWithPath: k))
                            let tail = String(baseKey.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            let newKey = tail.isEmpty ? finalDstCanon : Self.canonicalPath(dstURL.appendingPathComponent(tail))
                            externalSingleFileURLs[newKey] = entry
                        }
                    }

                    for idx in openTabs.indices {
                        let tPath = oldTabCanons[idx]
                        if tPath == oldCanon || tPath.hasPrefix(oldPrefix) {
                            let tail = String(tPath.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            let newTabURL = tail.isEmpty ? dstURL : dstURL.appendingPathComponent(tail)
                            let oldTab = openTabs[idx]
                            var updated = OpenTab(
                                fileURL: newTabURL,
                                content: oldTab.content,
                                languageOverride: oldTab.languageOverride,
                                isPinned: oldTab.isPinned
                            )
                            updated.savedContent = oldTab.savedContent
                            updated.selectedRangeLocation = oldTab.selectedRangeLocation
                            updated.selectedRangeLength = oldTab.selectedRangeLength
                            updated.isReadOnlyLargeFile = oldTab.isReadOnlyLargeFile
                            updated.isRecoveredDraft = oldTab.isRecoveredDraft
                            updated.recoveryDiskBaseline = oldTab.recoveryDiskBaseline
                            updated.requiresDiskReview = oldTab.requiresDiskReview
                            openTabs[idx] = updated
                            if activeTabID == oldTab.id { activeTabID = updated.id }
                        }
                    }
                    for idx in recentlyClosedTabs.indices {
                        let rPath = oldClosedTabCanons[idx]
                        if rPath == oldCanon || rPath.hasPrefix(oldPrefix) {
                            let tail = String(rPath.dropFirst(oldCanon.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            let newRecURL = tail.isEmpty ? dstURL : dstURL.appendingPathComponent(tail)
                            let oldRec = recentlyClosedTabs[idx]
                            recentlyClosedTabs[idx] = ClosedTabRecord(
                                fileURL: newRecURL,
                                content: oldRec.content,
                                languageOverride: oldRec.languageOverride,
                                isPinned: oldRec.isPinned,
                                selectedRangeLocation: oldRec.selectedRangeLocation,
                                isReadOnlyLargeFile: oldRec.isReadOnlyLargeFile
                            )
                        }
                    }
                } else {
                    if let baseVal = baselineSnapshots.removeValue(forKey: oldRelativePath) {
                        baselineSnapshots[newRelativePath] = baseVal
                        saveBaselineMeta()
                    }
                    if let ghostVal = deletedGhostContents.removeValue(forKey: oldRelativePath) {
                        deletedGhostContents[newRelativePath] = ghostVal
                        saveDeletedGhostsMeta()
                    }
                    if let entry = externalSingleFileURLs.removeValue(forKey: oldCanon) {
                        externalSingleFileURLs[finalDstCanon] = entry
                    }
                    if let oldIdx = openTabs.indices.first(where: { oldTabCanons[$0] == oldCanon }) {
                        let oldTab = openTabs[oldIdx]
                        var updated = OpenTab(
                            fileURL: dstURL,
                            content: oldTab.content,
                            languageOverride: oldTab.languageOverride,
                            isPinned: oldTab.isPinned
                        )
                        updated.savedContent = oldTab.savedContent
                        updated.selectedRangeLocation = oldTab.selectedRangeLocation
                        updated.selectedRangeLength = oldTab.selectedRangeLength
                        updated.isReadOnlyLargeFile = oldTab.isReadOnlyLargeFile
                        updated.isRecoveredDraft = oldTab.isRecoveredDraft
                        updated.recoveryDiskBaseline = oldTab.recoveryDiskBaseline
                        updated.requiresDiskReview = oldTab.requiresDiskReview
                        openTabs[oldIdx] = updated
                        if activeTabID == oldTab.id { activeTabID = updated.id }
                    }
                    for idx in recentlyClosedTabs.indices where oldClosedTabCanons[idx] == oldCanon {
                        let oldRec = recentlyClosedTabs[idx]
                        recentlyClosedTabs[idx] = ClosedTabRecord(
                            fileURL: dstURL,
                            content: oldRec.content,
                            languageOverride: oldRec.languageOverride,
                            isPinned: oldRec.isPinned,
                            selectedRangeLocation: oldRec.selectedRangeLocation,
                            isReadOnlyLargeFile: oldRec.isReadOnlyLargeFile
                        )
                    }
                }
                reloadTree()
                onFileSavedOrChanged?()
            } catch { reportSaveError(error, at: srcURL) }
        }
    }

    public func applyRemoteCreateDirectory(relativePath rel: String) {
        if !applyingReviewedSync {
            stageSyncReview(operation: .mkdir, path: rel)
            return
        }
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteCreateDirectory(relativePath: rel) }
            return
        }
        guard isSafeRelativeSyncPath(rel) else { return }
        let dirURL = rootURL.appendingPathComponent(rel, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        reloadTree()
    }

    public func applyRemoteFullSnapshot(_ files: [String: String]) {
        if !applyingReviewedSync {
            for path in files.keys.sorted() {
                stageSyncReview(operation: .upsert, path: path, content: files[path])
            }
            _ = flushEditorSession()
            return
        }
        if isApplyingAgentCheckpoint {
            deferredAgentMutations.append { [weak self] in self?.applyRemoteFullSnapshot(files) }
            return
        }
        let prevSuppression = suppressOutboundSyncEvents
        suppressOutboundSyncEvents = true
        defer { suppressOutboundSyncEvents = prevSuppression }

        for (rel, content) in files {
            guard isSafeRelativeSyncPath(rel) else { continue }
            let targetURL = rootURL.appendingPathComponent(rel)
            let targetCanon = Self.canonicalPath(targetURL)
            if let existing = openTabs.first(where: { Self.canonicalPath($0.fileURL) == targetCanon })?.content
                ?? readTextWithEncodingFallback(from: targetURL),
               existing != content {
                FileTimelineAndArchiveService.shared.recordSnapshot(for: targetURL, content: existing, label: "PC Sync Pull")
            }
            do {
                try syncFileChangeBackToExternalMirror(localFileURL: targetURL, content: content)
                try TextFileTransaction.write(content, to: targetURL)
            } catch {
                reportSaveError(error, at: targetURL)
                continue
            }
            if let idx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) {
                let clampedLoc = min(openTabs[idx].selectedRangeLocation, (content as NSString).length)
                pendingAutoSaves[openTabs[idx].id]?.cancel()
                pendingAutoSaves[openTabs[idx].id] = nil
                openTabs[idx].content = content
                openTabs[idx].savedContent = content
                openTabs[idx].selectedRangeLocation = clampedLoc
                openTabs[idx].selectedRangeLength = 0
            }
        }
        reloadTree()
        onFileSavedOrChanged?()
    }

    // MARK: - 1-Tap Project Starter Templates
    @discardableResult
    public func scaffoldStarterTemplate(kind: ProjectStarterKind) -> URL {
        guard saveAllTabs() else { return rootURL }
        let folderName = "\(kind.folderPrefix)_\(Int(Date().timeIntervalSince1970) % 10000)"
        let target = documentsDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let files: [String: String]
        switch kind {
        case .modernWebLanding:
            files = [
                "index.html": """
                <!DOCTYPE html>
                <html lang="vi">
                <head>
                  <meta charset="UTF-8" />
                  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
                  <title>\(folderName) - 3012 Live Web</title>
                  <link rel="stylesheet" href="styles.css" />
                </head>
                <body>
                  <main class="card">
                    <span class="tag">LIVE :5500</span>
                    <h1>\(folderName)</h1>
                    <p>Chỉnh sửa HTML/CSS/JS trong 3012 Mobile IDE và chia sẻ link ngay lập tức.</p>
                    <button id="actionBtn">Bấm thử tương tác</button>
                    <p id="statusText" class="muted"></p>
                  </main>
                  <script src="app.js"></script>
                </body>
                </html>
                """,
                "styles.css": """
                :root { color-scheme: dark; }
                * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
                body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #0f172a; color: #f8fafc; padding: 20px; }
                .card { max-width: 440px; width: 100%; background: #1e293b; border: 1px solid #334155; border-radius: 16px; padding: 24px; }
                .tag { display: inline-block; font-size: 11px; font-weight: 700; padding: 4px 10px; border-radius: 999px; background: #0284c7; color: #fff; }
                button { width: 100%; padding: 12px; border: 0; border-radius: 10px; background: #10b981; color: #052e16; font-weight: 700; font-size: 15px; cursor: pointer; }
                .muted { color: #94a3b8; font-size: 13px; min-height: 18px; }
                """,
                "app.js": """
                let clicks = 0;
                const btn = document.getElementById("actionBtn");
                const statusText = document.getElementById("statusText");
                if (btn && statusText) {
                  btn.addEventListener("click", () => {
                    clicks += 1;
                    statusText.textContent = `Đã tương tác ${clicks} lần lúc ${new Date().toLocaleTimeString()}`;
                    console.log("Interactive click:", clicks);
                  });
                }
                """
            ]
        case .cppCompetitive:
            files = [
                "main.cpp": """
                #include <bits/stdc++.h>
                using namespace std;

                int main() {
                    ios::sync_with_stdio(false);
                    cin.tie(nullptr);

                    int n;
                    if (!(cin >> n)) return 0;
                    vector<long long> a(n);
                    for (int i = 0; i < n; ++i) cin >> a[i];
                    sort(a.begin(), a.end());
                    for (int i = 0; i < n; ++i) {
                        if (i) cout << ' ';
                        cout << a[i];
                    }
                    cout << '\\n';
                    return 0;
                }
                """,
                "input.txt": "5\n42 7 19 88 3\n",
                "README.md": "# C++20 Competitive Programming\n\n- Bấm **Run** để chạy nhanh ~1-2s qua Smart Execution Router.\n- Dùng **Developer Tools -> CP Multi-Test Judge** để chấm nhiều test case tự động.\n"
            ]
        case .pythonAutomation:
            files = [
                "main.py": """
                import json
                from datetime import datetime

                def build_summary(items):
                    return {
                        "total": len(items),
                        "sum": sum(items),
                        "avg": round(sum(items) / max(1, len(items)), 2),
                        "timestamp": datetime.utcnow().isoformat() + "Z",
                    }

                if __name__ == "__main__":
                    sample = [12, 25, 38, 44, 51]
                    print(json.dumps(build_summary(sample), ensure_ascii=False, indent=2))
                """,
                "requirements.txt": "requests>=2.31.0\n",
                "README.md": "# Python Automation Starter\n\nChạy Python 3.12 ổn định trong 1 chạm không lỗi PID 1.\n"
            ]
        case .markdownDocs:
            files = [
                "README.md": """
                # Tài Liệu Hệ Thống & Sơ Đồ Mermaid

                ## Luồng Đồng Bộ 2 Chiều PC <-> Mobile
                ```mermaid
                sequenceDiagram
                    participant PC as VS Code / PC Folder
                    participant Relay as 3012-pc-sync (Wi-Fi / 4G)
                    participant App as 3012 iOS IDE
                    PC->>Relay: Save file (fs.watch)
                    Relay->>App: WebSocket JSON upsert
                    App-->>PC: Auto-Save Patch (2-Way)
                ```
                """,
                "NOTES.md": "# Ghi chú nhanh\n\n- Bấm nút Preview khi đang mở `.md` để render đầy đủ Markdown & Mermaid.\n"
            ]
        }

        for (rel, body) in files {
            let fileURL = target.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? body.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        switchWorkspaceFolder(to: target)
        return target
    }

    public func endAgentCheckpoint() {
        isApplyingAgentCheckpoint = false
        let pending = deferredAgentMutations
        deferredAgentMutations.removeAll()
        for mutation in pending { mutation() }
        scheduleEditorSession()
    }

    func finishCheckpointMutation(_ changes: [ProjectFileChange], restoring: Bool) {
        reloadOpenTabsFromDisk()
        for change in changes {
            guard let url = try? ProjectFileAccess.target(change.path, root: rootURL) else { continue }
            let content = restoring ? change.before : change.after
            do {
                if let content {
                    try syncFileChangeBackToExternalMirror(localFileURL: url, content: content)
                    onWorkspaceMutation?(.upsertFile(relativePath: change.path, content: content))
                    onAnyTabSavedWithURL?(url, content)
                } else {
                        onWorkspaceMutation?(.deleteItem(relativePath: change.path, isDirectory: false))
                }
            } catch { reportSaveError(error, at: url) }
        }
        reloadTree()
        if let change = changes.first(where: { (restoring ? $0.before : $0.after) != nil }),
           let url = try? ProjectFileAccess.target(change.path, root: rootURL) { openFile(at: url) }
        onFileSavedOrChanged?()
    }

    public func reloadTabFromDisk(at url: URL) {
        let targetCanon = Self.canonicalPath(url)
        guard let tabIdx = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == targetCanon }) else {
            return
        }
        let tabID = openTabs[tabIdx].id
        pendingAutoSaves[tabID]?.cancel()
        pendingAutoSaves[tabID] = nil

        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let ext = url.pathExtension.lowercased()
        guard !isArchiveOrBinaryExtension(ext) else { return }
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            return
        }

        if st.st_size > Int64(Self.maxEditableFileBytes) {
            let preview = readLargeFilePreview(from: url, byteLimit: 256 * 1024, totalBytes: Int(st.st_size))
            openTabs[tabIdx].isReadOnlyLargeFile = true
            openTabs[tabIdx].content = preview
            openTabs[tabIdx].savedContent = preview
            openTabs[tabIdx].isRecoveredDraft = false
            openTabs[tabIdx].requiresDiskReview = false
            openTabs[tabIdx].selectedRangeLocation = min(openTabs[tabIdx].selectedRangeLocation, (preview as NSString).length)
            openTabs[tabIdx].selectedRangeLength = 0
            return
        }

        guard let reloaded = readTextWithEncodingFallback(from: url) else { return }
        openTabs[tabIdx].isReadOnlyLargeFile = false
        openTabs[tabIdx].content = reloaded
        openTabs[tabIdx].savedContent = reloaded
        openTabs[tabIdx].isRecoveredDraft = false
        openTabs[tabIdx].requiresDiskReview = false
        openTabs[tabIdx].selectedRangeLocation = min(
            openTabs[tabIdx].selectedRangeLocation,
            (reloaded as NSString).length
        )
        openTabs[tabIdx].selectedRangeLength = 0
        updateSingleFileStatus(for: openTabs[tabIdx].fileURL, liveContent: reloaded)
    }

    public func reloadOpenTabsFromDisk() {
        let fm = FileManager.default
        var removedIDs: [URL] = []
        for i in openTabs.indices {
            let url = openTabs[i].fileURL
            if !fm.fileExists(atPath: url.path) {
                if !openTabs[i].isDirty {
                    removedIDs.append(openTabs[i].id)
                }
                continue
            }
            guard !openTabs[i].isDirty else { continue }
            let ext = url.pathExtension.lowercased()
            guard !isArchiveOrBinaryExtension(ext) else { continue }
            var st = Darwin.stat()
            guard Darwin.lstat(url.path, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                continue
            }
            if st.st_size > Int64(Self.maxEditableFileBytes) {
                let preview = readLargeFilePreview(from: url, byteLimit: 256 * 1024, totalBytes: Int(st.st_size))
                openTabs[i].isReadOnlyLargeFile = true
                openTabs[i].content = preview
                openTabs[i].savedContent = preview
                openTabs[i].isRecoveredDraft = false
                openTabs[i].requiresDiskReview = false
                openTabs[i].selectedRangeLocation = min(openTabs[i].selectedRangeLocation, (preview as NSString).length)
                openTabs[i].selectedRangeLength = 0
                continue
            }
            guard let text = readTextWithEncodingFallback(from: url) else { continue }
            let clampedLoc = min(openTabs[i].selectedRangeLocation, (text as NSString).length)
            openTabs[i].isReadOnlyLargeFile = false
            openTabs[i].content = text
            openTabs[i].savedContent = text
            openTabs[i].isRecoveredDraft = false
            openTabs[i].requiresDiskReview = false
            openTabs[i].selectedRangeLocation = clampedLoc
            openTabs[i].selectedRangeLength = 0
        }
        if !removedIDs.isEmpty {
            let removedSet = Set(removedIDs)
            openTabs.removeAll { removedSet.contains($0.id) }
            if let active = activeTabID, removedSet.contains(active) {
                activeTabID = openTabs.first?.id
            }
        }
        recomputeAllFileStatuses()
    }

    public func clearDeletedGhostEntry(relativePath: String) {
        if deletedGhostContents.removeValue(forKey: relativePath) != nil {
            saveDeletedGhostsMeta()
            recomputeAllFileStatuses()
        }
    }
}

extension WorkspaceManager {
    var editorSessionStorageKey: String { editorSessionKey }

    func syncBackupSummaries() -> [EditorSyncBackupSummary] {
        (try? continuityStore.backupSummaries()) ?? []
    }

    func exportLastSyncBackup(id: UUID? = nil) -> URL? {
        do {
            let item: EditorSyncReview
            if let id { item = try continuityStore.loadBackup(id) }
            else if let latest = try continuityStore.latestBackup() { item = latest }
            else { throw EditorContinuityFailure.invalid("Chưa có bản sao trước đồng bộ / No sync backup yet") }
            let folder = documentsDirectory.appendingPathComponent("SyncRecovery", isDirectory: true)
                .appendingPathComponent(item.id.uuidString + "-" + String(UUID().uuidString.prefix(8)), isDirectory: true)
            let diskFolder = folder.appendingPathComponent("Disk", isDirectory: true)
            let draftFolder = folder.appendingPathComponent("Drafts", isDirectory: true)
            try FileManager.default.createDirectory(at: diskFolder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: draftFolder, withIntermediateDirectories: true)
            for entry in item.disk.entries where entry.kind != .missing {
                let path = entry.path.isEmpty ? (entry.kind == .directory ? nil : URL(fileURLWithPath: item.path).lastPathComponent) : entry.path
                guard let path else { continue }
                let target = try ProjectFileAccess.target(path, root: diskFolder)
                if entry.kind == .directory { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true) }
                else if let data = entry.data {
                    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: target, options: .atomic)
                }
            }
            for buffer in item.buffers {
                let target = try ProjectFileAccess.target(buffer.path, root: draftFolder)
                try TextFileTransaction.write(buffer.text, to: target)
            }
            return folder
        } catch { syncReviewError = error.localizedDescription; return nil }
    }

    private func editorResource(_ url: URL) -> EditorResource {
        let std = url.standardizedFileURL
        if let cached = resourceCache[std] { return cached }
        let docs = documentsDirectory.standardizedFileURL.path
        let canonicalDocs = Self.canonicalPath(documentsDirectory)
        let canonical = Self.canonicalPath(std)
        let value: EditorResource
        if std.path == docs {
            value = EditorResource(documentsPath: "", externalURL: nil, bookmark: nil)
        } else if std.path.hasPrefix(docs + "/") {
            value = EditorResource(documentsPath: String(std.path.dropFirst(docs.count + 1)), externalURL: nil, bookmark: nil)
        } else if canonical == canonicalDocs {
            value = EditorResource(documentsPath: "", externalURL: nil, bookmark: nil)
        } else if canonical.hasPrefix(canonicalDocs + "/") {
            value = EditorResource(documentsPath: String(canonical.dropFirst(canonicalDocs.count + 1)), externalURL: nil, bookmark: nil)
        } else {
            value = EditorResource(documentsPath: nil, externalURL: std.absoluteString,
                bookmark: try? std.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil))
        }
        resourceCache[std] = value
        return value
    }

    private func resolveEditorResource(_ value: EditorResource, root: Bool = false) throws -> URL {
        if let path = value.documentsPath {
            return try EditorResource.documentsURL(path, base: documentsDirectory, allowRoot: root)
        }
        if let bookmark = value.bookmark {
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
            let scoped = url.startAccessingSecurityScopedResource()
            let key = Self.canonicalPath(url)
            if root {
                directScopedRootURL = url
                directRootHasSecurityScope = scoped
            } else if scoped {
                // A new picker/bookmark can carry a renewed grant for the same path.
                if let previous = externalSingleFileURLs[key], previous.hasScope {
                    previous.url.stopAccessingSecurityScopedResource()
                }
                externalSingleFileURLs[key] = (url, true)
            } else if externalSingleFileURLs[key] == nil {
                externalSingleFileURLs[key] = (url, false)
            }
            resourceCache[url.standardizedFileURL] = value
            return url
        }
        throw EditorContinuityFailure.invalid("Chọn lại file/thư mục ngoài trong Files / Reselect external file in Files")
    }

    private var editorSessionKey: String {
        let value = editorResource(rootURL)
        let identity = value.documentsPath.map { "documents/" + $0 } ?? ("external/" + (value.externalURL ?? ""))
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func editorSnapshot() throws -> EditorSessionSnapshot {
        let textTabs = openTabs.filter { !$0.isReadOnlyLargeFile && !isArchiveOrBinaryExtension($0.fileURL.pathExtension.lowercased()) }
        let tabs = textTabs.map { tab in
            EditorDraftTab(resource: editorResource(tab.fileURL), text: tab.content,
                baseline: tab.isRecoveredDraft ? tab.recoveryDiskBaseline : tab.savedContent,
                language: tab.languageOverride?.rawValue, pinned: tab.isPinned,
                cursor: tab.selectedRangeLocation, selection: tab.selectedRangeLength)
        }
        let snapshot = EditorSessionSnapshot(key: editorSessionKey, root: editorResource(rootURL),
            mirror: externalMirroredFolderURL.map { editorResource($0) }, tabs: tabs,
            activeIndex: textTabs.firstIndex(where: { $0.id == activeTabID }), reviews: syncReviews,
            externalReconnectRequired: continuityExternalReconnect,
            fileProviderLinks: fileProviderLinks)
        try snapshot.validate()
        return snapshot
    }

    private func scheduleEditorSession() {
        guard continuityReady, !continuityPaused, !isApplyingAgentCheckpoint else { return }
        guard continuityTask == nil else { return }
        let delay = max(0.15, 1 - Date().timeIntervalSince(continuityLastQueued))
        continuityTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard let self else { return }
            self.continuityTask = nil
            self.continuityLastQueued = Date()
            do {
                let snapshot = try self.editorSnapshot()
                self.continuityStore.enqueue(snapshot) { [weak self] error in
                    guard let error else { return }
                    Task { @MainActor [weak self] in self?.editorRecoveryMessage = error }
                }
            } catch { self.editorRecoveryMessage = error.localizedDescription }
        }
    }

    @discardableResult
    func flushEditorSession() -> Bool {
        continuityTask?.cancel()
        continuityTask = nil
        continuityLastQueued = Date()
        do { try continuityStore.save(editorSnapshot()); return true }
        catch { editorRecoveryMessage = error.localizedDescription; return false }
    }

    private func restoreLastEditorSession() -> Bool {
        do {
            guard let snapshot = try continuityStore.loadLast() else { return false }
            return restoreEditorSession(snapshot)
        } catch {
            editorRecoveryMessage = "Không đọc được phiên cũ; dữ liệu journal được giữ lại. / Previous session retained: " + error.localizedDescription
            return false
        }
    }

    private func restoreEditorSession(_ snapshot: EditorSessionSnapshot, reopenRoot: Bool = true) -> Bool {
        if reopenRoot, snapshot.root.documentsPath != nil, let resolved = try? resolveEditorResource(snapshot.root, root: true),
           (try? resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            rootURL = resolved
            workspaceDisplayName = resolved.lastPathComponent
        } else if reopenRoot {
            editorRecoveryMessage = "Không mở được thư mục cũ. Bản nháp vẫn được giữ; chọn lại thư mục ngoài trong Files."
        }
        if reopenRoot, snapshot.mirror != nil || snapshot.externalReconnectRequired == true {
            continuityExternalReconnect = true
            editorRecoveryMessage = "Đã giữ bản nháp/cache local. Ghi tự động về Files/iCloud đang tắt sau khôi phục; chọn lại từng file để mở bản ngoài riêng và đối chiếu trước."
        }
        loadOrInitializeBaseline(at: rootURL)
        reloadTree()
        syncReviews = snapshot.key == editorSessionKey ? snapshot.reviews : []
        fileProviderLinks = snapshot.key == editorSessionKey ? (snapshot.fileProviderLinks ?? []) : []
        fileProviderPreview = nil
        if !fileProviderLinks.isEmpty {
            editorRecoveryMessage = "Đã khôi phục liên kết Files/iCloud. Mở Đồng bộ Files để lấy preview mới trước khi nhận/gửi."
        }
        var restored: [OpenTab] = []
        for draft in snapshot.tabs {
            var target: URL
            var disk: String?
            var fallback = false
            do {
                guard draft.resource.documentsPath != nil else {
                    throw EditorContinuityFailure.invalid("External draft requires a local recovery copy")
                }
                target = try resolveEditorResource(draft.resource)
                let state = try EditorDiskSnapshot.capture(target)
                if !state.missing && state.text == nil { throw EditorContinuityFailure.invalid("Unreadable text file") }
                disk = state.text
            } catch {
                let name = URL(string: draft.resource.externalURL ?? "")?.lastPathComponent ?? "Recovered.txt"
                target = documentsDirectory.appendingPathComponent("RecoveredDrafts", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(name)
                disk = nil
                fallback = true
                editorRecoveryMessage = "Có file ngoài chưa được cấp quyền. Bản nháp mở thành bản sao local; chọn lại file gốc trong Files."
            }
            let value = EditorRecoveredText.choose(draft: draft, disk: disk)
            var tab = OpenTab(fileURL: target, content: value.text,
                languageOverride: draft.language.flatMap(CodeLanguage.init(rawValue:)), isPinned: draft.pinned)
            tab.savedContent = value.baseline ?? ""
            tab.isRecoveredDraft = value.dirty
            tab.recoveryDiskBaseline = fallback ? nil : value.baseline
            tab.requiresDiskReview = !fallback && value.needsReview
            let length = (tab.content as NSString).length
            tab.selectedRangeLocation = min(max(0, draft.cursor), length)
            tab.selectedRangeLength = min(max(0, draft.selection), length - tab.selectedRangeLocation)
            if !restored.contains(where: { $0.id == tab.id }) { restored.append(tab) }
        }
        openTabs = restored
        if let index = snapshot.activeIndex, restored.indices.contains(index) { activeTabID = restored[index].id }
        else { activeTabID = restored.first?.id }
        for tab in restored where tab.requiresDiskReview {
            stageRecoveryReview(tab)
        }
        if editorRecoveryMessage == nil {
            editorRecoveryMessage = "Đã khôi phục \(restored.count) tab, \(restored.filter(\.isRecoveredDraft).count) bản nháp. File gốc chưa bị ghi đè."
        }
        return true
    }

    private func reviewURL(_ item: EditorSyncReview) throws -> URL {
        if item.operation == .recovery, let resource = item.resource {
            return try resolveEditorResource(resource)
        }
        return try ProjectFileAccess.target(item.path, root: rootURL)
    }

    private func reviewBuffers(path: String, url: URL, recovery: Bool = false) -> [EditorReviewBuffer] {
        let canonical = Self.canonicalPath(url)
        let prefix = canonical == "/" ? "/" : (canonical + "/")
        return openTabs.filter { Self.canonicalPath($0.fileURL) == canonical || Self.canonicalPath($0.fileURL).hasPrefix(prefix) }.map { tab in
            EditorReviewBuffer(path: recovery ? path : relativePath(for: tab.fileURL), text: tab.content)
        }.sorted { $0.path < $1.path }
    }

    private func normalizeReviewedTabs(_ url: URL) throws {
        let canonical = Self.canonicalPath(url)
        let prefix = canonical == "/" ? "/" : (canonical + "/")
        for index in openTabs.indices {
            let old = openTabs[index]
            let path = Self.canonicalPath(old.fileURL)
            guard path == canonical || path.hasPrefix(prefix) else { continue }
            let target = try ProjectFileAccess.target(relativePath(for: old.fileURL), root: rootURL)
            guard target != old.fileURL else { continue }
            var replacement = OpenTab(fileURL: target, content: old.content, languageOverride: old.languageOverride, isPinned: old.isPinned)
            replacement.savedContent = old.savedContent
            replacement.selectedRangeLocation = old.selectedRangeLocation
            replacement.selectedRangeLength = old.selectedRangeLength
            replacement.isRecoveredDraft = old.isRecoveredDraft
            replacement.recoveryDiskBaseline = old.recoveryDiskBaseline
            replacement.requiresDiskReview = old.requiresDiskReview
            let targetKey = Self.canonicalPath(target)
            if let scoped = externalSingleFileURLs.removeValue(forKey: path)
                ?? (old.fileURL.path != path ? externalSingleFileURLs.removeValue(forKey: old.fileURL.path) : nil) {
                externalSingleFileURLs[targetKey] = scoped
            }
            pendingAutoSaves[old.id]?.cancel()
            pendingAutoSaves[old.id] = nil
            openTabs[index] = replacement
            if activeTabID == old.id { activeTabID = replacement.id }
        }
    }

    private func stageRecoveryReview(_ tab: OpenTab) {
        do {
            let disk = try EditorDiskSnapshot.capture(tab.fileURL)
            let resource = editorResource(tab.fileURL)
            syncReviews.removeAll { $0.operation == .recovery && $0.resource == resource }
            syncReviews.append(EditorSyncReview(source: "Khôi phục bản nháp / Disk recovery", operation: .recovery,
                path: tab.fileURL.lastPathComponent, resource: resource, incoming: disk.text, disk: disk,
                buffers: [EditorReviewBuffer(path: tab.fileURL.lastPathComponent, text: tab.content)]))
        } catch { syncReviewError = error.localizedDescription }
    }

    func stageSyncReview(operation: EditorSyncReview.Operation, path: String, newPath: String? = nil,
                         content: String? = nil, source: String = "PC Sync") {
        guard AgentFilePatchEngine.isSafeRelativePath(path),
              !ProjectFileAccess.hasProtectedSegment(path) else {
            syncReviewError = ProjectAgentFailure.invalidPath(path).localizedDescription
            return
        }
        if let newPath {
            guard AgentFilePatchEngine.isSafeRelativePath(newPath),
                  !ProjectFileAccess.hasProtectedSegment(newPath) else {
                syncReviewError = ProjectAgentFailure.invalidPath(newPath).localizedDescription
                return
            }
        }
        do {
            let url = try ProjectFileAccess.target(path, root: rootURL)
            let disk = try EditorDiskSnapshot.capture(url)
            let buffers = reviewBuffers(path: path, url: url)
            if operation == .upsert, disk.text == content, buffers.allSatisfy({ $0.text == content }) { return }
            if operation == .delete, disk.missing && buffers.isEmpty { return }
            if operation == .mkdir, disk.entries.first?.kind == .directory { return }
            let destination = try newPath.map { try EditorDiskSnapshot.capture(ProjectFileAccess.target($0, root: rootURL)) }
            let item = EditorSyncReview(source: source, origin: source == "PC Sync" ? incomingSyncOrigin : nil,
                operation: operation, path: path, newPath: newPath,
                incoming: content, disk: disk, destination: destination, buffers: buffers)
            let previous = syncReviews
            syncReviews.removeAll { $0.path == path && $0.source == source && $0.operation == operation }
            syncReviews.append(item)
            do { try editorSnapshot().validate() }
            catch { syncReviews = previous; throw error }
            statusBannerMessage = "Có thay đổi chờ duyệt / Incoming changes need review"
        } catch { syncReviewError = error.localizedDescription }
    }

    func refreshSyncReview(_ id: UUID) {
        guard let index = syncReviews.firstIndex(where: { $0.id == id }) else { return }
        do {
            let item = syncReviews[index]
            let url = try reviewURL(item)
            syncReviews[index].disk = try EditorDiskSnapshot.capture(url)
            syncReviews[index].buffers = reviewBuffers(path: item.path, url: url, recovery: item.operation == .recovery)
            if let path = item.newPath {
                syncReviews[index].destination = try EditorDiskSnapshot.capture(ProjectFileAccess.target(path, root: rootURL))
            }
            if item.operation == .recovery { syncReviews[index].incoming = syncReviews[index].disk.text }
            syncReviewError = nil
        } catch { syncReviewError = error.localizedDescription }
    }

    func keepLocalSyncReview(_ id: UUID) {
        guard let item = syncReviews.first(where: { $0.id == id }) else { return }
        do {
            if item.operation == .recovery {
                let url = try reviewURL(item)
                try item.validate(disk: EditorDiskSnapshot.capture(url), destination: nil,
                    buffers: reviewBuffers(path: item.path, url: url, recovery: true))
                try continuityStore.backup(item)
                if let index = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == Self.canonicalPath(url) }) {
                    openTabs[index].requiresDiskReview = false
                    openTabs[index].recoveryDiskBaseline = item.disk.text
                    openTabs[index].savedContent = item.disk.text ?? ""
                }
            }
            syncReviews.removeAll { $0.id == id }
            syncReviewError = nil
            _ = flushEditorSession()
        } catch { syncReviewError = error.localizedDescription }
    }

    func applySyncReview(_ id: UUID) async {
        guard !isApplyingAgentCheckpoint, !applyingReviewedSync,
              let item = syncReviews.first(where: { $0.id == id }) else { return }
        do {
            let key = editorSessionKey
            if item.source == "PC Sync" {
                guard let validateIncomingPCReview else { throw EditorContinuityFailure.invalid("Kết nối lại đúng PC để xác nhận bản nhận về.") }
                try await validateIncomingPCReview(item)
                guard editorSessionKey == key, syncReviews.contains(item), !isApplyingAgentCheckpoint else { throw EditorContinuityFailure.stale }
            }
            let url = try reviewURL(item)
            let destination = try item.newPath.map { try EditorDiskSnapshot.capture(ProjectFileAccess.target($0, root: rootURL)) }
            try item.validate(disk: EditorDiskSnapshot.capture(url), destination: destination,
                buffers: reviewBuffers(path: item.path, url: url, recovery: item.operation == .recovery))
            if item.operation == .rename, destination?.missing != true {
                throw EditorContinuityFailure.invalid("Đích đã tồn tại; giữ cả hai bản. Đổi tên hoa/thường bằng Explorer. / Destination exists.")
            }
            guard flushEditorSession() else { return }
            try continuityStore.backup(item)
            if item.operation != .recovery { try normalizeReviewedTabs(url) }
            applyingReviewedSync = true
            defer { applyingReviewedSync = false }
            switch item.operation {
            case .recovery:
                if let index = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == Self.canonicalPath(url) }) {
                    if let text = item.incoming {
                        openTabs[index].content = text
                        openTabs[index].savedContent = text
                        openTabs[index].isRecoveredDraft = false
                        openTabs[index].requiresDiskReview = false
                    } else {
                        let closedID = openTabs[index].id
                        openTabs.remove(at: index)
                        if activeTabID == closedID { activeTabID = openTabs.first?.id }
                    }
                }
            case .upsert:
                applyRemoteUpsert(relativePath: item.path, content: item.incoming ?? "")
                guard try EditorDiskSnapshot.capture(url).text == item.incoming else { throw EditorContinuityFailure.stale }
            case .delete:
                applyRemoteDelete(relativePath: item.path)
                guard !FileManager.default.fileExists(atPath: url.path) else { throw EditorContinuityFailure.stale }
            case .rename:
                guard let path = item.newPath else { throw EditorContinuityFailure.stale }
                applyRemoteRename(oldRelativePath: item.path, newRelativePath: path)
                let target = try ProjectFileAccess.target(path, root: rootURL)
                guard !FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: target.path) else { throw EditorContinuityFailure.stale }
            case .mkdir:
                applyRemoteCreateDirectory(relativePath: item.path)
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw EditorContinuityFailure.stale }
            }
            syncReviews.removeAll { $0.id == id }
            syncReviewError = nil
            statusBannerMessage = "Đã áp dụng thay đổi đã duyệt / Reviewed change applied"
            _ = flushEditorSession()
        } catch { syncReviewError = error.localizedDescription }
    }

    func discardPCReviewsAfterSending(paths: [String], origin: String) {
        syncReviews.removeAll { item in
            item.source == "PC Sync" && item.origin == origin && paths.contains {
                item.path == $0 || item.path.hasPrefix($0 + "/") || $0.hasPrefix(item.path + "/")
            }
        }
        _ = flushEditorSession()
    }

    private func registerFileProviderLink(local: URL, source: URL, folder: Bool = false) {
        do {
            guard editorResource(local).documentsPath != nil, Self.canonicalPath(local) != Self.canonicalPath(source) else {
                throw EditorContinuityFailure.invalid("Liên kết cần bản local riêng trong Documents.")
            }
            resourceCache[source.standardizedFileURL] = nil // Refresh bookmark after a new picker grant.
            let resource = editorResource(source)
            guard resource.bookmark != nil || resource.documentsPath != nil else {
                throw EditorContinuityFailure.invalid("Không lưu được quyền Files; chọn lại nguồn khi cần đồng bộ.")
            }
            let previous = fileProviderLinks
            if let index = fileProviderLinks.firstIndex(where: { $0.local == editorResource(local) && $0.isFolder == folder }) {
                let oldSource = fileProviderLinks[index].source
                fileProviderLinks[index].source = resource
                fileProviderLinks[index].relativePath = nil // Picker selected this item itself, not a child of its former folder.
                if folder {
                    for child in fileProviderLinks.indices where fileProviderLinks[child].source == oldSource && fileProviderLinks[child].relativePath != nil {
                        fileProviderLinks[child].source = resource
                    }
                }
            } else {
                fileProviderLinks.append(FileProviderLink(local: editorResource(local), source: resource, isFolder: folder))
            }
            do { try editorSnapshot().validate() } catch { fileProviderLinks = previous; throw error }
            fileProviderPreview = nil
            continuityExternalReconnect = false
            fileProviderMessage = "Đã liên kết Files/iCloud. Chưa ghi nguồn ngoài; lấy preview trước khi nhận/gửi."
        } catch { fileProviderMessage = error.localizedDescription }
    }

    private func ensureFileProviderChildLink(for local: URL) {
        guard !fileProviderLinks.contains(where: { !$0.isFolder && $0.local == editorResource(local) }) else { return }
        for folder in fileProviderLinks where folder.isFolder {
            guard let base = try? resolveEditorResource(folder.local, root: true) else { continue }
            let baseCanon = Self.canonicalPath(base)
            let prefix = baseCanon == "/" ? "/" : (baseCanon + "/")
            let path = Self.canonicalPath(local)
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            guard (try? ProjectFileAccess.target(relative, root: base)) != nil else { continue }
            let child = FileProviderLink(local: editorResource(local), source: folder.source, relativePath: relative)
            fileProviderLinks.append(child)
            do { try editorSnapshot().validate() }
            catch { fileProviderLinks.removeAll { $0.id == child.id }; fileProviderMessage = error.localizedDescription }
            return
        }
    }

    private func fileProviderURLs(_ link: FileProviderLink) throws -> (URL, URL) {
        let local = try resolveEditorResource(link.local, root: link.isFolder)
        let base = try resolveEditorResource(link.source, root: false)
        let source = try link.relativePath.map { try ProjectFileAccess.target($0, root: base) } ?? base
        return (local, source)
    }

    private func rebaseFileProviderLinks(from old: URL, to new: URL) {
        let path = Self.canonicalPath(old)
        let pathPrefix = path == "/" ? "/" : (path + "/")
        for index in fileProviderLinks.indices {
            guard let local = try? resolveEditorResource(fileProviderLinks[index].local, root: fileProviderLinks[index].isFolder) else { continue }
            let current = Self.canonicalPath(local)
            guard current == path || current.hasPrefix(pathPrefix) else { continue }
            let tail = String(current.dropFirst(path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            fileProviderLinks[index].local = editorResource(tail.isEmpty ? new : new.appendingPathComponent(tail))
        }
        fileProviderPreview = nil
    }

    private func fileProviderBuffer(_ url: URL) -> String? {
        openTabs.first { Self.canonicalPath($0.fileURL) == Self.canonicalPath(url) }?.content
    }

    func selectFileProviderSource(for id: UUID? = nil) {
        guard !fileProviderBusy, !isApplyingAgentCheckpoint else { return }
        let selected = id.flatMap { id in fileProviderLinks.first { $0.id == id } }
        guard let local = selected.flatMap({ try? resolveEditorResource($0.local, root: $0.isFolder) }) ?? activeTabID else {
            fileProviderMessage = "Mở một file local trước khi chọn nguồn gốc."
            return
        }
        let key = editorSessionKey
        NativeDocumentPickerPresenter.shared.presentResourcePicker(mode: selected?.isFolder == true ? .folder : .singleFile) { [weak self] resources in
            defer { for resource in resources where resource.hasSecurityScope { resource.url.stopAccessingSecurityScopedResource() } }
            guard let self, self.editorSessionKey == key, !self.fileProviderBusy,
                  let resource = resources.first, !resource.isTemporaryCopy else { return }
            self.registerFileProviderLink(local: local, source: resource.url, folder: selected?.isFolder == true)
            _ = self.flushEditorSession()
        }
    }

    func unlinkFileProvider(_ id: UUID) {
        guard !fileProviderBusy else { return }
        guard let link = fileProviderLinks.first(where: { $0.id == id }) else { return }
        // Folder children are also detached. Files on either side are untouched.
        fileProviderLinks.removeAll { $0.id == id || (link.isFolder && $0.source == link.source && $0.relativePath != nil) }
        fileProviderPreview = nil
        _ = flushEditorSession()
    }

    func scanFileProviderFolder(_ id: UUID) async {
        guard !fileProviderBusy, !isApplyingAgentCheckpoint, let link = fileProviderLinks.first(where: { $0.id == id && $0.isFolder }) else { return }
        fileProviderBusy = true
        defer { fileProviderBusy = false }
        let key = editorSessionKey
        do {
            let (local, source) = try fileProviderURLs(link)
            let paths = try await Task.detached(priority: .utility) { try FileProviderSyncIO.textPaths(local: local, external: source) }.value
            guard key == editorSessionKey, fileProviderLinks.contains(link) else { throw EditorContinuityFailure.stale }
            let old = fileProviderLinks
            for path in paths {
                let file = try ProjectFileAccess.target(path, root: local)
                if !fileProviderLinks.contains(where: { !$0.isFolder && $0.local == editorResource(file) }) {
                    fileProviderLinks.append(FileProviderLink(local: editorResource(file), source: link.source, relativePath: path))
                }
            }
            do { try editorSnapshot().validate() } catch { fileProviderLinks = old; throw error }
            fileProviderMessage = "Đã tìm \(paths.count) đường dẫn văn bản (≤1 MiB). Chọn từng file để đối chiếu; chưa ghi hai bên."
            _ = flushEditorSession()
        } catch { fileProviderMessage = error.localizedDescription }
    }

    func previewFileProvider(_ id: UUID) async {
        guard !fileProviderBusy, !isApplyingAgentCheckpoint, let link = fileProviderLinks.first(where: { $0.id == id && !$0.isFolder }) else { return }
        fileProviderBusy = true
        fileProviderPreview = nil
        defer { fileProviderBusy = false }
        let key = editorSessionKey
        do {
            let (local, source) = try fileProviderURLs(link)
            let buffer = fileProviderBuffer(local)
            let preview = try await Task.detached(priority: .utility) { try FileProviderSyncIO.preview(linkID: id, local: local, external: source, buffer: buffer) }.value
            guard key == editorSessionKey, fileProviderLinks.contains(link), FileProviderPreview.sameBuffer(fileProviderBuffer(local), buffer) else { throw EditorContinuityFailure.stale }
            fileProviderPreview = preview
            fileProviderMessage = preview.identical ? "Hai bản giống nhau." : "Hai bản khác nhau. Chọn chiều đồng bộ; không tự gộp hoặc ghi đè."
        } catch { fileProviderMessage = error.localizedDescription }
    }

    func applyFileProvider(_ direction: FileProviderDirection) async {
        guard !fileProviderBusy, !isApplyingAgentCheckpoint, let preview = fileProviderPreview,
              let link = fileProviderLinks.first(where: { $0.id == preview.linkID && !$0.isFolder }) else { return }
        fileProviderBusy = true
        isApplyingAgentCheckpoint = true // Freeze editor writes while coordinated IO is in flight.
        cancelPendingAutoSaves()
        defer { fileProviderBusy = false; endAgentCheckpoint() }
        do {
            let key = editorSessionKey
            let (local, source) = try fileProviderURLs(link)
            let buffer = fileProviderBuffer(local)
            guard FileProviderPreview.sameBuffer(buffer, preview.buffer), flushEditorSession() else { throw EditorContinuityFailure.stale }
            let backups = continuityStore
            try await Task.detached(priority: .utility) {
                try FileProviderSyncIO.apply(preview, direction: direction, local: local, external: source, buffer: buffer, backups: backups)
            }.value
            guard key == editorSessionKey, fileProviderLinks.contains(link) else { throw EditorContinuityFailure.stale }
            if direction == .receive {
                if let index = openTabs.firstIndex(where: { Self.canonicalPath($0.fileURL) == Self.canonicalPath(local) }) {
                    if let text = preview.external.text {
                        openTabs[index].content = text
                        openTabs[index].savedContent = text
                        openTabs[index].isRecoveredDraft = false
                        openTabs[index].requiresDiskReview = false
                        openTabs[index].selectedRangeLocation = min(openTabs[index].selectedRangeLocation, (text as NSString).length)
                        openTabs[index].selectedRangeLength = 0
                    } else {
                        let closedID = openTabs[index].id
                        openTabs.remove(at: index)
                        if activeTabID == closedID { activeTabID = openTabs.first?.id }
                    }
                }
                syncReviews.removeAll { $0.operation == .recovery && $0.resource == link.local }
                reloadTree()
                recomputeAllFileStatuses()
                onFileSavedOrChanged?()
            }
            fileProviderPreview = nil
            fileProviderMessage = direction == .send ? "Đã ghi và kiểm tra file gốc. iCloud upload do hệ thống thực hiện; chưa xác nhận đã lên cloud." : "Đã nhận bản Files/iCloud về local. Có bản sao hai bên trong lịch sử khôi phục."
            _ = flushEditorSession()
        } catch {
            fileProviderPreview = nil
            fileProviderMessage = error.localizedDescription
        }
    }
}
