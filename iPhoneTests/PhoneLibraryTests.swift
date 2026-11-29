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

    private func makeLibrary(store: DocumentStore) -> PhoneLibrary {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return PhoneLibrary(store: store, calendar: calendar) {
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
