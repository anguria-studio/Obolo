import Foundation

/// The launch animation's timings, the Mac's (`CategoryChart`, `MonthBarsChart`,
/// `SubscriptionRingChart`, `TickMeterPanel`). Seconds and points.
enum HomeBuild {
    /// A slab drops from this far above, the bottom one first.
    static let slabDrop: CGFloat = 40
    static let slabDuration = 1.0
    static let slabStep = 0.18
    /// A column grows from the baseline, later the further it is from the current month.
    static let columnDuration = 0.7
    static let columnDelay = 0.12
    static let columnStep = 0.045
    /// The yearly-charge mark, once the columns are up.
    static let markDelay = 1.1
    static let markDuration = 0.4
    /// The ring's clockwise sweep.
    static let sweepDuration = 1.2
    /// The card's paid ticks: a pause, then one after another.
    static let tickDelay: Duration = .milliseconds(200)
    static let tickStep: Duration = .milliseconds(14)
    /// A touch brings whatever is still building to its place in this long.
    static let settleDuration = 0.15

    static func slabDelay(_ index: Int) -> Double { slabStep * Double(index) }

    /// A slab counts as landed on the roof below once its drop is this far through
    /// (eased: about 0.54 s in, 4 pt above its place). The roof then fades out.
    static let slabLanded = 0.9

    /// Whether slab `index` has landed in `build`. Reduce Motion builds nothing: all landed.
    static func hasLanded(_ index: Int, build: BuildClock) -> Bool {
        build.progress(delay: slabDelay(index), duration: slabDuration) >= slabLanded
    }

    static func columnDelay(monthsAway: Int) -> Double { columnDelay + columnStep * Double(abs(monthsAway)) }

    static func categoryTotal(slabs: Int) -> Double { slabDelay(max(0, slabs - 1)) + slabDuration }

    /// `currentIndex` is the current month's place counted from the shown year's January,
    /// so it can fall outside 0…11.
    static func monthsTotal(columns: Int, currentIndex: Int) -> Double {
        let away = max(abs(currentIndex), abs(max(0, columns - 1) - currentIndex))
        return max(columnDelay(monthsAway: away) + columnDuration, markDelay + markDuration)
    }
}

/// How far a chart's build has got: the time since it began, and how far a touch has
/// since hurried it to its end.
struct BuildClock: Equatable {
    var elapsed: Double
    /// 0 while the build plays on its own, 1 once settled.
    var settle: Double

    /// Built: everything in place.
    static let done = BuildClock(elapsed: 0, settle: 1)

    /// One element's progress, 0…1: easeOutCubic over `duration` after `delay`, never
    /// less than a touch has settled it to.
    func progress(delay: Double = 0, duration: Double) -> Double {
        let time = min(1, max(0, (elapsed - delay) / duration))
        let eased = 1 - pow(1 - time, 3)
        return eased + (1 - eased) * min(1, max(0, settle))
    }
}
