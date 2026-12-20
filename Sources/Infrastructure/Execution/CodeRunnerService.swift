import Foundation
import CryptoKit
import Combine
import Darwin

private final class SQLiteCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

private enum CodeRunnerHTTPError: LocalizedError, Sendable {
    case blockedURL(String)
    case responseTooLarge(Int)

    var errorDescription: String? {
        switch self {
        case .blockedURL(let detail):
            return "Blocked unsafe runner URL or redirect (\(detail))."
        case .responseTooLarge(let limit):
            return "Runner response exceeds \(limit / (1024 * 1024)) MiB limit."
        }
    }
}

private final class CodeRunnerRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private enum WaiterInstallResult {
        case installed
        case alreadyFinished
        case cancelled
    }

    private let originalScheme: String
    private let originalHost: String
    private let originalPort: Int?
    private let pinnedHost: String?
    private let skipDNSValidationForTests: Bool

    private let stateLock = NSLock()
    private var _didBlockUnsafeTarget = false
    private var _didFinishMetrics = false
    private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

    var didBlockUnsafeTarget: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didBlockUnsafeTarget
    }

    private func markBlocked() {
        stateLock.lock()
        _didBlockUnsafeTarget = true
        stateLock.unlock()
    }

    private func hasFinishedMetrics() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _didFinishMetrics
    }

    private func installMetricsWaiter(_ continuation: CheckedContinuation<Bool, Never>) -> WaiterInstallResult {
        stateLock.lock()
        if _didFinishMetrics {
            stateLock.unlock()
            return .alreadyFinished
        }
        if Task.isCancelled {
            stateLock.unlock()
            return .cancelled
        }
        _metricsWaiters.append(continuation)
        stateLock.unlock()
        return .installed
    }

    private func markMetricsFinished() {
        stateLock.lock()
        _didFinishMetrics = true
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
    }

    private func drainMetricsWaiters() {
        stateLock.lock()
        let waiters = _metricsWaiters
        _metricsWaiters.removeAll()
        let finished = _didFinishMetrics
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: finished)
        }
    }

    func waitForMetricsIfNeeded(timeoutNanoseconds: UInt64 = 2_000_000_000) async -> Bool {
        if hasFinishedMetrics() { return true }
        if Task.isCancelled { return hasFinishedMetrics() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                switch installMetricsWaiter(continuation) {
                case .installed:
                    Task.detached(priority: .utility) { [weak self] in
                        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                        self?.drainMetricsWaiters()
                    }
                case .alreadyFinished:
                    continuation.resume(returning: true)
                case .cancelled:
                    continuation.resume(returning: false)
                }
            }
        } onCancel: {
            self.drainMetricsWaiters()
        }
    }

    private static func effectivePort(for url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    init(originalURL: URL, pinnedHost: String?, skipDNSValidationForTests: Bool = false) {
        self.originalScheme = originalURL.scheme?.lowercased() ?? ""
        self.originalHost = originalURL.host?.lowercased() ?? ""
        self.originalPort = Self.effectivePort(for: originalURL)
        self.pinnedHost = pinnedHost?.lowercased()
        self.skipDNSValidationForTests = skipDNSValidationForTests
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url,
              let targetScheme = targetURL.scheme?.lowercased(),
              (targetScheme == "https" || targetScheme == "http"),
              let targetHost = targetURL.host?.lowercased(),
              !targetHost.isEmpty else {
            markBlocked()
            completionHandler(nil)
            return
        }

        // Block HTTPS -> HTTP downgrade
        if originalScheme == "https" && targetScheme != "https" {
            markBlocked()
            completionHandler(nil)
            return
        }

        // For Tiers A/B (godbolt.org / wandbox.org), block redirects off the pinned host
        if let pinnedHost {
            guard CodeRunnerService.isSafePinnedPublicHTTPSURL(targetURL, expectedHost: pinnedHost),
                  skipDNSValidationForTests || CodeRunnerService.resolvedHostIsPublicIP(targetHost) else {
                markBlocked()
                completionHandler(nil)
                return
            }
        } else {
            // Custom VPS runner: block cloud metadata and link-local hosts/IPs (including DNS resolution)
            guard !CodeRunnerService.isMetadataOrLinkLocalHost(targetHost),
                  CodeRunnerService.resolvedHostIsNotMetadataOrLinkLocal(targetHost) else {
                markBlocked()
                completionHandler(nil)
                return
            }
        }

        var sanitized = request
        let targetPort = Self.effectivePort(for: targetURL)
        if targetScheme != originalScheme || targetHost != originalHost || targetPort != originalPort {
            let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
            let nextMethod = (request.httpMethod ?? "GET").uppercased()
            let isSafeRead = (origMethod == "GET" || origMethod == "HEAD") && (nextMethod == "GET" || nextMethod == "HEAD")
            if !isSafeRead || request.httpBody != nil || request.httpBodyStream != nil {
                markBlocked()
                completionHandler(nil)
                return
            }
            let sensitiveLower: Set<String> = ["authorization", "proxy-authorization", "cookie"]
            if let headers = sanitized.allHTTPHeaderFields {
                for key in headers.keys where sensitiveLower.contains(key.lowercased()) {
                    sanitized.setValue(nil, forHTTPHeaderField: key)
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        defer { markMetricsFinished() }
        var verifiedPeerCount = 0
        for tx in metrics.transactionMetrics {
            if !skipDNSValidationForTests && tx.resourceFetchType == .localCache {
                markBlocked()
                task.cancel()
                return
            }
            let remoteIP = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if remoteIP.isEmpty {
                if skipDNSValidationForTests {
                    continue
                }
                let isSyntheticUnconnected = (tx.resourceFetchType == .unknown)
                    && tx.connectStartDate == nil
                    && tx.domainLookupStartDate == nil
                    && tx.response == nil
                if isSyntheticUnconnected {
                    continue
                }
                markBlocked()
                task.cancel()
                return
            }
            if pinnedHost != nil {
                guard CodeRunnerService.isPublicRemoteIPAddress(remoteIP) else {
                    markBlocked()
                    task.cancel()
                    return
                }
            } else if CodeRunnerService.isMetadataOrLinkLocalHost(remoteIP) {
                markBlocked()
                task.cancel()
                return
            }
            verifiedPeerCount += 1
        }
        if !skipDNSValidationForTests && verifiedPeerCount == 0 {
            markBlocked()
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        drainMetricsWaiters()
    }
}

@MainActor
public final class CodeRunnerService: ObservableObject {
    @Published public var consoleOutput: String = "Ready. Tap Run to execute any file without configuring PATH or compilers.\n"
    @Published public var stdinInput: String = ""
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var lastExecutionFailed: Bool = false
    @Published public private(set) var lastErrorSummary: String = ""
    @Published public var shellHistory: [String] = [
        "3012 Local Workspace Shell v1.0 — type 'help' for commands."
    ]
    @Published public private(set) var currentShellDirectory: URL?

    // Optional User VPS Runner Endpoint (Zero-Config Remote Compile Server)
    @Published public var vpsEndpointURL: String {
        didSet { UserDefaults.standard.set(vpsEndpointURL, forKey: "3012.vpsEndpointURL") }
    }
    @Published public var vpsAuthToken: String {
        didSet {
            if vpsAuthToken.isEmpty {
                KeychainVault.delete(forKey: "3012.vpsAuthToken")
            } else {
                KeychainVault.saveString(vpsAuthToken, forKey: "3012.vpsAuthToken")
            }
        }
    }

    private struct CachedExecutionResult {
        let output: String
        let backend: String
        let failed: Bool
        let timestamp: Date
    }
    private var executionCache: [String: CachedExecutionResult] = [:]
    private var localJavaScript: InterruptibleJavaScriptRuntime?
    @Published public private(set) var canStopLocalJavaScript = false
    @Published public private(set) var isStopping = false
    @Published public private(set) var stopActionTitle = "Stop"
    private var foregroundTask: Task<(output: String, failed: Bool, durationMs: Int, backend: String), Never>?
    public var canStopExecution: Bool { foregroundTask != nil || canStopLocalJavaScript }

    public init() {
        self.vpsEndpointURL = UserDefaults.standard.string(forKey: "3012.vpsEndpointURL") ?? ""
        let keychainToken = KeychainVault.loadString(forKey: "3012.vpsAuthToken") ?? ""
        if keychainToken.isEmpty,
           let legacyToken = UserDefaults.standard.string(forKey: "3012.vpsAuthToken"),
           !legacyToken.isEmpty {
            KeychainVault.saveString(legacyToken, forKey: "3012.vpsAuthToken")
            UserDefaults.standard.removeObject(forKey: "3012.vpsAuthToken")
            self.vpsAuthToken = legacyToken
        } else {
            UserDefaults.standard.removeObject(forKey: "3012.vpsAuthToken")
            self.vpsAuthToken = keychainToken
        }
    }

    public static let vpsBootstrapCommand: String = """
    sudo apt-get update && sudo apt-get install -y build-essential gcc g++ gdb clang clangd cmake python3 python3-pip python3-venv nodejs npm git ripgrep && echo "[OK] 3012 VPS Toolchain Installed"
    """

    public func runCode(
        code: String,
        language: CodeLanguage,
        fileName: String,
        sshService: SSHWorkspaceService? = nil,
        projectRoot: URL? = nil,
        entryPath: String? = nil,
        bypassCache: Bool = true
    ) async {
        guard !isRunning else { return }
        isRunning = true
        let startTime = Date()
        consoleOutput = "[Run] \(entryPath ?? fileName) (\(language.rawValue))...\n"
        lastExecutionFailed = false
        lastErrorSummary = ""

        defer {
            foregroundTask = nil
            isStopping = false
            isRunning = false
        }

        stopActionTitle = (sshService?.isConnected == true || language == .javascript || language == .sql) ? "Stop" : "Cancel request"
        let task = Task { @MainActor in await self.executeCodeSnapshot(
            code: code,
            language: language,
            fileName: fileName,
            stdin: stdinInput,
            sshService: sshService,
            projectRoot: projectRoot,
            entryPath: entryPath,
            bypassCache: bypassCache
        ) }
        foregroundTask = task
        let res = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
        let elapsed = max(res.durationMs, Int(Date().timeIntervalSince(startTime) * 1000))
        lastExecutionFailed = res.failed
        lastErrorSummary = res.failed ? String(res.output.prefix(600)) : ""
        var hint = ""
        if res.failed && language == .python && res.output.contains("ModuleNotFoundError") {
            hint = "\n\n" + L10n.tr("Thiếu module Python. Kiểm tra requirements.txt, thư mục dự án và môi trường đã chọn. Dùng SSH với môi trường ảo nếu cần thư viện ngoài.", "Missing Python module. Check requirements.txt, project paths and the selected runtime. For third-party packages use an SSH virtual environment.")
            if res.output.contains("No module named 'telebot'") { hint += "\ntelebot → pyTelegramBotAPI" }
        } else if res.failed && language == .lua {
            hint = "\n\n" + L10n.tr("Kiểm tra Lua, đường dẫn require và các module. Luau cần trình chạy riêng.", "Check Lua, require paths and modules. Luau requires a separate runtime.")
        }
        consoleOutput += res.output + hint + "\n\n[Done in \(elapsed) ms — \(res.backend)]"
    }

    public func executeCodeSnapshot(
        code: String,
        language: CodeLanguage,
        fileName: String = "main",
        stdin: String,
        sshService: SSHWorkspaceService? = nil,
        projectRoot: URL? = nil,
        entryPath: String? = nil,
        bypassCache: Bool = false
    ) async -> (output: String, failed: Bool, durationMs: Int, backend: String) {
        let startTime = Date()

        let cancelled = (output: "[Request cancelled — remote HTTP execution cannot be confirmed stopped. No fallback started.]", failed: true, durationMs: 0, backend: "Cancelled")
        guard !Task.isCancelled else { return ("[Cancelled before execution]", true, 0, "Cancelled") }
        // 0. SSH VPS if connected
        if let reason = RuntimeRunPlan.unsupportedPythonDocument(entryPath ?? fileName) {
            return ("[Runtime Error] " + reason, true, 0, "Unsupported document")
        }
        if let ssh = sshService, ssh.isConnected {
            let effectiveEntry = entryPath ?? fileName
            let effectiveRoot: URL?
            if let projectRoot {
                if entryPath != nil {
                    effectiveRoot = projectRoot
                } else if let candidate = try? ProjectFileAccess.target(effectiveEntry, root: projectRoot) {
                    effectiveRoot = FileManager.default.fileExists(atPath: candidate.path) ? projectRoot : nil
                } else {
                    effectiveRoot = nil
                }
            } else {
                effectiveRoot = nil
            }
            let result = await ssh.executeProjectSnapshot(code: code, language: language, root: effectiveRoot,
                                                          entry: effectiveEntry, stdin: stdin)
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            return (result.output, result.exitCode != 0, elapsed, "SSH VPS: \(ssh.connectedProfile?.host ?? "Remote")")
        }

        // 1. Interruptible local JavaScript (off MainActor)
        if language == .javascript {
            let jsResult = await executeJavaScriptOffMainActor(code, root: projectRoot, entry: entryPath ?? fileName)
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            return (jsResult.output, jsResult.failed, elapsed, "Local QuickJS")
        }

        // 1.5 Offline native SQLite3 execution (zero JIT, zero network, interruptible on Stop)
        if language == .sql {
            let dbPath = Self.resolveWorkspaceSQLitePath(projectRoot: projectRoot) ?? ":memory:"
            let cancelFlag = SQLiteCancellationFlag()
            let sqlTask = Task.detached(priority: .userInitiated) {
                SQLiteRunnerCore.execute(
                    sql: code,
                    databasePath: dbPath,
                    isCancelled: { cancelFlag.isCancelled() }
                )
            }
            let sqlResult = await withTaskCancellationHandler {
                await sqlTask.value
            } onCancel: {
                cancelFlag.cancel()
                sqlTask.cancel()
            }
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            let dbLabel = dbPath == ":memory:" ? ":memory:" : URL(fileURLWithPath: dbPath).lastPathComponent
            if Task.isCancelled || cancelFlag.isCancelled() {
                return ("[Cancelled] Local SQLite3 execution stopped.", true, elapsed, "Cancelled")
            }
            return (sqlResult.output, sqlResult.failed, elapsed, "Local SQLite3 (\(dbLabel))")
        }

        if language == .lua && (entryPath ?? fileName).lowercased().hasSuffix(".luau") && vpsEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (L10n.tr("Dùng máy SSH có Luau để chạy tệp này.", "Connect to an SSH host with Luau to run this file."), true, 0, "Luau")
        }

        // 2. Private VPS Runner URL
        let trimmedVPS = vpsEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedVPS.isEmpty {
            let vpsResult = await executeOnCustomVPS(endpoint: trimmedVPS, code: code, language: language, fileName: fileName, stdin: stdin)
            guard !Task.isCancelled else { return cancelled }
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            return (vpsResult.output, vpsResult.failed, elapsed, "Remote VPS")
        }

        // 3. SHA-256 Instant Cache hit for identical code+stdin
        let cacheKey = Self.computeCacheKey(language: language, code: code, stdin: stdin)
        if !bypassCache, let cached = executionCache[cacheKey], Date().timeIntervalSince(cached.timestamp) < 300 {
            return (cached.output, cached.failed, 0, "\(cached.backend) [Cached]")
        }

        // 4. Tier A: Fast Godbolt Compiler Explorer (~1.3s Python, ~2.0s C++20 -O1, zero pid1 bug)
        if let fastResult = await executeViaFastGodbolt(language: language, code: code, stdin: stdin) {
            guard !Task.isCancelled else { return cancelled }
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            if !fastResult.failed { storeCache(key: cacheKey, output: fastResult.output, backend: fastResult.backend, failed: false) }
            return (fastResult.output, fastResult.failed, elapsed, fastResult.backend)
        }

        guard !Task.isCancelled else { return cancelled }
        // 5. Tier B: Wandbox Pinned Stable Compilers (zero broken '-head' images)
        if let compilerName = wandboxCompiler(for: language) {
            let result = await executeViaZeroConfigSandbox(compiler: compilerName, code: code, stdin: stdin)
            guard !Task.isCancelled else { return cancelled }
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            if !result.failed && !result.output.hasPrefix("[Network Error]") {
                storeCache(key: cacheKey, output: result.output, backend: "Zero-Config: \(compilerName)", failed: result.failed)
            }
            return (result.output, result.failed, elapsed, "Zero-Config: \(compilerName)")
        }

        return (
            "[Runtime Error] No executable backend is configured for \(language.rawValue). Use Live Preview for web/markup, or connect a VPS with the appropriate runtime/build command.",
            true,
            0,
            "Static Preview"
        )
    }

    private func storeCache(key: String, output: String, backend: String, failed: Bool) {
        if executionCache.count >= 32 {
            if let oldest = executionCache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
                executionCache.removeValue(forKey: oldest)
            }
        }
        executionCache[key] = CachedExecutionResult(output: output, backend: backend, failed: failed, timestamp: Date())
    }

    private static func resolveWorkspaceSQLitePath(projectRoot: URL?) -> String? {
        guard let root = projectRoot,
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: root,
                  includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                  options: [.skipsHiddenFiles]
              ) else { return nil }
        let dbExts: Set<String> = ["sqlite", "sqlite3", "db"]
        if let found = entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            .first(where: { candidate in
                guard dbExts.contains(candidate.pathExtension.lowercased()) else { return false }
                var st = Darwin.stat()
                guard Darwin.lstat(candidate.path, &st) == 0 else { return false }
                return (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
            }) {
            return found.path
        }
        return nil
    }

    private static func computeCacheKey(language: CodeLanguage, code: String, stdin: String) -> String {
        let material = "\(language.rawValue)|\(stdin)|\(code)"
        let digest = SHA256.hash(data: Data(material.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func detectErrorInOutput(_ output: String) -> Bool {
        let low = output.lowercased()
        if low.contains("[compiler diagnostics]")
            || low.contains("[runtime error]")
            || low.contains("[js exception]")
            || low.contains("[network error]")
            || low.contains("traceback (most recent call last)") {
            return true
        }
        if let range = low.range(of: "[exit code:") {
            let tail = low[range.upperBound...]
            if let close = tail.firstIndex(of: "]") {
                let codeStr = tail[..<close].trimmingCharacters(in: .whitespaces)
                return codeStr != "0"
            }
        }
        return false
    }

    private nonisolated static let maxRunnerResponseBytes = 2 * 1024 * 1024

    fileprivate nonisolated static func isMetadataOrLinkLocalIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return true }
        if bytes.allSatisfy({ $0 == 0 }) { return true }
        // Link-local fe80::/10
        if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
        // AWS IMDSv2 IPv6 fd00:ec2::254
        if bytes[0] == 0xfd && bytes[1] == 0x00 && bytes[2] == 0x0e && bytes[3] == 0xc2
            && bytes[4] == 0 && bytes[5] == 0 && bytes[6] == 0 && bytes[7] == 0
            && bytes[8] == 0 && bytes[9] == 0 && bytes[10] == 0 && bytes[11] == 0
            && bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0x02 && bytes[15] == 0x54 {
            return true
        }
        // NAT64 local-use 64:ff9b:1::/48 (RFC 8215)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b
            && bytes[4] == 0x00 && bytes[5] == 0x01 {
            return true
        }
        // IPv4-mapped ::ffff:a.b.c.d, SIIT ::ffff:0:0:0/96, IPv4-compatible ::a.b.c.d, and NAT64 64:ff9b::/96
        let isV4Mapped = bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff
        let isSIIT = bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xff && bytes[9] == 0xff
            && bytes[10] == 0 && bytes[11] == 0
        let isV4Compat = bytes[0..<12].allSatisfy({ $0 == 0 })
        let isNAT64 = bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b
            && bytes[4..<12].allSatisfy({ $0 == 0 })
        if isV4Mapped || isSIIT || isV4Compat || isNAT64 {
            let a = bytes[12]
            let b = bytes[13]
            let c = bytes[14]
            let d = bytes[15]
            if a == 0 || (a == 169 && b == 254) || (a == 100 && b == 100 && c == 100 && d == 200) { return true }
        }
        // 6to4 2002::/16 (embedded IPv4 in bytes 2...5)
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let a = bytes[2]
            let b = bytes[3]
            let c = bytes[4]
            let d = bytes[5]
            if a == 0 || (a == 169 && b == 254) || (a == 100 && b == 100 && c == 100 && d == 200) { return true }
        }
        return false
    }

    fileprivate nonisolated static func isMetadataOrLinkLocalHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let pct = host.firstIndex(of: "%") {
            host = String(host[..<pct])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return true }

        let blockedExact: Set<String> = [
            "metadata",
            "metadata.google.internal",
            "metadata.goog",
            "instance-data",
            "169.254.169.254",
            "100.100.100.200",
            "fd00:ec2::254"
        ]
        if blockedExact.contains(host) || host.hasSuffix(".metadata.google.internal") || host.hasSuffix(".metadata.goog") {
            return true
        }
        if host.contains(":") {
            var addr6 = in6_addr()
            if Darwin.inet_pton(AF_INET6, host, &addr6) == 1 {
                return isMetadataOrLinkLocalIPv6(addr6)
            }
            return true
        }

        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let looksNumeric = !parts.isEmpty && parts.allSatisfy { part in
            if part.isEmpty { return true }
            if part.hasPrefix("0x") {
                let hex = part.dropFirst(2)
                return !hex.isEmpty && hex.allSatisfy(\.isHexDigit)
            }
            return part.allSatisfy(\.isNumber)
        }
        if looksNumeric {
            guard parts.count == 4 else { return true }
            var octets: [UInt8] = []
            octets.reserveCapacity(4)
            for p in parts {
                if p.count > 1 && p.hasPrefix("0") { return true }
                guard let val = UInt8(p) else { return true }
                octets.append(val)
            }
            return octets[0] == 0
                || (octets[0] == 169 && octets[1] == 254)
                || (octets[0] == 100 && octets[1] == 100 && octets[2] == 100 && octets[3] == 200)
        }
        return false
    }

    fileprivate nonisolated static func resolvedHostIsNotMetadataOrLinkLocal(_ host: String) -> Bool {
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        guard !cleanHost.isEmpty else { return false }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(cleanHost, nil, &hints, &resultPtr)
        guard status == 0, let first = resultPtr else {
            // Let URLSession report genuine offline/DNS failure when unresolved
            return true
        }
        defer { Darwin.freeaddrinfo(first) }

        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            cursor = current.pointee.ai_next
            guard let sa = current.pointee.ai_addr else { continue }
            if current.pointee.ai_family == AF_INET,
               Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                var sin = sockaddr_in()
                Darwin.memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                var addr = sin.sin_addr
                let bytes = withUnsafeBytes(of: &addr) { Array($0) }
                if bytes.count == 4
                    && (bytes[0] == 0
                        || (bytes[0] == 169 && bytes[1] == 254)
                        || (bytes[0] == 100 && bytes[1] == 100 && bytes[2] == 100 && bytes[3] == 200)) {
                    return false
                }
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                if isMetadataOrLinkLocalIPv6(sin6.sin6_addr) {
                    return false
                }
            }
        }
        return true
    }

    fileprivate nonisolated static func isPublicIPv4(_ addr: in_addr) -> Bool {
        let ip = UInt32(bigEndian: addr.s_addr)
        let b0 = (ip >> 24) & 0xFF
        let b1 = (ip >> 16) & 0xFF
        let b2 = (ip >> 8) & 0xFF
        if b0 == 0 { return false } // 0.0.0.0/8
        if b0 == 10 { return false } // 10.0.0.0/8
        if b0 == 100 && (b1 & 0xC0) == 64 { return false } // 100.64.0.0/10 CGNAT / metadata
        if b0 == 127 { return false } // 127.0.0.0/8 loopback
        if b0 == 169 && b1 == 254 { return false } // 169.254.0.0/16 link-local / IMDS
        if b0 == 172 && (b1 & 0xF0) == 16 { return false } // 172.16.0.0/12
        if b0 == 192 && b1 == 0 && b2 == 0 { return false } // 192.0.0.0/24
        if b0 == 192 && b1 == 0 && b2 == 2 { return false } // 192.0.2.0/24
        if b0 == 192 && b1 == 168 { return false } // 192.168.0.0/16
        if b0 == 198 && (b1 == 18 || b1 == 19) { return false } // 198.18.0.0/15
        if b0 == 198 && b1 == 51 && b2 == 100 { return false } // 198.51.100.0/24
        if b0 == 203 && b1 == 0 && b2 == 113 { return false } // 203.0.113.0/24
        if b0 >= 224 { return false } // multicast & reserved
        return true
    }

    fileprivate nonisolated static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return false }
        if bytes.allSatisfy({ $0 == 0 }) { return false } // ::
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false } // ::1
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0..<8].allSatisfy({ $0 == 0 }) && bytes[8] == 0xFF && bytes[9] == 0xFF
            && bytes[10] == 0 && bytes[11] == 0 {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return false } // deprecated IPv4-compatible
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B
            && bytes[4..<12].allSatisfy({ $0 == 0 }) {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B
            && bytes[4] == 0x00 && bytes[5] == 0x01 {
            return false // 64:ff9b:1::/48 local-use NAT64
        }
        if bytes[0] == 0x20 && bytes[1] == 0x02 { // 6to4 2002::/16
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isPublicIPv4(in_addr(s_addr: v4.bigEndian))
        }
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00 { return false } // Teredo
        if (bytes[0] & 0xFE) == 0xFC { return false } // fc00::/7 ULA (includes fd00:ec2::254)
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false } // fe80::/10 link-local
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return false } // fec0::/10 site-local
        if bytes[0] == 0xFF { return false } // ff00::/8 multicast
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false } // 2001:db8::/32
        if bytes[0] == 0x01 && bytes[1] == 0x00 && bytes[2..<8].allSatisfy({ $0 == 0 }) { return false } // 100::/64
        return true
    }

    fileprivate nonisolated static func isPublicRemoteIPAddress(_ rawIP: String) -> Bool {
        var clean = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("[") && clean.hasSuffix("]") {
            clean = String(clean.dropFirst().dropLast())
        }
        if let pct = clean.firstIndex(of: "%") {
            clean = String(clean[..<pct])
        }
        guard !clean.isEmpty else { return false }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, clean, &addr4) == 1 {
            return isPublicIPv4(addr4)
        }
        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, clean, &addr6) == 1 {
            return isPublicIPv6(addr6)
        }
        return false
    }

    fileprivate nonisolated static func resolvedHostIsPublicIP(_ host: String) -> Bool {
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        guard !cleanHost.isEmpty else { return false }

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var resultPtr: UnsafeMutablePointer<addrinfo>? = nil
        let status = Darwin.getaddrinfo(cleanHost, "443", &hints, &resultPtr)
        guard status == 0, let first = resultPtr else { return false }
        defer { Darwin.freeaddrinfo(first) }

        var resolvedCount = 0
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            cursor = current.pointee.ai_next
            guard let sa = current.pointee.ai_addr else { return false }
            if current.pointee.ai_family == AF_INET,
               Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                var sin = sockaddr_in()
                Darwin.memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                guard isPublicIPv4(sin.sin_addr) else { return false }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                guard isPublicIPv6(sin6.sin6_addr) else { return false }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }

    private final class RunnerTestProtocolBox: @unchecked Sendable {
        private let lock = NSLock()
        private var classes: [AnyClass] = []

        func set(_ newClasses: [AnyClass]) {
            lock.lock()
            classes = newClasses
            lock.unlock()
        }

        func current() -> [AnyClass] {
            lock.lock()
            defer { lock.unlock() }
            return classes
        }
    }

    private nonisolated static let testProtocolBox = RunnerTestProtocolBox()

    nonisolated static func setTestURLProtocolClasses(_ classes: [AnyClass]) {
        testProtocolBox.set(classes)
    }

    fileprivate nonisolated static func isSafePinnedPublicHTTPSURL(_ url: URL, expectedHost: String) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty,
              host == expectedHost.lowercased(),
              url.port == nil || url.port == 443,
              url.user == nil,
              url.password == nil,
              !url.absoluteString.contains("\\"),
              !isMetadataOrLinkLocalHost(host) else {
            return false
        }
        return true
    }

    private nonisolated static func performBoundedRunnerRequest(
        _ request: URLRequest,
        pinnedHost: String?,
        maxBytes: Int = maxRunnerResponseBytes
    ) async throws -> (Data, URLResponse) {
        guard let initialURL = request.url,
              let scheme = initialURL.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = initialURL.host?.lowercased(),
              !host.isEmpty else {
            throw CodeRunnerHTTPError.blockedURL("invalid URL")
        }

        let injectedProtocols = testProtocolBox.current()

        if let pinnedHost {
            guard isSafePinnedPublicHTTPSURL(initialURL, expectedHost: pinnedHost) else {
                throw CodeRunnerHTTPError.blockedURL(host)
            }
            if injectedProtocols.isEmpty {
                let dnsPublic = await Task.detached(priority: .userInitiated) {
                    CodeRunnerService.resolvedHostIsPublicIP(host)
                }.value
                guard dnsPublic else {
                    throw CodeRunnerHTTPError.blockedURL(host)
                }
            }
        } else {
            guard !isMetadataOrLinkLocalHost(host) else {
                throw CodeRunnerHTTPError.blockedURL(host)
            }
            if injectedProtocols.isEmpty {
                let dnsSafe = await Task.detached(priority: .userInitiated) {
                    CodeRunnerService.resolvedHostIsNotMetadataOrLinkLocal(host)
                }.value
                guard dnsSafe else {
                    throw CodeRunnerHTTPError.blockedURL(host)
                }
            }
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = max(10, request.timeoutInterval)
        cfg.timeoutIntervalForResource = max(20, request.timeoutInterval + 10)
        if !injectedProtocols.isEmpty {
            cfg.protocolClasses = injectedProtocols + (cfg.protocolClasses ?? [])
        }

        let delegate = CodeRunnerRedirectDelegate(
            originalURL: initialURL,
            pinnedHost: pinnedHost,
            skipDNSValidationForTests: !injectedProtocols.isEmpty
        )
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (asyncBytes, response) = try await session.bytes(for: request)
        if delegate.didBlockUnsafeTarget {
            throw CodeRunnerHTTPError.blockedURL("redirect or remote IP")
        }
        if let finalURL = response.url, let finalHost = finalURL.host?.lowercased() {
            let finalScheme = finalURL.scheme?.lowercased() ?? ""
            if scheme == "https" && finalScheme != "https" {
                throw CodeRunnerHTTPError.blockedURL("https downgrade")
            }
            if let pinnedHost, finalHost != pinnedHost.lowercased() {
                throw CodeRunnerHTTPError.blockedURL(finalHost)
            }
            if isMetadataOrLinkLocalHost(finalHost) {
                throw CodeRunnerHTTPError.blockedURL(finalHost)
            }
        }
        if response.expectedContentLength > Int64(maxBytes) {
            throw CodeRunnerHTTPError.responseTooLarge(maxBytes)
        }

        var data = Data()
        if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxBytes) {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in asyncBytes {
            try Task.checkCancellation()
            if data.count >= maxBytes {
                throw CodeRunnerHTTPError.responseTooLarge(maxBytes)
            }
            data.append(byte)
        }
        if injectedProtocols.isEmpty {
            try Task.checkCancellation()
            let metricsOK = await delegate.waitForMetricsIfNeeded()
            if !metricsOK || delegate.didBlockUnsafeTarget {
                throw CodeRunnerHTTPError.blockedURL("remote IP")
            }
        } else if delegate.didBlockUnsafeTarget {
            throw CodeRunnerHTTPError.blockedURL("remote IP")
        }
        return (data, response)
    }

    private func executeViaFastGodbolt(language: CodeLanguage, code: String, stdin: String) async -> (output: String, failed: Bool, backend: String)? {
        let compilerID: String
        let userArgs: String
        switch language {
        case .cpp:
            compilerID = "g132"
            userArgs = "-std=c++20 -O1"
        case .python:
            compilerID = "python312"
            userArgs = ""
        default:
            return nil
        }

        guard let url = URL(string: "https://godbolt.org/api/compiler/\(compilerID)/compile") else { return nil }
        let payload: [String: Any] = [
            "source": code,
            "options": [
                "userArguments": userArgs,
                "compilerOptions": ["executorRequest": true],
                "filters": ["execute": true],
                "executeParameters": ["args": [], "stdin": stdin]
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("3012-Mobile-IDE/5.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        let unconfirmed = (output: "[Execution unconfirmed] Compiler request failed or timed out. No fallback started; the server may still be executing.", failed: true, backend: "Fast Engine (\(compilerID))")
        do {
            let (data, response) = try await Self.performBoundedRunnerRequest(req, pinnedHost: "godbolt.org")
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return unconfirmed
            }

            func flattenText(_ items: [[String: Any]]?) -> String {
                (items ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            }

            let buildRes = json["buildResult"] as? [String: Any]
            let buildCode = RunnerResponse.code(buildRes?["code"]) ?? 0
            let compErr = flattenText(buildRes?["stderr"] as? [[String: Any]])
            let execStdout = flattenText(json["stdout"] as? [[String: Any]])
            let execStderr = flattenText(json["stderr"] as? [[String: Any]])
            guard let exitCode = RunnerResponse.code(json["code"]) else { return unconfirmed }

            // Check that execution actually ran if required
            if let didExecute = json["didExecute"] as? Bool, !didExecute, buildCode == 0 {
                return unconfirmed
            }

            var pieces: [String] = []
            if !compErr.isEmpty {
                pieces.append("[Compiler Diagnostics]\n" + compErr)
            }
            if !execStdout.isEmpty {
                pieces.append(execStdout)
            }
            if !execStderr.isEmpty {
                pieces.append("[Runtime Error]\n" + execStderr)
            }
            if buildCode != 0 || exitCode != 0 {
                let codeNum = buildCode != 0 ? buildCode : exitCode
                pieces.append("[Exit code: \(codeNum)]")
            }
            let outText = pieces.isEmpty ? "(Program exited with 0 — no output)" : pieces.joined(separator: "\n")
            let failed = (buildCode != 0 || exitCode != 0 || json["timedOut"] as? Bool == true)
            return (outText, failed, "Fast Engine (\(compilerID))")
        } catch let urlErr as URLError {
            let offlineCodes: Set<URLError.Code> = [
                .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed,
                .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff
            ]
            if offlineCodes.contains(urlErr.code) {
                return ("[Network Error] Fast compiler unreachable (\(urlErr.localizedDescription)). Check internet connection or configure your VPS.", true, "Fast Engine (\(compilerID))")
            }
            return unconfirmed
        } catch {
            return unconfirmed
        }
    }

    public func stopExecution() {
        guard canStopExecution, !isStopping else { return }
        isStopping = true
        foregroundTask?.cancel()
        localJavaScript?.close()
        // Keep isRunning until SSH cleanup acknowledgment / local VM disposal.
    }

    public func stopLocalJavaScript() {
        guard let localJavaScript else { return }
        localJavaScript.close()
        // isRunning stays true until the worker confirms the VM is freed.
    }

    private func executeJavaScriptOffMainActor(_ script: String, root: URL?, entry: String) async -> (output: String, failed: Bool) {
        guard localJavaScript == nil else { return ("[Local JavaScript Busy] Wait for the current VM to finish stopping.", true) }
        guard script.utf8.count <= 1_048_576,
              let loaderURL = Bundle.main.url(forResource: "commonjs_loader", withExtension: "js"),
              let loader = try? String(contentsOf: loaderURL, encoding: .utf8) else {
            return ("[Runtime Error] Script exceeds 1 MiB or CommonJS loader is missing.", true)
        }
        let runtime = InterruptibleJavaScriptRuntime(root: root)
        localJavaScript = runtime
        canStopLocalJavaScript = true
        defer { localJavaScript = nil; canStopLocalJavaScript = false; if foregroundTask == nil { isStopping = false } }
        let invoke = "__3012RunCommonJS(" + InterruptibleJavaScriptRuntime.literal(script) + "," + InterruptibleJavaScriptRuntime.literal(entry) + ");"
        let result = await runtime.execute([InterruptibleJavaScriptRuntime.bootstrap, loader, invoke])
        let output = runtime.drainOutput()
        let combined = [output, result.message].filter { !$0.isEmpty }.joined(separator: "\n")
        return (combined.isEmpty ? "(No console output)" : combined, result.failed || runtime.hadConsoleError)
    }

    private func wandboxCompiler(for language: CodeLanguage) -> String? {
        switch language {
        case .cpp: return "gcc-13.2.0"
        case .c: return "gcc-13.2.0-c"
        case .objectiveC: return nil // C compilers cannot compile Objective-C/Foundation correctly.
        case .csharp: return "mono-6.12.0.199"
        case .go: return "go-1.23.2"
        case .rust: return "rust-1.82.0"
        case .zig: return "zig-0.13.0"
        case .dlang: return "dmd-2.109.1"
        case .nim: return "nim-2.2.10"
        case .crystal: return "crystal-1.13.3"
        case .java: return "openjdk-jdk-22+36"
        case .scala: return "scala-3.5.1"
        case .groovy: return "groovy-4.0.23"
        case .python: return "cpython-3.12.7"
        case .swift: return "swift-6.0.1"
        case .typescript, .tsx: return "typescript-5.6.2"
        case .php: return "php-8.3.12"
        case .ruby: return "ruby-4.0.2"
        case .perl: return "perl-5.44.0"
        case .lua: return "lua-5.4.7"
        case .r: return "r-4.4.1"
        case .julia: return "julia-1.10.5"
        case .elixir: return "elixir-1.17.3"
        case .erlang: return "erlang-27.1"
        case .haskell: return "ghc-9.10.1"
        case .ocaml: return "ocaml-5.2.0"
        case .lisp: return "clisp-2.49"
        case .pascal: return "fpc-3.2.2"
        case .sql: return "sqlite-3.46.1"
        case .shell: return "bash"
        case .fish: return nil
        default: return nil
        }
    }

    private func executeViaZeroConfigSandbox(compiler: String, code: String, stdin: String) async -> (output: String, failed: Bool) {
        guard let url = URL(string: "https://wandbox.org/api/compile.json") else {
            return ("Invalid compiler URL.", true)
        }
        var payload: [String: Any] = [
            "compiler": compiler,
            "code": code,
            "stdin": stdin
        ]
        if compiler == "gcc-13.2.0" || compiler == "gcc-head" {
            payload["options"] = "warning,gnu++20"
            payload["compiler-option-raw"] = "-O1"
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("3012-Mobile-IDE/5.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, response) = try await Self.performBoundedRunnerRequest(req, pinnedHost: "wandbox.org")
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ("[Runtime Error] Compiler service returned an invalid response (HTTP \(status)).", true)
            }
            return RunnerResponse.wandbox(json, httpStatus: status)
        } catch {
            return ("[Network Error] Could not reach Zero-Config Compiler (\(error.localizedDescription)). Configure your VPS or check internet connection.", true)
        }
    }

    private func executeOnCustomVPS(endpoint: String, code: String, language: CodeLanguage, fileName: String, stdin: String) async -> (output: String, failed: Bool) {
        guard let url = URL(string: endpoint),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty,
              !Self.isMetadataOrLinkLocalHost(host) else {
            return ("[Runtime Error] Invalid or blocked private runner URL.", true)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !vpsAuthToken.isEmpty {
            req.setValue("Bearer \(vpsAuthToken)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = [
            "language": language.rawValue,
            "filename": fileName,
            "code": code,
            "stdin": stdin
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await Self.performBoundedRunnerRequest(req, pinnedHost: nil)
            return RunnerResponse.custom(data, httpStatus: (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            return ("[Network Error] Private runner failed: \(error.localizedDescription). Source was not sent to another backend.", true)
        }
    }

    // MARK: - Local Workspace Shell
    private static func resolveSafeShellTarget(
        _ rawArg: String,
        cwd: URL,
        workspaceRoot: URL,
        allowRoot: Bool
    ) -> URL? {
        let trimmed = rawArg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0"), !trimmed.contains("\\") else { return nil }
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let rootCanonURL = URL(fileURLWithPath: rootCanon, isDirectory: true)
        let rawRootStd = workspaceRoot.standardizedFileURL.path
        let rawRootPrefix = rawRootStd == "/" ? "/" : rawRootStd + "/"

        let cwdCanon = WorkspaceManager.canonicalPath(cwd)
        guard cwdCanon == rootCanon || cwdCanon.hasPrefix(rootPrefix) else { return nil }
        let cwdCanonURL = URL(fileURLWithPath: cwdCanon, isDirectory: true)

        let logicalURL: URL
        if trimmed == "~" || trimmed == "/" {
            logicalURL = rootCanonURL
        } else if trimmed.hasPrefix("~/") {
            logicalURL = rootCanonURL.appendingPathComponent(String(trimmed.dropFirst(2))).standardizedFileURL
        } else if trimmed.hasPrefix("/") {
            let absStd = URL(fileURLWithPath: trimmed).standardizedFileURL.path
            if absStd == rootCanon || absStd.hasPrefix(rootPrefix) {
                logicalURL = URL(fileURLWithPath: absStd)
            } else if absStd == rawRootStd {
                logicalURL = rootCanonURL
            } else if absStd.hasPrefix(rawRootPrefix) {
                let tail = String(absStd.dropFirst(rawRootPrefix.count))
                logicalURL = rootCanonURL.appendingPathComponent(tail).standardizedFileURL
            } else {
                return nil
            }
        } else {
            logicalURL = cwdCanonURL.appendingPathComponent(trimmed).standardizedFileURL
        }

        let logicalPath = logicalURL.path
        if logicalPath == rootCanon {
            return allowRoot ? workspaceRoot : nil
        }
        guard logicalPath.hasPrefix(rootPrefix) else { return nil }

        let relPath = String(logicalPath.dropFirst(rootPrefix.count))
        let components = relPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }

        // Walk every component from workspaceRoot using Darwin.lstat so any existing symlink ancestor is rejected
        // even when trailing path components do not exist yet (e.g., `touch escape/newdir/pwn.txt`).
        var current = rootCanonURL
        for part in components {
            current.appendPathComponent(part)
            var st = Darwin.stat()
            if Darwin.lstat(current.path, &st) == 0 {
                if (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFLNK) {
                    return nil
                }
            }
        }

        guard let validatedTarget = try? ProjectFileAccess.target(relPath, root: workspaceRoot) else {
            return nil
        }
        let targetCanon = WorkspaceManager.canonicalPath(validatedTarget)
        guard targetCanon.hasPrefix(rootPrefix) else { return nil }
        let parentCanon = WorkspaceManager.canonicalPath(validatedTarget.deletingLastPathComponent())
        guard parentCanon == rootCanon || parentCanon.hasPrefix(rootPrefix) else { return nil }
        return validatedTarget
    }

    public func executeLocalShellCommand(_ rawCommand: String, workspaceRoot: URL, onFilesystemMutated: () -> Void) {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let rawCwd = currentShellDirectory ?? workspaceRoot
        let rawCwdCanon = WorkspaceManager.canonicalPath(rawCwd)
        let cwd: URL
        if rawCwdCanon == rootCanon || rawCwdCanon.hasPrefix(rootPrefix) {
            cwd = rawCwd
        } else {
            cwd = workspaceRoot
            currentShellDirectory = workspaceRoot
        }
        shellHistory.append("$ \(trimmed)")

        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let cmd = String(parts[0]).lowercased()
        let arg = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""

        let fm = FileManager.default
        switch cmd {
        case "help":
            shellHistory.append("""
            Available commands:
              claude / opencode  Run AI Coding CLI directly on project files
              code <file>        Open or create & open file in 3012 Editor
              dir / ls | cd | pwd | tree | type / cat | copy / cp | move / mv | del / rm
              gcc / g++ / python / node / swift / npm / git / zip / unzip / wget / curl / ping
              bot new [tok]      Create & launch local Telegram bot (foreground / optional keep-alive)
              ps | logs | kill   Manage running local daemon jobs on device
              keepalive on/off   Toggle best-effort background audio keep-alive (iOS-managed)
              cls / clear        Clear terminal history
            """)
        case "clear":
            shellHistory.removeAll()
        case "pwd":
            shellHistory.append(cwd.path)
        case "ls":
            let target: URL
            if arg.isEmpty {
                target = cwd
            } else if let safeTarget = Self.resolveSafeShellTarget(arg, cwd: cwd, workspaceRoot: workspaceRoot, allowRoot: true) {
                target = safeTarget
            } else {
                shellHistory.append("ls: refusing to access path outside workspace: \(arg)")
                return
            }
            let items = (try? fm.contentsOfDirectory(atPath: target.path))?.sorted() ?? []
            shellHistory.append(items.isEmpty ? "(empty)" : items.joined(separator: "  "))
        case "cd":
            if arg.isEmpty || arg == "~" || arg == "/" {
                currentShellDirectory = workspaceRoot
            } else {
                guard let candidate = Self.resolveSafeShellTarget(arg, cwd: cwd, workspaceRoot: workspaceRoot, allowRoot: true) else {
                    shellHistory.append("cd: cannot leave workspace root: \(arg)")
                    return
                }
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                    currentShellDirectory = candidate
                } else {
                    shellHistory.append("cd: no such directory: \(arg)")
                }
            }
        case "cat":
            guard !arg.isEmpty else { shellHistory.append("usage: cat <file>"); return }
            guard let target = Self.resolveSafeShellTarget(arg, cwd: cwd, workspaceRoot: workspaceRoot, allowRoot: false) else {
                shellHistory.append("cat: refusing to read path outside workspace: \(arg)")
                return
            }
            var st = Darwin.stat()
            guard Darwin.lstat(target.path, &st) == 0,
                  (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else {
                shellHistory.append("cat: not a regular file: \(arg)")
                return
            }
            if st.st_size > Int64(2 * 1024 * 1024) {
                shellHistory.append("cat: file exceeds 2 MiB limit: \(arg)")
                return
            }
            if let text = TextFileTransaction.readSnapshot(at: target, maxBytes: 2 * 1024 * 1024) {
                shellHistory.append(text)
            } else {
                shellHistory.append("cat: cannot read \(arg)")
            }
        case "touch":
            guard !arg.isEmpty else { shellHistory.append("usage: touch <file>"); return }
            guard let target = Self.resolveSafeShellTarget(arg, cwd: cwd, workspaceRoot: workspaceRoot, allowRoot: false) else {
                shellHistory.append("touch: refusing to write outside workspace: \(arg)")
                return
            }
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !fm.fileExists(atPath: target.path) {
                    try "".write(to: target, atomically: true, encoding: .utf8)
                }
                onFilesystemMutated()
                shellHistory.append("Created \(arg)")
            } catch {
                shellHistory.append("touch: \(error.localizedDescription)")
            }
        case "mkdir":
            guard !arg.isEmpty else { shellHistory.append("usage: mkdir <dir>"); return }
            guard let target = Self.resolveSafeShellTarget(arg, cwd: cwd, workspaceRoot: workspaceRoot, allowRoot: false) else {
                shellHistory.append("mkdir: refusing to create directory outside workspace: \(arg)")
                return
            }
            do {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                onFilesystemMutated()
                shellHistory.append("Directory created: \(arg)")
            } catch {
                shellHistory.append("mkdir: \(error.localizedDescription)")
            }
        case "rm":
            guard !arg.isEmpty else { shellHistory.append("usage: rm <path>"); return }
            guard arg != ".", arg != "..",
                  let target = Self.resolveSafeShellTarget(arg, cwd: cwd, workspaceRoot: workspaceRoot, allowRoot: false) else {
                shellHistory.append("rm: refusing to remove workspace root or path outside workspace: \(arg)")
                return
            }
            do {
                try fm.removeItem(at: target)
                onFilesystemMutated()
                shellHistory.append("Removed \(arg)")
            } catch {
                shellHistory.append("rm: \(error.localizedDescription)")
            }
        case "js", "node":
            guard !arg.isEmpty else { shellHistory.append("usage: js <javascript code>"); return }
            Task { @MainActor [weak self] () -> Void in
                guard let self else { return }
                let res = await self.executeJavaScriptOffMainActor(arg, root: workspaceRoot, entry: "inline.js")
                self.shellHistory.append(res.output)
            }
        default:
            shellHistory.append("Command '\(cmd)' not found in local sandbox. Type 'help' or connect VPS SSH in Phase 3 for full Linux bash.")
        }
    }
}
