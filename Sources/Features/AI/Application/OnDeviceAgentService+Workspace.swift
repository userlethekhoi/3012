import Combine
#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Darwin
import Foundation

extension OnDeviceAgentService {
    // MARK: - Path Security, Symlink Guard & Live Tab Buffers

    static func normalizeRelativePath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("./") {
            s = String(s.dropFirst(2))
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private nonisolated static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    nonisolated static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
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

    func resolveSafeFile(_ raw: String, workspace: WorkspaceManager) -> (rel: String, url: URL)? {
        let clean = Self.normalizeRelativePath(raw)
        guard !clean.isEmpty,
              AgentFilePatchEngine.isSafeRelativePath(clean),
              !AgentContextSecretGuard.isSensitivePath(clean),
              !Self.hasSymlinkInRelativeChain(clean, under: workspace.rootURL) else {
            return nil
        }
        guard let verifiedURL = try? ProjectFileAccess.target(clean, root: workspace.rootURL) else {
            return nil
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let targetCanon = WorkspaceManager.canonicalPath(verifiedURL)
        guard targetCanon.hasPrefix(rootPrefix) else { return nil }
        let resolvedRel = String(targetCanon.dropFirst(rootPrefix.count))
        guard !AgentContextSecretGuard.isSensitivePath(resolvedRel) else { return nil }
        return (clean, verifiedURL)
    }

    func readLiveText(url: URL, workspace: WorkspaceManager, maxBytes: Int) -> String? {
        let targetCanon = WorkspaceManager.canonicalPath(url)
        if let tab = workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == targetCanon }) {
            if tab.isReadOnlyLargeFile {
                return nil
            }
            if tab.content.utf8.count <= maxBytes {
                return tab.content
            }
            return nil
        }
        return TextFileTransaction.readSnapshot(at: url, maxBytes: maxBytes)
    }

    func isReadOnlyLargeOpenTab(url: URL, workspace: WorkspaceManager) -> Bool {
        let targetCanon = WorkspaceManager.canonicalPath(url)
        return workspace.openTabs.first(where: { WorkspaceManager.canonicalPath($0.fileURL) == targetCanon })?.isReadOnlyLargeFile ?? false
    }

    func computeSemanticIndexCacheKey(
        workspace: WorkspaceManager,
        fileTreeCount: Int,
        maxFiles: Int
    ) -> SemanticIndexCacheKey {
        var hasher = Hasher()
        hasher.combine(semanticIndexMutationEpoch)
        if let active = workspace.activeTab {
            hasher.combine(WorkspaceManager.canonicalPath(active.fileURL))
            hasher.combine(active.content.utf8.count)
            hasher.combine(active.content.hashValue)
        }
        for tab in workspace.openTabs where tab.isDirty {
            hasher.combine(WorkspaceManager.canonicalPath(tab.fileURL))
            hasher.combine(tab.content.utf8.count)
            hasher.combine(tab.content.hashValue)
        }
        return SemanticIndexCacheKey(
            workspaceRootPath: WorkspaceManager.canonicalPath(workspace.rootURL),
            fileTreeCount: fileTreeCount,
            activeTabHash: hasher.finalize(),
            maxFiles: maxFiles
        )
    }

    func buildWorkspaceSemanticIndex(workspace: WorkspaceManager, maxFiles: Int = 400) async -> CodebaseSemanticIndex {
        let files = workspace.flattenFiles(in: workspace.fileTree)
        let cacheKey = computeSemanticIndexCacheKey(
            workspace: workspace,
            fileTreeCount: files.count,
            maxFiles: maxFiles
        )
        if let cached = semanticIndexCache,
           cached.key.workspaceRootPath == cacheKey.workspaceRootPath,
           cached.key.fileTreeCount == cacheKey.fileTreeCount,
           cached.key.activeTabHash == cacheKey.activeTabHash,
           cached.key.maxFiles >= cacheKey.maxFiles {
            return cached.index
        }

        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let startEpoch = semanticIndexMutationEpoch
        var openTabBuffers: [String: String] = [:]
        var skippedOpenTabPaths = Set<String>()
        for tab in workspace.openTabs {
            let canonPath = WorkspaceManager.canonicalPath(tab.fileURL)
            if tab.isReadOnlyLargeFile {
                skippedOpenTabPaths.insert(canonPath)
            } else {
                openTabBuffers[canonPath] = tab.content
            }
        }

        let candidates = Self.prioritizedSemanticCandidates(from: files, workspace: workspace)

        let buffersSnapshot = openTabBuffers
        let skippedSnapshot = skippedOpenTabPaths
        let candidatesSnapshot = candidates
        let limit = maxFiles

        let builtIndex = await Task.detached(priority: .userInitiated) { () -> CodebaseSemanticIndex in
            let idx = CodebaseSemanticIndex()
            var entries: [(path: String, content: String)] = []
            entries.reserveCapacity(min(candidatesSnapshot.count, limit))
            for item in candidatesSnapshot {
                if Task.isCancelled { break }
                guard entries.count < limit else { break }
                if OnDeviceAgentService.hasSymlinkInRelativeChain(item.rel, under: rootURL) { continue }
                let canonPath = WorkspaceManager.canonicalPath(item.url)
                if skippedSnapshot.contains(canonPath) { continue }
                guard let text = OnDeviceAgentService.readIndexableContent(
                    url: item.url,
                    rel: item.rel,
                    openTabBuffer: buffersSnapshot[canonPath]
                ), !text.isEmpty else { continue }
                entries.append((path: item.rel, content: text))
            }
            if !Task.isCancelled {
                idx.index(files: entries)
            }
            return idx
        }.value

        if !Task.isCancelled && WorkspaceManager.canonicalPath(workspace.rootURL) == rootCanon && semanticIndexMutationEpoch == startEpoch {
            semanticIndexCache = SemanticIndexCacheEntry(key: cacheKey, index: builtIndex)
        }
        return builtIndex
    }

    static func formatSemanticHits(_ hits: [SemanticSearchHit], maxTotalChars: Int) -> String {
        guard !hits.isEmpty else { return "" }
        var remaining = maxTotalChars
        var sections: [String] = []
        for hit in hits where remaining > 200 {
            let syms = hit.symbols.isEmpty ? "" : " (symbols: \(hit.symbols.prefix(6).joined(separator: ", ")))"
            let block = "### \(hit.filePath)\(syms)\n\(hit.snippet)"
            let clipped = String(block.prefix(remaining))
            remaining -= clipped.count
            sections.append(clipped)
        }
        return sections.joined(separator: "\n\n")
    }

    func workspaceHasSQLFiles(_ workspace: WorkspaceManager) -> Bool {
        let sqlExts: Set<String> = ["sql", "sqlite", "sqlite3", "db"]
        for tab in workspace.openTabs {
            if sqlExts.contains(tab.fileURL.pathExtension.lowercased()) {
                return true
            }
        }
        for node in workspace.fileTree {
            if !node.isDirectory && sqlExts.contains(node.url.pathExtension.lowercased()) {
                return true
            }
            if let children = node.children {
                for child in children.prefix(60) where !child.isDirectory {
                    if sqlExts.contains(child.url.pathExtension.lowercased()) {
                        return true
                    }
                }
            }
        }
        return false
    }

    func workspaceHasOpenMergeConflicts(_ workspace: WorkspaceManager) -> Bool {
        if let active = workspace.activeTab, !active.isReadOnlyLargeFile,
           GitMergeConflictCore.hasConflictMarkers(active.content) {
            return true
        }
        for tab in workspace.openTabs where !tab.isReadOnlyLargeFile {
            if GitMergeConflictCore.hasConflictMarkers(tab.content) {
                return true
            }
        }
        return false
    }

    static func parseBoolArg(_ raw: String?, default defaultValue: Bool) -> Bool {
        guard let raw else { return defaultValue }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty { return defaultValue }
        if normalized == "true" || normalized == "1" || normalized == "yes" { return true }
        if normalized == "false" || normalized == "0" || normalized == "no" { return false }
        return defaultValue
    }

    func runPostEditVerification(
        editedPaths: [String],
        workspace: WorkspaceManager,
        includeRuntimeSignals: Bool = false
    ) -> AgentWorkReview.Verification {
        var review = AgentWorkReview.Verification()
        var errors: [String] = []
        var remaining = 2 * 1024 * 1024
        for rel in editedPaths {
            guard review.checked < 24, errors.count < 25, remaining > 0 else {
                review.skipped.append(rel)
                continue
            }
            guard let target = resolveSafeFile(rel, workspace: workspace),
                  let content = readLiveText(url: target.url, workspace: workspace, maxBytes: min(remaining,512 * 1024)),
                  content.utf8.count <= remaining else {
                review.skipped.append(rel)
                continue
            }
            remaining -= content.utf8.count
            review.checked += 1
            let ext = target.url.pathExtension.lowercased()
            if !["md","txt","rst"].contains(ext), let line = AgentWorkReview.unresolvedConflict(content) {
                errors.append("\(target.rel):\(line):1 [error] Unresolved merge conflict. Inspect both sides before changing.")
            }
            if ext == "json" {
                do {
                    _ = try JSONSerialization.jsonObject(with: Data(content.utf8), options:[.fragmentsAllowed])
                } catch {
                    errors.append("\(target.rel) [error] Invalid JSON: \(error.localizedDescription)")
                }
            } else if ext == "plist" {
                if let data = content.data(using: .utf8) {
                    do {
                        _ = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                    } catch {
                        errors.append("\(target.rel):1:1 [error] Invalid plist XML: \(error.localizedDescription)")
                    }
                }
            } else if ext == "xml" || ext == "svg" {
                if let data = content.data(using: .utf8) {
                    let parser = XMLParser(data: data)
                    if !parser.parse(), let err = parser.parserError {
                        let line = max(1, parser.lineNumber)
                        let col = max(1, parser.columnNumber)
                        errors.append("\(target.rel):\(line):\(col) [error] XML parse error: \(err.localizedDescription)")
                    }
                }
            } else {
                let lang = CodeLanguage.detect(from: target.url, contentSample: String(content.prefix(600)))
                let diags = CodeIntelligenceService.runFastOfflineDiagnostics(code: content, language: lang)
                for d in diags where d.severity == .error {
                    errors.append("\(target.rel):\(d.line):\(d.column) [error] \(d.message)")
                    if errors.count >= 25 { break }
                }
            }
        }
        if includeRuntimeSignals && errors.count < 25 {
            if let live = Self.livePreviewTelemetryProvider?(), live.isRunning {
                for ce in live.consoleErrors.suffix(5) where !ce.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    errors.append("[live_preview_console] \(String(ce.prefix(240)))")
                    if errors.count >= 25 { break }
                }
            }
            if errors.count < 25,
               let buildDiag = Self.latestBuildDiagnosticsProvider?().trimmingCharacters(in: .whitespacesAndNewlines),
               !buildDiag.isEmpty,
               buildDiag.lowercased().contains("error:") {
                let errLines = buildDiag
                    .components(separatedBy: "\n")
                    .filter { $0.lowercased().contains("error:") }
                    .prefix(5)
                for el in errLines {
                    errors.append("[build] \(String(el.prefix(240)))")
                    if errors.count >= 25 { break }
                }
            }
        }
        review.errors = errors
        return review
    }
}
