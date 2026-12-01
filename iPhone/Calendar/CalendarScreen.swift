import OboloCore
import SwiftUI
import UIKit

/// A month of payments: its days, its key, and under them the picked day's payments.
struct CalendarScreen: View {
    let model: PhoneLibrary

    @State private var pick: CalendarPick
    @State private var memo = CalendarMemo()
    @State private var detail: DetailRoute?
    @Environment(\.locale) private var locale

    init(model: PhoneLibrary) {
        self.model = model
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

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(PhoneDS.font(.sansMedium, 26))
                .tracking(-0.26)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("calendar-title")
            Spacer(minLength: 0)
        }
        .padding(.leading, 4)
        .frame(height: 44)
        // As far up as All's own title.
        .padding(.top, -2)
    }

    private var title: AttributedString {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        var name = AttributedString(pick.month.formatted(style.month(.wide)))
        name.foregroundColor = PhoneDS.Palette.ink
        var year = AttributedString(" " + pick.month.formatted(style.year()))
        year.foregroundColor = PhoneDS.Palette.inkMuted
        year.font = PhoneDS.font(.sans, 26)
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
        .frame(height: 16)
        .accessibilityHidden(true)
    }

    // MARK: Days

    private func days(_ month: CalendarMonth) -> some View {
        CalendarGrid(month: month, picked: pick.day, calendar: calendar, onPick: tap)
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
            row(spacing: 10)
            VStack(alignment: .leading, spacing: 8) {
                cycles(spacing: 16)
                figures.lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(minHeight: 16)
    }

    private func row(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            cycles(spacing: spacing)
            Spacer(minLength: 0)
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
        .frame(height: 16)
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
