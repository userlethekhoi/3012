import Darwin
import Foundation
import SwiftUI
import UIKit

extension EditorProToolsSheet {
    // MARK: - Bookmark Persistence (Per Canonical Workspace Root)

    private var bookmarkStorageKey: String {
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        return "3012.editor.bookmarks.v1.\(rootCanon)"
    }

    func loadBookmarksForCurrentWorkspace() {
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

    func addBookmark(filePath: String, line: Int) {
        let cleanLabel = newBookmarkLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = cleanLabel.isEmpty ? "\((filePath as NSString).lastPathComponent):\(line)" : cleanLabel
        let item = CodeBookmark(filePath: filePath, lineNumber: line, label: label)
        bookmarks.insert(item, at: 0)
        newBookmarkLabel = ""
        saveBookmarksForCurrentWorkspace()
        actionNotice = preferences.tr("Đã ghim dấu trang tại \(filePath):\(line)", "Pinned bookmark at {0}:{1}", values: ["\(filePath)", "\(line)"])
    }

    func removeBookmark(id: UUID) {
        bookmarks.removeAll { $0.id == id }
        saveBookmarksForCurrentWorkspace()
    }

    func refreshTodos(showNotice: Bool = false) {
        let source = WorkspaceSearchSource(workspace: workspace)
        inventory.refreshAnnotations(load: {
            BookmarkAndTodoCore.scanTodos(in: source.collectSafeWorkspaceTextFiles(), maxItems: 300)
        }, isCurrent: {
            !appInteractions.isLocked() && WorkspaceManager.canonicalPath(workspace.rootURL) == source.root
        }) { count in
            if showNotice {
                actionNotice = preferences.tr("Đã quét lại \(count) mục TODO/FIXME.", "Rescanned {0} annotations.", values: ["\(count)"])
            }
        }
    }

    func todoTagColor(_ tag: String) -> Color {
        switch tag {
        case "FIXME", "BUG": return .red
        case "HACK": return .orange
        case "NOTE": return .green
        case "TODO": return .blue
        default: return .accentColor
        }
    }

    // MARK: - Inline Color Edit, Image Ref Resolution & Vim Pad Actions

    func replaceInlineColor(_ literal: InlineColorLiteral, withHex newHex: String, in tab: OpenTab) {
        guard !workspace.isApplyingAgentCheckpoint,
              let currentTab = workspace.activeTab,
              currentTab.id == tab.id,
              !currentTab.isReadOnlyLargeFile else {
            return
        }
        let ns = currentTab.content as NSString
        guard literal.utf16Range.location >= 0,
              literal.utf16Range.location <= ns.length, literal.utf16Range.length >= 0,
              literal.utf16Range.length <= ns.length - literal.utf16Range.location else {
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
            "Updated {0} → {1} (L{2})", values: ["\(literal.rawText)", "\(newHex)", "\(literal.lineNumber)"])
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

    func refreshInlineThumbnails() {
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

    func syncVimCursorFromActiveTab() {
        guard let tab = workspace.activeTab else { return }
        let pos = VimMotionCore.lineAndColumn(forUTF16Offset: tab.selectedRangeLocation, in: tab.content)
        vimLine = pos.line
        vimColumn = pos.column
    }

    func submitVimCommandInput(tab: OpenTab) {
        let input = vimCommandInput
        guard !input.isEmpty else { return }
        vimCommandInput = ""
        sendVimKey(input, tab: tab)
    }

    func sendVimKey(_ key: String, tab: OpenTab) {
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
            if let target = workspace.activeTab {
                workspace.requestEditorSave(target, completed: { _ in
                    actionNotice = preferences.tr("Vim :w — Đã lưu file đang mở.", "Vim :w — Saved active file.")
                })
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

    func vimModeColor(_ mode: VimMode) -> Color {
        switch mode {
        case .normal: return .blue
        case .insert: return .green
        case .visual: return .purple
        case .command: return .orange
        }
    }

    @ViewBuilder
    func bannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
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
