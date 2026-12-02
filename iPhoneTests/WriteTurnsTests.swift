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

    @Test("Writes run one at a time, in the order they were asked for, whatever their kind")
    func order() async {
        let turns = WriteTurns()
        let log = Log()
        #expect(!turns.isBusy)
        let first = Task {
            await turns.run(.write) {
                log.lines.append("write 1 starts")
                await withCheckedContinuation { log.gate = $0 }
                log.lines.append("write 1 ends")
            }
        }
        while log.gate == nil { await Task.yield() }
        #expect(turns.running == .write)

        var waiting: [Task<Void, Never>] = []
        for (name, kind) in [("rates", WriteTurns.Kind.rates), ("merge", .merge), ("write 2", .write), ("merge 2", .merge)] {
            waiting.append(Task {
                await turns.run(kind) {
                    log.lines.append("\(name) starts")
                    // Each gives the main actor away halfway: the next still waits for it.
                    await Task.yield()
                    log.lines.append("\(name) ends")
                }
            })
            // Asked for before the next one is.
            for _ in 0..<5 { await Task.yield() }
        }
        #expect(log.lines == ["write 1 starts"])

        log.gate?.resume()
        await first.value
        for task in waiting { await task.value }
        #expect(log.lines == [
            "write 1 starts", "write 1 ends", "rates starts", "rates ends", "merge starts", "merge ends",
            "write 2 starts", "write 2 ends", "merge 2 starts", "merge 2 ends",
        ])
        #expect(!turns.isBusy && turns.running == nil)
    }

    @Test("A write that throws gives the library to the next one")
    func throwing() async {
        struct Failed: Error {}
        let turns = WriteTurns()
        await #expect(throws: Failed.self) { try await turns.run(.write) { throw Failed() } }
        #expect(!turns.isBusy)
        #expect(await turns.run(.merge) { 1 } == 1)
    }

    @Test("A sync merge that comes in the middle of a save waits for it, and both are kept")
    func mergeMidSave() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let save = Task { try await library.save(draft(library, "Typed here")) }
        // The save has the library, and is reading it.
        while !library.isBusy { await Task.yield() }
        var saw: [String] = []
        _ = try await library.mergeForSync { latest, _, _ in
            saw = latest.subscriptions.map(\.name)
            var next = latest
            next.upsert(Self.one("From iCloud", in: latest))
            return (next, [], ())
        }
        let saved = try await save.value

        // It ran after the save, against what the save wrote.
        #expect(saw == ["Typed here"])
        #expect(try await store.load().subscriptions.map(\.name).sorted() == ["From iCloud", "Typed here"])
        #expect(library.subscription(saved.id) != nil && library.document.subscriptions.count == 2)
        #expect(!library.isBusy)
    }

    @Test("A second batch from iCloud that comes while one merges waits for it, and is kept")
    func mergeMidMerge() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Task {
            try await library.mergeForSync { latest, _, _ in
                var next = latest
                next.upsert(Self.one("First batch", in: latest))
                return (next, [], ())
            }
        }
        while !library.isBusy { await Task.yield() }
        var saw: [String] = []
        _ = try await library.mergeForSync { latest, _, _ in
            saw = latest.subscriptions.map(\.name)
            var next = latest
            next.upsert(Self.one("Second batch", in: latest))
            return (next, [], ())
        }
        _ = try await first.value

        #expect(saw == ["First batch"])
        #expect(try await store.load().subscriptions.map(\.name).sorted() == ["First batch", "Second batch"])
    }

    @Test("A save that comes while sync merges waits for it; one that comes while another save writes is refused")
    func saveWaitsOrIsRefused() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let merge = Task {
            try await library.mergeForSync { latest, _, _ in
                var next = latest
                next.upsert(Self.one("From iCloud", in: latest))
                return (next, [], ())
            }
        }
        while !library.isBusy { await Task.yield() }
        _ = try await library.save(draft(library, "Saved during the merge"))
        _ = try await merge.value
        #expect(try await store.load().subscriptions.map(\.name).sorted() == ["From iCloud", "Saved during the merge"])

        // A second tap of Save, while the first is writing.
        let first = Task { try await library.save(draft(library, "First tap")) }
        while !library.isBusy { await Task.yield() }
        await #expect(throws: PhoneLibrary.WriteError.busy) { try await library.save(draft(library, "Second tap")) }
        _ = try await first.value
        let names = try await store.load().subscriptions.map(\.name)
        #expect(names.contains("First tap") && !names.contains("Second tap"))
    }

    @Test("Settings changes asked for in a row are all written, in order")
    func changesInARow() async throws {
        let (library, store, root) = try await loaded()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Task { try await library.setRate(2, for: "USD") }
        let second = Task { try await library.setRate(3, for: "USD") }
        let third = Task { try await library.setRate(4, for: "GBP") }
        _ = try await (first.value, second.value, third.value)
        let rates = try await store.load().rates.rates
        #expect(rates["USD"]?.value == 3 && rates["GBP"]?.value == 4)
        #expect(!library.isBusy)
    }

    // MARK: Fixtures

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
