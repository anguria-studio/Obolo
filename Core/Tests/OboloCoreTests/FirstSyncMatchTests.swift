import Foundation
import Testing
@testable import OboloCore

@Suite("The same names on both sides of a first sync")
struct FirstSyncMatchTests {
    private static let today = Date(timeIntervalSince1970: 1_796_000_000)
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome")!
        return calendar
    }()

    private static func category(_ name: String, _ order: Int = 0) -> OboloCore.Category {
        OboloCore.Category(id: UUID(), name: name, tint: .blue, sortOrder: order)
    }

    private static func one(
        _ name: String, _ price: Decimal = 10, currency: String = "EUR", cycle: BillingCycle = .monthly, in category: OboloCore.Category, id: UUID = UUID()
    ) -> Subscription {
        Subscription(id: id, name: name, categoryID: category.id, price: price, currency: currency, cycle: cycle, createdAt: today)
    }

    private static func side(_ subscriptions: [Subscription], _ categories: [OboloCore.Category]) -> SyncedDocument {
        SyncedDocument(
            subscriptions: subscriptions.map(SyncedSubscription.init), categories: categories,
            preferences: SyncedPreferences(baseCurrency: "EUR", defaultReminderLeadDays: 2), manualRates: [:]
        )
    }

    private static func merge(_ local: SyncedDocument, _ remote: SyncedDocument, _ chosen: Set<UUID>) throws -> SyncMergeResult {
        try SyncMerge.merge(base: side([], []), local: local, remote: remote, replacing: chosen, today: today, calendar: calendar)
    }

    private static func ids(_ changes: SyncChangeSet) -> Set<SyncRecordID> { Set(changes.changes.map(\.recordID)) }

    // MARK: Pairs

    @Test("By name, whatever its spaces, case and accents")
    func names() {
        let a = Self.category("A"), b = Self.category("B")
        let here = [Self.one(" Café ", in: a), Self.one("netflix", in: a), Self.one("Only here", in: a), Self.one("  ", in: a)]
        let there = [Self.one("CAFE", in: b), Self.one("Netflix", 99, in: b), Self.one("Only there", in: b), Self.one("", in: b)]
        let pairs = FirstSyncMatch.pairs(local: Self.side(here, [a]), remote: Self.side(there, [b]))
        #expect(Set(pairs.map(\.id)) == [
            FirstSyncPair.ID(local: here[0].id, remote: there[0].id), FirstSyncPair.ID(local: here[1].id, remote: there[1].id),
        ])
    }

    @Test("What has one id on both sides is in no pair")
    func sameID() {
        let a = Self.category("A"), shared = UUID()
        let here = [Self.one("Netflix", in: a, id: shared)], there = [Self.one("Netflix", 12, in: a, id: shared)]
        #expect(FirstSyncMatch.pairs(local: Self.side(here, [a]), remote: Self.side(there, [a])).isEmpty)
        // Another of that name makes it one of two: only the same price will do.
        let more = there + [Self.one("Netflix", 8, in: a)]
        #expect(FirstSyncMatch.pairs(local: Self.side(here, [a]), remote: Self.side(more, [a])).isEmpty)
    }

    @Test("A name that is there more than once pairs by price, currency and cycle, one to one")
    func repeated() {
        let a = Self.category("A")
        let here = [Self.one("iCloud", 3, in: a), Self.one("iCloud", 10, in: a)]
        let there = [Self.one("iCloud", 10, in: a), Self.one("iCloud", 3, cycle: .yearly, in: a), Self.one("iCloud", 3, currency: "USD", in: a)]
        let pairs = FirstSyncMatch.pairs(local: Self.side(here, [a]), remote: Self.side(there, [a]))
        #expect(pairs.map(\.id) == [FirstSyncPair.ID(local: here[1].id, remote: there[0].id)])
        // Two alike here and one there: one pair.
        let alike = [Self.one("X", 1, in: a), Self.one("X", 1, in: a)]
        #expect(FirstSyncMatch.pairs(local: Self.side(alike, [a]), remote: Self.side([Self.one("X", 1, in: a)], [a])).count == 1)
        // One here and two there, of another price: none.
        #expect(FirstSyncMatch.pairs(local: Self.side([Self.one("X", 5, in: a)], [a]), remote: Self.side(alike, [a])).isEmpty)
    }

    // MARK: The merge

    @Test("The chosen copies go and the other side's are taken whole; nothing of them is in a change set for it")
    func replaced() throws {
        let a = Self.category("A"), b = Self.category("B")
        var full = Self.one("Netflix", 99, in: b)
        full.notes = "Theirs"
        full.website = "netflix.com"
        full.icon = .image("\(full.id.uuidString).png")
        let copy = Self.one("netflix", 5, in: a), other = Self.one("Only here", in: a), far = Self.one("Only there", in: b)
        let result = try Self.merge(Self.side([copy, other], [a]), Self.side([full, far], [b]), [copy.id])
        #expect(Set(result.document.subscriptions.map(\.id)) == [full.id, other.id, far.id])
        #expect(result.document.subscriptions.first { $0.id == full.id } == SyncedSubscription(full))
        #expect(Self.ids(result.changesForRemoteStore).contains(.subscription(other.id)))
        #expect(!Self.ids(result.changesForRemoteStore).contains(.subscription(copy.id)))
        #expect(!Self.ids(result.changesForRemoteStore).contains(.subscription(full.id)))
        #expect(!result.changesForRemoteStore.changes.contains { if case .delete = $0 { true } else { false } })
        #expect(result.conflicts.isEmpty)
    }

    @Test("What isn't chosen stays as two, and what isn't a pair can't be chosen")
    func kept() throws {
        let a = Self.category("A")
        let here = [Self.one("Netflix", in: a), Self.one("Alone", in: a)], there = [Self.one("Netflix", in: a)]
        let two = try Self.merge(Self.side(here, [a]), Self.side(there, [a]), [])
        #expect(two.document.subscriptions.count == 3)
        // Not a pair: never dropped, whatever is asked.
        let asked = try Self.merge(Self.side(here, [a]), Self.side(there, [a]), [here[1].id, there[0].id, UUID()])
        #expect(asked.document.subscriptions.count == 3)
    }

    @Test("Namesake categories join the other side's, the fallback too, and what is here moves to them")
    func categories() throws {
        let here = [Self.category("streaming ", 0), Self.category(OboloCore.Category.fallbackName, 1), Self.category("Mine", 2)]
        let there = [Self.category("Streaming", 0), Self.category(OboloCore.Category.fallbackName, 1), Self.category("Theirs", 2)]
        let kept = [Self.one("One", in: here[0]), Self.one("Two", in: here[1]), Self.one("Three", in: here[2])]
        let result = try Self.merge(Self.side(kept, here), Self.side([Self.one("Far", in: there[0])], there), [])
        #expect(Set(result.document.categories.map(\.id)) == [there[0].id, there[1].id, there[2].id, here[2].id])
        func place(_ id: UUID) -> UUID? { result.document.subscriptions.first { $0.id == id }?.categoryID }
        #expect(place(kept[0].id) == there[0].id)
        #expect(place(kept[1].id) == there[1].id)
        #expect(place(kept[2].id) == here[2].id)
        let sent = Self.ids(result.changesForRemoteStore)
        #expect(!sent.contains(.category(here[0].id)) && !sent.contains(.category(here[1].id)) && sent.contains(.category(here[2].id)))
        // One with the same id on both sides stays where it is.
        #expect(FirstSyncMatch.categories(local: Self.side([], [there[0]]), remote: Self.side([], there)).isEmpty)
    }

    @Test("A shared category renamed here keeps its new name when a namesake here joins it")
    func renamedShared() throws {
        let shared = Self.category("Music"), mine = Self.category("Music", 1)
        var renamed = shared
        renamed.name = "Tunes"
        let song = Self.one("Spotify", in: mine)
        let base = Self.side([], [shared])
        let local = Self.side([song], [renamed, mine]), remote = Self.side([], [shared])
        let ordinary = try SyncMerge.merge(base: base, local: local, remote: remote, today: Self.today, calendar: Self.calendar)
        let joined = try SyncMerge.merge(base: base, local: local, remote: remote, replacing: [], today: Self.today, calendar: Self.calendar)
        #expect(ordinary.document.categories.first { $0.id == shared.id }?.name == "Tunes")
        #expect(joined.document.categories.filter { $0.id == shared.id }.map(\.name) == ["Tunes"])
        #expect(joined.document.subscriptions.first?.categoryID == shared.id)
        #expect(Self.ids(joined.changesForRemoteStore).contains(.category(shared.id)))
    }

    @Test("A record on both sides differs by what differs, not by the category that joined")
    func joinedConflicts() throws {
        let a = Self.category("Same"), b = Self.category("Same"), same = UUID(), other = UUID()
        let here = [Self.one("One", in: a, id: same), Self.one("Two", 1, in: a, id: other)]
        let there = [Self.one("One", in: b, id: same), Self.one("Two", 2, in: b, id: other)]
        let result = try Self.merge(Self.side(here, [a]), Self.side(there, [b]), [])
        #expect(result.conflicts.map(\.recordID) == [.subscription(other)])
        // What would be sent if this side were kept is at home there.
        guard case .subscription(let local) = result.conflicts.first?.local else { Issue.record("No local version"); return }
        #expect(local.categoryID == b.id)
    }

    @Test("Without a choice, the ordinary merge is what it was")
    func ordinary() throws {
        let a = Self.category("Same"), b = Self.category("Same")
        let local = Self.side([Self.one("Netflix", in: a)], [a]), remote = Self.side([Self.one("Netflix", in: b)], [b])
        let result = try SyncMerge.merge(base: Self.side([], []), local: local, remote: remote, today: Self.today, calendar: Self.calendar)
        #expect(result.document.subscriptions.count == 2 && result.document.categories.count == 2)
    }

    @Test("Merged again after it went in, there is nothing to pair and nothing to take back")
    func again() throws {
        let a = Self.category("A"), b = Self.category("A")
        let copy = Self.one("Netflix", in: a), remote = Self.side([Self.one("Netflix", 12, in: b)], [b])
        let first = try Self.merge(Self.side([copy, Self.one("Mine", in: a)], [a]), remote, [copy.id])
        #expect(FirstSyncMatch.pairs(local: first.document, remote: remote).isEmpty)
        let second = try Self.merge(first.document, remote, [copy.id])
        #expect(second.document == first.document)
        #expect(Self.ids(second.changesForRemoteStore) == Self.ids(first.changesForRemoteStore))
    }
}
