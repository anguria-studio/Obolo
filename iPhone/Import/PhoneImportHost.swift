import Foundation
import OboloCore
import OboloImport
import Observation

/// A CSV that was picked, read whole: its place in the system's files is let go at once.
struct ImportFile: Hashable {
    let id = UUID()
    let name: String
    let data: Data

    static func == (lhs: ImportFile, rhs: ImportFile) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Presentation state for the iPhone Import sheet and any Add/Edit/Detail sheet opened from it.
/// Kept UIKit-free so `OboloiPhoneTests` can exercise the full `MailImportHost` flow on macOS.
@MainActor
@Observable
final class PhoneImportRouter {
    /// A sheet presented on top of Import (prefilled Add, Override Edit, or existing Detail).
    struct Modal: Identifiable {
        enum Kind {
            case add(SubscriptionFormPrefill)
            case edit(Subscription, SubscriptionFormPrefill?)
            case detail(Subscription.ID)
        }

        let id: UUID
        let kind: Kind

        init(id: UUID = UUID(), kind: Kind) {
            self.id = id
            self.kind = kind
        }
    }

    var isPresented = false
    var modal: Modal?
    /// Review subscription lists one at a time before scanning the rest of a mixed selection.
    var pendingCSVs: [URL] = []
    var pendingSharedURLs: [URL] = []
    var csvFile: ImportFile?
    var csvError: String?
    var viewedEmptyResults = false
    /// Candidate just saved from the nested Add sheet, played once the Add sheet dismisses.
    var pendingAddedCandidateID: String?
    /// Active candidate ID currently playing the Added flash + spring animation on Results/Reading.
    var celebratingCandidateID: String?
    /// Incremented whenever an Import add completes so the summary count bump retriggers cleanly.
    var addedBumpTick = 0
    /// Subscriptions added during this Import visit, handed to Home when Import closes.
    var addedSubscriptionIDs: [Subscription.ID] = []

    var activeFormSheetID: UUID? {
        guard let modal else { return nil }
        switch modal.kind {
        case .add, .edit: return modal.id
        case .detail: return nil
        }
    }

    var isFormPresented: Bool { activeFormSheetID != nil }

    func presentImport() {
        isPresented = true
    }

    func presentAdd(prefill: SubscriptionFormPrefill) {
        modal = Modal(kind: .add(prefill))
    }

    func presentEdit(_ subscription: Subscription, prefill: SubscriptionFormPrefill?) {
        modal = Modal(kind: .edit(subscription, prefill))
    }

    func presentDetail(_ id: Subscription.ID) {
        modal = Modal(kind: .detail(id))
    }

    func dismissModal() {
        modal = nil
    }

    func recordAdded(candidateID: String?, subscriptionID: Subscription.ID) {
        pendingAddedCandidateID = candidateID
        if !addedSubscriptionIDs.contains(subscriptionID) {
            addedSubscriptionIDs.append(subscriptionID)
        }
    }

    /// Triggers the row flash / badge spring / count bump once the nested Add sheet has dismissed.
    func triggerPendingAddedFeedback() -> Bool {
        guard let candidateID = pendingAddedCandidateID else { return false }
        pendingAddedCandidateID = nil
        celebratingCandidateID = candidateID
        addedBumpTick += 1
        return true
    }

    /// Consumes all subscriptions added during this Import visit when Import closes back to Home.
    func takeAddedSubscriptionIDs() -> [Subscription.ID] {
        defer { addedSubscriptionIDs.removeAll() }
        return addedSubscriptionIDs
    }
}

/// Phone-consistent currency formatting for Import rows ("11,99 €", never "€11,99"),
/// matching `PhoneMoney` across the rest of `OboloiPhone`.
enum PhoneImportMoney {
    static func price(_ candidate: SubscriptionCandidate, locale: Locale = .current) -> MailFinderPresentation.PriceText {
        var base = MailFinderPresentation.price(candidate, locale: locale)
        guard let amount = candidate.price, let currency = candidate.currency else { return base }
        base.amount = PhoneMoney.amount(amount, currency: currency, locale: locale)
        return base
    }

    static func dismissedPrice(_ item: DismissedMerchant, locale: Locale = .current) -> MailFinderPresentation.PriceText {
        var base = MailFinderPresentation.dismissedPrice(item, locale: locale)
        let charges = item.evidence.filter { $0.kind == .charge && $0.amount != nil && $0.currency != nil }
        guard let currency = charges.max(by: { $0.date < $1.date })?.currency else { return base }
        let amounts = charges.filter { $0.currency == currency }.compactMap(\.amount)
        guard let low = amounts.min(), let high = amounts.max() else { return base }
        let lowText = PhoneMoney.amount(low, currency: currency, locale: locale)
        base.amount = low == high
            ? lowText
            : MailFinderPresentation.range(lowText, PhoneMoney.amount(high, currency: currency, locale: locale))
        return base
    }
}

/// Compact two-line copy for the iPhone Results summary card (Screens 71 & 76), keeping
/// title and caption single-line beside the "New scan" pill.
enum PhoneImportSummary {
    static func title(hasMail: Bool, filesRead: Int) -> String {
        switch (hasMail, filesRead > 0) {
        case (true, true): "Email and files"
        case (true, false): "Email"
        case (false, true): "Files"
        case (false, false): "Import"
        }
    }

    static func durationText(elapsed: TimeInterval) -> String? {
        guard elapsed >= 1 else { return nil }
        return MailFinderPresentation.duration(elapsed)
    }

    /// On devices without Apple Intelligence (files/screenshots only), "New scan" would only
    /// repeat the pickers already in the bottom "Add files…" bar, so omit the summary card.
    static func showsSummaryCard(modelAvailable: Bool, hasMail: Bool) -> Bool {
        modelAvailable || hasMail
    }
}

/// Live title, subtitle, and `NSProgress` counts fed to iOS 26's `BGContinuedProcessingTask`
/// system Live Activity (Lock Screen + Dynamic Island) while an Import scan or file read runs.
struct PhoneImportLiveSnapshot: Equatable, Sendable {
    static let taskPrefix = "studio.anguria.obolo.iphone.import-scan."
    static let totalUnits: Int64 = 1000

    let title: String
    let subtitle: String
    let completedUnits: Int64
    let totalUnits: Int64

    /// Builds a live progress snapshot from the current scan state, keeping `completedUnits`
    /// monotonically non-decreasing within a session so iOS never flags the task as stalled.
    static func make(
        progress: MailFinderPresentation.Progress,
        found: Int,
        previousCompleted: Int64 = 0
    ) -> PhoneImportLiveSnapshot {
        let title: String
        let subtitle: String

        if let reading = progress.filesReading {
            title = reading.total <= 1 ? "Reading file" : "Reading files"
            let foundSuffix = found > 0 ? " · \(found) found" : ""
            if reading.total <= 1 {
                if let name = progress.readingNames.first, !name.isEmpty {
                    subtitle = "\(name)\(foundSuffix)"
                } else {
                    subtitle = found > 0 ? "\(found) found" : "Looking for subscriptions"
                }
            } else {
                let done = min(reading.done, reading.total)
                subtitle = "\(done) of \(reading.total) files\(foundSuffix)"
            }
        } else if progress.mail {
            title = "Reading email"
            let foundSuffix = found > 0 ? " · \(found) found" : ""
            if progress.planned > 0 {
                let checked = min(progress.checked, progress.planned)
                subtitle = "\(checked) of \(progress.planned) messages\(foundSuffix)"
            } else {
                let stepLabel: String
                switch progress.step {
                case .listing:
                    stepLabel = "Searching inbox"
                case .headers(let done, let total):
                    stepLabel = total > 0 ? "Checking \(min(done, total)) of \(total) headers" : "Checking headers"
                case .reading:
                    stepLabel = "Reading messages"
                case .lookingBack:
                    stepLabel = "Checking billing history"
                case .completing:
                    stepLabel = "Finishing up"
                }
                subtitle = "\(stepLabel)\(foundSuffix)"
            }
        } else {
            title = "Importing"
            subtitle = found > 0 ? "\(found) found" : "Looking for subscriptions"
        }

        let rawUnits: Int64
        switch MailFinderPresentation.dockBar(progress) {
        case .bar(let fraction?):
            let clamped = min(0.99, max(0.01, fraction))
            rawUnits = Int64((clamped * Double(totalUnits)).rounded())
        case .bar(nil), .none:
            // Advance gently during indeterminate phases (header search / single-file OCR) so
            // iOS's continued-processing watchdog sees active forward progress.
            let cap: Int64 = progress.filesReading != nil ? 250 : 150
            let stepped = Int64(max(0, progress.elapsed) * 5)
            rawUnits = min(cap, max(10, stepped))
        }

        let monotonic = min(totalUnits - 1, max(previousCompleted, rawUnits))
        return PhoneImportLiveSnapshot(
            title: title,
            subtitle: subtitle,
            completedUnits: monotonic,
            totalUnits: totalUnits
        )
    }

    static func completed(found: Int) -> PhoneImportLiveSnapshot {
        let subtitle = found > 0
            ? "\(found) \(found == 1 ? "subscription" : "subscriptions") found"
            : "Finished reading"
        return PhoneImportLiveSnapshot(
            title: "Import finished",
            subtitle: subtitle,
            completedUnits: totalUnits,
            totalUnits: totalUnits
        )
    }

    static func uniqueTaskIdentifier(uuid: UUID = UUID()) -> String {
        "\(taskPrefix)\(uuid.uuidString)"
    }
}

/// Third-party open-source licenses bundled in the iPhone app.
struct PhoneLicense: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let text: String

    static func bundled(in bundle: Bundle = .main) -> [PhoneLicense] {
        guard let url = bundle.url(forResource: "SwiftNIO-IMAP", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return [
            PhoneLicense(
                id: "swift-nio-imap",
                name: "SwiftNIO IMAP",
                subtitle: "Apache License 2.0",
                text: text.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        ]
    }
}

/// Bridges `PhoneLibrary` to `OboloImport.MailImportHost`.
extension PhoneLibrary: MailImportHost {
    var importLibrary: [Subscription] { document.subscriptions }
    var importBaseCurrency: String { document.settings.baseCurrency }
    var importCategories: [OboloCore.Category] { document.categories }
    var isImportLibraryLoaded: Bool { isLoaded && loadError == nil }
    var isImportFormPresented: Bool { importRouter.isFormPresented }
    var activeImportSheetID: UUID? { importRouter.activeFormSheetID }
    var isShowingImport: Bool { importRouter.isPresented }
    var hasImportStoreRecovery: Bool { loadError != nil }

    func presentImportAdd(prefill: SubscriptionFormPrefill) {
        importRouter.presentAdd(prefill: prefill)
    }

    func presentImportEdit(_ id: Subscription.ID) {
        guard subscription(id) != nil else { return }
        importRouter.presentDetail(id)
    }

    func presentImportEdit(_ id: Subscription.ID, prefill: SubscriptionFormPrefill?) {
        guard let existing = subscription(id) else { return }
        if let prefill {
            importRouter.presentEdit(existing, prefill: prefill)
        } else {
            importRouter.presentDetail(id)
        }
    }

    func importSubscription(_ id: Subscription.ID) -> Subscription? {
        subscription(id)
    }

    @discardableResult
    func applyImportLogo(_ data: Data, dark: Data?, to id: Subscription.ID) -> Bool {
        guard let existing = subscription(id), FormLogo.takesLogo(existing.icon),
              let domain = Subscription.normalizedDomain(existing.website)
        else { return false }
        let found = FormLogo.Found(domain: domain, logo: data, dark: dark)
        Task { await applyLogo(found, to: id) }
        return true
    }

    var allowsCatalogPrefetch: Bool { canFetchLogos }
    var allowsImportLogoRequests: Bool { canFetchLogos }

    func fetchImportLogo(for domain: String) async -> MailFinderLogoData? {
        guard canFetchLogos else { return nil }
        // Privacy invariant on iPhone: never query Google favicon fallback.
        let answer = await logoFetcher.fetchWithDarkVariant(domain: domain, allowGoogleFallback: false)
        guard let logo = answer.logo, PhoneLogoPixels.png(logo) != nil else { return nil }
        return MailFinderLogoData(logo: logo, dark: answer.dark)
    }

    /// Starts `MailImport` with persistent stores (or in-memory test doubles).
    func beginMailImport(
        store: ImportResultsStore? = nil,
        reportsDirectory: URL? = nil,
        accounts: (any EmailAccountStore)? = nil,
        resolver: (any EmailDNSResolver)? = nil,
        logoStore: AccountLogoStore? = nil,
        serviceLogoDirectory: URL? = nil
    ) {
        mailImport.begin(
            model: self,
            store: store,
            reportsDirectory: reportsDirectory,
            accounts: accounts,
            resolver: resolver,
            logoStore: logoStore,
            serviceLogoDirectory: serviceLogoDirectory
        )
        if mailImport.storedEnd != nil { resetSeenEmptyResults() }
    }

    /// Production configuration for `MailImport`, writing kept results and logo caches to
    /// Application Support and credentials to the iOS Keychain.
    func beginStandardMailImport() {
        let importStore = (try? ImportResultsStore.defaultDirectory()).map(ImportResultsStore.init(directory:))
        let reportsDir = importStore == nil ? nil : (try? MailScanReport.defaultDirectory())
        let accountLogoStore = (try? AccountLogoStore.defaultDirectory()).map(AccountLogoStore.init(directory:))
        let serviceLogoDir = try? ServiceLogoStore.defaultDirectory()
        beginMailImport(
            store: importStore,
            reportsDirectory: reportsDir,
            accounts: KeychainEmailAccountStore(),
            resolver: SystemDNSResolver(),
            logoStore: accountLogoStore,
            serviceLogoDirectory: serviceLogoDir
        )
    }

    /// Draft for a brand-new subscription, optionally seeded from an Import suggestion.
    func newDraft(prefill: SubscriptionFormPrefill?) -> SubscriptionDraft {
        let today = now()
        var subscription = Subscription(
            name: "",
            tint: Tint.roundRobin(document.subscriptions.count),
            categoryID: document.fallbackCategoryID,
            price: 0,
            currency: document.settings.baseCurrency,
            cycle: .monthly,
            createdAt: DocumentStore.storedDate(today)
        )
        subscription.icon = .initial
        return SubscriptionDraft(subscription, isNew: true, prefill: prefill, calendar: calendar)
    }

    /// Draft for editing an existing subscription, optionally applying Import override values.
    func editDraft(_ subscription: Subscription, prefill: SubscriptionFormPrefill?) -> SubscriptionDraft {
        SubscriptionDraft(subscription, isNew: false, prefill: prefill, calendar: calendar, now: now())
    }

    /// Routes both Files picker selections and files opened directly in Obolo.
    func handleSharedImportURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        for url in urls {
            if ImportDrop.file(at: url, sniff: true).isBackup == true {
                importRouter.pendingCSVs.append(url)
            } else {
                importRouter.pendingSharedURLs.append(url)
            }
        }
        importRouter.presentImport()
        drainPendingImportFiles()
    }

    func subscriptionFile(at url: URL) throws -> ImportFile {
        let file = ImportFile(name: url.lastPathComponent, data: try Data(contentsOf: url))
        guard try !previewImport(file.data, named: file.name).isEmpty else { throw CSVImportError.empty }
        return file
    }

    func drainPendingImportFiles() {
        let router = importRouter
        guard isImportLibraryLoaded, mailImport.canChooseFiles,
              router.modal == nil, router.csvFile == nil, router.csvError == nil else { return }
        if !router.pendingCSVs.isEmpty {
            let url = router.pendingCSVs.removeFirst()
            do {
                router.csvFile = try subscriptionFile(at: url)
            } catch {
                router.csvError = "Obolo cannot import “\(url.lastPathComponent)”. \(error.localizedDescription)"
            }
        } else if !router.pendingSharedURLs.isEmpty {
            let urls = router.pendingSharedURLs
            router.pendingSharedURLs = []
            mailImport.readFiles(urls)
        }
    }

    func importResultsViewed() {
        mailImport.importShown(windowActive: true)
        let finder = mailImport.finder
        importRouter.viewedEmptyResults = finder.candidates.isEmpty && finder.dismissed.isEmpty
    }

    func importClosed() {
        let router = importRouter
        router.isPresented = false
        router.csvFile = nil
        router.csvError = nil
        if !mailImport.readsNow {
            router.pendingCSVs = []
            router.pendingSharedURLs = []
        }
        if router.viewedEmptyResults { resetSeenEmptyResults() }
        router.viewedEmptyResults = false
        mailImport.importHidden()
    }

    /// Keep background results until seen, including rows in Already added and Not subscriptions.
    private func resetSeenEmptyResults() {
        let finder = mailImport.finder
        guard !mailImport.unseen, !finder.isDemo, !mailImport.readsNow,
              finder.candidates.isEmpty, finder.dismissed.isEmpty else { return }
        mailImport.clearKeptResults(removingReports: false)
    }

    /// Summary line for Settings › Import & export ("Last read 7 Dec · 4 still to add.").
    func importSummaryLine(locale: Locale = .current) -> String? {
        let finder = mailImport.finder
        if finder.phase == .scanning {
            return finder.fileReading != nil ? "Reading files…" : "Reading email…"
        }
        let hasResults = finder.hasMail || finder.hasFileResults || !finder.candidates.isEmpty || !finder.dismissed.isEmpty
        guard hasResults else { return nil }
        let library = mailImport.library(self)
        let groups = MailFinderPresentation.groups(
            finder.candidates, library: library, addedHere: Set(mailImport.added.values)
        )
        let remaining = groups.main.filter {
            MailFinderPresentation.addedSubscription(for: $0, added: mailImport.added, library: library) == nil
        }.count
        var parts: [String] = []
        if let end = mailImport.storedEnd ?? finder.scanAccounts.compactMap({ _ in mailImport.setup.accounts.compactMap(\.lastRead).max() }).first {
            parts.append("Last read \(MailFinderPresentation.readDay(end, now: now(), locale: locale))")
        }
        if remaining > 0 {
            parts.append("\(remaining) still to add")
        } else if !groups.main.isEmpty {
            parts.append("All added")
        } else {
            parts.append("Nothing new found")
        }
        return parts.joined(separator: " · ") + "."
    }
}
