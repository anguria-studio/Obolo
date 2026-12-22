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

    private actor AccountStatus {
        private(set) var value = CKAccountStatus.noAccount

        func signIn() { value = .available }
    }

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

    private func damaged(_ value: SyncedSubscription) throws -> CKRecord {
        let record = try record(value)
        record[CloudKitRecordCodec.payloadKey] = Data("{\"subscription\":".utf8)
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

    @Test("An upload rejection survives a restart and an unrelated successful send")
    func rejectedUpload() throws {
        var state = merged()
        let failed = SyncChange.save(.subscription(synced("Retry me")))
        let saved = SyncChange.save(.subscription(synced("Saved")))
        state.enqueue(SyncChangeSet(changes: [failed, saved]))
        let failedID = CloudKitRecordCodec.recordID(for: failed.recordID)
        state.noteRecordSend(failedID, error: CKError(.quotaExceeded))
        state.acknowledgeSentChange(saved, systemFields: nil)
        state = try reloaded(state)
        #expect(state.changesToSend == [failed])
        #expect(state.phase == .failed && state.phaseMessage?.contains("storage is full") == true)
        let stampedWhileRejected = state.recordSuccessfulSync(at: Self.later)
        #expect(!stampedWhileRejected && state.lastSuccessfulSyncAt == Self.before)

        state.noteRecordSend(failedID, error: CKError(.networkUnavailable))
        #expect(state.phase == .syncing)
        let stampedWhileRetrying = state.recordSuccessfulSync(at: Self.later)
        #expect(!stampedWhileRetrying)
        state.acknowledgeSentChange(failed, systemFields: nil)
        let stampedAfterRetry = state.recordSuccessfulSync(at: Self.later)
        #expect(stampedAfterRetry && state.phase == .current)
    }

    @Test("A failed zone upload prevents a successful cycle until it recovers")
    func rejectedZoneUpload() throws {
        var state = merged()
        state.zoneSendError = CloudSyncStateFile.SendFailure(CKError(.quotaExceeded))
        state = try reloaded(state)
        #expect(state.phase == .failed)
        let stampedWhileRejected = state.recordSuccessfulSync(at: Self.later)
        #expect(!stampedWhileRejected)
        state.zoneSendError = nil
        let stampedAfterRetry = state.recordSuccessfulSync(at: Self.later)
        #expect(stampedAfterRetry)
    }

    @Test("An upload error clears when an applied merge no longer needs that upload")
    func canceledRejectedUpload() throws {
        var state = merged()
        let value = synced("A plan already in iCloud")
        let change = SyncChange.save(.subscription(value))
        state.enqueue(SyncChangeSet(changes: [change]))
        state.noteRecordSend(CloudKitRecordCodec.recordID(for: change.recordID), error: CKError(.quotaExceeded))

        _ = try state.ingest(saved: [try record(value)], deleted: [])
        let remote = try #require(state.pendingRemoteDocument)
        let local = state.baseDocument.applying(SyncChangeSet(changes: [change]))
        let result = try SyncMerge.merge(
            base: state.baseDocument, local: local, remote: remote, today: Self.later, calendar: .current
        )
        state.finishRemoteMerge(with: result, localDocument: result.document, iconFingerprints: [:])
        #expect(state.pendingChanges.isEmpty && state.phase == .current)
        state.noteRecordSend(CloudKitRecordCodec.recordID(for: change.recordID), error: CKError(.quotaExceeded))
        #expect(state.phase == .current)
        let stamped = state.recordSuccessfulSync(at: Self.later)
        #expect(stamped)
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
        let unreadable = synced("Unreadable"), plain = synced("Plain"), gone = synced("Gone")
        let kept = try state.ingest(
            saved: [try damaged(unreadable), try record(plain)], deleted: [CloudKitRecordCodec.recordID(for: .subscription(gone.id))]
        )
        #expect(kept)
        #expect(state.fetchedSubscriptionChanges.map(\.recordID).contains(.subscription(plain.id)))
        #expect(state.hasUnreadRecords)
        state = try reloaded(state)
        #expect(state.hasUnreadRecords && state.acceptsToken(firstFetchFailed: false))
        // Merged, the others are in; this one still isn't.
        state.pendingRemoteDocument = nil
        state.pendingRemoteRecordIDs = nil
        #expect(state.phase == .failed && state.phaseMessage == CloudSyncStateFile.damagedRecordMessage)
        let stamped = state.recordSuccessfulSync(at: Self.later)
        #expect(!stamped)
    }

    @Test("Alone in its batch, it is kept all the same")
    func unreadAlone() throws {
        var state = merged()
        let kept = try state.ingest(saved: [try damaged(synced("Unreadable"))], deleted: [])
        #expect(kept && state.hasUnreadRecords)
        #expect(!state.hasUnappliedRemoteChanges)
    }

    @Test("After an update it is read, and staged like any other")
    func readAgain() throws {
        var state = merged()
        let value = synced("Unreadable")
        let readable = try record(value)
        let payload = try #require(readable[CloudKitRecordCodec.payloadKey] as? Data)
        _ = try state.ingest(saved: [try damaged(value)], deleted: [])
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
        _ = try state.ingest(saved: [try damaged(value)], deleted: [])
        _ = try state.ingest(saved: [try record(value)], deleted: [])
        #expect(!state.hasUnreadRecords)
        _ = try state.ingest(saved: [try damaged(value)], deleted: [])
        #expect(state.hasUnreadRecords)
        _ = try state.ingest(saved: [], deleted: [CloudKitRecordCodec.recordID(for: .subscription(value.id))])
        #expect(!state.hasUnreadRecords)
    }

    @Test("A damaged record does not hold a first sync, and neither a save nor a deletion replaces it")
    func unreadFirst() throws {
        var state = CloudSyncStateFile(baseDocument: SyncedDocument(document: .initial()))
        let unreadable = synced("Unreadable"), plain = synced("Plain")
        let damaged = try damaged(unreadable)
        _ = try state.ingest(saved: [try record(unreadable)], deleted: [])
        let kept = try state.ingest(saved: [damaged, try record(plain)], deleted: [])
        #expect(kept && state.hasUnreadRecords)
        #expect(state.pendingRemoteDocument?.subscriptions == [plain])
        state.initialFetchCompleted = true
        #expect(state.canReplayRemoteChanges)

        let remote = try #require(state.pendingRemoteDocument)
        var local = state.baseDocument
        local.subscriptions = [unreadable]
        let merge = try SyncMerge.merge(base: state.baseDocument, local: local, remote: remote, today: Self.later, calendar: .current)
        state.finishRemoteMerge(with: merge, localDocument: merge.document, iconFingerprints: [:])
        state.initialMergeCompleted = true
        state.zoneCreated = true
        #expect(merge.document.subscriptions.contains(unreadable))
        let save = SyncChange.save(.subscription(unreadable))
        #expect(state.pendingChanges.contains(save))
        #expect(!state.changesToSend.contains(save))

        let delete = SyncChange.delete(.subscription(unreadable.id))
        let other = SyncChange.save(.subscription(synced("Another plan")))
        state.enqueue(SyncChangeSet(changes: [delete, other]))
        #expect(state.changesToSend == [other])
    }

    @Test("An unreadable category does not upload inferred edits to its subscriptions")
    func unreadableCategory() throws {
        var state = merged()
        let category = Category(id: UUID(), name: "Cinema", tint: .gray, sortOrder: 0)
        var film = synced("Film")
        film.categoryID = category.id
        let categoryRecord = try CloudKitRecordCodec.makeRecord(
            for: .category(category), systemFields: nil, iconsDirectory: FileManager.default.temporaryDirectory
        )
        categoryRecord[CloudKitRecordCodec.payloadKey] = nil
        _ = try state.ingest(saved: [categoryRecord, try record(film)], deleted: [])
        let remote = try #require(state.pendingRemoteDocument)
        let merged = try SyncMerge.merge(
            base: state.baseDocument, local: state.baseDocument, remote: remote, today: Self.later, calendar: .current
        )
        state.finishRemoteMerge(with: merged, localDocument: merged.document, iconFingerprints: [:])
        #expect(state.pendingChanges.contains { $0.recordID == .subscription(film.id) })
        #expect(!state.changesToSend.contains { $0.recordID == .subscription(film.id) })
    }

    @Test("A quoted pin cannot be mistaken for an unquoted 1.0.1 rate before preferences arrive")
    func quotedRatePayload() throws {
        let icons = FileManager.default.temporaryDirectory
        let value = SyncRecord.manualRate(
            currency: "EUR", rate: SyncedManualRate(value: 0.8, updatedAt: Self.before, base: "GBP")
        )
        let record = try CloudKitRecordCodec.makeRecord(for: value, systemFields: nil, iconsDirectory: icons)
        let payload = try #require(record[CloudKitRecordCodec.payloadKey] as? Data)
        // 1.0.1 decodes SyncRecord directly, ignoring unknown fields on the rate.
        // On a Mac still based in EUR it would normalize this pin away and upload a deletion.
        #expect(throws: DecodingError.self) { try CloudSyncCoding.makeDecoder().decode(SyncRecord.self, from: payload) }
        #expect(try CloudKitRecordCodec.decode(record).record == value)

        let other = CKRecord(recordType: record.recordType, recordID: CloudKitRecordCodec.recordID(for: .manualRate("USD")))
        other[CloudKitRecordCodec.payloadKey] = payload
        #expect(throws: CloudKitRecordCodec.CodecError.recordIdentityMismatch) { _ = try CloudKitRecordCodec.decode(other) }

        // Quoted pins already on the server and unquoted 1.0.1 pins remain readable.
        record[CloudKitRecordCodec.payloadKey] = try CloudSyncCoding.makeEncoder().encode(value)
        #expect(try CloudKitRecordCodec.decode(record).record == value)
        let original = SyncRecord.manualRate(currency: "EUR", rate: SyncedManualRate(value: 0.8, updatedAt: Self.before))
        record[CloudKitRecordCodec.payloadKey] = try CloudSyncCoding.makeEncoder().encode(original)
        #expect(try CloudKitRecordCodec.decode(record).record == original)
    }

    @Test("A base change and its rate survive separate pages and a restart in either order", arguments: [true, false])
    func splitBaseChange(rateFirst: Bool) throws {
        var state = merged()
        var local = state.baseDocument
        var changed = local
        changed.preferences.baseCurrency = "GBP"
        changed.manualRates["EUR"] = SyncedManualRate(value: 0.8, updatedAt: Self.before, base: "GBP")
        let keys: [SyncRecordID] = rateFirst ? [.manualRate("EUR"), .preferences] : [.preferences, .manualRate("EUR")]
        for id in keys {
            let value = try #require(changed.recordMap[id])
            let cloud = try CloudKitRecordCodec.makeRecord(
                for: value, systemFields: nil, iconsDirectory: FileManager.default.temporaryDirectory
            )
            _ = try state.ingest(saved: [cloud], deleted: [])
            let remote = try #require(state.pendingRemoteDocument)
            let result = try SyncMerge.merge(
                base: state.baseDocument, local: local, remote: remote, today: Self.later, calendar: .current
            )
            #expect(result.changesForRemoteStore.changes.isEmpty)
            local = SyncedDocument(document: result.document.applying(to: .initial()))
            state.finishRemoteMerge(with: result, localDocument: local, iconFingerprints: [:])
            #expect(state.changesToSend.isEmpty)
            state = try reloaded(state)
            state.enqueueUnqueuedLocalChanges(in: local, iconFingerprints: [:])
            #expect(state.changesToSend.isEmpty)
        }
        #expect(local.recordMap == changed.recordMap)

        // Removing a visible pin deliberately must still issue the delete.
        local.manualRates.removeValue(forKey: "EUR")
        state.enqueueUnqueuedLocalChanges(in: local, iconFingerprints: [:])
        #expect(state.changesToSend == [.delete(.manualRate("EUR"))])
    }

    @Test("An upgrade re-reads skipped rates before replaying 1.0.1 preferences or sending offline edits")
    func skippedRateOnUpgrade() throws {
        var old = StoreDocument.initial()
        old.rates.setRate(1.25, for: "GBP", updatedAt: Self.before)
        old.rates.setRate(0.8, for: "USD", updatedAt: Self.before)
        var base = SyncedDocument(document: old)
        base.schemaVersion = 1
        base.manualRates["USD"]?.base = nil
        base.manualRates["GBP"]?.base = nil
        var state = CloudSyncStateFile(baseDocument: base)
        state.initialMergeCompleted = true
        state.zoneCreated = true
        let edit = synced("Offline edit")
        state.enqueue(SyncChangeSet(changes: [.save(.subscription(edit))]))

        // The old fetch kept the new preferences and GBP deletion but skipped
        // both pins and the four-week plan. Its cursor may now be past them.
        var rebased = old
        rebased.rates = old.rates.rebased(to: "GBP")
        rebased.settings.baseCurrency = "GBP"
        let gym = Subscription(
            name: "Gym", categoryID: Category.fallbackID, price: 4, currency: "GBP",
            cycle: .everyFourWeeks, createdAt: Self.before
        )
        rebased.subscriptions = [gym]
        let target = SyncedDocument(document: rebased)
        let preferences = try #require(target.recordMap[.preferences])
        state.stageRemoteChanges(SyncChangeSet(changes: [.save(preferences), .delete(.manualRate("GBP"))]))
        state.legacyCatchUp = nil // The key was absent in 1.0.1.
        state = try reloaded(state)

        state.prepareLegacyCatchUp()
        state = try reloaded(state)
        #expect(state.legacyCatchUp == .returning && state.needsLegacyCatchUp)
        #expect(!state.canReplayRemoteChanges && state.changesToSend.isEmpty)
        #expect(state.baseDocument == base)
        #expect(state.pendingChanges == [.save(.subscription(edit))])

        let records = try target.records.map { value in
            try CloudKitRecordCodec.makeRecord(
                for: value, systemFields: nil, iconsDirectory: FileManager.default.temporaryDirectory
            )
        }
        let skipped = records.filter { state.needsLegacyRecord($0) }
        #expect(Set(skipped.map(\.recordID)) == Set([
            CloudKitRecordCodec.recordID(for: .manualRate("EUR")),
            CloudKitRecordCodec.recordID(for: .manualRate("USD")),
            CloudKitRecordCodec.recordID(for: .subscription(gym.id))
        ]))
        _ = try state.ingest(saved: skipped, deleted: [])
        state.initialFetchCompleted = true
        #expect(state.canReplayRemoteChanges && !state.canSendRecords)
        var local = SyncedDocument(document: old)
        local.subscriptions = [edit]
        let result = try SyncMerge.merge(
            base: state.baseDocument, local: local, remote: #require(state.pendingRemoteDocument),
            today: Self.later, calendar: .current
        )
        #expect(result.conflicts.isEmpty)
        #expect(result.document.manualRates == target.manualRates)
        #expect(result.document.recordMap[.subscription(gym.id)] == .subscription(SyncedSubscription(gym)))
        #expect(result.document.preferences.baseCurrency == "GBP")
        #expect(result.document.manualRates["USD"]?.base == "EUR")
        state.finishRemoteMerge(with: result, localDocument: result.document, iconFingerprints: [:])
        state.completeInitialMerge()
        state = try reloaded(state)
        state.prepareLegacyCatchUp()
        #expect(!state.needsLegacyCatchUp && state.initialMergeCompleted)
        #expect(state.changesToSend == [.save(.subscription(edit))])
    }

    @Test("A torn preferences record defers legacy rates until readable settings are redelivered")
    func unreadablePreferences() throws {
        var base = merged().baseDocument
        base.schemaVersion = 1
        var state = CloudSyncStateFile(baseDocument: base)
        var otherPreferences = base.preferences
        otherPreferences.baseCurrency = "USD"
        let value = SyncRecord.preferences(SyncedPreferencesRecord(schemaVersion: 1, preferences: otherPreferences))
        let icons = FileManager.default.temporaryDirectory
        let settings = try CloudKitRecordCodec.makeRecord(for: value, systemFields: nil, iconsDirectory: icons)
        let torn = CKRecord(recordType: settings.recordType, recordID: settings.recordID)
        let rate = try CloudKitRecordCodec.makeRecord(
            for: .manualRate(currency: "GBP", rate: SyncedManualRate(value: 0.8, updatedAt: Self.before)),
            systemFields: nil, iconsDirectory: icons
        )
        _ = try state.ingest(saved: [torn, rate], deleted: [])
        state.initialFetchCompleted = true
        state = try reloaded(state)
        #expect(state.phaseMessage == CloudSyncStateFile.damagedPreferencesMessage)
        #expect(!state.canReplayRemoteChanges && !state.canSendRecords)
        #expect(state.pendingRemoteDocument?.manualRates["GBP"]?.base == nil)

        _ = try state.ingest(saved: [settings], deleted: [])
        #expect(!state.hasUnreadRecords && state.canReplayRemoteChanges)
        let remote = try #require(state.pendingRemoteDocument)
        let result = try SyncMerge.merge(base: base, local: base, remote: remote, today: Self.later, calendar: .current)
        #expect(result.document.preferences.baseCurrency == "USD")
        #expect(result.document.manualRates["GBP"]?.base == "USD")
    }

    @Test("The preferences schema identifies a library that needs a newer build")
    func newerSchema() throws {
        var state = CloudSyncStateFile(baseDocument: SyncedDocument(document: .initial()))
        let value = SyncRecord.preferences(SyncedPreferencesRecord(
            schemaVersion: SyncedDocument.currentSchemaVersion + 1,
            preferences: state.baseDocument.preferences
        ))
        let cloud = try CloudKitRecordCodec.makeRecord(
            for: value, systemFields: nil, iconsDirectory: FileManager.default.temporaryDirectory
        )
        #expect(throws: CloudKitRecordCodec.CodecError.newerSchema) { _ = try state.ingest(saved: [cloud], deleted: []) }
        #expect(!state.acceptsToken(firstFetchFailed: true))

        state = merged()
        _ = try state.ingest(saved: [cloud, try record(synced("Plain"))], deleted: [])
        state = try reloaded(state)
        #expect(state.hasUnreadRecords && !state.canReplayRemoteChanges && !state.canSendRecords)
        #expect(state.phaseMessage == CloudSyncStateFile.unreadMessage)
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

    @Test("An enabled session resumes on account sign-in and still honors saved approval", .timeLimit(.minutes(1)))
    @MainActor
    func signInResumesSession() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudSyncStateStore(url: directory.appending(path: "cloud-sync.json"))
        var saved = merged()
        saved.accountNeedsApproval = true
        try store.save(saved)

        let account = AccountStatus()
        let center = NotificationCenter()
        let service = CloudKitSyncService(
            stateStore: store, libraryStore: DocumentStore(url: directory.appending(path: "library.json")),
            iconsDirectory: directory, logos: LogoStore(directory: directory),
            accountStatus: { await account.value }, notificationCenter: center
        )
        let reports = AsyncStream<CloudSyncSnapshot>.makeStream()
        var statuses = reports.stream.makeAsyncIterator()
        await service.start(localDocument: saved.baseDocument) { _, _, _, _ in
            Issue.record("An account requiring approval must not apply changes")
            return nil
        } reportStatus: { report in
            reports.continuation.yield(report)
        }
        #expect(await statuses.next()?.phase == .preparing)
        let signedOut = try #require(await statuses.next())
        #expect(signedOut.phase == .paused && !signedOut.requiresAccountApproval)

        await account.signIn()
        center.post(name: .CKAccountChanged, object: nil)
        let signedIn = try #require(await statuses.next())
        #expect(signedIn.phase == .paused && signedIn.requiresAccountApproval)
        await service.stop()
        #expect(await statuses.next() == .disabled)
        reports.continuation.finish()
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

    @Test("Only a successful activation fetch spends the allowance")
    func activationAllowance() throws {
        var activity = CloudSyncActiveFetch()
        let state = merged()
        let started = activity.begin(state, at: Self.before)
        let first = try #require(started)
        let overlap = activity.begin(state, at: Self.before)
        #expect(overlap == nil)
        activity.finish(first)

        let restarted = activity.begin(state, at: Self.before)
        let retry = try #require(restarted)
        activity.finish(first, successfulAt: Self.before)
        let stillInFlight = activity.begin(state, at: Self.later)
        #expect(stillInFlight == nil)
        activity.finish(retry, successfulAt: Self.later)
        let tooEarly = activity.begin(state, at: Self.later + 59)
        let due = activity.begin(state, at: Self.later + 60)
        #expect(tooEarly == nil && due != nil)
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
