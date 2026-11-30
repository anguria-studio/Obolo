import OboloCore
import SwiftUI

/// When access ends, asked before a subscription is marked as cancelled.
struct CancelPanel: View {
    let name: String
    let today: Date
    let calendar: Calendar
    let onKeep: () -> Void
    let onConfirm: (BillingDay) -> Void

    @State private var end: Date

    init(name: String, end: BillingDay, today: Date, calendar: Calendar, onKeep: @escaping () -> Void, onConfirm: @escaping (BillingDay) -> Void) {
        self.name = name
        self.today = today
        self.calendar = calendar
        self.onKeep = onKeep
        self.onConfirm = onConfirm
        _end = State(initialValue: end.startOfDay(in: calendar))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "Mark \(name) as cancelled?")
                .font(PhoneDS.font(.sansMedium, 17))
                .foregroundStyle(PhoneDS.Palette.ink)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            Text("It moves to Inactive and keeps its history.")
                .font(PhoneDS.font(.sans, 14))
                .foregroundStyle(PhoneDS.Palette.inkMuted)
                .padding(.top, 4)
            Text("Access ends")
                .phoneLabel()
                .padding(.top, 16)
            DatePicker("Access ends", selection: $end, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .tint(PhoneDS.Palette.accent)
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
                .accessibilityIdentifier("cancel-date")
            HStack(spacing: 8) {
                Button("Keep", action: onKeep).buttonStyle(PhoneButtonStyle(isPrimary: false))
                Button("Mark cancelled") { onConfirm(BillingDay(end, calendar: calendar)) }
                    .buttonStyle(PhoneButtonStyle(isPrimary: true))
                    .accessibilityIdentifier("cancel-confirm")
            }
            .padding(.top, 8)
        }
        .padding(16)
        .frame(width: 340)
        .phoneCard()
        .contentShape(Rectangle())
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onKeep)
        .accessibilityIdentifier("cancel-panel")
    }
}
