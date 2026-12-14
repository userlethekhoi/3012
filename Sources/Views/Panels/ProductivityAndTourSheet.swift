import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Non-Actor Filesystem & Walkthrough Helpers

private enum ProductivityFileSafetyHelper {
    static let ignoredDirectoryNames: Set<String> = [
        ".git", "node_modules", ".build", "DerivedData", "Pods",
        ".3012", ".3012meta", ".ExternalMirror", ".DS_Store", "__MACOSX",
        ".venv", "venv", "target", ".next", ".nuxt", ".cache", ".gradle", ".theos"
    ]

    static let binaryFileExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "deb", "ipa", "dylib", "o", "a", "so",
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "sqlite", "db", "exe", "dll", "wasm", "bin", "class", "pyc", "dmg", "pkg",
        "p12", "pfx", "cer", "crt", "der", "p8", "key", "mobileprovision", "provisionprofile", "keystore", "jks"
    ]

    static func lstatFileType(_ path: String) -> UInt32? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return UInt32(st.st_mode) & UInt32(S_IFMT)
    }

    static func isSymbolicLinkViaLstat(_ path: String) -> Bool {
        lstatFileType(path) == UInt32(S_IFLNK)
    }

    static func isRegularNonSymlinkFile(atPath path: String, maxBytes: Int64? = nil) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else { return false }
        if let maxBytes, st.st_size > maxBytes {
            return false
        }
        return true
    }

    static func isNonSymlinkDirectory(atPath path: String) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    static func hasSymlinkInRelativeChain(_ relativePath: String, under root: URL) -> Bool {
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

    static func hasSymlinkInExternalURLPath(_ url: URL) -> Bool {
        if isSymbolicLinkViaLstat(url.path) {
            return true
        }
        var stdPath = url.standardizedFileURL.path
        if stdPath.hasPrefix("/private/var/") || stdPath.hasPrefix("/private/tmp/") {
            stdPath = String(stdPath.dropFirst("/private".count))
        }
        while stdPath.count > 1 && stdPath.hasSuffix("/") {
            stdPath.removeLast()
        }
        let resolvedCanon = WorkspaceManager.canonicalPath(url)
        return stdPath != resolvedCanon
    }

    static func readBoundedUTF8Text(at url: URL, maxBytes: Int) -> String? {
        guard maxBytes > 0 else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes) else {
            Darwin.close(fd)
            return nil
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard let data = try? (handle.read(upToCount: maxBytes + 1) ?? Data()),
              data.count <= maxBytes,
              !data.contains(0) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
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

    static func collectWorkspaceRelativePaths(root: URL, rootCanon: String) -> Set<String> {
        let fm = FileManager.default
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }

        let maxEntries = 10_000
        var visited = 0
        var paths: Set<String> = []

        for case let url as URL in enumerator {
            if Task.isCancelled || visited >= maxEntries { break }
            visited += 1
            guard let fileType = lstatFileType(url.path) else { continue }
            if fileType == UInt32(S_IFLNK) {
                continue
            }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = url.lastPathComponent
            if ignoredDirectoryNames.contains(name) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            let canon = WorkspaceManager.canonicalPath(url)
            guard canon.hasPrefix(rootPrefix) else { continue }
            let rel = String(canon.dropFirst(rootPrefix.count))
            if !rel.isEmpty {
                paths.insert(rel)
            }
        }
        return paths
    }

    static func scanWorkspaceForWalkthrough(
        root: URL,
        rootCanon: String,
        maxFiles: Int = 120,
        maxFileBytes: Int = 256 * 1024
    ) -> [(relativePath: String, content: String)] {
        let fm = FileManager.default
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }

        var collected: [(relativePath: String, content: String)] = []
        var visitedEntries = 0
        let maxVisitedEntries = 3_000

        for case let url as URL in enumerator {
            if Task.isCancelled || collected.count >= maxFiles || visitedEntries >= maxVisitedEntries {
                break
            }
            visitedEntries += 1
            guard let fileType = lstatFileType(url.path) else { continue }
            if fileType == UInt32(S_IFLNK) {
                continue
            }
            let isRealDir = fileType == UInt32(S_IFDIR)
            let name = url.lastPathComponent
            if ignoredDirectoryNames.contains(name) {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            guard fileType == UInt32(S_IFREG) else { continue }

            let ext = url.pathExtension.lowercased()
            if binaryFileExtensions.contains(ext) {
                continue
            }

            let fileCanon = WorkspaceManager.canonicalPath(url)
            guard fileCanon.hasPrefix(rootPrefix) else { continue }
            let rel = String(fileCanon.dropFirst(rootPrefix.count))
            guard CodeWalkthroughCore.isAllowedSlideRelativePath(rel),
                  !hasSymlinkInRelativeChain(rel, under: root) else {
                continue
            }

            if let text = readBoundedUTF8Text(at: url, maxBytes: maxFileBytes) {
                collected.append((relativePath: rel, content: text))
            }
        }
        return collected
    }

    static func loadDeckFromDisk(root: URL, rootCanon: String) -> CodeWalkthroughDeck? {
        let rel = CodeWalkthroughCore.deckRelativePath
        guard AgentFilePatchEngine.isSafeRelativePath(rel),
              !AgentContextSecretGuard.isSensitivePath(rel),
              !hasSymlinkInRelativeChain(rel, under: root) else {
            return nil
        }
        let targetURL = root.appendingPathComponent(rel)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard isRegularNonSymlinkFile(atPath: targetURL.path, maxBytes: Int64(CodeWalkthroughCore.maxDeckJSONBytes)),
              WorkspaceManager.canonicalPath(targetURL).hasPrefix(rootPrefix),
              let rawJSON = readBoundedUTF8Text(at: targetURL, maxBytes: CodeWalkthroughCore.maxDeckJSONBytes) else {
            return nil
        }
        return CodeWalkthroughCore.decodeDeck(rawJSON)
    }

    static func loadSlideCodeSlices(
        for deck: CodeWalkthroughDeck,
        root: URL,
        rootCanon: String
    ) -> [String: [(lineNumber: Int, text: String)]] {
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        var cache: [String: [(lineNumber: Int, text: String)]] = [:]
        var fileContentCache: [String: String] = [:]

        for slide in deck.slides {
            if Task.isCancelled { break }
            let clampedStart = min(CodeWalkthroughCore.maxLineNumber, max(1, slide.startLine))
            let clampedEnd = min(CodeWalkthroughCore.maxLineNumber, max(clampedStart, slide.endLine))

            if let overrideText = slide.codeSnippetOverride, !overrideText.isEmpty {
                let lines = CodeWalkthroughCore.extractLineSlice(
                    from: overrideText,
                    startLine: 1,
                    endLine: 120,
                    maxLines: 120
                )
                cache[slide.id] = lines
                continue
            }

            let rawRel = slide.relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CodeWalkthroughCore.isAllowedSlideRelativePath(rawRel) else {
                continue
            }
            let rel = rawRel.hasPrefix("./") ? String(rawRel.dropFirst(2)) : rawRel
            guard !hasSymlinkInRelativeChain(rel, under: root) else {
                continue
            }

            let fileText: String
            if let cached = fileContentCache[rel] {
                fileText = cached
            } else {
                let fileURL = root.appendingPathComponent(rel)
                guard WorkspaceManager.canonicalPath(fileURL).hasPrefix(rootPrefix),
                      let loaded = readBoundedUTF8Text(at: fileURL, maxBytes: 512 * 1024) else {
                    continue
                }
                fileContentCache[rel] = loaded
                fileText = loaded
            }

            cache[slide.id] = CodeWalkthroughCore.extractLineSlice(
                from: fileText,
                startLine: clampedStart,
                endLine: clampedEnd,
                maxLines: 120
            )
        }
        return cache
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

// MARK: - Reusable iPadOS Drag & Drop File Importer (#35)

private enum DroppedProviderReadOutcome: Sendable {
    case loaded(cleanName: String, content: String)
    case permissionDenied(String)
    case skipped(String)
}

private final class OneShotContinuationBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    private var resolvedValue: T?
    private var isFinished = false
    private let fallback: T

    init(fallback: T) {
        self.fallback = fallback
    }

    init(_ continuation: CheckedContinuation<T, Never>, fallback: T) {
        self.continuation = continuation
        self.fallback = fallback
    }

    deinit {
        resumeOnce(returning: fallback)
    }

    @discardableResult
    func attach(_ continuation: CheckedContinuation<T, Never>) -> Bool {
        lock.lock()
        if isFinished {
            let value = resolvedValue ?? fallback
            lock.unlock()
            continuation.resume(returning: value)
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    func resumeOnce(returning value: T) {
        lock.lock()
        if isFinished {
            lock.unlock()
            return
        }
        isFinished = true
        resolvedValue = value
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

private final class ProgressCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var progress: Progress?
    private var isCancelled = false

    func store(_ progress: Progress) {
        lock.lock()
        let shouldCancelNow = isCancelled
        if !shouldCancelNow {
            self.progress = progress
        }
        lock.unlock()
        if shouldCancelNow {
            progress.cancel()
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let pending = progress
        progress = nil
        lock.unlock()
        pending?.cancel()
    }
}

@MainActor
public enum WorkspaceFileDropImporter {
    private static let maxBatchTotalBytes: Int = 15 * 1024 * 1024

    public static func importDroppedProviders(
        _ providers: [NSItemProvider],
        into workspace: WorkspaceManager,
        projectAgent: ProjectAgentService,
        targetSubfolder: String? = nil
    ) async -> (importedPaths: [String], skippedReasons: [String]) {
        guard !providers.isEmpty else {
            return ([], [])
        }
        guard !workspace.isApplyingAgentCheckpoint else {
            return ([], [L10n.tr("Workspace đang áp dụng checkpoint khác.", "Another workspace checkpoint is already in progress.")])
        }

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
                    "Invalid or sensitive target subfolder: \(effectiveSubfolder)"
                )])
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
                "Capped batch import to \(WorkspaceDropImportPolicy.maxBatchDropFiles) files per drop."
            ))
            cappedProviders = providers.prefix(WorkspaceDropImportPolicy.maxBatchDropFiles)
        } else {
            cappedProviders = providers[...]
        }

        var loadedItems: [(cleanName: String, content: String)] = []
        var cumulativeUTF8Bytes = 0
        for provider in cappedProviders {
            if Task.isCancelled {
                return ([], skippedReasons)
            }
            var readOutcome: DroppedProviderReadOutcome
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let droppedURL = await loadDroppedFileURL(from: provider) {
                    if Task.isCancelled {
                        return ([], skippedReasons)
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
                    return ([], skippedReasons)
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
                return ([], skippedReasons)
            }

            switch readOutcome {
            case .loaded(let cleanName, let content):
                let fileUTF8Bytes = content.utf8.count
                if cumulativeUTF8Bytes + fileUTF8Bytes > WorkspaceFileDropImporter.maxBatchTotalBytes {
                    skippedReasons.append(L10n.tr(
                        "Bỏ qua \(cleanName): vượt ngân sách tổng 15 MiB cho mỗi lượt kéo thả.",
                        "Skipped \(cleanName): exceeds 15 MiB cumulative batch drop budget."
                    ))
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
            return ([], skippedReasons)
        }

        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
              !workspace.isApplyingAgentCheckpoint else {
            skippedReasons.append(L10n.tr(
                "Workspace đã thay đổi trong lúc nhập tệp.",
                "Workspace changed or became busy during drop import."
            ))
            return ([], skippedReasons)
        }

        if workspace.openTabs.contains(where: { $0.requiresDiskReview && $0.isDirty }) {
            skippedReasons.append(L10n.tr(
                "Hãy giải quyết xung đột đĩa ở tab đang mở trước khi nhập tệp.",
                "Resolve pending disk review in open tabs before importing files."
            ))
            return ([], skippedReasons)
        }

        var existingPaths = await Task.detached(priority: .userInitiated) {
            ProductivityFileSafetyHelper.collectWorkspaceRelativePaths(root: capturedRoot, rootCanon: capturedRootCanon)
        }.value

        guard !Task.isCancelled else {
            return ([], skippedReasons)
        }

        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
              !workspace.isApplyingAgentCheckpoint else {
            skippedReasons.append(L10n.tr(
                "Workspace đã thay đổi trong lúc kiểm tra tên tệp.",
                "Workspace changed while preparing imported file paths."
            ))
            return ([], skippedReasons)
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
                    "Could not assign a collision-free safe path for \(item.cleanName)."
                ))
                continue
            }
            changes.append(ProjectFileChange(path: finalRelPath, before: nil, after: item.content))
        }

        guard !Task.isCancelled, !changes.isEmpty else {
            return ([], skippedReasons)
        }

        guard WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
              !workspace.isApplyingAgentCheckpoint else {
            skippedReasons.append(L10n.tr(
                "Workspace đã thay đổi trước khi lưu checkpoint.",
                "Workspace changed before atomic checkpoint commit."
            ))
            return ([], skippedReasons)
        }

        do {
            try await projectAgent.applyVPSChanges(
                changes,
                label: "Drop Import • \(changes.count) file\(changes.count == 1 ? "" : "s")",
                workspace: workspace
            )
            return (changes.map(\.path), skippedReasons)
        } catch {
            skippedReasons.append(error.localizedDescription)
            return ([], skippedReasons)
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
                let progress = provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.item.identifier) { url, _, error in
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

// MARK: - Full-Screen AirPlay Code Walkthrough Presenter (#36)

private struct CodeWalkthroughPresenterView: View {
    @Environment(\.dismiss) private var dismiss

    let deck: CodeWalkthroughDeck
    let slideLines: [String: [(lineNumber: Int, text: String)]]
    let initialSlideIndex: Int

    @State private var currentIndex: Int
    @State private var codeFontSize: CGFloat = 17
    @State private var showSpeakerNotes: Bool = true
    @State private var capturedPreviousIdleTimer: Bool? = nil

    init(
        deck: CodeWalkthroughDeck,
        slideLines: [String: [(lineNumber: Int, text: String)]],
        initialSlideIndex: Int = 0
    ) {
        self.deck = deck
        self.slideLines = slideLines
        self.initialSlideIndex = initialSlideIndex
        let safeIndex = deck.slides.isEmpty ? 0 : max(0, min(initialSlideIndex, deck.slides.count - 1))
        self._currentIndex = State(initialValue: safeIndex)
    }

    private var activeSlide: CodeWalkthroughSlide? {
        guard currentIndex >= 0, currentIndex < deck.slides.count else { return nil }
        return deck.slides[currentIndex]
    }

    private var progressFraction: Double {
        guard !deck.slides.isEmpty else { return 0 }
        return Double(currentIndex + 1) / Double(deck.slides.count)
    }

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.06, blue: 0.12)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                presenterTopBar

                // Slide Progress Bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.white.opacity(0.12))
                        Rectangle()
                            .fill(Color(red: 0.22, green: 0.74, blue: 0.97))
                            .frame(width: max(0, geo.size.width * progressFraction))
                    }
                }
                .frame(height: 3)

                if let slide = activeSlide {
                    presenterSlideStage(slide)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "airplayvideo")
                            .font(.system(size: 40))
                            .foregroundColor(Color.white.opacity(0.5))
                        Text(L10n.tr("Không có slide nào để trình chiếu.", "No slides in this walkthrough deck."))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                presenterBottomControls
            }
        }
        .onAppear {
            if capturedPreviousIdleTimer == nil {
                capturedPreviousIdleTimer = UIApplication.shared.isIdleTimerDisabled
            }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            if let original = capturedPreviousIdleTimer {
                UIApplication.shared.isIdleTimerDisabled = original
                capturedPreviousIdleTimer = nil
            }
        }
    }

    private var presenterTopBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "airplayvideo")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                    Text(deck.title)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                if let slide = activeSlide {
                    HStack(spacing: 6) {
                        Text(slide.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(red: 0.56, green: 0.84, blue: 1.0))
                            .lineLimit(1)
                        if !slide.relativePath.isEmpty {
                            Text("• \(slide.relativePath) (L\(slide.startLine)–\(slide.endLine))")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    codeFontSize = max(12, codeFontSize - 2)
                } label: {
                    Text("A-")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.12))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Button {
                    codeFontSize = min(30, codeFontSize + 2)
                } label: {
                    Text("A+")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.12))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Button {
                    showSpeakerNotes.toggle()
                } label: {
                    Image(systemName: "note.text")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(showSpeakerNotes ? Color(red: 0.22, green: 0.74, blue: 0.97) : .white)
                        .padding(7)
                        .background(Color.white.opacity(showSpeakerNotes ? 0.2 : 0.1))
                        .cornerRadius(7)
                }
                .buttonStyle(.plain)

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .padding(7)
                        .background(Color.red.opacity(0.72))
                        .cornerRadius(7)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(red: 0.06, green: 0.09, blue: 0.17))
    }

    @ViewBuilder
    private func presenterSlideStage(_ slide: CodeWalkthroughSlide) -> some View {
        let lines = slideLines[slide.id] ?? []

        VStack(spacing: 0) {
            if lines.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.fill")
                        .font(.system(size: 32))
                        .foregroundColor(Color.white.opacity(0.4))
                    Text(L10n.tr(
                        "Không tìm thấy nội dung code cho slide này (tệp bị thiếu, là symlink hoặc vượt giới hạn).",
                        "No code lines available for this slide (missing file, symlink, or snippet empty)."
                    ))
                    .font(.system(size: 13))
                    .foregroundColor(Color.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.vertical, .horizontal], showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(lines, id: \.lineNumber) { row in
                            HStack(alignment: .top, spacing: 14) {
                                Text("\(row.lineNumber)")
                                    .font(.system(size: max(11, codeFontSize - 2), weight: .medium, design: .monospaced))
                                    .foregroundColor(Color(red: 0.45, green: 0.54, blue: 0.68))
                                    .frame(minWidth: 38, alignment: .trailing)

                                Text(row.text.isEmpty ? " " : row.text)
                                    .font(.system(size: codeFontSize, weight: .regular, design: .monospaced))
                                    .foregroundColor(Color(red: 0.91, green: 0.95, blue: 0.99))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.vertical, 16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if showSpeakerNotes && !slide.speakerNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "note.text")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                        Text(L10n.tr("Ghi chú thuyết trình", "Speaker Notes"))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(red: 0.22, green: 0.74, blue: 0.97))
                        Spacer()
                    }
                    ScrollView {
                        Text(slide.speakerNotes)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundColor(Color.white.opacity(0.9))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 96)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(red: 0.08, green: 0.13, blue: 0.24))
                .overlay(
                    Rectangle()
                        .frame(height: 1)
                        .foregroundColor(Color.white.opacity(0.12)),
                    alignment: .top
                )
            }
        }
    }

    private var presenterBottomControls: some View {
        HStack(spacing: 12) {
            Button {
                if currentIndex > 0 {
                    currentIndex -= 1
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                    Text(L10n.tr("Trước", "Prev"))
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.white.opacity(currentIndex > 0 ? 0.16 : 0.06))
                .cornerRadius(9)
            }
            .buttonStyle(.plain)
            .disabled(currentIndex <= 0)
            .keyboardShortcut(.leftArrow, modifiers: [])

            Spacer()

            Menu {
                ForEach(Array(deck.slides.enumerated()), id: \.element.id) { idx, slide in
                    Button {
                        currentIndex = idx
                    } label: {
                        Text("\(idx + 1). \(slide.title)")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "list.number")
                    Text("\(deck.slides.isEmpty ? 0 : currentIndex + 1) / \(deck.slides.count)")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.12))
                .cornerRadius(9)
            }

            Spacer()

            Button {
                if currentIndex + 1 < deck.slides.count {
                    currentIndex += 1
                }
            } label: {
                HStack(spacing: 6) {
                    Text(L10n.tr("Tiếp", "Next"))
                    Image(systemName: "chevron.right")
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(red: 0.12, green: 0.56, blue: 0.92).opacity(currentIndex + 1 < deck.slides.count ? 1.0 : 0.35))
                .cornerRadius(9)
            }
            .buttonStyle(.plain)
            .disabled(currentIndex + 1 >= deck.slides.count)
            .keyboardShortcut(.rightArrow, modifiers: [])
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(red: 0.06, green: 0.09, blue: 0.17))
    }
}

// MARK: - Unified Productivity, Walkthrough, Onboarding Tour & iPad Pro Sheet (#35–#38)

public struct ProductivityAndTourSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var workspace: WorkspaceManager
    @ObservedObject var projectAgent: ProjectAgentService

    private let onJumpToLocation: ((String, Int) -> Void)?
    private let onRunActiveFile: (() -> Void)?
    private let onOpenAIAssistant: (() -> Void)?

    private static let activityLogDefaultsKey = "3012.productivity.activityLog.v1"
    private static let tourCompletedDefaultsKey = "3012.onboarding.tourCompleted.v1"

    private enum StudioTab: Int, CaseIterable {
        case walkthrough = 0
        case pomodoro = 1
        case tour = 2
        case ipadPro = 3
    }

    @State private var selectedTab: StudioTab
    @State private var actionNotice: String? = nil
    @State private var errorNotice: String? = nil

    // Tab 0 — AirPlay Code Walkthrough (#36)
    @State private var deck: CodeWalkthroughDeck = CodeWalkthroughDeck(
        title: "Code Walkthrough",
        subtitle: "",
        slides: []
    )
    @State private var slideCodeCache: [String: [(lineNumber: Int, text: String)]] = [:]
    @State private var isLoadingDeck: Bool = false
    @State private var isSavingDeck: Bool = false
    @State private var hasInitializedDeck: Bool = false
    @State private var deckTask: Task<Void, Never>? = nil
    @State private var deckRunID: UInt64 = 0
    @State private var showPresenter: Bool = false
    @State private var presenterStartIndex: Int = 0
    @State private var isEditingSlide: Bool = false
    @State private var editingSlideID: String? = nil
    @State private var draftSlideTitle: String = ""
    @State private var draftSlidePath: String = ""
    @State private var draftSlideStartLine: String = "1"
    @State private var draftSlideEndLine: String = "35"
    @State private var draftSlideNotes: String = ""
    @State private var draftSlideSnippet: String = ""

    // Tab 1 — Focus Pomodoro & Dev Analytics (#37)
    @State private var pomodoroState: PomodoroState = PomodoroState.initial(preset: .classic25_5, activeLanguage: "Swift")
    @State private var pomodoroTimerTask: Task<Void, Never>? = nil
    @State private var pomodoroTimerRunID: UInt64 = 0
    @State private var lastTimerTickDate: Date = Date()
    @State private var activityRecords: [DevActivitySessionRecord] = []
    @State private var activitySummary: DevActivitySummary = DevActivitySummary(
        totalSeconds: 0,
        todaySeconds: 0,
        completedPomodoros: 0,
        currentStreakDays: 0,
        longestStreakDays: 0,
        byLanguage: []
    )
    @State private var showResetActivityAlert: Bool = false

    // Tab 2 — 30s Interactive Onboarding Tour (#38)
    @State private var isTourCompleted: Bool = false
    @State private var isSandboxReady: Bool = false
    @State private var isCreatingSandbox: Bool = false
    @State private var completedTourStepIDs: Set<String> = []
    @State private var sandboxCheckTask: Task<Void, Never>? = nil
    @State private var sandboxCheckRunID: UInt64 = 0
    @State private var saveDeckTask: Task<Void, Never>? = nil
    @State private var saveDeckRunID: UInt64 = 0
    @State private var sandboxCreateTask: Task<Void, Never>? = nil
    @State private var sandboxCreateRunID: UInt64 = 0
    @State private var dropImportTask: Task<Void, Never>? = nil
    @State private var dropImportRunID: UInt64 = 0

    // Tab 3 — iPadOS Desktop Pro & Drop Zone (#35)
    @State private var isDropTargeted: Bool = false
    @State private var isImportingDrop: Bool = false
    @State private var dropTargetSubfolder: String = ""
    @State private var lastImportedPaths: [String] = []
    @State private var lastSkippedReasons: [String] = []
    @State private var shortcutSearchQuery: String = ""
    @State private var selectedShortcutCategory: String = "All"

    @MainActor
    public init(
        workspace: WorkspaceManager,
        projectAgent: ProjectAgentService,
        initialTab: Int = 0,
        onJumpToLocation: ((String, Int) -> Void)? = nil,
        onRunActiveFile: (() -> Void)? = nil,
        onOpenAIAssistant: (() -> Void)? = nil
    ) {
        self.workspace = workspace
        self.projectAgent = projectAgent
        self.onJumpToLocation = onJumpToLocation
        self.onRunActiveFile = onRunActiveFile
        self.onOpenAIAssistant = onOpenAIAssistant
        self._selectedTab = State(initialValue: StudioTab(rawValue: initialTab) ?? .walkthrough)
    }

    public var body: some View {
        CompatibleNavigationContainer {
            VStack(spacing: 0) {
                Picker("Productivity Tab", selection: $selectedTab) {
                    Text(L10n.tr("Walkthrough", "Walkthrough")).tag(StudioTab.walkthrough)
                    Text(L10n.tr("Pomodoro", "Pomodoro")).tag(StudioTab.pomodoro)
                    Text(L10n.tr("Tour 30s", "30s Tour")).tag(StudioTab.tour)
                    Text(L10n.tr("iPad Pro", "iPad Pro")).tag(StudioTab.ipadPro)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                if let notice = actionNotice {
                    bannerRow(text: notice, isError: false) {
                        actionNotice = nil
                    }
                }
                if let err = errorNotice {
                    bannerRow(text: err, isError: true) {
                        errorNotice = nil
                    }
                }

                Divider()

                switch selectedTab {
                case .walkthrough:
                    walkthroughTab
                case .pomodoro:
                    pomodoroTab
                case .tour:
                    onboardingTourTab
                case .ipadPro:
                    iPadProTab
                }
            }
            .studioKeyboardDismissToolbar(isVietnamese: AppLanguage.current == .vietnamese)
            .navigationTitle(L10n.tr("Năng suất, Slide & iPad Pro", "Productivity, Slides & iPad Pro"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Đóng", "Done")) {
                        dismiss()
                    }
                }
            }
            .fullScreenCover(isPresented: $showPresenter) {
                CodeWalkthroughPresenterView(
                    deck: deck,
                    slideLines: slideCodeCache,
                    initialSlideIndex: presenterStartIndex
                )
            }
            .alert(
                L10n.tr("Xóa lịch sử tập trung & thống kê?", "Reset Dev Activity & Pomodoro Stats?"),
                isPresented: $showResetActivityAlert
            ) {
                Button(L10n.tr("Hủy", "Cancel"), role: .cancel) {}
                Button(L10n.tr("Xóa toàn bộ", "Reset All"), role: .destructive) {
                    resetActivityHistory()
                }
            } message: {
                Text(L10n.tr(
                    "Toàn bộ thống kê thời gian code theo ngôn ngữ, streak ngày và số phiên Pomodoro sẽ bị xóa khỏi thiết bị này.",
                    "All recorded coding durations, language breakdown, streaks, and completed Pomodoro counts will be cleared on this device."
                ))
            }
            .onAppear {
                syncDetectedLanguage()
                loadActivityRecordsFromDefaults()
                isTourCompleted = UserDefaults.standard.bool(forKey: ProductivityAndTourSheet.tourCompletedDefaultsKey)
                refreshSandboxAvailability()
                if !hasInitializedDeck {
                    hasInitializedDeck = true
                    loadWalkthroughDeckFromWorkspace(silentIfMissing: true)
                }
            }
            .onDisappear {
                cancelAllBackgroundTasks()
            }
            .onChange(of: workspace.activeTabID) { _ in
                syncDetectedLanguage()
            }
            .onChange(of: workspace.rootURL) { _ in
                deckTask?.cancel()
                deckTask = nil
                saveDeckTask?.cancel()
                saveDeckTask = nil
                sandboxCreateTask?.cancel()
                sandboxCreateTask = nil
                dropImportTask?.cancel()
                dropImportTask = nil
                sandboxCheckTask?.cancel()
                sandboxCheckTask = nil
                deckRunID &+= 1
                saveDeckRunID &+= 1
                sandboxCreateRunID &+= 1
                dropImportRunID &+= 1
                sandboxCheckRunID &+= 1
                isLoadingDeck = false
                isSavingDeck = false
                isCreatingSandbox = false
                isImportingDrop = false
                slideCodeCache = [:]
                deck = CodeWalkthroughDeck(title: "\(workspace.workspaceDisplayName) Code Walkthrough", subtitle: "", slides: [])
                lastImportedPaths = []
                lastSkippedReasons = []
                refreshSandboxAvailability()
                loadWalkthroughDeckFromWorkspace(silentIfMissing: true)
            }
        }
    }

    // MARK: - Tab 0: AirPlay Code Walkthrough (#36)

    private var walkthroughTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Deck header & controls
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "airplayvideo")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Trình chiếu Code (AirPlay Slides)", "AirPlay Code Walkthrough Slides"))
                                .font(.system(size: 13.5, weight: .bold))
                            Text(CodeWalkthroughCore.deckRelativePath)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text("\(deck.slides.count) / \(CodeWalkthroughCore.maxSlides)")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundColor(.accentColor)
                            .cornerRadius(6)
                    }

                    TextField(
                        L10n.tr("Tiêu đề bộ Slide", "Deck Title"),
                        text: $deck.title
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .textFieldStyle(.roundedBorder)

                    TextField(
                        L10n.tr("Mô tả ngắn (tuỳ chọn)", "Subtitle (optional)"),
                        text: $deck.subtitle
                    )
                    .font(.system(size: 12))
                    .textFieldStyle(.roundedBorder)

                    IDEActionButton(prominence: .prominent, tint: .accentColor) {
                        presentWalkthrough(startingAt: 0)
                    } label: {
                        Image(systemName: "airplayvideo")
                        Text(L10n.tr("Trình chiếu Toàn Màn Hình (AirPlay)", "Present Full-Screen (AirPlay)"))
                    }
                    .disabled(deck.slides.isEmpty || isLoadingDeck)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            IDEPillButton(prominence: .secondary, tint: .purple) {
                                autoGenerateWalkthroughDeck()
                            } label: {
                                if isLoadingDeck {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "rectangle.stack.badge.plus")
                                }
                                Text(L10n.tr("Tự tạo Deck", "Auto-Generate"))
                            }
                            .disabled(isLoadingDeck || isSavingDeck)

                            IDEPillButton(prominence: .secondary, tint: .blue) {
                                loadWalkthroughDeckFromWorkspace(silentIfMissing: false)
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                Text(L10n.tr("Tải JSON", "Load JSON"))
                            }
                            .disabled(isLoadingDeck || isSavingDeck)

                            IDEPillButton(prominence: .secondary, tint: .green) {
                                saveWalkthroughDeckAtomically()
                            } label: {
                                if isSavingDeck {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: "square.and.arrow.down")
                                }
                                Text(L10n.tr("Lưu Deck", "Save Deck"))
                            }
                            .disabled(isSavingDeck || isLoadingDeck || workspace.isApplyingAgentCheckpoint)

                            IDEPillButton(prominence: .secondary, tint: .orange) {
                                beginAddingSlide()
                            } label: {
                                Image(systemName: "plus")
                                Text(L10n.tr("Thêm Slide", "Add Slide"))
                            }
                            .disabled(deck.slides.count >= CodeWalkthroughCore.maxSlides)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                if isEditingSlide {
                    slideEditorCard
                }

                // Slide list
                if deck.slides.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 30))
                            .foregroundColor(.secondary)
                        Text(L10n.tr(
                            "Chưa có slide nào. Bấm \"Tự tạo Deck\" để quét mã nguồn dự án hoặc \"Thêm Slide\" thủ công.",
                            "No slides yet. Tap \"Auto-Generate\" to build slides from safe workspace files or add one manually."
                        ))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(22)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(12)
                } else {
                    ForEach(Array(deck.slides.enumerated()), id: \.element.id) { index, slide in
                        walkthroughSlideCard(slide: slide, index: index)
                    }
                }
            }
            .padding(12)
        }
    }

    private var slideEditorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(editingSlideID == nil
                     ? L10n.tr("Thêm Slide mới", "Add New Slide")
                     : L10n.tr("Chỉnh sửa Slide", "Edit Slide"))
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Button(L10n.tr("Hủy", "Cancel")) {
                    isEditingSlide = false
                    editingSlideID = nil
                }
                .font(.system(size: 12, weight: .semibold))
            }

            TextField(L10n.tr("Tiêu đề slide", "Slide Title"), text: $draftSlideTitle)
                .font(.system(size: 12.5))
                .textFieldStyle(.roundedBorder)

            TextField(L10n.tr("Đường dẫn tương đối (vd: Sources/App.swift)", "Relative path (e.g. Sources/App.swift)"), text: $draftSlidePath)
                .font(.system(size: 12, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Từ dòng", "Start Line"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                    TextField("1", text: $draftSlideStartLine)
                        .keyboardType(.numberPad)
                        .font(.system(size: 12, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("Đến dòng", "End Line"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                    TextField("35", text: $draftSlideEndLine)
                        .keyboardType(.numberPad)
                        .font(.system(size: 12, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("Ghi chú thuyết trình (Speaker Notes)", "Speaker Notes"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                TextEditor(text: $draftSlideNotes)
                    .font(.system(size: 12))
                    .frame(height: 68)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("Đoạn code ghi đè (tuỳ chọn — dùng nếu không chọn tệp)", "Code Snippet Override (optional — used if path is empty)"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                TextEditor(text: $draftSlideSnippet)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(height: 76)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
            }

            IDEActionButton(prominence: .prominent, tint: .accentColor, compact: true) {
                commitDraftSlide()
            } label: {
                Image(systemName: "checkmark.circle.fill")
                Text(L10n.tr("Lưu Slide vào Deck", "Apply Slide Changes"))
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
        )
        .cornerRadius(12)
    }

    @ViewBuilder
    private func walkthroughSlideCard(slide: CodeWalkthroughSlide, index: Int) -> some View {
        let cachedLines = slideCodeCache[slide.id] ?? []
        let canJump = CodeWalkthroughCore.isAllowedSlideRelativePath(slide.relativePath)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text("\(index + 1)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor)
                    .cornerRadius(6)

                VStack(alignment: .leading, spacing: 2) {
                    Text(slide.title)
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1)
                    if !slide.relativePath.isEmpty {
                        Text("\(slide.relativePath) • L\(slide.startLine)–\(slide.endLine)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(L10n.tr("Đoạn mã nhúng trực tiếp", "Embedded code snippet"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                HStack(spacing: 4) {
                    Button {
                        moveSlide(at: index, direction: -1)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(Color.secondary.opacity(0.14))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)

                    Button {
                        moveSlide(at: index, direction: 1)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(Color.secondary.opacity(0.14))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .disabled(index + 1 >= deck.slides.count)

                    Button {
                        beginEditingSlide(slide)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(Color.blue.opacity(0.14))
                            .foregroundColor(.blue)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)

                    Button {
                        deleteSlide(id: slide.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(Color.red.opacity(0.14))
                            .foregroundColor(.red)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }

            if !slide.speakerNotes.isEmpty {
                Text(slide.speakerNotes)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Text(L10n.tr("\(cachedLines.count) dòng đã tải", "\(cachedLines.count) lines ready"))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(cachedLines.isEmpty ? .orange : .green)

                Spacer()

                if canJump {
                    IDEPillButton(prominence: .secondary, tint: .secondary) {
                        _ = safeOpenWorkspaceFile(relativePath: slide.relativePath, line: slide.startLine)
                    } label: {
                        Image(systemName: "arrow.right.circle.fill")
                        Text(L10n.tr("Mở file", "Open"))
                    }
                }

                IDEPillButton(prominence: .secondary, tint: .accentColor) {
                    presentWalkthrough(startingAt: index)
                } label: {
                    Image(systemName: "play.fill")
                    Text(L10n.tr("Chiếu từ đây", "Present"))
                }
                .disabled(isLoadingDeck)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Tab 1: Focus Pomodoro & Dev Activity Analytics (#37)

    private var pomodoroTab: some View {
        let presetBinding = Binding<PomodoroPreset>(
            get: { pomodoroState.preset },
            set: { newPreset in
                selectPomodoroPreset(newPreset)
            }
        )
        let phaseColor = pomodoroPhaseColor(pomodoroState.phase)
        let elapsedWorkSeconds = pomodoroState.phase == .work
            ? max(0, pomodoroState.totalPhaseSeconds - pomodoroState.remainingSeconds)
            : 0

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Timer Card
                VStack(spacing: 14) {
                    Picker("Pomodoro Preset", selection: presetBinding) {
                        ForEach(PomodoroPreset.allCases) { preset in
                            Text(preset.shortLabel).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        Text(pomodoroPhaseLocalizedTitle(pomodoroState.phase))
                            .font(.system(size: 11.5, weight: .bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(phaseColor.opacity(0.16))
                            .foregroundColor(phaseColor)
                            .cornerRadius(999)

                        Text(pomodoroState.activeLanguage)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.secondary.opacity(0.14))
                            .foregroundColor(.primary)
                            .cornerRadius(999)

                        Spacer()

                        Text(L10n.tr(
                            "Phiên #\(pomodoroState.completedWorkSessions + 1)",
                            "Session #\(pomodoroState.completedWorkSessions + 1)"
                        ))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(.secondary)
                    }

                    // Circular progress ring
                    ZStack {
                        Circle()
                            .stroke(phaseColor.opacity(0.18), lineWidth: 12)

                        Circle()
                            .trim(from: 0, to: CGFloat(pomodoroState.progress))
                            .stroke(
                                phaseColor,
                                style: StrokeStyle(lineWidth: 12, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.25), value: pomodoroState.progress)

                        VStack(spacing: 4) {
                            Text(pomodoroState.formattedRemaining)
                                .font(.system(size: 38, weight: .bold, design: .monospaced))
                            Text(pomodoroState.isRunning
                                 ? L10n.tr("Đang tập trung...", "Focusing...")
                                 : L10n.tr("Sẵn sàng", "Ready"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(width: 176, height: 176)
                    .padding(.vertical, 4)

                    // Action buttons
                    HStack(spacing: 10) {
                        IDEActionButton(
                            prominence: .prominent,
                            tint: pomodoroState.isRunning ? .orange : phaseColor,
                            compact: true
                        ) {
                            if pomodoroState.isRunning {
                                pausePomodoroTimer()
                            } else {
                                startPomodoroTimer()
                            }
                        } label: {
                            Image(systemName: pomodoroState.isRunning ? "pause.fill" : "play.fill")
                            Text(pomodoroState.isRunning
                                 ? L10n.tr("Tạm dừng", "Pause")
                                 : L10n.tr("Bắt đầu", "Start"))
                        }

                        IDEActionButton(
                            prominence: .secondary,
                            tint: .secondary,
                            fullWidth: false,
                            compact: true
                        ) {
                            skipPomodoroPhase()
                        } label: {
                            Image(systemName: "forward.end.fill")
                            Text(L10n.tr("Bỏ qua", "Skip"))
                        }

                        IDEActionButton(
                            prominence: .secondary,
                            tint: .secondary,
                            fullWidth: false,
                            compact: true
                        ) {
                            resetPomodoroPhase()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                    }

                    if elapsedWorkSeconds >= 60 {
                        IDEPillButton(prominence: .secondary, tint: .green) {
                            logPartialElapsedFocus()
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                            Text(L10n.tr(
                                "Ghi nhận \(PomodoroAndActivityCore.formatDuration(elapsedWorkSeconds)) đã tập trung",
                                "Log \(PomodoroAndActivityCore.formatDuration(elapsedWorkSeconds)) Focused"
                            ))
                        }
                    }
                }
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Stats cards (2x2)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        analyticsMetricCard(
                            title: L10n.tr("Hôm nay", "Today"),
                            value: PomodoroAndActivityCore.formatDuration(activitySummary.todaySeconds),
                            icon: "clock.fill",
                            color: .blue
                        )
                        analyticsMetricCard(
                            title: L10n.tr("Chuỗi ngày", "Streak"),
                            value: L10n.tr("\(activitySummary.currentStreakDays) ngày", "\(activitySummary.currentStreakDays)d"),
                            icon: "flame.fill",
                            color: .orange
                        )
                    }
                    HStack(spacing: 8) {
                        analyticsMetricCard(
                            title: L10n.tr("Kỷ lục chuỗi", "Best Streak"),
                            value: L10n.tr("\(activitySummary.longestStreakDays) ngày", "\(activitySummary.longestStreakDays)d"),
                            icon: "star.fill",
                            color: Color(red: 0.78, green: 0.54, blue: 0.0)
                        )
                        analyticsMetricCard(
                            title: L10n.tr("Pomodoro", "Pomodoros"),
                            value: "\(activitySummary.completedPomodoros)",
                            icon: "timer",
                            color: .green
                        )
                    }
                }

                // Per-language bar chart
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "chart.bar.fill")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Thời gian theo ngôn ngữ", "Focus Time by Language"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text(PomodoroAndActivityCore.formatDuration(activitySummary.totalSeconds))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    if activitySummary.byLanguage.isEmpty {
                        Text(L10n.tr(
                            "Hoàn thành một phiên Focus Pomodoro để ghi nhận biểu đồ thời gian lập trình theo ngôn ngữ.",
                            "Complete a Focus Pomodoro session to populate your per-language coding breakdown."
                        ))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 6)
                    } else {
                        ForEach(activitySummary.byLanguage.prefix(8)) { item in
                            languageBarRow(item)
                        }
                    }

                    Divider()

                    HStack {
                        Text(L10n.tr(
                            "\(activityRecords.count) bản ghi hoạt động",
                            "\(activityRecords.count) logged session\(activityRecords.count == 1 ? "" : "s")"
                        ))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)

                        Spacer()

                        IDEPillButton(prominence: .destructive, tint: .red) {
                            showResetActivityAlert = true
                        } label: {
                            Image(systemName: "trash")
                            Text(L10n.tr("Xóa thống kê", "Reset Activity"))
                        }
                        .disabled(activityRecords.isEmpty)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)
            }
            .padding(12)
        }
    }

    private func analyticsMetricCard(title: String, value: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(0.14))
                .cornerRadius(8)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(10)
    }

    private func languageBarRow(_ item: LanguageTimeSummary) -> some View {
        let fraction = max(0.02, min(1.0, item.percentage / 100.0))
        let barColor = languageAccentColor(item.language)

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle()
                    .fill(barColor)
                    .frame(width: 8, height: 8)
                Text(item.language)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(PomodoroAndActivityCore.formatDuration(item.totalSeconds)) (\(Int(item.percentage.rounded()))%)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.15))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * CGFloat(fraction)))
                }
            }
            .frame(height: 8)
        }
    }

    // MARK: - Tab 2: 30s Interactive Onboarding Tour (#38)

    private var onboardingTourTab: some View {
        let totalSteps = OnboardingTourCore.steps.count
        let doneCount = isTourCompleted ? totalSteps : completedTourStepIDs.count
        let tourProgress = totalSteps > 0 ? Double(doneCount) / Double(totalSteps) : 0

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Header card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: isTourCompleted ? "checkmark.circle.fill" : "map")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(isTourCompleted ? .green : .accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("Tour tương tác 30 giây", "30-Second Interactive Onboarding Tour"))
                                .font(.system(size: 13.5, weight: .bold))
                            Text(isTourCompleted
                                 ? L10n.tr("Bạn đã hoàn thành tour khởi động nhanh!", "Tour completed! Revisit any step anytime.")
                                 : L10n.tr("Trải nghiệm Live Server, Python Runner, AI Agent & Checkpoints.", "Try Live Server, 1-Tap Runner, AI Agent & Checkpoints hands-on."))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text("\(doneCount)/\(totalSteps)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background((isTourCompleted ? Color.green : Color.accentColor).opacity(0.15))
                            .foregroundColor(isTourCompleted ? .green : .accentColor)
                            .cornerRadius(6)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.secondary.opacity(0.16))
                            Capsule()
                                .fill(isTourCompleted ? Color.green : Color.accentColor)
                                .frame(width: max(0, geo.size.width * CGFloat(tourProgress)))
                        }
                    }
                    .frame(height: 7)

                    HStack(spacing: 8) {
                        IDEActionButton(prominence: .prominent, tint: .accentColor, compact: true) {
                            createDemoTourSandboxAtomically()
                        } label: {
                            if isCreatingSandbox {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "folder.badge.plus")
                            }
                            Text(isSandboxReady
                                 ? L10n.tr("Làm mới \(OnboardingTourCore.demoFolderName)", "Refresh \(OnboardingTourCore.demoFolderName)")
                                 : L10n.tr("Tạo Sandbox \(OnboardingTourCore.demoFolderName)", "Create \(OnboardingTourCore.demoFolderName) Sandbox"))
                        }
                        .disabled(isCreatingSandbox || workspace.isApplyingAgentCheckpoint)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: isSandboxReady ? "checkmark.shield.fill" : "doc.badge.plus")
                            .font(.system(size: 11))
                            .foregroundColor(isSandboxReady ? .green : .secondary)
                        Text(isSandboxReady
                             ? L10n.tr("Đã sẵn sàng 4 tệp mẫu trong \(OnboardingTourCore.demoFolderName)/", "4 starter files ready inside \(OnboardingTourCore.demoFolderName)/")
                             : L10n.tr("Ghi nguyên tử qua ProjectAgent Checkpoint (4 tệp mẫu).", "Writes 4 starter files atomically via ProjectAgent Checkpoint."))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // 5 Tour Step Cards
                ForEach(OnboardingTourCore.steps) { step in
                    onboardingStepCard(step)
                }

                // Mark Complete / Reset Tour toggle
                IDEActionButton(
                    prominence: isTourCompleted ? .secondary : .prominent,
                    tint: isTourCompleted ? .secondary : .green,
                    compact: true
                ) {
                    toggleTourCompleted()
                } label: {
                    Image(systemName: isTourCompleted ? "arrow.counterclockwise" : "checkmark.circle.fill")
                    Text(isTourCompleted
                         ? L10n.tr("Đặt lại trạng thái Tour", "Restart Tour Progress")
                         : L10n.tr("Đánh dấu đã hoàn thành Tour", "Mark Tour Complete"))
                }
            }
            .padding(12)
        }
    }

    private func onboardingStepCard(_ step: OnboardingTourStep) -> some View {
        let isDone = isTourCompleted || completedTourStepIDs.contains(step.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    toggleStepCompleted(step.id)
                } label: {
                    Image(systemName: isDone ? "checkmark.circle.fill" : step.iconName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(isDone ? .green : .accentColor)
                        .frame(width: 34, height: 34)
                        .background((isDone ? Color.green : Color.accentColor).opacity(0.14))
                        .cornerRadius(9)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("0\(step.stepIndex)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                        Text(step.title)
                            .font(.system(size: 13, weight: .bold))
                            .lineLimit(1)
                    }
                    Text(step.summary)
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineLimit(3)
                }

                Spacer(minLength: 0)
            }

            HStack {
                Text(step.targetRelativePath)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Spacer()

                IDEPillButton(prominence: .secondary, tint: .accentColor) {
                    performTourStepAction(step)
                } label: {
                    Image(systemName: "arrow.right.circle.fill")
                    Text(step.actionLabel)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Tab 3: iPadOS Desktop Pro & Drop Zone (#35)

    private var iPadProTab: some View {
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        let supportsMultipleScenes = currentMultipleScenesEnabled()
        let categories = ["All", "Navigation", "Editor", "Run & Debug", "AI & Git"]
        let filteredShortcuts = filteredKeyboardShortcuts()

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Device & iPadOS Pro Readiness Card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: isIPad ? "ipad.landscape" : "iphone")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundColor(.accentColor)
                            .frame(width: 42, height: 42)
                            .background(Color.accentColor.opacity(0.14))
                            .cornerRadius(10)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(isIPad
                                 ? L10n.tr("iPadOS Desktop Pro đang hoạt động", "iPadOS Desktop Pro Active")
                                 : L10n.tr("Chế độ iPhone (Hỗ trợ bàn phím & Kéo thả)", "iPhone Mode (Keyboard & Drop Ready)"))
                                .font(.system(size: 13.5, weight: .bold))
                            Text(supportsMultipleScenes
                                 ? L10n.tr("Đa cửa sổ (Multiple Scenes): Đã bật", "Multiple Scenes: Enabled")
                                 : L10n.tr("Đa cửa sổ (Multiple Scenes): Chế độ đơn cửa sổ tối ưu RAM", "Multiple Scenes: Single-scene memory-safe mode"))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            readinessBadge(icon: "rectangle.on.rectangle", title: "Split View", active: true)
                            readinessBadge(icon: "keyboard", title: "Magic Keyboard", active: true)
                            readinessBadge(icon: "tray.and.arrow.down.fill", title: "Drag & Drop", active: true)
                            readinessBadge(icon: "airplayvideo", title: "AirPlay", active: true)
                        }
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Interactive Drag & Drop Import Zone
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.down.fill")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Kéo & Thả tệp vào Workspace", "Drag & Drop File Import Zone"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text("≤ 2 MiB • Max \(WorkspaceDropImportPolicy.maxBatchDropFiles)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    TextField(
                        L10n.tr("Thư mục đích tuỳ chọn (để trống = thư mục gốc)", "Optional target subfolder (blank = workspace root)"),
                        text: $dropTargetSubfolder
                    )
                    .font(.system(size: 12, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)

                    VStack(spacing: 8) {
                        if isImportingDrop {
                            ProgressView()
                            Text(L10n.tr("Đang kiểm tra bảo mật & ghi checkpoint...", "Validating files & writing atomic checkpoint..."))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.secondary)
                        } else {
                            Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "doc.badge.plus")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundColor(isDropTargeted ? .accentColor : .secondary)
                            Text(isDropTargeted
                                 ? L10n.tr("Thả tệp ngay để nhập an toàn!", "Release to import safely into Workspace!")
                                 : L10n.tr("Kéo tệp từ ứng dụng Tệp (Files) thả vào khung này", "Drag UTF-8 code or text files from iPadOS Files and drop here"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .multilineTextAlignment(.center)
                            Text(L10n.tr(
                                "Tự động chặn symlink, file nhị phân, file bí mật (.env/.pem/.key) và tự đổi tên tránh trùng APFS.",
                                "Blocks symlinks, binaries, and sensitive files (.env/.pem/.key) with APFS case-safe auto-renaming."
                            ))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.14) : Color(uiColor: .tertiarySystemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                                style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.2, dash: [6, 4])
                            )
                    )
                    .hoverEffect(.highlight)
                    .onDrop(of: [UTType.fileURL, UTType.item], isTargeted: $isDropTargeted) { providers in
                        guard !isImportingDrop, !providers.isEmpty else { return false }
                        handleDroppedProviders(providers)
                        return true
                    }

                    if !lastImportedPaths.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("Đã nhập thành công (\(lastImportedPaths.count)):", "Imported (\(lastImportedPaths.count)):"))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.green)
                            ForEach(lastImportedPaths, id: \.self) { relPath in
                                HStack {
                                    Text(relPath)
                                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                        .lineLimit(1)
                                    Spacer()
                                    IDEPillButton(prominence: .secondary, tint: .accentColor) {
                                        _ = safeOpenWorkspaceFile(relativePath: relPath, line: 1)
                                    } label: {
                                        Text(L10n.tr("Mở", "Open"))
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .background(Color.green.opacity(0.08))
                        .cornerRadius(8)
                    }

                    if !lastSkippedReasons.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("Bỏ qua / Chặn (\(lastSkippedReasons.count)):", "Skipped / Blocked (\(lastSkippedReasons.count)):"))
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.orange)
                            ForEach(Array(lastSkippedReasons.enumerated()), id: \.offset) { _, reason in
                                Text("• \(reason)")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.08))
                        .cornerRadius(8)
                    }
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .cornerRadius(12)

                // Searchable Magic Keyboard Shortcuts Cheatsheet
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "keyboard")
                            .foregroundColor(.accentColor)
                        Text(L10n.tr("Phím tắt Magic Keyboard", "Magic Keyboard Shortcuts Cheatsheet"))
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text("\(filteredShortcuts.count)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                        TextField(
                            L10n.tr("Tìm phím tắt (vd: ⌘P, AI, Run, Git)...", "Search shortcuts (e.g. ⌘P, AI, Run, Git)..."),
                            text: $shortcutSearchQuery
                        )
                        .font(.system(size: 12.5))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        if !shortcutSearchQuery.isEmpty {
                            Button {
                                shortcutSearchQuery = ""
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
                            ForEach(categories, id: \.self) { category in
                                let isSelected = selectedShortcutCategory == category
                                Button {
                                    selectedShortcutCategory = category
                                } label: {
                                    Text(category)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.14))
                                        .foregroundColor(isSelected ? .white : .primary)
                                        .cornerRadius(999)
                                }
                                .buttonStyle(.plain)
                                .hoverEffect(.highlight)
                            }
                        }
                    }

                    if filteredShortcuts.isEmpty {
                        Text(L10n.tr("Không tìm thấy phím tắt phù hợp.", "No matching keyboard shortcuts."))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(filteredShortcuts) { shortcut in
                            HStack(alignment: .center, spacing: 10) {
                                Text(shortcut.keys)
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .frame(minWidth: 68)
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
                                    )
                                    .cornerRadius(6)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(shortcut.title)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .lineLimit(1)
                                        Text(shortcut.category)
                                            .font(.system(size: 9.5, weight: .bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.12))
                                            .foregroundColor(.accentColor)
                                            .cornerRadius(4)
                                    }
                                    Text(shortcut.description)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                            Divider()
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

    private func readinessBadge(icon: String, title: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
            Text(title)
                .font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background((active ? Color.green : Color.secondary).opacity(0.14))
        .foregroundColor(active ? .green : .secondary)
        .cornerRadius(999)
    }

    // MARK: - Actions: Walkthrough (#36)

    private func loadWalkthroughDeckFromWorkspace(silentIfMissing: Bool) {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let displayName = workspace.workspaceDisplayName
        deckTask?.cancel()
        deckRunID &+= 1
        let runID = deckRunID
        isLoadingDeck = true
        if !silentIfMissing {
            errorNotice = nil
            actionNotice = nil
        }

        deckTask = Task { @MainActor in
            let detached = Task.detached(priority: .userInitiated) { () -> (CodeWalkthroughDeck?, [String: [(lineNumber: Int, text: String)]]) in
                guard let loaded = ProductivityFileSafetyHelper.loadDeckFromDisk(root: capturedRoot, rootCanon: capturedRootCanon) else {
                    return (nil, [:])
                }
                let slices = ProductivityFileSafetyHelper.loadSlideCodeSlices(for: loaded, root: capturedRoot, rootCanon: capturedRootCanon)
                return (loaded, slices)
            }
            let (loadedDeck, loadedSlices) = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  deckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            isLoadingDeck = false
            deckTask = nil
            if let loadedDeck {
                deck = loadedDeck
                slideCodeCache = loadedSlices
                if !silentIfMissing {
                    actionNotice = L10n.tr(
                        "Đã tải \(loadedDeck.slides.count) slide từ \(CodeWalkthroughCore.deckRelativePath).",
                        "Loaded \(loadedDeck.slides.count) slide(s) from \(CodeWalkthroughCore.deckRelativePath)."
                    )
                }
            } else {
                if deck.title.isEmpty || deck.title == "Code Walkthrough" {
                    deck.title = "\(displayName) Code Walkthrough"
                }
                if !silentIfMissing {
                    errorNotice = L10n.tr(
                        "Chưa có tệp \(CodeWalkthroughCore.deckRelativePath) hợp lệ. Hãy bấm \"Tự tạo Deck\".",
                        "No valid \(CodeWalkthroughCore.deckRelativePath) found. Tap \"Auto-Generate\" to create one."
                    )
                }
            }
        }
    }

    private func autoGenerateWalkthroughDeck() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let workspaceName = workspace.workspaceDisplayName
        deckTask?.cancel()
        deckRunID &+= 1
        let runID = deckRunID
        isLoadingDeck = true
        errorNotice = nil
        actionNotice = nil

        deckTask = Task { @MainActor in
            let detached = Task.detached(priority: .userInitiated) { () -> (CodeWalkthroughDeck, [String: [(lineNumber: Int, text: String)]]) in
                let scanned = ProductivityFileSafetyHelper.scanWorkspaceForWalkthrough(
                    root: capturedRoot,
                    rootCanon: capturedRootCanon,
                    maxFiles: 120,
                    maxFileBytes: 256 * 1024
                )
                let built = CodeWalkthroughCore.buildAutoDeck(
                    from: scanned,
                    workspaceName: workspaceName,
                    maxSlides: 8
                )
                let slices = ProductivityFileSafetyHelper.loadSlideCodeSlices(
                    for: built,
                    root: capturedRoot,
                    rootCanon: capturedRootCanon
                )
                return (built, slices)
            }
            let (builtDeck, builtSlices) = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  deckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            isLoadingDeck = false
            deckTask = nil
            deck = builtDeck
            slideCodeCache = builtSlices
            if builtDeck.slides.isEmpty {
                errorNotice = L10n.tr(
                    "Không tìm thấy tệp mã nguồn an toàn nào để tạo slide.",
                    "No eligible non-sensitive source files found to build slides."
                )
            } else {
                actionNotice = L10n.tr(
                    "Đã tự tạo \(builtDeck.slides.count) slide walkthrough. Bấm \"Lưu Deck\" để lưu vào .3012/walkthrough.json.",
                    "Auto-generated \(builtDeck.slides.count) walkthrough slide(s). Tap \"Save Deck\" to persist."
                )
            }
        }
    }

    private func reloadSlideCodeCacheForCurrentDeck() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let snapshotDeck = deck
        deckTask?.cancel()
        deckRunID &+= 1
        let runID = deckRunID
        isLoadingDeck = true

        deckTask = Task { @MainActor in
            let detached = Task.detached(priority: .userInitiated) {
                ProductivityFileSafetyHelper.loadSlideCodeSlices(
                    for: snapshotDeck,
                    root: capturedRoot,
                    rootCanon: capturedRootCanon
                )
            }
            let slices = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  deckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }

            isLoadingDeck = false
            deckTask = nil
            slideCodeCache = slices
        }
    }

    private func saveWalkthroughDeckAtomically() {
        guard !isSavingDeck, !workspace.isApplyingAgentCheckpoint else { return }
        guard let encodedJSON = CodeWalkthroughCore.encodeDeck(deck) else {
            errorNotice = L10n.tr(
                "Không thể mã hóa bộ slide (vượt quá giới hạn 512 KiB).",
                "Could not encode walkthrough deck (exceeds 512 KiB limit)."
            )
            return
        }

        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let deckRel = CodeWalkthroughCore.deckRelativePath

        guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(deckRel, under: capturedRoot) else {
            errorNotice = L10n.tr("Từ chối ghi vào đường dẫn chứa symlink.", "Refusing to write through a symlink path.")
            return
        }

        let dot3012Dir = capturedRoot.appendingPathComponent(".3012")
        if FileManager.default.fileExists(atPath: dot3012Dir.path)
            && !ProductivityFileSafetyHelper.isNonSymlinkDirectory(atPath: dot3012Dir.path) {
            errorNotice = L10n.tr(".3012 không phải thư mục hợp lệ.", ".3012 is not a regular directory.")
            return
        }

        let targetURL = capturedRoot.appendingPathComponent(deckRel)
        let targetCanonLower = WorkspaceManager.canonicalPath(targetURL).lowercased()
        if workspace.openTabs.contains(where: {
            WorkspaceManager.canonicalPath($0.fileURL).lowercased() == targetCanonLower && ($0.isReadOnlyLargeFile || $0.requiresDiskReview)
        }) {
            errorNotice = L10n.tr(
                "Tệp walkthrough.json đang ở chế độ chỉ đọc hoặc chờ duyệt đĩa.",
                "walkthrough.json is open in read-only or pending disk review mode."
            )
            return
        }
        if workspace.openTabs.contains(where: { $0.requiresDiskReview && $0.isDirty }) {
            errorNotice = L10n.tr(
                "Hãy giải quyết xung đột đĩa ở tab đang mở trước khi lưu.",
                "Resolve pending disk review in open tabs before saving."
            )
            return
        }

        guard workspace.saveAllTabs() else {
            errorNotice = L10n.tr("Không thể lưu các tab đang mở trước khi ghi Deck.", "Could not save open tabs before writing deck.")
            return
        }

        saveDeckTask?.cancel()
        saveDeckRunID &+= 1
        let runID = saveDeckRunID
        isSavingDeck = true
        errorNotice = nil
        actionNotice = nil

        saveDeckTask = Task { @MainActor in
            defer {
                if saveDeckRunID == runID {
                    isSavingDeck = false
                    saveDeckTask = nil
                }
            }
            let detached = Task.detached(priority: .userInitiated) { () -> Result<String?, Error> in
                do {
                    guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(deckRel, under: capturedRoot) else {
                        throw ProjectAgentFailure.invalidPath(deckRel)
                    }
                    let safeURL = try ProjectFileAccess.target(deckRel, root: capturedRoot)
                    return .success(try ProductivityFileSafetyHelper.readExistingUTF8TextAtomically(
                        at: safeURL,
                        relativePath: deckRel
                    ))
                } catch {
                    return .failure(error)
                }
            }
            let beforeResult = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  saveDeckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
                  !workspace.isApplyingAgentCheckpoint else {
                if !Task.isCancelled && saveDeckRunID == runID {
                    errorNotice = L10n.tr("Workspace đã thay đổi trong lúc lưu.", "Workspace changed while preparing save.")
                }
                return
            }

            switch beforeResult {
            case .failure(let err):
                errorNotice = err.localizedDescription
            case .success(let beforeContent):
                if beforeContent == encodedJSON {
                    actionNotice = L10n.tr("Bộ slide đã được lưu sẵn tại \(deckRel).", "Walkthrough deck is already up to date at \(deckRel).")
                    return
                }
                let change = ProjectFileChange(path: deckRel, before: beforeContent, after: encodedJSON)
                do {
                    try await projectAgent.applyVPSChanges([change], label: "Walkthrough Deck", workspace: workspace)
                    guard !Task.isCancelled,
                          saveDeckRunID == runID,
                          WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                        return
                    }
                    actionNotice = L10n.tr("Đã lưu bộ slide nguyên tử tại \(deckRel).", "Saved walkthrough deck atomically to \(deckRel).")
                } catch {
                    if !Task.isCancelled && saveDeckRunID == runID {
                        errorNotice = error.localizedDescription
                    }
                }
            }
        }
    }

    private func beginAddingSlide() {
        editingSlideID = nil
        if let activeTab = workspace.activeTab,
           let rel = workspace.relativePathIfInsideRoot(activeTab.fileURL),
           CodeWalkthroughCore.isAllowedSlideRelativePath(rel) {
            draftSlideTitle = activeTab.fileURL.lastPathComponent
            draftSlidePath = rel
        } else {
            draftSlideTitle = "Slide \(deck.slides.count + 1)"
            draftSlidePath = ""
        }
        draftSlideStartLine = "1"
        draftSlideEndLine = "35"
        draftSlideNotes = ""
        draftSlideSnippet = ""
        isEditingSlide = true
    }

    private func beginEditingSlide(_ slide: CodeWalkthroughSlide) {
        editingSlideID = slide.id
        draftSlideTitle = slide.title
        draftSlidePath = slide.relativePath
        draftSlideStartLine = String(slide.startLine)
        draftSlideEndLine = String(slide.endLine)
        draftSlideNotes = slide.speakerNotes
        draftSlideSnippet = slide.codeSnippetOverride ?? ""
        isEditingSlide = true
    }

    private func commitDraftSlide() {
        let rawRel = draftSlidePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRel = rawRel.hasPrefix("./") ? String(rawRel.dropFirst(2)) : rawRel
        let cleanSnippet = draftSlideSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil
            : String(draftSlideSnippet.prefix(32_768))

        if rawRel.isEmpty {
            guard cleanSnippet != nil else {
                errorNotice = L10n.tr(
                    "Hãy nhập đường dẫn tệp hợp lệ hoặc dán đoạn code ghi đè.",
                    "Provide a valid workspace file path or a code snippet override."
                )
                return
            }
        } else {
            guard CodeWalkthroughCore.isAllowedSlideRelativePath(rawRel) else {
                errorNotice = L10n.tr(
                    "Đường dẫn không hợp lệ hoặc bị chặn bởi Secret Guard: \(rawRel)",
                    "Invalid or sensitive file path rejected: \(rawRel)"
                )
                return
            }
        }

        let rawStart = Int(draftSlideStartLine.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
        let start = min(CodeWalkthroughCore.maxLineNumber, max(1, rawStart))
        let defaultEnd = min(CodeWalkthroughCore.maxLineNumber, start + 34)
        let rawEnd = Int(draftSlideEndLine.trimmingCharacters(in: .whitespacesAndNewlines)) ?? defaultEnd
        let end = min(CodeWalkthroughCore.maxLineNumber, max(start, rawEnd))
        let cleanTitle = draftSlideTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty
            ? (cleanRel.isEmpty ? "Slide \(deck.slides.count + 1)" : (cleanRel as NSString).lastPathComponent)
            : String(cleanTitle.prefix(200))

        let slide = CodeWalkthroughSlide(
            id: editingSlideID ?? UUID().uuidString,
            title: finalTitle,
            relativePath: cleanRel,
            startLine: start,
            endLine: end,
            speakerNotes: String(draftSlideNotes.prefix(4_000)),
            codeSnippetOverride: cleanSnippet
        )

        if let editID = editingSlideID,
           let idx = deck.slides.firstIndex(where: { $0.id == editID }) {
            deck.slides[idx] = slide
        } else if deck.slides.count < CodeWalkthroughCore.maxSlides {
            deck.slides.append(slide)
        }

        isEditingSlide = false
        editingSlideID = nil
        errorNotice = nil
        reloadSlideCodeCacheForCurrentDeck()
    }

    private func moveSlide(at index: Int, direction: Int) {
        let target = index + direction
        guard index >= 0, index < deck.slides.count, target >= 0, target < deck.slides.count else { return }
        deck.slides.swapAt(index, target)
    }

    private func deleteSlide(id: String) {
        deck.slides.removeAll { $0.id == id }
        slideCodeCache.removeValue(forKey: id)
    }

    private func presentWalkthrough(startingAt index: Int) {
        guard !deck.slides.isEmpty else { return }
        presenterStartIndex = max(0, min(index, deck.slides.count - 1))
        showPresenter = true
    }

    // MARK: - Actions: Pomodoro & Dev Activity (#37)

    private func syncDetectedLanguage() {
        let ext = workspace.activeTab?.fileURL.pathExtension ?? ""
        let detected = ext.isEmpty ? "Swift" : PomodoroAndActivityCore.languageName(forFileExtension: ext)
        pomodoroState.activeLanguage = detected
    }

    private func loadActivityRecordsFromDefaults() {
        if let data = UserDefaults.standard.data(forKey: ProductivityAndTourSheet.activityLogDefaultsKey) {
            activityRecords = PomodoroAndActivityCore.decodeRecords(data)
        } else {
            activityRecords = []
        }
        recomputeActivitySummary()
    }

    private func persistActivityRecords() {
        if let encoded = PomodoroAndActivityCore.encodeRecords(activityRecords) {
            UserDefaults.standard.set(encoded, forKey: ProductivityAndTourSheet.activityLogDefaultsKey)
        }
        recomputeActivitySummary()
    }

    private func recomputeActivitySummary() {
        let todayKey = PomodoroAndActivityCore.dayKey(for: Date())
        activitySummary = PomodoroAndActivityCore.summarize(records: activityRecords, todayKey: todayKey)
    }

    private func selectPomodoroPreset(_ preset: PomodoroPreset) {
        pausePomodoroTimer()
        let currentLang = pomodoroState.activeLanguage
        let completed = pomodoroState.completedWorkSessions
        pomodoroState = PomodoroState(
            phase: .work,
            preset: preset,
            remainingSeconds: preset.workSeconds,
            isRunning: false,
            completedWorkSessions: completed,
            activeLanguage: currentLang
        )
    }

    private func startPomodoroTimer() {
        pomodoroTimerTask?.cancel()
        pomodoroTimerRunID &+= 1
        let runID = pomodoroTimerRunID
        pomodoroState.isRunning = true
        lastTimerTickDate = Date()
        pomodoroTimerTask = Task { @MainActor in
            while !Task.isCancelled && pomodoroTimerRunID == runID && pomodoroState.isRunning {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    break
                }
                guard !Task.isCancelled, pomodoroTimerRunID == runID, pomodoroState.isRunning else { break }
                let now = Date()
                let elapsed = max(1, min(3_600, Int(now.timeIntervalSince(lastTimerTickDate).rounded(.down))))
                lastTimerTickDate = now
                applyPomodoroTick(seconds: elapsed, at: now)
            }
        }
    }

    private func pausePomodoroTimer() {
        pomodoroTimerTask?.cancel()
        pomodoroTimerTask = nil
        pomodoroTimerRunID &+= 1
        pomodoroState.isRunning = false
    }

    private func skipPomodoroPhase() {
        pausePomodoroTimer()
        pomodoroState = pomodoroState.skippedToNextPhase()
    }

    private func resetPomodoroPhase() {
        pausePomodoroTimer()
        pomodoroState = pomodoroState.resetCurrentPhase()
    }

    private func applyPomodoroTick(seconds: Int, at now: Date) {
        let result = pomodoroState.ticked(by: seconds)
        pomodoroState = result.state
        if result.didCompletePhase {
            pausePomodoroTimer()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if result.completedWorkSeconds > 0 {
                let record = DevActivitySessionRecord(
                    dayKey: PomodoroAndActivityCore.dayKey(for: now),
                    language: pomodoroState.activeLanguage,
                    durationSeconds: result.completedWorkSeconds,
                    completedPomodoros: 1,
                    recordedAtEpoch: now.timeIntervalSince1970
                )
                activityRecords.append(record)
                if activityRecords.count > PomodoroAndActivityCore.maxStoredRecords {
                    activityRecords = Array(activityRecords.suffix(PomodoroAndActivityCore.maxStoredRecords))
                }
                persistActivityRecords()
                actionNotice = L10n.tr(
                    "Hoàn thành 1 Pomodoro (\(pomodoroState.activeLanguage))! Đến giờ \(pomodoroPhaseLocalizedTitle(pomodoroState.phase)).",
                    "Completed 1 Pomodoro (\(pomodoroState.activeLanguage))! Time for \(pomodoroPhaseLocalizedTitle(pomodoroState.phase))."
                )
            } else {
                actionNotice = L10n.tr(
                    "Hết giờ nghỉ — sẵn sàng cho phiên tập trung tiếp theo!",
                    "Break complete — ready for your next focus session!"
                )
            }
        }
    }

    private func logPartialElapsedFocus() {
        guard pomodoroState.phase == .work else { return }
        let elapsed = max(0, pomodoroState.totalPhaseSeconds - pomodoroState.remainingSeconds)
        guard elapsed >= 60 else { return }
        pausePomodoroTimer()
        let loggedLanguage = pomodoroState.activeLanguage
        pomodoroState = pomodoroState.resetCurrentPhase()
        let now = Date()
        let record = DevActivitySessionRecord(
            dayKey: PomodoroAndActivityCore.dayKey(for: now),
            language: loggedLanguage,
            durationSeconds: elapsed,
            completedPomodoros: 0,
            recordedAtEpoch: now.timeIntervalSince1970
        )
        activityRecords.append(record)
        if activityRecords.count > PomodoroAndActivityCore.maxStoredRecords {
            activityRecords = Array(activityRecords.suffix(PomodoroAndActivityCore.maxStoredRecords))
        }
        persistActivityRecords()
        actionNotice = L10n.tr(
            "Đã ghi nhận \(PomodoroAndActivityCore.formatDuration(elapsed)) lập trình \(loggedLanguage).",
            "Logged \(PomodoroAndActivityCore.formatDuration(elapsed)) of \(loggedLanguage) focus time."
        )
    }

    private func resetActivityHistory() {
        activityRecords = []
        UserDefaults.standard.removeObject(forKey: ProductivityAndTourSheet.activityLogDefaultsKey)
        recomputeActivitySummary()
        actionNotice = L10n.tr("Đã xóa lịch sử hoạt động lập trình.", "Cleared developer activity history.")
    }

    private func pomodoroPhaseLocalizedTitle(_ phase: PomodoroPhase) -> String {
        switch phase {
        case .work: return L10n.tr("Tập trung", "Focus Work")
        case .shortBreak: return L10n.tr("Nghỉ ngắn", "Short Break")
        case .longBreak: return L10n.tr("Nghỉ dài", "Long Break")
        }
    }

    private func pomodoroPhaseColor(_ phase: PomodoroPhase) -> Color {
        switch phase {
        case .work: return .red
        case .shortBreak: return .green
        case .longBreak: return .blue
        }
    }

    private func languageAccentColor(_ language: String) -> Color {
        switch language.lowercased() {
        case "swift": return .orange
        case "python": return .blue
        case "typescript": return .indigo
        case "javascript": return Color(red: 0.78, green: 0.54, blue: 0.0)
        case "rust": return .red
        case "go": return .teal
        case "html": return .pink
        case "css", "scss": return .purple
        case "c++", "c": return .mint
        default: return .accentColor
        }
    }

    // MARK: - Actions: 30s Onboarding Tour (#38)

    private func refreshSandboxAvailability() {
        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        sandboxCheckTask?.cancel()
        sandboxCheckRunID &+= 1
        let runID = sandboxCheckRunID

        sandboxCheckTask = Task { @MainActor in
            let detached = Task.detached(priority: .utility) { () -> Bool in
                let rootPrefix = capturedRootCanon == "/" ? "/" : capturedRootCanon + "/"
                for file in OnboardingTourCore.starterFiles {
                    guard AgentFilePatchEngine.isSafeRelativePath(file.relativePath),
                          !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot) else {
                        return false
                    }
                    let url = capturedRoot.appendingPathComponent(file.relativePath)
                    guard ProductivityFileSafetyHelper.isRegularNonSymlinkFile(atPath: url.path),
                          WorkspaceManager.canonicalPath(url).hasPrefix(rootPrefix) else {
                        return false
                    }
                }
                return true
            }
            let ready = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  sandboxCheckRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }
            sandboxCheckTask = nil
            isSandboxReady = ready
        }
    }

    private func createDemoTourSandboxAtomically() {
        guard !isCreatingSandbox, !workspace.isApplyingAgentCheckpoint else { return }

        let capturedRoot = workspace.rootURL
        let capturedRootCanon = WorkspaceManager.canonicalPath(capturedRoot)
        let folderName = OnboardingTourCore.demoFolderName

        guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(folderName, under: capturedRoot) else {
            errorNotice = L10n.tr("Thư mục \(folderName) chứa symlink không an toàn.", "\(folderName) contains an unsafe symlink.")
            return
        }
        let folderURL = capturedRoot.appendingPathComponent(folderName)
        if FileManager.default.fileExists(atPath: folderURL.path)
            && !ProductivityFileSafetyHelper.isNonSymlinkDirectory(atPath: folderURL.path) {
            errorNotice = L10n.tr("\(folderName) đã tồn tại dưới dạng tệp tin.", "\(folderName) already exists as a non-directory file.")
            return
        }

        let blockedTabCanons = Set(
            workspace.openTabs
                .filter { $0.isReadOnlyLargeFile || $0.requiresDiskReview }
                .map { WorkspaceManager.canonicalPath($0.fileURL).lowercased() }
        )
        for file in OnboardingTourCore.starterFiles {
            guard AgentFilePatchEngine.isSafeRelativePath(file.relativePath),
                  !AgentContextSecretGuard.isSensitivePath(file.relativePath),
                  !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot) else {
                errorNotice = L10n.tr("Đường dẫn sandbox không an toàn: \(file.relativePath)", "Unsafe sandbox path: \(file.relativePath)")
                return
            }
            let targetURL = capturedRoot.appendingPathComponent(file.relativePath)
            if blockedTabCanons.contains(WorkspaceManager.canonicalPath(targetURL).lowercased()) {
                errorNotice = L10n.tr(
                    "Tệp \(file.relativePath) đang ở chế độ chỉ đọc hoặc chờ duyệt đĩa.",
                    "\(file.relativePath) is open in read-only or pending disk review mode."
                )
                return
            }
        }

        if workspace.openTabs.contains(where: { $0.requiresDiskReview && $0.isDirty }) {
            errorNotice = L10n.tr(
                "Hãy giải quyết xung đột đĩa ở tab đang mở trước khi tạo sandbox.",
                "Resolve pending disk review in open tabs before creating the sandbox."
            )
            return
        }

        guard workspace.saveAllTabs() else {
            errorNotice = L10n.tr("Không thể lưu các tab đang mở trước khi tạo sandbox.", "Could not save open tabs before creating sandbox.")
            return
        }

        sandboxCreateTask?.cancel()
        sandboxCreateRunID &+= 1
        let runID = sandboxCreateRunID
        isCreatingSandbox = true
        errorNotice = nil
        actionNotice = nil

        sandboxCreateTask = Task { @MainActor in
            defer {
                if sandboxCreateRunID == runID {
                    isCreatingSandbox = false
                    sandboxCreateTask = nil
                }
            }

            let detached = Task.detached(priority: .userInitiated) { () -> Result<[ProjectFileChange], Error> in
                do {
                    guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(folderName, under: capturedRoot) else {
                        throw ProjectAgentFailure.invalidPath(folderName)
                    }
                    var changes: [ProjectFileChange] = []
                    for file in OnboardingTourCore.starterFiles {
                        guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(file.relativePath, under: capturedRoot) else {
                            throw ProjectAgentFailure.invalidPath(file.relativePath)
                        }
                        let safeURL = try ProjectFileAccess.target(file.relativePath, root: capturedRoot)
                        let existing = try ProductivityFileSafetyHelper.readExistingUTF8TextAtomically(
                            at: safeURL,
                            relativePath: file.relativePath
                        )
                        if existing != file.content {
                            changes.append(ProjectFileChange(
                                path: file.relativePath,
                                before: existing,
                                after: file.content
                            ))
                        }
                    }
                    return .success(changes)
                } catch {
                    return .failure(error)
                }
            }
            let prepareResult = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }

            guard !Task.isCancelled,
                  sandboxCreateRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon,
                  !workspace.isApplyingAgentCheckpoint else {
                if !Task.isCancelled && sandboxCreateRunID == runID {
                    errorNotice = L10n.tr("Workspace đã thay đổi trong lúc tạo sandbox.", "Workspace changed while preparing sandbox.")
                }
                return
            }

            switch prepareResult {
            case .failure(let err):
                errorNotice = err.localizedDescription
            case .success(let changes):
                if changes.isEmpty {
                    isSandboxReady = true
                    completedTourStepIDs.insert("tour-step-1")
                    actionNotice = L10n.tr(
                        "Sandbox \(folderName) đã có đầy đủ 4 tệp mẫu.",
                        "\(folderName) sandbox is already up to date with all 4 starter files."
                    )
                    return
                }
                do {
                    try await projectAgent.applyVPSChanges(
                        changes,
                        label: "30s Tour • \(folderName)",
                        workspace: workspace
                    )
                    guard !Task.isCancelled,
                          sandboxCreateRunID == runID,
                          WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                        return
                    }
                    isSandboxReady = true
                    completedTourStepIDs.insert("tour-step-1")
                    actionNotice = L10n.tr(
                        "Đã tạo thành công \(changes.count) tệp trong \(folderName)/ qua Checkpoint!",
                        "Created \(changes.count) sandbox file(s) in \(folderName)/ via atomic Checkpoint!"
                    )
                } catch {
                    if !Task.isCancelled && sandboxCreateRunID == runID {
                        errorNotice = error.localizedDescription
                    }
                }
            }
        }
    }

    private func performTourStepAction(_ step: OnboardingTourStep) {
        switch step.stepIndex {
        case 1:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1) {
                completedTourStepIDs.insert(step.id)
            } else {
                errorNotice = L10n.tr(
                    "Hãy bấm \"Tạo Sandbox \(OnboardingTourCore.demoFolderName)\" trước khi mở tệp.",
                    "Tap \"Create \(OnboardingTourCore.demoFolderName) Sandbox\" first to generate the starter files."
                )
            }
        case 2:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1, afterOpen: {
                onRunActiveFile?()
            }) {
                completedTourStepIDs.insert(step.id)
            } else {
                errorNotice = L10n.tr(
                    "Chưa tìm thấy \(step.targetRelativePath). Hãy tạo Sandbox trước.",
                    "\(step.targetRelativePath) not found yet. Create the sandbox first."
                )
            }
        case 3:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1, afterOpen: {
                onOpenAIAssistant?()
            }) {
                completedTourStepIDs.insert(step.id)
            } else {
                errorNotice = L10n.tr(
                    "Chưa tìm thấy \(step.targetRelativePath). Hãy tạo Sandbox trước.",
                    "\(step.targetRelativePath) not found yet. Create the sandbox first."
                )
            }
        case 4:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1) {
                completedTourStepIDs.insert(step.id)
            } else {
                errorNotice = L10n.tr(
                    "Chưa tìm thấy \(step.targetRelativePath). Hãy tạo Sandbox trước.",
                    "\(step.targetRelativePath) not found yet. Create the sandbox first."
                )
            }
        case 5:
            isTourCompleted = true
            completedTourStepIDs = Set(OnboardingTourCore.steps.map(\.id))
            UserDefaults.standard.set(true, forKey: ProductivityAndTourSheet.tourCompletedDefaultsKey)
            actionNotice = L10n.tr(
                "Chúc mừng! Bạn đã hoàn thành Tour 30 giây của 3012 Mobile IDE.",
                "Awesome! You completed the 30-second 3012 Mobile IDE tour."
            )
        default:
            if safeOpenWorkspaceFile(relativePath: step.targetRelativePath, line: 1) {
                completedTourStepIDs.insert(step.id)
            }
        }
    }

    private func toggleStepCompleted(_ id: String) {
        if completedTourStepIDs.contains(id) {
            completedTourStepIDs.remove(id)
        } else {
            completedTourStepIDs.insert(id)
        }
    }

    private func toggleTourCompleted() {
        isTourCompleted.toggle()
        UserDefaults.standard.set(isTourCompleted, forKey: ProductivityAndTourSheet.tourCompletedDefaultsKey)
        if isTourCompleted {
            completedTourStepIDs = Set(OnboardingTourCore.steps.map(\.id))
            actionNotice = L10n.tr("Đã đánh dấu hoàn thành Tour khởi động.", "Marked 30s onboarding tour as complete.")
        } else {
            completedTourStepIDs.removeAll()
            actionNotice = L10n.tr("Đã đặt lại tiến độ Tour.", "Reset onboarding tour progress.")
        }
    }

    // MARK: - Actions: iPadOS Desktop Pro & Drop Zone (#35)

    private func handleDroppedProviders(_ providers: [NSItemProvider]) {
        guard !isImportingDrop else { return }
        let targetSub = dropTargetSubfolder.trimmingCharacters(in: .whitespacesAndNewlines)
        let capturedRootCanon = WorkspaceManager.canonicalPath(workspace.rootURL)

        dropImportTask?.cancel()
        dropImportRunID &+= 1
        let runID = dropImportRunID
        isImportingDrop = true
        errorNotice = nil
        actionNotice = nil

        dropImportTask = Task { @MainActor in
            defer {
                if dropImportRunID == runID {
                    isImportingDrop = false
                    dropImportTask = nil
                }
            }
            let result = await WorkspaceFileDropImporter.importDroppedProviders(
                providers,
                into: workspace,
                projectAgent: projectAgent,
                targetSubfolder: targetSub.isEmpty ? nil : targetSub
            )
            guard !Task.isCancelled,
                  dropImportRunID == runID,
                  WorkspaceManager.canonicalPath(workspace.rootURL) == capturedRootCanon else {
                return
            }
            lastImportedPaths = result.importedPaths
            lastSkippedReasons = result.skippedReasons
            if !result.importedPaths.isEmpty {
                actionNotice = L10n.tr(
                    "Đã nhập an toàn \(result.importedPaths.count) tệp qua Checkpoint.",
                    "Safely imported \(result.importedPaths.count) file(s) via atomic Checkpoint."
                )
            } else if let firstReason = result.skippedReasons.first {
                errorNotice = firstReason
            }
        }
    }

    private func filteredKeyboardShortcuts() -> [KeyboardShortcutReference] {
        let trimmedQuery = shortcutSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return WorkspaceDropImportPolicy.iPadKeyboardShortcuts.filter { item in
            let matchesCategory = selectedShortcutCategory == "All" || item.category == selectedShortcutCategory
            guard matchesCategory else { return false }
            if trimmedQuery.isEmpty { return true }
            return item.title.lowercased().contains(trimmedQuery)
                || item.description.lowercased().contains(trimmedQuery)
                || item.keys.lowercased().contains(trimmedQuery)
                || item.category.lowercased().contains(trimmedQuery)
        }
    }

    private func currentMultipleScenesEnabled() -> Bool {
        guard let manifest = Bundle.main.infoDictionary?["UIApplicationSceneManifest"] as? [String: Any],
              let supports = manifest["UIApplicationSupportsMultipleScenes"] as? Bool else {
            return false
        }
        return supports
    }

    // MARK: - Shared Safe File Jump & Cleanup Helpers

    @discardableResult
    private func safeOpenWorkspaceFile(
        relativePath: String,
        line: Int,
        afterOpen: (() -> Void)? = nil
    ) -> Bool {
        let safeLine = min(CodeWalkthroughCore.maxLineNumber, max(1, line))
        let trimmedRel = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CodeWalkthroughCore.isAllowedSlideRelativePath(trimmedRel) else {
            errorNotice = L10n.tr("Từ chối mở đường dẫn nhạy cảm hoặc không hợp lệ.", "Refusing to open invalid or sensitive path.")
            return false
        }
        let cleanRel = trimmedRel.hasPrefix("./") ? String(trimmedRel.dropFirst(2)) : trimmedRel
        let ext = (cleanRel as NSString).pathExtension.lowercased()
        if ProductivityFileSafetyHelper.binaryFileExtensions.contains(ext) {
            errorNotice = L10n.tr(
                "Không thể mở tệp nhị phân hoặc tệp nén (.\(ext)) trong trình soạn thảo.",
                "Cannot open binary or archive file (.\(ext)) in the text editor."
            )
            return false
        }
        let rootURL = workspace.rootURL
        let rootCanon = WorkspaceManager.canonicalPath(rootURL)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        guard !ProductivityFileSafetyHelper.hasSymlinkInRelativeChain(cleanRel, under: rootURL) else {
            errorNotice = L10n.tr("Không mở liên kết tượng trưng (symlink).", "Refusing to open symbolic link target.")
            return false
        }
        let targetURL = rootURL.appendingPathComponent(cleanRel)
        guard ProductivityFileSafetyHelper.isRegularNonSymlinkFile(atPath: targetURL.path) else {
            return false
        }
        let targetCanon = WorkspaceManager.canonicalPath(targetURL)
        guard targetCanon.hasPrefix(rootPrefix) else {
            return false
        }

        if let onJumpToLocation {
            onJumpToLocation(cleanRel, safeLine)
            dismiss()
            afterOpen?()
            return true
        }
        workspace.openFile(at: targetURL)
        if let tab = workspace.activeTab,
           WorkspaceManager.canonicalPath(tab.fileURL).lowercased() == targetCanon.lowercased() {
            let offset = ProductivityFileSafetyHelper.utf16Offset(forOneBasedLine: safeLine, in: tab.content)
            workspace.updateSelectionOnly(NSRange(location: offset, length: 0))
        }
        dismiss()
        afterOpen?()
        return true
    }

    private func cancelAllBackgroundTasks() {
        deckTask?.cancel()
        deckTask = nil
        deckRunID &+= 1
        isLoadingDeck = false

        saveDeckTask?.cancel()
        saveDeckTask = nil
        saveDeckRunID &+= 1
        isSavingDeck = false

        sandboxCreateTask?.cancel()
        sandboxCreateTask = nil
        sandboxCreateRunID &+= 1
        isCreatingSandbox = false

        dropImportTask?.cancel()
        dropImportTask = nil
        dropImportRunID &+= 1
        isImportingDrop = false

        sandboxCheckTask?.cancel()
        sandboxCheckTask = nil
        sandboxCheckRunID &+= 1

        pomodoroTimerTask?.cancel()
        pomodoroTimerTask = nil
        pomodoroTimerRunID &+= 1
        pomodoroState.isRunning = false
    }

    @ViewBuilder
    private func bannerRow(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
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
