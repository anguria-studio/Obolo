import CloudKit
import CryptoKit
import Foundation
import OboloCore
import OSLog

private enum CloudSyncDevice {
    #if os(iOS)
    static let name = "iPhone"
    #else
    static let name = "Mac"
    #endif
    #if OBOLO_PHONE
    static let signIn = "Sign in to iCloud in iOS Settings to sync."
    #else
    static let signIn = "Sign in to iCloud in System Settings to use sync."
    #endif
}

private enum CloudSyncCoding {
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

/// Durable state that belongs to one CloudKit session on one Mac.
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
    /// By record name. Nil when there are none, and in a file written before this key.
    var unreadRecords: [String: UnreadRecord]?
    /// A choice of iCloud's side that the library may have and this file doesn't: saved
    /// before the library applies it, and gone once `settle` folds it in. Nil in a file
    /// written before this key.
    var pendingChoice: PendingChoice?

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

        /// Whether `library` has `changes`, with dates as the store file keeps them: a
        /// library read back from disk has whole seconds.
        func isApplied(in library: SyncedDocument) -> Bool {
            func stored(_ document: SyncedDocument) -> SyncedDocument {
                SyncedDocument(document: document.applying(
                    to: .initial(baseCurrency: document.preferences.baseCurrency)
                ))
            }
            return stored(library.applying(SyncChangeSet(changes: changes))) == stored(library)
        }
    }

    /// Finishes `pendingChoice` from the writes stored with it, when `library` has it.
    /// One the library doesn't have is dropped, and its conflict stays for the user.
    /// Returns the choice that finished.
    @discardableResult
    mutating func finishPendingChoice(in library: SyncedDocument) -> PendingChoice? {
        guard let choice = pendingChoice else { return nil }
        pendingChoice = nil
        guard choice.isApplied(in: library) else { return nil }
        settle(
            choice.conflict,
            merged: SyncMergeResult(
                document: library, conflicts: [],
                changesForLocalStore: SyncChangeSet(changes: []),
                changesForRemoteStore: SyncChangeSet(changes: [])
            ),
            library: library,
            cloudChanges: choice.cloudChanges
        )
        return choice
    }

    init(baseDocument: SyncedDocument) {
        self.baseDocument = baseDocument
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

    /// Folds in iCloud's side of `resolved`, once the library has applied it as `result`,
    /// and so ends its `pendingChoice`.
    ///
    /// A newer edit of the same record that came in meanwhile is another question: it stays
    /// for review, and this choice doesn't go to iCloud over it. This device's side of each
    /// conflict left is read again from `library`, the newest saved document, since keeping
    /// one can change another's (a turned-round rate, for one), and the user may have
    /// edited one while this choice applied.
    mutating func settle(
        _ resolved: SyncConflict, merged result: SyncMergeResult, library: SyncedDocument, cloudChanges: [SyncChange]
    ) {
        pendingChoice = nil
        let recordID = resolved.recordID
        let newerEdit = conflicts.contains { $0.recordID == recordID && $0 != resolved }
        conflicts.removeAll { $0 == resolved }
        if !newerEdit {
            pendingRemoteAssets.removeValue(forKey: CloudKitRecordCodec.recordID(for: recordID).recordName)
        }
        let records = library.recordMap
        conflicts = Array(Set((conflicts + result.conflicts).map { conflict in
            var conflict = conflict
            conflict.local = records[conflict.recordID]
            return conflict
        }))
        .filter { $0.local != $0.remote }
        .sorted { $0.recordID < $1.recordID }
        // In order: the picked currency's writes win over the merge's.
        for changes in [result.changesForRemoteStore.changes, cloudChanges] {
            enqueue(SyncChangeSet(changes: changes.filter { !newerEdit || $0.recordID != recordID }))
        }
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
    /// applied. A change that this Mac saved but did not queue (the queue write failed,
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
              !hasUnappliedRemoteChanges else { return SyncChangeSet(changes: []) }
        let expected = baseDocument.applying(SyncChangeSet(changes: pendingChanges))
        let conflictIDs = Set(conflicts.map(\.recordID))
        let changes = (
            SyncChangeSet(from: expected, to: localDocument).changes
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
        initialMergeCompleted && zoneCreated && !accountNeedsApproval && !hasUnappliedRemoteChanges
    }

    /// The first fetch can arrive in pages. Its rows and logos stay staged together
    /// until the whole fetch has finished, including after a restart.
    var canReplayRemoteChanges: Bool {
        !accountNeedsApproval && hasUnappliedRemoteChanges
            && (initialMergeCompleted || initialFetchCompleted == true)
    }

    var changesToSend: [SyncChange] {
        guard canSendRecords else { return [] }
        let conflictIDs = Set(conflicts.map(\.recordID))
        return pendingChanges.filter { !conflictIDs.contains($0.recordID) }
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
        if pendingRemoteRecordIDs?.contains(change.recordID) == true { return }
        let changeSet = SyncChangeSet(changes: [change])
        baseDocument = baseDocument.applying(changeSet)
        pendingRemoteDocument = pendingRemoteDocument?.applying(changeSet)
        let name = CloudKitRecordCodec.recordID(for: change.recordID).recordName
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
    /// follows an error says nothing of the zone: this Mac does not have its changes.
    /// A zone that is yet to be made has nothing to read.
    mutating func noteZoneFetch(error: CKError.Code?) {
        guard initialMergeCompleted, error != .zoneNotFound || zoneCreated else { return }
        zoneFetchError = error?.rawValue
    }

    /// Takes in what a fetch brought. Returns whether there is anything to keep.
    ///
    /// A record that does not decode is kept as it came (`unreadRecords`) and reported, and
    /// the others of its batch go on. Before the first merge it stops the fetch instead: a
    /// review must show everything. A name that is no record of Obolo's is left alone.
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
                guard initialMergeCompleted else { throw error }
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

    private mutating func keepUnread(_ record: CKRecord) {
        let name = record.recordID.recordName
        unreadRecords = unreadRecords ?? [:]
        unreadRecords?[name] = UnreadRecord(
            payload: record[CloudKitRecordCodec.payloadKey] as? Data,
            systemFields: CloudKitRecordCodec.systemFields(for: record),
            iconData: CloudKitRecordCodec.iconData(of: record)
        )
    }

    /// Tries again what could not be read, and stages what now can. Returns whether any did.
    mutating func readUnreadRecords() -> Bool {
        guard initialMergeCompleted, !accountNeedsApproval, let unread = unreadRecords, !unread.isEmpty else { return false }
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
        let payloadChanges = SyncChangeSet(from: remote, to: localDocument).changes
        pendingChanges = SyncChangeSet(changes: (iconSaves + payloadChanges).filter {
            conflictsByID[$0.recordID] == nil
        }).changes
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
    /// `pendingRemoteDocument` stays set when `AppModel` refuses a batch (a newer schema,
    /// or a save that failed), and the next start or fetch tries it again. After a failed
    /// save, `AppModel` also asks for one replay when a later local save succeeds
    /// (`CloudSyncService.replayRemoteChanges`). Until then
    /// this Mac does not have the iCloud data, so no sync counts as a success.
    var hasUnappliedRemoteChanges: Bool { pendingRemoteDocument != nil }

    /// Stamps `lastSuccessfulSyncAt` after a fetch, a send, or a replay that applied,
    /// unless a remote batch is still waiting to apply. Returns whether it stamped.
    mutating func recordSuccessfulSync(at date: Date) -> Bool {
        guard initialMergeCompleted, !accountNeedsApproval, !hasUnappliedRemoteChanges,
              !hasUnreadRecords, zoneFetchError == nil else { return false }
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
        if hasUnreadRecords { return Self.unreadMessage }
        return zoneFetchError.map {
            "Obolo cannot finish iCloud sync. \(CKError(CKError.Code(rawValue: $0) ?? .internalError).localizedDescription)"
        }
    }

    /// `AppModel`'s words for a batch that it cannot merge.
    static let unreadMessage = "Obolo cannot merge the iCloud changes. Update Obolo and try again."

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
        if hasUnreadRecords { return .failed }
        if let zoneFetchError { return Self.isRetried(zoneFetchError) ? .syncing : .failed }
        if !initialMergeCompleted || hasUnappliedRemoteChanges { return .syncing }
        return pendingChanges.isEmpty ? .current : .syncing
    }
}

/// Which zones a fetch may read. `isIsolated` is a test build, which reads its own zone only.
struct CloudSyncFetchScope {
    let scope: CKSyncEngine.FetchChangesOptions.Scope

    init(asked: CKSyncEngine.FetchChangesOptions.Scope, needsApproval: Bool, isIsolated: Bool) {
        let zoneID = CloudKitRecordCodec.zoneID
        if isIsolated {
            // Never an empty one while sync runs: a fetch that read no zone could still move
            // the database's token past a change in this one. While the account waits for
            // approval nothing is kept, not even a token, and the next engine starts anew.
            scope = .zoneIDs(needsApproval ? [] : [zoneID])
        } else {
            scope = needsApproval ? .allExcluding([zoneID]) : asked
        }
    }
}

/// A fetch when the app comes forward or the device wakes. A missed notification is
/// otherwise made good only by the next one.
enum CloudSyncActiveFetch {
    static let interval: TimeInterval = 60

    /// After the first merge, not while the account waits for approval, and at most once a
    /// minute.
    static func isDue(_ state: CloudSyncStateFile?, last: Date?, now: Date) -> Bool {
        guard let state, state.initialMergeCompleted, !state.accountNeedsApproval else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval || now < last
    }
}

/// One engine in place of another.
enum CloudSyncEngineSwap {
    /// Cancels `old` before the next one is made. `CKSyncEngine` is documented for several
    /// engines in a process only where each has a database of its own.
    static func replace<Engine: AnyObject & Sendable>(
        isolation: isolated (any Actor)? = #isolation,
        _ old: Engine?, cancel: (Engine) async -> Void, make: () -> Engine?
    ) async -> Engine? {
        if let old { await cancel(old) }
        return make()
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
        // A fixed pattern, in a fixed locale, as for the store quarantine in `AppModel`.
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

enum CloudKitRecordCodec {
    struct DecodedRecord: Sendable {
        let record: SyncRecord
        let iconData: Data?
    }

    enum CodecError: LocalizedError {
        case invalidRecordName
        case recordTypeMismatch
        case missingPayload
        case recordIdentityMismatch
        case invalidSystemFields

        /// A sent record that does not decode reaches the Data pane after "Obolo cannot
        /// finish iCloud sync." Each case means the same thing to the user.
        var errorDescription: String? {
            "Obolo cannot read a record from iCloud."
        }
    }

    #if OBOLO_SYNC_VALIDATION && OBOLO_VALIDATION_5B
    static let zoneName = "OboloValidation5b"
    #elseif OBOLO_SYNC_VALIDATION
    static let zoneName = "OboloValidation38"
    #elseif OBOLO_PHONE_DEV
    static let zoneName = "OboloPhoneDev"
    #else
    static let zoneName = "OboloData"
    #endif
    static let payloadKey = "payload"
    static let iconAssetKey = "iconAsset"
    static let maximumIconBytes = 8 * 1_024 * 1_024
    static let zoneID = CKRecordZone.ID(zoneName: zoneName)

    static func recordID(for id: SyncRecordID) -> CKRecord.ID {
        CKRecord.ID(recordName: id.sortKey, zoneID: zoneID)
    }

    static func syncRecordID(for recordID: CKRecord.ID) -> SyncRecordID? {
        guard recordID.zoneID == zoneID else { return nil }
        let name = recordID.recordName
        if name == "preferences" { return .preferences }
        if name.hasPrefix("subscription:"),
           let id = UUID(uuidString: String(name.dropFirst("subscription:".count))) {
            return .subscription(id)
        }
        if name.hasPrefix("category:"),
           let id = UUID(uuidString: String(name.dropFirst("category:".count))) {
            return .category(id)
        }
        if name.hasPrefix("manual-rate:") {
            let currency = Subscription.normalizedCurrency(
                String(name.dropFirst("manual-rate:".count))
            )
            guard currency.count == 3, currency.allSatisfy({ $0.isLetter }) else { return nil }
            return .manualRate(currency)
        }
        return nil
    }

    static func makeRecord(
        for value: SyncRecord,
        systemFields: Data?,
        iconsDirectory: URL
    ) throws -> CKRecord {
        let id = recordID(for: value.id)
        let cloudRecord: CKRecord
        if let systemFields {
            let decoded = try record(fromSystemFields: systemFields)
            guard decoded.recordID == id else { throw CodecError.invalidSystemFields }
            cloudRecord = decoded
        } else {
            cloudRecord = CKRecord(recordType: recordType(for: value), recordID: id)
        }
        guard cloudRecord.recordType == recordType(for: value) else {
            throw CodecError.recordTypeMismatch
        }

        cloudRecord[payloadKey] = try CloudSyncCoding.makeEncoder().encode(value)
        cloudRecord[iconAssetKey] = nil
        if case .subscription(let subscription) = value,
           let url = iconAssetURL(for: subscription, in: iconsDirectory) {
            cloudRecord[iconAssetKey] = CKAsset(fileURL: url)
        }
        return cloudRecord
    }

    static func decode(_ record: CKRecord) throws -> DecodedRecord {
        guard let id = syncRecordID(for: record.recordID) else {
            throw CodecError.invalidRecordName
        }
        guard let data = record[payloadKey] as? Data else {
            throw CodecError.missingPayload
        }
        let value = try CloudSyncCoding.makeDecoder().decode(SyncRecord.self, from: data)
        guard value.id == id else { throw CodecError.recordIdentityMismatch }
        guard record.recordType == recordType(for: value) else {
            throw CodecError.recordTypeMismatch
        }

        var iconData: Data?
        if case .subscription(let subscription) = value, safeImageFilename(for: subscription) != nil {
            iconData = Self.iconData(of: record)
        }
        return DecodedRecord(record: value, iconData: iconData)
    }

    /// The record's logo file. One that cannot be read is no reason to lose the record.
    static func iconData(of record: CKRecord) -> Data? {
        guard let asset = record[iconAssetKey] as? CKAsset, let fileURL = asset.fileURL, isSafeAssetFile(fileURL),
              let data = try? Data(contentsOf: fileURL), data.starts(with: pngSignature) else { return nil }
        return data
    }

    static func systemFields(for record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    static func containedIconURL(filename: String, in directory: URL) -> URL? {
        guard Icon.isValidImageFilename(filename) else { return nil }
        let candidate = directory
            .appending(path: filename, directoryHint: .notDirectory)
            .standardizedFileURL
        var folder = directory.standardizedFileURL.path(percentEncoded: false)
        if !folder.hasSuffix("/") { folder += "/" }
        guard candidate.path(percentEncoded: false).hasPrefix(folder) else { return nil }
        return candidate
    }

    static func iconAssetURL(
        for subscription: SyncedSubscription,
        in directory: URL
    ) -> URL? {
        guard let filename = safeImageFilename(for: subscription),
              let url = containedIconURL(filename: filename, in: directory),
              let attributes = try? FileManager.default.attributesOfItem(
                atPath: url.path(percentEncoded: false)
              ),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              size.intValue <= maximumIconBytes else { return nil }
        return url
    }

    static func iconFingerprint(
        for subscription: SyncedSubscription,
        in directory: URL
    ) -> String? {
        guard subscription.icon.imageFilename != nil else { return nil }
        guard let url = iconAssetURL(for: subscription, in: directory),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return "missing"
        }
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    private static let pngSignature = Data([137, 80, 78, 71, 13, 10, 26, 10])

    private static func isSafeAssetFile(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: url.path(percentEncoded: false)
        ),
        attributes[.type] as? FileAttributeType == .typeRegular,
        let size = attributes[.size] as? NSNumber else { return false }
        return size.intValue <= maximumIconBytes
    }

    private static func safeImageFilename(for subscription: SyncedSubscription) -> String? {
        guard let filename = subscription.icon.imageFilename,
              Icon.isValidImageFilename(filename),
              let fileID = UUID(uuidString: String(filename.dropLast(4))),
              fileID == subscription.id else { return nil }
        return filename
    }

    private static func recordType(for record: SyncRecord) -> CKRecord.RecordType {
        switch record {
        case .subscription: "OBSubscription"
        case .category: "OBCategory"
        case .preferences: "OBPreferences"
        case .manualRate: "OBManualRate"
        }
    }

    static func record(fromSystemFields data: Data) throws -> CKRecord {
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        guard let record = CKRecord(coder: unarchiver) else {
            throw CodecError.invalidSystemFields
        }
        return record
    }
}

/// Syncs the private Obolo zone after the user enables iCloud sync.
actor CloudKitSyncService: CloudSyncService, CKSyncEngineDelegate {
    static let containerIdentifier = "iCloud.studio.anguria.obolo"
    private static let accountApprovalMessage = "Select a first-sync action before Obolo uses this iCloud account."

    private static let log = Logger(
        subsystem: "studio.anguria.obolo",
        category: "CloudSync"
    )

    private let container: CKContainer
    private let stateStore: CloudSyncStateStore
    private let iconsDirectory: URL
    private let automaticallySync: Bool
    private let clock: @Sendable () -> Date
    private var syncEngine: CKSyncEngine?
    private var state: CloudSyncStateFile?
    private var latestLocalSnapshot: CloudSyncLocalSnapshot?
    private var receiveRemoteChanges: CloudSyncRemoteChangeHandler?
    private var reportStatus: CloudSyncStatusHandler?
    private var remoteReplayTask: Task<Bool, any Error>?
    private var sentIconFingerprints: [String: String] = [:]
    private var firstSyncBatchID = UUID()
    private var firstFetchTask: Task<Void, Never>?
    private var firstFetchError: (any Error)?
    private var isRunning = false
    private var lastActiveFetch: Date?
    private var isResolvingConflict = false
    /// Moves when a session starts, stops or changes account: an engine asked for by an
    /// earlier one is not made.
    private var sessionNumber = 0

    init(
        stateStore: CloudSyncStateStore,
        iconsDirectory: URL,
        container: CKContainer = CKContainer(identifier: containerIdentifier),
        automaticallySync: Bool = true,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.stateStore = stateStore
        self.iconsDirectory = iconsDirectory
        self.container = container
        self.automaticallySync = automaticallySync
        self.clock = clock
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        CloudSyncTrace.shared.use(stateStore.url.deletingLastPathComponent().appending(
            path: CloudSyncTrace.fileName, directoryHint: .notDirectory
        ))
        #endif
    }

    #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
    private nonisolated func trace(_ line: String) { CloudSyncTrace.shared.log(line) }
    #endif

    func start(
        localDocument: SyncedDocument,
        receiveRemoteChanges: @escaping CloudSyncRemoteChangeHandler,
        reportStatus: @escaping CloudSyncStatusHandler
    ) async {
        guard syncEngine == nil else { return }
        isRunning = true
        sessionNumber += 1
        firstSyncBatchID = UUID()
        firstFetchError = nil
        self.receiveRemoteChanges = receiveRemoteChanges
        self.reportStatus = reportStatus
        latestLocalSnapshot = CloudSyncLocalSnapshot(document: localDocument)
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        trace("session start")
        #endif
        await reportStatus(CloudSyncSnapshot(phase: .preparing))

        do {
            guard try await accountIsAvailable() else { return }
            let fresh = CloudSyncStateFile(baseDocument: emptyDocument(using: localDocument))
            switch try stateStore.loadForStart(orFresh: fresh, now: clock()) {
            case .loaded(let loaded):
                state = loaded
            case .fresh(let fresh):
                state = fresh
            case .replacedUnreadable(let paused, let movedTo):
                // The continue action (`approveCurrentAccount`) starts the first sync
                // after `AppModel` makes a backup. The saved state keeps sync paused on
                // later launches too.
                state = paused
                Self.log.error(
                    "Cloud sync moved an unreadable state file to \(movedTo.lastPathComponent, privacy: .public)"
                )
                await publishStatus(
                    phase: .paused,
                    message: "Obolo cannot read the iCloud sync state on this \(CloudSyncDevice.name). Your data on this \(CloudSyncDevice.name) is unchanged."
                )
                return
            }
            // An update may read what the last version could not.
            if var current = state, current.readUnreadRecords() { state = current }
            // A conflict choice that reached the library and not the state file, before
            // anything else reads the library against it.
            if state?.pendingChoice != nil, !isResolvingConflict {
                do {
                    try await finishPendingChoice()
                } catch {
                    // It stays in the file, and choosing again finishes it.
                    Self.log.error("Cloud sync cannot finish a conflict choice: \(error.localizedDescription, privacy: .public)")
                }
            }
            // A first session refetches before offering even a previously staged review.
            if state?.initialMergeCompleted == true, try await replayRemoteChangesIfNeeded() {
                try await finishAppliedReplay()
            }
            // A local change that a failed queue write, or a session with sync off, did
            // not queue is otherwise never sent: this session compares later saves with
            // `localDocument`, which already has the change.
            if var current = state, let local = latestLocalSnapshot?.document {
                current.enqueueUnqueuedLocalChanges(
                    in: local,
                    iconFingerprints: iconFingerprints(in: local)
                )
                state = current
            }
            if let state { try persist(state) }
            guard state?.accountNeedsApproval != true else {
                await publishStatus(
                    phase: .paused,
                    message: Self.accountApprovalMessage
                )
                return
            }
            initializeEngine()
            refreshEnginePendingChanges()
            await publishStatus(phase: .syncing)
        } catch {
            Self.log.error("Cloud sync cannot start: \(String(describing: error), privacy: .public)")
            await publishStatus(
                phase: .failed,
                message: Self.startFailureMessage(for: error)
            )
        }
    }

    /// The Data pane's line for a start that failed.
    ///
    /// The errors on this path are a `CloudSyncStateStore.StoreError` (its own sentence;
    /// a file from a newer Obolo stays in place), a file-system error from Foundation, or
    /// a CloudKit error from the account check. The last two carry the system's
    /// localized sentence.
    static func startFailureMessage(for error: any Error) -> String {
        "Obolo cannot start iCloud sync. \(error.localizedDescription)"
    }

    /// Silent: what it brings comes as any other event does, and an error of its own says
    /// nothing that the engine's events don't.
    func fetchLatest() async {
        guard isRunning, let syncEngine, CloudSyncActiveFetch.isDue(state, last: lastActiveFetch, now: clock()) else { return }
        lastActiveFetch = clock()
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        trace("active fetch: asked")
        #endif
        do {
            try await syncEngine.fetchChanges()
            #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
            trace("active fetch: done")
            #endif
        } catch {
            #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
            trace("active fetch: error=\(CloudSyncTrace.error(error))")
            #endif
            Self.log.notice("Cloud sync did not fetch on becoming active: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stop() async {
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        trace("session stop")
        #endif
        isRunning = false
        sessionNumber += 1
        firstFetchTask?.cancel()
        firstFetchTask = nil
        remoteReplayTask?.cancel()
        if let syncEngine { await syncEngine.cancelOperations() }
        _ = try? await remoteReplayTask?.value
        syncEngine = nil
        sentIconFingerprints.removeAll()
        receiveRemoteChanges = nil
        latestLocalSnapshot = nil
        await reportStatus?(.disabled)
        reportStatus = nil
    }

    func localDocumentDidSave(_ snapshot: CloudSyncLocalSnapshot) async {
        guard isRunning, var state, let previous = latestLocalSnapshot,
              snapshot.remoteRevision >= previous.remoteRevision else { return }
        let document = snapshot.document
        guard state.enqueueSavedLocalChanges(
            from: previous.document,
            to: document,
            iconFingerprints: iconFingerprints(in: document)
        ) else {
            latestLocalSnapshot = snapshot
            return
        }

        do {
            try persist(state)
            self.state = state
            latestLocalSnapshot = snapshot
            if state.canSendRecords { refreshEnginePendingChanges() }
            await publishStatus(
                phase: state.accountNeedsApproval ? .paused : .syncing,
                message: state.accountNeedsApproval ? Self.accountApprovalMessage : nil
            )
        } catch {
            if state.hasUnappliedRemoteChanges { latestLocalSnapshot = snapshot }
            Self.log.error("Cloud sync cannot queue a local change: \(error.localizedDescription, privacy: .public)")
            await publishStatus(
                phase: .failed,
                message: "Obolo cannot queue the iCloud changes. \(error.localizedDescription)"
            )
        }
    }

    func resolveConflict(
        _ reviewed: SyncConflict,
        choice: SyncConflictChoice,
        keeping: SyncRateChoice?
    ) async -> Bool {
        await waitForRemoteReplay()
        let recordID = reviewed.recordID
        guard isRunning,
              !isResolvingConflict,
              let started = state,
              started.initialMergeCompleted,
              !started.accountNeedsApproval
        else { return false }
        // One choice at a time: another, while this one waits for the library, would find
        // this one's `pendingChoice` and not yet the library that has it.
        isResolvingConflict = true
        defer { isResolvingConflict = false }
        if started.pendingChoice != nil {
            // An earlier choice reached the library and not this file. It finishes as it was
            // worked out then: the library has changed what working it out again gives.
            do {
                let finished = try await finishPendingChoice()
                if let finished, choice == .remote, finished.conflict == reviewed,
                   finished.quotedIn == keeping?.quotedIn {
                    await publishCurrentStatus()
                    return true
                }
            } catch {
                await publishStatus(
                    phase: .failed,
                    message: "Obolo cannot save the conflict choice. \(error.localizedDescription)"
                )
                return false
            }
        }
        guard isRunning,
              var state,
              !state.accountNeedsApproval,
              let conflict = state.conflicts.first(where: { $0.recordID == recordID }),
              // A newer edit since makes the choice about something the user didn't see.
              conflict == reviewed,
              let localDocument = latestLocalSnapshot?.document
        else { return false }
        let changes: [SyncChange]
        if choice == .remote, conflict.needsQuoteCurrency {
            // iCloud's rate of unknown currency, in the one the user picked, doing what the
            // user saw it do. A sync since may have changed that.
            guard let keeping,
                  let now = conflict.keepingRemoteRate(quotedIn: keeping.quotedIn, in: localDocument),
                  now.effects == keeping.effects
            else { return false }
            changes = now.changes
        } else {
            changes = [conflict.resolution(choice)]
        }

        switch choice {
        case .local:
            state.conflicts.removeAll { $0.recordID == recordID }
            state.pendingRemoteAssets.removeValue(
                forKey: CloudKitRecordCodec.recordID(for: recordID).recordName
            )
            state.enqueue(SyncChangeSet(changes: changes))
            do {
                try persist(state)
                self.state = state
                if state.canSendRecords { refreshEnginePendingChanges() }
                await publishStatus(phase: .syncing)
                return true
            } catch {
                await publishStatus(
                    phase: .failed,
                    message: "Obolo cannot save the conflict choice. \(error.localizedDescription)"
                )
                return false
            }

        case .remote:
            guard let receiveRemoteChanges else { return false }
            let local = localDocument
            // This file holds the choice before the library does, so a failure between the
            // two saves loses none of it: a retry or the next start finishes it.
            let pending = CloudSyncStateFile.PendingChoice(
                conflict: conflict,
                changes: changes,
                // iCloud still has the rate without its currency: it goes back with the one
                // picked.
                cloudChanges: conflict.needsQuoteCurrency ? changes : [],
                quotedIn: conflict.needsQuoteCurrency ? keeping?.quotedIn : nil
            )
            state.pendingChoice = pending
            do {
                try persist(state)
                self.state = state
            } catch {
                await publishStatus(
                    phase: .failed,
                    message: "Obolo cannot save the conflict choice. \(error.localizedDescription)"
                )
                return false
            }
            let selectedRemote = local.applying(SyncChangeSet(changes: changes))
            // Refused, the library is as it was. The choice stays in this file until the
            // next one, or the next start, finds the library without it and drops it.
            guard let merge = await receiveRemoteChanges(local, selectedRemote, nil),
                  let latestState = self.state,
                  !latestState.accountNeedsApproval
            else {
                await publishStatus(
                    phase: .failed,
                    message: "Obolo cannot apply the iCloud version."
                )
                return false
            }
            let result = merge.result
            latestLocalSnapshot = latestLocalSnapshot?.afterApplying(merge)

            do {
                try await applyRemoteAssets(
                    from: latestState, result: result, changes: changes
                )
            } catch {
                await publishStatus(phase: .failed, message: "Obolo cannot save the iCloud logo. \(error.localizedDescription)")
                return false
            }

            guard var currentState = self.state,
                  !currentState.accountNeedsApproval else { return false }
            currentState.settle(
                conflict, merged: result,
                library: latestLocalSnapshot?.document ?? result.document,
                cloudChanges: pending.cloudChanges
            )
            currentState.localIconFingerprints = iconFingerprints(in: result.document)
            do {
                try persist(currentState)
                self.state = currentState
                if currentState.canSendRecords { refreshEnginePendingChanges() }
                await publishCurrentStatus()
                return true
            } catch {
                await publishStatus(
                    phase: .failed,
                    message: "Obolo cannot save the conflict choice. \(error.localizedDescription)"
                )
                return false
            }
        }
    }

    /// Finishes `pendingChoice` from the writes stored with it, with the logo iCloud's side
    /// brings (`CloudSyncStateFile.finishPendingChoice`). Returns the choice that finished.
    private func finishPendingChoice() async throws -> CloudSyncStateFile.PendingChoice? {
        guard let started = state, let pending = started.pendingChoice,
              let library = latestLocalSnapshot?.document else { return nil }
        if pending.isApplied(in: library) {
            try await applyRemoteAssets(
                from: started,
                result: SyncMergeResult(
                    document: library, conflicts: [],
                    changesForLocalStore: SyncChangeSet(changes: []),
                    changesForRemoteStore: SyncChangeSet(changes: [])
                ),
                changes: pending.changes
            )
        }
        guard var latest = state, latest.pendingChoice == pending,
              let library = latestLocalSnapshot?.document else { return nil }
        let finished = latest.finishPendingChoice(in: library)
        if finished != nil { latest.localIconFingerprints = iconFingerprints(in: library) }
        try persist(latest)
        state = latest
        if latest.canSendRecords { refreshEnginePendingChanges() }
        return finished
    }

    func approveCurrentAccount(localDocument: SyncedDocument) async {
        guard isRunning else { return }
        isRunning = false
        sessionNumber += 1
        firstFetchTask?.cancel()
        firstFetchTask = nil
        remoteReplayTask?.cancel()
        if let syncEngine { await syncEngine.cancelOperations() }
        _ = try? await remoteReplayTask?.value
        syncEngine = nil
        sentIconFingerprints.removeAll()
        latestLocalSnapshot = CloudSyncLocalSnapshot(document: localDocument)

        firstSyncBatchID = UUID()
        firstFetchError = nil
        var resetState = CloudSyncStateFile(
            baseDocument: emptyDocument(using: localDocument)
        )
        resetState.localIconFingerprints = iconFingerprints(in: localDocument)
        do {
            try persist(resetState)
            state = resetState
            isRunning = true
            initializeEngine()
            await publishStatus(phase: .syncing)
        } catch {
            isRunning = true
            await publishStatus(
                phase: .failed,
                message: "Obolo cannot prepare sync for this iCloud account. \(error.localizedDescription)"
            )
        }
    }

    /// Offers the kept remote batch to `AppModel` again, on the path that a start and a
    /// fetch use (`replayRemoteChangesIfNeeded`). `AppModel` calls this after a local
    /// save succeeds, when the last batch failed because the store could not save it.
    func replayRemoteChanges(approving reviewID: UUID?) async {
        // A click can arrive while the preceding fetch is still publishing its preview.
        await waitForRemoteReplay()
        guard isRunning, let syncEngine, let state,
              !state.accountNeedsApproval, state.hasUnappliedRemoteChanges else { return }
        if let reviewID, !state.initialMergeCompleted {
            while let fetch = firstFetchTask { await fetch.value }
            guard isRunning, self.syncEngine === syncEngine, self.state?.accountNeedsApproval == false else { return }
            // Other devices may edit iCloud while the sheet is open.
            await startFirstFetch(using: syncEngine, approving: reviewID).value
            return
        }
        do {
            if try await replayRemoteChangesIfNeeded(approving: reviewID) {
                try await finishAppliedReplay()
            }
            await publishCurrentStatus()
        } catch {
            Self.log.error("Cloud sync cannot replay remote changes: \(error.localizedDescription, privacy: .public)")
            await publishStatus(
                phase: .failed,
                message: "Obolo cannot finish iCloud sync. \(error.localizedDescription)"
            )
        }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        traceEvent(event, engine: syncEngine)
        #endif
        // An AppModel-initiated replay may already be waiting for the store. Let it
        // commit before handling the next change to either of its snapshots.
        switch event {
        case .fetchedRecordZoneChanges, .fetchedDatabaseChanges, .sentRecordZoneChanges,
             .sentDatabaseChanges, .didFetchRecordZoneChanges, .accountChange:
            await waitForRemoteReplay()
        default:
            break
        }
        guard isRunning, self.syncEngine === syncEngine else {
            #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
            trace("  ignored: \(isRunning ? "another engine's" : "stopped")")
            #endif
            return
        }
        do {
            switch event {
            case .stateUpdate(let update):
                guard var state, state.acceptsToken(firstFetchFailed: firstFetchError != nil) else { return }
                state.engineState = update.stateSerialization
                try persist(state)
                self.state = state
            case .fetchedRecordZoneChanges(let changes):
                try await handleFetchedRecordChanges(changes)
            case .fetchedDatabaseChanges(let changes):
                try await handleFetchedDatabaseChanges(changes, syncEngine: syncEngine)
            case .sentRecordZoneChanges(let changes):
                try await handleSentRecordChanges(changes, syncEngine: syncEngine)
            case .sentDatabaseChanges(let changes):
                try await handleSentDatabaseChanges(changes, syncEngine: syncEngine)
            case .accountChange(let change):
                try await handleAccountChange(change, syncEngine: syncEngine)
            case .didFetchRecordZoneChanges(let fetch):
                guard let state, !state.accountNeedsApproval, fetch.zoneID == CloudKitRecordCodec.zoneID else { return }
                guard let error = fetch.error else {
                    try noteZoneFetch(error: nil)
                    return
                }
                if state.requiresApprovalForMissingZone(error.code, zoneID: fetch.zoneID) {
                    try await pauseForRemovedZone(using: syncEngine)
                } else if !state.initialMergeCompleted, !isMissingFreshValidationZone(error) {
                    firstFetchError = error
                } else {
                    try noteZoneFetch(error: error.code)
                }
            case .didFetchChanges:
                // The explicit first fetch also reports database-level failures,
                // which this delegate event alone cannot distinguish from an empty library.
                guard state?.initialMergeCompleted == true, state?.accountNeedsApproval == false else { return }
                try await finishCycle(using: syncEngine)
            case .didSendChanges:
                guard state?.accountNeedsApproval != true else { return }
                try await finishCycle(using: syncEngine)
            case .willFetchChanges,
                 .willFetchRecordZoneChanges,
                 .willSendChanges:
                break
            @unknown default:
                Self.log.notice("Cloud sync received an event from a newer system.")
            }
        } catch {
            if state?.initialMergeCompleted == false { firstFetchError = error }
            #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
            trace("  handler error=\(CloudSyncTrace.error(error))")
            #endif
            Self.log.error("Cloud sync cannot handle an event: \(error.localizedDescription, privacy: .public)")
            await publishStatus(
                phase: .failed,
                message: "Obolo cannot finish iCloud sync. \(error.localizedDescription)"
            )
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard isRunning, self.syncEngine === syncEngine, let state else { return nil }
        let batch = Self.makeRecordZoneChangeBatch(
            state: state,
            pending: syncEngine.state.pendingRecordZoneChanges,
            scope: context.options.scope,
            iconsDirectory: iconsDirectory
        )
        for record in batch?.recordsToSave ?? [] {
            let name = record.recordID.recordName
            sentIconFingerprints[name] = state.localIconFingerprints[name]
        }
        return batch
    }

    static func makeRecordZoneChangeBatch(
        state: CloudSyncStateFile,
        pending: [CKSyncEngine.PendingRecordZoneChange],
        scope: CKSyncEngine.SendChangesOptions.Scope = .all,
        iconsDirectory: URL
    ) -> CKSyncEngine.RecordZoneChangeBatch? {
        let engineChanges = Set(pending.filter { scope.contains($0) })
        var recordsToSave: [CKRecord] = []
        var recordIDsToDelete: [CKRecord.ID] = []
        for change in state.changesToSend where engineChanges.contains(change.cloudKitPendingChange) {
            let recordID = CloudKitRecordCodec.recordID(for: change.recordID)
            switch change {
            case .save(let value):
                do {
                    recordsToSave.append(try CloudKitRecordCodec.makeRecord(
                        for: value,
                        systemFields: state.recordSystemFields[recordID.recordName],
                        iconsDirectory: iconsDirectory
                    ))
                } catch {
                    Self.log.error("Cloud sync cannot encode a record: \(error.localizedDescription, privacy: .public)")
                }
            case .delete:
                recordIDsToDelete.append(recordID)
            }
            // CloudKit allows up to 250 saves and deletions in one request.
            if recordsToSave.count + recordIDsToDelete.count == 250 { break }
        }
        guard !recordsToSave.isEmpty || !recordIDsToDelete.isEmpty else { return nil }
        return CKSyncEngine.RecordZoneChangeBatch(
            recordsToSave: recordsToSave,
            recordIDsToDelete: recordIDsToDelete
        )
    }

    func nextFetchChangesOptions(
        _ context: CKSyncEngine.FetchChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.FetchChangesOptions {
        var options = context.options
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        let isIsolated = true
        #else
        let isIsolated = false
        #endif
        let scope = CloudSyncFetchScope(
            asked: options.scope, needsApproval: state?.accountNeedsApproval == true, isIsolated: isIsolated
        )
        options.scope = scope.scope
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        trace("fetch options: reason=\(context.reason == .manual ? "manual" : "scheduled") asked=\(CloudSyncTrace.scope(context.options.scope)) given=\(CloudSyncTrace.scope(scope.scope)) engine=\(self.syncEngine === syncEngine ? "current" : "other")")
        #endif
        if isIsolated { options.prioritizedZoneIDs = options.prioritizedZoneIDs.filter { scope.scope.contains($0) } }
        return options
    }

    private func initializeEngine() {
        guard let state else { return }
        var configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: state.engineState,
            delegate: self
        )
        // Keep the first session fetch-only until the reviewed merge is durable.
        configuration.automaticallySync = state.initialMergeCompleted && automaticallySync
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        configuration.subscriptionID = "\(CloudKitRecordCodec.zoneName)-\(CloudSyncDevice.name)"
        #endif
        let engine = CKSyncEngine(configuration)
        syncEngine = engine
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        trace("engine made: automatic=\(configuration.automaticallySync) token=\(state.engineState == nil ? "none" : "kept") zoneCreated=\(state.zoneCreated)")
        #endif
        guard !state.accountNeedsApproval else { return }
        if !state.initialMergeCompleted {
            startFirstFetch(using: engine)
        } else if !state.zoneCreated {
            engine.state.add(pendingDatabaseChanges: [
                .saveZone(CKRecordZone(zoneID: CloudKitRecordCodec.zoneID))
            ])
        }
    }

    private func handleFetchedRecordChanges(
        _ event: CKSyncEngine.Event.FetchedRecordZoneChanges
    ) async throws {
        guard var state, !state.accountNeedsApproval else { return }
        guard try state.ingest(
            saved: event.modifications.map(\.record), deleted: event.deletions.map(\.recordID)
        ) else { return }
        if !state.initialMergeCompleted { firstSyncBatchID = UUID() }
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        trace("staged: \(CloudSyncTrace.ids((state.pendingRemoteRecordIDs ?? []).map(\.sortKey).sorted())) unread=\(state.unreadRecords?.count ?? 0)")
        #endif
        try keepRemoteChanges(state)
        try await replayRemoteChangesIfNeeded()
    }

    private func handleFetchedDatabaseChanges(
        _ event: CKSyncEngine.Event.FetchedDatabaseChanges,
        syncEngine: CKSyncEngine
    ) async throws {
        let zoneID = CloudKitRecordCodec.zoneID
        guard var state, !state.accountNeedsApproval else { return }
        if event.deletions.contains(where: { $0.zoneID == zoneID }) {
            try await pauseForRemovedZone(using: syncEngine)
        } else if !state.zoneCreated, event.modifications.contains(where: { $0.zoneID == zoneID }) {
            state.zoneCreated = true
            try persist(state)
            self.state = state
            refreshEnginePendingChanges()
        }
    }

    private func pauseForRemovedZone(using engine: CKSyncEngine) async throws {
        guard var state, !state.accountNeedsApproval else { return }
        state.pauseForRemovedZone()
        // Block record and zone sends even if the state file cannot be written.
        self.state = state
        sentIconFingerprints.removeAll()
        refreshEnginePendingChanges()
        let zoneID = CloudKitRecordCodec.zoneID
        engine.state.remove(pendingDatabaseChanges: engine.state.pendingDatabaseChanges.filter { change in
            switch change {
            case .saveZone(let zone): zone.zoneID == zoneID
            case .deleteZone(let id): id == zoneID
            @unknown default: false
            }
        })
        Task { await engine.cancelOperations() }
        try persist(state)
        await publishStatus(
            phase: .paused,
            message: "The Obolo iCloud data was removed. Your data on this \(CloudSyncDevice.name) is unchanged."
        )
    }

    @discardableResult
    private func startFirstFetch(using engine: CKSyncEngine, approving reviewID: UUID? = nil) -> Task<Void, Never> {
        let task = Task {
            await fetchFirstSync(using: engine, approving: reviewID)
            if syncEngine === engine { firstFetchTask = nil }
        }
        firstFetchTask = task
        return task
    }

    /// A successful fetch covers every page and the database itself. Each page and
    /// its token are staged together. A failed or interrupted fetch cannot start uploads.
    private func fetchFirstSync(using engine: CKSyncEngine, approving reviewID: UUID? = nil) async {
        guard isRunning, syncEngine === engine, var fetching = state,
              !fetching.initialMergeCompleted, !fetching.accountNeedsApproval else { return }
        do {
            fetching.initialFetchCompleted = false
            try keepRemoteChanges(fetching)
            firstFetchError = nil
            await publishStatus(phase: .preparing)
            do {
                try await engine.fetchChanges()
            } catch where isMissingFreshValidationZone(error) {
                // The first fetch can encounter a validation zone that has never existed.
                // Initial merge queues its creation once the reviewed data is durable.
            }
            guard isRunning, syncEngine === engine, var fetched = state,
                  !fetched.accountNeedsApproval else { return }
            if let firstFetchError { throw firstFetchError }
            if fetched.pendingRemoteDocument == nil { fetched.stageRemoteChanges(SyncChangeSet(changes: [])) }
            fetched.initialFetchCompleted = true
            try keepRemoteChanges(fetched)
            if try await replayRemoteChangesIfNeeded(approving: reviewID) {
                try await finishAppliedReplay()
            }
            await publishCurrentStatus()
        } catch {
            guard isRunning, syncEngine === engine, state?.accountNeedsApproval == false else { return }
            await publishStatus(phase: .failed, message: "Obolo could not complete the first sync. \(error.localizedDescription)")
        }
    }

    private func isMissingFreshValidationZone(_ error: any Error) -> Bool {
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        guard let state, !state.initialMergeCompleted, !state.zoneCreated,
              state.pendingRemoteRecordIDs?.isEmpty != false,
              let cloudError = error as? CKError else { return false }
        if cloudError.code == .zoneNotFound { return true }
        guard cloudError.code == .partialFailure,
              let zoneErrors = cloudError.partialErrorsByItemID, zoneErrors.count == 1,
              let zoneError = zoneErrors[CloudKitRecordCodec.zoneID] as? CKError else { return false }
        return zoneError.code == .zoneNotFound
        #else
        return false
        #endif
    }

    private func markInitialMergeCompleted() async throws {
        guard var mergedState = self.state,
              !mergedState.initialMergeCompleted,
              mergedState.pendingRemoteDocument == nil,
              !mergedState.accountNeedsApproval else { return }
        mergedState.initialMergeCompleted = true
        try persist(mergedState)
        self.state = mergedState

        firstFetchTask = nil
        // The first engine only fetched. Resume automatic sync with the saved
        // tokens and expose the upload queue after installing the reviewed changes.
        //
        // It is let go before the next one is made. `cancelOperations` is documented as
        // asynchronous, so events of its may still come: `handleEvent` drops them, as
        // `syncEngine` is another engine's or nil. That loses nothing:
        // - a token or a batch dropped here was in neither the state nor its file, so the
        //   next engine, made from the last token in the state, fetches from before it;
        //   what it fetches twice merges to the same;
        // - it had nothing to send: records wait for the merge that has only now been saved,
        //   and its zone and record queues are filled only by `initializeEngine` and
        //   `refreshEnginePendingChanges`, for the next engine;
        // - an account change is told again: the next engine compares the account with the
        //   one in the serialized state it starts from.
        let session = sessionNumber
        let first = syncEngine
        syncEngine = nil
        _ = await CloudSyncEngineSwap.replace(first) { await $0.cancelOperations() } make: { () -> CKSyncEngine? in
            // Stopped, or on another account, while the first one was let go.
            guard isRunning, sessionNumber == session, syncEngine == nil else { return nil }
            initializeEngine()
            return syncEngine
        }
        refreshEnginePendingChanges()
    }

    /// Offers the kept remote batch to `AppModel`. Returns true when it applied and the
    /// state no longer keeps it.
    @discardableResult
    private func replayRemoteChangesIfNeeded(approving reviewID: UUID? = nil) async throws -> Bool {
        if let remoteReplayTask { return try await remoteReplayTask.value }
        guard isRunning,
              let state,
              state.canReplayRemoteChanges,
              let remote = state.pendingRemoteDocument,
              let receiveRemoteChanges else { return false }
        let base = state.baseDocument
        let firstSync = state.initialMergeCompleted ? nil : FirstSyncBatch(
            id: firstSyncBatchID,
            logoIDs: Set(state.pendingRemoteAssets.keys.compactMap { name in
                CloudKitRecordCodec.syncRecordID(for: CKRecord.ID(recordName: name, zoneID: CloudKitRecordCodec.zoneID))
            }),
            approvedReviewID: reviewID
        )
        let task = Task {
            defer { remoteReplayTask = nil }
            guard let merge = await receiveRemoteChanges(base, remote, firstSync) else {
                #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
                trace("merge: refused, \(state.pendingRemoteRecordIDs?.count ?? 0) records wait")
                #endif
                return false
            }
            #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
            trace("merge: applied, local=\(merge.result.changesForLocalStore.changes.count) remote=\(merge.result.changesForRemoteStore.changes.count) conflicts=\(merge.result.conflicts.count)")
            #endif
            return try await self.finishRemoteReplay(merge, of: remote)
        }
        remoteReplayTask = task
        guard try await task.value else { return false }
        // More came while that one merged: its own merge follows.
        guard self.state?.canReplayRemoteChanges == true else { return true }
        return try await replayRemoteChangesIfNeeded(approving: reviewID)
    }

    private func waitForRemoteReplay() async {
        while let task = remoteReplayTask {
            _ = try? await task.value
        }
    }

    private func finishRemoteReplay(_ merge: CloudSyncAppliedMerge, of merged: SyncedDocument) async throws -> Bool {
        guard isRunning, !Task.isCancelled,
              let currentState = self.state,
              !currentState.accountNeedsApproval,
              currentState.hasUnappliedRemoteChanges else { return false }
        latestLocalSnapshot = latestLocalSnapshot?.afterApplying(merge)

        try await applyRemoteAssets(from: currentState, result: merge.result)
        guard isRunning, !Task.isCancelled,
              var latestState = self.state,
              !latestState.accountNeedsApproval,
              let local = latestLocalSnapshot?.document else { return false }
        latestState.finishRemoteMerge(
            with: merge.result,
            merged: merged,
            localDocument: local,
            iconFingerprints: iconFingerprints(in: local)
        )
        try persist(latestState)
        self.state = latestState
        refreshEnginePendingChanges()
        return true
    }

    /// Release queued uploads and stamp success only after the local merge commits.
    private func finishAppliedReplay() async throws {
        if state?.replayCompletesInitialMerge == true {
            try await markInitialMergeCompleted()
        }
        try markSyncSuccessful()
    }

    private func handleSentRecordChanges(
        _ event: CKSyncEngine.Event.SentRecordZoneChanges,
        syncEngine: CKSyncEngine
    ) async throws {
        guard var state, !state.accountNeedsApproval else { return }
        // A zone-level failure invalidates acknowledgements for this entire batch.
        let zoneRemoved = event.failedRecordSaves.contains { failure in
            state.requiresApprovalForMissingZone(failure.error.code, zoneID: failure.record.recordID.zoneID)
        } || event.failedRecordDeletes.contains { recordID, error in
            state.requiresApprovalForMissingZone(error.code, zoneID: recordID.zoneID)
        }
        if zoneRemoved {
            try await pauseForRemovedZone(using: syncEngine)
            return
        }
        var acknowledgedIDs: Set<SyncRecordID> = []

        for record in event.savedRecords {
            let decoded = try CloudKitRecordCodec.decode(record)
            state.acknowledgeSentChange(
                .save(decoded.record),
                systemFields: CloudKitRecordCodec.systemFields(for: record),
                sentIconFingerprint: sentIconFingerprints.removeValue(forKey: record.recordID.recordName)
            )
            acknowledgedIDs.insert(decoded.record.id)
        }

        for recordID in event.deletedRecordIDs {
            guard let id = CloudKitRecordCodec.syncRecordID(for: recordID) else { continue }
            state.acknowledgeSentChange(.delete(id), systemFields: nil)
            acknowledgedIDs.insert(id)
        }

        var serverRecords: [CKRecord] = []
        var serverDeletions: [SyncRecordID] = []
        var retryZone = false
        for failure in event.failedRecordSaves where failure.record.recordID.zoneID == CloudKitRecordCodec.zoneID {
            sentIconFingerprints.removeValue(forKey: failure.record.recordID.recordName)
            switch failure.error.code {
            case .serverRecordChanged:
                if let serverRecord = failure.error.serverRecord {
                    serverRecords.append(serverRecord)
                }
            case .zoneNotFound:
                retryZone = true
                state.recordSystemFields.removeValue(forKey: failure.record.recordID.recordName)
            case .unknownItem:
                if let id = CloudKitRecordCodec.syncRecordID(for: failure.record.recordID) {
                    serverDeletions.append(id)
                }
            default:
                break
            }
        }
        for (recordID, error) in event.failedRecordDeletes where recordID.zoneID == CloudKitRecordCodec.zoneID {
            switch error.code {
            case .serverRecordChanged:
                if let serverRecord = error.serverRecord {
                    serverRecords.append(serverRecord)
                }
            case .zoneNotFound:
                retryZone = true
            case .unknownItem:
                if let id = CloudKitRecordCodec.syncRecordID(for: recordID) {
                    state.acknowledgeSentChange(.delete(id), systemFields: nil)
                    acknowledgedIDs.insert(id)
                }
            default:
                break
            }
        }

        if retryZone { state.zoneCreated = false }
        try persist(state)
        self.state = state
        if retryZone {
            syncEngine.state.add(pendingDatabaseChanges: [
                .saveZone(CKRecordZone(zoneID: CloudKitRecordCodec.zoneID))
            ])
        }
        for record in serverRecords {
            try keepServerRecord(record)
        }
        for id in serverDeletions {
            try keepServerDeletion(id)
        }
        if !serverRecords.isEmpty || !serverDeletions.isEmpty {
            try await replayRemoteChangesIfNeeded()
        } else {
            refreshEnginePendingChanges(adding: acknowledgedIDs)
        }
    }

    private func handleSentDatabaseChanges(
        _ event: CKSyncEngine.Event.SentDatabaseChanges,
        syncEngine: CKSyncEngine
    ) async throws {
        guard var state, !state.accountNeedsApproval else { return }
        let zoneID = CloudKitRecordCodec.zoneID
        let zoneRemoved = event.deletedZoneIDs.contains(zoneID) || event.failedZoneSaves.contains { failure in
            state.requiresApprovalForMissingZone(failure.error.code, zoneID: failure.zone.zoneID)
        } || event.failedZoneDeletes.contains { id, error in
            state.requiresApprovalForMissingZone(error.code, zoneID: id)
        }
        if zoneRemoved {
            try await pauseForRemovedZone(using: syncEngine)
            return
        }
        if event.savedZones.contains(where: { $0.zoneID == zoneID }) ||
            event.failedZoneSaves.contains(where: { $0.zone.zoneID == zoneID && $0.error.code == .serverRecordChanged }) {
            state.zoneCreated = true
        }
        try persist(state)
        self.state = state
        refreshEnginePendingChanges()
    }

    private func keepServerRecord(_ record: CKRecord) throws {
        guard var state, !state.accountNeedsApproval, try state.ingest(saved: [record], deleted: []) else { return }
        guard state.hasUnappliedRemoteChanges else {
            // Only an unread one: kept, without offering the refused save to the engine again.
            self.state = state
            try persist(state)
            return
        }
        try keepRemoteChanges(state)
    }

    private func keepServerDeletion(_ id: SyncRecordID) throws {
        guard var state, !state.accountNeedsApproval else { return }
        state.stageRemoteChanges(SyncChangeSet(changes: [.delete(id)]))
        let name = CloudKitRecordCodec.recordID(for: id).recordName
        state.recordSystemFields.removeValue(forKey: name)
        state.pendingRemoteAssets.removeValue(forKey: name)
        try keepRemoteChanges(state)
    }

    private func keepRemoteChanges(_ state: CloudSyncStateFile) throws {
        // Block sends immediately, even if persisting this batch fails. A later state
        // update can only advance the engine token along with the staged batch.
        self.state = state
        refreshEnginePendingChanges()
        try persist(state)
    }

    private func handleAccountChange(
        _ event: CKSyncEngine.Event.AccountChange,
        syncEngine: CKSyncEngine
    ) async throws {
        guard var state else { return }
        switch event.changeType {
        case .signIn(let currentUser):
            let currentName = currentUser.recordName
            if let previousName = state.accountRecordName, previousName != currentName {
                state.accountNeedsApproval = true
            }
            state.accountRecordName = currentName
        case .signOut:
            state.accountNeedsApproval = true
        case .switchAccounts(_, let currentUser):
            state.accountRecordName = currentUser.recordName
            state.accountNeedsApproval = true
        @unknown default:
            state.accountNeedsApproval = true
        }
        try persist(state)
        self.state = state
        if state.accountNeedsApproval {
            refreshEnginePendingChanges()
            Task { await syncEngine.cancelOperations() }
            await publishStatus(
                phase: .paused,
                message: "The iCloud account changed. Your data on this \(CloudSyncDevice.name) is unchanged."
            )
        }
    }

    private func refreshEnginePendingChanges(adding ids: Set<SyncRecordID>? = nil) {
        guard let state, let syncEngine else { return }
        let changes = state.changesToSend
        let desired = Set(changes.map(\.cloudKitPendingChange))
        let current = Set(syncEngine.state.pendingRecordZoneChanges)
        let obsolete = current.subtracting(desired)
        if !obsolete.isEmpty {
            syncEngine.state.remove(pendingRecordZoneChanges: Array(obsolete))
        }
        let new = changes.filter { change in
            (ids?.contains(change.recordID) ?? true) && !current.contains(change.cloudKitPendingChange)
        }
        if !new.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: new.map(\.cloudKitPendingChange))
        }
    }

    private var currentPhase: CloudSyncPhase {
        state?.phase ?? .preparing
    }

    private func publishCurrentStatus() async {
        await publishStatus(phase: currentPhase, message: state?.phaseMessage)
    }

    #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
    private func traceEvent(_ event: CKSyncEngine.Event, engine: CKSyncEngine) {
        let mine = self.syncEngine === engine ? "" : " (other engine)"
        let line = switch event {
        case .stateUpdate(let update):
            "stateUpdate: token \(Self.tokenData(update.stateSerialization) == Self.tokenData(state?.engineState) ? "same" : "changed") accepted=\(state?.acceptsToken(firstFetchFailed: firstFetchError != nil) == true)"
        case .accountChange: "accountChange"
        case .fetchedDatabaseChanges(let changes):
            "fetchedDatabaseChanges: modified=\(changes.modifications.map { CloudSyncTrace.zone($0.zoneID) }) deleted=\(changes.deletions.map { CloudSyncTrace.zone($0.zoneID) })"
        case .fetchedRecordZoneChanges(let changes):
            "fetchedRecordZoneChanges: saved=\(CloudSyncTrace.ids(changes.modifications.map { $0.record.recordID.recordName })) deleted=\(CloudSyncTrace.ids(changes.deletions.map { $0.recordID.recordName }))"
        case .sentDatabaseChanges(let sent):
            "sentDatabaseChanges: saved=\(sent.savedZones.map { CloudSyncTrace.zone($0.zoneID) }) failed=\(sent.failedZoneSaves.map { CloudSyncTrace.error($0.error) })"
        case .sentRecordZoneChanges(let sent):
            "sentRecordZoneChanges: saved=\(CloudSyncTrace.ids(sent.savedRecords.map { $0.recordID.recordName })) deleted=\(CloudSyncTrace.ids(sent.deletedRecordIDs.map(\.recordName))) failed=\(sent.failedRecordSaves.map { CloudSyncTrace.error($0.error) } + sent.failedRecordDeletes.values.map { CloudSyncTrace.error($0) })"
        case .willFetchChanges: "willFetchChanges"
        case .willFetchRecordZoneChanges(let fetch): "willFetchRecordZoneChanges: \(CloudSyncTrace.zone(fetch.zoneID))"
        case .didFetchRecordZoneChanges(let fetch):
            "didFetchRecordZoneChanges: \(CloudSyncTrace.zone(fetch.zoneID)) error=\(CloudSyncTrace.error(fetch.error))"
        case .didFetchChanges:
            "didFetchChanges: unfetched=\(engine.state.zoneIDsWithUnfetchedServerChanges.map(CloudSyncTrace.zone))"
        case .willSendChanges: "willSendChanges: pending=\(engine.state.pendingRecordZoneChanges.count)"
        case .didSendChanges: "didSendChanges"
        @unknown default: "unknown event"
        }
        trace(line + mine)
    }

    private static func tokenData(_ token: CKSyncEngine.State.Serialization?) -> Data? {
        token.flatMap { try? JSONEncoder().encode($0) }
    }
    #endif

    private func noteZoneFetch(error: CKError.Code?) throws {
        guard var state else { return }
        let before = state.zoneFetchError
        state.noteZoneFetch(error: error)
        guard state.zoneFetchError != before else { return }
        // Known at once, even if the file cannot be written now.
        self.state = state
        try persist(state)
    }

    private func accountIsAvailable() async throws -> Bool {
        let status = try await container.accountStatus()
        switch status {
        case .available:
            return true
        case .noAccount:
            await publishStatus(
                phase: .paused,
                message: CloudSyncDevice.signIn
            )
        case .restricted:
            await publishStatus(
                phase: .paused,
                message: "This \(CloudSyncDevice.name) does not allow access to the iCloud account."
            )
        case .couldNotDetermine:
            await publishStatus(
                phase: .paused,
                message: "Obolo cannot check the iCloud account now."
            )
        case .temporarilyUnavailable:
            await publishStatus(
                phase: .paused,
                message: "iCloud is temporarily unavailable. Obolo will keep your local data."
            )
        @unknown default:
            await publishStatus(
                phase: .paused,
                message: "Obolo cannot use the iCloud account with this system version."
            )
        }
        return false
    }

    /// A fetch or send finished. It counts as a success only if no refused remote batch
    /// is waiting (`CloudSyncStateFile.recordSuccessfulSync`).
    /// After a fetch or a send. A zone the engine itself still has to read is not up to date,
    /// whatever the reason this fetch passed it by or however well a send went: a send that
    /// ends after a fetch left the zone unread must not stamp success either.
    private func finishCycle(using syncEngine: CKSyncEngine) async throws {
        let unread = syncEngine.state.zoneIDsWithUnfetchedServerChanges.contains(CloudKitRecordCodec.zoneID)
        guard !unread else {
            await publishStatus(phase: Self.phase(currentPhase, zoneUnread: true), message: state?.phaseMessage)
            return
        }
        try markSyncSuccessful()
        await publishCurrentStatus()
    }

    /// What a cycle's end says: never up to date while the zone has changes to read.
    static func phase(_ phase: CloudSyncPhase, zoneUnread: Bool) -> CloudSyncPhase {
        zoneUnread && phase == .current ? .syncing : phase
    }

    private func markSyncSuccessful() throws {
        guard var state, state.recordSuccessfulSync(at: clock()) else { return }
        try persist(state)
        self.state = state
    }

    private func publishStatus(
        phase: CloudSyncPhase,
        message: String? = nil
    ) async {
        guard let reportStatus else { return }
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        trace("status: \(phase.rawValue) pending=\(state?.pendingChanges.count ?? 0)")
        #endif
        await reportStatus(CloudSyncSnapshot(
            phase: phase,
            pendingChangeCount: state?.pendingChanges.count ?? 0,
            conflicts: state?.initialMergeCompleted == true ? state?.conflicts ?? [] : [],
            lastSuccessfulSyncAt: state?.lastSuccessfulSyncAt,
            message: message,
            requiresAccountApproval: state?.accountNeedsApproval ?? false
        ))
    }

    private func persist(_ state: CloudSyncStateFile) throws {
        try stateStore.save(state)
    }

    /// Nothing synced yet: version 1, so that a first merge with data an Obolo 1.0 wrote
    /// reads its rates as it always has (`SyncMerge`).
    private func emptyDocument(using document: SyncedDocument) -> SyncedDocument {
        SyncedDocument(
            schemaVersion: 1,
            subscriptions: [],
            categories: [],
            preferences: document.preferences,
            manualRates: [:]
        )
    }

    private func iconFingerprints(in document: SyncedDocument) -> [String: String] {
        var result: [String: String] = [:]
        for subscription in document.subscriptions {
            guard let fingerprint = CloudKitRecordCodec.iconFingerprint(
                for: subscription,
                in: iconsDirectory
            ) else { continue }
            let id = SyncRecordID.subscription(subscription.id)
            result[CloudKitRecordCodec.recordID(for: id).recordName] = fingerprint
        }
        return result
    }

    @MainActor
    private func applyRemoteAssets(
        from state: CloudSyncStateFile,
        result: SyncMergeResult,
        changes: [SyncChange]? = nil
    ) throws {
        #if os(iOS)
        let logos = LogoStore(directory: iconsDirectory)
        #else
        let logos = LogoStore.shared
        #endif
        try Self.installRemoteAssets(from: state, result: result, changes: changes, in: logos)
    }

    @MainActor
    static func installRemoteAssets(
        from state: CloudSyncStateFile,
        result: SyncMergeResult,
        changes: [SyncChange]? = nil,
        in logos: LogoStore
    ) throws {
        let newConflicts = Set(result.conflicts.map(\.recordID))
        let priorConflicts = Set(state.conflicts.map(\.recordID))
        let merged = result.document.recordMap

        for change in changes ?? state.fetchedSubscriptionChanges {
            let id = change.recordID
            guard case .subscription(let subscriptionID) = id, !newConflicts.contains(id) else { continue }
            let filename = LogoStore.filename(for: subscriptionID)
            guard case .save(.subscription(let remote)) = change else {
                if merged[id] == nil { logos.delete(filename: filename) }
                continue
            }
            guard case .subscription(let local) = merged[id],
                  local.icon == remote.icon,
                  !priorConflicts.contains(id) || local == remote else { continue }
            guard remote.icon.imageFilename != nil else {
                logos.delete(filename: filename)
                continue
            }
            let name = CloudKitRecordCodec.recordID(for: id).recordName
            guard let data = state.pendingRemoteAssets[name] else { continue }
            // A filesystem failure leaves the durable batch available for replay.
            do {
                try logos.storeArrived(imageData: data, for: subscriptionID)
            } catch let error as LogoStore.StoreError {
                log.error("Cloud sync ignored an invalid icon asset: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

private extension SyncChange {
    var cloudKitPendingChange: CKSyncEngine.PendingRecordZoneChange {
        let id = CloudKitRecordCodec.recordID(for: recordID)
        switch self {
        case .save: return .saveRecord(id)
        case .delete: return .deleteRecord(id)
        }
    }
}
