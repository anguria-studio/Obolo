import Foundation
import OboloCore

/// Synthetic states for looking at Find subscriptions without mail. Launch with
/// `-finderDemo connect|scanning|results|paused|empty`. Every brand here is invented; in a
/// demo nothing reads mail, signs in to Google, writes a report or stores a row.
@MainActor
enum MailFinderDemo {
    enum Kind: String, CaseIterable {
        case connect, scanning, results, paused, empty
    }

    /// The state asked for on the command line, if any.
    nonisolated static var requested: Kind? {
        UserDefaults.standard.string(forKey: "finderDemo").flatMap { Kind(rawValue: $0.lowercased()) }
    }

    /// Library rows the demo matches against, in place of the real library.
    static let library: [Subscription] = [
        Subscription(name: "Orbitly VPN", categoryID: UUID(), price: money(69), currency: "EUR", cycle: .yearly, website: "orbitly.example")
    ]

    private static var simulation: Task<Void, Never>?

    /// Shows `kind` in `finder` and makes its Find subscriptions run the simulated scan.
    static func start(_ kind: Kind, in finder: MailFinder) {
        finder.onDemoScan = { [weak finder] in
            guard let finder else { return }
            simulate(in: finder)
        }
        switch kind {
        case .connect:
            finder.showDemo(MailFinder.DemoSnapshot(phase: .connect))
        case .scanning:
            simulate(in: finder)
        case .results:
            finder.showDemo(finished(candidates: candidates(), elapsed: 742))
        case .paused:
            var snapshot = finished(candidates: Array(candidates().prefix(6)), elapsed: 388)
            snapshot.phase = .incomplete
            snapshot.checked = 64
            snapshot.inferred = 9
            snapshot.remainingSeries = 7
            snapshot.gmailCanResume = true
            snapshot.error = "Gmail asked Obolo to slow down. Try again in a few minutes."
            snapshot.dismissed = Array(snapshot.dismissed.prefix(2))
            finder.showDemo(snapshot)
        case .empty:
            var snapshot = finished(candidates: [], elapsed: 95)
            snapshot.total = 37
            snapshot.checked = 21
            snapshot.inferred = 0
            snapshot.dismissed = []
            snapshot.skipReasons = [:]
            finder.showDemo(snapshot)
        }
    }

    private static func finished(candidates: [SubscriptionCandidate], elapsed: TimeInterval) -> MailFinder.DemoSnapshot {
        MailFinder.DemoSnapshot(
            phase: .finished, gmailAddress: address, total: 412, checked: 141, inferred: 23,
            skipReasons: ["The message is no longer available": 2, "A PDF couldn’t be read": 1],
            elapsed: elapsed, candidates: candidates, dismissed: dismissed()
        )
    }

    private static let address = "someone@example.com"

    /// A scan that lists, then reads, adding suggestions as it goes. Stop ends it where it is.
    private static func simulate(in finder: MailFinder) {
        simulation?.cancel()
        let all = candidates()
        let planned = 141
        let started = Date()
        simulation = Task { @MainActor in
            var total = 0
            var checked = 0
            var snapshot = MailFinder.DemoSnapshot(phase: .scanning, gmailAddress: address, detail: "Listing…", clockRuns: true)
            @MainActor func show() {
                snapshot.elapsed = Date().timeIntervalSince(started)
                finder.showDemo(snapshot)
            }
            show()
            while total < 412 {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, finder.phase == .scanning else { return }
                total = min(412, total + 61)
                snapshot.total = total
                snapshot.detail = "Listing · Google Play… \(total) matches so far"
                show()
            }
            snapshot.readsPlanned = planned
            while checked < planned {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, finder.phase == .scanning else { return }
                checked = min(planned, checked + 5)
                snapshot.checked = checked
                snapshot.inferred = checked / 6
                snapshot.detail = "Reading messages \(checked + 1) of ~\(planned)…"
                // Suggestions arrive as their evidence is read, and the list re-sorts.
                let shown = all.count * checked / planned
                let ids = Set(all.prefix(shown).map(\.id))
                snapshot.candidates = all.filter { ids.contains($0.id) }
                if checked > planned / 2 { snapshot.dismissed = Array(dismissed().prefix(checked * 5 / planned)) }
                show()
            }
            var done = finished(candidates: all, elapsed: Date().timeIntervalSince(started))
            done.skipReasons = ["The message is no longer available": 2, "A PDF couldn’t be read": 1]
            finder.showDemo(done)
        }
    }

    // MARK: Data

    private static var calendar: Calendar { MailFinderPresentation.calendar }

    /// An exact two-place amount: a float literal turned into `Decimal` keeps binary noise.
    private static func money(_ value: Double) -> Decimal { Decimal(string: String(format: "%.2f", value))! }

    /// A day relative to today, in GMT.
    private static func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: Date()))!
    }

    private static func billingDay(_ offset: Int) -> BillingDay { BillingDay(day(offset), calendar: calendar) }

    private static func merchant(_ name: String, _ domain: String?) -> MerchantIdentity {
        MerchantIdentity(name: name, key: name.lowercased(), domain: domain)
    }

    private static func mail(_ merchant: MerchantIdentity, _ offset: Int, _ kind: MailEvidence.Kind, _ subject: String,
                             amount: Decimal? = nil, cycle: BillingCycle? = nil, channel: MailEvidence.Channel = .direct,
                             next: Int? = nil, ends: Int? = nil, inferred: Bool = false, intro: Bool = false,
                             product: String? = nil, excerpt: String = "") -> MailEvidence {
        let id = "demo-\(merchant.key)-\(offset)-\(kind.rawValue)"
        let amount = amount.map { money(NSDecimalNumber(decimal: $0).doubleValue) }
        return MailEvidence(
            messageID: id, date: day(offset), channel: channel, merchant: merchant, product: product, kind: kind,
            certainty: inferred ? .inferred : .stated, amount: amount, isIntroductoryAmount: intro,
            currency: amount == nil ? nil : "EUR", statedCycle: cycle, nextChargeDate: next.map(day),
            accessEnds: ends.map(day), excerpt: excerpt, subject: subject, sender: "billing@\(merchant.domain ?? "example.com")",
            sourceURL: URL(string: "https://example.com/demo-mail/\(id)")
        )
    }

    /// Monthly charges, newest first, the oldest few matched rather than opened.
    private static func monthly(_ merchant: MerchantIdentity, from newest: Int, count: Int, amount: (Int) -> Decimal,
                                subject: String, channel: MailEvidence.Channel = .direct, product: String? = nil) -> [MailEvidence] {
        (0..<count).map { index in
            mail(merchant, newest - 30 * index, .charge, subject, amount: amount(index), cycle: .monthly, channel: channel,
                 inferred: index >= 4, product: product, excerpt: index == 0 ? "Thanks for your payment. Your plan renews every month." : "")
        }
    }

    static func candidates() -> [SubscriptionCandidate] {
        let tidewave = merchant("Tidewave Music", "tidewave.example")
        let northbox = merchant("Northbox Cloud", "northbox.example")
        let glowpath = merchant("Glowpath Fitness", "glowpath.example")
        let orbitly = merchant("Orbitly VPN", "orbitly.example")
        let papercrane = merchant("Papercrane News", "papercrane.example")
        let fieldnote = merchant("Fieldnote Studio", "fieldnote.example")
        let lumen = MerchantIdentity(name: "PayPal", key: "via:paypal|lumen sketch", domain: nil)
        let harbor = merchant("Harbor Mutual", "harbormutual.example")
        let brightline = merchant("Brightline Mobile", "brightline.example")
        let quillmate = merchant("Quillmate", "quillmate.example")
        let voltwise = merchant("Voltwise Energy", "voltwise.example")

        let tidewaveMails = monthly(tidewave, from: -19, count: 18, amount: { $0 < 9 ? 11.99 : 10.99 }, subject: "Your Tidewave Premium receipt")
            + [mail(tidewave, -290, .priceChange, "An update to your Premium price", amount: 11.99, cycle: .monthly, next: -260),
               mail(tidewave, -530, .started, "Welcome to Tidewave Premium")]

        var all = [
            SubscriptionCandidate(
                id: "tidewave", merchant: tidewave, product: "Premium", status: .active, confidence: .confirmed,
                price: money(11.99), currency: "EUR", cycle: .monthly, lastCharge: day(-19), nextCharge: day(11),
                priceTimeline: [PriceChange(effectiveFrom: billingDay(-529), price: money(10.99), currency: "EUR"),
                                PriceChange(effectiveFrom: billingDay(-259), price: money(11.99), currency: "EUR")],
                basis: "18 monthly payments, the last 19 days ago. The price went from 10,99 € to 11,99 €; Obolo uses the new one.",
                evidence: tidewaveMails.sorted { $0.date > $1.date }
            ),
            SubscriptionCandidate(
                id: "northbox", merchant: northbox, product: "Plus", status: .active, confidence: .confirmed,
                price: money(119.88), currency: "EUR", cycle: .yearly, lastCharge: day(-270), nextCharge: day(95),
                basis: "2 yearly payments, the last 270 days ago.",
                evidence: [mail(northbox, -270, .charge, "Your Northbox Plus plan has renewed", amount: 119.88, cycle: .yearly, next: 95),
                           mail(northbox, -635, .charge, "Your Northbox Plus plan has renewed", amount: 119.88, cycle: .yearly)]
            ),
            SubscriptionCandidate(
                id: "glowpath", merchant: glowpath, status: .paymentProblem, confidence: .confirmed,
                price: money(24.99), currency: "EUR", cycle: .monthly, lastCharge: day(-34),
                basis: "7 monthly payments, the last 34 days ago; a payment failed 4 days ago.",
                evidence: ([mail(glowpath, -4, .paymentFailed, "We couldn’t process your payment", amount: 24.99)]
                    + monthly(glowpath, from: -34, count: 7, amount: { _ in 24.99 }, subject: "Glowpath membership receipt"))
            ),
            SubscriptionCandidate(
                id: "orbitly", merchant: orbitly, status: .active, confidence: .confirmed,
                price: money(69), currency: "EUR", cycle: .yearly, lastCharge: day(-120), nextCharge: day(245),
                basis: "2 yearly payments, the last 120 days ago.",
                evidence: [mail(orbitly, -120, .charge, "Orbitly VPN · annual renewal", amount: 69, cycle: .yearly, next: 245),
                           mail(orbitly, -485, .charge, "Orbitly VPN · annual renewal", amount: 69, cycle: .yearly)]
            ),
            SubscriptionCandidate(
                id: "papercrane", merchant: papercrane, product: "Digital", status: .trial, confidence: .likely,
                price: money(19.90), currency: "EUR", cycle: .monthly, nextCharge: day(15),
                basis: "A trial started 15 days ago; the first charge is due in 15 days.",
                evidence: [mail(papercrane, -15, .started, "Your free month has started", amount: 19.90, cycle: .monthly, next: 15,
                                excerpt: "After your free month, Digital costs 19,90 € a month.")]
            ),
            SubscriptionCandidate(
                id: "fieldnote", merchant: fieldnote, status: .cancelledWithAccess, confidence: .likely,
                price: money(59), currency: "EUR", cycle: .yearly, lastCharge: day(-145), accessEnds: day(220),
                basis: "Cancelled 20 days ago after a yearly payment; access continues until the end of the paid year.",
                evidence: [mail(fieldnote, -20, .cancelled, "Your subscription has been cancelled", ends: 220),
                           mail(fieldnote, -145, .charge, "Fieldnote Studio receipt", amount: 59, cycle: .yearly)]
            ),
            SubscriptionCandidate(
                id: "lumen", merchant: lumen, product: "Lumen Sketch Pro", status: .active, confidence: .likely,
                price: money(4.99), currency: "EUR", cycle: .monthly, lastCharge: day(-8), nextCharge: day(22),
                basis: "3 monthly PayPal payments for Lumen Sketch Pro, the last 8 days ago. The merchant isn’t named.",
                evidence: monthly(lumen, from: -8, count: 3, amount: { _ in 4.99 }, subject: "Receipt for your payment",
                                  channel: .payPal, product: "Lumen Sketch Pro")
            ),
            SubscriptionCandidate(
                id: "harbor", merchant: harbor, product: "Home policy", status: .active, confidence: .review,
                price: money(349.89), currency: "EUR", cycle: .yearly, nextCharge: day(230),
                basis: "One yearly notice, 40 days ago. Check the price and the renewal date before adding.",
                evidence: [mail(harbor, -40, .upcomingCharge, "Your policy renewal notice", amount: 349.89, cycle: .yearly,
                                excerpt: "Your premium for the coming year is 349,89 €, including taxes."),
                           mail(harbor, -90, .other, "Your documents are ready"),
                           mail(harbor, -200, .other, "Update your contact details"),
                           mail(harbor, -400, .other, "Welcome to Harbor Mutual")]
            ),
            SubscriptionCandidate(
                id: "brightline", merchant: brightline, status: .active, confidence: .review, cycle: .monthly,
                lastCharge: day(-330),
                basis: "Only one email, 330 days ago, with no amount. Later payments may not be mailed: check it’s still active.",
                evidence: [mail(brightline, -330, .charge, "Your monthly offer is active", cycle: .monthly)]
            ),
            SubscriptionCandidate(
                id: "quillmate", merchant: quillmate, status: .active, confidence: .review,
                price: money(6.50), currency: "EUR", lastCharge: day(-60),
                basis: "2 payments of 6,50 €, 60 and 200 days ago, at no regular interval. Choose how often you pay.",
                evidence: [mail(quillmate, -60, .charge, "Quillmate receipt", amount: 6.50),
                           mail(quillmate, -200, .charge, "Quillmate receipt", amount: 6.50)]
            ),
            SubscriptionCandidate(
                id: "voltwise", merchant: voltwise, status: .active, confidence: .review,
                price: money(42.10), currency: "EUR", cycle: .monthly, priceVaries: true, lastCharge: day(-12), nextCharge: day(18),
                basis: "9 monthly bills between 31,80 € and 58,40 €, the last 12 days ago. The amount changes every month.",
                evidence: monthly(voltwise, from: -12, count: 9, amount: { [42.10, 58.40, 51.20, 39.90, 31.80, 33.50, 36.00, 47.75, 55.10][$0] },
                                  subject: "Your energy bill is ready")
            )
        ]
        // Paying since: Tidewave is still billed on the day it started; Glowpath's billing
        // day moved after its first payment.
        for index in all.indices {
            switch all[index].id {
            case "tidewave":
                all[index].firstCharge = day(-529)
                all[index].trackingAnchor = day(-529)
            case "glowpath":
                all[index].firstCharge = day(-230)
                all[index].trackingAnchor = day(-214)
            default: break
            }
        }
        return all
    }

    static func dismissed() -> [DismissedMerchant] {
        let bakery = merchant("Corner Bakery Co", "cornerbakery.example")
        let rides = merchant("Metro Rides", "metrorides.example")
        let pixel = merchant("Pixelpost", "pixelpost.example")
        let gym = merchant("Old Gym Club", "oldgym.example")
        let deals = merchant("Sunny Deals", "sunnydeals.example")
        return [
            DismissedMerchant(merchant: rides, reason: .usage, basis: "14 payments of different amounts at no regular interval: rides paid as you go.",
                              evidence: [mail(rides, -3, .charge, "Your Tuesday ride", amount: 7.40),
                                         mail(rides, -11, .charge, "Your Friday ride", amount: 12.90)]),
            DismissedMerchant(merchant: bakery, reason: .oneOff, basis: "One payment of 24,00 €, 70 days ago, with no recurring terms.",
                              evidence: [mail(bakery, -70, .charge, "Your order receipt", amount: 24)]),
            DismissedMerchant(merchant: pixel, reason: .refunded, basis: "A payment 50 days ago was refunded 48 days ago.",
                              evidence: [mail(pixel, -48, .refund, "Your refund is on its way", amount: 9.99),
                                         mail(pixel, -50, .charge, "Pixelpost Pro receipt", amount: 9.99, cycle: .monthly)]),
            DismissedMerchant(merchant: gym, reason: .ended, basis: "Monthly payments stopped 9 months ago; nothing since the payment expected then.",
                              evidence: [mail(gym, -270, .charge, "Membership receipt", amount: 29, cycle: .monthly)]),
            DismissedMerchant(merchant: deals, reason: .noBillingEvidence, basis: "Newsletters only: no payment or recurring terms.",
                              evidence: [mail(deals, -2, .other, "This week’s best deals")])
        ]
    }
}
