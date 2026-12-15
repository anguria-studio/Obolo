import AppKit
import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// The service list's logos: which are due, how they are kept on disk, and the prefetch
/// that fills them (two at a time, paused while mail or files are read, once per launch,
/// never in a demo). Synthetic brands, a temporary folder and invented image bytes; no network.
@MainActor
@Suite struct ServiceLogosTests {
    static let now = Date(timeIntervalSince1970: 1_796_299_200)
    static let day: TimeInterval = 24 * 60 * 60

    static func entry(_ daysAgo: Double, found: Bool) -> ServiceLogoStore.Entry {
        ServiceLogoStore.Entry(date: now.addingTimeInterval(-daysAgo * day), found: found)
    }

    static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("obolo-service-logos-\(UUID().uuidString)", isDirectory: true)
    }

    static let domains = ["netflix.com", "spotify.com", "dropbox.com", "notion.so", "canva.com"]

    static func store(_ directory: URL = temporaryDirectory()) -> ServiceLogoStore {
        ServiceLogoStore(directory: directory, domains: Set(domains))
    }

    static let png = AccountLogosTests.png
    static let data = MailFinderLogoData(logo: png, dark: nil)

    static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { Issue.record("Timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: The plan

    @Test func neverFetchedFirstThenOldLogosThenOldFailures() {
        let index = [
            "netflix.com": Self.entry(31, found: true),
            "spotify.com": Self.entry(8, found: false),
            "notion.so": Self.entry(29, found: true),
            "canva.com": Self.entry(6, found: false),
        ]
        let due = ServiceLogoPlan.due(domains: Self.domains + ["netflix.com"], index: index, now: Self.now)
        #expect(due == ["dropbox.com", "netflix.com", "spotify.com"])
    }

    @Test func nothingDueWhenEverythingIsRecent() {
        let index = Dictionary(uniqueKeysWithValues: Self.domains.map { ($0, Self.entry(1, found: true)) })
        #expect(ServiceLogoPlan.due(domains: Self.domains, index: index, now: Self.now).isEmpty)
        #expect(ServiceLogoPlan.due(domains: Self.domains, index: [:], now: Self.now) == Self.domains)
    }

    // MARK: The store

    @Test func keepsLogosAndTheIndexOnlyForListedWebsites() throws {
        let directory = Self.temporaryDirectory()
        let store = Self.store(directory)
        try store.save(MailFinderLogoData(logo: Self.png, dark: Self.png), for: "netflix.com")
        #expect(store.load("netflix.com") == MailFinderLogoData(logo: Self.png, dark: Self.png))
        try store.save(Self.data, for: "netflix.com")
        #expect(store.load("netflix.com")?.dark == nil)
        #expect(throws: ServiceLogoStore.StoreError.self) { try store.save(Self.data, for: "example.com") }
        #expect(store.load("example.com") == nil)

        let index = ["netflix.com": Self.entry(0, found: true), "example.com": Self.entry(0, found: false)]
        try store.writeIndex(index)
        #expect(store.index() == ["netflix.com": Self.entry(0, found: true)])

        let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(names == ["index.json", "netflix.com.png"])
    }

    @Test func aMissingFolderIsAnEmptyStore() {
        let store = Self.store()
        #expect(store.index().isEmpty)
        #expect(store.load("netflix.com") == nil)
    }

    // MARK: The prefetch

    /// Fetches that wait until the test lets each one answer.
    @MainActor
    final class Gate {
        private(set) var asked: [String] = []
        private var waiting: [String: CheckedContinuation<MailFinderLogoData?, Never>] = [:]
        var inFlight: Int { waiting.count }

        func fetch(_ domain: String) async -> MailFinderLogoData? {
            asked.append(domain)
            return await withCheckedContinuation { waiting[domain] = $0 }
        }

        func answer(_ domain: String, _ data: MailFinderLogoData?) {
            waiting.removeValue(forKey: domain)?.resume(returning: data)
        }
    }

    @Test func twoAtATimeWrittenAsTheyLand() async throws {
        let store = Self.store()
        let logos = ServiceLogos()
        await logos.load(store)
        let gate = Gate()
        logos.start(domains: Self.domains, now: { Self.now }, paused: { false }) { await gate.fetch($0) }
        try await Self.waitUntil { gate.inFlight == 2 }
        #expect(gate.asked == ["netflix.com", "spotify.com"])

        gate.answer("netflix.com", Self.data)
        try await Self.waitUntil { gate.asked.count == 3 }
        #expect(gate.asked.last == "dropbox.com")
        #expect(logos.held == ["netflix.com"])
        #expect(store.load("netflix.com") == Self.data)
        #expect(store.index()["netflix.com"] == ServiceLogoStore.Entry(date: Self.now, found: true))

        gate.answer("spotify.com", nil)
        try await Self.waitUntil { store.index()["spotify.com"] != nil }
        #expect(store.index()["spotify.com"]?.found == false)
        #expect(logos.logo(for: "spotify.com") == nil)
        #expect(gate.inFlight == 2)
    }

    @Test func failuresAreNotRecordedUntilOneFetchSucceeds() async throws {
        // Offline, every fetch fails: nothing is written, so the next launch asks again.
        let directory = Self.temporaryDirectory()
        let offline = ServiceLogos()
        await offline.load(Self.store(directory))
        let gate = Gate()
        offline.start(domains: Self.domains, now: { Self.now }, paused: { false }) { await gate.fetch($0) }
        try await Self.waitUntil { gate.inFlight == 2 }
        gate.answer("netflix.com", nil)
        try await Self.waitUntil { gate.asked.count == 3 }
        #expect(Self.store(directory).index().isEmpty)

        // One logo arrives: the earlier failure is a real one and is recorded with it.
        gate.answer("spotify.com", Self.data)
        try await Self.waitUntil { Self.store(directory).index().count == 2 }
        #expect(Self.store(directory).index()["netflix.com"]?.found == false)
        #expect(Self.store(directory).index()["spotify.com"]?.found == true)

        // From then on a failure is recorded as it lands.
        gate.answer("dropbox.com", nil)
        try await Self.waitUntil { Self.store(directory).index().count == 3 }
        #expect(Self.store(directory).index()["dropbox.com"]?.found == false)
    }

    @MainActor
    final class Flag { var on = true }

    @Test func noNewFetchWhileReadingAndCarriesOnAfter() async throws {
        let logos = ServiceLogos()
        await logos.load(Self.store())
        let gate = Gate()
        let reading = Flag()
        logos.start(domains: Self.domains, now: { Self.now }, paused: { reading.on }) { await gate.fetch($0) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(gate.asked.isEmpty)
        reading.on = false
        logos.resume()
        try await Self.waitUntil { gate.inFlight == 2 }
        // A scan starts: what is in flight finishes, nothing new starts.
        reading.on = true
        gate.answer("netflix.com", Self.data)
        try await Self.waitUntil { logos.held.contains("netflix.com") }
        #expect(gate.asked.count == 2)
        reading.on = false
        logos.resume()
        try await Self.waitUntil { gate.asked.count == 3 }
    }

    @Test func interruptedCatalogLookupsAreRetriedWithoutCachingFailure() async throws {
        let store = Self.store()
        let logos = ServiceLogos()
        await logos.load(store)
        let gate = Gate()
        let sites = Array(Self.domains.prefix(2))
        logos.start(domains: sites, paused: { false }) { await gate.fetch($0) }
        try await Self.waitUntil { gate.inFlight == 2 }
        gate.answer(sites[0], Self.data)
        try await Self.waitUntil { logos.held.contains(sites[0]) }
        logos.pause()
        gate.answer(sites[1], nil)
        logos.resume()
        try await Self.waitUntil { gate.asked.count == 3 }
        #expect(gate.asked.last == sites[1])
        #expect(store.index()[sites[1]] == nil)
        gate.answer(sites[1], Self.data)
        try await Self.waitUntil { logos.remaining == 0 }
        #expect(store.index()[sites[1]]?.found == true)
    }

    @Test func interruptedAccountLookupsAreEligibleAgain() async throws {
        let logos = AccountLogos()
        let gate = Gate()
        let site = Self.domains[0]
        logos.request([site], keep: { [] }) { await gate.fetch($0) }
        try await Self.waitUntil { gate.inFlight == 1 }
        logos.cancel()
        gate.answer(site, nil)
        #expect(!logos.done.contains(site))
        logos.request([site], keep: { [] }) { await gate.fetch($0) }
        try await Self.waitUntil { gate.asked.count == 2 }
        gate.answer(site, Self.data)
        try await Self.waitUntil { logos.held.contains(site) }
    }

    @Test func oncePerLaunchAndTheNextLaunchCarriesOnFromTheIndex() async throws {
        let directory = Self.temporaryDirectory()
        let first = ServiceLogos()
        await first.load(Self.store(directory))
        let gate = Gate()
        first.start(domains: Self.domains, now: { Self.now }, paused: { false }) { await gate.fetch($0) }
        first.start(domains: Self.domains, now: { Self.now }, paused: { false }) { await gate.fetch($0) }
        try await Self.waitUntil { gate.inFlight == 2 }
        gate.answer("netflix.com", Self.data)
        gate.answer("spotify.com", nil)
        try await Self.waitUntil { Self.store(directory).index().count == 2 }
        #expect(gate.asked.count == 4)

        // The next launch: the kept logo is in memory at once, and only what is due is asked for.
        let second = ServiceLogos()
        await second.load(Self.store(directory))
        #expect(second.held == ["netflix.com"])
        let next = Gate()
        second.start(domains: Self.domains, now: { Self.now }, paused: { false }) { await next.fetch($0) }
        try await Self.waitUntil { next.inFlight == 2 }
        #expect(!next.asked.contains("netflix.com"))
        #expect(!next.asked.contains("spotify.com"))
    }

    @Test func startedBeforeTheDiskIsReadWaitsForIt() async throws {
        let directory = Self.temporaryDirectory()
        try Self.store(directory).save(Self.data, for: "netflix.com")
        try Self.store(directory).writeIndex(["netflix.com": Self.entry(1, found: true)])
        let logos = ServiceLogos()
        let gate = Gate()
        logos.start(domains: Self.domains, now: { Self.now }, paused: { false }) { await gate.fetch($0) }
        #expect(gate.asked.isEmpty)
        await logos.load(Self.store(directory))
        try await Self.waitUntil { gate.inFlight == 2 }
        #expect(gate.asked == ["spotify.com", "dropbox.com"])
    }

    // MARK: Import

    @MainActor
    final class Host: MailImportHost {
        var importLibrary: [Subscription] = []
        var isImportLibraryLoaded = true
        var allowsCatalogPrefetch = true
        var allowsImportLogoRequests = false
        var isImportFormPresented = false
        var activeImportSheetID: UUID?
        var isShowingImport = false
        var hasImportStoreRecovery = false
        var importCategories: [OboloCore.Category] = OboloCore.Category.seeded
        var prefills: [SubscriptionFormPrefill] = []
        var asked: [String] = []
        var gate: Gate?

        func presentImportAdd(prefill: SubscriptionFormPrefill) {
            prefills.append(prefill)
            activeImportSheetID = UUID()
            isImportFormPresented = true
        }
        func presentImportEdit(_ id: Subscription.ID) {}
        func importSubscription(_ id: Subscription.ID) -> Subscription? { nil }
        func applyImportLogo(_ data: Data, dark: Data?, to id: Subscription.ID) -> Bool { false }
        func fetchImportLogo(for domain: String) async -> MailFinderLogoData? {
            asked.append(domain)
            return await gate?.fetch(domain)
        }
    }

    static let catalog = ServiceCatalog(services: [
        .init(name: "Netflix", category: "Streaming", website: "netflix.com", manageURL: "https://www.netflix.com/account"),
        .init(name: "Spotify", category: "Music", website: "spotify.com"),
    ])

    static func mailImport(_ host: Host, directory: URL?) -> MailImport {
        let mailImport = MailImport()
        mailImport.finder.reportDirectory = nil
        mailImport.services = catalog
        mailImport.begin(model: host, store: nil, reportsDirectory: nil, serviceLogoDirectory: directory)
        return mailImport
    }

    static func candidate(_ name: String, sender: String) -> SubscriptionCandidate {
        let merchant = MerchantResolver.identity(named: name, sender: sender)
        let evidence = MailEvidence(messageID: "m-\(name)", date: now, channel: .direct, merchant: merchant,
                                    product: nil, kind: .charge, amount: 12, currency: "EUR", statedCycle: .monthly,
                                    subject: "Your receipt", sender: sender)
        return SubscriptionCandidate(id: name.lowercased(), merchant: merchant, product: nil, status: .active,
                                     confidence: .confirmed, price: 12, currency: "EUR", cycle: .monthly,
                                     nextCharge: nil, basis: "Monthly receipts.", evidence: [evidence])
    }

    @Test func importsAddCarriesWhatTheListKnows() async throws {
        let host = Host()
        let mailImport = Self.mailImport(host, directory: nil)
        mailImport.add(Self.candidate("Netflix", sender: "info@account.netflix.com"), model: host)
        let prefill = try #require(host.prefills.last)
        #expect(prefill.name == "Netflix")
        #expect(prefill.categoryID == OboloCore.Category.seeded[0].id)
        #expect(prefill.manageURLText == "https://www.netflix.com/account")
        #expect(prefill.website != nil)
    }

    @Test func aLogoTheListKeepsIsNotFetchedForAResultAndGoesIntoTheSheet() async throws {
        let directory = Self.temporaryDirectory()
        let store = ServiceLogoStore(directory: directory, domains: Set(Self.catalog.domains))
        try store.save(Self.data, for: "netflix.com")
        try store.writeIndex(["netflix.com": Self.entry(1, found: true), "spotify.com": Self.entry(1, found: true)])
        let host = Host()
        let mailImport = Self.mailImport(host, directory: directory)
        try await Self.waitUntil { mailImport.serviceLogos.held == ["netflix.com"] }
        #expect(mailImport.logoImages(for: "netflix.com") != nil)

        let requests = mailImport.logoRequests(host, done: mailImport.logos.done.union(mailImport.serviceLogos.held))
        #expect(!requests.first.contains("netflix.com"))

        mailImport.add(Self.candidate("Netflix", sender: "info@netflix.com"), model: host)
        #expect(host.prefills.last?.logoData == Self.png)
    }

    @Test func disablingCatalogPrefetchPausesTheQueueUntilReenabled() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = Host()
        let gate = Gate()
        host.gate = gate
        let mailImport = MailImport()
        mailImport.services = ServiceCatalog(services: Self.catalog.services + [
            .init(name: "Third", category: "Music", website: "third.example")
        ])
        mailImport.begin(model: host, store: nil, reportsDirectory: nil, serviceLogoDirectory: directory)
        mailImport.startServiceLogos(host)
        try await Self.waitUntil { gate.inFlight == 2 }
        host.allowsCatalogPrefetch = false
        for domain in Self.catalog.domains { gate.answer(domain, Self.data) }
        try await Self.waitUntil { mailImport.serviceLogos.held.count == 2 }
        #expect(host.asked.count == 2)
        #expect(mailImport.serviceLogos.remaining == 1)

        host.allowsCatalogPrefetch = true
        mailImport.startServiceLogos(host)
        try await Self.waitUntil { gate.inFlight == 1 }
        #expect(host.asked.last == "third.example")
        gate.answer("third.example", Self.data)
        try await Self.waitUntil { mailImport.serviceLogos.remaining == 0 }
    }

    @Test func catalogAndScanPermissionsAreIndependent() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = Host()
        host.allowsCatalogPrefetch = false
        let store = ImportResultsStore(directory: directory)
        var sample = ImportBackgroundTests.sample(unseen: false)
        sample.candidates = [Self.candidate("Example", sender: "info@merchant.example")]
        try store.save(sample)
        let account = AccountLogosTests.saved("you@gmail.com", .gmail)
        let mailImport = MailImport()
        mailImport.services = Self.catalog
        mailImport.begin(model: host, store: store, reportsDirectory: nil,
                         accounts: InMemoryEmailAccountStore([(account, "test")]), resolver: OfflineDNSResolver(),
                         serviceLogoDirectory: directory.appendingPathComponent("catalog"))

        mailImport.startServiceLogos(host)
        mailImport.fetchLogos(host)
        mailImport.fetchAccountLogos(host)
        #expect(!mailImport.serviceLogos.started)
        #expect(mailImport.logos.done.isEmpty && mailImport.accountLogos.done.isEmpty)

        host.allowsCatalogPrefetch = true
        mailImport.startServiceLogos(host)
        try await Self.waitUntil { host.asked.count >= 2 }
        #expect(Set(host.asked) == Set(Self.catalog.domains))

        host.allowsImportLogoRequests = true
        mailImport.fetchLogos(host)
        mailImport.fetchAccountLogos(host)
        try await Self.waitUntil { host.asked.count >= 4 }
        #expect(Set(host.asked) == Set(Self.catalog.domains + ["merchant.example", "gmail.com"]))
    }

    @Test func thePrefetchStartsOnlyOutsideADemoOnceTheLibraryIsLoaded() async throws {
        let directory = Self.temporaryDirectory()
        let host = Host()
        host.isImportLibraryLoaded = false
        let mailImport = Self.mailImport(host, directory: directory)
        mailImport.startServiceLogos(host)
        #expect(!mailImport.serviceLogos.started)
        host.isImportLibraryLoaded = true
        mailImport.startServiceLogos(host)
        #expect(mailImport.serviceLogos.started)
        try await Self.waitUntil { host.asked.count == 2 }
        #expect(host.asked == ["netflix.com", "spotify.com"])

        let demoHost = Host()
        let demo = Self.mailImport(demoHost, directory: nil)
        demo.finder.showDemo(MailFinder.DemoSnapshot(phase: .finished))
        demo.startServiceLogos(demoHost)
        #expect(!demo.serviceLogos.started)
        try await Task.sleep(for: .milliseconds(30))
        #expect(demoHost.asked.isEmpty)
    }
}
