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
    var subjectCount = 0
    var dateRange = ""
    var mailboxes: [ScanMailbox] = []
    var checked = 0
    var total = 0
    var skipped = 0
    private(set) var gmailCooldown: Int?
    private(set) var gmailNeedsReconnect = false
    private(set) var gmailCanResume = false
    private(set) var skipReasons: [String: Int] = [:]
    @ObservationIgnored private var findings: [MailFinding] = []
    @ObservationIgnored private var providerFindings: [MailFinding] = []
    @ObservationIgnored private var providerSuggestions: [MailProductHistory] = []
    @ObservationIgnored private var providerChanged = false
    @ObservationIgnored private var playDiscoveryComplete = false
    @ObservationIgnored private var scanDate = Date()
    var generalSearchStart: Date?
    var modelAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }
    private(set) var suggestions: [MailProductHistory] = []
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "studio.anguria.obolo.mailpreview", category: "MailScan")
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var gmailProgress: GmailProgress?

    @MainActor private final class GmailProgress {
        let account: String?
        let window: MailScanWindow
        let scopes: [(DateInterval, GmailReader.SearchScope)]
        var scopeIndex = 0
        var seen = Set<String>()
        var pageToken: String?
        var usedTokens = Set<String>()
        var pending: [String]?
        var nextPageToken: String?
        var messageIndex = 0

        init(account: String?, window: MailScanWindow) {
            self.account = account
            self.window = window
            scopes = [(window.playHistory, .googlePlay), (window.extendedHistory, .payPal),
                      (window.extendedHistory, .membershipDocuments)] + window.months.map { ($0, .billing) }
        }
    }

    var scanSummary: String {
        let subjects = subjectCount == 1 ? "subject" : "subjects"
        let analyzed = checked - skipped
        let messages = analyzed == 1 ? "message" : "messages"
        if gmailAddress != nil {
            return "\(total) billing \(total == 1 ? "match" : "matches") in Gmail · \(analyzed) \(messages) analyzed"
        }
        return "\(subjectCount) \(subjects) checked · \(analyzed) billing \(messages) analyzed"
    }

    var suggestionCount: String {
        suggestions.count == 1 ? "1 suggestion" : "\(suggestions.count) suggestions"
    }

    func connectGmail() {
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
        guard phase == .gmailReady || (phase == .choose && selectedID != nil && !checkingFolders && !mailboxes.isEmpty) else { return }
        cancel()
        clearGmailProgress()
        error = nil
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let window = MailScanWindow(now: Date(), calendar: calendar)
        clearResults()
        scanDate = window.end
        generalSearchStart = window.start
        dateRange = window.label
        if gmail != nil {
            dateRange = "Google Play · 26 months   |   PayPal and Basic-Fit · 4 years   |   General mail · 13 months"
            gmailProgress = GmailProgress(account: gmailAddress, window: window)
        }
        detail = "Checking billing subjects…"
        Self.log.notice("Scan started. Range: \(Int(window.start.timeIntervalSince1970)) through \(Int(window.end.timeIntervalSince1970)).")
        startScan(window: window)
    }

    func resumeGmail() {
        guard gmailCanResume, let progress = gmailProgress, progress.account == gmailAddress, gmail != nil else { return }
        startScan(window: progress.window, resuming: true, after: work)
    }

    private func startScan(window: MailScanWindow, resuming: Bool = false, after previous: Task<Void, Never>? = nil) {
        error = nil
        gmailCanResume = false
        gmailNeedsReconnect = false
        gmailCooldown = nil
        phase = .scanning
        if resuming { detail = "Resuming Gmail scan…" }
        let started = ContinuousClock.now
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
                phase = .finished
                let elapsed = started.duration(to: .now).components.seconds
                let priced = suggestions.filter { $0.prefill.price != nil }.count
                Self.log.notice("Price prefill available for \(priced) of \(self.suggestions.count) suggestions.")
                Self.log.notice("Scan complete. Matches: \(self.total). Analyzed: \(self.checked - self.skipped). Failed: \(self.skipped). Suggestions: \(self.suggestions.count). Elapsed seconds: \(elapsed).")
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
                Self.log.error("Scan incomplete. Messages processed: \(self.checked).")
                self.error = error.localizedDescription
                phase = .incomplete
            }
        }
    }

    private func clearGmailProgress() {
        gmailProgress = nil
        gmailCooldown = nil
        gmailCanResume = false
        gmailNeedsReconnect = false
    }

    private func clearResults() {
        findings = []
        providerFindings = []
        providerSuggestions = []
        providerChanged = false
        playDiscoveryComplete = false
        suggestions = []
        generalSearchStart = nil
        dateRange = ""
        subjectCount = 0
        checked = 0
        total = 0
        skipped = 0
        skipReasons = [:]
    }

    private func scanMail(_ id: String, window: MailScanWindow) async throws {
        var selector = BillingCandidate.Selector()
        for period in window.months {
            let month = period.start.formatted(.dateTime.month(.wide).year())
            var batch = [BillingCandidate]()
            for box in mailboxes {
                try Task.checkCancellation()
                detail = "Checking \(month) in \(box.label)…"
                let bounds = [period.start, period.end].map { String(Int($0.timeIntervalSince1970)) }
                let args = ["headers", id] + bounds + [String(box.handle)]
                let headers = try await reader.fetch(args, as: [MailHeader].self)
                try Task.checkCancellation()
                subjectCount += headers.count
                let fetched = Date()
                batch += headers.filter(\.isBilling).map {
                    BillingCandidate(header: $0, mailbox: box, date: fetched.addingTimeInterval(-$0.age))
                }
            }
            let candidates = selector.select(batch)
            total += candidates.count
            Self.log.notice("Date slice from \(Int(period.start.timeIntervalSince1970)). Cumulative subjects: \(self.subjectCount). New billing matches: \(candidates.count).")
            for candidate in candidates {
                try Task.checkCancellation()
                try await analyze(candidate, accountID: id, month: month)
            }
            publishProviderChanges()
        }
        finishPlayDiscovery()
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
        let window = progress.window
        scanDate = window.end
        generalSearchStart = window.start
        var reader = reader
        reader.onRetry = { [weak self, weak progress] seconds in
            await MainActor.run {
                guard !Task.isCancelled, let self, let progress,
                      self.gmailProgress === progress, self.phase == .scanning else { return }
                self.gmailCooldown = seconds > 0 ? seconds : nil
            }
        }
        defer {
            if gmailProgress === progress {
                gmailCooldown = nil
                publishProviderChanges()
            }
        }
        while progress.scopeIndex < progress.scopes.count {
            try Task.checkCancellation()
            let (period, scope) = progress.scopes[progress.scopeIndex]
            let month = switch scope {
            case .googlePlay: "Google Play subscriptions"
            case .payPal: "PayPal history"
            case .membershipDocuments: "Basic-Fit membership documents"
            case .billing: period.start.formatted(.dateTime.month(.wide).year())
            }

            if progress.pending == nil {
                detail = "Searching Gmail · \(month)…"
                let page = try await reader.page(in: period, scope: scope, token: progress.pageToken)
                try Task.checkCancellation()
                let ids = (page.messages ?? []).compactMap { progress.seen.insert($0.id).inserted ? $0.id : nil }
                progress.pending = ids
                progress.nextPageToken = page.nextPageToken
                progress.messageIndex = 0
                total += ids.count
                Self.log.notice("Gmail search page. Cumulative billing matches: \(self.total).")
            }

            if let ids = progress.pending {
                while progress.messageIndex < ids.count {
                    try Task.checkCancellation()
                    let id = ids[progress.messageIndex]
                    detail = "Reading Gmail message \(checked + 1) of \(total) found · \(month)…"
                    let included = try await processGmailMessage(id, from: reader, period: period, scope: scope, month: month,
                                                                progress: progress)
                    // Commit the request once. A stop can occur as the actor returns from
                    // collection. Resume waits for that task before reusing its cursor.
                    guard gmailProgress === progress else { return }
                    progress.messageIndex += 1
                    if included { checked += 1 } else { total -= 1 }
                }
            }

            publishProviderChanges()
            if let token = progress.nextPageToken {
                guard progress.usedTokens.insert(token).inserted else {
                    throw FinderError("Gmail repeated a page of results. Start a new scan to retry.")
                }
                progress.pageToken = token
            } else {
                if scope == .googlePlay { finishPlayDiscovery() }
                progress.scopeIndex += 1
                progress.pageToken = nil
                progress.usedTokens.removeAll()
            }
            progress.pending = nil
            progress.nextPageToken = nil
        }
    }

    private func processGmailMessage(
        _ id: String, from reader: GmailReader, period: DateInterval, scope: GmailReader.SearchScope,
        month: String, progress: GmailProgress
    ) async throws -> Bool {
        let message: BillingMessage
        let date: Date
        do {
            (message, date) = try await reader.message(id)
        } catch let failure as GmailAPIError where failure.status == 404 {
            try Task.checkCancellation()
            recordSkip(failure)
            return true
        }
        try Task.checkCancellation()
        if (scope == .googlePlay && !PlayReceipt.isPlaySender(message.sender)) ||
            (scope == .payPal && !PayPalReceipt.isPayPalSender(message.sender)) ||
            (scope == .membershipDocuments && !MailReader.isBasicFitSender(message.sender)) {
            progress.seen.remove(id)
            return false
        }
        guard date >= period.start, date < period.end, date <= progress.window.end else { return false }
        detail = "Analyzing message \(checked + 1) on this Mac · \(month)…"
        do {
            let sourceURL = MailSourceLink.gmail(messageID: id, account: progress.account)
            try await collect(message, date: date, messageID: id, sourceURL: sourceURL)
        } catch {
            try Task.checkCancellation()
            recordSkip(error)
        }
        return true
    }

    private func recordSkip(_ error: Error) {
        let reason = Self.skipReason(error)
        skipped += 1
        skipReasons[reason, default: 0] += 1
        let underlying = error as NSError
        Self.log.notice("Skipped message. Reason: \(reason, privacy: .public). Error domain: \(underlying.domain, privacy: .public). Code: \(underlying.code).")
    }

    private static func skipReason(_ error: Error) -> String {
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
        case let api as GmailAPIError where api.status == 404: return "Message or attachment unavailable"
        case LanguageModelSession.GenerationError.exceededContextWindowSize: return "Too long for the model"
        case LanguageModelSession.GenerationError.unsupportedLanguageOrLocale: return "Language unsupported by the model"
        case LanguageModelSession.GenerationError.guardrailViolation, LanguageModelSession.GenerationError.refusal: return "Declined by the model"
        case LanguageModelSession.GenerationError.rateLimited: return "Model temporarily busy"
        case LanguageModelSession.GenerationError.decodingFailure: return "Model response could not be read"
        case LanguageModelSession.GenerationError.assetsUnavailable: return "On-device model unavailable"
        default: return "Processing error"
        }
    }

    private func collect(_ message: BillingMessage, date: Date, messageID: String, sourceURL: URL?) async throws {
        if PlayReceipt.isPlaySender(message.sender) {
            try Task.checkCancellation()
            if let receipt = PlayReceipt.parse(message, date: date) {
                let event: MailEvent = switch receipt.kind {
                case .cancelled, .expired: .cancelled
                case .billingProblem, .suspended: .billingProblem
                default: .ongoing
                }
                let item = MailSuggestion(name: receipt.plan, event: event, excerpt: receipt.excerpt,
                                          subject: message.subject, date: receipt.date, canPrefillPrice: false)
                var finding = MailFinding(messageID: messageID, suggestion: item, facts: nil, sender: message.sender)
                finding.sourceURL = sourceURL
                finding.playReceipt = receipt
                providerFindings.append(finding)
                providerChanged = true
            }
            return
        }
        if PayPalReceipt.isPayPalSender(message.sender) {
            try Task.checkCancellation()
            if let receipt = PayPalReceipt.parse(message, date: date) {
                let item = MailSuggestion(name: receipt.merchant, event: receipt.kind == .cancelled ? .cancelled : .ongoing,
                                          excerpt: receipt.excerpt, subject: message.subject, date: receipt.date, canPrefillPrice: false)
                var finding = MailFinding(messageID: messageID, suggestion: item, facts: nil, sender: message.sender)
                finding.sourceURL = sourceURL
                finding.payPalReceipt = receipt
                providerFindings.append(finding)
                providerChanged = true
            }
            return
        }
        let observations = try await MailAnalysis.findings(in: message, date: date, messageID: messageID)
        try Task.checkCancellation()
        guard !observations.isEmpty else { return }
        findings.append(contentsOf: observations.map { observation in
            var linked = observation
            linked.sourceURL = sourceURL
            return linked
        })
        publishSuggestions()
    }

    private func publishProviderChanges() {
        guard providerChanged else { return }
        providerChanged = false
        // A later page may contain a cancellation for a plan on an earlier page.
        let play = playDiscoveryComplete ? PlayHistory.suggestions(from: providerFindings, asOf: scanDate) : []
        providerSuggestions = play + PayPalHistory.suggestions(from: providerFindings, asOf: scanDate)
        publishSuggestions()
    }

    private func finishPlayDiscovery() {
        playDiscoveryComplete = true
        providerChanged = true
        publishProviderChanges()
    }

    private func publishSuggestions() {
        var direct = MailProductHistory.group(findings)
        if let generalSearchStart {
            for index in direct.indices {
                direct[index].currentTermsSince = generalSearchStart
            }
        }
        suggestions = (direct + providerSuggestions).sorted {
            let lhs = $0.latestEvent?.suggestion.date ?? .distantPast
            let rhs = $1.latestEvent?.suggestion.date ?? .distantPast
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
    }

    private func analyze(_ candidate: BillingCandidate, accountID: String, month: String) async throws {
        let ordinal = checked + 1
        detail = "Reading billing message \(ordinal) · \(month)…"
        Self.log.notice("Reading billing message \(ordinal).")
        do {
            let args = ["message", accountID, candidate.header.id, String(candidate.mailbox.handle)]
            let message = try await reader.fetch(args, as: BillingMessage.self)
            try Task.checkCancellation()
            detail = "Analyzing billing message \(ordinal) · \(month)…"
            Self.log.notice("Analyzing billing message \(ordinal).")
            let key = candidate.header.identity.isEmpty ? "\(candidate.mailbox.handle)/\(candidate.header.id)" : candidate.header.identity
            let sourceURL = MailSourceLink.appleMail(messageID: message.internetMessageID,
                                                    discoveredID: candidate.header.identity)
            try await collect(message, date: candidate.date, messageID: key, sourceURL: sourceURL)
        } catch {
            try Task.checkCancellation()
            recordSkip(error)
            Self.log.error("Billing message \(ordinal) could not be processed.")
        }
        checked += 1
    }

    func cancel() {
        work?.cancel()
        publishProviderChanges()
        if phase == .scanning {
            gmailCooldown = nil
            gmailCanResume = gmailProgress != nil
            phase = .stopped
            Self.log.notice("Scan stopped. Processed: \(self.checked) of \(self.total).")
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
        authorization.disconnect()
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
