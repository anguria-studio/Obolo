import Foundation

/// A working copy of a subscription with text fields that can hold unfinished input.
public struct SubscriptionDraft: Equatable, Sendable {

    /// One line of the price history editor. The price is text for the same reason
    /// the main price field is: a half-typed "14." has to be allowed to exist.
    public struct PriceChangeRow: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public var date: BillingDay
        public var priceText: String
        public var currency: String

        public init(date: BillingDay, priceText: String, currency: String) {
            self.date = date
            self.priceText = priceText
            self.currency = currency
        }

        public var price: Decimal? { SubscriptionDraft.parsePrice(priceText, currency: currency) }
    }

    public enum PriceSummary: Equatable, Sendable {
        case missingStartingPrice
        case unreadableChange
        case currentPrice(amount: Decimal, currency: String)
    }

    public var name: String
    public var icon: Icon
    public var tint: Tint
    public var categoryID: Category.ID
    /// The price at the **first payment**, as text — the field must let a half-typed
    /// "14." exist.
    ///
    /// Not `Subscription.price`, which is the price *now*. The form reads forward in
    /// time and the store keeps the current price, so the two are the same value
    /// only until a change is recorded; `init` and `subscription()` do the turn.
    public var priceText: String
    public var currency: String
    /// What happened to the price **after** the first payment, oldest first.
    ///
    /// Identified by a `UUID` of their own rather than by their date, because two
    /// rows can hold the same date for as long as it takes to type the second one.
    /// The row with the latest date is the current price.
    public var priceChanges: [PriceChangeRow]
    public var cycle: BillingCycle
    public var hasAnchor: Bool
    public var anchorDate: BillingDay
    public let nextRenewalDate: BillingDay?
    public var status: Status
    /// The two halves of `Subscription.billingStoppedOn`, so that "unknown" stays
    /// expressible: a row can be cancelled without anybody remembering when it last
    /// charged, and the app must not fill that in.
    public var hasBillingStop: Bool
    public var billingStopDate: BillingDay
    public var hasEndDate: Bool
    public var endDate: BillingDay
    public var isEstimate: Bool
    public var reminderLeadDays: Int?
    public var paymentMethod: String
    public var manageURLText: String
    /// Text, like the manage link: the field must let a half-typed "basic-" exist,
    /// and normalising happens once, on the way out.
    public var websiteText: String
    public var notes: String
    /// Preserves the subscription's identity, creation time and stored price dates.
    private let original: Subscription
    private let prefilledPriceStart: BillingDay?
    private let prefilledAnchor: BillingDay?
    /// An observed rate start is independent of both the amount and the first payment.
    public var standalonePriceSince: BillingDay?

    public var showsStandalonePriceDate: Bool {
        guard priceChanges.isEmpty, let standalonePriceSince else { return false }
        return !hasAnchor || standalonePriceSince != anchorDate
    }

    public var startingPrice: Decimal? { Self.parsePrice(priceText, currency: currency) }

    /// Prices to summarize while editing, even when other fields still prevent saving.
    public var priceSummary: PriceSummary {
        let changes = enteredPriceChanges
        if changes.contains(where: { $0.price == nil }) { return .unreadableChange }
        guard let start = startingPrice, start > 0 else { return .missingStartingPrice }
        if let latest = changes.last, let price = latest.price {
            return .currentPrice(amount: price, currency: latest.currency)
        }
        return .currentPrice(amount: start, currency: currency)
    }

    /// The editor gives each new row a date and currency. Its price text determines
    /// whether it was filled in. Stable sorting keeps rows in editor order on the same day.
    private var enteredPriceChanges: [PriceChangeRow] {
        priceChanges
            .filter { !$0.priceText.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.date < $1.date }
    }

    public init(
        _ subscription: Subscription,
        isNew: Bool,
        prefill: SubscriptionFormPrefill? = nil,
        calendar: Calendar = .current,
        now: Date = Date()
    ) {
        name = subscription.name
        icon = subscription.icon
        tint = subscription.tint
        categoryID = subscription.categoryID
        // A brand-new row starts with an empty field rather than a literal 0, so
        // the placeholder does the explaining and the first keystroke does not have
        // to delete anything.
        // The store keeps the current price and the prices before it; the form edits
        // the starting price and the changes after it. Laying the whole timeline out
        // in order and splitting it the other way is the turn, and this and
        // `subscription()` are the only two places the shapes meet.
        //
        // Keep the stored starting day even though the form shows the first payment.
        // Editing the first payment moves the starting price with it.
        let createdDay = BillingDay(subscription.createdAt, calendar: calendar)
        original = subscription
        let prefilledRates = prefill?.priceTimeline.sorted { $0.effectiveFrom < $1.effectiveFrom } ?? []
        prefilledPriceStart = prefilledRates.first?.effectiveFrom
        prefilledAnchor = prefill?.anchorDate
        let timeline: [(date: BillingDay, price: Decimal, currency: String)]
        if prefilledRates.isEmpty {
            timeline = subscription.priceChanges.map { ($0.effectiveFrom, $0.price, $0.currency) } + [(
                subscription.currentPriceStart ?? createdDay,
                subscription.price,
                subscription.currency
            )]
        } else {
            timeline = prefilledRates.map { ($0.effectiveFrom, $0.price, $0.currency) }
        }

        let start = timeline[0]
        priceText = isNew && start.price == 0 ? "" : Self.format(start.price, currency: start.currency)
        currency = start.currency
        priceChanges = timeline.dropFirst().map {
            PriceChangeRow(
                date: $0.date,
                priceText: Self.format($0.price, currency: $0.currency),
                currency: $0.currency
            )
        }
        standalonePriceSince = prefilledRates.isEmpty && subscription.priceChanges.isEmpty
            ? subscription.currentPriceSince : nil
        cycle = subscription.cycle
        // A new row starts with no date rather than with today. Today is almost
        // never the first payment, and a field that already holds a plausible date
        // is a field people accept: the app then believes the subscription started
        // the day it was typed in, and every past occurrence is lost — the payments
        // so far, the past months on the calendar, the price history. Empty asks the
        // question instead of answering it wrongly.
        hasAnchor = isNew ? false : subscription.anchorDate != nil
        anchorDate = subscription.anchorDate ?? createdDay
        nextRenewalDate = prefill?.nextRenewalDate
        status = prefill?.status == .paused ? .cancelled : prefill?.status ?? subscription.status
        let importedStop = prefill?.billingStoppedOn ?? subscription.billingStoppedOn
        hasBillingStop = importedStop != nil
        billingStopDate = importedStop ?? createdDay
        let importedEnd = prefill?.endsOn ?? subscription.endsOn
        hasEndDate = importedEnd != nil
        endDate = importedEnd ?? createdDay
        isEstimate = subscription.isEstimate
        reminderLeadDays = subscription.reminderLeadDays
        paymentMethod = prefill?.paymentMethod ?? subscription.paymentMethod
        manageURLText = subscription.manageURL?.absoluteString ?? ""
        websiteText = subscription.website ?? ""
        notes = subscription.notes
        if let name = prefill?.name { self.name = name }
        if let website = prefill?.website { websiteText = website }
        if let categoryID = prefill?.categoryID { self.categoryID = categoryID }
        if let manageURLText = prefill?.manageURLText { self.manageURLText = manageURLText }
        if prefilledRates.isEmpty, let prefill {
            // A scan with one amount overrides the price in force today. Leave
            // settled rates and any announced changes on their original dates.
            let today = BillingDay(now, calendar: calendar)
            if let index = priceChanges.lastIndex(where: { $0.date <= today }) {
                let code = prefill.currency ?? priceChanges[index].currency
                if let price = prefill.price { priceChanges[index].priceText = Self.format(price, currency: code) }
                priceChanges[index].currency = code
            } else {
                currency = prefill.currency ?? currency
                if let price = prefill.price { priceText = Self.format(price, currency: currency) }
            }
        }
        if let cycle = prefill?.cycle { self.cycle = cycle }
        if let anchorDate = prefill?.anchorDate {
            hasAnchor = true
            self.anchorDate = anchorDate
        }
    }

    /// An end date only means something for a cancellation or a trial.
    private var showsEndDate: Bool {
        status == .cancelled || status == .trial
    }

    /// A billing stop date only means something for a row that has stopped billing.
    /// Distinct from `showsEndDate`: a cancelled plan often stops charging on one day
    /// and keeps access until another.
    private var showsBillingStop: Bool {
        !status.isBilling
    }

    /// The subscription ready to save, or `nil` if the draft is invalid.
    public func subscription() -> Subscription? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        guard let price = startingPrice, price > 0 else { return nil }
        let code = Subscription.normalizedCurrency(currency)
        guard code.count == 3 else { return nil }

        // The form's timeline, oldest first: the starting price at the first
        // payment, then every change. Sorted here rather than on every keystroke, so
        // rows do not jump under the pointer while a date is being typed into one.
        var timeline: [(date: BillingDay, price: Decimal, currency: String)] = []
        for row in enteredPriceChanges {
            guard let value = row.price, value >= 0 else { return nil }
            let rowCurrency = Subscription.normalizedCurrency(row.currency)
            guard rowCurrency.count == 3 else { return nil }
            timeline.append((row.date, value, rowCurrency))
        }
        let anchor = hasAnchor ? anchorDate : nil
        let importedStart = anchor == prefilledAnchor ? prefilledPriceStart : nil
        let currentPriceSince: BillingDay?
        if let first = timeline.first, let latest = timeline.last {
            // A cleared picker still holds its last selection. With no known
            // start, let the baseline share the first change's date.
            let retainedStart = anchor == original.anchorDate || anchor == nil
                ? original.priceChanges.first?.effectiveFrom ?? standalonePriceSince
                : nil
            let start = importedStart ?? retainedStart ?? anchor ?? first.date
            timeline.insert((min(start, first.date), price, code), at: 0)
            if !original.priceChanges.isEmpty, latest.date == original.currentPriceStart, anchor == original.anchorDate {
                currentPriceSince = original.currentPriceSince
            } else {
                currentPriceSince = latest.date
            }
        } else if let importedStart {
            currentPriceSince = importedStart
        } else if let previous = original.priceChanges.first {
            currentPriceSince = previous.effectiveFrom == original.anchorDate ? nil : previous.effectiveFrom
        } else {
            currentPriceSince = standalonePriceSince
        }

        let history = timeline.dropLast().map {
            PriceChange(effectiveFrom: $0.date, price: $0.price, currency: $0.currency)
        }
        return Subscription(
            id: original.id,
            name: trimmedName,
            icon: icon,
            tint: tint,
            categoryID: categoryID,
            price: timeline.last?.price ?? price,
            currency: timeline.last?.currency ?? code,
            priceChanges: history,
            currentPriceSince: currentPriceSince,
            cycle: cycle,
            anchorDate: anchor,
            status: status,
            billingStoppedOn: showsBillingStop && hasBillingStop ? billingStopDate : nil,
            endsOn: showsEndDate && hasEndDate ? endDate : nil,
            isEstimate: isEstimate,
            reminderLeadDays: reminderLeadDays,
            paymentMethod: paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines),
            manageURL: Self.parseURL(manageURLText),
            website: websiteText,
            notes: notes,
            createdAt: original.createdAt
        )
    }

    /// Plain digits and the locale's decimal separator, padded to the currency's
    /// usual precision. Keep any extra digits so opening and saving preserves prices.
    public static func format(_ value: Decimal, currency: String, locale: Locale = .current) -> String {
        let currencyDigits = MoneyFormatting.fractionDigits(of: currency)
        let valueDigits = max(0, -value.exponent)
        // In a currency that uses fewer than three places, one extra zero keeps
        // a stored three-place fraction distinct from a grouped integer.
        let minimum = currencyDigits < 3 && valueDigits == 3 ? 4 : currencyDigits
        return value.formatted(
            .number
                .locale(locale)
                .grouping(.never)
                .precision(.fractionLength(minimum...max(minimum, valueDigits)))
        )
    }

    /// A price field's text tidied once the person leaves it: "108,8" becomes
    /// "108,80". Text that doesn't read as a price is left as typed.
    public static func tidied(_ text: String, currency: String, locale: Locale = .current) -> String {
        guard let value = parsePrice(text, currency: currency, locale: locale) else { return text }
        return format(value, currency: currency, locale: locale)
    }

    public static func parsePrice(_ text: String, currency: String, locale: Locale = .current) -> Decimal? {
        let separators = [".", ",", "-", locale.decimalSeparator, locale.groupingSeparator].compactMap { $0 }
        guard text.allSatisfy({ $0.isWhitespace || $0.isNumber || separators.contains(String($0)) })
        else { return nil }
        return ValueParsing.decimal(text, currency: currency, locale: locale)
    }

    /// Keep the amounts when switching currencies. The old and new codes may
    /// interpret the same three digits as a fraction or as a thousands group.
    public mutating func setCurrency(_ code: String) {
        if let startingPrice { priceText = Self.format(startingPrice, currency: code) }
        currency = code
        for index in priceChanges.indices {
            if let price = priceChanges[index].price {
                priceChanges[index].priceText = Self.format(price, currency: code)
            }
            priceChanges[index].currency = code
        }
    }

    /// Schedule anchors implied by the draft so far: `anchorDate`, followed by every off-cycle
    /// price-change start date after it.
    public func scheduleAnchors(calendar: Calendar) -> [Date] {
        let dates = priceChanges.map(\.date)
        guard let first = hasAnchor ? anchorDate : dates.min() else { return [] }
        return RenewalSchedule.anchors(
            initial: first.startOfDay(in: calendar),
            changes: dates.map { $0.startOfDay(in: calendar) },
            cycle: cycle,
            calendar: calendar
        )
    }

    /// Where a new price change goes: the plan's first payment after the latest date on file,
    /// on the plan's own schedule (following any billing-day reset on an earlier change).
    public func nextPriceChangeDay(calendar: Calendar) -> BillingDay {
        let last = (priceChanges.map(\.date).max() ?? anchorDate).startOfDay(in: calendar)
        let after = calendar.date(byAdding: .day, value: 1, to: last) ?? last
        let date = RenewalSchedule.nextPayment(
            anchors: scheduleAnchors(calendar: calendar), cycle: cycle, today: after, calendar: calendar
        ) ?? RenewalSchedule.nextPayment(
            anchor: anchorDate.startOfDay(in: calendar), cycle: cycle, today: after, calendar: calendar
        )
        return BillingDay(date, calendar: calendar)
    }

    /// A new change on the next payment after the latest date on file, so that it lands on a
    /// payment rather than on today. Its id.
    @discardableResult
    public mutating func addPriceChange(calendar: Calendar) -> UUID {
        let row = PriceChangeRow(date: nextPriceChangeDay(calendar: calendar), priceText: "", currency: currency)
        priceChanges.append(row)
        return row.id
    }

    /// A bare "netflix.com" becomes `https://netflix.com`; anything unparseable
    /// becomes `nil` rather than a broken link.
    private static func parseURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil { return url }
        return URL(string: "https://" + trimmed)
    }
}
