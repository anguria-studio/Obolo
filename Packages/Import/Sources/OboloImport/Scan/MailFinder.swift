import Foundation
import FoundationModels
import Observation
import OSLog

/// Import from email: signs in to the chosen accounts over IMAP and reads them all, over the
/// same two-year window, in one scan whose evidence feeds one ledger. Owned by the app for as
/// long as it runs, so a scan keeps going, and its results stay, while the window shows
/// another screen.
@MainActor @Observable
public final class MailFinder {
    /// `connect`: nothing read yet (the Start screen). `connecting`: signing in to the email
    /// accounts and listing their folders.
    public enum Phase: Sendable { case connect, connecting, scanning, finished, stopped, incomplete }
    public var phase: Phase = .connect
    /// Every account Mail listed.
    public private(set) var accounts: [MailAccount] = []
    /// The accounts this scan reads, with the folders their catalogs chose.
    public private(set) var scanAccounts: [MailScanAccount] = []
    /// Accounts whose folder list Mail could not give. The scan reads the others.
    public private(set) var skippedAccounts: [MailAccount] = []
    public var unavailableFolders = 0
    public var detail = ""
    public var error: String?
    /// Apple Mail: messages whose subject was checked.
    public var subjectCount = 0
    public var dateRange = ""
    /// Messages the searches found, deduplicated.
    public var total = 0
    /// Messages read in full and analyzed on this Mac.
    public var checked = 0
    /// Messages not opened whose evidence was inferred from similar messages of the same sender.
    public var inferred = 0
    public var skipped = 0
    /// Series of similar messages not yet checked when the scan stopped.
    public private(set) var remainingSeries = 0
    /// What the running scan is doing, for the status line.
    public private(set) var step: MailFinderPresentation.ScanStep = .listing
    public private(set) var skipReasons: [String: Int] = [:]
    public private(set) var candidates: [SubscriptionCandidate] = []
    public private(set) var dismissed: [DismissedMerchant] = []
    /// Full reads the sampling plan expects while messages are read; 0 before that is known.
    public private(set) var readsPlanned = 0
    /// Scan time of the runs that have ended.
    public private(set) var elapsedBeforeRun: TimeInterval = 0
    /// When the running scan started. Nil while no scan runs.
    public private(set) var runStartedAt: Date?
    /// Synthetic state for looking at Import without mail (`-finderDemo`). While set,
    /// nothing reads mail or touches the report folder.
    public private(set) var isDemo = false
    /// What Allow access and New scan do in the demo: run the demo's simulated scan.
    @ObservationIgnored public var onDemoScan: (() -> Void)?
    public var modelAvailable: Bool {
        if #available(macOS 26.0, iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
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
    public private(set) var files: [ImportedFile] = []
    /// How far a read of chosen files is; nil while none runs.
    public private(set) var fileReading: MailFinderPresentation.FilesReading?
    /// The names of the files being read, in the order they are read; empty while none
    /// runs. Names only, for the source row and the status line.
    public private(set) var fileReadingNames: [String] = []
    /// When the read under way began: the moment the files were dropped or chosen, before
    /// any was opened. The clock and the tick bar's sweep count from it. Nil while none runs.
    public private(set) var fileReadStartedAt: Date?
    /// Files beyond the 200 one pick reads, left out of the last read.
    public private(set) var filesLeftOut = 0
    /// Evidence from the files read this session, and after a new scan, from the files kept
    /// with the last results. A mail scan never drops it.
    @ObservationIgnored private(set) var fileEvidence: [MailEvidence] = []
    /// Files counted in results kept from an earlier launch.
    public private(set) var storedFiles = 0
    /// Already counted, but with no evidence to prevent another extraction after relaunch.
    /// Keep these out of knownFileKeys() so the next attempt can find a payment.
    @ObservationIgnored private(set) var unmatchedFileKeys: Set<String> = []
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
    public struct ReadEnded: Equatable, Sendable {
        public var ending: StoredImportResults.Ending
        public var files: Bool
        public var readCount: Int
    }

    /// The last read was of files, not Mail: the done chip and the notification say so.
    public private(set) var lastReadWasFiles = false
    /// How the last email scan or file read ended, independent of prior results restored beneath it.
    public private(set) var lastReadEnding: StoredImportResults.Ending?
    /// Invoked synchronously on `@MainActor` whenever a scan or file read ends.
    @ObservationIgnored public var onReadEnded: ((ReadEnded) -> Void)?
    /// Reads chosen files. Tests inject one whose extraction never calls the model.
    @ObservationIgnored var fileReader = ImportFileReader.onDevice

    public init() {}

    deinit {
        work?.cancel()
        fileWork?.cancel()
    }

    /// Files whose content was read, kept ones included: "and 2 files".
    public var filesRead: Int { storedFiles + files.filter(\.outcome.wasRead).count }
    /// The results include a Mail scan (live or kept).
    public var hasMail: Bool { !scanAccounts.isEmpty }
    /// Files were read into the results, this session or kept.
    public var hasFileResults: Bool { storedFiles > 0 || !files.isEmpty }

    public var scanSummary: String {
        let read = checked == 1 ? "1 message read" : "\(checked) messages read"
        let subjects = subjectCount == 1 ? "subject" : "subjects"
        return "\(subjectCount) \(subjects) checked · \(total) billing \(total == 1 ? "match" : "matches") · \(read) on \(ImportDevice.thisDevice)"
    }

    public var suggestionCount: String {
        candidates.count == 1 ? "1 suggestion" : "\(candidates.count) suggestions"
    }

    // MARK: Email

    /// A sign-in that failed before the scan: which account, and why.
    public struct SignInFailure: Error {
        /// The index in the accounts the scan was started with.
        public let account: Int
        public let error: Error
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
    public func elapsed(at now: Date) -> TimeInterval {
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

    // MARK: Reports

    /// The container folder for reports, only with `-scanReports`. Tests point it elsewhere;
    /// nil writes none there.
    @ObservationIgnored public var reportDirectory: URL? = MailScanReport.containerDirectory()
    /// The export folder the user chose, kept as a security-scoped bookmark.
    @ObservationIgnored public var reportBookmark = ReportFolderBookmark()
    /// The export folder, for display. Nil when reports stay inside the app.
    public private(set) var reportFolder: URL?
    /// A message about the export folder for the Diagnostics section.
    public private(set) var reportNotice: String?
    /// True once a scan has a report that "Save this report" can write.
    public private(set) var hasReport = false
    @ObservationIgnored private var lastReport: (scan: MailScan, source: String, outcome: String, quotaUnits: Int?)?

    /// Reads the saved export folder. A bookmark that no longer resolves is cleared and said so.
    public func refreshReportFolder() {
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
    public func setReportFolder(_ folder: URL) -> Bool {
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

    public func stopSavingReports() {
        guard !isDemo else { return }
        reportBookmark.clear()
        reportFolder = nil
        reportNotice = nil
    }

    /// Writes the current scan's report now, to the container and the chosen folder.
    public func saveCurrentReport() {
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
    public func cancel() {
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
        unmatchedFileKeys = []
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
        unmatchedFileKeys = stored.unmatchedFileKeys ?? []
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
        if read.outcome.wasRead, let key = read.key {
            // A retry moves one file from the saved count to this session's list.
            if unmatchedFileKeys.remove(key) != nil { storedFiles = max(0, storedFiles - 1) }
            if read.outcome == .nothingToAdd { unmatchedFileKeys.insert(key) }
        }
        files.append(ImportedFile(id: files.count, key: read.key, name: read.name, outcome: read.outcome))
        guard !read.evidence.isEmpty else { return }
        fileEvidence = ImportFileRules.merged(mail: fileEvidence, files: read.evidence)
        applyResults()
    }

    /// Adding files can't finish an interrupted mail scan. With files alone the latest
    /// read determines the status we show and save, including after a retry.
    private func endFileRead(stopped: Bool) {
        guard let progress = fileReading else { return }
        fileWork = nil
        fileReading = nil
        fileReadingNames = []
        fileReadStartedAt = nil
        endScanActivity()
        let fileEnding: StoredImportResults.Ending = stopped ? .stopped : .finished
        if hasMail, let ending = StoredImportResults.Ending(phaseBeforeFiles) {
            phase = ending.phase
        } else {
            phase = fileEnding.phase
        }
        notifyReadEnded(ending: fileEnding, files: true, readCount: progress.done)
    }
}

// MARK: - Demo

public extension MailFinder {
    /// The finder's visible state, for the demo. Only synthetic data goes in here.
    struct DemoSnapshot {
        public var phase: Phase
        /// Invented account names.
        public var accounts: [String] = []
        public var skippedAccounts: [String] = []
        public var step: MailFinderPresentation.ScanStep = .listing
        public var detail = ""
        public var total = 0
        public var checked = 0
        public var inferred = 0
        public var readsPlanned = 0
        public var skipReasons: [String: Int] = [:]
        public var remainingSeries = 0
        public var elapsed: TimeInterval = 0
        /// True: the elapsed clock keeps running, as in a live scan.
        public var clockRuns = false
        public var candidates: [SubscriptionCandidate] = []
        public var dismissed: [DismissedMerchant] = []
        public var error: String?
        /// Files read, and the invented files that gave nothing, for the notice.
        public var files = 0
        public var fileRecords: [ImportedFile] = []
        /// A read of invented files under way, and their names: the clock runs from
        /// `elapsed` ago, as from a drop.
        public var fileReading: MailFinderPresentation.FilesReading?
        public var fileReadingNames: [String] = []

        public init(
            phase: Phase,
            accounts: [String] = [],
            skippedAccounts: [String] = [],
            step: MailFinderPresentation.ScanStep = .listing,
            detail: String = "",
            total: Int = 0,
            checked: Int = 0,
            inferred: Int = 0,
            readsPlanned: Int = 0,
            skipReasons: [String: Int] = [:],
            remainingSeries: Int = 0,
            elapsed: TimeInterval = 0,
            clockRuns: Bool = false,
            candidates: [SubscriptionCandidate] = [],
            dismissed: [DismissedMerchant] = [],
            error: String? = nil,
            files: Int = 0,
            fileRecords: [ImportedFile] = [],
            fileReading: MailFinderPresentation.FilesReading? = nil,
            fileReadingNames: [String] = []
        ) {
            self.phase = phase
            self.accounts = accounts
            self.skippedAccounts = skippedAccounts
            self.step = step
            self.detail = detail
            self.total = total
            self.checked = checked
            self.inferred = inferred
            self.readsPlanned = readsPlanned
            self.skipReasons = skipReasons
            self.remainingSeries = remainingSeries
            self.elapsed = elapsed
            self.clockRuns = clockRuns
            self.candidates = candidates
            self.dismissed = dismissed
            self.error = error
            self.files = files
            self.fileRecords = fileRecords
            self.fileReading = fileReading
            self.fileReadingNames = fileReadingNames
        }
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
