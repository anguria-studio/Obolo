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
///
/// This file lays Home out and holds its state. Each chart's part is in a file of its own:
/// `HomeRing` and `HomeRail` (Subs), `HomeCube` and `HomeRuler` (Category), `HomeMonths`;
/// and `HomePaging`, `HomeReadout` and `HomeMemo`.
struct HomeScreen: View {
    let model: PhoneLibrary
    /// The month panel, which the app's shell shows over everything.
    @Binding var monthPanel: MonthPanelRequest?
    let onAttention: (CGRect) -> Void
    let onSettings: () -> Void
    let reminders: PhoneReminders
    let stage: Onboarding.Stage
    /// Add or Settings is over it: a build waits.
    let isCovered: Bool
    let onImport: () -> Void
    let onAdd: () -> Void
    let onHome: () -> Void
    var cloudLook: CloudLook.Phase = .idle
    var onCloud: () -> Void = {}

    @State var chart: HomeChart = .subs
    /// Home's one shared month, first day; `nil` is the current month. The top bar's
    /// pill names it, the Months chart lights its column (and shows its year), and the
    /// month card reads it. The readout's average, the cube and the ring stay today's.
    @State var pickedMonth: Date?
    /// What is picked on Subs, on Category and on Months.
    @State var rail = ScrubState()
    /// On Subs, the category picked by its arc, in place of a subscription.
    @State var arc: Int?
    @State var cube = CubePick()
    /// The ruler's light ticks, for the finger on it now.
    @State var beats = RulerBeats(crossings: [])
    @State var months = ScrubState()
    @State var memo = HomeMemo()
    @State var haptics = RailHaptics()
    /// Which way the last chart change went, for the paging slide.
    @State var pageForward = true
    /// How far the chart follows a sideways swipe between charts.
    @State var swipe: CGFloat = 0
    /// Whether the current drag is a swipe between charts: `nil` until it is decided.
    @State var swipeMode: Bool?
    @GestureState var chartSwiping = false
    /// The chart area, in the screen's coordinate space.
    @State var chartFrame: CGRect = .zero
    /// A touch on the Months chart: when it began and on which shared month.
    @State var monthsTouch: MonthsTouch?
    /// A finger is on the rail or the ruler, or on the Months columns. These reset by themselves when
    /// a touch is cancelled as well as when it lifts, which `onEnded` does not.
    @GestureState var railTouching = false
    @GestureState var monthsTouching = false
    /// Counts the touches that act on Home: each settles whatever is still building.
    @State var settles = 0
    /// Home has been on screen: the scene turns active as the system's launch fade ends,
    /// so a build started then is seen from its first frame.
    @State private var isOnScreen = false
    /// The month whose tick fill plays because the panel chose it.
    @State private var filledMonth: Date?
    @Environment(\.homeBuildLog) private var buildLog
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.locale) var locale

    /// Room kept between the card and the tab bar. The bar's own height comes from the
    /// bottom safe area, which the tab view sets.
    static let bottomReserve: CGFloat = 12
    private static let cardHeight: CGFloat = 128
    private static let switchHeight: CGFloat = 6 + 38 + 12

    var isSeen: Bool { isOnScreen && !isCovered }
    var calendar: Calendar { model.calendar }
    private var currentMonth: Date { MonthRange.start(of: model.ledger.today, calendar: calendar) }

    var body: some View {
        let figures = memo.figures(model.ledger, month: pickedMonth)
        let monthsYear = memo.year(model.ledger, year: calendar.component(.year, from: figures.month))
        Group {
            switch stage {
            case .home:
                GeometryReader { proxy in
                    let fixed = 44 + 128 + Self.switchHeight + Self.cardHeight + Self.bottomReserve
                    let chartHeight = min(ChartSpace.height, max(200, proxy.size.height - fixed))
                    VStack(spacing: 0) {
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
                            content(figures, monthsYear: monthsYear, width: proxy.size.width, chartHeight: chartHeight)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, max(0, proxy.safeAreaInsets.top - 2))
                    .frame(width: proxy.size.width, height: proxy.size.height + proxy.safeAreaInsets.top, alignment: .top)
                    // A tap on anything that does not take it itself (the readout, the card, the
                    // background, empty chart space) dismisses the selection.
                    .contentShape(Rectangle())
                    .onTapGesture { dismissSelection() }
                    .simultaneousGesture(chartSwipe)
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
        .background(PhoneDS.Palette.bg100)
        // Another chart: no selection, but the picked month stays on the pill and card.
        .onChange(of: chart) { _, _ in
            rail = ScrubState()
            arc = nil
            cube = CubePick()
            months = ScrubState()
        }
        .onChange(of: chartSwiping) { _, isSwiping in
            // A cancelled drag does not reach onEnded.
            if !isSwiping, swipeMode != nil { resetChartSwipe() }
        }
        // The library changed: what is picked stays the same thing, wherever it is now.
        // The picked month is a date, and the months' columns are always the year's twelve.
        .onChange(of: figures.breakdown) { old, new in follow(from: old, to: new) }
        .onAppear { haptics.prepare() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { isOnScreen = true }
        }
        #if DEBUG
        .task(id: model.isLoaded) { await applyDebugPreset() }
        #endif
    }

    @ViewBuilder
    private func content(_ figures: HomeFigures, monthsYear: MonthsYear, width: CGFloat, chartHeight: CGFloat) -> some View {
        Readout(
            content: readout(figures, monthsYear: monthsYear),
            movingBack: movingBack,
            reduceMotion: reduceMotion
        )
        chartArea(figures, monthsYear: monthsYear, width: width, height: chartHeight)
            .padding(.horizontal, -16)
        ChartSwitch(selection: chart, onSelect: go(to:))
            .padding(.top, 6)
            .padding(.bottom, 12)
        MonthCard(
            figures: MonthCardFigures(figures, locale: locale),
            // At launch, and for the month the panel chose.
            fills: !buildLog.hasPlayed(.ticks) || filledMonth == figures.month,
            isOnScreen: isSeen,
            settles: settles
        )
        .equatable()
    }

    /// The last move went back: up the rail or the ruler, or towards January.
    private var movingBack: Bool {
        switch chart {
        case .subs: rail.movingBack
        case .category: cube.movingUp
        case .months: months.movingBack
        }
    }

    private func loadFailure(_ error: String) -> some View {
        ContentUnavailableView {
            Label("Couldn’t open your library", systemImage: "exclamationmark.circle")
        } description: {
            Text(error)
        } actions: {
            Button("Try Again") { Task { await model.load() } }
                .buttonStyle(.borderedProminent)
                .tint(PhoneDS.Palette.retry)
                .disabled(model.isBusy)
        }
    }

    #if DEBUG
    /// Launch arguments for checking a scrub state against the boards without a finger:
    /// `-homeChart months -homeScrub 7` holds August, `-homeChart subs -homeScrub 13` the
    /// bottom tick, and `-homeChart category -homeScrub 2 -homePiece 0` the third slab up
    /// with its first piece lit; `-homeArc YES` makes a Subs index a category's arc. Debug
    /// builds only.
    private func applyDebugPreset() async {
        guard model.isLoaded else { return }
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "homeChart"), let preset = HomeChart(rawValue: raw), preset != chart {
            chart = preset
            // Switching charts clears the scrub; hold it after the switch has settled.
            try? await Task.sleep(for: .milliseconds(400))
        }
        guard defaults.object(forKey: "homeScrub") != nil else { return }
        let index = defaults.integer(forKey: "homeScrub")
        let figures = memo.figures(model.ledger, month: pickedMonth)
        switch chart {
        case .months:
            selectMonth(min(11, max(0, index)))
        case .category:
            selectCategory(index, piece: nil, figures: figures)
            if defaults.object(forKey: "homePiece") != nil {
                selectCategory(index, piece: defaults.integer(forKey: "homePiece"), figures: figures)
            }
        case .subs where defaults.bool(forKey: "homeArc"):
            selectArc(index, figures: figures)
        case .subs:
            selectTick(index, figures: figures, geometry: RailGeometry(clusters: figures.railClusters))
        }
    }
    #endif

    private func follow(from old: HomeBreakdown, to new: HomeBreakdown) {
        let places = HomePlaces(tick: rail.active, arc: arc, slab: cube.slab, piece: cube.piece)
        let next = places.followed(from: old, to: new)
        guard next != places else { return }
        if next.tick == nil { rail = ScrubState() } else { rail.active = next.tick }
        arc = next.arc
        if next.slab == nil {
            cube = CubePick()
        } else {
            cube.slab = next.slab
            cube.piece = next.piece
        }
    }

    // MARK: Shared month

    /// The month Home shares, never `nil`.
    var sharedMonth: Date { pickedMonth ?? currentMonth }

    func setMonth(_ month: Date) {
        filledMonth = nil
        let start = MonthRange.start(of: month, calendar: calendar)
        pickedMonth = start == currentMonth ? nil : start
    }

    private func openMonths(under pill: CGRect) {
        guard model.isLoaded else { return }
        settles += 1
        PhonePanels.withoutAnimation {
            monthPanel = MonthPanelRequest(
                anchor: pill,
                model: MonthPickerModel(ledger: model.ledger, picked: pickedMonth),
                onPick: pickFromPanel
            )
        }
    }

    /// The panel picked `month`. On Months its column lights (in its year); on the other
    /// charts only the card follows. The panel has played the haptic.
    private func pickFromPanel(_ month: Date) {
        setMonth(month)
        if chart == .months { selectMonth(SharedMonth.index(of: month, calendar: calendar), plays: false) }
        filledMonth = sharedMonth
    }

    // MARK: Chart area

    private func chartArea(_ figures: HomeFigures, monthsYear: MonthsYear, width: CGFloat, height: CGFloat) -> some View {
        let scale = ChartSpace.scale(in: CGSize(width: width, height: height))
        return ZStack {
            Group {
                switch chart {
                case .category: categoryChart(figures)
                case .months: monthsChart(figures, monthsYear: monthsYear)
                case .subs: ringChart(figures)
                }
            }
            .id(chart)
            .transition(pageTransition)
        }
        .frame(width: ChartSpace.width, height: ChartSpace.height)
        .offset(x: swipe / max(scale, 0.01))
        .scaleEffect(scale)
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

    /// Nothing to draw: there are no subscriptions, or no price can be added up.
    func emptyChart(_ text: String, figures: HomeFigures) -> some View {
        VStack(spacing: 10) {
            Text(verbatim: figures.unratedText ?? text)
                .font(PhoneDS.font(.sans, 15))
                .foregroundStyle(PhoneDS.Palette.inkMuted)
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

    /// A tap outside the chart's marks: back to the average, as a release used to be.
    /// On Months it also returns the shared month to today.
    func dismissSelection() {
        settles += 1
        let monthPicked = chart == .months && pickedMonth != nil
        guard rail.isActive || arc != nil || cube.slab != nil || months.isActive || monthPicked else { return }
        rail = ScrubState()
        arc = nil
        cube = CubePick()
        months = ScrubState()
        if chart == .months {
            pickedMonth = nil
            filledMonth = nil
        }
    }
}
