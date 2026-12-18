import Combine
import Foundation
import UIKit
import UserNotifications

private final class BackgroundTaskIDBox: @unchecked Sendable {
    var taskID: UIBackgroundTaskIdentifier = .invalid
}

/// Coordinates iOS background execution assertions, optional silent audio keep-alive
/// (via `AudioKeepAliveCoordinator`), background completion notifications, and tactile
/// haptic feedback for long-running AI Coding Agent turns.
@MainActor
public final class AgentBackgroundCoordinator: ObservableObject {
    public static let shared = AgentBackgroundCoordinator()

    public static let openAIChatNotification = Notification.Name("3012.notification.openAIChat")

    private static let enableBackgroundExecutionKey = "3012.ai.enableBackgroundExecution.v1"
    private static let notificationAuthorizationPromptedKey = "3012.ai.notificationAuthorizationPrompted.v1"

    @Published public var enableBackgroundExecution: Bool {
        didSet {
            UserDefaults.standard.set(enableBackgroundExecution, forKey: Self.enableBackgroundExecutionKey)
            syncKeepAliveForActiveJobs()
        }
    }

    @Published public private(set) var isBackgroundKeepAliveActive: Bool = false
    @Published public private(set) var activeJobCount: Int = 0

    private var activeJobIDs: Set<UUID> = []
    private var activeJobLabels: [UUID: String] = [:]
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundTaskBox: BackgroundTaskIDBox?
    private var lifecycleObservers: [NSObjectProtocol] = []

    private init() {
        let stored = UserDefaults.standard.object(forKey: Self.enableBackgroundExecutionKey) as? Bool
        self.enableBackgroundExecution = stored ?? true
        registerLifecycleObservers()
    }

    public func beginJob(id: UUID, label: String) {
        activeJobIDs.insert(id)
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        activeJobLabels[id] = trimmedLabel.isEmpty ? "AIAgent" : trimmedLabel
        activeJobCount = activeJobIDs.count

        acquireBackgroundTaskIfNeeded()
        syncKeepAliveForActiveJobs()
        requestNotificationAuthorizationLazilyOnce()
    }

    public func endJob(id: UUID) {
        activeJobIDs.remove(id)
        activeJobLabels.removeValue(forKey: id)
        activeJobCount = activeJobIDs.count

        if activeJobIDs.isEmpty {
            _ = AudioKeepAliveCoordinator.shared.setAIAgentKeepAlive(false)
            endBackgroundTaskIfNeeded()
            isBackgroundKeepAliveActive = false
        }
    }

    public func notifyIfBackgrounded(title: String, body: String) {
        guard UIApplication.shared.applicationState != .active else {
            return
        }
        let safeTitle = Self.sanitizedNotificationText(title, maxLength: 80)
        let safeBody = Self.sanitizedNotificationText(body, maxLength: 160)
        guard !safeTitle.isEmpty || !safeBody.isEmpty else {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = safeTitle.isEmpty ? "3012" : safeTitle
        content.body = safeBody
        content.sound = .default
        content.userInfo = ["route": Self.openAIChatNotification.rawValue]

        let request = UNNotificationRequest(
            identifier: "3012.ai.agent.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    public func triggerLightHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
    }

    public func triggerMediumHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.prepare()
        generator.impactOccurred()
    }

    public func triggerSuccessHaptic() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }

    // MARK: - Private Helpers

    private func syncKeepAliveForActiveJobs() {
        guard !activeJobIDs.isEmpty else {
            _ = AudioKeepAliveCoordinator.shared.setAIAgentKeepAlive(false)
            isBackgroundKeepAliveActive = false
            return
        }

        if enableBackgroundExecution {
            isBackgroundKeepAliveActive = AudioKeepAliveCoordinator.shared.setAIAgentKeepAlive(true)
        } else {
            _ = AudioKeepAliveCoordinator.shared.setAIAgentKeepAlive(false)
            isBackgroundKeepAliveActive = false
        }
    }

    private func acquireBackgroundTaskIfNeeded() {
        guard backgroundTaskID == .invalid else { return }
        let box = BackgroundTaskIDBox()
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "3012.AIAgent") { [weak self] in
            let expiredTaskID = box.taskID
            box.taskID = .invalid
            if expiredTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(expiredTaskID)
            }
            Task { @MainActor [weak self] in
                guard let self, self.backgroundTaskID == expiredTaskID else { return }
                self.backgroundTaskID = .invalid
                if self.backgroundTaskBox === box {
                    self.backgroundTaskBox = nil
                }
            }
        }
        box.taskID = taskID
        backgroundTaskBox = box
        backgroundTaskID = taskID
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskID != .invalid else { return }
        let taskToEnd = backgroundTaskID
        backgroundTaskID = .invalid
        backgroundTaskBox?.taskID = .invalid
        backgroundTaskBox = nil
        UIApplication.shared.endBackgroundTask(taskToEnd)
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default

        let backgroundObserver = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.activeJobIDs.isEmpty else { return }
                self.acquireBackgroundTaskIfNeeded()
                if self.enableBackgroundExecution {
                    AudioKeepAliveCoordinator.shared.ensurePlayingIfRequested()
                    self.isBackgroundKeepAliveActive = AudioKeepAliveCoordinator.shared.isActive
                }
            }
        }
        lifecycleObservers.append(backgroundObserver)

        let foregroundObserver = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.activeJobIDs.isEmpty {
                    self.endBackgroundTaskIfNeeded()
                    self.isBackgroundKeepAliveActive = false
                } else {
                    self.syncKeepAliveForActiveJobs()
                }
            }
        }
        lifecycleObservers.append(foregroundObserver)
    }

    private func requestNotificationAuthorizationLazilyOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.notificationAuthorizationPromptedKey) else {
            return
        }
        defaults.set(true, forKey: Self.notificationAuthorizationPromptedKey)

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    private static func sanitizedNotificationText(_ raw: String, maxLength: Int) -> String {
        guard maxLength > 0 else { return "" }

        var collapsed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !collapsed.isEmpty else { return "" }

        let redactionPatterns: [String] = [
            #"Bearer\s+[A-Za-z0-9._\-]{12,}"#,
            #"\b(sk-[A-Za-z0-9_\-]{12,}|ghp_[A-Za-z0-9]{12,}|github_pat_[A-Za-z0-9_]{12,}|glpat-[A-Za-z0-9_\-]{12,}|AIza[A-Za-z0-9_\-]{16,})\b"#
        ]
        for pattern in redactionPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let fullRange = NSRange(collapsed.startIndex..<collapsed.endIndex, in: collapsed)
                collapsed = regex.stringByReplacingMatches(
                    in: collapsed,
                    options: [],
                    range: fullRange,
                    withTemplate: "[REDACTED]"
                )
            }
        }

        if collapsed.count <= maxLength {
            return collapsed
        }
        if maxLength <= 3 {
            return String(collapsed.prefix(maxLength))
        }
        return String(collapsed.prefix(maxLength - 3)) + "..."
    }
}
