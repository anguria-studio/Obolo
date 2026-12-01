import Foundation

/// The months the Mac's Months chart plots, and the mark over those that charged well above
/// their average. The iPhone marks by the same average, whichever year it shows, so that the
/// same months carry the mark in both apps.
public struct PlottedMonths: Sendable {
    public static let monthsBack = 24
    public static let monthsAhead = 18

    public let timeline: SpendTimeline
    /// The average over the months that have a record.
    public let average: Decimal

    init(_ timeline: SpendTimeline) {
        self.timeline = timeline
        let plotted = timeline.buckets.filter { !$0.isBeforeRecord }
        average = plotted.isEmpty ? 0 : plotted.reduce(Decimal.zero) { $0 + $1.charged } / Decimal(plotted.count)
    }

    /// Over 1.5 × the average. A month before the record, or with no average to compare, never is.
    public func isPeak(_ bucket: SpendTimeline.Bucket) -> Bool {
        !bucket.isBeforeRecord && Self.isPeak(bucket.charged, average: average)
    }

    public static func isPeak(_ charged: Decimal, average: Decimal) -> Bool {
        average > 0 && charged > average * Decimal(1.5)
    }
}

extension Ledger {
    public var plottedMonths: PlottedMonths {
        PlottedMonths(timeline(
            from: MonthRange.start(of: today, offsetByMonths: -PlottedMonths.monthsBack, calendar: calendar),
            to: MonthRange.start(of: today, offsetByMonths: PlottedMonths.monthsAhead + 1, calendar: calendar),
            interval: .month
        ))
    }
}
