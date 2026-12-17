import Foundation
import OboloCore

public extension MailFinderPresentation {
    // MARK: - Results list

    /// Where a suggestion stands: it sets the row's place in the list and its meta line.
    enum RowState: Int, Comparable, Sendable {
        /// Nothing to check: Add as it is.
        case ready
        /// Something needs a look first (`warning`).
        case check
        /// Saved from this window: "✓ Added".
        case added

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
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
        public var category: String?
        /// Status and next payment; empty on a row to check.
        public var info: String
        /// What to check, in the warning colour.
        public var warning: String?

        /// What follows the category marker: " · " between the parts.
        public var trailing: String {
            [info.isEmpty ? nil : info, warning].compactMap { $0 }.joined(separator: " · ")
        }

        public var accessibility: String {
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

    /// The three reasons a row is under "Not subscriptions". The ledger's five dismissal reasons
    /// fold into them: ended plans and refunds go under No charges, as nothing is being charged now.
    enum NotSubscriptionKind: Int, CaseIterable, Comparable, Sendable {
        case usage, oneOff, noCharges

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        public var title: String {
            switch self {
            case .usage: "Usage-based"
            case .oneOff: "One-off"
            case .noCharges: "No charges"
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

    /// Add on a not-subscription row: the name and website, and the newest payment's amount and stated cycle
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

    /// What needs checking in the sheet a not-subscription row's Add opens.
    static func warning(_ prefill: SubscriptionFormPrefill) -> String? {
        if prefill.price == nil { return "No price found" }
        if prefill.cycle == nil { return "Choose how often" }
        return nil
    }
}
