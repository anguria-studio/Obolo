import OboloCore
import SwiftUI

// MARK: - Readout

/// What the readout above the chart says.
struct ReadoutContent: Equatable {
    enum Label: Equatable {
        /// "PER MONTH · AVERAGE".
        case plain(String)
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

    /// A picked category: its name, its amount beside its share, and one line.
    struct Category: Equatable {
        let color: Color
        let name: String
        let share: String
    }

    let label: Label
    /// Identifies the label for its cross-fade.
    let labelKey: String
    /// Set for a picked category, which has a layout of its own.
    var category: Category?
    let amount: Decimal
    let currency: String
    let line: [Segment]
    /// Identifies the line for its slide.
    let lineKey: String
    let accessibilityText: String
}

/// The label, the big number with its smaller currency symbol, and the line under it.
///
/// The number rolls digit by digit in the scrub direction (0.22 s), a category's share
/// with it; the label and the line cross-fade on fixed baselines, at a fixed size. A
/// picked category has its own layout of the same height, and the two cross-fade in
/// place. With Reduce Motion everything cross-fades.
struct Readout: View {
    let content: ReadoutContent
    /// The scrub moved up the rail (or back along the months).
    let movingBack: Bool
    let reduceMotion: Bool
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var textSize

    /// 128 pt at the default text size, and taller as its figures grow, up to their cap.
    /// HomeScreen sums it with the rest, so that the chart gives up what it gains.
    static func height(_ size: DynamicTypeSize) -> CGFloat {
        func growth(_ value: CGFloat, _ style: Font.TextStyle) -> CGFloat {
            TextScale.scaled(value, style, at: size, upTo: TextScale.figureCap) - value
        }
        let standard = growth(16, .caption) + growth(64, .largeTitle) + growth(20, .footnote)
        let category = growth(28, .title2) + growth(52, .largeTitle) + growth(20, .footnote)
        return 128 + max(standard, category)
    }

    /// A row's height, grown as its text is.
    private func scaled(_ value: CGFloat, _ style: Font.TextStyle) -> CGFloat {
        TextScale.scaled(value, style, at: textSize, upTo: TextScale.figureCap)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let category = content.category {
                categoryRows(category).transition(.opacity)
            } else {
                standardRows.transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: content.category != nil)
        .padding(.top, 18)
        .padding(.horizontal, 4)
        .frame(height: Self.height(textSize), alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Big figures: they grow with Larger Text only so far.
        .dynamicTypeSize(...TextScale.figureCap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.accessibilityText)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("home-readout")
    }

    private var standardRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            baseline(DesignSystem.font(.monoMedium, 12), height: scaled(16, .caption)) {
                label
                    .id(content.labelKey)
                    .transition(.opacity)
            }
            .animation(.easeOut(duration: 0.15), value: content.labelKey)

            number
                .frame(height: scaled(64, .largeTitle), alignment: .leading)
                .padding(.top, 6)

            lineRow()
        }
    }

    /// The category's name; its amount, and its share on the same baseline at the right;
    /// then one line, with what the share is of.
    private func categoryRows(_ category: ReadoutContent.Category) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            baseline(DesignSystem.font(.sansMedium, 22), height: scaled(28, .title2)) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(category.color)
                        .frame(width: 12, height: 12)
                        // Centred on the capitals.
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                    Text(category.name)
                        .font(DesignSystem.font(.sansMedium, 22))
                        .tracking(-0.22)
                        .foregroundStyle(DesignSystem.Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .id(content.labelKey)
                .transition(.opacity)
            }
            .animation(.easeOut(duration: 0.15), value: content.labelKey)

            HStack(alignment: .firstTextBaseline, spacing: 0) {
                // It shrinks before it gives way; the share never does either.
                Text(categoryAmount)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(roll)
                    .animation(rolling, value: content.amount)
                Spacer(minLength: 12)
                Text(category.share)
                    .font(DesignSystem.font(.sans, 48))
                    .tracking(-1.2)
                    .monospacedDigit()
                    .foregroundStyle(category.color)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
                    .contentTransition(roll)
                    .animation(rolling, value: category.share)
                    .animation(.easeOut(duration: 0.15), value: category.color)
            }
            // Its own height, then the row's: proposed 52 pt, the amount would shrink to it.
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: scaled(52, .largeTitle))
            .padding(.top, 4)

            lineRow(trailing: "of total")
        }
    }

    /// "15,98" with its symbol smaller, as one text so that they shrink together.
    private var categoryAmount: AttributedString {
        let parts = HomeText.split(HomeText.amount(content.amount, currency: content.currency, locale: locale))
        func piece(_ text: String, size: CGFloat, color: Color, gap: CGFloat = 0) -> AttributedString {
            var result = AttributedString(text)
            result.font = DesignSystem.font(.sans, size)
            result.foregroundColor = color
            result.kern = -0.025 * size
            if gap > 0, let last = result.characters.indices.last { result[last...].kern = gap }
            return result
        }
        var text = AttributedString()
        if !parts.prefix.isEmpty { text += piece(parts.prefix, size: 24, color: DesignSystem.Palette.inkMuted, gap: 8) }
        text += piece(parts.number, size: 48, color: DesignSystem.Palette.ink, gap: parts.suffix.isEmpty ? 0 : 8)
        if !parts.suffix.isEmpty { text += piece(parts.suffix, size: 24, color: DesignSystem.Palette.inkMuted) }
        return text
    }

    private var roll: ContentTransition { reduceMotion ? .opacity : .numericText(countsDown: !movingBack) }
    private var rolling: Animation { reduceMotion ? .easeOut(duration: 0.15) : .glide(0.22) }

    /// Cross-fades in place: it changes on every step of a scrub, so it must not move. What
    /// `trailing` says at its far end does not change, so it does not fade.
    private func lineRow(trailing: String? = nil) -> some View {
        baseline(DesignSystem.font(.mono, 13), height: scaled(20, .footnote)) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ZStack(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
                    line
                        .id(content.lineKey)
                        .transition(.opacity)
                }
                if let trailing {
                    Spacer(minLength: 12)
                    Text(trailing)
                        .font(DesignSystem.font(.mono, 13))
                        .tracking(0.26)
                        .foregroundStyle(DesignSystem.Palette.inkMuted)
                        .fixedSize()
                        .layoutPriority(1)
                }
            }
        }
        .padding(.top, 2)
        .animation(.easeOut(duration: 0.12), value: content.lineKey)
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
        case .month(let name, let detail):
            HStack(spacing: 8) {
                Text(name).phoneLabel(color: DesignSystem.Palette.ink)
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
                .font(DesignSystem.font(.sans, 60))
                .tracking(-1.5)
                .monospacedDigit()
                .foregroundStyle(DesignSystem.Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .contentTransition(roll)
                .animation(rolling, value: content.amount)
            if !parts.suffix.isEmpty { symbol(parts.suffix) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func symbol(_ text: String) -> some View {
        Text(text)
            .font(DesignSystem.font(.sans, 28))
            .foregroundStyle(DesignSystem.Palette.inkMuted)
            .fixedSize()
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
        .font(DesignSystem.font(.mono, 13))
        .tracking(0.26)
        .monospacedDigit()
        .lineLimit(1)
    }
}

// MARK: - Segmented control

enum HomeChart: String, CaseIterable, Identifiable {
    case subs, category, months

    var id: String { rawValue }

    /// The height of the chart's own design space.
    var spaceHeight: CGFloat { self == .months ? ChartSpace.monthsHeight : ChartSpace.height }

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

/// SUBS | CATEGORY | MONTHS: a pill-shaped switch, mono 11 pt.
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
                        .phoneLabel(size: 11, color: isOn ? DesignSystem.Palette.ink : DesignSystem.Palette.inkMuted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background {
                            if isOn {
                                SegmentOn()
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: chart.spokenTitle))
                .accessibilityIdentifier(chart.spokenTitle)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(DesignSystem.Palette.segmentTrack))
        .overlay(Capsule().stroke(DesignSystem.Palette.segmentTrackEdge, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chart")
    }
}

// MARK: - Month card

/// NOVEMBER · 6 PAYMENTS, what the month charges, a strip of 48 ticks (paid in orange)
/// and paid / to come. Payments own runs of ticks by amount; every tick is 22 pt, as on the Mac.
struct MonthCard: View, Equatable {
    let figures: MonthCardFigures
    let textSize: DynamicTypeSize
    /// Whether the strip's fill plays for this month, and once it can be seen.
    var fills = false
    var isOnScreen = true
    /// Counts the touches on Home, which settle the fill.
    var settles = 0

    var body: some View {
        VStack(spacing: 0) {
            cardLine {
                HStack {
                    monthLabel
                    Spacer(minLength: 8)
                    totalLabel
                }
            } stacked: {
                monthLabel
                totalLabel
            }

            TickStrip(
                month: figures.monthStart, ticks: figures.ticks, fills: fills, isOnScreen: isOnScreen, settles: settles
            )
                // Another month is another strip, with a fill of its own.
                .id(figures.monthStart)
            .padding(.top, 12)
            .padding(.bottom, 12)

            cardLine {
                HStack {
                    paidLabel
                    Spacer(minLength: 8)
                    if figures.excluded > 0 { missingRatesLabel(divider: " ·") }
                    toComeLabel
                }
                .minimumScaleFactor(0.8)
            } stacked: {
                paidLabel
                toComeLabel
                if figures.excluded > 0 { missingRatesLabel(divider: "") }
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(DesignSystem.Palette.bg200))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(DesignSystem.Palette.line, lineWidth: 1))
        // Its words are labels, and it shares Home with the chart: it grows as far as they do.
        .dynamicTypeSize(...TextScale.labelCap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(figures.spoken)
        .accessibilityIdentifier("home-card")
    }

    @ViewBuilder
    private func cardLine<Row: View, Stacked: View>(@ViewBuilder row: () -> Row, @ViewBuilder stacked: () -> Stacked) -> some View {
        if textSize > .large {
            ViewThatFits(in: .horizontal) {
                row().lineLimit(1)
                VStack(alignment: .leading, spacing: 4, content: stacked)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            row().lineLimit(1)
        }
    }

    private var monthLabel: some View {
        Text("\(figures.month) · \(Text(verbatim: "\(figures.count)").foregroundStyle(DesignSystem.Palette.ink)) \(HomeText.payments(figures.count))")
            .phoneLabel()
    }

    private var totalLabel: some View {
        Text(figures.total)
            .font(DesignSystem.font(.mono, 14))
            .tracking(0.28)
            .monospacedDigit()
            .foregroundStyle(DesignSystem.Palette.ink)
    }

    private var paidLabel: some View {
        Text("\(Text(figures.paid).foregroundStyle(DesignSystem.Palette.ink)) paid").phoneLabel()
    }

    private var toComeLabel: some View {
        Text("\(Text(figures.toCome).foregroundStyle(DesignSystem.Palette.ink)) to come").phoneLabel()
    }

    private func missingRatesLabel(divider: String) -> some View {
        Text("\(Text(verbatim: "\(figures.excluded)").foregroundStyle(DesignSystem.Palette.warning)) without a rate\(divider)")
            .phoneLabel()
    }
}


/// The card's figures, formatted.
struct MonthCardFigures: Equatable {
    struct Tick: Equatable {
        /// Its place among the paid ticks; `nil` for one still to come.
        let paidOrdinal: Int?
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
        ticks = owners.map { owner in
            let isPaid = owner.map { progress.payments.indices.contains($0) && progress.payments[$0].isPaid } ?? false
            defer { if isPaid { paidSoFar += 1 } }
            return Tick(paidOrdinal: isPaid ? paidSoFar : nil)
        }
        spoken = "\(name), \(count) \(HomeText.payments(count)), \(HomeText.spokenAmount(progress.total, currency: currency, locale: locale)). "
            + "\(HomeText.spokenAmount(progress.paid, currency: currency, locale: locale)) paid, "
            + "\(HomeText.spokenAmount(progress.toCome, currency: currency, locale: locale)) to come."
    }
}

// MARK: - Top bar

/// The gear.
struct HomeSettingsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
                .font(.system(size: 17, weight: .light))
                .foregroundStyle(DesignSystem.Palette.inkMuted)
                .frame(width: 40, height: 40)
                .background(Circle().fill(DesignSystem.Palette.bg200))
                .overlay(Circle().stroke(DesignSystem.Palette.line, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
    }
}

/// The month pill names Home's one shared month and opens the panel that picks it.
struct HomeTopBar: View {
    let monthTitle: String
    let isPanelOpen: Bool
    /// The pill was tapped; its frame, in the screen's coordinates.
    let onMonths: (CGRect) -> Void
    let attentionCount: Int
    /// The ⚠ pill was tapped; its frame, in the screen's coordinates.
    let onAttention: (CGRect) -> Void
    let onSettings: () -> Void

    @State private var pillFrame: CGRect = .zero
    @State private var attentionFrame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Button { onMonths(pillFrame) } label: {
                HStack(spacing: 6) {
                    Text(monthTitle)
                    Image(systemName: "chevron.down")
                        .phoneSymbol(11, weight: .medium)
                        .rotationEffect(.degrees(isPanelOpen ? -180 : 0))
                        .animation(reduceMotion ? nil : Panels.animation, value: isPanelOpen)
                }
                .phoneLabel(color: DesignSystem.Palette.ink)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(Capsule().fill(DesignSystem.Palette.bg200))
                .overlay(Capsule().stroke(DesignSystem.Palette.line, lineWidth: 1))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pillFrame = $0 }
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Month, \(monthTitle)")
            .accessibilityHint("Choose another month.")
            .accessibilityIdentifier("home-month")

            Spacer(minLength: 0)

            if attentionCount > 0 {
                Button { onAttention(attentionFrame) } label: {
                    AttentionPill(count: attentionCount)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { attentionFrame = $0 }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home-attention")
                .accessibilityLabel("\(attentionCount) \(attentionCount == 1 ? "subscription needs" : "subscriptions need") attention")
            }

            HomeSettingsButton(action: onSettings)
        }
        .frame(height: 44)
        .padding(.horizontal, 2)
    }
}
