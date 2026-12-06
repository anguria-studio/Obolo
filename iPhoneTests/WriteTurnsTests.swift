import Foundation
import OboloCore
import Testing

@MainActor
@Suite("The library's writes, one at a time")
struct WriteTurnsTests {
    /// What the writes did, in order, and the gate that holds the first one open.
    @MainActor
    private final class Log {
        var lines: [String] = []
        var gate: CheckedContinuation<Void, Never>?
    }

    @Test("Writes run one at a time, in the order they were asked for")
    func order() async {
        let turns = WriteTurns()
        let log = Log()
        #expect(!turns.isBusy)
        let first = Task {
            await turns.run {
                log.lines.append("write 1 starts")
                await withCheckedContinuation { log.gate = $0 }
                log.lines.append("write 1 ends")
            }
        }
        while log.gate == nil { await Task.yield() }
        #expect(turns.isBusy)

        var waiting: [Task<Void, any Error>] = []
        for name in ["rates", "merge", "write 2", "merge 2"] {
            waiting.append(await request {
                await turns.run {
                    log.lines.append("\(name) starts")
                    // Each gives the main actor away halfway: the next still waits for it.
                    await Task.yield()
                    log.lines.append("\(name) ends")
                }
            })
        }
        #expect(log.lines == ["write 1 starts"])

        log.gate?.resume()
        await first.value
        for task in waiting { _ = await task.result }
        #expect(log.lines == [
            "write 1 starts", "write 1 ends", "rates starts", "rates ends", "merge starts", "merge ends",
            "write 2 starts", "write 2 ends", "merge 2 starts", "merge 2 ends",
        ])
        #expect(!turns.isBusy)
    }

    @Test("A write that throws gives the library to the next one")
    func throwing() async {
        struct Failed: Error {}
        let turns = WriteTurns()
        await #expect(throws: Failed.self) { try await turns.run { throw Failed() } }
        #expect(!turns.isBusy)
        #expect(await turns.run { 1 } == 1)
    }

    @Test("A sync merge queued after a save sees the saved subscription")
    func mergeAfterSave() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let (save, merge) = await withHeldTurn(library.turns) {
            let save = await request { try await library.save(draft(library, "Typed here")) }
            let merge = await request {
                try await library.mergeForSync { latest, _, _ in
                    var next = latest
                    next.upsert(Self.one("From iCloud", in: latest))
                    return (next, [], latest.subscriptions.map(\.name), nil)
                }
            }
            return (save, merge)
        }
        let saved = try await save.value

        #expect(try await merge.value == ["Typed here"])
        #expect(try await store.load().subscriptions.map(\.name).sorted() == ["From iCloud", "Typed here"])
        #expect(library.subscription(saved.id) != nil && library.document.subscriptions.count == 2)
        #expect(!library.isBusy)
    }

    @Test("A second iCloud merge sees the first merge's changes")
    func mergeAfterMerge() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let (first, second) = await withHeldTurn(library.turns) {
            let first = await request {
                try await library.mergeForSync { latest, _, _ in
                    var next = latest
                    next.upsert(Self.one("First batch", in: latest))
                    return (next, [], (), nil)
                }
            }
            let second = await request {
                try await library.mergeForSync { latest, _, _ in
                    var next = latest
                    next.upsert(Self.one("Second batch", in: latest))
                    return (next, [], latest.subscriptions.map(\.name), nil)
                }
            }
            return (first, second)
        }

        _ = try await first.value
        #expect(try await second.value == ["First batch"])
        #expect(try await store.load().subscriptions.map(\.name).sorted() == ["First batch", "Second batch"])
    }

    @Test("A conflict choice saves its receipt when the queued merge leaves the library unchanged")
    func receiptForUnchangedLibrary() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let result = SyncMergeResult(
            document: SyncedDocument(document: library.document), conflicts: [],
            changesForLocalStore: SyncChangeSet(changes: []), changesForRemoteStore: SyncChangeSet(changes: [])
        )
        let receipt = CloudConflictChoiceReceipt(id: id, recordID: .preferences, merge: result)
        _ = try await library.mergeForSync { latest, _, _ in (latest, [], (), receipt) }
        let saved = try #require(try await store.loadCloudConflictChoice(id))
        #expect(saved.receipt == receipt)
        #expect(saved.document == library.document)
    }

    @Test("A save queued after an iCloud merge preserves both changes")
    func saveAfterMerge() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let (merge, save) = await withHeldTurn(library.turns) {
            let merge = await request {
                try await library.mergeForSync { latest, _, _ in
                    var next = latest
                    next.upsert(Self.one("From iCloud", in: latest))
                    return (next, [], (), nil)
                }
            }
            let save = await request { try await library.save(draft(library, "Saved after the merge")) }
            return (merge, save)
        }
        _ = try await (merge.value, save.value)
        #expect(try await store.load().subscriptions.map(\.name).sorted() == ["From iCloud", "Saved after the merge"])
    }

    @Test("Saves, cancellations and deletions wait for earlier writes and see their changes")
    func subscriptionWritesInARow() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = draft(library, "First save")
        let second = draft(library, "Second save")
        let firstID = try #require(first.subscription()?.id)
        let secondID = try #require(second.subscription()?.id)
        let endsOn = try #require(BillingDay(isoDate: "2026-09-20"))

        let (saveFirst, saveSecond, cancel, delete) = await withHeldTurn(library.turns) {
            let saveFirst = await request { try await library.save(first) }
            let saveSecond = await request { try await library.save(second) }
            let cancel = await request { try await library.cancel(secondID, endsOn: endsOn) }
            let delete = await request { try await library.delete(firstID) }
            #expect(library.document.subscriptions.isEmpty)
            return (saveFirst, saveSecond, cancel, delete)
        }

        _ = try await (saveFirst.value, saveSecond.value, cancel.value, delete.value)
        let document = try await store.load()
        #expect(document.subscriptions.map(\.id) == [secondID])
        #expect(document.subscription(id: secondID)?.status == .cancelled)
        #expect(document.subscription(id: secondID)?.endsOn == endsOn)
        #expect(library.document == document)
        #expect(!library.isBusy)
    }

    @Test("Settings changes asked for in a row are all written, in order")
    func changesInARow() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let (first, second, third) = await withHeldTurn(library.turns) {
            let first = await request { try await library.setRate(2, for: "USD") }
            let second = await request { try await library.setRate(3, for: "USD") }
            let third = await request { try await library.setRate(4, for: "GBP") }
            return (first, second, third)
        }
        _ = try await (first.value, second.value, third.value)
        let rates = try await store.load().rates.rates
        #expect(rates["USD"]?.value == 3 && rates["GBP"]?.value == 4)
        #expect(!library.isBusy)
    }

    // MARK: Fixtures

    /// Blocks the queue until the test has submitted all the writes it wants to order.
    private func withHeldTurn<Value>(_ turns: WriteTurns, _ enqueue: () async -> Value) async -> Value {
        let gate = Log()
        let active = Task {
            await turns.run {
                await withCheckedContinuation { gate.gate = $0 }
            }
        }
        while gate.gate == nil { await Task.yield() }
        let value = await enqueue()
        gate.gate?.resume()
        await active.value
        return value
    }

    /// Lets one operation request a turn before the next starts.
    private func request<Value: Sendable>(_ work: @escaping @MainActor () async throws -> Value) async -> Task<Value, any Error> {
        var started = false
        let task = Task {
            started = true
            return try await work()
        }
        while !started { await Task.yield() }
        return task
    }

    private func loaded() async throws -> (PhoneLibrary, DocumentStore, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = BillingDay(isoDate: "2026-09-15")!.startOfDay(in: calendar)
        // Nothing is ever asked over the network.
        let library = PhoneLibrary(
            store: store, logos: PhoneLogoFiles(directory: root.appending(path: "Icons", directoryHint: .isDirectory)),
            rateService: RatesOffline(), defaults: UserDefaults(suiteName: UUID().uuidString)!, calendar: calendar
        ) { now }
        await library.load()
        try #require(library.isLoaded && library.loadError == nil)
        return (library, store, root)
    }

    private static func one(_ name: String, in document: StoreDocument) -> Subscription {
        Subscription(
            name: name, categoryID: document.fallbackCategoryID, price: 5, currency: document.settings.baseCurrency, cycle: .monthly,
            createdAt: DocumentStore.storedDate(Date(timeIntervalSince1970: 1_796_000_000))
        )
    }
}

@MainActor
private func draft(_ library: PhoneLibrary, _ name: String) -> SubscriptionDraft {
    var draft = library.newDraft()
    draft.name = name
    draft.priceText = "5"
    return draft
}
