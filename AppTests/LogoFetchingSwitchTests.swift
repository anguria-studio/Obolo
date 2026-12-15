import AppKit
import Foundation
import OboloCore
import Testing

/// "Fetch logos": this Mac's consent for logo requests. While it is off, nothing asks
/// the fetcher for anything; turning it on fetches the missing logos once.
@MainActor
@Suite("Fetch logos switch")
struct LogoFetchingSwitchTests {

    // MARK: - Defaults

    @Test("Off in the App Store edition and on in the direct download until someone chooses")
    func editionDefault() {
        #if OBOLO_DIRECT
        #expect(AppModel.editionFetchesLogosByDefault)
        #else
        #expect(!AppModel.editionFetchesLogosByDefault)
        #endif
        let setup = makeSetup()
        defer { setup.cleanUp() }
        #expect(setup.model.deviceState.fetchLogos == nil)
        #expect(setup.model.canFetchLogos == AppModel.editionFetchesLogosByDefault)
    }

    @Test("A choice on this Mac wins over the edition's default, both ways")
    func choiceWinsOverDefault() {
        let setup = makeSetup(fetchesByDefault: true)
        defer { setup.cleanUp() }
        setup.model.setFetchLogos(false)
        #expect(!setup.model.canFetchLogos)

        let other = makeSetup(fetchesByDefault: false)
        defer { other.cleanUp() }
        other.model.setFetchLogos(true)?.cancel()
        #expect(other.model.canFetchLogos)
    }

    // MARK: - Off: no requests

    @Test("While off, no path asks the fetcher for anything")
    func offAsksNothing() async throws {
        let setup = makeSetup(fetchesByDefault: false)
        defer { setup.cleanUp() }
        let model = setup.model

        // Save in logo mode, the form's popover, Fetch logos and the import sheet's pass.
        #expect(await model.fetchLogo(for: setup.missingID) == false)
        #expect(await model.fetchLogoData(domain: "example.com") == nil)
        let result = await model.fetchMissingLogos()
        #expect(result.fetched == 0 && result.failed == 0)
        #expect(!model.isFetchingLogos)

        // The one-time dark catch-up asks nothing and stays due for when it is allowed.
        let suite = "OboloLogoSwitchTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        await model.fetchDarkLogosOnce(defaults: defaults)
        #expect(!defaults.bool(forKey: AppModel.darkLogoCatchUpKey))

        // A logo arriving through iCloud does not ask for its dark version.
        model.logoDidArrive(for: setup.logoID)
        #expect(model.arrivedLogosTask == nil)
        await model.fetchDarkVersion(ofArrivedLogo: setup.logoID)

        #expect(await setup.fetcher.requests.isEmpty)
        #expect(await setup.fetcher.darkRequests.isEmpty)
        // The logo already on disk stays, and the row without one keeps its letter.
        #expect(model.subscription(setup.logoID)?.icon == .image(setup.logoFilename))
        #expect(setup.store.image(named: setup.logoFilename) != nil)
        #expect(model.subscription(setup.missingID)?.icon == .initial)
    }

    @Test("While off, Import's catalog prefetch and result lookups are not allowed either")
    func offBlocksImportLookups() {
        let setup = makeSetup(fetchesByDefault: false)
        defer { setup.cleanUp() }
        #expect(!setup.model.allowsCatalogPrefetch)
        #expect(!setup.model.allowsImportLogoRequests)
        // On, each follows its own setting again.
        setup.model.setFetchLogos(true)?.cancel()
        #expect(setup.model.allowsCatalogPrefetch == setup.model.settings.prefetchServiceLogos)
        #expect(setup.model.allowsImportLogoRequests == setup.model.settings.fetchImportLogos)
    }

    @Test("Turned off after being on, it stops asking")
    func turnedOffStopsAsking() async {
        let setup = makeSetup(fetchesByDefault: true)
        defer { setup.cleanUp() }
        setup.model.setFetchLogos(false)

        #expect(await setup.model.fetchLogo(for: setup.missingID) == false)
        _ = await setup.model.fetchMissingLogos()
        #expect(await setup.fetcher.requests.isEmpty)
    }

    @Test("Switching off stops queued sites and leaves dark catch-up due", arguments: [false, true])
    func stopBatch(dark: Bool) async throws {
        let setup = makeSetup(fetchesByDefault: true)
        defer { setup.cleanUp() }
        let model = setup.model
        for index in 1...5 {
            var row = model.newSubscriptionTemplate()
            row.name = "Service \(index)"
            row.website = "service\(index).example.org"
            row.icon = .initial
            model.add(row)
            if dark { try #require(model.applyLogo(Self.png(), to: row.id)) }
        }
        let suite = "OboloLogoSwitchTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        await setup.fetcher.hold()
        let batch = Task {
            if dark { await model.fetchDarkLogosOnce(defaults: defaults) }
            else { await model.fetchMissingLogos() }
        }
        await setup.fetcher.waitForRequests(4)
        model.setFetchLogos(false)
        await setup.fetcher.release()
        await batch.value

        #expect(await setup.fetcher.requestCount == 4)
        #expect(!model.isFetchingLogos)
        #expect(!defaults.bool(forKey: AppModel.darkLogoCatchUpKey))
        #expect(model.subscription(setup.missingID)?.icon == .initial)
    }

    @Test("A late response respects a saved letter or a changed website", arguments: [false, true])
    func editDuringBatch(changeWebsite: Bool) async throws {
        let setup = makeSetup(fetchesByDefault: false)
        defer { setup.cleanUp() }
        let model = setup.model
        var row = try #require(model.subscription(setup.missingID))
        await setup.fetcher.hold()
        let batch = model.setFetchLogos(true)
        await setup.fetcher.waitForRequests(1)
        if changeWebsite { row.website = "other.example" } else { row.icon = .letter(.blue) }
        model.update(row)
        await setup.fetcher.release()
        await batch?.value

        #expect(model.subscription(row.id)?.icon == row.icon)
        #expect(setup.store.image(named: LogoStore.filename(for: row.id)) == nil)
    }

    @Test("A quick off and on cannot revive the previous batch")
    func reenableWhileDraining() async {
        let setup = makeSetup(fetchesByDefault: false)
        defer { setup.cleanUp() }
        let model = setup.model
        await setup.fetcher.hold()
        let oldBatch = model.setFetchLogos(true)
        await setup.fetcher.waitForRequests(1)
        model.setFetchLogos(false)
        // The new pass leaves the edited row alone. The old pass must do the same.
        let newBatch = model.setFetchLogos(true, excluding: setup.missingID)
        await setup.fetcher.release()
        await oldBatch?.value
        await newBatch?.value
        #expect(await setup.fetcher.requestCount == 1)
        #expect(model.subscription(setup.missingID)?.icon == .initial)
        #expect(!model.isFetchingLogos)
    }

    @Test("Enabling from the editor leaves the open draft to the form")
    func excludesDraft() async {
        let setup = makeSetup(fetchesByDefault: false)
        defer { setup.cleanUp() }
        await setup.model.setFetchLogos(true, excluding: setup.missingID)?.value
        #expect(await setup.fetcher.requests.isEmpty)
        #expect(setup.model.subscription(setup.missingID)?.icon == .initial)
    }

    @Test("The first batch uses the Google preference chosen while fetching was off")
    func googlePreferenceBeforeEnabling() async {
        let setup = makeSetup(fetchesByDefault: false)
        defer { setup.cleanUp() }
        setup.model.settings.useGoogleFaviconFallback = false
        #expect(await setup.fetcher.requests.isEmpty)
        await setup.model.setFetchLogos(true)?.value
        #expect(await setup.fetcher.googleFallbacks == [false])
    }

    // MARK: - Turning it on

    @Test("Turning it on fetches the missing logos once")
    func turningOnFetchesMissingOnce() async {
        let setup = makeSetup(fetchesByDefault: false)
        defer { setup.cleanUp() }
        let model = setup.model

        let pass = model.setFetchLogos(true)
        #expect(pass != nil)
        await pass?.value

        // Only the row with no logo; the one with a logo on disk is left alone.
        #expect(await setup.fetcher.requests == ["example.com"])
        #expect(model.subscription(setup.missingID)?.icon.imageFilename != nil)

        // Already on: no second pass.
        #expect(model.setFetchLogos(true) == nil)
        #expect(await setup.fetcher.requests.count == 1)
    }

    @Test("The choice is saved in this Mac's device state, not in the document")
    func savedPerDevice() async throws {
        let setup = makeSetup(fetchesByDefault: false)
        defer { setup.cleanUp() }
        await setup.model.setFetchLogos(true)?.value
        try await setup.model.flushSave(notifyCloudSync: false)

        let saved = try await DeviceStateStore(url: setup.directory.appending(path: DeviceStateStore.fileName)).load()
        #expect(saved.fetchLogos == true)
        let document = try JSONEncoder().encode(setup.model.document)
        #expect(String(decoding: document, as: UTF8.self).contains("fetchLogos") == false)
    }

    // MARK: - Setup

    struct Setup {
        let model: AppModel
        let store: LogoStore
        let fetcher: CountingLogoFetcher
        let directory: URL
        /// A row on example.com with no logo yet.
        let missingID: Subscription.ID
        /// A row on example.org with a logo on disk and no dark version.
        let logoID: Subscription.ID
        let logoFilename: String

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    private func makeSetup(fetchesByDefault: Bool? = nil) -> Setup {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "OboloLogoSwitchTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = LogoStore(directory: directory.appending(path: "Logos", directoryHint: .isDirectory))
        var document = StoreDocument.initial()
        for website in ["example.com", "example.org"] {
            var subscription = Subscription(
                name: website,
                categoryID: document.fallbackCategoryID,
                price: 5,
                currency: document.settings.baseCurrency,
                cycle: .monthly,
                anchorDate: BillingDay(isoDate: "2026-05-28")!
            )
            subscription.website = website
            document.subscriptions.append(subscription)
        }
        let missingID = document.subscriptions[0].id
        let logoID = document.subscriptions[1].id
        let logoFilename = (try? store.store(imageData: Self.png(), for: logoID)) ?? LogoStore.filename(for: logoID)
        document.subscriptions[1].icon = .image(logoFilename)

        let model = AppModel(
            store: DocumentStore(url: directory.appending(path: "obolo.json")),
            deviceStateStore: DeviceStateStore(url: directory.appending(path: DeviceStateStore.fileName)),
            document: document,
            rateService: NoRateRequests(),
            cloudSyncService: DisabledCloudSyncService(),
            autoload: false
        )
        let fetcher = CountingLogoFetcher(logo: Self.png())
        model.logos = store
        model.logoFetcher = fetcher
        if let fetchesByDefault { model.fetchLogosByDefault = fetchesByDefault }
        return Setup(
            model: model, store: store, fetcher: fetcher, directory: directory,
            missingID: missingID, logoID: logoID, logoFilename: logoFilename
        )
    }

    /// A 64-pixel square, large enough for `LogoStore` to keep.
    private static func png() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemGreen.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 64).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
}

/// Answers every fetch with the same logo and records every domain it was asked about.
actor CountingLogoFetcher: LogoFetching {
    private let logo: Data?
    private(set) var requests: [String] = []
    private(set) var darkRequests: [String] = []

    private(set) var googleFallbacks: [Bool] = []
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []
    var requestCount: Int { requests.count + darkRequests.count }

    init(logo: Data?) { self.logo = logo }

    func hold() { holding = true }

    func waitForRequests(_ count: Int) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while requestCount < count && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(requestCount == count)
    }

    func release() {
        holding = false
        held.forEach { $0.resume() }
        held.removeAll()
    }

    func fetchWithDarkVariant(domain: String, allowGoogleFallback: Bool) async -> (logo: Data?, dark: Data?) {
        requests.append(domain)
        googleFallbacks.append(allowGoogleFallback)
        if holding { await withCheckedContinuation { held.append($0) } }
        return (logo, nil)
    }

    func fetchDarkVersion(domain: String) async -> Data? {
        darkRequests.append(domain)
        if holding { await withCheckedContinuation { held.append($0) } }
        return nil
    }
}

/// Rates are not under test.
private struct NoRateRequests: RateFetching {
    func fetch(base: String, symbols: [String]) async throws -> (asOf: Date, ratesToBase: [String: Decimal]) {
        (Date(timeIntervalSince1970: 0), [:])
    }
}
