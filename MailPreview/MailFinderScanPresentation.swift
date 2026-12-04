import Foundation
import OboloCore

extension MailFinderPresentation {
    // MARK: - Scan state

    static func scanState(_ phase: MailFinder.Phase) -> ScanState {
        switch phase {
        case .scanning: .scanning
        case .stopped: .stopped
        case .incomplete: .incomplete
        default: .finished
        }
    }

    enum ScanState: Equatable, Sendable {
        case scanning, finished, stopped, incomplete
    }

    /// What a running scan is doing, from its phase: the status line says it until the number
    /// of messages to read is known.
    enum ScanStep: Equatable, Sendable {
        case listing
        case headers(done: Int, of: Int)
        case reading
        /// Looking for each suggestion's series in older mail of its senders.
        case lookingBack(Int)
        /// Reading the rest of each suggestion's history.
        case completing
    }

    /// The screen Import shows for the finder's phase: the Start screen until a scan has
    /// begun, then the scan with its results, kept until a new scan starts. "Import from
    /// Mail…" lands on whichever this is, so a scan or results in memory are never lost.
    enum Screen: Equatable, Sendable { case start, results }

    /// `files`: files were read into the results. They stay on screen when a new scan could
    /// not reach Mail (back to `connect`); while Mail is being asked, the Start screen waits.
    static func screen(_ phase: MailFinder.Phase, files: Bool = false) -> Screen {
        switch phase {
        case .connect: files ? .results : .start
        case .connecting: .start
        case .scanning, .finished, .stopped, .incomplete: .results
        }
    }

    /// The finder's counts, copied out of it so the texts below stay pure.
    struct Progress: Equatable, Sendable {
        var state: ScanState
        /// Billing messages the searches found.
        var total = 0
        /// Messages read in full on this Mac.
        var checked = 0
        var inferred = 0
        /// Full reads planned; 0 until messages are being read.
        var planned = 0
        var remainingSeries = 0
        var skipped = 0
        var elapsed: TimeInterval = 0
        var modelAvailable = true
        var step: ScanStep = .listing
        /// Accounts read, and accounts whose folders Mail could not list.
        var accounts = 0
        var skippedAccounts = 0
        /// Files read into the results.
        var files = 0
        /// The results include a Mail scan; false for files on their own.
        var mail = true
        /// While chosen files are read: how far.
        var filesReading: FilesReading? = nil
    }

    /// A read of chosen files under way: files done of the files chosen.
    struct FilesReading: Equatable, Sendable {
        var done: Int
        var total: Int
    }

    /// How far a running scan is, 0 to 1; nil while the amount of work is unknown. The
    /// Import screen's tick bar, the bottom bar's chip and the Dock all show this one number.
    /// A read of files goes file by file.
    static func fraction(_ progress: Progress) -> Double? {
        if progress.state == .scanning, let reading = progress.filesReading {
            return reading.total > 0 ? min(1, Double(reading.done) / Double(reading.total)) : nil
        }
        guard progress.state == .scanning, progress.planned > 0 else { return nil }
        return min(1, Double(progress.checked) / Double(progress.planned))
    }

    /// Lit ticks out of `count`; nil while the amount of work is unknown.
    static func litTicks(_ progress: Progress, count: Int = tickCount) -> Int? {
        fraction(progress).map { Int(($0 * Double(count)).rounded(.down)) }
    }

    /// "62": the whole percent of `fraction`, never more than the ticks show.
    static func percent(_ progress: Progress) -> Int? {
        fraction(progress).map { Int(($0 * 100).rounded(.down)) }
    }

    // MARK: - Logos

    /// Logo fetches to ask for, in two queues: the suggestions on screen (the main list and
    /// "Already in Obolo") first, so the rows the user sees fill in first, then the dismissed
    /// merchants, which more mail often turns into suggestions.
    struct LogoRequests: Equatable, Sendable {
        var first: [String] = []
        var later: [String] = []
        var isEmpty: Bool { first.isEmpty && later.isEmpty }
    }

    /// Every real merchant website the scan has surfaced so far, once, in list order, leaving
    /// out `done` (fetched, failed or in flight). A domain both suggested and dismissed is a
    /// suggestion's. An unnamed merchant behind an intermediary has no website of its own.
    /// `source`: the source row's provider logo (`sourceLogoDomain`), asked for ahead of all.
    static func logoRequests(suggestions: [SubscriptionCandidate], dismissed: [DismissedMerchant],
                             done: Set<String> = [], source: String? = nil) -> LogoRequests {
        var seen = done
        var requests = LogoRequests()
        if let source, seen.insert(source).inserted { requests.first.append(source) }
        for domain in suggestions.compactMap({ logoDomain($0.merchant) }) where seen.insert(domain).inserted {
            requests.first.append(domain)
        }
        for domain in dismissed.compactMap({ logoDomain($0.merchant) }) where seen.insert(domain).inserted {
            requests.later.append(domain)
        }
        return requests
    }

    /// The website a merchant's logo comes from, normalized as a stored row's would be.
    static func logoDomain(_ merchant: MerchantIdentity) -> String? {
        guard !MerchantResolver.isUnknown(merchant) else { return nil }
        return Subscription.normalizedDomain(merchant.domain)
    }

    /// The source's detail in the header: "· 3 accounts".
    static func sourceDetail(accounts: Int) -> String {
        accounts == 1 ? "· 1 account" : "· \(accounts) accounts"
    }

    /// The header's source: "Email · 3 accounts and 2 files", or "Files · 2 files" for files
    /// read on their own.
    static func source(accounts: Int, files: Int, mail: Bool) -> (name: String, detail: String) {
        guard mail else { return ("Files", "· " + self.files(files)) }
        let detail = sourceDetail(accounts: accounts)
        return ("Email", files > 0 ? "\(detail) and \(self.files(files))" : detail)
    }

    static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }

    /// The mono line under the source in the header, from the scan's real counts: while it
    /// reads, how far it is; before the number of messages is known, which step it is on.
    static func status(_ progress: Progress, found: Int, toCheck: Int, added: Int) -> String {
        let counts = "\(found) found · \(toCheck) to check · \(added) added"
        switch progress.state {
        case .scanning:
            let suggestions = "\(found) found"
            if progress.filesReading != nil { return "Reading files · \(suggestions)" }
            let matches = progress.total == 1 ? "1 billing email" : "\(progress.total) billing emails"
            switch progress.step {
            case .listing:
                return progress.total == 0 ? "Searching your email" : "Searching · \(matches) · \(suggestions)"
            case .headers(let done, let total):
                return "Sorting · \(min(done, total)) of \(total) emails · \(suggestions)"
            case .reading:
                guard progress.planned > 0 else { return "Reading · \(suggestions)" }
                return "Reading · \(min(progress.checked, progress.planned)) of \(progress.planned) emails · \(suggestions)"
            case .lookingBack:
                return "Looking further back · \(suggestions)"
            case .completing:
                return "Completing payment history · \(suggestions)"
            }
        case .finished: return counts
        case .stopped: return "Stopped · " + counts
        case .incomplete: return "Incomplete · " + counts
        }
    }

    /// The notice above the list after a scan that did not finish; nil after one that did.
    static func interruption(_ progress: Progress) -> (title: String, lines: [String])? {
        let title: String
        var lines: [String] = []
        switch progress.state {
        case .scanning, .finished: return nil
        case .stopped where !progress.mail:
            return ("Reading stopped", ["The suggestions below come from the files read before you stopped.",
                                        "\(files(progress.files)) read on this Mac"])
        case .incomplete where !progress.mail:
            return ("Reading incomplete", ["The suggestions below come from the files read before the error.",
                                           "\(files(progress.files)) read on this Mac"])
        case .stopped:
            title = "Scan stopped"
            lines.append("The suggestions below come from the emails read before you stopped.")
        case .incomplete:
            title = "Scan incomplete"
            lines.append("The suggestions below come from the emails read before the error.")
        }
        let read = "\(emails(progress.checked)) read"
        lines.append("\(progress.total) billing \(progress.total == 1 ? "match" : "matches") · \(read) on this Mac")
        if progress.remainingSeries > 0 {
            lines.append(progress.remainingSeries == 1 ? "1 series of emails not checked. The least likely subscriptions are checked last."
                         : "\(progress.remainingSeries) series of emails not checked. The least likely subscriptions are checked last.")
        }
        return (title, lines)
    }

    /// The footer's two lines. `main`: while a scan reads, that it keeps going; after it,
    /// what was read and how long it took ("141 emails and 2 files read in 18 min").
    /// `details`, only when there are some: messages that could not be read ("3 not read")
    /// and accounts left out (only in results kept from the reader before email). They go on
    /// a line of their own: beside the buttons there is no room for both on one.
    static func footerLines(_ progress: Progress) -> (main: String, details: [String]) {
        if progress.state == .scanning, let reading = progress.filesReading { return (filesReading(reading), []) }
        var details: [String] = []
        if progress.skipped > 0 { details.append("\(progress.skipped) not read") }
        if progress.skippedAccounts > 0 {
            details.append(progress.skippedAccounts == 1 ? "1 account skipped" : "\(progress.skippedAccounts) accounts skipped")
        }
        if progress.state == .scanning {
            // Leaving Import never stops the scan; quitting the app does.
            return ("Keeps reading until you quit Obolo", details)
        }
        let files = progress.files > 0 ? self.files(progress.files) : nil
        let took = progress.elapsed > 0 ? " in \(duration(progress.elapsed))" : ""
        guard progress.mail else { return (files.map { "\($0) read\(took)" } ?? "No files read", []) }
        guard progress.checked > 0 else {
            return (files.map { "\($0) read\(took)" } ?? "No emails read", details)
        }
        let read = files.map { "\(emails(progress.checked)) and \($0) read" } ?? "\(emails(progress.checked)) read"
        return ("\(read) in \(duration(progress.elapsed))", details)
    }

    /// The footer as one string, its parts joined with " · ".
    static func footer(_ progress: Progress) -> String {
        let lines = footerLines(progress)
        return ([lines.main] + lines.details).joined(separator: " · ")
    }

    /// Under the empty list of a scan that listed nothing at all.
    static let nothingListedHint = "No receipts or renewals turned up in the last 2 years. If you expected some, check that the account allows IMAP, then choose New scan."

    /// Under the list of results kept from a scan that could not read some folders.
    static let unavailableFoldersNotice = "Some folders couldn’t be read in that scan, so the mail in them isn’t included."

    /// New scan's tooltip over results of files read on their own.
    static let newScanHelp = "Scans your email accounts and adds what it finds to these results"

    /// The list's one row when nothing was found.
    static func emptyList(finished: Bool, mail: Bool) -> String {
        guard mail else { return finished ? "No subscriptions in these files." : "No suggestions from the files read." }
        return finished ? "No new subscriptions in the emails checked." : "No suggestions from the emails read."
    }

    /// "Reading 2 of 5 files": the file being read now, while chosen files are read.
    static func filesReading(_ reading: FilesReading) -> String {
        reading.total == 1 ? "Reading 1 file" : "Reading \(min(reading.done + 1, reading.total)) of \(reading.total) files"
    }

    /// The footer of results read back from disk ends with the day their scan ended, so old
    /// results say how old they are: "… · read 2 Dec". The day is the Mac's own, not GMT.
    static func footer(_ progress: Progress, storedEnd: Date?, now: Date, locale: Locale = .current,
                       timeZone: TimeZone = .current) -> String {
        let lines = footerLines(progress, storedEnd: storedEnd, now: now, locale: locale, timeZone: timeZone)
        return ([lines.main] + lines.details).joined(separator: " · ")
    }

    /// The footer's two lines, the day the results were read ("read 2 Dec") last among the details.
    static func footerLines(_ progress: Progress, storedEnd: Date?, now: Date, locale: Locale = .current,
                            timeZone: TimeZone = .current) -> (main: String, details: [String]) {
        var lines = footerLines(progress)
        guard let storedEnd, progress.state != .scanning else { return lines }
        lines.details.append("read " + readDay(storedEnd, now: now, locale: locale, timeZone: timeZone))
        return lines
    }

    /// "2 Dec" within the year of `now`, else "2 Dec 2025", in `timeZone`.
    static func readDay(_ date: Date, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var style = Date.FormatStyle(locale: locale, timeZone: timeZone).day().month(.abbreviated)
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
        style.calendar = calendar
        return date.formatted(style)
    }

    /// The time so far, counting up: "6:12", and "1:04:30" past an hour.
    static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        if whole >= 3600 { return String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// "45 s", "12 min", "1 h 5 min".
    static func duration(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded()))
        if whole < 60 { return "\(whole) s" }
        let minutes = Int((Double(whole) / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    // MARK: - In the background

    /// Ticks in the bottom bar's chip while a scan reads.
    static let chipTickCount = 28

    /// A run of the chip's mono label: words in `inkMuted`, values in `ink`.
    struct ChipRun: Equatable, Sendable {
        let text: String
        var isValue = false
    }

    /// The bottom bar's chip, in place of its status line, while Import is not on screen.
    enum Chip: Equatable, Sendable {
        /// A scan is reading: "READING EMAIL · 2 FOUND", the ticks and "62%"; "READING FILES"
        /// while chosen files are read.
        case reading(found: Int, percent: Int?, lit: Int?, files: Bool = false)
        /// A scan ended while Import was not on screen and its results are not seen yet, in
        /// words that follow how it ended: "EMAIL READ · 6 FOUND · 2 TO CHECK",
        /// "EMAIL NOT FINISHED · 2 FOUND" or "SCAN STOPPED · 2 FOUND", then "REVIEW ›";
        /// "FILES READ · 2 FOUND" after a read of files.
        case done(ending: ScanState, found: Int, toCheck: Int, files: Bool = false)

        /// The label, run by run.
        var runs: [ChipRun] {
            switch self {
            case .reading(let found, _, _, let files):
                [ChipRun(text: files ? "Reading files · " : "Reading email · "), ChipRun(text: "\(found)", isValue: true),
                 ChipRun(text: " found")]
            case .done(let ending, let found, let toCheck, let files):
                [ChipRun(text: Chip.title(ending, files: files) + " · "), ChipRun(text: "\(found)", isValue: true),
                 ChipRun(text: " found")]
                    + (ending == .finished && toCheck > 0
                       ? [ChipRun(text: " · "), ChipRun(text: "\(toCheck)", isValue: true), ChipRun(text: " to check")] : [])
            }
        }

        var label: String { runs.map(\.text).joined() }

        /// "62%", while the amount of work is known.
        var percentText: String? {
            guard case .reading(_, let percent?, _, _) = self else { return nil }
            return "\(percent)%"
        }

        /// "Review ›" after the scan.
        var trailing: String? {
            if case .done = self { return "Review ›" }
            return nil
        }

        /// What VoiceOver reads for the whole chip, a button that opens Import.
        var accessibility: String {
            switch self {
            case .reading(let found, let percent, _, let files):
                ([files ? "Reading files" : "Reading email"] + (percent.map { ["\($0)%"] } ?? []) + ["\(found) found"])
                    .joined(separator: ", ") + ". Open Import"
            case .done(let ending, let found, let toCheck, let files):
                ([Chip.title(ending, files: files), "\(found) found"] + (ending == .finished && toCheck > 0 ? ["\(toCheck) to check"] : []))
                    .joined(separator: ", ") + ". Open Import"
            }
        }

        /// How the scan ended, first on the done chip. A scan that failed or was stopped
        /// never says the email was read.
        static func title(_ ending: ScanState, files: Bool = false) -> String {
            if files {
                return switch ending {
                case .finished, .scanning: "Files read"
                case .incomplete: "Files not finished"
                case .stopped: "Reading stopped"
                }
            }
            return switch ending {
            case .finished, .scanning: "Email read"
            case .incomplete: "Email not finished"
            case .stopped: "Scan stopped"
            }
        }
    }

    /// The chip for the scan's phase: reading while a scan runs; done once one ended out of
    /// sight until Import is opened (`unseen`); otherwise none, and the status line shows.
    /// `found` is the main list's count and `toCheck` the header's.
    /// `ending` is how the results in memory ended (stored results carry theirs).
    /// `files`: the read is, or was, of chosen files.
    static func chip(_ progress: Progress?, ending: ScanState, found: Int, toCheck: Int, unseen: Bool,
                     files: Bool = false) -> Chip? {
        if let progress, progress.state == .scanning {
            return .reading(found: found, percent: percent(progress), lit: litTicks(progress, count: chipTickCount),
                            files: files)
        }
        guard unseen, ending != .scanning else { return nil }
        return .done(ending: ending, found: found, toCheck: toCheck, files: files)
    }

    /// Whether results left unseen are seen now: Import is the window's screen and the
    /// window is the active one (it appears active), on appear or when it comes forward.
    static func seesResults(importShowing: Bool, windowActive: Bool) -> Bool {
        importShowing && windowActive
    }

    /// Whether the results of a scan that just ended are left unseen: Import was not on
    /// screen as it ended. Opening Import sees them.
    static func unseenAfterEnd(importOnScreen: Bool) -> Bool { !importOnScreen }

    /// Import's footer button: leaving a running scan sends it to the background.
    static func doneLabel(_ phase: MailFinder.Phase) -> String {
        phase == .scanning ? "Run in background" : "Done"
    }

    /// The notification a scan sends as it ends.
    struct EndNotice: Equatable, Sendable {
        let title: String
        let body: String
    }

    /// The notice's identifier and its `userInfo` key, which the notification delegate
    /// turns into "open Import". Outside the reminders' `obolo.` namespace, so rescheduling
    /// reminders never touches it.
    static let endNoticeKey = "mailImport.ended"

    /// The notice for how the scan ended; none for a scan the user stopped.
    /// `files`: the read was of chosen files ("Files read").
    static func endNotice(ending: ScanState, found: Int, toCheck: Int, files: Bool = false) -> EndNotice? {
        switch ending {
        case .finished:
            let body = found == 0 ? "Nothing new found"
                : toCheck > 0 ? "\(found) found · \(toCheck) to check" : "\(found) found"
            return EndNotice(title: files ? "Files read" : "Email read", body: body)
        case .incomplete:
            return EndNotice(title: files ? "File reading stopped early" : "Email reading stopped early",
                             body: found == 0 ? "Nothing found so far" : "\(found) found so far")
        case .stopped, .scanning:
            return nil
        }
    }

    /// A scan that ends posts a notification only when the user is not looking at Import
    /// (it is not on screen, or the app is not active), never in a demo, never for a scan the
    /// user stopped, and only with notifications already allowed: Import never asks for the
    /// permission.
    static func endNoticeDue(ending: ScanState, isDemo: Bool, importOnScreen: Bool, appActive: Bool,
                             notificationsAllowed: Bool) -> Bool {
        (ending == .finished || ending == .incomplete) && !isDemo && notificationsAllowed && !(importOnScreen && appActive)
    }

    // MARK: - Settings

    /// Settings › Data's "Last scan" row under Mail: what is kept and whether Clear works.
    struct KeptRow: Equatable, Sendable {
        let description: String
        let canClear: Bool
        /// Why Clear is off, when it is for a reason the user can wait out.
        let help: String?
    }

    /// `keptEnd` is the day the kept results' scan ended, nil with none kept (always in a
    /// demo). The list of what the file holds stays true to `StoredImportResults`.
    static func keptRow(keptEnd: Date?, scanning: Bool, now: Date, locale: Locale = .current,
                        timeZone: TimeZone = .current) -> KeptRow {
        let description = keptEnd.map {
            "Read \(readDay($0, now: now, locale: locale, timeZone: timeZone)). Kept on this Mac so Import reopens on it: "
                + "subjects, senders, dates, amounts and short excerpts, never whole emails or files."
        } ?? "No results kept"
        if scanning {
            return KeptRow(description: description, canClear: false, help: "A scan is running. Clear it once the scan ends.")
        }
        return KeptRow(description: description, canClear: keptEnd != nil, help: nil)
    }

    // MARK: - Start

    /// What an email scan reads, for "What Obolo looks for". It changes when the reader does:
    /// today every email account you add, over IMAP, two years back.
    static let mailSourceDescription = "Every email account you add, all received mail of the last 2 years, read-only over IMAP: Obolo can’t send, delete, move or mark anything as read."

    /// The Start screen's note on what is read and what is kept.
    static let privacyNote = EmailSetupPresentation.privacyNote

    // MARK: - Files

    /// The Files card: only what works today, no drop and no statements yet.
    static let filesTitle = "Choose invoices or receipts"
    static let filesTypes = "PDF"
    /// Settings › Data's Files row.
    static let filesDescription = "Invoices and receipts: PDF."
    /// Why choosing files is off: email or files are being read.
    static let filesUnavailable = "Available once the current reading ends."

    // MARK: - Add menu

    /// A row of the bottom bar's Add ▾ menu, where Import lives because importing is adding
    /// many at once.
    struct AddMenuRow: Equatable, Sendable {
        enum Action: Equatable, Sendable { case newSubscription, importMail, importFiles }

        let action: Action
        let title: String
        /// The quiet line under the title, as written; the menu draws it in capitals.
        let detail: String?
        let shortcut: String?
        let isEnabled: Bool
        /// Why the row is off, when it is.
        let help: String?

        /// What VoiceOver reads: "Import files, PDF".
        var accessibilityLabel: String {
            let name = title.hasSuffix("…") ? String(title.dropLast()) : title
            return ([name] + [detail, shortcut].compactMap { $0 }).joined(separator: ", ")
        }
    }

    /// New subscription, Import from email with the day the kept results were read (none
    /// without kept results), and Import files, off while email or files are being read.
    /// The day is the footer's and Settings' (`readDay`).
    static func addMenu(keptEnd: Date?, canChooseFiles: Bool, now: Date, locale: Locale = .current,
                        timeZone: TimeZone = .current) -> [AddMenuRow] {
        [
            AddMenuRow(action: .newSubscription, title: "New subscription…", detail: nil, shortcut: "⌘N",
                       isEnabled: true, help: nil),
            AddMenuRow(action: .importMail, title: "Import from email…",
                       detail: keptEnd.map { "Last read " + readDay($0, now: now, locale: locale, timeZone: timeZone) },
                       shortcut: nil, isEnabled: true, help: nil),
            AddMenuRow(action: .importFiles, title: "Import files…", detail: filesTypes, shortcut: nil,
                       isEnabled: canChooseFiles, help: canChooseFiles ? nil : filesUnavailable),
        ]
    }

    /// The row the keyboard lights next among the enabled ones, moving `by` +1 (down) or -1
    /// (up) from `current`. With none lit, down starts at the first and up at the last. It
    /// stops at either end, as All's rows do; nil when no row is enabled.
    static func addMenuStep(from current: Int?, by step: Int, enabled: [Bool]) -> Int? {
        let indices = enabled.indices.filter { enabled[$0] }
        guard let first = indices.first, let last = indices.last else { return nil }
        guard let current else { return step < 0 ? last : first }
        if step < 0 { return indices.last { $0 < current } ?? first }
        return indices.first { $0 > current } ?? last
    }
    /// Files that gave nothing listed under the list before "Show N more".
    static let fileNoticesShown = 3

    /// Why a file gave nothing, in a few plain words; nil for one that gave evidence.
    static func fileReason(_ outcome: ImportedFile.Outcome) -> String? {
        switch outcome {
        case .found: nil
        case .nothingToAdd: "nothing to add"
        case .statement: "looks like a bank statement, not read yet"
        case .noText: "no text to read"
        case .tooLarge: "too large"
        case .notPDF: "not a PDF"
        case .couldNotOpen: "couldn’t be opened"
        case .couldNotRead: "couldn’t be read"
        }
    }

    /// The quiet notice under the list: one line per file that gave nothing, in the order
    /// read, "scan.pdf · no text to read", then the files one pick left out.
    static func fileNotices(_ files: [ImportedFile], leftOut: Int = 0) -> [String] {
        files.compactMap { file in fileReason(file.outcome).map { "\(file.name) · \($0)" } }
            + (leftOut > 0 ? ["\(leftOut) more \(leftOut == 1 ? "file" : "files") not read · up to \(ImportFileReader.maxFiles) at a time"] : [])
    }

    /// An opened row's kind for a file: "Receipt · PDF", "Invoice · PDF", or the event's own
    /// kind ("Price change · PDF").
    static func fileKind(_ item: MailEvidence, source: FileSource) -> String {
        let name = switch item.kind {
        case .charge: "Receipt"
        case .upcomingCharge: "Invoice"
        default: eventName(item.kind)
        }
        return name + " · PDF"
    }

    /// The file's name where an email has its subject, with ", page 2" when the payment was
    /// read on a known page.
    static func fileTitle(_ source: FileSource) -> String {
        source.page.map { "\(source.name), page \($0)" } ?? source.name
    }
}
