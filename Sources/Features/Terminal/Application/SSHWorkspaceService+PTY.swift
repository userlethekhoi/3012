import Foundation
import Combine
import Network
import Citadel
import NIOCore
import NIO
import NIOSSH
import Crypto

extension SSHWorkspaceService {
    // MARK: - Interactive SSH PTY for SwiftTerm
    public func startInteractivePTYShell(cols: Int = 80, rows: Int = 24) {
        guard let client = sshClient else { return }
        runtimeHandles.cancelAndClearPTYHandles(includeMainTask: true)
        ptyStdinWriter = nil
        isPTYReady = false
        ptyRecentTail = ""
        ptyGeneration &+= 1
        let ptyGen = ptyGeneration
        let gen = connectGeneration

        ptyTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.connectGeneration == gen, self.ptyGeneration == ptyGen {
                    self.runtimeHandles.cancelAndClearPTYHandles(includeMainTask: false)
                    self.ptyStdinWriter = nil
                    self.isPTYReady = false
                    self.ptyTask = nil
                }
            }
            let ptyReq = SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true,
                term: "xterm-256color",
                terminalCharacterWidth: max(cols, 40),
                terminalRowHeight: max(rows, 12),
                terminalPixelWidth: 0,
                terminalPixelHeight: 0,
                terminalModes: SSHTerminalModes([:])
            )
            do {
                try await client.withPTY(ptyReq) { inbound, outbound in
                    var capturedContinuation: AsyncStream<ByteBuffer>.Continuation?
                    let writeStream = AsyncStream<ByteBuffer>(bufferingPolicy: .unbounded) { continuation in
                        capturedContinuation = continuation
                    }
                    guard let writeCont = capturedContinuation else { return }
                    let writerTask = Task {
                        for await buf in writeStream {
                            if Task.isCancelled { break }
                            do {
                                try await outbound.write(buf)
                            } catch {
                                break
                            }
                        }
                    }
                    defer {
                        writeCont.finish()
                        writerTask.cancel()
                    }
                    let isActivePTY = await MainActor.run { () -> Bool in
                        guard let self, self.connectGeneration == gen, self.ptyGeneration == ptyGen else {
                            writeCont.finish()
                            writerTask.cancel()
                            return false
                        }
                        self.ptyStdinWriter = outbound
                        self.ptyWriteContinuation = writeCont
                        self.ptyWriterTask = writerTask
                        self.isPTYReady = true
                        let queued = self.pendingPTYCommands
                        self.pendingPTYCommands.removeAll()
                        for cmd in queued {
                            self.sendPTYCommand(cmd)
                        }
                        return true
                    }
                    guard isActivePTY else { return }
                    for try await chunk in inbound {
                        switch chunk {
                        case .stdout(let buf), .stderr(let buf):
                            let bytes = Array(buf.readableBytesView)
                            await MainActor.run {
                                guard let self, self.connectGeneration == gen, self.ptyGeneration == ptyGen else { return }
                                self.ptyScrollbackBuffer.append(contentsOf: bytes)
                                if self.ptyScrollbackBuffer.count > 65_536 {
                                    self.ptyScrollbackBuffer.removeFirst(self.ptyScrollbackBuffer.count - 65_536)
                                }
                                self.onPTYOutput?(bytes)

                                let textChunk = String(decoding: bytes, as: UTF8.self)
                                self.ptyRecentTail.append(textChunk)
                                if self.ptyRecentTail.count > 256 {
                                    self.ptyRecentTail = String(self.ptyRecentTail.suffix(256))
                                }
                                if let code = self.extractMakeExitMarker(from: self.ptyRecentTail) {
                                    self.ptyRecentTail = ""
                                    self.onPTYMakeCompleted?(code)
                                }
                            }
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self, self.connectGeneration == gen, self.ptyGeneration == ptyGen else { return }
                    self.runtimeHandles.cancelAndClearPTYHandles(includeMainTask: false)
                    self.ptyStdinWriter = nil
                    self.isPTYReady = false
                    self.pendingPTYCommands.removeAll()
                    let notice = Array("\r\n[SSH PTY disconnected: \(error.localizedDescription)]\r\n".utf8)
                    self.ptyScrollbackBuffer.append(contentsOf: notice)
                    if self.ptyScrollbackBuffer.count > 65_536 {
                        self.ptyScrollbackBuffer.removeFirst(self.ptyScrollbackBuffer.count - 65_536)
                    }
                    self.onPTYOutput?(notice)
                }
            }
        }
    }

    private func extractMakeExitMarker(from tail: String) -> Int? {
        let prefix = "[3012-MAKE-EXIT:"
        guard let start = tail.range(of: prefix, options: .backwards) else { return nil }
        let after = tail[start.upperBound...]
        guard let endBracket = after.firstIndex(of: "]") else { return nil }
        let codeSlice = after[..<endBracket]
        guard !codeSlice.isEmpty, codeSlice.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        return Int(codeSlice)
    }

    public func sendPTYCommand(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return }
        if ptyWriteContinuation == nil {
            if pendingPTYCommands.count < 8 {
                pendingPTYCommands.append(trimmed)
            }
            if ptyTask == nil, sshClient != nil {
                startInteractivePTYShell()
            }
            return
        }
        sendPTYInput(Array((trimmed + "\n").utf8))
    }

    public func sendPTYInput(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, let continuation = ptyWriteContinuation else { return }
        var buf = ByteBufferAllocator().buffer(capacity: bytes.count)
        buf.writeBytes(bytes)
        continuation.yield(buf)
    }

    public func resizePTY(cols: Int, rows: Int) {
        guard let writer = ptyStdinWriter, cols > 10, rows > 4 else { return }
        Task {
            try? await writer.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
        }
    }
}
