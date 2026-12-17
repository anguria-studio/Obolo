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

    // MARK: Restore

    @Test("A backup restores as it was, and what it lacks a rate for is asked for")
    func restore() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let url = try await fixture.library.backUp()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let before = fixture.library.document
        _ = try await fixture.library.importCSV(Self.csv, selected: [2, 5], createMissingCategories: true)
        try await fixture.library.renameCategory(Category.seeded[0].id, to: "Other name")
        #expect(fixture.library.document != before)
        // The CHF import can queue a rate write before the restore takes its safety copy.
        await fixture.library.refreshRates(force: true)
        let currentBytes = try Data(contentsOf: fixture.store.url)
        try await fixture.library.restore(Data(contentsOf: url))
        #expect(fixture.library.document == before)
        #expect(try await fixture.store.load() == before)
        let safetyCopy = try #require(fixture.library.keptBackups.first)
        #expect(try Data(contentsOf: safetyCopy.url) == currentBytes)
        #expect(fixture.library.iCloudBackups.isEmpty)

        var other = before
        other.subscriptions[0].currency = "CHF"
        other.settings.baseCurrency = "EUR"
        try await fixture.library.restore(DocumentStore.encode(other))
        await fixture.library.refreshRates()
        try await Task.sleep(for: .milliseconds(80))
        #expect(await fixture.stub.requests.last?.symbols == ["CHF"] && fixture.library.document.rates.hasRate(for: "CHF"))
    }

    @Test("A file that is not a backup changes nothing")
    func badBackup() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let before = fixture.library.document, bytes = try Data(contentsOf: fixture.store.url)
        for text in ["", "{", "[]", "{\"version\":\(StoreDocument.currentVersion + 1)}"] {
            await #expect(throws: (any Error).self) { try await fixture.library.restore(Data(text.utf8)) }
        }
        #expect(fixture.library.document == before && !fixture.library.isBusy && fixture.library.loadError == nil)
        #expect(try Data(contentsOf: fixture.store.url) == bytes)
    }

    @Test("A damaged library is moved aside by a restore, and a newer one is not touched")
    func recovery() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let backup = try DocumentStore.encode(fixture.library.document)
        let damaged = Data("{ damaged".utf8)
        try damaged.write(to: fixture.store.url)
        await fixture.library.load()
        #expect(fixture.library.loadError != nil)
        try await fixture.library.restore(backup)
        #expect(fixture.library.loadError == nil && fixture.library.document.subscriptions.map(\.name) == ["Netflix"])
        let aside = try FileManager.default.contentsOfDirectory(at: fixture.root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("obolo.json.corrupt-") }
        #expect(try aside.count == 1 && Data(contentsOf: aside[0]) == damaged)

        let newer = Data("{\"version\":\(StoreDocument.currentVersion + 1)}".utf8)
        try newer.write(to: fixture.store.url)
        await fixture.library.load()
        await #expect(throws: (any Error).self) { try await fixture.library.restore(backup) }
        #expect(try Data(contentsOf: fixture.store.url) == newer)
    }

    // MARK: Logos

    @Test("The words after a pass over the logos say the parts that apply")
    func logoWords() {
        #expect(PhoneLibrary.words(fetched: 3, failed: 0) == "Fetched 3 logos.")
        #expect(PhoneLibrary.words(fetched: 1, failed: 1) == "Fetched 1 logo, none found for 1.")
        #expect(PhoneLibrary.words(fetched: 0, failed: 2) == "No logo found for 2.")
    }

    /// Never a logo, and never through Google.
    private actor NoLogos: LogoFetching {
        private(set) var asked: [String] = []
        private(set) var usedGoogle = false

        func fetchWithDarkVariant(domain: String, allowGoogleFallback: Bool) async -> (logo: Data?, dark: Data?) {
            asked.append(domain)
            usedGoogle = usedGoogle || allowGoogleFallback
            return (nil, nil)
        }

        func fetchDarkVersion(domain: String) async -> Data? { nil }
    }

    @Test("Recovery respects a saved logo choice and sets the default only when absent", arguments: [true, false, nil] as [Bool?])
    func logoRecovery(choice: Bool?) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        if let choice { defaults.set(choice, forKey: "fetchLogos") }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store.url)
        let library = PhoneLibrary(store: store, logoFetcher: NoLogos(), rateService: RatesOffline(), defaults: defaults)
        await library.load()
        #expect(library.loadError != nil && library.canFetchLogos == (choice ?? false))
        var backup = StoreDocument.initial()
        backup.subscriptions = [Subscription(name: "Restored", categoryID: Category.fallbackID, price: 1, currency: "EUR", cycle: .monthly)]
        try await library.restore(DocumentStore.encode(backup))
        #expect(library.canFetchLogos == (choice ?? true))
        #expect(defaults.bool(forKey: "fetchLogos") == library.canFetchLogos)
    }

    @Test("A preference that becomes readable after init wins over the first-run default", arguments: [true, false])
    func delayedLogoPreference(enabled: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        if !enabled { defaults.set(true, forKey: "fetchLogos") }
        let library = PhoneLibrary(store: store, logoFetcher: NoLogos(), rateService: RatesOffline(), defaults: defaults)
        #expect(library.canFetchLogos != enabled)
        defaults.set(enabled, forKey: "fetchLogos")
        await library.load()
        #expect(library.canFetchLogos == enabled)
        #expect(defaults.bool(forKey: "fetchLogos") == enabled)
    }

    @Test("A background load defers writing a logo default until the saved choice is readable")
    func backgroundLogoPreference() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let library = PhoneLibrary(store: store, logoFetcher: NoLogos(), rateService: RatesOffline(), defaults: defaults)
        await library.load(inBackground: true)
        #expect(defaults.object(forKey: "fetchLogos") == nil && !library.canFetchLogos)
        defaults.set(true, forKey: "fetchLogos")
        library.readLogoPreference()
        #expect(library.canFetchLogos)
    }

    @Test("Logo consent stays on this iPhone and gates import and website requests")
    func logoOptIn() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let fetcher = NoLogos()
        func launch() async -> PhoneLibrary {
            let library = PhoneLibrary(store: store, logoFetcher: fetcher, rateService: RatesOffline(), defaults: defaults)
            await library.load()
            return library
        }
        let empty = await launch()
        #expect(!empty.canFetchLogos && !empty.allowsImportLogoRequests && !empty.allowsCatalogPrefetch)
        _ = await empty.fetchImportLogo(for: "example.com")
        #expect(await fetcher.asked.isEmpty)
        let before = SyncedDocument(document: empty.document)
        empty.setFetchLogos(true)
        #expect(SyncedDocument(document: empty.document) == before)
        let reopened = await launch()
        #expect(reopened.canFetchLogos && reopened.allowsImportLogoRequests && reopened.allowsCatalogPrefetch)
        _ = await reopened.fetchImportLogo(for: "example.com")
        reopened.setFetchLogos(false)
        _ = await reopened.fetchImportLogo(for: "blocked.com")
        #expect(await fetcher.asked == ["example.com"])
        #expect(await !launch().canFetchLogos)
    }

    @Test("Only a website without a logo is asked, and never an icon chosen by hand")
    func missingLogos() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = PhoneLogoFiles(directory: root.appending(path: "Icons", directoryHint: .isDirectory))
        func one(_ name: String, website: String? = nil, icon: Icon = .initial, page: String? = nil) -> Subscription {
            var result = Subscription(name: name, categoryID: Category.seeded[0].id, price: 1, currency: "EUR", cycle: .monthly)
            result.website = website
            result.icon = icon
            result.manageURL = page.flatMap(URL.init(string:))
            return result
        }
        var kept = one("Kept", website: "kept.com")
        kept.icon = .image(PhoneLogoFiles.filename(for: kept.id))
        var lost = one("Lost", website: "lost.com")
        lost.icon = .image(PhoneLogoFiles.filename(for: lost.id))
        try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
        try Data("logo".utf8).write(to: files.directory.appending(path: PhoneLogoFiles.filename(for: kept.id)))
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        try await store.save(StoreDocument(
            subscriptions: [
                one("Plain", website: "plain.com"), kept, lost, one("None"), one("Page", page: "https://page.com/account"),
                one("Emoji", website: "emoji.com", icon: .emoji("📱")),
            ],
            categories: Category.seeded, rates: RateTable(base: "EUR"), settings: Settings(baseCurrency: "EUR")
        ))
        let fetcher = NoLogos()
        let library = PhoneLibrary(
            store: store, logos: files, logoFetcher: fetcher, rateService: RatesOffline(), defaults: UserDefaults(suiteName: UUID().uuidString)!
        ) { Self.now }
        await library.load()
        #expect(library.missingLogoCount == 2 && library.logosWithoutWebsiteCount == 2)
        #expect(library.missingLogosText == "2 missing · 2 need a website")
        #expect(library.logosNote == "Obolo looks for each subscription’s icon on its website. Add one in Edit.")
        await library.fetchMissingLogos()
        #expect(await Set(fetcher.asked) == ["plain.com", "lost.com"])
        #expect(await !fetcher.usedGoogle)
        #expect(library.logoFetchProgress == nil && library.logoFetchResult == "No logo found for 2.")
        #expect(library.logosNote == "No logo found for 2. Add a website in Edit to find the others.")
        // Only the parts that apply.
        for name in ["None", "Page"] {
            let id = try #require(library.document.subscriptions.first { $0.name == name }?.id)
            try await library.delete(id)
        }
        #expect(library.missingLogosText == "2 missing" && library.logosNote == "No logo found for 2.")
        for name in ["Plain", "Lost"] {
            let id = try #require(library.document.subscriptions.first { $0.name == name }?.id)
            try await library.delete(id)
        }
        #expect(library.missingLogosText == "Every subscription has a logo")
    }
}
