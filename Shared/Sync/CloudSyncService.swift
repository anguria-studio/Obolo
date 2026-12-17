import Foundation
import OboloCore

/// A saved projection carries the last remote merge it includes. Earlier save
/// notifications may still be queued when a merge writes a newer projection.
struct CloudSyncLocalSnapshot: Equatable, Sendable {
    let document: SyncedDocument
    var remoteRevision = 0

    func afterApplying(_ merge: CloudSyncAppliedMerge) -> Self {
        guard remoteRevision < merge.remoteRevision else { return self }
        return Self(document: merge.result.document, remoteRevision: merge.remoteRevision)
    }
}

struct CloudSyncAppliedMerge: Sendable {
    let result: SyncMergeResult
    let remoteRevision: Int
}

/// Applies a remote state against the newest local state.
///
/// The service supplies the common base and the remote state. the app supplies the
/// current local state, saves the merge result, and returns the result to the service.
/// A conflict choice asks the same library write to keep a receipt of that merge.
typealias CloudSyncRemoteChangeHandler = @Sendable (
    _ baseDocument: SyncedDocument,
    _ remoteDocument: SyncedDocument,
    _ firstSync: FirstSyncBatch?,
    _ conflictChoice: CloudSyncConflictChoice?
) async -> CloudSyncAppliedMerge?

struct CloudSyncConflictChoice: Sendable {
    let id: UUID
    let recordID: SyncRecordID

    func receipt(for merge: SyncMergeResult) -> CloudConflictChoiceReceipt {
        CloudConflictChoiceReceipt(id: id, recordID: recordID, merge: merge)
    }
}

enum CloudSyncPhase: String, Sendable {
    case disabled
    case preparing
    case syncing
    case current
    case paused
    case failed
}

struct CloudSyncSnapshot: Sendable, Equatable {
    var phase: CloudSyncPhase
    var pendingChangeCount: Int = 0
    var conflicts: [SyncConflict] = []
    var lastSuccessfulSyncAt: Date?
    var message: String?
    var requiresAccountApproval = false

    static let disabled = CloudSyncSnapshot(phase: .disabled)
}

typealias CloudSyncStatusHandler = @Sendable (CloudSyncSnapshot) async -> Void

/// The opt-in is durable before the first fetch. Only check the row once sync works.
enum CloudSetupStep {
    case off, syncing, on, retry, review

    init(isOn: Bool, status: CloudSyncSnapshot, hasReview: Bool, remoteError: String?) {
        if !isOn {
            self = switch status.phase {
            case .preparing: .syncing
            case .failed: .retry
            default: .off
            }
        } else if hasReview || status.requiresAccountApproval || !status.conflicts.isEmpty {
            self = .review
        } else if status.phase == .failed || status.phase == .paused || remoteError != nil {
            self = .retry
        } else if status.phase == .current || (status.phase == .syncing && status.lastSuccessfulSyncAt != nil) {
            self = .on
        } else {
            self = .syncing
        }
    }

    var detail: String {
        switch self {
        case .off, .on: "Back up and sync across devices."
        case .syncing: "Looking for your subscriptions…"
        case .retry: "Couldn’t sync with iCloud"
        case .review: "Review iCloud sync in Settings"
        }
    }

    var button: String {
        switch self {
        case .off: "Turn on"
        case .syncing: "Syncing"
        case .on: "On"
        case .retry: "Retry"
        case .review: "Review"
        }
    }
}

/// Runs remote batches in the order in which the service delivers them.
actor CloudSyncRemoteQueue {
    private var tail: Task<Void, Never>?
    private var operationNumber = 0

    func perform(
        _ operation: @escaping @Sendable () async -> CloudSyncAppliedMerge?
    ) async -> CloudSyncAppliedMerge? {
        operationNumber += 1
        let currentOperation = operationNumber
        let previous = tail
        let resultTask = Task {
            await previous?.value
            return await operation()
        }
        tail = Task { _ = await resultTask.value }
        let result = await resultTask.value
        if currentOperation == operationNumber { tail = nil }
        return result
    }
}

/// The platform's logo store installs accepted CloudKit assets and refreshes its image cache.
@MainActor
protocol SyncedLogoStore: Sendable {
    associatedtype StoreError: LocalizedError
    nonisolated static func filename(for subscriptionID: UUID) -> String
    @discardableResult
    func storeArrived(imageData: Data, for subscriptionID: UUID) throws -> Bool
    func containsArrivedImage(_ imageData: Data, for subscriptionID: UUID) throws -> Bool
    func delete(filename: String)
}

/// The boundary between the local document and a future CloudKit adapter.
protocol CloudSyncService: Sendable {
    /// Prepares sync with the local document that is already safe on disk.
    ///
    /// This method must return after it prepares local work. It must not wait for a
    /// network connection.
    func start(
        localDocument: SyncedDocument,
        receiveRemoteChanges: @escaping CloudSyncRemoteChangeHandler,
        reportStatus: @escaping CloudSyncStatusHandler
    ) async

    /// Adds one saved local document to the sync work queue.
    ///
    /// This method must make the work durable and return. It must not wait for a
    /// network upload.
    func localDocumentDidSave(_ snapshot: CloudSyncLocalSnapshot) async

    /// Applies one version of a conflict that the user reviewed, and says whether it did.
    ///
    /// `reviewed` is the conflict as the user saw it: once a newer edit has replaced it,
    /// the choice was about something else, and nothing happens. `keeping` is what the
    /// user saw keeping iCloud's rate would do, when it came without its currency
    /// (`SyncConflict.needsQuoteCurrency`): without it, or once the rates here have
    /// changed what it does, nothing happens either, and the user is asked again.
    @discardableResult
    func resolveConflict(
        _ reviewed: SyncConflict,
        choice: SyncConflictChoice,
        keeping: SyncRateChoice?
    ) async -> Bool

    /// Starts a new sync session after the iCloud account or private zone changed.
    /// The caller must make a local backup before it calls this method.
    func approveCurrentAccount(localDocument: SyncedDocument) async

    /// Gives a kept remote batch to the remote-changes handler again.
    ///
    /// The service keeps a batch that the handler refused. This method offers it once
    /// more, on the same path as a start or a new fetch. It does nothing when no batch
    /// waits, or while sync is stopped or waiting for account approval. An explicit
    /// first-sync approval fetches the latest remote changes before applying the review.
    func replayRemoteChanges(approving reviewID: UUID?) async

    /// The app came forward, or the device woke: looks once for changes that no notification
    /// brought. It may be asked at any time, and decides itself whether one is due.
    func fetchLatest() async

    /// A push is evidence of new work even if a foreground refresh just finished.
    func fetchForPush() async throws

    /// Stops network work without deleting local data or the durable sync state.
    func stop() async
}

extension CloudSyncService {
    func fetchLatest() async {}
    func fetchForPush() async throws { await fetchLatest() }

    @discardableResult
    func resolveConflict(_ reviewed: SyncConflict, choice: SyncConflictChoice) async -> Bool {
        await resolveConflict(reviewed, choice: choice, keeping: nil)
    }
}

/// Keeps sync disabled without adding optional checks to the app.
struct DisabledCloudSyncService: CloudSyncService {
    func start(
        localDocument: SyncedDocument,
        receiveRemoteChanges: @escaping CloudSyncRemoteChangeHandler,
        reportStatus: @escaping CloudSyncStatusHandler
    ) async {
        await reportStatus(.disabled)
    }

    func localDocumentDidSave(_ snapshot: CloudSyncLocalSnapshot) async {}

    func resolveConflict(
        _ reviewed: SyncConflict,
        choice: SyncConflictChoice,
        keeping: SyncRateChoice?
    ) async -> Bool { false }

    func approveCurrentAccount(localDocument: SyncedDocument) async {}

    func replayRemoteChanges(approving reviewID: UUID?) async {}

    func stop() async {}
}
