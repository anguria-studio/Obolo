import Foundation
import UserNotifications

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
