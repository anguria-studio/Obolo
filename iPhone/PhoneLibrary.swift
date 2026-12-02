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
    let logos: PhoneLogoFiles
    /// Looks logos up for the form.
    let logoFetcher: any LogoFetching
    private let rateService: any RateFetching
    /// Where this phone keeps when it last had an answer that changed no rate: not worth a
    /// write of the library.
    private let defaults: UserDefaults
    let now: () -> Date

    private(set) var ledger: Ledger
    private(set) var isLoaded = false
    /// Every write, one at a time and in order.
    @ObservationIgnored let turns = WriteTurns()
    /// A write is under way.
    var isBusy: Bool { turns.isBusy }
    private(set) var loadError: String?

    /// What Settings says about the last refresh of the rates.
    enum RateRefreshState: Equatable {
        case idle, refreshing
        case failed(String)
    }

    private(set) var rateRefreshState = RateRefreshState.idle

    /// When an answer last came, whatever it said.
    var ratesCheckedAt: Date? { [document.rates.lastCheckedAt, lastUnchangedCheck].compactMap { $0 }.max() }

    /// What one refresh of the rates asks for.
    private struct RateRequest: Equatable {
        let base: String
        let symbols: [String]
    }

    /// The refresh in progress, one at a time, and what it is asking for.
    @ObservationIgnored private var rateRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightRateRequest: RateRequest?
    /// The single queued follow-up, and whether it is forced. `nil` is nothing queued.
    @ObservationIgnored private var queuedRateRefresh: Bool?

    var document: StoreDocument { ledger.document }

    init(
        store: DocumentStore,
        logos: PhoneLogoFiles = .standard,
        logoFetcher: any LogoFetching = LogoFetcher(),
        rateService: any RateFetching = RateService(),
        defaults: UserDefaults = .standard,
        calendar: Calendar = .autoupdatingCurrent,
        sync: PhoneSync? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.logos = logos
        self.logoFetcher = logoFetcher
        self.rateService = rateService
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        self.sync = sync
        ledger = Ledger(document: .initial(), today: now(), calendar: calendar)
        sync?.library = self
        guard sync != nil else { return }
        NotificationCenter.default.addObserver(forName: PhoneLogoFiles.arrived, object: nil, queue: .main) { [weak self, directory = logos.directory] note in
            guard let id = note.userInfo?["id"] as? UUID, note.userInfo?["directory"] as? URL == directory else { return }
            MainActor.assumeIsolated { self?.logoDidArrive(for: id) }
        }
    }

    func load() async {
        guard !isBusy else { return }
        await turns.run(.write) {
            defer { isLoaded = true }
            do {
                apply(try await readDocument())
                // After the first figures, never before them.
                Task { await refreshRates() }
                if let sync { Task { await sync.libraryDidLoad() } }
            } catch {
                // readDocument records the error and leaves the last readable snapshot intact.
            }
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
        logo: FormLogo.Found? = nil, rate: (currency: String, value: Decimal)? = nil
    ) async throws -> Subscription {
        guard var subscription = draft.subscription() else { throw WriteError.invalidDraft }
        if let original, original.id != subscription.id { throw WriteError.invalidDraft }

        return try await userWrite { latest in
            try await write(subscription, over: latest, replacing: original, copying: source, logo: logo, rate: rate)
        }
    }

    /// Save's write, in its turn, against the library as it is now.
    private func write(
        _ subscription: Subscription, over latest: StoreDocument, replacing original: Subscription?, copying source: Subscription?,
        logo: FormLogo.Found?, rate: (currency: String, value: Decimal)?
    ) async throws -> Subscription {
        var subscription = subscription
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
        // A rate typed in the form: the Mac's own kind, kept with the subscription or not at all.
        var rates = latest.rates
        if let rate, rate.value > 0 { rates.setRate(rate.value, for: rate.currency, updatedAt: DocumentStore.storedDate(today)) }
        if subscription != stored || rates != latest.rates {
            var next = latest
            next.upsert(subscription)
            next.rates = rates
            do {
                try await commit(next)
            } catch {
                // A new one that was not written leaves no logo behind.
                if stored == nil, let filename = subscription.icon.imageFilename { logos.delete(filename) }
                throw error
            }
            // An edit that dropped the logo leaves a file nothing names. One fetched again
            // keeps its name, and has already replaced it.
            if let previous = stored?.icon.imageFilename, previous != subscription.icon.imageFilename {
                logos.delete(previous)
            }
        } else if logo != nil {
            // The same name, and another picture: sync looks at the file.
            sync?.didSave(latest)
        }
        refreshRatesForNewCurrencies()
        return subscription
    }

    /// Gives a saved subscription the logo that was still being looked up when it was
    /// saved, unless it has been given another icon since.
    @discardableResult
    func applyLogo(_ logo: FormLogo.Found, to id: Subscription.ID) async -> Bool {
        (try? await queuedWrite { try await applyLogo(logo, to: id, in: $0) }) ?? false
    }

    private func applyLogo(_ logo: FormLogo.Found, to id: Subscription.ID, in latest: StoreDocument) async throws -> Bool {
        var next = latest
        guard var subscription = next.subscription(id: id), FormLogo.takesLogo(subscription.icon),
              Subscription.normalizedDomain(subscription.website) == logo.domain,
              let filename = logos.store(logo.logo, dark: logo.dark, for: id)
        else { return false }
        // The file it already names, back in its place.
        guard subscription.icon != .image(filename) else {
            sync?.didSave(next)
            return true
        }
        subscription.icon = .image(filename)
        next.upsert(subscription)
        return (try? await commit(next)) != nil
    }

    /// Marks a subscription cancelled: it stops charging today, and its access runs to
    /// `endsOn`.
    func cancel(_ id: Subscription.ID, endsOn: BillingDay) async throws {
        try await userWrite { latest in
            var next = latest
            guard var subscription = next.subscription(id: id) else { throw WriteError.missingSubscription }
            subscription.status = .cancelled
            subscription.billingStoppedOn = BillingDay(now(), calendar: calendar)
            subscription.endsOn = endsOn
            next.upsert(subscription)
            try await commit(next)
        }
    }

    /// Removes a subscription, and its logo after it. Sync needs nothing more: it finds a
    /// deletion by the row's absence.
    func delete(_ id: Subscription.ID) async throws {
        try await userWrite { latest in
            var next = latest
            guard let index = next.subscriptions.firstIndex(where: { $0.id == id }) else { throw WriteError.missingSubscription }
            let removed = next.subscriptions.remove(at: index)
            try await commit(next)
            if let filename = removed.icon.imageFilename { logos.delete(filename) }
        }
    }

    // MARK: Exchange rates

    /// Asks for today's reference rates of the currencies this library uses, by the Mac's
    /// rules (`AppModel.refreshRates`): once a day, or at once when forced, and never while
    /// automatic rates are off. Silent: a failure leaves the stored rates as they are.
    ///
    /// One request at a time. A caller that wants what is already being asked waits for it; a
    /// forced one, or one for other currencies, queues one more pass, which reads the library
    /// when it runs.
    func refreshRates(force: Bool = false) async {
        guard isLoaded, loadError == nil else { return }
        let request = RateRequest(
            base: document.settings.baseCurrency, symbols: document.rates.currenciesNeedingRates(in: document)
        )
        if let inFlight = rateRefreshTask {
            if force || request != inFlightRateRequest { queuedRateRefresh = (queuedRateRefresh ?? false) || force }
            await inFlight.value
            return
        }
        inFlightRateRequest = request
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            var force = force
            repeat {
                await performRateRefresh(force: force)
                // Any pass after the first takes its own answer from the queue.
                force = false
            } while queuedRateRefresh != nil
            rateRefreshTask = nil
            inFlightRateRequest = nil
        }
        rateRefreshTask = task
        await task.value
    }

    private func performRateRefresh(force: Bool) async {
        let force = force || (queuedRateRefresh ?? false)
        queuedRateRefresh = nil
        guard shouldRefreshRates(force: force) else { return }
        let base = document.settings.baseCurrency
        let symbols = document.rates.currenciesNeedingRates(in: document)
        inFlightRateRequest = RateRequest(base: base, symbols: symbols)
        rateRefreshState = .refreshing
        do {
            let result = try await rateService.fetch(base: base, symbols: symbols)
            await storeRates(result.ratesToBase, asOf: result.asOf, base: base)
            rateRefreshState = .idle
        } catch {
            rateRefreshState = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func shouldRefreshRates(force: Bool) -> Bool {
        guard document.settings.autoUpdateRates else { return false }
        return RateRefreshPolicy.shouldRefresh(
            lastCheckedAt: ratesCheckedAt,
            automaticAsOf: document.rates.automaticAsOf,
            now: now(),
            force: force,
            hasCurrenciesNeedingRates: !document.rates.currenciesNeedingRates(in: document).isEmpty
        )
    }

    private static let lastUnchangedCheckKey = "ratesLastUnchangedCheck"

    private var lastUnchangedCheck: Date? { defaults.object(forKey: Self.lastUnchangedCheckKey) as? Date }

    /// Folds the answer in, leaving typed rates alone, in a write of its own. One that changes
    /// no rate writes nothing.
    private func storeRates(_ ratesToBase: [String: Decimal], asOf: Date, base: String) async {
        await turns.run(.rates) {
            guard isLoaded, loadError == nil else { return }
            guard var next = try? await readDocument() else { return }
            // The base may have changed while the request was in the air.
            guard next.settings.baseCurrency == base else { return }
            let checked = DocumentStore.storedDate(now())
            var rates = next.rates
            rates.applyAutomatic(ratesToBase, asOf: asOf, checkedAt: next.rates.lastCheckedAt ?? checked)
            guard rates != next.rates else {
                defaults.set(checked, forKey: Self.lastUnchangedCheckKey)
                return
            }
            rates.lastCheckedAt = checked
            next.rates = rates
            try? await commit(next)
        }
    }

    // MARK: Settings

    /// A change of the settings, the rates or the categories, in a write of its own. It waits
    /// for one under way: two taps in a row are two changes, not a refusal.
    private func change(_ edit: (inout StoreDocument) -> Void) async throws {
        try await queuedWrite { latest in
            var next = latest
            edit(&next)
            guard next != latest else { return }
            try await commit(next)
        }
    }

    /// The Mac's change of base: typed rates stay, downloaded ones go and are asked for again.
    func setBaseCurrency(_ currency: String) async throws {
        let code = Subscription.normalizedCurrency(currency)
        guard code.count == 3, code != document.settings.baseCurrency else { return }
        try await change {
            $0.settings.baseCurrency = code
            $0.rates = $0.rates.rebased(to: code)
        }
        rateRefreshState = .idle
        Task { await refreshRates(force: true) }
    }

    func setAutoUpdateRates(_ isOn: Bool) async throws {
        guard isOn != document.settings.autoUpdateRates else { return }
        try await change { $0.settings.autoUpdateRates = isOn }
        if isOn { Task { await refreshRates(force: true) } }
    }

    func setAppearance(_ appearance: AppearanceSetting) async throws {
        try await change { $0.settings.appearance = appearance }
    }

    func setNotificationsEnabled(_ isOn: Bool) async throws {
        try await change { $0.settings.notificationsEnabled = isOn }
    }

    func setDefaultReminderLead(_ days: Int) async throws {
        try await change { $0.settings.defaultReminderLeadDays = days }
    }

    func setNotificationTime(_ time: DateComponents) async throws {
        try await change { $0.settings.notificationTime = DateComponents(hour: time.hour, minute: time.minute) }
    }

    /// A typed rate. One that is not above zero keeps the old.
    func setRate(_ value: Decimal, for currency: String) async throws {
        guard value > 0 else { return }
        let updated = DocumentStore.storedDate(now())
        try await change { $0.rates.setRate(value, for: currency, updatedAt: updated) }
    }

    func removeRate(for currency: String) async throws {
        try await change { $0.rates.removeRate(for: currency) }
    }

    /// Gives a typed rate up for the next downloaded one.
    func useAutomaticRate(for currency: String) async throws {
        try await removeRate(for: currency)
        Task { await refreshRates(force: true) }
    }

    // MARK: Import, export and backup

    /// What a CSV holds, against the library as it is. Nothing is written.
    func previewImport(_ data: Data, named name: String) throws -> ImportPreview {
        var preview = try CSVImporter.preview(data: data, document: document, calendar: calendar, locale: .current, now: now())
        preview.sourceName = name
        return preview
    }

    /// Writes the picked rows, by line. The file is read again against the library as it is
    /// now: it may have changed since the rows were shown.
    func importCSV(_ data: Data, selected: Set<Int>, createMissingCategories: Bool) async throws -> ImportResult {
        try await queuedWrite { latest in
            let preview = try CSVImporter.preview(data: data, document: latest, calendar: calendar, locale: .current, now: now())
            var next = latest
            let result = CSVImporter.apply(preview.keeping(selected), to: &next, createMissingCategories: createMissingCategories)
            if result.inserted > 0 { next.settings.hasCompletedFirstRun = true }
            if next != latest { try await commit(next) }
            refreshRatesForNewCurrencies()
            return result
        }
    }

    /// The Mac's CSV, in a file of its own to be shared.
    func exportCSV() throws -> URL {
        let url = try Self.temporaryFile("Obolo.csv")
        try CSVExporter.export(document).write(to: url, options: .atomic)
        return url
    }

    /// The whole library as the Mac backs it up, in a file of its own to be shared.
    func backUp() async throws -> URL {
        let url = try Self.temporaryFile("Obolo \(now().formatted(.iso8601.year().month().day())).json")
        try await store.backup(to: url)
        return url
    }

    /// The backups kept beside the library, newest first.
    var keptBackups: [BackupEntry] { BackupLibrary.entries(besideStoreAt: store.url) }

    /// Replaces everything with a backup, once it is known to be one: a bad file changes
    /// nothing. A library that could not be read is moved aside, never written over.
    func restore(_ data: Data) async throws {
        try await replace(with: data)
        // A library that couldn't be read at launch never told sync it was there: it can now,
        // and sync goes on where it was on, without a relaunch.
        await sync?.libraryDidLoad()
    }

    private func replace(with data: Data) async throws {
        _ = try DocumentStore.decodeBackup(data)
        try await turns.run(.write) {
            if loadError != nil { try moveUnreadableLibraryAside() }
            let file = try Self.temporaryFile("restore.json")
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            try data.write(to: file, options: .atomic)
            try await store.restore(from: file)
            // Read as any library is, with an older one's rows brought up to date.
            apply(try await readDocument())
            isLoaded = true
            // As any other edit, by the Mac's rule.
            sync?.didSave(document)
            rateRefreshState = .idle
            // Missing rates are asked for at once, older ones by the usual day.
            let missing = document.rates.currenciesNeedingRates(in: document).contains { !document.rates.hasRate(for: $0) }
            Task { await refreshRates(force: missing) }
        }
    }

    /// As the Mac moves one: beside itself, under a name with the time. One that a newer Obolo
    /// wrote stays, and nothing is restored over it.
    private func moveUnreadableLibraryAside() throws {
        guard let data = try? Data(contentsOf: store.url) else { return }
        do {
            _ = try DocumentStore.decode(data)
            return
        } catch is DecodingError {
            // Damaged: it goes aside.
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let aside = store.url.deletingLastPathComponent()
            .appending(path: "\(store.url.lastPathComponent).corrupt-\(formatter.string(from: now()))", directoryHint: .notDirectory)
        try FileManager.default.moveItem(at: store.url, to: aside)
    }

    // MARK: Missing logos

    /// How far a pass over the missing logos has come; `nil` while none runs.
    private(set) var logoFetchProgress: (done: Int, total: Int)?
    /// What the last pass came to.
    private(set) var logoFetchResult: String?

    /// How many have a website to ask and no logo, by the phone's rules: an icon chosen by hand
    /// is never replaced, and an account page is not asked.
    var missingLogoCount: Int { document.subscriptions.count { logoDomain(for: $0) != nil } }

    /// How many show a letter only for want of a website to ask.
    var logosWithoutWebsiteCount: Int {
        document.subscriptions.count { lacksLogo($0) && Subscription.normalizedDomain($0.website) == nil }
    }

    private func logoDomain(for subscription: Subscription) -> String? {
        lacksLogo(subscription) ? Subscription.normalizedDomain(subscription.website) : nil
    }

    private func lacksLogo(_ subscription: Subscription) -> Bool {
        guard FormLogo.takesLogo(subscription.icon) else { return false }
        guard let filename = subscription.icon.imageFilename, let url = logos.url(filename) else { return true }
        return !FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// "1 missing · 4 need a website".
    var missingLogosText: String {
        let missing = missingLogoCount, others = logosWithoutWebsiteCount
        let parts = [
            missing > 0 ? "\(missing) missing" : nil,
            others > 0 ? "\(others) \(others == 1 ? "needs" : "need") a website" : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? "Every subscription has a logo" : parts.joined(separator: " · ")
    }

    /// What the last pass came to, or where logos come from; and what to do about the others.
    var logosNote: String {
        let others = logosWithoutWebsiteCount > 0
        if let logoFetchResult { return logoFetchResult + (others ? " Add a website in Edit to find the others." : "") }
        return "Obolo looks for each subscription’s icon on its website." + (others ? " Add one in Edit." : "")
    }

    /// Every missing logo, four at a time, each written as it lands. It goes on while the app
    /// is open; asked again meanwhile, it does nothing.
    func fetchMissingLogos() async {
        guard logoFetchProgress == nil else { return }
        let targets = document.subscriptions.compactMap { subscription in
            logoDomain(for: subscription).map { (id: subscription.id, domain: $0) }
        }
        guard !targets.isEmpty else { return }
        logoFetchResult = nil
        logoFetchProgress = (0, targets.count)
        let fetcher = logoFetcher
        var fetched = 0, failed = 0
        await withTaskGroup(of: (Subscription.ID, FormLogo.Found?).self) { group in
            var pending = targets.makeIterator()
            func addNext() {
                guard let target = pending.next() else { return }
                group.addTask {
                    // Never through Google on the phone.
                    let answer = await fetcher.fetchWithDarkVariant(domain: target.domain, allowGoogleFallback: false)
                    return (target.id, answer.logo.map { FormLogo.Found(domain: target.domain, logo: $0, dark: answer.dark) })
                }
            }
            for _ in 0..<min(4, targets.count) { addNext() }
            for await (id, found) in group {
                if let found, await applyLogo(found, to: id) { fetched += 1 } else { failed += 1 }
                logoFetchProgress = (fetched + failed, targets.count)
                addNext()
            }
        }
        logoFetchProgress = nil
        logoFetchResult = Self.words(fetched: fetched, failed: failed)
    }

    static func words(fetched: Int, failed: Int) -> String {
        let logos = fetched == 1 ? "1 logo" : "\(fetched) logos"
        if failed == 0 { return "Fetched \(logos)." }
        return fetched == 0 ? "No logo found for \(failed)." : "Fetched \(logos), none found for \(failed)."
    }

    /// In a folder of its own, so that its name is the one shown.
    private static func temporaryFile(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name, directoryHint: .notDirectory)
    }

    private static let lastBackupKey = "lastBackup"

    /// When a backup was last shared from this phone.
    private(set) var lastBackup: Date? {
        get { access(keyPath: \.lastBackup); return defaults.object(forKey: Self.lastBackupKey) as? Date }
        set { withMutation(keyPath: \.lastBackup) { defaults.set(newValue, forKey: Self.lastBackupKey) } }
    }

    func backupWasShared() { lastBackup = now() }

    /// Trimmed; an empty name keeps the old.
    func renameCategory(_ id: OboloCore.Category.ID, to name: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        try await changeCategory(id) { $0.name = name }
    }

    func setCategoryHue(_ hue: CategoryHue, of id: OboloCore.Category.ID) async throws {
        try await changeCategory(id) { $0.tint = hue }
    }

    private func changeCategory(_ id: OboloCore.Category.ID, _ edit: (inout OboloCore.Category) -> Void) async throws {
        try await change { document in
            guard let index = document.categories.firstIndex(where: { $0.id == id }) else { return }
            edit(&document.categories[index])
        }
    }

    @discardableResult
    func addCategory() async throws -> OboloCore.Category {
        var added: OboloCore.Category?
        try await change {
            let new = $0.newCategory()
            $0.categories.append(new)
            added = new
        }
        return added ?? .unknown
    }

    /// From one place in the order to another, counted before the move.
    func moveCategory(from source: Int, to destination: Int) async throws {
        try await change {
            guard $0.categories.indices.contains(source), (0...$0.categories.count).contains(destination) else { return }
            $0.categories = $0.movingCategory(from: IndexSet(integer: source), to: destination)
        }
    }

    /// Its subscriptions move to the fallback, as `StoreDocument.removeCategory` has it. `false`
    /// where the document refuses.
    @discardableResult
    func deleteCategory(_ id: OboloCore.Category.ID) async throws -> Bool {
        var isGone = false
        try await change { isGone = $0.removeCategory(id: id) }
        return isGone
    }

    /// A currency with nothing to convert it is worth a request of its own.
    private func refreshRatesForNewCurrencies() {
        let missing = document.rates.currenciesNeedingRates(in: document).contains { !document.rates.hasRate(for: $0) }
        guard missing else { return }
        Task { await refreshRates(force: true) }
    }

    /// A write a form asked for. It waits its turn behind rates and sync, but not behind another
    /// write the user asked for: that one is refused (`busy`), as a second tap is.
    private func userWrite<T>(_ work: (_ latest: StoreDocument) async throws -> T) async throws -> T {
        if turns.running == .write { throw WriteError.busy }
        return try await queuedWrite(work)
    }

    /// A write in its turn, behind every write asked for before it: two taps in a row are two
    /// changes, not a refusal.
    private func queuedWrite<T>(
        as kind: WriteTurns.Kind = .write, _ work: (_ latest: StoreDocument) async throws -> T
    ) async throws -> T {
        try await turns.run(kind) { try await work(try await latestForWrite()) }
    }

    /// Re-reads the library for the write whose turn it is, so that a completed write elsewhere
    /// is visible and a file which no longer decodes is left intact.
    private func latestForWrite() async throws -> StoreDocument {
        guard isLoaded, loadError == nil else { throw WriteError.notLoaded }
        let latest = try await readDocument()
        if latest != document {
            apply(latest)
            sync?.didSave(latest)
            // Changed elsewhere, it can bring a currency of its own.
            refreshRatesForNewCurrencies()
        }
        return latest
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

    /// Writes a document that a write has claimed, and tells sync, in that order.
    private func commit(_ next: StoreDocument) async throws {
        try await store.save(next)
        apply(next)
        sync?.didSave(next)
    }

    // MARK: Sync

    /// `nil` in a fixture, or under a held clock.
    let sync: PhoneSync?

    /// Puts what is shown on disk, and a safety copy beside it: what a session starts from.
    func writeForSync(backingUp: Bool) async throws {
        try await queuedWrite { _ in
            // An older library's rows may have been brought up to date as it was read.
            if try await store.load() != document { try await store.save(document) }
            guard backingUp else { return }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
            let name = "Obolo before iCloud \(formatter.string(from: now())) \(UUID().uuidString.prefix(8)).json"
            try await store.backup(
                to: store.url.deletingLastPathComponent()
                    .appending(path: AppPaths.cloudSyncBackupsDirectoryName, directoryHint: .isDirectory)
                    .appending(path: name, directoryHint: .notDirectory)
            )
        }
    }

    /// One merge, in a write of its own: against the newest library, with nothing between. One
    /// that comes while another write runs, a merge included, waits for it; a form's Save waits
    /// for it in turn. `merge` gives the document to write, if any, the logos that go once it is
    /// written, and what became of it.
    func mergeForSync<Outcome>(
        _ merge: (_ latest: StoreDocument, _ today: Date, _ calendar: Calendar) -> (document: StoreDocument?, logos: [String], outcome: Outcome)?
    ) async throws -> Outcome? {
        try await queuedWrite(as: .merge) { latest in
            guard let (next, gone, outcome) = merge(latest, now(), calendar) else { return nil }
            guard let next else { return outcome }
            if next != latest { try await store.save(next) }
            sync?.didMerge()
            apply(next)
            let named = Set(next.subscriptions.compactMap(\.icon.imageFilename))
            for filename in gone where !named.contains(filename) { logos.delete(filename) }
            refreshRatesForNewCurrencies()
            return outcome
        }
    }

    @ObservationIgnored private var arrivedLogos: [Subscription.ID] = []
    @ObservationIgnored private(set) var arrivedLogosTask: Task<Void, Never>?

    /// A logo came through iCloud, which doesn't carry its dark version: its site is asked for
    /// one, one site at a time.
    func logoDidArrive(for id: Subscription.ID) {
        guard !arrivedLogos.contains(id) else { return }
        arrivedLogos.append(id)
        guard arrivedLogosTask == nil else { return }
        arrivedLogosTask = Task { [weak self] in
            while let self, !self.arrivedLogos.isEmpty { await self.fetchDarkVersion(for: self.arrivedLogos.removeFirst()) }
            self?.arrivedLogosTask = nil
        }
    }

    private func fetchDarkVersion(for id: Subscription.ID) async {
        guard let subscription = subscription(id), let filename = subscription.icon.imageFilename,
              logos.has(filename), !logos.hasDark(besideLogo: filename),
              // Its own website only: an account page is never asked.
              let domain = Subscription.normalizedDomain(subscription.website),
              let dark = await logoFetcher.fetchDarkVersion(domain: domain),
              // It may have changed while the site answered.
              let current = self.subscription(id), current.icon == subscription.icon,
              Subscription.normalizedDomain(current.website) == domain, !logos.hasDark(besideLogo: filename)
        else { return }
        logos.storeDark(dark, besideLogo: filename)
    }

    /// Called whenever the library, the day or what it holds may have changed.
    @ObservationIgnored var didApply: (@MainActor () -> Void)?

    private func apply(_ document: StoreDocument) {
        ledger = Ledger(document: document, today: now(), calendar: calendar)
        didApply?()
    }
}
