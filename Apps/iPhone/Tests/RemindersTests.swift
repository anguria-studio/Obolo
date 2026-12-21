import Foundation
import OboloCore
import OboloImport
import Testing
import UserNotifications

/// Keeps what it is given, as the system does. `slow` lets another run overtake one.
private actor FakeCenter: ReminderCenter {
    var pending: [String: PlannedReminder?] = ["other.app": nil, "obolo.stale": nil]
    var permission: ReminderPermission
    var refreshDates: [Date?] = []
    let slow: Bool

    init(_ permission: ReminderPermission = .allowed, slow: Bool = false) {
        self.permission = permission
        self.slow = slow
    }

    func set(_ permission: ReminderPermission) { self.permission = permission }
    func updateRefresh(_ date: Date?) { refreshDates.append(date) }
    func status() -> ReminderPermission { permission }
    func ask() -> Bool {
        permission = .allowed
        return true
    }
    func pendingIdentifiers() -> [String] { Array(pending.keys) }
    func add(_ reminder: PlannedReminder) async {
        if slow { try? await Task.sleep(for: .milliseconds(4)) }
        pending[reminder.identifier] = .some(reminder)
    }
    func remove(_ identifiers: [String]) {
        for identifier in identifiers { pending.removeValue(forKey: identifier) }
    }
}

@MainActor
@Suite("Reminders on the phone")
struct RemindersTests {
    enum Tap: CaseIterable {
        case payment, importFinished, dismissal, malformed
    }

    @Test("A notification response finishes on the main thread, including ignored actions", arguments: Tap.allCases)
    func notificationResponse(_ tap: Tap) async {
        let route = ReminderRoute()
        let responder = ReminderTaps(route: route)
        let id = UUID()
        let completedOnMain = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let action = tap == .dismissal ? UNNotificationDismissActionIdentifier : UNNotificationDefaultActionIdentifier
                let userInfo: [AnyHashable: Any] = switch tap {
                case .payment, .dismissal: ["subscriptionID": id.uuidString]
                case .importFinished: [MailFinderPresentation.endNoticeKey: true]
                case .malformed: ["subscriptionID": "bad-id"]
                }
                responder.respond(actionIdentifier: action, userInfo: userInfo) {
                    continuation.resume(returning: Thread.isMainThread)
                }
            }
        }
        #expect(completedOnMain)
        #expect(route.subscription == (tap == .payment ? id : nil))
        #expect(route.wantsImport == (tap == .importFinished))
    }

    @Test("A reminder waits for forms and dismissal, then opens the latest available subscription")
    func routesAfterDismissal() {
        let route = ReminderRoute()
        let first = UUID()
        let latest = UUID()

        route.subscription = first
        #expect(route.next(under: .panelOrSettings) { _ in true } == .dismissCover)
        #expect(route.next(under: .dismissing) { _ in true } == nil)
        // The panel's accepted pick opened a form. Its draft stays until the user closes it.
        #expect(route.next(under: .form) { _ in true } == nil)
        route.subscription = latest
        #expect(route.next(under: .form) { _ in true } == nil)
        #expect(route.next(under: .none) { _ in true } == .showDetail(latest))
        #expect(route.next(under: .none) { _ in true } == nil)
    }

    @Test("A detail makes room for another reminder, and a deleted subscription never opens")
    func replacesOpenDetail() {
        let route = ReminderRoute()
        let shown = UUID()
        let other = UUID()

        route.subscription = shown
        #expect(route.next(under: .detail(shown)) { _ in true } == nil)
        #expect(route.subscription == nil)
        route.subscription = other
        #expect(route.next(under: .detail(shown)) { _ in true } == nil)
        #expect(route.isWaitingForRoom && route.roomWanted == other)
        route.subscription = shown
        #expect(route.next(under: .dismissing) { _ in true } == nil)
        #expect(route.next(under: .none) { _ in true } == .showDetail(shown))
        #expect(!route.isWaitingForRoom)

        route.subscription = other
        #expect(route.next(under: .detail(shown)) { _ in true } == nil)
        #expect(route.next(under: .none) { _ in false } == nil)
        #expect(route.subscription == nil && !route.isWaitingForRoom)
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }()

    private static func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 8) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private static func one(
        _ name: String, anchor: Date, cycle: BillingCycle = .monthly, changes: [PriceChange] = [], lead: Int? = nil,
        status: Status = .active, method: String = ""
    ) -> Subscription {
        Subscription(
            name: name, categoryID: Category.seeded[0].id, price: 10, currency: "EUR", priceChanges: changes, cycle: cycle,
            anchorDate: BillingDay(anchor, calendar: calendar), status: status, reminderLeadDays: lead, paymentMethod: method
        )
    }

    private static func ledger(_ subscriptions: [Subscription], now: Date, lead: Int = 2, isOn: Bool = true) -> Ledger {
        var settings = Settings(baseCurrency: "EUR")
        settings.defaultReminderLeadDays = lead
        settings.notificationsEnabled = isOn
        settings.notificationTime = DateComponents(hour: 9, minute: 0)
        return Ledger(
            document: StoreDocument(
                subscriptions: subscriptions, categories: Category.seeded, rates: RateTable(base: "EUR"), settings: settings
            ),
            today: now, calendar: calendar
        )
    }

    // MARK: What is planned

    @Test("Each coming payment has its lead reminder and its own day's")
    func coming() {
        let one = Self.one("Netflix", anchor: Self.at(2026, 1, 20), method: "Visa")
        let plan = ReminderPlan.reminders(for: Self.ledger([one], now: Self.at(2026, 3, 10)))
        let first = Array(plan.prefix(4))
        #expect(first.map(\.fire) == [Self.at(2026, 3, 18, 9), Self.at(2026, 3, 20, 9), Self.at(2026, 4, 18, 9), Self.at(2026, 4, 20, 9)])
        #expect(first[0].identifier == "obolo.\(one.id.uuidString).2026-03-20.lead")
        #expect(first[1].identifier == "obolo.\(one.id.uuidString).2026-03-20.today")
        #expect(first[1].title == "Netflix renews today")
        #expect(first[0].title.hasPrefix("Netflix renews ") && first[0].title != first[1].title)
        #expect(first[0].body.hasSuffix(" · Visa") && first[0].subscriptionID == one.id)
        #expect(first[0].components == DateComponents(year: 2026, month: 3, day: 18, hour: 9, minute: 0))
    }

    @Test("What is past is skipped, and today's still comes before its time")
    func past() {
        let one = Self.one("A", anchor: Self.at(2026, 1, 20))
        let before = ReminderPlan.reminders(for: Self.ledger([one], now: Self.at(2026, 3, 20, 8)))
        #expect(before.first?.fire == Self.at(2026, 3, 20, 9))
        let after = ReminderPlan.reminders(for: Self.ledger([one], now: Self.at(2026, 3, 20, 10)))
        #expect(after.first?.fire == Self.at(2026, 4, 18, 9))
        // Between the two of one payment.
        let between = ReminderPlan.reminders(for: Self.ledger([one], now: Self.at(2026, 3, 19)))
        #expect(between.first?.fire == Self.at(2026, 3, 20, 9))
    }

    @Test("With no lead there is only the day's own, never two at one moment")
    func noLead() {
        let one = Self.one("A", anchor: Self.at(2026, 1, 20))
        let plan = ReminderPlan.reminders(for: Self.ledger([one], now: Self.at(2026, 3, 10), lead: 0))
        #expect(plan.allSatisfy { $0.identifier.hasSuffix(".today") })
        #expect(Set(plan.map(\.fire)).count == plan.count)
        // A subscription's own lead wins.
        let own = Self.one("B", anchor: Self.at(2026, 1, 20), lead: 7)
        let first = ReminderPlan.reminders(for: Self.ledger([own], now: Self.at(2026, 3, 10), lead: 0)).first
        #expect(first?.fire == Self.at(2026, 3, 13, 9) && first?.identifier.hasSuffix(".lead") == true)
    }

    @Test("On the day overrides an advance reminder without turning reminders off")
    func sameDayOverride() {
        let one = Self.one("A", anchor: Self.at(2026, 1, 20), lead: 0)
        let plan = ReminderPlan.reminders(for: Self.ledger([one], now: Self.at(2026, 3, 10), lead: 2))
        #expect(plan.first?.fire == Self.at(2026, 3, 20, 9))
        #expect(plan.allSatisfy { $0.identifier.hasSuffix(".today") })
    }

    @Test("The soonest 60 of a full library, in order, each its own")
    func soonest() {
        let many = (0..<20).map { Self.one("S\($0)", anchor: Self.at(2026, 1, 1 + $0)) }
        let plan = ReminderPlan.reminders(for: Self.ledger(many, now: Self.at(2026, 3, 10)))
        #expect(plan.count == 60 && Set(plan.map(\.identifier)).count == 60)
        #expect(plan.map(\.fire) == plan.map(\.fire).sorted())
        // Nothing sooner was left out: two a payment, a payment a month each.
        let all = ReminderPlan.reminders(for: Self.ledger(many, now: Self.at(2026, 3, 10)), limit: 400)
        #expect(Array(all.prefix(60)) == plan)
        // A yearly one reaches years ahead.
        let yearly = Self.one("Y", anchor: Self.at(2026, 1, 20), cycle: .yearly)
        #expect(ReminderPlan.reminders(for: Self.ledger([yearly], now: Self.at(2026, 3, 10))).count > 10)
    }

    @Test("The amount is the payment's own: a rise that is coming changes later ones only")
    func amounts() {
        // 8 until the first of April, then 10.
        let old = PriceChange(effectiveFrom: BillingDay(Self.at(2026, 1, 20), calendar: Self.calendar), price: 8, currency: "EUR")
        var one = Self.one("A", anchor: Self.at(2026, 1, 20), changes: [old])
        one.currentPriceSince = BillingDay(Self.at(2026, 4, 1), calendar: Self.calendar)
        let plan = ReminderPlan.reminders(for: Self.ledger([one], now: Self.at(2026, 3, 10)))
        let expected = [Decimal(8), 10].map { Money.amount($0, currency: "EUR") }
        #expect(plan[0].body == expected[0] && plan[2].body == expected[1])
    }

    @Test("Only what bills and is not muted")
    func which() {
        let rows = [
            Self.one("Active", anchor: Self.at(2026, 1, 20)), Self.one("Trial", anchor: Self.at(2026, 3, 25), status: .trial),
            Self.one("Paused", anchor: Self.at(2026, 1, 20), status: .paused), Self.one("Gone", anchor: Self.at(2026, 1, 20), status: .cancelled),
            Self.one("Muted", anchor: Self.at(2026, 1, 20), lead: Subscription.noReminder),
        ]
        let ids = Set(ReminderPlan.reminders(for: Self.ledger(rows, now: Self.at(2026, 3, 10))).map(\.subscriptionID))
        #expect(ids == [rows[0].id, rows[1].id])
    }

    @Test("A clock change keeps the hour")
    func clockChange() {
        let one = Self.one("A", anchor: Self.at(2026, 1, 30), lead: 1)
        let plan = ReminderPlan.reminders(for: Self.ledger([one], now: Self.at(2026, 3, 10)))
        #expect(plan.allSatisfy { $0.components.hour == 9 && Self.calendar.component(.hour, from: $0.fire) == 9 })
    }

    // MARK: What is scheduled

    @Test("What is ours is replaced, nothing else's is touched")
    func replaces() async {
        let center = FakeCenter()
        let reminders = Reminders(center: center, delay: .zero)
        let ledger = Self.ledger([Self.one("A", anchor: Self.at(2026, 1, 20))], now: Self.at(2026, 3, 10))
        reminders.reschedule { ledger }
        await reminders.run?.value
        let wanted = Set(ReminderPlan.reminders(for: ledger).map(\.identifier))
        #expect(Set(await center.pending.keys) == wanted.union(["other.app"]))
        // Deleted: its reminders go with it.
        let empty = Self.ledger([], now: Self.at(2026, 3, 10))
        reminders.reschedule { empty }
        await reminders.run?.value
        #expect(Set(await center.pending.keys) == ["other.app"])
    }

    @Test("Off, refused or not asked: ours are removed and none are added", arguments: [ReminderPermission.refused, .notAsked, .allowed])
    func off(_ permission: ReminderPermission) async {
        let center = FakeCenter(permission)
        let reminders = Reminders(center: center, delay: .zero)
        let ledger = Self.ledger([Self.one("A", anchor: Self.at(2026, 1, 20))], now: Self.at(2026, 3, 10), isOn: permission != .allowed)
        reminders.reschedule { ledger }
        await reminders.run?.value
        #expect(Set(await center.pending.keys) == ["other.app"] && reminders.permission == permission)
    }

    @Test("An unread library changes nothing")
    func unread() async {
        let center = FakeCenter()
        let reminders = Reminders(center: center, delay: .zero)
        reminders.reschedule { nil }
        await reminders.run?.value
        #expect(await center.pending.count == 2)
    }

    @Test("The last of several wins, and leaves no mixture")
    func latest() async {
        let center = FakeCenter(slow: true)
        let reminders = Reminders(center: center, delay: .zero)
        let now = Self.at(2026, 3, 10)
        let first = Self.ledger((0..<20).map { Self.one("S\($0)", anchor: Self.at(2026, 1, 1 + $0)) }, now: now)
        let last = Self.ledger([Self.one("Only", anchor: Self.at(2026, 1, 20))], now: now)
        reminders.reschedule { first }
        // It is in the middle of adding when the next one comes.
        try? await Task.sleep(for: .milliseconds(60))
        reminders.reschedule { last }
        await reminders.run?.value
        #expect(Set(await center.pending.keys) == Set(ReminderPlan.reminders(for: last).map(\.identifier)).union(["other.app"]))
    }

    @Test("A background refill reads the saved library, replaces expired reminders and stays within the limit")
    func refill() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let center = FakeCenter()
        let reminders = Reminders(center: center, delay: .zero) { await center.updateRefresh($0) }
        let start = Self.at(2026, 3, 10)
        var plan = Self.one("Weekly plan", anchor: Self.at(2026, 1, 20), cycle: .weekly)
        let opened = Self.ledger([plan], now: start)
        reminders.reschedule { opened }
        await reminders.run?.value
        let first = Set(await center.pending.keys)
        #expect(first.count == ReminderPlan.limit + 1)

        // Payment dates have gone by and the latest saved data includes a different amount.
        let later = Self.at(2026, 6, 10)
        plan.price = 15
        let saved = Self.ledger([plan], now: later)
        try await store.save(saved.document)
        await reminders.refill(from: store, now: { later }, calendar: Self.calendar)

        let expected = ReminderPlan.reminders(for: saved)
        let pending = await center.pending
        #expect(pending.count == ReminderPlan.limit + 1)
        #expect(Set(pending.keys) == Set(expected.map(\.identifier)).union(["other.app"]))
        #expect(!first.isSubset(of: Set(pending.keys)))
        #expect(expected.allSatisfy { pending[$0.identifier] == .some($0) })
        let next = try #require(await center.refreshDates.last ?? nil)
        #expect(next > later && next <= later.addingTimeInterval(7 * 24 * 60 * 60))

        var disabled = saved.document
        disabled.settings.notificationsEnabled = false
        try await store.save(disabled)
        await reminders.refill(from: store, now: { later }, calendar: Self.calendar)
        #expect(Set(await center.pending.keys) == ["other.app"])
        #expect(await center.refreshDates.last == .some(nil))
    }

    @Test("An unread background library retains queued notifications and asks again")
    func unreadRefill() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        try Data("unreadable".utf8).write(to: store.url)
        let center = FakeCenter()
        let reminders = Reminders(center: center) { await center.updateRefresh($0) }
        let now = Self.at(2026, 3, 10)
        await reminders.refill(from: store, now: { now }, calendar: Self.calendar)
        #expect(Set(await center.pending.keys) == ["other.app", "obolo.stale"])
        #expect(await center.refreshDates == [now.addingTimeInterval(24 * 60 * 60)])
    }

    @Test("A foreground edit supersedes an in-progress background refill")
    func refillThenEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let center = FakeCenter(slow: true)
        let reminders = Reminders(center: center, delay: .zero) { await center.updateRefresh($0) }
        let now = Self.at(2026, 3, 10)
        let before = Self.ledger([Self.one("Old", anchor: Self.at(2026, 1, 20))], now: now)
        try await store.save(before.document)
        let background = Task { await reminders.refill(from: store, now: { now }, calendar: Self.calendar) }
        for _ in 0..<50 where await center.pending.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await center.pending.count >= 3)

        let after = Self.ledger([Self.one("New", anchor: Self.at(2026, 2, 10))], now: now)
        reminders.reschedule { after }
        await background.value
        await reminders.run?.value
        #expect(Set(await center.pending.keys) == Set(ReminderPlan.reminders(for: after).map(\.identifier)).union(["other.app"]))
    }

    @Test("An interrupted background refill keeps its retry pending")
    func interruptedRefill() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        let center = FakeCenter(slow: true)
        let reminders = Reminders(center: center, delay: .zero) { await center.updateRefresh($0) }
        let now = Self.at(2026, 3, 10)
        let before = Self.ledger([Self.one("Plan", anchor: Self.at(2026, 1, 20))], now: now)
        try await store.save(before.document)

        let background = Task { await reminders.refill(from: store, now: { now }, calendar: Self.calendar) }
        for _ in 0..<50 where await center.pending.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await center.pending.count >= 3)
        background.cancel()
        await background.value
        #expect(await center.refreshDates == [now.addingTimeInterval(24 * 60 * 60)])
    }

    @Test("Every write of the library asks for a new schedule")
    func writes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DocumentStore(url: root.appending(path: DocumentStore.fileName))
        try await store.save(Self.ledger([Self.one("A", anchor: Self.at(2026, 1, 20))], now: Self.at(2026, 3, 10)).document)
        let library = Library(store: store, defaults: UserDefaults(suiteName: UUID().uuidString)!, calendar: Self.calendar) { Self.at(2026, 3, 10) }
        var count = 0
        library.didApply = { count += 1 }
        await library.load()
        #expect(count >= 1)
        let loaded = count
        try await library.setAutoUpdateRates(!library.document.settings.autoUpdateRates)
        #expect(count > loaded)
        try await library.setNotificationsEnabled(false)
        try await library.setDefaultReminderLead(7)
        try await library.setNotificationTime(DateComponents(hour: 18, minute: 30))
        let settings = try await store.load().settings
        #expect(!settings.notificationsEnabled && settings.defaultReminderLeadDays == 7)
        #expect(settings.notificationTime == DateComponents(hour: 18, minute: 30))
    }
}
