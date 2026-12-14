import CoreGraphics
import Testing

@Suite("A card swiped open in All")
struct CardSwipeTests {
    /// An iPhone 15's card: the screen less the list's margins.
    private let width: CGFloat = 361

    @Test("Open is two actions and the room beside each")
    func openWidth() {
        #expect(CardSwipe.openWidth == 152)
    }

    @Test("It follows the finger left, never right of closed or past its width")
    func offset() {
        #expect(CardSwipe.offset(translation: -40, isOpen: false, width: width) == -40)
        // Right does nothing on a closed card.
        #expect(CardSwipe.offset(translation: 60, isOpen: false, width: width) == 0)
        // An open one starts from open, and goes back to closed and no further.
        #expect(CardSwipe.offset(translation: 50, isOpen: true, width: width) == -102)
        #expect(CardSwipe.offset(translation: 400, isOpen: true, width: width) == 0)
        #expect(CardSwipe.offset(translation: -900, isOpen: false, width: width) == -width)
    }

    @Test("Past half the actions it stays open; short of it, it closes")
    func rest() {
        #expect(CardSwipe.rest(after: 0, width: width) == .closed)
        #expect(CardSwipe.rest(after: -76, width: width) == .closed)
        #expect(CardSwipe.rest(after: -77, width: width) == .open)
        #expect(CardSwipe.rest(after: -152, width: width) == .open)
        // An open card pulled back past half closes.
        #expect(CardSwipe.rest(after: CardSwipe.offset(translation: 80, isOpen: true, width: width), width: width) == .closed)
        #expect(CardSwipe.rest(after: CardSwipe.offset(translation: 70, isOpen: true, width: width), width: width) == .open)
    }

    @Test("Past 60% of the card's width a full swipe runs the last action")
    func full() {
        let mark = width * 0.6
        #expect(!CardSwipe.isFull(-mark, width: width))
        #expect(CardSwipe.isFull(-mark - 1, width: width))
        #expect(CardSwipe.rest(after: -mark - 1, width: width) == .full)
        #expect(CardSwipe.rest(after: -mark, width: width) == .open)
        // Not before its width is known.
        #expect(!CardSwipe.isFull(-100, width: 0))
    }

    @Test("Only a clearly sideways drag takes the card; a closed one never goes right")
    func takesDrag() {
        #expect(CardSwipe.takesDrag(dx: -30, dy: 4, isOpen: false))
        #expect(!CardSwipe.takesDrag(dx: 30, dy: 4, isOpen: false))
        #expect(CardSwipe.takesDrag(dx: 30, dy: 4, isOpen: true))
        // Up, down, or slanted: the list's.
        #expect(!CardSwipe.takesDrag(dx: -2, dy: 30, isOpen: false))
        #expect(!CardSwipe.takesDrag(dx: -30, dy: 25, isOpen: true))
        #expect(!CardSwipe.takesDrag(dx: 0, dy: 0, isOpen: true))
    }

    @Test("The actions keep their width, the last grows past open, and takes it all past the mark")
    func widths() {
        #expect(CardSwipe.widths(reveal: 40, isFull: false) == (70, 70))
        #expect(CardSwipe.widths(reveal: 152, isFull: false) == (70, 70))
        let wider = CardSwipe.widths(reveal: 200, isFull: false)
        #expect(wider == (70, 118))
        // Each 6 apart and 6 off the card: they fill what is uncovered.
        #expect(wider.first + wider.last + 2 * CardSwipe.spacing == 200)
        #expect(CardSwipe.widths(reveal: 260, isFull: true) == (0, 254))
    }

    @Test("Cancel or Reactivate, then Delete; VoiceOver hears what each does")
    func actions() {
        #expect(AllSwipeAction.actions(isBilling: true) == [.cancel, .delete])
        #expect(AllSwipeAction.actions(isBilling: false) == [.reactivate, .delete])
        #expect(AllSwipeAction.actions(isBilling: true).map(\.spokenTitle) == ["Mark as cancelled", "Delete"])
        #expect(AllSwipeAction.actions(isBilling: false).map(\.spokenTitle) == ["Reactivate", "Delete"])
        #expect(AllSwipeAction.cancel.title == "Cancel")
    }
}
