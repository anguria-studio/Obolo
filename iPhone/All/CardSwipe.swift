import CoreGraphics

/// The rules of a card swiped open in All, without the view: how far it moves, where it comes
/// to rest, and when a drag is a swipe at all. The card moves left only: its actions are behind
/// its trailing edge.
enum CardSwipe {
    /// One action's width; it is as tall as the card.
    static let actionWidth: CGFloat = 70
    /// Between the two actions, and between the card and the first.
    static let spacing: CGFloat = 6
    /// Open, the card is this far to the left: two actions and the room beside each.
    static let openWidth: CGFloat = 2 * (actionWidth + spacing)
    /// Past this share of the card's width the last action runs as the finger lifts.
    static let fullShare: CGFloat = 0.6

    /// Where a card lifted at `offset` (zero or less) comes to rest.
    enum Rest: Equatable {
        case closed, open
        /// Open, and the last action runs.
        case full
    }

    /// Where the card is while a finger moves it: `translation` from where it rested, never to
    /// the right of closed and never past its own width.
    static func offset(translation: CGFloat, isOpen: Bool, width: CGFloat) -> CGFloat {
        let start = isOpen ? -openWidth : 0
        return min(0, max(-max(width, openWidth), start + translation))
    }

    /// Far enough to run the last action as the finger lifts.
    static func isFull(_ offset: CGFloat, width: CGFloat) -> Bool {
        width > 0 && -offset > width * fullShare
    }

    /// Past half the actions' width it stays open; short of it, it closes.
    static func rest(after offset: CGFloat, width: CGFloat) -> Rest {
        if isFull(offset, width: width) { return .full }
        return -offset > openWidth / 2 ? .open : .closed
    }

    /// A drag takes the card only when it is clearly sideways, so that the list still scrolls
    /// under a finger that goes up or down. A closed card does not move right.
    static func takesDrag(dx: CGFloat, dy: CGFloat, isOpen: Bool) -> Bool {
        guard abs(dx) > abs(dy) * 1.5 else { return false }
        return isOpen || dx < 0
    }

    /// The two actions' widths with `reveal` points uncovered: each its own width until the
    /// card has gone past them, then the last grows into the room; past the full mark it takes
    /// all of it and the first is gone under it.
    static func widths(reveal: CGFloat, isFull: Bool) -> (first: CGFloat, last: CGFloat) {
        let room = max(0, reveal - spacing)
        if isFull { return (0, room) }
        return (actionWidth, max(actionWidth, room - actionWidth - spacing))
    }
}

/// What a swiped card offers, first to last.
enum AllSwipeAction: Equatable {
    case cancel, reactivate, delete

    var title: String {
        switch self {
        case .cancel: "Cancel"
        case .reactivate: "Reactivate"
        case .delete: "Delete"
        }
    }

    /// What VoiceOver offers in its place.
    var spokenTitle: String {
        switch self {
        case .cancel: "Mark as cancelled"
        case .reactivate: "Reactivate"
        case .delete: "Delete"
        }
    }

    var symbol: String {
        switch self {
        case .cancel: "nosign"
        case .reactivate: "arrow.uturn.backward"
        case .delete: "trash"
        }
    }

    /// A billing one is cancelled; a cancelled one comes back. Either can go.
    static func actions(isBilling: Bool) -> [AllSwipeAction] {
        [isBilling ? .cancel : .reactivate, .delete]
    }
}
