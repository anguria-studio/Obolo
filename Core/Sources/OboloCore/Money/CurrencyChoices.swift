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

    /// The familiar currencies first, then every other one the system knows, alphabetically.
    public var currencyChoices: [String] {
        let familiar = familiarCurrencies
        return Self.distinctCodes(familiar + Locale.commonISOCurrencyCodes.map(Subscription.normalizedCurrency).sorted())
    }

    private static func distinctCodes(_ codes: [String]) -> [String] {
        var seen = Set<String>()
        return codes.map(Subscription.normalizedCurrency).filter { $0.count == 3 && seen.insert($0).inserted }
    }
}
