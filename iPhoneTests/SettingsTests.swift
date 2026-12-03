import Foundation
import OboloCore
import Testing

@MainActor
@Suite("Settings on the phone")
struct SettingsTests {
    private static let locale = Locale(identifier: "en_GB")
    private static let now = Date(timeIntervalSince1970: 1_796_000_000)

    /// A library with a typed rate, a downloaded one and a currency without any.
    private func library(stub: RatesStub? = nil, isOn: Bool = true) async throws -> (PhoneLibrary, DocumentStore, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        var rates = RateTable(base: "EUR", automaticAsOf: Self.now, lastCheckedAt: Self.now)
        rates.applyAutomatic(["USD": Decimal(string: "0.861")!], asOf: Self.now, checkedAt: Self.now)
        rates.setRate(Decimal(string: "1.075")!, for: "CHF", updatedAt: Self.now)
        func one(_ name: String, _ currency: String, _ category: Int) -> Subscription {
            Subscription(name: name, categoryID: Category.seeded[category].id, price: 10, currency: currency, cycle: .monthly)
        }
        var document = StoreDocument(
            subscriptions: [one("Euros", "EUR", 0), one("Dollars", "USD", 0), one("Pounds", "GBP", 1)],
            categories: Category.seeded, rates: rates, settings: Settings(baseCurrency: "EUR")
        )
        document.settings.autoUpdateRates = isOn
        try await store.save(document)
        let library = PhoneLibrary(
            store: store, rateService: stub ?? RatesStub([:], asOf: Self.now), defaults: UserDefaults(suiteName: UUID().uuidString)!
        ) { Self.now }
        await library.load()
        return (library, store, root)
    }

    // MARK: Base currency

    @Test("A change of base keeps typed rates, drops downloaded ones and asks again at once")
    func base() async throws {
        let stub = RatesStub(["EUR": Decimal(string: "1.16")!, "GBP": Decimal(string: "1.33")!], asOf: Self.now)
        let (library, store, root) = try await library(stub: stub)
        defer { try? FileManager.default.removeItem(at: root) }
        let before = library.document.subscriptions
        try await library.setBaseCurrency("usd")
        // Nothing about the subscriptions changes; the base's own rate goes with the change.
        #expect(library.document.settings.baseCurrency == "USD" && library.document.subscriptions == before)
        #expect(library.document.rates.base == "USD" && library.document.rates.source(for: "CHF") == .manual)
        #expect(library.document.rates.rates["USD"] == nil)
        await library.refreshRates()
        try await Task.sleep(for: .milliseconds(80))
        #expect(await stub.requests.last == .init(base: "USD", symbols: ["EUR", "GBP"]))
        #expect(library.document.rates.rate(for: "EUR") == Decimal(string: "1.16"))
        #expect(try await store.load() == library.document)
        // The same one again changes nothing.
        let count = await stub.requests.count
        try await library.setBaseCurrency("USD")
        #expect(await stub.requests.count == count)
    }

    @Test("Offline, foreign prices have no rate until one comes")
    func offlineBase() async throws {
        let stub = RatesStub([:], asOf: Self.now)
        await stub.fail(true)
        let (library, _, root) = try await library(stub: stub)
        defer { try? FileManager.default.removeItem(at: root) }
        try await library.setBaseCurrency("USD")
        await library.refreshRates()
        try await Task.sleep(for: .milliseconds(80))
        #expect(library.document.settings.baseCurrency == "USD" && library.ledger.fixableCount == 3)
        #expect(library.rateRefreshState == .failed("Obolo has no connection."))
        await stub.fail(false)
        await stub.set(["EUR": 1, "GBP": 1], asOf: Self.now)
        await library.refreshRates(force: true)
        #expect(library.rateRefreshState == .idle && library.document.rates.hasRate(for: "EUR"))
    }

    // MARK: Rates

    @Test("The switch off asks nothing, and on asks at once")
    func automatic() async throws {
        let stub = RatesStub(["GBP": 1, "USD": 1], asOf: Self.now)
        let (library, store, root) = try await library(stub: stub, isOn: false)
        defer { try? FileManager.default.removeItem(at: root) }
        await library.refreshRates(force: true)
        #expect(await stub.requests.isEmpty)
        try await library.setAutoUpdateRates(true)
        #expect(try await store.load().settings.autoUpdateRates)
        await library.refreshRates()
        try await Task.sleep(for: .milliseconds(80))
        #expect(await !stub.requests.isEmpty && library.document.rates.hasRate(for: "GBP"))
        try await library.setAutoUpdateRates(false)
        #expect(!library.document.settings.autoUpdateRates)
    }

    @Test("A rate is typed, removed, or given up for the downloaded one")
    func rates() async throws {
        let stub = RatesStub(["CHF": 1, "USD": 1, "GBP": 1], asOf: Self.now)
        let (library, store, root) = try await library(stub: stub)
        defer { try? FileManager.default.removeItem(at: root) }
        await library.refreshRates()
        try await library.setRate(2, for: "GBP")
        #expect(library.document.rates.rate(for: "GBP") == 2 && library.document.rates.source(for: "GBP") == .manual)
        // Not above zero, or for the base: the old one stays.
        try await library.setRate(0, for: "GBP")
        try await library.setRate(-1, for: "GBP")
        try await library.setRate(3, for: "EUR")
        #expect(library.document.rates.rate(for: "GBP") == 2 && library.document.rates.rate(for: "EUR") == 1)
        try await library.removeRate(for: "CHF")
        #expect(!library.document.rates.hasRate(for: "CHF"))
        try await library.useAutomaticRate(for: "GBP")
        await library.refreshRates()
        try await Task.sleep(for: .milliseconds(80))
        #expect(library.document.rates.source(for: "GBP") == .automatic && library.document.rates.rate(for: "GBP") == 1)
        #expect(try await store.load() == library.document)
        // Two at once are two changes.
        async let first: Void = library.setRate(4, for: "GBP")
        async let second: Void = library.setRate(5, for: "CHF")
        try await first
        try await second
        #expect(library.document.rates.rate(for: "GBP") == 4 && library.document.rates.rate(for: "CHF") == 5)
    }

    @Test("The page lists what is stored, what is used without a rate, and one being added")
    func rows() async throws {
        let (library, _, root) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let rows = RateRow.rows(document: library.document, locale: Self.locale)
        #expect(rows.map(\.code) == ["CHF", "GBP", "USD"])
        #expect(rows.map(\.name) == ["Swiss Franc", "British Pound", "US Dollar"])
        #expect(rows.map(\.detail) == ["CHF · yours", "GBP", "USD · ECB"])
        #expect(rows.map(\.value) == ["1.075", nil, "0.861"] && rows.map(\.isTyped) == [true, false, false])
        #expect(RateRow.rows(document: library.document, adding: "JPY", locale: Self.locale).map(\.code) == ["CHF", "GBP", "JPY", "USD"])
        #expect(RateRow.text(Decimal(string: "1234.5678912")!, locale: Locale(identifier: "it_IT")) == "1234,567891")
        #expect(RateRow.plural(of: "EUR", locale: Self.locale) == "euros" && RateRow.plural(of: "USD", locale: Self.locale) == "US dollars")
    }

    @Test("The line about the last refresh, and the failure that takes its place")
    func status() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        func day(_ day: Int, hour: Int = 8) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: 12))! }
        func status(_ state: PhoneLibrary.RateRefreshState, checked: Date?, asOf: Date?) -> RateStatus {
            RateStatus(state: state, checkedAt: checked, asOf: asOf, today: day(4, hour: 20), calendar: calendar, locale: Self.locale)
        }
        let today = status(.idle, checked: day(4), asOf: day(3))
        #expect(today.title == "Updated today, 08:12" && today.detail == "ECB rates of 3 Dec" && !today.isFailure)
        #expect(status(.idle, checked: day(3), asOf: day(3)).title == "Updated yesterday")
        let never = status(.idle, checked: nil, asOf: nil)
        #expect(never.title == "Not checked yet" && never.detail == nil)
        let failed = status(.failed("Obolo has no connection."), checked: day(4), asOf: day(3))
        #expect(failed.title == "Updated today, 08:12" && failed.detail == "Obolo has no connection." && failed.isFailure)
    }

    // MARK: Categories

    @Test("A category is renamed, trimmed, and an empty name keeps the old")
    func rename() async throws {
        let (library, store, root) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = Category.seeded[0].id
        try await library.renameCategory(id, to: "  Films \n")
        #expect(library.document.category(id: id)?.name == "Films")
        try await library.renameCategory(id, to: "   ")
        try await library.renameCategory(UUID(), to: "Nothing")
        #expect(library.document.category(id: id)?.name == "Films" && library.document.categories.count == Category.seeded.count)
        try await library.setCategoryHue(.lime, of: id)
        #expect(library.document.category(id: id)?.tint == .lime && library.document.category(id: id)?.sortOrder == 0)
        #expect(try await store.load() == library.document)
        // What is drawn from it follows.
        #expect(library.ledger.summaries.first { $0.name == "Euros" }?.category.name == "Films")
    }

    @Test("A new category comes last, with the next hue")
    func add() async throws {
        let (library, store, root) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let new = try await library.addCategory()
        #expect(new.name == "New category" && new.tint == CategoryHue.roundRobin(Category.seeded.count))
        #expect(library.document.orderedCategories.last == new && library.document.categories.count == Category.seeded.count + 1)
        #expect(try await store.load() == library.document)
    }

    @Test("Moving rewrites every position")
    func move() async throws {
        let (library, _, root) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = Category.seeded.map(\.name)
        func order() -> [String] { library.document.orderedCategories.map(\.name) }
        // Down, as SwiftUI counts it: before the row that is there.
        try await library.moveCategory(from: 0, to: 3)
        #expect(order() == [names[1], names[2], names[0]] + names[3...])
        try await library.moveCategory(from: 2, to: 0)
        #expect(order() == names)
        try await library.moveCategory(from: 11, to: 0)
        #expect(order() == [names[11]] + names[..<11])
        #expect(library.document.orderedCategories.map(\.sortOrder) == Array(0..<12))
        // To where it is, or out of the list, changes nothing.
        let before = library.document
        try await library.moveCategory(from: 4, to: 4)
        try await library.moveCategory(from: 4, to: 5)
        try await library.moveCategory(from: 40, to: 0)
        #expect(library.document == before)
    }

    @Test("A deleted category's subscriptions move to the fallback, whatever it is called")
    func delete() async throws {
        let (library, store, root) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let streaming = Category.seeded[0]
        try await library.renameCategory(Category.fallbackID, to: "Misc")
        #expect(library.document.canDelete(streaming) && library.document.reasonToKeep(streaming) == nil)
        #expect(library.document.deleteMessage(for: streaming) == "Its 2 subscriptions move to Misc.")
        #expect(library.document.deleteMessage(for: Category.seeded[1]) == "Its 1 subscription moves to Misc.")
        #expect(library.document.deleteMessage(for: Category.seeded[2]) == "This category has no subscriptions.")
        #expect(try await library.deleteCategory(streaming.id))
        #expect(library.document.category(id: streaming.id) == nil)
        #expect(library.document.subscriptions.map(\.categoryID) == [Category.fallbackID, Category.fallbackID, Category.seeded[1].id])
        #expect(try await store.load() == library.document)
    }

    @Test("The fallback and the last one stay, with the Mac's reason")
    func refusedDeletes() async throws {
        let (library, _, root) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let fallback = try #require(library.document.category(id: Category.fallbackID))
        #expect(!library.document.canDelete(fallback))
        #expect(library.document.reasonToKeep(fallback) == "Subscriptions from a deleted category move here, so it cannot be deleted.")
        let before = library.document
        #expect(try await !library.deleteCategory(fallback.id))
        #expect(try await !library.deleteCategory(UUID()) || library.document == before)
        #expect(library.document == before)
        var alone = library.document
        alone.categories = [Category(name: "Only", tint: .blue, sortOrder: 0)]
        #expect(alone.reasonToKeep(alone.categories[0]) == "The last category cannot be deleted.")
    }
}
