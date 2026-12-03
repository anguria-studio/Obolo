import Foundation
import OboloCore

/// One currency on the Exchange rates page.
struct RateRow: Equatable, Identifiable {
    let code: String
    /// "US dollar".
    let name: String
    /// "USD · ECB", "CHF · yours", "CHF · yours, in EUR" or "CHF · provisional".
    let detail: String
    /// "0,861"; `nil` without a rate.
    let value: String?
    /// Typed, and so never overwritten.
    let isTyped: Bool
    let isProvisional: Bool

    var id: String { code }

    /// The stored rates, the currencies in use that have none, and one being added, by code.
    static func rows(document: StoreDocument, adding: String? = nil, locale: Locale = .current) -> [RateRow] {
        let rates = document.rates
        let codes = Set(rates.rates.keys).union(rates.currenciesNeedingRates(in: document)).union(adding.map { [$0] } ?? [])
        return codes.filter { $0 != rates.base }.sorted().map { code in
            let source = rates.source(for: code)
            let provenance: String?
            switch source {
            case .automatic: provenance = "ECB"
            case .manual: provenance = "yours" + (rates.waitingQuote(for: code).map { ", in \($0)" } ?? "")
            case .provisional: provenance = "provisional"
            case nil: provenance = nil
            }
            return RateRow(
                code: code,
                name: name(of: code, locale: locale),
                detail: provenance.map { "\(code) · \($0)" } ?? code,
                value: rates.rate(for: code).map { text($0, locale: locale) },
                isTyped: source == .manual,
                isProvisional: source == .provisional
            )
        }
    }

    static func name(of code: String, locale: Locale) -> String {
        guard let name = locale.localizedString(forCurrencyCode: code), name != code else { return code }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Up to six digits after the point, as the Mac writes a rate.
    static func text(_ rate: Decimal, locale: Locale) -> String {
        rate.formatted(.number.precision(.fractionLength(0...6)).grouping(.never).locale(locale))
    }

    /// "euros": the base's name for several of it.
    static func plural(of code: String, locale: Locale) -> String {
        let words = Decimal(2).formatted(.currency(code: code).presentation(.fullName).locale(locale))
            .filter { $0.isLetter || $0 == " " || $0 == "-" }
            .trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? code : words
    }
}

/// What the page says about the last refresh.
struct RateStatus: Equatable {
    let title: String
    let detail: String?
    let isFailure: Bool

    init(
        state: PhoneLibrary.RateRefreshState, checkedAt: Date?, asOf: Date?, today: Date, calendar: Calendar, locale: Locale = .current
    ) {
        if let checkedAt {
            let day = DateFormatting.renewal(checkedAt, today: today, calendar: calendar, locale: locale)
            let time = checkedAt.formatted(
                Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits)
            )
            title = "Updated \(day)" + (calendar.isDate(checkedAt, inSameDayAs: today) ? ", \(time)" : "")
        } else {
            title = "Not checked yet"
        }
        if case .failed(let message) = state {
            detail = message
            isFailure = true
        } else {
            detail = asOf.map { "ECB rates of \(DateFormatting.absolute($0, today: today, calendar: calendar, locale: locale))" }
            isFailure = false
        }
    }
}
