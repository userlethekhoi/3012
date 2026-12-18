import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: - Watchdog Diagnostic Models (Local-Only, Zero Telemetry)

public enum WatchdogEventKind: String, Codable, Sendable, Equatable {
    case mainThreadFreeze = "main_thread_freeze"
    case uncleanExit = "unclean_exit"
    case memoryWarning = "memory_warning"

    public var displayTitle: String {
        switch self {
        case .mainThreadFreeze:
            return L10n.tr("Treo luồng chính (Main Thread Freeze)", "Main-Thread Freeze")
        case .uncleanExit:
            return L10n.tr("Thoát bất thường / OOM Jetsam", "Unclean Exit / OOM Jetsam")
        case .memoryWarning:
            return L10n.tr("Cảnh báo bộ nhớ iOS", "iOS Memory Warning")
        }
    }
}

public struct WatchdogDiagnosticEvent: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let kind: WatchdogEventKind
    public let durationMs: Int
    public let screenTag: String
    public let residentMemoryMB: Double
    public let physicalMemoryMB: Double
    public let appVersion: String
    public let note: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: WatchdogEventKind,
        durationMs: Int,
        screenTag: String,
        residentMemoryMB: Double,
        physicalMemoryMB: Double,
        appVersion: String,
        note: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.durationMs = max(0, durationMs)
        self.screenTag = screenTag
        self.residentMemoryMB = max(0, residentMemoryMB)
        self.physicalMemoryMB = max(0, physicalMemoryMB)
        self.appVersion = appVersion
        self.note = note
    }
}

// MARK: - Persisted State Envelope

private struct PersistedWatchdogState: Codable, Sendable {
    var schemaVersion: Int
    var didTerminateCleanly: Bool
    var lastActiveScreenTag: String
    var lastHeartbeatAt: Date?
    var lastResidentMemoryMB: Double
    var lastAppVersion: String
    var events: [WatchdogDiagnosticEvent]

    static func empty(appVersion: String) -> PersistedWatchdogState {
        PersistedWatchdogState(
            schemaVersion: 1,
            didTerminateCleanly: true,
            lastActiveScreenTag: "editor",
            lastHeartbeatAt: nil,
            lastResidentMemoryMB: 0,
            lastAppVersion: appVersion,
            events: []
        )
    }
}

// MARK: - Thread-Safe Probe & Runtime Coordinator

private final class WatchdogProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var isMonitoring: Bool = false
    private var isAppActive: Bool = false
    private var activeScreenTag: String = "editor"
    private var pingInFlight: Bool = false
    private var pingGeneration: UInt64 = 0
    private var pingDispatchedUptime: TimeInterval = 0
    private var activeStallEventID: UUID? = nil
    private var lastMemoryWarningUptime: TimeInterval = 0
    private var timer: DispatchSourceTimer? = nil
    private var lifecycleObservers: [NSObjectProtocol] = []

    let stallThresholdSeconds: TimeInterval
    let pingIntervalSeconds: TimeInterval

    init(pingIntervalSeconds: TimeInterval, stallThresholdSeconds: TimeInterval) {
        self.pingIntervalSeconds = pingIntervalSeconds
        self.stallThresholdSeconds = stallThresholdSeconds
    }

    func setActive(_ active: Bool) {
        lock.lock()
        isAppActive = active
        if !active {
            pingInFlight = false
            activeStallEventID = nil
            pingGeneration &+= 1
        }
        lock.unlock()
    }

    func isCurrentlyActive() -> Bool {
        lock.lock()
        let active = isAppActive
        lock.unlock()
        return active
    }

    func setScreenTag(_ sanitizedTag: String) {
        lock.lock()
        activeScreenTag = sanitizedTag
        lock.unlock()
    }

    func currentScreenTag() -> String {
        lock.lock()
        let tag = activeScreenTag
        lock.unlock()
        return tag
    }

    func shouldRecordMemoryWarning(nowUptime: TimeInterval, cooldownSeconds: TimeInterval = 15.0) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if lastMemoryWarningUptime > 0 && (nowUptime - lastMemoryWarningUptime) < cooldownSeconds {
            return false
        }
        lastMemoryWarningUptime = nowUptime
        return true
    }

    func installObservers(_ observers: [NSObjectProtocol]) {
        lock.lock()
        lifecycleObservers = observers
        lock.unlock()
    }

    func beginMonitoring(with newTimer: DispatchSourceTimer) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isMonitoring {
            return false
        }
        isMonitoring = true
        pingInFlight = false
        activeStallEventID = nil
        pingGeneration &+= 1
        timer = newTimer
        return true
    }

    func stopMonitoring() {
        lock.lock()
        let existingTimer = timer
        timer = nil
        isMonitoring = false
        pingInFlight = false
        activeStallEventID = nil
        pingGeneration &+= 1
        lock.unlock()

        if let existingTimer {
            existingTimer.setEventHandler {}
            existingTimer.cancel()
        }
    }

    func invalidateAll() {
        lock.lock()
        let existingTimer = timer
        let existingObservers = lifecycleObservers
        timer = nil
        lifecycleObservers = []
        isMonitoring = false
        isAppActive = false
        pingInFlight = false
        activeStallEventID = nil
        pingGeneration &+= 1
        lock.unlock()

        if let existingTimer {
            existingTimer.setEventHandler {}
            existingTimer.cancel()
        }
        for observer in existingObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    enum TickDecision {
        case ignore
        case dispatchPing(generation: UInt64)
        case reportActiveStall(eventID: UUID, durationMs: Int, screenTag: String)
    }

    func evaluateTick(nowUptime: TimeInterval) -> TickDecision {
        lock.lock()
        defer { lock.unlock() }

        guard isMonitoring, isAppActive else {
            pingInFlight = false
            activeStallEventID = nil
            return .ignore
        }

        if pingInFlight {
            let stalledSeconds = nowUptime - pingDispatchedUptime
            if stalledSeconds >= stallThresholdSeconds && activeStallEventID == nil {
                let eventID = UUID()
                activeStallEventID = eventID
                let durationMs = Int((stalledSeconds * 1000.0).rounded())
                return .reportActiveStall(
                    eventID: eventID,
                    durationMs: durationMs,
                    screenTag: activeScreenTag
                )
            }
            return .ignore
        }

        pingInFlight = true
        pingGeneration &+= 1
        pingDispatchedUptime = nowUptime
        activeStallEventID = nil
        return .dispatchPing(generation: pingGeneration)
    }

    struct HeartbeatAckOutcome {
        let recordedDurationMs: Int?
        let existingEventID: UUID?
        let screenTag: String
    }

    func acknowledgePing(generation: UInt64, nowUptime: TimeInterval) -> HeartbeatAckOutcome? {
        lock.lock()
        defer { lock.unlock() }

        guard isMonitoring, isAppActive, pingInFlight, pingGeneration == generation else {
            return nil
        }

        let elapsed = nowUptime - pingDispatchedUptime
        let existingID = activeStallEventID
        let tag = activeScreenTag

        pingInFlight = false
        activeStallEventID = nil

        if elapsed >= stallThresholdSeconds || existingID != nil {
            let durationMs = Int((max(elapsed, stallThresholdSeconds) * 1000.0).rounded())
            return HeartbeatAckOutcome(
                recordedDurationMs: durationMs,
                existingEventID: existingID,
                screenTag: tag
            )
        }
        return HeartbeatAckOutcome(
            recordedDurationMs: nil,
            existingEventID: nil,
            screenTag: tag
        )
    }
}

// MARK: - Serial Persistence Store (watchdogQueue-confined)

private final class WatchdogDiskStore: @unchecked Sendable {
    private let fileURL: URL
    private let directoryURL: URL
    private let maxStoredEvents: Int
    private var state: PersistedWatchdogState
    private var clearGeneration: UInt64 = 0

    init(fileURL: URL, maxStoredEvents: Int, appVersion: String) {
        self.fileURL = fileURL
        self.directoryURL = fileURL.deletingLastPathComponent()
        self.maxStoredEvents = max(1, maxStoredEvents)
        self.state = PersistedWatchdogState.empty(appVersion: appVersion)
    }

    func bootstrap(
        isInitiallyActive: Bool,
        appVersion: String,
        currentFootprintMB: Double,
        totalPhysicalMB: Double
    ) -> (events: [WatchdogDiagnosticEvent], detectedUncleanExit: Bool) {
        let loaded = loadFromDisk()
        var detectedUncleanExit = false

        if let existing = loaded {
            state = existing
            if !existing.didTerminateCleanly {
                detectedUncleanExit = true
                let uncleanEvent = WatchdogDiagnosticEvent(
                    timestamp: existing.lastHeartbeatAt ?? Date(),
                    kind: .uncleanExit,
                    durationMs: 0,
                    screenTag: existing.lastActiveScreenTag.isEmpty ? "editor" : existing.lastActiveScreenTag,
                    residentMemoryMB: existing.lastResidentMemoryMB,
                    physicalMemoryMB: totalPhysicalMB,
                    appVersion: existing.lastAppVersion.isEmpty ? appVersion : existing.lastAppVersion,
                    note: "Previous foreground session exited unexpectedly (possible crash or iOS OOM jetsam)."
                )
                prependEvent(uncleanEvent)
            }
        } else {
            state = PersistedWatchdogState.empty(appVersion: appVersion)
        }

        state.didTerminateCleanly = !isInitiallyActive
        state.lastHeartbeatAt = Date()
        state.lastResidentMemoryMB = currentFootprintMB
        state.lastAppVersion = appVersion
        saveToDisk()

        return (state.events, detectedUncleanExit)
    }

    func recordCleanExitState(
        didTerminateCleanly: Bool,
        screenTag: String,
        footprintMB: Double,
        appVersion: String
    ) {
        state.didTerminateCleanly = didTerminateCleanly
        state.lastActiveScreenTag = screenTag
        state.lastHeartbeatAt = Date()
        state.lastResidentMemoryMB = footprintMB
        state.lastAppVersion = appVersion
        saveToDisk()
    }

    func updateHeartbeatMetadata(screenTag: String, footprintMB: Double, appVersion: String) {
        state.lastActiveScreenTag = screenTag
        state.lastHeartbeatAt = Date()
        state.lastResidentMemoryMB = footprintMB
        state.lastAppVersion = appVersion
    }

    func recordOrUpdateEvent(_ event: WatchdogDiagnosticEvent, replaceID: UUID? = nil) -> (events: [WatchdogDiagnosticEvent], clearGeneration: UInt64) {
        if let replaceID, let idx = state.events.firstIndex(where: { $0.id == replaceID }) {
            let existing = state.events[idx]
            let updated = WatchdogDiagnosticEvent(
                id: existing.id,
                timestamp: existing.timestamp,
                kind: existing.kind,
                durationMs: max(existing.durationMs, event.durationMs),
                screenTag: event.screenTag,
                residentMemoryMB: max(existing.residentMemoryMB, event.residentMemoryMB),
                physicalMemoryMB: event.physicalMemoryMB,
                appVersion: event.appVersion,
                note: event.note
            )
            state.events[idx] = updated
        } else {
            prependEvent(event)
        }
        state.lastActiveScreenTag = event.screenTag
        state.lastHeartbeatAt = Date()
        state.lastResidentMemoryMB = event.residentMemoryMB
        state.lastAppVersion = event.appVersion
        saveToDisk()
        return (state.events, clearGeneration)
    }

    func clearAll(isAppActive: Bool, screenTag: String, footprintMB: Double, appVersion: String) -> (events: [WatchdogDiagnosticEvent], clearGeneration: UInt64) {
        clearGeneration &+= 1
        state = PersistedWatchdogState(
            schemaVersion: 1,
            didTerminateCleanly: !isAppActive,
            lastActiveScreenTag: screenTag,
            lastHeartbeatAt: Date(),
            lastResidentMemoryMB: footprintMB,
            lastAppVersion: appVersion,
            events: []
        )
        saveToDisk()
        return ([], clearGeneration)
    }

    private func prependEvent(_ event: WatchdogDiagnosticEvent) {
        state.events.insert(event, at: 0)
        if state.events.count > maxStoredEvents {
            state.events = Array(state.events.prefix(maxStoredEvents))
        }
    }

    private func loadFromDisk() -> PersistedWatchdogState? {
        let maxBytes = 256 * 1024
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return nil
        }
        defer { try? handle.close() }
        var data = Data()
        while data.count <= maxBytes {
            let remaining = (maxBytes + 1) - data.count
            guard let chunk = try? handle.read(upToCount: remaining), !chunk.isEmpty else {
                break
            }
            data.append(chunk)
        }
        guard !data.isEmpty, data.count <= maxBytes else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var decoded = try? decoder.decode(PersistedWatchdogState.self, from: data) else {
            return nil
        }
        if decoded.events.count > maxStoredEvents {
            decoded.events = Array(decoded.events.prefix(maxStoredEvents))
        }
        return decoded
    }

    private func saveToDisk() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            var dirURL = directoryURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dirURL.setResourceValues(values)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Main-Thread Freeze & Unclean-Exit Watchdog Service

@MainActor
public final class PerformanceWatchdogService: ObservableObject {
    public static let shared = PerformanceWatchdogService()

    public static let maxStoredEvents: Int = 20
    nonisolated public static let defaultPingIntervalSeconds: TimeInterval = 1.0
    nonisolated public static let defaultStallThresholdSeconds: TimeInterval = 1.5

    @Published public private(set) var events: [WatchdogDiagnosticEvent] = []
    @Published public private(set) var isMonitoring: Bool = false
    @Published public private(set) var didDetectUncleanExitOnLaunch: Bool = false
    @Published public private(set) var activeScreenTag: String = "editor"
    @Published public private(set) var lastKnownFootprintMB: Double = 0

    private let watchdogQueue = DispatchQueue(label: "com.dev.app3012.watchdog", qos: .utility)
    private let probeBox: WatchdogProbeBox
    private let diskStore: WatchdogDiskStore
    private let appVersion: String
    private var appliedClearGeneration: UInt64 = 0

    public init(
        storageURL: URL? = nil,
        pingIntervalSeconds: TimeInterval = PerformanceWatchdogService.defaultPingIntervalSeconds,
        stallThresholdSeconds: TimeInterval = PerformanceWatchdogService.defaultStallThresholdSeconds,
        autoStart: Bool = true
    ) {
        let resolvedVersion = PerformanceWatchdogService.resolveAppVersion()
        let resolvedURL = storageURL ?? PerformanceWatchdogService.defaultStorageURL()
        self.appVersion = resolvedVersion
        self.probeBox = WatchdogProbeBox(
            pingIntervalSeconds: max(0.25, pingIntervalSeconds),
            stallThresholdSeconds: max(0.5, stallThresholdSeconds)
        )
        self.diskStore = WatchdogDiskStore(
            fileURL: resolvedURL,
            maxStoredEvents: PerformanceWatchdogService.maxStoredEvents,
            appVersion: resolvedVersion
        )

        let initiallyActive = UIApplication.shared.applicationState == .active
        let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
        let physicalMB = PerformanceWatchdogService.totalPhysicalMemoryMB()
        self.lastKnownFootprintMB = footprintMB
        self.probeBox.setActive(initiallyActive)

        let store = self.diskStore
        let bootstrapOutcome = watchdogQueue.sync {
            store.bootstrap(
                isInitiallyActive: initiallyActive,
                appVersion: resolvedVersion,
                currentFootprintMB: footprintMB,
                totalPhysicalMB: physicalMB
            )
        }
        self.events = bootstrapOutcome.events
        self.didDetectUncleanExitOnLaunch = bootstrapOutcome.detectedUncleanExit

        registerLifecycleObservers()
        if autoStart {
            start()
        }
    }

    deinit {
        probeBox.invalidateAll()
    }

    // MARK: - Public Lifecycle & Controls

    public func start() {
        guard !isMonitoring else { return }

        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        let intervalMs = Int((probeBox.pingIntervalSeconds * 1000.0).rounded())
        timer.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(100)
        )

        let probe = self.probeBox
        let store = self.diskStore
        let queue = self.watchdogQueue
        let version = self.appVersion

        timer.setEventHandler { [weak self] in
            let nowUptime = ProcessInfo.processInfo.systemUptime
            let decision = probe.evaluateTick(nowUptime: nowUptime)

            switch decision {
            case .ignore:
                break

            case .reportActiveStall(let eventID, let durationMs, let screenTag):
                let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
                let physicalMB = PerformanceWatchdogService.totalPhysicalMemoryMB()
                let freezeEvent = WatchdogDiagnosticEvent(
                    id: eventID,
                    timestamp: Date(),
                    kind: .mainThreadFreeze,
                    durationMs: durationMs,
                    screenTag: screenTag,
                    residentMemoryMB: footprintMB,
                    physicalMemoryMB: physicalMB,
                    appVersion: version,
                    note: "Main thread unresponsive for >=\(durationMs)ms while app was active."
                )
                let snapshot = store.recordOrUpdateEvent(freezeEvent, replaceID: nil)
                Task { @MainActor [weak self] in
                    self?.applyWatchdogUpdate(
                        events: snapshot.events,
                        footprintMB: footprintMB,
                        clearGeneration: snapshot.clearGeneration
                    )
                }

            case .dispatchPing(let generation):
                DispatchQueue.main.async { [weak self] in
                    let ackUptime = ProcessInfo.processInfo.systemUptime
                    guard let outcome = probe.acknowledgePing(generation: generation, nowUptime: ackUptime) else {
                        return
                    }
                    let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()

                    if let durationMs = outcome.recordedDurationMs {
                        let physicalMB = PerformanceWatchdogService.totalPhysicalMemoryMB()
                        let recoveredEvent = WatchdogDiagnosticEvent(
                            id: outcome.existingEventID ?? UUID(),
                            timestamp: Date(),
                            kind: .mainThreadFreeze,
                            durationMs: durationMs,
                            screenTag: outcome.screenTag,
                            residentMemoryMB: footprintMB,
                            physicalMemoryMB: physicalMB,
                            appVersion: version,
                            note: "Main thread stalled for \(durationMs)ms and recovered."
                        )
                        queue.async { [weak self] in
                            let snapshot = store.recordOrUpdateEvent(
                                recoveredEvent,
                                replaceID: outcome.existingEventID
                            )
                            Task { @MainActor [weak self] in
                                self?.applyWatchdogUpdate(
                                    events: snapshot.events,
                                    footprintMB: footprintMB,
                                    clearGeneration: snapshot.clearGeneration
                                )
                            }
                        }
                    } else {
                        let tag = outcome.screenTag
                        queue.async {
                            store.updateHeartbeatMetadata(
                                screenTag: tag,
                                footprintMB: footprintMB,
                                appVersion: version
                            )
                        }
                        Task { @MainActor [weak self] in
                            self?.lastKnownFootprintMB = footprintMB
                        }
                    }
                }
            }
        }

        if probeBox.beginMonitoring(with: timer) {
            timer.resume()
            isMonitoring = true
        } else {
            timer.setEventHandler {}
            timer.resume()
            timer.cancel()
        }
    }

    public func stop() {
        probeBox.stopMonitoring()
        isMonitoring = false
    }

    public func setActiveScreenTag(_ rawTag: String) {
        let clean = PerformanceWatchdogService.sanitizeScreenTag(rawTag)
        guard clean != activeScreenTag else { return }
        activeScreenTag = clean
        probeBox.setScreenTag(clean)
    }

    public func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            markForegroundActive()
        case .inactive:
            probeBox.setActive(false)
        case .background:
            markBackgroundOrCleanExit()
        @unknown default:
            break
        }
    }

    public func clearDiagnostics() {
        let isActive = probeBox.isCurrentlyActive()
        let screenTag = activeScreenTag
        let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
        let version = appVersion
        let store = diskStore

        let cleared = watchdogQueue.sync {
            store.clearAll(
                isAppActive: isActive,
                screenTag: screenTag,
                footprintMB: footprintMB,
                appVersion: version
            )
        }
        appliedClearGeneration = cleared.clearGeneration
        events = cleared.events
        didDetectUncleanExitOnLaunch = false
        lastKnownFootprintMB = footprintMB
    }

    public func exportCleanReport() -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let nowFootprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
        let physicalMB = PerformanceWatchdogService.totalPhysicalMemoryMB()
        lastKnownFootprintMB = nowFootprintMB

        let freezeCount = events.filter { $0.kind == .mainThreadFreeze }.count
        let uncleanCount = events.filter { $0.kind == .uncleanExit }.count
        let memWarnCount = events.filter { $0.kind == .memoryWarning }.count

        var lines: [String] = []
        lines.append("=== 3012 IDE Local Performance Watchdog Report ===")
        lines.append("Privacy: Local-only diagnostics (zero telemetry, zero secrets, zero user source code)")
        lines.append("GeneratedAtUTC: \(iso.string(from: Date()))")
        lines.append("AppVersion: \(appVersion)")
        lines.append("iOSVersion: \(UIDevice.current.systemVersion)")
        lines.append("ActiveScreenTag: \(activeScreenTag)")
        lines.append("MemoryFootprintMB: \(String(format: "%.1f", nowFootprintMB)) / \(String(format: "%.1f", physicalMB))")
        lines.append("WatchdogConfig: ping=\(String(format: "%.1f", probeBox.pingIntervalSeconds))s, threshold=\(String(format: "%.1f", probeBox.stallThresholdSeconds))s, retention=\(PerformanceWatchdogService.maxStoredEvents)")
        lines.append("Summary: total=\(events.count), freezes=\(freezeCount), uncleanExits=\(uncleanCount), memoryWarnings=\(memWarnCount)")
        lines.append("")

        if events.isEmpty {
            lines.append("No freeze, memory warning, or unclean-exit events recorded.")
        } else {
            for (index, event) in events.enumerated() {
                let ts = iso.string(from: event.timestamp)
                let memStr = String(format: "%.1fMB/%.1fMB", event.residentMemoryMB, event.physicalMemoryMB)
                lines.append(
                    "[\(index + 1)] \(ts) | \(event.kind.rawValue) | duration=\(event.durationMs)ms | screen=\(event.screenTag) | mem=\(memStr) | v\(event.appVersion)"
                )
                if !event.note.isEmpty {
                    lines.append("    note: \(event.note)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Memory & Sanitization Helpers

    nonisolated public static func currentMemoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let bytes = info.phys_footprint > 0 ? info.phys_footprint : info.resident_size
        return (Double(bytes) / (1024.0 * 1024.0) * 10.0).rounded() / 10.0
    }

    nonisolated public static func totalPhysicalMemoryMB() -> Double {
        let bytes = ProcessInfo.processInfo.physicalMemory
        return (Double(bytes) / (1024.0 * 1024.0) * 10.0).rounded() / 10.0
    }

    nonisolated public static func defaultStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("3012Diagnostics", isDirectory: true)
            .appendingPathComponent("watchdog.json")
    }

    nonisolated public static func sanitizeScreenTag(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "editor" }
        var filtered = String()
        filtered.reserveCapacity(min(trimmed.count, 48))
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let isAlphaNum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isSafePunct = v == 45 || v == 46 || v == 95 || v == 58 // - . _ :
            if isAlphaNum || isSafePunct {
                filtered.unicodeScalars.append(scalar)
                if filtered.count >= 48 { break }
            } else if scalar == " " || scalar == "/" {
                if !filtered.hasSuffix("-") {
                    filtered.append("-")
                    if filtered.count >= 48 { break }
                }
            }
        }
        let result = filtered.trimmingCharacters(in: CharacterSet(charactersIn: "-._:"))
        return result.isEmpty ? "editor" : result
    }

    nonisolated private static func resolveAppVersion() -> String {
        let shortVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "9.15.0"
        let buildNumber = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
        return "\(shortVersion) (\(buildNumber))"
    }

    // MARK: - UIApplication Lifecycle Wiring

    private func applyWatchdogUpdate(
        events updatedEvents: [WatchdogDiagnosticEvent],
        footprintMB: Double,
        clearGeneration: UInt64
    ) {
        self.lastKnownFootprintMB = footprintMB
        guard clearGeneration >= self.appliedClearGeneration else { return }
        self.appliedClearGeneration = clearGeneration
        self.events = updatedEvents
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        let probe = self.probeBox
        let store = self.diskStore
        let queue = self.watchdogQueue
        let version = self.appVersion

        let activeObs = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            probe.setActive(true)
            let screenTag = probe.currentScreenTag()
            let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
            queue.async {
                store.recordCleanExitState(
                    didTerminateCleanly: false,
                    screenTag: screenTag,
                    footprintMB: footprintMB,
                    appVersion: version
                )
            }
            Task { @MainActor [weak self] in
                self?.lastKnownFootprintMB = footprintMB
            }
        }
        let resignObs = center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            probe.setActive(false)
        }
        let bgObs = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            probe.setActive(false)
            let screenTag = probe.currentScreenTag()
            let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
            queue.sync {
                store.recordCleanExitState(
                    didTerminateCleanly: true,
                    screenTag: screenTag,
                    footprintMB: footprintMB,
                    appVersion: version
                )
            }
            Task { @MainActor [weak self] in
                self?.lastKnownFootprintMB = footprintMB
            }
        }
        let termObs = center.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            probe.setActive(false)
            let screenTag = probe.currentScreenTag()
            let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
            queue.sync {
                store.recordCleanExitState(
                    didTerminateCleanly: true,
                    screenTag: screenTag,
                    footprintMB: footprintMB,
                    appVersion: version
                )
            }
        }
        let memObs = center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recordMemoryWarningEvent()
            }
        }
        probeBox.installObservers([activeObs, resignObs, bgObs, termObs, memObs])
    }

    private func markForegroundActive() {
        probeBox.setActive(true)
        let screenTag = activeScreenTag
        let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
        let version = appVersion
        let store = diskStore
        lastKnownFootprintMB = footprintMB
        watchdogQueue.async {
            store.recordCleanExitState(
                didTerminateCleanly: false,
                screenTag: screenTag,
                footprintMB: footprintMB,
                appVersion: version
            )
        }
    }

    private func markBackgroundOrCleanExit() {
        probeBox.setActive(false)
        let screenTag = activeScreenTag
        let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
        let version = appVersion
        let store = diskStore
        lastKnownFootprintMB = footprintMB
        watchdogQueue.sync {
            store.recordCleanExitState(
                didTerminateCleanly: true,
                screenTag: screenTag,
                footprintMB: footprintMB,
                appVersion: version
            )
        }
    }

    private func recordMemoryWarningEvent() {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        guard probeBox.shouldRecordMemoryWarning(nowUptime: nowUptime) else { return }

        let footprintMB = PerformanceWatchdogService.currentMemoryFootprintMB()
        let physicalMB = PerformanceWatchdogService.totalPhysicalMemoryMB()
        let screenTag = activeScreenTag
        let version = appVersion
        let store = diskStore
        lastKnownFootprintMB = footprintMB

        let warningEvent = WatchdogDiagnosticEvent(
            timestamp: Date(),
            kind: .memoryWarning,
            durationMs: 0,
            screenTag: screenTag,
            residentMemoryMB: footprintMB,
            physicalMemoryMB: physicalMB,
            appVersion: version,
            note: "Received iOS low-memory warning while app was running."
        )

        watchdogQueue.async { [weak self] in
            let snapshot = store.recordOrUpdateEvent(warningEvent, replaceID: nil)
            Task { @MainActor [weak self] in
                self?.applyWatchdogUpdate(
                    events: snapshot.events,
                    footprintMB: footprintMB,
                    clearGeneration: snapshot.clearGeneration
                )
            }
        }
    }
}
