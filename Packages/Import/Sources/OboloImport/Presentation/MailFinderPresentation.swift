import Foundation
import OboloCore

/// Every word, number and decision the Import screen shows, worked out from
/// the finder's data with no view or AppKit involved, so tests can check each one with
/// synthetic candidates. Dates are calendar days in GMT, as the ledger stores them.
public enum MailFinderPresentation {
    /// Months in a row's payment strip.
    public static let monthsShown = 24
    /// Evidence rows shown before the expand button.
    public static let mailsShown = 4
    /// Ticks in the scan's progress bar.
    public static let tickCount = 60

    /// The ledger's days, in GMT.
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    // MARK: - Dates

    /// "14 Dec 2026": the day format the scanner has always used.
    public static func day(_ date: Date, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: .gmt))
    }

    /// "14 Dec" within the year of `now`, else "3 Mar 2027".
    public static func shortDay(_ date: Date, now: Date, locale: Locale = .current) -> String {
        let calendar = calendar
        guard calendar.component(.year, from: date) == calendar.component(.year, from: now) else { return day(date, locale: locale) }
        var style = Date.FormatStyle(locale: locale, timeZone: .gmt).day().month(.abbreviated)
        style.calendar = calendar
        return date.formatted(style)
    }

    private static func monthYear(_ date: Date, locale: Locale) -> String {
        var style = Date.FormatStyle(locale: locale, timeZone: .gmt).month(.abbreviated).year()
        style.calendar = calendar
        return date.formatted(style)
    }

    // MARK: - Library

    /// Library rows that look like the candidate: the same name, or the same merchant by the
    /// resolver's rules. A website can be shared by several products, so it only orders the
    /// matches, it never makes one.
    public static func libraryMatches(_ candidate: SubscriptionCandidate, in library: [Subscription]) -> [Subscription] {
        func folded(_ name: String) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
        let names = Set([candidate.prefill.name, candidate.merchant.name, candidate.product].compactMap { $0 }.map(folded))
        let domain = Subscription.normalizedDomain(candidate.merchant.domain)
        return library.filter { subscription in
            names.contains(folded(subscription.name)) ||
                MerchantResolver.isSame(candidate.merchant, MerchantResolver.identity(named: subscription.name, sender: ""))
        }.sorted {
            let firstMatchesDomain = domain != nil && $0.effectiveDomain == domain
            let secondMatchesDomain = domain != nil && $1.effectiveDomain == domain
            if firstMatchesDomain != secondMatchesDomain { return firstMatchesDomain }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// A candidate that matches rows already in the library.
    public struct LibraryMatch: Identifiable, Sendable {
        public let candidate: SubscriptionCandidate
        public let matches: [Subscription]
        public var id: String { candidate.id }
    }

    public struct Groups: Sendable {
        /// Suggestions to add, in the ledger's order.
        public var main: [SubscriptionCandidate]
        /// Suggestions that match a library row added before this window.
        public var inLibrary: [LibraryMatch]
    }

    /// Splits the suggestions into the main list and "Already in Obolo". A row added from this
    /// window stays in the main list as Added, even when the scan later gives it a new id:
    /// a candidate whose only matches are rows added here counts as added.
    public static func groups(_ candidates: [SubscriptionCandidate], library: [Subscription],
                       addedHere: Set<Subscription.ID>) -> Groups {
        var groups = Groups(main: [], inLibrary: [])
        for candidate in candidates {
            let matches = libraryMatches(candidate, in: library)
            if matches.isEmpty || matches.allSatisfy({ addedHere.contains($0.id) }) {
                groups.main.append(candidate)
            } else {
                groups.inLibrary.append(LibraryMatch(candidate: candidate, matches: matches.filter { !addedHere.contains($0.id) }))
            }
        }
        return groups
    }

    /// The library row this window added for `candidate`, by candidate id or, after the
    /// scan renamed the candidate, by a match among the rows added here. Nil once that row
    /// is no longer in the library (deleted in the main window): the suggestion is open again.
    public static func addedSubscription(for candidate: SubscriptionCandidate, added: [String: Subscription.ID],
                                  library: [Subscription]) -> Subscription.ID? {
        let stored = Set(library.map(\.id))
        if let id = added[candidate.id], stored.contains(id) { return id }
        let addedHere = Set(added.values).intersection(stored)
        let matches = libraryMatches(candidate, in: library)
        guard !matches.isEmpty, matches.allSatisfy({ addedHere.contains($0.id) }) else { return nil }
        return matches.first?.id
    }

    // MARK: - Adding

    public enum RowAction: Equatable, Sendable {
        /// Opens the New subscription sheet over Import, prefilled.
        case add
        case added
    }

    public static func action(isAdded: Bool) -> RowAction { isAdded ? .added : .add }

    /// An Add whose New subscription sheet is open over Import: the suggestion it was opened
    /// for and the sheet it opened.
    public struct PendingAdd: Equatable, Sendable {
        public let candidateID: String
        /// The sheet's identity, to tell its closing from any other sheet's.
        public let sheetID: UUID
    }

    /// What a sheet event means for the suggestion whose Add opened a sheet.
    public enum AddOutcome: Equatable, Sendable {
        /// The sheet stored a row for the suggestion: the row shows ✓ Added.
        case added(candidateID: String, subscription: Subscription.ID)
        /// The sheet closed without storing anything (Cancel): the row stays as it was.
        case cancelled
        /// Some other sheet: nothing to do for the pending Add.
        case unrelated
    }

    /// The sheet `sheetID` stored `saved`: the suggestion's row when it is the pending Add's sheet.
    public static func outcome(of pending: PendingAdd?, savedBy sheetID: UUID, saved: Subscription.ID) -> AddOutcome {
        guard let pending, pending.sheetID == sheetID else { return .unrelated }
        return .added(candidateID: pending.candidateID, subscription: saved)
    }

    /// The open sheet changed to `openSheet`: a pending Add whose sheet is gone without a save
    /// was cancelled. A save is reported before its sheet closes, so it never reaches here.
    public static func outcome(of pending: PendingAdd?, openSheet: UUID?) -> AddOutcome {
        guard let pending, openSheet != pending.sheetID else { return .unrelated }
        return .cancelled
    }

    /// Suggestions still needing a look before they are confirmed: the header's "to check".
    public static func toCheck(_ candidates: [SubscriptionCandidate], isAdded: (SubscriptionCandidate) -> Bool) -> Int {
        candidates.filter { !isAdded($0) && warning($0) != nil }.count
    }

    // MARK: - Rows

    /// The mono line under a row's name: status and the most useful fact, then, apart and in
    /// the warning colour, what needs checking.
    public struct LabelLine: Equatable, Sendable {
        public var info: String
        public var warning: String?
        public var accessibility: String { [info, warning].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") }
    }

    public static func labelLine(_ candidate: SubscriptionCandidate, now: Date, locale: Locale = .current) -> LabelLine {
        var info: [String] = []
        if let via = MerchantResolver.intermediaryName(of: candidate.merchant) { info.append("Paid via \(via)") }
        switch candidate.status {
        case .active:
            if let next = candidate.nextCharge { info.append("Next \(shortDay(next, now: now, locale: locale))") }
        case .trial:
            info.append(candidate.nextCharge.map { "Trial · ends \(shortDay($0, now: now, locale: locale))" } ?? "Trial")
        case .cancelledWithAccess:
            info.append(candidate.accessEnds.map { "Cancelled · access until \(day($0, locale: locale))" } ?? "Cancelled")
        case .paymentProblem:
            info.append("Payment problem")
        }
        return LabelLine(info: info.joined(separator: " · "), warning: warning(candidate))
    }

    /// What a suggestion still needs, most important first: what to check of its terms, then
    /// a guessed date, joined ("Check the price · The date is a guess").
    public static func warning(_ candidate: SubscriptionCandidate) -> String? {
        let terms: String? = if candidate.price == nil { "No price found" }
            else if candidate.cycle == nil { "Choose how often" }
            else if candidate.priceVaries { "Price varies" }
            else if candidate.confidence == .review { "Check the price" }
            else { nil }
        let parts = [terms, dateIsGuess(candidate.evidence) ? dateGuess : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public static let dateGuess = "The date is a guess"

    /// The payment dates rest only on files whose date is a guess (no date in the PDF): every
    /// payment behind it, or with none every message, is such a file. One payment from Mail or
    /// from a dated PDF makes the dates real.
    public static func dateIsGuess(_ evidence: [MailEvidence]) -> Bool {
        let payments = evidence.filter { [.charge, .upcomingCharge, .paymentFailed, .refund].contains($0.kind) }
        let basis = payments.isEmpty ? evidence : payments
        return !basis.isEmpty && basis.allSatisfy { $0.file?.dateIsGuess == true }
    }

    /// The New subscription sheet's prefill for a suggestion: the ledger's, except that a
    /// guessed date sets no day. First payment stays empty, the price starts undated, and
    /// only a next payment a message stated is kept. A sheet opened from Import is the plain
    /// sheet, with no note under a field: the first payment's date is never marked as
    /// suggested from the purchase email.
    public static func prefill(_ candidate: SubscriptionCandidate) -> SubscriptionFormPrefill {
        var prefill = candidate.prefill
        prefill.usesPurchaseEmailDate = false
        guard dateIsGuess(candidate.evidence) else { return prefill }
        prefill.anchorDate = nil
        prefill.priceTimeline = []
        if !candidate.evidence.contains(where: { $0.nextChargeDate != nil }) { prefill.nextRenewalDate = nil }
        return prefill
    }

    public struct PriceText: Equatable, Sendable {
        /// An estimate: the price needs checking or varies, and is written with a leading "~".
        public var flagged: Bool
        public var amount: String
        public var suffix: String
        public var accessibility: String
        /// The amount as the row writes it: "~349,89 €" for an estimate.
        public var text: String { flagged ? "~" + amount : amount }
    }

    public static func price(_ candidate: SubscriptionCandidate, locale: Locale = .current) -> PriceText {
        let suffix = candidate.cycle?.shortPerUnitSuffix ?? ""
        guard let price = candidate.price, let currency = candidate.currency else {
            return PriceText(flagged: false, amount: "–", suffix: suffix, accessibility: "No price")
        }
        let amount = MoneyFormatting.amount(price, currency: currency, locale: locale)
        let flagged = candidate.priceVaries || candidate.confidence == .review
        let spoken = [flagged ? "About" : nil, amount, candidate.cycle.map { $0.perUnitSuffix.replacingOccurrences(of: "/ ", with: "per ") }]
            .compactMap { $0 }.joined(separator: " ")
        return PriceText(flagged: flagged, amount: amount, suffix: suffix, accessibility: spoken)
    }

    /// The name, and the product when it says something the name does not.
    public static func title(_ candidate: SubscriptionCandidate) -> (name: String, product: String?) {
        let name = candidate.prefill.name ?? candidate.merchant.name
        guard let product = candidate.product, product.localizedCaseInsensitiveCompare(name) != .orderedSame else { return (name, nil) }
        return (name, product)
    }

    // MARK: - Paying since

    /// "Paying since 3 Nov 2025", and when the add dialog will track from a later payment,
    /// "· billed on the current day since 30 Nov 2025", so its first payment is no surprise.
    /// Nil without a first charge.
    public static func payingSince(firstCharge: Date?, anchor: BillingDay?, locale: Locale = .current) -> String? {
        guard let firstCharge else { return nil }
        let since = "Paying since \(day(firstCharge, locale: locale))"
        guard let anchor, anchor != BillingDay(firstCharge, calendar: calendar),
              let anchored = calendar.date(from: DateComponents(year: anchor.year, month: anchor.month, day: anchor.day))
        else { return since }
        return "\(since) · billed on the current day since \(day(anchored, locale: locale))"
    }

    /// The line for a suggestion, against the first payment its add dialog is filled with.
    /// None when the dates are a guess.
    public static func payingSince(_ candidate: SubscriptionCandidate, locale: Locale = .current) -> String? {
        guard !dateIsGuess(candidate.evidence) else { return nil }
        return payingSince(firstCharge: candidate.firstCharge, anchor: candidate.prefill.anchorDate, locale: locale)
    }

    // MARK: - Month strip

    public struct MonthStrip: Equatable, Sendable {
        /// Oldest first: true where a payment fell in that month.
        public var paid: [Bool]
        public var range: String
        public var accessibility: String
    }

    /// The 24 months up to `now`'s month, marking months with a payment (`.charge` evidence).
    public static func monthStrip(_ evidence: [MailEvidence], now: Date, locale: Locale = .current) -> MonthStrip {
        let calendar = calendar
        let last = calendar.dateInterval(of: .month, for: now)?.start ?? calendar.startOfDay(for: now)
        let first = calendar.date(byAdding: .month, value: -(monthsShown - 1), to: last) ?? last
        var paid = Array(repeating: false, count: monthsShown)
        for item in evidence where item.kind == .charge {
            guard let monthStart = calendar.dateInterval(of: .month, for: item.date)?.start,
                  let month = calendar.dateComponents([.month], from: first, to: monthStart).month else { continue }
            if paid.indices.contains(month) { paid[month] = true }
        }
        let count = paid.filter { $0 }.count
        let months = count == 1 ? "1 month" : "\(count) months"
        return MonthStrip(paid: paid, range: "\(monthYear(first, locale: locale)) – \(monthYear(last, locale: locale))",
                          accessibility: "Payments in \(months) of the last \(monthsShown)")
    }

    // MARK: - Mail list

    public struct MailLine: Identifiable, Sendable {
        public let id: String
        public let date: String
        public let kind: String
        let isPayment: Bool
        /// Price changes, failures and refunds: shown in the warning colour.
        public let notable: Bool
        public let subject: String
        public let amount: String?
        /// Matched to similar emails from the sender rather than opened.
        public let inferred: Bool
        /// Introductory price, next charge, access until, how it was found.
        public let details: [String]
        public let excerpt: String
        /// What the row's pill opens; nil: no pill.
        public let link: SourceLink?
        /// The sender and the full day, for the popover of what Obolo kept.
        public var sender = ""
        public var fullDate = ""
        public var isFile = false

        /// The pill: "Open" for a file (its default app), "View" for an email.
        public var linkTitle: String { isFile ? "Open" : "View" }
        /// The file chosen this session, or the message in Gmail.
        public var sourceURL: URL? {
            switch link {
            case .file(let url), .gmail(let url): url
            case .kept, nil: nil
            }
        }
    }

    /// How a source row's pill opens its source.
    public enum SourceLink: Equatable, Sendable {
        /// OPEN ↗: a file chosen this session, in its default app.
        case file(URL)
        /// VIEW ↗: the message in Gmail, in the default browser.
        case gmail(URL)
        /// VIEW ↗: a popover with what Obolo kept of the message.
        case kept
    }

    /// Whether a scan id is the message's own Message-ID. Without one, IMAP gives a digest
    /// ("nomsgid-…", `IMAPEnvelope.scanID`) and Apple Mail a local id ("local-…"); a file's
    /// id starts "file:".
    public static func hasMessageID(_ id: String) -> Bool {
        !id.isEmpty && !["nomsgid-", "local-", "file:"].contains { id.hasPrefix($0) }
    }

    /// The pill of one source: a file chosen this session opens; an email with a Message-ID
    /// opens in Gmail when `gmailAccount(for:in:)` names the account holding it, else shows
    /// what Obolo kept; anything else has none.
    public static func sourceLink(_ item: MailEvidence, gmailLinks: GmailLinks) -> SourceLink? {
        if item.file != nil { return item.sourceURL.map(SourceLink.file) }
        guard hasMessageID(item.messageID) else { return nil }
        if let account = gmailAccount(for: item.messageID, in: gmailLinks),
           let url = gmailMessageURL(account: account, messageID: item.messageID) {
            return .gmail(url)
        }
        return .kept
    }

    /// What VIEW ↗ needs to open an email in the Gmail account it was read from.
    public struct GmailLinks: Equatable, Sendable {
        /// Message-ID → the index of the account it was read from (`MailFinder.messageAccounts`).
        public var messageAccounts: [String: Int] = [:]
        /// Per account read, in order: its address when it is Gmail, else nil
        /// (`gmailAddress`). A removed account's placeholder is nil.
        public var gmailAccounts: [String?] = []
        /// For a message with no record (results kept by an earlier build):
        /// `certainGmailAccount`, the one Gmail account that holds every email.
        public var fallback: String? = nil

        /// No email opens in Gmail: a demo, or nothing read.
        public static let none = GmailLinks()
    }

    /// The accounts read (`addresses`, in the scan's order, as `messageAccounts` counts them)
    /// and the record of which account each message was read from, made ready for VIEW ↗.
    public static func gmailLinks(addresses: [String], messageAccounts: [String: Int],
                           saved: [SavedEmailAccount]) -> GmailLinks {
        GmailLinks(messageAccounts: messageAccounts,
                   gmailAccounts: addresses.map { gmailAddress($0, saved: saved) },
                   fallback: certainGmailAccount(addresses: addresses, saved: saved))
    }

    /// The Gmail account to open one message in, or nil to show what Obolo kept. A message
    /// whose account is recorded opens there only when that account is Gmail; the record is
    /// never overridden by the fallback, so a message read from iCloud never opens in Gmail.
    /// A message with no record opens only where every email certainly is.
    public static func gmailAccount(for messageID: String, in links: GmailLinks) -> String? {
        guard hasMessageID(messageID) else { return nil }
        guard let index = links.messageAccounts[messageID] else { return links.fallback }
        return links.gmailAccounts.indices.contains(index) ? links.gmailAccounts[index] : nil
    }

    /// `address` when it is a Gmail account (Google Workspace too) by its saved provider, the
    /// known table, or its saved IMAP host, and a real address (not the placeholder of a
    /// removed account). Nil otherwise.
    public static func gmailAddress(_ address: String, saved: [SavedEmailAccount]) -> String? {
        guard address != EmailSetupPresentation.forgottenAccount, EmailProviders.isValidAddress(address) else { return nil }
        let account = saved.first { $0.id == SavedEmailAccount.id(for: address) }
        let provider = sourceProvider(address: address, saved: account?.providerID)
        let google = provider == .gmail || provider == .googleWorkspace
            || account?.host.lowercased() == EmailProvider.gmail.host
        return google ? address : nil
    }

    /// The one Gmail account that certainly holds every email in the results: exactly one
    /// email account was read and it is Gmail (`gmailAddress`). Nil otherwise. What a message
    /// with no record of its account falls back to.
    public static func certainGmailAccount(addresses: [String], saved: [SavedEmailAccount]) -> String? {
        guard addresses.count == 1, let address = addresses.first else { return nil }
        return gmailAddress(address, saved: saved)
    }

    /// The message in Gmail's web app, in `account`, found by its Message-ID:
    /// "https://mail.google.com/mail/?authuser=you@gmail.com#search/rfc822msgid%3Aabc%40mail.example".
    /// Uses `?authuser=` rather than `/mail/u/<email>/` (which expects a numeric session slot
    /// and can return Temporary Error 404). Angle brackets are stripped; everything but
    /// unreserved characters is percent-encoded in the search term.
    public static func gmailMessageURL(account: String, messageID: String) -> URL? {
        var id = messageID.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.hasPrefix("<") { id.removeFirst() }
        if id.hasSuffix(">") { id.removeLast() }
        var queryValueAllowed = CharacterSet.urlQueryAllowed
        queryValueAllowed.remove(charactersIn: "/?#%&+=")
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard !id.isEmpty, let user = account.addingPercentEncoding(withAllowedCharacters: queryValueAllowed),
              let search = id.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        return URL(string: "https://mail.google.com/mail/?authuser=\(user)#search/rfc822msgid%3A\(search)")
    }

    /// The popover of what Obolo kept of an email.
    public struct KeptMessage: Equatable, Sendable {
        public let subject: String
        public let sender: String
        public let date: String
        /// "Monthly · Next charge 29 Nov 2026 · Pro"; nil with none.
        public let facts: String?
        /// The excerpt in quotes; nil with none.
        public let excerpt: String?
    }

    public static func keptMessage(_ line: MailLine) -> KeptMessage {
        KeptMessage(subject: line.subject, sender: line.sender, date: line.fullDate,
                    facts: line.details.isEmpty ? nil : line.details.joined(separator: " · "),
                    excerpt: line.excerpt.isEmpty ? nil : "“\(line.excerpt)”")
    }

    /// The evidence, newest first. `gmailLinks`: see `sourceLink`.
    public static func mailLines(_ evidence: [MailEvidence], now: Date, locale: Locale = .current,
                          gmailLinks: GmailLinks = .none) -> [MailLine] {
        evidence.sorted { $0.date > $1.date }.map { item in
            var details: [String] = []
            if item.isIntroductoryAmount { details.append("Introductory price") }
            if let cycle = item.statedCycle { details.append(cycle.displayName) }
            if let next = item.nextChargeDate { details.append("Next charge \(day(next, locale: locale))") }
            if let ends = item.accessEnds { details.append("Access until \(day(ends, locale: locale))") }
            if let product = item.product { details.append(product) }
            if item.certainty == .inferred { details.append("Not opened · matched to similar emails from this sender") }
            let amount = item.amount.flatMap { amount in item.currency.map { MoneyFormatting.amount(amount, currency: $0, locale: locale) } }
            let file = item.file
            return MailLine(id: item.id, date: shortDay(item.date, now: now, locale: locale),
                            kind: file.map { fileKind(item, source: $0) } ?? kind(item),
                            isPayment: item.kind == .charge,
                            notable: [.priceChange, .paymentFailed, .refund].contains(item.kind),
                            subject: file.map(fileTitle) ?? (item.subject.isEmpty ? "(no subject)" : item.subject), amount: amount,
                            inferred: item.certainty == .inferred, details: details, excerpt: item.excerpt,
                            link: sourceLink(item, gmailLinks: gmailLinks), sender: item.sender,
                            fullDate: day(item.date, locale: locale), isFile: file != nil)
        }
    }

    public static func kind(_ item: MailEvidence) -> String {
        let kind = eventName(item.kind)
        return channel(item.channel).map { "\(kind) · via \($0)" } ?? kind
    }

    /// "Payment", "Price change": what the evidence records.
    public static func eventName(_ kind: MailEvidence.Kind) -> String {
        switch kind {
        case .charge: "Payment"
        case .upcomingCharge: "Upcoming charge"
        case .started: "Started"
        case .cancelled: "Cancelled"
        case .ended: "Ended"
        case .paymentFailed: "Payment problem"
        case .refund: "Refund"
        case .priceChange: "Price change"
        case .authorization: "Payment authorization"
        case .other: "Other notice"
        }
    }

    public static func channel(_ channel: MailEvidence.Channel) -> String? {
        switch channel {
        case .direct: nil
        case .payPal: "PayPal"
        case .googlePlay: "Google Play"
        case .appStore: "App Store"
        case .processor: "payment processor"
        }
    }

    /// "Show 3 more" under an opened row's sources.
    public static func moreMails(_ total: Int) -> String? {
        showMore(total: total, shown: mailsShown)
    }

    /// One file can contain many payments. Describe the rows the button will reveal.
    public static func moreEvidence(_ lines: [MailLine]) -> (title: String, accessibilityLabel: String)? {
        guard let title = moreMails(lines.count) else { return nil }
        let hidden = lines.dropFirst(mailsShown)
        let noun: String
        if hidden.allSatisfy(\.isPayment) {
            noun = hidden.count == 1 ? "payment" : "payments"
        } else {
            noun = hidden.count == 1 ? "entry" : "entries"
        }
        return (title, "\(title) \(noun)")
    }

    /// "Show N more" under a list cut to its first `shown` items; nil when nothing is hidden.
    public static func showMore(total: Int, shown: Int) -> String? {
        let more = total - shown
        guard more > 0 else { return nil }
        return "Show \(more) more"
    }

    public static func emails(_ count: Int) -> String { count == 1 ? "1 email" : "\(count) emails" }

    /// What a row rests on, counted: "1 email", "2 files", "2 emails and 1 file". Every count
    /// of sources goes through here.
    public static func sources(emails: Int, files: Int) -> String {
        let file = files == 1 ? "1 file" : "\(files) files"
        switch (emails, files) {
        case (_, 0): return Self.emails(emails)
        case (0, _): return file
        default: return "\(Self.emails(emails)) and \(file)"
        }
    }

    /// The messages and files behind `evidence`, each counted once. Every row read from the
    /// same CSV file shares its base file key so one CSV counts as 1 file.
    public static func sources(_ evidence: [MailEvidence]) -> String {
        let ids = Dictionary(
            evidence.map { (ImportFileReader.baseKey(of: $0.messageID), $0.file != nil) },
            uniquingKeysWith: { a, _ in a }
        )
        let files = ids.values.filter { $0 }.count
        return sources(emails: ids.count - files, files: files)
    }

    /// The plural noun for what is behind a row, for hints: "emails", "files", "emails and files".
    public static func sourceNoun(_ evidence: [MailEvidence]) -> String {
        let files = evidence.contains { $0.file != nil }, emails = evidence.contains { $0.file == nil }
        return files ? (emails ? "emails and files" : "files") : "emails"
    }
}
