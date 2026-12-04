import AppKit
import Observation
import OSLog
import OboloCore
import UniformTypeIdentifiers
import UserNotifications

/// Import's state for as long as the app runs: the scan (`MailFinder`), which suggestions
/// were added from it, the Add whose sheet is open, and the logos fetched for suggestions.
/// `AppModel` owns it, so leaving the Import screen neither stops a scan nor loses results.
///
/// Add opens the app's own New subscription sheet over Import, prefilled from the suggestion;
/// nothing is stored until it is saved there. Removing a row happens in Obolo as usual.
@MainActor @Observable
final class MailImport {
    let finder = MailFinder()
    /// The email accounts and their setup. In memory until `begin` hands it the Keychain, so
    /// a demo never reads it.
    let setup = EmailSetup(store: InMemoryEmailAccountStore(), resolver: OfflineDNSResolver())
    /// Start is shown over results kept in memory: New scan with no account saved, or a saved
    /// account to fix. Until Import is left or a scan starts.
    private(set) var showsStart = false
    /// Candidate id → the library row its sheet stored.
    private(set) var added: [String: Subscription.ID] = [:]
    /// Candidates added since Import was last opened. Their rows keep their place in the list
    /// until Import is left, so a row is still where the user clicked it when its sheet closes.
    private(set) var addedThisVisit: Set<String> = []
    /// The Add whose sheet is open, if any.
    @ObservationIgnored private var pending: MailFinderPresentation.PendingAdd?
    /// Where the open Add's row was found, for that sheet's FOUND IN. It travels beside the
    /// prefill (which lives in OboloCore and knows nothing of mail) and is dropped as soon as
    /// its sheet saves, closes or gives way to another.
    private(set) var sheetFoundIn: MailFinderPresentation.SheetFoundIn?
    /// Logos fetched for suggestions before anything is added.
    let logos = MailFinderLogos()
    /// Rows "added" in a demo: kept here, never in the library.
    private(set) var demoAdded: [Subscription] = []

    // MARK: Library

    /// The rows suggestions are matched against: the demo's own in a demo.
    func library(_ model: AppModel) -> [Subscription] {
        finder.isDemo ? MailFinderDemo.library + demoAdded : model.document.subscriptions
    }

    /// Why Add and Open existing are off right now, or nil when they work.
    func unavailableReason(_ model: AppModel) -> String? {
        if finder.isDemo { return nil }
        if !model.isLoaded { return "Your subscriptions are still loading." }
        if model.isFormPresented { return "Finish the open sheet first." }
        return nil
    }

    // MARK: A new scan

    /// What Import shows: Start, the Email account screen, or the scan and its results.
    var page: EmailSetupPresentation.Page {
        EmailSetupPresentation.page(screen: MailFinderPresentation.screen(finder.phase, files: finder.hasFileResults),
                                    showsStart: showsStart, phase: finder.phase, formOpen: setup.form != nil)
    }

    /// Scan, Scan all and New scan: every saved account, together, in one scan. With none
    /// saved, Start; with one whose password is gone, its account screen.
    func startScan() {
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
    func scanAccountScreen() {
        guard let form = setup.form, let account = EmailSetupPresentation.account(form) else { return }
        setup.formError = nil
        beginScan([account], onReady: { [weak self] in
            self?.setup.signedIn(form, account: account, now: Date())
        }, onFailure: { [weak self] failure in
            guard let self, setup.form != nil else { return }
            showsStart = true
            setup.formError = EmailSetupPresentation.errorLine(failure.error, provider: form.provider, port: account.port)
        })
    }

    /// ‹ Import and Change on the account screen: back to Start. A sign-in under way stops.
    func closeAccountScreen() {
        if finder.phase == .connecting { finder.cancel() }
        setup.closeForm()
    }

    /// Settings › Data's Scan email… with no account saved: Import opens on Start.
    func showStart() {
        guard finder.phase != .scanning, finder.phase != .connecting else { return }
        showsStart = true
    }

    /// Import left the window: Start gives way to the results again, and an account screen
    /// that is not signing in forgets what was typed.
    func importHidden() {
        addedThisVisit = []
        guard finder.phase != .connecting else { return }
        showsStart = false
        setup.startError = nil
        setup.closeForm()
    }

    /// Settings › Data's Remove…: the Keychain item, and the address in memory and kept results.
    func removeAccount(_ account: SavedEmailAccount) {
        setup.remove(account)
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
        sheetFoundIn = nil
        logos.cancel()
    }

    // MARK: Files

    /// Choose files… and Add files…: not while email or files are being read, or in a demo.
    var canChooseFiles: Bool {
        !finder.isDemo && finder.phase != .scanning && finder.phase != .connecting
    }

    /// Why Choose files… is off right now, or nil when it works.
    var chooseFilesUnavailableReason: String? {
        canChooseFiles ? nil : MailFinderPresentation.filesUnavailable
    }

    /// The file picker: PDF invoices and receipts, several at once. `beforeRead` runs after
    /// files are chosen and before reading starts (so callers can present Import first).
    @discardableResult
    func chooseFiles(beforeRead: () -> Void = {}) -> Bool {
        guard canChooseFiles else { return false }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = true
        panel.prompt = "Read"
        panel.message = "Choose PDF invoices and receipts. Obolo reads them on this Mac."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return false }
        beforeRead()
        readFiles(panel.urls)
        return true
    }

    /// Reads `urls` into the results: what was added stays; the done chip waits for the end.
    func readFiles(_ urls: [URL]) {
        guard canChooseFiles, !urls.isEmpty else { return }
        kept.scanStarted()
        finder.readFiles(urls)
    }

    // MARK: Adding

    /// Marks a candidate as already added in the demo without opening the modal sheet.
    func markDemoAdded(_ candidate: SubscriptionCandidate) {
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
    func add(_ candidate: SubscriptionCandidate, model: AppModel) {
        open(id: candidate.id, prefill: MailFinderPresentation.prefill(candidate),
             foundIn: MailFinderPresentation.foundIn(candidate, now: Date()), model: model)
    }

    /// "Add anyway" on a merchant the scan left out: the same sheet, filled in with what its
    /// emails say.
    func addAnyway(_ item: DismissedMerchant, model: AppModel) {
        open(id: item.id, prefill: MailFinderPresentation.prefill(item),
             foundIn: MailFinderPresentation.foundIn(item, now: Date()), model: model)
    }

    private func open(id: String, prefill: SubscriptionFormPrefill, foundIn: MailFinderPresentation.FoundIn?,
                      model: AppModel) {
        // A demo opens the same sheet, so Add can be looked at as it really works; what the
        // sheet saves stays out of the library (`keepsDemoRow`).
        guard unavailableReason(model) == nil, !(finder.isDemo && model.isFormPresented) else { return }
        model.presentAdd(prefill: prefill)
        guard let sheet = model.activeSheet?.id else { return }
        pending = MailFinderPresentation.PendingAdd(candidateID: id, sheetID: sheet)
        sheetFoundIn = foundIn.map { MailFinderPresentation.SheetFoundIn(sheetID: sheet, foundIn: $0) }
    }

    /// FOUND IN for the New subscription sheet `sheetID`: only the sheet an Add here opened.
    func foundIn(forSheet sheetID: UUID) -> MailFinderPresentation.FoundIn? {
        MailFinderPresentation.foundIn(sheetFoundIn, forSheet: sheetID)
    }

    /// In a demo, the sheet an Add here opened saves into the demo's own rows, never into
    /// the library. True when the row was kept here: the form then stores nothing.
    func keepsDemoRow(_ subscription: Subscription, sheetID: UUID) -> Bool {
        guard finder.isDemo, let pending, pending.sheetID == sheetID else { return false }
        demoAdded.append(subscription)
        added[pending.candidateID] = subscription.id
        addedThisVisit.insert(pending.candidateID)
        self.pending = nil
        sheetFoundIn = nil
        return true
    }

    /// The sheet `sheetID` stored `subscription`: called by the form as it saves.
    func sheetSaved(_ subscription: Subscription, sheetID: UUID, model: AppModel) {
        guard case .added(let candidateID, let id) = MailFinderPresentation.outcome(
            of: pending, savedBy: sheetID, saved: subscription.id) else { return }
        pending = nil
        sheetFoundIn = nil
        added[candidateID] = id
        addedThisVisit.insert(candidateID)
        kept.save(finder: finder, added: added)
        // The logo already fetched for the suggestion, unless the sheet stored its own.
        if let stored = model.subscription(id), stored.icon == .initial,
           let logo = logos.logo(for: stored.effectiveDomain) {
            _ = model.applyLogo(logo.data.logo, dark: logo.data.dark, to: id)
        }
    }

    /// The open sheet changed: a pending Add whose sheet closed without a save is dropped.
    func sheetChanged(to openSheet: UUID?) {
        if MailFinderPresentation.outcome(of: pending, openSheet: openSheet) == .cancelled { pending = nil }
        let keptFoundIn = MailFinderPresentation.kept(sheetFoundIn, openSheet: openSheet)
        if keptFoundIn != sheetFoundIn { sheetFoundIn = keptFoundIn }
    }

    /// The editor on a stored row: "Open existing…" and "Edit…".
    func openExisting(_ subscription: Subscription, model: AppModel) {
        guard !finder.isDemo, unavailableReason(model) == nil else { return }
        model.presentEdit(subscription.id)
    }

    // MARK: In the background

    /// The kept results, the unseen flag and the footer's day. Its store is set at launch.
    private(set) var kept = ImportKeptResults(store: nil)
    /// The results on screen were read back from disk: the day their scan ended.
    var storedEnd: Date? { kept.storedEnd }
    /// A scan ended out of sight and Import has not been looked at since: the done chip.
    var unseen: Bool { kept.unseen }
    @ObservationIgnored private weak var model: AppModel?
    /// The finder's phase when last looked at, to see a scan end.
    @ObservationIgnored private var lastPhase: MailFinder.Phase = .connect
    @ObservationIgnored private let dock = ImportDockProgress()

    /// At launch: reads the results kept from the last scan, so Import opens on them, and
    /// starts following the scan for the bottom bar, the Dock and the notification. `store`
    /// is nil in a demo, which never reads or writes it.
    func begin(model: AppModel, store: ImportResultsStore?, reportsDirectory: URL?,
               accounts: (any EmailAccountStore)? = nil, resolver: (any EmailDNSResolver)? = nil) {
        self.model = model
        if let accounts, let resolver { setup.replace(store: accounts, resolver: resolver) }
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
        if phase == .scanning {
            dock.show(MailFinderPresentation.fraction(progress(at: Date())))
            return
        }
        dock.clear()
    }

    /// A scan or file read finished, stopped or failed: its results are stored, left unseen
    /// when Import was not on screen, and announced when the user was not looking at Import.
    private func scanEnded(_ outcome: MailFinder.ReadEnded) {
        dock.clear()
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
    func importShown(windowActive: Bool) {
        guard unseen, MailFinderPresentation.seesResults(importShowing: model?.isShowingImport ?? false,
                                                         windowActive: windowActive) else { return }
        kept.seen(finder: finder, added: added)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [MailFinderPresentation.endNoticeKey])
    }

    /// The finder's counts, as Import's footer and tick bar read them.
    func progress(at now: Date) -> MailFinderPresentation.Progress {
        MailFinderPresentation.Progress(
            state: MailFinderResultsView.state(finder.phase), total: finder.total, checked: finder.checked,
            inferred: finder.inferred, planned: finder.readsPlanned, remainingSeries: finder.remainingSeries,
            skipped: finder.skipped, elapsed: finder.elapsed(at: now), modelAvailable: finder.modelAvailable,
            step: finder.step, accounts: finder.scanAccounts.count, skippedAccounts: finder.skippedAccounts.count,
            files: finder.filesRead, mail: finder.hasMail, filesReading: finder.fileReading
        )
    }

    /// The header's "found" (the main list) and "to check".
    func counts(_ model: AppModel) -> (found: Int, toCheck: Int) {
        let library = library(model)
        let main = MailFinderPresentation.groups(finder.candidates, library: library, addedHere: Set(added.values)).main
        let toCheck = MailFinderPresentation.toCheck(main) {
            MailFinderPresentation.addedSubscription(for: $0, added: added, library: library) != nil
        }
        return (main.count, toCheck)
    }

    /// The bottom bar's chip, or nil for its status line.
    func chip(_ model: AppModel) -> MailFinderPresentation.Chip? {
        let scanning = finder.phase == .scanning
        guard scanning || unseen else { return nil }
        let counts = counts(model)
        let endingPhase = finder.lastReadEnding?.phase ?? finder.phase
        return MailFinderPresentation.chip(scanning ? progress(at: Date()) : nil,
                                           ending: MailFinderResultsView.state(endingPhase), found: counts.found,
                                           toCheck: counts.toCheck, unseen: unseen, files: finder.lastReadWasFiles)
    }

    /// Settings › Data's Clear. The kept file and the done chip go; results of a scan that
    /// ended leave memory, with what was added from them (the rows stay in Obolo). A running
    /// scan or sign-in is left alone.
    func clearKeptResults() {
        let ended = StoredImportResults.Ending(finder.phase) != nil || (finder.phase == .connect && finder.hasFileResults)
        guard kept.clear(finder: finder) else { return }
        guard ended else { return }
        added = [:]
        addedThisVisit = []
        demoAdded = []
        pending = nil
        sheetFoundIn = nil
        logos.cancel()
    }

    /// Import is in the main window, and the window is on screen.
    private var importOnScreen: Bool {
        guard let model, model.isShowingImport, model.storeRecovery == nil,
              let window = NSApp.windows.first(where: { $0.identifier == MainWindowIdentityView.identifier }) else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    /// "Email read" ("Files read" after a read of files) when the user is not looking at Import, and only with notifications
    /// already allowed: this never asks for the permission. Clicking it opens Import.
    private func postEndNotice(ending: StoredImportResults.Ending, files: Bool, importOnScreen: Bool) {
        let state = MailFinderResultsView.state(ending.phase)
        guard !finder.isDemo, let model else { return }
        let counts = counts(model)
        guard let notice = MailFinderPresentation.endNotice(ending: state, found: counts.found, toCheck: counts.toCheck,
                                                            files: files)
        else { return }
        let appActive = NSApp.isActive
        Task {
            let allowed = NotificationScheduler.allowsNotifications(await NotificationScheduler.authorizationStatus())
            guard MailFinderPresentation.endNoticeDue(ending: state, isDemo: false, importOnScreen: importOnScreen,
                                                      appActive: appActive,
                                                      notificationsAllowed: allowed) else { return }
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.userInfo = [MailFinderPresentation.endNoticeKey: true]
            let request = UNNotificationRequest(identifier: MailFinderPresentation.endNoticeKey, content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    /// The demo's done chip (`-finderDemo backgroundDone`).
    func showDemoUnseen() {
        guard finder.isDemo else { return }
        kept.showDemoUnseen()
    }

    // MARK: Logos

    /// Every merchant website the scan has surfaced: suggestions on screen, then dismissed.
    func logoRequests(_ model: AppModel, done: Set<String> = []) -> MailFinderPresentation.LogoRequests {
        let library = library(model)
        let groups = MailFinderPresentation.groups(finder.candidates, library: library, addedHere: Set(added.values))
        return MailFinderPresentation.logoRequests(suggestions: groups.main + groups.inLibrary.map(\.candidate),
                                                   dismissed: finder.dismissed, done: done)
    }

    /// Asks for the logos not fetched, failed or in flight yet.
    func fetchLogos(_ model: AppModel) {
        guard !finder.isDemo else { return }
        let requests = logoRequests(model, done: logos.done)
        guard !requests.isEmpty else { return }
        logos.request(requests) { [model] domain in await model.fetchLogoData(domain: domain) }
    }
}
