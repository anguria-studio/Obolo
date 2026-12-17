import Foundation
import OboloCore
import Testing

/// The engine without its network: the real durable state, its queue and its rules of what may
/// be sent, fed as `CloudKitSyncService` feeds them. `sendable` is every id it ever offered.
private actor LedgerSync: CloudSyncService {
    let store: CloudSyncStateStore
    private(set) var state: CloudSyncStateFile?
    private(set) var sendable: Set<SyncRecordID> = []
    private(set) var deletions: Set<SyncRecordID> = []
    private var latest: CloudSyncLocalSnapshot?
    private var receive: CloudSyncRemoteChangeHandler?
    private var report: CloudSyncStatusHandler?
    private var batch = UUID()
    /// What iCloud holds.
    private var remote: SyncedDocument
    /// The merge reaches the library, and the engine stops before it knows.
    private var dropsTheMerge = false

    init(store: CloudSyncStateStore, remote: SyncedDocument) {
        self.store = store
        self.remote = remote
    }

    func dropMerge(_ drops: Bool) { dropsTheMerge = drops }

    func setRemote(_ document: SyncedDocument) {
        remote = document
        batch = UUID()
    }

    func start(
        localDocument: SyncedDocument, receiveRemoteChanges: @escaping CloudSyncRemoteChangeHandler,
        reportStatus: @escaping CloudSyncStatusHandler
    ) async {
        receive = receiveRemoteChanges
        report = reportStatus
        latest = CloudSyncLocalSnapshot(document: localDocument)
        let empty = SyncedDocument(subscriptions: [], categories: [], preferences: localDocument.preferences, manualRates: [:])
        state = ((try? store.load()) ?? nil) ?? CloudSyncStateFile(baseDocument: empty)
        state?.enqueueUnqueuedLocalChanges(in: localDocument, iconFingerprints: [:])
        await reportStatus(CloudSyncSnapshot(phase: .preparing))
        await replayRemoteChanges(approving: nil)
    }

    func localDocumentDidSave(_ snapshot: CloudSyncLocalSnapshot) {
        guard var state, let previous = latest, snapshot.remoteRevision >= previous.remoteRevision else { return }
        state.enqueueSavedLocalChanges(from: previous.document, to: snapshot.document, iconFingerprints: [:])
        latest = snapshot
        keep(state)
    }

    /// The first sync fetches again for every answer.
    func replayRemoteChanges(approving reviewID: UUID?) async {
        guard var state, let receive else { return }
        if !state.initialMergeCompleted {
            state.pendingRemoteDocument = nil
            state.pendingRemoteRecordIDs = nil
            state.stageRemoteChanges(SyncChangeSet(changes: remote.records.map(SyncChange.save)))
            state.initialFetchCompleted = true
        }
        keep(state)
        guard state.canReplayRemoteChanges, let remote = state.pendingRemoteDocument else { return }
        let first = state.initialMergeCompleted ? nil : FirstSyncBatch(id: batch, logoIDs: [], approvedReviewID: reviewID)
        guard let merge = await receive(state.baseDocument, remote, first, nil), !dropsTheMerge, var next = self.state else { return }
        latest = latest?.afterApplying(merge)
        guard let local = latest?.document else { return }
        next.finishRemoteMerge(with: merge.result, localDocument: local, iconFingerprints: [:])
        next.zoneCreated = true
        next.initialMergeCompleted = true
        keep(next)
        await report?(CloudSyncSnapshot(phase: next.phase, pendingChangeCount: next.pendingChanges.count))
    }

    private func keep(_ next: CloudSyncStateFile) {
        state = next
        try? store.save(next)
        for change in next.changesToSend {
            sendable.insert(change.recordID)
            if case .delete = change { deletions.insert(change.recordID) }
        }
    }

    func resolveConflict(_ reviewed: SyncConflict, choice: SyncConflictChoice, keeping: SyncRateChoice?) -> Bool { true }
    func approveCurrentAccount(localDocument: SyncedDocument) {}

    func stop() {
        receive = nil
        report = nil
    }
}

@MainActor
@Suite("The same names on a first sync")
struct FirstSyncChoiceTests {
    private static let now = Date(timeIntervalSince1970: 1_796_000_000)

    private static func one(_ name: String, _ price: Decimal, in category: OboloCore.Category) -> Subscription {
        Subscription(
            name: name, categoryID: category.id, price: price, currency: "EUR", cycle: .monthly, createdAt: DocumentStore.storedDate(now)
        )
    }

    @MainActor
    private final class Setup {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let here = OboloCore.Category(id: UUID(), name: "Streaming", tint: .rose, sortOrder: 0)
        let there = OboloCore.Category(id: UUID(), name: "streaming", tint: .blue, sortOrder: 0)
        lazy var copy = one("Netflix", 5, in: here)
        lazy var second = one("Very", 8, in: here)
        lazy var mine = one("Only here", 1, in: here)
        lazy var theirs = one("netflix", 9, in: there)
        lazy var theirSecond = one("Very", 10, in: there)
        lazy var far = one("Only there", 2, in: there)
        var service: LedgerSync!
        var library: PhoneLibrary!
        var sync: PhoneSync { library.sync! }
        var store: DocumentStore { DocumentStore(url: root.appending(path: DocumentStore.fileName)) }
        var state: CloudSyncStateStore { CloudSyncStateStore(url: root.appending(path: "cloud-sync.json")) }
        var remote = StoreDocument.initial()

        init() {
            remote.categories = [there]
            remote.subscriptions = [theirs, theirSecond, far]
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        var dropped: [SyncRecordID] { [.subscription(copy.id), .category(here.id)] }

        private func one(_ name: String, _ price: Decimal, in category: OboloCore.Category) -> Subscription {
            FirstSyncChoiceTests.one(name, price, in: category)
        }

        /// Nothing dropped was ever offered, or waits.
        func expectNothing(of ids: [SyncRecordID], _ location: SourceLocation = #_sourceLocation) async {
            let sendable = await service.sendable, pending = await service.state?.pendingChanges.map(\.recordID) ?? []
            for id in ids { #expect(!sendable.contains(id) && !pending.contains(id), sourceLocation: location) }
            #expect(await service.deletions.isEmpty, sourceLocation: location)
        }

        /// The app and its engine, started again over what is on disk.
        func launch() async {
            service = LedgerSync(store: state, remote: SyncedDocument(document: remote))
            let sync = PhoneSync(
                environment: CloudEnvironment(entitlements: [
                    "com.apple.developer.icloud-container-environment": "Development",
                    "com.apple.developer.icloud-services": ["CloudKit"],
                    "com.apple.developer.icloud-container-identifiers": ["iCloud.studio.anguria.obolo"],
                ]),
                deviceStore: DeviceStateStore(url: root.appending(path: DeviceStateStore.fileName)),
                makeService: { [unowned self] in service }
            )
            library = PhoneLibrary(
                store: store, logos: PhoneLogoFiles(directory: root.appending(path: "Icons", directoryHint: .isDirectory)),
                rateService: RatesStub([:], asOf: FirstSyncChoiceTests.now), defaults: UserDefaults(suiteName: UUID().uuidString)!, sync: sync
            ) { FirstSyncChoiceTests.now }
            await library.load()
            await sync.libraryDidLoad()
            await sync.settle()
        }

        /// One more fetch than the app asked for.
        func confirm() async {
            if let review = sync.review { await sync.confirm(review) }
            await sync.settle()
        }
    }

    private func setUp() async throws -> Setup {
        let setup = Setup()
        var document = StoreDocument.initial()
        document.categories = [setup.here]
        document.subscriptions = [setup.copy, setup.second, setup.mine]
        try await setup.store.save(document)
        await setup.launch()
        await setup.sync.turnOn()
        await setup.sync.settle()
        return setup
    }

    private func names(_ setup: Setup) -> [String] { setup.library.document.subscriptions.map(\.name).sorted() }

    @Test("Use iCloud's: its versions replace the ones here, and nothing of those is ever sent")
    func replaced() async throws {
        let setup = try await setUp()
        let review = try #require(setup.sync.review)
        #expect(FirstSyncMatch.pairs(local: review.local, remote: review.remote).count == 2)
        // Nothing has changed yet.
        #expect(names(setup) == ["Netflix", "Only here", "Very"])
        await setup.confirm()
        let document = setup.library.document
        #expect(setup.sync.review == nil)
        #expect(Set(document.subscriptions.map(\.id)) == [setup.theirs.id, setup.theirSecond.id, setup.far.id, setup.mine.id])
        #expect(document.subscription(id: setup.theirs.id)?.price == 9)
        // What is only here is in iCloud's category, and the one here is gone.
        #expect(document.subscription(id: setup.mine.id)?.categoryID == setup.there.id)
        #expect(document.categories.map(\.id) == [setup.there.id])
        #expect(try await setup.store.load() == document)
        await setup.expectNothing(of: setup.dropped + [.subscription(setup.second.id)])
        #expect(await setup.service.sendable.contains(.subscription(setup.mine.id)))
        // An edit after it, and a launch, send nothing of them either.
        try await setup.library.setDefaultReminderLead(7)
        await setup.sync.settle()
        await setup.expectNothing(of: setup.dropped + [.subscription(setup.second.id)])
        await setup.launch()
        await setup.expectNothing(of: setup.dropped + [.subscription(setup.second.id)])
        #expect(setup.sync.review == nil)
    }

    @Test("An unticked pair stays as two; Keep both is the ordinary merge")
    func kept() async throws {
        let setup = try await setUp()
        setup.sync.choice.kept = [FirstSyncPair.ID(local: setup.second.id, remote: setup.theirSecond.id)]
        await setup.confirm()
        #expect(names(setup) == ["Only here", "Only there", "Very", "Very", "netflix"])
        await setup.expectNothing(of: setup.dropped)
        #expect(await setup.service.sendable.contains(.subscription(setup.second.id)))

        let both = try await setUp()
        both.sync.choice.usesICloud = false
        await both.confirm()
        #expect(both.library.document.subscriptions.count == 6 && both.library.document.categories.count == 2)
    }

    @Test("A copy edited here while the screen is open: it asks again, with the ticks, and sends nothing of it")
    func editedHere() async throws {
        let setup = try await setUp()
        let kept = FirstSyncPair.ID(local: setup.second.id, remote: setup.theirSecond.id)
        setup.sync.choice.kept = [kept]
        let first = try #require(setup.sync.review)
        var edit = setup.library.editDraft(try #require(setup.library.document.subscription(id: setup.copy.id)))
        edit.notes = "Edited"
        _ = try await setup.library.save(edit, replacing: setup.copy)
        await setup.sync.settle()
        // It waits in the engine's queue, and goes no further.
        #expect(await setup.service.state?.pendingChanges.map(\.recordID).contains(.subscription(setup.copy.id)) == true)
        await setup.sync.confirm(first)
        let second = try #require(setup.sync.review)
        #expect(second.id != first.id && setup.sync.choice.kept == [kept])
        #expect(names(setup) == ["Netflix", "Only here", "Very"])
        await setup.confirm()
        #expect(setup.library.document.subscription(id: setup.copy.id) == nil && setup.library.document.subscription(id: setup.second.id) != nil)
        await setup.expectNothing(of: setup.dropped)
    }

    @Test("One edited in iCloud while the screen is open: it asks again, and its newest version is taken")
    func editedThere() async throws {
        let setup = try await setUp()
        let first = try #require(setup.sync.review)
        setup.remote.subscriptions[0].price = 20
        await setup.service.setRemote(SyncedDocument(document: setup.remote))
        await setup.sync.confirm(first)
        #expect(setup.sync.review != nil && names(setup) == ["Netflix", "Only here", "Very"])
        await setup.confirm()
        #expect(setup.library.document.subscription(id: setup.theirs.id)?.price == 20)
        await setup.expectNothing(of: setup.dropped)
    }

    @Test("A launch between the two: nothing was approved, and the queue it left sends nothing of them")
    func relaunchedBefore() async throws {
        let setup = try await setUp()
        // The copy is edited, which the engine keeps, and then the app is closed.
        var edit = setup.library.editDraft(try #require(setup.library.document.subscription(id: setup.copy.id)))
        edit.notes = "Edited"
        _ = try await setup.library.save(edit, replacing: setup.copy)
        await setup.sync.settle()
        await setup.launch()
        #expect(await setup.service.state?.pendingChanges.map(\.recordID).contains(.subscription(setup.copy.id)) == true)
        #expect(setup.sync.review != nil && names(setup) == ["Netflix", "Only here", "Very"])
        await setup.confirm()
        #expect(setup.library.document.subscription(id: setup.copy.id) == nil)
        await setup.expectNothing(of: setup.dropped)
    }

    @Test("The merge is in the library and the engine stopped before it knew: the next first sync sends nothing of them")
    func relaunchedAfter() async throws {
        let setup = try await setUp()
        await setup.service.dropMerge(true)
        await setup.confirm()
        #expect(setup.library.document.subscription(id: setup.copy.id) == nil)
        // An edit on top: to the engine, the copy now looks deleted.
        try await setup.library.setDefaultReminderLead(7)
        await setup.sync.settle()
        #expect(await setup.service.state?.pendingChanges.contains(.delete(.subscription(setup.copy.id))) == true)
        #expect(await setup.service.sendable.isEmpty)
        await setup.launch()
        // The ordinary review: no names are twice any more.
        let review = try #require(setup.sync.review)
        #expect(FirstSyncMatch.pairs(local: review.local, remote: review.remote).isEmpty)
        await setup.confirm()
        await setup.expectNothing(of: setup.dropped)
        #expect(await setup.service.state?.initialMergeCompleted == true)
    }

    @Test("A merge that can't be saved changes nothing, keeps the logo, and goes in later")
    func refused() async throws {
        let setup = try await setUp()
        let logo = LogoStore.filename(for: setup.copy.id)
        let icons = setup.library.logos.directory
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        try Data("logo".utf8).write(to: icons.appending(path: logo))
        var edit = setup.library.editDraft(try #require(setup.library.document.subscription(id: setup.copy.id)))
        edit.icon = .image(logo)
        _ = try await setup.library.save(edit, replacing: setup.copy)
        await setup.service.replayRemoteChanges(approving: nil)
        let path = setup.root.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        // The engine's own file is in the folder too: what it holds in memory is what counts.
        await setup.confirm()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        #expect(setup.sync.remoteError != nil && setup.library.document.subscription(id: setup.copy.id) != nil)
        #expect(setup.library.logos.has(logo))
        await setup.expectNothing(of: setup.dropped.filter { $0 != .subscription(setup.copy.id) })
        #expect(await setup.service.sendable.isEmpty)
        // The next save asks for the batch again, and the screen comes again.
        try await setup.library.setDefaultReminderLead(7)
        await setup.sync.settle()
        #expect(setup.sync.review != nil)
        await setup.confirm()
        #expect(setup.library.document.subscription(id: setup.copy.id) == nil && !setup.library.logos.has(logo))
        await setup.expectNothing(of: setup.dropped)
    }

    @Test("Cancel turns it off and sends nothing; what was picked is forgotten")
    func cancelled() async throws {
        let setup = try await setUp()
        setup.sync.choice.usesICloud = false
        await setup.sync.cancel(try #require(setup.sync.review))
        #expect(!setup.sync.isOn && names(setup) == ["Netflix", "Only here", "Very"])
        #expect(await setup.service.sendable.isEmpty)
        await setup.sync.turnOn()
        await setup.sync.settle()
        #expect(setup.sync.review != nil && setup.sync.choice == FirstSyncChoice())
    }

    @Test("The preview is what will happen")
    func preview() async throws {
        let setup = try await setUp()
        let review = try #require(setup.sync.review)
        let shown = setup.sync.preview(review)
        #expect(Set(shown.document.subscriptions.map(\.id)) == [setup.theirs.id, setup.theirSecond.id, setup.far.id, setup.mine.id])
        setup.sync.choice.usesICloud = false
        #expect(setup.sync.preview(review) == review.result)
        setup.sync.choice.usesICloud = true
        await setup.confirm()
        #expect(SyncedDocument(document: setup.library.document).recordMap == shown.document.recordMap)
    }

    @Test("The screen's lists: the pairs, and what only one side has")
    func contents() async throws {
        let setup = try await setUp()
        let review = try #require(setup.sync.review)
        let contents = CloudReviewContents(review: review, result: setup.sync.preview(review))
        #expect(contents.pairs.map(\.remote.name) == ["netflix", "Very"])
        #expect(contents.here.map(\.recordID) == [.subscription(setup.mine.id)])
        #expect(contents.there.map(\.recordID) == [.subscription(setup.far.id)])
        // The category that joins is in neither list.
        #expect(!contents.otherHere.map(\.recordID).contains(.category(setup.here.id)))
        #expect(contents.useText(kept: []) == "iCloud’s 2 replace the ones here.")
        #expect(contents.useText(kept: [contents.pairs[0].id]) == "iCloud’s 1 replaces the one here, and 1 stays as two.")
        // The lists are of what isn't in a pair, whatever is picked of those.
        setup.sync.choice.usesICloud = false
        let both = CloudReviewContents(review: review, result: setup.sync.preview(review))
        #expect(both.here.map(\.recordID) == [.subscription(setup.mine.id)] && both.there.map(\.recordID) == [.subscription(setup.far.id)])
        let words = SyncWords.pair(contents.pairs[0], locale: Locale(identifier: "en_GB"))
        #expect(words.differs && words.here != words.there)
    }
}
