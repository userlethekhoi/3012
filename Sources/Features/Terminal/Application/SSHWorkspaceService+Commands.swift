import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

extension SSHWorkspaceService {
    // MARK: - Remote Command & Zero-Config VPS Code Runner
    public var connectionEpoch: UInt64 { connectGeneration }

    public func executeAgentCommand(_ command: String, timeoutSeconds: Int = 120) async throws -> (exitCode: Int, output: String) {
        guard let client = sshClient else { throw ProjectAgentFailure.recovery("SSH is disconnected") }
        let generation = connectGeneration
        let marker = "__3012_SSH_" + UUID().uuidString + ":"
        let wrapped = "(\n\(command)\n)\n_3012_status=$?\nprintf '\\n\(marker)%s\\n' \"$_3012_status\""
        let buffer = try await executeSSHExecWithTimeout(
            client: client,
            wrappedScript: wrapped,
            maxResponseSize: 256 * 1024,
            timeoutSeconds: timeoutSeconds
        )
        guard generation == connectGeneration else { throw ProjectAgentFailure.recovery("SSH connection changed") }
        let (code, output) = try AgentTestScript.parse(String(buffer: buffer), marker: marker)
        return (code, output)
    }

    private enum SSHCommandExecutionError: LocalizedError {
        case timedOut(seconds: Int)
        case responseTooLarge(maxBytes: Int)

        var errorDescription: String? {
            switch self {
            case .timedOut(let seconds):
                return L10n.tr(
                    "Lệnh SSH vượt quá thời gian chờ (\(seconds)s).",
                    "SSH command timed out after {0}s.", values: ["\(seconds)"])
            case .responseTooLarge(let maxBytes):
                return L10n.tr(
                    "Kết quả lệnh SSH vượt giới hạn \(maxBytes / (1024 * 1024)) MiB.",
                    "SSH command output exceeded {0} MiB limit.", values: ["\(maxBytes / (1024 * 1024))"])
            }
        }
    }

    private func executeSSHExecWithTimeout(
        client: SSHClient,
        wrappedScript: String,
        stdinData: Data? = nil,
        maxResponseSize: Int = 4 * 1024 * 1024,
        timeoutSeconds: Int
    ) async throws -> ByteBuffer {
        let clampedTimeout = max(1, timeoutSeconds)
        var data = ByteBuffer()
        try await client.withExec("sh -c " + Self.shellQuote(wrappedScript)) { input, outbound in
            let stdinWriteTask: Task<Void, Never>?
            if let stdinData, !stdinData.isEmpty {
                stdinWriteTask = Task {
                    let chunkSize = 16 * 1024
                    let baseIndex = stdinData.startIndex
                    var offset = 0
                    while offset < stdinData.count && !Task.isCancelled {
                        let end = min(offset + chunkSize, stdinData.count)
                        var chunkBuf = ByteBufferAllocator().buffer(capacity: end - offset)
                        chunkBuf.writeBytes(stdinData[(baseIndex + offset)..<(baseIndex + end)])
                        do {
                            try await outbound.write(chunkBuf)
                        } catch {
                            break
                        }
                        offset = end
                    }
                }
            } else {
                stdinWriteTask = nil
            }
            defer { stdinWriteTask?.cancel() }
            data = try await withThrowingTaskGroup(of: ByteBuffer.self) { group in
                group.addTask {
                    var buffer = ByteBuffer()
                    for try await part in input {
                        try Task.checkCancellation()
                        switch part {
                        case .stdout(let bytes), .stderr(let bytes):
                            guard buffer.readableBytes + bytes.readableBytes <= maxResponseSize else {
                                throw SSHCommandExecutionError.responseTooLarge(maxBytes: maxResponseSize)
                            }
                            buffer.writeImmutableBuffer(bytes)
                        }
                    }
                    try Task.checkCancellation()
                    return buffer
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(clampedTimeout) * 1_000_000_000)
                    throw SSHCommandExecutionError.timedOut(seconds: clampedTimeout)
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw CancellationError() }
                return result
            }
        }
        return data
    }

    public func executeCommandOnVPSWithStdin(
        _ command: String,
        stdinData: Data,
        in directory: String? = nil,
        timeoutSeconds: TimeInterval = 30
    ) async -> (output: String, exitCode: Int) {
        guard let client = sshClient else {
            return ("Chưa kết nối SSH tới VPS.", 1)
        }
        let bodyCommand: String
        if let directory, !directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bodyCommand = "cd \(Self.shellQuote(directory)) && (\n\(command)\n)"
        } else {
            bodyCommand = command
        }
        let marker = "__3012_EXIT_\(UUID().uuidString.replacingOccurrences(of: "-", with: "")):"
        let wrapped = "(\n\(bodyCommand)\n); printf '\\n\(marker)%d__' $?"
        let safeTimeout = timeoutSeconds.isFinite ? min(max(timeoutSeconds, 1.0), 3600.0) : 30.0
        let clampedSeconds = max(1, Int(ceil(safeTimeout)))
        do {
            let buffer = try await executeSSHExecWithTimeout(
                client: client,
                wrappedScript: wrapped,
                stdinData: stdinData,
                maxResponseSize: 4 * 1024 * 1024,
                timeoutSeconds: clampedSeconds
            )
            let raw = String(buffer: buffer)
            guard let markerRange = raw.range(of: marker, options: .backwards) else {
                return (raw, -1)
            }
            let body = String(raw[..<markerRange.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            let afterMarker = raw[markerRange.upperBound...]
            let codeStr = afterMarker.prefix { $0.isNumber || $0 == "-" }
            let exitCode = Int(codeStr) ?? -1
            return (body, exitCode)
        } catch let failed as SSHClient.CommandFailed {
            return ("[Process exited with code \(failed.exitCode)]", Int(failed.exitCode))
        } catch let execErr as SSHCommandExecutionError {
            switch execErr {
            case .timedOut:
                return ("[SSH Error] \(execErr.localizedDescription)", 124)
            case .responseTooLarge:
                return ("[SSH Error] \(execErr.localizedDescription)", 1)
            }
        } catch {
            return ("[SSH Error] \(error.localizedDescription)", 1)
        }
    }

    public func executeCommandOnVPS(_ command: String, timeoutSeconds: Int = 120) async -> String {
        guard let client = sshClient else {
            return "[SSH Error] " + L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.")
        }
        let marker = "__3012_EXIT_\(UUID().uuidString.replacingOccurrences(of: "-", with: "")):"
        let wrapped = "(\n\(command)\n); printf '\\n\(marker)%d__' $?"
        do {
            let buffer = try await executeSSHExecWithTimeout(
                client: client,
                wrappedScript: wrapped,
                maxResponseSize: 4 * 1024 * 1024,
                timeoutSeconds: timeoutSeconds
            )
            let raw = String(buffer: buffer)
            guard let markerRange = raw.range(of: marker, options: .backwards) else {
                return raw
            }
            let body = String(raw[..<markerRange.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            let afterMarker = raw[markerRange.upperBound...]
            let codeStr = afterMarker.prefix { $0.isNumber || $0 == "-" }
            let exitCode = Int(codeStr) ?? -1
            if exitCode == 0 {
                return body
            }
            if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "[Process exited with code \(exitCode)]"
            }
            return "\(body)\n[Process exited with code \(exitCode)]"
        } catch let failed as SSHClient.CommandFailed {
            return "[Process exited with code \(failed.exitCode)]"
        } catch {
            return "[SSH Error] \(error.localizedDescription)"
        }
    }

    public func executeCommandStdoutOnZeroExit(_ command: String) async -> String? {
        guard let client = sshClient else { return nil }
        do {
            let buffer = try await client.executeCommand(command, maxResponseSize: 4 * 1024 * 1024, mergeStreams: false, inShell: true)
            return String(buffer: buffer)
        } catch {
            return nil
        }
    }

    public nonisolated static func shellQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated static func sanitizeSlug(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : Character("-") }
        let collapsed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return collapsed.isEmpty ? "project" : String(collapsed.prefix(48))
    }

    nonisolated static func normalizedCanonDir(_ raw: String) -> String {
        var s = raw
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    private func shellSingleQuote(_ raw: String) -> String {
        Self.shellQuote(raw)
    }

    /// Runs `git` on the connected SSH VPS with an ephemeral 0700 `GIT_ASKPASS` script fed via stdin and deleted cleanly via `trap`.
    /// Resolve credentials only when dispatching, outside the terminal UI.
    func runTerminalGit(_ arguments: [String]) async -> (exitCode: Int, output: String) {
        await executeGitCommandOnVPS(
            arguments, in: currentRemoteDirectory,
            githubToken: GitHubAccountService.shared.activeToken
        )
    }

    public func executeGitCommandOnVPS(_ gitArgs: [String], in remoteDir: String, githubToken: String? = nil, timeoutSeconds: Int = 120) async -> (exitCode: Int, output: String) {
        guard let client = sshClient else {
            return (1, "Chưa kết nối SSH tới VPS.")
        }
        let dirEsc = shellSingleQuote(remoteDir)
        let argsJoined = gitArgs.map { shellSingleQuote($0) }.joined(separator: " ")
        let cleanToken = (githubToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if !cleanToken.isEmpty {
            let safeTokenLine = cleanToken
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            let script = """
            IFS= read -r _3012_GH_TOK || _3012_GH_TOK=""
            ASKPASS=""
            trap 'rm -f "$ASKPASS"' EXIT INT TERM HUP
            ASKPASS=$(mktemp /tmp/.3012_askpass_XXXXXX) && chmod 700 "$ASKPASS" && cat << 'EOF_3012_ASKPASS' > "$ASKPASS"
            #!/bin/sh
            case "$1" in
            *Username*|*username*) printf '%s\\n' "x-access-token" ;;
            *) printf '%s\\n' "$_3012_GH_TOK" ;;
            esac
            EOF_3012_ASKPASS
            rc=$?
            if [ "$rc" -eq 0 ]; then
                (cd \(dirEsc) && _3012_GH_TOK="$_3012_GH_TOK" GIT_ASKPASS="$ASKPASS" GIT_TERMINAL_PROMPT=0 git -c credential.helper= \(argsJoined) </dev/null)
                rc=$?
            fi
            unset _3012_GH_TOK
            rm -f "$ASKPASS"
            (exit "$rc")
            """
            let res = await executeCommandOnVPSWithStdin(
                script,
                stdinData: Data((safeTokenLine + "\n").utf8),
                in: nil,
                timeoutSeconds: TimeInterval(timeoutSeconds)
            )
            return (res.exitCode, res.output)
        }

        let script = "cd \(dirEsc) && GIT_TERMINAL_PROMPT=0 git \(argsJoined)"
        let marker = "__3012_EXIT_\(UUID().uuidString.replacingOccurrences(of: "-", with: "")):"
        let wrapped = "(\n\(script)\n); printf '\\n\(marker)%d__' $?"
        do {
            let buffer = try await executeSSHExecWithTimeout(
                client: client,
                wrappedScript: wrapped,
                maxResponseSize: 4 * 1024 * 1024,
                timeoutSeconds: timeoutSeconds
            )
            let raw = String(buffer: buffer)
            guard let markerRange = raw.range(of: marker, options: .backwards) else {
                return (-1, raw)
            }
            let body = String(raw[..<markerRange.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            let afterMarker = raw[markerRange.upperBound...]
            let codeStr = afterMarker.prefix { $0.isNumber || $0 == "-" }
            let exitCode = Int(codeStr) ?? -1
            return (exitCode, body)
        } catch let failed as SSHClient.CommandFailed {
            return (Int(failed.exitCode), "[Process exited with code \(failed.exitCode)]")
        } catch let execErr as SSHCommandExecutionError {
            switch execErr {
            case .timedOut:
                return (124, "[SSH Error] \(execErr.localizedDescription)")
            case .responseTooLarge:
                return (1, "[SSH Error] \(execErr.localizedDescription)")
            }
        } catch {
            return (1, "[SSH Error] \(error.localizedDescription)")
        }
    }

    /// All executable languages receive the same bounded saved project snapshot.
    /// A real exit code is returned; stderr text is not a substitute for process status.
    func executeRunCommand(_ command: String, timeoutSeconds: UInt64 = 8) async throws -> (exitCode: Int, output: String) {
        guard let client = sshClient else { throw ProjectAgentFailure.recovery("SSH is disconnected") }
        let epoch = connectionEpoch
        let marker = "__3012_CTL_" + UUID().uuidString + ":"
        let wrapped = "(\n\(command)\n)\nrc=$?; printf '\\n\(marker)%s\\n' \"$rc\""
        var data = ByteBuffer()
        // Short control commands use their own exec channel. Cancelling the stream closes
        // that channel; it never sends Ctrl-C to an unrelated interactive terminal.
        try await client.withExec("sh -c " + AgentTestScript.quote(wrapped)) { input, _ in
            data = try await withThrowingTaskGroup(of: ByteBuffer.self) { group in
                group.addTask {
                    var buffer = ByteBuffer()
                    for try await part in input {
                        try Task.checkCancellation()
                        switch part {
                        case .stdout(let bytes), .stderr(let bytes):
                            guard buffer.readableBytes + bytes.readableBytes <= 2 * 1024 * 1024 else {
                                throw ProjectAgentFailure.recovery("Run control response too large")
                            }
                            buffer.writeImmutableBuffer(bytes)
                        }
                    }
                    try Task.checkCancellation()
                    return buffer
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: min(180, timeoutSeconds) * 1_000_000_000)
                    throw ProjectAgentFailure.recovery("Run control SSH response timed out")
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw CancellationError() }
                return result
            }
        }
        guard epoch == connectionEpoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
        let (code, output) = try AgentTestScript.parse(String(buffer: data), marker: marker)
        return (code, output)
    }

    private func pythonEnvironment(_ root: URL) -> String {
        let hash = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8))
        return ".local/share/3012/venvs/" + hash.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func installTelebot(root: URL, epoch: UInt64) async throws {
        _ = try await managePython(["pyTelegramBotAPI"], root: root, epoch: epoch)
    }

    func managePython(_ packages: [String], root: URL, epoch: UInt64, remove: Bool = false) async throws -> String {
        guard epoch == connectionEpoch, isConnected else { throw URLError(.networkConnectionLost) }
        guard packages.count <= 100, packages.allSatisfy(PythonRequirements.valid) else { throw CocoaError(.fileReadCorruptFile) }
        let args = packages.map(AgentTestScript.quote).joined(separator:" ")
        let env = pythonEnvironment(root)
        let prefix = """
        set -e
        umask 077
        test -n "$HOME"
        cd "$HOME"
        envdir="$HOME/\(env)"
        """
        let command: String
        if packages.isEmpty {
            command = """
            if [ -x "$envdir/bin/python3" ]; then
              "$envdir/bin/python3" --version
              "$envdir/bin/python3" -m pip --isolated --disable-pip-version-check list --format=freeze
            else
              python3 --version
            fi
            """
        } else if remove {
            command = """
            "$envdir/bin/python3" -m pip --isolated --disable-pip-version-check uninstall -y \(args)
            """
        } else {
            command = """
            if [ ! -x "$envdir/bin/python3" ]; then python3 -m venv "$envdir"; fi
            "$envdir/bin/python3" -m pip --isolated --disable-pip-version-check install --only-binary=:all: --no-input \(args)
            "$envdir/bin/python3" -m pip --isolated check
            touch "$envdir/.3012-ready"
            """
        }
        let reply = try await executeRunCommand(prefix + "\n" + command, timeoutSeconds: 150)
        guard reply.exitCode == 0 else { throw ProjectAgentFailure.recovery("Python · venv / pip / PyPI · \(reply.exitCode)") }
        return packages.isEmpty ? String(reply.output.prefix(32000)) : "✓ " + packages.joined(separator: ", ")
    }

    public func executeProjectSnapshot(code: String, language: CodeLanguage, root: URL?, entry: String,
                                       stdin: String) async -> (output: String, exitCode: Int) {
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("3012-run-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: snapshot) }
        let epoch = connectionEpoch
        let profileID = connectedProfile?.id
        var remote: String?
        var launched = false
        do {
            try Task.checkCancellation()
            if let profileID, let previous = pendingForegroundRuns[profileID] {
                let existsCheck = try? await executeRunCommand("[ -d " + AgentTestScript.quote(previous) + " ] && echo PRESENT || echo GONE")
                if let existsCheck, existsCheck.exitCode == 0,
                   existsCheck.output.trimmingCharacters(in: .whitespacesAndNewlines) == "GONE" {
                    pendingForegroundRuns[profileID] = nil
                } else {
                    let reply = try await executeRunCommand(RemoteRunProtocol.poll(previous, cancel: true))
                    guard reply.exitCode == 0, try RemoteRunProtocol.status(reply.output).state == "finished" else {
                        throw ProjectAgentFailure.recovery("Previous VPS run has not acknowledged Stop. Retry after reconnect/cleanup or clear the lock in Connections Hub; no new program was started.")
                    }
                    _ = try? await executeRunCommand("rm -rf -- " + AgentTestScript.quote(previous))
                    pendingForegroundRuns[profileID] = nil
                }
            }
            let plan = try RuntimeRunPlan.make(language: language.rawValue, entry: entry, code: code)
            var runCommand = plan.command
            if language == .python, let root {
                let env = pythonEnvironment(root)
                runCommand = """
                if [ -n "$HOME" ] && [ -f "$HOME/\(env)/.3012-ready" ]; then
                  export VIRTUAL_ENV="$HOME/\(env)"
                  export PATH="$VIRTUAL_ENV/bin:$PATH"
                fi
                """ + "\n" + plan.command
            }
            guard let worker = Bundle.main.url(forResource: "run_supervisor", withExtension: "py") else {
                throw ProjectAgentFailure.recovery("Run supervisor resource is missing")
            }
            let files: [String]
            if let root {
                files = try await Task.detached(priority: .utility) { try AgentTestSnapshot.create(root: root, destination: snapshot) }.value
            } else {
                try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
                files = [entry]
            }
            try Task.checkCancellation()
            let target = try ProjectFileAccess.target(entry, root: snapshot)
            if root != nil, !files.contains(entry) { throw ProjectAgentFailure.invalidPath(entry) }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try code.write(to: target, atomically: true, encoding: .utf8)
            guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            let created = try await executeRunCommand("umask 077; command -v python3 >/dev/null && mktemp -d /tmp/3012-run.XXXXXXXXXX")
            let directory = created.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard created.exitCode == 0, directory.range(of: #"^/tmp/3012-run\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil else {
                throw ProjectAgentFailure.recovery("Python 3.8+ is required for the VPS Run supervisor.")
            }
            remote = directory
            try Task.checkCancellation()
            let project = directory + "/project"
            let made = try await executeRunCommand("mkdir -p -- " + AgentTestScript.quote(project))
            guard made.exitCode == 0 else { throw ProjectAgentFailure.recovery(made.output) }
            var uploadedViaTar = false
            if files.count > 3 {
                if let tarData = try? await Task.detached(priority: .utility, operation: {
                    try SnapshotTarArchive.build(root: snapshot, files: files)
                }).value {
                    try Task.checkCancellation()
                    guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    let remoteTar = directory + "/snapshot.tar"
                    try await uploadDataViaSFTP(data: tarData, remotePath: remoteTar)
                    let extracted = try await executeRunCommand(SnapshotTarArchive.remoteExtractCommand(tarPath: remoteTar, destDir: project))
                    if extracted.exitCode == 0 {
                        uploadedViaTar = true
                    }
                }
            }
            if !uploadedViaTar {
                for relative in files {
                    try Task.checkCancellation()
                    guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    let parent = (relative as NSString).deletingLastPathComponent
                    if !parent.isEmpty {
                        let made = try await executeRunCommand("mkdir -p -- " + AgentTestScript.quote(project + "/" + parent))
                        guard made.exitCode == 0 else { throw ProjectAgentFailure.recovery(made.output) }
                    }
                    let file = try ProjectFileAccess.target(relative, root: snapshot)
                    let data = try await Task.detached(priority: .utility) { try Data(contentsOf: file) }.value
                    try Task.checkCancellation()
                    guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                    try await uploadDataViaSFTP(data: data, remotePath: project + "/" + relative)
                    if let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber, mode.intValue & 0o100 != 0 {
                        let chmod = try await executeRunCommand("chmod u+x -- " + AgentTestScript.quote(project + "/" + relative))
                        guard chmod.exitCode == 0 else { throw ProjectAgentFailure.recovery(chmod.output) }
                    }
                }
            }
            for (name, data) in [("supervisor.py", try Data(contentsOf: worker)),
                                  ("request.json", try RemoteRunProtocol.request(command: runCommand)),
                                  ("stdin", Data(stdin.utf8))] {
                try Task.checkCancellation()
                guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                try await uploadDataViaSFTP(data: data, remotePath: directory + "/" + name)
            }
            try Task.checkCancellation()
            guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
            // Mark before launch: an uncertain SSH response may still have started the worker.
            launched = true
            if let profileID { pendingForegroundRuns[profileID] = directory }
            let started = try await executeRunCommand(RemoteRunProtocol.launch(directory))
            guard started.exitCode == 0 else { throw ProjectAgentFailure.recovery(started.output) }
            let controlDeadline = Date().addingTimeInterval(135)
            while true {
                try Task.checkCancellation()
                guard Date() < controlDeadline else { throw ProjectAgentFailure.recovery("Supervisor did not acknowledge completion before the control deadline") }
                guard connectionEpoch == epoch else { throw ProjectAgentFailure.recovery("SSH connection changed") }
                let reply = try await executeRunCommand(RemoteRunProtocol.poll(directory))
                guard reply.exitCode == 0 else { throw ProjectAgentFailure.recovery(reply.output) }
                let status = try RemoteRunProtocol.status(reply.output)
                if status.state == "finished" {
                    if let profileID { pendingForegroundRuns[profileID] = nil }
                    _ = try? await executeRunCommand("rm -rf -- " + AgentTestScript.quote(directory))
                    let code = status.exitCode ?? 1
                    let note = status.reason == "timeout" ? "\n[Timeout — processes terminated]" : ""
                    return ((status.output ?? "") + note + (code == 0 ? "" : "\n[Exit code: \(code)]"), code)
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        } catch {
            let cancelled = Task.isCancelled
            let cleanupRemote = remote
            let wasLaunched = launched
            // Unstructured cleanup is intentionally not cancelled with the caller's task.
            let acknowledged = await Task { @MainActor () -> Bool in
                guard let remote = cleanupRemote, self.connectionEpoch == epoch else { return false }
                if wasLaunched {
                    let until = Date().addingTimeInterval(8)
                    repeat {
                        guard self.connectionEpoch == epoch else { return false }
                        guard let reply = try? await self.executeRunCommand(RemoteRunProtocol.poll(remote, cancel: true)),
                              reply.exitCode == 0, let status = try? RemoteRunProtocol.status(reply.output) else { return false }
                        if status.state == "finished" {
                            if let profileID { self.pendingForegroundRuns[profileID] = nil }
                            _ = try? await self.executeRunCommand("rm -rf -- " + AgentTestScript.quote(remote))
                            return true
                        }
                        try? await Task.sleep(nanoseconds: 150_000_000)
                    } while Date() < until
                    return false
                }
                _ = try? await self.executeRunCommand("rm -rf -- " + AgentTestScript.quote(remote))
                return true
            }.value
            if cancelled {
                return (acknowledged || remote == nil ? "[Stopped — no run processes remain]" : "[Stop unconfirmed — SSH unavailable. Supervisor stops on lease expiry (20s) or execution deadline (120s).]", 130)
            }
            return ("[Runtime Error] \(error.localizedDescription)" + (launched && !acknowledged ? "\nRemote cleanup unconfirmed; supervisor lease/deadline remains active." : ""), 1)
        }
    }

    public func provisionVPSToolchain() async -> String {
        guard sshClient != nil else { return "[SSH Error] " + L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.") }
        isInstallingCompiler = true
        defer { isInstallingCompiler = false }
        let script = """
        if command -v apt-get >/dev/null 2>&1; then
          DEBIAN_FRONTEND=noninteractive sudo -n apt-get update && DEBIAN_FRONTEND=noninteractive sudo -n apt-get install -y build-essential gcc g++ gdb clang clangd cmake python3 python3-pip python3-venv nodejs npm git ripgrep || (apt-get update && apt-get install -y build-essential gcc g++ gdb clang clangd cmake python3 python3-pip python3-venv nodejs npm git ripgrep)
        elif command -v apk >/dev/null 2>&1; then
          apk add --no-cache build-base clang python3 py3-pip py3-virtualenv coreutils nodejs npm git ripgrep
        fi
        echo "[OK] Installed versions:"
        g++ --version | head -n 1 || true
        python3 --version || true
        node --version || true
        """
        return await executeCommandOnVPS(script, timeoutSeconds: 300)
    }

    public func provisionTheosOnVPS() async -> String {
        guard sshClient != nil else { return "[SSH Error] " + L10n.tr("Chưa kết nối SSH tới VPS.", "Not connected to SSH VPS.") }
        isProvisioningTheos = true
        defer { isProvisioningTheos = false }

        let script = """
        set -e
        if [ -z "$THEOS" ]; then
          for _p in "$HOME/theos" "/opt/theos" "/var/theos" "/usr/local/theos"; do
            if [ -d "$_p/makefiles" ]; then export THEOS="$_p"; break; fi
          done
        fi
        if [ -z "$THEOS" ]; then export THEOS="$HOME/theos"; fi
        echo "[3012] THEOS target: $THEOS"

        if command -v apt-get >/dev/null 2>&1; then
          SUDO=""
          if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then SUDO="sudo -n"; fi
          DEBIAN_FRONTEND=noninteractive $SUDO apt-get update -qq || true
          DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y -qq git curl make clang ldid fakeroot dpkg xz-utils perl unzip zip || true
        elif command -v apk >/dev/null 2>&1; then
          apk add --no-cache git curl make clang ldid fakeroot dpkg xz perl unzip zip || true
        fi

        if [ ! -d "$THEOS/makefiles" ]; then
          echo "[3012] Dang tai Theos ve $THEOS..."
          git clone --recursive --depth=1 https://github.com/theos/theos.git "$THEOS"
        fi

        mkdir -p "$THEOS/sdks"
        if ! ls -d "$THEOS/sdks/"*.sdk >/dev/null 2>&1; then
          echo "[3012] Dang tai iOS SDK vao $THEOS/sdks..."
          rm -rf /tmp/_3012_theos_sdks
          if git clone --depth=1 https://github.com/theos/sdks.git /tmp/_3012_theos_sdks; then
            find /tmp/_3012_theos_sdks -maxdepth 2 -name "*.sdk.tar.xz" -exec tar -xJf {} -C "$THEOS/sdks" \\; 2>/dev/null || true
            find /tmp/_3012_theos_sdks -maxdepth 2 -type d -name "*.sdk" -exec cp -r {} "$THEOS/sdks/" \\; 2>/dev/null || true
            rm -rf /tmp/_3012_theos_sdks
          fi
        fi

        for prof in "$HOME/.bashrc" "$HOME/.profile"; do
          touch "$prof" 2>/dev/null || true
          if ! grep -q "export THEOS=" "$prof" 2>/dev/null; then
            printf '\\nexport THEOS="%s"\\n' "$THEOS" >> "$prof"
          fi
        done

        echo "[OK] THEOS=$THEOS"
        ls -d "$THEOS/sdks/"*.sdk 2>/dev/null | head -n 6 || echo "[!] Chua tim thay .sdk trong $THEOS/sdks"
        command -v make clang ldid dpkg || true
        """
        let output = await executeCommandOnVPS(script, timeoutSeconds: 300)
        statusMessage = output.contains("[OK] THEOS=") ? "Đã cài xong Theos + iOS SDK trên VPS" : "Kiểm tra nhật ký cài Theos trên VPS"
        return output
    }
}
