import Foundation

extension StoreDocument {
    /// The currencies the answer is almost always among: the base, those with a rate or
    /// quoted by one, those in use now or in a price's history, then EUR, USD, GBP and CHF.
    /// Each once.
    public var familiarCurrencies: [String] {
        let inUse = subscriptions.flatMap { [$0.currency] + $0.priceChanges.map(\.currency) }
        let candidates = [settings.baseCurrency]
            + rates.currencies
            + rates.rates.values.compactMap(\.quotedIn).sorted()
            + inUse
            + ["EUR", "USD", "GBP", "CHF"]
        return Self.distinctCodes(candidates)
    }

    /// The familiar currencies first, then every other ISO 4217 one, alphabetically:
    /// Obolo 1.0 offered them all for the base, so an old rate may be in any of them.
    public var currencyChoices: [String] {
        Self.distinctCodes(familiarCurrencies + Self.isoCurrencies)
    }

    private static let isoCurrencies = Locale.Currency.isoCurrencies.map { $0.identifier.uppercased() }.sorted()

    private static func distinctCodes(_ codes: [String]) -> [String] {
        var seen = Set<String>()
        return codes.map(Subscription.normalizedCurrency).filter { $0.count == 3 && seen.insert($0).inserted }
    }
}
