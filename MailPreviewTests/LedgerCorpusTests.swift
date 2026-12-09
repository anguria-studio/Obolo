import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// One synthetic mailbox, each merchant labelled with what the ledger should conclude.
/// Message IDs start with the label's tag, so every result can be traced to its merchant.
enum LedgerCorpus {
    enum Expected {
        case subscription(BillingCycle?, price: String?)
        case dismissed(DismissedMerchant.Reason)
    }

    struct Labelled: Sendable {
        let tag: String
        let expected: Expected
        let evidence: [MailEvidence]
    }

    static func tag(of item: MailEvidence) -> String { String(item.messageID.prefix { $0 != ":" }) }

    static let mailbox: [Labelled] = {
        var box = [Labelled]()
        func add(_ tag: String, _ expected: Expected, _ build: (String) -> [MailEvidence]) {
            box.append(Labelled(tag: tag, expected: expected, evidence: build(tag + ":")))
        }
        let paypal = "PayPal <service@paypal.it>"
        let apple = "Apple <no_reply@email.apple.com>"
        let mail = Fixture.mail
        let series = Fixture.series

        // Subscriptions.
        add("streamly", .subscription(.monthly, price: "9.99")) {
            series($0 + "c", "2025-12-15", 12, 1, 0, "Streamly <billing@streamly.example>", nil, nil, "9.99", nil, "EUR", nil)
        }
        add("netflix", .subscription(.monthly, price: "17.99")) { p in
            (0..<6).flatMap { month -> [MailEvidence] in
                let date = Fixture.shift("2026-06-05", months: month)
                return [mail(p + "pp\(month)", date, .charge, paypal, "NETFLIX SERVICES ITALY SRL", nil, "17.99", "EUR", nil, nil, nil, "PP\(month)", nil, .stated, "PayPal", ""),
                        mail(p + "nf\(month)", Fixture.shift(date, days: 1), .charge, "Netflix <info@account.netflix.com>", nil, "Premium", "17.99", "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
            } + [mail(p + "promo", "2026-11-20", .other, "Netflix <info@account.netflix.com>", nil, nil, nil, "EUR", nil, nil, nil, nil, nil, .stated, nil, "New this week")]
        }
        add("vault", .subscription(.yearly, price: "18.29")) { p in
            [mail(p + "a", "2024-12-10", .charge, "Vault Notes <billing@vaultnotes.example>", nil, nil, "17.07", "EUR", nil, nil, nil, nil, nil, .stated, nil, ""),
             mail(p + "b", "2025-12-10", .charge, "Vault Notes <billing@vaultnotes.example>", nil, nil, "18.29", "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("tellus", .subscription(.monthly, price: "30.40")) {
            series($0 + "bill", "2026-06-12", 6, 1, 0, "Tellus Telecom SpA <fatture@tellustelecom.example>", nil, nil, nil,
                   ["29.90", "31.20", "30.05", "33.10", "28.75", "30.40"], "EUR", nil)
        }
        add("shield", .subscription(.yearly, price: "89.00")) { p in
            [mail(p + "y", "2026-03-01", .charge, "Shield VPN <billing@shieldvpn.example>", nil, "Shield VPN 1 year", "89.00", "EUR", .yearly, "2027-03-01", nil, nil, nil, .stated, "Visa 4242", "")]
        }
        add("fleet", .subscription(.monthly, price: "9.99")) { p in
            series(p + "fee", "2026-06-08", 6, 1, 0, "Fleet Mobile <billing@fleetmobile.example>", nil, "Fleet Unlimited", "9.99", nil, "EUR", nil)
                + [("t1", "2026-06-21", "5.00"), ("t2", "2026-08-02", "20.00"), ("t3", "2026-08-30", "15.00"), ("t4", "2026-10-17", "10.00")]
                .map { mail(p + $0.0, $0.1, .charge, "Fleet Mobile <billing@fleetmobile.example>", nil, "Top-up", $0.2, "EUR", nil, nil, nil, nil, nil, .stated, nil, "") }
        }
        add("desk-seat", .subscription(.monthly, price: "12.00")) {
            series($0 + "s", "2026-05-02", 7, 1, 0, "Desk Suite <billing@desksuite.example>", nil, "Business Seat", "12.00", nil, "EUR", nil)
        }
        add("desk-storage", .subscription(.monthly, price: "3.00")) {
            series($0 + "s", "2026-06-18", 6, 1, 0, "Desk Suite <billing@desksuite.example>", nil, "Storage Add-on", "3.00", nil, "EUR", nil)
        }
        add("backup", .subscription(.monthly, price: "4.99")) {
            series($0 + "c", "2026-07-14", 5, 1, 0, paypal, nil, "Cloud Backup", "4.99", nil, "EUR", nil)
        }
        add("sleep", .subscription(.monthly, price: "2.99")) {
            series($0 + "c", "2026-07-06", 5, 1, 0, apple, nil, "Sleep Sounds", "2.99", nil, "EUR", nil)
        }
        add("recipe", .subscription(.yearly, price: "19.99")) { p in
            [mail(p + "c", "2026-02-14", .charge, apple, nil, "Recipe Box Pro", "19.99", "EUR", .yearly, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("gym", .subscription(.monthly, price: "39.00")) { p in
            [mail(p + "start", "2026-02-01", .started, "Iron Gym <soci@irongym.example>", nil, nil, "39.00", "EUR", .monthly, nil, nil, nil, "IG-77", .stated, "SEPA", ""),
             mail(p + "news", "2026-10-15", .other, "Iron Gym <soci@irongym.example>", nil, nil, nil, "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("lingo", .subscription(.monthly, price: "12.99")) { p in
            [mail(p + "t", "2026-11-25", .started, "Lingo Owl <hello@lingoowl.example>", nil, "Lingo Owl Plus", "12.99", "EUR", .monthly, "2026-12-09", nil, nil, nil, .stated, nil, "Your free trial has started")]
        }
        add("cadence", .subscription(.everyFourWeeks, price: "6.50")) {
            series($0 + "c", "2026-06-30", 6, 0, 28, "Cadence Lab <billing@cadencelab.example>", nil, nil, "6.50", nil, "EUR", nil)
        }
        add("insurer", .subscription(.yearly, price: "420.00")) { p in
            let sender = "Assicura Sicura <polizze@assicurasicura.example>"
            return [mail(p + "premium", "2026-04-10", .charge, sender, "Assicura Sicura SpA", "Home policy", "420.00", "EUR", .yearly, nil, nil, "P-2026", nil, .stated, nil, ""),
                    mail(p + "doc", "2026-04-12", .other, sender, nil, "Home policy", nil, "EUR", nil, nil, nil, nil, nil, .stated, nil, "Your policy documents"),
                    mail(p + "tips", "2026-11-01", .other, sender, nil, nil, nil, "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("registrar", .subscription(.yearly, price: "12.00")) { p in
            let sender = "Domainy <billing@domainy.example>"
            return [mail(p + "renewal", "2026-02-20", .charge, sender, nil, "example.org", "12.00", "EUR", .yearly, nil, nil, nil, nil, .stated, nil, ""),
                    mail(p + "reminder", "2026-11-20", .upcomingCharge, sender, nil, "example.org", "12.00", "EUR", .yearly, "2027-02-20", nil, nil, nil, .stated, nil, "")]
        }
        add("quarterly", .subscription(.quarterly, price: "24.00")) {
            series($0 + "c", "2025-12-20", 4, 3, 0, "Quarterly Review <subs@quarterlyreview.example>", nil, nil, "24.00", nil, "EUR", nil)
        }
        add("play", .subscription(.monthly, price: "4.49")) {
            series($0 + "c", "2026-09-09", 3, 1, 0, "Google Play <googleplay-noreply@google.com>", "Paper Apps", "Paper Notes Pro", "4.49", nil, "EUR", .monthly)
        }
        add("spotify", .subscription(.monthly, price: "11.99")) { p in
            (0..<8).flatMap { month -> [MailEvidence] in
                let date = Fixture.shift("2026-04-12", months: month)
                let amount = month < 6 ? "10.99" : "11.99"
                return [mail(p + "pp\(month)", date, .charge, paypal, "Spotify AB", nil, amount, "EUR", nil, nil, nil, "S\(month)", nil, .stated, nil, ""),
                        mail(p + "sp\(month)", date, .charge, "Spotify <no-reply@spotify.com>", nil, "Premium Individual", amount, "EUR", .monthly, nil, nil, nil, nil, .stated, nil, "")]
            }
        }
        add("energy", .subscription(.custom(months: 2), price: "59.30")) { p in
            zip(0..<5, ["61.20", "58.10", "72.45", "66.00", "59.30"]).map { index, amount in
                let issued = Fixture.shift("2026-03-20", months: 2 * index)
                return mail(p + "inv\(index)", issued, .upcomingCharge, "Lumen Energia <bollette@lumenenergia.example>", nil, nil, amount, "EUR", nil,
                            Fixture.shift(issued, days: 15), nil, "F\(index)", nil, .stated, nil, "")
            }
        }
        add("crate", .subscription(.weekly, price: "49.00")) {
            series($0 + "c", "2026-09-01", 13, 0, 7, "Green Crate <orders@greencrate.example>", nil, nil, "49.00", nil, "EUR", nil)
        }
        add("atlas", .subscription(.yearly, price: "29.00")) { p in
            [mail(p + "a", "2025-03-03", .charge, "Atlas Maps <store@atlasmaps.example>", nil, nil, "29.00", "EUR", nil, nil, nil, nil, nil, .stated, nil, ""),
             mail(p + "b", "2026-03-03", .charge, "Atlas Maps <store@atlasmaps.example>", nil, nil, "29.00", "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("pixelcloud", .subscription(.monthly, price: "5.99")) { p in
            series(p + "c", "2026-07-25", 5, 1, 0, "Pixel Cloud <billing@pixelcloud.example>", nil, nil, "5.99", nil, "EUR", nil)
                + [mail(p + "fail", "2026-11-28", .paymentFailed, "Pixel Cloud <billing@pixelcloud.example>", nil, nil, nil, "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("cloudbox", .subscription(.monthly, price: "9.99")) { p in
            series(p + "c", "2026-07-03", 5, 1, 0, "Cloudbox <billing@cloudbox.example>", nil, "Cloudbox 2 TB", "9.99", nil, "EUR", nil)
                + [mail(p + "cancel", "2026-11-20", .cancelled, "Cloudbox <billing@cloudbox.example>", nil, "Pro storage plan", nil, "EUR", nil, nil, "2026-12-03", nil, nil, .stated, nil, "")]
        }
        add("anthropic", .subscription(.monthly, price: "20.00")) { p in
            (0..<6).flatMap { month -> [MailEvidence] in
                let date = Fixture.shift("2026-06-21", months: month)
                return [mail(p + "st\(month)", date, .charge, "Anthropic, PBC <invoice+statements@stripe.com>", nil, "Claude Pro", "20.00", "USD", nil, nil, nil, "IN-\(month)", nil, .stated, nil, ""),
                        mail(p + "an\(month)", date, .charge, "Anthropic <billing@mail.anthropic.com>", nil, "Claude Pro", "20.00", "USD", .monthly, nil, nil, "IN-\(month)", nil, .stated, nil, "")]
            }
        }

        // Not subscriptions.
        add("uber", .dismissed(.usage)) { p in
            var date = "2026-02-06"
            return [mail(p + "auth", "2026-02-04", .authorization, paypal, "Uber Payments BV", nil, nil, "EUR", nil, nil, nil, nil, "B-1", .stated, nil, "")]
                + (0..<24).map { index in
                    defer { date = Fixture.shift(date, days: 3 + (index * 7) % 11) }
                    return mail(p + "r\(index)", date, .charge, paypal, index.isMultiple(of: 2) ? "Uber BV" : "Uber Payments BV", nil,
                                String(format: "%.2f", 7.1 + Double((index * 29) % 19) * 0.97), "EUR", nil, nil, nil, nil, "B-1", .stated, nil, "")
                }
        }
        add("bazaar", .dismissed(.usage)) { p in
            ["2026-01-09", "2026-02-27", "2026-03-03", "2026-04-18", "2026-05-02", "2026-05-29", "2026-07-11", "2026-08-08",
             "2026-08-09", "2026-09-23", "2026-10-30", "2026-11-14", "2026-11-26"].enumerated().map { index, date in
                mail(p + "o\(index)", date, .charge, "Bazaar Market <orders@bazaar.example>", nil, "Order \(1000 + index)",
                     String(format: "%.2f", 12.5 + Double(index * 17 % 13) * 4.3), "EUR", nil, nil, nil, "O\(index)", nil, .stated, nil, "")
            }
        }
        add("doctor", .dismissed(.usage)) { p in
            [("2026-01-15", "80.00"), ("2026-03-02", "80.00"), ("2026-06-20", "120.00"), ("2026-07-01", "80.00"), ("2026-10-09", "60.00")]
                .enumerated().map { index, visit in
                    mail(p + "f\(index)", visit.0, .charge, "Dott. Anna Verdi <anna.verdi@gmail.com>", nil, nil, visit.1, "EUR", nil, nil, nil, nil, nil, .stated, nil, "")
                }
        }
        add("shoes", .dismissed(.noBillingEvidence)) { p in
            (0..<5).map { mail(p + "m\($0)", Fixture.shift("2026-07-01", months: $0), .other, "Trendy Shoes <news@trendyshoes.example>", nil, nil, nil, "EUR", nil, nil, nil, nil, nil, .stated, nil, "Sale") }
        }
        add("gadget", .dismissed(.oneOff)) { p in
            [mail(p + "o", "2026-09-14", .charge, "Gadget Hub <orders@gadgethub.example>", nil, "Headphones", "249.00", "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("oldstream", .dismissed(.ended)) {
            series($0 + "c", "2023-01-03", 18, 1, 0, "Old Stream <billing@oldstream.example>", nil, nil, "7.99", nil, "EUR", nil)
        }
        add("forge", .dismissed(.refunded)) { p in
            [mail(p + "c", "2026-11-10", .charge, "Pixel Forge <billing@pixelforge.example>", nil, nil, "12.00", "EUR", .monthly, nil, nil, nil, nil, .stated, nil, ""),
             mail(p + "r", "2026-11-12", .refund, "Pixel Forge <billing@pixelforge.example>", nil, nil, "12.00", "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("moodboard", .dismissed(.ended)) { p in
            series(p + "c", "2026-05-14", 4, 1, 0, "Moodboard <team@moodboard.example>", nil, nil, "7.99", nil, "EUR", nil)
                + [mail(p + "cancel", "2026-08-20", .cancelled, "Moodboard <team@moodboard.example>", nil, nil, nil, "EUR", nil, nil, "2026-09-14", nil, nil, .stated, nil, "")]
        }
        add("fotobook", .dismissed(.ended)) { p in
            [mail(p + "n", "2026-06-01", .other, "Fotobook <hello@fotobook.example>", nil, nil, nil, "EUR", nil, nil, nil, nil, nil, .stated, nil, "Your plan expires soon"),
             mail(p + "x", "2026-07-01", .ended, "Fotobook <hello@fotobook.example>", nil, "Fotobook Premium", nil, "EUR", nil, nil, nil, nil, nil, .stated, nil, "has expired, renew now")]
        }
        add("rideshare", .dismissed(.noBillingEvidence)) { p in
            [mail(p + "auth", "2026-08-04", .authorization, paypal, "Ride Share Co", nil, nil, "EUR", nil, nil, nil, nil, "B-9", .stated, nil, "")]
        }
        add("snack", .dismissed(.oneOff)) { p in
            [mail(p + "a", "2026-10-03", .charge, "Snack Club <hi@snackclub.example>", nil, nil, "15.00", "EUR", nil, nil, nil, nil, nil, .stated, nil, ""),
             mail(p + "b", "2026-11-03", .charge, "Snack Club <hi@snackclub.example>", nil, nil, "15.00", "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("tickets", .dismissed(.oneOff)) { p in
            [mail(p + "a", "2026-03-11", .charge, paypal, nil, nil, "45.00", "EUR", nil, nil, nil, nil, nil, .stated, nil, ""),
             mail(p + "b", "2026-09-27", .charge, paypal, nil, nil, "60.00", "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("puzzle", .dismissed(.oneOff)) { p in
            [mail(p + "c", "2026-08-08", .charge, apple, nil, "Puzzle Pack", "0.99", "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("oldgym", .dismissed(.noBillingEvidence)) { p in
            [mail(p + "start", "2024-09-01", .started, "Old Gym <info@oldgym.example>", nil, nil, "30.00", "EUR", .monthly, nil, nil, nil, nil, .stated, nil, ""),
             mail(p + "news", "2024-10-01", .other, "Old Gym <info@oldgym.example>", nil, nil, nil, "EUR", nil, nil, nil, nil, nil, .stated, nil, "")]
        }
        add("utility", .subscription(.monthly, price: "30.00")) { LedgerSecondMailboxShapes.utility($0) }
        add("retailer", .subscription(.yearly, price: nil)) { LedgerSecondMailboxShapes.retailer($0) }
        add("ampio", .subscription(.yearly, price: nil)) { LedgerReplayShapes.bigRetailer($0) }
        add("sole", .subscription(.yearly, price: "349.89")) { LedgerReplayShapes.renewal($0) }
        add("chiara", .subscription(nil, price: nil)) { LedgerReplayShapes.policyStart($0) }
        add("lampo", .dismissed(.usage)) { LedgerTwoSupplyShapes.twoServicesPayPerUse($0) }
        add("brezza", .subscription(.monthly, price: "53.00")) { LedgerFullSizeShapes.twoSupplies($0) }
        add("filonet", .subscription(.monthly, price: "33.40")) { LedgerFullSizeShapes.settledTelecom($0) }
        add("sentiero", .dismissed(.usage)) { LedgerAccountShapes.rideReceipts($0) }
        add("brillo", .subscription(.monthly, price: "6.99")) { LedgerOnePaymentShapes.threeMails($0) }
        add("chiavetta", .subscription(.monthly, price: "4.50")) { LedgerOnePaymentShapes.reminderAndReceipt($0) }
        return box
    }()
}

struct LedgerCorpusTests {
    @Test func mailboxMetrics() throws {
        let box = LedgerCorpus.mailbox
        #expect(box.count >= 30)
        let expected = Dictionary(uniqueKeysWithValues: box.map { ($0.tag, $0.expected) })
        let result = SubscriptionLedger.build(from: box.flatMap(\.evidence), asOf: Fixture.asOf)

        var truePositives = Set<String>()
        var falsePositives = [String]()
        var cycleHits = 0, priceHits = 0
        for candidate in result.candidates {
            let tags = Set(candidate.evidence.map(LedgerCorpus.tag))
            guard tags.count == 1, let tag = tags.first, case .subscription(let cycle, let price) = expected[tag],
                  truePositives.insert(tag).inserted else {
                falsePositives.append("\(candidate.merchant.name) \(tags.sorted())")
                continue
            }
            if candidate.cycle == cycle { cycleHits += 1 } else { print("cycle miss \(tag): \(String(describing: candidate.cycle))") }
            if candidate.price == price.flatMap({ Decimal(string: $0) }) { priceHits += 1 } else { print("price miss \(tag): \(String(describing: candidate.price))") }
        }
        let positives = box.filter { if case .subscription = $0.expected { true } else { false } }.map(\.tag)
        let missed = positives.filter { !truePositives.contains($0) }
        var reasonHits = 0
        let negatives = box.compactMap { item -> (String, DismissedMerchant.Reason)? in
            if case .dismissed(let reason) = item.expected { (item.tag, reason) } else { nil }
        }
        for (tag, reason) in negatives {
            let reasons = Set(result.dismissed.filter { $0.evidence.contains { LedgerCorpus.tag(of: $0) == tag } }.map(\.reason))
            if reasons == [reason] { reasonHits += 1 } else { print("reason miss \(tag): \(reasons)") }
        }

        let precision = Double(truePositives.count) / Double(max(result.candidates.count, 1))
        let recall = Double(truePositives.count) / Double(positives.count)
        let cycleAccuracy = Double(cycleHits) / Double(max(truePositives.count, 1))
        let priceAccuracy = Double(priceHits) / Double(max(truePositives.count, 1))
        let reasonAccuracy = Double(reasonHits) / Double(negatives.count)
        print(String(format: "Ledger corpus: %d merchants, %d candidates, precision %.3f, recall %.3f, cycle accuracy %.3f, price accuracy %.3f, dismissal reason accuracy %.3f",
                     box.count, result.candidates.count, precision, recall, cycleAccuracy, priceAccuracy, reasonAccuracy))
        if !falsePositives.isEmpty { print("False positives: \(falsePositives)") }
        if !missed.isEmpty { print("Missed: \(missed)") }

        #expect(precision >= 0.95)
        #expect(recall >= 0.95)
        #expect(cycleAccuracy >= 0.95)
        #expect(priceAccuracy >= 0.9)
        #expect(reasonAccuracy >= 0.9)
        #expect(result.candidates.allSatisfy { !$0.basis.isEmpty && !$0.evidence.isEmpty })
        #expect(result.dismissed.allSatisfy { !$0.basis.isEmpty && !$0.evidence.isEmpty })
        #expect(Set(result.candidates.map(\.id)).count == result.candidates.count)
        #expect(Set(result.dismissed.map(\.id)).count == result.dismissed.count)
    }
}
