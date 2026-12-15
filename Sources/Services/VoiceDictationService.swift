import AVFoundation
import Foundation
import Combine
import Speech

private final class VoiceDictationCleanupBox: @unchecked Sendable {
    private let lock = NSLock()
    private var audioEngine: AVAudioEngine?
    private var hasInstalledTap: Bool = false
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var observers: [NSObjectProtocol] = []
    private var didPauseKeepAlive: Bool = false

    func setDidPauseKeepAlive(_ value: Bool) {
        lock.lock()
        didPauseKeepAlive = value
        lock.unlock()
    }

    func setAudioEngine(_ engine: AVAudioEngine?, hasInstalledTap: Bool) {
        lock.lock()
        audioEngine = engine
        self.hasInstalledTap = hasInstalledTap
        lock.unlock()
    }

    func setRecognitionRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        recognitionRequest = request
        lock.unlock()
    }

    func setRecognitionTask(_ task: SFSpeechRecognitionTask?) {
        lock.lock()
        recognitionTask = task
        lock.unlock()
    }

    func replaceObservers(_ newObservers: [NSObjectProtocol]) {
        lock.lock()
        let previous = observers
        observers = newObservers
        lock.unlock()
        for obs in previous {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func teardown() -> Bool {
        lock.lock()
        let engine = audioEngine
        let installedTap = hasInstalledTap
        let request = recognitionRequest
        let task = recognitionTask
        let currentObservers = observers
        let wasPaused = didPauseKeepAlive
        audioEngine = nil
        hasInstalledTap = false
        recognitionRequest = nil
        recognitionTask = nil
        observers = []
        didPauseKeepAlive = false
        lock.unlock()

        for obs in currentObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        if let engine {
            engine.stop()
            if installedTap {
                engine.inputNode.removeTap(onBus: 0)
            }
        }
        request?.endAudio()
        task?.cancel()
        return wasPaused
    }
}

/// On-device / Apple Speech voice dictation controller for the AI Agent composer.
/// Yields `AudioKeepAliveCoordinator` cleanly while recording and restores it on stop.
@MainActor
public final class VoiceDictationService: ObservableObject {
    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var errorMessage: String? = nil

    private let cleanupBox = VoiceDictationCleanupBox()
    private var recognizer: SFSpeechRecognizer?
    private var isStarting: Bool = false
    private var activeSessionID: UUID? = nil

    public init() {}

    deinit {
        let shouldResumeKeepAlive = cleanupBox.teardown()
        if shouldResumeKeepAlive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            Task { @MainActor in
                AudioKeepAliveCoordinator.shared.resumeAfterMicrophoneCapture()
            }
        }
    }

    public func toggle(localeIdentifier: String, onTranscript: @escaping @MainActor (String) -> Void) {
        if isRecording || isStarting {
            stop()
        } else {
            Task { @MainActor in
                await start(localeIdentifier: localeIdentifier, onTranscript: onTranscript)
            }
        }
    }

    public func start(localeIdentifier: String, onTranscript: @escaping @MainActor (String) -> Void) async {
        guard !isRecording && !isStarting else { return }
        let sessionID = UUID()
        isStarting = true
        activeSessionID = sessionID
        errorMessage = nil
        defer {
            if activeSessionID == sessionID {
                isStarting = false
            }
        }

        let speechAllowed = await requestSpeechAuthorization()
        guard activeSessionID == sessionID else { return }
        guard speechAllowed else {
            isStarting = false
            activeSessionID = nil
            errorMessage = L10n.tr(
                "Chưa được cấp quyền nhận diện giọng nói trong Cài đặt iOS.",
                "Speech recognition permission was denied in iOS Settings."
            )
            return
        }

        let micAllowed = await requestMicrophonePermission()
        guard activeSessionID == sessionID else { return }
        guard micAllowed else {
            isStarting = false
            activeSessionID = nil
            errorMessage = L10n.tr(
                "Chưa được cấp quyền Micro trong Cài đặt iOS.",
                "Microphone permission was denied in iOS Settings."
            )
            return
        }

        let locale = Locale(identifier: localeIdentifier)
        let rec = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer()
        guard let rec, rec.isAvailable else {
            isStarting = false
            activeSessionID = nil
            errorMessage = L10n.tr(
                "Bộ nhận diện giọng nói hiện không khả dụng trên thiết bị.",
                "Speech recognizer is currently unavailable on this device."
            )
            return
        }

        AISpeechService.shared.stop()
        AudioKeepAliveCoordinator.shared.pauseForMicrophoneCapture()
        cleanupBox.setDidPauseKeepAlive(true)

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            cleanupBox.setAudioEngine(engine, hasInstalledTap: false)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            cleanupBox.setRecognitionRequest(request)

            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 && format.channelCount > 0 else {
                stop()
                errorMessage = L10n.tr(
                    "Không phát hiện định dạng âm thanh đầu vào hợp lệ từ Micro. Hãy thử lại.",
                    "Microphone input audio format is unavailable. Please try again."
                )
                return
            }
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            cleanupBox.setAudioEngine(engine, hasInstalledTap: true)

            registerRecordingObservers(for: engine, sessionID: sessionID)

            engine.prepare()
            try engine.start()

            self.recognizer = rec
            self.isRecording = true

            let task = rec.recognitionTask(with: request) { [weak self] result, error in
                let transcript = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal ?? false
                let errDesc = error?.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self, self.activeSessionID == sessionID else { return }
                    if let transcript, !transcript.isEmpty {
                        onTranscript(transcript)
                    }
                    if isFinal || errDesc != nil {
                        if let errDesc, self.isRecording {
                            self.errorMessage = errDesc
                        }
                        self.stop()
                    }
                }
            }
            cleanupBox.setRecognitionTask(task)
        } catch {
            stop()
            errorMessage = L10n.tr("Không thể bật Micro: ", "Could not start microphone: ") + error.localizedDescription
        }
    }

    public func stop() {
        stop(fromInterruption: false)
    }

    private func stop(fromInterruption: Bool) {
        activeSessionID = nil
        isStarting = false
        let wasPausedKeepAlive = cleanupBox.teardown()
        recognizer = nil

        if isRecording || wasPausedKeepAlive {
            isRecording = false
            if fromInterruption {
                AudioKeepAliveCoordinator.shared.resumeAfterMicrophoneCapture(deferSessionSync: true)
            } else {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                AudioKeepAliveCoordinator.shared.resumeAfterMicrophoneCapture()
            }
        }
    }

    private func registerRecordingObservers(for engine: AVAudioEngine, sessionID: UUID) {
        let center = NotificationCenter.default
        let interruptionObs = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let typeVal = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard let typeVal,
                  AVAudioSession.InterruptionType(rawValue: typeVal) == .began else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionID == sessionID else { return }
                self.stop(fromInterruption: true)
            }
        }
        let configChangeObs = center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionID == sessionID else { return }
                self.stop()
            }
        }
        cleanupBox.replaceObservers([interruptionObs, configChangeObs])
    }

    private func requestSpeechAuthorization() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: return true
            case .denied: return false
            case .undetermined:
                return await AVAudioApplication.requestRecordPermission()
            @unknown default:
                return false
            }
        } else {
            return await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
    }
}
