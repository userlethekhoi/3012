import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

extension TheosBuildService {
    // MARK: - Helpers & Streaming CAS Scanner
    nonisolated static func isSafeSingleArtifactFileName(_ fileName: String) -> Bool {
        guard !fileName.isEmpty,
              fileName != ".",
              fileName != "..",
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.contains("\0") else {
            return false
        }
        return true
    }

    nonisolated static func isSafeExistingFileOrAbsent(_ url: URL) -> Bool {
        var st = Darwin.stat()
        if Darwin.lstat(url.path, &st) == 0 {
            return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
        }
        return errno == ENOENT
    }

    nonisolated static func isCanonicalPathInside(_ url: URL, canonicalRoot: String) -> Bool {
        let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
        let canon = WorkspaceManager.canonicalPath(url)
        return canon.hasPrefix(rootPrefix)
    }

    nonisolated static func prepareSafeWorkspaceWriteTarget(
        workspaceRoot: URL,
        relativeDirectories: [String],
        fileName: String
    ) -> URL? {
        guard isSafeSingleArtifactFileName(fileName) else { return nil }
        let canonRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let fm = FileManager.default
        var currentDir = workspaceRoot
        for comp in relativeDirectories {
            guard isSafeSingleArtifactFileName(comp) else { return nil }
            currentDir = currentDir.appendingPathComponent(comp, isDirectory: true)
            var st = Darwin.stat()
            if Darwin.lstat(currentDir.path, &st) == 0 {
                guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                    return nil
                }
            } else if errno == ENOENT {
                do {
                    try fm.createDirectory(at: currentDir, withIntermediateDirectories: false)
                } catch {
                    return nil
                }
                var postSt = Darwin.stat()
                guard Darwin.lstat(currentDir.path, &postSt) == 0,
                      (UInt32(postSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR) else {
                    return nil
                }
            } else {
                return nil
            }
            guard isCanonicalPathInside(currentDir, canonicalRoot: canonRoot) else {
                return nil
            }
        }
        let targetURL = currentDir.appendingPathComponent(fileName)
        guard isSafeExistingFileOrAbsent(targetURL),
              isCanonicalPathInside(targetURL, canonicalRoot: canonRoot) else {
            return nil
        }
        return targetURL
    }

    nonisolated static func isValidJobID(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 128 else { return false }
        return raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57)
                || (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || v == 45
                || v == 95
        }
    }

    nonisolated private static func isSensitiveTheosPackagingPath(
        relPath: String,
        itemName: String,
        isDirectory: Bool
    ) -> Bool {
        let lowerName = itemName.lowercased()
        if lowerName == ".ssh" || lowerName == ".aws" {
            return true
        }
        if isDirectory {
            return AgentContextSecretGuard.isSensitivePath(relPath)
        }
        if lowerName == ".env" || lowerName.hasPrefix(".env.") {
            return true
        }
        let ext = (itemName as NSString).pathExtension.lowercased()
        let sensitiveExts: Set<String> = [
            "p12", "pfx", "pem", "key", "p8", "mobileprovision", "provisionprofile"
        ]
        if sensitiveExts.contains(ext) {
            return true
        }
        return AgentContextSecretGuard.isSensitivePath(relPath)
    }

    nonisolated static func formatByteCount(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        if bytes < 1024 { return "\(bytes) B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    nonisolated private static func dataFromHex(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var out = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return out
    }

    nonisolated private static func casIndexCacheURL(for workspaceRoot: URL) -> URL {
        let canon = WorkspaceManager.canonicalPath(workspaceRoot)
        let digest = SHA256.hash(data: Data(canon.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return cachesDir.appendingPathComponent("3012_cas_index_v1_\(hex).json")
    }

    nonisolated static func scanWorkspaceForCAS(workspaceRoot: URL) -> CASWorkspaceScan {
        let fm = FileManager.default
        let projectName = sanitizeRemoteSlug(workspaceRoot.lastPathComponent)
        let excludedDirs: Set<String> = [
            ".git", ".theos", "packages", ".build", "build",
            "node_modules", "__MACOSX", ".swiftpm", "DerivedData", "__pycache__",
            ".ssh", ".aws"
        ]
        let excludedDirSuffixes = [".dsym", ".xcarchive"]
        let excludedFileExts: Set<String> = [
            "ipa", "tipa", "deb", "dmg", "iso",
            "p12", "pfx", "pem", "key", "p8", "mobileprovision", "provisionprofile"
        ]
        let canonicalRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"

        let cacheURL = casIndexCacheURL(for: workspaceRoot)
        var previousCache: [String: CASCachedFileRecord] = [:]
        if let raw = try? Data(contentsOf: cacheURL),
           let decoded = try? JSONDecoder().decode([String: CASCachedFileRecord].self, from: raw) {
            previousCache = decoded
        }

        var nextCache: [String: CASCachedFileRecord] = [:]
        var files: [CASManifestEntry] = []
        var chunksByHash: [String: CASChunkLoc] = [:]
        var orderedUniqueHashes: [String] = []
        var seenUniqueHashes: Set<String> = []
        var totalBytes: Int64 = 0
        var cacheHits = 0
        var truncatedReason: String? = nil

        guard let enumerator = fm.enumerator(
            at: workspaceRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        ) else {
            return CASWorkspaceScan(
                projectName: projectName,
                totalBytes: 0,
                files: [],
                chunksByHash: [:],
                orderedUniqueHashes: [],
                cacheHits: 0,
                truncatedReason: "Không thể đọc thư mục dự án."
            )
        }

        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            if isSymbolicLinkViaLstat(url) {
                continue
            }
            let isRealDir = isNonSymlinkDirectory(url)
            if excludedDirs.contains(name)
                || excludedDirSuffixes.contains(where: { lowerName.hasSuffix($0) })
                || name.hasPrefix(".3012")
                || name == ".DS_Store" {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }
            var itemStat = Darwin.stat()
            guard Darwin.lstat(url.path, &itemStat) == 0,
                  (UInt32(itemStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                continue
            }
            let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])

            let ext = url.pathExtension.lowercased()
            if excludedFileExts.contains(ext) || lowerName.hasSuffix("-theos.zip") {
                continue
            }

            let canonicalItem = WorkspaceManager.canonicalPath(url)
            guard canonicalItem.hasPrefix(rootPrefix) else { continue }
            let rel = String(canonicalItem.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rel.isEmpty, !rel.contains(".."), rel.count <= 240 else { continue }
            guard rel.split(separator: "/").count <= 12 else { continue }
            if isSensitiveTheosPackagingPath(relPath: rel, itemName: name, isDirectory: false) {
                continue
            }

            if files.count >= maxCommunityProjectFiles {
                truncatedReason = "Dự án vượt quá giới hạn \(maxCommunityProjectFiles) file."
                break
            }

            let fileSize = Int64(rv?.fileSize ?? 0)
            totalBytes += fileSize
            if totalBytes > maxCommunityProjectBytes {
                let maxMB = maxCommunityProjectBytes / (1024 * 1024)
                truncatedReason = "Tổng dung lượng mã nguồn & tài nguyên vượt quá giới hạn \(maxMB) MB."
                break
            }

            let mtimeMs: Int64
            if let mdate = rv?.contentModificationDate {
                let rawMs = (mdate.timeIntervalSince1970 * 1000.0).rounded()
                mtimeMs = (rawMs.isFinite && rawMs >= -9.0e18 && rawMs <= 9.0e18) ? Int64(rawMs) : 0
            } else {
                mtimeMs = 0
            }

            let posixPerms = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
            let isExec: Bool = (posixPerms & 0o111) != 0

            var chunkHashes: [String] = []
            var chunkLocs: [CASChunkLoc] = []
            var usedCache = false

            if fileSize == 0 {
                usedCache = true
            } else if let cached = previousCache[rel],
                      cached.size == fileSize,
                      cached.mtimeMs == mtimeMs {
                let expectedCount = Int((fileSize + Int64(casChunkSize) - 1) / Int64(casChunkSize))
                if cached.chunks.count == expectedCount {
                    var builtLocs: [CASChunkLoc] = []
                    var allValid = true
                    for (idx, hex) in cached.chunks.enumerated() {
                        let low = hex.lowercased()
                        guard low.count == 64, let raw = dataFromHex(low), raw.count == 32 else {
                            allValid = false
                            break
                        }
                        let offset = UInt64(idx) * UInt64(casChunkSize)
                        let rem = fileSize - Int64(offset)
                        let len = Int(min(Int64(casChunkSize), rem))
                        builtLocs.append(CASChunkLoc(
                            fileURL: url,
                            offset: offset,
                            length: len,
                            sha256Hex: low,
                            sha256Raw: raw
                        ))
                    }
                    if allValid {
                        chunkHashes = builtLocs.map(\.sha256Hex)
                        chunkLocs = builtLocs
                        usedCache = true
                        cacheHits += 1
                    }
                }
            }

            if !usedCache && fileSize > 0 {
                do {
                    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard fd >= 0 else { continue }
                    defer { _ = Darwin.close(fd) }
                    var fSt = Darwin.stat()
                    guard Darwin.fstat(fd, &fSt) == 0,
                          (UInt32(fSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                        continue
                    }
                    let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                    var offset: UInt64 = 0
                    while offset < UInt64(fileSize) {
                        let chunkStart = offset
                        let chunkTarget = Int(min(Int64(casChunkSize), fileSize - Int64(chunkStart)))
                        var hasher = SHA256()
                        var chunkRead = 0
                        while chunkRead < chunkTarget {
                            let step = min(1_048_576, chunkTarget - chunkRead)
                            let sliceData: Data? = try autoreleasepool {
                                try fh.read(upToCount: step)
                            }
                            guard let slice = sliceData, !slice.isEmpty else { break }
                            hasher.update(data: slice)
                            chunkRead += slice.count
                        }
                        guard chunkRead > 0 else { break }
                        let digest = Data(hasher.finalize())
                        let hex = digest.map { String(format: "%02x", $0) }.joined()
                        chunkHashes.append(hex)
                        chunkLocs.append(CASChunkLoc(
                            fileURL: url,
                            offset: chunkStart,
                            length: chunkRead,
                            sha256Hex: hex,
                            sha256Raw: digest
                        ))
                        offset += UInt64(chunkRead)
                    }
                } catch {
                    continue
                }
            }

            nextCache[rel] = CASCachedFileRecord(
                size: fileSize,
                mtimeMs: mtimeMs,
                exec: isExec,
                chunks: chunkHashes
            )
            files.append(CASManifestEntry(
                path: rel,
                size: fileSize,
                chunks: chunkHashes,
                exec: isExec
            ))
            for loc in chunkLocs {
                if loc.sha256Hex != emptyFileSHA256 {
                    if chunksByHash[loc.sha256Hex] == nil {
                        chunksByHash[loc.sha256Hex] = loc
                    }
                    if !seenUniqueHashes.contains(loc.sha256Hex) {
                        seenUniqueHashes.insert(loc.sha256Hex)
                        orderedUniqueHashes.append(loc.sha256Hex)
                    }
                }
            }
        }

        if truncatedReason == nil, let encoded = try? JSONEncoder().encode(nextCache) {
            try? encoded.write(to: cacheURL, options: .atomic)
        }

        files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return CASWorkspaceScan(
            projectName: projectName,
            totalBytes: totalBytes,
            files: files,
            chunksByHash: chunksByHash,
            orderedUniqueHashes: orderedUniqueHashes,
            cacheHits: cacheHits,
            truncatedReason: truncatedReason
        )
    }

    nonisolated static func writeCASBatchTempFile(batch: [CASChunkLoc]) -> URL? {
        guard !batch.isEmpty else { return nil }
        let fm = FileManager.default
        let batchURL = fm.temporaryDirectory.appendingPathComponent("3012_cas_batch_\(UUID().uuidString).bin")
        guard fm.createFile(atPath: batchURL.path, contents: nil) else { return nil }

        do {
            let outHandle = try FileHandle(forWritingTo: batchURL)
            defer { try? outHandle.close() }

            var header = Data("3012CAS1".utf8)
            var beCount = UInt32(batch.count).bigEndian
            withUnsafeBytes(of: &beCount) { header.append(contentsOf: $0) }
            try outHandle.write(contentsOf: header)

            for loc in batch {
                var meta = Data()
                meta.append(loc.sha256Raw)
                var beLen = UInt32(loc.length).bigEndian
                withUnsafeBytes(of: &beLen) { meta.append(contentsOf: $0) }
                try outHandle.write(contentsOf: meta)

                if loc.length > 0 {
                    let fd = Darwin.open(loc.fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard fd >= 0 else {
                        try? fm.removeItem(at: batchURL)
                        return nil
                    }
                    defer { _ = Darwin.close(fd) }
                    var fSt = Darwin.stat()
                    guard Darwin.fstat(fd, &fSt) == 0,
                          (UInt32(fSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                        try? fm.removeItem(at: batchURL)
                        return nil
                    }
                    let inHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                    try inHandle.seek(toOffset: loc.offset)
                    var left = loc.length
                    while left > 0 {
                        let step = min(524_288, left)
                        let sliceOpt: Data? = try autoreleasepool {
                            try inHandle.read(upToCount: step)
                        }
                        guard let slice = sliceOpt, !slice.isEmpty else {
                            try? fm.removeItem(at: batchURL)
                            return nil
                        }
                        try outHandle.write(contentsOf: slice)
                        left -= slice.count
                    }
                }
            }
            return batchURL
        } catch {
            try? fm.removeItem(at: batchURL)
            return nil
        }
    }
    func appendLog(_ text: String, runner: CodeRunnerService?) {
        buildLog += text
        if buildLog.count > 120_000 {
            buildLog = String(buildLog.suffix(100_000))
        }
        runner?.consoleOutput = buildLog
    }

    func normalizedBaseURL() -> URL? {
        var raw = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || Self.isMisconfiguredRootHost(raw) {
            raw = Self.defaultServerURL
        }
        if !raw.hasPrefix("http://") && !raw.hasPrefix("https://") {
            raw = "https://" + raw
        }
        while raw.hasSuffix("/") { raw.removeLast() }
        return URL(string: raw)
    }

    struct LocalDeltaFile: Sendable {
        let relPath: String
        let fileURL: URL
        let sizeBytes: Int64
        let sha256Hex: String
    }

    nonisolated static func sanitizeRemoteSlug(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : Character("-") }
        let collapsed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return collapsed.isEmpty ? "project" : String(collapsed.prefix(48))
    }

    nonisolated static func isSymbolicLinkViaLstat(_ url: URL) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK)
    }

    nonisolated static func isNonSymlinkDirectory(_ url: URL) -> Bool {
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFDIR)
    }

    nonisolated static func collectCleanLocalFiles(in workspaceRoot: URL) -> [LocalDeltaFile] {
        let fm = FileManager.default
        let excludedDirs: Set<String> = [
            ".git", ".theos", "packages", ".build", "build",
            "node_modules", "__MACOSX", ".swiftpm", "DerivedData", "__pycache__",
            ".ssh", ".aws"
        ]
        let excludedDirSuffixes = [".dsym", ".xcarchive"]
        let excludedFileExts: Set<String> = [
            "ipa", "tipa", "deb", "dmg", "iso",
            "p12", "pfx", "pem", "key", "p8", "mobileprovision", "provisionprofile"
        ]
        let canonicalRoot = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"

        var results: [LocalDeltaFile] = []
        guard let enumerator = fm.enumerator(
            at: workspaceRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return results
        }

        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            if isSymbolicLinkViaLstat(url) {
                continue
            }
            let isRealDir = isNonSymlinkDirectory(url)
            if excludedDirs.contains(name)
                || excludedDirSuffixes.contains(where: { lowerName.hasSuffix($0) })
                || name.hasPrefix(".3012")
                || name == ".DS_Store" {
                if isRealDir { enumerator.skipDescendants() }
                continue
            }
            if isRealDir { continue }

            let ext = url.pathExtension.lowercased()
            if excludedFileExts.contains(ext) || lowerName.hasSuffix("-theos.zip") {
                continue
            }

            let canonicalItem = WorkspaceManager.canonicalPath(url)
            guard canonicalItem.hasPrefix(rootPrefix) else { continue }
            let rel = String(canonicalItem.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rel.isEmpty, !rel.contains("..") else { continue }
            if isSensitiveTheosPackagingPath(relPath: rel, itemName: name, isDirectory: false) {
                continue
            }
            let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            var st = Darwin.stat()
            guard Darwin.fstat(fd, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                  st.st_size >= 0 else {
                _ = Darwin.close(fd)
                continue
            }
            let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var hasher = SHA256()
            var fileSize: Int64 = 0
            var readFailed = false
            do {
                defer { try? fh.close() }
                while true {
                    if Task.isCancelled {
                        readFailed = true
                        break
                    }
                    let chunk: Data? = try autoreleasepool {
                        try fh.read(upToCount: 262_144)
                    }
                    guard let slice = chunk, !slice.isEmpty else { break }
                    hasher.update(data: slice)
                    fileSize += Int64(slice.count)
                }
            } catch {
                readFailed = true
            }
            if readFailed { continue }
            let digest = hasher.finalize()
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            results.append(LocalDeltaFile(relPath: rel, fileURL: url, sizeBytes: fileSize, sha256Hex: hex))
        }
        return results
    }

    nonisolated private static func readBoundedRegularFileData(at url: URL, maxBytes: Int) -> Data? {
        try? readBoundedRegularFileDataThrowing(at: url, maxBytes: maxBytes)
    }

    nonisolated static func readBoundedRegularFileDataThrowing(at url: URL, maxBytes: Int) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "Could not open regular file safely: \(url.lastPathComponent)"]
            )
        }
        defer { _ = Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0,
              (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
              st.st_size >= 0 else {
            throw NSError(
                domain: "TheosBuildService",
                code: -1010,
                userInfo: [NSLocalizedDescriptionKey: "Refused to read non-regular file: \(url.lastPathComponent)"]
            )
        }
        guard st.st_size <= Int64(maxBytes) else {
            throw NSError(
                domain: "TheosBuildService",
                code: -1011,
                userInfo: [NSLocalizedDescriptionKey: "File exceeds size limit (\(maxBytes / (1024 * 1024)) MiB): \(url.lastPathComponent)"]
            )
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else {
            throw NSError(
                domain: "TheosBuildService",
                code: -1011,
                userInfo: [NSLocalizedDescriptionKey: "File exceeds size limit (\(maxBytes / (1024 * 1024)) MiB): \(url.lastPathComponent)"]
            )
        }
        return data
    }

    nonisolated static func readBoundedRegularUTF8String(at url: URL, maxBytes: Int = 2 * 1024 * 1024) -> String? {
        guard let data = readBoundedRegularFileData(at: url, maxBytes: maxBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    nonisolated static func isSafeNonSymlinkWriteTarget(_ url: URL) -> Bool {
        var st = Darwin.stat()
        if Darwin.lstat(url.path, &st) == 0 {
            return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
        }
        return errno == ENOENT
    }

    nonisolated static func createCleanTheosZipData(workspaceRoot: URL) -> Data? {
        let fm = FileManager.default
        let maxTotalZipBytes: Int64 = 128 * 1024 * 1024
        var stagedBytes: Int64 = 0
        let stageID = UUID().uuidString
        let stageParent = fm.temporaryDirectory.appendingPathComponent("3012_stage_\(stageID)", isDirectory: true)
        let projectStage = stageParent.appendingPathComponent(workspaceRoot.lastPathComponent, isDirectory: true)
        let destZip = fm.temporaryDirectory.appendingPathComponent("3012_theos_\(stageID).zip")

        defer {
            try? fm.removeItem(at: stageParent)
            try? fm.removeItem(at: destZip)
        }

        do {
            try fm.createDirectory(at: projectStage, withIntermediateDirectories: true)
            let excludedDirs: Set<String> = [
                ".git", ".theos", "packages", ".build", "build",
                "node_modules", "__MACOSX", ".swiftpm", "DerivedData", "__pycache__",
                ".ssh", ".aws"
            ]
            let excludedDirSuffixes = [".dsym", ".xcarchive"]
            let excludedFileExts: Set<String> = [
                "ipa", "tipa", "deb", "dmg", "iso",
                "p12", "pfx", "pem", "key", "p8", "mobileprovision", "provisionprofile"
            ]
            let canonicalRoot = WorkspaceManager.canonicalPath(workspaceRoot)
            let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
            if let enumerator = fm.enumerator(
                at: workspaceRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) {
                for case let url as URL in enumerator {
                    let name = url.lastPathComponent
                    let lowerName = name.lowercased()
                    if isSymbolicLinkViaLstat(url) {
                        continue
                    }
                    let isDir = isNonSymlinkDirectory(url)
                    if excludedDirs.contains(name)
                        || excludedDirSuffixes.contains(where: { lowerName.hasSuffix($0) })
                        || name.hasPrefix(".3012")
                        || name == ".DS_Store" {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                    if !isDir {
                        let ext = url.pathExtension.lowercased()
                        if excludedFileExts.contains(ext) || lowerName.hasSuffix("-theos.zip") {
                            continue
                        }
                    }
                    let canonicalItem = WorkspaceManager.canonicalPath(url)
                    guard canonicalItem.hasPrefix(rootPrefix) else {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                    let rel = String(canonicalItem.dropFirst(rootPrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    guard !rel.isEmpty else { continue }
                    if isSensitiveTheosPackagingPath(relPath: rel, itemName: name, isDirectory: isDir) {
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }
                    let targetURL = projectStage.appendingPathComponent(rel)
                    if isDir {
                        try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                    } else {
                        var itemStat = Darwin.stat()
                        guard Darwin.lstat(url.path, &itemStat) == 0,
                              (UInt32(itemStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                              itemStat.st_size >= 0 else {
                            continue
                        }
                        guard itemStat.st_size <= maxTotalZipBytes - stagedBytes else {
                            return nil
                        }
                        stagedBytes += itemStat.st_size
                        try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.copyItem(at: url, to: targetURL)
                    }
                }
            }

            try fm.zipItem(at: projectStage, to: destZip, shouldKeepParent: true)
            return readBoundedRegularFileData(at: destZip, maxBytes: Int(maxTotalZipBytes))
        } catch {
            return nil
        }
    }

    nonisolated static func escapeXML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    static func sanitizeSymbolName(_ raw: String, fallback: String) -> String {
        let allowed = raw.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
        var out = String(String.UnicodeScalarView(allowed))
        if let first = out.first, first.isNumber {
            out = "T" + out
        }
        return out.isEmpty ? fallback : out
    }

    static func githubWorkflowTemplate(scheme: TheosPackageScheme) -> String {
        let schemeLine = scheme == .rootful ? "" : " THEOS_PACKAGE_SCHEME=\(scheme.rawValue)"
        return """
        name: Build Theos Tweak

        on:
          workflow_dispatch:
          push:

        jobs:
          build:
            runs-on: ubuntu-22.04
            container:
              image: ghcr.io/theos/theos:latest
            steps:
              - uses: actions/checkout@v4
              - name: Build .deb & .dylib
                run: make -j2 package FINALPACKAGE=1\(schemeLine)
              - uses: actions/upload-artifact@v4
                with:
                  name: theos-packages
                  path: |
                    packages/*.deb
                    .theos/obj/*.dylib
        """
    }
}
