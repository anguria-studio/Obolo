import Foundation
import OboloCore

/// One reminder to hand to the system.
struct PlannedReminder: Equatable, Sendable {
    /// Its payment's day is in it: each payment has its own.
    let identifier: String
    let title: String
    let body: String
    let subscriptionID: Subscription.ID
    let fire: Date
    /// The same, as the clock on the wall says it.
    let components: DateComponents
}

/// What to schedule, from the library and nothing else.
///
/// The Mac's reminders, for more than the next payment: it schedules again every day, and the
/// phone only when it is opened.
enum ReminderPlan {
    /// iOS keeps 64 for an app.
    static let limit = 60

    /// The soonest reminders of the coming payments, past hours left out.
    static func reminders(for ledger: Ledger, limit: Int = limit) -> [PlannedReminder] {
        let calendar = ledger.calendar, settings = ledger.document.settings, now = ledger.today
        let today = calendar.startOfDay(for: now)
        let summaries = Dictionary(
            ledger.summaries
                .filter { $0.subscription.remindersEnabled && $0.status.isBilling }
                .map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard !summaries.isEmpty, limit > 0 else { return [] }
        let longest = summaries.values.map { $0.reminderLeadDays(default: settings.defaultReminderLeadDays) }.max() ?? 0

        /// A lead comes this much before its payment: what is past the window cannot fire in it.
        func due(before end: Date) -> [PlannedReminder] {
            let last = calendar.date(byAdding: .day, value: max(0, longest), to: end) ?? end
            return ledger.occurrences(from: today, to: last)
                .flatMap { payment -> [PlannedReminder] in
                    guard let summary = summaries[payment.subscriptionID] else { return [] }
                    return reminders(for: payment, of: summary, settings: settings, calendar: calendar)
                }
                .filter { $0.fire > now && $0.fire < end }
                .sorted { ($0.fire, $0.identifier) < ($1.fire, $1.identifier) }
        }

        // As far ahead as it takes: two months of a full library, years of a yearly one.
        for months in [2, 6, 24, 120] {
            guard let end = calendar.date(byAdding: .month, value: months, to: today) else { break }
            let found = due(before: end)
            if found.count >= limit || months == 120 { return Array(found.prefix(limit)) }
        }
        return []
    }

    /// The lead one and the one on the day; with no lead only the latter.
    private static func reminders(
        for payment: RenewalOccurrence, of summary: SubscriptionSummary, settings: OboloCore.Settings, calendar: Calendar
    ) -> [PlannedReminder] {
        let lead = summary.reminderLeadDays(default: settings.defaultReminderLeadDays)
        let body = ReminderWords.body(
            price: payment.amount, currency: payment.currency, isEstimate: summary.isEstimate,
            paymentMethod: summary.subscription.paymentMethod,
            amount: { PhoneMoney.amount($0, currency: $1, estimate: $2) }
        )
        let day = DateFormatting.iso(payment.date, calendar: calendar)
        func planned(_ kind: String, title: String, on date: Date?) -> PlannedReminder? {
            guard let date, let fire = ReminderWords.time(settings.notificationTime, on: date, calendar: calendar) else { return nil }
            return PlannedReminder(
                identifier: "\(ReminderWords.identifierPrefix)\(summary.id.uuidString).\(day).\(kind)",
                title: title, body: body, subscriptionID: summary.id, fire: fire,
                components: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            )
        }
        return [
            lead > 0 ? planned(
                "lead", title: ReminderWords.leadTitle(name: summary.name, payment: payment.date, lead: lead, calendar: calendar),
                on: calendar.date(byAdding: .day, value: -lead, to: payment.date)
            ) : nil,
            planned("today", title: ReminderWords.todayTitle(name: summary.name), on: payment.date),
        ].compactMap { $0 }
    }
}
