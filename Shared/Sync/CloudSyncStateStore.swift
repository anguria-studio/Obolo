import CloudKit
import Foundation
import OboloCore

enum CloudSyncCoding {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // The shared document format writes whole ISO-8601 seconds. Cloud sync must
        // keep the exact Date value, or the next comparison can report a false edit.
        encoder.dateEncodingStrategy = .deferredToDate
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        return decoder
    }
}

/// Durable state that belongs to one CloudKit session on one device.
///
/// Synthesised `Codable`: every revision of this type that the app has used writes
/// every non-optional key, so no stored file lacks one. A key added later is optional,
/// so a file written before it still loads.
struct CloudSyncStateFile: Codable, Sendable {
    var version: Int = currentVersion
    var engineState: CKSyncEngine.State.Serialization?
    var baseDocument: SyncedDocument
    var pendingRemoteDocument: SyncedDocument?
    /// Fetched identities include payloads that compare equal but have new system fields or assets.
    var pendingRemoteRecordIDs: Set<SyncRecordID>?
    var pendingChanges: [SyncChange] = []
    var recordSystemFields: [String: Data] = [:]
    var pendingRemoteAssets: [String: Data] = [:]
    var localIconFingerprints: [String: String] = [:]
    var conflicts: [SyncConflict] = []
    var zoneCreated = false
    var accountRecordName: String?
    var accountNeedsApproval = false
    var initialMergeCompleted = false
    /// True after a complete first fetch, also when its merge was
    /// refused. A replay that applies later can then complete the first merge. Nil in a
    /// file written before this key, and before the first fetch finishes.
    var initialFetchCompleted: Bool?
    var lastSuccessfulSyncAt: Date?
    /// `CKError.Code` of the zone's last fetch, when it failed. Nil after one that read the
    /// zone, and in a file written before this key.
    var zoneFetchError: Int?
    var zoneSendError: SendFailure?
    var recordSendErrors: [String: SendFailure]?
    /// By record name. Nil when there are none, and in a file written before this key.
    var unreadRecords: [String: UnreadRecord]?
    /// A choice of iCloud's side that the library may have and this file doesn't: saved
    /// before the library applies it, and gone once `settle` folds it in. Nil in a file
    /// written before this key.
    var pendingChoice: PendingChoice?

    // 1.0.1 could advance its token past a rate or subscription it could not decode.
    // Reuse the fetch-only startup path once, retaining the original token for
    // deletions and the original common ancestor for offline edits.
    enum LegacyCatchUp: String, Codable, Sendable {
        case firstSync, returning, complete
    }
    var legacyCatchUp: LegacyCatchUp?

    static let currentVersion = 2

    /// What keeping iCloud's side of `conflict` writes, as worked out when the user chose.
    ///
    /// Once the library has it, the same writes can't be worked out again: keeping iCloud's
    /// rate in a picked currency reads the rates here, and the choice has changed them.
    struct PendingChoice: Codable, Hashable, Sendable {
        var conflict: SyncConflict
        /// What the library applies.
        var changes: [SyncChange]
        /// What goes to iCloud besides the merge's (`settle`).
        var cloudChanges: [SyncChange]
        /// The currency picked for iCloud's rate, when it came without one.
        var quotedIn: String?
        /// Files written before the library kept receipts have no ID.
        var id: UUID? = nil
        var remoteAsset: Data? = nil
        /// The logo file before the choice, even when the library did not reference it.
        var priorIconFingerprint: String? = nil

        func isApplied(in library: SyncedDocument, receipt: CloudConflictChoiceReceipt?) -> Bool {
            if let id { return receipt?.id == id }
            // Legacy pending choices have only the intended writes, at library precision.
            return library.applying(SyncChangeSet(changes: changes)).storedRecords == library.storedRecords
        }
    }

    /// Finishes `pendingChoice` from the writes stored with it, when `library` has it.
    /// One the library doesn't have is dropped, and its conflict stays for the user.
    /// Returns the choice that finished.
    @discardableResult
    mutating func finishPendingChoice(in library: SyncedDocument, receipt: CloudConflictChoiceReceipt? = nil) -> PendingChoice? {
        guard !accountNeedsApproval, let choice = pendingChoice else { return nil }
        guard choice.isApplied(in: library, receipt: receipt) else {
            pendingChoice = nil
            return nil
        }
        settle(choice.conflict, receipt: receipt, library: library, cloudChanges: choice.cloudChanges)
        return choice
    }

    init(baseDocument: SyncedDocument) {
        self.baseDocument = baseDocument
        legacyCatchUp = .complete
    }

    mutating func prepareLegacyCatchUp() {
        guard legacyCatchUp == nil, !accountNeedsApproval else { return }
        guard baseDocument.schemaVersion == 1, zoneCreated else {
            legacyCatchUp = .complete
            return
        }
        legacyCatchUp = initialMergeCompleted ? .returning : .firstSync
        initialMergeCompleted = false
        initialFetchCompleted = false
    }

    mutating func completeInitialMerge() {
        initialMergeCompleted = true
        legacyCatchUp = .complete
    }

    var needsLegacyCatchUp: Bool {
        legacyCatchUp == .returning || legacyCatchUp == .firstSync
    }

    /// 1.0.1 saved system fields only after decoding the payload. A matching
    /// change tag means it already kept this revision, including any logo.
    func needsLegacyRecord(_ record: CKRecord) -> Bool {
        switch CloudKitRecordCodec.syncRecordID(for: record.recordID) {
        case .manualRate, .subscription:
            guard let tag = record.recordChangeTag,
                  let fields = recordSystemFields[record.recordID.recordName],
                  let known = try? CloudKitRecordCodec.record(fromSystemFields: fields) else { return true }
            return known.recordChangeTag != tag
        default:
            return false
        }
    }

    mutating func enqueue(_ changeSet: SyncChangeSet) {
        var latest: [SyncRecordID: SyncChange] = [:]
        for change in pendingChanges {
            latest[change.recordID] = change
        }
        for change in changeSet.changes {
            latest[change.recordID] = change
        }
        pendingChanges = latest.keys.sorted().compactMap { latest[$0] }
    }

    /// Folds in iCloud's side of `resolved`, once the library has applied it,
    /// and so ends its `pendingChoice`.
    ///
    /// A newer edit of the same record that came in meanwhile is another question: it stays
    /// for review, and this choice doesn't go to iCloud over it. This device's side of each
    /// conflict left is read again from `library`, the newest saved document, since keeping
    /// one can change another's (a turned-round rate, for one), and the user may have
    /// edited one while this choice applied.
    mutating func settle(
        _ resolved: SyncConflict, receipt: CloudConflictChoiceReceipt?, library: SyncedDocument, cloudChanges: [SyncChange]
    ) {
        inferLegacyStagedRecordIDs()
        pendingChoice = nil
        let recordID = resolved.recordID
        conflicts.removeAll { conflict in
            if conflict == resolved { return true }
            // A later save may already have copied the chosen value onto the still-open conflict.
            return conflict.recordID == recordID && conflict.base == resolved.base && conflict.remote == resolved.remote
                && receipt.map { $0.chosenRecord == conflict.local } == true
        }
        let newerEdit = conflicts.contains { $0.recordID == recordID }
        if !newerEdit, pendingRemoteRecordIDs?.contains(recordID) != true {
            pendingRemoteAssets.removeValue(forKey: CloudKitRecordCodec.recordID(for: recordID).recordName)
        }
        let records = library.recordMap
        conflicts = Array(Set((conflicts + (receipt?.conflicts ?? [])).map { conflict in
            var conflict = conflict
            conflict.local = records[conflict.recordID]
            return conflict
        }))
        .filter { $0.local != $0.remote }
        .sorted { $0.recordID < $1.recordID }
        let stored = library.storedRecords
        let converted = library.applying(SyncChangeSet(changes: cloudChanges)).storedRecords
        let mergeChanges = (receipt?.changesForRemoteStore.changes ?? []).filter { change in
            switch change {
            case .save(let record): return records[record.id] == record
            case .delete(let id): return records[id] == nil
            }
        }
        let conversionChanges = cloudChanges.filter { change in
            switch change {
            case .save(let record):
                guard let expected = converted[record.id] else { return false }
                return stored[record.id] == expected
            case .delete(let id): return stored[id] == nil
            }
        }
        // The picked currency's writes win over the merge's while they still match the library.
        enqueue(SyncChangeSet(changes: (mergeChanges + conversionChanges).filter {
            !newerEdit || $0.recordID != recordID
        }))
    }

    private mutating func inferLegacyStagedRecordIDs() {
        guard pendingRemoteRecordIDs == nil, let remote = pendingRemoteDocument else { return }
        let payloadIDs = SyncChangeSet(from: baseDocument, to: remote).changes.map(\.recordID)
        let conflictIDs = Set(conflicts.map(\.recordID))
        let assetIDs = pendingRemoteAssets.compactMap { name, data -> SyncRecordID? in
            let record = CKRecord.ID(recordName: name, zoneID: CloudKitRecordCodec.zoneID)
            guard let id = CloudKitRecordCodec.syncRecordID(for: record) else { return nil }
            // A changed asset on the chosen record can arrive without a payload change.
            if pendingChoice?.conflict.recordID == id, pendingChoice?.remoteAsset != data { return id }
            return conflictIDs.contains(id) ? nil : id
        }
        pendingRemoteRecordIDs = Set(payloadIDs + assetIDs)
    }

    mutating func removePendingChange(
        for id: SyncRecordID,
        when expected: SyncChange
    ) {
        guard pendingChanges.first(where: { $0.recordID == id }) == expected else { return }
        pendingChanges.removeAll { $0.recordID == id }
    }

    func pendingChange(for id: SyncRecordID) -> SyncChange? {
        pendingChanges.first { $0.recordID == id }
    }

    @discardableResult
    mutating func enqueueSavedLocalChanges(
        from previous: SyncedDocument,
        to document: SyncedDocument,
        iconFingerprints: [String: String]
    ) -> Bool {
        let changeSet = SyncChangeSet(changes:
            SyncChangeSet(from: previous, to: document).changes
                + iconChanges(in: document, iconFingerprints: iconFingerprints)
        )
        guard !changeSet.changes.isEmpty else { return false }

        localIconFingerprints = iconFingerprints
        let values = document.recordMap
        let conflictIDs = Set(conflicts.map(\.recordID))
        for index in conflicts.indices {
            conflicts[index].local = values[conflicts[index].recordID]
        }
        enqueue(SyncChangeSet(changes: changeSet.changes.filter {
            !conflictIDs.contains($0.recordID)
        }))
        return true
    }

    /// Saves of the records in `document` whose icon file is not the one that
    /// `localIconFingerprints` records. `iconFingerprints` are the files now on disk.
    func iconChanges(
        in document: SyncedDocument,
        iconFingerprints: [String: String]
    ) -> [SyncChange] {
        let recordsByID = document.recordMap
        var changes: [SyncChange] = []
        for (name, fingerprint) in iconFingerprints
        where localIconFingerprints[name] != fingerprint {
            let recordID = CKRecord.ID(recordName: name, zoneID: CloudKitRecordCodec.zoneID)
            guard let id = CloudKitRecordCodec.syncRecordID(for: recordID),
                  let record = recordsByID[id] else { continue }
            changes.append(.save(record))
        }
        return changes
    }

    /// Queues the local changes that this state does not hold, and returns them.
    ///
    /// The state expects the local document to be `baseDocument` with `pendingChanges`
    /// applied. A change that this device saved but did not queue (the queue write failed,
    /// or sync was off) is the difference. A session start calls this, because the
    /// session's first local document is otherwise only the start point for later
    /// saves. A record that is already pending with the same value is not a difference,
    /// so nothing is queued twice, and an unchanged record is not sent again.
    ///
    /// Nothing is queued:
    /// - before the first merge, which compares the whole local document itself;
    /// - while the account waits for approval: nothing is sent before approval;
    /// - while a refused remote batch waits: `baseDocument` does not have it yet, and
    ///   its merge queues the local changes when it applies. A value queued now could
    ///   replace a remote change that conflicts with it.
    /// A record with an open conflict is left out: the user's choice decides it.
    @discardableResult
    mutating func enqueueUnqueuedLocalChanges(
        in localDocument: SyncedDocument,
        iconFingerprints: [String: String]
    ) -> SyncChangeSet {
        guard initialMergeCompleted,
              !accountNeedsApproval,
              pendingChoice == nil,
              !hasUnappliedRemoteChanges else { return SyncChangeSet(changes: []) }
        let expected = baseDocument.applying(SyncChangeSet(changes: pendingChanges))
        let conflictIDs = Set(conflicts.map(\.recordID))
        let changes = (
            SyncChangeSet(uploading: localDocument, against: expected).changes
                + iconChanges(in: localDocument, iconFingerprints: iconFingerprints)
        ).filter { !conflictIDs.contains($0.recordID) }
        let changeSet = SyncChangeSet(changes: changes)
        localIconFingerprints = iconFingerprints
        enqueue(changeSet)
        return changeSet
    }

    func requiresApprovalForMissingZone(_ code: CKError.Code, zoneID: CKRecordZone.ID) -> Bool {
        guard zoneID == CloudKitRecordCodec.zoneID else { return false }
        return code == .userDeletedZone || (code == .zoneNotFound && zoneCreated)
    }

    mutating func pauseForRemovedZone() {
        zoneCreated = false
        recordSystemFields.removeAll()
        pendingRemoteDocument = nil
        pendingRemoteRecordIDs = nil
        pendingRemoteAssets.removeAll()
        accountNeedsApproval = true
    }

    var canSendRecords: Bool {
        initialMergeCompleted && zoneCreated && !accountNeedsApproval
            && pendingChoice == nil && !hasUnappliedRemoteChanges && unreadPreferences == nil
    }

    /// The first fetch can arrive in pages. Its rows and logos stay staged together
    /// until the whole fetch has finished, including after a restart.
    var canReplayRemoteChanges: Bool {
        !accountNeedsApproval && pendingChoice == nil && hasUnappliedRemoteChanges && unreadPreferences == nil
            && (initialMergeCompleted || initialFetchCompleted == true)
    }

    var changesToSend: [SyncChange] {
        guard canSendRecords else { return [] }
        let excluded = Set(conflicts.map(\.recordID)).union(quarantinedUploadIDs)
        return pendingChanges.filter { !excluded.contains($0.recordID) }
    }

    private var quarantinedUploadIDs: Set<SyncRecordID> {
        guard let unreadRecords, !unreadRecords.isEmpty else { return [] }
        let zone = CloudKitRecordCodec.zoneID
        let unread = Set(unreadRecords.keys.compactMap {
            CloudKitRecordCodec.syncRecordID(for: CKRecord.ID(recordName: $0, zoneID: zone))
        })
        var excluded = unread
        let categories = Set(unread.compactMap { id -> OboloCore.Category.ID? in
            guard case .category(let categoryID) = id else { return nil }
            return categoryID
        })
        // The merge normalizes category order and remaps subscriptions whose category
        // is missing. Avoid uploading those inferred corrections while the category is unreadable.
        if !categories.isEmpty {
            excluded.formUnion(baseDocument.categories.map { .category($0.id) })
            excluded.formUnion(baseDocument.subscriptions.compactMap {
                categories.contains($0.categoryID) ? .subscription($0.id) : nil
            })
        }
        return excluded
    }

    mutating func stageRemoteChanges(_ changeSet: SyncChangeSet) {
        pendingRemoteRecordIDs = (pendingRemoteRecordIDs ?? []).union(changeSet.changes.map(\.recordID))
        pendingRemoteDocument = (pendingRemoteDocument ?? baseDocument).applying(changeSet)
    }

    /// Fetched identities also cover a replacement CKAsset whose filename and record
    /// payload are unchanged. A document diff alone cannot describe that fetch.
    var fetchedSubscriptionChanges: [SyncChange] {
        guard let remote = pendingRemoteDocument else { return [] }
        let records = remote.recordMap
        return (pendingRemoteRecordIDs ?? []).sorted().compactMap { id in
            guard case .subscription = id else { return nil }
            return records[id].map(SyncChange.save) ?? .delete(id)
        }
    }

    /// An acknowledgement can arrive for a batch that had already been handed to CloudKit.
    /// Keep overlapping fetched records for the merge, and advance both snapshots for other IDs.
    mutating func acknowledgeSentChange(
        _ change: SyncChange,
        systemFields: Data?,
        sentIconFingerprint: String? = nil
    ) {
        let name = CloudKitRecordCodec.recordID(for: change.recordID).recordName
        recordSendErrors?.removeValue(forKey: name)
        guard pendingRemoteRecordIDs?.contains(change.recordID) != true,
              unreadRecords?[name] == nil else { return }
        let changeSet = SyncChangeSet(changes: [change])
        baseDocument = baseDocument.applying(changeSet)
        pendingRemoteDocument = pendingRemoteDocument?.applying(changeSet)
        recordSystemFields[name] = systemFields
        if let sentIconFingerprint, localIconFingerprints[name] != sentIconFingerprint { return }
        removePendingChange(for: change.recordID, when: change)
    }

    /// Whether the engine's token may be saved now. Before the first merge, the last good one
    /// stays after an error, so a retry fetches any unreadable page again.
    func acceptsToken(firstFetchFailed: Bool) -> Bool {
        !accountNeedsApproval && (initialMergeCompleted || !firstFetchFailed)
    }

    /// The zone's own fetch ended, with or without an error. A finished database fetch that
    /// follows an error says nothing of the zone: this device does not have its changes.
    /// A zone that is yet to be made has nothing to read.
    mutating func noteZoneFetch(error: CKError.Code?) {
        guard initialMergeCompleted, error != .zoneNotFound || zoneCreated else { return }
        zoneFetchError = error?.rawValue
    }

    /// Takes in what a fetch brought. Returns whether there is anything to keep.
    ///
    /// Keep a damaged record and continue with the readable records. Its identity stays
    /// protected from uploads. A newer schema stops the first fetch so its review is complete.
    mutating func ingest(saved: [CKRecord], deleted: [CKRecord.ID]) throws -> Bool {
        var changes: [SyncChange] = []
        var keptUnread = false
        for record in saved {
            guard record.recordID.zoneID == CloudKitRecordCodec.zoneID else { continue }
            let decoded: CloudKitRecordCodec.DecodedRecord
            do {
                decoded = try CloudKitRecordCodec.decode(record)
            } catch {
                guard CloudKitRecordCodec.syncRecordID(for: record.recordID) != nil else { continue }
                if !initialMergeCompleted, case .newerSchema? = error as? CloudKitRecordCodec.CodecError { throw error }
                keepUnread(record)
                keptUnread = true
                continue
            }
            changes.append(.save(decoded.record))
            let name = record.recordID.recordName
            unreadRecords?.removeValue(forKey: name)
            recordSystemFields[name] = CloudKitRecordCodec.systemFields(for: record)
            if let iconData = decoded.iconData {
                pendingRemoteAssets[name] = iconData
            } else if case .subscription = decoded.record {
                pendingRemoteAssets.removeValue(forKey: name)
            }
        }
        for recordID in deleted {
            guard let id = CloudKitRecordCodec.syncRecordID(for: recordID) else { continue }
            changes.append(.delete(id))
            unreadRecords?.removeValue(forKey: recordID.recordName)
            recordSystemFields.removeValue(forKey: recordID.recordName)
            pendingRemoteAssets.removeValue(forKey: recordID.recordName)
        }
        if !changes.isEmpty { stageRemoteChanges(SyncChangeSet(changes: changes)) }
        return !changes.isEmpty || keptUnread
    }

    /// A record that this Obolo cannot read, as it came. It stays in the state, and so in the
    /// file with the token that has moved past it, until a version that can read it does.
    struct UnreadRecord: Codable, Sendable {
        var payload: Data?
        var systemFields: Data
        var iconData: Data?
    }

    var hasUnreadRecords: Bool { unreadRecords?.isEmpty == false }

    // The merge needs preferences to interpret older manual rates and establish the schema.
    private var unreadPreferences: UnreadRecord? {
        unreadRecords?[CloudKitRecordCodec.recordID(for: .preferences).recordName]
    }

    private var hasNewerSchemaRecords: Bool {
        guard let preferences = unreadPreferences,
              let record = try? CloudKitRecordCodec.record(fromSystemFields: preferences.systemFields) else { return false }
        return CloudKitRecordCodec.hasNewerSchema(record, payload: preferences.payload)
    }

    private mutating func keepUnread(_ record: CKRecord) {
        let name = record.recordID.recordName
        unreadRecords = unreadRecords ?? [:]
        unreadRecords?[name] = UnreadRecord(
            payload: record[CloudKitRecordCodec.payloadKey] as? Data,
            systemFields: CloudKitRecordCodec.systemFields(for: record),
            iconData: CloudKitRecordCodec.iconData(of: record)
        )
        // An earlier page can contain a readable revision that was superseded by this one.
        // Keep the last applied value, if any, while the actual record is unreadable.
        guard let id = CloudKitRecordCodec.syncRecordID(for: record.recordID),
              pendingRemoteRecordIDs?.remove(id) != nil else { return }
        let previous = baseDocument.recordMap[id].map(SyncChange.save) ?? .delete(id)
        pendingRemoteDocument = pendingRemoteDocument?.applying(SyncChangeSet(changes: [previous]))
        pendingRemoteAssets.removeValue(forKey: name)
    }

    /// Tries again what could not be read, and stages what now can. Returns whether any did.
    mutating func readUnreadRecords() -> Bool {
        guard !accountNeedsApproval, let unread = unreadRecords, !unread.isEmpty else { return false }
        var changes: [SyncChange] = []
        for (name, kept) in unread {
            guard let record = try? CloudKitRecordCodec.record(fromSystemFields: kept.systemFields) else { continue }
            record[CloudKitRecordCodec.payloadKey] = kept.payload
            guard let decoded = try? CloudKitRecordCodec.decode(record) else { continue }
            changes.append(.save(decoded.record))
            recordSystemFields[name] = kept.systemFields
            pendingRemoteAssets[name] = kept.iconData
            unreadRecords?.removeValue(forKey: name)
        }
        guard !changes.isEmpty else { return false }
        stageRemoteChanges(SyncChangeSet(changes: changes))
        return true
    }

    /// The merge decides which payloads still need sending. The queue also carries icon
    /// changes that can have the same payload as the base and so are absent from the diff.
    ///
    /// `merged` is the remote state that the app merged. One that has grown since keeps
    /// waiting, on the merged one as its base: taken for merged, the records that came in
    /// between would read as deleted here.
    mutating func finishRemoteMerge(
        with result: SyncMergeResult,
        merged: SyncedDocument? = nil,
        localDocument: SyncedDocument,
        iconFingerprints: [String: String]
    ) {
        guard let pending = pendingRemoteDocument else { return }
        let remote = merged ?? pending
        let localRecords = localDocument.recordMap
        let remoteRecords = remote.recordMap
        var conflictsByID: [SyncRecordID: SyncConflict] = [:]
        for var conflict in conflicts + result.conflicts {
            let id = conflict.recordID
            guard localRecords[id] != remoteRecords[id] else { continue }
            conflict.local = localRecords[id]
            conflict.remote = remoteRecords[id]
            conflictsByID[id] = conflict
        }
        conflicts = conflictsByID.values.sorted { $0.recordID < $1.recordID }

        let fetchedIDs = pendingRemoteRecordIDs ?? []
        let iconSaves = (pendingChanges + iconChanges(in: localDocument, iconFingerprints: iconFingerprints))
            .filter { change in
                guard !fetchedIDs.contains(change.recordID),
                      case .save(.subscription(let value)) = change,
                      value.icon.imageFilename != nil else { return false }
                return localRecords[change.recordID] == .subscription(value)
            }
        let payloadChanges = SyncChangeSet(uploading: localDocument, against: remote).changes
        pendingChanges = SyncChangeSet(changes: (iconSaves + payloadChanges).filter {
            conflictsByID[$0.recordID] == nil
        }).changes
        if let errors = recordSendErrors, !errors.isEmpty {
            let pendingNames = Set(pendingChanges.map { CloudKitRecordCodec.recordID(for: $0.recordID).recordName })
            recordSendErrors = errors.filter { pendingNames.contains($0.key) }
        }
        baseDocument = remote
        localIconFingerprints = iconFingerprints
        guard remote == pending else { return }
        pendingRemoteDocument = nil
        pendingRemoteRecordIDs = nil
        let conflictNames = Set(conflicts.map {
            CloudKitRecordCodec.recordID(for: $0.recordID).recordName
        })
        pendingRemoteAssets = pendingRemoteAssets.filter { conflictNames.contains($0.key) }
    }

    /// A fetched remote batch that the app has not applied yet.
    ///
    /// `pendingRemoteDocument` stays set when the app refuses a batch (a newer schema,
    /// or a save that failed), and the next start or fetch tries it again. After a failed
    /// save, the app also asks for one replay when a later local save succeeds
    /// (`CloudSyncService.replayRemoteChanges`). Until then
    /// this device does not have the iCloud data, so no sync counts as a success.
    var hasUnappliedRemoteChanges: Bool { pendingRemoteDocument != nil }

    /// Stamps `lastSuccessfulSyncAt` after a fetch, a send, or a replay that applied,
    /// unless a remote batch is still waiting to apply. Returns whether it stamped.
    mutating func recordSuccessfulSync(at date: Date) -> Bool {
        guard initialMergeCompleted, !accountNeedsApproval, pendingChoice == nil, !hasUnappliedRemoteChanges,
              !hasUnreadRecords, zoneFetchError == nil, !hasSendErrors else { return false }
        lastSuccessfulSyncAt = date
        return true
    }

    /// Whether a kept batch that applies outside a fetch (a replay) completes the first
    /// merge. A partial first fetch stays staged until all pages arrive.
    var replayCompletesInitialMerge: Bool {
        initialFetchCompleted == true && !initialMergeCompleted && !accountNeedsApproval
    }

    /// The sentence that goes with a failed `phase`.
    var phaseMessage: String? {
        guard phase == .failed else { return nil }
        if let failure = failedSend {
            return "Obolo cannot upload the iCloud changes. \(failure.message)"
        }
        if hasNewerSchemaRecords { return Self.unreadMessage }
        if unreadPreferences != nil { return Self.damagedPreferencesMessage }
        if hasUnreadRecords { return Self.damagedRecordMessage }
        return zoneFetchError.map {
            "Obolo cannot finish iCloud sync. \(CKError(CKError.Code(rawValue: $0) ?? .internalError).localizedDescription)"
        }
    }

    /// Shown when the library schema requires a newer app.
    static let unreadMessage = "Obolo cannot merge the iCloud changes. Update Obolo and try again."
    static let damagedRecordMessage = "Obolo could not read some iCloud records. Other records can still sync."
    static let damagedPreferencesMessage = "Obolo could not read the iCloud settings record. Sync is waiting for a readable copy."

    struct SendFailure: Codable, Sendable {
        let code: Int
        let message: String

        init(_ error: CKError) {
            code = error.code.rawValue
            message = error.code == .quotaExceeded ? "Your iCloud storage is full." : error.localizedDescription
        }
    }

    mutating func noteRecordSend(_ recordID: CKRecord.ID, error: CKError?) {
        // A merge may have retired this write while the engine was sending it.
        if let error, let id = CloudKitRecordCodec.syncRecordID(for: recordID), pendingChange(for: id) != nil {
            recordSendErrors = recordSendErrors ?? [:]
            recordSendErrors?[recordID.recordName] = SendFailure(error)
        } else {
            recordSendErrors?.removeValue(forKey: recordID.recordName)
        }
    }

    private var hasSendErrors: Bool {
        zoneSendError != nil || recordSendErrors?.isEmpty == false
    }

    private var failedSend: SendFailure? {
        if let zoneSendError, !Self.isRetried(zoneSendError.code) { return zoneSendError }
        return recordSendErrors?.sorted(by: { $0.key < $1.key }).first {
            !Self.isRetried($0.value.code) && $0.value.code != CKError.Code.zoneNotFound.rawValue
        }?.value
    }

    /// Errors that `CKSyncEngine` documents it waits out and retries by itself.
    private static func isRetried(_ code: Int) -> Bool {
        let retried: [CKError.Code] = [
            .notAuthenticated, .accountTemporarilyUnavailable, .networkFailure, .networkUnavailable,
            .requestRateLimited, .serviceUnavailable, .zoneBusy
        ]
        return retried.contains { $0.rawValue == code }
    }

    /// The phase that this state supports.
    var phase: CloudSyncPhase {
        if accountNeedsApproval { return .paused }
        if hasUnreadRecords || failedSend != nil { return .failed }
        if let zoneFetchError { return Self.isRetried(zoneFetchError) ? .syncing : .failed }
        if !initialMergeCompleted || pendingChoice != nil || hasUnappliedRemoteChanges || hasSendErrors { return .syncing }
        return pendingChanges.isEmpty ? .current : .syncing
    }
}

private extension SyncedDocument {
    var storedRecords: [SyncRecordID: SyncRecord] {
        SyncedDocument(document: applying(to: .initial(baseCurrency: preferences.baseCurrency))).recordMap
    }
}

/// Atomic storage for the engine token, record change tags, and unsent work.
struct CloudSyncStateStore: Sendable {
    enum StoreError: LocalizedError, Equatable {
        /// A newer Obolo wrote the file. It stays in place, so that version can use it.
        case unsupportedVersion(found: Int, supported: Int)
        /// The file was read, but its contents do not decode. A read error from the
        /// file system is not this case: it can be temporary.
        case unreadable(reason: String)

        /// The Data pane shows this text after "Obolo cannot start iCloud sync."
        /// (`CloudKitSyncService.startFailureMessage`). The versions and the decoder's
        /// reason go to the log, not to the user.
        var errorDescription: String? {
            switch self {
            case .unsupportedVersion:
                "A newer version of Obolo wrote the iCloud sync state on this \(CloudSyncDevice.name). Update Obolo to continue. Your data on this \(CloudSyncDevice.name) is unchanged."
            case .unreadable:
                "Obolo cannot read the iCloud sync state on this \(CloudSyncDevice.name). Your data on this \(CloudSyncDevice.name) is unchanged."
            }
        }
    }

    /// What `loadForStart` found.
    enum StartingState: Sendable {
        /// The file loaded.
        case loaded(CloudSyncStateFile)
        /// There was no file. Sync starts with the fresh state, as on a first enable.
        case fresh(CloudSyncStateFile)
        /// The file did not decode. It is now at `movedTo`, and a fresh state that
        /// waits for the user's approval is saved in its place.
        case replacedUnreadable(CloudSyncStateFile, movedTo: URL)
    }

    nonisolated let url: URL

    init(url: URL) {
        self.url = url
    }

    func load() throws -> CloudSyncStateFile? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        let decoder = CloudSyncCoding.makeDecoder()
        // The version first: a file from a newer adapter is not damaged, and a newer
        // Obolo can still use it.
        let version: Int
        do {
            version = try decoder.decode(VersionProbe.self, from: data).version
        } catch {
            throw StoreError.unreadable(reason: error.localizedDescription)
        }
        // The prototype marked the entire cache v3, even with no overrides.
        // Its base and staged documents used schemas 1 and 2. Leave other
        // newer files in place for the build that owns them.
        if version == 3, var state = try? decoder.decode(CloudSyncStateFile.self, from: data),
           (1...2).contains(state.baseDocument.schemaVersion),
           state.pendingRemoteDocument.map({ (1...2).contains($0.schemaVersion) }) ?? true {
            state.version = CloudSyncStateFile.currentVersion
            return state
        }
        guard version <= CloudSyncStateFile.currentVersion else {
            throw StoreError.unsupportedVersion(
                found: version,
                supported: CloudSyncStateFile.currentVersion
            )
        }
        do {
            return try decoder.decode(CloudSyncStateFile.self, from: data)
        } catch {
            throw StoreError.unreadable(reason: error.localizedDescription)
        }
    }

    /// Loads the state for a new session.
    ///
    /// A file that does not decode is moved aside, never deleted, and `fresh` with
    /// `accountNeedsApproval` set is saved in its place. So sync waits for the user's
    /// continue action, on this launch and on each later one, and that action makes a
    /// backup before the first sync. Other errors (a file-system read error, a file
    /// from a newer adapter) are thrown, and the file stays where it is.
    func loadForStart(
        orFresh fresh: CloudSyncStateFile,
        now: Date
    ) throws -> StartingState {
        do {
            guard let state = try load() else { return .fresh(fresh) }
            return .loaded(state)
        } catch StoreError.unreadable {
            var paused = fresh
            paused.accountNeedsApproval = true
            let movedTo = try replaceUnreadableFile(with: paused, now: now)
            return .replacedUnreadable(paused, movedTo: movedTo)
        }
    }

    func save(_ state: CloudSyncStateFile) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try CloudSyncCoding.makeEncoder().encode(state)
        try data.write(to: url, options: [.atomic])
    }

    private struct VersionProbe: Decodable {
        let version: Int
    }

    /// Moves the file to `cloud-sync.json.corrupt-<yyyyMMdd-HHmmss>` beside itself, then
    /// saves `replacement` at the file's own path. Returns where the file went.
    ///
    /// The move never replaces a file: an existing quarantine name gets a `-2`, `-3`
    /// suffix. If the replacement cannot be saved, the file is moved back. Without a
    /// replacement, the next start would find no file and begin a first sync that the
    /// user did not start.
    private func replaceUnreadableFile(
        with replacement: CloudSyncStateFile,
        now: Date
    ) throws -> URL {
        let manager = FileManager.default
        // A fixed pattern, in a fixed locale, as for the store quarantine in the app.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)

        let folder = url.deletingLastPathComponent()
        let base = url.lastPathComponent
        var destination = folder.appending(
            path: "\(base).corrupt-\(stamp)",
            directoryHint: .notDirectory
        )
        var attempt = 2
        while manager.fileExists(atPath: destination.path(percentEncoded: false)) {
            destination = folder.appending(
                path: "\(base).corrupt-\(stamp)-\(attempt)",
                directoryHint: .notDirectory
            )
            attempt += 1
        }

        try manager.moveItem(at: url, to: destination)
        do {
            try save(replacement)
        } catch {
            try? manager.moveItem(at: destination, to: url)
            throw error
        }
        return destination
    }
}
