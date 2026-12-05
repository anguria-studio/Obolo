import Foundation
import FoundationModels
import Observation
import OSLog

/// Import from email: signs in to the chosen accounts over IMAP and reads them all, over the
/// same two-year window, in one scan whose evidence feeds one ledger. Owned by the app for as
/// long as it runs, so a scan keeps going, and its results stay, while the window shows
/// another screen. (The Apple Mail reader that came before is kept below, switched off.)
@MainActor @Observable
final class MailFinder {
    /// `connect`: nothing read yet (the Start screen). `connecting`: signing in to the email
    /// accounts and listing their folders.
    enum Phase { case connect, connecting, scanning, finished, stopped, incomplete }
    var phase: Phase = .connect
    /// Every account Mail listed.
    private(set) var accounts: [MailAccount] = []
    /// The accounts this scan reads, with the folders their catalogs chose.
    private(set) var scanAccounts: [MailScanAccount] = []
    /// Accounts whose folder list Mail could not give. The scan reads the others.
    private(set) var skippedAccounts: [MailAccount] = []
    var unavailableFolders = 0
    /// One reader per account: a reader's script keeps the folder references of one account.
    @ObservationIgnored private var readers: [String: MailReader] = [:]
    var detail = ""
    var error: String?
    /// Apple Mail: messages whose subject was checked.
    var subjectCount = 0
    var dateRange = ""
    /// Messages the searches found, deduplicated.
    var total = 0
    /// Messages read in full and analyzed on this Mac.
    var checked = 0
    /// Messages not opened whose evidence was inferred from similar messages of the same sender.
    var inferred = 0
    var skipped = 0
    /// Series of similar messages not yet checked when the scan stopped.
    private(set) var remainingSeries = 0
    /// What the running scan is doing, for the status line.
    private(set) var step: MailFinderPresentation.ScanStep = .listing
    private(set) var skipReasons: [String: Int] = [:]
    private(set) var candidates: [SubscriptionCandidate] = []
    private(set) var dismissed: [DismissedMerchant] = []
    /// Full reads the sampling plan expects while messages are read; 0 before that is known.
    private(set) var readsPlanned = 0
    /// Scan time of the runs that have ended.
    private(set) var elapsedBeforeRun: TimeInterval = 0
    /// When the running scan started. Nil while no scan runs.
    private(set) var runStartedAt: Date?
    /// Synthetic state for looking at Import without mail (`-finderDemo`). While set,
    /// nothing reads mail or touches the report folder.
    private(set) var isDemo = false
    /// What Allow access and New scan do in the demo: run the demo's simulated scan.
    @ObservationIgnored var onDemoScan: (() -> Void)?
    var modelAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }
    private final class ActivityLease: @unchecked Sendable {
        let token: NSObjectProtocol
        init(reason: String) {
            token = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
        }
        deinit { ProcessInfo.processInfo.endActivity(token) }
    }

    nonisolated private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "MailScan")
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var scanActivity: ActivityLease?
    /// The scan whose updates this finder shows. Updates from a replaced scan are ignored.
    @ObservationIgnored private var currentScan: MailScan?

    // Files the user chose. Their evidence joins the mail's in one ledger (`applyResults`).

    /// Files read this session, in the order they were read, with what each gave. The same
    /// content chosen again counts once and is not listed again.
    private(set) var files: [ImportedFile] = []
    /// How far a read of chosen files is; nil while none runs.
    private(set) var fileReading: MailFinderPresentation.FilesReading?
    /// The names of the files being read, in the order they are read; empty while none
    /// runs. Names only, for the source row and the status line.
    private(set) var fileReadingNames: [String] = []
    /// When the read under way began: the moment the files were dropped or chosen, before
    /// any was opened. The clock and the tick bar's sweep count from it. Nil while none runs.
    private(set) var fileReadStartedAt: Date?
    /// Files beyond the 200 one pick reads, left out of the last read.
    private(set) var filesLeftOut = 0
    /// Evidence from the files read this session, and after a new scan, from the files kept
    /// with the last results. A mail scan never drops it.
    @ObservationIgnored private(set) var fileEvidence: [MailEvidence] = []
    /// Files counted in results kept from an earlier launch.
    private(set) var storedFiles = 0
    /// The results kept from an earlier launch, and every message behind them, to rebuild
    /// from when files are added. Nil once a scan runs.
    @ObservationIgnored private var stored: (result: LedgerResult, evidence: [MailEvidence], asOf: Date?)?
    /// The day the mail's results on screen were built as of (the scan's): a rebuild with
    /// files uses it, so adding a file never changes a mail row. Nil with no mail results.
    @ObservationIgnored private(set) var mailAsOf: Date?
    /// Message-ID → the index in `scanAccounts` of the account the message was read from, for
    /// the emails behind the results: VIEW ↗ opens each in its own account
    /// (`MailFinderPresentation.gmailAccount(for:in:)`). An index, never an address, so a
    /// removed account's placeholder in `scanAccounts` covers its messages too. Kept with the
    /// results; empty for results kept by an earlier build, and for files.
    private(set) var messageAccounts: [String: Int] = [:]
    /// The running email scan, and where it says each listed message was read from. Dropped as
    /// the scan ends, with the listings it holds.
    @ObservationIgnored private var scanMessageAccount: (scan: MailScan, account: @MainActor (String) -> Int?)?
    @ObservationIgnored private var fileWork: Task<Void, Never>?
    /// What Import showed before the files were read, to return to as they end.
    @ObservationIgnored private var phaseBeforeFiles: Phase = .connect
    /// Synchronous outcome emitted whenever an email scan or file read finishes, stops, or fails.
    struct ReadEnded: Equatable, Sendable {
        var ending: StoredImportResults.Ending
        var files: Bool
        var readCount: Int
    }

    /// The last read was of files, not Mail: the done chip and the notification say so.
    private(set) var lastReadWasFiles = false
    /// How the last email scan or file read ended, independent of prior results restored beneath it.
    private(set) var lastReadEnding: StoredImportResults.Ending?
    /// Invoked synchronously on `@MainActor` whenever a scan or file read ends.
    @ObservationIgnored var onReadEnded: ((ReadEnded) -> Void)?
    /// Reads chosen files. Tests inject one whose extraction never calls the model.
    @ObservationIgnored var fileReader = ImportFileReader.onDevice

    deinit {
        work?.cancel()
        fileWork?.cancel()
    }

    /// Files whose content was read, kept ones included: "and 2 files".
    var filesRead: Int { storedFiles + files.filter(\.outcome.wasRead).count }
    /// The results include a Mail scan (live or kept).
    var hasMail: Bool { !scanAccounts.isEmpty }
    /// Files were read into the results, this session or kept.
    var hasFileResults: Bool { storedFiles > 0 || !files.isEmpty }

    var scanSummary: String {
        let read = checked == 1 ? "1 message read" : "\(checked) messages read"
        let subjects = subjectCount == 1 ? "subject" : "subjects"
        return "\(subjectCount) \(subjects) checked · \(total) billing \(total == 1 ? "match" : "matches") · \(read) on this Mac"
    }

    var suggestionCount: String {
        candidates.count == 1 ? "1 suggestion" : "\(candidates.count) suggestions"
    }

    // MARK: Email

    /// A sign-in that failed before the scan: which account, and why.
    struct SignInFailure: Error {
        /// The index in the accounts the scan was started with.
        let account: Int
        let error: Error
    }

    /// Signs in to the accounts and lists their folders: `EmailImport.prepare`, naming the
    /// account that failed. Tests inject a scripted one.
    @ObservationIgnored var emailPreparer: @MainActor ([EmailAccount], Date) async throws -> EmailScanPlan = { accounts, now in
        try await EmailImport.prepareNamingAccount(accounts: accounts, now: now)
    }
    /// The addresses the current or last email scan read. Never a password.
    private(set) var emailAddresses: [String] = []

    /// What Import showed before a sign-in began: a sign-in that fails or is stopped goes
    /// back to it, with the results, the error and the status line as they were.
    @ObservationIgnored private var beforeSignIn: (phase: Phase, detail: String) = (.connect, "")

    /// Scan, Scan all and New scan: signs in to every account, then reads them together in
    /// one scan with one list. Nothing on screen or kept is replaced until every account has
    /// signed in: then `onReady` runs, just before the scan starts. A sign-in that fails
    /// calls `onFailure` and leaves the last results exactly as they were; so does Stop.
    func startEmail(_ accounts: [EmailAccount], onReady: @escaping @MainActor () -> Void = {},
                    onFailure: @escaping @MainActor (SignInFailure) -> Void = { _ in }) {
        if isDemo {
            onReady()
            onDemoScan?()
            return
        }
        guard !accounts.isEmpty, phase != .scanning, fileReading == nil else { return }
        // A sign-in already under way gives way to this one, and keeps what it would go back to.
        let before = phase == .connecting ? beforeSignIn : (phase, detail)
        work?.cancel()
        work = nil
        beforeSignIn = before
        detail = "Signing in…"
        phase = .connecting
        let now = Date()
        let preparer = emailPreparer
        work = Task {
            let plan: EmailScanPlan
            do {
                plan = try await preparer(accounts, now)
            } catch {
                guard !Task.isCancelled else { return }
                Self.log.error("Email sign-in or folder listing failed before the scan.")
                restoreBeforeSignIn()
                work = nil
                let failure = error as? SignInFailure ?? SignInFailure(account: 0, error: error)
                onFailure(failure)
                return
            }
            guard !Task.isCancelled else {
                await plan.close()
                return
            }
            // Every account signed in: from here the new scan replaces the last results.
            keepFilesForNewScan()
            lastReadWasFiles = false
            clearResults()
            skippedAccounts = []
            unavailableFolders = 0
            readers = [:]
            error = nil
            emailAddresses = accounts.map(\.address)
            let read = accounts.map { MailAccount(id: $0.address, name: $0.address, address: $0.address) }
            self.accounts = read
            scanAccounts = read.map { MailScanAccount(account: $0, mailboxes: []) }
            onReady()
            await runEmailScan(plan, asOf: now)
            // The connections, and the passwords they hold, go with the plan as this task ends.
            await plan.close()
        }
    }

    /// Back to how Import was before the sign-in.
    private func restoreBeforeSignIn() {
        phase = beforeSignIn.phase
        detail = beforeSignIn.detail
        beforeSignIn = (.connect, "")
    }

    private func runEmailScan(_ plan: EmailScanPlan, asOf: Date) async {
        let lastDay = plan.window.end.addingTimeInterval(-1)
        dateRange = [plan.window.start, lastDay].map { $0.formatted(date: .abbreviated, time: .omitted) }.joined(separator: " – ")
        detail = "Listing…"
        phase = .scanning
        runStartedAt = Date()
        beginScanActivity()
        Task.detached(priority: .utility) { MailExtraction.prewarmSession() }
        Self.log.notice("Email scan started. Accounts: \(plan.sessions.count). Listings: \(plan.scopes.count).")
        let scan = MailScan(scopes: plan.scopes, asOf: asOf)
        scanMessageAccount = (scan, plan.messageAccount)
        defer { if scanMessageAccount?.scan === scan { scanMessageAccount = nil } }
        attach(scan)
        do {
            try await scan.run(using: plan.source)
            try Task.checkCancellation()
            finish(scan, source: "imap", outcome: "complete", quotaUnits: nil)
            endRun()
            phase = .finished
            notifyReadEnded(ending: .finished, files: false, readCount: checked)
        } catch {
            if currentScan === scan { scan.publishNow() }
            finish(scan, source: "imap", outcome: Task.isCancelled ? "stopped" : "incomplete", quotaUnits: nil)
            guard !Task.isCancelled else { return }
            Self.log.error("Email scan incomplete. Messages read: \(self.checked).")
            self.error = error.localizedDescription
            endRun()
            phase = .incomplete
            notifyReadEnded(ending: .incomplete, files: false, readCount: checked)
        }
    }

    private func notifyReadEnded(ending: StoredImportResults.Ending, files: Bool, readCount: Int) {
        lastReadEnding = ending
        onReadEnded?(ReadEnded(ending: ending, files: files, readCount: readCount))
    }

    // MARK: Apple Mail (switched off)

    /// The Apple Mail reader: asks Mail for its accounts and their folders, then reads them
    /// all. Switched off in this preview: nothing calls it, and the app no longer has the
    /// Automation entitlement it needs. Kept until email has worked on a real account.
    private func startAppleMail() {
        if isDemo {
            onDemoScan?()
            return
        }
        cancel()
        work = nil
        keepFilesForNewScan()
        lastReadWasFiles = false
        clearResults()
        accounts = []
        scanAccounts = []
        skippedAccounts = []
        unavailableFolders = 0
        readers = [:]
        error = nil
        detail = "Waiting for Mail…"
        phase = .connecting
        work = Task {
            do {
                try await prepareAccounts()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                Self.log.error("Mail access or folder check failed before the scan.")
                phase = .connect
                // What the files gave stays on screen (`MailFinderPresentation.screen`).
                applyResults()
                return
            }
            await runScan()
        }
    }

    /// The accounts, then each account's folder catalog, checked by name with the same
    /// references the scan reads with. This asks only for names and never reads a message.
    private func prepareAccounts() async throws {
        let found = try await MailReader().fetch(["accounts"], as: [MailAccount].self)
        try Task.checkCancellation()
        guard !found.isEmpty else {
            throw FinderError("Mail has no accounts yet. Add one in Mail, let it finish syncing, then try again.")
        }
        accounts = found
        var ready = [MailScanAccount]()
        var skipped = [MailAccount]()
        var unavailable = 0
        var firstFailure: Error?
        for (index, account) in found.enumerated() {
            detail = found.count == 1 ? "Checking folders…" : "Checking folders · \(index + 1) of \(found.count) accounts"
            let reader = MailReader()
            do {
                let catalog = try await reader.fetch(["mailboxes", account.id], as: MailboxCatalog.self)
                let selected = ScanMailbox.select(from: catalog.folders)
                guard !selected.isEmpty else { throw FinderError("Apple Mail hasn’t exposed a searchable folder for this account yet.") }
                let names = try await reader.fetch(["checkFolders", account.id] + selected.map { String($0.handle) }, as: [String].self)
                guard names == selected.map(\.label) else { throw FinderError("The folders changed in Apple Mail. Try again.") }
                try Task.checkCancellation()
                readers[account.id] = reader
                unavailable += catalog.unavailable
                ready.append(MailScanAccount(account: account, mailboxes: selected))
            } catch {
                if Task.isCancelled || error is CancellationError { throw error }
                skipped.append(account)
                firstFailure = firstFailure ?? error
                Self.log.error("Folder check failed for one account; it is skipped.")
            }
        }
        guard !ready.isEmpty else {
            throw firstFailure ?? FinderError("Apple Mail hasn’t exposed a searchable folder yet. Let Mail finish syncing, then try again.")
        }
        scanAccounts = ready
        skippedAccounts = skipped
        unavailableFolders = unavailable
        let folders = ready.reduce(0) { $0 + $1.mailboxes.count }
        Self.log.notice("Folder check complete. Accounts: \(ready.count). Skipped: \(skipped.count). Folders: \(folders). Unavailable branches: \(unavailable).")
    }

    private func runScan() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let window = MailScanWindow(now: Date(), calendar: calendar)
        clearResults()
        dateRange = window.label
        detail = "Listing…"
        phase = .scanning
        runStartedAt = Date()
        beginScanActivity()
        Task.detached(priority: .utility) { MailExtraction.prewarmSession() }
        Self.log.notice("Scan started. Range: \(Int(window.start.timeIntervalSince1970)) through \(Int(window.end.timeIntervalSince1970)).")
        do {
            try await scanMail(window: window)
            try Task.checkCancellation()
            endRun()
            phase = .finished
        } catch {
            guard !Task.isCancelled else { return }
            Self.log.error("Scan incomplete. Messages read: \(self.checked).")
            self.error = error.localizedDescription
            endRun()
            phase = .incomplete
        }
    }

    /// The same for a read of chosen files.
    fileprivate func beginFileActivity() {
        scanActivity = ActivityLease(reason: "Reading files for subscriptions")
    }

    /// Prevents macOS App Nap and idle sleep from stalling an active scan.
    private func beginScanActivity() {
        scanActivity = ActivityLease(reason: "Scanning mailbox for subscriptions")
    }

    fileprivate func endScanActivity() {
        scanActivity = nil
    }

    /// Adds the running scan's time to the elapsed total.
    private func endRun() {
        endScanActivity()
        if let runStartedAt { elapsedBeforeRun += Date().timeIntervalSince(runStartedAt) }
        runStartedAt = nil
    }

    /// Seconds the scan has run. While files are read, the seconds of this read alone, from
    /// the drop or the pick: an earlier scan's time is not the read's. Once the read ends the
    /// results' time is as it was before it.
    func elapsed(at now: Date) -> TimeInterval {
        if let fileReadStartedAt { return max(0, now.timeIntervalSince(fileReadStartedAt)) }
        return elapsedBeforeRun + (runStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    private func clearResults() {
        currentScan = nil
        stored = nil
        mailAsOf = nil
        messageAccounts = [:]
        scanMessageAccount = nil
        lastReport = nil
        hasReport = false
        candidates = []
        dismissed = []
        dateRange = ""
        subjectCount = 0
        checked = 0
        total = 0
        inferred = 0
        skipped = 0
        remainingSeries = 0
        step = .listing
        skipReasons = [:]
        readsPlanned = 0
        elapsedBeforeRun = 0
        runStartedAt = nil
    }

    /// Shows `scan`'s progress and results in this finder from now on.
    private func attach(_ scan: MailScan) {
        currentScan = scan
        scan.onUpdate = { [weak self] scan, resultChanged in
            guard let self, self.currentScan === scan else { return }
            self.show(scan, resultChanged: resultChanged)
        }
        scan.onSkip = { [weak self, weak scan] error in
            guard let self, let scan, self.currentScan === scan else { return }
            self.recordSkip(error)
        }
        show(scan, resultChanged: true)
    }

    private func show(_ scan: MailScan, resultChanged: Bool) {
        if phase == .scanning { detail = scan.status }
        subjectCount = scan.examined
        total = scan.found
        checked = scan.fullReads
        inferred = scan.inferredMessages
        skipped = scan.skipped
        skipReasons = scan.skipReasons
        remainingSeries = scan.phase == .messages ? scan.remainingClusters : 0
        readsPlanned = scan.phase == .messages ? max(scan.plannedReads, scan.fullReads) : 0
        step = switch scan.phase {
        case .listing: .listing
        case .headers: .headers(done: min(scan.headerIndex, scan.ids.count), of: scan.ids.count)
        case .messages:
            if scan.completion != nil { .completing }
            else if let dives = scan.dives { .lookingBack(dives.count) }
            else { .reading }
        case .finished: .reading
        }
        if resultChanged { applyResults() }
    }

    /// The list on screen: the mail's results (the running scan's, or those kept on disk),
    /// rebuilt in one ledger with the files' evidence when the files add something. With no
    /// file evidence it is the mail's results exactly.
    private func applyResults() {
        let scan = currentScan
        let kept = stored
        let mail = scan?.result ?? kept?.result ?? LedgerResult(candidates: [], dismissed: [])
        mailAsOf = scan?.asOf ?? kept?.asOf
        // Files alone are built as of now.
        let result = ImportFileRules.result(mail: mail, mailEvidence: { scan?.evidence ?? kept?.evidence ?? [] },
                                            files: fileEvidence, asOf: mailAsOf ?? Date())
        candidates = result.candidates
        dismissed = result.dismissed
        recordMessageAccounts(scan: scan, result: result)
    }

    /// While an email scan runs, which account each email behind the results was read from.
    /// Afterwards the record stays as it was: files read later add no email to it.
    private func recordMessageAccounts(scan: MailScan?, result: LedgerResult) {
        guard let scan, let record = scanMessageAccount, record.scan === scan else { return }
        var recorded = [String: Int]()
        for item in ImportFileRules.evidence(of: result)
        where item.file == nil && MailFinderPresentation.hasMessageID(item.messageID) {
            if let index = record.account(item.messageID) { recorded[item.messageID] = index }
        }
        if recorded != messageAccounts { messageAccounts = recorded }
    }

    // MARK: Apple Mail

    private func scanMail(window: MailScanWindow) async throws {
        let accounts = scanAccounts
        let readers = readers
        let searches = AppleMailSearch.plan(months: window.months, accounts: accounts)
        let names = Dictionary(accounts.map { ($0.account.id, $0.account.name) }, uniquingKeysWith: { first, _ in first })
        let scopes = searches.map { search in
            let place = accounts.count > 1 ? "\(names[search.accountID] ?? "") · \(search.mailbox.label)" : search.mailbox.label
            return MailScan.Scope(label: "\(search.period.start.formatted(.dateTime.month(.wide).year())) in \(place)", logName: "appleMail")
        }
        let reader: @MainActor @Sendable (String) throws -> MailReader = { accountID in
            guard let reader = readers[accountID] else { throw FinderError("Apple Mail could no longer locate this account. Start a new scan.") }
            return reader
        }
        let located = AppleMailIndex()
        let folders = AppleMailSearch.diveFolders(accounts)
        var listOlder: (@MainActor (String, DateInterval, String?) async throws -> MailScan.Page)?
        if !folders.isEmpty {
            listOlder = { sender, period, token in
                let index = token.flatMap(Int.init) ?? 0
                guard folders.indices.contains(index) else { return MailScan.Page(ids: [], nextToken: nil) }
                let (accountID, box) = folders[index]
                let bounds = [period.start, period.end].map { String(Int($0.timeIntervalSince1970)) }
                let rows = try await reader(accountID).fetch(["senderHeaders", accountID] + bounds + [String(box.handle), sender],
                                                             as: [MailHeader].self)
                let entries = AppleMailListing.diveEntries(rows, mailbox: box, account: accountID, fetched: Date())
                for entry in entries where located.entries[entry.header.id] == nil { located.entries[entry.header.id] = entry }
                let next = index + 1 < folders.count ? String(index + 1) : nil
                return MailScan.Page(ids: entries.map(\.header.id), headers: entries.map(\.header), nextToken: next, examined: rows.count)
            }
        }
        let owners = accounts.map { MailScan.Source.Owner(address: $0.account.address, name: $0.account.fullName) }
        let source = MailScan.Source(
            list: { index, _ in
                let search = searches[index]
                let bounds = [search.period.start, search.period.end].map { String(Int($0.timeIntervalSince1970)) }
                let rows = try await reader(search.accountID).fetch(["headers", search.accountID] + bounds + [String(search.mailbox.handle)],
                                                                    as: [MailHeader].self)
                let entries = AppleMailListing.entries(rows, mailbox: search.mailbox, account: search.accountID, fetched: Date())
                for entry in entries where located.entries[entry.header.id] == nil { located.entries[entry.header.id] = entry }
                return MailScan.Page(ids: entries.map(\.header.id), headers: entries.map(\.header), examined: rows.count)
            },
            header: { messageID in
                guard let entry = located.entries[messageID] else { throw FinderError("Apple Mail could no longer locate this message.") }
                return entry.header
            },
            message: { messageID, _ in
                guard let entry = located.entries[messageID], let accountID = entry.accountID else {
                    throw FinderError("Apple Mail could no longer locate this message.")
                }
                var message = try await reader(accountID).fetch(["message", accountID, entry.localID, String(entry.mailbox.handle)],
                                                                as: BillingMessage.self)
                // Extraction reads the PDFs from the source itself; this only counts them for the report.
                if !message.source.isEmpty {
                    let pdfs = MailReader.invoiceText(in: message.source)
                    message.pdfCount = pdfs.count
                    message.pdfCharacters = pdfs.reduce(0) { $0 + $1.count }
                } else {
                    message.pdfCount = 0
                    message.pdfCharacters = 0
                }
                return (message, entry.header.date)
            },
            extract: { message, date, messageID in
                try await MailExtraction.evidence(in: message, date: date, messageID: messageID)
            },
            extractCompletion: { message, date, messageID, template in
                try await MailExtraction.evidenceForSeriesSibling(in: message, date: date, messageID: messageID, template: template)
            },
            sourceURL: { messageID in MailSourceLink.appleMail(messageID: messageID, discoveredID: messageID) },
            // A message Mail cannot return is skipped, and a failed older-mail dive ends only
            // that dive (`MailScan.dive`). A failed listing of a month still stops the scan.
            isMessageLevel: { _ in true },
            ownerAddress: owners.first?.address,
            ownerName: owners.first?.name,
            otherOwners: Array(owners.dropFirst()),
            extractionStats: { MailExtraction.stats },
            listOlder: listOlder
        )
        let scan = MailScan(scopes: scopes, asOf: window.end)
        attach(scan)
        do {
            try await scan.run(using: source)
        } catch {
            if currentScan === scan { scan.publishNow() }
            finish(scan, source: "appleMail", outcome: Task.isCancelled ? "stopped" : "incomplete", quotaUnits: nil)
            throw error
        }
        finish(scan, source: "appleMail", outcome: "complete", quotaUnits: nil)
    }

    // MARK: Reports

    /// The container folder for reports, only with `-scanReports`. Tests point it elsewhere;
    /// nil writes none there.
    @ObservationIgnored var reportDirectory: URL? = MailScanReport.containerDirectory()
    /// The export folder the user chose, kept as a security-scoped bookmark.
    @ObservationIgnored var reportBookmark = ReportFolderBookmark()
    /// The export folder, for display. Nil when reports stay inside the app.
    private(set) var reportFolder: URL?
    /// A message about the export folder for the Diagnostics section.
    private(set) var reportNotice: String?
    /// True once a scan has a report that "Save this report" can write.
    private(set) var hasReport = false
    @ObservationIgnored private var lastReport: (scan: MailScan, source: String, outcome: String, quotaUnits: Int?)?

    /// Reads the saved export folder. A bookmark that no longer resolves is cleared and said so.
    func refreshReportFolder() {
        guard !isDemo else { return }
        switch reportBookmark.resolve() {
        case .folder(let url): reportFolder = url
        case .none: reportFolder = nil
        case .stale:
            reportFolder = nil
            reportNotice = Self.staleFolderNotice
        }
    }

    /// Remembers `folder` for every later report. False when it cannot be remembered.
    @discardableResult
    func setReportFolder(_ folder: URL) -> Bool {
        guard !isDemo else { return false }
        do {
            try reportBookmark.save(folder)
            reportFolder = folder
            reportNotice = nil
            return true
        } catch {
            reportNotice = "Obolo couldn’t keep access to that folder. Choose it again."
            Self.log.error("Report folder not saved. Error code: \((error as NSError).code, privacy: .public).")
            return false
        }
    }

    func stopSavingReports() {
        guard !isDemo else { return }
        reportBookmark.clear()
        reportFolder = nil
        reportNotice = nil
    }

    /// Writes the current scan's report now, to the container and the chosen folder.
    func saveCurrentReport() {
        guard !isDemo, let last = lastReport else { return }
        writeReport(MailScanReport(scan: last.scan, source: last.source, outcome: last.outcome, quotaUnits: last.quotaUnits,
                                   modelAvailable: modelAvailable), announce: true)
    }

    private static let staleFolderNotice = "The report folder is no longer available. Reports are saved only inside the app until you choose a folder again."

    /// Logs the scan's counts and writes its private report. Only file names are logged.
    private func finish(_ scan: MailScan, source: String, outcome: String, quotaUnits: Int?) {
        scan.logSummary(outcome: outcome, quotaUnits: quotaUnits)
        lastReport = (scan, source, outcome, quotaUnits)
        hasReport = true
        writeReport(MailScanReport(scan: scan, source: source, outcome: outcome, quotaUnits: quotaUnits, modelAvailable: modelAvailable),
                    announce: false)
    }

    private func writeReport(_ report: MailScanReport, announce: Bool) {
        let container = reportDirectory
        var export: URL?
        switch reportBookmark.resolve() {
        case .folder(let url): export = url
        case .none: break
        case .stale:
            reportFolder = nil
            reportNotice = Self.staleFolderNotice
        }
        guard container != nil || export != nil else { return }
        Task.detached(priority: .utility) {
            let outcome = ScanReportWriter.write(report, container: container, export: export) { folder, write in
                try ReportFolderBookmark.withAccess(to: folder, write)
            }
            if let saved = outcome.container {
                Self.log.notice("Report written: \(saved.lastPathComponent, privacy: .public).")
            } else if container != nil {
                Self.log.error("Report not written inside the app.")
            }
            if outcome.exported != nil {
                Self.log.notice("Report copied to the chosen folder: \(report.fileName, privacy: .public).")
            } else if outcome.exportFailed {
                Self.log.error("Report not copied to the chosen folder.")
            }
            await MainActor.run { [weak self] in
                guard let self, export != nil else { return }
                if outcome.exportFailed {
                    self.reportNotice = "The last report couldn’t be saved to the chosen folder. It was saved inside the app."
                } else if announce {
                    self.reportNotice = "Saved \(report.fileName)."
                }
            }
        }
    }

    private func recordSkip(_ error: Error) {
        let reason = MailScan.skipReason(error)
        let underlying = error as NSError
        Self.log.notice("Skipped message. Reason: \(reason, privacy: .public). Error domain: \(underlying.domain, privacy: .public). Code: \(underlying.code).")
    }

    /// Stop: the scan ends where it is and keeps what it found. While Mail is still being
    /// asked, back to the Start screen.
    func cancel() {
        if fileReading != nil {
            fileWork?.cancel()
            endFileRead(stopped: true)
            return
        }
        work?.cancel()
        endScanActivity()
        currentScan?.publishNow()
        if phase == .scanning {
            endRun()
            phase = .stopped
            Self.log.notice("Scan stopped. Messages read: \(self.checked). Found: \(self.total).")
            notifyReadEnded(ending: .stopped, files: false, readCount: checked)
            return
        }
        work = nil
        if phase == .connecting {
            // A sign-in stopped: Import is as it was before it (Start, or the last results).
            restoreBeforeSignIn()
        }
    }
}

// MARK: - Stored results

extension MailFinder {
    /// Settings › Data's Clear: results of a scan that ended leave memory, and Import is
    /// back on its Start screen. Nothing happens to a scan that is running or starting.
    func clearEndedResults() {
        guard StoredImportResults.Ending(phase) != nil || (phase == .connect && hasFileResults) else { return }
        clearResults()
        files = []
        fileEvidence = []
        storedFiles = 0
        filesLeftOut = 0
        lastReadWasFiles = false
        lastReadEnding = nil
        accounts = []
        scanAccounts = []
        emailAddresses = []
        skippedAccounts = []
        unavailableFolders = 0
        error = nil
        detail = ""
        phase = .connect
    }

    /// Replaces a removed email account's address in memory so tooltips and headers drop it at once.
    func forgetAccount(address: String, placeholder: String) {
        let id = SavedEmailAccount.id(for: address)
        let matches: (String) -> Bool = { SavedEmailAccount.id(for: $0) == id }
        emailAddresses = emailAddresses.map { matches($0) ? placeholder : $0 }
        accounts = accounts.map { account in
            guard matches(account.name) || matches(account.address) else { return account }
            return MailAccount(id: account.id, name: placeholder, address: "")
        }
        scanAccounts = scanAccounts.map { entry in
            guard matches(entry.account.name) || matches(entry.account.address) else { return entry }
            return MailScanAccount(account: MailAccount(id: entry.account.id, name: placeholder, address: ""),
                                   mailboxes: entry.mailboxes)
        }
    }

    /// Shows the results Import kept on disk from the last scan, as that scan left them,
    /// with New scan. Only over the Start screen: a scan or results in memory win.
    func showStored(_ stored: StoredImportResults) {
        guard !isDemo, phase == .connect else { return }
        let counts = stored.counts
        scanAccounts = counts.accounts.map { MailScanAccount(account: MailAccount(id: $0, name: $0, address: ""), mailboxes: []) }
        skippedAccounts = (0..<counts.skippedAccounts).map { MailAccount(id: "skipped-\($0)", name: "", address: "") }
        accounts = scanAccounts.map(\.account) + skippedAccounts
        unavailableFolders = counts.unavailableFolders
        subjectCount = counts.subjects
        total = counts.total
        checked = counts.checked
        inferred = counts.inferred
        skipped = counts.skipped
        remainingSeries = counts.remainingSeries
        step = .reading
        readsPlanned = 0
        elapsedBeforeRun = counts.elapsed
        runStartedAt = nil
        candidates = stored.candidates
        dismissed = stored.dismissed
        let result = LedgerResult(candidates: stored.candidates, dismissed: stored.dismissed)
        // Results of files alone are rebuilt as of now.
        mailAsOf = hasMail ? stored.mailAsOf ?? stored.endedAt : nil
        self.stored = (result, ImportFileRules.evidence(of: result), mailAsOf)
        messageAccounts = stored.messageAccounts ?? [:]
        storedFiles = counts.files ?? 0
        error = stored.error
        phase = stored.ending.phase
    }
}

// MARK: - Files

extension MailFinder {
    /// Reads the chosen files, one at a time off the main actor, into the same list as mail:
    /// over the Start screen they make the results on their own; over results they join them.
    /// The screen shows the read as a scan, with Stop. Nothing while Mail is being read.
    /// `startedAt`: when the files were dropped or chosen, which the clock counts from.
    func readFiles(_ urls: [URL], defaultCurrency: String? = nil, startedAt: Date = Date()) {
        guard !isDemo, phase != .scanning, phase != .connecting, !urls.isEmpty else { return }
        let picked = Array(urls.prefix(ImportFileReader.maxFiles))
        filesLeftOut = urls.count - picked.count
        phaseBeforeFiles = phase
        if phase == .connect { error = nil }
        lastReadWasFiles = true
        fileReading = MailFinderPresentation.FilesReading(done: 0, total: picked.count)
        fileReadingNames = picked.map(\.lastPathComponent)
        fileReadStartedAt = startedAt
        phase = .scanning
        beginFileActivity()
        var reader = fileReader
        if reader.defaultCurrency == nil { reader.defaultCurrency = defaultCurrency }
        let configuredReader = reader
        // Chosen and dropped files are outside the sandbox container. Access is opened for
        // every file before the read starts and closed when it ends or is stopped, so a
        // file further down the list is still readable when its turn comes. URLs that
        // carry no security scope answer false here and are read as before.
        let access = picked.map { ($0, $0.startAccessingSecurityScopedResource()) }
        fileWork = Task { [weak self] in
            defer { for (url, started) in access where started { url.stopAccessingSecurityScopedResource() } }
            for url in picked {
                guard let self, !Task.isCancelled else { return }
                let known = self.knownFileKeys()
                let read = await Self.read(url, with: configuredReader, known: known)
                guard !Task.isCancelled else { return }
                self.record(read)
            }
            self?.endFileRead(stopped: false)
        }
    }

    /// Content keys of files already read this session or kept from earlier launches/scans.
    private func knownFileKeys() -> Set<String> {
        var keys = Set(files.compactMap(\.key))
        keys.formUnion(fileEvidence.map { ImportFileReader.baseKey(of: $0.messageID) })
        if let stored {
            keys.formUnion(stored.evidence.filter { $0.file != nil }.map { ImportFileReader.baseKey(of: $0.messageID) })
        }
        return keys
    }

    /// One file, read on a background task; Stop cancels it.
    nonisolated private static func read(_ url: URL, with reader: ImportFileReader, known: Set<String>) async -> ImportFileReader.Read {
        let task = Task.detached(priority: .utility) { await reader.read(url, known: known) }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// A new scan replaces the mail results: the files kept with them stay in the list.
    func keepFilesForNewScan() {
        guard let stored else { return }
        fileEvidence = ImportFileRules.merged(mail: stored.evidence.filter { $0.file != nil }, files: fileEvidence)
    }

    /// Takes in one file's reading: listed once, its evidence into the list.
    func record(_ read: ImportFileReader.Read) {
        fileReading?.done += 1
        guard !read.duplicate else { return }
        files.append(ImportedFile(id: files.count, key: read.key, name: read.name, outcome: read.outcome))
        guard !read.evidence.isEmpty else { return }
        fileEvidence = ImportFileRules.merged(mail: fileEvidence, files: read.evidence)
        applyResults()
    }

    /// The read ended or was stopped: Import goes back to how its results ended, or, for
    /// files on their own, to finished (stopped when Stop ended it).
    private func endFileRead(stopped: Bool) {
        guard let progress = fileReading else { return }
        fileWork = nil
        fileReading = nil
        fileReadingNames = []
        fileReadStartedAt = nil
        endScanActivity()
        let fileEnding: StoredImportResults.Ending = stopped ? .stopped : .finished
        if let ending = StoredImportResults.Ending(phaseBeforeFiles) {
            phase = ending.phase
        } else {
            phase = fileEnding.phase
        }
        notifyReadEnded(ending: fileEnding, files: true, readCount: progress.done)
    }
}

// MARK: - Demo

extension MailFinder {
    /// The finder's visible state, for the demo. Only synthetic data goes in here.
    struct DemoSnapshot {
        var phase: Phase
        /// Invented account names.
        var accounts: [String] = []
        var skippedAccounts: [String] = []
        var step: MailFinderPresentation.ScanStep = .listing
        var detail = ""
        var total = 0
        var checked = 0
        var inferred = 0
        var readsPlanned = 0
        var skipReasons: [String: Int] = [:]
        var remainingSeries = 0
        var elapsed: TimeInterval = 0
        /// True: the elapsed clock keeps running, as in a live scan.
        var clockRuns = false
        var candidates: [SubscriptionCandidate] = []
        var dismissed: [DismissedMerchant] = []
        var error: String?
        /// Files read, and the invented files that gave nothing, for the notice.
        var files = 0
        var fileRecords: [ImportedFile] = []
        /// A read of invented files under way, and their names: the clock runs from
        /// `elapsed` ago, as from a drop.
        var fileReading: MailFinderPresentation.FilesReading?
        var fileReadingNames: [String] = []
    }

    /// Shows `snapshot` and turns the demo on: from now on nothing reads mail or touches
    /// the report folder.
    func showDemo(_ snapshot: DemoSnapshot) {
        isDemo = true
        work?.cancel()
        work = nil
        reportDirectory = nil
        phase = snapshot.phase
        func account(_ name: String) -> MailAccount {
            MailAccount(id: name, name: name, address: "")
        }
        scanAccounts = snapshot.accounts.map { MailScanAccount(account: account($0), mailboxes: []) }
        skippedAccounts = snapshot.skippedAccounts.map(account)
        accounts = scanAccounts.map(\.account) + skippedAccounts
        step = snapshot.step
        detail = snapshot.detail
        total = snapshot.total
        checked = snapshot.checked
        inferred = snapshot.inferred
        readsPlanned = snapshot.readsPlanned
        skipReasons = snapshot.skipReasons
        skipped = snapshot.skipReasons.values.reduce(0, +)
        remainingSeries = snapshot.remainingSeries
        candidates = snapshot.candidates
        dismissed = snapshot.dismissed
        error = snapshot.error
        hasReport = false
        storedFiles = snapshot.files
        files = snapshot.fileRecords
        fileReading = snapshot.fileReading
        fileReadingNames = snapshot.fileReading == nil ? [] : snapshot.fileReadingNames
        fileReadStartedAt = snapshot.fileReading == nil ? nil : Date().addingTimeInterval(-snapshot.elapsed)
        lastReadWasFiles = snapshot.fileReading != nil
        // Stop on a demo read ends it as a read of files on their own.
        phaseBeforeFiles = .connect
        let readsFiles = snapshot.fileReading != nil
        elapsedBeforeRun = snapshot.clockRuns || readsFiles ? 0 : snapshot.elapsed
        runStartedAt = snapshot.clockRuns && !readsFiles ? Date().addingTimeInterval(-snapshot.elapsed) : nil
    }
}

/// Where each Apple Mail message of a scan lives, by scan id. The first folder that listed it wins.
@MainActor private final class AppleMailIndex {
    var entries: [String: AppleMailListing.Entry] = [:]
}
