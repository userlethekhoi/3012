import AVFoundation
import Foundation
import Combine
import Speech

/// On-device / Apple Speech voice dictation controller for the AI Agent composer.
/// Yields `AudioKeepAliveCoordinator` cleanly while recording and restores it on stop.
@MainActor
public final class VoiceDictationService: ObservableObject {
    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var errorMessage: String? = nil

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var didPauseKeepAlive: Bool = false
    private var isStarting: Bool = false
    private var activeSessionID: UUID? = nil

    public init() {}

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
        didPauseKeepAlive = true

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            self.audioEngine = engine
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            self.recognitionRequest = request

            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }

            engine.prepare()
            try engine.start()

            self.recognizer = rec
            self.isRecording = true

            self.recognitionTask = rec.recognitionTask(with: request) { [weak self] result, error in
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
        } catch {
            stop()
            errorMessage = L10n.tr("Không thể bật Micro: ", "Could not start microphone: ") + error.localizedDescription
        }
    }

    public func stop() {
        activeSessionID = nil
        isStarting = false
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine = nil

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil
        recognizer = nil

        if isRecording || didPauseKeepAlive {
            isRecording = false
            didPauseKeepAlive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            AudioKeepAliveCoordinator.shared.resumeAfterMicrophoneCapture()
        }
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
