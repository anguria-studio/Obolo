import OboloCore
import SwiftUI
import OboloImport

/// The date pill of a row in the form's price card: the form's `DatePill`, whose picker
/// can also offer "Remove this price" under the days (every row but the oldest). Every pill
/// is as wide as the longest date of the locale, with the date left-aligned after the
/// calendar, so what follows the pill in a row lines up from row to row.
struct PriceDatePill: View {
    @Binding var date: BillingDay
    @Binding var isSet: Bool
    var allowsClear = false
    let today: Date
    let calendar: Calendar
    var opensOnAppear = false
    /// Removes the row's price; nil where the row cannot be removed.
    var onRemove: (() -> Void)?
    @State private var isOpen = false

    private var localDate: Binding<Date> {
        Binding(
            get: { date.startOfDay(in: calendar) },
            set: { date = BillingDay($0, calendar: calendar) }
        )
    }

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "calendar").font(.system(size: 11))
                // Sized by the widest date, drawn over it from the left.
                Text(PriceCardPresentation.widestPillDate(today: today, calendar: calendar))
                    .hidden()
                    .overlay(alignment: .leading) {
                        Text(isSet ? PriceCardPresentation.pillDate(localDate.wrappedValue, calendar: calendar)
                             : PriceCardPresentation.pickDate)
                            .fixedSize()
                    }
                    .font(DSFonts.font(DSFonts.monoRegular, size: 13))
            }
            .foregroundStyle(isSet ? DS.Palette.ink : DS.Palette.inkMuted)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .overlay(Capsule().strokeBorder(isOpen ? DS.Palette.ink : DS.Palette.lineStrong, lineWidth: DS.hairline))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .dsFocusRing(Capsule())
        .fixedSize()
        .accessibilityLabel(isSet ? localDate.wrappedValue.formatted(
            Date.FormatStyle(date: .long, time: .omitted, calendar: calendar, timeZone: calendar.timeZone)
        ) : PriceCardPresentation.pickDate)
        .onAppear {
            if opensOnAppear {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    isOpen = true
                }
            }
        }
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                DayPicker(
                    date: localDate,
                    isSet: $isSet,
                    allowsClear: allowsClear,
                    today: today,
                    calendar: calendar,
                    onDone: { isOpen = false }
                )
                if let onRemove {
                    Rectangle().fill(DS.Palette.line).frame(height: DS.hairline)
                    Button {
                        isOpen = false
                        onRemove()
                    } label: {
                        Text(PriceCardPresentation.removeTitle)
                            .font(DSFonts.font(DSFonts.monoRegular, size: 13))
                            .foregroundStyle(DS.Palette.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .frame(height: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .dsFocusRing(Rectangle())
                    .frame(width: 272)
                    .background(DS.Palette.bg200)
                }
            }
        }
    }
}
