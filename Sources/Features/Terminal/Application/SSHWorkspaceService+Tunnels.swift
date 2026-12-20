import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

extension SSHWorkspaceService {
    // MARK: - SSH Local Port Forwarding (Expose VPS port on iPhone localhost -> Safari!)
    public func startLocalPortForward(localPort: UInt16, remoteHost: String = "127.0.0.1", remotePort: UInt16) {
        guard let client = sshClient else {
            statusMessage = L10n.tr("Hãy kết nối SSH trước khi bật Port Forwarding.", "Connect via SSH before enabling port forwarding.")
            return
        }
        guard localPort >= 1024 else {
            statusMessage = L10n.tr(
                "Cổng cục bộ phải từ 1024 đến 65535.",
                "Local port must be between 1024 and 65535."
            )
            return
        }
        guard remotePort > 0 else {
            statusMessage = L10n.tr(
                "Cổng đích VPS phải lớn hơn 0.",
                "Remote VPS port must be greater than 0."
            )
            return
        }
        if runtimeHandles.tunnelListener(forPort: localPort) != nil {
            stopLocalPortForward(localPort: localPort)
        }
        guard let nwPort = NWEndpoint.Port(rawValue: localPort) else { return }

        let queue = self.tunnelQueue
        let connStore = self.tunnelConnectionStore
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.acceptLocalOnly = true
            let listener = try NWListener(using: params, on: nwPort)

            listener.newConnectionHandler = { nwConn in
                connStore.add(nwConn, forPort: localPort)
                let startOnce = PortForwardOnceFlag()
                nwConn.stateUpdateHandler = { [weak nwConn] state in
                    guard let nwConn else { return }
                    switch state {
                    case .ready:
                        guard startOnce.claim() else { return }
                        Task {
                            do {
                                let originator = try SocketAddress(ipAddress: "127.0.0.1", port: Int(localPort))
                                let settings = SSHChannelType.DirectTCPIP(
                                    targetHost: remoteHost,
                                    targetPort: Int(remotePort),
                                    originatorAddress: originator
                                )
                                let sshChannel = try await client.createDirectTCPIPChannel(using: settings) { ch in
                                    ch.pipeline.addHandler(TunnelInboundBridgeHandler(nwConnection: nwConn))
                                }
                                Self.pumpNWConnectionToSSHChannel(nwConn: nwConn, sshChannel: sshChannel, queue: queue)
                            } catch {
                                nwConn.cancel()
                            }
                        }
                    case .failed, .cancelled:
                        nwConn.stateUpdateHandler = nil
                        connStore.remove(nwConn, forPort: localPort)
                    default:
                        break
                    }
                }
                nwConn.start(queue: queue)
            }

            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready:
                    Task { @MainActor [weak self, weak listener] in
                        guard let self, let listener, self.runtimeHandles.isCurrentTunnelListener(listener, forPort: localPort) else { return }
                        if !self.activeTunnels.contains(where: { $0.localPort == localPort }) {
                            self.activeTunnels.append(ActivePortTunnel(localPort: localPort, remoteHost: remoteHost, remotePort: remotePort))
                        }
                        let keepBgEnabled = UserDefaults.standard.object(forKey: "3012.keepServerBg") as? Bool ?? true
                        if keepBgEnabled {
                            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(true)
                        }
                        self.statusMessage = L10n.tr(
                            "Đã forward localhost:\(localPort) -> VPS \(remoteHost):\(remotePort)",
                            "Forwarded localhost:{0} -> VPS {1}:{2}", values: ["\(localPort)", "\(remoteHost)", "\(remotePort)"])
                    }
                case .waiting(let err):
                    if case .posix = err {
                        let message = err.localizedDescription
                        listener?.stateUpdateHandler = nil
                        listener?.newConnectionHandler = nil
                        listener?.cancel()
                        Task { @MainActor [weak self, weak listener] in
                            guard let self, let listener, self.runtimeHandles.removeTunnelListenerIfMatching(listener, forPort: localPort) else { return }
                            self.tunnelConnectionStore.cancelAll(forPort: localPort)
                            self.activeTunnels.removeAll { $0.localPort == localPort }
                            if self.activeTunnels.isEmpty {
                                AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                            }
                            self.statusMessage = L10n.tr(
                                "Cổng forward \(localPort) lỗi: \(message)",
                                "Port forward {0} failed: {1}", values: ["\(localPort)", "\(message)"])
                        }
                    }
                case .failed(let err):
                    let message = err.localizedDescription
                    Task { @MainActor [weak self, weak listener] in
                        guard let self, let listener, self.runtimeHandles.removeTunnelListenerIfMatching(listener, forPort: localPort) else { return }
                        self.tunnelConnectionStore.cancelAll(forPort: localPort)
                        self.activeTunnels.removeAll { $0.localPort == localPort }
                        if self.activeTunnels.isEmpty {
                            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                        }
                        self.statusMessage = L10n.tr(
                            "Cổng forward \(localPort) lỗi: \(message)",
                            "Port forward {0} failed: {1}", values: ["\(localPort)", "\(message)"])
                    }
                case .cancelled:
                    Task { @MainActor [weak self, weak listener] in
                        guard let self, let listener, self.runtimeHandles.removeTunnelListenerIfMatching(listener, forPort: localPort) else { return }
                        self.tunnelConnectionStore.cancelAll(forPort: localPort)
                        self.activeTunnels.removeAll { $0.localPort == localPort }
                        if self.activeTunnels.isEmpty {
                            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
                        }
                    }
                default:
                    break
                }
            }

            runtimeHandles.setTunnelListener(listener, forPort: localPort)
            statusMessage = L10n.tr(
                "Đang mở cổng forward localhost:\(localPort) -> VPS \(remoteHost):\(remotePort)...",
                "Starting port forward localhost:{0} -> VPS {1}:{2}...", values: ["\(localPort)", "\(remoteHost)", "\(remotePort)"])
            listener.start(queue: tunnelQueue)
        } catch {
            statusMessage = L10n.tr("Không mở được cổng cục bộ \(localPort): \(error.localizedDescription)", "Failed to open local port {0}: {1}", values: ["\(localPort)", "\(error.localizedDescription)"])
        }
    }

    public func stopLocalPortForward(localPort: UInt16) {
        if let oldListener = runtimeHandles.removeTunnelListener(forPort: localPort) {
            oldListener.stateUpdateHandler = nil
            oldListener.newConnectionHandler = nil
            oldListener.cancel()
        }
        tunnelConnectionStore.cancelAll(forPort: localPort)
        activeTunnels.removeAll { $0.localPort == localPort }
        if activeTunnels.isEmpty {
            AudioKeepAliveCoordinator.shared.setSSHTunnelKeepAlive(false)
        }
    }

    nonisolated private static func pumpNWConnectionToSSHChannel(nwConn: NWConnection, sshChannel: Channel, queue: DispatchQueue) {
        nwConn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                var buffer = sshChannel.allocator.buffer(capacity: data.count)
                buffer.writeBytes(data)
                sshChannel.writeAndFlush(buffer).whenComplete { result in
                    switch result {
                    case .success:
                        if isComplete || error != nil {
                            sshChannel.close(promise: nil)
                            nwConn.cancel()
                        } else {
                            pumpNWConnectionToSSHChannel(nwConn: nwConn, sshChannel: sshChannel, queue: queue)
                        }
                    case .failure:
                        sshChannel.close(promise: nil)
                        nwConn.cancel()
                    }
                }
            } else if isComplete || error != nil {
                sshChannel.close(promise: nil)
                nwConn.cancel()
            } else {
                pumpNWConnectionToSSHChannel(nwConn: nwConn, sshChannel: sshChannel, queue: queue)
            }
        }
    }
}
