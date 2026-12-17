import SwiftUI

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
                    .fill(isLit ? DesignSystem.Palette.accent : DesignSystem.Palette.lineStrong.opacity(0.7))
                    .frame(maxWidth: .infinity)
                    .frame(height: 22)
            }
        }
        .frame(height: 22)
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
