import Foundation
import Testing
@testable import OboloImport

/// Replays the ledger over the evidence of a saved scan report, so a ledger change can be
/// checked against a real scan without reading mail again. Runs only when
/// `OBOLO_SCAN_REPORT` names a report (pass `TEST_RUNNER_OBOLO_SCAN_REPORT=<path>` to xcodebuild).
struct LedgerReplayTests {
    static let reportPath = ProcessInfo.processInfo.environment["OBOLO_SCAN_REPORT"].flatMap { $0.isEmpty ? nil : $0 }

    @Test(.enabled(if: reportPath != nil, "Set OBOLO_SCAN_REPORT to a scan report to replay it"))
    func replayLedgerOverSavedScanReport() throws {
        let path = try #require(Self.reportPath)
        let report = try MailScanReport.decode(Data(contentsOf: URL(fileURLWithPath: path)))
        let evidence = report.evidence.compactMap(\.mailEvidence)
        if evidence.count != report.evidence.count {
            print("Replay: \(report.evidence.count - evidence.count) evidence records use values this build does not know; left out.")
        }
        let result = SubscriptionLedger.build(from: evidence, asOf: report.asOf)
        print("Replay of \(URL(fileURLWithPath: path).lastPathComponent): \(evidence.count) evidence, as of \(report.asOf). Report had \(report.candidates.count) candidates and \(report.dismissed.count) dismissed; replay has \(result.candidates.count) and \(result.dismissed.count).")
        for candidate in result.candidates {
            let price = SubscriptionLedger.format(candidate.price, candidate.currency) ?? (candidate.priceVaries ? "varies" : "no price")
            let cycle = candidate.cycle.map(MailScanReport.text) ?? "no cycle"
            print("CANDIDATE \(candidate.merchant.name)\(candidate.product.map { " · \($0)" } ?? "") | \(candidate.status.rawValue) | \(candidate.confidence) | \(price) \(cycle) | \(candidate.evidence.count) evidence | \(candidate.basis)")
        }
        for item in result.dismissed {
            print("DISMISSED \(item.merchant.name) | \(item.reason.rawValue) | \(item.evidence.count) evidence | \(item.basis)")
        }
    }
}
