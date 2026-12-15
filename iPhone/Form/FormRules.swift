import Foundation
import OboloCore

/// The form's rules over the draft, as the Mac's form has them, and the few the phone adds.
extension SubscriptionDraft {

    // MARK: Today's price

    /// What the large amount shows and edits.
    enum PriceTarget: Hashable {
        case starting
        case change(UUID)
    }

    /// The price in force on `today`: the last change that has begun and has a price, or
    /// the starting one. With several on one day the last in the list counts, as on save.
    func priceTarget(today: BillingDay) -> PriceTarget {
        var latest: PriceChangeRow?
        for row in priceChanges where row.date <= today && !row.priceText.trimmingCharacters(in: .whitespaces).isEmpty {
            if latest.map({ $0.date <= row.date }) ?? true { latest = row }
        }
        return latest.map { .change($0.id) } ?? .starting
    }

    subscript(priceAt target: PriceTarget) -> String {
        get {
            guard case .change(let id) = target else { return priceText }
            return priceChanges.first { $0.id == id }?.priceText ?? ""
        }
        set {
            guard case .change(let id) = target else { return priceText = newValue }
            if let index = priceChanges.firstIndex(where: { $0.id == id }) { priceChanges[index].priceText = newValue }
        }
    }

    func currency(at target: PriceTarget) -> String {
        guard case .change(let id) = target else { return currency }
        return priceChanges.first { $0.id == id }?.currency ?? currency
    }

    /// Written out with its currency's digits, once its field is left: "108,8" → "108,80".
    mutating func tidyPrice(at target: PriceTarget) {
        self[priceAt: target] = Self.tidied(self[priceAt: target], currency: currency(at: target))
    }

    // MARK: The line under the amount

    struct PriceLine: Equatable {
        enum Tone: Equatable { case plain, missing, problem }
        let text: String
        let tone: Tone
    }

    /// The other period in the base currency, as in the detail, or what is missing.
    func priceLine(target: PriceTarget, base: String, rates: RateTable, calendar: Calendar, locale: Locale = .current) -> PriceLine {
        switch priceSummary {
        case .unreadableChange: return PriceLine(text: "Price change needs a price", tone: .problem)
        case .missingStartingPrice: return PriceLine(text: "Price is required", tone: .missing)
        case .currentPrice: break
        }
        let base = Subscription.normalizedCurrency(base), code = Subscription.normalizedCurrency(currency(at: target))
        guard let price = Self.parsePrice(self[priceAt: target], currency: code, locale: locale) else {
            return PriceLine(text: "Price is required", tone: .missing)
        }
        func money(_ value: Decimal) -> String { PhoneMoney.amount(value, currency: base, locale: locale) }
        var parts: [String] = []
        if code != base, let converted = Normalizer.convert(price, from: code, using: rates) {
            parts.append("\(money(Normalizer.rounded(converted))) \(cycle.shortPerUnitSuffix)")
        }
        if cycle == .monthly {
            if let yearly = Normalizer.yearlyInBase(price: price, currency: code, cycle: cycle, rates: rates) { parts.append("\(money(yearly)) / yr") }
        } else if let monthly = Normalizer.monthlyInBase(price: price, currency: code, cycle: cycle, rates: rates) {
            parts.append("\(money(monthly)) / mo")
        }
        guard !parts.isEmpty else { return PriceLine(text: "No \(code) exchange rate", tone: .problem) }
        var text = parts.joined(separator: " · ")
        if status == .trial, hasEndDate {
            text = "Free until \(DateFormatting.dayAndMonth(endDate.startOfDay(in: calendar), calendar: calendar, locale: locale)), then \(text)"
        }
        return PriceLine(text: text, tone: .plain)
    }

    /// The symbol as the locale writes it: "€".
    static func symbol(of currency: String, locale: Locale = .current) -> String {
        PhoneMoney.symbol(of: currency, locale: locale)
    }

    // MARK: What is missing

    /// There is no day to be due on: a trial with an end has that one.
    var lacksDate: Bool { !hasAnchor && status.isBilling && !(status == .trial && hasEndDate) }

    // MARK: Status and options

    mutating func select(_ status: Status, today: Date, calendar: Calendar) {
        if !self.status.isBilling {
            // Back from cancelled: billing again, with no stop and no end.
            hasBillingStop = false
            hasEndDate = false
        }
        self.status = status
        if status == .trial, !hasEndDate {
            hasEndDate = true
            endDate = BillingDay(calendar.date(byAdding: .day, value: 7, to: today) ?? today, calendar: calendar)
        }
    }

    /// Something in More options differs from its default, so it opens by itself.
    func opensMoreOptions(defaultReminder: Int) -> Bool {
        status != .active
            || !(reminderLeadDays == nil || reminderLeadDays == defaultReminder)
            || !manageURLText.trimmingCharacters(in: .whitespaces).isEmpty
            || !notes.trimmingCharacters(in: .whitespaces).isEmpty
            || isEstimate
    }

    /// "Ends 3 Dec", or "Cancelled" when no end is known.
    func endsText(calendar: Calendar, locale: Locale = .current) -> String {
        guard hasEndDate else { return Status.cancelled.displayName }
        return "Ends " + DateFormatting.dayAndMonth(endDate.startOfDay(in: calendar), calendar: calendar, locale: locale)
    }
}

/// How often it repeats: the four common cycles, and Other for any number of months or
/// years, folded onto the cycles the model already names.
struct FormCycle: Equatable {
    enum Choice: String, CaseIterable {
        case weekly = "Weekly", everyFourWeeks = "Every 4 weeks", monthly = "Monthly", quarterly = "Quarterly", yearly = "Yearly", other = "Other"
    }

    enum Unit: String, CaseIterable { case months = "Months", years = "Years" }

    private(set) var choice: Choice
    /// What it opened on, which it gives back as it was while it still says the same.
    private let start: BillingCycle
    /// The number as typed, for Other.
    var countText = "2"
    var unit = Unit.years

    init(_ cycle: BillingCycle) {
        start = cycle
        switch cycle {
        case .weekly: choice = .weekly
        case .everyFourWeeks: choice = .everyFourWeeks
        case .monthly: choice = .monthly
        case .quarterly: choice = .quarterly
        case .yearly: choice = .yearly
        case .everyTwoYears: choice = .other
        case .custom(let months):
            choice = .other
            unit = months % 12 == 0 ? .years : .months
            countText = String(unit == .years ? months / 12 : months)
        }
    }

    mutating func pick(_ choice: Choice) { self.choice = choice }

    /// `nil` while the number is not one, or is too long to keep a date.
    var cycle: BillingCycle? {
        switch choice {
        case .weekly: return .weekly
        case .everyFourWeeks: return .everyFourWeeks
        case .monthly: return .monthly
        case .quarterly: return .quarterly
        case .yearly: return .yearly
        case .other: break
        }
        let digits = countText.trimmingCharacters(in: .whitespaces)
        let values = digits.compactMap(\.wholeNumberValue)
        guard values.count == digits.count, let count = Int(values.map(String.init).joined()), count > 0 else { return nil }
        let (months, overflow) = count.multipliedReportingOverflow(by: unit == .years ? 12 : 1)
        guard !overflow else { return nil }
        if months == start.months { return start }
        guard months <= Self.longest else { return nil }
        return switch months {
        case 1: .monthly
        case 3: .quarterly
        case 12: .yearly
        case 24: .everyTwoYears
        default: .custom(months: months)
        }
    }

    /// A hundred years, well short of where the calendar stops adding months.
    static let longest = 1200
}

/// A date of the form, whose wheels open under its row. One is open at a time.
enum FormDay: Hashable {
    case firstPayment, priceSince, trialEnds
    case change(UUID)
}

extension SubscriptionDraft {
    /// The day, or `nil` where it is empty.
    subscript(day day: FormDay) -> BillingDay? {
        get {
            switch day {
            case .firstPayment: hasAnchor ? anchorDate : nil
            case .priceSince: standalonePriceSince
            case .trialEnds: hasEndDate ? endDate : nil
            case .change(let id): priceChanges.first { $0.id == id }?.date
            }
        }
        set {
            switch day {
            case .firstPayment:
                hasAnchor = newValue != nil
                if let newValue { anchorDate = newValue }
            case .priceSince:
                standalonePriceSince = newValue
            case .trialEnds:
                hasEndDate = newValue != nil
                if let newValue { endDate = newValue }
            case .change(let id):
                // A price always begins on a day.
                if let newValue, let index = priceChanges.firstIndex(where: { $0.id == id }) { priceChanges[index].date = newValue }
            }
        }
    }
}

extension FormDay {
    /// Whether the draft may go without it.
    var isOptional: Bool {
        switch self {
        case .firstPayment, .priceSince, .trialEnds: true
        case .change: false
        }
    }
}

/// The rate of the price's currency, asked for only while it has none.
struct FormRate: Equatable {
    /// A live ECB reference rate fetched while the form is open, held in memory until Save.
    struct Fetched: Equatable, Sendable {
        let value: Decimal
        let asOf: Date
    }

    /// What was typed, for each currency the form has been in.
    private var typed: [String: [String: String]] = [:]
    /// Automatic reference rates fetched on demand for foreign currencies not yet in the library.
    private var fetched: [String: [String: Fetched]] = [:]

    subscript(currency: String, base: String) -> String {
        get { typed[base]?[Subscription.normalizedCurrency(currency)] ?? "" }
        set { typed[base, default: [:]][Subscription.normalizedCurrency(currency)] = newValue }
    }

    var isEmpty: Bool {
        typed.values.allSatisfy { entries in
            entries.values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
    }

    func value(_ currency: String, base: String) -> Decimal? { Self.parse(self[currency, base]) }

    func fetched(_ currency: String, base: String) -> Fetched? {
        fetched[base]?[Subscription.normalizedCurrency(currency)]
    }

    mutating func recordFetched(_ value: Decimal, asOf: Date, for currency: String, base: String) {
        guard value > 0 else { return }
        fetched[base, default: [:]][Subscription.normalizedCurrency(currency)] = Fetched(value: value, asOf: asOf)
    }

    /// True when a live reference rate was fetched and the user has not typed an override.
    func hasAutomaticRate(_ currency: String, base: String) -> Bool {
        value(currency, base: base) == nil && fetched(currency, base: base) != nil
    }

    /// A typed rate, by either decimal mark; `nil` for what is not one.
    static func parse(_ text: String) -> Decimal? {
        let text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), text.filter({ $0 == "." }).count <= 1,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), value > 0
        else { return nil }
        return value
    }

    /// The rates with the typed (or auto-fetched) one among them, for the line under the amount.
    func applied(to rates: RateTable, currency: String) -> RateTable {
        if let value = value(currency, base: rates.base) {
            var result = rates
            result.setProvisionalRate(value, for: currency, updatedAt: .distantPast)
            return result
        }
        if let auto = fetched(currency, base: rates.base) {
            var result = rates
            result.applyAutomatic(
                [Subscription.normalizedCurrency(currency): auto.value],
                asOf: auto.asOf,
                checkedAt: rates.lastCheckedAt ?? auto.asOf
            )
            return result
        }
        return rates
    }
}
