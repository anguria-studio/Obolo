import OboloCore
import SwiftUI

/// The system's date wheels. A day is stored as a wheel settles.
struct PhoneDateWheels: View {
    @Binding var day: BillingDay
    let calendar: Calendar

    var body: some View {
        DatePicker(
            "Day",
            selection: Binding { day.startOfDay(in: calendar) } set: { day = BillingDay($0, calendar: calendar) },
            displayedComponents: .date
        )
        .datePickerStyle(.wheel)
        .labelsHidden()
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("date-wheels")
    }
}

/// The wheels under a row, with what clears the day and what brings it to today.
struct FormDayWheels: View {
    @Binding var day: BillingDay?
    let isOptional: Bool
    let today: BillingDay
    let calendar: Calendar
    /// Cleared: there is nothing left to show.
    let onCleared: () -> Void

    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            PhoneDateWheels(day: Binding { day ?? today } set: { day = $0 }, calendar: calendar)
            HStack {
                if isOptional {
                    Button("No date") {
                        onCleared()
                        day = nil
                    }
                    .buttonStyle(FormPillStyle())
                    // Verbatim: a localized key would take the label's capitals.
                    .accessibilityLabel(Text(verbatim: "No date"))
                    .accessibilityIdentifier("day-none")
                }
                Spacer(minLength: 0)
                Button("Today") { day = today }
                    .buttonStyle(FormPillStyle())
                    .accessibilityLabel(Text(verbatim: "Today"))
                    .accessibilityIdentifier("day-today")
            }
            .padding(.horizontal, 16)
            // The pills' touch reaches past what is drawn.
            .padding(.top, -6)
            .padding(.bottom, 6)
        }
        // With Reduce Motion the card takes its height at once, and they fade in.
        .opacity(isShown || !reduceMotion ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: 0.2)) { isShown = true } }
    }
}
