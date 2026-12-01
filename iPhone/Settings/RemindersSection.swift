import OboloCore
import SwiftUI
import UIKit

/// Settings' Reminders: whether, how long before, and at what time.
struct RemindersSection: View {
    let model: PhoneLibrary
    let reminders: PhoneReminders
    let write: SettingsWrite

    /// The switch as tapped, until the write has landed.
    @State private var tapped: Bool?
    /// The wheels' time while they are open.
    @State private var time: DateComponents?
    @State private var leadFrame: CGRect = .zero
    @State private var leads: MenuPanelRequest?
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var settings: OboloCore.Settings { model.document.settings }

    /// Before iOS has been asked it is off, whatever the library says.
    private var isOn: Bool { tapped ?? (settings.notificationsEnabled && reminders.permission != .notAsked) }

    var body: some View {
        SettingsSection(title: "Reminders") {
            Toggle(isOn: Binding { isOn } set: { turn($0) }) {
                Text("Notify me before a payment")
                    .font(PhoneDS.font(.sans, 15))
                    .foregroundStyle(PhoneDS.Palette.ink)
            }
            .tint(PhoneDS.Palette.accent)
            .formRow()
            .accessibilityIdentifier("reminders-switch")
            if isOn {
                if reminders.permission == .refused { refused }
                SettingsLinkRow(
                    label: "Remind me", value: Self.words(settings.defaultReminderLeadDays), isPanel: true, onFrame: { leadFrame = $0 }
                ) {
                    fold()
                    PhonePanels.withoutAnimation { leads = request }
                }
                at
            }
        }
        .menuPanel($leads)
        .task { await reminders.refreshPermission() }
    }

    // MARK: The switch

    private func turn(_ on: Bool) {
        animate {
            tapped = on
            time = nil
        }
        write {
            defer { animate { tapped = nil } }
            try await reminders.turn(on, in: model)
        }
    }

    private var refused: some View {
        HStack(spacing: 12) {
            SettingsLines(title: "Notifications are off for Obolo", detail: "Turn them on in iOS Settings")
                .accessibilityElement(children: .combine)
            Button("Open") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            }
            .buttonStyle(FormPillStyle(height: 30))
            .accessibilityLabel(Text(verbatim: "Open iOS Settings"))
            .accessibilityIdentifier("reminders-open")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 60)
    }

    // MARK: The lead

    private static func words(_ days: Int) -> String {
        let text = OboloCore.Settings.reminderLeadText(days: days)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private var request: MenuPanelRequest {
        let current = max(0, settings.defaultReminderLeadDays)
        // One set elsewhere has its row too.
        let days = Set([0, current] + OboloCore.Settings.reminderLeadChoices).sorted()
        return MenuPanelRequest(
            anchor: leadFrame, title: "Remind me", identifier: "reminders-lead", picks: true,
            rows: days.map { lead in
                MenuPanelRequest.Row(title: Self.words(lead), isCurrent: lead == current) {
                    write { try await model.setDefaultReminderLead(lead) }
                }
            }
        )
    }

    // MARK: The time

    private var at: some View {
        VStack(spacing: 0) {
            SettingsLinkRow(label: "At", value: timeText, isMono: true, isPanel: true, isOpen: time != nil) {
                if time == nil { animate { time = settings.notificationTime } } else { fold() }
            }
            if let time {
                VStack(spacing: 0) {
                    PhoneTimeWheels(time: time, calendar: model.calendar) { picked in
                        self.time = picked
                        write { try await model.setNotificationTime(picked) }
                    }
                    .frame(maxWidth: .infinity)
                    HStack {
                        Spacer(minLength: 0)
                        Button("Done", action: fold)
                            .buttonStyle(FormPillStyle(isPrimary: true))
                            .accessibilityLabel(Text(verbatim: "Done"))
                            .accessibilityIdentifier("reminders-time-done")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, -6)
                    .padding(.bottom, 6)
                }
                .transition(.opacity)
            }
        }
    }

    private var timeText: String { Self.text(time ?? settings.notificationTime, calendar: model.calendar, locale: locale) }

    private static func text(_ time: DateComponents, calendar: Calendar, locale: Locale) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
        style.timeZone = calendar.timeZone
        return PhoneTimeWheels.date(time, calendar: calendar).formatted(style)
    }

    /// "2 days before, at 09:00".
    static func summary(_ settings: OboloCore.Settings, calendar: Calendar, locale: Locale) -> String {
        "\(words(settings.defaultReminderLeadDays)), at \(text(settings.notificationTime, calendar: calendar, locale: locale))"
    }

    private func fold() { animate { time = nil } }

    private func animate(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2), change)
    }
}

/// The system's hour and minute wheels, five minutes apart. A time is stored as a wheel settles.
struct PhoneTimeWheels: UIViewRepresentable {
    let time: DateComponents
    let calendar: Calendar
    let onPick: (DateComponents) -> Void

    /// On a day without a clock change: every time is in it.
    static func date(_ time: DateComponents, calendar: Calendar) -> Date {
        let day = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15)) ?? Date()
        return calendar.date(bySettingHour: time.hour ?? 9, minute: time.minute ?? 0, second: 0, of: day) ?? day
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIDatePicker {
        let picker = UIDatePicker()
        picker.datePickerMode = .time
        picker.preferredDatePickerStyle = .wheels
        picker.calendar = calendar
        picker.timeZone = calendar.timeZone
        // One set to the minute on the Mac is not rounded away.
        picker.minuteInterval = (time.minute ?? 0) % 5 == 0 ? 5 : 1
        picker.date = Self.date(time, calendar: calendar)
        picker.accessibilityIdentifier = "time-wheels"
        picker.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return picker
    }

    func updateUIView(_ picker: UIDatePicker, context: Context) {
        context.coordinator.onPick = { [calendar, onPick] in onPick(calendar.dateComponents([.hour, .minute], from: $0)) }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onPick: (Date) -> Void = { _ in }

        @objc func changed(_ picker: UIDatePicker) { onPick(picker.date) }
    }
}
