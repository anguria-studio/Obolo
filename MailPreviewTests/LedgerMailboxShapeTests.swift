import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Series shaped like a real consumer mailbox: intermediaries next to direct mail,
/// sampled series with inferred siblings, lifecycle notices that name things differently.
struct LedgerMailboxShapeTests {
    private let asOf = Fixture.asOf
    private let paypal = "PayPal <service@paypal.it>"
    private let play = "Google Play <googleplay-noreply@google.com>"

    private func build(_ evidence: [MailEvidence]) -> LedgerResult { SubscriptionLedger.build(from: evidence, asOf: asOf) }

    private var mobile: [MailEvidence] {
        Fixture.series("vm", from: "2026-06-30", count: 5, sender: paypal, name: "Very Mobile", amount: "7.99") + [
            Fixture.mail("vm-top1", "2026-11-10", from: paypal, name: "Very Mobile", amount: "15.00"),
            Fixture.mail("vm-top2", "2026-11-20", from: paypal, name: "Very Mobile", amount: "10.00"),
        ]
    }

    private var registrar: [MailEvidence] {
        let direct = "Aruba <comunicazioni@staff.aruba.it>"
        return [
            Fixture.mail("ar-23", "2023-02-26", from: paypal, name: "Aruba Spa", amount: "17.07"),
            Fixture.mail("ar-24", "2024-02-26", from: paypal, name: "Aruba Spa", amount: "17.07"),
            Fixture.mail("ar-25", "2025-02-26", from: paypal, name: "Aruba Spa", amount: "18.29"),
            Fixture.mail("ar-26", "2026-02-26", from: paypal, name: "Aruba Spa", amount: "18.29"),
            Fixture.mail("ar-inv", "2026-02-27", from: direct, product: "Dominio 'example.com'", amount: "18.29"),
            Fixture.mail("ar-news", "2026-09-01", .other, from: direct),
        ]
    }

    private var endedStreaming: [MailEvidence] {
        Fixture.series("nf", from: "2022-12-30", count: 18, sender: paypal, name: "NETFLIX SERVICES ITALY SRL", amount: "17.99")
    }

    private var rides: [MailEvidence] {
        var items = [Fixture.mail("ub-auth", "2023-01-05", .authorization, from: paypal, name: "Uber Payments BV")]
        var seed: UInt64 = 7
        var day = 5
        var dates = [String]()
        while dates.count < 60 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            day += Int(seed >> 33) % 46 + 1
            let date = Fixture.shift("2023-01-05", days: day)
            if date > "2026-11-28" { break }
            dates.append(date)
        }
        let stated: Set<Int> = [0, dates.count / 3, 2 * dates.count / 3, dates.count - 3, dates.count - 2, dates.count - 1]
        for (index, date) in dates.enumerated() {
            let read = stated.contains(index)
            items.append(Fixture.mail("ub-\(index)", date, from: paypal, name: "Uber Payments BV",
                                      amount: read ? "\(12 + index % 9 * 5).\(10 + index % 7 * 9)" : nil,
                                      certainty: read ? .stated : .inferred))
        }
        items.append(Fixture.mail("ubv-1", "2025-03-14", from: paypal, name: "Uber BV", amount: "23.40"))
        items.append(Fixture.mail("ubv-2", "2025-08-02", from: paypal, name: "Uber BV", amount: "9.75"))
        return items
    }

    private var telecom: [MailEvidence] {
        let sender = "TIM <servizioclienti@telecomitalia.it>"
        let amounts: [Int: String] = [0: "31.20", 4: "29.90", 7: "33.45", 8: "29.90", 9: "30.10"]
        var items = (0..<10).map { index -> MailEvidence in
            let issued = Fixture.shift("2026-02-21", months: index)
            return Fixture.mail("tim-\(index)", issued, .upcomingCharge, from: sender, product: "Linea Fissa",
                                amount: amounts[index], next: Fixture.shift("2026-03-09", months: index),
                                certainty: amounts[index] == nil ? .inferred : .stated)
        }
        items.append(Fixture.mail("tim-auth", "2024-03-01", .authorization, from: paypal, name: "TELECOM ITALIA SPA"))
        return items
    }

    private var planUpgrade: [MailEvidence] {
        let sender = "Anthropic, PBC <invoice+statements@mail.anthropic.com>"
        return Fixture.series("cl-pro", from: "2025-12-29", count: 8, sender: sender, product: "Claude Pro", amount: "21.96") +
            Fixture.series("cl-max", from: "2026-08-29", count: 4, sender: sender, product: "Claude Max", amount: "109.80")
    }

    private var playStorage: [MailEvidence] {
        [
            Fixture.mail("go-remind", "2026-07-05", .upcomingCharge, from: play, name: "Google One", amount: "19.99",
                         cycle: .yearly, next: "2026-07-19", subscription: "SOP.3302-0000-0000-00001"),
            Fixture.mail("go-paid", "2026-07-19", from: play, name: "Google One", product: "100 GB", amount: "19.99",
                         cycle: .yearly, reference: "SOP.3302-0000-0000-00001..0", subscription: "SOP.3302-0000-0000-00001"),
            Fixture.mail("go-cancel", "2026-07-25", .cancelled, from: play, name: "Google One", access: "2027-07-19",
                         subscription: "SOP.3302-0000-0000-00001"),
        ]
    }

    private var gym: [MailEvidence] {
        let sender = "Basic-Fit <basic-fit@communication.basic-fit.com>"
        var welcome = Fixture.mail("gym-start", "2023-08-29", .started, from: sender, product: "Basic", amount: "9.99",
                                   cycle: .everyFourWeeks, excerpt: "basic première période de 4 semaines: 9.99€")
        welcome.isIntroductoryAmount = true
        return [
            welcome,
            Fixture.mail("gym-news", "2025-02-11", .other, from: "Basic-Fit <noreply@communication.basic-fit.com>"),
            Fixture.mail("gym-card", "2026-07-17", from: sender, product: "Carte de remplacement", amount: "20.00"),
            Fixture.mail("gym-promo", "2026-10-01", .other, from: sender, product: "Ultimate"),
        ]
    }

    private var cancelledYearly: [MailEvidence] {
        let sender = "DeepL <no-reply@deepl.com>"
        return [
            Fixture.mail("dl-paid", "2025-12-10", from: sender, product: "DeepL Pro", amount: "89.99", cycle: .yearly),
            Fixture.mail("dl-cancel", "2026-11-20", .cancelled, from: sender, product: "DeepL Translate"),
        ]
    }

    private var singleReceipt: [MailEvidence] {
        [Fixture.mail("sp-paid", "2026-03-05", from: "Spotify <no-reply@spotify.com>", product: "Premium Individual",
                      amount: "10.99", cycle: .monthly)]
    }

    private var refundedYearly: [MailEvidence] {
        let sender = "Midjourney Inc <invoice@midjourney.com>"
        return [
            Fixture.mail("mj-paid", "2025-12-19", from: sender, product: "Basic Plan", amount: "117.12", cycle: .yearly, reference: "2541-4252-8219"),
            Fixture.mail("mj-refund", "2025-12-19", .refund, from: sender, amount: "117.12", reference: "3136-1852-8816"),
        ]
    }

    private var expiryNags: [MailEvidence] {
        (0..<6).map { Fixture.mail("id-\($0)", Fixture.shift("2026-08-01", days: $0 * 12), .ended,
                                   from: "InfoCert <comunicazioni@mail.infocert.it>", product: "SPID Personale") }
    }

    private var renewalNotices: [MailEvidence] {
        let sender = "Good Morning Italia <mail@goodmorningitalia.it>"
        return [
            Fixture.mail("gm-25", "2025-11-28", .upcomingCharge, from: sender, next: "2025-12-12"),
            Fixture.mail("gm-26", "2026-11-27", .upcomingCharge, from: sender, next: "2026-12-11"),
            Fixture.mail("gm-news", "2026-04-14", .other, from: sender),
        ]
    }

    private var insurance: [MailEvidence] {
        [
            Fixture.mail("pr-25", "2025-07-02", from: "Prima Assicurazioni <certificato@prima.it>", product: "Polizza auto",
                         amount: "412.00", cycle: .yearly),
            Fixture.mail("pr-26", "2026-07-01", from: "Prima Assicurazioni <certificato@prima.it>", product: "Polizza auto PRP425743816",
                         amount: "438.50", cycle: .yearly),
            Fixture.mail("pr-docs", "2026-07-01", .other, from: "contratti@documenti.prima.it", product: "Polizza auto PRP425743816"),
        ]
    }

    private var hourlyRental: [MailEvidence] {
        let sender = "MacRent.cloud <invoice+statements@stripe.com>"
        return [
            Fixture.mail("mr-1", "2026-10-19", from: sender, amount: "4.50"),
            Fixture.mail("mr-2", "2026-10-24", from: sender, amount: "12.00"),
            Fixture.mail("mr-3", "2026-10-25", from: sender, amount: "6.00"),
        ]
    }

    private var irregularInvoices: [MailEvidence] {
        ["2026-02-10", "2026-04-21", "2026-06-03", "2026-09-18"].enumerated().map {
            Fixture.mail("dr-\($0.offset)", $0.element, from: "Studio Medico Bianchi <no-reply@quadernoblu.example>", amount: "70.00")
        }
    }

    @Test func mobilePlanIgnoresTopUps() throws {
        let result = build(mobile)
        let candidate = try #require(result.candidates.first)
        #expect(result.candidates.count == 1)
        #expect(candidate.cycle == .monthly && candidate.price == Decimal(string: "7.99") && candidate.status == .active)
        #expect(candidate.merchant.name == "Very Mobile")
    }

    @Test func registrarIsOneYearlyContractAcrossChannels() throws {
        let result = build(registrar)
        let candidate = try #require(result.candidates.first)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        #expect(candidate.cycle == .yearly && candidate.price == Decimal(string: "18.29") && candidate.confidence == .confirmed)
        #expect(candidate.priceTimeline.map(\.price) == [Decimal(string: "17.07")!, Decimal(string: "18.29")!])
        #expect(candidate.nextCharge == Fixture.day("2027-02-26"))
        #expect(candidate.merchant.name == "Aruba")
    }

    @Test func longStoppedSeriesIsEnded() {
        let result = build(endedStreaming)
        #expect(result.candidates.isEmpty)
        #expect(result.dismissed.map(\.reason) == [.ended])
        #expect(result.dismissed.first?.merchant.name == "Netflix")
    }

    @Test func sampledPayPerUseIsUsage() {
        let result = build(rides)
        #expect(result.candidates.isEmpty)
        #expect(result.dismissed.count == 1 && result.dismissed.first?.reason == .usage)
    }

    @Test func sampledTelecomInvoicesAreOneVaryingBill() throws {
        let result = build(telecom)
        let candidate = try #require(result.candidates.first)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        #expect(candidate.cycle == .monthly && candidate.priceVaries && candidate.price == Decimal(string: "30.10"))
        #expect(candidate.status == .active)
    }

    @Test func planUpgradeIsOnePriceChange() throws {
        let result = build(planUpgrade)
        let candidate = try #require(result.candidates.first)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        #expect(candidate.cycle == .monthly && candidate.price == Decimal(string: "109.80") && !candidate.priceVaries)
        #expect(candidate.product == "Claude Max" && candidate.confidence == .confirmed)
        #expect(candidate.priceTimeline.count == 2)
    }

    @Test func playCancellationKeepsAccess() throws {
        let result = build(playStorage)
        let candidate = try #require(result.candidates.first)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        #expect(candidate.status == .cancelledWithAccess && candidate.accessEnds == Fixture.day("2027-07-19"))
        #expect(candidate.cycle == .yearly && candidate.price == Decimal(string: "19.99"))
        #expect(candidate.merchant.name == "Google One")
    }

    @Test func gymOnDirectDebitSurvivesAOneOffFee() throws {
        let result = build(gym)
        let candidate = try #require(result.candidates.first)
        #expect(result.candidates.count == 1)
        #expect(candidate.confidence == .review && candidate.cycle == .everyFourWeeks)
        #expect(candidate.price == nil, "neither the first-period price nor a replacement-card fee is the rate")
        #expect(candidate.merchant.name == "Basic-Fit")
    }

    @Test func cancellationWithoutDateKeepsThePaidPeriod() throws {
        let result = build(cancelledYearly)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.status == .cancelledWithAccess && candidate.accessEnds == Fixture.day("2026-12-10"))
        #expect(candidate.cycle == .yearly)
    }

    @Test func singleOldReceiptStaysForReview() throws {
        let result = build(singleReceipt)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.confidence == .review && candidate.cycle == .monthly && candidate.price == Decimal(string: "10.99"))
    }

    @Test func refundUnderAnotherReferenceCancelsTheCharge() {
        let result = build(refundedYearly)
        #expect(result.candidates.isEmpty && result.dismissed.map(\.reason) == [.refunded])
    }

    @Test func expiryNagsAreNotASubscription() {
        let result = build(expiryNags)
        #expect(result.candidates.isEmpty && result.dismissed.count == 1)
    }

    @Test func yearlyRenewalNoticesWithoutAPrice() throws {
        let result = build(renewalNotices)
        let candidate = try #require(result.candidates.first)
        #expect(candidate.cycle == .yearly && candidate.price == nil && candidate.nextCharge == Fixture.day("2026-12-11"))
    }

    @Test func insurerAndItsDocumentSenderAreOnePolicy() throws {
        let result = build(insurance)
        let candidate = try #require(result.candidates.first)
        #expect(result.candidates.count == 1 && result.dismissed.isEmpty)
        #expect(candidate.cycle == .yearly && candidate.price == Decimal(string: "438.50") && candidate.priceTimeline.count == 2)
    }

    @Test func irregularPaymentsAreNotSubscriptions() {
        #expect(build(hourlyRental).candidates.isEmpty)
        #expect(build(irregularInvoices).candidates.isEmpty)
    }

    @Test func wholeMailboxKeepsMerchantsApart() {
        let all = mobile + registrar + endedStreaming + rides + telecom + planUpgrade + playStorage + gym + cancelledYearly +
            singleReceipt + refundedYearly + expiryNags + renewalNotices + insurance + hourlyRental + irregularInvoices
        let result = build(all.reversed())
        let names = result.candidates.map(\.merchant.name).sorted()
        #expect(names == ["Anthropic", "Aruba", "Basic-Fit", "DeepL", "Good Morning Italia", "Google One",
                          "Prima Assicurazioni", "Spotify", "TIM", "Very Mobile"])
        #expect(Set(result.dismissed.map(\.merchant.name)).isSuperset(of: ["Netflix", "Uber", "Midjourney", "InfoCert"]))
    }
    /// Shapes from a first live run, mixed into one mailbox: each contract is one entry.
    @Test func liveRunShapesAreOneEntryEach() {
        let transfer = [Fixture.mail("lr-fail", "2026-11-25", .paymentFailed, from: "Sendwise <alerts@sendwise.example>")]
        let storage = [Fixture.mail("lr-start", "2023-06-01", .started, from: "Harbor Storage <conti@harborstorage.example>", amount: "36.00", cycle: .yearly),
                       Fixture.mail("lr-p1", "2026-02-10", from: "Harbor Storage <conti@harborstorage.example>", amount: "12.50"),
                       Fixture.mail("lr-p2", "2026-07-25", from: "Harbor Storage <conti@harborstorage.example>", amount: "7.00")]
        let host = [Fixture.mail("lr-h1", "2025-01-20", from: "Nimbus Host <billing@nimbushost.example>", amount: "96.00"),
                    Fixture.mail("lr-h2", "2026-01-18", from: "Nimbus Host <billing@nimbushost.example>", amount: "102.70"),
                    Fixture.mail("lr-h3", "2026-03-02", from: "Nimbus Host <billing@nimbushost.example>", amount: "24.00")]
        let notes = [Fixture.mail("lr-n", "2026-10-15", .upcomingCharge, from: "Quillpad <billing@quillpad.example>", amount: "89.88", cycle: .yearly),
                     Fixture.mail("lr-c", "2026-10-15", .cancelled, from: "Quillpad <billing@quillpad.example>")]
        let freelancer = (0..<6).map { Fixture.mail("lr-pp\($0)", Fixture.shift("2026-01-12", days: $0 * 41), from: paypal, name: "Lorenzo Gallo",
                                                    amount: "\(300 + $0 * 15).00") }
            + [Fixture.mail("lr-inv", "2026-06-02", .upcomingCharge, from: "Lorenzo Gallo [Billbook] <notifiche@billbook.example>", amount: "450.00")]
        let result = build((mobile + registrar + planUpgrade + transfer + storage + host + notes + freelancer).reversed())
        let entries = result.candidates.map { ($0.merchant.name, true) } + result.dismissed.map { ($0.merchant.name, false) }
        for (name, candidate) in [("Sendwise", false), ("Harbor Storage", true), ("Nimbus Host", true), ("Quillpad", false), ("Lorenzo Gallo", false)] {
            let found = entries.filter { $0.0 == name }
            #expect(found.count == 1 && found.first?.1 == candidate, "\(name): \(found)")
        }
        #expect(entries.allSatisfy { !$0.0.contains("[") && !$0.0.contains("]") })
    }
}
