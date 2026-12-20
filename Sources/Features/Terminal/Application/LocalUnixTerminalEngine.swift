import Darwin
import Foundation
#if canImport(ios_system)
import ios_system
#endif

public struct LocalUnixExecutionResult: Sendable {
    public let exitCode: Int32
    public let updatedCWD: URL?
    public let interrupted: Bool
}

public final class LocalUnixTerminalEngine: @unchecked Sendable {
    private static let initLock = NSLock()
    private static var hasInitializedRuntime = false
    private static let executionQueue = DispatchQueue(
        label: "com.dev.app3012.local-unix.exec",
        qos: .userInitiated
    )
    private static let pipeReadQueue = DispatchQueue(
        label: "com.dev.app3012.local-unix.pipe",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private let sessionToken: UnsafeMutableRawPointer
    private let stateLock = NSLock()
    private var activeStdinWriteFD: Int32 = -1
    private var runningFlag: Bool = false
    private var interruptedFlag: Bool = false
    private var lastCols: Int = 80
    private var lastRows: Int = 24

    public static var isRuntimeAvailable: Bool {
        #if canImport(ios_system)
        return true
        #else
        return false
        #endif
    }

    public init() {
        let raw = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        raw.initialize(to: 1)
        self.sessionToken = UnsafeMutableRawPointer(raw)
        Self.ensureRuntimeInitialized()
    }

    deinit {
        closeActiveStdinWriteFD()
        #if canImport(ios_system)
        let token = sessionToken
        Self.executionQueue.async {
            ios_closeSession(token)
            token.assumingMemoryBound(to: UInt8.self).deinitialize(count: 1)
            token.deallocate()
        }
        #else
        sessionToken.assumingMemoryBound(to: UInt8.self).deinitialize(count: 1)
        sessionToken.deallocate()
        #endif
    }

    public var isRunningCommand: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return runningFlag
    }

    public func updateWindowSize(cols: Int, rows: Int) {
        let safeCols = max(cols, 40)
        let safeRows = max(rows, 12)
        stateLock.lock()
        lastCols = safeCols
        lastRows = safeRows
        stateLock.unlock()

        #if canImport(ios_system)
        let token = sessionToken
        if !isRunningCommand {
            Self.executionQueue.async {
                ios_switchSession(token)
                ios_setWindowSize(Int32(safeCols), Int32(safeRows), token)
            }
        } else {
            ios_setWindowSize(Int32(safeCols), Int32(safeRows), token)
        }
        #endif
    }

    public func syncSessionEnvironment(
        workspaceRoot: URL,
        cwd: URL,
        allowedPaths: [String],
        env: [String: String]
    ) {
        #if canImport(ios_system)
        let token = sessionToken
        let safeRootPath = WorkspaceManager.canonicalPath(workspaceRoot)
        let safeCWD = cwd.standardizedFileURL
        Self.executionQueue.async {
            Self.configureSessionLocked(
                token: token,
                workspaceRootPath: safeRootPath,
                cwd: safeCWD,
                allowedPaths: allowedPaths,
                env: env,
                cols: self.currentCols(),
                rows: self.currentRows()
            )
        }
        #endif
    }

    public func unsetEnvironmentVariable(_ key: String) {
        #if canImport(ios_system)
        guard !key.isEmpty else { return }
        let token = sessionToken
        Self.executionQueue.async {
            ios_switchSession(token)
            _ = ios_unsetenv(key)
        }
        #endif
    }

    public func registeredCommands() -> [String] {
        #if canImport(ios_system)
        Self.ensureRuntimeInitialized()
        if let arr = commandsAsArray() as? [String], !arr.isEmpty {
            return arr.sorted()
        }
        #endif
        return LocalUnixShellCore.bundledUnixCommands.sorted()
    }

    public func sendStdin(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        stateLock.lock()
        let fd = activeStdinWriteFD
        stateLock.unlock()
        guard fd >= 0 else { return }

        bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var total = 0
            while total < bytes.count {
                let written = Darwin.write(fd, base.advanced(by: total), bytes.count - total)
                if written > 0 {
                    total += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    public func sendEOF() {
        closeActiveStdinWriteFD()
    }

    public func interruptRunningCommand() {
        stateLock.lock()
        let wasRunning = runningFlag
        if wasRunning {
            interruptedFlag = true
        }
        stateLock.unlock()

        closeActiveStdinWriteFD()

        #if canImport(ios_system)
        if wasRunning {
            ios_kill()
        }
        #endif
    }

    public func execute(
        command: String,
        asPOSIXShellScript: Bool,
        workspaceRoot: URL,
        cwd: URL,
        allowedPaths: [String],
        env: [String: String],
        onOutput: @escaping @Sendable (String) -> Void
    ) async -> LocalUnixExecutionResult {
        #if canImport(ios_system)
        Self.ensureRuntimeInitialized()
        let effectiveCommand = asPOSIXShellScript
            ? LocalUnixShellCore.wrapForPOSIXShell(command)
            : command
        let canonicalRootPath = WorkspaceManager.canonicalPath(workspaceRoot)
        let targetCWD = cwd.standardizedFileURL
        let token = sessionToken

        return await withCheckedContinuation { continuation in
            Self.executionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: LocalUnixExecutionResult(exitCode: 1, updatedCWD: nil, interrupted: false))
                    return
                }

                var inFds: [Int32] = [-1, -1]
                var outFds: [Int32] = [-1, -1]
                var errFds: [Int32] = [-1, -1]

                guard Darwin.pipe(&inFds) == 0 else {
                    onOutput("\u{001B}[31m[unix] failed to allocate stdin pipe\u{001B}[0m\n")
                    continuation.resume(returning: LocalUnixExecutionResult(exitCode: 1, updatedCWD: nil, interrupted: false))
                    return
                }
                guard Darwin.pipe(&outFds) == 0 else {
                    Darwin.close(inFds[0]); Darwin.close(inFds[1])
                    onOutput("\u{001B}[31m[unix] failed to allocate stdout pipe\u{001B}[0m\n")
                    continuation.resume(returning: LocalUnixExecutionResult(exitCode: 1, updatedCWD: nil, interrupted: false))
                    return
                }
                guard Darwin.pipe(&errFds) == 0 else {
                    Darwin.close(inFds[0]); Darwin.close(inFds[1])
                    Darwin.close(outFds[0]); Darwin.close(outFds[1])
                    onOutput("\u{001B}[31m[unix] failed to allocate stderr pipe\u{001B}[0m\n")
                    continuation.resume(returning: LocalUnixExecutionResult(exitCode: 1, updatedCWD: nil, interrupted: false))
                    return
                }

                guard let inFile = fdopen(inFds[0], "r") else {
                    Darwin.close(inFds[0]); Darwin.close(inFds[1])
                    Darwin.close(outFds[0]); Darwin.close(outFds[1])
                    Darwin.close(errFds[0]); Darwin.close(errFds[1])
                    onOutput("\u{001B}[31m[unix] failed to open stdin stream\u{001B}[0m\n")
                    continuation.resume(returning: LocalUnixExecutionResult(exitCode: 1, updatedCWD: nil, interrupted: false))
                    return
                }
                guard let outFile = fdopen(outFds[1], "w") else {
                    fclose(inFile); Darwin.close(inFds[1])
                    Darwin.close(outFds[0]); Darwin.close(outFds[1])
                    Darwin.close(errFds[0]); Darwin.close(errFds[1])
                    onOutput("\u{001B}[31m[unix] failed to open stdout stream\u{001B}[0m\n")
                    continuation.resume(returning: LocalUnixExecutionResult(exitCode: 1, updatedCWD: nil, interrupted: false))
                    return
                }
                guard let errFile = fdopen(errFds[1], "w") else {
                    fclose(inFile); Darwin.close(inFds[1])
                    fclose(outFile); Darwin.close(outFds[0])
                    Darwin.close(errFds[0]); Darwin.close(errFds[1])
                    onOutput("\u{001B}[31m[unix] failed to open stderr stream\u{001B}[0m\n")
                    continuation.resume(returning: LocalUnixExecutionResult(exitCode: 1, updatedCWD: nil, interrupted: false))
                    return
                }

                // Disable output buffering so streaming commands appear immediately in SwiftTerm.
                setvbuf(outFile, nil, _IONBF, 0)
                setvbuf(errFile, nil, _IONBF, 0)

                // Ignore SIGPIPE on broken pipe writes when a command exits early.
                _ = fcntl(inFds[1], F_SETNOSIGPIPE, 1)

                self.stateLock.lock()
                self.activeStdinWriteFD = inFds[1]
                self.runningFlag = true
                self.interruptedFlag = false
                let cols = self.lastCols
                let rows = self.lastRows
                self.stateLock.unlock()

                let readGroup = DispatchGroup()
                let emitLock = NSLock()
                let safeEmit: @Sendable (String) -> Void = { chunk in
                    emitLock.lock()
                    onOutput(chunk)
                    emitLock.unlock()
                }

                let stdoutReadFD = outFds[0]
                readGroup.enter()
                Self.pipeReadQueue.async {
                    defer {
                        Darwin.close(stdoutReadFD)
                        readGroup.leave()
                    }
                    Self.drainPipeToCallback(fd: stdoutReadFD, emit: safeEmit)
                }

                let stderrReadFD = errFds[0]
                readGroup.enter()
                Self.pipeReadQueue.async {
                    defer {
                        Darwin.close(stderrReadFD)
                        readGroup.leave()
                    }
                    Self.drainPipeToCallback(fd: stderrReadFD, emit: safeEmit)
                }

                Self.configureSessionLocked(
                    token: token,
                    workspaceRootPath: canonicalRootPath,
                    cwd: targetCWD,
                    allowedPaths: allowedPaths,
                    env: env,
                    cols: cols,
                    rows: rows
                )
                ios_setStreams(inFile, outFile, errFile)

                let rawReturn = effectiveCommand.withCString { cStr in
                    ios_system(cStr)
                }
                let commandStatus = ios_getCommandStatus()
                let finalStatus = (commandStatus != 0) ? commandStatus : rawReturn

                fflush(outFile)
                fflush(errFile)
                // Reset session streams before closing pipe FILE* handles so ios_system never retains dangling pointers.
                ios_setStreams(Darwin.stdin, Darwin.stdout, Darwin.stderr)
                fclose(outFile)
                fclose(errFile)
                self.closeActiveStdinWriteFD()
                fclose(inFile)

                readGroup.wait()

                let updatedPath: String? = ios_getLogicalPWD(token)
                let updatedURL: URL? = updatedPath.flatMap { path in
                    path.isEmpty ? nil : URL(fileURLWithPath: path).standardizedFileURL
                }

                self.stateLock.lock()
                self.runningFlag = false
                let wasInterrupted = self.interruptedFlag
                self.interruptedFlag = false
                self.stateLock.unlock()

                continuation.resume(returning: LocalUnixExecutionResult(
                    exitCode: finalStatus,
                    updatedCWD: updatedURL,
                    interrupted: wasInterrupted
                ))
            }
        }
        #else
        onOutput("\u{001B}[33m[unix] ios_system runtime is only available on iOS builds.\u{001B}[0m\n")
        return LocalUnixExecutionResult(exitCode: 127, updatedCWD: nil, interrupted: false)
        #endif
    }

    private func currentCols() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lastCols
    }

    private func currentRows() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lastRows
    }

    private func closeActiveStdinWriteFD() {
        stateLock.lock()
        let fd = activeStdinWriteFD
        activeStdinWriteFD = -1
        stateLock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    private static func ensureRuntimeInitialized() {
        #if canImport(ios_system)
        initLock.lock()
        defer { initLock.unlock() }
        guard !hasInitializedRuntime else { return }
        sideLoading = false
        initializeEnvironment()
        hasInitializedRuntime = true
        #endif
    }

    #if canImport(ios_system)
    private static func configureSessionLocked(
        token: UnsafeMutableRawPointer,
        workspaceRootPath: String,
        cwd: URL,
        allowedPaths: [String],
        env: [String: String],
        cols: Int,
        rows: Int
    ) {
        ios_switchSession(token)
        ios_setWindowSize(Int32(cols), Int32(rows), token)

        // Guard against fixed-size PATH buffers inside ios_system.
        if workspaceRootPath.utf8.count < 960 {
            _ = ios_setMiniRoot(workspaceRootPath)
        }
        if !allowedPaths.isEmpty {
            _ = ios_setAllowedPaths(allowedPaths)
        }
        if cwd.path.utf8.count < 960 {
            ios_setDirectoryURL(cwd)
        }

        // Sync key environment variables into ios_system session.
        _ = ios_setenv("HOME", workspaceRootPath, 1)
        _ = ios_setenv("PWD", cwd.path, 1)
        _ = ios_setenv("TERM", "xterm-256color", 1)
        _ = ios_setenv("CLICOLOR", "1", 1)
        for (k, v) in env {
            guard !k.isEmpty, k != "HOME", k != "PWD" else { continue }
            _ = ios_setenv(k, v, 1)
        }
    }
    #endif

    private static func drainPipeToCallback(fd: Int32, emit: @Sendable (String) -> Void) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var pendingUTF8: [UInt8] = []

        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                pendingUTF8.append(contentsOf: buffer[0..<count])
                let (decoded, remainder) = decodeValidUTF8Prefix(pendingUTF8)
                pendingUTF8 = remainder
                if !decoded.isEmpty {
                    emit(decoded)
                }
            } else if count == 0 {
                break
            } else {
                if errno == EINTR { continue }
                break
            }
        }

        if !pendingUTF8.isEmpty {
            let tail = String(decoding: pendingUTF8, as: UTF8.self)
            if !tail.isEmpty {
                emit(tail)
            }
        }
    }

    /// Splits a byte buffer into a valid UTF-8 string prefix and at most 3 trailing incomplete sequence bytes.
    private static func decodeValidUTF8Prefix(_ bytes: [UInt8]) -> (String, [UInt8]) {
        guard !bytes.isEmpty else { return ("", []) }
        if let full = String(bytes: bytes, encoding: .utf8) {
            return (full, [])
        }
        // Check whether the last 1...3 bytes start an incomplete multi-byte UTF-8 character.
        let maxTrim = min(3, bytes.count)
        for trim in 1...maxTrim {
            let splitIndex = bytes.count - trim
            let lead = bytes[splitIndex]
            let isIncompleteLead = (lead & 0b1100_0000) == 0b1100_0000
            if isIncompleteLead {
                let prefixBytes = Array(bytes[0..<splitIndex])
                if let validPrefix = String(bytes: prefixBytes, encoding: .utf8) {
                    return (validPrefix, Array(bytes[splitIndex..<bytes.count]))
                }
            }
        }
        // Invalid UTF-8 bytes in the middle: decode lossily and clear buffer.
        return (String(decoding: bytes, as: UTF8.self), [])
    }
}
