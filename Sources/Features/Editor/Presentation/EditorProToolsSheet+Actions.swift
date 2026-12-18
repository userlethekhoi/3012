import Darwin
import Foundation
import SwiftUI
import UIKit

extension EditorProToolsSheet {
    // MARK: - Actions & Security Helpers

    func isSensitiveTab(_ tab: OpenTab) -> Bool {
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

    func refreshActiveDecorations() {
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

    func refreshCursorScope() {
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

    func refreshCollapsedPreview() {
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

    func collectSafeWorkspaceTextFiles(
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

    func refreshSafeRelativePaths() {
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

    func runProjectSearch() {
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

    func runProjectReplacePreview() {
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
    func applySelectedReplacementsWithCheckpoint() async {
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

    func openWorkspaceFileAndJump(relativePath: String, line: Int) {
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

    func jumpAndDismiss(line: Int) {
        let targetLine = max(1, line)
        if let tab = workspace.activeTab {
            let offset = VimMotionCore.utf16Offset(forLine: targetLine - 1, column: 0, in: tab.content)
            workspace.updateSelectionOnly(NSRange(location: offset, length: 0))
        }
        onJumpToLine?(targetLine)
        dismiss()
    }
}
