import Foundation
import OboloCore

/// Amounts as the phone's designs write them: the number, then its symbol, "14,99 €",
/// whatever the locale. The locale still decides the digits, the grouping, the decimal
/// separator and the symbol itself; only their order is the design's. The Mac keeps
/// `MoneyFormatting`, which puts the symbol where the locale does.
enum Money {
    /// Between the number and its symbol: a space that never breaks a line.
    static let gap = "\u{00A0}"

    /// "14,99 €", "~14,99 €", "−3,20 €", "12,00 CHF", "1.500 ¥".
    static func amount(
        _ value: Decimal, currency: String, estimate: Bool = false, locale: Locale = .current, wholeUnits: Bool = false,
        useCode: Bool = false
    ) -> String {
        // Rounded, grouped and given its digits exactly as the locale's own currency style does.
        let rendered = MoneyFormatting.amount(abs(value), currency: currency, locale: locale, wholeUnits: wholeUnits)
        let parts = parts(of: rendered, currency: currency)
        // The sign of what was rounded: no "−0,00 €".
        let isNegative = value < 0 && parts.number.contains { $0.isNumber && $0 != "0" }
        let unit = useCode ? Subscription.normalizedCurrency(currency) : parts.symbol
        let text = (isNegative ? "−" : "") + parts.number + gap + unit
        return estimate ? MoneyFormatting.estimatePrefix + text : text
    }

    /// Without a fraction: "159 €".
    static func compact(_ value: Decimal, currency: String, locale: Locale = .current) -> String {
        amount(value, currency: currency, locale: locale, wholeUnits: true)
    }

    /// The symbol on its own: "€", "$", or a code where the locale has none.
    static func symbol(of currency: String, locale: Locale = .current) -> String {
        parts(of: MoneyFormatting.amount(0, currency: currency, locale: locale), currency: currency).symbol
    }

    /// The number, from its first digit to its last, and the symbol, whatever is left of the
    /// rest once spaces, signs and direction marks are gone.
    private static func parts(of rendered: String, currency: String) -> (number: String, symbol: String) {
        let characters = Array(rendered)
        guard let first = characters.firstIndex(where: \.isNumber), let last = characters.lastIndex(where: \.isNumber) else {
            return (rendered, Subscription.normalizedCurrency(currency))
        }
        let ignored: Set<Character> = ["-", "−", "(", ")", "+", "\u{200E}", "\u{200F}", "\u{061C}"]
        let symbol = String(characters[..<first] + characters[(last + 1)...])
            .filter { !$0.isWhitespace && !ignored.contains($0) }
        return (String(characters[first...last]), symbol.isEmpty ? Subscription.normalizedCurrency(currency) : symbol)
    }
}
