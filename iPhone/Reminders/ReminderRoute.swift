import Observation
import OboloCore

/// The latest reminder tap and the request to make room for its detail.
@MainActor
@Observable
final class ReminderRoute {
    static let shared = ReminderRoute()

    var subscription: Subscription.ID?
    private(set) var roomWanted: Subscription.ID?

    var isWaitingForRoom: Bool { roomWanted != nil && roomWanted == subscription }

    func requestRoom(showing: Subscription.ID?, isAvailable: (Subscription.ID) -> Bool) -> Subscription.ID? {
        guard let subscription else { return nil }
        guard subscription != showing, isAvailable(subscription) else {
            consume(subscription)
            return nil
        }
        roomWanted = subscription
        return subscription
    }

    /// Waiting for the current sheet to close may have let a newer tap arrive.
    @discardableResult
    func consume(_ id: Subscription.ID) -> Bool {
        guard subscription == id else { return false }
        subscription = nil
        roomWanted = nil
        return true
    }
}
