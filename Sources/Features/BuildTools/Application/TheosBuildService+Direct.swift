import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

extension TheosBuildService {
    // MARK: - Mode 2A: Direct Linux VPS Terminal (Live Make / Zero Re-Zip)
    func buildViaDirectVPSTerminal(
        workspaceRoot: URL,
        sshService: SSHWorkspaceService,
        runner: CodeRunnerService,
        workspace: WorkspaceManager?,
        onWorkspaceChanged: @escaping () -> Void
    ) async {
        guard sshService.isConnected else {
            appendLog("[3012] Chưa kết nối SSH VPS. Hãy bấm 'Gắn VPS SSH' để đăng nhập VPS Linux.\n", runner: runner)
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

        let initialEpoch = sshService.connectionEpoch
        guard sshService.isConnected else {
            appendLog("[3012] Kết nối SSH VPS đã ngắt trước khi chạy make.\n", runner: runner)
            buildStatusText = "Chưa kết nối SSH VPS"
            return
        }

        directMakeGeneration &+= 1
        let makeGen = directMakeGeneration
        let gate = DirectMakeCompletionGate()
        _ = gate.recordPTYState(isReady: sshService.isPTYReady)
        activeDirectMakeSSHService = sshService
        lifecycleBox.setDirectMakeGate(gate)

        defer {
            if directMakeGeneration == makeGen {
                sshService.onPTYMakeCompleted = nil
                if activeDirectMakeSSHService === sshService {
                    activeDirectMakeSSHService = nil
                }
                lifecycleBox.clearDirectMakeGateIfMatching(gate)
            }
        }

        sshService.onPTYMakeCompleted = { [weak self] exitCode in
            Task { @MainActor [weak self] in
                guard let self, self.directMakeGeneration == makeGen else { return }
                gate.finish(exitCode: exitCode)
            }
        }

        let disconnectObserver = sshService.objectWillChange.sink { [weak sshService] _ in
            Task { @MainActor [weak sshService] in
                guard let sshService else {
                    gate.finish(exitCode: nil)
                    return
                }
                let ptyDropped = gate.recordPTYState(isReady: sshService.isPTYReady)
                if !sshService.isConnected || sshService.connectionEpoch != initialEpoch || ptyDropped {
                    gate.finish(exitCode: nil)
                }
            }
        }
        defer { disconnectObserver.cancel() }

        onOpenTerminalForLiveMake?()

        let schemeEnv = packageScheme == .rootful ? "" : " THEOS_PACKAGE_SCHEME=\(packageScheme.rawValue)"
        let quotedDir = SSHWorkspaceService.shellQuote(remoteDir)
        let cmd = "cd \(quotedDir) && { if [ -z \"$THEOS\" ]; then for _t in \"$HOME/theos\" /opt/theos /var/theos /usr/local/theos; do [ -d \"$_t/makefiles\" ] && export THEOS=\"$_t\" && break; done; fi; true; } && { if [ ! -f Makefile ] && [ ! -f GNUmakefile ]; then _mf=$(find . -maxdepth 4 -type f \\( -iname Makefile -o -iname GNUmakefile \\) ! -path './.theos/*' | head -n 1); [ -n \"$_mf\" ] && cd \"$(dirname \"$_mf\")\"; fi; } && make -j2 package FINALPACKAGE=1\(schemeEnv); __rc=$?; printf '\\n[3012-MAKE-EXIT:%d]\\n' $__rc"

        appendLog("[3012] Đã mở Terminal VPS và chạy make trực tiếp tại \(remoteDir)\n", runner: runner)
        buildStatusText = "Đang chạy make trực tiếp trên Terminal VPS..."
        sshService.sendPTYCommand(cmd)
        if !sshService.isConnected || sshService.connectionEpoch != initialEpoch {
            gate.finish(exitCode: nil)
        }

        let timeoutTask = Task {
            do {
                try await Task.sleep(nanoseconds: 900 * 1_000_000_000)
            } catch {
                return
            }
            gate.finish(exitCode: nil)
        }
        defer { timeoutTask.cancel() }

        let completedExitCode: Int? = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
                gate.install(continuation)
            }
        } onCancel: {
            gate.finish(exitCode: nil)
        }

        guard !Task.isCancelled, directMakeGeneration == makeGen else { return }
        guard let exitCode = completedExitCode else {
            if !sshService.isConnected || sshService.connectionEpoch != initialEpoch || !sshService.isPTYReady {
                buildStatusText = "Mất kết nối SSH VPS khi đang make"
                appendLog("\n[3012] Kết nối SSH VPS đã ngắt trong khi đang chạy make.\n", runner: runner)
            } else {
                buildStatusText = "Quá thời gian chờ make trên VPS"
                appendLog("\n[3012] Quá thời gian chờ make trên Terminal VPS (900s).\n", runner: runner)
            }
            return
        }

        if exitCode == 0 {
            await pullCompiledArtifactsFromVPS(
                remoteProjectDir: remoteDir,
                localWorkspaceRoot: workspaceRoot,
                sshService: sshService,
                runner: runner,
                onWorkspaceChanged: onWorkspaceChanged
            )
        } else {
            buildStatusText = "make trên VPS báo lỗi (exit \(exitCode))"
            appendLog("\n[3012] make trên Terminal VPS thoát với mã lỗi \(exitCode).\n", runner: runner)
        }
    }
}
