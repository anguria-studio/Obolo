import Foundation
import OboloCore

/// Every word and decision of the Mac form's price card, worked out from
/// the draft with no view involved, so tests can check each one.
///
/// The draft keeps what it always kept: a first price (at the first payment) and the dated
/// changes after it. The card only shows them the other way round, newest first: the top
/// row is the price in force now, and the oldest row is the first price.
///
/// "+ Earlier price" makes a new oldest row whose date is still to pick (`earlierUnpicked`).
/// The draft keeps the old first payment meanwhile, so the billing day is not lost if the
/// row is taken away again, and the sheet cannot be saved until the date is picked.
public enum PriceCardPresentation {
    /// Add, Add from Import and Duplicate show "+ Earlier price"; Edit shows "+ New price"
    /// and a quiet "Earlier price".
    public enum Kind: Equatable, Sendable { case add, edit }

    /// Which price a row shows, and which date its pill edits: the first price and the
    /// stored first payment, or one change and its own date.
    public enum Source: Hashable, Sendable {
        case first
        case change(UUID)
    }

    /// One line of the card.
    public struct Row: Equatable, Identifiable, Sendable {
        public let source: Source
        /// "Price since" (the only price), "Since" (the price now) or "From" (older ones).
        public let label: String
        /// The top row: the big price with the currency pill.
        public let isCurrent: Bool
        /// It has the ⊖, and its date picker offers "Remove this price": every row, once
        /// there are two prices or more. The only price cannot go.
        public let isRemovable: Bool

        public var id: Source { source }
    }

    public static let onlyPriceLabel = "Price since"
    public static let currentLabel = "Since"
    public static let olderLabel = "From"
    public static let removeTitle = "Remove this price"
    public static let earlierTitle = "Earlier price"
    public static let newPriceTitle = "New price"
    public static let priceRequired = "Price is required"
    public static let dateRequired = "Earlier price needs a date"
    public static let dateOutOfOrder = "Earlier price must start before the next price"

    /// A renewal notice can confirm a future charge without establishing a first payment.
    /// Only the user's explicit choice starts a schedule from that charge.
    public static func trackingStart(_ draft: SubscriptionDraft) -> BillingDay? {
        guard draft.status == .active, !draft.hasAnchor, let next = draft.nextRenewalDate,
              draft.priceChanges.allSatisfy({ $0.date > next }) else { return nil }
        return next
    }

    // MARK: - Rows

    /// The changes by date, oldest first. The sort is stable, so rows on the same day keep
    /// their order, as the draft's own sort does when it saves.
    public static func ordered(_ changes: [SubscriptionDraft.PriceChangeRow]) -> [SubscriptionDraft.PriceChangeRow] {
        changes.enumerated()
            .sorted { $0.element.date != $1.element.date ? $0.element.date < $1.element.date : $0.offset < $1.offset }
            .map(\.element)
    }

    /// The rows, newest first: the changes from the latest date down, then the first price.
    public static func rows(_ draft: SubscriptionDraft) -> [Row] {
        let changes = ordered(draft.priceChanges).reversed()
        guard !changes.isEmpty else {
            return [Row(source: .first, label: onlyPriceLabel, isCurrent: true, isRemovable: false)]
        }
        let newer = changes.enumerated().map { index, change in
            Row(source: .change(change.id), label: index == 0 ? currentLabel : olderLabel,
                isCurrent: index == 0, isRemovable: true)
        }
        return newer + [Row(source: .first, label: olderLabel, isCurrent: false, isRemovable: true)]
    }

    /// The price text a row shows.
    public static func priceText(_ source: Source, in draft: SubscriptionDraft) -> String {
        switch source {
        case .first: draft.priceText
        case .change(let id): draft.priceChanges.first { $0.id == id }?.priceText ?? ""
        }
    }

    /// The currency a row's price is in.
    public static func currency(_ source: Source, in draft: SubscriptionDraft) -> String {
        switch source {
        case .first: draft.currency
        case .change(let id): draft.priceChanges.first { $0.id == id }?.currency ?? draft.currency
        }
    }

    /// Sets the currency of the displayed row (`source`) without rewriting older price history.
    public static func setCurrency(_ code: String, for source: Source, in draft: inout SubscriptionDraft) {
        switch source {
        case .first:
            if let price = draft.startingPrice {
                draft.priceText = SubscriptionDraft.format(price, currency: code)
            }
            draft.currency = code
        case .change(let id):
            if let index = draft.priceChanges.firstIndex(where: { $0.id == id }) {
                if let price = draft.priceChanges[index].price {
                    draft.priceChanges[index].priceText = SubscriptionDraft.format(price, currency: code)
                }
                draft.priceChanges[index].currency = code
            }
        }
    }

    /// Whether a row's date is filled in. A change always has one; the first price has the
    /// first payment, unless it is unknown or still to pick for an earlier price.
    public static func isDatePicked(_ source: Source, in draft: SubscriptionDraft, earlierUnpicked: Bool) -> Bool {
        switch source {
        case .first: draft.hasAnchor && !earlierUnpicked
        case .change: true
        }
    }

    // MARK: - Buttons

    /// What a button under the prices does.
    public enum Action: Equatable, Sendable {
        /// A price from before the oldest one (`addingEarlierPrice`).
        case earlierPrice
        /// A price from the next charge on (`addingNewPrice`).
        case newPrice

        public var title: String {
            switch self {
            case .earlierPrice: earlierTitle
            case .newPrice: newPriceTitle
            }
        }
    }

    /// The buttons under the prices, right-aligned.
    public struct Buttons: Equatable, Sendable {
        /// The pill on the right, with a plus: "Earlier price" in Add, "New price" in Edit.
        public let pill: Action
        /// The quiet text button to the pill's left: "Earlier price" in Edit only.
        public let quiet: Action?
    }

    /// The buttons, once the price in force now and its date are both filled in. None while
    /// an earlier price still waits for its date; and no "Earlier price" when the oldest
    /// price has no date to be earlier than.
    public static func buttons(_ draft: SubscriptionDraft, earlierUnpicked: Bool, kind: Kind) -> Buttons? {
        guard blocker(draft, earlierUnpicked: earlierUnpicked) == nil,
              let current = rows(draft).first,
              let price = SubscriptionDraft.parsePrice(priceText(current.source, in: draft),
                                                       currency: currency(current.source, in: draft)),
              price > 0,
              isDatePicked(current.source, in: draft, earlierUnpicked: earlierUnpicked)
        else { return nil }
        switch kind {
        case .add: return draft.hasAnchor ? Buttons(pill: .earlierPrice, quiet: nil) : nil
        case .edit: return Buttons(pill: .newPrice, quiet: draft.hasAnchor ? .earlierPrice : nil)
        }
    }

    // MARK: - Changes to the prices

    /// The oldest price as it was when "+ Earlier price" was pressed in this sheet: the
    /// change it became, and the day it started. Kept only while the sheet is open, so
    /// that removing the earlier price puts the start date back.
    public struct Earlier: Equatable, Sendable {
        public let changeID: UUID
        public let start: BillingDay
    }

    /// The draft after one of the card's actions, and the field to focus.
    public struct Change {
        public var draft: SubscriptionDraft
        public var earlierUnpicked: Bool
        /// The earlier prices added in this sheet, oldest press first.
        public var earlierAdded: [Earlier]
        public var focus: Source
    }

    /// "+ Earlier price" (and Edit's quiet "Earlier price"): every price keeps its date. The
    /// oldest price moves up into a change on the day it started, the first payment, and a
    /// new empty oldest row takes its place, its date still to pick.
    public static func addingEarlierPrice(to draft: SubscriptionDraft, added: [Earlier] = []) -> Change {
        guard draft.hasAnchor else {
            return Change(draft: draft, earlierUnpicked: false, earlierAdded: added, focus: .first)
        }
        var draft = draft
        let moved = SubscriptionDraft.PriceChangeRow(date: draft.anchorDate, priceText: draft.priceText,
                                                     currency: draft.currency)
        let record = Earlier(changeID: moved.id, start: draft.anchorDate)
        draft.priceChanges = ordered([moved] + draft.priceChanges)
        draft.priceText = ""
        return Change(draft: draft, earlierUnpicked: true, earlierAdded: added + [record], focus: .first)
    }

    /// "+ New price" in Edit: an empty price in force from the next charge, above the
    /// others, so the big field is empty and the old price moves down.
    public static func addingNewPrice(to draft: SubscriptionDraft, earlierUnpicked: Bool, earlierAdded: [Earlier] = [],
                               today: Date, calendar: Calendar) -> Change {
        var draft = draft
        let latest = draft.priceChanges.map(\.date).max() ?? (draft.hasAnchor ? draft.anchorDate : nil)
        let date = newPriceDate(anchors: draft.scheduleAnchors(calendar: calendar), cycle: draft.cycle,
                                latest: latest, today: today, calendar: calendar)
        let currentCurrency = rows(draft).first.map { currency($0.source, in: draft) } ?? draft.currency
        let row = SubscriptionDraft.PriceChangeRow(date: date, priceText: "", currency: currentCurrency)
        draft.priceChanges = ordered(draft.priceChanges + [row])
        return Change(draft: draft, earlierUnpicked: earlierUnpicked, earlierAdded: earlierAdded, focus: .change(row.id))
    }

    /// "Remove this price": the price goes, never the start date.
    ///
    /// A change is taken out: the top one makes the next price current, another lets the
    /// older price last longer. Removing the oldest price hands its date to the next one,
    /// so the first payment and the billing day do not move; when the oldest has no date,
    /// the next price keeps its own.
    ///
    /// An oldest price added with "+ Earlier price" in this sheet (`added`), dated or not,
    /// is undone instead: the next price keeps its own date and the start goes back to
    /// what it was, the newest press first. Once saved, it is history like any other.
    public static func removing(_ source: Source, from draft: SubscriptionDraft, earlierUnpicked: Bool,
                         added: [Earlier] = []) -> (SubscriptionDraft, Bool, [Earlier]) {
        var draft = draft
        var added = added
        switch source {
        case .change(let id):
            draft.priceChanges.removeAll { $0.id == id }
            // An earlier price of this sheet that has since moved up is undone with its
            // record. The price that was the oldest before the first press keeps its
            // record: the start date it had is still what an undo goes back to.
            if let index = added.firstIndex(where: { $0.changeID == id }), index > 0 {
                added.remove(at: index)
            }
            // With no other price left, the empty earlier row is simply the price, undated.
            if earlierUnpicked, draft.priceChanges.isEmpty {
                draft.hasAnchor = false
                return (draft, false, added)
            }
            return (draft, earlierUnpicked, added)
        case .first:
            guard let next = ordered(draft.priceChanges).first else { return (draft, earlierUnpicked, added) }
            draft.priceChanges.removeAll { $0.id == next.id }
            draft.priceText = next.priceText
            draft.currency = next.currency
            if let undone = added.popLast() {
                // The price it was added below keeps its date; if that one is gone, the
                // next takes the start date there was before.
                draft.anchorDate = next.id == undone.changeID ? next.date : undone.start
                draft.hasAnchor = true
            } else if earlierUnpicked || !draft.hasAnchor {
                draft.anchorDate = next.date
                draft.hasAnchor = true
            }
            return (draft, false, added)
        }
    }

    /// A new price's SINCE: the next charge on the plan's schedule, on or after today and
    /// after the latest date already on file.
    public static func newPriceDate(anchor: BillingDay, cycle: BillingCycle, latest: BillingDay?,
                             today: Date, calendar: Calendar) -> BillingDay {
        newPriceDate(anchors: [anchor.startOfDay(in: calendar)], cycle: cycle, latest: latest, today: today, calendar: calendar)
    }

    /// Piecewise variant of `newPriceDate` following any billing-day resets.
    public static func newPriceDate(anchors: [Date], cycle: BillingCycle, latest: BillingDay?,
                             today: Date, calendar: Calendar) -> BillingDay {
        var from = calendar.startOfDay(for: today)
        if let latest {
            let dayAfter = calendar.date(byAdding: .day, value: 1, to: latest.startOfDay(in: calendar)) ?? from
            from = max(from, dayAfter)
        }
        let next = RenewalSchedule.nextPayment(anchors: anchors, cycle: cycle, today: from, calendar: calendar)
            ?? from
        return BillingDay(next, calendar: calendar)
    }

    // MARK: - Every

    /// The billing cycles the Every pill's menu offers.
    public enum Every: CaseIterable, Hashable, Sendable {
        case weekly, fourWeeks, monthly, quarterly, yearly, other

        /// On the pill: "Monthly", "4 weeks", "Other".
        public var title: String {
            switch self {
            case .weekly: "Weekly"
            case .fourWeeks: "4 weeks"
            case .monthly: "Monthly"
            case .quarterly: "Quarterly"
            case .yearly: "Yearly"
            case .other: "Other"
            }
        }

        /// In the menu: Other opens its own fields under the row, so it reads "Other…".
        public var menuTitle: String { self == .other ? "Other…" : title }
    }

    /// The menu, top to bottom, a divider between the groups: the usual cycles, then Other….
    public static let everyMenu: [[Every]] = [[.weekly, .fourWeeks, .monthly, .quarterly, .yearly], [.other]]

    /// The Every pill: the cycle chosen, or "Choose" (muted) while none is confirmed yet.
    public static func everyPill(_ every: Every?) -> (title: String, isChosen: Bool) {
        every.map { ($0.title, true) } ?? ("Choose", false)
    }

    // MARK: - Saving

    /// The footer and Save button share this validation. An existing subscription
    /// can have historical rates before tracking started. Preserve those dates when
    /// editing unrelated fields, but never let a newly entered start cross a change.
    public static func blocker(_ draft: SubscriptionDraft, earlierUnpicked: Bool, original: Subscription? = nil) -> String? {
        let isEmpty = { (text: String) in text.trimmingCharacters(in: .whitespaces).isEmpty }
        if isEmpty(draft.priceText) || draft.priceChanges.contains(where: { isEmpty($0.priceText) }) {
            return priceRequired
        }
        if earlierUnpicked { return dateRequired }
        if draft.hasAnchor, draft.priceChanges.contains(where: { $0.date <= draft.anchorDate }) {
            guard let original, original.anchorDate == draft.anchorDate,
                  !original.priceChanges.isEmpty, let current = original.currentPriceStart else { return dateOutOfOrder }
            let saved = original.priceChanges.dropFirst().map(\.effectiveFrom) + [current]
            if draft.priceChanges.map(\.date).sorted() != saved.sorted() { return dateOutOfOrder }
        }
        return nil
    }

    // MARK: Date pills

    /// What a date pill holds while no day is picked.
    public static let pickDate = "Pick date"

    /// A date as a pill shows it: `DateFormatting.full`, with a space in front of a one-digit
    /// day, " 3 Jul 2024" and never "03", so every day takes two glyphs of the mono face and
    /// the pills of a card are the same width. A plain space, since Geist Mono has no figure
    /// space (U+2007) and its space is as wide as a digit. Only for pills: dates in sentences
    /// and VoiceOver labels are not padded.
    public static func pillDate(_ date: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar,
                                     timeZone: calendar.timeZone)
            .day().month(.abbreviated).year()
        var text = date.formatted(style.attributedStyle)
        // The day is found by its field, so a month written as a number is never taken for it.
        if let day = text.runs.first(where: { $0.dateField == .day })?.range, text[day].characters.count == 1 {
            text.insert(AttributedString(" "), at: day.lowerBound)
        }
        return String(text.characters)
    }

    /// The widest text a date pill holds in this locale, which sizes every pill: the longest
    /// month of the year with a two-digit day ("28 Sept 2026" in British English), or
    /// "Pick date" where that is longer. Every glyph of the mono face is as wide as the next,
    /// so the longest text is the one with the most characters.
    public static func widestPillDate(today: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let year = calendar.component(.year, from: today)
        let dates = (1...12).compactMap { month in
            calendar.date(from: DateComponents(year: year, month: month, day: 28)).map {
                pillDate($0, calendar: calendar, locale: locale)
            }
        }
        return (dates + [pickDate]).max { $0.count < $1.count } ?? pickDate
    }
}
