import Foundation
import FoundationModels
import Observation

@MainActor @Observable
final class MailFinder {
    enum Phase { case connect, connecting, choose, scanning, finished }
    var phase: Phase = .connect
    var accounts: [MailAccount] = []
    var selectedID: String?
    var detail = ""
    var error: String?
    var checked = 0
    var total = 0
    var skipped = 0
    var suggestions: [MailSuggestion] = []
    @ObservationIgnored private var work: Task<Void, Never>?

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
        suggestions = []
        checked = 0
        total = 0
        skipped = 0
        phase = .scanning
        detail = "Looking for billing messages…"
        work = Task {
            do {
                let headers = try await MailReader.fetch(["headers", id], as: [MailHeader].self)
                let candidates = headers.filter { $0.age >= -86400 && $0.age <= 396 * 86400 && $0.isBilling }
                    .sorted { $0.age < $1.age }.prefix(30)
                try Task.checkCancellation()
                total = candidates.count
                detail = "Reading billing messages on this Mac…"
                let now = Date()
                for header in candidates {
                    try Task.checkCancellation()
                    do {
                        let message = try await MailReader.fetch(["message", id, header.id], as: BillingMessage.self)
                        let items = try await MailAnalysis.analyze(message, date: now.addingTimeInterval(-header.age))
                        try Task.checkCancellation()
                        for item in items where !suggestions.contains(where: { $0.id == item.id }) {
                            suggestions.append(item)
                        }
                    } catch {
                        try Task.checkCancellation()
                        skipped += 1
                    }
                    checked += 1
                }
                phase = .finished
                detail = "Checked \(checked) of \(headers.count) inbox messages for subscription evidence."
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                phase = .choose
            }
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        if phase == .scanning {
            phase = .finished
            detail = "Stopped after \(checked) of \(total) billing messages."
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
