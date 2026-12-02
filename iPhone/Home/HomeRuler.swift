import OboloCore
import SwiftUI

/// Category: the ruler beside the cube, which scrubs through the categories.
extension HomeScreen {
    func rulerLayer(_ figures: HomeFigures, fade: [Double]) -> some View {
        let colors = figures.breakdown.slices.map { PhoneDS.category($0.category.tint) }
        let ruler = memo.ruler(figures.breakdown), strip = RulerGeometry.strip
        let count = figures.breakdown.slices.count
        return ZStack {
            RulerTicks(ruler: ruler, colors: colors, pick: cube, reduceMotion: reduceMotion, fade: fade)
                .equatable()
                .accessibilityHidden(true)
            // Not `Color.clear`, which VoiceOver skips: the strip is the ruler's element.
            Rectangle()
                .fill(Color.black.opacity(0.001))
                .contentShape(Rectangle())
                .frame(width: strip.width, height: strip.height)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($railTouching) { _, touching, _ in touching = true }
                        .onChanged { value in
                            rulerMoved(to: strip.minY + value.location.y, at: value.time, figures: figures, ruler: ruler)
                        }
                )
                .accessibilityElement()
                .accessibilityLabel("Categories")
                .accessibilityValue(rulerSpoken(figures))
                .accessibilityHint("Swipe up or down to step through your categories.")
                .accessibilityAdjustableAction { direction in
                    // Down the stack, as down the rail.
                    let next = direction == .increment ? (cube.slab ?? count) - 1 : (cube.slab ?? -1) + 1
                    selectCategory(min(count - 1, max(0, next)), piece: nil, figures: figures)
                }
                .accessibilityIdentifier("home-rail")
                .position(x: strip.midX, y: strip.midY)
        }
        .onChange(of: railTouching) { _, touching in
            if !touching { railReleased() }
        }
    }

    /// The finger moved to `y` on the ruler: pick the category level with it, whole.
    func rulerMoved(to y: CGFloat, at time: Date, figures: HomeFigures, ruler: RulerGeometry) {
        guard let slab = ruler.slab(at: y) else { return }
        if cube.finger == nil {
            settles += 1
            beats = RulerBeats(crossings: ruler.crossings)
        }
        // Between the impacts of new categories, light ticks along the way.
        if beats.moved(to: y, at: time.timeIntervalSinceReferenceDate, crossed: slab != cube.slab) { haptics.tick() }
        var next = picking(slab, in: cube, figures: figures)
        next.piece = nil
        next.finger = y
        next.overshooting = RulerGeometry.overshoot(y) != 0
        if next.overshooting, !cube.overshooting { haptics.edge() }
        cube = next
    }

    func rulerSpoken(_ figures: HomeFigures) -> String {
        let count = figures.breakdown.slices.count
        return categorySpoken(figures) ?? "\(count) \(count == 1 ? "category" : "categories"), none selected"
    }
}
