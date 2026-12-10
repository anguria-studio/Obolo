import Observation
import OboloCore

/// The latest reminder tap and the request to make room for its detail.
@MainActor
@Observable
final class ReminderRoute {
    static let shared = ReminderRoute()

    var subscription: Subscription.ID?
    /// Set when the user taps an Import completion notification so the root shell opens Import.
    var wantsImport = false
    private(set) var roomWanted: Subscription.ID?

    var isWaitingForRoom: Bool { roomWanted != nil && roomWanted == subscription }

    enum Cover {
        case none, panelOrSettings, form, dismissing
        case detail(Subscription.ID)
    }

    enum Action: Equatable {
        case dismissCover
        case showDetail(Subscription.ID)
    }

    /// Called when a tap arrives, the library loads, or a cover finishes dismissing.
    func next(under cover: Cover, isAvailable: (Subscription.ID) -> Bool) -> Action? {
        guard let id = subscription else { return nil }
        guard isAvailable(id) else {
            clear()
            return nil
        }
        switch cover {
        case .none:
            clear()
            return .showDetail(id)
        case .panelOrSettings:
            return .dismissCover
        case .detail(id):
            clear()
        case .detail:
            // Detail owns its nested editor and knows when it can safely dismiss.
            roomWanted = id
        case .form, .dismissing:
            break
        }
        return nil
    }

    private func clear() {
        subscription = nil
        roomWanted = nil
    }
}
