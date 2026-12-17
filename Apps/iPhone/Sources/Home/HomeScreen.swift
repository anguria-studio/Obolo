import OboloCore
import SwiftUI

/// The iPhone Home tab: the readout, a chart (the subscriptions ring with its rail, the
/// category cube with its ruler, or the month columns), the chart switch and this month's
/// card.
///
/// Charts sit straight on the background; only the month card is a card. Scrubbing
/// follows each chart's own direction: up and down the rail or the ruler, sideways along
/// the columns. Lifting off the rail or the ruler goes back to rest. A tap selects too (a
/// segment, a slab or one of its pieces, a column), and that stays until a tap anywhere
/// else dismisses it. A sideways swipe pages between the three charts.
struct HomeScreen: View {
    let model: Library
    /// The month panel, which the app's shell shows over everything.
    @Binding var monthPanel: MonthPanelRequest?
    let onAttention: (CGRect) -> Void
    let onSettings: () -> Void
    let reminders: Reminders
    let stage: Onboarding.Stage
    /// Add or Settings is over it: a build waits.
    let isCovered: Bool
    let onImport: () -> Void
    let onAdd: () -> Void
    let onHome: () -> Void
    var cloudLook: CloudLook.Phase = .idle
    var onCloud: () -> Void = {}
    /// Newly added subscriptions to briefly celebrate on the Subs ring once Home is visible.
    @Binding var justAdded: [Subscription.ID]

    @State private var chart: HomeChart = .subs
    @State private var selection = HomeSelection()
    /// Subscriptions currently highlighted by the post-add ring celebration.
    @State private var celebratingIDs: [Subscription.ID] = []
    /// The pill and card's month, which only the user changes, and Months' year.
    @State private var months = HomeMonths()
    @State private var memo = HomeMemo()
    @State private var cachedMonths: HomeMemo.Months?
    @State private var haptics = RailHaptics()
    /// Each visit has its own state, including when swiping back during a transition.
    @State private var pageID = 0
    @State private var pageForward = true
    @State private var requestedChart: HomeChart = .subs
    @State private var swipe: CGFloat = 0
    /// Whether this drag pages the charts, once its direction and origin are known.
    @State private var swipeMode: Bool?
    @GestureState private var chartSwiping = false
    @State private var chartFrame: CGRect = .zero
    @State private var monthCardHeight: CGFloat = 0
    /// Counts the touches that settle Home's build animations.
    @State private var settles = 0
    /// Home has been on screen: the scene turns active as the system's launch fade ends,
    /// so a build started then is seen from its first frame.
    @State private var isOnScreen = false
    /// The month whose tick fill plays because the panel chose it.
    @State private var filledMonth: SharedMonth?
    @Environment(\.homeBuildLog) private var buildLog
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var textSize

    /// Room kept between the card and the tab bar. The bar's own height comes from the
    /// bottom safe area, which the tab view sets.
    static let bottomReserve: CGFloat = 12
    /// The month card at the default text size: 12 pt either side of its 22 pt strip.
    private static let cardHeight: CGFloat = 118
    private static let minimumChartHeight: CGFloat = 200
    private static let switchHeight: CGFloat = 6 + 38 + 12

    private var isSeen: Bool { isOnScreen && !isCovered }
    private var calendar: Calendar { model.calendar }
    private var currentMonth: SharedMonth { SharedMonth(model.ledger.today, calendar: calendar) }
    private var pickedMonth: SharedMonth? { months.picked }
    private var pickedDate: Date? { pickedMonth?.start(in: calendar) }

    /// A lit current month follows the clock along with the pill and card.
    private var displayedPick: HomePick {
        months.displayedPick(selection.pick, current: currentMonth)
    }

    var body: some View {
        let figures = memo.figures(model.ledger, month: pickedDate)
        let request = chart == .months && stage == .home && model.isLoaded ? HomeMemo.MonthsRequest(
            input: HomeMemo.LedgerKey(model.ledger), year: months.year(pick: selection.pick, current: currentMonth)
        ) : nil
        // Keep the current columns in place until the next year can cross-fade in.
        // Never show a plot from a different library or calendar day.
        let plot = cachedMonths?.request.input == request?.input ? cachedMonths?.plot : nil
        Group {
            switch stage {
            case .home:
                GeometryReader { proxy in
                    let fixed = 44 + Readout.height(textSize) + Self.switchHeight + max(Self.cardHeight, monthCardHeight) + Self.bottomReserve
                    let chartRoom = proxy.size.height - fixed
                    let chartHeight = min(ChartSpace.tallest, max(Self.minimumChartHeight, chartRoom))
                    let home = VStack(spacing: 0) {
                        HomeTopBar(
                            monthTitle: HomeText.monthAndYear(figures.month, calendar: calendar, abbreviated: true, locale: locale),
                            isPanelOpen: monthPanel != nil,
                            onMonths: openMonths,
                            attentionCount: figures.attentionCount,
                            onAttention: onAttention,
                            onSettings: onSettings
                        )
                        if !model.isLoaded {
                            // Nothing yet, rather than zeros: the first figures shown are real.
                            Spacer()
                        } else if let error = model.loadError, model.document.subscriptions.isEmpty {
                            loadFailure(error)
                        } else {
                            content(figures, plot: plot, width: proxy.size.width, chartHeight: chartHeight)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, max(0, proxy.safeAreaInsets.top - 2))
                    Group {
                        if textSize > .large {
                            ScrollView { home.padding(.bottom, Self.bottomReserve) }
                                .scrollDisabled(chartRoom >= Self.minimumChartHeight)
                                .scrollBounceBehavior(.basedOnSize)
                                .accessibilityIdentifier("home-scroll")
                        } else {
                            home
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height + proxy.safeAreaInsets.top, alignment: .top)
                    // A tap on anything that does not take it itself (the readout, the card, the
                    // background, empty chart space) dismisses the selection.
                    .contentShape(Rectangle())
                    .onTapGesture { dismissSelection() }
                    .simultaneousGesture(chartSwipe(figures, plot: plot))
                    .onDisappear {
                        // Back on Home, Months follows the shared month again.
                        months.leaveHome()
                        requestedChart = chart
                        resetChartSwipe()
                    }
                    .coordinateSpace(.named(Self.space))
                    .ignoresSafeArea(edges: .top)
                }
            case .empty, .first:
                EmptyHome(
                    model: model, reminders: reminders, first: stage.first, isOnScreen: isSeen,
                    onSettings: onSettings, onImport: onImport, onAdd: onAdd, onHome: onHome,
                    cloudLook: cloudLook, onCloud: onCloud
                )
            }
        }
        // The editor's keyboard must not resize the chart behind the sheet: it would be
        // seen growing back as the sheet closes.
        .ignoresSafeArea(.keyboard)
        .background(DesignSystem.Palette.bg100)
        .task(id: request) { [ledger = model.ledger] in
            guard let request, cachedMonths?.request != request else { return }
            let axis = cachedMonths?.request.input == request.input ? cachedMonths?.axis : nil
            guard let (scale, year) = try? await MonthsYear.load(ledger: ledger, year: request.year, cachedAxis: axis),
                  !Task.isCancelled else { return }
            cachedMonths = HomeMemo.Months(
                request: request, axis: scale,
                plot: HomeMonthsChart.Plot(year: year, axisMaximum: scale.maximum, calendar: ledger.calendar)
            )
        }
        .onChange(of: chartSwiping) { _, isSwiping in
            if !isSwiping, swipeMode != nil { resetChartSwipe() }
        }
        .onChange(of: requestedChart) { _, next in
            guard next != chart else { return }
            if chartSwiping { swipeMode = false }
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .glide(0.38)) { show(next) }
        }
        // Forget a removed item after the render has resolved the new breakdown.
        .onChange(of: figures.breakdown) { _, breakdown in
            let retained = selection.pick.retained(in: breakdown)
            if retained != selection.pick {
                selection = HomeSelection(pick: retained, movingBack: retained != .none && selection.movingBack)
            }
        }
        .onAppear { haptics.prepare() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { isOnScreen = true }
        }
        .onChange(of: isSeen) { _, seen in
            if seen { startJustAddedIfPending(in: figures) }
        }
        .onChange(of: justAdded) { _, _ in
            if isSeen { startJustAddedIfPending(in: figures) }
        }
        .task(id: celebratingIDs) {
            guard !celebratingIDs.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(2100))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                celebratingIDs = []
            }
        }
        #if DEBUG
        .task(id: model.isLoaded) { applyDebugPreset() }
        #endif
    }

    @ViewBuilder
    private func content(_ figures: HomeFigures, plot: HomeMonthsChart.Plot?, width: CGFloat, chartHeight: CGFloat) -> some View {
        if chart == .months, plot == nil {
            Color.clear.frame(height: Readout.height(textSize))
        } else {
            Readout(
                content: HomeReadout.content(chart: chart, pick: displayedPick, figures: figures, monthsYear: plot?.year, locale: locale),
                movingBack: selection.movingBack,
                reduceMotion: reduceMotion
            )
        }
        chartArea(figures, plot: plot, pick: displayedPick, width: width, height: chartHeight)
            .padding(.horizontal, -16)
        ChartSwitch(selection: chart, onSelect: go(to:))
            .padding(.top, 6)
            .padding(.bottom, 12)
        MonthCard(
            figures: MonthCardFigures(figures, locale: locale),
            textSize: textSize,
            // At launch, and for the month the panel chose.
            fills: !buildLog.hasPlayed(.ticks) || filledMonth == SharedMonth(figures.month, calendar: calendar),
            isOnScreen: isSeen,
            settles: settles
        )
        .equatable()
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { monthCardHeight = $0 }
    }

    private func loadFailure(_ error: String) -> some View {
        ContentUnavailableView {
            Label("Couldn’t open your library", systemImage: "exclamationmark.circle")
        } description: {
            Text(error)
        } actions: {
            Button("Try Again") { Task { await model.load() } }
                .buttonStyle(.borderedProminent)
                .tint(DesignSystem.Palette.retry)
                .disabled(model.isBusy)
        }
    }

    #if DEBUG
    /// Launch arguments for checking a scrub state without a finger. For example,
    /// `-homeChart category -homeScrub 2 -homePiece 0` lights the third slab's first piece.
    private func applyDebugPreset() {
        guard model.isLoaded else { return }
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "homeChart"), let preset = HomeChart(rawValue: raw), preset != chart {
            show(preset)
        }
        guard defaults.object(forKey: "homeScrub") != nil else { return }
        let index = defaults.integer(forKey: "homeScrub")
        let figures = memo.figures(model.ledger, month: pickedDate)
        let pick: HomePick
        switch chart {
        case .months:
            let year = calendar.component(.year, from: figures.month)
            let column = min(MonthsGeometry.columns - 1, max(0, index))
            pick = .month(SharedMonth(year: year, index: column))
        case .category:
            guard let slice = figures.breakdown.slices[at: index] else { return }
            let piece = defaults.object(forKey: "homePiece").flatMap { _ in
                HomePick.Piece(defaults.integer(forKey: "homePiece"), in: slice)
            }
            pick = .category(slice.id, piece: piece)
        case .subs where defaults.bool(forKey: "homeArc"):
            guard let slice = figures.breakdown.slices[at: index] else { return }
            pick = .arc(slice.id)
        case .subs:
            guard let item = figures.railItems[at: index] else { return }
            pick = .subscription(item.id)
        }
        settle()
        updateSelection(HomeSelection(pick: pick))
    }
    #endif

    // MARK: Shared month

    private func startJustAddedIfPending(in figures: HomeFigures) {
        guard !justAdded.isEmpty else { return }
        let pending = justAdded
        justAdded = []
        let present = Set(figures.railItems.map(\.id))
        let matching = pending.filter { present.contains($0) }
        guard !reduceMotion, stage == .home, chart == .subs, selection.pick == .none, !matching.isEmpty
        else { return }
        celebratingIDs = matching
    }

    private func openMonths(under pill: CGRect) {
        if !celebratingIDs.isEmpty { celebratingIDs = [] }
        guard model.isLoaded else { return }
        settle()
        let picker = MonthPickerModel(ledger: model.ledger, picked: pickedDate)
        Panels.withoutAnimation {
            monthPanel = MonthPanelRequest(
                anchor: pill,
                model: picker,
                onPick: { pickFromPanel(SharedMonth($0, calendar: picker.calendar)) }
            )
        }
    }

    /// The panel picked `month`. On Months its column lights (in its year); on the other
    /// charts only the card follows. The panel has played the haptic.
    private func pickFromPanel(_ month: SharedMonth) {
        if chart == .months {
            settle()
            let movingBack: Bool
            if case .month(let previous) = displayedPick {
                movingBack = month.index == previous.index ? selection.movingBack : month.index < previous.index
            } else {
                movingBack = false
            }
            updateSelection(HomeSelection(pick: .month(month), movingBack: movingBack))
        } else {
            months.choose(month, current: currentMonth, onMonths: false)
        }
        filledMonth = month
    }

    // MARK: Chart area

    private func chartArea(
        _ figures: HomeFigures, plot: HomeMonthsChart.Plot?, pick: HomePick, width: CGFloat, height: CGFloat
    ) -> some View {
        // Each chart fits its own design space into the area: Months' is taller.
        let space = chart.spaceHeight
        let scale = ChartSpace.scale(in: CGSize(width: width, height: height), height: space)
        let page = pageID
        let context = HomeChartContext(
            pick: pick,
            currentPick: { pageID == page ? displayedPick : .none },
            isOnScreen: isSeen,
            settles: settles,
            haptics: haptics,
            send: { event in
                guard pageID == page else { return }
                handle(event)
            }
        )
        return ZStack {
            Group {
                switch chart {
                case .category:
                    HomeCategoryChart(
                        figures: figures, slabs: memo.slabs(figures.breakdown), ruler: memo.ruler(figures.breakdown),
                        context: context, onSettings: onSettings
                    )
                case .months:
                    if let plot {
                        let ready = plot.year.year == months.year(pick: selection.pick, current: currentMonth)
                        HomeMonthsChart(figures: figures, plot: plot, years: MonthsYear.years(ledger: model.ledger), context: context)
                            .allowsHitTesting(ready)
                            .accessibilityHidden(!ready)
                    } else {
                        ProgressView()
                    }
                case .subs:
                    HomeSubsChart(
                        figures: figures,
                        ring: memo.ring(figures),
                        context: context,
                        justAdded: celebratingIDs,
                        onSettings: onSettings
                    )
                }
            }
            .frame(width: ChartSpace.width, height: space)
            .scaleEffect(scale)
            .id(page)
            .transition(pageTransition)
        }
        .offset(x: swipe)
        .frame(width: width, height: height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-chart")
        .contentShape(.accessibility, Rectangle())
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { chartFrame = $0 }
    }

    /// Charts page like cards: the next one slides in from the side it was swiped from.
    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .move(edge: pageForward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: pageForward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private func handle(_ event: HomeChartEvent) {
        if !celebratingIDs.isEmpty { celebratingIDs = [] }
        switch event {
        case .settle:
            settle()
        case .dismiss:
            dismissSelection()
        case .year(let year):
            showYear(year)
        case .pick(let pick, let movingBack):
            let next: HomePick
            switch pick {
            case .none, .month:
                next = pick
            case .subscription, .arc, .category:
                let current = memo.figures(model.ledger, month: pickedDate).breakdown
                next = pick.retained(in: current)
                // Ignore a gesture on a mark that has disappeared.
                guard next != .none else { return }
            }
            updateSelection(HomeSelection(pick: next, movingBack: movingBack ?? selection.movingBack))
        }
    }

    private func updateSelection(_ next: HomeSelection) {
        selection = next
        if case .month(let month) = next.pick {
            months.light(month, current: currentMonth)
            filledMonth = nil
        }
    }

    /// A year button: that year at rest. Any lit month goes out; the pill and card keep
    /// their month.
    private func showYear(_ year: Int) {
        let shown = months.year(pick: selection.pick, current: currentMonth)
        guard months.stepYear(year - shown, from: shown, years: MonthsYear.years(ledger: model.ledger)) != nil else { return }
        settle()
        selection = HomeSelection(pick: .none, movingBack: year < shown)
    }

    private func settle() { settles += 1 }

    /// Dismiss the chart pick. The pill and card keep their month, on every chart.
    private func dismissSelection() {
        if !celebratingIDs.isEmpty { celebratingIDs = [] }
        settle()
        selection = HomeSelection()
    }

    private func show(_ next: HomeChart) {
        if !celebratingIDs.isEmpty { celebratingIDs = [] }
        selection = HomeSelection()
        pageID += 1
        chart = next
        requestedChart = next
        swipe = 0
    }
}

private extension HomeScreen {
    static let space = "home"

    /// A horizontal drag pages charts unless it starts on the chart's scrub area.
    func chartSwipe(_ figures: HomeFigures, plot: HomeMonthsChart.Plot?) -> some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .named(Self.space))
            .updating($chartSwiping) { _, isSwiping, _ in isSwiping = true }
            .onChanged { value in
                if swipeMode == nil {
                    let dx = value.translation.width, dy = value.translation.height
                    swipeMode = abs(dx) > abs(dy) * 1.3 && swipeAllowed(from: value.startLocation, figures: figures, plot: plot)
                    if swipeMode == true { settle() }
                }
                guard swipeMode == true else { return }
                let charts = HomeChart.allCases
                let index = charts.firstIndex(of: chart) ?? 0
                var dx = value.translation.width
                // Nothing further that way: the chart only gives a little.
                if (dx > 0 && index == 0) || (dx < 0 && index == charts.count - 1) { dx *= 0.3 }
                swipe = reduceMotion ? 0 : dx
            }
            .onEnded { value in
                defer { swipeMode = nil }
                guard swipeMode == true else { return }
                let charts = HomeChart.allCases
                let index = charts.firstIndex(of: chart) ?? 0
                let dx = value.translation.width, predicted = value.predictedEndTranslation.width
                let step = dx < -60 || predicted < -160 ? 1 : dx > 60 || predicted > 160 ? -1 : 0
                if step != 0, let next = charts[at: index + step] {
                    haptics.tick()
                    go(to: next, settlesBuild: false)
                } else {
                    resetChartSwipe()
                }
            }
    }

    /// The gesture and chart share these hit areas in chart coordinates.
    func swipeAllowed(from start: CGPoint, figures: HomeFigures, plot: HomeMonthsChart.Plot?) -> Bool {
        let point = ChartSpace.point(at: start, in: chartFrame, height: chart.spaceHeight)
        switch chart {
        case .months:
            guard let plot else { return true }
            return !plot.hitRects.contains { $0.contains(point) } && !MonthsGeometry.yearRow.contains(point)
        case .category: return figures.breakdown.slices.isEmpty || !RulerGeometry.strip.contains(point)
        case .subs: return figures.railItems.isEmpty || !RailGeometry.ringStrip.contains(point)
        }
    }

    func resetChartSwipe() {
        swipeMode = nil
        guard swipe != 0 else { return }
        withAnimation(.spring(duration: 0.35, bounce: 0.1)) { swipe = 0 }
    }

    func go(to next: HomeChart) {
        go(to: next, settlesBuild: true)
    }

    /// Update the direction before the request changes the rendered chart.
    func go(to next: HomeChart, settlesBuild: Bool) {
        guard next != chart else {
            requestedChart = chart
            resetChartSwipe()
            return
        }
        if settlesBuild { settle() }
        let charts = HomeChart.allCases
        pageForward = (charts.firstIndex(of: next) ?? 0) > (charts.firstIndex(of: chart) ?? 0)
        requestedChart = next
    }
}

private struct HomeSelection {
    var pick: HomePick = .none
    var movingBack = false
}

enum HomeChartEvent {
    case settle
    case dismiss
    /// Months' year buttons: show `year` with nothing lit.
    case year(Int)
    /// An omitted direction starts from rest. An explicit nil keeps the current direction.
    case pick(HomePick, movingBack: Bool? = false)
}

/// The chart reads the rendered pick and sends events to Home.
@MainActor
struct HomeChartContext {
    let pick: HomePick
    /// The current pick expressed against this chart's data, including updates from this gesture.
    let currentPick: () -> HomePick
    let isOnScreen: Bool
    let settles: Int
    let haptics: RailHaptics
    let send: (HomeChartEvent) -> Void
}

struct ChartDrag {
    let finger: CGFloat
    let overshooting: Bool
}

/// No subscriptions to draw, or their prices cannot be added up.
struct HomeEmptyChart: View {
    let text: String
    let figures: HomeFigures
    let onSettings: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text(verbatim: figures.unratedText ?? text)
                .font(DesignSystem.font(.sans, 15))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // The base currency and the rates are both there.
            if figures.unratedText != nil {
                Button("Open Settings", action: onSettings)
                    .buttonStyle(FormPillStyle())
                    .accessibilityLabel(Text(verbatim: "Open Settings"))
                    .accessibilityIdentifier("home-unrated-settings")
            }
        }
        .frame(width: 240)
        .position(x: ChartSpace.width / 2, y: ChartSpace.height / 2)
    }
}
