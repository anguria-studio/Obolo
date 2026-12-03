import Foundation
import OboloCore
import Testing

/// No connection.
struct RatesOffline: RateFetching {
    func fetch(base: String, symbols: [String]) async throws -> (asOf: Date, ratesToBase: [String: Decimal]) {
        throw RateService.Failure.offline
    }
}

/// Answers from memory, remembers what it was asked, and can be held back.
actor RatesStub: RateFetching {
    struct Request: Equatable {
        let base: String
        let symbols: [String]
    }

    private(set) var requests: [Request] = []
    private var rates: [String: Decimal]
    private var asOf: Date
    private var fails = false
    private var isHeld = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ rates: [String: Decimal], asOf: Date) {
        self.rates = rates
        self.asOf = asOf
    }

    func set(_ rates: [String: Decimal], asOf: Date) { (self.rates, self.asOf) = (rates, asOf) }
    func fail(_ fails: Bool) { self.fails = fails }
    func hold() { isHeld = true }

    func release() {
        isHeld = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func fetch(base: String, symbols: [String]) async throws -> (asOf: Date, ratesToBase: [String: Decimal]) {
        requests.append(Request(base: base, symbols: symbols))
        if isHeld { await withCheckedContinuation { waiting.append($0) } }
        if fails { throw RateService.Failure.offline }
        return (asOf, rates.filter { symbols.contains($0.key) })
    }
}

@MainActor
@Suite("Automatic rates on the phone")
struct PhoneRatesTests {
    /// A library on a day that can move, with dollars in it unless told otherwise.
    @MainActor
    private final class Fixture {
        var now = Date(timeIntervalSince1970: 1_796_000_000)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let store: DocumentStore
        let stub: RatesStub
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        static let friday = Date(timeIntervalSince1970: 1_795_900_000)

        init(currencies: [String] = ["USD"], rates: RateTable = RateTable(base: "EUR"), isOn: Bool = true) async throws {
            store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
            stub = RatesStub(["USD": Decimal(string: "0.9")!, "CHF": Decimal(string: "1.1")!], asOf: Self.friday)
            var document = StoreDocument(
                subscriptions: currencies.enumerated().map {
                    Subscription(name: "Plan \($0.offset)", categoryID: Category.seeded[0].id, price: 10, currency: $0.element, cycle: .monthly)
                },
                categories: Category.seeded, rates: rates, settings: Settings(baseCurrency: "EUR")
            )
            document.settings.autoUpdateRates = isOn
            try await store.save(document)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func library() -> PhoneLibrary {
            PhoneLibrary(store: store, rateService: stub, defaults: defaults) { [unowned self] in now }
        }

        /// Opened, with whatever its opening asked for answered.
        func opened() async -> PhoneLibrary {
            let library = library()
            await library.load()
            await settle(library)
            return library
        }

        func settle(_ library: PhoneLibrary) async {
            for _ in 0..<20 { await Task.yield() }
            await library.refreshRates()
            try? await Task.sleep(for: .milliseconds(80))
        }

        var modified: Date? { (try? FileManager.default.attributesOfItem(atPath: store.url.path(percentEncoded: false)))?[.modificationDate] as? Date }
    }

    @Test("Opening asks once, for the currencies in use and nothing else, and keeps the answer")
    func opening() async throws {
        let fixture = try await Fixture(currencies: ["usd", "CHF", "EUR", "USD"])
        let library = await fixture.opened()
        #expect(await fixture.stub.requests == [.init(base: "EUR", symbols: ["CHF", "USD"])])
        let stored = try await fixture.store.load().rates
        #expect(stored.rate(for: "USD") == Decimal(string: "0.9") && stored.source(for: "USD") == .automatic)
        #expect(stored.automaticAsOf == Fixture.friday && stored.lastCheckedAt == DocumentStore.storedDate(fixture.now))
        #expect(library.document.rates == stored && library.ledger.missingRateCount == 0)
        // Again within the day, and from a relaunch: no more.
        fixture.now += 3600
        await library.refreshRates()
        _ = await fixture.opened()
        #expect(await fixture.stub.requests.count == 1)
        fixture.now += 24 * 3600
        await library.refreshRates()
        #expect(await fixture.stub.requests.count == 2)
    }

    @Test("Nothing to convert, or the switch off, asks nothing, forced or not")
    func neverAsks() async throws {
        let euros = try await Fixture(currencies: ["EUR"])
        await euros.opened().refreshRates(force: true)
        #expect(await euros.stub.requests.isEmpty)
        let off = try await Fixture(isOn: false)
        let library = await off.opened()
        await library.refreshRates(force: true)
        var draft = library.newDraft()
        draft.name = "Francs"
        draft.priceText = "5"
        draft.currency = "CHF"
        try await library.save(draft)
        await off.settle(library)
        #expect(await off.stub.requests.isEmpty)
    }

    @Test("A typed rate is never overwritten")
    func typed() async throws {
        var rates = RateTable(base: "EUR")
        rates.setRate(2, for: "USD", updatedAt: .distantPast)
        let fixture = try await Fixture(currencies: ["USD", "CHF"], rates: rates)
        let library = await fixture.opened()
        #expect(library.document.rates.rate(for: "USD") == 2 && library.document.rates.source(for: "USD") == .manual)
        #expect(library.document.rates.rate(for: "CHF") == Decimal(string: "1.1"))
    }

    @Test("A failure leaves the stored rates alone, and is asked again next time")
    func failure() async throws {
        let fixture = try await Fixture()
        await fixture.stub.fail(true)
        let before = try await fixture.store.load()
        let library = await fixture.opened()
        #expect(try await fixture.store.load() == before && library.document == before && library.loadError == nil)
        await fixture.stub.fail(false)
        await library.refreshRates()
        #expect(library.document.rates.hasRate(for: "USD"))
    }

    @Test("An answer that changes nothing writes nothing, and still counts as the day's")
    func unchanged() async throws {
        let fixture = try await Fixture()
        let library = await fixture.opened()
        let written = fixture.modified, stored = try await fixture.store.load()
        fixture.now += 25 * 3600
        await library.refreshRates()
        #expect(await fixture.stub.requests.count == 2)
        #expect(fixture.modified == written && library.document == stored)
        fixture.now += 3600
        await library.refreshRates()
        _ = await fixture.opened()
        #expect(await fixture.stub.requests.count == 2)
    }

    @Test("A currency without a rate is asked for at once")
    func newCurrency() async throws {
        let fixture = try await Fixture()
        let library = await fixture.opened()
        var draft = library.newDraft()
        draft.name = "Francs"
        draft.priceText = "5"
        draft.currency = "CHF"
        try await library.save(draft)
        await fixture.settle(library)
        #expect(await fixture.stub.requests.last == .init(base: "EUR", symbols: ["CHF", "USD"]))
        #expect(library.document.rates.hasRate(for: "CHF") && library.document.subscriptions.count == 2)
        // One that has its rate already asks nothing.
        let count = await fixture.stub.requests.count
        var dollars = library.newDraft()
        dollars.name = "Dollars"
        dollars.priceText = "5"
        dollars.currency = "USD"
        try await library.save(dollars)
        await fixture.settle(library)
        #expect(await fixture.stub.requests.count == count)
    }

    @Test("A forced refresh is never swallowed by the one in the air, and nothing blocks a save")
    func queued() async throws {
        let fixture = try await Fixture()
        await fixture.stub.hold()
        let library = fixture.library()
        await library.load()
        for _ in 0..<50 where await fixture.stub.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let same = Task { await library.refreshRates() }
        let forced = Task { await library.refreshRates(force: true) }
        // While it waits for an answer, the library can be written.
        var draft = library.newDraft()
        draft.name = "Euros"
        draft.priceText = "5"
        try await library.save(draft)
        #expect(library.document.subscriptions.count == 2)
        await fixture.stub.release()
        await same.value
        await forced.value
        #expect(await fixture.stub.requests.count == 2)
        let stored = try await fixture.store.load()
        #expect(stored.subscriptions.count == 2 && stored.rates.hasRate(for: "USD"))
    }

    @Test("A rate typed in the form is saved with its subscription until the ECB supplies one")
    func typedInTheForm() async throws {
        let fixture = try await Fixture(currencies: ["CHF", "CHF"])
        await fixture.stub.fail(true)
        let library = await fixture.opened()
        #expect(library.ledger.missingRateCount == 2)
        let plan = try #require(library.document.subscriptions.first)
        // The subscription itself need not change.
        try await library.save(library.editDraft(plan), replacing: plan, rate: (currency: "chf", base: "EUR", value: 2))
        let stored = try await fixture.store.load()
        #expect(stored.rates.rate(for: "CHF") == 2 && stored.rates.source(for: "CHF") == .provisional)
        #expect(stored == library.document && library.ledger.missingRateCount == 0)
        // Zero is no rate, the base has none, and a save that fails leaves none behind.
        try await library.save(library.editDraft(plan), replacing: plan, rate: (currency: "USD", base: "EUR", value: 0))
        try await library.save(library.editDraft(plan), replacing: plan, rate: (currency: "EUR", base: "EUR", value: 3))
        try await library.save(library.editDraft(plan), replacing: plan, rate: (currency: "GBP", base: "USD", value: 3))
        try await library.save(library.editDraft(plan), replacing: plan, rate: (currency: "CHF", base: "EUR", value: 3))
        var broken = library.editDraft(plan)
        broken.name = ""
        await #expect(throws: PhoneLibrary.WriteError.invalidDraft) {
            try await library.save(broken, replacing: plan, rate: (currency: "GBP", base: "EUR", value: 3))
        }
        #expect(library.document.rates == stored.rates)
        await fixture.stub.fail(false)
        await library.refreshRates(force: true)
        #expect(library.document.rates.rate(for: "CHF") == Decimal(string: "1.1"))
        #expect(library.document.rates.source(for: "CHF") == .automatic)
        try await library.setRate(3, for: "CHF")
        await library.refreshRates(force: true)
        #expect(library.document.rates.rate(for: "CHF") == 3)
        #expect(library.document.rates.source(for: "CHF") == .manual)
    }

    @Test("Rates to a base that changed while they were in the air are dropped")
    func changedBase() async throws {
        let fixture = try await Fixture()
        await fixture.stub.hold()
        let library = fixture.library()
        await library.load()
        for _ in 0..<50 where await fixture.stub.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        var moved = try await fixture.store.load()
        moved.settings.baseCurrency = "GBP"
        moved.rates = RateTable(base: "GBP")
        try await fixture.store.save(moved)
        await fixture.stub.release()
        await library.refreshRates()
        #expect(try await fixture.store.load().rates == moved.rates)
    }
}
