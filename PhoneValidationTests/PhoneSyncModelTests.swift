import Foundation
import OboloCore
import Testing

@MainActor
@Suite("Phone sync validation model")
struct PhoneSyncModelTests {
    @Test("A fresh install stays offline, then backs up before enabling and resumes on relaunch")
    func durableOptIn() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = RecordingSyncService()
        let model = PhoneSyncModel(rootDirectory: root, cloudSyncService: service)

        await model.load()
        #expect(model.isReady)
        #expect(!model.isSyncEnabled)
        try await model.saveRow(name: "QA local", price: Decimal(string: "12.34")!, notes: "Before sync")
        #expect(await service.starts.isEmpty)
        #expect(await service.saved.isEmpty)

        await model.enableSync()
        let backup = try #require(model.backupURL)
        let backedUpData = try Data(contentsOf: backup)
        #expect(try DocumentStore.decode(backedUpData) == model.document)
        #expect(await service.starts == [SyncedDocument(document: model.document)])
        #expect(model.isSyncEnabled)

        let nextService = RecordingSyncService()
        let relaunched = PhoneSyncModel(rootDirectory: root, cloudSyncService: nextService)
        await relaunched.load()
        #expect(relaunched.isSyncEnabled)
        #expect(relaunched.backupURL?.resolvingSymlinksInPath() == backup.resolvingSymlinksInPath())
        #expect(await nextService.starts == [SyncedDocument(document: model.document)])

        await relaunched.disableSync()
        let offService = RecordingSyncService()
        let offline = PhoneSyncModel(rootDirectory: root, cloudSyncService: offService)
        await offline.load()
        #expect(!offline.isSyncEnabled)
        #expect(await offService.starts.isEmpty)
        #expect(offline.document == model.document)
    }

    @Test("Durable notifications follow add, edit and delete")
    func rowMutations() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = RecordingSyncService()
        let model = PhoneSyncModel(rootDirectory: root, cloudSyncService: service)
        await model.load()
        await model.enableSync()

        try await model.saveRow(name: "QA row", price: 5, notes: "First")
        let row = try #require(model.document.subscriptions.first)
        #expect(row.currency == "EUR")
        #expect(row.cycle == .monthly)
        try await model.saveRow(id: row.id, name: "QA edited", price: 5.25, notes: "Second")
        let exported = try DocumentStore.decode(await model.exportLocalJSON())
        #expect(exported.subscriptions.first?.id == row.id)
        #expect(exported.subscriptions.first?.notes == "Second")
        try await model.deleteRow(row.id)

        let saved = await service.saved
        #expect(saved.map { $0.document.subscriptions.first?.name } == ["QA row", "QA edited", nil])
        #expect(saved.map(\.remoteRevision) == [0, 0, 0])
        #expect(try DocumentStore.decode(await model.exportLocalJSON()).subscriptions.isEmpty)
    }

    @Test("A changed local or remote projection replaces a first sync review before applying")
    func staleFirstReview() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = RecordingSyncService()
        let model = PhoneSyncModel(rootDirectory: root, cloudSyncService: service)
        await model.load()
        try await model.saveRow(name: "QA phone", price: 1, notes: "Before review")
        await model.enableSync()

        let base = SyncedDocument(document: .initial())
        var remoteStore = StoreDocument.initial()
        let remoteID = UUID()
        remoteStore.upsert(Subscription(
            id: remoteID, name: "QA Mac", categoryID: remoteStore.fallbackCategoryID,
            price: 2, currency: "EUR", cycle: .monthly
        ))
        let batchID = UUID()
        await service.stageFirstFetch(base: base, remote: SyncedDocument(document: remoteStore), batchID: batchID)
        await service.replayRemoteChanges(approving: nil)
        let firstReview = try #require(model.firstSyncReview)
        #expect(model.document.subscriptions.count == 1)

        let phoneID = try #require(model.document.subscriptions.first?.id)
        try await model.saveRow(id: phoneID, name: "QA phone", price: 3, notes: "Edited during review")
        await model.approveFirstSync(firstReview.id)
        let updatedReview = try #require(model.firstSyncReview)
        #expect(updatedReview.id != firstReview.id)
        #expect(updatedReview.local.subscriptions.first?.price == 3)
        #expect(model.document.subscription(id: remoteID) == nil)

        remoteStore.subscriptions[0].notes = "Edited on Mac"
        await service.stageFirstFetch(base: base, remote: SyncedDocument(document: remoteStore), batchID: UUID())
        await model.approveFirstSync(updatedReview.id)
        let latestReview = try #require(model.firstSyncReview)
        #expect(latestReview.id != updatedReview.id)
        #expect(latestReview.remote.subscriptions.first?.notes == "Edited on Mac")
        #expect(model.document.subscription(id: remoteID) == nil)

        await model.approveFirstSync(latestReview.id)
        #expect(model.firstSyncReview == nil)
        #expect(model.document.subscription(id: remoteID)?.notes == "Edited on Mac")
        #expect(try DocumentStore.decode(await model.exportLocalJSON()) == model.document)

        try await model.saveRow(id: remoteID, name: "QA Mac", price: 4, notes: "After merge")
        #expect(await service.saved.last?.remoteRevision == 1)
    }

    @Test("Cancel stops sync and rejects callbacks from the prior session")
    func cancellation() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = RecordingSyncService()
        let model = PhoneSyncModel(rootDirectory: root, cloudSyncService: service)
        await model.load()
        try await model.saveRow(name: "QA local", price: 1, notes: "")
        await model.enableSync()

        let receive = try #require(await service.receive)
        let report = try #require(await service.report)
        let local = model.document
        let base = SyncedDocument(document: .initial())
        let remote = SyncedDocument(document: local)
        #expect(await receive(base, remote, FirstSyncBatch(id: UUID(), logoIDs: []), nil) == nil)
        #expect(model.firstSyncReview != nil)

        await model.cancelFirstSync()
        #expect(!model.isSyncEnabled)
        #expect(model.firstSyncReview == nil)
        #expect(await service.stopCount == 1)
        #expect(await receive(base, remote, nil, nil) == nil)
        await report(CloudSyncSnapshot(phase: .current))
        #expect(model.status == .disabled)
        #expect(model.document == local)
    }

    @Test("Account approval waits for an on-disk backup and only forwards listed conflicts")
    func accountApprovalAndConflictChoice() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = RecordingSyncService()
        let model = PhoneSyncModel(rootDirectory: root, cloudSyncService: service)
        await model.load()
        try await model.saveRow(name: "QA before account change", price: 3, notes: "")
        await model.enableSync()
        let firstBackup = try #require(model.backupURL)
        let report = try #require(await service.report)

        await report(CloudSyncSnapshot(phase: .paused, requiresAccountApproval: true))
        await model.approveAccount()
        let accountBackup = try #require(model.backupURL)
        #expect(firstBackup != accountBackup)
        #expect(try DocumentStore.decode(Data(contentsOf: accountBackup)) == model.document)
        #expect(await service.approvedAccounts == [SyncedDocument(document: model.document)])

        let recordID = SyncRecordID.subscription(UUID())
        let conflict = SyncConflict(recordID: recordID, base: nil, local: nil, remote: nil)
        await report(CloudSyncSnapshot(phase: .current, conflicts: [conflict]))
        await model.resolveConflict(SyncConflict(recordID: .preferences, base: nil, local: nil, remote: nil), choice: .local)
        let keeping = SyncRateChoice(quotedIn: "EUR", changes: [], effects: [])
        await model.resolveConflict(conflict, choice: .remote, keeping: keeping)
        #expect(await service.resolvedIDs == [recordID])
        #expect(await service.resolvedChoices == [.remote])
        #expect(await service.resolvedKeeping == [keeping])
    }

    @Test("Enable stops before contacting iCloud if the backup cannot be written")
    func failedBackup() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = RecordingSyncService()
        let model = PhoneSyncModel(rootDirectory: root, cloudSyncService: service)
        await model.load()
        try await model.saveRow(name: "QA local", price: 1, notes: "")
        try Data().write(to: root.appending(path: "iCloud Backups"))

        await model.enableSync()
        #expect(!model.isSyncEnabled)
        #expect(model.errorMessage != nil)
        #expect(await service.starts.isEmpty)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }
}

private actor RecordingSyncService: CloudSyncService {
    private(set) var starts: [SyncedDocument] = []
    private(set) var saved: [CloudSyncLocalSnapshot] = []
    private(set) var approvedAccounts: [SyncedDocument] = []
    private(set) var resolvedIDs: [SyncRecordID] = []
    private(set) var resolvedChoices: [SyncConflictChoice] = []
    private(set) var resolvedKeeping: [SyncRateChoice?] = []
    private(set) var stopCount = 0
    private(set) var receive: CloudSyncRemoteChangeHandler?
    private(set) var report: CloudSyncStatusHandler?
    private var staged: (base: SyncedDocument, remote: SyncedDocument, id: UUID)?

    func start(
        localDocument: SyncedDocument,
        receiveRemoteChanges: @escaping CloudSyncRemoteChangeHandler,
        reportStatus: @escaping CloudSyncStatusHandler
    ) async {
        starts.append(localDocument)
        receive = receiveRemoteChanges
        report = reportStatus
        await reportStatus(CloudSyncSnapshot(phase: .syncing))
    }

    func localDocumentDidSave(_ snapshot: CloudSyncLocalSnapshot) {
        saved.append(snapshot)
    }

    func resolveConflict(_ reviewed: SyncConflict, choice: SyncConflictChoice, keeping: SyncRateChoice?) -> Bool {
        resolvedIDs.append(reviewed.recordID)
        resolvedChoices.append(choice)
        resolvedKeeping.append(keeping)
        return true
    }

    func approveCurrentAccount(localDocument: SyncedDocument) {
        approvedAccounts.append(localDocument)
    }

    func stageFirstFetch(base: SyncedDocument, remote: SyncedDocument, batchID: UUID) {
        staged = (base, remote, batchID)
    }

    func replayRemoteChanges(approving reviewID: UUID?) async {
        guard let staged else { return }
        let batch = FirstSyncBatch(id: staged.id, logoIDs: [], approvedReviewID: reviewID)
        _ = await receive?(staged.base, staged.remote, batch, nil)
    }

    func stop() {
        stopCount += 1
        receive = nil
        report = nil
    }
}
