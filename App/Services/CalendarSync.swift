@preconcurrency import EventKit
import Foundation
import OboloCore

/// One all-day event series per billing schedule segment, in a calendar the user chose.
///
/// Three rules shape everything below:
///
/// - **Never touch an event it did not create.** Every event Obolo writes carries
///   `marker` in its notes, and the sweep that removes orphans only considers events
///   that carry it. An event the user made by hand in the same calendar is not this
///   app's business.
/// - **Reconcile, don't patch.** `reconcile(document:)` computes the set of events the
///   document implies and moves the calendar to it. There is no change log.
/// - **Write as little as possible.** The identifier of a newly created event goes to
///   device-local state. It never enters the portable document.
actor CalendarSync: CalendarSyncHook {

    /// The sentence in every event's notes. Both a warning to the user and this
    /// service's only claim of ownership.
    nonisolated static let marker = "Obolo manages this event. Make changes in the Obolo app."

    /// Only this exact marker establishes ownership. Do not infer it from event titles
    /// or subscription names.
    nonisolated static func hasManagedMarker(in notes: String?) -> Bool {
        guard let notes else { return false }
        return notes.contains(marker)
    }

    /// The picker store stays on the main actor for permission and picker data. The
    /// actor uses a separate store, then resolves the saved calendar identifier again.
    @MainActor private static let pickerStore = EKEventStore()

    /// The sync store belongs to this actor. EventKit reads and writes can block, so
    /// they must not run on the main actor with the interface.
    private let events: any CalendarEventStorage
    private var syncTask: Task<Void, Error>?

    /// Weak: `AppModel` owns this service, and this service writes event identifiers
    /// back into it.
    private weak var model: AppModel?

    init(model: AppModel?, events: sending any CalendarEventStorage = EventKitCalendarStorage()) {
        self.model = model
        self.events = events
    }

    // MARK: - Access

    static var authorizationStatus: EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .event)
    }

    /// Full access rather than write-only: reconciling means reading back the events
    /// Obolo itself created, so it can update and remove them.
    @MainActor static func requestAccess() async -> Bool {
        (try? await pickerStore.requestFullAccessToEvents()) ?? false
    }

    /// The calendars the picker offers: writable only, iCloud first.
    ///
    /// iCloud first because it is the one source that reaches the user's phone, which
    /// is the entire reason this feature exists. "On My Mac" syncs nowhere.
    @MainActor static func calendars() -> [EKCalendar] {
        pickerStore.calendars(for: .event)
            .filter(\.allowsContentModifications)
            .sorted { left, right in
                let leftRank = sourceRank(left.source)
                let rightRank = sourceRank(right.source)
                if leftRank != rightRank { return leftRank < rightRank }
                let sources = (left.source?.title ?? "").localizedCaseInsensitiveCompare(right.source?.title ?? "")
                if sources != .orderedSame { return sources == .orderedAscending }
                return left.title.localizedCaseInsensitiveCompare(right.title) == .orderedAscending
            }
    }

    private static func sourceRank(_ source: EKSource?) -> Int {
        switch source?.sourceType {
        case .calDAV where source?.title == "iCloud": 0
        case .calDAV, .mobileMe:                      1
        case .exchange:                               2
        case .local:                                  3
        default:                                      4
        }
    }

    // MARK: - Reconcile

    func reconcile(document: StoreDocument) async {
        do {
            try await syncNow(document: document)
        } catch is CancellationError {
            // A newer document will be reconciled by the replacement task.
        } catch {
            await model?.recordCalendarSyncError(error.localizedDescription)
        }
    }

    /// Explicit failures let Settings distinguish a completed sync from a skipped one.
    func syncNow(document: StoreDocument) async throws {
        try await enqueue { try await $0.syncDocument(document) }
    }

    /// Reading and saving identifiers hops to the main actor. Serialize whole
    /// operations so a sync cannot run halfway through a calendar change.
    private func enqueue(_ operation: @escaping @Sendable (isolated CalendarSync) async throws -> Void) async throws {
        let previous = syncTask
        let task = Task {
            _ = await previous?.result
            try Task.checkCancellation()
            try await operation(self)
        }
        syncTask = task
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func syncDocument(_ document: StoreDocument) async throws {
        let settings = document.settings
        guard settings.calendarSyncEnabled else { throw SyncError.disabled }
        guard let identifier = settings.calendarIdentifier else { throw SyncError.noCalendar }
        guard events.hasAccess else { throw SyncError.noAccess }
        guard let target = events.writableCalendar(identifier) else { throw SyncError.unavailableCalendar }

        let (calendar, today, state, pendingDeletion) = await MainActor.run { [weak model] in
            (model?.calendar ?? .autoupdatingCurrent, model?.today ?? Date(),
             model?.deviceState ?? .initial(), model?.subscriptionIDPendingDeletion)
        }
        var referenced: Set<String> = []
        var removed = state.subscriptionsWithCalendarEvents.subtracting(document.subscriptions.map(\.id))
        if let pendingDeletion {
            referenced.formUnion(state.calendarEventSeries(for: pendingDeletion).values)
            removed.remove(pendingDeletion)
        }

        // Known identifiers can be removed even if their series no longer has any
        // occurrence inside the marker sweep window.
        for id in removed {
            try Task.checkCancellation()
            let remaining = await removeDeletedSeries(for: id)
            referenced.formUnion(remaining)
        }

        for subscription in document.subscriptions {
            try Task.checkCancellation()
            // A manual resync holds a snapshot while edits can continue.
            if await model?.keepsCalendarEvents(for: subscription.id) == false { continue }
            let plans = CalendarEventPlan.plans(for: subscription, settings: settings, today: today, calendar: calendar)
            let identifiers = try await syncEvents(
                plans, for: subscription.id, previously: state.calendarEventSeries(for: subscription.id), in: target
            )
            referenced.formUnion(identifiers)
        }

        try Task.checkCancellation()
        // Anything left carrying our marker belongs to a subscription that no longer
        // exists — deleted while the app was closed, or dropped by a restore.
        for identifier in events.managedEventIdentifiers(in: target, around: today)
        where !referenced.contains(identifier) {
            try Task.checkCancellation()
            try? events.removeChecked(identifier: identifier)
        }

        try Task.checkCancellation()
        await model?.recordCalendarSync(at: Date())
    }

    enum SyncError: LocalizedError {
        case disabled, noCalendar, noAccess, unavailableCalendar

        var errorDescription: String? {
            switch self {
            case .disabled: "Turn on calendar sync first."
            case .noCalendar: "Choose a calendar before syncing."
            case .noAccess: "Allow full calendar access in System Settings, then try again."
            case .unavailableCalendar: "The selected calendar is unavailable or read-only. Choose another calendar."
            }
        }
    }

    // MARK: - Teardown

    /// Empties a calendar of everything Obolo put in it, and forgets the identifiers.
    ///
    /// Called when the switch goes off and when the user picks a different calendar —
    /// the two moments `reconcile` cannot cover, because by the time it runs the settings
    /// no longer name the calendar that needs tidying. Leaving the events behind is the
    /// bug this closes: a user who turns sync off and sees the payments still in Calendar
    /// the next morning has no way to get rid of them except by hand.
    ///
    /// Both halves run, not one or the other. The stored identifiers cover events whose
    /// series has moved outside any sensible date window; the marker sweep covers events
    /// whose identifier local state lost — a restore from an older backup, a duplicate
    /// that dropped it.
    func removeAllManagedEvents(from calendarIdentifier: String?) async {
        do {
            try await removeAllManagedEventsReporting(from: calendarIdentifier)
        } catch {
            await model?.recordCalendarSyncError(error.localizedDescription)
        }
    }

    func removeAllManagedEventsReporting(from calendarIdentifier: String?) async throws {
        try await enqueue { try await $0.clearEvents(from: calendarIdentifier) }
    }

    private func clearEvents(from calendarIdentifier: String?) async throws {
        guard events.hasAccess else { throw SyncError.noAccess }
        guard let model else { return }
        let snapshot = await MainActor.run {
            (model.allCalendarEventIdentifiers, model.today)
        }
        for identifier in snapshot.0 {
            try Task.checkCancellation()
            try events.removeChecked(identifier: identifier)
        }
        if let calendarIdentifier {
            guard let target = events.writableCalendar(calendarIdentifier) else {
                throw SyncError.unavailableCalendar
            }
            for identifier in events.managedEventIdentifiers(in: target, around: snapshot.1) {
                try Task.checkCancellation()
                try events.removeChecked(identifier: identifier)
            }
        }
        await model.clearCalendarEventIdentifiers()
        await model.recordCalendarSync(at: nil)
    }

    /// Final deletion runs in the same queue as automatic and manual syncs.
    func removeManagedEvents(for id: Subscription.ID) async {
        try? await enqueue { service in
            guard service.events.hasAccess else { return }
            _ = await service.removeDeletedSeries(for: id)
        }
    }

    /// Keep failed IDs on disk and out of the orphan sweep for this pass.
    private func removeDeletedSeries(for id: Subscription.ID) async -> Set<String> {
        guard let model else { return [] }
        let (keep, ids) = await MainActor.run {
            (model.keepsCalendarEvents(for: id), Set(model.deviceState.calendarEventSeries(for: id).values))
        }
        guard !keep else { return ids }
        let removed = ids.filter { removeIfPossible($0) }
        if !removed.isEmpty { await model.finishCalendarCleanup(for: id, removed: removed) }
        return ids.subtracting(removed)
    }

    /// A user can move an old series to a calendar that later becomes
    /// read-only. Cleanup must never prevent updates to the remaining series.
    private func removeIfPossible(_ identifier: String) -> Bool {
        guard !Task.isCancelled else { return false }
        do {
            try events.removeChecked(identifier: identifier)
            return true
        } catch {
            return false
        }
    }

    // MARK: One subscription

    private func syncEvents(
        _ plans: [CalendarEventPlan], for id: Subscription.ID, previously stored: [String: String], in target: EKCalendar
    ) async throws -> [String] {
        var identifiers = stored
        let keys = Set(plans.map(\.key))
        for (key, identifier) in stored where !keys.contains(key) {
            if removeIfPossible(identifier) { identifiers[key] = nil }
        }

        do {
            for plan in plans {
                try Task.checkCancellation()
                identifiers[plan.key] = try events.syncEvent(plan, identifiedBy: stored[plan.key], in: target)
            }
        } catch {
            // Writes already committed before a failure or cancellation must survive a retry.
            await saveSeries(identifiers, for: id)
            throw error
        }
        if identifiers != stored {
            await saveSeries(identifiers, for: id)
        }
        return Array(identifiers.values)
    }

    private func saveSeries(_ identifiers: [String: String], for id: Subscription.ID) async {
        guard let model, await model.recordCalendarEventSeries(identifiers, for: id) == false else { return }
        // A delete became permanent while EventKit was writing. These new IDs
        // could be years outside the sweep, so clean them up before leaving the queue.
        let ids = Set(identifiers.values)
        let removed = ids.filter { removeIfPossible($0) }
        await model.finishCalendarCleanup(for: id, removed: removed, retry: ids.subtracting(removed))
    }
}

// MARK: - EventKit

/// Owned exclusively by the sync actor. Tests can exercise a full reconciliation
/// with an in-memory calendar and simulated EventKit failures.
protocol CalendarEventStorage {
    var hasAccess: Bool { get }
    func writableCalendar(_ identifier: String) -> EKCalendar?
    func removeChecked(identifier: String) throws
    func syncEvent(_ plan: CalendarEventPlan, identifiedBy identifier: String?, in target: EKCalendar) throws -> String?
    func managedEventIdentifiers(in target: EKCalendar, around today: Date) -> [String]
}

private final class EventKitCalendarStorage: CalendarEventStorage {
    private let store = EKEventStore()
    var hasAccess: Bool { CalendarSync.authorizationStatus == .fullAccess }

    func writableCalendar(_ identifier: String) -> EKCalendar? {
        guard let target = store.calendar(withIdentifier: identifier), target.allowsContentModifications else { return nil }
        return target
    }

    /// Resolves by identifier and removes the whole series.
    ///
    /// By identifier rather than from an occurrence in hand: `events(matching:)` vends
    /// occurrences, and removing a middle one with `.futureEvents` would leave every
    /// earlier occurrence in place.
    func removeChecked(identifier: String) throws {
        guard let event = store.event(withIdentifier: identifier), CalendarSync.hasManagedMarker(in: event.notes) else { return }
        try store.remove(event, span: event.hasRecurrenceRules ? .futureEvents : .thisEvent, commit: true)
    }

    func syncEvent(_ plan: CalendarEventPlan, identifiedBy identifier: String?, in target: EKCalendar) throws -> String? {
        let existing = identifier.flatMap { store.event(withIdentifier: $0) }
        if let existing, CalendarSync.hasManagedMarker(in: existing.notes) {
            if existing.calendar?.calendarIdentifier == target.calendarIdentifier {
                guard plan.differs(from: existing) else { return existing.eventIdentifier }
                let wasRecurring = existing.hasRecurrenceRules
                plan.apply(to: existing)
                try store.save(existing, span: wasRecurring ? .futureEvents : .thisEvent, commit: true)
                return existing.eventIdentifier
            }
            try store.remove(existing, span: existing.hasRecurrenceRules ? .futureEvents : .thisEvent, commit: true)
        }

        let event = EKEvent(eventStore: store)
        event.calendar = target
        plan.apply(to: event)
        try store.save(event, span: .thisEvent, commit: true)
        return event.eventIdentifier
    }

    // MARK: The sweep window

    /// How far either side of today the sweep looks, in years.
    ///
    /// Five, because a two-year cycle is one of the cadences this app offers: a window of
    /// ±400 days can contain no occurrence at all of an event that charges every other
    /// January, so the orphan left behind by a deleted two-year subscription was
    /// invisible to the sweep and stayed in the user's calendar forever.
    private static let sweepYears = 5

    /// How many years one predicate may span.
    ///
    /// EventKit caps `predicateForEvents(withStart:end:calendars:)` at four years and
    /// quietly truncates a longer range rather than refusing it, so the ten-year window
    /// above is asked for in chunks that stay under the cap.
    private static let maximumPredicateYears = 2

    /// Every event in `target` that Obolo created, over ±`sweepYears`, deduplicated.
    ///
    /// Identifiers rather than events: `events(matching:)` vends one object per
    /// occurrence, and the same series turns up in several chunks. The identifier is what
    /// the removal resolves by anyway.
    func managedEventIdentifiers(in target: EKCalendar, around today: Date) -> [String] {
        let calendar = Calendar(identifier: .gregorian)
        guard
            let windowStart = calendar.date(byAdding: .year, value: -Self.sweepYears, to: today),
            let windowEnd = calendar.date(byAdding: .year, value: Self.sweepYears, to: today)
        else { return [] }

        var found: [String] = []
        var seen: Set<String> = []
        var chunkStart = windowStart

        while chunkStart < windowEnd {
            guard !Task.isCancelled else { return found }
            let chunkEnd = min(
                calendar.date(byAdding: .year, value: Self.maximumPredicateYears, to: chunkStart) ?? windowEnd,
                windowEnd
            )
            // A zero-length or backwards chunk would loop forever.
            guard chunkEnd > chunkStart else { break }

            let predicate = store.predicateForEvents(withStart: chunkStart, end: chunkEnd, calendars: [target])
            for event in store.events(matching: predicate) {
                guard
                    let identifier = event.eventIdentifier,
                    CalendarSync.hasManagedMarker(in: event.notes),
                    seen.insert(identifier).inserted
                else { continue }
                found.append(identifier)
            }
            chunkStart = chunkEnd
        }
        return found
    }
}

// MARK: - The event a subscription implies

/// The desired state of one calendar event, computed from a subscription.
///
/// Separated from the store work so the comparison that stops the update→reconcile
/// loop is a plain value comparison, and so the mapping from a billing cycle to an
/// `EKRecurrenceRule` sits in one readable place.
struct CalendarEventPlan {
    let key: String
    let title: String
    let start: Date
    let end: Date
    let notes: String
    /// The repeat rule, as `OboloCore` computes it. Never worked out here: the
    /// month-end clamp that keeps a 31 January plan on the last day of February is the
    /// part that can be wrong, and it is proved by the Core tests against the same
    /// schedule the rest of the app reads.
    let recurrence: RecurrencePlan
    let occurrenceCount: Int?
    let alarmOffsets: [TimeInterval]
    /// The calendar the plan was computed in, kept so the comparison below asks the same
    /// question the same way. A day is a calendar's idea, not a number of seconds.
    let calendar: Calendar

    static func plans(for subscription: Subscription, settings: Settings, today: Date, calendar: Calendar) -> [Self] {
        guard subscription.status.isBilling else { return [] }
        let periods = subscription.billingPeriodStarts
        let starts = periods.map { $0.startOfDay(in: calendar) }
        let anchors = subscription.scheduleAnchors(calendar: calendar)
        guard !anchors.isEmpty else { return [] }
        var anchorIndex = 0
        return starts.enumerated().map { index, day in
            // A new price needs a separate event even when its first charge fell
            // on a clamped renewal. Keep the existing recurrence in that case.
            while anchorIndex + 1 < anchors.count, anchors[anchorIndex + 1] <= day {
                anchorIndex += 1
            }
            return Self(
                key: index == 0 ? DeviceState.originalCalendarEventKey : periods[index].isoDate,
                start: day, endExclusive: index + 1 < starts.count ? starts[index + 1] : nil,
                anchor: anchors[anchorIndex], subscription: subscription,
                settings: settings, today: today, calendar: calendar
            )
        }
    }

    private init(
        key: String, start day: Date, endExclusive: Date?, anchor: Date,
        subscription: Subscription, settings: Settings, today: Date, calendar: Calendar
    ) {
        self.key = key
        self.calendar = calendar
        let cycle = subscription.cycle
        let preceding = RenewalSchedule.paymentsMade(anchor: anchor, cycle: cycle, today: day, calendar: calendar)
        occurrenceCount = endExclusive.map {
            RenewalSchedule.paymentsMade(anchor: anchor, cycle: cycle, today: $0, calendar: calendar) - preceding
        }
        let next = RenewalSchedule.nextPayment(anchor: anchor, cycle: cycle, today: max(today, day), calendar: calendar)
        let occurrence: Date
        if let endExclusive, next >= endExclusive, let occurrenceCount {
            // A completed period keeps the alarm offset of its last charge.
            occurrence = RenewalSchedule.occurrence(
                index: preceding + occurrenceCount - 1, anchor: anchor, cycle: cycle, calendar: calendar
            )
        } else {
            occurrence = next
        }

        // "💳 Netflix · €13.99" — the amount as charged, in its own currency, so the
        // event matches the line that will appear on the statement.
        let charge = subscription.price(on: day, calendar: calendar)
        let amount = MoneyFormatting.amount(charge.price, currency: charge.currency, estimate: subscription.isEstimate)
        title = "💳 \(subscription.name) · \(amount)"

        // All-day, so it reads as a marker on the day rather than an appointment at a
        // made-up hour. One day, not two: `end` is the last second of the same day.
        start = day
        end = calendar.date(byAdding: .day, value: 1, to: day)?.addingTimeInterval(-1)
            ?? day.addingTimeInterval(86_399)

        let userNotes = subscription.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        notes = userNotes.isEmpty ? CalendarSync.marker : "\(userNotes)\n\n\(CalendarSync.marker)"

        recurrence = RecurrencePlan.plan(for: cycle, anchor: anchor, calendar: calendar)

        // The alert offsets are relative to the occurrence's start, which for an all-day
        // event is midnight — so the reminder hour has to be added back on.
        //
        // "Three days before at 9 am" is a wall clock time on a calendar day, and neither
        // half survives plain seconds. Three days is 259,200 seconds only when no clock
        // change falls inside them, and 9 am is 32,400 seconds after midnight only when
        // the two share an offset from UTC. So the day is stepped with the calendar, the
        // hour is set on that day with the calendar, and the offset is whatever interval
        // that moment turns out to be from the occurrence.
        //
        // Honest about what this cannot do: EventKit stores a recurring alarm as one
        // fixed `TimeInterval` from the event start, and every occurrence of the series
        // gets that same interval. No single offset can hold 9 am across every future
        // DST relationship, because the relationship changes twice a year. What is
        // computed here is correct for the *next* occurrence, which is the one about to
        // fire, and `reconcile` recomputes and re-applies it on every run — so a clock
        // change moves the alarm back to 9 am well before the occurrence it would have
        // missed by an hour.
        let hour = settings.notificationTime.hour ?? 9
        let minute = settings.notificationTime.minute ?? 0
        alarmOffsets = (subscription.remindersEnabled ? settings.calendarAlertOffsetsDays : [])
            .sorted()
            .map { leadDays in
                let leadDay = calendar.date(byAdding: .day, value: -leadDays, to: occurrence) ?? occurrence
                let moment = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: leadDay)
                    ?? leadDay.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
                return moment.timeIntervalSince(occurrence)
            }
    }

    func apply(to event: EKEvent) {
        event.title = title
        event.isAllDay = true
        event.startDate = start
        event.endDate = end
        event.notes = notes
        event.recurrenceRules = occurrenceCount == 1 ? nil : [RecurrenceRule.make(recurrence, occurrenceCount: occurrenceCount)]

        for alarm in event.alarms ?? [] { event.removeAlarm(alarm) }
        for offset in alarmOffsets { event.addAlarm(EKAlarm(relativeOffset: offset)) }
    }

    /// Whether the stored event has drifted from what the document now says.
    ///
    /// Deliberately narrow: it compares the fields this service writes and nothing
    /// else, so a colour or an invitee the user added by hand does not count as drift
    /// and does not get overwritten on the next edit.
    func differs(from event: EKEvent) -> Bool {
        if event.title != title { return true }
        if event.isAllDay != true { return true }
        if !sameDay(event.startDate, start) { return true }
        if !sameDay(event.endDate, end) { return true }
        if (event.notes ?? "") != notes { return true }

        // The repeat rule, in full. An event written by a build that had no month-end
        // clamp carries a plain "every month" rule and is exactly the drift worth
        // catching: it differs here, so reconcile re-applies the plan to it with
        // `span: .futureEvents` and the series is corrected from here on.
        let rules = event.recurrenceRules ?? []
        if occurrenceCount == 1 {
            if !rules.isEmpty { return true }
        } else {
            guard rules.count == 1, let rule = rules.first else { return true }
            if !RecurrenceRule.matches(rule, recurrence, occurrenceCount: occurrenceCount) { return true }
        }

        let existing = (event.alarms ?? []).map(\.relativeOffset).sorted()
        if existing.count != alarmOffsets.count { return true }
        return zip(existing, alarmOffsets.sorted()).contains { abs($0 - $1) > 1 }
    }

    /// EventKit normalises an all-day event's dates to its own time zone, so the exact
    /// instants come back different from the ones that went in. The day is what was
    /// meant, and the day is what is compared.
    ///
    /// Asked of the calendar, not of the clock. "Within 86,400 seconds" is not "the same
    /// day": it called two genuinely different days the same one whenever the pair
    /// straddled midnight by less than a day, and on the two nights a year the clocks
    /// move it got the width of the day itself wrong. Either way the event stopped being
    /// rewritten when it should have been, or was rewritten when it should not.
    private func sameDay(_ left: Date?, _ right: Date) -> Bool {
        guard let left else { return false }
        return calendar.isDate(left, inSameDayAs: right)
    }
}
