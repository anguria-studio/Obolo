import Foundation
import Observation
import OboloCore
import UIKit
import UserNotifications

/// Which subscription a tapped reminder asks for, until it is shown.
@MainActor
@Observable
final class ReminderRoute {
    static let shared = ReminderRoute()

    var subscription: Subscription.ID?
    /// Moves when a tap wants whatever is open over a screen to close, if it can.
    var roomWanted = 0

    /// How many things are presented over the app's root.
    static var depth: Int {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        var count = 0
        var top = window?.rootViewController?.presentedViewController
        while let next = top {
            count += 1
            top = next.presentedViewController
        }
        return count
    }
}

/// Set as the center's delegate before the app has launched: a tap that launches it is
/// delivered then.
final class ReminderTaps: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = ReminderTaps()

    /// Shown with the app open too: it does not say by itself that a payment is near.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let raw = response.notification.request.content.userInfo["subscriptionID"] as? String, let id = UUID(uuidString: raw)
        else { return }
        await MainActor.run { ReminderRoute.shared.subscription = id }
    }
}
