import Foundation
import OboloCore

/// What sync says, in the Mac's words.
enum SyncWords {
    /// A failed status needs attention, and so does a batch that did not go in while the
    /// service says it is syncing or up to date.
    static func needsAttention(_ status: CloudSyncSnapshot, remoteError: String?) -> Bool {
        switch status.phase {
        case .failed: true
        case .syncing, .current: remoteError != nil
        case .disabled, .preparing, .paused: false
        }
    }

    static func status(_ status: CloudSyncSnapshot, hasReview: Bool, remoteError: String?) -> String {
        if hasReview { return "Waiting for review" }
        if needsAttention(status, remoteError: remoteError) { return "Needs attention" }
        return switch status.phase {
        case .disabled: "Off"
        case .preparing: "Preparing"
        case .syncing:
            status.pendingChangeCount == 0 ? "Syncing"
                : "Syncing \(status.pendingChangeCount) \(status.pendingChangeCount == 1 ? "change" : "changes")"
        case .current: "Up to date"
        case .paused: "Paused"
        case .failed: "Needs attention"
        }
    }

    /// The status' message, then each error it does not already say.
    static func notes(_ status: CloudSyncSnapshot, errors: [String?]) -> [(text: String, isError: Bool)] {
        let errors = errors.compactMap { $0 }
        var notes: [(text: String, isError: Bool)] = []
        if let message = status.message { notes.append((message, status.phase == .failed || errors.contains(message))) }
        for error in errors where !notes.contains(where: { $0.text == error }) { notes.append((error, true)) }
        return notes
    }

    /// The line and the button of a sync that stopped.
    static func stopped(_ status: CloudSyncSnapshot, isOn: Bool, remoteError: String?) -> (title: String, detail: String, button: String)? {
        guard isOn else { return nil }
        if status.requiresAccountApproval { return ("Sync is paused", "Check the current iCloud account before you continue", "Continue") }
        switch status.phase {
        case .paused: return ("Sync is paused", "Check your iCloud account or network connection", "Try Again")
        case .failed: return ("Sync failed", "Check the note below, then try again", "Try Again")
        case .syncing, .current:
            return remoteError == nil ? nil : ("iCloud changes did not apply", "Check the note below, then try again", "Try Again")
        case .disabled, .preparing: return nil
        }
    }

    /// A subscription by its name alone; anything else with what it is.
    static func title(_ record: SyncRecord?) -> String {
        switch record {
        case .subscription(let value): value.name
        case .category(let value): "Category: \(value.name)"
        case .preferences: "Data settings"
        case .manualRate(let currency, _): "Exchange rate: \(currency)"
        case nil: "Deleted item"
        }
    }

    static func detail(_ record: SyncRecord?, locale: Locale) -> String? {
        switch record {
        case .subscription(let value): "\(amount(value.price, value.currency, locale)) \(period(value.cycle))"
        case .category: nil
        case .preferences(let value):
            "\(value.preferences.baseCurrency), reminder \(OboloCore.Settings.reminderLeadText(days: value.preferences.defaultReminderLeadDays))"
        case .manualRate(let currency, let rate): "1 \(currency) = \(rate.value.formatted(.number.locale(locale)))"
        case nil: nil
        }
    }

    /// The subscriptions whose logo comes with the first sync.
    static func logos(_ review: FirstSyncReview) -> [SyncedSubscription] {
        let conflicts = Set(review.result.conflicts.map(\.recordID)), remote = review.remote.recordMap
        return review.result.document.subscriptions.filter { subscription in
            let id = SyncRecordID.subscription(subscription.id)
            guard review.logoIDs.contains(id), !conflicts.contains(id), case .subscription(let source) = remote[id] else { return false }
            return source.icon == subscription.icon && source.icon.imageFilename != nil
        }
    }

    /// Both prices of a pair, with the cycle too where that differs.
    static func pair(_ pair: FirstSyncPair, locale: Locale) -> (here: String, there: String, differs: Bool) {
        let local = pair.local, remote = pair.remote, cycles = local.cycle != remote.cycle
        func text(_ value: SyncedSubscription) -> String {
            let price = amount(value.price, value.currency, locale)
            return cycles ? "\(price) \(period(value.cycle))" : price
        }
        return (text(local), text(remote), cycles || local.price != remote.price || local.currency != remote.currency)
    }

    // MARK: Conflicts

    /// One value on both sides.
    struct Row: Equatable {
        let label: String
        let local: String
        let remote: String

        var differs: Bool { local != remote }
    }

    /// Both versions, from the records and nothing else: what matters most, and whatever else
    /// differs. Empty where one side deleted it.
    static func rows(_ conflict: SyncConflict, document: StoreDocument, calendar: Calendar, locale: Locale) -> [Row] {
        switch (conflict.local, conflict.remote) {
        case (.subscription(let local)?, .subscription(let remote)?):
            subscriptionRows(local, remote, document: document, calendar: calendar, locale: locale)
        case (.category(let local)?, .category(let remote)?):
            [
                Row(label: "Name", local: local.name, remote: remote.name),
                Row(label: "Colour", local: local.tint.rawValue.capitalized, remote: remote.tint.rawValue.capitalized),
                Row(label: "Place", local: "\(local.sortOrder + 1)", remote: "\(remote.sortOrder + 1)"),
            ]
        case (.preferences(let local)?, .preferences(let remote)?):
            [
                Row(label: "Base currency", local: local.preferences.baseCurrency, remote: remote.preferences.baseCurrency),
                Row(
                    label: "Remind me", local: OboloCore.Settings.reminderLeadText(days: local.preferences.defaultReminderLeadDays),
                    remote: OboloCore.Settings.reminderLeadText(days: remote.preferences.defaultReminderLeadDays)
                ),
            ]
        case (.manualRate(let currency, let local)?, .manualRate(_, let remote)?):
            [Row(label: "1 \(currency)", local: local.value.formatted(.number.locale(locale)), remote: remote.value.formatted(.number.locale(locale)))]
        default: []
        }
    }

    /// One side alone, where the other deleted it.
    static func rows(_ record: SyncRecord, document: StoreDocument, calendar: Calendar, locale: Locale) -> [Row] {
        rows(
            SyncConflict(recordID: record.id, base: nil, local: record, remote: record), document: document, calendar: calendar, locale: locale
        )
    }

    private static func subscriptionRows(
        _ local: SyncedSubscription, _ remote: SyncedSubscription, document: StoreDocument, calendar: Calendar, locale: Locale
    ) -> [Row] {
        func row(_ label: String, _ value: (SyncedSubscription) -> String) -> Row {
            Row(label: label, local: value(local), remote: value(remote))
        }
        func day(_ day: BillingDay?) -> String {
            day.map { DateFormatting.full($0.startOfDay(in: calendar), calendar: calendar, locale: locale) } ?? "–"
        }
        func text(_ text: String?) -> String { text.flatMap { $0.isEmpty ? nil : $0 } ?? "–" }
        let always = [
            row("Price") { amount($0.price, $0.currency, locale) },
            row("First payment") { day($0.anchorDate) },
            row("Category") { document.category(id: $0.categoryID)?.name ?? "–" },
        ]
        let others = [
            row("Name") { $0.name },
            row("Repeats") { period($0.cycle) },
            row("Price changes") { value in
                value.priceChanges.isEmpty ? "–"
                    : value.priceChanges.map { "\(day($0.effectiveFrom)): \(amount($0.price, $0.currency, locale))" }.joined(separator: "\n")
            },
            row("Price since") { day($0.currentPriceSince) },
            row("Price may vary") { $0.isEstimate ? "Yes" : "No" },
            row("Status") { $0.status.displayName },
            row("Stopped on") { day($0.billingStoppedOn) },
            row("Ends") { day($0.endsOn) },
            row("Remind me") { value in
                value.reminderLeadDays.map {
                    $0 == Subscription.noReminder ? "Never" : OboloCore.Settings.reminderLeadText(days: $0)
                } ?? "Default"
            },
            row("Paid with") { text($0.paymentMethod) },
            row("Website") { text($0.website) },
            row("Account page") { text($0.manageURL?.absoluteString) },
            row("Notes") { text($0.notes) },
            row("Icon") { icon($0.icon) },
        ]
        return always + others.filter(\.differs)
    }

    private static func icon(_ icon: Icon) -> String {
        switch icon {
        case .image: "Logo"
        case .emoji(let value): value
        case .symbol(let name): name
        case .letter(let color): "Letter, \(color.rawValue)"
        case .initial: "Letter"
        }
    }

    private static func amount(_ value: Decimal, _ currency: String, _ locale: Locale) -> String {
        MoneyFormatting.amount(value, currency: currency, locale: locale)
    }

    private static func period(_ cycle: BillingCycle) -> String {
        let (count, unit) = cycle.compactPeriod
        return count == 1 ? "/ \(unit.abbreviation)" : "/ \(count) \(unit.abbreviation)"
    }
}
