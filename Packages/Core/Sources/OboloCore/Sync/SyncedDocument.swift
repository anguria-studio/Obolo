import Foundation

/// The data that Obolo can send to another device.
///
/// This type is separate from `StoreDocument`. Thus, a new device-only field cannot
/// enter a CloudKit record only because the local store contains it.
public struct SyncedDocument: Codable, Hashable, Sendable {
    /// This version is independent of `StoreDocument.version`.
    public var schemaVersion: Int
    public var subscriptions: [SyncedSubscription]
    public var categories: [Category]
    public var preferences: SyncedPreferences
    public var manualRates: [String: SyncedManualRate]

    public init(
        schemaVersion: Int = SyncedDocument.currentSchemaVersion,
        subscriptions: [SyncedSubscription],
        categories: [Category],
        preferences: SyncedPreferences,
        manualRates: [String: SyncedManualRate]
    ) {
        self.schemaVersion = schemaVersion
        self.subscriptions = subscriptions
        self.categories = categories
        self.preferences = preferences
        self.manualRates = manualRates
    }

    /// Dates are held as the store file keeps them (`DocumentStore.storedDate`), so the
    /// projection of a document in memory equals the projection of the same document
    /// read back from disk.
    public init(document: StoreDocument) {
        schemaVersion = SyncedDocument.currentSchemaVersion
        subscriptions = document.subscriptions.map { SyncedSubscription($0).atStoredPrecision }
        categories = document.categories
        let projectedPreferences = SyncedPreferences(settings: document.settings)
        preferences = projectedPreferences
        manualRates = Dictionary(
            uniqueKeysWithValues: document.rates.rates.compactMap { currency, rate in
                guard rate.source == .manual else { return nil }
                let code = Subscription.normalizedCurrency(currency)
                guard code != projectedPreferences.baseCurrency else { return nil }
                // As typed, in the currency it was typed in.
                return (code, SyncedManualRate(value: rate.value, updatedAt: rate.updatedAt, base: rate.quotedIn ?? document.rates.base).atStoredPrecision)
            }
        )
    }

    /// 2: a typed rate says which currency it is in (`SyncedManualRate.base`). Obolo 1.0
    /// ignores that, and would read a rate in the wrong currency, so it must not merge this
    /// data: it refuses a newer version and asks to be updated.
    /// 3: a subscription may use `.everyFourWeeks` (`every4Weeks`), which schema-2 decoders
    /// reject. Advertising schema 3 lets older clients show their update-required prompt
    /// instead of treating a four-week subscription record as unreadable and dropping it.
    public static let currentSchemaVersion = 3

    /// Replaces synced data and keeps settings that belong to this Mac.
    public func applying(to localDocument: StoreDocument) -> StoreDocument {
        var result = localDocument
        result.subscriptions = subscriptions.map(\.subscription)
        result.categories = categories
        result.settings.baseCurrency = preferences.baseCurrency
        result.settings.defaultReminderLeadDays = preferences.defaultReminderLeadDays

        let keepsLocalRates = localDocument.rates.base == preferences.baseCurrency
        let localRates = keepsLocalRates
            ? localDocument.rates.rates.filter { _, rate in rate.source != .manual }
            : [:]
        result.rates = RateTable(
            base: preferences.baseCurrency,
            rates: localRates,
            automaticAsOf: keepsLocalRates ? localDocument.rates.automaticAsOf : nil,
            lastCheckedAt: keepsLocalRates ? localDocument.rates.lastCheckedAt : nil
        )
        // Kept as typed, in the currency it was typed in: a rate typed against another base
        // counts through this table's rate for that currency, and waits while there is
        // none. Neither converted nor left out, so the next projection sends it back as it
        // came, and no device deletes or rewrites what another typed.
        for (currency, rate) in manualRates {
            result.rates.setRate(rate.value, for: currency, quotedIn: rate.base ?? preferences.baseCurrency, updatedAt: rate.updatedAt)
        }
        result.rates.rates.removeValue(forKey: preferences.baseCurrency)
        result.repairDanglingCategories()
        return result
    }
}

/// One subscription without data that belongs to one Mac.
public struct SyncedSubscription: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var icon: Icon
    public var tint: Tint
    public var categoryID: Category.ID
    public var price: Decimal
    public var currency: String
    public var priceChanges: [PriceChange]
    public var currentPriceSince: BillingDay?
    public var cycle: BillingCycle
    public var anchorDate: BillingDay?
    public var status: Status
    public var billingStoppedOn: BillingDay?
    public var endsOn: BillingDay?
    public var isEstimate: Bool
    public var reminderLeadDays: Int?
    public var paymentMethod: String
    public var manageURL: URL?
    public var website: String?
    public var notes: String
    public var createdAt: Date

    public init(_ subscription: Subscription) {
        id = subscription.id
        name = subscription.name
        icon = subscription.icon
        tint = subscription.tint
        categoryID = subscription.categoryID
        price = subscription.price
        currency = subscription.currency
        priceChanges = subscription.priceChanges
        currentPriceSince = subscription.currentPriceSince
        cycle = subscription.cycle
        anchorDate = subscription.anchorDate
        status = subscription.status
        billingStoppedOn = subscription.billingStoppedOn
        endsOn = subscription.endsOn
        isEstimate = subscription.isEstimate
        reminderLeadDays = subscription.reminderLeadDays
        paymentMethod = subscription.paymentMethod
        manageURL = subscription.manageURL
        website = subscription.website
        notes = subscription.notes
        createdAt = subscription.createdAt
    }

    /// The creation timestamp as the store file keeps it. Billing days are exact.
    var atStoredPrecision: SyncedSubscription {
        var result = self
        result.createdAt = DocumentStore.storedDate(createdAt)
        return result
    }

    /// The local value.
    public var subscription: Subscription {
        Subscription(
            id: id,
            name: name,
            icon: icon,
            tint: tint,
            categoryID: categoryID,
            price: price,
            currency: currency,
            priceChanges: priceChanges,
            currentPriceSince: currentPriceSince,
            cycle: cycle,
            anchorDate: anchorDate,
            status: status,
            billingStoppedOn: billingStoppedOn,
            endsOn: endsOn,
            isEstimate: isEstimate,
            reminderLeadDays: reminderLeadDays,
            paymentMethod: paymentMethod,
            manageURL: manageURL,
            website: website,
            notes: notes,
            createdAt: createdAt
        )
    }
}

/// Settings that change the meaning of the synced data.
///
/// Settings for the interface, notifications, calendars, launch behavior, and rate
/// refreshes stay on each Mac.
public struct SyncedPreferences: Codable, Hashable, Sendable {
    public var baseCurrency: String
    /// Retired: nothing reads it, and payment highlighting uses
    /// `Settings.paymentHighlightWindowDays`. The key stays in the wire format because
    /// an earlier Obolo decodes each preferences record strictly and needs it. This
    /// build writes `Settings.paymentHighlightWindowDays`, and a record from a Mac that
    /// holds another value keeps it as decoded.
    ///
    /// Equality and hashing leave it out, so a difference in this field alone is never
    /// an edit, an upload or a conflict, on any path that compares records.
    public var dueSoonWindowDays: Int
    public var defaultReminderLeadDays: Int

    public init(
        baseCurrency: String,
        dueSoonWindowDays: Int = Settings.paymentHighlightWindowDays,
        defaultReminderLeadDays: Int
    ) {
        self.baseCurrency = Subscription.normalizedCurrency(baseCurrency)
        self.dueSoonWindowDays = dueSoonWindowDays
        self.defaultReminderLeadDays = defaultReminderLeadDays
    }

    public init(settings: Settings) {
        self.init(
            baseCurrency: settings.baseCurrency,
            defaultReminderLeadDays: settings.defaultReminderLeadDays
        )
    }

    public static func == (lhs: SyncedPreferences, rhs: SyncedPreferences) -> Bool {
        lhs.baseCurrency == rhs.baseCurrency
            && lhs.defaultReminderLeadDays == rhs.defaultReminderLeadDays
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(baseCurrency)
        hasher.combine(defaultReminderLeadDays)
    }
}

/// A rate that the user entered.
///
/// The currency is the key in `SyncedDocument.manualRates`. Automatic rates and their
/// check dates stay on each Mac.
public struct SyncedManualRate: Codable, Hashable, Sendable {
    public var value: Decimal
    public var updatedAt: Date
    /// The currency `value` is in. A record from Obolo 1.0 has none: it is read in its
    /// document's base when it is merged (`SyncMerge`), which is what Obolo 1.0 meant by
    /// it unless its base changed meanwhile. Obolo 1.0 stops at schema version 2, so it
    /// never reads one with another base as its own.
    public var base: String?

    public init(value: Decimal, updatedAt: Date, base: String? = nil) {
        self.value = value
        self.updatedAt = updatedAt
        self.base = base.map(Subscription.normalizedCurrency)
    }

    /// The same rate with its date as the store file keeps it.
    var atStoredPrecision: SyncedManualRate {
        SyncedManualRate(value: value, updatedAt: DocumentStore.storedDate(updatedAt), base: base)
    }
    /// "1.25 USD", or "1.25, currency unknown" for one from Obolo 1.0 that couldn't be
    /// placed: the value and the currency it is in, as a choice between two shows it. To
    /// twelve significant digits, so two small rates never read alike.
    public func quote(locale: Locale) -> String {
        let number = value.formatted(.number.precision(.significantDigits(1...12)).grouping(.never).locale(locale))
        return base.map { "\(number) \($0)" } ?? "\(number), currency unknown"
    }

    /// "1 CHF = 1.25 USD".
    public func text(for currency: String, locale: Locale) -> String {
        "1 \(Subscription.normalizedCurrency(currency)) = \(quote(locale: locale))"
    }
}
