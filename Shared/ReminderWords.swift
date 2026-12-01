import Foundation
import OboloCore

/// What a reminder says and when it is due, the same on every device.
enum ReminderWords {
    /// Every identifier Obolo owns starts with this.
    static let identifierPrefix = "obolo."

    /// Use a weekday for renewals within a week (for example, “Netflix renews Sunday”).
    /// Longer leads use a date to distinguish between successive Sundays.
    static func leadTitle(name: String, payment: Date, lead: Int, calendar: Calendar) -> String {
        if lead < 7 {
            return "\(name) renews \(DateFormatting.weekday(payment, calendar: calendar))"
        }
        return "\(name) renews on \(DateFormatting.absolute(payment, today: payment, calendar: calendar))"
    }

    static func todayTitle(name: String) -> String { "\(name) renews today" }

    /// "€14.99 · Direct debit", or just the amount when there is no method recorded.
    static func body(price: Decimal, currency: String, isEstimate: Bool, paymentMethod: String) -> String {
        let amount = MoneyFormatting.amount(price, currency: currency, estimate: isEstimate)
        let method = paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines)
        return method.isEmpty ? amount : "\(amount) · \(method)"
    }

    /// `time` (hour and minute only) applied to `day`.
    static func time(_ time: DateComponents, on day: Date, calendar: Calendar) -> Date? {
        calendar.date(
            bySettingHour: time.hour ?? 9,
            minute: time.minute ?? 0,
            second: 0,
            of: day
        )
    }
}
