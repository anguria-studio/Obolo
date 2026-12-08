import Foundation
import OboloCore
import Testing

@Suite("Money as the phone writes it")
struct PhoneMoneyTests {
    private static let gap = PhoneMoney.gap

    private func amount(_ value: Decimal, _ currency: String, _ locale: String, estimate: Bool = false, whole: Bool = false) -> String {
        PhoneMoney.amount(value, currency: currency, estimate: estimate, locale: Locale(identifier: locale), wholeUnits: whole)
    }

    /// What it reads as, with the gap as a plain space.
    private func plain(_ text: String) -> String { text.replacingOccurrences(of: Self.gap, with: " ") }

    @Test("The symbol after the number in every locale; the locale's digits, grouping and separator")
    func everywhere() {
        // The locale's own rules stay: Italian groups from five digits, yen has no cents.
        let expected: [(String, String, String)] = [
            ("en_US", "EUR", "12,345.50 €"), ("en_US", "USD", "12,345.50 $"), ("en_US", "GBP", "12,345.50 £"),
            ("en_US", "JPY", "12,346 ¥"), ("en_US", "CHF", "12,345.50 CHF"),
            ("en_GB", "EUR", "12,345.50 €"), ("en_GB", "GBP", "12,345.50 £"), ("en_GB", "USD", "12,345.50 $"),
            ("it_IT", "EUR", "12.345,50 €"), ("it_IT", "USD", "12.345,50 $"), ("it_IT", "GBP", "12.345,50 £"),
            ("it_IT", "CHF", "12.345,50 CHF"), ("it_IT", "JPY", "12.346 ¥"),
            ("ja_JP", "JPY", "12,346 ￥"), ("ja_JP", "EUR", "12,345.50 €"), ("ja_JP", "USD", "12,345.50 $"),
            ("de_CH", "CHF", "12’345.50 CHF"), ("de_CH", "EUR", "12’345.50 EUR"), ("de_CH", "USD", "12’345.50 $"),
        ]
        for (locale, currency, text) in expected {
            let got = plain(amount(Decimal(string: "12345.5")!, currency, locale))
            #expect(got.replacingOccurrences(of: "'", with: "’") == text, "\(locale) \(currency): \(got)")
        }
        #expect(plain(amount(Decimal(string: "14.99")!, "EUR", "it_IT")) == "14,99 €")
    }

    @Test("One space that never breaks, and nothing before the number")
    func gap() {
        for locale in ["en_US", "en_GB", "it_IT", "de_CH", "ja_JP", "fr_FR", "ar_SA", "he_IL", "nl_NL"] {
            for currency in ["EUR", "USD", "GBP", "CHF", "JPY"] {
                let text = amount(Decimal(string: "14.99")!, currency, locale)
                #expect(text.first?.isNumber == true, "\(locale) \(currency): \(text)")
                #expect(text.components(separatedBy: Self.gap).count == 2, "\(locale) \(currency): \(text)")
                #expect(!text.contains("\u{200E}") && !text.contains("\u{200F}") && !text.contains("-"))
            }
        }
    }

    @Test("Estimates and negatives as before; no minus on what rounds to nothing")
    func marks() {
        #expect(plain(amount(Decimal(string: "14.99")!, "EUR", "it_IT", estimate: true)) == "~14,99 €")
        #expect(plain(amount(Decimal(string: "-3.2")!, "EUR", "it_IT")) == "−3,20 €")
        #expect(plain(amount(Decimal(string: "-3.2")!, "USD", "en_US")) == "−3.20 $")
        #expect(plain(amount(Decimal(string: "-1500")!, "JPY", "ja_JP")) == "−1,500 ￥")
        #expect(plain(amount(Decimal(string: "-0.001")!, "EUR", "it_IT")) == "0,00 €")
        #expect(plain(amount(Decimal(string: "-80")!, "GBP", "en_GB", estimate: true)) == "~−80.00 £")
    }

    @Test("Whole units round as the Mac's do, and the symbol stands alone")
    func whole() {
        #expect(plain(amount(Decimal(string: "23456.79")!, "EUR", "it_IT", whole: true)) == "23.457 €")
        #expect(plain(PhoneMoney.compact(Decimal(string: "159.5")!, currency: "USD", locale: Locale(identifier: "en_US"))) == "160 $")
        #expect(PhoneMoney.symbol(of: "EUR", locale: Locale(identifier: "en_US")) == "€")
        #expect(PhoneMoney.symbol(of: "CHF", locale: Locale(identifier: "it_IT")) == "CHF")
        #expect(PhoneMoney.symbol(of: "XYZ", locale: Locale(identifier: "en_US")) == "XYZ")
    }

    @Test("The Mac's own formatting is what it was")
    func mac() {
        #expect(MoneyFormatting.amount(Decimal(string: "14.99")!, currency: "EUR", locale: Locale(identifier: "en_IE")) == "€14.99")
        #expect(MoneyFormatting.amount(Decimal(string: "14.99")!, currency: "EUR", estimate: true, locale: Locale(identifier: "en_US")) == "~€14.99")
        #expect(ReminderWords.body(price: 5, currency: "USD", isEstimate: false, paymentMethod: "Visa").hasSuffix(" · Visa"))
    }

    /// Every amount the phone shows goes through `PhoneMoney`. Spoken ones, the full name for
    /// VoiceOver, may use the locale's own order.
    @Test("No phone view formats money another way")
    func onlyOneWay() throws {
        // Xcode Cloud runs tests from the built bundle without the source checkout.
        let iPhone = try #require(Bundle(for: TestResources.self).url(forResource: "iPhone", withExtension: nil))
        let files = try #require(FileManager.default.enumerator(at: iPhone, includingPropertiesForKeys: nil))
        var found: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "PhoneMoney.swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (number, line) in lines.enumerated() {
                let money = line.contains("MoneyFormatting.amount") || line.contains("MoneyFormatting.compact")
                    || line.contains(".currency(code") || line.contains("currencySymbol") || line.contains("numberStyle = .currency")
                if money, !line.contains(".fullName") { found.append("\(file.lastPathComponent):\(number + 1)") }
            }
        }
        #expect(found.isEmpty, "\(found)")
        // Nor does the reminder that the phone schedules.
        let plan = try String(contentsOf: iPhone.appending(path: "Reminders/ReminderPlan.swift"), encoding: .utf8)
        #expect(plan.contains("PhoneMoney.amount"))
    }

    private final class TestResources {}
}
