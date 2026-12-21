import Foundation
import OboloImport
import UserNotifications

/// Set as the center's delegate before the app has launched: a tap that launches it is
/// delivered then.
final class ReminderTaps: NSObject, UNUserNotificationCenterDelegate, Sendable {
    @MainActor static let shared = ReminderTaps(route: .shared)
    private let route: ReminderRoute

    init(route: ReminderRoute) {
        self.route = route
    }

    /// Shown with the app open too: it does not say by itself that a payment is near.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    // The async delegate can return on a worker thread after MainActor.run. UIKit
    // restores the scene snapshot from the completion handler, so finish on main too.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        respond(
            actionIdentifier: response.actionIdentifier,
            userInfo: response.notification.request.content.userInfo,
            completionHandler: completionHandler
        )
    }

    nonisolated func respond(
        actionIdentifier: String, userInfo: [AnyHashable: Any],
        completionHandler: @escaping @Sendable () -> Void
    ) {
        let isImport = userInfo[MailFinderPresentation.endNoticeKey] as? Bool == true
        let id = (userInfo["subscriptionID"] as? String).flatMap(UUID.init(uuidString:))
        Task { @MainActor [route] in
            defer { completionHandler() }
            guard actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
            if isImport {
                route.wantsImport = true
            } else if let id {
                route.subscription = id
            }
        }
    }
}
