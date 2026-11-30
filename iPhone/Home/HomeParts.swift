import OboloCore
import SwiftUI

// MARK: - Readout

/// What the readout above the chart says.
struct ReadoutContent: Equatable {
    enum Label: Equatable {
        /// "PER MONTH · AVERAGE".
        case plain(String)
        /// "● FITNESS · 10% OF NOV": dot and name in ink, the rest muted.
        case category(color: Color, name: String, detail: String)
        /// "AUGUST 2026 · 7 PAYMENTS": the month in ink, the rest muted.
        case month(name: String, detail: String)
    }

    struct Segment: Equatable {
        let text: String
        let color: Color
        /// Room before it.
        var gap: CGFloat = 0
        /// It is cut short when the line runs out of room; the others (the amounts)
        /// always show whole.
        var yields = false
    }

    let label: Label
    /// Identifies the label for its cross-fade.
    let labelKey: String
    let amount: Decimal
    let currency: String
    let line: [Segment]
    /// Identifies the line for its slide.
    let lineKey: String
    let accessibilityText: String
}

/// The label, the big number with its smaller currency symbol, and the line under it.
///
/// The number rolls digit by digit in the scrub direction (0.22 s); the label and the
/// line cross-fade on fixed baselines, at a fixed size. With Reduce Motion everything
/// cross-fades.
struct Readout: View {
    let content: ReadoutContent
    /// The scrub moved up the rail (or back along the months).
    let movingBack: Bool
    let reduceMotion: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            baseline(PhoneDS.font(.monoMedium, 12), height: 16) {
                label
                    .id(content.labelKey)
                    .transition(.opacity)
            }
            .animation(.easeOut(duration: 0.15), value: content.labelKey)

            number
                .frame(height: 64, alignment: .leading)
                .padding(.top, 6)

            // Cross-fades in place: it changes on every tick of a scrub, so it must not
            // move.
            baseline(PhoneDS.font(.mono, 13), height: 20) {
                line
                    .id(content.lineKey)
                    .transition(.opacity)
            }
            .padding(.top, 2)
            .animation(.easeOut(duration: 0.12), value: content.lineKey)
        }
        .padding(.top, 18)
        .padding(.horizontal, 4)
        .frame(height: 128, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.accessibilityText)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("home-readout")
    }

    /// A row whose text always sits on the same baseline, set by its own font alone: a
    /// glyph from a fallback font (an arrow, a currency sign) cannot push it up or down.
    private func baseline<Row: View>(_ font: Font, height: CGFloat, @ViewBuilder row: () -> Row) -> some View {
        Text(verbatim: "0")
            .font(font)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
                ZStack(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline), content: row)
            }
            .frame(height: height, alignment: .leading)
    }

    @ViewBuilder
    private var label: some View {
        switch content.label {
        case .plain(let text):
            Text(text).phoneLabel()
        case .category(let color, let name, let detail):
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
                Text(name).phoneLabel(color: PhoneDS.Palette.ink)
                Text("· \(detail)").phoneLabel()
            }
            .lineLimit(1)
        case .month(let name, let detail):
            HStack(spacing: 8) {
                Text(name).phoneLabel(color: PhoneDS.Palette.ink)
                Text("· \(detail)").phoneLabel()
            }
            .lineLimit(1)
        }
    }

    private var number: some View {
        let parts = HomeText.split(HomeText.amount(content.amount, currency: content.currency, locale: locale))
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !parts.prefix.isEmpty { symbol(parts.prefix) }
            Text(parts.number)
                .font(PhoneDS.font(.sans, 60))
                .tracking(-1.5)
                .monospacedDigit()
                .foregroundStyle(PhoneDS.Palette.ink)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(reduceMotion ? .opacity : .numericText(countsDown: !movingBack))
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .glide(0.22), value: content.amount)
            if !parts.suffix.isEmpty { symbol(parts.suffix) }
        }
    }

    private func symbol(_ text: String) -> some View {
        Text(text)
            .font(PhoneDS.font(.sans, 28))
            .foregroundStyle(PhoneDS.Palette.inkMuted)
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(content.line.indices, id: \.self) { index in
                let segment = content.line[index]
                Text(segment.text)
                    .foregroundStyle(segment.color)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: !segment.yields, vertical: false)
                    .padding(.leading, segment.gap)
            }
        }
        .font(PhoneDS.font(.mono, 13))
        .tracking(0.26)
        .monospacedDigit()
        .lineLimit(1)
    }
}

// MARK: - Segmented control

enum HomeChart: String, CaseIterable, Identifiable {
    case category, months, subs

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .category: "Category"
        case .months: "Months"
        case .subs: "Subs"
        }
    }

    var spokenTitle: String {
        switch self {
        case .category: "Category"
        case .months: "Months"
        case .subs: "Subscriptions"
        }
    }
}

/// CATEGORY | MONTHS | SUBS: a pill-shaped switch, mono 11 pt.
struct ChartSwitch: View {
    let selection: HomeChart
    let onSelect: (HomeChart) -> Void
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(HomeChart.allCases) { chart in
                let isOn = selection == chart
                Button {
                    onSelect(chart)
                } label: {
                    Text(chart.title)
                        .phoneLabel(size: 11, color: isOn ? PhoneDS.Palette.ink : PhoneDS.Palette.inkMuted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background {
                            if isOn {
                                Capsule().fill(PhoneDS.Palette.bg300)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(chart.spokenTitle)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(PhoneDS.Palette.bg100))
        .overlay(Capsule().stroke(PhoneDS.Palette.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chart")
    }
}

// MARK: - Month card

/// NOVEMBER · 6 PAYMENTS, what the month charges, a strip of 48 ticks (paid in orange)
/// and paid / to come. Payments own runs of ticks by amount; a run's first tick is taller.
struct MonthCard: View, Equatable {
    let figures: MonthCardFigures
    /// Counts the touches on Home, which settle the strip's fill.
    var settles = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(figures.month) · \(Text(verbatim: "\(figures.count)").foregroundStyle(PhoneDS.Palette.ink)) \(HomeText.payments(figures.count))")
                    .phoneLabel()
                Spacer(minLength: 8)
                Text(figures.total)
                    .font(PhoneDS.font(.mono, 14))
                    .tracking(0.28)
                    .monospacedDigit()
                    .foregroundStyle(PhoneDS.Palette.ink)
            }
            .lineLimit(1)

            TickStrip(month: figures.monthStart, ticks: figures.ticks, settles: settles)
                // Another month is another strip, which fills again.
                .id(figures.monthStart)
            .padding(.top, 14)
            .padding(.bottom, 12)

            HStack {
                Text("\(Text(figures.paid).foregroundStyle(PhoneDS.Palette.ink)) paid").phoneLabel()
                Spacer(minLength: 8)
                if figures.excluded > 0 {
                    Text("\(Text(verbatim: "\(figures.excluded)").foregroundStyle(PhoneDS.Palette.warning)) without a rate ·").phoneLabel()
                }
                Text("\(Text(figures.toCome).foregroundStyle(PhoneDS.Palette.ink)) to come").phoneLabel()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(PhoneDS.Palette.bg200))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(PhoneDS.Palette.line, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(figures.spoken)
        .accessibilityIdentifier("home-card")
    }
}

/// The card's figures, formatted.
struct MonthCardFigures: Equatable {
    struct Tick: Equatable {
        /// Its place among the paid ticks; `nil` for one still to come.
        let paidOrdinal: Int?
        let isRunStart: Bool
    }

    let monthStart: Date
    let month: String
    let count: Int
    let total: String
    let paid: String
    let toCome: String
    let excluded: Int
    let ticks: [Tick]
    let spoken: String

    init(_ figures: HomeFigures, locale: Locale) {
        let progress = figures.progress
        let currency = figures.currency
        // Another year's month names its year: "AUGUST 2025".
        let name = figures.isOtherYear
            ? HomeText.monthAndYear(progress.month, calendar: figures.calendar, locale: locale)
            : HomeText.monthName(progress.month, calendar: figures.calendar, locale: locale)
        monthStart = progress.month
        month = name
        count = progress.payments.count
        total = HomeText.amount(progress.total, currency: currency, locale: locale)
        paid = HomeText.amount(progress.paid, currency: currency, locale: locale)
        toCome = HomeText.amount(progress.toCome, currency: currency, locale: locale)
        excluded = progress.excludedCount
        let owners = figures.cardOwners
        var paidSoFar = 0
        ticks = owners.indices.map { index in
            let owner = owners[index]
            let isPaid = owner.map { progress.payments.indices.contains($0) && progress.payments[$0].isPaid } ?? false
            defer { if isPaid { paidSoFar += 1 } }
            return Tick(
                paidOrdinal: isPaid ? paidSoFar : nil,
                isRunStart: owner != nil && (index == 0 || owners[index - 1] != owner)
            )
        }
        spoken = "\(name), \(count) \(HomeText.payments(count)), \(HomeText.spokenAmount(progress.total, currency: currency, locale: locale)). "
            + "\(HomeText.spokenAmount(progress.paid, currency: currency, locale: locale)) paid, "
            + "\(HomeText.spokenAmount(progress.toCome, currency: currency, locale: locale)) to come."
    }
}

// MARK: - Top bar

/// The month pill names Home's one shared month and picks it: the picked month's
/// year inline, the other years the Months chart reaches as submenus, and a way back
/// to this month.
struct HomeTopBar: View {
    let monthTitle: String
    let years: ClosedRange<Int>
    let currentMonth: Date
    let calendar: Calendar
    @Binding var selectedMonth: Date
    let attentionCount: Int
    let onAttention: () -> Void
    let onSettings: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                let pickedYear = calendar.component(.year, from: selectedMonth)
                if selectedMonth != currentMonth {
                    Button {
                        selectedMonth = currentMonth
                    } label: {
                        Label("This month", systemImage: "arrow.uturn.backward")
                    }
                }
                Section(String(pickedYear)) {
                    monthPicker(year: pickedYear)
                }
                Section {
                    ForEach(years.reversed().filter { $0 != pickedYear }, id: \.self) { year in
                        Menu(String(year)) {
                            monthPicker(year: year)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(monthTitle)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .medium))
                }
                .phoneLabel(color: PhoneDS.Palette.ink)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(Capsule().fill(PhoneDS.Palette.bg200))
                .overlay(Capsule().stroke(PhoneDS.Palette.line, lineWidth: 1))
                .contentShape(Capsule())
            }
            .accessibilityLabel("Month, \(monthTitle)")
            .accessibilityIdentifier("home-month")

            Spacer(minLength: 0)

            if attentionCount > 0 {
                Button(action: onAttention) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 12, weight: .regular))
                        Text(verbatim: "\(attentionCount)")
                    }
                    .phoneLabel(color: PhoneDS.Palette.warning)
                    .padding(.horizontal, 13)
                    .frame(height: 32)
                    .overlay(Capsule().stroke(PhoneDS.Palette.warning.opacity(0.35), lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(attentionCount) \(attentionCount == 1 ? "subscription needs" : "subscriptions need") attention")
            }

            Button(action: onSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(PhoneDS.Palette.inkMuted)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(PhoneDS.Palette.bg200))
                    .overlay(Circle().stroke(PhoneDS.Palette.line, lineWidth: 1))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .frame(height: 44)
        .padding(.horizontal, 2)
    }

    private func monthPicker(year: Int) -> some View {
        Picker("Month", selection: $selectedMonth) {
            ForEach(0..<12, id: \.self) { index in
                let month = SharedMonth.month(year: year, index: index, calendar: calendar)
                Text(HomeText.monthAndYear(month, calendar: calendar, locale: locale)).tag(month)
            }
        }
        .pickerStyle(.inline)
    }
}
