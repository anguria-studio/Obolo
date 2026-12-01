import Foundation
import OboloCore
import Testing

struct PayPalHistoryTests {
    @Test func monthlyEvidenceUsesCalendarMonthsAndDeduplicatesTransactions() throws {
        let start = [
            finding("jan", on: "2026-01-31"),
            finding("feb", on: "2026-02-28"),
            finding("mar", on: "2026-03-30"),
            finding("copy", on: "2026-04-04", transactionID: "mar")
        ]
        let weak = try #require(PayPalHistory.suggestions(from: start, asOf: day("2026-04-12")).first)
        #expect(weak.paypal?.status == .recentPattern)
        #expect(weak.paypal?.paymentCount == 3)
        #expect(weak.paypal?.expectedNext == day("2026-04-30"))
        #expect(weak.prefill.price == nil)
        #expect(weak.prefill.requiresCycleSelection)
        #expect(weak.findings.allSatisfy { $0.sourceURL != nil })
        #expect(!weak.findings.contains { $0.messageID == "copy" })

        let mature = start + [finding("apr", on: "2026-04-30")]
        let strong = try #require(PayPalHistory.suggestions(from: mature, asOf: day("2026-05-04")).first)
        #expect(strong.prefill.cycle == .monthly)
        #expect(strong.prefill.price == 10 && strong.prefill.currency == "EUR")
        #expect(strong.prefill.reviewLastPayment)
        #expect(strong.prefill.anchorDate == nil)
    }

    @Test func annualEvidenceExpiresIntoUncertainState() throws {
        let receipts = [finding("previous", on: "2025-11-28"), finding("latest", on: "2026-12-03")]
        let recent = try #require(PayPalHistory.suggestions(from: receipts, asOf: day("2026-12-05")).first)
        #expect(recent.paypal?.recurrence == .yearly)
        #expect(recent.prefill.cycle == .yearly)
        let late = try #require(PayPalHistory.suggestions(from: receipts, asOf: day("2028-01-01")).first)
        #expect(late.paypal?.status == .checkRenewal)
        #expect(late.paypal?.expectedNext == nil)
        #expect(late.prefill.cycle == nil)
    }

    @Test func missedCycleAndLaterPaymentKeepCancellationUncertain() throws {
        let receipts = [
            finding("jan", on: "2026-01-05"),
            finding("feb", on: "2026-02-05"),
            finding("apr", on: "2026-04-05")
        ]
        let gap = try #require(PayPalHistory.suggestions(from: receipts, asOf: day("2026-04-06")).first)
        #expect(gap.paypal?.status == .checkRenewal)
        #expect(gap.prefill.price == nil)

        let cancelled = receipts + [finding("cancel", on: "2026-04-11", kind: .cancelled, amount: nil)]
        let ended = try #require(PayPalHistory.suggestions(from: cancelled, asOf: day("2026-04-20")).first)
        #expect(ended.paypal?.status == .cancelled)
        let later = cancelled + [finding("late", on: "2026-04-16")]
        let unexpected = try #require(PayPalHistory.suggestions(from: later, asOf: day("2026-04-20")).first)
        #expect(unexpected.paypal?.status == .paymentsAfterCancellation)
        #expect(unexpected.findings.contains { $0.messageID == "late" })
        #expect(unexpected.prefill.cycle == nil)
    }

    @Test func unrelatedOrUnattributablePurchasesDoNotSuggestRecurrence() {
        let variable = [
            finding("a", on: "2026-01-04", amount: 10),
            finding("b", on: "2026-02-04", amount: 11),
            finding("c", on: "2026-03-04", amount: 12),
            finding("d", on: "2026-04-04", currency: "USD")
        ]
        #expect(PayPalHistory.suggestions(from: variable, asOf: day("2026-04-05")).isEmpty)

        let scopes = [
            finding("one", on: "2026-01-04", merchantIdentifier: "first@example.org"),
            finding("two", on: "2026-01-04", merchantIdentifier: "second@example.org"),
            finding("ambiguous-1", on: "2026-02-04"),
            finding("ambiguous-2", on: "2026-03-04"),
            finding("ambiguous-3", on: "2026-04-04")
        ]
        #expect(PayPalHistory.suggestions(from: scopes, asOf: day("2026-04-05")).isEmpty)
    }

    @Test func frequentEqualPaymentsCannotBeThinnedToMonthlyOrYearly() {
        let dates = [
            "2025-11-26", "2025-12-03", "2025-12-10", "2025-12-17", "2025-12-24", "2025-12-31",
            "2026-01-07", "2026-01-14", "2026-01-21", "2026-01-28", "2026-02-04", "2026-02-11",
            "2026-02-18", "2026-02-25", "2026-03-04", "2026-03-11", "2026-03-18", "2026-03-25",
            "2026-11-25", "2026-12-02"
        ]
        let receipts = dates.map { finding($0, on: $0) }
        #expect(PayPalHistory.suggestions(from: receipts, asOf: day("2026-12-06")).isEmpty)
    }

    @Test func offScheduleSamePricePaymentMakesEarlierRunUncertain() throws {
        let dates = ["2026-01-04", "2026-02-04", "2026-03-04", "2026-04-04"]
        let receipts = dates.map { finding($0, on: $0) } + [
            finding("different-amount", on: "2026-02-20", amount: 25),
            finding("off-schedule", on: "2026-04-12")
        ]
        let history = try #require(PayPalHistory.suggestions(from: receipts, asOf: day("2026-04-20")).first)
        #expect(history.paypal?.status == .checkRenewal)
        #expect(history.paypal?.paymentCount == 4)
        #expect(history.paypal?.expectedNext == nil)
        #expect(history.prefill.price == nil)
        #expect(history.findings.contains { $0.messageID == "off-schedule" })
        #expect(!history.findings.contains { $0.messageID == "different-amount" })
    }

    @Test func authorizationAloneRequiresManualTerms() throws {
        let authorization = finding("auth", on: "2026-04-04", kind: .authorization, amount: nil)
        let history = try #require(PayPalHistory.suggestions(from: [authorization], asOf: day("2026-04-05")).first)
        #expect(history.paypal?.status == .authorizationOnly)
        #expect(history.prefill.name == "Paper Ledger")
        #expect(history.prefill.price == nil && history.prefill.cycle == nil)
        #expect(history.prefill.requiresCycleSelection)
    }

    private func finding(
        _ messageID: String, on iso: String, kind: PayPalReceipt.Kind = .payment,
        amount: Decimal? = 10, currency: String = "EUR", transactionID: String? = nil,
        merchantIdentifier: String? = nil
    ) -> MailFinding {
        let date = day(iso)
        let name = "Paper Ledger"
        let receipt = PayPalReceipt(merchant: name, amount: amount, currency: amount == nil ? nil : currency,
                                    date: date, transactionID: kind == .payment ? transactionID ?? messageID : nil,
                                    kind: kind, excerpt: name, merchantIdentifier: merchantIdentifier,
                                    agreementID: nil, cycle: nil)
        let suggestion = MailSuggestion(name: name, event: kind == .cancelled ? .cancelled : .ongoing,
                                        excerpt: name, subject: "Synthetic PayPal activity", date: date)
        return MailFinding(messageID: messageID, suggestion: suggestion, facts: nil,
                           sourceURL: URL(string: "https://example.org/message/" + messageID), payPalReceipt: receipt)
    }

    private func day(_ iso: String) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return BillingDay(isoDate: iso)!.startOfDay(in: calendar)
    }
}
