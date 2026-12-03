import Foundation
import OboloCore

/// Every word, number and decision the Find subscriptions window shows, worked out from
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
        /// Opens the add dialog in the main window, prefilled.
        case add
        case added
    }

    static func action(isAdded: Bool) -> RowAction { isAdded ? .added : .add }

    /// An Add whose dialog is open in the main window: the suggestion it was opened for,
    /// the dialog it opened, and the library as it was just before.
    struct PendingAdd: Equatable, Sendable {
        let candidateID: String
        /// The add dialog's sheet identity, to tell its closing from any other sheet's.
        let sheetID: UUID
        let libraryBefore: Set<Subscription.ID>
    }

    /// The row the dialog stored for the suggestion, once that dialog has closed: a row that
    /// appeared while it was open and that the dialog left selected (`AppModel.add` selects
    /// the row it stores). Nil while the dialog is open, when it was cancelled, and for a row
    /// that arrived otherwise meanwhile (a sync, another window), which is not selected.
    static func addedByDialog(_ pending: PendingAdd, openSheet: UUID?, library: [Subscription.ID],
                              selected: Subscription.ID?) -> Subscription.ID? {
        guard openSheet != pending.sheetID, let selected,
              !pending.libraryBefore.contains(selected), library.contains(selected) else { return nil }
        return selected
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

    /// What a suggestion still needs, most important first.
    static func warning(_ candidate: SubscriptionCandidate) -> String? {
        if candidate.price == nil { return "No price found" }
        if candidate.cycle == nil { return "Choose how often" }
        if candidate.priceVaries { return "Price varies" }
        if candidate.confidence == .review { return "Check the price" }
        return nil
    }

    struct PriceText: Equatable, Sendable {
        /// "~": the price needs checking or varies.
        var flagged: Bool
        var amount: String
        var suffix: String
        var accessibility: String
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
    static func payingSince(_ candidate: SubscriptionCandidate, locale: Locale = .current) -> String? {
        payingSince(firstCharge: candidate.firstCharge, anchor: candidate.prefill.anchorDate, locale: locale)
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
        let last = calendar.dateInterval(of: .month, for: now)!.start
        let first = calendar.date(byAdding: .month, value: -(monthsShown - 1), to: last)!
        var paid = Array(repeating: false, count: monthsShown)
        for item in evidence where item.kind == .charge {
            let month = calendar.dateComponents([.month], from: first, to: calendar.dateInterval(of: .month, for: item.date)!.start).month ?? -1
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
        let sourceURL: URL?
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
            return MailLine(id: item.id, date: shortDay(item.date, now: now, locale: locale), kind: kind(item),
                            notable: [.priceChange, .paymentFailed, .refund].contains(item.kind),
                            subject: item.subject.isEmpty ? "(no subject)" : item.subject, amount: amount,
                            inferred: item.certainty == .inferred, details: details, excerpt: item.excerpt, sourceURL: item.sourceURL)
        }
    }

    static func kind(_ item: MailEvidence) -> String {
        let kind = switch item.kind {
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
        return channel(item.channel).map { "\(kind) · via \($0)" } ?? kind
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

    static func moreMails(_ total: Int) -> String? {
        let more = total - mailsShown
        guard more > 0 else { return nil }
        return more == 1 ? "Show 1 more email" : "Show \(more) more emails"
    }

    static func reason(_ reason: DismissedMerchant.Reason) -> String {
        switch reason {
        case .usage: "Usage-based payments"
        case .oneOff: "One-off purchase"
        case .ended: "Ended"
        case .refunded: "Refunded"
        case .noBillingEvidence: "No billing evidence"
        }
    }

    static func emails(_ count: Int) -> String { count == 1 ? "1 email" : "\(count) emails" }

    // MARK: - Scan state

    enum ScanState: Equatable, Sendable {
        case scanning, finished, stopped, paused, needsReconnect, incomplete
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
    }

    /// Lit ticks out of `tickCount`; nil while the amount of work is unknown.
    static func litTicks(_ progress: Progress) -> Int? {
        guard progress.state == .scanning, progress.planned > 0 else { return nil }
        let fraction = min(1, Double(progress.checked) / Double(progress.planned))
        return Int((fraction * Double(tickCount)).rounded(.down))
    }

    /// The line under the progress bar, only when it says something the header does not:
    /// the listing and header steps, one-off receipts, or that suggestions still change.
    static func detailLine(_ progress: Progress, detail: String, hasSuggestions: Bool) -> String? {
        guard progress.state == .scanning else { return nil }
        // While messages are read, the header already counts them.
        let repeatsHeader = progress.planned > 0 && detail.hasPrefix("Reading messages")
        if !repeatsHeader, !detail.isEmpty { return detail }
        return hasSuggestions ? "Suggestions update as more messages are read." : nil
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

    /// The mono line under the source in the header.
    static func status(_ progress: Progress, found: Int, toCheck: Int, added: Int) -> String {
        let counts = "\(found) found · \(toCheck) to check · \(added) added"
        switch progress.state {
        case .scanning:
            let suggestions = "\(found) found"
            if progress.planned > 0 {
                return "Reading · \(progress.checked) of ~\(progress.planned) messages · \(suggestions)"
            }
            return progress.total == 0 ? "Searching your mail" : "Searching · \(progress.total) \(progress.total == 1 ? "match" : "matches") · \(suggestions)"
        case .finished: return counts
        case .stopped: return "Stopped · " + counts
        case .paused: return "Paused · " + counts
        case .needsReconnect: return "Disconnected · " + counts
        case .incomplete: return "Incomplete · " + counts
        }
    }

    /// The notice above the list after a scan that did not finish; nil after one that did.
    static func interruption(_ progress: Progress) -> (title: String, lines: [String])? {
        let title: String
        var lines: [String] = []
        switch progress.state {
        case .scanning, .finished: return nil
        case .stopped:
            title = "Scan stopped"
            lines.append("The suggestions below come from the messages read before you stopped.")
        case .paused:
            title = "Scan paused"
            lines.append("Gmail stopped answering for now. Resume continues where the scan paused.")
        case .needsReconnect:
            title = "Scan paused · Gmail needs to reconnect"
            lines.append("Reconnect Gmail, then start a new scan.")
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

    /// The footer's account of what was read.
    static func footer(_ progress: Progress) -> String {
        if progress.state == .scanning {
            return progress.modelAvailable ? "Read on this Mac by Apple Intelligence" : "Read on this Mac"
        }
        guard progress.checked > 0 else { return "No messages read" }
        let read = progress.checked == 1 ? "1 message read on this Mac" : "\(progress.checked) messages read on this Mac"
        let matched = progress.inferred > 0 ? " · \(progress.inferred) matched" : ""
        return "\(read) in \(duration(progress.elapsed))\(matched)"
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

    static func skipped(_ count: Int) -> String {
        count == 1 ? "1 message couldn’t be analyzed" : "\(count) messages couldn’t be analyzed"
    }

    // MARK: - Connect

    /// What a scan reads, from the scan scopes: Gmail reads stores, PayPal and memberships
    /// further back; Apple Mail searches 13 months of billing subjects.
    static func scope(gmail: Bool) -> String {
        gmail ? "Store and PayPal receipts from the past 26 months, membership documents from 4 years and other billing mail from 13 months."
            : "Billing messages and PDFs from the past 13 months of mail available in Apple Mail, newest first."
    }
}
