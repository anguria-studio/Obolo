import SwiftUI

extension EnvironmentValues {
    /// Which charts have built in this launch (owned by the app).
    @Entry var homeBuildLog = HomeBuildLog()
}

/// Plays a chart's build the first time it is shown in this launch, and shows it whole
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
    let isOnScreen: Bool
    /// Counts the touches on Home.
    let settles: Int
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

/// The month card's ticks. The paid ones turn orange one after another, with no fade, at
/// launch and when the month was chosen in the panel. Any other way to a month (a scrub,
/// a tap on a column, a flick, a dismissal) shows it as it is: refilling on every column
/// would leave the strip grey for as long as the finger moves.
struct TickStrip: View {
    let month: Date
    let ticks: [MonthCardFigures.Tick]
    /// Whether this month's fill plays.
    let fills: Bool
    let isOnScreen: Bool
    let settles: Int

    /// How many paid ticks are orange so far; `nil` once all of them are.
    @State private var lit: Int?
    @State private var fill: Task<Void, Never>?
    @Environment(\.homeBuildLog) private var log
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(month: Date, ticks: [MonthCardFigures.Tick], fills: Bool, isOnScreen: Bool, settles: Int) {
        self.month = month
        self.ticks = ticks
        self.fills = fills
        self.isOnScreen = isOnScreen
        self.settles = settles
        _lit = State(initialValue: fills ? 0 : nil)
    }

    var body: some View {
        let shown = reduceMotion ? nil : lit
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(ticks.indices, id: \.self) { index in
                let tick = ticks[index]
                let isLit = tick.paidOrdinal.map { ordinal in shown.map { ordinal < $0 } ?? true } ?? false
                RoundedRectangle(cornerRadius: 1)
                    .fill(isLit ? PhoneDS.Palette.accent : PhoneDS.Palette.lineStrong.opacity(0.7))
                    .frame(maxWidth: .infinity)
                    .frame(height: tick.isRunStart ? 30 : 22)
            }
        }
        .frame(height: 30)
        .onAppear { if isOnScreen { start() } }
        .onChange(of: isOnScreen) { if isOnScreen { start() } }
        .onDisappear(perform: finish)
        .onChange(of: settles) {
            // Before it has started too: the fill is then over for this month.
            _ = log.claimTicks(for: month)
            finish()
        }
    }

    private func start() {
        let paid = ticks.compactMap(\.paidOrdinal).count
        guard log.claimTicks(for: month), fills, !reduceMotion, paid > 0 else {
            finish()
            return
        }
        lit = 0
        fill = Task { @MainActor in
            try? await Task.sleep(for: HomeBuild.tickDelay)
            for count in 1...paid {
                guard !Task.isCancelled else { return }
                lit = count
                try? await Task.sleep(for: HomeBuild.tickStep)
            }
            lit = nil
        }
    }

    private func finish() {
        fill?.cancel()
        lit = nil
    }
}
