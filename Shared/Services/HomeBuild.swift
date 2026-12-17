import SwiftUI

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

extension EnvironmentValues {
    /// Shared by Home charts for one Mac window or iPhone launch.
    @Entry var homeBuildLog = HomeBuildLog()
}

/// Plays a chart's build once per window or launch, and shows it whole
/// ever after: coming back to it, changing month and returning from the background
/// included. A touch (`settles` goes up) hurries it to its end.
///
/// It waits for `isOnScreen`, so that none of it is spent under the launch screen. A
/// touch before then settles it straight away.
///
/// The build is drawing only. What it draws is hit, scrubbed and read as if it were
/// already there.
struct BuildStage<Content: View>: View {
    let chart: HomeBuildLog.Chart
    let total: Double
    var isOnScreen = true
    /// Counts the touches on Home.
    var settles = 0
    @ViewBuilder let content: (BuildClock) -> Content

    @State private var clock = BuildClock(elapsed: 0, settle: 0)
    @State private var isPlaying = false
    @Environment(\.homeBuildLog) private var log
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isWhole = reduceMotion || (log.hasPlayed(chart) && !isPlaying)
        BuildDriver(clock: isWhole ? .done : clock, content: content)
            .onAppear { if isOnScreen { play() } }
            .onChange(of: isOnScreen) { if isOnScreen { play() } }
            .onChange(of: settles) {
                // Still waiting: the touch has the build, and it is over at once.
                if !isPlaying, log.claim(chart), !reduceMotion { isPlaying = true }
                guard isPlaying else { return }
                withAnimation(.easeOut(duration: HomeBuild.settleDuration)) {
                    clock.settle = 1
                } completion: {
                    isPlaying = false
                }
            }
    }

    private func play() {
        guard log.claim(chart), !reduceMotion else { return }
        isPlaying = true
        withAnimation(.linear(duration: total)) {
            clock.elapsed = total
        } completion: {
            isPlaying = false
        }
    }
}

/// Re-draws its content on every frame of the build, with the clock as it stands.
private struct BuildDriver<Content: View>: View, Animatable {
    var clock: BuildClock
    let content: (BuildClock) -> Content

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(clock.elapsed, clock.settle) }
        set { clock = BuildClock(elapsed: newValue.first, settle: newValue.second) }
    }

    var body: some View { content(clock) }
}
