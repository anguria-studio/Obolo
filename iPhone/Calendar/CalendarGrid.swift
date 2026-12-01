import OboloCore
import SwiftUI

/// The grid's measures.
enum CalendarGridSpace {
    static let gap: CGFloat = 4
    static let cell: CGFloat = 54
    static let margin: CGFloat = 16
    static let logo: CGFloat = 22
    static let overlap: CGFloat = 4
    static let height: CGFloat = 6 * cell + 5 * gap
}

/// A month's 7 × 6 days. Equatable, so that sliding it only moves it.
struct CalendarGrid: View, Equatable {
    let month: CalendarMonth
    let picked: Date?
    let calendar: Calendar
    let onPick: (Date) -> Void

    nonisolated static func == (lhs: CalendarGrid, rhs: CalendarGrid) -> Bool {
        lhs.month == rhs.month && lhs.picked == rhs.picked
    }

    var body: some View {
        Grid(horizontalSpacing: CalendarGridSpace.gap, verticalSpacing: CalendarGridSpace.gap) {
            ForEach(0..<6, id: \.self) { week in
                GridRow {
                    ForEach(0..<7, id: \.self) { weekday in
                        let day = month.days[week * 7 + weekday]
                        CalendarCell(day: day, isPicked: day.isInMonth && day.date == picked, calendar: calendar) { onPick(day.date) }
                    }
                }
            }
        }
        .frame(height: CalendarGridSpace.height)
    }
}

/// A day: its number, its cycle squares and its logos.
private struct CalendarCell: View {
    let day: CalendarDay
    let isPicked: Bool
    let calendar: Calendar
    let onPick: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }
    private var fill: Color { day.isToday ? PhoneDS.Palette.accentTint : PhoneDS.Palette.bg200 }

    private var border: Color {
        if day.isToday { return PhoneDS.Palette.accent }
        return isPicked ? PhoneDS.Palette.ink : .clear
    }

    private var numberInk: Color {
        if !day.isInMonth { return PhoneDS.Palette.inkDisabled }
        if day.isToday { return PhoneDS.Palette.accent }
        return day.payments.isEmpty ? PhoneDS.Palette.inkMuted : PhoneDS.Palette.ink
    }

    var body: some View {
        if day.isInMonth {
            Button(action: onPick) {
                content
                    .background(shape.fill(fill))
                    .overlay(shape.strokeBorder(border, lineWidth: 1))
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: day.spoken))
            .accessibilityAddTraits(isPicked ? .isSelected : [])
            .accessibilityIdentifier("day-\(DateFormatting.iso(day.date, calendar: calendar))")
        } else {
            content
                .background(CalendarHatching().stroke(PhoneDS.Palette.line, lineWidth: 1).clipShape(shape))
                .accessibilityHidden(true)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                Text(verbatim: "\(calendar.component(.day, from: day.date))")
                    .font(PhoneDS.font(.mono, 13))
                    .monospacedDigit()
                    .foregroundStyle(numberInk)
                    .fixedSize()
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    if day.hasMonthly { square(PhoneDS.category(.violet)) }
                    if day.hasLonger { square(PhoneDS.Palette.cycleYearly) }
                }
            }
            .frame(height: 18)
            .padding(.leading, 7)
            .padding(.trailing, 6)
            if !day.logos.isEmpty { CalendarLogos(day: day, edge: fill) }
            Spacer(minLength: 0)
        }
        .padding(.top, 5)
        .frame(maxWidth: .infinity)
        .frame(height: CalendarGridSpace.cell)
    }

    private func square(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(color).frame(width: 6, height: 6)
    }
}

/// Up to two logos over each other's edge, or one and how many more there are.
private struct CalendarLogos: View {
    let day: CalendarDay
    /// What is behind them: the line around each.
    let edge: Color

    private static let size = CalendarGridSpace.logo
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 6, style: .continuous) }

    var body: some View {
        // Seven points in, or less where two would not fit: a narrow phone's cell.
        GeometryReader { proxy in
            let pair = 2 * Self.size - CalendarGridSpace.overlap
            HStack(spacing: -CalendarGridSpace.overlap) {
                ForEach(day.logos) { subscription in
                    PhoneIcon(subscription: subscription, size: Self.size)
                        .background(shape.fill(edge))
                        .overlay(shape.strokeBorder(edge, lineWidth: 1))
                }
                if day.more > 0 {
                    Text(verbatim: "+\(day.more)")
                        .font(PhoneDS.font(.monoMedium, 9))
                        .foregroundStyle(PhoneDS.Palette.inkMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: Self.size, height: Self.size)
                        .background(shape.fill(PhoneDS.Palette.bg300))
                        .overlay(shape.strokeBorder(edge, lineWidth: 1))
                }
            }
            .padding(.leading, max(0, min(7, (proxy.size.width - pair) / 2)))
        }
        .frame(height: Self.size)
    }
}

/// 1 pt diagonal lines, 8 pt apart: outside the month, and nothing else.
private struct CalendarHatching: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Eight points between lines, measured across them.
        let pitch = 8 * 2.0.squareRoot()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += pitch
        }
        return path
    }
}
