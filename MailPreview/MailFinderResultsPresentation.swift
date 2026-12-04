import Foundation
import OboloCore

extension MailFinderPresentation {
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
}
