import Combine
import CryptoKit
import Darwin
import Foundation
import ZIPFoundation

public enum SafeZipExtractor {
    public enum ExtractionError: LocalizedError, Sendable {
        case invalidArchive
        case symlinkNotAllowed(String)
        case unsafeEntryPath(String)
        case tooManyEntries(Int)
        case entryTooLarge(String, Int64)
        case archiveTooLarge(Int64)
        case pathEscapesDestination(String)
        case ioFailure(String)

        public var errorDescription: String? {
            switch self {
            case .invalidArchive:
                return "Invalid or unreadable ZIP archive."
            case .symlinkNotAllowed(let path):
                return "Archive contains disallowed symbolic link: \(path)"
            case .unsafeEntryPath(let path):
                return "Archive contains unsafe entry path: \(path)"
            case .tooManyEntries(let limit):
                return "Archive exceeds maximum entry limit (\(limit))."
            case .entryTooLarge(let path, let limit):
                return "Archive entry '\(path)' exceeds \(limit / (1024 * 1024)) MiB limit."
            case .archiveTooLarge(let limit):
                return "Archive uncompressed size exceeds \(limit / (1024 * 1024)) MiB limit."
            case .pathEscapesDestination(let path):
                return "Archive entry escapes destination directory: \(path)"
            case .ioFailure(let path):
                return "Failed writing extracted archive entry: \(path)"
            }
        }
    }

    public static func extract(
        from archiveURL: URL,
        to destinationRoot: URL,
        maxEntries: Int = 5_000,
        maxTotalUncompressedBytes: Int64 = 250 * 1024 * 1024,
        maxSingleFileBytes: Int64 = 50 * 1024 * 1024,
        work: ArchiveWork? = nil
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        let destCanon = WorkspaceManager.canonicalPath(destinationRoot)
        let destPrefix = destCanon == "/" ? "/" : destCanon + "/"

        let archive: Archive
        do {
            archive = try Archive(url: archiveURL, accessMode: .read)
        } catch {
            throw ExtractionError.invalidArchive
        }

        var expected:Int64 = 0
        if let work {
            for (index,entry) in archive.enumerated() {
                try work.check()
                guard index < maxEntries, entry.uncompressedSize <= UInt64(maxTotalUncompressedBytes-expected) else {
                    throw CocoaError(.fileReadTooLarge)
                }
                expected += Int64(entry.uncompressedSize)
            }
            try work.ensureSpace(expected)
        }
        var entryCount = 0
        var totalExtractedBytes: Int64 = 0

        for entry in archive {
            try work?.check()
            work?.progress(Double(totalExtractedBytes)/Double(max(expected,1)),bytes:totalExtractedBytes,name:(entry.path as NSString).lastPathComponent)
            try Task.checkCancellation()
            entryCount += 1
            guard entryCount <= maxEntries else {
                throw ExtractionError.tooManyEntries(maxEntries)
            }

            let rawPath = resolveEntryPath(entry)
            if entry.type == .symlink {
                throw ExtractionError.symlinkNotAllowed(rawPath)
            }
            guard entry.type == .file || entry.type == .directory else {
                throw ExtractionError.unsafeEntryPath(rawPath)
            }

            guard let components = try sanitizedEntryComponents(
                rawPath: rawPath,
                isDirectory: entry.type == .directory
            ) else {
                continue
            }

            if entry.type == .directory {
                try createSafeDirectoryChain(
                    components: components,
                    under: destinationRoot,
                    destCanon: destCanon,
                    destPrefix: destPrefix,
                    rawPath: rawPath
                )
                continue
            }

            if entry.uncompressedSize > UInt64(max(0, maxSingleFileBytes)) {
                throw ExtractionError.entryTooLarge(rawPath, maxSingleFileBytes)
            }

            let parentComponents = Array(components.dropLast())
            if !parentComponents.isEmpty {
                try createSafeDirectoryChain(
                    components: parentComponents,
                    under: destinationRoot,
                    destCanon: destCanon,
                    destPrefix: destPrefix,
                    rawPath: rawPath
                )
            }

            var targetURL = destinationRoot
            for component in components {
                targetURL.appendPathComponent(component)
            }

            let parentCanon = WorkspaceManager.canonicalPath(targetURL.deletingLastPathComponent())
            guard parentCanon == destCanon || parentCanon.hasPrefix(destPrefix) else {
                throw ExtractionError.pathEscapesDestination(rawPath)
            }

            if let existingType = fileTypeViaLstat(targetURL.path) {
                if existingType == UInt32(S_IFLNK) {
                    throw ExtractionError.symlinkNotAllowed(rawPath)
                }
                if existingType == UInt32(S_IFDIR) {
                    throw ExtractionError.unsafeEntryPath(rawPath)
                }
                try fm.removeItem(at: targetURL)
            }

            let targetCanonBefore = WorkspaceManager.canonicalPath(targetURL)
            guard targetCanonBefore.hasPrefix(destPrefix) else {
                throw ExtractionError.pathEscapesDestination(rawPath)
            }

            let fd = Darwin.open(targetURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o644)
            guard fd >= 0 else {
                throw ExtractionError.ioFailure(rawPath)
            }

            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            var entryBytes: Int64 = 0
            do {
                defer { try? handle.close() }
                let checksum = try archive.extract(entry, skipCRC32: false) { chunk in
                    try Task.checkCancellation()
                    let chunkLen = Int64(chunk.count)
                    entryBytes += chunkLen
                    if entryBytes > maxSingleFileBytes {
                        throw ExtractionError.entryTooLarge(rawPath, maxSingleFileBytes)
                    }
                    totalExtractedBytes += chunkLen
                    if totalExtractedBytes > maxTotalUncompressedBytes {
                        throw ExtractionError.archiveTooLarge(maxTotalUncompressedBytes)
                    }
                    try work?.written(totalExtractedBytes,fraction:Double(totalExtractedBytes)/Double(max(expected,1)))
                    if !chunk.isEmpty {
                        try handle.write(contentsOf: chunk)
                    }
                }
                guard checksum == entry.checksum, entryBytes == Int64(entry.uncompressedSize) else { throw ExtractionError.invalidArchive }
                try handle.close()
            } catch {
                try? fm.removeItem(at: targetURL)
                throw error
            }

            guard fileTypeViaLstat(targetURL.path) == UInt32(S_IFREG),
                  WorkspaceManager.canonicalPath(targetURL).hasPrefix(destPrefix) else {
                try? fm.removeItem(at: targetURL)
                throw ExtractionError.pathEscapesDestination(rawPath)
            }
        }
    }

    private static func resolveEntryPath(_ entry: Entry) -> String {
        let utf8Path = entry.path(using: .utf8)
        if !utf8Path.isEmpty {
            return utf8Path
        }
        let latin1Path = entry.path(using: .isoLatin1)
        if !latin1Path.isEmpty {
            return latin1Path
        }
        return entry.path
    }

    private static func sanitizedEntryComponents(rawPath: String, isDirectory: Bool) throws -> [String]? {
        guard !rawPath.isEmpty,
              !rawPath.hasPrefix("/"),
              !rawPath.contains("\\"),
              !rawPath.contains("\0") else {
            throw ExtractionError.unsafeEntryPath(rawPath)
        }

        var working = rawPath
        if isDirectory && working.hasSuffix("/") {
            working.removeLast()
        }
        while working.hasPrefix("./") {
            working.removeFirst(2)
        }
        if working.isEmpty || working == "." {
            if isDirectory {
                return nil
            }
            throw ExtractionError.unsafeEntryPath(rawPath)
        }

        let rawParts = working.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !rawParts.isEmpty else {
            throw ExtractionError.unsafeEntryPath(rawPath)
        }
        for part in rawParts {
            if part.isEmpty || part == "." || part == ".." {
                throw ExtractionError.unsafeEntryPath(rawPath)
            }
        }
        return rawParts
    }

    private static func createSafeDirectoryChain(
        components: [String],
        under destinationRoot: URL,
        destCanon: String,
        destPrefix: String,
        rawPath: String
    ) throws {
        let fm = FileManager.default
        var current = destinationRoot
        for part in components {
            current.appendPathComponent(part, isDirectory: true)
            if let existingType = fileTypeViaLstat(current.path) {
                if existingType == UInt32(S_IFLNK) {
                    throw ExtractionError.symlinkNotAllowed(rawPath)
                }
                guard existingType == UInt32(S_IFDIR) else {
                    throw ExtractionError.unsafeEntryPath(rawPath)
                }
            } else {
                try fm.createDirectory(at: current, withIntermediateDirectories: false)
            }
            let canon = WorkspaceManager.canonicalPath(current)
            guard canon == destCanon || canon.hasPrefix(destPrefix) else {
                throw ExtractionError.pathEscapesDestination(rawPath)
            }
        }
    }

    static func fileTypeViaLstat(_ path: String) -> UInt32? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return UInt32(st.st_mode) & UInt32(S_IFMT)
    }
}

public struct FileTimelineSnapshot: Identifiable, Codable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let label: String
    public let content: String
    public let lineCount: Int

    public init(label: String, content: String) {
        self.id = UUID()
        self.timestamp = Date()
        self.label = label
        self.content = content
        self.lineCount = content.components(separatedBy: "\n").count
    }
}

@MainActor
public final class FileTimelineAndArchiveService: ObservableObject {
    public static let shared = FileTimelineAndArchiveService()
    @Published public private(set) var activeFileSnapshots: [FileTimelineSnapshot] = []
    @Published public var archiveStatusMessage: String = ""

    private let storageRoot: URL
    private var currentlyLoadedFileCanonicalPath: String?

    nonisolated private static let maxSnapshotContentBytes = 512 * 1024
    nonisolated private static let maxExternalZipCopyBytes: Int64 = 150 * 1024 * 1024
    nonisolated private static let maxExportProjectBytes: Int64 = 150 * 1024 * 1024
    nonisolated private static let copyChunkBytes = 512 * 1024

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = appSupport.appendingPathComponent("3012FileTimeline", isDirectory: true)
        self.storageRoot = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var mutableRoot = root
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? mutableRoot.setResourceValues(resourceValues)
    }

    private func canonicalPath(for fileURL: URL) -> String {
        WorkspaceManager.canonicalPath(fileURL)
    }

    // MARK: - Local File Version Timeline
    public func loadSnapshots(for fileURL: URL) {
        let canonical = WorkspaceManager.canonicalPath(fileURL)
        currentlyLoadedFileCanonicalPath = canonical
        guard !AgentContextSecretGuard.isSensitivePath(fileURL.path),
              !AgentContextSecretGuard.isSensitivePath(canonical) else {
            activeFileSnapshots = []
            return
        }
        let storeURL = timelineJSONURL(for: fileURL)
        if let data = try? Data(contentsOf: storeURL),
           let decoded = try? JSONDecoder().decode([FileTimelineSnapshot].self, from: data) {
            activeFileSnapshots = decoded
            return
        }
        let legacyURL = legacyTimelineJSONURL(for: fileURL)
        if let data = try? Data(contentsOf: legacyURL),
           let decoded = try? JSONDecoder().decode([FileTimelineSnapshot].self, from: data) {
            activeFileSnapshots = decoded
            return
        }
        activeFileSnapshots = []
    }

    public func recordSnapshot(for fileURL: URL, content: String, label: String = "Auto-Save") {
        let canonical = canonicalPath(for: fileURL)
        guard !AgentContextSecretGuard.isSensitivePath(fileURL.path),
              !AgentContextSecretGuard.isSensitivePath(canonical),
              content.utf8.count <= Self.maxSnapshotContentBytes else {
            return
        }

        let storeURL = timelineJSONURL(for: fileURL)
        var history: [FileTimelineSnapshot] = []
        if let data = try? Data(contentsOf: storeURL),
           let decoded = try? JSONDecoder().decode([FileTimelineSnapshot].self, from: data) {
            history = decoded
        } else if let data = try? Data(contentsOf: legacyTimelineJSONURL(for: fileURL)),
                  let decoded = try? JSONDecoder().decode([FileTimelineSnapshot].self, from: data) {
            history = decoded
        }

        // Deduplicate if identical to latest snapshot (while allowing explicit non-Auto-Save label upgrade)
        if let latest = history.first, latest.content == content {
            if label != "Auto-Save" && latest.label == "Auto-Save" {
                history[0] = FileTimelineSnapshot(label: label, content: content)
                if let encoded = try? JSONEncoder().encode(history) {
                    try? encoded.write(to: storeURL, options: .atomic)
                }
            }
            if currentlyLoadedFileCanonicalPath == nil || currentlyLoadedFileCanonicalPath == canonical {
                activeFileSnapshots = history
            }
            return
        }

        // Avoid spamming snapshots within 12 seconds unless forced label != Auto-Save
        if label == "Auto-Save",
           let latest = history.first,
           Date().timeIntervalSince(latest.timestamp) < 12 {
            history[0] = FileTimelineSnapshot(label: label, content: content)
        } else {
            history.insert(FileTimelineSnapshot(label: label, content: content), at: 0)
        }

        if history.count > 20 {
            history = Array(history.prefix(20))
        }

        if let encoded = try? JSONEncoder().encode(history) {
            try? encoded.write(to: storeURL, options: .atomic)
        }
        if currentlyLoadedFileCanonicalPath == nil || currentlyLoadedFileCanonicalPath == canonical {
            activeFileSnapshots = history
        }
    }

    private func timelineJSONURL(for fileURL: URL) -> URL {
        let digest = SHA256.hash(data: Data(canonicalPath(for: fileURL).utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return storageRoot.appendingPathComponent("\(hex).json")
    }

    private func legacyTimelineJSONURL(for fileURL: URL) -> URL {
        let key = Data(fileURL.standardizedFileURL.path.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let safeKey = String(key.suffix(64))
        return storageRoot.appendingPathComponent("\(safeKey).json")
    }

    // MARK: - Export & Import Project .zip
    public func exportProjectZip(workspaceRoot: URL, preferredArchiveName: String? = nil) -> URL? {
        let result = Self.performExportProjectZip(workspaceRoot: workspaceRoot, preferredArchiveName: preferredArchiveName)
        archiveStatusMessage = result.statusMessage
        return result.url
    }

    public func exportProjectZipAsync(workspaceRoot: URL, preferredArchiveName: String? = nil) async -> URL? {
        let result = await Task.detached(priority: .userInitiated) {
            FileTimelineAndArchiveService.performExportProjectZip(workspaceRoot: workspaceRoot, preferredArchiveName: preferredArchiveName)
        }.value
        archiveStatusMessage = result.statusMessage
        return result.url
    }

    public func importProjectZip(from zipURL: URL, into documentsRoot: URL) -> URL? {
        let result = Self.performImportOrExtract(
            from: zipURL,
            into: documentsRoot,
            defaultBaseName: "ImportedProject",
            isProjectImport: true
        )
        archiveStatusMessage = result.statusMessage
        return result.url
    }

    public func importProjectZipAsync(from zipURL: URL, into documentsRoot: URL) async -> URL? {
        let result = await Task.detached(priority: .userInitiated) {
            FileTimelineAndArchiveService.performImportOrExtract(
                from: zipURL,
                into: documentsRoot,
                defaultBaseName: "ImportedProject",
                isProjectImport: true
            )
        }.value
        archiveStatusMessage = result.statusMessage
        return result.url
    }

    public func extractZipInPlace(from zipURL: URL, into destinationParent: URL? = nil) -> URL? {
        let parentDir = destinationParent ?? zipURL.deletingLastPathComponent()
        let result = Self.performImportOrExtract(
            from: zipURL,
            into: parentDir,
            defaultBaseName: "Extracted",
            isProjectImport: false
        )
        archiveStatusMessage = result.statusMessage
        return result.url
    }

    public func extractZipInPlaceAsync(from zipURL: URL, into destinationParent: URL? = nil, work: ArchiveWork? = nil) async -> URL? {
        let parentDir = destinationParent ?? zipURL.deletingLastPathComponent()
        let result = await Task.detached(priority: .userInitiated) {
            FileTimelineAndArchiveService.performImportOrExtract(
                from: zipURL,
                into: parentDir,
                defaultBaseName: "Extracted",
                isProjectImport: false, work:work
            )
        }.value
        archiveStatusMessage = result.statusMessage
        return result.url
    }

    private enum ExternalCopyOutcome: Sendable {
        case copied
        case tooLarge
        case failed
    }

    private enum ExportStageError: LocalizedError {
        case exportSizeLimitExceeded(Int64)
        case invalidWorkspace

        var errorDescription: String? {
            switch self {
            case .exportSizeLimitExceeded(let limit):
                return L10n.tr("Dự án vượt giới hạn xuất \(limit / (1024 * 1024)) MiB.", "Project exceeds the export limit of {0} MiB.", values: ["\(limit / (1024 * 1024))"])
            case .invalidWorkspace:
                return L10n.tr("Không thể đọc thư mục dự án để nén.", "Unable to read the project folder for compression.")
            }
        }
    }

    nonisolated private static func sanitizeFolderName(_ raw: String, fallback: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." || cleaned.hasPrefix(".") {
            return fallback
        }
        return cleaned
    }

    nonisolated private static func performExportProjectZip(
        workspaceRoot: URL,
        preferredArchiveName: String?
    ) -> (url: URL?, statusMessage: String) {
        let fm = FileManager.default
        let candidateName = (preferredArchiveName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? workspaceRoot.lastPathComponent
        let projectName = sanitizeFolderName(candidateName, fallback: "3012Project")
        let destZip = fm.temporaryDirectory.appendingPathComponent("\(projectName).zip")
        if fm.fileExists(atPath: destZip.path) {
            try? fm.removeItem(at: destZip)
        }

        let stageRoot = fm.temporaryDirectory.appendingPathComponent("export_stage_\(UUID().uuidString)", isDirectory: true)
        let stagedProjectDir = stageRoot.appendingPathComponent(projectName, isDirectory: true)
        defer { try? fm.removeItem(at: stageRoot) }

        do {
            try fm.createDirectory(at: stagedProjectDir, withIntermediateDirectories: true)
            try stageSanitizedWorkspaceForExport(from: workspaceRoot, into: stagedProjectDir, maxTotalBytes: maxExportProjectBytes)
            try fm.zipItem(at: stagedProjectDir, to: destZip, shouldKeepParent: true)
            return (destZip, "Đã đóng gói \(projectName).zip sẵn sàng chia sẻ.")
        } catch {
            try? fm.removeItem(at: destZip)
            return (nil, "Lỗi nén .zip: \(error.localizedDescription)")
        }
    }

    nonisolated private static func stageSanitizedWorkspaceForExport(
        from workspaceRoot: URL,
        into stagedProjectDir: URL,
        maxTotalBytes: Int64
    ) throws {
        let fm = FileManager.default
        guard SafeZipExtractor.fileTypeViaLstat(workspaceRoot.path) == UInt32(S_IFDIR) else {
            throw ExportStageError.invalidWorkspace
        }
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let stageCanon = WorkspaceManager.canonicalPath(stagedProjectDir)
        let stagePrefix = stageCanon == "/" ? "/" : stageCanon + "/"

        guard let enumerator = fm.enumerator(
            at: workspaceRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw ExportStageError.invalidWorkspace
        }

        var totalExportedBytes: Int64 = 0

        for case let itemURL as URL in enumerator {
            guard let fileType = SafeZipExtractor.fileTypeViaLstat(itemURL.path) else { continue }
            let name = itemURL.lastPathComponent
            let isDir = (fileType == UInt32(S_IFDIR))

            if fileType == UInt32(S_IFLNK) {
                continue
            }
            if name == ".git" || name == ".DS_Store" || name == "__MACOSX" || name.hasPrefix(".3012") {
                if isDir { enumerator.skipDescendants() }
                continue
            }

            let itemCanon = WorkspaceManager.canonicalPath(itemURL)
            guard itemCanon.hasPrefix(rootPrefix) else {
                if isDir { enumerator.skipDescendants() }
                continue
            }
            let relPath = String(itemCanon.dropFirst(rootPrefix.count))
            guard AgentFilePatchEngine.isSafeRelativePath(relPath) else {
                if isDir { enumerator.skipDescendants() }
                continue
            }

            if AgentContextSecretGuard.isSensitivePath(itemURL.path)
                || AgentContextSecretGuard.isSensitivePath(itemCanon)
                || AgentContextSecretGuard.isSensitivePath(relPath) {
                if isDir { enumerator.skipDescendants() }
                continue
            }

            if isDir {
                let targetDir = stagedProjectDir.appendingPathComponent(relPath, isDirectory: true)
                let targetDirCanon = WorkspaceManager.canonicalPath(targetDir)
                guard targetDirCanon.hasPrefix(stagePrefix) else { continue }
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                continue
            }

            guard fileType == UInt32(S_IFREG) else { continue }

            let dstURL = stagedProjectDir.appendingPathComponent(relPath)
            let dstCanon = WorkspaceManager.canonicalPath(dstURL)
            guard dstCanon.hasPrefix(stagePrefix) else { continue }
            try fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            let remaining = maxTotalBytes - totalExportedBytes
            guard remaining >= 0 else {
                throw ExportStageError.exportSizeLimitExceeded(maxTotalBytes)
            }
            let copied = try streamCopySingleFile(from: itemURL, to: dstURL, maxBytes: remaining)
            totalExportedBytes += copied
            if totalExportedBytes > maxTotalBytes {
                throw ExportStageError.exportSizeLimitExceeded(maxTotalBytes)
            }
        }
    }

    nonisolated private static func performImportOrExtract(
        from zipURL: URL,
        into parentDir: URL,
        defaultBaseName: String,
        isProjectImport: Bool,
        work: ArchiveWork? = nil
    ) -> (url: URL?, statusMessage: String) {
        let fm = FileManager.default
        let didAccess = zipURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { zipURL.stopAccessingSecurityScopedResource() }
        }

        try? fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let rawBase = zipURL.deletingPathExtension().lastPathComponent
        let baseName = sanitizeFolderName(rawBase, fallback: defaultBaseName)

        let localZipCopy = fm.temporaryDirectory.appendingPathComponent("zip_in_\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: localZipCopy) }
        if let work {
            do {
                let item = try ProjectFileCatalog.entry(zipURL,path:zipURL.lastPathComponent)
                guard !item.folder else { throw CocoaError(.fileReadNoPermission) }
                try work.ensureSpace(item.bytes)
                try work.copy(zipURL,to:localZipCopy,size:item.bytes,offset:0,total:item.bytes)
                guard try ProjectFileCatalog.entry(zipURL,path:item.path) == item else { throw CocoaError(.fileReadUnknown) }
            } catch { return (nil,error.localizedDescription) }
        } else {
            let copyOutcome = copyExternalFileToLocalTemp(
                sourceURL: zipURL,
                destinationURL: localZipCopy,
                maxBytes: maxExternalZipCopyBytes
            )
            switch copyOutcome {
            case .tooLarge:
                return (nil, "Lỗi giải nén .zip: Tệp nén vượt giới hạn \(maxExternalZipCopyBytes / (1024 * 1024)) MiB.")
            case .failed:
                return (nil, "Lỗi giải nén .zip: Không thể đọc tệp lưu trữ nguồn.")
            case .copied:
                break
            }

        }

        let tempExtract = fm.temporaryDirectory.appendingPathComponent("extract_\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: tempExtract, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempExtract) }

        do {
            if let work {
                try SafeZipExtractor.extract(from:localZipCopy,to:tempExtract,maxEntries:10000,
                                             maxTotalUncompressedBytes:ArchiveWork.limit,maxSingleFileBytes:ArchiveWork.limit,work:work)
                try work.check()
            } else {
                try SafeZipExtractor.extract(from:localZipCopy,to:tempExtract)
            }
            purgeMacOSArchiveJunk(in: tempExtract)

            let children = ((try? fm.contentsOfDirectory(
                at: tempExtract,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            )) ?? []).filter { $0.lastPathComponent != "__MACOSX" && $0.lastPathComponent != ".DS_Store" }

            let sourceDir: URL
            let preferredFolderName: String
            if children.count == 1,
               SafeZipExtractor.fileTypeViaLstat(children[0].path) == UInt32(S_IFDIR) {
                sourceDir = children[0]
                preferredFolderName = sanitizeFolderName(children[0].lastPathComponent, fallback: baseName)
            } else {
                sourceDir = tempExtract
                preferredFolderName = baseName
            }

            let parentCanon = WorkspaceManager.canonicalPath(parentDir)
            let parentPrefix = parentCanon == "/" ? "/" : parentCanon + "/"

            var targetFolder = parentDir.appendingPathComponent(preferredFolderName, isDirectory: true)
            var suffixCounter = 0
            while SafeZipExtractor.fileTypeViaLstat(targetFolder.path) != nil {
                suffixCounter += 1
                let shortTag = String(UUID().uuidString.prefix(6)).lowercased()
                targetFolder = parentDir.appendingPathComponent(
                    "\(preferredFolderName)-\(suffixCounter)-\(shortTag)",
                    isDirectory: true
                )
            }
            guard WorkspaceManager.canonicalPath(targetFolder).hasPrefix(parentPrefix) else {
                throw SafeZipExtractor.ExtractionError.pathEscapesDestination(preferredFolderName)
            }

            if let work {
                try work.beginCommit()
                try TextFileTransaction.moveWithoutReplacing(from:sourceDir,to:targetFolder)
            } else {
                try copyRegularTreeWithoutSymlinks(from: sourceDir, to: targetFolder)
            }
            purgeMacOSArchiveJunk(in: targetFolder)

            let msg = isProjectImport
                ? "Đã giải nén & nhập dự án: \(targetFolder.lastPathComponent)"
                : "Đã giải nén \(zipURL.lastPathComponent) -> \(targetFolder.lastPathComponent)/"
            return (targetFolder, msg)
        } catch {
            return (nil, "Lỗi giải nén .zip: \(error.localizedDescription)")
        }
    }

    nonisolated private static func copyRegularTreeWithoutSymlinks(
        from sourceRoot: URL,
        to destinationRoot: URL
    ) throws {
        let fm = FileManager.default
        guard SafeZipExtractor.fileTypeViaLstat(sourceRoot.path) == UInt32(S_IFDIR) else {
            throw SafeZipExtractor.ExtractionError.invalidArchive
        }
        try fm.createDirectory(at: destinationRoot, withIntermediateDirectories: false)

        do {
            let srcCanon = WorkspaceManager.canonicalPath(sourceRoot)
            let srcPrefix = srcCanon == "/" ? "/" : srcCanon + "/"
            let dstCanon = WorkspaceManager.canonicalPath(destinationRoot)
            let dstPrefix = dstCanon == "/" ? "/" : dstCanon + "/"

            guard let enumerator = fm.enumerator(
                at: sourceRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) else {
                throw SafeZipExtractor.ExtractionError.invalidArchive
            }

            for case let itemURL as URL in enumerator {
                try Task.checkCancellation()
                guard let fileType = SafeZipExtractor.fileTypeViaLstat(itemURL.path) else { continue }
                if fileType == UInt32(S_IFLNK) {
                    throw SafeZipExtractor.ExtractionError.symlinkNotAllowed(itemURL.lastPathComponent)
                }
                let name = itemURL.lastPathComponent
                let isDir = (fileType == UInt32(S_IFDIR))
                if name == "__MACOSX" || name == ".DS_Store" {
                    if isDir { enumerator.skipDescendants() }
                    continue
                }

                let itemCanon = WorkspaceManager.canonicalPath(itemURL)
                guard itemCanon.hasPrefix(srcPrefix) else {
                    throw SafeZipExtractor.ExtractionError.pathEscapesDestination(name)
                }
                let relPath = String(itemCanon.dropFirst(srcPrefix.count))
                let trimmedRel = relPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedRel.isEmpty,
                      !trimmedRel.hasPrefix("/"),
                      !trimmedRel.contains("\\"),
                      !trimmedRel.contains("\0") else {
                    throw SafeZipExtractor.ExtractionError.unsafeEntryPath(relPath)
                }
                let rawSegments = relPath.split(separator: "/", omittingEmptySubsequences: false)
                guard !rawSegments.isEmpty,
                      !rawSegments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                    throw SafeZipExtractor.ExtractionError.unsafeEntryPath(relPath)
                }

                let normalizedSegments = rawSegments.map { AgentContextSecretGuard.normalizedSegment($0) }
                let skippedProtectedMetadata: Set<String> = [
                    ".git", ".3012meta", ".3012vault", ".3012baseline.json", ".3012deleted.json", ".git-credentials"
                ]
                if normalizedSegments.contains(where: { skippedProtectedMetadata.contains($0) }) {
                    if isDir { enumerator.skipDescendants() }
                    continue
                }
                if normalizedSegments.contains(".3012") {
                    if isDir && ((rawSegments.count == 1 && rawSegments[0] == ".3012")
                        || (rawSegments.count == 2 && rawSegments[0] == ".3012" && rawSegments[1] == "skills")) {
                        continue
                    }
                    if isDir || !AgentFilePatchEngine.isSafeRelativePath(relPath) {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                }

                guard AgentFilePatchEngine.isSafeRelativePath(relPath) else {
                    throw SafeZipExtractor.ExtractionError.unsafeEntryPath(relPath)
                }

                let targetURL = destinationRoot.appendingPathComponent(relPath, isDirectory: isDir)
                let targetCanon = WorkspaceManager.canonicalPath(targetURL)
                guard targetCanon.hasPrefix(dstPrefix) else {
                    throw SafeZipExtractor.ExtractionError.pathEscapesDestination(relPath)
                }

                if isDir {
                    try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                } else if fileType == UInt32(S_IFREG) {
                    try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    _ = try streamCopySingleFile(from: itemURL, to: targetURL, maxBytes: 50 * 1024 * 1024)
                }
            }
        } catch {
            try? fm.removeItem(at: destinationRoot)
            throw error
        }
    }

    nonisolated private static func streamCopySingleFile(
        from sourceURL: URL,
        to destinationURL: URL,
        maxBytes: Int64
    ) throws -> Int64 {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try? fm.removeItem(at: destinationURL)
        }
        let inFD = Darwin.open(sourceURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard inFD >= 0 else {
            throw SafeZipExtractor.ExtractionError.ioFailure(sourceURL.lastPathComponent)
        }
        defer { _ = Darwin.close(inFD) }
        var inStat = Darwin.stat()
        guard Darwin.fstat(inFD, &inStat) == 0,
              (UInt32(inStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            throw SafeZipExtractor.ExtractionError.unsafeEntryPath(sourceURL.lastPathComponent)
        }
        let inHandle = FileHandle(fileDescriptor: inFD, closeOnDealloc: false)

        let outFD = Darwin.open(destinationURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard outFD >= 0 else {
            throw SafeZipExtractor.ExtractionError.ioFailure(destinationURL.lastPathComponent)
        }
        let outHandle = FileHandle(fileDescriptor: outFD, closeOnDealloc: false)
        var totalBytes: Int64 = 0
        do {
            defer { try? outHandle.close() }
            while true {
                guard let chunk = try inHandle.read(upToCount: copyChunkBytes), !chunk.isEmpty else {
                    break
                }
                totalBytes += Int64(chunk.count)
                if totalBytes > maxBytes {
                    throw ExportStageError.exportSizeLimitExceeded(maxBytes)
                }
                try outHandle.write(contentsOf: chunk)
            }
        } catch {
            try? fm.removeItem(at: destinationURL)
            throw error
        }
        return totalBytes
    }

    nonisolated private static func copyExternalFileToLocalTemp(
        sourceURL: URL,
        destinationURL: URL,
        maxBytes: Int64 = maxExternalZipCopyBytes
    ) -> ExternalCopyOutcome {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try? fm.removeItem(at: destinationURL)
        }
        var outcome: ExternalCopyOutcome = .failed
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordError: NSError?
        coordinator.coordinate(readingItemAt: sourceURL, options: .withoutChanges, error: &coordError) { coordinatedURL in
            outcome = streamCopyExternalBounded(from: coordinatedURL, to: destinationURL, maxBytes: maxBytes)
        }
        if outcome == .failed || coordError != nil {
            if outcome != .copied && outcome != .tooLarge {
                outcome = streamCopyExternalBounded(from: sourceURL, to: destinationURL, maxBytes: maxBytes)
            }
        }
        return outcome
    }

    nonisolated private static func streamCopyExternalBounded(
        from sourceURL: URL,
        to destinationURL: URL,
        maxBytes: Int64
    ) -> ExternalCopyOutcome {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try? fm.removeItem(at: destinationURL)
        }
        let inFD = Darwin.open(sourceURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard inFD >= 0 else {
            return .failed
        }
        defer { _ = Darwin.close(inFD) }
        var inStat = Darwin.stat()
        guard Darwin.fstat(inFD, &inStat) == 0,
              (UInt32(inStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
            return .failed
        }
        let inHandle = FileHandle(fileDescriptor: inFD, closeOnDealloc: false)

        let outFD = Darwin.open(destinationURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard outFD >= 0 else {
            return .failed
        }
        let outHandle = FileHandle(fileDescriptor: outFD, closeOnDealloc: false)
        var totalBytes: Int64 = 0
        var exceeded = false
        var failed = false
        do {
            defer { try? outHandle.close() }
            while true {
                guard let chunk = try inHandle.read(upToCount: copyChunkBytes), !chunk.isEmpty else {
                    break
                }
                totalBytes += Int64(chunk.count)
                if totalBytes > maxBytes {
                    exceeded = true
                    break
                }
                try outHandle.write(contentsOf: chunk)
            }
        } catch {
            failed = true
        }
        if exceeded {
            try? fm.removeItem(at: destinationURL)
            return .tooLarge
        }
        if failed || !fm.fileExists(atPath: destinationURL.path) {
            try? fm.removeItem(at: destinationURL)
            return .failed
        }
        return .copied
    }

    nonisolated private static func purgeMacOSArchiveJunk(in directory: URL) {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        ) {
            for item in items {
                guard let fileType = SafeZipExtractor.fileTypeViaLstat(item.path) else { continue }
                if fileType == UInt32(S_IFLNK) { continue }
                let name = item.lastPathComponent
                if name == "__MACOSX" || name == ".DS_Store" {
                    try? fm.removeItem(at: item)
                } else if fileType == UInt32(S_IFDIR) {
                    purgeMacOSArchiveJunk(in: item)
                }
            }
        }
    }
}
