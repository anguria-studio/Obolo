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
    private let logos: PhoneLogoFiles
    /// Looks logos up for the form.
    let logoFetcher: any LogoFetching
    private let now: () -> Date

    private(set) var ledger: Ledger
    private(set) var isLoaded = false
    private(set) var isBusy = false
    private(set) var loadError: String?

    var document: StoreDocument { ledger.document }

    init(
        store: DocumentStore,
        logos: PhoneLogoFiles = .standard,
        logoFetcher: any LogoFetching = LogoFetcher(),
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.logos = logos
        self.logoFetcher = logoFetcher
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

    /// A copy to add, as the Mac makes it: "<name> copy", with its own id, so that it
    /// claims nothing of the original's. Nothing is written until it is added.
    func duplicate(_ original: Subscription) -> Subscription {
        var copy = original
        copy.id = UUID()
        copy.name = "\(original.name) copy"
        copy.createdAt = DocumentStore.storedDate(now())
        return copy
    }

    /// A stopped subscription brought back, for the editor to confirm: its old first
    /// payment has almost always drifted into the past. The end date goes too: one that is
    /// charging again does not stop on a day in the past.
    func reactivated(_ subscription: Subscription) -> Subscription {
        var result = subscription
        result.status = .active
        result.billingStoppedOn = nil
        result.endsOn = nil
        if result.anchorDate == nil { result.anchorDate = BillingDay(now(), calendar: calendar) }
        return result
    }

    /// Where access ends by default: the next payment, which will not be charged, or
    /// today when there is none.
    func defaultEnd(for id: Subscription.ID) -> BillingDay {
        let today = BillingDay(now(), calendar: calendar)
        guard let next = ledger.summary(id: id)?.nextPayment else { return today }
        return max(today, BillingDay(next, calendar: calendar))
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
    func save(
        _ draft: SubscriptionDraft, replacing original: Subscription? = nil, copying source: Subscription? = nil,
        logo: FormLogo.Found? = nil
    ) async throws -> Subscription {
        guard var subscription = draft.subscription() else { throw WriteError.invalidDraft }
        if let original, original.id != subscription.id { throw WriteError.invalidDraft }

        let latest = try await beginWrite()
        defer { isBusy = false }

        let stored = latest.subscription(id: subscription.id)
        if let original {
            guard let stored else { throw WriteError.missingSubscription }
            if stored != original {
                // A logo that arrived after the form was opened is no one's edit.
                var arrived = original
                arrived.icon = stored.icon
                guard arrived == stored else { throw WriteError.changedSubscription }
                if subscription.icon == original.icon { subscription.icon = stored.icon }
            }
        } else if stored != nil {
            throw WriteError.changedSubscription
        }

        let today = now()
        let billingDay = BillingDay(today, calendar: calendar)
        let recordedDays = Set((stored ?? source)?.priceChanges.map(\.effectiveFrom) ?? [])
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
        // A logo file is named after the row that owns it: a copy gets its own, or shows
        // its letter.
        if let filename = subscription.icon.imageFilename, source != nil,
           filename != PhoneLogoFiles.filename(for: subscription.id) {
            subscription.icon = logos.copy(filename, to: subscription.id).map(Icon.image) ?? .initial
        }
        if let logo, let filename = logos.store(logo.logo, dark: logo.dark, for: subscription.id) {
            subscription.icon = .image(filename)
        }
        if subscription != stored {
            var next = latest
            next.upsert(subscription)
            do {
                try await store.save(next)
            } catch {
                // A new one that was not written leaves no logo behind.
                if stored == nil, let filename = subscription.icon.imageFilename { logos.delete(filename) }
                throw error
            }
            apply(next)
            // An edit that dropped the logo leaves a file nothing names. One fetched again
            // keeps its name, and has already replaced it.
            if let previous = stored?.icon.imageFilename, previous != subscription.icon.imageFilename {
                logos.delete(previous)
            }
        }
        return subscription
    }

    /// Gives a saved subscription the logo that was still being looked up when it was
    /// saved, unless it has been given another icon since.
    func applyLogo(_ logo: FormLogo.Found, to id: Subscription.ID) async {
        while isBusy { try? await Task.sleep(for: .milliseconds(50)) }
        guard var next = try? await beginWrite() else { return }
        defer { isBusy = false }
        guard var subscription = next.subscription(id: id), FormLogo.takesLogo(subscription.icon),
              Subscription.normalizedDomain(subscription.website) == logo.domain,
              let filename = logos.store(logo.logo, dark: logo.dark, for: id)
        else { return }
        guard subscription.icon != .image(filename) else { return }
        subscription.icon = .image(filename)
        next.upsert(subscription)
        guard (try? await store.save(next)) != nil else { return }
        apply(next)
    }

    /// Marks a subscription cancelled: it stops charging today, and its access runs to
    /// `endsOn`.
    func cancel(_ id: Subscription.ID, endsOn: BillingDay) async throws {
        var next = try await beginWrite()
        defer { isBusy = false }
        guard var subscription = next.subscription(id: id) else { throw WriteError.missingSubscription }
        subscription.status = .cancelled
        subscription.billingStoppedOn = BillingDay(now(), calendar: calendar)
        subscription.endsOn = endsOn
        next.upsert(subscription)
        try await store.save(next)
        apply(next)
    }

    /// Removes a subscription, and its logo after it. Sync needs nothing more: it finds a
    /// deletion by the row's absence.
    func delete(_ id: Subscription.ID) async throws {
        var next = try await beginWrite()
        defer { isBusy = false }
        guard let index = next.subscriptions.firstIndex(where: { $0.id == id }) else { throw WriteError.missingSubscription }
        let removed = next.subscriptions.remove(at: index)
        try await store.save(next)
        apply(next)
        if let filename = removed.icon.imageFilename { logos.delete(filename) }
    }

    /// Claims the library for one write, and re-reads it first, so that a completed write
    /// elsewhere is visible and a file which no longer decodes is left intact. The caller
    /// gives it back (`isBusy`).
    private func beginWrite() async throws -> StoreDocument {
        guard !isBusy else { throw WriteError.busy }
        guard isLoaded, loadError == nil else { throw WriteError.notLoaded }
        isBusy = true
        do {
            let latest = try await readDocument()
            if latest != document { apply(latest) }
            return latest
        } catch {
            isBusy = false
            throw error
        }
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
