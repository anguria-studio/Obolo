import AppKit
import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// The email accounts' provider logos: kept on disk with the saved accounts, fetched once,
/// never for a custom domain or in a demo. Synthetic accounts and invented image bytes only.
@MainActor
@Suite struct AccountLogosTests {
    @MainActor
    final class LogoHost: MailImportHost {
        var importLibrary: [Subscription] = []
        var isImportLibraryLoaded = true
        var isImportFormPresented = false
        var activeImportSheetID: UUID?
        var isShowingImport = false
        var hasImportStoreRecovery = false
        /// Domains asked for, in order.
        var asked: [String] = []
        var answers = true

        func presentImportAdd(prefill: SubscriptionFormPrefill) {}
        func presentImportEdit(_ id: Subscription.ID) {}
        func importSubscription(_ id: Subscription.ID) -> Subscription? { nil }
        func applyImportLogo(_ data: Data, dark: Data?, to id: Subscription.ID) -> Bool { false }

        func fetchImportLogo(for domain: String) async -> MailFinderLogoData? {
            asked.append(domain)
            return answers ? MailFinderLogoData(logo: AccountLogosTests.png, dark: nil) : nil
        }
    }

    /// A 32-pixel square PNG.
    static let png: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }()

    static func temporaryStore() -> AccountLogoStore {
        AccountLogoStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("obolo-account-logos-\(UUID().uuidString)", isDirectory: true))
    }

    static func saved(_ address: String, _ provider: EmailProvider.ID?) -> SavedEmailAccount {
        SavedEmailAccount(address: address, providerID: provider, host: "imap.example.com", port: 993,
                          userName: address, added: Date(timeIntervalSince1970: 0), lastRead: nil)
    }

    static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { Issue.record("Timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func mailImport(_ accounts: [SavedEmailAccount], store: AccountLogoStore?,
                                   host: LogoHost) -> MailImport {
        let mailImport = MailImport()
        mailImport.finder.reportDirectory = nil
        mailImport.begin(model: host, store: nil, reportsDirectory: nil,
                         accounts: InMemoryEmailAccountStore(accounts.map { ($0, "secret") }),
                         resolver: OfflineDNSResolver(), logoStore: store)
        return mailImport
    }

    @Test func storeKeepsOnlyKnownProviderDomains() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(store.domains().isEmpty)
        try store.save(MailFinderLogoData(logo: Self.png, dark: Self.png), for: "gmail.com")
        #expect(store.domains() == ["gmail.com"])
        #expect(store.load("gmail.com") == MailFinderLogoData(logo: Self.png, dark: Self.png))
        // A domain outside the table is never written, whatever its name.
        #expect(throws: AccountLogoStore.StoreError.self) {
            try store.save(MailFinderLogoData(logo: Self.png, dark: nil), for: "example.com")
        }
        #expect(throws: AccountLogoStore.StoreError.self) {
            try store.save(MailFinderLogoData(logo: Self.png, dark: nil), for: "../gmail.com")
        }
        #expect(store.load("example.com") == nil)
        store.remove("gmail.com")
        #expect(store.domains().isEmpty)
    }

    @Test func savedAccountsLogoIsFetchedOnceAndKeptForTheNextLaunch() async throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let host = LogoHost()
        let mailImport = Self.mailImport([Self.saved("you@gmail.com", .gmail)], store: store, host: host)

        mailImport.fetchAccountLogos(host)
        try await Self.waitUntil { mailImport.accountLogos.held.contains("gmail.com") }
        #expect(host.asked == ["gmail.com"])
        #expect(store.domains() == ["gmail.com"])
        // Asked again in the same launch: nothing more.
        mailImport.fetchAccountLogos(host)
        #expect(host.asked == ["gmail.com"])

        // The next launch reads it from disk and asks for nothing.
        let nextHost = LogoHost()
        let next = Self.mailImport([Self.saved("you@gmail.com", .gmail)], store: store, host: nextHost)
        #expect(next.accountLogos.held == ["gmail.com"])
        next.fetchAccountLogos(nextHost)
        #expect(nextHost.asked.isEmpty)
    }

    @Test func failedFetchIsNotRetriedUntilTheNextLaunch() async throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let host = LogoHost()
        host.answers = false
        let mailImport = Self.mailImport([Self.saved("you@icloud.com", .icloud)], store: store, host: host)
        mailImport.fetchAccountLogos(host)
        try await Self.waitUntil { host.asked.count == 1 }
        try await Task.sleep(for: .milliseconds(30))
        mailImport.fetchAccountLogos(host)
        #expect(host.asked == ["icloud.com"])
        #expect(mailImport.accountLogos.held.isEmpty)
        #expect(store.domains().isEmpty)
    }

    @Test func customDomainAndDemoMakeNoRequest() {
        let host = LogoHost()
        let custom = Self.mailImport([Self.saved("pat@example.com", nil)], store: nil, host: host)
        custom.fetchAccountLogos(host)
        #expect(host.asked.isEmpty)

        let demo = Self.mailImport([Self.saved("you@gmail.com", .gmail)], store: nil, host: host)
        demo.finder.showDemo(MailFinder.DemoSnapshot(phase: .connect))
        demo.fetchAccountLogos(host)
        #expect(host.asked.isEmpty)
    }

    @Test func removingTheLastAccountOfAProviderDeletesItsLogo() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        try store.save(MailFinderLogoData(logo: Self.png, dark: nil), for: "gmail.com")
        try store.save(MailFinderLogoData(logo: Self.png, dark: nil), for: "icloud.com")
        let gmail = Self.saved("you@gmail.com", .gmail)
        let workspace = Self.saved("pat@example.com", .googleWorkspace)
        let icloud = Self.saved("you@icloud.com", .icloud)
        let mailImport = Self.mailImport([gmail, workspace, icloud], store: store, host: LogoHost())

        mailImport.removeAccount(icloud)
        #expect(store.domains() == ["gmail.com"])
        // Gmail's logo stays while another account uses Google.
        mailImport.removeAccount(gmail)
        #expect(store.domains() == ["gmail.com"])
        mailImport.removeAccount(workspace)
        #expect(store.domains().isEmpty)
    }
}
