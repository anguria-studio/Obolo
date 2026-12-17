import CoreGraphics
import Foundation
import ImageIO
import OboloCore
@testable import OboloImport
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite("iPhone Import Phase 2 integration")
struct PhoneImportPhase2Tests {
    @Test("PhoneLibrary conforms to MailImportHost and prefills drafts with price timeline")
    func prefilledDraftAndHostBridge() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        await library.load()
        library.beginMailImport()

        #expect(library.isImportLibraryLoaded)
        #expect(library.importBaseCurrency == library.document.settings.baseCurrency)
        #expect(!library.importCategories.isEmpty)

        let prefill = SubscriptionFormPrefill(
            name: "Allianz Direct",
            price: Decimal(string: "349.89"),
            currency: "EUR",
            cycle: .yearly,
            anchorDate: BillingDay(isoDate: "2023-08-20")!,
            website: "allianzdirect.it",
            priceTimeline: [
                PriceChange(effectiveFrom: BillingDay(isoDate: "2023-08-20")!, price: Decimal(string: "319.90")!, currency: "EUR"),
                PriceChange(effectiveFrom: BillingDay(isoDate: "2024-08-20")!, price: Decimal(string: "334.50")!, currency: "EUR"),
                PriceChange(effectiveFrom: BillingDay(isoDate: "2025-08-20")!, price: Decimal(string: "349.89")!, currency: "EUR"),
            ]
        )

        let draft = library.newDraft(prefill: prefill)
        #expect(draft.name == "Allianz Direct")
        #expect(draft.cycle == .yearly)
        #expect(draft.websiteText == "allianzdirect.it")
        #expect(draft.priceChanges.count == 2)
        #expect(draft.subscription()?.price == Decimal(string: "349.89"))
    }

    @Test("MailImport add -> save -> sheetSaved flow marks candidate as added in PhoneLibrary")
    func addAndSaveFlowThroughImportRouter() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        await library.load()
        library.beginMailImport()

        let candidate = SubscriptionCandidate(
            id: "spotify-1",
            merchant: MerchantIdentity(name: "Spotify", key: "spotify", domain: "spotify.com"),
            product: "Premium",
            status: .active,
            confidence: .confirmed,
            price: Decimal(string: "11.99"),
            currency: "EUR",
            cycle: .monthly,
            basis: "18 monthly payments.",
            evidence: []
        )

        library.mailImport.add(candidate, model: library)
        let modal = try #require(library.importRouter.modal)
        guard case .add(let prefill) = modal.kind else {
            Issue.record("Expected .add modal")
            return
        }
        #expect(prefill.name == "Spotify")
        #expect(prefill.website == "spotify.com")
        #expect(library.activeImportSheetID == modal.id)

        let draft = library.newDraft(prefill: prefill)
        let saved = try await library.save(draft)
        library.mailImport.sheetSaved(saved, sheetID: modal.id, model: library)
        library.importRouter.dismissModal()
        library.mailImport.sheetChanged(to: library.activeImportSheetID)

        #expect(library.mailImport.added[candidate.id] == saved.id)
        #expect(library.mailImport.addedThisVisit.contains(candidate.id))
        #expect(library.subscription(saved.id)?.name == "Spotify")
    }

    @Test("FormLogo accepts prefilled and seeded logos without overwriting custom icons")
    func formLogoPrefillAndSeed() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        await library.load()

        let png = try makeSolidPNG()
        let prefill = SubscriptionFormPrefill(
            name: "Spotify",
            price: Decimal(string: "11.99"),
            currency: "EUR",
            cycle: .monthly,
            website: "spotify.com",
            logoData: png
        )
        var draft = library.newDraft(prefill: prefill)
        let formLogo = FormLogo(fetcher: library.logoFetcher, original: nil, prefill: prefill)
        #expect(formLogo.logo(for: draft)?.domain == "spotify.com")

        // Changing to an explicit emoji icon prevents logo seeding from overriding it.
        draft.icon = Icon.emoji("🎵")
        #expect(formLogo.logo(for: draft) == nil)
        let freshLogo = FormLogo(fetcher: library.logoFetcher, original: nil)
        freshLogo.seed(png, dark: nil, for: "spotify.com", draft: draft)
        #expect(freshLogo.found == nil)

        // Switching back to .initial allows seeding.
        draft.icon = Icon.initial
        freshLogo.seed(png, dark: nil, for: "spotify.com", draft: draft)
        #expect(freshLogo.logo(for: draft)?.domain == "spotify.com")
    }

    @Test("ServiceSuggest and ServiceFill populate empty fields non-destructively")
    func serviceSuggestFillsEmptyFields() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        await library.load()

        var draft = library.newDraft()
        var suggest = ServiceSuggest()
        var fill = ServiceFill(newSheet: draft, prefill: nil)

        suggest.typed("Spotif", in: library.mailImport.services)
        #expect(suggest.isOpen)
        let pickedService = suggest.click(0)
        let picked = try #require(pickedService)
        let categoryID = ServiceCatalog.categoryID(for: picked.category, in: library.document.categories)
        let applied = fill.applying(picked, categoryID: categoryID, to: draft, setsName: true)
        draft = applied.draft
        fill = applied.fill

        #expect(draft.name == "Spotify Premium")
        #expect(draft.websiteText == "spotify.com")
        #expect(!suggest.isOpen)

        // User editing website protects it from later picks.
        draft.websiteText = "custom.example"
        suggest.typed("Netfl", in: library.mailImport.services)
        let nextService = suggest.click(0)
        let next = try #require(nextService)
        let second = fill.applying(next, categoryID: library.document.fallbackCategoryID, to: draft, setsName: true)
        #expect(second.draft.name == "Netflix")
        #expect(second.draft.websiteText == "custom.example")
    }

    @Test("Shared CSV URL opens Import router and surfaces summary line")
    func sharedFileOpensImportAndProducesSummary() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        await library.load()
        library.beginMailImport()

        #expect(library.importSummaryLine() == nil)
        #expect(!library.importRouter.isPresented)

        let csvURL = root.appending(path: "statement.csv")
        let csv = """
        Date,Description,Amount,Currency
        2026-06-15,SPOTIFY AB STOCKHOLM SE,-10.99,EUR
        2026-07-15,SPOTIFY AB STOCKHOLM SE,-10.99,EUR
        2026-08-15,SPOTIFY AB STOCKHOLM SE,-10.99,EUR
        """
        try csv.write(to: csvURL, atomically: true, encoding: .utf8)

        library.handleSharedImportURLs([csvURL])
        #expect(library.importRouter.isPresented)
        #expect(library.importRouter.csvFile == nil)
        try await waitForFileRead(library)
        let finder = library.mailImport.finder
        #expect(finder.files.first?.outcome == .found)
        // Older payments can move to the reviewable “Not subscriptions” section over time.
        #expect(!finder.candidates.isEmpty || !finder.dismissed.isEmpty)
        library.importResultsViewed()
        library.importClosed()
        #expect(library.mailImport.page == .results)
        #expect(library.importSummaryLine() != nil)
    }

    @Test("A shared subscription list waits for the library and previews before any write")
    func subscriptionCSVOnLaunch() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        library.beginMailImport()
        let url = root.appending(path: "renamed.csv")
        let csv = """
        Name,Category,Price,Currency,Billing cycle,First payment
        Reading,Books,5,EUR,Monthly,2026-02-01
        Streaming,Video,42,EUR,Yearly,2026-03-01
        """
        try csv.write(to: url, atomically: true, encoding: .utf8)
        library.handleSharedImportURLs([url])
        #expect(library.importRouter.csvFile == nil)
        await library.load()
        library.drainPendingImportFiles()
        let file = try #require(library.importRouter.csvFile)
        let preview = try library.previewImport(file.data, named: file.name)
        #expect(preview.importableCount == 2)
        #expect(library.document.subscriptions.isEmpty)
        #expect(library.mailImport.page == .start)
        let result = try await library.importCSV(file.data, selected: [2], createMissingCategories: true)
        #expect(result.inserted == 1)
        #expect(library.document.subscriptions.map(\.name) == ["Reading"])
    }

    @Test("An empty scan survives until viewed once, then clears on dismissal and stays cleared")
    func emptyResultsReset() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ImportResultsStore(directory: root.appending(path: "Import"))
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        await library.load()
        library.beginMailImport(store: store)
        let url = root.appending(path: "empty.csv")
        try "Date,Description,Amount,Currency".write(to: url, atomically: true, encoding: .utf8)
        library.handleSharedImportURLs([url])
        library.importClosed()
        try await waitForFileRead(library)
        #expect(library.mailImport.unseen)
        #expect(store.load() != nil)
        let reopened = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        reopened.beginMailImport(store: store)
        #expect(reopened.mailImport.unseen)
        library.importRouter.presentImport()
        library.importResultsViewed()
        #expect(library.mailImport.page == .results)
        #expect(!library.mailImport.unseen)
        let seen = try #require(store.load())
        library.importClosed()
        #expect(library.mailImport.page == .start)
        #expect(library.importSummaryLine() == nil)
        #expect(store.load() == nil)

        // A previous launch may have ended with the empty screen still visible.
        try store.save(seen)
        let relaunched = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        relaunched.beginMailImport(store: store)
        #expect(relaunched.mailImport.page == .start)
        #expect(store.load() == nil)
    }

    @Test("Mixed selections review exports individually and still scan statements")
    func mixedFiles() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        await library.load()
        library.beginMailImport()
        let urls = ["first.csv", "bank.csv", "second.CSV"].map { root.appending(path: $0) }
        for index in [0, 2] {
            try "Name,Price,Billing cycle\nReading,5,Monthly".write(to: urls[index], atomically: true, encoding: .utf8)
        }
        try "Date,Description,Amount,Currency".write(to: urls[1], atomically: true, encoding: .utf8)
        library.handleSharedImportURLs(urls)
        for index in [0, 2] {
            #expect(library.importRouter.csvFile?.name == urls[index].lastPathComponent)
            library.importRouter.csvFile = nil
            library.drainPendingImportFiles()
        }
        try await waitForFileRead(library)
        #expect(library.mailImport.finder.files.map(\.name) == ["bank.csv"])
    }

    private func waitForFileRead(_ library: PhoneLibrary) async throws {
        for _ in 0..<300 {
            if !library.mailImport.readsNow { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!library.mailImport.readsNow)
    }

    @Test("Import Override changes a standalone price without starting billing")
    func overrideStandalonePrice() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        await library.load()
        let since = try #require(BillingDay(isoDate: "2026-05-04"))
        let initial = library.newDraft(prefill: SubscriptionFormPrefill(
            name: "Video", priceTimeline: [PriceChange(effectiveFrom: since, price: 10, currency: "EUR")]
        ))
        let original = try await library.save(initial)
        var edit = library.editDraft(original, prefill: SubscriptionFormPrefill(price: 12, currency: "EUR"))
        #expect(edit[day: .priceSince] == since)
        #expect(edit[day: .firstPayment] == nil)
        #expect(edit.priceChanges.isEmpty)
        let updated = try await library.save(edit, replacing: original)
        #expect(updated.price == 12 && updated.currentPriceSince == since)
        #expect(updated.priceChanges.isEmpty && updated.billingPeriodStarts.isEmpty)
        #expect(library.ledger.summary(id: updated.id)?.nextPayment == nil)
        edit[day: .priceSince] = nil
        #expect(edit.subscription()?.currentPriceSince == nil)
    }

    @Test("PhoneImportRouter routes presentImportEdit to detail or edit modal")
    func editRoutingBehavior() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = makeLibrary(store: DocumentStore(url: root.appending(path: DocumentStore.fileName)))
        await library.load()

        var draft = library.newDraft()
        draft.name = "Netflix"
        draft.priceText = "13.99"
        let saved = try await library.save(draft)

        library.presentImportEdit(saved.id)
        guard case .detail(let detailID) = library.importRouter.modal?.kind else {
            Issue.record("Expected .detail modal")
            return
        }
        #expect(detailID == saved.id)

        let overridePrefill = SubscriptionFormPrefill(price: Decimal(string: "15.99"), currency: "EUR")
        library.presentImportEdit(saved.id, prefill: overridePrefill)
        guard case .edit(let existing, let prefill) = library.importRouter.modal?.kind else {
            Issue.record("Expected .edit modal")
            return
        }
        #expect(existing.id == saved.id)
        #expect(prefill?.price == Decimal(string: "15.99"))
    }

    @Test("On-demand automatic rate populates FormRate preview without marking dirty or writing before save")
    func onDemandAutomaticRateForForeignCurrency() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = BillingDay(isoDate: "2026-09-15")!.startOfDay(in: calendar)
        let stub = FixedRateStub(asOf: today, ratesToBase: ["USD": Decimal(string: "0.92")!])
        let library = PhoneLibrary(
            store: DocumentStore(url: root.appending(path: DocumentStore.fileName)),
            rateService: stub,
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            calendar: calendar
        ) { today }
        await library.load()

        #expect(!library.document.rates.hasRate(for: "USD"))
        let fetched = try #require(await library.fetchAutomaticRate(for: "USD"))
        #expect(fetched.value == Decimal(string: "0.92"))
        // Still nothing written to disk until Save.
        #expect(!library.document.rates.hasRate(for: "USD"))

        var formRate = FormRate()
        formRate.recordFetched(fetched.value, asOf: fetched.asOf, for: "USD", base: "EUR")
        #expect(formRate.isEmpty)
        #expect(formRate.hasAutomaticRate("USD", base: "EUR"))

        let previewRates = formRate.applied(to: library.document.rates, currency: "USD")
        #expect(previewRates.hasRate(for: "USD"))

        // Saving persists the fetched automatic rate cleanly.
        var draft = library.newDraft(prefill: SubscriptionFormPrefill(name: "Netlify", price: Decimal(string: "66.86"), currency: "USD", cycle: .monthly))
        let saved = try await library.save(draft, automaticRate: (currency: "USD", base: "EUR", value: fetched.value, asOf: fetched.asOf))
        #expect(saved.currency == "USD")
        #expect(library.document.rates.hasRate(for: "USD"))

        // User-typed rate always takes precedence over fetched automatic rate.
        formRate["USD", "EUR"] = "0.95"
        #expect(!formRate.isEmpty)
        #expect(!formRate.hasAutomaticRate("USD", base: "EUR"))
        #expect(formRate.value("USD", base: "EUR") == Decimal(string: "0.95"))
    }

    @Test("PhoneImportMoney places currency symbols after amounts matching PhoneMoney")
    func importMoneyFollowsPhoneFormatting() {
        let usLocale = Locale(identifier: "en_US")
        let candidate = SubscriptionCandidate(
            id: "strong-1",
            merchant: MerchantIdentity(name: "Strong", key: "strong", domain: "strong.app"),
            status: .active,
            confidence: .review,
            price: Decimal(string: "33.99"),
            currency: "EUR",
            cycle: .yearly,
            basis: "Estimated from screenshot.",
            evidence: []
        )
        let formatted = PhoneImportMoney.price(candidate, locale: usLocale)
        #expect(formatted.flagged)
        #expect(formatted.amount == "33.99\u{00A0}€")
        #expect(formatted.suffix == "/ yr")
    }

    @Test("PhoneImportRouter sequences row added celebration and multi-item Home handoff cleanly")
    func addedFeedbackRouterLifecycle() {
        let router = PhoneImportRouter()
        let firstID = UUID()
        let secondID = UUID()
        let thirdID = UUID()
        #expect(!router.triggerPendingAddedFeedback())
        #expect(router.takeAddedSubscriptionIDs().isEmpty)

        router.recordAdded(candidateID: "spotify-1", subscriptionID: firstID)
        #expect(router.addedBumpTick == 0)
        #expect(router.triggerPendingAddedFeedback())
        #expect(router.celebratingCandidateID == "spotify-1")
        #expect(router.addedBumpTick == 1)
        // Second trigger without a new add is a no-op.
        #expect(!router.triggerPendingAddedFeedback())

        // Adding more items in the same Import visit accumulates all unique IDs in order.
        router.recordAdded(candidateID: "dropbox-1", subscriptionID: secondID)
        router.recordAdded(candidateID: "dropbox-1", subscriptionID: secondID)
        router.recordAdded(candidateID: "economist-1", subscriptionID: thirdID)
        #expect(router.triggerPendingAddedFeedback())
        #expect(router.celebratingCandidateID == "economist-1")
        #expect(router.addedBumpTick == 2)

        // Home handoff consumes every added subscription ID once.
        #expect(router.takeAddedSubscriptionIDs() == [firstID, secondID, thirdID])
        #expect(router.takeAddedSubscriptionIDs().isEmpty)
    }

    // MARK: - Helpers

    private func makeLibrary(store: DocumentStore) -> PhoneLibrary {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = BillingDay(isoDate: "2026-09-15")!.startOfDay(in: calendar)
        return PhoneLibrary(
            store: store,
            rateService: RatesOffline(),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            calendar: calendar
        ) { today }
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    @Test func summaryCardUsesCompactSourceTitleAndDuration() {
        #expect(PhoneImportSummary.title(hasMail: true, filesRead: 2) == "Email and files")
        #expect(PhoneImportSummary.title(hasMail: true, filesRead: 0) == "Email")
        #expect(PhoneImportSummary.title(hasMail: false, filesRead: 3) == "Files")
        #expect(PhoneImportSummary.title(hasMail: false, filesRead: 0) == "Import")
        #expect(PhoneImportSummary.durationText(elapsed: 0.4) == nil)
        #expect(PhoneImportSummary.durationText(elapsed: 540) == "9 min")
        #expect(!PhoneImportSummary.showsSummaryCard(modelAvailable: false, hasMail: false))
        #expect(PhoneImportSummary.showsSummaryCard(modelAvailable: true, hasMail: false))
        #expect(PhoneImportSummary.showsSummaryCard(modelAvailable: false, hasMail: true))
    }

    @Test("Live Activity snapshot tracks email, file, and monotonic progress cleanly")
    func liveActivitySnapshotTracksProgressAndStaysMonotonic() {
        let id = PhoneImportLiveSnapshot.uniqueTaskIdentifier()
        #expect(id.hasPrefix(PhoneImportLiveSnapshot.taskPrefix))
        #expect(id.count > PhoneImportLiveSnapshot.taskPrefix.count)

        let searching = MailFinderPresentation.Progress(
            state: .scanning, total: 0, checked: 0, inferred: 0, planned: 0,
            remainingSeries: 0, skipped: 0, elapsed: 8, modelAvailable: true,
            step: .listing, accounts: 1, skippedAccounts: 0,
            files: 0, mail: true, filesReading: nil, readingNames: []
        )
        let searchSnap = PhoneImportLiveSnapshot.make(progress: searching, found: 0)
        #expect(searchSnap.title == "Reading email")
        #expect(searchSnap.subtitle == "Searching inbox")
        #expect(searchSnap.completedUnits > 0 && searchSnap.completedUnits < searchSnap.totalUnits)

        let reading = MailFinderPresentation.Progress(
            state: .scanning, total: 141, checked: 87, inferred: 0, planned: 141,
            remainingSeries: 0, skipped: 0, elapsed: 42, modelAvailable: true,
            step: .reading, accounts: 1, skippedAccounts: 0,
            files: 0, mail: true, filesReading: nil, readingNames: []
        )
        let readSnap = PhoneImportLiveSnapshot.make(progress: reading, found: 3, previousCompleted: searchSnap.completedUnits)
        #expect(readSnap.title == "Reading email")
        #expect(readSnap.subtitle == "87 of 141 messages · 3 found")
        #expect(readSnap.completedUnits > searchSnap.completedUnits)

        // If total planned grows mid-scan, completedUnits never steps backward.
        let expanded = MailFinderPresentation.Progress(
            state: .scanning, total: 400, checked: 87, inferred: 0, planned: 400,
            remainingSeries: 0, skipped: 0, elapsed: 45, modelAvailable: true,
            step: .reading, accounts: 1, skippedAccounts: 0,
            files: 0, mail: true, filesReading: nil, readingNames: []
        )
        let monotonicSnap = PhoneImportLiveSnapshot.make(progress: expanded, found: 3, previousCompleted: readSnap.completedUnits)
        #expect(monotonicSnap.completedUnits == readSnap.completedUnits)

        let singleFile = MailFinderPresentation.Progress(
            state: .scanning, total: 0, checked: 0, inferred: 0, planned: 0,
            remainingSeries: 0, skipped: 0, elapsed: 4, modelAvailable: true,
            step: .reading, accounts: 0, skippedAccounts: 0,
            files: 0, mail: false, filesReading: .init(done: 0, total: 1), readingNames: ["statement.csv"]
        )
        let singleFileSnap = PhoneImportLiveSnapshot.make(progress: singleFile, found: 0)
        #expect(singleFileSnap.title == "Reading file")
        #expect(singleFileSnap.subtitle == "statement.csv")

        let multiFiles = MailFinderPresentation.Progress(
            state: .scanning, total: 0, checked: 0, inferred: 0, planned: 0,
            remainingSeries: 0, skipped: 0, elapsed: 12, modelAvailable: true,
            step: .reading, accounts: 0, skippedAccounts: 0,
            files: 2, mail: false, filesReading: .init(done: 2, total: 4), readingNames: ["img3.png"]
        )
        let multiFilesSnap = PhoneImportLiveSnapshot.make(progress: multiFiles, found: 2)
        #expect(multiFilesSnap.title == "Reading files")
        #expect(multiFilesSnap.subtitle == "2 of 4 files · 2 found")

        let done = PhoneImportLiveSnapshot.completed(found: 4)
        #expect(done.title == "Import finished")
        #expect(done.subtitle == "4 subscriptions found")
        #expect(done.completedUnits == done.totalUnits)
    }

    private func makeSolidPNG() throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8,
            bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.95, green: 0.44, blue: 0.23, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let image = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }
}

private struct FixedRateStub: RateFetching {
    let asOf: Date
    let ratesToBase: [String: Decimal]

    func fetch(base: String, symbols: [String]) async throws -> (asOf: Date, ratesToBase: [String: Decimal]) {
        (asOf, ratesToBase)
    }
}
