import AVFoundation
import Foundation

private final class AudioKeepAliveObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []

    var isEmpty: Bool {
        lock.lock()
        let empty = tokens.isEmpty
        lock.unlock()
        return empty
    }

    func replace(with newTokens: [NSObjectProtocol]) {
        lock.lock()
        let previous = tokens
        tokens = newTokens
        lock.unlock()
        for token in previous {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func removeAll() {
        lock.lock()
        let current = tokens
        tokens = []
        lock.unlock()
        for token in current {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

/// Single shared coordinator for optional silent audio background keep-alive across
/// `LiveServerService`, `LocalDaemonService`, `AgentBackgroundCoordinator`, and SSH port forwarding.
/// Prevents overlapping `AVAudioPlayer` instances and cleanly deactivates `AVAudioSession`
/// when no service needs keep-alive or while the microphone is temporarily active for voice dictation.
@MainActor
public final class AudioKeepAliveCoordinator {
    public static let shared = AudioKeepAliveCoordinator()

    private var liveServerRequested = false
    private var daemonRequested = false
    private var aiAgentRequested = false
    private var sshTunnelRequested: Bool = false
    private var pausedForMicrophone = false
    private var speechPlaybackActive = false
    private var isAudioInterrupted = false
    private var silentAudioPlayer: AVAudioPlayer?
    private let observerBox = AudioKeepAliveObserverBox()

    public private(set) var isActive: Bool = false

    public var isPausedForMicrophone: Bool {
        pausedForMicrophone
    }

    public var isAIAgentKeepAliveRequested: Bool {
        aiAgentRequested
    }

    private init() {}

    deinit {
        observerBox.removeAll()
    }

    @discardableResult
    public func setLiveServerKeepAlive(_ enabled: Bool) -> Bool {
        liveServerRequested = enabled
        syncAudioState()
        return enabled && isActive
    }

    @discardableResult
    public func setDaemonKeepAlive(_ enabled: Bool) -> Bool {
        daemonRequested = enabled
        syncAudioState()
        return enabled && isActive
    }

    @discardableResult
    public func setAIAgentKeepAlive(_ enabled: Bool) -> Bool {
        aiAgentRequested = enabled
        syncAudioState()
        return enabled && isActive
    }

    @discardableResult
    public func setSSHTunnelKeepAlive(_ active: Bool) -> Bool {
        sshTunnelRequested = active
        syncAudioState()
        return active && isActive
    }

    /// Re-assert playback after returning from an OS interruption or entering background.
    public func ensurePlayingIfRequested() {
        isAudioInterrupted = false
        syncAudioState()
    }

    /// Tracks active TTS playback so silent keep-alive teardown never deactivates the shared audio session mid-utterance.
    public func setSpeechPlaybackActive(_ active: Bool, deferSessionSync: Bool = false) {
        guard speechPlaybackActive != active else { return }
        speechPlaybackActive = active
        if !deferSessionSync && !isAudioInterrupted {
            syncAudioState()
        }
    }

    /// Temporarily yields `AVAudioSession` so speech recognition / microphone recording can use `.record`.
    public func pauseForMicrophoneCapture() {
        pausedForMicrophone = true
        silentAudioPlayer?.stop()
        silentAudioPlayer = nil
        isActive = false
    }

    /// Restores keep-alive playback after microphone capture finishes.
    public func resumeAfterMicrophoneCapture(deferSessionSync: Bool = false) {
        pausedForMicrophone = false
        if !deferSessionSync {
            isAudioInterrupted = false
            syncAudioState()
        } else if shouldBeActive {
            registerObserversIfNeeded()
            isAudioInterrupted = true
        }
    }

    private var anyServiceRequested: Bool {
        liveServerRequested || daemonRequested || aiAgentRequested || sshTunnelRequested
    }

    private var shouldBeActive: Bool {
        !pausedForMicrophone && anyServiceRequested
    }

    private func syncAudioState() {
        if shouldBeActive {
            registerObserversIfNeeded()
            if isAudioInterrupted {
                isActive = false
                return
            }
            if let existing = silentAudioPlayer {
                if !existing.isPlaying {
                    let session = AVAudioSession.sharedInstance()
                    try? session.setCategory(
                        .playback,
                        mode: speechPlaybackActive ? .spokenAudio : .default,
                        options: speechPlaybackActive ? [.mixWithOthers, .duckOthers] : [.mixWithOthers]
                    )
                    var didActivate = false
                    do {
                        try session.setActive(true)
                        didActivate = true
                    } catch {
                        didActivate = false
                    }
                    if !existing.play(), didActivate, !speechPlaybackActive, !pausedForMicrophone {
                        try? session.setActive(false, options: .notifyOthersOnDeactivation)
                    }
                }
                isActive = existing.isPlaying
                return
            }
            var activatedSession = false
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(
                    .playback,
                    mode: speechPlaybackActive ? .spokenAudio : .default,
                    options: speechPlaybackActive ? [.mixWithOthers, .duckOthers] : [.mixWithOthers]
                )
                try session.setActive(true)
                activatedSession = true
                let player = try AVAudioPlayer(data: Self.makeSilentWAVData())
                player.numberOfLoops = -1
                player.volume = 0.0
                player.prepareToPlay()
                let started = player.play()
                if started {
                    silentAudioPlayer = player
                    isActive = true
                } else {
                    if !speechPlaybackActive && !pausedForMicrophone {
                        try? session.setActive(false, options: .notifyOthersOnDeactivation)
                    }
                    silentAudioPlayer = nil
                    isActive = false
                }
            } catch {
                if activatedSession && !speechPlaybackActive && !pausedForMicrophone {
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                }
                isActive = false
            }
        } else {
            isAudioInterrupted = false
            silentAudioPlayer?.stop()
            silentAudioPlayer = nil
            if !anyServiceRequested {
                removeObservers()
            }
            let wasActive = isActive
            isActive = false
            if wasActive && !speechPlaybackActive && !pausedForMicrophone {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func registerObserversIfNeeded() {
        guard observerBox.isEmpty else { return }
        let center = NotificationCenter.default
        let audioSession = AVAudioSession.sharedInstance()

        let interruptionObs = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: audioSession,
            queue: .main
        ) { [weak self] notification in
            let typeVal = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optVal = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self,
                      let raw = typeVal,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                switch type {
                case .began:
                    self.isAudioInterrupted = true
                    self.isActive = false
                case .ended:
                    self.isAudioInterrupted = false
                    let opts = AVAudioSession.InterruptionOptions(rawValue: optVal ?? 0)
                    if opts.contains(.shouldResume) || self.shouldBeActive {
                        self.syncAudioState()
                    }
                @unknown default:
                    break
                }
            }
        }

        let routeChangeObs = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: audioSession,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.shouldBeActive, !self.isAudioInterrupted else { return }
                let isActuallyPlaying = self.silentAudioPlayer?.isPlaying ?? false
                if !isActuallyPlaying {
                    self.syncAudioState()
                }
            }
        }

        let mediaResetObs = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isAudioInterrupted = false
                self.silentAudioPlayer?.stop()
                self.silentAudioPlayer = nil
                self.isActive = false
                if self.shouldBeActive {
                    self.syncAudioState()
                }
            }
        }

        observerBox.replace(with: [interruptionObs, routeChangeObs, mediaResetObs])
    }

    private func removeObservers() {
        observerBox.removeAll()
    }

    private static func makeSilentWAVData() -> Data {
        let sampleRate: UInt32 = 8000
        let numSamples: UInt32 = sampleRate // 1 second of 16-bit mono silence
        let dataSize: UInt32 = numSamples * 2
        let chunkSize: UInt32 = 36 + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        var cs = chunkSize.littleEndian
        data.append(Data(bytes: &cs, count: 4))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        var subchunk1: UInt32 = UInt32(16).littleEndian
        data.append(Data(bytes: &subchunk1, count: 4))
        var audioFmt: UInt16 = UInt16(1).littleEndian
        data.append(Data(bytes: &audioFmt, count: 2))
        var channels: UInt16 = UInt16(1).littleEndian
        data.append(Data(bytes: &channels, count: 2))
        var sr = sampleRate.littleEndian
        data.append(Data(bytes: &sr, count: 4))
        var byteRate = (sampleRate * 2).littleEndian
        data.append(Data(bytes: &byteRate, count: 4))
        var blockAlign: UInt16 = UInt16(2).littleEndian
        data.append(Data(bytes: &blockAlign, count: 2))
        var bitsPerSample: UInt16 = UInt16(16).littleEndian
        data.append(Data(bytes: &bitsPerSample, count: 2))
        data.append(contentsOf: "data".utf8)
        var ds = dataSize.littleEndian
        data.append(Data(bytes: &ds, count: 4))
        data.append(Data(count: Int(dataSize)))
        return data
    }
}
