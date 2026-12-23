import Foundation
import OboloCore

// The results screen's cards and the reading screen's source row: which cards show, their
// labels, how many rows each shows first, and the words of the "Already added" and "Not
// subscriptions" rows. Pure, so tests check each with synthetic data.

public extension MailFinderPresentation {
    // MARK: - Cards

    /// The results screen's cards, top to bottom. Only the found card has no label.
    enum Card: Hashable, Sendable {
        case found, alreadyAdded, notSubscriptions
    }

    /// Rows "Already added" shows before its "Show N more" row.
    static let alreadyAddedShown = 3
    /// Rows "Not subscriptions" shows before its "Show N more" row.
    static let notSubscriptionsShown = 6

    /// The cards to draw. While a scan reads, only the found card: the other two come once it
    /// has ended. An empty extra card is left out; the found card always shows.
    static func cards(_ state: ScanState, alreadyAdded: Int, notSubscriptions: Int) -> [Card] {
        guard state != .scanning else { return [.found] }
        return [.found] + (alreadyAdded > 0 ? [.alreadyAdded] : []) + (notSubscriptions > 0 ? [.notSubscriptions] : [])
    }

    /// The mono label over a card ("Already added · 9"); none over the found card.
    static func cardLabel(_ card: Card, count: Int) -> String? {
        switch card {
        case .found: nil
        case .alreadyAdded: "Already added · \(count)"
        case .notSubscriptions: "Not subscriptions · \(count)"
        }
    }

    /// How many of a card's `total` rows show: the first few until "Show N more" is chosen.
    static func shownRows(_ card: Card, total: Int, expanded: Bool) -> Int {
        switch card {
        case .found: total
        case .alreadyAdded: expanded ? total : min(total, alreadyAddedShown)
        case .notSubscriptions: expanded ? total : min(total, notSubscriptionsShown)
        }
    }

    // MARK: - Already added

    /// The meta line of a row already in Obolo, as a found row's: the stored row's category,
    /// then the next payment and status. Nothing to check: it is not being added.
    static func alreadyAddedMeta(_ candidate: SubscriptionCandidate, category: String?, now: Date,
                                 locale: Locale = .current) -> MetaLine {
        MetaLine(category: category, info: labelLine(candidate, now: now, locale: locale).info, warning: nil)
    }

    /// "monthly", "yearly": how a payment is counted in a sentence; nil where no single word does.
    static func cycleAdjective(_ cycle: BillingCycle?) -> String? {
        switch cycle {
        case .weekly: "weekly"
        case .monthly: "monthly"
        case .quarterly: "quarterly"
        case .yearly: "yearly"
        default: nil
        }
    }

    /// An opened "Already added" row's sentence: "Already in Obolo. 24 monthly payments in the
    /// emails, all 13,99 €, as in Obolo." It names the stored row when its name differs, says
    /// when the amounts vary, and when Obolo has another price.
    static func alreadyAddedBasis(_ candidate: SubscriptionCandidate, matches: [Subscription],
                                  locale: Locale = .current) -> String {
        let name = title(candidate).name
        var first = "Already in Obolo."
        if matches.count > 1 {
            first = "Matches \(matches.count) subscriptions in Obolo."
        } else if let match = matches.first,
                  match.name.localizedCaseInsensitiveCompare(name) != .orderedSame {
            first = "Already in Obolo as \(match.name)."
        }
        let charges = Dictionary(candidate.evidence.filter { $0.kind == .charge }.map { ($0.messageID, $0) },
                                 uniquingKeysWith: { one, _ in one }).values
        guard !charges.isEmpty else { return first }
        let count = charges.count
        let kind = cycleAdjective(candidate.cycle).map { "\($0) " } ?? ""
        let source = charges.contains { $0.file != nil } ? sources(Array(charges)) : "the emails"
        var second = "\(count) \(kind)\(count == 1 ? "payment" : "payments") in \(source)"
        let currency = candidate.currency ?? charges.compactMap(\.currency).first
        let amounts = charges.filter { $0.currency == currency }.compactMap(\.amount)
        if let currency, let low = amounts.min(), let high = amounts.max() {
            let format = { (value: Decimal) in MoneyFormatting.amount(value, currency: currency, locale: locale) }
            if low == high {
                second += count == 1 ? ", of \(format(low))" : ", all \(format(low))"
                if matches.count == 1, let stored = matches.first {
                    second += stored.price == low && stored.currency == currency
                        ? ", as in Obolo" : "; Obolo has \(MoneyFormatting.amount(stored.price, currency: stored.currency, locale: locale))"
                }
            } else {
                second += ", from \(format(low)) to \(format(high))"
            }
        }
        return "\(first) \(second)."
    }

    // MARK: - Not subscriptions

    /// Not subscriptions in one list: by reason (usage-based, one-off, no charges), each
    /// reason's newest email first. No sub-headers: the reason is on every row.
    static func notSubscriptionsOrdered(_ dismissed: [DismissedMerchant]) -> [DismissedMerchant] {
        // Precompute sort keys once in O(N) rather than scanning evidence arrays inside O(N log N) comparisons.
        let keyed = dismissed.enumerated().map { offset, item in
            (
                item: item,
                kind: notSubscriptionKind(item.reason),
                newest: item.evidence.map(\.date).max() ?? .distantPast,
                offset: offset
            )
        }
        return keyed.sorted { first, second in
            if first.kind != second.kind { return first.kind < second.kind }
            return first.newest != second.newest ? first.newest > second.newest : first.offset < second.offset
        }.map(\.item)
    }

    /// A not-subscription row's meta line: the reason where a subscription's category goes
    /// (drawn with a grey square), then "28 emails", or for a one-off the day it was paid
    /// ("1 Dec"). "Ended" or "Refunded" goes in front for the reasons No charges takes in.
    static func dismissedMeta(_ item: DismissedMerchant, now: Date, locale: Locale = .current) -> MetaLine {
        let kind = notSubscriptionKind(item.reason)
        var parts: [String] = []
        switch item.reason {
        case .ended: parts.append("Ended")
        case .refunded: parts.append("Refunded")
        case .usage, .oneOff, .noBillingEvidence: break
        }
        if kind == .oneOff {
            let paid = item.evidence.filter { $0.kind == .charge }.map(\.date).max() ?? item.evidence.map(\.date).max()
            if let paid { parts.append(shortDay(paid, now: now, locale: locale)) }
        } else {
            parts.append(sources(item.evidence))
        }
        return MetaLine(category: kind.title, info: parts.joined(separator: " · "), warning: nil)
    }

    /// A not-subscription row's price: the range of its payments ("6,40–31,80 €"), the one
    /// amount, or "–" with none. Payments in the newest payment's currency only; no cycle.
    static func dismissedPrice(_ item: DismissedMerchant, locale: Locale = .current) -> PriceText {
        let charges = item.evidence.filter { $0.kind == .charge && $0.amount != nil && $0.currency != nil }
        guard let currency = charges.max(by: { $0.date < $1.date })?.currency else {
            return PriceText(flagged: false, amount: "–", suffix: "", accessibility: "No price")
        }
        let amounts = charges.filter { $0.currency == currency }.compactMap(\.amount)
        guard let low = amounts.min(), let high = amounts.max() else {
            return PriceText(flagged: false, amount: "–", suffix: "", accessibility: "No price")
        }
        let one = MoneyFormatting.amount(low, currency: currency, locale: locale)
        guard low != high else { return PriceText(flagged: false, amount: one, suffix: "", accessibility: one) }
        let other = MoneyFormatting.amount(high, currency: currency, locale: locale)
        return PriceText(flagged: false, amount: range(one, other), suffix: "", accessibility: "From \(one) to \(other)")
    }

    /// Two formatted amounts as one range, the currency written once: "6,40 €" and "31,80 €"
    /// make "6,40–31,80 €"; "$6.40" and "$31.80" make "$6.40–31.80".
    static func range(_ low: String, _ high: String) -> String {
        let suffix = String(zip(low.reversed(), high.reversed()).prefix { $0 == $1 }.map(\.0).reversed())
        let prefix = String(zip(low, high).prefix { $0 == $1 }.map(\.0))
        // Only the symbol and its spacing, never shared digits.
        let symbolSuffix = String(suffix.drop { $0.isNumber || $0 == "," || $0 == "." })
        let symbolPrefix = String(prefix.reversed().drop { $0.isNumber || $0 == "," || $0 == "." }.reversed())
        if !symbolSuffix.isEmpty, symbolSuffix.contains(where: { !$0.isWhitespace }) {
            return String(low.dropLast(symbolSuffix.count)) + "–" + high
        }
        if !symbolPrefix.isEmpty, symbolPrefix.contains(where: { !$0.isWhitespace }) {
            return low + "–" + String(high.dropFirst(symbolPrefix.count))
        }
        return low + "–" + high
    }

    /// Whether an opened row shows the 24-month strip: a suggestion always does; a row that is
    /// not a subscription only when it has payments to mark.
    static func showsMonthStrip(_ evidence: [MailEvidence]) -> Bool {
        evidence.contains { $0.kind == .charge }
    }

    // MARK: - Source row

    /// The public domain of a provider's own website, for its logo. Never the domain of the
    /// user's address: a Google Workspace account shows Gmail's logo.
    static func logoDomain(_ provider: EmailProvider.ID) -> String {
        switch provider {
        case .gmail, .googleWorkspace: "gmail.com"
        case .icloud: "icloud.com"
        case .fastmail: "fastmail.com"
        case .yahoo: "yahoo.com"
        case .gmxNet: "gmx.net"
        case .gmxCom: "gmx.com"
        case .webDe: "web.de"
        case .libero: "libero.it"
        case .aruba: "aruba.it"
        }
    }

    /// Every domain a provider logo can come from: the known table's, and nothing else.
    nonisolated static let providerLogoDomains = Set(EmailProvider.ID.allCases.map(logoDomain))

    /// The provider of a scanned account: the one saved with it (found by its domain or by
    /// DNS when it was set up), else the one its address's domain names in the known table.
    /// Nil for any other domain.
    static func sourceProvider(address: String, saved: EmailProvider.ID?) -> EmailProvider.ID? {
        if let saved { return saved }
        return EmailProviders.domain(of: address).flatMap(EmailProviders.provider(forDomain:))?.id
    }

    /// The logo to fetch for the source row: the provider's own public domain, only with one
    /// email account, no files, and a provider in the known table. Nil otherwise: the row
    /// shows the envelope and nothing is asked for.
    static func sourceLogoDomain(providers: [EmailProvider.ID?], files: Int, mail: Bool) -> String? {
        guard mail, files == 0, providers.count == 1, let provider = providers[0] else { return nil }
        return logoDomain(provider)
    }

    /// The source row's title: the address for one email account and no files, else what
    /// `source` says ("Email · 2 accounts and 2 files"). Accounts left out follow the account
    /// count ("· 3 accounts · 1 skipped · 2 files"), and results read back from disk end with
    /// the day they were read ("· read 2 Dec"); for one account these alone make the detail.
    static func sourceTitle(addresses: [String], files: Int, mail: Bool, skippedAccounts: Int = 0,
                            storedEnd: Date? = nil, now: Date = Date(), locale: Locale = .current,
                            timeZone: TimeZone = .current) -> (name: String, detail: String) {
        let read = storedEnd.map { "read " + readDay($0, now: now, locale: locale, timeZone: timeZone) }
        if mail, files == 0, addresses.count == 1, EmailProviders.isValidAddress(addresses[0]) {
            let skipped = skippedAccounts == 1 ? "1 account skipped" : "\(skippedAccounts) accounts skipped"
            let parts = (skippedAccounts > 0 ? [skipped] : []) + (read.map { [$0] } ?? [])
            return (addresses[0], parts.isEmpty ? "" : "· " + parts.joined(separator: " · "))
        }
        var source = source(accounts: addresses.count, files: files, mail: mail)
        if mail, skippedAccounts > 0 {
            // "and 2 files" after "1 skipped" would read as files skipped.
            source.detail = sourceDetail(accounts: addresses.count) + " · \(skippedAccounts) skipped"
                + (files > 0 ? " · " + self.files(files) : "")
        }
        if let read { source.detail += " · " + read }
        return source
    }

    // MARK: - Account logos

    /// The logo a saved account shows: its provider's own public domain; nil for a server
    /// the user typed or Obolo looked up, which keeps its letter tile and asks for nothing.
    static func accountLogoDomain(_ provider: EmailProvider.ID?) -> String? {
        provider.map(logoDomain)
    }

    /// The provider logos kept on this Mac: one per provider of the saved accounts. A logo
    /// no saved account uses is deleted from disk.
    static func keptLogoDomains(_ accounts: [SavedEmailAccount]) -> Set<String> {
        Set(accounts.compactMap { accountLogoDomain($0.providerID) })
    }

    /// The provider logos to fetch: the saved accounts' providers, oldest first, then the
    /// source row's (`sourceLogoDomain`, for an account read without being saved), once each,
    /// leaving out `done` (held, or asked for since launch). Only domains of the known table;
    /// nothing at all in a demo.
    static func accountLogoRequests(saved: [SavedEmailAccount], source: String?, done: Set<String>,
                                    isDemo: Bool) -> [String] {
        guard !isDemo else { return [] }
        var seen = done
        return (saved.compactMap { accountLogoDomain($0.providerID) } + (source.map { [$0] } ?? []))
            .filter { providerLogoDomains.contains($0) && seen.insert($0).inserted }
    }

    /// A saved account's tile on Start: its provider's logo once held, else the letter.
    enum AccountTile: Equatable, Sendable {
        case logo(domain: String)
        case mark(String)
    }

    static func accountTile(_ provider: EmailProvider.ID?, held: Set<String>) -> AccountTile {
        if let domain = accountLogoDomain(provider), held.contains(domain) { return .logo(domain: domain) }
        return .mark(EmailSetupPresentation.mark(provider.map(EmailProvider.with)))
    }

    /// The source row's tile while reading and after: the provider's logo (one email account,
    /// no files, a known provider, its logo held), else the envelope, or the document for
    /// files read on their own. While files are read, the document, over mail results too:
    /// the row names the file being read.
    enum SourceTile: Equatable, Sendable {
        case logo(domain: String)
        case envelope
        case files
    }

    static func sourceTile(logoDomain: String?, held: Set<String>, mail: Bool, readingFiles: Bool = false) -> SourceTile {
        if readingFiles { return .files }
        if let logoDomain, held.contains(logoDomain) { return .logo(domain: logoDomain) }
        return mail ? .envelope : .files
    }
}
