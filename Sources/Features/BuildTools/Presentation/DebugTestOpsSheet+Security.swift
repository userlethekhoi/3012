import Darwin
import Foundation
import SwiftUI
import UIKit

extension DebugTestOpsSheet {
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

    static func isSSHErrorOutput(_ output: String) -> Bool {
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

    var boundRemoteDirectory: String? {
        guard sshService.isConnected,
              let remoteDir = sshService.remoteDirectoryBound(to: workspace.rootURL),
              !remoteDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return remoteDir
    }

    func validatedRelativeTarget(_ rawRelative: String) -> ValidatedFileTarget? {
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

    func validatedActiveTabForDebug() -> (tab: OpenTab, target: ValidatedFileTarget)? {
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

    func computeActiveTabDebugBlockReason() -> String? {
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

    func refreshValidationCaches() {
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

    func safeJumpToWorkspaceLocation(rawPath: String?, line: Int) {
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
                "Refused to jump to a directory, path outside the workspace, symbolic link, or sensitive file: {0}", values: ["\(trimmed)"])
            return
        }
        let targetLine = max(1, line)
        actionNotice = L10n.tr(
            "Đã nhảy tới \(validated.relativePath):\(targetLine)",
            "Jumped to {0}:{1}", values: ["\(validated.relativePath)", "\(targetLine)"])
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

    func cancelActiveRemoteTasks(clearRemoteOutputs: Bool) {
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

    func bootstrapWorkspaceContext() {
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

    func refreshWorkspaceCandidateFiles() {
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

    func seedDebugLanguageFromActiveTab() {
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

    func seedCPFastPathFromActiveTabIfEmpty() {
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

    func updateDefaultCPPaths(for lang: CPLanguage) {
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

    func recomputeFilteredTestCases() {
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

    func recomputeFilteredLogs() {
        filteredLogEntries = StructuredLogParserCore.filter(
            allLogEntries,
            minLevel: selectedMinLogLevel,
            searchQuery: logSearchQuery,
            onlyJSON: logOnlyJSON
        )
    }

    func statusBannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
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
}
