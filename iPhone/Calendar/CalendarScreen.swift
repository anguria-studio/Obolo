import OboloCore
import SwiftUI
import UIKit

/// A month of payments: its days, its key, and under them the picked day's payments.
struct CalendarScreen: View {
    let model: PhoneLibrary
    /// The month panel, which the app's shell shows over everything.
    @Binding var monthPanel: MonthPanelRequest?

    @State private var pick: CalendarPick
    /// Where the days sit, on their own clock: a press or a finger picks up from exactly there.
    @State private var slide = MonthSlide()
    @State private var pageWidth: CGFloat = 402
    /// Which way the title last moved: 1 a later month, -1 an earlier one.
    @State private var titleDirection = 1
    @State private var titleFrame: CGRect = .zero
    @State private var memo = CalendarMemo()
    @State private var detail: DetailRoute?
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The title's move, as on the Mac.
    private static let titleCurve = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.3)

    init(model: PhoneLibrary, monthPanel: Binding<MonthPanelRequest?>) {
        self.model = model
        _monthPanel = monthPanel
        _pick = State(initialValue: CalendarPick(today: model.ledger.today, calendar: model.calendar))
    }

    private var calendar: Calendar { model.calendar }
    private var currency: String { Subscription.normalizedCurrency(model.document.settings.baseCurrency) }

    var body: some View {
        Group {
            if !model.isLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.loadError, model.document.subscriptions.isEmpty {
                LibraryFailure(model: model, error: error)
            } else {
                page(memo.month(pick.month, ledger: model.ledger, locale: locale))
            }
        }
        .background(PhoneDS.Palette.bg100)
        .sheet(item: $detail) { DetailSheet(model: model, id: $0.id) }
        // A tapped reminder has its own to show; one being edited stays.
        .onChange(of: ReminderRoute.shared.roomWanted) { _, _ in
            if ReminderRoute.depth <= 1 { detail = nil }
        }
        .onChange(of: calendar.startOfDay(for: model.ledger.today), initial: true) { _, today in pick.advance(to: today) }
        .task {
            // Midnight, with the app open.
            for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged).map({ _ in () }) {
                model.refreshLedger()
            }
        }
        #if DEBUG
        .onAppear {
            // A day to open on, for the screenshots.
            if let text = UserDefaults.standard.string(forKey: "calendarDay"), let day = PhoneClock.day(text, timeZone: calendar.timeZone) {
                pick.show(day)
                pick.pick(day)
            }
        }
        #endif
    }

    private func page(_ month: CalendarMonth) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, CalendarGridSpace.margin)
                weekdays
                    .padding(.horizontal, CalendarGridSpace.margin)
                    .padding(.top, 12)
                days(month)
                    .padding(.top, 8)
                CalendarKey(total: CalendarTotal(count: month.count, sum: month.sum, currency: currency, locale: locale))
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .id(month.month)
                    .transition(.opacity)
                payments(month)
                    .padding(.horizontal, CalendarGridSpace.margin)
                    .padding(.top, 30)
            }
            .padding(.bottom, 16)
            .animation(.easeOut(duration: 0.18), value: pick)
        }
        .accessibilityIdentifier("calendar")
        // The days go under the clock, not over it.
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 0).background(PhoneDS.Palette.bg100.ignoresSafeArea(edges: .top))
        }
    }

    // MARK: Moving between months

    /// Changes the month with `change`, sliding the days by one page in `direction`. A press
    /// while they still slide takes the next month from wherever they are.
    private func move(_ direction: Int, _ change: () -> Void) {
        guard direction != 0 else { return change() }
        titleDirection = direction
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.2)) { change() }
            return
        }
        let from = slide.current
        withAnimation(Self.titleCurve) { change() }
        // The month that was showing is now one page back: it stays where it is, and all of
        // them ease home from there.
        slide.settle(from: from + CGFloat(direction) * pageWidth, velocity: 0, kind: .curve)
    }

    private func step(_ direction: Int) {
        UISelectionFeedbackGenerator().selectionChanged()
        show(MonthRange.start(of: pick.month, offsetByMonths: direction, calendar: calendar))
    }

    private func show(_ month: Date) {
        move(month > pick.month ? 1 : month < pick.month ? -1 : 0) { pick.show(month) }
    }

    private func showToday() {
        let month = MonthRange.start(of: model.ledger.today, calendar: calendar)
        move(month > pick.month ? 1 : month < pick.month ? -1 : 0) { pick.showToday() }
    }

    private func openMonths() {
        PhonePanels.withoutAnimation {
            monthPanel = MonthPanelRequest(
                anchor: titleFrame,
                // As far ahead as the Mac's.
                model: MonthPickerModel(ledger: model.ledger, picked: pick.month, yearsAhead: 5),
                onPick: show
            )
        }
    }

    /// The days follow the finger, and on release coast on with its speed to the nearest month.
    private func swipe(_ phase: CalendarSwipe.Phase) {
        switch phase {
        case .began:
            if !reduceMotion { slide.hold() }
        case .changed(let dx):
            if !reduceMotion { slide.drag(by: dx, limit: pageWidth * CGFloat(CalendarPaging.most)) }
        case .ended(let dx, let velocity):
            let offset = reduceMotion ? dx : slide.current
            let pages = CalendarPaging.pages(offset: offset, velocity: velocity, width: pageWidth)
            if pages != 0 {
                tick(abs(pages))
                titleDirection = pages > 0 ? 1 : -1
                let month = MonthRange.start(of: pick.month, offsetByMonths: pages, calendar: calendar)
                withAnimation(reduceMotion ? .easeOut(duration: 0.2) : Self.titleCurve) { pick.show(month) }
            }
            if !reduceMotion { slide.settle(from: offset + CGFloat(pages) * pageWidth, velocity: velocity, kind: .spring) }
        }
    }

    /// A tick for each month that goes by.
    private func tick(_ months: Int) {
        let haptic = UISelectionFeedbackGenerator()
        haptic.selectionChanged()
        guard months > 1 else { return }
        Task { @MainActor in
            for _ in 1..<months {
                try? await Task.sleep(for: .milliseconds(60))
                haptic.selectionChanged()
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            // Too narrow for all of it, as beside Today, it is set smaller; only then does the
            // year go.
            ViewThatFits(in: .horizontal) {
                titleButton(size: 26)
                titleButton(size: 24)
                titleButton(size: 22)
                titleButton(size: 20)
                titleButton(size: 26, withYear: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !pick.isThisMonth {
                Button("Today", action: showToday)
                    .buttonStyle(FormPillStyle())
                    .accessibilityLabel(Text(verbatim: "Today"))
                    .accessibilityIdentifier("calendar-today")
                    .transition(.opacity)
            }
            HStack(spacing: -2) {
                arrow("chevron.left", "Previous month", "calendar-previous") { step(-1) }
                arrow("chevron.right", "Next month", "calendar-next") { step(1) }
            }
        }
        .padding(.leading, 4)
        .frame(minHeight: 44)
        // As far up as All's own title.
        .padding(.top, -2)
    }

    private func titleButton(size: CGFloat, withYear: Bool = true) -> some View {
        let isOpen = monthPanel != nil
        return Button(action: openMonths) {
            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    Text(title(size: size, withYear: withYear))
                        .font(PhoneDS.font(.sansMedium, size))
                        .tracking(-size / 100)
                        .lineLimit(1)
                        .fixedSize()
                        .id(pick.month)
                        .transition(titleTransition)
                }
                Image(systemName: "chevron.down")
                    .phoneSymbol(13, weight: .medium)
                    .foregroundStyle(PhoneDS.Palette.inkMuted)
                    .rotationEffect(.degrees(isOpen ? -180 : 0))
                    .animation(reduceMotion ? nil : PhonePanels.animation, value: isOpen)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { titleFrame = $0 }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "Month, \(HomeText.monthAndYear(pick.month, calendar: calendar, locale: locale))"))
        .accessibilityHint("Choose another month.")
        .accessibilityAddTraits(.isHeader)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("calendar-title")
    }

    private func arrow(_ symbol: String, _ label: LocalizedStringKey, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(PhoneDS.Palette.inkMuted)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private var titleTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let shift = CGFloat(titleDirection) * 8
        return .asymmetric(
            insertion: .offset(x: shift).combined(with: .opacity), removal: .offset(x: -shift).combined(with: .opacity)
        )
    }

    private func title(size: CGFloat, withYear: Bool) -> AttributedString {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        var name = AttributedString(pick.month.formatted(style.month(.wide)))
        name.foregroundColor = PhoneDS.Palette.ink
        guard withYear else { return name }
        var year = AttributedString(" " + pick.month.formatted(style.year()))
        year.foregroundColor = PhoneDS.Palette.inkMuted
        year.font = PhoneDS.font(.sans, size)
        return name + year
    }

    private var weekdays: some View {
        HStack(spacing: CalendarGridSpace.gap) {
            ForEach(Array(CalendarMonth.weekdays(calendar).enumerated()), id: \.offset) { _, letter in
                Text(verbatim: letter)
                    .phoneLabel(size: 11)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: 16)
        // The grid's columns: they grow as little as its days.
        .dynamicTypeSize(...PhoneTextScale.chartCap)
        .accessibilityHidden(true)
    }

    // MARK: Days

    /// Only the days move; the weekdays and the key stay. The pages run to the screen's edges.
    private func days(_ month: CalendarMonth) -> some View {
        // The room there is, whatever the pages take: they are as wide as it is.
        Color.clear
            .frame(height: CalendarGridSpace.height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = max(1, $0) }
            .overlay { pages(month) }
            .clipped()
            .contentShape(Rectangle())
            .gesture(CalendarSwipe(onPhase: swipe))
    }

    @ViewBuilder
    private func pages(_ month: CalendarMonth) -> some View {
        if reduceMotion {
            ZStack {
                grid(month, picked: pick.day)
                    .id(month.month)
                    .transition(.opacity)
            }
        } else {
            // Read here, so that a finger or a new slide redraws the pages.
            let isSliding = slide.isAnimating
            let _ = slide.resting
            TimelineView(.animation(paused: !isSliding)) { context in
                let offset = slide.value(at: context.date)
                ZStack {
                    ForEach(CalendarPaging.visible(offset: offset, width: pageWidth), id: \.self) { page in
                        let shown = page == 0 ? month : memo.month(
                            MonthRange.start(of: month.month, offsetByMonths: page, calendar: calendar), ledger: model.ledger, locale: locale
                        )
                        grid(shown, picked: page == 0 ? pick.day : nil)
                            .frame(width: pageWidth)
                            .offset(x: CGFloat(page) * pageWidth + offset)
                            .transition(.identity)
                            .id(shown.month)
                            .allowsHitTesting(page == 0)
                            .accessibilityHidden(page != 0)
                    }
                }
                .animation(nil, value: month.month)
            }
        }
    }

    private func grid(_ month: CalendarMonth, picked: Date?) -> some View {
        CalendarGrid(month: month, picked: picked, calendar: calendar, onPick: tap)
            .equatable()
            .padding(.horizontal, CalendarGridSpace.margin)
    }

    private func tap(_ day: Date) {
        if pick.pick(day) { UISelectionFeedbackGenerator().selectionChanged() }
    }

    // MARK: The picked day

    @ViewBuilder
    private func payments(_ month: CalendarMonth) -> some View {
        // The old day and the new one over each other while they cross-fade.
        ZStack(alignment: .top) {
            if let day = month.day(pick.day) {
                VStack(spacing: 6) {
                    CalendarDayLine(text: CalendarDayText(day, ledger: model.ledger, locale: locale))
                        .padding(.bottom, 2)
                    ForEach(Array(day.payments.enumerated()), id: \.offset) { _, payment in
                        if let row = model.ledger.summary(id: payment.subscriptionID) {
                            AllCard(
                                row: row,
                                text: AllCardText(payment, of: row, ledger: model.ledger, locale: locale),
                                showsCategory: true,
                                onOpen: { detail = DetailRoute(id: row.id) }
                            )
                        }
                    }
                }
                .id(day.date)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private struct DetailRoute: Identifiable { let id: Subscription.ID }
}

/// ■ MONTHLY ■ YEARLY, and the month's count and total.
private struct CalendarKey: View {
    let total: CalendarTotal

    var body: some View {
        // Side by side; on a narrow phone closer together, and then on two lines.
        ViewThatFits(in: .horizontal) {
            row(spacing: 16)
            row(spacing: 8)
            VStack(alignment: .leading, spacing: 8) {
                cycles(spacing: 16)
                figures.lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(minHeight: 16)
    }

    private func row(spacing: CGFloat) -> some View {
        HStack(spacing: 0) {
            cycles(spacing: spacing)
            Spacer(minLength: spacing)
            figures.fixedSize()
        }
    }

    private func cycles(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            cycle("Monthly", PhoneDS.category(.violet))
            cycle("Yearly", PhoneDS.Palette.cycleYearly)
        }
        .fixedSize()
    }

    private func cycle(_ title: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
            Text(title).phoneLabel()
        }
    }

    private var figures: some View {
        (total.count == 0
            ? Text("No payments this month")
            : Text(verbatim: "\(total.count)").foregroundStyle(PhoneDS.Palette.ink) + Text(verbatim: " · ") + CalendarTotal.words(total))
            .phoneLabel()
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: spoken))
            .accessibilityIdentifier("calendar-total")
    }

    private var spoken: String {
        guard total.count > 0 else { return "No payments this month" }
        let excluded = total.excluded > 0 ? ", \(total.excluded) without a rate" : ""
        return "\(total.count) \(total.count == 1 ? "payment" : "payments")\(excluded), \(total.isUnknown ? "total unknown" : total.amount)"
    }
}

extension CalendarTotal {
    /// "1 without a rate · 241,71 €"; only "–" when none has one.
    static func words(_ total: CalendarTotal) -> Text {
        let amount = Text(verbatim: total.amount).foregroundStyle(total.isUnknown ? PhoneDS.Palette.warning : PhoneDS.Palette.ink)
        guard total.excluded > 0, !total.isUnknown else { return amount }
        return Text(verbatim: "\(total.excluded)").foregroundStyle(PhoneDS.Palette.warning) + Text(" without a rate") + Text(verbatim: " · ") + amount
    }
}

/// WED 25 NOV · TOMORROW, and what the day's payments come to.
private struct CalendarDayLine: View {
    let text: CalendarDayText

    var body: some View {
        HStack(spacing: 8) {
            day
                .phoneLabel(size: 11)
                .fixedSize()
            Spacer(minLength: 0)
            (text.total.map { CalendarTotal.words($0) } ?? Text("No payments"))
                .phoneLabel(size: 11)
                .monospacedDigit()
                .minimumScaleFactor(0.7)
        }
        .lineLimit(1)
        .frame(minHeight: 16)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text.spoken))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("calendar-line")
    }

    private var day: Text {
        let date = Text(verbatim: text.date).foregroundStyle(PhoneDS.Palette.ink)
        return switch text.when {
        case .today: date + Text(verbatim: " · ") + Text("today")
        case .soon(let words): date + Text(verbatim: " · ") + Text(verbatim: words).foregroundStyle(PhoneDS.Palette.warning)
        case .none: date
        }
    }
}

/// Each month worked out once while the library stays as it is.
@MainActor
final class CalendarMemo {
    private var key: (StoreDocument, Date, Locale)?
    private var months: [Date: CalendarMonth] = [:]

    func month(_ date: Date, ledger: Ledger, locale: Locale) -> CalendarMonth {
        if key.map({ $0 != (ledger.document, ledger.today, locale) }) ?? true {
            key = (ledger.document, ledger.today, locale)
            months = [:]
        }
        let start = MonthRange.start(of: date, calendar: ledger.calendar)
        if let month = months[start] { return month }
        let month = CalendarMonth(month: start, ledger: ledger, locale: locale)
        months[start] = month
        return month
    }
}
