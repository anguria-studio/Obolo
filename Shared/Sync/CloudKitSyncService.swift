import CloudKit
import Foundation
import OboloCore
import OSLog

enum CloudSyncDevice {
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
struct CloudSyncActiveFetch {
    static let interval: TimeInterval = 60
    private var request: UUID?
    private var lastSuccess: Date?

    mutating func begin(_ state: CloudSyncStateFile?, at now: Date) -> UUID? {
        guard request == nil, Self.isDue(state, last: lastSuccess, now: now) else { return nil }
        let next = UUID()
        request = next
        return next
    }

    mutating func finish(_ completed: UUID, successfulAt date: Date? = nil) {
        guard request == completed else { return }
        request = nil
        if let date { lastSuccess = date }
    }

    /// After the first merge, not while the account waits for approval, and at most once a
    /// minute.
    static func isDue(_ state: CloudSyncStateFile?, last: Date?, now: Date) -> Bool {
        guard let state, state.initialMergeCompleted, !state.accountNeedsApproval else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval || now < last
    }
}

private final class CloudSyncAccountObservation {
    private let center: NotificationCenter
    private let token: any NSObjectProtocol

    init(center: NotificationCenter, didChange: @escaping @Sendable () -> Void) {
        self.center = center
        token = center.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { _ in didChange() }
    }

    deinit { center.removeObserver(token) }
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

/// Syncs the private Obolo zone after the user enables iCloud sync.
actor CloudKitSyncService: CloudSyncService, CKSyncEngineDelegate {
    static let containerIdentifier = "iCloud.studio.anguria.obolo"
    private static let accountApprovalMessage = "Select a first-sync action before Obolo uses this iCloud account."

    private static let log = Logger(
        subsystem: "studio.anguria.obolo",
        category: "CloudSync"
    )

    private let suppliedContainer: CKContainer?
    private lazy var container = suppliedContainer ?? CKContainer(identifier: Self.containerIdentifier)
    private let stateStore: CloudSyncStateStore
    private let libraryStore: DocumentStore
    private let iconsDirectory: URL
    private let logos: any SyncedLogoStore
    private let automaticallySync: Bool
    private let startsEngine: Bool
    private let clock: @Sendable () -> Date
    private let accountStatus: (@Sendable () async throws -> CKAccountStatus)?
    private let notificationCenter: NotificationCenter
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
    private var isStopping = false
    private var activeFetch = CloudSyncActiveFetch()
    private var accountObservation: CloudSyncAccountObservation?
    private var checkingAccount = false
    private var accountChangedWhileChecking = false
    private var conflictChoiceTask: Task<Bool, Never>?
    /// Moves when a session starts, stops or changes account: an engine asked for by an
    /// earlier one is not made.
    private var sessionNumber = 0

    init(
        stateStore: CloudSyncStateStore,
        libraryStore: DocumentStore,
        iconsDirectory: URL,
        logos: any SyncedLogoStore,
        container: CKContainer? = nil,
        automaticallySync: Bool = true,
        startsEngine: Bool = true,
        clock: @escaping @Sendable () -> Date = { Date() },
        accountStatus: (@Sendable () async throws -> CKAccountStatus)? = nil,
        notificationCenter: NotificationCenter = .default
    ) {
        self.stateStore = stateStore
        self.libraryStore = libraryStore
        self.iconsDirectory = iconsDirectory
        self.logos = logos
        self.suppliedContainer = container
        self.automaticallySync = automaticallySync
        self.startsEngine = startsEngine
        self.clock = clock
        self.accountStatus = accountStatus
        self.notificationCenter = notificationCenter
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        CloudSyncTrace.shared.use(stateStore.url.deletingLastPathComponent().appending(
            path: CloudSyncTrace.fileName, directoryHint: .notDirectory
        ))
        #endif
    }

    private func trace(_ line: @autoclosure () -> String) {
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        CloudSyncTrace.shared.log(line())
        #endif
    }

    func start(
        localDocument: SyncedDocument,
        receiveRemoteChanges: @escaping CloudSyncRemoteChangeHandler,
        reportStatus: @escaping CloudSyncStatusHandler
    ) async {
        guard !isRunning, !isStopping, syncEngine == nil else { return }
        isRunning = true
        sessionNumber += 1
        let session = sessionNumber
        firstSyncBatchID = UUID()
        firstFetchError = nil
        self.receiveRemoteChanges = receiveRemoteChanges
        self.reportStatus = reportStatus
        latestLocalSnapshot = CloudSyncLocalSnapshot(document: localDocument)
        trace("session start")
        await reportStatus(CloudSyncSnapshot(phase: .preparing))
        guard isRunning, sessionNumber == session else { return }
        // Until an engine exists, the container notification is how this session learns
        // it can leave the signed-out state.
        accountObservation = CloudSyncAccountObservation(center: notificationCenter) { [weak self] in
            Task { await self?.startWhenAccountAvailable(in: session) }
        }
        await startWhenAccountAvailable(in: session)
    }

    private func startWhenAccountAvailable(in session: Int, afterChoice: Bool = false) async {
        guard isRunning, sessionNumber == session, accountObservation != nil,
              conflictChoiceTask == nil || afterChoice else { return }
        if checkingAccount {
            accountChangedWhileChecking = true
            return
        }
        checkingAccount = true
        defer { if sessionNumber == session { checkingAccount = false } }

        repeat {
            accountChangedWhileChecking = false
            do {
                let status = if let accountStatus {
                    try await accountStatus()
                } else {
                    try await container.accountStatus()
                }
                guard isRunning, sessionNumber == session else { return }
                if let message = Self.unavailableAccountMessage(status) {
                    await publishStatus(phase: .paused, message: message)
                } else {
                    try await prepareEngine(in: session)
                    if sessionNumber == session { accountObservation = nil }
                    return
                }
            } catch {
                guard isRunning, sessionNumber == session else { return }
                Self.log.error("Cloud sync cannot start: \(String(describing: error), privacy: .public)")
                await publishStatus(phase: .failed, message: Self.startFailureMessage(for: error))
            }
        } while isRunning && sessionNumber == session && accountChangedWhileChecking
    }

    private func prepareEngine(in session: Int) async throws {
        guard let localDocument = latestLocalSnapshot?.document else { return }
        let fresh = CloudSyncStateFile(baseDocument: emptyDocument(using: localDocument))
        switch try stateStore.loadForStart(orFresh: fresh, now: clock()) {
        case .loaded(let loaded):
            state = loaded
        case .fresh(let fresh):
            state = fresh
        case .replacedUnreadable(let paused, let movedTo):
            // The continue action (`approveCurrentAccount`) starts the first sync
            // after the app makes a backup. The saved state keeps sync paused on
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
        guard state?.accountNeedsApproval != true else {
            await publishStatus(phase: .paused, message: Self.accountApprovalMessage)
            return
        }
        // Recovery must commit before replay or catch-up can use the library.
        if state?.pendingChoice != nil {
            try await finishPendingChoice(in: session)
        } else {
            await cleanChoiceReceipt()
        }
        guard isRunning, sessionNumber == session else { return }
        state?.prepareLegacyCatchUp()
        // An update may read what the last version could not.
        if var current = state, current.readUnreadRecords() { state = current }
        // A first session refetches before offering even a previously staged review.
        if state?.initialMergeCompleted == true, try await replayRemoteChangesIfNeeded() {
            try await finishAppliedReplay()
        }
        guard isRunning, sessionNumber == session else { return }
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
        initializeEngine()
        refreshEnginePendingChanges()
        await publishStatus(phase: currentPhase == .failed ? .failed : .syncing, message: state?.phaseMessage)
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
        guard isRunning else { return }
        if accountObservation != nil {
            await startWhenAccountAvailable(in: sessionNumber)
            return
        }
        guard let syncEngine, let fetch = activeFetch.begin(state, at: clock()) else { return }
        defer { activeFetch.finish(fetch) }
        trace("active fetch: asked")
        do {
            try await syncEngine.fetchChanges()
            if isRunning, self.syncEngine === syncEngine, state?.accountNeedsApproval == false, state?.zoneFetchError == nil,
               !syncEngine.state.zoneIDsWithUnfetchedServerChanges.contains(CloudKitRecordCodec.zoneID) {
                activeFetch.finish(fetch, successfulAt: clock())
            }
            trace("active fetch: done")
        } catch {
            trace("active fetch: error=\(CloudSyncTrace.error(error))")
            Self.log.notice("Cloud sync did not fetch on becoming active: \(error.localizedDescription, privacy: .public)")
        }
    }

    func fetchForPush() async throws {
        guard isRunning, state?.accountNeedsApproval != true else { return }
        let session = sessionNumber
        if accountObservation != nil { await startWhenAccountAvailable(in: session) }
        guard isRunning, sessionNumber == session, state?.accountNeedsApproval == false else { return }
        if let firstFetchTask {
            // First sync owns its fetch and any review it produces.
            await firstFetchTask.value
        } else if let syncEngine, state?.initialMergeCompleted == true {
            try Task.checkCancellation()
            try await syncEngine.fetchChanges()
        }
    }

    func stop() async {
        guard !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        trace("session stop")
        isRunning = false
        sessionNumber += 1
        accountObservation = nil
        checkingAccount = false
        accountChangedWhileChecking = false
        activeFetch = CloudSyncActiveFetch()
        firstFetchTask?.cancel()
        firstFetchTask = nil
        remoteReplayTask?.cancel()
        conflictChoiceTask?.cancel()
        if let syncEngine { await syncEngine.cancelOperations() }
        _ = try? await remoteReplayTask?.value
        _ = await conflictChoiceTask?.value
        conflictChoiceTask = nil
        syncEngine = nil
        state = nil
        sentIconFingerprints.removeAll()
        receiveRemoteChanges = nil
        latestLocalSnapshot = nil
        await reportStatus?(.disabled)
        reportStatus = nil
    }

    func localDocumentDidSave(_ snapshot: CloudSyncLocalSnapshot) async {
        guard isRunning, let previous = latestLocalSnapshot,
              snapshot.remoteRevision >= previous.remoteRevision else { return }
        guard var state else {
            latestLocalSnapshot = snapshot
            return
        }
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
            if state.accountNeedsApproval {
                await publishStatus(phase: .paused, message: Self.accountApprovalMessage)
            } else {
                await publishCurrentStatus()
            }
        } catch {
            if state.hasUnappliedRemoteChanges || state.pendingChoice != nil { latestLocalSnapshot = snapshot }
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
        // A second choice must not recover this one before it has saved the library.
        guard isRunning,
              !checkingAccount,
              conflictChoiceTask == nil,
              state?.initialMergeCompleted == true,
              state?.accountNeedsApproval == false
        else { return false }
        let session = sessionNumber
        let task = Task { await resolveConflict(reviewed, choice: choice, keeping: keeping, in: session) }
        conflictChoiceTask = task
        let resolved = await task.value
        if sessionNumber == session { conflictChoiceTask = nil }
        return resolved
    }

    private func resolveConflict(
        _ reviewed: SyncConflict, choice: SyncConflictChoice, keeping: SyncRateChoice?, in session: Int
    ) async -> Bool {
        await waitForRemoteReplay()
        guard canFinishChoice(in: session) else { return false }
        let recordID = reviewed.recordID
        if state?.pendingChoice != nil {
            // An earlier choice reached the library and not this file. It finishes as it was
            // worked out then: the library has changed what working it out again gives.
            do {
                let finished = try await finishPendingChoice(in: session)
                guard canFinishChoice(in: session) else { return false }
                await resumeAfterChoice(in: session)
                if let finished, choice == .remote, finished.conflict == reviewed,
                   finished.quotedIn == keeping?.quotedIn {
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
        guard canFinishChoice(in: session),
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
            let request = CloudSyncConflictChoice(id: UUID(), recordID: recordID)
            let priorIconFingerprint: String?
            if case .subscription(let id) = recordID {
                let filename = type(of: logos).filename(for: id)
                priorIconFingerprint = CloudKitRecordCodec.iconFingerprint(filename: filename, in: iconsDirectory)
            } else {
                priorIconFingerprint = nil
            }
            // This file holds the choice before the library does, so a failure between the
            // two saves loses none of it: a retry or the next start finishes it.
            let pending = CloudSyncStateFile.PendingChoice(
                conflict: conflict,
                changes: changes,
                // iCloud still has the rate without its currency: it goes back with the one
                // picked.
                cloudChanges: conflict.needsQuoteCurrency ? changes : [],
                quotedIn: conflict.needsQuoteCurrency ? keeping?.quotedIn : nil,
                id: request.id,
                remoteAsset: state.pendingRemoteAssets[CloudKitRecordCodec.recordID(for: recordID).recordName],
                priorIconFingerprint: priorIconFingerprint
            )
            state.pendingChoice = pending
            do {
                try persist(state)
                self.state = state
                refreshEnginePendingChanges()
            } catch {
                await publishStatus(
                    phase: .failed,
                    message: "Obolo cannot save the conflict choice. \(error.localizedDescription)"
                )
                return false
            }
            let selectedRemote = local.applying(SyncChangeSet(changes: changes))
            let merge = await receiveRemoteChanges(local, selectedRemote, nil, request)
            guard canFinishChoice(in: session) else { return false }
            if let merge { latestLocalSnapshot = latestLocalSnapshot?.afterApplying(merge) }
            do {
                // A failed library save releases the intent unless an earlier write already kept its receipt.
                let finished = try await finishPendingChoice(in: session)
                guard canFinishChoice(in: session) else { return false }
                await resumeAfterChoice(in: session)
                if finished == nil, canFinishChoice(in: session) {
                    await publishStatus(phase: .failed, message: "Obolo cannot apply the iCloud version.")
                }
                return finished != nil
            } catch {
                await publishStatus(
                    phase: .failed,
                    message: "Obolo cannot save the conflict choice. \(error.localizedDescription)"
                )
                return false
            }
        }
    }

    private func canFinishChoice(in session: Int) -> Bool {
        isRunning && sessionNumber == session && state?.accountNeedsApproval == false
    }

    /// Commits the effects from the library's receipt and the writes stored with the choice.
    @discardableResult
    private func finishPendingChoice(in session: Int) async throws -> CloudSyncStateFile.PendingChoice? {
        guard canFinishChoice(in: session), let pending = state?.pendingChoice,
              let beforeRead = latestLocalSnapshot else { return nil }
        let saved = if let id = pending.id { try await libraryStore.loadCloudConflictChoice(id) }
            else { nil as (document: StoreDocument, receipt: CloudConflictChoiceReceipt)? }
        guard canFinishChoice(in: session), var current = state, current.pendingChoice == pending else { return nil }
        if let saved, latestLocalSnapshot == beforeRead {
            latestLocalSnapshot = CloudSyncLocalSnapshot(
                document: SyncedDocument(document: saved.document), remoteRevision: beforeRead.remoteRevision
            )
        }
        let receipt = saved?.receipt
        let logo: ChoiceLogoResult
        if let library = latestLocalSnapshot?.document, pending.isApplied(in: library, receipt: receipt) {
            if pending.id != nil {
                let name = CloudKitRecordCodec.recordID(for: pending.conflict.recordID).recordName
                current.pendingRemoteAssets[name] = pending.remoteAsset
            }
            logo = try await applyChoiceLogo(
                pending,
                from: current,
                result: SyncMergeResult(
                    document: library, conflicts: receipt?.conflicts ?? [],
                    changesForLocalStore: SyncChangeSet(changes: []),
                    changesForRemoteStore: SyncChangeSet(changes: [])
                )
            )
        } else {
            logo = .unchanged
        }
        guard canFinishChoice(in: session), var latest = state, latest.pendingChoice == pending,
              let library = latestLocalSnapshot?.document else { return nil }
        let finished = latest.finishPendingChoice(in: library, receipt: receipt)
        let fingerprints = iconFingerprints(in: library)
        let name = CloudKitRecordCodec.recordID(for: pending.conflict.recordID).recordName
        switch logo {
        case .unchanged: break
        case .installed(let fingerprint): latest.localIconFingerprints[name] = fingerprint
        case .keptNewerFile:
            // A save during the choice may already have recorded this fingerprint
            // without queuing it because the conflict was still open.
            latest.localIconFingerprints[name] = pending.priorIconFingerprint
        }
        latest.enqueueUnqueuedLocalChanges(in: library, iconFingerprints: fingerprints)
        try persist(latest)
        state = latest
        refreshEnginePendingChanges()
        if let id = finished?.id { await cleanChoiceReceipt(id) }
        return finished
    }

    private func cleanChoiceReceipt(_ id: UUID? = nil) async {
        do {
            try await libraryStore.removeCloudConflictChoice(id)
        } catch {
            Self.log.error("Cloud sync cannot remove a completed conflict choice receipt: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func resumeAfterChoice(in session: Int) async {
        if syncEngine == nil, accountObservation != nil {
            await startWhenAccountAvailable(in: session, afterChoice: true)
            return
        }
        do {
            if try await replayRemoteChangesIfNeeded(), canFinishChoice(in: session) {
                try await finishAppliedReplay()
            }
            if canFinishChoice(in: session) { await publishCurrentStatus() }
        } catch {
            if canFinishChoice(in: session) {
                await publishStatus(phase: .failed, message: "Obolo cannot finish iCloud sync. \(error.localizedDescription)")
            }
        }
    }

    func approveCurrentAccount(localDocument: SyncedDocument) async {
        guard isRunning else { return }
        isRunning = false
        sessionNumber += 1
        let abandonedChoice = state?.pendingChoice?.id
        activeFetch = CloudSyncActiveFetch()
        firstFetchTask?.cancel()
        firstFetchTask = nil
        remoteReplayTask?.cancel()
        conflictChoiceTask?.cancel()
        if let syncEngine { await syncEngine.cancelOperations() }
        _ = try? await remoteReplayTask?.value
        _ = await conflictChoiceTask?.value
        conflictChoiceTask = nil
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
            if let abandonedChoice { await cleanChoiceReceipt(abandonedChoice) }
        } catch {
            isRunning = true
            await publishStatus(
                phase: .failed,
                message: "Obolo cannot prepare sync for this iCloud account. \(error.localizedDescription)"
            )
        }
    }

    /// Offers the kept remote batch to the app again, on the path that a start and a
    /// fetch use (`replayRemoteChangesIfNeeded`). The app calls this after a local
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
        // An app-initiated replay may already be waiting for the store. Let it
        // commit before handling the next change to either of its snapshots.
        switch event {
        case .fetchedRecordZoneChanges, .fetchedDatabaseChanges, .sentRecordZoneChanges,
             .sentDatabaseChanges, .didFetchRecordZoneChanges, .accountChange:
            await waitForRemoteReplay()
        default:
            break
        }
        guard isRunning, self.syncEngine === syncEngine else {
            trace("  ignored: \(isRunning ? "another engine's" : "stopped")")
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
            trace("  handler error=\(CloudSyncTrace.error(error))")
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
        trace("fetch options: reason=\(context.reason == .manual ? "manual" : "scheduled") asked=\(CloudSyncTrace.scope(context.options.scope)) given=\(CloudSyncTrace.scope(scope.scope)) engine=\(self.syncEngine === syncEngine ? "current" : "other")")
        #if OBOLO_SYNC_VALIDATION || OBOLO_PHONE_DEV
        options.prioritizedZoneIDs = options.prioritizedZoneIDs.filter { scope.scope.contains($0) }
        #endif
        return options
    }

    private func initializeEngine() {
        guard startsEngine, let state else { return }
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
        trace("engine made: automatic=\(configuration.automaticallySync) token=\(state.engineState == nil ? "none" : "kept") zoneCreated=\(state.zoneCreated)")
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
        trace("staged: \(CloudSyncTrace.ids((state.pendingRemoteRecordIDs ?? []).map(\.sortKey).sorted())) unread=\(state.unreadRecords?.count ?? 0)")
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
            state.zoneSendError = nil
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
            guard isRunning, syncEngine === engine, state?.accountNeedsApproval == false else { return }
            if let firstFetchError { throw firstFetchError }
            let skipped = state?.needsLegacyCatchUp == true ? try await fetchSkippedRecords(using: engine) : []
            guard isRunning, syncEngine === engine, var fetched = state,
                  !fetched.accountNeedsApproval else { return }
            if !skipped.isEmpty { _ = try fetched.ingest(saved: skipped, deleted: []) }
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

    /// Keep the engine's incremental token. Scan only system fields, then
    /// retrieve missing revisions in full so a skipped plan keeps its logo.
    private func fetchSkippedRecords(using engine: CKSyncEngine) async throws -> [CKRecord] {
        let database = container.privateCloudDatabase
        var token: CKServerChangeToken?
        var missing = Set<CKRecord.ID>()
        repeat {
            try Task.checkCancellation()
            let page = try await database.recordZoneChanges(
                inZoneWith: CloudKitRecordCodec.zoneID, since: token, desiredKeys: []
            )
            guard isRunning, syncEngine === engine, let state, !state.accountNeedsApproval else {
                throw CancellationError()
            }
            for (id, result) in page.modificationResultsByID {
                if try state.needsLegacyRecord(result.get().record) { missing.insert(id) }
            }
            for deletion in page.deletions { missing.remove(deletion.recordID) }
            token = page.moreComing ? page.changeToken : nil
        } while token != nil

        var recovered: [CKRecord] = []
        while !missing.isEmpty {
            try Task.checkCancellation()
            guard isRunning, syncEngine === engine, state?.accountNeedsApproval == false else {
                throw CancellationError()
            }
            let ids = Array(missing.prefix(100))
            let results = try await database.records(for: ids)
            for result in results.values {
                do {
                    recovered.append(try result.get())
                } catch let error as CKError where error.code == .unknownItem {
                    // Deleted since the scan. The engine receives the deletion.
                    continue
                }
            }
            missing.subtract(ids)
        }
        return recovered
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
        mergedState.completeInitialMerge()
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

    /// Offers the kept remote batch to the app. Returns true when it applied and the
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
        let firstSync = state.initialMergeCompleted || state.legacyCatchUp == .returning ? nil : FirstSyncBatch(
            id: firstSyncBatchID,
            logoIDs: Set(state.pendingRemoteAssets.keys.compactMap { name in
                CloudKitRecordCodec.syncRecordID(for: CKRecord.ID(recordName: name, zoneID: CloudKitRecordCodec.zoneID))
            }),
            approvedReviewID: reviewID
        )
        let task = Task {
            defer { remoteReplayTask = nil }
            guard let merge = await receiveRemoteChanges(base, remote, firstSync, nil) else {
                trace("merge: refused, \(state.pendingRemoteRecordIDs?.count ?? 0) records wait")
                return false
            }
            trace("merge: applied, local=\(merge.result.changesForLocalStore.changes.count) remote=\(merge.result.changesForRemoteStore.changes.count) conflicts=\(merge.result.conflicts.count)")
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

        for record in event.savedRecords where record.recordID.zoneID == CloudKitRecordCodec.zoneID {
            guard let decoded = try? CloudKitRecordCodec.decode(record) else {
                state.noteRecordSend(record.recordID, error: CKError(.internalError))
                continue
            }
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
            let recordID = failure.record.recordID
            sentIconFingerprints.removeValue(forKey: recordID.recordName)
            state.noteRecordSend(recordID, error: failure.error)
            switch failure.error.code {
            case .serverRecordChanged:
                if let serverRecord = failure.error.serverRecord {
                    state.noteRecordSend(recordID, error: nil)
                    serverRecords.append(serverRecord)
                }
            case .zoneNotFound:
                retryZone = true
                state.recordSystemFields.removeValue(forKey: recordID.recordName)
            case .unknownItem:
                if let id = CloudKitRecordCodec.syncRecordID(for: recordID) {
                    state.noteRecordSend(recordID, error: nil)
                    serverDeletions.append(id)
                }
            default:
                break
            }
        }
        for (recordID, error) in event.failedRecordDeletes where recordID.zoneID == CloudKitRecordCodec.zoneID {
            state.noteRecordSend(recordID, error: error)
            switch error.code {
            case .serverRecordChanged:
                if let serverRecord = error.serverRecord {
                    state.noteRecordSend(recordID, error: nil)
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
        self.state = state
        try persist(state)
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
        let failedSave = event.failedZoneSaves.first { $0.zone.zoneID == zoneID }
        if event.savedZones.contains(where: { $0.zoneID == zoneID }) || failedSave?.error.code == .serverRecordChanged {
            state.zoneCreated = true
            state.zoneSendError = nil
        } else if let error = failedSave?.error ?? event.failedZoneDeletes[zoneID] {
            state.zoneSendError = CloudSyncStateFile.SendFailure(error)
        }
        self.state = state
        try persist(state)
        refreshEnginePendingChanges()
    }

    private func keepServerRecord(_ record: CKRecord) throws {
        guard var state, !state.accountNeedsApproval, try state.ingest(saved: [record], deleted: []) else { return }
        try keepRemoteChanges(state)
    }

    private func keepServerDeletion(_ id: SyncRecordID) throws {
        guard var state, !state.accountNeedsApproval else { return }
        state.stageRemoteChanges(SyncChangeSet(changes: [.delete(id)]))
        let name = CloudKitRecordCodec.recordID(for: id).recordName
        state.unreadRecords?.removeValue(forKey: name)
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

    private static func unavailableAccountMessage(_ status: CKAccountStatus) -> String? {
        switch status {
        case .available:
            nil
        case .noAccount:
            CloudSyncDevice.signIn
        case .restricted:
            "This \(CloudSyncDevice.name) does not allow access to the iCloud account."
        case .couldNotDetermine:
            "Obolo cannot check the iCloud account now."
        case .temporarilyUnavailable:
            "iCloud is temporarily unavailable. Obolo will keep your local data."
        @unknown default:
            "Obolo cannot use the iCloud account with this system version."
        }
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
        trace("status: \(phase.rawValue) pending=\(state?.pendingChanges.count ?? 0)")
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

    private enum ChoiceLogoResult: Sendable {
        case unchanged
        case installed(fingerprint: String?)
        case keptNewerFile
    }

    @MainActor
    private func applyChoiceLogo(
        _ pending: CloudSyncStateFile.PendingChoice, from state: CloudSyncStateFile, result: SyncMergeResult
    ) throws -> ChoiceLogoResult {
        let recordID = pending.conflict.recordID
        guard case .subscription(let id) = recordID else { return .unchanged }
        let filename = type(of: logos).filename(for: id)
        if let prior = pending.priorIconFingerprint {
            let current = CloudKitRecordCodec.iconFingerprint(filename: filename, in: iconsDirectory)
            if current != prior {
                if current != "missing", let data = pending.remoteAsset,
                   (try? logos.containsArrivedImage(data, for: id)) == true {
                    return .installed(fingerprint: current)
                }
                return .keptNewerFile
            }
        }
        let installed = try Self.installRemoteAssets(from: state, result: result, changes: pending.changes, in: logos)
        guard installed.contains(recordID) else { return .unchanged }
        guard case .subscription(let subscription)? = result.document.recordMap[recordID] else {
            return .installed(fingerprint: nil)
        }
        return .installed(fingerprint: CloudKitRecordCodec.iconFingerprint(for: subscription, in: iconsDirectory))
    }

    @MainActor
    @discardableResult
    private func applyRemoteAssets(
        from state: CloudSyncStateFile,
        result: SyncMergeResult,
        changes: [SyncChange]? = nil
    ) throws -> Set<SyncRecordID> {
        try Self.installRemoteAssets(from: state, result: result, changes: changes, in: logos)
    }

    @MainActor
    @discardableResult
    static func installRemoteAssets<Logos: SyncedLogoStore>(
        from state: CloudSyncStateFile,
        result: SyncMergeResult,
        changes: [SyncChange]? = nil,
        in logos: Logos
    ) throws -> Set<SyncRecordID> {
        let newConflicts = Set(result.conflicts.map(\.recordID))
        let priorConflicts = Set(state.conflicts.map(\.recordID))
        let merged = result.document.recordMap
        var installed: Set<SyncRecordID> = []

        for change in changes ?? state.fetchedSubscriptionChanges {
            let id = change.recordID
            guard case .subscription(let subscriptionID) = id, !newConflicts.contains(id) else { continue }
            let filename = Logos.filename(for: subscriptionID)
            guard case .save(.subscription(let remote)) = change else {
                if merged[id] == nil {
                    logos.delete(filename: filename)
                    installed.insert(id)
                }
                continue
            }
            guard case .subscription(let local) = merged[id],
                  local.icon == remote.icon,
                  !priorConflicts.contains(id) || local == remote else { continue }
            guard remote.icon.imageFilename != nil else {
                logos.delete(filename: filename)
                installed.insert(id)
                continue
            }
            let name = CloudKitRecordCodec.recordID(for: id).recordName
            guard let data = state.pendingRemoteAssets[name] else { continue }
            // A filesystem failure leaves the durable batch available for replay.
            do {
                try logos.storeArrived(imageData: data, for: subscriptionID)
                installed.insert(id)
            } catch let error as Logos.StoreError {
                log.error("Cloud sync ignored an invalid icon asset: \(error.localizedDescription, privacy: .public)")
            }
        }
        return installed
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
