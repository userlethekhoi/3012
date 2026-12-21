import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
public enum WorkspaceFileDropImporter {
    private static let maxBatchTotalBytes: Int = 15 * 1024 * 1024

    public static func importDroppedProviders(
        _ providers: [NSItemProvider],
        into workspace: WorkspaceManager,
        projectAgent: ProjectAgentService,
        targetSubfolder: String? = nil,
        canImport: @MainActor () -> Bool
    ) async -> (importedPaths: [String], skippedReasons: [String]) {
        await importPreparedProviders(providers,offers:[],into:workspace,projectAgent:projectAgent,
                                      targetSubfolder:targetSubfolder,canImport:canImport)
    }

    static func importPreparedProviders(
        _ providers: [NSItemProvider], offers:[DropOffer],
        into workspace: WorkspaceManager,
        projectAgent: ProjectAgentService,
        targetSubfolder: String? = nil,
        canImport: @MainActor () -> Bool
    ) async -> (importedPaths: [String], skippedReasons: [String]) {
        guard !providers.isEmpty else {
            return ([], [])
        }
        guard canImport(), !workspace.isApplyingAgentCheckpoint else {
            return ([], [L10n.tr("Workspace đang áp dụng checkpoint khác.", "Another workspace checkpoint is already in progress.")])
        }

        let epoch = workspace.projectEpoch
        guard await workspace.awaitBaseline(epoch), canImport(), workspace.projectEpoch == epoch else { return ([], []) }
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)

        var skippedReasons: [String] = []
        let trimmedSubfolder = targetSubfolder?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSubfolder = (trimmedSubfolder?.isEmpty == false) ? trimmedSubfolder : nil

        if let effectiveSubfolder {
            guard WorkspaceDropImportPolicy.uniqueRelativePath(
                fileName: "probe.txt",
                targetSubfolder: effectiveSubfolder,
                existingRelativePaths: []
            ) != nil else {
                return ([], [L10n.tr(
                    "Thư mục đích không hợp lệ hoặc nhạy cảm: \(effectiveSubfolder)",
                    "Invalid or sensitive target subfolder: {0}", values: ["\(effectiveSubfolder)"])])
            }
            let normalizedSub = effectiveSubfolder.hasSuffix("/")
                ? String(effectiveSubfolder.dropLast())
                : effectiveSubfolder
            let subWithoutDotSlash = normalizedSub.hasPrefix("./")
                ? String(normalizedSub.dropFirst(2))
                : normalizedSub
            guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(subWithoutDotSlash, under: capturedRoot) else {
                return ([], [L10n.tr(
                    "Từ chối ghi vào thư mục chứa symlink.",
                    "Refusing to import into a subfolder containing symlinks."
                )])
            }
            let subURL = capturedRoot.appendingPathComponent(subWithoutDotSlash)
            if FileManager.default.fileExists(atPath: subURL.path)
                && !ProductivityFileSafetyHelper.isNonSymlinkDirectory(atPath: subURL.path) {
                return ([], [L10n.tr(
                    "Đường dẫn đích đã tồn tại như một tệp tin.",
                    "Target subfolder path already exists as a non-directory file."
                )])
            }
        }

        let cappedProviders: ArraySlice<NSItemProvider>
        if providers.count > WorkspaceDropImportPolicy.maxBatchDropFiles {
            skippedReasons.append(L10n.tr(
                "Chỉ nhập tối đa \(WorkspaceDropImportPolicy.maxBatchDropFiles) tệp mỗi lượt kéo thả.",
                "Capped batch import to {0} files per drop.", values: ["\(WorkspaceDropImportPolicy.maxBatchDropFiles)"]))
            cappedProviders = providers.prefix(WorkspaceDropImportPolicy.maxBatchDropFiles)
        } else {
            cappedProviders = providers[...]
        }

        var rawPaths: [String] = []
        var loadedItems: [(cleanName: String, content: String)] = []
        var cumulativeUTF8Bytes = 0
        for (index,provider) in cappedProviders.enumerated() {
            if Task.isCancelled {
                return (rawPaths, skippedReasons)
            }
            var prepared: DropCopy?
            if offers.indices.contains(index) {
                var iterator = offers[index].copies.makeAsyncIterator()
                prepared = await iterator.next()
            }
            defer { withExtendedLifetime(prepared) {} }
            guard !Task.isCancelled, canImport(), workspace.projectEpoch == epoch else { return (rawPaths,skippedReasons) }
            if prepared == nil, offers.indices.contains(index), offers[index].folderOnly {
                skippedReasons.append(CocoaError(.fileReadNoPermission).localizedDescription)
                continue
            }
            let readyURL = prepared.map { $0.directory.appendingPathComponent($0.name) }
            let offersURL = readyURL != nil || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            let url: URL?
            if let readyURL { url = readyURL }
            else { url = offersURL ? await loadDroppedFileURL(from: provider) : nil }
            let folderType = DropOffer.directoryType(provider)
            let isFolder = folderType != nil || provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier)
                || url?.hasDirectoryPath == true || url.flatMap({ try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory }) == true
            let extensions = [url?.pathExtension, provider.suggestedName.map { ($0 as NSString).pathExtension }]
                .compactMap { $0?.lowercased() }
            let advertised = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
            let opaque = advertised.contains { $0.conforms(to: .data) && !$0.conforms(to: .url) }
                && !advertised.contains { $0.conforms(to: .text) } && extensions.allSatisfy { $0.isEmpty }
            let needsRawCopy = readyURL.map { source in
                let bytes = (try? ProjectFileCatalog.entry(source,path:source.lastPathComponent).bytes) ?? 0
                return bytes > Int64(WorkspaceDropImportPolicy.maxDropFileBytes) || (!isFolder && BinaryPage.detectsBinary(source))
            } ?? false
            if needsRawCopy || isFolder || opaque || extensions.contains(where: WorkspaceManager.isArchiveOrBinaryExtension)
                || advertised.contains(where: { $0.preferredFilenameExtension?.lowercased() == "3105" }) {
                do {
                    let path = try await importRaw(provider, url: url, folder: isFolder,
                                                   parent: effectiveSubfolder ?? "", root: capturedRoot, prepared:prepared) {
                        canImport() && workspace.projectEpoch == epoch && !workspace.isApplyingAgentCheckpoint && WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon
                    }
                    if let skipped = prepared?.skipped, skipped > 0 {
                        skippedReasons.append(L10n.tr("Bỏ qua mục được bảo vệ", "Skipped protected items") + " (\(skipped))")
                    }
                    rawPaths.append(path)
                    workspace.reloadTree()
                    workspace.onFileSavedOrChanged?()
                } catch {
                    skippedReasons.append(error.localizedDescription)
                }
                continue
            }
            var readOutcome: DroppedProviderReadOutcome
            if offersURL {
                if let droppedURL = url {
                    if Task.isCancelled {
                        return (rawPaths, skippedReasons)
                    }
                    readOutcome = await Task.detached(priority: .userInitiated) {
                        WorkspaceFileDropImporter.readDroppedFileSafely(at: droppedURL, suggestedName: nil)
                    }.value
                    if case .permissionDenied = readOutcome,
                       !Task.isCancelled,
                       provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) {
                        readOutcome = await loadDroppedViaFileRepresentation(from: provider)
                    }
                } else if Task.isCancelled {
                    return (rawPaths, skippedReasons)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) {
                    readOutcome = await loadDroppedViaFileRepresentation(from: provider)
                } else {
                    skippedReasons.append(L10n.tr("Bỏ qua mục không phải tệp tin.", "Skipped non-file drop item."))
                    continue
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) {
                readOutcome = await loadDroppedViaFileRepresentation(from: provider)
            } else {
                skippedReasons.append(L10n.tr("Bỏ qua mục không phải tệp tin.", "Skipped non-file drop item."))
                continue
            }

            if Task.isCancelled {
                return (rawPaths, skippedReasons)
            }

            switch readOutcome {
            case .loaded(let cleanName, let content):
                let fileUTF8Bytes = content.utf8.count
                if cumulativeUTF8Bytes + fileUTF8Bytes > WorkspaceFileDropImporter.maxBatchTotalBytes {
                    skippedReasons.append(L10n.tr(
                        "Bỏ qua \(cleanName): vượt ngân sách tổng 15 MiB cho mỗi lượt kéo thả.",
                        "Skipped {0}: exceeds 15 MiB cumulative batch drop budget.", values: ["\(cleanName)"]))
                    continue
                }
                cumulativeUTF8Bytes += fileUTF8Bytes
                loadedItems.append((cleanName: cleanName, content: content))
            case .permissionDenied(let cleanName):
                skippedReasons.append("Could not open file for reading: \(cleanName)")
            case .skipped(let reason):
                skippedReasons.append(reason)
            }
        }

        guard !Task.isCancelled, !loadedItems.isEmpty else {
            return (rawPaths, skippedReasons)
        }

        guard canImport(), workspace.projectEpoch == epoch, WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
              !workspace.isApplyingAgentCheckpoint else {
            skippedReasons.append(L10n.tr(
                "Workspace đã thay đổi trong lúc nhập tệp.",
                "Workspace changed or became busy during drop import."
            ))
            return (rawPaths, skippedReasons)
        }

        if workspace.openTabs.contains(where: { $0.requiresDiskReview && $0.isDirty }) {
            skippedReasons.append(L10n.tr(
                "Hãy giải quyết xung đột đĩa ở tab đang mở trước khi nhập tệp.",
                "Resolve pending disk review in open tabs before importing files."
            ))
            return (rawPaths, skippedReasons)
        }

        var existingPaths = await Task.detached(priority: .userInitiated) {
            ProductivityFileSafetyHelper.collectWorkspaceRelativePaths(root: capturedRoot, rootCanon: capturedRootCanon)
        }.value

        guard !Task.isCancelled else {
            return (rawPaths, skippedReasons)
        }

        guard canImport(), workspace.projectEpoch == epoch, WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
              !workspace.isApplyingAgentCheckpoint else {
            skippedReasons.append(L10n.tr(
                "Workspace đã thay đổi trong lúc kiểm tra tên tệp.",
                "Workspace changed while preparing imported file paths."
            ))
            return (rawPaths, skippedReasons)
        }

        for tab in workspace.openTabs {
            if let rel = workspace.relativePathIfInsideRoot(tab.fileURL) {
                existingPaths.insert(rel)
            }
        }

        let blockedTabCanons = Set(
            workspace.openTabs
                .filter { $0.isReadOnlyLargeFile || $0.requiresDiskReview }
                .map { WorkspaceManager.canonicalPath($0.fileURL).lowercased() }
        )

        var changes: [ProjectFileChange] = []
        for item in loadedItems {
            var resolvedRelPath: String? = nil
            for _ in 0..<8 {
                guard let candidate = WorkspaceDropImportPolicy.uniqueRelativePath(
                    fileName: item.cleanName,
                    targetSubfolder: effectiveSubfolder,
                    existingRelativePaths: existingPaths
                ) else {
                    break
                }
                if ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(candidate, under: capturedRoot) {
                    existingPaths.insert(candidate)
                    continue
                }
                guard let targetURL = try? ProjectFileAccess.target(candidate, root: capturedRoot) else {
                    existingPaths.insert(candidate)
                    continue
                }
                let targetCanonLower = WorkspaceManager.canonicalPath(targetURL).lowercased()
                if blockedTabCanons.contains(targetCanonLower)
                    || FileManager.default.fileExists(atPath: targetURL.path)
                    || ProductivityFileSafetyHelper.isSymbolicLinkViaLstat(targetURL.path) {
                    existingPaths.insert(candidate)
                    continue
                }
                resolvedRelPath = candidate
                existingPaths.insert(candidate)
                break
            }

            guard let finalRelPath = resolvedRelPath else {
                skippedReasons.append(L10n.tr(
                    "Không thể cấp đường dẫn an toàn cho \(item.cleanName).",
                    "Could not assign a collision-free safe path for {0}.", values: ["\(item.cleanName)"]))
                continue
            }
            changes.append(ProjectFileChange(path: finalRelPath, before: nil, after: item.content))
        }

        guard !Task.isCancelled, !changes.isEmpty else {
            return (rawPaths, skippedReasons)
        }

        guard canImport(), workspace.projectEpoch == epoch, WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
              !workspace.isApplyingAgentCheckpoint else {
            skippedReasons.append(L10n.tr(
                "Workspace đã thay đổi trước khi lưu checkpoint.",
                "Workspace changed before atomic checkpoint commit."
            ))
            return (rawPaths, skippedReasons)
        }

        do {
            try await projectAgent.applyVPSChanges(
                changes,
                label: "Drop Import • \(changes.count) file\(changes.count == 1 ? "" : "s")",
                workspace: workspace
            )
            return (rawPaths + changes.map(\.path), skippedReasons)
        } catch {
            skippedReasons.append(error.localizedDescription)
            return (rawPaths, skippedReasons)
        }
    }

    static func importRaw(_ provider: NSItemProvider, url: URL? = nil, folder: Bool? = nil, parent: String,
                          root: URL, prepared: DropCopy? = nil, current: @MainActor () -> Bool) async throws -> String {
        if let prepared {
            defer { withExtendedLifetime(prepared) {} }
            guard current(), !Task.isCancelled else { throw CocoaError(.userCancelled) }
            let source = prepared.directory.appendingPathComponent(prepared.name)
            let isFolder = try ProjectFileCatalog.entry(source,path:prepared.name).folder
            let path = try ProjectImport.availablePath(prepared.name,parent:parent,root:root,folder:isFolder,keepBoth:true)
            try TextFileTransaction.moveWithoutReplacing(from:source,to:ProjectFileCatalog.resolve(path,root:root))
            return path
        }
        // Never re-request a failed directory via loadInPlaceFileRepresentation.
        if folder == nil && DropOffer.directoryType(provider) != nil {
            throw CocoaError(.fileReadNoPermission)
        }
        var sourceURL = url
        if folder == nil && provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            sourceURL = await loadDroppedFileURL(from: provider)
        }
        let isFolder = folder ?? (DropOffer.directoryType(provider) != nil || sourceURL?.hasDirectoryPath == true || sourceURL.flatMap { try? $0.resourceValues(forKeys:[.isDirectoryKey]).isDirectory } == true)
        if isFolder {
            guard let sourceURL else { throw CocoaError(.fileReadNoPermission) }
            let name = provider.suggestedName
            let copy = try await Task.detached(priority: .userInitiated) {
                try DropCopy(url: sourceURL, suggested: name, folderOnly: true)
            }.value
            return try await importRaw(provider, parent: parent, root: root, prepared: copy, current: current)
        }
        let types = provider.registeredTypeIdentifiers.filter { id in
            guard let kind = UTType(id), !kind.conforms(to: .url) else { return false }
            return kind.conforms(to: .data) && !kind.conforms(to: .directory)
        }
        let type = types.first(where: { $0 != UTType.data.identifier }) ?? UTType.data.identifier
        let stage = try await stageItem(provider, url: sourceURL, type: type)
        defer { Task.detached { try? FileManager.default.removeItem(at: stage) } }
        let children = try FileManager.default.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
        guard let source = children.first, children.count == 1, !Task.isCancelled, current() else {
            throw CocoaError(.userCancelled)
        }
        var proposed = sourceURL?.lastPathComponent ?? provider.suggestedName ?? source.lastPathComponent
        if !isFolder {
            let names = [sourceURL?.lastPathComponent, provider.suggestedName, source.lastPathComponent].compactMap { $0 }
            if let name = names.first(where: { $0.lowercased().hasSuffix(".3105") }) {
                proposed = name
            } else if BinaryPage.hasPatchHeader(source) {
                proposed = ((provider.suggestedName ?? proposed) as NSString).deletingPathExtension + ".3105"
            }
        }
        guard let name = WorkspaceDropImportPolicy.sanitizedImportFileName(proposed), name == proposed else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let path = try ProjectImport.availablePath(name, parent: parent, root: root, folder: isFolder, keepBoth: true)
        let target = try ProjectFileCatalog.resolve(path, root: root)
        try TextFileTransaction.moveWithoutReplacing(from: source, to: target)
        return path
    }

    private static func stageItem(_ provider: NSItemProvider, url: URL?, type: String) async throws -> URL {
        if let url, url.isFileURL {
            do {
                return try await Task.detached(priority: .userInitiated) {
                    try ProjectImport.stage([url])
                }.value
            } catch {
                guard !Task.isCancelled, provider.hasItemConformingToTypeIdentifier(type) else { throw error }
            }
        }
        // File-provider representations exist only for the lifetime of their callbacks.
        for inPlace in [true, false] {
            try Task.checkCancellation()
            let staged: URL? = try await withCheckedThrowingContinuation { continuation in
                let take: @Sendable (URL?, Error?) -> Void = { source, error in
                    guard let source, source.isFileURL, error == nil else {
                        continuation.resume(returning: nil)
                        return
                    }
                    do {
                        continuation.resume(returning: try ProjectImport.stage([source]))
                    } catch {
                        if inPlace { continuation.resume(returning: nil) }
                        else { continuation.resume(throwing: error) }
                    }
                }
                if inPlace {
                    provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, _, error in take(url,error) }
                } else {
                    provider.loadFileRepresentation(forTypeIdentifier: type, completionHandler: take)
                }
            }
            if let staged { return staged }
        }
        try Task.checkCancellation()
        guard let suggested = provider.suggestedName,
              suggested.lowercased().hasSuffix(".3105"),
              WorkspaceDropImportPolicy.sanitizedImportFileName(suggested) == suggested else {
            throw CocoaError(.fileReadNoPermission)
        }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                guard let data, error == nil, data.count <= 8 * 1024 * 1024 else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadTooLarge))
                    return
                }
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                    try data.write(to: dir.appendingPathComponent(suggested), options: .withoutOverwriting)
                    continuation.resume(returning: dir)
                } catch {
                    try? FileManager.default.removeItem(at: dir)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func loadDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        let box = OneShotContinuationBox<URL?>(fallback: nil)
        let progressBox = ProgressCancelBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard box.attach(continuation) else { return }
                if provider.canLoadObject(ofClass: NSURL.self) {
                    let progress = provider.loadObject(ofClass: NSURL.self) { item, _ in
                        if let nsurl = item as? NSURL {
                            let resolved = nsurl as URL
                            box.resumeOnce(returning: resolved.isFileURL ? resolved : nil)
                        } else {
                            box.resumeOnce(returning: nil)
                        }
                    }
                    progressBox.store(progress)
                } else {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        var resolved: URL? = nil
                        if let url = item as? URL {
                            resolved = url
                        } else if let nsurl = item as? NSURL {
                            resolved = nsurl as URL
                        } else if let data = item as? Data {
                            if let urlFromData = URL(dataRepresentation: data, relativeTo: nil) {
                                resolved = urlFromData
                            } else if let str = String(data: data, encoding: .utf8)?
                                .trimmingCharacters(in: .whitespacesAndNewlines) {
                                resolved = URL(string: str)
                            }
                        } else if let str = item as? String {
                            resolved = URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines))
                        }
                        if let resolved, resolved.isFileURL {
                            box.resumeOnce(returning: resolved)
                        } else {
                            box.resumeOnce(returning: nil)
                        }
                    }
                }
            }
        } onCancel: {
            progressBox.cancel()
            box.resumeOnce(returning: nil)
        }
    }

    private static func loadDroppedViaFileRepresentation(from provider: NSItemProvider) async -> DroppedProviderReadOutcome {
        let suggested = provider.suggestedName
        let box = OneShotContinuationBox<DroppedProviderReadOutcome>(
            fallback: .skipped("Dropped file provider did not complete.")
        )
        let progressBox = ProgressCancelBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard box.attach(continuation) else { return }
                let type = provider.registeredTypeIdentifiers.first { id in
                    id != UTType.fileURL.identifier && UTType(id)?.conforms(to: .data) == true
                } ?? UTType.item.identifier
                let progress = provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, _, error in
                    guard let url, error == nil else {
                        box.resumeOnce(returning: .skipped("Could not load file representation from dropped item."))
                        return
                    }
                    let outcome = WorkspaceFileDropImporter.readDroppedFileSafely(at: url, suggestedName: suggested)
                    box.resumeOnce(returning: outcome)
                }
                progressBox.store(progress)
            }
        } onCancel: {
            progressBox.cancel()
            box.resumeOnce(returning: .skipped("Cancelled"))
        }
    }

    nonisolated private static func readDroppedFileSafely(
        at droppedURL: URL,
        suggestedName: String?
    ) -> DroppedProviderReadOutcome {
        let scoped = droppedURL.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                droppedURL.stopAccessingSecurityScopedResource()
            }
        }

        let rawName: String
        if let suggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !suggested.isEmpty {
            let suggestedExt = (suggested as NSString).pathExtension
            let urlExt = droppedURL.pathExtension
            if suggestedExt.isEmpty && !urlExt.isEmpty {
                rawName = "\(suggested).\(urlExt)"
            } else {
                rawName = suggested
            }
        } else {
            rawName = droppedURL.lastPathComponent
        }

        let sourceLeaf = droppedURL.lastPathComponent
        guard sourceLeaf.isEmpty || WorkspaceDropImportPolicy.sanitizedImportFileName(sourceLeaf) != nil else {
            return .skipped("Blocked unsafe or sensitive filename: \(sourceLeaf)")
        }

        guard let cleanName = WorkspaceDropImportPolicy.sanitizedImportFileName(rawName) else {
            return .skipped("Blocked unsafe or sensitive filename: \(rawName)")
        }

        if ProductivityFileSafetyHelper.hasSymlinkInExternalURLPath(droppedURL) {
            return .skipped("Rejected symbolic link: \(cleanName)")
        }

        let fd = Darwin.open(droppedURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            let openErr = errno
            if openErr == ELOOP {
                return .skipped("Rejected symbolic link: \(cleanName)")
            }
            if openErr == EPERM || openErr == EACCES {
                return .permissionDenied(cleanName)
            }
            return .skipped("Could not open file for reading: \(cleanName)")
        }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            Darwin.close(fd)
            return .skipped("Could not inspect dropped file: \(cleanName)")
        }

        let fileType = UInt32(st.st_mode) & UInt32(S_IFMT)
        if fileType == UInt32(S_IFDIR) {
            Darwin.close(fd)
            return .skipped("Folders cannot be imported via single-file drop: \(cleanName)")
        }
        guard fileType == UInt32(S_IFREG) else {
            Darwin.close(fd)
            return .skipped("Not a regular file: \(cleanName)")
        }

        guard st.st_size >= 0 && st.st_size <= Int64(WorkspaceDropImportPolicy.maxDropFileBytes) else {
            Darwin.close(fd)
            return .skipped("File exceeds 2 MiB text import cap: \(cleanName)")
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }

        guard let data = try? (handle.read(upToCount: WorkspaceDropImportPolicy.maxDropFileBytes + 1) ?? Data()) else {
            return .skipped("Failed reading dropped file: \(cleanName)")
        }

        if data.count > WorkspaceDropImportPolicy.maxDropFileBytes {
            return .skipped("File exceeds 2 MiB text import cap: \(cleanName)")
        }

        if data.contains(0) {
            return .skipped("Binary file rejected (UTF-8 text only): \(cleanName)")
        }

        guard let text = String(data: data, encoding: .utf8) else {
            return .skipped("Non-UTF-8 encoding rejected: \(cleanName)")
        }

        return .loaded(cleanName: cleanName, content: text)
    }
}
