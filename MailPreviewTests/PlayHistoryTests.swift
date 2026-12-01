import Foundation
import OboloCore
import Testing

struct PlayHistoryTests {
    private let order = "GPA.1234-5678-9012-34567"

    @Test func cancelledAccessIsVisibleUntilExplicitEndButNeverRenews() throws {
        let payment = finding("paid", on: "2026-11-02", orderID: order + "..1", amount: 12, cycle: .monthly,
                              renewal: "2026-12-02", paymentMethod: "Visa •••• 1234")
        let cancel = finding("cancel", on: "2026-11-12", kind: .cancelled, orderID: order, accessEnd: "2026-12-02")
        let straggler = finding("old reminder", on: "2026-11-22", kind: .renewalReminder, orderID: order,
                                amount: 12, cycle: .monthly, renewal: "2026-12-02")
        let visible = try #require(PlayHistory.suggestions(from: [payment, cancel, straggler], asOf: day("2026-12-01")).first)
        #expect(visible.play?.status == .cancelledWithAccess)
        #expect(visible.play?.accessEndDate == day("2026-12-02"))
        #expect(visible.play?.renewalDate == nil)
        #expect(visible.play?.lastPaidDate == day("2026-11-02"))
        #expect(visible.play?.paymentMethod == "Visa •••• 1234")
        #expect(visible.prefill.status == .cancelled)
        #expect(visible.prefill.billingStoppedOn?.isoDate == "2026-11-12")
        #expect(visible.prefill.endsOn?.isoDate == "2026-12-02")
        #expect(visible.prefill.nextRenewalDate == nil)
        #expect(visible.prefill.anchorDate == nil)
        #expect(visible.findings.allSatisfy { $0.sourceURL != nil })
        #expect(PlayHistory.suggestions(from: [payment, cancel, straggler], asOf: day("2026-12-03")).isEmpty)
    }

    @Test func successfulNewRenewalAfterCancellationEndMayRestoreBilling() throws {
        let payment = finding("paid", on: "2026-10-15", orderID: order + "..1", amount: 12, cycle: .monthly)
        let cancel = finding("cancel", on: "2026-10-20", kind: .cancelled, orderID: order, accessEnd: "2026-11-15")
        let duplicate = finding("forward", on: "2026-11-22", orderID: order + "..1", amount: 12, cycle: .monthly)
        #expect(PlayHistory.suggestions(from: [payment, cancel, duplicate], asOf: day("2026-11-23")).isEmpty)
        let restart = finding("new paid renewal", on: "2026-11-24", orderID: order + "..2", amount: 13,
                              cycle: .monthly, renewal: "2026-12-24")
        let current = try #require(PlayHistory.suggestions(from: [payment, cancel, duplicate, restart],
                                                            asOf: day("2026-11-25")).first)
        #expect(current.play?.status == .active)
        #expect(current.play?.lastPaidDate == day("2026-11-24"))
        #expect(current.prefill.price == 13)
        #expect(current.prefill.nextRenewalDate?.isoDate == "2026-12-24")
        #expect(current.findings.count == 3)
    }

    @Test func futureTermsAreSeparateFromLastPaidEvidence() throws {
        let introductory = finding("intro", on: "2026-11-20", kind: .introPriceEnding, amount: 15,
                                   cycle: .monthly, renewal: "2026-12-29")
        let reminder = finding("notice", on: "2026-11-23", kind: .renewalReminder, amount: 15,
                               cycle: .monthly, renewal: "2026-12-29")
        let futureOnly = try #require(PlayHistory.suggestions(from: [introductory, reminder],
                                                               asOf: day("2026-12-01")).first)
        #expect(futureOnly.play?.status == .active)
        #expect(futureOnly.play?.nextAmount == 15)
        #expect(futureOnly.play?.lastPaidDate == nil && futureOnly.play?.amount == nil)
        #expect(futureOnly.prefill.price == 15 && !futureOnly.prefill.reviewLastPayment)

        let receipt = finding("paid", on: "2026-11-29", amount: 4, cycle: .monthly)
        let withPayment = try #require(PlayHistory.suggestions(from: [receipt, introductory, reminder],
                                                                asOf: day("2026-12-01")).first)
        #expect(withPayment.play?.lastPaidDate == day("2026-11-29"))
        #expect(withPayment.play?.amount == 4 && withPayment.play?.nextAmount == 15)
        #expect(withPayment.prefill.anchorDate == nil)
    }

    @Test func ambiguousPlanOnlyEvidenceCannotDisplaceTwoExplicitOrders() {
        let baseTwo = "SOP.1234-5678-9012-11111"
        let one = finding("one", on: "2026-11-09", orderID: order, amount: 12, cycle: .monthly,
                          account: "first@example.org")
        let two = finding("two", on: "2026-11-09", orderID: baseTwo, amount: 12, cycle: .monthly,
                          account: "second@example.org")
        let ambiguous = finding("cancel", on: "2026-11-10", kind: .cancelled, accessEnd: "2026-12-02")
        let results = PlayHistory.suggestions(from: [one, two, ambiguous], asOf: day("2026-11-16"))
        #expect(results.count == 2)
        #expect(results.allSatisfy { $0.play?.status == .active && $0.findings.count == 1 })
    }

    @Test func billingProblemsAreReviewOnlyAndStaleOrExpiredHistoriesAreHidden() throws {
        let old = finding("old paid", on: "2026-01-03", amount: 12, cycle: .monthly)
        #expect(PlayHistory.suggestions(from: [old], asOf: day("2026-11-27")).isEmpty)
        let failure = finding("failed", on: "2026-11-25", kind: .billingProblem)
        let reminder = finding("reminder", on: "2026-11-26", kind: .renewalReminder, renewal: "2026-12-02")
        let unresolved = try #require(PlayHistory.suggestions(from: [old, failure, reminder],
                                                               asOf: day("2026-11-27")).first)
        #expect(unresolved.play?.status == .billingProblem)
        #expect(unresolved.play?.canAdd == false)
        #expect(unresolved.prefill.status == nil)
        let expired = finding("expired", on: "2026-11-26", kind: .expired)
        #expect(PlayHistory.suggestions(from: [old, failure, reminder, expired], asOf: day("2026-11-27")).isEmpty)
    }

    @Test func sameOrderAssociatesAliasAndUnnamedCancellationWithoutActiveGhost() throws {
        let receipt = finding("receipt", on: "2026-11-02", orderID: order + "..1", amount: 12, cycle: .monthly,
                              plan: "100 GB (Google One)")
        let alias = finding("alias", on: "2026-11-10", kind: .cancelled, orderID: order, accessEnd: "2026-12-02",
                            plan: "Google One 100 GB")
        let unnamed = finding("unnamed", on: "2026-11-11", kind: .cancelled, orderID: order, accessEnd: "2026-12-02",
                              plan: "")
        for notice in [alias, unnamed] {
            let results = PlayHistory.suggestions(from: [notice, receipt], asOf: day("2026-11-19"))
            #expect(results.count == 1)
            let result = try #require(results.first)
            #expect(result.play?.status == .cancelledWithAccess)
            #expect(!result.name.isEmpty)
            #expect(result.findings.count == 2)
        }
    }

    @Test func sameOrderDoesNotJoinDistinctProductsOrAttributeAnAmbiguousUnnamedNotice() {
        let first = finding("first", on: "2026-11-02", orderID: order + "..1", amount: 12, cycle: .monthly,
                             plan: "Google One 100 GB")
        let second = finding("second", on: "2026-11-02", orderID: order + "..1", amount: 14, cycle: .monthly,
                              plan: "YouTube Premium")
        let unnamed = finding("unnamed", on: "2026-11-11", kind: .cancelled, orderID: order, accessEnd: "2026-12-02",
                              plan: "")
        let results = PlayHistory.suggestions(from: [first, second, unnamed], asOf: day("2026-11-19"))
        #expect(results.count == 2)
        #expect(results.allSatisfy { $0.play?.status == .active && $0.findings.count == 1 })
    }

    @Test func uniqueGroundedPlanJoinsComplementaryOrderAndSkuInEitherOrder() throws {
        let receipt = finding("paid", on: "2026-11-09", orderID: order, amount: 12, cycle: .monthly)
        let reminder = finding("reminder", on: "2026-11-16", kind: .renewalReminder, amount: 13,
                               cycle: .monthly, renewal: "2026-12-09", sku: "paper-ledger-monthly")
        for input in [[receipt, reminder], [reminder, receipt]] {
            let results = PlayHistory.suggestions(from: input, asOf: day("2026-11-19"))
            #expect(results.count == 1)
            let result = try #require(results.first)
            #expect(result.findings.count == 2)
            #expect(result.play?.amount == 12 && result.play?.nextAmount == 13)
        }
    }

    private func finding(
        _ id: String, on iso: String, kind: PlayReceipt.Kind = .payment, orderID: String? = nil,
        amount: Decimal? = nil, cycle: BillingCycle? = nil, renewal: String? = nil, accessEnd: String? = nil,
        account: String? = nil, paymentMethod: String? = nil, plan: String = "Paper Ledger", sku: String? = nil
    ) -> MailFinding {
        let date = day(iso)
        let name = plan
        let receipt = PlayReceipt(plan: name, amount: amount, currency: amount == nil ? nil : "EUR",
                                  date: date, renewalDate: renewal.map(day), accessEndDate: accessEnd.map(day),
                                  orderID: orderID, orderBase: nil, cycle: cycle, paymentMethod: paymentMethod,
                                  kind: kind, excerpt: name, accountIdentifier: account, sku: sku)
        let suggestion = MailSuggestion(name: name, event: kind == .cancelled ? .cancelled : .ongoing,
                                        excerpt: name, subject: "Synthetic Google Play activity", date: date)
        return MailFinding(messageID: id, suggestion: suggestion, facts: nil,
                           sourceURL: URL(string: "https://example.org/message/" + id), playReceipt: receipt)
    }

    private func day(_ iso: String) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return BillingDay(isoDate: iso)!.startOfDay(in: calendar)
    }
}
