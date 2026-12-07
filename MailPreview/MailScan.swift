import Foundation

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
        /// Optional batched message fetcher (IMAP): fetches up to `batchFetchSize` messages in
        /// grouped round-trips, returning per-ID results so one missing message does not fail the batch.
        var fetchMessages: (@MainActor (_ requests: [(id: String, readAllPDFs: Bool)]) async throws -> [String: Result<(BillingMessage, Date), Error>])? = nil
        var extract: @MainActor (_ message: BillingMessage, _ date: Date, _ id: String) async throws -> [MailEvidence]
        /// Optional fast-path extraction for completion-pass siblings whose series template is already known.
        var extractCompletion: (@MainActor (_ message: BillingMessage, _ date: Date, _ id: String, _ template: MailEvidence) async throws -> [MailEvidence])? = nil
        /// Optional fast-path extraction for single-message `.oneOff` clusters from direct senders.
        var extractOneOff: (@MainActor (_ message: BillingMessage, _ date: Date, _ id: String, _ asOf: Date) async throws -> [MailEvidence])? = nil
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
    /// Messages fetched together when the source supports batched fetches (IMAP).
    static let batchFetchSize = 20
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
    var ids: [String] = []
    /// Message id → indices of the scopes that found it.
    var foundBy: [String: [Int]] = [:]
    /// Ids each scope returned, before deduplication.
    private(set) var listedPerScope: [Int]
    private(set) var implausibleScopes: [Int] = []
    var examined = 0
    // Headers
    private(set) var headerIndex = 0
    var headers: [String: Header] = [:]
    var headersRead = 0
    /// Dropped because the sender did not match the channel of the only scopes that found them.
    var outside = Set<String>()
    private(set) var owner: MailOwner?
    // Messages
    private(set) var clusters: [MailTriage.Cluster] = []
    private(set) var priorities: [MailTriage.Priority] = []
    private(set) var clusterIndex = 0
    var pending: [String]?
    var rounds = 0
    /// The current cluster had a round beyond its sample: the next resolution is final.
    var beyondSample = false
    /// Intermediary address (`MailTriage.senderKey`) → ids of its mail kept for reading.
    private(set) var addressMail: [String: [String]] = [:]
    /// What each intermediary address proved once its probe was read.
    var addressStates: [String: MailTriage.AddressState] = [:]
    /// Cluster index → ids of each round of full reads.
    var clusterRounds: [Int: [[String]]] = [:]
    /// Fetched, not yet extracted: survives an interruption so the fetch is not repeated.
    var prefetched: [String: Fetched] = [:]
    /// Message id → evidence extracted from its full read (empty: read, nothing found).
    var read: [String: [MailEvidence]] = [:]
    var failureReasons: [String: String] = [:]
    var failedReads = 0
    /// Message id → fetch and extraction time of a full read.
    var messageTimings: [String: MessageTiming] = [:]
    /// Evidence propagated to unread messages of settled clusters.
    var inferred: [MailEvidence] = []
    /// The dives into older mail, one per suggestion with known senders. Nil until every cluster is
    /// settled; empty when the source cannot list by sender.
    var dives: [Dive]?
    var diveSupported = true
    /// Older messages the dives kept, for the report.
    var dived = Set<String>()
    /// Dive-kept message id → index of the original cluster it grouped with.
    var diveClusters: [String: Int] = [:]
    /// The completion pass: inferred messages of suggestions to read, fixed when the pass starts
    /// so a resumed scan continues it. Nil until every cluster is settled.
    var completion: [String]?
    /// Message id → series template evidence for fast deterministic extraction during the completion pass.
    var completionTemplates: [String: MailEvidence] = [:]
    /// Suggestions the completion pass had inferred messages to read for.
    var completionSuggestions = 0
    /// Full reads the sampling plan expects, raised when a cluster needs another round.
    var plannedReads = 0
    /// Evidence whose merchant was the mailbox owner's name: given the sender's identity, or dropped.
    var ownerReattributed = 0
    var ownerDropped = 0
    // Outcome
    var skipReasons: [String: Int] = [:]
    var result = LedgerResult(candidates: [], dismissed: [])
    private(set) var elapsed = Duration.zero
    var timings = Timings()
    var lastPublish: SuspendingClock.Instant?
    var published = false
    /// Background batched prefetch kept alive across consecutive clusters so IMAP I/O overlaps
    /// seamlessly with extraction instead of stalling between clusters.
    struct PendingBatchFetch {
        let ids: Set<String>
        let task: Task<([String: Result<(BillingMessage, Date), Error>], Double), Error>
    }
    var pendingBatchFetch: PendingBatchFetch?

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
    var replacedByReads: Set<String> {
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

    func timed(_ field: WritableKeyPath<Timings, Double>, _ work: () async throws -> Void) async throws {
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
    func readsAllPDFs(_ id: String) -> Bool {
        foundBy[id, default: []].contains { scopes[$0].readsAllPDFs }
    }

    /// The channels the message's sender must be on, or nil when some scope admits any sender.
    func requiredChannels(_ id: String) -> Set<MailEvidence.Channel>? {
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
    func fetchHeaders(_ idsToFetch: [String], _ source: Source, onProgress: () -> Void) async throws {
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
        do {
            while clusterIndex < clusters.count {
                try await settle(clusters[clusterIndex], source)
                clusterIndex += 1
                pending = nil
                rounds = 0
                beyondSample = false
                publish(force: false)
            }
            await cancelPendingBatchFetch()
            if dives == nil {
                publish(force: true)
                planDives(source)
            }
            try await dive(source)
            if completion == nil { planCompletion() }
            try await complete(source)
            await cancelPendingBatchFetch()
            phase = .finished
            publish(force: true)
        } catch {
            await cancelPendingBatchFetch()
            throw error
        }
    }
}
