import CoreGraphics
import Testing

@Suite("All's header")
struct AllHeaderSlideTests {
    private static let height: CGFloat = 100
    private static let end: CGFloat = 1000

    private static func place(_ y: CGFloat, end: CGFloat = end, inset: CGFloat = 0) -> AllHeaderSlide.Place {
        .init(y: y, end: end, inset: inset)
    }

    /// A header after the list went through these offsets.
    private func slide(_ offsets: CGFloat..., end: CGFloat = end) -> AllHeaderSlide {
        var slide = AllHeaderSlide(height: Self.height)
        for (old, new) in zip(offsets, offsets.dropFirst()) {
            slide.scroll(from: Self.place(old, end: end), to: Self.place(new, end: end))
        }
        return slide
    }

    @Test("Down, it goes with the finger, and no further than its height")
    func down() {
        #expect(slide(0).hidden == 0)
        #expect(slide(0, 30).hidden == 30 && !slide(0, 30).isGone)
        #expect(slide(0, 30, 70, 100).hidden == 100 && slide(0, 100).isGone)
        #expect(slide(0, 600, 640).hidden == 100)
    }

    @Test("Up, it comes back with the finger, wherever the list is")
    func up() {
        #expect(slide(0, 600, 590).hidden == 90 && !slide(0, 600, 590).isGone)
        #expect(slide(0, 600, 540, 500).hidden == 0)
        #expect(slide(0, 600, 300, 340).hidden == 40)
        // All the way: the top has it whole.
        #expect(slide(0, 600, 600, 0).hidden == 0)
    }

    @Test("Part way it settles to the nearer side, and near the top it is shown")
    func settling() {
        func settled(_ slide: AllHeaderSlide) -> CGFloat { var slide = slide; slide.settle(); return slide.hidden }
        #expect(settled(slide(0, 600, 570)) == 100 && settled(slide(0, 600, 540)) == 0)
        #expect(settled(slide(0, 600, 500, 530)) == 0 && settled(slide(0, 600, 500, 560)) == 100)
        #expect(settled(slide(0, 600)) == 100 && settled(slide(0, 600, 400)) == 0)
        // Scrolled by less than its height, hiding it would leave a bare strip.
        #expect(settled(slide(0, 90)) == 0 && settled(slide(0, 100)) == 100)
    }

    @Test("Bouncing at either end moves nothing")
    func bounces() {
        // Pulled past the top and back.
        #expect(slide(0, -80).hidden == 0 && slide(0, -80, 0).hidden == 0 && slide(0, -80, 20).hidden == 20)
        // Past the bottom and back, hidden and shown.
        #expect(slide(0, 1000, 1090, 1000).hidden == 100 && slide(0, 1000, 1090).hidden == 100)
        let shown = slide(0, 1000, 900, 910)
        #expect(shown.hidden == 10)
        #expect(slide(0, 1000, 900, 1000, 1060, 1000).hidden == 100)
        // Half shown at the bottom, a bounce keeps it as it was.
        #expect(slide(0, 1000, 960, 1000, 1080, 1000, 1000).hidden == 100 && slide(0, 1000, 960).hidden == 60)
    }

    @Test("A list that does not scroll, or not far enough, keeps it")
    func shortLists() {
        #expect(slide(0, 40, end: 0).hidden == 0 && slide(0, 40, -30, end: -200).hidden == 0)
        var short = slide(0, 60, end: 60)
        #expect(short.hidden == 60)
        short.settle()
        #expect(short.hidden == 0)
        // It grew shorter while the header was hidden.
        var slide = slide(0, 600)
        slide.scroll(from: Self.place(600), to: Self.place(0, end: 0))
        #expect(slide.hidden == 0)
    }

    @Test("Pinned, it stays shown, and goes again only with the next scroll")
    func pinned() {
        var slide = slide(0, 600)
        slide.pin(true)
        #expect(slide.hidden == 0)
        slide.scroll(from: Self.place(600), to: Self.place(700))
        #expect(slide.hidden == 0)
        slide.pin(false)
        #expect(slide.hidden == 0)
        slide.scroll(from: Self.place(700), to: Self.place(730))
        #expect(slide.hidden == 30)
        slide.show()
        #expect(slide.hidden == 0)
    }

    @Test("A change of the room around the list is not a scroll")
    func layout() {
        var slide = slide(0, 600)
        // The search field went: the offset is counted from elsewhere.
        slide.scroll(from: Self.place(600, inset: 180), to: Self.place(548, inset: 128))
        #expect(slide.hidden == 100)
        // A row less at the end.
        slide.scroll(from: Self.place(950), to: Self.place(930, end: 930))
        #expect(slide.hidden == 100)
    }
}
