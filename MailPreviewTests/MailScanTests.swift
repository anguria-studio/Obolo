import Foundation
import OboloCore
import Testing
@testable import OboloImport

/// Drives `MailScan` with an in-memory mailbox: no network, no Apple Mail, no model.
@MainActor
struct MailScanTests {
    typealias Header = MailTriage.Header

    @MainActor private final class Tally {
        var skips = 0
        var publications = 0
        var statuses = Set<String>()
    }

    private struct Missing: Error {}
    private struct Unreadable: Error {}

    @MainActor
    private final class Mailbox {
        struct Mail {
            let header: Header
            /// What extraction finds. Nil makes extraction fail.
            let evidence: (merchant: String, kind: MailEvidence.Kind, amount: String?, cycle: BillingCycle?)?
        }

        static let now = Date(timeIntervalSince1970: 1_796_126_400)
        private(set) var mail: [String: Mail] = [:]
        /// Per scope, pages of ids.
        var pages: [[[String]]] = []
        var implausible = Set<Int>()
        /// Ids whose header read fails as a deleted message would.
        var missing = Set<String>()
        var listCalls = 0, headerCalls: [String: Int] = [:], messageCalls: [String: Int] = [:]
        var pdfRequests: [String: Bool] = [:]
        /// Throw a connection error once, on the nth call of that kind.
        var failList: Int?, failHeader: Int?, failMessage: Int?
        private var headerCount = 0, messageCount = 0
        var extractCalls: [String: Int] = [:]
        /// Runs before the nth extraction (1-based), e.g. to cancel the scan there.
        var beforeExtract: (@MainActor (Int) -> Void)?
        /// Ids whose extraction fails, as an unreadable message would.
        var failExtract = Set<String>()
        /// Ids whose `.other` reading comes back as evidence of kind other, not as nothing.
        var keepOther = Set<String>()
        /// Product named by a message's evidence.
        var products: [String: String] = [:]
        /// Mail only the dive into older mail can list (by sender and period), and how it pages.
        var older = Set<String>()
        var canListOlder = true
        var olderPageSize = 100
        var olderCalls: [String] = []
        var beforeListOlder: (@MainActor (Int) -> Void)?
        /// Sender address → the error listing its older mail throws.
        var failOlder: [String: any Error] = [:]
        /// Every error loses only its message, as with Apple Mail.
        var everyErrorIsMessageLevel = false
        private var extractCount = 0
        private var inFlight = 0, extracting = false
        private(set) var maxFetchesInFlight = 0, fetchesDuringExtraction = 0
        var ownerAddress: String?, ownerName: String?
        /// Stands in for the process-wide extraction counters when `countsExtraction` is set.
        var counters = MailExtraction.Stats()
        var countsExtraction = false

        func add(_ id: String, from sender: String, _ subject: String, monthsAgo: Int, daysAgo: Int = 2, to: String = "",
                 _ evidence: (String, MailEvidence.Kind, String?, BillingCycle?)?) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let date = calendar.date(byAdding: DateComponents(month: -monthsAgo, day: -daysAgo), to: Self.now)!
            mail[id] = Mail(header: Header(id: id, sender: sender, subject: subject, date: date, snippet: "", to: to),
                            evidence: evidence.map { (merchant: $0.0, kind: $0.1, amount: $0.2, cycle: $0.3) })
        }

        func source() -> MailScan.Source {
            MailScan.Source(
                list: { scope, token in
                    self.listCalls += 1
                    if self.listCalls == self.failList { throw URLError(.notConnectedToInternet) }
                    let pages = self.pages[scope]
                    let index = token.flatMap(Int.init) ?? 0
                    return MailScan.Page(ids: pages[index], nextToken: index + 1 < pages.count ? String(index + 1) : nil,
                                         implausible: token == nil && self.implausible.contains(scope))
                },
                header: { id in
                    self.headerCount += 1
                    if self.headerCount == self.failHeader { throw URLError(.notConnectedToInternet) }
                    self.headerCalls[id, default: 0] += 1
                    guard !self.missing.contains(id), let mail = self.mail[id] else { throw Missing() }
                    return mail.header
                },
                message: { id, readAllPDFs in
                    self.messageCount += 1
                    if self.messageCount == self.failMessage { throw URLError(.notConnectedToInternet) }
                    self.messageCalls[id, default: 0] += 1
                    self.pdfRequests[id] = readAllPDFs
                    if self.extracting { self.fetchesDuringExtraction += 1 }
                    self.inFlight += 1
                    self.maxFetchesInFlight = max(self.maxFetchesInFlight, self.inFlight)
                    await Task.yield()
                    self.inFlight -= 1
                    let header = self.mail[id]!.header
                    // Body and PDF text sized by the id, so the report shows the numbers it was given.
                    return (BillingMessage(subject: header.subject, sender: header.sender, body: String(repeating: "x", count: id.count),
                                           source: "", pdfCount: id.hasPrefix("plan") ? 1 : 0, pdfCharacters: id.hasPrefix("plan") ? 120 : 0),
                            header.date)
                },
                extract: { message, date, id in
                    self.extractCount += 1
                    self.beforeExtract?(self.extractCount)
                    if self.countsExtraction {
                        self.counters.routes[.model, default: 0] += 1
                        self.counters.modelCalls += 1
                        self.counters.modelSeconds += 0.5
                        self.counters.inputTokens += 100
                        self.counters.cachedInputTokens += 10
                        self.counters.outputTokens += 20
                    }
                    self.extractCalls[id, default: 0] += 1
                    self.extracting = true
                    await Task.yield()
                    await Task.yield()
                    self.extracting = false
                    guard let spec = self.mail[id]?.evidence, !self.failExtract.contains(id) else { throw Unreadable() }
                    guard spec.kind != .other || self.keepOther.contains(id) else { return [] }
                    return [MailEvidence(messageID: id, date: date, channel: MerchantResolver.channel(forSender: message.sender),
                                         merchant: MerchantResolver.identity(named: spec.merchant, sender: message.sender),
                                         product: self.products[id], kind: spec.kind, amount: spec.amount.flatMap { Decimal(string: $0) },
                                         currency: spec.amount == nil ? nil : "EUR", statedCycle: spec.cycle,
                                         subject: message.subject, sender: message.sender)]
                },
                sourceURL: { id in URL(string: "https://mail.example.test/message/\(id)") },
                isMessageLevel: { self.everyErrorIsMessageLevel || $0 is Missing },
                ownerAddress: ownerAddress,
                ownerName: ownerName,
                extractionStats: { self.countsExtraction ? self.counters : nil },
                listOlder: !canListOlder ? nil : { @MainActor address, period, token in
                    self.olderCalls.append("\(address)|\(token ?? "-")")
                    self.beforeListOlder?(self.olderCalls.count)
                    if let error = self.failOlder[address] { throw error }
                    let matching = self.mail.values.filter { mail in
                        MerchantResolver.parseSender(mail.header.sender)?.address == address && period.contains(mail.header.date) &&
                            mail.header.date < period.end
                    }.sorted { $0.header.date > $1.header.date }.map(\.header.id)
                    let start = token.flatMap(Int.init) ?? 0
                    let end = min(start + self.olderPageSize, matching.count)
                    return MailScan.Page(ids: Array(matching[start..<end]), nextToken: end < matching.count ? String(end) : nil)
                }
            )
        }
    }

    private static let scopes = [
        MailScan.Scope(label: "Billing", logName: "billing"),
        MailScan.Scope(label: "Memberships", logName: "enrolment", readsAllPDFs: true),
        MailScan.Scope(label: "Degenerate", logName: "degenerate"),
        MailScan.Scope(label: "PayPal", logName: "payPal", channels: [.payPal]),
    ]

    /// A monthly plan with 14 receipts (sampled and inferred), a plan that stopped, a one-off
    /// order, a newsletter, an unreadable message, a deleted message, a match-all scope and a
    /// direct sender found only by the PayPal search.
    private static func mixedMailbox() -> Mailbox {
        let box = Mailbox()
        let plan = "Fieldnotes <billing@fieldnotes.test>"
        for month in 0..<14 {
            box.add("plan\(month)", from: plan, "Your Fieldnotes receipt", monthsAgo: month, ("Fieldnotes", .charge, "9.99", .monthly))
        }
        let old = "Pinewood <billing@pinewood.test>"
        for month in 0..<4 {
            box.add("old\(month)", from: old, "Pinewood payment confirmation", monthsAgo: 9 + month, ("Pinewood", .charge, "12.00", .monthly))
        }
        box.add("order", from: "Example Store <orders@examplestore.test>", "Your order has shipped", monthsAgo: 3,
                ("Example Store", .charge, "49.00", nil))
        for week in 0..<8 {
            box.add("news\(week)", from: "Garden Notes <hello@gardennotes.test>", "Garden Notes weekly", monthsAgo: 0,
                    daysAgo: 2 + 7 * week, ("Garden Notes", .other, nil, nil))
        }
        box.add("broken", from: "Example Utility <bills@exampleutility.test>", "Bill available", monthsAgo: 1, nil)
        box.add("gone", from: "Example Utility <bills@exampleutility.test>", "Bill available", monthsAgo: 2, nil)
        box.missing = ["gone"]
        box.add("junk", from: "Someone <person@example.test>", "Lunch?", monthsAgo: 1, ("Someone", .charge, "5.00", nil))
        box.add("direct", from: "Shop <shop@exampleshop.test>", "Your payment", monthsAgo: 1, ("Shop", .charge, "5.00", nil))
        box.pages = [
            [(0..<7).map { "plan\($0)" }, (7..<14).map { "plan\($0)" } + ["order", "broken", "gone"] + (0..<8).map { "news\($0)" }],
            [["plan0", "plan1"] + (0..<4).map { "old\($0)" }],
            [["junk"]],
            [["direct"]],
        ]
        box.implausible = [2]
        return box
    }

    private static func run(_ box: Mailbox) async throws -> MailScan {
        let scan = MailScan(scopes: scopes, asOf: Mailbox.now)
        try await scan.run(using: box.source())
        return scan
    }

    @Test func mixedMailboxEndsWithTheExpectedCandidatesAndDismissals() async throws {
        let box = Self.mixedMailbox()
        let scan = try await Self.run(box)
        #expect(scan.phase == .finished)
        #expect(scan.result.candidates.map(\.merchant.name) == ["Fieldnotes"])
        let plan = try #require(scan.result.candidates.first)
        #expect(plan.price == Decimal(string: "9.99") && plan.cycle == .monthly && plan.status == .active)
        #expect(plan.evidence.count == 14)
        // Five of the fourteen receipts are sampled and the rest inferred; the suggestion then has
        // its inferred receipts read in the completion pass, so every one is stated.
        #expect(plan.evidence.allSatisfy { $0.certainty != .inferred })
        #expect((0..<14).allSatisfy { box.messageCalls["plan\($0)"] == 1 })
        #expect(scan.completion?.count == 10 && scan.completionSuggestions == 1)
        #expect(plan.evidence.allSatisfy { $0.sourceURL?.lastPathComponent == $0.messageID })
        let dismissed = Dictionary(uniqueKeysWithValues: scan.result.dismissed.map { ($0.merchant.name, $0.reason) })
        #expect(dismissed["Pinewood"] == .ended)
        #expect(dismissed["Example Store"] == .oneOff)
        #expect(dismissed["Garden Notes"] == nil)
        #expect(scan.skipped == 2 && scan.skipReasons == ["Processing error": 2])
        #expect(scan.found == 30 && scan.headersRead == 29)
    }

    @Test func implausibleScopeIsSkippedAndChannelScopesAdmitOnlyTheirSenders() async throws {
        let box = Self.mixedMailbox()
        let scan = try await Self.run(box)
        #expect(scan.implausibleScopes == [2])
        #expect(scan.listedPerScope[2] == 0 && box.headerCalls["junk"] == nil)
        #expect(scan.outsideScope == 1 && box.messageCalls["direct"] == nil)
    }

    @Test func messageFoundByTwoScopesIsReadOnceWithTheWiderPDFSetting() async throws {
        let box = Self.mixedMailbox()
        let scan = try await Self.run(box)
        #expect(scan.listedPerScope[0] == 25 && scan.listedPerScope[1] == 6)
        #expect(box.headerCalls["plan0"] == 1 && box.messageCalls["plan0"] == 1)
        #expect(box.pdfRequests["plan0"] == true && box.pdfRequests["plan2"] == false)
        #expect(box.headerCalls.values.allSatisfy { $0 == 1 } && box.messageCalls.values.allSatisfy { $0 == 1 })
    }

    @Test func failingMessagesAreSkippedAndCountedNotFatal() async throws {
        let box = Self.mixedMailbox()
        let tally = Tally()
        let scan = MailScan(scopes: Self.scopes, asOf: Mailbox.now)
        scan.onSkip = { _ in tally.skips += 1 }
        try await scan.run(using: box.source())
        #expect(tally.skips == 2 && scan.failed == ["broken", "gone"])
        #expect(box.messageCalls["gone"] == nil && box.messageCalls["broken"] == 1)
        #expect(scan.result.candidates.count == 1)
    }

    @Test(arguments: ["list", "header", "message"])
    func interruptedScanResumesWithoutRereading(_ step: String) async throws {
        let reference = try await Self.run(Self.mixedMailbox())
        let box = Self.mixedMailbox()
        switch step {
        case "list": box.failList = 3
        case "header": box.failHeader = 12
        default: box.failMessage = 7
        }
        let scan = MailScan(scopes: Self.scopes, asOf: Mailbox.now)
        await #expect(throws: URLError.self) { try await scan.run(using: box.source()) }
        #expect(scan.phase != .finished)
        try await scan.run(using: box.source())
        #expect(scan.phase == .finished)
        #expect(box.headerCalls.values.allSatisfy { $0 == 1 } && box.messageCalls.values.allSatisfy { $0 == 1 })
        #expect(scan.listedPerScope == reference.listedPerScope && scan.found == reference.found)
        #expect(scan.result.candidates.map(\.id) == reference.result.candidates.map(\.id))
        #expect(scan.result.candidates.map(\.evidence.count) == reference.result.candidates.map(\.evidence.count))
        #expect(scan.result.dismissed.map(\.id) == reference.result.dismissed.map(\.id))
        #expect(scan.fullReads == reference.fullReads && scan.skipped == reference.skipped)
    }

    @Test func resultsArePublishedAsClustersSettle() async throws {
        let box = Self.mixedMailbox()
        let scan = MailScan(scopes: Self.scopes, asOf: Mailbox.now)
        let tally = Tally()
        scan.onUpdate = { scan, changed in
            if changed { tally.publications += 1 }
            tally.statuses.insert(String(scan.status.prefix(while: { $0 != " " })))
        }
        try await scan.run(using: box.source())
        #expect(tally.publications >= 2)
        #expect(tally.statuses.isSuperset(of: ["Listing", "Reading"]))
    }

    // MARK: Overlap

    @Test func fetchesOverlapExtractionWithinTheLookAhead() async throws {
        let box = Self.mixedMailbox()
        _ = try await Self.run(box)
        #expect(box.fetchesDuringExtraction > 0)
        #expect(box.maxFetchesInFlight <= MailScan.fetchAhead)
    }

    @Test(arguments: [2, 5, 9])
    func failureMidOverlapLosesNothingAndRepeatsNoRead(_ failing: Int) async throws {
        let reference = try await Self.run(Self.mixedMailbox())
        let box = Self.mixedMailbox()
        box.failMessage = failing
        let scan = MailScan(scopes: Self.scopes, asOf: Mailbox.now)
        await #expect(throws: URLError.self) { try await scan.run(using: box.source()) }
        let fetchedBefore = Set(box.messageCalls.keys)
        // Every message fetched before the failure was either extracted or kept for the resume.
        #expect(fetchedBefore.isSubset(of: Set(scan.read.keys).union(scan.prefetched.keys).union(scan.failed)))
        try await scan.run(using: box.source())
        #expect(scan.prefetched.isEmpty)
        #expect(box.messageCalls.values.allSatisfy { $0 == 1 } && box.extractCalls.values.allSatisfy { $0 == 1 })
        #expect(scan.result.candidates.map(\.id) == reference.result.candidates.map(\.id))
        #expect(scan.evidence.map(\.id) == reference.evidence.map(\.id))
    }

    @Test(arguments: [1, 4, 8])
    func cancellationMidOverlapLosesNothingAndRepeatsNoRead(_ at: Int) async throws {
        let reference = try await Self.run(Self.mixedMailbox())
        let box = Self.mixedMailbox()
        let scan = MailScan(scopes: Self.scopes, asOf: Mailbox.now)
        let source = box.source()
        let task = Task { try await scan.run(using: source) }
        box.beforeExtract = { if $0 == at { task.cancel() } }
        let first = await task.result
        #expect(throws: CancellationError.self) { try first.get() }
        #expect(scan.phase == .messages)
        box.beforeExtract = nil
        try await scan.run(using: box.source())
        #expect(scan.phase == .finished && scan.prefetched.isEmpty)
        #expect(box.messageCalls.values.allSatisfy { $0 == 1 } && box.extractCalls.values.allSatisfy { $0 == 1 })
        #expect(scan.evidence.map(\.id) == reference.evidence.map(\.id))
        #expect(scan.result.dismissed.map(\.id) == reference.result.dismissed.map(\.id))
    }

    // MARK: Order

    @Test func likelySubscriptionsSettleFirstAndTheTailIsAnnounced() async throws {
        let box = Self.mixedMailbox()
        let scan = MailScan(scopes: Self.scopes, asOf: Mailbox.now)
        let tally = Tally()
        scan.onUpdate = { scan, _ in tally.statuses.insert(scan.status) }
        try await scan.run(using: box.source())
        #expect(scan.priorities == scan.priorities.sorted())
        #expect(scan.priorities.first == .regular && scan.priorities.last == .oneOff)
        let first = try #require(scan.clusters.first)
        #expect(first.headers.allSatisfy { $0.id.hasPrefix("plan") || $0.id.hasPrefix("old") })
        #expect(tally.statuses.contains { $0.hasPrefix("Checking one-off receipts · ") && $0.hasSuffix(" left") })
    }

    @Test func stoppingInTheTailKeepsEverySettledSubscription() async throws {
        let box = Self.mixedMailbox()
        let scan = MailScan(scopes: Self.scopes, asOf: Mailbox.now)
        let source = box.source()
        let task = Task { try await scan.run(using: source) }
        scan.onUpdate = { scan, _ in
            if scan.phase == .messages, scan.priorities.indices.contains(scan.clusterIndex),
               scan.priorities[scan.clusterIndex] == .oneOff { task.cancel() }
        }
        _ = await task.result
        scan.publishNow()
        #expect(scan.phase == .messages && scan.remainingClusters > 0)
        #expect(scan.result.candidates.map(\.merchant.name) == ["Fieldnotes"])
    }

    // MARK: Owner

    private static func ownerMailbox() -> Mailbox {
        let box = Mailbox()
        box.ownerAddress = "ana.lima@example.test"
        let to = "\"Lima, Ana\" <ana.lima@example.test>, Team <team@example.test>"
        box.add("gym1", from: "Corner Gym <billing@cornergym.test>", "Membership fee", monthsAgo: 1, to: "Ana Lima <ana.lima@example.test>",
                ("Lima Ana", .charge, "30.00", .monthly))
        box.add("gym2", from: "Corner Gym <billing@cornergym.test>", "Membership fee", monthsAgo: 2, to: "Ana Lima <ana.lima@example.test>",
                ("ANA LIMA", .charge, "30.00", .monthly))
        box.add("gym3", from: "Corner Gym <billing@cornergym.test>", "Membership fee", monthsAgo: 3, to: "Ana Lima <ana.lima@example.test>",
                ("Lima", .charge, "30.00", .monthly))
        box.add("self", from: "Ana Lima <ana.lima@example.test>", "Note to self: rent", monthsAgo: 1, to: to,
                ("Ana", .charge, "900.00", nil))
        box.add("tool", from: "Fieldnotes <billing@fieldnotes.test>", "Your Fieldnotes receipt", monthsAgo: 1, to: to,
                ("Fieldnotes", .charge, "9.99", .monthly))
        box.pages = [[["gym1", "gym2", "gym3", "self", "tool"]]]
        return box
    }

    @Test func evidenceNamingTheOwnerGoesToTheSenderOrIsDropped() async throws {
        let box = Self.ownerMailbox()
        let scan = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        try await scan.run(using: box.source())
        #expect(scan.owner?.addresses == ["ana.lima@example.test"])
        #expect(scan.owner?.names == ["Ana Lima"])
        let merchants = Set(scan.evidence.map(\.merchant.name))
        #expect(merchants == ["Corner Gym", "Fieldnotes"])
        #expect(scan.ownerReattributed == 3 && scan.ownerDropped == 1)
        #expect(scan.read["self"]?.isEmpty == true && scan.evidence.allSatisfy { !scan.owner!.isOwnerName($0.merchant.name) })
    }

    @Test func ownerNamesMatchInAnyOrderAndAloneButNotInsideOtherNames() throws {
        let headers = [
            Header(id: "a", sender: "Shop <a@shop.test>", subject: "x", date: Mailbox.now, snippet: "",
                   to: "\"Lima, Ana\" <ANA.LIMA@example.test>, Other <other@example.test>"),
            Header(id: "b", sender: "Shop <a@shop.test>", subject: "x", date: Mailbox.now, snippet: "", to: "Ana Lima <ana.lima@example.test>"),
            Header(id: "c", sender: "Shop <a@shop.test>", subject: "x", date: Mailbox.now, snippet: "", to: "Ana Lima <ana.lima@example.test>"),
            Header(id: "d", sender: "Shop <a@shop.test>", subject: "x", date: Mailbox.now, snippet: "", to: "Someone Else <other@example.test>"),
        ]
        #expect(MailOwner.recipients(headers[0].to) == ["\"Lima, Ana\" <ANA.LIMA@example.test>", "Other <other@example.test>"])
        let owner = try #require(MailOwner.derive(address: "ana.lima@example.test", name: nil, headers: headers))
        #expect(owner.names == ["Ana Lima"])
        for name in ["Ana Lima", "lima ana", "ÀNA LÍMA", "Lima", "ana"] { #expect(owner.isOwnerName(name), "\(name)") }
        for name in ["Ana Lima Studio", "Limarc", "Anabel", "Corner Gym", ""] { #expect(!owner.isOwnerName(name), "\(name)") }
        #expect(owner.isOwnerAddress("Ana <ana.lima@example.test>") && !owner.isOwnerAddress("Shop <a@shop.test>"))
        #expect(MailOwner.derive(address: nil, name: "  ", headers: headers) == nil)
        let named = try #require(MailOwner.derive(address: "ana.lima@example.test", name: "Ana B. Lima", headers: []))
        #expect(named.names == ["Ana B. Lima"])
    }

    // MARK: Report

    @Test func reportRoundTripsAndDescribesEveryMessage() async throws {
        let scan = try await Self.run(Self.mixedMailbox())
        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: 1234, modelAvailable: false,
                                    createdAt: Date(timeIntervalSince1970: 1_796_126_400.25))
        let data = try MailScanReport.encoder().encode(report)
        let decoded = try MailScanReport.decode(data)
        #expect(decoded == report)
        #expect(report.messages.count == scan.found)
        let outcomes = Dictionary(grouping: report.messages, by: \.outcome).mapValues(\.count)
        #expect((outcomes[.read] ?? 0) + (outcomes[.readInCompletion] ?? 0) == scan.fullReads)
        #expect((outcomes[.inferred] ?? 0) == scan.inferredMessages && outcomes[.readInCompletion] == 10)
        #expect(outcomes[.skipped] == 2 && outcomes[.outsideScope] == 1)
        #expect(report.messages.first { $0.id == "plan0" }?.foundBy == ["billing · Billing", "enrolment · Memberships"])
        #expect(report.clusters.count == scan.clusters.count && report.clusters.allSatisfy(\.settled))
        #expect(report.evidence.count == scan.evidence.count)
        // The evidence alone reproduces the ledger's decision.
        let replayed = SubscriptionLedger.build(from: decoded.evidence.compactMap(\.mailEvidence), asOf: decoded.asOf)
        #expect(replayed.candidates.map(\.id) == report.candidates.map(\.id))
        #expect(replayed.dismissed.map(\.reason.rawValue) == report.dismissed.map(\.reason))
        #expect(report.candidates.first?.evidenceIDs.count == 14)
        #expect(report.timings.extractionCalls == scan.fullReads + scan.skipped - 1)
    }

    @Test func reportFilesKeepTheNewestFive() async throws {
        let scan = try await Self.run(Self.mixedMailbox())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scan-reports-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var written = [URL]()
        for minute in 0..<7 {
            let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil,
                                        createdAt: Mailbox.now.addingTimeInterval(Double(minute) * 60))
            written.append(try report.write(to: directory))
        }
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(kept == written.suffix(5).map(\.lastPathComponent))
        #expect(try MailScanReport.decode(Data(contentsOf: written.last!)).createdAt == Mailbox.now.addingTimeInterval(360))
    }

    // MARK: Report export and schema

    private static func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("scan-report-test-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func reportGoesToTheContainerAndTheChosenFolderWhichIsNeverPruned() async throws {
        let scan = try await Self.run(Self.mixedMailbox())
        let container = Self.temporaryFolder(), export = Self.temporaryFolder()
        defer { [container, export].forEach { try? FileManager.default.removeItem(at: $0) } }
        var granted = 0
        for minute in 0..<7 {
            let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil,
                                        createdAt: Mailbox.now.addingTimeInterval(Double(minute) * 60))
            let outcome = ScanReportWriter.write(report, container: container, export: export) { _, write in
                granted += 1
                return try write()
            }
            #expect(outcome.container?.lastPathComponent == report.fileName && outcome.exported?.lastPathComponent == report.fileName)
            #expect(!outcome.exportFailed)
        }
        #expect(granted == 7)
        #expect(try FileManager.default.contentsOfDirectory(atPath: container.path).count == MailScanReport.keep)
        let exported = try FileManager.default.contentsOfDirectory(atPath: export.path)
        #expect(exported.count == 7)
        let attributes = try FileManager.default.attributesOfItem(atPath: export.appendingPathComponent(exported[0]).path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func unwritableFolderFallsBackToTheContainerOnly() async throws {
        let scan = try await Self.run(Self.mixedMailbox())
        let container = Self.temporaryFolder()
        let blocker = Self.temporaryFolder()
        defer { [container, blocker].forEach { try? FileManager.default.removeItem(at: $0) } }
        // A regular file where the folder should be: nothing can be written under it.
        try Data("x".utf8).write(to: blocker)
        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil)
        let outcome = ScanReportWriter.write(report, container: container, export: blocker.appendingPathComponent("reports"))
        #expect(outcome.container != nil && outcome.exported == nil && outcome.exportFailed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: container.path) == [report.fileName])
        let none = ScanReportWriter.write(report, container: container, export: nil)
        #expect(none.exported == nil && !none.exportFailed)
    }

    @Test func staleBookmarkIsClearedAndSaid() throws {
        let suite = "MailScanTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bookmark = ReportFolderBookmark(defaults: defaults)
        #expect(bookmark.resolve() == .none)
        defaults.set(Data("not a bookmark".utf8), forKey: ReportFolderBookmark.defaultsKey)
        #expect(bookmark.resolve() == .stale)
        #expect(defaults.data(forKey: ReportFolderBookmark.defaultsKey) == nil)

        defaults.set(Data("not a bookmark".utf8), forKey: ReportFolderBookmark.defaultsKey)
        let finder = MailFinder()
        finder.reportDirectory = nil
        finder.reportBookmark = bookmark
        finder.refreshReportFolder()
        #expect(finder.reportFolder == nil && finder.reportNotice?.contains("no longer available") == true)
        finder.stopSavingReports()
        #expect(finder.reportNotice == nil)
    }

    @Test func reportTimesEachReadMessage() async throws {
        let scan = try await Self.run(Self.mixedMailbox())
        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil)
        for message in report.messages {
            switch message.outcome {
            case .read:
                #expect(message.fetchSeconds != nil && message.extractSeconds != nil && message.bodyCharacters == message.id.count, "\(message.id)")
                let plan = message.id.hasPrefix("plan")
                #expect(message.pdfCount == (plan ? 1 : 0) && message.pdfCharacters == (plan ? 120 : 0), "\(message.id)")
            case .readInCompletion:
                #expect(message.fetchSeconds != nil && message.completionPass == "read", "\(message.id)")
            case .inferred, .outsideScope, .unreadNothingInferred, .notReached:
                #expect(message.fetchSeconds == nil && message.extractSeconds == nil && message.bodyCharacters == nil, "\(message.id)")
                #expect(message.pdfCount == nil && message.pdfCharacters == nil, "\(message.id)")
            case .skipped:
                break
            }
        }
        #expect(report.messages.first { $0.id == "broken" }?.extractSeconds != nil)
        #expect(report.timings.routeParser == nil && report.timings.modelCalls == nil)
    }

    @Test func reportsWithoutTheNewerFieldsStillDecodeAndReplay() async throws {
        let scan = try await Self.run(Self.mixedMailbox())
        // Whole milliseconds: the report stores dates to the millisecond.
        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil,
                                    createdAt: Mailbox.now)
        var json = try #require(JSONSerialization.jsonObject(with: MailScanReport.encoder().encode(report)) as? [String: Any])
        // A version 1 report: no per-message timing, no extraction counters, fewer timing fields.
        json["version"] = 1
        json["messages"] = (json["messages"] as? [[String: Any]])?.map { message in
            message.filter { !["fetchSeconds", "extractSeconds", "bodyCharacters"].contains($0.key) }
        }
        json["timings"] = ["listingSeconds": 1.5, "extractionCalls": 3]
        let old = try MailScanReport.decode(JSONSerialization.data(withJSONObject: json))
        #expect(old.version == 1 && old.timings.extractionCalls == 3 && old.timings.messagesSeconds == 0)
        #expect(old.timings.routeModel == nil && old.timings.inputTokens == nil && old.messages.allSatisfy { $0.fetchSeconds == nil })
        let replayed = SubscriptionLedger.build(from: old.evidence.compactMap(\.mailEvidence), asOf: old.asOf)
        #expect(replayed.candidates.map(\.id) == report.candidates.map(\.id))

        var counted = report
        counted.timings.routeParser = 4
        counted.timings.routeModelRetry = 1
        counted.timings.modelSeconds = 2.5
        #expect(try MailScanReport.decode(MailScanReport.encoder().encode(counted)) == counted)
    }

    // MARK: Extraction counters

    @Test func extractionCountersCoverOnlyThisScanAcrossResumes() async throws {
        let box = Self.mixedMailbox()
        box.countsExtraction = true
        // Counts from earlier work in the same process, with a parser route the scan never adds to.
        box.counters.routes[.parser] = 7
        box.counters.modelCalls = 40
        box.counters.inputTokens = 9_000
        box.failMessage = 6
        let scan = MailScan(scopes: Self.scopes, asOf: Mailbox.now)
        await #expect(throws: URLError.self) { try await scan.run(using: box.source()) }
        let firstRun = scan.timings.routeModel ?? 0
        #expect(firstRun > 0 && firstRun == scan.timings.extractionCalls)
        // Another scan in the same process between the runs.
        let other = Self.mixedMailbox()
        other.countsExtraction = true
        other.counters = box.counters
        box.counters = try await { () async throws -> MailExtraction.Stats in
            let otherScan = MailScan(scopes: Self.scopes, asOf: Mailbox.now)
            try await otherScan.run(using: other.source())
            #expect(otherScan.timings.routeModel == otherScan.timings.extractionCalls)
            return other.counters
        }()
        try await scan.run(using: box.source())
        let t = scan.timings
        #expect(t.routeModel == t.extractionCalls && t.modelCalls == t.extractionCalls)
        #expect(t.routeParser == 0 && t.routeNoModelOther == 0 && t.routeFallbackAfterRefusal == 0)
        #expect(t.inputTokens == 100 * t.extractionCalls && t.cachedInputTokens == 10 * t.extractionCalls)
        #expect(t.outputTokens == 20 * t.extractionCalls && t.modelSeconds == 0.5 * Double(t.extractionCalls))
        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil,
                                    createdAt: Mailbox.now)
        #expect(try MailScanReport.decode(MailScanReport.encoder().encode(report)).timings == t)
        // Each message read in full names its route; the reads per priority add up to all reads.
        #expect(report.messages.filter { $0.outcome == .read }.allSatisfy { $0.route == "model" })
        let shares = try #require(t.byPriority)
        #expect(shares.values.reduce(0) { $0 + $1.reads } == t.extractionCalls)
        #expect(shares.values.reduce(0) { $0 + ($1.modelCalls ?? 0) } == t.extractionCalls)
        // The stub's body is as long as the id; every extraction here (a failed one too) takes the model route.
        let bodies = report.messages.filter { $0.extractSeconds != nil }.reduce(0) { $0 + $1.id.count }
        #expect(t.modelCalledBodyCharacters == bodies && t.modelRouteBodyCharacters == bodies)
    }

    @Test func sourcesWithoutCountersLeaveTheFieldsEmpty() async throws {
        let scan = try await Self.run(Self.mixedMailbox())
        #expect(scan.timings.routeModel == nil && scan.timings.modelSeconds == nil && scan.timings.outputTokens == nil)
    }

    // MARK: Intermediary addresses

    private static let themes = ["Garden", "Travel", "Kitchen", "Music", "Books", "Games", "Fitness", "Office", "Pets", "Cinema"]
    private static let flavours = ["Picks", "Ideas", "Offers", "Stories", "Finds", "Moments", "Specials", "Highlights", "Favourites", "Extras"]
    /// Distinct two-word names: no two subjects built from them share a pattern.
    private static func name(_ index: Int) -> String { "\(themes[index % 10]) \(flavours[index / 10 % 10])" }

    private static func scanOne(_ box: Mailbox) async throws -> MailScan {
        let scan = MailScan(scopes: [MailScan.Scope(label: "PayPal", logName: "payPal")], asOf: Mailbox.now)
        try await scan.run(using: box.source())
        return scan
    }

    @Test func intermediaryMarketingAddressIsSampledAndTheReceiptAddressReadInFull() async throws {
        let box = Mailbox()
        let news = "PayPal <news@mail.paypal.it>", service = "PayPal <service@paypal.it>"
        for index in 0..<70 {
            box.add("news\(index)", from: news, "\(Self.name(index)) chosen for you this week", monthsAgo: index / 3, daysAgo: index % 3,
                    ("PayPal", .other, nil, nil))
        }
        for index in 0..<40 {
            box.add("receipt\(index)", from: service, "Receipt for your payment to \(Self.name(index))", monthsAgo: index / 2,
                    daysAgo: 1 + index % 2, (Self.name(index), .charge, "4.99", nil))
        }
        box.pages = [[(0..<70).map { "news\($0)" } + (0..<40).map { "receipt\($0)" }]]
        let scan = try await Self.scanOne(box)
        #expect(scan.phase == .finished)
        let newsReads = (0..<70).filter { box.messageCalls["news\($0)"] != nil }.count
        #expect(newsReads <= 6)
        #expect((0..<40).allSatisfy { box.messageCalls["receipt\($0)"] == 1 })
        #expect(scan.addressStates["news@mail.paypal.it"] == .nothingFound)
        #expect(scan.addressStates["service@paypal.it"] == .transactional)
        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil,
                                    createdAt: Mailbox.now)
        #expect(report.messages.filter { $0.id.hasPrefix("news") && $0.outcome == .unreadNothingInferred }.count == 70 - newsReads)
        #expect(Set(report.clusters.compactMap(\.address)) == ["nothingFound", "transactional"])
        #expect(try MailScanReport.decode(MailScanReport.encoder().encode(report)) == report)
    }

    @Test func intermediaryAddressTurnsTransactionalWhenALaterSampledReadFindsBilling() async throws {
        let box = Mailbox()
        let alerts = "PayPal <alerts@paypal.it>"
        // Newest first: a notice that yields nothing, then receipts each naming another merchant.
        box.add("a0", from: alerts, "Updates to our user agreement", monthsAgo: 0, daysAgo: 1, ("PayPal", .other, nil, nil))
        for index in 1..<12 {
            box.add("a\(index)", from: alerts, "You paid \(Self.name(index))", monthsAgo: index, (Self.name(index), .charge, "7.00", nil))
        }
        box.pages = [[(0..<12).map { "a\($0)" }]]
        let scan = try await Self.scanOne(box)
        #expect(scan.addressStates["alerts@paypal.it"] == .transactional)
        #expect((0..<12).allSatisfy { box.messageCalls["a\($0)"] == 1 })
    }

    @Test func transactionalIntermediaryClusterIsReadBeyondTheGeneralCap() async throws {
        // One subject that names no merchant, a different merchant in every message: the sample
        // disagrees, and the second round of a proven receipt address is not stopped at 40.
        let box = Mailbox()
        let service = "PayPal <service@paypal.it>"
        for index in 0..<100 {
            box.add("auto\(index)", from: service, "You sent an automatic payment", monthsAgo: index / 8, daysAgo: index % 8,
                    (Self.name(index), .charge, "3.00", nil))
        }
        box.pages = [[(0..<100).map { "auto\($0)" }]]
        let scan = try await Self.scanOne(box)
        #expect(scan.clusters.count == 1)
        #expect(box.messageCalls.count == 100 && box.messageCalls.values.allSatisfy { $0 == 1 })
        #expect(scan.clusterRounds[0]?.count == 2)
        // Under the general cap the same cluster stops at its sample plus 40.
        let sample = MailTriage.sample(scan.clusters[0])
        let sampled = Dictionary(uniqueKeysWithValues: sample.map { ($0.id, scan.read[$0.id] ?? []) })
        guard case .readMore(let more) = MailTriage.resolve(scan.clusters[0], read: sampled) else {
            Issue.record("Expected readMore"); return
        }
        #expect(sample.count + more.count == 45)
    }

    @Test func interruptedProbeResumesWithoutRereading() async throws {
        let box = Mailbox()
        for index in 0..<30 {
            box.add("n\(index)", from: "PayPal <news@mail.paypal.it>", "\(Self.name(index)) chosen for you", monthsAgo: index,
                    ("PayPal", .other, nil, nil))
        }
        box.pages = [[(0..<30).map { "n\($0)" }]]
        box.failMessage = 3
        let scan = MailScan(scopes: [MailScan.Scope(label: "PayPal", logName: "payPal")], asOf: Mailbox.now)
        await #expect(throws: URLError.self) { try await scan.run(using: box.source()) }
        try await scan.run(using: box.source())
        #expect(scan.phase == .finished && scan.addressStates["news@mail.paypal.it"] == .nothingFound)
        #expect(box.messageCalls.values.allSatisfy { $0 == 1 } && scan.fullReads <= 6)
    }

    // MARK: Receipts among notices

    /// 80 notices without billing wording from the receipt address, oldest about 20 months ago.
    private static func addNotices(_ box: Mailbox, from sender: String) {
        for index in 0..<80 {
            box.add("notice\(index)", from: sender, index.isMultiple(of: 2) ? "Nuovo accesso al tuo conto" : "Aggiornamento delle condizioni",
                    monthsAgo: index / 4, daysAgo: 1 + index % 4, ("PayPal", .other, nil, nil))
        }
    }

    private static func reads(_ box: Mailbox, _ prefix: String) -> Int {
        box.messageCalls.keys.filter { $0.hasPrefix(prefix) }.count
    }

    @Test func receiptsAmongManyNoticesAreFoundThroughTheirWording() async throws {
        let box = Mailbox()
        let service = "PayPal <service@paypal.it>"
        Self.addNotices(box, from: service)
        for index in 0..<8 {
            box.add("receipt\(index)", from: service, "Ricevuta del tuo pagamento a favore di \(Self.name(index))",
                    monthsAgo: index * 5, daysAgo: 20, (Self.name(index), .charge, "6.00", nil))
        }
        box.pages = [[(0..<80).map { "notice\($0)" } + (0..<8).map { "receipt\($0)" }]]
        let scan = try await Self.scanOne(box)
        #expect(scan.addressStates["service@paypal.it"] == .transactional)
        #expect((0..<8).allSatisfy { scan.read["receipt\($0)"]?.isEmpty == false })
        let notices = Self.reads(box, "notice")
        print("Receipts among notices: \(Self.reads(box, "receipt")) of 8 receipts read, \(notices) of 80 notices read")
        // Two notice clusters, each sampled once the address is transactional.
        #expect(notices <= 2 * MailTriage.newestSampled + 6)
    }

    @Test(arguments: [false, true])
    func receiptsBehindNewerWordedNoticesAreFoundByTheClusterCheck(_ olderNotice: Bool) async throws {
        let box = Mailbox()
        let service = "PayPal <service@paypal.it>"
        Self.addNotices(box, from: service)
        for index in 0..<8 {
            box.add("receipt\(index)", from: service, "Ricevuta del tuo pagamento automatico", monthsAgo: 6 + index * 3, daysAgo: 20,
                    (Self.name(index), .charge, "6.00", nil))
        }
        // Billing-worded but no receipt, all newer than every receipt; with `olderNotice` one is
        // also the oldest, so the worded sample misses every receipt and only the cluster check finds them.
        for index in 0..<30 {
            box.add("card\(index)", from: service, "Aggiorna il tuo metodo di pagamento", monthsAgo: index / 6, daysAgo: 10 + index % 6,
                    ("PayPal", .other, nil, nil))
        }
        var ids = (0..<80).map { "notice\($0)" } + (0..<8).map { "receipt\($0)" } + (0..<30).map { "card\($0)" }
        if olderNotice {
            box.add("cardold", from: service, "Aggiorna il tuo metodo di pagamento", monthsAgo: 40, ("PayPal", .other, nil, nil))
            ids.append("cardold")
        }
        box.pages = [[ids]]
        let scan = try await Self.scanOne(box)
        #expect(scan.addressStates["service@paypal.it"] == .transactional)
        #expect((0..<8).allSatisfy { scan.read["receipt\($0)"]?.isEmpty == false })
        print("Receipts behind worded notices (older notice: \(olderNotice)): \(Self.reads(box, "receipt")) of 8 receipts, \(Self.reads(box, "card")) of \(olderNotice ? 31 : 30) worded notices, \(Self.reads(box, "notice")) of 80 notices read")
    }

    @Test func marketingAddressWithSomeBillingWordingIsGivenUpAfterTheClusterCheck() async throws {
        let box = Mailbox()
        let news = "PayPal <news@mail.paypal.it>"
        var ids = [String]()
        for index in 0..<19 {
            box.add("worded\(index)", from: news, "Ricevuta speciale: \(Self.themes[index % 10])", monthsAgo: index, daysAgo: 3,
                    ("PayPal", .other, nil, nil))
            ids.append("worded\(index)")
        }
        for index in 0..<51 {
            box.add("plain\(index)", from: news, "\(Self.name(index)) chosen for you", monthsAgo: index / 2, daysAgo: 5 + index % 2,
                    ("PayPal", .other, nil, nil))
            ids.append("plain\(index)")
        }
        box.pages = [[ids]]
        let scan = try await Self.scanOne(box)
        #expect(scan.addressStates["news@mail.paypal.it"] == .nothingFound)
        print("Marketing address with billing wording: \(scan.fullReads) of 70 read")
        #expect(scan.fullReads <= 14)
        #expect(scan.fullReads == MailTriage.probeReads(scan.clusters.flatMap(\.headers)))
    }

    // MARK: Completion pass

    /// A monthly series of `count` receipts from one sender with one subject, newest first.
    private static func series(_ box: Mailbox, _ prefix: String, _ brand: String, count: Int, amount: String = "6.99") -> [String] {
        let sender = "\(brand) <billing@\(brand.lowercased()).test>"
        let ids = (0..<count).map { "\(prefix)\($0)" }
        for (month, id) in ids.enumerated() {
            box.add(id, from: sender, "Your \(brand) receipt", monthsAgo: month, (brand, .charge, amount, .monthly))
        }
        return ids
    }

    @Test func aSuggestedSeriesIsReadCompletely() async throws {
        let box = Mailbox()
        let ids = Self.series(box, "lumen", "Lumenbox", count: 16)
        box.pages = [[ids]]
        let tally = Tally()
        let scan = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        scan.onUpdate = { scan, _ in tally.statuses.insert(scan.status) }
        try await scan.run(using: box.source())
        #expect(scan.phase == .finished)
        #expect(scan.clusterRounds[0]?.first?.count == 4)
        #expect(ids.allSatisfy { box.messageCalls[$0] == 1 && box.extractCalls[$0] == 1 })
        let plan = try #require(scan.result.candidates.first)
        #expect(plan.evidence.count == 16 && plan.evidence.allSatisfy { $0.certainty == .stated })
        #expect(scan.inferredMessages == 0 && scan.completion?.count == 12 && scan.completionSuggestions == 1)
        #expect(scan.plannedReads >= 16)
        #expect(tally.statuses.contains("Completing payment history 1 of 12…") && tally.statuses.contains("Completing payment history 12 of 12…"))
        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil,
                                    createdAt: Mailbox.now)
        #expect(report.messages.filter { $0.outcome == .readInCompletion }.count == 12)
        #expect(report.messages.filter { $0.outcome == .read }.count == 4)
        #expect(report.counts.completionPlanned == 12 && report.counts.completionReads == 12 && report.counts.completionSuggestions == 1)
        #expect(report.timings.completionSeconds != nil)
        #expect(try MailScanReport.decode(MailScanReport.encoder().encode(report)) == report)
    }

    @Test func aDismissedMerchantsInferredMailIsNotRead() async throws {
        // A series that stopped long ago is dismissed as ended: its inferred receipts stay unread.
        let box = Mailbox()
        let sender = "Pinewood <billing@pinewood.test>"
        let ids = (0..<12).map { "old\($0)" }
        for (index, id) in ids.enumerated() {
            box.add(id, from: sender, "Pinewood payment confirmation", monthsAgo: 30 + index, ("Pinewood", .charge, "12.00", .monthly))
        }
        box.pages = [[ids]]
        let scan = try await Self.scanOne(box)
        #expect(scan.result.candidates.isEmpty && scan.result.dismissed.map(\.merchant.name) == ["Pinewood"])
        #expect(scan.completion == [] && scan.completionSuggestions == 0)
        #expect(box.messageCalls.count == MailTriage.sample(scan.clusters[0]).count && scan.inferredMessages == 12 - box.messageCalls.count)
    }

    @Test func aLongSeriesIsReadUpToTheCapKeepingItsEarliestMessages() async throws {
        let box = Mailbox()
        let ids = Self.series(box, "long", "Orbitly", count: 80)
        box.pages = [[ids]]
        let scan = try await Self.scanOne(box)
        let sampled = Set(MailTriage.sample(scan.clusters[0]).map(\.id))
        let inferred = ids.filter { !sampled.contains($0) }
        let completion = try #require(scan.completion)
        #expect(completion.count == MailScan.completionCapPerSuggestion)
        // Oldest first: the earliest two unread and the latest rest.
        let oldestFirst = inferred.reversed().map { $0 }
        #expect(Array(completion.prefix(2)) == Array(oldestFirst.prefix(2)))
        #expect(Set(completion.dropFirst(2)) == Set(oldestFirst.suffix(MailScan.completionCapPerSuggestion - 2)))
        #expect(box.messageCalls.count == sampled.count + MailScan.completionCapPerSuggestion)
        #expect(scan.inferredMessages == inferred.count - MailScan.completionCapPerSuggestion)
        #expect(box.messageCalls["long79"] == 1)
    }

    @Test func theCompletionReadWinsAndOnlyAFailedReadKeepsTheInferredEvidence() async throws {
        let box = Mailbox()
        let ids = Self.series(box, "lumen", "Lumenbox", count: 16)
        let sender = "Lumenbox <billing@lumenbox.test>"
        box.failExtract = ["lumen4"]
        // Read in full: nothing billing at all; a marketing note (evidence of kind other); a refund; a failed payment.
        box.add("lumen5", from: sender, "Your Lumenbox receipt", monthsAgo: 5, ("Lumenbox", .other, nil, nil))
        box.add("lumen6", from: sender, "Your Lumenbox receipt", monthsAgo: 6, ("Lumenbox", .other, nil, nil))
        box.keepOther = ["lumen6"]
        box.add("lumen9", from: sender, "Your Lumenbox receipt", monthsAgo: 9, ("Lumenbox", .refund, "6.99", nil))
        box.add("lumen11", from: sender, "Your Lumenbox receipt", monthsAgo: 11, ("Lumenbox", .paymentFailed, "6.99", nil))
        box.pages = [[ids]]
        let scan = try await Self.scanOne(box)
        let sampled = Set(MailTriage.sample(scan.clusters[0]).map(\.id))
        #expect(sampled.isDisjoint(with: ["lumen4", "lumen5", "lumen6", "lumen7", "lumen9", "lumen11"]))
        #expect(scan.failed == ["lumen4"] && scan.read["lumen5"]?.isEmpty == true && scan.read["lumen6"]?.map(\.kind) == [.other])
        // Only the failed read is still an assumed charge; every read message says what the read found.
        #expect(scan.evidence.filter { $0.certainty == .inferred }.map(\.messageID) == ["lumen4"])
        let byMessage = Dictionary(grouping: scan.evidence, by: \.messageID)
        #expect(byMessage["lumen5"] == nil && byMessage["lumen6"]?.map(\.kind) == [.other])
        #expect(byMessage["lumen9"]?.map(\.kind) == [.refund] && byMessage["lumen11"]?.map(\.kind) == [.paymentFailed])
        #expect(scan.inferredMessages == 1)
        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil,
                                    createdAt: Mailbox.now)
        let messages = Dictionary(uniqueKeysWithValues: report.messages.map { ($0.id, $0) })
        #expect(messages["lumen4"]?.completionPass == "failed" && messages["lumen4"]?.outcome == .inferred)
        #expect(messages["lumen5"]?.completionPass == "readNothing" && messages["lumen5"]?.outcome == .readInCompletion)
        #expect(messages["lumen5"]?.evidenceCount == 0 && messages["lumen7"]?.completionPass == "read")
    }

    @Test func stoppingDuringTheCompletionPassKeepsTheFirstResultAndResumeContinues() async throws {
        let reference = Mailbox()
        _ = Self.series(reference, "lumen", "Lumenbox", count: 16)
        reference.pages = [[(0..<16).map { "lumen\($0)" }]]
        let finished = try await Self.scanOne(reference)

        let box = Mailbox()
        let ids = Self.series(box, "lumen", "Lumenbox", count: 16)
        box.pages = [[ids]]
        let scan = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        let source = box.source()
        let task = Task { try await scan.run(using: source) }
        // The fifth sampled read is the last of the first pass; stop at the eighth extraction.
        box.beforeExtract = { if $0 == 8 { task.cancel() } }
        let first = await task.result
        #expect(throws: CancellationError.self) { try first.get() }
        #expect(scan.phase == .messages && scan.completion?.count == 12)
        let firstPass = try #require(scan.result.candidates.first)
        scan.publishNow()
        // The first-pass result stands: four stated receipts and twelve inferred.
        #expect(scan.result.candidates.first?.evidence.filter { $0.certainty == .inferred }.count == 12)
        #expect(firstPass.evidence.filter { $0.certainty == .inferred }.count == 12)
        #expect(scan.status.hasPrefix("Completing payment history "))
        let attempted = scan.completionAttempted
        #expect(attempted > 0 && attempted < 12)

        box.beforeExtract = nil
        try await scan.run(using: box.source())
        #expect(scan.phase == .finished && scan.prefetched.isEmpty)
        #expect(ids.allSatisfy { box.messageCalls[$0] == 1 && box.extractCalls[$0] == 1 })
        #expect(scan.evidence.map(\.id) == finished.evidence.map(\.id))
        #expect(scan.result.candidates.first?.evidence.allSatisfy { $0.certainty == .stated } == true)
    }

    // MARK: Dive into older mail

    /// 13 monthly receipts in the listing window; the sender's older mail holds `olderReceipts`
    /// more of the series (months 13…) and four newsletters.
    private static func diveMailbox(olderReceipts: Int, every: (Int) -> (months: Int, days: Int) = { ($0, 2) }) -> Mailbox {
        let box = Mailbox()
        let sender = "Lumenbox <billing@lumenbox.test>"
        let ids = (0..<13).map { "lumen\($0)" }
        for (month, id) in ids.enumerated() {
            box.add(id, from: sender, "Your Lumenbox receipt", monthsAgo: month, ("Lumenbox", .charge, "6.99", .monthly))
        }
        for index in 0..<olderReceipts {
            let step = every(index)
            box.add("older\(index)", from: sender, "Your Lumenbox receipt", monthsAgo: 13 + step.months, daysAgo: step.days,
                    ("Lumenbox", .charge, "5.99", .monthly))
        }
        for index in 0..<4 {
            box.add("letter\(index)", from: sender, "Lumenbox stories: \(Self.themes[index]) picks", monthsAgo: 14 + index * 2,
                    ("Lumenbox", .other, nil, nil))
        }
        box.pages = [[ids]]
        return box
    }

    @Test func aSuggestionsSeriesIsFollowedIntoOlderMail() async throws {
        let box = Self.diveMailbox(olderReceipts: 9)
        let tally = Tally()
        let scan = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        scan.onUpdate = { scan, _ in tally.statuses.insert(scan.status) }
        try await scan.run(using: box.source())
        let dive = try #require(scan.dives?.first)
        #expect(scan.dives?.count == 1 && box.olderCalls == ["billing@lumenbox.test|-"])
        #expect(dive.listed.count == 13 && dive.kept == (0..<9).reversed().map { "older\($0)" } && !dive.listCapReached)
        #expect((0..<4).allSatisfy { box.messageCalls["letter\($0)"] == nil && box.headerCalls["letter\($0)"] == 1 })
        let plan = try #require(scan.result.candidates.first)
        #expect(plan.evidence.count == 22 && plan.evidence.allSatisfy { $0.certainty == .stated })
        #expect(plan.evidence.map(\.date).min() == box.mail["older8"]?.header.date)
        #expect(plan.evidence.sorted { $0.date < $1.date }.first?.messageID == "older8")
        #expect(tally.statuses.contains("Looking further back for 1 subscription…"))
        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil,
                                    createdAt: Mailbox.now)
        let summary = try #require(report.dives?.first)
        #expect(summary.listed == 13 && summary.kept == 9 && summary.bound == nil && summary.done)
        #expect(summary.earliestKept == box.mail["older8"]?.header.date)
        #expect(report.counts.diveKept == 9 && report.counts.diveListed == 13 && report.counts.diveSupported == true)
        #expect(report.messages.filter { $0.foundBy == ["olderMail"] }.count == 9)
        #expect(report.timings.diveSeconds != nil)
        #expect(try MailScanReport.decode(MailScanReport.encoder().encode(report)) == report)
    }

    @Test func theDiveStopsAtItsListingCapAndKeepsTheEarliestForTheCompletionPass() async throws {
        // 230 older receipts, weekly: more than the listing cap.
        let box = Self.diveMailbox(olderReceipts: 230) { ($0 / 4, 2 + 7 * ($0 % 4)) }
        box.olderPageSize = 100
        let scan = try await Self.scanOne(box)
        let dive = try #require(scan.dives?.first)
        #expect(dive.listed.count == MailScan.diveListCap && dive.listCapReached)
        #expect(box.olderCalls.count == 3)
        let completion = try #require(scan.completion)
        #expect(completion.count == MailScan.completionCapPerSuggestion)
        #expect(completion.first == dive.kept.first)
        #expect(box.messageCalls[dive.kept[0]] == 1)
    }

    @Test func theDiveLooksBackAtMostFiveYears() async throws {
        // Receipts for 78 more months; five years before the earliest known one is month 72.
        let box = Self.diveMailbox(olderReceipts: 78)
        let scan = try await Self.scanOne(box)
        let dive = try #require(scan.dives?.first)
        #expect(dive.kept.count == 60 && dive.kept.first == "older59")
        #expect(dive.reachedYears(scan.headers.mapValues(\.date)))
        #expect(box.headerCalls["older60"] == nil)
    }

    @Test func noDiveForADismissedMerchantOrASourceThatCannotListBySender() async throws {
        let box = Mailbox()
        let ids = (0..<12).map { "old\($0)" }
        for (index, id) in ids.enumerated() {
            box.add(id, from: "Pinewood <billing@pinewood.test>", "Pinewood payment confirmation", monthsAgo: 30 + index,
                    ("Pinewood", .charge, "12.00", .monthly))
        }
        box.pages = [[ids]]
        let scan = try await Self.scanOne(box)
        #expect(scan.dives?.isEmpty == true && box.olderCalls.isEmpty)

        let apple = Self.diveMailbox(olderReceipts: 9)
        apple.canListOlder = false
        let appleScan = try await Self.scanOne(apple)
        #expect(appleScan.dives?.isEmpty == true && !appleScan.diveSupported)
        #expect(appleScan.result.candidates.first?.evidence.count == 13)
    }

    @Test func stoppingDuringTheDiveKeepsTheFirstResultAndResumeContinues() async throws {
        let reference = try await Self.scanOne(Self.diveMailbox(olderReceipts: 9))
        let box = Self.diveMailbox(olderReceipts: 9)
        box.olderPageSize = 4
        let scan = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        let source = box.source()
        let task = Task { try await scan.run(using: source) }
        box.beforeListOlder = { if $0 == 2 { task.cancel() } }
        let first = await task.result
        #expect(throws: CancellationError.self) { try first.get() }
        #expect(scan.phase == .messages && scan.dives?.first?.done == false && scan.completion == nil)
        scan.publishNow()
        #expect(scan.result.candidates.first?.evidence.count == 13)
        #expect(scan.status == "Looking further back for 1 subscription…")
        box.beforeListOlder = nil
        try await scan.run(using: box.source())
        #expect(scan.phase == .finished)
        // Each page is asked for once; every header and message is read once.
        #expect(Set(box.olderCalls).count == box.olderCalls.count && box.olderCalls.count == 4)
        #expect(box.headerCalls.values.allSatisfy { $0 == 1 } && box.messageCalls.values.allSatisfy { $0 == 1 })
        #expect(scan.evidence.map(\.id) == reference.evidence.map(\.id))
        #expect(scan.result.candidates.first?.evidence.count == 22)
    }

    /// The Lumenbox series of `diveMailbox` and a second one, Pinewood, with five older receipts.
    private static func twoDiveMailbox() -> Mailbox {
        let box = Self.diveMailbox(olderReceipts: 9)
        let sender = "Pinewood <billing@pinewood.test>"
        for month in 0..<13 {
            box.add("pine\(month)", from: sender, "Pinewood payment confirmation", monthsAgo: month, daysAgo: 5,
                    ("Pinewood", .charge, "12.00", .monthly))
        }
        for index in 0..<5 {
            box.add("pineold\(index)", from: sender, "Pinewood payment confirmation", monthsAgo: 13 + index, daysAgo: 5,
                    ("Pinewood", .charge, "11.00", .monthly))
        }
        box.pages = [[(0..<13).map { "lumen\($0)" } + (0..<13).map { "pine\($0)" }]]
        return box
    }

    @Test func aFailedOlderListingEndsOnlyItsDive() async throws {
        let box = Self.twoDiveMailbox()
        box.failOlder["billing@lumenbox.test"] = Missing()
        let scan = try await Self.scanOne(box)
        #expect(scan.phase == .finished)
        let dives = try #require(scan.dives)
        try #require(dives.count == 2)
        let lumen = try #require(dives.first { $0.merchant == "Lumenbox" })
        let pine = try #require(dives.first { $0.merchant == "Pinewood" })
        #expect(lumen.done && lumen.kept.isEmpty && lumen.failure != nil)
        #expect(pine.done && pine.kept.count == 5 && pine.failure == nil)
        #expect(box.olderCalls.contains("billing@pinewood.test|-"))
        // Both suggestions are there; only the dive that worked added older mail.
        let lumenPlan = try #require(scan.result.candidates.first { $0.merchant.name == "Lumenbox" })
        let pinePlan = try #require(scan.result.candidates.first { $0.merchant.name == "Pinewood" })
        #expect(lumenPlan.evidence.count == 13)
        #expect(pinePlan.evidence.count == 18)
        #expect(!(0..<9).contains { scan.dived.contains("older\($0)") })

        let report = MailScanReport(scan: scan, source: "test", outcome: "complete", quotaUnits: nil, modelAvailable: nil,
                                    createdAt: Mailbox.now)
        let failed = try #require(report.dives?.first { $0.merchant == "Lumenbox" })
        #expect(failed.done && failed.kept == 0 && failed.failure == MailScan.diveFailureReason(Missing()))
        #expect(report.dives?.first { $0.merchant == "Pinewood" }?.failure == nil)
        #expect(try MailScanReport.decode(MailScanReport.encoder().encode(report)) == report)
    }

    @Test func aScanStoppingErrorWhileListingOlderMailStillStopsTheScan() async throws {
        let box = Self.twoDiveMailbox()
        box.failOlder["billing@lumenbox.test"] = URLError(.notConnectedToInternet)
        let scan = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        await #expect(throws: URLError.self) { try await scan.run(using: box.source()) }
        #expect(scan.phase == .messages && scan.dives?.contains { $0.done } == false)

        // Resumed once the error is gone, the scan completes with both dives.
        box.failOlder = [:]
        try await scan.run(using: box.source())
        #expect(scan.phase == .finished && scan.dives?.allSatisfy { $0.done && $0.failure == nil } == true)
    }

    @Test func cancellationWhileListingOlderMailStillStopsTheScan() async throws {
        // Cancelled while a listing fails with an error that would otherwise only end the dive.
        let box = Self.twoDiveMailbox()
        box.everyErrorIsMessageLevel = true
        box.failOlder["billing@lumenbox.test"] = URLError(.timedOut)
        box.failOlder["billing@pinewood.test"] = URLError(.timedOut)
        let scan = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        let source = box.source()
        let task = Task { try await scan.run(using: source) }
        box.beforeListOlder = { if $0 == 1 { task.cancel() } }
        let result = await task.result
        #expect(throws: (any Error).self) { try result.get() }
        #expect(scan.phase == .messages && scan.dives?.contains { $0.done } == false)

        // A listing that itself throws CancellationError is never taken for a skippable failure.
        let other = Self.twoDiveMailbox()
        other.everyErrorIsMessageLevel = true
        other.failOlder["billing@lumenbox.test"] = CancellationError()
        let stopped = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        await #expect(throws: CancellationError.self) { try await stopped.run(using: other.source()) }
        #expect(stopped.phase == .messages)
    }

    @Test func olderPlaceholdersDoNotCarryTheCurrentPlan() async throws {
        // Every read in-window receipt names Plan B; 60 older receipts were Plan A. Beyond the cap
        // of 48 some older ones stay unread, and their placeholders name no plan.
        let box = Self.diveMailbox(olderReceipts: 60)
        for month in 0..<13 { box.products["lumen\(month)"] = "Plan B" }
        for index in 0..<60 { box.products["older\(index)"] = "Plan A" }
        let scan = try await Self.scanOne(box)
        let dive = try #require(scan.dives?.first)
        #expect(dive.kept.count == 60)
        let unread = scan.evidence.filter { $0.certainty == .inferred }
        #expect(!unread.isEmpty && unread.contains { $0.messageID.hasPrefix("older") })
        #expect(unread.allSatisfy { $0.product != "Plan B" && $0.amount == nil })
        #expect(unread.filter { $0.messageID.hasPrefix("older") }.allSatisfy { $0.product == nil && $0.kind == .charge })
    }

    @Test func eachClusterOfASuggestionIsFollowedBackFromItsOwnStart() async throws {
        // Receipts start in the window at month 12; renewal reminders from the same sender are
        // listed only from month 4, though the sender wrote more of them (months 5…8, unmatched by
        // any search) and older ones. A second sender's invoices start at month 2.
        let box = Self.diveMailbox(olderReceipts: 3)
        let sender = "Lumenbox <billing@lumenbox.test>"
        for month in 0...4 {
            box.add("remind\(month)", from: sender, "Your Lumenbox plan renews soon", monthsAgo: month, daysAgo: 9,
                    ("Lumenbox", .upcomingCharge, "6.99", .monthly))
        }
        for month in 5...8 {
            box.add("remindgap\(month)", from: sender, "Your Lumenbox plan renews soon", monthsAgo: month, daysAgo: 9,
                    ("Lumenbox", .upcomingCharge, "6.99", .monthly))
        }
        let invoices = "Lumenbox Invoices <invoices@lumenbox.test>"
        for month in 0...2 {
            box.add("invoice\(month)", from: invoices, "Lumenbox invoice", monthsAgo: month, daysAgo: 12,
                    ("Lumenbox", .upcomingCharge, "6.99", .monthly))
        }
        box.add("invoiceold", from: invoices, "Lumenbox invoice", monthsAgo: 3, daysAgo: 12, ("Lumenbox", .upcomingCharge, "6.99", .monthly))
        box.pages = [[(0..<13).map { "lumen\($0)" } + (0...4).map { "remind\($0)" } + (0...2).map { "invoice\($0)" }]]
        let scan = try await Self.scanOne(box)
        let dive = try #require(scan.dives?.first)
        #expect(scan.dives?.count == 1 && Set(dive.senders) == ["billing@lumenbox.test", "invoices@lumenbox.test"])
        // One listing per sender, each ending at the latest of its own clusters' starts.
        #expect(box.olderCalls.count == 2)
        let ends = Dictionary(uniqueKeysWithValues: zip(dive.senders, dive.periods.map(\.end)))
        #expect(ends["billing@lumenbox.test"] == box.mail["remind4"]?.header.date)
        #expect(ends["invoices@lumenbox.test"] == box.mail["invoice2"]?.header.date)
        // The reminders between the two clusters' starts, the older receipts and the older invoice
        // are each listed once and kept; nothing known is listed again.
        #expect(Set(dive.kept) == Set((5...8).map { "remindgap\($0)" } + (0..<3).map { "older\($0)" } + ["invoiceold"]))
        #expect(dive.listed.count == Set(dive.listed).count)
        #expect(box.headerCalls.values.allSatisfy { $0 == 1 } && box.messageCalls.values.allSatisfy { $0 == 1 })
    }

    @Test func diveKeywordsExtractSharedInvariantTokensAndDeduplicateNearUpcomingReminders() async throws {
        let cluster = MailTriage.Cluster(key: "k", headers: [
            Header(id: "1", sender: "Acme <billing@acme.test>", subject: "Your Acme Invoice #1042 for March", date: Mailbox.now, snippet: ""),
            Header(id: "2", sender: "Acme <billing@acme.test>", subject: "Your Acme Invoice #1043 for April", date: Mailbox.now, snippet: "")
        ])
        let keywords = MailScan.diveSubjectKeywords(for: cluster.headers)
        #expect(keywords.contains("invoice") && !keywords.contains("your") && !keywords.contains("for"))

        // Accented French subjects prefer ASCII-safe invariant tokens (and never emit stripped ASCII like "effectue").
        let french = [Header(id: "f1", sender: "Club <info@club.test>", subject: "Votre paiement a bien été effectué !", date: Mailbox.now, snippet: "")]
        let frenchKeywords = MailScan.diveSubjectKeywords(for: french)
        #expect(frenchKeywords.contains("paiement") && !frenchKeywords.contains("effectue"))

        // Duplicate upcoming-charge reminders spaced 3 days apart collapse in the completion queue.
        let box = Mailbox()
        let sender = "InsureCo <renewals@insureco.test>"
        box.add("r0", from: sender, "Your yearly policy renewal reminder", monthsAgo: 0, daysAgo: 2, ("InsureCo", .upcomingCharge, "180.00", .yearly))
        box.add("r1", from: sender, "Your yearly policy renewal reminder", monthsAgo: 0, daysAgo: 5, ("InsureCo", .upcomingCharge, "180.00", .yearly))
        box.add("r2", from: sender, "Your yearly policy renewal reminder", monthsAgo: 0, daysAgo: 8, ("InsureCo", .upcomingCharge, "180.00", .yearly))
        box.add("r3", from: sender, "Your yearly policy renewal reminder", monthsAgo: 12, daysAgo: 2, ("InsureCo", .upcomingCharge, "180.00", .yearly))
        box.add("r4", from: sender, "Your yearly policy renewal reminder", monthsAgo: 12, daysAgo: 5, ("InsureCo", .upcomingCharge, "180.00", .yearly))
        box.add("r5", from: sender, "Your yearly policy renewal reminder", monthsAgo: 24, daysAgo: 2, ("InsureCo", .upcomingCharge, "180.00", .yearly))
        box.pages = [[["r0", "r1", "r2", "r3", "r4", "r5"]]]
        let scan = try await Self.scanOne(box)
        // Sample reads r0, r1, r5 (3); oldest-first completion keeps r4 (month 12) and skips r3 (3 days later) and r2 (3 days from r1).
        #expect(scan.completion == ["r4"])
    }

    @Test func triageUsesSiblingFastPathAndBatchedFetchIsolatesFailures() async throws {
        let box = Mailbox()
        let sender = "CloudHost <billing@cloudhost.test>"
        for month in 0..<5 {
            box.add("c\(month)", from: sender, "Your monthly CloudHost receipt", monthsAgo: month, daysAgo: 2,
                    ("CloudHost", .charge, "19.99", .monthly))
        }
        box.add("missing", from: "Other <hello@other.test>", "One-off receipt", monthsAgo: 1, daysAgo: 3,
                ("Other", .charge, "5.00", nil))
        box.pages = [[["c0", "c1", "c2", "c3", "c4", "missing"]]]

        var source = box.source()
        var fullExtracts = [String]()
        var fastExtracts = [String]()
        var batchCalls = 0
        let baseMessage = source.message
        let baseExtract = source.extract
        source.extract = { message, date, id in
            fullExtracts.append(id)
            return try await baseExtract(message, date, id)
        }
        source.extractCompletion = { message, date, id, _ in
            fastExtracts.append(id)
            return try await baseExtract(message, date, id)
        }
        source.fetchMessages = { requests in
            batchCalls += 1
            var out = [String: Result<(BillingMessage, Date), Error>]()
            for req in requests {
                if req.id == "missing" {
                    out[req.id] = .failure(Missing())
                } else {
                    out[req.id] = .success(try await baseMessage(req.id, req.readAllPDFs))
                }
            }
            return out
        }

        let scan = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        try await scan.run(using: source)
        #expect(scan.phase == .finished)
        // c0 (newest) ran full extract; sibling sample reads (c1, c4) + completion siblings (c2, c3) used the fast path.
        #expect(fullExtracts == ["c0"])
        #expect(Set(fastExtracts) == ["c1", "c2", "c3", "c4"])
        // Message-level failure on "missing" was skipped cleanly without aborting the batch.
        #expect(scan.skipped == 1 && scan.failureReasons["missing"] != nil)
        #expect(batchCalls >= 1 && batchCalls <= 3)
        #expect(scan.pendingBatchFetch == nil)
        #expect(scan.result.candidates.count == 1 && scan.result.candidates[0].merchant.name == "CloudHost")
    }

    @Test func oneOffClusterRoutesThroughExtractOneOffHook() async throws {
        let box = Mailbox()
        box.add("r0", from: "SubCo <billing@subco.test>", "Monthly receipt", monthsAgo: 0, daysAgo: 2,
                ("SubCo", .charge, "9.99", .monthly))
        box.add("r1", from: "SubCo <billing@subco.test>", "Monthly receipt", monthsAgo: 1, daysAgo: 2,
                ("SubCo", .charge, "9.99", .monthly))
        box.add("solo", from: "Bakery <shop@bakery.test>", "Receipt", monthsAgo: 1, daysAgo: 4,
                ("Bakery", .charge, "12.00", nil))
        box.pages = [[["r0", "r1", "solo"]]]

        var source = box.source()
        var oneOffIDs = [String]()
        let baseExtract = source.extract
        source.extractOneOff = { message, date, id, _ in
            oneOffIDs.append(id)
            return try await baseExtract(message, date, id)
        }
        let scan = MailScan(scopes: [MailScan.Scope(label: "Billing", logName: "billing")], asOf: Mailbox.now)
        try await scan.run(using: source)
        #expect(scan.phase == .finished)
        #expect(oneOffIDs == ["solo"])
    }
}
