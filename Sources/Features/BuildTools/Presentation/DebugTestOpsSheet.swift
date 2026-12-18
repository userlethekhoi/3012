import Darwin
import Foundation
import SwiftUI
import UIKit

private enum DebugTestOpsFileHelper {
    struct ScaffoldBaselines: Sendable {
        let bruteBefore: String?
        let genBefore: String?
    }

    static func readExistingUTF8TextAtomically(
        at url: URL,
        relativePath: String,
        maxBytes: Int = 2 * 1024 * 1024
    ) throws -> String? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            let openErr = errno
            if openErr == ENOENT {
                return nil
            }
            if openErr == ELOOP || openErr == EISDIR || openErr == ENOTDIR {
                throw ProjectAgentFailure.invalidPath(relativePath)
            }
            let posixDesc = NSError(domain: NSPOSIXErrorDomain, code: Int(openErr)).localizedDescription
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(openErr),
                userInfo: [NSLocalizedDescriptionKey: "Failed to open \(relativePath): \(posixDesc)"]
            )
        }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            let statErr = errno
            Darwin.close(fd)
            let posixDesc = NSError(domain: NSPOSIXErrorDomain, code: Int(statErr)).localizedDescription
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(statErr),
                userInfo: [NSLocalizedDescriptionKey: "Failed to inspect \(relativePath): \(posixDesc)"]
            )
        }

        let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
        guard fileType == UInt32(S_IFREG) else {
            Darwin.close(fd)
            throw ProjectAgentFailure.invalidPath(relativePath)
        }

        guard st.st_size >= 0 && st.st_size <= Int64(maxBytes) else {
            Darwin.close(fd)
            throw ProjectAgentFailure.limit("Text file exceeds \(maxBytes / (1024 * 1024)) MiB: \(url.lastPathComponent)")
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }

        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw ProjectAgentFailure.limit("Text file exceeds \(maxBytes / (1024 * 1024)) MiB or is binary: \(url.lastPathComponent)")
        }
        return text
    }

    static func utf16Offset(forOneBasedLine targetLine: Int, in text: String) -> Int {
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
}

public struct DebugTestOpsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var sshService: SSHWorkspaceService
    @ObservedObject var projectAgent: ProjectAgentService

    public var initialTab: Int
    public var onJumpToLocation: ((String, Int) -> Void)?

    private enum OpsTab: Int, CaseIterable {
        case dap = 0
        case tests = 1
        case logs = 2
        case cpStress = 3
    }

    private enum TestFilterKind: String, CaseIterable, Identifiable {
        case all
        case failed
        case passed
        case skipped

        var id: String { rawValue }
    }

    private enum LogInputMode: String, CaseIterable, Identifiable {
        case docker
        case journalctl
        case pm2
        case workspaceFile
        case offlinePaste

        var id: String { rawValue }

        var remoteSource: LogTailSourceKind? {
            switch self {
            case .docker: return .docker
            case .journalctl: return .journalctl
            case .pm2: return .pm2
            case .workspaceFile: return .workspaceFile
            case .offlinePaste: return nil
            }
        }

        var displayName: String {
            switch self {
            case .docker: return "Docker"
            case .journalctl: return "Journald"
            case .pm2: return "PM2"
            case .workspaceFile: return L10n.tr("Tệp Workspace", "Workspace File")
            case .offlinePaste: return L10n.tr("Dán Offline", "Offline Paste")
            }
        }
    }

    private struct ValidatedFileTarget {
        let relativePath: String
        let canonicalPath: String
        let url: URL
    }

    // Shared UI state
    @State private var selectedTab: OpsTab
    @State private var actionNotice: String? = nil
    @State private var errorNotice: String? = nil

    // Cached validation state (avoids repeated lstat / disk syscalls in body; actions always re-validate authoritatively)
    @State private var cachedActiveDebugPath: String? = nil
    @State private var cachedActiveDebugBlockReason: String? = nil
    @State private var cachedLogTargetValid: Bool = false
    @State private var cachedCPFastValid: Bool = false
    @State private var cachedCPBruteValid: Bool = false
    @State private var cachedCPGenValid: Bool = false

    // Tab 0 — DAP Debug (#21)
    @State private var breakpoints: [DAPBreakpoint] = []
    @State private var newBreakpointLineText: String = "1"
    @State private var newBreakpointCondition: String = ""
    @State private var debugLanguage: String = "python"
    @State private var isRunningDebug: Bool = false
    @State private var debugRunID: UInt64 = 0
    @State private var debugTask: Task<Void, Never>? = nil
    @State private var debugFrames: [DAPStackFrame] = []
    @State private var debugVariables: [DAPVariable] = []
    @State private var debugRawOutput: String = ""
    @State private var showDebugOfflinePaste: Bool = false
    @State private var debugOfflinePasteText: String = ""

    // Tab 1 — Tests & Coverage (#22)
    @State private var detectedFramework: TestFrameworkKind = .pytest
    @State private var selectedFramework: TestFrameworkKind = .pytest
    @State private var testWithCoverage: Bool = true
    @State private var isRunningTests: Bool = false
    @State private var rerunningTestID: String? = nil
    @State private var testRunID: UInt64 = 0
    @State private var testTask: Task<Void, Never>? = nil
    @State private var testSummary: TestSuiteSummary? = nil
    @State private var testFilter: TestFilterKind = .all
    @State private var filteredTestCases: [TestCaseResult] = []
    @State private var expandedFailedTestIDs: Set<String> = []
    @State private var coverageSummaries: [FileCoverageSummary] = []
    @State private var testRawOutput: String = ""
    @State private var showTestOfflinePaste: Bool = false
    @State private var testOfflineOutputPaste: String = ""
    @State private var testOfflineLCOVPaste: String = ""

    // Tab 2 — Live Log Tail (#23)
    @State private var logMode: LogInputMode = .docker
    @State private var logTargetInput: String = ""
    @State private var logTailLines: Int = 100
    @State private var isFetchingLogs: Bool = false
    @State private var logTailRunID: UInt64 = 0
    @State private var isAutoPollingLogs: Bool = false
    @State private var logPollTask: Task<Void, Never>? = nil
    @State private var logFetchTask: Task<Void, Never>? = nil
    @State private var logOfflinePasteText: String = ""
    @State private var allLogEntries: [StructuredLogEntry] = []
    @State private var filteredLogEntries: [StructuredLogEntry] = []
    @State private var selectedMinLogLevel: StructuredLogLevel? = nil
    @State private var logOnlyJSON: Bool = false
    @State private var logSearchQuery: String = ""
    @State private var expandedLogIDs: Set<Int> = []

    // Tab 3 — CP Stress (#24)
    @State private var cpLanguage: CPLanguage = .cpp
    @State private var cpFastPath: String = "main.cpp"
    @State private var cpBrutePath: String = "brute.cpp"
    @State private var cpGenPath: String = "gen.cpp"
    @State private var cpIterations: Int = 50
    @State private var isScaffoldingCP: Bool = false
    @State private var isRunningStress: Bool = false
    @State private var stressRunID: UInt64 = 0
    @State private var stressTask: Task<Void, Never>? = nil
    @State private var stressReport: CPStressTestReport? = nil
    @State private var stressRawOutput: String = ""
    @State private var showStressOfflinePaste: Bool = false
    @State private var stressOfflinePasteText: String = ""
    @State private var workspaceCandidateFiles: [String] = []

    private static let debugLanguageOptions: [(id: String, label: String)] = [
        ("python", "Python"),
        ("cpp", "C++"),
        ("c", "C"),
        ("node", "Node/JS")
    ]

    private static let tailLineChoices: [Int] = [50, 100, 200, 500]

    private static let filterLogLevels: [StructuredLogLevel?] = [
        nil, .debug, .info, .warn, .error, .fatal
    ]

    @MainActor
    public init(
        workspace: WorkspaceManager,
        sshService: SSHWorkspaceService,
        projectAgent: ProjectAgentService,
        initialTab: Int = 0,
        onJumpToLocation: ((String, Int) -> Void)? = nil
    ) {
        self.workspace = workspace
        self.sshService = sshService
        self.projectAgent = projectAgent
        self.initialTab = initialTab
        self.onJumpToLocation = onJumpToLocation
        self._selectedTab = State(initialValue: OpsTab(rawValue: initialTab) ?? .dap)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                Picker("Debug & Test Tab", selection: $selectedTab) {
                    Text("DAP").tag(OpsTab.dap)
                    Text(L10n.tr("Kiểm thử", "Tests")).tag(OpsTab.tests)
                    Text("Logs").tag(OpsTab.logs)
                    Text("CP Stress").tag(OpsTab.cpStress)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                if let notice = actionNotice {
                    statusBannerRow(text: notice, isError: false) {
                        actionNotice = nil
                    }
                }
                if let err = errorNotice {
                    statusBannerRow(text: err, isError: true) {
                        errorNotice = nil
                    }
                }

                Divider()

                switch selectedTab {
                case .dap:
                    dapDebugTab
                case .tests:
                    testExplorerTab
                case .logs:
                    liveLogTailTab
                case .cpStress:
                    cpStressTab
                }
            }
            .navigationTitle(L10n.tr("Gỡ lỗi, Kiểm thử & Vận hành", "Debug, Tests & Ops"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        cancelActiveRemoteTasks(clearRemoteOutputs: false)
                        dismiss()
                    }
                }
            }
            .onAppear {
                bootstrapWorkspaceContext()
            }
            .onDisappear {
                cancelActiveRemoteTasks(clearRemoteOutputs: false)
            }
            .onChange(of: selectedTab) { newTab in
                if newTab != .logs {
                    stopLogAutoPolling()
                }
                refreshValidationCaches()
            }
            .onChange(of: sshService.connectionEpoch) { _ in
                cancelActiveRemoteTasks(clearRemoteOutputs: true)
                refreshValidationCaches()
            }
            .onChange(of: sshService.activeMountedRemoteProjectPath) { _ in
                refreshValidationCaches()
            }
            .onChange(of: workspace.rootURL) { _ in
                cancelActiveRemoteTasks(clearRemoteOutputs: true)
                actionNotice = nil
                errorNotice = nil
                breakpoints = []
                bootstrapWorkspaceContext()
            }
            .onChange(of: workspace.activeTabID) { _ in
                seedDebugLanguageFromActiveTab()
                seedCPFastPathFromActiveTabIfEmpty()
                refreshValidationCaches()
            }
            .onChange(of: workspace.openTabs.count) { _ in
                refreshValidationCaches()
            }
            .onChange(of: testFilter) { _ in
                recomputeFilteredTestCases()
            }
            .onChange(of: selectedMinLogLevel) { _ in
                recomputeFilteredLogs()
            }
            .onChange(of: logOnlyJSON) { _ in
                recomputeFilteredLogs()
            }
            .onChange(of: logSearchQuery) { _ in
                recomputeFilteredLogs()
            }
            .onChange(of: logMode) { newMode in
                if newMode == .offlinePaste {
                    stopLogAutoPolling()
                }
                refreshValidationCaches()
            }
            .onChange(of: logTargetInput) { _ in
                refreshValidationCaches()
            }
            .onChange(of: isAutoPollingLogs) { enabled in
                if enabled {
                    startLogAutoPolling()
                } else {
                    stopLogAutoPolling()
                }
            }
            .onChange(of: cpLanguage) { newLang in
                updateDefaultCPPaths(for: newLang)
                refreshValidationCaches()
            }
            .onChange(of: cpFastPath) { _ in
                refreshValidationCaches()
            }
            .onChange(of: cpBrutePath) { _ in
                refreshValidationCaches()
            }
            .onChange(of: cpGenPath) { _ in
                refreshValidationCaches()
            }
        }
    }

    // MARK: - Shared Security, Symlink & Workspace Guards

    private static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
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

    private static func containsControlOrNewline(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || v == 0x85 || v == 0x2028 || v == 0x2029 {
                return true
            }
        }
        return false
    }

    private static func isSSHErrorOutput(_ output: String) -> Bool {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[SSH Error]") || trimmed.hasPrefix("Chưa kết nối SSH")
    }

    private static func canonicalPathResolvingDeepestAncestor(_ url: URL) -> String {
        var ancestor = url
        var suffix: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            suffix.insert(ancestor.lastPathComponent, at: 0)
            let parent = ancestor.deletingLastPathComponent()
            if parent.path == ancestor.path { break }
            ancestor = parent
        }
        var resolved = WorkspaceManager.canonicalPath(ancestor)
        for comp in suffix {
            resolved = resolved == "/" ? "/\(comp)" : "\(resolved)/\(comp)"
        }
        return resolved
    }

    private var boundRemoteDirectory: String? {
        guard sshService.isConnected,
              let remoteDir = sshService.remoteDirectoryBound(to: workspace.rootURL),
              !remoteDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return remoteDir
    }

    private func validatedRelativeTarget(_ rawRelative: String) -> ValidatedFileTarget? {
        let trimmed = rawRelative.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !Self.containsControlOrNewline(trimmed) else { return nil }
        var normalized = trimmed
        while normalized.hasPrefix("./") {
            normalized = String(normalized.dropFirst(2))
        }
        guard !normalized.isEmpty,
              AgentFilePatchEngine.isSafeRelativePath(normalized),
              !AgentContextSecretGuard.isSensitivePath(normalized) else {
            return nil
        }
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return nil
        }
        guard !Self.hasSymlinkInRelativeChain(normalized, under: workspace.rootURL) else {
            return nil
        }
        guard let targetURL = try? ProjectFileAccess.target(normalized, root: workspace.rootURL),
              !Self.isSymbolicLinkViaLstat(targetURL.path) else {
            return nil
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = Self.canonicalPathResolvingDeepestAncestor(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else { return nil }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard resolvedRel == normalized else { return nil }
        guard !AgentContextSecretGuard.isSensitivePath(targetURL.path),
              !AgentContextSecretGuard.isSensitivePath(targetCanon),
              !AgentContextSecretGuard.isSensitivePath(resolvedRel) else {
            return nil
        }
        return ValidatedFileTarget(relativePath: resolvedRel, canonicalPath: targetCanon, url: targetURL)
    }

    private func validatedActiveTabForDebug() -> (tab: OpenTab, target: ValidatedFileTarget)? {
        guard let tab = workspace.activeTab else { return nil }
        guard !tab.isReadOnlyLargeFile, !tab.requiresDiskReview else { return nil }
        guard !Self.isSymbolicLinkViaLstat(tab.fileURL.path) else { return nil }
        guard let rel = workspace.relativePathIfInsideRoot(tab.fileURL),
              let target = validatedRelativeTarget(rel) else {
            return nil
        }
        guard WorkspaceManager.canonicalPath(tab.fileURL) == target.canonicalPath else {
            return nil
        }
        return (tab: tab, target: target)
    }

    private func computeActiveTabDebugBlockReason() -> String? {
        guard let tab = workspace.activeTab else {
            return L10n.tr("Chưa mở tệp mã nguồn nào trong trình soạn thảo.", "No active file open in the editor.")
        }
        if tab.isReadOnlyLargeFile || tab.requiresDiskReview {
            return L10n.tr(
                "Tệp đang ở chế độ chỉ đọc cỡ lớn hoặc chờ duyệt khôi phục đĩa.",
                "Active tab is a read-only large file or requires disk review."
            )
        }
        if Self.isSymbolicLinkViaLstat(tab.fileURL.path) {
            return L10n.tr(
                "Từ chối gỡ lỗi tệp là liên kết tượng trưng (symlink).",
                "Refused to debug a symbolic link file."
            )
        }
        guard let rel = workspace.relativePathIfInsideRoot(tab.fileURL) else {
            return L10n.tr(
                "Tệp hiện tại nằm ngoài thư mục gốc workspace.",
                "Active file lies outside the canonical workspace root."
            )
        }
        if AgentContextSecretGuard.isSensitivePath(rel)
            || AgentContextSecretGuard.isSensitivePath(tab.fileURL.path)
            || AgentContextSecretGuard.isSensitivePath(WorkspaceManager.canonicalPath(tab.fileURL)) {
            return L10n.tr(
                "SecretGuard chặn gỡ lỗi hoặc đặt breakpoint trên tệp nhạy cảm.",
                "SecretGuard blocks debugging or setting breakpoints on sensitive files."
            )
        }
        if validatedRelativeTarget(rel) == nil {
            return L10n.tr(
                "Đường dẫn tệp không hợp lệ hoặc đi qua symlink.",
                "File path is unsafe or traverses a symbolic link."
            )
        }
        return nil
    }

    private func refreshValidationCaches() {
        if let active = validatedActiveTabForDebug() {
            cachedActiveDebugPath = active.target.relativePath
            cachedActiveDebugBlockReason = nil
        } else {
            cachedActiveDebugPath = nil
            cachedActiveDebugBlockReason = computeActiveTabDebugBlockReason()
        }

        let trimmedLogTarget = logTargetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if logMode == .offlinePaste || !sshService.isConnected || trimmedLogTarget.isEmpty {
            cachedLogTargetValid = false
        } else if logMode == .workspaceFile {
            cachedLogTargetValid = boundRemoteDirectory != nil && validatedRelativeTarget(trimmedLogTarget) != nil
        } else {
            cachedLogTargetValid = StructuredLogParserCore.isValidServiceOrContainerName(trimmedLogTarget)
        }

        cachedCPFastValid = validatedRelativeTarget(cpFastPath) != nil
        cachedCPBruteValid = validatedRelativeTarget(cpBrutePath) != nil
        cachedCPGenValid = validatedRelativeTarget(cpGenPath) != nil
    }

    private func safeJumpToWorkspaceLocation(rawPath: String?, line: Int) {
        guard let rawPath else { return }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var candidateRel = trimmed
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        if candidateRel.hasPrefix(rootPrefix) {
            candidateRel = String(candidateRel.dropFirst(rootPrefix.count))
        }
        if let remoteDir = boundRemoteDirectory {
            let cleanRemote = remoteDir.hasSuffix("/") ? remoteDir : remoteDir + "/"
            if candidateRel.hasPrefix(cleanRemote) {
                candidateRel = String(candidateRel.dropFirst(cleanRemote.count))
            }
        }

        var isDir: ObjCBool = false
        guard let validated = validatedRelativeTarget(candidateRel),
              FileManager.default.fileExists(atPath: validated.url.path, isDirectory: &isDir),
              !isDir.boolValue else {
            errorNotice = L10n.tr(
                "Không thể nhảy tới vị trí ngoài workspace, thư mục, symlink hoặc tệp nhạy cảm: \(trimmed)",
                "Refused to jump to a directory, path outside the workspace, symbolic link, or sensitive file: \(trimmed)"
            )
            return
        }
        let targetLine = max(1, line)
        actionNotice = L10n.tr(
            "Đã nhảy tới \(validated.relativePath):\(targetLine)",
            "Jumped to \(validated.relativePath):\(targetLine)"
        )
        if let onJumpToLocation {
            onJumpToLocation(validated.relativePath, targetLine)
            dismiss()
            return
        }
        workspace.openFile(at: validated.url)
        if let tab = workspace.activeTab,
           WorkspaceManager.canonicalPath(tab.fileURL).lowercased() == validated.canonicalPath.lowercased() {
            let offset = DebugTestOpsFileHelper.utf16Offset(forOneBasedLine: targetLine, in: tab.content)
            workspace.updateSelectionOnly(NSRange(location: offset, length: 0))
        }
        dismiss()
    }

    private func cancelActiveRemoteTasks(clearRemoteOutputs: Bool) {
        stopLogAutoPolling()
        debugTask?.cancel()
        debugTask = nil
        testTask?.cancel()
        testTask = nil
        logFetchTask?.cancel()
        logFetchTask = nil
        stressTask?.cancel()
        stressTask = nil

        debugRunID &+= 1
        testRunID &+= 1
        logTailRunID &+= 1
        stressRunID &+= 1

        isRunningDebug = false
        isRunningTests = false
        rerunningTestID = nil
        isFetchingLogs = false
        isRunningStress = false

        if clearRemoteOutputs {
            debugFrames = []
            debugVariables = []
            debugRawOutput = ""
            testSummary = nil
            filteredTestCases = []
            expandedFailedTestIDs = []
            coverageSummaries = []
            testRawOutput = ""
            allLogEntries = []
            filteredLogEntries = []
            expandedLogIDs = []
            stressReport = nil
            stressRawOutput = ""
        }
    }

    // MARK: - Bootstrap & State Caching Helpers

    private func bootstrapWorkspaceContext() {
        refreshWorkspaceCandidateFiles()
        let detected = TestExplorerCore.detectFramework(workspaceFileNames: workspaceCandidateFiles)
        detectedFramework = detected
        selectedFramework = detected
        seedDebugLanguageFromActiveTab()
        seedCPFastPathFromActiveTabIfEmpty()
        recomputeFilteredTestCases()
        recomputeFilteredLogs()
        refreshValidationCaches()
    }

    private func refreshWorkspaceCandidateFiles() {
        let urls = workspace.flattenFiles(in: workspace.fileTree)
        var safePaths: [String] = []
        safePaths.reserveCapacity(min(urls.count, 250))
        for url in urls.prefix(400) {
            guard !Self.isSymbolicLinkViaLstat(url.path),
                  let rel = workspace.relativePathIfInsideRoot(url),
                  validatedRelativeTarget(rel) != nil else {
                continue
            }
            safePaths.append(rel)
            if safePaths.count >= 250 { break }
        }
        workspaceCandidateFiles = safePaths.sorted()
    }

    private func seedDebugLanguageFromActiveTab() {
        guard let active = validatedActiveTabForDebug() else { return }
        let ext = (active.target.relativePath as NSString).pathExtension.lowercased()
        switch ext {
        case "py": debugLanguage = "python"
        case "cpp", "cc", "cxx", "hpp": debugLanguage = "cpp"
        case "c", "h": debugLanguage = "c"
        case "js", "mjs", "cjs", "ts": debugLanguage = "node"
        default: break
        }
    }

    private func seedCPFastPathFromActiveTabIfEmpty() {
        guard let active = validatedActiveTabForDebug() else { return }
        let activeRel = active.target.relativePath
        let activeLower = activeRel.lowercased()
        let bruteLower = cpBrutePath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let genLower = cpGenPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if activeLower == bruteLower || activeLower == genLower {
            return
        }

        let currentFast = cpFastPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultFastNames: Set<String> = ["main.cpp", "main.c", "main.py"]
        let shouldReplaceFast: Bool
        if currentFast.isEmpty {
            shouldReplaceFast = true
        } else if defaultFastNames.contains(currentFast.lowercased()) {
            let existingURL = workspace.rootURL.appendingPathComponent(currentFast)
            shouldReplaceFast = !FileManager.default.fileExists(atPath: existingURL.path)
        } else {
            shouldReplaceFast = false
        }
        guard shouldReplaceFast else { return }

        let ext = (activeRel as NSString).pathExtension.lowercased()
        if ext == "cpp" || ext == "cc" || ext == "cxx" {
            cpLanguage = .cpp
            cpFastPath = activeRel
        } else if ext == "c" {
            cpLanguage = .c
            cpFastPath = activeRel
        } else if ext == "py" {
            cpLanguage = .python
            cpFastPath = activeRel
        }
    }

    private func updateDefaultCPPaths(for lang: CPLanguage) {
        let ext = lang.fileExtension
        let defaultFastNames: Set<String> = ["", "main.cpp", "main.c", "main.py"]
        let defaultBruteNames: Set<String> = ["", "brute.cpp", "brute.c", "brute.py"]
        let defaultGenNames: Set<String> = ["", "gen.cpp", "gen.c", "gen.py"]

        if defaultFastNames.contains(cpFastPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            cpFastPath = "main.\(ext)"
        }
        if defaultBruteNames.contains(cpBrutePath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            cpBrutePath = "brute.\(ext)"
        }
        if defaultGenNames.contains(cpGenPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            cpGenPath = "gen.\(ext)"
        }
    }

    private func recomputeFilteredTestCases() {
        guard let summary = testSummary else {
            filteredTestCases = []
            return
        }
        switch testFilter {
        case .all:
            filteredTestCases = summary.cases
        case .failed:
            filteredTestCases = summary.cases.filter { $0.outcome == .failed }
        case .passed:
            filteredTestCases = summary.cases.filter { $0.outcome == .passed }
        case .skipped:
            filteredTestCases = summary.cases.filter { $0.outcome == .skipped }
        }
    }

    private func recomputeFilteredLogs() {
        filteredLogEntries = StructuredLogParserCore.filter(
            allLogEntries,
            minLevel: selectedMinLogLevel,
            searchQuery: logSearchQuery,
            onlyJSON: logOnlyJSON
        )
    }

    private func statusBannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? .red : .green)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(3)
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

    // MARK: - Tab 0: Visual Debugging (DAP) (#21)

    @ViewBuilder
    private var dapDebugTab: some View {
        let hasSSHMount = boundRemoteDirectory != nil

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Active file & SSH status card
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "ant.fill")
                            .foregroundColor(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Phiên gỡ lỗi DAP / Remote Snapshot", "DAP & Remote Debug Snapshot"))
                                .font(.system(size: 13.5, weight: .semibold))
                            if let activePath = cachedActiveDebugPath {
                                Text(activePath)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundColor(.blue)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            } else if let blockReason = cachedActiveDebugBlockReason {
                                Text(blockReason)
                                    .font(.caption)
                                    .foregroundColor(.orange)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                    }

                    Picker(L10n.tr("Ngôn ngữ", "Language"), selection: $debugLanguage) {
                        ForEach(Self.debugLanguageOptions, id: \.id) { opt in
                            Text(opt.label).tag(opt.id)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        Button {
                            debugTask?.cancel()
                            debugTask = Task { @MainActor in
                                await runRemoteDebugSnapshot()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isRunningDebug {
                                    ProgressView()
                                } else {
                                    Image(systemName: "play.fill")
                                }
                                Text(L10n.tr("Chụp Debug qua SSH", "Run Remote Debug Snapshot"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningDebug || cachedActiveDebugPath == nil || !hasSSHMount)

                        Button {
                            showDebugOfflinePaste.toggle()
                        } label: {
                            Label(L10n.tr("Offline", "Offline"), systemImage: "doc.text")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    if !hasSSHMount {
                        Text(L10n.tr(
                            "Mount workspace qua SSH VPS để chạy gỡ lỗi từ xa, hoặc dùng chế độ dán Offline DAP/GDB.",
                            "Mount this workspace via SSH VPS for remote debugging, or use Offline DAP/GDB Inspector."
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Breakpoints card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(
                            L10n.tr("Điểm dừng (\(breakpoints.count))", "Breakpoints (\(breakpoints.count))"),
                            systemImage: "circle.fill"
                        )
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.red)
                        Spacer()
                        if !breakpoints.isEmpty {
                            Button(L10n.tr("Xóa hết", "Clear")) {
                                breakpoints = []
                            }
                            .font(.caption)
                            .foregroundColor(.red)
                        }
                    }

                    HStack(spacing: 8) {
                        TextField(L10n.tr("Dòng", "Line"), text: $newBreakpointLineText)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                            .frame(width: 72)

                        TextField(L10n.tr("Điều kiện (tùy chọn, vd: i == 5)", "Condition (optional, e.g. i == 5)"), text: $newBreakpointCondition)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)

                        Button {
                            addBreakpointForActiveFile()
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 20))
                        }
                        .disabled(cachedActiveDebugPath == nil)
                    }

                    if breakpoints.isEmpty {
                        Text(L10n.tr("Chưa đặt breakpoint nào. Nếu để trống sẽ dừng ở đầu hàm chính.", "No breakpoints configured. If empty, debug snapshot stops at entry."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(breakpoints) { bp in
                            HStack(spacing: 8) {
                                Button {
                                    toggleBreakpoint(bp)
                                } label: {
                                    Image(systemName: bp.enabled ? "circle.fill" : "minus.circle.fill")
                                        .foregroundColor(bp.enabled ? .red : .secondary)
                                        .font(.system(size: 13))
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(bp.relativePath):\(bp.line)")
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundColor(bp.enabled ? .primary : .secondary)
                                    if let cond = bp.condition, !cond.isEmpty {
                                        Text("if \(cond)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(.orange)
                                    }
                                }

                                Spacer()

                                Button {
                                    safeJumpToWorkspaceLocation(rawPath: bp.relativePath, line: bp.line)
                                } label: {
                                    Image(systemName: "arrow.right.circle.fill")
                                        .foregroundColor(.blue)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    removeBreakpoint(bp)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Offline DAP / GDB Output Inspector
                if showDebugOfflinePaste {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("Dán gói DAP Frame / JSON hoặc kết quả GDB", "Paste DAP Frames / JSON or GDB Output"))
                            .font(.system(size: 13, weight: .semibold))

                        TextEditor(text: $debugOfflinePasteText)
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(minHeight: 96, maxHeight: 150)
                            .padding(4)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        HStack {
                            Button {
                                parseOfflineDebugPaste()
                            } label: {
                                Label(L10n.tr("Phân tích Snapshot", "Inspect Snapshot"), systemImage: "magnifyingglass")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(debugOfflinePasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Button(L10n.tr("Xóa", "Clear")) {
                                debugOfflinePasteText = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Call Stack Card
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        L10n.tr("Ngăn xếp lời gọi (\(debugFrames.count))", "Call Stack (\(debugFrames.count))"),
                        systemImage: "list.bullet.rectangle"
                    )
                    .font(.system(size: 13.5, weight: .semibold))

                    if debugFrames.isEmpty {
                        Text(L10n.tr("Chưa có khung ngăn xếp nào.", "No stack frames captured yet."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(debugFrames.enumerated()), id: \.offset) { _, frame in
                            Button {
                                safeJumpToWorkspaceLocation(rawPath: frame.sourcePath, line: frame.line)
                            } label: {
                                HStack(spacing: 8) {
                                    Text("#\(frame.id)")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundColor(.blue)
                                        .frame(width: 28, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(frame.name)
                                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        if let src = frame.sourcePath {
                                            Text("\(src):\(frame.line)")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    Spacer()
                                    if frame.sourcePath != nil {
                                        Image(systemName: "arrow.right.circle.fill")
                                            .font(.system(size: 13))
                                            .foregroundColor(.blue)
                                    }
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

                // Local Variables Card
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        L10n.tr("Biến cục bộ (\(debugVariables.count))", "Local Variables (\(debugVariables.count))"),
                        systemImage: "slider.horizontal.3"
                    )
                    .font(.system(size: 13.5, weight: .semibold))

                    if debugVariables.isEmpty {
                        Text(L10n.tr("Chưa có biến cục bộ nào.", "No local variables captured yet."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(debugVariables.enumerated()), id: \.offset) { _, variable in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(variable.name)
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundColor(.purple)
                                    if let typeName = variable.typeName, !typeName.isEmpty {
                                        Text(typeName)
                                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.blue.opacity(0.14))
                                            .foregroundColor(.blue)
                                            .clipShape(Capsule())
                                    }
                                    Spacer()
                                }
                                Text(variable.value)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .textSelection(.enabled)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if !debugRawOutput.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Nhật ký Debug gốc", "Raw Debug Output"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(String(debugRawOutput.prefix(6000)))
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(8)
                        }
                        .frame(maxHeight: 140)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
            }
            .padding(12)
        }
    }

    private func addBreakpointForActiveFile() {
        guard let active = validatedActiveTabForDebug() else {
            errorNotice = computeActiveTabDebugBlockReason() ?? L10n.tr("Không thể đặt breakpoint cho tệp này.", "Cannot add breakpoint for this file.")
            refreshValidationCaches()
            return
        }
        guard let parsedLine = Int(newBreakpointLineText.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsedLine >= 1 else {
            errorNotice = L10n.tr("Số dòng breakpoint phải >= 1.", "Breakpoint line number must be >= 1.")
            return
        }
        guard DAPProtocolCore.isSafeBreakpointCondition(newBreakpointCondition) else {
            errorNotice = L10n.tr(
                "Điều kiện breakpoint không an toàn (chặn ký tự điều khiển, ;, $, backtick hoặc hàm thực thi).",
                "Unsafe breakpoint condition (control chars, ;, $, backticks, or execution primitives are blocked)."
            )
            return
        }
        let condTrimmed = newBreakpointCondition.trimmingCharacters(in: .whitespaces)
        let bp = DAPBreakpoint(
            relativePath: active.target.relativePath,
            line: parsedLine,
            condition: condTrimmed.isEmpty ? nil : condTrimmed,
            enabled: true
        )
        var next = breakpoints
        next.append(bp)
        breakpoints = DAPProtocolCore.normalizeBreakpoints(next)
        newBreakpointCondition = ""
        errorNotice = nil
        actionNotice = L10n.tr("Đã thêm breakpoint \(bp.relativePath):\(bp.line).", "Added breakpoint \(bp.relativePath):\(bp.line).")
    }

    private func toggleBreakpoint(_ bp: DAPBreakpoint) {
        let updated = breakpoints.map { item -> DAPBreakpoint in
            guard item.id == bp.id else { return item }
            return DAPBreakpoint(
                relativePath: item.relativePath,
                line: item.line,
                condition: item.condition,
                enabled: !item.enabled
            )
        }
        breakpoints = DAPProtocolCore.normalizeBreakpoints(updated)
    }

    private func removeBreakpoint(_ bp: DAPBreakpoint) {
        breakpoints.removeAll { $0.id == bp.id }
    }

    private func runRemoteDebugSnapshot() async {
        guard let active = validatedActiveTabForDebug() else {
            errorNotice = computeActiveTabDebugBlockReason() ?? L10n.tr("Tệp hiện tại không hợp lệ để gỡ lỗi.", "Active file is not valid for debugging.")
            refreshValidationCaches()
            return
        }
        guard breakpoints.allSatisfy({ validatedRelativeTarget($0.relativePath) != nil }) else {
            errorNotice = L10n.tr(
                "Có breakpoint trỏ tới tệp ngoài workspace, symlink hoặc tệp nhạy cảm. Hãy xóa trước khi chạy.",
                "A configured breakpoint targets an unsafe path, symbolic link, or sensitive file. Remove it before running."
            )
            return
        }
        guard let remoteDir = boundRemoteDirectory else {
            errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để chạy gỡ lỗi từ xa.", "Mount this workspace via SSH VPS to run remote debugging.")
            return
        }
        guard let cmd = DAPProtocolCore.buildRemoteDebugInspectCommand(
            language: debugLanguage,
            relativeFilePath: active.target.relativePath,
            breakpoints: breakpoints
        ) else {
            errorNotice = L10n.tr("Từ chối lệnh gỡ lỗi (đường dẫn, ngôn ngữ hoặc điều kiện breakpoint không hợp lệ).", "Rejected debug command (invalid path, language, or breakpoint condition).")
            return
        }

        debugRunID &+= 1
        let runID = debugRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        isRunningDebug = true
        errorNotice = nil
        defer {
            if debugRunID == runID {
                isRunningDebug = false
                debugTask = nil
            }
        }

        await sshService.flushPendingSFTPWrites()
        guard !Task.isCancelled,
              debugRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch,
              sshService.isConnected else {
            return
        }

        let wrapped = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && (\(cmd))"
        let output = await sshService.executeCommandOnVPS(wrapped)

        guard !Task.isCancelled,
              debugRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            return
        }

        debugRawOutput = output
        let parsed = DAPProtocolCore.parseDebugInspectOutput(output)
        debugFrames = parsed.frames
        debugVariables = parsed.variables
        actionNotice = L10n.tr(
            "Đã chụp \(parsed.frames.count) frame và \(parsed.variables.count) biến cục bộ.",
            "Captured \(parsed.frames.count) stack frames and \(parsed.variables.count) local variables."
        )
    }

    private func parseOfflineDebugPaste() {
        let raw = debugOfflinePasteText
        var frames: [DAPStackFrame] = []
        var variables: [DAPVariable] = []

        var buffer = Data(raw.utf8)
        let extracted = DAPProtocolCore.extractFrames(from: &buffer)
        for payload in extracted {
            frames.append(contentsOf: DAPProtocolCore.parseStackTraceResponse(payload))
            variables.append(contentsOf: DAPProtocolCore.parseVariablesResponse(payload))
        }

        if frames.isEmpty && variables.isEmpty, let directData = raw.data(using: .utf8) {
            frames.append(contentsOf: DAPProtocolCore.parseStackTraceResponse(directData))
            variables.append(contentsOf: DAPProtocolCore.parseVariablesResponse(directData))
        }

        let textParsed = DAPProtocolCore.parseDebugInspectOutput(raw)
        if frames.isEmpty {
            frames = textParsed.frames
        }
        if variables.isEmpty {
            variables = textParsed.variables
        }

        debugFrames = frames
        debugVariables = variables
        debugRawOutput = raw
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã phân tích offline: \(frames.count) frame, \(variables.count) biến.",
            "Parsed offline snapshot: \(frames.count) frames, \(variables.count) variables."
        )
    }

    // MARK: - Tab 1: Test Explorer & LCOV Coverage (#22)

    @ViewBuilder
    private var testExplorerTab: some View {
        let hasSSHMount = boundRemoteDirectory != nil

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Control Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L10n.tr("Trình chạy Kiểm thử & Độ phủ", "Test Explorer & Coverage"), systemImage: "checkmark.shield.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                        Spacer()
                        Text("Auto: \(detectedFramework.displayName)")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.15))
                            .foregroundColor(.blue)
                            .clipShape(Capsule())
                    }

                    HStack {
                        Text(L10n.tr("Framework", "Framework"))
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("Framework", selection: $selectedFramework) {
                            ForEach(TestFrameworkKind.allCases) { fw in
                                Text(fw.displayName).tag(fw)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    Toggle(isOn: $testWithCoverage) {
                        Text(L10n.tr("Thu thập độ phủ mã (LCOV)", "Collect Code Coverage (LCOV)"))
                            .font(.system(size: 13))
                    }
                    .tint(.green)

                    HStack(spacing: 8) {
                        Button {
                            testTask?.cancel()
                            testTask = Task { @MainActor in
                                await runAllTestsOnSSH()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isRunningTests {
                                    ProgressView()
                                } else {
                                    Image(systemName: "play.fill")
                                }
                                Text(L10n.tr("Chạy toàn bộ Test", "Run All Tests"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningTests || rerunningTestID != nil || !hasSSHMount)

                        Button {
                            showTestOfflinePaste.toggle()
                        } label: {
                            Label(L10n.tr("Offline", "Offline"), systemImage: "doc.text")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    if !hasSSHMount {
                        Text(L10n.tr(
                            "Mount workspace qua SSH VPS để chạy test trực tiếp, hoặc dán kết quả test & LCOV offline.",
                            "Mount this workspace via SSH VPS to run tests directly, or paste test & LCOV output offline."
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Offline Paste Inspector
                if showTestOfflinePaste {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("Dán đầu ra Test (\(selectedFramework.displayName))", "Paste Test Output (\(selectedFramework.displayName))"))
                            .font(.system(size: 12.5, weight: .semibold))
                        TextEditor(text: $testOfflineOutputPaste)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(minHeight: 80, maxHeight: 130)
                            .padding(4)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        Text(L10n.tr("Dán nội dung LCOV (tùy chọn)", "Paste LCOV Coverage (optional)"))
                            .font(.system(size: 12.5, weight: .semibold))
                        TextEditor(text: $testOfflineLCOVPaste)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(minHeight: 70, maxHeight: 110)
                            .padding(4)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        Button {
                            parseOfflineTestsAndLCOV()
                        } label: {
                            Label(L10n.tr("Phân tích Kết quả & LCOV", "Parse Output & LCOV"), systemImage: "magnifyingglass")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(
                            testOfflineOutputPaste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && testOfflineLCOVPaste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Summary Chips & Filters
                if let summary = testSummary {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            summaryChip(title: L10n.tr("Đạt", "Passed"), value: "\(summary.passedCount)", color: .green)
                            summaryChip(title: L10n.tr("Lỗi", "Failed"), value: "\(summary.failedCount)", color: .red)
                            summaryChip(title: L10n.tr("Bỏ qua", "Skipped"), value: "\(summary.skippedCount)", color: .orange)
                            if let totalMs = summary.totalDurationMs {
                                summaryChip(title: "Time", value: "\(totalMs)ms", color: .blue)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                testFilterPill(.all, label: L10n.tr("Tất cả (\(summary.cases.count))", "All (\(summary.cases.count))"))
                                testFilterPill(.failed, label: L10n.tr("Lỗi (\(summary.failedCount))", "Failed (\(summary.failedCount))"))
                                testFilterPill(.passed, label: L10n.tr("Đạt (\(summary.passedCount))", "Passed (\(summary.passedCount))"))
                                testFilterPill(.skipped, label: L10n.tr("Bỏ qua (\(summary.skippedCount))", "Skipped (\(summary.skippedCount))"))
                            }
                        }

                        if filteredTestCases.isEmpty {
                            Text(L10n.tr("Không có test case nào khớp bộ lọc.", "No test cases match the active filter."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(Array(filteredTestCases.enumerated()), id: \.offset) { _, testCase in
                                testCaseRow(testCase, hasSSHMount: hasSSHMount)
                            }
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                if !testRawOutput.isEmpty && (testSummary?.cases.isEmpty ?? true) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Đầu ra Kiểm thử gốc", "Raw Test Output"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(String(testRawOutput.prefix(6000)))
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(8)
                        }
                        .frame(maxHeight: 140)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }

                // LCOV Coverage Section
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        L10n.tr("Độ phủ mã LCOV (\(coverageSummaries.count) tệp)", "LCOV File Coverage (\(coverageSummaries.count) files)"),
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.system(size: 13.5, weight: .semibold))

                    if coverageSummaries.isEmpty {
                        Text(L10n.tr("Chưa có dữ liệu LCOV. Bật Độ phủ khi chạy test hoặc dán nội dung LCOV.", "No LCOV data yet. Enable Coverage when running tests or paste LCOV content."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(coverageSummaries.enumerated()), id: \.offset) { _, cov in
                            Button {
                                let targetLine = cov.uncoveredLines.first ?? 1
                                safeJumpToWorkspaceLocation(rawPath: cov.filePath, line: targetLine)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(cov.filePath)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(String(format: "%.1f%% (%d/%d)", cov.percentage, cov.linesHit, cov.linesFound))
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .foregroundColor(coverageColor(cov.percentage))
                                    }

                                    ProgressView(value: min(max(cov.percentage, 0), 100), total: 100)
                                        .tint(coverageColor(cov.percentage))

                                    if !cov.uncoveredLines.isEmpty {
                                        let previewLines = cov.uncoveredLines.prefix(10).map(String.init).joined(separator: ", ")
                                        let suffix = cov.uncoveredLines.count > 10 ? " (+\(cov.uncoveredLines.count - 10))" : ""
                                        Text(L10n.tr("Dòng chưa phủ: \(previewLines)\(suffix)", "Uncovered lines: \(previewLines)\(suffix)"))
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(9)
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

    private func summaryChip(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundColor(color)
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(color.opacity(0.12))
        .cornerRadius(8)
    }

    private func testFilterPill(_ filter: TestFilterKind, label: String) -> some View {
        let active = testFilter == filter
        return Button {
            testFilter = filter
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? Color.accentColor : Color(uiColor: .tertiarySystemGroupedBackground))
                .foregroundColor(active ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func testCaseRow(_ testCase: TestCaseResult, hasSSHMount: Bool) -> some View {
        let isExpanded = expandedFailedTestIDs.contains(testCase.id)
        let iconName: String = {
            switch testCase.outcome {
            case .passed: return "checkmark.circle.fill"
            case .failed: return "xmark.circle.fill"
            case .skipped: return "minus.circle.fill"
            }
        }()
        let iconColor: Color = {
            switch testCase.outcome {
            case .passed: return .green
            case .failed: return .red
            case .skipped: return .orange
            }
        }()

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: iconName)
                    .foregroundColor(iconColor)
                    .font(.system(size: 14))

                VStack(alignment: .leading, spacing: 2) {
                    Text(testCase.name)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(testCase.suite)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let ms = testCase.durationMs {
                            Text("\(ms)ms")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Spacer()

                if testCase.outcome == .failed {
                    Button {
                        testTask?.cancel()
                        testTask = Task { @MainActor in
                            await rerunSingleTestCase(testCase)
                        }
                    } label: {
                        if rerunningTestID == testCase.id {
                            ProgressView()
                        } else {
                            Label(L10n.tr("Chạy lại", "Re-Run"), systemImage: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!hasSSHMount || isRunningTests || rerunningTestID != nil)
                }

                if let filePath = testCase.filePath {
                    Button {
                        safeJumpToWorkspaceLocation(rawPath: filePath, line: testCase.lineNumber ?? 1)
                    } label: {
                        Image(systemName: "arrow.right.circle.fill")
                            .foregroundColor(.blue)
                    }
                    .buttonStyle(.plain)
                }

                if testCase.failureMessage != nil {
                    Button {
                        if isExpanded {
                            expandedFailedTestIDs.remove(testCase.id)
                        } else {
                            expandedFailedTestIDs.insert(testCase.id)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if isExpanded, let failMsg = testCase.failureMessage, !failMsg.isEmpty {
                Text(failMsg)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08))
                    .cornerRadius(6)
                    .textSelection(.enabled)
            }
        }
        .padding(9)
        .background(Color(uiColor: .tertiarySystemGroupedBackground))
        .cornerRadius(8)
    }

    private func coverageColor(_ pct: Double) -> Color {
        if pct >= 80.0 { return .green }
        if pct >= 50.0 { return .orange }
        return .red
    }

    private func runAllTestsOnSSH() async {
        guard !isRunningTests, rerunningTestID == nil else { return }
        guard let remoteDir = boundRemoteDirectory else {
            errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để chạy test.", "Mount this workspace via SSH VPS to run tests.")
            return
        }

        let fw = selectedFramework
        let collectCov = testWithCoverage
        let cmd = TestExplorerCore.buildRunAllCommand(framework: fw, withCoverage: collectCov)

        testRunID &+= 1
        let runID = testRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        rerunningTestID = nil
        isRunningTests = true
        errorNotice = nil
        defer {
            if testRunID == runID {
                isRunningTests = false
                testTask = nil
            }
        }

        await sshService.flushPendingSFTPWrites()
        guard !Task.isCancelled,
              testRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch,
              sshService.isConnected else {
            return
        }

        let wrapped = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && (\(cmd))"
        let output = await sshService.executeCommandOnVPS(wrapped)

        guard !Task.isCancelled,
              testRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            return
        }

        testRawOutput = output
        let parsed = TestExplorerCore.parseTestOutput(output, framework: fw)
        testSummary = parsed
        recomputeFilteredTestCases()

        if collectCov {
            let lcovCmd = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && W=$(pwd -P) && for f in coverage.lcov coverage/lcov.info lcov.info; do if [ -f \"$f\" ] && [ ! -L \"$f\" ] && [ ! -L coverage ]; then D=$(cd \"$(dirname -- \"$f\")\" 2>/dev/null && pwd -P); case \"$D/$(basename -- \"$f\")\" in \"$W\"/*) head -c 2097152 \"$f\"; break ;; esac; fi; done"
            let lcovOut = await sshService.executeCommandOnVPS(lcovCmd)
            guard !Task.isCancelled,
                  testRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                  sshService.connectionEpoch == capturedEpoch else {
                return
            }
            if !Self.isSSHErrorOutput(lcovOut) {
                coverageSummaries = TestExplorerCore.parseLCOVCoverage(lcovOut)
            }
        } else {
            coverageSummaries = []
        }

        actionNotice = L10n.tr(
            "Hoàn tất \(fw.displayName): \(parsed.passedCount) đạt, \(parsed.failedCount) lỗi, \(parsed.skippedCount) bỏ qua.",
            "Finished \(fw.displayName): \(parsed.passedCount) passed, \(parsed.failedCount) failed, \(parsed.skippedCount) skipped."
        )
    }

    private func rerunSingleTestCase(_ testCase: TestCaseResult) async {
        guard !isRunningTests, rerunningTestID == nil else { return }
        guard let remoteDir = boundRemoteDirectory else {
            errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để chạy lại test.", "Mount this workspace via SSH VPS to re-run this test.")
            return
        }
        let fw = testSummary?.framework ?? selectedFramework
        guard let cmd = TestExplorerCore.buildRerunSingleTestCommand(
            framework: fw,
            suite: testCase.suite,
            testName: testCase.name
        ) else {
            errorNotice = L10n.tr("Từ chối chạy lại test vì tên suite/test không an toàn.", "Refused to re-run test due to unsafe suite or test name.")
            return
        }

        testRunID &+= 1
        let runID = testRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        rerunningTestID = testCase.id
        errorNotice = nil
        defer {
            if testRunID == runID {
                rerunningTestID = nil
                testTask = nil
            }
        }

        await sshService.flushPendingSFTPWrites()
        guard !Task.isCancelled,
              testRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch,
              sshService.isConnected else {
            return
        }

        let wrapped = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && (\(cmd))"
        let output = await sshService.executeCommandOnVPS(wrapped)

        guard !Task.isCancelled,
              testRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            return
        }

        let singleSummary = TestExplorerCore.parseTestOutput(output, framework: fw)
        if let updated = singleSummary.cases.first(where: { $0.name == testCase.name }) ?? singleSummary.cases.first,
           let existing = testSummary {
            var mergedCases = existing.cases
            if let idx = mergedCases.firstIndex(where: { $0.id == testCase.id }) {
                mergedCases[idx] = updated
            }
            let passed = mergedCases.filter { $0.outcome == .passed }.count
            let failed = mergedCases.filter { $0.outcome == .failed }.count
            let skipped = mergedCases.filter { $0.outcome == .skipped }.count
            testSummary = TestSuiteSummary(
                framework: existing.framework,
                cases: mergedCases,
                passedCount: passed,
                failedCount: failed,
                skippedCount: skipped,
                totalDurationMs: existing.totalDurationMs
            )
            recomputeFilteredTestCases()
            actionNotice = L10n.tr(
                "Đã chạy lại \(testCase.name): \(updated.outcome.rawValue.uppercased()).",
                "Re-ran \(testCase.name): \(updated.outcome.rawValue.uppercased())."
            )
        } else {
            actionNotice = L10n.tr("Đã chạy lại \(testCase.name).", "Re-ran \(testCase.name).")
        }
    }

    private func parseOfflineTestsAndLCOV() {
        let outText = testOfflineOutputPaste.trimmingCharacters(in: .whitespacesAndNewlines)
        if !outText.isEmpty {
            let parsed = TestExplorerCore.parseTestOutput(testOfflineOutputPaste, framework: selectedFramework)
            testSummary = parsed
            recomputeFilteredTestCases()
        }
        let lcovText = testOfflineLCOVPaste.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lcovText.isEmpty {
            coverageSummaries = TestExplorerCore.parseLCOVCoverage(testOfflineLCOVPaste)
        }
        errorNotice = nil
        actionNotice = L10n.tr(
            "Đã phân tích offline \(testSummary?.cases.count ?? 0) test và \(coverageSummaries.count) tệp LCOV.",
            "Parsed \(testSummary?.cases.count ?? 0) test cases and \(coverageSummaries.count) LCOV files offline."
        )
    }

    // MARK: - Tab 2: Live Structured Log Tail (#23)

    @ViewBuilder
    private var liveLogTailTab: some View {
        let isRemoteMode = logMode != .offlinePaste
        let canFetchRemote = isRemoteMode && cachedLogTargetValid

        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Source & Target Configuration Card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label(L10n.tr("Luồng Nhật ký Cấu trúc", "Live Structured Log Tail"), systemImage: "terminal")
                                .font(.system(size: 13.5, weight: .semibold))
                            Spacer()
                            Picker("Source", selection: $logMode) {
                                ForEach(LogInputMode.allCases) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .pickerStyle(.menu)
                        }

                        if isRemoteMode {
                            HStack(spacing: 8) {
                                TextField(logTargetPlaceholder, text: $logTargetInput)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled(true)

                                Picker("Lines", selection: $logTailLines) {
                                    ForEach(Self.tailLineChoices, id: \.self) { count in
                                        Text("\(count)L").tag(count)
                                    }
                                }
                                .pickerStyle(.menu)
                                .frame(width: 72)
                            }

                            if !logTargetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !canFetchRemote {
                                Text(logTargetValidationErrorText)
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                            }

                            HStack(spacing: 10) {
                                Button {
                                    logFetchTask?.cancel()
                                    logFetchTask = Task { @MainActor in
                                        await fetchLogsOnce()
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        if isFetchingLogs {
                                            ProgressView()
                                        } else {
                                            Image(systemName: "arrow.clockwise")
                                        }
                                        Text(L10n.tr("Tải ngay", "Fetch Now"))
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(!canFetchRemote || isFetchingLogs)

                                Toggle(isOn: $isAutoPollingLogs) {
                                    Text(L10n.tr("Tự cập nhật (4s)", "Auto-Poll (4s)"))
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .tint(.green)
                                .disabled(!canFetchRemote && !isAutoPollingLogs)
                            }
                        } else {
                            TextEditor(text: $logOfflinePasteText)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(minHeight: 90, maxHeight: 140)
                                .padding(4)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                .cornerRadius(8)

                            Button {
                                allLogEntries = StructuredLogParserCore.parseLines(logOfflinePasteText, maxEntries: 2000)
                                recomputeFilteredLogs()
                                errorNotice = nil
                                actionNotice = L10n.tr(
                                    "Đã phân tích \(allLogEntries.count) dòng nhật ký.",
                                    "Parsed \(allLogEntries.count) structured log entries."
                                )
                            } label: {
                                Label(L10n.tr("Phân tích Log", "Parse Logs"), systemImage: "magnifyingglass")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(logOfflinePasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)

                    // Filter Bar Card
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.secondary)
                            TextField(L10n.tr("Tìm theo nội dung, service hoặc key=value…", "Filter by message, service, or field…"), text: $logSearchQuery)
                                .font(.system(size: 12.5))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                            if !logSearchQuery.isEmpty {
                                Button {
                                    logSearchQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(Array(Self.filterLogLevels.enumerated()), id: \.offset) { _, lvl in
                                    let active = selectedMinLogLevel == lvl
                                    Button {
                                        selectedMinLogLevel = lvl
                                    } label: {
                                        Text(lvl?.label ?? "ALL")
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(active ? logLevelColor(lvl ?? .info) : Color(uiColor: .tertiarySystemGroupedBackground))
                                            .foregroundColor(active ? .white : .primary)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        HStack {
                            Toggle(isOn: $logOnlyJSON) {
                                Text(L10n.tr("Chỉ hiện dòng JSON", "JSON Only"))
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .tint(.blue)
                            Spacer()
                            Text("\(filteredLogEntries.count)/\(allLogEntries.count)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)

                    // Entries List
                    if filteredLogEntries.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "terminal")
                                .font(.system(size: 28))
                                .foregroundColor(.secondary)
                            Text(L10n.tr("Chưa có dòng log nào để hiển thị.", "No log entries to display."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(filteredLogEntries) { entry in
                                structuredLogRow(entry)
                            }
                        }
                    }
                }
                .padding(12)
            }
        }
    }

    private var logTargetPlaceholder: String {
        switch logMode {
        case .docker: return L10n.tr("Tên container Docker (vd: api-server)", "Docker container (e.g. api-server)")
        case .journalctl: return L10n.tr("Tên service systemd (vd: nginx.service)", "Systemd unit (e.g. nginx.service)")
        case .pm2: return L10n.tr("Tên app PM2 (vd: web-app)", "PM2 app name (e.g. web-app)")
        case .workspaceFile: return L10n.tr("Đường dẫn file log (vd: logs/app.log)", "Relative log path (e.g. logs/app.log)")
        case .offlinePaste: return ""
        }
    }

    private var logTargetValidationErrorText: String {
        if !sshService.isConnected {
            return L10n.tr("Chưa kết nối SSH VPS.", "Not connected to SSH VPS.")
        }
        if logMode == .workspaceFile {
            if boundRemoteDirectory == nil {
                return L10n.tr("Cần mount workspace qua SSH VPS để đọc tệp log workspace.", "Mount workspace over SSH VPS to tail a workspace file.")
            }
            return L10n.tr("Đường dẫn tệp bị SecretGuard chặn, là symlink, hoặc không hợp lệ.", "File path is blocked by SecretGuard, a symbolic link, or invalid.")
        }
        return L10n.tr("Tên service/container chỉ cho phép [A-Za-z0-9_.:@-] và không bắt đầu bằng '-'.", "Service/container name must match [A-Za-z0-9_.:@-] and cannot start with '-'.")
    }

    @ViewBuilder
    private func structuredLogRow(_ entry: StructuredLogEntry) -> some View {
        let isExpanded = expandedLogIDs.contains(entry.id)
        let color = logLevelColor(entry.level)

        VStack(alignment: .leading, spacing: 6) {
            Button {
                if isExpanded {
                    expandedLogIDs.remove(entry.id)
                } else {
                    expandedLogIDs.insert(entry.id)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.level.label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(color.opacity(0.18))
                            .foregroundColor(color)
                            .clipShape(Capsule())

                        if entry.isJSON {
                            Text("JSON")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.purple.opacity(0.16))
                                .foregroundColor(.purple)
                                .clipShape(Capsule())
                        }

                        if let svc = entry.service, !svc.isEmpty {
                            Text(svc)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(.blue)
                                .lineLimit(1)
                        }

                        Spacer()

                        if let ts = entry.timestamp, !ts.isEmpty {
                            Text(ts)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text(entry.message)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(isExpanded ? 12 : 3)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                if !entry.fields.isEmpty {
                    let sortedKeys = entry.fields.keys.sorted()
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(sortedKeys, id: \.self) { key in
                            HStack(alignment: .top, spacing: 6) {
                                Text(key)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(.purple)
                                Text(entry.fields[key] ?? "")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(7)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                    .cornerRadius(6)
                }

                HStack {
                    Button {
                        UIPasteboard.general.string = entry.rawLine
                        actionNotice = L10n.tr("Đã sao chép dòng log.", "Copied raw log line.")
                    } label: {
                        Label(L10n.tr("Copy dòng gốc", "Copy Raw"), systemImage: "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Spacer()
                }
            }
        }
        .padding(9)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(9)
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(color.opacity(0.28), lineWidth: 1)
        )
    }

    private func logLevelColor(_ level: StructuredLogLevel) -> Color {
        switch level {
        case .fatal, .error: return .red
        case .warn: return .orange
        case .info: return .blue
        case .debug: return .green
        case .trace, .unknown: return .secondary
        }
    }

    private func startLogAutoPolling() {
        logPollTask?.cancel()
        guard selectedTab == .logs, logMode != .offlinePaste, sshService.isConnected else {
            isAutoPollingLogs = false
            return
        }
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        logPollTask = Task { @MainActor in
            while !Task.isCancelled && isAutoPollingLogs {
                guard selectedTab == .logs,
                      WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
                      sshService.connectionEpoch == capturedEpoch,
                      sshService.isConnected,
                      logMode != .offlinePaste else {
                    isAutoPollingLogs = false
                    break
                }
                await fetchLogsOnce(silentNotice: true)
                guard !Task.isCancelled && isAutoPollingLogs else { break }
                do {
                    try await Task.sleep(nanoseconds: 4_000_000_000)
                } catch {
                    break
                }
            }
        }
    }

    private func stopLogAutoPolling() {
        logPollTask?.cancel()
        logPollTask = nil
        if isAutoPollingLogs {
            isAutoPollingLogs = false
        }
    }

    private func fetchLogsOnce(silentNotice: Bool = false) async {
        guard let remoteSource = logMode.remoteSource else {
            stopLogAutoPolling()
            return
        }
        guard sshService.isConnected else {
            errorNotice = L10n.tr("Chưa kết nối SSH VPS.", "Not connected to SSH VPS.")
            stopLogAutoPolling()
            return
        }

        let trimmedTarget = logTargetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        var effectiveTarget = trimmedTarget
        var remotePrefixDir: String? = nil

        if remoteSource == .workspaceFile {
            guard let remoteDir = boundRemoteDirectory else {
                errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để đọc tệp log workspace.", "Mount workspace over SSH VPS to tail a workspace file.")
                stopLogAutoPolling()
                return
            }
            guard let validated = validatedRelativeTarget(trimmedTarget) else {
                errorNotice = L10n.tr("SecretGuard hoặc kiểm tra symlink đã chặn tệp này.", "Blocked by SecretGuard or symbolic link validation.")
                stopLogAutoPolling()
                return
            }
            effectiveTarget = validated.relativePath
            remotePrefixDir = remoteDir
        }

        guard let cmd = StructuredLogParserCore.buildRemoteLogTailCommand(
            source: remoteSource,
            targetName: effectiveTarget,
            lines: logTailLines
        ) else {
            errorNotice = L10n.tr("Tên nguồn log không hợp lệ.", "Invalid log target name.")
            stopLogAutoPolling()
            return
        }

        logTailRunID &+= 1
        let runID = logTailRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        isFetchingLogs = true
        if !silentNotice { errorNotice = nil }
        defer {
            if logTailRunID == runID {
                isFetchingLogs = false
                logFetchTask = nil
            }
        }

        let fullCommand: String
        if let remotePrefixDir {
            fullCommand = "cd \(SSHWorkspaceService.shellQuote(remotePrefixDir)) && (\(cmd))"
        } else {
            fullCommand = cmd
        }

        let output = await sshService.executeCommandOnVPS(fullCommand)

        guard !Task.isCancelled,
              logTailRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            stopLogAutoPolling()
            return
        }

        allLogEntries = StructuredLogParserCore.parseLines(output, maxEntries: 2000)
        recomputeFilteredLogs()
        if !silentNotice {
            actionNotice = L10n.tr(
                "Đã tải \(allLogEntries.count) dòng log từ \(logMode.displayName).",
                "Fetched \(allLogEntries.count) log lines from \(logMode.displayName)."
            )
        }
    }

    // MARK: - Tab 3: CP Auto Stress-Tester (#24)

    @ViewBuilder
    private var cpStressTab: some View {
        let allThreeValid = cachedCPFastValid && cachedCPBruteValid && cachedCPGenValid
        let hasSSHMount = boundRemoteDirectory != nil

        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Config Card
                VStack(alignment: .leading, spacing: 10) {
                    Label(L10n.tr("So khớp tự động CP Stress-Tester", "CP Auto Stress-Tester"), systemImage: "gauge")
                        .font(.system(size: 13.5, weight: .semibold))

                    Picker("CP Language", selection: $cpLanguage) {
                        ForEach(CPLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }
                    .pickerStyle(.segmented)

                    cpFileFieldRow(
                        label: L10n.tr("Lời giải tối ưu (Fast)", "Fast Solution"),
                        text: $cpFastPath,
                        isValid: cachedCPFastValid
                    )
                    cpFileFieldRow(
                        label: L10n.tr("Lời giải vét cạn (Brute)", "Brute-Force"),
                        text: $cpBrutePath,
                        isValid: cachedCPBruteValid
                    )
                    cpFileFieldRow(
                        label: L10n.tr("Trình sinh test (Generator)", "Random Generator"),
                        text: $cpGenPath,
                        isValid: cachedCPGenValid
                    )

                    Stepper(
                        value: $cpIterations,
                        in: 10...500,
                        step: 10
                    ) {
                        HStack {
                            Text(L10n.tr("Số test ngẫu nhiên", "Random Iterations"))
                                .font(.system(size: 13))
                            Spacer()
                            Text("\(cpIterations)")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(.blue)
                        }
                    }

                    Button {
                        Task { await scaffoldBruteAndGeneratorAtomically() }
                    } label: {
                        HStack(spacing: 6) {
                            if isScaffoldingCP {
                                ProgressView()
                            } else {
                                Image(systemName: "wrench.and.screwdriver.fill")
                            }
                            Text(L10n.tr("Tạo mẫu gen & brute (Checkpoint nguyên tử)", "Scaffold gen & brute (Atomic Checkpoint)"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isScaffoldingCP || workspace.isApplyingAgentCheckpoint || !cachedCPBruteValid || !cachedCPGenValid)

                    HStack(spacing: 8) {
                        Button {
                            stressTask?.cancel()
                            stressTask = Task { @MainActor in
                                await runStressTestOnSSH()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isRunningStress {
                                    ProgressView()
                                } else {
                                    Image(systemName: "play.fill")
                                }
                                Text(L10n.tr("Chạy Stress-Test qua SSH", "Run Auto Stress-Test"))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRunningStress || !allThreeValid || !hasSSHMount)

                        Button {
                            showStressOfflinePaste.toggle()
                        } label: {
                            Label(L10n.tr("Offline", "Offline"), systemImage: "doc.text")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    if !allThreeValid {
                        Text(L10n.tr(
                            "Cả 3 tệp phải nằm trong workspace, không phải symlink và không bị SecretGuard chặn.",
                            "All 3 files must be safe workspace-relative paths (non-symlink, SecretGuard clean)."
                        ))
                        .font(.caption2)
                        .foregroundColor(.orange)
                    } else if !hasSSHMount {
                        Text(L10n.tr(
                            "Mount workspace qua SSH VPS để biên dịch & so khớp trực tiếp, hoặc dán kết quả offline.",
                            "Mount this workspace via SSH VPS to compile & stress-test remotely, or paste output offline."
                        ))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Offline Paste Stress Output
                if showStressOfflinePaste {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("Dán đầu ra Stress-Test để phân tích Counterexample", "Paste Stress-Test Output"))
                            .font(.system(size: 12.5, weight: .semibold))
                        TextEditor(text: $stressOfflinePasteText)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(minHeight: 85, maxHeight: 130)
                            .padding(4)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(8)

                        Button {
                            stressRawOutput = stressOfflinePasteText
                            stressReport = CPStressTestCore.parseStressTestOutput(
                                stressOfflinePasteText,
                                requestedIterations: cpIterations
                            )
                            errorNotice = nil
                            actionNotice = L10n.tr("Đã phân tích báo cáo Stress-Test offline.", "Parsed offline stress-test report.")
                        } label: {
                            Label(L10n.tr("Phân tích Kết quả", "Parse Output"), systemImage: "magnifyingglass")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(stressOfflinePasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }

                // Report Card
                if let report = stressReport {
                    cpStressReportCard(report)
                } else if !stressRawOutput.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Đầu ra Stress-Test gốc", "Raw Stress-Test Output"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(String(stressRawOutput.prefix(6000)))
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(8)
                        }
                        .frame(maxHeight: 140)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .cornerRadius(8)
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func cpFileFieldRow(label: String, text: Binding<String>, isValid: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Image(systemName: isValid ? "checkmark.circle.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 11))
                    .foregroundColor(isValid ? .green : .orange)
            }

            HStack(spacing: 6) {
                TextField(label, text: text)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                if !workspaceCandidateFiles.isEmpty {
                    Menu {
                        ForEach(workspaceCandidateFiles.prefix(40), id: \.self) { rel in
                            Button(rel) {
                                text.wrappedValue = rel
                            }
                        }
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 14))
                            .padding(7)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground))
                            .cornerRadius(7)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func cpStressReportCard(_ report: CPStressTestReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if report.allPassed {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr(
                            "ĐẠT TOÀN BỘ \(report.passedIterations)/\(report.requestedIterations) TEST NGẪU NHIÊN!",
                            "ALL \(report.passedIterations)/\(report.requestedIterations) RANDOM TESTS PASSED!"
                        ))
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.green)
                        Text(L10n.tr("Không tìm thấy phản ví dụ sai lệch giữa Fast và Brute.", "No counterexample mismatch found between Fast and Brute."))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            } else if let compErr = report.compilerError {
                VStack(alignment: .leading, spacing: 6) {
                    Label(L10n.tr("Lỗi biên dịch / thực thi", "Compilation / Execution Error"), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.red)
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(compErr)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.red)
                            .padding(8)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .background(Color.red.opacity(0.08))
                    .cornerRadius(8)
                }
            } else if let mismatch = report.mismatch {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(
                            L10n.tr("Tìm thấy Counterexample tại Test #\(mismatch.iteration)", "Counterexample Found at Test #\(mismatch.iteration)"),
                            systemImage: "xmark.circle.fill"
                        )
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.red)
                        Spacer()
                        Text("\(report.passedIterations) OK")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                    }

                    // Counterexample Input + Copy Button
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(L10n.tr("Input phản ví dụ", "Counterexample Input"))
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Button {
                                UIPasteboard.general.string = mismatch.input
                                actionNotice = L10n.tr("Đã sao chép Input phản ví dụ.", "Copied counterexample input.")
                            } label: {
                                Label(L10n.tr("Copy Input", "Copy Input"), systemImage: "doc.on.doc")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }

                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(mismatch.input.isEmpty ? "(empty)" : mismatch.input)
                                .font(.system(size: 11.5, design: .monospaced))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 130)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground))
                        .cornerRadius(8)
                    }

                    // Side-by-side Expected vs Actual Diff Card
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Expected (Brute)", "Expected (Brute)"))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.green)
                            ScrollView(.horizontal, showsIndicators: true) {
                                Text(mismatch.expectedOutput.isEmpty ? "(empty)" : mismatch.expectedOutput)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(minHeight: 72, maxHeight: 150)
                            .background(Color.green.opacity(0.1))
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.green.opacity(0.35), lineWidth: 1)
                            )
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Actual (Fast)", "Actual (Fast)"))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.red)
                            ScrollView(.horizontal, showsIndicators: true) {
                                Text(mismatch.actualOutput.isEmpty ? "(empty)" : mismatch.actualOutput)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(minHeight: 72, maxHeight: 150)
                            .background(Color.red.opacity(0.1))
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.red.opacity(0.35), lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    private func scaffoldBruteAndGeneratorAtomically() async {
        guard !isScaffoldingCP, !workspace.isApplyingAgentCheckpoint else { return }

        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)

        guard let bruteTarget = validatedRelativeTarget(cpBrutePath),
              let genTarget = validatedRelativeTarget(cpGenPath) else {
            errorNotice = L10n.tr(
                "Từ chối tạo mẫu: đường dẫn brute/gen không hợp lệ, là symlink hoặc bị SecretGuard chặn.",
                "Refused scaffold: brute/gen path is unsafe, a symbolic link, or blocked by SecretGuard."
            )
            refreshValidationCaches()
            return
        }
        guard bruteTarget.relativePath.lowercased() != genTarget.relativePath.lowercased() else {
            errorNotice = L10n.tr("Đường dẫn Brute và Generator phải khác nhau.", "Brute-force and Generator paths must be different.")
            return
        }

        // Refuse if any matching open tab is read-only large or requires disk review
        let targetCanonsLower: Set<String> = [
            bruteTarget.canonicalPath.lowercased(),
            genTarget.canonicalPath.lowercased()
        ]
        if let blockedTab = workspace.openTabs.first(where: {
            targetCanonsLower.contains(WorkspaceManager.canonicalPath($0.fileURL).lowercased())
                && ($0.isReadOnlyLargeFile || $0.requiresDiskReview)
        }) {
            errorNotice = L10n.tr(
                "Tệp \(blockedTab.title) đang chỉ đọc cỡ lớn hoặc chờ duyệt khôi phục.",
                "Open tab \(blockedTab.title) is read-only or requires disk review."
            )
            return
        }

        // Persist open tabs before capturing disk baseline for atomic checkpoint validation.
        guard workspace.saveAllTabs() else {
            errorNotice = L10n.tr("Không thể lưu các tab đang mở trước khi tạo Checkpoint.", "Could not save open tabs before creating atomic checkpoint.")
            return
        }

        // Re-verify canonical targets and symlinks immediately before reading disk baselines.
        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              let recheckedBrute = validatedRelativeTarget(bruteTarget.relativePath),
              let recheckedGen = validatedRelativeTarget(genTarget.relativePath) else {
            errorNotice = L10n.tr("Workspace đã thay đổi; đã hủy tạo mẫu.", "Workspace changed; aborted scaffold.")
            return
        }

        isScaffoldingCP = true
        errorNotice = nil
        defer { isScaffoldingCP = false }

        let bruteURL = recheckedBrute.url
        let bruteRel = recheckedBrute.relativePath
        let genURL = recheckedGen.url
        let genRel = recheckedGen.relativePath

        let readResult: Result<DebugTestOpsFileHelper.ScaffoldBaselines, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let brute = try DebugTestOpsFileHelper.readExistingUTF8TextAtomically(at: bruteURL, relativePath: bruteRel)
                let gen = try DebugTestOpsFileHelper.readExistingUTF8TextAtomically(at: genURL, relativePath: genRel)
                return .success(DebugTestOpsFileHelper.ScaffoldBaselines(bruteBefore: brute, genBefore: gen))
            } catch {
                return .failure(error)
            }
        }.value

        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              !workspace.isApplyingAgentCheckpoint else {
            errorNotice = L10n.tr("Workspace đã thay đổi; đã hủy tạo mẫu.", "Workspace changed; aborted scaffold.")
            return
        }

        let bruteBefore: String?
        let genBefore: String?
        switch readResult {
        case .success(let baselines):
            bruteBefore = baselines.bruteBefore
            genBefore = baselines.genBefore
        case .failure(let error):
            errorNotice = error.localizedDescription
            return
        }

        let lang = cpLanguage
        let changes: [ProjectFileChange] = [
            ProjectFileChange(
                path: recheckedBrute.relativePath,
                before: bruteBefore,
                after: CPStressTestCore.starterBruteForceTemplate(for: lang)
            ),
            ProjectFileChange(
                path: recheckedGen.relativePath,
                before: genBefore,
                after: CPStressTestCore.starterGeneratorTemplate(for: lang)
            )
        ]

        do {
            try await projectAgent.applyVPSChanges(
                changes,
                label: "Scaffold CP brute & gen (\(lang.displayName))",
                workspace: workspace
            )
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else { return }
            refreshWorkspaceCandidateFiles()
            refreshValidationCaches()
            actionNotice = L10n.tr(
                "Đã tạo \(recheckedBrute.relativePath) & \(recheckedGen.relativePath) an toàn với Checkpoint nguyên tử.",
                "Scaffolded \(recheckedBrute.relativePath) & \(recheckedGen.relativePath) atomically with rollback checkpoint."
            )
        } catch {
            guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot else { return }
            errorNotice = error.localizedDescription
        }
    }

    private func runStressTestOnSSH() async {
        guard let remoteDir = boundRemoteDirectory else {
            errorNotice = L10n.tr("Cần mount workspace qua SSH VPS để chạy Stress-Test.", "Mount this workspace via SSH VPS to run CP stress-test.")
            return
        }
        guard let fastTarget = validatedRelativeTarget(cpFastPath),
              let bruteTarget = validatedRelativeTarget(cpBrutePath),
              let genTarget = validatedRelativeTarget(cpGenPath) else {
            errorNotice = L10n.tr(
                "Đường dẫn Fast/Brute/Gen không hợp lệ, là symlink hoặc bị SecretGuard chặn.",
                "Fast/Brute/Gen path is unsafe, a symbolic link, or blocked by SecretGuard."
            )
            refreshValidationCaches()
            return
        }

        let distinctLower = Set([
            fastTarget.relativePath.lowercased(),
            bruteTarget.relativePath.lowercased(),
            genTarget.relativePath.lowercased()
        ])
        guard distinctLower.count == 3 else {
            errorNotice = L10n.tr(
                "3 tệp Fast, Brute và Generator phải khác nhau.",
                "Fast, Brute-force, and Generator paths must all be distinct."
            )
            return
        }

        let requestedIters = max(1, min(cpIterations, 500))
        guard let cmd = CPStressTestCore.buildStressTestCommand(
            language: cpLanguage,
            fastRelativePath: fastTarget.relativePath,
            bruteRelativePath: bruteTarget.relativePath,
            generatorRelativePath: genTarget.relativePath,
            iterations: requestedIters
        ) else {
            errorNotice = L10n.tr("Không thể tạo lệnh Stress-Test an toàn.", "Could not construct a safe stress-test command.")
            return
        }

        stressRunID &+= 1
        let runID = stressRunID
        let capturedRoot = WorkspaceManager.canonicalPath(workspace.rootURL)
        let capturedEpoch = sshService.connectionEpoch

        isRunningStress = true
        errorNotice = nil
        defer {
            if stressRunID == runID {
                isRunningStress = false
                stressTask = nil
            }
        }

        await sshService.flushPendingSFTPWrites()
        guard !Task.isCancelled,
              stressRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch,
              sshService.isConnected else {
            return
        }

        let wrapped = "cd \(SSHWorkspaceService.shellQuote(remoteDir)) && (\(cmd))"
        let output = await sshService.executeCommandOnVPS(wrapped)

        guard !Task.isCancelled,
              stressRunID == runID,
              WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRoot,
              sshService.connectionEpoch == capturedEpoch else {
            return
        }

        if Self.isSSHErrorOutput(output) {
            actionNotice = nil
            errorNotice = output
            return
        }

        stressRawOutput = output
        let report = CPStressTestCore.parseStressTestOutput(output, requestedIterations: requestedIters)
        stressReport = report
        if report.allPassed {
            actionNotice = L10n.tr(
                "Stress-Test ĐẠT \(report.passedIterations)/\(report.requestedIterations) bộ test!",
                "Stress-Test PASSED \(report.passedIterations)/\(report.requestedIterations) cases!"
            )
        } else if let mismatch = report.mismatch {
            actionNotice = L10n.tr(
                "Phát hiện Counterexample tại test #\(mismatch.iteration).",
                "Found counterexample on test #\(mismatch.iteration)."
            )
        }
    }
}
