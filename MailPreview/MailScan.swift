import Foundation
import FoundationModels
import OSLog

/// One mail scan: list message ids per search scope → read each header → cluster the headers
/// (`MailTriage`) and order the clusters by how likely they are to be a subscription → read a
/// sample of each cluster in full and extract its evidence → infer the unread rest → decide
/// subscriptions over all evidence (`SubscriptionLedger`).
///
/// The object is the scan's whole resumable state. Every step commits only after it succeeded,
/// so running it again after an interruption continues where it stopped and never repeats a
/// read it already has. Mail access, extraction and links sit behind `Source`, which Apple Mail
/// implements and tests stub.
///
/// Phases, in order (each resumes from its own cursor):
/// - `listing`: `scopeIndex` and `pageToken`. A scope whose first page looks implausible is skipped.
/// - `headers`: `headerIndex` over the deduplicated ids. Ids that came with a header are not fetched.
///   At its end the mailbox owner is derived and the clusters are formed and ordered.
/// - `messages`: `clusterIndex`, plus `pending` for a round of full reads under way and `rounds`.
///   Messages fetched ahead of extraction are kept in `prefetched` until their evidence is committed.
///   When every cluster is settled, still in the `messages` phase: the first-pass result is
///   published; each suggestion's series is looked for in older mail of its senders (`dives`); the
///   completion pass reads the inferred and older messages of each suggestion (`completion`); then
///   the ledger runs once more over the completed evidence.
/// - `finished`.
@MainActor
final class MailScan {
    typealias Header = MailTriage.Header

    struct Scope: Sendable {
        /// Shown in progress text, such as "Google Play" or "November 2026".
        let label: String
        /// For the end-of-scan log and the report. Never personal: a scope kind such as "billing".
        let logName: String
        /// Enrolment mail often attaches its contract under a generic name.
        var readsAllPDFs = false
        /// Messages found only by scopes that name channels are kept only when the sender
        /// is on one of them. Nil admits any sender.
        var channels: Set<MailEvidence.Channel>? = nil
    }

    struct Page: Sendable {
        var ids: [String]
        /// Headers that came with the listing (Apple Mail). Gmail reads them separately.
        var headers: [Header] = []
        var nextToken: String? = nil
        /// A first page whose result size says the query degenerated into match-all.
        var implausible = false
        /// Messages looked at to produce this page, before any filtering.
        var examined = 0
    }

    struct Fetched: Sendable {
        let message: BillingMessage
        let date: Date
    }

    struct Source: Sendable {
        var list: @MainActor (_ scope: Int, _ pageToken: String?) async throws -> Page
        var header: @MainActor (_ id: String) async throws -> Header
        var message: @MainActor (_ id: String, _ readAllPDFs: Bool) async throws -> (BillingMessage, Date)
        var extract: @MainActor (_ message: BillingMessage, _ date: Date, _ id: String) async throws -> [MailEvidence]
        /// Optional fast-path extraction for completion-pass siblings whose series template is already known.
        var extractCompletion: (@MainActor (_ message: BillingMessage, _ date: Date, _ id: String, _ template: MailEvidence) async throws -> [MailEvidence])? = nil
        var sourceURL: @MainActor (_ id: String) -> URL?
        /// True for a fetch error that loses one message, not the scan (a deleted message).
        /// Any other fetch error stops the scan so it can resume later. Extraction errors
        /// always lose only their message.
        var isMessageLevel: @MainActor (Error) -> Bool
        /// The mailbox's own address and, when the account states one, its holder's name.
        var ownerAddress: String? = nil
        var ownerName: String? = nil
        /// Every further account a multi-account source reads into this one scan, each with its
        /// own address and holder's name. The owner is all of them together.
        var otherOwners: [Owner] = []

        /// One account's address and holder's name.
        struct Owner: Sendable, Equatable {
            var address: String?
            var name: String?
        }

        /// The accounts the scan reads, `ownerAddress` and `ownerName` first.
        var owners: [Owner] { [Owner(address: ownerAddress, name: ownerName)] + otherOwners }
        /// The process-wide extraction counters now (`MailExtraction.stats`). Nil: none kept.
        var extractionStats: @MainActor () -> MailExtraction.Stats? = { nil }
        /// One sender's mail (a plain address) within a period, for the dive into older mail of a
        /// suggestion's series. Nil: the source cannot list by sender, and no dive happens.
        var listOlder: (@MainActor (_ address: String, _ period: DateInterval, _ pageToken: String?) async throws -> Page)? = nil
        /// Optional subject-filtered variant of `listOlder` so dives don't list unrelated newsletters/alerts.
        var listOlderWithSubjects: (@MainActor (_ address: String, _ period: DateInterval, _ subjectGroups: [[String]], _ pageToken: String?) async throws -> Page)? = nil
    }

    enum Phase: String, Sendable, Codable { case listing, headers, messages, finished }

    /// Time spent on one message read in full, to find slow mail.
    struct MessageTiming: Codable, Equatable, Sendable {
        var fetchSeconds: Double?
        var extractSeconds: Double?
        /// Characters of the body handed to extraction, PDF text included.
        var bodyCharacters: Int?
        /// The `MailExtraction.Route` the extraction took, from the process-wide counters around
        /// the call ("+"-joined if it counted more than one). Nil without counters.
        var route: String?
        /// PDFs whose text was read with the message, and the characters they gave. Nil when the source does not count them.
        var pdfCount: Int?
        var pdfCharacters: Int?
    }

    /// Full reads and their extraction time for the clusters of one priority.
    struct PriorityTiming: Codable, Equatable, Sendable {
        var reads = 0
        var extractionSeconds = 0.0
        /// Nil when the source keeps no extraction counters.
        var modelSeconds: Double?
        var modelCalls: Int?
    }

    /// Wall-clock and request time of a scan, accumulated over its runs. Every field decodes
    /// as absent-tolerant, so reports written by older or newer builds still read.
    struct Timings: Codable, Equatable, Sendable {
        var listingSeconds = 0.0
        var headersSeconds = 0.0
        var messagesSeconds = 0.0
        /// Summed duration of list requests.
        var listRequestSeconds = 0.0
        /// Summed duration of header requests.
        var headerRequestSeconds = 0.0
        /// Summed duration of full-message fetches. They overlap extraction, so this can
        /// exceed the time the scan actually waited for them.
        var messageRequestSeconds = 0.0
        /// Time the messages phase sat waiting for a fetched message with nothing to extract.
        var waitingForMessagesSeconds = 0.0
        var extractionSeconds = 0.0
        var extractionCalls = 0
        /// Extraction calls routed to the on-device model: neither PayPal nor Google Play, whose
        /// parsers decide alone. Whether the model actually answered is not visible from here.
        var modelRouteExtractionCalls = 0
        /// Body characters (PDF text included) of those calls: what the model would be given.
        var modelRouteBodyCharacters = 0
        /// Body characters of the messages whose extraction actually called the model (routes
        /// model, modelRetry, fallbackAfterRefusal). Nil when the source keeps no counters.
        var modelCalledBodyCharacters: Int?
        // How extraction handled each message, one field per `MailExtraction.Route`, and the
        // cost of model calls: this scan's share of the process-wide counters. Nil in reports
        // written before they existed and when the source has no counters.
        var routeParser: Int?
        var routeNoModelOther: Int?
        var routeNoModelReceipt: Int?
        var routeModel: Int?
        var routeModelRetry: Int?
        var routeFallbackAfterRefusal: Int?
        var modelCalls: Int?
        var modelSeconds: Double?
        var inputTokens: Int?
        var cachedInputTokens: Int?
        var outputTokens: Int?
        /// Keyed by `MailTriage.Priority` name. Reads made to probe an intermediary address count
        /// under the cluster that triggered the probe. Nil in reports written before it existed.
        var byPriority: [String: PriorityTiming]?
        /// Seconds in the completion pass, summed over runs. Nil when no pass ran (and in older reports).
        var completionSeconds: Double?
        /// Seconds in the dive into older mail, summed over runs. Nil when no dive ran.
        var diveSeconds: Double?

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func double(_ key: CodingKeys) throws -> Double { try c.decodeIfPresent(Double.self, forKey: key) ?? 0 }
            func int(_ key: CodingKeys) throws -> Int { try c.decodeIfPresent(Int.self, forKey: key) ?? 0 }
            listingSeconds = try double(.listingSeconds)
            headersSeconds = try double(.headersSeconds)
            messagesSeconds = try double(.messagesSeconds)
            listRequestSeconds = try double(.listRequestSeconds)
            headerRequestSeconds = try double(.headerRequestSeconds)
            messageRequestSeconds = try double(.messageRequestSeconds)
            waitingForMessagesSeconds = try double(.waitingForMessagesSeconds)
            extractionSeconds = try double(.extractionSeconds)
            extractionCalls = try int(.extractionCalls)
            modelRouteExtractionCalls = try int(.modelRouteExtractionCalls)
            modelRouteBodyCharacters = try int(.modelRouteBodyCharacters)
            modelCalledBodyCharacters = try c.decodeIfPresent(Int.self, forKey: .modelCalledBodyCharacters)
            routeParser = try c.decodeIfPresent(Int.self, forKey: .routeParser)
            routeNoModelOther = try c.decodeIfPresent(Int.self, forKey: .routeNoModelOther)
            routeNoModelReceipt = try c.decodeIfPresent(Int.self, forKey: .routeNoModelReceipt)
            routeModel = try c.decodeIfPresent(Int.self, forKey: .routeModel)
            routeModelRetry = try c.decodeIfPresent(Int.self, forKey: .routeModelRetry)
            routeFallbackAfterRefusal = try c.decodeIfPresent(Int.self, forKey: .routeFallbackAfterRefusal)
            modelCalls = try c.decodeIfPresent(Int.self, forKey: .modelCalls)
            modelSeconds = try c.decodeIfPresent(Double.self, forKey: .modelSeconds)
            inputTokens = try c.decodeIfPresent(Int.self, forKey: .inputTokens)
            cachedInputTokens = try c.decodeIfPresent(Int.self, forKey: .cachedInputTokens)
            outputTokens = try c.decodeIfPresent(Int.self, forKey: .outputTokens)
            byPriority = try c.decodeIfPresent([String: PriorityTiming].self, forKey: .byPriority)
            completionSeconds = try c.decodeIfPresent(Double.self, forKey: .completionSeconds)
            diveSeconds = try c.decodeIfPresent(Double.self, forKey: .diveSeconds)
        }

        /// Adds what the process-wide extraction counters gained between two snapshots.
        mutating func add(extractionFrom before: MailExtraction.Stats, to after: MailExtraction.Stats) {
            func gain(_ route: MailExtraction.Route) -> Int { after.routes[route, default: 0] - before.routes[route, default: 0] }
            func sum(_ value: Int?, _ added: Int) -> Int { (value ?? 0) + added }
            for route in MailExtraction.Route.allCases {
                let added = gain(route)
                switch route {
                case .parser: routeParser = sum(routeParser, added)
                case .noModelOther: routeNoModelOther = sum(routeNoModelOther, added)
                case .noModelReceipt: routeNoModelReceipt = sum(routeNoModelReceipt, added)
                case .model: routeModel = sum(routeModel, added)
                case .modelRetry: routeModelRetry = sum(routeModelRetry, added)
                case .fallbackAfterRefusal: routeFallbackAfterRefusal = sum(routeFallbackAfterRefusal, added)
                }
            }
            modelCalls = sum(modelCalls, after.modelCalls - before.modelCalls)
            modelSeconds = (modelSeconds ?? 0) + (after.modelSeconds - before.modelSeconds)
            inputTokens = sum(inputTokens, after.inputTokens - before.inputTokens)
            cachedInputTokens = sum(cachedInputTokens, after.cachedInputTokens - before.cachedInputTokens)
            outputTokens = sum(outputTokens, after.outputTokens - before.outputTokens)
        }
    }

    /// Rounds of full reads in one cluster: the sample, the second round `MailTriage` may ask
    /// for, and one more when failed reads left a round without results.
    static let maxRounds = 3
    /// Most inferred messages the completion pass reads for one suggestion. Above it, the earliest
    /// `completionEarliest` and the latest rest are read and the middle stays inferred.
    static let completionCapPerSuggestion = 24
    static let completionEarliest = 2
    /// How far before a suggestion's earliest known message the dive looks.
    static let diveYears = 5
    /// Most older messages the dive lists for one suggestion, over all its senders.
    static let diveListCap = 200

    /// Looking for one suggestion's series in its senders' older mail. Each step commits only
    /// after it succeeded, so a resumed scan continues it.
    struct Dive: Sendable {
        let candidateID: String
        let merchant: String
        /// Known members of the series: the clusters its evidence came from.
        let members: [String]
        /// Plain addresses the series was sent from.
        let senders: [String]
        /// Per sender: back `diveYears` from its earliest known member, up to the latest of its
        /// clusters' own earliest members, so each cluster's older mail is listed and one query
        /// per sender lists nothing twice.
        let periods: [DateInterval]
        /// Per sender: invariant subject keyword groups from that sender's billing clusters.
        var subjectGroups: [[[String]]] = []
        /// All periods together, for the report.
        var period: DateInterval {
            DateInterval(start: periods.map(\.start).min() ?? .distantPast, end: periods.map(\.end).max() ?? .distantPast)
        }
        var senderIndex = 0
        var pageToken: String?
        /// New ids listed, in order, at most `diveListCap`.
        var listed: [String] = []
        var headerIndex = 0
        /// Listed messages of the same series (same sender and subject pattern), oldest first.
        var kept: [String] = []
        var listCapReached = false
        var done = false
        /// Why the dive ended before listing everything (a listing that failed), or nil.
        var failure: String?

        /// The earliest kept message is within two months of the period start: the series may go on.
        func reachedYears(_ dates: [String: Date]) -> Bool {
            kept.first.flatMap { dates[$0] }.map { $0.timeIntervalSince(period.start) < 62 * 86_400 } ?? false
        }
    }
    /// Messages fetched while an earlier one is being extracted.
    static let fetchAhead = 4
    /// Concurrent header fetches, so network RTT does not stall throughput.
    static let headerConcurrency = 6
    /// Rebuilding the ledger is cheap but not free; while clusters settle it is published at most this often.
    static let publishInterval = Duration.milliseconds(750)

    let scopes: [Scope]
    let asOf: Date

    private(set) var phase = Phase.listing
    // Listing
    private(set) var scopeIndex = 0
    private var pageToken: String?
    private var usedTokens = Set<String>()
    /// Deduplicated, in the order first found.
    private(set) var ids: [String] = []
    /// Message id → indices of the scopes that found it.
    private(set) var foundBy: [String: [Int]] = [:]
    /// Ids each scope returned, before deduplication.
    private(set) var listedPerScope: [Int]
    private(set) var implausibleScopes: [Int] = []
    private(set) var examined = 0
    // Headers
    private(set) var headerIndex = 0
    private(set) var headers: [String: Header] = [:]
    private(set) var headersRead = 0
    /// Dropped because the sender did not match the channel of the only scopes that found them.
    private(set) var outside = Set<String>()
    private(set) var owner: MailOwner?
    // Messages
    private(set) var clusters: [MailTriage.Cluster] = []
    private(set) var priorities: [MailTriage.Priority] = []
    private(set) var clusterIndex = 0
    private var pending: [String]?
    private var rounds = 0
    /// The current cluster had a round beyond its sample: the next resolution is final.
    private var beyondSample = false
    /// Intermediary address (`MailTriage.senderKey`) → ids of its mail kept for reading.
    private(set) var addressMail: [String: [String]] = [:]
    /// What each intermediary address proved once its probe was read.
    private(set) var addressStates: [String: MailTriage.AddressState] = [:]
    /// Cluster index → ids of each round of full reads.
    private(set) var clusterRounds: [Int: [[String]]] = [:]
    /// Fetched, not yet extracted: survives an interruption so the fetch is not repeated.
    private(set) var prefetched: [String: Fetched] = [:]
    /// Message id → evidence extracted from its full read (empty: read, nothing found).
    private(set) var read: [String: [MailEvidence]] = [:]
    private(set) var failureReasons: [String: String] = [:]
    private var failedReads = 0
    /// Message id → fetch and extraction time of a full read.
    private(set) var messageTimings: [String: MessageTiming] = [:]
    /// Evidence propagated to unread messages of settled clusters.
    private(set) var inferred: [MailEvidence] = []
    /// The dives into older mail, one per suggestion with known senders. Nil until every cluster is
    /// settled; empty when the source cannot list by sender.
    private(set) var dives: [Dive]?
    private(set) var diveSupported = true
    /// Older messages the dives kept, for the report.
    private(set) var dived = Set<String>()
    /// Dive-kept message id → index of the original cluster it grouped with.
    private var diveClusters: [String: Int] = [:]
    /// The completion pass: inferred messages of suggestions to read, fixed when the pass starts
    /// so a resumed scan continues it. Nil until every cluster is settled.
    private(set) var completion: [String]?
    /// Message id → series template evidence for fast deterministic extraction during the completion pass.
    private var completionTemplates: [String: MailEvidence] = [:]
    /// Suggestions the completion pass had inferred messages to read for.
    private(set) var completionSuggestions = 0
    /// Full reads the sampling plan expects, raised when a cluster needs another round.
    private(set) var plannedReads = 0
    /// Evidence whose merchant was the mailbox owner's name: given the sender's identity, or dropped.
    private(set) var ownerReattributed = 0
    private(set) var ownerDropped = 0
    // Outcome
    private(set) var skipReasons: [String: Int] = [:]
    private(set) var result = LedgerResult(candidates: [], dismissed: [])
    private(set) var elapsed = Duration.zero
    private(set) var timings = Timings()
    private var lastPublish: SuspendingClock.Instant?
    private var published = false

    /// Called on every step. `resultChanged` is true when `result` was rebuilt.
    var onUpdate: @MainActor (_ scan: MailScan, _ resultChanged: Bool) -> Void = { _, _ in }
    /// Called once per skipped message, after it was counted.
    var onSkip: @MainActor (_ error: Error) -> Void = { _ in }

    init(scopes: [Scope], asOf: Date) {
        self.scopes = scopes
        self.asOf = asOf
        listedPerScope = Array(repeating: 0, count: scopes.count)
    }

    // MARK: Counts

    var found: Int { ids.count }
    var fullReads: Int { read.count }
    var skipped: Int { skipReasons.values.reduce(0, +) }
    var failed: Set<String> { Set(failureReasons.keys) }
    var outsideScope: Int { outside.count }
    /// Messages whose evidence is inferred: never read (or the read failed).
    var inferredMessages: Int { Set(inferred.map(\.messageID)).subtracting(replacedByReads).count }
    /// Completion-pass messages attempted (read or skipped).
    var completionAttempted: Int { completion?.filter { read[$0] != nil || failureReasons[$0] != nil }.count ?? 0 }
    /// Inferred messages a later read replaced with what it found. Any successful read wins, also
    /// one that found nothing billing: a mail read and found not to be a payment is no assumed payment.
    private var replacedByReads: Set<String> {
        Set(inferred.map(\.messageID).filter { read[$0] != nil })
    }
    var remainingClusters: Int { phase == .finished ? 0 : clusters.count - clusterIndex }
    /// Read evidence, and inferred evidence for messages no successful read has replaced. Only a
    /// read that failed keeps the inferred evidence.
    var evidence: [MailEvidence] {
        let replaced = replacedByReads
        return (read.values.flatMap { $0 } + inferred.filter { !replaced.contains($0.messageID) })
            .sorted { $0.date != $1.date ? $0.date < $1.date : $0.id < $1.id }
    }

    /// Progress text for the current step.
    var status: String {
        switch phase {
        case .listing:
            let label = scopes.indices.contains(scopeIndex) ? " · " + scopes[scopeIndex].label : ""
            let count = found == 1 ? "1 match" : "\(found) matches"
            return "Listing\(label)… \(count) so far"
        case .headers:
            return "Reading headers \(min(headerIndex + 1, ids.count)) of \(ids.count)…"
        case .messages:
            if let dives, completion == nil {
                return dives.count == 1 ? "Looking further back for 1 subscription…" : "Looking further back for \(dives.count) subscriptions…"
            }
            if let completion {
                return "Completing payment history \(min(completionAttempted + 1, completion.count)) of \(completion.count)…"
            }
            if priorities.indices.contains(clusterIndex), priorities[clusterIndex] == .oneOff {
                return "Checking one-off receipts · \(remainingClusters) left"
            }
            let attempted = fullReads + failedReads
            return "Reading messages \(attempted + 1) of ~\(max(plannedReads, attempted + 1))…"
        case .finished:
            return "Done"
        }
    }

    // MARK: Run

    /// Runs, or continues, the scan. Throws when a list or fetch fails beyond one message,
    /// or on cancellation; the state then holds everything committed so far.
    func run(using source: Source) async throws {
        let started = SuspendingClock.now
        // The counters are shared by the whole process: this run adds only what it gained,
        // so a resumed scan sums its runs and a later scan never includes an earlier one.
        let countersBefore = source.extractionStats()
        defer {
            elapsed += started.duration(to: .now)
            if let countersBefore, let countersAfter = source.extractionStats() {
                timings.add(extractionFrom: countersBefore, to: countersAfter)
            }
        }
        if phase == .listing { try await timed(\.listingSeconds) { try await list(source) } }
        if phase == .headers { try await timed(\.headersSeconds) { try await readHeaders(source) } }
        if phase == .messages { try await timed(\.messagesSeconds) { try await readMessages(source) } }
        if !published { publish(force: true) }
    }

    /// Rebuilds the result from everything read so far, for a stop between publications. During
    /// the completion pass the first-pass result stands until the pass is done.
    func publishNow() {
        if dives != nil && phase == .messages { return }
        publish(force: true)
    }

    private func timed(_ field: WritableKeyPath<Timings, Double>, _ work: () async throws -> Void) async throws {
        let started = SuspendingClock.now
        defer { timings[keyPath: field] += Self.seconds(started.duration(to: .now)) }
        try await work()
    }

    nonisolated static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    // MARK: Listing

    private func list(_ source: Source) async throws {
        while scopeIndex < scopes.count {
            try Task.checkCancellation()
            onUpdate(self, false)
            let started = SuspendingClock.now
            let page = try await source.list(scopeIndex, pageToken)
            timings.listRequestSeconds += Self.seconds(started.duration(to: .now))
            if pageToken == nil && page.implausible {
                implausibleScopes.append(scopeIndex)
                Self.log.notice("Skipped an implausible search scope: \(self.scopes[self.scopeIndex].logName, privacy: .public), window \(self.scopeIndex).")
                nextScope()
                continue
            }
            listedPerScope[scopeIndex] += page.ids.count
            examined += page.examined
            for header in page.headers where headers[header.id] == nil { headers[header.id] = header }
            for id in page.ids {
                if foundBy[id] == nil { ids.append(id) }
                if foundBy[id]?.contains(scopeIndex) != true { foundBy[id, default: []].append(scopeIndex) }
            }
            if let next = page.nextToken {
                guard usedTokens.insert(next).inserted else {
                    throw FinderError("The mail search repeated a page of results. Start a new scan to retry.")
                }
                pageToken = next
            } else {
                nextScope()
            }
        }
        phase = .headers
    }

    private func nextScope() {
        scopeIndex += 1
        pageToken = nil
        usedTokens.removeAll()
    }

    /// Any scope that found the message reads all its PDFs.
    private func readsAllPDFs(_ id: String) -> Bool {
        foundBy[id, default: []].contains { scopes[$0].readsAllPDFs }
    }

    /// The channels the message's sender must be on, or nil when some scope admits any sender.
    private func requiredChannels(_ id: String) -> Set<MailEvidence.Channel>? {
        var union = Set<MailEvidence.Channel>()
        for index in foundBy[id, default: []] {
            guard let channels = scopes[index].channels else { return nil }
            union.formUnion(channels)
        }
        return union
    }

    // MARK: Headers

    private struct HeaderFetch: Sendable {
        let id: String
        let result: Result<Header, Error>
        let seconds: Double
    }

    /// Fetches headers in a bounded concurrent window, committing every completed header before
    /// throwing on a fatal error so a resumed scan never repeats a header read.
    private func fetchHeaders(_ idsToFetch: [String], _ source: Source, onProgress: () -> Void) async throws {
        let queue = idsToFetch.filter { headers[$0] == nil && failureReasons[$0] == nil }
        guard !queue.isEmpty else { return }
        let fetch = source.header
        var next = 0
        try await withThrowingTaskGroup(of: HeaderFetch.self) { group in
            func launch() {
                guard next < queue.count else { return }
                let id = queue[next]
                next += 1
                group.addTask {
                    let started = SuspendingClock.now
                    do {
                        let header = try await fetch(id)
                        return HeaderFetch(id: id, result: .success(header), seconds: Self.seconds(started.duration(to: .now)))
                    } catch {
                        return HeaderFetch(id: id, result: .failure(error), seconds: Self.seconds(started.duration(to: .now)))
                    }
                }
            }
            for _ in 0..<min(Self.headerConcurrency, queue.count) { launch() }
            var failure: Error?
            while let item = try await group.next() {
                timings.headerRequestSeconds += item.seconds
                switch item.result {
                case .success(let header):
                    headers[item.id] = header
                    headersRead += 1
                    onProgress()
                    if failure == nil {
                        if Task.isCancelled { failure = CancellationError() }
                        else { launch() }
                    }
                case .failure(let error):
                    if !Task.isCancelled && !(error is CancellationError) && source.isMessageLevel(error) {
                        skip(item.id, error)
                        onProgress()
                        if failure == nil { launch() }
                        continue
                    }
                    if failure == nil { failure = error }
                }
            }
            if let failure { throw failure }
        }
    }

    private func readHeaders(_ source: Source) async throws {
        onUpdate(self, false)
        let remaining = headerIndex < ids.count ? Array(ids[headerIndex...]) : []
        try await fetchHeaders(remaining, source) {
            while headerIndex < ids.count, headers[ids[headerIndex]] != nil || failureReasons[ids[headerIndex]] != nil {
                headerIndex += 1
            }
            onUpdate(self, false)
        }
        headerIndex = ids.count
        var kept = [Header]()
        for id in ids {
            guard let header = headers[id] else { continue }
            if let channels = requiredChannels(id), !channels.contains(MerchantResolver.channel(forSender: header.sender)) {
                outside.insert(id)
                continue
            }
            kept.append(header)
        }
        owner = MailOwner.derive(accounts: source.owners, headers: ids.compactMap { headers[$0] })
        let ordered = MailTriage.ordered(MailTriage.clusters(kept))
        clusters = ordered.map(\.cluster)
        priorities = ordered.map(\.priority)
        addressMail = [:]
        for header in kept {
            if let address = MailTriage.intermediaryAddress(header.sender) { addressMail[address, default: []].append(header.id) }
        }
        plannedReads = MailTriage.plannedReads(clusters)
        phase = .messages
    }

    // MARK: Messages

    private func readMessages(_ source: Source) async throws {
        while clusterIndex < clusters.count {
            try await settle(clusters[clusterIndex], source)
            clusterIndex += 1
            pending = nil
            rounds = 0
            beyondSample = false
            publish(force: false)
        }
        if dives == nil {
            publish(force: true)
            planDives(source)
        }
        try await dive(source)
        if completion == nil { planCompletion() }
        try await complete(source)
        phase = .finished
        publish(force: true)
    }

    // MARK: Dive into older mail

    /// One dive per suggestion (never a dismissed merchant): its series is the billing clusters
    /// its non-`.other` evidence came from, its senders their plain addresses, and each sender
    /// carries the invariant subject keywords of its billing clusters so unrelated newsletters
    /// and marketing from the same sender are never listed or header-fetched.
    private func planDives(_ source: Source) {
        guard source.listOlder != nil || source.listOlderWithSubjects != nil else {
            diveSupported = false
            dives = []
            return
        }
        var clusterOf = [String: Int]()
        for (index, cluster) in clusters.enumerated() { for header in cluster.headers { clusterOf[header.id] = index } }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var planned = [Dive]()
        let billingKinds: Set<MailEvidence.Kind> = [.charge, .upcomingCharge, .started]
        for candidate in result.candidates {
            let billingEvidence = candidate.evidence.filter { billingKinds.contains($0.kind) }
            guard !billingEvidence.isEmpty else { continue }
            let indices = Set(billingEvidence.compactMap { clusterOf[$0.messageID] }).sorted()
            let members = indices.flatMap { clusters[$0].headers }
            // Per sender: the earliest member and invariant subject keywords of each of its billing clusters.
            var senders = [String]()
            var starts = [String: [Date]]()
            var keywordsBySender = [String: [[String]]]()
            for index in indices {
                for (address, headers) in Dictionary(grouping: clusters[index].headers, by: { MerchantResolver.parseSender($0.sender)?.address ?? "" })
                where !address.isEmpty {
                    if !senders.contains(address) { senders.append(address) }
                    if let earliest = headers.map(\.date).min() { starts[address, default: []].append(earliest) }
                    let words = Self.diveSubjectKeywords(for: headers)
                    if !words.isEmpty { keywordsBySender[address, default: []].append(words) }
                }
            }
            var periods = [DateInterval]()
            var used = [String]()
            var subjectGroups = [[[String]]]()
            for address in senders {
                guard let dates = starts[address], let earliest = dates.min(), let latest = dates.max(),
                      let start = calendar.date(byAdding: .year, value: -Self.diveYears, to: earliest), start < latest else { continue }
                used.append(address)
                periods.append(DateInterval(start: start, end: latest))
                subjectGroups.append(keywordsBySender[address] ?? [])
            }
            guard !used.isEmpty else { continue }
            planned.append(Dive(candidateID: candidate.id, merchant: candidate.merchant.name, members: members.map(\.id),
                                senders: used, periods: periods, subjectGroups: subjectGroups))
        }
        dives = planned
    }

    /// Up to two longest invariant, non-stopword letter tokens shared across all headers of a cluster,
    /// used to constrain Gmail's older-mail dive query without overfitting to any language or merchant.
    /// Preserves original spelling (accents intact) and prefers pure-ASCII tokens so Gmail `subject:`
    /// search matches reliably across all supported languages.
    static func diveSubjectKeywords(for headers: [Header]) -> [String] {
        let stopwords: Set<String> = [
            "your", "from", "with", "that", "this", "have", "been", "will", "for", "the", "and", "you", "are",
            "della", "delle", "degli", "dello", "nella", "nelle", "sulla", "per", "con", "tuo", "tua", "tuoi", "tue", "vostro", "vostra",
            "votre", "pour", "avec", "dans", "vous", "nous", "cette", "sont", "une", "les", "des",
            "ihre", "ihren", "ihrer", "deine", "deinen", "fuer", "fur", "von", "mit", "und", "der", "die", "das", "den", "dem", "ein", "eine",
            "para", "con", "por", "tus", "sus", "del", "los", "las", "una", "este", "esta",
            "voor", "van", "met", "het", "een", "jouw", "deze", "over", "naar",
            "seu", "sua", "seus", "suas", "com", "dos", "das", "uma", "pelo", "pela",
        ]
        let trimChars = CharacterSet.punctuationCharacters.union(.symbols)
        var shared: Set<String>?
        for header in headers {
            // Keep original lowercase spelling (no diacritic stripping) while filtering numbers/months via pattern().
            let patternTokens = Set(MailTriage.pattern(of: header.subject).tokens)
            let tokens = Set(header.subject.split(whereSeparator: \.isWhitespace).compactMap { raw -> String? in
                let word = raw.trimmingCharacters(in: trimChars).lowercased()
                let folded = word.folding(options: .diacriticInsensitive, locale: nil)
                guard word.count >= 4, word.allSatisfy(\.isLetter),
                      patternTokens.contains(folded), !stopwords.contains(folded) else { return nil }
                return word
            })
            shared = shared?.intersection(tokens) ?? tokens
        }
        guard let shared, !shared.isEmpty else { return [] }
        let ascii = shared.filter { $0.allSatisfy(\.isASCII) }
        let pool = ascii.isEmpty ? shared : ascii
        return Array(pool.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }.prefix(2))
    }

    private func dive(_ source: Source) async throws {
        guard source.listOlder != nil || source.listOlderWithSubjects != nil, let count = dives?.count, count > 0 else { return }
        let started = SuspendingClock.now
        defer { timings.diveSeconds = (timings.diveSeconds ?? 0) + Self.seconds(started.duration(to: .now)) }
        for index in 0..<count where dives?[index].done == false {
            try await dive(index, source)
        }
    }

    private func dive(_ index: Int, _ source: Source) async throws {
        do {
            try await listDive(index, source)
        } catch {
            // A failed listing or header fetch ends this dive only, when the source counts the error
            // as one that loses a message rather than the scan (Apple Mail timing out on a large
            // folder). Cancellation and scan-stopping errors (Gmail quota, sign-in) still stop it.
            guard !Task.isCancelled, !(error is CancellationError), source.isMessageLevel(error) else { throw error }
            dives?[index].failure = Self.diveFailureReason(error)
            dives?[index].done = true
            Self.log.notice("Dive \(index, privacy: .public) ended early: \(Self.skipReason(error), privacy: .public)")
            onUpdate(self, false)
            return
        }
        keepDive(index, source)
    }

    /// The reason a dive ended early, for the report: short and free of message content.
    static func diveFailureReason(_ error: Error) -> String {
        "Listing older mail failed: " + skipReason(error)
    }

    private func listDive(_ index: Int, _ source: Source) async throws {
        // Listing, sender by sender, page by page, up to the cap.
        while let current = dives?[index], current.senderIndex < current.senders.count, !current.listCapReached {
            try Task.checkCancellation()
            onUpdate(self, false)
            let started = SuspendingClock.now
            let sender = current.senders[current.senderIndex]
            let period = current.periods[current.senderIndex]
            let groups = current.subjectGroups.indices.contains(current.senderIndex) ? current.subjectGroups[current.senderIndex] : []
            let page: Page
            if let filtered = source.listOlderWithSubjects {
                page = try await filtered(sender, period, groups, current.pageToken)
            } else if let plain = source.listOlder {
                page = try await plain(sender, period, current.pageToken)
            } else {
                return
            }
            timings.listRequestSeconds += Self.seconds(started.duration(to: .now))
            var item = current
            let known = Set(item.listed)
            let fresh = page.ids.filter { foundBy[$0] == nil && !dived.contains($0) && !known.contains($0) }
            for header in page.headers where headers[header.id] == nil { headers[header.id] = header }
            let room = Self.diveListCap - item.listed.count
            item.listed += fresh.prefix(room)
            if fresh.count > room { item.listCapReached = true }
            if let next = page.nextToken, next != item.pageToken, !item.listCapReached {
                item.pageToken = next
            } else {
                item.senderIndex += 1
                item.pageToken = nil
            }
            dives?[index] = item
        }
        // Headers of what was listed, fetched concurrently within the pacer window.
        if let current = dives?[index], current.headerIndex < current.listed.count {
            let remaining = Array(current.listed[current.headerIndex...])
            try await fetchHeaders(remaining, source) {
                while let item = dives?[index], item.headerIndex < item.listed.count,
                      headers[item.listed[item.headerIndex]] != nil || failureReasons[item.listed[item.headerIndex]] != nil {
                    dives?[index].headerIndex += 1
                }
                onUpdate(self, false)
            }
            let count = dives?[index].listed.count ?? 0
            dives?[index].headerIndex = count
        }
    }

    private func keepDive(_ index: Int, _ source: Source) {
        guard var item = dives?[index] else { return }
        // Only the series itself: listed messages that cluster with its known members.
        let members = Set(item.members)
        var clusterByHeader = [String: Int]()
        for (clusterIdx, cluster) in clusters.enumerated() {
            for header in cluster.headers { clusterByHeader[header.id] = clusterIdx }
        }
        let grouped = MailTriage.clusters(item.members.compactMap { headers[$0] } + item.listed.compactMap { headers[$0] })
        var kept = [Header]()
        var keptByCluster = [Int?: [Header]]()
        for group in grouped {
            guard let memberID = group.headers.first(where: { members.contains($0.id) })?.id else { continue }
            let origin = clusterByHeader[memberID]
            for header in group.headers where !members.contains(header.id) && !dived.contains(header.id) && foundBy[header.id] == nil {
                kept.append(header)
                keptByCluster[origin, default: []].append(header)
                if let origin { diveClusters[header.id] = origin }
            }
        }
        kept.sort { $0.date != $1.date ? $0.date < $1.date : $0.id < $1.id }
        item.kept = kept.map(\.id)
        item.done = true
        dives?[index] = item
        for header in kept {
            dived.insert(header.id)
            ids.append(header.id)
        }
        // Like any unread series member, built by the same function triage uses: merchant, channel and
        // kind of its own cluster's newest stated payment (falling back to the series), no amount,
        // and no product: nothing read speaks for these older messages, and the plan may have changed since.
        if let candidate = result.candidates.first(where: { $0.id == item.candidateID }) {
            let stated = candidate.evidence.filter { $0.certainty != .inferred && MailTriage.inferableKinds.contains($0.kind) }
            let fallbackTemplate = stated.max(by: { $0.date < $1.date })
            for (origin, groupHeaders) in keptByCluster {
                let clusterTemplate = origin.flatMap { idx in
                    stated.filter { clusterByHeader[$0.messageID] == idx }.max(by: { $0.date < $1.date })
                } ?? fallbackTemplate
                if let template = clusterTemplate {
                    let ordered = groupHeaders.sorted { $0.date != $1.date ? $0.date < $1.date : $0.id < $1.id }
                    inferred += MailTriage.inferred(for: ordered, merchant: template.merchant, channel: template.channel,
                                                    kind: template.kind, product: nil).map { link($0, source) }
                }
            }
        }
    }

    // MARK: Completion

    /// Fixes the completion pass from the first-pass result: for each suggestion (never a dismissed
    /// merchant), its inferred messages, oldest first, capped per suggestion. Raises the plan.
    private func planCompletion() {
        var queue = [String](), queued = Set<String>()
        var touched = 0
        var clusterOf = diveClusters
        for (index, cluster) in clusters.enumerated() {
            for header in cluster.headers { clusterOf[header.id] = index }
        }
        for candidate in result.candidates {
            let stated = candidate.evidence.filter { $0.certainty != .inferred && MailTriage.inferableKinds.contains($0.kind) }
            var templateByCluster = [Int: MailEvidence]()
            for item in stated {
                guard let cluster = clusterOf[item.messageID] else { continue }
                if let existing = templateByCluster[cluster], existing.date >= item.date { continue }
                templateByCluster[cluster] = item
            }
            var dates = [String: Date]()
            var kinds = [String: MailEvidence.Kind]()
            for item in candidate.evidence where item.certainty == .inferred {
                let id = item.messageID
                guard read[id] == nil, failureReasons[id] == nil else { continue }
                dates[id] = min(dates[id] ?? item.date, headers[id]?.date ?? item.date)
                kinds[id] = item.kind
            }
            // Older members the dive found: the earliest of them gives the first payment.
            for dive in dives ?? [] where dive.candidateID == candidate.id {
                for id in dive.kept where read[id] == nil && failureReasons[id] == nil {
                    if let date = headers[id]?.date {
                        dates[id] = date
                        if kinds[id] == nil {
                            kinds[id] = clusterOf[id].flatMap { templateByCluster[$0]?.kind }
                        }
                    }
                }
            }
            var ids = dates.keys.sorted { dates[$0]! != dates[$1]! ? dates[$0]! < dates[$1]! : $0 < $1 }
            // Skip duplicate upcoming-charge reminders from the same cluster within 10 days of an
            // already-read or kept reminder (e.g. insurers sending 6 reminders for one yearly renewal).
            let readNoticeDates: [Int: [Date]] = Dictionary(grouping: candidate.evidence.filter {
                $0.certainty != .inferred && $0.kind == .upcomingCharge && clusterOf[$0.messageID] != nil
            }, by: { clusterOf[$0.messageID]! }).mapValues { $0.map(\.date) }
            var keptNoticeDates = readNoticeDates
            ids = ids.filter { id in
                guard kinds[id] == .upcomingCharge, let cluster = clusterOf[id], let date = dates[id] else { return true }
                let near = keptNoticeDates[cluster, default: []].contains { abs($0.timeIntervalSince(date)) <= 10 * 86_400 }
                if near { return false }
                keptNoticeDates[cluster, default: []].append(date)
                return true
            }
            guard !ids.isEmpty else { continue }
            touched += 1
            let cap = Self.completionCapPerSuggestion
            let picked = ids.count > cap ? Array(ids.prefix(Self.completionEarliest) + ids.suffix(cap - Self.completionEarliest)) : ids
            for id in picked where queued.insert(id).inserted {
                queue.append(id)
                if let cluster = clusterOf[id], let template = templateByCluster[cluster] {
                    completionTemplates[id] = template
                }
            }
        }
        completion = queue
        completionSuggestions = touched
        plannedReads = max(plannedReads, fullReads + failedReads) + queue.count
    }

    /// Reads what is left of the completion pass through the normal read path. Resumable: what
    /// was read or skipped is not read again.
    private func complete(_ source: Source) async throws {
        let remaining = (completion ?? []).filter { read[$0] == nil && failureReasons[$0] == nil }
        guard !remaining.isEmpty else { return }
        let started = SuspendingClock.now
        defer { timings.completionSeconds = (timings.completionSeconds ?? 0) + Self.seconds(started.duration(to: .now)) }
        try Task.checkCancellation()
        try await readRound(remaining, source)
    }

    private func settle(_ cluster: MailTriage.Cluster, _ source: Source) async throws {
        let address = cluster.headers.first.flatMap { MailTriage.intermediaryAddress($0.sender) }
        while true {
            if pending == nil {
                // An intermediary address is read message by message only once its probe found billing.
                if let address {
                    switch probe(address) {
                    case .nothingFound: return
                    case .probe(let ids):
                        pending = ids
                        clusterRounds[clusterIndex, default: []].append(ids)
                    case .transactional: break
                    }
                }
            }
            if pending == nil {
                // A message that failed is left out, so triage neither waits for it nor infers onto it.
                let live = MailTriage.Cluster(key: cluster.key, headers: cluster.headers.filter { failureReasons[$0.id] == nil })
                let resolution = address == nil
                    ? MailTriage.resolve(live, read: read)
                    : MailTriage.resolve(live, read: read, readMoreCap: MailTriage.transactionalReadMoreCap, finalRound: beyondSample)
                switch resolution {
                case .settled(let evidence):
                    inferred += evidence.map { link($0, source) }
                    return
                case .readMore(let more):
                    let fresh = more.map(\.id).filter { read[$0] == nil && failureReasons[$0] == nil }
                    guard !fresh.isEmpty, rounds < Self.maxRounds else { return }
                    let sampled = Set(MailTriage.sample(live).map(\.id))
                    if fresh.contains(where: { !sampled.contains($0) }) { beyondSample = true }
                    if rounds > 0 { plannedReads += fresh.count }
                    rounds += 1
                    pending = fresh
                    clusterRounds[clusterIndex, default: []].append(fresh)
                }
            }
            try Task.checkCancellation()
            let batch = (pending ?? []).filter { read[$0] == nil && failureReasons[$0] == nil }
            let lookAhead = upcomingSampleIDs(excluding: Set(batch), limit: Self.fetchAhead)
            try await readRound(batch, source, lookAhead: lookAhead)
            pending = nil
        }
    }

    /// Up to `limit` unread, un-prefetched sample IDs from the next non-intermediary clusters so
    /// single-message clusters overlap network fetches with the current cluster's extraction.
    private func upcomingSampleIDs(excluding current: Set<String>, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var picked = [String]()
        var seen = current
        for index in (clusterIndex + 1)..<clusters.count {
            let cluster = clusters[index]
            if cluster.headers.first.flatMap({ MailTriage.intermediaryAddress($0.sender) }) != nil { continue }
            for header in MailTriage.sample(cluster) {
                let id = header.id
                guard read[id] == nil, prefetched[id] == nil, failureReasons[id] == nil, seen.insert(id).inserted else { continue }
                picked.append(id)
                if picked.count >= limit { return picked }
            }
        }
        return picked
    }

    /// The state of an intermediary address, recomputed from the reads each time so it never
    /// sticks, and recorded for the report. Turning transactional adds the samples of its
    /// clusters to the plan, in place of the probe planned for it.
    private func probe(_ address: String) -> MailTriage.AddressState {
        let live = (addressMail[address] ?? []).filter { failureReasons[$0] == nil }.compactMap { headers[$0] }
        let state = MailTriage.addressState(live, read: read)
        switch state {
        case .probe: break
        case .nothingFound: addressStates[address] = state
        case .transactional:
            if addressStates[address] != .transactional {
                let own = clusters.filter { $0.headers.first.flatMap { MailTriage.intermediaryAddress($0.sender) } == address }
                plannedReads += max(0, own.reduce(0) { $0 + MailTriage.sample($1).count } - MailTriage.probeReads(live))
            }
            addressStates[address] = state
        }
        return state
    }

    private struct Fetch: Sendable {
        let id: String
        let result: Result<Fetched, Error>
        let seconds: Double
    }

    /// Reads a round in order of completion, fetching up to `fetchAhead` messages while one is
    /// extracted (filling spare slots from `lookAhead` so single-message clusters overlap fetch with
    /// extraction). A fetched message is kept in `prefetched` until its evidence is committed, so an
    /// interruption at any point repeats neither a fetch that finished nor an extraction that did.
    private func readRound(_ queue: [String], _ source: Source, lookAhead: [String] = []) async throws {
        guard !queue.isEmpty else { return }
        let fetch = source.message
        // Fetched by an interrupted run or prior look-ahead; nothing else adds to it for these ids until fetched here.
        let kept = queue.map { prefetched[$0] }
        let pdfs = queue.map { readsAllPDFs($0) }
        let aheadIDs = lookAhead.filter { prefetched[$0] == nil && read[$0] == nil && failureReasons[$0] == nil }
        let aheadPDFs = aheadIDs.map { readsAllPDFs($0) }
        let queueSet = Set(queue)
        var next = 0
        var nextAhead = 0
        var remaining = queue.count
        var inFlight = 0
        try await withThrowingTaskGroup(of: Fetch.self) { group in
            func launch() {
                if next < queue.count {
                    let id = queue[next], cached = kept[next], readPDFs = pdfs[next]
                    next += 1
                    inFlight += 1
                    group.addTask {
                        if let cached { return Fetch(id: id, result: .success(cached), seconds: 0) }
                        let started = SuspendingClock.now
                        do {
                            let (message, date) = try await fetch(id, readPDFs)
                            return Fetch(id: id, result: .success(Fetched(message: message, date: date)),
                                         seconds: Self.seconds(started.duration(to: .now)))
                        } catch {
                            return Fetch(id: id, result: .failure(error), seconds: Self.seconds(started.duration(to: .now)))
                        }
                    }
                } else if remaining > 0, nextAhead < aheadIDs.count {
                    let id = aheadIDs[nextAhead], readPDFs = aheadPDFs[nextAhead]
                    nextAhead += 1
                    inFlight += 1
                    group.addTask {
                        let started = SuspendingClock.now
                        do {
                            let (message, date) = try await fetch(id, readPDFs)
                            return Fetch(id: id, result: .success(Fetched(message: message, date: date)),
                                         seconds: Self.seconds(started.duration(to: .now)))
                        } catch {
                            return Fetch(id: id, result: .failure(error), seconds: Self.seconds(started.duration(to: .now)))
                        }
                    }
                }
            }
            for _ in 0..<min(Self.fetchAhead, queue.count + aheadIDs.count) { launch() }
            // After a failure the fetches already under way are drained and kept, not lost.
            var failure: Error?
            while true {
                let waited = SuspendingClock.now
                guard let item = try await group.next() else { break }
                inFlight -= 1
                if failure == nil { timings.waitingForMessagesSeconds += Self.seconds(waited.duration(to: .now)) }
                timings.messageRequestSeconds += item.seconds
                let isAhead = !queueSet.contains(item.id)
                switch item.result {
                case .success(let fetched):
                    prefetched[item.id] = fetched
                    // A message kept from an interrupted run reports the time of its real fetch.
                    if item.seconds > 0 { messageTimings[item.id, default: MessageTiming()].fetchSeconds = item.seconds }
                    if isAhead { continue }
                    remaining -= 1
                    guard failure == nil else { continue }
                    if Task.isCancelled { failure = CancellationError(); continue }
                    while inFlight < Self.fetchAhead, (next < queue.count || (remaining > 0 && nextAhead < aheadIDs.count)) {
                        launch()
                    }
                    do {
                        try await extract(item.id, fetched, source)
                    } catch {
                        failure = error
                        group.cancelAll()
                    }
                case .failure(let error):
                    if !isAhead { remaining -= 1 }
                    if isAhead {
                        // Look-ahead prefetch failures on unreached clusters must not mark the message skipped.
                        if !Task.isCancelled && !(error is CancellationError) && !source.isMessageLevel(error) && failure == nil {
                            failure = error
                            group.cancelAll()
                        }
                        continue
                    }
                    if !Task.isCancelled && !(error is CancellationError) && source.isMessageLevel(error) {
                        messageTimings[item.id, default: MessageTiming()].fetchSeconds = item.seconds
                        failedReads += 1
                        skip(item.id, error)
                        if failure == nil {
                            while inFlight < Self.fetchAhead, (next < queue.count || (remaining > 0 && nextAhead < aheadIDs.count)) {
                                launch()
                            }
                        }
                        continue
                    }
                    if failure == nil {
                        failure = error
                        group.cancelAll()
                    }
                }
            }
            if let failure { throw failure }
        }
    }

    /// Extracts one fetched message and commits its evidence. Throws only on cancellation.
    private func extract(_ id: String, _ fetched: Fetched, _ source: Source) async throws {
        onUpdate(self, false)
        let started = SuspendingClock.now
        let countersBefore = source.extractionStats()
        var cancelled = false
        defer {
            if !cancelled && !Task.isCancelled {
                let seconds = Self.seconds(started.duration(to: .now))
                timings.extractionSeconds += seconds
                timings.extractionCalls += 1
                if ![.payPal, .googlePlay, .appStore].contains(MerchantResolver.channel(forSender: fetched.message.sender)) {
                    timings.modelRouteExtractionCalls += 1
                    timings.modelRouteBodyCharacters += fetched.message.body.count
                }
                var timing = messageTimings[id] ?? MessageTiming()
                timing.extractSeconds = seconds
                timing.bodyCharacters = fetched.message.body.count
                timing.pdfCount = fetched.message.pdfCount
                timing.pdfCharacters = fetched.message.pdfCharacters
                let priority = completion != nil ? "completion" :
                    priorities.indices.contains(clusterIndex) ? "\(priorities[clusterIndex])" : "unknown"
                var share = timings.byPriority?[priority] ?? PriorityTiming()
                share.reads += 1
                share.extractionSeconds += seconds
                // Extraction runs one message at a time, so what the counters gained over this call is this message's.
                if let countersBefore, let countersAfter = source.extractionStats() {
                    let gained = MailExtraction.Route.allCases.filter {
                        countersAfter.routes[$0, default: 0] > countersBefore.routes[$0, default: 0]
                    }
                    timing.route = gained.isEmpty ? nil : gained.map(\.rawValue).joined(separator: "+")
                    let calledModel = gained.contains { [.model, .modelRetry, .fallbackAfterRefusal].contains($0) }
                    timings.modelCalledBodyCharacters = (timings.modelCalledBodyCharacters ?? 0) + (calledModel ? fetched.message.body.count : 0)
                    share.modelSeconds = (share.modelSeconds ?? 0) + (countersAfter.modelSeconds - countersBefore.modelSeconds)
                    share.modelCalls = (share.modelCalls ?? 0) + (countersAfter.modelCalls - countersBefore.modelCalls)
                }
                messageTimings[id] = timing
                timings.byPriority = (timings.byPriority ?? [:]).merging([priority: share]) { $1 }
            }
        }
        do {
            let found: [MailEvidence]
            if completion != nil, let template = completionTemplates[id], let fastExtract = source.extractCompletion {
                found = try await fastExtract(fetched.message, fetched.date, id, template)
            } else {
                found = try await source.extract(fetched.message, fetched.date, id)
            }
            read[id] = attributed(found, sender: headers[id]?.sender ?? fetched.message.sender).map { link($0, source) }
            prefetched[id] = nil
        } catch {
            if Task.isCancelled || error is CancellationError {
                cancelled = true
                throw error
            }
            prefetched[id] = nil
            failedReads += 1
            skip(id, error)
        }
    }

    /// Evidence that names the mailbox owner as the merchant (a receipt addressed "Dear Ana Lima"
    /// read as "Ana Lima") is the sender's, or nobody's when the owner wrote it.
    private func attributed(_ evidence: [MailEvidence], sender header: String) -> [MailEvidence] {
        guard let owner else { return evidence }
        return evidence.compactMap { item in
            guard owner.isOwnerName(item.merchant.name) else { return item }
            let sender = item.sender.isEmpty ? header : item.sender
            let identity = MerchantResolver.identity(named: nil, sender: sender)
            if owner.isOwnerAddress(sender) || owner.isOwnerName(identity.name) {
                ownerDropped += 1
                return nil
            }
            ownerReattributed += 1
            return item.with(merchant: identity)
        }
    }

    /// Every piece of evidence links to its own message, inferred evidence included.
    private func link(_ evidence: MailEvidence, _ source: Source) -> MailEvidence {
        var linked = evidence
        linked.sourceURL = source.sourceURL(evidence.messageID)
        return linked
    }

    private func skip(_ id: String, _ error: Error) {
        let reason = Self.skipReason(error)
        failureReasons[id] = reason
        skipReasons[reason, default: 0] += 1
        onSkip(error)
    }

    private func publish(force: Bool) {
        let now = SuspendingClock.now
        if !force, let lastPublish, lastPublish.duration(to: now) < Self.publishInterval { return }
        lastPublish = now
        published = true
        result = SubscriptionLedger.build(from: evidence, asOf: asOf)
        onUpdate(self, true)
    }

    // MARK: Reporting

    static func skipReason(_ error: Error) -> String {
        if #available(macOS 27.0, *), let failure = error as? LanguageModelError {
            switch failure {
            case .guardrailViolation, .refusal: return "Declined by the model"
            case .contextSizeExceeded: return "Too long for the model"
            case .unsupportedLanguageOrLocale: return "Language unsupported by the model"
            case .rateLimited: return "Model temporarily busy"
            case .timeout: return "Model timed out"
            default: break
            }
        }
        switch error {
        case LanguageModelSession.GenerationError.exceededContextWindowSize: return "Too long for the model"
        case LanguageModelSession.GenerationError.unsupportedLanguageOrLocale: return "Language unsupported by the model"
        case LanguageModelSession.GenerationError.guardrailViolation, LanguageModelSession.GenerationError.refusal: return "Declined by the model"
        case LanguageModelSession.GenerationError.rateLimited: return "Model temporarily busy"
        case LanguageModelSession.GenerationError.decodingFailure: return "Model response could not be read"
        case LanguageModelSession.GenerationError.assetsUnavailable: return "On-device model unavailable"
        default: return "Processing error"
        }
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "MailScan")

    /// Counts only. Scope names, reasons and dismissal reasons are the app's own labels.
    func logSummary(outcome: String, quotaUnits: Int? = nil) {
        var perScope: [(String, Int)] = []
        for (index, scope) in scopes.enumerated() {
            if let at = perScope.firstIndex(where: { $0.0 == scope.logName }) {
                perScope[at].1 += listedPerScope[index]
            } else {
                perScope.append((scope.logName, listedPerScope[index]))
            }
        }
        let listed = perScope.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        let implausible = implausibleScopes.map { "\(scopes[$0].logName) #\($0)" }.joined(separator: ", ")
        let skips = skipReasons.keys.sorted().map { "\($0): \(skipReasons[$0]!)" }.joined(separator: ", ")
        let dismissals = Dictionary(grouping: result.dismissed, by: \.reason.rawValue).mapValues(\.count)
        let dismissed = dismissals.keys.sorted().map { "\($0) \(dismissals[$0]!)" }.joined(separator: ", ")
        let classes = Dictionary(grouping: priorities, by: { $0 }).mapValues(\.count)
        let order = MailTriage.Priority.allCases.map { "\($0) \(classes[$0, default: 0])" }.joined(separator: ", ")
        let seconds = elapsed.components.seconds
        let units = quotaUnits.map(String.init) ?? "n/a"
        let t = timings
        func s(_ value: Double) -> String { String(Int(value.rounded())) }
        func n(_ value: Int?) -> String { value.map(String.init) ?? "n/a" }
        let byPriority = MailTriage.Priority.allCases.compactMap { priority -> String? in
            guard let share = t.byPriority?["\(priority)"] else { return nil }
            return "\(priority) \(share.reads) reads \(s(share.extractionSeconds))s (model \(share.modelSeconds.map { s($0) } ?? "n/a")s)"
        }.joined(separator: ", ")
        Self.log.notice("Scan \(outcome, privacy: .public). Phase: \(self.phase.rawValue, privacy: .public). Listed per scope: \(listed, privacy: .public). Unique ids: \(self.found, privacy: .public). Implausible scopes skipped: \(self.implausibleScopes.count, privacy: .public) [\(implausible, privacy: .public)].")
        Self.log.notice("Headers read: \(self.headersRead, privacy: .public). Outside scope: \(self.outsideScope, privacy: .public). Clusters: \(self.clusters.count, privacy: .public) (\(self.clusterIndex, privacy: .public) settled; \(order, privacy: .public)). Full reads: \(self.fullReads, privacy: .public) of ~\(self.plannedReads, privacy: .public) planned. Inferred messages: \(self.inferredMessages, privacy: .public). Dives: \(self.dives?.count ?? 0, privacy: .public), listed \(self.dives?.reduce(0) { $0 + $1.listed.count } ?? 0, privacy: .public), kept \(self.dived.count, privacy: .public) in \(Int((self.timings.diveSeconds ?? 0).rounded()), privacy: .public) s. Completion pass: \(self.completionAttempted, privacy: .public) of \(self.completion?.count ?? 0, privacy: .public) read for \(self.completionSuggestions, privacy: .public) suggestions in \(Int((self.timings.completionSeconds ?? 0).rounded()), privacy: .public) s. Owner evidence re-attributed: \(self.ownerReattributed, privacy: .public), dropped: \(self.ownerDropped, privacy: .public).")
        Self.log.notice("Skipped messages: \(self.skipped, privacy: .public) [\(skips, privacy: .public)]. Quota units: \(units, privacy: .public). Evidence: \(self.read.values.reduce(0) { $0 + $1.count } + self.inferred.count, privacy: .public). Candidates: \(self.result.candidates.count, privacy: .public). Dismissed: \(self.result.dismissed.count, privacy: .public) [\(dismissed, privacy: .public)]. Elapsed seconds: \(seconds, privacy: .public).")
        Self.log.notice("Seconds · listing \(s(t.listingSeconds), privacy: .public), headers \(s(t.headersSeconds), privacy: .public), messages \(s(t.messagesSeconds), privacy: .public). Requests · list \(s(t.listRequestSeconds), privacy: .public), header \(s(t.headerRequestSeconds), privacy: .public), message \(s(t.messageRequestSeconds), privacy: .public), waited for messages \(s(t.waitingForMessagesSeconds), privacy: .public). Extraction \(s(t.extractionSeconds), privacy: .public) over \(t.extractionCalls, privacy: .public) calls, \(t.modelRouteExtractionCalls, privacy: .public) on the model route (\(t.modelRouteBodyCharacters, privacy: .public) body characters; \(n(t.modelCalledBodyCharacters), privacy: .public) in messages that called the model). Routes · parser \(n(t.routeParser), privacy: .public), noModelOther \(n(t.routeNoModelOther), privacy: .public), noModelReceipt \(n(t.routeNoModelReceipt), privacy: .public), model \(n(t.routeModel), privacy: .public), modelRetry \(n(t.routeModelRetry), privacy: .public), fallbackAfterRefusal \(n(t.routeFallbackAfterRefusal), privacy: .public). Model calls \(n(t.modelCalls), privacy: .public), model seconds \(t.modelSeconds.map { s($0) } ?? "n/a", privacy: .public), tokens in \(n(t.inputTokens), privacy: .public) (cached \(n(t.cachedInputTokens), privacy: .public)), out \(n(t.outputTokens), privacy: .public). By priority: \(byPriority, privacy: .public).")
    }
}

/// The mailbox owner: their addresses and the names mail addresses them by. Merchants named
/// after the owner come from a salutation or a "billed to" line, never from who charged.
struct MailOwner: Codable, Equatable, Sendable {
    var addresses: [String]
    var names: [String]

    /// The account address, the name the account states, and the display name most often
    /// attached to the account address in To headers.
    static func derive(address: String?, name: String?, headers: [MailTriage.Header]) -> MailOwner? {
        derive(accounts: [MailScan.Source.Owner(address: address, name: name)], headers: headers)
    }

    /// Every account's address and stated name, and for each address the display name most
    /// often attached to it in To headers: one owner for a scan that reads several accounts.
    static func derive(accounts: [MailScan.Source.Owner], headers: [MailTriage.Header]) -> MailOwner? {
        var addresses = [String]()
        var names = [String]()
        func addName(_ name: String) {
            guard !tokens(name).isEmpty, !names.contains(where: { tokens($0) == tokens(name) }) else { return }
            names.append(name)
        }
        for account in accounts {
            if let name = account.name?.trimmingCharacters(in: .whitespacesAndNewlines) { addName(name) }
            if let own = account.address.flatMap({ MerchantResolver.parseSender($0)?.address }), !addresses.contains(own) {
                addresses.append(own)
            }
        }
        for own in addresses {
            var counts: [String: Int] = [:]
            for header in headers {
                for recipient in recipients(header.to) {
                    guard let parsed = MerchantResolver.parseSender(recipient), parsed.address == own,
                          let display = parsed.name, !tokens(display).isEmpty else { continue }
                    counts[display, default: 0] += 1
                }
            }
            if let common = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key {
                addName(common)
            }
        }
        guard !addresses.isEmpty || !names.isEmpty else { return nil }
        return MailOwner(addresses: addresses, names: names)
    }

    /// The whole name in any order, or a merchant name that is just the given name or surname.
    func isOwnerName(_ merchant: String) -> Bool {
        let merchantTokens = Self.tokens(merchant)
        guard !merchantTokens.isEmpty else { return false }
        return names.contains { name in
            let owner = Self.tokens(name)
            guard !owner.isEmpty else { return false }
            return merchantTokens == owner || (merchantTokens.count == 1 && owner.isSuperset(of: merchantTokens))
        }
    }

    func isOwnerAddress(_ sender: String) -> Bool {
        guard let address = MerchantResolver.parseSender(sender)?.address else { return false }
        return addresses.contains(address)
    }

    /// Words of two or more letters, case and diacritics folded.
    static func tokens(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return Set(folded.split { !$0.isLetter }.map(String.init).filter { $0.count >= 2 })
    }

    /// The recipients of a To header, split on commas outside quotes and angle brackets.
    static func recipients(_ header: String) -> [String] {
        var parts = [String](), current = "", quoted = false, angled = false
        for character in header {
            switch character {
            case "\"": quoted.toggle(); current.append(character)
            case "<": angled = true; current.append(character)
            case ">": angled = false; current.append(character)
            case "," where !quoted && !angled:
                parts.append(current)
                current = ""
            default: current.append(character)
            }
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension MailEvidence {
    /// The same evidence attributed to another merchant.
    func with(merchant: MerchantIdentity) -> MailEvidence {
        MailEvidence(messageID: messageID, date: date, channel: channel, merchant: merchant, product: product, kind: kind,
                     certainty: certainty, amount: amount, isIntroductoryAmount: isIntroductoryAmount, currency: currency,
                     statedCycle: statedCycle, nextChargeDate: nextChargeDate, accessEnds: accessEnds, reference: reference,
                     subscriptionReference: subscriptionReference, paymentMethod: paymentMethod, excerpt: excerpt,
                     subject: subject, sender: sender, sourceURL: sourceURL, file: file)
    }
}
