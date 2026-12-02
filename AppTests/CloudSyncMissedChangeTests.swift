import CloudKit
import Foundation
import OboloCore
import Testing

/// The decisions behind issue #38's missed change, in the orders CKSyncEngine may bring its
/// events. Its event types can't be made outside it, so what each one decides is tested here.
@Suite("Changes a sync must not miss")
struct CloudSyncMissedChangeTests {
    private static let before = Date(timeIntervalSince1970: 1_700_000_000)
    private static let later = Date(timeIntervalSince1970: 1_700_000_600)

    private func synced(_ name: String, id: UUID = UUID()) -> SyncedSubscription {
        SyncedSubscription(Subscription(
            id: id, name: name, categoryID: Category.fallbackID, price: 5, currency: "EUR", cycle: .monthly, createdAt: Self.before
        ))
    }

    private func merged() -> CloudSyncStateFile {
        var state = CloudSyncStateFile(baseDocument: SyncedDocument(document: .initial()))
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.lastSuccessfulSyncAt = Self.before
        return state
    }

    private func record(_ value: SyncedSubscription) throws -> CKRecord {
        try CloudKitRecordCodec.makeRecord(
            for: .subscription(value), systemFields: nil, iconsDirectory: FileManager.default.temporaryDirectory
        )
    }

    /// As a newer Obolo would write it: this one can't read it.
    private func newer(_ value: SyncedSubscription) throws -> CKRecord {
        let record = try record(value)
        record[CloudKitRecordCodec.payloadKey] = Data("{\"fromTheFuture\":true}".utf8)
        return record
    }

    private func reloaded(_ state: CloudSyncStateFile) throws -> CloudSyncStateFile {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            .appending(path: "cloud-sync.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CloudSyncStateStore(url: url)
        try store.save(state)
        return try #require(try store.load())
    }

    // MARK: A zone error, then a finished fetch

    @Test("After a zone error, a finished fetch is neither a success nor up to date, until the zone is read",
          arguments: [CKError.Code.networkFailure, .zoneBusy, .internalError])
    func zoneError(_ error: CKError.Code) throws {
        var state = merged()
        state.noteZoneFetch(error: error)
        state = try reloaded(state)
        #expect(state.phase != .current)
        let stamped = state.recordSuccessfulSync(at: Self.later)
        #expect(!stamped && state.lastSuccessfulSyncAt == Self.before)
        state.noteZoneFetch(error: nil)
        #expect(state.phase == .current)
        let stampedAfter = state.recordSuccessfulSync(at: Self.later)
        #expect(stampedAfter && state.lastSuccessfulSyncAt == Self.later)
    }

    @Test("A zone that is yet to be made is no failure")
    func freshZone() {
        var state = merged()
        state.zoneCreated = false
        state.noteZoneFetch(error: .zoneNotFound)
        #expect(state.phase == .current)
        // Nor is anything before the first merge, which has its own.
        var first = CloudSyncStateFile(baseDocument: SyncedDocument(document: .initial()))
        first.noteZoneFetch(error: .networkFailure)
        #expect(first.zoneFetchError == nil)
    }

    @Test("A fetched batch that waits is neither a success nor up to date")
    func waitingBatch() throws {
        var state = merged()
        let kept = try state.ingest(saved: [try record(synced("New"))], deleted: [])
        #expect(kept && state.phase == .syncing)
        let stamped = state.recordSuccessfulSync(at: Self.later)
        #expect(!stamped)
    }

    // MARK: Unread records

    @Test("A record that doesn't decode waits, with the token, and blocks nothing else of its batch")
    func unread() throws {
        var state = merged()
        let future = synced("From the future"), plain = synced("Plain"), gone = synced("Gone")
        let kept = try state.ingest(
            saved: [try newer(future), try record(plain)], deleted: [CloudKitRecordCodec.recordID(for: .subscription(gone.id))]
        )
        #expect(kept)
        #expect(state.fetchedSubscriptionChanges.map(\.recordID).contains(.subscription(plain.id)))
        #expect(state.hasUnreadRecords)
        state = try reloaded(state)
        #expect(state.hasUnreadRecords && state.acceptsToken(firstFetchFailed: false))
        // Merged, the others are in; this one still isn't.
        state.pendingRemoteDocument = nil
        state.pendingRemoteRecordIDs = nil
        #expect(state.phase != .current)
        let stamped = state.recordSuccessfulSync(at: Self.later)
        #expect(!stamped)
    }

    @Test("Alone in its batch, it is kept all the same")
    func unreadAlone() throws {
        var state = merged()
        let kept = try state.ingest(saved: [try newer(synced("From the future"))], deleted: [])
        #expect(kept && state.hasUnreadRecords)
        #expect(!state.hasUnappliedRemoteChanges)
    }

    @Test("After an update it is read, and staged like any other")
    func readAgain() throws {
        var state = merged()
        let value = synced("From the future")
        let readable = try record(value)
        let payload = try #require(readable[CloudKitRecordCodec.payloadKey] as? Data)
        _ = try state.ingest(saved: [try newer(value)], deleted: [])
        // Still unreadable: it stays.
        let none = state.readUnreadRecords()
        #expect(!none && state.hasUnreadRecords)
        // The same bytes, in an Obolo that knows them.
        let name = CloudKitRecordCodec.recordID(for: .subscription(value.id)).recordName
        state.unreadRecords?[name]?.payload = payload
        state = try reloaded(state)
        let some = state.readUnreadRecords()
        #expect(some && !state.hasUnreadRecords)
        #expect(state.pendingRemoteDocument?.subscriptions.contains { $0.id == value.id } == true)
        #expect(state.recordSystemFields[name] != nil)
    }

    @Test("A newer version that reads, or a deletion, takes its place")
    func superseded() throws {
        let value = synced("One")
        var state = merged()
        _ = try state.ingest(saved: [try newer(value)], deleted: [])
        _ = try state.ingest(saved: [try record(value)], deleted: [])
        #expect(!state.hasUnreadRecords)
        _ = try state.ingest(saved: [try newer(value)], deleted: [])
        #expect(state.hasUnreadRecords)
        _ = try state.ingest(saved: [], deleted: [CloudKitRecordCodec.recordID(for: .subscription(value.id))])
        #expect(!state.hasUnreadRecords)
    }

    @Test("Before the first merge it still stops the fetch: a review must be whole")
    func unreadFirst() throws {
        var state = CloudSyncStateFile(baseDocument: SyncedDocument(document: .initial()))
        #expect(throws: (any Error).self) { _ = try state.ingest(saved: [try newer(synced("One"))], deleted: []) }
        #expect(!state.acceptsToken(firstFetchFailed: true))
    }

    @Test("A logo that can't be read loses the logo, not its record")
    func unreadableLogo() throws {
        let id = UUID()
        var value = synced("With a logo", id: id)
        value.icon = .image("\(id.uuidString).png")
        let record = try record(value)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path(percentEncoded: false))
        defer { try? FileManager.default.removeItem(at: file) }
        record[CloudKitRecordCodec.iconAssetKey] = CKAsset(fileURL: file)
        let decoded = try CloudKitRecordCodec.decode(record)
        #expect(decoded.record == .subscription(value) && decoded.iconData == nil)
    }

    // MARK: Batches around a merge

    @Test("A batch that comes while another merges waits for its own merge, and is not undone by it")
    func batchesAroundAMerge() throws {
        var state = merged()
        let first = synced("First"), second = synced("Second")
        _ = try state.ingest(saved: [try record(first)], deleted: [])
        let merging = try #require(state.pendingRemoteDocument), base = state.baseDocument
        // The app merges the first; the second arrives before the engine has finished with it.
        let result = try SyncMerge.merge(base: base, local: base, remote: merging, today: Self.later, calendar: .current)
        _ = try state.ingest(saved: [try record(second)], deleted: [])
        state.finishRemoteMerge(with: result, merged: merging, localDocument: result.document, iconFingerprints: [:])
        #expect(state.baseDocument == merging)
        #expect(state.hasUnappliedRemoteChanges && state.pendingRemoteDocument?.subscriptions.contains { $0.id == second.id } == true)
        // Not taken for something deleted here.
        #expect(!state.pendingChanges.contains(.delete(.subscription(second.id))))
        #expect(!state.canSendRecords)
        // Its own merge ends it.
        let next = try #require(state.pendingRemoteDocument)
        let final = try SyncMerge.merge(base: state.baseDocument, local: result.document, remote: next, today: Self.later, calendar: .current)
        state.finishRemoteMerge(with: final, merged: next, localDocument: final.document, iconFingerprints: [:])
        #expect(!state.hasUnappliedRemoteChanges && final.document.subscriptions.contains { $0.id == second.id })
    }

    // MARK: Scope

    @Test("A test build's fetch is never of no zone at all, whatever was asked; only a wait for approval reads nothing")
    func scope() {
        let zone = CloudKitRecordCodec.zoneID, other = CKRecordZone.ID(zoneName: "Other")
        for asked: CKSyncEngine.FetchChangesOptions.Scope in [.all, .zoneIDs([zone]), .zoneIDs([]), .zoneIDs([other]), .allExcluding([zone])] {
            let scope = CloudSyncFetchScope(asked: asked, needsApproval: false, isIsolated: true).scope
            #expect(scope.contains(zone) && !scope.contains(other))
            #expect(!CloudSyncFetchScope(asked: asked, needsApproval: true, isIsolated: true).scope.contains(zone))
            // The Mac's own builds ask for what they are asked for.
            #expect(CloudSyncFetchScope(asked: asked, needsApproval: false, isIsolated: false).scope == asked)
        }
        #expect(!CloudSyncFetchScope(asked: .all, needsApproval: true, isIsolated: false).scope.contains(zone))
    }

    // MARK: Two engines

    private final class FakeEngine: Sendable {}

    @Test("The first engine is cancelled before the second is made")
    func swap() async {
        let old = FakeEngine()
        nonisolated(unsafe) var order: [String] = []
        let new = await CloudSyncEngineSwap.replace(old) { engine in
            #expect(engine === old)
            order.append("cancelled")
        } make: {
            order.append("made")
            return FakeEngine()
        }
        #expect(order == ["cancelled", "made"] && new !== old)
        order = []
        _ = await CloudSyncEngineSwap.replace(FakeEngine?.none) { _ in order.append("cancelled") } make: { FakeEngine() }
        #expect(order.isEmpty)
    }

    // MARK: Looking again

    @Test("One fetch at a time when the app comes forward: after the first merge, at most once a minute")
    func fetches() {
        var waiting = merged()
        waiting.accountNeedsApproval = true
        let first = CloudSyncStateFile(baseDocument: SyncedDocument(document: .initial()))
        #expect(CloudSyncActiveFetch.isDue(merged(), last: nil, now: Self.later))
        #expect(!CloudSyncActiveFetch.isDue(waiting, last: nil, now: Self.later))
        #expect(!CloudSyncActiveFetch.isDue(first, last: nil, now: Self.later) && !CloudSyncActiveFetch.isDue(nil, last: nil, now: Self.later))
        #expect(!CloudSyncActiveFetch.isDue(merged(), last: Self.later.addingTimeInterval(-59), now: Self.later))
        #expect(CloudSyncActiveFetch.isDue(merged(), last: Self.later.addingTimeInterval(-60), now: Self.later))
        // A clock that was set back doesn't stop it.
        #expect(CloudSyncActiveFetch.isDue(merged(), last: Self.later.addingTimeInterval(3_600), now: Self.later))
    }

    @Test("A state file from before loads, and is what it was")
    func olderFile() throws {
        var state = merged()
        state.baseDocument.subscriptions = [synced("One")]
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "cloud-sync.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = CloudSyncStateStore(url: url)
        try store.save(state)
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for key in ["unreadRecords", "zoneFetchError"] { json.removeValue(forKey: key) }
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let loaded = try #require(try store.load())
        #expect(loaded.phase == .current && !loaded.hasUnreadRecords && loaded.baseDocument == state.baseDocument)
    }

    @Test("A fetch or a send that ends with the zone unread says syncing, never up to date")
    func cycleEndWithUnreadZone() {
        #expect(CloudKitSyncService.phase(.current, zoneUnread: true) == .syncing)
        #expect(CloudKitSyncService.phase(.current, zoneUnread: false) == .current)
        for phase in [CloudSyncPhase.syncing, .failed, .paused] {
            #expect(CloudKitSyncService.phase(phase, zoneUnread: true) == phase)
        }
    }
}
