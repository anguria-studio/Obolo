import OboloCore
import OboloImport
import SwiftUI
import UIKit
import UserNotifications

/// The app's shell: the native Liquid Glass tab bar with Home, Calendar and All, and
/// the + beside it as the bar's trailing circle, opening the editor for a new
/// subscription.
///
/// The + is a tab in the bar's prominent role (the search role on iOS 26), which the
/// system draws as its own glass circle at the bar's trailing end. It never becomes
/// the selected tab: picking it opens the editor and the bar stays where it was.
struct RootView: View {
    let model: Library
    let reminders: Reminders

    enum Section: Hashable, CaseIterable {
        case home, calendar, all
        /// The + circle: not a place, an action.
        case add
    }

    @State private var section: Section = .home
    @State private var sheet: Sheet?
    @State private var activeSheetIsImport = false
    /// A binding can clear before the presentation has left the screen.
    @State private var isDismissing = false
    @State private var onboarding = Onboarding()
    /// iCloud turned on from the empty Home.
    @State private var cloudLook = CloudLook()
    @State private var monthPanel: MonthPanelRequest?
    @State private var attentionPanel: AttentionRequest?
    @State private var sortPanel: MenuPanelRequest?
    @State private var showsAddMenu = false
    /// Newly added subscriptions to briefly highlight on Home's ring once the sheet closes.
    @State private var justAddedToHome: [Subscription.ID] = []
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.homeBuildLog) private var buildLog

    var body: some View {
        TabView(selection: Binding(get: { section }, set: { select($0) })) {
            Tab(value: Section.home) {
                HomeScreen(
                    model: model,
                    monthPanel: $monthPanel,
                    onAttention: openAttention,
                    onSettings: { show(.settings([])) },
                    reminders: reminders,
                    stage: stage,
                    isCovered: sheet?.coversHomeBuild == true,
                    onImport: presentImport,
                    onAdd: presentAdd,
                    onHome: endOnboarding,
                    cloudLook: cloudLook.phase,
                    onCloud: lookInCloud,
                    justAdded: $justAddedToHome
                )
                .lastTabAction(presentAdd, onLongPress: openAddMenu)
            } label: {
                tabLabel("Home", symbol: "house")
            }
            .accessibilityIdentifier("tab-home")

            Tab(value: Section.calendar) {
                CalendarScreen(model: model, monthPanel: $monthPanel, onDetail: showDetail)
            } label: {
                tabLabel("Calendar", symbol: "calendar")
            }
            .accessibilityIdentifier("tab-calendar")

            Tab(value: Section.all) {
                AllScreen(model: model, sortPanel: $sortPanel, onDetail: showDetail, onAdd: presentAdd, onReactivate: reactivate)
            } label: {
                tabLabel("All", symbol: "list.bullet")
            }
            .accessibilityIdentifier("tab-all")

            Tab(value: Section.add, role: Self.addRole) {
                Color.clear
            } label: {
                Image(uiImage: Self.addGlyph)
                    .accessibilityLabel("Add subscription")
            }
            .accessibilityIdentifier("add-subscription-tab")
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(DesignSystem.Palette.accent)
        .monthPanel($monthPanel.trackingDismissal($isDismissing), onDismiss: presentationEnded)
        .attentionPanel($attentionPanel.trackingDismissal($isDismissing), onDismiss: presentationEnded)
        .menuPanel($sortPanel.trackingDismissal($isDismissing), onDismiss: presentationEnded)
        .sheet(item: $sheet.trackingDismissal($isDismissing), onDismiss: {
            addClosed()
            presentationEnded()
        }) { shown in
            switch shown.page {
            case .add(let draft):
                SubscriptionFormSheet(model: model, original: nil, draft: draft) { saved in
                    if stage == .home { justAddedToHome = [saved.id] }
                }
            case .edit(let original, let draft, let marksMissing):
                SubscriptionFormSheet(model: model, original: original, draft: draft, marksMissing: marksMissing)
            case .detail(let id):
                DetailSheet(model: model, id: id) { $sheet.trackingDismissal($isDismissing).wrappedValue = nil }
            case .settings(let path):
                SettingsSheet(model: model, reminders: reminders, path: path) {
                    presentImport()
                }
            case .importing:
                ImportSheet(model: model)
            }
        }
        .overlay(alignment: .bottom) {
            if !model.importRouter.isPresented, !showsAddMenu, let chip = model.mailImport.chip(model) {
                ImportFloatingPill(chip: chip, onTap: presentImport)
                    .padding(.bottom, 74)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if showsAddMenu {
                ImportAddLongPressOverlay(
                    onNewSubscription: {
                        closeAddMenu()
                        presentAdd()
                    },
                    onImport: {
                        closeAddMenu()
                        presentImport()
                    },
                    onDismiss: closeAddMenu
                )
            }
        }
        .onChange(of: model.importRouter.isPresented, initial: true) { _, presented in
            guard presented else { return }
            syncImportPresentation()
        }
        .phoneTheme(Theme.shown(theme, defaults: .standard))
        .onChange(of: theme, initial: true) { _, theme in
            if let theme { Theme(theme).remember(in: .standard) }
        }
        .onChange(of: ReminderRoute.shared.subscription, initial: true) { openReminded() }
        .onChange(of: ReminderRoute.shared.wantsImport, initial: true) { openImportNoticeIfRequested() }
        .onChange(of: model.isLoaded) {
            syncImportPresentation()
            openReminded()
            openImportNoticeIfRequested()
        }
        #if DEBUG
        .onAppear {
            switch UserDefaults.standard.string(forKey: "tab") {
            case "all": section = .all
            case "calendar": section = .calendar
            default: break
            }
        }
        // Exercise the same response path on return without asking for notification permission.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            let defaults = UserDefaults.standard
            guard defaults.string(forKey: "fixture") != nil, let name = defaults.string(forKey: "reminderOnReturn"),
                  let subscription = model.document.subscriptions.first(where: { $0.name == name }) else { return }
            ReminderTaps.shared.respond(
                actionIdentifier: UNNotificationDefaultActionIdentifier,
                userInfo: ["subscriptionID": subscription.id.uuidString],
                completionHandler: {}
            )
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            model.refreshLedger()
            Task { await model.refreshRates() }
            #if OBOLO_PHONE_DEV
            CloudSyncTrace.shared.log("app active")
            #endif
            model.sync?.appBecameActive()
        }
        .onChange(of: lookInput) { updateLook() }
    }

    /// Our line icon, not the filled variant the bar picks by default.
    private func tabLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .environment(\.symbolVariants, .none)
        }
    }

    /// The bar asked for `next`. The + never gets here while `lastTabAction` answers for
    /// it; if it does, it opens the editor and leaves the bar on the tab it was on.
    private func select(_ next: Section) {
        guard next == .add else {
            if next != section, onboarding.first != nil { endOnboarding() }
            section = next
            return
        }
        presentAdd()
    }

    /// The role that draws the + as the bar's separate trailing circle: `prominent` from
    /// iOS 27; on iOS 26 the search tab is the one drawn apart. An iOS 26 SDK (Xcode 26's
    /// Swift 6.3 and earlier) has no `prominent` at all.
    private static var addRole: TabRole {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return .prominent }
        #endif
        return .search
    }

    /// An orange +, kept orange: the bar draws its other icons in its own colours.
    private static let addGlyph: UIImage = {
        let configuration = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        let image = UIImage(systemName: "plus", withConfiguration: configuration) ?? UIImage()
        return image.withTintColor(UIColor(red: 0xF2 / 255, green: 0x70 / 255, blue: 0x3A / 255, alpha: 1), renderingMode: .alwaysOriginal)
    }()

    private func presentAdd() {
        guard model.isLoaded, model.loadError == nil else { return }
        if section == .home { onboarding.addOpened(subscriptions, isLookingInCloud: cloudLook.phase == .looking) }
        show(.add(model.newDraft()))
    }

    private func presentImport() {
        guard model.isLoaded, model.loadError == nil else { return }
        model.importRouter.presentImport()
        syncImportPresentation()
    }

    private func syncImportPresentation() {
        guard model.isLoaded, model.loadError == nil, model.importRouter.isPresented else { return }
        model.drainPendingImportFiles()
        if case .importing? = sheet?.page { return }
        if sheet == nil {
            show(.importing)
        } else {
            sheet = nil
        }
    }

    private func openAddMenu() {
        guard model.isLoaded, model.loadError == nil, sheet == nil else { return }
        withAnimation(.spring(duration: 0.22)) { showsAddMenu = true }
    }

    private func closeAddMenu() {
        withAnimation(.easeOut(duration: 0.16)) { showsAddMenu = false }
    }

    /// The library's theme; `nil` while it is not read.
    private var theme: AppearanceSetting? {
        model.isLoaded && model.loadError == nil ? model.document.settings.appearance : nil
    }

    /// What the library has, cancelled ones too; `nil` while it is not read.
    private var subscriptions: [Subscription.ID]? {
        model.isLoaded && model.loadError == nil ? model.document.subscriptions.map(\.id) : nil
    }

    private var stage: Onboarding.Stage {
        onboarding.stage(subscriptions, isLookingInCloud: cloudLook.phase == .looking)
    }

    // MARK: iCloud from the empty Home

    /// What the look goes by.
    private struct LookInput: Equatable {
        let isOn: Bool
        let status: CloudSyncSnapshot
        let hasReview: Bool
        let remoteError: String?
    }

    private var lookInput: LookInput? {
        model.sync.map { LookInput(isOn: $0.isOn, status: $0.status, hasReview: $0.review != nil, remoteError: $0.remoteError) }
    }

    /// Turn on, once asked, or Retry, which doesn't ask.
    private func lookInCloud() {
        guard let sync = model.sync, !sync.isActing, cloudLook.phase != .looking else { return }
        if sync.setupStep == .review {
            show(.settings([.cloud]))
            return
        }
        cloudLook.start(at: .now)
        Task {
            if sync.isOn { await sync.retry() } else { await sync.turnOn() }
            cloudLook.started()
            updateLook()
        }
    }

    private func updateLook() {
        guard let input = lookInput else { return }
        let wasLooking = cloudLook.phase == .looking
        if let left = cloudLook.update(
            isOn: input.isOn, status: input.status, hasReview: input.hasReview, remoteError: input.remoteError, now: .now
        ) {
            Task {
                try? await Task.sleep(for: .seconds(left))
                updateLook()
            }
            return
        }
        // What came in builds as on a first showing.
        if wasLooking, cloudLook.phase == .idle, subscriptions?.isEmpty == false { buildLog.startOver() }
    }

    private func addClosed() {
        if activeSheetIsImport {
            activeSheetIsImport = false
            model.importClosed()
            let addedIDs = model.importRouter.takeAddedSubscriptionIDs()
            if !addedIDs.isEmpty, stage == .home {
                justAddedToHome = addedIDs
            }
        }
        let wasFirst = onboarding.first != nil
        onboarding.addClosed(subscriptions)
        if wasFirst, onboarding.first == nil { buildLog.startOver() }
    }

    /// Home builds as on a first showing.
    private func endOnboarding() {
        buildLog.startOver()
        onboarding.end()
    }

    /// A tapped reminder's subscription, once the library is there and nothing is open over it.
    /// What only shows something closes for it; a form is never closed on what was typed.
    private func openImportNoticeIfRequested() {
        guard model.isLoaded, ReminderRoute.shared.wantsImport else { return }
        ReminderRoute.shared.wantsImport = false
        presentImport()
    }

    private func openReminded() {
        guard model.isLoaded else { return }
        switch ReminderRoute.shared.next(under: reminderCover, isAvailable: { model.subscription($0) != nil }) {
        case .showDetail(let id):
            showDetail(id)
        case .dismissCover:
            isDismissing = true
            monthPanel = nil
            attentionPanel = nil
            sortPanel = nil
            if case .settings? = sheet?.page { sheet = nil }
        case nil:
            break
        }
    }

    private var reminderCover: ReminderRoute.Cover {
        if isDismissing { return .dismissing }
        if monthPanel != nil || attentionPanel != nil || sortPanel != nil { return .panelOrSettings }
        switch sheet?.page {
        case .add, .edit: return .form
        case .detail(let id): return .detail(id)
        case .settings, .importing: return .panelOrSettings
        case nil: return .none
        }
    }

    private func presentationEnded() {
        isDismissing = false
        if sheet == nil {
            if model.importRouter.isPresented {
                show(.importing)
                return
            }
        }
        openReminded()
    }

    private func showDetail(_ id: Subscription.ID) { show(.detail(id)) }

    private func show(_ page: Sheet.Page) {
        if case .importing = page { activeSheetIsImport = true }
        sheet = Sheet(page: page)
    }

    private struct Sheet: Identifiable {
        enum Page {
            case add(SubscriptionDraft)
            case edit(Subscription, SubscriptionDraft, marksMissing: Bool)
            case detail(Subscription.ID)
            case settings([SettingsSheet.Page])
            case importing
        }

        let id = UUID()
        let page: Page

        var coversHomeBuild: Bool {
            switch page {
            case .add, .settings, .importing: true
            case .detail, .edit: false
            }
        }
    }

    /// One thing to fix opens at once; of more, the panel asks which.
    private func openAttention(under pill: CGRect) {
        let rows = model.ledger.issueRows
        if rows.count == 1 {
            fix(rows[0].id)
        } else if rows.count > 1 {
            Panels.withoutAnimation { attentionPanel = AttentionRequest(anchor: pill, rows: rows, onPick: fix) }
        }
    }

    private func fix(_ id: Subscription.ID) {
        guard let subscription = model.subscription(id) else { return }
        show(.edit(subscription, model.editDraft(subscription), marksMissing: true))
    }

    private func reactivate(_ id: Subscription.ID) {
        guard let subscription = model.subscription(id), !subscription.status.isBilling else { return }
        show(.edit(subscription, model.editDraft(model.reactivated(subscription)), marksMissing: false))
    }
}

extension Binding {
    /// A cleared item can still be on screen. Its presenter resets the flag in onDismiss.
    @MainActor
    func trackingDismissal<Item>(_ dismissing: Binding<Bool>) -> Self where Value == Item? {
        Binding { wrappedValue } set: { next in
            if next == nil, wrappedValue != nil { dismissing.wrappedValue = true }
            wrappedValue = next
        }
    }
}
