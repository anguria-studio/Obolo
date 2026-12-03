import Foundation
import FoundationModels
import Observation
import OSLog

@MainActor @Observable
final class MailFinder {
    enum Phase { case connect, connecting, authorizingGmail, gmailReady, choose, scanning, finished, stopped, incomplete }
    var phase: Phase = .connect
    var accounts: [MailAccount] = []
    private(set) var selectedID: String?
    var checkingFolders = false
    var unavailableFolders = 0
    @ObservationIgnored private var reader = MailReader()
    @ObservationIgnored private let authorization = GmailAuthorization()
    @ObservationIgnored private var gmail: GmailReader?
    private(set) var gmailAddress: String?
    var detail = ""
    var error: String?
    /// Apple Mail: messages whose subject was checked.
    var subjectCount = 0
    var dateRange = ""
    var mailboxes: [ScanMailbox] = []
    /// Messages the searches found, deduplicated.
    var total = 0
    /// Messages read in full and analyzed on this Mac.
    var checked = 0
    /// Messages not opened whose evidence was inferred from similar messages of the same sender.
    var inferred = 0
    var skipped = 0
    /// Series of similar messages not yet checked when the scan stopped.
    private(set) var remainingSeries = 0
    private(set) var gmailCooldown: Int?
    private(set) var gmailNeedsReconnect = false
    private(set) var gmailCanResume = false
    private(set) var skipReasons: [String: Int] = [:]
    private(set) var candidates: [SubscriptionCandidate] = []
    private(set) var dismissed: [DismissedMerchant] = []
    /// Full reads the sampling plan expects while messages are read; 0 before that is known.
    private(set) var readsPlanned = 0
    /// Scan time of the runs that have ended, a resumed scan's included.
    private(set) var elapsedBeforeRun: TimeInterval = 0
    /// When the running scan started or resumed. Nil while no scan runs.
    private(set) var runStartedAt: Date?
    /// Synthetic state for looking at the window without mail (`-finderDemo`). While set,
    /// nothing reads mail, signs in to Google or touches the report folder.
    private(set) var isDemo = false
    /// What Find subscriptions does in the demo: loads the demo's scanning state.
    @ObservationIgnored var onDemoScan: (() -> Void)?
    var modelAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }
    nonisolated private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "MailScan")
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var scanActivity: NSObjectProtocol?
    @ObservationIgnored private var gmailProgress: GmailProgress?
    /// The scan whose updates this finder shows. Updates from a replaced scan are ignored.
    @ObservationIgnored private var currentScan: MailScan?

    /// A Gmail scan that can resume: the account it reads, its window, and the scan state
    /// (phase and cursors for listing, headers and clusters, and the evidence read so far).
    @MainActor private final class GmailProgress {
        let account: String?
        let window: MailScanWindow
        let scan: MailScan
        /// Quota the connection had spent when this scan started.
        var unitsAtStart: Int?

        init(account: String?, window: MailScanWindow) {
            self.account = account
            self.window = window
            scan = MailScan(scopes: window.gmailScopes.enumerated().map { MailFinder.scope($0.element.1, period: $0.element.0) },
                            asOf: window.end)
        }
    }

    var scanSummary: String {
        let read = checked == 1 ? "1 message read" : "\(checked) messages read"
        if gmailAddress != nil {
            let matched = inferred > 0 ? " · \(inferred) matched to similar messages" : ""
            return "\(total) billing \(total == 1 ? "match" : "matches") in Gmail · \(read) on this Mac\(matched)"
        }
        let subjects = subjectCount == 1 ? "subject" : "subjects"
        return "\(subjectCount) \(subjects) checked · \(total) billing \(total == 1 ? "match" : "matches") · \(read) on this Mac"
    }

    var suggestionCount: String {
        candidates.count == 1 ? "1 suggestion" : "\(candidates.count) suggestions"
    }

    func connectGmail() {
        if isDemo {
            demoConnect()
            return
        }
        disconnect()
        phase = .authorizingGmail
        let gmail = GmailReader { [authorization] forceRefresh in
            try await authorization.accessToken(forceRefresh: forceRefresh)
        }
        work = Task {
            do {
                try await authorization.connect()
                try Task.checkCancellation()
                let address = try await gmail.account()
                try Task.checkCancellation()
                self.gmail = gmail
                gmailAddress = address
                phase = .gmailReady
            } catch {
                guard !Task.isCancelled else { return }
                disconnect()
                self.error = error.localizedDescription
            }
        }
    }

    func newScan() {
        cancel()
        clearGmailProgress()
        clearResults()
        error = nil
        if gmailAddress != nil { phase = .gmailReady } else { disconnect() }
    }

    func connect() {
        guard !isDemo else { return }
        cancel()
        accounts = []
        selectedID = nil
        checkingFolders = false
        mailboxes = []
        unavailableFolders = 0
        error = nil
        phase = .connecting
        work = Task {
            do {
                let found = try await reader.fetch(["accounts"], as: [MailAccount].self)
                try Task.checkCancellation()
                accounts = found
                phase = .choose
                if found.count == 1 { chooseAccount(found[0].id) }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                phase = .connect
            }
        }
    }

    func chooseAccount(_ id: String?) {
        guard !isDemo else { return }
        work?.cancel()
        reader = MailReader()
        let currentReader = reader
        selectedID = id
        mailboxes = []
        unavailableFolders = 0
        error = nil
        checkingFolders = id != nil
        guard let id else { return }
        work = Task {
            do {
                let catalog = try await currentReader.fetch(["mailboxes", id], as: MailboxCatalog.self)
                let selected = ScanMailbox.select(from: catalog.folders)
                guard !selected.isEmpty else { throw FinderError("Apple Mail hasn’t exposed a searchable folder for this account yet.") }
                // Validate the same references that will be used to read messages.
                // This asks only for folder names and never starts the scan.
                let names = try await currentReader.fetch(["checkFolders", id] + selected.map { String($0.handle) }, as: [String].self)
                guard names == selected.map(\.label) else { throw FinderError("The folders changed in Apple Mail. Refresh the folder list.") }
                try Task.checkCancellation()
                unavailableFolders = catalog.unavailable
                mailboxes = selected
                Self.log.notice("Folder check complete. Available: \(catalog.folders.count). Selected: \(selected.count). Unavailable branches: \(catalog.unavailable).")
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                Self.log.error("Folder check failed before message access.")
            }
            checkingFolders = false
        }
    }

    func scan() {
        if isDemo {
            onDemoScan?()
            return
        }
        guard phase == .gmailReady || (phase == .choose && selectedID != nil && !checkingFolders && !mailboxes.isEmpty) else { return }
        cancel()
        clearGmailProgress()
        error = nil
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let window = MailScanWindow(now: Date(), calendar: calendar)
        clearResults()
        dateRange = window.label
        if gmail != nil {
            dateRange = "Google Play, app stores and PayPal · 26 months   |   Memberships · 4 years   |   General mail · 13 months"
            gmailProgress = GmailProgress(account: gmailAddress, window: window)
        }
        detail = "Listing…"
        Self.log.notice("Scan started. Range: \(Int(window.start.timeIntervalSince1970)) through \(Int(window.end.timeIntervalSince1970)).")
        startScan(window: window)
    }

    func resumeGmail() {
        guard !isDemo else { return }
        guard gmailCanResume, let progress = gmailProgress, progress.account == gmailAddress, gmail != nil else { return }
        startScan(window: progress.window, resuming: true, after: work)
    }

    private func startScan(window: MailScanWindow, resuming: Bool = false, after previous: Task<Void, Never>? = nil) {
        error = nil
        gmailCanResume = false
        gmailNeedsReconnect = false
        gmailCooldown = nil
        phase = .scanning
        runStartedAt = Date()
        beginScanActivity()
        Task.detached(priority: .utility) { MailExtraction.prewarmSession() }
        if resuming { detail = "Resuming Gmail scan…" }
        work = Task {
            do {
                await previous?.value
                try Task.checkCancellation()
                if let gmail {
                    try await scanGmail(gmail, window: window, resuming: true)
                } else if let id = selectedID {
                    try await scanMail(id, window: window)
                }
                try Task.checkCancellation()
                clearGmailProgress()
                endRun()
                phase = .finished
            } catch {
                guard !Task.isCancelled else { return }
                gmailCooldown = nil
                if let failure = error as? GmailAPIError {
                    gmailNeedsReconnect = failure.needsReconnect
                    gmailCanResume = gmailProgress != nil && failure.canRetryLater && !failure.needsReconnect
                    Self.log.error("Gmail scan paused. HTTP \(failure.status). Reason: \(failure.diagnosticReason, privacy: .public).")
                } else if error is URLError {
                    gmailCanResume = gmailProgress != nil
                }
                Self.log.error("Scan incomplete. Messages read: \(self.checked).")
                self.error = error.localizedDescription
                endRun()
                phase = .incomplete
            }
        }
    }

    /// Prevents macOS App Nap and idle sleep from stalling an active scan.
    private func beginScanActivity() {
        endScanActivity()
        scanActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Scanning mailbox for subscriptions"
        )
    }

    private func endScanActivity() {
        if let token = scanActivity {
            ProcessInfo.processInfo.endActivity(token)
            scanActivity = nil
        }
    }

    /// Adds the running scan's time to the elapsed total.
    private func endRun() {
        endScanActivity()
        if let runStartedAt { elapsedBeforeRun += Date().timeIntervalSince(runStartedAt) }
        runStartedAt = nil
    }

    /// Seconds the scan has run, a resumed scan's earlier runs included.
    func elapsed(at now: Date) -> TimeInterval {
        elapsedBeforeRun + (runStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    private func clearGmailProgress() {
        gmailProgress = nil
        gmailCooldown = nil
        gmailCanResume = false
        gmailNeedsReconnect = false
    }

    private func clearResults() {
        currentScan = nil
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
        if resultChanged {
            candidates = scan.result.candidates
            dismissed = scan.result.dismissed
        }
    }

    // MARK: Apple Mail

    private func scanMail(_ id: String, window: MailScanWindow) async throws {
        let reader = reader
        let account = accounts.first { $0.id == id }
        let searches = window.months.flatMap { month in mailboxes.map { (month, $0) } }
        let scopes = searches.map { month, box in
            MailScan.Scope(label: "\(month.start.formatted(.dateTime.month(.wide).year())) in \(box.label)", logName: "appleMail")
        }
        let located = AppleMailIndex()
        let boxes = mailboxes
        var listOlder: (@MainActor (String, DateInterval, String?) async throws -> MailScan.Page)?
        if !boxes.isEmpty {
            listOlder = { sender, period, token in
                let boxIndex = token.flatMap(Int.init) ?? 0
                guard boxes.indices.contains(boxIndex) else { return MailScan.Page(ids: [], nextToken: nil) }
                let box = boxes[boxIndex]
                let bounds = [period.start, period.end].map { String(Int($0.timeIntervalSince1970)) }
                let rows = try await reader.fetch(["senderHeaders", id] + bounds + [String(box.handle), sender], as: [MailHeader].self)
                let entries = AppleMailListing.diveEntries(rows, mailbox: box, fetched: Date())
                for entry in entries where located.entries[entry.header.id] == nil { located.entries[entry.header.id] = entry }
                let next = boxIndex + 1 < boxes.count ? String(boxIndex + 1) : nil
                return MailScan.Page(ids: entries.map(\.header.id), headers: entries.map(\.header), nextToken: next, examined: rows.count)
            }
        }
        let source = MailScan.Source(
            list: { index, _ in
                let (period, box) = searches[index]
                let bounds = [period.start, period.end].map { String(Int($0.timeIntervalSince1970)) }
                let rows = try await reader.fetch(["headers", id] + bounds + [String(box.handle)], as: [MailHeader].self)
                let entries = AppleMailListing.entries(rows, mailbox: box, fetched: Date())
                for entry in entries where located.entries[entry.header.id] == nil { located.entries[entry.header.id] = entry }
                return MailScan.Page(ids: entries.map(\.header.id), headers: entries.map(\.header), examined: rows.count)
            },
            header: { messageID in
                guard let entry = located.entries[messageID] else { throw FinderError("Apple Mail could no longer locate this message.") }
                return entry.header
            },
            message: { messageID, _ in
                guard let entry = located.entries[messageID] else { throw FinderError("Apple Mail could no longer locate this message.") }
                var message = try await reader.fetch(["message", id, entry.localID, String(entry.mailbox.handle)], as: BillingMessage.self)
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
            // A message Mail cannot return is skipped, as before; listing failures stop the scan.
            isMessageLevel: { _ in true },
            ownerAddress: account?.address,
            ownerName: account?.fullName,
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

    // MARK: Gmail

    /// The scan settings of one Gmail search.
    static func scope(_ scope: GmailReader.SearchScope, period: DateInterval) -> MailScan.Scope {
        let enrolment = "Membership and direct-debit documents"
        let periodLabel = period.duration > 45 * 86_400
            ? "Recent billing mail"
            : period.start.formatted(.dateTime.month(.wide).year())
        let pdfs = scope.readsAllPDFs
        return switch scope {
        case .googlePlay: MailScan.Scope(label: "Google Play", logName: "googlePlay", channels: [.googlePlay])
        case .payPal: MailScan.Scope(label: "PayPal", logName: "payPal", channels: [.payPal])
        case .merchantOfRecord:
            MailScan.Scope(label: "App Store and payment processors", logName: "merchantOfRecord", channels: [.appStore, .processor])
        case .enrolmentDocuments: MailScan.Scope(label: enrolment, logName: "enrolmentDocuments", readsAllPDFs: pdfs)
        case .enrolmentWelcome(let part): MailScan.Scope(label: enrolment, logName: "enrolmentWelcome\(part)", readsAllPDFs: pdfs)
        case .enrolmentMandates: MailScan.Scope(label: enrolment, logName: "enrolmentMandates", readsAllPDFs: pdfs)
        case .billing: MailScan.Scope(label: periodLabel, logName: "billing")
        case .subscriptions: MailScan.Scope(label: periodLabel, logName: "subscriptions")
        case .lifecycle: MailScan.Scope(label: periodLabel, logName: "lifecycle")
        case .billingAttachments: MailScan.Scope(label: periodLabel, logName: "billingAttachments")
        case .receiptPhrases(let part): MailScan.Scope(label: periodLabel, logName: "receiptPhrases\(part)")
        }
    }

    static func gmailSource(_ reader: GmailReader, window: MailScanWindow, account: String?) -> MailScan.Source {
        let searches = window.gmailScopes
        return MailScan.Source(
            list: { index, token in
                let (period, scope) = searches[index]
                let page = try await reader.page(in: period, scope: scope, token: token)
                return MailScan.Page(ids: (page.messages ?? []).map(\.id), nextToken: page.nextPageToken,
                                     implausible: token == nil && GmailReader.isImplausible(page, scope: scope, in: period))
            },
            header: { id in try await reader.header(id) },
            message: { id, readAllPDFs in try await reader.message(id, readAllPDFs: readAllPDFs) },
            extract: { message, date, id in try await MailExtraction.evidence(in: message, date: date, messageID: id) },
            extractCompletion: { message, date, id, template in
                try await MailExtraction.evidenceForSeriesSibling(in: message, date: date, messageID: id, template: template)
            },
            sourceURL: { id in MailSourceLink.gmail(messageID: id, account: account) },
            isMessageLevel: { ($0 as? GmailAPIError)?.status == 404 },
            ownerAddress: account,
            extractionStats: { MailExtraction.stats },
            listOlder: { address, period, token in
                let page = try await reader.page(from: address, in: period, token: token)
                return MailScan.Page(ids: (page.messages ?? []).map(\.id), nextToken: page.nextPageToken)
            },
            listOlderWithSubjects: { address, period, subjectGroups, token in
                let page = try await reader.page(from: address, in: period, subjectGroups: subjectGroups, token: token)
                return MailScan.Page(ids: (page.messages ?? []).map(\.id), nextToken: page.nextPageToken)
            }
        )
    }

    func scanGmail(_ reader: GmailReader, window: MailScanWindow, resuming: Bool = false) async throws {
        let progress: GmailProgress
        if resuming {
            guard let saved = gmailProgress, saved.account == gmailAddress else {
                throw FinderError("There is no Gmail scan to resume for this account.")
            }
            progress = saved
        } else {
            progress = GmailProgress(account: gmailAddress, window: window)
            gmailProgress = progress
        }
        var reader = reader
        reader.onRetry = { [weak self, weak progress] seconds in
            await MainActor.run {
                guard !Task.isCancelled, let self, let progress,
                      self.gmailProgress === progress, self.phase == .scanning else { return }
                self.gmailCooldown = seconds > 0 ? seconds : nil
            }
        }
        if progress.unitsAtStart == nil { progress.unitsAtStart = await reader.chargedUnits() }
        let scan = progress.scan
        attach(scan)
        defer { if gmailProgress === progress { gmailCooldown = nil } }
        do {
            try await scan.run(using: Self.gmailSource(reader, window: progress.window, account: progress.account))
        } catch {
            if currentScan === scan { scan.publishNow() }
            let units = await reader.chargedUnits() - (progress.unitsAtStart ?? 0)
            finish(scan, source: "gmail", outcome: Task.isCancelled ? "stopped" : "paused", quotaUnits: units)
            throw error
        }
        let units = await reader.chargedUnits() - (progress.unitsAtStart ?? 0)
        finish(scan, source: "gmail", outcome: "complete", quotaUnits: units)
    }

    // MARK: Reports

    /// The container folder for reports. Tests point it elsewhere; nil writes none there.
    @ObservationIgnored var reportDirectory: URL? = try? MailScanReport.defaultDirectory()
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

    func cancel() {
        work?.cancel()
        endScanActivity()
        currentScan?.publishNow()
        if phase == .scanning {
            gmailCooldown = nil
            gmailCanResume = gmailProgress != nil
            endRun()
            phase = .stopped
            Self.log.notice("Scan stopped. Messages read: \(self.checked). Found: \(self.total).")
            return
        }
        work = nil
        if phase == .connecting {
            phase = .connect
        }
    }

    func disconnect() {
        cancel()
        work = nil
        clearGmailProgress()
        phase = .connect
        if !isDemo { authorization.disconnect() }
        gmail = nil
        gmailAddress = nil
        reader = MailReader()
        unavailableFolders = 0
        checkingFolders = false
        mailboxes = []
        accounts = []
        selectedID = nil
        clearResults()
        error = nil
    }
}

// MARK: - Demo

extension MailFinder {
    /// The finder's visible state, for the demo. Only synthetic data goes in here.
    struct DemoSnapshot {
        var phase: Phase
        var gmailAddress: String?
        var detail = ""
        var total = 0
        var checked = 0
        var inferred = 0
        var readsPlanned = 0
        var skipReasons: [String: Int] = [:]
        var remainingSeries = 0
        var gmailCooldown: Int?
        var gmailCanResume = false
        var gmailNeedsReconnect = false
        var elapsed: TimeInterval = 0
        /// True: the elapsed clock keeps running, as in a live scan.
        var clockRuns = false
        var candidates: [SubscriptionCandidate] = []
        var dismissed: [DismissedMerchant] = []
        var error: String?
    }

    /// Shows `snapshot` and turns the demo on: from now on nothing reads mail, signs in
    /// to Google or touches the report folder.
    func showDemo(_ snapshot: DemoSnapshot) {
        isDemo = true
        work?.cancel()
        work = nil
        reportDirectory = nil
        phase = snapshot.phase
        gmailAddress = snapshot.gmailAddress
        detail = snapshot.detail
        total = snapshot.total
        checked = snapshot.checked
        inferred = snapshot.inferred
        readsPlanned = snapshot.readsPlanned
        skipReasons = snapshot.skipReasons
        skipped = snapshot.skipReasons.values.reduce(0, +)
        remainingSeries = snapshot.remainingSeries
        gmailCooldown = snapshot.gmailCooldown
        gmailCanResume = snapshot.gmailCanResume
        gmailNeedsReconnect = snapshot.gmailNeedsReconnect
        candidates = snapshot.candidates
        dismissed = snapshot.dismissed
        error = snapshot.error
        hasReport = false
        elapsedBeforeRun = snapshot.clockRuns ? 0 : snapshot.elapsed
        runStartedAt = snapshot.clockRuns ? Date().addingTimeInterval(-snapshot.elapsed) : nil
    }

    /// The demo's Gmail connection: an invented address, no sign-in.
    fileprivate func demoConnect() {
        gmailAddress = "someone@example.com"
        error = nil
        phase = .gmailReady
    }
}

/// Where each Apple Mail message of a scan lives, by scan id. The first folder that listed it wins.
@MainActor private final class AppleMailIndex {
    var entries: [String: AppleMailListing.Entry] = [:]
}
