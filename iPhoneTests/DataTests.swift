import Foundation
import OboloCore
import Testing

@MainActor
@Suite("Import, export and backup on the phone")
struct DataTests {
    private static let now = Date(timeIntervalSince1970: 1_796_000_000)

    private struct Fixture {
        let library: PhoneLibrary
        let store: DocumentStore
        let stub: RatesStub
        let root: URL
    }

    private func fixture(isOn: Bool = true) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        var rates = RateTable(base: "EUR")
        rates.setRate(2, for: "USD", updatedAt: Self.now)
        var document = StoreDocument(
            subscriptions: [Subscription(
                name: "Netflix", categoryID: Category.seeded[0].id, price: 13, currency: "EUR", cycle: .monthly,
                createdAt: DocumentStore.storedDate(Self.now)
            )],
            categories: Category.seeded, rates: rates, settings: Settings(baseCurrency: "EUR")
        )
        document.settings.autoUpdateRates = isOn
        document.settings.hasCompletedFirstRun = false
        try await store.save(document)
        let stub = RatesStub(["CHF": Decimal(string: "1.1")!], asOf: Self.now)
        let library = PhoneLibrary(
            store: store, logos: PhoneLogoFiles(directory: root.appending(path: "Icons", directoryHint: .isDirectory)),
            rateService: stub, defaults: UserDefaults(suiteName: UUID().uuidString)!
        ) { Self.now }
        await library.load()
        return Fixture(library: library, store: store, stub: stub, root: root)
    }

    private static let csv = Data("""
    Name,Price,Currency,Billing cycle,Category,First payment,Shoe size
    Basic-Fit,14.99,EUR,Monthly,Fitness & health,2026-01-12,red
    Esim,7.99,EUR,Monthly,Mobile,,blue
    Netflix,13.99,EUR,Monthly,Streaming,2025-03-01,green
    Franc plan,5,CHF,Monthly,Software,2026-02-01,white
    ,9.99,EUR,Monthly,Music,2026-02-01,black
    """.utf8)

    // MARK: Import

    @Test("The preview ticks what is new, leaves duplicates off and refuses errors")
    func preview() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let preview = try fixture.library.previewImport(Self.csv, named: "subs.csv")
        let selection = ImportPreviewSelection(preview: preview, document: fixture.library.document)
        let lines = preview.rows.map(\.lineNumber)
        #expect(preview.rows.count == 5 && preview.unmatchedColumns == ["Shoe size"] && preview.sourceName == "subs.csv")
        #expect(selection.selected == [lines[0], lines[1], lines[3]] && selection.errorCount == 1)
        #expect(selection.selectedNewCategories == ["Mobile"])
        let flags = preview.rows.map { ImportRowFlag($0, isDuplicate: selection.detailsByLine[$0.lineNumber]?.knownSubscription != nil)?.text }
        #expect(flags == [nil, "No first payment", "Already in Obolo", nil, "No name"])
        selection.setSelected(lines[4], to: true)
        #expect(!selection.selected.contains(lines[4]))
        selection.selectAll(true)
        #expect(selection.selected.count == 4 && selection.allSelected)
        #expect(ImportRowFlag.newCategories(["Mobile"]) == "Mobile is new")
    }

    @Test("Only the picked rows are written, once, with their categories")
    func importing() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let library = fixture.library
        let preview = try library.previewImport(Self.csv, named: "subs.csv")
        let selected = ImportPreviewSelection(preview: preview, document: library.document).selected
        let result = try await library.importCSV(Self.csv, selected: selected, createMissingCategories: true)
        #expect(result.inserted == 3 && result.updated == 0 && result.createdCategories.map(\.name) == ["Mobile"])
        #expect(Set(library.document.subscriptions.map(\.name)) == ["Netflix", "Basic-Fit", "Esim", "Franc plan"])
        #expect(library.document.settings.hasCompletedFirstRun)
        // A currency it brought is asked for.
        await library.refreshRates()
        try await Task.sleep(for: .milliseconds(80))
        #expect(await fixture.stub.requests.last?.symbols == ["CHF"] && library.document.rates.hasRate(for: "CHF"))
        #expect(try await fixture.store.load() == library.document)
    }

    @Test("Without new categories, theirs go to the fallback")
    func withoutCategories() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let line = try fixture.library.previewImport(Self.csv, named: "subs.csv").rows[1].lineNumber
        _ = try await fixture.library.importCSV(Self.csv, selected: [line], createMissingCategories: false)
        let esim = fixture.library.document.subscriptions.first { $0.name == "Esim" }
        #expect(esim?.categoryID == Category.fallbackID && fixture.library.document.categories.count == Category.seeded.count)
    }

    @Test("The file is read against the library as it is when it is written")
    func changedMeanwhile() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let line = try fixture.library.previewImport(Self.csv, named: "subs.csv").rows[1].lineNumber
        // The category was made elsewhere since.
        var other = try await fixture.store.load()
        let mobile = Category(name: "mobile", tint: .mint, sortOrder: 40)
        other.categories.append(mobile)
        try await fixture.store.save(other)
        let result = try await fixture.library.importCSV(Self.csv, selected: [line], createMissingCategories: true)
        #expect(result.createdCategories.isEmpty)
        #expect(fixture.library.document.subscriptions.first { $0.name == "Esim" }?.categoryID == mobile.id)
    }

    @Test("An unreadable or empty file says so, and changes nothing")
    func badFiles() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let before = fixture.library.document
        for text in ["", "Colour,Size\nred,1"] {
            #expect(throws: CSVImportError.self) { try fixture.library.previewImport(Data(text.utf8), named: "x.csv") }
            await #expect(throws: CSVImportError.self) {
                try await fixture.library.importCSV(Data(text.utf8), selected: [2], createMissingCategories: true)
            }
        }
        #expect(fixture.library.document == before && !fixture.library.isBusy)
    }

    // MARK: Export and backup

    @Test("An export is the Mac's CSV, and reads back as the same subscriptions")
    func export() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let url = try fixture.library.exportCSV()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(url.lastPathComponent == "Obolo.csv")
        let data = try Data(contentsOf: url)
        #expect(data == CSVExporter.export(fixture.library.document))
        let preview = try fixture.library.previewImport(data, named: "Obolo.csv")
        #expect(preview.rows.map { $0.subscription?.id } == fixture.library.document.subscriptions.map(\.id))
    }

    @Test("A backup is the whole library, by the Mac's name, and the last one is the one that was shared")
    func backup() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let url = try await fixture.library.backUp()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(url.lastPathComponent == "Obolo \(Self.now.formatted(.iso8601.year().month().day())).json")
        #expect(try DocumentStore.decode(Data(contentsOf: url)) == fixture.library.document)
        #expect(fixture.library.lastBackup == nil)
        fixture.library.backupWasShared()
        #expect(fixture.library.lastBackup == Self.now)
    }
}
