import Darwin
import Foundation
import UniformTypeIdentifiers

// MARK: - Non-Actor Filesystem & Walkthrough Helpers

enum ProductivityFileSafetyHelper {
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

enum DroppedProviderReadOutcome: Sendable {
    case loaded(cleanName: String, content: String)
    case permissionDenied(String)
    case skipped(String)
}

final class OneShotContinuationBox<T: Sendable>: @unchecked Sendable {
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

final class ProgressCancelBox: @unchecked Sendable {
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
