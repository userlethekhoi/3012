import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

extension TheosBuildService {
    // MARK: - Mode 2B: Private SSH VPS Build (Incremental Delta Sync + Persistent Workspace)
    func buildViaPrivateSSHVPS(
        workspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        workspace: WorkspaceManager?,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard sshService.isConnected else {
            appendLog("[3012] Chưa kết nối SSH VPS. Hãy mở tab Remote SSH bên trái hoặc bấm 'Gắn VPS SSH' để đăng nhập VPS trước.\n", runner: runner)
            buildStatusText = "Chưa kết nối SSH VPS"
            return
        }
        guard isTheosWorkspace(workspaceRoot) else {
            appendLog("[3012] Chưa tìm thấy Makefile / control trong dự án hiện tại.\n", runner: runner)
            buildStatusText = "Thiếu Makefile Theos"
            return
        }

        guard let prepared = await prepareRemoteProjectOnVPS(
            workspaceRoot: workspaceRoot,
            sshService: sshService,
            runner: runner,
            workspace: workspace
        ) else {
            return
        }
        guard !Task.isCancelled else { return }

        let remoteDir = prepared.remoteDir
        lastRemoteBuildDir = remoteDir
        let schemeArg = packageScheme == .rootful ? "" : "THEOS_PACKAGE_SCHEME=\(packageScheme.rawValue)"
        let quotedDir = SSHWorkspaceService.shellQuote(remoteDir)

        buildStatusText = "Đang biên dịch Theos trên VPS (giữ cache .theos)..."
        let buildScript = """
        if [ -z "$THEOS" ]; then
          for _t in "$HOME/theos" "/opt/theos" "/var/theos" "/usr/local/theos"; do
            [ -d "$_t/makefiles" ] && export THEOS="$_t" && break
          done
        fi
        cd \(quotedDir) || exit 1
        if [ ! -f Makefile ] && [ ! -f GNUmakefile ]; then
          _mf=$(find . -maxdepth 4 -type f \\( -iname Makefile -o -iname GNUmakefile \\) ! -path './.theos/*' | head -n 1)
          if [ -n "$_mf" ]; then cd "$(dirname "$_mf")" || exit 1; fi
        fi
        rm -rf packages || exit 1
        find . -maxdepth 8 -path '*/.theos/obj/*' -type f -name '*.dylib' -delete 2>/dev/null || true
        make -j2 package FINALPACKAGE=1 \(schemeArg) 2>&1
        """
        let vpsOutput = await sshService.executeCommandOnVPS(buildScript)
        guard !Task.isCancelled else { return }
        appendLog(vpsOutput + "\n", runner: runner)

        if vpsOutput.hasPrefix("[SSH Error]")
            || vpsOutput.hasPrefix("Chưa kết nối SSH")
            || vpsOutput.contains("[Process exited with code") {
            buildStatusText = "Build trên VPS thất bại (kiểm tra log make)"
            return
        }

        await pullCompiledArtifactsFromVPS(
            remoteProjectDir: remoteDir,
            localWorkspaceRoot: workspaceRoot,
            sshService: sshService,
            runner: runner,
            onWorkspaceChanged: onWorkspaceChanged
        )
    }

    func prepareRemoteProjectOnVPS(
        workspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        workspace: WorkspaceManager?
    ) async -> (remoteDir: String, mountedLive: Bool)? {
        guard !Task.isCancelled else { return nil }
        let dirtyBeforeSave: [(URL, String)] = workspace?.openTabs
            .filter(\.isDirty)
            .map { ($0.fileURL, $0.content) } ?? []
        guard workspace?.saveAllTabs() != false else {
            buildStatusText = L10n.tr("Chưa lưu được mã nguồn", "Source files were not saved")
            return nil
        }
        onBeforeRemoteMake?()

        if let mountedRemote = sshService.remoteDirectoryBound(to: workspaceRoot) {
            buildStatusText = "Đang đồng bộ SFTP tab vừa lưu..."
            await sshService.flushPendingSFTPWrites(extraDirtyFiles: dirtyBeforeSave)
            guard !Task.isCancelled else { return nil }
            lastRemoteBuildDir = mountedRemote
            appendLog("[3012] Dự án đang mở trực tiếp từ VPS (\(mountedRemote)) — không cần gửi file zip.\n", runner: runner)
            return (mountedRemote, true)
        }

        buildStatusText = "Đang kiểm tra file thay đổi (SHA-256 delta)..."
        let slug = Self.sanitizeRemoteSlug(workspaceRoot.lastPathComponent)
        let homeOut = await sshService.executeCommandOnVPS("printf '%s' \"$HOME\"").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Task.isCancelled else { return nil }
        let homeBase = (homeOut.isEmpty || homeOut.contains("[SSH Error]") || !homeOut.hasPrefix("/")) ? "/tmp" : homeOut
        let remoteProjDir = "\(homeBase)/3012-Workspaces/\(slug)"
        let quotedProjDir = SSHWorkspaceService.shellQuote(remoteProjDir)

        let mkdirOut = await sshService.executeCommandOnVPS("mkdir -p \(quotedProjDir)")
        guard !Task.isCancelled else { return nil }
        if mkdirOut.contains("[Process exited with code") || mkdirOut.hasPrefix("[SSH Error]") {
            appendLog(mkdirOut + "\n", runner: runner)
            buildStatusText = "Không tạo được workspace trên VPS"
            return nil
        }

        let localFiles = await Task.detached(priority: .userInitiated) {
            Self.collectCleanLocalFiles(in: workspaceRoot)
        }.value
        guard !Task.isCancelled else { return nil }

        let hashCmd = "cd \(quotedProjDir) && find . -type f ! -path './.theos/*' ! -path './packages/*' ! -path './.git/*' -exec sha256sum {} + 2>/dev/null || true"
        let hashOut = await sshService.executeCommandOnVPS(hashCmd)
        guard !Task.isCancelled else { return nil }
        var remoteHashes: [String: String] = [:]
        for line in hashOut.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count > 66 else { continue }
            let hex = String(trimmed.prefix(64)).lowercased()
            guard hex.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else { continue }
            var pathPart = String(trimmed.dropFirst(64)).trimmingCharacters(in: .whitespaces)
            if pathPart.hasPrefix("*") { pathPart.removeFirst() }
            if pathPart.hasPrefix("./") { pathPart.removeFirst(2) }
            guard !pathPart.isEmpty else { continue }
            remoteHashes[pathPart] = hex
        }

        let changedFiles = localFiles.filter { remoteHashes[$0.relPath] != $0.sha256Hex }
        let localRelSet = Set(localFiles.map(\.relPath))
        let staleRemoteFiles = Set(remoteHashes.keys).subtracting(localRelSet).sorted()

        if !staleRemoteFiles.isEmpty {
            var idx = 0
            while idx < staleRemoteFiles.count {
                guard !Task.isCancelled else { return nil }
                let slice = staleRemoteFiles[idx..<min(idx + 40, staleRemoteFiles.count)]
                let joinedArgs = slice.map { SSHWorkspaceService.shellQuote("./\($0)") }.joined(separator: " ")
                _ = await sshService.executeCommandOnVPS("cd \(quotedProjDir) && rm -f \(joinedArgs)")
                idx += 40
            }
        }

        if changedFiles.isEmpty {
            appendLog("[3012] 0 file thay đổi (delta sync 0 KB) — giữ nguyên cache tại \(remoteProjDir)\n", runner: runner)
        } else {
            let neededDirs = Array(Set(changedFiles.compactMap { file -> String? in
                let parent = (file.relPath as NSString).deletingLastPathComponent
                return (parent.isEmpty || parent == ".") ? nil : "./\(parent)"
            })).sorted()

            if !neededDirs.isEmpty {
                var dIdx = 0
                while dIdx < neededDirs.count {
                    guard !Task.isCancelled else { return nil }
                    let slice = neededDirs[dIdx..<min(dIdx + 40, neededDirs.count)]
                    let joinedDirs = slice.map { SSHWorkspaceService.shellQuote($0) }.joined(separator: " ")
                    _ = await sshService.executeCommandOnVPS("cd \(quotedProjDir) && mkdir -p \(joinedDirs)")
                    dIdx += 40
                }
            }

            let totalBytes = changedFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
            let kb = max(1, Int(totalBytes / 1024))
            appendLog("[3012] Đồng bộ delta \(changedFiles.count)/\(localFiles.count) file thay đổi (\(kb) KB) -> \(remoteProjDir)...\n", runner: runner)
            buildStatusText = "Đang đồng bộ \(changedFiles.count) file thay đổi..."

            for file in changedFiles {
                guard !Task.isCancelled else { return nil }
                do {
                    let fileData = try Self.readBoundedRegularFileDataThrowing(at: file.fileURL, maxBytes: 64 * 1024 * 1024)
                    try await sshService.uploadDataViaSFTP(data: fileData, remotePath: "\(remoteProjDir)/\(file.relPath)")
                } catch {
                    if Task.isCancelled { return nil }
                    appendLog("[3012] Lỗi upload SFTP (\(file.relPath)): \(error.localizedDescription)\n", runner: runner)
                    buildStatusText = "Lỗi đồng bộ SFTP"
                    return nil
                }
            }
        }

        guard !Task.isCancelled else { return nil }
        lastRemoteBuildDir = remoteProjDir
        return (remoteProjDir, false)
    }

    public func pullCompiledArtifactsFromVPS(
        remoteProjectDir: String? = nil,
        localWorkspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard !Task.isCancelled else { return }
        guard sshService.isConnected else {
            buildStatusText = "Chưa kết nối SSH VPS"
            return
        }
        guard let searchDir = remoteProjectDir ?? lastRemoteBuildDir ?? sshService.remoteDirectoryBound(to: localWorkspaceRoot),
              !searchDir.isEmpty else {
            appendLog("[3012] Chưa xác định thư mục build trên VPS. Hãy chạy make trước hoặc gắn thư mục VPS.\n", runner: runner)
            buildStatusText = "Chưa có thư mục build trên VPS"
            return
        }

        let quotedDir = SSHWorkspaceService.shellQuote(searchDir)
        let findCmd = """
        cd \(quotedDir) && {
          find . -maxdepth 5 -type f -name '*.deb' -path '*/packages/*' -print 2>/dev/null;
          _merged=$(find . -maxdepth 6 -type f -name '*.dylib' \\( -path '*/.theos/obj/*.dylib' -o -path '*/.theos/obj/rootless/*.dylib' -o -path '*/.theos/obj/roothide/*.dylib' \\) ! -path '*/arm64/*' ! -path '*/arm64e/*' ! -path '*/armv7/*' ! -path '*/armv7s/*' ! -path '*/debug/*' -print 2>/dev/null);
          if [ -n "$_merged" ]; then
            printf '%s\\n' "$_merged";
          else
            find . -maxdepth 7 -type f -name '*.dylib' -path '*/.theos/obj/*' -print 2>/dev/null;
          fi;
        }
        """
        let listOut = await sshService.executeCommandOnVPS(findCmd)
        guard !Task.isCancelled else { return }
        let baseRemote = searchDir.hasSuffix("/") ? String(searchDir.dropLast()) : searchDir
        var seenNames: Set<String> = []
        let remoteArtifacts: [String] = listOut
            .components(separatedBy: .newlines)
            .compactMap { rawLine -> String? in
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      !trimmed.hasPrefix("[SSH Error]"),
                      !trimmed.hasPrefix("[Process exited"),
                      trimmed.hasSuffix(".deb") || trimmed.hasSuffix(".dylib") else {
                    return nil
                }
                let fullPath: String
                if trimmed.hasPrefix("/") {
                    fullPath = trimmed
                } else {
                    let cleanRel = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
                    fullPath = "\(baseRemote)/\(cleanRel)"
                }
                let fileName = (fullPath as NSString).lastPathComponent
                guard !fileName.isEmpty, fileName != ".", fileName != ".." else { return nil }
                guard seenNames.insert(fileName.lowercased()).inserted else { return nil }
                return fullPath
            }

        guard !remoteArtifacts.isEmpty else {
            buildStatusText = "Chưa thấy .deb/.dylib trong \(searchDir)"
            appendLog("[3012] Không tìm thấy file .deb/.dylib trong \(searchDir) (hãy kiểm tra lại output của make).\n", runner: runner)
            return
        }

        var fetched: [String] = []
        for path in remoteArtifacts {
            if Task.isCancelled { return }
            let fileName = (path as NSString).lastPathComponent
            guard Self.isSafeSingleArtifactFileName(fileName) else { continue }
            if let decoded = try? await sshService.downloadDataViaSFTP(remotePath: path) {
                if Task.isCancelled { return }
                guard let outURL = Self.prepareSafeWorkspaceWriteTarget(
                    workspaceRoot: localWorkspaceRoot,
                    relativeDirectories: ["packages"],
                    fileName: fileName
                ) else {
                    appendLog("[3012] Từ chối ghi \(fileName): đường dẫn packages/ chứa symlink hoặc thoát khỏi workspace.\n", runner: runner)
                    continue
                }
                do {
                    try decoded.write(to: outURL, options: .atomic)
                    fetched.append(fileName)
                } catch {
                    appendLog("[3012] Không ghi được \(fileName): \(error.localizedDescription)\n", runner: runner)
                }
            }
        }

        guard !Task.isCancelled else { return }
        refreshLocalPackages(in: localWorkspaceRoot)
        if fetched.isEmpty {
            buildStatusText = "Không tải được .deb/.dylib từ VPS"
        } else {
            let summary = fetched.joined(separator: ", ")
            appendLog("[3012] Đã tải từ VPS về packages/: \(summary)\n", runner: runner)
            buildStatusText = "Thành công (VPS): \(summary)"
            onWorkspaceChanged()
        }
    }
}
