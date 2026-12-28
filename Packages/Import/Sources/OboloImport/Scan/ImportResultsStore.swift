import Foundation
import Observation
import OSLog

/// What Import keeps of the last scan that ended, so the results screen comes back after a
/// relaunch: the suggestions and left-out merchants, the counts its header and footer show,
/// how and when the scan ended, what was added from it, and whether its results were seen.
///
/// The emails behind a row are kept as the row lists them
/// (subject, date, amount, excerpt), never a message body (`MailEvidence`'s `CodingKeys`);
/// for a file, its name in place of the subject, never its path, bytes or text.
/// Files without a match keep only their content key for counting retries.
public struct StoredImportResults: Codable, Sendable {
    /// A file with another version is not read, and is removed.
    public static let currentVersion = 1

    public enum Ending: String, Codable, Sendable {
        case finished, stopped, incomplete

        public var phase: MailFinder.Phase {
            switch self {
            case .finished: .finished
            case .stopped: .stopped
            case .incomplete: .incomplete
            }
        }

        /// How a scan in `phase` ended; nil while none has (nothing is stored then).
        public init?(_ phase: MailFinder.Phase) {
            switch phase {
            case .finished: self = .finished
            case .stopped: self = .stopped
            case .incomplete: self = .incomplete
            case .connect, .connecting, .scanning: return nil
            }
        }
    }

    /// The counts the header, the interruption notice and the footer show.
    public struct Counts: Codable, Equatable, Sendable {
        public var subjects = 0
        public var total = 0
        public var checked = 0
        public var inferred = 0
        public var skipped = 0
        public var remainingSeries = 0
        public var unavailableFolders = 0
        public var elapsed: TimeInterval = 0
        /// The accounts read, by name, for the header's tooltip.
        public var accounts: [String] = []
        /// Accounts whose folders Mail could not list: only their number is shown.
        public var skippedAccounts = 0
        /// Files read into the results. Absent from files kept before files could be read.
        public var files: Int? = nil

        public init(
            subjects: Int = 0,
            total: Int = 0,
            checked: Int = 0,
            inferred: Int = 0,
            skipped: Int = 0,
            remainingSeries: Int = 0,
            unavailableFolders: Int = 0,
            elapsed: TimeInterval = 0,
            accounts: [String] = [],
            skippedAccounts: Int = 0,
            files: Int? = nil
        ) {
            self.subjects = subjects
            self.total = total
            self.checked = checked
            self.inferred = inferred
            self.skipped = skipped
            self.remainingSeries = remainingSeries
            self.unavailableFolders = unavailableFolders
            self.elapsed = elapsed
            self.accounts = accounts
            self.skippedAccounts = skippedAccounts
            self.files = files
        }
    }

    public var version = Self.currentVersion
    public var ending: Ending
    public var endedAt: Date
    public var counts: Counts
    /// Why an incomplete scan stopped, as the notice above the list says it.
    public var error: String?
    public var candidates: [SubscriptionCandidate]
    public var dismissed: [DismissedMerchant]
    /// Candidate id → the library row Import added for it.
    public var added: [String: UUID]
    /// The scan ended while Import was not on screen, and Import has not been opened since.
    public var unseen: Bool
    /// The day the results were built as of, when it is not `endedAt` (a scan's window ends
    /// when it starts; files read later keep it). Rebuilding with files uses it, so a file
    /// never changes a mail row. Absent from files kept before files could be read.
    public var mailAsOf: Date? = nil
    /// Message-ID → the index in `counts.accounts` of the account the email was read from,
    /// for the emails in the results that have a Message-ID: VIEW ↗ opens each in its own
    /// Gmail account. An index, so the file holds no address beyond `counts.accounts`, and a
    /// removed account's placeholder there covers its emails too. Absent from files kept
    /// before it was recorded, and with no email to record: VIEW ↗ then falls back to the
    /// one Gmail account that holds every email, if there is one.
    public var messageAccounts: [String: Int]? = nil
    /// Omitted by older versions and when all files matched.
    var unmatchedFileKeys: Set<String>?

    public init(
        version: Int = Self.currentVersion,
        ending: Ending,
        endedAt: Date,
        counts: Counts,
        error: String?,
        candidates: [SubscriptionCandidate],
        dismissed: [DismissedMerchant],
        added: [String: UUID],
        unseen: Bool,
        mailAsOf: Date? = nil,
        messageAccounts: [String: Int]? = nil
    ) {
        self.version = version
        self.ending = ending
        self.endedAt = endedAt
        self.counts = counts
        self.error = error
        self.candidates = candidates
        self.dismissed = dismissed
        self.added = added
        self.unseen = unseen
        self.mailAsOf = mailAsOf
        self.messageAccounts = messageAccounts
    }
}

extension MailFinder {
    /// The finder's ended scan, ready to store; nil while no scan has ended, so nothing is
    /// stored while one runs, and never in a demo.
    /// `accountName` turns an account's name into what is kept: an email address only while
    /// its account is saved, so a forgotten account leaves no trace in the file.
    func storedResults(endedAt: Date, added: [String: UUID], unseen: Bool,
                       accountName: (String) -> String = { $0 }) -> StoredImportResults? {
        guard !isDemo, let ending = StoredImportResults.Ending(phase) else { return nil }
        let counts = StoredImportResults.Counts(
            subjects: subjectCount, total: total, checked: checked, inferred: inferred, skipped: skipped,
            remainingSeries: remainingSeries, unavailableFolders: unavailableFolders, elapsed: elapsed(at: endedAt),
            accounts: scanAccounts.map { accountName($0.account.name) }, skippedAccounts: skippedAccounts.count,
            files: filesRead > 0 ? filesRead : nil
        )
        var results = StoredImportResults(ending: ending, endedAt: endedAt, counts: counts, error: phase == .incomplete ? error : nil,
                                          candidates: candidates, dismissed: dismissed, added: added, unseen: unseen,
                                          mailAsOf: mailAsOf, messageAccounts: storedMessageAccounts())
        if !unmatchedFileKeys.isEmpty { results.unmatchedFileKeys = unmatchedFileKeys }
        return results
    }

    /// `messageAccounts`, for the emails the stored results list and accounts they count;
    /// nil with none.
    private func storedMessageAccounts() -> [String: Int]? {
        let listed = Set(ImportFileRules.evidence(of: LedgerResult(candidates: candidates, dismissed: dismissed))
            .map(\.messageID))
        let kept = messageAccounts.filter { listed.contains($0.key) && scanAccounts.indices.contains($0.value) }
        return kept.isEmpty ? nil : kept
    }
}

/// One versioned JSON file in Import's own folder of the app's Application Support: never
/// inside the library document, never where iCloud syncs, and left out of backups. Written
/// atomically. The folder is a parameter, so tests use a temporary one.
public struct ImportResultsStore: Sendable {
    public static let fileName = "import-results.json"

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public var fileURL: URL { directory.appendingPathComponent(Self.fileName, isDirectory: false) }

    /// `Application Support/Import` inside the app's own container. Only resolved: `save`
    /// creates the folders when results are first stored.
    public static func defaultDirectory() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("Import", isDirectory: true)
    }

    /// The stored results; nil with none. A file that does not decode, or has another
    /// version, is removed.
    public func load() -> StoredImportResults? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        struct Header: Decodable { let version: Int }
        let decoder = Self.decoder
        guard let header = try? decoder.decode(Header.self, from: data), header.version == StoredImportResults.currentVersion,
              let results = try? decoder.decode(StoredImportResults.self, from: data) else {
            remove()
            return nil
        }
        return results
    }

    public func save(_ results: StoredImportResults) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try Self.excludeFromBackup(directory)
        let data = try Self.encoder.encode(results)
        try data.write(to: fileURL, options: [.atomic])
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        // An atomic write replaces the file, so the flag goes on the new one each time.
        try Self.excludeFromBackup(fileURL)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private static func excludeFromBackup(_ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private static var encoder: JSONEncoder { JSONEncoder() }
    private static var decoder: JSONDecoder { JSONDecoder() }
}

/// Import's hold on its kept results, between the finder and the file: whether the results
/// on screen came from disk, whether they are unseen, and the day of the results on disk
/// for Settings › Data. `store` is nil in a demo, which never reads or writes it.
@MainActor @Observable
public final class ImportKeptResults {
    @ObservationIgnored public let store: ImportResultsStore?
    /// The container's scan reports (`-scanReports`), removed by Clear with the results.
    @ObservationIgnored public let reportsDirectory: URL?
    /// The results on screen were read back from disk: the day their scan ended, for the
    /// footer. Nil for results of a scan run since launch.
    public private(set) var storedEnd: Date?
    /// A scan ended while Import was not on screen, and Import has not been looked at since.
    public private(set) var unseen = false
    /// When the results on disk ended; nil with none kept. Settings › Data follows it.
    public private(set) var keptEnd: Date?
    /// When the results in memory ended; nil while none have.
    @ObservationIgnored private var endedAt: Date?
    /// What an account's name becomes in the file (`MailFinder.storedResults`).
    @ObservationIgnored public var storedAccountName: @MainActor (String) -> String = { $0 }

    public init(store: ImportResultsStore?, reportsDirectory: URL? = nil) {
        self.store = store
        self.reportsDirectory = reportsDirectory
    }

    /// At launch: shows the kept results in `finder` over its Start screen, and gives back
    /// what was added from them.
    func restore(into finder: MailFinder) -> [String: UUID] {
        guard let stored = store?.load() else { return [:] }
        keptEnd = stored.endedAt
        guard finder.phase == .connect else { return [:] }
        finder.showStored(stored)
        unseen = stored.unseen
        storedEnd = stored.endedAt
        endedAt = stored.endedAt
        return stored.added
    }

    /// A new scan: what is on disk stays until it ends.
    func scanStarted() {
        storedEnd = nil
        endedAt = nil
        unseen = false
    }

    /// The scan in `finder` ended: its results replace the kept ones.
    func scanEnded(at date: Date, unseen: Bool, finder: MailFinder, added: [String: UUID]) {
        endedAt = date
        storedEnd = nil
        self.unseen = unseen
        save(finder: finder, added: added)
    }

    /// The user looked at the results.
    func seen(finder: MailFinder, added: [String: UUID]) {
        guard unseen else { return }
        unseen = false
        save(finder: finder, added: added)
    }

    /// Writes the ended scan's results over the kept ones. Nothing while a scan runs, after
    /// Clear, or in a demo.
    func save(finder: MailFinder, added: [String: UUID]) {
        let name = storedAccountName
        guard let store, let endedAt,
              let results = finder.storedResults(endedAt: endedAt, added: added, unseen: unseen, accountName: { name($0) })
        else { return }
        do {
            try store.save(results)
            keptEnd = results.endedAt
        } catch {
            Self.log.error("Import results not stored. Error code: \((error as NSError).code, privacy: .public).")
        }
    }

    /// An email account was removed: its address leaves the kept results, which call it
    /// `placeholder` from now on. Its emails' record (`messageAccounts`) points at that
    /// placeholder from then on, so none opens in Gmail and no address is left behind.
    func forget(accountName: String, placeholder: String) {
        let target = SavedEmailAccount.id(for: accountName)
        guard let store, var results = store.load(),
              results.counts.accounts.contains(where: { SavedEmailAccount.id(for: $0) == target }) else { return }
        results.counts.accounts = results.counts.accounts.map { SavedEmailAccount.id(for: $0) == target ? placeholder : $0 }
        do {
            try store.save(results)
        } catch {
            Self.log.error("Import results not updated. Error code: \((error as NSError).code, privacy: .public).")
        }
    }

    /// Settings › Data's Clear: the file and the container's scan reports go, the done chip
    /// goes, and results of a scan that ended leave memory too (Import is back on its Start
    /// screen). A running scan or sign-in is left alone; false then.
    @discardableResult
    func clear(finder: MailFinder, removingReports: Bool = true) -> Bool {
        guard finder.phase != .scanning && finder.phase != .connecting else { return false }
        store?.remove()
        if removingReports, let reportsDirectory { try? FileManager.default.removeItem(at: reportsDirectory) }
        keptEnd = nil
        unseen = false
        storedEnd = nil
        endedAt = nil
        finder.clearEndedResults()
        return true
    }

    /// The demo's done chip (`-finderDemo backgroundDone`).
    func showDemoUnseen() {
        unseen = true
    }

    nonisolated private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview",
                                                category: "Import")
}
