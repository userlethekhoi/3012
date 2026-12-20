import CryptoKit
import Darwin
import Foundation
import SwiftUI

extension WorkspaceManager {
    public func flattenFiles(in nodes: [FileNode]) -> [URL] {
        var result: [URL] = []
        func appendFiles(_ items: [FileNode]) {
            for node in items where !node.isDeletedGhost {
                if node.isDirectory, let children = node.children {
                    appendFiles(children)
                } else {
                    result.append(node.url)
                }
            }
        }
        appendFiles(nodes)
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

    func canonicalPath(_ url: URL) -> String {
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

    func lexicalRelativePathIfUnderRoot(_ url: URL) -> String? {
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

    nonisolated static func relativePaths(for urls: [URL], under root: URL) -> [String] {
        let base = canonicalPath(root)
        let prefix = base == "/" ? "/" : base + "/"
        var paths = [String]()
        paths.reserveCapacity(urls.count)
        for url in urls {
            if Task.isCancelled { break }
            let path = canonicalPath(url)
            guard path.hasPrefix(prefix) else { continue }
            let rel = String(path.dropFirst(prefix.count))
            if !rel.isEmpty { paths.append(rel) }
        }
        return paths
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
                "Could not open {0}: file missing or inaccessible.", values: ["\(url.lastPathComponent)"])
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
                "Cannot open {0}: only regular files are supported.", values: ["\(url.lastPathComponent)"])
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
        let binary = BinaryPage.detectsBinary(url)
        if binary {
            statusBannerMessage = nil
            isReadOnlyLarge = true
            text = ""
        } else if isArchiveOrBinaryExtension(ext) {
            text = "// [Binary / Archive File: \(url.lastPathComponent)]\n// Không thể hiển thị trực tiếp dưới dạng văn bản."
        } else if entryStat.st_size > Int64(maxEditableBytes) {
            isReadOnlyLarge = true
            text = readLargeFilePreview(from: url, byteLimit: largePreviewBytes, totalBytes: fileSize)
            statusBannerMessage = L10n.tr(
                "Đã mở \(url.lastPathComponent) ở chế độ chỉ đọc (file lớn > 2 MiB)",
                "Opened {0} in read-only preview (> 2 MiB)", values: ["\(url.lastPathComponent)"])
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
                    "Opened {0} in read-only preview (> 2 MiB)", values: ["\(url.lastPathComponent)"])
            } else {
                statusBannerMessage = L10n.tr(
                    "Không thể đọc nội dung \(url.lastPathComponent).",
                    "Could not read {0}.", values: ["\(url.lastPathComponent)"])
                return
            }
        }
        recentlyClosedTabs.removeAll { Self.canonicalPath($0.fileURL) == urlCanon }
        var tab = OpenTab(fileURL: url, content: text)
        tab.isBinaryPreview = binary
        tab.isReadOnlyLargeFile = isReadOnlyLarge
        let insertIdx = openTabs.firstIndex(where: { !$0.isPinned }) ?? openTabs.count
        openTabs.insert(tab, at: insertIdx)
        activeTabID = tab.id
    }

    func readLargeFilePreview(from url: URL, byteLimit: Int, totalBytes: Int) -> String {
        let mb = String(format: "%.2f", Double(totalBytes) / (1024.0 * 1024.0))
        let header = "// [Read-Only Preview: \(url.lastPathComponent) — \(mb) MiB]\n"
            + "// " + L10n.tr(
                "File lớn hơn 2 MiB nên mở chỉ đọc (hiển thị \(byteLimit / 1024) KiB đầu) để bảo vệ RAM.",
                "File exceeds 2 MiB and opened in read-only preview (first {0} KiB) to protect memory.", values: ["\(byteLimit / 1024)"]) + "\n\n"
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

    nonisolated static func readBoundedExternalFileData(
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

    func readTextWithEncodingFallback(from url: URL, maxBytes: Int = WorkspaceManager.maxEditableFileBytes) -> String? {
        Self.readTextWithEncodingFallback(from: url, maxBytes: maxBytes)
    }

    nonisolated static func readTextWithEncodingFallback(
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
        var tab = openTabs[idx]
        tab.content = newText
        if let selectedRange {
            tab.selectedRangeLocation = selectedRange.location
            tab.selectedRangeLength = selectedRange.length
        }
        openTabs[idx] = tab
        pendingAutoSaves[activeTabID]?.cancel()
        pendingAutoSaves[activeTabID] = nil
        if autoSave {
            let sessionID = tab.editorSessionID
            let epoch = projectEpoch
            pendingAutoSaves[activeTabID] = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
                guard let self, await self.awaitBaseline(epoch) else { return }
                self.pendingAutoSaves[activeTabID] = nil
                if let current = self.openTabs.first(where: { $0.editorSessionID == sessionID }) {
                    self.requestEditorSave(current)
                }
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
        var tab = openTabs[idx]
        tab.selectedRangeLocation = range.location
        tab.selectedRangeLength = range.length
        openTabs[idx] = tab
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
}
