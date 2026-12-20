import CryptoKit
import Darwin
import Foundation
import SwiftUI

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

    func editorResource(_ url: URL) -> EditorResource {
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

    var editorSessionKey: String {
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

    func scheduleEditorSession() {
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

    func restoreLastEditorSession() -> Bool {
        do {
            guard let snapshot = try continuityStore.loadLast() else { return false }
            return restoreEditorSession(snapshot)
        } catch {
            editorRecoveryMessage = "Không đọc được phiên cũ; dữ liệu journal được giữ lại. / Previous session retained: " + error.localizedDescription
            return false
        }
    }

    func restoreEditorSession(_ snapshot: EditorSessionSnapshot, reopenRoot: Bool = true) -> Bool {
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
            saveTickets[old.id] = nil
            openTabs[index] = replacement
            if activeTabID == old.id { activeTabID = replacement.id }
        }
    }

    func stageRecoveryReview(_ tab: OpenTab) {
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
            let epoch = projectEpoch
            if item.operation != .recovery {
                guard await awaitBaseline(epoch), editorSessionKey == key, syncReviews.contains(item) else {
                    throw EditorContinuityFailure.stale
                }
            }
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

    func registerFileProviderLink(local: URL, source: URL, folder: Bool = false) {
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

    func ensureFileProviderChildLink(for local: URL) {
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

    func rebaseFileProviderLinks(from old: URL, to new: URL) {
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
        saveTickets.removeAll()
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
