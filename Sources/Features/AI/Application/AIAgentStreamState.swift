import Foundation
import Combine
import Darwin
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Decoupled observable streaming state updated with 55ms coalescing so high-frequency SSE chunks
/// never trigger full-app SwiftUI redraws on `MainIDEWorkspaceView` / `AIAgentService`.
@MainActor
public final class AIAgentStreamState: ObservableObject {
    @Published public var activeMessageID: UUID? = nil
    @Published public var streamingText: String = ""
    @Published public var streamingReasoning: String = ""
    @Published public var liveStatus: String? = nil
    @Published public var isStreaming: Bool = false
    @Published public var tick: Int = 0

    private static let coalesceIntervalSec: Double = 0.055
    private var bufferedText: String = ""
    private var bufferedReasoning: String = ""
    private var hasPendingChanges: Bool = false
    private var lastFlushTime: Double = 0
    private var pendingFlushTask: Task<Void, Never>? = nil

    public init() {}

    public func begin(messageID: UUID) {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        bufferedText = ""
        bufferedReasoning = ""
        hasPendingChanges = false
        lastFlushTime = 0
        activeMessageID = messageID
        streamingText = ""
        streamingReasoning = ""
        liveStatus = nil
        isStreaming = true
        tick &+= 1
    }

    public func setStatus(_ status: String?) {
        if liveStatus != status {
            liveStatus = status
            tick &+= 1
        }
    }

    public func appendBuffered(text: String = "", reasoning: String = "") {
        guard isStreaming else { return }
        var changed = false
        if !text.isEmpty {
            bufferedText += text
            changed = true
        }
        if !reasoning.isEmpty {
            bufferedReasoning += reasoning
            changed = true
        }
        guard changed else { return }
        hasPendingChanges = true
        scheduleCoalescedFlushIfNeeded()
    }

    public func setBuffered(text: String, reasoning: String = "") {
        guard isStreaming else { return }
        if bufferedText != text || bufferedReasoning != reasoning {
            bufferedText = text
            bufferedReasoning = reasoning
            hasPendingChanges = true
            scheduleCoalescedFlushIfNeeded()
        }
    }

    public func flushNow() {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        guard hasPendingChanges else { return }
        hasPendingChanges = false
        lastFlushTime = CFAbsoluteTimeGetCurrent()
        streamingText = bufferedText
        streamingReasoning = bufferedReasoning
        if !bufferedText.isEmpty && liveStatus != nil {
            liveStatus = nil
        }
        tick &+= 1
    }

    public func finish() {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        hasPendingChanges = false
        bufferedText = ""
        bufferedReasoning = ""
        lastFlushTime = 0
        if isStreaming || activeMessageID != nil || !streamingText.isEmpty || !streamingReasoning.isEmpty || liveStatus != nil {
            isStreaming = false
            activeMessageID = nil
            streamingText = ""
            streamingReasoning = ""
            liveStatus = nil
            tick &+= 1
        }
    }

    private func scheduleCoalescedFlushIfNeeded() {
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastFlushTime
        if lastFlushTime == 0 || elapsed >= Self.coalesceIntervalSec {
            flushNow()
            return
        }
        guard pendingFlushTask == nil else { return }
        let remainingSec = max(0.005, Self.coalesceIntervalSec - elapsed)
        let delayNs = UInt64(remainingSec * 1_000_000_000)
        pendingFlushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNs)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.pendingFlushTask = nil
            self.flushNow()
        }
    }
}
