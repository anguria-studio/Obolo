import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Hostless unit tests for `MailImport`'s state machine (sign-in flows, Keychain failures,
/// synchronous `onReadEnded` persistence & chip/notice labeling, add/sheet saving, account
/// removal, and clear semantics).
@MainActor
@Suite struct MailImportTests {
    @MainActor
    final class FakeHost: MailImportHost {
        var importLibrary: [Subscription] = []
        var isImportLibraryLoaded = true
        var isImportFormPresented = false
        var activeImportSheetID: UUID?
        var isShowingImport = false
        var hasImportStoreRecovery = false
        var presentedAddPrefills: [SubscriptionFormPrefill] = []
        var presentedEdits: [Subscription.ID] = []
        var presentedEditOverrides: [(id: Subscription.ID, prefill: SubscriptionFormPrefill?)] = []
        var appliedLogos: [Subscription.ID] = []

        func presentImportAdd(prefill: SubscriptionFormPrefill) {
            presentedAddPrefills.append(prefill)
            let id = UUID()
            activeImportSheetID = id
            isImportFormPresented = true
        }

        func presentImportEdit(_ id: Subscription.ID) {
            presentedEdits.append(id)
        }

        func presentImportEdit(_ id: Subscription.ID, prefill: SubscriptionFormPrefill?) {
            presentedEditOverrides.append((id, prefill))
        }

        func importSubscription(_ id: Subscription.ID) -> Subscription? {
            importLibrary.first { $0.id == id }
        }

        func applyImportLogo(_ data: Data, dark: Data?, to id: Subscription.ID) -> Bool {
            appliedLogos.append(id)
            return true
        }

        func fetchImportLogo(for domain: String) async -> MailFinderLogoData? { nil }
    }

    @MainActor
    final class FakeDock: ImportDockSink {
        var shown: [Double?] = []
        var clears = 0
        func show(_ fraction: Double?) { shown.append(fraction) }
        func clear() { clears += 1 }
    }

    @MainActor
    final class FailingKeychainStore: EmailAccountStore {
        var stored: [SavedEmailAccount] = []
        var lookup: EmailPasswordLookup = .failed(errSecAuthFailed)
        func accounts() -> [SavedEmailAccount] { stored }
        func password(for id: String) -> String? { nil }
        func passwordLookup(for id: String) -> EmailPasswordLookup { lookup }
        func save(_ account: SavedEmailAccount, password: String) throws { stored.append(account) }
        func update(_ account: SavedEmailAccount) throws {}
        func remove(id: String) throws { stored.removeAll { $0.id == id } }
    }

    private static let now = Date(timeIntervalSince1970: 1_796_299_200)
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func temporaryStore() -> ImportResultsStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("obolo-mailimport-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Import", isDirectory: true)
        return ImportResultsStore(directory: dir)
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { Issue.record("Timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func makeCandidate(id: String = "loomwise", name: String = "Loomwise") -> SubscriptionCandidate {
        let merchant = MerchantResolver.identity(named: name, sender: "billing@\(id).example")
        let ev = MailEvidence(messageID: "m-\(id)", date: now, channel: .direct, merchant: merchant,
                              product: "Pro", kind: .charge, amount: Decimal(string: "9.99"), currency: "EUR",
                              statedCycle: .monthly, subject: "Your \(name) receipt", sender: "billing@\(id).example")
        return SubscriptionCandidate(id: id, merchant: merchant, product: "Pro", status: .active,
                                     confidence: .confirmed, price: Decimal(string: "9.99"), currency: "EUR",
                                     cycle: .monthly, nextCharge: now.addingTimeInterval(30 * 86_400),
                                     basis: "Monthly receipts.", evidence: [ev])
    }

    @Test func startScanSurfacesKeychainErrorAndMissingPassword() {
        let host = FakeHost()
        let saved = SavedEmailAccount(address: "ada@gmail.com", providerID: .gmail, host: "imap.gmail.com",
                                      port: 993, userName: "ada@gmail.com", added: Self.now, lastRead: nil)
        let store = FailingKeychainStore()
        store.stored = [saved]

        let mailImport = MailImport()
        mailImport.finder.reportDirectory = nil
        mailImport.begin(model: host, store: nil, reportsDirectory: nil, accounts: store, resolver: OfflineDNSResolver())

        // Keychain error surfaces on Start without falsely opening the password form.
        mailImport.startScan()
        #expect(mailImport.showsStart && mailImport.setup.form == nil)
        #expect(mailImport.setup.startError?.contains("Keychain") == true)

        // Missing password opens the saved account's form instead.
        store.lookup = .notFound
        mailImport.setup.startError = nil
        mailImport.startScan()
        #expect(mailImport.showsStart && mailImport.setup.form?.savedID == saved.id)
    }

    @Test func fastFileReadOverIncompleteMailPersistsAndReportsFilesRead() async throws {
        let resultsStore = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: resultsStore.directory.deletingLastPathComponent()) }

        var initial = ImportBackgroundTests.sample(unseen: false)
        initial.ending = .incomplete
        initial.counts.accounts = ["Ada@Example.com"]
        try resultsStore.save(initial)

        let host = FakeHost()
        host.isShowingImport = false
        let dock = FakeDock()
        var notices = [(MailFinderPresentation.ScanState, MailFinderPresentation.EndNotice, Bool)]()
        var clearedNotices = 0

        let mailImport = MailImport()
        mailImport.finder.reportDirectory = nil
        mailImport.dock = dock
        mailImport.isWindowVisible = { false }
        mailImport.postNotice = { state, notice, onScreen in notices.append((state, notice, onScreen)) }
        mailImport.clearDeliveredNotice = { clearedNotices += 1 }
        mailImport.begin(model: host, store: resultsStore, reportsDirectory: nil,
                         accounts: InMemoryEmailAccountStore(), resolver: OfflineDNSResolver())
        #expect(mailImport.finder.phase == .incomplete)

        // Pick 1 tiny invalid file so the detached task finishes almost instantaneously.
        let tmp = resultsStore.directory.deletingLastPathComponent().appendingPathComponent("note.pdf")
        try Data("not a pdf".utf8).write(to: tmp)
        mailImport.readFiles([tmp])
        try await Self.waitUntil { mailImport.finder.phase != .scanning }

        // Synchronous onReadEnded fired: persisted to disk, marked unseen, chip & notice report "Files read" (not incomplete).
        #expect(mailImport.unseen)
        #expect(resultsStore.load()?.unseen == true)
        let chip = try #require(mailImport.chip(host))
        #expect(chip.label.hasPrefix("Files read"))
        #expect(notices.count == 1 && notices[0].0 == .finished && notices[0].1.title == "Files read")

        // Opening Import marks results seen and clears delivered Notification Center alerts.
        host.isShowingImport = true
        mailImport.importShown(windowActive: true)
        #expect(!mailImport.unseen)
        #expect(clearedNotices == 1)
    }

    @Test func newScanOpensStartOverKeptResultsAndBackReturnsToThem() async throws {
        let resultsStore = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: resultsStore.directory.deletingLastPathComponent()) }
        var sample = ImportBackgroundTests.sample(unseen: false)
        sample.counts.accounts = ["Ada@Example.com"]
        try resultsStore.save(sample)

        let host = FakeHost()
        let mailImport = MailImport()
        mailImport.finder.reportDirectory = nil
        mailImport.begin(model: host, store: resultsStore, reportsDirectory: nil,
                         accounts: InMemoryEmailAccountStore(), resolver: OfflineDNSResolver())
        #expect(mailImport.page == .results && !mailImport.startCoversResults)
        let found = mailImport.finder.candidates.map(\.id)

        // New scan: Start, and nothing is read or replaced.
        mailImport.showStart()
        #expect(mailImport.page == .start && mailImport.startCoversResults)
        #expect(mailImport.finder.phase != .scanning && mailImport.finder.phase != .connecting)
        #expect(mailImport.finder.candidates.map(\.id) == found)

        // ‹ Results: the kept results, as they were.
        mailImport.backToResults()
        #expect(mailImport.page == .results && !mailImport.startCoversResults)
        #expect(mailImport.finder.candidates.map(\.id) == found)
        #expect(resultsStore.load() != nil)

        // Files chosen on Start join the results, and the results show once they are read.
        mailImport.showStart()
        let file = resultsStore.directory.deletingLastPathComponent().appendingPathComponent("note.pdf")
        try Data("not a pdf".utf8).write(to: file)
        mailImport.readFiles([file])
        try await Self.waitUntil { mailImport.finder.phase != .scanning }
        #expect(mailImport.page == .results)

        // Leaving Import from Start shows the results on the way back in.
        mailImport.showStart()
        mailImport.importHidden()
        #expect(mailImport.page == .results)
    }

    @Test func removeAccountScrubsKeychainMemoryAndDiskAndClearRespectsConnecting() throws {
        let resultsStore = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: resultsStore.directory.deletingLastPathComponent()) }
        var sample = ImportBackgroundTests.sample(unseen: false)
        sample.counts.accounts = ["Ada@Example.com"]
        try resultsStore.save(sample)

        let saved = SavedEmailAccount(address: "ada@example.com", providerID: nil, host: "imap.example.com",
                                      port: 993, userName: "ada@example.com", added: Self.now, lastRead: nil)
        let accountStore = InMemoryEmailAccountStore([(saved, "secret")])
        let host = FakeHost()

        let mailImport = MailImport()
        mailImport.finder.reportDirectory = nil
        mailImport.begin(model: host, store: resultsStore, reportsDirectory: nil,
                         accounts: accountStore, resolver: OfflineDNSResolver())

        mailImport.removeAccount(saved)
        #expect(accountStore.accounts().isEmpty)
        #expect(resultsStore.load()?.counts.accounts == [EmailSetupPresentation.forgottenAccount])
        #expect(mailImport.finder.scanAccounts.map(\.account.name) == [EmailSetupPresentation.forgottenAccount])

        // Clear is ignored while .connecting, then succeeds when .stopped.
        mailImport.finder.phase = .connecting
        mailImport.clearKeptResults()
        #expect(resultsStore.load() != nil)

        mailImport.finder.phase = .stopped
        mailImport.clearKeptResults()
        #expect(resultsStore.load() == nil && mailImport.finder.phase == .connect)
    }

    @Test func addSheetSavedAndDemoMarkAddedWorkCleanly() {
        let host = FakeHost()
        let mailImport = MailImport()
        mailImport.finder.reportDirectory = nil
        mailImport.begin(model: host, store: nil, reportsDirectory: nil,
                         accounts: InMemoryEmailAccountStore(), resolver: OfflineDNSResolver())

        let candidate = Self.makeCandidate()
        mailImport.add(candidate, model: host)
        let sheetID = host.activeImportSheetID
        #expect(sheetID != nil && host.presentedAddPrefills.count == 1)

        let sub = Subscription(name: "Loomwise", categoryID: Category.ID(), price: Decimal(string: "9.99")!,
                               currency: "EUR", cycle: .monthly, website: "loomwise.example")
        host.importLibrary = [sub]
        mailImport.sheetSaved(sub, sheetID: sheetID!, model: host)
        #expect(mailImport.added[candidate.id] == sub.id)
        #expect(mailImport.addedThisVisit.contains(candidate.id))

        // Demo pre-added helper marks a row added without presenting a modal sheet.
        mailImport.finder.showDemo(MailFinder.DemoSnapshot(phase: .finished, candidates: [candidate]))
        host.presentedAddPrefills = []
        mailImport.markDemoAdded(candidate)
        #expect(host.presentedAddPrefills.isEmpty)
        #expect(mailImport.demoAdded.count == 1 && mailImport.added[candidate.id] == mailImport.demoAdded[0].id)
    }

    @Test func addForwardsPrefetchedLogoIntoDialogPrefill() async throws {
        // 1x1 PNG bytes so NSImage(data:) succeeds inside MailFinderLogos.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2dIAAAAASUVORK5CYII=")!
        let host = FakeHost()
        let mailImport = MailImport()
        mailImport.finder.reportDirectory = nil
        mailImport.begin(model: host, store: nil, reportsDirectory: nil,
                         accounts: InMemoryEmailAccountStore(), resolver: OfflineDNSResolver())

        let candidate = Self.makeCandidate()
        mailImport.logos.request(MailFinderPresentation.LogoRequests(first: ["loomwise.example"], later: [])) { _ in
            MailFinderLogoData(logo: png, dark: png)
        }
        try await Self.waitUntil { mailImport.logos.logo(for: "loomwise.example") != nil }

        mailImport.add(candidate, model: host)
        let prefill = try #require(host.presentedAddPrefills.last)
        #expect(prefill.logoData == png && prefill.darkLogoData == png)
    }

    @Test func overrideExistingPrefillsScanBillingWhilePreservingUserIdentity() throws {
        let host = FakeHost()
        let mailImport = MailImport()
        mailImport.finder.reportDirectory = nil
        mailImport.begin(model: host, store: nil, reportsDirectory: nil,
                         accounts: InMemoryEmailAccountStore(), resolver: OfflineDNSResolver())

        let customCategory = Category.ID()
        let existing = Subscription(
            name: "Loomwise (Work)",
            categoryID: customCategory,
            price: Decimal(string: "5.00")!,
            currency: "EUR",
            currentPriceSince: BillingDay(isoDate: "2026-01-04"),
            cycle: .yearly,
            reminderLeadDays: 3,
            website: "custom.loomwise.example",
            notes: "Keep my personal note"
        )
        host.importLibrary = [existing]

        let candidate = Self.makeCandidate()
        mailImport.overrideExisting(existing, with: candidate, model: host)

        let overrideCall = try #require(host.presentedEditOverrides.last)
        #expect(overrideCall.id == existing.id)
        let prefill = try #require(overrideCall.prefill)
        #expect(prefill.name == nil)
        #expect(prefill.categoryID == nil)
        #expect(prefill.website == nil)
        #expect(prefill.price == Decimal(string: "9.99"))
        #expect(prefill.currency == "EUR")
        #expect(prefill.cycle == .monthly)

        let draft = SubscriptionDraft(existing, isNew: false, prefill: prefill, calendar: .current)
        let saved = try #require(draft.subscription())
        #expect(saved.id == existing.id)
        #expect(saved.name == "Loomwise (Work)")
        #expect(saved.categoryID == customCategory)
        #expect(saved.website == "custom.loomwise.example")
        #expect(saved.notes == "Keep my personal note")
        #expect(saved.reminderLeadDays == 3)
        #expect(saved.price == Decimal(string: "9.99"))
        #expect(saved.cycle == .monthly)
    }
}
