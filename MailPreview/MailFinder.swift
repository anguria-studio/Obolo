import Foundation
import FoundationModels
import Observation
import OSLog

@MainActor @Observable
final class MailFinder {
    enum Phase { case connect, connecting, choose, scanning, finished, stopped, incomplete }
    var phase: Phase = .connect
    var accounts: [MailAccount] = []
    var selectedID: String?
    var detail = ""
    var error: String?
    var subjectCount = 0
    var dateRange = ""
    var mailboxes: [ScanMailbox] = []
    var checked = 0
    var total = 0
    var skipped = 0
    var suggestions: [MailSuggestion] = []
    private static let log = Logger(subsystem: "studio.anguria.obolo.mailpreview", category: "MailScan")
    @ObservationIgnored private var work: Task<Void, Never>?

    var scanSummary: String {
        let subjects = subjectCount == 1 ? "subject" : "subjects"
        let analyzed = checked - skipped
        let messages = analyzed == 1 ? "message" : "messages"
        return "\(subjectCount) \(subjects) checked · \(analyzed) billing \(messages) analyzed"
    }

    var suggestionCount: String {
        suggestions.count == 1 ? "1 suggestion" : "\(suggestions.count) suggestions"
    }

    func connect() {
        cancel()
        accounts = []
        selectedID = nil
        error = nil
        phase = .connecting
        work = Task {
            do {
                let found = try await MailReader.fetch(["accounts"], as: [MailAccount].self)
                try Task.checkCancellation()
                accounts = found
                selectedID = found.count == 1 ? found.first?.id : nil
                phase = .choose
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                phase = .connect
            }
        }
    }

    func scan() {
        guard let id = selectedID else { return }
        cancel()
        error = nil
        guard case .available = SystemLanguageModel.default.availability else {
            error = "Apple’s on-device model is unavailable. Check Apple Intelligence in System Settings and let the model finish downloading, then try again."
            return
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let window = MailScanWindow(now: Date(), calendar: calendar)
        suggestions = []
        subjectCount = 0
        mailboxes = []
        dateRange = window.label
        checked = 0
        total = 0
        skipped = 0
        phase = .scanning
        detail = "Finding mailboxes in Apple Mail…"
        Self.log.notice("Scan started. Range: \(Int(window.start.timeIntervalSince1970)) through \(Int(window.end.timeIntervalSince1970)).")
        let started = ContinuousClock.now
        work = Task {
            do {
                let paths = try await MailReader.fetch(["mailboxes", id], as: [[String]].self)
                try Task.checkCancellation()
                mailboxes = ScanMailbox.select(from: paths)
                guard !mailboxes.isEmpty else { throw FinderError("Apple Mail hasn’t exposed a mailbox to search for this account.") }
                Self.log.notice("Selected \(self.mailboxes.count) mailboxes.")
                var selector = BillingCandidate.Selector()
                for period in window.months {
                    let month = period.start.formatted(.dateTime.month(.wide).year())
                    var batch = [BillingCandidate]()
                    for box in mailboxes {
                        try Task.checkCancellation()
                        detail = "Checking \(month) in \(box.label)…"
                        let bounds = [period.start, period.end].map { String(Int($0.timeIntervalSince1970)) }
                        let args = ["headers", id] + bounds + box.path
                        let headers = try await MailReader.fetch(args, as: [MailHeader].self)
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
                }
                phase = .finished
                let elapsed = started.duration(to: .now).components.seconds
                Self.log.notice("Scan complete. Subjects: \(self.subjectCount). Analyzed: \(self.checked - self.skipped). Failed: \(self.skipped). Suggestions: \(self.suggestions.count). Elapsed seconds: \(elapsed).")
            } catch {
                guard !Task.isCancelled else { return }
                Self.log.error("Scan incomplete. Subjects checked: \(self.subjectCount). Messages processed: \(self.checked).")
                self.error = error.localizedDescription
                phase = .incomplete
            }
        }
    }

    private func analyze(_ candidate: BillingCandidate, accountID: String, month: String) async throws {
        let ordinal = checked + 1
        detail = "Reading billing message \(ordinal) · \(month)…"
        Self.log.notice("Reading billing message \(ordinal).")
        do {
            let args = ["message", accountID, candidate.header.id] + candidate.mailbox.path
            let message = try await MailReader.fetch(args, as: BillingMessage.self)
            try Task.checkCancellation()
            detail = "Analyzing billing message \(ordinal) · \(month)…"
            Self.log.notice("Analyzing billing message \(ordinal).")
            let items = try await MailAnalysis.analyze(message, date: candidate.date)
            try Task.checkCancellation()
            for item in items where !suggestions.contains(where: { $0.id == item.id }) {
                suggestions.append(item)
            }
        } catch {
            try Task.checkCancellation()
            skipped += 1
            Self.log.error("Billing message \(ordinal) could not be processed.")
        }
        checked += 1
    }

    func cancel() {
        work?.cancel()
        work = nil
        if phase == .scanning {
            phase = .stopped
            Self.log.notice("Scan stopped. Processed: \(self.checked) of \(self.total).")
        } else if phase == .connecting {
            phase = .connect
        }
    }

    func disconnect() {
        cancel()
        phase = .connect
        accounts = []
        selectedID = nil
        suggestions = []
        error = nil
    }
}
