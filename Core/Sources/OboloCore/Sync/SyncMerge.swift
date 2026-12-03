import Foundation

/// Two incompatible changes to one record.
///
/// A missing value means that side deleted the record.
public struct SyncConflict: Codable, Hashable, Sendable, Identifiable {
    public var recordID: SyncRecordID
    public var base: SyncRecord?
    public var local: SyncRecord?
    public var remote: SyncRecord?

    public var id: SyncRecordID { recordID }

    public init(
        recordID: SyncRecordID,
        base: SyncRecord?,
        local: SyncRecord?,
        remote: SyncRecord?
    ) {
        self.recordID = recordID
        self.base = base
        self.local = local
        self.remote = remote
    }

    /// The change that applies the selected side.
    public func resolution(_ choice: SyncConflictChoice) -> SyncChange {
        let selected = choice == .local ? local : remote
        if let selected { return .save(selected) }
        return .delete(recordID)
    }

    /// Whether iCloud's side is a typed rate that came with no currency, from an Obolo 1.0
    /// after the move to version 2: keeping it needs the currency it was typed in.
    public var needsQuoteCurrency: Bool {
        guard case .manualRate(_, let rate)? = remote else { return false }
        return rate.base == nil
    }

    /// The currencies iCloud's rate could have been typed in, from `currencies` in the
    /// order given: all but its own.
    public func quoteChoices(from currencies: [String]) -> [String] {
        guard case .manualRate(let currency, _)? = remote else { return [] }
        let own = Subscription.normalizedCurrency(currency)
        var seen: Set<String> = [own]
        return currencies.map(Subscription.normalizedCurrency).filter { $0.count == 3 && seen.insert($0).inserted }
    }

    /// The changes that keep the selected side, with the currency the user says iCloud's
    /// rate was typed in when it came without one (`needsQuoteCurrency`). Empty when that
    /// currency is missing or can't be the rate's.
    ///
    /// A rate for what is now `document`'s base turns round: 1 USD = 0.80 EUR, with USD as
    /// the base, is kept as 1 EUR = 1.25 USD. A typed euro rate there already turns round
    /// too, as a change of base does, so it isn't lost: 1 EUR = 0.85 GBP becomes 1 GBP =
    /// 1/0.85 EUR.
    public func resolution(_ choice: SyncConflictChoice, quotedIn: String?, in document: SyncedDocument) -> [SyncChange] {
        guard choice == .remote, needsQuoteCurrency, case .manualRate(let currency, var rate)? = remote else {
            return [resolution(choice)]
        }
        guard let quotedIn else { return [] }
        let base = Subscription.normalizedCurrency(document.preferences.baseCurrency)
        let code = Subscription.normalizedCurrency(currency)
        let quote = Subscription.normalizedCurrency(quotedIn)
        guard quote.count == 3, quote != code, rate.value > 0 else { return [] }
        guard code == base else {
            rate.base = quote
            return [.save(.manualRate(currency: code, rate: rate))]
        }
        let before = Dictionary(document.manualRates.map { currency, rate in
            (Subscription.normalizedCurrency(currency), Rate(value: rate.value, updatedAt: rate.updatedAt, source: .manual, quotedIn: rate.base ?? base))
        }, uniquingKeysWith: { _, last in last })
        var typed = before
        RateTable.insertTyped(Rate(value: 1 / rate.value, updatedAt: rate.updatedAt, source: .manual, quotedIn: base), for: quote, base: base, into: &typed)
        var changes: [SyncChange] = [.delete(recordID)]
        for (currency, rate) in typed.sorted(by: { $0.key < $1.key }) where before[currency] != rate {
            changes.append(.save(.manualRate(currency: currency, rate: SyncedManualRate(value: rate.value, updatedAt: rate.updatedAt, base: rate.quotedIn))))
        }
        return changes
    }
}

public enum SyncConflictChoice: String, Codable, Hashable, Sendable {
    case local
    case remote
}

/// The result of one three-way merge.
public struct SyncMergeResult: Codable, Hashable, Sendable {
    /// The local working copy after all safe remote changes.
    public var document: SyncedDocument
    /// Same-record changes that need a user decision.
    public var conflicts: [SyncConflict]
    /// Changes that the app must write to its local document.
    public var changesForLocalStore: SyncChangeSet
    /// Safe local changes that the app can send to CloudKit.
    public var changesForRemoteStore: SyncChangeSet

    public init(
        document: SyncedDocument,
        conflicts: [SyncConflict],
        changesForLocalStore: SyncChangeSet,
        changesForRemoteStore: SyncChangeSet
    ) {
        self.document = document
        self.conflicts = conflicts.sorted { $0.recordID < $1.recordID }
        self.changesForLocalStore = changesForLocalStore
        self.changesForRemoteStore = changesForRemoteStore
    }
}

public enum SyncMergeError: Error, Equatable, Sendable {
    case unsupportedSchemaVersion(found: Int, supported: Int)
}

/// A deterministic three-way merge for sync records.
public enum SyncMerge {
    public static func merge(
        base: SyncedDocument,
        local: SyncedDocument,
        remote: SyncedDocument,
        today: Date,
        calendar: Calendar
    ) throws -> SyncMergeResult {
        try merge(base: base, local: local, remote: remote, today: today, calendar: calendar) { local, _ in local }
    }

    /// `joining` gives the local side to merge, from both sides as they are compared.
    static func merge(
        base: SyncedDocument,
        local: SyncedDocument,
        remote: SyncedDocument,
        today: Date,
        calendar: Calendar,
        joining: (_ local: SyncedDocument, _ remote: SyncedDocument) -> SyncedDocument
    ) throws -> SyncMergeResult {
        try validateSchema(base.schemaVersion)
        try validateSchema(local.schemaVersion)
        try validateSchema(remote.schemaVersion)

        let normalizedBase = normalize(base, today: today, calendar: calendar)
        let normalizedRemote = normalize(remote, today: today, calendar: calendar)
        let normalizedLocal = joining(normalize(local, today: today, calendar: calendar), normalizedRemote)
        let baseRecords = normalizedBase.recordMap
        let localRecords = normalizedLocal.recordMap
        let remoteRecords = normalizedRemote.recordMap
        // Looked for in the records as they came: one for what is now the base would be
        // gone from the normalized ones, and deleted from iCloud without a word.
        let unknownCurrency = ratesOfUnknownCurrency(base: base, remote: remote)
        let ids = Set(baseRecords.keys)
            .union(localRecords.keys)
            .union(remoteRecords.keys)
            .union(unknownCurrency.keys)
            .sorted()

        var mergedRecords: [SyncRecordID: SyncRecord] = [:]
        var conflicts: [SyncConflict] = []

        for id in ids {
            let baseValue = baseRecords[id]
            let localValue = localRecords[id]
            let remoteValue = remoteRecords[id]

            if let unknown = unknownCurrency[id] {
                // Kept as it is here until the user says which to keep.
                mergedRecords[id] = localValue
                conflicts.append(SyncConflict(recordID: id, base: baseValue, local: localValue, remote: unknown))
            } else if localValue == remoteValue {
                mergedRecords[id] = localValue
            } else if localValue == baseValue {
                mergedRecords[id] = remoteValue
            } else if remoteValue == baseValue {
                mergedRecords[id] = localValue
            } else {
                // Keep the local working value until the user resolves the conflict.
                mergedRecords[id] = localValue
                conflicts.append(SyncConflict(
                    recordID: id,
                    base: baseValue,
                    local: localValue,
                    remote: remoteValue
                ))
            }
        }

        let merged = normalize(
            document(from: mergedRecords),
            today: today,
            calendar: calendar
        )
        let outputRecords = merged.recordMap
        let conflictIDs = Set(conflicts.map(\.recordID))

        return SyncMergeResult(
            document: merged,
            conflicts: conflicts,
            changesForLocalStore: SyncChangeSet(changes: SyncChangeSet.changes(
                from: local.recordMap,
                to: outputRecords,
                excluding: conflictIDs
            )),
            changesForRemoteStore: SyncChangeSet(changes: SyncChangeSet.changes(
                from: remote.recordMap,
                to: outputRecords,
                excluding: conflictIDs
            ))
        )
    }

    /// Rates with no currency that changed in data already at version 2, as they came.
    ///
    /// This build says which currency a rate is in, and moves the data to version 2, which
    /// Obolo 1.0 refuses. A rate without one that changes after that is an edit an Obolo
    /// 1.0 sent before it saw the move, an offline change from its queue, typed against a
    /// base that can't be known now: reading it in today's base could be a wrong total
    /// without a word, so the user decides. Before the move, a rate without a currency is
    /// in its document's base, and merges as before.
    private static func ratesOfUnknownCurrency(base: SyncedDocument, remote: SyncedDocument) -> [SyncRecordID: SyncRecord] {
        guard max(base.schemaVersion, remote.schemaVersion) >= 2 else { return [:] }
        var result: [SyncRecordID: SyncRecord] = [:]
        for (currency, rate) in remote.manualRates where rate.base == nil && rate.value > 0 {
            let code = Subscription.normalizedCurrency(currency)
            let before = base.manualRates[code] ?? base.manualRates[currency]
            if let before, before.value == rate.value,
               DocumentStore.storedDate(before.updatedAt) == DocumentStore.storedDate(rate.updatedAt) { continue }
            result[.manualRate(code)] = .manualRate(currency: code, rate: rate.atStoredPrecision)
        }
        return result
    }

    private static func validateSchema(_ version: Int) throws {
        guard version <= SyncedDocument.currentSchemaVersion else {
            throw SyncMergeError.unsupportedSchemaVersion(
                found: version,
                supported: SyncedDocument.currentSchemaVersion
            )
        }
    }

    private static func document(
        from records: [SyncRecordID: SyncRecord]
    ) -> SyncedDocument {
        var subscriptions: [SyncedSubscription] = []
        var categories: [Category] = []
        var manualRates: [String: SyncedManualRate] = [:]
        var preferencesRecord: SyncedPreferencesRecord?

        for id in records.keys.sorted() {
            guard let record = records[id] else { continue }
            switch record {
            case .subscription(let value): subscriptions.append(value)
            case .category(let value): categories.append(value)
            case .preferences(let value): preferencesRecord = value
            case .manualRate(let currency, let rate):
                manualRates[Subscription.normalizedCurrency(currency)] = rate
            }
        }

        let fallbackPreferences = SyncedPreferences(
            baseCurrency: "EUR",
            dueSoonWindowDays: 7,
            defaultReminderLeadDays: 2
        )
        return SyncedDocument(
            schemaVersion: preferencesRecord?.schemaVersion
                ?? SyncedDocument.currentSchemaVersion,
            subscriptions: subscriptions,
            categories: categories,
            preferences: preferencesRecord?.preferences ?? fallbackPreferences,
            manualRates: manualRates
        )
    }

    private static func normalize(
        _ document: SyncedDocument,
        today: Date,
        calendar: Calendar
    ) -> SyncedDocument {
        // The retired `dueSoonWindowDays` goes out as this build writes it.
        let preferences = SyncedPreferences(
            baseCurrency: document.preferences.baseCurrency,
            defaultReminderLeadDays: document.preferences.defaultReminderLeadDays
        )

        var categoriesByID: [Category.ID: Category] = [:]
        for category in document.categories {
            categoriesByID[category.id] = category
        }
        if categoriesByID.isEmpty {
            categoriesByID[Category.fallbackID] = Category(
                id: Category.fallbackID,
                name: Category.fallbackName,
                tint: .gray,
                sortOrder: 0
            )
        }
        var categories = Array(categoriesByID.values).sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.id.uuidString < $1.id.uuidString
        }
        for index in categories.indices {
            categories[index].sortOrder = index
        }

        let categoryIDs = Set(categories.map(\.id))
        let fallbackID = categories.first(where: { $0.id == Category.fallbackID })?.id
            ?? categories.first(named: Category.fallbackName)?.id
            ?? categories[0].id
        let latestHistoryDay = BillingDay.latestWorldwide(at: today)
        var subscriptionsByID: [Subscription.ID: SyncedSubscription] = [:]
        for synced in document.subscriptions {
            // A paused record from an older copy merges as cancelled. The merge reports
            // the difference from the raw remote record, so the corrected record goes
            // back to iCloud.
            var subscription = synced.subscription
                .droppingFutureHistory(after: latestHistoryDay)
                .subscription
                .resolvingLegacyPause(today: today, calendar: calendar)
            if !categoryIDs.contains(subscription.categoryID) {
                subscription.categoryID = fallbackID
            }
            // Compared as the store file keeps dates. A record that an earlier session
            // sent with an exact date then equals the same record read back from disk.
            // A remote record with an exact date merges with whole seconds, and goes
            // back to iCloud corrected.
            subscriptionsByID[subscription.id] = SyncedSubscription(subscription).atStoredPrecision
        }
        let subscriptions = subscriptionsByID.values.sorted {
            $0.id.uuidString < $1.id.uuidString
        }

        var manualRates: [String: SyncedManualRate] = [:]
        for currency in document.manualRates.keys.sorted() {
            guard let rate = document.manualRates[currency], rate.value > 0 else { continue }
            let code = Subscription.normalizedCurrency(currency)
            guard code != preferences.baseCurrency else { continue }
            // A rate from Obolo 1.0 has no currency: it is in its document's base.
            var stored = rate.atStoredPrecision
            stored.base = stored.base ?? preferences.baseCurrency
            guard code != stored.base else { continue }
            manualRates[code] = stored
        }

        // Each side merges as this build writes it, so a preferences record from an older
        // one goes back with this version, without a conflict.
        return SyncedDocument(
            schemaVersion: SyncedDocument.currentSchemaVersion,
            subscriptions: subscriptions,
            categories: categories,
            preferences: preferences,
            manualRates: manualRates
        )
    }
}
