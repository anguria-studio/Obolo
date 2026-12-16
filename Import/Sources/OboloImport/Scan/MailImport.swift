import Foundation
import Observation
import OSLog
import OboloCore

/// Import's state for as long as the app runs: the scan (`MailFinder`), which suggestions
/// were added from it, the Add whose sheet is open, and the logos fetched for suggestions.
/// `AppModel` owns it, so leaving the Import screen neither stops a scan nor loses results.
///
/// Add opens the app's own New subscription sheet over Import, prefilled from the suggestion;
/// nothing is stored until it is saved there. Removing a row happens in Obolo as usual.
@MainActor @Observable
public final class MailImport {
    public let finder = MailFinder()
    /// The email accounts and their setup. In memory until `begin` hands it the Keychain, so
    /// a demo never reads it.
    public let setup = EmailSetup(store: InMemoryEmailAccountStore(), resolver: OfflineDNSResolver())
    /// Start is shown over results kept in memory: New scan, or a saved account to fix.
    /// Until ‹ goes back to them, Import is left, or a scan or a read of files starts.
    public private(set) var showsStart = false
    /// Candidate id → the library row its sheet stored.
    public private(set) var added: [String: Subscription.ID] = [:]
    /// Candidates added since Import was last opened. Their rows keep their place in the list
    /// until Import is left, so a row is still where the user clicked it when its sheet closes.
    public private(set) var addedThisVisit: Set<String> = []
    /// The Add whose sheet is open, if any.
    @ObservationIgnored private var pending: MailFinderPresentation.PendingAdd?
    /// Logos fetched for suggestions before anything is added.
    public let logos = MailFinderLogos()
    /// The email accounts' provider logos, kept on this Mac with the saved accounts.
    public let accountLogos = AccountLogos()
    /// Rows "added" in a demo: kept here, never in the library.
    public private(set) var demoAdded: [Subscription] = []
    /// Obolo's list of well-known services: the Name field's suggestions, and what an Add
    /// from here knows about a service the scan did not say.
    @ObservationIgnored public var services = ServiceCatalog.bundled
    /// The list's logos, kept on this Mac and fetched ahead (`startServiceLogos`).
    public let serviceLogos = ServiceLogos()

    public init() {}

    // MARK: Library

    /// Demo library provider (wired by the app in `begin`; empty in hostless tests unless injected).
    @ObservationIgnored public var demoLibraryProvider: @MainActor () -> [Subscription] = { [] }

    /// The rows suggestions are matched against: the demo's own in a demo.
    public func library(_ model: any MailImportHost) -> [Subscription] {
        finder.isDemo ? demoLibraryProvider() + demoAdded : model.importLibrary
    }

    /// Why Add and Open existing are off right now, or nil when they work.
    public func unavailableReason(_ model: any MailImportHost) -> String? {
        if finder.isDemo { return nil }
        if !model.isImportLibraryLoaded { return "Your subscriptions are still loading." }
        if model.isImportFormPresented { return "Finish the open sheet first." }
        return nil
    }

    // MARK: A new scan

    /// What Import shows: Start, the Email account screen, or the scan and its results.
    public var page: EmailSetupPresentation.Page {
        EmailSetupPresentation.page(screen: MailFinderPresentation.screen(finder.phase, files: finder.hasFileResults),
                                    showsStart: showsStart, phase: finder.phase, formOpen: setup.form != nil)
    }

    /// Scan and Scan all: every saved account, together, in one scan. With none saved,
    /// Start; with one whose password is gone, its account screen.
    public func startScan() {
        let saved = setup.savedForScan()
        if let keychainError = saved.keychainError {
            showsStart = true
            setup.startError = keychainError
            return
        }
        if let missing = saved.missing {
            showsStart = true
            setup.open(EmailAccountForm(saved: missing))
            return
        }
        guard !saved.accounts.isEmpty else {
            showsStart = true
            return
        }
        let accounts = saved.saved
        beginScan(saved.accounts, onReady: {}) { [weak self] failure in
            guard let self, accounts.indices.contains(failure.account) else { return }
            let account = accounts[failure.account]
            let line = EmailSetupPresentation.errorLine(failure.error, provider: account.provider, port: account.port)
            showsStart = true
            if EmailSetupPresentation.needsAccountScreen(failure.error) {
                // A refused password: the account screen, to paste a new one. The saved
                // account stays until the user removes it.
                setup.open(EmailAccountForm(saved: account), error: line)
            } else {
                setup.startError = EmailSetupPresentation.startError(address: account.address, error: failure.error,
                                                                     provider: account.provider, port: account.port)
            }
        }
    }

    /// The account screen's Scan: signs in to the server shown there, and only then saves
    /// the account (Remember on) and moves to the reading screen. A failure stays on the
    /// screen, in place.
    public func scanAccountScreen() {
        guard let form = setup.form, let account = EmailSetupPresentation.account(form) else { return }
        setup.formError = nil
        beginScan([account], onReady: { [weak self] in
            guard let self else { return }
            setup.signedIn(form, account: account, now: Date())
            accountLogos.sync(keeping: MailFinderPresentation.keptLogoDomains(setup.accounts))
        }, onFailure: { [weak self] failure in
            guard let self, setup.form != nil else { return }
            showsStart = true
            setup.formError = EmailSetupPresentation.errorLine(failure.error, provider: form.provider, port: account.port)
        })
    }

    /// ‹ Import and Change on the account screen: back to Start. A sign-in under way stops.
    public func closeAccountScreen() {
        if finder.phase == .connecting { finder.cancel() }
        setup.closeForm()
    }

    /// New scan on the results, and Settings › Data's Scan email… with no account saved:
    /// Start, with the saved accounts, Add another address and the Files card. The results
    /// stay kept until a new scan replaces them.
    public func showStart() {
        guard finder.phase != .scanning, finder.phase != .connecting else { return }
        showsStart = true
    }

    /// Start is over results that are kept: ‹ goes back to them.
    public var startCoversResults: Bool {
        EmailSetupPresentation.startCoversResults(
            screen: MailFinderPresentation.screen(finder.phase, files: finder.hasFileResults), page: page)
    }

    /// ‹ Results on Start: the kept results again, as they were.
    public func backToResults() {
        showsStart = false
        setup.startError = nil
    }

    /// Import left the window: Start gives way to the results again, and an account screen
    /// that is not signing in forgets what was typed.
    public func importHidden() {
        addedThisVisit = []
        guard finder.phase != .connecting else { return }
        showsStart = false
        setup.startError = nil
        setup.closeForm()
    }

    /// Remove… in Settings › Data and on Start: the Keychain item, its provider's logo when
    /// no other saved account uses it, and the address in memory and kept results.
    public func removeAccount(_ account: SavedEmailAccount) {
        setup.remove(account)
        accountLogos.sync(keeping: MailFinderPresentation.keptLogoDomains(setup.accounts))
        finder.forgetAccount(address: account.address, placeholder: EmailSetupPresentation.forgottenAccount)
        kept.forget(accountName: account.address, placeholder: EmailSetupPresentation.forgottenAccount)
    }

    /// Signs in, then scans. Only once every account has signed in does the scan replace
    /// the last one: what was added from it and its logo queue are forgotten (the rows stay
    /// in Obolo), and the kept results count as a new scan's (they stay on disk until it
    /// ends). A sign-in that fails or is stopped changes none of it.
    private func beginScan(_ accounts: [EmailAccount], onReady: @escaping @MainActor () -> Void,
                           onFailure: @escaping @MainActor (MailFinder.SignInFailure) -> Void) {
        setup.startError = nil
        finder.startEmail(accounts, onReady: { [weak self] in
            guard let self else { return }
            scanReplacesResults()
            showsStart = false
            onReady()
        }, onFailure: onFailure)
    }

    /// The moment a new scan takes over from the last one.
    private func scanReplacesResults() {
        added = [:]
        addedThisVisit = []
        demoAdded = []
        kept.scanStarted()
        pending = nil
        logos.cancel()
    }

    // MARK: Files

    /// Choose files… and Add files…: not while email or files are being read, or in a demo.
    public var canChooseFiles: Bool {
        !finder.isDemo && finder.phase != .scanning && finder.phase != .connecting
    }

    /// Why Choose files… is off right now, or nil when it works.
    public var chooseFilesUnavailableReason: String? {
        canChooseFiles ? nil : MailFinderPresentation.filesUnavailable
    }

    /// Reads `urls` into the results: what was added stays; the done chip waits for the end.
    /// `startedAt`: when the files were dropped or chosen; the clock counts from it.
    public func readFiles(_ urls: [URL], startedAt: Date = Date()) {
        guard canChooseFiles, !urls.isEmpty else { return }
        // Read from Start over kept results: the files join them, and the results show.
        showsStart = false
        kept.scanStarted()
        finder.readFiles(urls, defaultCurrency: model?.importBaseCurrency, startedAt: startedAt)
    }

    // MARK: Adding

    /// Marks a candidate as already added in the demo without opening the modal sheet.
    public func markDemoAdded(_ candidate: SubscriptionCandidate) {
        guard finder.isDemo else { return }
        let row = Subscription(
            name: candidate.merchant.name,
            categoryID: Category.ID(),
            price: candidate.price ?? 0,
            currency: candidate.currency ?? "EUR",
            cycle: candidate.cycle ?? .monthly,
            website: candidate.merchant.domain
        )
        demoAdded.append(row)
        added[candidate.id] = row.id
        addedThisVisit.insert(candidate.id)
    }

    /// Opens the New subscription sheet over Import with the ledger's prefill, as the
    /// suggestion is right now.
    public func add(_ candidate: SubscriptionCandidate, model: any MailImportHost) {
        let logoDomain = resolvedDomain(for: candidate.merchant, product: candidate.product)
        open(id: candidate.id, prefill: listFilled(MailFinderPresentation.prefill(candidate), merchant: candidate.merchant,
                                                   product: candidate.product, model: model),
             logoDomain: logoDomain, model: model)
    }

    /// "Add anyway" on a merchant the scan left out: the same sheet, filled in with what its
    /// emails say.
    public func addAnyway(_ item: DismissedMerchant, model: any MailImportHost) {
        let logoDomain = resolvedDomain(for: item.merchant)
        open(id: item.id, prefill: listFilled(MailFinderPresentation.prefill(item), merchant: item.merchant, model: model),
             logoDomain: logoDomain, model: model)
    }

    /// The prefill with what Obolo's list knows about the merchant (found by product, name,
    /// website, or unique brand stem), where the scan found nothing. Even when a multi-service
    /// brand (such as Apple or GitHub) has no unique category, its website is still filled so
    /// the Add sheet gets the logo and domain.
    public func listFilled(_ prefill: SubscriptionFormPrefill, merchant: MerchantIdentity, product: String? = nil,
                           model: any MailImportHost) -> SubscriptionFormPrefill {
        let domain = MailFinderPresentation.logoDomain(merchant)
        let service = services.service(forDomain: domain, name: merchant.name, product: product)
        var filled = ServiceCatalog.filling(prefill, from: service, categories: model.importCategories)
        let website = filled.website?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if website.isEmpty, let catalogDomain = services.domain(for: merchant.name, product: product, existingDomain: domain) {
            filled.website = catalogDomain
        }
        return filled
    }

    /// The domain a merchant's logo comes from: when a merchant uniquely maps to a curated
    /// service in Obolo's catalog (e.g. OpenAI / openai.com → ChatGPT / chatgpt.com), prefer
    /// the catalog website so the pre-cached dark-mode-ready service logo is used immediately
    /// even on email-only scans; otherwise use the merchant's own domain or a shared brand root.
    public func resolvedDomain(for merchant: MerchantIdentity, product: String? = nil) -> String? {
        guard !MerchantResolver.isUnknown(merchant) else { return nil }
        let own = MailFinderPresentation.logoDomain(merchant)
        if let catalog = services.service(forDomain: own, name: merchant.name, product: product),
           let catalogDomain = Subscription.normalizedDomain(catalog.website) {
            return catalogDomain
        }
        return own ?? services.domain(for: merchant.name, product: product)
    }

    private func open(id: String, prefill: SubscriptionFormPrefill, logoDomain: String?, model: any MailImportHost) {
        // A demo opens the same sheet, so Add can be looked at as it really works; what the
        // sheet saves stays out of the library (`keepsDemoRow`).
        guard unavailableReason(model) == nil, !(finder.isDemo && model.isImportFormPresented) else { return }
        var prefill = prefill
        if prefill.logoData == nil,
           let domain = logoDomain ?? Subscription.normalizedDomain(prefill.website),
           let logo = logo(for: domain) {
            prefill.logoData = logo.data.logo
            prefill.darkLogoData = logo.data.dark
        }
        model.presentImportAdd(prefill: prefill)
        guard let sheet = model.activeImportSheetID else { return }
        pending = MailFinderPresentation.PendingAdd(candidateID: id, sheetID: sheet)
    }

    /// In a demo, the sheet an Add here opened saves into the demo's own rows, never into
    /// the library. True when the row was kept here: the form then stores nothing.
    public func keepsDemoRow(_ subscription: Subscription, sheetID: UUID) -> Bool {
        guard finder.isDemo, let pending, pending.sheetID == sheetID else { return false }
        demoAdded.append(subscription)
        added[pending.candidateID] = subscription.id
        addedThisVisit.insert(pending.candidateID)
        self.pending = nil
        return true
    }

    /// The sheet `sheetID` stored `subscription`: called by the form as it saves.
    public func sheetSaved(_ subscription: Subscription, sheetID: UUID, model: any MailImportHost) {
        guard case .added(let candidateID, let id) = MailFinderPresentation.outcome(
            of: pending, savedBy: sheetID, saved: subscription.id) else { return }
        pending = nil
        added[candidateID] = id
        addedThisVisit.insert(candidateID)
        kept.save(finder: finder, added: added)
        // The logo already fetched for the suggestion, unless the sheet stored its own.
        if let stored = model.importSubscription(id), stored.icon == .initial,
           let logo = logo(for: stored.effectiveDomain) {
            _ = model.applyImportLogo(logo.data.logo, dark: logo.data.dark, to: id)
        }
    }

    /// The open sheet changed: a pending Add whose sheet closed without a save is dropped.
    public func sheetChanged(to openSheet: UUID?) {
        if MailFinderPresentation.outcome(of: pending, openSheet: openSheet) == .cancelled { pending = nil }
    }

    /// The editor on a stored row: "Open existing…" and "Edit…".
    public func openExisting(_ subscription: Subscription, model: any MailImportHost) {
        guard !finder.isDemo, unavailableReason(model) == nil else { return }
        model.presentImportEdit(subscription.id)
    }

    /// "Override" on an "Already in Obolo" row: opens the Edit sheet for `subscription`
    /// pre-filled with the scan's billing values (price, timeline, cycle, dates, status,
    /// payment method) while keeping the user's custom name, category, notes, reminder,
    /// and non-empty website/icon. Nothing is written until the user clicks Save.
    public func overrideExisting(_ subscription: Subscription, with candidate: SubscriptionCandidate,
                                 model: any MailImportHost) {
        guard !finder.isDemo, unavailableReason(model) == nil else { return }
        let prefill = overridePrefill(for: candidate, existing: subscription, model: model)
        model.presentImportEdit(subscription.id, prefill: prefill)
    }

    public func overridePrefill(for candidate: SubscriptionCandidate, existing: Subscription,
                                model: any MailImportHost) -> SubscriptionFormPrefill {
        var filled = listFilled(MailFinderPresentation.prefill(candidate), merchant: candidate.merchant,
                                product: candidate.product, model: model)
        // Preserve the user's chosen identity fields where already set on the stored subscription.
        filled.name = nil
        if existing.categoryID != nil {
            filled.categoryID = nil
        }
        if let site = existing.website?.trimmingCharacters(in: .whitespacesAndNewlines), !site.isEmpty {
            filled.website = nil
        }
        if existing.manageURL != nil {
            filled.manageURLText = nil
        }
        if existing.icon == .initial, filled.logoData == nil,
           let domain = resolvedDomain(for: candidate.merchant, product: candidate.product)
               ?? Subscription.normalizedDomain(filled.website ?? existing.website),
           let logo = logo(for: domain) {
            filled.logoData = logo.data.logo
            filled.darkLogoData = logo.data.dark
        }
        return filled
    }

    // MARK: In the background

    /// The kept results, the unseen flag and the footer's day. Its store is set at launch.
    public private(set) var kept = ImportKeptResults(store: nil)
    /// The results on screen were read back from disk: the day their scan ended.
    public var storedEnd: Date? { kept.storedEnd }
    /// A scan ended out of sight and Import has not been looked at since: the done chip.
    public var unseen: Bool { kept.unseen }
    @ObservationIgnored private weak var model: (any MailImportHost)?
    /// The finder's phase when last looked at, to see a scan end.
    @ObservationIgnored private var lastPhase: MailFinder.Phase = .connect
    @ObservationIgnored public var dock: (any ImportDockSink)?
    /// Checks whether the main window is currently visible on screen (wired by the app at launch).
    @ObservationIgnored public var isWindowVisible: @MainActor () -> Bool = { false }
    /// Checks whether notifications are currently allowed and delivers/clears end notices (wired by the app).
    @ObservationIgnored public var postNotice: @MainActor (MailFinderPresentation.ScanState, MailFinderPresentation.EndNotice, Bool) -> Void = { _, _, _ in }
    @ObservationIgnored public var clearDeliveredNotice: @MainActor () -> Void = {}

    /// At launch: reads the results kept from the last scan, so Import opens on them, and
    /// starts following the scan for the bottom bar, the Dock and the notification. `store`
    /// is nil in a demo, which never reads or writes it.
    /// `logoStore` keeps the accounts' provider logos; nil in a demo, which fetches none.
    public func begin(model: any MailImportHost, store: ImportResultsStore?, reportsDirectory: URL?,
                      accounts: (any EmailAccountStore)? = nil, resolver: (any EmailDNSResolver)? = nil,
                      logoStore: AccountLogoStore? = nil, serviceLogoDirectory: URL? = nil) {
        self.model = model
        if let accounts, let resolver { setup.replace(store: accounts, resolver: resolver) }
        accountLogos.load(logoStore)
        let serviceStore = serviceLogoDirectory.map { ServiceLogoStore(directory: $0, domains: Set(services.domains)) }
        Task { await serviceLogos.load(serviceStore) }
        kept = ImportKeptResults(store: store, reportsDirectory: reportsDirectory)
        kept.storedAccountName = { [weak setup] name in
            EmailSetupPresentation.storedAccountName(name, saved: setup?.isSaved(name) ?? false)
        }
        added = kept.restore(into: finder)
        lastPhase = finder.phase
        finder.onReadEnded = { [weak self] outcome in self?.scanEnded(outcome) }
        follow()
    }

    /// Calls `finderChanged` after every progress change to keep the Dock badge updated.
    private func follow() {
        withObservationTracking {
            _ = finder.phase
            _ = finder.checked
            _ = finder.readsPlanned
            _ = finder.fileReading
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.finderChanged()
                self?.follow()
            }
        }
    }

    private func finderChanged() {
        let phase = finder.phase
        lastPhase = phase
        serviceLogos.resume()
        if phase == .scanning {
            switch MailFinderPresentation.dockBar(progress(at: Date())) {
            case .bar(let fraction): dock?.show(fraction)
            case .none: dock?.clear()
            }
            return
        }
        dock?.clear()
    }

    /// A scan or file read finished, stopped or failed: its results are stored, left unseen
    /// when Import was not on screen, and announced when the user was not looking at Import.
    private func scanEnded(_ outcome: MailFinder.ReadEnded) {
        dock?.clear()
        if !outcome.files, outcome.ending == .finished || outcome.readCount > 0 {
            setup.markRead(finder.emailAddresses, at: Date())
        }
        let onScreen = importOnScreen
        kept.scanEnded(at: Date(), unseen: MailFinderPresentation.unseenAfterEnd(importOnScreen: onScreen),
                       finder: finder, added: added)
        postEndNotice(ending: outcome.ending, files: outcome.files, importOnScreen: onScreen)
    }

    /// Import appeared, or its window came forward with Import showing: its results are
    /// seen when the user is actually looking at it.
    public func importShown(windowActive: Bool) {
        guard unseen, MailFinderPresentation.seesResults(importShowing: model?.isShowingImport ?? false,
                                                         windowActive: windowActive) else { return }
        kept.seen(finder: finder, added: added)
        clearDeliveredNotice()
    }

    /// The finder's counts, as Import's footer and tick bar read them.
    public func progress(at now: Date) -> MailFinderPresentation.Progress {
        MailFinderPresentation.Progress(
            state: MailFinderPresentation.scanState(finder.phase), total: finder.total, checked: finder.checked,
            inferred: finder.inferred, planned: finder.readsPlanned, remainingSeries: finder.remainingSeries,
            skipped: finder.skipped, elapsed: finder.elapsed(at: now), modelAvailable: finder.modelAvailable,
            step: finder.step, accounts: finder.scanAccounts.count, skippedAccounts: finder.skippedAccounts.count,
            files: finder.filesRead, mail: finder.hasMail, filesReading: finder.fileReading,
            readingNames: finder.fileReadingNames
        )
    }

    /// The header's "found" (the main list) and "to check".
    public func counts(_ model: any MailImportHost) -> (found: Int, toCheck: Int) {
        let library = library(model)
        let main = MailFinderPresentation.groups(finder.candidates, library: library, addedHere: Set(added.values)).main
        let toCheck = MailFinderPresentation.toCheck(main) {
            MailFinderPresentation.addedSubscription(for: $0, added: added, library: library) != nil
        }
        return (main.count, toCheck)
    }

    /// The bottom bar's chip, or nil for its status line.
    public func chip(_ model: any MailImportHost) -> MailFinderPresentation.Chip? {
        let scanning = finder.phase == .scanning
        guard scanning || unseen else { return nil }
        let counts = counts(model)
        let endingPhase = finder.lastReadEnding?.phase ?? finder.phase
        return MailFinderPresentation.chip(scanning ? progress(at: Date()) : nil,
                                           ending: MailFinderPresentation.scanState(endingPhase), found: counts.found,
                                           toCheck: counts.toCheck, unseen: unseen, files: finder.lastReadWasFiles)
    }

    /// Settings › Data's Clear. The kept file and the done chip go; results of a scan that
    /// ended leave memory, with what was added from them (the rows stay in Obolo). A running
    /// scan or sign-in is left alone.
    public func clearKeptResults(removingReports: Bool = true) {
        let ended = StoredImportResults.Ending(finder.phase) != nil || (finder.phase == .connect && finder.hasFileResults)
        guard kept.clear(finder: finder, removingReports: removingReports) else { return }
        guard ended else { return }
        added = [:]
        addedThisVisit = []
        demoAdded = []
        pending = nil
        logos.cancel()
    }

    /// Import is in the main window, and the window is on screen.
    private var importOnScreen: Bool {
        guard let model, model.isShowingImport, !model.hasImportStoreRecovery else { return false }
        return isWindowVisible()
    }

    /// "Email read" ("Files read" after a read of files) when the user is not looking at Import, and only with notifications
    /// already allowed: this never asks for the permission. Clicking it opens Import.
    private func postEndNotice(ending: StoredImportResults.Ending, files: Bool, importOnScreen: Bool) {
        let state = MailFinderPresentation.scanState(ending.phase)
        guard !finder.isDemo, let model else { return }
        let counts = counts(model)
        guard let notice = MailFinderPresentation.endNotice(ending: state, found: counts.found, toCheck: counts.toCheck,
                                                            files: files)
        else { return }
        postNotice(state, notice, importOnScreen)
    }

    /// The demo's done chip (`-finderDemo backgroundDone`).
    public func showDemoUnseen() {
        guard finder.isDemo else { return }
        kept.showDemoUnseen()
    }

    // MARK: Logos

    /// Every merchant website the scan has surfaced: suggestions on screen, then dismissed.
    public func logoRequests(_ model: any MailImportHost, done: Set<String> = []) -> MailFinderPresentation.LogoRequests {
        let library = library(model)
        let groups = MailFinderPresentation.groups(finder.candidates, library: library, addedHere: Set(added.values))
        #if os(macOS)
        // Dismissed merchants have no suggested subscription to illustrate.
        let dismissed: [DismissedMerchant] = []
        #else
        let dismissed = finder.dismissed
        #endif
        return MailFinderPresentation.logoRequests(suggestions: groups.main + groups.inLibrary.map(\.candidate),
                                                   dismissed: dismissed, done: done) { [self] merchant, product in
            self.resolvedDomain(for: merchant, product: product)
        }
    }

    /// The providers of the accounts the results read, in order: the one saved with the
    /// account, else the one its address's domain names in the known table.
    public var sourceProviders: [EmailProvider.ID?] {
        finder.scanAccounts.map { entry in
            let address = entry.account.name
            let saved = setup.accounts.first { $0.id == SavedEmailAccount.id(for: address) }?.providerID
            return MailFinderPresentation.sourceProvider(address: address, saved: saved)
        }
    }

    /// The provider's own public domain whose logo the source row shows (from `accountLogos`),
    /// or nil for the envelope.
    public var sourceLogoDomain: String? {
        MailFinderPresentation.sourceLogoDomain(providers: sourceProviders, files: finder.filesRead, mail: finder.hasMail)
    }

    /// The Gmail account VIEW ↗ opens each email in: the one it was read from, when that is
    /// Gmail. Never in a demo, whose messages are invented.
    public var gmailLinks: MailFinderPresentation.GmailLinks {
        guard !finder.isDemo else { return .none }
        return MailFinderPresentation.gmailLinks(addresses: finder.scanAccounts.map(\.account.name),
                                                 messageAccounts: finder.messageAccounts, saved: setup.accounts)
    }

    /// The source row's tile: the provider's logo once held, else the envelope or the document.
    public var sourceTile: MailFinderPresentation.SourceTile {
        MailFinderPresentation.sourceTile(logoDomain: sourceLogoDomain, held: accountLogos.held, mail: finder.hasMail,
                                          readingFiles: finder.fileReading != nil)
    }

    /// A merchant's logo: the service list's kept one first, else one fetched for the scan.
    public func logo(for domain: String?) -> MailFinderLogos.Logo? {
        serviceLogos.logo(for: domain) ?? logos.logo(for: domain)
    }

    /// The images a result row shows for `domain`.
    public func logoImages(for domain: String?) -> (logo: ImportLogoImage, dark: ImportLogoImage?)? {
        logo(for: domain).map { ($0.image, $0.dark) }
    }

    /// Asks for the logos not fetched, failed or in flight yet. Websites whose logo the
    /// service list already keeps are not asked for.
    public func fetchLogos(_ model: any MailImportHost) {
        guard !finder.isDemo, model.allowsImportLogoRequests else { return }
        let requests = logoRequests(model, done: logos.done.union(serviceLogos.held))
        guard !requests.isEmpty else { return }
        logos.request(requests) { [weak model] domain in
            guard let model, model.allowsImportLogoRequests, !Task.isCancelled else { return nil }
            return await model.fetchImportLogo(for: domain)
        }
    }

    /// The account logos still to fetch: the saved accounts' providers, then the source row's.
    /// `done`: what to leave out (held, or asked for since launch).
    public func accountLogoRequests(done: Set<String>) -> [String] {
        MailFinderPresentation.accountLogoRequests(saved: setup.accounts, source: sourceLogoDomain, done: done,
                                                   isDemo: finder.isDemo)
    }

    /// Asks once for each account logo not on this Mac yet; a found one is kept on disk
    /// while a saved account uses its provider.
    public func fetchAccountLogos(_ model: any MailImportHost) {
        guard model.allowsImportLogoRequests else { return }
        let requests = accountLogoRequests(done: accountLogos.done)
        guard !requests.isEmpty else { return }
        accountLogos.request(requests, keep: { [weak self] in
            MailFinderPresentation.keptLogoDomains(self?.setup.accounts ?? [])
        }) { [weak model] domain in
            guard let model, model.allowsImportLogoRequests else { return nil }
            return await model.fetchImportLogo(for: domain)
        }
    }

    // MARK: Service logos

    /// A mail scan or a file read is under way: the prefetch starts no new fetch meanwhile.
    public var readsNow: Bool { finder.phase == .scanning || finder.phase == .connecting }

    /// The first time Import is shown or a New subscription sheet opens in this launch: the
    /// list's logos not on this Mac yet (or old), two at a time. Never in a demo, and not
    /// before the library is loaded (a later call starts it then).
    public func startServiceLogos(_ model: any MailImportHost) {
        guard !finder.isDemo, model.isImportLibraryLoaded, model.allowsCatalogPrefetch else { return }
        if serviceLogos.started {
            serviceLogos.resume()
            return
        }
        serviceLogos.start(domains: services.domains, paused: { [weak self, weak model] in
            model?.allowsCatalogPrefetch != true || self?.readsNow != false
        }) { [weak model] domain in
            guard let model, model.allowsCatalogPrefetch else { return nil }
            return await model.fetchImportLogo(for: domain)
        }
    }
}
