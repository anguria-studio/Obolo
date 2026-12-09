import Foundation
import OboloCore

/// Everything needed to diagnose one scan offline: what was listed and by which search, how
/// it was clustered and sampled, what each message yielded, all evidence, the ledger's result
/// and where the time went. Written inside the app's container and never sent anywhere.
/// A plain Codable snapshot, built from a `MailScan` and independent of its logic.
public struct MailScanReport: Codable, Equatable, Sendable {
    static let currentVersion = 3

    struct Scope: Codable, Equatable, Sendable {
        var index: Int
        var logName: String
        var label: String
        var readsAllPDFs: Bool
        var channels: [String]?
        var listed: Int
        var implausible: Bool
    }

    struct Message: Codable, Equatable, Sendable {
        enum Outcome: String, Codable, Sendable {
            /// Read in full; `evidenceCount` pieces of evidence (0: nothing found).
            case read
            /// Not opened; evidence inferred from its cluster's sample. Also a message the completion
            /// pass read without finding anything (or failed to read): see `completionPass`.
            case inferred
            /// Inferred at first, then read in the completion pass, which replaced the inferred evidence
            /// (with nothing when the read found no billing: `completionPass` "readNothing").
            case readInCompletion
            /// In a settled cluster, not opened, nothing inferred.
            case unreadNothingInferred
            case skipped
            /// The sender was not on the channel of the only searches that found it.
            case outsideScope
            /// The scan stopped before reaching it.
            case notReached
        }

        var id: String
        var sender: String?
        var subject: String?
        var date: Date?
        var to: String?
        /// "logName · label" of each search that found it.
        var foundBy: [String]
        var cluster: Int?
        var outcome: Outcome
        var evidenceCount: Int
        var skipReason: String?
        // Version 2. Absent in older reports and for messages not read in full.
        var fetchSeconds: Double? = nil
        var extractSeconds: Double? = nil
        var bodyCharacters: Int? = nil
        // Version 3. The `MailExtraction.Route` its extraction took.
        var route: String? = nil
        /// Version 3. PDFs read with the message and the characters of text they gave.
        var pdfCount: Int? = nil
        var pdfCharacters: Int? = nil
        /// For a message the completion pass chose: "read" or "readNothing" (what the read found, or
        /// nothing, replaced the inferred evidence), "failed" (the inferred evidence stays),
        /// "notReached" (the scan stopped first).
        var completionPass: String? = nil
    }

    struct Cluster: Codable, Equatable, Sendable {
        var index: Int
        var key: String
        var priority: String
        var memberIDs: [String]
        var sampledIDs: [String]
        /// Ids read in each round; more than one round means triage asked for a second look.
        var rounds: [[String]]
        var secondRound: Bool
        var settled: Bool
        /// Version 3. For an intermediary's mail, what its sender address proved: "transactional"
        /// (read message by message) or "nothingFound" (its probe found nothing; settled unread).
        /// Nil for a direct sender, or an address not decided when the scan stopped.
        var address: String? = nil
    }

    struct Merchant: Codable, Equatable, Sendable {
        var name: String
        var key: String
        var domain: String?

        init(_ identity: MerchantIdentity) {
            name = identity.name
            key = identity.key
            domain = identity.domain
        }

        var identity: MerchantIdentity { MerchantIdentity(name: name, key: key, domain: domain) }
    }

    /// Every field of `MailEvidence`. Amounts are decimal strings so no precision is lost.
    struct Evidence: Codable, Equatable, Sendable {
        var id: String
        var messageID: String
        var date: Date
        var channel: String
        var merchant: Merchant
        var product: String?
        var kind: String
        var certainty: String
        var amount: String?
        var isIntroductoryAmount: Bool
        var currency: String?
        var statedCycle: String?
        var nextChargeDate: Date?
        var accessEnds: Date?
        var reference: String?
        var subscriptionReference: String?
        var paymentMethod: String?
        var excerpt: String
        var subject: String
        var sender: String
        var sourceURL: URL?

        init(_ evidence: MailEvidence) {
            id = evidence.id
            messageID = evidence.messageID
            date = evidence.date
            channel = evidence.channel.rawValue
            merchant = Merchant(evidence.merchant)
            product = evidence.product
            kind = evidence.kind.rawValue
            certainty = evidence.certainty.rawValue
            amount = evidence.amount.map { "\($0)" }
            isIntroductoryAmount = evidence.isIntroductoryAmount
            currency = evidence.currency
            statedCycle = evidence.statedCycle.map(MailScanReport.text)
            nextChargeDate = evidence.nextChargeDate
            accessEnds = evidence.accessEnds
            reference = evidence.reference
            subscriptionReference = evidence.subscriptionReference
            paymentMethod = evidence.paymentMethod
            excerpt = evidence.excerpt
            subject = evidence.subject
            sender = evidence.sender
            sourceURL = evidence.sourceURL
        }

        /// The evidence again, for replaying the ledger. Nil when a stored value is not
        /// one this build knows (a kind renamed since the report was written).
        var mailEvidence: MailEvidence? {
            guard let channel = MailEvidence.Channel(rawValue: channel), let kind = MailEvidence.Kind(rawValue: kind),
                  let certainty = MailEvidence.Certainty(rawValue: certainty) else { return nil }
            return MailEvidence(messageID: messageID, date: date, channel: channel, merchant: merchant.identity, product: product,
                                kind: kind, certainty: certainty, amount: amount.flatMap { Decimal(string: $0) },
                                isIntroductoryAmount: isIntroductoryAmount, currency: currency,
                                statedCycle: statedCycle.flatMap(MailScanReport.cycle), nextChargeDate: nextChargeDate,
                                accessEnds: accessEnds, reference: reference, subscriptionReference: subscriptionReference,
                                paymentMethod: paymentMethod, excerpt: excerpt, subject: subject, sender: sender, sourceURL: sourceURL)
        }
    }

    struct Candidate: Codable, Equatable, Sendable {
        var id: String
        var merchant: Merchant
        var product: String?
        var status: String
        var confidence: String
        var price: String?
        var currency: String?
        var cycle: String?
        var priceVaries: Bool
        var lastCharge: Date?
        var nextCharge: Date?
        var accessEnds: Date?
        var basis: String
        var evidenceIDs: [String]
    }

    struct Dismissed: Codable, Equatable, Sendable {
        var merchant: Merchant
        var reason: String
        var basis: String
        var evidenceIDs: [String]
    }

    struct Counts: Codable, Equatable, Sendable {
        var listed: Int
        var headersRead: Int
        var clusters: Int
        var clustersSettled: Int
        var fullReads: Int
        var plannedReads: Int
        var inferredMessages: Int
        var skipped: Int
        var outsideScope: Int
        var ownerReattributed: Int
        var ownerDropped: Int
        var quotaUnits: Int?
        /// The completion pass: messages it chose, messages it attempted, and suggestions it read for.
        /// Nil before the pass started and in older reports.
        var completionPlanned: Int? = nil
        var completionReads: Int? = nil
        var completionSuggestions: Int? = nil
        /// The dive into older mail: false when the source cannot list by sender (Apple Mail).
        var diveSupported: Bool? = nil
        var diveListed: Int? = nil
        var diveKept: Int? = nil
    }

    /// One suggestion's dive into its senders' older mail.
    struct Dive: Codable, Equatable, Sendable {
        var candidateID: String
        var merchant: String
        var senders: Int
        var periodStart: Date
        var periodEnd: Date
        var listed: Int
        var kept: Int
        /// The earliest message the dive kept: the new start of the series.
        var earliestKept: Date?
        /// "listCap" (more older mail than it lists), "years" (the series reaches the period start), or nil.
        var bound: String?
        var done: Bool
        /// Why the dive ended early (its listing failed), or nil. Absent in older reports.
        var failure: String? = nil
    }

    var version = MailScanReport.currentVersion
    var createdAt: Date
    /// "imap" or "appleMail".
    var source: String
    /// "complete", "stopped", "paused" or "incomplete".
    var outcome: String
    var asOf: Date
    var phase: String
    var modelAvailable: Bool?
    var elapsedSeconds: Double
    var timings: MailScan.Timings
    var counts: Counts
    var owner: MailOwner?
    var scopes: [Scope]
    var messages: [Message]
    /// Version 3, optional: the dives into older mail. Nil before they started and in older reports.
    var dives: [Dive]? = nil
    var clusters: [Cluster]
    var evidence: [Evidence]
    var candidates: [Candidate]
    var dismissed: [Dismissed]

    // MARK: Building

    @MainActor
    init(scan: MailScan, source: String, outcome: String, quotaUnits: Int? = nil, modelAvailable: Bool?, createdAt: Date = Date()) {
        self.createdAt = createdAt
        self.source = source
        self.outcome = outcome
        self.modelAvailable = modelAvailable
        asOf = scan.asOf
        phase = scan.phase.rawValue
        elapsedSeconds = MailScan.seconds(scan.elapsed)
        timings = scan.timings
        owner = scan.owner
        counts = Counts(listed: scan.found, headersRead: scan.headersRead, clusters: scan.clusters.count,
                        clustersSettled: scan.phase == .finished ? scan.clusters.count : scan.clusterIndex,
                        fullReads: scan.fullReads, plannedReads: scan.plannedReads, inferredMessages: scan.inferredMessages,
                        skipped: scan.skipped, outsideScope: scan.outsideScope, ownerReattributed: scan.ownerReattributed,
                        ownerDropped: scan.ownerDropped, quotaUnits: quotaUnits,
                        completionPlanned: scan.completion?.count, completionReads: scan.completion.map { _ in scan.completionAttempted },
                        completionSuggestions: scan.completion.map { _ in scan.completionSuggestions },
                        diveSupported: scan.dives.map { _ in scan.diveSupported },
                        diveListed: scan.dives.map { $0.reduce(0) { $0 + $1.listed.count } },
                        diveKept: scan.dives.map { _ in scan.dived.count })
        let dates = scan.headers.mapValues(\.date)
        dives = scan.dives.map { items in
            items.map { item in
                Dive(candidateID: item.candidateID, merchant: item.merchant, senders: item.senders.count,
                     periodStart: item.period.start, periodEnd: item.period.end, listed: item.listed.count, kept: item.kept.count,
                     earliestKept: item.kept.first.flatMap { dates[$0] },
                     bound: item.listCapReached ? "listCap" : item.reachedYears(dates) ? "years" : nil, done: item.done,
                     failure: item.failure)
            }
        }
        scopes = scan.scopes.enumerated().map { index, scope in
            Scope(index: index, logName: scope.logName, label: scope.label, readsAllPDFs: scope.readsAllPDFs,
                  channels: scope.channels.map { $0.map(\.rawValue).sorted() }, listed: scan.listedPerScope[index],
                  implausible: scan.implausibleScopes.contains(index))
        }
        let settledCount = scan.phase == .finished ? scan.clusters.count : scan.clusterIndex
        var clusterOf: [String: Int] = [:]
        clusters = scan.clusters.enumerated().map { index, cluster in
            for header in cluster.headers { clusterOf[header.id] = index }
            let rounds = scan.clusterRounds[index] ?? []
            return Cluster(index: index, key: cluster.key, priority: "\(scan.priorities[index])",
                           memberIDs: cluster.headers.map(\.id), sampledIDs: MailTriage.sample(cluster).map(\.id),
                           rounds: rounds, secondRound: rounds.count > 1, settled: index < settledCount,
                           address: cluster.headers.first.flatMap { MailTriage.intermediaryAddress($0.sender) }
                               .flatMap { scan.addressStates[$0] }.flatMap(Self.text))
        }
        var inferredCount: [String: Int] = [:]
        for item in scan.inferred { inferredCount[item.messageID, default: 0] += 1 }
        let completion = Set(scan.completion ?? [])
        messages = scan.ids.map { id in
            let header = scan.headers[id]
            let cluster = clusterOf[id]
            let outcome: Message.Outcome
            var count = 0
            var completionPass: String?
            if completion.contains(id) {
                if let found = scan.read[id] {
                    outcome = .readInCompletion
                    count = found.count
                    completionPass = found.isEmpty ? "readNothing" : "read"
                } else {
                    outcome = .inferred
                    count = inferredCount[id] ?? 0
                    completionPass = scan.failureReasons[id] != nil ? "failed" : "notReached"
                }
            } else if scan.failureReasons[id] != nil {
                outcome = .skipped
            } else if scan.outside.contains(id) {
                outcome = .outsideScope
            } else if let found = scan.read[id] {
                outcome = .read
                count = found.count
            } else if let inferred = inferredCount[id] {
                outcome = .inferred
                count = inferred
            } else if let cluster, cluster < settledCount {
                outcome = .unreadNothingInferred
            } else if scan.dived.contains(id), scan.phase == .finished {
                outcome = .unreadNothingInferred
            } else {
                outcome = .notReached
            }
            return Message(id: id, sender: header?.sender, subject: header?.subject, date: header?.date,
                           to: header.map(\.to).flatMap { $0.isEmpty ? nil : $0 },
                           foundBy: scan.dived.contains(id) ? ["olderMail"] :
                               (scan.foundBy[id] ?? []).map { "\(scan.scopes[$0].logName) · \(scan.scopes[$0].label)" },
                           cluster: cluster, outcome: outcome, evidenceCount: count, skipReason: scan.failureReasons[id],
                           fetchSeconds: scan.messageTimings[id]?.fetchSeconds, extractSeconds: scan.messageTimings[id]?.extractSeconds,
                           bodyCharacters: scan.messageTimings[id]?.bodyCharacters, route: scan.messageTimings[id]?.route,
                           pdfCount: scan.messageTimings[id]?.pdfCount, pdfCharacters: scan.messageTimings[id]?.pdfCharacters,
                           completionPass: completionPass)
        }
        evidence = scan.evidence.map(Evidence.init)
        candidates = scan.result.candidates.map { candidate in
            Candidate(id: candidate.id, merchant: Merchant(candidate.merchant), product: candidate.product,
                      status: candidate.status.rawValue, confidence: "\(candidate.confidence)",
                      price: candidate.price.map { "\($0)" }, currency: candidate.currency,
                      cycle: candidate.cycle.map(Self.text), priceVaries: candidate.priceVaries,
                      lastCharge: candidate.lastCharge, nextCharge: candidate.nextCharge, accessEnds: candidate.accessEnds,
                      basis: candidate.basis, evidenceIDs: candidate.evidence.map(\.id))
        }
        dismissed = scan.result.dismissed.map { item in
            Dismissed(merchant: Merchant(item.merchant), reason: item.reason.rawValue, basis: item.basis,
                      evidenceIDs: item.evidence.map(\.id))
        }
    }

    // MARK: Cycles

    static func text(_ state: MailTriage.AddressState) -> String? {
        switch state {
        case .transactional: "transactional"
        case .nothingFound: "nothingFound"
        case .probe: nil
        }
    }

    static func text(_ cycle: BillingCycle) -> String {
        switch cycle {
        case .weekly: "weekly"
        case .everyFourWeeks: "everyFourWeeks"
        case .monthly: "monthly"
        case .quarterly: "quarterly"
        case .yearly: "yearly"
        case .everyTwoYears: "everyTwoYears"
        case .custom(let months): "custom:\(months)"
        }
    }

    static func cycle(_ text: String) -> BillingCycle? {
        switch text {
        case "weekly": .weekly
        case "everyFourWeeks": .everyFourWeeks
        case "monthly": .monthly
        case "quarterly": .quarterly
        case "yearly": .yearly
        case "everyTwoYears": .everyTwoYears
        default: text.hasPrefix("custom:") ? Int(text.dropFirst(7)).map { .custom(months: $0) } : nil
        }
    }

    // MARK: Files

    static let keep = 5

    /// ISO 8601 in UTC with milliseconds.
    private static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(dateStyle.format(date))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try dateStyle.parse(try decoder.singleValueContainer().decode(String.self))
        }
        return decoder
    }

    static func decode(_ data: Data) throws -> MailScanReport {
        try decoder().decode(MailScanReport.self, from: data)
    }

    /// `-scanReports` (or `-scanReports YES`): every scan writes this report, which holds the
    /// sender, subject, recipient and date of each matched message, into the container's
    /// ScanReports folder. A development aid for tuning the scan, off by default.
    public nonisolated static var isRequested: Bool {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.lastIndex(of: "-scanReports") {
            let next = index + 1 < args.count ? args[index + 1].lowercased() : nil
            if let next, ["no", "false", "0"].contains(next) { return false }
            return true
        }
        return UserDefaults.standard.bool(forKey: "scanReports")
    }

    /// Where a scan writes its report inside the container: the default folder with
    /// `-scanReports`, else nowhere.
    public static func containerDirectory(requested: Bool = isRequested) -> URL? {
        requested ? try? defaultDirectory() : nil
    }

    /// Application Support/ScanReports inside the app's container. Only resolved: nothing is
    /// created until a report is written (`write(_:to:prune:)` makes the folders).
    public static func defaultDirectory() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("ScanReports", isDirectory: true)
    }

    static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        return "scan-\(formatter.string(from: date)).json"
    }

    var fileName: String { Self.fileName(for: createdAt) }

    /// Writes the report readable only by this user. In the container, only the newest `keep`
    /// reports are kept; a folder the user chose is never pruned.
    @discardableResult
    func write(to directory: URL, prune: Bool = true) throws -> URL {
        try write(Self.encoder().encode(self), to: directory, prune: prune)
    }

    @discardableResult
    func write(_ data: Data, to directory: URL, prune: Bool) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let url = directory.appendingPathComponent(fileName)
        // Create directly with 0o600 permissions inside the 0o700 folder, then rename atomically,
        // avoiding any brief default-umask (0o644) window for PII.
        let temp = directory.appendingPathComponent(".tmp-\(UUID().uuidString)")
        guard manager.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
            try manager.moveItem(at: temp, to: url)
        } catch {
            try? manager.removeItem(at: temp)
            throw error
        }
        guard prune else { return url }
        let reports = try manager.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("scan-") && $0.hasSuffix(".json") }.sorted(by: >)
        for name in reports.dropFirst(Self.keep) {
            try? manager.removeItem(at: directory.appendingPathComponent(name))
        }
        return url
    }
}

/// Writes reports to the container and, when the user chose one, to an export folder outside
/// it. Independent of bookmarks: the caller resolves the folder and grants access around `write`.
enum ScanReportWriter {
    struct Outcome: Sendable {
        /// The container copy, nil when it could not be written.
        var container: URL?
        /// The export copy, nil when no folder was given or it could not be written.
        var exported: URL?
        var exportFailed: Bool
    }

    /// Encodes once and writes both copies. A folder that cannot be written leaves the
    /// container copy alone; the failure is only reported back, never thrown.
    static func write(_ report: MailScanReport, container: URL?, export: URL?,
                      access: (URL, () throws -> URL) throws -> URL = { _, write in try write() }) -> Outcome {
        guard let data = try? MailScanReport.encoder().encode(report) else {
            return Outcome(container: nil, exported: nil, exportFailed: export != nil)
        }
        let saved = container.flatMap { try? report.write(data, to: $0, prune: true) }
        guard let export else { return Outcome(container: saved, exported: nil, exportFailed: false) }
        let exported = try? access(export) { try report.write(data, to: export, prune: false) }
        return Outcome(container: saved, exported: exported, exportFailed: exported == nil)
    }
}

/// The folder the user chose for reports, kept as a security-scoped bookmark.
public struct ReportFolderBookmark {
    public static let defaultsKey = "MailScanReportFolderBookmark"
    public var defaults: UserDefaults = .standard

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public enum Resolution: Equatable {
        case none
        case folder(URL)
        /// The bookmark no longer resolves to a usable folder; it was cleared.
        case stale
    }

    #if os(macOS)
    private static let creationOptions: URL.BookmarkCreationOptions = .withSecurityScope
    private static let resolutionOptions: URL.BookmarkResolutionOptions = .withSecurityScope
    #else
    private static let creationOptions: URL.BookmarkCreationOptions = []
    private static let resolutionOptions: URL.BookmarkResolutionOptions = []
    #endif

    public func save(_ folder: URL) throws {
        let data = try folder.bookmarkData(options: Self.creationOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(data, forKey: Self.defaultsKey)
    }

    public func clear() { defaults.removeObject(forKey: Self.defaultsKey) }

    public func resolve() -> Resolution {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return .none }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: Self.resolutionOptions, relativeTo: nil,
                                 bookmarkDataIsStale: &stale), !stale else {
            clear()
            return .stale
        }
        return .folder(url)
    }

    /// Runs `body` with access to the bookmarked folder.
    static func withAccess(to folder: URL, _ body: () throws -> URL) throws -> URL {
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        return try body()
    }
}
