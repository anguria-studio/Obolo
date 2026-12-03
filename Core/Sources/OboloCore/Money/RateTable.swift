import Foundation

/// One exchange rate, with the date it was last written and where it came from.
///
/// Rates entered in Settings are pinned. A rate entered while adding a subscription
/// supplies a provisional conversion until a reference rate becomes available.
public struct Rate: Codable, Hashable, Sendable {

    /// Who wrote this rate.
    public enum Source: String, Codable, Hashable, Sendable {
        /// Typed into the Categories & currencies pane.
        case manual
        /// Downloaded from the ECB's daily reference rates.
        case automatic
        /// Entered in the subscription form for a currency without a rate.
        case provisional
    }

    /// Multiply an amount in this currency by `value` to get the base currency, or
    /// `quotedIn` when there is one.
    public var value: Decimal
    public var updatedAt: Date
    public var source: Source
    /// The currency a typed rate is in when it isn't the table's base: it was typed against
    /// an earlier base, or on a device with another one. Kept as typed, and converted when
    /// it is read, through the table's rate for this currency (`RateTable.rate(for:)`).
    public var quotedIn: String?

    public init(value: Decimal, updatedAt: Date, source: Source = .manual, quotedIn: String? = nil) {
        self.value = value
        self.updatedAt = updatedAt
        self.source = source
        self.quotedIn = quotedIn.map(Subscription.normalizedCurrency)
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case value, updatedAt, source, quotedIn, provisional
    }

    /// A document written before rates could refresh themselves has no `source`, and
    /// every rate in it was typed by hand — which is exactly what `.manual` means, and
    /// exactly what must survive the first automatic refresh.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decode(Decimal.self, forKey: .value)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        let storedSource = try container.decodeIfPresent(Source.self, forKey: .source) ?? .manual
        let provisional = try container.decodeIfPresent(Bool.self, forKey: .provisional) ?? false
        source = storedSource == .automatic && provisional ? .provisional : storedSource
        quotedIn = try container.decodeIfPresent(String.self, forKey: .quotedIn).map(Subscription.normalizedCurrency)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        try container.encode(updatedAt, forKey: .updatedAt)
        // Older versions also treat a provisional rate as replaceable.
        try container.encode(source == .provisional ? Source.automatic : source, forKey: .source)
        if source == .provisional { try container.encode(true, forKey: .provisional) }
        try container.encodeIfPresent(quotedIn, forKey: .quotedIn)
    }
}

/// Currency → rate to base.
///
/// A currency that is missing here is *not* treated as 1:1. The subscription drops out
/// of the totals and the UI shows a footnote — a wrong total is worse than an
/// incomplete one that says so.
public struct RateTable: Codable, Hashable, Sendable {
    public var base: String
    public var rates: [String: Rate]

    /// When the last automatic refresh landed — the ECB publication day it carried, not
    /// the moment of the download. `nil` until one has succeeded. Read by the Settings
    /// status line and by the YEARLY tile's caption, and used to decide whether today's
    /// refresh has already happened.
    public var automaticAsOf: Date?

    /// When the app last asked and got an answer — the moment of the download, not the
    /// day it carried. `nil` until one has succeeded, and unchanged by a failure.
    ///
    /// The ECB publishes on working days only, so from Friday evening to Monday morning
    /// the newest quote there is stays Friday's. Without this, a status line built on
    /// `automaticAsOf` alone says "updated 21 Aug" all weekend and reads as "the app has
    /// stopped looking", when in fact it looked this morning and Friday's fixing *is*
    /// the latest. The two dates answer two different questions and both are shown.
    public var lastCheckedAt: Date?

    public init(
        base: String,
        rates: [String: Rate] = [:],
        automaticAsOf: Date? = nil,
        lastCheckedAt: Date? = nil
    ) {
        self.base = Subscription.normalizedCurrency(base)
        self.rates = Dictionary(
            rates.map { (Subscription.normalizedCurrency($0.key), $0.value) },
            uniquingKeysWith: { _, last in last }
        )
        self.automaticAsOf = automaticAsOf
        self.lastCheckedAt = lastCheckedAt
    }

    /// `1` for the base currency, the stored rate for anything else, `nil` when there
    /// is none.
    ///
    /// A typed rate quoted in another currency is converted through that currency's own
    /// rate, and is `nil` while there is none: a rate read in the wrong currency would be
    /// a wrong total.
    public func rate(for currency: String) -> Decimal? {
        rate(for: Subscription.normalizedCurrency(currency), visited: [])
    }

    /// Through as many quotes as it takes, each currency once: CHF in EUR, EUR in USD, USD
    /// in the base.
    private func rate(for code: String, visited: Set<String>) -> Decimal? {
        if code == base { return 1 }
        guard let stored = rates[code] else { return nil }
        guard let quote = stored.quotedIn, quote != base else { return stored.value }
        guard !visited.contains(quote), quote != code,
              let through = rate(for: quote, visited: visited.union([code])) else { return nil }
        return stored.value * through
    }

    /// The currency a typed rate waits for, while nothing converts it: the last one along
    /// its quotes that the table has no rate for.
    public func waitingQuote(for currency: String) -> String? {
        var code = Subscription.normalizedCurrency(currency)
        guard rates[code]?.quotedIn != nil, rate(for: code) == nil else { return nil }
        var seen: Set<String> = [code]
        while let quote = rates[code]?.quotedIn, quote != base {
            guard rates[quote] != nil, seen.insert(quote).inserted else { return quote }
            code = quote
        }
        return nil
    }

    public func hasRate(for currency: String) -> Bool {
        rate(for: currency) != nil
    }

    public func source(for currency: String) -> Rate.Source? {
        rates[Subscription.normalizedCurrency(currency)]?.source
    }

    /// Every currency the table can convert, base first then the rest alphabetically.
    public var currencies: [String] {
        [base] + rates.keys.filter { $0 != base }.sorted()
    }

    /// Pins a rate entered in Settings.
    public mutating func setRate(_ value: Decimal, for currency: String, updatedAt: Date) {
        let code = Subscription.normalizedCurrency(currency)
        guard code != base else { return }
        rates[code] = Rate(value: value, updatedAt: updatedAt, source: .manual)
    }

    public func canSetProvisionalRate(for currency: String) -> Bool {
        let code = Subscription.normalizedCurrency(currency)
        return code != base && rates[code] == nil
    }

    /// Fills a gap without replacing an existing rate, including a pinned rate still
    /// waiting for its quote currency.
    public mutating func setProvisionalRate(_ value: Decimal, for currency: String, updatedAt: Date) {
        let code = Subscription.normalizedCurrency(currency)
        guard value > 0, canSetProvisionalRate(for: code) else { return }
        rates[code] = Rate(value: value, updatedAt: updatedAt, source: .provisional)
    }

    /// Writes a typed rate quoted in `quotedIn`, as it came from another device.
    public mutating func setRate(_ value: Decimal, for currency: String, quotedIn: String, updatedAt: Date) {
        let code = Subscription.normalizedCurrency(currency), quote = Subscription.normalizedCurrency(quotedIn)
        guard code != base, code != quote else { return }
        rates[code] = Rate(value: value, updatedAt: updatedAt, source: .manual, quotedIn: quote == base ? nil : quote)
    }

    public mutating func removeRate(for currency: String) {
        rates.removeValue(forKey: Subscription.normalizedCurrency(currency))
    }

    /// A new base clears reference and provisional rates. Pinned rates keep their
    /// quotes and count through the new table's rate for the currency they were entered in.
    ///
    /// The typed rates that lead from the new base towards the old one turn round, each
    /// against the currency it was typed in: with 1 CHF = 0.90 EUR and 1 EUR = 1.25 USD
    /// typed, CHF as the base has 1 EUR = 1/0.90 CHF and 1 USD = 0.80 EUR. Every typed rate
    /// is still there, one way round or the other, so going back gives them all again.
    public func rebased(to newBase: String) -> RateTable {
        let code = Subscription.normalizedCurrency(newBase)
        guard code != base else { return self }
        var typed: [String: Rate] = [:]
        for (currency, rate) in rates where rate.source == .manual {
            let quote = rate.quotedIn ?? base
            guard quote != currency else { continue }
            typed[currency] = Rate(value: rate.value, updatedAt: rate.updatedAt, source: .manual, quotedIn: quote)
        }
        Self.turnRound(typed.removeValue(forKey: code), from: code, base: code, in: &typed)
        return RateTable(base: code, rates: typed.mapValues { rate in
            var rate = rate
            if rate.quotedIn == code { rate.quotedIn = nil }
            return rate
        })
    }

    /// A typed rate kept the other way round: `rate` for `currency` is now `turned` for
    /// `turnedTo`.
    public struct TurnedRate: Hashable, Sendable {
        public var currency: String
        public var rate: Rate
        public var turnedTo: String
        public var turned: Rate
    }

    /// Puts a typed rate in for `currency`, in `typed`, where every quote is written out,
    /// the base's too. The typed rate it replaces turns round, as `rebased(to:)` does: with
    /// 1 EUR = 0.85 GBP there, 1 EUR = 1.25 USD in a USD table keeps it as 1 GBP = 1/0.85
    /// EUR. Returns what turned round, and the typed rate that had nowhere to go, if one
    /// did: its quote's place was the base's, or already taken along the way.
    @discardableResult
    static func insertTyped(
        _ rate: Rate, for currency: String, base: String, into typed: inout [String: Rate]
    ) -> (turned: [TurnedRate], dropped: (currency: String, rate: Rate)?) {
        let code = Subscription.normalizedCurrency(currency)
        return turnRound(typed.updateValue(rate, forKey: code), from: code, base: Subscription.normalizedCurrency(base), in: &typed)
    }

    /// `displaced`, the rate `link` had, turned round onto the currency it was quoted in,
    /// whose own rate turns round in turn, and so on along the quotes until one is quoted in
    /// the base or nothing is there. Not rounded: a small rate rounded to a few places can
    /// become zero.
    @discardableResult
    private static func turnRound(
        _ displaced: Rate?, from link: String, base: String, in typed: inout [String: Rate]
    ) -> (turned: [TurnedRate], dropped: (currency: String, rate: Rate)?) {
        var link = link
        var next = displaced
        var seen: Set<String> = [link]
        var turned: [TurnedRate] = []
        while let rate = next, let quote = rate.quotedIn, quote != base, rate.value > 0, seen.insert(quote).inserted {
            let round = Rate(value: 1 / rate.value, updatedAt: rate.updatedAt, source: .manual, quotedIn: link)
            next = typed.updateValue(round, forKey: quote)
            turned.append(TurnedRate(currency: link, rate: rate, turnedTo: quote, turned: round))
            link = quote
        }
        return (turned, next.map { (link, $0) })
    }

    /// Whether, after a change to `newBase`, typed rates count only once a rate for the
    /// currency they are quoted in arrives.
    public func typedRatesWait(rebasingTo newBase: String) -> Bool {
        let rebased = rebased(to: newBase)
        return rebased.rates.keys.contains { rebased.waitingQuote(for: $0) != nil }
    }

    // MARK: - Automatic rates

    /// Folds a downloaded set of rates in, leaving pinned rates alone.
    ///
    /// `asOf` stamps both the rates written and `automaticAsOf`, so "updated 21 Aug"
    /// means the day the ECB published the number rather than the day the app happened
    /// to ask for it. A code that is already manual is skipped entirely — not even its
    /// timestamp moves.
    ///
    /// `checkedAt` is the other half: the moment the answer came back. Every successful
    /// refresh moves it, even one that changes no rate at all — a weekend refresh that
    /// gets Friday's fixing again is still proof the app is looking. Callers that have
    /// no clock to hand may leave it out, and the publication day stands in.
    public mutating func applyAutomatic(
        _ downloaded: [String: Decimal],
        asOf: Date,
        checkedAt: Date? = nil
    ) {
        for (code, value) in downloaded {
            let normalized = Subscription.normalizedCurrency(code)
            guard normalized != base, value > 0 else { continue }
            if rates[normalized]?.source == .manual { continue }
            rates[normalized] = Rate(value: value, updatedAt: asOf, source: .automatic)
        }
        automaticAsOf = asOf
        lastCheckedAt = checkedAt ?? asOf
    }

    /// Every currency a refresh should ask about: everything any subscription is priced
    /// in, and every currency a typed rate is quoted in, minus the base.
    ///
    /// Deliberately *not* filtered to the ones missing a rate — an automatic rate that
    /// already exists is a day older every morning, and refreshing all of them is the
    /// same single request.
    public func currenciesNeedingRates(in document: StoreDocument) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for subscription in document.subscriptions {
            let code = Subscription.normalizedCurrency(subscription.currency)
            guard code != base, code.count == 3, seen.insert(code).inserted else { continue }
            result.append(code)
        }
        for quote in rates.values.compactMap(\.quotedIn) where quote != base && seen.insert(quote).inserted {
            result.append(quote)
        }
        return result.sorted()
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case base, rates, automaticAsOf, lastCheckedAt
    }

    /// A document written before the app recorded its checks has no `lastCheckedAt`, and
    /// there is nothing to infer one from: the status line simply names the quote day
    /// until the next refresh lands.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        base = Subscription.normalizedCurrency(try container.decode(String.self, forKey: .base))
        rates = try container.decodeIfPresent([String: Rate].self, forKey: .rates) ?? [:]
        automaticAsOf = try container.decodeIfPresent(Date.self, forKey: .automaticAsOf)
        lastCheckedAt = try container.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
    }
}
