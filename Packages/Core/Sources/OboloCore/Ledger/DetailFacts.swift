import Foundation

/// The detail's facts, the same on every device.
extension SubscriptionSummary {

    /// Cancelled, but its access runs on: an end that is today or past has stopped.
    public func hasAccessLeft(today: Date, calendar: Calendar) -> Bool {
        !status.isBilling && (subscription.endsOn.map { $0 > BillingDay(today, calendar: calendar) } ?? false)
    }

    /// "Next payment": the next charge, or for a cancelled one the day its access ends.
    public func nextFact(calendar: Calendar) -> Date? {
        if status == .cancelled, let ends = subscription.endsOn { return ends.startOfDay(in: calendar) }
        return nextPayment
    }

    /// The next payment is within a week.
    public func isNextFactSoon(today: Date, calendar: Calendar) -> Bool {
        guard status.isBilling, let date = nextPayment else { return false }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: date)
        ).day ?? 0
        return days <= DateFormatting.relativeWindowDays
    }

    /// "Customer since": the day of the first payment, once it has come.
    public func customerSince(today: Date, calendar: Calendar) -> Date? {
        guard let start = subscription.anchorDate?.startOfDay(in: calendar),
              start < calendar.startOfDay(for: today)
        else { return nil }
        return start
    }
}

extension Subscription.PricePeriod {

    /// How many payments fell in each period: from its start to the next one's.
    public static func paymentCounts(
        _ periods: [Subscription.PricePeriod],
        paid: [Ledger.Payment],
        calendar: Calendar
    ) -> [Int] {
        let starts = periods.map { calendar.startOfDay(for: $0.start) }
        return starts.indices.map { index in
            let end = index + 1 < starts.count ? starts[index + 1] : nil
            return paid.filter { payment in
                // The first period holds everything up to the second, so the counts add
                // up even if a payment predates the first start.
                (index == 0 || payment.date >= starts[index]) && (end.map { payment.date < $0 } ?? true)
            }.count
        }
    }
}
