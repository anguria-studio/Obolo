import Foundation
import OboloCore

/// How All is sorted.
enum AllSort: String, CaseIterable {
    case nextPayment, price, category, name

    var title: String { title(cancelled: false) }

    /// In the list of cancelled ones the first sort goes by the day each ends.
    func title(cancelled: Bool) -> String {
        switch self {
        case .nextPayment: cancelled ? "End date" : "Next payment"
        case .price: "Price"
        case .category: "Category"
        case .name: "Name"
        }
    }

    /// The direction's word on the panel.
    func word(reversed: Bool, cancelled: Bool = false) -> String {
        switch self {
        case .nextPayment:
            cancelled ? (reversed ? "earliest" : "latest") : reversed ? "latest" : "soonest"
        case .price: reversed ? "lowest" : "highest"
        case .category: reversed ? "smallest" : "biggest"
        case .name: reversed ? "Z–A" : "A–Z"
        }
    }
}

/// The picked sort and its direction, kept on this phone as one string.
struct AllSorting: Equatable, RawRepresentable {
    var sort = AllSort.nextPayment
    var reversed = false

    init(_ sort: AllSort = .nextPayment, reversed: Bool = false) {
        self.sort = sort
        self.reversed = reversed
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: "-")
        guard let first = parts.first, let sort = AllSort(rawValue: String(first)) else { return nil }
        self.init(sort, reversed: parts.count > 1)
    }

    var rawValue: String { sort.rawValue + (reversed ? "-reversed" : "") }

    /// The current sort again turns it around; another starts in its own direction.
    func picking(_ next: AllSort) -> AllSorting {
        AllSorting(next, reversed: next == sort && !reversed)
    }
}

/// The Mac's `AllFilter`, without Due soon. What is not billing is a list of its own, called
/// Cancelled.
enum PhoneAllFilter: CaseIterable {
    case active, inactive

    func matches(_ row: SubscriptionSummary) -> Bool { row.status.isBilling == (self == .active) }
}

/// What All shows: the rows of one filter, or every row a search finds, in order.
struct AllContents: Equatable {
    /// The two halves of the list by next payment.
    enum Label: String, Equatable { case dueSoon = "Due soon", later = "Later" }

    /// Rows under one header, or all of them under none.
    struct Group: Equatable, Identifiable {
        var category: OboloCore.Category?
        let rows: [SubscriptionSummary]
        var label: Label?
        /// What the payments due soon come to, as they are charged.
        var due: ConvertedSum?
        /// The header's monthly total and its share; `nil` where nothing is billed or nothing
        /// has a rate.
        var total: Decimal?
        var share: Double?

        var id: String { category?.id.uuidString ?? label?.rawValue ?? "" }
    }

    let groups: [Group]
    let activeCount: Int
    let inactiveCount: Int
    /// What the shown rows cost each month, as the Mac's status line counts it.
    let monthly: ConvertedSum

    var isEmpty: Bool { groups.allSatisfy(\.rows.isEmpty) }

    /// `hiding`: rows on their way out (a delete, or a cancel that moves one to the other list),
    /// left out before the write that removes them is done.
    init(ledger: Ledger, filter: PhoneAllFilter, sorting: AllSorting, query: String = "", hiding: Set<Subscription.ID> = []) {
        let all = hiding.isEmpty ? ledger.summaries : ledger.summaries.filter { !hiding.contains($0.id) }
        activeCount = all.count { PhoneAllFilter.active.matches($0) }
        inactiveCount = all.count - activeCount
        let isSearching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let rows = isSearching ? Ledger.matching(query, in: all) : all.filter(filter.matches)
        monthly = ConvertedSum(monthly: rows)
        switch sorting.sort {
        case .nextPayment where filter == .inactive && !isSearching:
            groups = [Group(rows: Self.byEndDate(rows, reversed: sorting.reversed))]
        case .nextPayment:
            let sorted = Ledger.sort(rows, by: .nextPayment, ascending: !sorting.reversed)
            groups = filter == .active && !isSearching ? Self.byDueDate(sorted, reversed: sorting.reversed) : [Group(rows: sorted)]
        case .price:
            groups = [Group(rows: Ledger.sort(rows, by: .monthly, ascending: sorting.reversed))]
        case .name:
            groups = [Group(rows: Ledger.sort(rows, by: .name, ascending: !sorting.reversed))]
        case .category:
            groups = Self.grouped(rows, reversed: sorting.reversed, shown: monthly.total)
        }
    }

    /// The latest end first, or the earliest; no date last either way.
    private static func byEndDate(_ rows: [SubscriptionSummary], reversed: Bool) -> [SubscriptionSummary] {
        let byName = Ledger.sort(rows, by: .name, ascending: true)
        return byName.enumerated().sorted { left, right in
            switch (left.element.subscription.endsOn, right.element.subscription.endsOn) {
            case (let a?, let b?) where a != b: reversed ? a < b : a > b
            case (_?, nil): true
            case (nil, _?): false
            default: left.offset < right.offset
            }
        }.map(\.element)
    }

    /// Due soon and Later; no labels while nothing is due soon.
    private static func byDueDate(_ rows: [SubscriptionSummary], reversed: Bool) -> [Group] {
        let soon = rows.filter(\.isDueSoon), later = rows.filter { !$0.isDueSoon }
        guard !soon.isEmpty else { return [Group(rows: rows)] }
        let first = Group(rows: soon, label: .dueSoon, due: ConvertedSum(soon.map(\.chargeInBase)))
        guard !later.isEmpty else { return [first] }
        let second = Group(rows: later, label: .later)
        return reversed ? [second, first] : [first, second]
    }

    /// By the categories' monthly totals, as on Home; those with none after them, in the
    /// categories' own order. The Mac's rule holds here too: turning a sort around leaves
    /// what has no figure at the end.
    private static func grouped(_ rows: [SubscriptionSummary], reversed: Bool, shown: Decimal?) -> [Group] {
        let byCategory = Dictionary(grouping: rows, by: \.category.id)
        // The categories' own order, whichever way it runs.
        var order: [OboloCore.Category] = []
        for row in Ledger.sort(rows, by: .category, ascending: !reversed) where order.last?.id != row.category.id {
            order.append(row.category)
        }
        let groups = order.map { category -> Group in
            let own = byCategory[category.id] ?? []
            let total = own.contains { $0.status.isBilling } ? ConvertedSum(monthly: own).total : nil
            return Group(
                category: category,
                rows: Ledger.sort(own, by: .monthly, ascending: reversed),
                total: total,
                share: total.flatMap { total in shown.map { Normalizer.share(total, of: $0) } }
            )
        }
        return groups.enumerated().sorted { left, right in
            switch (left.element.total, right.element.total) {
            case (let a?, let b?) where a != b: reversed ? a < b : a > b
            case (_?, nil): true
            case (nil, _?): false
            default: left.offset < right.offset
            }
        }.map(\.element)
    }
}

extension SubscriptionSummary {
    /// Its next payment is within a week: the rule that turns its date yellow.
    var isDueSoon: Bool {
        status.isBilling && nextPayment != nil
            && daysUntil.map { (0...DateFormatting.relativeWindowDays).contains($0) } ?? false
    }
}

/// What a card says about a subscription.
struct AllCardText: Equatable {
    enum DateTone: Equatable { case soon, plain, missing, ended }

    /// "Tomorrow", "3 Dec", "Trial · 5 Dec", "Ends 25 Dec", "Ended 5 Sep", "Cancelled", "–".
    let date: String
    let dateTone: DateTone
    /// The large figure without its mark, and the period after it; `nil` is unknown.
    let amount: String?
    let period: String
    let isEstimate: Bool
    /// Under it: "104,80 € / mo"; `nil` for nothing.
    let note: String?
    /// The figure under it is unknown, for want of a rate.
    let noteIsMissing: Bool
    /// "ChatGPT Plus, AI tools, tomorrow, 121,71 US dollars a month, 104,80 euros a month".
    let spoken: String
}

extension AllCardText {
    init(_ row: SubscriptionSummary, sort: AllSort, ledger: Ledger, locale: Locale = .current) {
        let calendar = ledger.calendar, today = ledger.today
        let base = Subscription.normalizedCurrency(ledger.document.settings.baseCurrency)
        func money(_ value: Decimal, _ currency: String) -> String {
            PhoneMoney.amount(value, currency: currency, locale: locale)
        }

        (date, dateTone) = Self.date(row, calendar: calendar, today: today, locale: locale)
        isEstimate = row.isEstimate

        let charge = money(row.price, row.currency)
        // Already what it costs a month in the base currency: nothing to add.
        let isMonthlyCharge = row.cycle.months == 1 && Subscription.normalizedCurrency(row.currency) == base
        let monthly = row.countsInTotals ? row.monthlyInBase.map { money($0, base) } : nil
        let lacksRate = row.status.isBilling && row.monthlyInBase == nil
        if sort == .price, row.status.isBilling {
            amount = monthly
            period = BillingCycle.monthly.compactSuffix
            note = isMonthlyCharge ? nil : "\(charge) \(row.cycle.shortPerUnitSuffix)"
            noteIsMissing = false
        } else {
            amount = charge
            period = row.cycle.compactSuffix
            note = isMonthlyCharge || lacksRate ? nil : monthly.map { "\($0) \(BillingCycle.monthly.shortPerUnitSuffix)" }
            noteIsMissing = !isMonthlyCharge && lacksRate
        }

        var parts = [row.category.name]
        parts.append(dateTone == .missing ? "no payment date" : date)
        parts.append((row.isEstimate ? "about " : "")
            + "\(HomeText.spokenAmount(row.price, currency: row.currency, locale: locale)) \(Self.spoken(row.cycle))")
        if lacksRate {
            parts.append("no exchange rate")
        } else if !isMonthlyCharge, row.countsInTotals, let value = row.monthlyInBase {
            parts.append("\(HomeText.spokenAmount(value, currency: base, locale: locale)) a month")
        }
        spoken = parts.joined(separator: ", ")
    }

    private static func date(_ row: SubscriptionSummary, calendar: Calendar, today: Date, locale: Locale) -> (String, DateTone) {
        func capitalised(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
        guard row.status.isBilling else {
            guard let ends = row.subscription.endsOn?.startOfDay(in: calendar) else {
                return (Status.cancelled.displayName, .ended)
            }
            // An end that is today has passed: access has stopped.
            guard row.hasAccessLeft(today: today, calendar: calendar) else {
                return ("Ended \(DateFormatting.absolute(ends, today: today, calendar: calendar, locale: locale))", .ended)
            }
            let when = DateFormatting.renewal(ends, today: today, calendar: calendar, locale: locale)
            return ("Ends \(when)", .ended)
        }
        guard let next = row.nextPayment else { return ("–", .missing) }
        let when = capitalised(DateFormatting.renewal(next, today: today, calendar: calendar, locale: locale))
        return (row.status == .trial ? "Trial · \(when)" : when, row.isDueSoon ? .soon : .plain)
    }

    /// "a month", "every 3 months".
    static func spoken(_ cycle: BillingCycle) -> String {
        let (count, unit) = cycle.compactPeriod
        let name = switch unit {
        case .week: "week"
        case .month: "month"
        case .year: "year"
        }
        return count == 1 ? "a \(name)" : "every \(count) \(name)s"
    }
}
