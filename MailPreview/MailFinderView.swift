import SwiftUI
import OboloCore

/// The Find subscriptions window: connect a mailbox, watch the scan, add what it found.
///
/// `MailFinder` runs the scan; `MailFinderPresentation` decides every text and action;
/// this view keeps what belongs to the window: which rows were added from it and the logos
/// fetched for its suggestions. Add opens the app's own add dialog in the main window,
/// prefilled from the suggestion; nothing is stored until it is confirmed there.
struct MailFinderView: View {
    let model: AppModel
    @State private var finder = MailFinder()
    /// Candidate id → the library row its add dialog stored.
    @State private var added: [String: Subscription.ID] = [:]
    /// The add dialog opened from this window and not closed yet.
    @State private var pending: MailFinderPresentation.PendingAdd?
    /// Logos fetched for suggestions before anything is added.
    @State private var logos = MailFinderLogos()
    /// Rows "added" in a demo: kept here, never in the library.
    @State private var demoAdded: [Subscription] = []
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        content
            .frame(minWidth: 560, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity, alignment: .top)
            .background(DS.Palette.bg100)
            .onAppear {
                if let demo = MailFinderDemo.requested {
                    MailFinderDemo.start(demo, in: finder)
                } else {
                    finder.refreshReportFolder()
                }
            }
            .onDisappear {
                logos.cancel()
                finder.disconnect()
            }
            .onChange(of: finder.phase) { _, phase in
                if phase == .connect || phase == .gmailReady || phase == .choose {
                    added = [:]
                    demoAdded = []
                    logos.cancel()
                }
            }
            // As soon as the scan surfaces a merchant's website, suggested or dismissed.
            .onChange(of: surfacedLogos, initial: true) { _, _ in fetchLogos() }
            // The add dialog closed: link the row it stored, if it stored one.
            .onChange(of: model.activeSheet?.id) { _, _ in resolvePendingAdd() }
    }

    @ViewBuilder
    private var content: some View {
        switch finder.phase {
        case .connect, .connecting, .authorizingGmail, .gmailReady, .choose:
            MailFinderConnectView(finder: finder)
        case .scanning, .finished, .stopped, .incomplete:
            MailFinderResultsView(
                finder: finder, library: library, added: added, unavailableReason: unavailableReason,
                logo: { logos.images(for: MailFinderPresentation.logoDomain($0)) },
                actions: MailFinderActions(add: add, openExisting: openExisting)
            )
        }
    }

    // MARK: Library

    /// The rows suggestions are matched against: the demo's own in a demo.
    private var library: [Subscription] {
        finder.isDemo ? MailFinderDemo.library + demoAdded : model.document.subscriptions
    }

    /// Why Add and Open existing are off right now, or nil when they work.
    private var unavailableReason: String? {
        if finder.isDemo { return nil }
        if !model.isLoaded { return "Your subscriptions are still loading." }
        if model.isFormPresented { return "Finish the dialog open in the main window first." }
        return nil
    }

    // MARK: Adding

    /// Opens the add dialog in the main window with the ledger's prefill, as the suggestion
    /// is right now. A demo marks the row added without opening anything.
    private func add(_ candidate: SubscriptionCandidate) {
        if finder.isDemo {
            let row = Subscription(name: MailFinderPresentation.title(candidate).name, categoryID: UUID(),
                                   price: candidate.price ?? 0, currency: candidate.currency ?? "EUR",
                                   cycle: candidate.cycle ?? .monthly)
            demoAdded.append(row)
            added[candidate.id] = row.id
            return
        }
        guard unavailableReason == nil else { return }
        let before = Set(model.document.subscriptions.map(\.id))
        MainWindowPresenter.present { openWindow(id: OboloWindow.main) }
        model.presentAdd(prefill: candidate.prefill)
        guard let sheet = model.activeSheet?.id else { return }
        pending = MailFinderPresentation.PendingAdd(candidateID: candidate.id, sheetID: sheet, libraryBefore: before)
    }

    private func resolvePendingAdd() {
        guard let request = pending, model.activeSheet?.id != request.sheetID else { return }
        pending = nil
        guard let id = MailFinderPresentation.addedByDialog(
            request, openSheet: model.activeSheet?.id,
            library: model.document.subscriptions.map(\.id), selected: model.selectedID
        ) else { return }
        added[request.candidateID] = id
        // The logo already fetched for the suggestion, unless the dialog stored its own.
        if let stored = model.subscription(id), stored.icon == .initial,
           let logo = logos.logo(for: stored.effectiveDomain) {
            _ = model.applyLogo(logo.data.logo, dark: logo.data.dark, to: id)
        }
    }

    /// The editor on a stored row: "Open existing…" and "Edit…".
    private func openExisting(_ subscription: Subscription) {
        guard !finder.isDemo, unavailableReason == nil else { return }
        MainWindowPresenter.present { openWindow(id: OboloWindow.main) }
        model.presentEdit(subscription.id)
    }

    // MARK: Logos

    /// Every merchant website the scan has surfaced: suggestions on screen, then dismissed.
    private func logoRequests(done: Set<String> = []) -> MailFinderPresentation.LogoRequests {
        let groups = MailFinderPresentation.groups(finder.candidates, library: library, addedHere: Set(added.values))
        return MailFinderPresentation.logoRequests(suggestions: groups.main + groups.inLibrary.map(\.candidate),
                                                   dismissed: finder.dismissed, done: done)
    }

    private var surfacedLogos: MailFinderPresentation.LogoRequests { logoRequests() }

    /// Asks for the logos not fetched, failed or in flight yet.
    private func fetchLogos() {
        guard !finder.isDemo else { return }
        let requests = logoRequests(done: logos.done)
        guard !requests.isEmpty else { return }
        logos.request(requests) { [model] domain in await model.fetchLogoData(domain: domain) }
    }
}
