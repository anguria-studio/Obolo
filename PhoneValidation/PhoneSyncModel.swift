import Foundation
import Observation
import OboloCore

@MainActor
@Observable
final class PhoneSyncModel {
    private(set) var document = StoreDocument.initial()
    private(set) var status: CloudSyncSnapshot = .disabled
    private(set) var firstSyncReview: FirstSyncReview?
    private(set) var backupURL: URL?
    private(set) var isReady = false
    private(set) var isSyncEnabled = false

    var errorMessage: String? { localError ?? remoteError }
    private var localError: String?
    private var remoteError: String?

    private let rootDirectory: URL
    private let store: DocumentStore
    private let deviceStore: DeviceStateStore
    @ObservationIgnored private lazy var service: any CloudSyncService = injectedService ?? CloudKitSyncService(
        stateStore: CloudSyncStateStore(url: rootDirectory.appending(path: "cloud-sync.json")),
        libraryStore: store,
        iconsDirectory: rootDirectory.appending(path: "Icons", directoryHint: .isDirectory),
        logos: LogoStore(directory: rootDirectory.appending(path: "Icons", directoryHint: .isDirectory))
    )
    private let injectedService: (any CloudSyncService)?

    @ObservationIgnored private var deviceState = DeviceState.initial()
    @ObservationIgnored private var sessionID: UUID?
    @ObservationIgnored private var remoteRevision = 0
    @ObservationIgnored private var replayAfterSave = false
    @ObservationIgnored private let storeQueue = OperationQueue()
    @ObservationIgnored private let serviceQueue = OperationQueue()

    init(rootDirectory: URL, cloudSyncService: (any CloudSyncService)? = nil) {
        self.rootDirectory = rootDirectory
        store = DocumentStore(url: rootDirectory.appending(path: DocumentStore.fileName))
        deviceStore = DeviceStateStore(url: rootDirectory.appending(path: DeviceStateStore.fileName))
        injectedService = cloudSyncService
    }

    func load() async {
        let start = await storeQueue.enqueue { [self] in
            guard !isReady else { return nil as Task<Void, Never>? }
            do {
                let loaded = try await store.load()
                let settings = try await deviceStore.load()
                document = loaded
                deviceState = settings
                isSyncEnabled = settings.cloudSyncEnabled
                isReady = true
                backupURL = latestBackupURL()
                localError = nil
                return isSyncEnabled ? startSession() : nil
            } catch {
                localError = "Could not read the local validation data. \(error.localizedDescription)"
                return nil
            }
        }.value
        await start?.value
    }

    func enableSync() async {
        let start = await storeQueue.enqueue { [self] in
            guard isReady, !isSyncEnabled else { return nil as Task<Void, Never>? }
            do {
                try await store.save(document)
                let backup = try await makeBackup()
                try await saveSyncPreference(true)
                backupURL = backup
                localError = nil
                return startSession()
            } catch {
                localError = "Could not enable iCloud sync. \(error.localizedDescription)"
                return nil
            }
        }.value
        await start?.value
    }

    func disableSync() async {
        await turnOff(ifReviewIs: nil)
    }

    func cancelFirstSync() async {
        guard let reviewID = firstSyncReview?.id else { return }
        await turnOff(ifReviewIs: reviewID)
    }

    private func turnOff(ifReviewIs reviewID: UUID?) async {
        let stop = await storeQueue.enqueue { [self] in
            guard isSyncEnabled, reviewID == nil || firstSyncReview?.id == reviewID else {
                return nil as Task<Void, Never>?
            }
            do {
                try await saveSyncPreference(false)
                invalidateSession()
                status = .disabled
                localError = nil
                return serviceQueue.enqueue { [self] in await service.stop() }
            } catch {
                localError = "Could not turn off iCloud sync. \(error.localizedDescription)"
                return nil
            }
        }.value
        await stop?.value
    }

    func retrySync() async {
        let start = await storeQueue.enqueue { [self] in
            guard isSyncEnabled else { return nil as Task<Void, Never>? }
            do {
                try await store.save(document)
                localError = nil
                invalidateSession()
                serviceQueue.enqueue { [self] in await service.stop() }
                return startSession()
            } catch {
                localError = "Could not prepare to retry iCloud sync. \(error.localizedDescription)"
                return nil
            }
        }.value
        await start?.value
    }

    func appBecameActive() {
        guard isSyncEnabled, sessionID != nil, !status.requiresAccountApproval else { return }
        Task { await service.fetchLatest() }
    }

    func approveAccount() async {
        let approval = await storeQueue.enqueue { [self] in
            guard let sessionID, status.requiresAccountApproval else {
                return nil as Task<Void, Never>?
            }
            do {
                backupURL = try await makeBackup()
                localError = nil
                let local = SyncedDocument(document: document)
                firstSyncReview = nil
                status = CloudSyncSnapshot(phase: .preparing)
                return send(in: sessionID) { await $0.approveCurrentAccount(localDocument: local) }
            } catch {
                localError = "Could not back up the local data before approving the account. \(error.localizedDescription)"
                return nil
            }
        }.value
        await approval?.value
    }

    func approveFirstSync(_ reviewID: UUID) async {
        let approval = await storeQueue.enqueue { [self] in
            guard let sessionID, firstSyncReview?.id == reviewID else {
                return nil as Task<Void, Never>?
            }
            // The adapter refetches and requiredReview verifies both sides again.
            return send(in: sessionID) { await $0.replayRemoteChanges(approving: reviewID) }
        }.value
        await approval?.value
    }

    func resolveConflict(_ reviewed: SyncConflict, choice: SyncConflictChoice, keeping: SyncRateChoice? = nil) async {
        let resolution = await storeQueue.enqueue { [self] in
            guard let sessionID, status.conflicts.contains(reviewed) else {
                return nil as Task<Void, Never>?
            }
            return send(in: sessionID) { _ = await $0.resolveConflict(reviewed, choice: choice, keeping: keeping) }
        }.value
        await resolution?.value
    }

    func saveRow(id: UUID? = nil, name: String, price: Decimal, notes: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ValidationError.emptyName }
        guard !price.isNaN, price >= 0 else { throw ValidationError.invalidPrice }
        try await changeDocument { document in
            if let id {
                guard var row = document.subscription(id: id) else { throw ValidationError.rowMissing }
                row.name = name
                row.price = price
                row.notes = notes
                document.upsert(row)
            } else {
                document.upsert(Subscription(
                    name: name, categoryID: document.fallbackCategoryID, price: price,
                    currency: "EUR", cycle: .monthly, notes: notes,
                    createdAt: DocumentStore.storedDate(Date())
                ))
            }
        }
    }

    func deleteRow(_ id: UUID) async throws {
        try await changeDocument { document in
            document.subscriptions.removeAll { $0.id == id }
        }
    }

    func exportLocalJSON() async throws -> Data {
        try await storeQueue.enqueue { [self] in
            guard isReady else { throw ValidationError.storeUnavailable }
            return try DocumentStore.encode(await store.load())
        }.value.get()
    }

    private func changeDocument(
        _ update: @escaping @MainActor (inout StoreDocument) throws -> Void
    ) async throws {
        let notification = try await storeQueue.enqueue { [self] in
            guard isReady else { throw ValidationError.storeUnavailable }
            var updated = document
            try update(&updated)
            guard updated != document else { return nil as Task<Void, Never>? }
            try await store.save(updated)
            document = updated
            localError = nil
            guard let sessionID else { return nil }

            let snapshot = CloudSyncLocalSnapshot(
                document: SyncedDocument(document: updated),
                remoteRevision: remoteRevision
            )
            let notification = send(in: sessionID) { await $0.localDocumentDidSave(snapshot) }
            if replayAfterSave, status.phase != .paused, !status.requiresAccountApproval {
                replayAfterSave = false
                _ = send(in: sessionID) { await $0.replayRemoteChanges(approving: nil) }
            }
            return notification
        }.value.get()
        await notification?.value
    }

    private func saveSyncPreference(_ enabled: Bool) async throws {
        var updated = deviceState
        updated.cloudSyncEnabled = enabled
        try await deviceStore.save(updated)
        deviceState = updated
        isSyncEnabled = enabled
    }

    private var backupsDirectory: URL {
        rootDirectory.appending(path: "iCloud Backups", directoryHint: .isDirectory)
    }

    private func latestBackupURL() -> URL? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let files = try? FileManager.default.contentsOfDirectory(
            at: backupsDirectory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        )
        let backups: [(url: URL, modifiedAt: Date)] = (files ?? []).compactMap { url in
            guard url.pathExtension == "json",
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let modifiedAt = values.contentModificationDate else { return nil }
            return (url, modifiedAt)
        }
        return backups.max { lhs, rhs in
            (lhs.modifiedAt, lhs.url.lastPathComponent) < (rhs.modifiedAt, rhs.url.lastPathComponent)
        }?.url
    }

    private func makeBackup() async throws -> URL {
        let url = backupsDirectory.appending(path: "Obolo before iCloud \(UUID().uuidString).json")
        try await store.backup(to: url)
        return url
    }

    private func invalidateSession() {
        sessionID = nil
        firstSyncReview = nil
        remoteError = nil
        replayAfterSave = false
    }

    private func startSession() -> Task<Void, Never> {
        let sessionID = UUID()
        self.sessionID = sessionID
        remoteRevision = 0
        status = CloudSyncSnapshot(phase: .preparing)
        let projection = SyncedDocument(document: document)
        return send(in: sessionID) { [weak self] service in
            await service.start(
                localDocument: projection,
                receiveRemoteChanges: { [weak self] base, remote, firstSync, conflictChoice in
                    guard let self else { return nil }
                    return await self.receive(base: base, remote: remote, firstSync: firstSync, conflictChoice: conflictChoice, in: sessionID)
                },
                reportStatus: { [weak self] snapshot in
                    await self?.report(snapshot, in: sessionID)
                }
            )
        }
    }

    private func send(
        in sessionID: UUID,
        _ operation: @escaping @MainActor (any CloudSyncService) async -> Void
    ) -> Task<Void, Never> {
        serviceQueue.enqueue { [self] in
            guard self.sessionID == sessionID else { return }
            await operation(service)
        }
    }

    private func report(_ snapshot: CloudSyncSnapshot, in sessionID: UUID) {
        guard self.sessionID == sessionID else { return }
        status = snapshot
        if [.paused, .disabled, .failed].contains(snapshot.phase) {
            firstSyncReview = nil
        }
    }

    private func receive(
        base: SyncedDocument,
        remote: SyncedDocument,
        firstSync: FirstSyncBatch?,
        conflictChoice: CloudSyncConflictChoice?,
        in sessionID: UUID
    ) async -> CloudSyncAppliedMerge? {
        await storeQueue.enqueue { [self] in
            guard self.sessionID == sessionID else { return nil }
            let local = SyncedDocument(document: document)
            let result: SyncMergeResult
            do {
                result = try SyncMerge.merge(
                    base: base, local: local, remote: remote, today: Date(), calendar: .current
                )
            } catch {
                firstSyncReview = nil
                replayAfterSave = false
                remoteError = "Could not merge the iCloud changes. \(error.localizedDescription)"
                return nil
            }

            if let review = firstSync?.requiredReview(
                for: result, local: local, remote: remote, previous: firstSyncReview
            ) {
                firstSyncReview = review
                remoteError = nil
                return nil
            }

            let updated = result.document.applying(to: document)
            do {
                try await store.save(
                    updated,
                    cloudConflictChoice: conflictChoice?.receipt(for: result)
                )
            } catch {
                replayAfterSave = true
                remoteError = "Could not save the iCloud changes. \(error.localizedDescription)"
                return nil
            }
            document = updated
            firstSyncReview = nil
            remoteError = nil
            replayAfterSave = false
            remoteRevision += 1
            return CloudSyncAppliedMerge(result: result, remoteRevision: remoteRevision)
        }.value
    }

    enum ValidationError: LocalizedError {
        case storeUnavailable
        case rowMissing
        case emptyName
        case invalidPrice

        var errorDescription: String? {
            switch self {
            case .storeUnavailable: "The local validation data is unavailable."
            case .rowMissing: "This row no longer exists."
            case .emptyName: "Enter a name."
            case .invalidPrice: "Enter a nonnegative price."
            }
        }
    }

    /// Store work must be serialized even while its disk actor is suspended. Service
    /// work uses a separate queue because it can synchronously ask for a remote merge.
    @MainActor
    private final class OperationQueue {
        private var tail: Task<Void, Never>?
        private var revision = 0

        @discardableResult
        func enqueue<Value: Sendable>(
            _ work: @escaping @MainActor () async -> Value
        ) -> Task<Value, Never> {
            revision += 1
            let operation = revision
            let previous = tail
            let task = Task {
                await previous?.value
                return await work()
            }
            tail = Task {
                _ = await task.value
                if revision == operation { tail = nil }
            }
            return task
        }

        func enqueue<Value: Sendable>(
            _ work: @escaping @MainActor () async throws -> Value
        ) -> Task<Result<Value, any Error>, Never> {
            enqueue {
                do { return .success(try await work()) }
                catch { return .failure(error) }
            }
        }
    }
}
