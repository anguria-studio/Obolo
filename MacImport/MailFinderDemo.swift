import Foundation
import OboloCore
import OboloImport

/// Synthetic states for looking at Import without mail. Launch with
/// `-finderDemo connect|scanning|results|stopped|empty`: the main window opens on Import in
/// that state. `-finderDemo background` and `backgroundDone` stay on Home, with the bottom
/// bar's chip reading (a simulated scan) or done (results not seen yet). `readingFile` is
/// Import reading one dropped bank statement, the clock running and the bar sweeping, until
/// Stop.
///
/// The email setup: `connect` is Start with no account saved, `connectSaved` with one,
/// `connectTwo` with two, `connectOutlook` with an Outlook address typed; `account` is the
/// Email account screen for Gmail, `accountOther` for a provider Obolo doesn't know with a
/// guessed server, `accountError` for Gmail after a refused password.
///
/// Every brand, account and person here is invented; in a demo nothing reads mail, signs in,
/// asks DNS, touches the Keychain, writes a report, stores results or a row, or posts a
/// notification. Its accounts live in memory, with no password worth anything.
@MainActor
enum MailFinderDemo {
    enum Kind: String, CaseIterable {
        case connect, scanning, results, stopped, empty, background, backgroundDone, readingFile
        case connectSaved, connectTwo, connectOutlook, account, accountOther, accountError

        /// False for the two states shown from Home's bottom bar.
        var opensImport: Bool { self != .background && self != .backgroundDone }
    }

    /// The state asked for on the command line, if any.
    nonisolated static var requested: Kind? {
        UserDefaults.standard.string(forKey: "finderDemo").flatMap { value in
            Kind.allCases.first { $0.rawValue.lowercased() == value.lowercased() }
        }
    }

    /// Library rows the demo matches against, in place of the real library: the suggestions
    /// that match them make the "Already added" card, more than it shows at first.
    static let library: [Subscription] = [
        Subscription(name: "Orbitly VPN", categoryID: UUID(), price: money(69), currency: "EUR", cycle: .yearly, website: "orbitly.example"),
        Subscription(name: "Streamly", categoryID: UUID(), price: money(13.99), currency: "EUR", cycle: .monthly, website: "streamly.example"),
        Subscription(name: "Cloudnest", categoryID: UUID(), price: money(2.99), currency: "EUR", cycle: .monthly, website: "cloudnest.example"),
        Subscription(name: "Pulse Gym", categoryID: UUID(), price: money(14.99), currency: "EUR", cycle: .monthly, website: "pulsegym.example"),
        Subscription(name: "Inkwell Notes", categoryID: UUID(), price: money(39.99), currency: "EUR", cycle: .yearly, website: "inkwell.example")
    ]

    /// The invented accounts a demo scan reads.
    private static let accounts = ["you@gmail.com", "pat@example.com", "sam@example.org"]

    private static var simulation: Task<Void, Never>?

    /// Shows `kind` in Import, and makes its Allow access and New scan run the simulated scan.
    /// The results state starts with one row already added, so every row state shows.
    static func start(_ kind: Kind, in mailImport: MailImport, model: AppModel) {
        let finder = mailImport.finder
        finder.onDemoScan = { [weak finder] in
            guard let finder else { return }
            simulate(in: finder)
        }
        let setup = mailImport.setup
        let now = Date()
        // Scan and New scan read the one invented account, except where Start has none.
        let saved: [(SavedEmailAccount, String)] = switch kind {
        case .connect, .connectOutlook, .account, .accountOther: []
        case .connectTwo: [(demoGmail(now), demoPassword), (demoOther(now), demoPassword)]
        default: [(demoGmail(now), demoPassword)]
        }
        setup.replace(store: InMemoryEmailAccountStore(saved), resolver: OfflineDNSResolver())
        switch kind {
        case .connect, .connectSaved, .connectTwo:
            finder.showDemo(MailFinder.DemoSnapshot(phase: .connect))
        case .connectOutlook:
            finder.showDemo(MailFinder.DemoSnapshot(phase: .connect))
            setup.address = "you@outlook.com"
        case .account:
            finder.showDemo(MailFinder.DemoSnapshot(phase: .connect))
            setup.open(EmailAccountForm(address: "you@gmail.com", provider: .gmail))
        case .accountOther:
            finder.showDemo(MailFinder.DemoSnapshot(phase: .connect))
            setup.open(EmailAccountForm(address: "pat@example.com", provider: nil,
                                        lookup: .server(host: "imap.example.com", port: 993)))
        case .accountError:
            finder.showDemo(MailFinder.DemoSnapshot(phase: .connect))
            var form = EmailAccountForm(saved: demoGmail(now))
            form.password = "abcd efgh ijkl mnop"
            setup.open(form, error: EmailSetupPresentation.errorLine(EmailError.signInRefused(serverText: nil),
                                                                    provider: .gmail, port: 993))
        case .scanning, .background:
            simulate(in: finder)
        case .readingFile:
            // An invented statement, read on its own: two suggestions in already, the clock
            // a few seconds in. Nothing is opened; it reads until Stop.
            finder.showDemo(MailFinder.DemoSnapshot(
                phase: .scanning, elapsed: 3, candidates: Array(candidates().prefix(2)),
                fileReading: MailFinderPresentation.FilesReading(done: 0, total: 1),
                fileReadingNames: ["statement-2026.csv"]
            ))
        case .backgroundDone:
            finder.showDemo(finished(candidates: candidates(), elapsed: 742))
            mailImport.showDemoUnseen()
        case .results:
            let all = candidates()
            var snapshot = finished(candidates: all, elapsed: 742)
            // Three invented files: one read into Harbor Mutual's row, two that gave nothing.
            snapshot.fileRecords = [
                ImportedFile(id: 0, key: "file:demo-harbor", name: harborFile.name, outcome: .found),
                ImportedFile(id: 1, key: "file:demo-kettle", name: "kettle-order.pdf", outcome: .nothingToAdd),
                ImportedFile(id: 2, key: "file:demo-scan", name: "scan-0412.pdf", outcome: .noText)
            ]
            finder.showDemo(snapshot)
            for candidate in all where candidate.id == "northbox" { mailImport.markDemoAdded(candidate) }
        case .stopped:
            var snapshot = finished(candidates: Array(candidates().prefix(6)), elapsed: 388)
            snapshot.phase = .stopped
            snapshot.checked = 64
            snapshot.inferred = 9
            snapshot.remainingSeries = 7
            snapshot.accounts = Array(accounts.prefix(2))
            snapshot.skippedAccounts = [accounts[2]]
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
            phase: .finished, accounts: accounts, step: .reading, total: 412, checked: 141, inferred: 23,
            skipReasons: ["The message is no longer available": 2, "A PDF couldn’t be read": 1],
            elapsed: elapsed, candidates: candidates, dismissed: dismissed()
        )
    }

    /// A scan that lists, then reads, adding suggestions as it goes. Stop ends it where it is.
    private static func simulate(in finder: MailFinder) {
        simulation?.cancel()
        let all = candidates()
        let planned = 141
        let started = Date()
        simulation = Task { @MainActor in
            var total = 0
            var checked = 0
            // One account, so the source row shows its address.
            var snapshot = MailFinder.DemoSnapshot(phase: .scanning, accounts: [accounts[0]], detail: "Listing…", clockRuns: true)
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
                show()
            }
            snapshot.step = .reading
            snapshot.readsPlanned = planned
            while checked < planned {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, finder.phase == .scanning else { return }
                checked = min(planned, checked + 5)
                snapshot.checked = checked
                snapshot.inferred = checked / 6
                // Suggestions arrive as their evidence is read, and the list re-sorts.
                let shown = all.count * checked / planned
                let ids = Set(all.prefix(shown).map(\.id))
                snapshot.candidates = all.filter { ids.contains($0.id) }
                if checked > planned / 2 { snapshot.dismissed = Array(dismissed().prefix(checked * 5 / planned)) }
                show()
            }
            var done = finished(candidates: all, elapsed: Date().timeIntervalSince(started))
            done.skipReasons = ["The message is no longer available": 2, "A PDF couldn’t be read": 1]
            done.accounts = [accounts[0]]
            finder.showDemo(done)
        }
    }

    // MARK: Data

    /// The demo's invented accounts. The password is a placeholder that opens nothing.
    private static let demoPassword = "demo-not-a-password"

    private static func demoGmail(_ now: Date) -> SavedEmailAccount {
        SavedEmailAccount(address: "you@gmail.com", providerID: .gmail, host: EmailProvider.gmail.host, port: 993,
                          userName: "you@gmail.com", added: now.addingTimeInterval(-86_400 * 30),
                          lastRead: now.addingTimeInterval(-86_400))
    }

    private static func demoOther(_ now: Date) -> SavedEmailAccount {
        SavedEmailAccount(address: "pat@example.com", providerID: nil, host: "imap.example.com", port: 993,
                          userName: "pat@example.com", added: now.addingTimeInterval(-86_400 * 10), lastRead: nil)
    }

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
        // An RFC Message-ID, so VIEW ↗ shows; a message matched rather than opened gets a
        // local id, as Mail gives one with no Message-ID, and no link.
        let key = String(merchant.key.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let local = "\(key)-\(-offset)-\(kind.rawValue)"
        let id = inferred ? "local-demo-\(local)" : "\(local)@mail.example"
        let amount = amount.map { money(NSDecimalNumber(decimal: $0).doubleValue) }
        return MailEvidence(
            messageID: id, date: day(offset), channel: channel, merchant: merchant, product: product, kind: kind,
            certainty: inferred ? .inferred : .stated, amount: amount, isIntroductoryAmount: intro,
            currency: amount == nil ? nil : "EUR", statedCycle: cycle, nextChargeDate: next.map(day),
            accessEnds: ends.map(day), excerpt: excerpt, subject: subject, sender: "billing@\(merchant.domain ?? "example.com")",
            sourceURL: MailFinderPresentation.mailLink(messageID: id)
        )
    }

    /// The invented PDF behind Harbor Mutual's renewal, as a chosen file gives it: OPEN ↗
    /// points at a file that does not exist, so it opens nothing.
    static let harborFile = FileSource(name: "harbor-renewal-2026.pdf", page: 2)

    private static func harborPDF(_ harbor: MerchantIdentity) -> MailEvidence {
        MailEvidence(messageID: "file:demo-harbor", date: day(-38), channel: .direct, merchant: harbor, product: "Home policy",
                     kind: .upcomingCharge, amount: money(349.89), currency: "EUR", statedCycle: .yearly,
                     excerpt: "Annual premium 349,89 €, due with the renewal.",
                     sourceURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(harborFile.name),
                     file: harborFile)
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
                evidence: [harborPDF(harbor),
                           mail(harbor, -40, .upcomingCharge, "Your policy renewal notice", amount: 349.89, cycle: .yearly,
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
        all += alreadyInLibrary()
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

    /// Suggestions matching the demo library's rows (besides Orbitly VPN): the "Already added" card.
    private static func alreadyInLibrary() -> [SubscriptionCandidate] {
        let streamly = merchant("Streamly", "streamly.example")
        let cloudnest = merchant("Cloudnest", "cloudnest.example")
        let pulse = merchant("Pulse Gym", "pulsegym.example")
        let inkwell = merchant("Inkwell Notes", "inkwell.example")
        return [
            SubscriptionCandidate(
                id: "streamly", merchant: streamly, status: .active, confidence: .confirmed,
                price: money(13.99), currency: "EUR", cycle: .monthly, lastCharge: day(-25), nextCharge: day(5),
                basis: "24 monthly payments, the last 25 days ago.",
                evidence: monthly(streamly, from: -25, count: 24, amount: { _ in 13.99 }, subject: "Your Streamly payment")
            ),
            SubscriptionCandidate(
                id: "cloudnest", merchant: cloudnest, status: .active, confidence: .confirmed,
                price: money(2.99), currency: "EUR", cycle: .monthly, lastCharge: day(-19), nextCharge: day(11),
                basis: "20 monthly receipts, the last 19 days ago.",
                evidence: monthly(cloudnest, from: -19, count: 20, amount: { _ in 2.99 }, subject: "Your Cloudnest receipt")
            ),
            SubscriptionCandidate(
                id: "pulse", merchant: pulse, status: .active, confidence: .confirmed,
                price: money(14.99), currency: "EUR", cycle: .monthly, lastCharge: day(-29), nextCharge: day(1),
                basis: "11 monthly payments, the last 29 days ago.",
                evidence: monthly(pulse, from: -29, count: 11, amount: { _ in 14.99 }, subject: "Your Pulse Gym membership payment")
            ),
            SubscriptionCandidate(
                id: "inkwell", merchant: inkwell, status: .active, confidence: .confirmed,
                price: money(44.99), currency: "EUR", cycle: .yearly, lastCharge: day(-60), nextCharge: day(305),
                basis: "2 yearly payments, the last 60 days ago.",
                evidence: [mail(inkwell, -60, .charge, "Inkwell Notes · annual renewal", amount: 44.99, cycle: .yearly),
                           mail(inkwell, -425, .charge, "Inkwell Notes · annual renewal", amount: 39.99, cycle: .yearly)]
            )
        ]
    }

    static func dismissed() -> [DismissedMerchant] {
        let bakery = merchant("Corner Bakery Co", "cornerbakery.example")
        let rides = merchant("Metro Rides", "metrorides.example")
        let pixel = merchant("Pixelpost", "pixelpost.example")
        let gym = merchant("Old Gym Club", "oldgym.example")
        let deals = merchant("Sunny Deals", "sunnydeals.example")
        let meters = merchant("Parkly Meters", "parkly.example")
        let scoot = merchant("Scootaway", "scootaway.example")
        let books = merchant("Paperleaf Books", "paperleaf.example")
        let kettle = merchant("Kettle & Co", "kettleco.example")
        return [
            DismissedMerchant(merchant: rides, reason: .usage, basis: "14 payments of different amounts at no regular interval: rides paid as you go.",
                              evidence: [mail(rides, -3, .charge, "Your Tuesday ride", amount: 7.40),
                                         mail(rides, -11, .charge, "Your Friday ride", amount: 12.90)]),
            DismissedMerchant(merchant: meters, reason: .usage, basis: "6 parking payments from 1,20 € to 4,80 €, each paid on its own.",
                              evidence: [mail(meters, -6, .charge, "Your parking session receipt", amount: 2.40),
                                         mail(meters, -27, .charge, "Your parking session receipt", amount: 4.80)]),
            DismissedMerchant(merchant: scoot, reason: .usage, basis: "4 rides at irregular intervals.",
                              evidence: [mail(scoot, -40, .charge, "Your ride receipt", amount: 3.45)]),
            DismissedMerchant(merchant: bakery, reason: .oneOff, basis: "One payment of 24,00 €, 70 days ago, with no recurring terms.",
                              evidence: [mail(bakery, -70, .charge, "Your order receipt", amount: 24)]),
            DismissedMerchant(merchant: books, reason: .oneOff, basis: "One order, then its delivery notice.",
                              evidence: [mail(books, -9, .charge, "Your order confirmation", amount: 32.50),
                                         mail(books, -7, .other, "Your parcel is on its way")]),
            DismissedMerchant(merchant: kettle, reason: .oneOff, basis: "A single payment of 59,00 € with no renewal terms.",
                              evidence: [mail(kettle, -120, .charge, "Thanks for your order", amount: 59)]),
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
