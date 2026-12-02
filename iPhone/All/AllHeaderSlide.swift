import CoreGraphics

/// How far All's header is off the top, from how the list scrolls. It only ever follows the
/// list: the list's own offset is never touched.
struct AllHeaderSlide: Equatable {
    /// Where the list is.
    struct Place: Equatable {
        /// How far it is scrolled: 0 at the top, less while it bounces there.
        var y: CGFloat
        /// The furthest it scrolls without bouncing; 0 or less where it does not scroll.
        var end: CGFloat
        /// The room over its first row: a change of it is not a scroll.
        var inset: CGFloat = 0
    }

    /// The header's height.
    var height: CGFloat = 0
    /// How much of it is off the top, from 0 to its height.
    private(set) var hidden: CGFloat = 0
    /// It stays shown, whatever the list does.
    private(set) var isPinned = false
    private var y: CGFloat = 0

    /// Spelled out: before Swift 6.4 the private parts keep the made-up one in this file.
    init(height: CGFloat = 0) {
        self.height = height
    }

    /// Off the screen: there is nothing to tap or to read.
    var isGone: Bool { height > 0 && hidden >= height - 0.5 }

    /// The list moved: the header goes with it, both ways. Bouncing moves nothing, and near the
    /// top no more of it goes than the list has scrolled, so that nothing is left bare.
    mutating func scroll(from old: Place, to new: Place) {
        y = min(max(new.y, 0), max(new.end, 0))
        guard !isPinned, new.end > 0 else {
            hidden = 0
            return
        }
        let moved = old.inset == new.inset ? y - min(max(old.y, 0), new.end) : 0
        hidden = min(max(hidden + moved, 0), min(height, y))
    }

    /// Where it comes to rest once the list does: the nearer side, and shown near the top.
    var rest: CGFloat { y < height || hidden < height / 2 ? 0 : height }

    mutating func settle() { hidden = rest }

    mutating func show() { hidden = 0 }

    mutating func pin(_ pinned: Bool) {
        isPinned = pinned
        if pinned { hidden = 0 }
    }
}
