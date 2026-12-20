import Combine
import Darwin
import Foundation
import UIKit
import Network

public struct LocalDaemonJob: Identifiable, Equatable {
    public let id: UUID
    public let pid: Int
    public var name: String
    public var scriptPath: String
    public var isRunning: Bool
    public var startedAt: Date
    public var restartCount: Int
    public var logs: [String]

    public init(
        id: UUID = UUID(),
        pid: Int,
        name: String,
        scriptPath: String,
        isRunning: Bool = true,
        startedAt: Date = Date(),
        restartCount: Int = 0,
        logs: [String] = []
    ) {
        self.id = id
        self.pid = pid
        self.name = name
        self.scriptPath = scriptPath
        self.isRunning = isRunning
        self.startedAt = startedAt
        self.restartCount = restartCount
        self.logs = logs
    }

    public var uptimeFormatted: String {
        let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
        let h = elapsed / 3600
        let m = (elapsed % 3600) / 60
        let s = elapsed % 60
        if h > 0 { return String(format: "%dh %02dm %02ds", h, m, s) }
        if m > 0 { return String(format: "%dm %02ds", m, s) }
        return "\(s)s"
    }
}

@MainActor
public final class LocalDaemonService: ObservableObject {
    @Published public var keepTerminalAliveInBackground: Bool {
        didSet {
            UserDefaults.standard.set(keepTerminalAliveInBackground, forKey: "3012.keepTerminalBg")
            syncKeepAliveState()
        }
    }

    @Published public var autoRestartOnError: Bool {
        didSet {
            UserDefaults.standard.set(autoRestartOnError, forKey: "3012.daemonAutoRestart")
        }
    }

    @Published public var preventScreenSleep: Bool {
        didSet {
            UserDefaults.standard.set(preventScreenSleep, forKey: "3012.preventScreenSleep")
            UIApplication.shared.isIdleTimerDisabled = preventScreenSleep
        }
    }

    @Published public private(set) var isKeepAliveActive: Bool = false
    @Published public private(set) var keepAliveStartedAt: Date? = nil
    @Published public private(set) var networkOnline: Bool = true
    @Published public private(set) var batteryPercentage: Int = 100
    @Published public private(set) var isCharging: Bool = false
    @Published public private(set) var jobs: [LocalDaemonJob] = []

    public var onTerminalOutput: ((String) -> Void)?

    public var runningJobsCount: Int {
        jobs.filter(\.isRunning).count
    }

    private var nextPID: Int = 101
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.dev.app3012.daemon.network")
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private final class LockedBackgroundTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var taskID: UIBackgroundTaskIdentifier = .invalid
        private var ended = false

        func set(_ id: UIBackgroundTaskIdentifier) {
            lock.lock()
            if !ended {
                taskID = id
            }
            lock.unlock()
        }

        func takeOnce() -> UIBackgroundTaskIdentifier {
            lock.lock()
            guard !ended else {
                lock.unlock()
                return .invalid
            }
            ended = true
            let current = taskID
            taskID = .invalid
            lock.unlock()
            return current
        }
    }

    private final class ActiveBackgroundTaskHolder: @unchecked Sendable {
        private let lock = NSLock()
        private var current: LockedBackgroundTaskBox?

        func set(_ box: LockedBackgroundTaskBox) {
            lock.lock()
            current = box
            lock.unlock()
        }

        func takeActiveID() -> UIBackgroundTaskIdentifier {
            lock.lock()
            let box = current
            current = nil
            lock.unlock()
            return box?.takeOnce() ?? .invalid
        }
    }

    private final class LockedRuntimeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var handles: [Int: JobRuntimeHandle] = [:]

        var all: [Int: JobRuntimeHandle] {
            get { lock.lock(); defer { lock.unlock() }; return handles }
            set { lock.lock(); defer { lock.unlock() }; handles = newValue }
        }

        func takeAllValues() -> [JobRuntimeHandle] {
            lock.lock()
            let current = Array(handles.values)
            handles.removeAll()
            lock.unlock()
            return current
        }
    }

    private let activeBGTaskHolder = ActiveBackgroundTaskHolder()
    private let runtimeBox = LockedRuntimeBox()

    private final class ObserverBag: @unchecked Sendable {
        private let lock = NSLock()
        private var tokens: [NSObjectProtocol] = []

        func add(_ token: NSObjectProtocol) {
            lock.lock()
            tokens.append(token)
            lock.unlock()
        }

        func removeAll() {
            lock.lock()
            let current = tokens
            tokens.removeAll()
            lock.unlock()
            for token in current {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }

    private let observerBag = ObserverBag()

    @MainActor private final class JobRuntimeHandle {
        let pid: Int
        let fileURL: URL?
        let inlineCode: String?
        let workspaceRoot: URL
        var context: InterruptibleJavaScriptRuntime?
        var outputTask: Task<Void, Never>?
        var timerTasks: [Int: Task<Void, Never>] = [:]
        var cancelledTimerIDs: Set<Int> = []
        var fetchTasks: [Int: Task<Void, Never>] = [:]
        var cancelled: Bool = false
        var restartScheduled: Bool = false

        init(pid: Int, fileURL: URL?, inlineCode: String?, workspaceRoot: URL) {
            self.pid = pid
            self.fileURL = fileURL
            self.inlineCode = inlineCode
            self.workspaceRoot = workspaceRoot
        }

        func teardown() {
            cancelled = true
            cancelledTimerIDs.removeAll()
            context?.close()
            outputTask?.cancel()
            outputTask = nil
            for (_, task) in timerTasks { task.cancel() }
            timerTasks.removeAll()
            for (_, task) in fetchTasks { task.cancel() }
            fetchTasks.removeAll()
            context = nil
        }
    }

    private var runtimes: [Int: JobRuntimeHandle] {
        get { runtimeBox.all }
        set { runtimeBox.all = newValue }
    }
    private var jobSources: [Int: (fileURL: URL?, inlineCode: String?)] = [:]
    private let statusSnapshot = DeviceStatusSnapshotBox()

    private static let logDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    public init() {
        let savedKeep = UserDefaults.standard.object(forKey: "3012.keepTerminalBg") as? Bool ?? true
        let savedRestart = UserDefaults.standard.object(forKey: "3012.daemonAutoRestart") as? Bool ?? true
        let savedSleep = UserDefaults.standard.object(forKey: "3012.preventScreenSleep") as? Bool ?? false
        self.keepTerminalAliveInBackground = savedKeep
        self.autoRestartOnError = savedRestart
        self.preventScreenSleep = savedSleep
        UIApplication.shared.isIdleTimerDisabled = savedSleep

        startDeviceMonitors()
        registerLifecycleObservers()
        syncKeepAliveState()
    }

    deinit {
        observerBag.removeAll()
        pathMonitor.cancel()
        let activeHandles = runtimeBox.takeAllValues()
        let pendingBGTaskID = activeBGTaskHolder.takeActiveID()
        Task { @MainActor in
            for handle in activeHandles {
                handle.teardown()
            }
            if pendingBGTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(pendingBGTaskID)
            }
            AudioKeepAliveCoordinator.shared.setDaemonKeepAlive(false)
        }
    }

    // MARK: - Best-Effort Background Keep-Alive (delegated to shared AudioKeepAliveCoordinator)
    public func syncKeepAliveState() {
        DaemonNotifications.update(self)
        if runningJobsCount == 0 || !keepTerminalAliveInBackground {
            endTransientBackgroundAssertion()
        }
        let shouldStayAlive = runningJobsCount > 0 && keepTerminalAliveInBackground
        isKeepAliveActive = AudioKeepAliveCoordinator.shared.setDaemonKeepAlive(shouldStayAlive)
        if isKeepAliveActive {
            if keepAliveStartedAt == nil { keepAliveStartedAt = Date() }
        } else {
            keepAliveStartedAt = nil
        }
        statusSnapshot.updateMetrics(
            battery: batteryPercentage,
            charging: isCharging,
            networkOnline: networkOnline,
            keepAliveActive: isKeepAliveActive
        )
    }

    private func startDeviceMonitors() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshBatteryState()

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let isUp = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.networkOnline = isUp
                self.statusSnapshot.updateMetrics(
                    battery: self.batteryPercentage,
                    charging: self.isCharging,
                    networkOnline: isUp,
                    keepAliveActive: self.isKeepAliveActive
                )
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    private func refreshBatteryState() {
        let level = UIDevice.current.batteryLevel
        if level >= 0 {
            batteryPercentage = Int(round(level * 100))
        }
        let st = UIDevice.current.batteryState
        isCharging = (st == .charging || st == .full)
        statusSnapshot.updateMetrics(
            battery: batteryPercentage,
            charging: isCharging,
            networkOnline: networkOnline,
            keepAliveActive: isKeepAliveActive
        )
    }

    private func registerLifecycleObservers() {
        let nc = NotificationCenter.default

        observerBag.add(nc.addObserver(forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshBatteryState() }
        })
        observerBag.add(nc.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshBatteryState() }
        })

        observerBag.add(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                DaemonNotifications.update(self)
                if self.runningJobsCount > 0 && self.keepTerminalAliveInBackground {
                    self.beginTransientBackgroundAssertion()
                    AudioKeepAliveCoordinator.shared.ensurePlayingIfRequested()
                }
            }
        })

        observerBag.add(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.endTransientBackgroundAssertion()
                self.refreshBatteryState()
                self.syncKeepAliveState()
            }
        })
    }

    private func beginTransientBackgroundAssertion() {
        endTransientBackgroundAssertion()
        let box = LockedBackgroundTaskBox()
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "3012.LocalDaemonKeepAlive") { [weak self] in
            let expiredTaskID = box.takeOnce()
            if expiredTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(expiredTaskID)
            }
            Task { @MainActor [weak self] in
                guard let self, self.backgroundTaskID == expiredTaskID else { return }
                self.backgroundTaskID = .invalid
                DaemonNotifications.update(self, expiring: true)
            }
        }
        box.set(taskID)
        activeBGTaskHolder.set(box)
        backgroundTaskID = taskID
    }

    private func endTransientBackgroundAssertion() {
        let takenID = activeBGTaskHolder.takeActiveID()
        let idToEnd = (takenID != .invalid) ? takenID : backgroundTaskID
        backgroundTaskID = .invalid
        if idToEnd != .invalid {
            UIApplication.shared.endBackgroundTask(idToEnd)
        }
    }

    // MARK: - Job Lifecycle Management
    @discardableResult
    public func startJob(fileURL: URL, workspaceRoot: URL) -> LocalDaemonJob {
        let pid = nextPID
        nextPID += 1

        let fileCanon = WorkspaceManager.canonicalPath(fileURL)
        let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
        let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let isInsideRoot = fileCanon.hasPrefix(rootPrefix)
        let relPath = isInsideRoot
            ? String(fileCanon.dropFirst(rootPrefix.count))
            : fileURL.lastPathComponent
        let job = LocalDaemonJob(
            pid: pid,
            name: fileURL.lastPathComponent,
            scriptPath: relPath,
            isRunning: true,
            startedAt: Date(),
            restartCount: 0,
            logs: []
        )
        jobs.insert(job, at: 0)

        guard isInsideRoot,
              let safeTarget = try? ProjectFileAccess.target(relPath, root: workspaceRoot),
              let rawContent = TextFileTransaction.readSnapshot(at: safeTarget, maxBytes: 1_048_576) else {
            if let index = jobs.firstIndex(where: { $0.pid == pid }) { jobs[index].isRunning = false }
            appendLog(pid: pid, line: "[Runtime Error] Script could not be read (outside workspace, symlink, binary, or >1 MiB); job was not started.")
            return jobs.first(where: { $0.pid == pid }) ?? job
        }
        let ext = safeTarget.pathExtension.lowercased()
        guard ["js", "cjs"].contains(ext) else {
            if let index = jobs.firstIndex(where: { $0.pid == pid }) { jobs[index].isRunning = false }
            appendLog(pid: pid, line: "[Runtime Error] On-device daemon supports JavaScript/CommonJS only. Python and other runtimes require a VPS Agent task; source was not executed or translated.")
            return jobs.first(where: { $0.pid == pid }) ?? job
        }
        let runnableJS = rawContent

        let handle = JobRuntimeHandle(pid: pid, fileURL: safeTarget, inlineCode: nil, workspaceRoot: workspaceRoot)
        runtimes[pid] = handle
        jobSources[pid] = (fileURL: safeTarget, inlineCode: nil)
        statusSnapshot.setStartedAt(pid: pid, date: job.startedAt)
        syncKeepAliveState()

        appendLog(pid: pid, line: "[PID \(pid)] Started on-device daemon: \(relPath)")
        launchJSRuntime(handle: handle, source: runnableJS)

        return jobs.first(where: { $0.pid == pid }) ?? job
    }

    @discardableResult
    public func startInlineCommand(name: String, jsCode: String, workspaceRoot: URL) -> LocalDaemonJob {
        let pid = nextPID
        nextPID += 1

        let job = LocalDaemonJob(
            pid: pid,
            name: name,
            scriptPath: "<inline:\(name)>",
            isRunning: true,
            startedAt: Date(),
            restartCount: 0,
            logs: []
        )
        jobs.insert(job, at: 0)

        let handle = JobRuntimeHandle(pid: pid, fileURL: nil, inlineCode: jsCode, workspaceRoot: workspaceRoot)
        runtimes[pid] = handle
        jobSources[pid] = (fileURL: nil, inlineCode: jsCode)
        statusSnapshot.setStartedAt(pid: pid, date: job.startedAt)
        syncKeepAliveState()

        appendLog(pid: pid, line: "[PID \(pid)] Started on-device task: \(name)")
        launchJSRuntime(handle: handle, source: jsCode)

        return jobs.first(where: { $0.pid == pid }) ?? job
    }

    public func stopJob(pid: Int) {
        guard let handle = runtimes[pid] else { return }
        let runtime = handle.context
        handle.teardown()
        appendLog(pid: pid, line: "[PID \(pid)] Stopping JavaScript...")
        let finish: @Sendable () -> Void = { [weak self, weak handle] in
            Task { @MainActor in
                guard let self, let handle, self.runtimes[pid] === handle else { return }
                if let output = runtime?.drainOutput(), !output.isEmpty { self.appendLog(pid: pid, line: output) }
                self.runtimes.removeValue(forKey: pid)
                self.statusSnapshot.removePID(pid)
                if let idx = self.jobs.firstIndex(where: { $0.pid == pid }) { self.jobs[idx].isRunning = false }
                self.appendLog(pid: pid, line: "[PID \(pid)] Stopped — VM released.")
                self.syncKeepAliveState()
            }
        }
        if let runtime { runtime.close(finish) } else { finish() }
    }

    public func stopAllJobs() {
        let activePIDs = Set(jobs.filter(\.isRunning).map(\.pid)).union(runtimes.keys)
        for pid in activePIDs {
            stopJob(pid: pid)
        }
    }

    public func restartJob(pid: Int, workspaceRoot: URL) {
        if let handle = runtimes[pid], handle.cancelled { return }
        if let handle = runtimes[pid], let runtime = handle.context {
            handle.teardown()
            runtime.close { [weak self, weak handle] in
                Task { @MainActor in
                    guard let self, let handle, self.runtimes[pid] === handle else { return }
                    self.runtimes.removeValue(forKey: pid)
                    self.restartJob(pid: pid, workspaceRoot: workspaceRoot)
                }
            }
            return
        }
        guard let existing = jobs.first(where: { $0.pid == pid }) else { return }
        let existingHandle = runtimes[pid]
        let savedSource = jobSources[pid]
        let inlineCode = existingHandle?.inlineCode ?? savedSource?.inlineCode
        let fileURL = existingHandle?.fileURL ?? savedSource?.fileURL ?? workspaceRoot.appendingPathComponent(existing.scriptPath)

        if let existingHandle {
            existingHandle.teardown()
            runtimes.removeValue(forKey: pid)
        }

        guard inlineCode != nil || ["js", "cjs"].contains(fileURL.pathExtension.lowercased()) else {
            if let index = jobs.firstIndex(where: { $0.pid == pid }) { jobs[index].isRunning = false }
            appendLog(pid: pid, line: "[Runtime Error] A real VPS runtime is required for this language; restart was not performed.")
            return
        }

        let resolvedSource: String
        let resolvedFileURL: URL?
        if let inlineCode {
            resolvedSource = inlineCode
            resolvedFileURL = nil
        } else {
            let fileCanon = WorkspaceManager.canonicalPath(fileURL)
            let rootCanon = WorkspaceManager.canonicalPath(workspaceRoot)
            let rootPrefix = rootCanon == "/" ? "/" : rootCanon + "/"
            let relPath = fileCanon.hasPrefix(rootPrefix)
                ? String(fileCanon.dropFirst(rootPrefix.count))
                : existing.scriptPath
            guard fileCanon.hasPrefix(rootPrefix),
                  let safeTarget = try? ProjectFileAccess.target(relPath, root: workspaceRoot),
                  let snapshotText = TextFileTransaction.readSnapshot(at: safeTarget, maxBytes: 1_048_576) else {
                if let index = jobs.firstIndex(where: { $0.pid == pid }) { jobs[index].isRunning = false }
                statusSnapshot.removePID(pid)
                syncKeepAliveState()
                appendLog(pid: pid, line: "[Runtime Error] Script could not be read on restart (outside workspace, symlink, binary, or >1 MiB).")
                return
            }
            resolvedSource = snapshotText
            resolvedFileURL = safeTarget
        }

        let startedNow = Date()
        if let idx = jobs.firstIndex(where: { $0.pid == pid }) {
            jobs[idx].isRunning = true
            jobs[idx].startedAt = startedNow
            jobs[idx].restartCount += 1
        }
        statusSnapshot.setStartedAt(pid: pid, date: startedNow)

        let newHandle = JobRuntimeHandle(
            pid: pid,
            fileURL: resolvedFileURL,
            inlineCode: inlineCode,
            workspaceRoot: workspaceRoot
        )
        runtimes[pid] = newHandle
        jobSources[pid] = (fileURL: resolvedFileURL, inlineCode: inlineCode)
        syncKeepAliveState()

        appendLog(pid: pid, line: "[PID \(pid)] Restarting on-device daemon...")
        launchJSRuntime(handle: newHandle, source: resolvedSource)
    }

    public func clearLogs(pid: Int) {
        if let idx = jobs.firstIndex(where: { $0.pid == pid }) {
            jobs[idx].logs.removeAll()
        }
    }

    public func removeStoppedJobs() {
        let stoppedPIDs = jobs.filter { !$0.isRunning }.map(\.pid)
        for pid in stoppedPIDs {
            jobSources.removeValue(forKey: pid)
        }
        jobs.removeAll { !$0.isRunning }
    }

    public func appendLog(pid: Int, line: String) {
        let stamp = Self.logDateFormatter.string(from: Date())
        let clipped = String(line.prefix(8192)) + (line.count > 8192 ? "\n[Daemon output batch truncated]" : "")
        let formatted = "[\(stamp)] \(clipped)"
        if let idx = jobs.firstIndex(where: { $0.pid == pid }) {
            var kept: [String] = []
            var bytes = 0
            for entry in (jobs[idx].logs + [formatted]).reversed() {
                guard kept.count < 400, bytes + entry.utf8.count <= 256 * 1024 else { break }
                kept.append(entry); bytes += entry.utf8.count
            }
            jobs[idx].logs = Array(kept.reversed())
        }
        onTerminalOutput?("[\(pid)] \(clipped)\r\n")
    }

    // MARK: - Telegram Bot 1-Tap Scaffolder
    @discardableResult
    public func scaffoldTelegramBot(botToken: String, in workspace: WorkspaceManager, startImmediately: Bool = true) -> URL {
        let cleanToken = botToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = workspace.rootURL

        let envURL = root.appendingPathComponent(".env")
        let maxDotEnvBytes = 512 * 1024
        var envStat = Darwin.stat()
        let envExists = Darwin.lstat(envURL.path, &envStat) == 0
        let envLstatErr = envExists ? 0 : errno
        let envIsRegular = envExists && (UInt32(envStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG)
        let envCanWrite = !envExists ? (envLstatErr == ENOENT) : envIsRegular

        if envCanWrite {
            var envText = ""
            var envReadSafe = !envExists
            if envIsRegular && envStat.st_size >= 0 && envStat.st_size <= Int64(maxDotEnvBytes) {
                let fd = Darwin.open(envURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                if fd >= 0 {
                    defer { _ = Darwin.close(fd) }
                    var fSt = Darwin.stat()
                    if Darwin.fstat(fd, &fSt) == 0,
                       (UInt32(fSt.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG),
                       fSt.st_size >= 0,
                       fSt.st_size <= Int64(maxDotEnvBytes) {
                        let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                        if let raw = try? (fh.read(upToCount: maxDotEnvBytes + 1) ?? Data()),
                           raw.count <= maxDotEnvBytes,
                           let decoded = String(data: raw, encoding: .utf8) {
                            envText = decoded
                            envReadSafe = true
                        }
                    }
                }
            }
            if !cleanToken.isEmpty {
                if envReadSafe {
                    if envText.contains("TELEGRAM_BOT_TOKEN=") {
                        let lines = envText.components(separatedBy: .newlines).map { line -> String in
                            line.hasPrefix("TELEGRAM_BOT_TOKEN=") ? "TELEGRAM_BOT_TOKEN=\(cleanToken)" : line
                        }
                        envText = lines.joined(separator: "\n")
                    } else {
                        if !envText.isEmpty && !envText.hasSuffix("\n") { envText += "\n" }
                        envText += "TELEGRAM_BOT_TOKEN=\(cleanToken)\n"
                    }
                    var writeStat = Darwin.stat()
                    let targetSafe = Darwin.lstat(envURL.path, &writeStat) == 0
                        ? ((UInt32(writeStat.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG))
                        : (errno == ENOENT)
                    if targetSafe {
                        try? envText.write(to: envURL, atomically: true, encoding: .utf8)
                    }
                }
            } else if !envExists {
                let placeholder = "# Paste your token from @BotFather below:\nTELEGRAM_BOT_TOKEN=YOUR_BOT_TOKEN_HERE\n"
                var writeStat = Darwin.stat()
                if Darwin.lstat(envURL.path, &writeStat) != 0 && errno == ENOENT {
                    try? placeholder.write(to: envURL, atomically: true, encoding: .utf8)
                }
            }
        }

        var botURL = root.appendingPathComponent("telegram_bot.js")
        if FileManager.default.fileExists(atPath: botURL.path) {
            var suffix = 2
            while FileManager.default.fileExists(atPath: root.appendingPathComponent("telegram_bot_\(suffix).js").path) && suffix < 100 {
                suffix += 1
            }
            botURL = root.appendingPathComponent("telegram_bot_\(suffix).js")
        }
        let botTemplate = #"""
        // 3012 On-Device Local Telegram Bot (Runs on your iPhone/iPad — best-effort while app is active; use VPS for always-on hosting)

        const token = process.env.TELEGRAM_BOT_TOKEN || '';
        const bot = new TelegramBot(token);

        bot.onCommand('start', async (msg) => {
          const name = (msg.from && msg.from.first_name) ? msg.from.first_name : 'Developer';
          await bot.sendMessage(
            msg.chat.id,
            `Xin chao ${name}! Bot nay dang chay cuc bo tren iPhone/iPad bang 3012 IDE.`
          );
        });

        bot.onCommand('ping', async (msg) => {
          const st = process.deviceStatus();
          await bot.sendMessage(
            msg.chat.id,
            `Pong! Pin: ${st.battery}% | Mang: ${st.networkOnline ? 'Online' : 'Offline'} | Uptime: ${st.uptimeSeconds}s`
          );
        });

        bot.onCommand('status', async (msg) => {
          const st = process.deviceStatus();
          await bot.sendMessage(
            msg.chat.id,
            `[3012 On-Device Daemon]\n- Platform: ${st.platform}\n- Pin: ${st.battery}% (${st.charging ? 'Dang sac' : 'Pin'})\n- Keep-Alive: ${st.keepAliveActive ? 'ON' : 'OFF'}\n- Uptime: ${st.uptimeSeconds}s`
          );
        });

        bot.onCommand('id', async (msg) => {
          await bot.sendMessage(msg.chat.id, `Chat ID: ${msg.chat.id}`);
        });

        bot.onCommand('echo', async (msg) => {
          const arg = (msg.text || '').replace(/^\/echo\s*/i, '').trim();
          await bot.sendMessage(msg.chat.id, arg || 'Hay nhap noi dung sau /echo');
        });

        bot.onMessage(async (msg) => {
          if (msg.text) {
            console.log(`[MSG] ${msg.chat.id}: ${msg.text}`);
          }
        });

        bot.startPolling(1200);
        console.log('Bot polling loop active on device. Note: iOS may suspend background apps; deploy to VPS for always-on uptime.');
        """#
        do {
            try botTemplate.write(to: botURL, atomically: true, encoding: .utf8)
        } catch {
            onTerminalOutput?("[Daemon] Failed to write \(botURL.lastPathComponent): \(error.localizedDescription)\r\n")
        }
        workspace.reloadTree()
        workspace.openFile(at: botURL)

        if startImmediately {
            startJob(fileURL: botURL, workspaceRoot: root)
        }
        return botURL
    }

    private enum RuntimeBridgeCommand: Sendable {
        case timer(id: Int, delay: Double, repeats: Bool)
        case cancel(id: Int)
        case fetch(id: Int, rawURL: String?, method: String?, headersJSON: String?, body: String?)
    }

    // MARK: - Interruptible Persistent Runtime (all JS executes on its VM queue)
    private func launchJSRuntime(handle: JobRuntimeHandle, source: String) {
        let pid = handle.pid
        let root = handle.workspaceRoot
        let env = Self.loadDotEnv(in: root)
        let snapshot = statusSnapshot
        let runtime = InterruptibleJavaScriptRuntime(root: root) { [weak self, weak handle] operation, args in
            if operation == "status" { return InterruptibleJavaScriptRuntime.json(snapshot.readStatus(forPID: pid)) }
            if ["read", "write", "append", "exists"].contains(operation) {
                return JavaScriptFileBridge.call(operation, arguments: args, root: root)
            }
            let command: RuntimeBridgeCommand?
            if operation == "timer", args.count == 3, let id = args[0] as? Int, let delay = args[1] as? Double, let repeats = args[2] as? Bool {
                command = .timer(id: id, delay: delay, repeats: repeats)
            } else if operation == "cancel", let id = args.first as? Int {
                command = .cancel(id: id)
            } else if operation == "fetch", args.count == 5, let id = args[0] as? Int {
                command = .fetch(
                    id: id,
                    rawURL: args[1] as? String,
                    method: args[2] as? String,
                    headersJSON: args[3] as? String,
                    body: args[4] as? String
                )
            } else {
                command = nil
            }
            guard let command else { return "null" }
            Task { @MainActor [weak self, weak handle] in
                guard let self, let handle, !handle.cancelled, self.runtimes[pid] === handle else { return }
                switch command {
                case .timer(let id, let delay, let repeats):
                    if handle.cancelledTimerIDs.remove(id) != nil { return }
                    guard handle.timerTasks.count < 256 else { self.stopJob(pid: pid); return }
                    let safe = delay.isFinite ? min(max(delay, 1), 86_400_000) : 1000
                    handle.timerTasks[id] = Task { @MainActor [weak self, weak handle] in
                        while !Task.isCancelled {
                            do { try await Task.sleep(nanoseconds: UInt64(safe * 1_000_000)) } catch { break }
                            guard let self, let handle, !handle.cancelled, self.runtimes[pid] === handle else { break }
                            handle.context?.evaluate("__fireTimer(\(id), \(repeats ? "true" : "false"));")
                            if !repeats { handle.timerTasks.removeValue(forKey: id); break }
                        }
                    }
                case .cancel(let id):
                    if let timer = handle.timerTasks.removeValue(forKey: id) { timer.cancel() }
                    else if handle.cancelledTimerIDs.count < 256 { handle.cancelledTimerIDs.insert(id) }
                case .fetch(let id, let rawURL, let method, let headersJSON, let body):
                    self.fetchForRuntime(
                        handle: handle,
                        id: id,
                        rawURL: rawURL,
                        method: method,
                        headersJSON: headersJSON,
                        body: body
                    )
                }
            }
            return "null"
        }
        handle.context = runtime
        runtime.onTerminal = { [weak self, weak handle, weak runtime] result in
            Task { @MainActor in
                guard let self, let handle, !handle.cancelled, self.runtimes[pid] === handle else { return }
                if let output = runtime?.drainOutput(), !output.isEmpty { self.appendLog(pid: pid, line: output) }
                self.appendLog(pid: pid, line: result.message + " VM released.")
                handle.teardown()
                self.statusSnapshot.removePID(pid)
                if let index = self.jobs.firstIndex(where: { $0.pid == pid }) { self.jobs[index].isRunning = false }
                self.syncKeepAliveState()
                let count = self.jobs.first(where: { $0.pid == pid })?.restartCount ?? 0
                if result.code == 1, self.autoRestartOnError, count < 5 {
                    handle.cancelled = false
                    handle.restartScheduled = true
                    Task { @MainActor [weak self, weak handle] in
                        do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                        guard let self, let handle, self.runtimes[pid] === handle else { return }
                        guard !handle.cancelled, self.autoRestartOnError else { self.runtimes.removeValue(forKey: pid); return }
                        self.runtimes.removeValue(forKey: pid)
                        self.restartJob(pid: pid, workspaceRoot: root)
                    }
                } else { self.runtimes.removeValue(forKey: pid) }
            }
        }
        handle.outputTask = Task { @MainActor [weak self, weak handle, weak runtime] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { break }
                guard let self, let handle, !handle.cancelled, self.runtimes[pid] === handle, let runtime else { break }
                let output = runtime.drainOutput()
                if !output.isEmpty { self.appendLog(pid: pid, line: output) }
            }
        }
        let bindings = """
        globalThis._nativeScheduleTimer = (id, ms, repeat) => __native('timer', [id,ms,repeat]);
        globalThis._nativeCancelTimer = id => __native('cancel', [id]);
        globalThis._nativeFetch = (id,url,method,headers,body) => __native('fetch', [id,url,method,headers,body]);
        globalThis.fs = {
          readFileSync: p => __native('read', [String(p)]),
          writeFileSync: (p,s) => __native('write', [String(p),String(s)]),
          appendFileSync: (p,s) => __native('append', [String(p),String(s)]),
          existsSync: p => __native('exists', [String(p)])
        };
        globalThis.process = {env: \(InterruptibleJavaScriptRuntime.json(env)), deviceStatus: () => __native('status', [])};
        """
        guard source.utf8.count <= 1_048_576,
              let url = Bundle.main.url(forResource: "commonjs_loader", withExtension: "js"),
              let loader = try? String(contentsOf: url, encoding: .utf8) else {
            appendLog(pid: pid, line: "[Runtime Error] Script exceeds 1 MiB or CommonJS loader missing.")
            stopJob(pid: pid)
            return
        }
        let rootCanon = WorkspaceManager.canonicalPath(root)
        let prefix = rootCanon == "/" ? "/" : rootCanon + "/"
        let full = handle.fileURL.map { WorkspaceManager.canonicalPath($0) } ?? ""
        let entry = full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : "inline.js"
        runtime.evaluate(InterruptibleJavaScriptRuntime.bootstrap)
        runtime.evaluate(bindings)
        runtime.evaluate(Self.jsBootstrapRuntime)
        runtime.evaluate(loader)
        runtime.evaluate("__3012RunCommonJS(" + InterruptibleJavaScriptRuntime.literal(source) + "," + InterruptibleJavaScriptRuntime.literal(entry) + ");")
    }

    private enum DaemonHTTPError: LocalizedError {
        case blockedURL
        case responseTooLarge(Int)

        var errorDescription: String? {
            switch self {
            case .blockedURL:
                return "Blocked URL scheme or private/metadata host"
            case .responseTooLarge(let limit):
                return "Response exceeds \(limit / 1024) KiB limit"
            }
        }
    }

    private final class DaemonHTTPRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private enum WaiterInstallResult {
            case installed
            case alreadyFinished
            case cancelled
        }

        let initialWasLocalhost: Bool
        let allowedLiveServerPort: Int?
        let originalScheme: String
        let originalHost: String
        let originalPort: Int?

        private let stateLock = NSLock()
        private var _didBlockUnsafeRedirect = false
        private var _didConnectToNonPublicIP = false
        private var _blockedRemoteIP: String?
        private var _didFinishMetrics = false
        private var _metricsWaiters: [CheckedContinuation<Bool, Never>] = []

        var didBlockUnsafeRedirect: Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _didBlockUnsafeRedirect
        }

        var didConnectToNonPublicIP: Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _didConnectToNonPublicIP
        }

        var blockedRemoteIP: String? {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _blockedRemoteIP
        }

        private func markBlockedRedirect() {
            stateLock.lock()
            _didBlockUnsafeRedirect = true
            stateLock.unlock()
        }

        private func markUnsafeRemoteIP(_ reason: String) {
            stateLock.lock()
            _didConnectToNonPublicIP = true
            if _blockedRemoteIP == nil {
                _blockedRemoteIP = reason
            }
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

        init(initialWasLocalhost: Bool, allowedLiveServerPort: Int?, originalURL: URL) {
            self.initialWasLocalhost = initialWasLocalhost
            self.allowedLiveServerPort = allowedLiveServerPort
            self.originalScheme = originalURL.scheme?.lowercased() ?? ""
            self.originalHost = originalURL.host?.lowercased() ?? ""
            self.originalPort = Self.effectivePort(for: originalURL)
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let targetURL = request.url else {
                markBlockedRedirect()
                completionHandler(nil)
                return
            }
            let targetAbsolute = targetURL.absoluteString
            let targetScheme = targetURL.scheme?.lowercased() ?? ""
            if originalScheme == "https" && targetScheme != "https" {
                markBlockedRedirect()
                completionHandler(nil)
                return
            }

            let effectiveLivePort = initialWasLocalhost ? allowedLiveServerPort : nil
            guard LocalDaemonService.isAllowedDaemonHTTPURL(targetAbsolute, allowedLiveServerPort: effectiveLivePort),
                  let targetHost = targetURL.host?.lowercased(),
                  !targetHost.isEmpty else {
                markBlockedRedirect()
                completionHandler(nil)
                return
            }

            let isLoopbackLive = (targetScheme == "http")
                && (targetHost == "127.0.0.1" || targetHost == "localhost")
                && (effectiveLivePort != nil && targetURL.port == effectiveLivePort)

            if !isLoopbackLive {
                guard targetScheme == "https",
                      LocalDaemonService.resolveAndValidatePublicHost(targetHost) else {
                    markBlockedRedirect()
                    completionHandler(nil)
                    return
                }
            }

            let targetPort = Self.effectivePort(for: targetURL)
            var sanitized = request
            if targetScheme != originalScheme || targetHost != originalHost || targetPort != originalPort {
                let origMethod = (task.originalRequest?.httpMethod ?? "GET").uppercased()
                let nextMethod = (request.httpMethod ?? "GET").uppercased()
                let isSafeRead = (origMethod == "GET" || origMethod == "HEAD") && (nextMethod == "GET" || nextMethod == "HEAD")
                if !isSafeRead || request.httpBody != nil || request.httpBodyStream != nil {
                    markBlockedRedirect()
                    completionHandler(nil)
                    return
                }
                let sensitiveSubstrings = ["auth", "token", "key", "secret", "cookie"]
                if let existing = sanitized.allHTTPHeaderFields {
                    for key in existing.keys {
                        let lowered = key.lowercased()
                        if sensitiveSubstrings.contains(where: { lowered.contains($0) }) {
                            sanitized.setValue(nil, forHTTPHeaderField: key)
                        }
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
                if tx.resourceFetchType == .localCache {
                    markUnsafeRemoteIP("local-cache")
                    task.cancel()
                    return
                }
                let remoteIP = tx.remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if remoteIP.isEmpty {
                    let isSyntheticUnconnected = (tx.resourceFetchType == .unknown)
                        && tx.connectStartDate == nil
                        && tx.domainLookupStartDate == nil
                        && tx.response == nil
                    if isSyntheticUnconnected {
                        continue
                    }
                    markUnsafeRemoteIP("unverified-peer")
                    task.cancel()
                    return
                }
                let txURL = tx.request.url
                let txHost = txURL?.host?.lowercased() ?? ""
                let txIsAllowedLoopback = initialWasLocalhost
                    && txURL?.scheme?.lowercased() == "http"
                    && (txHost == "127.0.0.1" || txHost == "localhost")
                    && allowedLiveServerPort != nil
                    && txURL?.port == allowedLiveServerPort
                if txIsAllowedLoopback {
                    guard let canonical = LocalDaemonService.canonicalIPAddressString(remoteIP),
                          canonical == "127.0.0.1" || canonical == "::1" || canonical == "::ffff:127.0.0.1" else {
                        markUnsafeRemoteIP(remoteIP)
                        task.cancel()
                        return
                    }
                    verifiedPeerCount += 1
                    continue
                }
                if !LocalDaemonService.isPublicRemoteIPAddress(remoteIP) {
                    markUnsafeRemoteIP(remoteIP)
                    task.cancel()
                    return
                }
                verifiedPeerCount += 1
            }
            if verifiedPeerCount == 0 {
                markUnsafeRemoteIP("unverified-peer")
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

    nonisolated private static func canonicalIPAddressString(_ rawIP: String) -> String? {
        var clean = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("[") && clean.hasSuffix("]") {
            clean = String(clean.dropFirst().dropLast())
        }
        if let pctIdx = clean.firstIndex(of: "%") {
            clean = String(clean[..<pctIdx])
        }
        guard !clean.isEmpty else { return nil }

        var addr4 = in_addr()
        if Darwin.inet_pton(AF_INET, clean, &addr4) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET, &addr4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                return nil
            }
            return String(cString: buffer)
        }

        var addr6 = in6_addr()
        if Darwin.inet_pton(AF_INET6, clean, &addr6) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard Darwin.inet_ntop(AF_INET6, &addr6, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                return nil
            }
            return String(cString: buffer).lowercased()
        }

        return nil
    }

    nonisolated private static func isPublicRemoteIPAddress(_ rawIP: String) -> Bool {
        guard let canonical = canonicalIPAddressString(rawIP) else { return false }
        if canonical.contains(":") {
            return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(canonical)]/")
        }
        return OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(canonical)/")
    }

    nonisolated private static func resolveAndValidatePublicHost(_ host: String) -> Bool {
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
                var addr = sin.sin_addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://\(ip)/") else {
                    return false
                }
                resolvedCount += 1
            } else if current.pointee.ai_family == AF_INET6,
                      Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in6>.size {
                var sin6 = sockaddr_in6()
                Darwin.memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                var addr = sin6.sin6_addr
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard Darwin.inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                    return false
                }
                let ip = String(cString: buffer)
                guard OnDeviceAgentPolicyEvaluator.isSafePublicHTTPSURL("https://[\(ip)]/") else {
                    return false
                }
                resolvedCount += 1
            } else {
                return false
            }
        }
        return resolvedCount > 0
    }

    nonisolated private static func isAllowedDaemonHTTPURL(
        _ rawURL: String,
        allowedLiveServerPort: Int? = nil
    ) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return AgentToolkitV3Core.isAllowedAgentHTTPURL(trimmed, allowedLiveServerPort: allowedLiveServerPort)
    }

    nonisolated private static func streamBoundedHTTPData(
        for request: URLRequest,
        allowedLiveServerPort: Int? = nil,
        skipInitialDNSValidation: Bool = false,
        maxBytes: Int = 1_048_576
    ) async throws -> (Data, URLResponse) {
        guard let initialURL = request.url,
              isAllowedDaemonHTTPURL(initialURL.absoluteString, allowedLiveServerPort: allowedLiveServerPort),
              let initialHost = initialURL.host?.lowercased(),
              !initialHost.isEmpty else {
            throw DaemonHTTPError.blockedURL
        }
        let initialScheme = initialURL.scheme?.lowercased() ?? ""
        let initialWasLocalhost = (initialScheme == "http")
            && (initialHost == "127.0.0.1" || initialHost == "localhost")
            && (allowedLiveServerPort != nil && initialURL.port == allowedLiveServerPort)

        if !initialWasLocalhost && !skipInitialDNSValidation {
            let dnsOK = await Task.detached(priority: .userInitiated) {
                LocalDaemonService.resolveAndValidatePublicHost(initialHost)
            }.value
            guard dnsOK else {
                throw DaemonHTTPError.blockedURL
            }
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = max(10, request.timeoutInterval)
        cfg.timeoutIntervalForResource = max(30, request.timeoutInterval + 15)
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData

        let redirectGuard = DaemonHTTPRedirectGuard(
            initialWasLocalhost: initialWasLocalhost,
            allowedLiveServerPort: allowedLiveServerPort,
            originalURL: initialURL
        )
        let session = URLSession(configuration: cfg, delegate: redirectGuard, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (asyncBytes, response) = try await session.bytes(for: request, delegate: redirectGuard)
        if redirectGuard.didBlockUnsafeRedirect || redirectGuard.didConnectToNonPublicIP {
            throw DaemonHTTPError.blockedURL
        }
        let effectiveLivePort = initialWasLocalhost ? allowedLiveServerPort : nil
        if let finalURL = response.url?.absoluteString,
           !isAllowedDaemonHTTPURL(finalURL, allowedLiveServerPort: effectiveLivePort) {
            throw DaemonHTTPError.blockedURL
        }
        if response.expectedContentLength > Int64(maxBytes) {
            throw DaemonHTTPError.responseTooLarge(maxBytes)
        }
        var data = Data()
        if response.expectedContentLength > 0 && response.expectedContentLength <= Int64(maxBytes) {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in asyncBytes {
            try Task.checkCancellation()
            if data.count >= maxBytes {
                throw DaemonHTTPError.responseTooLarge(maxBytes)
            }
            data.append(byte)
        }
        try Task.checkCancellation()
        let metricsOK = await redirectGuard.waitForMetricsIfNeeded()
        if !metricsOK || redirectGuard.didBlockUnsafeRedirect || redirectGuard.didConnectToNonPublicIP {
            throw DaemonHTTPError.blockedURL
        }
        return (data, response)
    }

    private func fetchForRuntime(
        handle: JobRuntimeHandle,
        id: Int,
        rawURL: String?,
        method: String?,
        headersJSON: String?,
        body: String?
    ) {
        guard let rawURL,
              let url = URL(string: rawURL),
              Self.isAllowedDaemonHTTPURL(rawURL, allowedLiveServerPort: nil),
              let initialHost = url.host?.lowercased(),
              !initialHost.isEmpty else {
            handle.context?.evaluate("__rejectFetch(\(id), 'Invalid or blocked HTTP URL');")
            return
        }
        guard handle.fetchTasks.count < 16 else {
            handle.context?.evaluate("__rejectFetch(\(id), 'Too many fetch requests (16)');")
            return
        }
        let rawMethod = (method ?? "GET").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let allowedMethods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
        guard allowedMethods.contains(rawMethod) else {
            handle.context?.evaluate("__rejectFetch(\(id), 'Unsupported HTTP method');")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = rawMethod
        request.timeoutInterval = 35
        let reservedHeaders: Set<String> = [
            "host",
            "content-length",
            "transfer-encoding",
            "connection",
            "proxy-authorization"
        ]
        if let raw = headersJSON, let headers = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] {
            for (key, value) in headers where !(value is NSNull) {
                let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let valueStr = "\(value)"
                guard !cleanKey.isEmpty,
                      !cleanKey.contains("\r"),
                      !cleanKey.contains("\n"),
                      !cleanKey.contains("\0"),
                      !valueStr.contains("\r"),
                      !valueStr.contains("\n"),
                      !valueStr.contains("\0"),
                      !reservedHeaders.contains(cleanKey.lowercased()) else {
                    handle.context?.evaluate("__rejectFetch(\(id), 'Forbidden or malformed HTTP header');")
                    return
                }
                request.setValue(valueStr, forHTTPHeaderField: cleanKey)
            }
        }
        if let body, !["GET", "HEAD"].contains(rawMethod) {
            let bodyData = Data(body.utf8)
            guard bodyData.count <= 1_048_576 else {
                handle.context?.evaluate("__rejectFetch(\(id), 'Request body exceeds 1 MiB limit');")
                return
            }
            request.httpBody = bodyData
        }
        let immutableRequest = request
        handle.fetchTasks[id] = Task { @MainActor [weak self, weak handle] in
            do {
                let dnsOK = await Task.detached(priority: .userInitiated) {
                    LocalDaemonService.resolveAndValidatePublicHost(initialHost)
                }.value
                guard dnsOK else {
                    throw DaemonHTTPError.blockedURL
                }
                let (data, response) = try await Self.streamBoundedHTTPData(
                    for: immutableRequest,
                    allowedLiveServerPort: nil,
                    skipInitialDNSValidation: true,
                    maxBytes: 1_048_576
                )
                guard let self, let handle, !handle.cancelled, self.runtimes[handle.pid] === handle else { return }
                defer { handle.fetchTasks.removeValue(forKey: id) }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                let text = String(data: data, encoding: .utf8) ?? ""
                handle.context?.evaluate("__resolveFetch(\(id), \((200...299).contains(status) ? "true" : "false"), \(status), '', \(Self.jsStringLiteral(text)));")
            } catch {
                guard let self, let handle, !handle.cancelled, self.runtimes[handle.pid] === handle else { return }
                handle.fetchTasks.removeValue(forKey: id)
                handle.context?.evaluate("__rejectFetch(\(id), \(Self.jsStringLiteral(error.localizedDescription)));")
            }
        }
    }

    public static func savedTelegramToken(in root: URL) -> String {
        let env = loadDotEnv(in: root)
        return env["TELEGRAM_BOT_TOKEN"] ?? env["BOT_TOKEN"] ?? ""
    }

    public func performHTTPGet(urlString: String, allowedLiveServerPort: Int? = nil) async -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return "curl: unsupported or invalid URL '\(urlString)'"
        }
        guard Self.isAllowedDaemonHTTPURL(trimmed, allowedLiveServerPort: allowedLiveServerPort),
              let initialHost = url.host?.lowercased(),
              !initialHost.isEmpty else {
            return "curl: blocked private, metadata, or non-public URL '\(urlString)'"
        }
        let isLocalLive = (url.scheme?.lowercased() == "http")
            && (initialHost == "127.0.0.1" || initialHost == "localhost")
            && (allowedLiveServerPort != nil && url.port == allowedLiveServerPort)
        if !isLocalLive {
            let dnsOK = await Task.detached(priority: .userInitiated) {
                LocalDaemonService.resolveAndValidatePublicHost(initialHost)
            }.value
            guard dnsOK else {
                return "curl: blocked private, metadata, or non-public URL '\(urlString)'"
            }
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        do {
            let (data, resp) = try await Self.streamBoundedHTTPData(
                for: req,
                allowedLiveServerPort: allowedLiveServerPort,
                skipInitialDNSValidation: true,
                maxBytes: 1_048_576
            )
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
            let body = String(data: data, encoding: .utf8) ?? "<binary \(data.count) bytes>"
            return "[HTTP \(code)]\n\(body)"
        } catch {
            return "curl: \(error.localizedDescription)"
        }
    }

    private static func loadDotEnv(in root: URL) -> [String: String] {
        let envURL = root.appendingPathComponent(".env")
        guard let raw = TextFileTransaction.readSnapshot(at: envURL, maxBytes: 65_536) else { return [:] }
        var dict: [String: String] = [:]
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            var val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                val = String(val.dropFirst().dropLast())
            }
            if !key.isEmpty { dict[key] = val }
        }
        return dict
    }

    private static func jsStringLiteral(_ str: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [str]),
           let arr = String(data: data, encoding: .utf8),
           arr.count >= 2 {
            return String(arr.dropFirst().dropLast())
        }
        let escaped = str
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    private static let jsBootstrapRuntime = """
    var __timers = {};
    var __timerSeq = 1;
    var __pendingFetches = {};
    var __fetchSeq = 1;
    var __activeBots = [];

    globalThis.__teardownAll = function() {
      for (var i = 0; i < __activeBots.length; i++) {
        try { __activeBots[i].stop(); } catch (_) {}
      }
      __activeBots = [];
      __timers = {};
      __pendingFetches = {};
    };

    globalThis.__fireTimer = function(id, isInterval) {
      var entry = __timers[id];
      if (!entry) return;
      if (!isInterval) delete __timers[id];
      try {
        entry.fn.apply(null, entry.args);
      } catch (e) {
        console.error('[Timer Error]', e && e.stack ? e.stack : String(e));
      }
    };

    globalThis.setTimeout = function(fn, ms) {
      var args = Array.prototype.slice.call(arguments, 2);
      var id = __timerSeq++;
      __timers[id] = { fn: fn, args: args };
      _nativeScheduleTimer(id, Number(ms) || 0, false);
      return id;
    };

    globalThis.setInterval = function(fn, ms) {
      var args = Array.prototype.slice.call(arguments, 2);
      var id = __timerSeq++;
      __timers[id] = { fn: fn, args: args };
      _nativeScheduleTimer(id, Math.max(10, Number(ms) || 1000), true);
      return id;
    };

    globalThis.clearTimeout = globalThis.clearInterval = function(id) {
      delete __timers[id];
      _nativeCancelTimer(Number(id) || 0);
    };

    globalThis.__resolveFetch = function(id, ok, status, statusText, bodyText) {
      var cb = __pendingFetches[id];
      if (!cb) return;
      delete __pendingFetches[id];
      cb.resolve({
        ok: ok,
        status: status,
        statusText: statusText,
        text: function() { return Promise.resolve(bodyText); },
        json: function() {
          try { return Promise.resolve(JSON.parse(bodyText)); }
          catch (e) { return Promise.reject(e); }
        }
      });
    };

    globalThis.__rejectFetch = function(id, errMsg) {
      var cb = __pendingFetches[id];
      if (!cb) return;
      delete __pendingFetches[id];
      cb.reject(new Error(errMsg));
    };

    globalThis.fetch = function(url, options) {
      options = options || {};
      var method = options.method || 'GET';
      var headersJSON = options.headers ? JSON.stringify(options.headers) : '{}';
      var body = (options.body !== undefined && options.body !== null) ? String(options.body) : '';
      return new Promise(function(resolve, reject) {
        var id = __fetchSeq++;
        __pendingFetches[id] = { resolve: resolve, reject: reject };
        _nativeFetch(id, String(url), String(method), headersJSON, body);
      });
    };

    class TelegramBot {
      constructor(token) {
        this.token = String(token || '').trim();
        this.offset = 0;
        this._running = false;
        this._commandHandlers = {};
        this._messageHandlers = [];
        __activeBots.push(this);
      }

      onCommand(cmd, handler) {
        var clean = String(cmd).replace(/^\\//, '').toLowerCase();
        this._commandHandlers[clean] = handler;
        return this;
      }

      onMessage(handler) {
        this._messageHandlers.push(handler);
        return this;
      }

      async api(method, payload) {
        var res = await fetch('https://api.telegram.org/bot' + this.token + '/' + method, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload || {})
        });
        var data = await res.json();
        if (!data.ok) {
          throw new Error('Telegram API ' + method + ': ' + (data.description || res.status));
        }
        return data.result;
      }

      async sendMessage(chatId, text, extra) {
        return this.api('sendMessage', Object.assign({ chat_id: chatId, text: String(text) }, extra || {}));
      }

      async startPolling(intervalMs) {
        if (!this.token || this.token.indexOf(':') === -1 || this.token === 'YOUR_BOT_TOKEN_HERE') {
          console.error('[TelegramBot] Token khong hop le. Hay dien TELEGRAM_BOT_TOKEN vao file .env!');
          return;
        }
        this._running = true;
        try {
          var me = await this.api('getMe', {});
          console.log('[TelegramBot] Online tren may: @' + me.username + ' (id=' + me.id + ')');
        } catch (e) {
          console.error('[TelegramBot] Loi getMe:', e && e.message ? e.message : String(e));
        }
        var pollDelay = Math.max(400, Number(intervalMs) || 1200);
        var selfBot = this;
        var failures = 0;
        async function pollStep() {
          if (!selfBot._running) return;
          try {
            var updates = await selfBot.api('getUpdates', { offset: selfBot.offset, timeout: 20 });
            if (!selfBot._running) return;
            failures = 0;
            for (var i = 0; i < updates.length; i++) {
              var upd = updates[i];
              selfBot.offset = upd.update_id + 1;
              var msg = upd.message || upd.edited_message;
              if (!msg) continue;
              var text = msg.text || '';
              if (text.indexOf('/') === 0) {
                var cmd = text.slice(1).split(/[\\s@]/)[0].toLowerCase();
                if (selfBot._commandHandlers[cmd]) {
                  await selfBot._commandHandlers[cmd](msg, selfBot);
                  continue;
                }
              }
              for (var h = 0; h < selfBot._messageHandlers.length; h++) {
                await selfBot._messageHandlers[h](msg, selfBot);
              }
            }
          } catch (err) {
            failures = Math.min(6, failures + 1);
            console.warn('[TelegramBot] Poll retry:', err && err.message ? err.message : String(err));
          }
          if (selfBot._running) {
            setTimeout(pollStep, failures ? Math.max(pollDelay, Math.min(30000, 1000 * Math.pow(2, failures - 1))) : pollDelay);
          }
        }
        pollStep();
      }

      stop() {
        this._running = false;
      }
    }
    globalThis.TelegramBot = TelegramBot;
    """
}

private final class DeviceStatusSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var battery: Int = 100
    private var charging: Bool = false
    private var networkOnline: Bool = true
    private var keepAliveActive: Bool = false
    private var startedAtByPID: [Int: Date] = [:]

    func updateMetrics(battery: Int, charging: Bool, networkOnline: Bool, keepAliveActive: Bool) {
        lock.lock()
        self.battery = battery
        self.charging = charging
        self.networkOnline = networkOnline
        self.keepAliveActive = keepAliveActive
        lock.unlock()
    }

    func setStartedAt(pid: Int, date: Date) {
        lock.lock()
        startedAtByPID[pid] = date
        lock.unlock()
    }

    func removePID(_ pid: Int) {
        lock.lock()
        startedAtByPID.removeValue(forKey: pid)
        lock.unlock()
    }

    func readStatus(forPID pid: Int) -> [String: Any] {
        lock.lock()
        let b = battery
        let c = charging
        let n = networkOnline
        let k = keepAliveActive
        let startedAt = startedAtByPID[pid]
        lock.unlock()

        let uptime = startedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
        return [
            "battery": b,
            "charging": c,
            "networkOnline": n,
            "uptimeSeconds": uptime,
            "keepAliveActive": k,
            "platform": "iOS-Local-3012"
        ]
    }
}
