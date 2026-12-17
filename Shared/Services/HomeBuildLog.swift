import Foundation

/// Which of Home's charts have already played their build animation in this window
/// (on the iPhone, in this launch).
///
/// Each chart plays its build animation once per window opening, or launch. Switching back crossfades
/// to the chart. Data updates animate only the changed elements.
///
/// The tick strip also remembers the last month it filled so a month change replays the fill.
final class HomeBuildLog: @unchecked Sendable {
    enum Chart: Hashable { case category, months, subscriptions, ticks, emptySlab, detailChart }

    private var played: Set<Chart> = []

    func hasPlayed(_ chart: Chart) -> Bool { played.contains(chart) }

    /// Claims the build for `chart`: true the first time, false after.
    func claim(_ chart: Chart) -> Bool { played.insert(chart).inserted }

    /// Everything builds again: Home starts over.
    func startOver() {
        played = []
        ticksMonth = nil
    }

    /// The month the tick strip last filled for.
    private var ticksMonth: Date?

    /// Whether the tick strip has already filled for `month` in this window.
    func hasFilledTicks(for month: Date) -> Bool { ticksMonth == month }

    /// Claims the tick strip's fill for `month`: true the first time and whenever the
    /// month differs from the one it last filled for.
    func claimTicks(for month: Date) -> Bool {
        played.insert(.ticks)
        guard ticksMonth != month else { return false }
        ticksMonth = month
        return true
    }
}
