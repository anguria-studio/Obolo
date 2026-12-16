import Foundation
import OboloCore
import Testing

@MainActor
@Suite("Local iPhone subscription library")
struct PhoneLibraryTests {
    @Test("Add and edit survive relaunch")
    func durableChanges() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let model = makeLibrary(store: store)
        await model.load()

        var draft = model.newDraft()
        #expect(draft.currency == model.document.settings.baseCurrency)
        #expect(draft.categoryID == model.document.fallbackCategoryID)
        #expect(draft.cycle == .monthly)
        #expect(!draft.hasAnchor)
        draft.name = "  Studio  "
        draft.priceText = "12.34"
        draft.hasAnchor = true
        draft.anchorDate = day(2)
        let added = try await model.save(draft)
        #expect(added.name == "Studio")
        #expect(model.ledger.monthlyTotal == Decimal(string: "12.34"))

        let reopened = makeLibrary(store: store)
        await reopened.load()
        let stored = try #require(reopened.subscription(added.id))
        #expect(stored == added)

        var edit = reopened.editDraft(stored)
        edit.priceText = "20"
        edit.status = .cancelled
        edit.hasEndDate = true
        edit.endDate = day(27)
        let edited = try await reopened.save(edit, replacing: stored)
        #expect(edited.id == added.id)
        #expect(edited.createdAt == added.createdAt)
        #expect(edited.billingStoppedOn == day(15))
        #expect(edited.endsOn == day(27))
        #expect(reopened.ledger.monthlyTotal == 0)

        await model.load()
        #expect(model.subscription(added.id) == edited)
        #expect(model.subscription(added.id)?.price == 20)
    }

    @Test("Cancelling stops billing today and keeps the access date")
    func cancels() async throws {
        let (model, store, root) = try await filled()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = try #require(model.document.subscriptions.first)
        // The next payment, which will not be charged; today when there is none.
        #expect(model.defaultEnd(for: plan.id) == BillingDay(try #require(model.ledger.summary(id: plan.id)?.nextPayment), calendar: model.calendar))
        #expect(model.defaultEnd(for: UUID()) == day(15))
        try await model.cancel(plan.id, endsOn: day(27))
        let stored = try #require(try await store.load().subscription(id: plan.id))
        #expect(stored.status == .cancelled && stored.billingStoppedOn == day(15) && stored.endsOn == day(27))
        #expect(stored.price == plan.price && stored.priceChanges == plan.priceChanges && stored.anchorDate == plan.anchorDate)
        await #expect(throws: PhoneLibrary.WriteError.missingSubscription) { try await model.cancel(UUID(), endsOn: self.day(27)) }

        // Back again: charging, with no end.
        let back = model.reactivated(stored)
        #expect(back.status == .active && back.billingStoppedOn == nil && back.endsOn == nil && back.anchorDate == plan.anchorDate)
        #expect(model.paymentsToRestore(model.editDraft(back), replacing: stored) == 0)
        _ = try await model.save(model.editDraft(back), replacing: stored)
        #expect(model.subscription(plan.id)?.status == .active && model.subscription(plan.id)?.billingStoppedOn == nil)
        var undated = stored
        undated.anchorDate = nil
        // The known price change still supplies the renewal date.
        let restored = model.reactivated(undated)
        #expect(restored.anchorDate == nil)
        #expect(restored.billingPeriodStarts == [day(13)])
        undated.currentPriceSince = nil
        undated.priceChanges = []
        #expect(model.reactivated(undated).anchorDate == day(15))
    }

    @Test("Reactivation is a draft and flags payments during a cancellation before saving")
    func reactivationHistory() async throws {
        let (model, store, root) = try await filled()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = try #require(model.document.subscriptions.first)
        var cancelled = model.editDraft(plan)
        cancelled.priceChanges = []
        cancelled.anchorDate = try #require(BillingDay(isoDate: "2026-01-01"))
        cancelled.status = .cancelled
        cancelled.hasBillingStop = true
        cancelled.billingStopDate = try #require(BillingDay(isoDate: "2026-03-01"))
        let stopped = try await model.save(cancelled, replacing: plan)

        var draft = model.editDraft(model.reactivated(stopped))
        // March through September 1 inclusive. The test clock is September 15.
        #expect(model.paymentsToRestore(draft, replacing: stopped) == 7)
        #expect(model.ledger.summary(id: plan.id)?.paidSoFar?.count == 2)
        #expect(try await store.load().subscription(id: plan.id) == stopped)
        var unknown = stopped
        unknown.billingStoppedOn = nil
        #expect(model.paymentsToRestore(draft, replacing: unknown) == 9)
        draft.anchorDate = day(15)
        #expect(model.paymentsToRestore(draft, replacing: stopped) == 0)
        draft.hasAnchor = false
        #expect(model.paymentsToRestore(draft, replacing: stopped) == 0)
    }

    @Test("Deleting removes the row and then its logo; sync sees it as deleted")
    func deletes() async throws {
        let (model, store, root) = try await filled()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = try #require(model.document.subscriptions.first)
        let before = model.document
        let logo = root.appending(path: "Icons/\(PhoneLogoFiles.filename(for: plan.id))")
        #expect(FileManager.default.fileExists(atPath: logo.path(percentEncoded: false)))
        try await model.delete(plan.id)
        let stored = try await store.load()
        #expect(model.subscription(plan.id) == nil && stored.subscription(id: plan.id) == nil)
        #expect(model.document.subscriptions.count == before.subscriptions.count - 1)
        #expect(!FileManager.default.fileExists(atPath: logo.path(percentEncoded: false)))
        // The row's absence is all that a merge needs.
        let base = SyncedDocument(document: before), local = SyncedDocument(document: model.document)
        let merged = try SyncMerge.merge(base: base, local: local, remote: base, today: day(15).startOfDay(in: model.calendar), calendar: model.calendar)
        #expect(merged.conflicts.isEmpty && !merged.changesForRemoteStore.changes.isEmpty)
        await #expect(throws: PhoneLibrary.WriteError.missingSubscription) { try await model.delete(plan.id) }
    }

    @Test("A duplicate has its own id and logo, and the original's prices")
    func duplicates() async throws {
        let (model, _, root) = try await filled()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = try #require(model.document.subscriptions.first)
        let copy = model.duplicate(plan)
        #expect(copy.name == "Studio copy" && copy.id != plan.id && model.document.subscriptions.count == 1)
        let added = try await model.save(model.editDraft(copy), copying: plan)
        #expect(added.id == copy.id && added.price == plan.price && added.priceChanges == plan.priceChanges)
        #expect(added.icon == .image(PhoneLogoFiles.filename(for: copy.id)))
        // Deleting one leaves the other its logo.
        try await model.delete(plan.id)
        let logo = root.appending(path: "Icons/\(PhoneLogoFiles.filename(for: copy.id))")
        #expect(FileManager.default.fileExists(atPath: logo.path(percentEncoded: false)))
        // Without a file to copy it shows its letter.
        try await model.delete(copy.id)
        var missing = plan
        missing.icon = .image(PhoneLogoFiles.filename(for: UUID()))
        var draft = model.editDraft(model.duplicate(missing))
        draft.icon = missing.icon
        #expect(try await model.save(draft, copying: missing).icon == .initial)
    }

    /// One monthly subscription with a logo.
    private func filled() async throws -> (PhoneLibrary, DocumentStore, URL) {
        let root = temporaryDirectory()
        let icons = root.appending(path: "Icons", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let model = makeLibrary(store: store, logos: PhoneLogoFiles(directory: icons))
        await model.load()
        var draft = model.newDraft()
        draft.name = "Studio"
        draft.priceText = "12.34"
        draft.hasAnchor = true
        draft.anchorDate = day(2)
        draft.priceChanges = [.init(date: day(13), priceText: "20", currency: draft.currency)]
        var plan = try await model.save(draft)
        try Data("logo".utf8).write(to: icons.appending(path: PhoneLogoFiles.filename(for: plan.id)))
        var edit = model.editDraft(plan)
        edit.icon = .image(PhoneLogoFiles.filename(for: plan.id))
        plan = try await model.save(edit, replacing: plan)
        return (model, store, root)
    }

    @Test("An ordinary edit preserves a stored multi-currency price history")
    func keepsHistory() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let model = makeLibrary(store: store)
        await model.load()

        var draft = model.newDraft()
        draft.name = "History"
        draft.currency = "JPY"
        draft.priceText = "100"
        draft.hasAnchor = true
        draft.anchorDate = day(2)
        draft.priceChanges = [.init(date: day(13), priceText: "20", currency: "CAD")]
        let added = try await model.save(draft)

        var edit = model.editDraft(added)
        edit.notes = "Keep both currencies and effective dates"
        let edited = try await model.save(edit, replacing: added)
        #expect(edited.priceChanges == added.priceChanges)
        #expect(edited.currentPriceSince == added.currentPriceSince)
        #expect(edited.price == added.price)
        #expect(edited.currency == added.currency)
        #expect(model.currencyChoices.contains("JPY"))
    }

    @Test("Stale editors cannot replace a newer edit or recreate a deleted row")
    func staleEdits() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let model = makeLibrary(store: store)
        await model.load()

        var draft = model.newDraft()
        draft.name = "Original"
        draft.priceText = "15"
        let added = try await model.save(draft)
        var staleDraft = model.editDraft(added)
        staleDraft.name = "Stale"

        var changed = try await store.load()
        changed.subscriptions[0].name = "Updated"
        try await store.save(changed)
        await #expect(throws: PhoneLibrary.WriteError.changedSubscription) {
            try await model.save(staleDraft, replacing: added)
        }
        #expect(model.subscription(added.id)?.name == "Updated")

        changed.subscriptions = []
        try await store.save(changed)
        await #expect(throws: PhoneLibrary.WriteError.missingSubscription) {
            try await model.save(staleDraft, replacing: added)
        }
        #expect(try await store.load().subscriptions.isEmpty)
        #expect(model.document.subscriptions.isEmpty)
    }

    @Test("An unreadable store stays intact when saving and can be reloaded after repair")
    func unreadableDocument() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: DocumentStore.fileName)
        let model = makeLibrary(store: DocumentStore(url: url))
        await model.load()

        // Valid header, invalid body: the lightweight header check in DocumentStore.save
        // would accept it, so the library must first read the entire document.
        let invalidBody = Data(#"{"version":1,"subscriptions":"broken"}"#.utf8)
        try invalidBody.write(to: url)
        var draft = model.newDraft()
        draft.name = "New"
        draft.priceText = "10"
        await #expect(throws: DecodingError.self) {
            try await model.save(draft)
        }
        #expect(model.loadError != nil)
        #expect(try Data(contentsOf: url) == invalidBody)
        #expect(model.document.subscriptions.isEmpty)

        try FileManager.default.removeItem(at: url)
        await model.load()
        #expect(model.loadError == nil)
        try await model.save(draft)
        #expect(model.document.subscriptions.count == 1)
    }

    @Test("A blank draft writes nothing and newer documents stay untouched")
    func blankDraftAndNewerDocument() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: DocumentStore.fileName)
        let model = makeLibrary(store: DocumentStore(url: url))
        await model.load()

        await #expect(throws: PhoneLibrary.WriteError.invalidDraft) {
            try await model.save(model.newDraft())
        }
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = Data(("{\"version\":" + String(StoreDocument.currentVersion + 1) + "}").utf8)
        try data.write(to: url)
        await model.load()
        #expect(model.loadError?.contains("newer version") == true)

        var draft = model.newDraft()
        draft.name = "New"
        draft.priceText = "10"
        await #expect(throws: PhoneLibrary.WriteError.notLoaded) {
            try await model.save(draft)
        }
        #expect(try Data(contentsOf: url) == data)
    }

    @Test("A comma decimal in a non-base currency survives disk storage")
    func localizedPrice() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let model = makeLibrary(store: store)
        await model.load()

        var draft = model.newDraft()
        draft.name = "Swiss subscription"
        draft.currency = "CHF"
        draft.priceText = "23,45"
        let saved = try await model.save(draft)
        #expect(saved.price == Decimal(string: "23.45"))
        #expect(try await store.load().subscription(id: saved.id) == saved)
        #expect(model.ledger.missingRateCount == 1)
    }

    private func makeLibrary(store: DocumentStore, logos: PhoneLogoFiles = .standard) -> PhoneLibrary {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        // Nothing is ever asked over the network.
        return PhoneLibrary(
            store: store, logos: logos, rateService: RatesOffline(), defaults: UserDefaults(suiteName: UUID().uuidString)!, calendar: calendar
        ) {
            day(15).startOfDay(in: calendar)
        }
    }

    private func day(_ day: Int) -> BillingDay {
        BillingDay(isoDate: "2026-09-" + String(format: "%02d", day))!
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }
}
