import Foundation
import OboloCore
import Testing

/// The results screen's cards ("Already added", "Not subscriptions"), the footer and the
/// reading screen's source row, from synthetic data.
@Suite struct MailFinderCardsTests {
    typealias P = MailFinderPresentation
    typealias T = MailFinderPresentationTests
    typealias R = MailFinderResultsTests
    static let locale = T.locale
    static let now = T.now

    static func stored(_ name: String = "Tinfoil Radio", price: String = "11.99", currency: String = "EUR") -> Subscription {
        Subscription(name: name, categoryID: UUID(), price: Decimal(string: price)!, currency: currency, cycle: .monthly)
    }

    static func charges(_ amounts: [String]) -> [MailEvidence] {
        amounts.enumerated().map { index, amount in
            T.mail(T.date(2026, 11 - index, 14), .charge, amount: Decimal(string: amount), id: "c\(index)@mail.example")
        }
    }

    // MARK: Cards

    @Test func whileReadingOnlyTheFoundCardShows() {
        #expect(P.cards(.scanning, alreadyAdded: 9, notSubscriptions: 21) == [.found])
        #expect(P.cards(.finished, alreadyAdded: 9, notSubscriptions: 21) == [.found, .alreadyAdded, .notSubscriptions])
        #expect(P.cards(.stopped, alreadyAdded: 0, notSubscriptions: 2) == [.found, .notSubscriptions])
        #expect(P.cards(.incomplete, alreadyAdded: 1, notSubscriptions: 0) == [.found, .alreadyAdded])
        #expect(P.cards(.finished, alreadyAdded: 0, notSubscriptions: 0) == [.found])
    }

    @Test func extraCardsHaveAMonoLabelAndTheFoundCardNone() {
        #expect(P.cardLabel(.found, count: 6) == nil)
        #expect(P.cardLabel(.alreadyAdded, count: 9) == "Already added · 9")
        #expect(P.cardLabel(.notSubscriptions, count: 21) == "Not subscriptions · 21")
    }

    @Test func eachCardShowsItsFirstRowsThenShowMore() {
        #expect(P.shownRows(.alreadyAdded, total: 9, expanded: false) == 3)
        #expect(P.showMore(total: 9, shown: P.shownRows(.alreadyAdded, total: 9, expanded: false)) == "Show 6 more")
        #expect(P.shownRows(.notSubscriptions, total: 21, expanded: false) == 6)
        #expect(P.showMore(total: 21, shown: P.shownRows(.notSubscriptions, total: 21, expanded: false)) == "Show 15 more")
        #expect(P.shownRows(.notSubscriptions, total: 4, expanded: false) == 4)
        #expect(P.showMore(total: 4, shown: P.shownRows(.notSubscriptions, total: 4, expanded: false)) == nil)
        #expect(P.shownRows(.alreadyAdded, total: 9, expanded: true) == 9)
        #expect(P.shownRows(.found, total: 40, expanded: false) == 40)
    }

    // MARK: Already added

    @Test func alreadyAddedMetaIsAFoundRowsWithoutAnythingToCheck() {
        let check = T.candidate(confidence: .review)
        #expect(P.alreadyAddedMeta(check, category: "Streaming", now: Self.now, locale: Self.locale)
                == P.MetaLine(category: "Streaming", info: "Next 14 Dec", warning: nil))
    }

    @Test func alreadyAddedSentenceComparesTheEmailsWithObolo() {
        let same = T.candidate(evidence: Self.charges(["13.99", "13.99", "13.99"]))
        #expect(P.alreadyAddedBasis(same, matches: [Self.stored(price: "13.99")], locale: Self.locale)
                == "Already in Obolo. 3 monthly payments in the emails, all €13.99, as in Obolo.")
        #expect(P.alreadyAddedBasis(same, matches: [Self.stored(price: "12.99")], locale: Self.locale)
                == "Already in Obolo. 3 monthly payments in the emails, all €13.99; Obolo has €12.99.")
        let varies = T.candidate(evidence: Self.charges(["9.99", "13.99"]))
        #expect(P.alreadyAddedBasis(varies, matches: [Self.stored()], locale: Self.locale)
                == "Already in Obolo. 2 monthly payments in the emails, from €9.99 to €13.99.")
        let one = T.candidate(evidence: Self.charges(["11.99"]))
        #expect(P.alreadyAddedBasis(one, matches: [Self.stored("Tinfoil Plus")], locale: Self.locale)
                == "Already in Obolo as Tinfoil Plus. 1 monthly payment in the emails, of €11.99, as in Obolo.")
        let none = T.candidate(evidence: [T.mail(T.date(2026, 11, 1), .started)])
        #expect(P.alreadyAddedBasis(none, matches: [Self.stored(), Self.stored("Tinfoil")], locale: Self.locale)
                == "Matches 2 subscriptions in Obolo.")
        let custom = T.candidate(cycle: .everyTwoYears, evidence: Self.charges(["11.99"]))
        #expect(P.alreadyAddedBasis(custom, matches: [Self.stored()], locale: Self.locale)
                == "Already in Obolo. 1 payment in the emails, of €11.99, as in Obolo.")
    }

    // MARK: Not subscriptions

    @Test func notSubscriptionPriceIsARangeOneAmountOrADash() {
        let usage = R.dismissed("Alpha", .usage, newest: T.date(2026, 12, 2), evidence: [
            R.mail(T.date(2026, 11, 2), id: "a2", amount: Decimal(string: "31.80")),
            R.mail(T.date(2026, 10, 2), id: "a3", amount: Decimal(string: "6.40"))
        ])
        let range = P.dismissedPrice(usage, locale: Self.locale)
        #expect(range.amount == "€5.00–31.80")
        #expect(range.suffix.isEmpty && !range.flagged)
        let one = R.dismissed("Beta", .oneOff, newest: T.date(2026, 12, 1))
        #expect(P.dismissedPrice(one, locale: Self.locale).amount == "€5.00")
        let notice = R.dismissed("Gamma", .noBillingEvidence, newest: T.date(2026, 12, 1), evidence: [])
        let noticeOnly = DismissedMerchant(merchant: notice.merchant, reason: .noBillingEvidence, basis: "Synthetic.",
                                           evidence: [R.mail(T.date(2026, 12, 1), id: "n1", kind: .other, amount: nil)])
        #expect(P.dismissedPrice(noticeOnly, locale: Self.locale).amount == "–")
        #expect(P.dismissedPrice(noticeOnly, locale: Self.locale).suffix.isEmpty)
    }

    @Test func rangeWritesTheCurrencyOnce() {
        #expect(P.range("6,40 €", "31,80 €") == "6,40–31,80 €")
        #expect(P.range("$6.40", "$31.80") == "$6.40–31.80")
        #expect(P.range("€6.40", "€6.90") == "€6.40–6.90")
        #expect(P.range("CHF 4.00", "CHF 12.50") == "CHF 4.00–12.50")
        #expect(P.range("10", "20") == "10–20")
    }

    @Test func monthStripShowsOnlyWithPayments() {
        #expect(P.showsMonthStrip([T.mail(T.date(2026, 11, 1), .charge, amount: 5)]))
        #expect(!P.showsMonthStrip([T.mail(T.date(2026, 11, 1), .other)]))
    }

    // MARK: Footer

    @Test func footerKeepsWhatWasNotReadOnASecondLine() {
        let clean = P.footerLines(.init(state: .finished, checked: 141, elapsed: 1_080, files: 2))
        #expect(clean.main == "141 emails and 2 files read in 18 min")
        #expect(clean.details.isEmpty)

        let partial = P.footerLines(.init(state: .finished, checked: 141, skipped: 3, elapsed: 720,
                                          skippedAccounts: 1, files: 2))
        #expect(partial.main == "141 emails and 2 files read in 12 min")
        #expect(partial.details == ["3 not read", "1 account skipped"])

        let reading = P.footerLines(.init(state: .scanning, checked: 87, skipped: 2))
        #expect(reading.main == "Keeps reading until you quit Obolo")
        #expect(reading.details == ["2 not read"])
    }

    @Test func resultsFooterSaysWhatWasReadAndHowLong() {
        #expect(P.footer(.init(state: .finished, checked: 141, elapsed: 1_080, files: 2)) == "141 emails and 2 files read in 18 min")
        #expect(P.footer(.init(state: .finished, checked: 564, inferred: 40, elapsed: 1_080)) == "564 emails read in 18 min")
        #expect(P.footer(.init(state: .finished, checked: 564, skipped: 3, elapsed: 1_080)) == "564 emails read in 18 min · 3 not read")
        #expect(P.footer(.init(state: .finished, elapsed: 1_080, files: 2, mail: false)) == "2 files read in 18 min")
        #expect(P.footer(.init(state: .scanning, checked: 87)) == "Keeps reading until you quit Obolo")
    }

    @Test func timeSoFarCountsUpPastAnHour() {
        #expect(P.clock(372) == "6:12")
        #expect(P.clock(3_870) == "1:04:30")
        #expect(P.clock(3_600) == "1:00:00")
        #expect(P.clock(-5) == "0:00")
    }

    // MARK: Source row

    @Test func providerLogoIsTheProvidersOwnDomain() {
        #expect(P.logoDomain(.gmail) == "gmail.com")
        #expect(P.logoDomain(.googleWorkspace) == "gmail.com")
        #expect(P.logoDomain(.icloud) == "icloud.com")
        #expect(P.logoDomain(.yahoo) == "yahoo.com")
        #expect(P.logoDomain(.gmxNet) == "gmx.net")
        #expect(P.logoDomain(.webDe) == "web.de")
        #expect(P.logoDomain(.libero) == "libero.it")
        #expect(P.logoDomain(.aruba) == "aruba.it")
        // Every provider in the table has one.
        #expect(EmailProvider.ID.allCases.allSatisfy { !P.logoDomain($0).isEmpty })
    }

    @Test func accountProviderComesFromTheSavedAccountOrTheKnownTable() {
        #expect(P.sourceProvider(address: "you@gmail.com", saved: nil) == .gmail)
        #expect(P.sourceProvider(address: "you@me.com", saved: nil) == .icloud)
        // A custom domain hosted by Google, recognised when it was set up.
        #expect(P.sourceProvider(address: "pat@example.com", saved: .googleWorkspace) == .googleWorkspace)
        // An unknown domain: no provider, so no logo is asked for.
        #expect(P.sourceProvider(address: "pat@example.com", saved: nil) == nil)
        #expect(P.sourceProvider(address: "Removed account", saved: nil) == nil)
    }

    @Test func oneAccountShowsItsProvidersLogoAndAddress() {
        #expect(P.sourceLogoDomain(providers: [.gmail], files: 0, mail: true) == "gmail.com")
        #expect(P.sourceLogoDomain(providers: [.googleWorkspace], files: 0, mail: true) == "gmail.com")
        #expect(P.sourceLogoDomain(providers: [nil], files: 0, mail: true) == nil)
        #expect(P.sourceLogoDomain(providers: [.gmail, .icloud], files: 0, mail: true) == nil)
        #expect(P.sourceLogoDomain(providers: [.gmail], files: 2, mail: true) == nil)
        #expect(P.sourceLogoDomain(providers: [], files: 2, mail: false) == nil)

        #expect(P.sourceTitle(addresses: ["you@gmail.com"], files: 0, mail: true) == (name: "you@gmail.com", detail: ""))
        #expect(P.sourceTitle(addresses: ["you@gmail.com", "pat@example.com"], files: 2, mail: true)
                == (name: "Email", detail: "· 2 accounts and 2 files"))
        #expect(P.sourceTitle(addresses: ["you@gmail.com"], files: 1, mail: true) == (name: "Email", detail: "· 1 account and 1 file"))
        #expect(P.sourceTitle(addresses: [], files: 2, mail: false) == (name: "Files", detail: "· 2 files"))
    }

    @Test func providerLogoIsAskedForFirstAndOnce() {
        let requests = P.logoRequests(suggestions: [T.candidate()], dismissed: [], source: "gmail.com")
        #expect(requests.first == ["gmail.com", "tinfoil.example"])
        #expect(P.logoRequests(suggestions: [], dismissed: [], done: ["gmail.com"], source: "gmail.com").isEmpty)
        #expect(P.logoRequests(suggestions: [T.candidate()], dismissed: []).first == ["tinfoil.example"])
    }
}
