import Foundation
import NIOIMAP
import OboloCore
@testable import OboloImport
import Testing

@Suite("OboloImport standalone package smoke tests")
struct OboloImportTests {
    @Test func bundledServiceCatalogLoadsFromPackageModule() throws {
        let catalog = ServiceCatalog.bundled
        #expect(catalog.services.count == 288)
        let spotify = try #require(catalog.reconcile(name: "Spotify").service)
        #expect(spotify.website == "spotify.com")
    }

    @Test func csvStatementBuildsMonthlySubscription() async throws {
        let csv = """
        Date,Description,Amount,Currency
        2026-06-15,SPOTIFY AB STOCKHOLM SE,-10.99,EUR
        2026-07-15,SPOTIFY AB STOCKHOLM SE,-10.99,EUR
        2026-08-15,SPOTIFY AB STOCKHOLM SE,-10.99,EUR
        """
        let reader = ImportFileReader(extractDocument: { _ in [] }, defaultCurrency: "EUR", catalog: .bundled)
        let read = await reader.read(Data(csv.utf8), name: "statement.csv", fileDate: nil, url: nil, known: [])
        #expect(read.outcome == .found)
        let ledger = SubscriptionLedger.build(from: read.evidence, asOf: Date(timeIntervalSince1970: 1_787_500_000))
        let candidate = try #require(ledger.candidates.first)
        #expect(candidate.merchant.domain == "spotify.com")
        #expect(candidate.cycle == .monthly)
        #expect(candidate.price == Decimal(string: "10.99"))
    }

    @Test func imapCommandPolicyEnforcesReadOnlyBoundary() throws {
        try IMAPCommandPolicy.check(.capability)
        try IMAPCommandPolicy.check(.examine(.inbox))
        #expect(throws: EmailError.self) {
            try IMAPCommandPolicy.check(.expunge)
        }
    }

    @Test func deviceWordingResolvesPerPlatform() {
        #expect(ImportDevice.thisDevice(for: .mac) == "this Mac")
        #expect(ImportDevice.thisDevice(for: .iPhone) == "this iPhone")
    }
}
