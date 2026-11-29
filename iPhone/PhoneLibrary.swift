import Foundation
import OboloCore
import Observation

@MainActor
@Observable
final class PhoneLibrary {
    enum WriteError: LocalizedError, Equatable {
        case notLoaded
        case busy
        case invalidDraft
        case changedSubscription
        case missingSubscription

        var errorDescription: String? {
            switch self {
            case .notLoaded: "Open the subscription library before making changes."
            case .busy: "Obolo is still working. Try again in a moment."
            case .invalidDraft: "Enter a name, a valid price, and a currency."
            case .changedSubscription: "This subscription has changed. Close and reopen it to see the latest version."
            case .missingSubscription: "This subscription has been removed."
            }
        }
    }

    let calendar: Calendar
    private let store: DocumentStore
    private let now: () -> Date

    private(set) var ledger: Ledger
    private(set) var isLoaded = false
    private(set) var isBusy = false
    private(set) var loadError: String?

    var document: StoreDocument { ledger.document }

    init(
        store: DocumentStore,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.calendar = calendar
        self.now = now
        ledger = Ledger(document: .initial(), today: now(), calendar: calendar)
    }

    func load() async {
        guard !isBusy else { return }
        isBusy = true
        defer {
            isLoaded = true
            isBusy = false
        }

        do {
            apply(try await readDocument())
        } catch {
            // readDocument records the error and leaves the last readable snapshot intact.
        }
    }

    func refreshLedger() {
        apply(document)
    }

    func subscription(_ id: Subscription.ID) -> Subscription? {
        document.subscription(id: id)
    }

    func newDraft() -> SubscriptionDraft {
        let today = now()
        let subscription = Subscription(
            name: "",
            tint: Tint.roundRobin(document.subscriptions.count),
            categoryID: document.fallbackCategoryID,
            price: 0,
            currency: document.settings.baseCurrency,
            cycle: .monthly,
            createdAt: DocumentStore.storedDate(today)
        )
        return SubscriptionDraft(subscription, isNew: true, calendar: calendar)
    }

    func editDraft(_ subscription: Subscription) -> SubscriptionDraft {
        SubscriptionDraft(subscription, isNew: false, calendar: calendar)
    }

    var currencyChoices: [String] {
        let storedCurrencies = document.subscriptions.flatMap { [$0.currency] + $0.priceChanges.map(\.currency) }
        let candidates = [document.settings.baseCurrency]
            + document.rates.currencies
            + storedCurrencies
            + ["EUR", "USD", "GBP", "CHF"]
            + Locale.commonISOCurrencyCodes
        var seen = Set<String>()
        return candidates.map(Subscription.normalizedCurrency).filter {
            $0.count == 3 && seen.insert($0).inserted
        }
    }

    @discardableResult
    func save(_ draft: SubscriptionDraft, replacing original: Subscription? = nil) async throws -> Subscription {
        guard var subscription = draft.subscription() else { throw WriteError.invalidDraft }
        if let original, original.id != subscription.id { throw WriteError.invalidDraft }

        guard !isBusy else { throw WriteError.busy }
        guard isLoaded, loadError == nil else { throw WriteError.notLoaded }
        isBusy = true
        defer { isBusy = false }

        // Re-read before applying a change so a completed write elsewhere is visible
        // and a file which no longer decodes is left intact.
        let latest = try await readDocument()
        if latest != document { apply(latest) }

        let stored = latest.subscription(id: subscription.id)
        if let original {
            guard let stored else { throw WriteError.missingSubscription }
            guard stored == original else { throw WriteError.changedSubscription }
        } else if stored != nil {
            throw WriteError.changedSubscription
        }

        let today = now()
        let billingDay = BillingDay(today, calendar: calendar)
        let recordedDays = Set(stored?.priceChanges.map(\.effectiveFrom) ?? [])
        subscription = subscription
            .resolvingLegacyPause(today: today, calendar: calendar)
            .droppingFutureHistory(after: billingDay, keeping: recordedDays)
            .subscription
        if subscription.status.isBilling {
            subscription.billingStoppedOn = nil
        } else if subscription.billingStoppedOn == nil, stored?.status.isBilling == true {
            subscription.billingStoppedOn = billingDay
        }
        if latest.category(id: subscription.categoryID) == nil {
            subscription.categoryID = latest.fallbackCategoryID
        }
        if subscription != stored {
            var next = latest
            next.upsert(subscription)
            try await store.save(next)
            apply(next)
        }
        return subscription
    }

    private func readDocument() async throws -> StoreDocument {
        do {
            var loaded = try await store.load()
            let today = now()
            let latestHistoryDay = BillingDay.latestWorldwide(at: today)
            loaded.subscriptions = loaded.subscriptions.map {
                $0.resolvingLegacyPause(today: today, calendar: calendar)
                    .inferringBillingStop(today: today, calendar: calendar)
                    .droppingFutureHistory(after: latestHistoryDay)
                    .subscription
            }
            loadError = nil
            return loaded
        } catch {
            loadError = error.localizedDescription
            throw error
        }
    }

    private func apply(_ document: StoreDocument) {
        ledger = Ledger(document: document, today: now(), calendar: calendar)
    }
}
