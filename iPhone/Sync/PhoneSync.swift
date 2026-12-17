import Foundation
import Observation
import OboloCore

/// iCloud sync on this phone: whether it is on, what it says, and the session behind it.
///
/// Every write of the library comes here in the order it reached the disk; what comes from
/// iCloud goes into the library by the library's own write path. While it is off, nothing is
/// asked of iCloud, not even for its account.
@MainActor
@Observable
final class PhoneSync {
    private(set) var isOn = false
    private(set) var status: CloudSyncSnapshot = .disabled
    private(set) var review: FirstSyncReview?
    /// What a first sync does with the same names on both sides, as picked so far.
    var choice = FirstSyncChoice()
    /// What went wrong here, rather than in the service.
    private(set) var localError: String?
    /// A batch from iCloud that did not go into the library.
    private(set) var remoteError: String?
    /// An action is under way.
    private(set) var isActing = false

    /// The environment and zone, in a build that may sync; the pages are hidden in another.
    let environment: CloudEnvironment?

    @ObservationIgnored weak var library: PhoneLibrary?
    @ObservationIgnored private let deviceStore: DeviceStateStore
    @ObservationIgnored private let makeService: @MainActor () -> any CloudSyncService
    /// Asks for silent pushes, once sync is on.
    @ObservationIgnored private let onStart: @MainActor () -> Void
    @ObservationIgnored private var service: (any CloudSyncService)?
    /// `nil` while what this phone has on file can't be read.
    @ObservationIgnored private var deviceState: DeviceState?
    @ObservationIgnored private var session: UUID?
    @ObservationIgnored private var remoteRevision = 0
    @ObservationIgnored private var replaysAfterSave = false
    /// What the review's two sides come from.
    @ObservationIgnored private var reviewBase: SyncedDocument?
    /// Continue, for one review and as it was picked then.
    @ObservationIgnored private var approved: (review: FirstSyncReview.ID, replacing: Set<Subscription.ID>?)?
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private let actions = SerialQueue()
    @ObservationIgnored private let calls = SerialQueue()

    init(
        environment: CloudEnvironment?, deviceStore: DeviceStateStore,
        makeService: @escaping @MainActor () -> any CloudSyncService, onStart: @escaping @MainActor () -> Void = {}
    ) {
        self.environment = environment
        self.deviceStore = deviceStore
        self.makeService = makeService
        self.onStart = onStart
    }

    /// The last of the safety backups.
    var backup: BackupEntry? { library?.iCloudBackups.first }

    var setupStep: CloudSetupStep {
        CloudSetupStep(isOn: isOn, status: status, hasReview: review != nil, remoteError: remoteError)
    }

    // MARK: The library

    /// It was read: sync goes on where it was on.
    func libraryDidLoad() async {
        await actions.enqueue { [self] in
            if !hasLoaded {
                hasLoaded = true
                do {
                    let state = try await deviceStore.load()
                    deviceState = state
                    isOn = state.cloudSyncEnabled
                } catch {
                    localError = "Obolo cannot read the settings for this iPhone. \(error.localizedDescription)"
                }
            }
            guard isOn, session == nil else { return }
            await begin()
        }.value
    }

    /// `document` is on disk.
    func didSave(_ document: StoreDocument) {
        guard isOn else { return }
        guard let session else {
            // Nothing to go on from before: the library has only now been read.
            Task { await libraryDidLoad() }
            return
        }
        let snapshot = CloudSyncLocalSnapshot(document: SyncedDocument(document: document), remoteRevision: remoteRevision)
        send(in: session) { await $0.localDocumentDidSave(snapshot) }
        if replaysAfterSave, status.phase != .paused, status.phase != .disabled, !status.requiresAccountApproval {
            replaysAfterSave = false
            send(in: session) { await $0.replayRemoteChanges(approving: nil) }
        }
    }

    /// The app came forward. Not in the calls' queue: an edit made meanwhile doesn't wait for
    /// the network.
    func appBecameActive() {
        guard isOn, session != nil, !isStarting, !status.requiresAccountApproval, let service else { return }
        Task { await service.fetchLatest() }
    }

    enum PushResult: Sendable { case newData, noData, failed }

    /// Leave time to return to iOS even when a CloudKit operation ignores cancellation.
    func receivePush(reminders: PhoneReminders, limit: Duration = .seconds(25)) async -> PushResult {
        let (results, continuation) = AsyncStream<PushResult>.makeStream()
        let work = Task {
            let result = await fetchForPush()
            await reminders.run?.value
            continuation.yield(result)
            continuation.finish()
        }
        let timeout = Task {
            try await Task.sleep(for: limit)
            continuation.finish()
        }
        defer {
            work.cancel()
            timeout.cancel()
        }
        var iterator = results.makeAsyncIterator()
        return await iterator.next() ?? .failed
    }

    private func fetchForPush() async -> PushResult {
        guard environment != nil, let library else { return .noData }
        do {
            if !library.isLoaded {
                // A stale notification must not start a disabled library on a cold launch.
                guard try await deviceStore.load().cloudSyncEnabled else { return .noData }
                await library.load(inBackground: true)
            }
            guard library.isLoaded, library.loadError == nil else { return .failed }
            let before = library.document
            // Serialize with an in-flight foreground load or opt-in.
            await libraryDidLoad()
            guard isOn, let session, let service else { return localError == nil ? .noData : .failed }
            // Wait for start, but keep the network fetch out of the local save queue.
            await settle()
            guard self.session == session, !status.requiresAccountApproval, review == nil else { return .noData }
            try Task.checkCancellation()
            try await service.fetchForPush()
            guard self.session == session else { return .noData }
            if library.document != before { return .newData }
            return status.phase == .failed || remoteError != nil ? .failed : .noData
        } catch {
            return .failed
        }
    }

    /// Waits for the calls made so far.
    func settle() async { await calls.enqueue {}.value }

    // MARK: Actions

    /// A backup first, then it is on.
    func turnOn() async {
        await act { [self] in
            guard !isOn, environment != nil, let library else { return }
            guard var state = deviceState else {
                fail("Obolo cannot turn on iCloud sync because it cannot read the settings for this iPhone.")
                return
            }
            do {
                try await library.writeForSync(backingUp: true)
                state.cloudSyncEnabled = true
                try await deviceStore.save(state)
                deviceState = state
                isOn = true
                localError = nil
            } catch {
                fail("Obolo did not turn on iCloud sync. \(error.localizedDescription)")
                return
            }
            startSession()
        }
    }

    /// What is here and what is in iCloud both stay.
    func turnOff() async { await turnOff(ifReviewing: nil) }

    /// The review's Cancel.
    func cancel(_ review: FirstSyncReview) async { await turnOff(ifReviewing: review.id) }

    private func turnOff(ifReviewing id: UUID?) async {
        // At once: nothing that comes from here on is of any session.
        guard isOn, id == nil || review?.id == id else { return }
        endSession()
        await act { [self] in
            guard isOn else { return }
            endSession()
            if var state = deviceState {
                state.cloudSyncEnabled = false
                do {
                    try await deviceStore.save(state)
                    deviceState = state
                    localError = nil
                } catch {
                    // Off now, though it would be on at the next launch.
                    localError = "Obolo cannot save the settings for this iPhone. \(error.localizedDescription)"
                }
            }
            isOn = false
            status = .disabled
            await stop()
        }
    }

    /// A start under way ends first: it would go on after it. Anything else is cut short. A
    /// later start comes after it either way.
    private func stop() async {
        guard let service else { return }
        if !isStarting { await service.stop() }
        calls.enqueue { await service.stop() }
    }

    func retry() async {
        await act { [self] in
            guard isOn else { return }
            endSession()
            await stop()
            await begin()
        }
    }

    /// Goes on with another account, or another zone, after another backup.
    func approveAccount() async {
        await act { [self] in
            guard let session, status.requiresAccountApproval, let library else { return }
            do {
                try await library.writeForSync(backingUp: true)
            } catch {
                localError = "Obolo did not continue iCloud sync. \(error.localizedDescription)"
                return
            }
            guard self.session == session else { return }
            localError = nil
            review = nil
            status = CloudSyncSnapshot(phase: .preparing)
            let local = SyncedDocument(document: library.document)
            send(in: session) { await $0.approveCurrentAccount(localDocument: local) }
        }
    }

    /// The service fetches again, and asks again where anything has changed.
    func confirm(_ review: FirstSyncReview) async {
        guard let session, self.review?.id == review.id else { return }
        isActing = true
        defer { isActing = false }
        approved = (review.id, choice.replacing(in: FirstSyncMatch.pairs(local: review.local, remote: review.remote)))
        await send(in: session) { await $0.replayRemoteChanges(approving: review.id) }.value
    }

    /// What a review comes to with what is picked.
    func preview(_ review: FirstSyncReview) -> SyncMergeResult {
        guard let library, let base = reviewBase,
              let replacing = choice.replacing(in: FirstSyncMatch.pairs(local: review.local, remote: review.remote)),
              let result = try? SyncMerge.merge(
                  base: base, local: review.local, remote: review.remote, replacing: replacing, today: library.now(), calendar: library.calendar
              )
        else { return review.result }
        return result
    }

    /// `reviewed` as it was on screen, and `keeping` what keeping iCloud's rate did there.
    /// Whether it was applied: not once either changed meanwhile.
    @discardableResult
    func resolve(_ reviewed: SyncConflict, _ choice: SyncConflictChoice, keeping: SyncRateChoice? = nil) async -> Bool {
        guard let session, status.conflicts.contains(reviewed) else { return false }
        let applied = Applied()
        await send(in: session) { applied.value = await $0.resolveConflict(reviewed, choice: choice, keeping: keeping) }.value
        return applied.value
    }

    @MainActor private final class Applied {
        var value = false
    }

    private func act(_ work: @escaping @MainActor () async -> Void) async {
        await actions.enqueue { [self] in
            isActing = true
            defer { isActing = false }
            await work()
        }.value
    }

    private func fail(_ message: String) {
        status = CloudSyncSnapshot(phase: .failed, message: message)
        localError = message
    }

    // MARK: The session

    /// Starts from what is on disk.
    private func begin() async {
        guard environment != nil else {
            fail("This build of Obolo cannot use iCloud.")
            return
        }
        guard let library else { return }
        do {
            try await library.writeForSync(backingUp: false)
        } catch {
            fail("Obolo cannot start iCloud sync. \(error.localizedDescription)")
            return
        }
        localError = nil
        startSession()
    }

    private func startSession() {
        guard let library, environment != nil, isOn, session == nil else { return }
        let session = UUID()
        self.session = session
        remoteRevision = 0
        choice = FirstSyncChoice()
        status = CloudSyncSnapshot(phase: .preparing)
        let service = service ?? makeService()
        self.service = service
        onStart()
        let local = SyncedDocument(document: library.document)
        send(in: session) { [weak self] service in
            self?.isStarting = true
            defer { self?.isStarting = false }
            await service.start(
                localDocument: local,
                receiveRemoteChanges: { [weak self] base, remote, firstSync, conflictChoice in
                    await self?.receive(base: base, remote: remote, firstSync: firstSync, conflictChoice: conflictChoice, in: session)
                },
                reportStatus: { [weak self] snapshot in await self?.report(snapshot, in: session) }
            )
        }
    }

    private func endSession() {
        session = nil
        review = nil
        reviewBase = nil
        approved = nil
        remoteError = nil
        replaysAfterSave = false
    }

    @discardableResult
    private func send(in session: UUID, _ call: @escaping @MainActor (any CloudSyncService) async -> Void) -> Task<Void, Never> {
        calls.enqueue { [self] in
            guard self.session == session, let service else { return }
            await call(service)
        }
    }

    private func report(_ snapshot: CloudSyncSnapshot, in session: UUID) {
        guard self.session == session else { return }
        status = snapshot
        if [.paused, .disabled, .failed].contains(snapshot.phase) { review = nil }
    }

    private enum Outcome {
        case review(FirstSyncReview)
        case merged(SyncMergeResult)
        case unmergeable
    }

    private func receive(
        base: SyncedDocument, remote: SyncedDocument, firstSync: FirstSyncBatch?, conflictChoice: CloudSyncConflictChoice?, in session: UUID
    ) async -> CloudSyncAppliedMerge? {
        guard self.session == session, let library else { return nil }
        let outcome: Outcome?
        do {
            outcome = try await library.mergeForSync { [self] latest, today, calendar in
                // Turned off while it waited for its turn.
                guard self.session == session else { return nil }
                let local = SyncedDocument(document: latest)
                guard var result = try? SyncMerge.merge(base: base, local: local, remote: remote, today: today, calendar: calendar) else {
                    return (nil, [], .unmergeable, nil)
                }
                if let review = firstSync?.requiredReview(for: result, local: local, remote: remote, previous: review) {
                    return (nil, [], .review(review), nil)
                }
                // Approved: these two sides and no others. The choice is of that review.
                var logos: [String] = []
                if firstSync != nil, let review, let approved, approved.review == review.id, let replacing = approved.replacing {
                    guard let joined = try? SyncMerge.merge(
                        base: base, local: local, remote: remote, replacing: replacing, today: today, calendar: calendar
                    ) else { return (nil, [], .unmergeable, nil) }
                    result = joined
                    let kept = Set(joined.document.subscriptions.map(\.id))
                    logos = local.subscriptions.filter { !kept.contains($0.id) }.compactMap(\.icon.imageFilename)
                }
                let receipt = conflictChoice?.receipt(for: result)
                return (result.document.applying(to: latest), logos, .merged(result), receipt)
            }
        } catch {
            guard self.session == session else { return nil }
            // The next save here that succeeds asks for it again.
            replaysAfterSave = true
            remoteError = "Obolo cannot save the iCloud changes on this iPhone. Obolo tries again when it saves your next change."
            return nil
        }
        guard self.session == session, let outcome else { return nil }
        switch outcome {
        case .unmergeable:
            review = nil
            // A save cannot help this batch, so none asks for it again.
            replaysAfterSave = false
            remoteError = "Obolo cannot merge the iCloud changes. Update Obolo and try again."
            return nil
        case .review(let review):
            self.review = review
            reviewBase = base
            remoteError = nil
            return nil
        case .merged(let result):
            review = nil
            reviewBase = nil
            approved = nil
            remoteError = nil
            replaysAfterSave = false
            return CloudSyncAppliedMerge(result: result, remoteRevision: remoteRevision)
        }
    }

    /// A merge is in the library, whose saves from here on include it.
    func didMerge() { remoteRevision += 1 }
}

/// What to do with the same names on both sides.
struct FirstSyncChoice: Equatable {
    var usesICloud = true
    /// The pairs that are not the same thing after all.
    var kept: Set<FirstSyncPair.ID> = []

    /// The copies here that iCloud's replace; `nil` for the ordinary merge.
    func replacing(in pairs: [FirstSyncPair]) -> Set<Subscription.ID>? {
        guard usesICloud, !pairs.isEmpty else { return nil }
        return Set(pairs.filter { !kept.contains($0.id) }.map(\.local.id))
    }
}

/// One after another, in the order they were asked for.
@MainActor
private final class SerialQueue {
    private var tail: Task<Void, Never>?

    @discardableResult
    func enqueue(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = tail
        let task = Task {
            await previous?.value
            await work()
        }
        tail = task
        return task
    }
}
