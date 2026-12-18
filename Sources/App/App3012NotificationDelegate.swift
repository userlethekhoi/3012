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
        Task { @MainActor in
            if route == AgentBackgroundCoordinator.openAIChatNotification.rawValue {
                Self.pendingOpenAIChatOnAppear = true
                NotificationCenter.default.post(
                    name: AgentBackgroundCoordinator.openAIChatNotification,
                    object: nil
                )
            }
        }
        completionHandler()
    }
}
