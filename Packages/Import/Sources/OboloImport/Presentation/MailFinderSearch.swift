import Foundation
import OboloCore

/// ⌘F on the Import results: a field under the source row that filters Found, Already added
/// and Not subscriptions at once, rows behind "Show N more" included. A row matches on what
/// the user can read on it or behind it: its name (and product), its category, and the
/// subject or file name of each email or file it came from. Pure, so tests check each rule.
public enum MailFinderSearch {
    public static let placeholder = "Search names, categories and emails"
    /// The quiet lens left of New scan.
    public static let lensHelp = "Search (⌘F)"
    public static let lensAccessibility = "Search results"
    /// The field's ✕.
    public static let closeHelp = "Close (esc)"
    public static let closeAccessibility = "Close search"
    /// Under "Nothing matches …": where the search looked, so an empty result is not a mystery.
    public static let noMatchHint = "Search looks through names, categories and the emails and files each row came from."

    // MARK: - Matching

    /// The text to look for: trimmed, or nil when nothing is left, which filters nothing.
    public static func query(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Where `query` first occurs in `text`, ignoring case and accents ("cafe" finds "Café").
    /// The range is in `text` itself, not in a folded copy, so it marks the right characters
    /// even where folding would change the string's length.
    public static func range(of query: String, in text: String) -> Range<String.Index>? {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    public static func contains(_ text: String, _ query: String) -> Bool {
        range(of: query, in: text) != nil
    }

    /// What a row is searched on: the name, which shows the match, and the rest, which do not.
    public struct Fields: Equatable, Sendable {
        public var name: String
        /// The product beside the name, the category (or a not-subscription's reason) and the
        /// emails' subjects and files' names.
        public var others: [String]

        public init(name: String, others: [String]) {
            self.name = name
            self.others = others
        }
    }

    /// Each email's subject and each file's name, as the opened row lists them.
    public static func sourceTexts(_ evidence: [MailEvidence]) -> [String] {
        evidence.map { $0.file?.name ?? $0.subject }.filter { !$0.isEmpty }
    }

    /// A found or already-added row. `category`: the category its meta line shows, if any.
    public static func fields(_ candidate: SubscriptionCandidate, category: String?) -> Fields {
        let title = MailFinderPresentation.title(candidate)
        return Fields(name: title.name, others: [title.product, category].compactMap { $0 } + sourceTexts(candidate.evidence))
    }

    /// A not-subscription row: its reason stands where a category does, so it is searched as one.
    public static func fields(_ item: DismissedMerchant) -> Fields {
        let reason = MailFinderPresentation.notSubscriptionKind(item.reason).title
        return Fields(name: item.merchant.name, others: [reason] + sourceTexts(item.evidence))
    }

    public static func matches(_ fields: Fields, query: String) -> Bool {
        contains(fields.name, query) || fields.others.contains { contains($0, query) }
    }

    /// The part of the name to mark: its first match. Nil when the row matched only through its
    /// category or an email, which is not marked.
    public static func highlight(_ name: String, query: String?) -> Range<String.Index>? {
        query.flatMap { range(of: $0, in: name) }
    }

    /// The rows of one list that match, in the list's order; every row with no query.
    public static func filter<Item>(_ items: [Item], query: String?, fields: (Item) -> Fields) -> [Item] {
        guard let query else { return items }
        return items.filter { matches(fields($0), query: query) }
    }

    // MARK: - Lists

    /// While searching every list wears its label and count, the found list included.
    public static func label(_ card: MailFinderPresentation.Card, count: Int) -> String {
        switch card {
        case .found: "Found · \(count)"
        case .alreadyAdded: "Already added · \(count)"
        case .notSubscriptions: "Not subscriptions · \(count)"
        }
    }

    /// The lists to draw while searching: those the screen shows now (`MailFinderPresentation.cards`)
    /// that have a match. Lists with none hide.
    public static func cards(_ shown: [MailFinderPresentation.Card],
                             matches: [MailFinderPresentation.Card: Int]) -> [MailFinderPresentation.Card] {
        shown.filter { (matches[$0] ?? 0) > 0 }
    }

    /// The count in the field: "6 results", "1 result"; empty while there is no query.
    public static func hitCount(_ total: Int, query: String?) -> String {
        guard query != nil else { return "" }
        return total == 1 ? "1 result" : "\(total) results"
    }

    /// "Nothing matches “xyz”" with the trimmed text, when a query found nothing; else nil.
    public static func noMatch(_ text: String, total: Int) -> String? {
        guard let query = query(text), total == 0 else { return nil }
        return "Nothing matches “\(query)”"
    }

    /// The lens beside New scan: not while the field is open, nor while a scan reads (⌘F and
    /// Edit › Find still open the search then).
    public static func showsLensButton(isOpen: Bool, state: MailFinderPresentation.ScanState) -> Bool {
        !isOpen && state != .scanning
    }
}
