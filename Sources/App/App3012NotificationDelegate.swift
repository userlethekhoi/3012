import Combine
import Darwin
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Runestone

final class App3012NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = App3012NotificationDelegate()

    @MainActor static var pendingOpenAIChatOnAppear: Bool = false

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let route = response.notification.request.content.userInfo["route"] as? String
        let action = response.actionIdentifier
        let daemon = response.notification.request.trigger is UNPushNotificationTrigger ? nil :
            (response.notification.request.content.userInfo["daemon"] as? String).flatMap(UUID.init(uuidString:))
        Task { @MainActor in
            defer { completionHandler() }
            if let daemon {
                DaemonNotifications.respond(action: action, id: daemon)
            } else if route == "release" {
                UserDefaults.standard.set(true, forKey: "3012.pendingCheck")
                NotificationCenter.default.post(name: CloudDeviceUpdates.check, object: nil)
            }
            if route == AgentBackgroundCoordinator.openAIChatNotification.rawValue {
                Self.pendingOpenAIChatOnAppear = true
                NotificationCenter.default.post(
                    name: AgentBackgroundCoordinator.openAIChatNotification,
                    object: nil
                )
            }
        }
    }
}
