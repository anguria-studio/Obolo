import Foundation
import OboloCore
import SwiftUI
import Testing

@MainActor
@Suite("Subscriptions ring hit test")
struct SubscriptionRingTests {
    private let big = UUID(), mid = UUID(), small = UUID()
    private let first = UUID(), second = UUID()

    /// 50% from twelve to six, then 30% and 20%. The last two share a category.
    private var items: [SubscriptionRingChart.Item] {
        [
            .init(id: big, name: "Big", categoryID: first, color: .red, monthly: 50, share: 0.5),
            .init(id: mid, name: "Mid", categoryID: second, color: .blue, monthly: 30, share: 0.3),
            .init(id: small, name: "Small", categoryID: second, color: .blue, monthly: 20, share: 0.2),
        ]
    }

    private func point(_ degrees: Double, radius: CGFloat = 90) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: 108 + radius * sin(radians), y: 108 - radius * cos(radians))
    }

    @Test("Each segment answers for its own angle, including the expanded edge")
    func eachSegmentIsReachable() {
        let layout = SubscriptionRing.Layout(items)
        #expect(layout.hit(point(90)) == .item(big))
        #expect(layout.hit(point(230)) == .item(mid))
        #expect(layout.hit(point(330)) == .item(small))
        #expect(layout.hit(point(90, radius: 106)) == .item(big))
    }

    @Test("The hole, outside, space between rings and angular gaps answer nothing")
    func holeOutsideAndGaps() {
        let layout = SubscriptionRing.Layout(items)
        for radius: CGFloat in [40, 74, 115] {
            #expect(layout.hit(point(90, radius: radius)) == nil)
        }
        #expect(layout.hit(point(180)) == nil)
        #expect(layout.hit(point(180, radius: 68)) == nil)
        #expect(layout.hit(point(0)) == nil)
    }

    @Test("The thin inner ring groups adjacent subscriptions, spanning their gap")
    func categoryArcs() {
        let layout = SubscriptionRing.Layout(items)
        #expect(layout.categories.count == 2)
        #expect(layout.hit(point(90, radius: 68)) == .category(first))
        #expect(layout.hit(point(288)) == nil)
        #expect(layout.hit(point(288, radius: 68)) == .category(second))
    }

    @Test("A tiny subscription is visible and hittable without changing its actual share")
    func tinyItem() {
        let tiny = SubscriptionRingChart.Item(id: small, name: "Small", categoryID: second,
                                              color: .blue, monthly: 0.01, share: 0.0002)
        let layout = SubscriptionRing.Layout([items[0], tiny])
        #expect(layout.segments[1].run.sweep > 3)
        #expect(layout.hit(point(358.5)) == .item(small))
        #expect(layout.hit(point(358.5, radius: 68)) == .category(second))
        #expect(layout.segments[1].item.share == tiny.share)
        #expect(abs(layout.categories.reduce(0.0) { $0 + $1.run.sweep } - 360) < 0.0001)
    }
}
