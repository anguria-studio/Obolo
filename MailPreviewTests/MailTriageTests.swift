import Foundation
import Testing
@testable import OboloImport

struct MailTriageTests {
    typealias Header = MailMessageHeader
    private static let now = Date(timeIntervalSince1970: 1_796_126_400)

    private static func header(_ id: String, _ sender: String, _ subject: String, daysAgo: Double) -> Header {
        Header(id: id, sender: sender, subject: subject, date: now.addingTimeInterval(-daysAgo * 86_400), snippet: "")
    }

    private static func evidence(_ header: Header, _ merchant: String, _ kind: MailEvidence.Kind = .charge,
                                 product: String? = nil, channel: MailEvidence.Channel = .direct) -> MailEvidence {
        MailEvidence(messageID: header.id, date: header.date, channel: channel,
                     merchant: MerchantResolver.identity(named: merchant, sender: header.sender), product: product, kind: kind,
                     amount: Decimal(string: "9.99"), currency: "EUR", statedCycle: .monthly, subject: header.subject, sender: header.sender)
    }

    private static func series(_ prefix: String, _ count: Int, sender: String, every days: Double = 30,
                               subject: (Int) -> String) -> [Header] {
        (0..<count).map { header("\(prefix)\($0)", sender, subject($0), daysAgo: Double($0) * days + 1) }
    }

    private static func keys(_ clusters: [MailTriage.Cluster]) -> [String: Set<String>] {
        Dictionary(uniqueKeysWithValues: clusters.map { ($0.key, Set($0.headers.map(\.id))) })
    }

    // MARK: Clustering

    @Test func seriesThatDifferOnlyInVariablePartsShareACluster() {
        let paypal = "PayPal <service@paypal.it>"
        let groups: [[Header]] = [
            [Self.header("t1", "Telco <fatture@telco.example.com>", "Fattura Telco linea fissa - Novembre 2026 - scadenza 09/12/2026", daysAgo: 1),
             Self.header("t2", "Telco <fatture@telco.example.com>", "Fattura Telco linea fissa - Ottobre 2026 - scadenza 09/11/2026", daysAgo: 31),
             Self.header("t3", "Telco <fatture@telco.example.com>", "R: Fattura Telco linea fissa - Agosto 2026 - scadenza 09/09/2026", daysAgo: 91)],
            [Self.header("a1", "Acme, Inc. <invoice+statements+acct_1Ab2@stripe.com>", "Your receipt from Acme, Inc. #2541-4252-8219", daysAgo: 2),
             Self.header("a2", "Acme, Inc. <invoice+statements+acct_1Ab2@stripe.com>", "Your receipt from Acme, Inc. #1934-0081-2231", daysAgo: 32)],
            Self.series("ride", 60, sender: paypal, every: 3) { _ in "Il tuo pagamento a Ride BV è stato elaborato" },
            Self.series("amount", 20, sender: paypal, every: 3) { "Ride BV: \(57 - $0),\(10 + $0) € EUR" },
            [Self.header("g1", "Fieldnotes <billing@fieldnotes.example.com>", "Anna, your Fieldnotes receipt is ready", daysAgo: 3),
             Self.header("g2", "Fieldnotes <billing@fieldnotes.example.com>", "Bruno, your Fieldnotes receipt is ready", daysAgo: 33)],
            [Self.header("m1", "Cloud <invoices@cloud.example.com>", "Your Example Cloud invoice is available - March 2026", daysAgo: 4),
             Self.header("m2", "Cloud <invoices@cloud.example.com>", "Your Example Cloud invoice is available - Dezember 2025", daysAgo: 94),
             Self.header("m3", "Cloud <invoices@cloud.example.com>", "Your Example Cloud invoice is available - Jan 2026", daysAgo: 64)],
        ]
        let clusters = MailTriage.clusters(groups.flatMap { $0 })
        #expect(clusters.count == groups.count)
        for group in groups {
            #expect(clusters.contains { Set($0.headers.map(\.id)) == Set(group.map(\.id)) }, "\(group[0].subject)")
        }
        let ride = clusters.first { $0.headers.count == 60 }
        #expect(ride?.headers.map(\.date) == ride?.headers.map(\.date).sorted(by: >))
    }

    @Test func merchantsOfAnIntermediaryAndNoticesStayApart() {
        let paypal = "PayPal <service@paypal.it>"
        let fieldnotes = "Fieldnotes <billing@fieldnotes.example.com>"
        let headers = [
            Self.header("p1", paypal, "Ricevuta del tuo pagamento a favore di Very Mobile", daysAgo: 1),
            Self.header("p2", paypal, "Ricevuta del tuo pagamento a favore di Netflix", daysAgo: 2),
            Self.header("p3", paypal, "Hai annullato il pagamento automatico a favore di Netflix", daysAgo: 3),
            Self.header("f1", fieldnotes, "Your Fieldnotes subscription has been renewed", daysAgo: 4),
            Self.header("f2", fieldnotes, "Your Fieldnotes subscription has been cancelled", daysAgo: 5),
            Self.header("f3", fieldnotes, "Your Fieldnotes Plan Renewal Is Coming", daysAgo: 6),
            Self.header("f4", fieldnotes, "Your Fieldnotes Plan Price Is Changing", daysAgo: 7),
            Self.header("f5", fieldnotes, "Your Fieldnotes Plan Refund Is Ready", daysAgo: 8),
            Self.header("f6", fieldnotes, "Your Fieldnotes Plan Has Been Paused", daysAgo: 9),
            Self.header("f7", fieldnotes, "Your Fieldnotes Plan Has Been Renewed", daysAgo: 10),
            Self.header("o1", "Other <billing@other.example.com>", "Your Fieldnotes subscription has been renewed", daysAgo: 11),
            Self.header("s1", "Stripe <receipts@stripe.com>", "Your receipt from Acme, Inc. #1234-5678", daysAgo: 12),
            Self.header("s2", "Stripe <receipts@stripe.com>", "Your receipt from Globex, Inc. #2234-5678", daysAgo: 13),
        ]
        let clusters = MailTriage.clusters(headers)
        #expect(clusters.count == headers.count)
        #expect(clusters.allSatisfy { $0.headers.count == 1 })
    }

    @Test func clusteringIsDeterministicOrderIndependentAndFast() {
        let mailbox = Self.syntheticMailbox().headers
        var large = mailbox
        for copy in 1...5 {
            large += mailbox.map { Header(id: "\($0.id)-\(copy)", sender: $0.sender, subject: $0.subject,
                                          date: $0.date.addingTimeInterval(Double(copy)), snippet: "") }
        }
        let clock = ContinuousClock()
        var clusters = [MailTriage.Cluster]()
        let elapsed = clock.measure { clusters = MailTriage.clusters(large) }
        print("Clustered \(large.count) headers into \(clusters.count) clusters in \(elapsed)")
        #expect(elapsed < .seconds(1))
        #expect(clusters.reduce(0) { $0 + $1.headers.count } == large.count)
        let reference = Self.keys(clusters)
        #expect(Self.keys(MailTriage.clusters(large.reversed())) == reference)
        #expect(Self.keys(MailTriage.clusters(large.shuffled())) == reference)
        #expect(MailTriage.clusters(large.shuffled()).map(\.key) == clusters.map(\.key))
        #expect(MailTriage.clusters(mailbox + mailbox).count == MailTriage.clusters(mailbox).count)
    }

    // MARK: Sampling

    @Test func samplingReadsSmallClustersWhollyAndLargeOnesSparsely() {
        for (size, expected) in [(1, 1), (3, 3), (4, 3), (6, 3), (7, 3), (12, 3), (13, 4), (24, 4), (25, 5), (70, 5), (400, 5)] {
            let headers = Self.series("x", size, sender: "a@example.com", every: 7) { _ in "Receipt" }
            let cluster = MailTriage.Cluster(key: "x", headers: headers)
            let sample = MailTriage.sample(cluster)
            #expect(sample.count == expected, "size \(size)")
            #expect(sample.map(\.date) == sample.map(\.date).sorted(by: >))
            #expect(sample.first?.id == headers.first?.id && sample.last?.id == headers.last?.id)
            #expect(Set(headers.prefix(min(size, MailTriage.newestSampled)).map(\.id)).isSubset(of: sample.map(\.id)))
        }
    }

    // MARK: Resolution

    private static func cluster(_ count: Int, sender: String = "Fieldnotes <billing@fieldnotes.example.com>") -> MailTriage.Cluster {
        MailTriage.Cluster(key: "k", headers: series("h", count, sender: sender) { _ in "Your Fieldnotes receipt" })
    }

    @Test func homogeneousSampleInfersChargesForTheUnreadRest() throws {
        let cluster = Self.cluster(12)
        let sample = MailTriage.sample(cluster)
        var read = Dictionary(uniqueKeysWithValues: sample.map { ($0.id, [Self.evidence($0, "Fieldnotes", product: "Pro")]) })
        guard case .settled(let inferred) = MailTriage.resolve(cluster, read: read) else { Issue.record("Expected settled"); return }
        let unread = cluster.headers.filter { read[$0.id] == nil }
        #expect(inferred.map(\.messageID) == unread.map(\.id))
        for (item, header) in zip(inferred, unread) {
            #expect(item.certainty == .inferred && item.kind == .charge && item.channel == .direct)
            #expect(item.merchant.name == "Fieldnotes" && item.product == "Pro" && item.date == header.date)
            #expect(item.amount == nil && item.currency == nil && item.statedCycle == nil)
            #expect(item.subject == header.subject && item.sender == header.sender)
        }

        // A product that differs across the sample is left out; a receipt with a marketing note still counts.
        read[sample[1].id] = [Self.evidence(sample[1], "Fieldnotes", product: "Team"), Self.evidence(sample[1], "Fieldnotes", .other)]
        guard case .settled(let mixedProducts) = MailTriage.resolve(cluster, read: read) else { Issue.record("Expected settled"); return }
        #expect(mixedProducts.count == unread.count && mixedProducts.allSatisfy { $0.product == nil && $0.kind == .charge })

        // An issued-invoice series infers upcoming charges.
        let invoices = Dictionary(uniqueKeysWithValues: sample.map { ($0.id, [Self.evidence($0, "Telco", .upcomingCharge)]) })
        guard case .settled(let upcoming) = MailTriage.resolve(cluster, read: invoices) else { Issue.record("Expected settled"); return }
        #expect(upcoming.count == unread.count && upcoming.allSatisfy { $0.kind == .upcomingCharge })
    }

    @Test func emptySampleSkipsTheRestUnread() {
        let cluster = Self.cluster(40)
        let empty = Dictionary(uniqueKeysWithValues: MailTriage.sample(cluster).map { ($0.id, [MailEvidence]()) })
        guard case .settled(let none) = MailTriage.resolve(cluster, read: empty) else { Issue.record("Expected settled"); return }
        #expect(none.isEmpty)
        let marketing = Dictionary(uniqueKeysWithValues: MailTriage.sample(cluster).map { ($0.id, [Self.evidence($0, "Fieldnotes", .other)]) })
        guard case .settled(let other) = MailTriage.resolve(cluster, read: marketing) else { Issue.record("Expected settled"); return }
        #expect(other.isEmpty)
        let small = Self.cluster(4)
        let all = Dictionary(uniqueKeysWithValues: small.headers.map { ($0.id, [Self.evidence($0, "Fieldnotes")]) })
        guard case .settled(let nothingLeft) = MailTriage.resolve(small, read: all) else { Issue.record("Expected settled"); return }
        #expect(nothingLeft.isEmpty)
    }

    @Test func disagreementReadsMoreThenAlwaysSettles() throws {
        let cluster = Self.cluster(70, sender: "Google Play <googleplay-noreply@google.com>")
        let sample = MailTriage.sample(cluster)
        var read = [String: [MailEvidence]]()
        for (index, header) in sample.enumerated() {
            read[header.id] = [Self.evidence(header, index.isMultiple(of: 2) ? "Photo Editor" : "Language Coach", channel: .googlePlay)]
        }
        guard case .readMore(let more) = MailTriage.resolve(cluster, read: read) else { Issue.record("Expected readMore"); return }
        let unread = cluster.headers.filter { read[$0.id] == nil }
        #expect(more.map(\.id) == unread.prefix(MailTriage.readMoreCap).map(\.id))
        for (index, header) in more.enumerated() {
            read[header.id] = [Self.evidence(header, index.isMultiple(of: 2) ? "Photo Editor" : "Language Coach", channel: .googlePlay)]
        }
        guard case .settled(let rest) = MailTriage.resolve(cluster, read: read) else { Issue.record("Expected settled"); return }
        #expect(rest.isEmpty)

        // Evidence mixed with nothing: read more; afterwards a two-thirds majority is inferred.
        var partial = [String: [MailEvidence]]()
        for (index, header) in sample.enumerated() { partial[header.id] = index == 2 ? [] : [Self.evidence(header, "Fieldnotes")] }
        guard case .readMore(let second) = MailTriage.resolve(cluster, read: partial) else { Issue.record("Expected readMore"); return }
        for header in second { partial[header.id] = [Self.evidence(header, "Fieldnotes")] }
        guard case .settled(let inferred) = MailTriage.resolve(cluster, read: partial) else { Issue.record("Expected settled"); return }
        #expect(inferred.count == cluster.headers.count - sample.count - second.count)
        #expect(inferred.allSatisfy { $0.certainty == .inferred && $0.kind == .charge })
    }

    @Test(arguments: [MailEvidence.Kind.cancelled, .refund, .paymentFailed, .started, .authorization, .priceChange, .ended])
    func statedOnlyKindsAreNeverInferredNorReadFurther(kind: MailEvidence.Kind) {
        // Forty-six per-ride notices of one kind: the unanimous sample settles with nothing inferred.
        let cluster = Self.cluster(46)
        let sample = MailTriage.sample(cluster)
        let read = Dictionary(uniqueKeysWithValues: sample.map { ($0.id, [Self.evidence($0, "Ride BV", kind)]) })
        guard case .settled(let settled) = MailTriage.resolve(cluster, read: read) else { Issue.record("Expected settled"); return }
        #expect(settled.isEmpty)
        #expect(sample.count == 5)
        // A receipt series whose sample includes one such notice disagrees: read more, never infer.
        var mixed = Dictionary(uniqueKeysWithValues: sample.map { ($0.id, [Self.evidence($0, "Ride BV")]) })
        mixed[sample[0].id] = [Self.evidence(sample[0], "Ride BV", kind)]
        guard case .readMore(let more) = MailTriage.resolve(cluster, read: mixed) else { Issue.record("Expected readMore"); return }
        #expect(more.count == MailTriage.readMoreCap)
        // Two merchants each with a unanimous stated-only kind still disagree. They need an
        // intermediary sender: a direct sender's domain makes every name it uses one merchant.
        let paypal = Self.cluster(46, sender: "PayPal <service@paypal.it>")
        let paypalSample = MailTriage.sample(paypal)
        var merchants = Dictionary(uniqueKeysWithValues: paypalSample.map { ($0.id, [Self.evidence($0, "Ride BV", kind, channel: .payPal)]) })
        merchants[paypalSample[1].id] = [Self.evidence(paypalSample[1], "Other Rides", kind, channel: .payPal)]
        guard case .readMore = MailTriage.resolve(paypal, read: merchants) else { Issue.record("Expected readMore"); return }
    }

    @Test func unnamedMerchantsBehindAnIntermediaryAreNeverInferred() {
        let cluster = Self.cluster(30, sender: "PayPal <service@paypal.it>")
        let sample = MailTriage.sample(cluster)
        func unnamed(_ header: Header, _ kind: MailEvidence.Kind) -> MailEvidence {
            MailEvidence(messageID: header.id, date: header.date, channel: .payPal,
                         merchant: MerchantResolver.identity(named: nil, sender: header.sender), kind: kind)
        }
        #expect(MerchantResolver.isUnknown(unnamed(sample[0], .charge).merchant))
        // Charges of unknown merchants may each be a different merchant: read them, never infer.
        var read = Dictionary(uniqueKeysWithValues: sample.map { ($0.id, [unnamed($0, .charge)]) })
        guard case .readMore(let more) = MailTriage.resolve(cluster, read: read) else { Issue.record("Expected readMore"); return }
        #expect(more.count == cluster.headers.count - sample.count)
        for header in more { read[header.id] = [unnamed(header, .charge)] }
        guard case .settled(let none) = MailTriage.resolve(cluster, read: read) else { Issue.record("Expected settled"); return }
        #expect(none.isEmpty)
        // Unanimous marketing or one stated-only kind settles at once, with no second round.
        for kind in [MailEvidence.Kind.other, .authorization] {
            let unanimous = Dictionary(uniqueKeysWithValues: sample.map { ($0.id, [unnamed($0, kind)]) })
            guard case .settled(let items) = MailTriage.resolve(cluster, read: unanimous) else { Issue.record("Expected settled for \(kind)"); continue }
            #expect(items.isEmpty)
        }
        // A named merchant in most of the sample and an unknown one in the rest is not inferred either.
        var partly = Dictionary(uniqueKeysWithValues: sample.map { ($0.id, [Self.evidence($0, "Ride BV", channel: .payPal)]) })
        partly[sample[2].id] = [unnamed(sample[2], .charge)]
        guard case .readMore = MailTriage.resolve(cluster, read: partly) else { Issue.record("Expected readMore"); return }
    }

    // MARK: Intermediary addresses

    @Test func intermediaryAddressIsProbedBeforeItsMailIsReadMessageByMessage() {
        let news = Self.series("news", 70, sender: "PayPal <news@mail.paypal.it>", every: 7) { "Picks \($0) for you" }
        #expect(MailTriage.intermediaryAddress(news[0].sender) == "news@mail.paypal.it")
        #expect(MailTriage.intermediaryAddress("Fieldnotes <billing@fieldnotes.test>") == nil)
        guard case .probe(let probe) = MailTriage.addressState(news, read: [:]) else { Issue.record("Expected probe"); return }
        #expect(probe.count == 5 && probe.first == "news0" && probe.last == "news69")
        // Shuffled input probes the same messages.
        #expect(MailTriage.addressState(news.reversed(), read: [:]) == .probe(probe))
        // Marketing only: settled with nothing read beyond the probe.
        var read = Dictionary(uniqueKeysWithValues: probe.map { ($0, [MailEvidence]()) })
        read[probe[1]] = [Self.evidence(news[1], "PayPal", .other, channel: .payPal)]
        #expect(MailTriage.addressState(news, read: read) == .nothingFound)
        // The first probe read finds nothing, the second a receipt: transactional.
        read[probe[1]] = [Self.evidence(news[1], "Lumen Notes", .charge, channel: .payPal)]
        #expect(MailTriage.addressState(news, read: read) == .transactional)
        // Planned reads count one probe for the address, not a sample per cluster.
        let clusters = MailTriage.clusters(Self.series("deal", 30, sender: "PayPal <news@mail.paypal.it>") { _ in "Deal" } +
            (0..<10).map { Self.header("d\($0)", "PayPal <news@mail.paypal.it>", "Offer for \(["Ann", "Bo", "Cy", "Di", "Ed", "Flo", "Gus", "Hal", "Ivy", "Jo"][$0])", daysAgo: Double($0)) })
        #expect(clusters.count == 11 && MailTriage.plannedReads(clusters) == 5)
    }

    @Test func addressProbeLooksAtBillingWordingAndNeverSticks() {
        let sender = "PayPal <service@paypal.it>"
        let notices = Self.series("n", 40, sender: sender, every: 5) { _ in "Nuovo accesso al tuo conto" }
        let receipts = (0..<3).map { Self.header("r\($0)", sender, "Ricevuta del tuo pagamento a favore di \(["Lumen Notes", "Cobalt Radio", "Maple Books"][$0])", daysAgo: 300 + Double($0) * 40) }
        let all = notices + receipts
        // The worded subset is small enough to be read whole, notices first not at all.
        guard case .probe(let first) = MailTriage.addressState(all, read: [:]) else { Issue.record("Expected probe"); return }
        #expect(Set(first) == ["r0", "r1", "r2"])
        // Nothing in them: the address is given up, but a later read with billing evidence revives it.
        var read = Dictionary(uniqueKeysWithValues: first.map { ($0, [MailEvidence]()) })
        #expect(MailTriage.addressState(all, read: read) == .nothingFound)
        read["n7"] = [Self.evidence(notices[7], "Lumen Notes", channel: .payPal)]
        #expect(MailTriage.addressState(all, read: read) == .transactional)
        // Many worded clusters: after the worded sample, the newest eight without a read get one read each.
        let worded = (0..<12).map { Self.header("w\($0)", sender, "Ricevuta \(["Ann", "Bo", "Cy", "Di", "Ed", "Flo", "Gus", "Hal", "Ivy", "Jo", "Kai", "Lu"][$0])", daysAgo: Double($0) * 10) }
        guard case .probe(let sample) = MailTriage.addressState(worded, read: [:]) else { Issue.record("Expected probe"); return }
        read = Dictionary(uniqueKeysWithValues: sample.map { ($0, [MailEvidence]()) })
        guard case .probe(let check) = MailTriage.addressState(worded, read: read) else { Issue.record("Expected the cluster check"); return }
        let newestEight = Set((0..<8).map { "w\($0)" })
        #expect(Set(check) == newestEight.subtracting(sample))
        for id in check { read[id] = [] }
        #expect(MailTriage.addressState(worded, read: read) == .nothingFound)
        #expect(MailTriage.probeReads(worded) == read.count)
    }

    @Test func probeReadsDoNotCountAsTheSecondRound() {
        // A cluster whose members were partly read by an address probe still reads its own sample
        // first, and its second round reads past the general cap when the caller allows it.
        let cluster = Self.cluster(100, sender: "PayPal <service@paypal.it>")
        let sample = MailTriage.sample(cluster)
        let extra = cluster.headers.filter { header in !sample.contains { $0.id == header.id } }.prefix(4)
        var read = Dictionary(uniqueKeysWithValues: extra.map { ($0.id, [Self.evidence($0, "Lumen Notes", channel: .payPal)]) })
        guard case .readMore(let first) = MailTriage.resolve(cluster, read: read, readMoreCap: 200, finalRound: false)
        else { Issue.record("Expected the sample"); return }
        #expect(first.map(\.id) == sample.map(\.id))
        for (offset, header) in sample.enumerated() {
            read[header.id] = [Self.evidence(header, offset.isMultiple(of: 2) ? "Lumen Notes" : "Cobalt Radio", channel: .payPal)]
        }
        guard case .readMore(let second) = MailTriage.resolve(cluster, read: read, readMoreCap: 200, finalRound: false)
        else { Issue.record("Expected readMore"); return }
        #expect(second.count == 100 - sample.count - extra.count)
    }

    // MARK: Cost

    private struct Mailbox {
        var headers: [Header] = []
        var truth: [String: [MailEvidence]] = [:]

        mutating func add(_ series: [Header], merchant: ((Int) -> String)? = nil, kind: MailEvidence.Kind = .charge,
                          channel: MailEvidence.Channel = .direct) {
            for (index, header) in series.enumerated() {
                headers.append(header)
                truth[header.id] = merchant.map { [MailTriageTests.evidence(header, $0(index), kind, channel: channel)] } ?? []
            }
        }
    }

    /// Shaped like the mailbox that took 16m48s: 871 matches, 650 of them PayPal over four years.
    private static func syntheticMailbox() -> Mailbox {
        var box = Mailbox()
        let paypal = "PayPal <service@paypal.it>"
        box.add(series("ride", 191, sender: paypal, every: 7.6) { _ in "Il tuo pagamento a Ride BV è stato elaborato" },
                merchant: { _ in "Ride BV" }, channel: .payPal)
        box.add(series("rideamount", 191, sender: paypal, every: 7.6) { "Ride BV: \(3 + $0 % 50),\(10 + $0 % 89) € EUR" },
                merchant: { _ in "Ride BV" }, channel: .payPal)
        let merchants = ["Very Mobile", "Netflix", "Spotify", "Example Cloud", "Fieldnotes", "Daily Paper", "Gym Example",
                         "Music Box", "Photo Vault", "News Daily", "Cloud Drive"]
        for (offset, name) in merchants.enumerated() {
            box.add(series("pp\(offset)-", 24, sender: paypal) { _ in "Ricevuta del tuo pagamento a favore di \(name)" },
                    merchant: { _ in name }, channel: .payPal)
        }
        box.add(series("ppnotice", 4, sender: paypal, every: 200) { _ in "Aggiornamento dei termini di PayPal" })
        let italianMonths = ["Novembre", "Ottobre", "Settembre", "Agosto", "Luglio", "Giugno", "Maggio", "Aprile", "Marzo", "Febbraio", "Gennaio"]
        box.add(series("telco", 11, sender: "Telco <fatture@telco.example.com>") {
            "Fattura Telco linea fissa - \(italianMonths[$0]) 2026 - scadenza 09/\(12 - $0)/2026"
        }, merchant: { _ in "Telco" }, kind: .upcomingCharge)
        box.add(series("acme", 13, sender: "Acme, Inc. <invoice+statements+acct_1Q2w@stripe.com>") {
            "Your receipt from Acme, Inc. #\(2541 + $0)-\(4252 - $0)-8219"
        }, merchant: { _ in "Acme" }, channel: .processor)
        box.add(series("fieldnotes", 13, sender: "Fieldnotes <billing@fieldnotes.example.com>") { "Your Fieldnotes receipt [#\(1013 - $0)]" },
                merchant: { _ in "Fieldnotes" })
        let englishMonths = ["December", "November", "October", "September", "August", "July", "June", "May", "April", "March", "February", "January"]
        box.add(series("cloud", 12, sender: "Example Cloud <invoices@cloud.example.com>") {
            "Your Example Cloud invoice is available - \(englishMonths[$0]) 2026"
        }, merchant: { _ in "Example Cloud" })
        // One intermediary subject shared by two apps: the sample disagrees and a second round follows.
        box.add(series("play", 20, sender: "Google Play <googleplay-noreply@google.com>") {
            "Your Google Play Order Receipt from \(englishMonths[$0 % 12].prefix(3)) \(1 + $0), 2026"
        }, merchant: { $0.isMultiple(of: 2) ? "Photo Editor" : "Language Coach" }, channel: .googlePlay)
        for index in 0..<90 {
            let store: ((Int) -> String)? = index.isMultiple(of: 2) ? { _ in "Store \(index)" } : nil
            box.add([header("single\(index)", "Store <orders@store-\(index).example.com>", "Order \(4000 + index) confirmed: thanks for shopping",
                            daysAgo: Double(index * 4))], merchant: store)
        }
        box.add([header("fncancel", "Fieldnotes <billing@fieldnotes.example.com>", "Your Fieldnotes subscription has been cancelled", daysAgo: 2)],
                merchant: { _ in "Fieldnotes" }, kind: .cancelled)
        box.add([header("fnprice", "Fieldnotes <billing@fieldnotes.example.com>", "Price change for your Fieldnotes receipt", daysAgo: 40)],
                merchant: { _ in "Fieldnotes" }, kind: .priceChange)
        for (offset, name) in ["Morning Brief", "Garden Notes", "Code Weekly", "Travel Deals", "Film Club", "Recipe Box"].enumerated() {
            let sender: ((Int) -> String)? = offset < 2 ? { _ in name } : nil
            box.add(series("news\(offset)-", 10, sender: "\(name) <news@letter-\(offset).example.org>", every: 7) {
                "\(name): your subscription digest #\(200 - $0)"
            }, merchant: sender, kind: .other)
        }
        return box
    }

    @Test func syntheticMailboxCostsAFractionOfReadingEverything() throws {
        let box = Self.syntheticMailbox()
        #expect(box.headers.count == 871)
        let clusters = MailTriage.clusters(box.headers)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let window = MailScanWindow(now: Self.now, calendar: calendar)
        // One list request per scope plus a further page for every hundred matches.
        let listRequests = window.months.count + box.headers.count / 100
        let planned = MailTriage.cost(clusters, listRequests: listRequests)

        var read = [String: [MailEvidence]]()
        var secondRounds = 0
        var inferred = [MailEvidence]()
        for cluster in clusters {
            for header in MailTriage.sample(cluster) { read[header.id] = box.truth[header.id] ?? [] }
            var resolution = MailTriage.resolve(cluster, read: read)
            if case .readMore(let more) = resolution {
                secondRounds += 1
                for header in more { read[header.id] = box.truth[header.id] ?? [] }
                resolution = MailTriage.resolve(cluster, read: read)
            }
            guard case .settled(let items) = resolution else { Issue.record("Cluster \(cluster.key) did not settle"); continue }
            inferred += items
        }
        // Every inference matches what the unread message actually says.
        for item in inferred {
            let actual = try #require(box.truth[item.messageID]?.first, "\(item.subject)")
            #expect(read[item.messageID] == nil)
            #expect(MerchantResolver.isSame(actual.merchant, item.merchant) && actual.kind == item.kind)
        }
        let actualCost = MailTriage.Cost(listRequests: listRequests, headerReads: box.headers.count, fullReads: read.count)
        let baseline = box.headers.count * MailReadCost.fullRead
        let skipped = box.headers.count - read.count - inferred.count
        print("""
            Synthetic mailbox: \(box.headers.count) headers, \(clusters.count) clusters, \(listRequests) list requests.
            Planned (samples only): \(planned.fullReads) full reads, \(planned.units) units, \(String(format: "%.1f", planned.minutes)) min at the pacer.
            Worst case (every second round to its cap): \(planned.worstCaseFullReads) full reads, \(planned.worstCaseUnits) units.
            Simulated: \(read.count) full reads (\(secondRounds) second rounds), \(inferred.count) inferred, \(skipped) skipped unread, \
            \(actualCost.units) units, \(String(format: "%.1f", actualCost.minutes)) min at the pacer.
            Before triage: \(box.headers.count) full reads, \(planned.untriagedUnits) units (\(baseline) for message reads alone), \
            \(String(format: "%.1f", Double(planned.untriagedUnits * MailReadCost.millisecondsPerUnit) / 60_000)) min at the pacer.
            Ratio: full reads \(String(format: "%.0f%%", 100 * Double(read.count) / Double(box.headers.count))), \
            units \(String(format: "%.0f%%", 100 * Double(actualCost.units) / Double(planned.untriagedUnits))).
            """)
        #expect(secondRounds == 1)
        #expect(read.count * 10 <= box.headers.count * 3)
        #expect(actualCost.units * 100 <= planned.untriagedUnits * 62)
        #expect(inferred.count > 500)
    }

    // MARK: Order

    @Test func clustersAreOrderedByHowLikelyTheyAreToBeSubscriptions() {
        let headers =
            Self.series("monthly", 4, sender: "Fieldnotes <billing@fieldnotes.test>", every: 30) { _ in "Fieldnotes update" } +
            [Self.header("yearly0", "Hosting <billing@hosting.test>", "Account notice", daysAgo: 10),
             Self.header("yearly1", "Hosting <billing@hosting.test>", "Account notice", daysAgo: 375)] +
            Self.series("invoice", 2, sender: "Printer <billing@printer.test>", every: 3) { _ in "Your invoice is ready" } +
            Self.series("digest", 5, sender: "Garden <hello@garden.test>", every: 7) { _ in "Weekly digest" } +
            Self.series("shop", 2, sender: "Shop <news@shop.test>", every: 2) { $0 == 0 ? "Hello" : "Goodbye there" } +
            [Self.header("lonely", "Stranger <hi@stranger.test>", "Your receipt", daysAgo: 1),
             Self.header("paypal", "PayPal <service@paypal.it>", "Hai inviato un pagamento a Example", daysAgo: 1)]
        let ordered = MailTriage.ordered(MailTriage.clusters(headers))
        func priority(_ id: String) -> MailTriage.Priority? {
            ordered.first { $0.cluster.headers.contains { $0.id == id } }?.priority
        }
        #expect(priority("monthly0") == .regular && priority("yearly0") == .regular)
        #expect(priority("invoice0") == .billingWording && priority("paypal") == .billingWording)
        #expect(priority("digest0") == .other)
        // A single receipt from a sender that wrote nothing else is the one-off tail; a sender
        // with other mail is not, whatever its subject.
        #expect(priority("lonely") == .oneOff && priority("shop0") == .other)
        #expect(ordered.map(\.priority) == ordered.map(\.priority).sorted())
        // Newest series first within a priority.
        let regular = ordered.filter { $0.priority == .regular }.map { $0.cluster.headers[0].id }
        #expect(regular == ["monthly0", "yearly0"])
    }

    @Test func irregularOrSparseSeriesAreNotRegular() {
        let senders = [String: Int]()
        func cluster(_ days: [Double]) -> MailTriage.Cluster {
            MailTriage.Cluster(key: "k", headers: days.enumerated().map { Self.header("x\($0.offset)", "A <a@a.test>", "Hello", daysAgo: $0.element) })
        }
        #expect(MailTriage.priority(of: cluster([1, 31, 61, 92]), sendersInMailbox: senders) == .regular)
        #expect(MailTriage.priority(of: cluster([1, 91]), sendersInMailbox: senders) == .regular)
        #expect(MailTriage.priority(of: cluster([1, 4, 40, 41, 90]), sendersInMailbox: senders) == .other)
        #expect(MailTriage.priority(of: cluster([1, 8, 15, 22]), sendersInMailbox: senders) == .other)
    }
}
