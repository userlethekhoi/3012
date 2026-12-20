import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

extension SSHWorkspaceService {
    // MARK: - SFTP Remote File Explorer & Seamless Editor Sync
    public func refreshRemoteDirectory(at customPath: String? = nil) async {
        guard let sftp = sftpClient else { return }
        let gen = connectGeneration
        let target = customPath ?? currentRemoteDirectory
        do {
            let canonical = (try? await sftp.getRealPath(atPath: target)) ?? target
            guard self.connectGeneration == gen else { return }
            let namePackets = try await sftp.listDirectory(atPath: canonical)
            guard self.connectGeneration == gen else { return }
            var parsed: [SFTPRemoteItem] = []

            for packet in namePackets {
                for comp in packet.components {
                    let fname = comp.filename
                    guard fname != "." && fname != ".." && !fname.contains("/") && !fname.contains("\\") else { continue }
                    let isDir: Bool
                    if let perms = comp.attributes.permissions {
                        isDir = (perms & 0o170000) == 0o040000
                    } else {
                        isDir = comp.longname.hasPrefix("d")
                    }
                    let joined = canonical == "/" ? "/\(fname)" : "\(canonical)/\(fname)"
                    parsed.append(SFTPRemoteItem(
                        name: fname,
                        fullPath: joined,
                        isDirectory: isDir,
                        sizeBytes: comp.attributes.size ?? 0
                    ))
                }
            }

            parsed.sort { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory && !rhs.isDirectory
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

            self.currentRemoteDirectory = canonical
            self.remoteEntries = parsed
        } catch {
            guard self.connectGeneration == gen else { return }
            self.statusMessage = L10n.tr("Lỗi đọc SFTP: \(error.localizedDescription)", "SFTP read error: {0}", values: ["\(error.localizedDescription)"])
        }
    }

    public func navigateUpRemoteDirectory() async {
        guard currentRemoteDirectory != "/" else { return }
        let parent = (currentRemoteDirectory as NSString).deletingLastPathComponent
        await refreshRemoteDirectory(at: parent.isEmpty ? "/" : parent)
    }

    public func downloadRemoteFileToLocalCache(remotePath: String, maxBytes: Int = 25 * 1024 * 1024) async -> URL? {
        guard let sftp = sftpClient, let profile = connectedProfile else { return nil }
        let gen = connectGeneration
        do {
            let data = try await sftp.withFile(filePath: remotePath, flags: .read) { file in
                try await Self.readBoundedSFTPFile(file, maxBytes: maxBytes)
            }
            guard self.connectGeneration == gen else { return nil }
            let cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("RemoteSFTP", isDirectory: true)
                .appendingPathComponent(profile.id.uuidString, isDirectory: true)

            let cleanRel = remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let relComponents = cleanRel.split(separator: "/", omittingEmptySubsequences: true)
            guard !relComponents.isEmpty,
                  !cleanRel.contains("\\"),
                  !cleanRel.contains("\0"),
                  relComponents.allSatisfy({ $0 != "." && $0 != ".." }) else {
                throw NSError(domain: "SSHWorkspaceService", code: 403, userInfo: [NSLocalizedDescriptionKey: "Invalid SFTP path"])
            }
            let safeRel = relComponents.map(String.init).joined(separator: "/")
            let localMirrorURL = cacheRoot.appendingPathComponent(safeRel)
            let canonRoot = WorkspaceManager.canonicalPath(cacheRoot)
            let canonMirror = WorkspaceManager.canonicalPath(localMirrorURL)
            guard canonMirror.hasPrefix(canonRoot.hasSuffix("/") ? canonRoot : canonRoot + "/") else {
                throw NSError(domain: "SSHWorkspaceService", code: 403, userInfo: [NSLocalizedDescriptionKey: "SFTP path outside cache root"])
            }
            try FileManager.default.createDirectory(at: localMirrorURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: localMirrorURL, options: .atomic)
            remoteFileBindings[localMirrorURL.standardizedFileURL] = remotePath
            return localMirrorURL
        } catch {
            if self.connectGeneration == gen {
                statusMessage = L10n.tr("Không tải được file SFTP: \(error.localizedDescription)", "Could not download SFTP file: {0}", values: ["\(error.localizedDescription)"])
            }
            return nil
        }
    }

    public func remoteDirectoryBound(to workspaceRoot: URL?) -> String? {
        guard let workspaceRoot, let activeID = connectedProfile?.id else { return nil }
        let canon = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(workspaceRoot))
        return directoryBindings
            .filter {
                $0.profileID == activeID &&
                (canon == $0.localCanonicalPath || canon.hasPrefix($0.localCanonicalPath + "/"))
            }
            .sorted { $0.localCanonicalPath.count > $1.localCanonicalPath.count }
            .first?
            .remotePath
    }

    public func refreshActiveMountedStatus(for workspaceRoot: URL?) {
        activeMountedRemoteProjectPath = remoteDirectoryBound(to: workspaceRoot)
    }

    public func remotePathBound(to localURL: URL) -> String? {
        let stdURL = localURL.standardizedFileURL
        if let direct = remoteFileBindings[stdURL] {
            return direct
        }
        guard let activeID = connectedProfile?.id else { return nil }
        let canon = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(stdURL))
        guard let match = directoryBindings
            .filter({
                $0.profileID == activeID &&
                (canon == $0.localCanonicalPath || canon.hasPrefix($0.localCanonicalPath + "/"))
            })
            .sorted(by: { $0.localCanonicalPath.count > $1.localCanonicalPath.count })
            .first else {
            return nil
        }
        if canon == match.localCanonicalPath {
            return match.remotePath
        }
        let rel = String(canon.dropFirst(match.localCanonicalPath.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !rel.isEmpty else { return match.remotePath }
        return match.remotePath == "/" ? "/\(rel)" : "\(match.remotePath)/\(rel)"
    }

    public func ensureRemoteDirectoryExists(_ remoteDirPath: String) async throws {
        guard let sftp = sftpClient else { return }
        let gen = connectGeneration
        let clean = Self.normalizedCanonDir(remoteDirPath)
        guard !clean.isEmpty, clean != "/" else { return }
        var partial = ""
        for comp in clean.split(separator: "/") {
            guard self.connectGeneration == gen else { return }
            partial += "/\(comp)"
            if verifiedRemoteDirs.contains(partial) { continue }
            try? await sftp.createDirectory(atPath: partial)
            guard self.connectGeneration == gen else { return }
            verifiedRemoteDirs.insert(partial)
        }
    }

    public func syncSavedLocalMirrorIfNeeded(localURL: URL, content: String) {
        let stdURL = localURL.standardizedFileURL
        guard let remotePath = remotePathBound(to: stdURL),
              sftpClient != nil else { return }
        pendingSFTPMirrorWrites[stdURL] = (remotePath: remotePath, content: content)
        guard !activeSFTPMirrorWriteURLs.contains(stdURL) else { return }
        activeSFTPMirrorWriteURLs.insert(stdURL)
        let gen = connectGeneration
        Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.connectGeneration == gen {
                    self.activeSFTPMirrorWriteURLs.remove(stdURL)
                }
            }
            while self.connectGeneration == gen,
                  let next = self.pendingSFTPMirrorWrites.removeValue(forKey: stdURL),
                  let sftp = self.sftpClient {
                do {
                    let parentDir = (next.remotePath as NSString).deletingLastPathComponent
                    if !parentDir.isEmpty && parentDir != "/" && !self.verifiedRemoteDirs.contains(parentDir) {
                        try? await self.ensureRemoteDirectoryExists(parentDir)
                    }
                    var buf = ByteBufferAllocator().buffer(capacity: next.content.utf8.count)
                    buf.writeString(next.content)
                    let finalBuf = buf
                    try await sftp.withFile(filePath: next.remotePath, flags: [.write, .create, .truncate]) { file in
                        try await file.write(finalBuf)
                    }
                    self.statusMessage = L10n.tr("Đã lưu SFTP: \((next.remotePath as NSString).lastPathComponent)", "Saved via SFTP: {0}", values: ["\((next.remotePath as NSString).lastPathComponent)"])
                } catch {
                    self.statusMessage = L10n.tr("Lỗi lưu SFTP: \(error.localizedDescription)", "SFTP save error: {0}", values: ["\(error.localizedDescription)"])
                }
            }
        }
    }

    public func flushPendingSFTPWrites(extraDirtyFiles: [(URL, String)] = []) async {
        for (fileURL, content) in extraDirtyFiles {
            syncSavedLocalMirrorIfNeeded(localURL: fileURL, content: content)
        }
        let gen = connectGeneration
        for _ in 0..<250 {
            if connectGeneration != gen { break }
            if pendingSFTPMirrorWrites.isEmpty && activeSFTPMirrorWriteURLs.isEmpty { break }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    public func mountRemoteProjectDirectory(remotePath: String, into workspace: WorkspaceManager) async -> URL? {
        guard !isMountingRemoteProject, await workspace.saveAllTabsAsync() else { return nil }
        guard let sftp = sftpClient, let profile = connectedProfile else {
            statusMessage = L10n.tr("Chưa kết nối SSH/SFTP tới VPS.", "Not connected to VPS over SSH or SFTP.")
            return nil
        }
        let generation = connectGeneration
        let originalRoot = workspace.rootURL.standardizedFileURL
        @MainActor func stillCurrent() -> Bool {
            connectGeneration == generation && connectedProfile?.id == profile.id
                && workspace.rootURL.standardizedFileURL == originalRoot
        }
        isMountingRemoteProject = true
        defer { if connectGeneration == generation { isMountingRemoteProject = false } }

        let rawTarget = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTarget = rawTarget.isEmpty ? currentRemoteDirectory : rawTarget
        let expandedTarget: String
        if effectiveTarget == "~" || effectiveTarget.hasPrefix("~/") {
            let homeOut = await executeCommandOnVPS("printf '%s' \"$HOME\"").trimmingCharacters(in: .whitespacesAndNewlines)
            if effectiveTarget == "~" {
                expandedTarget = homeOut.isEmpty ? currentRemoteDirectory : homeOut
            } else {
                let suffix = String(effectiveTarget.dropFirst(2))
                expandedTarget = (homeOut.isEmpty ? currentRemoteDirectory : homeOut) + "/" + suffix
            }
        } else {
            expandedTarget = effectiveTarget
        }

        let resolved = (try? await sftp.getRealPath(atPath: expandedTarget)) ?? expandedTarget
        guard stillCurrent() else { return nil }
        let canonicalRemote = Self.normalizedCanonDir(resolved)

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let profileSlug = Self.sanitizeSlug("\(profile.username)-\(profile.host)-\(profile.port)")
        let remoteFolderName = canonicalRemote == "/" ? "root" : (canonicalRemote as NSString).lastPathComponent
        let safeFolder = Self.sanitizeSlug(remoteFolderName)
        let pathHash = SHA256.hash(data: Data(canonicalRemote.utf8))
            .prefix(4)
            .map { String(format: "%02x", $0) }
            .joined()
        let profileMountDir = docs
            .appendingPathComponent("_RemoteVPS", isDirectory: true)
            .appendingPathComponent(profileSlug, isDirectory: true)
        let legacyMountRoot = profileMountDir.appendingPathComponent(safeFolder, isDirectory: true)
        let hashedMountRoot = profileMountDir.appendingPathComponent("\(safeFolder)-\(pathHash)", isDirectory: true)
        let legacyCanon = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(legacyMountRoot))
        let localMountRoot: URL
        if FileManager.default.fileExists(atPath: legacyMountRoot.path),
           directoryBindings.contains(where: { $0.localCanonicalPath == legacyCanon && $0.profileID == profile.id && $0.remotePath == canonicalRemote }) {
            localMountRoot = legacyMountRoot
        } else {
            localMountRoot = hashedMountRoot
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: localMountRoot.path) {
            let canonicalLocal = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(localMountRoot))
            guard directoryBindings.contains(where: { $0.localCanonicalPath == canonicalLocal && $0.profileID == profile.id && $0.remotePath == canonicalRemote }) else {
                statusMessage = L10n.tr("Cache local đã tồn tại nhưng không khớp project/VPS. Giữ nguyên file; đổi tên thư mục cache trước khi tải mới.", "The local cache belongs to another project or VPS. Files were preserved. Rename the cache folder before downloading.")
                return nil
            }
            // Reopening a project must not delete offline edits or pending SFTP writes.
            workspace.switchWorkspaceFolder(to: localMountRoot)
            currentRemoteDirectory = canonicalRemote
            refreshActiveMountedStatus(for: localMountRoot)
            if ptyStdinWriter != nil { sendPTYCommand("cd \(Self.shellQuote(canonicalRemote))") }
            statusMessage = L10n.tr("Đã mở cache local của \(canonicalRemote); giữ nguyên thay đổi offline, không tải đè. Git/SFTP dùng để đồng bộ nội dung mới.", "Opened local cache for {0}. Offline changes are preserved. Use Git or SFTP to sync new content.", values: ["\(canonicalRemote)"])
            return localMountRoot
        }
        let mountParent = localMountRoot.deletingLastPathComponent()
        let stagingDir = mountParent.appendingPathComponent(".3012-mount-\(UUID().uuidString)", isDirectory: true)
        var didCommitStaging = false
        defer {
            if !didCommitStaging {
                try? fm.removeItem(at: stagingDir)
            }
        }
        do {
            try fm.createDirectory(at: mountParent, withIntermediateDirectories: true)
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            statusMessage = L10n.tr("Không tạo được thư mục gắn VPS: \(error.localizedDescription)", "Could not create VPS mount folder: {0}", values: ["\(error.localizedDescription)"])
            return nil
        }

        let skippedDirs: Set<String> = [
            ".theos", ".git", "node_modules", ".build", "build", "DerivedData",
            "Packages", "packages", "obj", ".cache", "__pycache__", "venv", ".venv", "dist", "target"
        ]
        let skippedExts: Set<String> = [
            "o", "dylib", "deb", "ipa", "a", "so", "tbd", "bdic", "zip",
            "tar", "gz", "xz", "png", "jpg", "jpeg", "gif", "webp", "pdf",
            "sqlite", "db", "bin", "exe", "pyc", "class", "jar"
        ]
        let maxFiles = 450
        let maxDepth = 7
        let maxBytesPerFile: UInt64 = 768 * 1024

        var downloadedCount = 0
        var stagedFileBindings: [(relativePath: String, remotePath: String)] = []
        var queue: [(remoteDir: String, localDir: URL, relPrefix: String, depth: Int)] = [(canonicalRemote, stagingDir, "", 0)]
        var qIndex = 0

        while qIndex < queue.count && downloadedCount < maxFiles {
            guard stillCurrent() else { return nil }
            let item = queue[qIndex]
            qIndex += 1
            guard let packets = try? await sftp.listDirectory(atPath: item.remoteDir) else { continue }
            guard stillCurrent() else { return nil }

            for packet in packets {
                for comp in packet.components {
                    let fname = comp.filename
                    guard fname != "." && fname != ".." && !fname.contains("/") && !fname.contains("\\") else { continue }

                    let isDir: Bool
                    let isRegularFile: Bool
                    if let perms = comp.attributes.permissions, (perms & 0o170000) != 0 {
                        let modeType = perms & 0o170000
                        isDir = (modeType == 0o040000)
                        isRegularFile = (modeType == 0o100000)
                    } else {
                        isDir = comp.longname.hasPrefix("d")
                        isRegularFile = comp.longname.hasPrefix("-")
                    }
                    guard isDir || isRegularFile else { continue }

                    let childRemote = item.remoteDir == "/" ? "/\(fname)" : "\(item.remoteDir)/\(fname)"
                    let childLocal = item.localDir.appendingPathComponent(fname, isDirectory: isDir)
                    let childRel = item.relPrefix.isEmpty ? fname : "\(item.relPrefix)/\(fname)"

                    if isDir {
                        guard !skippedDirs.contains(fname), item.depth < maxDepth else { continue }
                        try? fm.createDirectory(at: childLocal, withIntermediateDirectories: true)
                        queue.append((childRemote, childLocal, childRel, item.depth + 1))
                    } else {
                        guard downloadedCount < maxFiles else { break }
                        let ext = (fname as NSString).pathExtension.lowercased()
                        guard !skippedExts.contains(ext) else { continue }
                        if let fileSize = comp.attributes.size, fileSize > maxBytesPerFile { continue }

                        let fileData = try? await sftp.withFile(filePath: childRemote, flags: .read) { file in
                            try await Self.readBoundedSFTPFile(file, maxBytes: Int(maxBytesPerFile))
                        }
                        guard stillCurrent() else { return nil }
                        if let data = fileData {
                            guard UInt64(data.count) <= maxBytesPerFile else { continue }
                            if data.prefix(2048).contains(0) { continue }
                            do {
                                try fm.createDirectory(at: childLocal.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try data.write(to: childLocal, options: .atomic)
                                stagedFileBindings.append((relativePath: childRel, remotePath: childRemote))
                                downloadedCount += 1
                            } catch {
                                continue
                            }
                        }
                    }
                }
            }
        }

        guard stillCurrent(), await workspace.saveAllTabsAsync(), stillCurrent() else { return nil }
        guard !fm.fileExists(atPath: localMountRoot.path) else {
            statusMessage = L10n.tr("Cache local đã tồn tại trước khi hoàn tất tải. Hủy gắn để tránh ghi đè.", "A local cache appeared during download. Mount cancelled to avoid overwriting files.")
            return nil
        }
        do {
            try fm.moveItem(at: stagingDir, to: localMountRoot)
            didCommitStaging = true
        } catch {
            statusMessage = L10n.tr("Không thể hoàn tất gắn thư mục VPS: \(error.localizedDescription)", "Unable to mount VPS folder: {0}", values: ["\(error.localizedDescription)"])
            return nil
        }

        let mountPrefix = WorkspaceManager.canonicalPath(localMountRoot) + "/"
        for key in Array(remoteFileBindings.keys) {
            if WorkspaceManager.canonicalPath(key).hasPrefix(mountPrefix) {
                remoteFileBindings.removeValue(forKey: key)
            }
        }
        for binding in stagedFileBindings {
            let finalLocalURL = localMountRoot.appendingPathComponent(binding.relativePath).standardizedFileURL
            remoteFileBindings[finalLocalURL] = binding.remotePath
        }

        let localCanon = Self.normalizedCanonDir(WorkspaceManager.canonicalPath(localMountRoot))
        directoryBindings.removeAll { $0.localCanonicalPath == localCanon }
        directoryBindings.append(RemoteDirectoryBindingRecord(
            localCanonicalPath: localCanon,
            remotePath: canonicalRemote,
            profileID: profile.id
        ))
        persistDirectoryBindings()

        currentRemoteDirectory = canonicalRemote
        await refreshRemoteDirectory(at: canonicalRemote)
        guard stillCurrent() else { return nil }
        workspace.switchWorkspaceFolder(to: localMountRoot)
        refreshActiveMountedStatus(for: localMountRoot)
        if ptyStdinWriter != nil {
            sendPTYCommand("cd \(Self.shellQuote(canonicalRemote))")
        }
        statusMessage = L10n.tr("Đã mở dự án VPS: \(canonicalRemote) (\(downloadedCount) file nguồn, 0 upload khi make)", "Opened VPS project {0} with {1} source files. No uploads during make.", values: ["\(canonicalRemote)", "\(downloadedCount)"])
        return localMountRoot
    }

    private nonisolated static func isSafeSingleRemoteComponent(_ name: String) -> Bool {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains("\0") else {
            return false
        }
        return true
    }

    public func createRemoteFile(named name: String) async -> URL? {
        guard let sftp = sftpClient else { return nil }
        let gen = connectGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSafeSingleRemoteComponent(trimmed) else {
            statusMessage = L10n.tr("Tên file SFTP không hợp lệ (chỉ cho phép tên đơn, không chứa '/', '\\', hoặc '..').", "Invalid SFTP file name. Use a single name without slashes or double dots.")
            return nil
        }
        let remotePath = currentRemoteDirectory == "/" ? "/\(trimmed)" : "\(currentRemoteDirectory)/\(trimmed)"
        let template = CodeLanguage.detect(from: URL(fileURLWithPath: trimmed)).starterTemplate
        do {
            var buf = ByteBufferAllocator().buffer(capacity: template.utf8.count)
            buf.writeString(template)
            let finalBuf = buf
            try await sftp.withFile(filePath: remotePath, flags: [.write, .create, .truncate]) { file in
                try await file.write(finalBuf)
            }
            guard self.connectGeneration == gen else { return nil }
            await refreshRemoteDirectory()
            guard self.connectGeneration == gen else { return nil }
            return await downloadRemoteFileToLocalCache(remotePath: remotePath)
        } catch {
            if self.connectGeneration == gen {
                statusMessage = L10n.tr("Lỗi tạo file SFTP: \(error.localizedDescription)", "SFTP file creation failed: {0}", values: ["\(error.localizedDescription)"])
            }
            return nil
        }
    }

    public func createRemoteFolder(named name: String) async {
        guard let sftp = sftpClient else { return }
        let gen = connectGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSafeSingleRemoteComponent(trimmed) else {
            statusMessage = L10n.tr("Tên thư mục SFTP không hợp lệ (chỉ cho phép tên đơn, không chứa '/', '\\', hoặc '..').", "Invalid SFTP directory name. Use a single name without slashes or double dots.")
            return
        }
        let remotePath = currentRemoteDirectory == "/" ? "/\(trimmed)" : "\(currentRemoteDirectory)/\(trimmed)"
        do {
            try await sftp.createDirectory(atPath: remotePath)
            guard self.connectGeneration == gen else { return }
            await refreshRemoteDirectory()
        } catch {
            if self.connectGeneration == gen {
                statusMessage = L10n.tr("Lỗi tạo thư mục SFTP: \(error.localizedDescription)", "SFTP directory creation failed: {0}", values: ["\(error.localizedDescription)"])
            }
        }
    }

    public func deleteRemoteItem(_ item: SFTPRemoteItem) async {
        guard let sftp = sftpClient else { return }
        let gen = connectGeneration
        do {
            if item.isDirectory {
                try await sftp.rmdir(at: item.fullPath)
            } else {
                try await sftp.remove(at: item.fullPath)
            }
            guard self.connectGeneration == gen else { return }
            await refreshRemoteDirectory()
        } catch {
            if self.connectGeneration == gen {
                statusMessage = L10n.tr("Lỗi xóa trên VPS: \(error.localizedDescription)", "Deletion on VPS failed: {0}", values: ["\(error.localizedDescription)"])
            }
        }
    }

    public func uploadDataViaSFTP(data: Data, remotePath: String) async throws {
        guard let sftp = sftpClient else {
            throw NSError(domain: "SSHWorkspaceService", code: 503, userInfo: [NSLocalizedDescriptionKey: "Chưa kết nối SFTP tới VPS."])
        }
        var buf = ByteBufferAllocator().buffer(capacity: data.count)
        buf.writeBytes(data)
        let finalBuf = buf
        try await sftp.withFile(filePath: remotePath, flags: [.write, .create, .truncate]) { file in
            try await file.write(finalBuf)
        }
    }

    public func downloadDataViaSFTP(remotePath: String, maxBytes: Int = 128 * 1024 * 1024) async throws -> Data {
        guard let sftp = sftpClient else {
            throw NSError(domain: "SSHWorkspaceService", code: 503, userInfo: [NSLocalizedDescriptionKey: "Chưa kết nối SFTP tới VPS."])
        }
        return try await sftp.withFile(filePath: remotePath, flags: .read) { file in
            try await Self.readBoundedSFTPFile(file, maxBytes: maxBytes)
        }
    }
}
