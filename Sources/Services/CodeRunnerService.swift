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
        consoleOutput += res.output + "\n\n[Done in \(elapsed) ms — \(res.backend)]"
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
            if !result.output.hasPrefix("[Network Error]") {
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
            let (data, response) = try await URLSession.shared.data(for: req)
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
            let (data, response) = try await URLSession.shared.data(for: req)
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
        guard let url = URL(string: endpoint), ["http", "https"].contains(url.scheme ?? "") else { return ("[Runtime Error] Invalid private runner URL.", true) }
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
            let (data, response) = try await URLSession.shared.data(for: req)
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
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"

        let candidate: URL
        if trimmed == "~" || trimmed == "/" {
            candidate = workspaceRoot
        } else if trimmed.hasPrefix("~/") {
            candidate = workspaceRoot.appendingPathComponent(String(trimmed.dropFirst(2))).standardizedFileURL
        } else if trimmed.hasPrefix("/") {
            let absURL = URL(fileURLWithPath: trimmed).standardizedFileURL
            let absCanon = WorkspaceManager.canonicalPath(absURL)
            guard absCanon == rootCanon || absCanon.hasPrefix(rootPrefix) else { return nil }
            candidate = absURL
        } else {
            candidate = cwd.appendingPathComponent(trimmed).standardizedFileURL
        }

        let targetCanon = WorkspaceManager.canonicalPath(candidate)
        if targetCanon == rootCanon {
            return allowRoot ? workspaceRoot : nil
        }
        guard targetCanon.hasPrefix(rootPrefix) else { return nil }
        let parentCanon = WorkspaceManager.canonicalPath(candidate.deletingLastPathComponent())
        guard parentCanon == rootCanon || parentCanon.hasPrefix(rootPrefix) else { return nil }
        return candidate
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
            if let fileSize = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize),
               fileSize > 2 * 1024 * 1024 {
                shellHistory.append("cat: file exceeds 2 MiB limit: \(arg)")
                return
            }
            if let text = try? String(contentsOf: target, encoding: .utf8) {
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
