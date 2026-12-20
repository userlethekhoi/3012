import CryptoKit
import Darwin
import Foundation
import SwiftUI

extension WorkspaceManager {
    private func stableShortHash(_ input: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for b in input.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        return String(format: "%08llx", hash & 0xFFFF_FFFF)
    }

    nonisolated private static let mirrorQueue = DispatchQueue(label: "3012.files.mirror", qos: .userInitiated)

    public func switchWorkspaceFolder(to externalURL: URL, hasSecurityScope: Bool = false,
                                      canOpen: @escaping @MainActor () -> Bool = { true },
                                      completion: (@MainActor () -> Void)? = nil) {
        folderRequest &+= 1
        let request = folderRequest
        isPreparingFolder = false
        if baselineLoad != nil && openTabs.contains(where: { $0.isDirty }) {
            let epoch = projectEpoch
            Task { @MainActor [weak self] in
                guard let self, await self.awaitBaseline(epoch), self.folderRequest == request, canOpen() else {
                    if hasSecurityScope { externalURL.stopAccessingSecurityScopedResource() }
                    return
                }
                self.switchWorkspaceFolder(to: externalURL, hasSecurityScope: hasSecurityScope,
                                           canOpen: canOpen, completion: completion)
            }
            return
        }
        let target = canonicalPath(externalURL)
        let docs = canonicalPath(documentsDirectory)
        if externalURL.pathExtension.lowercased() == "zip" || target == docs || target.hasPrefix(docs == "/" ? "/" : docs + "/") {
            finishFolderSwitch(to: externalURL, hasSecurityScope: hasSecurityScope, mirror: nil)
            completion?()
            return
        }
        guard !isApplyingAgentCheckpoint, canOpen() else {
            if hasSecurityScope { externalURL.stopAccessingSecurityScopedResource() }
            return
        }

        // Keep the old project usable while Files/iCloud downloads or copies the new one.
        let scoped = hasSecurityScope || externalURL.startAccessingSecurityScopedResource()
        let name = externalURL.lastPathComponent.isEmpty ? "ExternalProject" : externalURL.lastPathComponent
        let mirror = documentsDirectory.appendingPathComponent("_ExternalFolders", isDirectory: true)
            .appendingPathComponent("\(name)-\(stableShortHash(target))", isDirectory: true)
        isPreparingFolder = true
        Self.mirrorQueue.async { [weak self] in
            let result = Self.mirrorExternalDirectory(from: externalURL, to: mirror)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.folderRequest == request else {
                    if scoped { externalURL.stopAccessingSecurityScopedResource() }
                    return
                }
                self.isPreparingFolder = false
                guard canOpen(), !self.isApplyingAgentCheckpoint else {
                    if scoped { externalURL.stopAccessingSecurityScopedResource() }
                    return
                }
                self.finishFolderSwitch(to: externalURL, hasSecurityScope: scoped, mirror: (mirror, result.success, result.errorDetail))
                completion?()
            }
        }
    }

    private func finishFolderSwitch(to externalURL: URL, hasSecurityScope: Bool,
                                    mirror: (url: URL, success: Bool, errorDetail: String?)?) {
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
            guard let mirrorResult = mirror else {
                if hasSecurityScope { externalURL.stopAccessingSecurityScopedResource() }
                return
            }
            let acquiredScope = hasSecurityScope
            if let bookmark = try? externalURL.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(bookmark, forKey: "3012.lastExternalFolderBookmark")
            }

            let localMirror = mirrorResult.url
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
                    "iOS (.p12 sideload) blocked direct Files.app folder access for \"{0}\" ({1}). Use \"Pick Folder Files\" or import a .zip archive instead.", values: ["\(safeFolderName)", "\(detail)"])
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
        refreshAvailableWorkspaces()
        if let previous = try? continuityStore.load(key: editorSessionKey) {
            _ = restoreEditorSession(previous, reopenRoot: false)
        } else {
            loadOrInitializeBaseline(at: rootURL)
            reloadTree(openEntry: true)
        }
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
            "Imported {0} file(s) into {1}/", values: ["\(importedCount)", "\(target.lastPathComponent)"])
        return target
    }

    @discardableResult
    public func importAndOpenZipAsync(
        from zipURL: URL,
        hasSecurityScope: Bool = false,
        canOpen: @escaping @MainActor () -> Bool = { true }
    ) async -> Bool {
        defer {
            if hasSecurityScope {
                zipURL.stopAccessingSecurityScopedResource()
            }
        }
        guard canOpen(), !isApplyingAgentCheckpoint else { return false }
        guard await saveAllTabsAsync(allowed: canOpen) else { return false }
        guard let importedDir = await FileTimelineAndArchiveService.shared.importProjectZipAsync(from: zipURL, into: documentsDirectory) else {
            let msg = FileTimelineAndArchiveService.shared.archiveStatusMessage
            lastFolderOpenError = msg
            lastFolderOpenSucceeded = false
            statusBannerMessage = msg
            return false
        }
        guard canOpen(), !isApplyingAgentCheckpoint else { return false }
        switchWorkspaceFolder(to: importedDir, hasSecurityScope: false, canOpen: canOpen)
        guard lastFolderOpenSucceeded else { return false }
        statusBannerMessage = "Đã giải nén & mở dự án: \(importedDir.lastPathComponent)"
        return true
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
        reloadTree(openEntry: true)
        refreshAvailableWorkspaces()
        lastFolderOpenError = nil
        lastFolderOpenSucceeded = true
        statusBannerMessage = "Đã giải nén & mở dự án: \(importedDir.lastPathComponent)"
        onFileSavedOrChanged?()
        return true
    }

    public func extractZipAtURL(_ zipURL: URL) {
        if let extractedDir = FileTimelineAndArchiveService.shared.extractZipInPlace(from: zipURL) {
            reloadTree()
            let epoch = projectEpoch
            let previous = activeTabID
            Task { [weak self] in
                let nodes = await Task.detached(priority: .userInitiated) {
                    Self.buildNodes(at: extractedDir, rootURL: extractedDir, baselineSnapshots: [:], deletedGhostContents: [:])
                }.value
                guard let self, self.projectEpoch == epoch, self.activeTabID == previous else { return }
                if let first = self.flattenFiles(in: nodes).first(where: { !Self.isArchiveOrBinaryExtension($0.pathExtension.lowercased()) }) {
                    self.openFile(at: first)
                }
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
        let dest = rootURL.appendingPathComponent(externalURL.lastPathComponent)
        if canonicalPath(externalURL) == canonicalPath(dest) {
            if actualScope { externalURL.stopAccessingSecurityScopedResource() }
            reloadTree()
            openFile(at: dest)
            statusBannerMessage = "Đã mở file: \(dest.lastPathComponent)"
            onFileSavedOrChanged?()
            return
        }

        let initial = dest
        let epoch = projectEpoch
        let destinationRoot = rootURL
        let temporary = isTemporaryCopy || isInboxURL
        statusBannerMessage = L10n.tr("Đang mở tệp…","Opening file…")
        Task { @MainActor in
            var retained = false
            defer { if actualScope && !retained { externalURL.stopAccessingSecurityScopedResource() } }
            do {
                let staged = try await Task.detached(priority:.userInitiated) {
                    try Self.stageExternalFile(externalURL)
                }.value
                defer { try? FileManager.default.removeItem(at:staged) }
                guard await self.awaitBaseline(epoch), rootURL == destinationRoot,
                      !isApplyingAgentCheckpoint, !Task.isCancelled else { throw CocoaError(.userCancelled) }
                var dest = initial
                if FileManager.default.fileExists(atPath:dest.path) ||
                    openTabs.contains(where: { Self.canonicalPath($0.fileURL) == Self.canonicalPath(dest) }) {
                    let ext = initial.pathExtension
                    dest = destinationRoot.appendingPathComponent(initial.deletingPathExtension().lastPathComponent
                        + "-import-" + UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
                }
                guard relativePathIfInsideRoot(dest) != nil else { throw CocoaError(.fileWriteNoPermission) }
                try TextFileTransaction.moveWithoutReplacing(from:staged,to:dest)
                if !temporary {
                    externalSingleFileURLs[Self.canonicalPath(dest)] = (url:externalURL,hasScope:actualScope)
                    retained = true
                    registerFileProviderLink(local:dest,source:externalURL)
                }
                reloadTree()
                statusBannerMessage = nil
                openFile(at:dest)
                onFileSavedOrChanged?()
            } catch {
                if projectEpoch == epoch { statusBannerMessage = externalURL.lastPathComponent + " · " + error.localizedDescription }
            }
        }
    }

    nonisolated private static func stageExternalFile(_ url: URL) throws -> URL {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func copy(_ source: URL) throws {
            let original = try ProjectFileCatalog.entry(source,path:url.lastPathComponent)
            guard !original.folder, original.bytes <= 512 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            let reader = try FileHandle(forReadingFrom:source)
            defer { try? reader.close() }
            guard fm.createFile(atPath:tmp.path,contents:nil) else { throw CocoaError(.fileWriteUnknown) }
            let writer = try FileHandle(forWritingTo:tmp)
            defer { try? writer.close() }
            var bytesLeft = original.bytes
            while bytesLeft > 0 {
                try Task.checkCancellation()
                guard let part = try reader.read(upToCount:Int(min(bytesLeft,256 * 1024))), !part.isEmpty else {
                    throw CocoaError(.fileReadUnknown)
                }
                try writer.write(contentsOf:part)
                bytesLeft -= Int64(part.count)
            }
            try writer.synchronize()
            let staged = try ProjectFileCatalog.entry(tmp,path:url.lastPathComponent)
            guard !staged.folder, staged.bytes == original.bytes,
                  try ProjectFileCatalog.entry(source,path:url.lastPathComponent) == original else {
                throw CocoaError(.fileReadUnknown)
            }
        }
        do {
            do { try copy(url) }
            catch {
                try? fm.removeItem(at:tmp)
                var failure: NSError?
                var result: Result<Void,Error>?
                NSFileCoordinator().coordinate(readingItemAt:url,options:.withoutChanges,error:&failure) { source in
                    result = Result { try copy(source) }
                }
                if let failure { throw failure }
                guard let result else { throw CocoaError(.fileReadUnknown) }
                try result.get()
            }
            return tmp
        } catch {
            try? fm.removeItem(at:tmp)
            throw error
        }
    }

    public func handleIncomingURL(_ url: URL) {
        openExternalSingleFile(from: url)
    }

    nonisolated private static func mirrorExternalDirectory(from externalURL: URL, to localMirror: URL) -> (success: Bool, errorDetail: String?) {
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

    nonisolated private static func copyDirectoryContentsRecursively(from srcDir: URL, to dstDir: URL, preserveExisting: Bool = false) throws {
        var budget = MirrorCopyBudget()
        try copyDirectoryContentsRecursively(from: srcDir, to: dstDir, preserveExisting: preserveExisting, budget: &budget)
    }

    nonisolated private static func copyDirectoryContentsRecursively(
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

    func syncFileChangeBackToExternalMirror(localFileURL: URL, content: String) throws {
        // Saving, Agent checkpoints and PC/Git operations change the local cache only.
        // A fresh, explicit Files/iCloud preview is required for every external write.
        ensureFileProviderChildLink(for: localFileURL)
        fileProviderPreview = nil
        if fileProviderLinks.contains(where: { !$0.isFolder && $0.local == editorResource(localFileURL) }) {
            fileProviderMessage = "Local đã đổi. Mở Đồng bộ Files để so sánh và duyệt ghi về nguồn."
        }
    }
}
