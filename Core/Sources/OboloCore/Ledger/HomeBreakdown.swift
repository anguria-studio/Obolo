import Foundation

/// The monthly total cut the way Home draws it: categories biggest first, and inside
/// each one its subscriptions biggest first.
///
/// One order for every Home chart on every device. The Mac's category stack and
/// subscription ring read it, and so do the iPhone's cube, rail and ring: the cube
/// stacks `slices` from the bottom, the rail lists them from the top (smallest category
/// first), and the ring follows the rail.
///
/// Only what counts in the totals and has a converted monthly figure above zero is in
/// here, so the slices add up to the hero and no slab or segment is drawn for nothing.
public struct HomeBreakdown: Sendable, Equatable {

    /// One subscription.
    public struct Item: Identifiable, Sendable, Equatable {
        public let id: Subscription.ID
        public let name: String
        public let category: Category
        /// Monthly equivalent in base currency: a yearly plan spread over 12 months.
        public let monthly: Decimal
        /// Share of the monthly total, 0…1.
        public let share: Double
    }

    /// One category with its subscriptions.
    public struct Slice: Identifiable, Sendable, Equatable {
        public let category: Category
        /// The category's monthly total in base currency.
        public let monthly: Decimal
        /// Share of the monthly total, 0…1.
        public let share: Double
        /// Biggest first; ties by name.
        public let items: [Item]

        public var id: Category.ID { category.id }
    }

    /// Biggest first.
    public let slices: [Slice]
    /// The monthly total the shares are taken of.
    public let total: Decimal

    /// Every subscription, slice by slice (biggest category first).
    public var items: [Item] { slices.flatMap(\.items) }

    /// Every subscription in rail order: the smallest category first (the top slab),
    /// each category's subscriptions biggest first. The iPhone ring goes clockwise from
    /// twelve o'clock in this order too.
    public var railItems: [Item] { slices.reversed().flatMap(\.items) }
}

extension Ledger {

    /// Home's categories and subscriptions in drawing order (see `HomeBreakdown`).
    public var homeBreakdown: HomeBreakdown {
        let ranked = categoryTotals.sorted { $0.monthly > $1.monthly }
        let rank = Dictionary(
            ranked.enumerated().map { ($1.category.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let items = summaries
            .compactMap { summary -> HomeBreakdown.Item? in
                guard summary.countsInTotals, let monthly = summary.monthlyInBase, monthly > 0 else { return nil }
                return HomeBreakdown.Item(
                    id: summary.id,
                    name: summary.name,
                    category: summary.category,
                    monthly: monthly,
                    share: Normalizer.share(monthly, of: monthlyTotal)
                )
            }
            .sorted {
                let left = rank[$0.category.id] ?? .max, right = rank[$1.category.id] ?? .max
                if left != right { return left < right }
                if $0.monthly != $1.monthly { return $0.monthly > $1.monthly }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        let byCategory = Dictionary(grouping: items, by: \.category.id)
        let slices = ranked
            .filter { $0.monthly > 0 }
            .map { total in
                HomeBreakdown.Slice(
                    category: total.category,
                    monthly: total.monthly,
                    share: total.share,
                    items: byCategory[total.category.id] ?? []
                )
            }
        return HomeBreakdown(slices: slices, total: monthlyTotal)
    }

    // MARK: - A month's charges

    /// The single biggest charge over `[from, to)`, in base currency, with the
    /// subscription's name: "Apple Developer · 99,00 €" under a month on the iPhone's
    /// Months chart. Charges without a rate are left out; `nil` when nothing is left.
    public func largestCharge(from: Date, to: Date) -> (name: String, amount: Decimal)? {
        var best: (name: String, amount: Decimal)?
        for occurrence in occurrences(from: from, to: to) {
            guard let amount = occurrence.amountInBase else { continue }
            if let current = best, current.amount >= amount { continue }
            best = (summary(id: occurrence.subscriptionID)?.name ?? "", amount)
        }
        return best
    }

    /// Whether a plan billed yearly or less often charges more than `threshold` (base
    /// currency) over `[from, to)`: the small diamond over a month on the Months chart.
    public func hasLargeRenewal(from: Date, to: Date, over threshold: Decimal) -> Bool {
        occurrences(from: from, to: to).contains { occurrence in
            guard let months = summary(id: occurrence.subscriptionID)?.cycle.months, months >= 12 else { return false }
            return (occurrence.amountInBase ?? 0) > threshold
        }
    }
}
