import Foundation
import OboloCore

/// Every word, number and decision the Import screen shows, worked out from
/// the finder's data with no view or AppKit involved, so tests can check each one with
/// synthetic candidates. Dates are calendar days in GMT, as the ledger stores them.
enum MailFinderPresentation {
    /// Months in a row's payment strip.
    static let monthsShown = 24
    /// Emails an opened row lists before "Show N more emails".
    static let mailsShown = 4
    /// Ticks in the scan's progress bar.
    static let tickCount = 60

    /// The ledger's days, in GMT.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    // MARK: - Dates

    /// "14 Dec 2026": the day format the scanner has always used.
    static func day(_ date: Date, locale: Locale = .current) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: .gmt))
    }

    /// "14 Dec" within the year of `now`, else "3 Mar 2027".
    static func shortDay(_ date: Date, now: Date, locale: Locale = .current) -> String {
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
    static func libraryMatches(_ candidate: SubscriptionCandidate, in library: [Subscription]) -> [Subscription] {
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
    struct LibraryMatch: Identifiable, Sendable {
        let candidate: SubscriptionCandidate
        let matches: [Subscription]
        var id: String { candidate.id }
    }

    struct Groups: Sendable {
        /// Suggestions to add, in the ledger's order.
        var main: [SubscriptionCandidate]
        /// Suggestions that match a library row added before this window.
        var inLibrary: [LibraryMatch]
    }

    /// Splits the suggestions into the main list and "Already in Obolo". A row added from this
    /// window stays in the main list as Added, even when the scan later gives it a new id:
    /// a candidate whose only matches are rows added here counts as added.
    static func groups(_ candidates: [SubscriptionCandidate], library: [Subscription],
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
    static func addedSubscription(for candidate: SubscriptionCandidate, added: [String: Subscription.ID],
                                  library: [Subscription]) -> Subscription.ID? {
        let stored = Set(library.map(\.id))
        if let id = added[candidate.id], stored.contains(id) { return id }
        let addedHere = Set(added.values).intersection(stored)
        let matches = libraryMatches(candidate, in: library)
        guard !matches.isEmpty, matches.allSatisfy({ addedHere.contains($0.id) }) else { return nil }
        return matches.first?.id
    }

    // MARK: - Adding

    enum RowAction: Equatable, Sendable {
        /// Opens the New subscription sheet over Import, prefilled.
        case add
        case added
    }

    static func action(isAdded: Bool) -> RowAction { isAdded ? .added : .add }

    /// An Add whose New subscription sheet is open over Import: the suggestion it was opened
    /// for and the sheet it opened.
    struct PendingAdd: Equatable, Sendable {
        let candidateID: String
        /// The sheet's identity, to tell its closing from any other sheet's.
        let sheetID: UUID
    }

    /// What a sheet event means for the suggestion whose Add opened a sheet.
    enum AddOutcome: Equatable, Sendable {
        /// The sheet stored a row for the suggestion: the row shows ✓ Added.
        case added(candidateID: String, subscription: Subscription.ID)
        /// The sheet closed without storing anything (Cancel): the row stays as it was.
        case cancelled
        /// Some other sheet: nothing to do for the pending Add.
        case unrelated
    }

    /// The sheet `sheetID` stored `saved`: the suggestion's row when it is the pending Add's sheet.
    static func outcome(of pending: PendingAdd?, savedBy sheetID: UUID, saved: Subscription.ID) -> AddOutcome {
        guard let pending, pending.sheetID == sheetID else { return .unrelated }
        return .added(candidateID: pending.candidateID, subscription: saved)
    }

    /// The open sheet changed to `openSheet`: a pending Add whose sheet is gone without a save
    /// was cancelled. A save is reported before its sheet closes, so it never reaches here.
    static func outcome(of pending: PendingAdd?, openSheet: UUID?) -> AddOutcome {
        guard let pending, openSheet != pending.sheetID else { return .unrelated }
        return .cancelled
    }

    /// Suggestions still needing a look before they are confirmed: the header's "to check".
    static func toCheck(_ candidates: [SubscriptionCandidate], isAdded: (SubscriptionCandidate) -> Bool) -> Int {
        candidates.filter { !isAdded($0) && warning($0) != nil }.count
    }

    // MARK: - Rows

    /// The mono line under a row's name: status and the most useful fact, then, apart and in
    /// the warning colour, what needs checking.
    struct LabelLine: Equatable, Sendable {
        var info: String
        var warning: String?
        var accessibility: String { [info, warning].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") }
    }

    static func labelLine(_ candidate: SubscriptionCandidate, now: Date, locale: Locale = .current) -> LabelLine {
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
    static func warning(_ candidate: SubscriptionCandidate) -> String? {
        let terms: String? = if candidate.price == nil { "No price found" }
            else if candidate.cycle == nil { "Choose how often" }
            else if candidate.priceVaries { "Price varies" }
            else if candidate.confidence == .review { "Check the price" }
            else { nil }
        let parts = [terms, dateIsGuess(candidate.evidence) ? dateGuess : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static let dateGuess = "The date is a guess"

    /// The payment dates rest only on files whose date is a guess (no date in the PDF): every
    /// payment behind it, or with none every message, is such a file. One payment from Mail or
    /// from a dated PDF makes the dates real.
    static func dateIsGuess(_ evidence: [MailEvidence]) -> Bool {
        let payments = evidence.filter { [.charge, .upcomingCharge, .paymentFailed, .refund].contains($0.kind) }
        let basis = payments.isEmpty ? evidence : payments
        return !basis.isEmpty && basis.allSatisfy { $0.file?.dateIsGuess == true }
    }

    /// The New subscription sheet's prefill for a suggestion: the ledger's, except that a
    /// guessed date sets no day. First payment stays empty, the price starts undated, and
    /// only a next payment a message stated is kept.
    static func prefill(_ candidate: SubscriptionCandidate) -> SubscriptionFormPrefill {
        var prefill = candidate.prefill
        guard dateIsGuess(candidate.evidence) else { return prefill }
        prefill.anchorDate = nil
        prefill.usesPurchaseEmailDate = false
        prefill.priceTimeline = []
        if !candidate.evidence.contains(where: { $0.nextChargeDate != nil }) { prefill.nextRenewalDate = nil }
        return prefill
    }

    struct PriceText: Equatable, Sendable {
        /// An estimate: the price needs checking or varies, and is written with a leading "~".
        var flagged: Bool
        var amount: String
        var suffix: String
        var accessibility: String
        /// The amount as the row writes it: "~349,89 €" for an estimate.
        var text: String { flagged ? "~" + amount : amount }
    }

    static func price(_ candidate: SubscriptionCandidate, locale: Locale = .current) -> PriceText {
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
    static func title(_ candidate: SubscriptionCandidate) -> (name: String, product: String?) {
        let name = candidate.prefill.name ?? candidate.merchant.name
        guard let product = candidate.product, product.localizedCaseInsensitiveCompare(name) != .orderedSame else { return (name, nil) }
        return (name, product)
    }

    // MARK: - Paying since

    /// "Paying since 3 Nov 2025", and when the add dialog will track from a later payment,
    /// "· billed on the current day since 30 Nov 2025", so its first payment is no surprise.
    /// Nil without a first charge.
    static func payingSince(firstCharge: Date?, anchor: BillingDay?, locale: Locale = .current) -> String? {
        guard let firstCharge else { return nil }
        let since = "Paying since \(day(firstCharge, locale: locale))"
        guard let anchor, anchor != BillingDay(firstCharge, calendar: calendar),
              let anchored = calendar.date(from: DateComponents(year: anchor.year, month: anchor.month, day: anchor.day))
        else { return since }
        return "\(since) · billed on the current day since \(day(anchored, locale: locale))"
    }

    /// The line for a suggestion, against the first payment its add dialog is filled with.
    /// None when the dates are a guess.
    static func payingSince(_ candidate: SubscriptionCandidate, locale: Locale = .current) -> String? {
        guard !dateIsGuess(candidate.evidence) else { return nil }
        return payingSince(firstCharge: candidate.firstCharge, anchor: candidate.prefill.anchorDate, locale: locale)
    }

    // MARK: - Month strip

    struct MonthStrip: Equatable, Sendable {
        /// Oldest first: true where a payment fell in that month.
        var paid: [Bool]
        var range: String
        var accessibility: String
    }

    /// The 24 months up to `now`'s month, marking months with a payment (`.charge` evidence).
    static func monthStrip(_ evidence: [MailEvidence], now: Date, locale: Locale = .current) -> MonthStrip {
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

    struct MailLine: Identifiable, Sendable {
        let id: String
        let date: String
        let kind: String
        /// Price changes, failures and refunds: shown in the warning colour.
        let notable: Bool
        let subject: String
        let amount: String?
        /// Matched to similar messages from the sender rather than opened.
        let inferred: Bool
        /// Introductory price, next charge, access until, how it was found.
        let details: [String]
        let excerpt: String
        /// Mail's message, or for a file chosen this session the file itself.
        let sourceURL: URL?
        /// "Open" for a file (its default app). An email has no link.
        var linkTitle = "View"
    }

    /// The evidence, newest first.
    static func mailLines(_ evidence: [MailEvidence], now: Date, locale: Locale = .current) -> [MailLine] {
        evidence.sorted { $0.date > $1.date }.map { item in
            var details: [String] = []
            if item.isIntroductoryAmount { details.append("Introductory price") }
            if let cycle = item.statedCycle { details.append(cycle.displayName) }
            if let next = item.nextChargeDate { details.append("Next charge \(day(next, locale: locale))") }
            if let ends = item.accessEnds { details.append("Access until \(day(ends, locale: locale))") }
            if let product = item.product { details.append(product) }
            if item.certainty == .inferred { details.append("Not opened · matched to similar messages from this sender") }
            let amount = item.amount.flatMap { amount in item.currency.map { MoneyFormatting.amount(amount, currency: $0, locale: locale) } }
            let file = item.file
            return MailLine(id: item.id, date: shortDay(item.date, now: now, locale: locale),
                            kind: file.map { fileKind(item, source: $0) } ?? kind(item),
                            notable: [.priceChange, .paymentFailed, .refund].contains(item.kind),
                            subject: file.map(fileTitle) ?? (item.subject.isEmpty ? "(no subject)" : item.subject), amount: amount,
                            inferred: item.certainty == .inferred, details: details, excerpt: item.excerpt,
                            // Email has no app link to open a message in: only a file opens.
                            sourceURL: file == nil ? nil : item.sourceURL,
                            linkTitle: file == nil ? "View" : "Open")
        }
    }

    static func kind(_ item: MailEvidence) -> String {
        let kind = eventName(item.kind)
        return channel(item.channel).map { "\(kind) · via \($0)" } ?? kind
    }

    /// "Payment", "Price change": what the evidence records.
    static func eventName(_ kind: MailEvidence.Kind) -> String {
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

    static func channel(_ channel: MailEvidence.Channel) -> String? {
        switch channel {
        case .direct: nil
        case .payPal: "PayPal"
        case .googlePlay: "Google Play"
        case .appStore: "App Store"
        case .processor: "payment processor"
        }
    }

    /// "Show 3 more" under an opened row's sources.
    static func moreMails(_ total: Int) -> String? {
        showMore(total: total, shown: mailsShown)
    }

    /// "Show N more" under a list cut to its first `shown` items; nil when nothing is hidden.
    static func showMore(total: Int, shown: Int) -> String? {
        let more = total - shown
        guard more > 0 else { return nil }
        return "Show \(more) more"
    }

    static func emails(_ count: Int) -> String { count == 1 ? "1 email" : "\(count) emails" }

    /// What a row rests on, counted: "1 email", "2 files", "2 emails and 1 file". Every count
    /// of sources goes through here.
    static func sources(emails: Int, files: Int) -> String {
        let file = files == 1 ? "1 file" : "\(files) files"
        switch (emails, files) {
        case (_, 0): return Self.emails(emails)
        case (0, _): return file
        default: return "\(Self.emails(emails)) and \(file)"
        }
    }

    /// The messages and files behind `evidence`, each counted once.
    static func sources(_ evidence: [MailEvidence]) -> String {
        let ids = Dictionary(evidence.map { ($0.messageID, $0.file != nil) }, uniquingKeysWith: { a, _ in a })
        let files = ids.values.filter { $0 }.count
        return sources(emails: ids.count - files, files: files)
    }

    /// The plural noun for what is behind a row, for hints: "emails", "files", "emails and files".
    static func sourceNoun(_ evidence: [MailEvidence]) -> String {
        let files = evidence.contains { $0.file != nil }, emails = evidence.contains { $0.file == nil }
        return files ? (emails ? "emails and files" : "files") : "emails"
    }

    // MARK: - Results list

    /// Where a suggestion stands: it sets the row's place in the list and its meta line.
    enum RowState: Int, Comparable, Sendable {
        /// Nothing to check: Add as it is.
        case ready
        /// Something needs a look first (`warning`).
        case check
        /// Saved from this window: "✓ Added".
        case added

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    static func rowState(_ candidate: SubscriptionCandidate, isAdded: Bool) -> RowState {
        if isAdded { return .added }
        return warning(candidate) == nil ? .ready : .check
    }

    /// Whether a row sorts with the added ones. One added since Import was opened keeps the
    /// place it had, so it is where the user left it when its sheet closes; it joins the
    /// added rows the next time Import is opened.
    static func sortsAsAdded(isAdded: Bool, addedThisVisit: Bool) -> Bool {
        isAdded && !addedThisVisit
    }

    /// The main list's order: ready to add, soonest next payment first and those with no
    /// next payment after them; then to check; then added. Otherwise the ledger's order holds.
    static func ordered(_ candidates: [SubscriptionCandidate],
                        isAdded: (SubscriptionCandidate) -> Bool) -> [SubscriptionCandidate] {
        let keyed = candidates.enumerated().map { (offset: $0.offset, candidate: $0.element,
                                                   state: rowState($0.element, isAdded: isAdded($0.element))) }
        return keyed.sorted { first, second in
            if first.state != second.state { return first.state < second.state }
            if first.state == .ready {
                switch (first.candidate.nextCharge, second.candidate.nextCharge) {
                case let (one?, two?) where one != two: return one < two
                case (.some, .none): return true
                case (.none, .some): return false
                default: break
                }
            }
            return first.offset < second.offset
        }.map(\.candidate)
    }

    /// The mono line under a row's name: the category when one is known (a stored row's),
    /// then the next payment and status, or, for a row to check, what to check in its place.
    struct MetaLine: Equatable, Sendable {
        var category: String?
        /// Status and next payment; empty on a row to check.
        var info: String
        /// What to check, in the warning colour.
        var warning: String?

        /// What follows the category marker: " · " between the parts.
        var trailing: String {
            [info.isEmpty ? nil : info, warning].compactMap { $0 }.joined(separator: " · ")
        }

        var accessibility: String {
            [category, info, warning].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    static func metaLine(_ candidate: SubscriptionCandidate, state: RowState, category: String? = nil,
                         now: Date, locale: Locale = .current) -> MetaLine {
        if state == .check { return MetaLine(category: category, info: "", warning: warning(candidate)) }
        return MetaLine(category: category, info: labelLine(candidate, now: now, locale: locale).info, warning: nil)
    }

    /// The message in Mail, opened by its RFC Message-ID (`message://%3C<id>%3E`). A
    /// message Mail gave no Message-ID has a scan id starting "local-", and no link.
    static func mailLink(messageID: String) -> URL? {
        guard !messageID.hasPrefix("local-") else { return nil }
        return MailSourceLink.appleMail(messageID: messageID, discoveredID: messageID)
    }

    // MARK: - Not subscriptions

    /// The three groups of "Not subscriptions". The ledger's five dismissal reasons fold into
    /// them: ended plans and refunds go under No charges, as nothing is being charged now.
    enum NotSubscriptionKind: Int, CaseIterable, Comparable, Sendable {
        case usage, oneOff, noCharges

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        var title: String {
            switch self {
            case .usage: "Usage-based"
            case .oneOff: "One-off"
            case .noCharges: "No charges"
            }
        }

        /// One line on why the group is not a subscription.
        var reason: String {
            switch self {
            case .usage: "Different amounts, no fixed rhythm"
            case .oneOff: "A single payment, no renewal terms"
            case .noCharges: "Notices, ended plans and refunds"
            }
        }
    }

    static func notSubscriptionKind(_ reason: DismissedMerchant.Reason) -> NotSubscriptionKind {
        switch reason {
        case .usage: .usage
        case .oneOff: .oneOff
        case .noBillingEvidence, .ended, .refunded: .noCharges
        }
    }

    /// Rows a "Not subscriptions" group shows before its "Show N more".
    static let notSubscriptionsShown = 2

    struct NotSubscriptionGroup: Identifiable, Sendable {
        let kind: NotSubscriptionKind
        /// Newest email first.
        let items: [DismissedMerchant]
        var id: NotSubscriptionKind { kind }
    }

    /// The dismissed merchants by group, in the groups' order, each newest email first.
    /// Empty groups are left out.
    static func notSubscriptionGroups(_ dismissed: [DismissedMerchant]) -> [NotSubscriptionGroup] {
        let newest = { (item: DismissedMerchant) in item.evidence.map(\.date).max() ?? .distantPast }
        return Dictionary(grouping: dismissed.enumerated(), by: { notSubscriptionKind($0.element.reason) })
            .map { kind, items in
                NotSubscriptionGroup(kind: kind, items: items.sorted {
                    let first = newest($0.element), second = newest($1.element)
                    return first != second ? first > second : $0.offset < $1.offset
                }.map(\.element))
            }
            .sorted { $0.kind < $1.kind }
    }

    /// A not-subscription row's mono line: "28 emails · last 2 Dec", "1 email · 1 Dec",
    /// with "Ended" or "Refunded" in front for the reasons No charges takes in.
    static func dismissedMeta(_ item: DismissedMerchant, now: Date, locale: Locale = .current) -> String {
        var parts: [String] = []
        switch item.reason {
        case .ended: parts.append("Ended")
        case .refunded: parts.append("Refunded")
        case .usage, .oneOff, .noBillingEvidence: break
        }
        let count = Set(item.evidence.map(\.messageID)).count
        parts.append(sources(item.evidence))
        if let newest = item.evidence.map(\.date).max() {
            let when = shortDay(newest, now: now, locale: locale)
            parts.append(count == 1 ? when : "last \(when)")
        }
        return parts.joined(separator: " · ")
    }

    /// "Add anyway": the name and website, and the newest payment's amount and stated cycle
    /// when there is one. With no cycle the sheet asks for one, as it does for a suggestion.
    static func prefill(_ item: DismissedMerchant) -> SubscriptionFormPrefill {
        let unknown = MerchantResolver.isUnknown(item.merchant)
        let newestCharge = item.evidence
            .filter { $0.kind == .charge && $0.amount != nil && $0.currency != nil }
            .max { $0.date < $1.date }
        let name = unknown ? (item.evidence.compactMap(\.product).first ?? item.merchant.name) : item.merchant.name
        var prefill = SubscriptionFormPrefill(name: name, price: newestCharge?.amount, currency: newestCharge?.currency,
                                              cycle: newestCharge?.statedCycle, website: unknown ? nil : item.merchant.domain)
        prefill.requiresCycleSelection = prefill.cycle == nil
        return prefill
    }

    /// What needs checking in the sheet "Add anyway" opens.
    static func warning(_ prefill: SubscriptionFormPrefill) -> String? {
        if prefill.price == nil { return "No price found" }
        if prefill.cycle == nil { return "Choose how often" }
        return nil
    }

    // MARK: - Found in

    /// The New subscription sheet's FOUND IN row, for an Add from Import: the newest email
    /// behind the row, and what to check.
    struct FoundIn: Equatable, Sendable {
        /// The newest email's subject.
        var subject: String
        /// "20 Jul 2026 · Email · 1 of 3 found", or "… · 1 email" for one.
        var source: String
        /// What needs checking, in the warning colour; nil when nothing does.
        var check: String?
        /// OPEN ↗ for a file chosen this session; nil for an email, which has nothing to open it in.
        var link: URL?
        var linkTitle = "View"
        /// "From email · 20 Jul": goes in front of the closed drawer's summary.
        var summary: String
    }

    static func foundIn(_ evidence: [MailEvidence], check: [String], now: Date, locale: Locale = .current) -> FoundIn? {
        guard let newest = evidence.max(by: { $0.date < $1.date }) else { return nil }
        let count = Set(evidence.map(\.messageID)).count
        let check = check.isEmpty ? nil : check.joined(separator: " · ")
        if let file = newest.file {
            // "20 Jul 2026 · File · 1 of 3 found", and OPEN while the file is still at hand.
            let found = count == 1 ? sources(emails: 0, files: 1) : "1 of \(count) found"
            return FoundIn(subject: file.name, source: "\(day(newest.date, locale: locale)) · File · \(found)", check: check,
                           link: newest.sourceURL, linkTitle: "Open",
                           summary: "From a file · \(shortDay(newest.date, now: now, locale: locale))")
        }
        let found = count == 1 ? sources(emails: 1, files: 0) : "1 of \(count) found"
        return FoundIn(subject: newest.subject.isEmpty ? "(no subject)" : newest.subject,
                       source: "\(day(newest.date, locale: locale)) · Email · \(found)",
                       check: check,
                       link: nil,
                       summary: "From email · \(shortDay(newest.date, now: now, locale: locale))")
    }

    static func foundIn(_ candidate: SubscriptionCandidate, now: Date, locale: Locale = .current) -> FoundIn? {
        foundIn(candidate.evidence, check: warning(candidate).map { [$0] } ?? [], now: now, locale: locale)
    }

    static func foundIn(_ item: DismissedMerchant, now: Date, locale: Locale = .current) -> FoundIn? {
        foundIn(item.evidence, check: warning(prefill(item)).map { [$0] } ?? [], now: now, locale: locale)
    }

    /// The closed More options drawer's summary. Without FOUND IN it is the sheet's own,
    /// `base`, unchanged. With it, the source goes in front, and the status is left out
    /// while it is the default, Active: "From email · 20 Jul · Remind 1 week". `reminder`
    /// is nil when the status has none (not billing).
    static func drawerSummary(_ base: String, status: Status, reminder: String?, foundIn: FoundIn?) -> String {
        guard let foundIn else { return base }
        return ([foundIn.summary, status == .active ? nil : status.displayName, reminder].compactMap { $0 })
            .joined(separator: " · ")
    }

    /// FOUND IN for the sheet Import's Add opened. It belongs to that one sheet.
    struct SheetFoundIn: Equatable, Sendable {
        let sheetID: UUID
        let foundIn: FoundIn
    }

    /// What is kept once the open sheet is `openSheet`: nothing after its sheet closed or
    /// another took its place.
    static func kept(_ foundIn: SheetFoundIn?, openSheet: UUID?) -> SheetFoundIn? {
        guard let foundIn, foundIn.sheetID == openSheet else { return nil }
        return foundIn
    }

    /// FOUND IN for the sheet `sheetID`, if Import's Add opened it.
    static func foundIn(_ kept: SheetFoundIn?, forSheet sheetID: UUID) -> FoundIn? {
        kept?.sheetID == sheetID ? kept?.foundIn : nil
    }

    // MARK: - Scan state

    enum ScanState: Equatable, Sendable {
        case scanning, finished, stopped, incomplete
    }

    /// What a running scan is doing, from its phase: the status line says it until the number
    /// of messages to read is known.
    enum ScanStep: Equatable, Sendable {
        case listing
        case headers(done: Int, of: Int)
        case reading
        /// Looking for each suggestion's series in older mail of its senders.
        case lookingBack(Int)
        /// Reading the rest of each suggestion's history.
        case completing
    }

    /// The screen Import shows for the finder's phase: the Start screen until a scan has
    /// begun, then the scan with its results, kept until a new scan starts. "Import from
    /// Mail…" lands on whichever this is, so a scan or results in memory are never lost.
    enum Screen: Equatable, Sendable { case start, results }

    /// `files`: files were read into the results. They stay on screen when a new scan could
    /// not reach Mail (back to `connect`); while Mail is being asked, the Start screen waits.
    static func screen(_ phase: MailFinder.Phase, files: Bool = false) -> Screen {
        switch phase {
        case .connect: files ? .results : .start
        case .connecting: .start
        case .scanning, .finished, .stopped, .incomplete: .results
        }
    }

    /// The finder's counts, copied out of it so the texts below stay pure.
    struct Progress: Equatable, Sendable {
        var state: ScanState
        /// Billing messages the searches found.
        var total = 0
        /// Messages read in full on this Mac.
        var checked = 0
        var inferred = 0
        /// Full reads planned; 0 until messages are being read.
        var planned = 0
        var remainingSeries = 0
        var skipped = 0
        var elapsed: TimeInterval = 0
        var modelAvailable = true
        var step: ScanStep = .listing
        /// Accounts read, and accounts whose folders Mail could not list.
        var accounts = 0
        var skippedAccounts = 0
        /// Files read into the results.
        var files = 0
        /// The results include a Mail scan; false for files on their own.
        var mail = true
        /// While chosen files are read: how far.
        var filesReading: FilesReading? = nil
    }

    /// A read of chosen files under way: files done of the files chosen.
    struct FilesReading: Equatable, Sendable {
        var done: Int
        var total: Int
    }

    /// How far a running scan is, 0 to 1; nil while the amount of work is unknown. The
    /// Import screen's tick bar, the bottom bar's chip and the Dock all show this one number.
    /// A read of files goes file by file.
    static func fraction(_ progress: Progress) -> Double? {
        if progress.state == .scanning, let reading = progress.filesReading {
            return reading.total > 0 ? min(1, Double(reading.done) / Double(reading.total)) : nil
        }
        guard progress.state == .scanning, progress.planned > 0 else { return nil }
        return min(1, Double(progress.checked) / Double(progress.planned))
    }

    /// Lit ticks out of `count`; nil while the amount of work is unknown.
    static func litTicks(_ progress: Progress, count: Int = tickCount) -> Int? {
        fraction(progress).map { Int(($0 * Double(count)).rounded(.down)) }
    }

    /// "62": the whole percent of `fraction`, never more than the ticks show.
    static func percent(_ progress: Progress) -> Int? {
        fraction(progress).map { Int(($0 * 100).rounded(.down)) }
    }

    // MARK: - Logos

    /// Logo fetches to ask for, in two queues: the suggestions on screen (the main list and
    /// "Already in Obolo") first, so the rows the user sees fill in first, then the dismissed
    /// merchants, which more mail often turns into suggestions.
    struct LogoRequests: Equatable, Sendable {
        var first: [String] = []
        var later: [String] = []
        var isEmpty: Bool { first.isEmpty && later.isEmpty }
    }

    /// Every real merchant website the scan has surfaced so far, once, in list order, leaving
    /// out `done` (fetched, failed or in flight). A domain both suggested and dismissed is a
    /// suggestion's. An unnamed merchant behind an intermediary has no website of its own.
    static func logoRequests(suggestions: [SubscriptionCandidate], dismissed: [DismissedMerchant],
                             done: Set<String> = []) -> LogoRequests {
        var seen = done
        var requests = LogoRequests()
        for domain in suggestions.compactMap({ logoDomain($0.merchant) }) where seen.insert(domain).inserted {
            requests.first.append(domain)
        }
        for domain in dismissed.compactMap({ logoDomain($0.merchant) }) where seen.insert(domain).inserted {
            requests.later.append(domain)
        }
        return requests
    }

    /// The website a merchant's logo comes from, normalized as a stored row's would be.
    static func logoDomain(_ merchant: MerchantIdentity) -> String? {
        guard !MerchantResolver.isUnknown(merchant) else { return nil }
        return Subscription.normalizedDomain(merchant.domain)
    }

    /// The source's detail in the header: "· 3 accounts".
    static func sourceDetail(accounts: Int) -> String {
        accounts == 1 ? "· 1 account" : "· \(accounts) accounts"
    }

    /// The header's source: "Email · 3 accounts and 2 files", or "Files · 2 files" for files
    /// read on their own.
    static func source(accounts: Int, files: Int, mail: Bool) -> (name: String, detail: String) {
        guard mail else { return ("Files", "· " + self.files(files)) }
        let detail = sourceDetail(accounts: accounts)
        return ("Email", files > 0 ? "\(detail) and \(self.files(files))" : detail)
    }

    static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }

    /// The mono line under the source in the header, from the scan's real counts: while it
    /// reads, how far it is; before the number of messages is known, which step it is on.
    static func status(_ progress: Progress, found: Int, toCheck: Int, added: Int) -> String {
        let counts = "\(found) found · \(toCheck) to check · \(added) added"
        switch progress.state {
        case .scanning:
            let suggestions = "\(found) found"
            if progress.filesReading != nil { return "Reading files · \(suggestions)" }
            let matches = progress.total == 1 ? "1 billing message" : "\(progress.total) billing messages"
            switch progress.step {
            case .listing:
                return progress.total == 0 ? "Searching your mail" : "Searching · \(matches) · \(suggestions)"
            case .headers(let done, let total):
                return "Sorting · \(min(done, total)) of \(total) messages · \(suggestions)"
            case .reading:
                guard progress.planned > 0 else { return "Reading · \(suggestions)" }
                return "Reading · \(min(progress.checked, progress.planned)) of \(progress.planned) messages · \(suggestions)"
            case .lookingBack:
                return "Looking further back · \(suggestions)"
            case .completing:
                return "Completing payment history · \(suggestions)"
            }
        case .finished: return counts
        case .stopped: return "Stopped · " + counts
        case .incomplete: return "Incomplete · " + counts
        }
    }

    /// The notice above the list after a scan that did not finish; nil after one that did.
    static func interruption(_ progress: Progress) -> (title: String, lines: [String])? {
        let title: String
        var lines: [String] = []
        switch progress.state {
        case .scanning, .finished: return nil
        case .stopped where !progress.mail:
            return ("Reading stopped", ["The suggestions below come from the files read before you stopped.",
                                        "\(files(progress.files)) read on this Mac"])
        case .stopped:
            title = "Scan stopped"
            lines.append("The suggestions below come from the messages read before you stopped.")
        case .incomplete:
            title = "Scan incomplete"
            lines.append("The suggestions below come from the messages read before the error.")
        }
        let read = progress.checked == 1 ? "1 message read" : "\(progress.checked) messages read"
        lines.append("\(progress.total) billing \(progress.total == 1 ? "match" : "matches") · \(read) on this Mac")
        if progress.remainingSeries > 0 {
            lines.append(progress.remainingSeries == 1 ? "1 series of messages not checked. The least likely subscriptions are checked last."
                         : "\(progress.remainingSeries) series of messages not checked. The least likely subscriptions are checked last.")
        }
        return (title, lines)
    }

    /// The footer's account of what was read, of messages that could not be read, and of
    /// accounts left out (only in results kept from the reader before email).
    static func footer(_ progress: Progress) -> String {
        if progress.state == .scanning, let reading = progress.filesReading { return filesReading(reading) }
        let notRead = progress.skipped > 0 ? " · \(progress.skipped) not read" : ""
        let skipped = progress.skippedAccounts == 0 ? ""
            : progress.skippedAccounts == 1 ? " · 1 account skipped" : " · \(progress.skippedAccounts) accounts skipped"
        if progress.state == .scanning {
            // Leaving Import never stops the scan; the Start screen already says how it reads.
            return "Keeps reading if you leave" + notRead + skipped
        }
        let files = progress.files > 0 ? self.files(progress.files) : nil
        guard progress.mail else { return files.map { "\($0) read on this Mac" } ?? "No files read" }
        guard progress.checked > 0 else {
            return (files.map { "\($0) read on this Mac" } ?? "No messages read") + notRead + skipped
        }
        let messages = progress.checked == 1 ? "1 message" : "\(progress.checked) messages"
        let read = files.map { "\(messages) and \($0) read on this Mac" } ?? "\(messages) read on this Mac"
        let matched = progress.inferred > 0 ? " · \(progress.inferred) matched" : ""
        return "\(read) in \(duration(progress.elapsed))\(matched)\(notRead)\(skipped)"
    }

    /// Under the empty list of a scan that listed nothing at all.
    static let nothingListedHint = "No receipts or renewals turned up in the last 2 years. If you expected some, check that the account allows IMAP, then choose New scan."

    /// Under the list of results kept from a scan that could not read some folders.
    static let unavailableFoldersNotice = "Some folders couldn’t be read in that scan, so the mail in them isn’t included."

    /// New scan's tooltip over results of files read on their own.
    static let newScanHelp = "Scans your email accounts and adds what it finds to these results"

    /// The list's one row when nothing was found.
    static func emptyList(finished: Bool, mail: Bool) -> String {
        guard mail else { return finished ? "No subscriptions in these files." : "No suggestions from the files read." }
        return finished ? "No new subscriptions in the messages checked." : "No suggestions from the messages read."
    }

    /// "Reading 2 of 5 files": the file being read now, while chosen files are read.
    static func filesReading(_ reading: FilesReading) -> String {
        reading.total == 1 ? "Reading 1 file" : "Reading \(min(reading.done + 1, reading.total)) of \(reading.total) files"
    }

    /// The footer of results read back from disk ends with the day their scan ended, so old
    /// results say how old they are: "… · read 2 Dec". The day is the Mac's own, not GMT.
    static func footer(_ progress: Progress, storedEnd: Date?, now: Date, locale: Locale = .current,
                       timeZone: TimeZone = .current) -> String {
        let base = footer(progress)
        guard let storedEnd, progress.state != .scanning else { return base }
        return base + " · read " + readDay(storedEnd, now: now, locale: locale, timeZone: timeZone)
    }

    /// "2 Dec" within the year of `now`, else "2 Dec 2025", in `timeZone`.
    static func readDay(_ date: Date, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var style = Date.FormatStyle(locale: locale, timeZone: timeZone).day().month(.abbreviated)
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
        style.calendar = calendar
        return date.formatted(style)
    }

    /// "4:07" for the running clock.
    static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// "45 s", "12 min", "1 h 5 min".
    static func duration(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded()))
        if whole < 60 { return "\(whole) s" }
        let minutes = Int((Double(whole) / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    // MARK: - In the background

    /// Ticks in the bottom bar's chip while a scan reads.
    static let chipTickCount = 28

    /// A run of the chip's mono label: words in `inkMuted`, values in `ink`.
    struct ChipRun: Equatable, Sendable {
        let text: String
        var isValue = false
    }

    /// The bottom bar's chip, in place of its status line, while Import is not on screen.
    enum Chip: Equatable, Sendable {
        /// A scan is reading: "READING EMAIL · 2 FOUND", the ticks and "62%"; "READING FILES"
        /// while chosen files are read.
        case reading(found: Int, percent: Int?, lit: Int?, files: Bool = false)
        /// A scan ended while Import was not on screen and its results are not seen yet, in
        /// words that follow how it ended: "EMAIL READ · 6 FOUND · 2 TO CHECK",
        /// "EMAIL NOT FINISHED · 2 FOUND" or "SCAN STOPPED · 2 FOUND", then "REVIEW ›";
        /// "FILES READ · 2 FOUND" after a read of files.
        case done(ending: ScanState, found: Int, toCheck: Int, files: Bool = false)

        /// The label, run by run.
        var runs: [ChipRun] {
            switch self {
            case .reading(let found, _, _, let files):
                [ChipRun(text: files ? "Reading files · " : "Reading email · "), ChipRun(text: "\(found)", isValue: true),
                 ChipRun(text: " found")]
            case .done(let ending, let found, let toCheck, let files):
                [ChipRun(text: Chip.title(ending, files: files) + " · "), ChipRun(text: "\(found)", isValue: true),
                 ChipRun(text: " found")]
                    + (ending == .finished && toCheck > 0
                       ? [ChipRun(text: " · "), ChipRun(text: "\(toCheck)", isValue: true), ChipRun(text: " to check")] : [])
            }
        }

        var label: String { runs.map(\.text).joined() }

        /// "62%", while the amount of work is known.
        var percentText: String? {
            guard case .reading(_, let percent?, _, _) = self else { return nil }
            return "\(percent)%"
        }

        /// "Review ›" after the scan.
        var trailing: String? {
            if case .done = self { return "Review ›" }
            return nil
        }

        /// What VoiceOver reads for the whole chip, a button that opens Import.
        var accessibility: String {
            switch self {
            case .reading(let found, let percent, _, let files):
                ([files ? "Reading files" : "Reading email"] + (percent.map { ["\($0)%"] } ?? []) + ["\(found) found"])
                    .joined(separator: ", ") + ". Open Import"
            case .done(let ending, let found, let toCheck, let files):
                ([Chip.title(ending, files: files), "\(found) found"] + (ending == .finished && toCheck > 0 ? ["\(toCheck) to check"] : []))
                    .joined(separator: ", ") + ". Open Import"
            }
        }

        /// How the scan ended, first on the done chip. A scan that failed or was stopped
        /// never says the email was read.
        static func title(_ ending: ScanState, files: Bool = false) -> String {
            if files {
                return switch ending {
                case .finished, .scanning: "Files read"
                case .incomplete: "Files not finished"
                case .stopped: "Reading stopped"
                }
            }
            return switch ending {
            case .finished, .scanning: "Email read"
            case .incomplete: "Email not finished"
            case .stopped: "Scan stopped"
            }
        }
    }

    /// The chip for the scan's phase: reading while a scan runs; done once one ended out of
    /// sight until Import is opened (`unseen`); otherwise none, and the status line shows.
    /// `found` is the main list's count and `toCheck` the header's.
    /// `ending` is how the results in memory ended (stored results carry theirs).
    /// `files`: the read is, or was, of chosen files.
    static func chip(_ progress: Progress?, ending: ScanState, found: Int, toCheck: Int, unseen: Bool,
                     files: Bool = false) -> Chip? {
        if let progress, progress.state == .scanning {
            return .reading(found: found, percent: percent(progress), lit: litTicks(progress, count: chipTickCount),
                            files: files)
        }
        guard unseen, ending != .scanning else { return nil }
        return .done(ending: ending, found: found, toCheck: toCheck, files: files)
    }

    /// Whether results left unseen are seen now: Import is the window's screen and the
    /// window is the active one (it appears active), on appear or when it comes forward.
    static func seesResults(importShowing: Bool, windowActive: Bool) -> Bool {
        importShowing && windowActive
    }

    /// Whether the results of a scan that just ended are left unseen: Import was not on
    /// screen as it ended. Opening Import sees them.
    static func unseenAfterEnd(importOnScreen: Bool) -> Bool { !importOnScreen }

    /// Import's footer button: leaving a running scan sends it to the background.
    static func doneLabel(_ phase: MailFinder.Phase) -> String {
        phase == .scanning ? "Run in background" : "Done"
    }

    /// The notification a scan sends as it ends.
    struct EndNotice: Equatable, Sendable {
        let title: String
        let body: String
    }

    /// The notice's identifier and its `userInfo` key, which the notification delegate
    /// turns into "open Import". Outside the reminders' `obolo.` namespace, so rescheduling
    /// reminders never touches it.
    static let endNoticeKey = "mailImport.ended"

    /// The notice for how the scan ended; none for a scan the user stopped.
    /// `files`: the read was of chosen files ("Files read").
    static func endNotice(ending: ScanState, found: Int, toCheck: Int, files: Bool = false) -> EndNotice? {
        switch ending {
        case .finished:
            let body = found == 0 ? "Nothing new found"
                : toCheck > 0 ? "\(found) found · \(toCheck) to check" : "\(found) found"
            return EndNotice(title: files ? "Files read" : "Email read", body: body)
        case .incomplete:
            return EndNotice(title: files ? "File reading stopped early" : "Email reading stopped early",
                             body: found == 0 ? "Nothing found so far" : "\(found) found so far")
        case .stopped, .scanning:
            return nil
        }
    }

    /// A scan that ends posts a notification only when the user is not looking at Import
    /// (it is not on screen, or the app is not active), never in a demo, never for a scan the
    /// user stopped, and only with notifications already allowed: Import never asks for the
    /// permission.
    static func endNoticeDue(ending: ScanState, isDemo: Bool, importOnScreen: Bool, appActive: Bool,
                             notificationsAllowed: Bool) -> Bool {
        (ending == .finished || ending == .incomplete) && !isDemo && notificationsAllowed && !(importOnScreen && appActive)
    }

    // MARK: - Settings

    /// Settings › Data's "Last scan" row under Mail: what is kept and whether Clear works.
    struct KeptRow: Equatable, Sendable {
        let description: String
        let canClear: Bool
        /// Why Clear is off, when it is for a reason the user can wait out.
        let help: String?
    }

    /// `keptEnd` is the day the kept results' scan ended, nil with none kept (always in a
    /// demo). The list of what the file holds stays true to `StoredImportResults`.
    static func keptRow(keptEnd: Date?, scanning: Bool, now: Date, locale: Locale = .current,
                        timeZone: TimeZone = .current) -> KeptRow {
        let description = keptEnd.map {
            "Read \(readDay($0, now: now, locale: locale, timeZone: timeZone)). Kept on this Mac so Import reopens on it: "
                + "subjects, senders, dates, amounts and short excerpts, never whole emails or files."
        } ?? "No results kept"
        if scanning {
            return KeptRow(description: description, canClear: false, help: "A scan is running. Clear it once the scan ends.")
        }
        return KeptRow(description: description, canClear: keptEnd != nil, help: nil)
    }

    // MARK: - Start

    /// What an email scan reads, for "What Obolo looks for". It changes when the reader does:
    /// today every email account you add, over IMAP, two years back.
    static let mailSourceDescription = "Every email account you add, all received mail of the last 2 years, read-only over IMAP: Obolo can’t send, delete, move or mark anything as read."

    /// The Start screen's note on what is read and what is kept.
    static let privacyNote = EmailSetupPresentation.privacyNote

    // MARK: - Files

    /// The Files card: only what works today, no drop and no statements yet.
    static let filesTitle = "Choose invoices or receipts"
    static let filesTypes = "PDF"
    /// Settings › Data's Files row.
    static let filesDescription = "Invoices and receipts: PDF."
    /// Why choosing files is off: email or files are being read.
    static let filesUnavailable = "Available once the current reading ends."

    // MARK: - Add menu

    /// A row of the bottom bar's Add ▾ menu, where Import lives because importing is adding
    /// many at once.
    struct AddMenuRow: Equatable, Sendable {
        enum Action: Equatable, Sendable { case newSubscription, importMail, importFiles }

        let action: Action
        let title: String
        /// The quiet line under the title, as written; the menu draws it in capitals.
        let detail: String?
        let shortcut: String?
        let isEnabled: Bool
        /// Why the row is off, when it is.
        let help: String?

        /// What VoiceOver reads: "Import files, PDF".
        var accessibilityLabel: String {
            let name = title.hasSuffix("…") ? String(title.dropLast()) : title
            return ([name] + [detail, shortcut].compactMap { $0 }).joined(separator: ", ")
        }
    }

    /// New subscription, Import from email with the day the kept results were read (none
    /// without kept results), and Import files, off while email or files are being read.
    /// The day is the footer's and Settings' (`readDay`).
    static func addMenu(keptEnd: Date?, canChooseFiles: Bool, now: Date, locale: Locale = .current,
                        timeZone: TimeZone = .current) -> [AddMenuRow] {
        [
            AddMenuRow(action: .newSubscription, title: "New subscription…", detail: nil, shortcut: "⌘N",
                       isEnabled: true, help: nil),
            AddMenuRow(action: .importMail, title: "Import from email…",
                       detail: keptEnd.map { "Last read " + readDay($0, now: now, locale: locale, timeZone: timeZone) },
                       shortcut: nil, isEnabled: true, help: nil),
            AddMenuRow(action: .importFiles, title: "Import files…", detail: filesTypes, shortcut: nil,
                       isEnabled: canChooseFiles, help: canChooseFiles ? nil : filesUnavailable),
        ]
    }

    /// The row the keyboard lights next among the enabled ones, moving `by` +1 (down) or -1
    /// (up) from `current`. With none lit, down starts at the first and up at the last. It
    /// stops at either end, as All's rows do; nil when no row is enabled.
    static func addMenuStep(from current: Int?, by step: Int, enabled: [Bool]) -> Int? {
        let indices = enabled.indices.filter { enabled[$0] }
        guard let first = indices.first, let last = indices.last else { return nil }
        guard let current else { return step < 0 ? last : first }
        if step < 0 { return indices.last { $0 < current } ?? first }
        return indices.first { $0 > current } ?? last
    }
    /// Files that gave nothing listed under the list before "Show N more".
    static let fileNoticesShown = 3

    /// Why a file gave nothing, in a few plain words; nil for one that gave evidence.
    static func fileReason(_ outcome: ImportedFile.Outcome) -> String? {
        switch outcome {
        case .found: nil
        case .nothingToAdd: "nothing to add"
        case .statement: "looks like a bank statement, not read yet"
        case .noText: "no text to read"
        case .tooLarge: "too large"
        case .notPDF: "not a PDF"
        case .couldNotOpen: "couldn’t be opened"
        case .couldNotRead: "couldn’t be read"
        }
    }

    /// The quiet notice under the list: one line per file that gave nothing, in the order
    /// read, "scan.pdf · no text to read", then the files one pick left out.
    static func fileNotices(_ files: [ImportedFile], leftOut: Int = 0) -> [String] {
        files.compactMap { file in fileReason(file.outcome).map { "\(file.name) · \($0)" } }
            + (leftOut > 0 ? ["\(leftOut) more \(leftOut == 1 ? "file" : "files") not read · up to \(ImportFileReader.maxFiles) at a time"] : [])
    }

    /// An opened row's kind for a file: "Receipt · PDF", "Invoice · PDF", or the event's own
    /// kind ("Price change · PDF").
    static func fileKind(_ item: MailEvidence, source: FileSource) -> String {
        let name = switch item.kind {
        case .charge: "Receipt"
        case .upcomingCharge: "Invoice"
        default: eventName(item.kind)
        }
        return name + " · PDF"
    }

    /// The file's name where an email has its subject, with ", page 2" when the payment was
    /// read on a known page.
    static func fileTitle(_ source: FileSource) -> String {
        source.page.map { "\(source.name), page \($0)" } ?? source.name
    }
}
