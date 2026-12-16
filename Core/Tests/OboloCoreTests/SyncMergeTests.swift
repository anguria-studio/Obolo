import Foundation
import Testing
@testable import OboloCore

struct SyncMergeTests {
    @Test func changesAreStableAndRecordBased() {
        let firstID = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let secondID = UUID(uuidString: "20000000-0000-4000-A000-000000000002")!
        let old = Self.document(
            subscriptions: [Self.subscription(id: secondID, name: "Old")],
            rates: ["USD": SyncedManualRate(value: 0.9, updatedAt: Fixed.today)]
        )
        var new = Self.document(
            subscriptions: [Self.subscription(id: firstID, name: "New")],
            rates: ["GBP": SyncedManualRate(value: 1.1, updatedAt: Fixed.today)]
        )
        new.preferences.defaultReminderLeadDays = 5

        let changes = SyncChangeSet(from: old, to: new).changes

        #expect(changes.map(\.recordID) == [
            .manualRate("GBP"),
            .manualRate("USD"),
            .preferences,
            .subscription(firstID),
            .subscription(secondID)
        ])
        #expect(changes[0] == .save(.manualRate(
            currency: "GBP",
            rate: SyncedManualRate(value: 1.1, updatedAt: Fixed.today)
        )))
        #expect(changes[1] == .delete(.manualRate("USD")))
        #expect(changes[4] == .delete(.subscription(secondID)))
    }

    @Test func aChangeSetKeepsTheLatestChangeForEachRecord() {
        let id = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let saved = SyncChange.save(.subscription(Self.subscription(id: id, name: "Old")))
        let deleted = SyncChange.delete(.subscription(id))

        let result = SyncChangeSet(changes: [saved, deleted, saved, deleted])

        #expect(result.changes == [deleted])
    }

    @Test func editsToDifferentRecordsBothSurvive() throws {
        let firstID = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let secondID = UUID(uuidString: "20000000-0000-4000-A000-000000000002")!
        let base = Self.document(subscriptions: [
            Self.subscription(id: firstID, name: "First"),
            Self.subscription(id: secondID, name: "Second")
        ])
        var local = base
        local.subscriptions[0].name = "Local first"
        var remote = base
        remote.subscriptions[1].price = 25

        let result = try Self.merge(base: base, local: local, remote: remote)

        #expect(result.conflicts.isEmpty)
        #expect(result.document.subscriptions.first { $0.id == firstID }?.name == "Local first")
        #expect(result.document.subscriptions.first { $0.id == secondID }?.price == 25)
        #expect(result.changesForLocalStore.changes.map(\.recordID) == [.subscription(secondID)])
        #expect(result.changesForRemoteStore.changes.map(\.recordID) == [.subscription(firstID)])
    }

    @Test func plannedBillingDateChangesSurviveTheMerge() throws {
        var subscription = Self.subscription(id: UUID(), name: "Plan").subscription
        let start = try #require(subscription.anchorDate)
        subscription.priceChanges = [
            PriceChange(effectiveFrom: start, price: 10, currency: "EUR"),
            PriceChange(effectiveFrom: Fixed.billingDay(2026, 9, 1), price: 15, currency: "EUR")
        ]
        subscription.price = 18
        subscription.currentPriceSince = Fixed.billingDay(2026, 10, 1)
        let synced = SyncedSubscription(subscription)
        let base = Self.document()
        let remote = Self.document(subscriptions: [synced])

        let result = try Self.merge(base: base, local: base, remote: remote)

        #expect(result.document.subscriptions == [synced])
        #expect(result.changesForRemoteStore.changes.isEmpty)
        #expect(result.changesForLocalStore.changes == [.save(.subscription(synced))])
    }

    @Test func differentEditsToOneRecordCreateAConflict() throws {
        let id = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let base = Self.document(subscriptions: [Self.subscription(id: id, name: "Base")])
        var local = base
        local.subscriptions[0].name = "Local"
        var remote = base
        remote.subscriptions[0].name = "Remote"

        let result = try Self.merge(base: base, local: local, remote: remote)
        let conflict = try #require(result.conflicts.first)

        #expect(result.document.subscriptions[0].name == "Local")
        #expect(conflict.recordID == .subscription(id))
        #expect(conflict.base == .subscription(base.subscriptions[0]))
        #expect(conflict.local == .subscription(local.subscriptions[0]))
        #expect(conflict.remote == .subscription(remote.subscriptions[0]))
        #expect(result.changesForLocalStore.changes.isEmpty)
        #expect(result.changesForRemoteStore.changes.isEmpty)
        #expect(conflict.resolution(.remote) == .save(.subscription(remote.subscriptions[0])))
    }

    @Test func theSameEditOnBothSidesNeedsNoAction() throws {
        let id = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let base = Self.document(subscriptions: [Self.subscription(id: id, name: "Base")])
        var local = base
        local.subscriptions[0].name = "Same edit"
        let remote = local

        let result = try Self.merge(base: base, local: local, remote: remote)

        #expect(result.conflicts.isEmpty)
        #expect(result.document.subscriptions[0].name == "Same edit")
        #expect(result.changesForLocalStore.changes.isEmpty)
        #expect(result.changesForRemoteStore.changes.isEmpty)
    }

    @Test func anAcceptedLocalDeletionDoesNotReturn() throws {
        let id = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let base = Self.document(subscriptions: [Self.subscription(id: id, name: "Delete me")])
        var local = base
        local.subscriptions = []

        let result = try Self.merge(base: base, local: local, remote: base)

        #expect(result.conflicts.isEmpty)
        #expect(result.document.subscriptions.isEmpty)
        #expect(result.changesForLocalStore.changes.isEmpty)
        #expect(result.changesForRemoteStore.changes == [.delete(.subscription(id))])
    }

    @Test func anEditAndADeletionNeedAChoice() throws {
        let id = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let base = Self.document(subscriptions: [Self.subscription(id: id, name: "Base")])
        var local = base
        local.subscriptions[0].name = "Edited locally"
        var remote = base
        remote.subscriptions = []

        let result = try Self.merge(base: base, local: local, remote: remote)
        let conflict = try #require(result.conflicts.first)

        #expect(conflict.base == .subscription(base.subscriptions[0]))
        #expect(conflict.local == .subscription(local.subscriptions[0]))
        #expect(conflict.remote == nil)
        #expect(result.document.subscriptions[0].name == "Edited locally")
        #expect(conflict.resolution(.remote) == .delete(.subscription(id)))
        #expect(conflict.resolution(.local) == .save(.subscription(local.subscriptions[0])))
    }

    @Test func concurrentCreatesNeedAChoice() throws {
        let id = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let base = Self.document()
        var local = base
        local.subscriptions = [Self.subscription(id: id, name: "Local")]
        var remote = base
        remote.subscriptions = [Self.subscription(id: id, name: "Remote")]

        let result = try Self.merge(base: base, local: local, remote: remote)

        let conflict = try #require(result.conflicts.first)
        #expect(conflict.base == nil)
        #expect(conflict.local == .subscription(local.subscriptions[0]))
        #expect(conflict.remote == .subscription(remote.subscriptions[0]))
        #expect(result.document.subscriptions[0].name == "Local")
    }

    @Test func categoryDeletionRepairsReferences() throws {
        let workID = UUID(uuidString: "A0000000-0000-4000-A000-000000000001")!
        let subscriptionID = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let fallback = Self.fallbackCategory
        let work = OboloCore.Category(id: workID, name: "Work", tint: .violet, sortOrder: 1)
        let base = Self.document(
            subscriptions: [Self.subscription(
                id: subscriptionID,
                name: "Work plan",
                categoryID: workID
            )],
            categories: [fallback, work]
        )
        var remote = base
        remote.categories = [fallback]

        let result = try Self.merge(base: base, local: base, remote: remote)

        #expect(result.conflicts.isEmpty)
        #expect(result.document.categories == [fallback])
        #expect(result.document.subscriptions[0].categoryID == OboloCore.Category.fallbackID)
        #expect(result.changesForRemoteStore.changes.map(\.recordID) == [
            .subscription(subscriptionID)
        ])
    }

    @Test func equalCategoryOrdersUseStableIdentifiers() throws {
        let firstID = UUID(uuidString: "A0000000-0000-4000-A000-000000000001")!
        let secondID = UUID(uuidString: "B0000000-0000-4000-A000-000000000002")!
        let first = OboloCore.Category(
            id: firstID,
            name: "Zulu",
            tint: .blue,
            sortOrder: 0
        )
        let second = OboloCore.Category(
            id: secondID,
            name: "Alpha",
            tint: .green,
            sortOrder: 0
        )
        let base = Self.document(categories: [second, first])

        let result = try Self.merge(base: base, local: base, remote: base)

        #expect(result.document.categories.map { $0.id } == [firstID, secondID])
        #expect(result.document.categories.map { $0.sortOrder } == [0, 1])
    }

    @Test func changesToDifferentManualRatesBothSurvive() throws {
        let base = Self.document()
        var local = base
        local.manualRates["USD"] = SyncedManualRate(value: 0.9, updatedAt: Fixed.today, base: "EUR")
        var remote = base
        remote.manualRates["GBP"] = SyncedManualRate(value: 1.1, updatedAt: Fixed.today, base: "EUR")

        let result = try Self.merge(base: base, local: local, remote: remote)

        #expect(result.conflicts.isEmpty)
        #expect(result.document.manualRates.keys.sorted() == ["GBP", "USD"])
    }

    @Test("A rate typed against one base, merged with a change of base elsewhere, counts in the new one on both devices")
    func typedRateMeetsANewBase() throws {
        let day = Fixed.today
        let ancestor = Self.document()
        // This device moved to USD, where 1 EUR is 1.25 USD.
        var movedLocal = StoreDocument.initial()
        movedLocal.settings.baseCurrency = "USD"
        movedLocal.rates = RateTable(base: "USD", rates: ["EUR": Rate(value: Fixed.money("1.25"), updatedAt: day, source: .automatic)])
        let moved = SyncedDocument(document: movedLocal)
        // The other stayed on EUR and typed 1 CHF = 1 EUR.
        var stayedLocal = StoreDocument.initial()
        stayedLocal.settings.baseCurrency = "EUR"
        stayedLocal.rates = RateTable(base: "EUR", rates: [
            "USD": Rate(value: Fixed.money("0.80"), updatedAt: day, source: .automatic),
            "CHF": Rate(value: 1, updatedAt: day, source: .manual),
        ])
        let stayed = SyncedDocument(document: stayedLocal)

        let here = try Self.merge(base: ancestor, local: moved, remote: stayed)
        let there = try Self.merge(base: ancestor, local: stayed, remote: moved)

        #expect(here.conflicts.isEmpty && there.conflicts.isEmpty)
        #expect(here.document.preferences.baseCurrency == "USD")
        #expect(here.document.manualRates["CHF"]?.base == "EUR")
        // 100 CHF is 125 USD, not 100.
        #expect(here.document.applying(to: movedLocal).rates.rate(for: "CHF") == Fixed.money("1.25"))
        // The other device's euro rates were in euros: CHF waits for a euro rate in dollars,
        // which the refresh after the change of base asks for.
        var applied = there.document.applying(to: stayedLocal)
        #expect(applied.rates.rate(for: "CHF") == nil && applied.rates.waitingQuote(for: "CHF") == "EUR")
        #expect(applied.rates.currenciesNeedingRates(in: applied).contains("EUR"))
        applied.rates.applyAutomatic(["EUR": Fixed.money("1.25")], asOf: day)
        #expect(applied.rates.rate(for: "CHF") == Fixed.money("1.25"))
    }

    @Test("A rate that can't be counted yet is kept, and neither a save nor a restart deletes it from iCloud")
    func waitingRateStays() throws {
        let ancestor = Self.document()
        var local = ancestor
        local.preferences.baseCurrency = "USD"
        var remote = ancestor
        remote.manualRates["CHF"] = SyncedManualRate(value: 1, updatedAt: Fixed.today, base: "EUR")
        let result = try Self.merge(base: ancestor, local: local, remote: remote)

        // No rate for EUR here.
        var bare = StoreDocument.initial()
        bare.rates = RateTable(base: "USD")
        var applied = result.document.applying(to: bare)
        #expect(applied.rates.rate(for: "CHF") == nil)
        // What a restart or the next save compares: the projection gives back what came.
        #expect(SyncChangeSet(from: result.document, to: SyncedDocument(document: applied)).changes.isEmpty)
        applied.subscriptions.append(Subscription(name: "New", categoryID: Category.fallbackID, price: 1, currency: "CHF", cycle: .monthly))
        let afterSave = SyncChangeSet(from: result.document, to: SyncedDocument(document: applied)).changes
        #expect(afterSave.count == 1 && afterSave.allSatisfy { $0.recordID != .manualRate("CHF") })
        // A typed euro rate in dollars counts it.
        applied.rates.setRate(Fixed.money("1.10"), for: "EUR", updatedAt: Fixed.today)
        #expect(applied.rates.rate(for: "CHF") == Fixed.money("1.10"))
    }

    @Test("A rate from Obolo 1.0 has no currency, and is read in its own document's base")
    func rateWithoutBase() throws {
        // Both written by Obolo 1.0, before version 2.
        var ancestor = Self.document()
        ancestor.schemaVersion = 1
        var remote = ancestor
        remote.manualRates["CHF"] = SyncedManualRate(value: 1, updatedAt: Fixed.today)
        let result = try Self.merge(base: ancestor, local: ancestor, remote: remote)
        #expect(result.document.manualRates["CHF"]?.base == "EUR")
    }

    @Test("A rate with no currency that changes after the move to version 2 came from an Obolo 1.0 queue: the user decides")
    func offlineEditFromOldObolo() throws {
        // The cloud library moved to USD, and to version 2.
        var ancestor = Self.document()
        ancestor.preferences.baseCurrency = "USD"
        ancestor.schemaVersion = SyncedDocument.currentSchemaVersion
        ancestor.manualRates["CHF"] = SyncedManualRate(value: Fixed.money("1.25"), updatedAt: Fixed.today, base: "USD")
        let local = ancestor
        // An Obolo 1.0 sends the 1 CHF = 1 EUR it had queued, with no currency.
        var remote = ancestor
        let edited = SyncedManualRate(value: 1, updatedAt: Fixed.today.addingTimeInterval(60))
        remote.manualRates["CHF"] = edited

        let result = try Self.merge(base: ancestor, local: local, remote: remote)

        #expect(result.conflicts.map(\.recordID) == [.manualRate("CHF")])
        #expect(result.conflicts.first?.remote == .manualRate(currency: "CHF", rate: edited.atStoredPrecision))
        #expect(result.document.manualRates["CHF"]?.value == Fixed.money("1.25"))
        #expect(edited.quote(locale: Locale(identifier: "en_GB")) == "1, currency unknown")
        // Before the move, such a rate is in its document's base, as it always was.
        var old = Self.document()
        old.schemaVersion = 1
        var oldRemote = old
        oldRemote.manualRates["CHF"] = edited
        let first = try Self.merge(base: old, local: old, remote: oldRemote)
        #expect(first.conflicts.isEmpty && first.document.manualRates["CHF"]?.base == "EUR")
    }

    @Test("A queued Obolo 1.0 rate for what is now the base is reviewed, not deleted from iCloud")
    func offlineEditForTheNewBase() throws {
        // The cloud library moved from EUR to USD, and to version 2.
        var ancestor = Self.document()
        ancestor.preferences.baseCurrency = "USD"
        ancestor.schemaVersion = SyncedDocument.currentSchemaVersion
        let local = ancestor
        // An Obolo 1.0 on EUR sends the 1 USD = 0.80 EUR it had queued.
        var remote = ancestor
        let queued = SyncedManualRate(value: Fixed.money("0.80"), updatedAt: Fixed.today)
        remote.manualRates["USD"] = queued

        let result = try Self.merge(base: ancestor, local: local, remote: remote)

        #expect(result.conflicts.map(\.recordID) == [.manualRate("USD")])
        #expect(result.changesForRemoteStore.changes.isEmpty)
        let conflict = try #require(result.conflicts.first)
        #expect(conflict.needsQuoteCurrency && conflict.local == nil)
        // Kept in euros, it turns round: 1 EUR = 1.25 USD.
        let kept = conflict.resolution(.remote, quotedIn: "EUR", in: ancestor)
        #expect(kept == [
            .delete(.manualRate("USD")),
            .save(.manualRate(currency: "EUR", rate: SyncedManualRate(value: Fixed.money("1.25"), updatedAt: queued.updatedAt, base: "USD"))),
        ])
        // Nothing is kept without a currency, nor in its own.
        #expect(conflict.resolution(.remote, quotedIn: nil, in: ancestor).isEmpty)
        #expect(conflict.resolution(.remote, quotedIn: "USD", in: ancestor).isEmpty)
        // This device's side deletes it.
        #expect(conflict.resolution(.local, quotedIn: nil, in: ancestor) == [.delete(.manualRate("USD"))])
    }

    @Test("A queued rate kept turned round keeps the typed rate it lands on, turned round too")
    func turnedRoundRateKeepsTheOther() throws {
        var ancestor = Self.document()
        ancestor.preferences.baseCurrency = "USD"
        ancestor.schemaVersion = SyncedDocument.currentSchemaVersion
        // 1 EUR = 0.85 GBP, typed before the move to USD.
        ancestor.manualRates["EUR"] = SyncedManualRate(value: Fixed.money("0.85"), updatedAt: Fixed.today, base: "GBP")
        var remote = ancestor
        let queued = SyncedManualRate(value: Fixed.money("0.80"), updatedAt: Fixed.today.addingTimeInterval(60))
        remote.manualRates["USD"] = queued
        let conflict = try #require(try Self.merge(base: ancestor, local: ancestor, remote: remote).conflicts.first)

        let kept = conflict.resolution(.remote, quotedIn: "EUR", in: ancestor)

        #expect(kept == [
            .delete(.manualRate("USD")),
            .save(.manualRate(currency: "EUR", rate: SyncedManualRate(value: Fixed.money("1.25"), updatedAt: queued.updatedAt, base: "USD"))),
            .save(.manualRate(currency: "GBP", rate: SyncedManualRate(value: 1 / Fixed.money("0.85"), updatedAt: Fixed.today, base: "EUR"))),
        ])
        #expect(conflict.keepingRemoteRate(quotedIn: "EUR", in: ancestor)?.effects == [
            .turnsRound(currency: "EUR", rate: SyncedManualRate(value: Fixed.money("0.85"), updatedAt: Fixed.today, base: "GBP"),
                        as: "GBP", turned: SyncedManualRate(value: 1 / Fixed.money("0.85"), updatedAt: Fixed.today, base: "EUR")),
        ])
        // Together they still count pounds: £100 is $147.06.
        let picked = ancestor.applying(SyncChangeSet(changes: kept))
        var store = StoreDocument.initial()
        store.settings.baseCurrency = "USD"
        store.rates = RateTable(base: "USD")
        let rates = picked.applying(to: store).rates
        #expect(rates.rate(for: "GBP").map { Normalizer.rounded(100 * $0, scale: 2) } == Fixed.money("147.06"))
    }

    @Test("When the rates here fix a currency by themselves, keeping a queued rate replaces only the one it names")
    func overdeterminedRateReplacesOne() throws {
        var ancestor = Self.document()
        ancestor.preferences.baseCurrency = "USD"
        ancestor.schemaVersion = SyncedDocument.currentSchemaVersion
        let euro = SyncedManualRate(value: Fixed.money("0.85"), updatedAt: Fixed.today, base: "GBP")
        ancestor.manualRates["EUR"] = euro
        ancestor.manualRates["GBP"] = SyncedManualRate(value: Fixed.money("1.50"), updatedAt: Fixed.today, base: "USD")
        var remote = ancestor
        let queued = SyncedManualRate(value: Fixed.money("0.80"), updatedAt: Fixed.today.addingTimeInterval(60))
        remote.manualRates["USD"] = queued
        let conflict = try #require(try Self.merge(base: ancestor, local: ancestor, remote: remote).conflicts.first)

        let kept = try #require(conflict.keepingRemoteRate(quotedIn: "EUR", in: ancestor))

        #expect(kept.effects == [.replaces(currency: "EUR", rate: euro)])
        #expect(kept.effects.first?.text(locale: Locale(identifier: "en_GB")) == "It replaces 1 EUR = 0.85 GBP.")
        #expect(kept.changes == [
            .delete(.manualRate("USD")),
            .save(.manualRate(currency: "EUR", rate: SyncedManualRate(value: Fixed.money("1.25"), updatedAt: queued.updatedAt, base: "USD"))),
        ])
        // The pound rate typed here stays: £100 is still $150.
        var store = StoreDocument.initial()
        store.settings.baseCurrency = "USD"
        store.rates = RateTable(base: "USD")
        let rates = ancestor.applying(SyncChangeSet(changes: kept.changes)).applying(to: store).rates
        #expect(rates.rate(for: "GBP") == Fixed.money("1.50"))
        // Had iCloud's rate said what the two here say, nothing changes.
        var same = remote
        same.manualRates["USD"] = SyncedManualRate(value: 1 / (Fixed.money("0.85") * Fixed.money("1.50")), updatedAt: queued.updatedAt)
        let agreeing = try #require(try Self.merge(base: ancestor, local: ancestor, remote: same).conflicts.first)
        #expect(agreeing.keepingRemoteRate(quotedIn: "EUR", in: ancestor)?.effects == [.alreadyKnown])
        #expect(agreeing.resolution(.remote, quotedIn: "EUR", in: ancestor) == [.delete(.manualRate("USD"))])
    }

    @Test("A queued rate that closes a loop adds nothing when the loop agrees, and replaces the rate it closes on when not")
    func loopingRate() throws {
        var ancestor = Self.document()
        ancestor.preferences.baseCurrency = "USD"
        ancestor.schemaVersion = SyncedDocument.currentSchemaVersion
        // 1 EUR = 0.80 GBP; the pound has a downloaded rate here, which iCloud doesn't carry.
        let euro = SyncedManualRate(value: Fixed.money("0.80"), updatedAt: Fixed.today, base: "GBP")
        ancestor.manualRates["EUR"] = euro
        var remote = ancestor
        remote.manualRates["GBP"] = SyncedManualRate(value: Fixed.money("1.25"), updatedAt: Fixed.today.addingTimeInterval(60))
        let conflict = try #require(try Self.merge(base: ancestor, local: ancestor, remote: remote).conflicts.first)

        // 1 GBP = 1.25 EUR is what is here already.
        let same = try #require(conflict.keepingRemoteRate(quotedIn: "EUR", in: ancestor))
        #expect(same.effects == [.alreadyKnown] && same.changes == [.delete(.manualRate("GBP"))])
        var store = StoreDocument.initial()
        store.settings.baseCurrency = "USD"
        store.rates = RateTable(base: "USD")
        store.rates.applyAutomatic(["GBP": Fixed.money("1.30")], asOf: Fixed.today)
        let rates = ancestor.applying(SyncChangeSet(changes: same.changes)).applying(to: store).rates
        #expect(rates.rate(for: "EUR") != nil && rates.rate(for: "GBP") != nil)

        // 1 GBP = 1.40 EUR is not: it replaces the euro's rate, which closed the loop.
        var other = remote
        other.manualRates["GBP"] = SyncedManualRate(value: Fixed.money("1.40"), updatedAt: Fixed.today.addingTimeInterval(60))
        let differing = try #require(try Self.merge(base: ancestor, local: ancestor, remote: other).conflicts.first)
        let kept = try #require(differing.keepingRemoteRate(quotedIn: "EUR", in: ancestor))
        #expect(kept.effects == [.replaces(currency: "EUR", rate: euro)])
        let after = ancestor.applying(SyncChangeSet(changes: kept.changes))
        #expect(after.manualRates["EUR"] == nil && after.manualRates["GBP"]?.base == "EUR")
    }

    @Test("A queued rate the rates here already imply keeps this device's own rate for it, and writes it back")
    func agreeingRateKeepsOwnRate() throws {
        var document = Self.document()
        document.preferences.baseCurrency = "USD"
        document.schemaVersion = 2
        document.manualRates["EUR"] = SyncedManualRate(value: Fixed.money("0.80"), updatedAt: Fixed.today, base: "GBP")
        let pound = SyncedManualRate(value: Fixed.money("1.50"), updatedAt: Fixed.today, base: "USD")
        document.manualRates["GBP"] = pound
        let conflict = SyncConflict(
            recordID: .manualRate("GBP"), base: nil,
            local: .manualRate(currency: "GBP", rate: pound),
            remote: .manualRate(currency: "GBP", rate: SyncedManualRate(value: Fixed.money("1.25"), updatedAt: Fixed.today.addingTimeInterval(60)))
        )

        let kept = try #require(conflict.keepingRemoteRate(quotedIn: "EUR", in: document))

        #expect(kept.effects == [.alreadyKnown])
        #expect(kept.changes == [.save(.manualRate(currency: "GBP", rate: pound))])
        var store = StoreDocument.initial()
        store.settings.baseCurrency = "USD"
        store.rates = RateTable(base: "USD")
        let rates = document.applying(SyncChangeSet(changes: kept.changes)).applying(to: store).rates
        #expect(rates.rate(for: "GBP") == Fixed.money("1.50") && rates.rate(for: "EUR") == Fixed.money("1.20"))
    }

    @Test("What keeping a queued rate does changes when a rate arrives in between, which the service checks")
    func previewGoesStale() throws {
        var document = Self.document()
        document.preferences.baseCurrency = "USD"
        document.schemaVersion = 2
        document.manualRates["EUR"] = SyncedManualRate(value: Fixed.money("0.85"), updatedAt: Fixed.today, base: "GBP")
        let conflict = SyncConflict(
            recordID: .manualRate("USD"), base: nil, local: nil,
            remote: .manualRate(currency: "USD", rate: SyncedManualRate(value: Fixed.money("0.80"), updatedAt: Fixed.today))
        )
        let shown = try #require(conflict.keepingRemoteRate(quotedIn: "EUR", in: document))
        // Then 1 GBP = 1.50 USD syncs in: the euro rate would now be replaced, not turned round.
        document.manualRates["GBP"] = SyncedManualRate(value: Fixed.money("1.50"), updatedAt: Fixed.today, base: "USD")
        let now = try #require(conflict.keepingRemoteRate(quotedIn: shown.quotedIn, in: document))
        #expect(shown.effects != now.effects)
    }

    @Test("A queued rate that matches this device's goes back to iCloud with its currency")
    func matchingRateIsWrittenBack() throws {
        var document = Self.document()
        document.preferences.baseCurrency = "USD"
        document.schemaVersion = 2
        let franc = SyncedManualRate(value: 1, updatedAt: Fixed.today, base: "USD")
        document.manualRates["CHF"] = franc
        let conflict = SyncConflict(
            recordID: .manualRate("CHF"), base: nil,
            local: .manualRate(currency: "CHF", rate: franc),
            remote: .manualRate(currency: "CHF", rate: SyncedManualRate(value: 1, updatedAt: Fixed.today))
        )
        let kept = try #require(conflict.keepingRemoteRate(quotedIn: "USD", in: document))
        #expect(kept.effects.isEmpty && kept.changes == [.save(.manualRate(currency: "CHF", rate: franc))])
        #expect(kept.quotedIn == "USD")
    }

    @Test("Using iCloud's rate of unknown currency keeps it in the currency the user picks")
    func unknownRateTakesTheCurrencyPicked() throws {
        var ancestor = Self.document()
        ancestor.preferences.baseCurrency = "USD"
        ancestor.schemaVersion = SyncedDocument.currentSchemaVersion
        var remote = ancestor
        remote.manualRates["CHF"] = SyncedManualRate(value: 1, updatedAt: Fixed.today)
        let conflict = try #require(try Self.merge(base: ancestor, local: ancestor, remote: remote).conflicts.first)
        let kept = conflict.resolution(.remote, quotedIn: "eur", in: ancestor)
        #expect(kept == [.save(.manualRate(currency: "CHF", rate: SyncedManualRate(value: 1, updatedAt: Fixed.today, base: "EUR")))])
        // Merged again, as the app does with the side picked, it is no conflict.
        let picked = ancestor.applying(SyncChangeSet(changes: kept))
        let again = try Self.merge(base: ancestor, local: ancestor, remote: picked)
        #expect(again.conflicts.isEmpty && again.document.manualRates["CHF"]?.base == "EUR")
    }

    @Test("Rates that differ only far after the point stay apart in a conflict")
    func smallRatesReadApart() {
        let locale = Locale(identifier: "en_GB")
        let one = SyncedManualRate(value: Fixed.money("0.00000012"), updatedAt: Fixed.today, base: "USD")
        let two = SyncedManualRate(value: Fixed.money("0.00000024"), updatedAt: Fixed.today, base: "USD")
        #expect(one.quote(locale: locale) == "0.00000012 USD" && two.quote(locale: locale) == "0.00000024 USD")
        #expect(SyncedManualRate(value: Fixed.money("1.25"), updatedAt: Fixed.today, base: "EUR").quote(locale: locale) == "1.25 EUR")
    }

    @Test("Merged data is this build's version, so older clients stop at it instead of misreading newer records")
    func schemaGoesUp() throws {
        var old = Self.document()
        old.schemaVersion = 1
        let result = try Self.merge(base: old, local: old, remote: old)
        #expect(SyncedDocument.currentSchemaVersion == 3 && result.document.schemaVersion == 3)
        #expect(result.conflicts.isEmpty)
        #expect(result.changesForRemoteStore.changes.contains { $0.recordID == .preferences })
    }

    @Test("A four-week subscription projects at schema 3 and round-trips through sync")
    func fourWeekSubscriptionUsesSchema3() throws {
        var doc = StoreDocument.initial()
        doc.subscriptions.append(Subscription(
            name: "Gym",
            categoryID: doc.fallbackCategoryID,
            price: Fixed.money("14.99"),
            currency: "EUR",
            cycle: .everyFourWeeks,
            createdAt: Fixed.today
        ))
        let projected = SyncedDocument(document: doc)
        #expect(projected.schemaVersion == 3)
        let encoded = try JSONEncoder().encode(projected)
        let decoded = try JSONDecoder().decode(SyncedDocument.self, from: encoded)
        #expect(decoded == projected)
        #expect(decoded.subscriptions.first?.cycle == .everyFourWeeks)
    }

    @Test func mergeNormalizesPortableData() throws {
        let id = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let base = Self.document()
        var malformed = Self.subscription(
            id: id,
            name: "Normalize",
            categoryID: UUID(uuidString: "FFFFFFFF-FFFF-4FFF-AFFF-FFFFFFFFFFFF")!
        )
        malformed.currency = " usd "
        malformed.website = "https://WWW.Example.com/path"
        malformed.currentPriceSince = Fixed.billingDay(2027, 1, 1)
        malformed.priceChanges = [
            PriceChange(effectiveFrom: Fixed.billingDay(2027, 2, 1), price: 30, currency: "usd"),
            PriceChange(effectiveFrom: Fixed.billingDay(2026, 1, 1), price: 20, currency: "usd")
        ]
        var local = base
        local.subscriptions = [malformed]
        local.manualRates = [
            "EUR": SyncedManualRate(value: 2, updatedAt: Fixed.today),
            "GBP": SyncedManualRate(value: -1, updatedAt: Fixed.today),
            "usd": SyncedManualRate(value: 0.9, updatedAt: Fixed.today)
        ]

        let result = try Self.merge(base: base, local: local, remote: base)
        let subscription = try #require(result.document.subscriptions.first)

        #expect(subscription.currency == "USD")
        #expect(subscription.website == "example.com")
        // A current price dated ahead survives the merge: it is the announced rise. The
        // *entry* dated ahead does not — see `PriceHistoryTests`.
        #expect(subscription.currentPriceSince == Fixed.billingDay(2027, 1, 1))
        #expect(subscription.priceChanges.map(\.effectiveFrom) == [Fixed.billingDay(2026, 1, 1)])
        #expect(subscription.categoryID == OboloCore.Category.fallbackID)
        #expect(result.document.manualRates.keys.sorted() == ["USD"])
    }

    /// The last session sent the record with the exact date it had in memory. After a
    /// relaunch this Mac reads the record from the store file, which keeps whole seconds.
    @Test("A date the store file rounded does not turn the other Mac's edit into a conflict")
    func storedDatePrecisionIsNotAnEdit() throws {
        let id = UUID(uuidString: "10000000-0000-4000-A000-000000000001")!
        let subscription = Subscription(
            id: id,
            name: "Base",
            categoryID: OboloCore.Category.fallbackID,
            price: 10,
            currency: "EUR",
            cycle: .monthly,
            anchorDate: Fixed.billingDay(2026, 1, 1),
            createdAt: Fixed.today.addingTimeInterval(0.437)
        )
        let sent = Self.document(subscriptions: [SyncedSubscription(subscription)])
        let reloaded = try DocumentStore.decode(DocumentStore.encode(
            StoreDocument(subscriptions: [subscription])
        )).subscriptions[0]
        #expect(reloaded.createdAt != subscription.createdAt)
        let local = Self.document(subscriptions: [SyncedSubscription(reloaded)])
        var remote = sent
        remote.subscriptions[0].name = "Renamed elsewhere"

        let result = try Self.merge(base: sent, local: local, remote: remote)

        #expect(result.conflicts.isEmpty)
        #expect(result.document.subscriptions[0].name == "Renamed elsewhere")
        #expect(result.document.subscriptions[0].createdAt == reloaded.createdAt)
        #expect(result.changesForLocalStore.changes.map(\.recordID) == [.subscription(id)])
    }

    @Test("Two Macs that enter the same rate in the same second agree, and different rates still conflict")
    func sameSecondRateEdits() throws {
        let base = Self.document(rates: ["USD": SyncedManualRate(value: 0.9, updatedAt: Fixed.today, base: "EUR")])
        let second = Fixed.today.addingTimeInterval(3_600)
        var local = base
        local.manualRates["USD"] = SyncedManualRate(value: 0.92, updatedAt: second.addingTimeInterval(0.1), base: "EUR")
        var remote = base
        remote.manualRates["USD"] = SyncedManualRate(value: 0.92, updatedAt: second.addingTimeInterval(0.8), base: "EUR")

        let same = try Self.merge(base: base, local: local, remote: remote)

        #expect(same.conflicts.isEmpty)
        #expect(same.document.manualRates["USD"] == SyncedManualRate(value: 0.92, updatedAt: second, base: "EUR"))

        remote.manualRates["USD"] = SyncedManualRate(value: 0.95, updatedAt: second.addingTimeInterval(0.8), base: "EUR")
        let different = try Self.merge(base: base, local: local, remote: remote)

        #expect(different.conflicts.map(\.recordID) == [.manualRate("USD")])
        #expect(different.document.manualRates["USD"]?.value == 0.92)
    }

    @Test("An older preferences record with another due-soon window is no change, upload or conflict")
    func olderWindowIsNotAnEdit() throws {
        let local = Self.document()
        var older = local
        older.preferences.dueSoonWindowDays = 21

        #expect(SyncChangeSet(from: local, to: older).changes.isEmpty)
        #expect(SyncChangeSet(from: older, to: local).changes.isEmpty)

        // The other Mac's record arrives against this Mac's base, and against a base
        // that a session with that Mac stored.
        for base in [local, older] {
            let result = try Self.merge(base: base, local: local, remote: older)

            #expect(result.conflicts.isEmpty)
            #expect(result.changesForLocalStore.changes.isEmpty)
            #expect(result.changesForRemoteStore.changes.isEmpty)
            #expect(result.document.preferences.dueSoonWindowDays == Settings.paymentHighlightWindowDays)
        }
    }

    @Test("A real preferences edit still syncs either way, and edits on both sides still conflict")
    func realPreferencesEditsStillSync() throws {
        var olderBase = Self.document()
        olderBase.preferences.dueSoonWindowDays = 21

        // This Mac changes the reminder lead: the change goes up, with the window this
        // build writes.
        var local = Self.document()
        local.preferences.defaultReminderLeadDays = 5
        let sent = try Self.merge(base: olderBase, local: local, remote: olderBase)
        #expect(sent.conflicts.isEmpty)
        #expect(sent.changesForLocalStore.changes.isEmpty)
        let upload = try #require(sent.changesForRemoteStore.changes.first)
        #expect(sent.changesForRemoteStore.changes.count == 1)
        guard case .save(.preferences(let record)) = upload else {
            Issue.record("Expected a preferences save, got \(upload)")
            return
        }
        #expect(record.preferences.defaultReminderLeadDays == 5)
        #expect(record.preferences.dueSoonWindowDays == Settings.paymentHighlightWindowDays)

        // An older Mac changes the base currency: the change comes down.
        var remote = olderBase
        remote.preferences.baseCurrency = "GBP"
        let received = try Self.merge(base: Self.document(), local: Self.document(), remote: remote)
        #expect(received.conflicts.isEmpty)
        #expect(received.changesForLocalStore.changes.map(\.recordID) == [.preferences])
        #expect(received.changesForRemoteStore.changes.isEmpty)
        #expect(received.document.preferences.baseCurrency == "GBP")

        // Both sides change the base currency to different values.
        var both = Self.document()
        both.preferences.baseCurrency = "USD"
        let conflicted = try Self.merge(base: olderBase, local: both, remote: remote)
        #expect(conflicted.conflicts.map(\.recordID) == [.preferences])
        #expect(conflicted.document.preferences.baseCurrency == "USD")
    }

    @Test func firstSyncChecksTheReviewedRemoteEvenWhenBothLibrariesOriginallyMatch() throws {
        let base = Self.document()
        let local = Self.document(subscriptions: [Self.subscription(id: UUID(), name: "Shared plan")])
        let merge = try Self.merge(base: base, local: local, remote: local)
        let batch = FirstSyncBatch(id: UUID(), logoIDs: [])
        let review = try #require(batch.requiredReview(for: merge, local: local, remote: local, previous: nil))
        let approval = FirstSyncBatch(id: batch.id, logoIDs: [], approvedReviewID: review.id)
        #expect(approval.requiredReview(for: merge, local: local, remote: local, previous: review) == nil)

        var remote = local
        remote.subscriptions.removeAll()
        let changed = try Self.merge(base: base, local: local, remote: remote)
        let updated = try #require(approval.requiredReview(for: changed, local: local, remote: remote, previous: review))
        #expect(updated.id != review.id)
        #expect(approval.requiredReview(for: changed, local: local, remote: remote, previous: nil) != nil)
        #expect(updated.result.changesForRemoteStore.changes.map(\.recordID) == [.subscription(local.subscriptions[0].id)])
    }

    @Test func aNewerSchemaStopsTheMerge() {
        let base = Self.document()
        var remote = base
        remote.schemaVersion = SyncedDocument.currentSchemaVersion + 1

        #expect(throws: SyncMergeError.unsupportedSchemaVersion(
            found: SyncedDocument.currentSchemaVersion + 1,
            supported: SyncedDocument.currentSchemaVersion
        )) {
            try Self.merge(base: base, local: base, remote: remote)
        }
    }

    private static let fallbackCategory = OboloCore.Category(
        id: OboloCore.Category.fallbackID,
        name: OboloCore.Category.fallbackName,
        tint: .gray,
        sortOrder: 0
    )

    private static func subscription(
        id: UUID,
        name: String,
        categoryID: OboloCore.Category.ID = OboloCore.Category.fallbackID
    ) -> SyncedSubscription {
        SyncedSubscription(Subscription(
            id: id,
            name: name,
            categoryID: categoryID,
            price: 10,
            currency: "EUR",
            cycle: .monthly,
            anchorDate: Fixed.billingDay(2026, 1, 1),
            createdAt: Fixed.day(2026, 1, 1)
        ))
    }

    private static func document(
        subscriptions: [SyncedSubscription] = [],
        categories: [OboloCore.Category] = [fallbackCategory],
        rates: [String: SyncedManualRate] = [:]
    ) -> SyncedDocument {
        SyncedDocument(
            subscriptions: subscriptions,
            categories: categories,
            preferences: SyncedPreferences(
                baseCurrency: "EUR",
                dueSoonWindowDays: 7,
                defaultReminderLeadDays: 2
            ),
            manualRates: rates
        )
    }

    private static func merge(
        base: SyncedDocument,
        local: SyncedDocument,
        remote: SyncedDocument
    ) throws -> SyncMergeResult {
        try SyncMerge.merge(
            base: base,
            local: local,
            remote: remote,
            today: Fixed.today,
            calendar: Fixed.calendar
        )
    }
}
