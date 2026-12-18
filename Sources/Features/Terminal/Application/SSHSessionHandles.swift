import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

enum SSHHostKeyVerificationFailure: LocalizedError {
    case notTrusted
    var errorDescription: String? { "Khóa VPS chưa được tin cậy hoặc phiên xác thực đã thay đổi. / VPS host key was not trusted or verification expired." }
}

final class ConfirmingHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let validate: @Sendable (String) async throws -> Void

    init(validate: @escaping @Sendable (String) async throws -> Void) { self.validate = validate }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let key = String(openSSHPublicKey: hostKey)
        Task {
            do {
                try await validate(key)
                validationCompletePromise.succeed(())
            } catch { validationCompletePromise.fail(error) }
        }
    }
}

final class TunnelInboundBridgeHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    let nwConnection: NWConnection
    private var inFlightSends: Int = 0
    private var isClosed: Bool = false

    init(nwConnection: NWConnection) {
        self.nwConnection = nwConnection
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        guard let bytes = buffer.readBytes(length: buffer.readableBytes), !bytes.isEmpty else {
            return
        }
        let channel = context.channel
        let eventLoop = context.eventLoop
        inFlightSends += 1
        if inFlightSends == 1 {
            _ = channel.setOption(ChannelOptions.autoRead, value: false)
        }
        nwConnection.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
            eventLoop.execute {
                guard let self else {
                    if error != nil {
                        channel.close(promise: nil)
                    }
                    return
                }
                if error != nil {
                    self.isClosed = true
                    self.nwConnection.cancel()
                    channel.close(promise: nil)
                    return
                }
                self.inFlightSends = max(0, self.inFlightSends - 1)
                if self.inFlightSends == 0 && !self.isClosed {
                    _ = channel.setOption(ChannelOptions.autoRead, value: true)
                    if channel.isActive {
                        channel.read()
                    }
                }
            }
        })
    }

    func channelInactive(context: ChannelHandlerContext) {
        isClosed = true
        nwConnection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [nwConnection] _ in
            nwConnection.cancel()
        })
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        isClosed = true
        nwConnection.cancel()
        context.close(promise: nil)
    }
}

final class TunnelConnectionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var connectionsByPort: [UInt16: [ObjectIdentifier: NWConnection]] = [:]

    func add(_ conn: NWConnection, forPort port: UInt16) {
        let id = ObjectIdentifier(conn)
        lock.lock()
        var map = connectionsByPort[port] ?? [:]
        map[id] = conn
        connectionsByPort[port] = map
        lock.unlock()
    }

    func remove(_ conn: NWConnection, forPort port: UInt16) {
        let id = ObjectIdentifier(conn)
        lock.lock()
        connectionsByPort[port]?[id] = nil
        if connectionsByPort[port]?.isEmpty == true {
            connectionsByPort[port] = nil
        }
        lock.unlock()
    }

    func cancelAll(forPort port: UInt16) {
        lock.lock()
        let conns = connectionsByPort.removeValue(forKey: port)?.values
        lock.unlock()
        conns?.forEach { $0.cancel() }
    }

    func cancelAll() {
        lock.lock()
        let maps = Array(connectionsByPort.values)
        connectionsByPort.removeAll()
        lock.unlock()
        for map in maps {
            map.values.forEach { $0.cancel() }
        }
    }
}

final class SSHRuntimeHandlesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _tunnelListeners: [UInt16: NWListener] = [:]
    let tunnelConnectionStore = TunnelConnectionStore()
    private var _ptyTask: Task<Void, Never>?
    private var _ptyWriterTask: Task<Void, Never>?
    private var _ptyWriteContinuation: AsyncStream<ByteBuffer>.Continuation?

    var ptyTask: Task<Void, Never>? {
        get { lock.lock(); defer { lock.unlock() }; return _ptyTask }
        set { lock.lock(); defer { lock.unlock() }; _ptyTask = newValue }
    }

    var ptyWriterTask: Task<Void, Never>? {
        get { lock.lock(); defer { lock.unlock() }; return _ptyWriterTask }
        set { lock.lock(); defer { lock.unlock() }; _ptyWriterTask = newValue }
    }

    var ptyWriteContinuation: AsyncStream<ByteBuffer>.Continuation? {
        get { lock.lock(); defer { lock.unlock() }; return _ptyWriteContinuation }
        set { lock.lock(); defer { lock.unlock() }; _ptyWriteContinuation = newValue }
    }

    func tunnelListener(forPort port: UInt16) -> NWListener? {
        lock.lock()
        defer { lock.unlock() }
        return _tunnelListeners[port]
    }

    func setTunnelListener(_ listener: NWListener, forPort port: UInt16) {
        lock.lock()
        _tunnelListeners[port] = listener
        lock.unlock()
    }

    func removeTunnelListener(forPort port: UInt16) -> NWListener? {
        lock.lock()
        defer { lock.unlock() }
        return _tunnelListeners.removeValue(forKey: port)
    }

    func isCurrentTunnelListener(_ listener: NWListener, forPort port: UInt16) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _tunnelListeners[port] === listener
    }

    func removeTunnelListenerIfMatching(_ listener: NWListener, forPort port: UInt16) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard _tunnelListeners[port] === listener else { return false }
        _tunnelListeners.removeValue(forKey: port)
        return true
    }

    func cancelAndClearPTYHandles(includeMainTask: Bool) {
        lock.lock()
        let task = includeMainTask ? _ptyTask : nil
        if includeMainTask { _ptyTask = nil }
        let cont = _ptyWriteContinuation
        _ptyWriteContinuation = nil
        let writer = _ptyWriterTask
        _ptyWriterTask = nil
        lock.unlock()

        task?.cancel()
        cont?.finish()
        writer?.cancel()
    }

    func cancelAndClearAllTunnels() {
        lock.lock()
        let listeners = Array(_tunnelListeners.values)
        _tunnelListeners.removeAll()
        lock.unlock()

        for listener in listeners {
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
        }
        tunnelConnectionStore.cancelAll()
    }

    func tearDownAll() {
        cancelAndClearPTYHandles(includeMainTask: true)
        cancelAndClearAllTunnels()
    }
}

final class MainActorClosureBox: @unchecked Sendable {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @MainActor func invoke() { action() }
}

final class HostKeyPromptGate: @unchecked Sendable {
    private struct ActivePrompt {
        let id: UUID
        var continuation: CheckedContinuation<Bool, Never>?
        var pendingDecision: Bool?
        var dismiss: MainActorClosureBox?
        var timeoutTask: Task<Void, Never>?
    }

    private let lock = NSLock()
    private var active: ActivePrompt?

    func begin(id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active == nil else { return false }
        active = ActivePrompt(id: id)
        return true
    }

    func consumeIfAlreadyFinished(id: UUID) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        guard let prompt = active, prompt.id == id else { return false }
        if let decision = prompt.pendingDecision {
            active = nil
            return decision
        }
        if Task.isCancelled {
            active = nil
            return false
        }
        return nil
    }

    func install(
        id: UUID,
        continuation: CheckedContinuation<Bool, Never>,
        dismiss: MainActorClosureBox,
        timeoutTask: Task<Void, Never>
    ) {
        lock.lock()
        guard var prompt = active, prompt.id == id else {
            lock.unlock()
            timeoutTask.cancel()
            Self.invokeDismiss(dismiss)
            continuation.resume(returning: false)
            return
        }
        if let decision = prompt.pendingDecision {
            active = nil
            lock.unlock()
            timeoutTask.cancel()
            Self.invokeDismiss(dismiss)
            continuation.resume(returning: decision)
            return
        }
        if Task.isCancelled {
            active = nil
            lock.unlock()
            timeoutTask.cancel()
            Self.invokeDismiss(dismiss)
            continuation.resume(returning: false)
            return
        }
        prompt.continuation = continuation
        prompt.dismiss = dismiss
        prompt.timeoutTask = timeoutTask
        active = prompt
        lock.unlock()
    }

    func finish(id: UUID? = nil, accepted: Bool) {
        lock.lock()
        guard var prompt = active else {
            lock.unlock()
            return
        }
        if let id, prompt.id != id {
            lock.unlock()
            return
        }
        let cont = prompt.continuation
        let dismiss = prompt.dismiss
        let timeout = prompt.timeoutTask
        if cont != nil {
            active = nil
        } else {
            prompt.pendingDecision = accepted
            prompt.dismiss = nil
            prompt.timeoutTask = nil
            active = prompt
        }
        lock.unlock()

        timeout?.cancel()
        if let dismiss {
            Self.invokeDismiss(dismiss)
        }
        cont?.resume(returning: accepted)
    }

    func releaseIfMatching(id: UUID) {
        lock.lock()
        guard let prompt = active, prompt.id == id else {
            lock.unlock()
            return
        }
        active = nil
        let cont = prompt.continuation
        let dismiss = prompt.dismiss
        let timeout = prompt.timeoutTask
        lock.unlock()

        timeout?.cancel()
        if let dismiss {
            Self.invokeDismiss(dismiss)
        }
        cont?.resume(returning: false)
    }

    private static func invokeDismiss(_ box: MainActorClosureBox) {
        Task { @MainActor in
            box.invoke()
        }
    }
}
