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

    @State private var chart: HomeChart = .subs
    /// Home's one shared month, first day; `nil` is the current month. The top bar's
    /// pill names it, the Months chart lights its column (and shows its year), and the
    /// month card reads it. The readout's average, the cube and the ring stay today's.
    @State private var pickedMonth: Date?
    /// What is picked on Subs, on Category and on Months.
    @State private var rail = ScrubState()
    /// On Subs, the category picked by its arc, in place of a subscription.
    @State private var arc: Int?
    @State private var cube = CubePick()
    /// The ruler's light ticks, for the finger on it now.
    @State private var beats = RulerBeats(crossings: [])
    @State private var months = ScrubState()
    @State private var memo = HomeMemo()
    @State private var haptics = RailHaptics()
    /// Which way the last chart change went, for the paging slide.
    @State private var pageForward = true
    /// How far the chart follows a sideways swipe between charts.
    @State private var swipe: CGFloat = 0
    /// Whether the current drag is a swipe between charts: `nil` until it is decided.
    @State private var swipeMode: Bool?
    @GestureState private var chartSwiping = false
    /// The chart area, in the screen's coordinate space.
    @State private var chartFrame: CGRect = .zero
    @State private var monthCardHeight: CGFloat = 0
    /// A touch on the Months chart: when it began and on which shared month.
    @State private var monthsTouch: MonthsTouch?
    /// A finger is on the rail or the ruler, or on the Months columns. These reset by themselves when
    /// a touch is cancelled as well as when it lifts, which `onEnded` does not.
    @GestureState private var railTouching = false
    @GestureState private var monthsTouching = false
    /// Counts the touches that act on Home: each settles whatever is still building.
    @State private var settles = 0
    /// Home has been on screen: the scene turns active as the system's launch fade ends,
    /// so a build started then is seen from its first frame.
    @State private var isOnScreen = false
    /// The month whose tick fill plays because the panel chose it.
    @State private var filledMonth: Date?
    @Environment(\.homeBuildLog) private var buildLog
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var textSize

    /// Room kept between the card and the tab bar. The bar's own height comes from the
    /// bottom safe area, which the tab view sets.
    static let bottomReserve: CGFloat = 12
    private static let cardHeight: CGFloat = 128
    private static let minimumChartHeight: CGFloat = 200
    private static let switchHeight: CGFloat = 6 + 38 + 12

    private var isSeen: Bool { isOnScreen && !isCovered }
    private var calendar: Calendar { model.calendar }
    private var currentMonth: Date { MonthRange.start(of: model.ledger.today, calendar: calendar) }

    var body: some View {
        let figures = memo.figures(model.ledger, month: pickedMonth)
        let monthsYear = memo.year(model.ledger, year: calendar.component(.year, from: figures.month))
        Group {
            switch stage {
            case .home:
                GeometryReader { proxy in
                    let fixed = 44 + Readout.height(textSize) + Self.switchHeight + max(Self.cardHeight, monthCardHeight) + Self.bottomReserve
                    let chartRoom = proxy.size.height - fixed
                    let chartHeight = min(ChartSpace.height, max(Self.minimumChartHeight, chartRoom))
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
                            content(figures, monthsYear: monthsYear, width: proxy.size.width, chartHeight: chartHeight)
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
            textSize: textSize,
            // At launch, and for the month the panel chose.
            fills: !buildLog.hasPlayed(.ticks) || filledMonth == figures.month,
            isOnScreen: isSeen,
            settles: settles
        )
        .equatable()
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { monthCardHeight = $0 }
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
    private var sharedMonth: Date { pickedMonth ?? currentMonth }

    private func setMonth(_ month: Date) {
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

    private func categoryChart(_ figures: HomeFigures) -> some View {
        ZStack {
            if figures.breakdown.slices.isEmpty {
                emptyChart("Add a subscription to see where the money goes.", figures: figures)
            } else {
                let slabs = memo.slabs(figures.breakdown)
                let count = slabs.count
                BuildStage(chart: .category, total: HomeBuild.categoryTotal(slabs: count), isOnScreen: isSeen, settles: settles) { build in
                    CubeChart(
                        slabs: slabs,
                        hot: cube.slab,
                        piece: cube.piece,
                        reduceMotion: reduceMotion,
                        build: build,
                        onSelect: { slab, piece in selectCategory(slab, piece: piece, figures: figures) },
                        onMiss: dismissSelection
                    )
                    .equatable()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(cubeSummary(figures))
                    rulerLayer(figures, fade: (0..<count).map {
                        // Each slab's ticks come in with it.
                        build.progress(delay: HomeBuild.slabDelay($0), duration: HomeBuild.slabDuration)
                    })
                }
            }
        }
    }

    private func ringChart(_ figures: HomeFigures) -> some View {
        let geometry = RailGeometry(clusters: figures.railClusters)
        let ring = memo.ring(figures)
        return ZStack {
            if figures.railItems.isEmpty {
                emptyChart("Add a subscription to see what each one costs.", figures: figures)
            } else {
                BuildStage(chart: .subscriptions, total: HomeBuild.sweepDuration, isOnScreen: isSeen, settles: settles) { build in
                    RingChart(
                        ring: ring,
                        selected: rail.active,
                        category: arc,
                        activeCount: figures.activeCount,
                        centre: ringCentre(figures),
                        sweep: build.progress(duration: HomeBuild.sweepDuration),
                        onSelect: { hit in
                            switch hit {
                            case .item(let tick): selectTick(tick, figures: figures, geometry: geometry)
                            case .category(let category): selectArc(category, figures: figures)
                            }
                        },
                        onMiss: dismissSelection
                    )
                    .equatable()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(figures.activeCount) active subscriptions")
                    .accessibilityActions {
                        ForEach(ring.arcs.map(\.category), id: \.self) { category in
                            if figures.breakdown.slices.indices.contains(category) {
                                Button(arcSpoken(category, figures: figures)) { selectArc(category, figures: figures) }
                            }
                        }
                    }
                }
                railLayer(figures, geometry: geometry)
            }
        }
    }

    private func ringCentre(_ figures: HomeFigures) -> RingChart.Centre? {
        func amount(_ value: Decimal) -> String { HomeText.amount(value, currency: figures.currency, locale: locale) }
        if let arc, figures.breakdown.slices.indices.contains(arc) {
            let slice = figures.breakdown.slices[arc], count = slice.items.count
            return .init(
                name: slice.category.name,
                amount: amount(slice.monthly),
                note: "\(SharePercent.text(slice.share, locale: locale)) of total · \(count) \(count == 1 ? "sub" : "subs")"
            )
        }
        guard let tick = rail.active, figures.railItems.indices.contains(tick) else { return nil }
        let item = figures.railItems[tick]
        return .init(name: item.name, amount: amount(item.monthly), note: "\(SharePercent.text(item.share, locale: locale)) of total")
    }

    /// The category's arc was tapped: it is picked whole, or if it was, no longer.
    private func selectArc(_ category: Int, figures: HomeFigures) {
        guard figures.breakdown.slices.indices.contains(category) else { return }
        settles += 1
        guard arc != category else {
            arc = nil
            return
        }
        let before = arc ?? rail.active.flatMap { figures.slabAndPiece(ofTick: $0)?.slab }
        if before == nil {
            haptics.lock()
        } else if before == category {
            haptics.tick()
        } else {
            haptics.cross(share: figures.breakdown.slices[category].share)
        }
        rail = ScrubState()
        arc = category
    }

    /// Nothing to draw: there are no subscriptions, or no price can be added up.
    private func emptyChart(_ text: String, figures: HomeFigures) -> some View {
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

    // MARK: Rail

    private func railLayer(_ figures: HomeFigures, geometry: RailGeometry) -> some View {
        let colors = figures.breakdown.slices.map { PhoneDS.category($0.category.tint) }
        let strip = RailGeometry.ringStrip
        return ZStack {
            RailTicks(geometry: geometry, colors: colors, scrub: rail, category: arc)
                .equatable()
                .accessibilityHidden(true)
            // Not `Color.clear`, which VoiceOver skips: the strip is the rail's element.
            Rectangle()
                .fill(Color.black.opacity(0.001))
                .contentShape(Rectangle())
                .frame(width: strip.width, height: strip.height)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($railTouching) { _, touching, _ in touching = true }
                        .onChanged { value in
                            railMoved(to: strip.minY + value.location.y, figures: figures, geometry: geometry)
                        }
                )
                .accessibilityElement()
                .accessibilityLabel("Subscriptions")
                .accessibilityValue(railSpoken(figures))
                .accessibilityHint("Swipe up or down to step through your subscriptions.")
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 1 : -1
                    let next = min(geometry.count - 1, max(0, (rail.active ?? (step > 0 ? -1 : geometry.count)) + step))
                    guard geometry.rest.indices.contains(next) else { return }
                    selectTick(next, figures: figures, geometry: geometry)
                }
                .accessibilityIdentifier("home-rail")
                .position(x: strip.midX, y: strip.midY)
        }
        .onChange(of: railTouching) { _, touching in
            if !touching { railReleased() }
        }
    }

    /// The thumb moved to `y` (chart space): lock the nearest tick, with the haptic the
    /// move calls for.
    private func railMoved(to y: CGFloat, figures: HomeFigures, geometry: RailGeometry) {
        guard let lock = geometry.nearest(to: y) else { return }
        if rail.finger == nil { settles += 1 }
        var next = locking(lock, in: rail, figures: figures, geometry: geometry)
        arc = nil
        next.finger = y
        let overshooting = geometry.isOvershooting(y)
        if overshooting, !rail.overshooting { haptics.edge() }
        next.overshooting = overshooting
        rail = next
    }

    /// A tap (or a VoiceOver step) picked `tick`: the same lock, with no thumb.
    private func selectTick(_ tick: Int, figures: HomeFigures, geometry: RailGeometry) {
        guard geometry.rest.indices.contains(tick) else { return }
        settles += 1
        var next = locking(tick, in: rail, figures: figures, geometry: geometry)
        arc = nil
        next.finger = nil
        next.overshooting = false
        rail = next
    }

    /// `state` with `tick` locked, playing the lock's haptic: medium for a new
    /// category (by its share), a selection tick within one.
    private func locking(_ tick: Int, in state: ScrubState, figures: HomeFigures, geometry: RailGeometry) -> ScrubState {
        var next = state
        guard tick != state.active else { return next }
        // From a subscription, or from a category picked whole.
        if let previous = state.active.flatMap({ geometry.clusters[at: $0] }) ?? arc {
            let cluster = geometry.clusters[at: tick]
            let crossed = previous != cluster
            if crossed {
                haptics.cross(share: cluster.flatMap { figures.breakdown.slices[at: $0]?.share } ?? 0.5)
            } else {
                haptics.tick()
            }
            next.crossed = crossed
            next.movingBack = state.active.map { tick < $0 } ?? false
        } else {
            haptics.lock()
            next.crossed = true
            next.movingBack = false
        }
        next.active = tick
        return next
    }

    /// The finger left the rail or the ruler, lifted or cancelled: back to rest, whatever
    /// was picked before the scrub. Taps and VoiceOver steps never put a finger down, so
    /// theirs stay.
    private func railReleased() {
        if rail.finger != nil { rail = ScrubState() }
        if cube.finger != nil { cube = CubePick() }
    }

    // MARK: Ruler

    private func rulerLayer(_ figures: HomeFigures, fade: [Double]) -> some View {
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
    private func rulerMoved(to y: CGFloat, at time: Date, figures: HomeFigures, ruler: RulerGeometry) {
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

    /// A tap, or a VoiceOver step: the category, or with `piece` one piece of the open one,
    /// which a second tap on it gives back to the category.
    private func selectCategory(_ slab: Int, piece: Int?, figures: HomeFigures) {
        guard figures.breakdown.slices.indices.contains(slab) else { return }
        settles += 1
        var next = picking(slab, in: cube, figures: figures)
        next.finger = nil
        next.overshooting = false
        next.piece = nil
        if let piece, cube.slab == slab {
            haptics.tick()
            next.piece = cube.piece == piece ? nil : piece
        }
        cube = next
    }

    /// `pick` with category `slab` picked, playing the haptic a new one calls for: medium,
    /// by its share once one was picked before.
    private func picking(_ slab: Int, in pick: CubePick, figures: HomeFigures) -> CubePick {
        guard slab != pick.slab else { return pick }
        if pick.slab == nil { haptics.lock() } else { haptics.cross(share: figures.breakdown.slices[at: slab]?.share ?? 0.5) }
        var next = pick
        next.movingUp = pick.slab.map { slab > $0 } ?? false
        next.slab = slab
        return next
    }

    /// A tap outside the chart's marks: back to the average, as a release used to be.
    /// On Months it also returns the shared month to today.
    private func dismissSelection() {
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

    // MARK: Months

    private func monthsChart(_ figures: HomeFigures, monthsYear: MonthsYear) -> some View {
        let active = months.active.flatMap { monthsYear.columns.indices.contains($0) ? monthsYear.columns[$0] : nil }
        let years = MonthsYear.years(ledger: model.ledger)
        let tops = monthTops(monthsYear)
        // Counted from the shown year's January.
        let currentIndex = (calendar.component(.year, from: figures.today) - monthsYear.year) * 12
            + SharedMonth.index(of: figures.today, calendar: calendar)
        return ZStack {
            BuildStage(
                chart: .months,
                total: HomeBuild.monthsTotal(columns: monthsYear.columns.count, currentIndex: currentIndex),
                isOnScreen: isSeen,
                settles: settles
            ) { build in
                MonthsChart(
                    columns: memo.columns(monthsYear, calendar: calendar),
                    year: monthsYear.year,
                    average: NSDecimalNumber(decimal: monthsYear.average).doubleValue,
                    averageText: monthsYear.average.formatted(.number.locale(locale).precision(.fractionLength(2))),
                    activeText: active.map { $0.charged.formatted(.number.locale(locale).precision(.fractionLength(2))) } ?? "",
                    scrub: months,
                    reduceMotion: reduceMotion,
                    build: build,
                    currentIndex: currentIndex
                )
                .equatable()
                .id(monthsYear.year)
                .transition(.opacity)
                .accessibilityHidden(true)
            }

            Rectangle()
                .fill(Color.black.opacity(0.001))
                // Only the columns, letters and footer: anything else falls through to a
                // swipe between charts, or to the tap that dismisses.
                .contentShape(ChartRects(rects: MonthsGeometry.hitRects(tops: tops)))
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($monthsTouching) { _, touching, _ in touching = true }
                        .onChanged { value in monthsChanged(value) }
                        .onEnded { value in monthsEnded(value, years: years) }
                )
                .accessibilityElement()
                .accessibilityLabel("Months of \(String(monthsYear.year))")
                .accessibilityValue(monthsSpoken(monthsYear, figures: figures))
                .accessibilityHint("Swipe up or down to step through the months.")
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 1 : -1
                    let next = min(11, max(0, (months.active ?? (step > 0 ? -1 : 12)) + step))
                    selectMonth(next)
                }
                .accessibilityAction(named: "Previous year") { page(-1, years: years, keeping: SharedMonth.index(of: sharedMonth, calendar: calendar)) }
                .accessibilityAction(named: "Next year") { page(1, years: years, keeping: SharedMonth.index(of: sharedMonth, calendar: calendar)) }
                .accessibilityIdentifier("home-months")
        }
        .animation(.easeOut(duration: 0.25), value: monthsYear.year)
        .onChange(of: monthsTouching) { _, touching in
            if !touching { monthsLifted() }
        }
    }

    /// Each month's column top, for the one hit test (`MonthsGeometry.hitRects`).
    private func monthTops(_ year: MonthsYear) -> [CGFloat?] {
        MonthsChart.tops(memo.columns(year, calendar: calendar), average: NSDecimalNumber(decimal: year.average).doubleValue)
    }

    /// A touch on a column (or its letter or footer) locks it at once and scrubs as it
    /// moves.
    private func monthsChanged(_ value: DragGesture.Value) {
        // A new touch starts at zero; a cancelled one never reached `onEnded`, so its
        // state must not leak into the next.
        if monthsTouch == nil || value.translation == .zero {
            settles += 1
            monthsTouch = MonthsTouch(startMonth: SharedMonth.index(of: sharedMonth, calendar: calendar), startTime: value.time)
        }
        monthsMoved(to: value.location.x)
    }

    private func monthsEnded(_ value: DragGesture.Value, years: ClosedRange<Int>) {
        guard let touch = monthsTouch else { return }
        monthsTouch = nil
        monthsReleased(value, years: years, startMonth: touch.startMonth, startTime: touch.startTime)
    }

    /// The finger left the columns, lifted or cancelled: the month stays, the thumb goes.
    private func monthsLifted() {
        monthsTouch = nil
        months.finger = nil
        months.overshooting = false
    }

    /// A tap or a VoiceOver step picked column `index`.
    private func selectMonth(_ index: Int, plays: Bool = true) {
        settles += 1
        monthsMoved(to: MonthsGeometry.columnCentre(index), plays: plays)
        months.finger = nil
        months.overshooting = false
    }

    /// The thumb moved to `x` along the year: lock its column, which becomes the shared
    /// month.
    private func monthsMoved(to x: CGFloat, plays: Bool = true) {
        let column = MonthsGeometry.column(at: x)
        var next = months
        next.finger = x
        let year = calendar.component(.year, from: sharedMonth)
        setMonth(SharedMonth.month(year: year, index: column, calendar: calendar))
        if column != months.active {
            if let previous = months.active {
                if plays { haptics.tick() }
                next.movingBack = column < previous
            } else {
                if plays { haptics.lock() }
                next.movingBack = false
            }
            next.crossed = true
            next.active = column
        }
        let overshooting = x < MonthsGeometry.left || x > MonthsGeometry.right
        if overshooting, !months.overshooting { haptics.edge() }
        next.overshooting = overshooting
        months = next
    }

    /// Letting go: the month stays selected. A quick sideways flick instead pages to
    /// the year before (finger moving right, as if pulling the timeline back) or after,
    /// keeping the month the touch started on.
    private func monthsReleased(_ value: DragGesture.Value, years: ClosedRange<Int>, startMonth: Int, startTime: Date) {
        let moved = value.translation.width
        let flick = value.predictedEndTranslation.width - moved
        months.finger = nil
        months.overshooting = false
        // A flick is fast: by its momentum, its release speed, or a long way covered
        // in under a third of a second.
        let quick = abs(moved) > 100 && value.time.timeIntervalSince(startTime) < 0.3
        let isFlick = abs(flick) > 120 || abs(value.velocity.width) > 500 || quick
        guard abs(moved) > 30, isFlick, abs(moved) > abs(value.translation.height) else { return }
        page(moved > 0 ? -1 : 1, years: years, keeping: startMonth)
    }

    /// Another year, the same month: November 2026 pages to November 2025, lit, so the
    /// pill always names the lit column.
    private func page(_ step: Int, years: ClosedRange<Int>, keeping index: Int) {
        let next = calendar.component(.year, from: sharedMonth) + step
        guard years.contains(next) else {
            haptics.edge()
            return
        }
        haptics.lock()
        setMonth(SharedMonth.month(year: next, index: index, calendar: calendar))
        months = ScrubState(active: index, crossed: true, movingBack: step < 0)
    }

    // MARK: Paging between charts

    static let space = "home"

    /// A sideways swipe on Home moves between Subs, Category and Months. It leaves alone
    /// the drags that belong to a chart: the rail, the ruler, and the Months columns.
    private var chartSwipe: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .named(Self.space))
            .updating($chartSwiping) { _, isSwiping, _ in isSwiping = true }
            .onChanged { value in
                if swipeMode == nil {
                    let dx = value.translation.width, dy = value.translation.height
                    swipeMode = abs(dx) > abs(dy) * 1.3 && swipeAllowed(from: value.startLocation)
                    if swipeMode == true { settles += 1 }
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
                if step != 0, charts.indices.contains(index + step) {
                    haptics.tick()
                    go(to: charts[index + step])
                } else {
                    resetChartSwipe()
                }
            }
    }

    private func resetChartSwipe() {
        swipeMode = nil
        withAnimation(.spring(duration: 0.35, bounce: 0.1)) { swipe = 0 }
    }

    /// Whether a swipe starting at `point` (screen space) may page charts: not from what
    /// the chart itself owns, the Months columns down through their footer or the rail's or
    /// the ruler's strip, by the same hit tests their gestures use.
    private func swipeAllowed(from point: CGPoint) -> Bool {
        let point = ChartSpace.point(at: point, in: chartFrame)
        switch chart {
        case .months:
            let figures = memo.figures(model.ledger, month: pickedMonth)
            let year = memo.year(model.ledger, year: calendar.component(.year, from: figures.month))
            return MonthsGeometry.columnHit(x: point.x, y: point.y, tops: monthTops(year)) == nil
        case .category:
            return !RulerGeometry.strip.contains(point)
        case .subs:
            return !RailGeometry.ringStrip.contains(point)
        }
    }

    /// Shows `next`, sliding in from the side it lies on. The direction is set first so
    /// the outgoing chart leaves the right way.
    private func go(to next: HomeChart) {
        guard next != chart else { return }
        settles += 1
        let charts = HomeChart.allCases
        pageForward = (charts.firstIndex(of: next) ?? 0) > (charts.firstIndex(of: chart) ?? 0)
        Task { @MainActor in
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .glide(0.38)) {
                chart = next
                swipe = 0
            }
        }
    }

    // MARK: Readout

    private func readout(_ figures: HomeFigures, monthsYear: MonthsYear) -> ReadoutContent {
        let currency = figures.currency
        if chart == .category, let slab = cube.slab, figures.breakdown.slices.indices.contains(slab) {
            let slice = figures.breakdown.slices[slab]
            let words = slice.line(piece: cube.piece, currency: currency, locale: locale)
            var line = [ReadoutContent.Segment(text: words.name, color: PhoneDS.Palette.ink, yields: true)]
            if !words.rest.isEmpty { line.append(.init(text: words.rest, color: PhoneDS.Palette.ink)) }
            return ReadoutContent(
                label: .plain(slice.category.name),
                labelKey: "category-\(slice.id)",
                category: .init(
                    color: PhoneDS.category(slice.category.tint),
                    name: slice.category.name,
                    share: SharePercent.text(slice.share, locale: locale)
                ),
                amount: slice.monthly,
                currency: currency,
                line: line,
                lineKey: "\(slice.id)-\(cube.piece ?? -1)",
                accessibilityText: categorySpoken(figures) ?? ""
            )
        }
        if chart == .months, let index = months.active, monthsYear.columns.indices.contains(index) {
            let column = monthsYear.columns[index]
            let name = HomeText.monthAndYear(column.start, calendar: calendar, locale: locale)
            var line: [ReadoutContent.Segment]
            if column.isBeforeRecord {
                line = [.init(text: "No record this far back", color: PhoneDS.Palette.inkMuted)]
            } else if let largest = column.largest {
                line = [
                    .init(text: "↳ \(largest.name)", color: PhoneDS.Palette.ink, yields: true),
                    .init(text: " · \(HomeText.amount(largest.amount, currency: currency, locale: locale))", color: PhoneDS.Palette.ink),
                ]
                if monthsYear.average > 0 {
                    line.append(.init(text: "· \(HomeText.signedWhole(column.charged - monthsYear.average, currency: currency, locale: locale)) vs avg", color: PhoneDS.Palette.inkMuted, gap: 10))
                }
            } else {
                line = [.init(text: "No payments", color: PhoneDS.Palette.inkMuted)]
            }
            return ReadoutContent(
                label: .month(name: name, detail: "\(column.count) \(HomeText.payments(column.count))"),
                labelKey: "month-\(column.start.timeIntervalSinceReferenceDate)",
                amount: column.charged,
                currency: currency,
                line: line,
                lineKey: "month-\(column.start.timeIntervalSinceReferenceDate)",
                accessibilityText: "\(name), \(column.count) \(HomeText.payments(column.count)), \(HomeText.spokenAmount(column.charged, currency: currency, locale: locale))."
            )
        }
        if chart == .months {
            return ReadoutContent(
                label: .plain("Per month · average"),
                labelKey: "rest",
                amount: monthsYear.average,
                currency: currency,
                line: [],
                lineKey: "months-rest",
                accessibilityText: "Per month, average, \(HomeText.spokenAmount(monthsYear.average, currency: currency, locale: locale))."
            )
        }
        var line: [ReadoutContent.Segment] = []
        var spoken = "Per month, average, \(HomeText.spokenAmount(figures.average, currency: currency, locale: locale))."
        if let change = figures.change {
            let up = change > 0
            let since = HomeText.monthName(figures.previousMonth, calendar: calendar, locale: locale)
            let color = up ? PhoneDS.Palette.danger : PhoneDS.Palette.positive
            line.append(.init(text: "\(up ? "↑" : "↓") \(HomeText.amount(abs(change), currency: currency, locale: locale))", color: color))
            line.append(.init(text: " since \(since)", color: color, yields: true))
            spoken += " \(up ? "Up" : "Down") \(HomeText.spokenAmount(abs(change), currency: currency, locale: locale)) since \(since)."
        }
        let yearly = "\(HomeText.amount(figures.yearly, currency: currency, locale: locale)) / yr"
        line.append(.init(text: line.isEmpty ? yearly : "· \(yearly)", color: PhoneDS.Palette.inkMuted, gap: line.isEmpty ? 0 : 10))
        spoken += " \(HomeText.spokenAmount(figures.yearly, currency: currency, locale: locale)) a year."
        return ReadoutContent(
            label: .plain("Per month · average"),
            labelKey: "rest",
            amount: figures.average,
            currency: currency,
            line: line,
            lineKey: "rest",
            accessibilityText: spoken
        )
    }

    // MARK: VoiceOver

    /// "Basic-Fit, Fitness, 14,99 euros, 8% of total".
    private func railSpoken(_ figures: HomeFigures) -> String {
        if let arc, figures.breakdown.slices.indices.contains(arc) { return arcSpoken(arc, figures: figures) }
        guard let tick = rail.active, figures.railItems.indices.contains(tick),
              let place = figures.slabAndPiece(ofTick: tick)
        else { return "\(figures.railItems.count) subscriptions, none selected" }
        let slice = figures.breakdown.slices[place.slab]
        let item = figures.railItems[tick]
        let amount = HomeText.spokenAmount(item.monthly, currency: figures.currency, locale: locale)
        return "\(item.name), \(slice.category.name), \(amount), \(SharePercent.text(item.share, spoken: true, locale: locale)) of total"
    }

    /// "Fitness & health, 18,56 euros, 10% of total, 3 subscriptions".
    private func arcSpoken(_ category: Int, figures: HomeFigures) -> String {
        let slice = figures.breakdown.slices[category], count = slice.items.count
        return "\(slice.category.name), \(HomeText.spokenAmount(slice.monthly, currency: figures.currency, locale: locale)), "
            + "\(SharePercent.text(slice.share, spoken: true, locale: locale)) of total, \(count) \(count == 1 ? "subscription" : "subscriptions")"
    }

    private func rulerSpoken(_ figures: HomeFigures) -> String {
        let count = figures.breakdown.slices.count
        return categorySpoken(figures) ?? "\(count) \(count == 1 ? "category" : "categories"), none selected"
    }

    /// "Utilities, 15,98 euros a month, 9% of total, 2 subscriptions", and the lit piece.
    private func categorySpoken(_ figures: HomeFigures) -> String? {
        guard let slab = cube.slab, figures.breakdown.slices.indices.contains(slab) else { return nil }
        let slice = figures.breakdown.slices[slab], pieces = slice.pieces
        func words(_ amount: Decimal) -> String { HomeText.spokenAmount(amount, currency: figures.currency, locale: locale) }
        var text = "\(slice.category.name), \(words(slice.monthly)) a month, "
            + "\(SharePercent.text(slice.share, spoken: true, locale: locale)) of total, "
            + (slice.items.count == 1 ? slice.items[0].name : "\(slice.items.count) subscriptions")
        if slice.items.count > 1, let piece = cube.piece, pieces.indices.contains(piece) {
            text += ". \(pieces[piece].name ?? "\(pieces[piece].count) others"), \(words(pieces[piece].amount))"
        }
        return text
    }

    private func monthsSpoken(_ year: MonthsYear, figures: HomeFigures) -> String {
        guard let index = months.active, year.columns.indices.contains(index) else { return "None selected" }
        let column = year.columns[index]
        var text = "\(HomeText.monthAndYear(column.start, calendar: calendar, locale: locale)), "
            + "\(HomeText.spokenAmount(column.charged, currency: figures.currency, locale: locale)), "
            + "\(column.count) \(HomeText.payments(column.count))"
        if column.isPeak { text += ", well above average" }
        if let largest = column.largest {
            text += ", biggest \(largest.name), \(HomeText.spokenAmount(largest.amount, currency: figures.currency, locale: locale))"
        }
        return text
    }

    private func cubeSummary(_ figures: HomeFigures) -> String {
        let parts = figures.breakdown.slices.map { "\($0.category.name) \(SharePercent.text($0.share, spoken: true, locale: locale))" }
        return "Monthly average by category: " + parts.joined(separator: ", ")
    }
}

/// A touch on the Months chart.
struct MonthsTouch {
    /// The shared month's place when the touch began, which a year flick keeps.
    let startMonth: Int
    /// When the touch began, to tell a flick from a scrub.
    let startTime: Date
}

/// Caches Home's figures between the many redraws a scrub makes: they only change
/// with the library, the day or the picked month.
@MainActor
final class HomeMemo {
    private var figuresKey: (StoreDocument, Date, Date?)?
    private var cachedFigures: HomeFigures?
    private var yearKey: (StoreDocument, Date, Int)?
    private var cachedYear: MonthsYear?
    private var cachedColumns: [MonthsChart.ColumnModel] = []
    private var slabKey: HomeBreakdown?
    private var cachedSlabs: [SlabModel] = []
    private var rulerKey: HomeBreakdown?
    private var cachedRuler: RulerGeometry?
    private var ringKey: HomeBreakdown?
    private var cachedRing = RingModel(railItems: [], clusters: [])

    func figures(_ ledger: Ledger, month: Date?) -> HomeFigures {
        if let key = figuresKey, let cachedFigures, key.0 == ledger.document, key.1 == ledger.today, key.2 == month {
            return cachedFigures
        }
        let figures = HomeFigures(ledger: ledger, month: month)
        figuresKey = (ledger.document, ledger.today, month)
        cachedFigures = figures
        return figures
    }

    func year(_ ledger: Ledger, year: Int) -> MonthsYear {
        if let key = yearKey, let cachedYear, key.0 == ledger.document, key.1 == ledger.today, key.2 == year {
            return cachedYear
        }
        let result = MonthsYear(ledger: ledger, year: year)
        yearKey = (ledger.document, ledger.today, year)
        cachedYear = result
        cachedColumns = MonthsChart.columns(result, calendar: ledger.calendar)
        return result
    }

    func columns(_ year: MonthsYear, calendar: Calendar) -> [MonthsChart.ColumnModel] {
        cachedColumns.count == year.columns.count ? cachedColumns : MonthsChart.columns(year, calendar: calendar)
    }

    func slabs(_ breakdown: HomeBreakdown) -> [SlabModel] {
        if slabKey == breakdown { return cachedSlabs }
        slabKey = breakdown
        cachedSlabs = SlabModel.build(breakdown)
        return cachedSlabs
    }

    func ruler(_ breakdown: HomeBreakdown) -> RulerGeometry {
        if rulerKey == breakdown, let cachedRuler { return cachedRuler }
        rulerKey = breakdown
        let ruler = CubeHitModel(drawn: slabs(breakdown).map { ($0.z0, $0.z1) }).ruler
        cachedRuler = ruler
        return ruler
    }

    func ring(_ figures: HomeFigures) -> RingModel {
        if ringKey == figures.breakdown { return cachedRing }
        ringKey = figures.breakdown
        cachedRing = RingModel(railItems: figures.railItems, clusters: figures.railClusters)
        return cachedRing
    }
}
