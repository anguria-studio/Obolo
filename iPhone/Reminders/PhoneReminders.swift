import Foundation
import Observation
import OboloCore
import UserNotifications

/// The system's notifications, as far as reminders need them. A test and a fixture give their
/// own, which schedules nothing.
protocol ReminderCenter: Sendable {
    func status() async -> ReminderPermission
    /// Asks, the first time; whether it may.
    func ask() async -> Bool
    func pendingIdentifiers() async -> [String]
    func add(_ reminder: PlannedReminder) async
    func remove(_ identifiers: [String]) async
}

enum ReminderPermission: Equatable, Sendable {
    case notAsked, refused, allowed
}

/// Keeps what the system has queued the same as what the library says.
@MainActor
@Observable
final class PhoneReminders {
    /// As last read: it can change in iOS Settings.
    private(set) var permission = ReminderPermission.notAsked

    @ObservationIgnored private let center: any ReminderCenter
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let updateBackgroundRefresh: @Sendable (Date?) async -> Void
    /// The run under way or waiting. The next one starts once it has ended.
    @ObservationIgnored private(set) var run: Task<Void, Never>?

    init(
        center: any ReminderCenter,
        delay: Duration = .milliseconds(400),
        updateBackgroundRefresh: @escaping @Sendable (Date?) async -> Void = { _ in }
    ) {
        self.center = center
        self.delay = delay
        self.updateBackgroundRefresh = updateBackgroundRefresh
    }

    /// Schedules what the current ledger says once foreground changes settle.
    func reschedule(_ ledger: @escaping @MainActor () -> Ledger?) {
        run?.cancel()
        enqueue { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.update(ledger)
        }
    }

    /// Uses the saved library, even when iOS wakes an app whose foreground model hasn't
    /// loaded. Reuses the same queue so an edit can supersede an in-flight refill.
    func refill(
        from store: DocumentStore,
        now: @escaping @Sendable () -> Date = Date.init,
        calendar: Calendar = .autoupdatingCurrent
    ) async {
        let task = enqueue { [weak self] in
            guard let self else { return }
            // Keep a retry pending in case the file is temporarily inaccessible or iOS
            // ends this task before a new notification schedule is ready.
            await updateBackgroundRefresh(now().addingTimeInterval(Self.retryInterval))
            guard !Task.isCancelled, let document = try? await store.load() else { return }
            await update { Ledger(document: document, today: now(), calendar: calendar) }
        }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static let retryInterval: TimeInterval = 24 * 60 * 60
    private static let minimumRefillInterval: TimeInterval = 6 * 60 * 60
    private static let maximumRefillInterval: TimeInterval = 7 * 24 * 60 * 60

    @discardableResult
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = run
        let task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await operation()
        }
        run = task
        return task
    }

    /// Ask again after about a quarter of the queue fires, with room for an iOS delay.
    private func nextRefill(after now: Date, for reminders: [PlannedReminder]) -> Date? {
        guard !reminders.isEmpty else { return nil }
        let target = reminders[(reminders.count - 1) / 4].fire
        return min(max(target, now.addingTimeInterval(Self.minimumRefillInterval)),
                   now.addingTimeInterval(Self.maximumRefillInterval))
    }

    /// First what is not wanted any more goes, then what is wanted comes, each in its own
    /// place. Overtaken, it stops; the next run starts from what it left, and ends right.
    private func update(_ ledger: @MainActor () -> Ledger?) async {
        permission = await center.status()
        guard !Task.isCancelled, let ledger = ledger() else { return }
        let isOn = ledger.document.settings.notificationsEnabled && permission == .allowed
        let wanted = isOn ? ReminderPlan.reminders(for: ledger) : []
        let keep = Set(wanted.map(\.identifier))
        let stale = await center.pendingIdentifiers().filter { $0.hasPrefix(ReminderWords.identifierPrefix) && !keep.contains($0) }
        guard !Task.isCancelled else { return }
        if !stale.isEmpty { await center.remove(stale) }
        for reminder in wanted {
            guard !Task.isCancelled else { return }
            await center.add(reminder)
        }
        guard !Task.isCancelled else { return }
        await updateBackgroundRefresh(nextRefill(after: ledger.today, for: wanted))
    }

    func refreshPermission() async { permission = await center.status() }

    /// Asks iOS, which it does only once.
    func ask() async {
        _ = await center.ask()
        permission = await center.status()
    }

    /// The switch. Turned on, it asks iOS the first time, and only then.
    func turn(_ on: Bool, in model: PhoneLibrary) async throws {
        if on, permission == .notAsked { await ask() }
        try await model.setNotificationsEnabled(on)
        // The permission may be new where the setting was not.
        model.refreshLedger()
    }
}

/// The real one.
struct SystemReminderCenter: ReminderCenter {
    func status() async -> ReminderPermission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .refused
        default: .allowed
        }
    }

    func ask() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func pendingIdentifiers() async -> [String] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier)
    }

    func add(_ reminder: PlannedReminder) async {
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = reminder.body
        content.sound = .default
        // What a tap opens.
        content.userInfo = ["subscriptionID": reminder.subscriptionID.uuidString]
        let request = UNNotificationRequest(
            identifier: reminder.identifier, content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: reminder.components, repeats: false)
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    func remove(_ identifiers: [String]) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}

/// Nothing is asked and nothing is scheduled: a fixture, or a held clock.
struct NoReminderCenter: ReminderCenter {
    func status() async -> ReminderPermission { .notAsked }
    func ask() async -> Bool { false }
    func pendingIdentifiers() async -> [String] { [] }
    func add(_ reminder: PlannedReminder) async {}
    func remove(_ identifiers: [String]) async {}
}
