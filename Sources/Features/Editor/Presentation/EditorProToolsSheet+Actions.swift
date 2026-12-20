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

    func refreshSafeRelativePaths() {
        let source = WorkspaceSearchSource(workspace: workspace)
        inventory.refreshPaths(load: { source.collectAllSafeRelativePaths() }, isCurrent: {
            !appInteractions.isLocked() && WorkspaceManager.canonicalPath(workspace.rootURL) == source.root
        })
    }

    func updateProjectSearch(preview: Bool) {
        guard !isApplyingReplace, !appInteractions.isLocked() else { return }
        errorNotice = nil
        actionNotice = nil
        let source = WorkspaceSearchSource(workspace: workspace)
        projectSearch.start(root: source.root, preview: preview, load: {
            source.collectSafeWorkspaceTextFiles()
        }, isCurrent: {
            !appInteractions.isLocked() && WorkspaceManager.canonicalPath(workspace.rootURL) == source.root
        }) {
            if preview {
                actionNotice = preferences.tr(
                    "Xem trước thay thế trên \(projectSearch.replacePreviews.count) file.",
                    "Prepared replace preview for {0} files.", values: ["\(projectSearch.replacePreviews.count)"])
            } else {
                actionNotice = preferences.tr(
                    "Tìm thấy \(projectSearch.searchMatches.count) dòng khớp.",
                    "Found {0} matching lines.", values: ["\(projectSearch.searchMatches.count)"])
            }
        }
    }

    @MainActor
    func applySelectedReplacementsWithCheckpoint() async {
        guard !appInteractions.isLocked() else { return }
        guard !isApplyingReplace else { return }
        let currentRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        guard !projectSearch.capturedWorkspaceRoot.isEmpty, currentRootCanon == projectSearch.capturedWorkspaceRoot else {
            errorNotice = preferences.tr(
                "Workspace đã đổi sau khi xem trước. Hãy bấm Xem trước Diff lại.",
                "Workspace changed after preview. Please run Preview Replace again."
            )
            return
        }

        let selected = projectSearch.replacePreviews.filter { projectSearch.selectedReplacePaths.contains($0.filePath) }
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
                errorNotice = preferences.tr("Từ chối đường dẫn không an toàn: \(preview.filePath)", "Rejected unsafe path: {0}", values: ["\(preview.filePath)"])
                return
            }
            guard !WorkspaceManager.hasSymlinkInRelativeChain(preview.filePath, under: workspace.rootURL) else {
                errorNotice = preferences.tr("Từ chối liên kết mềm (symlink): \(preview.filePath)", "Rejected symbolic link in path: {0}", values: ["\(preview.filePath)"])
                return
            }
            let targetURL = workspace.rootURL.appendingPathComponent(preview.filePath)
            var st = Darwin.stat()
            guard Darwin.lstat(targetURL.path, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                errorNotice = preferences.tr("Từ chối file không hợp lệ hoặc liên kết mềm: \(preview.filePath)", "Rejected non-regular file or symbolic link: {0}", values: ["\(preview.filePath)"])
                return
            }
            let targetCanon = WorkspaceManager.canonicalPath(targetURL)
            guard targetCanon.hasPrefix(rootPrefix) else {
                errorNotice = preferences.tr("Đường dẫn vượt ngoài thư mục gốc workspace: \(preview.filePath)", "Path escapes canonical workspace root: {0}", values: ["\(preview.filePath)"])
                return
            }
            let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
            guard !resolvedRel.isEmpty,
                  !WorkspaceManager.hasSymlinkInRelativeChain(resolvedRel, under: workspace.rootURL),
                  !AgentContextSecretGuard.isSensitivePath(resolvedRel),
                  !AgentContextSecretGuard.isSensitivePath(targetCanon) else {
                errorNotice = preferences.tr("Từ chối file nhạy cảm hoặc liên kết mềm: \(preview.filePath)", "Blocked sensitive file or symbolic link: {0}", values: ["\(preview.filePath)"])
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
            projectSearch.clearResults()
            errorNotice = nil
            actionNotice = preferences.tr(
                "Đã áp dụng thay thế an toàn trên \(count) file kèm Checkpoint khôi phục.",
                "Applied checkpointed replace across {0} files.", values: ["\(count)"])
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
