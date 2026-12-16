import EventKit
import Foundation
import OboloCore
import os
import Testing

/// No EventKit permissions, fetches or commits. Only the calendar passed through
/// the service is real, and it stays in memory.
private final class TestCalendarStorage: CalendarEventStorage, Sendable {
    let hasAccess = true
    let blocked = OSAllocatedUnfairLock(initialState: Set<String>())
    let removed = OSAllocatedUnfairLock(initialState: [String]())
    let writes = OSAllocatedUnfairLock(initialState: [String]())
    let orphans: [String]
    let beforeWrite: @Sendable () throws -> Void

    init(orphans: [String] = [], beforeWrite: @escaping @Sendable () throws -> Void = {}) {
        self.orphans = orphans
        self.beforeWrite = beforeWrite
    }

    func writableCalendar(_ identifier: String) -> EKCalendar? {
        EKCalendar(for: .event, eventStore: EKEventStore())
    }

    func removeChecked(identifier: String) throws {
        if blocked.withLock({ $0.contains(identifier) }) { throw CocoaError(.fileWriteNoPermission) }
        removed.withLock { $0.append(identifier) }
    }

    func syncEvent(_ plan: CalendarEventPlan, identifiedBy identifier: String?, in target: EKCalendar) throws -> String? {
        try beforeWrite()
        writes.withLock { $0.append(plan.title) }
        return identifier ?? "new-\(plan.key)"
    }

    func managedEventIdentifiers(in target: EKCalendar, around today: Date) -> [String] { orphans }
}

@MainActor
@Suite("Calendar cleanup")
struct CalendarCleanupTests {
    private func snapshot(_ model: AppModel) -> StoreDocument {
        var document = model.document
        document.settings.calendarSyncEnabled = true
        document.settings.calendarIdentifier = "test"
        return document
    }

    @Test("A failed deletion, obsolete price and orphan cannot block live updates or later cleanup")
    func retriesFailedRemovals() async throws {
        let fixture = TestFixture()
        defer { fixture.remove() }
        var initial = fixture.document
        initial.settings.autoUpdateRates = false
        let model = fixture.makeModel(document: initial)
        let gone = model.add(fixture.subscription(name: "Old plan"))
        let live = model.add(fixture.subscription(name: "Music"))
        let extra = model.add(fixture.subscription(name: "Video"))
        model.recordCalendarEventSeries(["original": "locked", "2008-02-01": "ancient"], for: gone.id)
        model.recordCalendarEventSeries(["original": "active", "2010-02-01": "obsolete"], for: live.id)
        model.delete(gone.id)
        model.delete(extra.id)
        model.undoDelete()

        // Simulate quitting before any queued deletion could run.
        try await model.flushSave()
        let persisted = try await fixture.deviceStateStore.load()
        #expect(persisted.calendarEventSeries(for: gone.id).count == 2)
        let reopened = fixture.makeModel()
        await reopened.load()
        let events = TestCalendarStorage(orphans: ["locked-orphan", "orphan", "active"])
        events.blocked.withLock { $0 = ["locked", "obsolete", "locked-orphan"] }
        let sync = CalendarSync(model: reopened, events: events)
        try await sync.syncNow(document: snapshot(reopened))

        #expect(reopened.lastCalendarSyncAt != nil)
        #expect(reopened.calendarSyncError == nil)
        #expect(events.writes.withLock { $0.count } == 2)
        #expect(events.removed.withLock { Set($0) } == ["ancient", "orphan"])
        #expect(reopened.deviceState.calendarEventSeries(for: gone.id) == ["original": "locked"])
        #expect(reopened.deviceState.calendarEventSeries(for: live.id)["2010-02-01"] == "obsolete")

        events.blocked.withLock { $0.removeAll() }
        try await sync.syncNow(document: snapshot(reopened))
        #expect(reopened.deviceState.calendarEventSeries(for: gone.id).isEmpty)
        #expect(reopened.deviceState.calendarEventSeries(for: live.id) == ["original": "active"])
        #expect(events.removed.withLock { Set($0) } == ["locked", "ancient", "obsolete", "locked-orphan", "orphan"])
    }

    @Test("Queued removal respects Undo, retains failed IDs and clears only successful deletions")
    func queuedRemoval() async throws {
        let fixture = TestFixture()
        defer { fixture.remove() }
        let model = fixture.makeModel()
        let plan = model.add(fixture.subscription(name: "Music"))
        let other = model.add(fixture.subscription(name: "Video"))
        let events = TestCalendarStorage()
        let sync = CalendarSync(model: model, events: events)
        let ids = ["original": "first", "2009-04-01": "second"]
        model.recordCalendarEventSeries(ids, for: plan.id)
        model.delete(plan.id)
        await sync.removeManagedEvents(for: plan.id)
        #expect(events.removed.withLock { $0.isEmpty })
        model.delete(other.id)
        events.blocked.withLock { $0 = ["second"] }
        await sync.removeManagedEvents(for: plan.id)
        try await model.flushSave()
        let state = try await fixture.deviceStateStore.load()
        #expect(state.calendarEventSeries(for: plan.id) == ["2009-04-01": "second"])
        events.blocked.withLock { $0.removeAll() }
        await sync.removeManagedEvents(for: plan.id)
        #expect(model.allCalendarEventIdentifiers.isEmpty)
        #expect(events.removed.withLock { $0 } == ["first", "second"])
    }

    @Test("A manual sync finishing after Undo expires cleans up its late event", arguments: [false, true])
    func deletionDuringWrite(removalBlocked: Bool) async throws {
        let fixture = TestFixture()
        defer { fixture.remove() }
        let model = fixture.makeModel()
        let plan = model.add(fixture.subscription(name: "Music"))
        let (started, signal) = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let events = TestCalendarStorage {
            signal.yield()
            guard resume.wait(timeout: .now() + 5) == .success else { throw CancellationError() }
        }
        let sync = CalendarSync(model: model, events: events)
        if removalBlocked { events.blocked.withLock { $0 = ["new-original"] } }
        model.calendarService = sync
        let document = snapshot(model)
        let resync = Task {
            defer { signal.finish() }
            try await sync.syncNow(document: document)
        }
        for await _ in started { break }
        model.delete(plan.id)
        let other = model.add(fixture.subscription(name: "Other"))
        model.delete(other.id)
        resume.signal()
        try await resync.value
        if removalBlocked {
            #expect(model.deviceState.calendarEventIdentifier(for: plan.id) == nil)
            #expect(model.allCalendarEventIdentifiers == ["new-original"])
            events.blocked.withLock { $0.removeAll() }
            await sync.removeManagedEvents(for: plan.id)
        }
        #expect(model.deviceState.calendarEventSeries(for: plan.id).isEmpty)
        #expect(events.removed.withLock { $0 } == ["new-original"])
        try await sync.syncNow(document: document)
        #expect(events.writes.withLock { $0.count } == 1)
    }
}
