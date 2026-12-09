import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// The redesigned results list, from synthetic candidates.
@Suite struct MailFinderResultsTests {
    typealias P = MailFinderPresentation
    typealias T = MailFinderPresentationTests
    static let locale = T.locale
    static let now = T.now

    static func candidate(_ id: String, confidence: SubscriptionCandidate.Confidence = .confirmed,
                          price: Decimal? = Decimal(string: "11.99"), cycle: BillingCycle? = .monthly, varies: Bool = false,
                          next: Date? = T.date(2026, 12, 14), evidence: [MailEvidence]? = nil) -> SubscriptionCandidate {
        T.candidate(id: id, confidence: confidence, price: price, cycle: cycle, varies: varies, next: next, evidence: evidence)
    }

    static func mail(_ date: Date, id: String, subject: String = "Your receipt", kind: MailEvidence.Kind = .charge,
                     amount: Decimal? = 5, cycle: BillingCycle? = nil, merchant: MerchantIdentity = T.merchant) -> MailEvidence {
        MailEvidence(messageID: id, date: date, channel: .direct, merchant: merchant, kind: kind, amount: amount,
                     currency: amount == nil ? nil : "EUR", statedCycle: cycle, subject: subject)
    }

    // MARK: Order

    @Test func readyRowsComeFirstBySoonestPaymentThenToCheckThenAdded() {
        let later = Self.candidate("later", next: T.date(2027, 2, 1))
        let soon = Self.candidate("soon", next: T.date(2026, 12, 5))
        let noDate = Self.candidate("noDate", next: nil)
        let check = Self.candidate("check", confidence: .review)
        let noPrice = Self.candidate("noPrice", price: nil, next: T.date(2026, 12, 4))
        let added = Self.candidate("added", next: T.date(2026, 12, 4))
        let ordered = P.ordered([check, later, added, noDate, noPrice, soon]) { $0.id == "added" }
        #expect(ordered.map(\.id) == ["soon", "later", "noDate", "check", "noPrice", "added"])
    }

    @Test func rowAddedThisVisitKeepsItsPlaceUntilImportIsOpenedAgain() {
        let soon = Self.candidate("soon", next: T.date(2026, 12, 5))
        let later = Self.candidate("later", next: T.date(2027, 2, 1))
        let check = Self.candidate("check", confidence: .review)
        let old = Self.candidate("old", next: T.date(2026, 12, 4))
        let rows = [check, later, old, soon]
        let added: Set = ["soon", "check", "old"]
        func order(thisVisit: Set<String>) -> [String] {
            P.ordered(rows) { P.sortsAsAdded(isAdded: added.contains($0.id),
                                             addedThisVisit: thisVisit.contains($0.id)) }.map(\.id)
        }
        // Just added: both rows stay where they were, ready and to check alike.
        #expect(order(thisVisit: ["soon", "check"]) == ["soon", "later", "check", "old"])
        // Import opened again: they sort with the added rows.
        #expect(order(thisVisit: []) == ["later", "check", "old", "soon"])
        #expect(!P.sortsAsAdded(isAdded: false, addedThisVisit: true))
    }

    @Test func rowStateFollowsWhatNeedsChecking() {
        #expect(P.rowState(Self.candidate("a"), isAdded: false) == .ready)
        #expect(P.rowState(Self.candidate("a", confidence: .review), isAdded: false) == .check)
        #expect(P.rowState(Self.candidate("a", price: nil), isAdded: false) == .check)
        #expect(P.rowState(Self.candidate("a", price: nil), isAdded: true) == .added)
    }

    // MARK: Meta line

    @Test func metaLineShowsCategoryAndNextPaymentOrWhatToCheck() {
        let ready = P.metaLine(Self.candidate("a"), state: .ready, now: Self.now, locale: Self.locale)
        #expect(ready == .init(category: nil, info: "Next 14 Dec", warning: nil))
        #expect(ready.trailing == "Next 14 Dec")

        let added = P.metaLine(Self.candidate("a"), state: .added, category: "Music", now: Self.now, locale: Self.locale)
        #expect(added == .init(category: "Music", info: "Next 14 Dec", warning: nil))
        #expect(added.accessibility == "Music, Next 14 Dec")

        let check = P.metaLine(Self.candidate("a", confidence: .review), state: .check, now: Self.now, locale: Self.locale)
        #expect(check == .init(category: nil, info: "", warning: "Check the price"))
        #expect(check.trailing == "Check the price")

        let noPrice = P.metaLine(Self.candidate("a", price: nil), state: .check, category: "Mobile", now: Self.now, locale: Self.locale)
        #expect(noPrice == .init(category: "Mobile", info: "", warning: "No price found"))
        #expect(noPrice.accessibility == "Mobile, No price found")

        #expect(P.metaLine(Self.candidate("a", cycle: nil), state: .check, now: Self.now, locale: Self.locale).warning == "Choose how often")
        #expect(P.metaLine(Self.candidate("a", varies: true), state: .check, now: Self.now, locale: Self.locale).warning == "Price varies")
    }

    // MARK: Price

    @Test func anEstimatedPriceIsWrittenWithATilde() {
        #expect(P.price(Self.candidate("a"), locale: Self.locale).text == "€11.99")
        #expect(P.price(Self.candidate("a", confidence: .review), locale: Self.locale).text == "~€11.99")
        #expect(P.price(Self.candidate("a", varies: true), locale: Self.locale).text == "~€11.99")
        // No price is a dash, never an estimate.
        #expect(P.price(Self.candidate("a", confidence: .review, price: nil), locale: Self.locale).text == "–")
    }

    // MARK: Message link

    @Test func theMessageLinkNeedsAMessageID() throws {
        let link = try #require(P.mailLink(messageID: "<receipt.42@mail.example>"))
        #expect(link.absoluteString == "message://%3Creceipt.42@mail.example%3E")
        let bare = try #require(P.mailLink(messageID: "receipt.42@mail.example"))
        #expect(bare == link)
        // Mail gave no Message-ID: the scan's local id opens nothing.
        #expect(P.mailLink(messageID: "local-7-12-3456") == nil)
        #expect(P.mailLink(messageID: "local-abc@mail.example") == nil)
        #expect(P.mailLink(messageID: "") == nil)
        #expect(P.mailLink(messageID: "not a message id") == nil)
    }

    @Test func theMessageLinkEscapesWhatAURLCannotHold() throws {
        let link = try #require(P.mailLink(messageID: "<a/b+c=d?e&f#g@mail.example>"))
        #expect(link.absoluteString == "message://%3Ca%2Fb%2Bc%3Dd%3Fe%26f%23g@mail.example%3E")
    }

    @Test func emailsHaveNoLinkToOpen() {
        // Email is read over IMAP: there is no app to open a message in, so no View link,
        // even for evidence kept from Apple Mail with its message:// link.
        var kept = Self.mail(T.date(2026, 9, 1), id: "kept@mail.example")
        kept.sourceURL = P.mailLink(messageID: "kept@mail.example")
        let lines = P.mailLines([Self.mail(T.date(2026, 11, 1), id: "one@mail.example"),
                                 Self.mail(T.date(2026, 10, 1), id: "local-1-2-3"), kept], now: Self.now, locale: Self.locale)
        #expect(lines.allSatisfy { $0.sourceURL == nil })
    }

    // MARK: Source pills

    static func saved(_ address: String, _ provider: EmailProvider.ID?, host: String = "imap.example.com") -> SavedEmailAccount {
        SavedEmailAccount(address: address, providerID: provider, host: host, port: 993, userName: address,
                          added: T.now, lastRead: nil)
    }

    @Test func gmailLinkFindsTheMessageByItsMessageID() throws {
        let plain = try #require(P.gmailMessageURL(account: "you@gmail.com", messageID: "abc123@mail.example"))
        #expect(plain.absoluteString == "https://mail.google.com/mail/?authuser=you@gmail.com#search/rfc822msgid%3Aabc123%40mail.example")
        let odd = try #require(P.gmailMessageURL(account: "you@gmail.com", messageID: "<a+b/c=d%e@mail.example>"))
        #expect(odd.absoluteString == "https://mail.google.com/mail/?authuser=you@gmail.com#search/rfc822msgid%3Aa%2Bb%2Fc%3Dd%25e%40mail.example")
        // Reserved query characters (including `+` for plus-addressing) stay inside the authuser value.
        let tagged = try #require(P.gmailMessageURL(account: "pat/x+tag@example.com", messageID: "<id@mail.example>"))
        #expect(tagged.absoluteString == "https://mail.google.com/mail/?authuser=pat%2Fx%2Btag@example.com#search/rfc822msgid%3Aid%40mail.example")
        #expect(tagged.host() == "mail.google.com")
        #expect(P.gmailMessageURL(account: "you@gmail.com", messageID: "<>") == nil)
    }

    @Test func noMessageIDMeansNoPill() {
        #expect(P.hasMessageID("abc123@mail.example"))
        #expect(!P.hasMessageID("nomsgid-0f3a"))
        #expect(!P.hasMessageID("local-1-2-3"))
        #expect(!P.hasMessageID(""))
        let line = P.mailLines([Self.mail(T.date(2026, 11, 1), id: "nomsgid-0f3a")], now: T.now, locale: T.locale,
                               gmailLinks: .init(fallback: "you@gmail.com"))
        #expect(line.first?.link == nil)
    }

    @Test func oneGmailAccountOpensMessagesInGmail() throws {
        let gmail = Self.saved("you@gmail.com", .gmail)
        #expect(P.certainGmailAccount(addresses: ["you@gmail.com"], saved: [gmail]) == "you@gmail.com")
        // Unsaved, recognised by its domain; a Google-hosted domain by its saved provider or host.
        #expect(P.certainGmailAccount(addresses: ["you@gmail.com"], saved: []) == "you@gmail.com")
        #expect(P.certainGmailAccount(addresses: ["pat@example.com"], saved: [Self.saved("pat@example.com", .googleWorkspace)])
                == "pat@example.com")
        #expect(P.certainGmailAccount(addresses: ["pat@example.com"],
                                      saved: [Self.saved("pat@example.com", nil, host: "imap.gmail.com")]) == "pat@example.com")
        let line = try #require(P.mailLines([Self.mail(T.date(2026, 11, 1), id: "<abc@mail.example>")], now: T.now,
                                            locale: T.locale, gmailLinks: .init(fallback: "you@gmail.com")).first)
        #expect(line.link == .gmail(try #require(URL(string: "https://mail.google.com/mail/?authuser=you@gmail.com#search/rfc822msgid%3Aabc%40mail.example"))))
        #expect(line.linkTitle == "View")
    }

    @Test func otherwiseViewShowsWhatObolokept() throws {
        let gmail = Self.saved("you@gmail.com", .gmail)
        // Two accounts, another provider, an unknown server, a removed account's placeholder.
        #expect(P.certainGmailAccount(addresses: ["you@gmail.com", "pat@example.com"], saved: [gmail]) == nil)
        #expect(P.certainGmailAccount(addresses: ["you@icloud.com"], saved: [Self.saved("you@icloud.com", .icloud)]) == nil)
        #expect(P.certainGmailAccount(addresses: ["pat@example.com"], saved: [Self.saved("pat@example.com", nil)]) == nil)
        #expect(P.certainGmailAccount(addresses: [EmailSetupPresentation.forgottenAccount], saved: [gmail]) == nil)
        #expect(P.certainGmailAccount(addresses: [], saved: [gmail]) == nil)
        let line = try #require(P.mailLines([Self.mail(T.date(2026, 11, 1), id: "abc@mail.example")], now: T.now,
                                            locale: T.locale, gmailLinks: .none).first)
        #expect(line.link == .kept)
        #expect(line.linkTitle == "View")
        #expect(line.sourceURL == nil)
    }

    // MARK: Each email in its own account

    static func links(_ addresses: [String], _ saved: [SavedEmailAccount], _ records: [String: Int]) -> P.GmailLinks {
        P.gmailLinks(addresses: addresses, messageAccounts: records, saved: saved)
    }

    static func link(_ id: String, _ links: P.GmailLinks) throws -> P.SourceLink? {
        try #require(P.mailLines([Self.mail(T.date(2026, 11, 1), id: id)], now: T.now, locale: T.locale,
                                 gmailLinks: links).first).link
    }

    @Test func twoGmailAccountsOpenEachEmailInItsOwn() throws {
        let links = Self.links(["you@gmail.com", "work@example.com"],
                               [Self.saved("you@gmail.com", .gmail), Self.saved("work@example.com", .googleWorkspace)],
                               ["a@mail.example": 0, "b@mail.example": 1])
        #expect(P.gmailAccount(for: "a@mail.example", in: links) == "you@gmail.com")
        #expect(P.gmailAccount(for: "b@mail.example", in: links) == "work@example.com")
        #expect(try Self.link("a@mail.example", links)
                == .gmail(try #require(P.gmailMessageURL(account: "you@gmail.com", messageID: "a@mail.example"))))
        #expect(try Self.link("b@mail.example", links)
                == .gmail(try #require(P.gmailMessageURL(account: "work@example.com", messageID: "b@mail.example"))))
    }

    @Test func gmailAndICloudOpenOnlyTheGmailEmailsInGmail() throws {
        let links = Self.links(["you@gmail.com", "me@icloud.com"],
                               [Self.saved("you@gmail.com", .gmail), Self.saved("me@icloud.com", .icloud)],
                               ["a@mail.example": 0, "b@mail.example": 1])
        #expect(try Self.link("a@mail.example", links)
                == .gmail(try #require(P.gmailMessageURL(account: "you@gmail.com", messageID: "a@mail.example"))))
        #expect(try Self.link("b@mail.example", links) == .kept)
        // A recorded account that is not Gmail is never overridden, even with one Gmail account read.
        let alone = Self.links(["you@gmail.com"], [], ["b@mail.example": 3])
        #expect(alone.fallback == "you@gmail.com")
        #expect(try Self.link("b@mail.example", alone) == .kept)
    }

    @Test func googleWorkspaceOnItsOwnDomainOpensInGmail() throws {
        let bySaved = Self.links(["me@icloud.com", "work@example.com"], [Self.saved("work@example.com", .googleWorkspace)],
                                 ["w@mail.example": 1])
        #expect(P.gmailAccount(for: "w@mail.example", in: bySaved) == "work@example.com")
        let byHost = Self.links(["me@icloud.com", "work@example.com"],
                                [Self.saved("work@example.com", nil, host: "IMAP.gmail.com")], ["w@mail.example": 1])
        #expect(P.gmailAccount(for: "w@mail.example", in: byHost) == "work@example.com")
        // The same domain on another server stays in the popover.
        let other = Self.links(["work@example.com"], [Self.saved("work@example.com", nil)], ["w@mail.example": 0])
        #expect(try Self.link("w@mail.example", other) == .kept)
    }

    @Test func anEmailWithNoRecordFallsBackToTheOneGmailAccount() throws {
        // Results kept by an earlier build: no record of any message.
        let one = Self.links(["you@gmail.com"], [Self.saved("you@gmail.com", .gmail)], [:])
        #expect(try Self.link("old@mail.example", one)
                == .gmail(try #require(P.gmailMessageURL(account: "you@gmail.com", messageID: "old@mail.example"))))
        let two = Self.links(["you@gmail.com", "work@example.com"], [Self.saved("work@example.com", .googleWorkspace)], [:])
        #expect(two.fallback == nil)
        #expect(try Self.link("old@mail.example", two) == .kept)
    }

    @Test func aRemovedAccountsEmailsStayInThePopover() throws {
        let gmail = Self.saved("you@gmail.com", .gmail)
        let links = Self.links([EmailSetupPresentation.forgottenAccount, "work@example.com"],
                               [gmail, Self.saved("work@example.com", .googleWorkspace)],
                               ["a@mail.example": 0, "b@mail.example": 1])
        #expect(try Self.link("a@mail.example", links) == .kept)
        #expect(P.gmailAccount(for: "b@mail.example", in: links) == "work@example.com")
        #expect(Self.links([EmailSetupPresentation.forgottenAccount], [gmail], [:]).fallback == nil)
    }

    @Test func noGmailLinkWithoutAMessageIDOrInADemo() throws {
        let links = Self.links(["you@gmail.com"], [Self.saved("you@gmail.com", .gmail)], ["nomsgid-0f3a": 0])
        #expect(P.gmailAccount(for: "nomsgid-0f3a", in: links) == nil)
        #expect(try Self.link("nomsgid-0f3a", links) == nil)
        #expect(P.gmailAccount(for: "file:f", in: links) == nil)
        // A demo hands the rows `.none`.
        #expect(try Self.link("a@mail.example", .none) == .kept)
    }

    @Test func filesKeepOpen() throws {
        let url = URL(fileURLWithPath: "/tmp/fernhill-july.pdf")
        var file = MailEvidence(messageID: "file:f", date: T.date(2026, 7, 1), channel: .direct, merchant: T.merchant,
                                kind: .charge, file: FileSource(name: "fernhill-july.pdf"))
        file.sourceURL = url
        let line = try #require(P.mailLines([file], now: T.now, locale: T.locale, gmailLinks: .init(fallback: "you@gmail.com")).first)
        #expect(line.link == .file(url))
        #expect(line.linkTitle == "Open")
    }

    @Test func keptPopoverSaysWhatWasRead() throws {
        let evidence = MailEvidence(messageID: "r1@mail.example", date: T.date(2026, 10, 29), channel: .direct,
                                    merchant: T.merchant, product: "Max", kind: .charge, amount: 18, currency: "EUR",
                                    statedCycle: .monthly, nextChargeDate: T.date(2026, 11, 29),
                                    excerpt: "Your plan renews monthly.", subject: "Your Tidewave Music receipt",
                                    sender: "billing@tidewave.example")
        let line = try #require(P.mailLines([evidence], now: T.now, locale: T.locale).first)
        let kept = P.keptMessage(line)
        #expect(kept.subject == "Your Tidewave Music receipt")
        #expect(kept.sender == "billing@tidewave.example")
        #expect(kept.date == "29 Oct 2026")
        #expect(kept.facts == "Monthly · Next charge 29 Nov 2026 · Max")
        #expect(kept.excerpt == "“Your plan renews monthly.”")
        let bare = P.keptMessage(try #require(P.mailLines([Self.mail(T.date(2026, 11, 1), id: "b@mail.example", amount: nil)],
                                                          now: T.now, locale: T.locale).first))
        #expect(bare.facts == nil)
        #expect(bare.excerpt == nil)
    }

    // MARK: Show more

    @Test func showMoreCountsWhatIsHidden() {
        #expect(P.showMore(total: 2, shown: 2) == nil)
        #expect(P.showMore(total: 1, shown: 2) == nil)
        #expect(P.showMore(total: 3, shown: 2) == "Show 1 more")
        #expect(P.showMore(total: 21, shown: 2) == "Show 19 more")
        #expect(P.moreMails(4) == nil)
        #expect(P.moreMails(7) == "Show 3 more")
    }

    // MARK: Not subscriptions

    static func dismissed(_ name: String, _ reason: DismissedMerchant.Reason, newest: Date,
                          evidence extra: [MailEvidence] = []) -> DismissedMerchant {
        let merchant = MerchantIdentity(name: name, key: name.lowercased(), domain: "\(name.lowercased()).example")
        return DismissedMerchant(merchant: merchant, reason: reason, basis: "Synthetic.",
                                 evidence: [mail(newest, id: "\(name)-1@mail.example", merchant: merchant)] + extra)
    }

    @Test func everyDismissalReasonLandsInOneOfThreeGroups() {
        #expect(P.notSubscriptionKind(.usage) == .usage)
        #expect(P.notSubscriptionKind(.oneOff) == .oneOff)
        #expect(P.notSubscriptionKind(.noBillingEvidence) == .noCharges)
        #expect(P.notSubscriptionKind(.ended) == .noCharges)
        #expect(P.notSubscriptionKind(.refunded) == .noCharges)
        #expect(P.NotSubscriptionKind.allCases.map(\.title) == ["Usage-based", "One-off", "No charges"])
    }

    @Test func notSubscriptionsSortByReasonThenNewestFirst() {
        let ordered = P.notSubscriptionsOrdered([
            Self.dismissed("Gamma", .noBillingEvidence, newest: T.date(2026, 6, 1)),
            Self.dismissed("Alpha", .usage, newest: T.date(2026, 9, 1)),
            Self.dismissed("Zeta", .oneOff, newest: T.date(2026, 1, 1)),
            Self.dismissed("Beta", .usage, newest: T.date(2026, 11, 1)),
            Self.dismissed("Delta", .ended, newest: T.date(2026, 10, 1)),
            Self.dismissed("Epsilon", .refunded, newest: T.date(2026, 2, 1))
        ])
        #expect(ordered.map(\.merchant.name) == ["Beta", "Alpha", "Zeta", "Delta", "Gamma", "Epsilon"])
        #expect(P.notSubscriptionsOrdered([]).isEmpty)
    }

    @Test func dismissedRowsPutTheReasonWhereTheCategoryGoes() {
        let one = Self.dismissed("Alpha", .oneOff, newest: T.date(2026, 12, 1))
        #expect(P.dismissedMeta(one, now: Self.now, locale: Self.locale)
                == P.MetaLine(category: "One-off", info: "1 Dec", warning: nil))
        let many = Self.dismissed("Beta", .usage, newest: T.date(2026, 12, 2),
                                  evidence: [Self.mail(T.date(2026, 11, 1), id: "b2"), Self.mail(T.date(2025, 3, 1), id: "b3")])
        #expect(P.dismissedMeta(many, now: Self.now, locale: Self.locale)
                == P.MetaLine(category: "Usage-based", info: "3 emails", warning: nil))
        let ended = Self.dismissed("Gamma", .ended, newest: T.date(2025, 4, 9))
        #expect(P.dismissedMeta(ended, now: Self.now, locale: Self.locale)
                == P.MetaLine(category: "No charges", info: "Ended · 1 email", warning: nil))
        let refunded = Self.dismissed("Delta", .refunded, newest: T.date(2026, 12, 1))
        #expect(P.dismissedMeta(refunded, now: Self.now, locale: Self.locale).info == "Refunded · 1 email")
        let notice = Self.dismissed("Eta", .noBillingEvidence, newest: T.date(2026, 12, 1))
        #expect(P.dismissedMeta(notice, now: Self.now, locale: Self.locale).category == "No charges")
    }

    @Test func addAnywayFillsInWhatTheEmailsSay() {
        let merchant = MerchantIdentity(name: "Alpha Rides", key: "alpha rides", domain: "alpharides.example")
        let item = DismissedMerchant(merchant: merchant, reason: .usage, basis: "Synthetic.", evidence: [
            Self.mail(T.date(2026, 11, 2), id: "a1", amount: Decimal(string: "7.40"), merchant: merchant),
            Self.mail(T.date(2026, 11, 20), id: "a2", amount: Decimal(string: "12.90"), merchant: merchant),
            Self.mail(T.date(2026, 11, 25), id: "a3", kind: .other, amount: nil, merchant: merchant)
        ])
        let prefill = P.prefill(item)
        #expect(prefill.name == "Alpha Rides")
        #expect(prefill.website == "alpharides.example")
        #expect(prefill.price == Decimal(string: "12.90"))
        #expect(prefill.currency == "EUR")
        #expect(prefill.cycle == nil)
        #expect(prefill.requiresCycleSelection)
        #expect(prefill.anchorDate == nil)
        #expect(P.warning(prefill) == "Choose how often")

        let noPrice = DismissedMerchant(merchant: T.merchant, reason: .noBillingEvidence, basis: "",
                                        evidence: [Self.mail(T.date(2026, 11, 1), id: "n", kind: .other, amount: nil)])
        #expect(P.prefill(noPrice).price == nil)
        #expect(P.warning(P.prefill(noPrice)) == "No price found")
    }

    @Test func theFooterSaysHowManyMessagesWereNotRead() {
        #expect(P.footer(.init(state: .scanning, skipped: 2)) == "Keeps reading until you quit Obolo · 2 not read")
        #expect(P.footer(.init(state: .scanning, skipped: 1, skippedAccounts: 1))
            == "Keeps reading until you quit Obolo · 1 not read")
        // No "matched" count: only what could not be read follows.
        #expect(P.footer(.init(state: .finished, checked: 141, inferred: 23, skipped: 3, elapsed: 742, skippedAccounts: 2))
            == "141 emails · 12 min · 3 not read")
        #expect(P.footer(.init(state: .incomplete, skipped: 4)) == "No emails read · 4 not read")
        // None skipped: nothing added.
        #expect(P.footer(.init(state: .finished, checked: 141, elapsed: 742)) == "141 emails · 12 min")
    }
}
