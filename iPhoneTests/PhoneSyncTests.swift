import CloudKit
import ImageIO
import Foundation
import OboloCore
import Testing

/// Records what it is told, and gives what a test stages.
private actor FakeSync: CloudSyncService {
    private(set) var starts: [SyncedDocument] = []
    private(set) var saved: [CloudSyncLocalSnapshot] = []
    private(set) var approvals: [SyncedDocument] = []
    private(set) var resolved: [SyncRecordID] = []
    private(set) var stops = 0
    private(set) var latest = 0
    private(set) var pushFetches = 0
    var pushDelay: Duration = .zero
    func delayPush() { pushDelay = .seconds(10) }
    private(set) var replays = 0
    private(set) var receive: CloudSyncRemoteChangeHandler?
    private(set) var report: CloudSyncStatusHandler?
    private var staged: (base: SyncedDocument, remote: SyncedDocument, id: UUID?)?
    private(set) var applied: [CloudSyncAppliedMerge] = []

    func start(
        localDocument: SyncedDocument, receiveRemoteChanges: @escaping CloudSyncRemoteChangeHandler,
        reportStatus: @escaping CloudSyncStatusHandler
    ) async {
        starts.append(localDocument)
        receive = receiveRemoteChanges
        report = reportStatus
        await reportStatus(CloudSyncSnapshot(phase: .syncing))
    }

    func localDocumentDidSave(_ snapshot: CloudSyncLocalSnapshot) { saved.append(snapshot) }
    func fetchLatest() { latest += 1 }
    func fetchForPush() async throws {
        pushFetches += 1
        try await Task.sleep(for: pushDelay)
        await replayRemoteChanges(approving: nil)
    }
    func resolveConflict(_ reviewed: SyncConflict, choice: SyncConflictChoice, keeping: SyncRateChoice?) -> Bool {
        resolved.append(reviewed.recordID)
        return true
    }
    func approveCurrentAccount(localDocument: SyncedDocument) { approvals.append(localDocument) }

    /// `id` is the first sync's batch.
    func stage(base: SyncedDocument, remote: SyncedDocument, id: UUID? = nil) { staged = (base, remote, id) }

    func replayRemoteChanges(approving reviewID: UUID?) async {
        replays += 1
        guard let staged else { return }
        let merge = await receive?(staged.base, staged.remote, staged.id.map { FirstSyncBatch(id: $0, logoIDs: [], approvedReviewID: reviewID) }, nil)
        if let merge {
            applied.append(merge)
            self.staged = nil
        }
    }

    func stop() {
        stops += 1
        receive = nil
        report = nil
    }
}

@MainActor
@Suite("iCloud on the phone")
struct PhoneSyncTests {
    private static let now = Date(timeIntervalSince1970: 1_796_000_000)
    private static let entitlements: [String: Any] = [
        "com.apple.developer.icloud-container-environment": "Development",
        "com.apple.developer.icloud-services": ["CloudKit"],
        "com.apple.developer.icloud-container-identifiers": ["iCloud.studio.anguria.obolo"],
    ]

    private static func one(_ name: String, price: Decimal = 5) -> Subscription {
        Subscription(
            name: name, categoryID: Category.seeded[0].id, price: price, currency: "EUR", cycle: .monthly,
            createdAt: DocumentStore.storedDate(now)
        )
    }

    @MainActor
    private final class Setup {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let service = FakeSync()
        var made = 0
        var pushes = 0
        var library: PhoneLibrary!
        var sync: PhoneSync { library.sync! }
        var store: DocumentStore { DocumentStore(url: root.appending(path: DocumentStore.fileName)) }
        var deviceStore: DeviceStateStore { DeviceStateStore(url: root.appending(path: DeviceStateStore.fileName)) }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    private func setUp(
        _ subscriptions: [Subscription] = [one("Here")], isOn: Bool = false, entitlements: [String: Any]? = entitlements,
        in existing: Setup? = nil, load: Bool = true
    ) async throws -> Setup {
        let setup = existing ?? Setup()
        if existing == nil {
            var document = StoreDocument.initial()
            document.subscriptions = subscriptions
            try await setup.store.save(document)
            if isOn { try await setup.deviceStore.save(DeviceState(cloudSyncEnabled: true)) }
        }
        let sync = PhoneSync(
            environment: CloudEnvironment(entitlements: entitlements), deviceStore: setup.deviceStore,
            makeService: { [unowned setup] in
                setup.made += 1
                return setup.service
            },
            onStart: { [unowned setup] in setup.pushes += 1 }
        )
        setup.library = PhoneLibrary(
            store: setup.store, logos: PhoneLogoFiles(directory: setup.root.appending(path: "Icons", directoryHint: .isDirectory)),
            rateService: RatesStub([:], asOf: Self.now), defaults: UserDefaults(suiteName: UUID().uuidString)!, sync: sync
        ) { Self.now }
        guard load else { return setup }
        await setup.library.load()
        await sync.libraryDidLoad()
        await sync.settle()
        return setup
    }

    private func draft(_ setup: Setup, _ name: String) -> SubscriptionDraft {
        var draft = setup.library.newDraft()
        draft.name = name
        draft.priceText = "5"
        return draft
    }

    // MARK: Environment

    @Test("Only the signed environment's zone, with CloudKit and the Obolo container")
    func environment() {
        let right = CloudEnvironment(entitlements: Self.entitlements)
        #expect(right?.name == "Development" && right?.zone == "OboloPhoneDev" && CloudKitRecordCodec.zoneName == "OboloPhoneDev")
        #expect(right?.stateFileName == "cloud-sync-Development-OboloPhoneDev.json")
        var other = Self.entitlements
        other["com.apple.developer.icloud-container-environment"] = "Production"
        #expect(CloudEnvironment(entitlements: other) == nil)
        let production = CloudEnvironment(entitlements: other, zone: "OboloData")
        #expect(production?.stateFileName == "cloud-sync-Production-OboloData.json")
        #expect(production?.deviceFileName != right?.deviceFileName)
        #expect(CloudEnvironment(entitlements: other, zone: "OboloValidation38") == nil)
        other["com.apple.developer.icloud-services"] = []
        #expect(CloudEnvironment(entitlements: other, zone: "OboloData") == nil)
        other = Self.entitlements
        other["com.apple.developer.icloud-container-environment"] = nil
        #expect(CloudEnvironment(entitlements: other) == nil && CloudEnvironment(entitlements: nil) == nil)
        other = Self.entitlements
        other["com.apple.developer.icloud-container-identifiers"] = ["iCloud.other"]
        #expect(CloudEnvironment(entitlements: other) == nil)
        for zone in ["OboloData", "OboloValidation38"] { #expect(CloudEnvironment(entitlements: Self.entitlements, zone: zone) == nil) }
        #expect(CloudKitRecordCodec.syncRecordID(for: CKRecord.ID(recordName: "preferences", zoneID: CKRecordZone.ID(zoneName: "OboloData"))) == nil)
    }

    @Test("Entitlements are read out of a signature, and out of nothing else")
    func signature() throws {
        func big(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        func little(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let plist = try PropertyListSerialization.data(fromPropertyList: ["key": "Development"], format: .xml, options: 0)
        var blob = big(0xFADE_7171)
        blob.append(big(UInt32(plist.count + 8)))
        blob.append(plist)
        var signature = big(0xFADE_0CC0)
        for value in [UInt32(20 + blob.count), 1, 5, 20] { signature.append(big(value)) }
        signature.append(blob)
        var file = Data()
        for value in [UInt32(0xFEED_FACF), 0, 0, 2, 1, 16, 0, 0] { file.append(little(value)) }
        // The signature, 16 bytes of command after the header.
        for value in [UInt32(0x1D), 16, 48, UInt32(signature.count)] { file.append(little(value)) }
        file.append(signature)
        #expect(SignedEntitlements.read(file)?["key"] as? String == "Development")
        #expect(SignedEntitlements.read(Data()) == nil && SignedEntitlements.read(file.prefix(60)) == nil && SignedEntitlements.read(plist) == nil)
    }

    @Test("A build of any other environment doesn't start, even where sync was on")
    func refused() async throws {
        let setup = try await setUp(isOn: true, entitlements: nil)
        #expect(setup.made == 0 && setup.pushes == 0 && setup.sync.status.phase == .failed)
        await setup.sync.retry()
        #expect(setup.made == 0)
        let off = try await setUp(entitlements: nil)
        await off.sync.turnOn()
        #expect(off.made == 0 && !off.sync.isOn && off.library.keptBackups.isEmpty)
    }

    // MARK: Off and on

    @Test("Off, nothing is made, asked or told")
    func off() async throws {
        let setup = try await setUp()
        try await setup.library.save(draft(setup, "More"))
        try await setup.library.setDefaultReminderLead(7)
        await setup.sync.settle()
        #expect(setup.made == 0 && setup.pushes == 0 && !setup.sync.isOn && setup.sync.status == .disabled)
        #expect(await setup.service.starts.isEmpty)
        #expect(setup.library.keptBackups.isEmpty)
    }

    @Test("On, a backup comes first; it goes on at the next launch, and off stays off")
    func on() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let backup = try #require(setup.sync.backup)
        #expect(try DocumentStore.decode(Data(contentsOf: backup.url)).subscriptions == setup.library.document.subscriptions)
        #expect(await setup.service.starts == [SyncedDocument(document: setup.library.document)])
        #expect(setup.sync.isOn && setup.pushes == 1)
        _ = try await setUp(in: setup)
        #expect(setup.sync.isOn)
        #expect(await setup.service.starts.count == 2)
        await setup.sync.turnOff()
        await setup.sync.settle()
        #expect(!setup.sync.isOn && setup.sync.status == .disabled)
        #expect(await setup.service.stops >= 1)
        _ = try await setUp(in: setup)
        #expect(!setup.sync.isOn)
        #expect(await setup.service.starts.count == 2)
    }

    @Test("Empty Home counts only a working sync and loads the Mac library after opt-in")
    func emptyHome() async throws {
        let setup = try await setUp([])
        let sync = setup.sync
        #expect(sync.setupStep == .off)
        await sync.turnOn()
        await sync.settle()
        #expect(sync.backup != nil && sync.setupStep == .syncing)
        let report = try #require(await setup.service.report)
        await report(CloudSyncSnapshot(phase: .paused))
        #expect(sync.setupStep == .retry)
        await report(CloudSyncSnapshot(phase: .paused, requiresAccountApproval: true))
        #expect(sync.setupStep == .review)
        let base = SyncedDocument(document: setup.library.document)
        var remote = base
        let plan = Self.one("From Mac")
        remote.subscriptions = [SyncedSubscription(plan)]
        await setup.service.stage(base: base, remote: remote, id: UUID())
        await setup.service.replayRemoteChanges(approving: nil)
        await report(CloudSyncSnapshot(phase: .current, lastSuccessfulSyncAt: Self.now))
        #expect(sync.setupStep == .on && sync.review == nil)
        #expect(try await setup.store.load().subscriptions.map(\.id) == [plan.id])
        #expect(!setup.library.canFetchLogos)
        await sync.turnOff()
        #expect(sync.setupStep == .off)
    }

    @Test("Without a backup nothing starts")
    func noBackup() async throws {
        let setup = try await setUp()
        try Data().write(to: setup.root.appending(path: AppPaths.cloudSyncBackupsDirectoryName))
        await setup.sync.turnOn()
        #expect(!setup.sync.isOn && setup.made == 0 && setup.sync.localError != nil && setup.sync.status.phase == .failed)
        #expect(try await setup.deviceStore.load().cloudSyncEnabled == false)
    }

    @Test("Settings of this phone that can't be read keep it off")
    func unreadableDevice() async throws {
        let setup = Setup()
        try await setup.store.save(.initial())
        try Data("{".utf8).write(to: setup.deviceStore.url)
        _ = try await setUp(in: setup)
        await setup.sync.turnOn()
        #expect(!setup.sync.isOn && setup.made == 0)
        #expect(try Data(contentsOf: setup.deviceStore.url) == Data("{".utf8))
    }

    // MARK: Edits

    @Test("Every write is told, in the order it reached the disk")
    func writes() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        let library = setup.library!
        let saved = try await library.save(draft(setup, "New"))
        try await library.setRate(2, for: "USD")
        try await library.renameCategory(Category.seeded[0].id, to: "Renamed")
        try await library.setDefaultReminderLead(7)
        try await library.delete(saved.id)
        await setup.sync.settle()
        let told = await setup.service.saved
        #expect(told.map { $0.document.subscriptions.count } == [2, 2, 2, 2, 1])
        #expect(told[1].document.manualRates["USD"]?.value == 2)
        #expect(told[2].document.categories.contains { $0.name == "Renamed" })
        #expect(told[3].document.preferences.defaultReminderLeadDays == 7)
        #expect(told.allSatisfy { $0.remoteRevision == 0 })
    }

    @Test("What stays on the phone is in no projection")
    func local() async throws {
        let setup = try await setUp()
        let before = SyncedDocument(document: setup.library.document)
        try await setup.library.setAppearance(.light)
        try await setup.library.setNotificationsEnabled(false)
        try await setup.library.setNotificationTime(DateComponents(hour: 20, minute: 0))
        try await setup.library.setAutoUpdateRates(false)
        #expect(SyncedDocument(document: setup.library.document) == before)
    }

    @Test("A restore is an edit like any other")
    func restored() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        var backup = StoreDocument.initial()
        backup.subscriptions = [Self.one("From a backup"), Self.one("Another")]
        try await setup.library.restore(DocumentStore.encode(backup))
        await setup.sync.settle()
        #expect(await setup.service.saved.last?.document.subscriptions.count == 2)
    }

    @Test("A library that couldn't be read at launch, once restored, syncs where sync was on")
    func restoredAfterDamage() async throws {
        let setup = Setup()
        try FileManager.default.createDirectory(at: setup.root, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: setup.store.url)
        try await setup.deviceStore.save(DeviceState(cloudSyncEnabled: true))
        let sync = PhoneSync(
            environment: CloudEnvironment(entitlements: Self.entitlements), deviceStore: setup.deviceStore,
            makeService: { [unowned setup] in setup.service }
        )
        setup.library = PhoneLibrary(
            store: setup.store, logos: PhoneLogoFiles(directory: setup.root.appending(path: "Icons", directoryHint: .isDirectory)),
            rateService: RatesStub([:], asOf: Self.now), defaults: UserDefaults(suiteName: UUID().uuidString)!, sync: sync
        ) { Self.now }
        // As at launch: a library that can't be read doesn't tell sync it is there.
        await setup.library.load()
        #expect(setup.library.loadError != nil && !sync.isOn)
        var backup = StoreDocument.initial()
        backup.subscriptions = [Self.one("From a backup")]
        try await setup.library.restore(DocumentStore.encode(backup))
        await sync.settle()
        #expect(sync.isOn && sync.localError == nil)
        #expect(await setup.service.starts.last?.subscriptions.count == 1)
    }

    // MARK: Merges

    @Test("A merge goes into the library and to the disk, and later edits carry its revision")
    func merges() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let base = SyncedDocument(document: setup.library.document)
        var remote = setup.library.document
        let other = Self.one("From the Mac")
        remote.upsert(other)
        remote.settings.defaultReminderLeadDays = 14
        var scheduled = 0
        setup.library.didApply = { scheduled += 1 }
        let receive = try #require(await setup.service.receive)
        let merge = await receive(base, SyncedDocument(document: remote), nil, nil)
        #expect(merge?.remoteRevision == 1)
        #expect(setup.library.document.subscription(id: other.id) != nil && setup.library.document.settings.defaultReminderLeadDays == 14)
        #expect(try await setup.store.load() == setup.library.document)
        // Reminders, which follow the library.
        #expect(scheduled > 0)
        // It isn't told back, and the next edit is after it.
        #expect(await setup.service.saved.isEmpty)
        try await setup.library.delete(other.id)
        await setup.sync.settle()
        #expect(await setup.service.saved.map(\.remoteRevision) == [1])
    }

    @Test("A merge waits for a write, and a save waits for a merge: both are kept")
    func together() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let base = SyncedDocument(document: setup.library.document)
        var remote = setup.library.document
        let other = Self.one("From the Mac")
        remote.upsert(other)
        let far = SyncedDocument(document: remote)
        let receive = try #require(await setup.service.receive)
        async let merged = receive(base, far, nil, nil)
        let library = setup.library!
        let first = Task { try await library.setRate(2, for: "USD") }
        let second = Task { try await library.setRate(3, for: "GBP") }
        _ = await merged
        _ = try await (first.value, second.value)
        await setup.sync.settle()
        let document = try await setup.store.load()
        #expect(document.subscription(id: other.id) != nil)
        #expect(document.rates.rates["USD"]?.value == 2 && document.rates.rates["GBP"]?.value == 3)
        // The last that is told has everything.
        let last = try #require(await setup.service.saved.last)
        #expect(last.document == SyncedDocument(document: document) || last.remoteRevision == 0)
    }

    @Test("A website edit keeps a newer Mac icon, even when the new site returns a logo",
          arguments: [Icon.letter(.rose), .emoji("🌙"), .symbol("star"), .initial], [false, true])
    func concurrentIcon(icon: Icon, found: Bool) async throws {
        var original = Self.one("Plan")
        original.website = "old.com"
        if icon == .initial { original.icon = .letter(.blue) }
        let setup = try await setUp([original], isOn: true)
        let library = try #require(setup.library)
        var edit = library.editDraft(original)
        edit.websiteText = "new.com"
        let base = SyncedDocument(document: library.document)
        var remote = base
        remote.subscriptions[0].icon = icon
        let receive = try #require(await setup.service.receive)
        _ = await receive(base, remote, nil, nil)
        #expect(library.subscription(original.id)?.icon == icon)

        let logo = FormLogo.Found(domain: "new.com", logo: PhoneLogoTests.png(64), dark: nil)
        let saved = try await library.save(edit, replacing: original, logo: found ? logo : nil)
        #expect(await !library.applyFormLogo(logo, to: saved, from: edit, replacing: original))
        #expect(saved.icon == icon && saved.website == "new.com")
        #expect(!library.logos.has(PhoneLogoFiles.filename(for: original.id)))
        #expect(try await setup.store.load().subscription(id: original.id)?.icon == icon)
        await setup.sync.settle()
        #expect(await setup.service.saved.last?.document.subscriptions.first?.icon == icon)
    }

    @Test("An explicit iPhone icon change still wins when the Mac changes the icon too")
    func editedIcon() async throws {
        let original = Self.one("Plan")
        let setup = try await setUp([original], isOn: true)
        let library = try #require(setup.library)
        var edit = library.editDraft(original)
        edit.icon = .letter(.blue)
        edit.websiteText = "new.com"
        let base = SyncedDocument(document: library.document)
        var remote = base
        remote.subscriptions[0].icon = .letter(.rose)
        let receive = try #require(await setup.service.receive)
        _ = await receive(base, remote, nil, nil)
        #expect(library.subscription(original.id)?.icon == .letter(.rose))
        let saved = try await library.save(edit, replacing: original)
        #expect(saved.icon == .letter(.blue))
    }

    @Test("A website edit preserves a Mac upload, even under the same filename", arguments: [false, true])
    func concurrentImage(replacingImage: Bool) async throws {
        var original = Self.one("Plan")
        original.website = "old.com"
        let filename = PhoneLogoFiles.filename(for: original.id)
        if replacingImage { original.icon = .image(filename) }
        let setup = try await setUp([original], isOn: true)
        let library = try #require(setup.library)
        library.setFetchLogos(false)
        let store = LogoStore(directory: library.logos.directory)
        if replacingImage { try store.storeArrived(imageData: PhoneLogoTests.png(80), for: original.id) }
        let version = library.syncedLogoVersion(for: original.id)
        var edit = library.editDraft(original)
        edit.websiteText = "new.com"
        let base = SyncedDocument(document: library.document)
        var remote = base
        remote.subscriptions[0].icon = .image(filename)
        let receive = try #require(await setup.service.receive)
        _ = await receive(base, remote, nil, nil)
        let uploaded = PhoneLogoTests.png(96)
        try store.storeArrived(imageData: uploaded, for: original.id)
        let logo = FormLogo.Found(domain: "new.com", logo: PhoneLogoTests.png(64), dark: nil, syncedVersion: version)
        let saved = try await library.save(edit, replacing: original, logo: logo)
        #expect(await !library.applyFormLogo(logo, to: saved, from: edit, replacing: original))
        #expect(saved.icon == .image(filename) && saved.website == "new.com")
        #expect(try store.containsArrivedImage(uploaded, for: original.id))

        // A fresh editor can still replace the image.
        let form = FormLogo(fetcher: library.logoFetcher, original: saved, syncedVersion: library.syncedLogoVersion(for: saved.id))
        let reopened = library.editDraft(saved)
        form.seed(logo.logo, dark: nil, for: logo.domain, draft: reopened)
        try await library.save(reopened, replacing: saved, logo: form.logo(for: reopened))
        #expect(try store.containsArrivedImage(logo.logo, for: original.id))
    }

    @Test("An open form keeps its draft, and saves over the newest library by its own rules")
    func openForm() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let original = setup.library.document.subscriptions[0]
        var edit = setup.library.editDraft(original)
        edit.name = "Edited here"
        let base = SyncedDocument(document: setup.library.document)
        // Another row changes meanwhile: the save goes on.
        var remote = setup.library.document
        let other = Self.one("From the Mac")
        remote.upsert(other)
        let receive = try #require(await setup.service.receive)
        _ = await receive(base, SyncedDocument(document: remote), nil, nil)
        _ = try await setup.library.save(edit, replacing: original)
        #expect(setup.library.document.subscription(id: original.id)?.name == "Edited here" && setup.library.document.subscription(id: other.id) != nil)
        // The same row changes meanwhile: the form is told, as ever.
        let again = try #require(setup.library.document.subscription(id: original.id))
        let next = SyncedDocument(document: setup.library.document)
        remote = setup.library.document
        var changed = again
        changed.price = 9
        remote.upsert(changed)
        _ = await receive(next, SyncedDocument(document: remote), nil, nil)
        await #expect(throws: (any Error).self) { try await setup.library.save(setup.library.editDraft(again), replacing: again) }
    }

    @Test("What the phone can't save is asked for again after the next save that works")
    func refusedAndReplayed() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let base = SyncedDocument(document: setup.library.document)
        var remote = setup.library.document
        let other = Self.one("From the Mac")
        remote.upsert(other)
        await setup.service.stage(base: base, remote: SyncedDocument(document: remote))
        // The folder can't be written.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: setup.root.path(percentEncoded: false))
        await setup.service.replayRemoteChanges(approving: nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: setup.root.path(percentEncoded: false))
        #expect(setup.sync.remoteError != nil && setup.library.document.subscription(id: other.id) == nil)
        #expect(SyncWords.needsAttention(setup.sync.status, remoteError: setup.sync.remoteError))
        try await setup.library.setDefaultReminderLead(3)
        await setup.sync.settle()
        #expect(await setup.service.replays == 2)
        #expect(setup.sync.remoteError == nil && setup.library.document.subscription(id: other.id) != nil)
        #expect(setup.library.document.settings.defaultReminderLeadDays == 3)
        // Once only.
        try await setup.library.setDefaultReminderLead(1)
        await setup.sync.settle()
        #expect(await setup.service.replays == 2)
    }

    @Test("A merge from a newer Obolo is refused, and nothing asks for it again")
    func newer() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let before = setup.library.document
        var remote = SyncedDocument(document: before)
        remote.schemaVersion = SyncedDocument.currentSchemaVersion + 1
        let receive = try #require(await setup.service.receive)
        #expect(await receive(SyncedDocument(document: before), remote, nil, nil) == nil)
        #expect(setup.sync.remoteError?.contains("Update Obolo") == true && setup.library.document == before)
        try await setup.library.setDefaultReminderLead(3)
        await setup.sync.settle()
        #expect(await setup.service.replays == 0)
    }

    // MARK: The first sync

    @Test("Both sides with subscriptions ask first; a change on either side asks again")
    func review() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        var remote = StoreDocument.initial()
        let other = Self.one("From the Mac")
        remote.upsert(other)
        let base = SyncedDocument(document: .initial()), id = UUID()
        await setup.service.stage(base: base, remote: SyncedDocument(document: remote), id: id)
        await setup.service.replayRemoteChanges(approving: nil)
        let first = try #require(setup.sync.review)
        #expect(setup.library.document.subscription(id: other.id) == nil)
        #expect(SyncWords.status(setup.sync.status, hasReview: true, remoteError: nil) == "Waiting for review")
        _ = try await setup.library.save(draft(setup, "Meanwhile"))
        await setup.sync.confirm(first)
        let second = try #require(setup.sync.review)
        #expect(second.id != first.id && setup.library.document.subscription(id: other.id) == nil)
        await setup.sync.confirm(second)
        #expect(setup.sync.review == nil && setup.library.document.subscription(id: other.id) != nil)
        #expect(setup.library.document.subscriptions.count == 3)
    }

    @Test("Cancel turns it off and changes nothing, and what comes after is of no session")
    func cancelled() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let receive = try #require(await setup.service.receive), report = try #require(await setup.service.report)
        var remote = StoreDocument.initial()
        remote.upsert(Self.one("From the Mac"))
        let before = setup.library.document, base = SyncedDocument(document: .initial())
        let far = SyncedDocument(document: remote)
        #expect(await receive(base, far, FirstSyncBatch(id: UUID(), logoIDs: []), nil) == nil)
        await setup.sync.cancel(try #require(setup.sync.review))
        #expect(!setup.sync.isOn && setup.sync.review == nil)
        #expect(await receive(base, far, nil, nil) == nil)
        await report(CloudSyncSnapshot(phase: .current))
        #expect(setup.sync.status == .disabled && setup.library.document == before)
        #expect(try await setup.store.load() == before)
        #expect(try await setup.deviceStore.load().cloudSyncEnabled == false)
    }

    // MARK: Conflicts and accounts

    @Test("Another account goes on only after another backup; only a listed conflict is decided")
    func accountAndConflicts() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let report = try #require(await setup.service.report)
        await report(CloudSyncSnapshot(phase: .paused, requiresAccountApproval: true))
        #expect(SyncWords.stopped(setup.sync.status, isOn: true, remoteError: nil)?.button == "Continue")
        await setup.sync.approveAccount()
        await setup.sync.settle()
        #expect(setup.library.keptBackups.count == 2)
        #expect(await setup.service.approvals == [SyncedDocument(document: setup.library.document)])
        let id = SyncRecordID.subscription(UUID())
        let conflict = SyncConflict(recordID: id, base: nil, local: nil, remote: nil)
        await report(CloudSyncSnapshot(phase: .current, conflicts: [conflict]))
        await setup.sync.resolve(SyncConflict(recordID: .preferences, base: nil, local: nil, remote: nil), .local)
        // One no longer as it was on screen.
        await setup.sync.resolve(SyncConflict(recordID: id, base: nil, local: nil, remote: .manualRate(currency: "CHF", rate: SyncedManualRate(value: 1, updatedAt: .distantPast))), .remote)
        await setup.sync.resolve(conflict, .remote)
        #expect(await setup.service.resolved == [id])
    }

    @Test("Try Again starts over from what is on disk")
    func retried() async throws {
        let setup = try await setUp()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let report = try #require(await setup.service.report)
        await report(CloudSyncSnapshot(phase: .failed, message: "No connection"))
        #expect(SyncWords.stopped(setup.sync.status, isOn: true, remoteError: nil)?.button == "Try Again")
        await setup.sync.retry()
        await setup.sync.settle()
        #expect(await setup.service.starts.count == 2)
        #expect(setup.sync.status.phase == .syncing)
    }

    @Test("Both versions of a conflict, from the records: what matters, and what differs")
    func conflictRows() throws {
        let locale = Locale(identifier: "en_GB"), calendar = Calendar(identifier: .gregorian)
        var document = StoreDocument.initial()
        document.categories = Category.seeded
        let local = Self.one("Netflix", price: 18)
        var remote = local
        remote.price = 14
        remote.notes = "Shared"
        let conflict = SyncConflict(
            recordID: .subscription(local.id), base: nil, local: .subscription(SyncedSubscription(local)), remote: .subscription(SyncedSubscription(remote))
        )
        let rows = SyncWords.rows(conflict, document: document, calendar: calendar, locale: locale)
        #expect(rows.map(\.label) == ["Price", "First payment", "Category", "Notes"])
        #expect(rows.map(\.differs) == [true, false, false, true])
        #expect(rows[3].local == "–" && rows[3].remote == "Shared" && rows[2].local == Category.seeded[0].name)
        var deleted = conflict
        deleted.remote = nil
        #expect(SyncWords.rows(deleted, document: document, calendar: calendar, locale: locale).isEmpty)
        #expect(SyncWords.title(deleted.local) == "Netflix" && SyncWords.title(nil) == "Deleted item")
    }

    @Test("A rate in a conflict says which currency it is in, so the same number in two currencies differs")
    func rateConflictRows() {
        let locale = Locale(identifier: "en_GB")
        let euros = SyncRecord.manualRate(currency: "CHF", rate: SyncedManualRate(value: 1, updatedAt: .distantPast, base: "EUR"))
        let dollars = SyncRecord.manualRate(currency: "CHF", rate: SyncedManualRate(value: 1, updatedAt: .distantPast, base: "USD"))
        let conflict = SyncConflict(recordID: .manualRate("CHF"), base: nil, local: euros, remote: dollars)
        let rows = SyncWords.rows(conflict, document: StoreDocument.initial(), calendar: Calendar(identifier: .gregorian), locale: locale)
        #expect(rows.map(\.local) == ["1 EUR"] && rows.map(\.remote) == ["1 USD"] && rows.map(\.differs) == [true])
        #expect(SyncedManualRate(value: Decimal(string: "1.25")!, updatedAt: .distantPast, base: "USD").text(for: "chf", locale: locale) == "1 CHF = 1.25 USD")
    }

    // MARK: Logos

    @Test("A logo from iCloud goes to the phone's files; the one already there stays")
    func logos() async throws {
        let setup = try await setUp()
        let library = setup.library!, id = library.document.subscriptions[0].id
        let store = LogoStore(directory: library.logos.directory)
        let png = try #require(Self.png(0.2)), other = try #require(Self.png(0.9))
        #expect(try store.storeArrived(imageData: png, for: id))
        #expect(library.logos.has(LogoStore.filename(for: id)))
        library.logos.storeDark(other, besideLogo: LogoStore.filename(for: id))
        #expect(try !store.storeArrived(imageData: png, for: id))
        #expect(library.logos.hasDark(besideLogo: LogoStore.filename(for: id)))
        #expect(try store.storeArrived(imageData: other, for: id))
        #expect(!library.logos.hasDark(besideLogo: LogoStore.filename(for: id)))
        #expect(throws: LogoStore.StoreError.self) { try store.storeArrived(imageData: Data("no".utf8), for: id) }
        store.delete(filename: LogoStore.filename(for: id))
        #expect(!library.logos.has(LogoStore.filename(for: id)))
    }

    private static func png(_ gray: CGFloat) -> Data? {
        let context = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context?.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        guard let image = context?.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: Trace

    @Test("The trace has no names, amounts, currencies or whole ids, and stays small")
    func trace() throws {
        let id = UUID().uuidString.lowercased()
        #expect(CloudSyncTrace.id("subscription:\(id)") == "subscription:\(id.prefix(4))")
        #expect(CloudSyncTrace.id("manual-rate:USD") == "manual-rate" && CloudSyncTrace.id("preferences") == "preferences")
        #expect(CloudSyncTrace.id("somebody@example.com") == "other" && CloudSyncTrace.id("future:secret") == "other")
        #expect(CloudSyncTrace.ids((0..<30).map { _ in "subscription:\(id)" }).hasPrefix("30["))
        #expect(CloudSyncTrace.error(CKError(.zoneBusy)) == "CK\(CKError.Code.zoneBusy.rawValue)")
        #expect(CloudSyncTrace.zone(CKRecordZone.ID(zoneName: "Private name")) == "other-zone")
        let trace = CloudSyncTrace()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: CloudSyncTrace.fileName)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        // Nowhere to write: nothing happens.
        trace.log("before")
        trace.use(file)
        for number in 0..<60 { trace.log("\(number) " + String(repeating: "x", count: 10_000)) }
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.utf8.count <= CloudSyncTrace.limit && text.contains("59 x") && !text.contains(" 0 x") && !text.contains("before"))
        #expect(text.hasPrefix("20"))
        let copy = try trace.copyForExport()
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(try String(contentsOf: copy, encoding: .utf8) == text)
    }

    @Test("A cold push loads the opted-in library, applies the change, and waits for reminders")
    func coldPush() async throws {
        let setup = try await setUp([], isOn: true, load: false)
        let reminders = PhoneReminders(center: NoReminderCenter(), delay: .milliseconds(10))
        var scheduled: [Subscription.ID] = []
        let library = try #require(setup.library)
        library.didApply = { [weak library] in
            reminders.reschedule {
                scheduled = library?.document.subscriptions.map(\.id) ?? []
                return library?.ledger
            }
        }
        let base = SyncedDocument(document: try await setup.store.load())
        var remote = base
        let fromMac = Self.one("From Mac")
        remote.subscriptions = [SyncedSubscription(fromMac)]
        await setup.service.stage(base: base, remote: remote)
        #expect(await setup.sync.receivePush(reminders: reminders) == .newData)
        #expect(try await setup.store.load().subscriptions.map(\.id) == [fromMac.id])
        library.readLogoPreference()
        #expect(!library.canFetchLogos)
        #expect(scheduled == [fromMac.id])
        #expect(await setup.sync.receivePush(reminders: reminders) == .noData)
        #expect(await setup.service.pushFetches == 2)
        #expect(setup.made == 1)
    }

    @Test("A stale push respects opt-out and account approval, and a slow fetch has a deadline")
    func pushGuards() async throws {
        let setup = try await setUp([], load: false)
        let reminders = PhoneReminders(center: NoReminderCenter())
        #expect(await setup.sync.receivePush(reminders: reminders) == .noData)
        #expect(!setup.library.isLoaded && setup.made == 0)
        await setup.library.load()
        await setup.sync.libraryDidLoad()
        await setup.sync.turnOn()
        await setup.sync.settle()
        let report = try #require(await setup.service.report)
        await report(CloudSyncSnapshot(phase: .paused, requiresAccountApproval: true))
        #expect(await setup.sync.receivePush(reminders: reminders) == .noData)
        #expect(await setup.service.pushFetches == 0)
        await report(CloudSyncSnapshot(phase: .current))
        await setup.service.delayPush()
        #expect(await setup.sync.receivePush(reminders: reminders, limit: .milliseconds(100)) == .failed)
        #expect(await setup.service.pushFetches == 1)
        await setup.sync.turnOff()
        #expect(await setup.sync.receivePush(reminders: reminders) == .noData)
        #expect(await setup.service.pushFetches == 1)
    }

    @Test("Coming forward looks once more only while sync is on")
    func active() async throws {
        let setup = try await setUp()
        setup.sync.appBecameActive()
        try await Task.sleep(for: .milliseconds(30))
        #expect(setup.made == 0)
        await setup.sync.turnOn()
        await setup.sync.settle()
        setup.sync.appBecameActive()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await setup.service.latest == 1)
        let report = try #require(await setup.service.report)
        await report(CloudSyncSnapshot(phase: .paused, requiresAccountApproval: true))
        setup.sync.appBecameActive()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await setup.service.latest == 1)
    }
}
