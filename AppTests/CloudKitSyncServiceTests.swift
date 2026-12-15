import CloudKit
import Foundation
import OboloCore
import Testing

@Suite("CloudKit sync adapter")
struct CloudKitSyncServiceTests {
    @Test("The Mac sync codec accepts records only from its own zone")
    func zoneIdentity() {
        #if OBOLO_SYNC_VALIDATION && OBOLO_VALIDATION_5B
        let expectedZone = "OboloValidation5b"
        let unrelatedZone = "OboloData"
        #elseif OBOLO_SYNC_VALIDATION
        let expectedZone = "OboloValidation38"
        let unrelatedZone = "OboloData"
        #else
        let expectedZone = "OboloData"
        let unrelatedZone = "OboloValidation38"
        #endif
        let recordID = CloudKitRecordCodec.recordID(for: .preferences)
        #expect(recordID.zoneID.zoneName == expectedZone)
        #expect(CloudKitRecordCodec.syncRecordID(for: CKRecord.ID(
            recordName: recordID.recordName,
            zoneID: CKRecordZone.ID(zoneName: unrelatedZone)
        )) == nil)
    }

    @Test("CloudKit record names round-trip every sync identity")
    func recordIdentitiesRoundTrip() {
        let values: [SyncRecordID] = [
            .subscription(UUID()),
            .category(UUID()),
            .preferences,
            .manualRate("usd")
        ]

        for value in values {
            let recordID = CloudKitRecordCodec.recordID(for: value)
            #expect(CloudKitRecordCodec.syncRecordID(for: recordID) == normalized(value))
        }
        #expect(CloudKitRecordCodec.syncRecordID(for: CKRecord.ID(
            recordName: "subscription:../../file",
            zoneID: CloudKitRecordCodec.zoneID
        )) == nil)
    }

    @Test("A subscription record keeps its payload and icon asset")
    func subscriptionRecordRoundTrip() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let subscriptionID = UUID()
        let filename = "\(subscriptionID.uuidString).png"
        let iconData = Data([137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try iconData.write(to: directory.appending(path: filename))
        let value = SyncRecord.subscription(SyncedSubscription(Subscription(
            id: subscriptionID,
            name: "Cloud plan",
            icon: .image(filename),
            categoryID: Category.fallbackID,
            price: 3,
            currency: "EUR",
            cycle: .monthly
        )))

        let cloudRecord = try CloudKitRecordCodec.makeRecord(
            for: value,
            systemFields: nil,
            iconsDirectory: directory
        )
        let result = try CloudKitRecordCodec.decode(cloudRecord)

        #expect(result.record == value)
        #expect(result.iconData == iconData)
        #expect(cloudRecord.recordType == "OBSubscription")
    }

    @Test("An icon filename must belong to its subscription")
    func iconFilenameMustMatchSubscription() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let subscriptionID = UUID()
        let otherFilename = "\(UUID().uuidString).png"
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(
            to: directory.appending(path: otherFilename)
        )
        let value = SyncRecord.subscription(SyncedSubscription(Subscription(
            id: subscriptionID,
            name: "Cloud plan",
            icon: .image(otherFilename),
            categoryID: Category.fallbackID,
            price: 3,
            currency: "EUR",
            cycle: .monthly
        )))

        let record = try CloudKitRecordCodec.makeRecord(
            for: value,
            systemFields: nil,
            iconsDirectory: directory
        )

        #expect(record[CloudKitRecordCodec.iconAssetKey] == nil)
        #expect(try CloudKitRecordCodec.decode(record).iconData == nil)
    }

    @Test("Icon fingerprints detect replacement and reject a symbolic link")
    func iconFingerprintsDetectReplacement() throws {
        let root = temporaryDirectory()
        let directory = root.appending(path: "Icons", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let subscriptionID = UUID()
        let filename = "\(subscriptionID.uuidString).png"
        let subscription = SyncedSubscription(Subscription(
            id: subscriptionID,
            name: "Cloud plan",
            icon: .image(filename),
            categoryID: Category.fallbackID,
            price: 3,
            currency: "EUR",
            cycle: .monthly
        ))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let iconURL = directory.appending(path: filename)
        try Data([1, 2, 3]).write(to: iconURL)
        let first = CloudKitRecordCodec.iconFingerprint(for: subscription, in: directory)
        try Data([4, 5, 6]).write(to: iconURL)
        let second = CloudKitRecordCodec.iconFingerprint(for: subscription, in: directory)

        #expect(first != second)

        let target = root.appending(path: "outside.png")
        try Data([7, 8, 9]).write(to: target)
        try FileManager.default.removeItem(at: iconURL)
        try FileManager.default.createSymbolicLink(at: iconURL, withDestinationURL: target)

        #expect(CloudKitRecordCodec.iconAssetURL(for: subscription, in: directory) == nil)
        #expect(
            CloudKitRecordCodec.iconFingerprint(for: subscription, in: directory) == "missing"
        )
    }

    @Test("Stored system fields keep the CloudKit record identity")
    func systemFieldsRoundTrip() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let value = SyncRecord.manualRate(
            currency: "USD",
            rate: SyncedManualRate(value: 0.9, updatedAt: .distantPast)
        )
        let first = try CloudKitRecordCodec.makeRecord(
            for: value,
            systemFields: nil,
            iconsDirectory: directory
        )

        let second = try CloudKitRecordCodec.makeRecord(
            for: value,
            systemFields: CloudKitRecordCodec.systemFields(for: first),
            iconsDirectory: directory
        )

        #expect(second.recordID == first.recordID)
        #expect(second.recordType == first.recordType)
        #expect(try CloudKitRecordCodec.decode(second).record == value)
    }

    @Test("The durable queue keeps the newest change for each record")
    func durableQueueCoalescesChanges() {
        let original = syncedSubscription(name: "Original")
        let updated = syncedSubscription(id: original.id, name: "Updated")
        var state = CloudSyncStateFile(baseDocument: emptyDocument())

        state.enqueue(SyncChangeSet(changes: [
            .save(.subscription(original)),
            .delete(.subscription(original.id)),
            .save(.subscription(updated))
        ]))

        let expected = SyncChange.save(.subscription(updated))
        #expect(state.pendingChanges == [expected])
        state.removePendingChange(for: original.idRecord, when: .delete(.subscription(original.id)))
        #expect(state.pendingChanges == [expected])
        state.removePendingChange(for: original.idRecord, when: expected)
        #expect(state.pendingChanges.isEmpty)
    }

    @Test("A newer edit that comes in while a choice applies stays for review, and the choice doesn't go to iCloud over it")
    func settleKeepsNewerEdit() {
        let day = Date(timeIntervalSince1970: 1_796_000_000)
        func rate(_ value: Decimal) -> SyncRecord { .manualRate(currency: "CHF", rate: SyncedManualRate(value: value, updatedAt: day, base: "USD")) }
        let chosen = SyncConflict(recordID: .manualRate("CHF"), base: nil, local: rate(1), remote: rate(Decimal(string: "1.10")!))
        let newer = SyncConflict(recordID: .manualRate("CHF"), base: nil, local: rate(1), remote: rate(Decimal(string: "1.30")!))
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.conflicts = [newer]
        var applied = emptyDocument()
        applied.manualRates["CHF"] = SyncedManualRate(value: Decimal(string: "1.10")!, updatedAt: day, base: "USD")
        let result = SyncMergeResult(
            document: applied, conflicts: [], changesForLocalStore: SyncChangeSet(changes: []),
            changesForRemoteStore: SyncChangeSet(changes: [.save(rate(Decimal(string: "1.10")!))])
        )

        state.settle(
            chosen, receipt: CloudConflictChoiceReceipt(id: UUID(), recordID: chosen.recordID, merge: result),
            library: applied, cloudChanges: [.save(rate(Decimal(string: "1.10")!))]
        )

        // Still to decide, against what this device has now.
        #expect(state.conflicts.map(\.remote) == [rate(Decimal(string: "1.30")!)])
        #expect(state.conflicts.first?.local == applied.recordMap[.manualRate("CHF")])
        #expect(state.pendingChanges.isEmpty)
    }

    @Test("Settling one conflict reads this device's side of the others from the library again")
    func settleRefreshesOtherConflicts() {
        let day = Date(timeIntervalSince1970: 1_796_000_000)
        let usd = SyncConflict(
            recordID: .manualRate("USD"), base: nil, local: nil,
            remote: .manualRate(currency: "USD", rate: SyncedManualRate(value: Decimal(string: "0.80")!, updatedAt: day))
        )
        let pound = SyncedManualRate(value: Decimal(string: "1.20")!, updatedAt: day, base: "EUR")
        let gbp = SyncConflict(
            recordID: .manualRate("GBP"), base: nil, local: nil,
            remote: .manualRate(currency: "GBP", rate: SyncedManualRate(value: 2, updatedAt: day, base: "USD"))
        )
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.conflicts = [gbp, usd]
        // Keeping the dollar rate turned a pound rate round here.
        var applied = emptyDocument()
        applied.manualRates["GBP"] = pound
        let result = SyncMergeResult(document: applied, conflicts: [], changesForLocalStore: SyncChangeSet(changes: []), changesForRemoteStore: SyncChangeSet(changes: []))

        state.settle(
            usd, receipt: CloudConflictChoiceReceipt(id: UUID(), recordID: usd.recordID, merge: result),
            library: applied, cloudChanges: [.delete(.manualRate("USD")), .save(.manualRate(currency: "GBP", rate: pound))]
        )

        // Not "Deleted" any more: keeping this device's side keeps the rate.
        #expect(state.conflicts.map(\.recordID) == [.manualRate("GBP")])
        #expect(state.conflicts.first?.local == .manualRate(currency: "GBP", rate: pound))
        #expect(state.conflicts.first?.resolution(.local) == .save(.manualRate(currency: "GBP", rate: pound)))
    }

    @Test("Keeping iCloud's rate survives a state file that fails after the library saved: the retry queues every write worked out when the user chose")
    func pendingChoiceSurvivesFailedStateWrite() throws {
        let day = Date(timeIntervalSince1970: 1_796_000_000.437)
        var local = emptyDocument()
        local.preferences.baseCurrency = "USD"
        // From Obolo 1.0.1, when the base was the euro: 1 USD = 0.80 EUR, without its currency.
        let conflict = SyncConflict(
            recordID: .manualRate("USD"),
            base: .manualRate(currency: "USD", rate: SyncedManualRate(value: Decimal(string: "0.90")!, updatedAt: day)),
            local: nil,
            remote: .manualRate(currency: "USD", rate: SyncedManualRate(value: Decimal(string: "0.80")!, updatedAt: day))
        )
        let kept = try #require(conflict.keepingRemoteRate(quotedIn: "EUR", in: local))
        #expect(Set(kept.changes.map(\.recordID)) == [.manualRate("EUR"), .manualRate("USD")])

        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudSyncStateStore(url: directory.appending(path: "state.json"))
        var state = CloudSyncStateFile(baseDocument: local)
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.conflicts = [conflict]
        // Before the library: the choice, as worked out now.
        state.pendingChoice = CloudSyncStateFile.PendingChoice(
            conflict: conflict, changes: kept.changes, cloudChanges: kept.changes, quotedIn: "EUR"
        )
        try store.save(state)

        // The library saves it, 1 EUR = 1.25 USD, and reads back with whole seconds.
        let library = SyncedDocument(document: local.applying(SyncChangeSet(changes: kept.changes))
            .applying(to: .initial(baseCurrency: "USD")))
        // Then the state file's write fails.
        var settled = state
        settled.settle(conflict, receipt: nil, library: library, cloudChanges: kept.changes)
        let folder = directory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        #expect(throws: (any Error).self) { try store.save(settled) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)

        // Worked out again, the euro rate the choice saved is already here: only iCloud's
        // record would go.
        let again = try #require(conflict.keepingRemoteRate(quotedIn: "EUR", in: library))
        #expect(again.changes.map(\.recordID) == [.manualRate("USD")])

        // The retry finishes the stored choice instead.
        var retried = try #require(try store.load())
        #expect(retried.conflicts == [conflict])
        let finished = retried.finishPendingChoice(in: library)
        #expect(finished?.conflict == conflict)
        #expect(retried.pendingChoice == nil)
        #expect(retried.conflicts.isEmpty)
        for change in kept.changes {
            #expect(retried.pendingChanges.contains(change))
        }
        try store.save(retried)
        #expect(try store.load()?.pendingChoice == nil)
    }

    @Test("A stored choice that the library never saved is dropped, and its conflict stays")
    func pendingChoiceWithoutLibraryIsDropped() throws {
        let day = Date(timeIntervalSince1970: 1_796_000_000)
        var local = emptyDocument()
        local.preferences.baseCurrency = "USD"
        let conflict = SyncConflict(
            recordID: .manualRate("USD"), base: nil, local: nil,
            remote: .manualRate(currency: "USD", rate: SyncedManualRate(value: Decimal(string: "0.80")!, updatedAt: day))
        )
        let kept = try #require(conflict.keepingRemoteRate(quotedIn: "EUR", in: local))
        var state = CloudSyncStateFile(baseDocument: local)
        state.initialMergeCompleted = true
        state.conflicts = [conflict]
        state.pendingChoice = CloudSyncStateFile.PendingChoice(
            conflict: conflict, changes: kept.changes, cloudChanges: kept.changes, quotedIn: "EUR"
        )

        #expect(state.finishPendingChoice(in: local) == nil)
        #expect(state.pendingChoice == nil)
        #expect(state.conflicts == [conflict])
        #expect(state.pendingChanges.isEmpty)
    }

    @Test("The service recovers a choice after both journal writes fail and queues the newer rate",
          arguments: [SyncConflictChoice.remote, .local])
    @MainActor
    func recoversChoiceAndKeepsLaterRate(retry: SyncConflictChoice) async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appending(path: "Journal", directoryHint: .isDirectory)
        let stateStore = CloudSyncStateStore(url: journal.appending(path: "sync.json"))
        let libraryStore = DocumentStore(url: directory.appending(path: "library.json"))
        let original = StoreDocument.initial(baseCurrency: "USD")
        try await libraryStore.save(original)
        let local = SyncedDocument(document: original)
        let day = Date(timeIntervalSince1970: 1_796_000_000)
        let remoteRate = SyncRecord.manualRate(currency: "USD", rate: SyncedManualRate(
            value: Decimal(string: "0.80")!, updatedAt: day
        ))
        let conflict = SyncConflict(recordID: remoteRate.id, base: nil, local: nil, remote: remoteRate)
        let keeping = try #require(conflict.keepingRemoteRate(quotedIn: "EUR", in: local))
        var state = CloudSyncStateFile(baseDocument: local.applying(SyncChangeSet(changes: [.save(remoteRate)])))
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.conflicts = [conflict]
        try stateStore.save(state)
        let service = CloudKitSyncService(
            stateStore: stateStore, libraryStore: libraryStore, iconsDirectory: directory,
            logos: LogoStore(directory: directory), startsEngine: false, accountStatus: { .available }
        )
        let reports = StatusReports()
        await service.start(localDocument: local) { base, remote, _, request in
            do {
                let result = try SyncMerge.merge(base: base, local: local, remote: remote, today: day, calendar: .current)
                try await libraryStore.save(result.document.applying(to: original), cloudConflictChoice: request?.receipt(for: result))
                try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: journal.path(percentEncoded: false))
                return CloudSyncAppliedMerge(result: result, remoteRevision: 1)
            } catch {
                Issue.record(error)
                return nil
            }
        } reportStatus: { await reports.append($0) }
        #expect(await !service.resolveConflict(conflict, choice: .remote, keeping: keeping))
        let pending = try #require(try stateStore.load()?.pendingChoice)
        let id = try #require(pending.id)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: journal.path(percentEncoded: false)) }
        #expect(try await libraryStore.loadCloudConflictChoice(id) != nil)
        var newer = try await libraryStore.load()
        newer.rates.setRate(Decimal(string: "1.30")!, for: "EUR", updatedAt: day.addingTimeInterval(1))
        try await libraryStore.save(newer)
        let newerProjection = SyncedDocument(document: newer)
        await service.localDocumentDidSave(CloudSyncLocalSnapshot(document: newerProjection, remoteRevision: 1))
        #expect(try stateStore.load()?.pendingChanges.isEmpty == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: journal.path(percentEncoded: false))

        #expect(await service.resolveConflict(conflict, choice: retry, keeping: retry == .remote ? keeping : nil) == (retry == .remote))
        let recovered = try #require(try stateStore.load())
        let newerRate = try #require(newerProjection.recordMap[.manualRate("EUR")])
        #expect(recovered.pendingChoice == nil)
        #expect(recovered.conflicts.isEmpty)
        #expect(recovered.changesToSend == [.save(newerRate), .delete(.manualRate("USD"))])
        #expect(await reports.last?.conflicts.isEmpty == true)
        #expect(try await libraryStore.loadCloudConflictChoice(id) == nil)
        await service.stop()
    }

    @Test("A refused choice retains its conflict and releases unrelated queued work")
    @MainActor
    func refusedChoiceReleasesUnrelatedWork() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateStore = CloudSyncStateStore(url: directory.appending(path: "sync.json"))
        let libraryStore = DocumentStore(url: directory.appending(path: "library.json"))
        let cloud = syncedSubscription(name: "iCloud")
        var localSubscription = cloud
        localSubscription.name = "This device"
        let other = syncedSubscription(name: "New local subscription")
        var before = SyncedDocument(document: .initial())
        before.subscriptions = [cloud]
        var local = before
        local.subscriptions = [localSubscription, other]
        try await libraryStore.save(local.applying(to: .initial()))
        let conflict = SyncConflict(recordID: cloud.idRecord, base: nil, local: .subscription(localSubscription), remote: .subscription(cloud))
        var state = CloudSyncStateFile(baseDocument: before)
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.conflicts = [conflict]
        try stateStore.save(state)
        let service = CloudKitSyncService(
            stateStore: stateStore, libraryStore: libraryStore, iconsDirectory: directory,
            logos: LogoStore(directory: directory), startsEngine: false, accountStatus: { .available }
        )
        let reports = StatusReports()
        await service.start(localDocument: local) { _, _, _, _ in nil } reportStatus: { await reports.append($0) }

        #expect(await !service.resolveConflict(conflict, choice: .remote))
        let saved = try #require(try stateStore.load())
        #expect(saved.pendingChoice == nil)
        #expect(saved.conflicts == [conflict])
        #expect(saved.changesToSend == [.save(.subscription(other))])
        #expect(await reports.last?.phase == .failed)
        await service.stop()
    }

    enum StartupChoiceLogoCase: Equatable, Sendable {
        case failedWrite, pausedAccount, laterLocalLogo, installedCloudLogo
        case stagedCloudLogo, legacyStagedCloudLogo
    }

    @Test("Startup recovers a choice without replacing a newer logo at the same filename",
          arguments: [
              StartupChoiceLogoCase.failedWrite, .pausedAccount, .laterLocalLogo, .installedCloudLogo,
              .stagedCloudLogo, .legacyStagedCloudLogo
          ])
    @MainActor
    func recoversChoiceLogo(scenario: StartupChoiceLogoCase) async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateStore = CloudSyncStateStore(url: directory.appending(path: "sync.json"))
        let libraryStore = DocumentStore(url: directory.appending(path: "library.json"))
        let logos = RecoveryLogos(directory: directory)
        var chosen = syncedSubscription(name: "iCloud version")
        let filename = RecoveryLogos.filename(for: chosen.id)
        chosen.icon = .image(filename)
        var other = syncedSubscription(name: "Unrelated local logo")
        let otherFilename = RecoveryLogos.filename(for: other.id)
        other.icon = .image(otherFilename)
        let fetched = syncedSubscription(name: "Staged fetch")
        var localChoice = chosen
        localChoice.name = "This device's version"
        var library = SyncedDocument(document: .initial())
        library.subscriptions = [chosen, other]
        let conflict = SyncConflict(
            recordID: chosen.idRecord, base: nil, local: .subscription(localChoice), remote: .subscription(chosen)
        )
        let id = UUID()
        let logoData = Data([1, 2, 3])
        let localLogo = Data([7, 8, 9])
        let newerCloudLogo = Data([10, 11, 12])
        let logoURL = directory.appending(path: filename)
        let prior = CloudKitRecordCodec.iconFingerprint(filename: filename, in: directory)
        let receipt = CloudConflictChoiceReceipt(id: id, recordID: conflict.recordID, merge: SyncMergeResult(
            document: library, conflicts: [],
            changesForLocalStore: SyncChangeSet(changes: []), changesForRemoteStore: SyncChangeSet(changes: [])
        ))
        try await libraryStore.save(library.applying(to: .initial()), cloudConflictChoice: receipt)
        try Data([4, 5, 6]).write(to: directory.appending(path: otherFilename))
        if scenario == .laterLocalLogo { try localLogo.write(to: logoURL) }
        if scenario == .installedCloudLogo { try logoData.write(to: logoURL) }

        var state = CloudSyncStateFile(baseDocument: library)
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.accountNeedsApproval = scenario == .pausedAccount
        state.conflicts = [conflict]
        state.pendingChoice = CloudSyncStateFile.PendingChoice(
            conflict: conflict, changes: [.save(.subscription(chosen))],
            cloudChanges: [], quotedIn: nil, id: id, remoteAsset: logoData, priorIconFingerprint: prior
        )
        state.localIconFingerprints[CloudKitRecordCodec.recordID(for: other.idRecord).recordName] = "previous"
        if scenario == .laterLocalLogo {
            // A save saw the replacement while the chosen record was still excluded from uploads.
            let name = CloudKitRecordCodec.recordID(for: chosen.idRecord).recordName
            state.localIconFingerprints[name] = CloudKitRecordCodec.iconFingerprint(filename: filename, in: directory)
        }
        if scenario == .failedWrite {
            state.stageRemoteChanges(SyncChangeSet(changes: [.save(.subscription(fetched))]))
        }
        if scenario == .stagedCloudLogo || scenario == .legacyStagedCloudLogo {
            // A newer fetch has the same payload and filename, with different asset bytes.
            state.stageRemoteChanges(SyncChangeSet(changes: [.save(.subscription(chosen))]))
            let name = CloudKitRecordCodec.recordID(for: chosen.idRecord).recordName
            state.pendingRemoteAssets[name] = newerCloudLogo
            if scenario == .legacyStagedCloudLogo { state.pendingRemoteRecordIDs = nil }
            logos.failWrites = false
        }
        try stateStore.save(state)
        let service = CloudKitSyncService(
            stateStore: stateStore, libraryStore: libraryStore, iconsDirectory: directory,
            logos: logos, startsEngine: false, accountStatus: { .available }
        )
        let reports = StatusReports()
        await service.start(localDocument: library) { base, remote, _, _ in
            do {
                let local = try await libraryStore.load()
                let result = try SyncMerge.merge(
                    base: base, local: SyncedDocument(document: local), remote: remote, today: Date(), calendar: .current
                )
                try await libraryStore.save(result.document.applying(to: local))
                return CloudSyncAppliedMerge(result: result, remoteRevision: 1)
            } catch {
                Issue.record(error)
                return nil
            }
        } reportStatus: { await reports.append($0) }

        switch scenario {
        case .pausedAccount:
            #expect(await reports.last?.phase == .paused)
            #expect(logos.attempts == 0)
            #expect(try stateStore.load()?.pendingChoice == state.pendingChoice)
            #expect(try await libraryStore.loadCloudConflictChoice(id) != nil)
        case .failedWrite:
            #expect(await reports.last?.phase == .failed)
            #expect(logos.attempts == 1)
            #expect(try stateStore.load()?.pendingChoice == state.pendingChoice)
            #expect(try stateStore.load()?.pendingRemoteDocument == state.pendingRemoteDocument)
            #expect(try await libraryStore.loadCloudConflictChoice(id) != nil)
            logos.failWrites = false
            await service.fetchLatest()
            let recovered = try #require(try stateStore.load())
            #expect(logos.attempts == 2)
            #expect(recovered.pendingChoice == nil)
            #expect(recovered.pendingRemoteDocument == nil)
            #expect(recovered.conflicts.isEmpty)
            #expect(recovered.changesToSend == [.save(.subscription(other))])
            #expect(try await libraryStore.loadCloudConflictChoice(id) == nil)
            #expect(try await libraryStore.load().subscriptions.contains { $0.id == fetched.id })
        case .laterLocalLogo, .installedCloudLogo:
            let recovered = try #require(try stateStore.load())
            #expect(logos.attempts == 0)
            #expect(recovered.pendingChoice == nil)
            #expect(recovered.conflicts.isEmpty)
            #expect(try await libraryStore.loadCloudConflictChoice(id) == nil)
            let wroteLocalLogo = scenario == .laterLocalLogo
            #expect(try Data(contentsOf: logoURL) == (wroteLocalLogo ? localLogo : logoData))
            let expected: Set<SyncChange> = wroteLocalLogo
                ? [.save(.subscription(other)), .save(.subscription(chosen))]
                : [.save(.subscription(other))]
            #expect(Set(recovered.changesToSend) == expected)
        case .stagedCloudLogo, .legacyStagedCloudLogo:
            let recovered = try #require(try stateStore.load())
            #expect(logos.attempts == 2)
            #expect(recovered.pendingChoice == nil)
            #expect(recovered.pendingRemoteDocument == nil)
            #expect(recovered.conflicts.isEmpty)
            #expect(try await libraryStore.loadCloudConflictChoice(id) == nil)
            #expect(try Data(contentsOf: logoURL) == newerCloudLogo)
            #expect(recovered.changesToSend == [.save(.subscription(other))])
        }
        await service.stop()
    }

    @Test("An edit saved while a choice applies is this device's side of its own conflict")
    func settleKeepsLaterLocalEdit() {
        let day = Date(timeIntervalSince1970: 1_796_000_000)
        func rate(_ code: String, _ value: Decimal) -> SyncRecord { .manualRate(currency: code, rate: SyncedManualRate(value: value, updatedAt: day, base: "EUR")) }
        let first = SyncConflict(recordID: .manualRate("USD"), base: nil, local: rate("USD", 1), remote: rate("USD", 2))
        let second = SyncConflict(recordID: .manualRate("GBP"), base: nil, local: rate("GBP", 20), remote: rate("GBP", 30))
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.conflicts = [first, second]
        // The merge for the first choice, then the user's edit of the pound rate to 25.
        var merged = emptyDocument()
        merged.manualRates["USD"] = SyncedManualRate(value: 2, updatedAt: day, base: "EUR")
        merged.manualRates["GBP"] = SyncedManualRate(value: 20, updatedAt: day, base: "EUR")
        var saved = merged
        saved.manualRates["GBP"] = SyncedManualRate(value: 25, updatedAt: day, base: "EUR")
        let result = SyncMergeResult(document: merged, conflicts: [], changesForLocalStore: SyncChangeSet(changes: []), changesForRemoteStore: SyncChangeSet(changes: []))

        state.settle(first, receipt: CloudConflictChoiceReceipt(id: UUID(), recordID: first.recordID, merge: result), library: saved, cloudChanges: [])

        #expect(state.conflicts.map(\.local) == [rate("GBP", 25)])
        #expect(state.conflicts.first?.resolution(.local) == .save(rate("GBP", 25)))
    }

    @Test("The durable queue repairs duplicate record entries")
    func durableQueueRepairsDuplicates() {
        let original = syncedSubscription(name: "Original")
        let updated = syncedSubscription(id: original.id, name: "Updated")
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.pendingChanges = [
            .save(.subscription(original)),
            .save(.subscription(updated))
        ]

        state.enqueue(SyncChangeSet(changes: []))

        #expect(state.pendingChanges == [.save(.subscription(updated))])
    }

    @Test("Records wait for the first merge and private zone")
    func recordsWaitForFirstMergeAndZone() {
        var state = CloudSyncStateFile(baseDocument: emptyDocument())

        #expect(!state.canSendRecords)
        state.initialMergeCompleted = true
        #expect(!state.canSendRecords)
        state.zoneCreated = true
        #expect(state.canSendRecords)
        state.accountNeedsApproval = true
        #expect(!state.canSendRecords)
    }

    @Test("A missing established zone pauses with its local saves and deletes still pending",
          arguments: [CKError.Code.zoneNotFound, .userDeletedZone])
    func missingEstablishedZoneKeepsLocalWork(error: CKError.Code) throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudSyncStateStore(url: directory.appending(path: "state.json"))
        let retained = syncedSubscription(name: "Still on this Mac")
        let locallyDeleted = syncedSubscription(name: "Deleted on this Mac")
        let added = syncedSubscription(name: "Added on this Mac")
        let retainedID = SyncRecordID.subscription(retained.id)
        let retainedRecordName = CloudKitRecordCodec.recordID(for: retainedID).recordName
        var base = emptyDocument()
        base.subscriptions = [retained, locallyDeleted]
        let localChanges = SyncChangeSet(changes: [
            .save(.subscription(added)), .delete(.subscription(locallyDeleted.id))
        ])
        var state = CloudSyncStateFile(baseDocument: base)
        state.initialMergeCompleted = true
        state.zoneCreated = true
        let lastSync = Date(timeIntervalSince1970: 1_700_000_000)
        state.lastSuccessfulSyncAt = lastSync
        state.enqueue(localChanges)
        #expect(state.changesToSend == localChanges.changes)
        state.stageRemoteChanges(SyncChangeSet(changes: [.delete(retainedID)]))
        state.recordSystemFields[retainedRecordName] = Data([1])
        state.pendingRemoteAssets[retainedRecordName] = Data([2])

        #expect(state.requiresApprovalForMissingZone(error, zoneID: CloudKitRecordCodec.zoneID))
        state.pauseForRemovedZone()
        try store.save(state)
        var reloaded = try #require(try store.load())

        #expect(reloaded.phase == .paused)
        #expect(reloaded.accountNeedsApproval)
        #expect(!reloaded.zoneCreated)
        #expect(reloaded.baseDocument == base)
        #expect(reloaded.pendingChanges == localChanges.changes)
        #expect(Set(reloaded.baseDocument.applying(SyncChangeSet(changes: reloaded.pendingChanges))
            .subscriptions.map(\.id)) == [retained.id, added.id])
        #expect(reloaded.changesToSend.isEmpty)
        #expect(!reloaded.canReplayRemoteChanges)
        #expect(reloaded.recordSystemFields.isEmpty)
        #expect(reloaded.pendingRemoteDocument == nil)
        #expect(reloaded.pendingRemoteRecordIDs == nil)
        #expect(reloaded.pendingRemoteAssets.isEmpty)
        let stamped = reloaded.recordSuccessfulSync(at: lastSync.addingTimeInterval(60))
        #expect(!stamped)
        #expect(reloaded.lastSuccessfulSyncAt == lastSync)
    }

    @Test("An absent fresh zone can be created and only missing errors from the Obolo zone pause sync")
    func freshAndUnrelatedZoneErrorsDoNotPause() {
        let oboloZone = CloudKitRecordCodec.zoneID
        let otherZone = CKRecordZone.ID(zoneName: "Unrelated")
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.initialMergeCompleted = true
        let local = syncedSubscription(name: "Ready for the first upload")
        state.enqueue(SyncChangeSet(changes: [.save(.subscription(local))]))

        #expect(!state.requiresApprovalForMissingZone(.zoneNotFound, zoneID: oboloZone))
        #expect(state.requiresApprovalForMissingZone(.userDeletedZone, zoneID: oboloZone))
        #expect(!state.accountNeedsApproval)
        #expect(!state.canSendRecords)
        state.zoneCreated = true
        #expect(state.changesToSend == [.save(.subscription(local))])
        #expect(!state.requiresApprovalForMissingZone(.zoneNotFound, zoneID: otherZone))
        #expect(!state.requiresApprovalForMissingZone(.userDeletedZone, zoneID: otherZone))
        #expect(!state.requiresApprovalForMissingZone(.unknownItem, zoneID: oboloZone))
    }

    @Test("A refused batch holds queued saves and deletes until the merge selects safe uploads")
    func refusedBatchHoldsUploads() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudSyncStateStore(url: directory.appending(path: "state.json"))

        let edited = syncedSubscription(name: "Edited")
        let deleted = syncedSubscription(name: "Deleted locally")
        let removed = syncedSubscription(name: "Deleted only locally")
        let shared = syncedSubscription(name: "Both sides edited")
        let added = syncedSubscription(name: "Added locally")
        var base = emptyDocument()
        base.categories = StoreDocument.initial().categories
        base.subscriptions = [edited, deleted, removed, shared]
        var state = CloudSyncStateFile(baseDocument: base)
        state.initialMergeCompleted = true
        state.zoneCreated = true

        var localEdit = edited
        localEdit.name = "First local edit"
        let earlierChanges = SyncChangeSet(changes: [
            .save(.subscription(localEdit)), .delete(deleted.idRecord), .delete(removed.idRecord),
        ])
        let earlierLocal = base.applying(earlierChanges)
        state.enqueue(earlierChanges)

        var remoteEdit = edited
        remoteEdit.name = "Remote edit"
        var remoteReplacement = deleted
        remoteReplacement.name = "Edited remotely despite the local delete"
        var identicalEdit = shared
        identicalEdit.name = "Same change on both Macs"
        state.stageRemoteChanges(SyncChangeSet(changes: [
            .save(.subscription(remoteEdit)), .save(.subscription(remoteReplacement)),
            .save(.subscription(identicalEdit)),
        ]))

        localEdit.name = "Second local edit"
        let local = earlierLocal.applying(SyncChangeSet(changes: [
            .save(.subscription(localEdit)), .save(.subscription(added)),
            .save(.subscription(identicalEdit)),
        ]))
        state.enqueueSavedLocalChanges(from: earlierLocal, to: local, iconFingerprints: [:])
        try store.save(state)
        let queued = try store.load()
        state = try #require(queued)

        let engineChanges: [CKSyncEngine.PendingRecordZoneChange] = [
            .saveRecord(CloudKitRecordCodec.recordID(for: edited.idRecord)),
            .deleteRecord(CloudKitRecordCodec.recordID(for: deleted.idRecord)),
            .deleteRecord(CloudKitRecordCodec.recordID(for: removed.idRecord)),
            .saveRecord(CloudKitRecordCodec.recordID(for: added.idRecord)),
            .deleteRecord(CloudKitRecordCodec.recordID(for: added.idRecord)), // Stale opposite operation.
            .saveRecord(CloudKitRecordCodec.recordID(for: shared.idRecord)),
        ]
        #expect(state.pendingChanges.count == 5)
        #expect(CloudKitSyncService.makeRecordZoneChangeBatch(
            state: state, pending: engineChanges, iconsDirectory: directory
        ) == nil)

        let remote = try #require(state.pendingRemoteDocument)
        let result = try SyncMerge.merge(
            base: state.baseDocument, local: local, remote: remote, today: Date(), calendar: .current
        )
        state.finishRemoteMerge(with: result, localDocument: result.document, iconFingerprints: [:])
        try store.save(state)
        let replayed = try store.load()
        state = try #require(replayed)

        #expect(state.pendingRemoteDocument == nil)
        #expect(Set(state.conflicts.map(\.recordID)) == [edited.idRecord, deleted.idRecord])
        #expect(state.conflicts.first { $0.recordID == edited.idRecord }?.local == .subscription(localEdit))
        #expect(Set(state.pendingChanges) == [.save(.subscription(added)), .delete(removed.idRecord)])
        let batch = try #require(CloudKitSyncService.makeRecordZoneChangeBatch(
            state: state, pending: engineChanges, iconsDirectory: directory
        ))
        #expect(try batch.recordsToSave.map { try CloudKitRecordCodec.decode($0).record } == [.subscription(added)])
        #expect(batch.recordIDsToDelete == [CloudKitRecordCodec.recordID(for: removed.idRecord)])
    }

    @Test("A replay keeps unrelated pending icon uploads and prior conflicts")
    func replayKeepsUnrelatedIconUploadsAndConflicts() throws {
        var icon = syncedSubscription(name: "Updated asset")
        icon.icon = .image("\(icon.id.uuidString).png")
        let iconName = CloudKitRecordCodec.recordID(for: icon.idRecord).recordName
        let conflicted = syncedSubscription(name: "Remote choice")
        var localChoice = conflicted
        localChoice.name = "Local choice"
        let unrelated = syncedSubscription(name: "Fetched while conflict remains")
        var base = emptyDocument()
        base.categories = StoreDocument.initial().categories
        base.subscriptions = [icon, conflicted]
        var state = CloudSyncStateFile(baseDocument: base)
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.localIconFingerprints = [iconName: "original image"]
        state.conflicts = [SyncConflict(
            recordID: conflicted.idRecord,
            base: nil,
            local: .subscription(localChoice),
            remote: .subscription(conflicted)
        )]
        let local = base.applying(SyncChangeSet(changes: [.save(.subscription(localChoice))]))
        state.stageRemoteChanges(SyncChangeSet(changes: [.save(.subscription(unrelated))]))
        let newFingerprints = [iconName: "replacement image"]
        state.enqueueSavedLocalChanges(from: local, to: local, iconFingerprints: newFingerprints)
        #expect(state.changesToSend.isEmpty)

        let remote = try #require(state.pendingRemoteDocument)
        let result = try SyncMerge.merge(
            base: state.baseDocument, local: local, remote: remote, today: Date(), calendar: .current
        )
        state.finishRemoteMerge(with: result, localDocument: result.document, iconFingerprints: newFingerprints)

        #expect(state.changesToSend == [.save(.subscription(icon))])
        #expect(state.conflicts.map(\.recordID) == [conflicted.idRecord])
    }

    @Test("A save queued while replay waits cannot replace the newer edit that replay saves")
    func replayKeepsTheNewestSavedProjection() throws {
        let original = syncedSubscription(name: "Base")
        var earlier = original
        earlier.name = "Saved during replay"
        var newer = original
        newer.name = "Newer edit included in replay"
        let incoming = syncedSubscription(name: "Incoming plan")
        var base = emptyDocument()
        base.categories = StoreDocument.initial().categories
        base.subscriptions = [original]
        var state = CloudSyncStateFile(baseDocument: base)
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.stageRemoteChanges(SyncChangeSet(changes: [.save(.subscription(incoming))]))

        let earlierDocument = base.applying(SyncChangeSet(changes: [.save(.subscription(earlier))]))
        let earlierSnapshot = CloudSyncLocalSnapshot(document: earlierDocument)
        state.enqueueSavedLocalChanges(from: base, to: earlierDocument, iconFingerprints: [:])
        #expect(state.pendingChanges == [.save(.subscription(earlier))])
        #expect(state.changesToSend.isEmpty)

        let newerDocument = base.applying(SyncChangeSet(changes: [.save(.subscription(newer))]))
        let remote = try #require(state.pendingRemoteDocument)
        let result = try SyncMerge.merge(
            base: base, local: newerDocument, remote: remote, today: Date(), calendar: .current
        )
        let applied = CloudSyncAppliedMerge(result: result, remoteRevision: 1)
        let latest = earlierSnapshot.afterApplying(applied)
        state.finishRemoteMerge(with: applied.result, localDocument: latest.document, iconFingerprints: [:])

        #expect(latest.remoteRevision == 1)
        #expect(Set(latest.document.subscriptions) == [newer, incoming])
        #expect(state.changesToSend == [.save(.subscription(newer))])

        var later = newer
        later.name = "Saved after the merge committed"
        let laterDocument = latest.document.applying(SyncChangeSet(changes: [.save(.subscription(later))]))
        let laterSnapshot = CloudSyncLocalSnapshot(document: laterDocument, remoteRevision: 1)
        #expect(laterSnapshot.afterApplying(applied).document == laterDocument)
    }

    @Test("An in-flight acknowledgement advances only records outside the kept batch")
    func acknowledgementKeepsRemoteBatch() {
        let original = syncedSubscription(name: "Base")
        var remote = original
        remote.name = "Fetched"
        var overlappingUpload = original
        overlappingUpload.name = "Overlapping upload"
        let sent = syncedSubscription(name: "Acknowledged local change")
        var newer = sent
        newer.name = "Newer queued change"
        var base = emptyDocument()
        base.subscriptions = [original]
        var state = CloudSyncStateFile(baseDocument: base)
        state.stageRemoteChanges(SyncChangeSet(changes: [.save(.subscription(remote))]))
        state.enqueue(SyncChangeSet(changes: [.save(.subscription(newer))]))
        let name = CloudKitRecordCodec.recordID(for: original.idRecord).recordName
        state.recordSystemFields[name] = Data([1])

        state.acknowledgeSentChange(.save(.subscription(overlappingUpload)), systemFields: Data([2]))
        state.acknowledgeSentChange(.save(.subscription(sent)), systemFields: Data([3]))

        #expect(Set(state.baseDocument.subscriptions) == [original, sent])
        #expect(Set(state.pendingRemoteDocument?.subscriptions ?? []) == [remote, sent])
        #expect(state.recordSystemFields[name] == Data([1]))
        #expect(state.pendingChanges == [.save(.subscription(newer))])
    }

    @Test("An older upload acknowledgement keeps a newer icon queued for replay")
    func acknowledgementKeepsNewerIcon() throws {
        var subscription = syncedSubscription(name: "Plan")
        subscription.icon = .image("\(subscription.id.uuidString).png")
        let name = CloudKitRecordCodec.recordID(for: subscription.idRecord).recordName
        var base = emptyDocument()
        base.categories = StoreDocument.initial().categories
        base.subscriptions = [subscription]
        var state = CloudSyncStateFile(baseDocument: base)
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.stageRemoteChanges(SyncChangeSet(changes: []))
        state.enqueue(SyncChangeSet(changes: [.save(.subscription(subscription))]))
        state.localIconFingerprints = [name: "new image"]

        state.acknowledgeSentChange(
            .save(.subscription(subscription)), systemFields: nil, sentIconFingerprint: "old image"
        )
        let result = try SyncMerge.merge(
            base: base, local: base, remote: base, today: Date(), calendar: .current
        )
        state.finishRemoteMerge(
            with: result, localDocument: result.document, iconFingerprints: [name: "new image"]
        )

        #expect(state.changesToSend == [.save(.subscription(subscription))])
    }

    @Test("A refused remote batch does not count as a successful sync")
    func refusedRemoteBatchDoesNotStamp() {
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let fetchedAt = Date(timeIntervalSince1970: 1_700_000_600)
        let appliedAt = Date(timeIntervalSince1970: 1_700_001_200)
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.lastSuccessfulSyncAt = earlier

        // The fetch delivered a batch, and `AppModel` returned nil: the service keeps
        // the batch to try again.
        var remote = emptyDocument()
        remote.subscriptions = [syncedSubscription(name: "Remote plan")]
        state.pendingRemoteDocument = remote

        let stampedWhileRefused = state.recordSuccessfulSync(at: fetchedAt)
        #expect(!stampedWhileRefused)
        #expect(state.lastSuccessfulSyncAt == earlier)
        #expect(state.pendingRemoteDocument == remote)
        #expect(state.phase == .syncing)

        // The next batch applies, and the service clears the pending document.
        state.baseDocument = remote
        state.pendingRemoteDocument = nil

        let stampedAfterApply = state.recordSuccessfulSync(at: appliedAt)
        #expect(stampedAfterApply)
        #expect(state.lastSuccessfulSyncAt == appliedAt)
        #expect(state.phase == .current)
    }

    @Test("A send with no refused batch records a successful sync")
    func sendWithoutRefusedBatchStamps() {
        let sentAt = Date(timeIntervalSince1970: 1_700_000_000)
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.enqueue(SyncChangeSet(changes: [
            .save(.subscription(syncedSubscription(name: "Queued plan")))
        ]))
        #expect(state.phase == .syncing)

        // The upload finished and removed its change from the queue.
        state.pendingChanges = []

        let stamped = state.recordSuccessfulSync(at: sentAt)
        #expect(stamped)
        #expect(state.lastSuccessfulSyncAt == sentAt)
        #expect(state.phase == .current)
    }

    @Test("A replay completes the first merge only after the first fetch finished")
    func replayCompletesFirstMergeAfterFirstFetch() {
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        var remote = emptyDocument()
        remote.subscriptions = [syncedSubscription(name: "Remote plan")]
        state.pendingRemoteDocument = remote

        // The first fetch still runs: a batch that applies now is only part of it.
        #expect(!state.replayCompletesInitialMerge)

        // The first fetch finished, and the store refused its merge.
        state.initialFetchCompleted = true
        #expect(state.replayCompletesInitialMerge)

        state.accountNeedsApproval = true
        #expect(!state.replayCompletesInitialMerge)
        state.accountNeedsApproval = false

        state.initialMergeCompleted = true
        #expect(!state.replayCompletesInitialMerge)
    }

    @Test("A first-sync batch that applies on a replay completes the merge and stamps")
    func firstSyncReplayCompletesAndStamps() {
        let refusedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let replayedAt = Date(timeIntervalSince1970: 1_700_000_600)
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.zoneCreated = true
        var remote = emptyDocument()
        remote.subscriptions = [syncedSubscription(name: "Remote plan")]

        // didFetchChanges: the first fetch finished, and `AppModel` refused the batch.
        state.initialFetchCompleted = true
        state.pendingRemoteDocument = remote
        let stampedWhileRefused = state.recordSuccessfulSync(at: refusedAt)
        #expect(!stampedWhileRefused)
        #expect(state.lastSuccessfulSyncAt == nil)
        #expect(!state.canSendRecords)
        #expect(state.phase == .syncing)

        // A replay is refused again: still no stamp, and the merge still waits.
        let stampedOnRefusedReplay = state.recordSuccessfulSync(at: replayedAt)
        #expect(!stampedOnRefusedReplay)
        #expect(state.lastSuccessfulSyncAt == nil)

        // A replay applies: the batch leaves the state, and the merge can complete.
        state.baseDocument = remote
        state.pendingRemoteDocument = nil
        #expect(state.replayCompletesInitialMerge)
        state.initialMergeCompleted = true
        let stampedOnAppliedReplay = state.recordSuccessfulSync(at: replayedAt)
        #expect(stampedOnAppliedReplay)
        #expect(state.lastSuccessfulSyncAt == replayedAt)
        #expect(state.canSendRecords)
        #expect(state.phase == .current)
    }

    @Test("Pages of the first fetch stay staged across relaunch until the full fetch is ready")
    func firstFetchStagesEveryPageBeforeReview() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudSyncStateStore(url: directory.appending(path: AppPaths.cloudSyncStateFileName))
        let first = syncedSubscription(name: "First page")
        let second = syncedSubscription(name: "Second page")
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.zoneCreated = true
        state.stageRemoteChanges(SyncChangeSet(changes: [.save(.subscription(first))]))
        try store.save(state)
        state = try #require(try store.load())
        #expect(!state.canReplayRemoteChanges)
        #expect(!state.canSendRecords)
        state.stageRemoteChanges(SyncChangeSet(changes: [.save(.subscription(second))]))
        #expect(!state.canReplayRemoteChanges)
        state.initialFetchCompleted = true
        #expect(state.canReplayRemoteChanges)
        #expect(!state.canSendRecords)
        #expect(Set(state.pendingRemoteDocument?.subscriptions.map(\.id) ?? []) == [first.id, second.id])
        state.accountNeedsApproval = true
        #expect(!state.canReplayRemoteChanges)
        #expect(!state.canSendRecords)
    }

    @Test("The first-fetch marker survives a save and load")
    func firstFetchMarkerRoundTrips() throws {
        let directory = temporaryDirectory()
        let store = CloudSyncStateStore(
            url: directory.appending(path: AppPaths.cloudSyncStateFileName)
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.initialFetchCompleted = true
        state.pendingRemoteDocument = emptyDocument()

        try store.save(state)
        let loaded = try #require(try store.load())

        #expect(loaded.initialFetchCompleted == true)
        #expect(loaded.replayCompletesInitialMerge)
    }

    @Test("A start queues a saved local change that was never queued, once")
    func startQueuesUnqueuedLocalChangeOnce() {
        let kept = syncedSubscription(name: "Kept plan")
        let edited = syncedSubscription(name: "Edited plan")
        let removed = syncedSubscription(name: "Removed plan")
        let queued = syncedSubscription(name: "Queued plan")
        var base = emptyDocument()
        base.subscriptions = [kept, edited, removed]
        var state = CloudSyncStateFile(baseDocument: base)
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.enqueue(SyncChangeSet(changes: [.save(.subscription(queued))]))

        // The queue write failed for these changes: the local document has them, and
        // the state does not.
        var renamed = edited
        renamed.name = "Renamed plan"
        let added = syncedSubscription(name: "Added plan")
        var local = base
        local.subscriptions = [kept, renamed, queued, added]

        let changes = state.enqueueUnqueuedLocalChanges(in: local, iconFingerprints: [:])

        // Only the differences. The kept record and the pending one are not sent again.
        #expect(Set(changes.changes) == [
            .save(.subscription(renamed)),
            .delete(removed.idRecord),
            .save(.subscription(added)),
        ])
        #expect(Set(state.pendingChanges) == [
            .save(.subscription(queued)),
            .save(.subscription(renamed)),
            .delete(removed.idRecord),
            .save(.subscription(added)),
        ])

        // A second start finds nothing new, and the queue keeps one entry per record.
        let pendingAfterFirstStart = state.pendingChanges
        let again = state.enqueueUnqueuedLocalChanges(in: local, iconFingerprints: [:])
        #expect(again.changes.isEmpty)
        #expect(state.pendingChanges == pendingAfterFirstStart)
    }

    @Test("A start after a relaunch queues nothing for a date that the store file rounded")
    func startIgnoresStoredDatePrecision() throws {
        var inMemory = StoreDocument.initial()
        inMemory.subscriptions = [Subscription(
            name: "Created last session",
            categoryID: Category.fallbackID,
            price: 4,
            currency: "EUR",
            cycle: .monthly,
            createdAt: Date(timeIntervalSinceReferenceDate: 810_000_000.437)
        )]
        inMemory.rates.setRate(
            0.9,
            for: "USD",
            updatedAt: Date(timeIntervalSinceReferenceDate: 810_000_100.6)
        )
        // The last session sent what memory held, and the send completed.
        var state = CloudSyncStateFile(baseDocument: SyncedDocument(document: inMemory))
        state.initialMergeCompleted = true
        state.zoneCreated = true

        // This launch reads the document from the store file.
        let reloaded = try DocumentStore.decode(DocumentStore.encode(inMemory))
        let changes = state.enqueueUnqueuedLocalChanges(
            in: SyncedDocument(document: reloaded),
            iconFingerprints: [:]
        )

        #expect(changes.changes.isEmpty)
        #expect(state.pendingChanges.isEmpty)
    }

    @Test("A start replaces a pending value that the local document changed since")
    func startReplacesStalePendingValue() {
        let queued = syncedSubscription(name: "Queued plan")
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.initialMergeCompleted = true
        state.enqueue(SyncChangeSet(changes: [.save(.subscription(queued))]))

        var newer = queued
        newer.name = "Newer plan"
        var local = emptyDocument()
        local.subscriptions = [newer]

        let changes = state.enqueueUnqueuedLocalChanges(in: local, iconFingerprints: [:])

        #expect(changes.changes == [.save(.subscription(newer))])
        #expect(state.pendingChanges == [.save(.subscription(newer))])
    }

    @Test("A start queues nothing before the first merge, before approval, or for a conflict")
    func startQueuesNothingThatMustWait() {
        let added = syncedSubscription(name: "Added plan")
        var local = emptyDocument()
        local.subscriptions = [added]

        // The first merge compares the whole document itself.
        var firstSync = CloudSyncStateFile(baseDocument: emptyDocument())
        #expect(firstSync.enqueueUnqueuedLocalChanges(in: local, iconFingerprints: [:])
            .changes.isEmpty)
        #expect(firstSync.pendingChanges.isEmpty)

        // Nothing is sent before the user approves the account.
        var paused = CloudSyncStateFile(baseDocument: emptyDocument())
        paused.initialMergeCompleted = true
        paused.accountNeedsApproval = true
        #expect(paused.enqueueUnqueuedLocalChanges(in: local, iconFingerprints: [:])
            .changes.isEmpty)
        #expect(paused.pendingChanges.isEmpty)

        // A refused batch queues the local changes through its own merge.
        var refused = CloudSyncStateFile(baseDocument: emptyDocument())
        refused.initialMergeCompleted = true
        refused.pendingRemoteDocument = emptyDocument()
        #expect(refused.enqueueUnqueuedLocalChanges(in: local, iconFingerprints: [:])
            .changes.isEmpty)
        #expect(refused.pendingChanges.isEmpty)

        // The local value of a conflict stays on this Mac until the user selects one.
        var remoteValue = added
        remoteValue.name = "Remote plan"
        var conflicted = CloudSyncStateFile(baseDocument: emptyDocument())
        conflicted.initialMergeCompleted = true
        conflicted.conflicts = [SyncConflict(
            recordID: added.idRecord,
            base: nil,
            local: .subscription(added),
            remote: .subscription(remoteValue)
        )]
        #expect(conflicted.enqueueUnqueuedLocalChanges(in: local, iconFingerprints: [:])
            .changes.isEmpty)
        #expect(conflicted.pendingChanges.isEmpty)
    }

    @Test("The sync state store is atomic and a missing file is empty")
    func stateStoreRoundTrip() async throws {
        let directory = temporaryDirectory()
        let store = CloudSyncStateStore(
            url: directory.appending(path: AppPaths.cloudSyncStateFileName)
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try store.load() == nil)

        let subscription = syncedSubscription(name: "Queued plan")
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.enqueue(SyncChangeSet(changes: [.save(.subscription(subscription))]))
        var remote = emptyDocument()
        remote.subscriptions = [subscription]
        state.pendingRemoteDocument = remote
        state.recordSystemFields = ["subscription:a": Data([1, 2, 3])]
        state.pendingRemoteAssets = ["subscription:b": Data([4, 5])]
        state.localIconFingerprints = ["subscription:c": "fingerprint"]
        state.conflicts = [SyncConflict(
            recordID: subscription.idRecord,
            base: nil,
            local: .subscription(subscription),
            remote: nil
        )]
        state.zoneCreated = true
        state.accountRecordName = "account-1"
        state.accountNeedsApproval = true
        state.initialMergeCompleted = true
        state.lastSuccessfulSyncAt = Date(timeIntervalSince1970: 1_700_000_000.25)
        try store.save(state)

        let result = try #require(try store.load())
        #expect(result.version == CloudSyncStateFile.currentVersion)
        #expect(result.engineState == nil)
        #expect(result.baseDocument == state.baseDocument)
        #expect(result.pendingRemoteDocument == remote)
        #expect(result.pendingChanges == state.pendingChanges)
        #expect(result.recordSystemFields == state.recordSystemFields)
        #expect(result.pendingRemoteAssets == state.pendingRemoteAssets)
        #expect(result.localIconFingerprints == state.localIconFingerprints)
        #expect(result.conflicts == state.conflicts)
        #expect(result.zoneCreated)
        #expect(result.accountRecordName == "account-1")
        #expect(result.accountNeedsApproval)
        #expect(result.initialMergeCompleted)
        #expect(result.lastSuccessfulSyncAt == state.lastSuccessfulSyncAt)
    }

    @Test("A prototype subscription envelope reads and writes back in the original CloudKit shape")
    func readsPrototypeSubscriptionPayload() throws {
        let directory = temporaryDirectory()
        var subscription = syncedSubscription(name: "Cloud plan")
        subscription.currentPriceSince = BillingDay(isoDate: "2026-07-15")
        let original = SyncRecord.subscription(subscription)
        let record = try CloudKitRecordCodec.makeRecord(for: original, systemFields: nil, iconsDirectory: directory)
        let encoded = try #require(record[CloudKitRecordCodec.payloadKey] as? Data)
        let envelope = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let legacy = try #require(envelope["subscription"] as? [String: Any])
        var fields = try #require(legacy["_0"] as? [String: Any])
        fields["currentPriceBillingDate"] = "2026-07-25"
        record[CloudKitRecordCodec.payloadKey] = try JSONSerialization.data(withJSONObject: ["subscriptionV2": fields])

        let decoded = try CloudKitRecordCodec.decode(record).record
        #expect(decoded == original)
        let rewritten = try CloudKitRecordCodec.makeRecord(
            for: decoded, systemFields: CloudKitRecordCodec.systemFields(for: record), iconsDirectory: directory
        )
        #expect(rewritten[CloudKitRecordCodec.payloadKey] as? Data == encoded)
        #expect(rewritten.recordID == record.recordID)
    }

    @Test("An older decoder cannot trim an intermediate planned price, and an upgrade can replay it")
    func scheduledPricesAreProtected() throws {
        let directory = temporaryDirectory()
        var plan = syncedSubscription(name: "Cloud plan")
        plan.currentPriceSince = BillingDay(isoDate: "2027-03-01")
        plan.priceChanges = [
            PriceChange(effectiveFrom: BillingDay(isoDate: "2025-09-01")!, price: 2, currency: "EUR"),
            PriceChange(effectiveFrom: BillingDay(isoDate: "2027-01-01")!, price: 3, currency: "EUR")
        ]
        let value = SyncRecord.subscription(plan)
        let record = try CloudKitRecordCodec.makeRecord(
            for: value, systemFields: nil, iconsDirectory: directory, now: Date(timeIntervalSince1970: 1_770_000_000)
        )
        let payload = try #require(record[CloudKitRecordCodec.payloadKey] as? Data)
        // This is the exact decode path in the previous release.
        #expect(throws: DecodingError.self) { try CloudSyncCoding.makeDecoder().decode(SyncRecord.self, from: payload) }
        #expect(try CloudKitRecordCodec.decode(record).record == value)

        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.initialMergeCompleted = true
        state.zoneCreated = true
        state.enqueue(SyncChangeSet(changes: [.save(value)]))
        state.unreadRecords = [record.recordID.recordName: .init(
            payload: payload, systemFields: CloudKitRecordCodec.systemFields(for: record), iconData: nil
        )]
        #expect(state.changesToSend.isEmpty)
        let recovered = state.readUnreadRecords()
        #expect(recovered)
        #expect(state.pendingRemoteDocument?.subscriptions == [plan])

        // Once all history has taken effect, the ordinary wire format is safe.
        let later = try CloudKitRecordCodec.makeRecord(
            for: value, systemFields: nil, iconsDirectory: directory, now: Date(timeIntervalSince1970: 1_820_000_000)
        )
        let ordinary = try #require(later[CloudKitRecordCodec.payloadKey] as? Data)
        #expect(try CloudSyncCoding.makeDecoder().decode(SyncRecord.self, from: ordinary) == value)
    }

    @Test("Prototype sync files with no billing overrides still load", arguments: [false, true])
    func prototypeWithoutOverrides(staged: Bool) throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudSyncStateStore(url: directory.appending(path: AppPaths.cloudSyncStateFileName))
        var state = CloudSyncStateFile(baseDocument: emptyDocument(schemaVersion: 1))
        state.version = 3
        if staged {
            state.stageRemoteChanges(SyncChangeSet(changes: [.save(.subscription(syncedSubscription(name: "Video")))]))
            state.pendingRemoteDocument?.schemaVersion = 2
        }
        try store.save(state)
        let loaded = try #require(try store.load())
        #expect(loaded.version == CloudSyncStateFile.currentVersion)
        #expect(loaded.baseDocument == state.baseDocument)
        #expect(loaded.pendingRemoteDocument == state.pendingRemoteDocument)
        #expect(loaded.pendingRemoteRecordIDs == state.pendingRemoteRecordIDs)
    }

    @Test("A cached prototype batch is readable and saves in the original state format", arguments: [false, true])
    func stateStoreReadsPrototypeState(nested: Bool) throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudSyncStateStore(url: directory.appending(path: AppPaths.cloudSyncStateFileName))
        var state = CloudSyncStateFile(baseDocument: emptyDocument(schemaVersion: 1))
        state.version = 3
        var subscription = syncedSubscription(name: "Cloud plan")
        subscription.currentPriceSince = BillingDay(isoDate: "2026-07-15")
        subscription.priceChanges = [PriceChange(effectiveFrom: BillingDay(isoDate: "2026-03-01")!, price: 5, currency: "EUR")]
        state.stageRemoteChanges(SyncChangeSet(changes: [.save(.subscription(subscription))]))
        state.pendingRemoteDocument?.schemaVersion = 2
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        var pending = try #require(json["pendingRemoteDocument"] as? [String: Any])
        var rows = try #require(pending["subscriptions"] as? [[String: Any]])
        if nested {
            var history = try #require(rows[0]["priceChanges"] as? [[String: Any]])
            history[0]["newBillingDate"] = "2026-03-12"
            rows[0]["priceChanges"] = history
        } else {
            rows[0]["currentPriceBillingDate"] = "2026-07-25"
        }
        pending["subscriptions"] = rows
        json["pendingRemoteDocument"] = pending
        try JSONSerialization.data(withJSONObject: json).write(to: store.url)

        let loaded = try #require(try store.load())
        #expect(loaded.version == CloudSyncStateFile.currentVersion)
        #expect(loaded.pendingRemoteDocument?.schemaVersion == 2)
        #expect(loaded.pendingRemoteDocument?.subscriptions == [subscription])

        try store.save(loaded)
        #expect(try store.load()?.version == 2)
    }

    @Test("The state store refuses a file from a newer adapter")
    func stateStoreRefusesNewerVersion() throws {
        let directory = temporaryDirectory()
        let store = CloudSyncStateStore(
            url: directory.appending(path: AppPaths.cloudSyncStateFileName)
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = CloudSyncStateFile(baseDocument: emptyDocument())
        state.version = CloudSyncStateFile.currentVersion + 1
        try store.save(state)

        #expect(throws: CloudSyncStateStore.StoreError.self) {
            try store.load()
        }
    }

    @Test("A state file from a newer Obolo stays in place and says to update")
    func newerStateFileExplainsItself() throws {
        let directory = temporaryDirectory()
        let url = directory.appending(path: AppPaths.cloudSyncStateFileName)
        let store = CloudSyncStateStore(url: url)
        defer { try? FileManager.default.removeItem(at: directory) }
        var newer = CloudSyncStateFile(baseDocument: emptyDocument())
        newer.version = CloudSyncStateFile.currentVersion + 1
        try store.save(newer)
        let bytes = try Data(contentsOf: url)

        var thrown: (any Error)?
        do {
            _ = try store.loadForStart(
                orFresh: CloudSyncStateFile(baseDocument: emptyDocument()),
                now: Date(timeIntervalSince1970: 1_700_000_000)
            )
        } catch {
            thrown = error
        }
        let error = try #require(thrown)

        #expect(error as? CloudSyncStateStore.StoreError == .unsupportedVersion(
            found: CloudSyncStateFile.currentVersion + 1,
            supported: CloudSyncStateFile.currentVersion
        ))
        #expect(CloudKitSyncService.startFailureMessage(for: error)
            == "Obolo cannot start iCloud sync. A newer version of Obolo wrote the iCloud sync state on this Mac. Update Obolo to continue. Your data on this Mac is unchanged.")
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(
            atPath: directory.path(percentEncoded: false)
        ) == [AppPaths.cloudSyncStateFileName])
    }

    @Test("Each sync error on the start path reads as a sentence")
    func startErrorsReadAsSentences() {
        #expect(CloudKitSyncService.startFailureMessage(
            for: CloudSyncStateStore.StoreError.unreadable(reason: "Unexpected character")
        ) == "Obolo cannot start iCloud sync. Obolo cannot read the iCloud sync state on this Mac. Your data on this Mac is unchanged.")
        #expect(CloudKitRecordCodec.CodecError.missingPayload.localizedDescription
            == "Obolo cannot read a record from iCloud.")
        // A file-system error keeps the system's own sentence.
        let fileError = CocoaError(.fileReadNoPermission)
        #expect(CloudKitSyncService.startFailureMessage(for: fileError)
            == "Obolo cannot start iCloud sync. \(fileError.localizedDescription)")
        #expect(!fileError.localizedDescription.contains("NSCocoaErrorDomain"))
    }

    @Test("An unreadable state file is moved aside and sync waits for approval")
    func unreadableStateIsMovedAside() throws {
        let directory = temporaryDirectory()
        let url = directory.appending(path: AppPaths.cloudSyncStateFileName)
        let store = CloudSyncStateStore(url: url)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let garbage = Data("not a sync state {".utf8)
        try garbage.write(to: url)

        #expect(throws: CloudSyncStateStore.StoreError.self) { try store.load() }

        let result = try store.loadForStart(
            orFresh: CloudSyncStateFile(baseDocument: emptyDocument()),
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        guard case .replacedUnreadable(let state, let movedTo) = result else {
            Issue.record("Expected the unreadable file to be moved aside, got \(result)")
            return
        }
        #expect(state.accountNeedsApproval)
        #expect(!state.initialMergeCompleted)
        #expect(state.baseDocument == emptyDocument())
        #expect(movedTo.deletingLastPathComponent().standardizedFileURL
            == directory.standardizedFileURL)
        #expect(movedTo.lastPathComponent.hasPrefix("\(AppPaths.cloudSyncStateFileName).corrupt-"))
        #expect(try Data(contentsOf: movedTo) == garbage)

        // The saved replacement keeps sync paused on the next launch.
        let reloaded = try store.loadForStart(
            orFresh: CloudSyncStateFile(baseDocument: emptyDocument()),
            now: Date(timeIntervalSince1970: 1_700_000_060)
        )
        guard case .loaded(let next) = reloaded else {
            Issue.record("Expected the replacement to load, got \(reloaded)")
            return
        }
        #expect(next.accountNeedsApproval)
    }

    @Test("A second unreadable state file does not replace the first quarantine")
    func secondUnreadableStateKeepsFirstQuarantine() throws {
        let directory = temporaryDirectory()
        let url = directory.appending(path: AppPaths.cloudSyncStateFileName)
        let store = CloudSyncStateStore(url: url)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = Data("first damaged file".utf8)
        let second = Data("second damaged file".utf8)

        try first.write(to: url)
        let firstResult = try store.loadForStart(
            orFresh: CloudSyncStateFile(baseDocument: emptyDocument()),
            now: now
        )
        try second.write(to: url)
        let secondResult = try store.loadForStart(
            orFresh: CloudSyncStateFile(baseDocument: emptyDocument()),
            now: now
        )

        guard case .replacedUnreadable(_, let firstURL) = firstResult,
              case .replacedUnreadable(_, let secondURL) = secondResult else {
            Issue.record("Expected two quarantines, got \(firstResult) and \(secondResult)")
            return
        }
        #expect(firstURL != secondURL)
        #expect(try Data(contentsOf: firstURL) == first)
        #expect(try Data(contentsOf: secondURL) == second)
    }

    @Test("A missing state file is a fresh start and moves nothing")
    func missingStateIsFreshStart() throws {
        let directory = temporaryDirectory()
        let store = CloudSyncStateStore(
            url: directory.appending(path: AppPaths.cloudSyncStateFileName)
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let fresh = CloudSyncStateFile(baseDocument: emptyDocument())

        let result = try store.loadForStart(orFresh: fresh, now: Date())

        guard case .fresh(let state) = result else {
            Issue.record("Expected a fresh start, got \(result)")
            return
        }
        #expect(!state.accountNeedsApproval)
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @Test("A readable, a newer, or a file the system cannot read stays in place")
    func otherStatesStayInPlace() throws {
        let directory = temporaryDirectory()
        let url = directory.appending(path: AppPaths.cloudSyncStateFileName)
        let store = CloudSyncStateStore(url: url)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fresh = CloudSyncStateFile(baseDocument: emptyDocument())
        func directoryContents() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        }

        var readable = CloudSyncStateFile(baseDocument: emptyDocument())
        readable.initialMergeCompleted = true
        try store.save(readable)
        let readableBytes = try Data(contentsOf: url)
        guard case .loaded(let loaded) = try store.loadForStart(orFresh: fresh, now: Date()) else {
            Issue.record("Expected the readable file to load")
            return
        }
        #expect(loaded.initialMergeCompleted)
        #expect(!loaded.accountNeedsApproval)
        #expect(try Data(contentsOf: url) == readableBytes)

        var newer = CloudSyncStateFile(baseDocument: emptyDocument())
        newer.version = CloudSyncStateFile.currentVersion + 1
        try store.save(newer)
        #expect(throws: CloudSyncStateStore.StoreError.self) {
            try store.loadForStart(orFresh: fresh, now: Date())
        }
        #expect(try directoryContents() == [AppPaths.cloudSyncStateFileName])

        // A read error from the file system, not a decode error.
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) {
            try store.loadForStart(orFresh: fresh, now: Date())
        }
        #expect(try directoryContents() == [AppPaths.cloudSyncStateFileName])
    }

    @Test("A state file in the shape of the first connected adapter still loads")
    func firstConnectedStateLoads() throws {
        let directory = temporaryDirectory()
        let url = directory.appending(path: AppPaths.cloudSyncStateFileName)
        let store = CloudSyncStateStore(url: url)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A fresh session as the 2026-09-09 adapter wrote it: every non-optional key,
        // and no key for an optional value that is not set.
        let json = """
        {"accountNeedsApproval":false,"baseDocument":{"categories":[],"manualRates":{},\
        "preferences":{"baseCurrency":"EUR","defaultReminderLeadDays":2,"dueSoonWindowDays":7},\
        "schemaVersion":1,"subscriptions":[]},"conflicts":[],"initialMergeCompleted":false,\
        "localIconFingerprints":{},"pendingChanges":[],"pendingRemoteAssets":{},\
        "recordSystemFields":{},"version":2,"zoneCreated":false}
        """
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)

        let result = try #require(try store.load())

        #expect(result.version == 2)
        #expect(result.baseDocument == emptyDocument(schemaVersion: 1))
        #expect(result.pendingRemoteDocument == nil)
        #expect(!result.initialMergeCompleted)
        #expect(result.initialFetchCompleted == nil)
        #expect(!result.replayCompletesInitialMerge)
        #expect(result.lastSuccessfulSyncAt == nil)

        // The current encoder writes the same keys back.
        try store.save(result)
        #expect(try Data(contentsOf: url) == Data(json.utf8))
    }

    /// The base that a session with an older Mac stored holds that Mac's due-soon window.
    @Test("A saved base with another due-soon window loads, saves back unchanged and queues nothing")
    func storedOlderWindowQueuesNothing() throws {
        let directory = temporaryDirectory()
        let url = directory.appending(path: AppPaths.cloudSyncStateFileName)
        let store = CloudSyncStateStore(url: url)
        defer { try? FileManager.default.removeItem(at: directory) }
        let json = """
        {"accountNeedsApproval":false,"baseDocument":{"categories":[],"manualRates":{},\
        "preferences":{"baseCurrency":"EUR","defaultReminderLeadDays":2,"dueSoonWindowDays":21},\
        "schemaVersion":1,"subscriptions":[]},"conflicts":[],"initialMergeCompleted":true,\
        "localIconFingerprints":{},"pendingChanges":[],"pendingRemoteAssets":{},\
        "recordSystemFields":{},"version":2,"zoneCreated":true}
        """
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)

        var state = try #require(try store.load())
        #expect(state.baseDocument.preferences.dueSoonWindowDays == 21)
        #expect(state.baseDocument == emptyDocument(schemaVersion: 1))
        try store.save(state)
        #expect(try Data(contentsOf: url) == Data(json.utf8))

        // A start on this build: the local document carries the window this build writes,
        // which is no change. Its schema version is, and only the preferences record goes.
        var unchanged = state
        let same = unchanged.enqueueUnqueuedLocalChanges(in: emptyDocument(schemaVersion: 1), iconFingerprints: [:])
        #expect(emptyDocument().preferences.dueSoonWindowDays == Settings.paymentHighlightWindowDays)
        #expect(same.changes.isEmpty && unchanged.pendingChanges.isEmpty)
        let changes = state.enqueueUnqueuedLocalChanges(in: emptyDocument(), iconFingerprints: [:])
        #expect(changes.changes == [.save(.preferences(SyncedPreferencesRecord(preferences: emptyDocument().preferences)))])
    }

    private func normalized(_ id: SyncRecordID) -> SyncRecordID {
        if case .manualRate(let currency) = id {
            return .manualRate(Subscription.normalizedCurrency(currency))
        }
        return id
    }

    private func emptyDocument(schemaVersion: Int = SyncedDocument.currentSchemaVersion) -> SyncedDocument {
        SyncedDocument(
            schemaVersion: schemaVersion,
            subscriptions: [],
            categories: [],
            preferences: SyncedPreferences(
                baseCurrency: "EUR",
                dueSoonWindowDays: 7,
                defaultReminderLeadDays: 2
            ),
            manualRates: [:]
        )
    }

    private func syncedSubscription(id: UUID = UUID(), name: String) -> SyncedSubscription {
        SyncedSubscription(Subscription(
            id: id,
            name: name,
            categoryID: Category.fallbackID,
            price: 4,
            currency: "EUR",
            cycle: .monthly,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(
            path: "OboloCloudKitTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
    }
}

private actor StatusReports {
    private(set) var last: CloudSyncSnapshot?

    func append(_ snapshot: CloudSyncSnapshot) { last = snapshot }
}

@MainActor
private final class RecoveryLogos: SyncedLogoStore {
    enum StoreError: LocalizedError { case invalidImage }

    let directory: URL
    var failWrites = true
    private(set) var attempts = 0

    init(directory: URL) { self.directory = directory }

    nonisolated static func filename(for subscriptionID: UUID) -> String { "\(subscriptionID.uuidString).png" }

    func storeArrived(imageData: Data, for subscriptionID: UUID) throws -> Bool {
        attempts += 1
        if failWrites { throw CocoaError(.fileWriteNoPermission) }
        try imageData.write(to: directory.appending(path: Self.filename(for: subscriptionID)))
        return true
    }

    func containsArrivedImage(_ imageData: Data, for subscriptionID: UUID) throws -> Bool {
        let url = directory.appending(path: Self.filename(for: subscriptionID))
        return (try? Data(contentsOf: url)) == imageData
    }

    func delete(filename: String) {
        try? FileManager.default.removeItem(at: directory.appending(path: filename))
    }
}

private extension SyncedSubscription {
    var idRecord: SyncRecordID { .subscription(id) }
}
