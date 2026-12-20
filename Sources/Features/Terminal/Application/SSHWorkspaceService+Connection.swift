import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

extension SSHWorkspaceService {
    // MARK: - Connection Lifecycle
    private static func hostFingerprint(_ key: String) -> String {
        let components = key.split(separator: " ")
        guard components.count >= 2, let wire = Data(base64Encoded: String(components[1])) else { return "Invalid key" }
        return "SHA256:" + Data(SHA256.hash(data: wire)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    private func validateServerKey(_ key: String, profile: VPSHostProfile, generation: UInt64) async throws {
        guard connectGeneration == generation else { throw CancellationError() }
        let host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let account = "ssh.hostkey." + Data("\(host):\(profile.port)".utf8).base64EncodedString()
        let trusted = KeychainVault.loadString(forKey: account)
        if trusted == key { return }
        let id = UUID()
        let gate = hostKeyPromptGate
        guard gate.begin(id: id) else { throw SSHHostKeyVerificationFailure.notTrusted }
        defer { gate.releaseIfMatching(id: id) }
        let fingerprint = Self.hostFingerprint(key)
        let previous = trusted.map { "\n\n" + L10n.tr("Khóa đã lưu", "Saved key") + ":\n" + Self.hostFingerprint($0) } ?? ""
        let message = "\(host):\(profile.port)\n\n\(fingerprint)\(previous)\n\n" + L10n.tr(
            "Đối chiếu fingerprint với quản trị VPS trước khi tin cậy. Thay khóa có thể do cài lại VPS hoặc kết nối sai máy chủ.",
            "Verify this fingerprint with your VPS administrator. A changed key may mean a reinstalled VPS or a different server.")
        let accepted = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if let alreadyDecided = gate.consumeIfAlreadyFinished(id: id) {
                    continuation.resume(returning: alreadyDecided)
                    return
                }
                let rawDismiss = NativeDocumentPickerPresenter.shared.presentSSHTrustPrompt(
                    title: trusted == nil ? L10n.tr("Xác thực VPS lần đầu", "Verify new VPS") : L10n.tr("Khóa VPS đã thay đổi", "VPS key changed"),
                    message: message,
                    changed: trusted != nil,
                    onDecision: { accepted in
                        gate.finish(id: id, accepted: accepted)
                    }
                )
                let dismissBox = MainActorClosureBox(rawDismiss)
                let timeoutTask = Task {
                    do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                    gate.finish(id: id, accepted: false)
                }
                gate.install(
                    id: id,
                    continuation: continuation,
                    dismiss: dismissBox,
                    timeoutTask: timeoutTask
                )
            }
        } onCancel: {
            gate.finish(id: id, accepted: false)
        }
        guard accepted, connectGeneration == generation else { throw SSHHostKeyVerificationFailure.notTrusted }
        KeychainVault.saveString(key, forKey: account)
        guard KeychainVault.loadString(forKey: account) == key else { throw SSHHostKeyVerificationFailure.notTrusted }
    }

    public func connect(to profile: VPSHostProfile, passwordOverride: String? = nil) async {
        guard !profile.host.trimmingCharacters(in: .whitespaces).isEmpty else {
            statusMessage = L10n.tr("Vui lòng nhập IP / Hostname của VPS.", "Enter the IP address or host name of the VPS.")
            return
        }
        await disconnect()
        connectGeneration &+= 1
        let gen = connectGeneration
        isConnecting = true
        statusMessage = L10n.tr("Đang kết nối SSH tới \(profile.username)@\(profile.host):\(profile.port)...", "Connecting via SSH to {0}@{1}:{2}…", values: ["\(profile.username)", "\(profile.host)", "\(profile.port)"])

        do {
            let authMethod: SSHAuthenticationMethod
            switch profile.authKind {
            case .password:
                let pwd = passwordOverride ?? KeychainVault.loadString(forKey: profile.keychainPasswordKey) ?? ""
                authMethod = .passwordBased(username: profile.username, password: pwd)
            case .generatedEd25519:
                let keyPair = try KeychainVault.loadOrGenerateDeviceEd25519Key()
                let privKey = try Curve25519.Signing.PrivateKey(rawRepresentation: keyPair.rawPrivateKey)
                authMethod = .ed25519(username: profile.username, privateKey: privKey)
            }

            let client = try await SSHClient.connect(
                host: profile.host.trimmingCharacters(in: .whitespacesAndNewlines),
                port: profile.port,
                authenticationMethod: authMethod,
                hostKeyValidator: .custom(ConfirmingHostKeyValidator { [weak self] key in
                    guard let self else { throw CancellationError() }
                    try await self.validateServerKey(key, profile: profile, generation: gen)
                }),
                reconnect: .once
            )
            guard self.connectGeneration == gen else {
                try? await client.close()
                return
            }

            let sftp: SFTPClient
            do {
                sftp = try await client.openSFTP()
            } catch {
                try? await client.close()
                throw error
            }
            guard self.connectGeneration == gen else {
                try? await sftp.close()
                try? await client.close()
                return
            }
            let resolvedStart = (try? await sftp.getRealPath(atPath: profile.initialRemotePath)) ?? "/"
            guard self.connectGeneration == gen else {
                try? await sftp.close()
                try? await client.close()
                return
            }

            self.sshClient = client
            self.sftpClient = sftp
            self.connectedProfile = profile
            self.currentRemoteDirectory = resolvedStart
            self.isConnecting = false
            self.statusMessage = L10n.tr("Đã kết nối \(profile.username)@\(profile.host)", "Connected to {0}@{1}", values: ["\(profile.username)", "\(profile.host)"])

            await refreshRemoteDirectory()
            startInteractivePTYShell()
        } catch {
            if self.connectGeneration == gen {
                self.isConnecting = false
                self.statusMessage = L10n.tr("Lỗi kết nối SSH: \(error.localizedDescription)", "SSH connection error: {0}", values: ["\(error.localizedDescription)"])
            }
        }
    }

    public func disconnect() async {
        connectGeneration &+= 1
        let gen = connectGeneration
        hostKeyPromptGate.finish(accepted: false)
        runtimeHandles.tearDownAll()
        ptyStdinWriter = nil
        isPTYReady = false
        pendingPTYCommands.removeAll()
        ptyRecentTail = ""
        ptyScrollbackBuffer.removeAll()

        activeTunnels.removeAll()
        AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
        remoteFileBindings.removeAll()
        verifiedRemoteDirs.removeAll()
        pendingSFTPMirrorWrites.removeAll()
        activeSFTPMirrorWriteURLs.removeAll()
        activeMountedRemoteProjectPath = nil
        isMountingRemoteProject = false
        isProvisioningTheos = false
        isInstallingCompiler = false

        let oldSFTP = sftpClient
        sftpClient = nil
        let oldClient = sshClient
        sshClient = nil
        connectedProfile = nil
        remoteEntries = []
        isConnecting = false

        if let sftp = oldSFTP {
            try? await sftp.close()
        }

        if let client = oldClient {
            try? await client.close()
        }

        if connectGeneration == gen {
            statusMessage = L10n.tr("Đã ngắt kết nối VPS", "Disconnected from VPS")
        }
    }

    nonisolated static func readBoundedSFTPFile(
        _ file: SFTPFile,
        maxBytes: Int,
        chunkSize: Int = 64 * 1024
    ) async throws -> Data {
        let effectiveLimit = maxBytes > 0 ? maxBytes : (128 * 1024 * 1024)
        if let attrs = try? await file.readAttributes(),
           let size = attrs.size,
           size > UInt64(effectiveLimit) {
            throw NSError(
                domain: "SSHWorkspaceService",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "File vượt quá giới hạn \(effectiveLimit) bytes (\(size) bytes)."]
            )
        }
        var data = Data()
        var offset: UInt64 = 0
        let step = max(4096, chunkSize)
        do {
            while true {
                try Task.checkCancellation()
                let remaining = effectiveLimit - data.count
                let requestLen = min(step, remaining + 1)
                let chunk = try await file.read(from: offset, length: UInt32(requestLen))
                let count = chunk.readableBytes
                if count == 0 {
                    break
                }
                if count > remaining {
                    throw NSError(
                        domain: "SSHWorkspaceService",
                        code: 413,
                        userInfo: [NSLocalizedDescriptionKey: "File vượt quá giới hạn \(effectiveLimit) bytes."]
                    )
                }
                data.append(contentsOf: chunk.readableBytesView)
                offset += UInt64(count)
            }
        } catch SFTPError.errorStatus(let status) where status.errorCode.rawValue == 1 {
            // Normal EOF (SSH_FX_EOF = 1)
        }
        return data
    }
}
