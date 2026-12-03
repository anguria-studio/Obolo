import OboloCore
import SwiftUI
import UIKit

/// The app's shell: the native Liquid Glass tab bar with Home, Calendar and All, and
/// the + beside it as the bar's trailing circle, opening the editor for a new
/// subscription.
///
/// The + is a tab in the bar's prominent role (the search role on iOS 26), which the
/// system draws as its own glass circle at the bar's trailing end. It never becomes
/// the selected tab: picking it opens the editor and the bar stays where it was.
struct PhoneRootView: View {
    let model: PhoneLibrary
    let reminders: PhoneReminders

    enum Section: Hashable, CaseIterable {
        case home, calendar, all
        /// The + circle: not a place, an action.
        case add
    }

    @State private var section: Section = .home
    @State private var newSubscription: NewSubscription?
    @State private var settings: SettingsRoute?
    @State private var onboarding = Onboarding()
    /// iCloud turned on from the empty Home.
    @State private var cloudLook = CloudLook()
    @State private var monthPanel: MonthPanelRequest?
    @State private var attentionPanel: AttentionRequest?
    /// What is being fixed, from Home's ⚠ pill.
    @State private var fixing: FixRoute?
    /// What a tapped reminder is about.
    @State private var reminded: RemindedRoute?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.homeBuildLog) private var buildLog

    var body: some View {
        TabView(selection: Binding(get: { section }, set: { select($0) })) {
            Tab(value: Section.home) {
                HomeScreen(
                    model: model,
                    monthPanel: $monthPanel,
                    onAttention: openAttention,
                    onSettings: { settings = SettingsRoute() },
                    reminders: reminders,
                    stage: stage,
                    isCovered: newSubscription != nil || settings != nil,
                    onImport: { settings = SettingsRoute(path: [.data]) },
                    onAdd: presentAdd,
                    onHome: endOnboarding,
                    cloudLook: cloudLook.phase,
                    onCloud: lookInCloud
                )
                .lastTabAction(presentAdd)
            } label: {
                tabLabel("Home", symbol: "house")
            }
            .accessibilityIdentifier("tab-home")

            Tab(value: Section.calendar) {
                CalendarScreen(model: model, monthPanel: $monthPanel)
            } label: {
                tabLabel("Calendar", symbol: "calendar")
            }
            .accessibilityIdentifier("tab-calendar")

            Tab(value: Section.all) {
                AllScreen(model: model)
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
        .tint(PhoneDS.Palette.accent)
        .monthPanel($monthPanel)
        .attentionPanel($attentionPanel)
        .sheet(item: $fixing) { route in
            SubscriptionFormSheet(model: model, original: route.original, draft: route.draft, marksMissing: true)
        }
        .sheet(item: $reminded) { DetailSheet(model: model, id: $0.id) }
        .phoneTheme(PhoneTheme.shown(theme, defaults: .standard))
        .onChange(of: theme, initial: true) { _, theme in
            if let theme { PhoneTheme(theme).remember(in: .standard) }
        }
        .task(id: RemindedWait(id: ReminderRoute.shared.subscription, isLoaded: model.isLoaded)) { await openReminded() }
        .sheet(item: $newSubscription, onDismiss: addClosed) { route in
            SubscriptionFormSheet(model: model, original: nil, draft: route.draft)
        }
        .sheet(item: $settings) { SettingsSheet(model: model, reminders: reminders, path: $0.path) }
        #if DEBUG
        .onAppear {
            switch UserDefaults.standard.string(forKey: "tab") {
            case "all": section = .all
            case "calendar": section = .calendar
            default: break
            }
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
        newSubscription = NewSubscription(draft: model.newDraft())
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
    }

    private var lookInput: LookInput? {
        model.sync.map { LookInput(isOn: $0.isOn, status: $0.status, hasReview: $0.review != nil) }
    }

    /// Turn on, once asked, or Retry, which doesn't ask.
    private func lookInCloud() {
        guard let sync = model.sync, cloudLook.phase != .looking else { return }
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
        if let left = cloudLook.update(isOn: input.isOn, status: input.status, hasReview: input.hasReview, now: .now) {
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
    private func openReminded() async {
        let route = ReminderRoute.shared
        guard model.isLoaded,
              let id = route.requestRoom(showing: reminded?.id, isAvailable: { model.subscription($0) != nil })
        else { return }
        settings = nil
        monthPanel = nil
        attentionPanel = nil
        repeat {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
        } while reminded != nil || Self.hasPresentedSheet
        if route.consume(id), model.subscription(id) != nil { reminded = RemindedRoute(id: id) }
    }

    private static var hasPresentedSheet: Bool {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return window?.rootViewController?.presentedViewController != nil
    }

    private struct SettingsRoute: Identifiable {
        let id = UUID()
        var path: [SettingsSheet.Page] = []
    }

    private struct RemindedRoute: Identifiable { let id: Subscription.ID }

    private struct RemindedWait: Equatable {
        let id: Subscription.ID?
        let isLoaded: Bool
    }

    /// One thing to fix opens at once; of more, the panel asks which.
    private func openAttention(under pill: CGRect) {
        let rows = model.ledger.issueRows
        if rows.count == 1 {
            fix(rows[0].id)
        } else if rows.count > 1 {
            PhonePanels.withoutAnimation { attentionPanel = AttentionRequest(anchor: pill, rows: rows, onPick: fix) }
        }
    }

    private func fix(_ id: Subscription.ID) {
        guard let subscription = model.subscription(id) else { return }
        fixing = FixRoute(original: subscription, draft: model.editDraft(subscription))
    }

    private struct FixRoute: Identifiable {
        let id = UUID()
        let original: Subscription
        let draft: SubscriptionDraft
    }

    private struct NewSubscription: Identifiable {
        let id = UUID()
        let draft: SubscriptionDraft
    }
}
